import AppKit
import SwiftUI

/// Resizable pop-out window for longer equations and matrix calculations (shares the same MathStore).
final class MathWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let state: AppState

    init(state: AppState) { self.state = state }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Math — Versace"
            w.minSize = NSSize(width: 520, height: 420)
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
            w.contentView = Self.makeContent(state: state, window: w)
            w.setFrameAutosaveName("VersaceMathWindow")
            if !w.setFrameUsingName("VersaceMathWindow") { w.center() }
            w.delegate = self
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private static func makeContent(state: AppState, window: NSWindow) -> NSView {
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
