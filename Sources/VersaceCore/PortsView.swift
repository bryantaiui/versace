import AppKit
import SwiftUI

/// The Ports tab: what is listening on a TCP port, and a safe one-click Stop. Scans only when you look.
// MARK: - Ports

struct PortsView: View {
    @ObservedObject var store: PortStore

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label("Listening ports", systemImage: "network").font(rounded(13))
                if store.scanning { ProgressView().controlSize(.mini) }
                else { Chip(text: "\(store.ports.count)") }
                Spacer()
                Text(store.message ?? (store.lastScan.map { "Scanned \($0.formatted(date: .omitted, time: .standard))" } ?? "Scans only when you look"))
                    .font(.system(size: 10.5)).foregroundStyle(store.message == nil ? Ink.tertiary : Ink.primary).lineLimit(1)
                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(Ink.secondary).disabled(store.scanning).help("Scan now")
            }
            if store.ports.isEmpty && !store.scanning {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle").font(.system(size: 24, weight: .light))
                    Text("Nothing is listening on a TCP port.").font(.system(size: 11.5))
                }.foregroundStyle(Ink.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    GradeCard(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(store.ports.enumerated()), id: \.element.id) { i, p in
                                if i > 0 { Divider() }
                                row(p)
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }
        .onAppear { store.refresh() }
    }

    private func row(_ p: ListeningPort) -> some View {
        let why = store.refusal(for: p)
        return HStack(spacing: 10) {
            Text(String(p.port)).font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit().frame(width: 54, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.command).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text("pid \(p.pid) · \(p.scopeLabel)\(p.user.isEmpty ? "" : " · \(p.user)")").font(.system(size: 10)).foregroundStyle(Ink.secondary).lineLimit(1)
            }
            Spacer()
            Button("Stop") { store.stop(p, force: false) }
                .controlSize(.small).disabled(why != nil).help(why ?? "Quit \(p.command) (SIGTERM)")
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .contextMenu {
            Button("Stop") { store.stop(p, force: false) }.disabled(why != nil)
            Button("Force Quit") { store.stop(p, force: true) }.disabled(why != nil)
            Divider()
            Button("Copy port") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(p.port), forType: .string) }
        }
    }
}
