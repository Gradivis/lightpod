import AppKit
import LightPodCore
import ServiceManagement
import SwiftUI

/// The menu bar dropdown. It drives the same `LiveTranscript` as the main window, so a recording started in either
/// place is the same recording, and it carries on with the main window closed.
struct MenuBarPanel: View {
    @ObservedObject var model: LiveTranscript
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var glow = PodRingGlow.idle

    private var status: MenuBarStatus { MenuBarStatus(phase: model.phase, paused: model.pausedAt != nil) }
    private var liveLevel: Float { max(model.levels[.me] ?? 0, model.mode.capturesGuest ? model.levels[.guest] ?? 0 : 0) }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("LIGHTPOD").font(.system(size: 11, weight: .semibold)).tracking(1.4).foregroundStyle(Theme.ink)
                    .glitchSplit()
                Spacer()
                Text(model.mode.title).font(.system(size: 12)).foregroundStyle(Theme.ink)
            }
            PodRing(brightness: glow, tint: status == .paused ? Theme.red : nil, active: status == .recording, size: 240, hub: 152) { micButton }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: glow)
                .padding(.vertical, 6)
            ForEach([model.problem?.title, model.tooShortNotice].compactMap { $0 }, id: \.self) { notice in
                Text(notice).font(.system(size: 12)).foregroundStyle(Theme.blue).fixedSize(horizontal: false, vertical: true)
            }
            if model.silentStartWarning {
                Text("LightPod hasn't heard your mic in the last 20 seconds.").font(.system(size: 12)).foregroundStyle(Theme.blue)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    pill("RECORD ANYWAY", lit: true) { Task { await model.recordAnyway() } }
                    pill("CANCEL", lit: false) { model.cancelSilentStart() }
                }
            }
            HStack(spacing: 10) {
                modeSwitch
                moreMenu
            }
            qualityPill
            HStack {
                pill(status == .paused ? "CARRY ON" : "PAUSE", lit: status == .paused) { model.togglePause() }
                    .disabled(model.phase != .recording)
                    .opacity(model.phase == .recording ? 1 : 0.5)
                Spacer()
                pill("OPEN DESKTOP APP", lit: false, action: showMainWindow)
            }
        }
        .padding(16)
        .frame(width: 345)
        .darkGlassPanel()
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .tint(Theme.red)
        .task { await model.open() }
        .onReceive(model.$levels) { _ in
            glow = PodRingGlow.smoothed(glow, toward: PodRingGlow.target(status, level: liveLevel, reduceMotion: reduceMotion))
        }
        .onChange(of: status) {
            withAnimation(.easeInOut(duration: 0.4)) {
                glow = PodRingGlow.target(status, level: liveLevel, reduceMotion: reduceMotion)
            }
        }
    }

    /// The centre of the ring starts and stops recording, as Record/Stop in the main window does.
    private var micButton: some View {
        Button { Task { await model.toggle() } } label: {
            VStack(spacing: 5) {
                NeonIcon(name: "music.mic", size: 37, colour: status == .paused ? Theme.mute : Theme.ink)
                Text(status.title.uppercased()).font(.system(size: 12, weight: .medium, design: .monospaced)).tracking(0.6)
                    .foregroundStyle(Theme.ink).glitchSplit()
                centreDetail
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(model.phase.action == nil)
        .help(model.phase.action == .stop ? "Stop recording" : "Start recording")
    }

    @ViewBuilder private var centreDetail: some View {
        if status.showsClock, let start = model.recordingStartedAt {
            TimelineView(.periodic(from: start, by: 1)) { context in
                Text(RecordingClock.format((model.pausedAt ?? context.date).timeIntervalSince(start)))
                    .font(.system(size: 12, design: .monospaced)).monospacedDigit()
                    .foregroundStyle(status == .paused ? Theme.mute : Theme.ink)
            }
        } else if status == .saved, let duration = model.lastDuration {
            Text(RecordingClock.format(duration)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink)
        } else if model.phase.action == .start {
            Text("CLICK TO RECORD").font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1.1).foregroundStyle(Theme.ink)
        }
        if model.muted {
            Text("MUTED").font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1.1).foregroundStyle(Theme.blue)
        }
    }

    /// Open at login and Quit, kept out of the way.
    private var moreMenu: some View {
        Menu {
            Toggle("Open at login", isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
            Divider()
            Button("Quit LightPod") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .light)).foregroundStyle(Theme.ink)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 6)
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.75))
        .help("Open at login, Quit")
    }

    /// Just me / Interview as two pills, the chosen one lit.
    private var modeSwitch: some View {
        HStack(spacing: 6) {
            ForEach(RecordingMode.allCases, id: \.self) { mode in
                Button(mode.title) { Task { await model.setMode(mode) } }
                    .buttonStyle(PillButton(lit: mode == model.mode, wide: true, size: 11, dim: Theme.ink))
            }
        }
        .disabled(!model.phase.canChangeMode)
        .opacity(model.phase.canChangeMode ? 1 : 0.5)
    }

    /// The window's HQ switch in one pill: each tap moves to the next notch. Lit while it keeps a master.
    private var qualityPill: some View {
        pill("QUALITY: \(model.hq.title)", lit: model.hq.keepsMaster, wide: true) {
            Task { await model.setHQ(model.hq.next) }
        }
        .disabled(!model.phase.canChangeMode)
        .opacity(model.phase.canChangeMode ? 1 : 0.5)
        .help("Standard, High, Studio. Can't change while recording.")
    }

    private func pill(_ title: String, lit: Bool, wide: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PillButton(lit: lit, wide: wide, size: 11, dim: Theme.ink))
    }

    /// Brings the main window forward, or opens a new one if it was closed.
    private func showMainWindow() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: {
            $0.identifier?.rawValue.hasPrefix(LightPodApp.mainWindowID) == true && ($0.isVisible || $0.isMiniaturized)
        }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: LightPodApp.mainWindowID)
        }
    }

    private func setOpenAtLogin(_ on: Bool) {
        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}

extension View {
    /// Dark glass whatever is behind the panel: preferredColorScheme does not reach the MenuBarExtra window's own
    /// material, which turns light grey over a light window and washes the text out. So the window is set to darkAqua
    /// and a black tint sits under the content; the glass stays see-through.
    func darkGlassPanel() -> some View {
        background(Color.black.opacity(0.35)).background(DarkAquaWindow())
    }
}

private struct DarkAquaWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Closing the main window leaves LightPod running in the menu bar, so a recording carries on.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
