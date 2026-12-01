import AppKit

/// Developer check (VERSACE_XDR_DEBUG=1): runs the REAL XDR controller inside the real app run loop and reports what the
/// hardware did. Opaque 1-pixel window; gain read back from the display; always restores everything before exiting.
enum XDRExperiments {
    static func run() {
        guard let screen = XDRBoostController.builtInScreen(), let id = XDRBoostController.displayID(screen) else { print("no built-in screen"); exit(0) }
        func gamma() -> String { String(format: "%.3f", SoftwareDimming.currentTableMax(id)) }
        func head() -> String { String(format: "%.2f", screen.maximumExtendedDynamicRangeColorComponentValue) }
        print("BEFORE      headroom=\(head()) gammaMax=\(gamma()) potential=\(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)")
        if ProcessInfo.processInfo.environment["VERSACE_XDR_DEBUG"] == "gamma" {
            let c = XDRBoostController(); c.onACProvider = { true }; c.enabled = true; c.onlyWhenCharging = false; c.amount = 0
            c.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                print("EDR engaged: headroom=\(head())")
                for g: Float in [1.3, 1.6] {
                    let e1 = CGSetDisplayTransferByFormula(id, 0, g, 1, 0, g, 1, 0, g, 1)
                    var rMin: CGGammaValue = 0, rMax: CGGammaValue = 0, rG: CGGammaValue = 0
                    var gMin: CGGammaValue = 0, gMax: CGGammaValue = 0, gG: CGGammaValue = 0
                    var bMin: CGGammaValue = 0, bMax: CGGammaValue = 0, bG: CGGammaValue = 0
                    let g1 = CGGetDisplayTransferByFormula(id, &rMin, &rMax, &rG, &gMin, &gMax, &gG, &bMin, &bMax, &bG)
                    print("formula max=\(g): set=\(e1.rawValue) get=\(g1.rawValue) readback rMax=\(rMax) gamma=\(rG)")
                }
                // Table API: 256 entries scaled by g
                for g: Float in [1.3, 1.6] {
                    let table = (0..<256).map { CGGammaValue(Float($0) / 255 * g) }
                    let e2 = CGSetDisplayTransferByTable(id, 256, table, table, table)
                    print("table scale=\(g): set=\(e2.rawValue) first/last written=\(table[1])/\(table[255])")
                    var r = [CGGammaValue](repeating: 0, count: 256), gg = r, bb = r; var cnt: UInt32 = 0
                    let e3 = CGGetDisplayTransferByTable(id, 256, &r, &gg, &bb, &cnt)
                    print("   readback: err=\(e3.rawValue) count=\(cnt) last=\(r[Int(max(0, cnt) - 1)])")
                }
                CGDisplayRestoreColorSyncSettings()
                c.enabled = false; c.stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    var samples: [String] = []
                    for _ in 0..<1 { samples.append(head()) }
                    print("8s after removal: headroom=\(samples.joined())"); exit(0)
                }
            }
            return
        }
        let c = XDRBoostController()
        c.onACProvider = { true }
        c.enabled = true; c.onlyWhenCharging = false; c.amount = 1.0
        c.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            print("BOOST ON    active=\(c.active) engaged-headroom=\(head()) gammaMax=\(gamma()) appliedGain=\(c.appliedGain) paused=\(c.pausedReason ?? "-")")
            c.enabled = false
            c.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                let mine = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                    .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == ProcessInfo.processInfo.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 1000 }
                print("AFTER OFF   headroom(property is cached per-process)=\(head()) gammaMax=\(gamma()) overlay windows still on screen: \(mine.count) \(mine.map { ($0[kCGWindowBounds as String] as? [String: Any]).map { "\($0["Width"] ?? "?")x\($0["Height"] ?? "?")@\($0["X"] ?? "?"),\($0["Y"] ?? "?")" } ?? "?" })")
                UserDefaults.standard.set(false, forKey: "display.xdr")
                exit(0)
            }
        }
    }
}
