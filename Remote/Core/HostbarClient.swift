import Foundation

/// A project as the Mac's `list_projects` tool describes it.
nonisolated struct RemoteProject: Decodable, Identifiable, Hashable, Sendable {
    struct Window: Codable, Hashable, Sendable {
        var days: [String]
        var start: String
        var end: String
    }

    var id: String
    var name: String
    var path: String
    var kind: String
    var port: Int
    var mode: String
    var state: String
    var usesSchedule: Bool?
    var schedule: [Window]?
    var command: String?
    var error: String?
    var uptimeSeconds: Int?
    /// Addresses on the Mac: localhost, LAN IPs, the .local name, Tailscale.
    var urls: [String]?

    enum CodingKeys: String, CodingKey {
        case id, name, path, kind, port, mode, state, schedule, command, error, urls
        case usesSchedule = "uses_schedule"
        case uptimeSeconds = "uptime_seconds"
    }

    var isOn: Bool { mode != "off" }
    var isApp: Bool { kind == "app" }
    var hasPort: Bool { !isApp && port > 0 }
    var prefersSchedule: Bool { usesSchedule ?? (mode == "schedule") }
    var windows: [Window] { schedule ?? [] }

    var kindTitle: String {
        switch kind {
        case "site": "Website"
        case "app": "Mac app"
        default: "Command"
        }
    }

    var statusText: String {
        switch state {
        case "running": isApp && !isOn ? "Running (opened by hand)" : "Running"
        case "starting": "Starting…"
        case "waiting": "Waiting for schedule"
        case "failed": error ?? "Problem"
        default: isOn ? "Starting…" : "Off"
        }
    }

    var shortStatus: String {
        var parts: [String]
        switch state {
        case "failed": parts = ["Problem"]
        case "waiting": parts = ["Scheduled"]
        case "running": parts = [isApp && !isOn ? "Running, not managed" : "Running"]
        default: parts = [isOn ? "Starting…" : "Off"]
        }
        if hasPort { parts.append(":" + String(port)) }
        return parts.joined(separator: " · ")
    }
}

nonisolated struct ProjectList: Decodable, Sendable {
    var projects: [RemoteProject]
    /// The Mac's current addresses (Hostbar 0.1.3+).
    var hosts: [String]?
}

/// Reply of the Mac's `browse` tool: suggested places, or one folder's contents.
nonisolated struct BrowseResult: Decodable, Sendable {
    struct Place: Decodable, Hashable, Sendable {
        var name: String
        var path: String
    }

    struct Entry: Decodable, Hashable, Sendable, Identifiable {
        var name: String
        var path: String
        var type: String
        var added: Bool
        var id: String { path }
        var isApp: Bool { type == "app" }
    }

    var places: [Place]?
    var path: String?
    var name: String?
    var parent: String?
    var added: Bool?
    var detected: String?
    /// Suggested port for a web server folder: its own port, or the next free one. 0 = no port.
    var port: Int?
    var entries: [Entry]?
}

/// Talks to Hostbar's control endpoint on one address (MCP `tools/call` over HTTP).
nonisolated struct HostbarClient: Sendable {
    let host: String
    let port: Int
    let token: String

    enum ClientError: LocalizedError {
        case unauthorized
        case server(String)
        case badReply

        var errorDescription: String? {
            switch self {
            case .unauthorized: "Your Mac didn't accept this pairing. Pair again from Hostbar › Settings › iPhone."
            case .server(let message): message
            case .badReply: "Unexpected reply from the Mac."
            }
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    var baseURL: URL {
        var c = URLComponents()
        c.scheme = "http"
        c.host = host
        c.port = port
        return c.url!
    }

    /// Whether this address is a Tailscale one (100.64.0.0/10 or a *.ts.net name).
    var isTailscale: Bool {
        if host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// Calls an MCP tool and returns its text result.
    func text(_ tool: String, _ arguments: [String: any Sendable] = [:], timeout: TimeInterval = 8) async throws -> String {
        var request = URLRequest(url: baseURL.appending(path: "mcp"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": tool, "arguments": arguments as [String: Any]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw ClientError.unauthorized }
        guard status == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.badReply
        }
        if let error = json["error"] as? [String: Any] {
            throw ClientError.server(error["message"] as? String ?? "The Mac reported an error.")
        }
        guard let result = json["result"] as? [String: Any],
              let content = result["content"] as? [[String: Any]],
              let text = content.first?["text"] as? String else { throw ClientError.badReply }
        if result["isError"] as? Bool == true { throw ClientError.server(text) }
        return text
    }

    func decode<T: Decodable>(_ type: T.Type, _ tool: String, _ arguments: [String: any Sendable] = [:], timeout: TimeInterval = 8) async throws -> T {
        let text = try await text(tool, arguments, timeout: timeout)
        return try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    func pathIcon(_ path: String) async throws -> Data {
        var c = URLComponents(url: baseURL.appending(path: "path-icon.png"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "path", value: path)]
        var request = URLRequest(url: c.url!, timeoutInterval: 8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ClientError.badReply }
        return data
    }

    func icon(for projectID: String) async throws -> Data {
        var request = URLRequest(url: baseURL.appending(path: "icon/\(projectID).png"), timeoutInterval: 8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ClientError.badReply }
        return data
    }
}
