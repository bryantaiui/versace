import AppKit
import Metal
import SwiftUI

/// Developer tool: `Versace --snapshot <scenario> <out.png> [width height]` renders UI to a PNG using the backup
/// fixture (or sample data). Never touches the network or real app data.
///
/// Scenarios: login, dashboard, course[:N], course-whatif[:N], full-dashboard, full-course[:N], shelf-empty,
/// pdf, pdf-files, pdf-tool:<tool>, shelf-pdf, shelf-pdf-one, studio:<tool> [width height]
enum Snapshot {
    static func run(scenario: String, path: String, width: Double?, height: Double?) {
        let store = GradesStore.makeEphemeral()
        if scenario == "ports" { return runPorts(path) }
        if scenario == "icon" { return runIcon(path) }
        if scenario == "display-probe" { return runDisplayProbe() }
        if scenario == "display" || scenario == "display-xdr" { return runDisplayTab(scenario, path) }
        if scenario == "ddc-debug" { for s in AVServiceDDC.externalServices() { print(AVServiceDDC.diagnose(s)) }; return }
        if scenario.hasPrefix("xdr-debug") { return runXDRDebug(scenario) }
        if scenario.hasPrefix("pdf") || scenario.hasPrefix("shelf-pdf") { return runPDF(scenario, path) }
        if scenario.hasPrefix("studio:") { return runStudio(String(scenario.dropFirst("studio:".count)), path, width: width, height: height) }
        let state = AppState(grades: store)
        if scenario == "smc" {
            if let r = SMCReader() { print(r.diagnostics()) } else { print("SMCReader init FAILED (AppleSMC service not found or IOServiceOpen refused)") }
            return
        }
        if scenario == "monitor" || scenario == "sound" { return runLive(scenario: scenario, path: path, state: state) }
        state.popoverOpen = true
        let name = scenario.split(separator: ":").first.map(String.init) ?? scenario
        let idx = scenario.split(separator: ":").dropFirst().first.flatMap { Int($0) } ?? 0

        if name != "grades-empty", name != "shelf-empty" {
            store.apply(loadSemesters())
            if name == "form-course" { store.form = .course(semesterId: store.semId ?? "", id: nil) }
            if name == "form-component", let c = store.semester?.courses.first { store.form = .component(courseId: c.id, id: nil); store.openCourseId = c.id }
            if name == "form-semester" { store.form = .semester(id: nil) }
            if name.contains("course"), let c = store.semester?.courses[safe: idx] { store.openCourseId = c.id }
            if name == "course-whatif" {
                store.whatIf = true
                for a in (store.openCourse?.components.flatMap(\.assessments) ?? []).filter(Grading.isOpen).prefix(6) { store.wi[a.id] = "80" }
            }
        }

        let full = name.hasPrefix("full")
        let size = CGSize(width: width ?? (full ? 860 : Metrics.popoverW), height: height ?? (full ? 780 : Metrics.popoverH))
        state.selectedTab = name == "shelf-empty" ? .shelf : .grades

        let root: AnyView
        if full {
            root = AnyView(GradesView(store: store, compact: false).padding(16).background(Color(nsColor: .windowBackgroundColor)))
        } else {
            root = AnyView(RootView(state: state).background(Color(nsColor: .windowBackgroundColor)))
        }
        let host = NSHostingView(rootView: root.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        if ProcessInfo.processInfo.environment["SNAPSHOT_DARK"] != nil { win.appearance = NSAppearance(named: .darkAqua) }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }

    /// Live hardware views (Monitor samples the real machine; Sound lists real devices). Prints values for cross-checking.
    private static func runLive(scenario: String, path: String, state: AppState) {
        state.popoverOpen = true
        state.selectedTab = scenario == "monitor" ? .monitor : .sound
        if scenario == "monitor" {
            state.monitor.setVisible(true)
            RunLoop.current.run(until: Date().addingTimeInterval(5.5))     // a few 2 s samples
            let m = state.monitor.snapshot
            print("cpu total=\(m.cpuTotal) user=\(m.cpuUser) sys=\(m.cpuSystem) P=\(m.pCores) E=\(m.eCores)")
            print("gpu util=\(String(describing: m.gpuUtil)) mem=\(String(describing: m.gpuMemMB))")
            print("mem total=\(m.memTotalGB) used=\(m.memUsedGB) wired=\(m.memWiredGB) comp=\(m.memCompressedGB) pressure=\(m.memPressure)")
            print("temps cpu=\(String(describing: m.tempCPU)) gpu=\(String(describing: m.tempGPU)) bat=\(String(describing: m.tempBattery)) enc=\(String(describing: m.tempEnclosure))")
            print("battery pct=\(String(describing: m.batteryPercent)) charging=\(m.batteryCharging) plugged=\(m.batteryPluggedIn) health=\(String(describing: m.batteryHealthPercent)) cycles=\(String(describing: m.batteryCycles)) watts=\(String(describing: m.batteryWatts)) adapter=\(String(describing: m.adapterWatts))")
            print("top apps: " + m.topApps.prefix(5).map { "\($0.name) \(String(format: "%.1f", $0.cpuPercent))% \(Int($0.memoryMB))MB" }.joined(separator: " | "))
        } else {
            state.sound.start()
            state.sound.setVisible(true)
            RunLoop.current.run(until: Date().addingTimeInterval(1.0))
            let d = state.sound.devices
            print("outputs: " + d.outputs.map { "\($0.name)\($0.id == d.defaultOutputID ? "*" : "")" }.joined(separator: ", "))
            print("inputs: " + d.inputs.map { "\($0.name)\($0.id == d.defaultInputID ? "*" : "")" }.joined(separator: ", "))
            print("apps: " + state.sound.mixer.apps.map { "\($0.name)\($0.isRunningAudio ? "♪" : "")" }.joined(separator: ", ") + " taps=\(state.sound.mixer.activeTapCount)")
        }
        let size = CGSize(width: Metrics.popoverW, height: Metrics.popoverH)
        let host = NSHostingView(rootView: RootView(state: state).background(Color(nsColor: .windowBackgroundColor)).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
        if scenario == "sound" { state.sound.setVisible(false); state.sound.stop() }
        state.monitor.setVisible(false)
    }

    /// The Display tab with real displays; Keep Awake shown mid-timer (released again before exit).
    private static func runDisplayTab(_ scenario: String, _ path: String) {
        let state = AppState(grades: GradesStore.makeEphemeral())
        state.popoverOpen = true; state.selectedTab = .display
        state.display.keepAwake.keepDisplayOn = true
        state.display.keepAwake.startManual(seconds: 3600)
        state.display.brightness.refresh()
        if scenario == "display-xdr" { state.display.xdr.onACProvider = { true }; state.display.xdr.enabled = true }
        RunLoop.current.run(until: Date().addingTimeInterval(3.5))
        let size = CGSize(width: Metrics.popoverW, height: 900)
        let host = NSHostingView(rootView: DisplayView(store: state.display).padding(14).background(Color(nsColor: .windowBackgroundColor)).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
        }
        state.display.stop()
        UserDefaults.standard.set(false, forKey: "display.xdr")
    }

    /// Talks to the real displays: reads brightness backends, probes DDC (read-only), and briefly raises XDR headroom.
    private static func runDisplayProbe() {
        print("DisplayServices available: \(DisplayServicesAPI.isAvailable)   IOAVService DDC symbols: \(AVServiceDDC.isAvailable)")
        let b = BrightnessManager(defaults: UserDefaults(suiteName: "versace.probe")!)
        b.refresh()
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        for d in b.displays {
            print("display \(d.id) '\(d.name)' builtIn=\(d.isBuiltIn) mode=\(d.mode.rawValue) value=\(String(format: "%.2f", d.value)) ddcMax=\(d.ddcMax) xdrCapable=\(d.supportsXDR)")
        }
        print("external AV services: \(AVServiceDDC.externalServices().count)")
        let x = XDRBoostController()
        x.onACProvider = { true }
        if let s = XDRBoostController.builtInScreen() {
            print("built-in EDR potential=\(s.maximumPotentialExtendedDynamicRangeColorComponentValue) current headroom BEFORE=\(s.maximumExtendedDynamicRangeColorComponentValue)")
            if let (w, l) = x.makeOverlay(on: s) {
                print("overlay: level=\(w.level.rawValue) ignoresMouse=\(w.ignoresMouseEvents) sharing=\(w.sharingType.rawValue) EDR=\(l.wantsExtendedDynamicRangeContent) fmt=\(l.pixelFormat.rawValue)")
            }
            x.enabled = true; x.amount = 0.5
            x.start()
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            print("XDR active=\(x.active) paused=\(x.pausedReason ?? "-") headroom DURING=\(s.maximumExtendedDynamicRangeColorComponentValue)")
            x.enabled = false
            x.stop()
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            print("headroom AFTER=\(s.maximumExtendedDynamicRangeColorComponentValue)")
        } else { print("no built-in screen") }
        UserDefaults.standard.set(false, forKey: "display.xdr")
        UserDefaults(suiteName: "versace.probe")!.removePersistentDomain(forName: "versace.probe")
    }

    /// Experiments to find what makes the panel enter EDR mode (headroom > 1). Small windows only: no blinding flashes.
    private static func runXDRDebug(_ scenario: String) {
        guard let screen = XDRBoostController.builtInScreen(), let device = MTLCreateSystemDefaultDevice() else { print("no screen/metal"); return }
        func trial(_ name: String, size: CGSize, value: Double, filter: Any?, seconds: Double = 1.6, gravity: Bool = false) {
            let w = NSWindow(contentRect: NSRect(origin: screen.frame.origin, size: size), styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
            w.isOpaque = false; w.backgroundColor = .clear; w.ignoresMouseEvents = true; w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            let layer = CAMetalLayer()
            layer.device = device; layer.pixelFormat = .rgba16Float; layer.wantsExtendedDynamicRangeContent = true
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            layer.framebufferOnly = true; layer.isOpaque = false; layer.drawableSize = CGSize(width: 16, height: 16)
            if let f = filter { layer.compositingFilter = f }
            let v = NSView(frame: NSRect(origin: .zero, size: size)); v.wantsLayer = true; v.layer = layer
            w.contentView = v; w.orderFrontRegardless()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            var painted = false
            if let q = device.makeCommandQueue(), let d = layer.nextDrawable(), let cb = q.makeCommandBuffer() {
                let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = d.texture
                pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = MTLClearColor(red: value, green: value, blue: value, alpha: 1)
                cb.makeRenderCommandEncoder(descriptor: pass)?.endEncoding(); cb.present(d); cb.commit(); painted = true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
            print("\(name): painted=\(painted) headroom=\(screen.maximumExtendedDynamicRangeColorComponentValue)")
            w.orderOut(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        }
        print("baseline headroom=\(screen.maximumExtendedDynamicRangeColorComponentValue) potential=\(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)")
        trial("A small EDR white 2.0, no filter ", size: CGSize(width: 120, height: 120), value: 2.0, filter: nil)
        trial("B small EDR 1.5 CIMultiplyBlendMode", size: CGSize(width: 120, height: 120), value: 1.5, filter: CIFilter(name: "CIMultiplyBlendMode"))
        trial("C small EDR 1.5 'multiplyBlendMode'", size: CGSize(width: 120, height: 120), value: 1.5, filter: "multiplyBlendMode")
        trial("D after: baseline check          ", size: CGSize(width: 1, height: 1), value: 1.0, filter: nil, seconds: 0.3)
    }

    /// The Ports tab (real listeners are scanned).
    /// Every menu bar state, tinted like macOS would (black on a light bar, white on a dark one), at 1× and 6×.
    private static func runIcon(_ path: String) {
        let states: [MenuBarIconState] = [.resting(hasItems: false), .resting(hasItems: true), .downloading, .dropHover, .flash, .micMuted]
        let cell: CGFloat = 18 * 6 + 24
        let W = cell * CGFloat(states.count), H: CGFloat = 2 * (18 * 6 + 24) + 60
        let img = NSImage(size: NSSize(width: W, height: H), flipped: false) { _ in
            for (row, dark) in [false, true].enumerated() {
                let y0 = CGFloat(1 - row) * (18 * 6 + 24 + 30)
                (dark ? NSColor(calibratedWhite: 0.16, alpha: 1) : NSColor(calibratedWhite: 0.93, alpha: 1)).setFill()
                NSRect(x: 0, y: y0, width: W, height: 18 * 6 + 24 + 30).fill()
                for (i, st) in states.enumerated() {
                    let icon = MenuBarIcon.image(for: st)
                    let tint = dark ? NSColor.white : NSColor.black
                    let tinted = NSImage(size: icon.size, flipped: false) { r in
                        icon.draw(in: r); tint.setFill(); r.fill(using: .sourceIn); return true
                    }
                    tinted.draw(in: NSRect(x: CGFloat(i) * cell + 12, y: y0 + 24, width: 18 * 6, height: 18 * 6))
                    tinted.draw(in: NSRect(x: CGFloat(i) * cell + 12, y: y0 + 4, width: 18, height: 18))
                }
            }
            return true
        }
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }

    /// The PDF tab and the Shelf's PDF action bar, using throw-away sample files.
    private static func runPDF(_ scenario: String, _ path: String) {
        let dir = SelfTest.pdfTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = ["Lecture 04 - Linear Algebra.pdf", "Problem Set 3.pdf"].map { SelfTest.makePDF(dir, $0, ["Sample"]) }
        let state = AppState(grades: GradesStore.makeEphemeral())
        state.popoverOpen = true; state.selectedTab = .pdf
        if scenario == "pdf-files" { state.pdf.addFiles(files) }
        if scenario.hasPrefix("pdf-tool:"), let tool = PDFTool(rawValue: String(scenario.dropFirst("pdf-tool:".count))) {
            state.pdf.addFiles(files); state.pdf.open(tool)
        }
        if scenario.hasPrefix("shelf-pdf") {
            state.selectedTab = .shelf
            state.shelf.addToShelf(files); state.shelf.lastAddedID = nil
            if scenario == "shelf-pdf-one", let first = state.shelf.shelf.first { state.shelf.selected = [first.id] }
            else { state.shelf.selectAll() }
        }
        let size = CGSize(width: Metrics.popoverW, height: Metrics.popoverH)
        render(RootView(state: state).background(Color(nsColor: .windowBackgroundColor)), size: size, to: path)
    }

    /// The PDF Studio with throw-away sample files, one tool selected.
    private static func runStudio(_ name: String, _ path: String, width: Double?, height: Double?) {
        guard let tool = PDFTool(rawValue: name) else { print("unknown tool \(name)"); return }
        let dir = SelfTest.pdfTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func page(_ file: String, _ title: String, _ changed: Bool) -> URL {
            SelfTest.makePDF(dir, file, ["1", "2", "3", "4", "5"], box: CGRect(x: 0, y: 0, width: 420, height: 595)) { c, i in
                SelfTest.drawText(c, "\(title) — page \(i + 1)", at: CGPoint(x: 40, y: 540), size: 22)
                for line in 0..<12 {
                    SelfTest.drawText(c, changed && line == 4 ? "This line was rewritten in the second draft." : "Sample body text, line \(line + 1) of the page.",
                                      at: CGPoint(x: 40, y: 500 - CGFloat(line) * 20), size: 12)
                }
                c.setLineWidth(1)
                SelfTest.drawText(c, "Name:", at: CGPoint(x: 40, y: 200), size: 12)
                c.move(to: CGPoint(x: 85, y: 198)); c.addLine(to: CGPoint(x: 300, y: 198)); c.strokePath()
                c.stroke(CGRect(x: 40, y: 150, width: 13, height: 13))
            }
        }
        let a = page("Lecture 04.pdf", "Linear Algebra", false), b = page("Lecture 04 v2.pdf", "Linear Algebra", true)
        let store = PDFStore(shelf: ShelfModel())
        store.signatureStore = PDFSignatureStore(dir: dir.appendingPathComponent("signatures"))
        var scribble: [CGPoint] = []
        for step in 0..<50 {
            let x = Double(step) * 6
            let y: Double = 90 + 40 * sin(x / 18) * (1 - x / 400)
            scribble.append(CGPoint(x: 40 + x, y: y))
        }
        let strokes = [scribble]
        if let sig = PDFSignatureImage.render(strokes, canvas: CGSize(width: 400, height: 180)) { store.addSignature { try $0.save(sig) } }
        store.addFiles([a, b])
        store.studioTool = tool
        let model = PDFStudioModel(store: store)
        model.select(a)
        if case .success(let s) = model.editSession(for: a), [.edit, .sign, .forms].contains(tool) {
            if tool == .forms {
                s.proposals = (try? PDFEngineAnnotate.detectFields(a, page: 0)) ?? []
            } else {
                s.add(PDFEditItem(page: 0, rect: CGRect(x: 40, y: 90, width: 200, height: 24),
                                  content: .text("Typed on the page", size: 16, font: .helvetica, color: .blue)))
                s.add(PDFEditItem(page: 0, rect: CGRect(x: 36, y: 436, width: 270, height: 20), content: .shape(.rectangle, stroke: .red, fill: nil, width: 2)))
                s.add(PDFEditItem.line(page: 0, from: CGPoint(x: 360, y: 380), to: CGPoint(x: 310, y: 440), arrow: true, color: .red, width: 2))
                if let url = store.signatures.first, let data = try? Data(contentsOf: url), let stamp = PDFStampImage(png: data) {
                    s.add(PDFEditItem(page: 0, rect: CGRect(x: 220, y: 110, width: 150, height: 60), content: .image(stamp)))
                    if tool == .sign { s.mode = .place(stamp) }
                }
                s.selection = s.items.first.map { .item($0.id) }
            }
        }
        if tool == .organize, case .success(let s) = model.organizeSession(for: a) { s.click(s.items[1].id, command: false, shift: false) }
        if tool == .scan {
            let s = model.scanSession
            for url in [a, b] { if let doc = try? Data(contentsOf: url) { try? s.add(doc, isPDF: true) } }
            if s.pages.count > 1 { s.selection = s.pages[1].id; s.setCrop(PDFMargins(top: 30, left: 20, bottom: 120, right: 20), for: s.pages[1].id) }
        }
        if tool == .crop { store.cropMargins = PDFMargins(top: 30, left: 25, bottom: 90, right: 25) }
        if tool == .compare, case .success(let s)? = model.comparison() { s.summarise() }
        let size = CGSize(width: width ?? PDFWindowController.defaultSize.width, height: height ?? PDFWindowController.defaultSize.height)
        render(PDFStudioView(model: model).background(Color(nsColor: .windowBackgroundColor)), size: size, to: path, settle: 2.5)
    }

    private static func render<V: View>(_ view: V, size: CGSize, to path: String, settle: Double = 0.8) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        if ProcessInfo.processInfo.environment["SNAPSHOT_DARK"] != nil { win.appearance = NSAppearance(named: .darkAqua) }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }

    private static func runPorts(_ path: String) {
        let state = AppState(grades: GradesStore.makeEphemeral())
        state.popoverOpen = true; state.selectedTab = .ports
        state.ports.refresh()
        RunLoop.current.run(until: Date().addingTimeInterval(3.0))
        let size = CGSize(width: Metrics.popoverW, height: Metrics.popoverH)
        let host = NSHostingView(rootView: RootView(state: state).background(Color(nsColor: .windowBackgroundColor)).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
        }
    }

    private static func loadSemesters() -> [Semester] {
        if let path = SelfTest.fixturePath,
           let raw = FileManager.default.contents(atPath: path),
           let s = try? GradeJSON.decoder().decode([Semester].self, from: raw) { return s }
        return []
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
