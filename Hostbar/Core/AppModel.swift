import AppKit
import Foundation
import Observation
import ServiceManagement

nonisolated struct AppSettings: Codable, Sendable {
    var controlPort = 7777
    var token = AppSettings.newToken()
    /// Let other devices (the iPhone app, over Wi-Fi or Tailscale) reach the control API.
    var remoteAccess: Bool? = nil

    static func newToken() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

nonisolated struct StoredState: Codable, Sendable {
    var projects: [Project] = []
    var settings = AppSettings()
}

nonisolated enum HostbarError: LocalizedError {
    case notFound(String)
    case duplicate(String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let what): "Not found: \(what)"
        case .duplicate(let path): "This is already a project: \(path)"
        case .invalid(let message): message
        }
    }
}

/// The single source of truth: projects, their servers and apps, the scheduler and the control server.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var projects: [Project] = []
    private(set) var runtime: [UUID: ProjectRuntime] = [:]
    private(set) var settings = AppSettings()
    private(set) var controlStatus = "Starting…"
    private(set) var launchAtLogin = false
    /// Bumped when an icon changes, so views reload it.
    private(set) var iconVersion = 0
    var selection: UUID?

    @ObservationIgnored private var sites: [UUID: HTTPServer] = [:]
    @ObservationIgnored private var commands: [UUID: CommandProcess] = [:]
    /// Mac apps that Hostbar opened or took over (and may quit again).
    @ObservationIgnored private var managedApps: Set<UUID> = []
    /// The project config each live server was started with, to detect changes that need a restart.
    @ObservationIgnored private var liveConfig: [UUID: Project] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var control: HTTPServer?
    @ObservationIgnored private var started = false

    // MARK: Files

    static var supportFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Hostbar", isDirectory: true)
    }
    private static var stateURL: URL { supportFolder.appendingPathComponent("state.json") }
    static var iconsFolder: URL { supportFolder.appendingPathComponent("Icons", isDirectory: true) }
    /// Read by the `hostbar` CLI: control URL and token.
    static var controlFileURL: URL { supportFolder.appendingPathComponent("control.json") }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        // Read the login shell's PATH in the background before the first command needs it.
        DispatchQueue.global(qos: .utility).async { _ = ShellEnvironment.path }
        load()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        startControlServer()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { note in
            let url = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL
            Task { @MainActor in AppModel.shared.appTerminated(url) }
        }
        reconcile()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.reconcile() }
        }
    }

    /// Stops servers and commands. Mac apps keep running.
    func shutdown() {
        for id in Array(sites.keys) + Array(commands.keys) { stopServer(id) }
        control?.stop()
    }

    private func load() {
        try? FileManager.default.createDirectory(at: Self.iconsFolder, withIntermediateDirectories: true)
        migrateFromSandboxContainer()
        if let data = try? Data(contentsOf: Self.stateURL),
           let state = try? JSONDecoder().decode(StoredState.self, from: data) {
            projects = state.projects
            settings = state.settings
        }
        for p in projects { runtime[p.id] = ProjectRuntime() }
        if selection == nil { selection = projects.first?.id }
        save()
    }

    /// Hostbar 0.1.0 was sandboxed and kept its state in its container. Copy it over once.
    private func migrateFromSandboxContainer() {
        guard !FileManager.default.fileExists(atPath: Self.stateURL.path) else { return }
        let old = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/at.strics.Hostbar/Data/Library/Application Support/Hostbar/state.json")
        try? FileManager.default.copyItem(at: old, to: Self.stateURL)
    }

    func save() {
        let state = StoredState(projects: projects, settings: settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) {
            try? data.write(to: Self.stateURL, options: .atomic)
        }
    }

    // MARK: Projects

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    /// Finds a project by id, name (case-insensitive) or path.
    func findProject(_ key: String) -> Project? {
        if let uuid = UUID(uuidString: key), let p = project(uuid) { return p }
        if let p = projects.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) { return p }
        let path = URL(fileURLWithPath: (key as NSString).expandingTildeInPath).standardizedFileURL.path
        return projects.first { $0.path == path }
    }

    /// Adds a folder or a Mac app (.app).
    @discardableResult
    func addProject(at url: URL, name: String? = nil, port: Int? = nil,
                    kind: ServerKind? = nil, command: String? = nil, mode: RunMode = .off) throws -> Project {
        let path = url.standardizedFileURL.path
        if projects.contains(where: { $0.path == path }) { throw HostbarError.duplicate(path) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw HostbarError.invalid("Not a folder or app: \(path)")
        }
        var project: Project
        if url.pathExtension == "app" {
            project = Project(name: name ?? Self.appName(at: url), path: path, kind: .app, port: 0, mode: mode)
        } else {
            let detected = ProjectDetection.detect(folder: url)
            let kind = kind ?? detected.kind
            guard kind != .app else { throw HostbarError.invalid("Pick the .app itself to add a Mac app.") }
            let command = command ?? detected.command
            if kind == .command && command.isEmpty { throw HostbarError.invalid("A command project needs a command.") }
            // Commands without $PORT and without a known server get no port by default.
            let knownServer = detected.isWebServer && kind == detected.kind && command == detected.command
            let wantsPort = kind == .site || knownServer || command.contains("$PORT") || port != nil
            if let port, port > 0 { try validatePort(port, for: nil) }
            project = Project(
                name: name ?? url.lastPathComponent,
                path: path,
                kind: kind,
                port: wantsPort ? (port ?? nextFreePort(from: detected.port)) : 0,
                command: kind == .command ? command : "",
                mode: mode
            )
        }
        projects.append(project)
        runtime[project.id] = ProjectRuntime()
        appendLog(project.id, "Added \(path)")
        save()
        reconcile()
        return project
    }

    static func appName(at url: URL) -> String {
        let bundle = Bundle(url: url)
        return (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
    }

    /// Removes the project. Its server stops; a Mac app keeps running.
    func remove(_ id: UUID) {
        stopServer(id)
        managedApps.remove(id)
        if let file = project(id)?.customIcon {
            try? FileManager.default.removeItem(at: Self.iconsFolder.appendingPathComponent(file))
        }
        projects.removeAll { $0.id == id }
        runtime[id] = nil
        if selection == id { selection = projects.first?.id }
        save()
    }

    /// Saves changes; the scheduler restarts the server if its config changed.
    func update(_ project: Project) {
        guard let i = projects.firstIndex(where: { $0.id == project.id }) else { return }
        projects[i] = project
        runtime[project.id]?.nextRetry = nil
        save()
        reconcile()
    }

    func setMode(_ id: UUID, _ mode: RunMode) {
        guard var p = project(id) else { return }
        p.mode = mode
        if mode != .off { p.usesSchedule = mode == .schedule }
        if case .failed = runtime[id]?.state { runtime[id]?.state = .stopped }
        update(p)
    }

    /// The on/off switch: on means always, or inside the schedule if the project uses one.
    func setOn(_ id: UUID, _ on: Bool) {
        guard let p = project(id) else { return }
        setMode(id, on ? (p.prefersSchedule && !p.schedule.isEmpty ? .schedule : .on) : .off)
    }

    func restart(_ id: UUID) {
        guard let p = project(id) else { return }
        if p.kind == .app {
            quitApp(p)
            runtime[id]?.nextRetry = Date().addingTimeInterval(2)
        } else {
            stopServer(id)
            runtime[id]?.nextRetry = nil
        }
        runtime[id]?.state = .stopped
        reconcile()
    }

    func clearLogs(_ id: UUID) { runtime[id]?.logs = [] }

    func validatePort(_ port: Int, for id: UUID?) throws {
        guard (1024...65535).contains(port) else { throw HostbarError.invalid("Use a port between 1024 and 65535.") }
        if port == settings.controlPort { throw HostbarError.invalid("Port \(port) is Hostbar's own port.") }
        if let other = projects.first(where: { $0.port == port && $0.id != id }) {
            throw HostbarError.invalid("Port \(port) is already used by \(other.name).")
        }
        let ownLive = id.map { liveConfig[$0]?.port == port } ?? false
        if !ownLive && !NetworkInfo.isPortFree(port) {
            throw HostbarError.invalid("Port \(port) is in use by another program.")
        }
    }

    func nextFreePort(from start: Int = 8080) -> Int {
        var port = start
        while port < 65535 {
            if port != settings.controlPort, !projects.contains(where: { $0.port == port }), NetworkInfo.isPortFree(port) { return port }
            port += 1
        }
        return start
    }

    func urls(for project: Project) -> [String] {
        guard project.hasPort else { return [] }
        var list = ["http://localhost:\(project.port)"]
        list += NetworkInfo.lanAddresses().map { "http://\($0):\(project.port)" }
        if let host = NetworkInfo.localHostName() { list.append("http://\(host):\(project.port)") }
        list += NetworkInfo.tailscaleAddresses().map { "http://\($0):\(project.port)" }
        return list
    }

    /// Best address for another device (phone) on the same network.
    func phoneURL(for project: Project) -> String {
        if let ip = NetworkInfo.lanAddresses().first { return "http://\(ip):\(project.port)" }
        return "http://localhost:\(project.port)"
    }

    // MARK: Icons

    /// Saves a custom icon (any image file) for a project as a 256 px PNG.
    func setCustomIcon(_ id: UUID, from url: URL?) {
        guard var p = project(id) else { return }
        if let old = p.customIcon { try? FileManager.default.removeItem(at: Self.iconsFolder.appendingPathComponent(old)) }
        p.customIcon = nil
        if let url, let image = NSImage(contentsOf: url), let png = ProjectIcons.pngData(image, size: 256) {
            let file = "\(id.uuidString)-\(Int(Date().timeIntervalSince1970)).png"
            try? png.write(to: Self.iconsFolder.appendingPathComponent(file))
            p.customIcon = file
        }
        update(p)
        iconVersion += 1
    }

    // MARK: Launch at login

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Hostbar login item: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Scheduler

    func shouldRun(_ p: Project, at date: Date = Date()) -> Bool {
        switch p.mode {
        case .off: false
        case .on: true
        case .schedule: p.schedule.isActive(at: date)
        }
    }

    func isLive(_ id: UUID) -> Bool { sites[id] != nil || commands[id] != nil }

    /// Brings everything in line with its switch and schedule. Runs every 10 s and after each change.
    func reconcile() {
        let now = Date()
        for p in projects {
            if p.kind == .app { reconcileApp(p, now: now); continue }
            var rt = runtime[p.id] ?? ProjectRuntime()
            let want = shouldRun(p, at: now)
            let live = isLive(p.id)
            if want {
                if live, let config = liveConfig[p.id], Self.needsRestart(from: config, to: p) {
                    appendLog(p.id, "Settings changed, restarting")
                    stopServer(p.id)
                    launch(p)
                } else if !live {
                    if let retry = rt.nextRetry, retry > now { continue }
                    launch(p)
                }
            } else {
                if live {
                    stopServer(p.id)
                    appendLog(p.id, p.mode == .schedule ? "Schedule window ended, stopped" : "Stopped")
                }
                rt = runtime[p.id] ?? rt
                rt.state = p.mode == .schedule ? .waiting : .stopped
                rt.nextRetry = nil
                rt.startedAt = nil
                runtime[p.id] = rt
            }
        }
    }

    static func needsRestart(from old: Project, to new: Project) -> Bool {
        old.kind != new.kind || old.port != new.port || old.path != new.path
            || (new.kind == .command && old.command != new.command)
            || (new.kind == .site && (old.proxies != new.proxies || old.spaFallback != new.spaFallback))
    }

    private func launch(_ p: Project) {
        let id = p.id
        runtime[id, default: ProjectRuntime()].state = .starting
        guard FileManager.default.isReadableFile(atPath: p.path) else {
            fail(id, "Folder not found or not readable: \(p.path)")
            return
        }
        liveConfig[id] = p
        switch p.kind {
        case .site:
            let handler = SiteHandler(root: p.folderURL, proxies: p.proxies, spaFallback: p.spaFallback) { line in
                Task { @MainActor in AppModel.shared.appendLog(id, line, countsAsRequest: true) }
            }
            do {
                let server = try HTTPServer(port: p.port, loopbackOnly: false) { await handler.handle($0) }
                sites[id] = server
                Task {
                    do {
                        try await server.start()
                        guard self.sites[id] === server else { return }
                        self.markRunning(id, "Serving \(p.path) on port \(p.port)")
                    } catch {
                        guard self.sites[id] === server else { return }
                        let busy: Bool = if case HTTPServerError.portInUse = error { true } else { false }
                        self.fail(id, error.localizedDescription, quickRetry: busy)
                    }
                }
            } catch {
                fail(id, error.localizedDescription)
            }
        case .command:
            if p.hasPort && !NetworkInfo.isPortFree(p.port) { fail(id, "Port \(p.port) is already in use", quickRetry: true); return }
            let process = CommandProcess(command: p.command, folder: p.folderURL, port: p.hasPort ? p.port : nil) { line in
                Task { @MainActor in AppModel.shared.appendLog(id, line) }
            } onExit: { code in
                Task { @MainActor in AppModel.shared.commandExited(id, code: code) }
            }
            do {
                commands[id] = process
                try process.start()
                markRunning(id, "Started `\(p.command)` (pid \(process.pid))" + (p.hasPort ? " with PORT=\(p.port)" : ""))
            } catch {
                commands[id] = nil
                fail(id, "Could not start: \(error.localizedDescription)")
            }
        case .app:
            break
        }
    }

    private func markRunning(_ id: UUID, _ message: String) {
        runtime[id]?.quickRetries = 0
        runtime[id]?.state = .running
        runtime[id]?.startedAt = Date()
        runtime[id]?.nextRetry = nil
        appendLog(id, message)
    }

    /// `retry: false` waits for Restart (or off and on) instead of trying again every 20 s.
    private func fail(_ id: UUID, _ message: String, retry: Bool = true, quickRetry: Bool = false) {
        stopServer(id)
        // A port that is still held by the instance we just stopped frees up within seconds.
        var seconds = 20
        if quickRetry, (runtime[id]?.quickRetries ?? 0) < 5 {
            runtime[id]?.quickRetries += 1
            seconds = 3
        }
        runtime[id]?.state = .failed(message)
        runtime[id]?.nextRetry = retry ? Date().addingTimeInterval(TimeInterval(seconds)) : .distantFuture
        appendLog(id, "Error: \(message)" + (retry ? " (trying again in \(seconds) s)" : ". Fix it, then press Restart."))
    }

    private func commandExited(_ id: UUID, code: Int32) {
        guard commands[id]?.isRunning == false else { return }
        commands[id] = nil
        liveConfig[id] = nil
        guard let p = project(id), shouldRun(p) else { return }
        if code == CommandProcess.installFailed {
            // Retrying won't help until something changes; Restart (or off and on) tries again.
            fail(id, "Installing packages failed (see the log above)", retry: false)
            return
        }
        fail(id, code == 0 ? "Finished" : "Exited with code \(code)")
    }

    private func stopServer(_ id: UUID) {
        sites.removeValue(forKey: id)?.stop()
        commands.removeValue(forKey: id)?.stop()
        liveConfig[id] = nil
    }

    // MARK: Mac apps

    static func runningInstances(of p: Project) -> [NSRunningApplication] {
        let path = p.folderURL.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL.path == path }
    }

    private func reconcileApp(_ p: Project, now: Date) {
        let id = p.id
        let running = !Self.runningInstances(of: p).isEmpty
        let want = shouldRun(p, at: now)
        var rt = runtime[id] ?? ProjectRuntime()
        if want {
            if running {
                if !managedApps.contains(id) {
                    managedApps.insert(id)
                    appendLog(id, "\(p.name) is running; Hostbar keeps it running")
                }
                if rt.state != .running { rt.state = .running; rt.startedAt = rt.startedAt ?? now }
                rt.nextRetry = nil
                runtime[id] = rt
            } else if rt.state != .starting {
                if let retry = rt.nextRetry, retry > now { return }
                openApp(p)
            }
        } else {
            if managedApps.contains(id) {
                managedApps.remove(id)
                if running {
                    quitApp(p)
                    appendLog(id, p.mode == .schedule ? "Schedule window ended, quit \(p.name)" : "Quit \(p.name)")
                }
            }
            rt = runtime[id] ?? rt
            // An app opened by hand still shows as running while switched off.
            rt.state = running ? .running : (p.mode == .schedule ? .waiting : .stopped)
            rt.nextRetry = nil
            if !running { rt.startedAt = nil }
            runtime[id] = rt
        }
    }

    private func openApp(_ p: Project) {
        let id = p.id
        runtime[id, default: ProjectRuntime()].state = .starting
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: p.folderURL, configuration: config) { app, error in
            let message = error?.localizedDescription
            let ok = app != nil
            Task { @MainActor in
                let model = AppModel.shared
                if ok {
                    model.managedApps.insert(id)
                    model.markRunning(id, "Opened \(p.name)")
                } else {
                    model.runtime[id]?.state = .failed(message ?? "Could not open the app")
                    model.runtime[id]?.nextRetry = Date().addingTimeInterval(30)
                    model.appendLog(id, "Error: \(message ?? "could not open") (trying again in 30 s)")
                }
            }
        }
    }

    private func quitApp(_ p: Project) {
        for app in Self.runningInstances(of: p) { app.terminate() }
    }

    private func appTerminated(_ bundleURL: URL?) {
        guard let path = bundleURL?.standardizedFileURL.path,
              let p = projects.first(where: { $0.kind == .app && $0.path == path }) else { return }
        guard Self.runningInstances(of: p).filter({ !$0.isTerminated }).isEmpty else { return }
        if shouldRun(p) {
            appendLog(p.id, "\(p.name) quit; opening it again in 10 s")
            runtime[p.id]?.state = .starting
            runtime[p.id]?.nextRetry = Date().addingTimeInterval(10)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10.5) {
                AppModel.shared.runtime[p.id]?.state = .stopped
                AppModel.shared.reconcile()
            }
        } else {
            runtime[p.id]?.state = p.mode == .schedule ? .waiting : .stopped
            runtime[p.id]?.startedAt = nil
        }
    }

    // MARK: Logs

    static let maxLogLines = 500

    func appendLog(_ id: UUID, _ line: String, countsAsRequest: Bool = false) {
        // Copy, change, write back once. Reading `runtime` inside a mutation of it
        // (e.g. trimming with runtime[id]!.logs.count as the argument) is an exclusivity violation.
        guard var rt = runtime[id] else { return }
        let stamp = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        rt.logs.append("\(stamp)  \(line)")
        if rt.logs.count > Self.maxLogLines { rt.logs.removeFirst(rt.logs.count - Self.maxLogLines) }
        if countsAsRequest { rt.requestCount += 1 }
        runtime[id] = rt
    }

    // MARK: Control server (agents, CLI, iPhone app)

    var remoteAccess: Bool { settings.remoteAccess ?? false }

    func startControlServer() {
        control?.stop()
        control = nil
        let token = settings.token
        let port = settings.controlPort
        let remote = remoteAccess
        do {
            let server = try HTTPServer(port: port, loopbackOnly: !remote) { request in
                await ControlAPI.handle(request, token: token)
            }
            control = server
            controlStatus = "Starting…"
            Task {
                do {
                    try await server.start()
                    self.controlStatus = remote ? "Listening on port \(port) (this Mac and other devices)" : "Listening on 127.0.0.1:\(port) (this Mac only)"
                    self.writeControlFile()
                } catch {
                    self.controlStatus = "Not available: \(error.localizedDescription)"
                }
            }
        } catch {
            controlStatus = "Not available: \(error.localizedDescription)"
        }
    }

    func setRemoteAccess(_ on: Bool) {
        settings.remoteAccess = on
        save()
        startControlServer()
    }

    func regenerateToken() {
        settings.token = AppSettings.newToken()
        save()
        startControlServer()
    }

    func setControlPort(_ port: Int) throws {
        guard (1024...65535).contains(port) else { throw HostbarError.invalid("Use a port between 1024 and 65535.") }
        guard !projects.contains(where: { $0.port == port }) else { throw HostbarError.invalid("A project already uses port \(port).") }
        settings.controlPort = port
        save()
        startControlServer()
    }

    var mcpURL: String { "http://127.0.0.1:\(settings.controlPort)/mcp" }

    /// Addresses the iPhone app can try, best first: LAN IPs, Tailscale IPs, Bonjour name.
    var pairingHosts: [String] {
        NetworkInfo.lanAddresses() + NetworkInfo.tailscaleAddresses() + [NetworkInfo.localHostName()].compactMap { $0 }
    }

    /// QR code content for the iPhone app.
    var pairingLink: String {
        var c = URLComponents()
        c.scheme = "hostbar"
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "name", value: NetworkInfo.computerName()),
            URLQueryItem(name: "port", value: String(settings.controlPort)),
            URLQueryItem(name: "hosts", value: pairingHosts.joined(separator: ",")),
            URLQueryItem(name: "token", value: settings.token),
        ]
        return c.string ?? ""
    }

    private func writeControlFile() {
        let info: [String: Any] = ["url": mcpURL, "port": settings.controlPort, "token": settings.token]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.controlFileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.controlFileURL.path)
        }
    }
}
