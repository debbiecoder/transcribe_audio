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
        let (left, right) = box.divided(atDistance: box.width / 2, from: .minXEdge)
        return [left, right].flatMap { column -> [Line] in
            guard let text = page.selection(for: column)?.attributedString else { return [] }
            return lines(in: text)
        }
    }

    private static func lines(in text: NSAttributedString) -> [Line] {
        let string = text.string as NSString
        var result: [Line] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byLines) { line, range, _, _ in
            guard let line, let start = line.firstIndex(where: { !$0.isWhitespace }) else { return }
            let offset = line[..<start].utf16.count
            let font = text.attribute(.font, at: range.location + offset, effectiveRange: nil) as? NSFont
            let name = font?.fontName ?? ""
            result.append(Line(
                text: line.trimmingCharacters(in: .whitespaces),
                isBold: name.contains("Bold"),
                isItalic: name.contains("Italic"),
                size: Double(font?.pointSize ?? 0)
            ))
        }
        return result
    }

    static func parse(_ lines: [Line]) -> [Song] {
        var songs: [Song] = []
        var title = "", number = 0, lyrics: [String] = [], inTitle = false
        func save() {
            guard !title.isEmpty else { return }
            // With no printed title, go by the first line.
            if !title.contains(where: \.isLetter), let first = lyrics.first { title += " " + first }
            songs.append(Song(title: title, lyrics: lyrics.joined(separator: "\n")))
        }
        for line in lines {
            let shouting = line.isBold && isAllCaps(line.text)
            let header = line.isBold ? line.text.firstMatch(of: #/^(\d{1,8})\.\s*(.*)$/#) : nil
            if let header, var found = Int(header.1) {
                let rest = String(header.2)
                // A page number can run into the song number: "124394." is page 124, song 394.
                if found > 9999, header.1.hasSuffix(String(number + 1)) { found = number + 1 }
                let isUntitled = rest.isEmpty || isChords(rest)
                // Verses are numbered too, so an untitled number must be the next song's.
                if isUntitled ? (found == number + 1 && found > 20) : shouting {
                    save()
                    (title, number, lyrics, inTitle) = (isUntitled ? "\(found)." : "\(found). \(rest)", found, [], true)
                    continue
                }
            }
            if inTitle, shouting, line.size >= 8.5, !isChords(line.text) {
                title += " " + line.text  // A title that wraps.
            } else if !title.isEmpty {
                inTitle = false
                if let words = lyric(from: line) { lyrics.append(words) }
            }
        }
        save()
        return songs
    }

    /// The sung words on a line, or nil if there are none.
    static func lyric(from line: Line) -> String? {
        if line.isItalic || isChords(line.text) || line.text.contains(#/©|CCLI|Rev\d{4}/#) { return nil }
        let text = line.text
            .replacing(#/^\d{1,2}\.\s*/#, with: "")
            .replacing(#/^(?i:chorus|verse|bridge|coro|estribillo|puente|ending|tag|intro)\s*\d*\s*:\s*/#, with: "")
            .replacing(#/\(?\b\d\s?[xX]\b\)?/#, with: "")
        let words = text.split(whereSeparator: \.isWhitespace).filter {
            // "A" is usually the word, not the chord.
            $0 == "A" || !isChord($0)
        }
        let result = words.joined(separator: " ")
        return result.contains(where: \.isLetter) ? result : nil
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
