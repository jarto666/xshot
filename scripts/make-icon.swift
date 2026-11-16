// Draws the app icon:  swift scripts/make-icon.swift out.png [variant]
// Variants: x-dark, x-vivid, frame-vivid, x-light, or "sheet" for a comparison of all of them.
// scripts/make-icon.sh turns the chosen one into Support/AppIcon.icns.
import AppKit

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: stops)!
}

let brand = gradient([color(72, 150, 255), color(138, 92, 255), color(255, 92, 168)], [0, 0.5, 1])

enum Mark { case x, frame }
enum Plate { case dark, vivid, light }

let variants: [(name: String, mark: Mark, plate: Plate)] = [
    ("x-dark", .x, .dark), ("x-vivid", .x, .vivid), ("frame-vivid", .frame, .vivid), ("x-light", .x, .light),
]

/// Draws one icon into a 1024 × 1024 square at the context's origin.
func drawIcon(_ ctx: CGContext, mark: Mark, plate: Plate) {
    // The standard macOS icon plate: 824 px rounded square on a 1024 px canvas.
    let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: rect, xRadius: 186, yRadius: 186).cgPath
    let topLeft = CGPoint(x: rect.minX, y: rect.maxY), bottomRight = CGPoint(x: rect.maxX, y: rect.minY)

    ctx.saveGState()
    // Keep to the standard macOS icon shadow. A larger one makes Finder treat the icon as
    // non-standard: it then shrinks it and puts it on a grey plate.
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 10, color: color(0, 0, 0, 0.3))
    ctx.addPath(shape)
    ctx.setFillColor(color(20, 20, 26))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    switch plate {
    case .dark:
        ctx.drawLinearGradient(gradient([color(46, 46, 60), color(13, 13, 19)], [0, 1]),
                               start: CGPoint(x: 512, y: rect.maxY), end: CGPoint(x: 512, y: rect.minY), options: [])
        ctx.drawRadialGradient(gradient([color(130, 100, 255, 0.34), color(130, 100, 255, 0)], [0, 1]),
                               startCenter: CGPoint(x: 512, y: 512), startRadius: 0,
                               endCenter: CGPoint(x: 512, y: 512), endRadius: 430, options: [])
    case .vivid:
        ctx.drawLinearGradient(gradient([color(58, 132, 255), color(128, 84, 255), color(255, 88, 160)], [0, 0.52, 1]),
                               start: topLeft, end: bottomRight, options: [])
        ctx.drawRadialGradient(gradient([color(255, 255, 255, 0.30), color(255, 255, 255, 0)], [0, 1]),
                               startCenter: CGPoint(x: 330, y: 800), startRadius: 0,
                               endCenter: CGPoint(x: 330, y: 800), endRadius: 560, options: [])
        ctx.drawLinearGradient(gradient([color(0, 0, 0, 0), color(20, 0, 60, 0.22)], [0.45, 1]),
                               start: CGPoint(x: 512, y: rect.maxY), end: CGPoint(x: 512, y: rect.minY), options: [])
    case .light:
        ctx.drawLinearGradient(gradient([color(255, 255, 255), color(224, 227, 238)], [0, 1]),
                               start: CGPoint(x: 512, y: rect.maxY), end: CGPoint(x: 512, y: rect.minY), options: [])
    }
    ctx.restoreGState()

    // Thin inner edge highlight.
    ctx.saveGState()
    ctx.addPath(NSBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 3), xRadius: 183, yRadius: 183).cgPath)
    ctx.setStrokeColor(plate == .light ? color(255, 255, 255, 0.9) : color(255, 255, 255, plate == .vivid ? 0.28 : 0.10))
    ctx.setLineWidth(6)
    ctx.strokePath()
    ctx.restoreGState()

    // The mark.
    let path = CGMutablePath()
    var dotRadius: CGFloat = 0
    switch mark {
    case .frame:
        // Viewfinder: four rounded corner brackets.
        let frame = CGRect(x: 286, y: 286, width: 452, height: 452)
        let arm: CGFloat = 122, radius: CGFloat = 66
        for (cx, cy, sx, sy) in [(frame.minX, frame.minY, CGFloat(1), CGFloat(1)), (frame.maxX, frame.minY, -1, 1),
                                 (frame.minX, frame.maxY, 1, -1), (frame.maxX, frame.maxY, -1, -1)] {
            path.move(to: CGPoint(x: cx, y: cy + sy * arm))
            path.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: CGPoint(x: cx + sx * arm, y: cy), radius: radius)
            path.addLine(to: CGPoint(x: cx + sx * arm, y: cy))
        }
        dotRadius = 88
    case .x:
        // The same four brackets turned to face the centre: together they read as an X.
        let gap: CGFloat = 86, arm: CGFloat = 168
        for (dx, dy) in [(CGFloat(0), CGFloat(1)), (0, -1), (1, 0), (-1, 0)] {
            let tip = CGPoint(x: 512 + dx * gap, y: 512 + dy * gap)
            // Arms run diagonally away from the centre on both sides of the chevron's axis.
            let a = CGPoint(x: tip.x + dx * arm - dy * arm, y: tip.y + dy * arm + dx * arm)
            let b = CGPoint(x: tip.x + dx * arm + dy * arm, y: tip.y + dy * arm - dx * arm)
            path.move(to: a)
            path.addArc(tangent1End: tip, tangent2End: b, radius: 30)
            path.addLine(to: b)
        }
        dotRadius = 40
    }
    let stroked = path.copy(strokingWithWidth: 54, lineCap: .round, lineJoin: .round, miterLimit: 10)
    let dot = CGRect(x: 512 - dotRadius, y: 512 - dotRadius, width: dotRadius * 2, height: dotRadius * 2)

    func fill(_ shape: CGPath, gradientFill: Bool, glow: CGColor?) {
        ctx.saveGState()
        if let glow { ctx.setShadow(offset: .zero, blur: 46, color: glow) } else {
            ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: color(30, 0, 80, plate == .light ? 0.18 : 0.28))
        }
        ctx.addPath(shape)
        ctx.setFillColor(gradientFill ? color(138, 92, 255) : color(255, 255, 255))
        ctx.fillPath()
        ctx.restoreGState()
        if gradientFill {
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            let box = shape.boundingBoxOfPath
            ctx.drawLinearGradient(brand, start: CGPoint(x: box.minX, y: box.maxY),
                                   end: CGPoint(x: box.maxX, y: box.minY), options: [])
            ctx.restoreGState()
        }
    }

    fill(stroked, gradientFill: plate == .light, glow: nil)
    let dotPath = CGPath(ellipseIn: dot, transform: nil)
    switch plate {
    case .dark: fill(dotPath, gradientFill: true, glow: color(150, 100, 255, 0.85))
    case .vivid: fill(dotPath, gradientFill: false, glow: nil)
    case .light: fill(dotPath, gradientFill: true, glow: nil)
    }
}

func makeContext(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func write(_ ctx: CGContext, to path: String) {
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "icon.png"
let choice = args.count > 2 ? args[2] : "x-dark"

if choice == "sheet" {
    // All variants side by side, each also at Finder and Dock sizes, on a light and a dark strip.
    let cell: CGFloat = 400
    let ctx = makeContext(Int(cell) * variants.count, 700)
    ctx.setFillColor(color(236, 236, 240))
    ctx.fill(CGRect(x: 0, y: 350, width: cell * CGFloat(variants.count), height: 350))
    ctx.setFillColor(color(30, 30, 36))
    ctx.fill(CGRect(x: 0, y: 0, width: cell * CGFloat(variants.count), height: 350))
    for (i, v) in variants.enumerated() {
        for (row, dark) in [(CGFloat(350), false), (CGFloat(0), true)] {
            let x = CGFloat(i) * cell
            func place(_ size: CGFloat, _ px: CGFloat, _ py: CGFloat) {
                ctx.saveGState()
                ctx.translateBy(x: x + px, y: row + py)
                ctx.scaleBy(x: size / 1024, y: size / 1024)
                drawIcon(ctx, mark: v.mark, plate: v.plate)
                ctx.restoreGState()
            }
            place(250, 20, 70)
            place(72, 290, 200)
            place(36, 308, 130)
            let label = NSAttributedString(string: "\(i + 1)  \(v.name)", attributes: [
                .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
                .foregroundColor: dark ? NSColor.white : NSColor.black,
            ])
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            label.draw(at: CGPoint(x: x + 40, y: row + 30))
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    write(ctx, to: out)
} else {
    guard let v = variants.first(where: { $0.name == choice }) else {
        print("unknown variant \(choice); use one of \(variants.map(\.name)) or sheet")
        exit(1)
    }
    let ctx = makeContext(1024, 1024)
    drawIcon(ctx, mark: v.mark, plate: v.plate)
    write(ctx, to: out)
}
