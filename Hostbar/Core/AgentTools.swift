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
        tool("list_projects", "List all projects with kind (site/command/app), path, port (0 = none), mode, live state, URLs (localhost, LAN, .local, Tailscale), schedule and proxy routes."),
        tool("add_project", "Add a folder or a Mac app (.app path). Folders are detected: package.json dev/start script → command (npm/pnpm/yarn/bun with PORT), server.py/app.py → python3, otherwise a website Hostbar serves itself. Any other command (bot, worker, script) works too: pass kind 'command' and the command; set port 0 if it isn't a web server.", [
            "path": ["type": "string", "description": "Absolute folder or .app path (~ allowed)"],
            "name": ["type": "string"],
            "port": ["type": "integer", "description": "Default: the project's own port (from its scripts, or the framework's usual one: Next 3000, Vite 5173), the next free one if taken; 0 = none"],
            "kind": ["type": "string", "enum": ["site", "command", "app"]],
            "command": ["type": "string", "description": "For kind 'command'; runs in the folder with your shell's PATH, gets PORT/HOST when it has a port"],
            "mode": ["type": "string", "enum": ["off", "on", "schedule"], "description": "Default off"],
        ], required: ["path"]),
        tool("start", "Switch a project on: it runs now (or inside its schedule if it uses one) and again after restarts. Mac apps are opened and kept running.", ["project": projectArg], required: ["project"]),
        tool("stop", "Switch a project off: stops its server or command, quits its Mac app.", ["project": projectArg], required: ["project"]),
        tool("restart", "Restart a project (e.g. after changing a command project's code).", ["project": projectArg], required: ["project"]),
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
        tool("update_project", "Change a project's name, port, kind, command, schedule use, SPA fallback or proxy routes. Running servers restart automatically when needed.", [
            "project": projectArg,
            "name": ["type": "string"],
            "port": ["type": "integer"],
            "kind": ["type": "string", "enum": ["site", "command"]],
            "command": ["type": "string"],
            "spa_fallback": ["type": "boolean", "description": "Serve index.html for unknown paths without extension"],
            "uses_schedule": ["type": "boolean", "description": "true: runs only inside its schedule while on. false: always while on."],
            "proxies": ["type": "array", "description": "Replaces all proxy routes", "items": [
                "type": "object",
                "properties": ["prefix": ["type": "string"], "target": ["type": "string"]],
                "required": ["prefix", "target"],
            ]],
        ], required: ["project"]),
        tool("remove_project", "Remove a project from Hostbar. The folder is not touched; a Mac app keeps running.", ["project": projectArg], required: ["project"]),
        tool("get_logs", "Recent log lines (requests, errors, command output).", [
            "project": projectArg, "lines": ["type": "integer", "description": "Default 50"],
        ], required: ["project"]),
        tool("browse", "List the folders and Mac apps inside a folder, to find something to add. Without a path: suggested places (home folders and Applications).", [
            "path": ["type": "string", "description": "Absolute path or ~/…"],
        ]),
        tool("check_port", "Whether a port is free on this Mac.", ["port": ["type": "integer"]], required: ["port"]),
    ]

    static func call(_ name: String, _ args: [String: Any]) throws -> Any {
        let model = AppModel.shared
        switch name {
        case "list_projects":
            // "hosts" lets the iPhone app pick up addresses added since pairing (new LAN IP, Tailscale).
            return ["projects": model.projects.map(describe), "hosts": model.pairingHosts]

        case "add_project":
            guard let raw = args["path"] as? String else { throw HostbarError.invalid("path is required") }
            let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
            let p = try model.addProject(
                at: url,
                name: args["name"] as? String,
                port: int(args["port"]),
                kind: (args["kind"] as? String).flatMap(ServerKind.init(rawValue:)),
                command: args["command"] as? String,
                mode: (args["mode"] as? String).flatMap(RunMode.init(rawValue:)) ?? .off
            )
            return describe(model.project(p.id) ?? p)

        case "start", "stop":
            let p = try project(args)
            model.setOn(p.id, name == "start")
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
            if args["activate"] as? Bool ?? true {
                p.mode = p.schedule.isEmpty ? .off : .schedule
                p.usesSchedule = !p.schedule.isEmpty
            } else if p.schedule.isEmpty {
                p.usesSchedule = false
                if p.mode == .schedule { p.mode = .on }
            }
            model.update(p)
            return describe(model.project(p.id)!)

        case "update_project":
            var p = try project(args)
            if let name = args["name"] as? String, !name.isEmpty { p.name = name }
            if let port = int(args["port"]), port != p.port {
                if port != 0 || p.kind == .site { try model.validatePort(port, for: p.id) }
                p.port = port
            }
            if let kind = (args["kind"] as? String).flatMap(ServerKind.init(rawValue:)), kind != .app, p.kind != .app {
                p.kind = kind
                if kind == .site && p.port == 0 { p.port = model.nextFreePort() }
            }
            if let command = args["command"] as? String { p.command = command }
            if let spa = args["spa_fallback"] as? Bool { p.spaFallback = spa }
            if let proxies = args["proxies"] as? [[String: Any]] {
                p.proxies = proxies.compactMap { item in
                    guard let prefix = item["prefix"] as? String, let target = item["target"] as? String else { return nil }
                    return ProxyRule(prefix: prefix, target: target)
                }
            }
            if let usesSchedule = args["uses_schedule"] as? Bool {
                if usesSchedule && p.schedule.isEmpty { throw HostbarError.invalid("\(p.name) has no schedule yet; use set_schedule first.") }
                p.usesSchedule = usesSchedule
                if p.mode != .off { p.mode = usesSchedule ? .schedule : .on }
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

        case "browse":
            return browse(args["path"] as? String)

        case "check_port":
            guard let port = int(args["port"]) else { throw HostbarError.invalid("port is required") }
            let owner = model.projects.first { $0.port == port }?.name
            return ["port": port, "free": NetworkInfo.isPortFree(port) && owner == nil, "used_by_project": owner.map { $0 as Any } ?? NSNull()]

        default:
            throw HostbarError.invalid("Unknown tool \(name)")
        }
    }

    /// Folder listing for picking something to add (used by the iPhone app).
    static func browse(_ raw: String?) -> [String: Any] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let added = Set(AppModel.shared.projects.map(\.path))
        guard let raw, !raw.isEmpty else {
            let skip: Set = ["Library", "Movies", "Music", "Pictures", "Public", "Applications"]
            let names = ((try? fm.contentsOfDirectory(atPath: home)) ?? [])
                .filter { !$0.hasPrefix(".") && !skip.contains($0) && isDir(home + "/" + $0) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            var places: [[String: Any]] = [["name": "Applications", "path": "/Applications"], ["name": "Home", "path": home]]
            places += names.map { ["name": $0, "path": home + "/" + $0] }
            return ["places": places]
        }
        let path = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
        let url = URL(fileURLWithPath: path)
        var entries: [[String: Any]] = []
        let items = ((try? fm.contentsOfDirectory(atPath: path)) ?? [])
            .filter { !$0.hasPrefix(".") && $0 != "node_modules" }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for name in items.prefix(400) {
            let full = path + "/" + name
            guard isDir(full), full != Bundle.main.bundlePath else { continue }
            let isApp = name.hasSuffix(".app")
            entries.append([
                "name": isApp ? String(name.dropLast(4)) : name,
                "path": full,
                "type": isApp ? "app" : "folder",
                "added": added.contains(full),
            ])
        }
        // Apps first in /Applications-like folders, otherwise folders first.
        entries.sort { a, b in
            let ta = a["type"] as? String ?? "", tb = b["type"] as? String ?? ""
            if ta != tb { return ta == "app" }
            return (a["name"] as? String ?? "").localizedStandardCompare(b["name"] as? String ?? "") == .orderedAscending
        }
        let detected = ProjectDetection.detect(folder: url)
        let summary = detected.kind == .site ? "Website" : detected.command
        var info: [String: Any] = [
            "port": detected.isWebServer ? AppModel.shared.nextFreePort(from: detected.port) : 0,
            "path": path,
            "name": path == home ? "Home" : url.lastPathComponent,
            "added": added.contains(path),
            "detected": summary,
            "entries": entries,
        ]
        if path != "/" { info["parent"] = url.deletingLastPathComponent().path }
        return info
    }

    private static func isDir(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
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
            "icon": "/icon/\(p.id.uuidString).png",
            "uses_schedule": p.prefersSchedule,
            "proxies": p.proxies.map { ["prefix": $0.normalizedPrefix, "target": $0.normalizedTarget] },
            "schedule": p.schedule.map { ["days": $0.dayKeysSorted, "start": ScheduleWindow.timeText($0.start), "end": ScheduleWindow.timeText($0.end)] },
        ]
        if p.kind == .command { info["command"] = p.command }
        if case .failed(let message) = rt.state { info["error"] = message }
        if let started = rt.startedAt { info["uptime_seconds"] = Int(Date().timeIntervalSince(started)) }
        return info
    }
}
