import CoreServices
import Foundation

/// Reports Markdown files that changed, once writes have been quiet for 300 ms.
public final class Watcher: @unchecked Sendable {
    private let root: String
    private let queue = DispatchQueue(label: "hub.watcher")
    private let onChange: @Sendable ([String]) -> Void
    private let onRescan: @Sendable () -> Void
    private var stream: FSEventStreamRef?
    private var pending = Set<String>()
    private var rescan = false
    private var first: DispatchTime?
    private var timer: DispatchSourceTimer?
    private static let settle = 0.3, longest = 2.0

    public init(vault: URL, onChange: @escaping @Sendable ([String]) -> Void, onRescan: @escaping @Sendable () -> Void) throws {
        root = VaultWriter.realPath(vault.path) ?? vault.path
        self.onChange = onChange
        self.onRescan = onRescan
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let me = Unmanaged<Watcher>.fromOpaque(info!).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            me.received(paths, Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)) else {
            throw HubError("Couldn’t watch the vault for changes")
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else { throw HubError("Couldn’t watch the vault for changes") }
    }

    deinit { stop() }
    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func received(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
        let lost = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
        for (path, flag) in zip(paths, flags) {
            if Int(flag) & lost != 0 { rescan = true; continue }
            guard path.hasPrefix(root + "/") else { continue }
            let relative = String(path.dropFirst(root.count + 1))
            if relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            // A folder that moved or was renamed gets one event for everything in it.
            if Int(flag) & kFSEventStreamEventFlagItemIsDir != 0 {
                if Int(flag) & (kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemRemoved) != 0 { rescan = true }
            } else if HubIndex.isVisible(relative) { pending.insert(relative) }
        }
        guard rescan || !pending.isEmpty else { return }
        let now = DispatchTime.now()
        if first == nil { first = now }
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // Something writing without a pause still gets indexed every two seconds.
        timer.schedule(deadline: min(now + Self.settle, max(now, first! + Self.longest)))
        timer.setEventHandler { [weak self] in self?.flush() }
        timer.resume()
        self.timer = timer
    }

    private func flush() {
        let paths = Array(pending), all = rescan
        pending = []
        rescan = false
        first = nil
        if all { onRescan() } else { onChange(paths) }
    }
}
