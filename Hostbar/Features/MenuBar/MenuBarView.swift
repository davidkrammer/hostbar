import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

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
                Text("Nothing here yet. Open Hostbar and drop a folder or an app in.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(14)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.projects) { project in
                            MenuProjectRow(project: project, runtime: model.runtime[project.id] ?? ProjectRuntime()) {
                                model.selection = project.id
                                openWindow(id: "main")
                                NSApp.activate()
                            }
                        }
                    }
                    .padding(6)
                }
                // A ScrollView has no natural height in a menu bar window; size it to the rows.
                .frame(height: min(CGFloat(model.projects.count) * 46 + 12, 460))
            }

            if let version = Updater.shared.availableVersion {
                Divider()
                Button {
                    Updater.shared.checkForUpdates()
                } label: {
                    Label("Hostbar \(version) is available", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            Divider()

            HStack {
                Button("Open Hostbar") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Settings", systemImage: "gearshape") {
                    openSettings()
                    NSApp.activate()
                }
                .labelStyle(.iconOnly)
                .help("Settings")
                Button("Quit", systemImage: "power") { NSApp.terminate(nil) }
                    .labelStyle(.iconOnly)
                    .help("Quit Hostbar (stops its servers and commands; apps keep running)")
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
    let onSelect: () -> Void
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            ProjectIconView(project: project, size: 26)
                .overlay(alignment: .bottomTrailing) {
                    StatusDot(state: runtime.state, size: 8).offset(x: 2, y: 2)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if runtime.state == .running {
                if project.kind == .app {
                    Button("Show", systemImage: "macwindow") { ProjectDetailView.activate(project) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show the app")
                } else if project.hasPort {
                    Button("Open", systemImage: "safari") {
                        if let url = URL(string: "http://localhost:\(project.port)") { NSWorkspace.shared.open(url) }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Open in browser")
                }
            }
            Toggle("On", isOn: Binding(get: { project.isOn }, set: { model.setOn(project.id, $0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(hovering ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onSelect)
    }

    private var detail: String {
        var parts: [String] = []
        switch (project.mode, runtime.state) {
        case (.off, .running) where project.kind == .app: parts.append("Running, not managed")
        case (.off, _): parts.append("Off")
        case (.schedule, let s) where s != .running: parts.append("Scheduled · " + (project.schedule.first?.summary ?? ""))
        case (_, .failed): parts.append("Problem")
        case (_, let s): parts.append(s.title)
        }
        if project.hasPort { parts.append(":" + String(project.port)) }
        return parts.joined(separator: " · ")
    }
}
