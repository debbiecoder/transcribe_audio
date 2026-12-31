import AVFoundation

/// Watches microphone buffers and remembers the last moment sound was heard, so the app
/// can tell real silence from merely quiet singing in a room with background noise.
/// Safe to observe from the audio tap and read from the main thread.
public final class SoundActivity: @unchecked Sendable {
    /// Audio quieter than this (RMS, about -54 dBFS) counts as silence. Soft singing
    /// and quiet music are still well above it.
    public static let defaultThreshold: Float = 0.002

    private let threshold: Float
    private let lock = NSLock()
    private var lastSound: Date?

    public init(threshold: Float = defaultThreshold) {
        self.threshold = threshold
    }

    /// Call with each captured buffer.
    public func observe(_ buffer: AVAudioPCMBuffer, at date: Date = .now) {
        guard Self.rms(of: buffer) >= threshold else { return }
        record(at: date)
    }

    /// Marks `date` as a moment with sound, such as the start of recording.
    public func record(at date: Date = .now) {
        lock.lock()
        lastSound = date
        lock.unlock()
    }

    /// True once sound was heard and then `timeout` passed with only silence.
    public func hasBeenSilent(for timeout: TimeInterval, at date: Date = .now) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let lastSound else { return false }
        return date.timeIntervalSince(lastSound) >= timeout
    }

    /// Starts over, waiting for the next sound.
    public func reset() {
        lock.lock()
        lastSound = nil
        lock.unlock()
    }

    static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return 0 }

        var sum = 0.0
        if let channels = buffer.floatChannelData {
            for channel in 0..<channelCount {
                let samples = channels[channel]
                for frame in 0..<frameCount {
                    let value = Double(samples[frame])
                    sum += value * value
                }
            }
        } else if let channels = buffer.int16ChannelData {
            let scale = 1.0 / Double(Int16.max)
            for channel in 0..<channelCount {
                let samples = channels[channel]
                for frame in 0..<frameCount {
                    let value = Double(samples[frame]) * scale
                    sum += value * value
                }
            }
        } else if let channels = buffer.int32ChannelData {
            let scale = 1.0 / Double(Int32.max)
            for channel in 0..<channelCount {
                let samples = channels[channel]
                for frame in 0..<frameCount {
                    let value = Double(samples[frame]) * scale
                    sum += value * value
                }
            }
        } else {
            return 0
        }
        return Float(sqrt(sum / Double(frameCount * channelCount)))
    }
}
