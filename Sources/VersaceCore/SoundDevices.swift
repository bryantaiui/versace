import AudioToolbox
import CoreAudio
import Foundation

struct AudioDeviceInfo: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transportType: UInt32
    let hasOutput: Bool
    let hasInput: Bool

    var isBuiltIn: Bool { transportType == kAudioDeviceTransportTypeBuiltIn }
    var isHeadphoneLike: Bool { AudioDeviceLogic.isHeadphoneLike(transport: transportType, name: name) }

    var symbol: String {
        if isHeadphoneLike {
            let lower = name.lowercased()
            if lower.contains("airpod") { return "airpodspro" }
            return "headphones"
        }
        if isBuiltIn { return hasInput && !hasOutput ? "mic" : "laptopcomputer" }
        if transportType == kAudioDeviceTransportTypeHDMI || transportType == kAudioDeviceTransportTypeDisplayPort {
            return "display"
        }
        return hasOutput ? "hifispeaker" : "mic"
    }
}

/// Pure, testable rules for headphone disconnect detection and mic-mute / volume fallbacks.
enum AudioDeviceLogic {
    static func isHeadphoneLike(transport: UInt32, name: String) -> Bool {
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE {
            return true
        }
        let lower = name.lowercased()
        return lower.contains("headphone") || lower.contains("headset") || lower.contains("airpod")
            || lower.contains("earpod") || lower.contains("buds") || lower.contains("jbl")
    }

    /// True when the default output moved from headphones to the built-in speakers because the headphones went away.
    /// A manual switch (headphones still connected) must not trigger the safeguard.
    static func shouldLowerVolumeOnDisconnect(previous: AudioDeviceInfo?, current: AudioDeviceInfo?,
                                              previousStillPresent: Bool = false) -> Bool {
        guard let previous, let current, previous.id != current.id, !previousStillPresent else { return false }
        return previous.isHeadphoneLike && current.isBuiltIn
    }

    static func isVirtualOrAggregate(_ transport: UInt32) -> Bool {
        transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate
    }

    /// Outputs the quick-switch shortcut cycles through: real hardware only (virtual drivers such as
    /// "Background Music" or "Microsoft Teams Audio" would leave you with silence). Falls back to everything.
    static func cycleCandidates(_ outputs: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        let real = outputs.filter { !isVirtualOrAggregate($0.transportType) }
        return real.count > 1 ? real : outputs
    }

    static func clampedCapVolume(current: Float, cap: Float) -> Float? {
        let safeCap = max(0, min(1, cap))
        return current > safeCap ? safeCap : nil
    }
}

/// Low-level CoreAudio property read/write helpers (read-only/device control; zero polling).
enum CoreAudioHAL {
    static func systemAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func deviceAddress(_ selector: AudioObjectPropertySelector,
                              scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                              element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func defaultDeviceID(isInput: Bool) -> AudioObjectID {
        var addr = systemAddress(isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    @discardableResult
    static func setDefaultDevice(_ id: AudioObjectID, isInput: Bool) -> Bool {
        var addr = systemAddress(isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var val = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &val) == noErr
    }

    static func allDeviceIDs() -> [AudioObjectID] {
        var addr = systemAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    static func stringProperty(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = deviceAddress(selector)
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &cfStr) == noErr,
              let str = cfStr?.takeRetainedValue() else { return nil }
        return str as String
    }

    static func uint32Property(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var addr = deviceAddress(selector, scope: scope)
        guard AudioObjectHasProperty(obj, &addr) else { return nil }
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &val) == noErr else { return nil }
        return val
    }

    static func channelCount(_ obj: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var addr = deviceAddress(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func deviceInfo(_ id: AudioObjectID) -> AudioDeviceInfo? {
        if uint32Property(id, kAudioDevicePropertyIsHidden) == 1 { return nil }
        guard let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
              let name = stringProperty(id, kAudioDevicePropertyDeviceNameCFString) else { return nil }
        // Ignore aggregate mixer taps created by Versace or other audio utilities.
        if name.hasPrefix("Versace Mixer") { return nil }
        let outCh = channelCount(id, scope: kAudioDevicePropertyScopeOutput)
        let inCh = channelCount(id, scope: kAudioDevicePropertyScopeInput)
        guard outCh > 0 || inCh > 0 else { return nil }
        let transport = uint32Property(id, kAudioDevicePropertyTransportType) ?? 0
        return AudioDeviceInfo(id: id, uid: uid, name: name, transportType: transport,
                               hasOutput: outCh > 0, hasInput: inCh > 0)
    }

    static func volume(of id: AudioObjectID, scope: AudioObjectPropertyScope) -> Float? {
        var virtualAddr = deviceAddress(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope)
        if AudioObjectHasProperty(id, &virtualAddr) {
            var v: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(id, &virtualAddr, 0, nil, &size, &v) == noErr { return v }
        }
        for el: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = deviceAddress(kAudioDevicePropertyVolumeScalar, scope: scope, element: el)
            if AudioObjectHasProperty(id, &addr) {
                var v: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr { return v }
            }
        }
        return nil
    }

    @discardableResult
    static func setVolume(_ value: Float, on id: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var v = Float32(max(0, min(1, value)))
        let size = UInt32(MemoryLayout<Float32>.size)
        var virtualAddr = deviceAddress(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope)
        if AudioObjectHasProperty(id, &virtualAddr) {
            var writable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(id, &virtualAddr, &writable) == noErr, writable.boolValue {
                return AudioObjectSetPropertyData(id, &virtualAddr, 0, nil, size, &v) == noErr
            }
        }
        var ok = false
        for el: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = deviceAddress(kAudioDevicePropertyVolumeScalar, scope: scope, element: el)
            var writable: DarwinBoolean = false
            if AudioObjectHasProperty(id, &addr),
               AudioObjectIsPropertySettable(id, &addr, &writable) == noErr, writable.boolValue {
                if AudioObjectSetPropertyData(id, &addr, 0, nil, size, &v) == noErr { ok = true }
            }
        }
        return ok
    }

    static func isMuted(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool? {
        for el: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            var addr = deviceAddress(kAudioDevicePropertyMute, scope: scope, element: el)
            if AudioObjectHasProperty(id, &addr) {
                var m: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &m) == noErr { return m != 0 }
            }
        }
        return nil
    }

    @discardableResult
    static func setMuted(_ muted: Bool, on id: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var m: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var anySet = false
        for el: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = deviceAddress(kAudioDevicePropertyMute, scope: scope, element: el)
            var writable: DarwinBoolean = false
            if AudioObjectHasProperty(id, &addr),
               AudioObjectIsPropertySettable(id, &addr, &writable) == noErr, writable.boolValue {
                if AudioObjectSetPropertyData(id, &addr, 0, nil, size, &m) == noErr { anySet = true }
            }
        }
        return anySet
    }
}

/// Remembers each microphone's volume from before "Mute Mic" zeroed it, keyed by device UID and persisted so a
/// quit/crash/restart while muted can never strand the mic at 0 after unmuting.
final class SavedMicVolumes {
    private let defaults: UserDefaults
    private let key = "sound.savedInputVolumes"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var all: [String: Double] {
        get { (defaults.dictionary(forKey: key) as? [String: Double]) ?? [:] }
        set { if newValue.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(newValue, forKey: key) } }
    }
    func remember(_ volume: Float, uid: String) {
        guard volume > 0.001 else { return }              // never overwrite a real value with the muted 0
        all[uid] = Double(volume)
    }
    func take(uid: String) -> Float? {
        var d = all
        guard let v = d.removeValue(forKey: uid) else { return nil }
        all = d
        return Float(v)
    }
    func has(uid: String) -> Bool { all[uid] != nil }
}

/// Manages output switching, headphone-disconnect volume safety, preferred microphone, and global Mic Mute.
final class AudioDeviceManager: ObservableObject {
    @Published private(set) var outputs: [AudioDeviceInfo] = []
    @Published private(set) var inputs: [AudioDeviceInfo] = []
    @Published private(set) var defaultOutputID: AudioObjectID = 0
    @Published private(set) var defaultInputID: AudioObjectID = 0
    @Published var outputVolume: Float = 0.5
    @Published private(set) var outputMuted: Bool = false
    @Published var micMuted: Bool = UserDefaults.standard.bool(forKey: "sound.micMuted") {
        didSet { UserDefaults.standard.set(micMuted, forKey: "sound.micMuted") }
    }
    @Published private(set) var micMuteWarning: String? = nil
    @Published private(set) var statusBanner: String? = nil

    @Published var preferredInputUID: String = UserDefaults.standard.string(forKey: "sound.preferredInputUID") ?? "" {
        didSet {
            UserDefaults.standard.set(preferredInputUID, forKey: "sound.preferredInputUID")
            applyPreferredInputIfPresent()
        }
    }
    @Published var headphoneSafeguard: Bool = UserDefaults.standard.object(forKey: "sound.headphoneSafeguard") as? Bool ?? true {
        didSet { UserDefaults.standard.set(headphoneSafeguard, forKey: "sound.headphoneSafeguard") }
    }
    @Published var headphoneSafeCap: Float = {
        let v = UserDefaults.standard.object(forKey: "sound.headphoneSafeCap") as? Double ?? 0.25
        return Float(max(0.05, min(0.60, v)))
    }() {
        didSet { UserDefaults.standard.set(Double(headphoneSafeCap), forKey: "sound.headphoneSafeCap") }
    }

    var onDevicesOrRoutingChanged: (() -> Void)?

    private let queue = DispatchQueue(label: "versace.audio.devices", qos: .utility)
    private var previousDefaultOutput: AudioDeviceInfo?
    let savedMicVolumes = SavedMicVolumes()
    /// Fallback if a muted mic has no remembered volume (e.g. data from an older build): a sane working level.
    static let fallbackMicVolume: Float = 0.75
    private var listenersInstalled = false
    private var observedVolumeDevice: AudioObjectID = 0
    private var statusWork: DispatchWorkItem?

    private var devicesListener: AudioObjectPropertyListenerBlock?
    private var defaultOutListener: AudioObjectPropertyListenerBlock?
    private var defaultInListener: AudioObjectPropertyListenerBlock?
    private var outputVolumeListener: AudioObjectPropertyListenerBlock?

    func start() {
        reloadDevices(checkDisconnect: false)
        applyPreferredInputIfPresent()
        if micMuted { applyMicMuteState(true) }
        installListeners()
    }

    func stop() {
        removeOutputVolumeListener()
        let sys = AudioObjectID(kAudioObjectSystemObject)
        if let b = devicesListener {
            var a = CoreAudioHAL.systemAddress(kAudioHardwarePropertyDevices)
            AudioObjectRemovePropertyListenerBlock(sys, &a, queue, b)
            devicesListener = nil
        }
        if let b = defaultOutListener {
            var a = CoreAudioHAL.systemAddress(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(sys, &a, queue, b)
            defaultOutListener = nil
        }
        if let b = defaultInListener {
            var a = CoreAudioHAL.systemAddress(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(sys, &a, queue, b)
            defaultInListener = nil
        }
        listenersInstalled = false
    }

    // MARK: Actions

    func selectOutput(_ id: AudioObjectID) {
        if CoreAudioHAL.setDefaultDevice(id, isInput: false) {
            reloadDevices(checkDisconnect: false)
        }
    }

    func cycleOutput() {
        let candidates = AudioDeviceLogic.cycleCandidates(outputs)
        guard candidates.count > 1 else {
            if let current = candidates.first { setBanner("Output: \(current.name)") }
            return
        }
        let idx = candidates.firstIndex(where: { $0.id == defaultOutputID }) ?? -1
        let next = candidates[(idx + 1) % candidates.count]
        selectOutput(next.id)
        setBanner("Switched output to \(next.name)")
    }

    func selectInput(_ id: AudioObjectID) {
        if CoreAudioHAL.setDefaultDevice(id, isInput: true) {
            reloadDevices(checkDisconnect: false)
        }
    }

    func setOutputVolume(_ v: Float) {
        let clamped = max(0, min(1, v))
        outputVolume = clamped
        guard defaultOutputID != 0 else { return }
        _ = CoreAudioHAL.setVolume(clamped, on: defaultOutputID, scope: kAudioDevicePropertyScopeOutput)
    }

    func toggleOutputMute() {
        guard defaultOutputID != 0 else { return }
        let next = !outputMuted
        if CoreAudioHAL.setMuted(next, on: defaultOutputID, scope: kAudioDevicePropertyScopeOutput) {
            outputMuted = next
        }
    }

    func toggleMicMute() {
        let next = !micMuted
        micMuted = next
        applyMicMuteState(next)
        setBanner(next ? "Microphone muted" : "Microphone unmuted")
    }

    func refresh() {
        reloadDevices(checkDisconnect: false)
    }

    // MARK: Internals

    private func reloadDevices(checkDisconnect: Bool) {
        let all = CoreAudioHAL.allDeviceIDs().compactMap(CoreAudioHAL.deviceInfo)
        let outs = all.filter(\.hasOutput)
        let ins = all.filter(\.hasInput)
        let defOut = CoreAudioHAL.defaultDeviceID(isInput: false)
        let defIn = CoreAudioHAL.defaultDeviceID(isInput: true)

        let prevOut = previousDefaultOutput
        let currOut = outs.first(where: { $0.id == defOut })
        // Bluetooth headphones can vanish from the device list a moment before the default output moves, so a missing
        // current device must not erase what we remember. Only a resolved current device replaces it.
        if let currOut { previousDefaultOutput = currOut }
        let previousStillPresent = prevOut.map { p in outs.contains { $0.uid == p.uid } } ?? false

        if checkDisconnect && headphoneSafeguard,
           AudioDeviceLogic.shouldLowerVolumeOnDisconnect(previous: prevOut, current: currOut,
                                                          previousStillPresent: previousStillPresent),
           let currOut,
           let vol = CoreAudioHAL.volume(of: currOut.id, scope: kAudioDevicePropertyScopeOutput),
           let capped = AudioDeviceLogic.clampedCapVolume(current: vol, cap: headphoneSafeCap) {
            CoreAudioHAL.setVolume(capped, on: currOut.id, scope: kAudioDevicePropertyScopeOutput)
            setBanner("Headphones disconnected — lowered \(currOut.name) to \(Int((capped * 100).rounded()))%")
        }

        let vol = CoreAudioHAL.volume(of: defOut, scope: kAudioDevicePropertyScopeOutput) ?? 0.5
        let muted = CoreAudioHAL.isMuted(defOut, scope: kAudioDevicePropertyScopeOutput) ?? false

        outputs = outs
        inputs = ins
        defaultOutputID = defOut
        defaultInputID = defIn
        outputVolume = vol
        outputMuted = muted

        watchOutputVolume(of: defOut)
        if micMuted { applyMicMuteState(true) }
        onDevicesOrRoutingChanged?()
    }

    private func applyPreferredInputIfPresent() {
        guard !preferredInputUID.isEmpty,
              let target = inputs.first(where: { $0.uid == preferredInputUID }),
              target.id != defaultInputID else { return }
        _ = CoreAudioHAL.setDefaultDevice(target.id, isInput: true)
        defaultInputID = target.id
    }

    private func applyMicMuteState(_ muted: Bool) {
        var unverified: [String] = []
        for dev in inputs {
            let setMute = CoreAudioHAL.setMuted(muted, on: dev.id, scope: kAudioDevicePropertyScopeInput)
            if muted {
                if let cur = CoreAudioHAL.volume(of: dev.id, scope: kAudioDevicePropertyScopeInput), cur > 0 {
                    savedMicVolumes.remember(cur, uid: dev.uid)         // persisted before the volume is zeroed
                    _ = CoreAudioHAL.setVolume(0, on: dev.id, scope: kAudioDevicePropertyScopeInput)
                }
                let confirmedMute = CoreAudioHAL.isMuted(dev.id, scope: kAudioDevicePropertyScopeInput) == true
                let confirmedZero = (CoreAudioHAL.volume(of: dev.id, scope: kAudioDevicePropertyScopeInput) ?? 1) <= 0.001
                if !setMute && !confirmedMute && !confirmedZero {
                    unverified.append(dev.name)
                }
            } else {
                if let saved = savedMicVolumes.take(uid: dev.uid) {
                    _ = CoreAudioHAL.setVolume(saved, on: dev.id, scope: kAudioDevicePropertyScopeInput)
                } else if let cur = CoreAudioHAL.volume(of: dev.id, scope: kAudioDevicePropertyScopeInput), cur <= 0.001 {
                    // Muted by us earlier but nothing remembered: don't leave the mic dead at 0.
                    _ = CoreAudioHAL.setVolume(Self.fallbackMicVolume, on: dev.id, scope: kAudioDevicePropertyScopeInput)
                }
            }
        }
        micMuteWarning = (muted && !unverified.isEmpty)
            ? "Hardware mute unconfirmed for: \(unverified.joined(separator: ", "))"
            : nil
    }

    private func installListeners() {
        guard !listenersInstalled else { return }
        listenersInstalled = true
        let sys = AudioObjectID(kAudioObjectSystemObject)

        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.reloadDevices(checkDisconnect: true)
                self?.applyPreferredInputIfPresent()
            }
        }
        devicesListener = devBlock
        var devAddr = CoreAudioHAL.systemAddress(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(sys, &devAddr, queue, devBlock)

        let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.reloadDevices(checkDisconnect: true) }
        }
        defaultOutListener = outBlock
        var outAddr = CoreAudioHAL.systemAddress(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(sys, &outAddr, queue, outBlock)

        let inBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.reloadDevices(checkDisconnect: false) }
        }
        defaultInListener = inBlock
        var inAddr = CoreAudioHAL.systemAddress(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectAddPropertyListenerBlock(sys, &inAddr, queue, inBlock)
    }

    private func watchOutputVolume(of id: AudioObjectID) {
        guard id != observedVolumeDevice else { return }
        removeOutputVolumeListener()
        guard id != 0 else { return }
        observedVolumeDevice = id
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.defaultOutputID == id else { return }
                if let v = CoreAudioHAL.volume(of: id, scope: kAudioDevicePropertyScopeOutput) { self.outputVolume = v }
                if let m = CoreAudioHAL.isMuted(id, scope: kAudioDevicePropertyScopeOutput) { self.outputMuted = m }
            }
        }
        outputVolumeListener = block
        var addr = CoreAudioHAL.deviceAddress(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                              scope: kAudioDevicePropertyScopeOutput)
        AudioObjectAddPropertyListenerBlock(id, &addr, queue, block)
    }

    private func removeOutputVolumeListener() {
        guard observedVolumeDevice != 0, let b = outputVolumeListener else { return }
        var addr = CoreAudioHAL.deviceAddress(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                              scope: kAudioDevicePropertyScopeOutput)
        AudioObjectRemovePropertyListenerBlock(observedVolumeDevice, &addr, queue, b)
        observedVolumeDevice = 0
        outputVolumeListener = nil
    }

    private func setBanner(_ text: String) {
        statusBanner = text
        statusWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.statusBanner = nil }
        statusWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: w)
    }
}
