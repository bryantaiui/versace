import AppKit
import Foundation
import PDFKit

/// PDF Studio tests: annotations, flattening, forms, signatures, compare, the editing sessions and the window.
extension SelfTest {
    static let pdfStudioTests: [(String, () -> Void)] = [
        ("testPDFAnnotationsStayEditable", testPDFAnnotations),
        ("testPDFFlattenAnnotations", testPDFFlatten),
        ("testPDFFormWidgetRoundTrip", testPDFForms),
        ("testPDFFieldDetectionOnAFlatForm", testPDFDetection),
        ("testPDFSignatureLibrary", testPDFSignatures),
        ("testPDFCompareTextAndVisualDiff", testPDFCompareDiffs),
        ("testPDFEditSessionPointerAndUndo", testPDFEditing),
        ("testPDFEditorViewMouseAndKeys", testPDFEditorView),
        ("testPDFSignaturePadStrokes", testPDFSignaturePad),
        ("testPDFOrganizeSession", testPDFOrganizing),
        ("testPDFCropHandleMath", testPDFCropHandles),
        ("testPDFStudioWindowAndRouting", testPDFStudioWindow),
        ("testPDFOutputsCarryNoUserName", testPDFPrivacy),
    ]

    private static func solidStamp(_ w: Int = 80, _ h: Int = 40) -> PDFStampImage { PDFStampImage(image: twoToneImage(w, h))! }

    private static func pixel(_ url: URL, _ page: Int, x: Double, y: Double) -> (Int, Int, Int) {
        // x, y: fractions of the displayed page, y from the top.
        withPDF(url) { d in
            guard let p = d.page(at: page), let img = PDFRender.image(p, dpi: 72) else { return (-1, -1, -1) }
            return rgb(img, x: x, y: y)
        } ?? (-1, -1, -1)
    }

    private static func annotationTypes(_ url: URL, _ page: Int = 0) -> [String] {
        withPDF(url) { d in (d.page(at: page)?.annotations ?? []).compactMap(\.type) } ?? []
    }

    /// One of every kind of edit on a 300×400 page.
    private static func sampleItems(page: Int) -> [PDFEditItem] {
        [
            PDFEditItem(page: page, rect: CGRect(x: 20, y: 340, width: 200, height: 30), content: .text("Typed note", size: 18, font: .helvetica, color: .black)),
            PDFEditItem(page: page, rect: CGRect(x: 20, y: 260, width: 60, height: 40), content: .shape(.rectangle, stroke: .black, fill: .red, width: 2)),
            PDFEditItem(page: page, rect: CGRect(x: 120, y: 260, width: 60, height: 40), content: .shape(.ellipse, stroke: .black, fill: .blue, width: 2)),
            PDFEditItem.line(page: page, from: CGPoint(x: 20, y: 220), to: CGPoint(x: 200, y: 220), arrow: true, color: .black, width: 6),
            PDFEditItem.ink(page: page, strokes: [[CGPoint(x: 20, y: 170), CGPoint(x: 100, y: 170), CGPoint(x: 200, y: 170)]], color: .black, width: 6),
            PDFEditItem(page: page, rect: CGRect(x: 60, y: 60, width: 120, height: 60), content: .image(solidStamp())),
        ]
    }

    private static func checkSampleLook(_ url: URL, _ label: String, line: Int = #line) {
        func at(_ x: Double, _ y: Double) -> (Int, Int, Int) { pixel(url, 0, x: x / 300, y: 1 - y / 400) }
        func dark(_ c: (Int, Int, Int)) -> Bool { c.0 < 100 && c.1 < 100 && c.2 < 100 }
        check(isReddish(at(50, 280)), "\(label): rectangle fill", line: line)
        check(isBluish(at(150, 280)), "\(label): ellipse fill", line: line)
        check(dark(at(100, 220)), "\(label): line", line: line)
        check(dark(at(60, 170)), "\(label): ink", line: line)
        check(isReddish(at(80, 90)) && isBluish(at(160, 90)), "\(label): image, upright", line: line)
        check(darkPixels(url, page: 0, region: CGRect(x: 0.05, y: 0.84, width: 0.6, height: 0.1)) > 30, "\(label): text", line: line)
    }

    private static func testPDFAnnotations() {
        withPDFTemp { dir in
            let src = makePDF(dir, "form.pdf", ["", ""])
            let before = bytes(src)
            let out = try PDFEngineAnnotate.export(src, PDFEditPlan(items: sampleItems(page: 0)))
            check(out.lastPathComponent == "form-edited.pdf" && bytes(src) == before, "saved beside, input untouched")
            check(annotationTypes(out) == ["FreeText", "Square", "Circle", "Line", "Ink", "Stamp"], "editable subtypes: \(annotationTypes(out))")
            check(annotationTypes(out, 1).isEmpty, "only the edited page")
            checkSampleLook(out, "editable")
            check(withPDF(out) { d in d.page(at: 0)!.annotations.first?.contents } == "Typed note", "text content kept")

            // Removing an existing annotation.
            let removed = try PDFEngineAnnotate.export(out, PDFEditPlan(removed: [PDFAnnotationKey(page: 0, index: 1)]))
            check(annotationTypes(removed) == ["FreeText", "Circle", "Line", "Ink", "Stamp"], "removed: \(annotationTypes(removed))")
            expectThrow("nothing changed") { _ = try PDFEngineAnnotate.export(src, PDFEditPlan()) }
            expectThrow("page out of range") { _ = try PDFEngineAnnotate.export(src, PDFEditPlan(items: sampleItems(page: 7))) }
        }
    }

    private static func testPDFFlatten() {
        withPDFTemp { dir in
            let linked = dir.appendingPathComponent("linked.pdf")
            let plain = makePDF(dir, "plain.pdf", ["Body text", ""])
            check(withPDF(plain) { d -> Bool in
                let web = PDFAnnotation(bounds: CGRect(x: 240, y: 10, width: 40, height: 20), forType: .link, withProperties: nil)
                web.action = PDFActionURL(url: URL(string: "https://example.com/")!)
                web.userName = nil
                d.page(at: 0)!.addAnnotation(web)
                return d.write(to: linked)
            } == true, "fixture")
            let out = try PDFEngineAnnotate.export(linked, PDFEditPlan(items: sampleItems(page: 0), flatten: true))
            check(annotationTypes(out) == ["Link"], "everything but links is flattened: \(annotationTypes(out))")
            let text = pageTexts(out).first ?? ""
            check(text.contains("Typed note") && text.contains("Body text"), "flattened text is page text: \(text)")
            check(withPDF(out) { d -> Bool in d.page(at: 0)!.displaysAnnotations = false; return true } == true, "…")
            checkSampleLook(out, "flattened")

            // Flattening previously saved (editable) annotations, with nothing new.
            let editable = try PDFEngineAnnotate.export(plain, PDFEditPlan(items: sampleItems(page: 0)))
            let later = try PDFEngineAnnotate.export(editable, PDFEditPlan(flatten: true))
            check(annotationTypes(later).isEmpty, "reloaded annotations flatten too")
            checkSampleLook(later, "flattened later")

            // Rotated page with an offset media box: pictures stay upright and land where they were put.
            let odd = makePDF(dir, "odd.pdf", [""], box: CGRect(x: 40, y: 30, width: 300, height: 400))
            let turned = try PDFEngineCore.rotate(odd, degrees: 90, scope: .all)
            let session = try PDFEditSession(url: turned)
            check(session.visualSize == CGSize(width: 400, height: 300), "displayed size is rotated")
            let visual = CGRect(x: 40, y: 180, width: 160, height: 80)                   // upper left, as seen
            let item = PDFEditItem(page: 0, rect: visual.applying(session.toPage), content: .image(solidStamp()))
            for flat in [false, true] {
                let r = try PDFEngineAnnotate.export(turned, PDFEditPlan(items: [item], flatten: flat))
                let left = pixel(r, 0, x: 80.0 / 400, y: 1 - 220.0 / 300), right = pixel(r, 0, x: 160.0 / 400, y: 1 - 220.0 / 300)
                check(isReddish(left) && isBluish(right), "rotated page, flatten=\(flat): \(left) \(right)")
                check(darkPixels(r, page: 0, region: CGRect(x: 0.6, y: 0, width: 0.4, height: 0.5)) == 0, "nothing elsewhere")
            }
        }
    }

    private static func newField(_ kind: PDFFieldKind, _ name: String, _ rect: CGRect, value: String = "", checked: Bool = false,
                                 options: [String] = ["One", "Two"]) -> PDFEditItem {
        PDFEditItem(page: 0, rect: rect, content: .field(PDFNewField(kind: kind, name: name, value: value, options: options, checked: checked)))
    }

    private static func testPDFForms() {
        withPDFTemp { dir in
            let src = makePDF(dir, "blank.pdf", [""])
            let plan = PDFEditPlan(items: [
                newField(.text, "student", CGRect(x: 30, y: 340, width: 150, height: 22), value: "Ada"),
                newField(.checkbox, "agree", CGRect(x: 30, y: 300, width: 16, height: 16), checked: true),
                newField(.radio, "size", CGRect(x: 30, y: 260, width: 16, height: 16), value: "small", checked: true),
                newField(.radio, "size", CGRect(x: 70, y: 260, width: 16, height: 16), value: "large"),
                newField(.dropdown, "colour", CGRect(x: 30, y: 220, width: 120, height: 22), value: "Two"),
                newField(.list, "day", CGRect(x: 30, y: 130, width: 120, height: 60), value: "One"),
            ], suffix: "-form")
            let made = try PDFEngineAnnotate.export(src, plan)
            check(made.lastPathComponent == "blank-form.pdf", "name")
            let fields = withPDF(made) { PDFEngineAnnotate.formFields($0) } ?? []
            check(fields.map(\.name) == ["student", "agree", "size", "size", "colour", "day"], "names in reading order: \(fields.map(\.name))")
            guard fields.count == 6 else { return check(false, "expected 6 widgets, got \(fields.count)") }
            check(fields[0].kind == .text(multiline: false) && fields[0].text == "Ada", "text value \(fields[0])")
            check(fields[1].kind == .checkbox && fields[1].checked, "checkbox on")
            check(fields[2].kind == .radio && fields[2].checked && !fields[3].checked, "radio choice saved: \(fields[2].checked) \(fields[3].checked)")
            check(fields[4].kind == .choice(options: ["One", "Two"], isList: false) && fields[4].text == "Two", "dropdown \(fields[4])")
            check(fields[5].kind == .choice(options: ["One", "Two"], isList: true) && fields[5].text == "One", "list \(fields[5])")
            check(darkPixels(made, page: 0, region: CGRect(x: 0.09, y: 0.74, width: 0.07, height: 0.06)) > 8, "checkbox is visible")
            check(darkPixels(made, page: 0, region: CGRect(x: 0.22, y: 0.64, width: 0.08, height: 0.06)) > 8, "empty radio outline is printed")

            // Fill the saved form.
            let session = try PDFEditSession(url: made)
            check(session.fields.count == 6 && !session.dirty, "session sees the fields")
            session.setValue(.text("Grace Hopper"), for: session.fields[0])
            session.setValue(.checked(false), for: session.fields[1])
            session.setValue(.checked(true), for: session.fields[3])
            session.setValue(.text("One"), for: session.fields[4])
            check(session.value(of: session.fields[2]) == .checked(false), "choosing one radio clears its group")
            check(session.dirty && session.canSave, "dirty")
            let filled = try PDFEngineAnnotate.export(made, session.plan(suffix: "-filled"))
            let after = withPDF(filled) { PDFEngineAnnotate.formFields($0) } ?? []
            guard after.count == 6 else { return check(false, "filled form lost fields") }
            check(after[0].text == "Grace Hopper", "text \(after[0].text)")
            check(!after[1].checked, "unchecked")
            check(!after[2].checked && after[3].checked, "radio moved: \(after[2].checked) \(after[3].checked)")
            check(after[4].text == "One", "choice")

            var flat = session.plan(suffix: "-flat")
            flat.flatten = true
            let flattened = try PDFEngineAnnotate.export(made, flat)
            check(annotationTypes(flattened).isEmpty, "no widgets after flattening")
            check(pageTexts(flattened).first?.contains("Grace Hopper") == true, "value is part of the page: \(pageTexts(flattened))")
            check(darkPixels(flattened, page: 0, region: CGRect(x: 0.245, y: 0.655, width: 0.03, height: 0.025)) > 8, "selected radio dot flattened")

            // Undo brings every value back and the session becomes clean.
            while session.canUndo { session.undo() }
            check(!session.dirty && session.value(of: session.fields[0]) == .text("Ada"), "undo to the original values")
            session.setValue(.text("x"), for: session.fields[0]); session.setValue(.text("Ada"), for: session.fields[0])
            check(!session.dirty, "typing the original value back is no change")
        }
    }

    private static func testPDFDetection() {
        withPDFTemp { dir in
            let form = makePDF(dir, "flat.pdf", [""], box: CGRect(x: 0, y: 0, width: 612, height: 792)) { c, _ in
                c.setStrokeColor(CGColor(gray: 0, alpha: 1)); c.setLineWidth(1)
                drawText(c, "Name:", at: CGPoint(x: 60, y: 700), size: 14)
                c.move(to: CGPoint(x: 110, y: 698)); c.addLine(to: CGPoint(x: 330, y: 698)); c.strokePath()
                drawText(c, "Date: ______________", at: CGPoint(x: 60, y: 660), size: 14)
                c.stroke(CGRect(x: 60, y: 600, width: 14, height: 14))
                drawText(c, "I agree", at: CGPoint(x: 82, y: 602), size: 14)
                c.stroke(CGRect(x: 60, y: 520, width: 240, height: 28))
                drawText(c, "[ ] Subscribe", at: CGPoint(x: 60, y: 480), size: 14)
                drawText(c, "This is an ordinary paragraph of text that is not a form field at all.", at: CGPoint(x: 60, y: 400), size: 14)
            }
            let found = try PDFEngineAnnotate.detectFields(form, page: 0)
            func has(_ kind: PDFFieldKind, near p: CGPoint) -> Bool {
                found.contains { item in
                    guard case .field(let f) = item.content else { return false }
                    return f.kind == kind && item.rect.insetBy(dx: -8, dy: -8).contains(p)
                }
            }
            let summary = found.map { "\($0.rect.integral)" }
            check(has(.text, near: CGPoint(x: 220, y: 706)), "writing line → text field: \(summary)")
            check(has(.text, near: CGPoint(x: 150, y: 666)), "underscores → text field: \(summary)")
            check(has(.checkbox, near: CGPoint(x: 67, y: 607)), "empty square → checkbox: \(summary)")
            check(has(.text, near: CGPoint(x: 180, y: 534)), "empty box → text field: \(summary)")
            check(has(.checkbox, near: CGPoint(x: 66, y: 485)), "[ ] → checkbox: \(summary)")
            check(!found.contains { $0.rect.intersects(CGRect(x: 60, y: 396, width: 480, height: 16)) }, "paragraph ignored: \(summary)")
            check(found.count == 5, "exactly the five: \(summary)")

            // Proposals are only added when accepted, with unique names, and existing fields aren't proposed again.
            let session = try PDFEditSession(url: form)
            session.proposals = found
            check(session.items.isEmpty && !session.dirty, "proposals change nothing")
            session.accept(found[0])
            check(session.items.count == 1 && session.proposals.count == 4, "accept one")
            session.acceptAllProposals()
            let names = session.items.compactMap { if case .field(let f) = $0.content { f.name } else { nil } }
            check(names.count == 5 && Set(names).count == 5 && session.proposals.isEmpty, "unique names \(names)")
            let saved = try PDFEngineAnnotate.export(form, session.plan(suffix: "-form"))
            check(try PDFEngineAnnotate.detectFields(saved, page: 0).isEmpty, "already has fields there")
            check(try PDFEngineAnnotate.detectFields(makePDF(dir, "empty.pdf", [""]), page: 0).isEmpty, "blank page → nothing")
        }
    }

    private static func testPDFSignatures() {
        withPDFTemp { dir in
            let store = PDFSignatureStore(dir: dir.appendingPathComponent("signatures"))
            check(store.list().isEmpty, "empty library (and no folder needed yet)")
            let strokes = [[CGPoint(x: 100, y: 50), CGPoint(x: 160, y: 120), CGPoint(x: 220, y: 60), CGPoint(x: 300, y: 100)]]
            guard let drawn = PDFSignatureImage.render(strokes, canvas: CGSize(width: 520, height: 200)) else {
                return check(false, "drawn signature failed")
            }
            check(drawn.width < 700 && drawn.width > 550 && drawn.height < 260, "trimmed to the ink: \(drawn.width)×\(drawn.height)")
            check(PDFSignatureImage.render([], canvas: CGSize(width: 10, height: 10)) == nil, "nothing drawn → nothing")
            check(PDFSignatureImage.smoothPath([CGPoint(x: 1, y: 1)]).boundingBox.width > 0, "a dot is visible")
            let first = try store.save(drawn)
            let mode = (try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int) ?? 0
            check(mode & 0o777 == 0o600, "private file: \(String(mode, radix: 8))")

            // A scanned signature: black ink on off-white paper.
            let paper = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            paper.setFillColor(CGColor(srgbRed: 0.93, green: 0.92, blue: 0.9, alpha: 1)); paper.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
            paper.setFillColor(CGColor(srgbRed: 0.05, green: 0.05, blue: 0.1, alpha: 1)); paper.fill(CGRect(x: 80, y: 80, width: 140, height: 30))
            let scan = dir.appendingPathComponent("scan.png")
            writeImage([paper.makeImage()!], scan, .png)
            Thread.sleep(forTimeInterval: 0.005)
            let second = try store.importImage(scan)
            check(store.list() == [second, first].map(\.standardizedFileURL) || store.list().map(\.lastPathComponent) == [second, first].map(\.lastPathComponent), "newest first")
            if let stamp = PDFStampImage(png: bytes(second)), let image = stamp.image {
                check(image.width == 148 && image.height == 38, "paper trimmed away: \(image.width)×\(image.height)")
                var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
                px.withUnsafeMutableBytes { b in
                    CGContext(data: b.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                        .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
                check(px[3] == 0, "paper is transparent")
                check(px[(19 * image.width + 74) * 4 + 3] > 240, "ink is opaque")
            } else { check(false, "imported signature unreadable") }
            let blank = dir.appendingPathComponent("blank.png")
            let white = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            white.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); white.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            writeImage([white.makeImage()!], blank, .png)
            expectThrow("blank paper") { _ = try store.importImage(blank) }

            let ui = PDFStore(shelf: ShelfModel())
            ui.signatureStore = store
            check(ui.signatures.isEmpty, "not read until asked")
            ui.reloadSignatures()
            check(ui.signatures.count == 2, "listed")
            ui.addSignatureFromDevice(bytes(scan), isPDF: false)
            check(ui.signatures.count == 3, "device import")
            ui.addSignatureFromDevice(Data("junk".utf8), isPDF: false)
            check(ui.signatures.count == 3 && ui.toast?.isError == true, "bad import reported")
            ui.deleteSignature(ui.signatures[0])
            check(ui.signatures.count == 2, "deleted")
            store.delete(scan)
            check(FS.exists(scan.path), "delete only touches the signature folder")
        }
    }

    private static func testPDFCompareDiffs() {
        let d = PDFCompare.textDiff("alpha\nbeta\ngamma", "alpha\nBETA\ngamma\ndelta")
        check(d.added == ["BETA", "delta"] && d.removed == ["beta"], "text diff: \(d)")
        check(PDFCompare.textDiff("a\n\n  b  ", "a\nb").added.isEmpty, "blank lines and spacing ignored")
        withPDFTemp { dir in
            let a = makePDF(dir, "a.pdf", ["Same page", "Old wording", "Third"])
            let b = makePDF(dir, "b.pdf", ["Same page", "New wording", "Third", "Extra"]) { c, i in
                if i == 2 { c.fill(CGRect(x: 200, y: 40, width: 50, height: 50)) }
            }
            let same = try PDFCompare.compare(a, a)
            check(same.count == 3 && same.allSatisfy(\.identical), "a file equals itself: \(same.map(\.summary))")
            let r = try PDFCompare.compare(a, b)
            guard r.count == 4 else { return check(false, "expected 4 page results") }
            check(r[0].identical && r[0].summary == "Identical", "page 1 same")
            check(r[1].added == ["New wording"] && r[1].removed == ["Old wording"] && r[1].changed > 0, "page 2 text: \(r[1].summary)")
            check(r[2].added.isEmpty && r[2].removed.isEmpty && r[2].changed > 0.015 && r[2].changed < 0.03, "page 3 picture only: \(r[2].changed)")
            check(!r[3].inFirst && r[3].inSecond && r[3].summary == "Only in the second file", "extra page")

            // The highlight marks the changed area and nothing else.
            let da = PDFDocument(url: a)!, db = PDFDocument(url: b)!
            let page = PDFCompare.page(2, da, db, context: PDFCompare.makeContext())
            if let mark = page.highlight {
                func alpha(_ x: Double, _ y: Double) -> Int {
                    var px = [UInt8](repeating: 0, count: mark.width * mark.height * 4)
                    px.withUnsafeMutableBytes { buf in
                        CGContext(data: buf.baseAddress, width: mark.width, height: mark.height, bitsPerComponent: 8, bytesPerRow: mark.width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                            .draw(mark, in: CGRect(x: 0, y: 0, width: mark.width, height: mark.height))
                    }
                    return Int(px[(Int((1 - y / 400) * Double(mark.height)) * mark.width + Int(x / 300 * Double(mark.width))) * 4 + 3])
                }
                check(alpha(225, 65) > 80, "highlight over the new square")
                check(alpha(100, 300) == 0 && alpha(60, 200) == 0, "nothing elsewhere")
            } else { check(false, "no highlight produced") }

            let wide = makePDF(dir, "wide.pdf", ["Same page"], box: CGRect(x: 0, y: 0, width: 400, height: 300))
            check(try PDFCompare.compare(a, wide).first?.sizeDiffers == true, "page size change reported")
            let session = try PDFCompareSession(first: a, second: b)
            check(session.pageCount == 4 && waitUntil(timeout: 10) { session.current?.comparison.index == 0 }, "session renders page 1")
            session.page = 2
            check(waitUntil(timeout: 10) { session.current?.comparison.index == 2 }, "follows the page")
            session.summarise()
            check(waitUntil(timeout: 10) { session.results != nil } && session.results == r, "summary matches")
        }
    }

    private static func testPDFEditing() {
        withPDFTemp { dir in
            let src = makePDF(dir, "e.pdf", ["", ""])
            let turned = try PDFEngineCore.rotate(src, degrees: 90, scope: .custom("2"))
            for pageIndex in [0, 1] {
                let s = try PDFEditSession(url: turned)
                s.pageIndex = pageIndex
                let size = s.visualSize
                check(size == (pageIndex == 0 ? CGSize(width: 300, height: 400) : CGSize(width: 400, height: 300)), "visual size p\(pageIndex)")
                func seen(_ item: PDFEditItem) -> CGRect { item.rect.applying(s.toVisual) }
                func drag(_ a: CGPoint, _ b: CGPoint) { s.pointerDown(a); s.pointerDragged(b); s.pointerUp(b) }

                s.mode = .rectangle
                drag(CGPoint(x: 50, y: 60), CGPoint(x: 150, y: 120))
                check(s.items.count == 1 && seen(s.items[0]) == CGRect(x: 50, y: 60, width: 100, height: 60), "drawn where dragged (p\(pageIndex)): \(s.items.first.map(seen) ?? .zero)")
                check(s.mode == .rectangle && s.dirty && s.draft == nil, "shape tools stay armed")

                s.mode = .select
                drag(CGPoint(x: 100, y: 90), CGPoint(x: 130, y: 110))
                check(seen(s.items[0]) == CGRect(x: 80, y: 80, width: 100, height: 60), "moved: \(seen(s.items[0]))")
                drag(CGPoint(x: 180, y: 80), CGPoint(x: 220, y: 50))                    // bottom-right handle
                check(seen(s.items[0]) == CGRect(x: 80, y: 50, width: 140, height: 90), "resized: \(seen(s.items[0]))")
                drag(CGPoint(x: 150, y: 100), CGPoint(x: -500, y: 900))
                check(seen(s.items[0]).minX == 0 && seen(s.items[0]).maxY == size.height, "kept on the page")
                s.undo()
                check(seen(s.items[0]) == CGRect(x: 80, y: 50, width: 140, height: 90), "undo the move")
                s.nudge(dx: 1, dy: 0); s.nudge(dx: 1, dy: 0)
                check(seen(s.items[0]).minX == 82, "nudge")
                s.undo()
                check(seen(s.items[0]).minX == 80, "a run of nudges undoes at once")

                // A plain click selects without adding undo history.
                let before = s.canUndo
                s.pointerDown(CGPoint(x: 100, y: 100)); s.pointerUp(CGPoint(x: 100, y: 100))
                check(s.selection == .item(s.items[0].id) && before == s.canUndo, "click selects")
                s.pointerDown(CGPoint(x: 5, y: 5)); s.pointerUp(CGPoint(x: 5, y: 5))
                check(s.selection == nil, "click on empty space deselects")

                s.mode = .text
                s.pointerDown(CGPoint(x: 40, y: 200)); s.pointerUp(CGPoint(x: 40, y: 200))
                check(s.items.count == 2 && s.mode == .select && s.selectedItem?.id == s.items[1].id, "click places text and selects it")
                check(seen(s.items[1]).maxY == 200 && seen(s.items[1]).width == 180, "default text box hangs from the click")
                let id = s.items[1].id
                for t in ["H", "He", "Hey"] { s.update(id, coalescing: "text") { $0.content = .text(t, size: 14, font: .helvetica, color: .black) } }
                s.undo()
                check(s.items[1].content == .text("Text", size: 14, font: .helvetica, color: .black), "typing undoes as one step")

                s.mode = .arrow
                drag(CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 20))
                if case let .line(from, to, arrow, _, _) = s.items.last!.content {
                    let a = PDFEditItem.point(from, in: s.items.last!.rect).applying(s.toVisual)
                    let b = PDFEditItem.point(to, in: s.items.last!.rect).applying(s.toVisual)
                    check(arrow && hypot(a.x - 20, a.y - 20) < 1 && hypot(b.x - 120, b.y - 20) < 1, "arrow endpoints \(a) \(b)")
                } else { check(false, "arrow missing") }
                s.mode = .ink
                drag(CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 40))
                if case .ink(let strokes, _, _) = s.items.last!.content { check(strokes.first?.count == 2, "ink samples") }
                else { check(false, "ink missing") }
                s.mode = .place(solidStamp(200, 50))
                s.pointerDown(CGPoint(x: 100, y: 150)); s.pointerUp(CGPoint(x: 100, y: 150))
                check(abs(seen(s.items.last!).width / seen(s.items.last!).height - 4) < 0.01 && s.mode == .select, "placed picture keeps its shape")
                s.mode = .field(.radio)
                s.pointerDown(CGPoint(x: 100, y: 250)); s.pointerUp(CGPoint(x: 100, y: 250))
                s.mode = .field(.radio)
                s.pointerDown(CGPoint(x: 140, y: 250)); s.pointerUp(CGPoint(x: 140, y: 250))
                let radios = s.items.compactMap { if case .field(let f) = $0.content { f } else { nil } }
                check(radios.count == 2 && radios[0].name == radios[1].name && radios.map(\.value) == ["choice-1", "choice-2"]
                        && radios.map(\.checked) == [true, false], "radios form one group: \(radios)")
                let count = s.items.count
                s.deleteSelection()
                check(s.items.count == count - 1 && s.selection == nil, "delete")
                s.undo()
                check(s.items.count == count, "undo delete")

                check(s.page?.annotations.count == count, "preview mirrors the edits")
                let plan = s.plan(suffix: "-edited")
                let out = try PDFEngineAnnotate.export(turned, plan)
                check(annotationTypes(out, pageIndex).count == count, "all saved")
                s.markSaved(plan)
                check(!s.dirty, "clean after saving")
                while s.canUndo { s.undo() }
                check(s.items.isEmpty && s.page?.annotations.isEmpty == true && s.dirty, "undone to empty (differs from the saved copy)")
            }

            // Existing annotations can be selected and removed.
            let once = try PDFEngineAnnotate.export(src, PDFEditPlan(items: [sampleItems(page: 0)[1]]))
            let s = try PDFEditSession(url: once)
            s.pointerDown(CGPoint(x: 50, y: 280)); s.pointerUp(CGPoint(x: 50, y: 280))
            check(s.selection == .existing(PDFAnnotationKey(page: 0, index: 0)), "select existing")
            s.deleteSelection()
            check(s.removed.count == 1 && s.page?.annotations.first?.shouldDisplay == false, "hidden in the preview")
            s.undo()
            check(s.removed.isEmpty && s.page?.annotations.first?.shouldDisplay == true, "restored")
            expectPDFError(.unreadable("nope.pdf"), "missing file") { _ = try PDFEditSession(url: dir.appendingPathComponent("nope.pdf")) }
        }
    }

    /// Real AppKit events into the page editor, at the view coordinates a person would click.
    private static func testPDFEditorView() {
        withPDFTemp { dir in
            let src = makePDF(dir, "v.pdf", [""])
            let turned = try PDFEngineCore.rotate(src, degrees: 270, scope: .all)
            for url in [src, turned] {
                let s = try PDFEditSession(url: url)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let view = PDFPageEditorView(frame: NSRect(x: 20, y: 30, width: 600, height: 640))
                view.session = s
                window.contentView?.addSubview(view)
                defer { window.close() }
                let (origin, k) = view.layoutInfo
                func event(_ type: NSEvent.EventType, _ page: CGPoint) -> NSEvent {
                    let inView = CGPoint(x: origin.x + page.x * k, y: origin.y + page.y * k)
                    return NSEvent.mouseEvent(with: type, location: view.convert(inView, to: nil), modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                s.mode = .rectangle
                view.mouseDown(with: event(.leftMouseDown, CGPoint(x: 40, y: 50)))
                view.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: 140, y: 110)))
                view.mouseUp(with: event(.leftMouseUp, CGPoint(x: 140, y: 110)))
                let got = s.items.first.map { $0.rect.applying(s.toVisual) } ?? .zero
                check(abs(got.minX - 40) < 0.01 && abs(got.minY - 50) < 0.01 && abs(got.width - 100) < 0.01 && abs(got.height - 60) < 0.01,
                      "a drag in the view draws there (\(url.lastPathComponent)): \(got)")

                // What the view shows matches what is saved.
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: rep)
                let scale = Double(rep.pixelsWide) / 600
                func darkest(_ pageX: ClosedRange<Double>, _ pageY: Double) -> CGFloat {
                    stride(from: pageX.lowerBound, through: pageX.upperBound, by: 0.25).map { x in
                        rep.colorAt(x: Int(Double(origin.x + CGFloat(x) * k) * scale), y: Int((640 - Double(origin.y + CGFloat(pageY) * k)) * scale))?
                            .brightnessComponent ?? 1
                    }.min() ?? 1
                }
                check(darkest(38...44, 80) < 0.4, "the rectangle's left edge is drawn on screen: \(darkest(38...44, 80))")
                check(darkest(70...110, 80) > 0.9, "…and its inside is empty paper")
                s.mode = .select
                view.mouseDown(with: event(.leftMouseDown, CGPoint(x: 60, y: 60)))
                view.mouseUp(with: event(.leftMouseUp, CGPoint(x: 60, y: 60)))
                check(s.selection != nil, "click selects")
                func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = [], _ ch: String = "") {
                    view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, characters: ch,
                                                        charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!)
                }
                key(124, .shift)
                check(abs((s.items.first?.rect.applying(s.toVisual).minX ?? 0) - 50) < 0.01, "⇧→ nudges 10 pt on screen")
                key(51)
                check(s.items.isEmpty, "⌫ deletes")
                key(6, .command, "z")
                check(s.items.count == 1, "⌘Z restores")
                key(53)
                check(s.selection == nil && s.mode == .select, "Esc deselects")
                for mode in [PDFEditSession.Mode.rectangle, .text, .line, .ink, .field(.checkbox)] {
                    s.mode = mode
                    for outside in [CGPoint(x: -200, y: 100), CGPoint(x: 100, y: s.visualSize.height + 60)] {
                        view.mouseDown(with: event(.leftMouseDown, outside))
                        view.mouseUp(with: event(.leftMouseUp, outside))
                    }
                    check(s.items.count == 1 && s.draft == nil, "a click beside the page adds nothing (\(mode))")
                }
            }
        }
    }

    private static func testPDFSignaturePad() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let pad = PDFSignaturePadView(frame: NSRect(x: 40, y: 50, width: 520, height: 200))
        window.contentView?.addSubview(pad)
        var reported: [[CGPoint]] = []
        pad.onChange = { reported = $0 }
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: pad.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        for stroke in [[CGPoint(x: 40, y: 60), CGPoint(x: 120, y: 150), CGPoint(x: 200, y: 60)], [CGPoint(x: 240, y: 100), CGPoint(x: 900, y: -50)]] {
            pad.mouseDown(with: event(.leftMouseDown, stroke[0]))
            for p in stroke.dropFirst() { pad.mouseDragged(with: event(.leftMouseDragged, p)) }
            pad.mouseUp(with: event(.leftMouseUp, stroke[stroke.count - 1]))
        }
        check(reported.count == 2 && reported[0] == [CGPoint(x: 40, y: 60), CGPoint(x: 120, y: 150), CGPoint(x: 200, y: 60)], "strokes recorded in pad coordinates: \(reported)")
        check(reported.last?.last == CGPoint(x: 520, y: 0), "kept inside the pad")
        let image = PDFSignatureImage.render(reported, canvas: pad.bounds.size)
        check(image.map { $0.width > 1300 && $0.height > 340 } == true, "renders to an image: \(String(describing: image.map { ($0.width, $0.height) }))")
        pad.clear()
        check(pad.strokes.isEmpty && reported.isEmpty, "clear")
    }

    private static func testPDFOrganizing() {
        withPDFTemp { dir in
            let a = makePDF(dir, "a.pdf", ["A1", "A2", "A3", "A4"]), b = makePDF(dir, "b.pdf", ["B1"])
            let s = try PDFOrganizeSession(url: a)
            func order() -> [String] { s.items.map { "\($0.source == 0 ? "A" : "B")\($0.page + 1)" } }
            let ids = s.items.map(\.id)
            check(order() == ["A1", "A2", "A3", "A4"] && !s.dirty, "start")
            s.drop([ids[0]], on: ids[2])
            check(order() == ["A2", "A3", "A1", "A4"], "drag forward lands after the target: \(order())")
            s.drop([ids[3]], on: ids[1])
            check(order() == ["A4", "A2", "A3", "A1"], "drag backward lands before: \(order())")
            s.drop([ids[1], ids[2]], on: ids[0])
            check(order() == ["A4", "A1", "A2", "A3"], "several pages move together: \(order())")
            s.move([ids[3]], before: nil)
            check(order() == ["A1", "A2", "A3", "A4"] && !s.dirty && s.canUndo, "back to the start counts as unchanged")
            s.click(ids[1], command: false, shift: false); s.click(ids[3], command: false, shift: true)
            check(s.selection == [ids[1], ids[2], ids[3]], "shift selects a range")
            s.click(ids[2], command: true, shift: false)
            check(s.selection == [ids[1], ids[3]], "command toggles")
            s.deleteSelection()
            check(order() == ["A1", "A3"] && s.selection.isEmpty, "delete: \(order())")
            s.selection = Set(s.items.map(\.id))
            s.deleteSelection()
            check(s.items.count == 2, "the last pages can't be deleted")
            s.selection = [ids[0]]
            s.duplicateSelection()
            check(order() == ["A1", "A1", "A3"] && s.selection.count == 1 && !s.selection.contains(ids[0]), "duplicate")
            s.rotate(by: 90)
            check(s.items.map(\.rotation) == [0, 90, 0], "rotate selection")
            try s.insert(b)
            check(order() == ["A1", "A1", "B1", "A3"] && s.sources == [a, b], "insert after selection: \(order())")
            check(s.label(s.items[2]) == "b · 1", "inserted pages are labelled")
            check(s.thumbnail(s.items[1]).map { $0.size.width > $0.size.height } == true, "thumbnail reflects rotation")
            expectThrow("insert junk") { try s.insert(dir.appendingPathComponent("none.pdf")) }

            let shelf = ShelfModel(), store = PDFStore(shelf: shelf)
            let model = PDFStudioModel(store: store)
            model.saveOrganized(s)
            check(waitUntil(timeout: 20) { store.running == nil }, "saved through the job queue")
            check(shelf.shelf.first.map { pageTexts($0.url) } == ["A1", "A1", "B1", "A3"] && !s.dirty, "output matches the grid and the session is clean")
            s.undo()
            check(order() == ["A1", "A1", "A3"] && s.dirty, "undo insert")
            s.reset()
            check(order() == ["A1", "A1", "B1", "A3"] && !s.dirty, "reset returns to the last save")
        }
    }

    private static func testPDFCropHandles() {
        let size = CGSize(width: 300, height: 400)
        check(PDFCropHandle.topLeft.drag(PDFMargins(), dx: 10, dy: 20, size: size) == PDFMargins(top: 20, left: 10), "top-left")
        check(PDFCropHandle.bottomRight.drag(PDFMargins(), dx: -30, dy: -40, size: size) == PDFMargins(bottom: 40, right: 30), "bottom-right")
        check(PDFCropHandle.left.drag(PDFMargins(), dx: -50, dy: 0, size: size) == PDFMargins(), "never negative")
        check(PDFCropHandle.left.drag(PDFMargins(right: 100), dx: 900, dy: 0, size: size).left == 182, "stops at the smallest box")
        let boxed = PDFMargins(top: 20, left: 30, bottom: 40, right: 50)
        check(PDFCropHandle.move.drag(boxed, dx: 10, dy: -5, size: size) == PDFMargins(top: 15, left: 40, bottom: 45, right: 40), "move")
        check(PDFCropHandle.move.drag(boxed, dx: 999, dy: 999, size: size) == PDFMargins(top: 60, left: 80, bottom: 0, right: 0), "move clamps to the page")
    }

    private static func testPDFStudioWindow() {
        let frameKey = "NSWindow Frame \(PDFWindowController.autosaveName)"
        let savedFrame = UserDefaults.standard.object(forKey: frameKey)
        defer {
            if let savedFrame { UserDefaults.standard.set(savedFrame, forKey: frameKey) }
            else { UserDefaults.standard.removeObject(forKey: frameKey) }
        }
        UserDefaults.standard.removeObject(forKey: frameKey)
        withPDFTemp { dir in
            let a = makePDF(dir, "a.pdf", ["A"]), b = makePDF(dir, "b.pdf", ["B"])
            let png = dir.appendingPathComponent("i.png")
            writeImage([twoToneImage(20, 20)], png, .png)

            // Routing: interactive tools open the Studio; one-click tools run or show their settings.
            let shelf = ShelfModel(), store = PDFStore(shelf: shelf)
            var opened: [PDFTool] = []
            store.onOpenStudio = { opened.append(store.studioTool) }
            store.addFiles([a])
            for t in PDFTool.allCases where !t.runsInOneClick { store.activate(t) }
            check(opened == PDFTool.allCases.filter { !$0.runsInOneClick } && store.tool == nil && store.running == nil, "interactive → Studio: \(opened)")
            store.activate(.merge)
            check(store.tool == .merge && opened.count == PDFTool.allCases.filter({ !$0.runsInOneClick }).count, "one-click without enough files → settings in the tab")
            store.perform(.compare, on: [a, b])
            check(opened.last == .compare && store.files == [a, b], "Shelf compare")
            store.perform(.openStudio, on: [a])
            check(opened.last == .organize && store.files == [a], "Shelf open (one file)")
            store.perform(.openStudio, on: [a, b])
            check(opened.last == .merge, "Shelf open (several)")
            store.run(.organize)
            check(store.running == nil && store.toast?.isError == true, "studio tools have no headless run")
            store.moveFiles(from: IndexSet(integer: 1), to: 0)
            check(store.files == [b, a], "drag reorder up")
            store.moveFiles(from: IndexSet(integer: 0), to: 2)
            check(store.files == [a, b], "drag reorder down")

            // The model follows the file queue.
            let model = PDFStudioModel(store: store)
            check(model.currentURL == a && model.compareFirst == a && model.compareSecond == b, "initial selection")
            store.addFiles([png])
            check(model.currentURL == a, "an image doesn't take over the canvas")
            let c = makePDF(dir, "c.pdf", ["C"])
            store.addFiles([c])
            check(model.currentURL == c, "a newly added PDF is shown")
            store.remove(c)
            check(model.currentURL == a, "removing it falls back")
            if case .success(let first) = model.editSession(for: a), case .success(let again) = model.editSession(for: a) {
                check(first === again && !model.hasUnsavedWork, "one session per file")
                first.add(sampleItems(page: 0)[1])
                check(model.hasUnsavedWork, "unsaved work is noticed")
                first.mode = .ink
                model.toolChanged()
                check(first.mode == .select, "changing tools disarms placement")
            } else { check(false, "edit session") }

            // The window itself.
            let controller = PDFWindowController(store: store)
            check(!controller.isOpen && controller.model == nil && !controller.hasUnsavedWork, "nothing exists before it is shown")
            controller.show()
            guard let w = controller.window, let m = controller.model else { return check(false, "window missing") }
            check(w.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]), "style")
            check(w.minSize == NSSize(width: 760, height: 520) && w.titlebarAppearsTransparent && !w.isReleasedWhenClosed, "chrome")
            check(w.frame.size.width == 1040 && w.contentView is NSVisualEffectView, "default size and vibrancy: \(w.frame.size)")
            check(w.frameAutosaveName == "VersacePDFWindow", "remembers its frame")
            controller.show()
            check(controller.window === w && controller.model === m, "showing again reuses it")
            for tool in PDFTool.allCases {                                   // every canvas and inspector can be laid out
                store.studioTool = tool
                _ = waitUntil(timeout: 0.15) { false }
                w.contentView?.layoutSubtreeIfNeeded()
            }
            check(w.frame.size == PDFWindowController.defaultSize, "tool switching never resizes the window: \(w.frame.size)")
            var asked = 0
            controller.confirmDiscard = { asked += 1; return false }
            if case .success(let s) = m.editSession(for: a) { s.add(sampleItems(page: 0)[1]) }
            check(controller.windowShouldClose(w) == false && asked == 1, "unsaved edits ask first")
            controller.confirmDiscard = { asked += 1; return true }
            w.performClose(nil)
            check(asked == 2 && controller.window == nil && controller.model == nil, "closing releases the Studio and its documents")
        }
    }

    private static func testPDFPrivacy() {
        let fullName = NSFullUserName()
        guard fullName.count > 2 else { return print("  SKIP (no full user name on this account)") }
        withPDFTemp { dir in
            func leaks(_ url: URL) -> Bool {
                let data = bytes(url)
                if data.range(of: Data(fullName.utf8)) != nil { return true }
                if let wide = fullName.data(using: .utf16BigEndian), data.range(of: wide) != nil { return true }
                return withPDF(url) { d in
                    (0..<d.pageCount).contains { d.page(at: $0)!.annotations.contains { $0.type != "Widget" && $0.userName == fullName } }
                } ?? false
            }
            let a = makePDF(dir, "a.pdf", ["A", "B"])
            var items = sampleItems(page: 0)
            items.append(newField(.text, "f", CGRect(x: 10, y: 10, width: 80, height: 20)))
            items.append(newField(.checkbox, "g", CGRect(x: 100, y: 10, width: 16, height: 16)))
            let edited = try PDFEngineAnnotate.export(a, PDFEditPlan(items: items))
            check(!leaks(edited), "annotations Versace adds carry no author name")
            check(try !leaks(PDFEngineAnnotate.export(a, PDFEditPlan(items: items, flatten: true))), "flattened")
            let merged = try PDFEngineCore.merge([edited, a])
            check(!leaks(merged), "copying pages adds no name")
            check(try !leaks(PDFEngineCore.rotate(edited, degrees: 90, scope: .all)), "rotating")
            check(try !leaks(PDFEngineRender.pageNumbers(edited, PDFPageNumberOptions())), "stamping")
            check(try !leaks(PDFEngineCore.protect(edited, user: "p", owner: "")), "protecting")
        }
    }
}
