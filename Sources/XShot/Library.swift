import AppKit
import AVFoundation
import UniformTypeIdentifiers

enum ItemKind: String, Codable { case image, video, gif }

struct ItemMeta: Codable, Equatable {
    var id: UUID
    var kind: ItemKind
    var createdAt: Date
    var fileName: String
    var width: Int
    var height: Int
    var duration: Double?
}

struct LibraryItem: Identifiable, Equatable {
    var meta: ItemMeta
    let dir: URL
    /// Bumped whenever the rendered file changes, so thumbnails refresh.
    var version: Int

    var id: UUID { meta.id }
    /// The file the user gets: copy, drag, save.
    var fileURL: URL { dir.appendingPathComponent(meta.fileName) }
    /// The untouched capture the editor works from.
    var originalURL: URL { dir.appendingPathComponent("original.png") }
    var docURL: URL { dir.appendingPathComponent("doc.json") }
    var thumbURL: URL { dir.appendingPathComponent("thumb.jpg") }
}

/// Everything XShot captured, newest first. Each item lives in its own folder:
/// the output file, and for screenshots the original plus the editable annotations.
final class Library: ObservableObject {
    static let shared = Library()

    @Published private(set) var items: [LibraryItem] = []
    let root: URL
    private let fm = FileManager.default

    private init() {
        root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("XShot/Library", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        items = dirs.compactMap { dir -> LibraryItem? in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
                  let meta = try? decoder.decode(ItemMeta.self, from: data) else { return nil }
            return LibraryItem(meta: meta, dir: dir, version: 0)
        }.sorted { $0.meta.createdAt > $1.meta.createdAt }
    }

    func item(_ id: UUID) -> LibraryItem? { items.first { $0.id == id } }

    private func newItem(kind: ItemKind, ext: String, width: Int, height: Int, duration: Double? = nil) -> LibraryItem? {
        let id = UUID()
        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let now = Date()
        let meta = ItemMeta(id: id, kind: kind, createdAt: now, fileName: "XShot \(f.string(from: now)).\(ext)",
                            width: width, height: height, duration: duration)
        return LibraryItem(meta: meta, dir: dir, version: 0)
    }

    private func saveMeta(_ item: LibraryItem) {
        if let data = try? JSONEncoder().encode(item.meta) {
            try? data.write(to: item.dir.appendingPathComponent("meta.json"))
        }
    }

    private func writeThumb(_ image: CGImage, for item: LibraryItem) {
        if let t = ImageFiles.thumbnail(of: image) {
            ImageFiles.write(t, to: item.thumbURL, type: .jpeg, quality: 0.8)
        }
    }

    @discardableResult
    func addImage(_ image: CGImage) -> LibraryItem? {
        guard let item = newItem(kind: .image, ext: "png", width: image.width, height: image.height),
              ImageFiles.write(image, to: item.originalURL) else { return nil }
        try? fm.copyItem(at: item.originalURL, to: item.fileURL)
        writeThumb(image, for: item)
        saveMeta(item)
        items.insert(item, at: 0)
        return item
    }

    /// Moves a finished recording (or exported GIF) into the library.
    @discardableResult
    func addFile(from url: URL, kind: ItemKind) async -> LibraryItem? {
        var size = CGSize.zero
        var duration: Double?
        var poster: CGImage?
        if kind == .video {
            let asset = AVURLAsset(url: url)
            duration = (try? await asset.load(.duration))?.seconds
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let natural = try? await track.load(.naturalSize) { size = natural }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 1040, height: 1040)
            poster = try? await gen.image(at: .zero).image
        } else {
            poster = ImageFiles.load(url)
            if let poster { size = CGSize(width: poster.width, height: poster.height) }
        }
        return await MainActor.run {
            guard let item = self.newItem(kind: kind, ext: url.pathExtension, width: Int(size.width),
                                          height: Int(size.height), duration: duration) else { return nil }
            do { try self.fm.moveItem(at: url, to: item.fileURL) } catch { return nil }
            if let poster { self.writeThumb(poster, for: item) }
            self.saveMeta(item)
            self.items.insert(item, at: 0)
            return item
        }
    }

    func loadDoc(_ item: LibraryItem) -> EditDocument {
        guard let data = try? Data(contentsOf: item.docURL),
              let doc = try? JSONDecoder().decode(EditDocument.self, from: data) else { return EditDocument() }
        return doc
    }

    /// Stores the edits and re-renders the output file. The original stays as captured.
    func updateImage(_ item: LibraryItem, rendered: CGImage, doc: EditDocument) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        if let data = try? JSONEncoder().encode(doc) { try? data.write(to: item.docURL) }
        ImageFiles.write(rendered, to: item.fileURL)
        writeThumb(rendered, for: item)
        items[i].meta.width = rendered.width
        items[i].meta.height = rendered.height
        items[i].version += 1
        saveMeta(items[i])
    }

    func delete(_ item: LibraryItem) {
        try? fm.trashItem(at: item.dir, resultingItemURL: nil)
        items.removeAll { $0.id == item.id }
    }
}

// MARK: - Actions shared by the stack and the history

enum ItemActions {
    static func open(_ item: LibraryItem) {
        switch item.meta.kind {
        case .image: EditorWindows.shared.open(item)
        case .video: VideoWindows.shared.open(item)
        case .gif: NSWorkspace.shared.open(item.fileURL)
        }
    }

    /// Puts a fresh capture on the clipboard straight from memory, before it is saved anywhere.
    static func copy(image: CGImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))])
    }

    static func copy(_ item: LibraryItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if item.meta.kind == .image, let image = NSImage(contentsOf: item.fileURL) {
            pb.writeObjects([image])
        } else {
            pb.writeObjects([item.fileURL as NSURL])
        }
    }

    static func saveAs(_ item: LibraryItem) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.meta.fileName
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? FileManager.default.removeItem(at: url)
        do { try FileManager.default.copyItem(at: item.fileURL, to: url) } catch { showError("Could not save the file", error) }
    }

    static func reveal(_ item: LibraryItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
    }
}

enum ThumbCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for item: LibraryItem) -> NSImage? {
        let key = "\(item.id.uuidString)-\(item.version)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = NSImage(contentsOf: item.thumbURL) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}
