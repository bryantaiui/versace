import AppKit
import CoreGraphics
import Darwin
import IOKit

// MARK: - Pure math (testable)

enum BrightnessMode: String {
    case builtIn = "Hardware"
    case ddc = "DDC (monitor hardware)"
    case software = "Software dimming"
}

/// A cheap description of the current display layout. AppKit posts "screen parameters changed" for many reasons that
/// don't change the layout (gamma/EDR changes, colour profile refreshes…); reacting to each of those is wasted work and,
/// worse, can feed back on itself. Handlers act only when this string actually differs.
enum DisplayLayout {
    static func fingerprint() -> String {
        NSScreen.screens.map { s in
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return "\(id):\(Int(s.frame.minX)),\(Int(s.frame.minY)),\(Int(s.frame.width)),\(Int(s.frame.height)):\(Int(s.backingScaleFactor * 10))"
        }.joined(separator: "|")
    }
}

enum BrightnessMath {
    static let softwareFloor = 0.12                 // never dim to black: the screen must stay usable

    static func clamp01(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }

    static func ddcValue(fraction: Double, max: Int) -> Int { Int((clamp01(fraction) * Double(max)).rounded()) }
    static func fraction(ddc: Int, max: Int) -> Double { max > 0 ? clamp01(Double(ddc) / Double(max)) : 0 }

    /// Slider 0…1 → gamma multiplier floor…1 (so "0%" is dim but readable).
    static func softwareFactor(fraction: Double) -> Float { Float(softwareFloor + (1 - softwareFloor) * clamp01(fraction)) }
    static func fraction(softwareFactor f: Float) -> Double { clamp01((Double(f) - softwareFloor) / (1 - softwareFloor)) }

    /// Which backend to use for a display. DDC is trusted only if a real read-back worked.
    static func chooseMode(isBuiltIn: Bool, displayServicesWorks: Bool, ddcProbe: (current: Int, max: Int)?) -> BrightnessMode {
        if isBuiltIn { return displayServicesWorks ? .builtIn : .software }
        if let p = ddcProbe, p.max > 0 { return .ddc }
        return .software
    }
}

/// DDC/CI packets for VCP 0x10 (luminance). Host→display messages: [0x80|len, payload…, checksum] where the checksum is
/// 0x6E ⊕ 0x51 ⊕ every preceding byte of the message.
enum DDCPacket {
    static let luminance: UInt8 = 0x10

    static func checksum(_ message: [UInt8]) -> UInt8 { message.reduce(0x6E ^ 0x51) { $0 ^ $1 } }

    static func setVCP(_ code: UInt8, value: UInt16) -> [UInt8] {
        let m: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)]
        return m + [checksum(m)]
    }

    static func getVCP(_ code: UInt8) -> [UInt8] {
        let m: [UInt8] = [0x82, 0x01, code]
        return m + [checksum(m)]
    }

    /// Reply layout: [0]=0x6E [1]=0x80|len [2]=0x02 (VCP reply) [3]=result (0 = ok) [4]=code [5]=type [6,7]=max [8,9]=current [10]=checksum
    static func parseReply(_ b: [UInt8], code: UInt8) -> (current: Int, max: Int)? {
        guard b.count >= 10, b[2] == 0x02, b[3] == 0x00, b[4] == code else { return nil }
        let mx = Int(b[6]) << 8 | Int(b[7]), cur = Int(b[8]) << 8 | Int(b[9])
        guard mx > 0, cur <= mx else { return nil }
        return (cur, mx)
    }
}

// MARK: - Built-in display: DisplayServices (approved private framework; loaded dynamically, absent → software fallback)

enum DisplayServicesAPI {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getFn: GetFn? = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetFn.self) }
    private static let setFn: SetFn? = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetFn.self) }

    static var isAvailable: Bool { getFn != nil && setFn != nil }

    static func brightness(_ id: CGDirectDisplayID) -> Double? {
        guard let getFn else { return nil }
        var v: Float = 0
        return getFn(id, &v) == 0 ? BrightnessMath.clamp01(Double(v)) : nil
    }

    @discardableResult
    static func setBrightness(_ id: CGDirectDisplayID, _ fraction: Double) -> Bool {
        guard let setFn else { return false }
        return setFn(id, Float(BrightnessMath.clamp01(fraction))) == 0
    }
}

// MARK: - External display: DDC over the AV service (IOKit; approved)

struct AVServiceRef: @unchecked Sendable { let ref: CFTypeRef }

enum AVServiceDDC {
    private typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias IOFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private static let create: CreateFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: CreateFn.self) }
    private static let write: IOFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: IOFn.self) }
    private static let read: IOFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOAVServiceReadI2C").map { unsafeBitCast($0, to: IOFn.self) }

    static var isAvailable: Bool { create != nil && write != nil && read != nil }

    /// AV services of EXTERNAL displays (the built-in panel is "Embedded").
    static func externalServices() -> [AVServiceRef] {
        guard let create else { return [] }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var out: [AVServiceRef] = []
        while case let svc = IOIteratorNext(iter), svc != 0 {
            defer { IOObjectRelease(svc) }
            let loc = IORegistryEntryCreateCFProperty(svc, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            guard loc == "External", let ref = create(kCFAllocatorDefault, svc)?.takeRetainedValue() else { continue }
            out.append(AVServiceRef(ref: ref))
        }
        return out
    }

    private static func send(_ s: AVServiceRef, _ packet: [UInt8]) -> Bool {
        guard let write else { return false }
        var buf = packet
        return buf.withUnsafeMutableBytes { write(s.ref, 0x37, 0x51, $0.baseAddress!, UInt32($0.count)) } == kIOReturnSuccess
    }

    /// Read VCP 0x10 (current/max). Success means the monitor genuinely speaks DDC on this connection.
    static func probe(_ s: AVServiceRef) -> (current: Int, max: Int)? {
        guard let read else { return nil }
        for _ in 0..<3 {
            guard send(s, DDCPacket.getVCP(DDCPacket.luminance)) else { usleep(20_000); continue }
            usleep(50_000)                                           // DDC/CI needs ~40 ms before the reply is ready
            var reply = [UInt8](repeating: 0, count: 11)
            let ok = reply.withUnsafeMutableBytes { read(s.ref, 0x37, 0x51, $0.baseAddress!, 11) } == kIOReturnSuccess
            if ok, let p = DDCPacket.parseReply(reply, code: DDCPacket.luminance) { return p }
            usleep(30_000)
        }
        return nil
    }

    /// Raw codes for diagnosing a monitor that won't answer (used by `--snapshot ddc-debug`).
    static func diagnose(_ s: AVServiceRef) -> String {
        guard let write, let read else { return "symbols missing" }
        var out: [String] = []
        for offset: UInt32 in [0x51, 0x00] {
            var pkt = DDCPacket.getVCP(DDCPacket.luminance)
            let w = pkt.withUnsafeMutableBytes { write(s.ref, 0x37, offset, $0.baseAddress!, UInt32($0.count)) }
            usleep(60_000)
            var reply = [UInt8](repeating: 0, count: 12)
            let r = reply.withUnsafeMutableBytes { read(s.ref, 0x37, offset, $0.baseAddress!, 12) }
            out.append("offset 0x\(String(offset, radix: 16)): write=0x\(String(UInt32(bitPattern: w), radix: 16)) read=0x\(String(UInt32(bitPattern: r), radix: 16)) reply=\(reply.map { String(format: "%02x", $0) }.joined(separator: " "))")
        }
        return out.joined(separator: "\n")
    }

    @discardableResult
    static func setBrightness(_ s: AVServiceRef, value: Int) -> Bool {
        let p = DDCPacket.setVCP(DDCPacket.luminance, value: UInt16(max(0, min(0xFFFF, value))))
        let a = send(s, p); usleep(10_000)
        let b = send(s, p)                                           // monitors occasionally drop the first write
        return a || b
    }
}

// MARK: - Software dimming (public CoreGraphics gamma): the fallback

enum SoftwareDimming {
    static func apply(_ id: CGDirectDisplayID, factor: Float) {
        CGSetDisplayTransferByFormula(id, 0, factor, 1, 0, factor, 1, 0, factor, 1)
    }
    /// Current gamma multiplier (max of the red formula), for verification and for the UI after a relaunch.
    static func currentFactor(_ id: CGDirectDisplayID) -> Float {
        var rMin: CGGammaValue = 0, rMax: CGGammaValue = 0, rG: CGGammaValue = 0
        var gMin: CGGammaValue = 0, gMax: CGGammaValue = 0, gG: CGGammaValue = 0
        var bMin: CGGammaValue = 0, bMax: CGGammaValue = 0, bG: CGGammaValue = 0
        CGGetDisplayTransferByFormula(id, &rMin, &rMax, &rG, &gMin, &gMax, &gG, &bMin, &bMax, &bG)
        return rMax
    }
    static func restoreAll() { CGDisplayRestoreColorSyncSettings() }

    // MARK: Gain above 1.0 (XDR boost). The FORMULA API rejects maxima > 1 (error 1007); the TABLE API accepts them while the
    // display is in extended-range mode (verified on hardware: written 1.6, read back 1.6).

    /// A linear ramp 0…gain with `count` entries.
    static func rampTable(gain: Float, count: Int = 256) -> [CGGammaValue] {
        guard count > 1 else { return [0] }
        return (0..<count).map { CGGammaValue(Float($0) / Float(count - 1) * gain) }
    }

    @discardableResult
    static func applyGain(_ id: CGDirectDisplayID, gain: Float) -> Bool {
        let t = rampTable(gain: gain)
        return CGSetDisplayTransferByTable(id, UInt32(t.count), t, t, t) == .success
    }

    /// The largest value currently in the display's red table (≈ the gain actually in effect).
    static func currentTableMax(_ id: CGDirectDisplayID) -> Float {
        var r = [CGGammaValue](repeating: 0, count: 256), g = r, b = r
        var n: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, 256, &r, &g, &b, &n) == .success, n > 0 else { return 1 }
        return r[Int(n) - 1]
    }
}

// MARK: - Manager

struct DisplayEntry: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltIn: Bool
    var mode: BrightnessMode
    var value: Double                 // 0…1
    var ddcMax: Int = 100
    var supportsXDR: Bool = false
}

final class BrightnessManager: ObservableObject {
    @Published private(set) var displays: [DisplayEntry] = []
    @Published private(set) var probing = false

    private var lastLayout = ""
    private var services: [CGDirectDisplayID: AVServiceRef] = [:]
    /// What each external display turned out to support. Probing talks to the monitor, so it happens only when the display
    /// setup changes (launch, plug/unplug), never just because you opened the tab.
    private var probeCache: [CGDirectDisplayID: (mode: BrightnessMode, ddcMax: Int)] = [:]
    private let writeQueue = DispatchQueue(label: "versace.brightness.write", qos: .userInitiated)
    private var pending: [CGDirectDisplayID: Double] = [:]
    private var draining = Set<CGDirectDisplayID>()
    private let lock = NSLock()
    private var obs: [NSObjectProtocol] = []
    private let defaults: UserDefaults
    private static let softKey = "display.softwareDim"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    // MARK: Lifecycle (event-driven: wake and display changes only)

    func start() {
        guard obs.isEmpty else { return }
        lastLayout = DisplayLayout.fingerprint()
        obs.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let now = DisplayLayout.fingerprint()
            guard now != self.lastLayout else { return }                      // same layout: nothing to do
            self.lastLayout = now
            self.probeCache.removeAll(); self.refresh()                       // display setup really changed: probe again
        })
        obs.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.reapplySoftware() }        // gamma tables reset on wake
        })
        refresh()
    }

    func shutdown() {
        obs.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        obs.removeAll()
        SoftwareDimming.restoreAll()
    }

    private static func displayID(_ s: NSScreen) -> CGDirectDisplayID? {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }

    private func uuid(_ id: CGDirectDisplayID) -> String? {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String?
    }

    /// Enumerate displays, work out the right backend for each, and read current values.
    func refresh(reprobe: Bool = true) {
        if reprobe { probeCache.removeAll() }
        let screens = NSScreen.screens.compactMap { s -> (NSScreen, CGDirectDisplayID)? in Self.displayID(s).map { (s, $0) } }
        var entries = screens.map { s, id in
            DisplayEntry(id: id, name: s.localizedName, isBuiltIn: CGDisplayIsBuiltin(id) != 0, mode: .software,
                         value: 1, supportsXDR: CGDisplayIsBuiltin(id) != 0 && s.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.5)
        }
        let externals = entries.filter { !$0.isBuiltIn }.map(\.id)
        // Everything external already probed → reuse it: no traffic to the monitors.
        if !externals.isEmpty, externals.allSatisfy({ probeCache[$0] != nil }) {
            for i in entries.indices where !entries[i].isBuiltIn {
                let c = probeCache[entries[i].id]!
                entries[i].mode = c.mode; entries[i].ddcMax = c.ddcMax
                entries[i].value = displays.first(where: { $0.id == entries[i].id })?.value ?? softwareValue(entries[i].id)
            }
            for i in entries.indices where entries[i].isBuiltIn {
                if let v = DisplayServicesAPI.brightness(entries[i].id) { entries[i].mode = .builtIn; entries[i].value = v }
            }
            displays = entries
            return
        }
        probing = !externals.isEmpty
        // Built-in: DisplayServices. Externals: probe DDC off the main thread.
        for i in entries.indices where entries[i].isBuiltIn {
            if let v = DisplayServicesAPI.brightness(entries[i].id) { entries[i].mode = .builtIn; entries[i].value = v }
        }
        for i in entries.indices where !entries[i].isBuiltIn { entries[i].value = softwareValue(entries[i].id) }
        displays = entries
        guard !externals.isEmpty else { reapplySoftware(); return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // One external AV service per external display is the only mapping we can make with certainty.
            let svcs = AVServiceDDC.externalServices()
            let mapped: [CGDirectDisplayID: AVServiceRef] = (svcs.count == externals.count && svcs.count == 1) ? [externals[0]: svcs[0]] : [:]
            var probes: [CGDirectDisplayID: (current: Int, max: Int)] = [:]
            for (id, s) in mapped { if let p = AVServiceDDC.probe(s) { probes[id] = p } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.services = mapped
                for i in self.displays.indices where !self.displays[i].isBuiltIn {
                    let id = self.displays[i].id
                    let mode = BrightnessMath.chooseMode(isBuiltIn: false, displayServicesWorks: false, ddcProbe: probes[id])
                    self.displays[i].mode = mode
                    self.probeCache[id] = (mode, probes[id]?.max ?? 100)
                    if mode == .ddc, let p = probes[id] { self.displays[i].ddcMax = p.max; self.displays[i].value = BrightnessMath.fraction(ddc: p.current, max: p.max) }
                    else { self.displays[i].value = self.softwareValue(id) }
                }
                self.probing = false
                self.reapplySoftware()
            }
        }
    }

    // MARK: Changing brightness

    func set(_ fraction: Double, for id: CGDirectDisplayID) {
        guard let i = displays.firstIndex(where: { $0.id == id }) else { return }
        let v = BrightnessMath.clamp01(fraction)
        displays[i].value = v
        switch displays[i].mode {
        case .builtIn: DisplayServicesAPI.setBrightness(id, v)
        case .software: applySoftware(id, v)
        case .ddc: enqueueDDC(id, v, max: displays[i].ddcMax)
        }
    }

    /// Step brightness by `delta` (-1…1) and return the updated entry.
    @discardableResult
    func step(by delta: Double, for id: CGDirectDisplayID) -> DisplayEntry? {
        guard let i = displays.firstIndex(where: { $0.id == id }) else { return nil }
        set(displays[i].value + delta, for: id)
        return displays[i]
    }

    /// Re-read the built-in display's hardware brightness (e.g. after macOS handled F1/F2 natively).
    func syncBuiltIn(_ id: CGDirectDisplayID) {
        guard let i = displays.firstIndex(where: { $0.id == id }),
              displays[i].isBuiltIn,
              let v = DisplayServicesAPI.brightness(id) else { return }
        if abs(displays[i].value - v) > 0.002 { displays[i].value = v }
    }

    /// Back to normal: software dimming off; hardware backends are left where they are.
    func reset(_ id: CGDirectDisplayID) {
        guard let i = displays.firstIndex(where: { $0.id == id }), displays[i].mode == .software else { return }
        displays[i].value = 1
        applySoftware(id, 1)
    }

    private func applySoftware(_ id: CGDirectDisplayID, _ v: Double) {
        SoftwareDimming.apply(id, factor: BrightnessMath.softwareFactor(fraction: v))
        if let u = uuid(id) {
            var d = (defaults.dictionary(forKey: Self.softKey) as? [String: Double]) ?? [:]
            if v >= 0.999 { d.removeValue(forKey: u) } else { d[u] = v }
            defaults.set(d, forKey: Self.softKey)
        }
    }

    private func softwareValue(_ id: CGDirectDisplayID) -> Double {
        guard let u = uuid(id), let v = (defaults.dictionary(forKey: Self.softKey) as? [String: Double])?[u] else { return 1 }
        return v
    }

    /// Re-apply remembered software dimming (after launch / wake / display changes).
    func reapplySoftware() {
        for e in displays where e.mode == .software && e.value < 0.999 {
            SoftwareDimming.apply(e.id, factor: BrightnessMath.softwareFactor(fraction: e.value))
        }
    }

    /// DDC writes take ~50 ms: coalesce slider drags so only the latest value is sent.
    private func enqueueDDC(_ id: CGDirectDisplayID, _ v: Double, max: Int) {
        lock.lock(); pending[id] = v; let alreadyDraining = draining.contains(id); if !alreadyDraining { draining.insert(id) }; lock.unlock()
        guard !alreadyDraining, let svc = services[id] else { return }
        writeQueue.async { [weak self] in
            while let self {
                self.lock.lock(); let next = self.pending.removeValue(forKey: id)
                if next == nil { self.draining.remove(id) }
                self.lock.unlock()
                guard let value = next else { break }
                AVServiceDDC.setBrightness(svc, value: BrightnessMath.ddcValue(fraction: value, max: max))
            }
        }
    }
}
