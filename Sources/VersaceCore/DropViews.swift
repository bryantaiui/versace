import AppKit

private func fileURLs(from sender: NSDraggingInfo) -> [URL] {
    (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
}

/// Root view of the popover. Hosts the SwiftUI content and accepts file drops from other apps;
/// during an internal card drag it turns the Shelf header into a "drag here to remove" zone.
final class PopoverContainerView: NSView {
    var onDragEnter: (() -> Void)?
    var onDragExit: (() -> Void)?
    var onDrop: (([URL]) -> Bool)?
    /// Location-aware external file drag hooks (optional: falls back to `onDragEnter` / `onDrop` when nil).
    var onExternalDragMove: ((NSPoint, [URL]) -> Void)?
    var onExternalDropAt: ((NSPoint, [URL]) -> Bool)?
    var isInternalDrag: (() -> Bool)?
    var isInTrashZone: ((NSPoint) -> Bool)?
    var onTrashHover: ((Bool) -> Void)?
    var onTrashDrop: (() -> Bool)?
    var onMouseEnter: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { onMouseEnter?() }

    /// Drag location in this view's own coordinates (the popover window adds bezel insets).
    private func local(_ sender: NSDraggingInfo) -> NSPoint { convert(sender.draggingLocation, from: nil) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isInternalDrag?() == true {
            let hot = isInTrashZone?(local(sender)) ?? false
            onTrashHover?(hot)
            return hot ? .delete : []
        }
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        if let onExternalDragMove { onExternalDragMove(local(sender), urls) }
        else { onDragEnter?() }
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isInternalDrag?() == true {
            let hot = isInTrashZone?(local(sender)) ?? false
            onTrashHover?(hot)
            return hot ? .delete : []
        }
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        onExternalDragMove?(local(sender), urls)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if isInternalDrag?() == true { onTrashHover?(false); return }
        onDragExit?()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isInternalDrag?() == true {
            let hot = isInTrashZone?(local(sender)) ?? false
            onTrashHover?(false)
            return hot ? (onTrashDrop?() ?? false) : false
        }
        let urls = fileURLs(from: sender)
        let pt = local(sender)
        onDragExit?()
        if let onExternalDropAt { return onExternalDropAt(pt, urls) }
        return onDrop?(urls) ?? false
    }
}

extension PopoverContainerView {
    /// Standard Shelf drop behaviour: add files dropped from other apps, and a "drag here to remove" zone for cards
    /// dragged out of the Shelf itself.
    func wireShelfDrops(_ shelf: ShelfModel, trashZone: @escaping (NSPoint) -> Bool, onAdd: @escaping () -> Void = {}) {
        onDragEnter = { [weak shelf] in shelf?.dragActive = true }
        onDragExit = { [weak shelf] in shelf?.dragActive = false }
        onDrop = { [weak shelf] urls in
            guard let shelf else { return false }
            shelf.dragActive = false
            if shelf.addToShelf(urls) { onAdd() }
            return !urls.isEmpty
        }
        isInternalDrag = { [weak shelf] in shelf?.isInternalDrag ?? false }
        isInTrashZone = trashZone
        onTrashHover = { [weak shelf] hot in if shelf?.trashHover != hot { shelf?.trashHover = hot } }
        onTrashDrop = { [weak shelf] in
            guard let shelf else { return false }
            let ids = shelf.draggingShelfIDs
            shelf.draggingShelfIDs = []
            shelf.trashHover = false
            shelf.removeIDs(ids)
            return !ids.isEmpty
        }
    }
}

/// Transparent layer over the menu bar button: accepts file drops without the popover being open,
/// and forwards plain clicks to the button so it still toggles the popover.
final class StatusDropView: NSView {
    var onDragEnter: (() -> Void)?
    var onDragExit: (() -> Void)?
    var onDrop: (([URL]) -> Bool)?
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !fileURLs(from: sender).isEmpty else { return [] }
        onDragEnter?()
        return .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURLs(from: sender).isEmpty ? [] : .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { onDragExit?() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragExit?()
        return onDrop?(fileURLs(from: sender)) ?? false
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
