import Foundation

/// True in the App Store (sandboxed) build. The sandbox blocks running other programs
/// such as python3 or node, so only folder projects are available there.
nonisolated let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

/// How a project is served.
nonisolated enum ServerKind: String, Codable, Sendable, CaseIterable {
    /// Hostbar serves the folder itself (static files plus proxy routes).
    case site
    /// Hostbar runs a command in the folder (e.g. `python3 server.py`) and passes `PORT`.
    case command

    var title: String {
        switch self {
        case .site: "Folder (built-in server)"
        case .command: "Command"
        }
    }
}

/// When a project should run.
nonisolated enum RunMode: String, Codable, Sendable, CaseIterable {
    case off, on, schedule

    var title: String {
        switch self {
        case .off: "Off"
        case .on: "On"
        case .schedule: "Schedule"
        }
    }
}

/// Forwards every request under `prefix` to `target`, e.g. `/device` → `http://192.168.1.50`.
/// The browser then talks to one origin, so APIs without CORS headers still work.
nonisolated struct ProxyRule: Codable, Sendable, Hashable, Identifiable {
    var id = UUID()
    var prefix: String
    var target: String

    /// `/device/` and `device` both become `/device`.
    var normalizedPrefix: String {
        var p = prefix.trimmingCharacters(in: .whitespaces)
        if !p.hasPrefix("/") { p = "/" + p }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    var normalizedTarget: String {
        var t = target.trimmingCharacters(in: .whitespaces)
        if !t.contains("://") { t = "http://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }
}

nonisolated struct Project: Codable, Sendable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Absolute folder path. The server always runs from here, so edits show up right away.
    var path: String
    /// Security-scoped bookmark when the folder was picked or dropped by the user.
    /// Nil when the folder lies inside an allowed folder (Settings › Folders).
    var bookmark: Data?
    var kind: ServerKind = .site
    var port: Int
    var command: String = ""
    var mode: RunMode = .off
    var schedule: [ScheduleWindow] = []
    var proxies: [ProxyRule] = []
    /// Serve index.html for unknown paths without a file extension (single-page apps).
    var spaFallback: Bool = false
    var addedAt = Date()

    var folderURL: URL { URL(fileURLWithPath: path, isDirectory: true) }
}

nonisolated struct AllowedFolder: Codable, Sendable, Identifiable, Hashable {
    var id = UUID()
    var path: String
    var bookmark: Data
}

/// Live state of a project; not persisted.
nonisolated enum ServerState: Equatable, Sendable {
    case stopped
    case starting
    case running
    case waiting        // schedule mode, outside its time windows
    case failed(String)

    var title: String {
        switch self {
        case .stopped: "Stopped"
        case .starting: "Starting…"
        case .running: "Running"
        case .waiting: "Waiting for schedule"
        case .failed(let message): "Failed: \(message)"
        }
    }

    var key: String {
        switch self {
        case .stopped: "stopped"
        case .starting: "starting"
        case .running: "running"
        case .waiting: "waiting"
        case .failed: "failed"
        }
    }
}

nonisolated struct ProjectRuntime: Sendable {
    var state: ServerState = .stopped
    var startedAt: Date?
    var logs: [String] = []
    var nextRetry: Date?
    var requestCount = 0
}
