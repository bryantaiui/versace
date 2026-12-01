import AppKit
import SwiftUI

// Parameter forms and small controls shared by the PDF tab (and the Studio window).

/// Capsule button in the Versace style.
struct PDFPill: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
                Text(title).font(rounded(11.5)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(prominent ? Color.white : Color.accentColor)
            .padding(.horizontal, 9).frame(height: 24)
            .background(prominent ? Color.accentColor : Color.accentColor.opacity(0.15), in: Capsule())
            .contentShape(Capsule())
            .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// A labelled row inside an options card.
struct PDFRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(Ink.secondary).frame(width: 70, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 22)
    }
}

struct PDFScopeRow: View {
    @Binding var scope: PDFPageScope

    private enum Kind: String, CaseIterable { case all, odd, even, custom }
    private var kind: Binding<Kind> {
        Binding(get: {
            switch scope { case .all: .all; case .odd: .odd; case .even: .even; case .custom: .custom }
        }, set: { k in
            switch k { case .all: scope = .all; case .odd: scope = .odd; case .even: scope = .even; case .custom: scope = .custom("1") }
        })
    }
    private var text: Binding<String> {
        Binding(get: { if case .custom(let t) = scope { t } else { "" } }, set: { scope = .custom($0) })
    }

    var body: some View {
        PDFRow(label: "Pages") {
            Picker("Pages", selection: kind) {
                Text("All").tag(Kind.all)
                Text("Odd").tag(Kind.odd)
                Text("Even").tag(Kind.even)
                Text("Some").tag(Kind.custom)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 210)
        }
        if case .custom = scope {
            PDFRow(label: "Which") { TextField("1-3, 5", text: text).textFieldStyle(.roundedBorder) }
        }
    }
}

struct PDFSwatches: View {
    @Binding var color: PDFColor

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PDFColor.swatches, id: \.self) { c in
                Button { color = c } label: {
                    Circle().fill(Color(cgColor: c.cgColor))
                        .frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                        .padding(2)
                        .overlay(Circle().strokeBorder(color == c ? Color.accentColor : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct PDFNumberField: View {
    @Binding var value: Double
    var width: CGFloat = 52

    var body: some View {
        TextField("0", value: $value, format: .number)
            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: width)
    }
}

struct PDFValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format: (Double) -> String

    var body: some View {
        HStack(spacing: 6) {
            Slider(value: $value, in: range).controlSize(.small)
            Text(format(value)).font(rounded(10.5)).monospacedDigit().foregroundStyle(Ink.secondary)
                .frame(width: 38, alignment: .trailing)
        }
    }
}

/// The settings of one tool. Nothing here runs anything.
struct PDFToolOptions: View {
    @ObservedObject var store: PDFStore
    let tool: PDFTool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch tool {
            case .merge: note("Pages are joined in the order the files are listed.")
            case .split: split
            case .compress: compress
            case .rotate: rotate
            case .crop: crop
            case .protect: protect
            case .unlock: unlock
            case .watermark: watermark
            case .pageNumbers: pageNumbers
            case .pdfToJPG: jpg
            case .imagesToPDF: images
            case .ocr: ocr
            case .htmlToPDF: html
            case .wordToPDF, .pptToPDF, .excelToPDF:
                note("Converted by LibreOffice on this Mac. Layout can differ slightly from Microsoft Office.")
            case .pdfToWord: note("Best-effort layout reconstruction: complex columns and heavy graphics may shift.")
            case .pdfToPPT: note("One slide per page: graphics as the background, text in editable boxes.")
            case .pdfToExcel: excel
            case .pdfToMarkdown: markdown
            case .organize, .compare, .edit, .sign, .forms, .scan: note("\(tool.title) opens in PDF Studio.")
            }
        }
        .controlSize(.small)
        .font(.system(size: 11))
        .onAppear { if tool.dependency != nil || tool == .pdfToMarkdown { store.refreshSidecar() } }
    }

    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 10.5)).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var split: some View {
        Picker("Split", selection: $store.splitKind) {
            ForEach(PDFStore.SplitKind.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        switch store.splitKind {
        case .ranges:
            PDFRow(label: "Ranges") { TextField("1-3, 5, 8-10", text: $store.splitRanges).textFieldStyle(.roundedBorder) }
            note("Each range becomes its own PDF.")
        case .every:
            PDFRow(label: "Pages each") {
                Stepper(value: $store.splitEvery, in: 1...999) { Text("\(store.splitEvery)").monospacedDigit() }
            }
        case .eachPage: note("Every page becomes its own PDF.")
        }
    }

    @ViewBuilder private var compress: some View {
        Picker("Quality", selection: $store.compressPreset) {
            ForEach(PDFCompressPreset.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        note("Images are reduced to \(store.compressPreset.dpi) dpi. Text stays sharp. Nothing is saved if the file can't get smaller.")
    }

    @ViewBuilder private var rotate: some View {
        PDFRow(label: "Turn") {
            Picker("Turn", selection: $store.rotateDegrees) {
                Text("Right").tag(90)
                Text("180°").tag(180)
                Text("Left").tag(270)
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        PDFScopeRow(scope: $store.rotateScope)
    }

    @ViewBuilder private var crop: some View {
        PDFRow(label: "Top / Bottom") {
            HStack(spacing: 6) { PDFNumberField(value: $store.cropMargins.top); PDFNumberField(value: $store.cropMargins.bottom) }
        }
        PDFRow(label: "Left / Right") {
            HStack(spacing: 6) { PDFNumberField(value: $store.cropMargins.left); PDFNumberField(value: $store.cropMargins.right) }
        }
        PDFScopeRow(scope: $store.cropScope)
        note("Margins are in points (72 per inch), as the page is displayed. Cropping hides content; it doesn't erase it.")
    }

    @ViewBuilder private var protect: some View {
        PDFRow(label: "Password") { SecureField("Needed to open", text: $store.password).textFieldStyle(.roundedBorder) }
        PDFRow(label: "Again") { SecureField("Repeat it", text: $store.passwordAgain).textFieldStyle(.roundedBorder) }
        PDFRow(label: "Owner") { SecureField("Optional", text: $store.ownerPassword).textFieldStyle(.roundedBorder) }
        note("Standard 128-bit PDF encryption. It deters casual access; don't rely on it for highly sensitive files.")
    }

    @ViewBuilder private var unlock: some View {
        PDFRow(label: "Password") { SecureField("The PDF's password", text: $store.password).textFieldStyle(.roundedBorder) }
        note("Saves a copy without password protection.")
    }

    @ViewBuilder private var watermark: some View {
        PDFRow(label: "Image") {
            HStack(spacing: 6) {
                if let url = store.watermark.imageURL {
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Button("Remove") { store.watermark.imageURL = nil }
                } else {
                    Button("Choose…") { store.chooseWatermarkImage() }
                }
            }
        }
        if store.watermark.imageURL == nil {
            PDFRow(label: "Text") { TextField("Watermark text", text: $store.watermark.text).textFieldStyle(.roundedBorder) }
            PDFRow(label: "Font") {
                HStack(spacing: 6) {
                    Picker("Font", selection: $store.watermark.font) {
                        ForEach(PDFFontChoice.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                    PDFNumberField(value: $store.watermark.fontSize, width: 44)
                    Text("pt").foregroundStyle(Ink.secondary)
                }
            }
            PDFRow(label: "Color") { PDFSwatches(color: $store.watermark.color) }
        } else {
            PDFRow(label: "Size") {
                PDFValueSlider(value: $store.watermark.imageScale, range: 0.05...1) { "\(Int($0 * 100))%" }
            }
        }
        PDFRow(label: "Opacity") { PDFValueSlider(value: $store.watermark.opacity, range: 0.05...1) { "\(Int($0 * 100))%" } }
        PDFRow(label: "Angle") { PDFValueSlider(value: $store.watermark.angle, range: -90...90) { "\(Int($0))°" } }
        PDFRow(label: "Layout") {
            HStack(spacing: 8) {
                Toggle("Tiled", isOn: $store.watermark.tiled).toggleStyle(.checkbox)
                if !store.watermark.tiled {
                    PDFAnchorGrid(anchor: $store.watermark.anchor)
                }
            }
        }
        PDFScopeRow(scope: $store.watermark.scope)
    }

    @ViewBuilder private var pageNumbers: some View {
        PDFRow(label: "Position") {
            Picker("Position", selection: $store.numbers.position) {
                ForEach(PDFNumberPosition.allCases) { Text($0.title).tag($0) }
            }.labelsHidden().fixedSize()
        }
        PDFRow(label: "Format") {
            Picker("Format", selection: $store.numbers.format) {
                ForEach(PDFNumberFormat.allCases) { Text($0.title).tag($0) }
            }.labelsHidden().fixedSize()
        }
        PDFRow(label: "Start at") {
            HStack(spacing: 10) {
                Stepper(value: $store.numbers.start, in: 0...9999) { Text("\(store.numbers.start)").monospacedDigit() }
                Toggle("Skip first page", isOn: $store.numbers.skipFirst).toggleStyle(.checkbox)
            }
        }
        PDFRow(label: "Font") {
            HStack(spacing: 6) {
                Picker("Font", selection: $store.numbers.font) {
                    ForEach(PDFFontChoice.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().fixedSize()
                PDFNumberField(value: $store.numbers.fontSize, width: 40)
                Text("pt").foregroundStyle(Ink.secondary)
            }
        }
        PDFRow(label: "Color") { PDFSwatches(color: $store.numbers.color) }
        PDFRow(label: "Margin") { PDFValueSlider(value: $store.numbers.margin, range: 8...96) { "\(Int($0))pt" } }
    }

    @ViewBuilder private var jpg: some View {
        PDFRow(label: "DPI") {
            Picker("DPI", selection: $store.jpg.dpi) {
                ForEach(PDFJPGOptions.dpiChoices, id: \.self) { Text("\($0)").tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
        }
        PDFRow(label: "Quality") { PDFValueSlider(value: $store.jpg.quality, range: 0.3...1) { "\(Int($0 * 100))%" } }
        PDFScopeRow(scope: $store.jpg.scope)
    }

    @ViewBuilder private var excel: some View {
        PDFRow(label: "Sheets") {
            Picker("Sheets", selection: $store.excelCombined) {
                Text("Per table").tag(false)
                Text("Combined").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 170)
        }
        note("Extracts tables only. Scanned pages need OCR first.")
    }

    @ViewBuilder private var markdown: some View {
        if store.sidecar?.pythonReady == true {
            note("Headings, tables, lists and links, using the Python sidecar.")
        } else {
            note("Basic text, headings and lists. Install the Python sidecar for tables and links:")
            PDFCommandRow(command: PDFSetupCard.pythonCommand)
        }
    }

    @ViewBuilder private var ocr: some View {
        PDFOCRRows(options: $store.ocr)
        Toggle("Skip pages that already have text", isOn: $store.ocr.skipTextPages).toggleStyle(.checkbox)
        note("Recognised on this Mac. Adds an invisible text layer so the PDF can be searched and copied.")
    }

    @ViewBuilder private var html: some View {
        PDFRow(label: "Page size") {
            Picker("Page size", selection: $store.html.pageSize) {
                Text("A4").tag(PDFPageSizeChoice.a4)
                Text("Letter").tag(PDFPageSizeChoice.letter)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 140)
        }
        PDFRow(label: "Layout") { Toggle("Landscape", isOn: $store.html.landscape).toggleStyle(.checkbox) }
        PDFRow(label: "Margin") { PDFValueSlider(value: $store.html.margin, range: 0...72) { "\(Int($0))pt" } }
        note("HTML files are converted offline.")
        Divider()
        PDFRow(label: "Web page") {
            TextField("https://…", text: $store.webAddress).textFieldStyle(.roundedBorder)
                .onSubmit { store.convertWebPage() }
        }
        HStack {
            PDFPill(title: "Convert Web Page", symbol: "globe",
                    disabled: store.webAddress.isEmpty || store.running != nil) { store.convertWebPage() }
            Spacer(minLength: 0)
        }
        note("Uses the network, only when you press this. Saved to Downloads.")
    }

    @ViewBuilder private var images: some View {
        PDFRow(label: "Page size") {
            Picker("Page size", selection: $store.images.pageSize) {
                ForEach(PDFPageSizeChoice.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
        }
        if store.images.pageSize != .fit {
            PDFRow(label: "Orientation") {
                Picker("Orientation", selection: $store.images.orientation) {
                    ForEach(PDFOrientationChoice.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
        PDFRow(label: "Margin") { PDFValueSlider(value: $store.images.margin, range: 0...72) { "\(Int($0))pt" } }
    }
}

/// A command to run in Terminal, with a copy button. Versace never runs it for you.
struct PDFCommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(command).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(.plain).foregroundStyle(Color.accentColor).help("Copy")
        }
        .padding(7)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The setup card for `tool`, or nothing when it has all it needs (or hasn't been checked yet).
struct PDFDependencyNotice: View {
    @ObservedObject var store: PDFStore
    let tool: PDFTool

    var body: some View {
        if let need = tool.dependency, store.isKnownMissing(tool) { PDFSetupCard(store: store, need: need) }
    }
}

/// Shown when a conversion's outside software isn't there.
struct PDFSetupCard: View {
    @ObservedObject var store: PDFStore
    let need: PDFDependency

    static var pythonCommand: String {
        let path = PDFSidecar.paths.setupScript?.path ?? "Tools/setup-pdf-sidecar.sh"
        return "\"\(path)\""
    }
    static let officeCommand = "brew install --cask libreoffice"

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(need.title, systemImage: "wrench.and.screwdriver").font(rounded(12))
            Text(need == .libreOffice
                    ? "Install it once, in Terminal:"
                    : "Set it up once, in Terminal. This downloads Python packages from PyPI (Python 3.10+).")
                .font(.system(size: 10.5)).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
            PDFCommandRow(command: need == .libreOffice ? Self.officeCommand : Self.pythonCommand)
            HStack(spacing: 8) {
                PDFPill(title: "Check again", symbol: "arrow.clockwise") { store.refreshSidecar() }
                Text("Every other PDF tool works without it.").font(.system(size: 10)).foregroundStyle(Ink.tertiary)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }
}

/// Language and accuracy of text recognition.
struct PDFOCRRows: View {
    @Binding var options: PDFOCROptions

    var body: some View {
        let languages = PDFOCR.supportedLanguages(accurate: options.accurate)
        PDFRow(label: "Language") {
            Picker("Language", selection: $options.language) {
                Text("Automatic").tag(String?.none)
                ForEach(languages, id: \.self) { code in
                    Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(String?.some(code))
                }
            }.labelsHidden().frame(maxWidth: 180)
        }
        PDFRow(label: "Accuracy") {
            Picker("Accuracy", selection: Binding(get: { options.accurate }, set: { accurate in
                options.accurate = accurate
                // The fast recogniser knows fewer languages.
                if let l = options.language, !PDFOCR.supportedLanguages(accurate: accurate).contains(l) { options.language = nil }
            })) {
                Text("Accurate").tag(true)
                Text("Fast").tag(false)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 160)
        }
    }
}

/// 3×3 position picker.
struct PDFAnchorGrid: View {
    @Binding var anchor: PDFAnchor

    var body: some View {
        VStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 2) {
                    ForEach(PDFAnchor.allCases[(row * 3)..<(row * 3 + 3)]) { a in
                        Button { anchor = a } label: {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(anchor == a ? Color.accentColor : Color.primary.opacity(0.14))
                                .frame(width: 14, height: 10)
                        }
                        .buttonStyle(.plain)
                        .help(a.rawValue)
                    }
                }
            }
        }
    }
}
