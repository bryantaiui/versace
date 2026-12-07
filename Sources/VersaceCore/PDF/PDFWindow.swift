import AppKit
import SwiftUI

/// The pop-out "PDF Studio" window, built like the Grades window. Unlike it, everything inside is released when the
/// window closes, so loaded documents cost nothing afterwards.
final class PDFWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 1040, height: 720)
    static let minimumSize = NSSize(width: 760, height: 520)
    static let autosaveName = "VersacePDFWindow"

    private(set) var window: NSWindow?
    private(set) var model: PDFStudioModel?
    private let store: PDFStore
    /// Asks before throwing away unsaved edits (replaceable so tests don't show an alert).
    var confirmDiscard: () -> Bool = {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Discard unsaved PDF edits?"
        alert.informativeText = "Changes in PDF Studio that haven't been saved will be lost."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        return alert.runModal() == .alertSecondButtonReturn
    }

    init(store: PDFStore) { self.store = store }

    var isOpen: Bool { window?.isVisible == true }
    var hasUnsavedWork: Bool { model?.hasUnsavedWork ?? false }

    func show() {
        if window == nil {
            let model = PDFStudioModel(store: store)
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "PDF Studio — Versace"
            w.minSize = Self.minimumSize
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
            w.collectionBehavior.insert(.moveToActiveSpace)
            Self.installContent(model: model, in: w)
            w.setFrameAutosaveName(Self.autosaveName)
            let restored = w.setFrameUsingName(Self.autosaveName)
            let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(w.frame) }
            if !restored || !onScreen { w.center() }
            w.delegate = self
            self.model = model
            window = w
        }
        if let w = window {
            if w.isMiniaturized { w.deminiaturize(nil) }
            if w.isVisible && !w.isOnActiveSpace {
                w.orderOut(nil) // Detach from the old Desktop so .moveToActiveSpace brings it to the active Space.
            }
            w.collectionBehavior.insert(.moveToActiveSpace)
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(w.frame) }) { w.center() }
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        }
    }

    /// System vibrancy behind the Studio; the content starts below the transparent title bar.
    private static func installContent(model: PDFStudioModel, in window: NSWindow) {
        let backdrop = NSVisualEffectView()
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .followsWindowActiveState
        let host = NSHostingView(rootView: PDFStudioView(model: model))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(host)
        // The window's layout guide can only be constrained to once the backdrop is inside the window.
        window.contentView = backdrop
        let top = (window.contentLayoutGuide as? NSLayoutGuide)?.topAnchor ?? backdrop.topAnchor
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: top),
            host.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        ])
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !hasUnsavedWork || confirmDiscard() }

    func windowWillClose(_ notification: Notification) {
        model?.shutdown()
        window?.delegate = nil
        window?.contentView = nil
        window = nil
        model = nil
    }
}
