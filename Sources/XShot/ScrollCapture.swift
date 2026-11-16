import AppKit
import SwiftUI

/// Joins frames of the same screen area, taken while the content scrolls down, into one tall image.
/// Works on a narrow grayscale copy of each frame: it finds how many rows the content moved and
/// appends only the new rows. Rows that stay put (sticky headers and footers) are kept out of the match.
final class Stitcher {
    enum Result: Equatable { case first, appended(Int), unchanged, noMatch }

    private let cols = 48
    private var width = 0
    private var height = 0
    private var strips: [CGImage] = []
    private var committed = 0
    private var prevFrame: CGImage?
    private var prevGray: [UInt8] = []
    /// Rows of `prevFrame` that are already in `strips`.
    private var coveredTo = 0

    var currentHeight: Int { committed + (prevFrame == nil ? 0 : height - coveredTo) }

    func add(_ frame: CGImage) -> Result {
        guard let gray = Self.gray(frame, cols: cols) else { return .noMatch }
        guard prevFrame != nil, frame.width == width, frame.height == height else {
            width = frame.width
            height = frame.height
            strips = []
            committed = 0
            coveredTo = 0
            prevFrame = frame
            prevGray = gray
            return .first
        }

        let h = height, c = cols
        func rowsEqual(_ row: Int) -> Bool {
            var sum = 0
            let base = row * c
            for x in 0..<c { sum += abs(Int(prevGray[base + x]) - Int(gray[base + x])) }
            return sum <= c * 2
        }
        var top = 0
        while top < h, rowsEqual(top) { top += 1 }
        if top == h { return .unchanged }
        var bottom = 0
        while bottom < h - top, rowsEqual(h - 1 - bottom) { bottom += 1 }

        let regionEnd = h - bottom
        let region = regionEnd - top
        let minOverlap = max(24, region / 8)
        guard region > minOverlap + 1 else { return .noMatch }

        // Row-to-row change in the new frame; flat areas cannot be matched reliably.
        var activity = [Int](repeating: 0, count: h + 1)
        gray.withUnsafeBufferPointer { g in
            for y in 0..<(h - 1) {
                var sum = 0
                for x in 0..<c { sum += abs(Int(g[y * c + x]) - Int(g[(y + 1) * c + x])) }
                activity[y + 1] = activity[y] + sum
            }
            activity[h] = activity[h - 1]
        }

        var bestOffset = 0
        var bestScore = Double.infinity
        prevGray.withUnsafeBufferPointer { p in
            gray.withUnsafeBufferPointer { g in
                for d in 1...(region - minOverlap) {
                    let overlap = region - d
                    let step = overlap > 400 ? 2 : 1
                    let rows = (overlap + step - 1) / step
                    let budget = bestScore.isFinite ? Int(bestScore * Double(rows * c)) : Int.max
                    var sum = 0
                    var y = 0
                    while y < overlap {
                        let a = (top + d + y) * c, b = (top + y) * c
                        for x in 0..<c { sum += abs(Int(p[a + x]) - Int(g[b + x])) }
                        if sum > budget { break }
                        y += step
                    }
                    guard y >= overlap else { continue }
                    let texture = Double(activity[top + overlap] - activity[top]) / Double(overlap * c)
                    guard texture > 0.4 else { continue }
                    let score = Double(sum) / Double(rows * c)
                    if score < bestScore {
                        bestScore = score
                        bestOffset = d
                    }
                }
            }
        }
        guard bestOffset > 0, bestScore < 3.5, let prev = prevFrame else { return .noMatch }

        // Make sure everything up to the static footer of the previous frame is kept, then move on.
        if coveredTo < regionEnd {
            append(prev, from: coveredTo, to: regionEnd)
            coveredTo = regionEnd
        }
        coveredTo = max(0, coveredTo - bestOffset)
        prevFrame = frame
        prevGray = gray
        return .appended(bestOffset)
    }

    private func append(_ image: CGImage, from: Int, to: Int) {
        guard to > from, let strip = image.cropping(to: CGRect(x: 0, y: from, width: width, height: to - from)) else { return }
        strips.append(strip)
        committed += to - from
    }

    func finish() -> CGImage? {
        guard let last = prevFrame else { return nil }
        append(last, from: coveredTo, to: height)
        coveredTo = height
        var space = CGColorSpace(name: CGColorSpace.sRGB)!
        if let s = last.colorSpace, s.model == .rgb, s.supportsOutput { space = s }
        guard committed > 0,
              let ctx = CGContext(data: nil, width: width, height: committed, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var y = committed
        for strip in strips {
            y -= strip.height
            ctx.draw(strip, in: CGRect(x: 0, y: y, width: strip.width, height: strip.height))
        }
        return ctx.makeImage()
    }

    /// `cols` × height grayscale bytes, top row first.
    private static func gray(_ image: CGImage, cols: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: cols * image.height)
        let ok = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: cols, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: cols, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: cols, height: image.height))
            return true
        }
        return ok ? data : nil
    }
}

/// Watches a screen area while the user scrolls it and builds the long screenshot.
final class ScrollCaptureSession: ObservableObject {
    @Published var height = 0
    @Published var tooFast = false

    private let screen: NSScreen
    private let rect: CGRect
    private var completion: ((CGImage?) -> Void)?
    private let stitcher = Stitcher()
    private var task: Task<Void, Never>?
    private var border: NSWindow?
    private var panel: NSPanel?

    init(screen: NSScreen, rect: CGRect, completion: @escaping (CGImage?) -> Void) {
        self.screen = screen
        self.rect = rect
        self.completion = completion
    }

    @MainActor
    func start() {
        border = BorderWindow.make(screen: screen, localRect: rect, color: .systemBlue)
        border?.orderFrontRegardless()
        showPanel()

        let screen = self.screen, rect = self.rect, stitcher = self.stitcher
        task = Task { @MainActor [weak self] in
            guard let filter = try? await ScreenCapturer.displayFilter(for: screen) else {
                self?.end(save: false)
                return
            }
            var misses = 0
            while !Task.isCancelled {
                if let frame = try? await ScreenCapturer.capture(filter: filter, rect: rect) {
                    let result = await Task.detached(priority: .userInitiated) { stitcher.add(frame) }.value
                    if result == .noMatch { misses += 1 } else if result != .unchanged { misses = 0 }
                    self?.height = stitcher.currentHeight
                    self?.tooFast = misses >= 3
                }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }
    }

    @MainActor
    func end(save: Bool) {
        guard let completion else { return }
        self.completion = nil
        border?.orderOut(nil)
        panel?.orderOut(nil)
        let task = self.task, stitcher = self.stitcher
        task?.cancel()
        Task { @MainActor in
            await task?.value
            completion(save ? stitcher.finish() : nil)
        }
    }

    @MainActor
    private func showPanel() {
        let size = CGSize(width: 380, height: 52)
        let area = screen.cocoaRect(fromLocalTopLeft: rect)
        let visible = screen.visibleFrame
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.minY - size.height - 12)
        if origin.y < visible.minY + 4 { origin.y = area.maxY + 12 }
        if origin.y + size.height > visible.maxY { origin.y = visible.maxY - size.height - 8 }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)

        let p = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: ScrollPanel(session: self))
        p.orderFrontRegardless()
        panel = p
    }
}

private struct ScrollPanel: View {
    @ObservedObject var session: ScrollCaptureSession

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(session.tooFast ? "Lost track — scroll back up a bit" : "Scroll down slowly")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(session.tooFast ? Color.orange : Color.primary)
                Text("\(session.height) px captured").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { session.end(save: false) }.buttonStyle(.glass).buttonBorderShape(.capsule)
            Button("Done") { session.end(save: true) }.buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .frame(width: 380, height: 52)
        .glassEffect(.regular, in: Capsule())
    }
}
