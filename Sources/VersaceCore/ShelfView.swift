import AppKit
import SwiftUI

private struct CardFramesKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Shelf tab: park files here, drag them out anywhere. A reference list only — files are never copied.
struct ShelfView: View {
    @ObservedObject var s: ShelfModel
    /// Pin button: keep the Shelf floating on every Desktop.
    var pinned: Binding<Bool>? = nil
    /// PDF quick actions for the selection.
    var pdf: PDFStore? = nil
    @State private var cardFrames: [UUID: CGRect] = [:]
    @State private var marqueeStart: CGPoint? = nil
    @State private var marqueeCurrent: CGPoint? = nil
    @State private var baseSelection = Set<UUID>()

    private var marqueeRect: CGRect? {
        guard let a = marqueeStart, let b = marqueeCurrent else { return nil }
        let w = abs(b.x - a.x), h = abs(b.y - a.y)
        guard w > 3 || h > 3 else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: w, height: h)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: Metrics.headerH)
                .animation(.easeOut(duration: 0.14), value: s.isInternalDrag)
                .animation(.easeOut(duration: 0.14), value: s.copiedToast)
            content
            if let pdf { ShelfPDFBar(shelf: s, pdf: pdf) }
        }
        .onDisappear {
            marqueeStart = nil
            marqueeCurrent = nil
            baseSelection = []
        }
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        if s.isInternalDrag {
            HStack(spacing: 6) {
                Image(systemName: s.trashHover ? "trash.fill" : "trash").font(.system(size: 11, weight: .bold))
                Text(s.trashHover ? "Release to remove (\(s.draggingShelfIDs.count))" : "Drag here to remove")
                    .font(rounded(11.5))
            }
            .foregroundStyle(s.trashHover ? Color.white : Ink.red)
            .frame(maxWidth: .infinity).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Ink.red.opacity(s.trashHover ? 0.75 : 0.14)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Ink.red.opacity(s.trashHover ? 1 : 0.5), lineWidth: s.trashHover ? 1.5 : 1))
            .animation(.easeOut(duration: 0.12), value: s.trashHover)
        } else {
            HStack(spacing: 8) {
                Text("Shelf").font(rounded(13)).foregroundStyle(Ink.primary)
                if !s.shelf.isEmpty {
                    let n = s.selected.count
                    Chip(text: n > 0 ? "\(n) selected" : "\(s.shelf.count)",
                         fg: n > 0 ? Color.accentColor : Ink.secondary,
                         bg: n > 0 ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.10))
                }
                if s.copiedToast {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                        Text("Copied").font(rounded(10.5))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7).frame(height: 16)
                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                    .transition(.opacity)
                }
                Spacer()
                if s.canUndoShelf {
                    Button { s.undoShelfRemove() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 9.5, weight: .bold))
                            Text("Undo").font(rounded(11))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8).frame(height: 22)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                    }.buttonStyle(.plain)
                }
                if let pinned {
                    Button { pinned.wrappedValue.toggle() } label: {
                        Image(systemName: pinned.wrappedValue ? "pin.fill" : "pin")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(pinned.wrappedValue ? Color.accentColor : Ink.secondary)
                            .frame(width: 26, height: 22)
                            .background(pinned.wrappedValue ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(pinned.wrappedValue ? "Pinned: stays open on every Desktop. Click to unpin." : "Pin: keep this panel open on every Desktop")
                }
                if !s.shelf.isEmpty {
                    if !s.selected.isEmpty {
                        Button { s.clearSelection() } label: {
                            Text("Deselect").font(rounded(11)).foregroundStyle(Ink.secondary)
                        }.buttonStyle(.plain)
                    }
                    TrashHeaderButton(hasSelection: !s.selected.isEmpty) {
                        if s.selected.isEmpty { s.clearShelf() } else { s.removeSelected() }
                    }
                }
            }
        }
    }

    // MARK: Content

    private var content: some View {
        ZStack(alignment: .topLeading) {
            if s.shelf.isEmpty && s.activeDownloads.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 22, weight: .medium))
                    Text("Drop files here — or onto the menu bar icon")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("Screenshots and downloads land here automatically")
                        .font(.system(size: 10.5, weight: .regular))
                }
                .foregroundStyle(Ink.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.04)))
            } else {
                GeometryReader { geo in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.cardW), spacing: 8, alignment: .top)],
                                  alignment: .leading, spacing: 8) {
                            ForEach(s.activeDownloads, id: \.self) { DownloadingCard(name: $0) }
                            ForEach(s.shelf) { item in
                                ShelfCard(s: s, item: item, isNew: item.id == s.lastAddedID,
                                          isSelected: s.selected.contains(item.id))
                                    .background(GeometryReader { g in
                                        Color.clear.preference(key: CardFramesKey.self,
                                                               value: [item.id: g.frame(in: .named("shelfContent"))])
                                    })
                            }
                        }
                        .padding(6)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .topLeading)
                        .background(marquee)
                        .overlay(alignment: .topLeading) { marqueeOverlay }
                        .coordinateSpace(name: "shelfContent")
                    }
                }
                .opacity(s.dragActive ? 0.88 : 1)
            }
            if s.dragActive {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.accentColor.opacity(0.06))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .overlay(alignment: .top) {
                        HStack(spacing: 5) {
                            Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 10, weight: .bold))
                            Text("Release to add to Shelf").font(rounded(11))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.accentColor, in: Capsule())
                        .shadow(color: .black.opacity(0.20), radius: 6, y: 2)
                        .padding(.top, 8)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .onPreferenceChange(CardFramesKey.self) { cardFrames = $0 }
        .frame(maxHeight: .infinity)
        .animation(.easeOut(duration: 0.12), value: s.dragActive)
    }

    private var marquee: some View {
        MarqueeBackground(
            onStart: { pt, mods in
                s.onFocusPanel?()
                s.lastAddedID = nil
                marqueeStart = pt
                marqueeCurrent = pt
                baseSelection = (mods.contains(.command) || mods.contains(.shift)) ? s.selected : []
                if baseSelection.isEmpty { s.clearSelection() }
            },
            onDrag: { pt in
                marqueeCurrent = pt
                if let rect = marqueeRect {
                    let hit = Set(cardFrames.compactMap { id, f in f.intersects(rect) ? id : nil })
                    let next = baseSelection.union(hit)
                    if s.selected != next { s.selected = next }
                }
            },
            onEnd: {
                if marqueeRect == nil && baseSelection.isEmpty { s.clearSelection() }
                marqueeStart = nil
                marqueeCurrent = nil
                baseSelection = []
            })
    }

    @ViewBuilder private var marqueeOverlay: some View {
        if let rect = marqueeRect {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.accentColor.opacity(0.18))
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Cards

private struct CardThumbnailView: View {
    let path: String
    @ObservedObject private var cache = ThumbCache.shared

    var body: some View {
        let thumb = cache.thumb(for: path)
        ZStack {
            Color.primary.opacity(0.05)
            if let thumb {
                if thumb.isPreview {
                    Image(nsImage: thumb.image).resizable().scaledToFill()
                } else {
                    Image(nsImage: thumb.image).resizable().scaledToFit().padding(18)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .animation(.easeOut(duration: 0.18), value: thumb != nil)
        .onAppear { cache.load(path) }
    }
}

struct DownloadingCard: View {
    let name: String

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Color.primary.opacity(0.05)
                VStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Downloading…")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 112, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.secondary)
                .lineLimit(1).truncationMode(.middle).frame(width: 112)
        }
        .padding(6)
        .frame(width: Metrics.cardW, height: Metrics.cardH)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
    }
}

struct ShelfCard: View {
    let s: ShelfModel
    let item: ShelfItem
    var isNew = false
    var isSelected = false
    @State private var hover = false

    var body: some View {
        let badge = s.showDisplayBadges ? item.display : nil
        VStack(spacing: 5) {
            CardThumbnailView(path: item.path)
                .frame(width: 112, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    if let badge {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder((badge == .external ? Ink.cyan : Ink.red).opacity(0.90), lineWidth: 1.5)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let badge {
                        Image(systemName: badge == .external ? "display" : "laptopcomputer")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.black)
                            .frame(width: 20, height: 15)
                            .background(badge == .external ? Ink.cyan : Ink.red, in: Capsule())
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                            .padding(5)
                    }
                }
            Text(item.name).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.primary)
                .lineLimit(1).truncationMode(.middle).frame(width: 112)
        }
        .padding(6)
        .frame(width: Metrics.cardW, height: Metrics.cardH)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(isSelected ? Color.accentColor.opacity(0.22) : (isNew ? Color.accentColor.opacity(0.08) : Ink.card)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2))
        .animation(.easeOut(duration: 0.15), value: isSelected)
        // One mouse layer: select (click/⌘/⇧), Quick Look (double-click), context menu, multi-file drag.
        .overlay(CardInteraction(
            onClick: { s.click(item, mods: $0) },
            onDouble: { s.quickLook(item: item) },
            onHover: { hover = $0 },
            dragItems: { s.dragItems(for: item) },
            onDragBegan: { items in s.draggingShelfIDs = Set(items.map(\.id)) },
            onDragEnded: { op in
                let ids = s.draggingShelfIDs
                s.draggingShelfIDs = []
                s.trashHover = false
                if op != [] && s.autoRemoveOnDrag { s.removeIDs(ids) }
            },
            onQuickLook: { s.quickLook(item: item) },
            onCopy: {
                if !s.selected.contains(item.id) { s.click(item, mods: []) }
                s.copySelectedToClipboard()
            },
            onReveal: { NSWorkspace.shared.activateFileViewerSelecting([item.url]) },
            onOpen: { NSWorkspace.shared.open(item.url) },
            onRemove: { if s.selected.contains(item.id) { s.removeSelected() } else { s.removeFromShelf(item) } },
            onClearAll: { s.clearShelf() },
            removeTitle: {
                (s.selected.contains(item.id) && s.selected.count > 1)
                    ? "Remove \(s.selected.count) files from Shelf"
                    : "Remove from Shelf"
            }))
        // Buttons above the mouse layer.
        .overlay(alignment: .topLeading) {
            if hover {
                Button { s.quickLook(item: item) } label: {
                    Image(systemName: "eye.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.white)
                        .frame(width: 20, height: 20).background(Color.black.opacity(0.55), in: Circle())
                }.buttonStyle(.plain).padding(10)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isNew && !isSelected {
                Circle().fill(Color.accentColor).frame(width: 7, height: 7).padding(10)
            }
        }
        .help(item.path)
    }
}

private struct TrashHeaderButton: View {
    let hasSelection: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: hover ? "trash.fill" : "trash")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(hover ? Ink.red : Ink.secondary)
                .frame(width: 26, height: 22)
                .background((hover ? Ink.red.opacity(0.20) : Color.primary.opacity(0.08)), in: Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(hasSelection ? "Remove selected (⌫)" : "Clear Shelf (⌘⌫)")
    }
}
