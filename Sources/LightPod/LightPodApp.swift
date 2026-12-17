import AppKit
import Combine
import LightPodCore
import SwiftUI

@main
struct LightPodApp: App {
    static let mainWindowID = "main"
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = LiveTranscript()
    @StateObject private var library = SessionLibrary()

    var body: some Scene {
        WindowGroup("LightPod", id: Self.mainWindowID) {
            NavigationSplitView {
                LibraryView(library: library, model: model)
                    .navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 340)
            } detail: {
                RecorderView(model: model, library: library)
            }
            .frame(minWidth: 820, minHeight: 760)
            .preferredColorScheme(.dark)
            .tint(Theme.red)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 920, height: 900)

        MenuBarExtra {
            MenuBarPanel(model: model)
        } label: {
            Image(systemName: MenuBarStatus(phase: model.phase, paused: model.pausedAt != nil).symbol)
                .accessibilityLabel("LightPod")
        }
        .menuBarExtraStyle(.window)
    }
}

/// One stage: the mic, whose glow is the level meter, and one big button (Space does the same; M mutes). After a
/// stop the stage shows what was saved instead, until the next recording.
struct RecorderView: View {
    @ObservedObject var model: LiveTranscript
    @ObservedObject var library: SessionLibrary
    @AppStorage("setupDismissed") private var setupDismissed = false
    @AppStorage("micGuideShown") private var micGuideShown = false
    @State private var showingSetup = false
    @State private var showingGuide = false
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var recording: Bool { model.phase.isRecording }
    /// The session just stopped, once the library has read it back from disk (gone again if it is deleted).
    private var saved: SessionSummary? {
        guard model.phase == .saved, let name = model.sessionFolder?.lastPathComponent else { return nil }
        return library.sessions.first { $0.folder.lastPathComponent == name }
    }
    private var checklist: [SetupItem] {
        SetupItem.checklist(microphone: model.microphoneAllowed, screenRecording: model.screenRecordingAllowed, mode: model.mode,
                            focus: model.focusStatus)
    }
    private var setupVisible: Bool {
        !recording && (showingSetup || (!setupDismissed && model.focusStatus != .checking && checklist.contains { !$0.done }))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Button { showingSetup.toggle() } label: {
                        Label("Set-up", systemImage: checklist.allSatisfy(\.done) ? "checkmark.circle" : "exclamationmark.circle")
                    }
                    .buttonStyle(PillButton(lit: !checklist.allSatisfy(\.done)))
                    Spacer()
                    Button("Set up my mic") { showingGuide = true }.buttonStyle(PillButton())
                    InputMenu(model: model)
                }
                ModeSwitch(model: model)
                HQSwitch(model: model) { level in
                    if level.keepsMaster, !micGuideShown {
                        micGuideShown = true
                        showingGuide = true
                    }
                }
                ForEach([model.settingsNotice, model.deviceNotice, model.tooShortNotice].compactMap { $0 }, id: \.self) { notice in
                    Text(notice).font(.system(size: 12)).foregroundStyle(Theme.blue).multilineTextAlignment(.center)
                }
                if let saved {
                    SavedPanel(session: saved, model: model)
                } else {
                    stage
                }
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        MeterRow(label: model.muted ? "You (muted)" : "You", level: model.levels[.me] ?? 0)
                        MuteButton(model: model, compact: true)
                    }
                    if model.mode.capturesGuest { MeterRow(label: "Guest", level: model.levels[.guest] ?? 0) }
                    VolumeRows(model: model)
                }
                .frame(maxWidth: 520)
                chips
                if setupVisible {
                    SetupCard(model: model, items: checklist) {
                        showingSetup = false
                        setupDismissed = true
                    }
                    .frame(maxWidth: 520)
                }
                if let problem = model.problem { ProblemPanel(problem: problem, model: model).frame(maxWidth: 520) }
                if recording {
                    TranscriptPanel(lines: model.lines, markers: model.markers, live: model.hq == .standard || model.transcribeLive)
                        .frame(maxWidth: 560)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 22)
        }
        .scrollIndicators(.never)
        .foregroundStyle(Theme.ink)
        .background(RadialGradient(colors: [Theme.stageLift, Theme.stage], center: .top, startRadius: 0, endRadius: 620).ignoresSafeArea())
        .animation(.easeInOut(duration: 0.25), value: model.phase)
        .task { await model.open() }
        .onReceive(refresh) { _ in model.refreshVolumes() }
        .sheet(isPresented: $showingGuide) { MicGuide(model: model) }
        .alert("LightPod hasn't heard your mic", isPresented: Binding(get: { model.silentStartWarning },
                                                                    set: { if !$0 { model.cancelSilentStart() } })) {
            Button("Record anyway") { Task { await model.recordAnyway() } }
            Button("Cancel", role: .cancel) { model.cancelSilentStart() }
        } message: {
            Text(model.muted ? "You're muted. Press M to unmute, or record anyway."
                : "Nothing has come through \(model.activeInput?.name ?? "the mic") in the last 20 seconds. Check it's the right mic and not muted on the mic itself.")
        }
    }

    @ViewBuilder private var stage: some View {
        ZStack {
            Circle()
                .fill(Color(model.glow.colour))
                .frame(width: 210, height: 210)
                .scaleEffect(0.85 + 0.3 * model.glow.intensity)
                .opacity(model.glow.intensity * 0.55)
                .blur(radius: 40)
            StudioMic(rim: Color(model.glow.colour), rimStrength: model.glow.intensity)
                .frame(width: 200, height: recording ? 210 : 280)
                .opacity(model.muted ? 0.55 : 1)
            if model.muted { MutedBadge() }
        }
        .frame(height: recording ? 220 : 290)
        .animation(.easeOut(duration: 0.15), value: model.glow)
        if let start = model.recordingStartedAt {
            RecordingClockView(start: start, pausedAt: model.pausedAt)
        }
        HStack(spacing: 28) {
            MuteButton(model: model)
            BigButton(model: model)
            ClipCount(model: model).frame(width: 44)
        }
        Text(hint).font(.system(size: 13)).foregroundStyle(Theme.mute).multilineTextAlignment(.center)
        if model.tooLoud {
            Chip(text: "Too loud: turn the gain down", colour: Theme.red, tinted: true)
                .help("Your mic is hitting full scale, which distorts. Turn the gain down on the mic, or move back a little.")
        }
        if model.phase == .recording {
            HStack(spacing: 10) {
                Button(model.pausedAt == nil ? "Pause" : "Carry on") { model.togglePause() }
                    .keyboardShortcut("p", modifiers: [])
                    .help(model.pausedAt == nil ? "Pause (P). Nothing is recorded until you carry on." : "Carry on recording (P)")
                Button("Add a marker") { model.addMarker() }
                    .keyboardShortcut("k", modifiers: [])
                    .help("Mark this moment (K) so you can find it later in the transcript and the Library")
                if !model.markers.isEmpty {
                    Text(model.markers.count == 1 ? "1 marker" : "\(model.markers.count) markers")
                        .font(.system(size: 12)).foregroundStyle(Theme.blue)
                }
            }
            .buttonStyle(PillButton())
        }
    }

    private var hint: String {
        switch model.phase {
        case .ready, .saved: "Press Space or click to record.\nDo Not Disturb turns on, everything saves as you go."
        case .starting: model.note ?? "Starting…"
        case .recording where model.pausedAt != nil: "Paused, nothing is being recorded. P carries on, Space stops."
        case .recording: "Recording. Space stops, M mutes, P pauses, K adds a marker."
        case .stopping: "Saving…"
        }
    }

    @ViewBuilder private var chips: some View {
        HStack(spacing: 8) {
            Chip(text: model.focusStatus.label, colour: model.focusStatus.isHealthy ? Theme.blue : Theme.red,
                 tinted: !model.focusStatus.isHealthy && model.focusStatus != .checking)
            if model.mode.capturesGuest {
                if model.defaultOutput?.isHeadphones == true {
                    Chip(text: "Headphones on")
                } else {
                    Chip(text: "No headphones: guest may echo into your mic", colour: Theme.blue, tinted: true)
                }
            }
        }
    }
}

struct ModeSwitch: View {
    @ObservedObject var model: LiveTranscript

    var body: some View {
        HStack(spacing: 6) {
            ForEach(RecordingMode.allCases, id: \.self) { mode in
                Button(mode == .interview ? "Interview (guest on a call)" : mode.title) { Task { await model.setMode(mode) } }
                    .buttonStyle(PillButton(lit: mode == model.mode, size: 11))
                    .focusable(false)
            }
        }
        .disabled(!model.phase.canChangeMode)
        .opacity(model.phase.canChangeMode ? 1 : 0.5)
        .help(model.phase.canChangeMode ? "Just me records your mic only. Interview adds your guest from the Mac's sound."
            : "Stop recording to change mode")
    }
}

/// Red dot to record, red square to stop, each with the GLITCH RGB split; a slow red ring turns around it while
/// recording.
struct BigButton: View {
    @ObservedObject var model: LiveTranscript
    @State private var hovering = false

    var body: some View {
        let recording = model.phase.isRecording
        Button { Task { await model.toggle() } } label: {
            ZStack {
                Circle().fill(Theme.raised)
                Circle().strokeBorder(recording ? Theme.red.opacity(0.35) : Theme.line, lineWidth: 3)
                if model.phase.action == nil {
                    ProgressView().controlSize(.small)
                } else if recording {
                    split(RoundedRectangle(cornerRadius: 9, style: .continuous), Theme.red)
                } else {
                    split(Circle(), Theme.red)
                }
            }
            .frame(width: 92, height: 92)
            .background(Circle().fill(Theme.red.opacity(hovering ? 0.25 : 0)).padding(-10))
            .overlay { if recording { SlowRing().frame(width: 116, height: 116) } }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.space, modifiers: [])
        .disabled(model.phase.action == nil)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.2), value: hovering)
        .accessibilityLabel(recording ? "Stop recording" : "Record")
    }

    private func split(_ shape: some Shape, _ colour: Color) -> some View {
        ZStack {
            shape.fill(Theme.red.opacity(0.55)).offset(x: -1.5)
            shape.fill(Theme.blue.opacity(0.55)).offset(x: 1.5)
            shape.fill(colour)
        }
        .frame(width: 34, height: 34)
    }
}

struct SlowRing: View {
    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) / 6
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(AngularGradient(colors: [Theme.red.opacity(0), Theme.red.opacity(0.7)], center: .center,
                                        startAngle: .zero, endAngle: .degrees(270)),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
        }
        .allowsHitTesting(false)
    }
}

/// REC and the running time; paused, PAUSED in blue and the time held.
struct RecordingClockView: View {
    let start: Date
    var pausedAt: Date?

    var body: some View {
        let colour = pausedAt == nil ? Theme.red : Theme.blue
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Circle().fill(colour).frame(width: 9, height: 9)
                Text(pausedAt == nil ? "REC" : "PAUSED").font(.system(size: 12, weight: .bold)).tracking(1.4).glitchSplit(colour)
            }
            TimelineView(.periodic(from: start, by: 1)) { context in
                Text(RecordingClock.format((pausedAt ?? context.date).timeIntervalSince(start)))
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct MeterRow: View {
    let label: String
    let level: Float

    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 13)).foregroundStyle(Theme.mute).frame(width: 60, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.raised)
                    Capsule()
                        .fill(LinearGradient(stops: [.init(color: Theme.blue, location: 0), .init(color: Theme.blue, location: 0.6),
                                                     .init(color: Theme.red, location: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                        .mask(alignment: .leading) { Capsule().frame(width: geo.size.width * CGFloat(level)) }
                        .animation(.linear(duration: 0.08), value: level)
                }
            }
            .frame(height: 8)
        }
    }
}

struct ProblemPanel: View {
    let problem: Problem
    @ObservedObject var model: LiveTranscript

    var body: some View {
        Panel(border: Theme.blue.opacity(0.4)) {
            VStack(alignment: .leading, spacing: 6) {
                Text(problem.title).font(.system(size: 15, weight: .semibold))
                Text(problem.message).font(.system(size: 13)).foregroundStyle(Theme.mute).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if let url = problem.settingsURL {
                        Button("Open the setting") { NSWorkspace.shared.open(url) }
                            .buttonStyle(PillButton(lit: true))
                    }
                    if case .microphoneDidNotStart = problem {
                        Button("Use the system default") { Task { await model.chooseInput(.systemDefault) } }
                    }
                    if problem == .guestAudioRefused, model.phase.canChangeMode {
                        Button("Record just me") { Task { await model.setMode(.justMe) } }
                    }
                }
                .buttonStyle(PillButton())
                .padding(.top, 4)
            }
        }
    }
}

struct TranscriptPanel: View {
    let lines: [TranscriptLine]
    var markers: [TimeInterval] = []
    var live = true

    private enum Item: Identifiable {
        case line(TranscriptLine)
        case marker(number: Int, at: TimeInterval)

        var id: String {
            switch self {
            case let .line(line): line.id.uuidString
            case let .marker(number, _): "marker-\(number)"
            }
        }
    }

    /// Lines in the order they arrived, each marker before the first line that starts after it.
    private var items: [Item] {
        var pending = markers.enumerated().sorted { $0.element < $1.element }
        var items: [Item] = []
        for line in lines {
            while let next = pending.first, next.element < line.at {
                items.append(.marker(number: next.offset + 1, at: next.element))
                pending.removeFirst()
            }
            items.append(.line(line))
        }
        return items + pending.map { .marker(number: $0.offset + 1, at: $0.element) }
    }

    var body: some View {
        Panel {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if !live {
                            Text("Live transcript is off for this recording. The audio is saving as usual.").italic().foregroundStyle(Theme.mute)
                        } else if lines.isEmpty {
                            Text("Transcribing live, saved every phrase.").italic().foregroundStyle(Theme.mute)
                        }
                        ForEach(items) { item in
                            switch item {
                            case let .line(line):
                                let who = Text(line.speaker == .guest ? "Guest" : "You")
                                    .foregroundStyle(line.speaker == .guest ? Theme.blue : Theme.ink)
                                let said = Text(line.text).foregroundStyle(line.isFinal ? Theme.ink : Theme.mute)
                                Text("\(who)  \(said)")
                                    .font(.system(size: 14))
                                    .textSelection(.enabled)
                                    .id(item.id)
                            case let .marker(number, at):
                                Label("Marker \(number) at \(RecordingClock.format(at))", systemImage: "flag.fill")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.blue)
                                    .id(item.id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: lines.count + markers.count) {
                    if let last = items.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
        }
        .frame(maxHeight: 170)
    }
}
