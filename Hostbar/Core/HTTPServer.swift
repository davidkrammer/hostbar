import Foundation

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

/// A small HTTP/1.1 server on plain BSD sockets. One request per connection (`Connection: close`).
/// (Network.framework's NWListener doesn't accept connections that arrive over Tailscale's tunnel;
/// plain sockets do, like Node or Python servers.)
nonisolated final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    let port: Int
    private let loopbackOnly: Bool
    private let handler: Handler
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private let closed = DispatchSemaphore(value: 0)
    private let maxBody = 20 * 1024 * 1024

    init(port: Int, loopbackOnly: Bool, handler: @escaping Handler) throws {
        guard (1...65535).contains(port) else { throw HTTPServerError.failed("Invalid port \(port)") }
        self.port = port
        self.loopbackOnly = loopbackOnly
        self.handler = handler
        queue = DispatchQueue(label: "hostbar.http.\(port)", attributes: .concurrent)
    }

    /// Starts listening; throws if the port can't be used (e.g. already in use).
    func start() async throws {
        let fd = try Self.listenSocket(port: port, loopbackOnly: loopbackOnly)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending(fd) }
        let closed = closed
        source.setCancelHandler { close(fd); closed.signal() }
        lock.withLock { self.source = source }
        source.resume()
    }

    func stop() {
        let source = lock.withLock { () -> DispatchSourceRead? in
            let current = self.source
            self.source = nil
            return current
        }
        guard let source else { return }
        source.cancel()
        // Wait (briefly) until the listening socket is closed, so a restart can bind the port at once.
        _ = closed.wait(timeout: .now() + 1)
    }

    /// IPv6 socket that also takes IPv4 (all interfaces), or IPv4 loopback only.
    private static func listenSocket(port: Int, loopbackOnly: Bool) throws -> Int32 {
        let fd = socket(loopbackOnly ? AF_INET : AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HTTPServerError.failed(String(cString: strerror(errno))) }
        var on: Int32 = 1, off: Int32 = 0
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        let result: Int32
        if loopbackOnly {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(port).bigEndian)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            result = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        } else {
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = in_port_t(UInt16(port).bigEndian)
            addr.sin6_addr = in6addr_any
            result = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        }
        if result != 0 {
            let code = errno
            close(fd)
            throw code == EADDRINUSE ? HTTPServerError.portInUse(port) : HTTPServerError.failed(String(cString: strerror(code)))
        }
        guard listen(fd, 128) == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw HTTPServerError.failed(message)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    // MARK: Connections

    private func acceptPending(_ listenFD: Int32) {
        while true {
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let client = withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listenFD, $0, &length) }
            }
            guard client >= 0 else { return }   // EAGAIN: nothing left to accept
            let remote = Self.describe(&storage)
            queue.async { [weak self] in self?.serve(client, remote: remote) }
        }
    }

    /// Reads one request (blocking, with a timeout), answers it and closes the connection.
    private func serve(_ fd: Int32, remote: String) {
        // Accepted sockets inherit O_NONBLOCK from the listening socket; reads here block (with a timeout).
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            switch Self.parse(buffer, remote: remote, maxBody: maxBody) {
            case .complete(let request):
                let handler = handler
                Task {
                    let response = await handler(request)
                    Self.write(response, for: request, to: fd)
                    close(fd)
                }
                return
            case .invalid:
                Self.write(.text(400, "Bad request"), for: nil, to: fd)
                close(fd)
                return
            case .incomplete:
                if buffer.count > maxBody + 64 * 1024 {
                    Self.write(.text(413, "Request too large"), for: nil, to: fd)
                    close(fd)
                    return
                }
                let count = read(fd, &chunk, chunk.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { close(fd); return }   // closed, error or timeout
                buffer.append(chunk, count: count)
            }
        }
    }

    private static func write(_ response: HTTPResponse, for request: HTTPRequest?, to fd: Int32) {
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
        data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var left = raw.count
            while left > 0 {
                let sent = Darwin.write(fd, pointer, left)
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { return }
                pointer += sent
                left -= sent
            }
        }
    }

    /// Numeric address of the peer, without the IPv4-mapped prefix or a zone.
    static func describe(_ storage: inout sockaddr_storage) -> String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let length = socklen_t(storage.ss_len)
        let ok = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        } == 0
        guard ok else { return "?" }
        var text = String(cString: host)
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        return text.replacingOccurrences(of: "::ffff:", with: "")
    }

    // MARK: Parsing

    enum ParseResult { case complete(HTTPRequest), incomplete, invalid }

    static func parse(_ buffer: Data, remote: String, maxBody: Int) -> ParseResult {
        // Fail fast on anything that isn't HTTP, e.g. a TLS hello when Safari tries https:// on this port
        // first. Waiting for a header end that never comes would leave the browser loading forever.
        guard startsLikeHTTP(buffer) else { return .invalid }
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

    /// True while the bytes so far can still be the start of a request line: an uppercase method, then a space.
    static func startsLikeHTTP(_ buffer: Data) -> Bool {
        for (offset, byte) in buffer.prefix(17).enumerated() {
            if byte == UInt8(ascii: " ") { return offset > 0 }
            guard (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) else { return false }
        }
        return buffer.count < 17
    }
}
