import Darwin
import Foundation

struct ListeningPort: Identifiable, Hashable {
    let pid: pid_t
    let command: String
    let user: String
    let uid: uid_t
    let port: Int
    let addresses: [String]              // as reported by lsof: "*", "127.0.0.1", "[::1]"…
    var id: String { "\(pid):\(port)" }

    /// Reachable only from this Mac (loopback) vs. from the network.
    var isLocalOnly: Bool { addresses.allSatisfy { $0 == "127.0.0.1" || $0 == "[::1]" || $0 == "localhost" } }
    var scopeLabel: String { isLocalOnly ? "localhost only" : (addresses.contains("*") ? "all interfaces" : addresses.joined(separator: ", ")) }
}

/// What may and may not be stopped. Pure so it can be tested exhaustively.
enum PortKillPolicy {
    /// nil = allowed, otherwise the reason it is refused.
    static func refusal(for p: ListeningPort, myUID: uid_t, myPID: pid_t) -> String? {
        if p.pid <= 1 { return "That's a core system process." }
        if p.pid == myPID { return "That's Versace itself." }
        if p.uid != myUID { return "Owned by \(p.user.isEmpty ? "another user" : p.user). Versace only stops your own processes." }
        return nil
    }
}

enum PortParser {
    /// Parse `lsof -F pcLun` output: `p`=pid, `c`=command, `L`=login, `u`=uid, `f`=new file, `n`=socket name.
    static func parse(_ output: String) -> [ListeningPort] {
        var pid: pid_t = 0, cmd = "", user = "", uid: uid_t = 0
        var order: [String] = []
        var acc: [String: (pid: pid_t, cmd: String, user: String, uid: uid_t, port: Int, addrs: [String])] = [:]

        for line in output.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = pid_t(value) ?? 0; cmd = ""; user = ""; uid = 0
            case "c": cmd = value
            case "L": user = value
            case "u": uid = uid_t(value) ?? 0
            case "n":
                guard pid > 0, !value.contains("->"), let colon = value.lastIndex(of: ":"),
                      let port = Int(value[value.index(after: colon)...]), (1...65535).contains(port) else { continue }
                let addr = String(value[..<colon])
                let key = "\(pid):\(port)"
                if acc[key] == nil { order.append(key); acc[key] = (pid, cmd, user, uid, port, []) }
                if !(acc[key]!.addrs.contains(addr)) { acc[key]!.addrs.append(addr) }
            default: break
            }
        }
        return order.compactMap { acc[$0] }
            .map { ListeningPort(pid: $0.pid, command: $0.cmd, user: $0.user, uid: $0.uid, port: $0.port, addresses: $0.addrs) }
            .sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }
}

enum PortScanner {
    static let lsofPath = "/usr/sbin/lsof"

    /// Run lsof with FIXED arguments (a pid, if given, is an Int): no shell, no user-supplied strings.
    static func run(pid: pid_t? = nil, timeout: TimeInterval = 6) -> [ListeningPort] {
        guard FileManager.default.isExecutableFile(atPath: lsofPath) else { return [] }
        var args = ["-nP", "+c", "0", "-iTCP", "-sTCP:LISTEN", "-F", "pcLun"]
        if let pid { args = ["-a", "-p", String(Int(pid))] + args }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: lsofPath)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()      // read before waiting: avoids a full-pipe deadlock
        p.waitUntilExit()
        killer.cancel()
        return PortParser.parse(String(decoding: data, as: UTF8.self))
    }
}

/// On-demand only: nothing is scanned until the Tools → Ports view is open or you press Refresh.
final class PortStore: ObservableObject {
    @Published private(set) var ports: [ListeningPort] = []
    @Published private(set) var scanning = false
    @Published private(set) var lastScan: Date?
    @Published private(set) var message: String?
    private var messageWork: DispatchWorkItem?
    private let myUID = getuid()
    private let myPID = ProcessInfo.processInfo.processIdentifier

    func refresh() {
        guard !scanning else { return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = PortScanner.run()
            DispatchQueue.main.async {
                guard let self else { return }
                self.ports = found; self.scanning = false; self.lastScan = Date()
            }
        }
    }

    func refusal(for p: ListeningPort) -> String? { PortKillPolicy.refusal(for: p, myUID: myUID, myPID: myPID) }

    /// SIGTERM (polite) or SIGKILL (force). Re-checks that this PID still listens on this port first, so a recycled PID
    /// can never be hit by mistake.
    func stop(_ p: ListeningPort, force: Bool) {
        if let why = refusal(for: p) { say(why); return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let still = PortScanner.run(pid: p.pid).contains { $0.port == p.port && $0.pid == p.pid }
            guard still else { DispatchQueue.main.async { self.say("\(p.command) already stopped."); self.refresh() }; return }
            let rc = kill(p.pid, force ? SIGKILL : SIGTERM)
            let err = errno
            Thread.sleep(forTimeInterval: force ? 0.3 : 0.8)
            let alive = PortScanner.run(pid: p.pid).contains { $0.port == p.port }
            DispatchQueue.main.async {
                if rc != 0 { self.say(err == EPERM ? "macOS didn't allow stopping \(p.command)." : "Couldn't stop \(p.command) (error \(err)).") }
                else if alive { self.say("\(p.command) is still running. Try Force Quit.") }
                else { self.say("Stopped \(p.command) on port \(p.port).") }
                self.refresh()
            }
        }
    }

    private func say(_ t: String) {
        message = t
        messageWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.message = nil }
        messageWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }
}
