import AppKit
import Foundation

// MARK: - Filesystem helpers

enum FS {
    /// False only when the file truly does not exist. EPERM/EACCES means it exists but access isn't granted yet
    /// (Desktop/Documents/Downloads are TCC-protected).
    static func exists(_ path: String) -> Bool {
        var st = stat()
        if lstat(path, &st) == 0 { return true }
        return !(errno == ENOENT || errno == ENOTDIR)
    }

    /// Where macOS saves screenshots (default: Desktop).
    static var screenshotFolder: String {
        if let t = ProcessInfo.processInfo.environment["VERSACE_SHOTS_DIR"] { return t }   // tests only
        if let p = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !p.isEmpty {
            return (p as NSString).expandingTildeInPath
        }
        return NSHomeDirectory() + "/Desktop"
    }

    /// The default downloads folder (~/Downloads).
    static var downloadsFolder: String {
        if let t = ProcessInfo.processInfo.environment["VERSACE_DOWNLOADS_DIR"] { return t }   // tests only
        return NSHomeDirectory() + "/Downloads"
    }

    /// Touch a folder once so macOS shows its "Versace would like to access files in…" prompt.
    static func requestAccess(_ folder: String) {
        DispatchQueue.global(qos: .utility).async { _ = try? FileManager.default.contentsOfDirectory(atPath: folder) }
    }

    /// Write a sensitive file with mode 0o600 from the moment it is created.
    static func writePrivate(_ data: Data, to url: URL) {
        let fd = open(url.path, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        fchmod(fd, 0o600)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, raw.count > 0 else { return }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n <= 0 { break }
                offset += n
            }
        }
    }

    struct DisplayInfo { let bounds: CGRect; let isBuiltin: Bool }

    static func parseScreenCaptureRect(_ data: Data) -> CGRect? {
        guard let arr = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [NSNumber],
              arr.count == 4 else { return nil }
        return CGRect(x: arr[0].doubleValue, y: arr[1].doubleValue,
                      width: arr[2].doubleValue, height: arr[3].doubleValue)
    }

    static func classifyDisplay(rect: CGRect, displays: [DisplayInfo]) -> ScreenshotDisplay? {
        guard !displays.isEmpty else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if let hit = displays.first(where: { $0.bounds.contains(center) }) {
            return hit.isBuiltin ? .macbook : .external
        }
        var best: DisplayInfo?
        var bestArea: CGFloat = 0
        for d in displays {
            let inter = d.bounds.intersection(rect)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > bestArea {
                bestArea = area
                best = d
            }
        }
        guard let best else { return nil }
        return best.isBuiltin ? .macbook : .external
    }

    static func onlineDisplays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            DisplayInfo(bounds: CGDisplayBounds(id), isBuiltin: CGDisplayIsBuiltin(id) != 0)
        }
    }

    /// Which display a screenshot was taken on, from its screen-capture xattr.
    static func screenshotDisplay(at path: String) -> ScreenshotDisplay? {
        let attr = "com.apple.metadata:kMDItemScreenCaptureGlobalRect"
        let size = getxattr(path, attr, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size < 4096 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { buf in
            getxattr(path, attr, buf.baseAddress, size, 0, XATTR_NOFOLLOW)
        }
        guard read == size, let rect = parseScreenCaptureRect(data) else { return nil }
        return classifyDisplay(rect: rect, displays: onlineDisplays())
    }
}

// MARK: - Paths

enum Paths {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Versace")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static var shelf: URL { dir.appendingPathComponent("shelf.json") }
    static var debugLog: URL { dir.appendingPathComponent("debug.txt") }
}

// MARK: - Diagnostics (small, size-capped log; only written on watcher events)

enum Diag {
    private static let queue = DispatchQueue(label: "versace.diag", qos: .utility)
    private static let maxBytes: UInt64 = 100_000
    private static let keepBytes = 32_000

    static func log(_ line: String) {
        let entry = "\(Date()) \(line)\n"
        queue.async {
            let url = Paths.debugLog
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? UInt64, size > maxBytes,
               let data = try? Data(contentsOf: url) {
                var tail = Data(data.suffix(keepBytes))
                if let nl = tail.firstIndex(of: 0x0A) {
                    tail = Data(tail[tail.index(after: nl)...])
                }
                try? tail.write(to: url, options: .atomic)
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(entry.utf8))
                try? h.close()
            } else {
                try? entry.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }
}
