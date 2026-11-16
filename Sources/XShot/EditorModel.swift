import AppKit
import CoreImage

// MARK: - Document

struct RGBA: Codable, Equatable, Hashable {
    var r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1

    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var isLight: Bool { 0.299 * r + 0.587 * g + 0.114 * b > 0.7 }

    static let palette: [RGBA] = [
        RGBA(r: 0.96, g: 0.22, b: 0.22), RGBA(r: 1.0, g: 0.62, b: 0.04), RGBA(r: 1.0, g: 0.86, b: 0.1),
        RGBA(r: 0.2, g: 0.78, b: 0.35), RGBA(r: 0.04, g: 0.52, b: 1.0), RGBA(r: 0.69, g: 0.32, b: 0.87),
        RGBA(r: 1, g: 1, b: 1), RGBA(r: 0.07, g: 0.07, b: 0.08),
    ]
}

enum AnnotationKind: String, Codable {
    case arrow, line, rect, ellipse, text, counter, highlight, blur, pixelate, pen
}

/// All coordinates are pixels of the original image, top-left origin.
struct Annotation: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: AnnotationKind
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint] = []
    var color: RGBA
    var width: CGFloat
    var text = ""
    var number = 0

    var hasEndpoints: Bool { ![.text, .counter, .pen].contains(kind) }
    var fontSize: CGFloat { width * 6 }
    var counterRadius: CGFloat { width * 4.5 }

    var textAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: fontSize, weight: .bold), .foregroundColor: color.ns]
    }

    var bounds: CGRect {
        switch kind {
        case .text:
            return CGRect(origin: start, size: (text as NSString).size(withAttributes: textAttributes))
        case .counter:
            let r = counterRadius
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        case .pen:
            guard let first = points.first else { return .zero }
            return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        default:
            return CGRect(from: start, to: end)
        }
    }

    func hit(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        let t = tolerance + width
        switch kind {
        case .arrow, .line:
            return Self.distance(p, start, end) <= t
        case .pen:
            return zip(points, points.dropFirst()).contains { Self.distance(p, $0, $1) <= t }
        default:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    mutating func move(by d: CGSize) {
        start.x += d.width; start.y += d.height
        end.x += d.width; end.y += d.height
        points = points.map { CGPoint(x: $0.x + d.width, y: $0.y + d.height) }
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

struct Background: Codable, Equatable {
    var enabled = false
    var preset = 0
    /// Fraction of the longer image side.
    var padding: CGFloat = 0.07
    /// Fraction of the shorter image side.
    var corner: CGFloat = 0.02
    var shadow: CGFloat = 0.5

    static let presets: [(RGBA, RGBA)] = [
        (RGBA(r: 0.36, g: 0.42, b: 0.98), RGBA(r: 0.78, g: 0.36, b: 0.92)),
        (RGBA(r: 0.99, g: 0.55, b: 0.35), RGBA(r: 0.96, g: 0.27, b: 0.52)),
        (RGBA(r: 0.1, g: 0.75, b: 0.72), RGBA(r: 0.15, g: 0.45, b: 0.95)),
        (RGBA(r: 0.98, g: 0.83, b: 0.38), RGBA(r: 0.97, g: 0.5, b: 0.3)),
        (RGBA(r: 0.45, g: 0.85, b: 0.55), RGBA(r: 0.1, g: 0.6, b: 0.6)),
        (RGBA(r: 0.2, g: 0.22, b: 0.3), RGBA(r: 0.06, g: 0.07, b: 0.1)),
        (RGBA(r: 0.95, g: 0.95, b: 0.97), RGBA(r: 0.84, g: 0.86, b: 0.9)),
        (RGBA(r: 1, g: 1, b: 1), RGBA(r: 1, g: 1, b: 1)),
    ]
}

struct EditDocument: Codable, Equatable {
    var annotations: [Annotation] = []
    var crop: CGRect?
    var background = Background()
}

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, line, rect, ellipse, text, counter, highlight, blur, pixelate, pen, crop

    var id: String { rawValue }

    var kind: AnnotationKind? {
        switch self {
        case .select, .crop: return nil
        default: return AnnotationKind(rawValue: rawValue)
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        case .counter: return "1.circle"
        case .highlight: return "highlighter"
        case .blur: return "drop"
        case .pixelate: return "checkerboard.rectangle"
        case .pen: return "scribble"
        case .crop: return "crop"
        }
    }

    var key: Character {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .line: return "l"
        case .rect: return "r"
        case .ellipse: return "o"
        case .text: return "t"
        case .counter: return "n"
        case .highlight: return "h"
        case .blur: return "b"
        case .pixelate: return "x"
        case .pen: return "d"
        case .crop: return "c"
        }
    }

    var title: String { "\(rawValue.capitalized) (\(String(key).uppercased()))" }
}

// MARK: - Renderer

/// Draws a document over its original image. The same code paints the editor canvas and the exported file.
final class Renderer {
    let original: CGImage
    let size: CGSize
    private static let ci = CIContext()

    private lazy var blurred: CGImage? = filtered { $0.applyingGaussianBlur(sigma: max(8, Double(self.size.width) / 120)) }
    private lazy var pixelated: CGImage? = filtered {
        $0.applyingFilter("CIPixellate", parameters: [
            kCIInputScaleKey: max(10, Double(self.size.width) / 70),
            kCIInputCenterKey: CIVector(x: 0, y: 0),
        ])
    }

    init(original: CGImage) {
        self.original = original
        self.size = CGSize(width: original.width, height: original.height)
    }

    private func filtered(_ apply: (CIImage) -> CIImage) -> CGImage? {
        let input = CIImage(cgImage: original)
        return Self.ci.createCGImage(apply(input.clampedToExtent()), from: input.extent)
    }

    struct Geometry {
        let crop: CGRect
        let pad: CGFloat
        var canvas: CGSize { CGSize(width: crop.width + pad * 2, height: crop.height + pad * 2) }
    }

    /// `cropMode` shows the whole image without the backdrop, the way the crop tool needs it.
    func geometry(_ doc: EditDocument, cropMode: Bool) -> Geometry {
        let full = CGRect(origin: .zero, size: size)
        let crop = cropMode ? full : (doc.crop?.intersection(full) ?? full)
        let decorated = doc.background.enabled && !cropMode
        let pad = decorated ? (doc.background.padding * max(crop.width, crop.height)).rounded() : 0
        return Geometry(crop: crop, pad: pad)
    }

    /// `ctx` must have a top-left origin with one unit per canvas pixel.
    /// `shadowScale` is the context's scale, because shadows ignore the transform.
    func draw(_ doc: EditDocument, in ctx: CGContext, cropMode: Bool, shadowScale: CGFloat) {
        let g = geometry(doc, cropMode: cropMode)
        let bg = doc.background
        let decorated = bg.enabled && !cropMode
        let full = CGRect(origin: .zero, size: size)

        ctx.saveGState()
        if decorated {
            let (a, b) = Background.presets[min(max(bg.preset, 0), Background.presets.count - 1)]
            let canvas = CGRect(origin: .zero, size: g.canvas)
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                         colors: [a.cg, b.cg] as CFArray, locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: canvas)
                ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: canvas.maxX, y: canvas.maxY),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                ctx.restoreGState()
            }
        }
        ctx.translateBy(x: g.pad - g.crop.minX, y: g.pad - g.crop.minY)

        let radius = decorated ? min(bg.corner * min(g.crop.width, g.crop.height), min(g.crop.width, g.crop.height) / 2) : 0
        let frame = CGPath(roundedRect: g.crop, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if decorated, bg.shadow > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: bg.shadow * g.pad * 0.7 * shadowScale,
                          color: CGColor(gray: 0, alpha: 0.5))
            ctx.addPath(frame)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.addPath(frame)
        ctx.clip()
        drawFlipped(original, in: full, ctx)
        for annotation in doc.annotations { draw(annotation, in: ctx) }
        ctx.restoreGState()
    }

    func export(_ doc: EditDocument) -> CGImage? {
        let g = geometry(doc, cropMode: false)
        let w = Int(g.canvas.width.rounded()), h = Int(g.canvas.height.rounded())
        var space = CGColorSpace(name: CGColorSpace.sRGB)!
        if let s = original.colorSpace, s.model == .rgb, s.supportsOutput { space = s }
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        draw(doc, in: ctx, cropMode: false, shadowScale: 1)
        return ctx.makeImage()
    }

    private func drawFlipped(_ image: CGImage, in rect: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    private func withAppKit(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    func draw(_ a: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(a.color.cg)
        ctx.setFillColor(a.color.cg)
        ctx.setLineWidth(a.width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let rect = CGRect(from: a.start, to: a.end)

        switch a.kind {
        case .line:
            ctx.move(to: a.start)
            ctx.addLine(to: a.end)
            ctx.strokePath()

        case .arrow:
            let dx = a.end.x - a.start.x, dy = a.end.y - a.start.y
            let len = hypot(dx, dy)
            guard len > 0.5 else { return }
            let ux = dx / len, uy = dy / len
            let head = min(len * 0.6, max(a.width * 4.5, 14))
            let base = CGPoint(x: a.end.x - ux * head, y: a.end.y - uy * head)
            ctx.move(to: a.start)
            ctx.addLine(to: base)
            ctx.strokePath()
            ctx.setLineWidth(a.width * 0.5)
            ctx.move(to: a.end)
            ctx.addLine(to: CGPoint(x: base.x - uy * head * 0.5, y: base.y + ux * head * 0.5))
            ctx.addLine(to: CGPoint(x: base.x + uy * head * 0.5, y: base.y - ux * head * 0.5))
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)

        case .rect:
            let r = min(a.width, min(rect.width, rect.height) / 2)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.strokePath()

        case .ellipse:
            ctx.strokeEllipse(in: rect)

        case .highlight:
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(a.color.cg.copy(alpha: 0.45) ?? a.color.cg)
            ctx.fill(rect)

        case .blur, .pixelate:
            guard let image = a.kind == .blur ? blurred : pixelated else { return }
            ctx.clip(to: rect)
            drawFlipped(image, in: CGRect(origin: .zero, size: size), ctx)

        case .pen:
            guard let first = a.points.first else { return }
            ctx.move(to: first)
            a.points.dropFirst().forEach { ctx.addLine(to: $0) }
            ctx.strokePath()

        case .text:
            withAppKit(ctx) { (a.text as NSString).draw(at: a.start, withAttributes: a.textAttributes) }

        case .counter:
            let r = a.counterRadius
            ctx.fillEllipse(in: a.bounds)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: r * 1.15, weight: .bold),
                .foregroundColor: a.color.isLight ? NSColor.black : NSColor.white,
            ]
            let label = "\(a.number)" as NSString
            let s = label.size(withAttributes: attrs)
            withAppKit(ctx) {
                label.draw(at: CGPoint(x: a.start.x - s.width / 2, y: a.start.y - s.height / 2), withAttributes: attrs)
            }
        }
    }
}

// MARK: - Editor state

final class EditorModel: ObservableObject {
    let item: LibraryItem
    let renderer: Renderer
    /// One "point" of UI size in image pixels, so strokes look the same on small and huge captures.
    let unit: CGFloat

    @Published var doc: EditDocument
    @Published var tool: Tool = .arrow
    @Published var color: RGBA = RGBA.palette[0]
    @Published var size: CGFloat
    @Published var selectedID: UUID?

    private var undoStack: [EditDocument] = []
    private var redoStack: [EditDocument] = []
    private var savedDoc: EditDocument

    init(item: LibraryItem, original: CGImage, doc: EditDocument) {
        self.item = item
        self.renderer = Renderer(original: original)
        self.doc = doc
        self.savedDoc = doc
        self.unit = max(1, (CGFloat(max(original.width, original.height)) / 900).rounded())
        self.size = unit * 3
    }

    var imageSize: CGSize { renderer.size }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Call before every change that should be one undo step.
    func checkpoint() {
        undoStack.append(doc)
        redoStack.removeAll()
    }

    /// Removes the last checkpoint when the gesture it guarded ended up changing nothing.
    func dropCheckpointIfUnchanged() {
        if undoStack.last == doc { undoStack.removeLast() }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(doc)
        doc = previous
        selectedID = nil
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(doc)
        doc = next
        selectedID = nil
    }

    var selectedIndex: Int? { doc.annotations.firstIndex { $0.id == selectedID } }

    var nextCounter: Int {
        (doc.annotations.filter { $0.kind == .counter }.map(\.number).max() ?? 0) + 1
    }

    func pick(_ color: RGBA) {
        self.color = color
        if let i = selectedIndex {
            checkpoint()
            doc.annotations[i].color = color
        }
    }

    func resize(_ size: CGFloat, checkpointing: Bool) {
        self.size = size
        if let i = selectedIndex {
            if checkpointing { checkpoint() }
            doc.annotations[i].width = size
        }
    }

    func deleteSelection() {
        guard let i = selectedIndex else { return }
        checkpoint()
        doc.annotations.remove(at: i)
        selectedID = nil
    }

    /// Writes the edits and the re-rendered file to the library. Safe to call often.
    func commit() {
        guard doc != savedDoc, let image = renderer.export(doc) else { return }
        Library.shared.updateImage(item, rendered: image, doc: doc)
        savedDoc = doc
    }
}
