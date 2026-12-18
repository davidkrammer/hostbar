import Foundation
import Network

nonisolated struct HTTPRequest: Sendable {
    var method: String
    /// Raw request target, e.g. `/device/api?x=1` (not percent-decoded).
    var target: String
    var headers: [String: String]   // lowercased names
    var body: Data
    var remote: String

    var rawPath: String { String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "/") }
    var query: String? {
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.count > 1 ? String(parts[1]) : nil
    }
    var path: String { rawPath.removingPercentEncoding ?? rawPath }
}

nonisolated struct HTTPResponse: Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()

    static func text(_ status: Int, _ text: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: Data(text.utf8))
    }

    static func json(_ status: Int, _ data: Data) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "application/json")], body: data)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 301: "Moved Permanently"
        case 304: "Not Modified"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Payload Too Large"
        case 500: "Internal Server Error"
        case 502: "Bad Gateway"
        case 504: "Gateway Timeout"
        default: "Status"
        }
    }
}

nonisolated enum HTTPServerError: LocalizedError {
    case portInUse(Int)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .portInUse(let port): "Port \(port) is already in use"
        case .failed(let message): message
        }
    }
}

/// A small HTTP/1.1 server on Network.framework. One request per connection (`Connection: close`).
nonisolated final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    let port: Int
    private let listener: NWListener
    private let queue: DispatchQueue
    private let handler: Handler
    private let maxBody = 20 * 1024 * 1024

    init(port: Int, loopbackOnly: Bool, handler: @escaping Handler) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else {
            throw HTTPServerError.failed("Invalid port \(port)")
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if loopbackOnly {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
            listener = try NWListener(using: params)
        } else {
            listener = try NWListener(using: params, on: nwPort)
        }
        self.port = port
        self.handler = handler
        queue = DispatchQueue(label: "hostbar.http.\(port)", attributes: .concurrent)
    }

    /// Starts listening; returns once the socket is ready or throws (e.g. port in use).
    func start() async throws {
        let once = OnceFlag()
        let port = port
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.fire() { cont.resume() }
                case .failed(let error), .waiting(let error):
                    self?.listener.cancel()
                    if once.fire() {
                        if case .posix(let code) = error, code == .EADDRINUSE {
                            cont.resume(throwing: HTTPServerError.portInUse(port))
                        } else {
                            cont.resume(throwing: HTTPServerError.failed(error.localizedDescription))
                        }
                    }
                case .cancelled:
                    if once.fire() { cont.resume(throwing: HTTPServerError.failed("Cancelled")) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch Self.parse(buffer, remote: Self.describe(connection.endpoint), maxBody: self.maxBody) {
            case .complete(let request):
                let handler = self.handler
                Task {
                    let response = await handler(request)
                    self.send(response, for: request, on: connection)
                }
            case .incomplete:
                if isComplete || error != nil { connection.cancel(); return }
                if buffer.count > maxBody + 64 * 1024 {
                    self.send(.text(413, "Request too large"), for: nil, on: connection)
                    return
                }
                self.receive(on: connection, buffer: buffer)
            case .invalid:
                self.send(.text(400, "Bad request"), for: nil, on: connection)
            }
        }
    }

    private func send(_ response: HTTPResponse, for request: HTTPRequest?, on connection: NWConnection) {
        var head = "HTTP/1.1 \(response.status) \(HTTPResponse.reason(response.status))\r\n"
        var hasType = false
        for (name, value) in response.headers {
            if name.lowercased() == "content-type" { hasType = true }
            head += "\(name): \(value)\r\n"
        }
        if !hasType && !response.body.isEmpty { head += "Content-Type: application/octet-stream\r\n" }
        head += "Content-Length: \(response.body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(head.utf8)
        if request?.method != "HEAD" { data.append(response.body) }
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Parsing

    enum ParseResult { case complete(HTTPRequest), incomplete, invalid }

    static func parse(_ buffer: Data, remote: String, maxBody: Int) -> ParseResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: separator) else {
            return buffer.count > 64 * 1024 ? .invalid : .incomplete
        }
        guard let headText = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .isoLatin1) else { return .invalid }
        let lines = headText.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard length >= 0, length <= maxBody else { return .invalid }
        let bodyStart = headerEnd.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return .incomplete }
        let body = buffer[bodyStart..<(bodyStart + length)]
        return .complete(HTTPRequest(
            method: String(requestLine[0]).uppercased(),
            target: String(requestLine[1]),
            headers: headers,
            body: Data(body),
            remote: remote
        ))
    }

    static func describe(_ endpoint: NWEndpoint) -> String {
        if case .hostPort(let host, _) = endpoint {
            var text = "\(host)"
            if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
            return text.replacingOccurrences(of: "::ffff:", with: "")
        }
        return "\(endpoint)"
    }
}

/// Thread-safe "resume only once" guard for continuations.
nonisolated final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}
