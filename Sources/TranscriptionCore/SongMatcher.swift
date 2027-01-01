import Foundation

public struct Song: Codable, Hashable, Sendable {
    public struct Section: Codable, Hashable, Sendable {
        /// "Verse 2", "Chorus"... or nil if the songbook doesn't say.
        public let label: String?
        /// The title of a second version of the song, such as its Spanish translation.
        public let version: String?
        public let lyrics: String

        public init(label: String?, version: String? = nil, lyrics: String) {
            self.label = label
            self.version = version
            self.lyrics = lyrics
        }
    }

    public let title: String
    public let sections: [Section]

    public var lyrics: String { sections.map(\.lyrics).joined(separator: "\n") }

    public init(title: String, sections: [Section]) {
        self.title = title
        self.sections = sections
    }

    public init(title: String, lyrics: String) {
        self.init(title: title, sections: [Section(label: nil, lyrics: lyrics)])
    }
}

public struct SongMatch: Sendable, Equatable {
    public let songIndex: Int
    /// 0...1: how much of what was heard, weighted by rarity, appears in the song.
    public let score: Double

    public init(songIndex: Int, score: Double) {
        self.songIndex = songIndex
        self.score = score
    }
}

/// Finds songs from imperfect transcriptions. Text is broken into words, word pairs and
/// 5-letter pieces that ignore spaces, so "a maze in grace" still matches "amazing grace".
/// Pieces found in few songs count for more than common ones like "Lord".
public final class SongMatcher: Sendable {
    public let songs: [Song]
    private let postings: [UInt64: [Int32]]
    private let features: [Set<UInt64>]
    /// Holds scores down until a reasonable amount has been heard.
    private static let evidenceNeeded = 60.0
    /// Score overlapping stretches so one clear line still identifies the song when
    /// other voices garble the rest of the window.
    private static let windowSize = 16
    private static let windowStride = 8

    public init(songs: [Song]) {
        self.songs = songs
        features = songs.map { song in
            let versions = Set(song.sections.compactMap(\.version)).sorted()
            return Self.features(of: ([song.title] + versions + [song.lyrics]).joined(separator: " "))
        }
        var postings: [UInt64: [Int32]] = [:]
        for (index, set) in features.enumerated() {
            for feature in set { postings[feature, default: []].append(Int32(index)) }
        }
        self.postings = postings
    }

    public func matches(for heard: String, limit: Int = 5) -> [SongMatch] {
        guard !songs.isEmpty else { return [] }
        let heardWords = Self.words(heard)
        guard !heardWords.isEmpty else { return [] }
        var best = [Double](repeating: 0, count: songs.count)
        for window in Self.windows(of: heardWords) {
            var scores = [Double](repeating: 0, count: songs.count)
            var total = 0.0
            for feature in Self.features(of: window) {
                // Ignore noise the songbook has never seen instead of letting it dilute every song.
                guard let found = postings[feature], !found.isEmpty else { continue }
                let weight = log(Double(songs.count + 1) / Double(found.count + 1)) + 0.1
                total += weight
                for index in found { scores[Int(index)] += weight }
            }
            guard total > 0 else { continue }
            let denominator = total + Self.evidenceNeeded
            for index in scores.indices where scores[index] > 0 {
                best[index] = max(best[index], scores[index] / denominator)
            }
        }
        return best.enumerated()
            .filter { $0.element > 0 }
            .sorted { $0.element > $1.element }
            .prefix(limit)
            .map { SongMatch(songIndex: $0.offset, score: $0.element) }
    }

    /// Overlapping stretches of recent words, so a clear bit of singing still scores
    /// even when the rest of the transcript is garbled by other voices.
    static func windows(of words: [String]) -> [String] {
        guard words.count > windowSize else { return [words.joined(separator: " ")] }
        var result: [String] = []
        var start = 0
        while start < words.count {
            let end = min(start + windowSize, words.count)
            result.append(words[start..<end].joined(separator: " "))
            if end == words.count { break }
            start += windowStride
        }
        return result
    }

    /// True for two entries of what is really one song, such as different arrangements.
    func areVersions(_ a: Int, _ b: Int) -> Bool {
        let smaller = min(features[a].count, features[b].count)
        return smaller > 0 && Double(features[a].intersection(features[b]).count) / Double(smaller) > 0.6
    }

    static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func features(of text: String) -> Set<UInt64> {
        let words = words(text)
        var result = Set<UInt64>()
        for word in words {
            result.insert(hash("w" + word))
            // Small in-word pieces still match when group singing garbles a letter or
            // drops or inserts a word, without depending on the word boundaries.
            let letters = Array(word.utf8)
            if letters.count >= 3 {
                for start in 0...(letters.count - 3) {
                    result.insert(hash(letters[start..<start + 3], seed: 11))
                }
            }
        }
        for (a, b) in zip(words, words.dropFirst()) { result.insert(hash("p\(a) \(b)")) }
        let letters = Array(words.joined().utf8)
        if letters.count >= 5 {
            for start in 0...(letters.count - 5) { result.insert(hash(letters[start..<start + 5], seed: 7)) }
        }
        return result
    }

    private static func hash(_ string: String) -> UInt64 { hash(string.utf8, seed: 0) }

    /// FNV-1a
    private static func hash(_ bytes: some Sequence<UInt8>, seed: UInt64) -> UInt64 {
        bytes.reduce(14_695_981_039_346_656_037 ^ seed) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}

/// Turns repeated searches into a steady answer: a song is named only after it is clearly
/// ahead twice in a row, and dropped once nothing has supported it for a while.
public struct SongDetector: Sendable {
    public private(set) var current: Int?
    private var candidate: Int?
    private var streak = 0
    private var misses = 0

    // Chosen by searching a real 1,121-song book for damaged excerpts, with and without the
    // right song present. A low score is fine as long as nothing else comes close.
    static let minimumScore = 0.15
    /// Crowded singing gives lower scores, so a very clear lead can pass on a bit less.
    static let relaxedScore = 0.12
    /// A score shown as 40% or more in the app (which rounds to whole percent) is
    /// confident enough to pick immediately, even without a big lead or a second check.
    public static let directScore = 0.395
    static let strongLead = 3.0
    static let minimumLead = 2.0
    static let checksToConfirm = 2
    static let checksToForget = 10

    public init() {}

    public mutating func update(with matches: [SongMatch], in matcher: SongMatcher) {
        guard let leader = Self.clearLeader(matches, in: matcher) else {
            candidate = nil
            streak = 0
            misses += 1
            if misses >= Self.checksToForget { current = nil }
            return
        }
        misses = 0
        streak = leader == candidate ? streak + 1 : 1
        candidate = leader
        let direct = matches.first.map { $0.songIndex == leader && $0.score >= Self.directScore } ?? false
        if direct || streak >= Self.checksToConfirm { current = leader }
    }

    static func clearLeader(_ matches: [SongMatch], in matcher: SongMatcher) -> Int? {
        guard let best = matches.first else { return nil }
        // At 40% or more the top guess is chosen straight away, even if another song is close.
        if best.score >= directScore { return best.songIndex }
        let rival = matches.dropFirst().first { !matcher.areVersions(best.songIndex, $0.songIndex) }
        let lead = rival.map { best.score / max($0.score, 0.0001) } ?? .infinity
        if best.score < minimumScore, !(best.score >= relaxedScore && lead >= strongLead) { return nil }
        if let rival, best.score < rival.score * minimumLead { return nil }
        return best.songIndex
    }
}
