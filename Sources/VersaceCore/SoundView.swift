import AppKit
import AudioToolbox
import SwiftUI

struct SoundView: View {
    @ObservedObject var store: SoundStore
    @ObservedObject var devices: AudioDeviceManager
    @ObservedObject var mixer: AppVolumeMixer
    @ObservedObject var music: MusicBlocker

    init(store: SoundStore) {
        self.store = store
        self.devices = store.devices
        self.mixer = store.mixer
        self.music = store.musicBlocker
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            if let banner = devices.statusBanner {
                infoBanner(banner, tint: .accentColor)
            }
            if let warn = devices.micMuteWarning {
                infoBanner(warn, tint: .orange)
            }
            if let err = mixer.tapError {
                infoBanner(err, tint: Ink.red)
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    outputCard
                    micAndMusicCard
                    mixerCard
                }
                .padding(.bottom, 2)
            }
        }
        .onAppear { mixer.refreshProcesses(); devices.refresh() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Sound").font(rounded(15))
            Chip(text: mixer.activeTapCount == 0 ? "Idle (0 taps)" : "\(mixer.activeTapCount) tap\(mixer.activeTapCount == 1 ? "" : "s")",
                 fg: mixer.activeTapCount == 0 ? Ink.secondary : .accentColor,
                 bg: mixer.activeTapCount == 0 ? Color.primary.opacity(0.08) : Color.accentColor.opacity(0.14))
            if devices.micMuted {
                Chip(text: "MIC MUTED", fg: .white, bg: Ink.red)
            }
            Spacer()
            if mixer.activeTapCount > 0 {
                Button("Reset Mixer") { mixer.resetAll() }
                    .buttonStyle(.borderless).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.secondary)
            }
            Button {
                devices.refresh(); mixer.refreshProcesses()
            } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderless).foregroundStyle(Ink.secondary).help("Refresh audio devices & apps")
        }
        .frame(height: Metrics.headerH)
    }

    private var outputCard: some View {
        SectionCard {
            HStack(spacing: 8) {
                Label("Output", systemImage: currentOutput?.symbol ?? "speaker.wave.2")
                    .font(rounded(12.5))
                Spacer()
                Picker("", selection: Binding(
                    get: { devices.defaultOutputID },
                    set: { devices.selectOutput($0) }
                )) {
                    ForEach(devices.outputs) { d in
                        Text(d.name).tag(d.id)
                    }
                }
                .labelsHidden().frame(maxWidth: 220)

                Button {
                    devices.cycleOutput()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Switch output (⌃⌥O)")
            }

            HStack(spacing: 8) {
                Button {
                    devices.toggleOutputMute()
                } label: {
                    Image(systemName: devices.outputMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 18)
                        .foregroundStyle(devices.outputMuted ? Ink.red : Ink.primary)
                }
                .buttonStyle(.plain)

                Slider(value: Binding(
                    get: { Double(devices.outputVolume) },
                    set: { devices.setOutputVolume(Float($0)) }
                ), in: 0...1)

                Text("\(Int((devices.outputVolume * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Ink.secondary).frame(width: 36, alignment: .trailing)
            }

            Divider()

            HStack(spacing: 8) {
                Toggle("Lower speaker volume on headphone disconnect", isOn: $devices.headphoneSafeguard)
                    .toggleStyle(.checkbox).font(.system(size: 11.5))
                Spacer()
                if devices.headphoneSafeguard {
                    Picker("Cap", selection: $devices.headphoneSafeCap) {
                        Text("15%").tag(Float(0.15))
                        Text("25%").tag(Float(0.25))
                        Text("35%").tag(Float(0.35))
                        Text("50%").tag(Float(0.50))
                    }
                    .labelsHidden().frame(width: 68).controlSize(.small)
                }
            }
            HStack {
                Toggle("Output switcher shortcut (⌃⌥O)", isOn: $store.outputShortcutEnabled)
                    .toggleStyle(.checkbox).font(.system(size: 11))
                    .foregroundStyle(Ink.secondary)
                Spacer()
            }
        }
    }

    private var micAndMusicCard: some View {
        SectionCard {
            HStack(spacing: 8) {
                Label("Microphone", systemImage: devices.micMuted ? "mic.slash.fill" : "mic.fill")
                    .font(rounded(12.5))
                    .foregroundStyle(devices.micMuted ? Ink.red : Ink.primary)
                Spacer()
                Picker("", selection: Binding(
                    get: { devices.defaultInputID },
                    set: { devices.selectInput($0) }
                )) {
                    ForEach(devices.inputs) { d in
                        Text(d.name).tag(d.id)
                    }
                }
                .labelsHidden().frame(maxWidth: 180)

                Button {
                    if let cur = devices.inputs.first(where: { $0.id == devices.defaultInputID }) {
                        devices.preferredInputUID = (devices.preferredInputUID == cur.uid) ? "" : cur.uid
                    }
                } label: {
                    let isPref = devices.inputs.first(where: { $0.id == devices.defaultInputID })?.uid == devices.preferredInputUID
                        && !devices.preferredInputUID.isEmpty
                    Image(systemName: isPref ? "star.fill" : "star")
                        .foregroundStyle(isPref ? .yellow : Ink.secondary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Set current microphone as preferred input")

                Button {
                    devices.toggleMicMute()
                } label: {
                    Text(devices.micMuted ? "Unmute" : "Mute Mic")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(devices.micMuted ? Ink.red : .secondary)
                .controlSize(.small)
                .help("Toggle global Mic Mute (⌃⌥M)")
            }

            HStack {
                Toggle("Mic Mute shortcut (⌃⌥M)", isOn: $store.micShortcutEnabled)
                    .toggleStyle(.checkbox).font(.system(size: 11)).foregroundStyle(Ink.secondary)
                Spacer()
            }

            Divider()

            HStack(spacing: 8) {
                Toggle("Block Music.app auto-launch", isOn: $music.enabled)
                    .toggleStyle(.checkbox).font(.system(size: 11.5))
                if music.blockedCount > 0 {
                    Chip(text: "\(music.blockedCount) blocked")
                }
                Spacer()
                if music.enabled {
                    Button("Allow once") { music.allowNextLaunch() }
                        .buttonStyle(.bordered).controlSize(.small)
                        .help("Allow the next Music.app launch within 15 seconds")
                }
            }
        }
    }

    private var mixerCard: some View {
        SectionCard {
            HStack {
                Label("Per-App Volume & Output", systemImage: "slider.horizontal.3")
                    .font(rounded(12.5))
                Spacer()
                Text("Taps start only when ≠ 100%")
                    .font(.system(size: 10.5)).foregroundStyle(Ink.secondary)
            }

            if mixer.apps.isEmpty {
                Text("No audio apps detected right now.")
                    .font(.system(size: 11.5)).foregroundStyle(Ink.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(mixer.apps) { app in
                        AppMixerRow(app: app, outputs: devices.outputs, mixer: mixer)
                    }
                }
            }
        }
    }

    private var currentOutput: AudioDeviceInfo? {
        devices.outputs.first(where: { $0.id == devices.defaultOutputID })
    }

    private func infoBanner(_ text: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill").foregroundStyle(tint)
            Text(text).font(.system(size: 11)).lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct AppMixerRow: View {
    let app: AudioAppEntry
    let outputs: [AudioDeviceInfo]
    @ObservedObject var mixer: AppVolumeMixer

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } else {
                    Image(systemName: "app").frame(width: 18, height: 18)
                }
                Text(app.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if app.isRunningAudio {
                    Circle().fill(Color.green).frame(width: 6, height: 6).help("Playing audio")
                }
                if app.tapActive {
                    Chip(text: "Tap", fg: .accentColor, bg: Color.accentColor.opacity(0.14))
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { app.outputUID ?? "" },
                    set: { mixer.setOutputUID($0.isEmpty ? nil : $0, for: app.id) }
                )) {
                    Text("Default Output").tag("")
                    ForEach(outputs) { d in
                        Text(d.name).tag(d.uid)
                    }
                }
                .labelsHidden().frame(maxWidth: 145).controlSize(.small)

                if app.tapActive {
                    Button {
                        mixer.resetApp(app.id)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless).controlSize(.small).foregroundStyle(Ink.secondary)
                    .help("Reset to 100% & default output (tears down tap)")
                }
            }

            HStack(spacing: 8) {
                Button {
                    mixer.toggleMute(for: app.id)
                } label: {
                    Image(systemName: app.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(app.muted ? Ink.red : Ink.secondary)
                        .frame(width: 18)
                }
                .buttonStyle(.plain)

                Slider(value: Binding(
                    get: { app.volume },
                    set: { v in
                        // Gentle magnetic snap right around 100% so returning to 100% tears down the tap cleanly.
                        let snapped = abs(v - 1.0) < 0.03 ? 1.0 : v
                        mixer.setVolume(snapped, for: app.id)
                    }
                ), in: 0...2.0)

                let pct = Int((app.volume * 100).rounded())
                Text(app.muted ? "Muted" : "\(pct)%")
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(app.muted ? Ink.red : (pct > 100 ? Color.orange : Ink.secondary))
                    .frame(width: 42, alignment: .trailing)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct SectionCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}
