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
    private(set) var currentSongIndex: Int?
    private(set) var currentSectionIndex: Int?
    private(set) var candidates: [Candidate] = []
    /// When on, the app follows the song and section by itself. When off, the user picks
    /// a guess and the part that is currently playing.
    private(set) var isAutoMode = true
    /// LAN address of the local web UI, such as "192.168.1.20:8080".
    private(set) var webServerAddress: String?

    // Apple's model hears one language at a time, so the user picks which one to listen for.
    let tracks = [
        LanguageTrack(name: "English", language: "en", fallback: "en-US"),
        LanguageTrack(name: "Español", language: "es", fallback: "es-US", fastResults: true),
    ]
    private(set) var selectedLanguage = 0
    var activeTrack: LanguageTrack { tracks[selectedLanguage] }

    var isEmpty: Bool { activeTrack.chunks.isEmpty && activeTrack.live.isEmpty }
    var fullText: String { activeTrack.fullText }

    /// The part normally sung after the highlighted one, shown in the corner.
    var nextSectionHeading: String? {
        guard let song = currentSong, let index = currentSectionIndex else { return nil }
        let lastVerse = sectionTracker?.songIndex == currentSongIndex ? sectionTracker?.lastVerseIndex : nil
        return SectionTracker.expectedNextHeading(in: song, after: index, lastVerse: lastVerse)
    }

    private var webMirror: NativeWebMirror?
    private var matcher: SongMatcher?
    private var detector = SongDetector()
    private var sectionTracker: SectionTracker?
    /// Consecutive checks where the identified song's own parts didn't fit. The whole
    /// songbook is searched again only after a short transition spell.
    private var sectionMisses = 0
    private static let sectionGraceChecks = 3
    private var sessions: [TranscriptionSession] = []
    private var microphone: Microphone?
    private var readers: [Task<Void, Never>] = []
    private var searching: Task<Void, Never>?
    /// Clear the old transcript and song answers after this many seconds of microphone silence.
    private static let quietTimeout: TimeInterval = 10

    /// Starts the local web UI that mirrors this app's live state.
    func startWebMirror() {
        guard webMirror == nil else { return }
        let mirror = NativeWebMirror(model: self)
        do {
            try mirror.start()
            webMirror = mirror
            webServerAddress = mirror.address
        } catch {
            fputs("Could not start web mirror: \(error.localizedDescription)\n", stderr)
        }
    }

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

    func setAutoMode(_ enabled: Bool) {
        guard isAutoMode != enabled else { return }
        isAutoMode = enabled
        if enabled { showAutomaticSong() }
    }

    /// In manual mode, picking a guess shows that song's full lyrics.
    func selectSong(at index: Int) {
        guard !isAutoMode, let matcher, matcher.songs.indices.contains(index) else { return }
        currentSong = matcher.songs[index]
        currentSongIndex = index
        currentSection = nil
        currentSectionIndex = nil
    }

    /// In manual mode, picking a part marks it as what is currently playing.
    func selectSection(at index: Int) {
        guard !isAutoMode, let song = currentSong, song.sections.indices.contains(index) else { return }
        currentSectionIndex = index
        currentSection = song.sections[index]
    }

    /// Switches the transcription language. While recording, the current session is
    /// replaced so only the newly chosen language is listened to.
    func selectLanguage(at index: Int) {
        guard tracks.indices.contains(index), index != selectedLanguage else { return }
        switch state {
        case .idle:
            selectedLanguage = index
            clear()
        case .recording:
            selectedLanguage = index
            state = .stopping
            Task { await switchLanguage() }
        default:
            break
        }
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
            let track = activeTrack
            let session = try await TranscriptionSession(locale: track.locale, fastResults: track.fastResults) { [weak self] in
                await self?.showDownloading()
            }
            sessions.append(session)
            let updates = session.updates
            readers.append(Task { [weak self] in
                do {
                    for try await update in updates {
                        if !update.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self?.microphone?.recordActivity()
                        }
                        track.apply(update)
                    }
                } catch {
                    self?.fail(error)
                }
            })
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
                    self?.resetIfQuiet()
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
        await finishRecording()
        reset()
    }

    private func switchLanguage() async {
        await finishRecording()
        reset()
        clear()
        await start()
    }

    /// Stops the microphone and transcription sessions, waiting for their last words.
    private func finishRecording() async {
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
        for reader in readers { await reader.value }
    }

    private func search() async {
        guard let matcher, !matcher.songs.isEmpty else { return }
        let heard = activeTrack.recentText()
        let matches = await Task.detached {
            matcher.matches(for: heard)
        }.value
        guard state == .recording else { return }
        candidates = matches.prefix(4).filter { $0.score >= 0.1 }.map {
            Candidate(id: $0.songIndex, title: matcher.songs[$0.songIndex].title, score: $0.score)
        }
        // Once a song is known, verse/chorus changes are resolved inside that song.
        // Leave the whole songbook alone until its own parts stop fitting. While the
        // current part's lyrics still match, never let another song take over, even
        // if it has a very high guess.
        let locked = detector.current
        let lockedTracker = locked != nil && sectionTracker?.songIndex == locked
        let lockedPartMatches = lockedTracker && sectionTracker?.currentPartMatches == true
        let clearDirectGuess = !lockedPartMatches
            && (matches.first.map { $0.score >= SongDetector.directScore } ?? false)
        let followingLockedSong = lockedTracker
            && (sectionMisses < Self.sectionGraceChecks || lockedPartMatches)
        if followingLockedSong && !clearDirectGuess {
            if isAutoMode { showAutomaticSong() }
            return
        }
        detector.update(with: matches, in: matcher)
        if detector.current != locked { sectionMisses = 0 }
        if isAutoMode { showAutomaticSong() }
    }

    /// Puts the automatically detected song and section on screen, if Auto-mode is on.
    private func showAutomaticSong() {
        guard isAutoMode else { return }
        // A song that briefly stops matching while singing continues stays on screen;
        // only clearing or real silence wipes the lyrics.
        guard let matcher, let index = detector.current else { return }
        let song = matcher.songs[index]
        currentSong = song
        currentSongIndex = index
        if sectionTracker?.songIndex == index, let sectionIndex = sectionTracker?.current {
            currentSectionIndex = sectionIndex
            currentSection = song.sections[sectionIndex]
        } else {
            currentSection = nil
            currentSectionIndex = nil
        }
    }

    private func followSection() {
        guard state == .recording else { return }  // Keep the last answer on screen after Stop.
        guard let matcher, let index = detector.current, matcher.songs.indices.contains(index) else {
            // Keep the last part highlighted while singing continues; the detector may
            // simply be waiting for a clearer phrase.
            sectionTracker = nil
            return
        }
        let song = matcher.songs[index]
        if sectionTracker?.songIndex != index {
            sectionTracker = SectionTracker(songIndex: index, song: song)
            sectionMisses = 0
        }
        // The first answer can draw on more words; after that, only the latest matter.
        let words = sectionTracker?.current == nil ? 20 : SectionTracker.recentWords
        sectionTracker?.update(heard: [activeTrack.recentText(seconds: 15, maxWords: words)])
        if sectionTracker?.isConfident == true || sectionTracker?.currentPartMatches == true {
            sectionMisses = 0
        } else {
            sectionMisses += 1
        }
        if isAutoMode {
            currentSong = song
            currentSongIndex = index
            let sectionIndex = sectionTracker?.current
            currentSectionIndex = sectionIndex
            currentSection = sectionIndex.map { song.sections[$0] }
        }
    }

    /// A long spell of real microphone silence ends the current song: wipe what was heard
    /// and start fresh. Ambient sound or music keeps the screen as it is.
    private func resetIfQuiet() {
        guard state == .recording, microphone?.hasBeenSilent(for: Self.quietTimeout) == true else { return }
        tracks.forEach { $0.clear() }
        clearDetection()
        microphone?.resetSilence()
    }

    private func clearDetection() {
        sectionTracker = nil
        sectionMisses = 0
        currentSection = nil
        currentSectionIndex = nil
        detector = SongDetector()
        currentSong = nil
        currentSongIndex = nil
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
