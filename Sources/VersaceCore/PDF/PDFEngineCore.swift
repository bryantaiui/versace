import Foundation
import PDFKit

// PDFKit facts this file relies on (checked on this Mac, covered by SelfTestPDF):
//  • A PDFPage does not retain its document: keep the document alive for as long as its pages are used.
//  • Reading a link's destination on a document and then saving that same document corrupts the saved link.
//    Destinations are therefore only ever read from a second, throw-away "reader" instance.
//  • Saving an unlocked document keeps its encryption: removing a password means copying pages into a new document.

enum PDFAccess { case modify, copy }

enum PDFLoader {
    /// Open a PDF for a tool, refusing locked files and respecting the owner's restrictions.
    static func open(_ url: URL, for access: PDFAccess, delegate: PDFDocumentDelegate? = nil) throws -> PDFDocument {
        let name = url.lastPathComponent
        guard let doc = PDFDocument(url: url) else { throw PDFError.unreadable(name) }
        if let delegate { doc.delegate = delegate }          // must be set before any page is touched
        if doc.isLocked { throw PDFError.locked(name) }
        if doc.isEncrypted && doc.permissionsStatus != .owner {
            let allowed: Bool
            switch access {
            case .modify: allowed = doc.allowsDocumentChanges && doc.allowsDocumentAssembly
            case .copy: allowed = doc.allowsCopying
            }
            if !allowed { throw PDFError.restricted(name) }
        }
        guard doc.pageCount > 0 else { throw PDFError.unreadable(name) }
        return doc
    }
}

/// A page taken from one of several source documents.
struct PDFPageRef: Equatable, Hashable {
    var source: Int
    var page: Int
    /// Extra clockwise rotation, in multiples of 90.
    var rotation: Int = 0
}

/// A document to copy pages from, plus its throw-away twin for reading link destinations and bookmarks.
struct PDFSource {
    let doc: PDFDocument
    let reader: PDFDocument

    static func open(_ url: URL) throws -> PDFSource {
        PDFSource(doc: try PDFLoader.open(url, for: .modify), reader: try PDFLoader.open(url, for: .modify))
    }
}

/// Builds a new document from pages of others, carrying over links, bookmarks and the title.
enum PDFAssembler {
    private struct Key: Hashable { let source: Int; let page: Int }

    /// The returned document borrows from `sources`: keep them alive until it has been written.
    static func assemble(_ sources: [PDFSource], _ refs: [PDFPageRef], ctx: PDFJobContext? = nil) throws -> PDFDocument {
        let out = PDFDocument()
        var map: [Key: Int] = [:]                              // source page → first position in the output
        for (i, ref) in refs.enumerated() {
            try ctx?.check()
            guard sources.indices.contains(ref.source), let page = sources[ref.source].doc.page(at: ref.page),
                  let copy = page.copy() as? PDFPage else { throw PDFError.invalid("Page \(ref.page + 1) doesn't exist.") }
            if ref.rotation != 0 { copy.rotation = PDFGeometry.normalized(copy.rotation + ref.rotation) }
            out.insert(copy, at: i)
            if map[Key(source: ref.source, page: ref.page)] == nil { map[Key(source: ref.source, page: ref.page)] = i }
            ctx?.progress(i + 1, of: refs.count + 1)
        }

        func destination(_ d: PDFDestination?, source: Int) -> PDFDestination? {
            guard let d, let page = d.page else { return nil }
            let index = sources[source].reader.index(for: page)
            guard index != NSNotFound, let j = map[Key(source: source, page: index)], let target = out.page(at: j) else { return nil }
            return PDFDestination(page: target, at: d.point)
        }

        // Internal links point into the new document; links to pages that were left out are dropped.
        for (i, ref) in refs.enumerated() {
            guard let from = sources[ref.source].reader.page(at: ref.page), let to = out.page(at: i) else { continue }
            let old = from.annotations, new = to.annotations
            guard old.count == new.count else { continue }
            var dead: [PDFAnnotation] = []
            for (a, b) in zip(old, new) where a.type == "Link" {
                guard let d = (a.action as? PDFActionGoTo)?.destination ?? a.destination, d.page != nil else { continue }
                if let moved = destination(d, source: ref.source) { b.action = PDFActionGoTo(destination: moved) }
                else { dead.append(b) }
            }
            dead.forEach(to.removeAnnotation)
        }

        func copyOutline(_ node: PDFOutline, source: Int) -> [PDFOutline] {
            (0..<node.numberOfChildren).compactMap { k in
                guard let child = node.child(at: k) else { return nil }
                let kids = copyOutline(child, source: source)
                let target = destination(child.destination ?? (child.action as? PDFActionGoTo)?.destination, source: source)
                let web = child.action as? PDFActionURL
                guard target != nil || web != nil || !kids.isEmpty else { return nil }
                let copy = PDFOutline()
                copy.label = child.label
                if let target { copy.destination = target } else if let web, let u = web.url { copy.action = PDFActionURL(url: u) }
                for (j, kid) in kids.enumerated() { copy.insertChild(kid, at: j) }
                copy.isOpen = child.isOpen
                return copy
            }
        }
        let root = PDFOutline()
        for s in sources.indices {
            guard let r = sources[s].reader.outlineRoot else { continue }
            for node in copyOutline(r, source: s) { root.insertChild(node, at: root.numberOfChildren) }
        }
        if root.numberOfChildren > 0 { out.outlineRoot = root }
        if let attrs = sources.first?.doc.documentAttributes { out.documentAttributes = attrs }
        return out
    }
}

/// Merge, Split, Organize, Rotate, Crop, Protect and Unlock.
enum PDFEngineCore {
    static func write(_ doc: PDFDocument, to url: URL, options: [PDFDocumentWriteOption: Any] = [:]) throws {
        guard doc.write(to: url, withOptions: options) else {
            throw PDFError.writeFailed("the PDF couldn't be written.")
        }
    }

    /// Write `doc` and move it into place beside `input`.
    static func save(_ doc: PDFDocument, beside input: URL, suffix: String,
                     options: [PDFDocumentWriteOption: Any] = [:], ctx: PDFJobContext? = nil) throws -> URL {
        let scratch = try PDFScratch()
        let tmp = scratch.file("pdf")
        try write(doc, to: tmp, options: options)
        try ctx?.check()
        return try PDFOutputPath.place(tmp, beside: input, suffix: suffix)
    }

    // MARK: Merge

    static func merge(_ urls: [URL], ctx: PDFJobContext? = nil) throws -> URL {
        guard urls.count >= 2 else { throw PDFError.invalid("Pick at least two PDFs to merge.") }
        let sources = try urls.map(PDFSource.open)
        let refs = sources.enumerated().flatMap { i, s in
            (0..<s.doc.pageCount).map { PDFPageRef(source: i, page: $0) }
        }
        let out = try PDFAssembler.assemble(sources, refs, ctx: ctx)
        return try withExtendedLifetime(sources) { try save(out, beside: urls[0], suffix: "-merged", ctx: ctx) }
    }

    // MARK: Split

    static func splitGroups(_ mode: PDFSplitMode, pageCount: Int) throws -> [[Int]] {
        switch mode {
        case .ranges(let text): return try PDFPageRange.groups(text, pageCount: pageCount)
        case .every(let n):
            guard n >= 1 else { throw PDFError.badRange("Each part needs at least one page.") }
            return stride(from: 0, to: pageCount, by: n).map { Array($0..<min($0 + n, pageCount)) }
        case .eachPage: return (0..<pageCount).map { [$0] }
        }
    }

    /// One part → a single PDF; several → a folder of PDFs. Returns that file or folder.
    static func split(_ url: URL, _ mode: PDFSplitMode, ctx: PDFJobContext? = nil) throws -> URL {
        let source = try PDFSource.open(url)
        let count = source.doc.pageCount
        let groups = try splitGroups(mode, pageCount: count)
        if groups.count == 1, groups[0].count == count {
            throw PDFError.badRange("That would just copy the whole document.")
        }
        if groups.count == 1 {
            let out = try PDFAssembler.assemble([source], groups[0].map { PDFPageRef(source: 0, page: $0) }, ctx: ctx)
            return try withExtendedLifetime(source) { try save(out, beside: url, suffix: "-pages", ctx: ctx) }
        }
        let scratch = try PDFScratch()
        let folder = scratch.dir.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let stem = url.deletingPathExtension().lastPathComponent
        let width = String(count).count
        func pad(_ i: Int) -> String { String(format: "%0\(width)d", i + 1) }
        for (n, group) in groups.enumerated() {
            try ctx?.check()
            let out = try PDFAssembler.assemble([source], group.map { PDFPageRef(source: 0, page: $0) })
            let label = group.count == 1 ? "p\(pad(group[0]))" : "p\(pad(group[0]))-\(pad(group[group.count - 1]))"
            let named = folder.appendingPathComponent("\(stem)-\(label).pdf")
            let dest = FS.exists(named.path) ? PDFOutputPath.unique(beside: named, suffix: "") : named
            try write(out, to: dest)
            ctx?.progress(n + 1, of: groups.count)
        }
        return try withExtendedLifetime(source) {
            try PDFOutputPath.place(folder, beside: url, suffix: "-pages", ext: nil)
        }
    }

    // MARK: Organize

    /// Reorder, delete, duplicate and insert pages: `pages` is the new document, drawn from `inputs`.
    static func organize(_ inputs: [URL], pages: [PDFPageRef], ctx: PDFJobContext? = nil) throws -> URL {
        guard let first = inputs.first else { throw PDFError.invalid("Nothing to organize.") }
        guard !pages.isEmpty else { throw PDFError.invalid("A PDF needs at least one page.") }
        let sources = try inputs.map(PDFSource.open)
        let out = try PDFAssembler.assemble(sources, pages, ctx: ctx)
        return try withExtendedLifetime(sources) { try save(out, beside: first, suffix: "-organized", ctx: ctx) }
    }

    // MARK: Rotate & crop

    static func rotate(_ url: URL, degrees: Int, scope: PDFPageScope, ctx: PDFJobContext? = nil) throws -> URL {
        guard degrees % 90 == 0, PDFGeometry.normalized(degrees) != 0 else {
            throw PDFError.invalid("Rotate by 90°, 180° or 270°.")
        }
        let doc = try PDFLoader.open(url, for: .modify)
        for i in try scope.indices(pageCount: doc.pageCount) {
            try ctx?.check()
            guard let page = doc.page(at: i) else { continue }
            page.rotation = PDFGeometry.normalized(page.rotation + degrees)
        }
        return try save(doc, beside: url, suffix: "-rotated", ctx: ctx)
    }

    static let minimumCropSide: CGFloat = 18

    static func crop(_ url: URL, margins: PDFMargins, scope: PDFPageScope, ctx: PDFJobContext? = nil) throws -> URL {
        guard !margins.isZero, min(margins.top, margins.left, margins.bottom, margins.right) >= 0 else {
            throw PDFError.invalid("Set at least one margin to crop (no negative values).")
        }
        let doc = try PDFLoader.open(url, for: .modify)
        for i in try scope.indices(pageCount: doc.pageCount) {
            try ctx?.check()
            guard let page = doc.page(at: i) else { continue }
            let box = PDFGeometry.inset(page.bounds(for: .cropBox), by: margins, rotation: page.rotation)
                .intersection(page.bounds(for: .mediaBox))
            guard box.width >= minimumCropSide, box.height >= minimumCropSide else {
                throw PDFError.invalid("Those margins leave nothing of page \(i + 1).")
            }
            page.setBounds(box, for: .cropBox)
        }
        return try save(doc, beside: url, suffix: "-cropped", ctx: ctx)
    }

    // MARK: Protect & unlock

    /// Password-protect with PDFKit's standard PDF encryption (128-bit).
    static func protect(_ url: URL, user: String, owner: String, ctx: PDFJobContext? = nil) throws -> URL {
        guard !user.isEmpty else { throw PDFError.invalid("Enter a password.") }
        guard user.allSatisfy(\.isASCII), owner.allSatisfy(\.isASCII) else {
            throw PDFError.invalid("PDF passwords can only use plain (ASCII) characters.")
        }
        guard user.count <= 32, owner.count <= 32 else {
            throw PDFError.invalid("PDF passwords are limited to 32 characters.")
        }
        let doc = try PDFLoader.open(url, for: .modify)
        if doc.isEncrypted { throw PDFError.alreadyProtected(url.lastPathComponent) }
        let scratch = try PDFScratch()
        let tmp = scratch.file("pdf")
        try write(doc, to: tmp, options: [
            .userPasswordOption: user,
            .ownerPasswordOption: owner.isEmpty ? user : owner,
            PDFDocumentWriteOption(rawValue: kCGPDFContextEncryptionKeyLength as String): 128,
        ])
        // Never hand back a file that opens without the password.
        guard PDFDocument(url: tmp)?.isLocked == true else { throw PDFError.writeFailed("the password wasn't applied.") }
        try ctx?.check()
        return try PDFOutputPath.place(tmp, beside: url, suffix: "-protected")
    }

    /// Save a copy without password protection. Needs the real password; owner restrictions need the owner password.
    static func unlock(_ url: URL, password: String, ctx: PDFJobContext? = nil) throws -> URL {
        let name = url.lastPathComponent
        func openUnlocked() throws -> PDFDocument {
            guard let doc = PDFDocument(url: url) else { throw PDFError.unreadable(name) }
            guard doc.isEncrypted else { throw PDFError.notProtected(name) }
            let wasLocked = doc.isLocked
            let accepted = doc.unlock(withPassword: password)
            if wasLocked && (!accepted || doc.isLocked) { throw PDFError.wrongPassword(name) }
            if doc.permissionsStatus != .owner {
                let restricted = !(doc.allowsPrinting && doc.allowsCopying && doc.allowsDocumentChanges
                    && doc.allowsDocumentAssembly && doc.allowsCommenting && doc.allowsFormFieldEntry
                    && doc.allowsContentAccessibility)
                if restricted { throw PDFError.needsOwnerPassword(name) }
                // Opened without needing a password and unrestricted: the one typed must still be right.
                if !wasLocked { throw PDFError.wrongPassword(name) }
            }
            return doc
        }
        let source = PDFSource(doc: try openUnlocked(), reader: try openUnlocked())
        guard source.doc.pageCount > 0 else { throw PDFError.unreadable(name) }
        let out = try PDFAssembler.assemble([source], (0..<source.doc.pageCount).map { PDFPageRef(source: 0, page: $0) }, ctx: ctx)
        return try withExtendedLifetime(source) { try save(out, beside: url, suffix: "-unlocked", ctx: ctx) }
    }
}
