import AppKit
import PDFKit

// The Studio's working state for the interactive tools: page organising, editing/signing/forms, and comparing.
// Sessions only ever change a preview copy; saving applies the recorded changes to a fresh copy of the file.

// MARK: - Organize

final class PDFOrganizeSession: ObservableObject {
    struct Item: Identifiable, Equatable {
        var id = UUID()
        var source: Int
        var page: Int
        var rotation = 0
    }

    let url: URL
    @Published private(set) var sources: [URL]
    @Published private(set) var items: [Item]
    @Published var selection = Set<UUID>()
    private var anchor: UUID?
    private var documents: [PDFDocument]
    private var history: [[Item]] = []
    private var saved: [Item]
    private var thumbnails: [String: NSImage] = [:]

    init(url: URL) throws {
        let doc = try PDFLoader.open(url, for: .modify)
        self.url = url
        sources = [url]
        documents = [doc]
        items = (0..<doc.pageCount).map { Item(source: 0, page: $0) }
        saved = []
        saved = items
    }

    var dirty: Bool { items.map(ref) != saved.map(ref) }
    var canUndo: Bool { !history.isEmpty }
    var refs: [PDFPageRef] { items.map(ref) }
    private func ref(_ i: Item) -> PDFPageRef { PDFPageRef(source: i.source, page: i.page, rotation: i.rotation) }

    private func change(_ body: () -> Void) {
        let before = items
        body()
        if items != before {
            history.append(before)
            if history.count > 100 { history.removeFirst() }
        }
        let live = Set(items.map(\.id))
        selection.formIntersection(live)
    }

    func click(_ id: UUID, command: Bool, shift: Bool) {
        if command {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchor = id
        } else if shift, let anchor, let a = items.firstIndex(where: { $0.id == anchor }),
                  let b = items.firstIndex(where: { $0.id == id }) {
            selection = Set(items[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = [id]
            anchor = id
        }
    }

    /// Move `ids` (keeping their order) in front of `target`, or to the end.
    func move(_ ids: Set<UUID>, before target: UUID?) {
        guard !ids.isEmpty, target.map({ !ids.contains($0) }) ?? true else { return }
        change {
            let moving = items.filter { ids.contains($0.id) }
            var rest = items.filter { !ids.contains($0.id) }
            let at = target.flatMap { t in rest.firstIndex { $0.id == t } } ?? rest.count
            rest.insert(contentsOf: moving, at: at)
            items = rest
        }
    }

    /// Drag and drop: dropping on a later page puts the pages after it, on an earlier page before it.
    func drop(_ ids: Set<UUID>, on target: UUID) {
        guard !ids.contains(target), let t = items.firstIndex(where: { $0.id == target }),
              let first = items.firstIndex(where: { ids.contains($0.id) }) else { return }
        if first < t {
            let next = items[(t + 1)...].first { !ids.contains($0.id) }
            move(ids, before: next?.id)
        } else {
            move(ids, before: target)
        }
    }

    func deleteSelection() {
        guard selection.count < items.count else { return }       // a PDF needs a page
        change { items.removeAll { selection.contains($0.id) } }
    }

    func duplicateSelection() {
        var copies = Set<UUID>()
        change {
            for i in items.indices.reversed() where selection.contains(items[i].id) {
                var copy = items[i]
                copy.id = UUID()
                copies.insert(copy.id)
                items.insert(copy, at: i + 1)
            }
        }
        selection = copies
    }

    /// Rotate the selected pages, or every page when nothing is selected.
    func rotate(by degrees: Int) {
        change {
            for i in items.indices where selection.isEmpty || selection.contains(items[i].id) {
                items[i].rotation = PDFGeometry.normalized(items[i].rotation + degrees)
            }
        }
    }

    /// Insert every page of another PDF after the selection (or at the end).
    func insert(_ url: URL) throws {
        let doc = try PDFLoader.open(url, for: .modify)
        documents.append(doc)
        sources.append(url)
        let source = sources.count - 1
        let new = (0..<doc.pageCount).map { Item(source: source, page: $0) }
        change {
            let at = items.lastIndex { selection.contains($0.id) }.map { $0 + 1 } ?? items.count
            items.insert(contentsOf: new, at: at)
        }
        selection = Set(new.map(\.id))
    }

    func undo() {
        guard let last = history.popLast() else { return }
        items = last
        selection.formIntersection(Set(items.map(\.id)))
    }

    func reset() { change { items = saved } }
    func markSaved() { saved = items; objectWillChange.send() }

    func label(_ item: Item) -> String {
        let n = "\(item.page + 1)"
        return item.source == 0 ? n : "\(sources[item.source].deletingPathExtension().lastPathComponent) · \(n)"
    }

    /// A small rendering of the page as it will be saved (cached).
    func thumbnail(_ item: Item) -> NSImage? {
        let key = "\(item.source)/\(item.page)/\(item.rotation)"
        if let hit = thumbnails[key] { return hit }
        guard documents.indices.contains(item.source), let original = documents[item.source].page(at: item.page),
              let page = original.copy() as? PDFPage else { return nil }
        page.rotation = PDFGeometry.normalized(original.rotation + item.rotation)
        let size = PDFGeometry.visualSize(page.bounds(for: .cropBox).size, rotation: page.rotation)
        guard let cg = PDFRender.image(page, dpi: 72 * 260 / max(1, max(size.width, size.height))) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
        thumbnails[key] = image
        return image
    }
}

// MARK: - Edit, Sign and Forms

final class PDFEditSession: ObservableObject {
    enum Mode: Equatable {
        case select, text, rectangle, ellipse, line, arrow, ink
        case place(PDFStampImage)
        case field(PDFFieldKind)
    }

    struct Style: Equatable {
        var color: PDFColor = .black
        var fill: PDFColor? = nil
        var width: Double = 2
        var textSize: Double = 14
        var font: PDFFontChoice = .helvetica
    }

    enum Selection: Equatable {
        case item(UUID)
        case existing(PDFAnnotationKey)
    }

    private struct State: Equatable {
        var items: [PDFEditItem] = []
        var values: [PDFAnnotationKey: PDFFieldValue] = [:]
        var removed: Set<PDFAnnotationKey> = []
    }

    private enum Drag {
        case move(UUID, from: CGPoint, original: CGRect)
        case resize(UUID, original: CGRect)
        case create(from: CGPoint)
        case ink([CGPoint])
    }

    let url: URL
    let pageCount: Int
    /// Fields already in the file.
    let fields: [PDFFormField]
    private let document: PDFDocument
    private let originals: [[PDFAnnotation]]
    private let originalValues: [PDFAnnotationKey: PDFFieldValue]
    private var added: [Int: [PDFAnnotation]] = [:]

    @Published var pageIndex = 0 { didSet { if pageIndex != oldValue { selection = nil; draft = nil; drag = nil } } }
    @Published var mode: Mode = .select
    @Published var style = Style()
    @Published var selection: Selection?
    @Published private var state = State() { didSet { refreshPreview() } }
    @Published var draft: PDFEditItem? { didSet { refreshPreview() } }
    @Published var proposals: [PDFEditItem] = []
    @Published var flatten = false
    @Published var fieldOutlines = true
    /// Bumped whenever the preview page needs redrawing.
    @Published private(set) var revision = 0

    private var saved = State()
    private var savedFlatten = false
    private var history: [State] = []
    private var coalescing: String?
    private var drag: Drag?
    /// View points per page point, for hit tolerances (set by the canvas).
    var zoom: CGFloat = 1

    init(url: URL) throws {
        let doc = try PDFLoader.open(url, for: .modify)
        self.url = url
        document = doc
        pageCount = doc.pageCount
        originals = (0..<doc.pageCount).map { doc.page(at: $0)?.annotations ?? [] }
        fields = PDFEngineAnnotate.formFields(doc)
        originalValues = Dictionary(uniqueKeysWithValues: fields.map { f in
            switch f.kind {
            case .checkbox, .radio: (f.key, PDFFieldValue.checked(f.checked))
            case .text, .choice: (f.key, PDFFieldValue.text(f.text))
            }
        })
    }

    var items: [PDFEditItem] { state.items }
    var removed: Set<PDFAnnotationKey> { state.removed }
    var dirty: Bool { state != saved }
    var canUndo: Bool { !history.isEmpty }

    var page: PDFPage? { document.page(at: pageIndex) }
    var visualSize: CGSize {
        guard let page else { return CGSize(width: 1, height: 1) }
        return PDFGeometry.visualSize(page.bounds(for: .cropBox).size, rotation: page.rotation)
    }
    /// Displayed page coordinates (origin bottom-left) → page space.
    var toPage: CGAffineTransform {
        guard let page else { return .identity }
        return PDFGeometry.visualToPage(page.bounds(for: .cropBox), rotation: page.rotation)
    }
    var toVisual: CGAffineTransform { toPage.inverted() }

    func plan(suffix: String) -> PDFEditPlan {
        PDFEditPlan(items: state.items, values: state.values, removed: state.removed,
                    flatten: flatten, fieldOutlines: fieldOutlines, suffix: suffix)
    }
    var canSave: Bool { !state.items.isEmpty || !state.values.isEmpty || !state.removed.isEmpty || flatten }

    func markSaved(_ plan: PDFEditPlan) {
        saved = State(items: plan.items, values: plan.values, removed: plan.removed)
        objectWillChange.send()
    }

    // MARK: Changes

    /// All edits go through here so they can be undone. Consecutive changes with the same `key` (typing) undo as one.
    private func change(_ key: String? = nil, _ body: (inout State) -> Void) {
        var next = state
        body(&next)
        guard next != state else { return }
        if key == nil || key != coalescing {
            history.append(state)
            if history.count > 200 { history.removeFirst() }
        }
        coalescing = key
        state = next
    }

    func add(_ item: PDFEditItem) {
        change { s in
            if case .field(let f) = item.content, f.kind == .radio, f.checked { uncheckRadios(named: f.name, in: &s) }
            s.items.append(item)
        }
    }

    func update(_ id: UUID, coalescing key: String? = nil, _ body: (inout PDFEditItem) -> Void) {
        change(key.map { "\($0)-\(id)" }) { s in
            guard let i = s.items.firstIndex(where: { $0.id == id }) else { return }
            var item = s.items[i]
            body(&item)
            if case .field(let f) = item.content, f.kind == .radio, f.checked { uncheckRadios(named: f.name, in: &s) }
            if let j = s.items.firstIndex(where: { $0.id == id }) { s.items[j] = item }
        }
    }

    private func uncheckRadios(named name: String, in s: inout State) {
        for i in s.items.indices {
            if case .field(var f) = s.items[i].content, f.kind == .radio, f.name == name, f.checked {
                f.checked = false
                s.items[i].content = .field(f)
            }
        }
    }

    var selectedItem: PDFEditItem? {
        guard case .item(let id) = selection else { return nil }
        return state.items.first { $0.id == id }
    }

    func deleteSelection() {
        switch selection {
        case .item(let id): change { $0.items.removeAll { $0.id == id } }
        case .existing(let key): change { _ = $0.removed.insert(key) }
        case nil: return
        }
        selection = nil
    }

    func undo() {
        guard let last = history.popLast() else { return }
        coalescing = nil
        state = last
        // Keep the selection while the thing it points at still exists.
        if case .item(let id) = selection, !state.items.contains(where: { $0.id == id }) { selection = nil }
    }

    // MARK: Form values

    func value(of field: PDFFormField) -> PDFFieldValue {
        state.values[field.key] ?? originalValues[field.key] ?? .text("")
    }

    func setValue(_ value: PDFFieldValue, for field: PDFFormField) {
        guard !field.readOnly else { return }
        change("value-\(field.key.page)-\(field.key.index)") { s in
            func put(_ v: PDFFieldValue, _ key: PDFAnnotationKey) {
                if originalValues[key] == v { s.values[key] = nil } else { s.values[key] = v }
            }
            if field.kind == .radio, value == .checked(true) {
                for peer in fields where peer.kind == .radio && peer.name == field.name && peer.key != field.key {
                    put(.checked(false), peer.key)
                }
            }
            put(value, field.key)
        }
    }

    // MARK: New fields

    func fieldName(for kind: PDFFieldKind, taken extra: [PDFEditItem] = []) -> String {
        var used = Set(fields.map(\.name))
        for item in state.items + extra { if case .field(let f) = item.content { used.insert(f.name) } }
        var n = 1
        while used.contains("\(kind.rawValue)-\(n)") { n += 1 }
        return "\(kind.rawValue)-\(n)"
    }

    private func newField(_ kind: PDFFieldKind) -> PDFNewField {
        if kind == .radio {
            // New radio buttons join the latest group, each with its own value.
            let group = state.items.reversed().compactMap { item -> String? in
                if case .field(let f) = item.content, f.kind == .radio { return f.name }
                return nil
            }.first ?? fieldName(for: .radio)
            let count = state.items.filter { if case .field(let f) = $0.content { f.name == group } else { false } }.count
            return PDFNewField(kind: .radio, name: group, value: "choice-\(count + 1)", checked: count == 0)
        }
        return PDFNewField(kind: kind, name: fieldName(for: kind))
    }

    func accept(_ proposal: PDFEditItem) {
        guard let i = proposals.firstIndex(where: { $0.id == proposal.id }) else { return }
        proposals.remove(at: i)
        var item = proposal
        if case .field(var f) = item.content {
            f.name = fieldName(for: f.kind)
            item.content = .field(f)
        }
        add(item)
    }

    func acceptAllProposals() {
        change { s in
            var named: [PDFEditItem] = []
            for var item in proposals {
                if case .field(var f) = item.content {
                    f.name = fieldName(for: f.kind, taken: named)
                    item.content = .field(f)
                }
                named.append(item)
            }
            s.items += named
        }
        proposals = []
    }

    // MARK: Pointer (displayed page coordinates)

    private func visualRect(_ item: PDFEditItem) -> CGRect { item.rect.applying(toVisual) }

    /// The resize handle sits at the bottom-right corner of the selected item.
    func handlePoint(_ item: PDFEditItem) -> CGPoint {
        let r = visualRect(item)
        return CGPoint(x: r.maxX, y: r.minY)
    }

    private func clampToPage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), visualSize.width), y: min(max(p.y, 0), visualSize.height))
    }

    func pointerDown(_ raw: CGPoint) {
        let p = clampToPage(raw)
        coalescing = nil
        drag = nil
        let slop = 6 / max(zoom, 0.1)
        // A press on the grey area around the page only deselects: it must not draw something at the page's edge.
        guard CGRect(origin: .zero, size: visualSize).insetBy(dx: -slop * 1.6, dy: -slop * 1.6).contains(raw) else {
            selection = nil
            return
        }
        switch mode {
        case .select:
            if let item = selectedItem, item.page == pageIndex {
                let h = handlePoint(item)
                if hypot(h.x - p.x, h.y - p.y) <= slop * 1.6 {
                    history.append(state)
                    drag = .resize(item.id, original: visualRect(item))
                    return
                }
            }
            if let item = state.items.reversed().first(where: {
                $0.page == pageIndex && visualRect($0).insetBy(dx: -slop, dy: -slop).contains(p)
            }) {
                selection = .item(item.id)
                history.append(state)
                drag = .move(item.id, from: p, original: visualRect(item))
                return
            }
            if let proposal = proposals.first(where: { $0.page == pageIndex && visualRect($0).contains(p) }) {
                accept(proposal)
                return
            }
            let pagePoint = p.applying(toPage)
            if let (index, _) = originals[pageIndex].enumerated().reversed().first(where: { i, a in
                a.type != "Link" && a.type != "Popup" && a.bounds.contains(pagePoint)
                    && !state.removed.contains(PDFAnnotationKey(page: pageIndex, index: i))
            }) {
                selection = .existing(PDFAnnotationKey(page: pageIndex, index: index))
                return
            }
            selection = nil
        case .ink:
            drag = .ink([p])
        default:
            selection = nil
            drag = .create(from: p)
        }
    }

    func pointerDragged(_ raw: CGPoint) {
        let p = clampToPage(raw)
        switch drag {
        case let .move(id, from, original):
            let size = visualSize
            let dx = min(max(p.x - from.x, -original.minX), max(0, size.width - original.maxX))
            let dy = min(max(p.y - from.y, -original.minY), max(0, size.height - original.maxY))
            replaceRect(id, original.offsetBy(dx: dx, dy: dy))
        case let .resize(id, original):
            guard let item = state.items.first(where: { $0.id == id }) else { return }
            var w = max(8, p.x - original.minX), h = max(8, original.maxY - p.y)
            if case .image(let stamp) = item.content, stamp.pixelSize.width > 0 {
                h = w * stamp.pixelSize.height / stamp.pixelSize.width       // pictures keep their shape
                w = max(8, w)
            }
            replaceRect(id, CGRect(x: original.minX, y: original.maxY - h, width: w, height: h))
        case let .create(from):
            draft = created(from: from, to: p, finished: false)
        case .ink(var points):
            points.append(p)
            drag = .ink(points)
            draft = PDFEditItem.ink(page: pageIndex, strokes: [points.map { $0.applying(toPage) }], color: style.color, width: style.width)
        case nil:
            break
        }
    }

    private func replaceRect(_ id: UUID, _ visual: CGRect) {
        var next = state
        guard let i = next.items.firstIndex(where: { $0.id == id }) else { return }
        next.items[i].rect = visual.applying(toPage)
        state = next
    }

    func pointerUp(_ raw: CGPoint) {
        let p = clampToPage(raw)
        defer { drag = nil }
        switch drag {
        case .move, .resize:
            if history.last == state { history.removeLast() }       // a plain click isn't an edit
        case let .create(from):
            draft = nil
            guard let item = created(from: from, to: p, finished: true) else { return }
            add(item)
            switch mode {
            case .text, .place, .field:
                selection = .item(item.id)
                mode = .select
            default: break
            }
        case .ink(var points):
            if let last = points.last, hypot(last.x - p.x, last.y - p.y) > 0.1 { points.append(p) }
            draft = nil
            add(PDFEditItem.ink(page: pageIndex, strokes: [points.map { $0.applying(toPage) }], color: style.color, width: style.width))
        case nil:
            break
        }
    }

    /// The item a creation drag from `a` to `b` describes. A click (no real drag) places a default size.
    private func created(from a: CGPoint, to b: CGPoint, finished: Bool) -> PDFEditItem? {
        let dragged = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        let isClick = dragged.width < 4 && dragged.height < 4
        /// A box of `size` whose top-left corner is at the click, kept on the page.
        func placed(_ size: CGSize) -> CGRect {
            let page = visualSize
            let w = min(size.width, page.width), h = min(size.height, page.height)
            return CGRect(x: min(max(0, a.x), page.width - w), y: min(max(0, a.y - h), page.height - h), width: w, height: h)
        }
        func box(_ defaultSize: CGSize) -> CGRect? {
            if !isClick { return dragged }
            return finished ? placed(defaultSize) : nil
        }
        switch mode {
        case .select, .ink:
            return nil
        case .line, .arrow:
            if isClick && !finished { return nil }
            let end = isClick ? CGPoint(x: min(visualSize.width, a.x + 100), y: a.y) : b
            return PDFEditItem.line(page: pageIndex, from: a.applying(toPage), to: end.applying(toPage),
                                    arrow: mode == .arrow, color: style.color, width: style.width)
        case .rectangle, .ellipse:
            guard let r = box(CGSize(width: 120, height: 80)) else { return nil }
            return PDFEditItem(page: pageIndex, rect: r.applying(toPage),
                               content: .shape(mode == .rectangle ? .rectangle : .ellipse,
                                               stroke: style.color, fill: style.fill, width: style.width))
        case .text:
            guard let r = box(CGSize(width: 180, height: style.textSize * 1.7)) else { return nil }
            return PDFEditItem(page: pageIndex, rect: r.applying(toPage),
                               content: .text("Text", size: style.textSize, font: style.font, color: style.color))
        case .place(let stamp):
            let ratio = stamp.pixelSize.width > 0 ? stamp.pixelSize.height / stamp.pixelSize.width : 1
            let width = isClick ? min(160, visualSize.width * 0.5) : max(8, dragged.width)
            if isClick && !finished { return nil }
            let size = CGSize(width: width, height: width * ratio)
            let r = isClick ? placed(size) : CGRect(x: dragged.minX, y: dragged.maxY - size.height, width: size.width, height: size.height)
            return PDFEditItem(page: pageIndex, rect: r.applying(toPage), content: .image(stamp))
        case .field(let kind):
            guard let r = box(kind.defaultSize) else { return nil }
            return PDFEditItem(page: pageIndex, rect: r.applying(toPage), content: .field(newField(kind)))
        }
    }

    /// Arrow keys move the selected item on screen.
    func nudge(dx: CGFloat, dy: CGFloat) {
        guard let item = selectedItem else { return }
        let moved = visualRect(item).offsetBy(dx: dx, dy: dy).applying(toPage)
        update(item.id, coalescing: "nudge") { $0.rect = moved }
    }

    // MARK: Preview

    /// Rebuild the preview document's annotations to match the current changes.
    private func refreshPreview() {
        PDFEngineAnnotate.setValues(fields.compactMap { f in
            guard originals[f.key.page].indices.contains(f.key.index) else { return nil }
            return (originals[f.key.page][f.key.index], value(of: f))
        })
        for p in 0..<pageCount {
            guard let page = document.page(at: p) else { continue }
            added[p]?.forEach(page.removeAnnotation)
            added[p] = nil
            for (i, a) in originals[p].enumerated() {
                let key = PDFAnnotationKey(page: p, index: i)
                let hidden = state.removed.contains(key)
                if a.type != "Link" && a.type != "Popup" && a.shouldDisplay == hidden { a.shouldDisplay = !hidden }
            }
            var shown = state.items.filter { $0.page == p }
            if let draft, draft.page == p { shown.append(draft) }
            guard !shown.isEmpty else { continue }
            let annotations = shown.map { PDFEngineAnnotate.annotation(for: $0, rotation: page.rotation) }
            annotations.forEach(page.addAnnotation)
            added[p] = annotations
        }
        revision += 1
    }
}

// MARK: - Scan

/// Pages captured from an iPhone, iPad, scanner or image files, before they are saved as a PDF.
final class PDFScanSession: ObservableObject {
    @Published private(set) var pages: [PDFScanPage] = []
    @Published var selection: UUID?
    @Published var makeSearchable = true
    /// Scans have no original file to sit beside, so they go here.
    @Published var folder = URL(fileURLWithPath: FS.downloadsFolder, isDirectory: true)
    let scanner = PDFScannerController()
    private var saved: [PDFScanPage] = []
    private var thumbnails: [String: NSImage] = [:]

    init() {
        scanner.onPage = { [weak self] data in
            DispatchQueue.main.async { try? self?.add(data, isPDF: false) }
        }
    }

    deinit { scanner.stop() }

    var dirty: Bool { !pages.isEmpty && pages != saved }
    var selected: PDFScanPage? { pages.first { $0.id == selection } }

    private func append(_ new: [PDFScanPage]) {
        pages += new
        selection = new.first?.id ?? selection
    }

    func add(_ data: Data, isPDF: Bool) throws { append(try PDFScan.pages(from: data, isPDF: isPDF)) }
    func add(file url: URL) throws { append(try PDFScan.pages(from: url)) }

    func remove(_ id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        pages.remove(at: i)
        if selection == id { selection = pages.isEmpty ? nil : pages[min(i, pages.count - 1)].id }
    }

    func move(_ id: UUID, by delta: Int) {
        guard let i = pages.firstIndex(where: { $0.id == id }), pages.indices.contains(i + delta) else { return }
        pages.swapAt(i, i + delta)
    }

    /// Drag and drop: take `id` out and put it where `target` is.
    func drop(_ id: UUID, on target: UUID) {
        guard id != target, let from = pages.firstIndex(where: { $0.id == id }),
              let to = pages.firstIndex(where: { $0.id == target }) else { return }
        let page = pages.remove(at: from)
        pages.insert(page, at: to)
    }

    /// Rotating turns the crop with the page, so what was kept stays kept.
    func rotate(_ id: UUID, by degrees: Int) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        for _ in 0..<(PDFGeometry.normalized(degrees) / 90) {
            let m = pages[i].crop
            pages[i].crop = PDFMargins(top: m.left, left: m.bottom, bottom: m.right, right: m.top)
            pages[i].rotation = PDFGeometry.normalized(pages[i].rotation + 90)
        }
    }

    func setCrop(_ margins: PDFMargins, for id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        pages[i].crop = margins
    }

    func markSaved(_ snapshot: [PDFScanPage]) {
        saved = snapshot
        objectWillChange.send()
    }

    func thumbnail(_ page: PDFScanPage) -> NSImage? {
        let m = page.crop
        let key = "\(page.id)/\(page.rotation)/\(m.top),\(m.left),\(m.bottom),\(m.right)"
        if let hit = thumbnails[key] { return hit }
        guard let rendered = PDFScan.image(page) else { return nil }
        let k = min(1, 220 / max(rendered.size.width, rendered.size.height))
        let image = NSImage(cgImage: rendered.image, size: NSSize(width: rendered.size.width * k, height: rendered.size.height * k))
        thumbnails = thumbnails.filter { !$0.key.hasPrefix("\(page.id)/") }
        thumbnails[key] = image
        return image
    }
}

// MARK: - Compare

final class PDFCompareSession: ObservableObject {
    let first: URL
    let second: URL
    let pageCount: Int
    @Published var page = 0 { didSet { if page != oldValue { loadPage() } } }
    @Published private(set) var current: PDFCompare.PageResult?
    /// Summary of every page, once asked for.
    @Published private(set) var results: [PDFPageComparison]?
    @Published private(set) var summarising = false
    @Published var showHighlight = true
    @Published var zoom: Double = 1
    @Published private(set) var error: String?

    /// The documents are only touched on this queue.
    private let queue = DispatchQueue(label: "versace.pdf.compare", qos: .userInitiated)
    private let a: PDFDocument
    private let b: PDFDocument
    private let job = PDFJobContext()

    init(first: URL, second: URL) throws {
        a = try PDFLoader.open(first, for: .copy)
        b = try PDFLoader.open(second, for: .copy)
        self.first = first
        self.second = second
        pageCount = max(a.pageCount, b.pageCount)
        loadPage()
    }

    deinit { job.cancel() }

    private func loadPage() {
        let index = page
        queue.async { [weak self, a, b] in
            let result = PDFCompare.page(index, a, b, context: PDFCompare.makeContext())
            DispatchQueue.main.async {
                guard let self, self.page == index else { return }
                self.current = result
            }
        }
    }

    func summarise() {
        guard !summarising else { return }
        summarising = true
        error = nil
        let (first, second, job) = (first, second, job)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Result { try PDFCompare.compare(first, second, ctx: job) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.summarising = false
                switch outcome {
                case .success(let r): self.results = r
                case .failure(let e): self.error = e.localizedDescription
                }
            }
        }
    }
}
