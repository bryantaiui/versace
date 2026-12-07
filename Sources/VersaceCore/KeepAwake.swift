import AppKit
import Foundation
import IOKit.pwr_mgt
import IOKit.ps

// MARK: - Pure planning (testable)

enum KeepAwakeReason: Hashable { case manual, appRunning, charging }

enum KeepAwakePlanner {
    /// Which reasons currently require the Mac to stay awake.
    static func reasons(manualActive: Bool, whileCharging: Bool, onAC: Bool,
                        whileAppRunning: Bool, watchedApp: String?, running: Set<String>) -> Set<KeepAwakeReason> {
        var r = Set<KeepAwakeReason>()
        if manualActive { r.insert(.manual) }
        if whileCharging && onAC { r.insert(.charging) }
        if whileAppRunning, let a = watchedApp, !a.isEmpty, running.contains(a) { r.insert(.appRunning) }
        return r
    }

    static func remainingText(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m left" }
        if s >= 60 { return "\(s / 60)m left" }
        return "\(s)s left"
    }
}

struct KeepAwakeDuration: Identifiable, Hashable {
    let seconds: TimeInterval?          // nil = until you turn it off
    let label: String
    var id: String { label }
    static let all: [KeepAwakeDuration] = [
        .init(seconds: 15 * 60, label: "15 min"), .init(seconds: 30 * 60, label: "30 min"), .init(seconds: 3600, label: "1 hour"),
        .init(seconds: 2 * 3600, label: "2 hours"), .init(seconds: 4 * 3600, label: "4 hours"), .init(seconds: 8 * 3600, label: "8 hours"),
        .init(seconds: nil, label: "Until I stop it"),
    ]
}

// MARK: - Power source changes (event-driven: a run-loop source, never a timer)

enum PowerSource {
    /// True when the Mac is currently powered by the adapter.
    static func isOnAC() -> Bool {
        guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        let type = IOPSGetProvidingPowerSourceType(snap)?.takeUnretainedValue() as String?
        return type == kIOPSACPowerValue
    }
}

/// Shared AC-power change notifications. The OS source exists only while something is listening.
final class PowerSourceMonitor {
    static let shared = PowerSourceMonitor()
    private var source: CFRunLoopSource?
    private var listeners: [String: () -> Void] = [:]

    var isActive: Bool { source != nil }

    func listen(_ owner: String, _ handler: @escaping () -> Void) {
        listeners[owner] = handler
        guard source == nil else { return }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let s = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<PowerSourceMonitor>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.listeners.values.forEach { $0() } }
        }, ctx)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
        source = s
    }

    func stopListening(_ owner: String) {
        listeners.removeValue(forKey: owner)
        if listeners.isEmpty, let s = source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes)
            source = nil
        }
    }
}

// MARK: - Lid-closed mode (pmset disablesleep): admin password via the macOS dialog, every time

enum PowerSettings {
    /// Fixed commands only: no user text is ever interpolated into a privileged shell command.
    static let enableScript = "do shell script \"/usr/bin/pmset -a disablesleep 1\" with administrator privileges with prompt \"Versace wants to keep your Mac awake with the lid closed.\""
    static let disableScript = "do shell script \"/usr/bin/pmset -a disablesleep 0\" with administrator privileges with prompt \"Versace wants to let your Mac sleep normally again.\""

    /// `SleepDisabled` from `pmset -g` output (nil if the line is absent).
    static func sleepDisabled(from output: String) -> Bool? {
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2, parts[0] == "SleepDisabled" { return parts[1] == "1" }
        }
        return nil
    }

    /// The lid-mode state from a full `pmset -g` listing. macOS prints `SleepDisabled 1` only when it is ON and omits the
    /// line entirely when it is off (verified on hardware), so in a valid listing "absent" means off. nil = couldn't tell
    /// (not a pmset listing at all).
    static func lidModeState(from output: String) -> Bool? {
        guard output.contains("Currently in use") else { return nil }
        return sleepDisabled(from: output) ?? false
    }

    /// Reading needs no privileges.
    static func readSleepDisabled() -> Bool? {
        guard let out = runTool("/usr/bin/pmset", ["-g"]) else { return nil }
        return lidModeState(from: out)
    }

    static func runTool(_ path: String, _ args: [String]) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Runs one of the two fixed scripts above. macOS shows its own password dialog; Versace never sees the password,
    /// and nothing is installed (no sudoers rule, no daemon, no helper).
    static func runPrivileged(_ script: String, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            _ = NSAppleScript(source: script)?.executeAndReturnError(&err)
            DispatchQueue.main.async {
                if let err {
                    let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
                    let msg = code == -128 ? "Cancelled." : ((err[NSAppleScript.errorMessage] as? String) ?? "Couldn't change the setting.")
                    completion(.failure(NSError(domain: "Versace.pmset", code: code, userInfo: [NSLocalizedDescriptionKey: msg])))
                } else { completion(.success(())) }
            }
        }
    }
}

// MARK: - Manager

final class KeepAwakeManager: ObservableObject {
    // Manual (timer / until stopped)
    @Published private(set) var manualEndsAt: Date?
    @Published private(set) var manualIndefinite = false
    // Automatic triggers
    @Published var whileCharging: Bool = UserDefaults.standard.bool(forKey: "awake.whileCharging") {
        didSet { UserDefaults.standard.set(whileCharging, forKey: "awake.whileCharging"); syncWatchers(); reevaluate() }
    }
    @Published var whileAppRunning: Bool = UserDefaults.standard.bool(forKey: "awake.whileApp") {
        didSet { UserDefaults.standard.set(whileAppRunning, forKey: "awake.whileApp"); syncWatchers(); reevaluate() }
    }
    @Published var watchedApp: String? = UserDefaults.standard.string(forKey: "awake.app") {
        didSet { UserDefaults.standard.set(watchedApp, forKey: "awake.app"); reevaluate() }
    }
    @Published var watchedAppName: String? = UserDefaults.standard.string(forKey: "awake.appName") {
        didSet { UserDefaults.standard.set(watchedAppName, forKey: "awake.appName") }
    }
    @Published var keepDisplayOn: Bool = UserDefaults.standard.object(forKey: "awake.display") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepDisplayOn, forKey: "awake.display"); reevaluate() }
    }
    // State
    @Published private(set) var reasons = Set<KeepAwakeReason>()
    var isHolding: Bool { !reasons.isEmpty }

    // Lid-closed mode
    @Published private(set) var lidModeOn: Bool?          // actual system state (nil = unknown)
    @Published private(set) var lidBusy = false
    /// True when Versace itself turned it on (persisted): only then does quitting offer to turn it back off.
    @Published private(set) var lidOwned: Bool = UserDefaults.standard.bool(forKey: "awake.lidOwned")
    @Published private(set) var lidError: String?

    static let assertionName = "Versace Keep Awake"
    private var systemAssertion: IOPMAssertionID = 0
    private var displayAssertion: IOPMAssertionID = 0
    private var manualWork: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    private let powerOwner = "keepAwake"
    /// Injectable for tests.
    var onACProvider: () -> Bool = { PowerSource.isOnAC() }
    var runningProvider: () -> Set<String> = {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    func start() {
        syncWatchers()
        reevaluate()
        if lidOwned { refreshLidState() }
    }

    /// Release everything (app quit).
    func stop() {
        manualWork?.cancel(); manualWork = nil
        manualEndsAt = nil; manualIndefinite = false
        releaseAssertions()
        removeWatchers()
        reasons = []
    }

    // MARK: Manual

    func startManual(seconds: TimeInterval?) {
        manualWork?.cancel(); manualWork = nil
        manualIndefinite = seconds == nil
        manualEndsAt = seconds.map { Date().addingTimeInterval($0) }
        if let seconds {
            let w = DispatchWorkItem { [weak self] in self?.stopManual() }          // one-shot, no repeating timer
            manualWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
        }
        reevaluate()
    }

    func stopManual() {
        manualWork?.cancel(); manualWork = nil
        manualEndsAt = nil; manualIndefinite = false
        reevaluate()
    }

    var manualActive: Bool { manualIndefinite || manualEndsAt != nil }

    // MARK: Evaluate

    func reevaluate() {
        let r = KeepAwakePlanner.reasons(manualActive: manualActive, whileCharging: whileCharging,
                                         onAC: whileCharging ? onACProvider() : false,
                                         whileAppRunning: whileAppRunning, watchedApp: watchedApp,
                                         running: whileAppRunning ? runningProvider() : [])
        if r != reasons { reasons = r }
        if r.isEmpty { releaseAssertions() } else { holdAssertions() }
    }

    private func holdAssertions() {
        if systemAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        Self.assertionName as CFString, &systemAssertion)
        }
        if keepDisplayOn {
            if displayAssertion == 0 {
                IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            Self.assertionName as CFString, &displayAssertion)
            }
        } else if displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion); displayAssertion = 0
        }
    }

    private func releaseAssertions() {
        if systemAssertion != 0 { IOPMAssertionRelease(systemAssertion); systemAssertion = 0 }
        if displayAssertion != 0 { IOPMAssertionRelease(displayAssertion); displayAssertion = 0 }
    }

    // MARK: Event sources (only while a trigger that needs them is enabled)

    private func syncWatchers() {
        if whileAppRunning {
            if observers.isEmpty {
                let nc = NSWorkspace.shared.notificationCenter
                for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                    observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.reevaluate() })
                }
            }
        } else { removeAppObservers() }
        if whileCharging { PowerSourceMonitor.shared.listen(powerOwner) { [weak self] in self?.reevaluate() } }
        else { PowerSourceMonitor.shared.stopListening(powerOwner) }
    }

    private func removeAppObservers() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }

    private func removeWatchers() {
        removeAppObservers()
        PowerSourceMonitor.shared.stopListening(powerOwner)
    }

    // MARK: Lid-closed mode

    func refreshLidState() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let v = PowerSettings.readSleepDisabled()
            DispatchQueue.main.async { self?.lidModeOn = v }
        }
    }

    func setLidMode(_ on: Bool, completion: (() -> Void)? = nil) {
        guard !lidBusy else { completion?(); return }
        lidBusy = true; lidError = nil
        PowerSettings.runPrivileged(on ? PowerSettings.enableScript : PowerSettings.disableScript) { [weak self] result in
            guard let self else { return }
            self.lidBusy = false
            switch result {
            case .failure(let e): self.lidError = e.localizedDescription
            case .success: self.lidOwned = on; UserDefaults.standard.set(on, forKey: "awake.lidOwned")
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let v = PowerSettings.readSleepDisabled()          // trust the system, not our own assumption
                DispatchQueue.main.async { self?.lidModeOn = v; completion?() }
            }
        }
    }
}
