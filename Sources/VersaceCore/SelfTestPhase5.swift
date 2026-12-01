import AppKit
import CoreGraphics
import Foundation

extension SelfTest {
    static let phase5Tests: [(String, () -> Void)] = [
        ("testKeepAwakePlannerAndDurations", testKeepAwakePlanner),
        ("testKeepAwakeRealAssertionsViaPmset", testKeepAwakeRealAssertions),
        ("testKeepAwakeTriggersAppAndCharging", testKeepAwakeTriggers),
        ("testLidModeIsSafeAndNeverRunsInTests", testLidModeSafety),
        ("testPowerSourceMatchesSystemAndMonitorLifecycle", testPowerSource),
        ("testBrightnessMathAndBackendChoice", testBrightnessMath),
        ("testBrightnessKeyRoutingAndDecoding", testBrightnessKeys),
        ("testDDCPacketsMatchTheSpec", testDDCPackets),
        ("testGainTableAndXDRPolicy", testGainTableAndXDR),
        ("testXDROverlayConfiguration", testXDROverlayConfiguration),
        ("testBrightnessRealDisplaysReadOnly", testBrightnessRealReadOnly),
        ("testDisplayStoreIsInertUntilStarted", testDisplayInert),
        ("testOptInRealGammaGainRoundTrip", testOptInGamma),
    ]

    // MARK: Keep Awake

    private static func testKeepAwakePlanner() {
        typealias R = KeepAwakeReason
        func p(manual: Bool = false, charging: Bool = false, ac: Bool = false, app: Bool = false, watched: String? = nil, running: Set<String> = []) -> Set<R> {
            KeepAwakePlanner.reasons(manualActive: manual, whileCharging: charging, onAC: ac, whileAppRunning: app, watchedApp: watched, running: running)
        }
        check(p().isEmpty, "nothing enabled → can sleep")
        check(p(manual: true) == [.manual], "manual timer → awake")
        check(p(charging: true, ac: true) == [.charging] && p(charging: true, ac: false).isEmpty, "while charging: only on the adapter")
        check(p(ac: true).isEmpty, "on AC without the 'while charging' option does nothing")
        check(p(app: true, watched: "com.x", running: ["com.x", "com.y"]) == [.appRunning], "while the chosen app is running")
        check(p(app: true, watched: "com.x", running: ["com.y"]).isEmpty, "…and not when it isn't")
        check(p(app: true, watched: nil, running: ["com.x"]).isEmpty && p(app: true, watched: "", running: [""]).isEmpty, "no app chosen → never")
        check(p(app: false, watched: "com.x", running: ["com.x"]).isEmpty, "app trigger off → ignored")
        check(p(manual: true, charging: true, ac: true, app: true, watched: "a", running: ["a"]) == [.manual, .charging, .appRunning], "reasons combine")

        check(KeepAwakePlanner.remainingText(3725) == "1h 2m left" && KeepAwakePlanner.remainingText(90) == "1m left" && KeepAwakePlanner.remainingText(45) == "45s left", "remaining text")
        check(KeepAwakePlanner.remainingText(-5) == "0s left" && KeepAwakePlanner.remainingText(0.2) == "1s left", "never negative; rounds up")
        check(KeepAwakeDuration.all.last?.seconds == nil && KeepAwakeDuration.all.dropLast().allSatisfy { ($0.seconds ?? 0) > 0 }, "durations: timers then 'until stopped'")
        check(Set(KeepAwakeDuration.all.map(\.label)).count == KeepAwakeDuration.all.count, "unique labels")
    }

    /// Lines of `pmset -g assertions` that belong to Versace's keep-awake (ground truth from the OS, not from our own state).
    private static func versaceAssertions() -> [String] {
        (PowerSettings.runTool("/usr/bin/pmset", ["-g", "assertions"]) ?? "")
            .split(whereSeparator: \.isNewline).map(String.init).filter { $0.contains("named: \"\(KeepAwakeManager.assertionName)\"") }
    }

    private static func withAwakeDefaultsRestored(_ body: () -> Void) {
        let keys = ["awake.whileCharging", "awake.whileApp", "awake.app", "awake.appName", "awake.display"]
        let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer { for (k, v) in saved { if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) } } }
        body()
    }

    private static func testKeepAwakeRealAssertions() {
        withAwakeDefaultsRestored {
            check(versaceAssertions().isEmpty, "no stale Versace assertions before the test")
            let m = KeepAwakeManager()
            m.keepDisplayOn = true; m.whileCharging = false; m.whileAppRunning = false
            check(!m.isHolding && versaceAssertions().isEmpty, "a new manager holds nothing")

            m.startManual(seconds: 0.5)
            let held = versaceAssertions()
            check(m.isHolding && m.manualActive && m.manualEndsAt != nil, "timer started")
            check(held.contains { $0.contains("PreventUserIdleSystemSleep") }, "the OS shows a system-sleep assertion: \(held)")
            check(held.contains { $0.contains("PreventUserIdleDisplaySleep") }, "…and a display-sleep assertion")

            _ = waitUntil(timeout: 3) { !m.isHolding }
            check(!m.isHolding && !m.manualActive, "the timer ends by itself (one-shot)")
            check(versaceAssertions().isEmpty, "…and the OS confirms the assertions are gone")

            m.keepDisplayOn = false
            m.startManual(seconds: nil)
            let sysOnly = versaceAssertions()
            check(m.manualIndefinite && m.manualEndsAt == nil, "'until I stop it' has no end time")
            check(sysOnly.contains { $0.contains("PreventUserIdleSystemSleep") } && !sysOnly.contains { $0.contains("PreventUserIdleDisplaySleep") },
                  "display option off → system-sleep assertion only")
            m.keepDisplayOn = true
            check(versaceAssertions().contains { $0.contains("PreventUserIdleDisplaySleep") }, "turning the display option on adds it live")
            m.keepDisplayOn = false
            check(!versaceAssertions().contains { $0.contains("PreventUserIdleDisplaySleep") }, "…and off removes it live")
            m.stopManual()
            check(versaceAssertions().isEmpty && !m.isHolding, "Stop releases everything")

            m.startManual(seconds: 60)
            m.startManual(seconds: nil)                                  // replacing a timer must not leak the old one or double-hold
            check(versaceAssertions().filter { $0.contains("PreventUserIdleSystemSleep") }.count == 1, "re-starting never stacks assertions")
            m.stop()
            check(versaceAssertions().isEmpty && !m.isHolding && !m.manualActive, "stop() (app quit) releases everything")
        }
    }

    private static func testKeepAwakeTriggers() {
        withAwakeDefaultsRestored {
            let m = KeepAwakeManager()
            m.keepDisplayOn = false
            var ac = false
            var running: Set<String> = []
            m.onACProvider = { ac }; m.runningProvider = { running }
            defer { m.stop() }

            m.whileCharging = true
            check(!m.isHolding, "on battery with 'while charging' → can sleep")
            ac = true; m.reevaluate()
            check(m.reasons == [.charging] && versaceAssertions().count == 1, "plugging in holds a real assertion")
            ac = false; m.reevaluate()
            check(!m.isHolding && versaceAssertions().isEmpty, "unplugging releases it")

            m.watchedApp = "com.example.watched"; m.watchedAppName = "Watched"; m.whileAppRunning = true
            check(!m.isHolding, "watched app not running")
            running = ["com.example.watched"]; m.reevaluate()
            check(m.reasons == [.appRunning] && !versaceAssertions().isEmpty, "app started → awake")
            ac = true; m.startManual(seconds: nil)
            check(m.reasons == [.appRunning, .charging, .manual] && versaceAssertions().filter { $0.contains("SystemSleep") }.count == 1, "several reasons share ONE assertion")
            m.stopManual(); ac = false; m.reevaluate()
            check(m.reasons == [.appRunning] && !versaceAssertions().isEmpty, "releasing one reason keeps the others")
            running = []; m.reevaluate()
            check(!m.isHolding && versaceAssertions().isEmpty, "app quit → asleep-able again")

            m.whileCharging = false; m.whileAppRunning = false
            check(!PowerSourceMonitor.shared.isActive, "no power-source listener once the triggers are off")
        }
    }

    // MARK: Lid-closed mode (never executed in tests: it needs an admin password and changes system power settings)

    private static func testLidModeSafety() {
        check(PowerSettings.sleepDisabled(from: "System-wide power settings:\n SleepDisabled\t\t1\n sleep 0") == true, "parses SleepDisabled 1")
        check(PowerSettings.sleepDisabled(from: " SleepDisabled\t\t0\n") == false, "parses SleepDisabled 0")
        check(PowerSettings.sleepDisabled(from: "no such line\n sleep 1") == nil && PowerSettings.sleepDisabled(from: "") == nil, "line absent → nil from the raw parser")
        // macOS omits the line when it is off, so in a real listing "absent" must mean OFF (not unknown, which would grey out the control).
        let offListing = "System-wide power settings:\nCurrently in use:\n standby 1\n sleep 1\n"
        check(PowerSettings.lidModeState(from: offListing) == false, "valid listing without the line → off")
        check(PowerSettings.lidModeState(from: offListing + " SleepDisabled\t\t1\n") == true, "valid listing with 1 → on")
        check(PowerSettings.lidModeState(from: "") == nil && PowerSettings.lidModeState(from: "pmset: command not found") == nil, "not a pmset listing → unknown")
        if let real = PowerSettings.readSleepDisabled() { print("  (this Mac: SleepDisabled = \(real))") } else { check(false, "pmset -g should be readable without privileges") }

        for (name, script) in [("enable", PowerSettings.enableScript), ("disable", PowerSettings.disableScript)] {
            check(script.hasPrefix("do shell script \"/usr/bin/pmset -a disablesleep ") && script.contains("with administrator privileges"), "\(name): fixed pmset command via the macOS admin dialog")
            check(!script.contains("\\(") && !script.contains("sudo") && !script.contains("sudoers") && !script.contains("&") && !script.contains(";") && !script.contains("|"),
                  "\(name): no interpolation, sudo, chaining or background processes")
        }
        check(PowerSettings.enableScript.contains("disablesleep 1") && PowerSettings.disableScript.contains("disablesleep 0"), "enable=1, disable=0")
        check(!KeepAwakeManager().lidBusy && KeepAwakeManager().lidError == nil, "nothing runs on construction")
    }

    // MARK: Power source

    private static func testPowerSource() {
        let batt = PowerSettings.runTool("/usr/bin/pmset", ["-g", "batt"]) ?? ""
        let sysSaysAC = batt.contains("'AC Power'")
        if batt.contains("'AC Power'") || batt.contains("'Battery Power'") {
            check(PowerSource.isOnAC() == sysSaysAC, "isOnAC (\(PowerSource.isOnAC())) agrees with `pmset -g batt` (\(sysSaysAC))")
        } else { print("  SKIP (no power source info)") }

        let mon = PowerSourceMonitor()
        check(!mon.isActive, "no OS notification source until someone listens")
        mon.listen("a") {}; mon.listen("b") {}
        check(mon.isActive, "listening creates the run-loop source")
        mon.stopListening("a")
        check(mon.isActive, "still active while another owner listens")
        mon.stopListening("b")
        check(!mon.isActive, "last owner leaving removes the source (no idle cost)")
    }

    // MARK: Brightness

    private static func testBrightnessMath() {
        check(BrightnessMath.clamp01(-1) == 0 && BrightnessMath.clamp01(2) == 1 && BrightnessMath.clamp01(.nan) == 0 && BrightnessMath.clamp01(0.4) == 0.4, "clamp")
        check(BrightnessMath.ddcValue(fraction: 0.5, max: 100) == 50 && BrightnessMath.ddcValue(fraction: 1, max: 255) == 255 && BrightnessMath.ddcValue(fraction: 2, max: 100) == 100, "fraction → DDC value")
        check(BrightnessMath.fraction(ddc: 25, max: 100) == 0.25 && BrightnessMath.fraction(ddc: 5, max: 0) == 0 && BrightnessMath.fraction(ddc: 500, max: 100) == 1, "DDC value → fraction")
        let floor = Float(BrightnessMath.softwareFloor)
        check(abs(BrightnessMath.softwareFactor(fraction: 0) - floor) < 1e-6 && BrightnessMath.softwareFactor(fraction: 1) == 1, "software dimming never reaches black")
        for f in stride(from: 0.0, through: 1.0, by: 0.1) {
            check(abs(BrightnessMath.fraction(softwareFactor: BrightnessMath.softwareFactor(fraction: f)) - f) < 1e-5, "software factor round-trips at \(f)")
        }
        typealias M = BrightnessMode
        check(BrightnessMath.chooseMode(isBuiltIn: true, displayServicesWorks: true, ddcProbe: nil) == M.builtIn, "built-in → hardware")
        check(BrightnessMath.chooseMode(isBuiltIn: true, displayServicesWorks: false, ddcProbe: nil) == M.software, "built-in without DisplayServices → software")
        check(BrightnessMath.chooseMode(isBuiltIn: false, displayServicesWorks: false, ddcProbe: (60, 100)) == M.ddc, "external that answers DDC → DDC")
        check(BrightnessMath.chooseMode(isBuiltIn: false, displayServicesWorks: false, ddcProbe: nil) == M.software, "external that doesn't answer → software fallback")
        check(BrightnessMath.chooseMode(isBuiltIn: false, displayServicesWorks: true, ddcProbe: (0, 0)) == M.software, "a probe with max 0 is not trusted")
    }

    private static func testDDCPackets() {
        // Checksum = 0x6E ⊕ 0x51 ⊕ every byte of the message (hand-computed from the DDC/CI spec).
        check(DDCPacket.setVCP(0x10, value: 50) == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A], "set brightness 50 → \(DDCPacket.setVCP(0x10, value: 50).map { String($0, radix: 16) })")
        check(DDCPacket.setVCP(0x10, value: 100) == [0x84, 0x03, 0x10, 0x00, 0x64, 0xCC], "set brightness 100")
        check(DDCPacket.setVCP(0x10, value: 0x0123) == [0x84, 0x03, 0x10, 0x01, 0x23, 0x8A], "16-bit values are big-endian")
        check(DDCPacket.getVCP(0x10) == [0x82, 0x01, 0x10, 0xAC], "get brightness request")
        for v: UInt16 in [0, 1, 50, 100, 255] {
            let p = DDCPacket.setVCP(0x10, value: v)
            check(DDCPacket.checksum(Array(p.dropLast())) == p.last, "checksum self-consistent for \(v)")
        }
        let ok: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0x00]
        check(DDCPacket.parseReply(ok, code: 0x10)?.current == 50 && DDCPacket.parseReply(ok, code: 0x10)?.max == 100, "parses a good reply")
        var bad = ok; bad[3] = 0x01
        check(DDCPacket.parseReply(bad, code: 0x10) == nil, "non-zero result code → unsupported")
        check(DDCPacket.parseReply(ok, code: 0x12) == nil, "reply for a different control → ignored")
        var notReply = ok; notReply[2] = 0x03
        check(DDCPacket.parseReply(notReply, code: 0x10) == nil, "wrong opcode → rejected")
        check(DDCPacket.parseReply([UInt8](repeating: 0, count: 11), code: 0x10) == nil, "all-zero (no answer) → rejected")
        check(DDCPacket.parseReply(Array(ok.prefix(6)), code: 0x10) == nil, "short reply → rejected")
        var over = ok; over[8] = 0x03
        check(DDCPacket.parseReply(over, code: 0x10) == nil, "current > max → rejected")
    }

    // MARK: Extra XDR

    private static func testGainTableAndXDR() {
        let t = SoftwareDimming.rampTable(gain: 1.6)
        check(t.count == 256 && t.first == 0 && abs(t.last! - 1.6) < 1e-6, "ramp runs 0 → gain")
        check(zip(t, t.dropFirst()).allSatisfy { $0 < $1 }, "ramp is strictly increasing")
        check(SoftwareDimming.rampTable(gain: 1).last == 1 && SoftwareDimming.rampTable(gain: 1, count: 1) == [0], "identity ramp / degenerate size")

        check(XDRMath.gain(amount: 0, potentialHeadroom: 16) == 1 && abs(XDRMath.gain(amount: 1, potentialHeadroom: 16) - 1.6) < 1e-6, "slider 0…1 → gain 1.0…1.6")
        check(abs(XDRMath.gain(amount: 0.5, potentialHeadroom: 16) - 1.3) < 1e-6, "halfway = +30%")
        check(XDRMath.gain(amount: 9, potentialHeadroom: 16) <= 1.6 && XDRMath.gain(amount: -3, potentialHeadroom: 16) == 1 && XDRMath.gain(amount: .nan, potentialHeadroom: 16) == 1, "out-of-range input is clamped")
        check(XDRMath.gain(amount: 1, potentialHeadroom: 1.2) <= 1.2 && XDRMath.gain(amount: 1, potentialHeadroom: 1) == 1, "never asks for more than the display can do")

        typealias S = ProcessInfo.ThermalState
        func d(_ en: Bool = true, sup: Bool = true, th: S = .nominal, low: Bool = false, ac: Bool = true, only: Bool = true) -> (run: Bool, pausedReason: String?) {
            XDRPolicy.decision(enabled: en, supported: sup, thermal: th, lowPower: low, onlyWhenCharging: only, onAC: ac)
        }
        check(d().run && d().pausedReason == nil, "all clear → runs")
        check(!d(false).run && d(false).pausedReason == nil && !d(sup: false).run && d(sup: false).pausedReason == nil, "off / unsupported → quiet no-op")
        check(!d(th: .serious).run && d(th: .serious).pausedReason?.contains("hot") == true, "hot Mac → pauses and says why")
        check(!d(th: .critical).run && d(th: .fair).run, "critical pauses; fair is fine")
        check(!d(low: true).run && d(low: true).pausedReason?.contains("Low Power") == true, "Low Power Mode → pauses")
        check(!d(ac: false).run && d(ac: false).pausedReason?.contains("battery") == true, "on battery with 'only when charging' → pauses")
        check(d(ac: false, only: false).run, "…unless that option is off")
    }

    private static func testXDROverlayConfiguration() {
        guard let screen = XDRBoostController.builtInScreen() ?? NSScreen.main else { print("  SKIP (no screen)"); return }
        let c = XDRBoostController()
        guard let (w, layer) = c.makeOverlay(on: screen) else { print("  SKIP (no Metal)"); return }
        defer { w.orderOut(nil) }
        check(w.isOpaque, "overlay is OPAQUE (a transparent window never puts the panel into extended range: verified on hardware)")
        check(w.ignoresMouseEvents && !w.hasShadow, "click-through, no shadow")
        check(w.level == .screenSaver, "above everything")
        check(w.collectionBehavior == [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary], "on every Space")
        check(w.frame.size == CGSize(width: 1, height: 1) && w.frame.origin == screen.frame.origin, "one point, in the corner")
        check(layer.wantsExtendedDynamicRangeContent && layer.pixelFormat == .rgba16Float && layer.isOpaque, "EDR float16 opaque layer")
        check(layer.compositingFilter == nil, "no blend filter (blending needs transparency, which defeats EDR)")
        check(!w.isVisible && c.window == nil && !c.active, "building the overlay shows nothing and starts nothing")
    }

    // MARK: Real displays (read-only)

    private static func testBrightnessRealReadOnly() {
        let suite = "versace.selftest.bright.\(UUID().uuidString)"; let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let m = BrightnessManager(defaults: d)
        m.refresh()
        _ = waitUntil(timeout: 6) { !m.probing && !m.displays.isEmpty }
        check(!m.displays.isEmpty, "at least one display is detected")
        for e in m.displays {
            check((0...1).contains(e.value), "\(e.name): value in range (\(e.value))")
            if e.isBuiltIn && DisplayServicesAPI.isAvailable {
                check(e.mode == .builtIn, "built-in uses hardware brightness (\(e.mode.rawValue))")
                check(DisplayServicesAPI.brightness(e.id) != nil, "DisplayServices reads the built-in brightness")
            }
            if !e.isBuiltIn { print("  (external '\(e.name)': \(e.mode.rawValue))") }
            check(e.mode != .ddc || e.ddcMax > 0, "a DDC display has a valid range")
        }
        check(m.displays.filter(\.isBuiltIn).count <= 1, "at most one built-in display")
        // Opening the tab again must not talk to the monitors: cached modes are reused, no new probe starts.
        let modes = m.displays.map { "\($0.id):\($0.mode.rawValue)" }
        m.refresh(reprobe: false)
        check(!m.probing, "a cached refresh starts no DDC probe")
        check(m.displays.map { "\($0.id):\($0.mode.rawValue)" } == modes, "cached refresh keeps each display's backend")
        m.shutdown()
    }

    private static func testDisplayInert() {
        let before = versaceAssertions().count
        let s = DisplayStore()
        _ = AppState(grades: .makeEphemeral())
        check(versaceAssertions().count == before && !s.keepAwake.isHolding, "no sleep assertions before start")
        check(s.xdr.window == nil && !s.xdr.active && s.xdr.appliedGain == 1, "no overlay, no gain before start")
        check(s.brightness.displays.isEmpty, "no display enumeration before start")
        check(!s.keys.isTapActive && !s.keys.isClickMonitoring, "no brightness tap or click monitor before start")
    }

    private static func testBrightnessKeys() {
        // Aux brightness key decoding (NX_SUBTYPE_AUX_CONTROL_BUTTONS = 8; up = 2, down = 3; 0x0A = down, 0x0B = up).
        let downPress = BrightnessKeyLogic.decodeAuxKey(subtype: 8, data1: (3 << 16) | (0x0A << 8))
        let downRelease = BrightnessKeyLogic.decodeAuxKey(subtype: 8, data1: (3 << 16) | (0x0B << 8))
        let upPress = BrightnessKeyLogic.decodeAuxKey(subtype: 8, data1: (2 << 16) | (0x0A << 8))
        let volPress = BrightnessKeyLogic.decodeAuxKey(subtype: 8, data1: (0 << 16) | (0x0A << 8))
        check(downPress?.action == .down && downPress?.isDown == true, "decodes F1 down")
        check(downRelease?.action == .down && downRelease?.isDown == false, "decodes F1 release")
        check(upPress?.action == .up && upPress?.isDown == true, "decodes F2 down")
        check(volPress == nil && BrightnessKeyLogic.decodeAuxKey(subtype: 7, data1: (2 << 16) | (0x0A << 8)) == nil, "ignores non-brightness keys")
        check(abs(BrightnessKeyLogic.stepDelta(for: .up, fine: false) - 1.0 / 16.0) < 1e-9, "normal step = 1/16")
        check(abs(BrightnessKeyLogic.stepDelta(for: .down, fine: true) + 1.0 / 64.0) < 1e-9, "fine step = -1/64")

        // Target routing between built-in MacBook and second monitor.
        let builtIn = DisplayEntry(id: 1, name: "Built-in", isBuiltIn: true, mode: .builtIn, value: 0.5)
        let ext = DisplayEntry(id: 2, name: "External", isBuiltIn: false, mode: .ddc, value: 0.7)
        let screens: [(id: CGDirectDisplayID, frame: CGRect)] = [
            (1, CGRect(x: 0, y: 0, width: 1512, height: 982)),
            (2, CGRect(x: 1512, y: 0, width: 1920, height: 1080)),
        ]
        let onMac = CGPoint(x: 500, y: 500)
        let onExt = CGPoint(x: 2000, y: 500)

        check(BrightnessKeyLogic.resolveTarget(displays: [builtIn], screens: [screens[0]], followMode: .clicked,
                                               lastClickedDisplayID: 1, mouseLocation: onMac, mainScreenID: 1) == .passThroughToMacOS,
              "single display always passes through to macOS")
        check(BrightnessKeyLogic.resolveTarget(displays: [builtIn, ext], screens: screens, followMode: .clicked,
                                               lastClickedDisplayID: 2, mouseLocation: onMac, mainScreenID: 1) == .external(2),
              "clicked-screen mode keeps targeting monitor 2 even if cursor drifts")
        check(BrightnessKeyLogic.resolveTarget(displays: [builtIn, ext], screens: screens, followMode: .clicked,
                                               lastClickedDisplayID: 1, mouseLocation: onExt, mainScreenID: 2) == .passThroughToMacOS,
              "clicked on MacBook → passes through to MacBook only")
        check(BrightnessKeyLogic.resolveTarget(displays: [builtIn, ext], screens: screens, followMode: .clicked,
                                               lastClickedDisplayID: 99, mouseLocation: onExt, mainScreenID: 1) == .external(2),
              "disconnected lastClicked ID falls back to cursor screen")
        check(BrightnessKeyLogic.resolveTarget(displays: [builtIn, ext], screens: screens, followMode: .cursor,
                                               lastClickedDisplayID: 1, mouseLocation: onExt, mainScreenID: 1) == .external(2),
              "cursor mode follows mouse to external monitor")
        check(BrightnessKeyLogic.resolveTarget(displays: [builtIn, ext], screens: screens, followMode: .cursor,
                                               lastClickedDisplayID: 2, mouseLocation: onMac, mainScreenID: 2) == .passThroughToMacOS,
              "cursor mode follows mouse back to MacBook")
    }

    /// Opt-in (flickers your screen for a moment): VERSACE_SELFTEST_DISPLAY=1
    private static func testOptInGamma() {
        guard ProcessInfo.processInfo.environment["VERSACE_SELFTEST_DISPLAY"] != nil else { print("  SKIP (set VERSACE_SELFTEST_DISPLAY=1 to run)"); return }
        guard let main = XDRBoostController.builtInScreen() ?? NSScreen.main, let id = XDRBoostController.displayID(main) else { return }
        SoftwareDimming.apply(id, factor: 0.9)
        check(abs(SoftwareDimming.currentFactor(id) - 0.9) < 0.01, "software dimming is applied and readable")
        SoftwareDimming.apply(id, factor: 1)
        check(abs(SoftwareDimming.currentFactor(id) - 1) < 0.001, "…and restored")
        check(SoftwareDimming.applyGain(id, gain: 1) && abs(SoftwareDimming.currentTableMax(id) - 1) < 0.001, "identity table restored")
        CGDisplayRestoreColorSyncSettings()
    }
}
