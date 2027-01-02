import AppKit
import PDFKit

public enum ImportError: LocalizedError {
    case unreadable
    case noSongs

    public var errorDescription: String? {
        switch self {
        case .unreadable: "That PDF couldn't be opened."
        case .noSongs: "No songs were found. Titles need to look like “12. SONG TITLE”."
        }
    }
}

/// Reads a two-column chord songbook whose titles are bold capitals with a number:
/// "12. I WILL ENTER HIS GATES". Chords, credits and section labels are left out.
public enum SongbookImporter {
    struct Line {
        let text: String
        let isBold: Bool
        let isItalic: Bool
        let size: Double
    }

    public static func songs(from url: URL) throws -> [Song] {
        guard let document = PDFDocument(url: url), !document.isLocked else { throw ImportError.unreadable }
        let songs = parse(allLines(in: document))
        guard !songs.isEmpty else { throw ImportError.noSongs }
        return songs
    }

    static func allLines(in document: PDFDocument) -> [Line] {
        (0..<document.pageCount).flatMap { index in
            autoreleasepool { document.page(at: index).map(lines(on:)) ?? [] }
        }
    }

    static func lines(on page: PDFPage) -> [Line] {
        let box = page.bounds(for: .cropBox)
        let half = box.midX
        // Read each column from top to bottom by position: the PDF's text stream
        // can list a later song's title before the lines continuing the previous
        // song at the top of the next column.
        var rows: [(column: Int, y: CGFloat, x: CGFloat, maxX: CGFloat, text: NSAttributedString)] = []
        for selection in page.selection(for: box)?.selectionsByLine() ?? [] {
            guard let text = selection.attributedString else { continue }
            let bounds = selection.bounds(for: page)
            rows.append((
                column: bounds.midX < half ? 0 : 1,
                y: bounds.midY,
                x: bounds.minX,
                maxX: bounds.maxX,
                text: text
            ))
        }
        rows.sort { a, b in
            if a.column != b.column { return a.column < b.column }
            if a.y != b.y { return a.y > b.y }
            return a.x < b.x
        }
        var result: [Line] = []
        var index = 0
        while index < rows.count {
            let column = rows[index].column
            let y = rows[index].y
            var row = [rows[index]]
            var next = index + 1
            while next < rows.count, rows[next].column == column, abs(rows[next].y - y) <= 2 {
                row.append(rows[next])
                next += 1
            }
            // Pieces close together on the same baseline are one lyric line (PDFKit
            // sometimes splits them at gaps), while distant things like a "2x" repeat
            // mark stay on their own line to be filtered out.
            var cluster: [NSAttributedString] = []
            var clusterEnd: CGFloat = -.greatestFiniteMagnitude
            var clusterIsRepeatMark = false
            func flushCluster() {
                guard !cluster.isEmpty else { return }
                let combined = NSMutableAttributedString()
                var previous: NSAttributedString?
                for text in cluster {
                    if let previous {
                        let left = String(previous.string.suffix(1))
                        let right = String(text.string.prefix(1))
                        if let l = left.first, let r = right.first,
                           !l.isWhitespace, !r.isWhitespace,
                           !"“\"'‘([{".contains(l), !".,;:!?)]}”’'".contains(r) {
                            combined.append(NSAttributedString(string: " "))
                        }
                    }
                    combined.append(text)
                    previous = text
                }
                result.append(contentsOf: lines(in: combined))
            }
            for item in row.sorted(by: { $0.x < $1.x }) {
                let trimmed = item.text.string.trimmingCharacters(in: .whitespacesAndNewlines)
                let isRepeatMark = trimmed.wholeMatch(of: #/\d+\s?[xX]/#) != nil
                if cluster.isEmpty {
                    cluster = [item.text]
                    clusterEnd = item.maxX
                    clusterIsRepeatMark = isRepeatMark
                } else if isRepeatMark || clusterIsRepeatMark || item.x - clusterEnd > 20 {
                    flushCluster()
                    cluster = [item.text]
                    clusterEnd = item.maxX
                    clusterIsRepeatMark = isRepeatMark
                } else {
                    cluster.append(item.text)
                    clusterEnd = max(clusterEnd, item.maxX)
                }
            }
            flushCluster()
            index = next
        }
        return result
    }

    static func lines(in text: NSAttributedString) -> [Line] {
        let string = text.string as NSString
        var result: [Line] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byLines) { line, range, _, _ in
            guard line != nil else { return }
            // Chord symbols, repeat directions and credits are in a smaller font and sit
            // above or beside the lyrics on the same extracted line. Drop those runs so
            // chords like "A" aren't mistaken for sung words.
            var kept = ""
            var firstFont: NSFont?
            text.enumerateAttributes(in: range) { attributes, runRange, _ in
                let font = attributes[.font] as? NSFont
                if let font, isSmallAnnotation(font) { return }
                let piece = string.substring(with: runRange)
                kept += piece
                if firstFont == nil, piece.contains(where: { !$0.isWhitespace }) {
                    firstFont = font
                }
            }
            let trimmed = kept.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            let name = firstFont?.fontName ?? ""
            result.append(Line(
                text: trimmed,
                isBold: name.contains("Bold"),
                isItalic: name.contains("Italic"),
                size: Double(firstFont?.pointSize ?? 0)
            ))
        }
        return result
    }

    private static func isSmallAnnotation(_ font: NSFont) -> Bool {
        font.pointSize > 0 && font.pointSize < 9
    }

    static func parse(_ lines: [Line]) -> [Song] {
        var songs: [Song] = []
        var title = "", number = 0, inTitle = false
        var sections: [Song.Section] = [], label: String?, version: String?, lyrics: [String] = []
        var strayNumber: Int?  // A song number seen beside the chords instead of its title.
        var unnumberedTitle: String?  // Starts a second version, or belongs to a stray number.

        func endSection() {
            if !lyrics.isEmpty {
                sections.append(.init(label: label, version: version, lyrics: lyrics.joined(separator: "\n")))
            }
            (label, lyrics) = (nil, [])
        }
        func endSong() {
            endSection()
            if !title.isEmpty { songs.append(Song(title: title, sections: named(sections))) }
        }
        func begin(_ newNumber: Int, _ name: String) {
            endSong()
            title = "\(newNumber). \(name)".trimmingCharacters(in: .whitespaces)
            (number, sections, version) = (newNumber, [], nil)
            (inTitle, strayNumber, unnumberedTitle) = (true, nil, nil)
        }

        for line in lines {
            let isTitleLike = line.isBold && line.size >= 8.5 && isAllCaps(line.text)
                && !isChords(line.text) && sectionStart(line) == nil

            if let header = line.text.firstMatch(of: #/^(\d{1,8})\.\s*(.*)$/#), var found = Int(header.1) {
                let name = String(header.2)
                // A page number can run into the song number: "124394." is page 124, song 394.
                let isGlued = found > 9999 && header.1.hasSuffix(String(number + 1))
                if isGlued { found = number + 1 }
                if name.isEmpty || isChords(name) {
                    // Verses are numbered too, so a bare number only counts if it's the next song's.
                    if line.isBold, found == number + 1, found > 20 {
                        if let name = unnumberedTitle {
                            begin(found, name)
                            inTitle = false
                        } else {
                            // The title may follow on another line (or later in the PDF's
                            // reading order), so wait for it instead of naming it "73.".
                            strayNumber = found
                        }
                        continue
                    }
                } else if (line.isBold || isGlued) && isAllCaps(name) {
                    begin(found, name)
                    continue
                }
            }
            if isTitleLike, inTitle {
                title += " " + line.text  // A title that wraps.
            } else if isTitleLike, let strayNumber {
                begin(strayNumber, line.text)
            } else if isTitleLike, sections.isEmpty, lyrics.isEmpty, !title.isEmpty {
                title += " " + line.text  // A wrapped title split up by chords or credits.
            } else if isTitleLike, !title.isEmpty {
                unnumberedTitle = [unnumberedTitle, line.text].compactMap { $0 }.joined(separator: " ")
            } else if !title.isEmpty {
                inTitle = false
                let start = sectionStart(line)
                let words = lyric(from: line, text: start?.rest ?? line.text)
                if words != nil || start != nil, let newVersion = unnumberedTitle {
                    endSection()
                    (version, unnumberedTitle) = (newVersion, nil)
                }
                if let start {
                    endSection()
                    label = start.label
                }
                if let words { lyrics.append(words) }
            }
        }
        endSong()
        return songs
    }

    /// A song with no labels is all "Verse 1". An unlabeled part beside a labeled one is a "Verse".
    private static func named(_ sections: [Song.Section]) -> [Song.Section] {
        sections.map { section in
            let hasLabels = sections.contains { $0.version == section.version && $0.label != nil }
            guard section.label == nil else { return section }
            return .init(label: hasLabels ? "Verse" : "Verse 1", version: section.version, lyrics: section.lyrics)
        }
    }

    /// Recognizes "2. Second verse...", "Chorus:", "(Ending: Amen)", "Coro", "Last Chorus:".
    static func sectionStart(_ line: Line) -> (label: String, rest: String)? {
        if line.isItalic { return nil }
        if line.isBold, let verse = line.text.wholeMatch(of: #/(\d{1,2})\.\s*(.*)/#) {
            return ("Verse \(verse.1)", String(verse.2))
        }
        guard let match = line.text.wholeMatch(of: #/(?i)[(\[]?(last |final |ending |spanish |\d(?:st|nd|rd) )?(pre-?\s?chorus|precoro|chorus|coro|estribillo|bridge|puente|ending|final|tag|intro)\s*#?(\d+)?\s*(?:([:)\]]+)(.*))?/#),
              line.isBold || match.4 != nil else { return nil }
        let name = switch match.2.lowercased().filter(\.isLetter) {
        case "prechorus", "precoro": "Pre-Chorus"
        case "chorus", "coro", "estribillo": "Chorus"
        case "bridge", "puente": "Bridge"
        case "tag": "Tag"
        case "intro": "Intro"
        default: "Ending"
        }
        var rest = String(match.5 ?? "")
        if rest.hasSuffix(")"), !rest.contains("(") { rest.removeLast() }  // "(Ending: Amen)"
        let prefix = match.1?.lowercased() ?? ""
        let isLast = prefix.hasPrefix("last") || prefix.hasPrefix("final") || prefix.hasPrefix("ending")
        let number = match.3 ?? (prefix.first?.isNumber == true ? prefix.prefix(1) : nil)
        return ((isLast ? "Last " : "") + name + (number.map { " \($0)" } ?? ""), rest)
    }

    /// The sung words on a line, or nil if there are none.
    static func lyric(from line: Line, text: String) -> String? {
        if line.isItalic || isChords(text) || line.text.contains(#/©|CCLI|Rev\d{4}/#) { return nil }
        let text = text.replacing(#/\(?\b\d\s?[xX]\b\)?/#, with: "")
        let words = text.split(whereSeparator: \.isWhitespace).filter {
            // "A" is usually the word, not the chord.
            $0 == "A" || !isChord($0)
        }
        let result = words.joined(separator: " ")
        // A stray one-letter glyph is noise from the PDF, not a sung line.
        return result.filter(\.isLetter).count > 1 ? result : nil
    }

    static func isAllCaps(_ text: String) -> Bool {
        let letters = text.filter(\.isLetter)
        return letters.count >= 2 && Double(letters.filter(\.isUppercase).count) / Double(letters.count) > 0.85
    }

    static func isChords(_ text: String) -> Bool {
        let parts = text.replacing(#/\(?Key of [A-G][#b♭♯]?m?\)?/#, with: "")
            .split { $0.isWhitespace || "-–—()|,".contains($0) }
        return parts.allSatisfy(isChord)
    }

    private static func isChord(_ token: Substring) -> Bool {
        token.split { "-–—()".contains($0) }.allSatisfy {
            $0.wholeMatch(of: #/[A-G][#b♭♯]?(?:maj|ma|min|m|M|sus|dim|aug|add|\d|[#b+°])*(?:\/[A-G][#b♭♯]?)?/#) != nil
        } && token.contains(where: \.isLetter)
    }
}
