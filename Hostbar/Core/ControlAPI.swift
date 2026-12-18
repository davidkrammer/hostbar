import AppKit
import Foundation

/// Control endpoint for agents, the `hostbar` CLI and the iPhone app.
/// On 127.0.0.1 only, or on all interfaces when remote access is on.
///   GET  /health          → {"ok":true} (no token)
///   POST /mcp             → MCP (streamable HTTP, JSON responses)
///   GET  /icon/<id>.png   → the project's icon
///   GET  /path-icon.png?path=<path> → Finder icon of any file or app (for the iPhone's Add screen)
/// Everything except /health needs `Authorization: Bearer <token>`.
nonisolated enum ControlAPI {
    static func handle(_ request: HTTPRequest, token: String) async -> HTTPResponse {
        switch (request.method, request.rawPath) {
        case ("GET", "/health"):
            return .json(200, Data(#"{"ok":true,"app":"Hostbar"}"#.utf8))
        case ("GET", let path) where path.hasPrefix("/icon/"):
            guard authorized(request, token: token) else { return unauthorized }
            let id = String(path.dropFirst("/icon/".count).prefix { $0 != "." })
            let png = await MainActor.run { () -> Data? in
                guard let p = AppModel.shared.findProject(id) else { return nil }
                return ProjectIcons.png(for: p)
            }
            guard let png else { return .text(404, "No icon") }
            return HTTPResponse(status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "max-age=60")], body: png)
        case ("GET", "/path-icon.png"):
            guard authorized(request, token: token) else { return unauthorized }
            let path = URLComponents(string: "x:/?" + (request.query ?? ""))?.queryItems?.first { $0.name == "path" }?.value ?? ""
            guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return .text(404, "No such file") }
            let png = await MainActor.run { ProjectIcons.pngData(NSWorkspace.shared.icon(forFile: path), size: 96) }
            guard let png else { return .text(404, "No icon") }
            return HTTPResponse(status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "max-age=300")], body: png)
        case (_, "/mcp"):
            guard authorized(request, token: token) else { return unauthorized }
            guard request.method == "POST" else {
                return HTTPResponse(status: 405, headers: [("Allow", "POST")])
            }
            let body = request.body
            let reply = await MainActor.run { AgentAPI.handle(body) }
            guard let reply else { return HTTPResponse(status: 202) }
            return .json(200, reply)
        default:
            return .text(404, "Not found")
        }
    }

    private static let unauthorized = HTTPResponse.json(401, Data(#"{"error":"Missing or wrong token. See Hostbar › Settings."}"#.utf8))

    /// Constant-time token check.
    private static func authorized(_ request: HTTPRequest, token: String) -> Bool {
        let given = Array((request.headers["authorization"] ?? "").utf8)
        let expected = Array("Bearer \(token)".utf8)
        guard given.count == expected.count else { return false }
        return zip(given, expected).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// MCP JSON-RPC: initialize, tools/list, tools/call. The same tools back the CLI.
@MainActor
enum AgentAPI {
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    static let instructions = """
    Hostbar runs local projects on this Mac: websites (folders it serves itself), commands (dev servers, \
    Python servers, bots, workers, scripts) and Mac apps (.app), each switched on, off or on a weekly schedule. \
    A project runs from its path, so edit the files there; websites show changes on the next page load. \
    Modes: off, on, schedule (weekly windows). Use proxies to reach LAN devices or APIs without CORS issues, \
    e.g. {"prefix":"/device","target":"http://192.168.1.50"} makes /device/x fetch http://192.168.1.50/x. \
    Kind 'command' runs the project's own server (npm run dev, python3 server.py, …) with PORT set; \
    after changing its code, dev servers usually reload by themselves, otherwise call restart.
    """

    /// Returns nil for notifications (no reply needed).
    static func handle(_ body: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: body) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        if let batch = object as? [[String: Any]] {
            let replies = batch.compactMap { respond(to: $0) }
            return replies.isEmpty ? nil : encode(replies)
        }
        guard let message = object as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid request"]])
        }
        return respond(to: message).map { encode($0) }
    }

    private static func respond(to message: [String: Any]) -> [String: Any]? {
        guard let id = message["id"] else { return nil } // notification
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? [String: Any] ?? [:]
        func result(_ value: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": value] }
        func error(_ code: Int, _ text: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]]
        }
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            let version = supportedVersions.contains(requested) ? requested : supportedVersions[0]
            let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            return result([
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "hostbar", "title": "Hostbar", "version": appVersion],
                "instructions": instructions,
            ])
        case "ping":
            return result([String: Any]())
        case "tools/list":
            return result(["tools": AgentTools.definitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let output = try AgentTools.call(name, args)
                return result(["content": [["type": "text", "text": text(output)]], "isError": false])
            } catch {
                return result(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return error(-32601, "Method not found: \(method)")
        }
    }

    static func text(_ value: Any) -> String {
        if let s = value as? String { return s }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return "\(value)"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func encode(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
    }
}
