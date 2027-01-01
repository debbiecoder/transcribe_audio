import Foundation

/// Follows which verse, chorus or bridge of a known song is being sung, from the last few
/// words heard. Words that set a section apart count most; lines shared by every verse
/// say little, so the answer stays put through them.
public struct SectionTracker: Sendable {
    /// Enough words to recognize a line, few enough to notice a change quickly. In simulated
    /// singing of a real songbook, 8 beat 12, 16 and 24.
    public static let recentWords = 8
    static let minimumScore = 0.08
    /// The song is already known at this point, so a best guess beats showing nothing.
    static let minimumFirstScore = 0.05
    static let minimumLead = 1.4
    /// Enough matching weight that a stray phonetic coincidence can't name a section.
    static let minimumEvidence = 8.0
    /// How much the expected next part is favored when scores are close. Songs normally
    /// alternate verse and chorus, so a tie at a change should move to that part.
    static let expectedNextBonus = 1.5

    public let songIndex: Int
    public private(set) var current: Int?
    /// True when the latest words actually fit this song's parts with enough evidence.
    public private(set) var isConfident = false
    /// False when `current` was moved forward as a guess and hasn't matched yet.
    private var currentIsConfirmed = false
    private let sections: [Set<UInt64>]
    private let kinds: [Kind]
    private let sectionsContaining: [UInt64: Int]

    private enum Kind {
        case verse, preChorus, chorus, other
    }

    public init(songIndex: Int, song: Song) {
        self.songIndex = songIndex
        sections = song.sections.map { SongMatcher.features(of: $0.lyrics) }
        kinds = song.sections.map { Self.kind(of: $0.label) }
        if sections.count == 1 {  // Nothing to tell apart.
            current = 0
            currentIsConfirmed = true
        }
        sectionsContaining = sections.reduce(into: [:]) { counts, section in
            for feature in section { counts[feature, default: 0] += 1 }
        }
    }

    /// `heard` holds the latest words from each language's transcript.
    public mutating func update(heard: [String]) {
        guard let result = heard.map(scores(for:)).max(by: { ($0.scores.max() ?? 0) < ($1.scores.max() ?? 0) }),
              let rawBest = result.scores.max(),
              let rawBestIndex = result.scores.indices.max(by: { result.scores[$0] < result.scores[$1] }) else {
            isConfident = false
            return
        }
        let raw = result.scores
        guard result.evidence >= Self.minimumEvidence else {
            isConfident = false
            return
        }
        isConfident = rawBest >= (current == nil ? Self.minimumFirstScore : Self.minimumScore)

        // First confident words of a song pick the part that fits best.
        guard let currentIndex = current else {
            guard isConfident else { return }
            current = rawBestIndex
            currentIsConfirmed = true
            return
        }

        // A part we moved to as a guess stays until the words fit another part better.
        guard currentIsConfirmed else {
            guard isConfident else { return }
            if rawBestIndex != currentIndex, rawBest > raw[currentIndex] * 1.1 {
                current = rawBestIndex
                currentIsConfirmed = true
            } else if raw[currentIndex] >= rawBest * 0.999 {
                currentIsConfirmed = true
            }
            return
        }

        // The current part still fits: stay on it.
        var adjusted = raw
        let expected = expectedNext(after: currentIndex)
        if let expected, adjusted.indices.contains(expected), expected != currentIndex {
            adjusted[expected] *= Self.expectedNextBonus
        }
        let bestAdjusted = adjusted.max() ?? 0
        if raw[currentIndex] >= Self.minimumScore, raw[currentIndex] * Self.minimumLead >= bestAdjusted {
            return
        }

        // The song has moved on. Go to the next expected part first, unless the words
        // already fit a different part clearly better; later lines will correct a wrong guess.
        let target: Int
        if let expected, adjusted.indices.contains(expected) {
            if rawBest > 0 {
                target = adjusted.indices.max(by: { adjusted[$0] < adjusted[$1] }) ?? expected
            } else {
                target = expected
            }
        } else if isConfident {
            target = rawBestIndex
        } else {
            return
        }
        current = target
        currentIsConfirmed = isConfident && raw[target] >= rawBest * 0.999
    }

    /// The section a songbook normally sings after `index`: verse → chorus,
    /// chorus → next verse. Falls back to the following section in book order.
    func expectedNext(after index: Int) -> Int? {
        Self.expectedNextIndex(kinds: kinds, after: index)
    }

    /// The same expected order as `expectedNext(after:)`, for any displayed song.
    public static func expectedNextIndex(in song: Song, after index: Int) -> Int? {
        expectedNextIndex(kinds: song.sections.map { kind(of: $0.label) }, after: index)
    }

    /// Display label of the part expected after `index`, such as "Chorus" or "Verse 2".
    public static func expectedNextHeading(in song: Song, after index: Int) -> String? {
        guard let next = expectedNextIndex(in: song, after: index) else { return nil }
        let section = song.sections[next]
        let heading = [section.label, section.version].compactMap { $0 }.joined(separator: " · ")
        return heading.isEmpty ? "Part \(next + 1)" : heading
    }

    private static func expectedNextIndex(kinds: [Kind], after index: Int) -> Int? {
        guard kinds.indices.contains(index) else { return nil }
        switch kinds[index] {
        case .verse:
            if let pre = nextIndex(after: index, in: kinds, where: { $0 == .preChorus }) { return pre }
            if let chorus = nextIndex(after: index, in: kinds, where: { $0 == .chorus })
                ?? kinds.firstIndex(where: { $0 == .chorus }) { return chorus }
        case .preChorus:
            if let chorus = nextIndex(after: index, in: kinds, where: { $0 == .chorus })
                ?? kinds.firstIndex(where: { $0 == .chorus }) { return chorus }
        case .chorus:
            if let verse = nextIndex(after: index, in: kinds, where: { $0 == .verse })
                ?? kinds.firstIndex(where: { $0 == .verse }) { return verse }
        case .other:
            break
        }
        let following = index + 1
        if following < kinds.count { return following }
        // A verse-only song starts over at Verse 1 after its last verse.
        if kinds[index] == .verse,
           let firstVerse = kinds.firstIndex(where: { $0 == .verse }),
           firstVerse != index {
            return firstVerse
        }
        return nil
    }

    private static func nextIndex(after index: Int, in kinds: [Kind], where matches: (Kind) -> Bool) -> Int? {
        guard index + 1 < kinds.count else { return nil }
        return ((index + 1)..<kinds.count).first(where: { matches(kinds[$0]) })
    }

    private static func kind(of label: String?) -> Kind {
        let label = (label ?? "").lowercased()
        if label.contains("pre-chorus") || label.contains("prechorus") || label.contains("precoro") {
            return .preChorus
        }
        if label.contains("chorus") || label.contains("coro") || label.contains("estribillo") {
            return .chorus
        }
        if label.contains("verse") || label.contains("verso") || label.contains("estrofa") {
            return .verse
        }
        return .other
    }

    private func scores(for heard: String) -> (scores: [Double], evidence: Double) {
        var scores = [Double](repeating: 0, count: sections.count)
        var total = 5.0  // Keeps a word or two from deciding.
        var evidence = 0.0
        for feature in SongMatcher.features(of: heard) {
            guard let count = sectionsContaining[feature] else {
                // Unrecognized noise matters a little, not as much as real song words,
                // so a phrase full of transcription garbage still recognizes its part.
                total += 0.1
                continue
            }
            let weight = log(Double(sections.count + 1) / Double(max(1, count))) + 0.05
            total += weight
            evidence += weight
            for index in sections.indices where sections[index].contains(feature) { scores[index] += weight }
        }
        return (scores.map { $0 / total }, evidence)
    }
}
