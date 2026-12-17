import AppKit
import LightPodCore
import SwiftUI

/// The sidebar: every recording, newest first. The selected one shows its actions; right-click has the same.
struct LibraryView: View {
    @ObservedObject var library: SessionLibrary
    @ObservedObject var model: LiveTranscript
    @State private var selection: SessionSummary.ID?
    @State private var confirmingTrash: SessionSummary?
    @State private var trashFailed: String?

    /// The recording under way is still being written, so it is not listed until it stops.
    private var listed: [SessionSummary] {
        library.sessions.filter { !(model.phase.isRecording && $0.folder.lastPathComponent == model.sessionFolder?.lastPathComponent) }
    }

    var body: some View {
        List(selection: $selection) {
            Section {
                if listed.isEmpty {
                    Text("Recordings appear here after you stop.").font(.system(size: 12)).foregroundStyle(Theme.mute)
                }
                ForEach(listed) { session in
                    SessionRow(session: session, selected: selection == session.id) { confirmingTrash = session }
                        .tag(session.id)
                        .contextMenu { SessionActions(session: session) { confirmingTrash = session } }
                }
            } header: {
                Text("LIBRARY").glitchHeader(size: 10)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.panel)
        .task(id: model.phase) { await library.reload() }
        .confirmationDialog("Move this recording to the Trash?", isPresented: Binding(get: { confirmingTrash != nil },
                                                                                       set: { if !$0 { confirmingTrash = nil } }),
                            presenting: confirmingTrash) { session in
            Button("Move to Trash", role: .destructive) {
                do {
                    try library.moveToTrash(session)
                } catch {
                    trashFailed = error.localizedDescription
                }
            }
        } message: { session in
            Text("\(session.title), \(session.dateText). You can get it back from the Trash until you empty it.")
        }
        .alert("Couldn't move it to the Trash", isPresented: Binding(get: { trashFailed != nil }, set: { if !$0 { trashFailed = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(trashFailed ?? "")
        }
    }
}

struct SessionRow: View {
    let session: SessionSummary
    let selected: Bool
    let trash: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink)
            Text("\(session.dateText) · \(RecordingClock.format(session.duration))")
                .font(.system(size: 11)).foregroundStyle(Theme.mute).monospacedDigit()
            if !session.markers.isEmpty {
                MarkerList(markers: session.markers, full: selected)
            }
            if selected {
                HStack(spacing: 6) { SessionActions(session: session, trash: trash) }
                    .buttonStyle(PillButton())
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 3)
    }
}

/// "2 markers", or every marker's time when `full`.
struct MarkerList: View {
    let markers: [TimeInterval]
    var full = true

    var body: some View {
        Label(full ? markers.map(RecordingClock.format).joined(separator: ", ")
                   : markers.count == 1 ? "1 marker" : "\(markers.count) markers",
              systemImage: "flag.fill")
            .font(.system(size: 11)).foregroundStyle(Theme.blue).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Open folder, copy transcript, delete: in the selected row and in the right-click menu.
struct SessionActions: View {
    let session: SessionSummary
    let trash: () -> Void

    var body: some View {
        Button("Open folder") { NSWorkspace.shared.activateFileViewerSelecting([session.folder]) }
        CopyTranscriptButton(session: session)
        Button(role: .destructive, action: trash) { Label("Delete", systemImage: "trash") }
            .help("Move to the Trash")
    }
}

struct CopyTranscriptButton: View {
    let session: SessionSummary
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy transcript") {
            guard let text = SessionLibrary.transcriptText(of: session) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
        .disabled(session.transcript == nil)
        .help(session.transcript == nil ? "This recording has no transcript (live transcript was off)" : "Copy the transcript as text")
    }
}

/// After Stop: proof of what was saved, read back from the folder itself.
struct SavedPanel: View {
    let session: SessionSummary
    @ObservedObject var model: LiveTranscript

    var body: some View {
        VStack(spacing: 14) {
            Text("Saved. \(RecordingClock.format(session.duration))")
                .font(.system(size: 26, weight: .semibold, design: .monospaced))
                .glitchSplit(Theme.blue)
            Panel {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(session.title), \(session.dateText)").font(.system(size: 15, weight: .semibold))
                    Text(session.contents).font(.system(size: 13)).foregroundStyle(Theme.mute)
                    if !session.markers.isEmpty { MarkerList(markers: session.markers) }
                    ForEach(session.files, id: \.name) { file in
                        HStack {
                            Image(systemName: "checkmark").foregroundStyle(Theme.blue)
                            Text(file.name)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)).foregroundStyle(Theme.mute)
                        }
                        .font(.system(size: 12))
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: 520)
            HStack(spacing: 10) {
                Button("Open folder") { NSWorkspace.shared.activateFileViewerSelecting([session.folder]) }
                    .buttonStyle(PillButton(lit: true))
                CopyTranscriptButton(session: session)
                Button("Record another") { Task { await model.toggle() } }
                    .keyboardShortcut(.space, modifiers: [])
            }
            .buttonStyle(PillButton(size: 11))
            Text("Earlier recordings are in the Library on the left.").font(.system(size: 13)).foregroundStyle(Theme.mute)
        }
        .padding(.vertical, 20)
    }
}
