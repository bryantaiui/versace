import AppKit
import SwiftUI

/// The resizable "pop-out" window for Grades: same store and views as the popover tab, roomier layout.
final class GradesWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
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
            w.contentView = Self.makeContent(store: store, window: w)
            w.setFrameAutosaveName("VersaceGradesWindow")
            if !w.setFrameUsingName("VersaceGradesWindow") { w.center() }
            w.delegate = self
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// System vibrancy behind the same views as the panel; the content starts below the transparent title bar.
    private static func makeContent(store: GradesStore, window: NSWindow) -> NSView {
        let backdrop = NSVisualEffectView()
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .followsWindowActiveState
        let host = NSHostingView(rootView: GradesView(store: store, compact: false).padding([.horizontal, .bottom], 16))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(host)
        let top = (window.contentLayoutGuide as? NSLayoutGuide)?.topAnchor ?? backdrop.topAnchor
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: top),
            host.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        ])
        return backdrop
    }

}
