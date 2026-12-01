import AppKit
import SwiftUI

/// Mouse layer for Shelf cards: click / ⌘-click / ⇧-click, double-click, hover,
/// context menu, and dragging MANY files at once (SwiftUI can only drag one item).
struct CardInteraction: NSViewRepresentable {
    var onClick: (NSEvent.ModifierFlags) -> Void
    var onDouble: () -> Void
    var onHover: (Bool) -> Void
    var dragItems: () -> [ShelfItem]
    var onDragBegan: ([ShelfItem]) -> Void
    var onDragEnded: (NSDragOperation) -> Void
    var onQuickLook: () -> Void
    var onCopy: () -> Void
    var onReveal: () -> Void
    var onOpen: () -> Void
    var onRemove: () -> Void
    var onClearAll: () -> Void
    var removeTitle: () -> String

    func makeNSView(context: Context) -> InteractionView { InteractionView() }

    func updateNSView(_ v: InteractionView, context: Context) {
        v.onClick = onClick; v.onDouble = onDouble; v.onHover = onHover
        v.dragItems = dragItems; v.onDragBegan = onDragBegan; v.onDragEnded = onDragEnded
        v.onQuickLook = onQuickLook; v.onCopy = onCopy; v.onReveal = onReveal; v.onOpen = onOpen
        v.onRemove = onRemove; v.onClearAll = onClearAll; v.removeTitle = removeTitle
    }

    final class InteractionView: NSView, NSDraggingSource {
        var onClick: ((NSEvent.ModifierFlags) -> Void)?
        var onDouble: (() -> Void)?
        var onHover: ((Bool) -> Void)?
        var dragItems: (() -> [ShelfItem])?
        var onDragBegan: (([ShelfItem]) -> Void)?
        var onDragEnded: ((NSDragOperation) -> Void)?
        var onQuickLook: (() -> Void)?
        var onCopy: (() -> Void)?
        var onReveal: (() -> Void)?
        var onOpen: (() -> Void)?
        var onRemove: (() -> Void)?
        var onClearAll: (() -> Void)?
        var removeTitle: (() -> String)?
        private var downEvent: NSEvent?
        private var dragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero,
                                           options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }

        // Scrolling is forwarded to the ScrollView underneath.
        override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

        override func mouseDown(with event: NSEvent) {
            window?.makeKey()
            downEvent = event; dragging = false
            if event.clickCount == 2 { onDouble?() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard !dragging, let down = downEvent else { return }
            let dx = event.locationInWindow.x - down.locationInWindow.x
            let dy = event.locationInWindow.y - down.locationInWindow.y
            guard hypot(dx, dy) > 4 else { return }
            dragging = true
            startDrag(with: down)
        }

        override func mouseUp(with event: NSEvent) {
            defer { downEvent = nil }
            guard !dragging, event.clickCount == 1 else { return }
            onClick?(event.modifierFlags)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            window?.makeKey()
            let m = NSMenu()
            let items: [(String, Selector)] = [
                ("Preview (Quick Look)", #selector(actQuickLook)),
                ("Copy (⌘C)", #selector(actCopy)),
                ("Show in Finder", #selector(actReveal)),
                ("Open", #selector(actOpen)),
            ]
            for (title, sel) in items {
                let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
                mi.target = self
                m.addItem(mi)
            }
            m.addItem(.separator())
            let rem = NSMenuItem(title: removeTitle?() ?? "Remove from Shelf", action: #selector(actRemove), keyEquivalent: "")
            rem.target = self
            m.addItem(rem)
            let clr = NSMenuItem(title: "Clear Shelf", action: #selector(actClearAll), keyEquivalent: "")
            clr.target = self
            m.addItem(clr)
            return m
        }

        @objc private func actQuickLook() { onQuickLook?() }
        @objc private func actCopy() { onCopy?() }
        @objc private func actReveal() { onReveal?() }
        @objc private func actOpen() { onOpen?() }
        @objc private func actRemove() { onRemove?() }
        @objc private func actClearAll() { onClearAll?() }

        private func startDrag(with event: NSEvent) {
            guard let items = dragItems?(), !items.isEmpty else { return }
            onDragBegan?(items)
            let p = convert(event.locationInWindow, from: nil)
            let dragging: [NSDraggingItem] = items.enumerated().map { idx, it in
                let di = NSDraggingItem(pasteboardWriter: it.url as NSURL)
                let img = ThumbCache.shared.items[it.path]?.image ?? NSWorkspace.shared.icon(forFile: it.path)
                let off = CGFloat(min(idx, 4)) * 6          // small stack when many files
                di.setDraggingFrame(NSRect(x: p.x - 36 + off, y: p.y - 36 - off, width: 72, height: 72), contents: img)
                return di
            }
            beginDraggingSession(with: dragging, event: event, source: self)
        }

        // Inside the app = drag to the trash zone (.delete); outside = copy/move like Finder.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.delete] : [.copy, .move]
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragging = false
            downEvent = nil
            onDragEnded?(operation)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                dragging = false
                downEvent = nil
            }
        }
    }
}

/// Pure-AppKit background layer for marquee selection in empty Shelf space,
/// so it does not fight CardInteraction for gestures inside the ScrollView.
struct MarqueeBackground: NSViewRepresentable {
    var onStart: (CGPoint, NSEvent.ModifierFlags) -> Void
    var onDrag: (CGPoint) -> Void
    var onEnd: () -> Void

    func makeNSView(context: Context) -> View { View() }

    func updateNSView(_ v: View, context: Context) {
        v.onStart = onStart
        v.onDrag = onDrag
        v.onEnd = onEnd
    }

    final class View: NSView {
        var onStart: ((CGPoint, NSEvent.ModifierFlags) -> Void)?
        var onDrag: ((CGPoint) -> Void)?
        var onEnd: (() -> Void)?
        private var active = false

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

        override func mouseDown(with event: NSEvent) {
            window?.makeKey()
            active = true
            let pt = convert(event.locationInWindow, from: nil)
            onStart?(pt, event.modifierFlags)
        }

        override func mouseDragged(with event: NSEvent) {
            guard active else { return }
            let pt = convert(event.locationInWindow, from: nil)
            onDrag?(pt)
        }

        override func mouseUp(with event: NSEvent) {
            guard active else { return }
            active = false
            onEnd?()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil && active {
                active = false
                onEnd?()
            }
        }
    }
}
