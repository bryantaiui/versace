import AppKit
import Foundation
import PDFKit

/// Sidecar tests. LibreOffice and the Python packages aren't required: small shell scripts stand in for them, so the
/// command building, process control and error handling are checked on any Mac. A last test uses the real ones if present.
extension SelfTest {
    static let pdfSidecarTests: [(String, () -> Void)] = [
        ("testPDFMarkdownBuiltInFallback", testPDFMarkdownFallback),
        ("testPDFSidecarDetectionAndCommands", testPDFSidecarCommands),
        ("testPDFSidecarProcessControl", testPDFSidecarProcess),
        ("testPDFOfficeConversionWithStandIn", testPDFOfficeStandIn),
        ("testPDFExportWithStandInPython", testPDFExportStandIn),
        ("testPDFSidecarScriptContract", testPDFSidecarScript),
        ("testPDFSidecarEndToEndIfInstalled", testPDFSidecarEndToEnd),
    ]

    private static func script(_ dir: URL, _ name: String, _ body: String) -> URL {
        let url = dir.appendingPathComponent(name)
        try? "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static func withSidecar(_ paths: PDFSidecarPaths, _ body: () throws -> Void) rethrows {
        let saved = PDFSidecar.paths
        PDFSidecar.paths = paths
        defer { PDFSidecar.paths = saved }
        try body()
    }

    private static func paths(soffice: [URL] = [], python: URL? = nil, script: URL? = nil, dir: URL) -> PDFSidecarPaths {
        PDFSidecarPaths(soffice: soffice, python: python ?? dir.appendingPathComponent("no-python"), script: script,
                        setupScript: dir.appendingPathComponent("setup.sh"))
    }

    private static func isAlive(_ pid: pid_t) -> Bool { pid > 0 && kill(pid, 0) == 0 }

    private static func testPDFMarkdownFallback() {
        func line(_ text: String, _ size: Double, y: Double, width: Double = 400, x: Double = 50, bold: Bool = false, page: Int = 0) -> PDFMarkdown.Line {
            PDFMarkdown.Line(text: text, size: size, bold: bold, frame: CGRect(x: x, y: y, width: width, height: size * 1.2), page: page)
        }
        let md = PDFMarkdown.render([
            line("Course Handbook", 24, y: 750),
            line("Assessment", 15, y: 710),
            line("Marks come from two exams and a set of week-", 11, y: 685),
            line("ly exercises that together count for", 11, y: 671),
            line("everything.", 11, y: 657, width: 70),
            line("Late work loses marks.", 11, y: 643),
            line("• Midterm exam", 11, y: 610, width: 100),
            line("• Final exam", 11, y: 596, width: 90),
            line("1. Register", 11, y: 570, width: 90),
            line("2) Attend", 11, y: 556, width: 90),
            line("Contact hours", 11, y: 520, width: 90, bold: true),
            line("# not a heading <tag>", 11, y: 490),
            line("Next page text.", 11, y: 750, page: 1),
        ])
        let expected = """
        # Course Handbook

        ## Assessment

        Marks come from two exams and a set of weekly exercises that together count for everything.

        Late work loses marks.

        - Midterm exam
        - Final exam
        1. Register
        2. Attend

        ### Contact hours

        \\# not a heading \\<tag>

        Next page text.

        """
        check(md == expected, "markdown:\n\(md)")
        check(PDFMarkdown.render([]) == "", "nothing → nothing")

        withPDFTemp { dir in
            let pdf = makePDF(dir, "doc.pdf", [""], box: CGRect(x: 0, y: 0, width: 595, height: 842)) { c, _ in
                drawText(c, "Field Notes", at: CGPoint(x: 50, y: 770), size: 26)
                drawText(c, "The first sentence of the body continues", at: CGPoint(x: 50, y: 730), size: 11)
                drawText(c, "onto a second line of the same paragraph.", at: CGPoint(x: 50, y: 716), size: 11)
                drawText(c, "• One point", at: CGPoint(x: 50, y: 680), size: 11)
            }
            try withSidecar(paths(dir: dir)) {
                let r = try PDFSidecar.export(pdf, to: .markdown)
                check(r.output.lastPathComponent == "doc.md" && r.note?.contains("Basic text") == true, "saved with a note: \(r.output.lastPathComponent)")
                let text = String(decoding: bytes(r.output), as: UTF8.self)
                check(text.hasPrefix("# Field Notes\n\n"), "heading from font size: \(text)")
                check(text.contains("continues onto a second line"), "lines joined into a paragraph: \(text)")
                check(text.contains("\n- One point"), "bullet: \(text)")
                check(try PDFSidecar.export(pdf, to: .markdown).output.lastPathComponent == "doc-2.md", "never overwrites")
                expectThrow("no text") { _ = try PDFSidecar.export(makePDF(dir, "empty.pdf", [""]), to: .markdown) }
                let result = try PDFRunner.run(PDFRequest(operation: .export(.markdown, combined: false), inputs: [pdf]))
                check(result.outputs.count == 1 && result.notes.count == 1, "through the job runner")
            }
        }
    }

    private static func testPDFSidecarCommands() {
        let standard = PDFSidecarPaths.standard
        check(standard.soffice.map(\.path) == ["/Applications/LibreOffice.app/Contents/MacOS/soffice", "/opt/homebrew/bin/soffice"], "LibreOffice places")
        check(standard.python.path.hasSuffix("/Library/Application Support/Versace/pdf-sidecar/.venv/bin/python3"), "venv place: \(standard.python.path)")
        for url in [standard.script, standard.setupScript] {
            check(url.map { FS.exists($0.path) } == true, "bundled in the app: \(url?.lastPathComponent ?? "nil")")
        }
        check(standard.setupScript.map { FileManager.default.isExecutableFile(atPath: $0.path) } == true, "setup script is executable")
        check(FS.exists(standard.script!.deletingLastPathComponent().appendingPathComponent("pdf-sidecar-requirements.txt").path), "pinned requirements bundled")

        withPDFTemp { dir in
            check(PDFSidecar.detect(paths(dir: dir)) == PDFSidecarStatus(), "nothing installed")
            let plain = dir.appendingPathComponent("not-executable")
            try Data().write(to: plain)
            let a = script(dir, "soffice-a", "true"), b = script(dir, "soffice-b", "true")
            let py = script(dir, "python3", "true"), sc = script(dir, "sidecar.py", "true")
            let found = PDFSidecar.detect(paths(soffice: [plain, a, b], python: py, script: sc, dir: dir))
            check(found.libreOffice == a && found.officeReady && found.pythonReady, "first executable wins")
            check(!PDFSidecar.detect(paths(python: py, script: dir.appendingPathComponent("gone.py"), dir: dir)).pythonReady, "needs the script too")
            check(PDFDependency.libreOffice.isMet(by: found) && !PDFDependency.python.isMet(by: PDFSidecarStatus(libreOffice: a)), "dependencies")

            let office = PDFSidecar.officeCommand(soffice: a, input: URL(fileURLWithPath: "/x/My Report.docx"), output: dir,
                                                  profile: dir.appendingPathComponent("p"), work: dir)
            check(office.executable == a && office.arguments.first == "--headless", "headless")
            check(office.arguments.suffix(5) == ["--convert-to", "pdf", "--outdir", dir.path, "/x/My Report.docx"], "convert arguments: \(office.arguments)")
            check(office.arguments.contains { $0.hasPrefix("-env:UserInstallation=file://") }, "private profile")
            check(Set(office.environment.keys) == ["HOME", "PATH", "LANG", "TMPDIR"], "minimal environment")
            check(PDFSidecar.offlineProfile.contains("BlockUntrustedRefererLinks") && PDFSidecar.offlineProfile.contains("ooInetProxyType"), "offline settings")
            check((try? XMLDocument(xmlString: PDFSidecar.offlineProfile)) != nil, "profile settings are valid XML")

            let input = URL(fileURLWithPath: "/x/in.pdf"), out = dir.appendingPathComponent("o.xlsx")
            let p = PDFSidecar.pythonCommand(python: py, script: sc, format: .xlsx, input: input, output: out, combined: true, work: dir)
            check(p.arguments == ["-I", sc.path, "xlsx", "/x/in.pdf", out.path, "--combined"], "python arguments: \(p.arguments)")
            let q = PDFSidecar.pythonCommand(python: py, script: sc, format: .docx, input: input, output: out, combined: true, work: dir)
            check(!q.arguments.contains("--combined"), "combined is an Excel option")
            check(PDFExportFormat.markdown.fileExtension == "md" && PDFExportFormat.pptx.fileExtension == "pptx", "extensions")
        }

        func u(_ n: String) -> URL { URL(fileURLWithPath: "/tmp/\(n)") }
        check(PDFFileKind.of(u("a.DOCX")) == .word && PDFFileKind.of(u("a.ppt")) == .powerpoint && PDFFileKind.of(u("a.xls")) == .excel, "Office kinds")
        check(PDFTool.suggestions(for: [u("a.docx"), u("b.pptx"), u("c.xlsx")]) == [.wordToPDF, .pptToPDF, .excelToPDF], "suggestions")
        check(PDFTool.allCases.filter { $0.category == .convert }.count == 11 && PDFTool.allCases.count == 26, "all 26 tools: \(PDFTool.allCases.count)")
        check(PDFTool.allCases.filter { $0.dependency == .libreOffice } == [.wordToPDF, .pptToPDF, .excelToPDF], "LibreOffice tools")
        check(PDFTool.allCases.filter { $0.dependency == .python } == [.pdfToWord, .pdfToPPT, .pdfToExcel], "sidecar tools; Markdown works without")
        let store = PDFStore(shelf: ShelfModel())
        store.excelCombined = true
        check((try? store.operation(for: .pdfToExcel)) == .export(.xlsx, combined: true), "Excel option")
        for tool in PDFTool.allCases where tool.dependency != nil || tool == .pdfToMarkdown {
            check((try? store.operation(for: tool))?.tool == tool, "operation maps back to \(tool)")
        }
        check(PDFSetupCard.officeCommand == "brew install --cask libreoffice" && PDFSetupCard.pythonCommand.hasSuffix("setup-pdf-sidecar.sh\""), "install commands")
    }

    private static func testPDFSidecarProcess() {
        withPDFTemp { dir in
            func command(_ body: String) -> PDFCommand {
                PDFCommand(executable: script(dir, "s\(UUID().uuidString.prefix(6))", body), arguments: ["a b", "c"],
                           environment: PDFSidecar.environment(temporary: dir), directory: dir)
            }
            var seen: [String] = []
            let r = try PDFSidecar.run(command("echo \"PROGRESS 1 2\"; echo \"$1|$2\"; echo \"env:$SECRET_FROM_PARENT\"; echo oops >&2; sleep 0.4; echo \"PROGRESS 2 2\"; exit 7"),
                                       timeout: 10) { seen.append($0) }
            check(r.status == 7 && r.output.contains("a b|c") && r.errors == "oops\n", "status, arguments, streams: \(r)")
            check(seen.first == "PROGRESS 1 2" && seen.last == "PROGRESS 2 2" && seen.count == 4, "lines streamed: \(seen)")
            setenv("SECRET_FROM_PARENT", "leak", 1)
            defer { unsetenv("SECRET_FROM_PARENT") }
            check(try PDFSidecar.run(command("echo \"env:$SECRET_FROM_PARENT\""), timeout: 5).output == "env:\n", "environment not inherited")
            check(try PDFSidecar.run(command("yes line | head -c 3000000"), timeout: 20).output.count == 3_000_000, "large output can't block")

            // Timeout.
            var start = Date()
            expectThrow("timeout") { _ = try PDFSidecar.run(command("sleep 30"), timeout: 0.5, grace: 0.3) }
            check(Date().timeIntervalSince(start) < 5, "stopped promptly")

            // Cancel stops the whole process tree, including a child that ignores the polite signal.
            let pidFile = dir.appendingPathComponent("pids")
            let ctx = PDFJobContext()
            DispatchQueue.global().async {
                _ = waitForFile(pidFile, lines: 2)
                ctx.cancel()
            }
            start = Date()
            let tree = command("sh -c 'trap \"\" TERM; sleep 30' & echo $! >> '\(pidFile.path)'; sleep 30 & echo $! >> '\(pidFile.path)'; wait")
            expectPDFError(.cancelled, "cancel") { _ = try PDFSidecar.run(tree, ctx: ctx, timeout: 20, grace: 0.5) }
            check(Date().timeIntervalSince(start) < 8, "cancelled promptly")
            let pids = String(decoding: bytes(pidFile), as: UTF8.self).split(separator: "\n").compactMap { pid_t($0) }
            check(pids.count == 2 && waitUntil(timeout: 3) { !pids.contains(where: isAlive) }, "no child survives: \(pids.filter(isAlive))")
            expectPDFError(.cancelled, "already cancelled: never launched") { _ = try PDFSidecar.run(command("touch '\(dir.path)/ran'"), ctx: ctx, timeout: 5) }
            check(!FS.exists(dir.appendingPathComponent("ran").path), "not started")

            expectThrow("missing program") {
                _ = try PDFSidecar.run(PDFCommand(executable: dir.appendingPathComponent("nope"), arguments: [], environment: [:], directory: dir), timeout: 5)
            }
            func msg(_ e: String, _ o: String = "") -> String { PDFSidecar.message(from: PDFCommandOutput(status: 9, output: o, errors: e)) }
            check(msg("noise\nERROR: No tables were found.\ntrailing") == "No tables were found.", "marked line wins")
            check(msg("Error: source file could not be loaded") == "Error: source file could not be loaded", "error line")
            check(msg("", "PROGRESS 1 2\n") == "exit status 9", "fallback")
        }
    }

    private static func waitForFile(_ url: URL, lines: Int) -> Bool {
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if String(decoding: bytes(url), as: UTF8.self).split(separator: "\n").count >= lines { return true }
            usleep(20_000)
        }
        return false
    }

    private static func testPDFOfficeStandIn() {
        withPDFTemp { dir in
            let sample = makePDF(dir, "sample.pdf", ["Converted by stand-in"])
            let log = dir.appendingPathComponent("log")
            // Behaves like soffice: writes <input name>.pdf into --outdir.
            let soffice = script(dir, "soffice", """
            for a in "$@"; do case "$a" in -env:UserInstallation=file://*) profile="${a#-env:UserInstallation=file://}";; esac; last="$a"; done
            while [ "$1" != "--outdir" ]; do shift; done; out="$2"
            cat "$profile/user/registrymodifications.xcu" > '\(log.path)'
            name=$(basename "$last"); case "$name" in broken*) echo "Error: source file could not be loaded" >&2; exit 0;; esac
            cp '\(sample.path)' "$out/${name%.*}.pdf"
            """)
            let doc = dir.appendingPathComponent("Lab report.docx")
            try Data("stand-in".utf8).write(to: doc)
            try withSidecar(paths(soffice: [soffice], dir: dir)) {
                let out = try PDFSidecar.officeToPDF(doc)
                check(out.lastPathComponent == "Lab report.pdf" && pageTexts(out) == ["Converted by stand-in"], "converted beside the source: \(out.lastPathComponent)")
                check(String(decoding: bytes(log), as: UTF8.self).contains("ooInetProxyType"), "offline profile in place when it runs")
                check(try PDFSidecar.officeToPDF(doc).lastPathComponent == "Lab report-2.pdf", "never overwrites")
                check(bytes(doc) == Data("stand-in".utf8), "input untouched")
                let broken = dir.appendingPathComponent("broken.xlsx")
                try Data("x".utf8).write(to: broken)
                do { _ = try PDFSidecar.officeToPDF(broken); check(false, "success without a file must fail") }
                catch { check(error.localizedDescription.contains("could not be loaded"), "reason passed on: \(error.localizedDescription)") }
                expectThrow("missing input") { _ = try PDFSidecar.officeToPDF(dir.appendingPathComponent("none.docx")) }
                let r = try PDFRunner.run(PDFRequest(operation: .officeToPDF(.wordToPDF), inputs: [doc, broken]))
                check(r.outputs.map(\.lastPathComponent) == ["Lab report-3.pdf"] && r.notes.count == 1, "batch through the job runner")

                let store = PDFStore(shelf: ShelfModel())
                store.addFiles([doc])
                store.activate(.wordToPDF)
                check(store.running != nil && waitUntil(timeout: 20) { store.running == nil }, "one click converts")
                check(store.shelf.shelf.map(\.name) == ["Lab report-4.pdf"], "shelved")
            }
            withSidecar(paths(dir: dir)) {
                do { _ = try PDFSidecar.officeToPDF(doc); check(false, "no LibreOffice") }
                catch { check(error.localizedDescription.contains("brew install --cask libreoffice"), "says how to install") }
                let store = PDFStore(shelf: ShelfModel())
                store.addFiles([doc])
                check(store.sidecar == nil, "nothing is probed until needed")
                store.activate(.wordToPDF)
                check(store.running == nil && store.tool == .wordToPDF && store.sidecar?.officeReady == false, "shows setup guidance instead")
                store.run(.wordToPDF)
                check(store.running == nil && store.toast?.isError == true && store.shelf.shelf.isEmpty, "won't start")
                store.addFiles([sample])
                store.closeTool()
                store.activate(.rotate)
                check(waitUntil(timeout: 20) { store.running == nil } && store.shelf.shelf.count == 1, "built-in tools still work")
            }
        }
    }

    private static func testPDFExportStandIn() {
        withPDFTemp { dir in
            let pdf = makePDF(dir, "table.pdf", ["Stand-in source text"])
            // Receives: -I <script> <format> <input> <output> [--combined]
            let python = script(dir, "python3", """
            [ "$1" = "-I" ] || exit 2
            case "$(cat "$2")" in
              ok) echo "PROGRESS 1 1"; printf 'made %s %s' "$3" "${6:-}" > "$5";;
              missing) echo "ERROR: The Python package for “pdf2docx” isn't installed." >&2; exit 3;;
              empty) echo "ERROR: No tables were found in this PDF." >&2; exit 5;;
              silent) exit 0;;
              *) echo "ERROR: ValueError: boom" >&2; exit 4;;
            esac
            """)
            let mode = dir.appendingPathComponent("mode")
            func set(_ s: String) { try? s.write(to: mode, atomically: true, encoding: .utf8) }
            try withSidecar(paths(python: python, script: mode, dir: dir)) {
                set("ok")
                for (format, ext) in [(PDFExportFormat.docx, "docx"), (.pptx, "pptx"), (.markdown, "md")] {
                    let r = try PDFSidecar.export(pdf, to: format)
                    check(r.output.lastPathComponent == "table.\(ext)" && r.note == nil, "\(ext) beside the source")
                    check(String(decoding: bytes(r.output), as: UTF8.self) == "made \(format.rawValue) ", "right command")
                }
                let x = try PDFSidecar.export(pdf, to: .xlsx, combined: true)
                check(String(decoding: bytes(x.output), as: UTF8.self) == "made xlsx --combined", "combined flag")
                check(try PDFSidecar.export(pdf, to: .docx).output.lastPathComponent == "table-2.docx", "never overwrites")

                func failure(_ format: PDFExportFormat) -> String {
                    do { _ = try PDFSidecar.export(pdf, to: format); return "no error" } catch { return error.localizedDescription }
                }
                set("missing")
                check(failure(.docx).contains("pdf2docx") && failure(.docx).contains("setup script"), "missing package: \(failure(.docx))")
                set("empty")
                check(failure(.xlsx) == "No tables were found in this PDF.", "nothing to convert: \(failure(.xlsx))")
                set("boom")
                check(failure(.pptx).contains("table.pdf") && failure(.pptx).contains("ValueError: boom"), "failure: \(failure(.pptx))")
                let fallback = try PDFSidecar.export(pdf, to: .markdown)
                check(fallback.note?.contains("sidecar failed") == true && String(decoding: bytes(fallback.output), as: UTF8.self).contains("Stand-in source text"),
                      "Markdown falls back: \(fallback.note ?? "")")
                set("silent")
                check(failure(.docx) != "no error", "success without a file is a failure")

                // Locked and restricted files never reach the converter.
                set("ok")
                let locked = try PDFEngineCore.protect(pdf, user: "pw", owner: "")
                expectPDFError(.locked("table-protected.pdf"), "locked") { _ = try PDFSidecar.export(locked, to: .docx) }
                let cancelled = PDFJobContext()
                cancelled.cancel()
                expectPDFError(.cancelled, "cancelled") { _ = try PDFSidecar.export(pdf, to: .docx, ctx: cancelled) }
            }
            try withSidecar(paths(dir: dir)) {
                do { _ = try PDFSidecar.export(pdf, to: .docx); check(false, "no sidecar") }
                catch { check(error.localizedDescription.contains("setup-pdf-sidecar.sh"), "says how to set up") }
                check(try PDFSidecar.export(pdf, to: .markdown).output.pathExtension == "md", "Markdown works regardless")
                let store = PDFStore(shelf: ShelfModel())
                store.addFiles([pdf])
                store.activate(.pdfToWord)
                check(store.running == nil && store.tool == .pdfToWord, "guidance")
                store.activate(.pdfToMarkdown)
                check(waitUntil(timeout: 20) { store.running == nil } && store.shelf.shelf.count == 1, "one-click Markdown")
            }
        }
    }

    /// The real script, run by the system Python (which doesn't have the packages).
    private static func testPDFSidecarScript() {
        let python = URL(fileURLWithPath: "/usr/bin/python3")
        guard let tool = PDFSidecarPaths.standard.script, FileManager.default.isExecutableFile(atPath: python.path) else {
            return print("  SKIP (no system Python)")
        }
        withPDFTemp { dir in
            func run(_ args: [String]) throws -> PDFCommandOutput {
                try PDFSidecar.run(PDFCommand(executable: python, arguments: ["-I", "-B", tool.path] + args,
                                              environment: PDFSidecar.environment(temporary: dir), directory: dir), timeout: 60)
            }
            let check1 = try run(["check"])
            let ready = (try? JSONSerialization.jsonObject(with: Data(check1.output.utf8))) as? [String: Bool]
            check(check1.status == 0 && ready.map { Set($0.keys) == ["docx", "markdown", "pptx", "xlsx"] } == true, "check: \(check1.output) \(check1.errors)")
            let pdf = makePDF(dir, "in.pdf", ["x"])
            check(try run([]).status == 2 && run(["rtf", pdf.path, dir.path + "/o"]).status == 2, "usage errors")
            check(try run(["docx", dir.path + "/none.pdf", dir.path + "/o.docx"]).status == 2, "missing input")
            let existing = dir.appendingPathComponent("keep.docx")
            try Data("keep".utf8).write(to: existing)
            check(try run(["docx", pdf.path, existing.path]).status == 2 && bytes(existing) == Data("keep".utf8), "refuses to overwrite")
            if ready?["docx"] == false {
                let r = try run(["docx", pdf.path, dir.path + "/o.docx"])
                check(r.status == 3 && PDFSidecar.message(from: r).contains("pdf2docx"), "missing package → 3: \(r.errors)")
            }
            let probe = "import runpy,json,sys; f = runpy.run_path(sys.argv[1])['cell_value']; "
                + "print(json.dumps([f(v) for v in ['1,234', '-2.5', '007', '0.5', '=SUM(A1)', '1234567890123456789', ' x\\x01 ', '12%', None]]))"
            let values = try PDFSidecar.run(PDFCommand(executable: python, arguments: ["-I", "-B", "-c", probe, tool.path],
                                                       environment: PDFSidecar.environment(temporary: dir), directory: dir), timeout: 60)
            check(values.output.trimmingCharacters(in: .newlines) == #"[1234, -2.5, "007", 0.5, "=SUM(A1)", "1234567890123456789", "x", "12%", null]"#,
                  "table cells: \(values.output) \(values.errors)")
        }
    }

    /// Real conversions, only on a Mac that has LibreOffice and/or the sidecar installed.
    private static func testPDFSidecarEndToEnd() {
        let status = PDFSidecar.detect()
        if !status.officeReady { print("  SKIP Office → PDF (LibreOffice isn't installed)") }
        if !status.pythonReady { print("  SKIP PDF → Office/Markdown (run Tools/setup-pdf-sidecar.sh to enable)") }
        withPDFTemp { dir in
            if status.officeReady {
                let text = dir.appendingPathComponent("letter.txt"), docx = dir.appendingPathComponent("letter.docx")
                try "Real conversion check".write(to: text, atomically: true, encoding: .utf8)
                let made = try PDFSidecar.run(PDFCommand(executable: URL(fileURLWithPath: "/usr/bin/textutil"),
                    arguments: ["-convert", "docx", "-output", docx.path, text.path],
                    environment: PDFSidecar.environment(temporary: dir), directory: dir), timeout: 30)
                check(made.status == 0, "fixture docx")
                let pdf = try PDFSidecar.officeToPDF(docx)
                check(pageTexts(pdf).first?.contains("Real conversion check") == true, "LibreOffice end to end: \(pageTexts(pdf))")
            }
            if status.pythonReady {
                let source = makePDF(dir, "grid.pdf", ["Heading text"]) { c, _ in
                    c.setLineWidth(1)
                    for i in 0...2 {
                        c.move(to: CGPoint(x: 40, y: 80 + Double(i) * 30)); c.addLine(to: CGPoint(x: 240, y: 80 + Double(i) * 30))
                        c.move(to: CGPoint(x: 40 + Double(i) * 100, y: 80)); c.addLine(to: CGPoint(x: 40 + Double(i) * 100, y: 140))
                    }
                    c.strokePath()
                    for (i, s) in ["Item", "Count", "Pens", "12"].enumerated() {
                        drawText(c, s, at: CGPoint(x: 48 + Double(i % 2) * 100, y: 118 - Double(i / 2) * 30), size: 11)
                    }
                }
                for format in [PDFExportFormat.docx, .pptx, .xlsx, .markdown] {
                    let r = try PDFSidecar.export(source, to: format)
                    check(((try? PDFEngineRender.fileSize(r.output)) ?? 0) > 10 && r.note == nil, "sidecar \(format.rawValue) end to end: \(r.note ?? "")")
                }
            }
        }
    }
}
