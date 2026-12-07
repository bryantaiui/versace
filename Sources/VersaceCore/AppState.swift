import Foundation
import ServiceManagement

/// The tabs of the popover: three primary tabs in the bar, plus five secondary utilities tucked in "More".
enum AppTab: String, CaseIterable, Identifiable {
    case shelf, grades, sound, monitor, math, ports, display, pdf

    static let primary: [AppTab] = [.shelf, .grades, .monitor]
    static let overflow: [AppTab] = [.math, .sound, .ports, .display, .pdf]

    var id: String { rawValue }
    var isPrimary: Bool { Self.primary.contains(self) }

    var title: String {
        switch self {
        case .shelf: "Shelf"
        case .grades: "Grades"
        case .sound: "Sound"
        case .monitor: "Monitor"
        case .math: "Math"
        case .ports: "Ports"
        case .display: "Display"
        case .pdf: "PDF"
        }
    }

    var symbol: String {
        switch self {
        case .shelf: "tray"
        case .grades: "graduationcap"
        case .sound: "speaker.wave.2"
        case .monitor: "gauge.with.dots.needle.33percent"
        case .math: "function"
        case .ports: "network"
        case .display: "display"
        case .pdf: "doc.text.magnifyingglass"
        }
    }

    /// Roadmap phase that delivers this tab (1 = already built).
    var phase: Int {
        switch self {
        case .shelf: 1
        case .grades: 2
        case .sound, .monitor: 3
        case .ports: 4
        case .display: 5
        case .pdf: 6
        case .math: 7
        }
    }

    var blurb: String {
        switch self {
        case .shelf: "Drop files in, drag them out."
        case .grades: "Your Grade Tracker, stored on this Mac."
        case .sound: "Per-app volume, output routing, mic mute, Music blocker."
        case .monitor: "CPU, GPU, memory, temperatures, battery, energy use."
        case .math: "Equation typer (LaTeX), Calculus & Linear Algebra evaluator."
        case .ports: "What is listening on a TCP port, with a safe Stop."
        case .display: "Keep Awake, per-display brightness, extra XDR."
        case .pdf: "Merge, split, compress and convert PDFs on this Mac."
        }
    }
}

/// Where an external file drag inside the panel will land.
enum DropTarget: Equatable { case shelf, pdf }

/// Live drag-hover state shown in the popover while dragging external files.
struct PanelDragState: Equatable {
    var target: DropTarget
    var inDock: Bool = false
    var pdfCompatible: Bool = true
    var fileCount: Int = 1
}

/// Shell-level state: selected tab, popover visibility, user settings.
final class AppState: ObservableObject {
    let shelf = ShelfModel()
    let grades: GradesStore
    let sound = SoundStore()
    let monitor = SystemMonitorStore()
    let display = DisplayStore()
    let ports = PortStore()
    let pdf: PDFStore
    let math = MathStore()

    @Published var selectedTab: AppTab = .shelf
    /// True while the popover is on screen. Anything that samples (Monitor, …) must gate on `isVisible(_:)`.
    @Published var popoverOpen = false
    /// Non-nil while an external file drag hovers over the panel (drives the Shelf / PDF drop dock).
    @Published var panelDrag: PanelDragState? = nil

    /// A tab is "visible" only while the popover is open and that tab is selected.
    func isVisible(_ tab: AppTab) -> Bool { popoverOpen && selectedTab == tab }

    /// True while a text field has focus (suspends Shelf keyboard shortcuts).
    @Published var editing = false
    @Published var launchAtLogin = false
    @Published var statusMessage: String? = nil

    @Published var captureShots: Bool = UserDefaults.standard.object(forKey: "captureShots") as? Bool ?? true {
        didSet { UserDefaults.standard.set(captureShots, forKey: "captureShots"); onShotsToggle?(captureShots) }
    }
    @Published var captureDownloads: Bool = UserDefaults.standard.object(forKey: "captureDownloads") as? Bool ?? true {
        didSet { UserDefaults.standard.set(captureDownloads, forKey: "captureDownloads"); onDownloadsToggle?(captureDownloads) }
    }
    /// Pop the Shelf open for a few seconds when a new screenshot arrives.
    @Published var peekShots: Bool = UserDefaults.standard.object(forKey: "peekShots") as? Bool ?? true {
        didSet { UserDefaults.standard.set(peekShots, forKey: "peekShots") }
    }
    /// Pinned: the menu bar panel stays open on every Desktop (clicking elsewhere or pressing Esc won't close it).
    @Published var panelPinned: Bool = UserDefaults.standard.bool(forKey: "panelPinned") {
        didSet { UserDefaults.standard.set(panelPinned, forKey: "panelPinned") }
    }

    @Published var autoRemoveOnDrag: Bool = UserDefaults.standard.bool(forKey: "autoRemoveOnDrag") {
        didSet {
            UserDefaults.standard.set(autoRemoveOnDrag, forKey: "autoRemoveOnDrag")
            shelf.autoRemoveOnDrag = autoRemoveOnDrag
        }
    }

    var onShotsToggle: ((Bool) -> Void)?
    var onDownloadsToggle: ((Bool) -> Void)?

    init(grades: GradesStore = GradesStore.makeDefault()) {
        self.grades = grades
        pdf = PDFStore(shelf: shelf)
        shelf.autoRemoveOnDrag = autoRemoveOnDrag
        pdf.onShowTab = { [weak self] in self?.selectedTab = .pdf }
    }

    func start() {
        shelf.load()
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if statusMessage?.contains("Applications") == true { statusMessage = nil }
        } catch {
            statusMessage = "Move Versace.app to /Applications to enable Launch at login"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
