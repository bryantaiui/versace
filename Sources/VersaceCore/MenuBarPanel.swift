import AppKit
import SwiftUI

// MARK: - Pure placement & close policy (testable)

enum PanelPlacement {
    static let gap: CGFloat = 4
    static let margin: CGFloat = 8

    /// Frame (AppKit coordinates) for a panel hanging directly under the status item: centred on the icon, top edge a few
    /// points below it, and always kept fully inside the display's visible area. If the menu bar is hidden (full-screen app)
    /// the icon sits above the screen, so the panel just hangs from the top edge. No anchor → top-right corner.
    static func frame(size: CGSize, anchor: CGRect?, visible v: CGRect) -> CGRect {
        let midX = anchor?.midX ?? (v.maxX - margin - size.width / 2)
        let top = min((anchor?.minY ?? v.maxY) - gap, v.maxY)
        var x = midX - size.width / 2
        x = min(max(x, v.minX + margin), v.maxX - margin - size.width)
        var y = top - size.height
        y = max(y, v.minY + margin)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}

enum PanelCloseReason { case outsideClick, escape, iconToggle, peekTimer, dragExit, popOut, spaceChange, programmatic }

enum PanelPolicy {
    /// How far around the menu bar button a click still counts as "on the icon".
    static let anchorSlop: CGFloat = 2

    /// True when a click (screen coordinates) landed on the status item. Such clicks belong to the icon alone: if the
    /// outside-click monitor closed the panel too, the icon's toggle would immediately reopen it.
    static func isOnAnchor(_ point: CGPoint, anchor: CGRect?) -> Bool {
        guard let anchor else { return false }
        return anchor.insetBy(dx: -anchorSlop, dy: -anchorSlop).contains(point)
    }

    /// Pinned = it stays open until you unpin it or click the menu bar icon: outside clicks, Esc and finished peeks
    /// don't close it. Unpinned = a normal popover.
    static func closes(pinned: Bool, reason: PanelCloseReason) -> Bool {
        switch reason {
        case .iconToggle, .popOut, .programmatic: return true
        case .outsideClick, .escape, .peekTimer, .dragExit, .spaceChange: return !pinned
        }
    }
}

/// Pure hit-testing for external file drags over the panel: top Shelf/PDF tabs switch tabs, bottom dock chooses
/// Shelf vs PDF explicitly, and the middle body uses the active tab (defaulting non-PDF tabs to Shelf).
enum PanelDropLayout {
    static let dockHitHeight: CGFloat = 76

    static func destination(at point: NSPoint, in bounds: CGRect,
                            selectedTab: AppTab) -> (target: DropTarget, switchTab: AppTab?, inDock: Bool) {
        if point.y >= bounds.height - Metrics.tabBarH {
            let sidePad: CGFloat = 10
            let spacing: CGFloat = 2
            let settingsW: CGFloat = 30
            let count = CGFloat(AppTab.primary.count + 1)            // primary tabs + "More" menu
            let tabW = max(1, (bounds.width - sidePad * 2 - settingsW - spacing * count) / count)
            let step = tabW + spacing
            if point.x >= sidePad && point.x < sidePad + step {
                return (.shelf, .shelf, false)
            }
            let moreStart = sidePad + CGFloat(AppTab.primary.count) * step
            if point.x >= moreStart && point.x < moreStart + step {
                return (.pdf, .pdf, false)
            }
            return (selectedTab == .pdf ? .pdf : .shelf, nil, false)
        }
        if point.y <= dockHitHeight {
            return (point.x < bounds.midX ? .shelf : .pdf, nil, true)
        }
        if selectedTab == .pdf {
            return (.pdf, nil, false)
        }
        return (.shelf, .shelf, false)
    }
}

// MARK: - Window pieces

private final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }          // clicking a card or a text field makes it key — without activating Versace
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The panel's backdrop: Liquid Glass (`NSGlassEffectView`, macOS 26+) when the system has it, otherwise rounded
/// vibrancy with a soft light rim. The glass class is looked up at runtime so older SDKs still compile this.
/// (The window's own shadow follows the rounded shape.)
final class PanelBackgroundView: NSView {
    static let glassCornerRadius: CGFloat = 22
    static let fallbackCornerRadius: CGFloat = 20
    static var systemGlassClass: NSView.Type? { NSClassFromString("NSGlassEffectView") as? NSView.Type }

    /// The glass view or the vibrancy view that fills this one.
    let effectView: NSView
    /// What is shown on top of the backdrop.
    let content: NSView
    let usesGlass: Bool
    var cornerRadius: CGFloat { usesGlass ? Self.glassCornerRadius : Self.fallbackCornerRadius }

    init(frame: NSRect, content: NSView, glassClass: NSView.Type? = PanelBackgroundView.systemGlassClass) {
        self.content = content
        usesGlass = glassClass != nil
        effectView = glassClass?.init(frame: NSRect(origin: .zero, size: frame.size)) ?? NSVisualEffectView()
        super.init(frame: frame)
        effectView.frame = bounds
        effectView.autoresizingMask = [.width, .height]
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        // Keep scrolled content inside the rounded shape.
        content.wantsLayer = true
        Self.round(content, cornerRadius)

        if let v = effectView as? NSVisualEffectView, !usesGlass {
            v.material = .hudWindow
            v.blendingMode = .behindWindow
            v.state = .active                          // keep the vibrancy even though Versace is not the active app
            v.wantsLayer = true
            Self.round(v, cornerRadius)
            v.layer?.borderWidth = 0.5
            v.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            v.addSubview(content)
        } else {
            // KVC is guarded: an unknown key would raise.
            if effectView.responds(to: NSSelectorFromString("setCornerRadius:")) {
                effectView.setValue(Double(cornerRadius), forKey: "cornerRadius")
            }
            if effectView.responds(to: NSSelectorFromString("setStyle:")) { effectView.setValue(0, forKey: "style") }
            if effectView.responds(to: NSSelectorFromString("setContentView:")) {
                effectView.setValue(content, forKey: "contentView")
            } else {
                effectView.addSubview(content)
            }
        }
        addSubview(effectView)
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func round(_ view: NSView, _ radius: CGFloat) {
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
    }
}

// MARK: - Controller

/// The one Versace surface: a borderless, non-activating panel hanging under the menu bar icon. Replaces NSPopover so it can
/// be pinned: pinned, it stays open and visible on every Desktop (and over full-screen apps) without taking focus.
final class MenuBarPanelController: NSObject {
    static let peekSeconds = 3.5
    static let dragHideSeconds = 0.40
    static let iconDropPeekSeconds = 2.6
    static let behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

    struct Anchor { var frame: CGRect; var visible: CGRect; var window: NSWindow? = nil }

    private let state: AppState
    private let anchorProvider: () -> Anchor?
    private(set) var panel: NSPanel?
    private var container: PopoverContainerView?
    private var hosting: NSHostingView<RootView>?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var clickMonitor: Any?
    private var moveObs: NSObjectProtocol?
    private var screenObs: NSObjectProtocol?
    private var spaceObs: NSObjectProtocol?
    private var lastLayout = ""
    private(set) var peekWork: DispatchWorkItem?
    private(set) var dragHideWork: DispatchWorkItem?
    private(set) var openedForDrag = false
    private var iconDragHover = false
    private var panelDragHover = false

    private(set) var isVisible = false
    var isPinned: Bool { state.panelPinned }
    /// Lets the status item show its pressed state while the panel is up.
    var onVisibilityChange: ((Bool) -> Void)?
    /// Injectable check for tests simulating Space switches.
    var isOnActiveSpaceProvider: (NSWindow) -> Bool = { $0.isOnActiveSpace }

    init(state: AppState, anchor: @escaping () -> Anchor?) {
        self.state = state
        self.anchorProvider = anchor
    }

    var window: NSWindow? { panel }

    // MARK: Show / hide

    func toggle() {
        if isVisible {
            if let p = panel, isStrandedOffCurrentContext(p) {
                reanchorOnActiveSpace(activate: true)
            } else {
                hide(.iconToggle)
            }
        } else {
            show(activate: true)
        }
    }

    /// `activate` = opened on purpose (icon click): the panel becomes key so keys work. Otherwise (peek, launch while
    /// pinned) it appears without taking focus from whatever you're doing.
    func show(activate: Bool) {
        if activate {
            openedForDrag = false
            cancelDragHide()
        }
        if isVisible {
            if let p = panel, isStrandedOffCurrentContext(p) {
                reanchorOnActiveSpace(activate: activate)
            } else if activate {
                panel?.makeKey()
            }
            return
        }
        state.shelf.pruneShelf()
        if panel == nil { build() }
        guard let p = panel else { return }
        reposition()
        if activate { p.makeKeyAndOrderFront(nil) } else { p.orderFrontRegardless() }
        p.invalidateShadow()
        isVisible = true
        state.popoverOpen = true
        installObservers()
        onVisibilityChange?(true)
        Diag.log("panel: shown (pinned=\(isPinned))")
    }

    func hide(_ reason: PanelCloseReason) {
        guard isVisible, PanelPolicy.closes(pinned: isPinned, reason: reason) else { return }
        cancelPeek(nil)
        cancelDragHide()
        openedForDrag = false
        iconDragHover = false
        panelDragHover = false
        QuickLookController.shared.close()
        panel?.orderOut(nil)
        isVisible = false
        state.popoverOpen = false
        state.panelDrag = nil
        state.shelf.dragActive = false
        state.pdf.dragActive = false
        state.shelf.draggingShelfIDs = []
        state.shelf.trashHover = false
        removeObservers()
        onVisibilityChange?(false)
        Diag.log("panel: hidden (\(reason))")
    }

    // MARK: Peek & Drag-open (mmeg-style)

    /// Show the Shelf for a few seconds without stealing focus, then tuck it away unless you engage with it.
    func peek(seconds: Double = MenuBarPanelController.peekSeconds) {
        guard state.peekShots else { return }
        if isVisible && peekWork == nil { return }               // already open on purpose (or pinned): leave it alone
        state.selectedTab = .shelf
        show(activate: false)
        startPeekTimer(seconds: seconds)
    }

    /// Dragging files over the menu bar icon expands the Shelf immediately (no focus steal) so the user can see
    /// where they are dropping — or slide down to PDF Tools.
    func openForDrag() {
        cancelDragHide()
        iconDragHover = true
        if !isVisible {
            openedForDrag = true
            state.selectedTab = .shelf
            show(activate: false)
        } else {
            engage()
        }
    }

    func setIconDragHover(_ on: Bool) {
        iconDragHover = on
        if on { cancelDragHide() } else { scheduleDragHideIfNeeded() }
    }

    func setPanelDragHover(_ on: Bool) {
        panelDragHover = on
        if on { cancelDragHide() } else { scheduleDragHideIfNeeded() }
    }

    /// Dropping directly onto the menu bar icon shows the Shelf briefly so the user sees the new file land.
    func peekAfterIconDrop(seconds: Double = MenuBarPanelController.iconDropPeekSeconds) {
        cancelDragHide()
        iconDragHover = false
        state.selectedTab = .shelf
        if openedForDrag {
            openedForDrag = false
            startPeekTimer(seconds: seconds)
        } else if !isVisible {
            show(activate: false)
            startPeekTimer(seconds: seconds)
        }
    }

    private func startPeekTimer(seconds: Double) {
        peekWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.peekWork != nil else { return }
            self.peekWork = nil
            self.hide(.peekTimer)
        }
        peekWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func cancelDragHide() {
        dragHideWork?.cancel()
        dragHideWork = nil
    }

    private func scheduleDragHideIfNeeded() {
        guard openedForDrag, !iconDragHover, !panelDragHover else { return }
        cancelDragHide()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.openedForDrag, !self.iconDragHover, !self.panelDragHover else { return }
            self.dragHideWork = nil
            self.hide(.dragExit)
        }
        dragHideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dragHideSeconds, execute: w)
    }

    /// Hover / click / drag: a peek becomes a normal panel that stays until you close it.
    func engage() {
        cancelPeek("engaged")
        cancelDragHide()
        openedForDrag = false
    }

    func cancelPeek(_ reason: String?) {
        guard let w = peekWork else { return }
        w.cancel(); peekWork = nil
        if let reason { Diag.log("panel: peek cancelled (\(reason))") }
    }

    // MARK: Build

    private func build() {
        let size = CGSize(width: Metrics.popoverW, height: Metrics.popoverH)
        let p = MenuPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.collectionBehavior = Self.behavior
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = false

        let c = PopoverContainerView(frame: NSRect(origin: .zero, size: size))
        let h = NSHostingView(rootView: RootView(state: state))
        h.sizingOptions = []
        h.frame = c.bounds
        h.autoresizingMask = [.width, .height]
        c.addSubview(h)
        p.contentView = PanelBackgroundView(frame: NSRect(origin: .zero, size: size), content: c)

        c.wireShelfDrops(state.shelf, trashZone: { [weak self, weak c] pt in
            guard let self, let c, self.state.selectedTab == .shelf else { return false }
            return pt.y >= c.bounds.height - (Metrics.tabBarH + 1 + Metrics.pad + Metrics.headerH)
        }, onAdd: { [weak self] in self?.state.selectedTab = .shelf; self?.engage() })
        c.onMouseEnter = { [weak self] in self?.engage() }
        let enter = c.onDragEnter, exit = c.onDragExit, drop = c.onDrop
        // Simple location-less hooks (used directly by unit tests): route to PDF when on PDF, Shelf otherwise.
        c.onDragEnter = { [weak self] in
            guard let self else { return }
            self.setPanelDragHover(true)
            self.engage()
            if self.state.selectedTab == .pdf {
                self.state.pdf.dragActive = true
                self.state.panelDrag = PanelDragState(target: .pdf)
            } else {
                self.state.selectedTab = .shelf
                enter?()
                self.state.panelDrag = PanelDragState(target: .shelf)
            }
        }
        c.onDragExit = { [weak self] in
            guard let self else { return }
            self.state.panelDrag = nil
            self.state.pdf.dragActive = false
            exit?()
            self.setPanelDragHover(false)
        }
        c.onDrop = { [weak self] urls in
            guard let self else { return false }
            self.state.panelDrag = nil
            self.setPanelDragHover(false)
            self.engage()
            if self.state.selectedTab == .pdf {
                self.state.pdf.dragActive = false
                return self.state.pdf.addFiles(urls)
            }
            return drop?(urls) ?? false
        }
        // Location-aware drag routing: top tabs & bottom dual dock let the user pick Shelf vs PDF mid-drag.
        c.onExternalDragMove = { [weak self, weak c] pt, urls in
            guard let self, let c else { return }
            self.setPanelDragHover(true)
            self.engage()
            let dest = PanelDropLayout.destination(at: pt, in: c.bounds, selectedTab: self.state.selectedTab)
            if let sw = dest.switchTab, self.state.selectedTab != sw { self.state.selectedTab = sw }
            let pdfOK = urls.contains { PDFFileKind.of($0) != nil }
            let next = PanelDragState(target: dest.target, inDock: dest.inDock, pdfCompatible: pdfOK, fileCount: urls.count)
            if self.state.panelDrag != next { self.state.panelDrag = next }
            self.state.pdf.dragActive = (dest.target == .pdf)
            self.state.shelf.dragActive = (dest.target == .shelf)
        }
        c.onExternalDropAt = { [weak self, weak c] pt, urls in
            guard let self, let c else { return false }
            let dest = PanelDropLayout.destination(at: pt, in: c.bounds, selectedTab: self.state.selectedTab)
            self.state.panelDrag = nil
            self.state.pdf.dragActive = false
            self.state.shelf.dragActive = false
            self.setPanelDragHover(false)
            self.engage()
            if dest.target == .pdf {
                self.state.selectedTab = .pdf
                return self.state.pdf.addFiles(urls)
            }
            self.state.selectedTab = .shelf
            return drop?(urls) ?? false
        }

        panel = p; container = c; hosting = h
    }

    // MARK: Placement

    func reposition() {
        guard let p = panel else { return }
        let size = CGSize(width: Metrics.popoverW, height: Metrics.popoverH)
        let a = anchorProvider()
        let visible = a?.visible ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        p.setFrame(PanelPlacement.frame(size: size, anchor: a?.frame, visible: visible), display: true)
    }

    // MARK: Events (installed only while visible: nothing runs while hidden)

    private func installObservers() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let p = self.panel, e.window === p else { return e }
            return self.handleKey(e) ? nil : e
        }
        // A click inside adopts a peek (stops the auto-hide). Clicks in our own panel never reach a global monitor.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            if let self, let p = self.panel, e.window === p { self.engage() }
            return e
        }
        // Clicks in other apps / the desktop: dismiss, unless pinned or Quick Look is up.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.handleOutsideClick()
        }
        if let w = anchorProvider()?.window {
            moveObs = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { [weak self] _ in
                self?.reposition()                           // menu bar icons were rearranged
            }
        }
        lastLayout = DisplayLayout.fingerprint()
        screenObs = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let now = DisplayLayout.fingerprint()
            guard now != self.lastLayout else { return }
            self.lastLayout = now
            self.reposition()
        }
        spaceObs = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleSpaceChange()
        }
    }

    private func removeObservers() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        if let o = moveObs { NotificationCenter.default.removeObserver(o); moveObs = nil }
        if let o = screenObs { NotificationCenter.default.removeObserver(o); screenObs = nil }
        if let o = spaceObs { NSWorkspace.shared.notificationCenter.removeObserver(o); spaceObs = nil }
    }

    func handleSpaceChange() {
        guard isVisible else { return }
        if isPinned {
            reanchorOnActiveSpace(activate: false)
        } else {
            hide(.spaceChange)
        }
    }

    private func isStrandedOffCurrentContext(_ p: NSPanel) -> Bool {
        if !p.isVisible || !isOnActiveSpaceProvider(p) { return true }
        if let anchorScreen = anchorProvider()?.window?.screen, let panelScreen = p.screen, anchorScreen !== panelScreen {
            return true
        }
        return false
    }

    private func reanchorOnActiveSpace(activate: Bool) {
        guard let p = panel else { return }
        p.orderOut(nil)
        reposition()
        if activate { p.makeKeyAndOrderFront(nil) } else { p.orderFrontRegardless() }
        p.invalidateShadow()
    }

    func handleOutsideClick(at point: NSPoint = NSEvent.mouseLocation) {
        guard !QuickLookController.shared.isVisible,
              !PanelPolicy.isOnAnchor(point, anchor: anchorProvider()?.frame) else { return }
        hide(.outsideClick)
    }

    /// Esc: Quick Look first, then a selection, then (unpinned only) the panel itself. Returns true if it did anything.
    @discardableResult
    func handleEscape() -> Bool {
        if QuickLookController.shared.isVisible { QuickLookController.shared.close(); return true }
        if state.selectedTab == .shelf && !state.shelf.selected.isEmpty { state.shelf.clearSelection(); return true }
        if PanelPolicy.closes(pinned: isPinned, reason: .escape) { hide(.escape); return true }
        return false
    }

    /// Keyboard for the Shelf (Space, ⌘C, ⌘A, ⌘Z, arrows, Delete) and Esc. Returns true when the key was consumed.
    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 && mods.isEmpty && !state.editing { return handleEscape() }
        guard state.selectedTab == .shelf, !state.editing else { return false }
        return state.shelf.handleKey(keyCode: Int(event.keyCode), mods: mods,
                                     key: event.charactersIgnoringModifiers?.lowercased(),
                                     quickLookVisible: QuickLookController.shared.isVisible)
    }
}
