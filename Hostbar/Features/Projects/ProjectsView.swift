import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsView: View {
    @Environment(AppModel.self) private var model
    @State private var isTargeted = false
    @State private var errorMessage: String?

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.selection) {
                ForEach(model.projects) { project in
                    ProjectRow(project: project, runtime: model.runtime[project.id] ?? ProjectRuntime())
                        .tag(project.id)
                }
            }
            .overlay {
                if model.projects.isEmpty {
                    ContentUnavailableView {
                        Label("Drop a folder", systemImage: "folder.badge.plus")
                    } description: {
                        Text("Drag a project folder here, or click +.")
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 260)
            .toolbar {
                ToolbarItem {
                    Button("Add Folder", systemImage: "plus") { pickFolder() }
                        .help("Add a project folder")
                }
            }
        } detail: {
            if let id = model.selection, model.project(id) != nil {
                ProjectDetailView(projectID: id)
                    .id(id)
            } else {
                ContentUnavailableView {
                    Label("Hostbar", systemImage: "server.rack")
                } description: {
                    Text("Drop a project folder anywhere in this window. Hostbar serves it on your Mac and your network, straight from the folder.")
                } actions: {
                    Button("Add Folder…") { pickFolder() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            addFolders(urls)
            return true
        } isTargeted: { isTargeted = $0 }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(Label("Add as project", systemImage: "folder.badge.plus").font(.title2.bold()))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .alert("Couldn't add folder", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            if model.selection == nil { model.selection = model.projects.first?.id }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose project folders to serve"
        if panel.runModal() == .OK { addFolders(panel.urls) }
    }

    private func addFolders(_ urls: [URL]) {
        var last: UUID?
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                errorMessage = "\(url.lastPathComponent) is not a folder."
                continue
            }
            do {
                last = try model.addProject(folder: url, userGranted: true).id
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

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(state: runtime.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name).font(.body.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(verbatim: ":\(project.port)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        switch project.mode {
        case .off: "Off"
        case .on: runtime.state == .running ? "Running" : runtime.state.title
        case .schedule:
            runtime.state == .running ? "Running · scheduled" : (project.schedule.first?.summary ?? "No schedule")
        }
    }
}
