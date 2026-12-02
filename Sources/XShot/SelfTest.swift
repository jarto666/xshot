import AppKit

/// `XShot --selftest <dir>`: exercises the parts that need no screen permission
/// (editor rendering, scroll stitching) and writes the results as PNGs.
enum SelfTest {
    static func run(outputDir: URL) -> Bool {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        var ok = true

        // Editor: every annotation kind, a crop and a backdrop.
        let page = makePage(width: 1200, height: 800, seed: 1)
        var doc = EditDocument()
        let red = RGBA.palette[0], blue = RGBA.palette[4], yellow = RGBA.palette[2]
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        doc.annotations = [
            Annotation(kind: .arrow, start: p(150, 150), end: p(420, 300), color: red, width: 6),
            Annotation(kind: .line, start: p(150, 380), end: p(420, 380), color: blue, width: 6),
            Annotation(kind: .rect, start: p(480, 120), end: p(760, 300), color: red, width: 6),
            Annotation(kind: .ellipse, start: p(800, 120), end: p(1080, 300), color: blue, width: 6),
            Annotation(kind: .highlight, start: p(480, 350), end: p(760, 410), color: yellow, width: 6),
            Annotation(kind: .blur, start: p(800, 350), end: p(1080, 470), color: red, width: 6),
            Annotation(kind: .pixelate, start: p(800, 500), end: p(1080, 620), color: red, width: 6),
            Annotation(kind: .text, start: p(150, 460), end: p(150, 460), color: red, width: 6, text: "Hello XShot"),
            Annotation(kind: .counter, start: p(200, 600), end: p(200, 600), color: red, width: 6, number: 1),
            Annotation(kind: .counter, start: p(300, 600), end: p(300, 600), color: yellow, width: 6, number: 2),
            Annotation(kind: .pen, start: p(480, 500), end: p(700, 600),
                       points: (0...40).map { p(480 + CGFloat($0) * 5.5, 550 + sin(CGFloat($0) / 4) * 40) },
                       color: blue, width: 6),
        ]
        doc.crop = CGRect(x: 100, y: 80, width: 1040, height: 620)
        doc.background.enabled = true
        let renderer = Renderer(original: page)
        if let out = renderer.export(doc) {
            ImageFiles.write(out, to: outputDir.appendingPathComponent("editor.png"))
            let expected = renderer.geometry(doc, cropMode: false).canvas
            let sized = out.width == Int(expected.width) && out.height == Int(expected.height)
            print("editor render: \(out.width)x\(out.height) \(sized ? "ok" : "WRONG SIZE")")
            ok = ok && sized
        } else {
            print("editor render: FAILED")
            ok = false
        }
        let roundTrip = (try? JSONDecoder().decode(EditDocument.self, from: JSONEncoder().encode(doc))) == doc
        print("document round trip: \(roundTrip ? "ok" : "FAILED")")
        ok = ok && roundTrip

        // An arrow running past the right and bottom edges widens the exported picture; a blur does not.
        var wide = EditDocument()
        wide.annotations = [
            Annotation(kind: .arrow, start: CGPoint(x: 600, y: 400), end: CGPoint(x: CGFloat(page.width) + 200, y: CGFloat(page.height) + 100),
                       color: RGBA.palette[0], width: 6),
            Annotation(kind: .blur, start: CGPoint(x: -300, y: -300), end: CGPoint(x: 200, y: 200), color: RGBA.palette[0], width: 6),
        ]
        let wideGeometry = renderer.geometry(wide, cropMode: false)
        let wideOut = renderer.export(wide)
        if let wideOut { ImageFiles.write(wideOut, to: outputDir.appendingPathComponent("editor-wide.png")) }
        let grows = wideGeometry.crop.minX == 0 && wideGeometry.crop.minY == 0
            && wideGeometry.crop.maxX > CGFloat(page.width) + 200 && wideGeometry.crop.maxY > CGFloat(page.height) + 100
            && wideOut?.width == Int(wideGeometry.crop.width)
            && renderer.geometry(EditDocument(), cropMode: false).crop.size == renderer.size
        print("canvas grows for marks past the edge: \(grows ? "ok" : "FAILED")")
        ok = ok && grows

        // Shortcuts saved before mouse buttons existed have no "mouseButton" field and must still load.
        let oldShortcut = try? JSONDecoder().decode(Shortcut.self, from: Data(#"{"keyCode":18,"modifiers":4096,"key":"1"}"#.utf8))
        let mouse = Shortcut(keyCode: -1, modifiers: 0, key: "Mouse 4", mouseButton: 3)
        let mouseBack = try? JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(mouse))
        let shortcutsOK = oldShortcut?.display == "⌃1" && oldShortcut?.mouseButton == nil && mouseBack == mouse
        // Editor shortcuts go by key position, so they work on any keyboard layout.
        func key(_ code: UInt16, _ typed: String) -> String? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                             context: nil, characters: typed, charactersIgnoringModifiers: typed, isARepeat: false,
                             keyCode: code)?.usKey
        }
        let layoutOK = key(8, "с") == "c" && key(6, "я") == "z" && key(1, "ы") == "s" && key(13, "ц") == "w"
        print("layout-independent keys: \(layoutOK ? "ok" : "FAILED")")
        ok = ok && layoutOK
        print("shortcut storage: \(shortcutsOK ? "ok" : "FAILED")")
        ok = ok && shortcutsOK

        // Scroll stitching: a tall page seen through a 600 px window with a sticky header.
        let tall = makePage(width: 800, height: 3000, seed: 7)
        let viewport = 600, header = 60
        var offsets = [0], y = 0
        for step in [35, 120, 7, 260, 300, 90, 333, 280, 310, 150, 400, 115, 400] where y + step <= 3000 - viewport {
            y += step
            offsets.append(y)
        }
        let stitcher = Stitcher()
        var results: [Stitcher.Result] = []
        for offset in offsets {
            guard let frame = makeFrame(of: tall, offset: offset, viewport: viewport, header: header) else { return false }
            results.append(stitcher.add(frame))
        }
        let expectedHeight = offsets.last! + viewport
        if let stitched = stitcher.finish() {
            ImageFiles.write(stitched, to: outputDir.appendingPathComponent("stitched.png"))
            let reference = tall.cropping(to: CGRect(x: 0, y: header, width: 800, height: expectedHeight - header))
            let body = stitched.cropping(to: CGRect(x: 0, y: header, width: 800, height: stitched.height - header))
            let same = stitched.height == expectedHeight && identical(reference, body)
            print("scroll stitch: height \(stitched.height), expected \(expectedHeight) \(same ? "ok" : "MISMATCH")")
            if !same { print("  steps: \(results)") }
            ok = ok && same
        } else {
            print("scroll stitch: FAILED")
            ok = false
        }
        print(ok ? "SELFTEST PASSED" : "SELFTEST FAILED")
        return ok
    }

    static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// A fake document: white page with rows of gray "text" bars and a few colored blocks.
    static func makePage(width: Int, height: Int, seed: UInt64) -> CGImage {
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 33) % 1000) / 1000
        }
        let ctx = context(width, height)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var y: CGFloat = 20
        while y < CGFloat(height) - 20 {
            if next() < 0.12 {
                ctx.setFillColor(CGColor(srgbRed: next(), green: next(), blue: next(), alpha: 1))
                let h = 60 + next() * 120
                ctx.fill(CGRect(x: 40 + next() * 200, y: y, width: 200 + next() * 400, height: h))
                y += h + 24
            } else {
                var x: CGFloat = 40
                while x < CGFloat(width) - 120 {
                    let w = 20 + next() * 90
                    ctx.setFillColor(CGColor(gray: 0.15 + next() * 0.4, alpha: 1))
                    ctx.fill(CGRect(x: x, y: y, width: w, height: 10))
                    x += w + 8
                }
                y += 22
            }
        }
        return ctx.makeImage()!
    }

    private static func makeFrame(of page: CGImage, offset: Int, viewport: Int, header: Int) -> CGImage? {
        guard let ctx = context(page.width, viewport),
              let part = page.cropping(to: CGRect(x: 0, y: offset, width: page.width, height: viewport)) else { return nil }
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: page.width, height: viewport))
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: viewport - header, width: page.width, height: header))
        return ctx.makeImage()
    }

    private static func identical(_ a: CGImage?, _ b: CGImage?) -> Bool {
        guard let a, let b, a.width == b.width, a.height == b.height,
              let ca = context(a.width, a.height), let cb = context(b.width, b.height) else { return false }
        let rect = CGRect(x: 0, y: 0, width: a.width, height: a.height)
        ca.draw(a, in: rect)
        cb.draw(b, in: rect)
        guard let da = ca.data, let db = cb.data else { return false }
        return memcmp(da, db, ca.bytesPerRow * a.height) == 0
    }
}
