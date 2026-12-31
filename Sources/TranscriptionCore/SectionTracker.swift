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

    public let songIndex: Int
    public private(set) var current: Int?
    private let sections: [Set<UInt64>]
    private let sectionsContaining: [UInt64: Int]

    public init(songIndex: Int, song: Song) {
        self.songIndex = songIndex
        sections = song.sections.map { SongMatcher.features(of: $0.lyrics) }
        if sections.count == 1 { current = 0 }  // Nothing to tell apart.
        sectionsContaining = sections.reduce(into: [:]) { counts, section in
            for feature in section { counts[feature, default: 0] += 1 }
        }
    }

    /// `heard` holds the latest words from each language's transcript.
    public mutating func update(heard: [String]) {
        guard let result = heard.map(scores(for:)).max(by: { ($0.scores.max() ?? 0) < ($1.scores.max() ?? 0) }),
              let best = result.scores.max(),
              result.evidence >= Self.minimumEvidence,
              best >= (current == nil ? Self.minimumFirstScore : Self.minimumScore) else { return }
        let scores = result.scores
        // Stay unless another section fits clearly better.
        if let current, scores[current] * Self.minimumLead >= best { return }
        // Of sections that fit equally well, songs usually move on to the next one.
        let tied = scores.indices.filter { scores[$0] >= best * 0.999 }
        current = tied.first { $0 > (current ?? -1) } ?? tied.first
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
