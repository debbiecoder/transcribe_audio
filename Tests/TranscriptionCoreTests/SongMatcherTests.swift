import AVFoundation
import XCTest
@testable import TranscriptionCore

/// Public-domain hymns, hidden among thousands of made-up songs that share worship vocabulary.
enum Fixture {
    static let hymns = [
        Song(title: "Amazing Grace", lyrics: "Amazing grace how sweet the sound that saved a wretch like me. I once was lost but now am found, was blind but now I see. 'Twas grace that taught my heart to fear, and grace my fears relieved. How precious did that grace appear the hour I first believed."),
        Song(title: "Holy, Holy, Holy", lyrics: "Holy, holy, holy! Lord God Almighty! Early in the morning our song shall rise to thee. Holy, holy, holy, merciful and mighty! God in three persons, blessed Trinity!"),
        Song(title: "Castillo Fuerte", lyrics: "Castillo fuerte es nuestro Dios, defensa y buen escudo. Con su poder nos librará en este trance agudo. Con furia y con afán acósanos Satán."),
        Song(title: "Santo, Santo, Santo", lyrics: "¡Santo! ¡Santo! ¡Santo! Señor omnipotente, siempre el labio mío loores te dará. Santo, santo, santo, te adoro reverente, Dios en tres personas, bendita Trinidad."),
    ]

    static let matcher: SongMatcher = {
        var random = Seeded(state: 42)
        let vocabularies = [
            "lord god holy grace love heart sing praise forever king jesus name glory mercy light way come rise high life you me my your the and in of to is are we will all our heaven earth soul spirit fire rain river mountain cross blood saved free lost found blind see sweet sound morning song mighty precious hour fear",
            "señor dios santo gracia amor corazón cantar gloria siempre rey jesús nombre luz camino vida tu mi el la y en de es nuestro cielo tierra alma espíritu fuego lluvia río monte cruz sangre libre fuerte poder personas labio buen defensa",
        ].map { $0.split(separator: " ").map(String.init) }
        let fillers = (0..<3000).map { index in
            let words = vocabularies[index % 2]
            return Song(title: "Filler \(index)", lyrics: (0..<150).map { _ in words.randomElement(using: &random)! }.joined(separator: " "))
        }
        return SongMatcher(songs: hymns + fillers)
    }()

    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

final class SongMatcherTests: XCTestCase {
    private func detected(_ heard: String) -> String? {
        let matcher = Fixture.matcher
        let matches = matcher.matches(for: heard)
        print("\(heard.prefix(50)) ->", matches.prefix(3).map { "\(matcher.songs[$0.songIndex].title) \(String(format: "%.2f", $0.score))" })
        return SongDetector.clearLeader(matches, in: matcher).map { matcher.songs[$0].title }
    }

    func testMisheardWords() {
        XCTAssertEqual(detected("a maze in grace how sweet this hound that saved a wrench like me I once was lost"), "Amazing Grace")
        XCTAssertEqual(detected("castillo fuerte nuestros dios de fensa buen escuro con su poder nos libra"), "Castillo Fuerte")
        XCTAssertEqual(detected("santo santo santo senor omnipotente siempre labio mio"), "Santo, Santo, Santo")
    }

    func testUnrelatedSpeechIsNotASong() {
        XCTAssertNil(detected("good morning everyone please remember the parking lot will be closed on Tuesday and coffee is served downstairs after the service"))
        XCTAssertNil(detected("today we read about how the lord showed mercy and love to all of us and what that means in our life this week"))
        XCTAssertNil(detected("buenos días hermanos hoy vamos a hablar del amor de dios y de cómo vivir en familia durante esta semana"))
        XCTAssertNil(detected("holy lord"))
    }

    func testCrowdedSingingStillFindsSong() {
        let matcher = Fixture.matcher
        let cases = [
            ("amazing grace amazing grace hallelujah how sweet the sound hallelujah that saved a wretch like me hallelujah i once was lost lost but now am found hallelujah was blind but now i see", "Amazing Grace"),
            ("castillo fuerte castillo fuerte aleluya es nuestro dios hallelujah defensa y buen escudo aleluya con su poder nos librara en este trance agudo", "Castillo Fuerte"),
        ]
        for (heard, title) in cases {
            let matches = matcher.matches(for: heard)
            XCTAssertEqual(SongDetector.clearLeader(matches, in: matcher).map { matcher.songs[$0].title }, title, heard)
        }
    }

    func testClearLineSurvivesGarbledRestOfTranscript() {
        let matcher = Fixture.matcher
        let speech = "good morning everyone please remember the parking lot will be closed on Tuesday and coffee is served downstairs after the service"
        let heard = speech + " amazing grace how sweet the sound that saved a wretch like me"
        let matches = matcher.matches(for: heard)
        XCTAssertEqual(SongDetector.clearLeader(matches, in: matcher).map { matcher.songs[$0].title }, "Amazing Grace")
    }

    func testFortyPercentGuessIsChosenImmediately() {
        let matcher = Fixture.matcher
        // Shown as 40% in the app; chosen even though the next guess is close.
        let matches = [SongMatch(songIndex: 0, score: 0.40), SongMatch(songIndex: 1, score: 0.38)]
        XCTAssertEqual(SongDetector.clearLeader(matches, in: matcher), 0)
        var detector = SongDetector()
        detector.update(with: matches, in: matcher)
        XCTAssertEqual(detector.current, 0)
        // Just below 40% still needs the usual clear lead and second check.
        let below = [SongMatch(songIndex: 0, score: 0.39), SongMatch(songIndex: 1, score: 0.38)]
        XCTAssertNil(SongDetector.clearLeader(below, in: matcher))
    }

    func testDetectorAcceptsLowerScoreWithStrongLead() {
        let matcher = Fixture.matcher
        let matches = [SongMatch(songIndex: 0, score: 0.13), SongMatch(songIndex: 1, score: 0.03)]
        XCTAssertEqual(SongDetector.clearLeader(matches, in: matcher), 0)
        // A weak match that isn't far ahead of a rival still waits.
        let close = [SongMatch(songIndex: 0, score: 0.13), SongMatch(songIndex: 1, score: 0.08)]
        XCTAssertNil(SongDetector.clearLeader(close, in: matcher))
    }

    func testVersionsOfOneSongDoNotBlockEachOther() {
        let hymn = Fixture.hymns[0]
        let matcher = SongMatcher(songs: Fixture.hymns + [Song(title: "Amazing Grace (Alt)", lyrics: hymn.lyrics + " Praise God, praise God.")])
        XCTAssertNotNil(SongDetector.clearLeader(matcher.matches(for: "amazing grace how sweet the sound that saved a wretch like me I once was lost but now am found"), in: matcher))
    }

    func testDetectorConfirmsSwitchesAndForgets() {
        let matcher = Fixture.matcher
        var detector = SongDetector()
        // Below 40%, so these go through the usual clear-lead, two-check confirmation.
        let first = [SongMatch(songIndex: 0, score: 0.25), SongMatch(songIndex: 1, score: 0.05)]
        let second = [SongMatch(songIndex: 2, score: 0.25), SongMatch(songIndex: 1, score: 0.05)]
        detector.update(with: first, in: matcher)
        XCTAssertNil(detector.current)
        detector.update(with: first, in: matcher)
        XCTAssertEqual(detector.current, 0)
        detector.update(with: second, in: matcher)
        XCTAssertEqual(detector.current, 0)
        detector.update(with: second, in: matcher)
        XCTAssertEqual(detector.current, 2)
        for _ in 0..<SongDetector.checksToForget { detector.update(with: [], in: matcher) }
        XCTAssertNil(detector.current)
    }
}

final class BilingualTests: XCTestCase {
    /// Spanish speech goes to both languages at once, as in the app, and finds the right hymn.
    func testSpanishAudioFindsSong() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        // Paulina only speaks Spanish; names like "Eddy" exist in several languages.
        say.arguments = ["-v", "Paulina", "-o", url.path, "Castillo fuerte es nuestro Dios, defensa y buen escudo. Con su poder nos librará en este trance agudo."]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0)

        var sessions: [TranscriptionSession] = []
        for id in ["en-US", "es-US"] { sessions.append(try await TranscriptionSession(locale: Locale(identifier: id), fastResults: id == "es-US")) }
        let readers = sessions.map { session in
            let updates = session.updates
            return Task {
                var text = ""
                for try await update in updates where update.isFinal { text += update.text }
                return text
            }
        }
        let file = try AVAudioFile(forReading: url)
        while file.framePosition < file.length {
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
            try file.read(into: buffer)
            sessions.forEach { $0.append(buffer) }
        }
        for session in sessions { try await session.finish() }
        let english = try await readers[0].value, spanish = try await readers[1].value
        print("English heard: \(english)\nSpanish heard: \(spanish)")
        let matcher = Fixture.matcher
        let best = [english, spanish].flatMap { matcher.matches(for: $0) }.sorted { $0.score > $1.score }
        XCTAssertEqual(SongDetector.clearLeader(best, in: matcher).map { matcher.songs[$0].title }, "Castillo Fuerte")
    }
}
