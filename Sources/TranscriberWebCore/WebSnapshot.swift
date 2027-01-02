import Foundation
import TranscriptionCore

public struct WebCandidateState: Codable, Sendable {
    public let id: Int
    public let title: String
    public let score: Double

    public init(id: Int, title: String, score: Double) {
        self.id = id
        self.title = title
        self.score = score
    }
}

public struct WebTrackState: Codable, Sendable {
    public let name: String
    public let chunks: [String]
    public let live: String

    public init(name: String, chunks: [String], live: String) {
        self.name = name
        self.chunks = chunks
        self.live = live
    }
}

/// The complete state sent to the browser UI over WebSocket. Shared by the standalone
/// web server and the native app's live mirror.
public struct WebSnapshot: Codable, Sendable {
    public let state: String
    public let errorMessage: String?
    public let songCount: Int
    public let isImporting: Bool
    public let isAutoMode: Bool
    public let selectedLanguage: Int
    public let currentSong: Song?
    public let currentSongIndex: Int?
    public let currentSectionIndex: Int?
    /// Label of the part normally sung after the current one, e.g. "Chorus".
    public let nextSection: String?
    public let candidates: [WebCandidateState]
    public let tracks: [WebTrackState]
    public let fullText: String
    public let isEmpty: Bool
    public let status: String?
    /// LAN address of the running web server, such as "192.168.1.20:8080".
    public let serverAddress: String?
    /// True when the page is watching the native Mac app rather than using its own mic.
    public let mirror: Bool

    public init(
        state: String,
        errorMessage: String?,
        songCount: Int,
        isImporting: Bool,
        isAutoMode: Bool,
        selectedLanguage: Int,
        currentSong: Song?,
        currentSongIndex: Int?,
        currentSectionIndex: Int?,
        nextSection: String?,
        candidates: [WebCandidateState],
        tracks: [WebTrackState],
        fullText: String,
        isEmpty: Bool,
        status: String?,
        serverAddress: String?,
        mirror: Bool
    ) {
        self.state = state
        self.errorMessage = errorMessage
        self.songCount = songCount
        self.isImporting = isImporting
        self.isAutoMode = isAutoMode
        self.selectedLanguage = selectedLanguage
        self.currentSong = currentSong
        self.currentSongIndex = currentSongIndex
        self.currentSectionIndex = currentSectionIndex
        self.nextSection = nextSection
        self.candidates = candidates
        self.tracks = tracks
        self.fullText = fullText
        self.isEmpty = isEmpty
        self.status = status
        self.serverAddress = serverAddress
        self.mirror = mirror
    }

    public func jsonString() -> String {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(self), let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}

/// What the HTTP/WebSocket server needs from whichever session is behind the browser.
@MainActor
public protocol WebSessionHandler: AnyObject {
    func snapshotJSON() -> String
    func handle(text: String)
    func receiveAudio(_ data: Data)
    func importSongs(data: Data) async -> Bool
}
