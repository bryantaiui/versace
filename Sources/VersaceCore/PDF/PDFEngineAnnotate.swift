import AppKit
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

// PDFKit facts this file relies on (checked on this Mac, covered by SelfTestPDF):
//  • New annotations are stamped with the macOS user's full name; it is cleared on everything Versace adds.
//  • A custom annotation subclass's drawing is saved as the annotation's appearance.
//  • Radio buttons only keep their selection across a save when the appearance state (/AS) is set too, and
//    switching one off can disturb its group, so "off" values are applied before "on" values.

// MARK: - Edit model

/// An image placed on a page (a picture or a saved signature), kept as PNG data.
struct PDFStampImage: Equatable {
    let png: Data
    let pixelSize: CGSize

    init?(png: Data) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.png = png
        pixelSize = CGSize(width: image.width, height: image.height)
    }

    init?(image: CGImage) {
        guard let data = PDFSignatureImage.png(image) else { return nil }
        self.init(png: data)
    }

    var image: CGImage? {
        CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}

enum PDFFieldKind: String, CaseIterable, Identifiable {
    case text, checkbox, radio, dropdown, list

    var id: String { rawValue }
    var title: String {
        switch self {
        case .text: "Text field"
        case .checkbox: "Checkbox"
        case .radio: "Radio button"
        case .dropdown: "Dropdown"
        case .list: "List"
        }
    }
    var symbol: String {
        switch self {
        case .text: "character.cursor.ibeam"
        case .checkbox: "checkmark.square"
        case .radio: "circle.inset.filled"
        case .dropdown: "chevron.up.chevron.down"
        case .list: "list.bullet"
        }
    }
    /// Size on the displayed page when placed with a click.
    var defaultSize: CGSize {
        switch self {
        case .text: CGSize(width: 160, height: 22)
        case .checkbox, .radio: CGSize(width: 16, height: 16)
        case .dropdown: CGSize(width: 140, height: 22)
        case .list: CGSize(width: 140, height: 60)
        }
    }
}

/// A form field to be created.
struct PDFNewField: Equatable {
    var kind: PDFFieldKind
    /// Radio buttons that share a name form one group.
    var name: String
    /// Text or selected choice; for a radio button, the value it stands for.
    var value = ""
    var options: [String] = ["Option 1", "Option 2"]
    var checked = false
}

enum PDFShapeKind: String, Equatable { case rectangle, ellipse }

/// One thing added to a page. Geometry is in page space; line and ink points are fractions of `rect`, so moving or
/// resizing an item only ever changes `rect`.
struct PDFEditItem: Identifiable, Equatable {
    enum Content: Equatable {
        case text(String, size: Double, font: PDFFontChoice, color: PDFColor)
        case shape(PDFShapeKind, stroke: PDFColor, fill: PDFColor?, width: Double)
        case line(from: CGPoint, to: CGPoint, arrow: Bool, color: PDFColor, width: Double)
        case ink([[CGPoint]], color: PDFColor, width: Double)
        case image(PDFStampImage)
        case field(PDFNewField)
    }

    var id = UUID()
    var page: Int
    var rect: CGRect
    var content: Content

    /// A fraction of `rect` ⇄ a page point.
    static func unit(_ p: CGPoint, in r: CGRect) -> CGPoint {
        CGPoint(x: r.width > 0 ? (p.x - r.minX) / r.width : 0.5, y: r.height > 0 ? (p.y - r.minY) / r.height : 0.5)
    }
    static func point(_ u: CGPoint, in r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + u.x * r.width, y: r.minY + u.y * r.height)
    }

    /// The rectangle around some page points, never thinner than a point.
    static func bounds(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var r = CGRect(origin: first, size: .zero)
        for p in points { r = r.union(CGRect(origin: p, size: .zero)) }
        return r.insetBy(dx: r.width < 1 ? -0.5 : 0, dy: r.height < 1 ? -0.5 : 0)
    }

    static func line(page: Int, from: CGPoint, to: CGPoint, arrow: Bool, color: PDFColor, width: Double) -> PDFEditItem {
        let r = bounds(of: [from, to])
        return PDFEditItem(page: page, rect: r, content: .line(from: unit(from, in: r), to: unit(to, in: r), arrow: arrow, color: color, width: width))
    }

    static func ink(page: Int, strokes: [[CGPoint]], color: PDFColor, width: Double) -> PDFEditItem {
        let r = bounds(of: strokes.flatMap { $0 })
        return PDFEditItem(page: page, rect: r, content: .ink(strokes.map { $0.map { unit($0, in: r) } }, color: color, width: width))
    }
}

/// An existing annotation, by position: stable between two loads of the same file.
struct PDFAnnotationKey: Hashable {
    var page: Int
    var index: Int
}

enum PDFFieldValue: Equatable {
    case text(String)
    case checked(Bool)
}

/// Everything one Edit / Sign / Forms session changes.
struct PDFEditPlan: Equatable {
    var items: [PDFEditItem] = []
    var values: [PDFAnnotationKey: PDFFieldValue] = [:]
    var removed: Set<PDFAnnotationKey> = []
    /// Draw all annotations and form fields into the page content, so they can no longer be edited.
    var flatten = false
    /// Print a thin outline under new form fields so they are visible in every PDF viewer.
    var fieldOutlines = true
    var suffix = "-edited"

    var isEmpty: Bool { items.isEmpty && values.isEmpty && removed.isEmpty }
}

/// A fillable field found in a document.
struct PDFFormField: Identifiable, Equatable {
    enum Kind: Equatable { case text(multiline: Bool), checkbox, radio, choice(options: [String], isList: Bool) }
    var key: PDFAnnotationKey
    var name: String
    var kind: Kind
    var rect: CGRect
    var text: String
    var checked: Bool
    var readOnly: Bool
    var id: PDFAnnotationKey { key }
}

// MARK: - Annotations

/// A picture or signature stamp that stays upright on rotated pages.
final class PDFImageAnnotation: PDFAnnotation {
    var picture: CGImage?
    var pageRotation = 0

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let picture else { return }
        let size = PDFGeometry.visualSize(bounds.size, rotation: pageRotation)
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: CGFloat(PDFGeometry.normalized(pageRotation)) * .pi / 180)
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        context.restoreGState()
    }
}

extension PDFColor {
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

enum PDFEngineAnnotate {
    /// The annotation that represents `item` on a page turned by `rotation` degrees.
    static func annotation(for item: PDFEditItem, rotation: Int) -> PDFAnnotation {
        func make(_ type: PDFAnnotationSubtype, _ bounds: CGRect) -> PDFAnnotation {
            let a = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
            a.userName = nil
            return a
        }
        func border(_ width: Double) -> PDFBorder {
            let b = PDFBorder()
            b.lineWidth = CGFloat(width)
            return b
        }
        switch item.content {
        case let .text(text, size, font, color):
            let a = make(.freeText, item.rect)
            a.contents = text
            a.font = NSFont(name: font.rawValue, size: CGFloat(size)) ?? .systemFont(ofSize: CGFloat(size))
            a.fontColor = color.nsColor
            a.color = .clear
            a.border = border(0)
            return a
        case let .shape(kind, stroke, fill, width):
            let a = make(kind == .rectangle ? .square : .circle, item.rect)
            a.color = stroke.nsColor
            a.interiorColor = fill?.nsColor
            a.border = border(width)
            return a
        case let .line(from, to, arrow, color, width):
            let pad = CGFloat(max(width * 4, 6))                      // room for the arrow head
            let bounds = item.rect.insetBy(dx: -pad, dy: -pad)
            let a = make(.line, bounds)
            let p = PDFEditItem.point(from, in: item.rect), q = PDFEditItem.point(to, in: item.rect)
            a.startPoint = CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY)
            a.endPoint = CGPoint(x: q.x - bounds.minX, y: q.y - bounds.minY)
            a.endLineStyle = arrow ? .closedArrow : .none
            a.color = color.nsColor
            a.interiorColor = color.nsColor
            a.border = border(width)
            return a
        case let .ink(strokes, color, width):
            let bounds = item.rect.insetBy(dx: -CGFloat(width), dy: -CGFloat(width))
            let a = make(.ink, bounds)
            a.color = color.nsColor
            a.border = border(width)
            for stroke in strokes where !stroke.isEmpty {
                let points = stroke.map { PDFEditItem.point($0, in: item.rect) }.map { CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY) }
                let path = NSBezierPath()
                path.lineWidth = CGFloat(width)
                path.lineCapStyle = .round
                path.move(to: points[0])
                if points.count == 1 { path.line(to: CGPoint(x: points[0].x + 0.1, y: points[0].y)) }
                for p in points.dropFirst() { path.line(to: p) }
                a.add(path)
            }
            return a
        case let .image(stamp):
            let a = PDFImageAnnotation(bounds: item.rect, forType: .stamp, withProperties: nil)
            a.userName = nil
            a.picture = stamp.image
            a.pageRotation = rotation
            return a
        case let .field(field):
            let a = make(.widget, item.rect)
            switch field.kind {
            case .text:
                a.widgetFieldType = .text
                a.fieldName = field.name
                a.font = .init(name: "Helvetica", size: min(14, max(8, min(item.rect.width, item.rect.height) * 0.62)))
                a.widgetStringValue = field.value
            case .checkbox:
                a.widgetFieldType = .button
                a.widgetControlType = .checkBoxControl
                a.fieldName = field.name
                a.buttonWidgetState = field.checked ? .onState : .offState
            case .radio:
                a.widgetFieldType = .button
                a.widgetControlType = .radioButtonControl
                a.fieldName = field.name
                let on = field.value.isEmpty ? "Yes" : field.value
                a.buttonWidgetStateString = on
                a.buttonWidgetState = field.checked ? .onState : .offState
                a.setValue(field.checked ? "/\(on)" : "/Off", forAnnotationKey: .appearanceState)
            case .dropdown, .list:
                a.widgetFieldType = .choice
                a.fieldName = field.name
                a.choices = field.options
                a.isListChoice = field.kind == .list
                a.font = .init(name: "Helvetica", size: 12)
                a.widgetStringValue = field.options.contains(field.value) ? field.value : (field.options.first ?? "")
            }
            return a
        }
    }

    // MARK: Forms

    /// Fillable fields in reading order: page by page, top to bottom, then left to right (as displayed).
    static func formFields(_ doc: PDFDocument) -> [PDFFormField] {
        var out: [PDFFormField] = []
        for p in 0..<doc.pageCount {
            guard let page = doc.page(at: p) else { continue }
            let toVisual = PDFGeometry.visualToPage(page.bounds(for: .cropBox), rotation: page.rotation).inverted()
            var here: [(field: PDFFormField, at: CGRect)] = []
            for (i, a) in page.annotations.enumerated() where a.type == "Widget" {
                let kind: PDFFormField.Kind
                switch a.widgetFieldType {
                case .text: kind = .text(multiline: a.isMultiline)
                case .button:
                    if a.widgetControlType == .checkBoxControl { kind = .checkbox }
                    else if a.widgetControlType == .radioButtonControl { kind = .radio }
                    else { continue }
                case .choice: kind = .choice(options: a.choices ?? [], isList: a.isListChoice)
                default: continue
                }
                here.append((PDFFormField(key: PDFAnnotationKey(page: p, index: i), name: a.fieldName ?? "Field \(i + 1)", kind: kind,
                                          rect: a.bounds, text: a.widgetStringValue ?? "",
                                          checked: a.buttonWidgetState == .onState, readOnly: a.isReadOnly),
                             a.bounds.applying(toVisual)))
            }
            // Rows are 8 pt bands so that fields on one line read left to right.
            here.sort { a, b in
                let ra = (a.at.midY / 8).rounded(), rb = (b.at.midY / 8).rounded()
                return ra == rb ? a.at.minX < b.at.minX : ra > rb
            }
            out += here.map(\.field)
        }
        return out
    }

    static func setValue(_ value: PDFFieldValue, on a: PDFAnnotation) {
        switch value {
        case .text(let s): a.widgetStringValue = s
        case .checked(let on):
            let state = a.buttonWidgetStateString
            a.buttonWidgetState = on ? .onState : .offState
            if a.widgetControlType == .radioButtonControl {
                a.setValue(on ? "/\(state.isEmpty ? "Yes" : state)" : "/Off", forAnnotationKey: .appearanceState)
            }
        }
    }

    /// Apply form values to a page's annotations, switching buttons off before switching any on.
    static func setValues(_ values: [(PDFAnnotation, PDFFieldValue)]) {
        for (a, v) in values where v != .checked(true) { setValue(v, on: a) }
        for (a, v) in values where v == .checked(true) { setValue(v, on: a) }
    }

    // MARK: Export

    /// Save a copy of `url` with the plan applied.
    static func export(_ url: URL, _ plan: PDFEditPlan, ctx: PDFJobContext? = nil) throws -> URL {
        guard !plan.isEmpty || plan.flatten else { throw PDFError.invalid("Nothing has been changed yet.") }
        let delegate = PDFOverlayDelegate()
        let doc = try PDFLoader.open(url, for: .modify, delegate: delegate)
        let count = doc.pageCount
        guard plan.items.allSatisfy({ (0..<count).contains($0.page) }) else { throw PDFError.invalid("An edit points past the last page.") }
        // Form values go in first, across all pages, so that radio groups spanning pages settle correctly.
        var changes: [(PDFAnnotation, PDFFieldValue)] = []
        for (key, value) in plan.values.sorted(by: { ($0.key.page, $0.key.index) < ($1.key.page, $1.key.index) }) {
            if let existing = doc.page(at: key.page)?.annotations, existing.indices.contains(key.index) {
                changes.append((existing[key.index], value))
            }
        }
        setValues(changes)
        var pages: [PDFOverlayPage] = []
        for p in 0..<count {
            try ctx?.check()
            guard let page = doc.page(at: p) as? PDFOverlayPage else { throw PDFError.writeFailed("page \(p + 1) couldn't be prepared.") }
            pages.append(page)
            let existing = page.annotations
            for key in plan.removed where key.page == p && existing.indices.contains(key.index) {
                page.removeAnnotation(existing[key.index])
            }
            let items = plan.items.filter { $0.page == p }
            for item in items { page.addAnnotation(annotation(for: item, rotation: page.rotation)) }

            let outlines: [(CGRect, Bool)] = plan.fieldOutlines ? items.compactMap { item in
                guard case .field(let f) = item.content else { return nil }
                return (item.rect, f.kind == .radio)
            } : []
            var flat: [PDFAnnotation] = []
            if plan.flatten {
                flat = page.annotations.filter { $0.type != "Link" && $0.type != "Popup" }
                flat.forEach(page.removeAnnotation)
            }
            if !outlines.isEmpty || !flat.isEmpty {
                page.pageOverlay = { c in
                    c.saveGState()
                    c.setStrokeColor(CGColor(gray: 0.45, alpha: 1))
                    c.setLineWidth(0.75)
                    for (rect, round) in outlines {
                        if round { c.strokeEllipse(in: rect.insetBy(dx: 0.4, dy: 0.4)) }
                        else { c.stroke(rect.insetBy(dx: 0.4, dy: 0.4)) }
                    }
                    c.restoreGState()
                    for a in flat where a.shouldDisplay {
                        c.saveGState()
                        a.draw(with: .mediaBox, in: c)
                        c.restoreGState()
                    }
                }
            }
            ctx?.progress(p + 1, of: count + 1)
        }
        return try withExtendedLifetime((delegate, pages)) {
            try PDFEngineCore.save(doc, beside: url, suffix: plan.suffix, ctx: ctx)
        }
    }

    // MARK: Field detection

    /// Best-effort proposals for fields on a flat form: writing lines and underscores become text fields, small empty
    /// squares and "[ ]" become checkboxes, larger empty boxes become text fields. Nothing is added without review.
    static func detectFields(_ url: URL, page index: Int) throws -> [PDFEditItem] {
        let doc = try PDFLoader.open(url, for: .modify)
        guard let page = doc.page(at: index) else { return [] }
        let widgets = page.annotations.filter { $0.type == "Widget" }.map(\.bounds)
        page.displaysAnnotations = false
        let size = PDFGeometry.visualSize(page.bounds(for: .cropBox).size, rotation: page.rotation)
        guard let image = PDFRender.image(page, dpi: 144) else { return [] }

        let contours = VNDetectContoursRequest()
        contours.detectsDarkOnLight = true
        contours.maximumImageDimension = max(image.width, image.height)
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([contours, text])

        func visual(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX * size.width, y: r.minY * size.height, width: r.width * size.width, height: r.height * size.height)
        }
        var found: [(CGRect, PDFFieldKind)] = []
        func propose(_ r: CGRect, _ kind: PDFFieldKind) {
            let clash = found.contains { other in
                let i = other.0.intersection(r)
                return !i.isNull && i.width * i.height > 0.3 * min(other.0.width * other.0.height, r.width * r.height)
            }
            if !clash { found.append((r, kind)) }
        }
        if let observation = contours.results?.first {
            for k in 0..<observation.topLevelContourCount {
                let contour = observation.topLevelContours[k]
                let r = visual(contour.normalizedPath.boundingBox)
                if r.height <= 2.5, r.width >= 40, r.width < size.width * 0.9 {
                    propose(CGRect(x: r.minX, y: r.maxY + 0.5, width: r.width, height: 16), .text)
                    continue
                }
                // A box: hollow, with about four corners.
                guard contour.childContourCount >= 1, let polygon = try? contour.polygonApproximation(epsilon: 0.002),
                      polygon.pointCount <= 6 else { continue }
                // Letters such as "D" or "O" are hollow too: a real box reaches into all four corners.
                let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                               CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
                let points = polygon.normalizedPoints.map { CGPoint(x: CGFloat($0.x) * size.width, y: CGFloat($0.y) * size.height) }
                let reach = max(1.5, 0.12 * min(r.width, r.height))
                guard corners.allSatisfy({ c in points.contains { hypot($0.x - c.x, $0.y - c.y) <= reach } }) else { continue }
                if (9.5...26).contains(r.width), (9.5...26).contains(r.height), (0.8...1.25).contains(r.width / r.height) {
                    propose(r.insetBy(dx: 1, dy: 1), .checkbox)
                } else if r.width >= 40, r.width < size.width * 0.9, (12...60).contains(r.height) {
                    propose(r.insetBy(dx: 2, dy: 2), .text)
                }
            }
        }
        let patterns: [(String, PDFFieldKind)] = [("_{4,}", .text), ("\\[\\s?\\]", .checkbox), ("☐", .checkbox)]
        for observation in text.results ?? [] {
            guard let best = observation.topCandidates(1).first else { continue }
            for (pattern, kind) in patterns {
                var from = best.string.startIndex
                while let range = best.string.range(of: pattern, options: .regularExpression, range: from..<best.string.endIndex) {
                    if let box = try? best.boundingBox(for: range) {
                        var r = visual(box.boundingBox)
                        if kind == .checkbox {
                            let side = max(9, min(r.height, 18))
                            r = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
                        } else {
                            r.size.height = max(14, r.height)
                        }
                        propose(r, kind)
                    }
                    from = range.upperBound
                }
            }
        }
        let toPage = PDFGeometry.visualToPage(page.bounds(for: .cropBox), rotation: page.rotation)
        let ordered = found.sorted { a, b in
            abs(a.0.midY - b.0.midY) < 8 ? a.0.minX < b.0.minX : a.0.midY > b.0.midY
        }
        var n = 0
        return ordered.compactMap { r, kind in
            let rect = r.applying(toPage)
            guard !widgets.contains(where: { $0.intersects(rect) }) else { return nil }
            n += 1
            return PDFEditItem(page: index, rect: rect,
                               content: .field(PDFNewField(kind: kind, name: "\(kind.rawValue)-p\(index + 1)-\(n)")))
        }
    }
}

// MARK: - Signatures

/// Preparing signature images: transparent background, trimmed, drawn smoothly.
enum PDFSignatureImage {
    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Paper becomes transparent: Core Image maps light colours to zero alpha, with a soft edge.
    static func removingWhite(_ image: CGImage) -> CGImage? {
        let n = 32
        var cube = [Float](repeating: 0, count: n * n * n * 4)
        var i = 0
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let (fr, fg, fb) = (Float(r) / Float(n - 1), Float(g) / Float(n - 1), Float(b) / Float(n - 1))
                    let light = 0.2126 * fr + 0.7152 * fg + 0.0722 * fb
                    let alpha = max(0, min(1, (0.82 - light) / 0.22))
                    cube[i] = fr * alpha; cube[i + 1] = fg * alpha; cube[i + 2] = fb * alpha; cube[i + 3] = alpha
                    i += 4
                }
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let filter = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
            kCIInputImageKey: CIImage(cgImage: image), "inputCubeDimension": n, "inputCubeData": data, "inputColorSpace": space,
        ]), let out = filter.outputImage else { return nil }
        return CIContext().createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: space)
    }

    /// Crop to the pixels that aren't transparent. Nil when there are none.
    static func trimmed(_ image: CGImage, padding: Int = 4) -> CGImage? {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where px[(y * w + x) * 4 + 3] > 24 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        let x0 = max(0, minX - padding), y0 = max(0, minY - padding)
        return image.cropping(to: CGRect(x: x0, y: y0, width: min(w, maxX + padding + 1) - x0, height: min(h, maxY + padding + 1) - y0))
    }

    /// A trackpad stroke as a smooth curve through the midpoints of its samples.
    static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count < 3 {
            path.addLine(to: points.count == 2 ? points[1] : CGPoint(x: first.x + 0.1, y: first.y))
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    /// Strokes drawn on a pad of `canvas` points (origin bottom-left) → a trimmed transparent image.
    static func render(_ strokes: [[CGPoint]], canvas: CGSize, color: CGColor = CGColor(srgbRed: 0.05, green: 0.08, blue: 0.2, alpha: 1),
                       width: CGFloat = 2.4, scale: CGFloat = 3) -> CGImage? {
        let w = Int(canvas.width * scale), h = Int(canvas.height * scale)
        guard w > 0, h > 0, strokes.contains(where: { !$0.isEmpty }),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: scale, y: scale)
        c.setStrokeColor(color)
        c.setLineWidth(width)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        for s in strokes where !s.isEmpty { c.addPath(smoothPath(s)); c.strokePath() }
        return c.makeImage().flatMap { trimmed($0) }
    }
}

/// Reusable signatures, saved as private PNG files on this Mac.
struct PDFSignatureStore {
    let dir: URL

    static var standard: PDFSignatureStore { PDFSignatureStore(dir: Paths.dir.appendingPathComponent("signatures", isDirectory: true)) }

    /// Newest first.
    func list() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "png" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    @discardableResult
    func save(_ image: CGImage) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = PDFSignatureImage.png(image) else { throw PDFError.writeFailed("the signature couldn't be encoded.") }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let url = dir.appendingPathComponent("signature-\(stamp)-\(UUID().uuidString.prefix(4)).png")
        FS.writePrivate(data, to: url)
        guard FS.exists(url.path) else { throw PDFError.writeFailed("the signature couldn't be saved.") }
        return url
    }

    /// Import a picture of a signature: the paper is removed and the ink trimmed.
    @discardableResult
    func importImage(_ url: URL) throws -> URL {
        guard let loaded = try PDFRender.loadImages(url).first else { throw PDFError.unreadable(url.lastPathComponent) }
        return try importImage(loaded.image, name: url.lastPathComponent)
    }

    @discardableResult
    func importImage(_ image: CGImage, name: String) throws -> URL {
        guard let clear = PDFSignatureImage.removingWhite(image), let ink = PDFSignatureImage.trimmed(clear) else {
            throw PDFError.invalid("No signature was found in “\(name)”. Use dark ink on light paper.")
        }
        return try save(ink)
    }

    func delete(_ url: URL) {
        guard url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
