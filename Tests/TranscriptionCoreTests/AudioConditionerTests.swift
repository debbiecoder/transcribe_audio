import AVFoundation
import XCTest
@testable import TranscriptionCore

final class AudioConditionerTests: XCTestCase {
    private func buffer(_ values: [Float]) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(values.count))!
        buffer.frameLength = AVAudioFrameCount(values.count)
        let samples = buffer.floatChannelData![0]
        for (index, value) in values.enumerated() { samples[index] = value }
        return buffer
    }

    func testLimitsOnlyLoudPeaks() {
        let buffer = buffer([0, 0.5, -0.7, 1, -1, 2, -3])
        AudioConditioner.limit(buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 7))
        XCTAssertEqual(samples[0], 0)
        XCTAssertEqual(samples[1], 0.5, accuracy: 0.0001)
        XCTAssertEqual(samples[2], -0.7, accuracy: 0.0001)
        XCTAssertGreaterThan(samples[3], 0.95)
        XCTAssertLessThan(samples[4], -0.95)
        XCTAssertLessThan(samples[5], 1)
        XCTAssertGreaterThan(samples[5], 0.95)
        XCTAssertGreaterThanOrEqual(samples[6], -1)
        XCTAssertLessThan(samples[6], -0.95)
    }
}
