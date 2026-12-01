import AppKit
import Carbon
import Foundation

extension SelfTest {
    static let phase4Tests: [(String, () -> Void)] = [
        ("testHotkeyCenterRoutingAndSignature", testHotkeyCenter),
        ("testPortParserAndKillPolicy", testPortParserAndPolicy),
        ("testPortScannerSeesRealListener", testPortScannerRealListener),
        ("testPortStopTerminatesRealChildProcess", testPortStopRealChild),
        ("testPortStoreIsInertUntilAsked", testPortsInert),
    ]

    // MARK: Hotkeys (Sound only)

    private static func testHotkeyCenter() {
        let c = HotkeyCenter.shared
        let id: UInt32 = 900
        var fired = 0
        let mods = UInt32(controlKey | optionKey | cmdKey | shiftKey)
        let ok = c.register(id: id, keyCode: kVK_F19, modifiers: mods) { fired += 1 }
        check(ok, "registering an unused combination succeeds")
        check(c.registeredIDs.contains(id), "registered ID is tracked")
        c.fire(id: id); c.fire(id: id)
        check(fired == 2, "fire routes to the registered action")
        // Re-registering the same ID replaces its action instead of stacking.
        var other = 0
        _ = c.register(id: id, keyCode: kVK_F19, modifiers: mods) { other += 1 }
        c.fire(id: id)
        check(fired == 2 && other == 1, "re-register replaces the action")
        c.fire(id: 12345)                                           // unknown IDs are ignored
        c.unregister(id: id)
        c.fire(id: id)
        check(other == 1 && !c.registeredIDs.contains(id), "unregistered hotkeys no longer fire")

        check(HotkeyID.soundCycleOutput != HotkeyID.soundMicMute, "the two Sound shortcuts have distinct IDs")
        // Sound's hotkeys now live in the shared center and clean up after themselves.
        let sh = SoundHotkeys(onCycleOutput: {}, onToggleMicMute: {})
        sh.apply(outputShortcutEnabled: false, micShortcutEnabled: false)
        check(!c.registeredIDs.contains(HotkeyID.soundCycleOutput) && !c.registeredIDs.contains(HotkeyID.soundMicMute), "disabled Sound shortcuts register nothing")
    }

    // MARK: Ports

    private static let lsofSample = """
    p100
    cControlCenter
    Ldevuser
    u501
    f7
    n*:5000
    f8
    n*:5000
    f9
    n[::1]:7000
    p200
    cnode
    Ldevuser
    u501
    f20
    n127.0.0.1:3000
    f21
    n[::1]:3000
    f22
    n127.0.0.1:3000->127.0.0.1:55555
    p300
    cpostgres
    Lroot
    u0
    f5
    n*:5432
    p400
    cweird
    u501
    f1
    nnot-a-socket
    f2
    n*:99999
    f3
    n*:0
    """

    private static func testPortParserAndPolicy() {
        let ports = PortParser.parse(lsofSample)
        check(ports.map(\.port) == [3000, 5000, 5432, 7000], "deduped, sorted, malformed/out-of-range/connection lines ignored: \(ports.map(\.port))")
        let node = ports.first { $0.port == 3000 }
        check(node?.pid == 200 && node?.command == "node" && node?.uid == 501 && node?.addresses.count == 2, "fields parsed (IPv4+IPv6 merged)")
        check(node?.isLocalOnly == true && node?.scopeLabel == "localhost only", "loopback-only is labelled")
        let cc = ports.first { $0.port == 5000 }
        check(cc?.isLocalOnly == false && cc?.scopeLabel == "all interfaces" && cc?.addresses == ["*"], "wildcard is 'all interfaces'")
        check(PortParser.parse("").isEmpty && PortParser.parse("garbage\n\n").isEmpty, "empty/garbage output")

        let mine = ListeningPort(pid: 500, command: "node", user: "me", uid: 501, port: 3000, addresses: ["*"])
        func why(_ p: ListeningPort, pid: pid_t = 999) -> String? { PortKillPolicy.refusal(for: p, myUID: 501, myPID: pid) }
        check(why(mine) == nil, "your own process may be stopped")
        check(why(ListeningPort(pid: 1, command: "launchd", user: "root", uid: 0, port: 1, addresses: ["*"])) != nil, "PID 1 is refused")
        check(why(ListeningPort(pid: 0, command: "kernel", user: "root", uid: 0, port: 1, addresses: ["*"])) != nil, "PID 0 is refused")
        check(why(mine, pid: 500) != nil, "Versace refuses to stop itself")
        check(why(ListeningPort(pid: 300, command: "postgres", user: "root", uid: 0, port: 5432, addresses: ["*"]))?.contains("root") == true, "another user's process is refused, naming the owner")
    }

    /// Bind a real listener in THIS process on an ephemeral loopback port.
    private static func openListener() -> (fd: Int32, port: Int)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1"); addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(fd, 4) == 0 else { close(fd); return nil }
        var out = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return (fd, Int(UInt16(bigEndian: out.sin_port)))
    }

    private static func testPortScannerRealListener() {
        guard FileManager.default.isExecutableFile(atPath: PortScanner.lsofPath) else { print("  SKIP (no lsof)"); return }
        guard let l = openListener() else { check(false, "couldn't open a test listener"); return }
        let me = ProcessInfo.processInfo.processIdentifier
        let found = PortScanner.run().first { $0.pid == me && $0.port == l.port }
        check(found != nil, "the real scan finds this process listening on \(l.port)")
        check(found?.isLocalOnly == true && found?.uid == getuid() && !(found?.command.isEmpty ?? true), "scan reports loopback scope, owner and command: \(String(describing: found))")
        check(PortScanner.run(pid: me).allSatisfy { $0.pid == me } && PortScanner.run(pid: me).contains { $0.port == l.port }, "per-PID scan is restricted to that process")
        check(PortStore().refusal(for: found!) != nil, "the app refuses to stop its own listener")
        close(l.fd)
        check(!PortScanner.run().contains { $0.pid == me && $0.port == l.port }, "closed listener disappears from the next scan")
    }

    private static func testPortStopRealChild() {
        guard FileManager.default.isExecutableFile(atPath: PortScanner.lsofPath), FileManager.default.isExecutableFile(atPath: "/usr/bin/nc") else { print("  SKIP (needs lsof and nc)"); return }
        guard let probe = openListener() else { check(false, "no free port"); return }
        let port = probe.port; close(probe.fd)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        child.arguments = ["-l", "127.0.0.1", String(port)]
        child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice; child.standardInput = FileHandle.nullDevice
        do { try child.run() } catch { check(false, "couldn't start a child listener"); return }
        defer { if child.isRunning { child.terminate() } }

        var entry: ListeningPort?
        _ = waitUntil(timeout: 4) { entry = PortScanner.run().first { $0.port == port && $0.pid == child.processIdentifier }; return entry != nil }
        guard let entry else { check(false, "the scan should find the child listening on \(port)"); return }
        check(entry.command == "nc" || entry.command.hasSuffix("nc"), "command name reported: \(entry.command)")

        let store = PortStore()
        check(store.refusal(for: entry) == nil, "a child process of yours is stoppable")
        store.stop(entry, force: false)
        let died = waitUntil(timeout: 5) { !child.isRunning }
        check(died, "Stop (SIGTERM) actually terminated the process")
        _ = waitUntil(timeout: 3) { store.message != nil }
        check(store.message?.contains("Stopped") == true || store.message?.contains("already") == true, "result is reported: \(store.message ?? "nil")")
        check(!PortScanner.run().contains { $0.port == port }, "the port is free afterwards")

        // A stale entry (process already gone) must not kill anything: the PID/port re-check refuses.
        let stale = PortStore()
        stale.stop(entry, force: true)
        _ = waitUntil(timeout: 3) { stale.message != nil }
        check(stale.message?.contains("already stopped") == true, "stopping a vanished entry does nothing: \(stale.message ?? "nil")")
    }

    // MARK: Inertness

    private static func testPortsInert() {
        let before = HotkeyCenter.shared.registeredIDs
        let p = PortStore()
        _ = AppState(grades: .makeEphemeral())
        check(HotkeyCenter.shared.registeredIDs == before, "constructing the stores registers no hotkeys")
        check(!p.scanning && p.lastScan == nil && p.ports.isEmpty, "no port scan until asked")
    }
}
