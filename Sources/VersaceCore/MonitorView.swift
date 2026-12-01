import AppKit
import SwiftUI

struct MonitorView: View {
    @ObservedObject var store: SystemMonitorStore

    var body: some View {
        let s = store.snapshot
        VStack(spacing: 10) {
            header(s)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        cpuCard(s)
                        gpuCard(s)
                        memoryCard(s)
                        batteryCard(s)
                    }
                    energyAppsCard(s)
                }
                .padding(.bottom, 2)
            }
        }
    }

    private func header(_ s: MonitorSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("Monitor").font(rounded(15))
            Chip(text: store.isSampling ? "Live (2s)" : "Paused",
                 fg: store.isSampling ? .green : Ink.secondary,
                 bg: store.isSampling ? Color.green.opacity(0.14) : Color.primary.opacity(0.08))
            Spacer()
            Text("Samples only while open")
                .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
            Button {
                store.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderless).foregroundStyle(Ink.secondary)
        }
        .frame(height: Metrics.headerH)
    }

    private func cpuCard(_ s: MonitorSnapshot) -> some View {
        SectionCard {
            HStack {
                Label("CPU", systemImage: "cpu").font(rounded(12.5))
                Spacer()
                if let t = s.tempCPU {
                    Chip(text: String(format: "%.0f°C", t),
                         fg: tempColor(t), bg: tempColor(t).opacity(0.14))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f%%", s.cpuTotal)).font(rounded(22, .bold)).monospacedDigit()
                if s.pCores > 0 || s.eCores > 0 {
                    Text("\(s.pCores)P + \(s.eCores)E").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                }
            }
            ProgressView(value: min(1, max(0, s.cpuTotal / 100.0)))
                .tint(usageColor(s.cpuTotal))
            HStack {
                Text(String(format: "User %.0f%%", s.cpuUser))
                Spacer()
                Text(String(format: "Sys %.0f%%", s.cpuSystem))
                Spacer()
                Text(String(format: "Idle %.0f%%", s.cpuIdle))
            }
            .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.secondary)
        }
    }

    private func gpuCard(_ s: MonitorSnapshot) -> some View {
        SectionCard {
            HStack {
                Label("GPU", systemImage: "display.trianglebadge.exclamationmark").font(rounded(12.5))
                Spacer()
                if let t = s.tempGPU {
                    Chip(text: String(format: "%.0f°C", t),
                         fg: tempColor(t), bg: tempColor(t).opacity(0.14))
                }
            }
            let util = s.gpuUtil ?? 0
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(s.gpuUtil.map { String(format: "%.0f%%", $0) } ?? "—")
                    .font(rounded(22, .bold)).monospacedDigit()
                if let mem = s.gpuMemMB {
                    Text(String(format: "%.0f MB", mem)).font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                }
            }
            ProgressView(value: min(1, max(0, util / 100.0)))
                .tint(usageColor(util))
            HStack {
                Text("Render \(s.gpuRenderer.map { String(format: "%.0f%%", $0) } ?? "—")")
                Spacer()
                Text("Tiler \(s.gpuTiler.map { String(format: "%.0f%%", $0) } ?? "—")")
            }
            .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.secondary)
        }
    }

    private func memoryCard(_ s: MonitorSnapshot) -> some View {
        SectionCard {
            HStack {
                Label("Memory", systemImage: "memorychip").font(rounded(12.5))
                Spacer()
                let pColor: Color = s.memPressureLevel == 4 ? Ink.red : (s.memPressureLevel == 2 ? .orange : .green)
                Chip(text: s.memPressure, fg: pColor, bg: pColor.opacity(0.14))
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(String(format: "%.1f", s.memUsedGB)).font(rounded(22, .bold)).monospacedDigit()
                Text(String(format: "/ %.0f GB", s.memTotalGB)).font(.system(size: 11)).foregroundStyle(Ink.secondary)
            }
            let frac = s.memTotalGB > 0 ? min(1, max(0, s.memUsedGB / s.memTotalGB)) : 0
            ProgressView(value: frac)
                .tint(usageColor(frac * 100))
            HStack {
                Text(String(format: "Act %.1fG", s.memActiveGB))
                Spacer()
                Text(String(format: "Wire %.1fG", s.memWiredGB))
                Spacer()
                Text(String(format: "Cmp %.1fG", s.memCompressedGB))
            }
            .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.secondary)
        }
    }

    private func batteryCard(_ s: MonitorSnapshot) -> some View {
        SectionCard {
            HStack {
                Label("Battery", systemImage: s.batteryCharging ? "battery.100.bolt" : "battery.75")
                    .font(rounded(12.5))
                Spacer()
                if let t = s.tempBattery {
                    Chip(text: String(format: "%.1f°C", t))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(s.batteryPercent.map { "\($0)%" } ?? "—")
                    .font(rounded(22, .bold)).monospacedDigit()
                if let w = s.batteryWatts {
                    let label = abs(w) < 0.2 ? (s.batteryPluggedIn ? "AC" : "Idle") : String(format: "%+.1f W", w)
                    Text(label).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.secondary)
                }
            }
            ProgressView(value: Double(s.batteryPercent ?? 0) / 100.0)
                .tint((s.batteryPercent ?? 100) <= 20 ? Ink.red : .green)
            HStack {
                Text("Health \(s.batteryHealthPercent.map { String(format: "%.0f%%", $0) } ?? "—")")
                Spacer()
                Text("\(s.batteryCycles.map { "\($0) cyc" } ?? "—")")
                if let aw = s.adapterWatts {
                    Spacer()
                    Text("\(aw)W AC")
                }
            }
            .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.secondary)
        }
    }

    private func energyAppsCard(_ s: MonitorSnapshot) -> some View {
        SectionCard {
            HStack {
                Label("Energy-Hungry Apps", systemImage: "flame").font(rounded(12.5))
                Spacer()
                if let palm = s.tempEnclosure {
                    Text(String(format: "Chassis %.1f°C", palm))
                        .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                }
            }
            if s.topApps.isEmpty {
                Text("Collecting process deltas…")
                    .font(.system(size: 11.5)).foregroundStyle(Ink.secondary).padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(s.topApps) { row in
                        HStack(spacing: 8) {
                            if let icon = row.icon {
                                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                            } else {
                                Image(systemName: "app").frame(width: 16, height: 16)
                            }
                            Text(row.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                            Spacer()
                            Text(formatMem(row.memoryMB))
                                .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.secondary)
                            Text(String(format: "%.1f%%", row.cpuPercent))
                                .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(row.cpuPercent > 25 ? .orange : Ink.primary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private func formatMem(_ mb: Double) -> String {
        mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }

    private func usageColor(_ pct: Double) -> Color {
        pct >= 85 ? Ink.red : (pct >= 60 ? .orange : .accentColor)
    }

    private func tempColor(_ c: Double) -> Color {
        c >= 88 ? Ink.red : (c >= 72 ? .orange : Ink.secondary)
    }
}
