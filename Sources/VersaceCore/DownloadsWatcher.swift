import Foundation

/// Watches ~/Downloads for browser downloads (Chrome/Arc/Brave/Edge, Safari, Firefox, …).
/// While a download is in flight it reports the active names; once finished it delivers the file URL for the Shelf.
/// setelah selesai, mengirim URL file agar otomatis masuk ke Shelf.
final class DownloadsWatcher {
    private let queue = DispatchQueue(label: "versace.downloads", qos: .userInitiated)
    var onNew: (([URL]) -> Void)?
    var onDownloadingChange: ((Bool) -> Void)?
    var onActiveDownloadsChange: (([String]) -> Void)?
    var onPostDeliveryCheck: (() -> Void)?

    private var dirSource: DispatchSourceFileSystemObject?
    private var retryTimer: DispatchSourceTimer?
    private var known = Set<String>()
    private var preExistingTemps = Set<String>()
    private var claimed = Set<String>()
    private var pending = Set<String>()
    /// Destination files (e.g. Firefox) waiting for their temp sibling (.part/.crdownload/.download) to disappear.
    /// Event-driven via DispatchSource (0% CPU during long downloads, no leaked timers on cancel).
    private var waitingForTemp = Set<String>()
    private var lastActiveNames: [String] = []
    private var isDownloading = false
    private var generation = 0

    private static let tempSuffixes = [".crdownload", ".download", ".part", ".opdownload", ".partial", ".tmp"]
    private static let activeSuffixes = [".crdownload", ".download", ".part", ".opdownload", ".partial"]

    func start() {
        stop()
        queue.async { [weak self] in
            guard let self else { return }
            self.startFolderWatch(gen: self.generation)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.generation += 1
            self.retryTimer?.cancel(); self.retryTimer = nil
            self.dirSource?.cancel(); self.dirSource = nil
            self.pending.removeAll()
            self.waitingForTemp.removeAll()
            if self.isDownloading || !self.lastActiveNames.isEmpty {
                self.isDownloading = false
                self.lastActiveNames = []
                DispatchQueue.main.async { [weak self] in
                    self?.onActiveDownloadsChange?([])
                    self?.onDownloadingChange?(false)
                }
            }
        }
    }

    private func isTempFile(_ name: String) -> Bool {
        if name.hasPrefix(".") || name == "Icon\r" { return true }
        let lower = name.lowercased()
        return Self.tempSuffixes.contains { lower.hasSuffix($0) }
    }

    private func isActiveDownloadTemp(_ name: String) -> Bool {
        guard !preExistingTemps.contains(name) else { return false }
        let lower = name.lowercased()
        if Self.activeSuffixes.contains(where: { lower.hasSuffix($0) }) { return true }
        return name.hasPrefix(".com.google.Chrome.") || name.hasPrefix(".org.chromium.")
    }

    private func displayName(forTemp name: String) -> String? {
        if name.hasPrefix(".com.google.Chrome.") || name.hasPrefix(".org.chromium.") {
            return nil
        }
        let lower = name.lowercased()
        for suf in Self.activeSuffixes where lower.hasSuffix(suf) {
            let trimmed = String(name.dropLast(suf.count))
            return trimmed.isEmpty ? name : trimmed
        }
        return name
    }

    private func startFolderWatch(gen: Int) {
        guard generation == gen else { return }
        let folder = FS.downloadsFolder
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        known = Set(entries)
        preExistingTemps = Set(entries.filter { isTempFile($0) })

        let fd = open(folder, O_EVTONLY)
        guard fd >= 0 else {
            let err = errno
            Diag.log("downloads: folder not watchable (\(err))")
            if err == EPERM || err == EACCES {
                scheduleRetry(gen: gen)
            }
            return
        }
        retryTimer?.cancel(); retryTimer = nil
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: queue)
        src.setEventHandler { [weak self] in self?.scan(folder, gen: gen) }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirSource = src
    }

    private func scheduleRetry(gen: Int) {
        guard retryTimer == nil, generation == gen else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 3.0, repeating: 3.0)
        t.setEventHandler { [weak self] in
            guard let self, self.generation == gen, self.dirSource == nil else { return }
            self.startFolderWatch(gen: gen)
        }
        t.resume()
        retryTimer = t
    }

    private func scan(_ folder: String, gen: Int) {
        guard generation == gen else { return }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        let now = Set(entries)

        let rawActive = now.filter(isActiveDownloadTemp)
        var named = Array(Set(rawActive.compactMap(displayName(forTemp:)))).sorted()
        if named.isEmpty && !rawActive.isEmpty {
            named = ["Downloading…"]
        }
        let active = !rawActive.isEmpty
        if active != isDownloading || named != lastActiveNames {
            isDownloading = active
            lastActiveNames = named
            DispatchQueue.main.async { [weak self] in
                self?.onActiveDownloadsChange?(named)
                self?.onDownloadingChange?(active)
            }
        }

        // Release files that were held back by a temp sibling (.part / .crdownload / .download).
        if !waitingForTemp.isEmpty {
            let readyPaths = waitingForTemp.filter { !hasInProgressSibling($0) }
            for path in readyPaths {
                waitingForTemp.remove(path)
                if FS.exists(path), pending.insert(path).inserted {
                    settle(path, lastSize: -1, stableCount: 0, attempts: 0, gen: gen)
                }
            }
        }

        let added = now.subtracting(known)
        known = now

        for name in added where !isTempFile(name) {
            let path = folder + "/" + name
            if hasInProgressSibling(path) {
                waitingForTemp.insert(path)
            } else if pending.insert(path).inserted {
                settle(path, lastSize: -1, stableCount: 0, attempts: 0, gen: gen)
            }
        }
    }

    private func hasInProgressSibling(_ path: String) -> Bool {
        var st = stat()
        return lstat(path + ".part", &st) == 0
            || lstat(path + ".crdownload", &st) == 0
            || lstat(path + ".download", &st) == 0
    }

    private func settle(_ path: String, lastSize: Int64, stableCount: Int, attempts: Int, gen: Int) {
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.generation == gen else { return }
            var st = stat()
            guard lstat(path, &st) == 0 else {
                self.pending.remove(path)
                return
            }

            if self.hasInProgressSibling(path) {
                self.pending.remove(path)
                self.waitingForTemp.insert(path)
                return
            }

            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            let size = Int64(st.st_size)
            let ready = isDir || size > 0

            if ready && size == lastSize {
                let nextStable = stableCount + 1
                if nextStable >= 1 {
                    self.pending.remove(path)
                    let key = "\(path)#\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
                    if self.claimed.insert(key).inserted {
                        Diag.log("downloads: detected \((path as NSString).lastPathComponent)")
                        DispatchQueue.main.async { [weak self] in
                            self?.onNew?([URL(fileURLWithPath: path)])
                            // Schedule a short re-check (e.g. Safari auto-unzips then deletes the .zip).
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                                self?.onPostDeliveryCheck?()
                            }
                        }
                    }
                    return
                }
                self.settle(path, lastSize: size, stableCount: nextStable, attempts: attempts + 1, gen: gen)
            } else {
                let limit = ready ? 120 : 40
                if attempts < limit {
                    self.settle(path, lastSize: size, stableCount: 0, attempts: attempts + 1, gen: gen)
                } else {
                    self.pending.remove(path)
                }
            }
        }
    }
}
