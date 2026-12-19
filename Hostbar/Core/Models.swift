import Foundation

/// What a project is and how Hostbar runs it.
nonisolated enum ServerKind: String, Codable, Sendable, CaseIterable {
    /// A folder Hostbar serves itself (static files plus proxy routes).
    case site
    /// Any command run in the folder: a dev server (npm run dev, python3 server.py),
    /// a bot, a worker, a script. Gets `PORT` when the project has a port.
    case command
    /// A Mac app (.app) that Hostbar opens, keeps running and quits on schedule.
    case app

    var title: String {
        switch self {
        case .site: "Website"
        case .command: "Command"
        case .app: "Mac app"
        }
    }
}

/// When a project should run.
nonisolated enum RunMode: String, Codable, Sendable, CaseIterable {
    case off, on, schedule
}

/// Forwards every request under `prefix` to `target`, e.g. `/api` → `http://192.168.1.50:8080`.
/// The browser then talks to one origin, so APIs without CORS headers still work.
nonisolated struct ProxyRule: Codable, Sendable, Hashable, Identifiable {
    var id = UUID()
    var prefix: String
    var target: String

    /// `/api/` and `api` both become `/api`.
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
    /// Absolute path of the folder (or the .app for Mac apps). Commands run from here,
    /// and websites are read from here on every request, so edits show up right away.
    var path: String
    var kind: ServerKind = .site
    /// 0 = no port (commands that aren't web servers, Mac apps).
    var port: Int
    var command: String = ""
    var mode: RunMode = .off
    var schedule: [ScheduleWindow] = []
    var proxies: [ProxyRule] = []
    /// Serve index.html for unknown paths without a file extension (single-page apps).
    var spaFallback: Bool = false
    /// When switched on: run inside the schedule windows instead of always.
    var usesSchedule: Bool? = nil
    /// File name of a custom icon in Hostbar's icons folder.
    var customIcon: String? = nil
    var addedAt = Date()

    var folderURL: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var hasPort: Bool { kind != .app && port > 0 }
    var isOn: Bool { mode != .off }
    var prefersSchedule: Bool { usesSchedule ?? (mode == .schedule) }
}

/// Live state of a project; not persisted.
nonisolated enum ServerState: Equatable, Sendable {
    case stopped
    case starting
    case running
    case waiting        // switched on, outside its schedule windows
    case failed(String)

    var title: String {
        switch self {
        case .stopped: "Off"
        case .starting: "Starting…"
        case .running: "Running"
        case .waiting: "Waiting for schedule"
        case .failed(let message): message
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
    var quickRetries = 0
}
