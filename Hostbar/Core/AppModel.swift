import AppKit
import Foundation
import Observation
import ServiceManagement

nonisolated struct AppSettings: Codable, Sendable {
    var controlPort = 7777
    var token = AppSettings.newToken()

    static func newToken() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

nonisolated struct StoredState: Codable, Sendable {
    var projects: [Project] = []
    var folders: [AllowedFolder] = []
    var settings = AppSettings()
}

nonisolated enum HostbarError: LocalizedError {
    case notAllowed(String)
    case notFound(String)
    case duplicate(String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .notAllowed(let path):
            "Hostbar may not open \(path). Drag the folder into Hostbar once, or add it (or a parent folder) in Hostbar › Settings › Folders."
        case .notFound(let what): "Not found: \(what)"
        case .duplicate(let path): "This folder is already a project: \(path)"
        case .invalid(let message): message
        }
    }
}

/// The single source of truth: projects, their servers, the scheduler and the agent control server.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var projects: [Project] = []
    private(set) var runtime: [UUID: ProjectRuntime] = [:]
    private(set) var folders: [AllowedFolder] = []
    private(set) var settings = AppSettings()
    private(set) var controlStatus = "Starting…"
    private(set) var launchAtLogin = false
    var selection: UUID?

    @ObservationIgnored private var sites: [UUID: HTTPServer] = [:]
    @ObservationIgnored private var commands: [UUID: CommandProcess] = [:]
    /// The project config each live server was started with, to detect changes that need a restart.
    @ObservationIgnored private var liveConfig: [UUID: Project] = [:]
    @ObservationIgnored private var scopedURLs: [String: URL] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var control: HTTPServer?
    @ObservationIgnored private var started = false

    // MARK: Files

    static var supportFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Hostbar", isDirectory: true)
    }
    private static var stateURL: URL { supportFolder.appendingPathComponent("state.json") }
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
        reconcile()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.reconcile() }
        }
    }

    func shutdown() {
        for id in Array(sites.keys) + Array(commands.keys) { stopServer(id) }
        control?.stop()
    }

    private func load() {
        try? FileManager.default.createDirectory(at: Self.supportFolder, withIntermediateDirectories: true)
        migrateFromSandboxContainer()
        if let data = try? Data(contentsOf: Self.stateURL),
           let state = try? JSONDecoder().decode(StoredState.self, from: data) {
            projects = state.projects
            folders = state.folders
            settings = state.settings
        }
        for i in folders.indices {
            if let (url, fresh) = Self.resolve(bookmark: folders[i].bookmark) {
                scopedURLs[folders[i].path] = url
                if let fresh { folders[i].bookmark = fresh }
            }
        }
        for i in projects.indices {
            guard let bookmark = projects[i].bookmark else { continue }
            if let (url, fresh) = Self.resolve(bookmark: bookmark) {
                scopedURLs[projects[i].path] = url
                if let fresh { projects[i].bookmark = fresh }
            }
        }
        for p in projects { runtime[p.id] = ProjectRuntime() }
        if selection == nil { selection = projects.first?.id }
        save()
    }

    /// Hostbar 0.1.0 was sandboxed and kept its state in its container. Copy it over once.
    private func migrateFromSandboxContainer() {
        guard !isSandboxed, !FileManager.default.fileExists(atPath: Self.stateURL.path) else { return }
        let old = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/at.strics.Hostbar/Data/Library/Application Support/Hostbar/state.json")
        try? FileManager.default.copyItem(at: old, to: Self.stateURL)
    }

    func save() {
        let state = StoredState(projects: projects, folders: folders, settings: settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) {
            try? data.write(to: Self.stateURL, options: .atomic)
        }
    }

    /// Resolves a security-scoped bookmark and starts access. Returns a fresh bookmark if the old one was stale.
    private static func resolve(bookmark: Data) -> (URL, Data?)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        _ = url.startAccessingSecurityScopedResource()
        let fresh = stale ? try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) : nil
        return (url, fresh)
    }

    // MARK: Projects

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    /// Finds a project by id, name (case-insensitive) or folder path.
    func findProject(_ key: String) -> Project? {
        if let uuid = UUID(uuidString: key), let p = project(uuid) { return p }
        if let p = projects.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) { return p }
        let path = URL(fileURLWithPath: (key as NSString).expandingTildeInPath).standardizedFileURL.path
        return projects.first { $0.path == path }
    }

    /// Adds a folder. `userGranted` is true for folders the user dropped or picked (sandbox access comes with them).
    @discardableResult
    func addProject(folder url: URL, userGranted: Bool, name: String? = nil, port: Int? = nil,
                    kind: ServerKind? = nil, command: String? = nil, mode: RunMode = .off) throws -> Project {
        let path = url.standardizedFileURL.path
        if projects.contains(where: { $0.path == path }) { throw HostbarError.duplicate(path) }
        var bookmark: Data?
        if userGranted {
            bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            if url.startAccessingSecurityScopedResource() { scopedURLs[path] = url }
        } else if isSandboxed && allowedFolder(covering: path) == nil {
            throw HostbarError.notAllowed(path)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw HostbarError.invalid("Not a folder: \(path)")
        }
        if let port { try validatePort(port, for: nil) }
        if kind == .command && isSandboxed { throw HostbarError.invalid(Self.commandUnavailable) }
        let detected = Self.detect(folder: url)
        var project = Project(
            name: name ?? url.lastPathComponent,
            path: path,
            bookmark: bookmark,
            kind: kind ?? detected.kind,
            port: port ?? nextFreePort(),
            command: command ?? detected.command,
            mode: mode
        )
        if project.kind == .command && project.command.isEmpty { project.kind = .site }
        projects.append(project)
        runtime[project.id] = ProjectRuntime()
        appendLog(project.id, "Added \(path)")
        save()
        reconcile()
        return project
    }

    func remove(_ id: UUID) {
        stopServer(id)
        if let p = project(id), p.bookmark != nil, let url = scopedURLs.removeValue(forKey: p.path) {
            url.stopAccessingSecurityScopedResource()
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
        if case .failed = runtime[id]?.state { runtime[id]?.state = .stopped }
        update(p)
    }

    func restart(_ id: UUID) {
        stopServer(id)
        runtime[id]?.state = .stopped
        runtime[id]?.nextRetry = nil
        reconcile()
    }

    func clearLogs(_ id: UUID) { runtime[id]?.logs = [] }

    func validatePort(_ port: Int, for id: UUID?) throws {
        guard (1024...65535).contains(port) else { throw HostbarError.invalid("Use a port between 1024 and 65535.") }
        if port == settings.controlPort { throw HostbarError.invalid("Port \(port) is Hostbar's agent port.") }
        if let other = projects.first(where: { $0.port == port && $0.id != id }) {
            throw HostbarError.invalid("Port \(port) is already used by \(other.name).")
        }
        let ownLive = id.map { sites[$0]?.port == port || (commands[$0] != nil && liveConfig[$0]?.port == port) } ?? false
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

    static let commandUnavailable = "Command projects can't run in a sandboxed build of Hostbar: the sandbox blocks starting python3, node and other programs. Use the regular build, or kind 'site'."

    static func detect(folder: URL) -> (kind: ServerKind, command: String) {
        isSandboxed ? (.site, "") : ProjectDetection.detect(folder: folder)
    }

    func urls(for project: Project) -> [String] {
        var list = ["http://localhost:\(project.port)"]
        list += NetworkInfo.lanAddresses().map { "http://\($0):\(project.port)" }
        if let host = NetworkInfo.localHostName() { list.append("http://\(host):\(project.port)") }
        return list
    }

    /// Best address for another device (phone) on the same network.
    func phoneURL(for project: Project) -> String {
        if let ip = NetworkInfo.lanAddresses().first { return "http://\(ip):\(project.port)" }
        return "http://localhost:\(project.port)"
    }

    // MARK: Folders

    func allowedFolder(covering path: String) -> AllowedFolder? {
        folders.first { path == $0.path || path.hasPrefix($0.path + "/") }
    }

    func addAllowedFolder(_ url: URL) throws {
        let path = url.standardizedFileURL.path
        guard !folders.contains(where: { $0.path == path }) else { return }
        let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        if url.startAccessingSecurityScopedResource() { scopedURLs[path] = url }
        folders.append(AllowedFolder(path: path, bookmark: bookmark))
        save()
        reconcile()
    }

    func removeAllowedFolder(_ id: UUID) {
        guard let folder = folders.first(where: { $0.id == id }) else { return }
        if let url = scopedURLs.removeValue(forKey: folder.path) { url.stopAccessingSecurityScopedResource() }
        folders.removeAll { $0.id == id }
        save()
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

    /// Brings every server in line with its mode and schedule. Runs every 10 s and after each change.
    func reconcile() {
        let now = Date()
        for p in projects {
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
            fail(id, isSandboxed && scopedURLs[p.path] == nil && allowedFolder(covering: p.path) == nil
                 ? "No access to the folder. Drag it into Hostbar again."
                 : "Folder not found or not readable: \(p.path)")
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
                        self.fail(id, error.localizedDescription)
                    }
                }
            } catch {
                fail(id, error.localizedDescription)
            }
        case .command:
            guard !isSandboxed else { fail(id, Self.commandUnavailable); return }
            guard NetworkInfo.isPortFree(p.port) else { fail(id, "Port \(p.port) is already in use"); return }
            let process = CommandProcess(command: p.command, folder: p.folderURL, port: p.port) { line in
                Task { @MainActor in AppModel.shared.appendLog(id, line) }
            } onExit: { code in
                Task { @MainActor in AppModel.shared.commandExited(id, code: code) }
            }
            do {
                commands[id] = process
                try process.start()
                markRunning(id, "Started `\(p.command)` (pid \(process.pid)) with PORT=\(p.port)")
            } catch {
                commands[id] = nil
                fail(id, "Could not start command: \(error.localizedDescription)")
            }
        }
    }

    private func markRunning(_ id: UUID, _ message: String) {
        runtime[id]?.state = .running
        runtime[id]?.startedAt = Date()
        runtime[id]?.nextRetry = nil
        appendLog(id, message)
    }

    private func fail(_ id: UUID, _ message: String) {
        stopServer(id)
        runtime[id]?.state = .failed(message)
        runtime[id]?.nextRetry = Date().addingTimeInterval(20)
        appendLog(id, "Error: \(message) (retrying in 20 s)")
    }

    private func commandExited(_ id: UUID, code: Int32) {
        guard commands[id]?.isRunning == false else { return }
        commands[id] = nil
        liveConfig[id] = nil
        guard let p = project(id), shouldRun(p) else { return }
        fail(id, "Command exited with code \(code)")
    }

    private func stopServer(_ id: UUID) {
        sites.removeValue(forKey: id)?.stop()
        commands.removeValue(forKey: id)?.stop()
        liveConfig[id] = nil
    }

    func appendLog(_ id: UUID, _ line: String, countsAsRequest: Bool = false) {
        guard runtime[id] != nil else { return }
        let stamp = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        runtime[id]?.logs.append("\(stamp)  \(line)")
        if runtime[id]!.logs.count > 500 { runtime[id]?.logs.removeFirst(runtime[id]!.logs.count - 500) }
        if countsAsRequest { runtime[id]?.requestCount += 1 }
    }

    // MARK: Agent control server

    func startControlServer() {
        control?.stop()
        control = nil
        let token = settings.token
        let port = settings.controlPort
        do {
            let server = try HTTPServer(port: port, loopbackOnly: true) { request in
                await ControlAPI.handle(request, token: token)
            }
            control = server
            controlStatus = "Starting…"
            Task {
                do {
                    try await server.start()
                    self.controlStatus = "Listening on 127.0.0.1:\(port)"
                    self.writeControlFile()
                } catch {
                    self.controlStatus = "Not available: \(error.localizedDescription)"
                }
            }
        } catch {
            controlStatus = "Not available: \(error.localizedDescription)"
        }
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

    private func writeControlFile() {
        let info: [String: Any] = ["url": mcpURL, "port": settings.controlPort, "token": settings.token]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.controlFileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.controlFileURL.path)
        }
    }
}
