import Foundation
import TranscriberWebCore
import TranscriptionCore

let arguments = CommandLine.arguments.dropFirst()
let portText = arguments.first ?? ProcessInfo.processInfo.environment["PORT"] ?? "8080"
guard let port = UInt16(portText) else {
    fputs("Usage: TranscriberWeb [port]\n", stderr)
    exit(2)
}

let server = WebServer(port: port)
Task { @MainActor in
    let session = WebSession { json in server.broadcast(json) }
    server.session = session
    do {
        try server.start()
    } catch {
        fputs("Could not start server: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
    await session.loadSongs()
}
RunLoop.main.run()
