import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsView: View {
    @Environment(AppModel.self) private var model
    @State private var isTargeted = false
    @State private var errorMessage: String?
    @State private var removing: Project?

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.selection) {
                ForEach(model.projects) { project in
                    ProjectRow(project: project, runtime: model.runtime[project.id] ?? ProjectRuntime())
                        .tag(project.id)
                        .contextMenu {
                            Button("Show in Finder", systemImage: "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([project.folderURL])
                            }
                            Divider()
                            Button(role: .destructive) { removing = project } label: {
                                DestructiveLabel(title: "Remove from Hostbar…")
                            }
                        }
                }
            }
            .overlay {
                if model.projects.isEmpty {
                    ContentUnavailableView {
                        Label("No projects", systemImage: "tray")
                    } description: {
                        Text("Drop a folder or an app here.")
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 250, ideal: 280)
            .toolbar {
                ToolbarItem {
                    Menu {
                        Button("Folder…", systemImage: "folder") { pick(apps: false) }
                        Button("Mac App…", systemImage: "app") { pick(apps: true) }
                    } label: {
                        Label("Add", systemImage: "plus")
                    } primaryAction: {
                        pick(apps: false)
                    }
                    .help("Add a folder (click) or a Mac app (hold)")
                }
            }
        } detail: {
            if let id = model.selection, model.project(id) != nil {
                ProjectDetailView(projectID: id)
                    .id(id)
            } else {
                ContentUnavailableView {
                    Label("Drop a folder or an app", systemImage: "square.and.arrow.down")
                } description: {
                    Text("A website, a Node or Python server, a script, or a Mac app. Hostbar runs it, keeps it running and can follow a schedule.")
                } actions: {
                    Button("Add Folder…") { pick(apps: false) }
                        .buttonStyle(.borderedProminent)
                    Button("Add App…") { pick(apps: true) }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return true
        } isTargeted: { isTargeted = $0 }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(Label("Add to Hostbar", systemImage: "plus.circle.fill").font(.title2.bold()))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .alert("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                if let p = removing { model.remove(p.id) }
                removing = nil
            }
        } message: {
            Text(removing?.kind == .app ? "Hostbar stops managing it. The app stays installed and keeps running."
                                        : "Its server stops. The folder stays on disk.")
        }
        .alert("Couldn't add it", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func pick(apps: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = !apps
        panel.canChooseFiles = apps
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        if apps {
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
        }
        panel.prompt = "Add"
        panel.message = apps ? "Choose Mac apps Hostbar should open, keep running or schedule" : "Choose project folders"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func add(_ urls: [URL]) {
        var last: UUID?
        for url in urls {
            do {
                last = try model.addProject(at: url).id
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        if let last { model.selection = last }
    }
}

struct ProjectRow: View {
    let project: Project
    let runtime: ProjectRuntime
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            ProjectIconView(project: project, size: 30)
                .overlay(alignment: .bottomTrailing) {
                    StatusDot(state: runtime.state, size: 9)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name).font(.body.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle("On", isOn: Binding(get: { project.isOn }, set: { model.setOn(project.id, $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        var parts: [String] = []
        switch runtime.state {
        case .failed: parts.append("Problem")
        case .stopped: parts.append(project.isOn ? "Starting…" : "Off")
        default: parts.append(runtime.state.title)
        }
        if project.mode == .schedule, runtime.state != .running { parts = ["Scheduled"] }
        if project.hasPort { parts.append(":" + String(project.port)) }
        return parts.joined(separator: " · ")
    }
}
