import AppKit
import AVFoundation
import AVKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Recorder

final class RecordingController: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    static let shared = RecordingController()

    private(set) var isRecording = false
    private(set) var startedAt: Date?
    var onChange: (() -> Void)?

    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var url: URL?
    private var border: NSWindow?
    private var fileFinished = false
    private var discarding = false
    private let hud = RecordingHUD()

    /// `rect` is in screen-local points with a top-left origin; nil records the whole display.
    @MainActor
    func start(screen: NSScreen, rect: CGRect?) async {
        guard !isRecording else { return }
        do {
            var useMic = Settings.mic
            if useMic { useMic = await AVCaptureDevice.requestAccess(for: .audio) }
            if Settings.camera {
                await CameraBubble.shared.show()
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            let filter = try await ScreenCapturer.displayFilter(
                for: screen, keeping: CameraBubble.shared.windowNumber.map { [$0] } ?? [])
            let scale = CGFloat(filter.pointPixelScale)
            let area = rect ?? CGRect(origin: .zero, size: filter.contentRect.size)

            let cfg = SCStreamConfiguration()
            if rect != nil { cfg.sourceRect = area }
            cfg.width = Self.even(area.width * scale)
            cfg.height = Self.even(area.height * scale)
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            cfg.queueDepth = 6
            cfg.showsCursor = true
            cfg.showMouseClicks = Settings.clicks
            cfg.capturesAudio = Settings.systemAudio
            cfg.excludesCurrentProcessAudio = true
            cfg.captureMicrophone = useMic

            let file = FileManager.default.temporaryDirectory.appendingPathComponent("xshot-\(UUID().uuidString).mp4")
            let outCfg = SCRecordingOutputConfiguration()
            outCfg.outputURL = file
            outCfg.videoCodecType = .h264
            outCfg.outputFileType = .mp4

            let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
            let output = SCRecordingOutput(configuration: outCfg, delegate: self)
            try stream.addRecordingOutput(output)
            try await stream.startCapture()

            fileFinished = false
            self.stream = stream
            self.output = output
            self.url = file
            if let rect {
                border = BorderWindow.make(screen: screen, localRect: rect, color: .systemRed)
                border?.orderFrontRegardless()
            }
            isRecording = true
            startedAt = Date()
            discarding = false
            hud.show(on: screen, startedAt: startedAt ?? Date())
            onChange?()
        } catch {
            cleanup()
            showError("Could not start recording", error)
        }
    }

    @MainActor
    func stop(discard: Bool = false) async {
        guard isRecording, let stream else { return }
        discarding = discard
        isRecording = false
        onChange?()
        // The file is complete once the recording output reports it finished.
        try? await stream.stopCapture()
        for _ in 0..<50 where !fileFinished {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        await deliver()
    }

    @MainActor
    private func deliver() async {
        let file = url
        let discard = discarding
        cleanup()
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        if discard {
            try? FileManager.default.removeItem(at: file)
            return
        }
        if let item = await Library.shared.addFile(from: file, kind: .video) {
            if Settings.copyAfterCapture { ItemActions.copy(item) }
            PreviewStack.shared.push(item)
        } else {
            showError("The recording could not be saved")
        }
    }

    private func cleanup() {
        border?.orderOut(nil)
        border = nil
        hud.hide()
        stream = nil
        output = nil
        url = nil
        startedAt = nil
        isRecording = false
        if !Settings.camera { CameraBubble.shared.hide() }
        onChange?()
    }

    private static func even(_ v: CGFloat) -> Int { max(2, Int(v.rounded()) / 2 * 2) }

    // MARK: Delegates

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async { self.fileFinished = true }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        DispatchQueue.main.async { self.fileFinished = true }
    }

    /// The system ended the stream (display unplugged, "Stop Sharing" in the menu bar, …): keep what was recorded.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.isRecording else { return }
            self.isRecording = false
            try? await Task.sleep(nanoseconds: 500_000_000)
            await self.deliver()
        }
    }
}

// MARK: - Recording controls

/// The small floating bar shown while recording: timer, stop, discard.
/// Drag it anywhere, including another display; it remembers the spot and is never part of the recording.
final class RecordingHUD {
    private var panel: NSPanel?
    private static let size = CGSize(width: 196, height: 48)

    func show(on screen: NSScreen, startedAt: Date) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = DraggableHostingView(rootView: RecordingHUDView(startedAt: startedAt))
        panel.setContentSize(Self.size)
        var origin: CGPoint?
        if let saved = UserDefaults.standard.string(forKey: "hudOrigin") {
            let p = NSPointFromString(saved)
            let frame = CGRect(origin: p, size: Self.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { origin = p }
        }
        let visible = screen.visibleFrame
        panel.setFrameOrigin(origin ?? CGPoint(x: visible.midX - Self.size.width / 2, y: visible.minY + 28))
        panel.orderFrontRegardless()
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "hudOrigin")
        panel.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return p
    }
}

/// Lets the empty parts of a SwiftUI panel drag its window.
private final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct RecordingHUDView: View {
    let startedAt: Date

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                let seconds = max(0, Int(context.date.timeIntervalSince(startedAt)))
                HStack(spacing: 7) {
                    Circle().fill(.red).frame(width: 9, height: 9).opacity(seconds % 2 == 0 ? 1 : 0.35)
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                }
            }
            .allowsHitTesting(false)
            Spacer(minLength: 0)
            Button {
                Task { @MainActor in await RecordingController.shared.stop(discard: true) }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Stop and discard the recording")
            Button {
                Task { @MainActor in await RecordingController.shared.stop() }
            } label: {
                RoundedRectangle(cornerRadius: 3)
                    .fill(.white)
                    .frame(width: 11, height: 11)
                    .frame(width: 32, height: 32)
                    .background(.red, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Stop and save")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(width: 196, height: 48)
        .glassEffect(.regular, in: Capsule())
    }
}

// MARK: - Camera bubble

/// A round always-on-top camera preview. It is a normal window, so recordings pick it up.
final class CameraBubble {
    static let shared = CameraBubble()

    private var panel: NSPanel?
    private var session: AVCaptureSession?

    var windowNumber: Int? { panel?.isVisible == true ? panel?.windowNumber : nil }

    @MainActor
    func show() async {
        guard panel == nil else { return }
        guard await AVCaptureDevice.requestAccess(for: .video),
              let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            showError("Camera is not available",
                      nil)
            return
        }
        let session = AVCaptureSession()
        session.sessionPreset = .high
        guard session.canAddInput(input) else { return }
        session.addInput(input)

        let side: CGFloat = 200
        let visible = NSScreen.withMouse.visibleFrame
        // Opposite corner from the capture stack, so they never overlap.
        let x = Settings.stackOnRight ? visible.minX + 24 : visible.maxX - side - 24
        let frame = CGRect(x: x, y: visible.minY + 24, width: side, height: side)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                            defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = NSView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        view.wantsLayer = true
        view.layer?.cornerRadius = side / 2
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 3
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.layer?.insertSublayer(preview, at: 0)
        panel.contentView = view
        panel.orderFrontRegardless()

        self.panel = panel
        self.session = session
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
    }

    func hide() {
        let session = self.session
        DispatchQueue.global(qos: .userInitiated).async { session?.stopRunning() }
        self.session = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

// MARK: - Video viewer: trim, GIF, compress

final class VideoModel: ObservableObject {
    let item: LibraryItem
    let player: AVPlayer
    weak var playerView: AVPlayerView?
    @Published var busy: String?

    init(item: LibraryItem) {
        self.item = item
        self.player = AVPlayer(url: item.fileURL)
    }

    /// The range chosen with the trim handles, or the whole clip.
    private var selectedRange: CMTimeRange? {
        guard let current = player.currentItem else { return nil }
        let start = current.reversePlaybackEndTime.isNumeric ? current.reversePlaybackEndTime : .zero
        let end = current.forwardPlaybackEndTime.isNumeric ? current.forwardPlaybackEndTime : current.duration
        guard end.isNumeric, end > start else { return nil }
        return CMTimeRange(start: start, end: end)
    }

    func trim() {
        guard let playerView, playerView.canBeginTrimming else { return }
        playerView.beginTrimming { [weak self] result in
            guard result == .okButton, let self else { return }
            self.export(preset: AVAssetExportPresetHighestQuality, label: "Saving trimmed clip…")
        }
    }

    func compress() { export(preset: AVAssetExportPreset1280x720, label: "Compressing…") }

    private func export(preset: String, label: String) {
        guard busy == nil else { return }
        busy = label
        let range = selectedRange
        Task { @MainActor in
            defer { self.busy = nil }
            let asset = AVURLAsset(url: self.item.fileURL)
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { return }
            if let range { session.timeRange = range }
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("xshot-\(UUID().uuidString).mp4")
            do {
                try await session.export(to: out, as: .mp4)
                if let new = await Library.shared.addFile(from: out, kind: .video) { PreviewStack.shared.push(new) }
            } catch {
                showError("Export failed", error)
            }
        }
    }

    func exportGIF() {
        guard busy == nil else { return }
        busy = "Making GIF…"
        let range = selectedRange
        Task { @MainActor in
            defer { self.busy = nil }
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("xshot-\(UUID().uuidString).gif")
            do {
                try await Self.makeGIF(from: self.item.fileURL, range: range, to: out)
                if let new = await Library.shared.addFile(from: out, kind: .gif) { PreviewStack.shared.push(new) }
            } catch {
                showError("Could not make the GIF", error)
            }
        }
    }

    static func makeGIF(from url: URL, range: CMTimeRange?, to out: URL, fps: Double = 12,
                        maxSide: CGFloat = 800) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let range = range ?? CMTimeRange(start: .zero, duration: duration)
        let count = max(1, Int(range.duration.seconds * fps))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1 / fps, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1 / fps, preferredTimescale: 600)

        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
        // A screen recording has no frame while nothing changes, so a time can fail: repeat the last frame then.
        var last: CGImage?
        for i in 0..<count {
            let time = range.start + CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { last = image }
            if let last { CGImageDestinationAddImage(dest, last, frameProps) }
        }
        if last == nil {
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity
            let image = try await generator.image(at: range.start).image
            CGImageDestinationAddImage(dest, image, frameProps)
        }
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}

private struct PlayerRepresentable: NSViewRepresentable {
    let model: VideoModel

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = model.player
        view.controlsStyle = .floating
        model.playerView = view
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

private struct VideoView: View {
    @ObservedObject var model: VideoModel

    var body: some View {
        VStack(spacing: 0) {
            PlayerRepresentable(model: model)
            HStack(spacing: 8) {
                Button { model.trim() } label: { Label("Trim", systemImage: "timeline.selection") }
                Button { model.exportGIF() } label: { Label("GIF", systemImage: "photo.stack") }
                Button { model.compress() } label: { Label("720p", systemImage: "arrow.down.right.and.arrow.up.left") }
                if let busy = model.busy {
                    ProgressView().controlSize(.small).padding(.leading, 6)
                    Text(busy).foregroundStyle(.secondary)
                }
                Spacer()
                Button { ItemActions.copy(model.item) } label: { Label("Copy", systemImage: "doc.on.doc") }
                Button { ItemActions.saveAs(model.item) } label: { Label("Save", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.glassProminent)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .disabled(model.busy != nil)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .background(Color(white: 0.085))
        .ignoresSafeArea()
    }
}

final class VideoWindows: NSObject, NSWindowDelegate {
    static let shared = VideoWindows()
    private var windows: [UUID: (NSWindow, VideoModel)] = [:]

    func open(_ item: LibraryItem) {
        if windows[item.id] == nil {
            let model = VideoModel(item: item)
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame.size
            let w = CGFloat(max(item.meta.width, 640)) / 2, h = CGFloat(max(item.meta.height, 400)) / 2
            let fit = min(1, visible.width * 0.8 / w, (visible.height * 0.8 - 50) / h)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: max(520, w * fit), height: max(360, h * fit + 50)),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(white: 0.085, alpha: 1)
            window.title = item.meta.fileName
            window.isReleasedWhenClosed = false
            window.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
            window.contentView = NSHostingView(rootView: VideoView(model: model))
            window.center()
            window.delegate = self
            windows[item.id] = (window, model)
        }
        NSApp.activate(ignoringOtherApps: true)
        windows[item.id]?.0.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let raw = window.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
        windows[id]?.1.player.pause()
        windows[id] = nil
    }
}
