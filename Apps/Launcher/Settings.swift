import HubCore
import ServiceManagement
import SwiftUI

final class SettingsWindow {
    private unowned let app: AppDelegate
    private(set) var window: NSWindow?
    let model: SettingsModel
    init(app: AppDelegate) { self.app = app; model = SettingsModel(app: app) }

    func show(_ tab: SettingsModel.Tab? = nil) {
        if let tab { model.tab = tab }
        model.refresh()
        if window == nil {
            let made = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            made.title = "Launcher Settings"
            made.styleMask = [.titled, .closable]
            made.isReleasedWhenClosed = false
            made.center()
            window = made
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
    func newSnippet(_ text: String) { model.draft = .init(name: "", text: text); show(.snippets) }
    func edit(_ s: Snippet) { model.draft = .init(name: s.name, text: s.text, original: s.name); show(.snippets) }
}

@Observable final class SettingsModel {
    enum Tab { case general, clipboard, snippets }
    struct Draft: Equatable { var name: String, text: String; var original: String? = nil }
    @ObservationIgnored unowned let app: AppDelegate
    var tab = Tab.general
    var shortcut = Preferences.shortcut
    var clash: String?
    var folders = Preferences.folders
    var excluded = Preferences.excludedApps
    var keeps = Preferences.keepsClipboard
    var trusted = false
    var atLogin = false
    var snippets: [Snippet] = []
    var draft: Draft?
    var problem: String?
    var confirmClear = false
    var clipCount = 0
    init(app: AppDelegate) { self.app = app }

    func refresh() {
        trusted = AXIsProcessTrusted()
        atLogin = SMAppService.mainApp.status == .enabled
        clash = app.hotKey.clash
        snippets = (try? app.store.local?.snippets()) ?? []
        clipCount = (try? app.store.local?.clipCount()) ?? 0
        problem = nil
    }
    func setShortcut(_ s: Shortcut) { app.hotKey.set(s); shortcut = s; Preferences.shortcut = s; clash = app.hotKey.clash }
    func setFolders(_ list: [URL]) { folders = list; Preferences.folders = list; app.store.scanFiles() }
    func setExcluded(_ list: [String]) { excluded = list; Preferences.excludedApps = list; app.clips.excluded = Set(list) }
    func setAtLogin(_ on: Bool) {
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch { problem = "macOS wouldn’t change that: \(error.localizedDescription)" }
        atLogin = SMAppService.mainApp.status == .enabled
    }
    func ask(_ request: Request, then: @escaping () -> Void = {}) {
        Task { do { _ = try await app.store.ask(request); then(); refresh() } catch { problem = "\(error)" } }
    }
    func save(_ d: Draft) {
        let name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != d.original, snippets.contains(where: { $0.name == name }) { problem = "There’s already a snippet called “\(name)”."; return }
        ask(.saveSnippet(name: name, text: d.text)) { if let old = d.original, old != name { self.ask(.deleteSnippet(old)) }; self.draft = nil }
    }
}

struct SettingsView: View {
    @Bindable var model: SettingsModel
    var body: some View {
        TabView(selection: $model.tab) {
            Tab("General", systemImage: "gearshape", value: SettingsModel.Tab.general) { general }
            Tab("Clipboard", systemImage: "doc.on.clipboard", value: SettingsModel.Tab.clipboard) { clipboard }
            Tab("Snippets", systemImage: "text.quote", value: SettingsModel.Tab.snippets) { snippets }
        }
        .padding(.top, 12)
        .frame(width: 520, height: 492)
        .safeAreaInset(edge: .bottom) { if let p = model.problem { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.trusted = AXIsProcessTrusted() }
    }

    private var general: some View {
        Form {
            Section {
                LabeledContent("Open launcher with") { ShortcutRecorder(shortcut: model.shortcut, record: model.setShortcut).frame(width: 150, height: 24) }
                if let clash = model.clash { Label(clash, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                Toggle("Open at login", isOn: Binding { model.atLogin } set: { model.setAtLogin($0) })
            }
            Section("Search files in") {
                ForEach(model.folders, id: \.self) { url in
                    LabeledContent((url.path as NSString).abbreviatingWithTildeInPath) {
                        Button("Remove", systemImage: "minus.circle") { model.setFolders(model.folders.filter { $0 != url }) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                Button("Add Folder…") {
                    let open = NSOpenPanel()
                    (open.canChooseDirectories, open.canChooseFiles, open.allowsMultipleSelection) = (true, false, true)
                    if open.runModal() == .OK { model.setFolders(model.folders + open.urls.filter { !model.folders.contains($0) }) }
                }
            }
            Section("Saving articles") {
                Text("Type or paste a web address in the launcher to save it to Reading. To save from your browser, add a bookmark, name it Save to Lantern, and paste this as its address.")
                Button("Copy the bookmark’s address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(PageFetcher.bookmarklet, forType: .string); model.app.clips.skip() }
            }
            Section("Pasting and moving windows") {
                if model.trusted { Label("Accessibility permission is on", systemImage: "checkmark.circle").foregroundStyle(.green) } else {
                    Text("macOS needs your permission before the launcher can paste for you or move windows. Everything else works without it.")
                    Text("1. Open Accessibility settings.\n2. Turn on Launcher in the list. If it isn’t there, click +, then choose Launcher.\n3. Come back here. This message goes away once it’s on.").foregroundStyle(.secondary)
                    Button("Open Accessibility Settings") {
                        // Adds the launcher to the list, switched off.
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": false] as CFDictionary)
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
            }
        }.formStyle(.grouped)
    }

    private var clipboard: some View {
        Form {
            Section {
                Toggle("Keep clipboard history", isOn: Binding { model.keeps } set: { model.keeps = $0; Preferences.keepsClipboard = $0; if $0 { model.app.clips.skip(); model.app.clips.start() } else { model.app.clips.stop() } })
                if ClipWatcher.isBlocked { Text("macOS is stopping Lantern from reading the clipboard. Allow it in System Settings, under Privacy & Security.").foregroundStyle(.red) }
                LabeledContent("Text copied in the last 30 days", value: model.clipCount.formatted())
                Button("Clear All…", role: .destructive) { model.confirmClear = true }.disabled(model.clipCount == 0)
                    .confirmationDialog("Delete all clipboard history? This can’t be undone.", isPresented: $model.confirmClear) { Button("Delete All", role: .destructive) { model.ask(.clearClips) } }
            }
            Section {
                let installed = model.excluded.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
                ForEach(installed.sorted { Self.name($0).localizedCaseInsensitiveCompare(Self.name($1)) == .orderedAscending }, id: \.self) { id in
                    LabeledContent(Self.name(id)) { Button("Remove", systemImage: "minus.circle") { model.setExcluded(model.excluded.filter { $0 != id }) }.labelStyle(.iconOnly).buttonStyle(.borderless) }
                }
                if model.excluded.count > installed.count {
                    Text("Also \(model.excluded.count - installed.count) other excluded apps that aren’t on this Mac, including common password managers").foregroundStyle(.secondary)
                }
                Button("Add App…") {
                    let open = NSOpenPanel()
                    open.allowedContentTypes = [.application]
                    open.directoryURL = URL(filePath: "/Applications")
                    if open.runModal() == .OK, let id = open.url.flatMap(Bundle.init(url:))?.bundleIdentifier, !model.excluded.contains(id) { model.setExcluded(model.excluded + [id]) }
                }
            } header: { Text("Never keep copies from") } footer: { Text("Anything an app marks as a password is skipped too, wherever it came from. A password copied from a web page can’t be told apart from other text.") }
        }.formStyle(.grouped)
    }
    static func name(_ id: String) -> String { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { $0.deletingPathExtension().lastPathComponent } ?? id }

    private var snippets: some View {
        Form {
            if let draft = Binding($model.draft) {
                Section(draft.wrappedValue.original == nil ? "New snippet" : "Edit snippet") {
                    TextField("Name", text: draft.name)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Text")
                        TextEditor(text: draft.text).font(.body).frame(height: 140).scrollContentBackground(.hidden).padding(6)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6)).accessibilityLabel("Text")
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { model.draft = nil }.keyboardShortcut(.cancelAction)
                        Button("Save") { model.save(draft.wrappedValue) }.keyboardShortcut(.defaultAction).disabled(draft.wrappedValue.name.allSatisfy(\.isWhitespace) || draft.wrappedValue.text.isEmpty)
                    }
                }
            } else {
                Section {
                    if model.snippets.isEmpty { Text("Save text you use often, then paste it with the Snippets command.").foregroundStyle(.secondary) }
                    ForEach(model.snippets) { s in
                        LabeledContent {
                            Button("Edit") { model.draft = .init(name: s.name, text: s.text, original: s.name) }
                            Button("Delete", systemImage: "trash") { model.ask(.deleteSnippet(s.name)) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        } label: { Text(s.name); Text(s.text).lineLimit(1) }
                    }
                    Button("New Snippet…") { model.draft = .init(name: "", text: "") }
                }
            }
        }.formStyle(.grouped)
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    var shortcut: Shortcut, record: (Shortcut) -> Void
    func makeNSView(context: Context) -> Recorder { Recorder() }
    func updateNSView(_ view: Recorder, context: Context) { view.shortcut = shortcut; view.record = record; view.refresh() }

    final class Recorder: NSButton {
        var shortcut = Shortcut.standard, record: (Shortcut) -> Void = { _ in }
        private var recording = false
        init() { super.init(frame: .zero); bezelStyle = .rounded; target = self; action = #selector(begin) }
        required init?(coder: NSCoder) { fatalError() }
        override var acceptsFirstResponder: Bool { true }
        func refresh() { title = recording ? "Press keys…" : shortcut.text; setAccessibilityLabel("Launcher shortcut, \(shortcut.text)") }
        @objc private func begin() { recording = true; window?.makeFirstResponder(self); refresh() }
        override func resignFirstResponder() -> Bool { recording = false; refresh(); return super.resignFirstResponder() }
        override func performKeyEquivalent(with event: NSEvent) -> Bool { recording ? take(event) : super.performKeyEquivalent(with: event) }
        override func keyDown(with event: NSEvent) { if !(recording && take(event)) { super.keyDown(with: event) } }
        private func take(_ event: NSEvent) -> Bool {
            if event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) { recording = false; refresh(); return true }
            guard let s = Shortcut(event) else { NSSound.beep(); return true }
            recording = false
            record(s)
            shortcut = s
            refresh()
            return true
        }
    }
}
