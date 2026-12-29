import AVFoundation
import XCTest
@testable import TranscriptionCore

final class LiveSpanishTests: XCTestCase {
    /// Plays Spanish at live speed. The words must show up while it's still being spoken,
    /// because the song search runs on live text.
    func testSpanishTextArrivesWhileSpeaking() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-v", "Paulina", "-o", url.path, "Castillo fuerte es nuestro Dios, defensa y buen escudo. Con su poder nos librará en este trance agudo."]
        try say.run()
        say.waitUntilExit()

        let session = try await TranscriptionSession(locale: Locale(identifier: "es-US"), fastResults: true)
        let updates = session.updates
        let clock = ContinuousClock()
        let start = clock.now
        let reader = Task {
            var firstText: Duration?
            for try await update in updates where firstText == nil && !update.text.isEmpty {
                firstText = clock.now - start
            }
            return firstText
        }
        let file = try AVAudioFile(forReading: url)
        while file.framePosition < file.length, Double(file.framePosition) < 6 * file.processingFormat.sampleRate {
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
            try file.read(into: buffer)
            session.append(buffer)
            try await clock.sleep(until: start + .seconds(Double(file.framePosition) / file.processingFormat.sampleRate))
        }
        let spoken = clock.now - start
        try await session.finish()
        let result = try await reader.value
        let firstText = try XCTUnwrap(result)
        print("First Spanish text after \(firstText) of \(spoken)")
        XCTAssertLessThan(firstText, spoken - .seconds(1))
    }
}
