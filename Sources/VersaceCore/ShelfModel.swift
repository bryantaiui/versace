import AppKit
import Foundation

/// Which display a screenshot came from (built-in MacBook vs external monitor).
enum ScreenshotDisplay: String, Codable, Hashable { case macbook, external }

/// A file "parked" on the Shelf: only a reference to its original location (never copied).
struct ShelfItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var path: String
    var added = Date()
    var display: ScreenshotDisplay? = nil
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

/// Shelf state: items, selection, undo, clipboard, Quick Look, persistence.
final class ShelfModel: ObservableObject {
    /// Disabled by `--selftest` so fixtures never overwrite real data.
    static var persistEnabled = true

    @Published var shelf: [ShelfItem] = [] {
        didSet {
            if !suppressSave { saveShelf() }
            let ids = Set(shelf.map(\.id))
            if !selected.isSubset(of: ids) { selected = selected.intersection(ids) }
        }
    }
    @Published var selected = Set<UUID>()
    var anchorID: UUID?
    /// True while an external file drag is hovering over the popover.
    @Published var dragActive = false
    /// Card that just arrived (highlighted briefly).
    @Published var lastAddedID: UUID? = nil
    /// IDs of cards being dragged internally (shows the trash zone, prevents double drops).
    @Published var draggingShelfIDs = Set<UUID>() {
        didSet { if oldValue.isEmpty && !draggingShelfIDs.isEmpty { onDragStarted?() } }
    }
    /// Fired when a card drag begins (cancels the screenshot auto-peek).
    var onDragStarted: (() -> Void)?
    @Published var trashHover = false
    /// Names of files currently downloading in ~/Downloads.
    @Published var activeDownloads: [String] = []
    @Published var canUndoShelf = false
    /// Brief feedback after ⌘C.
    @Published var copiedToast = false
    /// True when more than one display is connected (enables screenshot display badges).
    @Published var hasMultipleDisplays: Bool = NSScreen.screens.count > 1
    /// Remove cards automatically after a successful drag-out (undoable with ⌘Z).
    var autoRemoveOnDrag = false

    var isInternalDrag: Bool { !draggingShelfIDs.isEmpty }
    var downloading: Bool { !activeDownloads.isEmpty }
    var showDisplayBadges: Bool { hasMultipleDisplays || shelf.contains { $0.display == .external } }

    /// Called when items are added (the shell flashes the menu bar icon).
    var onItemsAdded: (([ShelfItem]) -> Void)?
    /// Opens system Quick Look: urls + starting index.
    var onQuickLook: (([URL], Int) -> Void)?
    /// Asks the shell to make the popover window key so keyboard shortcuts work.
    var onFocusPanel: (() -> Void)?

    private var undoSnapshot: [ShelfItem]? = nil
    private var undoHideWork: DispatchWorkItem? = nil
    private var copiedWork: DispatchWorkItem? = nil
    private let saveQueue = DispatchQueue(label: "versace.shelf.save", qos: .utility)
    private var suppressSave = false

    // MARK: Adding

    @discardableResult
    func addToShelf(_ urls: [URL]) -> Bool {
        var next = shelf
        var addedItems: [ShelfItem] = []
        for u in urls where u.isFileURL {
            let p = u.standardizedFileURL.path
            guard !next.contains(where: { $0.path == p }) else { continue }
            let item = ShelfItem(path: p, display: FS.screenshotDisplay(at: p))
            next.insert(item, at: 0)
            addedItems.append(item)
        }
        guard !addedItems.isEmpty else { return false }
        shelf = next
        undoHideWork?.cancel()
        undoSnapshot = nil
        canUndoShelf = false
        selected = []
        lastAddedID = shelf.first?.id
        trimThumbCache()
        let id = lastAddedID
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.lastAddedID == id { self?.lastAddedID = nil }
        }
        onItemsAdded?(addedItems)
        return true
    }

    // MARK: Selection & preview

    func click(_ item: ShelfItem, mods: NSEvent.ModifierFlags) {
        lastAddedID = nil
        if mods.contains(.command) {
            if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
            anchorID = item.id
        } else if mods.contains(.shift), let a = anchorID,
                  let ai = shelf.firstIndex(where: { $0.id == a }),
                  let bi = shelf.firstIndex(where: { $0.id == item.id }) {
            selected = Set(shelf[min(ai, bi)...max(ai, bi)].map(\.id))
        } else {
            selected = [item.id]; anchorID = item.id
        }
    }

    /// Quick Look for one item (browsing the whole Shelf from it) or the current selection.
    func quickLook(item: ShelfItem? = nil) {
        guard !shelf.isEmpty else { return }
        if let item {
            let idx = shelf.firstIndex(where: { $0.id == item.id }) ?? 0
            onQuickLook?(shelf.map(\.url), idx)
            return
        }
        let picked = shelf.filter { selected.contains($0.id) }
        if picked.count > 1 {
            onQuickLook?(picked.map(\.url), 0)
        } else if let one = picked.first, let idx = shelf.firstIndex(where: { $0.id == one.id }) {
            onQuickLook?(shelf.map(\.url), idx)
        } else {
            onQuickLook?(shelf.map(\.url), 0)
        }
    }

    /// Items that travel with a drag: the whole selection, or just this card if it isn't selected.
    func dragItems(for item: ShelfItem) -> [ShelfItem] {
        lastAddedID = nil
        if !selected.contains(item.id) { selected = [item.id]; anchorID = item.id }
        return shelf.filter { selected.contains($0.id) }
    }

    func selectAll() { selected = Set(shelf.map(\.id)) }
    func clearSelection() { if !selected.isEmpty { selected = [] } }

    func moveSelection(by delta: Int) {
        guard !shelf.isEmpty else { return }
        lastAddedID = nil
        let nextIndex: Int
        if let curID = anchorID ?? selected.first, let idx = shelf.firstIndex(where: { $0.id == curID }) {
            nextIndex = max(0, min(shelf.count - 1, idx + delta))
        } else {
            nextIndex = delta >= 0 ? 0 : shelf.count - 1
        }
        let target = shelf[nextIndex].id
        selected = [target]
        anchorID = target
    }

    // MARK: Removing & undo

    private func recordUndo() {
        guard !shelf.isEmpty else { return }
        undoSnapshot = shelf
        canUndoShelf = true
        undoHideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.canUndoShelf = false }
        undoHideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: w)
    }

    func undoShelfRemove() {
        guard let prev = undoSnapshot else { return }
        undoHideWork?.cancel()
        undoSnapshot = nil
        canUndoShelf = false
        shelf = prev
    }

    func removeIDs(_ ids: Set<UUID>) {
        guard !ids.isEmpty, shelf.contains(where: { ids.contains($0.id) }) else { return }
        recordUndo()
        shelf.removeAll { ids.contains($0.id) }
        trimThumbCache()
    }

    func removeSelected() { removeIDs(selected) }
    func removeFromShelf(_ item: ShelfItem) { removeIDs([item.id]) }

    func clearShelf() {
        guard !shelf.isEmpty else { return }
        recordUndo()
        shelf = []
        trimThumbCache()
    }

    /// Drop items whose file was moved/deleted (e.g. after dragging out then moving). Checked off the main thread.
    func pruneShelf() {
        let snapshot = shelf
        guard !snapshot.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let dead = Set(snapshot.filter { !FS.exists($0.path) }.map(\.id))
            guard !dead.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                let alive = self.shelf.filter { !dead.contains($0.id) }
                if alive.count != self.shelf.count {
                    self.shelf = alive
                    self.trimThumbCache()
                }
            }
        }
    }

    private func trimThumbCache() {
        var keep = Set(shelf.map(\.path))
        if let u = undoSnapshot { keep.formUnion(u.map(\.path)) }
        ThumbCache.shared.trim(keeping: keep)
    }

    // MARK: Keyboard (shared by the popover and the floating Shelf)

    /// Space = Quick Look, ⌘C copy, ⌘A select all, ⌘Z undo, arrows move, Delete / ⌘⌫ remove. Returns true if handled.
    func handleKey(keyCode: Int, mods: NSEvent.ModifierFlags, key: String?, quickLookVisible ql: Bool) -> Bool {
        let mods = mods.intersection(.deviceIndependentFlagsMask)
        if keyCode == 49 && mods.isEmpty { quickLook(); return true }                          // Space
        if mods == .command && key == "c" { copySelectedToClipboard(); return true }
        if mods == .command && key == "a" { selectAll(); return true }
        if mods == .command && key == "z" { undoShelfRemove(); return true }
        if mods.isEmpty && !ql {
            switch keyCode {
            case 123: moveSelection(by: -1); return true                                       // ←
            case 124: moveSelection(by: 1); return true                                        // →
            case 126: moveSelection(by: -3); return true                                       // ↑
            case 125: moveSelection(by: 3); return true                                        // ↓
            default: break
            }
        }
        let isDelete = keyCode == 51 || keyCode == 117
        if mods == .command && isDelete {
            if !selected.isEmpty { removeSelected() } else { clearShelf() }
            return true
        }
        if isDelete && mods.isEmpty && !selected.isEmpty { removeSelected(); return true }
        return false
    }

    // MARK: Clipboard

    func copySelectedToClipboard() {
        let targets = selected.isEmpty ? (shelf.first.map { [$0] } ?? []) : shelf.filter { selected.contains($0.id) }
        guard !targets.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(targets.map { $0.url as NSURL })
        if targets.count == 1, let img = NSImage(contentsOf: targets[0].url), let tiff = img.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
        copiedToast = true
        copiedWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.copiedToast = false }
        copiedWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
    }

    // MARK: Persistence

    func load() {
        guard let d = try? Data(contentsOf: Paths.shelf),
              let items = try? JSONDecoder().decode([ShelfItem].self, from: d) else { return }
        let alive = items.filter { FS.exists($0.path) }
        suppressSave = true
        shelf = alive
        suppressSave = false
        if alive.count != items.count { saveShelf() }
    }

    private func saveShelf() {
        guard Self.persistEnabled else { return }
        let snapshot = shelf
        saveQueue.async {
            guard let d = try? JSONEncoder().encode(snapshot) else { return }
            try? d.write(to: Paths.shelf, options: .atomic)
        }
    }
}
