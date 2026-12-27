import AppKit
import HubCore
import notify

/// Everything the panel searches. Reads the index files directly, so it works with `Hub` and `hubd` stopped.
final class Store {
    private(set) var search = LauncherSearch(catalogue: LauncherCatalogue(apps: [], notes: [], issues: [], vault: HubPaths.vault), files: FileTable())
    private(set) var index: HubIndex?
    private(set) var local: LocalStore?
    private(set) var helperIsUp = false
    private(set) var filesReady = false
    private let queue = DispatchQueue(label: "launcher.store", qos: .userInitiated)
    let client = HubClient()
    private var token: Int32 = 0
    private var stream: FSEventStreamRef?
    private var dirty = Set<String>(), refreshing = false, reloading = false, reloadAgain = false
    private var lastStart = Date.distantPast
    private var apps: [String] = []
    private(set) var rates = Rates.load(HubPaths.rates)
    private var ratesAsked = Date.distantPast, ratesFresh = Date.distantPast

    func start() {
        notify_register_dispatch(Engine.changed, &token, .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        reload()
        startHelper()
        scanFiles()
        refreshRates()
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.startHelper(); self?.refreshRates() } }.tolerance = 10
    }

    // MARK: Exchange rates

    /// Downloads the day's table every six hours, or tries again every five minutes if that failed. What's typed is never sent anywhere.
    func refreshRates(now: Bool = false) {
        guard !SelfTest.asked, now || Date.now.timeIntervalSince(ratesFresh) > 21600 && Date.now.timeIntervalSince(ratesAsked) > 300 else { return }
        ratesAsked = .now
        Task {
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, answer) = try? await session.data(from: Rates.source), (answer as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000, let new = Rates(xml: String(decoding: data, as: UTF8.self)) else { return }
            (rates, ratesFresh) = (new, .now)
            try? HubPaths.prepareSupport()
            try? new.save(HubPaths.rates)
        }
    }

    // MARK: The helper

    /// hubd does all the writing. It carries on after the launcher quits, and only one can run.
    func startHelper() {
        let client = client, allowed = ProcessInfo.processInfo.environment["HUB_START_HELPER"] != "0" && Date.now.timeIntervalSince(lastStart) > 10
        let binary = Bundle.main.bundleURL.appending(path: "Contents/Helpers/hubd")
        Task {
            if allowed { await Task.detached { Helper.retire(client) }.value }
            var up = await Task.detached { client.isUp }.value
            if !up, allowed {
                lastStart = .now
                let process = Process()
                process.executableURL = binary
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try? process.run()
                for _ in 0..<50 where !up {
                    try? await Task.sleep(for: .milliseconds(200))
                    up = await Task.detached { client.isUp }.value
                }
            }
            if up != helperIsUp { helperIsUp = up; if up { reload() } }
        }
    }

    // MARK: Notes, issues and apps

    func reload() {
        guard !reloading else { reloadAgain = true; return }
        reloading = true
        let (oldIndex, oldLocal) = (index, local)
        queue.async {
            // Opened afresh each time, because hubd replaces a deleted index with a new file.
            let index = (try? HubIndex(reading: HubPaths.index, vault: HubPaths.vault)) ?? oldIndex
            let local = (try? LocalStore(reading: HubPaths.local)) ?? oldLocal
            let apps = Self.findApps()
            let catalogue = index.flatMap { try? LauncherCatalogue(apps: apps, index: $0) }
            let usage = local.flatMap { try? Usage($0) } ?? Usage()
            DispatchQueue.main.async {
                (self.index, self.local, self.apps) = (index, local, apps)
                // Keep the last good list if the index is being rebuilt just now.
                if let catalogue { self.search.catalogue = catalogue } else if self.search.catalogue.isEmpty { self.search.catalogue = LauncherCatalogue(apps: apps, notes: [], issues: [], vault: HubPaths.vault) }
                self.search.usage = usage
                self.reloading = false
                Self.tidy()
                if self.reloadAgain { self.reloadAgain = false; self.reload() }
            }
        }
    }

    nonisolated static func findApps() -> [String] {
        let home = NSHomeDirectory(), files = FileManager.default
        var out = Set<String>()
        for root in ["/Applications", "/System/Applications", "/System/Applications/Utilities", home + "/Applications"] {
            for name in (try? files.contentsOfDirectory(atPath: root)) ?? [] where !name.hasPrefix(".") {
                let path = root + "/" + name
                if name.hasSuffix(".app") { out.insert(path); continue }
                for inner in (try? files.contentsOfDirectory(atPath: path)) ?? [] where inner.hasSuffix(".app") { out.insert(path + "/" + inner) }
            }
        }
        for path in ["/System/Library/CoreServices/Finder.app", "/System/Cryptexes/App/System/Applications/Safari.app"] where files.fileExists(atPath: path) { out.insert(path) }
        // /Applications/Safari.app can be a link to the real one, which would list Safari twice.
        return Set(out.map { ($0 as NSString).resolvingSymlinksInPath }).sorted()
    }

    /// Reading everything leaves a lot of freed memory behind. This hands it back to macOS.
    static func tidy() { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { malloc_zone_pressure_relief(nil, 0) } }

    // MARK: Files

    private var excluded: [String] { [HubPaths.vault.path, HubPaths.vault.resolvingSymlinksInPath().path] }

    func scanFiles() {
        let roots = Preferences.folders, excluded = excluded
        filesReady = false
        watch(roots)
        queue.async {
            let table = FileTable(scanning: roots, excluding: excluded)
            DispatchQueue.main.async { self.search.files = table; self.filesReady = true; Self.tidy() }
        }
    }

    /// Catches up with files that came and went. Runs when the panel opens rather than on every change,
    /// because builds and renders can change thousands of files a minute.
    func refreshFiles() {
        guard filesReady, !refreshing, !dirty.isEmpty else { return }
        refreshing = true
        let (changed, old, roots, excluded) = (dirty, search.files, Preferences.folders, excluded)
        dirty = []
        queue.async {
            let table = old.updating(changed, roots: roots, excluding: excluded)
            DispatchQueue.main.async { self.search.files = table; self.refreshing = false; Self.tidy() }
        }
    }

    private func watch(_ roots: [URL]) {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        stream = nil
        dirty = []
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, me, count, paths, flags, _ in
            let list = unsafeBitCast(paths, to: NSArray.self) as! [String]
            let lost = (0..<count).contains { flags[$0] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
            MainActor.assumeIsolated {
                let store = Unmanaged<Store>.fromOpaque(me!).takeUnretainedValue()
                if lost { store.dirty.formUnion(Preferences.folders.map(\.path)); return }
                for path in list where !FileTable.skips(path) { store.dirty.insert(path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path) }
                if store.dirty.count > 2000 { store.dirty = Set(Preferences.folders.map(\.path)) }
            }
        }, &context, roots.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, UInt32(kFSEventStreamCreateFlagUseCFTypes))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    // MARK: Saving

    func opened(_ item: LauncherItem, _ query: String) {
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        search.usage.add(item.id, "")
        if !typed.isEmpty { search.usage.add(item.id, typed) }
        send(.opened(item: item.id, query: typed))
    }
    /// With hubd stopped, copies aren't kept. The user agreed to that.
    func keepClip(_ text: String, _ app: String?) { if helperIsUp { send(.addClip(text: text, app: app)) } }
    private func send(_ request: Request) {
        let client = client
        Task.detached { _ = try? await client.send(request, timeout: 5) }
    }
    /// For anything the user asked for by name, so they hear about it if it fails.
    func ask(_ request: Request, timeout: Int = 10) async throws -> Response {
        do { return try await client.send(request, timeout: timeout) } catch { startHelper(); throw error }
    }
}
