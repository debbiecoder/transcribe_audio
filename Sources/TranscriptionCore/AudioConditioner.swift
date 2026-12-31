import AVFoundation

/// Light audio conditioning before speech recognition. Group singing can push peaks
/// past full scale; soft-limiting keeps that distortion from confusing the recognizer.
enum AudioConditioner {
    /// Samples below this level are left completely untouched.
    static let limiterThreshold: Float = 0.8

    /// Smoothly limits samples above the threshold in place, never exceeding full scale.
    static func limit(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let threshold = limiterThreshold
        let headroom = 1 - threshold
        guard headroom > 0 else { return }
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = channels[channel]
            for frame in 0..<Int(buffer.frameLength) {
                let value = samples[frame]
                let magnitude = abs(value)
                guard magnitude > threshold else { continue }
                let limited = threshold + headroom * tanh((magnitude - threshold) / headroom)
                samples[frame] = value < 0 ? -limited : limited
            }
        }
    }
}
