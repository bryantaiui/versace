import AppKit
import Combine
import SwiftUI

// MARK: - App delegate: status item, popover, watchers

final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    let shots = ScreenshotWatcher()
    let downloads = DownloadsWatcher()

    private var statusItem: NSStatusItem!
    private var dropView: StatusDropView!
    private lazy var panel = MenuBarPanelController(state: state, anchor: { [weak self] in self?.statusAnchor() })
    private lazy var gradesWindow = GradesWindowController(store: state.grades)
    private lazy var pdfWindow = PDFWindowController(store: state.pdf)
    private lazy var mathWindow = MathWindowController(state: state)
    private var bag = Set<AnyCancellable>()

    private var iconRevert: DispatchWorkItem?
    private var shelfEmpty = true
    private var isDownloading = false
    private var isMicMuted = false
    private var isDropHover = false
    private var isFlashing = false

    func applicationDidFinishLaunching(_ n: Notification) {
        buildStatusItem()
        panel.onVisibilityChange = { [weak self] on in self?.statusItem.button?.highlight(on) }
        wireShelf()
        wireGrades()
        wireMath()
        wireSound()
        wireMonitor()
        wirePorts()
        wireDisplay()
        wirePDF()
        wireWatchers()
        state.start()
        state.grades.start()                             // reads grades.json (seeds it from your backup on first launch)
        if ProcessInfo.processInfo.environment["VERSACE_XDR_DEBUG"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { XDRExperiments.run() }
        }
        shelfEmpty = state.shelf.shelf.isEmpty
        refreshIcon()
        if state.panelPinned { panel.show(activate: false) }       // a pinned panel is there from the start, on every Desktop
    }

    func applicationWillTerminate(_ n: Notification) {
        state.monitor.setVisible(false)
        state.sound.stop()
        state.display.stop()
        state.grades.flush()                             // never lose a pending edit on quit
        panel.hide(.programmatic)
    }

    /// If Versace turned lid-closed mode on, don't let it quit leaving the Mac unable to sleep without saying so.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if pdfWindow.hasUnsavedWork && !pdfWindow.confirmDiscard() { return .terminateCancel }
        let awake = state.display.keepAwake
        guard awake.lidOwned, awake.lidModeOn != false else { return .terminateNow }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Lid-closed mode is still on"
        a.informativeText = "Your Mac won't sleep when you close the lid until it's turned off. Turn it off now? macOS will ask for your admin password."
        a.addButton(withTitle: "Turn Off and Quit")
        a.addButton(withTitle: "Quit and Leave On")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            awake.setLidMode(false) { NSApp.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        case .alertSecondButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }

    // MARK: Status item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageOnly
        button.toolTip = "Versace"

        // Transparent layer: accepts file drops on the icon and forwards clicks to the panel toggle.
        dropView = StatusDropView(frame: button.bounds)
        dropView.autoresizingMask = [.width, .height]
        dropView.onClick = { [weak self] in self?.panel.toggle() }
        dropView.onDragEnter = { [weak self] in
            guard let self else { return }
            self.isDropHover = true
            self.refreshIcon()
            self.panel.openForDrag()
        }
        dropView.onDragExit = { [weak self] in
            guard let self else { return }
            self.isDropHover = false
            self.refreshIcon()
            self.panel.setIconDragHover(false)
        }
        dropView.onDrop = { [weak self] urls in
            guard let self else { return false }
            self.isDropHover = false
            let added = self.state.shelf.addToShelf(urls)
            self.panel.peekAfterIconDrop()
            if added { self.flashIcon() } else { self.refreshIcon() }
            return !urls.isEmpty
        }
        button.addSubview(dropView)
    }

    /// Where the panel hangs from: the status item's window (screen coordinates) and its display's visible area.
    private func statusAnchor() -> MenuBarPanelController.Anchor? {
        guard let w = statusItem?.button?.window else { return nil }
        let visible = (w.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return .init(frame: w.frame, visible: visible, window: w)
    }

    /// Brief "it worked" tick (a single one-shot work item, no timers), then back to the resting glyph.
    private func flashIcon(seconds: Double = 1.2) {
        iconRevert?.cancel()
        isFlashing = true
        refreshIcon()
        let w = DispatchWorkItem { [weak self] in self?.isFlashing = false; self?.refreshIcon() }
        iconRevert = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// The icon is a pure function of a few flags (see `MenuBarIcon.state`), so it can never stick on a stale symbol.
    private func refreshIcon() {
        let s = MenuBarIcon.state(dropHover: isDropHover, flash: isFlashing, downloading: isDownloading,
                                  micMuted: isMicMuted, hasItems: !shelfEmpty)
        statusItem.button?.image = MenuBarIcon.image(for: s)
    }

    // MARK: Shelf wiring

    private func wireShelf() {
        let shelf = state.shelf
        shelf.onQuickLook = { [weak self] urls, idx in
            guard let self else { return }
            QuickLookController.shared.toggle(urls: urls, index: idx, hostWindow: self.panel.window)
        }
        shelf.onDragStarted = { [weak self] in self?.panel.cancelPeek("card drag") }
        shelf.onFocusPanel = { [weak self] in self?.panel.window?.makeKey() }
        shelf.onItemsAdded = { [weak self] items in
            guard let self else { return }
            items.forEach { ThumbCache.shared.load($0.path) }
            if !self.panel.isVisible { self.flashIcon() }
        }
        // Resting icon follows "has items" / "downloading" (values come from willSet, so use the emitted ones).
        Publishers.CombineLatest(shelf.$shelf.map(\.isEmpty).removeDuplicates(),
                                 shelf.$activeDownloads.map { !$0.isEmpty }.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] empty, downloading in
                guard let self else { return }
                self.shelfEmpty = empty
                self.isDownloading = downloading
                self.refreshIcon()
            }
            .store(in: &bag)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            let multi = NSScreen.screens.count > 1
            if self?.state.shelf.hasMultipleDisplays != multi { self?.state.shelf.hasMultipleDisplays = multi }
        }
    }

    // MARK: Grades

    private func wireGrades() {
        state.grades.onPopOut = { [weak self] in
            guard let self else { return }
            self.panel.hide(.popOut)
            self.gradesWindow.show()
        }
    }

    // MARK: Math

    private func wireMath() {
        state.math.onPopOut = { [weak self] in
            guard let self else { return }
            self.panel.hide(.popOut)
            self.mathWindow.show()
        }
    }

    // MARK: PDF

    /// Every file the PDF tools save confirms with the icon tick (they are already on the Shelf by then).
    private func wirePDF() {
        state.pdf.onExported = { [weak self] in self?.flashIcon() }
        state.pdf.onOpenStudio = { [weak self] in
            guard let self else { return }
            self.panel.hide(.popOut)
            self.pdfWindow.show()
        }
    }

    // MARK: Sound & Monitor

    private func wireSound() {
        state.sound.start()
        Publishers.CombineLatest(state.$popoverOpen, state.$selectedTab)
            .map { $0 && $1 == .sound }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in self?.state.sound.setVisible(visible) }
            .store(in: &bag)
        state.sound.devices.$micMuted
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] muted in
                guard let self else { return }
                self.isMicMuted = muted
                self.refreshIcon()
            }
            .store(in: &bag)
    }

    /// Ports are scanned on demand: each time the Ports tab becomes visible. Never on a timer.
    private func wirePorts() {
        Publishers.CombineLatest(state.$popoverOpen, state.$selectedTab)
            .map { $0 && $1 == .ports }
            .removeDuplicates().filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.state.ports.refresh() }
            .store(in: &bag)
    }

    private func wireDisplay() {
        state.display.start()
        Publishers.CombineLatest(state.$popoverOpen, state.$selectedTab)
            .map { $0 && $1 == .display }
            .removeDuplicates().filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.state.display.refreshWhenVisible() }
            .store(in: &bag)
    }

    private func wireMonitor() {
        Publishers.CombineLatest(state.$popoverOpen, state.$selectedTab)
            .map { $0 && $1 == .monitor }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in self?.state.monitor.setVisible(visible) }
            .store(in: &bag)
    }

    // MARK: Watchers (event-driven; no polling timers while idle)

    private func wireWatchers() {
        shots.onNew = { [weak self] urls in
            guard let self, self.state.captureShots else { return }
            if self.state.shelf.addToShelf(urls) { self.panel.peek() }
        }
        downloads.onNew = { [weak self] urls in
            guard let self, self.state.captureDownloads else { return }
            self.state.shelf.addToShelf(urls)
        }
        downloads.onActiveDownloadsChange = { [weak self] names in
            if self?.state.shelf.activeDownloads != names { self?.state.shelf.activeDownloads = names }
        }
        downloads.onPostDeliveryCheck = { [weak self] in self?.state.shelf.pruneShelf() }

        state.onShotsToggle = { [weak self] on in
            guard let self else { return }
            if on { self.shots.start(); FS.requestAccess(FS.screenshotFolder) } else { self.shots.stop() }
        }
        state.onDownloadsToggle = { [weak self] on in
            guard let self else { return }
            if on { self.downloads.start(); FS.requestAccess(FS.downloadsFolder) }
            else { self.downloads.stop(); self.state.shelf.activeDownloads = [] }
        }
        if state.captureShots { shots.start(); FS.requestAccess(FS.screenshotFolder) }
        if state.captureDownloads { downloads.start(); FS.requestAccess(FS.downloadsFolder) }
    }
}

// MARK: - Boot

public enum AppMain {
    public static func run() {
        let app = NSApplication.shared

        if CommandLine.arguments.contains("--selftest") {
            ShelfModel.persistEnabled = false
            exit(SelfTest.run())
        }

        // Dev helper used by build.sh: writes AppIcon.iconset PNGs (then `iconutil -c icns`).
        if let i = CommandLine.arguments.firstIndex(of: "--make-icon"), i + 1 < CommandLine.arguments.count {
            _ = app   // AppKit must be initialised before drawing
            exit(AppIconArt.writeIconset(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) ? 0 : 1)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 2 < CommandLine.arguments.count {
            app.setActivationPolicy(.accessory)
            ShelfModel.persistEnabled = false
            let a = CommandLine.arguments
            Snapshot.run(scenario: a[i + 1], path: a[i + 2],
                         width: a.count > i + 3 ? Double(a[i + 3]) : nil, height: a.count > i + 4 ? Double(a[i + 4]) : nil)
            exit(0)
        }

        // Dev helper: only the PDF Studio window, on the given files (a web address only pre-fills the HTML → PDF field).
        // Leaves a running Versace and its data alone.
        if let i = CommandLine.arguments.firstIndex(of: "--studio") {
            ShelfModel.persistEnabled = false
            let store = PDFStore(shelf: ShelfModel())
            store.signatureStore = PDFSignatureStore(dir: FileManager.default.temporaryDirectory.appendingPathComponent("versace-studio-signatures"))
            let arguments = CommandLine.arguments.dropFirst(i + 1)
            store.webAddress = arguments.first { $0.hasPrefix("http://") || $0.hasPrefix("https://") } ?? ""
            store.addFiles(arguments.filter { !$0.contains("://") }.map { URL(fileURLWithPath: $0) })
            if !store.webAddress.isEmpty { store.studioTool = .htmlToPDF }
            let studio = StudioOnlyDelegate(store: store)
            app.delegate = studio
            app.setActivationPolicy(.regular)
            app.mainMenu = editMenu()
            app.run()
            exit(0)
        }

        // Single instance: cleanly replace any older copy.
        let myPID = ProcessInfo.processInfo.processIdentifier
        let bundleID = Bundle.main.bundleIdentifier ?? "local.versace.app"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != myPID }
        for old in others { old.terminate() }
        if !others.isEmpty {
            let deadline = Date().addingTimeInterval(0.35)
            while Date() < deadline && others.contains(where: { !$0.isTerminated }) {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            for old in others where !old.isTerminated { old.forceTerminate() }
        }

        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)

        // Minimal Edit menu so ⌘X/C/V/A work in text fields (Grades login arrives in Phase 2).
        app.mainMenu = editMenu()

        app.run()
    }

    private static func editMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        return mainMenu
    }
}

/// `--studio`: the Studio window by itself; quits when it is closed.
private final class StudioOnlyDelegate: NSObject, NSApplicationDelegate {
    private let window: PDFWindowController
    init(store: PDFStore) {
        window = PDFWindowController(store: store)
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) { window.show() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        window.hasUnsavedWork && !window.confirmDiscard() ? .terminateCancel : .terminateNow
    }
}
