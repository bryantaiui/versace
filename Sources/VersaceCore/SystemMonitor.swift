import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps

// MARK: - Pure monitor math & decoders (unit-testable)

enum MonitorMath {
    static func fourCC(_ s: String) -> UInt32 {
        var out: UInt32 = 0
        for b in s.utf8.prefix(4) { out = (out << 8) | UInt32(b) }
        return out
    }

    static func fourCCString(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    /// Decode AppleSMC temperature payload (`flt `, `sp78`, `fp88`, `ui8 `, `ui16`).
    static func decodeTemperature(dataType: String, bytes: [UInt8]) -> Double? {
        switch dataType {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            let v = Double(Float(bitPattern: bits))
            return v.isFinite ? v : nil
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "fp88":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 256.0
        case "ui8 ":
            guard let b = bytes.first else { return nil }
            return Double(b)
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        default:
            return nil
        }
    }

    static func cpuPercentages(userDelta: UInt64, sysDelta: UInt64, niceDelta: UInt64, idleDelta: UInt64)
        -> (total: Double, user: Double, system: Double, idle: Double) {
        let sum = Double(userDelta + sysDelta + niceDelta + idleDelta)
        guard sum > 0 else { return (0, 0, 0, 100) }
        let u = Double(userDelta + niceDelta) / sum * 100
        let s = Double(sysDelta) / sum * 100
        let i = Double(idleDelta) / sum * 100
        return (min(100, max(0, u + s)), u, s, i)
    }

    static func batteryHealthPercent(rawMax: Int, design: Int) -> Double? {
        guard rawMax > 0, design > 0 else { return nil }
        return min(100, Double(rawMax) / Double(design) * 100)
    }

    static func signedWatts(voltageMV: Int, amperageMA: Int) -> Double {
        (Double(voltageMV) / 1000.0) * (Double(amperageMA) / 1000.0)
    }

    static func memoryPressureText(_ level: Int) -> String {
        switch level {
        case 4: return "Critical"
        case 2: return "Warning"
        default: return "Normal"
        }
    }
}

// MARK: - Read-only AppleSMC Client

private struct SMCVersion {
    var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0
}
private struct SMCPLimitData {
    var version: UInt16 = 0, length: UInt16 = 0
    var cpuPLimit: UInt32 = 0, gpuPLimit: UInt32 = 0, memPLimit: UInt32 = 0
}
private struct SMCKeyInfoData {
    var dataSize: UInt32 = 0, dataType: UInt32 = 0, dataAttributes: UInt8 = 0
}
private struct SMCParamStruct {
    var key: UInt32 = 0
    var vers = SMCVersion()
    var pLimitData = SMCPLimitData()
    var keyInfo = SMCKeyInfoData()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)
}

/// Strictly read-only IOKit interface to AppleSMC (zero writes, never touches fans).
final class SMCReader {
    private var conn: io_connect_t = 0
    private static let selectorHandleYPCEvent: UInt32 = 2
    private static let cmdReadKey: UInt8 = 5
    private static let cmdKeyFromIndex: UInt8 = 8
    private static let cmdKeyInfo: UInt8 = 9

    struct KeyMeta {
        let code: UInt32
        let name: String
        let size: UInt32
        let type: String
    }

    private var cachedTempKeys: [KeyMeta] = []

    init?() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == kIOReturnSuccess else { return nil }
        discoverTempKeys()
    }

    deinit {
        if conn != 0 { IOServiceClose(conn) }
    }

    private func call(_ input: inout SMCParamStruct) -> SMCParamStruct? {
        var output = SMCParamStruct()
        let inSize = MemoryLayout<SMCParamStruct>.stride
        var outSize = MemoryLayout<SMCParamStruct>.stride
        let kr = IOConnectCallStructMethod(conn, Self.selectorHandleYPCEvent, &input, inSize, &output, &outSize)
        return kr == kIOReturnSuccess ? output : nil
    }

    private func keyCount() -> Int {
        var p = SMCParamStruct()
        p.key = MonitorMath.fourCC("#KEY")
        p.data8 = Self.cmdKeyInfo
        guard let info = call(&p), info.result == 0 else { return 0 }
        p = SMCParamStruct()
        p.key = MonitorMath.fourCC("#KEY")        // the key-info reply does not echo the key; use the one we asked about
        p.keyInfo = info.keyInfo
        p.data8 = Self.cmdReadKey
        guard let out = call(&p), out.result == 0 else { return 0 }
        return Int((UInt32(out.bytes.0) << 24) | (UInt32(out.bytes.1) << 16) | (UInt32(out.bytes.2) << 8) | UInt32(out.bytes.3))
    }

    private func discoverTempKeys() {
        var keys: [KeyMeta] = []
        let count = min(keyCount(), 4096)
        for i in 0..<count {
            var probe = SMCParamStruct()
            probe.data8 = Self.cmdKeyFromIndex
            probe.data32 = UInt32(i)
            guard let out = call(&probe), out.result == 0 else { continue }
            let name = MonitorMath.fourCCString(out.key)
            guard name.hasPrefix("T") else { continue }

            var infoReq = SMCParamStruct()
            infoReq.key = out.key
            infoReq.data8 = Self.cmdKeyInfo
            guard let info = call(&infoReq), info.result == 0, info.keyInfo.dataSize > 0 else { continue }
            let type = MonitorMath.fourCCString(info.keyInfo.dataType)
            keys.append(KeyMeta(code: out.key, name: name, size: info.keyInfo.dataSize, type: type))
        }
        cachedTempKeys = keys
    }

    var discoveredKeyCount: Int { cachedTempKeys.count }

    /// Human-readable probe of what the SMC exposes (used by `--snapshot smc` to diagnose sensors).
    func diagnostics() -> String {
        var lines = ["temperature keys discovered: \(cachedTempKeys.count)"]
        lines.append("struct size=\(MemoryLayout<SMCParamStruct>.size) stride=\(MemoryLayout<SMCParamStruct>.stride) (SMC expects 80)")
        var p = SMCParamStruct(); p.key = MonitorMath.fourCC("#KEY"); p.data8 = Self.cmdKeyInfo
        var out = SMCParamStruct(); var outSize = MemoryLayout<SMCParamStruct>.stride
        let kr = IOConnectCallStructMethod(conn, Self.selectorHandleYPCEvent, &p, MemoryLayout<SMCParamStruct>.stride, &out, &outSize)
        lines.append("#KEY keyInfo: kr=0x\(String(UInt32(bitPattern: kr), radix: 16)) result=\(out.result) size=\(out.keyInfo.dataSize) type=\(MonitorMath.fourCCString(out.keyInfo.dataType)) keyCount()=\(keyCount())")
        for meta in cachedTempKeys.prefix(40) {
            lines.append("  \(meta.name) type='\(meta.type)' size=\(meta.size) -> \(readDouble(meta).map { String(format: "%.2f", $0) } ?? "nil")")
        }
        return lines.joined(separator: "\n")
    }

    func readTemperatures() -> (cpu: Double?, gpu: Double?, battery: Double?, palmRest: Double?) {
        var cpuVals: [Double] = []
        var gpuVals: [Double] = []
        var batVals: [Double] = []
        var palmVals: [Double] = []

        for meta in cachedTempKeys {
            guard let v = readDouble(meta), v >= 10 && v <= 125 else { continue }
            if Self.cpuKeys.contains(meta.name) || meta.name.hasPrefix("Tp") || meta.name.hasPrefix("Te") || meta.name.hasPrefix("TC") {
                cpuVals.append(v)
            } else if meta.name.hasPrefix("Tg") || meta.name.hasPrefix("TG") {
                gpuVals.append(v)
            } else if meta.name.hasPrefix("TB") {
                batVals.append(v)
            } else if meta.name.hasPrefix("Ts") {
                palmVals.append(v)
            }
        }
        return (
            cpu: cpuVals.isEmpty ? nil : cpuVals.reduce(0, +) / Double(cpuVals.count),
            gpu: gpuVals.isEmpty ? nil : gpuVals.reduce(0, +) / Double(gpuVals.count),
            battery: batVals.isEmpty ? nil : batVals.reduce(0, +) / Double(batVals.count),
            palmRest: palmVals.isEmpty ? nil : palmVals.reduce(0, +) / Double(palmVals.count)
        )
    }

    private func readDouble(_ meta: KeyMeta) -> Double? {
        var p = SMCParamStruct()
        p.key = meta.code
        p.keyInfo.dataSize = meta.size
        p.data8 = Self.cmdReadKey
        guard let out = call(&p), out.result == 0 else { return nil }
        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(meta.size))) }
        return MonitorMath.decodeTemperature(dataType: meta.type, bytes: bytes)
    }

    private static let cpuKeys: Set<String> = [
        "Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b",
        "Tp2a", "Tp3a", "Tp4a", "Tp5a", "Tp7a", "Tp8a", "Tp9a", "Te0a", "Te3a",
        "Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp0f", "Tp0j",
        "Te05", "Te0L", "Te0P", "Te0S", "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
        "Tex0", "Tex1", "Tex2", "Tex3", "Tpx0", "Tpx1", "Tpx2", "Tpx3",
    ]
}

// MARK: - Snapshot Models

struct MonitorSnapshot {
    var cpuTotal: Double = 0
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var cpuIdle: Double = 100
    var pCores: Int = 0
    var eCores: Int = 0

    var gpuUtil: Double? = nil
    var gpuRenderer: Double? = nil
    var gpuTiler: Double? = nil
    var gpuMemMB: Double? = nil

    var memTotalGB: Double = 0
    var memUsedGB: Double = 0
    var memWiredGB: Double = 0
    var memActiveGB: Double = 0
    var memCompressedGB: Double = 0
    var memPressure: String = "Normal"
    var memPressureLevel: Int = 1

    var tempCPU: Double? = nil
    var tempGPU: Double? = nil
    var tempBattery: Double? = nil
    var tempEnclosure: Double? = nil

    var batteryPercent: Int? = nil
    var batteryCharging: Bool = false
    var batteryPluggedIn: Bool = false
    var batteryHealthPercent: Double? = nil
    var batteryCycles: Int? = nil
    var batteryWatts: Double? = nil
    var adapterWatts: Int? = nil

    var topApps: [EnergyAppRow] = []
    var sampledAt: Date? = nil
}

struct EnergyAppRow: Identifiable {
    let id: pid_t
    let name: String
    let icon: NSImage?
    let cpuPercent: Double
    let memoryMB: Double
}

// MARK: - Tab-gated System Monitor Store

final class SystemMonitorStore: ObservableObject {
    @Published private(set) var snapshot = MonitorSnapshot()
    @Published private(set) var isSampling = false

    private let queue = DispatchQueue(label: "versace.monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var smc: SMCReader?

    private var prevCPU: (user: UInt64, sys: UInt64, nice: UInt64, idle: UInt64)?
    private var prevAppCPU: [pid_t: (cpuNs: UInt64, at: UInt64)] = [:]
    private var appIconCache: [pid_t: NSImage] = [:]
    private let timebase: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb
    }()
    private static let cachedPCores: Int = sysctlInt("hw.perflevel0.physicalcpu") ?? 0
    private static let cachedECores: Int = sysctlInt("hw.perflevel1.physicalcpu") ?? 0
    private static let cachedMemTotalGB: Double = {
        var totalBytes: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &totalBytes, &size, nil, 0)
        return Double(totalBytes) / 1_073_741_824.0
    }()

    /// Strict visibility gate: starts sampling ONLY when Monitor tab is open; stops immediately on close/tab switch.
    func setVisible(_ visible: Bool) {
        if visible { startSampling() } else { stopSampling() }
    }

    func refreshNow() {
        queue.async { [weak self] in
            guard let snap = self?.collectSample() else { return }
            DispatchQueue.main.async { self?.snapshot = snap }
        }
    }

    private func startSampling() {
        guard timer == nil else { return }
        isSampling = true
        queue.async { [weak self] in
            guard let self else { return }
            if self.smc == nil { self.smc = SMCReader() }
            let first = self.collectSample()
            DispatchQueue.main.async { self.snapshot = first }
        }

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.45, repeating: 2.0)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let snap = self.collectSample()
            DispatchQueue.main.async { self.snapshot = snap }
        }
        t.resume()
        timer = t
    }

    private func stopSampling() {
        timer?.cancel()
        timer = nil
        isSampling = false
        queue.async { [weak self] in
            self?.prevCPU = nil
            self?.prevAppCPU.removeAll()
            self?.appIconCache.removeAll()
            self?.smc = nil
        }
    }

    deinit { timer?.cancel() }

    // MARK: Collectors (run only on `queue` while Monitor tab is visible)

    private func collectSample() -> MonitorSnapshot {
        var s = MonitorSnapshot()
        s.sampledAt = Date()

        // CPU
        s.pCores = Self.cachedPCores
        s.eCores = Self.cachedECores
        if let ticks = readCPUTicks() {
            if let prev = prevCPU {
                let pct = MonitorMath.cpuPercentages(
                    userDelta: ticks.user &- prev.user,
                    sysDelta: ticks.sys &- prev.sys,
                    niceDelta: ticks.nice &- prev.nice,
                    idleDelta: ticks.idle &- prev.idle
                )
                s.cpuTotal = pct.total; s.cpuUser = pct.user; s.cpuSystem = pct.system; s.cpuIdle = pct.idle
            }
            prevCPU = ticks
        }

        // GPU (IOAccelerator PerformanceStatistics)
        if let gpu = readGPU() {
            s.gpuUtil = gpu.util; s.gpuRenderer = gpu.renderer; s.gpuTiler = gpu.tiler; s.gpuMemMB = gpu.memMB
        }

        // Memory
        let mem = readMemory()
        s.memTotalGB = mem.totalGB; s.memUsedGB = mem.usedGB; s.memWiredGB = mem.wiredGB
        s.memActiveGB = mem.activeGB; s.memCompressedGB = mem.compressedGB
        s.memPressureLevel = mem.pressureLevel; s.memPressure = MonitorMath.memoryPressureText(mem.pressureLevel)

        // AppleSMC Temperatures (read-only)
        if let temps = smc?.readTemperatures() {
            s.tempCPU = temps.cpu; s.tempGPU = temps.gpu
            s.tempBattery = temps.battery; s.tempEnclosure = temps.palmRest
        }

        // Battery & Power
        let bat = readBattery()
        s.batteryPercent = bat.percent; s.batteryCharging = bat.charging; s.batteryPluggedIn = bat.pluggedIn
        s.batteryHealthPercent = bat.health; s.batteryCycles = bat.cycles
        s.batteryWatts = bat.watts; s.adapterWatts = bat.adapterWatts
        if s.tempBattery == nil { s.tempBattery = bat.tempC }

        // Energy-hungry apps
        s.topApps = readEnergyApps()
        return s
    }

    private func readCPUTicks() -> (user: UInt64, sys: UInt64, nice: UInt64, idle: UInt64)? {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCPUInfo)
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride))
        }
        var u: UInt64 = 0, sys: UInt64 = 0, n: UInt64 = 0, id: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for cpu in 0..<Int(numCPUs) {
            let base = cpu * stride
            u += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            sys += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            n += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            id += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
        }
        return (u, sys, n, id)
    }

    private func readGPU() -> (util: Double?, renderer: Double?, tiler: Double?, memMB: Double?)? {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iter) }
        while case let svc = IOIteratorNext(iter), svc != 0 {
            defer { IOObjectRelease(svc) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(svc, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = propsRef?.takeRetainedValue() as? [String: Any],
                  let stats = dict["PerformanceStatistics"] as? [String: Any] else { continue }
            let util = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
                ?? (stats["GPU Activity(%)"] as? NSNumber)?.doubleValue
            let renderer = (stats["Renderer Utilization %"] as? NSNumber)?.doubleValue
            let tiler = (stats["Tiler Utilization %"] as? NSNumber)?.doubleValue
            let memBytes = (stats["In use system memory"] as? NSNumber)?.doubleValue
            return (util, renderer, tiler, memBytes.map { $0 / 1_048_576.0 })
        }
        return nil
    }

    private func readMemory() -> (totalGB: Double, usedGB: Double, wiredGB: Double, activeGB: Double, compressedGB: Double, pressureLevel: Int) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let page = Double(vm_kernel_page_size)
        let gb = 1_073_741_824.0
        guard kr == KERN_SUCCESS else {
            return (Self.cachedMemTotalGB, 0, 0, 0, 0, 1)
        }
        let wired = Double(stats.wire_count) * page / gb
        let active = Double(stats.active_count) * page / gb
        let comp = Double(stats.compressor_page_count) * page / gb
        let used = wired + active + comp
        let pressure = Self.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        return (Self.cachedMemTotalGB, used, wired, active, comp, pressure)
    }

    private func readBattery() -> (percent: Int?, charging: Bool, pluggedIn: Bool, health: Double?, cycles: Int?, watts: Double?, adapterWatts: Int?, tempC: Double?) {
        var percent: Int? = nil
        var charging = false
        var pluggedIn = false
        if let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(snap)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(snap, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
                if let cur = d[kIOPSCurrentCapacityKey] as? Int, let maxCap = d[kIOPSMaxCapacityKey] as? Int, maxCap > 0 {
                    percent = Int((Double(cur) / Double(maxCap) * 100).rounded())
                }
                charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
                pluggedIn = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
                break
            }
        }

        var health: Double? = nil
        var cycles: Int? = nil
        var watts: Double? = nil
        var adapterWatts: Int? = nil
        var tempC: Double? = nil

        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if svc != 0 {
            defer { IOObjectRelease(svc) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(svc, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let d = propsRef?.takeRetainedValue() as? [String: Any] {
                cycles = d["CycleCount"] as? Int
                let batData = d["BatteryData"] as? [String: Any]
                let rawMax = (d["AppleRawMaxCapacity"] as? Int) ?? (batData?["AppleRawMaxCapacity"] as? Int)
                let design = (d["DesignCapacity"] as? Int) ?? (batData?["DesignCapacity"] as? Int)
                if let rawMax, let design { health = MonitorMath.batteryHealthPercent(rawMax: rawMax, design: design) }
                if let mv = d["Voltage"] as? Int, let ma = (d["InstantAmperage"] as? Int) ?? (d["Amperage"] as? Int) {
                    watts = MonitorMath.signedWatts(voltageMV: mv, amperageMA: ma)
                }
                if let adapter = d["AdapterDetails"] as? [String: Any] {
                    adapterWatts = adapter["Watts"] as? Int
                }
                if let t = d["Temperature"] as? Int, t > 0 {
                    tempC = Double(t) / 100.0
                }
            }
        }
        return (percent, charging, pluggedIn, health, cycles, watts, adapterWatts, tempC)
    }

    private func readEnergyApps() -> [EnergyAppRow] {
        let nowTicks = mach_absolute_time()
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier > 0
        }
        var nextPrev: [pid_t: (cpuNs: UInt64, at: UInt64)] = [:]
        var candidates: [(pid: pid_t, app: NSRunningApplication, name: String, cpuPercent: Double, memoryMB: Double)] = []

        for app in running {
            let pid = app.processIdentifier
            var info = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &info) { ptr -> Int32 in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
                }
            }
            guard ok == 0 else { continue }
            let cpuTicks = info.ri_user_time + info.ri_system_time
            let cpuNs = cpuTicks * UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
            nextPrev[pid] = (cpuNs, nowTicks)

            var cpuPct = 0.0
            if let old = prevAppCPU[pid], nowTicks > old.at, cpuNs >= old.cpuNs {
                let wallNs = (nowTicks - old.at) * UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
                if wallNs > 0 { cpuPct = Double(cpuNs - old.cpuNs) / Double(wallNs) * 100.0 }
            }
            let memMB = Double(info.ri_phys_footprint) / 1_048_576.0
            candidates.append((pid: pid, app: app, name: app.localizedName ?? "App", cpuPercent: cpuPct, memoryMB: memMB))
        }
        prevAppCPU = nextPrev
        appIconCache = appIconCache.filter { nextPrev[$0.key] != nil }

        let top8 = candidates.sorted {
            if abs($0.cpuPercent - $1.cpuPercent) > 0.4 { return $0.cpuPercent > $1.cpuPercent }
            return $0.memoryMB > $1.memoryMB
        }.prefix(8)

        return top8.map { item in
            let icon = appIconCache[item.pid] ?? {
                guard let img = item.app.icon else { return nil }
                appIconCache[item.pid] = img
                return img
            }()
            return EnergyAppRow(id: item.pid, name: item.name, icon: icon, cpuPercent: item.cpuPercent, memoryMB: item.memoryMB)
        }
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &val, &size, nil, 0) == 0 else { return nil }
        return Int(val)
    }
}
