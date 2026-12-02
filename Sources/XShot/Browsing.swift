import AppKit
import SwiftUI

struct Thumb: View {
    let item: LibraryItem

    var body: some View {
        if let image = ThumbCache.image(for: item) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            Color.gray.opacity(0.25)
        }
    }
}

private func durationLabel(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return String(format: "%d:%02d", s / 60, s % 60)
}

private struct KindBadge: View {
    let item: LibraryItem

    var body: some View {
        if item.meta.kind != .image {
            Text(item.meta.kind == .gif ? "GIF" : durationLabel(item.meta.duration ?? 0))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.black.opacity(0.6), in: Capsule())
                .foregroundStyle(.white)
                .padding(5)
        }
    }
}

// MARK: - Floating stack of recent captures

final class PreviewStack: ObservableObject {
    static let shared = PreviewStack()
    static let cardSize = CGSize(width: 224, height: 140)
    private static let spacing: CGFloat = 10
    private static let maxCards = 5

    @Published private(set) var ids: [UUID] = []
    private var panel: NSPanel?
    private var timers: [UUID: Timer] = [:]

    func push(_ item: LibraryItem) {
        ids.removeAll { $0 == item.id }
        ids.insert(item.id, at: 0)
        if ids.count > Self.maxCards {
            ids.suffix(ids.count - Self.maxCards).forEach { timers.removeValue(forKey: $0)?.invalidate() }
            ids.removeLast(ids.count - Self.maxCards)
        }
        layout()
        scheduleDismiss(item.id)
    }

    func dismiss(_ id: UUID) {
        timers.removeValue(forKey: id)?.invalidate()
        ids.removeAll { $0 == id }
        layout()
    }

    func clear() {
        timers.values.forEach { $0.invalidate() }
        timers = [:]
        ids = []
        layout()
    }

    /// Cards leave on their own like toasts (they stay in the history). Hovering a card holds it.
    func scheduleDismiss(_ id: UUID) {
        timers.removeValue(forKey: id)?.invalidate()
        let timeout = Settings.stackTimeout
        guard timeout > 0, ids.contains(id) else { return }
        timers[id] = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            self?.dismiss(id)
        }
    }

    func hold(_ id: UUID) { timers.removeValue(forKey: id)?.invalidate() }

    private func layout() {
        guard !ids.isEmpty else {
            panel?.orderOut(nil)
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let n = CGFloat(ids.count)
        let size = CGSize(width: Self.cardSize.width + 24,
                          height: n * Self.cardSize.height + (n - 1) * Self.spacing + 24)
        let visible = NSScreen.withMouse.visibleFrame
        let x = Settings.stackOnRight ? visible.maxX - 8 - size.width : visible.minX + 8
        panel.setFrame(CGRect(x: x, y: visible.minY + 8, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                        defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: StackView(stack: self))
        return p
    }
}

private struct StackView: View {
    @ObservedObject var stack: PreviewStack
    @ObservedObject var library = Library.shared

    var body: some View {
        VStack(spacing: 10) {
            ForEach(stack.ids.compactMap { library.item($0) }) { item in
                StackCard(item: item)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.spring(duration: 0.3), value: stack.ids)
    }
}

private struct StackCard: View {
    let item: LibraryItem
    @State private var hover = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Thumb(item: item)
                .scaleEffect(hover ? 1.06 : 1)
                .frame(width: PreviewStack.cardSize.width, height: PreviewStack.cardSize.height)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { ItemActions.open(item) }
                .onDrag { NSItemProvider(contentsOf: item.fileURL) ?? NSItemProvider() }
            Color.black.opacity(hover ? 0.18 : 0)
                .allowsHitTesting(false)
            LinearGradient(colors: [.clear, .black.opacity(hover ? 0.75 : 0.45)], startPoint: .top, endPoint: .bottom)
                .frame(height: hover ? 58 : 40)
                .allowsHitTesting(false)
            HStack(spacing: 0) {
                action("doc.on.doc", "Copy") { ItemActions.copy(item) }
                action(item.meta.kind == .image ? "pencil.and.outline" : "play.fill",
                       item.meta.kind == .image ? "Edit" : "Open") { ItemActions.open(item) }
                action("square.and.arrow.down", "Save as…") { ItemActions.saveAs(item) }
                action("folder", "Show in Finder") { ItemActions.reveal(item) }
                Spacer()
                KindBadge(item: item)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, hover ? 6 : 4)
            .opacity(hover ? 1 : 0.8)
        }
        .overlay(alignment: .topTrailing) {
            CardButton(symbol: "xmark", help: "Dismiss (stays in history)", plate: true) {
                PreviewStack.shared.dismiss(item.id)
            }
            .padding(6)
            .opacity(hover ? 1 : 0)
        }
        .frame(width: PreviewStack.cardSize.width, height: PreviewStack.cardSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(.white.opacity(hover ? 0.6 : 0.22), lineWidth: hover ? 1.5 : 1))
        .shadow(color: .black.opacity(hover ? 0.5 : 0.35), radius: hover ? 16 : 9, y: hover ? 8 : 4)
        .scaleEffect(hover ? 1.035 : 1)
        .offset(y: hover ? -2 : 0)
        .animation(.spring(duration: 0.28, bounce: 0.25), value: hover)
        .onHover { inside in
            hover = inside
            if inside { PreviewStack.shared.hold(item.id) } else { PreviewStack.shared.scheduleDismiss(item.id) }
        }
        .transition(.move(edge: Settings.stackOnRight ? .trailing : .leading).combined(with: .opacity))
    }

    private func action(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        CardButton(symbol: symbol, help: help, plate: false, action: action)
    }
}

/// An icon button on a preview card: lights up and grows a little under the pointer, dips when pressed.
private struct CardButton: View {
    let symbol: String
    let help: String
    /// Keeps a dark plate behind the icon even at rest (for the close button over a bright picture).
    let plate: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: plate ? 9 : 12, weight: plate ? .bold : .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 2)
                .frame(width: plate ? 22 : 30, height: plate ? 22 : 26)
                .background(hover ? Color.white.opacity(0.28) : (plate ? Color.black.opacity(0.55) : Color.clear),
                            in: RoundedRectangle(cornerRadius: plate ? 11 : 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .scaleEffect(hover ? 1.12 : 1)
        .animation(.spring(duration: 0.2), value: hover)
        .onHover { hover = $0 }
        .help(help)
    }
}

private struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - History window

final class HistoryWindow {
    static let shared = HistoryWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 660),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "XShot History"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            let glass = NSVisualEffectView()
            glass.material = .sidebar
            glass.blendingMode = .behindWindow
            glass.state = .active
            let host = NSHostingView(rootView: HistoryView())
            host.frame = glass.bounds
            host.autoresizingMask = [.width, .height]
            glass.addSubview(host)
            w.contentView = glass
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct HistoryView: View {
    @ObservedObject var library = Library.shared
    @State private var filter = 0

    private var shown: [LibraryItem] {
        switch filter {
        case 1: return library.items.filter { $0.meta.kind == .image }
        case 2: return library.items.filter { $0.meta.kind != .image }
        default: return library.items
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Picker("", selection: $filter) {
                    Text("All").tag(0)
                    Text("Screenshots").tag(1)
                    Text("Recordings").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
                HStack {
                    Text("History").font(.system(size: 15, weight: .semibold)).padding(.leading, 84)
                    Spacer()
                    Text("\(shown.count) items").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.trailing, 18)
            .frame(height: 52)
            if shown.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "camera.viewfinder").font(.system(size: 40, weight: .light))
                    Text("Nothing captured yet").font(.title3)
                    Text("Use the menu bar icon, or set your shortcuts in Settings").font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 18)], spacing: 22) {
                        ForEach(shown) { HistoryCell(item: $0) }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .padding(.bottom, 24)
                }
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 560, minHeight: 380)
    }
}

private struct HistoryCell: View {
    let item: LibraryItem
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Thumb(item: item)
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: 140)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(hover ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: hover ? 2 : 1))
                .overlay(alignment: .bottomTrailing) { KindBadge(item: item) }
                .shadow(color: .black.opacity(hover ? 0.28 : 0.14), radius: hover ? 10 : 5, y: hover ? 5 : 2)
                .scaleEffect(hover ? 1.02 : 1)
                .animation(.spring(duration: 0.25), value: hover)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .onTapGesture(count: 2) { ItemActions.open(item) }
                .onDrag { NSItemProvider(contentsOf: item.fileURL) ?? NSItemProvider() }
            HStack {
                Text(item.meta.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text("\(item.meta.width) × \(item.meta.height)")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .contextMenu {
            Button(item.meta.kind == .image ? "Edit" : "Open") { ItemActions.open(item) }
            Button("Copy") { ItemActions.copy(item) }
            Button("Show in Stack") { PreviewStack.shared.push(item) }
            Button("Save As…") { ItemActions.saveAs(item) }
            Button("Show in Finder") { ItemActions.reveal(item) }
            Divider()
            Button("Move to Trash", role: .destructive) {
                PreviewStack.shared.dismiss(item.id)
                Library.shared.delete(item)
            }
        }
    }
}
