import Foundation

/// Serves a project folder: proxy routes first, then static files.
/// Files are read on every request and sent with `Cache-Control: no-store`,
/// so edits (by you or an agent) show up on the next reload.
nonisolated struct SiteHandler: Sendable {
    let root: URL
    let proxies: [ProxyRule]
    let spaFallback: Bool
    let log: @Sendable (String) -> Void

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        let started = Date()
        let response: HTTPResponse
        if let rule = Self.matchingRule(for: request.rawPath, in: proxies) {
            response = await proxy(request, rule: rule)
        } else if request.method == "GET" || request.method == "HEAD" {
            response = serveFile(request)
        } else {
            response = .text(405, "Method not allowed")
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        log("\(request.method) \(request.target) → \(response.status) \(ms) ms · \(request.remote)")
        return response
    }

    // MARK: Proxy

    static func matchingRule(for rawPath: String, in rules: [ProxyRule]) -> ProxyRule? {
        rules
            .filter { rule in
                let prefix = rule.normalizedPrefix
                return prefix != "/" && (rawPath == prefix || rawPath.hasPrefix(prefix + "/"))
            }
            .max { $0.normalizedPrefix.count < $1.normalizedPrefix.count }
    }

    static func proxyURL(for target: String, rule: ProxyRule) -> URL? {
        let rest = String(target.dropFirst(rule.normalizedPrefix.count))
        let suffix = rest.isEmpty ? "/" : rest
        return URL(string: rule.normalizedTarget + suffix)
    }

    private func proxy(_ request: HTTPRequest, rule: ProxyRule) async -> HTTPResponse {
        guard let url = Self.proxyURL(for: request.target, rule: rule) else {
            return .text(502, "Bad proxy target \(rule.target)")
        }
        var upstream = URLRequest(url: url)
        upstream.httpMethod = request.method
        let skip: Set<String> = ["host", "connection", "content-length", "accept-encoding", "origin", "referer"]
        for (name, value) in request.headers where !skip.contains(name) {
            upstream.setValue(value, forHTTPHeaderField: name)
        }
        if !request.body.isEmpty { upstream.httpBody = request.body }
        do {
            let (data, response) = try await Self.session.data(for: upstream)
            guard let http = response as? HTTPURLResponse else { return .text(502, "No HTTP response") }
            let drop: Set<String> = ["content-length", "content-encoding", "transfer-encoding", "connection", "keep-alive"]
            var headers: [(String, String)] = []
            for (key, value) in http.allHeaderFields {
                guard let name = key as? String, let value = value as? String, !drop.contains(name.lowercased()) else { continue }
                headers.append((name, value))
            }
            headers.append(("Cache-Control", "no-store"))
            return HTTPResponse(status: http.statusCode, headers: headers, body: data)
        } catch let error as URLError where error.code == .timedOut {
            return .text(504, "Proxy timeout: \(url.absoluteString)")
        } catch {
            return .text(502, "Proxy error: \(error.localizedDescription)")
        }
    }

    // MARK: Files

    /// Resolves a request path inside `root`; nil if it would leave the folder.
    static func resolve(path: String, in root: URL) -> URL? {
        let rootPath = root.standardizedFileURL.path
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if relative.split(separator: "/").contains(where: { $0 == ".." }) { return nil }
        let url = root.appendingPathComponent(relative).standardizedFileURL
        guard url.path == rootPath || url.path.hasPrefix(rootPath + "/") else { return nil }
        return url
    }

    private func serveFile(_ request: HTTPRequest) -> HTTPResponse {
        let path = request.path
        guard var url = Self.resolve(path: path, in: root) else { return .text(403, "Forbidden") }
        // Never serve hidden files such as .env or .git.
        if url.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count).contains(where: { $0.hasPrefix(".") }) {
            return .text(404, "Not found")
        }
        var isDir: ObjCBool = false
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            if !request.rawPath.hasSuffix("/") {
                let location = request.rawPath + "/" + (request.query.map { "?" + $0 } ?? "")
                return HTTPResponse(status: 301, headers: [("Location", location)])
            }
            url = url.appendingPathComponent("index.html")
        }
        if !fm.fileExists(atPath: url.path) {
            if spaFallback && url.pathExtension.isEmpty {
                url = root.appendingPathComponent("index.html")
            }
            guard fm.fileExists(atPath: url.path) else {
                return HTTPResponse(status: 404, headers: [("Content-Type", "text/html; charset=utf-8")],
                                    body: Data("<!doctype html><title>Not found</title><p>Not found: \(Self.escape(path))</p>".utf8))
            }
        }
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return HTTPResponse(status: 200, headers: [
                ("Content-Type", Self.mimeType(for: url.pathExtension)),
                ("Cache-Control", "no-store"),
            ], body: data)
        } catch {
            return .text(500, "Could not read \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "json", "map": "application/json"
        case "webmanifest": "application/manifest+json"
        case "txt", "md": "text/plain; charset=utf-8"
        case "xml": "application/xml"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "avif": "image/avif"
        case "ico": "image/x-icon"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        case "mp4": "video/mp4"
        case "webm": "video/webm"
        case "mp3": "audio/mpeg"
        case "wav": "audio/wav"
        case "pdf": "application/pdf"
        case "wasm": "application/wasm"
        default: "application/octet-stream"
        }
    }
}
