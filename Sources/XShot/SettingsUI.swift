import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

// MARK: - Configurable global shortcuts

struct Shortcut: Codable, Equatable {
    var keyCode: Int
    /// Carbon modifier mask.
    var modifiers: Int
    /// What to show for the key: "1", "H", "F5", "Space".
    var key: String
    /// Set when the trigger is a mouse button instead of a key: 2 is the middle button, 3 and up are
    /// the side and extra buttons (shown as "Mouse 3", "Mouse 4", ...). `keyCode` is unused then.
    var mouseButton: Int?

    var flags: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & controlKey != 0 { f.insert(.control) }
        if modifiers & optionKey != 0 { f.insert(.option) }
        if modifiers & shiftKey != 0 { f.insert(.shift) }
        if modifiers & cmdKey != 0 { f.insert(.command) }
        return f
    }

    var display: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s + key
    }

    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
        kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12",
    ]

    init(keyCode: Int, modifiers: Int, key: String, mouseButton: Int? = nil) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
        self.mouseButton = mouseButton
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> Int {
        var mods = 0
        if flags.contains(.control) { mods |= controlKey }
        if flags.contains(.option) { mods |= optionKey }
        if flags.contains(.shift) { mods |= shiftKey }
        if flags.contains(.command) { mods |= cmdKey }
        return mods
    }

    /// A press of the middle, side or extra mouse button, with or without modifiers.
    /// Nil for the left and right buttons.
    init?(mouseEvent event: NSEvent) {
        let button = event.buttonNumber
        guard button >= 2 else { return nil }
        self.init(keyCode: -1, modifiers: Self.carbonModifiers(event.modifierFlags),
                  key: "Mouse \(button + 1)", mouseButton: button)
    }

    /// Nil when the key press cannot be a global shortcut (a plain letter with no ⌘, ⌃ or ⌥).
    init?(event: NSEvent) {
        let mods = Self.carbonModifiers(event.modifierFlags)
        let code = Int(event.keyCode)
        let isFunctionKey = Self.named[code]?.hasPrefix("F") == true
        guard mods & (cmdKey | controlKey | optionKey) != 0 || isFunctionKey else { return nil }
        let name = Self.named[code] ?? event.usKey?.uppercased()
            ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.init(keyCode: code, modifiers: mods, key: name)
    }
}

enum HotkeyAction: String, CaseIterable, Identifiable {
    case captureArea, captureScroll, recordArea, recordScreen, history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .captureArea: return "Capture area or window"
        case .captureScroll: return "Scrolling capture"
        case .recordArea: return "Record area or window"
        case .recordScreen: return "Record full screen"
        case .history: return "Open history"
        }
    }

    var defaultShortcut: Shortcut {
        switch self {
        case .captureArea: return Shortcut(keyCode: kVK_ANSI_1, modifiers: controlKey, key: "1")
        case .captureScroll: return Shortcut(keyCode: kVK_ANSI_2, modifiers: controlKey, key: "2")
        case .recordArea: return Shortcut(keyCode: kVK_ANSI_3, modifiers: controlKey, key: "3")
        case .recordScreen: return Shortcut(keyCode: kVK_ANSI_4, modifiers: controlKey, key: "4")
        case .history: return Shortcut(keyCode: kVK_ANSI_H, modifiers: optionKey | shiftKey, key: "H")
        }
    }
}

/// Owns the global shortcuts: stores them, registers them, and records new ones from the Settings window.
final class Hotkeys: ObservableObject {
    static let shared = Hotkeys()

    @Published private(set) var shortcuts: [HotkeyAction: Shortcut] = [:]
    /// The action whose shortcut is being typed right now.
    @Published private(set) var recording: HotkeyAction?
    var handlers: [HotkeyAction: () -> Void] = [:]

    private var tokens: [UInt32] = []
    private var monitor: Any?
    private var recordingMouseMonitor: Any?
    /// Mouse-button shortcuts are watched with event monitors: Carbon hotkeys only cover keys.
    private var mouseMonitors: [Any] = []
    private let defaults = UserDefaults.standard

    private init() {
        for action in HotkeyAction.allCases {
            if let data = defaults.data(forKey: key(action)) {
                // Stored but undecodable (empty) means the user removed the shortcut.
                shortcuts[action] = try? JSONDecoder().decode(Shortcut.self, from: data)
            } else {
                shortcuts[action] = action.defaultShortcut
            }
        }
    }

    private func key(_ action: HotkeyAction) -> String { "hotkey.\(action.rawValue)" }

    func start() { register() }

    func set(_ shortcut: Shortcut?, for action: HotkeyAction) {
        if let shortcut {
            // One shortcut, one action: take it away from whoever had it.
            for other in HotkeyAction.allCases where other != action && shortcuts[other] == shortcut {
                shortcuts[other] = nil
                defaults.set(Data(), forKey: key(other))
            }
        }
        shortcuts[action] = shortcut
        defaults.set(shortcut.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: key(action))
        if recording == nil { register() }
    }

    func restoreDefaults() {
        endRecording()
        for action in HotkeyAction.allCases {
            defaults.removeObject(forKey: key(action))
            shortcuts[action] = action.defaultShortcut
        }
        register()
    }

    private func unregister() {
        tokens.forEach(HotKeyCenter.shared.unregister)
        tokens = []
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors = []
    }

    private func register() {
        unregister()
        for (action, shortcut) in shortcuts where shortcut.mouseButton == nil {
            tokens.append(HotKeyCenter.shared.register(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
                self?.handlers[action]?()
            })
        }
        guard shortcuts.values.contains(where: { $0.mouseButton != nil }) else { return }
        // Global for presses over other apps, local for presses over XShot's own windows.
        // A monitor only observes: the app under the pointer still gets the press as well.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown, handler: { [weak self] event in
            self?.mousePressed(event)
        }) { mouseMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown, handler: { [weak self] event in
            self?.mousePressed(event) == true ? nil : event
        }) { mouseMonitors.append(local) }
    }

    @discardableResult
    private func mousePressed(_ event: NSEvent) -> Bool {
        let mods = Shortcut.carbonModifiers(event.modifierFlags)
        guard let action = shortcuts.first(where: { $0.value.mouseButton == event.buttonNumber && $0.value.modifiers == mods })?.key
        else { return false }
        handlers[action]?()
        return true
    }

    // MARK: Recording a new shortcut

    func beginRecording(_ action: HotkeyAction) {
        endRecording()
        unregister() // so pressing a current shortcut records it instead of firing it
        recording = action
        // The pointer may be outside the Settings window when the mouse button is pressed.
        recordingMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            guard let self, let action = self.recording, let shortcut = Shortcut(mouseEvent: event) else { return }
            self.endRecording()
            self.set(shortcut, for: action)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .otherMouseDown]) { [weak self] event in
            guard let self, let action = self.recording else { return event }
            if event.type == .otherMouseDown {
                guard let shortcut = Shortcut(mouseEvent: event) else { return event }
                self.endRecording()
                self.set(shortcut, for: action)
                return nil
            }
            switch Int(event.keyCode) {
            case kVK_Escape:
                self.endRecording()
            case kVK_Delete, kVK_ForwardDelete:
                self.endRecording()
                self.set(nil, for: action)
            default:
                if let shortcut = Shortcut(event: event) {
                    self.endRecording()
                    self.set(shortcut, for: action)
                } else {
                    NSSound.beep()
                }
            }
            return nil
        }
    }

    func endRecording() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let recordingMouseMonitor { NSEvent.removeMonitor(recordingMouseMonitor) }
        recordingMouseMonitor = nil
        recording = nil
        register()
    }
}

// MARK: - Settings window

final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 780, height: 540),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "XShot Settings"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            // Translucent sidebar; the detail side paints its own solid background.
            let glass = NSVisualEffectView()
            glass.material = .sidebar
            glass.blendingMode = .behindWindow
            glass.state = .active
            let host = NSHostingView(rootView: SettingsView())
            host.frame = glass.bounds
            host.autoresizingMask = [.width, .height]
            glass.addSubview(host)
            w.contentView = glass
            w.setContentSize(CGSize(width: 780, height: 540))
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { Hotkeys.shared.endRecording() }
    func windowDidResignKey(_ notification: Notification) { Hotkeys.shared.endRecording() }
}

private enum SettingsPane: String, CaseIterable, Identifiable {
    case general, capture, recording, shortcuts, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .capture: return "Capture"
        case .recording: return "Recording"
        case .shortcuts: return "Shortcuts"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .capture: return "viewfinder"
        case .recording: return "record.circle"
        case .shortcuts: return "keyboard"
        case .about: return "info.circle"
        }
    }
}

/// Sidebar of sections on the left, the chosen section's grouped settings on the right.
private struct SettingsView: View {
    @State private var pane = SettingsPane.general
    @ObservedObject var hotkeys = Hotkeys.shared
    @ObservedObject var updater = Updater.shared
    @AppStorage("copyAfterCapture") private var copyAfterCapture = true
    @AppStorage("magnifier") private var magnifier = false
    @AppStorage("mic") private var mic = false
    @AppStorage("systemAudio") private var systemAudio = true
    @AppStorage("clicks") private var clicks = true
    @AppStorage("camera") private var camera = false
    @AppStorage("stackOnRight") private var stackOnRight = true
    @AppStorage("stackTimeout") private var stackTimeout = 8.0
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPane.allCases) { item in
                    Button { pane = item } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.symbol).font(.system(size: 13, weight: .medium)).frame(width: 20)
                            Text(item.title).font(.system(size: 13, weight: .medium))
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .foregroundStyle(pane == item ? Color.white : Color.primary)
                        .background(pane == item ? Color.accentColor : .clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.top, 54)
            .frame(width: 196)

            VStack(alignment: .leading, spacing: 0) {
                Text(pane.title)
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.leading, 28)
                    .frame(height: 52)
                Form { content }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: 780, height: 540)
        .ignoresSafeArea()
        .onChange(of: pane) { _, _ in hotkeys.endRecording() }
    }

    @ViewBuilder
    private var content: some View {
        switch pane {
        case .general:
            Section("Startup") {
                Toggle("Launch XShot at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                            showError("Could not change the login item", error)
                        }
                    }
            }
            Section("Captures") {
                Toggle("Copy screenshots and recordings to the clipboard", isOn: $copyAfterCapture)
                LabeledContent("Captures folder") {
                    Button("Show in Finder") { NSWorkspace.shared.open(Library.shared.root) }
                }
            }

        case .capture:
            Section("Selection") {
                Toggle(isOn: $magnifier) {
                    Text("Show magnifier")
                    Text("A zoomed view of the pixels under the cursor while selecting an area.")
                }
            }
            Section("Preview") {
                Picker("Show preview in", selection: $stackOnRight) {
                    Text("Bottom right").tag(true)
                    Text("Bottom left").tag(false)
                }
                Picker("Hide preview after", selection: $stackTimeout) {
                    Text("5 seconds").tag(5.0)
                    Text("8 seconds").tag(8.0)
                    Text("15 seconds").tag(15.0)
                    Text("30 seconds").tag(30.0)
                    Text("Never").tag(0.0)
                }
            }

        case .recording:
            Section("Audio") {
                Toggle("Microphone", isOn: $mic)
                Toggle("System audio", isOn: $systemAudio)
            }
            Section("Picture") {
                Toggle("Show mouse clicks", isOn: $clicks)
                Toggle(isOn: $camera) {
                    Text("Camera bubble")
                    Text("A round camera preview that stays on screen and is part of the recording.")
                }
                .onChange(of: camera) { _, on in
                    if on {
                        Task { @MainActor in await CameraBubble.shared.show() }
                    } else {
                        CameraBubble.shared.hide()
                    }
                }
            }

        case .shortcuts:
            Section {
                ForEach(HotkeyAction.allCases) { action in
                    LabeledContent(action.title) { ShortcutField(action: action) }
                }
            } footer: {
                HStack {
                    Text("Click a shortcut, then press the new keys or a middle or side mouse button. Delete removes it, Esc cancels.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") { hotkeys.restoreDefaults() }
                }
                .padding(.top, 4)
            }

        case .about:
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("XShot").font(.system(size: 17, weight: .semibold))
                        Text("Version \(updater.version)").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("Updates") {
                if updater.isAvailable {
                    Toggle("Check for updates automatically",
                           isOn: Binding(get: { updater.automaticallyChecks }, set: { updater.automaticallyChecks = $0 }))
                    LabeledContent("Updates") { Button("Check Now") { updater.checkForUpdates() } }
                } else {
                    Text("This is a development build, updates are off.").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ShortcutField: View {
    let action: HotkeyAction
    @ObservedObject var hotkeys = Hotkeys.shared

    var body: some View {
        let recording = hotkeys.recording == action
        let shortcut = hotkeys.shortcuts[action]
        HStack(spacing: 6) {
            Button {
                if recording { hotkeys.endRecording() } else { hotkeys.beginRecording(action) }
            } label: {
                Text(recording ? "Press keys or button…" : (shortcut?.display ?? "None"))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(recording ? Color.white : (shortcut == nil ? Color.secondary : Color.primary))
                    .frame(minWidth: 92)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                    .background(recording ? Color.accentColor : Color.primary.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { hotkeys.set(nil, for: action) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .opacity(shortcut == nil || recording ? 0 : 1)
            .help("Remove shortcut")
        }
    }
}
