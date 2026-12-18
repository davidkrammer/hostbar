import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Hostbar").font(.headline)
                Spacer()
                Text("\(model.runningCount) running")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if model.projects.isEmpty {
                Text("No projects yet. Open Hostbar and drop a folder in.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(14)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.projects) { project in
                            MenuProjectRow(project: project, runtime: model.runtime[project.id] ?? ProjectRuntime())
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 380)
            }

            Divider()

            HStack {
                Button("Open Hostbar") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .help("Settings")
                Button("Quit", systemImage: "power") { NSApp.terminate(nil) }
                    .labelStyle(.iconOnly)
                    .help("Quit Hostbar (stops all servers)")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 340)
    }
}

private struct MenuProjectRow: View {
    let project: Project
    let runtime: ProjectRuntime
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(state: runtime.state)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if runtime.state == .running {
                Button("Open", systemImage: "safari") {
                    if let url = URL(string: "http://localhost:\(project.port)") { NSWorkspace.shared.open(url) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Open in browser")
            }
            Toggle("", isOn: Binding(
                get: { project.mode != .off },
                set: { model.setMode(project.id, $0 ? (project.schedule.isEmpty ? .on : project.mode == .off ? .on : project.mode) : .off) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private var detail: String {
        let port = ":\(project.port)"
        switch project.mode {
        case .off: return "Off · \(port)"
        case .on: return "\(runtime.state.title) · \(port)"
        case .schedule: return "\(runtime.state == .running ? "Running" : "Scheduled") · \(project.schedule.first?.summary ?? "") · \(port)"
        }
    }
}
