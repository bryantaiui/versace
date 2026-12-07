import AppKit
import SwiftUI

/// Resizable pop-out window for longer equations and matrix calculations (shares the same MathStore).
final class MathWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private let state: AppState

    init(state: AppState) { self.state = state }

    var isOpen: Bool { window?.isVisible == true }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Math — Versace"
            w.minSize = NSSize(width: 520, height: 420)
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
            w.collectionBehavior.insert(.moveToActiveSpace)
            Self.installContent(state: state, in: w)
            w.setFrameAutosaveName("VersaceMathWindow")
            let restored = w.setFrameUsingName("VersaceMathWindow")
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

    private static func installContent(state: AppState, in window: NSWindow) {
        let backdrop = NSVisualEffectView()
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .followsWindowActiveState
        let root = MathView(store: state.math,
                            editing: Binding(get: { state.editing }, set: { state.editing = $0 }),
                            compact: false)
            .padding([.horizontal, .bottom], 16)
        let host = NSHostingView(rootView: root)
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
