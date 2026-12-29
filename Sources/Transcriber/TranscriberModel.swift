import AVFoundation
import Observation
import TranscriptionCore

/// The running transcript for one language.
@MainActor
@Observable
final class LanguageTrack: Identifiable {
    struct Chunk: Identifiable {
        let id: Int
        let text: String
        let date: Date
    }

    let name: String
    let locale: Locale
    let fastResults: Bool
    private(set) var chunks: [Chunk] = []
    private(set) var live = ""

    init(name: String, language: String, fallback: String, fastResults: Bool = false) {
        self.name = name
        self.fastResults = fastResults
        let current = Locale.current
        locale = current.language.languageCode?.identifier == language ? current : Locale(identifier: fallback)
    }

    var fullText: String { (chunks.map(\.text) + (live.isEmpty ? [] : [live])).joined(separator: "\n") }

    /// What was heard lately, which is what gets searched for.
    func recentText(seconds: TimeInterval = 30, maxWords: Int = 50) -> String {
        let cutoff = Date.now.addingTimeInterval(-seconds)
        let recent = chunks.suffix(50).filter { $0.date > cutoff }.map(\.text) + [live]
        return recent.joined(separator: " ").split(whereSeparator: \.isWhitespace)
            .suffix(maxWords).joined(separator: " ")
    }

    func apply(_ update: TranscriptionSession.Update) {
        if update.isFinal {
            settle(update.text)
        } else {
            live = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Keeps words that were heard but never finalized.
    func settleLive() { settle(live) }

    func clear() {
        chunks = []
        live = ""
    }

    private func settle(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        live = ""
        if !text.isEmpty { chunks.append(Chunk(id: chunks.count, text: text, date: .now)) }
    }
}

@MainActor
@Observable
final class TranscriberModel {
    enum State { case idle, preparing, downloading, recording, stopping }
    struct Candidate: Identifiable {
        let id: Int
        let title: String
        let score: Double
    }

    private(set) var state = State.idle
    private(set) var errorMessage: String?
    private(set) var songCount = 0
    private(set) var isImporting = false
    private(set) var currentSong: Song?
    private(set) var currentSection: Song.Section?
    private(set) var candidates: [Candidate] = []

    // Apple's model hears one language at a time, so both run side by side.
    let tracks = [
        LanguageTrack(name: "English", language: "en", fallback: "en-US"),
        LanguageTrack(name: "Español", language: "es", fallback: "es-US", fastResults: true),
    ]

    var isEmpty: Bool { tracks.allSatisfy { $0.chunks.isEmpty && $0.live.isEmpty } }
    var fullText: String { tracks.map { "\($0.name)\n\($0.fullText)" }.joined(separator: "\n\n") }

    private var matcher: SongMatcher?
    private var detector = SongDetector()
    private var sectionTracker: SectionTracker?
    private var sessions: [TranscriptionSession] = []
    private var microphone: Microphone?
    private var readers: [Task<Void, Never>] = []
    private var searching: Task<Void, Never>?

    func loadSongs() async {
        do {
            let matcher = try await Task.detached { SongMatcher(songs: try SongLibrary.load()) }.value
            self.matcher = matcher
            songCount = matcher.songs.count
        } catch {
            errorMessage = "Couldn't read the song list: \(error.localizedDescription)"
        }
    }

    /// Replaces the song list with the songs in a PDF songbook.
    func importSongs(from url: URL) async {
        guard state == .idle, !isImporting else { return }
        isImporting = true
        errorMessage = nil
        defer { isImporting = false }
        do {
            let matcher = try await Task.detached {
                let songs = try SongbookImporter.songs(from: url)
                try SongLibrary.save(songs)
                return SongMatcher(songs: songs)
            }.value
            self.matcher = matcher
            songCount = matcher.songs.count
            clearDetection()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggle() {
        switch state {
        case .idle: Task { await start() }
        case .recording: Task { await stop() }
        default: break
        }
    }

    func clear() {
        tracks.forEach { $0.clear() }
        clearDetection()
    }

    private func start() async {
        guard state == .idle else { return }
        state = .preparing
        errorMessage = nil
        clearDetection()
        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw TranscriptionError.microphoneDenied
            }
            for track in tracks {
                let session = try await TranscriptionSession(locale: track.locale, fastResults: track.fastResults) { [weak self] in
                    await self?.showDownloading()
                }
                sessions.append(session)
                let updates = session.updates
                readers.append(Task { [weak self] in
                    do {
                        for try await update in updates { track.apply(update) }
                    } catch {
                        self?.fail(error)
                    }
                })
            }
            let microphone = Microphone(
                onBuffer: { [sessions] buffer in sessions.forEach { $0.append(buffer) } },
                onFailure: { [weak self] error in Task { @MainActor in self?.fail(error) } }
            )
            self.microphone = microphone
            try microphone.start()
            state = .recording
            searching = Task { [weak self] in
                while !Task.isCancelled {
                    // Sections change faster than songs, so they're checked twice as often.
                    try? await Task.sleep(for: .seconds(1))
                    self?.followSection()
                    try? await Task.sleep(for: .seconds(1))
                    await self?.search()
                    self?.followSection()
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            microphone?.stop()
            for session in sessions { await session.cancel() }
            reset()
        }
    }

    private func stop() async {
        guard state == .recording else { return }
        state = .stopping
        searching?.cancel()
        microphone?.stop()
        for session in sessions {
            do {
                try await session.finish()
            } catch {
                errorMessage = error.localizedDescription
                await session.cancel()
            }
        }
        for reader in readers { await reader.value }  // Wait for the last words to arrive.
        reset()
    }

    private func search() async {
        guard let matcher, !matcher.songs.isEmpty else { return }
        let heard = tracks.map { $0.recentText() }
        let matches = await Task.detached {
            // Whichever language makes sense of the singing gives the higher score.
            var best: [Int: Double] = [:]
            for match in heard.flatMap({ matcher.matches(for: $0) }) {
                best[match.songIndex] = max(best[match.songIndex] ?? 0, match.score)
            }
            return best.map { SongMatch(songIndex: $0.key, score: $0.value) }.sorted { $0.score > $1.score }
        }.value
        guard state == .recording else { return }
        detector.update(with: matches, in: matcher)
        currentSong = detector.current.map { matcher.songs[$0] }
        candidates = matches.prefix(4).filter { $0.score >= 0.1 }.map {
            Candidate(id: $0.songIndex, title: matcher.songs[$0.songIndex].title, score: $0.score)
        }
    }

    private func followSection() {
        guard state == .recording else { return }  // Keep the last answer on screen after Stop.
        guard let index = detector.current, let song = currentSong else {
            sectionTracker = nil
            currentSection = nil
            return
        }
        if sectionTracker?.songIndex != index { sectionTracker = SectionTracker(songIndex: index, song: song) }
        // The first answer can draw on more words; after that, only the latest matter.
        let words = sectionTracker?.current == nil ? 20 : SectionTracker.recentWords
        sectionTracker?.update(heard: tracks.map { $0.recentText(seconds: 15, maxWords: words) })
        currentSection = sectionTracker?.current.map { song.sections[$0] }
    }

    private func clearDetection() {
        sectionTracker = nil
        currentSection = nil
        detector = SongDetector()
        currentSong = nil
        candidates = []
    }

    private func fail(_ error: Error) {
        errorMessage = error.localizedDescription
        Task { await stop() }
    }

    private func reset() {
        tracks.forEach { $0.settleLive() }
        sessions = []
        microphone = nil
        readers = []
        searching = nil
        state = .idle
    }

    private func showDownloading() { state = .downloading }
}
