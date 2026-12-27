import Darwin
import Foundation

public enum Request: Codable, Sendable {
    case ping
    case rebuild
    case backup
    case create(NewIssue, by: String)
    case settings(Workspace, from: Workspace, renamed: [String: String], by: String)
    case favourite(path: String, on: Bool)
    case createFile(path: String, text: String, by: String)
    case edit([Edit], by: String)
    case archive([String], by: String)
    case restore(from: String, to: String, by: String)
    case opened(item: String, query: String)
    case addClip(text: String, app: String?)
    case deleteClip(Int64)
    case clearClips
    case saveSnippet(name: String, text: String)
    case deleteSnippet(String)
    case setState(key: String, value: String?)
    case saveDraft(id: String, json: String)
    case deleteDraft(String)
    case saveArticle(url: String, by: String)
    case refetchArticle(path: String, by: String)
    case daily
    case review(highlight: String, due: String, interval: Double, ease: Double)
}

public enum Response: Codable, Sendable {
    case ok
    case pong(vault: String, version: Int)
    case count(Int)
    case path(String)
    case paths([String])
    case issue(Issue)
    case edits([EditResult])
    case article(SavedArticle)
    case error(String)
}

private func address(_ url: URL) throws -> sockaddr_un {
    var out = sockaddr_un()
    out.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(url.path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: out.sun_path) else { throw HubError("The path to hubd’s socket is too long") }
    withUnsafeMutableBytes(of: &out.sun_path) { $0.copyBytes(from: bytes) }
    return out
}

private func with<T>(_ a: sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    withUnsafePointer(to: a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}

/// One JSON message per line.
private final class Connection {
    let file: Int32
    private var buffer = Data()
    init(_ file: Int32) {
        self.file = file
        var on: Int32 = 1
        setsockopt(file, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
    }
    deinit { close(file) }

    func readLine() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        var searched = 0
        while true {
            if let end = buffer[(buffer.startIndex + searched)...].firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[(end + 1)...])
                return line
            }
            searched = buffer.count
            guard buffer.count < 256 << 20 else { return nil }
            let n = Darwin.read(file, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
    func write(_ data: Data) -> Bool {
        (data + [0x0A]).withUnsafeBytes { raw in
            var done = 0
            while done < raw.count {
                let n = Darwin.write(file, raw.baseAddress! + done, raw.count - done)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                done += n
            }
            return true
        }
    }
}

public final class SocketServer: @unchecked Sendable {
    private let file: Int32
    private let handle: @Sendable (Request) -> Response

    /// Call only while holding the hubd lock: any old socket file is replaced.
    public init(_ url: URL, handle: @escaping @Sendable (Request) -> Response) throws {
        self.handle = handle
        let a = try address(url)
        unlink(url.path)
        file = socket(AF_UNIX, SOCK_STREAM, 0)
        guard file >= 0 else { throw VaultError.system("Couldn’t open a socket", errno) }
        let old = umask(0o177)
        let bound = with(a) { bind(file, $0, $1) }
        umask(old)
        guard bound == 0, chmod(url.path, 0o600) == 0, listen(file, 16) == 0 else { throw VaultError.system("Couldn’t open \(url.path)", errno) }
    }

    public func run() {
        Thread { [self] in
            while true {
                let client = accept(file, nil, nil)
                guard client >= 0 else { if errno == EINTR || errno == ECONNABORTED { continue }; usleep(100_000); continue }
                var user: uid_t = 0, group: gid_t = 0
                guard getpeereid(client, &user, &group) == 0, user == getuid() else { close(client); continue }
                Thread { [self] in serve(Connection(client)) }.start()
            }
        }.start()
    }

    private func serve(_ c: Connection) {
        while let line = c.readLine() {
            let response: Response
            do { response = handle(try JSONDecoder().decode(Request.self, from: line)) } catch { response = .error("hubd didn’t understand the request") }
            guard let data = try? JSONEncoder().encode(response), c.write(data) else { return }
        }
    }
}

/// Talks to `hubd`.
public struct HubClient: Sendable {
    public static let down = "The background helper (hubd) isn’t running, so changes can’t be saved. Search still works."
    private let url: URL
    public init(_ url: URL = HubPaths.socket) { self.url = url }

    @discardableResult
    public func call(_ request: Request, timeout: Int = 30) throws -> Response {
        let a = try address(url)
        let file = socket(AF_UNIX, SOCK_STREAM, 0)
        guard file >= 0 else { throw VaultError.system("Couldn’t open a socket", errno) }
        let c = Connection(file)
        var limit = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(file, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        guard with(a, { connect(file, $0, $1) }) == 0 else { throw HubError(Self.down) }
        guard c.write(try JSONEncoder().encode(request)), let line = c.readLine() else {
            throw HubError("The background helper stopped before it answered. Check whether the change was saved.")
        }
        let response = try JSONDecoder().decode(Response.self, from: line)
        if case .error(let reason) = response { throw HubError(reason) }
        return response
    }

    public func send(_ request: Request, timeout: Int = 30) async throws -> Response {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try call(request, timeout: timeout) }) }
        }
    }

    /// The process that's answering.
    var pid: pid_t? {
        guard let a = try? address(url) else { return nil }
        let file = socket(AF_UNIX, SOCK_STREAM, 0)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var pid: pid_t = 0, size = socklen_t(MemoryLayout<pid_t>.size)
        return with(a, { connect(file, $0, $1) }) == 0 && getsockopt(file, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 && pid > 1 ? pid : nil
    }

    public var isUp: Bool { (try? call(.ping, timeout: 2)) != nil }
}
