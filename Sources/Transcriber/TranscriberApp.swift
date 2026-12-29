import SwiftUI
import UniformTypeIdentifiers

@main
struct TranscriberApp: App {
    var body: some Scene {
        // A single Window (not WindowGroup) quits the app, and the mic, when closed.
        Window("Transcriber", id: "main") {
            ContentView()
        }
        .defaultSize(width: 820, height: 620)
    }
}

struct ContentView: View {
    @State private var model = TranscriberModel()
    @State private var isChoosingFile = false

    var body: some View {
        VStack(spacing: 0) {
            songPanel
            Divider()
            HStack(spacing: 0) {
                ForEach(model.tracks) { track in
                    TranscriptView(track: track)
                    if track.id != model.tracks.last?.id { Divider() }
                }
            }
            .frame(minHeight: 120)
            if let message = model.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .padding(10)
            }
            Divider()
            controls
        }
        .frame(minWidth: 620, minHeight: 480)
        .task { await model.loadSongs() }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { Task { await model.importSongs(from: url) } }
        }
    }

    private var songPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(songHeadline)
                .font(.largeTitle.bold())
                .foregroundStyle(model.currentSong == nil ? .secondary : .primary)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
            sectionView
            ForEach(model.candidates) { candidate in
                HStack {
                    Text(candidate.title).lineLimit(1)
                    Spacer()
                    ProgressView(value: min(candidate.score, 1)).frame(width: 120)
                    Text(candidate.score, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                .foregroundStyle(.secondary)
            }
        }
        // Room for a title, a section and four matches, so the divider rarely moves.
        .frame(maxWidth: .infinity, minHeight: 210, alignment: .topLeading)
        .padding(20)
        // Always as tall as its contents; the transcripts below give up the space instead.
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var sectionView: some View {
        if let section = model.currentSection {
            VStack(alignment: .leading, spacing: 2) {
                Text([section.label, section.version].compactMap { $0 }.joined(separator: " · "))
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(section.lyrics.split(separator: "\n").first.map { "“\($0)…”" } ?? "")
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var songHeadline: String {
        if let song = model.currentSong { return song.title }
        if model.songCount == 0 { return "No songs imported yet" }
        return model.state == .recording ? "Not sure yet…" : "\(model.songCount) songs ready"
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button(action: model.toggle) {
                Label(
                    model.state == .recording ? "Stop" : "Record",
                    systemImage: model.state == .recording ? "stop.fill" : "mic.fill"
                )
                .frame(minWidth: 70)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.state == .recording ? .red : .accentColor)
            .controlSize(.large)
            .keyboardShortcut("r")
            .disabled((model.state != .idle && model.state != .recording) || model.isImporting)

            if let status {
                ProgressView().controlSize(.small)
                Text(status).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Import Songs…", systemImage: "music.note.list") { isChoosingFile = true }
                .disabled(model.state != .idle || model.isImporting)
            Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.fullText, forType: .string)
            }
            .disabled(model.isEmpty)
            Button("Clear", systemImage: "trash", action: model.clear)
                .disabled(model.isEmpty || model.state != .idle)
        }
        .padding(14)
    }

    private var status: String? {
        if model.isImporting { return "Importing songs (about a minute)…" }
        return switch model.state {
        case .idle, .recording: nil
        case .preparing: "Getting ready…"
        case .downloading: "Downloading speech model (first time only)…"
        case .stopping: "Finishing…"
        }
    }
}

struct TranscriptView: View {
    let track: LanguageTrack

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(track.name).font(.headline).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(track.chunks) { Text($0.text) }
                    // The live guess stays gray until it settles.
                    if !track.live.isEmpty { Text(track.live).foregroundStyle(.secondary) }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
