import SwiftUI
import TranscriptionCore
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
        .task {
            model.startWebMirror()
            await model.loadSongs()
        }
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
            if let song = model.currentSong {
                songLyrics(song)
            } else {
                Text(emptyLyricsHint)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyLyricsHint: String {
        if model.songCount == 0 { return "Import a songbook to see lyrics here." }
        if model.isAutoMode { return "Lyrics will appear here once the song and part are recognized." }
        return "Auto-mode is off. Click a song guess on the right to see its full lyrics."
    }

    /// The whole guessed song, with the current part highlighted. In manual mode each part
    /// can be clicked to mark it as what is currently playing.
    private func songLyrics(_ song: Song) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(song.sections.indices, id: \.self) { index in
                        let section = song.sections[index]
                        let selected = model.currentSectionIndex == index
                        Group {
                            if model.isAutoMode {
                                sectionBlock(section, selected: selected)
                            } else {
                                Button {
                                    model.selectSection(at: index)
                                } label: {
                                    sectionBlock(section, selected: selected)
                                }
                                .buttonStyle(.plain)
                                .help("Mark this part as what is currently playing")
                            }
                        }
                        .id(index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.currentSectionIndex) { _, index in
                guard model.isAutoMode, let index else { return }
                withAnimation { proxy.scrollTo(index, anchor: .center) }
            }
        }
        // A new song always starts at the top instead of inheriting the previous
        // song's scroll offset (which could leave a short song scrolled out of view).
        .id(model.currentSongIndex)
    }

    private func sectionBlock(_ section: Song.Section, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let heading = [section.label, section.version].compactMap { $0 }.joined(separator: " · ")
            if !heading.isEmpty {
                Text(heading)
                    .font(.headline)
                    .underline(selected, color: .accentColor)
                    .foregroundStyle(.tint)
            }
            Text(section.lyrics)
                .font(.title3)
                .underline(selected, color: .accentColor)
                .lineSpacing(4)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            selected ? Color.accentColor.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
    }

    /// The right side: the current song guess and every candidate with its confidence.
    private var guessesPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Auto-mode", isOn: Binding(
                get: { model.isAutoMode },
                set: { model.setAutoMode($0) }
            ))
            .toggleStyle(.switch)
            Text(songHeadline)
                .font(.largeTitle.bold())
                .foregroundStyle(model.currentSong == nil ? .secondary : .primary)
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
            ForEach(model.candidates) { candidate in
                candidateRow(candidate)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Text(nextPartText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("The part normally sung next")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func candidateRow(_ candidate: TranscriberModel.Candidate) -> some View {
        let selected = model.currentSongIndex == candidate.id
        return Button {
            model.selectSong(at: candidate.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(candidate.title)
                        .lineLimit(2)
                        .fontWeight(selected ? .semibold : .regular)
                    Spacer(minLength: 8)
                    Text(candidate.score, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                ProgressView(value: min(candidate.score, 1))
            }
            .foregroundStyle(selected ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isAutoMode)
        .help(model.isAutoMode ? "Turn off Auto-mode to choose a guess" : "Show this song's full lyrics")
    }

    private var nextPartText: String {
        "Next: \(model.nextSectionHeading ?? "—")"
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
            if let address = model.webServerAddress {
                Text("Web: \(address)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)
                    .help("Address of the local web UI")
            }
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
