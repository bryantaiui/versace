import AppKit
import Metal
import QuartzCore

// MARK: - Pure policy & math (testable)

enum XDRMath {
    /// At most +60% over normal maximum SDR brightness (the XDR panel can sustain roughly 2×; stay well inside that).
    static let maxBoost = 0.6

    /// Slider 0…1 → multiplier ≥ 1, never beyond what this display reports it can do.
    static func gain(amount: Double, potentialHeadroom: Double) -> Float {
        let a = amount.isFinite ? min(1, max(0, amount)) : 0
        let want = 1 + maxBoost * a
        return Float(min(want, max(1, potentialHeadroom * 0.95)))
    }
}

enum XDRPolicy {
    /// Whether the boost may run right now, and if not, why (shown to the user).
    static func decision(enabled: Bool, supported: Bool, thermal: ProcessInfo.ThermalState, lowPower: Bool,
                         onlyWhenCharging: Bool, onAC: Bool) -> (run: Bool, pausedReason: String?) {
        guard enabled, supported else { return (false, nil) }
        if thermal == .serious || thermal == .critical { return (false, "Paused: your Mac is running hot.") }
        if lowPower { return (false, "Paused: Low Power Mode is on.") }
        if onlyWhenCharging && !onAC { return (false, "Paused: on battery (turn off “Only when charging” to allow).") }
        return (true, nil)
    }
}

// MARK: - Controller

/// Extra brightness beyond the normal maximum, using public APIs only. Two parts:
///  1. A single opaque 1×1-point window holding an EDR (>1.0) colour. This is what puts the XDR panel into its
///     extended-range mode so the system raises the backlight headroom. It must be OPAQUE: a transparent window is
///     treated as not visible, so the display never enters extended range (found by testing on real hardware).
///  2. A display-transfer table with a gain (>1.0) on the built-in display, which scales ordinary content up into that headroom.
/// The gain is applied only after the display has actually reported extra headroom, so if extended range doesn't
/// engage the feature does nothing instead of clipping your screen.
final class XDRBoostController: ObservableObject {
    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: "display.xdr") {
        didSet { UserDefaults.standard.set(enabled, forKey: "display.xdr"); syncWatchers(); apply() }
    }
    @Published var amount: Double = UserDefaults.standard.object(forKey: "display.xdrAmount") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(amount, forKey: "display.xdrAmount"); apply() }
    }
    @Published var onlyWhenCharging: Bool = UserDefaults.standard.object(forKey: "display.xdrOnlyAC") as? Bool ?? true {
        didSet { UserDefaults.standard.set(onlyWhenCharging, forKey: "display.xdrOnlyAC"); syncWatchers(); apply() }
    }
    @Published private(set) var supported = false
    @Published private(set) var active = false
    @Published private(set) var pausedReason: String?
    @Published private(set) var headroom: Double = 1
    @Published private(set) var appliedGain: Float = 1

    private(set) var window: NSWindow?
    private var metalLayer: CAMetalLayer?
    private var obs: [NSObjectProtocol] = []
    private var settleWork: DispatchWorkItem?
    private var lastLayout = ""
    private let powerOwner = "xdr"
    var onACProvider: () -> Bool = { PowerSource.isOnAC() }
    /// How long to wait for the panel to enter extended range before measuring (tests shorten it).
    var settleDelay: Double = 0.8

    static func builtInScreen() -> NSScreen? {
        NSScreen.screens.first { s in
            guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(CGDirectDisplayID(n.uint32Value)) != 0
        }
    }

    static func displayID(_ s: NSScreen) -> CGDirectDisplayID? {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }

    func start() {
        guard obs.isEmpty else { return }
        let nc = NotificationCenter.default
        obs.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.apply() })
        obs.append(nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in self?.apply() })
        lastLayout = DisplayLayout.fingerprint()
        obs.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.enabled else { return }                      // disabled: nothing to maintain
            let now = DisplayLayout.fingerprint()
            guard now != self.lastLayout else { return }                      // layout unchanged (e.g. our own gamma change)
            self.lastLayout = now
            self.apply(rebuild: true)
        })
        obs.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self?.apply(rebuild: true) }   // gamma tables reset on wake
        })
        syncWatchers()
        apply()
    }

    func stop() {
        obs.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        obs.removeAll()
        PowerSourceMonitor.shared.stopListening(powerOwner)
        tearDown()
        active = false
    }

    private func syncWatchers() {
        if enabled && onlyWhenCharging { PowerSourceMonitor.shared.listen(powerOwner) { [weak self] in self?.apply() } }
        else { PowerSourceMonitor.shared.stopListening(powerOwner) }
    }

    func apply(rebuild: Bool = false) {
        settleWork?.cancel()
        if !enabled && !active && window == nil { pausedReason = nil; supported = Self.builtInScreen().map { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.5 } ?? false; return }
        let screen = Self.builtInScreen()
        let potential = Double(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
        supported = potential > 1.5
        let d = XDRPolicy.decision(enabled: enabled, supported: supported, thermal: ProcessInfo.processInfo.thermalState,
                                   lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, onlyWhenCharging: onlyWhenCharging,
                                   onAC: onlyWhenCharging ? onACProvider() : true)
        pausedReason = d.pausedReason
        guard d.run, let screen else { tearDown(); active = false; refreshHeadroom(); return }
        if rebuild { tearDown() }
        showOverlay(on: screen)
        active = false                                              // "active" means a boost is really in effect; decided in settle()
        // Give the panel a moment to enter extended range, THEN measure and (only if it did) apply the gain.
        let w = DispatchWorkItem { [weak self] in self?.settle(screen: screen, potential: potential) }
        settleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: w)
    }

    private func settle(screen: NSScreen, potential: Double) {
        refreshHeadroom()
        guard let id = Self.displayID(screen) else { return }
        let engaged = headroom > 1.05
        let gain = XDRMath.gain(amount: amount, potentialHeadroom: engaged ? headroom : 1)
        if engaged && gain > 1.001 {
            // A gain above 1.0 only works through the table API, and only while the panel is in extended range.
            let ok = SoftwareDimming.applyGain(id, gain: gain)
            let inEffect = SoftwareDimming.currentTableMax(id)
            if ok && inEffect >= gain * 0.98 {
                appliedGain = gain; pausedReason = nil; active = true
            } else {
                SoftwareDimming.applyGain(id, gain: 1)             // the system clamped it: don't pretend, back off
                appliedGain = 1; pausedReason = "The system didn't accept the extra brightness."
            }
        } else {
            appliedGain = 1
            if !engaged { pausedReason = "The display didn't enter extended range, so no boost was applied." }
        }
        if !active { tearDown() }                                   // nothing boosted → don't leave an idle EDR pixel behind
        Diag.log("xdr: engaged=\(engaged) headroom=\(headroom) potential=\(potential) gain=\(appliedGain) active=\(active) tableMax=\(SoftwareDimming.currentTableMax(id))")
    }

    func refreshHeadroom() { headroom = Double(Self.builtInScreen()?.maximumExtendedDynamicRangeColorComponentValue ?? 1) }

    // MARK: Window

    /// Builds the overlay without showing it (also used by tests to verify its configuration).
    func makeOverlay(on screen: NSScreen) -> (NSWindow, CAMetalLayer)? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let rect = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 1, height: 1)     // bottom-left corner, one point
        let w = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
        w.isOpaque = true                                   // REQUIRED: transparent windows never trigger extended range
        w.backgroundColor = .black
        w.hasShadow = false
        w.ignoresMouseEvents = true                         // clicks pass straight through
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.wantsExtendedDynamicRangeContent = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.drawableSize = CGSize(width: 2, height: 2)
        let v = NSView(frame: NSRect(origin: .zero, size: rect.size))
        v.wantsLayer = true
        v.layer = layer
        w.contentView = v
        return (w, layer)
    }

    private func showOverlay(on screen: NSScreen) {
        if window == nil, let (w, l) = makeOverlay(on: screen) { window = w; metalLayer = l }
        guard let w = window else { return }
        w.setFrame(NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 1, height: 1), display: false)
        w.orderFrontRegardless()
        paint()
    }

    private func tearDown() {
        settleWork?.cancel(); settleWork = nil
        if let s = Self.builtInScreen(), let id = Self.displayID(s), appliedGain > 1.001 { SoftwareDimming.applyGain(id, gain: 1) }   // back to normal
        appliedGain = 1
        window?.orderOut(nil); window = nil; metalLayer = nil
    }

    /// One tiny draw of an EDR white: a static pixel, so there is no display link and no per-frame work from us.
    private func paint() {
        guard let layer = metalLayer, let device = layer.device, let queue = device.makeCommandQueue(),
              let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 2, green: 2, blue: 2, alpha: 1)
        cb.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}
