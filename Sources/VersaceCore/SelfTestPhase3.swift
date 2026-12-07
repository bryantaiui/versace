import CoreAudio
import Foundation

extension SelfTest {
    static let phase3Tests: [(String, () -> Void)] = [
        ("testMixerNeedsTapAndSoftLimiter", testMixerNeedsTapAndSoftLimiter),
        ("testAudioHeadphoneDisconnectLogic", testAudioHeadphoneDisconnectLogic),
        ("testMonitorMathAndSMCDecoders", testMonitorMathAndSMCDecoders),
        ("testMonitorVisibilityGateAndHardwareRead", testMonitorVisibilityGateAndHardwareRead),
        ("testMixerTapLifecycleCreatesOnlyWhenNeededAndTearsDown", testMixerTapLifecycle),
        ("testMixerRoutingChangeAndFailureHandling", testMixerRoutingAndFailure),
        ("testHeadphoneSafeguardIgnoresManualSwitchAndCyclingSkipsVirtual", testHeadphoneAndCycling),
        ("testSavedMicVolumesSurviveRestart", testSavedMicVolumes),
        ("testSMCDiscoversRealSensors", testSMCDiscoversRealSensors),
        ("testMixerMonitoringGatesOnVisibilityAndRules", testMixerMonitoringGatesOnVisibilityAndRules),
    ]

    private static func testMixerNeedsTapAndSoftLimiter() {
        check(!MixerLogic.needsTap(volume: 1.0, muted: false, outputUID: nil), "100% unmuted default must NOT create a tap")
        check(!MixerLogic.needsTap(volume: 1.002, muted: false, outputUID: ""), "within deadzone must NOT create a tap")
        check(MixerLogic.needsTap(volume: 0.75, muted: false, outputUID: nil), "reduced volume needs tap")
        check(MixerLogic.needsTap(volume: 1.50, muted: false, outputUID: nil), "boosted volume needs tap")
        check(MixerLogic.needsTap(volume: 1.0, muted: true, outputUID: nil), "muted app needs tap")
        check(MixerLogic.needsTap(volume: 1.0, muted: false, outputUID: "BuiltInSpeakerDevice"), "custom output route needs tap")

        check(abs(MixerLogic.softLimit(0.5) - 0.5) < 1e-6, "linear region unchanged")
        check(abs(MixerLogic.softLimit(-0.85) - (-0.85)) < 1e-6, "threshold boundary exact")
        let boosted = MixerLogic.softLimit(1.8)
        check(boosted > 0.85 && boosted < 1.0, "boosted positive sample soft-limited below 1.0 (got \(boosted))")
        let negBoosted = MixerLogic.softLimit(-1.8)
        check(negBoosted < -0.85 && negBoosted > -1.0, "boosted negative sample soft-limited above -1.0")
    }

    private static func testAudioHeadphoneDisconnectLogic() {
        let airpods = AudioDeviceInfo(id: 10, uid: "ap", name: "AirPods Pro",
                                      transportType: kAudioDeviceTransportTypeBluetooth, hasOutput: true, hasInput: true)
        let jbl = AudioDeviceInfo(id: 11, uid: "jbl", name: "JBL 4S",
                                  transportType: kAudioDeviceTransportTypeBluetoothLE, hasOutput: true, hasInput: true)
        let speakers = AudioDeviceInfo(id: 12, uid: "spk", name: "MacBook Pro Speakers",
                                       transportType: kAudioDeviceTransportTypeBuiltIn, hasOutput: true, hasInput: false)
        let acer = AudioDeviceInfo(id: 13, uid: "hdmi", name: "Acer KG271 B",
                                   transportType: kAudioDeviceTransportTypeHDMI, hasOutput: true, hasInput: false)

        check(airpods.isHeadphoneLike && jbl.isHeadphoneLike, "AirPods and JBL recognized as headphones")
        check(!speakers.isHeadphoneLike && !acer.isHeadphoneLike, "Built-in speakers and HDMI monitor are not headphones")
        check(AudioDeviceLogic.shouldLowerVolumeOnDisconnect(previous: airpods, current: speakers),
              "disconnecting AirPods to built-in speakers triggers safeguard")
        check(!AudioDeviceLogic.shouldLowerVolumeOnDisconnect(previous: speakers, current: airpods),
              "connecting AirPods must not trigger disconnect safeguard")
        check(!AudioDeviceLogic.shouldLowerVolumeOnDisconnect(previous: airpods, current: airpods),
              "same device must not trigger safeguard")
        check(AudioDeviceLogic.clampedCapVolume(current: 0.70, cap: 0.25) == 0.25, "volume above cap lowers to cap")
        check(AudioDeviceLogic.clampedCapVolume(current: 0.15, cap: 0.25) == nil, "volume already below cap stays untouched")
    }

    private static func testMonitorMathAndSMCDecoders() {
        let code = MonitorMath.fourCC("Tp09")
        check(MonitorMath.fourCCString(code) == "Tp09", "FourCC round-trip failed")

        let tempF: Float = 54.25
        let leBytes = withUnsafeBytes(of: tempF.bitPattern) { Array($0) }
        check(abs((MonitorMath.decodeTemperature(dataType: "flt ", bytes: leBytes) ?? 0) - 54.25) < 0.001,
              "flt SMC temperature decode failed")

        // sp78: 48.5 °C = 0x3080
        check(abs((MonitorMath.decodeTemperature(dataType: "sp78", bytes: [0x30, 0x80]) ?? 0) - 48.5) < 0.001,
              "sp78 SMC temperature decode failed")

        let cpu = MonitorMath.cpuPercentages(userDelta: 25, sysDelta: 15, niceDelta: 0, idleDelta: 60)
        check(abs(cpu.total - 40.0) < 0.001 && abs(cpu.user - 25.0) < 0.001 && abs(cpu.system - 15.0) < 0.001,
              "CPU delta percentage math failed")
        check(abs((MonitorMath.batteryHealthPercent(rawMax: 4784, design: 6075) ?? 0) - 78.74897) < 0.01,
              "battery health calculation failed")
        check(abs(MonitorMath.signedWatts(voltageMV: 12000, amperageMA: -1500) - (-18.0)) < 0.001,
              "wattage math failed")
        check(MonitorMath.memoryPressureText(1) == "Normal"
              && MonitorMath.memoryPressureText(2) == "Warning"
              && MonitorMath.memoryPressureText(4) == "Critical", "pressure labels")
    }

    private static func testMonitorVisibilityGateAndHardwareRead() {
        let mon = SystemMonitorStore()
        check(!mon.isSampling, "Monitor must start paused")
        mon.setVisible(true)
        check(mon.isSampling, "Monitor starts sampling when visible")
        _ = waitUntil(timeout: 2.0) { mon.snapshot.sampledAt != nil && mon.snapshot.memTotalGB > 0 }
        check(mon.snapshot.memTotalGB > 1.0, "expected real physical memory > 1 GB")
        mon.setVisible(false)
        check(!mon.isSampling, "Monitor stops sampling immediately when hidden")
    }

    // MARK: Fixes verified in the Phase 3 audit

    private final class FakeTap: TapSessionProtocol {
        let processObjectID: AudioObjectID
        let outputUID: String
        private(set) var gain: Float
        private(set) var stopped = false
        init(_ obj: AudioObjectID, _ uid: String, _ gain: Float) { processObjectID = obj; outputUID = uid; self.gain = gain }
        func setGain(_ g: Float) { gain = g }
        func stop() { stopped = true }
    }

    private static func entry(_ id: String, _ obj: AudioObjectID, volume: Double = 1, muted: Bool = false, out: String? = nil) -> AudioAppEntry {
        AudioAppEntry(id: id, pid: pid_t(obj), processObjectID: obj, name: id, icon: nil, isRunningAudio: true,
                      volume: volume, muted: muted, outputUID: out)
    }

    /// A mixer wired to fake taps and a throwaway UserDefaults suite, so nothing touches real audio or real settings.
    private final class TapLog { var list: [FakeTap] = [] }

    private static func fakeMixer(_ log: TapLog) -> (AppVolumeMixer, UserDefaults, String) {
        let suite = "versace.selftest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let mixer = AppVolumeMixer(devices: AudioDeviceManager(), defaults: defaults)
        mixer.defaultOutputUID = { "default-A" }
        mixer.sessionFactory = { obj, uid, gain in
            let t = FakeTap(obj, uid, gain); log.list.append(t); return t
        }
        return (mixer, defaults, suite)
    }

    private static func testMixerTapLifecycle() {
        let log = TapLog()
        var taps: [FakeTap] { log.list }
        let (mixer, defaults, suite) = fakeMixer(log)
        defer { defaults.removePersistentDomain(forName: suite) }

        // Only apps that diverge from 100% get a tap; untouched apps cost nothing.
        mixer.injectAppsForTesting([entry("plain", 1), entry("quiet", 2, volume: 0.5), entry("muted", 3, muted: true)])
        check(mixer.liveTapIDs == ["quiet", "muted"], "taps only for diverging apps, got \(mixer.liveTapIDs)")
        check(taps.count == 2 && mixer.activeTapCount == 2, "exactly 2 taps created")

        // Back to 100% → that tap is destroyed immediately and its rule is forgotten.
        mixer.setVolume(1.0, for: "quiet")
        check(mixer.liveTapIDs == ["muted"], "returning to 100% tears the tap down, got \(mixer.liveTapIDs)")
        check(taps.first(where: { $0.processObjectID == 2 })?.stopped == true, "torn-down tap was actually stopped")

        // Boost creates a tap; changing the level reuses it rather than building a new one.
        mixer.setVolume(1.5, for: "plain")
        check(mixer.liveTapIDs == ["plain", "muted"], "boost creates a tap")
        let created = taps.count
        mixer.setVolume(1.2, for: "plain")
        check(taps.count == created, "adjusting volume must reuse the existing tap")
        check(taps.last(where: { $0.processObjectID == 1 })?.gain == 1.2, "gain updated live on the same tap")
        mixer.setVolume(9, for: "plain")
        check(mixer.apps.first(where: { $0.id == "plain" })?.volume == 2.0, "volume is clamped to 200%")
        mixer.setVolume(-3, for: "plain")
        check(mixer.apps.first(where: { $0.id == "plain" })?.volume == 0.0, "volume is clamped to 0%")
        mixer.setVolume(1.2, for: "plain")

        // Unmuting an otherwise-default app removes its tap.
        mixer.toggleMute(for: "muted")
        check(mixer.liveTapIDs == ["plain"], "unmuting at 100% tears the tap down")

        // Custom routing alone needs a tap, and re-routing rebuilds it on the new device.
        mixer.setVolume(1.0, for: "plain")
        check(mixer.liveTapIDs.isEmpty, "back to default everything: zero taps")
        mixer.setOutputUID("route-1", for: "plain")
        check(mixer.liveTapIDs == ["plain"] && taps.last?.outputUID == "route-1", "per-app output route creates a tap on that device")
        mixer.setOutputUID("route-2", for: "plain")
        check(taps.last?.outputUID == "route-2" && taps.filter { !$0.stopped }.count == 1, "re-routing replaces the tap (old one stopped)")

        // Reset-all and stop() leave nothing running and nothing persisted.
        mixer.setVolume(0.3, for: "quiet2")
        mixer.resetAll()
        check(mixer.liveTapIDs.isEmpty && mixer.activeTapCount == 0, "resetAll destroys every tap")
        check(taps.allSatisfy { $0.stopped }, "every tap ever created has been stopped")
        check(defaults.data(forKey: "sound.mixerRules") == nil, "no rules persisted once everything is back to default")

        mixer.injectAppsForTesting([entry("a", 7, volume: 0.4), entry("b", 8, muted: true)])
        mixer.stop()
        check(mixer.liveTapIDs.isEmpty && taps.allSatisfy { $0.stopped }, "stop() (app quit) destroys all taps")

        // An app that quits loses its tap even though its rule remains.
        log.list.removeAll()
        let (m2, d2, s2) = fakeMixer(log)
        defer { d2.removePersistentDomain(forName: s2) }
        m2.injectAppsForTesting([entry("gone", 9, volume: 0.5), entry("stays", 10, volume: 0.5)])
        m2.injectAppsForTesting([entry("stays", 10, volume: 0.5)])
        check(m2.liveTapIDs == ["stays"] && taps.first(where: { $0.processObjectID == 9 })?.stopped == true, "tap of an app that exited is destroyed")
    }

    private static func testMixerRoutingAndFailure() {
        let log = TapLog()
        var taps: [FakeTap] { log.list }
        let (mixer, defaults, suite) = fakeMixer(log)
        defer { defaults.removePersistentDomain(forName: suite) }

        // A tap following the default output must be rebuilt when the default output changes (e.g. AirPods connect).
        mixer.injectAppsForTesting([entry("music", 1, volume: 0.5)])
        check(taps.last?.outputUID == "default-A", "tap renders to the current default output")
        mixer.defaultOutputUID = { "default-B" }
        mixer.reconcileOnRoutingChange()
        check(taps.count == 2 && taps[0].stopped && taps[1].outputUID == "default-B" && !taps[1].stopped,
              "default-output change rebuilds the tap on the new device")

        // A pinned route must NOT move when the default changes.
        mixer.setOutputUID("pinned", for: "music")
        let before = taps.count
        mixer.defaultOutputUID = { "default-C" }
        mixer.reconcileOnRoutingChange()
        check(taps.count == before && taps.last?.outputUID == "pinned" && taps.last?.stopped == false, "pinned route is unaffected by default changes")

        // Tap creation failing (e.g. permission denied) must not crash, must surface a message, and must leave no ghost sessions.
        let (bad, d2, s2) = fakeMixer(log)
        defer { d2.removePersistentDomain(forName: s2) }
        bad.sessionFactory = { _, _, _ in nil }
        bad.injectAppsForTesting([entry("x", 5, volume: 0.5)])
        check(bad.liveTapIDs.isEmpty && bad.tapError != nil, "failed tap creation reports an error and holds no session")
        check(bad.tapError?.contains("System Audio Recording") == true, "error tells the user which permission to grant")
    }

    private static func testHeadphoneAndCycling() {
        let airpods = AudioDeviceInfo(id: 10, uid: "ap", name: "AirPods Pro", transportType: kAudioDeviceTransportTypeBluetooth, hasOutput: true, hasInput: true)
        let speakers = AudioDeviceInfo(id: 12, uid: "spk", name: "MacBook Pro Speakers", transportType: kAudioDeviceTransportTypeBuiltIn, hasOutput: true, hasInput: false)
        check(AudioDeviceLogic.shouldLowerVolumeOnDisconnect(previous: airpods, current: speakers, previousStillPresent: false),
              "headphones gone → safeguard")
        check(!AudioDeviceLogic.shouldLowerVolumeOnDisconnect(previous: airpods, current: speakers, previousStillPresent: true),
              "manual switch away from still-connected headphones must NOT lower the volume")

        func dev(_ id: UInt32, _ name: String, _ t: UInt32) -> AudioDeviceInfo {
            AudioDeviceInfo(id: id, uid: "u\(id)", name: name, transportType: t, hasOutput: true, hasInput: false)
        }
        let outs = [dev(1, "MacBook Pro Speakers", kAudioDeviceTransportTypeBuiltIn),
                    dev(2, "Background Music", kAudioDeviceTransportTypeVirtual),
                    dev(3, "Microsoft Teams Audio", kAudioDeviceTransportTypeVirtual),
                    dev(4, "Acer KG271 B", kAudioDeviceTransportTypeHDMI),
                    dev(5, "Some Aggregate", kAudioDeviceTransportTypeAggregate)]
        check(AudioDeviceLogic.cycleCandidates(outs).map(\.name) == ["MacBook Pro Speakers", "Acer KG271 B"],
              "output cycling skips virtual/aggregate devices")
        check(AudioDeviceLogic.cycleCandidates([outs[1], outs[2]]).count == 2, "falls back to all devices if nothing real is available")
    }

    private static func testSavedMicVolumes() {
        let suite = "versace.selftest.mic.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }

        let first = SavedMicVolumes(defaults: d)
        first.remember(0.8, uid: "mic-1")
        first.remember(0.0, uid: "mic-1")                      // the muted 0 must never overwrite the real level
        let afterRestart = SavedMicVolumes(defaults: d)         // simulates quitting and relaunching while muted
        check(afterRestart.has(uid: "mic-1"), "remembered mic volume survives a restart")
        check(afterRestart.take(uid: "mic-1") == 0.8, "unmute after restart restores the original level (not 0)")
        check(afterRestart.take(uid: "mic-1") == nil && !SavedMicVolumes(defaults: d).has(uid: "mic-1"), "restored value is consumed")
        check(afterRestart.take(uid: "never-seen") == nil, "unknown mic has nothing to restore")
    }

    private static func testSMCDiscoversRealSensors() {
        guard let smc = SMCReader() else { print("  SKIP (AppleSMC not available on this machine)"); return }
        check(smc.discoveredKeyCount > 0, "SMC temperature key discovery found nothing (regression: #KEY read)")
        let t = smc.readTemperatures()
        check(t.cpu != nil && (10...125).contains(t.cpu!), "CPU temperature should be a plausible reading, got \(String(describing: t.cpu))")
    }

    private static func testMixerMonitoringGatesOnVisibilityAndRules() {
        let log = TapLog()
        let (mixer, defaults, suite) = fakeMixer(log)
        defer {
            mixer.stop()
            defaults.removePersistentDomain(forName: suite)
        }

        mixer.start()
        check(!mixer.isProcessListenerActive, "mixer stays idle when hidden with no saved rules")

        mixer.setVisible(true)
        check(mixer.isProcessListenerActive, "mixer installs process listener while Sound tab is visible")

        mixer.setVisible(false)
        check(!mixer.isProcessListenerActive, "mixer removes process listener when hidden with no saved rules")

        mixer.injectAppsForTesting([entry("quiet", 2, volume: 0.5)])
        mixer.setVisible(true)
        mixer.setVisible(false)
        check(mixer.isProcessListenerActive, "mixer keeps process listener active while custom rules exist")

        mixer.resetAll()
        check(!mixer.isProcessListenerActive, "clearing all rules detaches process listener while hidden")
    }
}
