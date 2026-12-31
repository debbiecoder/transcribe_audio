import AVFoundation

/// Captures the default input device, following it if the user switches microphones.
public final class Microphone: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let onFailure: @Sendable (Error) -> Void
    private let activity = SoundActivity()
    private var observer: NSObjectProtocol?

    public init(
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onFailure: @escaping @Sendable (Error) -> Void
    ) {
        self.onBuffer = onBuffer
        self.onFailure = onFailure
    }

    /// Call `start` and `stop` on the main thread.
    public func start() throws {
        try startEngine()
        activity.record()
        // The engine stops itself when the input device or its format changes.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, self.observer != nil else { return }
            do { try self.startEngine() } catch { self.onFailure(error) }
        }
    }

    public func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Marks the current moment as active, such as when the recognizer returns a word.
    public func recordActivity(at date: Date = .now) {
        activity.record(at: date)
    }

    /// True once sound was captured and then `timeout` passed with only silence.
    public func hasBeenSilent(for timeout: TimeInterval, at date: Date = .now) -> Bool {
        activity.hasBeenSilent(for: timeout, at: date)
    }

    /// Starts waiting for sound again after a silent spell has been handled.
    public func resetSilence() {
        activity.reset()
    }

    private func startEngine() throws {
        let node = engine.inputNode
        node.removeTap(onBus: 0)
        let format = node.outputFormat(forBus: 0)
        // installTap crashes on an empty format, which is what a missing mic reports.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw TranscriptionError.noMicrophone }
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { [onBuffer, activity] buffer, _ in
            activity.observe(buffer)
            onBuffer(buffer)
        }
        engine.prepare()
        try engine.start()
    }
}
