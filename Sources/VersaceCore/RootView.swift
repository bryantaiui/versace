import AppKit
import SwiftUI

/// The popover's content: the tab bar, the selected tab, and a small settings menu.
struct RootView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider().opacity(0.5).padding(.horizontal, Metrics.pad)
            Group {
                switch state.selectedTab {
                case .shelf:
                    ShelfView(s: state.shelf, pinned: $state.panelPinned, pdf: state.pdf)
                case .grades:
                    GradesView(store: state.grades, compact: true)
                case .sound:
                    SoundView(store: state.sound)
                case .monitor:
                    MonitorView(store: state.monitor)
                case .math:
                    MathView(store: state.math, editing: $state.editing, compact: true)
                case .ports:
                    PortsView(store: state.ports)
                case .display:
                    DisplayView(store: state.display)
                case .pdf:
                    PDFTabView(store: state.pdf)
                }
            }
            .padding(Metrics.pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: Metrics.popoverW, height: Metrics.popoverH)
        .overlay(alignment: .bottom) {
            if let drag = state.panelDrag {
                PanelDropDock(drag: drag)
                    .padding(.horizontal, Metrics.pad)
                    .padding(.bottom, Metrics.pad)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.14), value: state.panelDrag)
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.primary) { tab in
                let badged = (tab == .shelf && !state.shelf.shelf.isEmpty)
                let drag = state.panelDrag
                let dropAvailable = drag != nil && tab == .shelf
                let dropActive = tab == .shelf && drag?.target == .shelf
                TabButton(tab: tab, selected: state.selectedTab == tab, badge: badged,
                          dropAvailable: dropAvailable, dropActive: dropActive) {
                    state.selectedTab = tab
                }
            }
            MoreTabMenu(state: state)
            SettingsMenu(state: state)
        }
        .padding(.horizontal, 10)
        .frame(height: Metrics.tabBarH)
    }
}

private struct PanelDropDock: View {
    let drag: PanelDragState

    var body: some View {
        HStack(spacing: 10) {
            dockButton(
                title: "Add to Shelf",
                subtitle: drag.fileCount == 1 ? "Park 1 file & drag out" : "Park \(drag.fileCount) files & drag out",
                symbol: "tray.and.arrow.down.fill",
                active: drag.target == .shelf,
                enabled: true
            )
            dockButton(
                title: "Add to PDF Tools",
                subtitle: drag.pdfCompatible ? "Merge, compress, OCR, edit…" : "PDF, image, HTML or Office only",
                symbol: "doc.richtext.fill",
                active: drag.target == .pdf,
                enabled: drag.pdfCompatible
            )
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Ink.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
    }

    private func dockButton(title: String, subtitle: String, symbol: String,
                            active: Bool, enabled: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? Color.white : (enabled ? Color.accentColor : Ink.tertiary))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(rounded(12))
                    .foregroundStyle(active ? Color.white : (enabled ? Ink.primary : Ink.secondary))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(active ? Color.white.opacity(0.88) : Ink.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(active ? (enabled ? Color.accentColor : Ink.red.opacity(0.85)) : Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(active ? Color.white.opacity(0.35) : Ink.hairline, lineWidth: active ? 1 : 0.5)
        )
        .opacity(enabled ? 1 : 0.72)
    }
}

private struct TabButton: View {
    let tab: AppTab
    let selected: Bool
    var badge = false
    var dropAvailable = false
    var dropActive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: tab.symbol).font(.system(size: 14, weight: .medium))
                    if badge {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6).offset(x: 5, y: -2)
                    }
                }
                Text(tab.title).font(.system(size: 9.5, weight: .medium))
            }
            .foregroundStyle(dropActive || selected ? Color.accentColor : Ink.secondary)
            .frame(maxWidth: .infinity).frame(height: 38)
            .background(Capsule().fill(dropActive ? Color.accentColor.opacity(0.24) : (selected ? Color.accentColor.opacity(0.14) : .clear)))
            .overlay {
                if dropActive {
                    Capsule().strokeBorder(Color.accentColor, lineWidth: 1.5)
                } else if dropAvailable {
                    Capsule().strokeBorder(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tab.title)
    }
}

private struct MoreTabMenu: View {
    @ObservedObject var state: AppState

    var body: some View {
        let overflowActive = !state.selectedTab.isPrimary
        let showBadge = overflowActive || state.sound.devices.micMuted
        let drag = state.panelDrag
        let pdfDrop = drag != nil && drag?.target == .pdf
        Menu {
            ForEach(AppTab.overflow) { tab in
                Button {
                    state.selectedTab = tab
                } label: {
                    Label(tab.title, systemImage: tab.symbol)
                }
            }
        } label: {
            VStack(spacing: 2) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: overflowActive ? state.selectedTab.symbol : "square.grid.2x2")
                        .font(.system(size: 14, weight: .medium))
                    if showBadge {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6).offset(x: 5, y: -2)
                    }
                }
                Text(overflowActive ? state.selectedTab.title : "More")
                    .font(.system(size: 9.5, weight: .medium))
            }
            .foregroundStyle(pdfDrop || overflowActive ? Color.accentColor : Ink.secondary)
            .frame(maxWidth: .infinity).frame(height: 38)
            .background(Capsule().fill(pdfDrop ? Color.accentColor.opacity(0.24) : (overflowActive ? Color.accentColor.opacity(0.14) : .clear)))
            .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Math, Sound, Ports, Display, PDF Tools")
    }
}

private struct SettingsMenu: View {
    @ObservedObject var state: AppState

    var body: some View {
        Menu {
            Toggle("Screenshots go to Shelf", isOn: $state.captureShots)
            Toggle("Downloads go to Shelf", isOn: $state.captureDownloads)
            Toggle("Peek at Shelf on new screenshot", isOn: $state.peekShots)
                .disabled(!state.captureShots)
            Toggle("Remove after dragging out", isOn: $state.autoRemoveOnDrag)
            Divider()
            Toggle("Pin panel (stays open on every Desktop)", isOn: $state.panelPinned)
            Divider()
            Toggle("Launch at login", isOn: Binding(get: { state.launchAtLogin },
                                                    set: { state.setLaunchAtLogin($0) }))
            if let m = state.statusMessage { Text(m) }
            Divider()
            Button("Quit Versace") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 30, height: 38)
        .foregroundStyle(Ink.secondary)
    }
}
