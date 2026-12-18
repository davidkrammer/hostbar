import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ProjectDetailView: View {
    let projectID: UUID
    @Environment(AppModel.self) private var model

    @State private var portText = ""
    @State private var portError: String?
    @State private var commandText = ""
    @State private var confirmRemove = false
    @State private var showQR = false

    var body: some View {
        if let project = model.project(projectID) {
            let runtime = model.runtime[projectID] ?? ProjectRuntime()
            Form {
                header(project, runtime)
                whenSection(project)
                settingsSection(project)
                Section {
                    LogsView(lines: runtime.logs)
                        .frame(height: 170)
                } header: {
                    HStack {
                        Text("Log")
                        Spacer()
                        Button("Clear") { model.clearLogs(projectID) }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }
                Section {
                    Button(role: .destructive) { confirmRemove = true } label: {
                        DestructiveLabel(title: "Remove from Hostbar")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(project.name)
            .onAppear {
                portText = project.port > 0 ? String(project.port) : ""
                commandText = project.command
            }
            .alert("Remove \(project.name)?", isPresented: $confirmRemove) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { model.remove(projectID) }
            } message: {
                Text(project.kind == .app ? "Hostbar stops managing it. The app stays installed and keeps running."
                                          : "Its server stops. The folder stays on disk.")
            }
        }
    }

    // MARK: Header

    private func header(_ project: Project, _ runtime: ProjectRuntime) -> some View {
        Section {
            HStack(spacing: 14) {
                ProjectIconView(project: project, size: 56)
                    .contextMenu { iconMenu(project) }
                    .dropDestination(for: URL.self) { urls, _ in
                        guard let url = urls.first else { return false }
                        model.setCustomIcon(projectID, from: url)
                        return true
                    }
                    .help("Drop an image here, or right-click to change the icon")
                VStack(alignment: .leading, spacing: 3) {
                    TextField("Name", text: Binding(get: { project.name }, set: { var p = project; p.name = $0; model.update(p) }))
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .font(.title2.weight(.semibold))
                    HStack(spacing: 6) {
                        StatusDot(state: runtime.state)
                        Text(statusText(project, runtime))
                            .foregroundStyle(isFailed(runtime) ? Color.red : Color.secondary)
                            .lineLimit(2)
                    }
                    .font(.callout)
                }
                Spacer()
                Toggle("On", isOn: Binding(get: { project.isOn }, set: { model.setOn(projectID, $0) }))
                    .toggleStyle(.switch)
                    .controlSize(.large)
                    .labelsHidden()
            }
            .padding(.vertical, 4)

            if project.kind == .app, runtime.state == .running {
                HStack {
                    Button("Show App", systemImage: "macwindow") { Self.activate(project) }
                    if project.isOn {
                        Button("Restart", systemImage: "arrow.clockwise") { model.restart(projectID) }
                    }
                    Spacer()
                }
            } else if project.hasPort, runtime.state == .running {
                let url = model.phoneURL(for: project)
                HStack(spacing: 8) {
                    Button("Open", systemImage: "safari") {
                        if let u = URL(string: "http://localhost:\(project.port)") { NSWorkspace.shared.open(u) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Phone", systemImage: "qrcode") { showQR = true }
                        .popover(isPresented: $showQR) { QRPopover(project: project) }
                    Button("Copy", systemImage: "doc.on.doc") { copyToPasteboard(url) }
                        .help("Copy \(url)")
                    Button("Restart", systemImage: "arrow.clockwise") { model.restart(projectID) }
                        .labelStyle(.iconOnly)
                        .help("Restart")
                    Spacer()
                    Text(url).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1)
                }
            } else if project.isOn, project.kind == .command {
                HStack {
                    Button("Restart", systemImage: "arrow.clockwise") { model.restart(projectID) }
                    Spacer()
                }
            }
        }
    }

    private func isFailed(_ runtime: ProjectRuntime) -> Bool {
        if case .failed = runtime.state { return true }
        return false
    }

    @ViewBuilder
    private func iconMenu(_ project: Project) -> some View {
        Button("Choose Icon…") {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            panel.prompt = "Use as Icon"
            if panel.runModal() == .OK, let url = panel.url { model.setCustomIcon(projectID, from: url) }
        }
        if project.customIcon != nil {
            Button("Use Automatic Icon") { model.setCustomIcon(projectID, from: nil) }
        }
    }

    private func statusText(_ project: Project, _ runtime: ProjectRuntime) -> String {
        switch runtime.state {
        case .running:
            if project.kind == .app && !project.isOn { return "Running (opened by hand)" }
            let since = runtime.startedAt.map { " since " + $0.formatted(date: .omitted, time: .shortened) } ?? ""
            return "Running" + since
        case .stopped: return project.isOn ? "Starting…" : "Off"
        default: return runtime.state.title
        }
    }

    static func activate(_ project: Project) {
        AppModel.runningInstances(of: project).first?.activate()
    }

    // MARK: When

    private func whenSection(_ project: Project) -> some View {
        Section {
            Picker("Runs", selection: Binding(
                get: { project.prefersSchedule },
                set: { useSchedule in
                    var p = project
                    p.usesSchedule = useSchedule
                    if useSchedule && p.schedule.isEmpty { p.schedule = [ScheduleWindow()] }
                    if p.mode != .off { p.mode = useSchedule ? .schedule : .on }
                    model.update(p)
                }
            )) {
                Text("Always").tag(false)
                Text("On a schedule").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if project.prefersSchedule {
                ScheduleEditor(project: project)
            }
        } header: {
            Text("When it's on")
        } footer: {
            Text(project.prefersSchedule
                 ? "Runs only inside these times while the switch is on. A window that ends before it starts runs past midnight."
                 : (project.kind == .app ? "Opens the app, and opens it again if it quits."
                                         : "Runs whenever the switch is on, and starts again after a crash or a restart."))
        }
    }

    // MARK: Settings

    private func settingsSection(_ project: Project) -> some View {
        Section("Settings") {
            if project.kind != .app {
                Picker("Type", selection: Binding(
                    get: { project.kind },
                    set: { kind in
                        var p = project
                        p.kind = kind
                        if kind == .command && p.command.isEmpty {
                            p.command = ProjectDetection.detect(folder: p.folderURL).command
                            if p.command.isEmpty { p.command = "python3 -m http.server $PORT" }
                            commandText = p.command
                        }
                        if kind == .site && p.port == 0 { p.port = model.nextFreePort(); portText = String(p.port) }
                        model.update(p)
                    }
                )) {
                    Text("Website (Hostbar serves the folder)").tag(ServerKind.site)
                    Text("Command (server, script, bot…)").tag(ServerKind.command)
                }
            }
            LabeledContent(project.kind == .app ? "App" : "Folder") {
                HStack {
                    Text(project.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([project.folderURL])
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            if project.kind == .command {
                LabeledContent("Command") {
                    HStack {
                        TextField("Command", text: $commandText, prompt: Text("npm run dev"))
                            .labelsHidden()
                            .font(.body.monospaced())
                            .onSubmit { applyCommand(project) }
                        if commandText != project.command {
                            Button("Apply") { applyCommand(project) }
                        }
                    }
                }
            }
            if project.kind != .app {
                LabeledContent("Port") {
                    HStack {
                        TextField("Port", text: $portText, prompt: Text(project.kind == .command ? "none" : "8080"))
                            .labelsHidden()
                            .frame(width: 80)
                            .multilineTextAlignment(.trailing)
                            .onSubmit { applyPort(project) }
                        if portText != (project.port > 0 ? String(project.port) : "") {
                            Button("Apply") { applyPort(project) }
                        }
                    }
                }
                if let portError {
                    Text(portError).foregroundStyle(.red).font(.callout)
                } else if project.kind == .command {
                    Text(project.hasPort
                         ? "Runs in the folder with your Terminal's PATH. PORT=\(String(project.port)) and HOST=0.0.0.0 are set; $PORT works in the command."
                         : "Runs in the folder with your Terminal's PATH. Leave the port empty for scripts, bots and workers.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if project.kind == .site {
                DisclosureGroup("Advanced") {
                    Toggle("Single-page app (serve index.html for unknown paths)", isOn: Binding(
                        get: { project.spaFallback },
                        set: { var p = project; p.spaFallback = $0; model.update(p) }
                    ))
                    Text("Proxy routes").font(.callout.weight(.medium)).padding(.top, 6)
                    ProxyEditor(project: project)
                    Text("Forward a path to another server, e.g. /api → http://192.168.1.50:8080, so the page can reach it without CORS problems.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func applyPort(_ project: Project) {
        let text = portText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty && project.kind == .command {
            var p = project
            p.port = 0
            model.update(p)
            portError = nil
            return
        }
        guard let port = Int(text) else { portError = "Enter a number."; return }
        guard port != project.port else { portError = nil; return }
        do {
            try model.validatePort(port, for: project.id)
            var p = project
            p.port = port
            model.update(p)
            portError = nil
        } catch {
            portError = error.localizedDescription
        }
    }

    private func applyCommand(_ project: Project) {
        var p = project
        p.command = commandText.trimmingCharacters(in: .whitespaces)
        if p.command.contains("$PORT") && p.port == 0 {
            p.port = model.nextFreePort()
            portText = String(p.port)
        }
        model.update(p)
    }
}

private struct QRPopover: View {
    let project: Project
    @Environment(AppModel.self) private var model

    var body: some View {
        let url = model.phoneURL(for: project)
        VStack(spacing: 10) {
            QRCodeView(text: url).frame(width: 180, height: 180)
            Text("Scan with your phone").font(.callout.weight(.medium))
            Text(url).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            let all = model.urls(for: project).filter { $0 != url && !$0.contains("localhost") }
            if !all.isEmpty {
                Divider()
                ForEach(all, id: \.self) { u in
                    Text(u).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .padding(16)
    }
}

struct LogsView: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(line.localizedCaseInsensitiveContains("error") ? Color.red : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .textSelection(.enabled)
                .padding(6)
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if lines.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
            }
            .onChange(of: lines.count) {
                proxy.scrollTo(lines.count - 1, anchor: .bottom)
            }
            .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
        }
    }
}
