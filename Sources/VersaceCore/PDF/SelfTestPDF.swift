import AppKit
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// PDF Tools tests. Every fixture is generated here, in a temporary folder; results are checked by re-reading the files.
extension SelfTest {
    static let pdfTests: [(String, () -> Void)] = [
        ("testPDFOutputNamingNeverOverwrites", testPDFOutputNaming),
        ("testPDFPageRangesScopesAndSuggestions", testPDFRanges),
        ("testPDFMergeOrderCountLinksAndBookmarks", testPDFMerge),
        ("testPDFSplitRangesAndChunks", testPDFSplit),
        ("testPDFOrganizePages", testPDFOrganize),
        ("testPDFRotateAndCropBounds", testPDFRotateCrop),
        ("testPDFWatermarkAndPageNumbers", testPDFStamps),
        ("testPDFProtectUnlockRoundTrip", testPDFProtectUnlock),
        ("testPDFImagesToPDFToJPGRoundTrip", testPDFImages),
        ("testPDFCompressShrinksImagesAndKeepsText", testPDFCompress),
        ("testPDFBatchCancelAndInputsUntouched", testPDFRunner),
        ("testPDFStoreSavesAndAddsToShelf", testPDFStoreShelf),
        ("testPDFShelfActionsAndToolModel", testPDFShelfActions),
        ("testPDFPanelDropRouting", testPDFPanelDrops),
    ] + pdfStudioTests + pdfMacTests + pdfSidecarTests

    // MARK: Fixtures

    static func pdfTempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("versace-pdftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u.resolvingSymlinksInPath()
    }

    static func withPDFTemp(_ body: (URL) throws -> Void, line: Int = #line) {
        let dir = pdfTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try body(dir) } catch { check(false, "unexpected error: \(error)", line: line) }
    }

    static func drawText(_ c: CGContext, _ text: String, at p: CGPoint, size: CGFloat = 18) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont(name: "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size),
        ]))
        c.textMatrix = .identity
        c.textPosition = p
        CTLineDraw(line, c)
    }

    /// A PDF with one page per label. `draw` can add to a page.
    @discardableResult
    static func makePDF(_ dir: URL, _ name: String, _ labels: [String], box: CGRect = CGRect(x: 0, y: 0, width: 300, height: 400),
                        draw: ((CGContext, Int) -> Void)? = nil) -> URL {
        let url = dir.appendingPathComponent(name)
        var media = box
        guard let c = CGContext(url as CFURL, mediaBox: &media, nil) else { return url }
        for (i, label) in labels.enumerated() {
            c.beginPDFPage(nil)
            if !label.isEmpty { drawText(c, label, at: CGPoint(x: box.minX + 40, y: box.midY)) }
            draw?(c, i)
            c.endPDFPage()
        }
        c.closePDF()
        return url
    }

    /// Each page's text, whitespace trimmed.
    static func pageTexts(_ url: URL) -> [String] {
        guard let d = PDFDocument(url: url) else { return [] }
        return (0..<d.pageCount).map { (d.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func withPDF<T>(_ url: URL, _ body: (PDFDocument) -> T) -> T? {
        guard let d = PDFDocument(url: url) else { return nil }
        return withExtendedLifetime(d) { body(d) }
    }

    /// Dark pixels inside `region` (unit coordinates, origin bottom-left) of the page as displayed.
    static func darkPixels(_ url: URL, page: Int, region: CGRect) -> Int {
        guard let d = PDFDocument(url: url), let p = d.page(at: page), let img = PDFRender.image(p, dpi: 72),
              let gray = PDFImageDiff.gray(img, width: img.width, height: img.height) else { return -1 }
        var n = 0
        for row in 0..<img.height {
            let y = 1 - (Double(row) + 0.5) / Double(img.height)          // row 0 is the top
            guard y >= region.minY, y <= region.maxY else { continue }
            for col in 0..<img.width {
                let x = (Double(col) + 0.5) / Double(img.width)
                if x >= region.minX, x <= region.maxX, gray[row * img.width + col] < 160 { n += 1 }
            }
        }
        return n
    }

    static func rgb(_ image: CGImage, x: Double, y: Double) -> (Int, Int, Int) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let i = (min(h - 1, Int(y * Double(h))) * w + min(w - 1, Int(x * Double(w)))) * 4      // y from the top
        return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
    }

    static func isReddish(_ c: (Int, Int, Int)) -> Bool { c.0 > 180 && c.1 < 90 && c.2 < 90 }
    static func isBluish(_ c: (Int, Int, Int)) -> Bool { c.2 > 180 && c.0 < 90 && c.1 < 90 }

    /// Left half red, right half blue.
    static func twoToneImage(_ w: Int, _ h: Int) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); c.fill(CGRect(x: w / 2, y: 0, width: w - w / 2, height: h))
        return c.makeImage()!
    }

    /// A smooth gradient with seeded noise: compresses badly without loss, well with JPEG.
    static func noiseImage(_ w: Int, _ h: Int) -> CGImage {
        var seed: UInt64 = 0x5EED
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n = Int(seed >> 59)
                let i = (y * w + x) * 4
                px[i] = UInt8(min(255, x * 220 / w + n))
                px[i + 1] = UInt8(min(255, y * 220 / h + n))
                px[i + 2] = UInt8(110 + n)
            }
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    @discardableResult
    static func writeImage(_ images: [CGImage], _ url: URL, _ type: UTType, orientation: Int? = nil) -> Bool {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, images.count, nil) else { return false }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95,
                                      kCGImagePropertyDPIWidth: 72, kCGImagePropertyDPIHeight: 72]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        for i in images { CGImageDestinationAddImage(d, i, props as CFDictionary) }
        return CGImageDestinationFinalize(d)
    }

    static func bytes(_ url: URL) -> Data { (try? Data(contentsOf: url)) ?? Data() }

    static func expectPDFError(_ expected: PDFError, _ what: String, line: Int = #line, _ body: () throws -> Void) {
        do { try body(); check(false, "\(what): expected \(expected), nothing was thrown", line: line) }
        catch { check(error as? PDFError == expected, "\(what): expected \(expected), got \(error)", line: line) }
    }

    static func expectThrow(_ what: String, line: Int = #line, _ body: () throws -> Void) {
        do { try body(); check(false, "\(what): expected an error", line: line) } catch {}
    }

    // MARK: Naming & ranges

    private static func testPDFOutputNaming() {
        withPDFTemp { dir in
            let input = dir.appendingPathComponent("lecture.pdf")
            func name(_ u: URL) -> String { u.lastPathComponent }
            check(name(PDFOutputPath.unique(beside: input, suffix: "-compressed")) == "lecture-compressed.pdf", "first name")
            try Data("one".utf8).write(to: dir.appendingPathComponent("lecture-compressed.pdf"))
            check(name(PDFOutputPath.unique(beside: input, suffix: "-compressed")) == "lecture-compressed-2.pdf", "-2 when taken")
            try Data("two".utf8).write(to: dir.appendingPathComponent("lecture-compressed-2.pdf"))
            check(name(PDFOutputPath.unique(beside: input, suffix: "-compressed")) == "lecture-compressed-3.pdf", "-3 next")

            let tmp = dir.appendingPathComponent("tmp.bin")
            try Data("new".utf8).write(to: tmp)
            let placed = try PDFOutputPath.place(tmp, beside: input, suffix: "-compressed")
            check(name(placed) == "lecture-compressed-3.pdf" && bytes(placed) == Data("new".utf8), "placed under the free name")
            check(bytes(dir.appendingPathComponent("lecture-compressed.pdf")) == Data("one".utf8)
                    && bytes(dir.appendingPathComponent("lecture-compressed-2.pdf")) == Data("two".utf8), "existing files untouched")

            // Dangling symlinks count as taken.
            try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("lecture-x.pdf"),
                                                       withDestinationURL: dir.appendingPathComponent("nowhere"))
            check(name(PDFOutputPath.unique(beside: input, suffix: "-x")) == "lecture-x-2.pdf", "a symlink is never replaced")

            let folder = dir.appendingPathComponent("work")
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("lecture-pages"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let f = try PDFOutputPath.place(folder, beside: input, suffix: "-pages", ext: nil)
            check(name(f) == "lecture-pages-2" && FS.exists(f.path), "folders increment too: \(name(f))")

            let long = dir.appendingPathComponent(String(repeating: "é", count: 120) + ".pdf")
            check(name(PDFOutputPath.unique(beside: long, suffix: "-compressed")).utf8.count <= 255, "long names stay within the limit")
        }
    }

    private static func testPDFRanges() {
        do {
            check(try PDFPageRange.groups("1-3, 5, 8-10", pageCount: 10) == [[0, 1, 2], [4], [7, 8, 9]], "ranges")
            check(try PDFPageRange.groups(" 2 – 2 ; 1", pageCount: 3) == [[1], [0]], "spaces, en dash, semicolon, order kept")
            check(try PDFPageScope.custom("3,1-2,2").indices(pageCount: 4) == [0, 1, 2], "scope is a sorted set")
            check(try PDFPageScope.odd.indices(pageCount: 5) == [0, 2, 4] && PDFPageScope.even.indices(pageCount: 5) == [1, 3], "odd / even by page number")
        } catch { check(false, "valid ranges threw: \(error)") }
        for bad in ["", " , ", "0", "4", "3-1", "a", "1-2-3", "-2", "2-", "1.5"] {
            expectThrow("range “\(bad)”") { _ = try PDFPageRange.groups(bad, pageCount: 3) }
        }
        expectThrow("even pages of a 1-page file") { _ = try PDFPageScope.even.indices(pageCount: 1) }
        let o = PDFPageNumberOptions(format: .pageOf, start: 5, skipFirst: true)
        check(o.labels(pageCount: 3) == [1: "Page 5 of 6", 2: "Page 6 of 6"], "skip-first numbering: \(o.labels(pageCount: 3))")
        check(PDFPageNumberOptions(format: .fraction).labels(pageCount: 2) == [0: "1 / 2", 1: "2 / 2"], "1 / N")
        check(PDFNumberFormat.allCases.map(\.title) == ["1", "1 / N", "Page 1 of N"], "format titles")
    }

    // MARK: Core engine

    /// Three pages; page 1 links to page 3 and to the web, plus a bookmark on page 2.
    private static func makeLinkedPDF(_ dir: URL, _ name: String, _ prefix: String) throws -> URL {
        let raw = makePDF(dir, "raw-\(name)", ["\(prefix)1", "\(prefix)2", "\(prefix)3"]) { c, i in
            c.addDestination("\(prefix)\(i)" as CFString, at: CGPoint(x: 0, y: 400))
            if i == 0 { c.setDestination("\(prefix)2" as CFString, for: CGRect(x: 10, y: 10, width: 60, height: 20)) }
        }
        let url = dir.appendingPathComponent(name)
        guard let from = PDFDocument(url: raw) else { return url }
        // PDFKit only saves a new outline on a new document, so build one from copies and point the link again.
        let d = PDFDocument()
        for i in 0..<from.pageCount { if let p = from.page(at: i)?.copy() as? PDFPage { d.insert(p, at: i) } }
        guard let first = d.page(at: 0), let second = d.page(at: 1), let third = d.page(at: 2) else { return url }
        for a in first.annotations where a.type == "Link" {
            a.action = PDFActionGoTo(destination: PDFDestination(page: third, at: CGPoint(x: 0, y: 400)))
        }
        let web = PDFAnnotation(bounds: CGRect(x: 100, y: 10, width: 60, height: 20), forType: .link, withProperties: nil)
        web.action = PDFActionURL(url: URL(string: "https://example.com/")!)
        first.addAnnotation(web)
        let root = PDFOutline(), mark = PDFOutline()
        mark.label = "\(prefix) second"
        mark.destination = PDFDestination(page: second, at: CGPoint(x: 0, y: 400))
        root.insertChild(mark, at: 0)
        d.outlineRoot = root
        withExtendedLifetime(from) { _ = d.write(to: url) }
        try FileManager.default.removeItem(at: raw)
        return url
    }

    /// Where each link on a page leads (page index, or the web address) and where each bookmark leads.
    private static func linkMap(_ url: URL) -> (links: [String], bookmarks: [String]) {
        withPDF(url) { d in
            var links: [String] = []
            for i in 0..<d.pageCount {
                for a in d.page(at: i)?.annotations ?? [] where a.type == "Link" {
                    if let web = (a.action as? PDFActionURL)?.url ?? a.url { links.append("p\(i)>\(web.absoluteString)") }
                    else if let page = ((a.action as? PDFActionGoTo)?.destination ?? a.destination)?.page { links.append("p\(i)>\(d.index(for: page))") }
                    else { links.append("p\(i)>broken") }
                }
            }
            var marks: [String] = []
            if let r = d.outlineRoot {
                for k in 0..<r.numberOfChildren {
                    guard let c = r.child(at: k), let page = c.destination?.page else { continue }
                    marks.append("\(c.label ?? "")>\(d.index(for: page))")
                }
            }
            return (links.sorted(), marks)
        } ?? ([], [])
    }

    private static func testPDFMerge() {
        withPDFTemp { dir in
            let a = try makeLinkedPDF(dir, "a.pdf", "A")
            let b = try makeLinkedPDF(dir, "b.pdf", "B")
            check(linkMap(a).links == ["p0>2", "p0>https://example.com/"] && linkMap(a).bookmarks == ["A second>1"], "fixture links: \(linkMap(a))")
            let before = bytes(a)
            let out = try PDFEngineCore.merge([b, a])
            check(out.lastPathComponent == "b-merged.pdf" && out.deletingLastPathComponent().path == dir.path, "named after the first file: \(out.path)")
            check(pageTexts(out) == ["B1", "B2", "B3", "A1", "A2", "A3"], "order and count: \(pageTexts(out))")
            let m = linkMap(out)
            check(m.links == ["p0>2", "p0>https://example.com/", "p3>5", "p3>https://example.com/"], "links follow their pages: \(m.links)")
            check(m.bookmarks == ["B second>1", "A second>4"], "bookmarks follow their pages: \(m.bookmarks)")
            check(bytes(a) == before, "inputs untouched")
            check(try PDFEngineCore.merge([b, a]).lastPathComponent == "b-merged-2.pdf", "second merge gets -2")
            expectThrow("merging one file") { _ = try PDFEngineCore.merge([a]) }
            let junk = dir.appendingPathComponent("junk.pdf")
            try Data("not a pdf".utf8).write(to: junk)
            expectPDFError(.unreadable("junk.pdf"), "corrupt input") { _ = try PDFEngineCore.merge([a, junk]) }
        }
    }

    private static func testPDFSplit() {
        withPDFTemp { dir in
            let src = makePDF(dir, "book.pdf", (1...10).map { "P\($0)" })
            func parts(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

            let ranges = try PDFEngineCore.split(src, .ranges("1-3, 5, 8-10"))
            check(ranges.lastPathComponent == "book-pages", "folder name \(ranges.lastPathComponent)")
            check(parts(ranges) == ["book-p01-03.pdf", "book-p05.pdf", "book-p08-10.pdf"], "range parts \(parts(ranges))")
            check(pageTexts(ranges.appendingPathComponent("book-p08-10.pdf")) == ["P8", "P9", "P10"], "range content")

            let chunks = try PDFEngineCore.split(src, .every(4))
            check(chunks.lastPathComponent == "book-pages-2", "a second split never reuses the folder")
            check(parts(chunks) == ["book-p01-04.pdf", "book-p05-08.pdf", "book-p09-10.pdf"], "chunks \(parts(chunks))")

            let each = try PDFEngineCore.split(src, .eachPage)
            check(parts(each).count == 10 && pageTexts(each.appendingPathComponent("book-p07.pdf")) == ["P7"], "every page on its own")

            let one = try PDFEngineCore.split(src, .ranges("2-4"))
            check(one.lastPathComponent == "book-pages.pdf" || one.lastPathComponent == "book-pages-2.pdf" || one.pathExtension == "pdf", "one part is a file")
            check(pageTexts(one) == ["P2", "P3", "P4"], "single range content")

            let twice = try PDFEngineCore.split(src, .ranges("1, 1"))
            check(parts(twice).count == 2, "repeated ranges don't collide: \(parts(twice))")

            expectThrow("out of range") { _ = try PDFEngineCore.split(src, .ranges("11")) }
            expectThrow("whole document") { _ = try PDFEngineCore.split(src, .ranges("1-10")) }
            expectThrow("zero chunk") { _ = try PDFEngineCore.split(src, .every(0)) }
            check(try PDFEngineCore.splitGroups(.every(3), pageCount: 7) == [[0, 1, 2], [3, 4, 5], [6]], "chunk math")
        }
    }

    private static func testPDFOrganize() {
        withPDFTemp { dir in
            let a = try makeLinkedPDF(dir, "a.pdf", "A")
            let b = makePDF(dir, "b.pdf", ["B1", "B2"])
            // Reorder, delete A2, duplicate A3, insert B2, rotate one.
            let out = try PDFEngineCore.organize([a, b], pages: [
                PDFPageRef(source: 0, page: 2), PDFPageRef(source: 1, page: 1),
                PDFPageRef(source: 0, page: 0, rotation: 90), PDFPageRef(source: 0, page: 2),
            ])
            check(out.lastPathComponent == "a-organized.pdf", "name \(out.lastPathComponent)")
            check(pageTexts(out) == ["A3", "B2", "A1", "A3"], "pages \(pageTexts(out))")
            check(withPDF(out) { d in (0..<4).map { d.page(at: $0)!.rotation } } == [0, 0, 90, 0], "only the rotated page turned")
            let m = linkMap(out)
            check(m.links == ["p2>0", "p2>https://example.com/"], "link retargeted to the moved page: \(m.links)")
            check(m.bookmarks.isEmpty, "bookmark to a deleted page is dropped: \(m.bookmarks)")
            expectThrow("no pages left") { _ = try PDFEngineCore.organize([a], pages: []) }
            expectThrow("missing page") { _ = try PDFEngineCore.organize([b], pages: [PDFPageRef(source: 0, page: 5)]) }
        }
    }

    private static func testPDFRotateCrop() {
        withPDFTemp { dir in
            let src = try makeLinkedPDF(dir, "r.pdf", "R")
            let rot = try PDFEngineCore.rotate(src, degrees: 90, scope: .custom("2"))
            check(rot.lastPathComponent == "r-rotated.pdf", "name")
            check(withPDF(rot) { d in (0..<3).map { d.page(at: $0)!.rotation } } == [0, 90, 0], "only page 2 rotated")
            check(linkMap(rot).links == linkMap(src).links && linkMap(rot).bookmarks == linkMap(src).bookmarks, "links and bookmarks survive rotation: \(linkMap(rot))")
            let back = try PDFEngineCore.rotate(rot, degrees: -90, scope: .all)
            check(withPDF(back) { d in (0..<3).map { d.page(at: $0)!.rotation } } == [270, 0, 270], "rotation accumulates modulo 360")
            expectThrow("45°") { _ = try PDFEngineCore.rotate(src, degrees: 45, scope: .all) }
            expectThrow("360°") { _ = try PDFEngineCore.rotate(src, degrees: 360, scope: .all) }

            // Visual → page mapping for every rotation.
            let box = CGRect(x: 10, y: 20, width: 200, height: 300)
            let m = PDFMargins(top: 10, left: 20, bottom: 30, right: 40)
            let expected: [Int: CGRect] = [
                0: CGRect(x: 30, y: 50, width: 140, height: 260),
                90: CGRect(x: 20, y: 40, width: 160, height: 240),
                180: CGRect(x: 50, y: 30, width: 140, height: 260),
                270: CGRect(x: 40, y: 60, width: 160, height: 240),
            ]
            for (r, want) in expected {
                let got = PDFGeometry.inset(box, by: m, rotation: r)
                check(got == want, "inset at \(r)°: \(got) want \(want)")
            }

            // Cropping a rotated page removes what the viewer sees at the top.
            let marked = makePDF(dir, "m.pdf", ["", ""]) { c, _ in
                c.fill(CGRect(x: 0, y: 0, width: 40, height: 400))          // a band along the page's left edge
            }
            let turned = try PDFEngineCore.rotate(marked, degrees: 90, scope: .all)   // …which is now the visual top
            check(darkPixels(turned, page: 0, region: CGRect(x: 0, y: 0.9, width: 1, height: 0.1)) > 500, "band shows at the top")
            let cropped = try PDFEngineCore.crop(turned, margins: PDFMargins(top: 50), scope: .odd)
            check(withPDF(cropped) { d in d.page(at: 0)!.bounds(for: .cropBox) } == CGRect(x: 50, y: 0, width: 250, height: 400), "crop box on page 1")
            check(withPDF(cropped) { d in d.page(at: 1)!.bounds(for: .cropBox) } == CGRect(x: 0, y: 0, width: 300, height: 400), "page 2 not in scope")
            check(darkPixels(cropped, page: 0, region: CGRect(x: 0, y: 0, width: 1, height: 1)) == 0, "band cropped away")
            let again = try PDFEngineCore.crop(cropped, margins: PDFMargins(left: 25), scope: .custom("1"))
            check(withPDF(again) { d in d.page(at: 0)!.bounds(for: .cropBox).height } == 375, "margins are relative to the current crop")
            expectThrow("margins larger than the page") { _ = try PDFEngineCore.crop(marked, margins: PDFMargins(left: 200, right: 200), scope: .all) }
            expectThrow("no margins") { _ = try PDFEngineCore.crop(marked, margins: PDFMargins(), scope: .all) }
            expectThrow("negative margin") { _ = try PDFEngineCore.crop(marked, margins: PDFMargins(top: -5, left: 10), scope: .all) }
        }
    }

    private static func testPDFStamps() {
        withPDFTemp { dir in
            let src = try makeLinkedPDF(dir, "w.pdf", "W")
            var o = PDFWatermarkOptions()
            o.text = "DRAFT COPY"; o.color = .black; o.opacity = 1; o.angle = 0; o.anchor = .bottom; o.scope = .custom("1,3")
            let out = try PDFEngineRender.watermark(src, o)
            check(out.lastPathComponent == "w-watermarked.pdf", "name")
            let t = pageTexts(out)
            check(t.count == 3 && t[0].contains("DRAFT COPY") && t[2].contains("DRAFT COPY") && !t[1].contains("DRAFT"), "text on chosen pages only: \(t)")
            check(t[0].contains("W1") && t[1].contains("W2"), "original text stays selectable: \(t)")
            check(linkMap(out).links == linkMap(src).links && linkMap(out).bookmarks == linkMap(src).bookmarks, "links and bookmarks survive: \(linkMap(out))")
            let band = CGRect(x: 0.2, y: 0, width: 0.6, height: 0.2)
            check(darkPixels(src, page: 0, region: band) == 0 && darkPixels(out, page: 0, region: band) > 100, "drawn at the bottom")
            check(darkPixels(out, page: 1, region: band) == 0, "page 2 unchanged")

            o.tiled = true; o.scope = .all; o.angle = 45; o.fontSize = 24
            let tiled = try PDFEngineRender.watermark(src, o)
            let count = (pageTexts(tiled).first ?? "").components(separatedBy: "DRAFT").count - 1
            check(count >= 3, "tiled stamps repeat across the page (\(count))")

            // Image stamp.
            let png = dir.appendingPathComponent("stamp.png")
            writeImage([twoToneImage(100, 50)], png, .png)
            var img = PDFWatermarkOptions()
            img.imageURL = png; img.opacity = 1; img.angle = 0; img.anchor = .center; img.imageScale = 0.5
            let stamped = try PDFEngineRender.watermark(src, img)
            check(withPDF(stamped) { d -> Bool in
                guard let r = PDFRender.image(d.page(at: 1)!, dpi: 72) else { return false }
                return isReddish(rgb(r, x: 0.35, y: 0.5)) && isBluish(rgb(r, x: 0.65, y: 0.5))
            } == true, "image stamped in the middle")
            o.text = "   "; o.imageURL = nil
            expectThrow("empty text") { _ = try PDFEngineRender.watermark(src, o) }

            // Page numbers: positions are visual, also on rotated pages and boxes not starting at zero.
            let blank = makePDF(dir, "n.pdf", ["", "", ""], box: CGRect(x: 50, y: 60, width: 300, height: 400))
            let turned = try PDFEngineCore.rotate(blank, degrees: 90, scope: .custom("2"))
            var n = PDFPageNumberOptions()
            n.format = .pageOf; n.position = .bottomRight; n.fontSize = 18; n.skipFirst = true
            let numbered = try PDFEngineRender.pageNumbers(turned, n)
            check(numbered.lastPathComponent == "n-rotated-numbered.pdf", "name \(numbered.lastPathComponent)")
            check(pageTexts(numbered) == ["", "Page 1 of 2", "Page 2 of 2"], "labels \(pageTexts(numbered))")
            check(withPDF(numbered) { d in d.page(at: 1)!.rotation } == 90, "rotation kept")
            for page in [1, 2] {
                check(darkPixels(numbered, page: page, region: CGRect(x: 0.6, y: 0, width: 0.4, height: 0.15)) > 40, "page \(page + 1): bottom right as displayed")
                check(darkPixels(numbered, page: page, region: CGRect(x: 0, y: 0.2, width: 1, height: 0.8)) == 0, "page \(page + 1): nowhere else")
                check(darkPixels(numbered, page: page, region: CGRect(x: 0, y: 0, width: 0.4, height: 0.15)) == 0, "page \(page + 1): not bottom left")
            }
            // A cropped page: the number sits inside the visible area.
            let crop = try PDFEngineCore.crop(blank, margins: PDFMargins(top: 60, left: 60, bottom: 60, right: 60), scope: .all)
            n.position = .bottomRight; n.margin = 8
            let inside = try PDFEngineRender.pageNumbers(crop, n)
            check(darkPixels(inside, page: 1, region: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.2)) > 40, "numbers follow the crop box")
            n.margin = 28
            n.position = .topLeft; n.skipFirst = false; n.format = .plain; n.start = 7
            let top = try PDFEngineRender.pageNumbers(blank, n)
            check(pageTexts(top) == ["7", "8", "9"], "start index \(pageTexts(top))")
            check(darkPixels(top, page: 0, region: CGRect(x: 0, y: 0.85, width: 0.3, height: 0.15)) > 10, "top left")
        }
    }

    private static func testPDFProtectUnlock() {
        withPDFTemp { dir in
            let src = try makeLinkedPDF(dir, "s.pdf", "S")
            let locked = try PDFEngineCore.protect(src, user: "open-me", owner: "")
            check(locked.lastPathComponent == "s-protected.pdf", "name")
            check(withPDF(locked) { $0.isEncrypted && $0.isLocked } == true, "needs a password")
            check(String(decoding: bytes(locked), as: UTF8.self).contains("/Length 128"), "128-bit key")
            expectPDFError(.wrongPassword("s-protected.pdf"), "wrong password") { _ = try PDFEngineCore.unlock(locked, password: "nope") }
            expectPDFError(.locked("s-protected.pdf"), "tools refuse a locked file") { _ = try PDFEngineCore.rotate(locked, degrees: 90, scope: .all) }
            expectPDFError(.locked("s-protected.pdf"), "merge refuses a locked file") { _ = try PDFEngineCore.merge([src, locked]) }
            let open = try PDFEngineCore.unlock(locked, password: "open-me")
            check(open.lastPathComponent == "s-protected-unlocked.pdf", "name \(open.lastPathComponent)")
            check(withPDF(open) { !$0.isEncrypted && !$0.isLocked } == true, "no password any more")
            check(pageTexts(open) == ["S1", "S2", "S3"] && linkMap(open).links == linkMap(src).links, "content and links intact: \(linkMap(open))")
            expectPDFError(.notProtected("s.pdf"), "unlocking a plain file") { _ = try PDFEngineCore.unlock(src, password: "x") }

            let two = try PDFEngineCore.protect(src, user: "reader", owner: "boss")
            check(withPDF(two) { $0.unlock(withPassword: "boss") && $0.permissionsStatus == .owner } == true, "separate owner password works")
            check(try pageTexts(PDFEngineCore.unlock(two, password: "reader")).count == 3, "open password unlocks an unrestricted file")
            expectThrow("empty password") { _ = try PDFEngineCore.protect(src, user: "", owner: "") }
            expectThrow("non-ASCII password") { _ = try PDFEngineCore.protect(src, user: "pässword", owner: "") }
            expectPDFError(.locked("s-protected-2.pdf"), "double protection") { _ = try PDFEngineCore.protect(two, user: "a", owner: "") }

            // Owner restrictions are respected: only the owner password removes them.
            let restricted = dir.appendingPathComponent("limited.pdf")
            check(withPDF(src) { $0.write(to: restricted, withOptions: [.ownerPasswordOption: "boss", .accessPermissionsOption: NSNumber(value: 0)]) } == true, "fixture")
            expectPDFError(.restricted("limited.pdf"), "editing a restricted file") { _ = try PDFEngineCore.rotate(restricted, degrees: 90, scope: .all) }
            expectPDFError(.restricted("limited.pdf"), "exporting a copy-restricted file") { _ = try PDFEngineRender.pdfToJPG(restricted, PDFJPGOptions()) }
            expectPDFError(.needsOwnerPassword("limited.pdf"), "guessing doesn't unlock") { _ = try PDFEngineCore.unlock(restricted, password: "guess") }
            let freed = try PDFEngineCore.unlock(restricted, password: "boss")
            check(withPDF(freed) { !$0.isEncrypted && $0.allowsDocumentChanges } == true, "owner password lifts restrictions")

            // A restricted file whose open password is known still needs the owner password to lose its limits.
            let both = dir.appendingPathComponent("both.pdf")
            check(withPDF(src) { $0.write(to: both, withOptions: [.userPasswordOption: "reader", .ownerPasswordOption: "boss",
                                                                  .accessPermissionsOption: NSNumber(value: 0)]) } == true, "fixture 2")
            expectPDFError(.needsOwnerPassword("both.pdf"), "open password isn't enough") { _ = try PDFEngineCore.unlock(both, password: "reader") }
            check(try pageTexts(PDFEngineCore.unlock(both, password: "boss")).count == 3, "owner password is")
        }
    }

    private static func testPDFImages() {
        withPDFTemp { dir in
            let jpg = dir.appendingPathComponent("photo.jpg")
            check(writeImage([twoToneImage(200, 100)], jpg, .jpeg), "fixture jpg")
            let pdf = try PDFEngineRender.imagesToPDF([jpg], PDFImagesOptions())
            check(pdf.lastPathComponent == "photo.pdf", "single image keeps its name: \(pdf.lastPathComponent)")
            check(withPDF(pdf) { $0.page(at: 0)!.bounds(for: .mediaBox).size } == CGSize(width: 200, height: 100), "page fits the image")
            check(bytes(pdf).range(of: Data("DCTDecode".utf8)) != nil, "the JPEG is embedded, not re-encoded losslessly")

            let back = try PDFEngineRender.pdfToJPG(pdf, PDFJPGOptions(dpi: 72, quality: 0.95))
            check(back.lastPathComponent == "photo-p1.jpg", "one page → one file: \(back.lastPathComponent)")
            if let src = CGImageSourceCreateWithURL(back as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                check(img.width == 200 && img.height == 100, "round-trip size \(img.width)×\(img.height)")
                check(isReddish(rgb(img, x: 0.25, y: 0.5)) && isBluish(rgb(img, x: 0.75, y: 0.5)), "round-trip colours")
            } else { check(false, "exported JPG unreadable") }
            let hi = try PDFEngineRender.pdfToJPG(pdf, PDFJPGOptions(dpi: 150))
            check(CGImageSourceCreateWithURL(hi as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width == 417, "150 dpi")

            // EXIF orientation 6 = turn 90° clockwise to view: the left (red) half ends up on top.
            let rotated = dir.appendingPathComponent("sideways.jpg")
            writeImage([twoToneImage(200, 100)], rotated, .jpeg, orientation: 6)
            let up = try PDFEngineRender.imagesToPDF([rotated], PDFImagesOptions())
            check(withPDF(up) { d -> Bool in
                let p = d.page(at: 0)!
                guard p.bounds(for: .mediaBox).size == CGSize(width: 100, height: 200), let r = PDFRender.image(p, dpi: 72) else { return false }
                return isReddish(rgb(r, x: 0.5, y: 0.25)) && isBluish(rgb(r, x: 0.5, y: 0.75))
            } == true, "photo orientation applied")

            let png = dir.appendingPathComponent("shot.png"), tiff = dir.appendingPathComponent("scan.tiff"), heic = dir.appendingPathComponent("phone.heic")
            writeImage([twoToneImage(60, 90)], png, .png)
            writeImage([twoToneImage(80, 40), twoToneImage(40, 80)], tiff, .tiff)
            let hasHEIC = writeImage([twoToneImage(120, 80)], heic, .heic)
            if !hasHEIC { print("  SKIP HEIC (no encoder on this Mac)") }
            let all = [jpg, png, tiff] + (hasHEIC ? [heic] : [])
            let combined = try PDFEngineRender.imagesToPDF(all, PDFImagesOptions(pageSize: .a4, margin: 36))
            check(combined.lastPathComponent == "photo-combined.pdf", "combined name")
            let sizes = withPDF(combined) { d in (0..<d.pageCount).map { d.page(at: $0)!.bounds(for: .mediaBox).size } } ?? []
            check(sizes.count == (hasHEIC ? 5 : 4), "one page per image, two for the two-page TIFF: \(sizes.count)")
            check(sizes.first.map { $0.width > $0.height } == true && sizes.dropFirst().first.map { $0.width < $0.height } == true, "auto orientation follows each image")
            let forced = try PDFEngineRender.imagesToPDF([png], PDFImagesOptions(pageSize: .letter, orientation: .landscape))
            check(withPDF(forced) { $0.page(at: 0)!.bounds(for: .mediaBox).size } == CGSize(width: 792, height: 612), "forced landscape Letter")

            let layout = try PDFEngineRender.layout(CGSize(width: 100, height: 50), .a4, .portrait, margin: 50)
            check(abs(layout.image.width - 495.28) < 0.01 && abs(layout.image.midX - 297.64) < 0.01 && abs(layout.image.midY - 420.945) < 0.01, "fit inside margins, centred: \(layout.image)")
            let fit = try PDFEngineRender.layout(CGSize(width: 100, height: 50), .fit, .auto, margin: 10)
            check(fit.page == CGSize(width: 120, height: 70), "fit page adds the margin")
            expectThrow("margins larger than the page") { _ = try PDFEngineRender.layout(CGSize(width: 1, height: 1), .a4, .auto, margin: 400) }

            // Several pages → a folder of JPGs; a range limits it.
            let many = try PDFEngineRender.pdfToJPG(combined, PDFJPGOptions(dpi: 72, scope: .custom("1-2")))
            check(((try? FileManager.default.contentsOfDirectory(atPath: many.path)) ?? []).sorted() == ["photo-combined-p001.jpg", "photo-combined-p002.jpg"], "range exported into a folder")
            let junk = dir.appendingPathComponent("bad.jpg")
            try Data("nope".utf8).write(to: junk)
            expectPDFError(.unreadable("bad.jpg"), "corrupt image") { _ = try PDFEngineRender.imagesToPDF([junk], PDFImagesOptions()) }
            check(!FS.exists(dir.appendingPathComponent("bad.pdf").path), "a failed job leaves nothing behind")
        }
    }

    private static func testPDFCompress() {
        withPDFTemp { dir in
            let picture = noiseImage(1800, 1350)
            let heavy = makePDF(dir, "heavy.pdf", ["Vector heading", "Second page"], box: CGRect(x: 0, y: 0, width: 595, height: 842)) { c, _ in
                c.draw(picture, in: CGRect(x: 20, y: 100, width: 555, height: 416))
            }
            let original = try PDFEngineRender.fileSize(heavy)
            var sizes: [Int] = []
            for preset in PDFCompressPreset.allCases {
                guard let out = try PDFEngineRender.compress(heavy, preset) else { check(false, "\(preset) produced nothing"); continue }
                let n = try PDFEngineRender.fileSize(out)
                sizes.append(n)
                check(n < original / 2, "\(preset): \(n) of \(original) bytes")
                check(pageTexts(out) == ["Vector heading", "Second page"], "\(preset): text is still real text")
                check(out.lastPathComponent.hasPrefix("heavy-compressed"), "name")
                check(withPDF(heavy) { PDFEngineRender.looksSame($0, out) } == true, "\(preset): looks like the original")
            }
            check(sizes.count == 3 && sizes[0] > sizes[1] && sizes[1] > sizes[2], "stronger presets are smaller: \(sizes)")

            let scan = makePDF(dir, "scan.pdf", [""], box: CGRect(x: 0, y: 0, width: 595, height: 842)) { c, _ in
                c.draw(picture, in: CGRect(x: 0, y: 0, width: 595, height: 842))
            }
            let small = try PDFEngineRender.compress(scan, .maximum)
            check(try small.map { try PDFEngineRender.fileSize($0) < PDFEngineRender.fileSize(scan) / 3 } == true, "scans shrink")

            let tiny = makePDF(dir, "tiny.pdf", ["hi"])
            check(try PDFEngineRender.compress(tiny, .balanced) == nil, "a tiny vector PDF can't shrink")
            check(!FS.exists(dir.appendingPathComponent("tiny-compressed.pdf").path), "…and nothing is written")
            let r = try PDFRunner.run(PDFRequest(operation: .compress(.balanced), inputs: [tiny]))
            check(r.outputs.isEmpty && r.notes.first?.contains("as small as it gets") == true, "the user is told: \(r.notes)")

            let white = makePDF(dir, "white.pdf", [""])
            let black = makePDF(dir, "black.pdf", [""]) { c, _ in c.fill(CGRect(x: 0, y: 0, width: 300, height: 400)) }
            check(withPDF(white) { !PDFEngineRender.looksSame($0, black) } == true, "the safety check rejects a different rendering")
        }
    }

    // MARK: Runner, store, shell

    private static func scratchFolders() -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
            .filter { $0.hasPrefix("versace-pdf-") }.count
    }

    private static func testPDFRunner() {
        withPDFTemp { dir in
            let scratchBefore = scratchFolders()
            let a = makePDF(dir, "a.pdf", ["A1", "A2"])
            let sentinel = dir.appendingPathComponent("a-rotated.pdf")
            try Data("keep me".utf8).write(to: sentinel)
            let junk = dir.appendingPathComponent("junk.pdf")
            try Data("not a pdf".utf8).write(to: junk)
            let b = makePDF(dir, "b.pdf", ["B1"])
            let originals = [bytes(a), bytes(b), bytes(junk)]

            // Batch: every file processed, a bad one reported, nothing overwritten.
            var seen: [Double] = []
            let ctx = PDFJobContext()
            ctx.onProgress = { seen.append($0) }
            let r = try PDFRunner.run(PDFRequest(operation: .rotate(degrees: 90, scope: .all), inputs: [a, junk, b]), ctx: ctx)
            check(r.outputs.map(\.lastPathComponent) == ["a-rotated-2.pdf", "b-rotated.pdf"], "outputs \(r.outputs.map(\.lastPathComponent))")
            check(r.notes.count == 1 && r.notes[0].contains("junk.pdf"), "bad file reported: \(r.notes)")
            check(bytes(sentinel) == Data("keep me".utf8), "an existing file with the output name is never replaced")
            check([bytes(a), bytes(b), bytes(junk)] == originals, "inputs untouched")
            expectThrow("a batch where everything fails throws") {
                _ = try PDFRunner.run(PDFRequest(operation: .compress(.light), inputs: [junk]))
            }
            _ = try PDFRunner.run(PDFRequest(operation: .merge, inputs: [a, b]), ctx: ctx)
            check(!seen.isEmpty && seen.allSatisfy { $0 >= 0 && $0 <= 1 }, "progress stays within 0…1")

            // Cancelled before it starts: nothing is written.
            let count = try FileManager.default.contentsOfDirectory(atPath: dir.path).count
            let cancelled = PDFJobContext()
            cancelled.cancel()
            var hooked = false
            cancelled.onCancel { hooked = true }
            check(hooked, "late cancel handlers run immediately")
            for op in [PDFOperation.merge, .split(.eachPage), .pageNumbers(PDFPageNumberOptions()), .imagesToPDF(PDFImagesOptions())] {
                expectPDFError(.cancelled, "\(op.tool) cancelled") { _ = try PDFRunner.run(PDFRequest(operation: op, inputs: [a, b]), ctx: cancelled) }
            }
            check(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == count, "cancel leaves no files")
            check(scratchFolders() == scratchBefore, "scratch folders are removed")
        }
    }

    private static func testPDFStoreShelf() {
        withPDFTemp { dir in
            let a = makePDF(dir, "a.pdf", ["A"]), b = makePDF(dir, "b.pdf", ["B"])
            let shelf = ShelfModel()
            let store = PDFStore(shelf: shelf)
            var exported = 0, added: [String] = []
            store.onExported = { exported += 1 }
            shelf.onItemsAdded = { added += $0.map(\.name) }
            check(store.running == nil && store.files.isEmpty && store.toast == nil, "a new store does nothing")

            let txt = dir.appendingPathComponent("x.txt")
            try Data("x".utf8).write(to: txt)
            check(!store.addFiles([txt]) && store.files.isEmpty && store.toast?.isError == true, "unsupported files are refused")
            check(store.addFiles([a, txt, b, a]) && store.files == [a, b], "queued once, in order")
            store.move(b, by: -1, among: .merge)
            check(store.files == [b, a], "reorder")

            store.activate(.merge)
            check(store.running?.tool == .merge, "one-click tool runs straight away")
            store.run(.rotate)
            check(store.toast?.isError == true && store.running?.tool == .merge, "only one job at a time")
            check(waitUntil(timeout: 20) { store.running == nil }, "job finishes")
            check(shelf.shelf.map(\.name) == ["b-merged.pdf"] && added == ["b-merged.pdf"] && exported == 1, "output lands on the Shelf: \(shelf.shelf.map(\.name))")
            check(store.toast?.isError == false && store.toast?.outputs.map(\.lastPathComponent) == ["b-merged.pdf"], "success message")

            store.activate(.split)
            check(store.tool == .split && store.running == nil, "tools needing input open their settings")
            store.run(.split)
            check(store.toast?.isError == true && store.running == nil, "…and complain until it is given")
            store.closeTool()
            store.open(.protect)
            store.password = "abc"; store.passwordAgain = "abd"
            store.run(.protect)
            check(store.running == nil && store.toast?.message.contains("match") == true, "passwords must match")
            store.passwordAgain = "abc"
            store.run(.protect)
            check(waitUntil(timeout: 20) { store.running == nil }, "protect finishes")
            check(store.password.isEmpty && store.passwordAgain.isEmpty && store.ownerPassword.isEmpty, "passwords are forgotten after the job")
            check(shelf.shelf.count == 3 && exported == 2, "both protected copies shelved: \(shelf.shelf.map(\.name))")

            var failure: Error?
            store.start(PDFRequest(operation: .unlock(password: "x"), inputs: [a])) { if case .failure(let e) = $0 { failure = e } }
            check(waitUntil(timeout: 20) { failure != nil }, "failure reported")
            check(store.toast?.isError == true && shelf.shelf.count == 3 && exported == 2, "a failure adds nothing")

            // Shelf selection → quick actions.
            shelf.clearShelf()
            shelf.addToShelf([a]); shelf.addToShelf([b]); shelf.selectAll()
            check(shelf.selectedURLsOldestFirst == [a, b], "merge order is the order things were shelved")
            store.perform(.merge, on: shelf.selectedURLsOldestFirst)
            check(waitUntil(timeout: 20) { store.running == nil }, "shelf merge finishes")
            let top = shelf.shelf.first?.url
            check(top?.lastPathComponent == "a-merged.pdf" && top.map(pageTexts) == ["A", "B"], "merged oldest first")
            var shown = false
            store.onShowTab = { shown = true }
            store.perform(.split, on: [b])
            check(shown && store.tool == .split && store.files == [b], "Split… opens its settings with that file")

            let state = AppState(grades: .makeEphemeral())
            state.pdf.perform(.split, on: [a])
            check(state.selectedTab == .pdf && state.pdf.shelf === state.shelf, "the app wires the PDF tools to its Shelf and tab")
        }
    }

    private static func testPDFShelfActions() {
        func u(_ n: String) -> URL { URL(fileURLWithPath: "/tmp/\(n)") }
        check(ShelfPDFAction.actions(for: []) == [], "nothing selected")
        check(ShelfPDFAction.actions(for: [u("a.PDF")]) == [.compress, .ocr, .split, .rotate, .openStudio], "one PDF")
        check(ShelfPDFAction.actions(for: [u("a.pdf"), u("b.pdf")]) == [.merge, .compare, .openStudio], "two PDFs: compare too")
        check(ShelfPDFAction.actions(for: [u("a.pdf"), u("b.pdf"), u("c.pdf")]) == [.merge, .openStudio], "three PDFs: no compare")
        check(ShelfPDFAction.actions(for: [u("a.png"), u("b.HEIC"), u("c.tif"), u("d.jpeg")]) == [.convertToPDF], "images")
        check(ShelfPDFAction.actions(for: [u("a.pdf"), u("b.png")]) == [] && ShelfPDFAction.actions(for: [u("a.txt")]) == [], "mixed or other files: no actions")
        check(PDFTool.suggestions(for: [u("a.pdf"), u("b.pdf")]).first == .merge, "2+ PDFs suggest merge")
        check(PDFTool.suggestions(for: [u("a.pdf")]).contains(.split) && !PDFTool.suggestions(for: [u("a.pdf")]).contains(.merge), "1 PDF")
        check(PDFTool.suggestions(for: [u("a.jpg")]) == [.imagesToPDF], "images suggest JPG → PDF")
        check(Set(PDFTool.allCases.map(\.title)).count == PDFTool.allCases.count, "unique tool titles")
        for t in PDFTool.allCases {
            check(NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil) != nil, "missing SF Symbol \(t.symbol)")
            check(PDFCategory.allCases.contains(t.category), "category")
        }
    }

    private static func testPDFPanelDrops() {
        let saved = UserDefaults.standard.object(forKey: "panelPinned")
        defer { if let saved { UserDefaults.standard.set(saved, forKey: "panelPinned") } else { UserDefaults.standard.removeObject(forKey: "panelPinned") } }
        withPDFTemp { dir in
            let a = makePDF(dir, "drop.pdf", ["A"])
            let state = AppState(grades: .makeEphemeral())
            let panel = MenuBarPanelController(state: state, anchor: { nil })
            defer { state.panelPinned = false; panel.hide(.programmatic) }
            panel.show(activate: false)
            guard let view = (panel.panel?.contentView as? PanelBackgroundView)?.content as? PopoverContainerView else {
                return check(false, "container missing")
            }
            state.selectedTab = .pdf
            view.onDragEnter?()
            check(state.selectedTab == .pdf && state.pdf.dragActive && !state.shelf.dragActive, "dragging over the PDF tab stays there")
            check(view.onDrop?([a]) == true && state.pdf.files == [a] && state.shelf.shelf.isEmpty && !state.pdf.dragActive, "dropped files are queued, not shelved")
            view.onDragEnter?(); view.onDragExit?()
            check(!state.pdf.dragActive, "leaving clears the highlight")
            state.selectedTab = .monitor
            view.onDragEnter?()
            check(state.selectedTab == .shelf && state.shelf.dragActive, "other tabs still switch to the Shelf")
            check(view.onDrop?([a]) == true && state.shelf.shelf.count == 1, "…and shelve the file")

            // Location-aware drop routing: top Shelf/PDF tabs and bottom dual drop dock.
            let bounds = view.bounds
            let topPDF = NSPoint(x: bounds.width - 70, y: bounds.height - 20)
            let topShelf = NSPoint(x: 40, y: bounds.height - 20)
            let dockShelf = NSPoint(x: 100, y: 30)
            let dockPDF = NSPoint(x: bounds.width - 100, y: 30)
            let middle = NSPoint(x: bounds.midX, y: bounds.midY)

            check(PanelDropLayout.destination(at: topPDF, in: bounds, selectedTab: .shelf) == (.pdf, .pdf, false),
                  "top PDF tab routes and switches to PDF")
            check(PanelDropLayout.destination(at: topShelf, in: bounds, selectedTab: .pdf) == (.shelf, .shelf, false),
                  "top Shelf tab routes and switches to Shelf")
            check(PanelDropLayout.destination(at: dockPDF, in: bounds, selectedTab: .shelf) == (.pdf, nil, true),
                  "right dock button routes to PDF")
            check(PanelDropLayout.destination(at: dockShelf, in: bounds, selectedTab: .pdf) == (.shelf, nil, true),
                  "left dock button routes to Shelf")
            check(PanelDropLayout.destination(at: middle, in: bounds, selectedTab: .pdf) == (.pdf, nil, false),
                  "middle keeps PDF when on PDF")

            let b = makePDF(dir, "drop2.pdf", ["B"])
            state.pdf.clearFiles()
            state.selectedTab = .shelf
            view.onExternalDragMove?(dockPDF, [b])
            check(state.panelDrag == PanelDragState(target: .pdf, inDock: true, pdfCompatible: true, fileCount: 1)
                  && state.pdf.dragActive && !state.shelf.dragActive,
                  "hovering the right dock button targets PDF cleanly from the Shelf")
            check(view.onExternalDropAt?(dockPDF, [b]) == true && state.selectedTab == .pdf && state.pdf.files == [b] && state.panelDrag == nil,
                  "dropping on the right dock queues in PDF Tools and switches to the PDF tab")

            view.onExternalDragMove?(topShelf, [b])
            check(state.selectedTab == .shelf && state.shelf.dragActive && !state.pdf.dragActive,
                  "hovering the Shelf tab switches back to Shelf mid-drag")
            check(view.onExternalDropAt?(dockShelf, [b]) == true && state.shelf.shelf.contains(where: { $0.path == b.standardizedFileURL.path }),
                  "dropping on the left dock adds to Shelf")
        }
    }
}
