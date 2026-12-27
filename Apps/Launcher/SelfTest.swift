import AppKit
import Carbon.HIToolbox
import HubCore

/// Drives the real panel with real key events for measurements and screenshots. Runs only when HUB_SELFTEST names a folder for the results.
enum SelfTest {
    static let asked = ProcessInfo.processInfo.environment["HUB_SELFTEST"] != nil
    static var running = false
    static func runIfAsked(_ app: AppDelegate) {
        guard let path = ProcessInfo.processInfo.environment["HUB_SELFTEST"] else { return }
        running = true
        let out = URL(filePath: path), panel = app.panel
        Task { @MainActor in
            for _ in 0..<300 where !(app.store.filesReady && !app.store.search.catalogue.isEmpty) { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1))
            var report = ["names in the file table: \(app.store.search.files.count)", "helper up: \(app.store.helperIsUp)", "clash: \(app.hotKey.clash ?? "none")", "accessibility: \(AXIsProcessTrusted())", "clipboard blocked: \(ClipWatcher.isBlocked), will ask: \(ClipWatcher.willAsk)"]
            var shows: [Double] = []
            let quiet = ProcessInfo.processInfo.environment["HUB_QUIET"] == "1" // Nothing shown, no keyboard taken.
            for _ in 0..<(quiet ? 0 : 40) { panel.show(pressed: GetCurrentEventTime()); shows.append(panel.lastShow); panel.hide(); try? await Task.sleep(for: .milliseconds(60)) }
            report.append("shortcut to visible, ms: p95 \(p95(shows)), worst \(shows.max() ?? 0), first \(shows.first ?? 0)")

            @MainActor func press(_ characters: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) { NSApp.sendEvent(e) }
                }
            }
            @MainActor func type(_ text: String) async { for c in text { press(String(c)); try? await Task.sleep(for: .milliseconds(45)) } }
            @MainActor func snap(_ name: String) async {
                try? await Task.sleep(for: .milliseconds(450))
                report.append("\(name): window \(panel.window.windowNumber), rows \(panel.rows.prefix(4).map(\.title)), selected \(panel.table.selectedRow)")
                let front = app.settings.window?.isVisible == true ? app.settings.window! : panel.window
                try? "\(name) \(front.windowNumber)".write(to: out.appending(path: "ready"), atomically: true, encoding: .utf8)
                for _ in 0..<50 where FileManager.default.fileExists(atPath: out.appending(path: "ready").path) { try? await Task.sleep(for: .milliseconds(100)) }
            }
            if let look = ProcessInfo.processInfo.environment["HUB_LOOK"] { NSApp.appearance = NSAppearance(named: look == "light" ? .aqua : .darkAqua) }
            let steps = (ProcessInfo.processInfo.environment["HUB_STEPS"] ?? "").split(separator: "|").map(String.init)
            for step in steps {
                panel.show()
                try? await Task.sleep(for: .milliseconds(150))
                for part in step.split(separator: "~").map(String.init) {
                    switch part {
                    case "RETURN": press("\r", 36)
                    case "DOWN": press(String(UnicodeScalar(NSDownArrowFunctionKey)!), 125, [.numericPad, .function])
                    case "CMDK": press("k", 40, .command)
                    case "ESC": press("\u{1B}", 53)
                    case "SETTINGS": panel.hide(); app.settings.show(.general)
                    case "SETCLIP": panel.hide(); app.settings.show(.clipboard)
                    case "SETSNIP": panel.hide(); app.settings.newSnippet("Kind regards,\nSam")
                    default: await type(part)
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                await snap(step.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression))
            }
            report.append("letter typed to results on screen, ms: p95 \(p95(panel.lastTimings)) of \(panel.lastTimings.count), worst \(panel.lastTimings.max() ?? 0)")
            report.append("of which searching, ms: p95 \(p95(panel.searchTimings)), median \(panel.searchTimings.isEmpty ? 0 : panel.searchTimings.sorted()[panel.searchTimings.count / 2])")
            panel.hide()
            try? await Task.sleep(for: .seconds(Int(ProcessInfo.processInfo.environment["HUB_HOLD"] ?? "") ?? 5))
            report.append("memory when idle, MB: \(memory())")
            try? report.joined(separator: "\n").write(to: out.appending(path: "report.txt"), atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }
    private static func p95(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[Int(Double(v.count - 1) * 0.95)] }
    private static func memory() -> Double {
        var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return Double(info.phys_footprint) / 1_048_576
    }
}
