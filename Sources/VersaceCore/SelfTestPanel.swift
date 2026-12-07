import AppKit
import Foundation

extension SelfTest {
    static let panelTests: [(String, () -> Void)] = [
        ("testShelfKeyboardHandling", testShelfKeyboard),
        ("testPanelPlacementMathAndClosePolicy", testPanelPlacementAndPolicy),
        ("testMenuBarPanelMatchesSpec", testPanelSpec),
        ("testAnchorClickIsLeftToTheStatusItem", testPanelAnchorClick),
        ("testPanelBackdropGlassAndFallback", testPanelBackdrop),
        ("testPanelPinUnpinBehavior", testPanelPinBehavior),
        ("testPanelPeekAndDrops", testPanelPeekAndDrops),
        ("testPanelSpaceChangeAndRecovery", testPanelSpaceChangeAndRecovery),
    ]

    private static func testShelfKeyboard() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("versace-keys-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let urls = ["a", "b", "c", "d", "e"].map { n -> URL in
            let u = tmp.appendingPathComponent(n); FileManager.default.createFile(atPath: u.path, contents: Data(n.utf8)); return u
        }
        let s = ShelfModel(); s.addToShelf(urls)
        var qlCalls = 0
        s.onQuickLook = { _, _ in qlCalls += 1 }
        func key(_ code: Int, _ mods: NSEvent.ModifierFlags = [], _ ch: String? = nil, ql: Bool = false) -> Bool {
            s.handleKey(keyCode: code, mods: mods, key: ch, quickLookVisible: ql)
        }
        check(key(49) && qlCalls == 1, "Space opens Quick Look")
        check(key(0, .command, "a") && s.selected.count == 5, "⌘A selects all")
        s.clearSelection()
        check(key(124) && s.selected == [s.shelf[0].id], "→ selects the first card")
        check(key(124) && s.selected == [s.shelf[1].id], "→ moves on")
        check(key(125) && s.selected == [s.shelf[4].id], "↓ moves a row (3)")
        check(key(126) && s.selected == [s.shelf[1].id], "↑ moves back a row")
        check(key(123) && s.selected == [s.shelf[0].id], "← moves back")
        check(!key(124, ql: true), "arrows belong to Quick Look while it is open")
        check(!key(0, [], "q") && !key(36), "unrelated keys are not handled (they pass through)")
        check(!key(0, .option, "a") && !key(124, .shift), "modifier combos that aren't shortcuts pass through")
        check(key(51) && s.shelf.count == 4 && s.canUndoShelf, "Delete removes the selected card")
        check(key(6, .command, "z") && s.shelf.count == 5, "⌘Z undoes it")
        s.clearSelection()
        check(!key(51), "Delete with nothing selected does nothing")
        check(key(51, .command) && s.shelf.isEmpty, "⌘⌫ with no selection clears the Shelf")
        check(key(6, .command, "z") && s.shelf.count == 5, "…and that is undoable too")
    }


    // MARK: Placement & policy (pure)

    private static func testPanelPlacementAndPolicy() {
        let v = CGRect(x: 0, y: 70, width: 1352, height: 783)                     // visible area (Dock at the bottom, menu bar above)
        let size = CGSize(width: 540, height: 430)
        func f(_ anchor: CGRect?, _ vis: CGRect = v) -> CGRect { PanelPlacement.frame(size: size, anchor: anchor, visible: vis) }

        let mid = f(CGRect(x: 676 - 15, y: 854, width: 30, height: 24))
        check(mid == CGRect(x: 406, y: 420, width: 540, height: 430), "centred under the icon, 4pt below it: \(mid)")
        check(f(CGRect(x: 1100, y: 854, width: 30, height: 24)) == CGRect(x: 804, y: 420, width: 540, height: 430), "icon near the right edge → panel clamps inside the screen")
        check(f(CGRect(x: 5, y: 854, width: 30, height: 24)).minX == PanelPlacement.margin, "icon near the left edge → clamps with a margin")
        let hidden = f(CGRect(x: 1100, y: 900, width: 30, height: 24), CGRect(x: 0, y: 0, width: 1352, height: 878))
        check(hidden.maxY == 878, "menu bar hidden (full-screen app): hangs from the top edge, not off-screen: \(hidden)")
        let none = f(nil)
        check(none.maxX == v.maxX - PanelPlacement.margin && none.maxY == v.maxY - PanelPlacement.gap, "no anchor → top-right corner: \(none)")
        for a in [CGRect(x: 0, y: 854, width: 30, height: 24), CGRect(x: 1322, y: 854, width: 30, height: 24), CGRect(x: 600, y: 854, width: 30, height: 24)] {
            check(v.contains(f(a)), "always fully inside the visible area for an icon at x=\(a.minX)")
        }
        let ext = CGRect(x: 1352, y: 0, width: 1920, height: 1055)                  // an external display to the right
        check(ext.contains(f(CGRect(x: 2000, y: 1056, width: 30, height: 24), ext)), "works on a second display")

        typealias R = PanelCloseReason
        for r in [R.iconToggle, .popOut, .programmatic] { check(PanelPolicy.closes(pinned: true, reason: r) && PanelPolicy.closes(pinned: false, reason: r), "\(r) always closes") }
        for r in [R.outsideClick, .escape, .peekTimer, .dragExit, .spaceChange] {
            check(PanelPolicy.closes(pinned: false, reason: r), "unpinned: \(r) closes")
            check(!PanelPolicy.closes(pinned: true, reason: r), "pinned: \(r) does NOT close")
        }
    }

    // MARK: Real panel

    private static func withPinRestored(_ body: () -> Void) {
        let saved = UserDefaults.standard.object(forKey: "panelPinned"), peek = UserDefaults.standard.object(forKey: "peekShots")
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: "panelPinned") } else { UserDefaults.standard.removeObject(forKey: "panelPinned") }
            if let peek { UserDefaults.standard.set(peek, forKey: "peekShots") } else { UserDefaults.standard.removeObject(forKey: "peekShots") }
        }
        body()
    }

    private static func makePanel(_ state: AppState) -> (MenuBarPanelController, MenuBarPanelController.Anchor) {
        let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let anchor = MenuBarPanelController.Anchor(frame: CGRect(x: v.midX - 15, y: v.maxY + 1, width: 30, height: 24), visible: v)
        return (MenuBarPanelController(state: state, anchor: { anchor }), anchor)
    }

    private static func testPanelSpec() {
        withPinRestored {
            let state = AppState(grades: .makeEphemeral())
            state.panelPinned = false
            let (c, anchor) = makePanel(state)
            var changes: [Bool] = []
            c.onVisibilityChange = { changes.append($0) }
            check(c.panel == nil && !c.isVisible && !state.popoverOpen, "nothing exists until it is shown")
            c.show(activate: false)
            defer { c.hide(.programmatic) }
            guard let p = c.panel else { check(false, "panel created"); return }
            check(p.isVisible && c.isVisible && state.popoverOpen && changes == [true], "shown, state updated, status item told")
            check(p.styleMask.contains(.borderless) && p.styleMask.contains(.nonactivatingPanel), "borderless + non-activating")
            check(p.level == .statusBar, "level = .statusBar")
            check(p.collectionBehavior == [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle],
                  "collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle], got \(p.collectionBehavior)")
            check(!p.hidesOnDeactivate && !p.isReleasedWhenClosed, "hidesOnDeactivate = false, isReleasedWhenClosed = false")
            check(p.canBecomeKey && !p.canBecomeMain && p.hasShadow && !p.isOpaque, "can take keys, has a shadow, transparent for the rounded shape")
            check(p.frame.size == CGSize(width: Metrics.popoverW, height: Metrics.popoverH), "fixed popover size")
            check(abs(p.frame.maxY - (anchor.frame.minY - PanelPlacement.gap)) < 1 && abs(p.frame.midX - anchor.frame.midX) < 1,
                  "anchored directly under the icon: panel top \(p.frame.maxY) vs icon bottom \(anchor.frame.minY)")
            check(!NSApp.isActive, "showing it does not activate Versace or steal focus")
            if let bg = p.contentView as? PanelBackgroundView {
                check(bg.usesGlass == (PanelBackgroundView.systemGlassClass != nil), "uses Liquid Glass exactly when the system has it")
                check(bg.content is PopoverContainerView && bg.content.isDescendant(of: bg), "accepts file drops")
                check(bg.content.frame.size == p.frame.size, "content fills the panel: \(bg.content.frame)")
            } else { check(false, "content view is the panel backdrop") }
            c.hide(.iconToggle)
            check(!p.isVisible && !c.isVisible && !state.popoverOpen && changes == [true, false], "hides cleanly")
        }
    }

    /// A screen point that is nowhere near the test anchor.
    private static let farAway = NSPoint(x: -10_000, y: -10_000)

    private static func testPanelAnchorClick() {
        let a = CGRect(x: 600, y: 854, width: 30, height: 24)
        for p in [CGPoint(x: a.midX, y: a.midY), CGPoint(x: a.minX - 1.5, y: a.midY), CGPoint(x: a.midX, y: a.maxY)] {
            check(PanelPolicy.isOnAnchor(p, anchor: a), "\(p) counts as the icon")
        }
        for p in [CGPoint(x: a.minX - 3, y: a.midY), CGPoint(x: a.maxX + 3, y: a.midY), CGPoint(x: a.midX, y: a.minY - 3)] {
            check(!PanelPolicy.isOnAnchor(p, anchor: a), "\(p) is outside the icon")
        }
        check(!PanelPolicy.isOnAnchor(.zero, anchor: nil), "no anchor → every click is outside")

        withPinRestored {
            let state = AppState(grades: .makeEphemeral())
            state.panelPinned = false
            let (c, anchor) = makePanel(state)
            defer { c.hide(.programmatic) }
            let icon = NSPoint(x: anchor.frame.midX, y: anchor.frame.midY)
            var changes: [Bool] = []
            c.onVisibilityChange = { changes.append($0) }
            c.show(activate: false)
            // Same order as a real click: the global monitor first, then the status item's mouseDown.
            c.handleOutsideClick(at: icon)
            check(c.isVisible, "a click on the icon is ignored by the outside-click monitor")
            c.toggle()
            check(!c.isVisible && changes == [true, false], "…so the icon closes the panel once, without reopening it")
            c.show(activate: false)
            c.handleOutsideClick(at: farAway)
            check(!c.isVisible, "a click anywhere else closes it")
        }
    }

    private static func testPanelBackdrop() {
        let size = NSRect(x: 0, y: 0, width: Metrics.popoverW, height: Metrics.popoverH)
        let old = PanelBackgroundView(frame: size, content: NSView(), glassClass: nil)
        if let v = old.effectView as? NSVisualEffectView {
            check(v.material == .hudWindow && v.blendingMode == .behindWindow && v.state == .active, "fallback vibrancy material")
            check(v.layer?.cornerRadius == 20 && v.layer?.cornerCurve == .continuous && v.layer?.masksToBounds == true, "fallback rounded corners")
            check(v.layer?.borderWidth == 0.5 && abs((v.layer?.borderColor?.alpha ?? 0) - 0.18) < 0.001, "fallback light hairline rim")
        } else { check(false, "fallback is a vibrancy view") }
        check(old.content.superview === old.effectView, "fallback hosts the content")

        guard let glass = PanelBackgroundView.systemGlassClass else { return }
        let new = PanelBackgroundView(frame: size, content: NSView())
        check(new.usesGlass && new.effectView.isKind(of: glass), "Liquid Glass view")
        check((new.effectView.value(forKey: "cornerRadius") as? Double) == 22, "glass corner radius 22")
        check((new.effectView.value(forKey: "contentView") as? NSView) === new.content, "glass hosts the content")
        new.layoutSubtreeIfNeeded()
        check(new.content.frame.size == size.size, "glass content fills the panel: \(new.content.frame)")
    }

    private static func testPanelPinBehavior() {
        withPinRestored {
            let state = AppState(grades: .makeEphemeral())
            let (c, _) = makePanel(state)
            defer { c.hide(.programmatic) }

            // Unpinned: a normal popover.
            state.panelPinned = false
            c.show(activate: false)
            c.handleOutsideClick(at: Self.farAway)
            check(!c.isVisible, "unpinned: clicking outside closes it")
            c.show(activate: false)
            check(c.handleEscape() && !c.isVisible, "unpinned: Esc closes it")
            c.show(activate: false)
            c.toggle()
            check(!c.isVisible, "the icon toggles it")
            // Esc peels back selection first.
            state.shelf.addToShelf([URL(fileURLWithPath: "/etc/hosts")]); state.shelf.selectAll()
            c.show(activate: false)
            check(c.handleEscape() && c.isVisible && state.shelf.selected.isEmpty, "Esc clears a selection before closing")
            check(c.handleEscape() && !c.isVisible, "…then closes")
            state.shelf.clearShelf()

            // Pinned: stays on every Desktop until unpinned or the icon is clicked.
            state.panelPinned = true
            check(UserDefaults.standard.bool(forKey: "panelPinned"), "pin is remembered")
            c.show(activate: false)
            c.handleOutsideClick(at: Self.farAway)
            check(c.isVisible, "pinned: clicking outside does NOT close it")
            check(!c.handleEscape() && c.isVisible, "pinned: Esc does not close it")
            c.hide(.peekTimer)
            check(c.isVisible, "pinned: a finished peek does not close it")
            check(c.panel?.collectionBehavior.contains(.canJoinAllSpaces) == true && c.panel?.collectionBehavior.contains(.stationary) == true,
                  "pinned panel follows you across Desktops (canJoinAllSpaces + stationary)")
            c.toggle()
            check(!c.isVisible, "pinned: the icon still hides it")
            c.show(activate: false)
            state.panelPinned = false
            c.handleOutsideClick(at: Self.farAway)
            check(!c.isVisible, "unpinning restores normal dismissal")
        }
    }

    private static func testPanelPeekAndDrops() {
        withPinRestored {
            let state = AppState(grades: .makeEphemeral())
            state.panelPinned = false; state.peekShots = true
            let (c, _) = makePanel(state)
            defer { c.hide(.programmatic) }

            state.selectedTab = .grades
            c.peek(seconds: 0.25)
            check(c.isVisible && c.peekWork != nil && state.selectedTab == .shelf && !NSApp.isActive, "a screenshot peek shows the Shelf without taking focus")
            _ = waitUntil(timeout: 2) { !c.isVisible }
            check(!c.isVisible && c.peekWork == nil, "an unattended peek tucks itself away")

            c.peek(seconds: 0.25); c.engage()
            _ = waitUntil(timeout: 0.6) { false }
            check(c.isVisible && c.peekWork == nil, "hover/click/drag keeps it open")
            c.hide(.iconToggle)

            c.show(activate: true); c.peek(seconds: 0.2)
            _ = waitUntil(timeout: 0.5) { false }
            check(c.isVisible && c.peekWork == nil, "a panel opened on purpose is never auto-closed by a peek")
            c.hide(.iconToggle)

            state.peekShots = false
            c.peek(seconds: 0.2)
            check(!c.isVisible, "peek can be switched off")
            state.peekShots = true

            state.panelPinned = true
            c.peek(seconds: 0.2)
            _ = waitUntil(timeout: 0.6) { false }
            check(c.isVisible, "pinned: it stays up after a peek")
            c.hide(.programmatic)
            state.panelPinned = false

            // Drops land in the shared Shelf and bring the Shelf tab forward.
            c.show(activate: false)
            state.selectedTab = .sound
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("versace-panel-\(UUID().uuidString).txt")
            FileManager.default.createFile(atPath: f.path, contents: Data("x".utf8))
            defer { try? FileManager.default.removeItem(at: f) }
            if let cv = (c.panel?.contentView as? PanelBackgroundView)?.content as? PopoverContainerView {
                check(cv.onDrop?([f]) == true && state.shelf.shelf.map(\.path) == [f.standardizedFileURL.path] && state.selectedTab == .shelf,
                      "a drop on the panel adds to the Shelf and switches to it")
                state.selectedTab = .shelf
                check(cv.isInTrashZone?(NSPoint(x: 100, y: cv.bounds.height - 5)) == true && cv.isInTrashZone?(NSPoint(x: 100, y: 20)) == false, "trash zone is the Shelf header")
                state.shelf.draggingShelfIDs = Set(state.shelf.shelf.map(\.id))
                check(cv.onTrashDrop?() == true && state.shelf.shelf.isEmpty, "dropping cards on the header removes them")
            } else { check(false, "container missing") }
            c.hide(.programmatic)

            // Dragging over the menu bar icon expands the Shelf without stealing focus (mmeg-style).
            state.selectedTab = .grades
            c.openForDrag()
            check(c.isVisible && c.openedForDrag && state.selectedTab == .shelf && !NSApp.isActive,
                  "dragging onto the menu bar icon opens the Shelf visibly without stealing focus")
            // Moving across the 4pt gap from the icon into the panel keeps it open.
            c.setIconDragHover(false)
            check(c.dragHideWork != nil, "leaving the icon schedules a brief hysteresis hide")
            c.setPanelDragHover(true)
            check(c.dragHideWork == nil, "entering the panel cancels the hide")
            _ = waitUntil(timeout: MenuBarPanelController.dragHideSeconds + 0.15) { false }
            check(c.isVisible, "staying inside the panel keeps it open past the hysteresis window")
            c.setPanelDragHover(false)
            check(waitUntil(timeout: 1.5) { !c.isVisible }, "dragging away from both closes the temporary drag panel")

            // Dropping directly on the icon shows a brief peek on the Shelf.
            c.openForDrag()
            c.peekAfterIconDrop(seconds: 0.25)
            check(c.isVisible && !c.openedForDrag && c.peekWork != nil && state.selectedTab == .shelf,
                  "dropping on the icon keeps the Shelf visible briefly to confirm")
            check(waitUntil(timeout: 1.5) { !c.isVisible }, "unattended icon-drop peek tucks away")
        }
    }

    private static func testPanelSpaceChangeAndRecovery() {
        withPinRestored {
            let state = AppState(grades: .makeEphemeral())
            let (c, _) = makePanel(state)
            defer { c.hide(.programmatic) }

            // Unpinned: switching Spaces closes the popover cleanly so it doesn't strand.
            state.panelPinned = false
            c.show(activate: false)
            check(c.isVisible && state.popoverOpen, "panel opens before Space switch")
            c.handleSpaceChange()
            check(!c.isVisible && !state.popoverOpen, "unpinned panel hides when active Space changes")

            // Pinned: stays open across Spaces and re-anchors instead of hiding.
            state.panelPinned = true
            c.show(activate: false)
            c.handleSpaceChange()
            check(c.isVisible, "pinned panel remains open when active Space changes")

            // Stranded off-space recovery: clicking the icon re-anchors to active Space instead of closing.
            c.isOnActiveSpaceProvider = { _ in false }
            c.toggle()
            check(c.isVisible, "clicking icon while stranded off-Space recovers onto active Space instead of hiding")

            c.isOnActiveSpaceProvider = { $0.isOnActiveSpace }
            c.toggle()
            check(!c.isVisible, "clicking icon while already on active Space hides the panel normally")
        }
    }
}
