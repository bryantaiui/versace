import AppKit
import QuickLookThumbnailing

/// QuickLook thumbnails for Shelf cards (images, PDFs, documents, …).
/// Bounded LRU so memory stays predictable while undo (⌘Z) still restores cards instantly.
final class ThumbCache: ObservableObject {
    static let shared = ThumbCache()

    struct Thumb { let image: NSImage; let isPreview: Bool }

    private let maxEntries: Int
    @Published private(set) var items: [String: Thumb] = [:]
    private var order: [String] = []
    private var pending = Set<String>()

    init(maxEntries: Int = 24) {
        self.maxEntries = max(1, maxEntries)
    }

    var count: Int { items.count }

    func thumb(for path: String) -> Thumb? {
        guard let t = items[path] else { return nil }
        touch(path)
        return t
    }

    private func touch(_ path: String) {
        if let idx = order.firstIndex(of: path) {
            order.remove(at: idx)
        }
        order.append(path)
    }

    func insert(_ thumb: Thumb, for path: String) {
        items[path] = thumb
        touch(path)
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            items.removeValue(forKey: oldest)
        }
    }

    func trim(keeping paths: Set<String>) {
        order.removeAll { path in
            if paths.contains(path) { return false }
            items.removeValue(forKey: path)
            return true
        }
    }

    func load(_ path: String) {
        if items[path] != nil {
            touch(path)
            return
        }
        guard !pending.contains(path) else { return }
        pending.insert(path)
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path),
                                               size: CGSize(width: 120, height: 90), scale: 2,
                                               representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending.remove(path)
                let t: Thumb
                if let rep, rep.type == .thumbnail {
                    t = Thumb(image: rep.nsImage, isPreview: true)
                } else {
                    t = Thumb(image: NSWorkspace.shared.icon(forFile: path), isPreview: false)
                }
                self.insert(t, for: path)
            }
        }
    }
}
