import AVFoundation
import Speech

public enum TranscriptionError: LocalizedError {
    case unavailable
    case noAudioFormat
    case microphoneDenied
    case noMicrophone

    public var errorDescription: String? {
        switch self {
        case .unavailable: "On-device transcription isn't available on this Mac."
        case .noAudioFormat: "The speech model couldn't provide an audio format."
        case .microphoneDenied: "Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone."
        case .noMicrophone: "No microphone was found."
        }
    }
}

/// One continuous run of on-device speech recognition. Feed it audio with `append`,
/// read text from `updates`, and call `finish` to flush the last words.
public final class TranscriptionSession: @unchecked Sendable {
    public struct Update: Sendable {
        public let text: String
        /// Non-final text is a live guess that the next update replaces.
        public let isFinal: Bool
    }

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let converter: BufferConverter

    /// `fastResults` delivers live text sooner, at a small cost in accuracy. Spanish needs it:
    /// without it, that model holds its text back and releases it about every 12 seconds.
    public init(
        locale: Locale = .current,
        fastResults: Bool = false,
        onDownload: @Sendable () async -> Void = {}
    ) async throws {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.unavailable }
        var supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        if supported == nil {
            supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
        }
        guard let supported else { throw TranscriptionError.unavailable }

        transcriber = SpeechTranscriber(
            locale: supported,
            transcriptionOptions: [],
            reportingOptions: fastResults ? [.volatileResults, .fastResults] : [.volatileResults],
            attributeOptions: []
        )
        // The language model is a one-time system download.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            await onDownload()
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriptionError.noAudioFormat
        }
        converter = BufferConverter(outputFormat: format)
        analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        input = continuation
        try await analyzer.start(inputSequence: stream)
    }

    public var updates: AsyncThrowingStream<Update, Error> {
        let results = transcriber.results
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await result in results {
                        continuation.yield(Update(text: String(result.text.characters), isFinal: result.isFinal))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Must be called serially (the audio tap does this).
    public func append(_ buffer: AVAudioPCMBuffer) {
        if let converted = converter.convert(buffer) {
            input.yield(AnalyzerInput(buffer: converted))
        }
    }

    public func finish() async throws {
        input.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
    }

    public func cancel() async {
        input.finish()
        await analyzer.cancelAndFinishNow()
    }
}

/// Converts microphone audio to the format the speech model wants.
final class BufferConverter {
    private let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?

    init(outputFormat: AVAudioFormat) {
        self.outputFormat = outputFormat
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        // The input format changes if the user switches microphones.
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }

        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }

        var consumed = false
        let status = converter.convert(to: output, error: nil) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        AudioConditioner.limit(output)
        return output
    }
}
