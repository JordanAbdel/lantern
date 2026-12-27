import Foundation

public enum Helper {
    /// Raise this when `hubd` changes, so an app that was updated replaces the one still running.
    public static let version = 2

    /// Asks an older `hubd` to stop. Files are written whole, so nothing is left half done.
    public static func retire(_ client: HubClient, before version: Int = version) {
        guard case .pong(_, let v)? = try? client.call(.ping, timeout: 2), v < version, let pid = client.pid else { return }
        kill(pid, SIGTERM)
        for _ in 0..<30 where kill(pid, 0) == 0 { usleep(100_000) }
    }

    /// Starts `hubd` if it isn't running, and says whether it is up. It carries on after the app that started it quits, and only one can run.
    public static func ensure(_ client: HubClient, binary: URL, mayStart: Bool) async -> Bool {
        func up() async -> Bool { await Task.detached { client.isUp }.value }
        if mayStart { await Task.detached { retire(client) }.value }
        if await up() { return true }
        guard mayStart else { return false }
        let process = Process()
        process.executableURL = binary
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(200))
            if await up() { return true }
        }
        return false
    }
}
