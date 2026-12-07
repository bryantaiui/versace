import Foundation

/// Detects new screenshots / screen recordings.
///  1) Direct folder watch (DispatchSource) → reacts within milliseconds of the file being written.
///  2) Spotlight (kMDItemIsScreenCapture) → fallback when the folder can't be watched or screenshots are saved elsewhere.
/// Both share one "already claimed" set so nothing is ever delivered twice.
final class ScreenshotWatcher {
    private let startDate = Date().addingTimeInterval(-2)
    private let queue = DispatchQueue(label: "versace.shots", qos: .userInitiated)
    private var claimed = Set<String>()
    private let lock = NSLock()
    var onNew: (([URL]) -> Void)?

    // folder (only touched on `queue`)
    private var dirSource: DispatchSourceFileSystemObject?
    private var retryTimer: DispatchSourceTimer?
    private var known = Set<String>()
    private var generation = 0
    // Spotlight (main thread only — true fallback when direct folder watch cannot open)
    private let query = NSMetadataQuery()
    private(set) var isSpotlightActive = false
    private var spotlightGen = 0

    func start() {
        stop()
        if Thread.isMainThread {
            spotlightGen += 1
            let sGen = spotlightGen
            queue.async { [weak self] in
                guard let self else { return }
                self.startFolderWatch(gen: self.generation, spotlightGen: sGen)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.spotlightGen += 1
                let sGen = self.spotlightGen
                self.queue.async { [weak self] in
                    guard let self else { return }
                    self.startFolderWatch(gen: self.generation, spotlightGen: sGen)
                }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.generation += 1
            self.retryTimer?.cancel(); self.retryTimer = nil
            self.dirSource?.cancel(); self.dirSource = nil
        }
        let stopMain = { [weak self] in
            guard let self else { return }
            self.spotlightGen += 1
            self.stopSpotlight()
        }
        if Thread.isMainThread { stopMain() } else { DispatchQueue.main.async(execute: stopMain) }
    }

    private func claim(_ path: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return claimed.insert(path).inserted
    }

    private func deliver(_ path: String) {
        guard claim(path) else { return }
        Diag.log("shots: detected \((path as NSString).lastPathComponent)")
        DispatchQueue.main.async { [weak self] in self?.onNew?([URL(fileURLWithPath: path)]) }
    }

    // MARK: 1) Folder watch (on `queue`)

    private func startFolderWatch(gen: Int, spotlightGen sGen: Int) {
        guard generation == gen else { return }
        let folder = FS.screenshotFolder
        known = Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
        let fd = open(folder, O_EVTONLY)
        guard fd >= 0 else {
            let err = errno
            Diag.log("shots: folder not watchable (\(err)), using Spotlight fallback")
            DispatchQueue.main.async { [weak self] in
                self?.startSpotlightIfNeeded(expectedGen: sGen)
            }
            if err == EPERM || err == EACCES {
                scheduleRetry(gen: gen, spotlightGen: sGen)
            }
            return
        }
        retryTimer?.cancel(); retryTimer = nil
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: queue)
        src.setEventHandler { [weak self] in self?.scan(folder, gen: gen) }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirSource = src
        DispatchQueue.main.async { [weak self] in
            self?.stopSpotlight()
        }
    }

    private func scheduleRetry(gen: Int, spotlightGen sGen: Int) {
        guard retryTimer == nil, generation == gen else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 3.0, repeating: 3.0)
        t.setEventHandler { [weak self] in
            guard let self, self.generation == gen, self.dirSource == nil else { return }
            self.startFolderWatch(gen: gen, spotlightGen: sGen)
        }
        t.resume()
        retryTimer = t
    }

    private func scan(_ folder: String, gen: Int) {
        guard generation == gen else { return }
        let now = Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
        let new = now.subtracting(known)
        known = now
        for name in new where !name.hasPrefix(".") {
            check(folder + "/" + name, attempt: 0, gen: gen)
        }
    }

    /// The screen-capture attribute can land a moment after the file appears → a few quick re-checks.
    private func check(_ path: String, attempt: Int, gen: Int) {
        let delays: [Double] = [0.02, 0.12, 0.4, 1.0]
        queue.asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
            guard let self, self.generation == gen else { return }
            var st = stat()
            let ok = stat(path, &st) == 0 && st.st_size > 0
            let tagged = getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, XATTR_NOFOLLOW) >= 0
            if ok && tagged { self.deliver(path) }
            else if attempt + 1 < delays.count { self.check(path, attempt: attempt + 1, gen: gen) }
        }
    }

    // MARK: 2) Spotlight (fallback, main thread)

    private func startSpotlightIfNeeded(expectedGen: Int) {
        guard spotlightGen == expectedGen, !isSpotlightActive else { return }
        isSpotlightActive = true
        query.predicate = NSPredicate(format: "%K == 1", "kMDItemIsScreenCapture")
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        query.notificationBatchingInterval = 0.2
        let nc = NotificationCenter.default
        nc.removeObserver(self)
        nc.addObserver(self, selector: #selector(spotlightGathered(_:)), name: .NSMetadataQueryDidFinishGathering, object: query)
        nc.addObserver(self, selector: #selector(spotlightUpdated(_:)), name: .NSMetadataQueryDidUpdate, object: query)
        query.start()
    }

    private func stopSpotlight() {
        NotificationCenter.default.removeObserver(self)
        guard isSpotlightActive else { return }
        isSpotlightActive = false
        query.stop()
    }

    @objc private func spotlightGathered(_ n: Notification) {
        query.disableUpdates(); defer { query.enableUpdates() }
        handle(query.results as? [NSMetadataItem] ?? [])
    }

    @objc private func spotlightUpdated(_ n: Notification) {
        let added = n.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem] ?? []
        handle(added)
    }

    private func handle(_ items: [NSMetadataItem]) {
        for item in items {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  let created = item.value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date,
                  created >= startDate, FS.exists(path) else { continue }
            deliver(path)
        }
    }
}
