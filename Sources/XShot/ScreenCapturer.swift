import AppKit
import ScreenCaptureKit

enum CaptureError: Error { case displayNotFound, windowNotFound }

enum ScreenCapturer {
    static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    /// A filter for the whole display that leaves out XShot's own windows
    /// (except the ones listed in `keeping`, e.g. the camera bubble).
    static func displayFilter(for screen: NSScreen, keeping windowNumbers: [Int] = []) async throws -> SCContentFilter {
        let content = try await content()
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
            throw CaptureError.displayNotFound
        }
        let own = content.applications.filter { $0.processID == getpid() }
        let kept = content.windows.filter { windowNumbers.contains(Int($0.windowID)) }
        return SCContentFilter(display: display, excludingApplications: own, exceptingWindows: kept)
    }

    /// `rect` is in screen-local points with a top-left origin; nil captures the whole display.
    static func capture(filter: SCContentFilter, rect: CGRect?) async throws -> CGImage {
        let scale = CGFloat(filter.pointPixelScale)
        let r = rect ?? CGRect(origin: .zero, size: filter.contentRect.size)
        let cfg = SCStreamConfiguration()
        if rect != nil { cfg.sourceRect = r }
        cfg.width = max(1, Int((r.width * scale).rounded()))
        cfg.height = max(1, Int((r.height * scale).rounded()))
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    static func captureDisplay(screen: NSScreen, rect: CGRect? = nil) async throws -> CGImage {
        try await capture(filter: displayFilter(for: screen), rect: rect)
    }

    /// Whole-display captures of several screens at once, from a single content query, so the
    /// selection overlay comes up as fast as possible. A screen that fails comes back as nil.
    static func captureDisplays(_ screens: [NSScreen]) async -> [CGImage?] {
        guard let content = try? await content() else { return screens.map { _ in nil } }
        let own = content.applications.filter { $0.processID == getpid() }
        return await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (i, screen) in screens.enumerated() {
                guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { continue }
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                group.addTask { (i, try? await capture(filter: filter, rect: nil)) }
            }
            var out = [CGImage?](repeating: nil, count: screens.count)
            for await (i, image) in group { out[i] = image }
            return out
        }
    }

    /// Captures one window on its own, without whatever overlaps it.
    static func captureWindow(id: CGWindowID) async throws -> CGImage {
        let content = try await content()
        guard let window = content.windows.first(where: { $0.windowID == id }) else {
            throw CaptureError.windowNotFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let cfg = SCStreamConfiguration()
        cfg.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        cfg.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        cfg.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }
}
