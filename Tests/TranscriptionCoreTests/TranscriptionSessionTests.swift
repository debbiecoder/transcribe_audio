import AVFoundation
import XCTest
@testable import TranscriptionCore

final class TranscriptionSessionTests: XCTestCase {
    /// Speaks a sentence to a file with `say`, then feeds it through in mic-sized buffers.
    func testTranscribesSpokenSentence() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "The quick brown fox jumps over the lazy dog. Please bring seven apples to the kitchen."]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0)

        let session = try await TranscriptionSession(locale: Locale(identifier: "en-US"))
        let updates = session.updates
        let reader = Task {
            var text = "", liveCount = 0
            for try await update in updates {
                if update.isFinal { text += update.text } else { liveCount += 1 }
            }
            return (text, liveCount)
        }
        let file = try AVAudioFile(forReading: url)
        while file.framePosition < file.length {
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
            try file.read(into: buffer)
            session.append(buffer)
        }
        try await session.finish()

        let (text, liveCount) = try await reader.value
        print("Transcript: \(text) (\(liveCount) live updates)")
        XCTAssertTrue(text.lowercased().contains("brown fox"), text)
        XCTAssertTrue(text.lowercased().contains("kitchen"), text)
        XCTAssertGreaterThan(liveCount, 0)
    }
}
