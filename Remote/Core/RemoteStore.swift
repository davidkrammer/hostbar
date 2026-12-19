import Foundation
import Observation
import UIKit

/// Paired Macs, the connection to the current one, and its projects.
@Observable
final class RemoteStore {
    enum Connection: Equatable {
        case idle
        case connecting
        case connected
        case offline(String)
    }

    private(set) var macs: [PairedMac] = []
    private(set) var currentID: UUID?
    private(set) var projects: [RemoteProject] = []
    private(set) var connection: Connection = .idle
    private(set) var client: HostbarClient?
    private(set) var icons: [String: UIImage] = [:]
    private(set) var pathIcons: [String: UIImage] = [:]
    var errorMessage: String?

    private var refreshing = false
    private let defaults = UserDefaults.standard

    init() {
        if let data = defaults.data(forKey: "macs"), let list = try? JSONDecoder().decode([PairedMac].self, from: data) {
            macs = list
        }
        currentID = defaults.string(forKey: "currentMac").flatMap(UUID.init(uuidString:)) ?? macs.first?.id
        if current == nil { currentID = macs.first?.id }
    }

    var current: PairedMac? { macs.first { $0.id == currentID } }

    /// "Home network" or "Tailscale", for the connection line.
    var connectedVia: String? {
        guard connection == .connected, let client else { return nil }
        return client.isTailscale ? "Tailscale" : "Home network"
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(macs) { defaults.set(data, forKey: "macs") }
        defaults.set(currentID?.uuidString, forKey: "currentMac")
    }

    // MARK: Pairing

    func pair(_ info: PairingInfo) {
        let id: UUID
        if let index = macs.firstIndex(where: { $0.name == info.name }) {
            macs[index].hosts = info.hosts
            macs[index].port = info.port
            macs[index].lastHost = nil
            id = macs[index].id
        } else {
            let mac = PairedMac(name: info.name, hosts: info.hosts, port: info.port)
            macs.append(mac)
            id = mac.id
        }
        Keychain.set(info.token, for: id.uuidString)
        select(id)
    }

    func select(_ id: UUID) {
        currentID = id
        client = nil
        projects = []
        icons = [:]
        connection = .idle
        persist()
    }

    func remove(_ mac: PairedMac) {
        Keychain.delete(mac.id.uuidString)
        macs.removeAll { $0.id == mac.id }
        if currentID == mac.id {
            if let next = macs.first { select(next.id) } else { currentID = nil; client = nil; projects = []; connection = .idle }
        }
        persist()
    }

    // MARK: Connection

    private enum Probe: Sendable {
        case ok(HostbarClient, [RemoteProject])
        case unauthorized
        case failed
    }

    /// Tries every address of the current Mac at once and keeps the first that answers.
    func connect() async {
        guard let mac = current else { return }
        guard let token = Keychain.get(mac.id.uuidString) else {
            connection = .offline("The pairing is missing on this iPhone. Pair again.")
            return
        }
        if connection != .connected { connection = .connecting }
        var order: [String] = []
        for host in [mac.lastHost].compactMap({ $0 }) + mac.hosts where !order.contains(host) { order.append(host) }
        let port = mac.port

        let result: Probe = await withTaskGroup(of: Probe.self) { group in
            for (index, host) in order.enumerated() {
                group.addTask {
                    // Give earlier (preferred) addresses a small head start.
                    if index > 0 { try? await Task.sleep(for: .milliseconds(120 * index)) }
                    let candidate = HostbarClient(host: host, port: port, token: token)
                    do {
                        let list = try await candidate.decode(ProjectList.self, "list_projects", timeout: 4)
                        return .ok(candidate, list.projects)
                    } catch HostbarClient.ClientError.unauthorized {
                        return .unauthorized
                    } catch {
                        return .failed
                    }
                }
            }
            var sawUnauthorized = false
            for await probe in group {
                switch probe {
                case .ok:
                    group.cancelAll()
                    return probe
                case .unauthorized: sawUnauthorized = true
                case .failed: break
                }
            }
            return sawUnauthorized ? .unauthorized : .failed
        }

        guard currentID == mac.id else { return } // switched Macs meanwhile
        switch result {
        case .ok(let found, let list):
            client = found
            projects = list
            connection = .connected
            if let index = macs.firstIndex(where: { $0.id == mac.id }), macs[index].lastHost != found.host {
                macs[index].lastHost = found.host
                persist()
            }
        case .unauthorized:
            client = nil
            connection = .offline(HostbarClient.ClientError.unauthorized.localizedDescription)
        case .failed:
            client = nil
            connection = .offline("Check that Hostbar is running and \"Allow the iPhone app to connect\" is on. Away from home, turn on Tailscale on both devices.")
        }
    }

    func refresh() async {
        guard !refreshing, current != nil else { return }
        refreshing = true
        defer { refreshing = false }
        guard let client else { await connect(); return }
        do {
            let list = try await client.decode(ProjectList.self, "list_projects", timeout: 5)
            projects = list.projects
            connection = .connected
            if let hosts = list.hosts, !hosts.isEmpty, let index = macs.firstIndex(where: { $0.id == currentID }),
               macs[index].hosts != hosts {
                macs[index].hosts = hosts
                persist()
            }
        } catch {
            // The network may have changed (left home → Tailscale). Try all addresses again.
            await connect()
        }
    }

    func reloadIcons() { icons = [:] }

    // MARK: Actions

    func project(_ id: String) -> RemoteProject? { projects.first { $0.id == id } }

    /// Calls a tool that returns the changed project and puts it into the list.
    private func apply(_ tool: String, _ arguments: [String: any Sendable]) async {
        guard let client else { errorMessage = "Not connected to your Mac."; return }
        do {
            let updated = try await client.decode(RemoteProject.self, tool, arguments)
            if let index = projects.firstIndex(where: { $0.id == updated.id }) { projects[index] = updated }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setOn(_ project: RemoteProject, _ on: Bool) async {
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index].mode = on ? (project.prefersSchedule ? "schedule" : "on") : "off"
        }
        await apply(on ? "start" : "stop", ["project": project.id])
        try? await Task.sleep(for: .seconds(1.2))
        await refresh()
    }

    func removeProject(_ project: RemoteProject) async {
        guard let client else { errorMessage = "Not connected to your Mac."; return }
        do {
            _ = try await client.text("remove_project", ["project": project.id])
            projects.removeAll { $0.id == project.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setPort(_ project: RemoteProject, _ port: Int) async {
        await apply("update_project", ["project": project.id, "port": port])
    }

    func restart(_ project: RemoteProject) async {
        await apply("restart", ["project": project.id])
    }

    func setUsesSchedule(_ project: RemoteProject, _ uses: Bool) async {
        if uses && project.windows.isEmpty {
            let weekdays: [String] = ["mon", "tue", "wed", "thu", "fri"]
            let window: [String: any Sendable] = ["days": weekdays, "start": "08:00", "end": "20:00"]
            await apply("set_schedule", ["project": project.id, "windows": [window], "activate": false])
        }
        await apply("update_project", ["project": project.id, "uses_schedule": uses])
    }

    func setSchedule(_ project: RemoteProject, _ windows: [RemoteProject.Window]) async {
        let list: [[String: any Sendable]] = windows.map { ["days": $0.days, "start": $0.start, "end": $0.end] }
        await apply("set_schedule", ["project": project.id, "windows": list, "activate": false])
        if !windows.isEmpty, let fresh = self.project(project.id), !fresh.prefersSchedule {
            await apply("update_project", ["project": project.id, "uses_schedule": true])
        }
    }

    func logs(_ project: RemoteProject) async -> String? {
        try? await client?.text("get_logs", ["project": project.id, "lines": 80])
    }

    func loadIcon(_ project: RemoteProject) async {
        guard icons[project.id] == nil, let client else { return }
        if let data = try? await client.icon(for: project.id), let image = UIImage(data: data) {
            icons[project.id] = image
        }
    }

    // MARK: Adding

    func browse(_ path: String?) async throws -> BrowseResult {
        guard let client else { throw HostbarClient.ClientError.server("Not connected to your Mac.") }
        var args: [String: any Sendable] = [:]
        if let path { args["path"] = path }
        return try await client.decode(BrowseResult.self, "browse", args)
    }

    /// Adds a folder or app on the Mac (switched off) and returns it.
    func add(path: String, port: Int? = nil) async throws -> RemoteProject {
        guard let client else { throw HostbarClient.ClientError.server("Not connected to your Mac.") }
        var arguments: [String: any Sendable] = ["path": path]
        if let port { arguments["port"] = port }
        let project = try await client.decode(RemoteProject.self, "add_project", arguments)
        if !projects.contains(where: { $0.id == project.id }) { projects.append(project) }
        return project
    }

    func loadPathIcon(_ path: String) async {
        guard pathIcons[path] == nil, let client else { return }
        if let data = try? await client.pathIcon(path), let image = UIImage(data: data) {
            pathIcons[path] = image
        }
    }

    /// Address of a project's server as seen from this iPhone.
    /// Where the project can be opened from the phone: the Mac's .local name, its IP, and Tailscale if it has it.
    func addresses(for project: RemoteProject) -> [ProjectAddress] {
        let urls = (project.urls ?? []).compactMap(URL.init(string:))
        var list: [ProjectAddress] = []
        if let url = urls.first(where: { $0.host?.hasSuffix(".local") == true }) {
            list.append(ProjectAddress(title: "Name", url: url))
        }
        if let url = urls.first(where: { ProjectAddress.isLANAddress($0.host ?? "") }) {
            list.append(ProjectAddress(title: "IP address", url: url))
        }
        if let url = urls.first(where: { ProjectAddress.isTailscaleAddress($0.host ?? "") }) {
            list.append(ProjectAddress(title: "Tailscale", url: url))
        }
        if list.isEmpty, let url = url(for: project) {
            list.append(ProjectAddress(title: "Address", url: url))
        }
        return list
    }

    func url(for project: RemoteProject) -> URL? {
        guard project.hasPort, let client else { return nil }
        var c = URLComponents()
        c.scheme = "http"
        c.host = client.host
        c.port = project.port
        return c.url
    }
}

nonisolated struct ProjectAddress: Hashable, Sendable {
    var title: String
    var url: URL

    /// "David-Mac.local:8080", without the scheme.
    var display: String {
        guard let host = url.host else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && host.split(separator: ".").count == 4 ? parts : nil
    }

    static func isTailscaleAddress(_ host: String) -> Bool {
        guard let p = ipv4(host) else { return false }
        return p[0] == 100 && (64...127).contains(p[1])
    }

    static func isLANAddress(_ host: String) -> Bool {
        guard let p = ipv4(host) else { return false }
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
    }
}
