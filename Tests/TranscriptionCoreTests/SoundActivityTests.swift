import AVFoundation
import XCTest
@testable import TranscriptionCore

final class SoundActivityTests: XCTestCase {
    private func buffer(value: Float) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        buffer.frameLength = 1024
        let samples = buffer.floatChannelData![0]
        for frame in 0..<Int(buffer.frameLength) { samples[frame] = value }
        return buffer
    }

    func testOnlySilenceTimesOut() {
        let sound = SoundActivity(threshold: 0.01)
        let start = Date(timeIntervalSince1970: 1000)
        let loud = buffer(value: 0.5)
        let quiet = buffer(value: 0)

        // Nothing heard yet.
        XCTAssertFalse(sound.hasBeenSilent(for: 10, at: start.addingTimeInterval(100)))

        sound.observe(loud, at: start)
        XCTAssertFalse(sound.hasBeenSilent(for: 10, at: start.addingTimeInterval(9.9)))
        XCTAssertTrue(sound.hasBeenSilent(for: 10, at: start.addingTimeInterval(10)))

        // Background noise or music keeps the screen alive even without singing.
        sound.observe(quiet, at: start.addingTimeInterval(5))
        XCTAssertTrue(sound.hasBeenSilent(for: 10, at: start.addingTimeInterval(10)))
        sound.observe(loud, at: start.addingTimeInterval(12))
        XCTAssertFalse(sound.hasBeenSilent(for: 10, at: start.addingTimeInterval(15)))

        sound.reset()
        XCTAssertFalse(sound.hasBeenSilent(for: 10, at: start.addingTimeInterval(100)))
    }
}
