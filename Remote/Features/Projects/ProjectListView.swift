import SwiftUI

struct ProjectListView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var showMacs = false

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                Section {
                    ConnectionRow()
                }
                if !store.projects.isEmpty {
                    Section {
                        ForEach(store.projects) { project in
                            NavigationLink(value: project.id) {
                                ProjectRow(project: project)
                            }
                        }
                    }
                }
            }
            .softScrollEdges()
            .overlay {
                if store.projects.isEmpty, store.connection == .connected {
                    ContentUnavailableView(
                        "Nothing here yet",
                        systemImage: "tray",
                        description: Text("Add folders or apps in Hostbar on your Mac.")
                    )
                }
            }
            .navigationTitle(store.current?.name ?? "Hostbar")
            .navigationDestination(for: String.self) { id in
                ProjectDetailView(projectID: id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Macs", systemImage: "desktopcomputer") { showMacs = true }
                }
            }
            .refreshable {
                store.reloadIcons()
                await store.refresh()
            }
            .sheet(isPresented: $showMacs) {
                MacsView()
            }
        }
        .softScrollEdges()
        // Live status while the app is open; switching Macs restarts the loop.
        .task(id: "\(scenePhase == .active)-\(store.currentID?.uuidString ?? "")") {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .alert("Couldn't do that", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}

private struct ConnectionRow: View {
    @Environment(RemoteStore.self) private var store

    var body: some View {
        switch store.connection {
        case .idle, .connecting:
            HStack(spacing: 12) {
                ProgressView()
                Text("Connecting to \(store.current?.name ?? "your Mac")…")
                    .foregroundStyle(.secondary)
            }
        case .connected:
            HStack(spacing: 10) {
                Image(systemName: store.connectedVia == "Tailscale" ? "network.badge.shield.half.filled" : "wifi")
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connected via \(store.connectedVia ?? "network")")
                    Text("\(running) of \(store.projects.count) running")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        case .offline(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label("Can't reach \(store.current?.name ?? "your Mac")", systemImage: "wifi.exclamationmark")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Try Again") { Task { await store.connect() } }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, 4)
        }
    }

    private var running: Int { store.projects.filter { $0.state == "running" }.count }
}

private struct ProjectRow: View {
    let project: RemoteProject
    @Environment(RemoteStore.self) private var store

    var body: some View {
        HStack(spacing: 12) {
            RemoteIcon(project: project, size: 42)
                .overlay(alignment: .bottomTrailing) {
                    StatusDot(state: project.state, size: 10)
                        .overlay(Circle().stroke(Color(.secondarySystemGroupedBackground), lineWidth: 2))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(project.shortStatus)
                    .font(.footnote)
                    .foregroundStyle(project.state == "failed" ? Color.red : Color.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("\(project.name) on", isOn: Binding(
                get: { project.isOn },
                set: { on in Task { await store.setOn(project, on) } }
            ))
            .labelsHidden()
        }
        .padding(.vertical, 2)
    }
}
