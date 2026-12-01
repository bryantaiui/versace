import AppKit
import CoreImage
import ImageCaptureCore
import ImageIO
import PDFKit
import Vision
@preconcurrency import WebKit

// MARK: - Compare

struct PDFPageComparison: Equatable, Identifiable {
    var index: Int
    var inFirst: Bool
    var inSecond: Bool
    /// Fraction of pixels that differ visibly.
    var changed: Double = 0
    var sizeDiffers = false
    var added: [String] = []
    var removed: [String] = []

    var id: Int { index }
    var identical: Bool { inFirst && inSecond && !sizeDiffers && changed == 0 && added.isEmpty && removed.isEmpty }

    var summary: String {
        if !inFirst { return "Only in the second file" }
        if !inSecond { return "Only in the first file" }
        if identical { return "Identical" }
        var parts: [String] = []
        if sizeDiffers { parts.append("page size differs") }
        if changed > 0 { parts.append(changed < 0.001 ? "<0.1% of pixels" : String(format: "%.1f%% of pixels", changed * 100)) }
        if !added.isEmpty { parts.append("+\(added.count) line\(added.count == 1 ? "" : "s")") }
        if !removed.isEmpty { parts.append("−\(removed.count) line\(removed.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

enum PDFCompare {
    /// Channel difference (0…255) above which a pixel counts as changed; ignores anti-aliasing noise.
    static let threshold: UInt8 = 40
    static let dpi: CGFloat = 96

    /// Lines present only in `new` (added) and only in `old` (removed), in order.
    static func textDiff(_ old: String, _ new: String) -> (added: [String], removed: [String]) {
        func lines(_ s: String) -> [String] {
            s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var added: [String] = [], removed: [String] = []
        for change in lines(new).difference(from: lines(old)) {
            switch change {
            case let .insert(_, element, _): added.append(element)
            case let .remove(_, element, _): removed.append(element)
            }
        }
        return (added, removed)
    }

    /// Core Image difference of two renderings (the second is scaled to the first). Returns the changed fraction and,
    /// when anything differs, a transparent overlay marking the changes in red.
    static func visualDiff(_ a: CGImage, _ b: CGImage, context: CIContext) -> (changed: Double, highlight: CGImage?) {
        let w = a.width, h = a.height
        let first = CIImage(cgImage: a)
        let second = CIImage(cgImage: b).transformed(by: CGAffineTransform(scaleX: CGFloat(w) / CGFloat(b.width),
                                                                           y: CGFloat(h) / CGFloat(b.height)))
        guard let filter = CIFilter(name: "CIDifferenceBlendMode") else { return (0, nil) }
        filter.setValue(first, forKey: kCIInputImageKey)
        filter.setValue(second, forKey: kCIInputBackgroundImageKey)
        guard let difference = filter.outputImage else { return (0, nil) }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            context.render(difference, toBitmap: buf.baseAddress!, rowBytes: w * 4,
                           bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: nil)
        }
        var mask = [Bool](repeating: false, count: w * h)
        var count = 0
        for i in 0..<(w * h) where max(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]) > threshold {
            mask[i] = true
            count += 1
        }
        guard count > 0 else { return (0, nil) }
        // Grow each changed pixel so single-pixel edits are visible. Premultiplied red at 45%.
        var overlay = [UInt8](repeating: 0, count: w * h * 4)
        let grow = 2
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] {
                for yy in max(0, y - grow)...min(h - 1, y + grow) {
                    for xx in max(0, x - grow)...min(w - 1, x + grow) {
                        let j = (yy * w + xx) * 4
                        overlay[j] = 115; overlay[j + 3] = 115
                    }
                }
            }
        }
        let image = CGDataProvider(data: Data(overlay) as CFData).flatMap {
            CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        return (Double(count) / Double(w * h), image)
    }

    static func makeContext() -> CIContext { CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false]) }

    struct PageResult {
        var comparison: PDFPageComparison
        var first: CGImage?
        var second: CGImage?
        var highlight: CGImage?
    }

    static func page(_ index: Int, _ a: PDFDocument, _ b: PDFDocument, context: CIContext) -> PageResult {
        let pa = index < a.pageCount ? a.page(at: index) : nil
        let pb = index < b.pageCount ? b.page(at: index) : nil
        var c = PDFPageComparison(index: index, inFirst: pa != nil, inSecond: pb != nil)
        let ia = pa.flatMap { PDFRender.image($0, dpi: dpi) }
        let ib = pb.flatMap { PDFRender.image($0, dpi: dpi) }
        var highlight: CGImage?
        let diff = textDiff(pa?.string ?? "", pb?.string ?? "")
        c.added = diff.added
        c.removed = diff.removed
        if let ia, let ib {
            c.sizeDiffers = abs(ia.width - ib.width) > 1 || abs(ia.height - ib.height) > 1
            (c.changed, highlight) = visualDiff(ia, ib, context: context)
        } else {
            c.changed = 1
        }
        return PageResult(comparison: c, first: ia, second: ib, highlight: highlight)
    }

    static func compare(_ first: URL, _ second: URL, ctx: PDFJobContext? = nil) throws -> [PDFPageComparison] {
        let a = try PDFLoader.open(first, for: .copy), b = try PDFLoader.open(second, for: .copy)
        let context = makeContext()
        let count = max(a.pageCount, b.pageCount)
        return try (0..<count).map { i in
            try ctx?.check()
            let r = autoreleasepool { page(i, a, b, context: context).comparison }
            ctx?.progress(i + 1, of: count)
            return r
        }
    }
}

// MARK: - Continuity Camera

/// Hosts the system "Import from iPhone or iPad" menu (Take Photo, Scan Documents, Add Sketch). macOS inserts those
/// items itself when the first responder says it can receive an image or PDF.
class PDFDeviceImportView: NSView, NSServicesMenuRequestor {
    /// Image or PDF data sent by the device.
    var onImport: ((Data, _ isPDF: Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    static func accepts(_ type: NSPasteboard.PasteboardType) -> Bool {
        type == .pdf || NSImage.imageTypes.contains(type.rawValue)
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == nil, let returnType, Self.accepts(returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pasteboard: NSPasteboard) -> Bool {
        if let pdf = pasteboard.data(forType: .pdf) {
            onImport?(pdf, true)
            return true
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff, .init("public.jpeg"), .init("public.heic")] {
            if let data = pasteboard.data(forType: type) {
                onImport?(data, false)
                return true
            }
        }
        if let image = NSImage(pasteboard: pasteboard), let data = image.tiffRepresentation {
            onImport?(data, false)
            return true
        }
        return false
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { false }

    func showMenu() {
        guard let window else { return }
        window.makeFirstResponder(self)
        let menu = NSMenu()
        let item = NSMenuItem(title: "Import from iPhone or iPad", action: nil, keyEquivalent: "")
        item.identifier = NSMenuItem.importFromDeviceIdentifier
        menu.addItem(item)
        let location = convert(NSPoint(x: bounds.midX, y: bounds.minY), to: nil)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

// MARK: - OCR

struct PDFOCROptions: Equatable {
    /// A Vision language code such as "en-US"; nil detects the language.
    var language: String? = nil
    var accurate = true
    /// Leave pages that already have text alone.
    var skipTextPages = true
}

/// On-device text recognition that writes an invisible, selectable text layer over scanned pages.
enum PDFOCR {
    static let dpi: CGFloat = 300

    /// One recognised line, with its baseline corners as fractions of the displayed page (origin bottom-left).
    struct Line: Equatable {
        var text: String
        var bottomLeft: CGPoint
        var bottomRight: CGPoint
        var topLeft: CGPoint
    }

    static func request(_ options: PDFOCROptions) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = options.accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        if let language = options.language {
            request.recognitionLanguages = [language]
        } else {
            request.automaticallyDetectsLanguage = true
        }
        return request
    }

    static func supportedLanguages(accurate: Bool) -> [String] {
        (try? request(PDFOCROptions(accurate: accurate)).supportedRecognitionLanguages()) ?? []
    }

    static func recognize(_ image: CGImage, _ options: PDFOCROptions) throws -> [Line] {
        let r = request(options)
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([r])
        return (r.results ?? []).compactMap { o in
            guard let best = o.topCandidates(1).first, !best.string.isEmpty else { return nil }
            return Line(text: best.string, bottomLeft: o.bottomLeft, bottomRight: o.bottomRight, topLeft: o.topLeft)
        }
    }

    /// Draw `lines` invisibly (PDF text rendering mode 3), each stretched to cover the words it was read from.
    static func drawInvisible(_ lines: [Line], in c: CGContext, size: CGSize) {
        c.saveGState()
        c.setTextDrawingMode(.invisible)
        for line in lines {
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
            let a = point(line.bottomLeft), b = point(line.bottomRight), top = point(line.topLeft)
            let width = hypot(b.x - a.x, b.y - a.y), height = hypot(top.x - a.x, top.y - a.y)
            guard width > 1, height > 1 else { continue }
            let t = PDFText.line(line.text, font: .helvetica, size: Double(height) * 0.85, color: CGColor(gray: 0, alpha: 1))
            guard t.width > 0 else { continue }
            c.saveGState()
            c.translateBy(x: a.x, y: a.y)
            c.rotate(by: atan2(b.y - a.y, b.x - a.x))
            c.scaleBy(x: width / t.width, y: 1)
            c.textMatrix = .identity
            c.textPosition = CGPoint(x: 0, y: height * 0.2)
            CTLineDraw(t.line, c)
            c.restoreGState()
        }
        c.restoreGState()
    }

    /// Save a searchable copy. Returns nil, with the reason, when there is nothing to add.
    static func run(_ url: URL, _ options: PDFOCROptions, ctx: PDFJobContext? = nil) throws -> (output: URL?, note: String?) {
        let name = url.lastPathComponent
        let doc = try PDFLoader.open(url, for: .modify)
        var found: [Int: [Line]] = [:]
        var skipped = 0
        let count = doc.pageCount
        for i in 0..<count {
            try ctx?.check()
            guard let page = doc.page(at: i) else { continue }
            if options.skipTextPages, !(page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                skipped += 1
                continue
            }
            let lines = try autoreleasepool { () -> [Line] in
                guard let image = PDFRender.image(page, dpi: dpi) else { return [] }
                return try recognize(image, options)
            }
            if !lines.isEmpty { found[i] = lines }
            ctx?.progress(i + 1, of: count + 1)
        }
        if skipped == count { return (nil, "“\(name)” already has searchable text: nothing saved.") }
        if found.isEmpty { return (nil, "No text was found in “\(name)”: nothing saved.") }
        let out = try PDFEngineRender.stamp(url, suffix: "-ocr") { _ in
            { index in found[index].map { lines in { c, size in drawInvisible(lines, in: c, size: size) } } }
        }
        return (out, nil)
    }
}

// MARK: - Scan

/// One captured page before it becomes part of a PDF.
struct PDFScanPage: Identifiable, Equatable {
    var id = UUID()
    /// Upright image file data (JPEG or PNG).
    let data: Data
    /// Natural size in points.
    let size: CGSize
    var rotation = 0
    /// Cut off these margins (points, as displayed after rotation).
    var crop = PDFMargins()

    var displaySize: CGSize { PDFGeometry.visualSize(size, rotation: rotation) }

    static func == (a: PDFScanPage, b: PDFScanPage) -> Bool { a.id == b.id && a.rotation == b.rotation && a.crop == b.crop }
}

enum PDFScan {
    static func pages(from url: URL) throws -> [PDFScanPage] {
        try PDFRender.loadImages(url).map { try page($0.image, size: $0.points) }
    }

    /// Whatever the iPhone, iPad or scanner sent: a PDF (scanned documents) or a single image.
    static func pages(from data: Data, isPDF: Bool) throws -> [PDFScanPage] {
        let scratch = try PDFScratch()
        if isPDF {
            guard let doc = PDFDocument(data: data), doc.pageCount > 0 else { throw PDFError.unreadable("the scan") }
            return try (0..<doc.pageCount).map { i in
                guard let p = doc.page(at: i), let image = PDFRender.image(p, dpi: 220) else { throw PDFError.unreadable("the scan") }
                return try page(image, size: PDFGeometry.visualSize(p.bounds(for: .cropBox).size, rotation: p.rotation))
            }
        }
        let file = scratch.file("img")
        try data.write(to: file)
        return try pages(from: file)
    }

    private static func page(_ image: CGImage, size: CGSize) throws -> PDFScanPage {
        guard let data = PDFRender.jpegData(image, quality: 0.9) else { throw PDFError.writeFailed("a page couldn't be encoded.") }
        // Photos arrive at 72 dpi (metres wide); bring anything larger than A3 down to A4-sized pages.
        var s = size
        let longest = max(s.width, s.height)
        if longest > 1191 { s = CGSize(width: s.width * 842 / longest, height: s.height * 842 / longest) }
        return PDFScanPage(data: data, size: s)
    }

    /// The page as it will be saved: rotated, then cropped.
    static func image(_ page: PDFScanPage) -> (image: CGImage, size: CGSize)? {
        guard let source = CGImageSourceCreateWithData(page.data as CFData, nil),
              var image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let turn = PDFGeometry.normalized(page.rotation)
        if turn != 0 {
            let w = turn % 180 == 0 ? image.width : image.height, h = turn % 180 == 0 ? image.height : image.width
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return nil }
            c.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
            c.rotate(by: -CGFloat(turn) * .pi / 180)                    // clockwise, like PDF page rotation
            c.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                     width: CGFloat(image.width), height: CGFloat(image.height)))
            guard let rotated = c.makeImage() else { return nil }
            image = rotated
        }
        let shown = page.displaySize, m = page.crop
        guard !m.isZero else { return (image, shown) }
        let kept = CGSize(width: max(18, shown.width - m.left - m.right), height: max(18, shown.height - m.top - m.bottom))
        let sx = CGFloat(image.width) / shown.width, sy = CGFloat(image.height) / shown.height
        let rect = CGRect(x: m.left * sx, y: m.top * sy, width: kept.width * sx, height: kept.height * sy).integral
        guard let cut = image.cropping(to: rect) else { return nil }
        return (cut, kept)
    }

    static func defaultName(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return "Scan \(f.string(from: date))"
    }

    /// Write the pages as one PDF into `folder`, optionally making it searchable first.
    static func export(_ pages: [PDFScanPage], to folder: URL, name: String = defaultName(), ocr: PDFOCROptions?,
                       ctx: PDFJobContext? = nil) throws -> (output: URL, note: String?) {
        guard !pages.isEmpty else { throw PDFError.invalid("Capture or add a page first.") }
        let scratch = try PDFScratch()
        let raw = scratch.dir.appendingPathComponent("scan.pdf")
        guard let pdf = CGContext(raw as CFURL, mediaBox: nil, nil) else { throw PDFError.writeFailed("no PDF context.") }
        for (n, page) in pages.enumerated() {
            try ctx?.check()
            try autoreleasepool {
                guard let (image, size) = image(page), let jpg = PDFRender.jpegData(image, quality: 0.85),
                      let embedded = PDFRender.embeddedJPEG(jpg) else { throw PDFError.writeFailed("page \(n + 1) couldn't be prepared.") }
                var box = CGRect(origin: .zero, size: size)
                let info = [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)]
                pdf.beginPDFPage(info as CFDictionary)
                pdf.draw(embedded, in: box)
                pdf.endPDFPage()
            }
            if ocr == nil { ctx?.progress(n + 1, of: pages.count) }
        }
        pdf.closePDF()
        var result = raw
        var note: String?
        if let ocr {
            let recognised = try PDFOCR.run(raw, ocr, ctx: ctx)
            if let out = recognised.output { result = out } else { note = "No text was found, so the scan isn't searchable." }
        }
        try ctx?.check()
        let target = folder.appendingPathComponent("\(name).pdf")
        return (try PDFOutputPath.place(result, beside: target, suffix: ""), note)
    }
}

/// Hardware scanners through Image Capture. Nothing is browsed until `start()`; `stop()` releases everything.
final class PDFScannerController: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICScannerDeviceDelegate {
    @Published private(set) var scanners: [ICScannerDevice] = []
    @Published private(set) var searching = false
    @Published private(set) var status: String?
    @Published private(set) var scanning = false
    /// Image data of each scanned page.
    var onPage: ((Data) -> Void)?

    private var browser: ICDeviceBrowser?
    private var active: ICScannerDevice?
    private var folder: PDFScratch?

    var isRunning: Bool { browser != nil }

    func start() {
        guard browser == nil else { return }
        let b = ICDeviceBrowser()
        b.delegate = self
        let mask = ICDeviceTypeMask.scanner.rawValue | ICDeviceLocationTypeMask.local.rawValue
            | ICDeviceLocationTypeMask.shared.rawValue | ICDeviceLocationTypeMask.bonjour.rawValue
        b.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .scanner
        browser = b
        searching = true
        status = "Looking for scanners…"
        b.start()
    }

    func stop() {
        active?.cancelScan()
        active?.requestCloseSession()
        active?.delegate = nil
        active = nil
        browser?.stop()
        browser?.delegate = nil
        browser = nil
        folder = nil
        scanners = []
        searching = false
        scanning = false
        status = nil
    }

    func scan(_ device: ICScannerDevice) {
        guard !scanning else { return }
        do { folder = try PDFScratch() } catch { status = error.localizedDescription; return }
        scanning = true
        status = "Connecting to \(device.name ?? "the scanner")…"
        active = device
        device.delegate = self
        if device.hasOpenSession { configureAndScan(device) } else { device.requestOpenSession() }
    }

    private func configureAndScan(_ device: ICScannerDevice) {
        guard let folder else { return }
        device.transferMode = .fileBased
        device.downloadsDirectory = folder.dir
        device.documentName = "page"
        device.documentUTI = "public.jpeg"
        let unit = device.selectedFunctionalUnit
        unit.measurementUnit = .inches
        let resolutions = unit.supportedResolutions
        if let best = resolutions.first(where: { $0 >= 300 }) ?? resolutions.last { unit.resolution = best }
        unit.pixelDataType = .RGB
        unit.bitDepth = .depth8Bits
        unit.scanArea = NSRect(origin: .zero, size: unit.physicalSize)
        status = "Scanning…"
        device.requestScan()
    }

    private func fail(_ message: String) {
        scanning = false
        status = message
    }

    // MARK: Browser

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        if let scanner = device as? ICScannerDevice, !scanners.contains(scanner) { scanners.append(scanner) }
        if !moreComing { status = nil }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        scanners.removeAll { $0 === device }
        if active === device { active = nil; fail("The scanner disconnected.") }
    }

    // MARK: Device

    func didRemove(_ device: ICDevice) {
        scanners.removeAll { $0 === device }
        if active === device { active = nil; fail("The scanner disconnected.") }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error { fail(error.localizedDescription) }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}

    func deviceDidBecomeReady(_ device: ICDevice) {
        if scanning, let scanner = device as? ICScannerDevice, scanner === active { configureAndScan(scanner) }
    }

    // MARK: Scanning

    func scannerDevice(_ scanner: ICScannerDevice, didScanTo url: URL) {
        if let data = try? Data(contentsOf: url) { onPage?(data) }
        try? FileManager.default.removeItem(at: url)
    }

    func scannerDevice(_ scanner: ICScannerDevice, didCompleteScanWithError error: Error?) {
        scanning = false
        status = error?.localizedDescription
    }
}

// MARK: - HTML → PDF

struct PDFHTMLOptions: Equatable {
    var pageSize: PDFPageSizeChoice = .a4
    var landscape = false
    var margin: Double = 36

    var paper: CGSize {
        let p = pageSize.points ?? PDFPageSizeChoice.a4.points!
        return landscape ? CGSize(width: p.height, height: p.width) : p
    }
}

enum PDFHTMLSource: Equatable {
    /// A local file: rendered with every network request blocked.
    case file(URL)
    /// A live page, fetched only because the user asked for it.
    case web(URL)
}

enum PDFHTML {
    /// The web address typed by the user: http or https only (https assumed when no scheme is given).
    static func webURL(from text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if !s.contains("://") {
            // "host.tld/path" or "localhost:port" are addresses; "mailto:x" and "javascript:…" are not.
            let head = s.split(separator: "/").first.map(String.init) ?? s
            let parts = head.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 1 || (parts.count == 2 && Int(parts[1]) != nil),
                  head.contains(".") || parts[0] == "localhost" else { return nil }
            s = "https://" + s
        }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    /// A safe file name from a page title or address.
    static func fileName(title: String?, url: URL) -> String {
        let raw = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.host() ?? "Web page"
        let cleaned = raw.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines))
            .joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return cleaned.isEmpty ? "Web page" : String(cleaned.prefix(80))
    }

    /// Convert and save: beside a local file, or in Downloads for a web page. Safe to call from any thread.
    static func convert(_ source: PDFHTMLSource, _ options: PDFHTMLOptions, timeout: TimeInterval = 45,
                        ctx: PDFJobContext = PDFJobContext()) throws -> URL {
        try ctx.check()
        let scratch = try PDFScratch()
        let tmp = scratch.file("pdf")
        var outcome: Result<String?, Error>?
        let done = DispatchSemaphore(value: 0)
        let begin = {
            PDFHTMLRenderer.render(source, options, to: tmp, timeout: timeout, ctx: ctx) { result in
                outcome = result
                done.signal()
            }
        }
        if Thread.isMainThread {
            begin()
            while outcome == nil { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
        } else {
            DispatchQueue.main.async(execute: begin)
            done.wait()
        }
        let title = try outcome!.get()
        try ctx.check()
        switch source {
        case .file(let url):
            return try PDFOutputPath.place(tmp, beside: url, suffix: "")
        case .web(let url):
            let folder = URL(fileURLWithPath: FS.downloadsFolder, isDirectory: true)
            let target = folder.appendingPathComponent("\(fileName(title: title, url: url)).pdf")
            return try PDFOutputPath.place(tmp, beside: target, suffix: "")
        }
    }
}

/// An offscreen web view that loads one page and prints it to paginated PDF. Lives only for that conversion.
private final class PDFHTMLRenderer: NSObject, WKNavigationDelegate {
    private static var running: Set<PDFHTMLRenderer> = []

    private let source: PDFHTMLSource
    private let options: PDFHTMLOptions
    private let output: URL
    private var completion: ((Result<String?, Error>) -> Void)?
    private var webView: WKWebView?
    private var window: NSWindow?
    private var timeout: DispatchWorkItem?
    private var printing = false
    private var printReturned = false
    private var pending: Result<String?, Error>?

    private init(_ source: PDFHTMLSource, _ options: PDFHTMLOptions, _ output: URL,
                 _ completion: @escaping (Result<String?, Error>) -> Void) {
        self.source = source
        self.options = options
        self.output = output
        self.completion = completion
    }

    private var isOffline: Bool { if case .file = source { true } else { false } }

    /// Main thread only.
    static func render(_ source: PDFHTMLSource, _ options: PDFHTMLOptions, to output: URL, timeout: TimeInterval,
                       ctx: PDFJobContext, completion: @escaping (Result<String?, Error>) -> Void) {
        let r = PDFHTMLRenderer(source, options, output, completion)
        running.insert(r)
        let work = DispatchWorkItem { [weak r] in r?.finish(.failure(PDFError.invalid("The page took too long to load."))) }
        r.timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        ctx.onCancel { [weak r] in DispatchQueue.main.async { r?.finish(.failure(PDFError.cancelled)) } }
        r.prepare()
    }

    private func prepare() {
        guard completion != nil else { return }
        guard options.paper.width - 2 * options.margin >= 72, options.paper.height - 2 * options.margin >= 72 else {
            return finish(.failure(PDFError.invalid("The margins are larger than the page.")))
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()                    // no cookies or caches are kept
        guard isOffline else { return load(config) }
        // Local files stay offline: block every request that would leave this Mac, including from scripts.
        let rules = #"[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "versace-offline", encodedContentRuleList: rules) { [weak self] list, error in
            guard let self else { return }
            guard let list else {
                return self.finish(.failure(PDFError.invalid("Couldn't set up offline rendering: \(error?.localizedDescription ?? "unknown error")")))
            }
            config.userContentController.add(list)
            self.load(config)
        }
    }

    private func load(_ config: WKWebViewConfiguration) {
        guard completion != nil else { return }
        let size = CGSize(width: options.paper.width - 2 * options.margin, height: options.paper.height - 2 * options.margin)
        let view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: config)
        view.navigationDelegate = self
        let host = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentView = view                                        // never ordered on screen
        webView = view
        window = host
        switch source {
        case .file(let url): view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        case .web(let url): view.load(URLRequest(url: url))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        let allowed: Set<String> = isOffline ? ["file", "about", "data", "blob"] : ["http", "https", "about", "data", "blob"]
        decisionHandler(allowed.contains(scheme) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
            decisionHandler(.cancel)
            return finish(.failure(PDFError.invalid("The page answered with HTTP \(http.statusCode).")))
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A short pause lets layout (and on live pages, late content) settle.
        DispatchQueue.main.asyncAfter(deadline: .now() + (isOffline ? 0.3 : 1.2)) { [weak self] in self?.printPage() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loadFailed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loadFailed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(PDFError.invalid("The page crashed while loading.")))
    }

    private func loadFailed(_ error: Error) {
        finish(.failure(PDFError.invalid("The page couldn't be loaded: \(error.localizedDescription)")))
    }

    private func printPage() {
        guard completion != nil, !printing, let webView, let window else { return }
        printing = true
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: output])
        info.paperSize = options.paper
        info.topMargin = options.margin
        info.bottomMargin = options.margin
        info.leftMargin = options.margin
        info.rightMargin = options.margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let operation = webView.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = webView.bounds
        operation.runModal(for: window, delegate: self, didRun: #selector(printed(_:success:context:)), contextInfo: nil)
    }

    /// AppKit calls this on its printing thread: everything here must hop back to the main thread.
    @objc private func printed(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [self] in
            printReturned = true
            if let pending { return finish(pending) }
            guard success, let doc = PDFDocument(url: output), doc.pageCount > 0 else {
                return finish(.failure(PDFError.writeFailed("the page couldn't be turned into a PDF.")))
            }
            finish(.success(webView?.title))
        }
    }

    private func finish(_ result: Result<String?, Error>) {
        guard let completion else { return }
        if printing, !printReturned {
            pending = result                                        // finish once AppKit hands the view back
            return
        }
        self.completion = nil
        timeout?.cancel()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        window?.contentView = nil
        webView = nil
        window = nil
        Self.running.remove(self)
        completion(result)
    }
}
