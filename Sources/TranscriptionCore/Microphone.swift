import AVFoundation

/// Captures the default input device, following it if the user switches microphones.
public final class Microphone: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let onFailure: @Sendable (Error) -> Void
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

    private func startEngine() throws {
        let node = engine.inputNode
        node.removeTap(onBus: 0)
        let format = node.outputFormat(forBus: 0)
        // installTap crashes on an empty format, which is what a missing mic reports.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw TranscriptionError.noMicrophone }
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { [onBuffer] buffer, _ in
            onBuffer(buffer)
        }
        engine.prepare()
        try engine.start()
    }
}
