import AVFoundation
import Foundation
import TranscriberWebCore
import TranscriptionCore

/// The browser-facing version of `TranscriberModel`: same states, language tracks,
/// matching and section tracking, but audio arrives over a WebSocket.
@MainActor
public final class WebSession: WebSessionHandler {
    enum State: String {
        case idle, preparing, downloading, recording, stopping
    }

    final class Track {
        struct Chunk {
            let text: String
            let date: Date
        }

        let name: String
        let locale: Locale
        let fastResults: Bool
        var chunks: [Chunk] = []
        var live = ""

        init(name: String, language: String, fallback: String, fastResults: Bool = false) {
            self.name = name
            self.fastResults = fastResults
            let current = Locale.current
            locale = current.language.languageCode?.identifier == language ? current : Locale(identifier: fallback)
        }

        var fullText: String { (chunks.map(\.text) + (live.isEmpty ? [] : [live])).joined(separator: "\n") }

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

        func settleLive() { settle(live) }

        func clear() {
            chunks = []
            live = ""
        }

        private func settle(_ text: String) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            live = ""
            if !text.isEmpty { chunks.append(Chunk(text: text, date: .now)) }
        }
    }

    private(set) var state = State.idle
    private(set) var errorMessage: String?
    private(set) var songCount = 0
    private(set) var isImporting = false
    private(set) var currentSong: Song?
    private(set) var currentSection: Song.Section?
    private(set) var currentSongIndex: Int?
    private(set) var currentSectionIndex: Int?
    private(set) var candidates: [WebCandidateState] = []
    private(set) var isAutoMode = true

    let tracks = [
        Track(name: "English", language: "en", fallback: "en-US"),
        Track(name: "Español", language: "es", fallback: "es-US", fastResults: true),
    ]
    private(set) var selectedLanguage = 0
    var activeTrack: Track { tracks[selectedLanguage] }

    private var matcher: SongMatcher?
    private var detector = SongDetector()
    private var sectionTracker: SectionTracker?
    private var sectionMisses = 0
    private let sectionGraceChecks = 3
    private var session: TranscriptionSession?
    private var reader: Task<Void, Never>?
    private var searching: Task<Void, Never>?
    private let sound = SoundActivity()
    private let quietTimeout: TimeInterval = 10
    private let onChange: (String) -> Void
    private static let inputFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true
    )!

    public init(onChange: @escaping (String) -> Void) {
        self.onChange = onChange
    }

    var isEmpty: Bool { activeTrack.chunks.isEmpty && activeTrack.live.isEmpty }
    var fullText: String { activeTrack.fullText }

    private var nextSectionHeading: String? {
        guard let song = currentSong, let index = currentSectionIndex else { return nil }
        let lastVerse = sectionTracker?.songIndex == currentSongIndex ? sectionTracker?.lastVerseIndex : nil
        return SectionTracker.expectedNextHeading(in: song, after: index, lastVerse: lastVerse)
    }

    public func loadSongs() async {
        do {
            let matcher = try await Task.detached { SongMatcher(songs: try SongLibrary.load()) }.value
            self.matcher = matcher
            songCount = matcher.songs.count
        } catch {
            errorMessage = "Couldn't read the song list: \(error.localizedDescription)"
        }
        changed()
    }

    public func importSongs(data: Data) async -> Bool {
        guard state == .idle, !isImporting else { return false }
        isImporting = true
        errorMessage = nil
        changed()
        defer {
            isImporting = false
            changed()
        }
        do {
            let url = FileManager.default.temporaryDirectory.appending(path: "songbook-\(UUID().uuidString).pdf")
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let matcher = try await Task.detached {
                let songs = try SongbookImporter.songs(from: url)
                try SongLibrary.save(songs)
                return SongMatcher(songs: songs)
            }.value
            self.matcher = matcher
            songCount = matcher.songs.count
            clearDetection()
            changed()
            return true
        } catch {
            errorMessage = error.localizedDescription
            changed()
            return false
        }
    }

    // MARK: - Controls

    func toggle() {
        switch state {
        case .idle: start()
        case .recording: stop()
        default: break
        }
    }

    func clear() {
        tracks.forEach { $0.clear() }
        clearDetection()
        changed()
    }

    func setAutoMode(_ enabled: Bool) {
        guard isAutoMode != enabled else { return }
        isAutoMode = enabled
        if enabled { showAutomaticSong() }
        changed()
    }

    func selectSong(at index: Int) {
        guard !isAutoMode, let matcher, matcher.songs.indices.contains(index) else { return }
        currentSong = matcher.songs[index]
        currentSongIndex = index
        currentSection = nil
        currentSectionIndex = nil
        changed()
    }

    func selectSection(at index: Int) {
        guard !isAutoMode, let song = currentSong, song.sections.indices.contains(index) else { return }
        currentSectionIndex = index
        currentSection = song.sections[index]
        changed()
    }

    func selectLanguage(at index: Int) {
        guard tracks.indices.contains(index), index != selectedLanguage else { return }
        switch state {
        case .idle:
            selectedLanguage = index
            clear()
        case .recording:
            selectedLanguage = index
            state = .stopping
            changed()
            Task { [weak self] in await self?.switchLanguage() }
        default:
            break
        }
    }

    // MARK: - Recording

    private func start() {
        guard state == .idle else { return }
        state = .preparing
        errorMessage = nil
        clearDetection()
        changed()
        Task { [weak self] in
            guard let self else { return }
            do {
                let track = self.activeTrack
                let session = try await TranscriptionSession(
                    locale: track.locale, fastResults: track.fastResults
                ) { [weak self] in
                    await self?.showDownloading()
                }
                guard self.state == .preparing || self.state == .downloading else {
                    await session.cancel()
                    return
                }
                self.session = session
                let updates = session.updates
                self.reader = Task { [weak self] in
                    do {
                        for try await update in updates {
                            guard let self else { break }
                            if !update.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                self.sound.record()
                            }
                            track.apply(update)
                            self.changed()
                        }
                    } catch {
                        self?.fail(error)
                    }
                }
                self.sound.reset()
                self.sound.record()
                self.state = .recording
                self.changed()
                self.startSearching()
            } catch {
                self.fail(error)
            }
        }
    }

    private func startSearching() {
        searching = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard self.state == .recording else { return }
                self.resetIfQuiet()
                self.followSection()
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                await self.search()
                self.followSection()
            }
        }
    }

    private func showDownloading() {
        guard state == .preparing else { return }
        state = .downloading
        changed()
    }

    private func stop() {
        guard state == .recording else { return }
        state = .stopping
        changed()
        Task { [weak self] in
            guard let self else { return }
            await self.finishRecording()
            self.reset()
            self.changed()
        }
    }

    private func switchLanguage() async {
        await finishRecording()
        reset()
        clear()
        start()
    }

    private func finishRecording() async {
        searching?.cancel()
        searching = nil
        if let session {
            do {
                try await session.finish()
            } catch {
                errorMessage = error.localizedDescription
                await session.cancel()
            }
        }
        if let reader { await reader.value }
        session = nil
        reader = nil
    }

    private func search() async {
        guard let matcher, !matcher.songs.isEmpty else { return }
        let heard = activeTrack.recentText()
        let matches = await Task.detached { matcher.matches(for: heard) }.value
        guard state == .recording else { return }
        candidates = matches.prefix(4).filter { $0.score >= 0.1 }.map {
            WebCandidateState(id: $0.songIndex, title: matcher.songs[$0.songIndex].title, score: $0.score)
        }
        let locked = detector.current
        let lockedTracker = locked != nil && sectionTracker?.songIndex == locked
        let lockedPartMatches = lockedTracker && sectionTracker?.currentPartMatches == true
        let clearDirectGuess = !lockedPartMatches
            && (matches.first.map { $0.score >= SongDetector.directScore } ?? false)
        let followingLockedSong = lockedTracker
            && (sectionMisses < sectionGraceChecks || lockedPartMatches)
        if followingLockedSong && !clearDirectGuess {
            if isAutoMode { showAutomaticSong() }
            changed()
            return
        }
        detector.update(with: matches, in: matcher)
        if detector.current != locked { sectionMisses = 0 }
        if isAutoMode { showAutomaticSong() }
        changed()
    }

    private func showAutomaticSong() {
        guard isAutoMode else { return }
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
        guard state == .recording else { return }
        guard let matcher, let index = detector.current, matcher.songs.indices.contains(index) else {
            sectionTracker = nil
            changed()
            return
        }
        let song = matcher.songs[index]
        if sectionTracker?.songIndex != index {
            sectionTracker = SectionTracker(songIndex: index, song: song)
            sectionMisses = 0
        }
        let words = sectionTracker?.current == nil ? 20 : SectionTracker.recentWords
        let heard = activeTrack.recentText(seconds: 15, maxWords: words)
        sectionTracker?.update(heard: [heard])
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
        changed()
    }

    private func resetIfQuiet() {
        guard state == .recording, sound.hasBeenSilent(for: quietTimeout) else { return }
        tracks.forEach { $0.clear() }
        clearDetection()
        sound.reset()
        changed()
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
        Task { [weak self] in
            guard let self else { return }
            if self.state == .recording {
                self.stop()
            } else {
                await self.session?.cancel()
                self.reset()
                self.changed()
            }
        }
    }

    private func reset() {
        tracks.forEach { $0.settleLive() }
        session = nil
        reader = nil
        searching = nil
        state = .idle
    }

    // MARK: - Browser input

    public func receiveAudio(_ data: Data) {
        guard state == .recording, let session, let buffer = Self.buffer(from: data) else { return }
        sound.observe(buffer)
        session.append(buffer)
    }

    private static func buffer(from data: Data) -> AVAudioPCMBuffer? {
        let frames = data.count / MemoryLayout<Int16>.size
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { raw in
            guard let source = raw.baseAddress, let destination = buffer.int16ChannelData?[0] else { return }
            memcpy(destination, source, frames * MemoryLayout<Int16>.size)
        }
        return buffer
    }

    /// Handles one JSON control message from the page.
    public func handle(text: String) {
        guard let data = text.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = message["type"] as? String else { return }
        switch type {
        case "start": toggle()
        case "stop": if state == .recording { toggle() }
        case "clear": clear()
        case "auto": if let enabled = message["enabled"] as? Bool { setAutoMode(enabled) }
        case "selectSong": if let index = message["index"] as? Int { selectSong(at: index) }
        case "selectSection": if let index = message["index"] as? Int { selectSection(at: index) }
        case "language": if let index = message["index"] as? Int { selectLanguage(at: index) }
        default: break
        }
    }

    public func snapshotJSON() -> String {
        let snapshot = WebSnapshot(
            state: state.rawValue,
            errorMessage: errorMessage,
            songCount: songCount,
            isImporting: isImporting,
            isAutoMode: isAutoMode,
            selectedLanguage: selectedLanguage,
            currentSong: currentSong,
            currentSongIndex: currentSongIndex,
            currentSectionIndex: currentSectionIndex,
            nextSection: nextSectionHeading,
            candidates: candidates,
            tracks: tracks.map { WebTrackState(name: $0.name, chunks: $0.chunks.map(\.text), live: $0.live) },
            fullText: fullText,
            isEmpty: isEmpty,
            status: status,
            serverAddress: nil,
            mirror: false
        )
        return snapshot.jsonString()
    }

    private var status: String? {
        if isImporting { return "Importing songs (about a minute)…" }
        return switch state {
        case .idle, .recording: nil
        case .preparing: "Getting ready…"
        case .downloading: "Downloading speech model (first time only)…"
        case .stopping: "Finishing…"
        }
    }

    private func changed() {
        onChange(snapshotJSON())
    }
}
