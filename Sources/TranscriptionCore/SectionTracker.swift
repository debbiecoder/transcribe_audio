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
    /// True while the latest words still match the current part's lyrics. Callers
    /// should not jump to another song or part while this is true.
    public private(set) var currentPartMatches = false
    /// False when `current` was moved forward as a guess and hasn't matched yet.
    private var currentIsConfirmed = false
    private let sections: [Set<UInt64>]
    private let sectionWords: [[String]]
    private let kinds: [Kind]
    private let sectionsContaining: [UInt64: Int]
    /// Furthest lyric word matched in the current section, so repeated lines can be
    /// placed in order rather than always matching their first appearance.
    private var position = -1
    /// Normalized words from the last update, used to skip the overlapping part of
    /// rolling transcript windows so old words can't match repeated upcoming lines.
    private var previousHeardWords: [String] = []
    /// Part just finished; while the predicted next part is unconfirmed, leftover
    /// words from this part must not pull the highlight back.
    private var completedSection: Int?
    /// Most recent verse confirmed, so the chorus predicts the verse that follows it
    /// (Verse 1 → Chorus → Verse 2 → Chorus → Verse 3 …) rather than always Verse 1.
    public private(set) var lastVerseIndex: Int?

    private enum Kind {
        case verse, preChorus, chorus, other
    }

    public init(songIndex: Int, song: Song) {
        self.songIndex = songIndex
        sections = song.sections.map { SongMatcher.features(of: $0.lyrics) }
        sectionWords = song.sections.map { SongMatcher.words($0.lyrics) }
        kinds = song.sections.map { Self.kind(of: $0.label) }
        if sections.count == 1 {  // Nothing to tell apart.
            current = 0
            currentIsConfirmed = true
            if kinds[0] == .verse { lastVerseIndex = 0 }
        }
        sectionsContaining = sections.reduce(into: [:]) { counts, section in
            for feature in section { counts[feature, default: 0] += 1 }
        }
    }

    /// `heard` holds the latest words from each language's transcript.
    public mutating func update(heard: [String]) {
        let analyzed = heard.map { (text: $0, result: scores(for: $0)) }
        guard let chosen = analyzed.max(by: { ($0.result.scores.max() ?? 0) < ($1.result.scores.max() ?? 0) }),
              let rawBest = chosen.result.scores.max(),
              let rawBestIndex = chosen.result.scores.indices.max(by: { chosen.result.scores[$0] < chosen.result.scores[$1] }) else {
            isConfident = false
            currentPartMatches = false
            return
        }
        let raw = chosen.result.scores
        let text = chosen.text
        let rawWords = SongMatcher.words(text)
        let freshWords = rawWords.isEmpty ? [] : Self.freshWords(in: rawWords, after: previousHeardWords)
        if !rawWords.isEmpty { previousHeardWords = rawWords }
        guard chosen.result.evidence >= Self.minimumEvidence else {
            isConfident = false
            currentPartMatches = false
            return
        }
        isConfident = rawBest >= (current == nil ? Self.minimumFirstScore : Self.minimumScore)
        // No new words since the last update (for example while the singer pauses
        // between lines): keep the current part instead of re-scoring old words.
        guard !freshWords.isEmpty || current == nil else { return }

        // First confident words of a song pick the part that fits best.
        guard let currentIndex = current else {
            currentPartMatches = false
            guard isConfident else { return }
            current = rawBestIndex
            currentIsConfirmed = true
            noteConfirmedVerse(rawBestIndex)
            position = -1
            completedSection = nil
            let matched = matchLyrics(words: rawWords)
            currentPartMatches = matched || raw[rawBestIndex] >= Self.minimumScore
            return
        }

        // A part we moved to as a guess stays until the new words fit another part
        // better. Ignore words from the part just finished, even when other verses
        // share the same line and the old window would still favor one of them.
        guard currentIsConfirmed else {
            let matched = matchLyrics(words: freshWords)
            let fresh = scores(for: freshWords.joined(separator: " "))
            let useFresh = fresh.evidence >= Self.minimumEvidence * 0.5
            let scoresToUse = useFresh ? fresh.scores : raw
            let candidates = scoresToUse.indices.filter { $0 != completedSection }
            let bestIndex = candidates.max(by: { scoresToUse[$0] < scoresToUse[$1] }) ?? currentIndex
            let bestScore = scoresToUse[bestIndex]
            let currentScore = scoresToUse[currentIndex]
            guard matched || useFresh || isConfident else {
                currentPartMatches = false
                return
            }
            if !matched, useFresh, bestIndex != currentIndex, bestScore >= Self.minimumScore, bestScore > currentScore * 1.1 {
                current = bestIndex
                currentIsConfirmed = true
                noteConfirmedVerse(bestIndex)
                completedSection = nil
                position = -1
                let newMatched = matchLyrics(words: freshWords)
                currentPartMatches = newMatched || bestScore >= Self.minimumScore
            } else if matched || (useFresh && currentScore >= Self.minimumScore && currentScore >= bestScore * 0.999) {
                currentIsConfirmed = true
                noteConfirmedVerse(currentIndex)
                completedSection = nil
                currentPartMatches = true
            } else {
                currentPartMatches = matched || (useFresh && currentScore >= Self.minimumScore)
            }
            return
        }

        // Follow the actual lyrics of the current part. Reaching its last lyric word
        // moves straight on to the part the song is expected to sing next.
        let previousPosition = position
        let matched = matchLyrics(words: freshWords)
        if position > previousPosition,
           sectionWords.indices.contains(currentIndex),
           !sectionWords[currentIndex].isEmpty,
           position >= sectionWords[currentIndex].count - 1,
           let next = expectedNext(after: currentIndex), next != currentIndex {
            current = next
            currentIsConfirmed = false
            completedSection = currentIndex
            position = -1
            currentPartMatches = false
            return
        }

        // The current part still has matching lyrics: do not jump to another part
        // just because shared words also score better somewhere else.
        currentPartMatches = matched
        if matched { return }

        // The current part still fits: stay on it.
        var adjusted = raw
        let expected = expectedNext(after: currentIndex)
        if let expected, adjusted.indices.contains(expected), expected != currentIndex {
            adjusted[expected] *= Self.expectedNextBonus
        }
        let bestAdjusted = adjusted.max() ?? 0
        if raw[currentIndex] >= Self.minimumScore, raw[currentIndex] * Self.minimumLead >= bestAdjusted {
            currentPartMatches = true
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
            currentPartMatches = false
            return
        }
        current = target
        currentIsConfirmed = isConfident && raw[target] >= rawBest * 0.999
        if currentIsConfirmed { noteConfirmedVerse(target) }
        if target != currentIndex {
            completedSection = nil
            position = -1
            let newMatched = matchLyrics(words: freshWords)
            currentPartMatches = newMatched || raw[target] >= Self.minimumScore
        } else {
            currentPartMatches = raw[target] >= Self.minimumScore
        }
    }

    /// Words newly added to a rolling transcript window: drop the overlap with the
    /// previous update so old words don't match the next repeated lyric line.
    private static func freshWords(in words: [String], after previous: [String]) -> [String] {
        guard !previous.isEmpty, !words.isEmpty else { return words }
        let limit = min(previous.count, words.count)
        for overlap in stride(from: limit, through: 1, by: -1) {
            let old = previous.suffix(overlap)
            let new = words.prefix(overlap)
            if old.elementsEqual(new) { return Array(words.dropFirst(overlap)) }
            // Speech recognition sometimes revises a word or two inside the overlap.
            guard overlap >= 2 else { continue }
            let same = zip(old, new).reduce(0) { $0 + ($1.0 == $1.1 ? 1 : 0) }
            if Double(same) >= Double(overlap) * 0.7 {
                return Array(words.dropFirst(overlap))
            }
        }
        return words
    }

    private mutating func noteConfirmedVerse(_ index: Int) {
        if kinds.indices.contains(index), kinds[index] == .verse { lastVerseIndex = index }
    }

    /// Matches the newly heard words, in order, to the lyrics of the current part.
    /// Matching starts just past the furthest word already placed, so repeated lines are
    /// followed in sequence rather than always jumping back to their first appearance.
    @discardableResult
    private mutating func matchLyrics(words heard: [String]) -> Bool {
        guard let index = current, sectionWords.indices.contains(index) else { return false }
        let lyric = sectionWords[index]
        guard !lyric.isEmpty else { return false }
        var cursor = max(position, -1)
        let start = cursor + 1
        guard start < lyric.count else { return false }
        for word in heard {
            let lower = cursor + 1
            let upper = min(lyric.count - 1, cursor + Self.maximumWordGap)
            guard lower <= upper else { break }
            if let found = (lower...upper).first(where: { Self.wordsMatch(word, lyric[$0]) }) {
                cursor = found
            }
        }
        guard cursor > position else { return false }
        position = cursor
        return true
    }

    /// How many lyric words a single heard word may skip over when aligning.
    private static let maximumWordGap = 6

    /// Tolerates small transcription errors such as "amazin" for "amazing" or
    /// "toys" for "toils".
    private static func wordsMatch(_ heard: String, _ lyric: String) -> Bool {
        if heard == lyric { return true }
        let shortest = min(heard.count, lyric.count)
        guard shortest >= 4 else { return false }
        if heard.hasPrefix(lyric) || lyric.hasPrefix(heard) { return true }
        let a = Array(heard), b = Array(lyric)
        guard abs(a.count - b.count) <= 1 else { return false }
        var i = 0, j = 0
        var edits = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                i += 1
                j += 1
                continue
            }
            edits += 1
            if edits > 1 { return false }
            if a.count > b.count { i += 1 }
            else if b.count > a.count { j += 1 }
            else { i += 1; j += 1 }
        }
        edits += (a.count - i) + (b.count - j)
        return edits <= 1
    }

    /// The section a songbook normally sings after `index`: verse → chorus,
    /// chorus → the next verse. Falls back to the following section in book order.
    func expectedNext(after index: Int) -> Int? {
        Self.expectedNextIndex(kinds: kinds, after: index, lastVerse: lastVerseIndex)
    }

    /// The same expected order as `expectedNext(after:)`, for any displayed song.
    /// Pass the most recent verse index when known so a chorus predicts the next verse.
    public static func expectedNextIndex(in song: Song, after index: Int, lastVerse: Int? = nil) -> Int? {
        expectedNextIndex(kinds: song.sections.map { kind(of: $0.label) }, after: index, lastVerse: lastVerse)
    }

    /// Display label of the part expected after `index`, such as "Chorus" or "Verse 2".
    public static func expectedNextHeading(in song: Song, after index: Int, lastVerse: Int? = nil) -> String? {
        guard let next = expectedNextIndex(in: song, after: index, lastVerse: lastVerse) else { return nil }
        let section = song.sections[next]
        let heading = [section.label, section.version].compactMap { $0 }.joined(separator: " · ")
        return heading.isEmpty ? "Part \(next + 1)" : heading
    }

    private static func expectedNextIndex(kinds: [Kind], after index: Int, lastVerse: Int?) -> Int? {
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
            if let verse = nextVerse(in: kinds, after: index, lastVerse: lastVerse) { return verse }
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

    /// The verse after the one just sung (or after the chorus in book order when no
    /// verse is known), starting over at the first verse after the last one.
    private static func nextVerse(in kinds: [Kind], after index: Int, lastVerse: Int?) -> Int? {
        let verses = kinds.indices.filter { kinds[$0] == .verse }
        guard !verses.isEmpty else { return nil }
        if let lastVerse, let slot = verses.firstIndex(of: lastVerse) {
            let next = slot + 1
            return next < verses.count ? verses[next] : verses[0]
        }
        return verses.first(where: { $0 > index }) ?? verses[0]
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
