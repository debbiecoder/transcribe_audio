import Foundation

/// The imported songs, stored as JSON in Application Support.
public enum SongLibrary {
    public static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "Transcriber/songs.json")
    }

    /// Returns no songs if nothing has been imported yet.
    public static func load(from url: URL = fileURL) throws -> [Song] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Song].self, from: Data(contentsOf: url))
    }

    public static func save(_ songs: [Song], to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(songs).write(to: url, options: .atomic)
    }
}
