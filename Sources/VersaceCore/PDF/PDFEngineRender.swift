import AppKit
import CoreText
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

// MARK: - Stamping

/// A page that draws extra content on top of itself. When the document is saved, PDFKit records this drawing into
/// the page: the original content stays vector, added text stays selectable, and annotations and links survive.
/// The overlay targets the context PDFKit uses while saving: the page's unrotated space with the media box moved to
/// (0, 0), which is also how PDFKit rewrites such a page (content and annotations included).
final class PDFOverlayPage: PDFPage {
    /// Draws in "visual" coordinates: origin at the bottom-left of the page as displayed.
    var overlay: ((CGContext, CGSize) -> Void)?
    /// Draws in page coordinates (used to flatten annotations).
    var pageOverlay: ((CGContext) -> Void)?

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
        let media = bounds(for: .mediaBox)
        if let pageOverlay {
            context.saveGState()
            context.translateBy(x: -media.minX, y: -media.minY)
            pageOverlay(context)
            context.restoreGState()
        }
        guard let overlay else { return }
        let crop = bounds(for: .cropBox).offsetBy(dx: -media.minX, dy: -media.minY)
        context.saveGState()
        context.concatenate(PDFGeometry.visualToPage(crop, rotation: rotation))
        overlay(context, PDFGeometry.visualSize(crop.size, rotation: rotation))
        context.restoreGState()
    }
}

final class PDFOverlayDelegate: NSObject, PDFDocumentDelegate {
    func classForPage() -> AnyClass { PDFOverlayPage.self }
}

enum PDFText {
    static func line(_ text: String, font: PDFFontChoice, size: Double, color: CGColor) -> (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat) {
        let ct = CTFontCreateWithName(font.rawValue as CFString, CGFloat(size), nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): ct,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return (line, width, ascent, descent)
    }
}

// MARK: - Rendering & images

enum PDFRender {
    static let maxPixelSide = 14_000
    static let maxPixels = 80_000_000

    /// A page as it looks on screen (crop box, rotation, annotations) on white, at `dpi`.
    static func image(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
        let size = PDFGeometry.visualSize(page.bounds(for: .cropBox).size, rotation: page.rotation)
        guard size.width > 0, size.height > 0 else { return nil }
        var scale = dpi / 72
        scale = min(scale, CGFloat(maxPixelSide) / max(size.width, size.height))
        scale = min(scale, (CGFloat(maxPixels) / (size.width * size.height)).squareRoot())
        let w = max(1, Int((size.width * scale).rounded())), h = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(w) / size.width, y: CGFloat(h) / size.height)
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    static func jpegData(_ image: CGImage, quality: Double, dpi: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let dpi { props[kCGImagePropertyDPIWidth] = dpi; props[kCGImagePropertyDPIHeight] = dpi }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// An image whose JPEG bytes are copied into a PDF as they are, instead of being re-encoded losslessly.
    static func embeddedJPEG(_ data: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    struct LoadedImage {
        let image: CGImage
        /// Natural size in points, from the file's resolution (72 dpi when it has none).
        let points: CGSize
    }

    /// Every page of an image file (several for multi-page TIFF), upright, ready to draw into a PDF.
    static func loadImages(_ url: URL) throws -> [LoadedImage] {
        let name = url.lastPathComponent
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String? else { throw PDFError.unreadable(name) }
        let frames = type == UTType.tiff.identifier ? CGImageSourceGetCount(source) : min(1, CGImageSourceGetCount(source))
        let first = type == UTType.tiff.identifier ? 0 : CGImageSourceGetPrimaryImageIndex(source)
        guard frames > 0 else { throw PDFError.unreadable(name) }
        return try (first..<(first + frames)).map { i in
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                  let pw = props[kCGImagePropertyPixelWidth] as? Int, let ph = props[kCGImagePropertyPixelHeight] as? Int
            else { throw PDFError.unreadable(name) }
            let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
            var dpiX = (props[kCGImagePropertyDPIWidth] as? Double) ?? 72
            var dpiY = (props[kCGImagePropertyDPIHeight] as? Double) ?? 72
            if dpiX < 1 { dpiX = 72 }
            if dpiY < 1 { dpiY = 72 }
            let turned = orientation >= 5
            let points = CGSize(width: Double(turned ? ph : pw) * 72 / (turned ? dpiY : dpiX),
                                height: Double(turned ? pw : ph) * 72 / (turned ? dpiX : dpiY))
            let isJPEG = type == UTType.jpeg.identifier
            if isJPEG && orientation == 1, let img = embeddedJPEG(data) { return LoadedImage(image: img, points: points) }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(pw, ph),
            ]
            guard var img = CGImageSourceCreateThumbnailAtIndex(source, i, options as CFDictionary) else {
                throw PDFError.unreadable(name)
            }
            // Photos stay compressed in the PDF; screenshots and scans stay lossless.
            let lossy = isJPEG || type == UTType.heic.identifier || type == UTType.heif.identifier
            if lossy, let jpg = jpegData(img, quality: 0.92), let embedded = embeddedJPEG(jpg) { img = embedded }
            return LoadedImage(image: img, points: points)
        }
    }
}

// MARK: - Tools

/// Watermark, Page Numbers, PDF ↔ JPG and Compress.
enum PDFEngineRender {
    /// Save a copy of `url` with `overlay(index)` drawn on each page that returns one.
    static func stamp(_ url: URL, suffix: String, ctx: PDFJobContext? = nil,
                      overlay: (_ pageCount: Int) throws -> (Int) -> ((CGContext, CGSize) -> Void)?) throws -> URL {
        let delegate = PDFOverlayDelegate()
        let doc = try PDFLoader.open(url, for: .modify, delegate: delegate)
        let make = try overlay(doc.pageCount)
        var pages: [PDFOverlayPage] = []                        // held until the document is written
        for i in 0..<doc.pageCount {
            try ctx?.check()
            guard let page = doc.page(at: i) as? PDFOverlayPage else { throw PDFError.writeFailed("page \(i + 1) couldn't be prepared.") }
            page.overlay = make(i)
            pages.append(page)
        }
        return try withExtendedLifetime((delegate, pages)) {
            try PDFEngineCore.save(doc, beside: url, suffix: suffix, ctx: ctx)
        }
    }

    // MARK: Watermark

    typealias PageOverlays = (Int) -> ((CGContext, CGSize) -> Void)?

    static func watermark(_ url: URL, _ o: PDFWatermarkOptions, ctx: PDFJobContext? = nil) throws -> URL {
        try stamp(url, suffix: "-watermarked", ctx: ctx, overlay: watermarkOverlays(o))
    }

    static func watermarkOverlays(_ o: PDFWatermarkOptions) throws -> (Int) throws -> PageOverlays {
        let image: CGImage?
        if let u = o.imageURL {
            image = try PDFRender.loadImages(u).first?.image
        } else {
            image = nil
            if o.text.trimmingCharacters(in: .whitespaces).isEmpty { throw PDFError.invalid("Enter the watermark text.") }
        }
        return { count in
            let pages = Set(try o.scope.indices(pageCount: count))
            return { index in
                guard pages.contains(index) else { return nil }
                return { c, size in drawWatermark(c, page: size, o, image: image) }
            }
        }
    }

    private static func drawWatermark(_ c: CGContext, page: CGSize, _ o: PDFWatermarkOptions, image: CGImage?) {
        let content: CGSize
        let paint: () -> Void
        if let image {
            let w = max(1, page.width * CGFloat(o.imageScale))
            let h = w * CGFloat(image.height) / CGFloat(max(1, image.width))
            content = CGSize(width: w, height: h)
            paint = { c.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h)) }
        } else {
            let t = PDFText.line(o.text, font: o.font, size: o.fontSize, color: o.color.cgColor)
            content = CGSize(width: t.width, height: t.ascent + t.descent)
            paint = {
                c.textMatrix = .identity
                c.textPosition = CGPoint(x: -t.width / 2, y: -(t.ascent - t.descent) / 2)
                CTLineDraw(t.line, c)
            }
        }
        let radians = CGFloat(o.angle) * .pi / 180
        let rotated = CGRect(origin: .zero, size: content).applying(CGAffineTransform(rotationAngle: radians)).size
        c.setAlpha(CGFloat(max(0, min(1, o.opacity))))
        func put(_ p: CGPoint) {
            c.saveGState()
            c.translateBy(x: p.x, y: p.y)
            c.rotate(by: radians)
            paint()
            c.restoreGState()
        }
        if o.tiled {
            let stepX = max(40, rotated.width + 48), stepY = max(40, rotated.height + 48)
            var y = stepY / 2, row = 0
            while y - rotated.height / 2 < page.height {
                var x = row % 2 == 0 ? stepX / 2 : 0
                while x - rotated.width / 2 < page.width {
                    put(CGPoint(x: x, y: y))
                    x += stepX
                }
                y += stepY
                row += 1
            }
        } else {
            put(o.anchor.center(for: rotated, in: page, margin: CGFloat(o.margin)))
        }
    }

    // MARK: Page numbers

    static func pageNumbers(_ url: URL, _ o: PDFPageNumberOptions, ctx: PDFJobContext? = nil) throws -> URL {
        try stamp(url, suffix: "-numbered", ctx: ctx, overlay: pageNumberOverlays(o))
    }

    static func pageNumberOverlays(_ o: PDFPageNumberOptions) -> (Int) throws -> PageOverlays {
        { count in
            let labels = o.labels(pageCount: count)
            guard !labels.isEmpty else { throw PDFError.invalid("There are no pages to number.") }
            return { index in
                guard let label = labels[index] else { return nil }
                return { c, size in
                    let t = PDFText.line(label, font: o.font, size: o.fontSize, color: o.color.cgColor)
                    let box = CGSize(width: t.width, height: t.ascent + t.descent)
                    let centre = o.position.anchor.center(for: box, in: size, margin: CGFloat(o.margin))
                    c.textMatrix = .identity
                    c.textPosition = CGPoint(x: centre.x - box.width / 2, y: centre.y - box.height / 2 + t.descent)
                    CTLineDraw(t.line, c)
                }
            }
        }
    }

    // MARK: Preview

    /// A page as it would look after stamping (for the Studio's live preview). Nothing is written.
    static func preview(_ url: URL, page index: Int, watermark: PDFWatermarkOptions?,
                        numbers: PDFPageNumberOptions?) -> (image: CGImage?, pageCount: Int) {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else { return (nil, 0) }
        let i = min(max(0, index), doc.pageCount - 1)
        guard let page = doc.page(at: i), let base = PDFRender.image(page, dpi: 110) else { return (nil, doc.pageCount) }
        var overlays: PageOverlays?
        if let watermark { overlays = try? watermarkOverlays(watermark)(doc.pageCount) }
        if let numbers { overlays = try? pageNumberOverlays(numbers)(doc.pageCount) }
        guard let overlay = overlays?(i),
              let c = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return (base, doc.pageCount) }
        c.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let size = PDFGeometry.visualSize(page.bounds(for: .cropBox).size, rotation: page.rotation)
        c.scaleBy(x: CGFloat(base.width) / size.width, y: CGFloat(base.height) / size.height)
        overlay(c, size)
        return (c.makeImage(), doc.pageCount)
    }

    // MARK: PDF → JPG

    /// One page → a single JPG; several → a folder. Returns that file or folder.
    static func pdfToJPG(_ url: URL, _ o: PDFJPGOptions, ctx: PDFJobContext? = nil) throws -> URL {
        let doc = try PDFLoader.open(url, for: .copy)
        let indices = try o.scope.indices(pageCount: doc.pageCount)
        let scratch = try PDFScratch()
        let stem = url.deletingPathExtension().lastPathComponent
        let width = max(3, String(doc.pageCount).count)
        func export(_ i: Int, to dest: URL) throws {
            try autoreleasepool {
                guard let page = doc.page(at: i), let img = PDFRender.image(page, dpi: CGFloat(o.dpi)),
                      let data = PDFRender.jpegData(img, quality: o.quality, dpi: Double(o.dpi)) else {
                    throw PDFError.writeFailed("page \(i + 1) couldn't be rendered.")
                }
                do { try data.write(to: dest, options: .withoutOverwriting) }
                catch { throw PDFError.writeFailed(error.localizedDescription) }
            }
        }
        if indices.count == 1 {
            let tmp = scratch.file("jpg")
            try export(indices[0], to: tmp)
            try ctx?.check()
            return try PDFOutputPath.place(tmp, beside: url, suffix: "-p\(indices[0] + 1)", ext: "jpg")
        }
        let folder = scratch.dir.appendingPathComponent("pages", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (n, i) in indices.enumerated() {
            try ctx?.check()
            try export(i, to: folder.appendingPathComponent("\(stem)-p\(String(format: "%0\(width)d", i + 1)).jpg"))
            ctx?.progress(n + 1, of: indices.count)
        }
        return try PDFOutputPath.place(folder, beside: url, suffix: "-pages", ext: nil)
    }

    // MARK: JPG → PDF

    static func imagesToPDF(_ urls: [URL], _ o: PDFImagesOptions, ctx: PDFJobContext? = nil) throws -> URL {
        guard let first = urls.first else { throw PDFError.invalid("Pick at least one image.") }
        let scratch = try PDFScratch()
        let tmp = scratch.file("pdf")
        guard let pdf = CGContext(tmp as CFURL, mediaBox: nil, nil) else { throw PDFError.writeFailed("no PDF context.") }
        let margin = CGFloat(max(0, o.margin))
        for (n, url) in urls.enumerated() {
            try ctx?.check()
            try autoreleasepool {
                for loaded in try PDFRender.loadImages(url) {
                    let (page, frame) = try layout(loaded.points, o.pageSize, o.orientation, margin: margin)
                    var box = CGRect(origin: .zero, size: page)
                    let info = [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)]
                    pdf.beginPDFPage(info as CFDictionary)
                    pdf.interpolationQuality = .high
                    pdf.draw(loaded.image, in: frame)
                    pdf.endPDFPage()
                }
            }
            ctx?.progress(n + 1, of: urls.count)
        }
        pdf.closePDF()
        try ctx?.check()
        return try PDFOutputPath.place(tmp, beside: first, suffix: urls.count > 1 ? "-combined" : "")
    }

    /// Page size and image frame for one picture.
    static func layout(_ image: CGSize, _ size: PDFPageSizeChoice, _ orientation: PDFOrientationChoice,
                       margin: CGFloat) throws -> (page: CGSize, image: CGRect) {
        let limit: CGFloat = 14_400                          // largest page the PDF format allows
        guard image.width > 0, image.height > 0 else { throw PDFError.invalid("An image has no size.") }
        guard var page = size.points else {
            let k = min(1, (limit - 2 * margin) / max(image.width, image.height))
            let fitted = CGSize(width: image.width * k, height: image.height * k)
            return (CGSize(width: fitted.width + 2 * margin, height: fitted.height + 2 * margin),
                    CGRect(origin: CGPoint(x: margin, y: margin), size: fitted))
        }
        let landscape = orientation == .landscape || (orientation == .auto && image.width > image.height)
        if landscape { page = CGSize(width: page.height, height: page.width) }
        let room = CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin)
        guard room.width >= 18, room.height >= 18 else { throw PDFError.invalid("The margins are larger than the page.") }
        let k = min(room.width / image.width, room.height / image.height)
        let fitted = CGSize(width: image.width * k, height: image.height * k)
        return (page, CGRect(x: (page.width - fitted.width) / 2, y: (page.height - fitted.height) / 2,
                             width: fitted.width, height: fitted.height))
    }

    // MARK: Compress

    /// A compressed copy must be at least this much smaller to be worth keeping.
    static let worthwhileRatio = 0.98

    static func quartzFilter(_ preset: PDFCompressPreset) -> QuartzFilter? {
        QuartzFilter(properties: [
            "Domains": ["Applications": true, "Printing": true],
            "FilterData": ["ColorSettings": ["ImageSettings": [
                "Compression Quality": preset.jpegQuality,
                "ImageCompression": "ImageJPEGCompress",
                "ImageScaleSettings": ["ImageResolution": preset.dpi, "ImageScaleInterpolate": true],
            ] as [String: Any]]],
            "FilterType": 1,
            "Name": "Versace \(preset.title)",
        ])
    }

    /// Returns nil (and writes nothing) when no method makes the file meaningfully smaller.
    static func compress(_ url: URL, _ preset: PDFCompressPreset, ctx: PDFJobContext? = nil) throws -> URL? {
        let original = try fileSize(url)
        let scratch = try PDFScratch()
        var candidates: [URL] = []

        // 1. Quartz filter: shrinks embedded images, keeps text and drawings as vectors.
        if let filter = quartzFilter(preset) {
            let doc = try PDFLoader.open(url, for: .modify)
            let out = scratch.file("pdf")
            if doc.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]) { candidates.append(out) }
        }
        try ctx?.check()
        ctx?.progress(1, of: 3)

        // 2. Scans only (no text, links or form fields to lose): redraw each page as one JPEG.
        let probe = try PDFLoader.open(url, for: .modify)
        let flat = (0..<probe.pageCount).allSatisfy { i in
            guard let p = probe.page(at: i) else { return false }
            return p.annotations.isEmpty && (p.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if flat, !probe.isEncrypted {
            let out = scratch.file("pdf")
            if try rasterize(probe, to: out, preset, ctx: ctx) { candidates.append(out) }
        }
        try ctx?.check()
        ctx?.progress(2, of: 3)

        let reference = try PDFLoader.open(url, for: .modify)
        let best = try candidates.map { ($0, try fileSize($0)) }
            .filter { Double($0.1) < Double(original) * worthwhileRatio }
            .sorted { $0.1 < $1.1 }
            .first { looksSame(reference, $0.0) }                // never keep a result that renders differently
        guard let best else { return nil }
        try ctx?.check()
        return try PDFOutputPath.place(best.0, beside: url, suffix: "-compressed")
    }

    static func fileSize(_ url: URL) throws -> Int {
        guard let n = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else {
            throw PDFError.unreadable(url.lastPathComponent)
        }
        return n
    }

    private static func rasterize(_ doc: PDFDocument, to url: URL, _ preset: PDFCompressPreset, ctx: PDFJobContext?) throws -> Bool {
        guard let pdf = CGContext(url as CFURL, mediaBox: nil, nil) else { return false }
        for i in 0..<doc.pageCount {
            try ctx?.check()
            let ok: Bool = autoreleasepool {
                guard let page = doc.page(at: i), let img = PDFRender.image(page, dpi: CGFloat(preset.dpi)),
                      let jpg = PDFRender.jpegData(img, quality: preset.jpegQuality), let embedded = PDFRender.embeddedJPEG(jpg)
                else { return false }
                var box = CGRect(origin: .zero, size: PDFGeometry.visualSize(page.bounds(for: .cropBox).size, rotation: page.rotation))
                let info = [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)]
                pdf.beginPDFPage(info as CFDictionary)
                pdf.draw(embedded, in: box)
                pdf.endPDFPage()
                return true
            }
            if !ok { return false }
        }
        pdf.closePDF()
        return true
    }

    /// Compare small grayscale renderings of a sample of pages (guards against filter glitches such as blanked images).
    static func looksSame(_ original: PDFDocument, _ candidate: URL, tolerance: Double = 14) -> Bool {
        guard let other = PDFDocument(url: candidate), other.pageCount == original.pageCount else { return false }
        let n = original.pageCount
        let sample = n <= 6 ? Array(0..<n) : (0..<6).map { $0 * (n - 1) / 5 }
        return sample.allSatisfy { i in
            guard let a = original.page(at: i), let b = other.page(at: i), let d = PDFImageDiff.meanDifference(a, b) else { return false }
            return d <= tolerance
        }
    }
}

enum PDFImageDiff {
    static func gray(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var px = [UInt8](repeating: 255, count: width * height)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let c = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? px : nil
    }

    /// Mean absolute difference (0…255) between two pages rendered small.
    static func meanDifference(_ a: PDFPage, _ b: PDFPage) -> Double? {
        autoreleasepool {
            guard let ia = PDFRender.image(a, dpi: 36), let ib = PDFRender.image(b, dpi: 36) else { return nil }
            guard abs(ia.width - ib.width) <= 2, abs(ia.height - ib.height) <= 2,
                  let ga = gray(ia, width: ia.width, height: ia.height), let gb = gray(ib, width: ia.width, height: ia.height)
            else { return nil }
            var total = 0
            for i in ga.indices { total += abs(Int(ga[i]) - Int(gb[i])) }
            return Double(total) / Double(max(1, ga.count))
        }
    }
}
