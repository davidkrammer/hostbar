import Foundation

/// Tools for agents (MCP) and the CLI.
@MainActor
enum AgentTools {
    private static let projectArg: [String: Any] = [
        "type": "string", "description": "Project id, name, or folder path",
    ]

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": properties, "required": required]]
    }

    static let definitions: [[String: Any]] = [
        tool("list_projects", "List all projects with folder path, port, mode, live state, URLs (localhost, LAN, .local), schedule and proxy routes."),
        tool("add_project", "Add a folder as a project. Detected automatically: package.json with a dev/start script → kind 'command' (npm/pnpm/yarn/bun, PORT set), server.py/app.py → python3, otherwise kind 'site' (Hostbar serves the files and proxy routes itself).", [
            "path": ["type": "string", "description": "Absolute folder path (~ allowed)"],
            "name": ["type": "string"],
            "port": ["type": "integer", "description": "Default: next free port from 8080"],
            "kind": ["type": "string", "enum": ["site", "command"]],
            "command": ["type": "string", "description": "For kind 'command'; gets PORT and HOST env vars"],
            "mode": ["type": "string", "enum": ["off", "on", "schedule"], "description": "Default off"],
        ], required: ["path"]),
        tool("start", "Turn a project on (mode 'on'): it runs now and after restarts.", ["project": projectArg], required: ["project"]),
        tool("stop", "Turn a project off (mode 'off').", ["project": projectArg], required: ["project"]),
        tool("restart", "Restart a project's server (e.g. after changing a 'command' project's code).", ["project": projectArg], required: ["project"]),
        tool("set_mode", "Set mode: off, on, or schedule (runs only inside its weekly windows).", [
            "project": projectArg, "mode": ["type": "string", "enum": ["off", "on", "schedule"]],
        ], required: ["project", "mode"]),
        tool("set_schedule", "Replace the weekly schedule and switch the project to schedule mode. end <= start runs past midnight; start == end means all day.", [
            "project": projectArg,
            "windows": ["type": "array", "items": [
                "type": "object",
                "properties": [
                    "days": ["type": "array", "items": ["type": "string", "enum": ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]]],
                    "start": ["type": "string", "description": "HH:MM"],
                    "end": ["type": "string", "description": "HH:MM"],
                ],
                "required": ["days", "start", "end"],
            ]],
            "activate": ["type": "boolean", "description": "Switch mode to 'schedule' (default true)"],
        ], required: ["project", "windows"]),
        tool("update_project", "Change a project's name, port, kind, command, SPA fallback or proxy routes. Running servers restart automatically when needed.", [
            "project": projectArg,
            "name": ["type": "string"],
            "port": ["type": "integer"],
            "kind": ["type": "string", "enum": ["site", "command"]],
            "command": ["type": "string"],
            "spa_fallback": ["type": "boolean", "description": "Serve index.html for unknown paths without extension"],
            "proxies": ["type": "array", "description": "Replaces all proxy routes", "items": [
                "type": "object",
                "properties": ["prefix": ["type": "string"], "target": ["type": "string"]],
                "required": ["prefix", "target"],
            ]],
        ], required: ["project"]),
        tool("remove_project", "Remove a project from Hostbar (the folder itself is not touched).", ["project": projectArg], required: ["project"]),
        tool("get_logs", "Recent log lines (requests, errors, command output).", [
            "project": projectArg, "lines": ["type": "integer", "description": "Default 50"],
        ], required: ["project"]),
        tool("check_port", "Whether a port is free on this Mac.", ["port": ["type": "integer"]], required: ["port"]),
        tool("list_allowed_folders", "Folders the user allowed; projects can be added anywhere inside them."),
    ]

    static func call(_ name: String, _ args: [String: Any]) throws -> Any {
        let model = AppModel.shared
        switch name {
        case "list_projects":
            return ["projects": model.projects.map(describe)]

        case "add_project":
            guard let raw = args["path"] as? String else { throw HostbarError.invalid("path is required") }
            let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
            let p = try model.addProject(
                folder: url, userGranted: false,
                name: args["name"] as? String,
                port: int(args["port"]),
                kind: (args["kind"] as? String).flatMap(ServerKind.init(rawValue:)),
                command: args["command"] as? String,
                mode: (args["mode"] as? String).flatMap(RunMode.init(rawValue:)) ?? .off
            )
            return describe(model.project(p.id) ?? p)

        case "start", "stop":
            let p = try project(args)
            model.setMode(p.id, name == "start" ? .on : .off)
            return describe(model.project(p.id)!)

        case "restart":
            let p = try project(args)
            model.restart(p.id)
            return describe(model.project(p.id)!)

        case "set_mode":
            let p = try project(args)
            guard let mode = (args["mode"] as? String).flatMap(RunMode.init(rawValue:)) else {
                throw HostbarError.invalid("mode must be off, on or schedule")
            }
            if mode == .schedule && p.schedule.isEmpty {
                throw HostbarError.invalid("\(p.name) has no schedule yet; use set_schedule first.")
            }
            model.setMode(p.id, mode)
            return describe(model.project(p.id)!)

        case "set_schedule":
            var p = try project(args)
            guard let list = args["windows"] as? [[String: Any]] else { throw HostbarError.invalid("windows is required") }
            p.schedule = try list.map { item in
                let days = (item["days"] as? [String] ?? []).compactMap(ScheduleWindow.weekday(from:))
                guard !days.isEmpty else { throw HostbarError.invalid("Each window needs days, e.g. [\"mon\",\"fri\"]") }
                guard let start = (item["start"] as? String).flatMap(ScheduleWindow.minutes(from:)),
                      let end = (item["end"] as? String).flatMap(ScheduleWindow.minutes(from:)) else {
                    throw HostbarError.invalid("start and end must be HH:MM")
                }
                return ScheduleWindow(weekdays: Set(days), start: start, end: end)
            }
            if args["activate"] as? Bool ?? true { p.mode = p.schedule.isEmpty ? .off : .schedule }
            model.update(p)
            return describe(model.project(p.id)!)

        case "update_project":
            var p = try project(args)
            if let name = args["name"] as? String, !name.isEmpty { p.name = name }
            if let port = int(args["port"]), port != p.port {
                try model.validatePort(port, for: p.id)
                p.port = port
            }
            if let kind = (args["kind"] as? String).flatMap(ServerKind.init(rawValue:)) {
                if kind == .command && isSandboxed { throw HostbarError.invalid(AppModel.commandUnavailable) }
                p.kind = kind
            }
            if let command = args["command"] as? String { p.command = command }
            if let spa = args["spa_fallback"] as? Bool { p.spaFallback = spa }
            if let proxies = args["proxies"] as? [[String: Any]] {
                p.proxies = proxies.compactMap { item in
                    guard let prefix = item["prefix"] as? String, let target = item["target"] as? String else { return nil }
                    return ProxyRule(prefix: prefix, target: target)
                }
            }
            if p.kind == .command && p.command.isEmpty { throw HostbarError.invalid("A command project needs a command.") }
            model.update(p)
            return describe(model.project(p.id)!)

        case "remove_project":
            let p = try project(args)
            model.remove(p.id)
            return ["removed": p.name]

        case "get_logs":
            let p = try project(args)
            let lines = max(1, int(args["lines"]) ?? 50)
            return (model.runtime[p.id]?.logs.suffix(lines) ?? []).joined(separator: "\n")

        case "check_port":
            guard let port = int(args["port"]) else { throw HostbarError.invalid("port is required") }
            let owner = model.projects.first { $0.port == port }?.name
            return ["port": port, "free": NetworkInfo.isPortFree(port) && owner == nil, "used_by_project": owner.map { $0 as Any } ?? NSNull()]

        case "list_allowed_folders":
            return ["folders": model.folders.map(\.path)]

        default:
            throw HostbarError.invalid("Unknown tool \(name)")
        }
    }

    private static func project(_ args: [String: Any]) throws -> Project {
        guard let key = args["project"] as? String else { throw HostbarError.invalid("project is required") }
        guard let p = AppModel.shared.findProject(key) else { throw HostbarError.notFound("project \(key)") }
        return p
    }

    private static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    static func describe(_ p: Project) -> [String: Any] {
        let model = AppModel.shared
        let rt = model.runtime[p.id] ?? ProjectRuntime()
        var info: [String: Any] = [
            "id": p.id.uuidString,
            "name": p.name,
            "path": p.path,
            "kind": p.kind.rawValue,
            "port": p.port,
            "mode": p.mode.rawValue,
            "state": rt.state.key,
            "urls": model.urls(for: p),
            "spa_fallback": p.spaFallback,
            "proxies": p.proxies.map { ["prefix": $0.normalizedPrefix, "target": $0.normalizedTarget] },
            "schedule": p.schedule.map { ["days": $0.dayKeysSorted, "start": ScheduleWindow.timeText($0.start), "end": ScheduleWindow.timeText($0.end)] },
        ]
        if p.kind == .command { info["command"] = p.command }
        if case .failed(let message) = rt.state { info["error"] = message }
        if let started = rt.startedAt { info["uptime_seconds"] = Int(Date().timeIntervalSince(started)) }
        return info
    }
}
