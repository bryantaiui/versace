import CoreGraphics
import Foundation

// MARK: - Tools

enum PDFCategory: String, CaseIterable, Identifiable {
    case core, annotate, convert

    var id: String { rawValue }
    var title: String {
        switch self {
        case .core: "Core"
        case .annotate: "Annotate & Forms"
        case .convert: "Convert"
        }
    }
}

/// What a file can be used for. `of(_:)` returns nil for files no PDF tool accepts.
enum PDFFileKind: Equatable {
    case pdf, image, html, word, powerpoint, excel

    static let wordExtensions: Set<String> = ["doc", "docx"]
    static let powerpointExtensions: Set<String> = ["ppt", "pptx"]
    static let excelExtensions: Set<String> = ["xls", "xlsx"]
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff"]
    static let htmlExtensions: Set<String> = ["html", "htm"]

    /// The icon for a queued file.
    static func symbol(_ url: URL) -> String {
        switch of(url) {
        case .image: "photo"
        case .html: "globe"
        case .word: "doc.text"
        case .powerpoint: "play.rectangle"
        case .excel: "tablecells"
        case .pdf, nil: "doc.richtext"
        }
    }

    static func of(_ url: URL) -> PDFFileKind? {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" { return .pdf }
        if imageExtensions.contains(ext) { return .image }
        if htmlExtensions.contains(ext) { return .html }
        if wordExtensions.contains(ext) { return .word }
        if powerpointExtensions.contains(ext) { return .powerpoint }
        if excelExtensions.contains(ext) { return .excel }
        return nil
    }
}

/// Every tool in the suite, in display order.
enum PDFTool: String, CaseIterable, Identifiable {
    case merge, split, compress, organize, rotate, crop, compare, ocr, protect, unlock
    case edit, sign, forms, watermark, pageNumbers
    case pdfToJPG, imagesToPDF, scan, htmlToPDF
    case wordToPDF, pptToPDF, excelToPDF, pdfToWord, pdfToPPT, pdfToExcel, pdfToMarkdown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .merge: "Merge PDF"
        case .split: "Split PDF"
        case .compress: "Compress"
        case .rotate: "Rotate"
        case .crop: "Crop"
        case .protect: "Protect"
        case .unlock: "Unlock"
        case .organize: "Organize"
        case .compare: "Compare"
        case .edit: "Edit PDF"
        case .sign: "Sign"
        case .forms: "Forms"
        case .watermark: "Watermark"
        case .pageNumbers: "Page Numbers"
        case .pdfToJPG: "PDF → JPG"
        case .imagesToPDF: "JPG → PDF"
        case .ocr: "OCR PDF"
        case .scan: "Scan to PDF"
        case .htmlToPDF: "HTML → PDF"
        case .wordToPDF: "Word → PDF"
        case .pptToPDF: "PPT → PDF"
        case .excelToPDF: "Excel → PDF"
        case .pdfToWord: "PDF → Word"
        case .pdfToPPT: "PDF → PPT"
        case .pdfToExcel: "PDF → Excel"
        case .pdfToMarkdown: "PDF → Markdown"
        }
    }

    var symbol: String {
        switch self {
        case .merge: "doc.on.doc"
        case .split: "scissors"
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .rotate: "rotate.right"
        case .crop: "crop"
        case .protect: "lock"
        case .unlock: "lock.open"
        case .organize: "square.grid.2x2"
        case .compare: "rectangle.split.2x1"
        case .edit: "pencil.and.outline"
        case .sign: "signature"
        case .forms: "list.bullet.rectangle"
        case .watermark: "drop"
        case .pageNumbers: "number"
        case .pdfToJPG: "photo"
        case .imagesToPDF: "photo.on.rectangle"
        case .ocr: "text.viewfinder"
        case .scan: "scanner"
        case .htmlToPDF: "globe"
        case .wordToPDF: "doc.text"
        case .pptToPDF: "play.rectangle"
        case .excelToPDF: "tablecells"
        case .pdfToWord: "doc.append"
        case .pdfToPPT: "rectangle.on.rectangle"
        case .pdfToExcel: "tablecells.badge.ellipsis"
        case .pdfToMarkdown: "text.alignleft"
        }
    }

    var category: PDFCategory {
        switch self {
        case .merge, .split, .compress, .organize, .rotate, .crop, .compare, .ocr, .protect, .unlock: .core
        case .edit, .sign, .forms, .watermark, .pageNumbers: .annotate
        case .pdfToJPG, .imagesToPDF, .scan, .htmlToPDF, .wordToPDF, .pptToPDF, .excelToPDF,
             .pdfToWord, .pdfToPPT, .pdfToExcel, .pdfToMarkdown: .convert
        }
    }

    var accepts: PDFFileKind {
        switch self {
        case .imagesToPDF, .scan: .image
        case .htmlToPDF: .html
        case .wordToPDF: .word
        case .pptToPDF: .powerpoint
        case .excelToPDF: .excel
        default: .pdf
        }
    }
    /// Outside software this tool can't work without. (Markdown only benefits from the sidecar.)
    var dependency: PDFDependency? {
        switch self {
        case .wordToPDF, .pptToPDF, .excelToPDF: .libreOffice
        case .pdfToWord, .pdfToPPT, .pdfToExcel: .python
        default: nil
        }
    }
    /// Scanning starts from nothing; HTML → PDF can also start from a web address.
    var minFiles: Int { self == .merge || self == .compare ? 2 : self == .scan ? 0 : 1 }
    /// Interactive tools that only exist inside the Studio window.
    var needsStudio: Bool {
        switch self {
        case .organize, .compare, .edit, .sign, .forms, .scan: true
        default: false
        }
    }

    /// Runs straight away with the current settings when the queued files fit; the others need input first.
    var runsInOneClick: Bool {
        switch self {
        case .merge, .compress, .rotate, .ocr, .pdfToJPG, .imagesToPDF, .htmlToPDF, .wordToPDF, .pptToPDF, .excelToPDF,
             .pdfToWord, .pdfToPPT, .pdfToExcel, .pdfToMarkdown: true
        case .split, .organize, .crop, .compare, .protect, .unlock, .edit, .sign, .forms, .watermark, .pageNumbers, .scan: false
        }
    }

    var runTitle: String {
        switch self {
        case .merge: "Merge"
        case .split: "Split"
        case .compress: "Compress"
        case .rotate: "Rotate"
        case .crop: "Crop"
        case .protect: "Protect"
        case .unlock: "Unlock"
        case .organize: "Save Organized PDF"
        case .compare: "Compare"
        case .edit: "Save Edited PDF"
        case .sign: "Save Signed PDF"
        case .forms: "Save Form"
        case .watermark: "Add Watermark"
        case .pageNumbers: "Add Numbers"
        case .pdfToJPG: "Export JPG"
        case .imagesToPDF: "Create PDF"
        case .ocr: "Make Searchable"
        case .scan: "Save Scan"
        case .htmlToPDF, .wordToPDF, .pptToPDF, .excelToPDF, .pdfToWord, .pdfToPPT, .pdfToExcel, .pdfToMarkdown: "Convert"
        }
    }

    var workingTitle: String {
        switch self {
        case .merge: "Merging…"
        case .split: "Splitting…"
        case .compress: "Compressing…"
        case .rotate: "Rotating…"
        case .crop: "Cropping…"
        case .protect: "Protecting…"
        case .unlock: "Unlocking…"
        case .organize, .edit, .sign, .forms: "Saving…"
        case .compare: "Comparing…"
        case .watermark: "Stamping…"
        case .pageNumbers: "Numbering…"
        case .pdfToJPG: "Exporting…"
        case .imagesToPDF, .htmlToPDF, .wordToPDF, .pptToPDF, .excelToPDF, .pdfToWord, .pdfToPPT, .pdfToExcel,
             .pdfToMarkdown: "Converting…"
        case .ocr: "Reading text…"
        case .scan: "Saving scan…"
        }
    }

    var missingFilesMessage: String {
        switch accepts {
        case .pdf: minFiles > 1 ? "Add at least \(minFiles) PDFs first." : "Add a PDF first."
        case .image: "Add an image first."
        case .html: "Add an HTML file, or enter a web address."
        case .word: "Add a Word document first."
        case .powerpoint: "Add a PowerPoint file first."
        case .excel: "Add an Excel workbook first."
        }
    }

    /// Files from `urls` this tool can work on, keeping their order.
    func usable(_ urls: [URL]) -> [URL] { urls.filter { PDFFileKind.of($0) == accepts } }

    /// Tools worth offering first for a set of dropped files.
    static func suggestions(for urls: [URL]) -> [PDFTool] {
        let kinds = urls.compactMap(PDFFileKind.of)
        let pdfs = kinds.filter { $0 == .pdf }.count
        let images = kinds.filter { $0 == .image }.count
        let pages = kinds.filter { $0 == .html }.count
        var out: [PDFTool] = []
        if pdfs == 2 { out += [.merge, .compare, .compress, .rotate] }
        else if pdfs > 2 { out += [.merge, .compress, .rotate] }
        else if pdfs == 1 { out += [.compress, .ocr, .split, .organize, .rotate, .protect, .pdfToMarkdown] }
        if images >= 1 { out.append(.imagesToPDF) }
        if pages >= 1 { out.append(.htmlToPDF) }
        if kinds.contains(.word) { out.append(.wordToPDF) }
        if kinds.contains(.powerpoint) { out.append(.pptToPDF) }
        if kinds.contains(.excel) { out.append(.excelToPDF) }
        return out
    }
}

// MARK: - Errors

enum PDFError: LocalizedError, Equatable {
    case unreadable(String)
    case locked(String)
    case restricted(String)
    case wrongPassword(String)
    case needsOwnerPassword(String)
    case notProtected(String)
    case alreadyProtected(String)
    case badRange(String)
    case invalid(String)
    case writeFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unreadable(let n): "“\(n)” couldn't be opened."
        case .locked(let n): "“\(n)” is password protected. Unlock it first."
        case .restricted(let n): "“\(n)” doesn't allow this. Unlock it with its owner password first."
        case .wrongPassword(let n): "Wrong password for “\(n)”."
        case .needsOwnerPassword(let n): "“\(n)” has restrictions: its owner password is needed to remove them."
        case .notProtected(let n): "“\(n)” isn't password protected."
        case .alreadyProtected(let n): "“\(n)” is already protected. Unlock it first."
        case .badRange(let m): m
        case .invalid(let m): m
        case .writeFailed(let m): "Couldn't save: \(m)"
        case .cancelled: "Cancelled."
        }
    }
}

// MARK: - Page selection

enum PDFPageRange {
    /// "1-3, 5, 8-10" → [[0,1,2], [4], [7,8,9]] (zero-based). Throws on anything outside 1…pageCount.
    static func groups(_ text: String, pageCount: Int) throws -> [[Int]] {
        let normalised = text.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
        let tokens = normalised.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !tokens.isEmpty else { throw PDFError.badRange("Enter pages, for example 1-3, 5.") }
        return try tokens.map { token in
            let parts = token.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count <= 2, let a = Int(parts[0]), let b = Int(parts[parts.count - 1]) else {
                throw PDFError.badRange("“\(token)” isn't a page or a range.")
            }
            guard a <= b else { throw PDFError.badRange("“\(token)” runs backwards.") }
            guard a >= 1, b <= pageCount else {
                throw PDFError.badRange("“\(token)” is outside pages 1-\(pageCount).")
            }
            return Array((a - 1)...(b - 1))
        }
    }
}

/// Which pages an edit applies to.
enum PDFPageScope: Equatable {
    case all, odd, even
    case custom(String)

    /// Sorted, unique, zero-based indices. Odd/even refer to the page numbers people see (1-based).
    func indices(pageCount: Int) throws -> [Int] {
        let out: [Int]
        switch self {
        case .all: out = Array(0..<max(0, pageCount))
        case .odd: out = stride(from: 0, to: pageCount, by: 2).map { $0 }
        case .even: out = stride(from: 1, to: pageCount, by: 2).map { $0 }
        case .custom(let text):
            out = Array(Set(try PDFPageRange.groups(text, pageCount: pageCount).flatMap { $0 })).sorted()
        }
        guard !out.isEmpty else { throw PDFError.badRange("No pages match that selection.") }
        return out
    }
}

// MARK: - Geometry

/// Margins as seen on screen (after page rotation), in PDF points.
struct PDFMargins: Equatable {
    var top: Double = 0
    var left: Double = 0
    var bottom: Double = 0
    var right: Double = 0
    var isZero: Bool { top == 0 && left == 0 && bottom == 0 && right == 0 }
}

enum PDFGeometry {
    static func normalized(_ rotation: Int) -> Int { ((rotation % 360) + 360) % 360 }

    /// Size of a page box as displayed.
    static func visualSize(_ size: CGSize, rotation: Int) -> CGSize {
        normalized(rotation) % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// Maps "what you see" coordinates (origin bottom-left of the displayed crop box) into the page's own space.
    static func visualToPage(_ box: CGRect, rotation: Int) -> CGAffineTransform {
        switch normalized(rotation) {
        case 90: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.maxX, ty: box.minY)
        case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.maxX, ty: box.maxY)
        case 270: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: box.minX, ty: box.maxY)
        default: CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: box.minX, ty: box.minY)
        }
    }

    /// `box` (page space) shrunk by margins given as the viewer sees them.
    static func inset(_ box: CGRect, by m: PDFMargins, rotation: Int) -> CGRect {
        let size = visualSize(box.size, rotation: rotation)
        // (CGRect.width is always positive, so check the raw numbers before building the rectangle.)
        let width = size.width - m.left - m.right, height = size.height - m.top - m.bottom
        guard width > 0, height > 0 else { return .zero }
        return CGRect(x: m.left, y: m.bottom, width: width, height: height).applying(visualToPage(box, rotation: rotation))
    }
}

// MARK: - Options

enum PDFSplitMode: Equatable {
    case ranges(String)
    case every(Int)
    case eachPage
}

enum PDFCompressPreset: String, CaseIterable, Identifiable {
    case light, balanced, maximum

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var jpegQuality: Double {
        switch self { case .light: 0.85; case .balanced: 0.65; case .maximum: 0.4 }
    }
    var dpi: Int {
        switch self { case .light: 240; case .balanced: 180; case .maximum: 120 }
    }
}

struct PDFColor: Equatable, Hashable {
    var r: Double, g: Double, b: Double
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    static let black = PDFColor(r: 0, g: 0, b: 0)
    static let gray = PDFColor(r: 0.5, g: 0.5, b: 0.5)
    static let white = PDFColor(r: 1, g: 1, b: 1)
    static let red = PDFColor(r: 0.85, g: 0.12, b: 0.12)
    static let blue = PDFColor(r: 0.1, g: 0.35, b: 0.85)
    static let green = PDFColor(r: 0.1, g: 0.55, b: 0.25)
    static let swatches: [PDFColor] = [.black, .gray, .red, .blue, .green, .white]
}

enum PDFFontChoice: String, CaseIterable, Identifiable {
    case helvetica = "Helvetica"
    case helveticaBold = "Helvetica-Bold"
    case times = "Times-Roman"
    case courier = "Courier"

    var id: String { rawValue }
    var title: String {
        switch self { case .helvetica: "Helvetica"; case .helveticaBold: "Bold"; case .times: "Times"; case .courier: "Courier" }
    }
}

enum PDFAnchor: String, CaseIterable, Identifiable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    var id: String { rawValue }
    /// 0 = left/bottom, 0.5 = middle, 1 = right/top.
    var unit: CGPoint {
        switch self {
        case .topLeft: CGPoint(x: 0, y: 1)
        case .top: CGPoint(x: 0.5, y: 1)
        case .topRight: CGPoint(x: 1, y: 1)
        case .left: CGPoint(x: 0, y: 0.5)
        case .center: CGPoint(x: 0.5, y: 0.5)
        case .right: CGPoint(x: 1, y: 0.5)
        case .bottomLeft: CGPoint(x: 0, y: 0)
        case .bottom: CGPoint(x: 0.5, y: 0)
        case .bottomRight: CGPoint(x: 1, y: 0)
        }
    }

    /// Centre for content of `size` placed at this anchor inside `page`, keeping `margin` from the edges.
    func center(for size: CGSize, in page: CGSize, margin: CGFloat) -> CGPoint {
        func place(_ u: CGFloat, _ extent: CGFloat, _ length: CGFloat) -> CGFloat {
            let lo = margin + extent / 2, hi = length - margin - extent / 2
            if u == 0 { return lo }
            if u == 1 { return hi }
            return length / 2
        }
        return CGPoint(x: place(unit.x, size.width, page.width), y: place(unit.y, size.height, page.height))
    }
}

struct PDFWatermarkOptions: Equatable {
    var text = "CONFIDENTIAL"
    /// When set, the image is stamped instead of the text.
    var imageURL: URL? = nil
    var font: PDFFontChoice = .helveticaBold
    var fontSize: Double = 54
    var color: PDFColor = .gray
    var opacity: Double = 0.3
    /// Degrees, counter-clockwise.
    var angle: Double = 45
    var tiled = false
    var anchor: PDFAnchor = .center
    /// Image width as a fraction of the page width.
    var imageScale: Double = 0.4
    var margin: Double = 36
    var scope: PDFPageScope = .all
}

enum PDFNumberPosition: String, CaseIterable, Identifiable {
    case topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight

    var id: String { rawValue }
    var title: String {
        switch self {
        case .topLeft: "Top left"
        case .topCenter: "Top center"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomCenter: "Bottom center"
        case .bottomRight: "Bottom right"
        }
    }
    var anchor: PDFAnchor {
        switch self {
        case .topLeft: .topLeft
        case .topCenter: .top
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomCenter: .bottom
        case .bottomRight: .bottomRight
        }
    }
}

enum PDFNumberFormat: String, CaseIterable, Identifiable {
    case plain, fraction, pageOf

    var id: String { rawValue }
    var title: String { text(1, of: 9).replacingOccurrences(of: "9", with: "N") }
    func text(_ n: Int, of total: Int) -> String {
        switch self {
        case .plain: "\(n)"
        case .fraction: "\(n) / \(total)"
        case .pageOf: "Page \(n) of \(total)"
        }
    }
}

struct PDFPageNumberOptions: Equatable {
    var position: PDFNumberPosition = .bottomCenter
    var format: PDFNumberFormat = .plain
    var start = 1
    var skipFirst = false
    var font: PDFFontChoice = .helvetica
    var fontSize: Double = 11
    var color: PDFColor = .black
    var margin: Double = 28

    /// The label for each page that gets one. Numbering begins at `start` on the first numbered page.
    func labels(pageCount: Int) -> [Int: String] {
        let first = skipFirst ? 1 : 0
        guard pageCount > first else { return [:] }
        let last = start + (pageCount - first) - 1
        return Dictionary(uniqueKeysWithValues: (first..<pageCount).map { ($0, format.text(start + $0 - first, of: last)) })
    }
}

struct PDFJPGOptions: Equatable {
    var dpi = 150
    var quality: Double = 0.85
    var scope: PDFPageScope = .all
    static let dpiChoices = [72, 150, 300]
}

enum PDFPageSizeChoice: String, CaseIterable, Identifiable {
    case fit, a4, letter

    var id: String { rawValue }
    var title: String {
        switch self { case .fit: "Fit"; case .a4: "A4"; case .letter: "Letter" }
    }
    /// Portrait size in points; nil for "fit".
    var points: CGSize? {
        switch self {
        case .fit: nil
        case .a4: CGSize(width: 595.28, height: 841.89)
        case .letter: CGSize(width: 612, height: 792)
        }
    }
}

enum PDFOrientationChoice: String, CaseIterable, Identifiable {
    case auto, portrait, landscape
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct PDFImagesOptions: Equatable {
    var pageSize: PDFPageSizeChoice = .fit
    var orientation: PDFOrientationChoice = .auto
    var margin: Double = 0
}

// MARK: - Output naming

/// Outputs go next to the input under a name that is not taken. Nothing is ever overwritten: files are produced in a
/// scratch folder first and then *moved* into place, and a move fails rather than replace an existing item.
enum PDFOutputPath {
    /// `lecture.pdf` + "-compressed" → `lecture-compressed.pdf`, then `-2`, `-3`, …
    static func candidate(beside input: URL, suffix: String, ext: String?, attempt: Int) -> URL {
        var stem = input.deletingPathExtension().lastPathComponent
        // File names are limited to 255 bytes; leave room for the suffix, counter and extension.
        while stem.utf8.count > 200 { stem.removeLast() }
        var name = stem + suffix + (attempt > 1 ? "-\(attempt)" : "")
        if let ext, !ext.isEmpty { name += ".\(ext)" }
        return input.deletingLastPathComponent().appendingPathComponent(name, isDirectory: ext == nil)
    }

    static func unique(beside input: URL, suffix: String, ext: String? = "pdf") -> URL {
        var n = 1
        while true {
            let u = candidate(beside: input, suffix: suffix, ext: ext, attempt: n)
            if !FS.exists(u.path) { return u }
            n += 1
        }
    }

    /// Move a finished file (or folder, with `ext: nil`) from scratch space to the first free name beside `input`.
    static func place(_ item: URL, beside input: URL, suffix: String, ext: String? = "pdf") throws -> URL {
        var n = 1
        while true {
            let dest = candidate(beside: input, suffix: suffix, ext: ext, attempt: n)
            if !FS.exists(dest.path) {
                do {
                    try FileManager.default.moveItem(at: item, to: dest)
                    return dest
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    // Appeared between the check and the move: try the next name.
                } catch {
                    throw PDFError.writeFailed(error.localizedDescription)
                }
            }
            n += 1
        }
    }
}

/// A private temporary folder for one job's intermediate files; removed when the job ends.
final class PDFScratch {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("versace-pdf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func file(_ ext: String) -> URL { dir.appendingPathComponent("\(UUID().uuidString).\(ext)") }

    deinit { try? FileManager.default.removeItem(at: dir) }
}

// MARK: - Jobs

/// Progress and cancellation shared between a running job and the UI.
final class PDFJobContext: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var cancelHandlers: [() -> Void] = []
    /// Called on the job's thread with a fraction 0…1.
    var onProgress: ((Double) -> Void)?
    private var base = 0.0, span = 1.0

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func cancel() {
        lock.lock()
        cancelled = true
        let handlers = cancelHandlers
        cancelHandlers = []
        lock.unlock()
        handlers.forEach { $0() }
    }

    /// Run `handler` when the job is cancelled (immediately if it already was).
    func onCancel(_ handler: @escaping () -> Void) {
        lock.lock()
        if cancelled { lock.unlock(); handler(); return }
        cancelHandlers.append(handler)
        lock.unlock()
    }

    func check() throws { if isCancelled { throw PDFError.cancelled } }

    /// Map subsequent progress reports into a slice of the whole job (used for batches).
    func slice(_ index: Int, of count: Int) {
        span = 1 / Double(max(1, count))
        base = Double(index) * span
    }

    func progress(_ done: Int, of total: Int) {
        onProgress?(base + span * Double(done) / Double(max(1, total)))
    }
}

enum PDFOperation: Equatable {
    case merge
    case split(PDFSplitMode)
    case compress(PDFCompressPreset)
    case rotate(degrees: Int, scope: PDFPageScope)
    case crop(PDFMargins, scope: PDFPageScope)
    case protect(user: String, owner: String)
    case unlock(password: String)
    case watermark(PDFWatermarkOptions)
    case pageNumbers(PDFPageNumberOptions)
    case pdfToJPG(PDFJPGOptions)
    case imagesToPDF(PDFImagesOptions)
    /// The new page list, drawn from the request's inputs.
    case organize([PDFPageRef])
    case edit(PDFEditPlan)
    case ocr(PDFOCROptions)
    /// Captured pages saved into `folder` (the request has no input files).
    case scan([PDFScanPage], folder: URL, ocr: PDFOCROptions?)
    /// Local HTML files (the request's inputs).
    case htmlToPDF(PDFHTMLOptions)
    /// A live web page (no input files; uses the network).
    case webToPDF(URL, PDFHTMLOptions)
    /// Word, PowerPoint or Excel → PDF through LibreOffice.
    case officeToPDF(PDFTool)
    /// PDF → Word, PowerPoint, Excel or Markdown (`combined`: all Excel tables on one sheet).
    case export(PDFExportFormat, combined: Bool)

    var tool: PDFTool {
        switch self {
        case .merge: .merge
        case .split: .split
        case .compress: .compress
        case .rotate: .rotate
        case .crop: .crop
        case .protect: .protect
        case .unlock: .unlock
        case .watermark: .watermark
        case .pageNumbers: .pageNumbers
        case .pdfToJPG: .pdfToJPG
        case .imagesToPDF: .imagesToPDF
        case .organize: .organize
        case .edit(let plan): plan.suffix == "-signed" ? .sign : plan.suffix == "-form" ? .forms : .edit
        case .ocr: .ocr
        case .scan: .scan
        case .htmlToPDF, .webToPDF: .htmlToPDF
        case .officeToPDF(let tool): tool
        case .export(let format, _):
            switch format { case .docx: .pdfToWord; case .pptx: .pdfToPPT; case .xlsx: .pdfToExcel; case .markdown: .pdfToMarkdown }
        }
    }

    /// True when all inputs become one output; otherwise each input is processed on its own.
    var combinesInputs: Bool {
        switch self {
        case .merge, .imagesToPDF, .organize: true
        default: false
        }
    }
}

struct PDFRequest: Equatable {
    var operation: PDFOperation
    var inputs: [URL]
}

struct PDFJobResult: Equatable {
    /// New files or folders, in the order produced.
    var outputs: [URL] = []
    /// Things worth telling the user: skipped files, "couldn't shrink further", …
    var notes: [String] = []
}
