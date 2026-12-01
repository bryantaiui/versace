import AppKit
import SwiftUI

/// Everything behind the Display tab.
final class DisplayStore: ObservableObject {
    let keepAwake = KeepAwakeManager()
    let brightness = BrightnessManager()
    let xdr = XDRBoostController()
    lazy var keys = BrightnessKeyController(brightness: brightness)

    func start() { keepAwake.start(); brightness.start(); xdr.start(); keys.start() }

    /// App quit: release sleep assertions, drop software dimming, remove the XDR overlay and brightness tap.
    func stop() { keys.stop(); keepAwake.stop(); brightness.shutdown(); xdr.stop() }

    func refreshWhenVisible() { brightness.refresh(reprobe: false); keepAwake.refreshLidState(); xdr.apply(); keys.reconcile() }
}

struct DisplayView: View {
    @ObservedObject var store: DisplayStore

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                KeepAwakeCard(awake: store.keepAwake)
                DisplaysCard(brightness: store.brightness, xdr: store.xdr, keys: store.keys)
            }
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - Keep Awake

private struct KeepAwakeCard: View {
    @ObservedObject var awake: KeepAwakeManager
    @State private var apps: [NSRunningApplication] = []

    var body: some View {
        GradeCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Label("Keep Awake", systemImage: "cup.and.saucer").font(rounded(13))
                    if awake.isHolding {
                        TimelineView(.everyMinute) { ctx in
                            Chip(text: status(ctx.date), fg: GC.secured, bg: GC.secured.opacity(0.16))
                        }
                    }
                    Spacer()
                    if awake.manualActive { Button("Stop") { awake.stopManual() }.controlSize(.small) }
                    Menu(awake.manualActive ? "Change…" : "Keep awake for…") {
                        ForEach(KeepAwakeDuration.all) { d in Button(d.label) { awake.startManual(seconds: d.seconds) } }
                    }
                    .menuStyle(.borderlessButton).fixedSize().font(.system(size: 11.5))
                }

                Toggle("Also keep the display on", isOn: $awake.keepDisplayOn).toggleStyle(.switch).controlSize(.mini).font(.system(size: 11.5))
                Toggle("While charging", isOn: $awake.whileCharging).toggleStyle(.switch).controlSize(.mini).font(.system(size: 11.5))
                HStack {
                    Toggle("While this app is running:", isOn: $awake.whileAppRunning).toggleStyle(.switch).controlSize(.mini).font(.system(size: 11.5))
                    Menu(awake.watchedAppName ?? "Choose app…") {
                        ForEach(apps, id: \.processIdentifier) { app in
                            Button(app.localizedName ?? "App") { awake.watchedApp = app.bundleIdentifier; awake.watchedAppName = app.localizedName }
                        }
                    }
                    .menuStyle(.borderlessButton).fixedSize().font(.system(size: 11.5))
                    .onTapGesture { reloadApps() }
                }

                Divider()
                lidMode
            }
        }
        .onAppear { reloadApps() }
    }

    private func status(_ now: Date) -> String {
        if awake.manualIndefinite { return "Awake until you stop it" }
        if let end = awake.manualEndsAt { return "Awake · " + KeepAwakePlanner.remainingText(end.timeIntervalSince(now)) }
        if awake.reasons.contains(.appRunning) { return "Awake while \(awake.watchedAppName ?? "app") runs" }
        if awake.reasons.contains(.charging) { return "Awake while charging" }
        return "Awake"
    }

    private func reloadApps() {
        apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    private var lidMode: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Lid-closed mode", systemImage: "laptopcomputer").font(.system(size: 12, weight: .medium))
                if awake.lidModeOn == true { Chip(text: "ON", fg: GC.hypo, bg: GC.hypo.opacity(0.16)) }
                Spacer()
                if awake.lidBusy { ProgressView().controlSize(.mini) }
                Button(awake.lidModeOn == true ? "Turn off…" : "Turn on…") { awake.setLidMode(awake.lidModeOn != true) }
                    .controlSize(.small).disabled(awake.lidBusy || awake.lidModeOn == nil)
            }
            Text("Keeps the Mac running with the lid shut (for example, with an external display). macOS asks for your admin password every time you switch it on or off. Nothing is installed.")
                .font(.system(size: 10.5)).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
            if awake.lidModeOn == true {
                Label("Your Mac will NOT sleep when the lid closes: it can get hot in a bag. Turn this off when you're done.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5)).foregroundStyle(GC.hypo).fixedSize(horizontal: false, vertical: true)
            }
            if let e = awake.lidError { Text(e).font(.system(size: 10.5)).foregroundStyle(.red) }
        }
    }
}

// MARK: - Displays

private struct DisplaysCard: View {
    @ObservedObject var brightness: BrightnessManager
    @ObservedObject var xdr: XDRBoostController
    @ObservedObject var keys: BrightnessKeyController

    var body: some View {
        let activeID = (brightness.displays.count > 1 && keys.enabled && keys.accessibilityGranted)
            ? keys.currentTargetDisplayID : nil
        GradeCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Displays", systemImage: "display.2").font(rounded(13))
                    if brightness.probing { ProgressView().controlSize(.mini) }
                    Spacer()
                    Button { brightness.refresh(); keys.reconcile() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(Ink.secondary).help("Re-detect displays")
                }
                ForEach(brightness.displays) { d in
                    DisplayRow(entry: d, brightness: brightness, isKeyTarget: d.id == activeID)
                    if d.isBuiltIn && d.supportsXDR { XDRSection(xdr: xdr) }
                }
                if brightness.displays.isEmpty { Text("No displays found.").font(.system(size: 11)).foregroundStyle(Ink.tertiary) }
                if brightness.displays.count > 1 {
                    Divider()
                    BrightnessKeysSection(keys: keys)
                }
            }
        }
    }
}

private struct BrightnessKeysSection: View {
    @ObservedObject var keys: BrightnessKeyController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sun.max").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                Text("F1 / F2 controls active display").font(.system(size: 12, weight: .medium))
                Spacer()
                Toggle("", isOn: $keys.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if keys.enabled {
                HStack(spacing: 8) {
                    Text("Follow").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                    Picker("", selection: $keys.followMode) {
                        ForEach(BrightnessFollowMode.allCases) { m in Text(m.title).tag(m) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                }
                if !keys.accessibilityGranted {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Needs Accessibility access so F1/F2 can adjust your external monitor without changing your MacBook screen.")
                            .font(.system(size: 10)).foregroundStyle(GC.hypo).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            Button("Grant Access…") { keys.refreshAccessibility(prompt: true) }.controlSize(.mini)
                            Button("Open Settings") { AccessibilityAccess.openSettings() }.controlSize(.mini)
                            Button("Refresh") { keys.refreshAccessibility() }.controlSize(.mini)
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(GC.hypo.opacity(0.10)))
                } else {
                    Text("Click on your MacBook or second monitor, then press F1/F2 (hold ⇧⌥ for fine steps).")
                        .font(.system(size: 10)).foregroundStyle(Ink.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct DisplayRow: View {
    let entry: DisplayEntry
    @ObservedObject var brightness: BrightnessManager
    var isKeyTarget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: entry.isBuiltIn ? "laptopcomputer" : "display").frame(width: 16).foregroundStyle(Ink.secondary)
                Text(entry.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Chip(text: entry.mode.rawValue, fg: entry.mode == .software ? GC.hypo : Ink.secondary,
                     bg: entry.mode == .software ? GC.hypo.opacity(0.14) : Color.primary.opacity(0.10))
                if isKeyTarget {
                    Chip(text: "F1/F2", fg: Color.accentColor, bg: Color.accentColor.opacity(0.16))
                }
                Spacer()
                Text("\(Int((entry.value * 100).rounded()))%").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Ink.secondary)
                if entry.mode == .software && entry.value < 0.999 {
                    Button("Reset") { brightness.reset(entry.id) }.controlSize(.mini)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "sun.min").font(.system(size: 10)).foregroundStyle(Ink.tertiary)
                Slider(value: Binding(get: { entry.value }, set: { brightness.set($0, for: entry.id) }), in: 0...1)
                    .controlSize(.small)
                Image(systemName: "sun.max").font(.system(size: 11)).foregroundStyle(Ink.tertiary)
            }
            if entry.mode == .software && !entry.isBuiltIn {
                Text("This monitor doesn't accept brightness commands over its cable, so Versace dims it in software (a gentle overlay on the picture, not the backlight).")
                    .font(.system(size: 10)).foregroundStyle(Ink.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct XDRSection: View {
    @ObservedObject var xdr: XDRBoostController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Extra brightness (XDR)", systemImage: "sun.max.fill").font(.system(size: 12, weight: .medium))
                if xdr.active { Chip(text: "active", fg: GC.secured, bg: GC.secured.opacity(0.16)) }
                Spacer()
                Toggle("", isOn: $xdr.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if xdr.enabled {
                HStack(spacing: 6) {
                    Text("Boost").font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
                    Slider(value: $xdr.amount, in: 0...1).controlSize(.small)
                    Text("+\(Int((xdr.amount * XDRMath.maxBoost * 100).rounded()))%").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Ink.secondary)
                }
                Toggle("Only when charging", isOn: $xdr.onlyWhenCharging).toggleStyle(.switch).controlSize(.mini).font(.system(size: 11))
            }
            if let r = xdr.pausedReason { Text(r).font(.system(size: 10.5)).foregroundStyle(GC.hypo) }
            Text("Unlocks the display's HDR headroom for brighter everyday content. It uses more battery and heat, so it pauses itself if your Mac runs hot or enters Low Power Mode.")
                .font(.system(size: 10)).foregroundStyle(Ink.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}
