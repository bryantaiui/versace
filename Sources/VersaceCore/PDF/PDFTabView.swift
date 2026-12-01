import AppKit
import SwiftUI

/// The PDF tab of the menu bar panel: drop files, pick a tool.
struct PDFTabView: View {
    @ObservedObject var store: PDFStore

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: Metrics.headerH)
            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    if let tool = store.tool { PDFToolPanel(store: store, tool: tool).id(tool) } else { home }
                }
                .padding(.top, 6)
                .padding(.bottom, 44)                            // room for the status capsule
            }
        }
        .overlay(alignment: .bottom) { PDFStatusView(store: store).padding(.bottom, 2) }
        .overlay {
            if store.dragActive {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.accentColor.opacity(0.06))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .overlay(alignment: .top) {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.richtext.fill").font(.system(size: 10, weight: .bold))
                            Text("Release to add to PDF Tools").font(rounded(11))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.accentColor, in: Capsule())
                        .shadow(color: .black.opacity(0.20), radius: 6, y: 2)
                        .padding(.top, 36)
                    }
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.12), value: store.dragActive)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if store.tool != nil {
                Button { store.closeTool() } label: { Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)) }
                    .buttonStyle(.plain).help("Back to all tools")
            }
            Text(store.tool?.title ?? "PDF Tools").font(rounded(13)).foregroundStyle(Ink.primary).lineLimit(1)
            if !store.files.isEmpty {
                Chip(text: store.files.count == 1 ? "1 file" : "\(store.files.count) files")
            }
            Spacer()
            if !store.files.isEmpty && store.tool == nil {
                Button { store.clearFiles() } label: { Text("Clear").font(rounded(11)).foregroundStyle(Ink.secondary) }
                    .buttonStyle(.plain)
            }
            PDFPill(title: "Add files", symbol: "plus") { store.chooseFiles() }
            if store.tool == nil {
                PDFPill(title: "Open Studio", symbol: "arrow.up.left.and.arrow.down.right") { store.openStudio() }
            }
            // The run button lives in the header so it never scrolls out of sight.
            if let tool = store.tool {
                PDFPill(title: tool.runTitle, symbol: tool.symbol, prominent: true,
                        disabled: !store.isReady(tool) || store.running != nil || store.isKnownMissing(tool)) { store.run(tool) }
            }
        }
        .foregroundStyle(Ink.secondary)
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.files.isEmpty { dropZone } else { queue }
            ForEach(PDFCategory.allCases) { category in
                VStack(alignment: .leading, spacing: 5) {
                    Text(category.title).font(rounded(11)).foregroundStyle(Ink.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(PDFTool.allCases.filter { $0.category == category }) { PDFToolCard(store: store, tool: $0) }
                    }
                }
            }
        }
    }

    private var dropZone: some View {
        Button { store.chooseFiles() } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.doc").font(.system(size: 18, weight: .medium))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Drop PDFs, images, HTML or Office files here").font(.system(size: 11.5, weight: .medium))
                    Text("or click to choose. Results are saved beside the originals.").font(.system(size: 10.5))
                }
            }
            .foregroundStyle(Ink.secondary)
            .frame(maxWidth: .infinity).frame(height: 54)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Ink.hairline, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 6) {
            PDFFileList(store: store, files: store.files, reorderFor: nil)
            let suggested = PDFTool.suggestions(for: store.files)
            if !suggested.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(suggested) { t in
                        PDFPill(title: t.title, symbol: t.symbol, disabled: store.running != nil) { store.activate(t) }
                    }
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

/// Queued files with remove buttons, and up/down buttons when their order matters.
struct PDFFileList: View {
    @ObservedObject var store: PDFStore
    let files: [URL]
    let reorderFor: PDFTool?

    var body: some View {
        VStack(spacing: 3) {
            ForEach(Array(files.enumerated()), id: \.element) { index, url in
                HStack(spacing: 6) {
                    Image(systemName: PDFFileKind.symbol(url))
                        .font(.system(size: 10.5)).foregroundStyle(Color.accentColor).frame(width: 14)
                    Text(url.lastPathComponent).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.primary)
                        .lineLimit(1).truncationMode(.middle).help(url.path)
                    Spacer(minLength: 4)
                    if let tool = reorderFor, files.count > 1 {
                        button("chevron.up", "Move up", disabled: index == 0) { store.move(url, by: -1, among: tool) }
                        button("chevron.down", "Move down", disabled: index == files.count - 1) { store.move(url, by: 1, among: tool) }
                    }
                    button("xmark", "Remove from this list") { store.remove(url) }
                }
                .frame(height: 18)
            }
        }
    }

    private func button(_ symbol: String, _ help: String, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .bold)).foregroundStyle(Ink.secondary)
                .frame(width: 18, height: 18).background(Color.primary.opacity(0.08), in: Circle())
                .opacity(disabled ? 0.35 : 1)
        }
        .buttonStyle(.plain).disabled(disabled).help(help)
    }
}

private struct PDFToolCard: View {
    @ObservedObject var store: PDFStore
    let tool: PDFTool
    @State private var hover = false

    var body: some View {
        Button { store.activate(tool) } label: {
            HStack(spacing: 7) {
                Image(systemName: tool.symbol).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.accentColor).frame(width: 18)
                Text(tool.title).font(rounded(11.5)).foregroundStyle(Ink.primary).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.leading, 9)
            .padding(.trailing, tool.runsInOneClick ? 26 : 6)
            .frame(height: 38)
            .cardSurface()
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .fill(Color.accentColor.opacity(hover ? 0.10 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(tool.runsInOneClick ? "\(tool.title): runs on the queued files. Use the sliders button for settings." : tool.title)
        .overlay(alignment: .trailing) {
            if tool.runsInOneClick {
                Button { store.open(tool) } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Ink.secondary).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.trailing, 4)
                .help("\(tool.title) settings")
            }
        }
        .disabled(store.running != nil)
    }
}

/// One tool: its files and settings (the run button is in the header).
struct PDFToolPanel: View {
    @ObservedObject var store: PDFStore
    let tool: PDFTool

    var body: some View {
        let usable = tool.usable(store.files)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                if usable.isEmpty {
                    Text(tool == .htmlToPDF ? "Add or drop an HTML file, or enter a web address below." : tool.missingFilesMessage)
                        .font(.system(size: 11)).foregroundStyle(Ink.secondary)
                } else {
                    PDFFileList(store: store, files: usable, reorderFor: tool.minFiles > 1 || tool == .imagesToPDF ? tool : nil)
                }
            }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading).cardSurface()

            PDFDependencyNotice(store: store, tool: tool)

            PDFToolOptions(store: store, tool: tool)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).cardSurface()
        }
    }
}

/// Progress of the running job, or the last message.
struct PDFStatusView: View {
    @ObservedObject var store: PDFStore

    var body: some View {
        Group {
            if let run = store.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(run.tool.workingTitle).font(.system(size: 12))
                    if run.progress > 0 {
                        Text("\(Int(min(1, run.progress) * 100))%").font(rounded(11)).monospacedDigit().foregroundStyle(Ink.secondary)
                    }
                    Button("Cancel") { store.cancel() }.buttonStyle(.plain).font(rounded(12)).foregroundStyle(Color.accentColor)
                }
                .modifier(PDFCapsule(isError: false))
            } else if let t = store.toast {
                HStack(spacing: 8) {
                    Image(systemName: t.isError ? "exclamationmark.triangle.fill" : (t.outputs.isEmpty ? "info.circle.fill" : "checkmark.circle.fill"))
                    Text(t.message).font(.system(size: 11.5)).lineLimit(3).help(t.message)
                    if !t.outputs.isEmpty {
                        Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(t.outputs) }
                            .buttonStyle(.plain).font(rounded(12)).foregroundStyle(Color.accentColor)
                    }
                }
                .modifier(PDFCapsule(isError: t.isError))
                .onTapGesture { store.dismissToast() }
            }
        }
        .padding(.horizontal, 6)
        .animation(.easeOut(duration: 0.15), value: store.toast)
    }
}

private struct PDFCapsule: ViewModifier {
    let isError: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(isError ? AnyShapeStyle(Ink.red) : AnyShapeStyle(.regularMaterial), in: Capsule())
            .overlay(Capsule().strokeBorder(Ink.hairline, lineWidth: 0.5))
            .foregroundStyle(isError ? Color.white : Ink.primary)
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }
}

/// Contextual PDF actions under the Shelf when the selection is all PDFs or all images.
struct ShelfPDFBar: View {
    @ObservedObject var shelf: ShelfModel
    @ObservedObject var pdf: PDFStore

    var body: some View {
        let urls = shelf.selectedURLsOldestFirst
        let actions = ShelfPDFAction.actions(for: urls)
        if pdf.running != nil || pdf.toast != nil {
            PDFStatusView(store: pdf).frame(maxWidth: .infinity).padding(.top, 6)
        } else if !actions.isEmpty {
            FlowLayout(spacing: 6) {                              // wraps rather than clips if the pills don't fit
                ForEach(actions) { a in
                    PDFPill(title: a.title, symbol: a.symbol) { pdf.perform(a, on: urls) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
        }
    }
}
