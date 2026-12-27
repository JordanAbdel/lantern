import AppKit

/// What the two halves of the app share: the window, and the launcher that lives inside it.
enum Lantern {
    static let window = "com.jordanabdel.hub", launcher = "com.jordanabdel.hub.launcher"
    static let amber = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.949, green: 0.69, blue: 0.29, alpha: 1) : NSColor(srgbRed: 0.604, green: 0.357, blue: 0, alpha: 1) }

    /// The icon's outline for the menu bar, where macOS picks the colour.
    static func mark(_ size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            let s = size / 18
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * s, y: y * s) }
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x * s, y: y * s, width: w * s, height: h * s) }
            NSColor.black.set()
            let ring = NSBezierPath()
            ring.appendArc(withCenter: p(9, 3.4), radius: 1.9 * s, startAngle: 180, endAngle: 0)
            ring.lineWidth = 1.2 * s
            ring.stroke()
            let cap = NSBezierPath()
            cap.move(to: p(7, 3.8)); cap.line(to: p(11, 3.8)); cap.line(to: p(13.6, 6.4)); cap.line(to: p(4.4, 6.4)); cap.close()
            cap.lineJoinStyle = .round
            cap.fill()
            let glass = NSBezierPath(roundedRect: r(5.1, 6.9, 7.8, 7.4), xRadius: 1.4 * s, yRadius: 1.4 * s)
            glass.lineWidth = 1.2 * s
            glass.stroke()
            let flame = NSBezierPath()
            flame.move(to: p(9, 8.2))
            flame.curve(to: p(9, 13), controlPoint1: p(9.5, 9.7), controlPoint2: p(12.2, 12.6))
            flame.curve(to: p(9, 8.2), controlPoint1: p(5.8, 12.6), controlPoint2: p(8.5, 9.7))
            flame.fill()
            NSBezierPath(roundedRect: r(4.2, 14.9, 9.6, 1.7), xRadius: 0.85 * s, yRadius: 0.85 * s).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Lantern"
        return image
    }

    /// Opens the launcher with the window. One left running by an older copy makes way for this one.
    static func openLauncher() {
        let mine = Bundle.main.bundleURL.appending(path: "Contents/Library/LoginItems/Lantern Launcher.app")
        guard FileManager.default.fileExists(atPath: mine.path) else { return }
        let built = (try? FileManager.default.attributesOfItem(atPath: mine.appending(path: "Contents/MacOS/Lantern Launcher").path))?[.modificationDate] as? Date ?? .distantPast
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: launcher)
        let old = running.filter { $0.bundleURL?.resolvingSymlinksInPath() != mine.resolvingSymlinksInPath() || ($0.launchDate ?? .distantFuture) < built }
        guard running.isEmpty || !old.isEmpty else { return }
        old.forEach { $0.terminate() }
        Task {
            for _ in 0..<50 where !old.allSatisfy(\.isTerminated) { try? await Task.sleep(for: .milliseconds(100)) }
            let how = NSWorkspace.OpenConfiguration()
            (how.activates, how.addsToRecentItems, how.createsNewApplicationInstance) = (false, false, true)
            _ = try? await NSWorkspace.shared.openApplication(at: mine, configuration: how)
        }
    }
    /// The app this launcher is inside.
    static var home: URL? {
        let up = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return up.pathExtension == "app" ? up : NSWorkspace.shared.urlForApplication(withBundleIdentifier: window)
    }
}
