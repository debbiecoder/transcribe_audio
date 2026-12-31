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
            HStack(spacing: 0) {
                lyricsColumn
                Divider()
                guessesPanel
                    .frame(width: 320)
            }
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

    /// The left side: the songbook lyrics for the current part, with the live transcript below.
    private var lyricsColumn: some View {
        VStack(spacing: 0) {
            lyricsPanel
            Divider()
            VStack(spacing: 0) {
                languageTabs
                Divider()
                TranscriptView(track: model.activeTrack)
            }
            .frame(minHeight: 130, maxHeight: 180)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var lyricsPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let section = model.currentSection {
                Text([section.label, section.version].compactMap { $0 }.joined(separator: " · "))
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                // The whole part from the songbook, scrollable when it runs long.
                ScrollView {
                    Text(section.lyrics)
                        .font(.title3)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(section)
            } else {
                Text("Lyrics will appear here once the song and part are recognized.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The right side: the current song guess and every candidate with its confidence.
    private var guessesPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(songHeadline)
                .font(.largeTitle.bold())
                .foregroundStyle(model.currentSong == nil ? .secondary : .primary)
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
            ForEach(model.candidates) { candidate in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(candidate.title).lineLimit(2)
                        Spacer(minLength: 8)
                        Text(candidate.score, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                    ProgressView(value: min(candidate.score, 1))
                }
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var songHeadline: String {
        if let song = model.currentSong { return song.title }
        if model.songCount == 0 { return "No songs imported yet" }
        return model.state == .recording ? "Not sure yet…" : "\(model.songCount) songs ready"
    }

    /// The language being transcribed; clicking the other one switches to it.
    private var languageTabs: some View {
        HStack(spacing: 0) {
            ForEach(model.tracks.indices, id: \.self) { index in
                let track = model.tracks[index]
                Button {
                    model.selectLanguage(at: index)
                } label: {
                    Text(track.name)
                        .font(.headline)
                        .foregroundStyle(index == model.selectedLanguage ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                        .padding(.bottom, 8)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(index == model.selectedLanguage ? Color.accentColor : Color.clear)
                                .frame(height: 2)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.state != .idle && model.state != .recording)
            }
        }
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
