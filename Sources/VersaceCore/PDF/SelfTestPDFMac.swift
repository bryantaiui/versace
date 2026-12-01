import AppKit
import Foundation
import PDFKit

/// A tiny web server on 127.0.0.1 for the HTML tests: it counts connections and serves fixed pages.
private final class LoopbackServer {
    private(set) var port: UInt16 = 0
    private var socketFD: Int32 = -1
    private let lock = NSLock()
    private var hits: [String] = []
    private let pages: [String: String]

    var requests: [String] { lock.lock(); defer { lock.unlock() }; return hits }

    init?(pages: [String: String]) {
        self.pages = pages
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
        var length = size
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard bound == 0, listen(fd, 16) == 0, named == 0 else { close(fd); return nil }
        socketFD = fd
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }                     // closed by stop()
                self?.serve(client)
            }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 8192)
        let n = read(client, &buffer, buffer.count)
        let line = n > 0 ? String(decoding: buffer[0..<n], as: UTF8.self).components(separatedBy: "\r\n").first ?? "" : ""
        let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "?"
        lock.lock(); hits.append(path); lock.unlock()
        let body = pages[path]
        let content = body ?? "not found"
        let reply = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(content.utf8.count)\r\nConnection: close\r\n\r\n\(content)"
        _ = reply.withCString { write(client, $0, strlen($0)) }
    }

    func stop() {
        if socketFD >= 0 { shutdown(socketFD, SHUT_RDWR); close(socketFD); socketFD = -1 }
    }
}

/// OCR, Scan and HTML → PDF tests.
extension SelfTest {
    static let pdfMacTests: [(String, () -> Void)] = [
        ("testPDFOCRMakesScansSearchable", testPDFOCR),
        ("testPDFScanPagesAndSession", testPDFScanning),
        ("testPDFHTMLLocalFile", testPDFHTMLFile),
        ("testPDFHTMLLocalFileStaysOffline", testPDFHTMLOffline),
        ("testPDFHTMLWebPageOnRequest", testPDFHTMLWeb),
        ("testPDFMacToolsInTheShell", testPDFMacShell),
    ]

    /// A picture of some text: nothing selectable in it.
    private static func textImage(_ lines: [String], _ size: CGSize = CGSize(width: 600, height: 400)) -> CGImage {
        let scale: CGFloat = 3
        let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.scaleBy(x: scale, y: scale)
        for (i, line) in lines.enumerated() { drawText(c, line, at: CGPoint(x: 50, y: size.height - 80 - CGFloat(i) * 60), size: 28) }
        return c.makeImage()!
    }

    private static func imageOnlyPDF(_ dir: URL, _ name: String, _ lines: [String]) -> URL {
        let picture = textImage(lines)
        return makePDF(dir, name, [""], box: CGRect(x: 0, y: 0, width: 600, height: 400)) { c, _ in
            c.draw(picture, in: CGRect(x: 0, y: 0, width: 600, height: 400))
        }
    }

    private static func testPDFOCR() {
        withPDFTemp { dir in
            let words = ["Quarterly harvest report", "Seventeen orange baskets", "Delivered on Thursday"]
            let scan = imageOnlyPDF(dir, "scan.pdf", words)
            check(pageTexts(scan) == [""], "fixture has no text")
            let before = bytes(scan)
            let result = try PDFOCR.run(scan, PDFOCROptions())
            guard let out = result.output else { return check(false, "OCR produced nothing: \(result.note ?? "")") }
            check(out.lastPathComponent == "scan-ocr.pdf" && bytes(scan) == before, "saved beside, input untouched")
            let text = pageTexts(out).first ?? ""
            for word in ["Quarterly", "harvest", "Seventeen", "baskets", "Thursday"] {
                check(text.localizedCaseInsensitiveContains(word), "recognised “\(word)” in: \(text)")
            }
            check(withPDF(scan) { PDFEngineRender.looksSame($0, out, tolerance: 0.5) } == true, "looks identical: the text layer is invisible")
            // The hidden words sit on top of the printed ones.
            let box = withPDF(out) { d -> CGRect? in
                d.findString("Seventeen", withOptions: .caseInsensitive).first.map { $0.bounds(for: d.page(at: 0)!) }
            } ?? nil
            if let box {
                check(CGRect(x: 40, y: 245, width: 190, height: 55).contains(CGPoint(x: box.midX, y: box.midY)) && box.width > 90 && box.width < 170,
                      "selection lands on the word: \(box)")
            } else { check(false, "word not searchable") }

            // Rotated page: recognised as displayed, positioned correctly.
            let turned = try PDFEngineCore.rotate(imageOnlyPDF(dir, "side.pdf", ["Sideways lighthouse keeper"]), degrees: 90, scope: .all)
            // The scan itself must read upright on screen, so draw it rotated back.
            let upright = dir.appendingPathComponent("upright.pdf")
            let picture = textImage(["Sideways lighthouse keeper"], CGSize(width: 600, height: 400))
            makePDF(dir, "upright-raw.pdf", [""], box: CGRect(x: 0, y: 0, width: 400, height: 600)) { c, _ in
                c.translateBy(x: 400, y: 0); c.rotate(by: .pi / 2)
                c.draw(picture, in: CGRect(x: 0, y: 0, width: 600, height: 400))
            }
            check(withPDF(dir.appendingPathComponent("upright-raw.pdf")) { d -> Bool in
                d.page(at: 0)!.rotation = 90
                return d.write(to: upright)
            } == true, "fixture")
            _ = turned
            if let r = try PDFOCR.run(upright, PDFOCROptions()).output {
                check(pageTexts(r).first?.localizedCaseInsensitiveContains("lighthouse") == true, "rotated: \(pageTexts(r))")
                let place = withPDF(r) { d -> CGRect? in
                    guard let sel = d.findString("lighthouse", withOptions: .caseInsensitive).first, let p = d.page(at: 0) else { return nil }
                    return sel.bounds(for: p).applying(PDFGeometry.visualToPage(p.bounds(for: .cropBox), rotation: p.rotation).inverted())
                } ?? nil
                check(place.map { $0.midY > 290 && $0.midY < 350 && $0.width > $0.height } == true, "rotated: word sits where it is seen: \(String(describing: place))")
                check(withPDF(r) { $0.page(at: 0)!.rotation } == 90, "rotation kept")
            } else { check(false, "rotated scan produced nothing") }

            // Pages that already have text are left alone.
            let typed = makePDF(dir, "typed.pdf", ["Already typed"])
            let skipped = try PDFOCR.run(typed, PDFOCROptions())
            check(skipped.output == nil && skipped.note?.contains("already has searchable text") == true, "typed: \(skipped.note ?? "")")
            let blank = try PDFOCR.run(makePDF(dir, "blank.pdf", [""]), PDFOCROptions())
            check(blank.output == nil && blank.note?.contains("No text") == true, "blank page")
            let mixed = try PDFEngineCore.merge([typed, scan])
            if let m = try PDFOCR.run(mixed, PDFOCROptions()).output {
                let t = pageTexts(m)
                check(t.count == 2 && t[0] == "Already typed" && t[1].localizedCaseInsensitiveContains("harvest"), "mixed: only the scan gains text: \(t)")
            } else { check(false, "mixed document produced nothing") }

            let cancelled = PDFJobContext()
            cancelled.cancel()
            expectPDFError(.cancelled, "cancelled OCR") { _ = try PDFOCR.run(scan, PDFOCROptions(), ctx: cancelled) }
            let r = try PDFRunner.run(PDFRequest(operation: .ocr(PDFOCROptions(language: "en-US", accurate: false)), inputs: [typed, scan]))
            check(r.outputs.map(\.lastPathComponent) == ["scan-ocr-2.pdf"] && r.notes.count == 1, "batch: \(r.outputs.map(\.lastPathComponent)) \(r.notes)")
            check(PDFOCR.supportedLanguages(accurate: true).contains("en-US") && !PDFOCR.supportedLanguages(accurate: false).isEmpty, "languages")
            check(PDFOCR.request(PDFOCROptions()).automaticallyDetectsLanguage && PDFOCR.request(PDFOCROptions()).recognitionLevel == .accurate, "defaults: automatic, accurate")
        }
    }

    private static func testPDFScanning() {
        withPDFTemp { dir in
            let two = dir.appendingPathComponent("two.png")
            writeImage([twoToneImage(200, 100)], two, .png)
            let page = try PDFScan.pages(from: two)[0]
            check(page.size == CGSize(width: 200, height: 100) && page.displaySize == page.size, "natural size")
            let photo = dir.appendingPathComponent("photo.jpg")
            writeImage([twoToneImage(3000, 4000)], photo, .jpeg)
            check(try PDFScan.pages(from: photo)[0].size == CGSize(width: 631.5, height: 842), "huge photos become page sized")

            // Rotation is clockwise: the left (red) half ends up on top. Crop is in displayed points.
            var p = page
            p.rotation = 90
            if let r = PDFScan.image(p) {
                check(r.size == CGSize(width: 100, height: 200) && isReddish(rgb(r.image, x: 0.5, y: 0.25)) && isBluish(rgb(r.image, x: 0.5, y: 0.75)), "rotated")
            } else { check(false, "rotate failed") }
            p.crop = PDFMargins(top: 100)
            if let r = PDFScan.image(p) {
                check(r.size == CGSize(width: 100, height: 100) && isBluish(rgb(r.image, x: 0.5, y: 0.1)) && isBluish(rgb(r.image, x: 0.5, y: 0.9)), "top half cut away")
            } else { check(false, "crop failed") }

            let session = PDFScanSession()
            check(session.pages.isEmpty && !session.dirty && !session.scanner.isRunning, "a new session is idle")
            try session.add(file: two)
            try session.add(bytes(photo), isPDF: false)
            let doc = makePDF(dir, "devicescan.pdf", ["Scanned A", "Scanned B"])
            try session.add(bytes(doc), isPDF: true)
            check(session.pages.count == 4 && session.dirty, "pages from files, images and scanned PDFs: \(session.pages.count)")
            expectThrow("junk from a device") { try session.add(Data("junk".utf8), isPDF: false) }
            expectThrow("junk PDF") { try session.add(Data("junk".utf8), isPDF: true) }
            let ids = session.pages.map(\.id)
            session.move(ids[0], by: 1)
            check(session.pages.map(\.id) == [ids[1], ids[0], ids[2], ids[3]], "move")
            session.drop(ids[0], on: ids[1])
            check(session.pages.map(\.id) == ids, "drag and drop")
            session.setCrop(PDFMargins(left: 100), for: ids[0])
            session.rotate(ids[0], by: 90)
            check(session.pages[0].crop == PDFMargins(top: 100) && session.pages[0].rotation == 90, "the crop turns with the page: \(session.pages[0].crop)")
            session.rotate(ids[0], by: 270)
            check(session.pages[0].crop == PDFMargins(left: 100) && session.pages[0].rotation == 0, "…and back")
            session.rotate(ids[0], by: 90)
            check(session.thumbnail(session.pages[0])?.size == NSSize(width: 100, height: 100), "thumbnail shows the result")
            session.remove(ids[1])
            session.selection = ids[3]
            session.remove(ids[3])
            check(session.pages.count == 2 && session.selection == ids[2], "delete keeps a neighbour selected")

            let folder = dir.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let saved = try PDFScan.export(session.pages, to: folder, name: "Scan test", ocr: nil)
            check(saved.output.lastPathComponent == "Scan test.pdf" && saved.output.deletingLastPathComponent().path == folder.path, "saved in the folder")
            check(withPDF(saved.output) { d in (0..<d.pageCount).map { d.page(at: $0)!.bounds(for: .mediaBox).size } }
                    == [CGSize(width: 100, height: 100), CGSize(width: 300, height: 400)], "rotated + cropped page sizes")
            check(isBluish(pixelOf(saved.output, x: 0.5, y: 0.5)), "cropped content")
            check(try PDFScan.export(session.pages, to: folder, name: "Scan test", ocr: nil).output.lastPathComponent == "Scan test-2.pdf", "never overwrites")
            check(PDFScan.defaultName(Date(timeIntervalSince1970: 0)).hasPrefix("Scan 19"), "dated name")

            let words = dir.appendingPathComponent("words.png")
            writeImage([textImage(["Marmalade invoice number"])], words, .png)
            let searchable = try PDFScan.export(try PDFScan.pages(from: words), to: folder, name: "Inv", ocr: PDFOCROptions())
            check(searchable.output.lastPathComponent == "Inv.pdf" && pageTexts(searchable.output).first?.localizedCaseInsensitiveContains("marmalade") == true, "auto-OCR: \(pageTexts(searchable.output))")
            let silent = try PDFScan.export([page], to: folder, name: "Colours", ocr: PDFOCROptions())
            check(silent.note?.contains("No text") == true && FS.exists(silent.output.path), "OCR finding nothing still saves the scan")
            expectThrow("nothing captured") { _ = try PDFScan.export([], to: folder, ocr: nil) }

            // Through the job queue: onto the Shelf, session clean afterwards.
            let shelf = ShelfModel(), store = PDFStore(shelf: shelf)
            let model = PDFStudioModel(store: store)
            check(!model.hasUnsavedWork, "nothing yet")
            let scan = model.scanSession
            scan.folder = folder; scan.makeSearchable = false
            try scan.add(file: two)
            check(model.hasUnsavedWork, "captured pages are unsaved work")
            model.saveScan(scan)
            check(waitUntil(timeout: 20) { store.running == nil }, "saved")
            check(shelf.shelf.count == 1 && !scan.dirty && !model.hasUnsavedWork, "shelved and clean: \(shelf.shelf.map(\.name))")
            store.studioTool = .merge
            model.toolChanged()
            model.shutdown()
            check(!scan.scanner.isRunning && scan.scanner.scanners.isEmpty, "no scanner browsing unless asked")
        }
    }

    private static func pixelOf(_ url: URL, x: Double, y: Double) -> (Int, Int, Int) {
        withPDF(url) { d in PDFRender.image(d.page(at: 0)!, dpi: 72).map { rgb($0, x: x, y: y) } ?? (-1, -1, -1) } ?? (-1, -1, -1)
    }

    private static func longHTML(_ extra: String = "") -> String {
        var html = "<html><head><meta charset='utf-8'><title>Reading List</title><style>body{font:14px Helvetica}</style></head><body><h1>Opening heading</h1>\(extra)"
        for i in 1...120 { html += "<p>Entry number \(i) in the list.</p>" }
        return html + "<p>Closing marker</p></body></html>"
    }

    private static func testPDFHTMLFile() {
        withPDFTemp { dir in
            writeImage([twoToneImage(200, 100)], dir.appendingPathComponent("chart.png"), .png)
            let page = dir.appendingPathComponent("notes.html")
            try longHTML("<img src='chart.png' style='width:200px;height:100px'>").write(to: page, atomically: true, encoding: .utf8)
            let before = bytes(page)
            let out = try PDFHTML.convert(.file(page), PDFHTMLOptions())
            check(out.lastPathComponent == "notes.pdf" && bytes(page) == before, "saved beside the file")
            let texts = pageTexts(out)
            check(texts.count >= 3, "paginated: \(texts.count) pages")
            check(texts.first?.contains("Opening heading") == true && texts.last?.contains("Closing marker") == true, "all the content, as text")
            check((1...120).allSatisfy { n in texts.joined(separator: "\n").contains("Entry number \(n) in") }, "nothing lost between pages")
            let size = withPDF(out) { $0.page(at: 0)!.bounds(for: .mediaBox).size } ?? .zero
            check(abs(size.width - 595.28) < 1 && abs(size.height - 841.89) < 1, "A4: \(size)")
            check(withPDF(out) { d -> Bool in
                guard let image = PDFRender.image(d.page(at: 0)!, dpi: 72) else { return false }
                var red = false
                for y in stride(from: 0.05, to: 0.4, by: 0.01) where isReddish(rgb(image, x: 0.15, y: y)) { red = true }
                return red
            } == true, "a picture next to the file is included")
            check(darkPixels(out, page: 0, region: CGRect(x: 0, y: 0, width: 0.05, height: 1)) == 0, "left margin respected")

            let letter = try PDFHTML.convert(.file(page), PDFHTMLOptions(pageSize: .letter, landscape: true, margin: 18))
            check(letter.lastPathComponent == "notes-2.pdf", "second run gets -2")
            let ls = withPDF(letter) { $0.page(at: 0)!.bounds(for: .mediaBox).size } ?? .zero
            check(abs(ls.width - 792) < 1 && abs(ls.height - 612) < 1, "Letter landscape: \(ls)")
            expectThrow("margins larger than the page") { _ = try PDFHTML.convert(.file(page), PDFHTMLOptions(margin: 400)) }
            expectThrow("missing file") { _ = try PDFHTML.convert(.file(dir.appendingPathComponent("gone.html")), PDFHTMLOptions(), timeout: 10) }
            // From a background thread, as the job queue runs it.
            var queued: Result<PDFJobResult, Error>?
            let store = PDFStore(shelf: ShelfModel())
            store.addFiles([page])
            check(store.files == [page], "HTML files queue")
            store.start(PDFRequest(operation: .htmlToPDF(PDFHTMLOptions()), inputs: [page])) { queued = $0 }
            check(waitUntil(timeout: 30) { queued != nil } && store.shelf.shelf.map(\.name) == ["notes-3.pdf"], "job queue: \(store.shelf.shelf.map(\.name))")
        }
    }

    private static func testPDFHTMLOffline() {
        guard let server = LoopbackServer(pages: ["/pixel": "x", "/next": "<p>fetched</p>"]) else {
            return check(false, "couldn't start the loopback server")
        }
        defer { server.stop() }
        withPDFTemp { dir in
            let base = "http://127.0.0.1:\(server.port)"
            let page = dir.appendingPathComponent("sneaky.html")
            try """
            <html><head><link rel="stylesheet" href="\(base)/style.css"><script src="\(base)/script.js"></script></head>
            <body><p>Local content only</p><img src="\(base)/pixel"><iframe src="\(base)/frame"></iframe>
            <script>
              fetch('\(base)/fetch').catch(function(){});
              try { new WebSocket('ws://127.0.0.1:\(server.port)/socket'); } catch (e) {}
              var x = new XMLHttpRequest(); x.open('GET', '\(base)/xhr'); x.send();
              setTimeout(function(){ window.location = '\(base)/next'; }, 20);
            </script></body></html>
            """.write(to: page, atomically: true, encoding: .utf8)
            let out = try PDFHTML.convert(.file(page), PDFHTMLOptions())
            _ = waitUntil(timeout: 0.7) { false }
            check(pageTexts(out).first?.contains("Local content only") == true, "converted the local page: \(pageTexts(out))")
            check(pageTexts(out).first?.contains("fetched") == false, "never navigated away")
            check(server.requests.isEmpty, "a local file makes no network requests: \(server.requests)")
        }
    }

    private static func testPDFHTMLWeb() {
        check(PDFHTML.webURL(from: "example.com")?.absoluteString == "https://example.com", "https assumed")
        check(PDFHTML.webURL(from: " http://example.com/a?b=1 ")?.absoluteString == "http://example.com/a?b=1", "http kept")
        check(PDFHTML.webURL(from: "localhost:8080/x")?.absoluteString == "https://localhost:8080/x", "host with port")
        for bad in ["", "   ", "file:///etc/hosts", "javascript:alert(1)", "ftp://example.com", "mailto:a@b.com", "not a url", "https://", "word", "data:text/html,hi"] {
            check(PDFHTML.webURL(from: bad) == nil, "rejects “\(bad)”: \(String(describing: PDFHTML.webURL(from: bad)))")
        }
        check(PDFHTML.fileName(title: "A/B: report\n", url: URL(string: "https://x.org")!) == "A B  report", "safe name: \(PDFHTML.fileName(title: "A/B: report\n", url: URL(string: "https://x.org")!))")
        check(PDFHTML.fileName(title: "  ", url: URL(string: "https://x.org/p")!) == "x.org", "falls back to the host")
        check(PDFHTML.fileName(title: "../..", url: URL(string: "https://x.org")!).hasPrefix(".") == false, "no hidden or parent names")

        guard let server = LoopbackServer(pages: ["/article": longHTML("<p>Served over the loopback</p>")]) else {
            return check(false, "couldn't start the loopback server")
        }
        defer { server.stop() }
        withPDFTemp { dir in
            let saved = ProcessInfo.processInfo.environment["VERSACE_DOWNLOADS_DIR"]
            setenv("VERSACE_DOWNLOADS_DIR", dir.path, 1)
            defer { if let saved { setenv("VERSACE_DOWNLOADS_DIR", saved, 1) } else { unsetenv("VERSACE_DOWNLOADS_DIR") } }
            let store = PDFStore(shelf: ShelfModel())
            store.webAddress = "file:///etc/hosts"
            store.convertWebPage()
            check(store.running == nil && store.toast?.isError == true && server.requests.isEmpty, "a bad address does nothing")
            store.webAddress = "http://127.0.0.1:\(server.port)/article"
            check(server.requests.isEmpty, "typing an address loads nothing")
            store.convertWebPage()
            check(waitUntil(timeout: 30) { store.running == nil }, "converted")
            let out = store.shelf.shelf.first?.url
            check(server.requests.first == "/article", "fetched when asked: \(server.requests)")
            check(out?.lastPathComponent == "Reading List.pdf" && out?.deletingLastPathComponent().path == dir.path, "named after the title, in Downloads: \(String(describing: out))")
            check(out.map { pageTexts($0).first?.contains("Served over the loopback") == true } == true, "content")

            do {
                _ = try PDFHTML.convert(.web(URL(string: "http://127.0.0.1:\(server.port)/missing")!), PDFHTMLOptions(), timeout: 15)
                check(false, "a 404 must fail")
            } catch { check(error.localizedDescription.contains("404"), "HTTP error reported: \(error.localizedDescription)") }
            expectThrow("nobody listening") { _ = try PDFHTML.convert(.web(URL(string: "http://127.0.0.1:1/")!), PDFHTMLOptions(), timeout: 15) }
            let ctx = PDFJobContext()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { ctx.cancel() }
            expectPDFError(.cancelled, "cancel while loading") {
                _ = try PDFHTML.convert(.web(URL(string: "http://127.0.0.1:\(server.port)/article")!), PDFHTMLOptions(), ctx: ctx)
            }
            check(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["Reading List.pdf"], "failures leave nothing behind")
        }
    }

    private static func testPDFMacShell() {
        func u(_ n: String) -> URL { URL(fileURLWithPath: "/tmp/\(n)") }
        check(PDFFileKind.of(u("a.HTML")) == .html && PDFFileKind.of(u("a.htm")) == .html, "HTML kind")
        check(PDFTool.suggestions(for: [u("a.html")]) == [.htmlToPDF] && PDFTool.suggestions(for: [u("a.pdf")]).contains(.ocr), "suggestions")
        check(PDFTool.scan.needsStudio && PDFTool.scan.minFiles == 0 && !PDFTool.htmlToPDF.needsStudio && PDFTool.ocr.runsInOneClick, "tool model")
        check(ShelfPDFAction.actions(for: [u("a.pdf")]).contains(.ocr) && !ShelfPDFAction.actions(for: [u("a.pdf"), u("b.pdf")]).contains(.ocr), "Shelf OCR for one PDF")
        let store = PDFStore(shelf: ShelfModel())
        var opened: [PDFTool] = []
        store.onOpenStudio = { opened.append(store.studioTool) }
        store.activate(.htmlToPDF)
        check(store.tool == .htmlToPDF && opened.isEmpty, "HTML with no file shows the address field")
        store.activate(.scan)
        check(opened == [.scan], "Scan opens the Studio")
        let info = Bundle.main.infoDictionary
        check((info?["NSAppTransportSecurity"] as? [String: Any])?["NSAllowsArbitraryLoadsInWebContent"] as? Bool == true, "Info.plist lets web content load http")
    }
}
