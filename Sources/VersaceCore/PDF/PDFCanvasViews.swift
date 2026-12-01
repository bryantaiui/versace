import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// The Studio's centre canvas: preview, page grid, crop box, page editor, signature pad and the compare panes.

struct PDFEmptyCanvas: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light))
            Text(text).font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center)
        }
        .foregroundStyle(Ink.tertiary)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// ◀ Page 2 of 9 ▶
struct PDFPager: View {
    @Binding var page: Int
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            button("chevron.left", disabled: page <= 0) { page -= 1 }
            Text("Page \(min(page + 1, count)) of \(count)").font(rounded(11.5)).monospacedDigit().foregroundStyle(Ink.secondary)
                .lineLimit(1).fixedSize()
            button("chevron.right", disabled: page >= count - 1) { page += 1 }
        }
    }

    private func button(_ symbol: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                .frame(width: 26, height: 22).background(Color.primary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.35 : 1)
    }
}

// MARK: - Preview

/// Read-only preview with PDFKit's own scrolling, zooming and text selection. Nothing shown here is ever saved.
struct PDFPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .clear
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }

    static func dismantleNSView(_ view: PDFView, coordinator: ()) { view.document = nil }
}

/// One page rendered off the main thread, with whatever the active tool will stamp on it.
struct PDFStampPreview: View {
    @ObservedObject var store: PDFStore
    let url: URL
    let tool: PDFTool
    @State private var page = 0
    @State private var image: CGImage?
    @State private var count = 1

    private struct Key: Equatable {
        var url: URL, page: Int
        var watermark: PDFWatermarkOptions?
        var numbers: PDFPageNumberOptions?
    }

    var body: some View {
        let key = Key(url: url, page: page, watermark: tool == .watermark ? store.watermark : nil,
                      numbers: tool == .pageNumbers ? store.numbers : nil)
        VStack(spacing: 10) {
            ZStack {
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            PDFPager(page: $page, count: count)
        }
        .padding(18)
        .task(id: "\(key)") {
            let result = await Task.detached(priority: .userInitiated) {
                PDFEngineRender.preview(key.url, page: key.page, watermark: key.watermark, numbers: key.numbers)
            }.value
            guard !Task.isCancelled else { return }
            image = result.image
            count = max(1, result.pageCount)
            if page >= count { page = count - 1 }
        }
    }
}

/// Thumbnails of the images that will become pages, in order.
struct PDFImageGrid: View {
    @ObservedObject var store: PDFStore
    @ObservedObject private var cache = ThumbCache.shared

    var body: some View {
        let images = PDFTool.imagesToPDF.usable(store.files)
        if images.isEmpty {
            PDFEmptyCanvas(symbol: "photo.on.rectangle", text: "Add or drop images. Each becomes a page.")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
                    ForEach(Array(images.enumerated()), id: \.element) { index, url in
                        VStack(spacing: 5) {
                            ZStack {
                                Color.primary.opacity(0.05)
                                if let t = cache.thumb(for: url.path) { Image(nsImage: t.image).resizable().scaledToFit() }
                            }
                            .frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onAppear { cache.load(url.path) }
                            HStack(spacing: 6) {
                                Button { store.move(url, by: -1, among: .imagesToPDF) } label: { Image(systemName: "arrow.left") }
                                    .disabled(index == 0)
                                Text("\(index + 1)").font(rounded(11)).monospacedDigit()
                                Button { store.move(url, by: 1, among: .imagesToPDF) } label: { Image(systemName: "arrow.right") }
                                    .disabled(index == images.count - 1)
                            }
                            .buttonStyle(.borderless).foregroundStyle(Ink.secondary)
                        }
                        .padding(8).cardSurface().help(url.path)
                    }
                }
                .padding(14)
            }
        }
    }
}

// MARK: - Organize

struct PDFOrganizeGrid: View {
    @ObservedObject var session: PDFOrganizeSession
    @State private var dragging = Set<UUID>()

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 170), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(session.items) { item in
                    card(item)
                        .onDrag {
                            dragging = session.selection.contains(item.id) ? session.selection : [item.id]
                            session.selection = dragging
                            return NSItemProvider(object: item.id.uuidString as NSString)
                        }
                        .onDrop(of: [.plainText], delegate: ReorderDrop(target: item.id, session: session, dragging: $dragging))
                }
            }
            .padding(14)
        }
        .background(Color.clear.contentShape(Rectangle()).onTapGesture { session.selection = [] })
        .focusable()
        .focusEffectDisabled()
        .onDeleteCommand { session.deleteSelection() }
    }

    private func card(_ item: PDFOrganizeSession.Item) -> some View {
        let selected = session.selection.contains(item.id)
        return VStack(spacing: 6) {
            ZStack {
                Color.primary.opacity(0.04)
                if let image = session.thumbnail(item) {
                    Image(nsImage: image).resizable().scaledToFit().shadow(color: .black.opacity(0.18), radius: 3, y: 1).padding(6)
                }
            }
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(session.label(item)).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle)
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.22) : Ink.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture {
            let mods = NSEvent.modifierFlags
            session.click(item.id, command: mods.contains(.command), shift: mods.contains(.shift))
        }
    }

    private struct ReorderDrop: DropDelegate {
        let target: UUID
        let session: PDFOrganizeSession
        @Binding var dragging: Set<UUID>

        func validateDrop(info: DropInfo) -> Bool { !dragging.isEmpty }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool {
            session.drop(dragging, on: target)
            dragging = []
            return true
        }
    }
}

// MARK: - Crop

enum PDFCropHandle: CaseIterable {
    case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight, move

    var edges: (top: Bool, left: Bool, bottom: Bool, right: Bool) {
        switch self {
        case .topLeft: (true, true, false, false)
        case .top: (true, false, false, false)
        case .topRight: (true, false, false, true)
        case .left: (false, true, false, false)
        case .right: (false, false, false, true)
        case .bottomLeft: (false, true, true, false)
        case .bottom: (false, false, true, false)
        case .bottomRight: (false, false, true, true)
        case .move: (false, false, false, false)
        }
    }

    /// Margins after dragging this handle by (`dx` right, `dy` down) page points on a page of `size`.
    func drag(_ m: PDFMargins, dx: Double, dy: Double, size: CGSize) -> PDFMargins {
        let least = Double(PDFEngineCore.minimumCropSide)
        var out = m
        if self == .move {
            let x = min(max(dx, -m.left), m.right), y = min(max(dy, -m.top), m.bottom)
            out.left += x; out.right -= x; out.top += y; out.bottom -= y
        } else {
            let e = edges
            func limit(_ v: Double, _ opposite: Double, _ extent: Double) -> Double {
                min(max(0, v), max(0, extent - opposite - least))
            }
            if e.left { out.left = limit(m.left + dx, m.right, size.width) }
            if e.right { out.right = limit(m.right - dx, m.left, size.width) }
            if e.top { out.top = limit(m.top + dy, m.bottom, size.height) }
            if e.bottom { out.bottom = limit(m.bottom - dy, m.top, size.height) }
        }
        out.top = out.top.rounded(); out.left = out.left.rounded(); out.bottom = out.bottom.rounded(); out.right = out.right.rounded()
        return out
    }
}

/// A page with a draggable crop box, tied to the numeric margins in the inspector.
struct PDFCropCanvas: View {
    @ObservedObject var store: PDFStore
    let url: URL
    @Binding var page: Int
    @State private var image: CGImage?
    @State private var size = CGSize(width: 1, height: 1)
    @State private var count = 1

    var body: some View {
        VStack(spacing: 10) {
            PDFCropArea(image: image, size: size, margins: $store.cropMargins)
            PDFPager(page: $page, count: count)
        }
        .padding(18)
        .onAppear(perform: load)
        .onChange(of: url) { load() }
        .onChange(of: page) { load() }
    }

    private func load() {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else { image = nil; count = 1; return }
        count = doc.pageCount
        let index = min(max(0, page), count - 1)
        if index != page { page = index; return }
        guard let p = doc.page(at: index) else { return }
        size = PDFGeometry.visualSize(p.bounds(for: .cropBox).size, rotation: p.rotation)
        image = PDFRender.image(p, dpi: 110)
    }
}

/// An image fitted into the space, with everything outside `margins` (points on a page of `size`) shaded and handles
/// to drag the box.
struct PDFCropArea: View {
    let image: CGImage?
    let size: CGSize
    @Binding var margins: PDFMargins
    @State private var start: PDFMargins?

    var body: some View {
        GeometryReader { geo in
            let k = max(0.01, min(geo.size.width / size.width, geo.size.height / size.height))
            let w = size.width * k, h = size.height * k
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: w, height: h)
                    overlay(scale: k, width: w, height: h)
                }
            }
            .frame(width: w, height: h)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    @ViewBuilder private func overlay(scale k: CGFloat, width w: CGFloat, height h: CGFloat) -> some View {
        let m = margins
        let rect = CGRect(x: m.left * k, y: m.top * k,
                          width: max(0, w - (m.left + m.right) * k), height: max(0, h - (m.top + m.bottom) * k))
        // Everything that will be cut away is shaded.
        Path { p in p.addRect(CGRect(x: 0, y: 0, width: w, height: h)); p.addRect(rect) }
            .fill(Color.black.opacity(0.42), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
        Rectangle().fill(Color.accentColor.opacity(0.001))
            .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5))
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .gesture(drag(.move, scale: k))
        ForEach(PDFCropHandle.allCases.filter { $0 != .move }, id: \.self) { handle in
            let e = handle.edges
            Circle().fill(Color.white).overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2))
                .frame(width: 11, height: 11)
                .padding(5).contentShape(Rectangle())
                .position(x: e.left ? rect.minX : e.right ? rect.maxX : rect.midX,
                          y: e.top ? rect.minY : e.bottom ? rect.maxY : rect.midY)
                .gesture(drag(handle, scale: k))
        }
    }

    private func drag(_ handle: PDFCropHandle, scale k: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { v in
                let from = start ?? margins
                start = from
                margins = handle.drag(from, dx: v.translation.width / k, dy: v.translation.height / k, size: size)
            }
            .onEnded { _ in start = nil }
    }
}

// MARK: - Scan

/// The captured pages: the selected one large with its crop box, all of them in a strip below.
struct PDFScanCanvas: View {
    @ObservedObject var session: PDFScanSession
    @State private var preview: CGImage?
    @State private var dragging: UUID?

    var body: some View {
        if session.pages.isEmpty {
            PDFEmptyCanvas(symbol: PDFTool.scan.symbol,
                           text: "Capture pages with your iPhone or iPad, a scanner,\nor add image files from the panel on the right.")
        } else {
            VStack(spacing: 10) {
                if let page = session.selected {
                    // Shown rotated but uncropped, so the crop box can be widened again.
                    PDFCropArea(image: preview, size: page.displaySize,
                                margins: Binding(get: { session.selected?.crop ?? PDFMargins() },
                                                 set: { session.setCrop($0, for: page.id) }))
                        .padding(18)
                        .task(id: "\(page.id)/\(page.rotation)") {
                            var whole = page
                            whole.crop = PDFMargins()
                            preview = PDFScan.image(whole)?.image
                        }
                } else {
                    Spacer()
                }
                Divider()
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(Array(session.pages.enumerated()), id: \.element.id) { index, page in thumbnail(page, index) }
                    }
                    .padding(.horizontal, 12)
                }
                .frame(height: 118).padding(.bottom, 6)
            }
        }
    }

    private func thumbnail(_ page: PDFScanPage, _ index: Int) -> some View {
        let selected = session.selection == page.id
        return VStack(spacing: 4) {
            ZStack {
                if let image = session.thumbnail(page) { Image(nsImage: image).resizable().scaledToFit() }
            }
            .frame(width: 74, height: 84)
            Text("\(index + 1)").font(rounded(10.5)).monospacedDigit()
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Color.accentColor.opacity(0.22) : Ink.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture { session.selection = page.id }
        .onDrag {
            dragging = page.id
            return NSItemProvider(object: page.id.uuidString as NSString)
        }
        .onDrop(of: [.plainText], delegate: ScanDrop(target: page.id, session: session, dragging: $dragging))
    }

    private struct ScanDrop: DropDelegate {
        let target: UUID
        let session: PDFScanSession
        @Binding var dragging: UUID?

        func validateDrop(info: DropInfo) -> Bool { dragging != nil }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool {
            if let id = dragging { session.drop(id, on: target) }
            dragging = nil
            return true
        }
    }
}

// MARK: - Page editor

/// Draws the preview page and turns mouse and keyboard events into session edits.
final class PDFPageEditorView: NSView {
    var session: PDFEditSession?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the page sits in the view, and how many view points one page point takes.
    var layoutInfo: (origin: CGPoint, scale: CGFloat) {
        guard let session else { return (.zero, 1) }
        let size = session.visualSize
        let room = bounds.insetBy(dx: 18, dy: 18)
        let k = max(0.05, min(room.width / size.width, room.height / size.height))
        return (CGPoint(x: bounds.midX - size.width * k / 2, y: bounds.midY - size.height * k / 2), k)
    }

    func pagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let (o, k) = layoutInfo
        return CGPoint(x: (p.x - o.x) / k, y: (p.y - o.y) / k)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let session, let page = session.page, let c = NSGraphicsContext.current?.cgContext else { return }
        let (o, k) = layoutInfo
        session.zoom = k
        let size = session.visualSize
        let frame = CGRect(origin: o, size: CGSize(width: size.width * k, height: size.height * k))
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: NSColor.black.withAlphaComponent(0.25).cgColor)
        c.setFillColor(NSColor.white.cgColor)
        c.fill(frame)
        c.restoreGState()

        c.saveGState()
        c.clip(to: frame)
        c.translateBy(x: o.x, y: o.y)
        c.scaleBy(x: k, y: k)
        page.draw(with: .cropBox, to: c)
        c.restoreGState()

        func viewRect(_ pageRect: CGRect) -> CGRect {
            let v = pageRect.applying(session.toVisual)
            return CGRect(x: o.x + v.minX * k, y: o.y + v.minY * k, width: v.width * k, height: v.height * k)
        }
        // Empty form fields are invisible on paper; tint them while editing.
        c.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor)
        for item in session.items where item.page == session.pageIndex {
            if case .field = item.content { c.fill(viewRect(item.rect)) }
        }
        for field in session.fields where field.key.page == session.pageIndex && !session.removed.contains(field.key) {
            c.fill(viewRect(field.rect))
        }
        c.saveGState()
        c.setLineDash(phase: 0, lengths: [4, 3])
        c.setStrokeColor(NSColor.systemOrange.cgColor)
        c.setLineWidth(1.5)
        for p in session.proposals where p.page == session.pageIndex { c.stroke(viewRect(p.rect)) }
        c.restoreGState()

        var outline: CGRect?
        if let item = session.selectedItem, item.page == session.pageIndex { outline = viewRect(item.rect) }
        if case .existing(let key) = session.selection, key.page == session.pageIndex,
           let a = page.annotations[safe: key.index] { outline = viewRect(a.bounds) }
        if let outline {
            c.setStrokeColor(NSColor.controlAccentColor.cgColor)
            c.setLineWidth(1.5)
            c.stroke(outline.insetBy(dx: -2, dy: -2))
            if session.selectedItem != nil {
                let handle = CGRect(x: outline.maxX - 5, y: outline.minY - 5, width: 10, height: 10)
                c.setFillColor(NSColor.white.cgColor)
                c.fillEllipse(in: handle)
                c.strokeEllipse(in: handle)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        session?.pointerDown(pagePoint(event))
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) { session?.pointerDragged(pagePoint(event)); needsDisplay = true }
    override func mouseUp(with event: NSEvent) { session?.pointerUp(pagePoint(event)); needsDisplay = true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: session?.mode == .select ? .arrow : .crosshair)
    }

    override func keyDown(with event: NSEvent) {
        guard let session else { return super.keyDown(with: event) }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117: session.deleteSelection()
        case 53: session.selection = nil; session.mode = .select
        case 123: session.nudge(dx: -step, dy: 0)
        case 124: session.nudge(dx: step, dy: 0)
        case 125: session.nudge(dx: 0, dy: -step)
        case 126: session.nudge(dx: 0, dy: step)
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" { session.undo() }
            else { return super.keyDown(with: event) }
        }
        needsDisplay = true
    }
}

private struct PDFPageEditor: NSViewRepresentable {
    let session: PDFEditSession
    // Listed so SwiftUI redraws when any of them changes.
    let revision: Int
    let selection: PDFEditSession.Selection?
    let mode: PDFEditSession.Mode
    let proposals: [PDFEditItem]

    func makeNSView(context: Context) -> PDFPageEditorView { PDFPageEditorView() }

    func updateNSView(_ view: PDFPageEditorView, context: Context) {
        view.session = session
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }
}

struct PDFEditCanvas: View {
    @ObservedObject var session: PDFEditSession

    var body: some View {
        VStack(spacing: 6) {
            PDFPageEditor(session: session, revision: session.revision, selection: session.selection,
                          mode: session.mode, proposals: session.proposals)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            PDFPager(page: $session.pageIndex, count: session.pageCount).padding(.bottom, 10)
        }
    }
}

// MARK: - Signature pad

/// Draw with the trackpad (or mouse): press and drag.
final class PDFSignaturePadView: NSView {
    private(set) var strokes: [[CGPoint]] = []
    var onChange: (([[CGPoint]]) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func clear() { strokes = []; needsDisplay = true; onChange?(strokes) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.setStrokeColor(NSColor(calibratedWhite: 0.8, alpha: 1).cgColor)
        c.setLineWidth(1)
        c.move(to: CGPoint(x: 24, y: bounds.height * 0.3)); c.addLine(to: CGPoint(x: bounds.width - 24, y: bounds.height * 0.3)); c.strokePath()
        c.setStrokeColor(NSColor(srgbRed: 0.05, green: 0.08, blue: 0.2, alpha: 1).cgColor)
        c.setLineWidth(2.4); c.setLineCap(.round); c.setLineJoin(.round)
        for s in strokes { c.addPath(PDFSignatureImage.smoothPath(s)); c.strokePath() }
    }

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(max(0, p.x), bounds.width), y: min(max(0, p.y), bounds.height))
    }
    override func mouseDown(with event: NSEvent) { strokes.append([point(event)]); needsDisplay = true }
    override func mouseDragged(with event: NSEvent) {
        guard !strokes.isEmpty else { return }
        strokes[strokes.count - 1].append(point(event))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { onChange?(strokes) }
}

/// The sheet for drawing a new signature.
struct PDFSignatureSheet: View {
    var onSave: (CGImage) -> Void
    var onCancel: () -> Void
    @State private var strokes: [[CGPoint]] = []
    @State private var clearCount = 0
    private let size = CGSize(width: 520, height: 200)

    private struct Pad: NSViewRepresentable {
        @Binding var strokes: [[CGPoint]]
        let clearCount: Int
        final class Coordinator { var cleared = 0 }
        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeNSView(context: Context) -> PDFSignaturePadView { PDFSignaturePadView() }
        func updateNSView(_ view: PDFSignaturePadView, context: Context) {
            view.onChange = { s in strokes = s }
            if context.coordinator.cleared != clearCount {
                context.coordinator.cleared = clearCount
                DispatchQueue.main.async { view.clear() }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Draw your signature").font(rounded(14))
            Pad(strokes: $strokes, clearCount: clearCount)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.hairline, lineWidth: 1))
            HStack {
                Button("Clear") { clearCount += 1 }.disabled(strokes.isEmpty)
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save Signature") {
                    if let image = PDFSignatureImage.render(strokes, canvas: size) { onSave(image) }
                }
                .keyboardShortcut(.defaultAction).disabled(strokes.isEmpty)
            }
        }
        .padding(18)
    }
}

/// A button that opens the system's iPhone / iPad import menu.
struct PDFDeviceImportButton: NSViewRepresentable {
    let title: String
    var onImport: (Data, Bool) -> Void

    final class Host: PDFDeviceImportView {
        let button = NSButton(title: "", target: nil, action: nil)
        override init(frame: NSRect) {
            super.init(frame: frame)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = #selector(open)
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: leadingAnchor), button.trailingAnchor.constraint(equalTo: trailingAnchor),
                button.topAnchor.constraint(equalTo: topAnchor), button.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { button.intrinsicContentSize }
        @objc private func open() { showMenu() }
    }

    func makeNSView(context: Context) -> Host { Host(frame: .zero) }
    func updateNSView(_ view: Host, context: Context) {
        view.button.title = title
        view.onImport = onImport
    }
}

// MARK: - Compare

struct PDFCompareCanvas: View {
    @ObservedObject var session: PDFCompareSession

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let paneWidth: CGFloat = max(80, (geo.size.width - 30) / 2) * CGFloat(session.zoom)
                // One scroll view holds both pages, so they always scroll and zoom together.
                ScrollView([.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: 10) {
                        pane(session.first, session.current?.first, width: paneWidth)
                        pane(session.second, session.current?.second, width: paneWidth)
                    }
                    .padding(10)
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .top)
                }
            }
            HStack(spacing: 16) {
                PDFPager(page: $session.page, count: session.pageCount)
                if let r = session.current, r.comparison.index == session.page {
                    Chip(text: r.comparison.summary,
                         fg: r.comparison.identical ? Ink.secondary : Ink.red,
                         bg: r.comparison.identical ? Color.primary.opacity(0.10) : Ink.red.opacity(0.15))
                }
            }
            .padding(.bottom, 10)
        }
    }

    private func pane(_ url: URL, _ image: CGImage?, width: CGFloat) -> some View {
        VStack(spacing: 5) {
            Text(url.lastPathComponent).font(rounded(11)).foregroundStyle(Ink.secondary).lineLimit(1).truncationMode(.middle)
                .frame(width: width)
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                    .overlay {
                        if session.showHighlight, let mark = session.current?.highlight {
                            Image(decorative: mark, scale: 1).resizable()
                        }
                    }
                    .frame(width: width)
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
            } else {
                Text(session.current == nil ? "Rendering…" : "No such page")
                    .font(.system(size: 11)).foregroundStyle(Ink.tertiary)
                    .frame(width: width, height: width * 1.3)
                    .background(Color.primary.opacity(0.04))
            }
        }
    }
}
