import CryptoKit
import Foundation
import Network

/// Minimal HTTP + WebSocket server: serves the app's web UI and keeps one browser
/// connected to the shared transcription session.
public final class WebServer: @unchecked Sendable {
    public let port: UInt16
    public var session: (any WebSessionHandler)?
    let queue = DispatchQueue(label: "TranscriberWeb.server")
    private var listener: NWListener?
    private var handlers: [UUID: HTTPConnection] = [:]
    private var clients: [UUID: WSClient] = [:]

    public init(port: UInt16) {
        self.port = port
    }

    public func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "TranscriberWeb", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid port"])
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: nwPort)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let handler = HTTPConnection(connection: connection, server: self)
            handler.start()
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                print("Transcriber web UI: http://localhost:\(self.port)")
            case .failed(let error):
                print("Server failed: \(error.localizedDescription)")
            default:
                break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func addHTTP(_ handler: HTTPConnection) {
        handlers[handler.id] = handler
    }

    func removeHTTP(_ id: UUID) {
        handlers.removeValue(forKey: id)
    }

    func addWebSocket(_ client: WSClient) {
        clients[client.id] = client
        client.onText = { [weak self] text in
            guard let self else { return }
            Task { @MainActor in self.session?.handle(text: text) }
        }
        client.onBinary = { [weak self] data in
            guard let self else { return }
            Task { @MainActor in self.session?.receiveAudio(data) }
        }
        Task { @MainActor [weak self] in
            guard let self, let json = self.session?.snapshotJSON() else { return }
            self.queue.async {
                if self.clients[client.id] != nil { client.sendText(json) }
            }
        }
    }

    func removeWebSocket(_ client: WSClient) {
        clients.removeValue(forKey: client.id)
    }

    public func broadcast(_ json: String) {
        queue.async { [weak self] in
            guard let self else { return }
            for client in self.clients.values { client.sendText(json) }
        }
    }

    func file(_ name: String, _ ext: String) -> Data? {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "web")
            ?? Bundle.module.url(forResource: name, withExtension: ext) else { return nil }
        return try? Data(contentsOf: url)
    }
}

final class HTTPConnection: @unchecked Sendable {
    let id = UUID()

    private struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let contentLength: Int
    }

    private let connection: NWConnection
    private let server: WebServer
    private var buffer = Data()
    private var pending: Request?
    private var handled = false

    init(connection: NWConnection, server: WebServer) {
        self.connection = connection
        self.server = server
    }

    func start() {
        server.addHTTP(self)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.receive()
            case .failed, .cancelled:
                self.handled = true
                self.server.removeHTTP(self.id)
            default:
                break
            }
        }
        connection.start(queue: server.queue)
    }

    private func release() {
        handled = true
        server.removeHTTP(id)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.handled else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                if self.process() { return }
            }
            if isComplete || error != nil {
                self.release()
                self.connection.cancel()
                return
            }
            self.receive()
        }
    }

    /// Returns true once the connection is answered or handed off to WebSocket.
    private func process() -> Bool {
        if pending == nil {
            guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) else { return false }
            let headerData = buffer.subdata(in: buffer.startIndex..<headerRange.lowerBound)
            guard let headerText = String(data: headerData, encoding: .utf8) else {
                sendHTTP(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad request".utf8))
                return true
            }
            let lines = headerText.components(separatedBy: "\r\n")
            let parts = (lines.first ?? "").split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else {
                sendHTTP(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad request".utf8))
                return true
            }
            let method = String(parts[0])
            let path = String(parts[1]).split(separator: "?").first.map(String.init) ?? "/"
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            buffer.removeSubrange(buffer.startIndex..<headerRange.upperBound)
            pending = Request(method: method, path: path, headers: headers, contentLength: length)
        }
        guard let request = pending, buffer.count >= request.contentLength else { return false }
        let body = Data(buffer.prefix(request.contentLength))
        let leftover = Data(buffer.dropFirst(request.contentLength))
        buffer.removeAll()
        pending = nil

        if request.headers["upgrade"]?.lowercased() == "websocket",
           let key = request.headers["sec-websocket-key"] {
            upgrade(toWebSocket: key, leftover: leftover)
            return true
        }
        route(request, body: body)
        return true
    }

    private func route(_ request: Request, body: Data) {
        if request.method == "GET" || request.method == "HEAD" {
            switch request.path {
            case "/", "/index.html":
                serve("index", "html", contentType: "text/html; charset=utf-8")
            case "/styles.css":
                serve("styles", "css", contentType: "text/css; charset=utf-8")
            case "/app.js":
                serve("app", "js", contentType: "text/javascript; charset=utf-8")
            default:
                sendHTTP(status: "404 Not Found", contentType: "text/plain", body: Data("Not found".utf8))
            }
            return
        }
        if request.method == "POST", request.path == "/api/import" {
            let server = self.server
            Task { @MainActor [weak self] in
                let ok = await server.session?.importSongs(data: body) ?? false
                let json = ok ? "{\"ok\":true}" : "{\"ok\":false}"
                self?.sendHTTP(status: "200 OK", contentType: "application/json", body: Data(json.utf8))
            }
            return
        }
        sendHTTP(status: "405 Method Not Allowed", contentType: "text/plain", body: Data("Method not allowed".utf8))
    }

    private func serve(_ name: String, _ ext: String, contentType: String) {
        guard let data = server.file(name, ext) else {
            sendHTTP(status: "404 Not Found", contentType: "text/plain", body: Data("Not found".utf8))
            return
        }
        sendHTTP(status: "200 OK", contentType: contentType, body: data)
    }

    private func upgrade(toWebSocket key: String, leftover: Data) {
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((key + magic).utf8))
        let accept = Data(digest).base64EncodedString()
        let response = [
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Accept: \(accept)",
            "", "",
        ].joined(separator: "\r\n")
        handled = true
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.server.queue.async { self.server.removeHTTP(self.id) }
            guard error == nil else {
                self.connection.cancel()
                return
            }
            let client = WSClient(connection: self.connection, server: self.server, initialData: leftover)
            self.server.queue.async { self.server.addWebSocket(client) }
            self.server.queue.async { client.start() }
        })
    }

    func sendHTTP(status: String, contentType: String, body: Data) {
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close",
            "", "",
        ].joined(separator: "\r\n")
        var response = Data(header.utf8)
        response.append(body)
        handled = true
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.connection.cancel()
            self.server.queue.async { self.server.removeHTTP(self.id) }
        })
    }
}

final class WSClient: @unchecked Sendable {
    let id = UUID()
    var onText: ((String) -> Void)?
    var onBinary: ((Data) -> Void)?

    private let connection: NWConnection
    private let server: WebServer
    private var buffer = Data()
    private var closed = false

    init(connection: NWConnection, server: WebServer, initialData: Data) {
        self.connection = connection
        self.server = server
        self.buffer = initialData
    }

    func start() {
        processFrames()
        if !closed { receive() }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processFrames()
            }
            if self.closed { return }
            if isComplete || error != nil {
                self.finish()
            } else {
                self.receive()
            }
        }
    }

    private func processFrames() {
        while !closed {
            let count = buffer.count
            guard count >= 2 else { return }
            let base = buffer.startIndex
            let first = buffer[base]
            let second = buffer[base + 1]
            let opcode = first & 0x0F
            let masked = (second & 0x80) != 0
            var length = Int(second & 0x7F)
            var offset = 2
            if length == 126 {
                guard count >= 4 else { return }
                length = (Int(buffer[base + 2]) << 8) | Int(buffer[base + 3])
                offset = 4
            } else if length == 127 {
                guard count >= 10 else { return }
                var value: UInt64 = 0
                for i in 0..<8 { value = (value << 8) | UInt64(buffer[base + 2 + i]) }
                length = Int(value)
                offset = 10
            }
            let maskOffset = offset
            let payloadOffset = offset + (masked ? 4 : 0)
            guard length >= 0, count >= payloadOffset + length else { return }
            var payload = buffer.subdata(in: (base + payloadOffset)..<(base + payloadOffset + length))
            if masked {
                var key = [UInt8](repeating: 0, count: 4)
                for i in 0..<4 { key[i] = buffer[base + maskOffset + i] }
                payload.withUnsafeMutableBytes { raw in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    for i in 0..<bytes.count { bytes[i] ^= key[i % 4] }
                }
            }
            let total = payloadOffset + length
            buffer.removeSubrange(base..<(base + total))
            switch opcode {
            case 0x1:
                if let text = String(data: payload, encoding: .utf8) { onText?(text) }
            case 0x2:
                onBinary?(payload)
            case 0x8:
                closeFromClient()
                return
            case 0x9:
                sendFrame(opcode: 0xA, payload: payload)
            default:
                break
            }
        }
    }

    func sendText(_ text: String) {
        guard !closed else { return }
        sendFrame(opcode: 0x1, payload: Data(text.utf8))
    }

    private func sendFrame(opcode: UInt8, payload: Data) {
        guard !closed else { return }
        var frame = Data([0x80 | opcode])
        let length = payload.count
        if length < 126 {
            frame.append(UInt8(length))
        } else if length <= 65_535 {
            frame.append(126)
            frame.append(UInt8((length >> 8) & 0xFF))
            frame.append(UInt8(length & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(length) >> UInt64(shift)) & 0xFF))
            }
        }
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }

    private func closeFromClient() {
        guard !closed else { return }
        sendFrame(opcode: 0x8, payload: Data())
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        server.removeWebSocket(self)
        connection.cancel()
    }
}
