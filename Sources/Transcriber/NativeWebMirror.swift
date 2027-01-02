import Darwin
import Foundation
import TranscriberWebCore
import TranscriptionCore

/// Serves the browser UI directly from the native app so the page mirrors what is
/// happening on screen. Controls from the browser act on the same `TranscriberModel`.
@MainActor
final class NativeWebMirror: WebSessionHandler {
    private let model: TranscriberModel
    private let server: WebServer
    private var lastJSON = ""
    private var publishTask: Task<Void, Never>?

    static var configuredPort: UInt16 {
        let argument = CommandLine.arguments.dropFirst().first
        let value = argument ?? ProcessInfo.processInfo.environment["PORT"] ?? "8080"
        return UInt16(value) ?? 8080
    }

    init(model: TranscriberModel, port: UInt16? = nil) {
        self.model = model
        self.server = WebServer(port: port ?? Self.configuredPort)
    }

    /// LAN address other devices can use to reach the web UI.
    var address: String {
        "\(Self.localIPv4Address() ?? "127.0.0.1"):\(server.port)"
    }

    private static func localIPv4Address() -> String? {
        // Prefer the address of the interface used for the default route.
        let sock = socket(AF_INET, SOCK_DGRAM, 0)
        if sock >= 0 {
            defer { close(sock) }
            var target = sockaddr_in()
            target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            target.sin_family = sa_family_t(AF_INET)
            target.sin_port = in_port_t(80).bigEndian
            inet_pton(AF_INET, "8.8.8.8", &target.sin_addr)
            let connected = withUnsafePointer(to: &target) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if connected == 0 {
                var local = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let named = withUnsafeMutablePointer(to: &local) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        getsockname(sock, $0, &length)
                    }
                }
                if named == 0 {
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    inet_ntop(AF_INET, &local.sin_addr, &buffer, socklen_t(buffer.count))
                    let ip = String(cString: buffer)
                    if !ip.isEmpty, !ip.hasPrefix("127.") { return ip }
                }
            }
        }
        // Fallback: first active non-loopback IPv4 interface.
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var fallback: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if ip.hasPrefix("169.254.") { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            if name == "en0" { return ip }
            if fallback == nil { fallback = ip }
        }
        return fallback
    }

    func start() throws {
        server.session = self
        try server.start()
        publishTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.publishIfChanged()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func publishIfChanged() {
        let json = snapshotJSON()
        guard json != lastJSON else { return }
        lastJSON = json
        server.broadcast(json)
    }

    func snapshotJSON() -> String {
        let snapshot = WebSnapshot(
            state: stateName,
            errorMessage: model.errorMessage,
            songCount: model.songCount,
            isImporting: model.isImporting,
            isAutoMode: model.isAutoMode,
            selectedLanguage: model.selectedLanguage,
            currentSong: model.currentSong,
            currentSongIndex: model.currentSongIndex,
            currentSectionIndex: model.currentSectionIndex,
            nextSection: model.nextSectionHeading,
            candidates: model.candidates.map {
                WebCandidateState(id: $0.id, title: $0.title, score: $0.score)
            },
            tracks: model.tracks.map {
                WebTrackState(name: $0.name, chunks: $0.chunks.map(\.text), live: $0.live)
            },
            fullText: model.fullText,
            isEmpty: model.isEmpty,
            status: status,
            serverAddress: address,
            mirror: true
        )
        return snapshot.jsonString()
    }

    func handle(text: String) {
        guard let data = text.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = message["type"] as? String else { return }
        switch type {
        case "start":
            if model.state == .idle { model.toggle() }
        case "stop":
            if model.state == .recording { model.toggle() }
        case "clear":
            if model.state == .idle { model.clear() }
        case "auto":
            if let enabled = message["enabled"] as? Bool { model.setAutoMode(enabled) }
        case "selectSong":
            if let index = message["index"] as? Int { model.selectSong(at: index) }
        case "selectSection":
            if let index = message["index"] as? Int { model.selectSection(at: index) }
        case "language":
            if let index = message["index"] as? Int { model.selectLanguage(at: index) }
        default:
            break
        }
        publishIfChanged()
    }

    /// Audio captured by the browser is ignored: the native app owns the microphone.
    func receiveAudio(_ data: Data) {}

    func importSongs(data: Data) async -> Bool {
        guard model.state == .idle, !model.isImporting else { return false }
        let url = FileManager.default.temporaryDirectory
            .appending(path: "songbook-\(UUID().uuidString).pdf")
        do {
            try data.write(to: url)
        } catch {
            return false
        }
        defer { try? FileManager.default.removeItem(at: url) }
        await model.importSongs(from: url)
        publishIfChanged()
        return model.errorMessage == nil
    }

    private var stateName: String {
        switch model.state {
        case .idle: "idle"
        case .preparing: "preparing"
        case .downloading: "downloading"
        case .recording: "recording"
        case .stopping: "stopping"
        }
    }

    private var status: String? {
        if model.isImporting { return "Importing songs (about a minute)…" }
        return switch model.state {
        case .idle, .recording: nil
        case .preparing: "Getting ready…"
        case .downloading: "Downloading speech model (first time only)…"
        case .stopping: "Finishing…"
        }
    }
}
