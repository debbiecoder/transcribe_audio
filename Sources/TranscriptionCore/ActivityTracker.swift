import Foundation

/// Measures how long it has been since words were last heard, so a long quiet spell can
/// clear the old song and start fresh on the next one.
public struct ActivityTracker: Sendable {
    public let timeout: TimeInterval
    private var lastActivity: Date?

    public init(timeout: TimeInterval) {
        self.timeout = timeout
    }

    /// Call whenever new words are heard.
    public mutating func record(at date: Date = .now) {
        lastActivity = date
    }

    /// True once something was heard and then `timeout` passed with nothing new.
    /// Before the first words it stays false, so an empty room doesn't trigger resets.
    public func hasTimedOut(at date: Date = .now) -> Bool {
        guard let lastActivity else { return false }
        return date.timeIntervalSince(lastActivity) >= timeout
    }

    /// Starts over, waiting for the next song.
    public mutating func reset() {
        lastActivity = nil
    }
}
