import AppKit
import AudioToolbox
import Carbon
import CoreAudio
import Foundation
import os

// MARK: - Pure mixer & limiter logic (unit-testable)

enum MixerLogic {
    /// A CoreAudio process tap exists ONLY while an app diverges from 100% unmuted default output.
    static func needsTap(volume: Double, muted: Bool, outputUID: String?) -> Bool {
        if muted { return true }
        if abs(volume - 1.0) > 0.005 { return true }
        if let outputUID, !outputUID.isEmpty { return true }
        return false
    }

    /// Smooth soft limiter for >100% boost: linear up to 0.85, smoothly compressed toward 1.0 above.
    @inline(__always)
    static func softLimit(_ x: Float) -> Float {
        let a = abs(x)
        if a <= 0.85 { return x }
        let compressed = 0.85 + 0.15 * tanhf((a - 0.85) / 0.15)
        return x >= 0 ? compressed : -compressed
    }

    static func effectiveGain(volume: Double, muted: Bool) -> Float {
        muted ? 0 : Float(max(0, min(2.0, volume)))
    }
}

struct AppAudioRule: Codable, Equatable {
    var volume: Double = 1.0   // 0.0 ... 2.0 (1.0 = 100%)
    var muted: Bool = false
    var outputUID: String? = nil

    var needsTap: Bool { MixerLogic.needsTap(volume: volume, muted: muted, outputUID: outputUID) }
}

struct AudioAppEntry: Identifiable, Hashable {
    var id: String             // bundleID or "pid:<pid>"
    var pid: pid_t
    var processObjectID: AudioObjectID
    var name: String
    var icon: NSImage?
    var isRunningAudio: Bool
    var volume: Double
    var muted: Bool
    var outputUID: String?

    var tapActive: Bool { MixerLogic.needsTap(volume: volume, muted: muted, outputUID: outputUID) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.pid == rhs.pid && lhs.processObjectID == rhs.processObjectID
            && lhs.isRunningAudio == rhs.isRunningAudio && lhs.volume == rhs.volume
            && lhs.muted == rhs.muted && lhs.outputUID == rhs.outputUID
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - On-demand CoreAudio Process Tap (macOS 14.2+)

private final class GainBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Float(1.0))
    var value: Float {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

/// What the mixer needs from a tap: lets tests substitute a fake so tap lifecycle can be verified without audio hardware.
protocol TapSessionProtocol: AnyObject {
    var processObjectID: AudioObjectID { get }
    var outputUID: String { get }
    func setGain(_ gain: Float)
    func stop()
}

@available(macOS 14.2, *)
private final class ProcessTapSession: TapSessionProtocol {
    let processObjectID: AudioObjectID
    let outputUID: String
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var ioProc: AudioDeviceIOProcID?
    private let gainBox = GainBox()

    init?(processObjectID: AudioObjectID, outputUID: String, gain: Float) {
        self.processObjectID = processObjectID
        self.outputUID = outputUID
        self.gainBox.value = gain

        let desc = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        desc.name = "Versace Mixer Tap"
        desc.isPrivate = true
        desc.muteBehavior = CATapMuteBehavior.mutedWhenTapped

        var createdTap = AudioObjectID(kAudioObjectUnknown)
        let tapErr = AudioHardwareCreateProcessTap(desc, &createdTap)
        guard tapErr == noErr, createdTap != kAudioObjectUnknown else {
            Diag.log("mixer: AudioHardwareCreateProcessTap failed (\(tapErr))")
            return nil
        }
        self.tapID = createdTap

        let aggregateDict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Versace Mixer \(processObjectID)",
            kAudioAggregateDeviceUIDKey: "local.versace.mixer.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: desc.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]

        var aggID = AudioObjectID(kAudioObjectUnknown)
        let aggErr = AudioHardwareCreateAggregateDevice(aggregateDict as CFDictionary, &aggID)
        guard aggErr == noErr, aggID != kAudioObjectUnknown else {
            Diag.log("mixer: AudioHardwareCreateAggregateDevice failed (\(aggErr))")
            stop()
            return nil
        }
        self.aggregateID = aggID

        let box = gainBox
        var procID: AudioDeviceIOProcID?
        let ioErr = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { _, input, _, output, _ in
            let inBufs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let outBufs = UnsafeMutableAudioBufferListPointer(output)
            let g = box.value
            Self.render(input: inBufs, output: outBufs, gain: g)
        }
        guard ioErr == noErr, let procID else {
            Diag.log("mixer: AudioDeviceCreateIOProcID failed (\(ioErr))")
            stop()
            return nil
        }
        self.ioProc = procID

        let startErr = AudioDeviceStart(aggID, procID)
        if startErr != noErr {
            Diag.log("mixer: AudioDeviceStart failed (\(startErr))")
            stop()
            return nil
        }
    }

    func setGain(_ gain: Float) {
        gainBox.value = gain
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let proc = ioProc {
                AudioDeviceStop(aggregateID, proc)
                AudioDeviceDestroyIOProcID(aggregateID, proc)
                ioProc = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    deinit { stop() }

    private static func render(input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               gain: Float) {
        guard !output.isEmpty else { return }
        if gain <= 0.0001 || input.isEmpty {
            for i in 0..<output.count {
                if let dst = output[i].mData { memset(dst, 0, Int(output[i].mDataByteSize)) }
            }
            return
        }

        let bufCount = min(input.count, output.count)
        for i in 0..<bufCount {
            guard let srcRaw = input[i].mData, let dstRaw = output[i].mData else { continue }
            let byteCount = min(Int(input[i].mDataByteSize), Int(output[i].mDataByteSize))
            let sampleCount = byteCount / MemoryLayout<Float>.size
            let src = srcRaw.assumingMemoryBound(to: Float.self)
            let dst = dstRaw.assumingMemoryBound(to: Float.self)
            if gain <= 1.001 {
                for s in 0..<sampleCount { dst[s] = src[s] * gain }
            } else {
                for s in 0..<sampleCount { dst[s] = MixerLogic.softLimit(src[s] * gain) }
            }
            if Int(output[i].mDataByteSize) > byteCount {
                memset(dstRaw.advanced(by: byteCount), 0, Int(output[i].mDataByteSize) - byteCount)
            }
        }
        for i in bufCount..<output.count {
            if let dst = output[i].mData { memset(dst, 0, Int(output[i].mDataByteSize)) }
        }
    }
}

// MARK: - Per-app Mixer Manager

final class AppVolumeMixer: ObservableObject {
    @Published private(set) var apps: [AudioAppEntry] = []
    @Published private(set) var activeTapCount: Int = 0
    @Published private(set) var tapError: String? = nil

    private static let rulesKey = "sound.mixerRules"
    private var rules: [String: AppAudioRule] = [:]
    private var sessions: [String: TapSessionProtocol] = [:]  // keyed by app ID; only apps that diverge from 100%
    /// Creates a tap. Replaceable in tests.
    var sessionFactory: (AudioObjectID, String, Float) -> TapSessionProtocol? = { obj, uid, gain in
        if #available(macOS 14.2, *) { return ProcessTapSession(processObjectID: obj, outputUID: uid, gain: gain) }
        return nil
    }
    /// UID of the system default output (the route an un-routed tap renders to). Replaceable in tests.
    lazy var defaultOutputUID: () -> String? = { [unowned self] in
        self.devices.outputs.first(where: { $0.id == self.devices.defaultOutputID })?.uid
    }
    private var processListener: AudioObjectPropertyListenerBlock?
    private let queue = DispatchQueue(label: "versace.audio.mixer", qos: .utility)
    private let devices: AudioDeviceManager
    private let defaults: UserDefaults
    private var started = false
    private var isVisible = false
    private var refreshDebounce: DispatchWorkItem?

    var isProcessListenerActive: Bool { processListener != nil }

    init(devices: AudioDeviceManager, defaults: UserDefaults = .standard) {
        self.devices = devices
        self.defaults = defaults
        loadRules()
    }

    func start() {
        started = true
        syncProcessMonitoring(immediateRefresh: true)
    }

    func stop() {
        started = false
        removeProcessListener()
        tearDownAllTaps()
    }

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        syncProcessMonitoring(immediateRefresh: visible)
    }

    private func syncProcessMonitoring(immediateRefresh: Bool) {
        let needed = started && (isVisible || !rules.isEmpty)
        if needed {
            installProcessListener()
            if immediateRefresh { refreshProcesses() }
        } else {
            removeProcessListener()
        }
    }

    func refreshProcesses() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let rawIDs = processObjectIDs()
        var discovered: [AudioAppEntry] = []
        var seen = Set<String>()

        for procObj in rawIDs {
            guard let pid = pidForProcessObject(procObj), pid > 0, pid != myPID else { continue }
            guard let running = NSRunningApplication(processIdentifier: pid),
                  let name = running.localizedName, !name.isEmpty else { continue }
            // Skip background agents with no GUI unless they already have a custom rule or active audio output.
            let isOutputting = isProcessRunningOutput(procObj)
            let appID = running.bundleIdentifier ?? "pid:\(pid)"
            if running.activationPolicy != .regular && !isOutputting && rules[appID] == nil { continue }
            guard seen.insert(appID).inserted else { continue }

            let rule = rules[appID] ?? AppAudioRule()
            discovered.append(AudioAppEntry(
                id: appID,
                pid: pid,
                processObjectID: procObj,
                name: name,
                icon: isVisible ? running.icon : nil,
                isRunningAudio: isOutputting,
                volume: rule.volume,
                muted: rule.muted,
                outputUID: rule.outputUID
            ))
        }

        discovered.sort {
            if $0.tapActive != $1.tapActive { return $0.tapActive && !$1.tapActive }
            if $0.isRunningAudio != $1.isRunningAudio { return $0.isRunningAudio && !$1.isRunningAudio }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        apps = discovered
        reconcileTaps()
    }

    func setVolume(_ volume: Double, for appID: String) {
        var r = rules[appID] ?? AppAudioRule()
        r.volume = max(0, min(2.0, volume))
        updateRule(r, for: appID)
    }

    func toggleMute(for appID: String) {
        var r = rules[appID] ?? AppAudioRule()
        r.muted.toggle()
        updateRule(r, for: appID)
    }

    func setOutputUID(_ uid: String?, for appID: String) {
        var r = rules[appID] ?? AppAudioRule()
        r.outputUID = (uid?.isEmpty == true) ? nil : uid
        updateRule(r, for: appID)
    }

    func resetApp(_ appID: String) {
        rules.removeValue(forKey: appID)
        saveRules()
        if let i = apps.firstIndex(where: { $0.id == appID }) {
            apps[i].volume = 1.0; apps[i].muted = false; apps[i].outputUID = nil
        }
        reconcileTaps()
        syncProcessMonitoring(immediateRefresh: false)
    }

    func resetAll() {
        rules.removeAll()
        saveRules()
        for i in apps.indices {
            apps[i].volume = 1.0; apps[i].muted = false; apps[i].outputUID = nil
        }
        reconcileTaps()
        syncProcessMonitoring(immediateRefresh: false)
    }

    func reconcileOnRoutingChange() {
        reconcileTaps(forceRebuildDefaultRoutes: true)
    }

    /// Test seam: install a fixed app list (instead of scanning CoreAudio) and reconcile taps against it.
    func injectAppsForTesting(_ list: [AudioAppEntry]) {
        apps = list
        for e in list where e.tapActive {
            rules[e.id] = AppAudioRule(volume: e.volume, muted: e.muted, outputUID: e.outputUID)
        }
        reconcileTaps()
    }
    var liveTapIDs: Set<String> { Set(sessions.keys) }

    // MARK: Tap lifecycle

    private func updateRule(_ r: AppAudioRule, for appID: String) {
        if r.needsTap { rules[appID] = r } else { rules.removeValue(forKey: appID) }
        saveRules()
        if let i = apps.firstIndex(where: { $0.id == appID }) {
            apps[i].volume = r.volume; apps[i].muted = r.muted; apps[i].outputUID = r.outputUID
        }
        reconcileTaps()
        syncProcessMonitoring(immediateRefresh: false)
    }

    private func reconcileTaps(forceRebuildDefaultRoutes: Bool = false) {
        if #unavailable(macOS 14.2) {
            tapError = "Per-app mixer requires macOS 14.2 or newer."
            return
        }
        let defaultOutUID = defaultOutputUID()
        let activeByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })

        // Tear down taps that are no longer needed, exited, or whose output UID changed.
        for (id, session) in sessions {
            guard let entry = activeByID[id], entry.tapActive else {
                session.stop()
                sessions.removeValue(forKey: id)
                continue
            }
            let desiredOut = entry.outputUID ?? defaultOutUID ?? ""
            if session.processObjectID != entry.processObjectID
                || (forceRebuildDefaultRoutes && entry.outputUID == nil && session.outputUID != desiredOut)
                || session.outputUID != desiredOut {
                session.stop()
                sessions.removeValue(forKey: id)
            }
        }

        // Start or update taps for entries that need one.
        var lastErr: String? = nil
        for entry in apps where entry.tapActive {
            let targetUID = entry.outputUID ?? defaultOutUID ?? ""
            guard !targetUID.isEmpty else { continue }
            let gain = MixerLogic.effectiveGain(volume: entry.volume, muted: entry.muted)
            if let existing = sessions[entry.id] {
                existing.setGain(gain)
            } else if let created = sessionFactory(entry.processObjectID, targetUID, gain) {
                sessions[entry.id] = created
            } else {
                lastErr = "Grant System Audio Recording permission in System Settings → Privacy & Security to control per-app volume."
            }
        }
        tapError = lastErr
        activeTapCount = sessions.count
    }

    private func tearDownAllTaps() {
        for (_, session) in sessions { session.stop() }
        sessions.removeAll()
        activeTapCount = 0
    }

    // MARK: CoreAudio Process Queries

    private func installProcessListener() {
        guard processListener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshDebounce?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    self?.refreshProcesses()
                }
                self.refreshDebounce = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            }
        }
        processListener = block
        var addr = CoreAudioHAL.systemAddress(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
    }

    private func removeProcessListener() {
        refreshDebounce?.cancel()
        refreshDebounce = nil
        if let b = processListener {
            var addr = CoreAudioHAL.systemAddress(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, b)
            processListener = nil
        }
    }

    private func processObjectIDs() -> [AudioObjectID] {
        var addr = CoreAudioHAL.systemAddress(kAudioHardwarePropertyProcessObjectList)
        guard AudioObjectHasProperty(AudioObjectID(kAudioObjectSystemObject), &addr) else { return [] }
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    private func pidForProcessObject(_ obj: AudioObjectID) -> pid_t? {
        var addr = CoreAudioHAL.deviceAddress(kAudioProcessPropertyPID)
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &pid) == noErr else { return nil }
        return pid
    }

    private func isProcessRunningOutput(_ obj: AudioObjectID) -> Bool {
        if let val = CoreAudioHAL.uint32Property(obj, kAudioProcessPropertyIsRunningOutput) {
            return val != 0
        }
        return CoreAudioHAL.uint32Property(obj, kAudioProcessPropertyIsRunning) == 1
    }

    private func loadRules() {
        guard let d = defaults.data(forKey: Self.rulesKey),
              let decoded = try? JSONDecoder().decode([String: AppAudioRule].self, from: d) else { return }
        rules = decoded
    }

    private func saveRules() {
        if rules.isEmpty { defaults.removeObject(forKey: Self.rulesKey); return }
        if let d = try? JSONEncoder().encode(rules) { defaults.set(d, forKey: Self.rulesKey) }
    }
}

// MARK: - Music.app Auto-Launch Blocker

final class MusicBlocker: ObservableObject {
    static let blockedIDs: Set<String> = ["com.apple.Music", "com.apple.iTunes"]

    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: "sound.musicBlocker") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "sound.musicBlocker")
            if enabled { startObserving() } else { stopObserving() }
        }
    }
    @Published private(set) var blockedCount: Int = 0
    @Published private(set) var allowOnceUntil: Date? = nil

    private var launchObs: NSObjectProtocol?

    func start() {
        if enabled { startObserving() }
    }

    func stop() { stopObserving() }

    func allowNextLaunch() {
        allowOnceUntil = Date().addingTimeInterval(15)
    }

    private func startObserving() {
        guard launchObs == nil else { return }
        launchObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard let self, self.enabled,
                  let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bid = app.bundleIdentifier, Self.blockedIDs.contains(bid) else { return }
            if let until = self.allowOnceUntil, Date() < until {
                self.allowOnceUntil = nil
                return
            }
            if !app.terminate() { app.forceTerminate() }
            self.blockedCount += 1
            Diag.log("sound: blocked launch of \(bid)")
        }
    }

    private func stopObserving() {
        if let o = launchObs { NSWorkspace.shared.notificationCenter.removeObserver(o); launchObs = nil }
    }

    deinit { stopObserving() }
}

// MARK: - Global hotkeys for Sound (via the shared HotkeyCenter)

final class SoundHotkeys {
    private let onCycleOutput: () -> Void
    private let onToggleMicMute: () -> Void

    init(onCycleOutput: @escaping () -> Void, onToggleMicMute: @escaping () -> Void) {
        self.onCycleOutput = onCycleOutput
        self.onToggleMicMute = onToggleMicMute
    }

    func apply(outputShortcutEnabled: Bool, micShortcutEnabled: Bool) {
        unregister()
        // ⌃⌥ (not ⌥⌘): ⌥⌘M is "Minimize All" in most apps, and a global hotkey would take it from all of them.
        let mods = UInt32(controlKey | optionKey)
        if outputShortcutEnabled {
            HotkeyCenter.shared.register(id: HotkeyID.soundCycleOutput, keyCode: kVK_ANSI_O, modifiers: mods, action: onCycleOutput)
        }
        if micShortcutEnabled {
            HotkeyCenter.shared.register(id: HotkeyID.soundMicMute, keyCode: kVK_ANSI_M, modifiers: mods, action: onToggleMicMute)
        }
    }

    func unregister() {
        HotkeyCenter.shared.unregister(ids: [HotkeyID.soundCycleOutput, HotkeyID.soundMicMute])
    }

    deinit { unregister() }
}

// MARK: - Unified SoundStore

final class SoundStore: ObservableObject {
    let devices = AudioDeviceManager()
    lazy var mixer = AppVolumeMixer(devices: devices)
    let musicBlocker = MusicBlocker()

    @Published var outputShortcutEnabled: Bool = UserDefaults.standard.object(forKey: "sound.outputHotkey") as? Bool ?? true {
        didSet { UserDefaults.standard.set(outputShortcutEnabled, forKey: "sound.outputHotkey"); syncHotkeys() }
    }
    @Published var micShortcutEnabled: Bool = UserDefaults.standard.object(forKey: "sound.micHotkey") as? Bool ?? true {
        didSet { UserDefaults.standard.set(micShortcutEnabled, forKey: "sound.micHotkey"); syncHotkeys() }
    }

    private lazy var hotkeys = SoundHotkeys(
        onCycleOutput: { [weak self] in self?.devices.cycleOutput() },
        onToggleMicMute: { [weak self] in self?.devices.toggleMicMute() }
    )

    func start() {
        devices.onDevicesOrRoutingChanged = { [weak self] in
            self?.mixer.reconcileOnRoutingChange()
        }
        devices.start()
        mixer.start()
        musicBlocker.start()
        syncHotkeys()
    }

    func setVisible(_ visible: Bool) {
        mixer.setVisible(visible)
    }

    func stop() {
        hotkeys.unregister()
        musicBlocker.stop()
        mixer.stop()
        devices.stop()
    }

    private func syncHotkeys() {
        hotkeys.apply(outputShortcutEnabled: outputShortcutEnabled, micShortcutEnabled: micShortcutEnabled)
    }
}
