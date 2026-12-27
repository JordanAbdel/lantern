import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var key: UInt32, modifiers: UInt32, name: String
    static let standard = Shortcut(key: UInt32(kVK_Space), modifiers: UInt32(optionKey), name: "Space")
    var text: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + name
    }
    init(key: UInt32, modifiers: UInt32, name: String) { (self.key, self.modifiers, self.name) = (key, modifiers, name) }
    /// Nil unless the press includes Control, Option or Command, since anything else would block normal typing.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        modifiers = (flags.contains(.control) ? UInt32(controlKey) : 0) | (flags.contains(.option) ? UInt32(optionKey) : 0) | (flags.contains(.shift) ? UInt32(shiftKey) : 0) | (flags.contains(.command) ? UInt32(cmdKey) : 0)
        guard !flags.isDisjoint(with: [.control, .option, .command]) else { return nil }
        key = UInt32(event.keyCode)
        let special = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋", kVK_Delete: "⌫", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        name = special[Int(event.keyCode)] ?? event.charactersIgnoringModifiers?.uppercased() ?? "Key \(event.keyCode)"
    }
}

/// A shortcut that works in every app. Needs no permission.
final class HotKey {
    var pressed: (TimeInterval) -> Void = { _ in }
    private(set) var shortcut = Shortcut.standard
    /// Set when something else uses the same keys.
    private(set) var clash: String?
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
            let at = GetEventTime(event)
            MainActor.assumeIsolated { Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue().pressed(at) }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func set(_ new: Shortcut) {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        shortcut = new
        clash = nil
        let id = EventHotKeyID(signature: 0x4855424C, id: 1), target = GetEventDispatcherTarget()
        // Asking for sole use fails if another app holds the same keys, which is how a clash is found.
        if RegisterEventHotKey(new.key, new.modifiers, id, target, OptionBits(kEventHotKeyExclusive), &reference) != noErr {
            clash = "\(new.text) is also used by another app. Change one of them."
            RegisterEventHotKey(new.key, new.modifiers, id, target, 0, &reference)
            if reference == nil { clash = "\(new.text) couldn’t be used. Choose another shortcut in Settings." }
        }
        if Self.systemUses(new) { clash = "\(new.text) is also a macOS shortcut, such as Spotlight. Change one of them." }
    }

    /// Spotlight, input sources and so on.
    private static func systemUses(_ s: Shortcut) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return all.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true && ($0[kHISymbolicHotKeyCode] as? Int).map(UInt32.init(truncatingIfNeeded:)) == s.key
                && ($0[kHISymbolicHotKeyModifiers] as? Int).map { UInt32(truncatingIfNeeded: $0) & UInt32(cmdKey | optionKey | controlKey | shiftKey) } == s.modifiers
        }
    }
}
