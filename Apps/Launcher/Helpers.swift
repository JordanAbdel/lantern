import AppKit
import HubCore

/// A short message that fades by itself.
enum HUD {
    private static var window: NSPanel?
    private static var turn = 0

    static func show(_ text: String, symbol: String, seconds: Double = 1.4) {
        window?.orderOut(nil)
        turn += 1
        let mine = turn
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 16, weight: .medium)) ?? NSImage())
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.isSelectable = false
        label.preferredMaxLayoutWidth = 380
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 18)
        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        back.maskImage = PanelController.rounded(14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        back.addSubview(stack)
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: back.topAnchor), stack.bottomAnchor.constraint(equalTo: back.bottomAnchor), stack.leadingAnchor.constraint(equalTo: back.leadingAnchor), stack.trailingAnchor.constraint(equalTo: back.trailingAnchor)])
        let size = back.fittingSize, panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = back
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let area = screen?.visibleFrame { panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.minY + 90)) }
        panel.orderFrontRegardless()
        window = panel
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard mine == turn else { return }
            panel.orderOut(nil)
            window = nil
        }
    }
}

/// Moves the front app's window. Needs Accessibility permission, which only the user can give.
enum WindowControl {
    static func move(_ command: LauncherCommand) {
        guard AXIsProcessTrusted() else {
            HUD.show("Moving windows needs Accessibility permission. Open Launcher Settings for the steps.", symbol: "lock", seconds: 5)
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1)
        var found: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &found) == .success, let found, CFGetTypeID(found) == AXUIElementGetTypeID() else {
            HUD.show("\(app.localizedName ?? "That app") has no window to move", symbol: "macwindow")
            return
        }
        let window = found as! AXUIElement
        guard let frame = frame(of: window), let first = NSScreen.screens.first else { return }
        // Accessibility measures from the top of the first screen, AppKit from the bottom.
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: first.frame.maxY - r.maxY, width: r.width, height: r.height) }
        let screen = NSScreen.screens.max { a, b in area(flip(a.frame).intersection(frame)) < area(flip(b.frame).intersection(frame)) } ?? first
        set(window, target(command, frame, flip(screen.visibleFrame)))
        // Some apps keep a minimum size, so put a centred or right-hand window where it really fits.
        if let now = self.frame(of: window), command == .right || command == .centre { set(window, CGRect(origin: target(command, now, flip(screen.visibleFrame), keepSize: true).origin, size: now.size)) }
        // Full-screen windows and some panels refuse, and don't always say so.
        if self.frame(of: window) == frame, target(command, frame, flip(screen.visibleFrame)) != frame { HUD.show("\(app.localizedName ?? "That app") wouldn’t let its window move", symbol: "macwindow") }
    }

    static func target(_ command: LauncherCommand, _ frame: CGRect, _ area: CGRect, keepSize: Bool = false) -> CGRect {
        let half = (area.width / 2).rounded(.down)
        switch command {
        case .left: return CGRect(x: area.minX, y: area.minY, width: half, height: area.height)
        case .right: let w = keepSize ? min(frame.width, area.width) : area.width - half; return CGRect(x: area.maxX - w, y: area.minY, width: w, height: area.height)
        case .maximise: return area
        default: let (w, h) = (min(frame.width, area.width), min(frame.height, area.height)); return CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h)
        }
    }
    private static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
    private static func frame(of window: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?, origin = CGPoint.zero, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &p) == .success, AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &s) == .success,
              let p, let s, AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
    private static func set(_ window: AXUIElement, _ r: CGRect) {
        var origin = r.origin, size = r.size
        // Size, place, size: a window can't grow past the edge of the screen it's on.
        for step in 0..<3 {
            if step == 1 { if let v = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, v) } } else if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v) }
        }
    }
}
