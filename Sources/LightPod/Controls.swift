import AppKit
import LightPodCore
import SwiftUI

/// The input source, top right: "System default" follows System Settings, a named mic sticks (and comes back when
/// replugged). In Interview it also picks where the Mac's sound, and so the guest, plays.
struct InputMenu: View {
    @ObservedObject var model: LiveTranscript

    var body: some View {
        Menu {
            Section("Microphone") {
                Button { Task { await model.chooseInput(.systemDefault) } } label: {
                    item("System default" + (systemDefaultName.map { " (\($0))" } ?? ""), chosen: model.inputChoice == .systemDefault)
                }
                ForEach(model.devices.filter(\.hasInput)) { device in
                    Button { Task { await model.chooseInput(.device(uid: device.uid, name: device.name)) } } label: {
                        item(device.name, chosen: model.inputChoice == .device(uid: device.uid, name: device.name))
                    }
                }
            }
            if model.mode.capturesGuest {
                Section("Your guest plays through (the Mac's sound output)") {
                    ForEach(model.devices.filter(\.hasOutput)) { device in
                        Button { model.chooseOutput(device) } label: { item(device.name, chosen: device == model.defaultOutput) }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(model.activeInput == nil ? Theme.red : Theme.blue).frame(width: 7, height: 7)
                Text(model.activeInput.map { "Mic: \($0.name)" } ?? "No microphone found")
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 12))
            .foregroundStyle(model.activeInput == nil ? Theme.blue : Theme.mute)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(Capsule().strokeBorder(Theme.line))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose the microphone. System default follows Sound settings.")
    }

    private var systemDefaultName: String? {
        model.inputChoice == .systemDefault ? model.activeInput?.name : nil
    }

    @ViewBuilder private func item(_ title: String, chosen: Bool) -> some View {
        if chosen { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

/// Standard, High, Studio. Hovering a notch says what its master file really holds.
struct HQSwitch: View {
    @ObservedObject var model: LiveTranscript
    var chose: (HQLevel) -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("HQ").glitchHeader()
                HStack(spacing: 6) {
                    ForEach(HQLevel.allCases, id: \.self) { level in
                        Button(level.title) {
                            Task { await model.setHQ(level) }
                            chose(level)
                        }
                        .buttonStyle(PillButton(lit: level == model.hq))
                        .focusable(false)
                        .help(caption(for: level))
                    }
                }
            }
            .disabled(!model.phase.canChangeMode)
            .opacity(model.phase.canChangeMode ? 1 : 0.5)
            if model.hq.keepsMaster {
                Toggle("Live transcript", isOn: Binding(get: { model.transcribeLive }, set: { model.setTranscribeLive($0) }))
                    .toggleStyle(.checkbox).font(.system(size: 11)).foregroundStyle(Theme.mute)
                    .disabled(!model.phase.canChangeMode)
            }
        }
    }

    private func caption(for level: HQLevel) -> String {
        guard level.keepsMaster else {
            return "Standard records for the transcript. High and Studio also keep your mic untouched at its best quality (Just me only)."
        }
        let mic = model.activeInput?.name ?? "the mic"
        guard let format = model.masterFormat(for: level) else {
            return "Keeps Me-HQ.caf as \(mic) delivers it (it doesn't say its own format)."
        }
        let studio = level == .studio ? " Do Not Disturb on, clip counter, a check for signal first." : ""
        return "Keeps Me-HQ.caf: \(format.plainWords), exactly as \(mic) sends it, no processing.\(studio)"
    }
}

struct MuteButton: View {
    @ObservedObject var model: LiveTranscript
    var compact = false

    var body: some View {
        Button { model.toggleMute() } label: {
            NeonIcon(name: model.muted ? "mic.slash" : "mic", size: compact ? 11 : 17, colour: model.muted ? Theme.blue : Theme.mute)
                .frame(width: compact ? 24 : 44, height: compact ? 18 : 44)
                .background(Circle().fill(compact ? .clear : Theme.raised))
                .overlay { if !compact { Circle().strokeBorder(model.muted ? Theme.blue.opacity(0.6) : Theme.line) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .modifier(MuteShortcut(enabled: !compact))
        .help(model.muted ? "Unmute (M). Muted, the recording keeps going with silence." : "Mute your mic (M)")
        .accessibilityLabel(model.muted ? "Unmute" : "Mute")
    }
}

/// Only one of the two mute buttons owns the M key.
private struct MuteShortcut: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.keyboardShortcut("m", modifiers: []) } else { content }
    }
}

struct MutedBadge: View {
    var body: some View {
        Label("Muted", systemImage: "mic.slash.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.blue)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Theme.panel.opacity(0.9), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.blue.opacity(0.5)))
    }
}

/// Studio only: how many times the mic hit full scale this recording.
struct ClipCount: View {
    @ObservedObject var model: LiveTranscript

    var body: some View {
        if model.hq == .studio, model.phase.isRecording {
            VStack(spacing: 2) {
                Text("\(model.clipCount)").font(.system(size: 17, weight: .semibold, design: .monospaced))
                Text(model.clipCount == 1 ? "clip" : "clips").font(.system(size: 10))
            }
            .foregroundStyle(model.clipCount > 0 ? Theme.red : Theme.mute)
            .help("Times your mic hit full scale. If this climbs, turn the gain down.")
        } else {
            Color.clear
        }
    }
}

/// Mic level (the device's input volume) and headphones (the output's volume), each only where macOS offers it.
struct VolumeRows: View {
    @ObservedObject var model: LiveTranscript

    var body: some View {
        VStack(spacing: 6) {
            VolumeRow(label: "Mic level", value: model.inputVolume, set: model.setInputVolume,
                      unavailable: "\(model.activeInput?.name ?? "This mic") sets its level on the mic itself (its gain knob).")
            VolumeRow(label: model.defaultOutput?.isHeadphones == true ? "Headphones" : "Output", value: model.outputVolume,
                      set: model.setOutputVolume,
                      unavailable: "\(model.defaultOutput?.name ?? "This output") sets its volume on the device itself.")
        }
    }
}

struct VolumeRow: View {
    let label: String
    let value: Float?
    let set: (Float) -> Void
    let unavailable: String

    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.mute).frame(width: 70, alignment: .leading)
            if let value {
                Slider(value: Binding(get: { Double(value) }, set: { set(Float($0)) }), in: 0...1)
                    .controlSize(.mini)
                    .tint(Theme.blue)
                Text("\(Int((value * 100).rounded()))%").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.mute)
                    .frame(width: 36, alignment: .trailing)
            } else {
                Text(unavailable).font(.system(size: 11)).foregroundStyle(Theme.mute.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// First run: a tick per thing LightPod needs, with the fix beside each.
struct SetupCard: View {
    @ObservedObject var model: LiveTranscript
    let items: [SetupItem]
    let hide: () -> Void
    @State private var showSteps = false

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("SET-UP").glitchHeader(size: 12)
                    Spacer()
                    Button("Hide", action: hide).buttonStyle(PillButton())
                }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item.done ? Theme.blue : Theme.mute)
                            Text(item.title).font(.system(size: 13))
                            Spacer()
                            if !item.done { fix(for: item.kind) }
                        }
                        if item.kind == .focus, !item.done, showSteps { focusSteps }
                    }
                }
                Text("Do Not Disturb is optional: recording never waits for it.")
                    .font(.system(size: 11)).foregroundStyle(Theme.mute)
            }
        }
    }

    @ViewBuilder private func fix(for kind: SetupItem.Kind) -> some View {
        switch kind {
        case .microphone:
            Button("Open the setting") { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") }
                .buttonStyle(PillButton(lit: true))
        case .screenRecording:
            Button("Open the setting") { open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") }
                .buttonStyle(PillButton(lit: true))
        case .focus:
            HStack(spacing: 6) {
                if !bundledShortcuts.isEmpty {
                    Button("Add the two shortcuts") {
                        bundledShortcuts.forEach { NSWorkspace.shared.open($0) }
                        showSteps = true
                    }
                    .buttonStyle(PillButton(lit: true))
                }
                Button(showSteps ? "Check again" : "Show me how") {
                    if showSteps { Task { await model.refreshFocus() } } else { showSteps = true }
                }
                .buttonStyle(PillButton())
            }
        }
    }

    private var focusSteps: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !bundledShortcuts.isEmpty {
                Text("Shortcuts opens and asks to add each one: click Add Shortcut twice. Then Check again.")
            }
            Text("Or make them by hand in Shortcuts:")
            Text("1. New shortcut named LightPod Focus On, with one action: Set Focus, Do Not Disturb, On, Until Turned Off.")
            Text("2. New shortcut named LightPod Focus Off, with one action: Set Focus, Do Not Disturb, Off.")
            Button("Open Shortcuts") { open("shortcuts://") }.buttonStyle(PillButton(lit: true)).padding(.top, 2)
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.mute)
        .padding(.leading, 24)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Signed with `shortcuts sign` and copied into the app's Resources by the install script.
    private var bundledShortcuts: [URL] {
        [Focus.onShortcut, Focus.offShortcut].compactMap { Bundle.main.url(forResource: $0, withExtension: "shortcut") }
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}
