import AppKit
import Foundation

/// Deterministic internal tests (`--selftest`): no Xcode/XCTest needed, runs with the Command Line Tools alone.
/// Phase 1 covers the app shell model, Shelf logic, LRU thumbnails, both watchers and screenshot display badges.
enum SelfTest {
    static var failures: [String] = []

    static func check(_ cond: Bool, _ msg: String, line: Int = #line) {
        if !cond { failures.append("line \(line): \(msg)") }
    }

    static func waitUntil(timeout: TimeInterval = 5.0, _ pred: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if pred() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return pred()
    }

    static func run() -> Int32 {
        let tests: [(String, () -> Void)] = [
            ("testTabModel", testTabModel),
            ("testTabVisibilityGating", testTabVisibilityGating),
            ("testShelfSelectionMoveAndUndo", testShelfSelectionMoveAndUndo),
            ("testShelfDragItemsAndRemoveByID", testShelfDragItemsAndRemoveByID),
            ("testShelfPersistenceRoundTrip", testShelfPersistenceRoundTrip),
            ("testThumbCacheLRUEviction", testThumbCacheLRUEviction),
            ("testDownloadsWatcherChromeCrdownloadFlow", testDownloadsWatcherChromeCrdownloadFlow),
            ("testDownloadsWatcherFirefoxPartSiblingFlow", testDownloadsWatcherFirefoxPartSiblingFlow),
            ("testScreenshotWatcherDeliversTaggedFileOnce", testScreenshotWatcherDeliversTaggedFileOnce),
            ("testScreenshotDisplayClassificationAndBadges", testScreenshotDisplayClassificationAndBadges),
            ("testPopOutWindowsOpenCleanly", testPopOutWindowsOpenCleanly),
        ] + gradesTests + gradesLocalTests + phase3Tests + phase4Tests + phase5Tests + panelTests + iconTests + pdfTests + mathTests

        for (name, fn) in tests {
            let before = failures.count
            fn()
            print(failures.count == before ? "PASS: \(name)" : "FAIL: \(name)")
        }

        if failures.isEmpty {
            print("ALL \(tests.count) TESTS PASSED")
            return 0
        }
        for f in failures { print("  -> \(f)") }
        return 1
    }

    private static func makeTempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("versace-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static func makeFiles(_ names: [String], in dir: URL) -> [URL] {
        names.map { n in
            let u = dir.appendingPathComponent(n)
            FileManager.default.createFile(atPath: u.path, contents: Data(n.utf8))
            return u
        }
    }

    // MARK: Shell

    private static func testTabModel() {
        check(AppTab.allCases.count == 8, "expected 8 tabs, got \(AppTab.allCases.count)")
        check(AppTab.primary.map(\.title) == ["Shelf", "Grades", "Monitor"],
              "primary tab bar order/titles do not match")
        check(AppTab.overflow.map(\.title) == ["Math", "Sound", "Ports", "Display", "PDF"],
              "overflow More menu tabs do not match")
        check(Set(AppTab.allCases.map(\.symbol)).count == 8, "tab symbols must be unique")
        check(AppTab.shelf.phase == 1 && AppTab.grades.phase == 2 && AppTab.display.phase == 5 && AppTab.pdf.phase == 6 && AppTab.math.phase == 7, "unexpected phase mapping")
        for t in AppTab.allCases {
            check(NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil) != nil, "missing SF Symbol \(t.symbol)")
        }
    }

    private static func testTabVisibilityGating() {
        let s = AppState(grades: .makeEphemeral())
        check(!s.isVisible(.monitor), "nothing is visible while the popover is closed")
        s.selectedTab = .monitor
        check(!s.isVisible(.monitor), "selected tab must not count as visible while popover is closed")
        s.popoverOpen = true
        check(s.isVisible(.monitor), "selected tab is visible while popover is open")
        check(!s.isVisible(.shelf), "unselected tab is not visible")
        s.popoverOpen = false
        check(!s.isVisible(.monitor), "closing the popover hides every tab")
    }

    // MARK: Shelf

    private static func testShelfSelectionMoveAndUndo() {
        let tmp = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let s = ShelfModel()
        let f = makeFiles(["a.txt", "b.txt", "c.txt"], in: tmp)
        var addedCallbacks = 0
        s.onItemsAdded = { addedCallbacks += $0.count }

        check(s.addToShelf(f), "addToShelf should return true")
        check(!s.addToShelf([f[0]]), "duplicate addToShelf should return false")
        check(addedCallbacks == 3, "onItemsAdded should report exactly the 3 new items, got \(addedCallbacks)")
        check(s.shelf.map(\.name) == ["c.txt", "b.txt", "a.txt"], "newest item first")

        s.moveSelection(by: 1)
        check(s.selected == [s.shelf[0].id], "moveSelection(1) from empty selects index 0")
        s.moveSelection(by: 1)
        check(s.selected == [s.shelf[1].id], "moveSelection(1) moves to index 1")
        s.moveSelection(by: -1)
        check(s.selected == [s.shelf[0].id], "moveSelection(-1) moves back to index 0")
        s.moveSelection(by: -5)
        check(s.selected == [s.shelf[0].id], "moveSelection clamps at the start")

        s.click(s.shelf[2], mods: .shift)
        check(s.selected.count == 3, "shift-click selects the range")
        s.click(s.shelf[1], mods: .command)
        check(s.selected.count == 2 && !s.selected.contains(s.shelf[1].id), "command-click toggles one item")
        s.selectAll()
        check(s.selected.count == 3, "selectAll")
        s.clearSelection()
        check(s.selected.isEmpty, "clearSelection")

        s.selectAll()
        s.removeSelected()
        check(s.shelf.isEmpty, "removeSelected empties the shelf")
        check(s.canUndoShelf, "canUndoShelf after removal")
        s.undoShelfRemove()
        check(s.shelf.count == 3, "undo restores 3 items")
        check(!s.canUndoShelf, "canUndoShelf resets after undo")

        s.clearShelf()
        check(s.shelf.isEmpty && s.canUndoShelf, "clearShelf is undoable")
        s.undoShelfRemove()
        check(s.shelf.count == 3, "undo after clearShelf")
    }

    private static func testShelfDragItemsAndRemoveByID() {
        let tmp = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let s = ShelfModel()
        s.addToShelf(makeFiles(["1.txt", "2.txt", "3.txt"], in: tmp))

        // Dragging an unselected card drags only that card and selects it.
        let first = s.shelf[0]
        check(s.dragItems(for: first).map(\.id) == [first.id], "unselected drag carries just that card")
        check(s.selected == [first.id], "dragging selects the card")

        // Dragging a selected card carries the whole selection.
        s.selectAll()
        check(s.dragItems(for: s.shelf[1]).count == 3, "selected drag carries the full selection")

        // Internal-drag state (drives the trash zone) and removal by ID.
        s.draggingShelfIDs = [s.shelf[0].id]
        check(s.isInternalDrag, "isInternalDrag while IDs are set")
        s.removeIDs(s.draggingShelfIDs)
        check(s.shelf.count == 2, "removeIDs drops only the dragged card")
        s.draggingShelfIDs = []
        check(!s.isInternalDrag, "isInternalDrag clears")

        // Missing files are pruned from the shelf.
        let gone = s.shelf[0]
        try? FileManager.default.removeItem(atPath: gone.path)
        s.pruneShelf()
        _ = waitUntil(timeout: 3) { s.shelf.count == 1 }
        check(s.shelf.count == 1 && !s.shelf.contains(gone), "pruneShelf removes items whose file is gone")
    }

    private static func testShelfPersistenceRoundTrip() {
        let items = [
            ShelfItem(path: "/tmp/one.png", display: .macbook),
            ShelfItem(path: "/tmp/two.pdf", display: nil),
            ShelfItem(path: "/tmp/three.png", display: .external),
        ]
        guard let data = try? JSONEncoder().encode(items),
              let back = try? JSONDecoder().decode([ShelfItem].self, from: data) else {
            check(false, "ShelfItem should encode/decode")
            return
        }
        check(back == items, "round trip must preserve id, path, date and display")
        check(back[0].name == "one.png" && back[2].display == .external, "derived name / display preserved")
        check(!ShelfModel.persistEnabled, "selftest must run with persistence disabled")
    }

    private static func testThumbCacheLRUEviction() {
        let cache = ThumbCache(maxEntries: 2)
        let img = NSImage(size: NSSize(width: 10, height: 10))
        cache.insert(.init(image: img, isPreview: true), for: "/tmp/one")
        cache.insert(.init(image: img, isPreview: true), for: "/tmp/two")
        check(cache.thumb(for: "/tmp/one") != nil, "expected /tmp/one present")
        cache.insert(.init(image: img, isPreview: true), for: "/tmp/three")

        check(cache.thumb(for: "/tmp/one") != nil, "expected /tmp/one kept after touch")
        check(cache.thumb(for: "/tmp/two") == nil, "expected /tmp/two evicted")
        check(cache.thumb(for: "/tmp/three") != nil, "expected /tmp/three present")
        check(cache.count == 2, "cache must stay bounded at maxEntries")

        cache.trim(keeping: ["/tmp/three"])
        check(cache.thumb(for: "/tmp/one") == nil, "trim should evict unkept thumbnail")
        check(cache.thumb(for: "/tmp/three") != nil, "trim should keep listed thumbnail")
        check(cache.count == 1, "cache count should reflect trimmed entries")
    }

    // MARK: Watchers

    private static func testDownloadsWatcherChromeCrdownloadFlow() {
        let tmp = makeTempDir()
        defer {
            unsetenv("VERSACE_DOWNLOADS_DIR")
            try? FileManager.default.removeItem(at: tmp)
        }
        setenv("VERSACE_DOWNLOADS_DIR", tmp.path, 1)

        let w = DownloadsWatcher()
        var sawActive = false
        var delivered: [URL] = []
        w.onActiveDownloadsChange = { names in if names == ["report.pdf"] { sawActive = true } }
        w.onNew = { urls in delivered.append(contentsOf: urls) }
        w.start()

        let cr = tmp.appendingPathComponent("report.pdf.crdownload")
        let final = tmp.appendingPathComponent("report.pdf")

        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            FileManager.default.createFile(atPath: cr.path, contents: Data("partial".utf8))
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) {
                try? Data("finished-pdf-bytes".utf8).write(to: final)
                try? FileManager.default.removeItem(at: cr)
            }
        }

        let ok = waitUntil(timeout: 5.0) { sawActive && delivered.map(\.lastPathComponent) == ["report.pdf"] }
        w.stop()
        check(sawActive, "expected active download report.pdf")
        check(ok, "expected report.pdf delivered, got \(delivered.map(\.lastPathComponent))")
    }

    private static func testDownloadsWatcherFirefoxPartSiblingFlow() {
        let tmp = makeTempDir()
        defer {
            unsetenv("VERSACE_DOWNLOADS_DIR")
            try? FileManager.default.removeItem(at: tmp)
        }
        setenv("VERSACE_DOWNLOADS_DIR", tmp.path, 1)

        let w = DownloadsWatcher()
        var sawActive = false
        var deliveredEarly = false
        var delivered: [URL] = []
        w.onActiveDownloadsChange = { names in if names == ["bundle.zip"] { sawActive = true } }
        w.onNew = { urls in delivered.append(contentsOf: urls) }
        w.start()

        let final = tmp.appendingPathComponent("bundle.zip")
        let part = tmp.appendingPathComponent("bundle.zip.part")

        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            FileManager.default.createFile(atPath: final.path, contents: Data())
            FileManager.default.createFile(atPath: part.path, contents: Data("chunk".utf8))
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) {
                if !delivered.isEmpty { deliveredEarly = true }
                try? Data("complete-zip".utf8).write(to: final)
                try? FileManager.default.removeItem(at: part)
            }
        }

        let ok = waitUntil(timeout: 5.0) { sawActive && delivered.map(\.lastPathComponent) == ["bundle.zip"] }
        w.stop()
        check(sawActive, "expected active download bundle.zip")
        check(!deliveredEarly, "must not deliver while .part sibling exists")
        check(ok, "expected bundle.zip delivered after .part removed")
    }

    private static func testScreenshotWatcherDeliversTaggedFileOnce() {
        let tmp = makeTempDir()
        defer {
            unsetenv("VERSACE_SHOTS_DIR")
            try? FileManager.default.removeItem(at: tmp)
        }
        setenv("VERSACE_SHOTS_DIR", tmp.path, 1)

        let w = ScreenshotWatcher()
        var delivered: [URL] = []
        w.onNew = { urls in delivered.append(contentsOf: urls) }
        w.start()

        let shot = tmp.appendingPathComponent("Screenshot test.png")
        let plain = tmp.appendingPathComponent("not-a-screenshot.png")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            FileManager.default.createFile(atPath: plain.path, contents: Data("plain".utf8))
            FileManager.default.createFile(atPath: shot.path, contents: Data("png-bytes".utf8))
            // macOS tags real screenshots with this attribute (the watcher keys on it).
            let flag = (try? PropertyListSerialization.data(fromPropertyList: 1, format: .binary, options: 0)) ?? Data()
            _ = flag.withUnsafeBytes { setxattr(shot.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, flag.count, 0, 0) }
        }

        let ok = waitUntil(timeout: 5.0) { !delivered.isEmpty }
        // Linger so a duplicate (folder watch + Spotlight) would show up.
        _ = waitUntil(timeout: 0.8) { false }
        let spotlightStayOff = !w.isSpotlightActive
        w.stop()
        check(spotlightStayOff, "Spotlight query must stay inactive when direct folder watch succeeds")
        check(ok, "expected the tagged screenshot to be delivered")
        check(delivered.map(\.lastPathComponent) == ["Screenshot test.png"],
              "only the tagged file, exactly once; got \(delivered.map(\.lastPathComponent))")
    }

    private static func testScreenshotDisplayClassificationAndBadges() {
        let displays = [
            FS.DisplayInfo(bounds: CGRect(x: 0, y: 0, width: 1352, height: 878), isBuiltin: true),
            FS.DisplayInfo(bounds: CGRect(x: -289, y: -1080, width: 1920, height: 1080), isBuiltin: false),
        ]
        if let macData = try? PropertyListSerialization.data(fromPropertyList: [0, 0, 1352, 878], format: .binary, options: 0),
           let macRect = FS.parseScreenCaptureRect(macData) {
            check(FS.classifyDisplay(rect: macRect, displays: displays) == .macbook, "expected .macbook for builtin rect")
        } else {
            check(false, "failed to encode builtin rect plist")
        }

        if let extData = try? PropertyListSerialization.data(fromPropertyList: [-289, -1080, 1920, 1080], format: .binary, options: 0),
           let extRect = FS.parseScreenCaptureRect(extData) {
            check(FS.classifyDisplay(rect: extRect, displays: displays) == .external, "expected .external for monitor rect")
        } else {
            check(false, "failed to encode monitor rect plist")
        }
        check(FS.classifyDisplay(rect: CGRect(x: 0, y: 0, width: 10, height: 10), displays: []) == nil, "no displays → nil")

        let s = ShelfModel()
        s.hasMultipleDisplays = false
        s.shelf = [ShelfItem(path: "/tmp/m.png", display: .macbook), ShelfItem(path: "/tmp/doc.pdf", display: nil)]
        check(!s.showDisplayBadges, "single monitor with only macbook/normal items hides badges")

        s.hasMultipleDisplays = true
        check(s.showDisplayBadges, "multiple displays show badges")

        s.hasMultipleDisplays = false
        s.shelf.append(ShelfItem(path: "/tmp/e.png", display: .external))
        check(s.showDisplayBadges, "an existing external screenshot still shows badges")
    }

    private static func testPopOutWindowsOpenCleanly() {
        let gradesKey = "NSWindow Frame VersaceGradesWindow"
        let mathKey = "NSWindow Frame VersaceMathWindow"
        let oldGrades = UserDefaults.standard.object(forKey: gradesKey)
        let oldMath = UserDefaults.standard.object(forKey: mathKey)
        let prevPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer {
            NSApp.setActivationPolicy(prevPolicy)
            if let oldGrades { UserDefaults.standard.set(oldGrades, forKey: gradesKey) }
            else { UserDefaults.standard.removeObject(forKey: gradesKey) }
            if let oldMath { UserDefaults.standard.set(oldMath, forKey: mathKey) }
            else { UserDefaults.standard.removeObject(forKey: mathKey) }
        }

        let gradesController = GradesWindowController(store: .makeEphemeral())
        gradesController.show()
        check(gradesController.window != nil && gradesController.isOpen && gradesController.window?.contentView != nil,
              "Grades pop-out window must install content cleanly and open visibly")
        gradesController.close()

        let mathController = MathWindowController(state: AppState(grades: .makeEphemeral()))
        mathController.show()
        check(mathController.window != nil && mathController.isOpen && mathController.window?.contentView != nil,
              "Math pop-out window must install content cleanly and open visibly")
        mathController.close()
    }
}
