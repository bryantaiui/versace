import AppKit
import Combine
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// What the Studio window is looking at. Created with the window and released with it.
final class PDFStudioModel: ObservableObject {
    let store: PDFStore
    /// The queued file the canvas shows.
    @Published var currentURL: URL?
    @Published var previewPage = 0
    @Published var compareFirst: URL?
    @Published var compareSecond: URL?
    /// The "draw a signature" sheet.
    @Published var signatureSheet = false
    private var lockedCache: [URL: Bool] = [:]

    private var organizeSessions: [URL: PDFOrganizeSession] = [:]
    private var editSessions: [URL: PDFEditSession] = [:]
    private var compareSession: PDFCompareSession?
    /// Created the first time the Scan tool is shown.
    private(set) lazy var scan = PDFScanSession()
    private var scanUsed = false
    private var bag = Set<AnyCancellable>()

    init(store: PDFStore) {
        self.store = store
        store.$files.sink { [weak self] files in self?.filesChanged(files) }.store(in: &bag)
    }

    private func filesChanged(_ files: [URL]) {
        let added = files.filter { !knownFiles.contains($0) }
        knownFiles = Set(files)
        // A newly added PDF is shown; otherwise the current one stays while it is still queued.
        let kept = currentURL.flatMap { files.contains($0) ? $0 : nil }
        let next = (kept == nil ? nil : added.last { PDFFileKind.of($0) == .pdf })
            ?? kept ?? files.first { PDFFileKind.of($0) == .pdf }
        if next != currentURL {
            currentURL = next
            previewPage = 0
        }
        let pdfs = files.filter { PDFFileKind.of($0) == .pdf }
        if compareFirst.map({ !pdfs.contains($0) }) ?? true { compareFirst = pdfs.first }
        if compareSecond.map({ !pdfs.contains($0) || $0 == compareFirst }) ?? true { compareSecond = pdfs.first { $0 != compareFirst } }
    }
    private var knownFiles = Set<URL>()

    func select(_ url: URL) {
        guard url != currentURL else { return }
        currentURL = url
        previewPage = 0
    }

    /// Whether a queued file needs a password (checked once per file).
    func isLocked(_ url: URL) -> Bool {
        if let known = lockedCache[url] { return known }
        let locked = PDFDocument(url: url)?.isLocked == true
        lockedCache[url] = locked
        return locked
    }

    // MARK: Sessions

    /// Sessions are kept per file, so switching tools or files never loses work.
    func organizeSession(for url: URL) -> Result<PDFOrganizeSession, Error> {
        if let s = organizeSessions[url] { return .success(s) }
        return Result {
            let s = try PDFOrganizeSession(url: url)
            organizeSessions[url] = s
            return s
        }
    }

    func editSession(for url: URL) -> Result<PDFEditSession, Error> {
        if let s = editSessions[url] { return .success(s) }
        return Result {
            let s = try PDFEditSession(url: url)
            editSessions[url] = s
            return s
        }
    }

    func comparison() -> Result<PDFCompareSession, Error>? {
        guard let a = compareFirst, let b = compareSecond else { return nil }
        if let s = compareSession, s.first == a, s.second == b { return .success(s) }
        return Result {
            let s = try PDFCompareSession(first: a, second: b)
            compareSession = s
            return s
        }
    }

    var scanSession: PDFScanSession {
        scanUsed = true
        return scan
    }

    var hasUnsavedWork: Bool {
        editSessions.values.contains { $0.dirty } || organizeSessions.values.contains { $0.dirty } || (scanUsed && scan.dirty)
    }

    /// The window is closing: stop anything that talks to hardware.
    func shutdown() {
        if scanUsed { scan.scanner.stop() }
    }

    /// A tool was picked: leave any half-finished placement mode and stop looking for scanners.
    func toolChanged() {
        if scanUsed && store.studioTool != .scan { scan.scanner.stop() }
        for s in editSessions.values {
            s.mode = .select
            s.proposals = []
        }
    }

    // MARK: Saving

    func saveScan(_ s: PDFScanSession) {
        let pages = s.pages
        store.start(PDFRequest(operation: .scan(pages, folder: s.folder, ocr: s.makeSearchable ? store.ocr : nil), inputs: [])) { result in
            if case .success = result { s.markSaved(pages) }
        }
    }

    func saveOrganized(_ s: PDFOrganizeSession) {
        store.start(PDFRequest(operation: .organize(s.refs), inputs: s.sources)) { result in
            if case .success = result { s.markSaved() }
        }
    }

    func saveEdit(_ s: PDFEditSession, suffix: String) {
        let plan = s.plan(suffix: suffix)
        store.start(PDFRequest(operation: .edit(plan), inputs: [s.url])) { result in
            if case .success = result { s.markSaved(plan) }
        }
    }
}

// MARK: - Studio

/// Three resizable columns: tools and files, the canvas, and the active tool's settings.
struct PDFStudioView: View {
    @ObservedObject var model: PDFStudioModel
    @ObservedObject var store: PDFStore

    init(model: PDFStudioModel) {
        self.model = model
        store = model.store
    }

    var body: some View {
        HSplitView {
            PDFStudioSidebar(model: model, store: store)
                .frame(minWidth: 180, idealWidth: 205, maxWidth: 300, maxHeight: .infinity)
            canvas
                .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
                .overlay(alignment: .bottom) { PDFStatusView(store: store).padding(.bottom, 44) }
            PDFStudioInspector(model: model, store: store)
                .frame(minWidth: 280, idealWidth: 290, maxWidth: 360, maxHeight: .infinity)
        }
        .dropDestination(for: URL.self) { urls, _ in store.addFiles(urls) }
        .onChange(of: store.studioTool) { model.toolChanged() }
        .sheet(isPresented: $model.signatureSheet) {
            PDFSignatureSheet(onSave: { image in
                model.signatureSheet = false
                store.addSignature { try $0.save(image) }
            }, onCancel: { model.signatureSheet = false })
        }
    }

    @ViewBuilder private var canvas: some View {
        let tool = store.studioTool
        if tool == .imagesToPDF {
            PDFImageGrid(store: store)
        } else if tool == .scan {
            PDFScanCanvas(session: model.scanSession)
        } else if tool.accepts == .word || tool.accepts == .powerpoint || tool.accepts == .excel {
            let queued = tool.usable(store.files)
            PDFEmptyCanvas(symbol: tool.symbol, text: queued.isEmpty ? tool.missingFilesMessage
                           : queued.map(\.lastPathComponent).joined(separator: "\n"))
        } else if tool == .htmlToPDF {
            PDFEmptyCanvas(symbol: tool.symbol, text: PDFTool.htmlToPDF.usable(store.files).isEmpty
                           ? "Add HTML files, or enter a web address on the right.\nNothing is loaded until you press Convert."
                           : PDFTool.htmlToPDF.usable(store.files).map(\.lastPathComponent).joined(separator: "\n"))
        } else if tool == .compare {
            switch model.comparison() {
            case .success(let s): PDFCompareCanvas(session: s).id(ObjectIdentifier(s))
            case .failure(let e): PDFEmptyCanvas(symbol: "exclamationmark.triangle", text: e.localizedDescription)
            case nil: PDFEmptyCanvas(symbol: tool.symbol, text: "Add two PDFs to compare them.")
            }
        } else if let url = model.currentURL {
            if model.isLocked(url) {
                PDFEmptyCanvas(symbol: "lock", text: "\(url.lastPathComponent) is password protected.\nChoose Unlock and enter its password.")
            } else {
                switch tool {
                case .organize:
                    switch model.organizeSession(for: url) {
                    case .success(let s): PDFOrganizeGrid(session: s).id(url)
                    case .failure(let e): PDFEmptyCanvas(symbol: "exclamationmark.triangle", text: e.localizedDescription)
                    }
                case .edit, .sign, .forms:
                    switch model.editSession(for: url) {
                    case .success(let s): PDFEditCanvas(session: s).id(url)
                    case .failure(let e): PDFEmptyCanvas(symbol: "exclamationmark.triangle", text: e.localizedDescription)
                    }
                case .crop: PDFCropCanvas(store: store, url: url, page: $model.previewPage).id(url)
                case .watermark, .pageNumbers: PDFStampPreview(store: store, url: url, tool: tool).id("\(url.path)-\(tool.rawValue)")
                default: PDFPreview(url: url).padding(8)
                }
            }
        } else {
            PDFEmptyCanvas(symbol: "arrow.down.doc", text: "Drop PDFs here, or use + under Files.")
        }
    }
}

// MARK: - Sidebar

private struct PDFStudioSidebar: View {
    @ObservedObject var model: PDFStudioModel
    @ObservedObject var store: PDFStore

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(PDFCategory.allCases) { category in
                        Text(category.title).font(rounded(11)).foregroundStyle(Ink.secondary)
                            .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 1)
                        ForEach(PDFTool.allCases.filter { $0.category == category }) { tool in row(tool) }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            Divider()
            files.frame(height: 165)
        }
    }

    private func row(_ tool: PDFTool) -> some View {
        let selected = store.studioTool == tool
        return Button { store.studioTool = tool } label: {
            HStack(spacing: 7) {
                Image(systemName: tool.symbol).font(.system(size: 12, weight: .medium)).frame(width: 18)
                Text(tool.title).font(rounded(12, selected ? .semibold : .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? Color.accentColor : Ink.primary)
            .padding(.horizontal, 8).frame(height: 23)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Color.accentColor.opacity(0.14) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Files").font(rounded(11)).foregroundStyle(Ink.secondary)
                if !store.files.isEmpty { Chip(text: "\(store.files.count)") }
                Spacer()
                if !store.files.isEmpty {
                    Button { store.clearFiles() } label: { Text("Clear").font(rounded(11)).foregroundStyle(Ink.secondary) }.buttonStyle(.plain)
                }
                Button { store.chooseFiles() } label: { Image(systemName: "plus").font(.system(size: 11, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor).help("Add files")
            }
            .padding(.horizontal, 12).padding(.top, 8)
            List {
                ForEach(store.files, id: \.self) { url in
                    HStack(spacing: 6) {
                        Image(systemName: PDFFileKind.symbol(url))
                            .font(.system(size: 11)).foregroundStyle(Color.accentColor).frame(width: 14)
                        Text(url.lastPathComponent).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 2)
                        Button { store.remove(url) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(Ink.tertiary).help("Remove from this list")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.select(url) }
                    .listRowBackground(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(model.currentURL == url ? Color.accentColor.opacity(0.18) : .clear).padding(.horizontal, 4))
                    .help("\(url.path)\nDrag to change the merge order.")
                }
                .onMove { store.moveFiles(from: $0, to: $1) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

// MARK: - Inspector

private struct PDFStudioInspector: View {
    @ObservedObject var model: PDFStudioModel
    @ObservedObject var store: PDFStore

    var body: some View {
        let tool = store.studioTool
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: tool.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor)
                    Text(tool.title).font(rounded(15))
                }
                content(tool)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .controlSize(.small)
    }

    @ViewBuilder private func content(_ tool: PDFTool) -> some View {
        switch tool {
        case .organize:
            withSession(model.currentURL.map { model.organizeSession(for: $0) }) { PDFOrganizeInspector(model: model, store: store, session: $0) }
        case .edit, .sign, .forms:
            withSession(model.currentURL.map { model.editSession(for: $0) }) { session in
                PDFEditInspector(model: model, store: store, session: session, tool: tool)
            }
        case .compare:
            PDFCompareControls(model: model, store: store)
        case .scan:
            PDFScanInspector(model: model, store: store, session: model.scanSession, scanner: model.scanSession.scanner)
        default:
            parameters(tool)
        }
    }

    @ViewBuilder private func withSession<S: AnyObject, V: View>(_ result: Result<S, Error>?, @ViewBuilder _ body: (S) -> V) -> some View {
        switch result {
        case .success(let s): body(s).id(ObjectIdentifier(s))
        case .failure(let e): PDFNote(e.localizedDescription)
        case nil: PDFNote("Add a PDF to begin.")
        }
    }

    /// Tools whose whole interface is a form plus a run button.
    @ViewBuilder private func parameters(_ tool: PDFTool) -> some View {
        // Split and Crop work on the file being viewed; the others on every queued file they accept.
        let perFile = tool == .crop || tool == .split
        let targets = perFile ? tool.usable(model.currentURL.map { [$0] } ?? []) : tool.usable(store.files)
        PDFDependencyNotice(store: store, tool: tool)
        PDFToolOptions(store: store, tool: tool)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).cardSurface()
        if tool == .crop {
            HStack {
                Button("This page only") { store.cropScope = .custom("\(model.previewPage + 1)") }
                Button("Reset margins") { store.cropMargins = PDFMargins() }
            }
        }
        PDFNote(targets.isEmpty ? (tool == .htmlToPDF ? "To convert local HTML files, add them under Files." : tool.missingFilesMessage)
                    : targets.count == 1 ? targets[0].lastPathComponent
                    : tool == .merge ? "\(targets.count) PDFs, in the order of the Files list." : "Applies to \(targets.count) files.")
        PDFPill(title: tool.runTitle, symbol: tool.symbol, prominent: true,
                disabled: targets.count < tool.minFiles || store.running != nil || store.isKnownMissing(tool)) { store.run(tool, on: targets) }
    }
}

private struct PDFScanInspector: View {
    @ObservedObject var model: PDFStudioModel
    @ObservedObject var store: PDFStore
    @ObservedObject var session: PDFScanSession
    @ObservedObject var scanner: PDFScannerController

    var body: some View {
        Text("Capture").font(rounded(12))
        PDFDeviceImportButton(title: "iPhone / iPad: Scan or Photo…") { data, isPDF in
            attempt { try session.add(data, isPDF: isPDF) }
        }
        .fixedSize()
        PDFPill(title: "Add image files…", symbol: "photo.badge.plus") { addFiles() }
        let queued = PDFTool.scan.usable(store.files)
        if !queued.isEmpty {
            PDFPill(title: "Add \(queued.count) queued image\(queued.count == 1 ? "" : "s")", symbol: "tray.and.arrow.down") {
                for url in queued { attempt { try session.add(file: url) } }
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Scanner").font(rounded(12))
                Spacer()
                PDFPill(title: scanner.isRunning ? "Stop" : "Find scanners", symbol: scanner.isRunning ? "stop" : "magnifyingglass") {
                    if scanner.isRunning { scanner.stop() } else { scanner.start() }
                }
            }
            ForEach(scanner.scanners, id: \.self) { device in
                HStack {
                    Text(device.name ?? "Scanner").font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Spacer()
                    PDFPill(title: "Scan", symbol: PDFTool.scan.symbol, disabled: scanner.scanning) { scanner.scan(device) }
                }
            }
            if let status = scanner.status { PDFNote(status) }
            else if scanner.isRunning && scanner.scanners.isEmpty { PDFNote("No scanners found yet.") }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).cardSurface()
        if let page = session.selected, let index = session.pages.firstIndex(where: { $0.id == page.id }) {
            Text("Page \(index + 1) of \(session.pages.count)").font(rounded(12))
            FlowLayout(spacing: 6) {
                PDFPill(title: "Left", symbol: "rotate.left") { session.rotate(page.id, by: 270) }
                PDFPill(title: "Right", symbol: "rotate.right") { session.rotate(page.id, by: 90) }
                PDFPill(title: "Earlier", symbol: "arrow.left", disabled: index == 0) { session.move(page.id, by: -1) }
                PDFPill(title: "Later", symbol: "arrow.right", disabled: index == session.pages.count - 1) { session.move(page.id, by: 1) }
                PDFPill(title: "Reset crop", symbol: "crop", disabled: page.crop.isZero) { session.setCrop(PDFMargins(), for: page.id) }
                PDFPill(title: "Delete", symbol: "trash") { session.remove(page.id) }
            }
            PDFNote("Drag the handles on the page to crop it.")
        }
        Divider()
        Toggle("Make text searchable (OCR)", isOn: $session.makeSearchable).toggleStyle(.checkbox)
        if session.makeSearchable { PDFOCRRows(options: $store.ocr) }
        PDFRow(label: "Save in") {
            HStack(spacing: 6) {
                Text(session.folder.lastPathComponent).lineLimit(1).truncationMode(.middle).font(.system(size: 11))
                Button("Choose…") { chooseFolder() }
            }
        }
        PDFPill(title: PDFTool.scan.runTitle, symbol: "square.and.arrow.down", prominent: true,
                disabled: session.pages.isEmpty || store.running != nil) { model.saveScan(session) }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { store.show(error.localizedDescription, error: true) }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, .heif, .tiff]
        panel.allowsMultipleSelection = true
        panel.message = "Choose images to add as pages"
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls { attempt { try session.add(file: url) } }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = session.folder
        panel.prompt = "Save Scans Here"
        panel.begin { response in
            if response == .OK, let url = panel.url { session.folder = url }
        }
    }
}

struct PDFNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct PDFOrganizeInspector: View {
    @ObservedObject var model: PDFStudioModel
    @ObservedObject var store: PDFStore
    @ObservedObject var session: PDFOrganizeSession

    var body: some View {
        PDFNote("Drag pages to reorder. Click, ⌘-click or ⇧-click to select; ⌫ deletes.")
        HStack(spacing: 6) {
            Chip(text: "\(session.items.count) page\(session.items.count == 1 ? "" : "s")")
            if !session.selection.isEmpty {
                Chip(text: "\(session.selection.count) selected", fg: Color.accentColor, bg: Color.accentColor.opacity(0.16))
            }
        }
        FlowLayout(spacing: 6) {
            PDFPill(title: "Left", symbol: "rotate.left") { session.rotate(by: 270) }
            PDFPill(title: "Right", symbol: "rotate.right") { session.rotate(by: 90) }
            PDFPill(title: "Duplicate", symbol: "plus.square.on.square", disabled: session.selection.isEmpty) { session.duplicateSelection() }
            PDFPill(title: "Delete", symbol: "trash",
                    disabled: session.selection.isEmpty || session.selection.count >= session.items.count) { session.deleteSelection() }
            PDFPill(title: "Insert PDF…", symbol: "doc.badge.plus") { insert() }
            PDFPill(title: "Undo", symbol: "arrow.uturn.backward", disabled: !session.canUndo) { session.undo() }
            PDFPill(title: "Reset", symbol: "arrow.counterclockwise", disabled: !session.dirty) { session.reset() }
        }
        PDFPill(title: PDFTool.organize.runTitle, symbol: "square.and.arrow.down", prominent: true,
                disabled: !session.dirty || store.running != nil) { model.saveOrganized(session) }
    }

    private func insert() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.message = "Insert the pages of…"
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls {
                do { try session.insert(url) } catch { store.show(error.localizedDescription, error: true) }
            }
        }
    }
}

/// The inspector shared by Edit, Sign and Forms (they work on the same session).
private struct PDFEditInspector: View {
    @ObservedObject var model: PDFStudioModel
    @ObservedObject var store: PDFStore
    @ObservedObject var session: PDFEditSession
    let tool: PDFTool
    @State private var detecting = false

    var body: some View {
        switch tool {
        case .sign: sign
        case .forms: forms
        default: edit
        }
        if let item = session.selectedItem { properties(item) }
        HStack(spacing: 6) {
            PDFPill(title: "Delete", symbol: "trash", disabled: session.selection == nil) { session.deleteSelection() }
            PDFPill(title: "Undo", symbol: "arrow.uturn.backward", disabled: !session.canUndo) { session.undo() }
        }
        Divider()
        Toggle("Flatten on export", isOn: $session.flatten).toggleStyle(.checkbox)
        PDFNote("Flattening draws annotations and form values into the page so they can't be edited afterwards.")
        PDFPill(title: tool.runTitle, symbol: "square.and.arrow.down", prominent: true,
                disabled: !session.canSave || store.running != nil) {
            model.saveEdit(session, suffix: tool == .sign ? "-signed" : tool == .forms ? "-form" : "-edited")
        }
    }

    // MARK: Edit

    private var edit: some View {
        VStack(alignment: .leading, spacing: 8) {
            modeGrid([(.select, "cursorarrow", "Select"), (.text, "textformat", "Text"), (.rectangle, "rectangle", "Rectangle"),
                      (.ellipse, "circle", "Ellipse"), (.line, "line.diagonal", "Line"), (.arrow, "arrow.up.right", "Arrow"),
                      (.ink, "scribble.variable", "Draw")])
            PDFPill(title: "Add image…", symbol: "photo.badge.plus") { chooseImage() }
            VStack(alignment: .leading, spacing: 7) {
                PDFRow(label: "Color") { PDFSwatches(color: $session.style.color) }
                PDFRow(label: "Fill") {
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(get: { session.style.fill != nil }, set: { session.style.fill = $0 ? .white : nil }))
                            .toggleStyle(.checkbox).labelsHidden()
                        if session.style.fill != nil {
                            PDFSwatches(color: Binding(get: { session.style.fill ?? .white }, set: { session.style.fill = $0 }))
                        }
                    }
                }
                PDFRow(label: "Line") { PDFValueSlider(value: $session.style.width, range: 0.5...12) { String(format: "%.1f", $0) } }
                PDFRow(label: "Text size") { PDFValueSlider(value: $session.style.textSize, range: 8...72) { "\(Int($0))" } }
                PDFRow(label: "Font") {
                    Picker("Font", selection: $session.style.font) {
                        ForEach(PDFFontChoice.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).cardSurface()
        }
    }

    private func modeGrid(_ modes: [(PDFEditSession.Mode, String, String)]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
            ForEach(modes.indices, id: \.self) { i in
                let (mode, symbol, name) = modes[i]
                let on = session.mode == mode
                Button { session.mode = mode } label: {
                    VStack(spacing: 2) {
                        Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                        Text(name).font(.system(size: 9.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(on ? Color.accentColor : Ink.secondary)
                    .frame(maxWidth: .infinity).frame(height: 38)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Color.accentColor.opacity(0.14) : Ink.card))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, .heif, .tiff]
        panel.message = "Choose an image to place on the page"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard let image = (try? PDFRender.loadImages(url))?.first?.image, let stamp = PDFStampImage(image: image) else {
                return store.show(PDFError.unreadable(url.lastPathComponent).localizedDescription, error: true)
            }
            session.mode = .place(stamp)
        }
    }

    // MARK: Sign

    private var sign: some View {
        VStack(alignment: .leading, spacing: 8) {
            PDFNote("Pick a signature, then click on the page to place it. Drag the corner to resize.")
            if store.signatures.isEmpty {
                PDFNote("No saved signatures yet.")
            }
            ForEach(store.signatures, id: \.self) { url in signatureRow(url) }
            FlowLayout(spacing: 6) {
                PDFPill(title: "Draw…", symbol: "pencil.tip") { model.signatureSheet = true }
                PDFPill(title: "Import image…", symbol: "photo") { importSignature() }
                PDFDeviceImportButton(title: "iPhone / iPad…") { data, isPDF in
                    store.addSignatureFromDevice(data, isPDF: isPDF)
                }
                .fixedSize()
            }
            PDFNote("Signatures stay on this Mac. This is a visual self-signature, not a certificate signature.")
        }
        .onAppear { store.reloadSignatures() }
    }

    private func signatureRow(_ url: URL) -> some View {
        let stamp = (try? Data(contentsOf: url)).flatMap { PDFStampImage(png: $0) }
        let armed = if case .place(let s) = session.mode { s == stamp } else { false }
        return HStack(spacing: 8) {
            Button { if let stamp { session.mode = .place(stamp) } } label: {
                Group {
                    if let image = NSImage(contentsOf: url) { Image(nsImage: image).resizable().scaledToFit() }
                    else { Image(systemName: "exclamationmark.triangle") }
                }
                .frame(maxWidth: .infinity).frame(height: 44).padding(5)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(armed ? Color.accentColor : Ink.hairline, lineWidth: armed ? 2 : 0.5))
            }
            .buttonStyle(.plain)
            Button { store.deleteSignature(url) } label: { Image(systemName: "trash").font(.system(size: 11)) }
                .buttonStyle(.plain).foregroundStyle(Ink.secondary).help("Delete this saved signature")
        }
    }

    private func importSignature() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, .heif, .tiff]
        panel.message = "Choose a picture of your signature (dark ink on light paper)"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            store.addSignature { try $0.importImage(url) }
        }
    }

    // MARK: Forms

    private var forms: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.fields.isEmpty {
                PDFNote("This PDF has no fillable fields. Add some below, or try auto-detect.")
            } else {
                Text("Fill").font(rounded(12))
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(session.fields.filter { !session.removed.contains($0.key) }) { field in fill(field) }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).cardSurface()
            }
            Text("Add fields").font(rounded(12))
            modeGrid([(.select, "cursorarrow", "Select")] + PDFFieldKind.allCases.map { (.field($0), $0.symbol, $0.title) })
            Toggle("Print an outline under new fields", isOn: $session.fieldOutlines).toggleStyle(.checkbox)
            HStack(spacing: 6) {
                PDFPill(title: detecting ? "Looking…" : "Detect fields on page", symbol: "wand.and.stars", disabled: detecting) { detect() }
            }
            if !session.proposals.isEmpty {
                PDFNote("\(session.proposals.count) suggestion\(session.proposals.count == 1 ? "" : "s") (dashed). Click one to add it.")
                HStack(spacing: 6) {
                    PDFPill(title: "Add all", symbol: "checkmark") { session.acceptAllProposals() }
                    PDFPill(title: "Dismiss", symbol: "xmark") { session.proposals = [] }
                }
            }
        }
    }

    @ViewBuilder private func fill(_ field: PDFFormField) -> some View {
        let text = Binding<String>(
            get: { if case .text(let s) = session.value(of: field) { s } else { "" } },
            set: { session.setValue(.text($0), for: field) })
        let on = Binding<Bool>(
            get: { session.value(of: field) == .checked(true) },
            set: { session.setValue(.checked($0), for: field) })
        let label = field.name + (field.key.page > 0 || session.pageCount > 1 ? " · p\(field.key.page + 1)" : "")
        Group {
            switch field.kind {
            case .text:
                VStack(alignment: .leading, spacing: 2) {
                    PDFNote(label)
                    TextField(field.name, text: text, onEditingChanged: { if $0 { session.pageIndex = field.key.page } })
                        .textFieldStyle(.roundedBorder)
                }
            case .checkbox, .radio:
                Toggle(label, isOn: on).toggleStyle(.checkbox)
            case let .choice(options, _):
                VStack(alignment: .leading, spacing: 2) {
                    PDFNote(label)
                    Picker(field.name, selection: text) {
                        if !options.contains(text.wrappedValue) { Text(text.wrappedValue.isEmpty ? "—" : text.wrappedValue).tag(text.wrappedValue) }
                        ForEach(options, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden()
                }
            }
        }
        .disabled(field.readOnly)
    }

    private func detect() {
        detecting = true
        let url = session.url, page = session.pageIndex
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try PDFEngineAnnotate.detectFields(url, page: page) }
            DispatchQueue.main.async {
                detecting = false
                switch result {
                case .success(let found):
                    let new = found.filter { f in !session.items.contains { $0.page == f.page && $0.rect.intersects(f.rect) } }
                    session.proposals = new
                    if new.isEmpty { store.show("No likely fields found on this page.") }
                case .failure(let e):
                    store.show(e.localizedDescription, error: true)
                }
            }
        }
    }

    // MARK: Selected item

    @ViewBuilder private func properties(_ item: PDFEditItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            switch item.content {
            case let .text(value, size, font, color):
                PDFNote("Text")
                TextField("Text", text: Binding(get: { value }, set: { new in
                    session.update(item.id, coalescing: "text") { $0.content = .text(new, size: size, font: font, color: color) }
                }), axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...5)
                PDFRow(label: "Size") {
                    PDFValueSlider(value: Binding(get: { size }, set: { new in
                        session.update(item.id, coalescing: "size") {
                            $0.content = .text(value, size: new, font: font, color: color)
                        }
                    }), range: 8...72) { "\(Int($0))" }
                }
                PDFRow(label: "Color") {
                    PDFSwatches(color: Binding(get: { color }, set: { new in
                        session.update(item.id) { $0.content = .text(value, size: size, font: font, color: new) }
                    }))
                }
            case .field(let field):
                fieldProperties(item.id, field)
            case let .shape(kind, stroke, fill, width):
                PDFRow(label: "Color") {
                    PDFSwatches(color: Binding(get: { stroke }, set: { new in
                        session.update(item.id) { $0.content = .shape(kind, stroke: new, fill: fill, width: width) }
                    }))
                }
            case let .line(from, to, arrow, color, width):
                PDFRow(label: "Color") {
                    PDFSwatches(color: Binding(get: { color }, set: { new in
                        session.update(item.id) { $0.content = .line(from: from, to: to, arrow: arrow, color: new, width: width) }
                    }))
                }
            case let .ink(strokes, color, width):
                PDFRow(label: "Color") {
                    PDFSwatches(color: Binding(get: { color }, set: { new in
                        session.update(item.id) { $0.content = .ink(strokes, color: new, width: width) }
                    }))
                }
            case .image:
                PDFNote("Drag to move; drag the corner handle to resize.")
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).cardSurface()
    }

    private func edit(field id: UUID, _ key: String?, _ body: (inout PDFNewField) -> Void) {
        session.update(id, coalescing: key) { item in
            guard case .field(var f) = item.content else { return }
            body(&f)
            item.content = .field(f)
        }
    }

    @ViewBuilder private func fieldProperties(_ id: UUID, _ field: PDFNewField) -> some View {
        Text(field.kind.title).font(rounded(12))
        PDFRow(label: field.kind == .radio ? "Group" : "Name") {
            TextField("Name", text: Binding(get: { field.name }, set: { v in edit(field: id, "name") { $0.name = v } })).textFieldStyle(.roundedBorder)
        }
        switch field.kind {
        case .text:
            PDFRow(label: "Value") {
                TextField("Empty", text: Binding(get: { field.value }, set: { v in edit(field: id, "value") { $0.value = v } })).textFieldStyle(.roundedBorder)
            }
        case .checkbox:
            Toggle("Checked", isOn: Binding(get: { field.checked }, set: { v in edit(field: id, nil) { $0.checked = v } })).toggleStyle(.checkbox)
        case .radio:
            PDFRow(label: "Value") {
                TextField("Value", text: Binding(get: { field.value }, set: { v in edit(field: id, "value") { $0.value = v } })).textFieldStyle(.roundedBorder)
            }
            Toggle("Selected", isOn: Binding(get: { field.checked }, set: { v in edit(field: id, nil) { $0.checked = v } })).toggleStyle(.checkbox)
        case .dropdown, .list:
            PDFRow(label: "Options") {
                TextField("One, Two", text: Binding(
                    get: { field.options.joined(separator: ",") },
                    set: { v in edit(field: id, "options") { $0.options = v.split(separator: ",", omittingEmptySubsequences: false).map(String.init) } }
                )).textFieldStyle(.roundedBorder)
            }
        }
    }
}

private struct PDFCompareControls: View {
    @ObservedObject var model: PDFStudioModel
    @ObservedObject var store: PDFStore

    var body: some View {
        let pdfs = store.files.filter { PDFFileKind.of($0) == .pdf }
        if pdfs.count < 2 {
            PDFNote("Add two PDFs under Files.")
        } else {
            picker("First", $model.compareFirst, pdfs)
            picker("Second", $model.compareSecond, pdfs)
            PDFPill(title: "Swap", symbol: "arrow.left.arrow.right") {
                (model.compareFirst, model.compareSecond) = (model.compareSecond, model.compareFirst)
            }
            if case .success(let s) = model.comparison() { PDFCompareResults(session: s).id(ObjectIdentifier(s)) }
        }
    }

    private func picker(_ label: String, _ selection: Binding<URL?>, _ urls: [URL]) -> some View {
        PDFRow(label: label) {
            Picker(label, selection: selection) {
                ForEach(urls, id: \.self) { Text($0.lastPathComponent).tag(URL?.some($0)) }
            }.labelsHidden()
        }
    }
}

private struct PDFCompareResults: View {
    @ObservedObject var session: PDFCompareSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Highlight changed pixels", isOn: $session.showHighlight).toggleStyle(.checkbox)
            PDFRow(label: "Zoom") { PDFValueSlider(value: $session.zoom, range: 0.5...3) { "\(Int($0 * 100))%" } }
            if let r = session.current?.comparison, r.index == session.page {
                Text("Page \(r.index + 1)").font(rounded(12))
                PDFNote(r.summary)
                lines("Added", r.added, .green)
                lines("Removed", r.removed, Ink.red)
            }
            Divider()
            if let results = session.results {
                let different = results.filter { !$0.identical }
                Text(different.isEmpty ? "The files look the same." : "\(different.count) of \(results.count) pages differ").font(rounded(12))
                ForEach(different.prefix(200)) { r in
                    Button { session.page = r.index } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text("p\(r.index + 1)").font(rounded(11.5)).monospacedDigit()
                            Text(r.summary).font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(session.page == r.index ? Color.accentColor.opacity(0.14) : Ink.card))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                PDFPill(title: session.summarising ? "Comparing…" : "Compare all pages", symbol: PDFTool.compare.symbol,
                        prominent: true, disabled: session.summarising) { session.summarise() }
            }
            if let e = session.error { PDFNote(e) }
        }
    }

    @ViewBuilder private func lines(_ title: String, _ lines: [String], _ color: Color) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(rounded(11)).foregroundStyle(color)
                ForEach(Array(lines.prefix(40).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: 10.5, design: .monospaced)).lineLimit(2).textSelection(.enabled)
                }
                if lines.count > 40 { PDFNote("…and \(lines.count - 40) more") }
            }
            .padding(7).frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}
