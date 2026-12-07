import AppKit
import SwiftUI

/// The resizable "pop-out" window for Grades: same store and views as the popover tab, roomier layout.
final class GradesWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private let store: GradesStore

    init(store: GradesStore) { self.store = store }

    var isOpen: Bool { window?.isVisible == true }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 780),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Grades — Versace"
            w.minSize = NSSize(width: 520, height: 420)
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
            w.collectionBehavior.insert(.moveToActiveSpace)
            Self.installContent(store: store, in: w)
            w.setFrameAutosaveName("VersaceGradesWindow")
            let restored = w.setFrameUsingName("VersaceGradesWindow")
            let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(w.frame) }
            if !restored || !onScreen { w.center() }
            w.delegate = self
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

    func close() { window?.close() }

    /// System vibrancy behind the same views as the panel; the content starts below the transparent title bar.
    private static func installContent(store: GradesStore, in window: NSWindow) {
        let backdrop = NSVisualEffectView()
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .followsWindowActiveState
        let host = NSHostingView(rootView: GradesView(store: store, compact: false).padding([.horizontal, .bottom], 16))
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

}
