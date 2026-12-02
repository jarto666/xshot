import AppKit
import Carbon.HIToolbox

enum SelectionMode { case screenshot, record, scroll }

struct SelectionResult {
    let screen: NSScreen
    /// Screen-local points, top-left origin.
    let rect: CGRect
    /// Set when the user clicked a window instead of dragging an area.
    let windowID: CGWindowID?
    let frozen: CGImage?

    var croppedFrozen: CGImage? {
        guard let frozen else { return nil }
        let s = CGFloat(frozen.width) / screen.frame.width
        let r = CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s).integral
        return frozen.cropping(to: r)
    }
}

struct WindowInfo {
    let id: CGWindowID
    /// Global CG coordinates (top-left origin).
    let frame: CGRect

    static func onScreen() -> [WindowInfo] {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = Int(getpid())
        return list.compactMap { d in
            guard (d[kCGWindowLayer as String] as? Int) == 0,
                  (d[kCGWindowOwnerPID as String] as? Int) != me,
                  (d[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let id = d[kCGWindowNumber as String] as? Int,
                  let b = d[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: b),
                  frame.width > 40, frame.height > 40 else { return nil }
            return WindowInfo(id: CGWindowID(id), frame: frame)
        }
    }
}

/// Shows a selection overlay on every screen: drag for an area, click for the window under the cursor.
final class SelectionController {
    private let mode: SelectionMode
    private var completion: ((SelectionResult?) -> Void)?
    private var windows: [NSPanel] = []
    private var escHotKey: UInt32?
    private var views: [SelectionView] = []
    /// Watches presses that land in other apps: a press made before the overlay is on screen.
    private var pressMonitor: Any?
    /// Where such a press went down, in Cocoa screen coordinates.
    private var earlyPress: CGPoint?
    private weak var earlyDragView: SelectionView?

    init(mode: SelectionMode, completion: @escaping (SelectionResult?) -> Void) {
        self.mode = mode
        self.completion = completion
    }

    @MainActor
    func start() async {
        let screens = NSScreen.screens
        // The overlay takes a moment to come up. A press made in that gap goes to the app underneath,
        // and so does the rest of that drag, so follow it from outside and hand it to the overlay.
        pressMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in self?.pressElsewhere(event)
        }
        // Screenshots select on a frozen frame so menus and hover states survive.
        let shots: [CGImage?] = mode == .screenshot ? await ScreenCapturer.captureDisplays(screens)
                                                    : screens.map { _ in nil }
        guard completion != nil else { return }
        let infos = WindowInfo.onScreen()
        let mouseScreen = NSScreen.withMouse
        for (screen, shot) in zip(screens, shots) {
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

            let container = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
            container.wantsLayer = true
            if let shot {
                container.layer?.contents = shot
                container.layer?.contentsGravity = .resize
            }
            let view = SelectionView(frame: container.bounds, screen: screen, frozen: shot, mode: mode,
                                     windows: infos, controller: self)
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
            panel.contentView = container
            panel.selectionView = view
            views.append(view)
            panel.orderFrontRegardless()
            if screen == mouseScreen {
                panel.makeKey()
                panel.makeFirstResponder(view)
            }
            windows.append(panel)
        }
        escHotKey = HotKeyCenter.shared.register(keyCode: kVK_Escape, modifiers: 0) { [weak self] in
            self?.finish(nil)
        }
        // The button is already down: carry on that drag from where it started.
        if NSEvent.pressedMouseButtons & 1 != 0 {
            let start = earlyPress ?? NSEvent.mouseLocation
            let view = views.first { NSMouseInRect(start, $0.screenFrame, false) } ?? views.first { $0.screenFrame == mouseScreen.frame }
            earlyDragView = view
            view?.begin(atScreenPoint: start)
            view?.drag(toScreenPoint: NSEvent.mouseLocation)
        }
        earlyPress = nil
    }

    private func pressElsewhere(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if views.isEmpty { earlyPress = NSEvent.mouseLocation }
        case .leftMouseDragged:
            earlyDragView?.drag(toScreenPoint: NSEvent.mouseLocation)
        case .leftMouseUp:
            earlyPress = nil
            let view = earlyDragView
            earlyDragView = nil
            view?.end(allowWindowClick: false)
        default: break
        }
    }

    func finish(_ result: SelectionResult?) {
        if let escHotKey { HotKeyCenter.shared.unregister(escHotKey) }
        escHotKey = nil
        if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
        pressMonitor = nil
        views = []
        windows.forEach { $0.orderOut(nil) }
        windows = []
        NSCursor.arrow.set()
        let done = completion
        completion = nil
        done?(result)
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    weak var selectionView: SelectionView?

    // Clicks go straight to the selection view. At the top edge of the screen the pointer is reported
    // one point above the content view, so hit testing finds nothing there and the press would be lost.
    override func sendEvent(_ event: NSEvent) {
        guard let view = selectionView else { return super.sendEvent(event) }
        switch event.type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        case .rightMouseDown: view.rightMouseDown(with: event)
        default: super.sendEvent(event)
        }
    }
}

private final class SelectionView: NSView {
    private weak var controller: SelectionController?
    private let screen: NSScreen
    private let frozen: CGImage?
    private let mode: SelectionMode
    private let windows: [WindowInfo]
    private let cgOrigin: CGPoint

    private var cursor: CGPoint?
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var dragging = false
    private var hover: WindowInfo?

    init(frame: CGRect, screen: NSScreen, frozen: CGImage?, mode: SelectionMode, windows: [WindowInfo],
         controller: SelectionController) {
        self.screen = screen
        self.frozen = frozen
        self.mode = mode
        self.windows = windows
        self.controller = controller
        self.cgOrigin = screen.cgOrigin
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var pixelScale: CGFloat {
        frozen.map { CGFloat($0.width) / bounds.width } ?? screen.backingScaleFactor
    }

    private func hoverRect(_ w: WindowInfo) -> CGRect {
        w.frame.offsetBy(dx: -cgOrigin.x, dy: -cgOrigin.y).intersection(bounds)
    }

    private var activeRect: CGRect? {
        if dragging, let a = dragStart, let b = dragCurrent {
            return CGRect(from: a, to: b).intersection(bounds).integral
        }
        return hover.map(hoverRect)
    }

    // MARK: Events

    var screenFrame: CGRect { screen.frame }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.maxX), y: min(max(p.y, 0), bounds.maxY))
    }

    private func point(_ e: NSEvent) -> CGPoint { clamped(convert(e.locationInWindow, from: nil)) }

    /// Cocoa screen coordinates (bottom-left origin) to this view's.
    private func point(screen p: CGPoint) -> CGPoint {
        clamped(CGPoint(x: p.x - screen.frame.minX, y: screen.frame.maxY - p.y))
    }

    func begin(atScreenPoint p: CGPoint) { begin(at: point(screen: p)) }
    func drag(toScreenPoint p: CGPoint) { drag(to: point(screen: p)) }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        cursor = p
        NSCursor.crosshair.set()
        let global = CGPoint(x: p.x + cgOrigin.x, y: p.y + cgOrigin.y)
        hover = windows.first { $0.frame.contains(global) }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        cursor = nil
        hover = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { begin(at: point(event)) }
    override func mouseDragged(with event: NSEvent) { drag(to: point(event)) }
    override func mouseUp(with event: NSEvent) { end(allowWindowClick: true) }

    private func begin(at p: CGPoint) {
        dragStart = p
        dragCurrent = p
        dragging = false
    }

    private func drag(to p: CGPoint) {
        guard dragStart != nil else { return }
        cursor = p
        dragCurrent = p
        if let s = dragStart, hypot(p.x - s.x, p.y - s.y) > 3 { dragging = true }
        needsDisplay = true
    }

    func end(allowWindowClick: Bool) {
        defer { dragStart = nil; dragCurrent = nil; dragging = false; needsDisplay = true }
        if dragging, let r = activeRect, r.width >= 8, r.height >= 8 {
            controller?.finish(SelectionResult(screen: screen, rect: r, windowID: nil, frozen: frozen))
        } else if allowWindowClick, !dragging, let w = hover {
            let r = hoverRect(w).integral
            guard r.width >= 8, r.height >= 8 else { return }
            controller?.finish(SelectionResult(screen: screen, rect: r, windowID: w.id, frozen: frozen))
        }
    }

    override func rightMouseDown(with event: NSEvent) { controller?.finish(nil) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { controller?.finish(nil) }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let active = activeRect

        ctx.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.addRect(bounds)
        if let active { ctx.addRect(active) }
        ctx.fillPath(using: .evenOdd)

        if let active {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(active.insetBy(dx: -0.5, dy: -0.5))
            let s = pixelScale
            let label = "\(Int(active.width * s)) × \(Int(active.height * s))"
            var p = CGPoint(x: active.minX, y: active.maxY + 6)
            if p.y + 24 > bounds.maxY { p.y = active.maxY - 28 }
            drawPill(label, at: p)
        }

        if let c = cursor, !dragging {
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: c.x, y: 0)); ctx.addLine(to: CGPoint(x: c.x, y: bounds.maxY))
            ctx.move(to: CGPoint(x: 0, y: c.y)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: c.y))
            ctx.strokePath()
        }
        if let c = cursor, frozen != nil, Settings.magnifier { drawMagnifier(ctx, at: c) }

        if cursor != nil, dragStart == nil {
            let hint: String
            switch mode {
            case .screenshot: hint = "Drag an area or click a window · Esc to cancel"
            case .record: hint = "Drag the area to record or click a window · Esc to cancel"
            case .scroll: hint = "Select the scrolling area · Esc to cancel"
            }
            let size = pillSize(hint)
            drawPill(hint, at: CGPoint(x: bounds.midX - size.width / 2, y: 40))
        }
    }

    private let pillAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor.white,
    ]

    private func pillSize(_ text: String) -> CGSize {
        let s = (text as NSString).size(withAttributes: pillAttrs)
        return CGSize(width: s.width + 16, height: s.height + 8)
    }

    private func drawPill(_ text: String, at origin: CGPoint) {
        let size = pillSize(text)
        let rect = CGRect(origin: origin, size: size)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 4), withAttributes: pillAttrs)
    }

    private func drawMagnifier(_ ctx: CGContext, at p: CGPoint) {
        guard let frozen else { return }
        let scale = pixelScale
        let n: CGFloat = 17, zoom: CGFloat = 7, side = n * zoom
        let px = floor(p.x * scale), py = floor(p.y * scale)
        let src = CGRect(x: px - (n - 1) / 2, y: py - (n - 1) / 2, width: n, height: n)
        guard let crop = frozen.cropping(to: src) else { return }

        var box = CGRect(x: p.x + 18, y: p.y + 18, width: side, height: side)
        if box.maxX > bounds.maxX - 4 { box.origin.x = p.x - 18 - side }
        if box.maxY + 26 > bounds.maxY - 4 { box.origin.y = p.y - 18 - side - 26 }

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.clip()
        ctx.interpolationQuality = .none
        ctx.translateBy(x: box.minX, y: box.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.strokePath()
        ctx.setLineWidth(1)
        ctx.stroke(CGRect(x: box.midX - zoom / 2, y: box.midY - zoom / 2, width: zoom, height: zoom))

        drawPill("\(Int(px)), \(Int(py))", at: CGPoint(x: box.minX, y: box.maxY + 4))
    }
}
