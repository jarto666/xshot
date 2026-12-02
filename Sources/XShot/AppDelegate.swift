import AppKit
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let recorder = RecordingController.shared
    private var selection: SelectionController?
    private var scrollSession: ScrollCaptureSession?
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        buildMenu()
        recorder.onChange = { [weak self] in self?.refreshStatus() }
        refreshStatus()

        Hotkeys.shared.handlers = [
            .captureArea: { [weak self] in self?.captureArea() },
            .captureScroll: { [weak self] in self?.captureScroll() },
            .recordArea: { [weak self] in self?.recordArea() },
            .recordScreen: { [weak self] in self?.recordScreen() },
            .history: { [weak self] in self?.showHistory() },
        ]
        Hotkeys.shared.start()

        // Debug: `--capture-window <window id> <out.png>` saves a picture of any window, then quits.
        if let i = CommandLine.arguments.firstIndex(of: "--capture-window"), CommandLine.arguments.count > i + 2,
           let id = UInt32(CommandLine.arguments[i + 1]) {
            let out = URL(fileURLWithPath: CommandLine.arguments[i + 2])
            Task { @MainActor in
                if CGPreflightScreenCaptureAccess(), let image = try? await ScreenCapturer.captureWindow(id: id) {
                    ImageFiles.write(image, to: out)
                } else {
                    try? "FAILED".write(to: out.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
                }
                NSApp.terminate(nil)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--ui-snapshots"), CommandLine.arguments.count > i + 1 {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            Task { @MainActor in await IntegrationTest.snapshots(outputDir: dir) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--integration-test"), CommandLine.arguments.count > i + 1 {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            Task { @MainActor in await IntegrationTest.run(outputDir: dir) }
            return
        }
        if Settings.camera { Task { @MainActor in await CameraBubble.shared.show() } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Menus

    /// A menu bar app has no visible main menu, but text fields still need it for ⌘C / ⌘V / ⌘Z.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu?.addItem(withTitle: "Quit XShot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    private func buildMenu() {
        menu.delegate = self
        func add(_ title: String, _ symbol: String, _ action: Selector, hotkey: HotkeyAction? = nil, tag: Int = 0) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
            item.tag = tag
            item.representedObject = hotkey?.rawValue
            menu.addItem(item)
        }
        add("Capture Area or Window", "viewfinder", #selector(captureArea), hotkey: .captureArea)
        add("Capture Full Screen", "macwindow", #selector(captureFullScreen))
        add("Scrolling Capture", "arrow.up.and.down.text.horizontal", #selector(captureScroll), hotkey: .captureScroll)
        menu.addItem(.separator())
        add("Record Area or Window", "record.circle", #selector(recordArea), hotkey: .recordArea)
        add("Record Full Screen", "menubar.dock.rectangle", #selector(recordScreen), hotkey: .recordScreen)
        menu.addItem(.separator())
        add("Microphone", "mic", #selector(toggleSetting(_:)), tag: 1)
        add("System Audio", "speaker.wave.2", #selector(toggleSetting(_:)), tag: 2)
        add("Show Mouse Clicks", "cursorarrow.click.2", #selector(toggleSetting(_:)), tag: 3)
        add("Camera Bubble", "person.crop.circle", #selector(toggleSetting(_:)), tag: 4)
        menu.addItem(.separator())
        add("History", "clock.arrow.circlepath", #selector(showHistory), hotkey: .history)
        add("Clear Stack", "square.stack.3d.up.slash", #selector(clearStack))
        add("Copy Captures to Clipboard", "doc.on.clipboard", #selector(toggleSetting(_:)), tag: 5)
        menu.addItem(.separator())
        add("Settings…", "gearshape", #selector(showSettings))
        if Updater.shared.isAvailable {
            add("Check for Updates…", "arrow.triangle.2.circlepath", #selector(checkForUpdates))
        }
        add("Quit XShot", "power", #selector(quit))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            // Show the current global shortcut next to its command.
            if let raw = item.representedObject as? String, let action = HotkeyAction(rawValue: raw) {
                let shortcut = Hotkeys.shared.shortcuts[action]
                item.keyEquivalent = shortcut.map { $0.key.count == 1 ? $0.key.lowercased() : "" } ?? ""
                item.keyEquivalentModifierMask = shortcut?.flags ?? []
            }
            switch item.tag {
            case 1: item.state = Settings.mic ? .on : .off
            case 2: item.state = Settings.systemAudio ? .on : .off
            case 3: item.state = Settings.clicks ? .on : .off
            case 4: item.state = Settings.camera ? .on : .off
            case 5: item.state = Settings.copyAfterCapture ? .on : .off
            default: break
            }
        }
    }

    /// The app mark for the menu bar: the X made of four viewfinder corners, as a template image.
    private static let menuBarIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let c: CGFloat = 9, gap: CGFloat = 2.6, arm: CGFloat = 4.6
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(1.7)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for (dx, dy) in [(CGFloat(0), CGFloat(1)), (0, -1), (1, 0), (-1, 0)] {
                let tip = CGPoint(x: c + dx * gap, y: c + dy * gap)
                ctx.move(to: CGPoint(x: tip.x + dx * arm - dy * arm, y: tip.y + dy * arm + dx * arm))
                ctx.addLine(to: tip)
                ctx.addLine(to: CGPoint(x: tip.x + dx * arm + dy * arm, y: tip.y + dy * arm - dx * arm))
            }
            ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: c - 1.1, y: c - 1.1, width: 2.2, height: 2.2))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "XShot"
        return image
    }()

    /// Idle: an icon with the menu. Recording: a red timer that stops the recording on click.
    private func refreshStatus() {
        guard let button = statusItem.button else { return }
        timer?.invalidate()
        timer = nil
        if recorder.isRecording {
            statusItem.menu = nil
            button.target = self
            button.action = #selector(stopRecording)
            button.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
            button.contentTintColor = .systemRed
            button.imagePosition = .imageLeft
            updateTimerTitle()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateTimerTitle() }
        } else {
            button.image = Self.menuBarIcon
            button.contentTintColor = nil
            button.title = ""
            button.imagePosition = .imageOnly
            button.action = nil
            statusItem.menu = menu
        }
    }

    private func updateTimerTitle() {
        let seconds = Int(Date().timeIntervalSince(recorder.startedAt ?? Date()))
        statusItem.button?.title = String(format: " %d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: Actions

    @objc private func captureArea() { beginSelection(.screenshot) }
    @objc private func captureScroll() { beginSelection(.scroll) }

    @objc private func captureFullScreen() {
        guard Permissions.ensureScreenCapture() else { return }
        let screen = NSScreen.withMouse
        Task { @MainActor in
            // Give the menu time to close so it is not in the picture.
            try? await Task.sleep(nanoseconds: 250_000_000)
            do { self.deliver(try await ScreenCapturer.captureDisplay(screen: screen)) } catch {
                showError("Could not capture the screen", error)
            }
        }
    }

    @objc private func recordArea() {
        if recorder.isRecording { stopRecording() } else { beginSelection(.record) }
    }

    @objc private func recordScreen() {
        if recorder.isRecording { return stopRecording() }
        guard Permissions.ensureScreenCapture() else { return }
        let screen = NSScreen.withMouse
        Task { @MainActor in await self.recorder.start(screen: screen, rect: nil) }
    }

    @objc private func stopRecording() {
        Task { @MainActor in await self.recorder.stop() }
    }

    @objc private func showHistory() { HistoryWindow.shared.show() }
    @objc private func showSettings() { SettingsWindow.shared.show() }
    @objc private func checkForUpdates() { Updater.shared.checkForUpdates() }
    @objc private func clearStack() { PreviewStack.shared.clear() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleSetting(_ sender: NSMenuItem) {
        switch sender.tag {
        case 1: Settings.mic.toggle()
        case 2: Settings.systemAudio.toggle()
        case 3: Settings.clicks.toggle()
        case 4:
            Settings.camera.toggle()
            if Settings.camera {
                Task { @MainActor in await CameraBubble.shared.show() }
            } else {
                CameraBubble.shared.hide()
            }
        case 5: Settings.copyAfterCapture.toggle()
        default: break
        }
    }

    // MARK: Capture flow

    private func beginSelection(_ mode: SelectionMode) {
        guard selection == nil, scrollSession == nil, !recorder.isRecording,
              Permissions.ensureScreenCapture() else { return }
        let controller = SelectionController(mode: mode) { [weak self] result in
            self?.selection = nil
            if let result { self?.handle(result, mode: mode) }
        }
        selection = controller
        Task { @MainActor in await controller.start() }
    }

    private func handle(_ result: SelectionResult, mode: SelectionMode) {
        Task { @MainActor in
            switch mode {
            case .screenshot:
                var image: CGImage?
                if let id = result.windowID { image = try? await ScreenCapturer.captureWindow(id: id) }
                if image == nil { image = result.croppedFrozen }
                if image == nil { image = try? await ScreenCapturer.captureDisplay(screen: result.screen, rect: result.rect) }
                if let image { self.deliver(image) } else { showError("Could not capture the selection") }

            case .record:
                await self.recorder.start(screen: result.screen, rect: result.rect)

            case .scroll:
                let session = ScrollCaptureSession(screen: result.screen, rect: result.rect) { [weak self] image in
                    self?.scrollSession = nil
                    if let image { self?.deliver(image) }
                }
                self.scrollSession = session
                session.start()
            }
        }
    }

    private func deliver(_ image: CGImage) {
        // Clipboard first: saving a full-screen PNG takes a moment, and a paste right after the
        // capture must already get the picture.
        if Settings.copyAfterCapture { ItemActions.copy(image: image) }
        guard let item = Library.shared.addImage(image) else {
            showError("Could not save the screenshot")
            return
        }
        PreviewStack.shared.push(item)
    }
}
