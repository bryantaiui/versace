import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - Runner

/// Turns a request into engine calls. Synchronous: call it off the main thread (tests call it directly).
enum PDFRunner {
    static func run(_ request: PDFRequest, ctx: PDFJobContext = PDFJobContext()) throws -> PDFJobResult {
        let inputs = request.inputs
        var result = PDFJobResult()
        switch request.operation {
        case .scan(let pages, let folder, let ocr):
            let saved = try PDFScan.export(pages, to: folder, ocr: ocr, ctx: ctx)
            result.outputs = [saved.output]
            if let note = saved.note { result.notes.append(note) }
            return result
        case .webToPDF(let address, let options):
            result.outputs = [try PDFHTML.convert(.web(address), options, ctx: ctx)]
            return result
        default:
            guard !inputs.isEmpty else { throw PDFError.invalid("No files to work on.") }
        }
        switch request.operation {
        case .merge:
            result.outputs = [try PDFEngineCore.merge(inputs, ctx: ctx)]
        case .imagesToPDF(let o):
            result.outputs = [try PDFEngineRender.imagesToPDF(inputs, o, ctx: ctx)]
        case .organize(let pages):
            result.outputs = [try PDFEngineCore.organize(inputs, pages: pages, ctx: ctx)]
        default:
            // One output per input. In a batch, one bad file doesn't stop the others.
            var firstError: Error?
            for (i, url) in inputs.enumerated() {
                try ctx.check()
                ctx.slice(i, of: inputs.count)
                do {
                    if case .ocr(let options) = request.operation {
                        let read = try PDFOCR.run(url, options, ctx: ctx)
                        if let out = read.output { result.outputs.append(out) }
                        if let note = read.note { result.notes.append(note) }
                    } else if case .export(let format, let combined) = request.operation {
                        let converted = try PDFSidecar.export(url, to: format, combined: combined, ctx: ctx)
                        result.outputs.append(converted.output)
                        if let note = converted.note { result.notes.append(note) }
                    } else if let out = try single(request.operation, url, ctx: ctx) {
                        result.outputs.append(out)
                    } else {
                        result.notes.append("“\(url.lastPathComponent)” is already as small as it gets: nothing saved.")
                    }
                } catch {
                    if error as? PDFError == .cancelled {
                        if result.outputs.isEmpty { throw error }
                        result.notes.append("Cancelled.")
                        return result
                    }
                    firstError = firstError ?? error
                    result.notes.append(error.localizedDescription)
                }
            }
            if result.outputs.isEmpty, let firstError { throw firstError }
        }
        return result
    }

    private static func single(_ op: PDFOperation, _ url: URL, ctx: PDFJobContext) throws -> URL? {
        switch op {
        case .split(let mode): try PDFEngineCore.split(url, mode, ctx: ctx)
        case .compress(let preset): try PDFEngineRender.compress(url, preset, ctx: ctx)
        case .rotate(let degrees, let scope): try PDFEngineCore.rotate(url, degrees: degrees, scope: scope, ctx: ctx)
        case .crop(let margins, let scope): try PDFEngineCore.crop(url, margins: margins, scope: scope, ctx: ctx)
        case .protect(let user, let owner): try PDFEngineCore.protect(url, user: user, owner: owner, ctx: ctx)
        case .unlock(let password): try PDFEngineCore.unlock(url, password: password, ctx: ctx)
        case .watermark(let o): try PDFEngineRender.watermark(url, o, ctx: ctx)
        case .pageNumbers(let o): try PDFEngineRender.pageNumbers(url, o, ctx: ctx)
        case .pdfToJPG(let o): try PDFEngineRender.pdfToJPG(url, o, ctx: ctx)
        case .edit(let plan): try PDFEngineAnnotate.export(url, plan, ctx: ctx)
        case .htmlToPDF(let o): try PDFHTML.convert(.file(url), o, ctx: ctx)
        case .officeToPDF: try PDFSidecar.officeToPDF(url, ctx: ctx)
        case .merge, .imagesToPDF, .organize, .ocr, .scan, .webToPDF, .export: throw PDFError.invalid("Not a single-file operation.")
        }
    }
}

// MARK: - Shelf quick actions

/// What the Shelf offers for the current selection.
enum ShelfPDFAction: String, CaseIterable, Identifiable {
    case compress, ocr, split, rotate, merge, compare, openStudio, convertToPDF

    var id: String { rawValue }
    var title: String {
        switch self {
        case .compress: "Compress"
        case .ocr: "OCR"
        case .split: "Split…"
        case .rotate: "Rotate 90°"
        case .merge: "Merge PDFs"
        case .compare: "Compare"
        case .openStudio: "Open in PDF Studio"
        case .convertToPDF: "Convert to PDF"
        }
    }
    var symbol: String {
        switch self {
        case .compress: PDFTool.compress.symbol
        case .ocr: PDFTool.ocr.symbol
        case .split: PDFTool.split.symbol
        case .rotate: PDFTool.rotate.symbol
        case .merge: PDFTool.merge.symbol
        case .compare: PDFTool.compare.symbol
        case .openStudio: "macwindow"
        case .convertToPDF: PDFTool.imagesToPDF.symbol
        }
    }

    /// Actions only appear when the whole selection is PDFs, or the whole selection is images.
    static func actions(for urls: [URL]) -> [ShelfPDFAction] {
        guard !urls.isEmpty else { return [] }
        let kinds = urls.map(PDFFileKind.of)
        if kinds.allSatisfy({ $0 == .pdf }) {
            if urls.count == 1 { return [.compress, .ocr, .split, .rotate, .openStudio] }
            return urls.count == 2 ? [.merge, .compare, .openStudio] : [.merge, .openStudio]
        }
        if kinds.allSatisfy({ $0 == .image }) { return [.convertToPDF] }
        return []
    }
}

extension ShelfModel {
    /// The selected files oldest-first (the order they were put on the Shelf), which is the natural merge order.
    var selectedURLsOldestFirst: [URL] { shelf.reversed().filter { selected.contains($0.id) }.map(\.url) }
}

// MARK: - Store

/// State of the PDF tools: the queued files, each tool's settings, and the one running job. Idle until asked.
final class PDFStore: ObservableObject {
    struct Running: Equatable {
        var tool: PDFTool
        var progress: Double
    }

    struct Toast: Equatable, Identifiable {
        var id = UUID()
        var message: String
        var isError = false
        var outputs: [URL] = []
    }

    enum SplitKind: String, CaseIterable, Identifiable {
        case ranges, every, eachPage
        var id: String { rawValue }
        var title: String {
            switch self { case .ranges: "Ranges"; case .every: "Every N"; case .eachPage: "Each page" }
        }
    }

    let shelf: ShelfModel

    @Published private(set) var files: [URL] = []
    /// The tool whose options are showing (nil = the tool grid).
    @Published var tool: PDFTool? = nil
    @Published private(set) var running: Running? = nil
    @Published private(set) var toast: Toast? = nil
    @Published var dragActive = false
    /// The tool selected in the Studio window.
    @Published var studioTool: PDFTool = .organize
    /// Saved signatures, newest first (read when the Sign tool is first shown).
    @Published private(set) var signatures: [URL] = []
    var signatureStore = PDFSignatureStore.standard

    // Settings, remembered while the app runs.
    @Published var splitKind: SplitKind = .ranges
    @Published var splitRanges = ""
    @Published var splitEvery = 1
    @Published var compressPreset: PDFCompressPreset = .balanced
    @Published var rotateDegrees = 90
    @Published var rotateScope: PDFPageScope = .all
    @Published var cropMargins = PDFMargins()
    @Published var cropScope: PDFPageScope = .all
    @Published var watermark = PDFWatermarkOptions()
    @Published var numbers = PDFPageNumberOptions()
    @Published var jpg = PDFJPGOptions()
    @Published var images = PDFImagesOptions()
    @Published var ocr = PDFOCROptions()
    @Published var html = PDFHTMLOptions()
    /// The web address typed for HTML → PDF.
    @Published var webAddress = ""
    @Published var excelCombined = false
    /// What outside software was found; nil until a tool that cares is opened or used.
    @Published private(set) var sidecar: PDFSidecarStatus?
    // Passwords live only until the job that uses them finishes.
    @Published var password = ""
    @Published var passwordAgain = ""
    @Published var ownerPassword = ""

    /// Files were saved (the shell flashes the menu bar icon).
    var onExported: (() -> Void)?
    /// Bring the PDF tab forward (a Shelf action that needs settings).
    var onShowTab: (() -> Void)?
    /// Show the Studio window.
    var onOpenStudio: (() -> Void)?

    private var job: PDFJobContext?
    private var toastWork: DispatchWorkItem?

    init(shelf: ShelfModel) { self.shelf = shelf }

    // MARK: Queue

    /// Queue files the tools understand. Returns false when none of them are usable.
    @discardableResult
    func addFiles(_ urls: [URL]) -> Bool {
        let usable = urls.filter { $0.isFileURL && PDFFileKind.of($0) != nil }.map(\.standardizedFileURL)
        guard !usable.isEmpty else {
            if !urls.isEmpty { show("Only PDFs, images, HTML and Office files work here.", error: true) }
            return false
        }
        for u in usable where !files.contains(u) { files.append(u) }
        return true
    }

    func setFiles(_ urls: [URL]) {
        files = []
        addFiles(urls)
    }

    func remove(_ url: URL) { files.removeAll { $0 == url } }
    func clearFiles() { files = [] }

    /// Drag reordering in the Studio's file list.
    func moveFiles(from source: IndexSet, to destination: Int) {
        let moving = source.map { files[$0] }
        var rest = files.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let at = destination - source.filter { $0 < destination }.count
        rest.insert(contentsOf: moving, at: max(0, min(rest.count, at)))
        files = rest
    }

    /// Move a file earlier or later among the files `tool` uses (sets the merge / page order).
    func move(_ url: URL, by delta: Int, among tool: PDFTool) {
        let peers = tool.usable(files)
        guard let i = peers.firstIndex(of: url), peers.indices.contains(i + delta),
              let a = files.firstIndex(of: url), let b = files.firstIndex(of: peers[i + delta]) else { return }
        files.swapAt(a, b)
    }

    // MARK: Running

    /// The operation `tool` would run with the current settings.
    func operation(for tool: PDFTool) throws -> PDFOperation {
        switch tool {
        case .merge: return .merge
        case .split:
            switch splitKind {
            case .ranges:
                guard !splitRanges.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw PDFError.badRange("Enter pages, for example 1-3, 5.")
                }
                return .split(.ranges(splitRanges))
            case .every: return .split(.every(splitEvery))
            case .eachPage: return .split(.eachPage)
            }
        case .compress: return .compress(compressPreset)
        case .rotate: return .rotate(degrees: rotateDegrees, scope: rotateScope)
        case .crop:
            guard !cropMargins.isZero else { throw PDFError.invalid("Set at least one margin to crop.") }
            return .crop(cropMargins, scope: cropScope)
        case .protect:
            guard !password.isEmpty else { throw PDFError.invalid("Enter a password.") }
            guard password == passwordAgain else { throw PDFError.invalid("The passwords don't match.") }
            return .protect(user: password, owner: ownerPassword)
        case .unlock:
            guard !password.isEmpty else { throw PDFError.invalid("Enter the password.") }
            return .unlock(password: password)
        case .watermark: return .watermark(watermark)
        case .pageNumbers: return .pageNumbers(numbers)
        case .pdfToJPG: return .pdfToJPG(jpg)
        case .imagesToPDF: return .imagesToPDF(images)
        case .ocr: return .ocr(ocr)
        case .htmlToPDF: return .htmlToPDF(html)
        case .wordToPDF, .pptToPDF, .excelToPDF: return .officeToPDF(tool)
        case .pdfToWord: return .export(.docx, combined: false)
        case .pdfToPPT: return .export(.pptx, combined: false)
        case .pdfToExcel: return .export(.xlsx, combined: excelCombined)
        case .pdfToMarkdown: return .export(.markdown, combined: false)
        case .organize, .compare, .edit, .sign, .forms, .scan:
            throw PDFError.invalid("\(tool.title) works inside PDF Studio.")
        }
    }

    func isReady(_ tool: PDFTool) -> Bool { tool.usable(files).count >= tool.minFiles }

    /// A tool was clicked: one-click tools run when the queue fits them (otherwise show their settings here);
    /// interactive tools open in the Studio with the queued files.
    func activate(_ tool: PDFTool) {
        if tool.runsInOneClick {
            if isReady(tool) && !isMissingDependency(tool) { run(tool) } else { open(tool) }
        } else {
            openStudio(tool)
        }
    }

    /// Open the Studio window, optionally on a tool. Without a window to open (previews), settings show in the tab.
    func openStudio(_ tool: PDFTool? = nil) {
        if let tool { studioTool = tool }
        if let onOpenStudio {
            closeTool()
            onOpenStudio()
        } else if let tool, !tool.needsStudio {
            open(tool)
        }
    }

    func open(_ tool: PDFTool) {
        if tool == .protect || tool == .unlock { clearPasswords() }
        self.tool = tool
    }

    func closeTool() {
        tool = nil
        clearPasswords()
    }

    /// Run `tool` with the current settings on the queued files it accepts, or just on `targets`.
    func run(_ tool: PDFTool, on targets: [URL]? = nil) {
        let inputs = tool.usable(targets ?? files)
        guard inputs.count >= tool.minFiles else {
            show(tool.missingFilesMessage, error: true)
            return
        }
        if let need = tool.dependency, isMissingDependency(tool) {
            show("\(need.title). See the setup steps.", error: true)
            return
        }
        do { start(PDFRequest(operation: try operation(for: tool), inputs: inputs)) }
        catch { show(error.localizedDescription, error: true) }
    }

    // MARK: Outside software

    /// Look again for LibreOffice and the Python sidecar (file checks only).
    func refreshSidecar() {
        let found = PDFSidecar.detect()
        if found != sidecar { sidecar = found }
    }

    /// What the last check found, without touching the disk (for drawing).
    func isKnownMissing(_ tool: PDFTool) -> Bool {
        guard let need = tool.dependency, let sidecar else { return false }
        return !need.isMet(by: sidecar)
    }

    /// Whether `tool` can't run for lack of outside software. Checks the disk, so call it on use, not while drawing.
    func isMissingDependency(_ tool: PDFTool) -> Bool {
        guard let need = tool.dependency else { return false }
        refreshSidecar()
        return !(sidecar.map(need.isMet) ?? false)
    }

    /// Fetch the typed web address and save it as a PDF. The only thing in the PDF tools that uses the network,
    /// and only when this is asked for.
    func convertWebPage() {
        guard let url = PDFHTML.webURL(from: webAddress) else {
            show("Enter a web address starting with http:// or https://.", error: true)
            return
        }
        start(PDFRequest(operation: .webToPDF(url, html), inputs: []))
    }

    /// Run one job in the background. Only one runs at a time.
    func start(_ request: PDFRequest, completion: ((Result<PDFJobResult, Error>) -> Void)? = nil) {
        guard running == nil else {
            show("Wait for the current job to finish.", error: true)
            completion?(.failure(PDFError.invalid("Busy.")))
            return
        }
        let ctx = PDFJobContext()
        job = ctx
        toast = nil
        let tool = request.operation.tool
        running = Running(tool: tool, progress: 0)
        var lastReported = 0.0                                   // touched only on the job's thread
        ctx.onProgress = { [weak self] p in
            guard p - lastReported >= 0.02 || p >= 1 else { return }
            lastReported = p
            DispatchQueue.main.async {
                guard let self, self.job === ctx else { return }
                self.running?.progress = p
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try PDFRunner.run(request, ctx: ctx) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.finish(result)
                completion?(result)
            }
        }
    }

    func cancel() { job?.cancel() }

    private func finish(_ result: Result<PDFJobResult, Error>) {
        job = nil
        running = nil
        switch result {
        case .success(let r):
            clearPasswords()
            guard !r.outputs.isEmpty else {
                show(r.notes.first ?? "Nothing to save.", error: false)
                return
            }
            shelf.addToShelf(r.outputs)
            onExported?()
            var message = r.outputs.count == 1 ? "Saved \(r.outputs[0].lastPathComponent)" : "Saved \(r.outputs.count) files"
            if let note = r.notes.first { message += " · \(note)" }
            show(message, outputs: r.outputs)
        case .failure(let error):
            show(error.localizedDescription, error: error as? PDFError != .cancelled)
        }
    }

    private func clearPasswords() {
        password = ""
        passwordAgain = ""
        ownerPassword = ""
    }

    // MARK: Messages

    func show(_ message: String, error: Bool = false, outputs: [URL] = []) {
        toastWork?.cancel()
        toast = Toast(message: message, isError: error, outputs: outputs)
        let w = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (error ? 8 : 5), execute: w)
    }

    func dismissToast() {
        toastWork?.cancel()
        toast = nil
    }

    // MARK: Shelf

    func perform(_ action: ShelfPDFAction, on urls: [URL]) {
        guard !urls.isEmpty else { return }
        switch action {
        case .compress: start(PDFRequest(operation: .compress(compressPreset), inputs: urls))
        case .ocr: start(PDFRequest(operation: .ocr(ocr), inputs: urls))
        case .rotate: start(PDFRequest(operation: .rotate(degrees: 90, scope: .all), inputs: urls))
        case .merge: start(PDFRequest(operation: .merge, inputs: urls))
        case .convertToPDF: start(PDFRequest(operation: .imagesToPDF(images), inputs: urls))
        case .split:
            setFiles(urls)
            openStudio(.split)
            if onOpenStudio == nil { onShowTab?() }
        case .compare:
            setFiles(urls)
            openStudio(.compare)
        case .openStudio:
            setFiles(urls)
            openStudio(urls.count > 1 ? .merge : .organize)
        }
    }

    // MARK: Signatures

    func reloadSignatures() { signatures = signatureStore.list() }

    func addSignature(_ save: (PDFSignatureStore) throws -> URL) {
        do { _ = try save(signatureStore) } catch { show(error.localizedDescription, error: true) }
        reloadSignatures()
    }

    /// A Continuity Camera sketch, photo or scan.
    func addSignatureFromDevice(_ data: Data, isPDF: Bool) {
        let image: CGImage?
        if isPDF {
            let doc = PDFDocument(data: data)
            image = doc?.page(at: 0).flatMap { PDFRender.image($0, dpi: 200) }
        } else {
            image = CGImageSourceCreateWithData(data as CFData, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                                            kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary)
            }
        }
        guard let image else { return show("That import couldn't be read.", error: true) }
        addSignature { try $0.importImage(image, name: "the imported picture") }
    }

    func deleteSignature(_ url: URL) {
        signatureStore.delete(url)
        reloadSignatures()
    }

    // MARK: Choosing files

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .jpeg, .png, .heic, .heif, .tiff, .html]
            + ["doc", "docx", "ppt", "pptx", "xls", "xlsx"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose PDFs, images, HTML or Office files"
        panel.level = .popUpMenu                                 // above the menu bar panel
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            if response == .OK { self?.addFiles(panel.urls) }
        }
    }

    func chooseWatermarkImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, .heif, .tiff]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a watermark image"
        panel.level = .popUpMenu
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            if response == .OK { self?.watermark.imageURL = panel.url }
        }
    }
}
