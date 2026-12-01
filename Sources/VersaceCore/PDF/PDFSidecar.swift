import AppKit
import Darwin
import PDFKit

// Conversions that need outside software: LibreOffice (Office → PDF) and a private Python environment
// (PDF → Word / PowerPoint / Excel / Markdown). Each is run as a child process only when asked, and is gone when the
// conversion ends. Everything else in the PDF tools works without them.

// MARK: - Where things are

struct PDFSidecarPaths: Equatable {
    /// LibreOffice's command-line binary, in order of preference.
    var soffice: [URL]
    /// The Python of the sidecar's virtual environment.
    var python: URL
    var script: URL?
    var setupScript: URL?

    static var standard: PDFSidecarPaths {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("pdf-sidecar", isDirectory: true)
        return PDFSidecarPaths(
            soffice: ["/Applications/LibreOffice.app/Contents/MacOS/soffice", "/opt/homebrew/bin/soffice"]
                .map { URL(fileURLWithPath: $0) },
            python: Paths.dir.appendingPathComponent("pdf-sidecar/.venv/bin/python3"),
            script: bundled?.appendingPathComponent("pdf_sidecar.py"),
            setupScript: bundled?.appendingPathComponent("setup-pdf-sidecar.sh"))
    }
}

struct PDFSidecarStatus: Equatable {
    var libreOffice: URL?
    var python: URL?
    var script: URL?
    var officeReady: Bool { libreOffice != nil }
    var pythonReady: Bool { python != nil && script != nil }
}

enum PDFDependency: Equatable {
    case libreOffice, python

    var title: String { self == .libreOffice ? "LibreOffice is needed" : "The Python sidecar is needed" }
    func isMet(by s: PDFSidecarStatus) -> Bool { self == .libreOffice ? s.officeReady : s.pythonReady }
}

enum PDFExportFormat: String, Equatable {
    case docx, pptx, xlsx, markdown

    var fileExtension: String { self == .markdown ? "md" : rawValue }
}

// MARK: - Running

struct PDFCommand: Equatable {
    var executable: URL
    var arguments: [String]
    var environment: [String: String]
    var directory: URL
}

struct PDFCommandOutput: Equatable {
    var status: Int32
    var output: String
    var errors: String
}

enum PDFSidecar {
    /// Replaced by tests.
    static var paths = PDFSidecarPaths.standard

    /// Looks at the file system only; nothing is launched.
    static func detect(_ paths: PDFSidecarPaths = PDFSidecar.paths) -> PDFSidecarStatus {
        let fm = FileManager.default
        return PDFSidecarStatus(
            libreOffice: paths.soffice.first { fm.isExecutableFile(atPath: $0.path) },
            python: fm.isExecutableFile(atPath: paths.python.path) ? paths.python : nil,
            script: paths.script.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil })
    }

    /// Only what a converter needs: no inherited variables.
    static func environment(temporary: URL) -> [String: String] {
        ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
         "TMPDIR": temporary.path + "/"]
    }

    // MARK: Commands

    /// Headless LibreOffice with a throw-away profile, so it neither disturbs an open LibreOffice nor keeps anything.
    static func officeCommand(soffice: URL, input: URL, output: URL, profile: URL, work: URL) -> PDFCommand {
        PDFCommand(executable: soffice, arguments: [
            "--headless", "--norestore", "--nolockcheck", "--nodefault", "--nofirststartwizard",
            "-env:UserInstallation=\(profile.absoluteString)",
            "--convert-to", "pdf", "--outdir", output.path, input.path,
        ], environment: environment(temporary: work), directory: work)
    }

    /// Settings for that profile: don't follow links in documents, and send any web request to a closed local port,
    /// so converting a document stays offline.
    static let offlineProfile = """
    <?xml version="1.0" encoding="UTF-8"?>
    <oor:items xmlns:oor="http://openoffice.org/2001/registry" xmlns:xs="http://www.w3.org/2001/XMLSchema">
    <item oor:path="/org.openoffice.Office.Common/Security/Scripting"><prop oor:name="BlockUntrustedRefererLinks" oor:op="fuse"><value>true</value></prop></item>
    <item oor:path="/org.openoffice.Office.Common/Security/Scripting"><prop oor:name="MacroSecurityLevel" oor:op="fuse"><value>3</value></prop></item>
    <item oor:path="/org.openoffice.Inet/Settings"><prop oor:name="ooInetProxyType" oor:op="fuse"><value>2</value></prop></item>
    <item oor:path="/org.openoffice.Inet/Settings"><prop oor:name="ooInetHTTPProxyName" oor:op="fuse"><value>127.0.0.1</value></prop></item>
    <item oor:path="/org.openoffice.Inet/Settings"><prop oor:name="ooInetHTTPProxyPort" oor:op="fuse"><value>9</value></prop></item>
    <item oor:path="/org.openoffice.Inet/Settings"><prop oor:name="ooInetHTTPSProxyName" oor:op="fuse"><value>127.0.0.1</value></prop></item>
    <item oor:path="/org.openoffice.Inet/Settings"><prop oor:name="ooInetHTTPSProxyPort" oor:op="fuse"><value>9</value></prop></item>
    </oor:items>
    """

    /// `-I`: Python ignores environment variables, the user's site packages and the current folder.
    static func pythonCommand(python: URL, script: URL, format: PDFExportFormat, input: URL, output: URL,
                              combined: Bool, work: URL) -> PDFCommand {
        var arguments = ["-I", script.path, format.rawValue, input.path, output.path]
        if combined && format == .xlsx { arguments.append("--combined") }
        return PDFCommand(executable: python, arguments: arguments, environment: environment(temporary: work), directory: work)
    }

    // MARK: Process

    /// Every process started by `pid`, at any depth.
    static func descendants(of pid: pid_t) -> [pid_t] {
        var children = [pid_t](repeating: 0, count: 512)
        let n = children.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return [] }
        let direct = children.prefix(Int(n)).filter { $0 > 0 }
        return direct + direct.flatMap(descendants)
    }

    /// Run to completion, cancellation or timeout. Output goes to files, so nothing can block on a full pipe.
    static func run(_ command: PDFCommand, ctx: PDFJobContext = PDFJobContext(), timeout: TimeInterval,
                    grace: TimeInterval = 2, onLine: ((String) -> Void)? = nil) throws -> PDFCommandOutput {
        try ctx.check()
        let logs = try PDFScratch()
        let outURL = logs.dir.appendingPathComponent("stdout"), errURL = logs.dir.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: outURL), err = try FileHandle(forWritingTo: errURL)
        defer { try? out.close(); try? err.close() }

        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        process.currentDirectoryURL = command.directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() }
        catch { throw PDFError.invalid("Couldn't start \(command.executable.lastPathComponent): \(error.localizedDescription)") }

        let pid = process.processIdentifier
        let lock = NSLock()
        var stopped: [pid_t] = []                                     // processes we asked to quit
        var stoppedAt: Date?
        let stop = {
            lock.lock(); defer { lock.unlock() }
            guard stoppedAt == nil, process.isRunning else { return }
            stoppedAt = Date()
            stopped = [pid] + descendants(of: pid)                    // listed first: orphans can't be found later
            stopped.forEach { kill($0, SIGTERM) }
        }
        ctx.onCancel(stop)

        var consumed = 0
        func report() {
            guard let onLine, let data = try? Data(contentsOf: outURL), data.count > consumed else { return }
            let fresh = data.subdata(in: consumed..<data.count)
            guard let end = fresh.lastIndex(of: 0x0A) else { return }  // whole lines only
            consumed += end - fresh.startIndex + 1
            String(decoding: fresh[fresh.startIndex...end], as: UTF8.self).split(separator: "\n").forEach { onLine(String($0)) }
        }
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while finished.wait(timeout: .now() + 0.1) == .timedOut {
            report()
            if !timedOut && Date() > deadline { timedOut = true; stop() }
            lock.lock()
            if let at = stoppedAt, Date().timeIntervalSince(at) > grace { stopped.forEach { kill($0, SIGKILL) } }
            lock.unlock()
        }
        report()
        lock.lock()
        let leftovers = stopped
        lock.unlock()
        // Anything that ignored the polite request doesn't survive the job.
        leftovers.filter { $0 != pid }.forEach { kill($0, SIGKILL) }
        try ctx.check()
        if timedOut { throw PDFError.invalid("The conversion took too long and was stopped.") }
        func text(_ url: URL) -> String { String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self) }
        return PDFCommandOutput(status: process.terminationStatus, output: text(outURL), errors: text(errURL))
    }

    /// The most useful line of a tool's error output.
    static func message(from output: PDFCommandOutput) -> String {
        let lines = (output.errors + "\n" + output.output).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("PROGRESS ") }
        if let marked = lines.last(where: { $0.hasPrefix("ERROR:") }) { return String(marked.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        if let error = lines.last(where: { $0.localizedCaseInsensitiveContains("error") }) { return String(error.prefix(200)) }
        return lines.last.map { String($0.prefix(200)) } ?? "exit status \(output.status)"
    }

    // MARK: Conversions

    static func officeToPDF(_ input: URL, timeout: TimeInterval = 180, ctx: PDFJobContext = PDFJobContext()) throws -> URL {
        guard let soffice = detect().libreOffice else {
            throw PDFError.invalid("LibreOffice isn't installed (brew install --cask libreoffice).")
        }
        guard FileManager.default.isReadableFile(atPath: input.path) else { throw PDFError.unreadable(input.lastPathComponent) }
        let scratch = try PDFScratch()
        let profile = scratch.dir.appendingPathComponent("profile", isDirectory: true)
        let outdir = scratch.dir.appendingPathComponent("out", isDirectory: true)
        let user = profile.appendingPathComponent("user", isDirectory: true)
        for dir in [user, outdir] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try offlineProfile.write(to: user.appendingPathComponent("registrymodifications.xcu"), atomically: true, encoding: .utf8)
        let result = try run(officeCommand(soffice: soffice, input: input, output: outdir, profile: profile, work: scratch.dir),
                             ctx: ctx, timeout: timeout)
        let produced = outdir.appendingPathComponent(input.deletingPathExtension().lastPathComponent + ".pdf")
        // LibreOffice can report success without writing anything: the file is the proof.
        guard result.status == 0, let doc = PDFDocument(url: produced), doc.pageCount > 0 else {
            throw PDFError.invalid("LibreOffice couldn't convert “\(input.lastPathComponent)”: \(message(from: result))")
        }
        return try PDFOutputPath.place(produced, beside: input, suffix: "")
    }

    /// PDF → Word / PowerPoint / Excel / Markdown. Markdown falls back to built-in extraction without the sidecar.
    static func export(_ input: URL, to format: PDFExportFormat, combined: Bool = false, timeout: TimeInterval = 600,
                       ctx: PDFJobContext = PDFJobContext()) throws -> (output: URL, note: String?) {
        let doc = try PDFLoader.open(input, for: .copy)             // refuses locked and copy-restricted files
        let status = detect()
        var fallbackReason: String?
        if status.pythonReady, let python = status.python, let script = status.script {
            let scratch = try PDFScratch()
            let produced = scratch.dir.appendingPathComponent("converted.\(format.fileExtension)")
            let result = try run(pythonCommand(python: python, script: script, format: format, input: input, output: produced,
                                               combined: combined, work: scratch.dir), ctx: ctx, timeout: timeout) { line in
                let parts = line.split(separator: " ")
                if parts.count == 3, parts[0] == "PROGRESS", let done = Int(parts[1]), let total = Int(parts[2]) {
                    ctx.progress(done, of: total + 1)
                }
            }
            if result.status == 0, FS.exists(produced.path) {
                return (try PDFOutputPath.place(produced, beside: input, suffix: "", ext: format.fileExtension), nil)
            }
            let reason = result.status == 3 ? "\(message(from: result)) Run the setup script again." : message(from: result)
            if format != .markdown {
                throw PDFError.invalid(result.status == 5 ? reason : "Couldn't convert “\(input.lastPathComponent)”: \(reason)")
            }
            fallbackReason = "The sidecar failed (\(reason)), so basic text extraction was used."
        } else if format != .markdown {
            throw PDFError.invalid("The Python sidecar isn't set up. Run setup-pdf-sidecar.sh first.")
        }
        let text = PDFMarkdown.convert(doc)
        guard !text.isEmpty else { throw PDFError.invalid("No text found in “\(input.lastPathComponent)”. Run OCR first.") }
        let scratch = try PDFScratch()
        let tmp = scratch.file("md")
        try text.write(to: tmp, atomically: true, encoding: .utf8)
        try ctx.check()
        return (try PDFOutputPath.place(tmp, beside: input, suffix: "", ext: "md"),
                fallbackReason ?? "Basic text and headings only. The sidecar adds tables and links.")
    }
}

// MARK: - Built-in Markdown

/// Text and headings from a PDF using only PDFKit: heading levels from font sizes, lists from their markers,
/// paragraphs from line spacing.
enum PDFMarkdown {
    struct Line: Equatable {
        var text: String
        var size: Double
        var bold = false
        /// Position in page points (origin bottom-left).
        var frame: CGRect
        var page = 0
    }

    static func lines(of page: PDFPage, index: Int) -> [Line] {
        guard let all = page.selection(for: page.bounds(for: .cropBox)) else { return [] }
        return all.selectionsByLine().compactMap { selection in
            let text = (selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            // The size and weight that cover most of the line.
            var weight: [Double: Int] = [:]
            var boldCount = 0, total = 0
            if let styled = selection.attributedString {
                styled.enumerateAttribute(.font, in: NSRange(location: 0, length: styled.length)) { value, range, _ in
                    guard let font = value as? NSFont else { return }
                    weight[(Double(font.pointSize) * 2).rounded() / 2, default: 0] += range.length
                    total += range.length
                    if font.fontDescriptor.symbolicTraits.contains(.bold) { boldCount += range.length }
                }
            }
            let frame = selection.bounds(for: page)
            let size = weight.max { $0.value < $1.value }?.key ?? Double(frame.height) * 0.85
            return Line(text: text, size: size, bold: total > 0 && boldCount * 2 > total, frame: frame, page: index)
        }
    }

    static func convert(_ doc: PDFDocument) -> String {
        render((0..<doc.pageCount).flatMap { i in doc.page(at: i).map { lines(of: $0, index: i) } ?? [] })
    }

    private enum Kind: Equatable { case heading(Int), item(String), paragraph }

    static func render(_ lines: [Line]) -> String {
        guard !lines.isEmpty else { return "" }
        // Body text is the size with the most characters.
        var characters: [Double: Int] = [:]
        for l in lines { characters[l.size, default: 0] += l.text.count }
        let body = characters.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }!.key
        let rightEdge = lines.map(\.frame.maxX).max() ?? 0

        func classify(_ l: Line) -> (Kind, String) {
            if l.size >= body * 1.6 { return (.heading(1), l.text) }
            if l.size >= body * 1.3 { return (.heading(2), l.text) }
            if l.size >= body * 1.12 { return (.heading(3), l.text) }
            if let r = l.text.range(of: "^[•◦▪‣∙●○–*\\-]\\s+", options: .regularExpression) {
                return (.item("-"), String(l.text[r.upperBound...]))
            }
            if let r = l.text.range(of: "^\\d{1,3}[.)]\\s+", options: .regularExpression) {
                let number = l.text.prefix { $0.isNumber }
                return (.item("\(number)."), String(l.text[r.upperBound...]))
            }
            if l.bold && l.size >= body && l.text.count < 80 && !".,;:".contains(l.text.last ?? " ") { return (.heading(3), l.text) }
            return (.paragraph, l.text)
        }

        func join(_ a: String, _ b: String) -> String {
            // "hyphen-" + "ated" → "hyphenated"
            if a.hasSuffix("-"), a.dropLast().last?.isLetter == true, b.first?.isLowercase == true { return String(a.dropLast()) + b }
            return a + " " + b
        }

        var blocks: [(kind: Kind, text: String)] = []
        var previous: Line?
        for line in lines {
            let (kind, text) = classify(line)
            var continues = false
            if let p = previous, let last = blocks.last, p.page == line.page {
                let height = max(1, line.frame.height)
                let gap = p.frame.minY - line.frame.maxY
                let close = gap < height * 0.7 && gap > -height
                let shortAndEnded = p.frame.maxX < rightEdge * 0.8 && ".!?:".contains(p.text.last ?? " ")
                switch (last.kind, kind) {
                case let (.heading(a), .heading(b)): continues = a == b && close && p.size == line.size && !line.bold
                case (.paragraph, .paragraph): continues = close && !shortAndEnded
                case (.item, .paragraph): continues = close && line.frame.minX > p.frame.minX - 1 && !shortAndEnded
                default: continues = false
                }
            }
            if continues { blocks[blocks.count - 1].text = join(blocks[blocks.count - 1].text, text) }
            else { blocks.append((kind, text)) }
            previous = line
        }

        func escape(_ s: String) -> String {
            let escaped = s.replacingOccurrences(of: "<", with: "\\<")
            return escaped.hasPrefix("#") || escaped.hasPrefix(">") ? "\\" + escaped : escaped
        }
        var out = ""
        var lastWasItem = false
        for block in blocks {
            let rendered: String
            var isItem = false
            switch block.kind {
            case .heading(let level): rendered = String(repeating: "#", count: level) + " " + escape(block.text)
            case .item(let marker): rendered = "\(marker) \(escape(block.text))"; isItem = true
            case .paragraph: rendered = escape(block.text)
            }
            if !out.isEmpty { out += isItem && lastWasItem ? "\n" : "\n\n" }
            out += rendered
            lastWasItem = isItem
        }
        return out + "\n"
    }
}
