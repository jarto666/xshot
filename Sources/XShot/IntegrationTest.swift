import AppKit
import AVFoundation

/// `open XShot.app --args --integration-test <dir>`: runs the real capture and recording paths
/// (they need the app's own Screen Recording permission), writes `report.txt` to <dir>, then quits.
/// Test items are removed from the library afterwards.
enum IntegrationTest {
    @MainActor
    static func run(outputDir: URL) async {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        var lines: [String] = []
        var created: [LibraryItem] = []
        func log(_ s: String) {
            lines.append(s)
            try? lines.joined(separator: "\n").write(to: outputDir.appendingPathComponent("report.txt"),
                                                     atomically: true, encoding: .utf8)
        }
        defer {
            created.forEach { try? FileManager.default.removeItem(at: $0.dir) }
            Library.shared.reload()
            PreviewStack.shared.clear()
            log("DONE")
            NSApp.terminate(nil)
        }

        let granted = CGPreflightScreenCaptureAccess()
        log("screen recording permission: \(granted ? "granted" : "NOT GRANTED")")
        guard granted else { return }

        let screen = NSScreen.main ?? NSScreen.screens[0]
        let scale = screen.backingScaleFactor

        do {
            let full = try await ScreenCapturer.captureDisplay(screen: screen)
            let expected = "\(Int(screen.frame.width * scale))x\(Int(screen.frame.height * scale))"
            log("display capture: \(full.width)x\(full.height) (expected \(expected))")
            if let thumb = ImageFiles.thumbnail(of: full, maxSide: 900) {
                ImageFiles.write(thumb, to: outputDir.appendingPathComponent("display.jpg"), type: .jpeg)
            }
        } catch { log("display capture: FAILED \(error)") }

        let rect = CGRect(x: 100, y: 100, width: 400, height: 300)
        do {
            let area = try await ScreenCapturer.captureDisplay(screen: screen, rect: rect)
            log("area capture: \(area.width)x\(area.height) (expected \(Int(400 * scale))x\(Int(300 * scale)))")
            if let item = Library.shared.addImage(area) {
                created.append(item)
                ItemActions.copy(item)
                let onClipboard = NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil)
                log("library + clipboard: file \(FileManager.default.fileExists(atPath: item.fileURL.path)), thumb \(FileManager.default.fileExists(atPath: item.thumbURL.path)), clipboard image \(onClipboard)")
                PreviewStack.shared.push(item)

                // Edit round trip: annotate, commit, reload.
                if let original = ImageFiles.load(item.originalURL) {
                    let model = EditorModel(item: item, original: original, doc: Library.shared.loadDoc(item))
                    model.checkpoint()
                    model.doc.annotations.append(Annotation(kind: .arrow, start: CGPoint(x: 40, y: 40),
                                                            end: CGPoint(x: 300, y: 200), color: RGBA.palette[0], width: 8))
                    model.doc.background.enabled = true
                    model.commit()
                    let reloaded = Library.shared.loadDoc(item)
                    let out = ImageFiles.load(item.fileURL)
                    log("edit round trip: annotations \(reloaded.annotations.count), output \(out?.width ?? 0)x\(out?.height ?? 0), original kept \(ImageFiles.load(item.originalURL)?.width == area.width)")
                }
            } else { log("library: addImage FAILED") }
        } catch { log("area capture: FAILED \(error)") }

        if let window = WindowInfo.onScreen().first {
            do {
                let image = try await ScreenCapturer.captureWindow(id: window.id)
                log("window capture: \(image.width)x\(image.height) for a \(Int(window.frame.width))x\(Int(window.frame.height)) pt window")
            } catch { log("window capture: FAILED \(error)") }
        } else { log("window capture: no windows on screen") }

        // Scroll capture loop on a static area: frames must keep coming and report "unchanged".
        do {
            let filter = try await ScreenCapturer.displayFilter(for: screen)
            let stitcher = Stitcher()
            var results: [Stitcher.Result] = []
            let started = Date()
            for _ in 0..<5 { results.append(stitcher.add(try await ScreenCapturer.capture(filter: filter, rect: rect))) }
            log("scroll loop: 5 frames in \(String(format: "%.2f", Date().timeIntervalSince(started)))s, results \(results), height \(stitcher.finish()?.height ?? 0)")
        } catch { log("scroll loop: FAILED \(error)") }

        // Recording: 3 seconds of an area with system audio, no microphone or camera prompts.
        let before = Library.shared.items.first?.id
        let (mic, camera, audio) = (Settings.mic, Settings.camera, Settings.systemAudio)
        Settings.mic = false; Settings.camera = false; Settings.systemAudio = true
        let recorder = RecordingController.shared
        await recorder.start(screen: screen, rect: CGRect(x: 100, y: 100, width: 640, height: 400))
        log("recording started: \(recorder.isRecording)")
        if recorder.isRecording {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await recorder.stop()
            if let item = Library.shared.items.first, item.id != before, item.meta.kind == .video {
                created.append(item)
                let asset = AVURLAsset(url: item.fileURL)
                let duration = (try? await asset.load(.duration))?.seconds ?? 0
                let video = (try? await asset.loadTracks(withMediaType: .video)) ?? []
                let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                let size = (try? await video.first?.load(.naturalSize)) ?? .zero
                let bytes = (try? FileManager.default.attributesOfItem(atPath: item.fileURL.path)[.size] as? Int) ?? 0
                log("recording: \(String(format: "%.2f", duration))s, video \(Int(size.width))x\(Int(size.height)), audio tracks \(audioTracks.count), \(bytes / 1024) KB, thumb \(FileManager.default.fileExists(atPath: item.thumbURL.path))")

                let gif = outputDir.appendingPathComponent("test.gif")
                try? FileManager.default.removeItem(at: gif)
                do {
                    try await VideoModel.makeGIF(from: item.fileURL, range: nil, to: gif)
                    let gifBytes = (try? FileManager.default.attributesOfItem(atPath: gif.path)[.size] as? Int) ?? 0
                    let frames = CGImageSourceCreateWithURL(gif as CFURL, nil).map(CGImageSourceGetCount) ?? 0
                    log("gif export: \(frames) frames, \(gifBytes / 1024) KB")
                } catch { log("gif export: FAILED \(error)") }

                if let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) {
                    let out = outputDir.appendingPathComponent("trim.mp4")
                    try? FileManager.default.removeItem(at: out)
                    session.timeRange = CMTimeRange(start: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                    duration: CMTime(seconds: 1.5, preferredTimescale: 600))
                    do {
                        try await session.export(to: out, as: .mp4)
                        let d = (try? await AVURLAsset(url: out).load(.duration))?.seconds ?? 0
                        log("trim export: \(String(format: "%.2f", d))s (expected 1.50)")
                    } catch { log("trim export: FAILED \(error)") }
                }
            } else {
                log("recording: NO FILE in library")
            }
        }
        Settings.mic = mic; Settings.camera = camera; Settings.systemAudio = audio
    }

    /// `--ui-snapshots <dir>`: opens the editor, history and stack on sample captures and saves a picture
    /// of each XShot window, so the interface can be reviewed without driving the mouse.
    @MainActor
    static func snapshots(outputDir: URL) async {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        var created: [LibraryItem] = []
        for seed in [UInt64(3), 5, 9] {
            if let item = Library.shared.addImage(SelfTest.makePage(width: 1600, height: 1000, seed: seed)) {
                created.append(item)
                PreviewStack.shared.push(item)
            }
        }
        if let first = created.first, let original = ImageFiles.load(first.originalURL) {
            var doc = EditDocument()
            doc.annotations = [
                Annotation(kind: .arrow, start: CGPoint(x: 300, y: 250), end: CGPoint(x: 700, y: 480),
                           color: RGBA.palette[0], width: 8),
                Annotation(kind: .rect, start: CGPoint(x: 820, y: 200), end: CGPoint(x: 1300, y: 520),
                           color: RGBA.palette[4], width: 8),
                Annotation(kind: .counter, start: CGPoint(x: 300, y: 700), end: CGPoint(x: 300, y: 700),
                           color: RGBA.palette[0], width: 8, number: 1),
            ]
            doc.background.enabled = true
            if let rendered = Renderer(original: original).export(doc) {
                Library.shared.updateImage(first, rendered: rendered, doc: doc)
            }
            EditorWindows.shared.open(first)
        }
        HistoryWindow.shared.show()
        SettingsWindow.shared.show()
        let hud = RecordingHUD()
        UserDefaults.standard.removeObject(forKey: "hudOrigin")
        hud.show(on: NSScreen.main ?? NSScreen.screens[0], startedAt: Date().addingTimeInterval(-83))
        try? await Task.sleep(nanoseconds: 1_500_000_000)

        if let content = try? await ScreenCapturer.content() {
            let own = content.windows.filter { $0.owningApplication?.processID == getpid() && $0.frame.width > 100 }
            UserDefaults.standard.removeObject(forKey: "hudOrigin")
            for (i, window) in own.enumerated() {
                if let image = try? await ScreenCapturer.captureWindow(id: window.windowID) {
                    ImageFiles.write(image, to: outputDir.appendingPathComponent("window-\(i).png"))
                }
            }
        }
        created.forEach { try? FileManager.default.removeItem(at: $0.dir) }
        try? "DONE".write(to: outputDir.appendingPathComponent("done.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}
