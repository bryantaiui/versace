import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI

// MARK: - Pure policy & event decoding (testable)

enum BrightnessFollowMode: String, CaseIterable, Identifiable {
    case clicked, cursor

    var id: String { rawValue }
    var title: String {
        switch self {
        case .clicked: "Clicked screen"
        case .cursor: "Mouse cursor"
        }
    }
}

enum BrightnessKeyAction: Equatable {
    case up, down
    var sign: Double { self == .up ? 1 : -1 }
}

enum BrightnessTargetDecision: Equatable {
    case passThroughToMacOS
    case external(CGDirectDisplayID)
}

enum BrightnessKeyLogic {
    static let step: Double = 1.0 / 16.0
    static let fineStep: Double = 1.0 / 64.0
    static let sysDefinedType = CGEventType(rawValue: 14)!
    static let auxSubtype: Int16 = 8
    static let keyTypeBrightnessUp = 2
    static let keyTypeBrightnessDown = 3

    /// Decode a macOS `NX_SYSDEFINED` media-key payload (`data1`).
    /// Returns the action and whether it is a key-down event (`true`) or key-up (`false`).
    static func decodeAuxKey(subtype: Int16, data1: Int) -> (action: BrightnessKeyAction, isDown: Bool)? {
        guard subtype == auxSubtype else { return nil }
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isDown: Bool
        switch keyState {
        case 0x0A: isDown = true
        case 0x0B: isDown = false
        default: return nil
        }
        switch keyCode {
        case keyTypeBrightnessUp: return (.up, isDown)
        case keyTypeBrightnessDown: return (.down, isDown)
        default: return nil
        }
    }

    static func stepDelta(for action: BrightnessKeyAction, fine: Bool) -> Double {
        action.sign * (fine ? fineStep : step)
    }

    static func screenID(containing point: CGPoint, screens: [(id: CGDirectDisplayID, frame: CGRect)]) -> CGDirectDisplayID? {
        screens.first(where: { $0.frame.contains(point) })?.id
    }

    static func resolveTarget(
        displays: [DisplayEntry],
        screens: [(id: CGDirectDisplayID, frame: CGRect)],
        followMode: BrightnessFollowMode,
        lastClickedDisplayID: CGDirectDisplayID?,
        mouseLocation: CGPoint,
        mainScreenID: CGDirectDisplayID?
    ) -> BrightnessTargetDecision {
        guard displays.count > 1 else { return .passThroughToMacOS }
        let knownIDs = Set(displays.map(\.id))
        let chosenID: CGDirectDisplayID?
        switch followMode {
        case .cursor:
            chosenID = screenID(containing: mouseLocation, screens: screens)
                ?? (mainScreenID.flatMap { knownIDs.contains($0) ? $0 : nil })
        case .clicked:
            if let last = lastClickedDisplayID, knownIDs.contains(last) {
                chosenID = last
            } else {
                chosenID = screenID(containing: mouseLocation, screens: screens)
                    ?? (mainScreenID.flatMap { knownIDs.contains($0) ? $0 : nil })
            }
        }
        guard let id = chosenID, let entry = displays.first(where: { $0.id == id }) else {
            return .passThroughToMacOS
        }
        return entry.isBuiltIn ? .passThroughToMacOS : .external(entry.id)
    }
}

// MARK: - Accessibility helper

enum AccessibilityAccess {
    static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        return AXIsProcessTrusted()
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - On-screen brightness HUD for external displays

final class BrightnessHUDController {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private let state = HUDState()

    fileprivate final class HUDState: ObservableObject {
        @Published var name = ""
        @Published var value: Double = 1
        @Published var mode: BrightnessMode = .ddc
    }

    func show(entry: DisplayEntry) {
        state.name = entry.name
        state.value = entry.value
        state.mode = entry.mode
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == entry.id
        }) ?? NSScreen.main else { return }

        if panel == nil { build() }
        guard let p = panel else { return }
        let size = CGSize(width: 230, height: 68)
        let f = screen.visibleFrame
        let x = (f.midX - size.width / 2).rounded()
        let y = (f.minY + 110).rounded()
        p.setFrame(NSRect(origin: CGPoint(x: x, y: y), size: size), display: true)
        p.orderFrontRegardless()

        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.panel?.orderOut(nil) }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
    }

    func close() {
        hideWork?.cancel(); hideWork = nil
        panel?.orderOut(nil)
    }

    private func build() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 230, height: 68),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .screenSaver
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let v = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 230, height: 68))
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 16
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
        v.layer?.borderWidth = 0.5
        v.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        let host = NSHostingView(rootView: BrightnessHUDView(state: state))
        host.sizingOptions = []
        host.frame = v.bounds
        host.autoresizingMask = NSView.AutoresizingMask([.width, .height])
        v.addSubview(host)
        p.contentView = v
        panel = p
    }
}

private struct BrightnessHUDView: View {
    @ObservedObject var state: BrightnessHUDController.HUDState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "display").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
                Text(state.name).font(rounded(12)).foregroundStyle(Ink.primary).lineLimit(1).truncationMode(.tail)
                Spacer()
                Text("\(Int((state.value * 100).rounded()))%").font(rounded(11.5)).monospacedDigit().foregroundStyle(Ink.secondary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14))
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(4, g.size.width * CGFloat(BrightnessMath.clamp01(state.value))))
                }
            }
            .frame(height: 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Controller (active only when enabled AND > 1 display is connected)

final class BrightnessKeyController: ObservableObject {
    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.enabledKey); reconcile() }
    }
    @Published var followMode: BrightnessFollowMode {
        didSet { defaults.set(followMode.rawValue, forKey: Self.followKey) }
    }
    @Published private(set) var accessibilityGranted: Bool = AccessibilityAccess.isTrusted()
    @Published private(set) var lastClickedDisplayID: CGDirectDisplayID?

    private weak var brightness: BrightnessManager?
    private let defaults: UserDefaults
    private let hud = BrightnessHUDController()
    private var started = false
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var displayObs: NSObjectProtocol?
    private var activeObs: NSObjectProtocol?

    private static let enabledKey = "display.f1f2Keys"
    private static let followKey = "display.followMode"

    init(brightness: BrightnessManager, defaults: UserDefaults = .standard) {
        self.brightness = brightness
        self.defaults = defaults
        self.enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        self.followMode = BrightnessFollowMode(rawValue: defaults.string(forKey: Self.followKey) ?? "") ?? .clicked
    }

    var hasMultipleDisplays: Bool { (brightness?.displays.count ?? NSScreen.screens.count) > 1 }
    var isTapActive: Bool { eventTap != nil }
    var isClickMonitoring: Bool { globalClickMonitor != nil }

    func start() {
        started = true
        guard displayObs == nil else { reconcile(); return }
        displayObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reconcile() }
        // Re-check Accessibility if the user just granted it in System Settings and came back.
        activeObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshAccessibility() }
        reconcile()
    }

    func stop() {
        started = false
        teardownMonitorsAndTap()
        hud.close()
        if let o = displayObs { NotificationCenter.default.removeObserver(o); displayObs = nil }
        if let o = activeObs { NotificationCenter.default.removeObserver(o); activeObs = nil }
    }

    func refreshAccessibility(prompt: Bool = false) {
        let trusted = AccessibilityAccess.isTrusted(prompt: prompt)
        if accessibilityGranted != trusted { accessibilityGranted = trusted }
        reconcile()
    }

    /// Which display F1 / F2 will currently adjust (for UI badge & testing).
    var currentTargetDisplayID: CGDirectDisplayID? {
        let displays = brightness?.displays ?? []
        let screens = Self.screenList()
        let mainID = Self.displayID(NSScreen.main)
        switch BrightnessKeyLogic.resolveTarget(
            displays: displays, screens: screens, followMode: followMode,
            lastClickedDisplayID: lastClickedDisplayID, mouseLocation: NSEvent.mouseLocation, mainScreenID: mainID
        ) {
        case .external(let id): return id
        case .passThroughToMacOS: return displays.first(where: \.isBuiltIn)?.id
        }
    }

    func reconcile() {
        let trusted = AccessibilityAccess.isTrusted()
        if accessibilityGranted != trusted { accessibilityGranted = trusted }
        guard started, enabled, hasMultipleDisplays else {
            teardownMonitorsAndTap()
            return
        }
        installClickMonitorsIfNeeded()
        if trusted { installTapIfNeeded() } else { removeTap() }
    }

    private func installClickMonitorsIfNeeded() {
        if lastClickedDisplayID == nil {
            lastClickedDisplayID = BrightnessKeyLogic.screenID(containing: NSEvent.mouseLocation, screens: Self.screenList())
        }
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.recordClick(at: NSEvent.mouseLocation)
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                if let w = e.window, w.level != .statusBar {
                    self?.recordClick(at: NSEvent.mouseLocation)
                }
                return e
            }
        }
    }

    private func recordClick(at point: CGPoint) {
        guard let id = BrightnessKeyLogic.screenID(containing: point, screens: Self.screenList()) else { return }
        if lastClickedDisplayID != id { lastClickedDisplayID = id }
    }

    private func installTapIfNeeded() {
        guard eventTap == nil else { return }
        let mask = CGEventMask(1) << BrightnessKeyLogic.sysDefinedType.rawValue
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<BrightnessKeyController>.fromOpaque(userInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = me.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                return me.handleTapEvent(event)
            },
            userInfo: me
        ) else { return }

        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        tapSource = src
    }

    private func removeTap() {
        if let src = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes); tapSource = nil }
        if let tap = eventTap { CFMachPortInvalidate(tap); eventTap = nil }
    }

    private func teardownMonitorsAndTap() {
        removeTap()
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
    }

    private func handleTapEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard enabled,
              event.type == BrightnessKeyLogic.sysDefinedType,
              let ns = NSEvent(cgEvent: event),
              let decoded = BrightnessKeyLogic.decodeAuxKey(subtype: ns.subtype.rawValue, data1: ns.data1) else {
            return Unmanaged.passUnretained(event)
        }
        let displays = brightness?.displays ?? []
        let decision = BrightnessKeyLogic.resolveTarget(
            displays: displays,
            screens: Self.screenList(),
            followMode: followMode,
            lastClickedDisplayID: lastClickedDisplayID,
            mouseLocation: NSEvent.mouseLocation,
            mainScreenID: Self.displayID(NSScreen.main)
        )
        switch decision {
        case .passThroughToMacOS:
            if decoded.isDown, let builtIn = displays.first(where: \.isBuiltIn)?.id {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    self?.brightness?.syncBuiltIn(builtIn)
                }
            }
            return Unmanaged.passUnretained(event)

        case .external(let id):
            if decoded.isDown {
                let flags = ns.modifierFlags
                let fine = flags.contains(.shift) && flags.contains(.option)
                let delta = BrightnessKeyLogic.stepDelta(for: decoded.action, fine: fine)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let entry = self.brightness?.step(by: delta, for: id) else { return }
                    self.hud.show(entry: entry)
                }
            }
            // Swallow both key-down and key-up so macOS does not touch the MacBook's built-in screen.
            return nil
        }
    }

    private static func displayID(_ s: NSScreen?) -> CGDirectDisplayID? {
        (s?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }

    private static func screenList() -> [(id: CGDirectDisplayID, frame: CGRect)] {
        NSScreen.screens.compactMap { s in displayID(s).map { ($0, s.frame) } }
    }

    deinit { stop() }
}
