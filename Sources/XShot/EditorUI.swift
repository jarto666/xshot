import AppKit
import Combine
import SwiftUI

// MARK: - Canvas

final class CanvasView: NSView, NSTextFieldDelegate {
    private let model: EditorModel
    private var subscription: AnyCancellable?

    private enum Drag {
        case none
        case creating(UUID)
        case moving(UUID, CGPoint)
        case handle(UUID, isStart: Bool)
        case cropping(CGPoint)
    }

    private var drag = Drag.none
    private var liveCrop: CGRect?
    private var textField: NSTextField?
    private var editingID: UUID?
    private var textPoint = CGPoint.zero
    /// The sheet as it was when the current drag began. Dragging a mark past the edge must not resize
    /// the sheet under the pointer; it widens once, on release.
    private var frozen: Renderer.Geometry?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        subscription = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.needsDisplay = true }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    // MARK: Coordinates

    private struct Layout {
        let scale: CGFloat
        let origin: CGPoint
        let g: Renderer.Geometry
    }

    private var cropMode: Bool { model.tool == .crop }

    private var layout: Layout {
        let g = frozen ?? model.renderer.geometry(model.doc, cropMode: cropMode)
        let avail = CGSize(width: max(bounds.width - 64, 10), height: max(bounds.height - 144, 10))
        let s = min(avail.width / g.canvas.width, avail.height / g.canvas.height, 1)
        let origin = CGPoint(x: ((bounds.width - g.canvas.width * s) / 2).rounded(),
                             y: ((bounds.height - g.canvas.height * s) / 2).rounded())
        return Layout(scale: s, origin: origin, g: g)
    }

    private func toImage(_ v: CGPoint, _ l: Layout) -> CGPoint {
        CGPoint(x: (v.x - l.origin.x) / l.scale - l.g.pad + l.g.crop.minX,
                y: (v.y - l.origin.y) / l.scale - l.g.pad + l.g.crop.minY)
    }

    private func toView(_ p: CGPoint, _ l: Layout) -> CGPoint {
        CGPoint(x: l.origin.x + (p.x - l.g.crop.minX + l.g.pad) * l.scale,
                y: l.origin.y + (p.y - l.g.crop.minY + l.g.pad) * l.scale)
    }

    private func toView(_ r: CGRect, _ l: Layout) -> CGRect {
        CGRect(from: toView(r.origin, l), to: toView(CGPoint(x: r.maxX, y: r.maxY), l))
    }

    private func imagePoint(_ event: NSEvent) -> CGPoint {
        toImage(convert(event.locationInWindow, from: nil), layout)
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), model.imageSize.width), y: min(max(p.y, 0), model.imageSize.height))
    }

    private func index(_ id: UUID) -> Int? { model.doc.annotations.firstIndex { $0.id == id } }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor(white: 0.085, alpha: 1).setFill()
        bounds.fill()

        let l = layout
        var doc = model.doc
        if let editingID { doc.annotations.removeAll { $0.id == editingID } }
        ctx.saveGState()
        ctx.translateBy(x: l.origin.x, y: l.origin.y)
        ctx.scaleBy(x: l.scale, y: l.scale)
        model.renderer.draw(doc, in: ctx, cropMode: cropMode, shadowScale: l.scale, frozen: frozen)
        ctx.restoreGState()

        if cropMode {
            let full = CGRect(origin: .zero, size: model.imageSize)
            let crop = toView(liveCrop ?? model.doc.crop ?? full, l)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.addRect(toView(full, l))
            ctx.addRect(crop)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(crop)
        } else if model.tool == .select, let i = model.selectedIndex {
            let a = model.doc.annotations[i]
            if a.hasEndpoints {
                for p in [a.start, a.end] {
                    let v = toView(p, l)
                    let r = CGRect(x: v.x - 5, y: v.y - 5, width: 10, height: 10)
                    ctx.setFillColor(NSColor.white.cgColor)
                    ctx.fillEllipse(in: r)
                    ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                    ctx.setLineWidth(2)
                    ctx.strokeEllipse(in: r)
                }
            } else {
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.stroke(toView(a.bounds, l).insetBy(dx: -4, dy: -4))
            }
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let wasEditing = textField != nil
        window?.makeFirstResponder(self)
        if wasEditing { return }

        let l = layout
        let p = toImage(convert(event.locationInWindow, from: nil), l)
        if !cropMode { frozen = l.g }
        switch model.tool {
        case .select:
            if let i = model.selectedIndex, model.doc.annotations[i].hasEndpoints {
                let a = model.doc.annotations[i]
                let reach = 9 / l.scale
                for (point, isStart) in [(a.end, false), (a.start, true)] where hypot(p.x - point.x, p.y - point.y) <= reach {
                    model.checkpoint()
                    drag = .handle(a.id, isStart: isStart)
                    return
                }
            }
            if let hit = model.doc.annotations.last(where: { $0.hit(p, tolerance: 6 / l.scale) }) {
                model.selectedID = hit.id
                model.color = hit.color
                model.size = hit.width
                if event.clickCount == 2, hit.kind == .text {
                    beginText(at: hit.start, existing: hit)
                } else {
                    model.checkpoint()
                    drag = .moving(hit.id, p)
                }
            } else {
                model.selectedID = nil
            }

        case .text:
            beginText(at: p, existing: nil)

        case .counter:
            model.checkpoint()
            model.doc.annotations.append(Annotation(kind: .counter, start: p, end: p, color: model.color,
                                                    width: model.size, number: model.nextCounter))

        case .crop:
            drag = .cropping(clamped(p))

        default:
            guard let kind = model.tool.kind else { return }
            model.checkpoint()
            var a = Annotation(kind: kind, start: p, end: p, color: model.color, width: model.size)
            if kind == .pen { a.points = [p] }
            model.doc.annotations.append(a)
            model.selectedID = nil
            drag = .creating(a.id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = imagePoint(event)
        switch drag {
        case .creating(let id):
            guard let i = index(id) else { return }
            if model.doc.annotations[i].kind == .pen { model.doc.annotations[i].points.append(p) }
            model.doc.annotations[i].end = p
        case .moving(let id, let last):
            guard let i = index(id) else { return }
            model.doc.annotations[i].move(by: CGSize(width: p.x - last.x, height: p.y - last.y))
            drag = .moving(id, p)
        case .handle(let id, let isStart):
            guard let i = index(id) else { return }
            if isStart { model.doc.annotations[i].start = p } else { model.doc.annotations[i].end = p }
        case .cropping(let start):
            liveCrop = CGRect(from: start, to: clamped(p))
            needsDisplay = true
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .creating(let id):
            if let i = index(id) {
                let a = model.doc.annotations[i]
                let tooSmall = a.kind == .pen
                    ? a.points.count < 2
                    : hypot(a.end.x - a.start.x, a.end.y - a.start.y) < 4 / layout.scale
                if tooSmall { model.doc.annotations.remove(at: i) }
            }
        case .cropping:
            if let r = liveCrop?.integral, r.width >= 8, r.height >= 8 {
                model.checkpoint()
                model.doc.crop = r
            }
            liveCrop = nil
            needsDisplay = true
        default:
            break
        }
        model.dropCheckpointIfUnchanged()
        drag = .none
        frozen = nil
        needsDisplay = true
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 51, 117:
            model.deleteSelection()
        case 53:
            if model.selectedID != nil { model.selectedID = nil } else { model.tool = .select }
        case 36, 76:
            if cropMode { model.tool = .select }
        default:
            if let ch = event.usKey?.first,
               let tool = Tool.allCases.first(where: { $0.key == ch }) {
                model.tool = tool
            } else {
                super.keyDown(with: event)
            }
        }
    }

    // MARK: Text entry

    private func beginText(at p: CGPoint, existing: Annotation?) {
        let l = layout
        let fontSize = (existing?.width ?? model.size) * 6 * l.scale
        let field = NSTextField(string: existing?.text ?? "")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize, weight: .bold)
        field.textColor = (existing?.color ?? model.color).ns
        field.placeholderString = "Text"
        field.delegate = self
        let v = toView(p, l)
        field.frame = CGRect(x: v.x - 2, y: v.y, width: max(140, bounds.maxX - v.x - 8), height: fontSize * 1.35 + 4)
        addSubview(field)
        textField = field
        editingID = existing?.id
        textPoint = p
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitText()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.textField == nil else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    private func commitText() {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        let id = editingID
        editingID = nil
        if let id, let i = index(id) {
            if text.isEmpty {
                model.checkpoint()
                model.doc.annotations.remove(at: i)
            } else if text != model.doc.annotations[i].text {
                model.checkpoint()
                model.doc.annotations[i].text = text
            }
        } else if !text.isEmpty {
            model.checkpoint()
            model.doc.annotations.append(Annotation(kind: .text, start: textPoint, end: textPoint,
                                                    color: model.color, width: model.size, text: text))
        }
        needsDisplay = true
    }
}

private struct CanvasRepresentable: NSViewRepresentable {
    let model: EditorModel

    func makeNSView(context: Context) -> CanvasView { CanvasView(model: model) }
    func updateNSView(_ view: CanvasView, context: Context) { view.needsDisplay = true }
}

// MARK: - Editor chrome

/// The canvas fills the window; tools, style and actions float over it as glass bars.
struct EditorView: View {
    @ObservedObject var model: EditorModel
    @State private var showBackground = false

    var body: some View {
        ZStack {
            CanvasRepresentable(model: model)
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    toolBar
                    HStack(spacing: 8) {
                        Spacer()
                        actions
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                Spacer(minLength: 0)
                styleBar.padding(.bottom, 14)
            }
        }
        .ignoresSafeArea()
    }

    private var toolBar: some View {
        HStack(spacing: 2) {
            ForEach(Tool.allCases) { tool in
                if tool == .arrow || tool == .text || tool == .blur || tool == .crop {
                    Divider().frame(height: 16).padding(.horizontal, 3)
                }
                Button { model.tool = tool } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(model.tool == tool ? Color.white : Color.primary.opacity(0.85))
                        .frame(width: 34, height: 30)
                        .background(model.tool == tool ? Color.accentColor : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(tool.title)
            }
        }
        .padding(5)
        .glassEffect(.regular, in: Capsule())
    }

    private var actions: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                iconButton("arrow.uturn.backward", "Undo (⌘Z)") { model.undo() }.disabled(!model.canUndo)
                iconButton("arrow.uturn.forward", "Redo (⇧⌘Z)") { model.redo() }.disabled(!model.canRedo)
            }
            .padding(.horizontal, 5)
            .frame(height: 40)
            .glassEffect(.regular, in: Capsule())
            HStack(spacing: 0) {
                iconButton("doc.on.doc", "Copy (⌘C)") { EditorWindows.copy(model) }
                iconButton("square.and.arrow.down", "Save As… (⌘S)") { EditorWindows.saveAs(model) }
            }
            .padding(.horizontal, 5)
            .frame(height: 40)
            .glassEffect(.regular, in: Capsule())
            Button { NSApp.keyWindow?.performClose(nil) } label: {
                Text("Done").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 6).frame(height: 26)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 34, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder
    private var styleBar: some View {
        if model.tool == .crop {
            HStack(spacing: 12) {
                Text("Drag to crop · Return to apply").font(.system(size: 12)).foregroundStyle(.secondary)
                Button("Reset") {
                    model.checkpoint()
                    model.doc.crop = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.doc.crop == nil ? Color.secondary : Color.accentColor)
                .disabled(model.doc.crop == nil)
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            .glassEffect(.regular, in: Capsule())
        } else {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    ForEach(RGBA.palette, id: \.self) { color in
                        Circle()
                            .fill(Color(nsColor: color.ns))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                            .padding(3)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2).opacity(model.color == color ? 1 : 0))
                            .contentShape(Circle())
                            .onTapGesture { model.pick(color) }
                    }
                }
                Divider().frame(height: 18)
                HStack(spacing: 6) {
                    Circle().fill(.secondary).frame(width: 4, height: 4)
                    Slider(value: Binding(get: { model.size }, set: { model.resize($0, checkpointing: false) }),
                           in: model.unit...(model.unit * 10)) { began in
                        if began, model.selectedIndex != nil { model.checkpoint() }
                    }
                    .controlSize(.small)
                    .frame(width: 96)
                    Circle().fill(.secondary).frame(width: 10, height: 10)
                }
                .help("Stroke and text size")
                Divider().frame(height: 18)
                Button { showBackground.toggle() } label: {
                    Label("Backdrop", systemImage: "square.on.square.squareshape.controlhandles")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(model.doc.background.enabled ? Color.accentColor : Color.primary.opacity(0.85))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showBackground, arrowEdge: .top) { BackgroundPanel(model: model) }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .glassEffect(.regular, in: Capsule())
        }
    }
}

private struct BackgroundPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Backdrop", isOn: $model.doc.background.enabled)
            HStack(spacing: 8) {
                ForEach(Background.presets.indices, id: \.self) { i in
                    let (a, b) = Background.presets[i]
                    RoundedRectangle(cornerRadius: 6)
                        .fill(LinearGradient(colors: [Color(nsColor: a.ns), Color(nsColor: b.ns)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 30, height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(model.doc.background.preset == i ? Color.accentColor : .primary.opacity(0.2),
                                          lineWidth: model.doc.background.preset == i ? 2 : 1))
                        .onTapGesture {
                            model.doc.background.preset = i
                            model.doc.background.enabled = true
                        }
                }
            }
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("Padding")
                    Slider(value: $model.doc.background.padding, in: 0.02...0.2)
                }
                GridRow {
                    Text("Corners")
                    Slider(value: $model.doc.background.corner, in: 0...0.08)
                }
                GridRow {
                    Text("Shadow")
                    Slider(value: $model.doc.background.shadow, in: 0...1)
                }
            }
            .disabled(!model.doc.background.enabled)
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { model.checkpoint() }
        .onDisappear { model.dropCheckpointIfUnchanged() }
    }
}

// MARK: - Windows

final class EditorWindow: NSWindow {
    let model: EditorModel

    init(model: EditorModel) {
        self.model = model
        let g = model.renderer.geometry(model.doc, cropMode: false)
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame.size
        let size = CGSize(width: min(max(g.canvas.width / 2 + 80, 980), visible.width * 0.9),
                          height: min(max(g.canvas.height / 2 + 160, 640), visible.height * 0.9))
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = model.item.meta.fileName
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(white: 0.085, alpha: 1)
        minSize = CGSize(width: 980, height: 560)
        isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: EditorView(model: model))
        setContentSize(size)
        center()
    }

    /// Editor shortcuts, unless a text field is being typed into.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !(firstResponder is NSTextView), mods.contains(.command),
           let key = event.usKey {
            switch key {
            case "z":
                if mods.contains(.shift) { model.redo() } else { model.undo() }
                return true
            case "c":
                EditorWindows.copy(model)
                return true
            case "s":
                EditorWindows.saveAs(model)
                return true
            case "w":
                performClose(nil)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class EditorWindows: NSObject, NSWindowDelegate {
    static let shared = EditorWindows()
    private var windows: [UUID: EditorWindow] = [:]
    /// The app the user was in before the editor came up, to hand focus back after Copy.
    private var cameFrom: [UUID: NSRunningApplication] = [:]

    func open(_ item: LibraryItem) {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { cameFrom[item.id] = front }
        if windows[item.id] == nil {
            guard let original = ImageFiles.load(item.originalURL) else {
                showError("The original capture is missing")
                return
            }
            let model = EditorModel(item: item, original: original, doc: Library.shared.loadDoc(item))
            let window = EditorWindow(model: model)
            window.delegate = self
            windows[item.id] = window
        }
        NSApp.activate(ignoringOtherApps: true)
        windows[item.id]?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? EditorWindow else { return }
        window.model.commit()
        windows[window.model.item.id] = nil
        cameFrom[window.model.item.id] = nil
    }

    /// Copy finishes the edit: the result goes to the clipboard, the editor closes and the app the
    /// user came from is in front again, ready for a paste.
    private func copyAndClose(_ model: EditorModel) {
        model.commit()
        if let item = Library.shared.item(model.item.id) { ItemActions.copy(item) }
        let back = cameFrom[model.item.id]
        windows[model.item.id]?.close()
        back?.activate()
    }

    static func copy(_ model: EditorModel) { shared.copyAndClose(model) }

    static func saveAs(_ model: EditorModel) {
        model.commit()
        if let item = Library.shared.item(model.item.id) { ItemActions.saveAs(item) }
    }
}
