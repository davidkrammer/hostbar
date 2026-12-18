import AppKit
import SwiftUI

struct ProjectDetailView: View {
    let projectID: UUID
    @Environment(AppModel.self) private var model

    @State private var portText = ""
    @State private var portError: String?
    @State private var commandText = ""
    @State private var confirmRemove = false

    var body: some View {
        if let project = model.project(projectID) {
            let runtime = model.runtime[projectID] ?? ProjectRuntime()
            Form {
                header(project, runtime)
                runSection(project)
                if runtime.state == .running || project.mode != .off { openSection(project) }
                serverSection(project)
                if project.kind == .site {
                    Section {
                        ProxyEditor(project: project)
                    } header: {
                        Text("Proxy routes")
                    } footer: {
                        Text("Forward a path to another server, e.g. /api → http://192.168.1.50:8080. The page then reaches that device or API through Hostbar, without CORS problems.")
                    }
                }
                Section {
                    LogsView(lines: runtime.logs)
                        .frame(height: 220)
                } header: {
                    HStack {
                        Text("Log")
                        Spacer()
                        Text("\(runtime.requestCount) requests").foregroundStyle(.secondary).monospacedDigit()
                        Button("Clear") { model.clearLogs(projectID) }
                            .buttonStyle(.borderless)
                    }
                }
                Section {
                    Button(role: .destructive) { confirmRemove = true } label: {
                        DestructiveLabel(title: "Remove Project")
                    }
                    .buttonStyle(.borderless)
                } footer: {
                    Text("Removes it from Hostbar. The folder and its files stay untouched.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(project.name)
            .navigationSubtitle(project.path)
            .onAppear {
                portText = String(project.port)
                commandText = project.command
            }
            .alert("Remove \(project.name)?", isPresented: $confirmRemove) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { model.remove(projectID) }
            } message: {
                Text("Its server stops. The folder stays on disk.")
            }
        }
    }

    // MARK: Sections

    private func header(_ project: Project, _ runtime: ProjectRuntime) -> some View {
        Section {
            TextField("Name", text: Binding(
                get: { project.name },
                set: { var p = project; p.name = $0; model.update(p) }
            ))
            LabeledContent("Folder") {
                HStack {
                    Text(project.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([project.folderURL])
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    StatusDot(state: runtime.state)
                    Text(runtime.state.title)
                        .foregroundStyle({ if case .failed = runtime.state { return Color.red } else { return Color.primary } }())
                        .lineLimit(2)
                    if let started = runtime.startedAt, runtime.state == .running {
                        Text("since \(started.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                    }
                    if project.mode != .off {
                        Button("Restart", systemImage: "arrow.clockwise") { model.restart(projectID) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Restart server")
                    }
                }
            }
        }
    }

    private func runSection(_ project: Project) -> some View {
        Section {
            Picker("Run", selection: Binding(
                get: { project.mode },
                set: { mode in
                    var p = project
                    if mode == .schedule && p.schedule.isEmpty { p.schedule = [ScheduleWindow()] }
                    p.mode = mode
                    model.update(p)
                }
            )) {
                ForEach(RunMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if project.mode == .schedule {
                ScheduleEditor(project: project)
            }
        } header: {
            Text("Run")
        } footer: {
            switch project.mode {
            case .off: Text("The server is off.")
            case .on: Text("Runs now and starts again when Hostbar launches.")
            case .schedule: Text("Runs only inside these windows. A window that ends before it starts runs past midnight.")
            }
        }
    }

    private func openSection(_ project: Project) -> some View {
        Section("Open") {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.urls(for: project), id: \.self) { url in
                        HStack {
                            Text(url).font(.body.monospaced()).textSelection(.enabled)
                            Spacer()
                            Button("Copy", systemImage: "doc.on.doc") { copyToPasteboard(url) }
                                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy")
                            Button("Open", systemImage: "safari") {
                                if let u = URL(string: url) { NSWorkspace.shared.open(u) }
                            }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Open in browser")
                        }
                    }
                }
                VStack(spacing: 4) {
                    QRCodeView(text: model.phoneURL(for: project))
                        .frame(width: 120, height: 120)
                    Text("Scan with your phone").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func serverSection(_ project: Project) -> some View {
        Section("Server") {
            if !isSandboxed || project.kind == .command {
            Picker("Type", selection: Binding(
                get: { project.kind },
                set: { kind in
                    var p = project
                    p.kind = kind
                    if kind == .command && p.command.isEmpty {
                        p.command = AppModel.detect(folder: p.folderURL).command
                        if p.command.isEmpty { p.command = "python3 -m http.server $PORT" }
                        commandText = p.command
                    }
                    model.update(p)
                }
            )) {
                ForEach(ServerKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            }
            LabeledContent("Port") {
                HStack {
                    TextField("Port", text: $portText)
                        .labelsHidden()
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                        .onSubmit { applyPort(project) }
                    if portText != String(project.port) {
                        Button("Apply") { applyPort(project) }
                    }
                }
            }
            if let portError {
                Text(portError).foregroundStyle(.red).font(.callout)
            }
            if project.kind == .site {
                Toggle("Single-page app fallback", isOn: Binding(
                    get: { project.spaFallback },
                    set: { var p = project; p.spaFallback = $0; model.update(p) }
                ))
                .help("Serve index.html for unknown paths without a file extension")
            } else {
                LabeledContent("Command") {
                    HStack {
                        TextField("Command", text: $commandText, prompt: Text("python3 server.py"))
                            .labelsHidden()
                            .font(.body.monospaced())
                            .onSubmit { applyCommand(project) }
                        if commandText != project.command {
                            Button("Apply") { applyCommand(project) }
                        }
                    }
                }
                Text(isSandboxed ? AppModel.commandUnavailable : "Runs in the project folder with PORT and HOST set. Your server should listen on $PORT.")
                    .font(.caption).foregroundStyle(isSandboxed ? Color.red : Color.secondary)
            }
        }
    }

    private func applyPort(_ project: Project) {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)) else {
            portError = "Enter a number."
            return
        }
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
        model.update(p)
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
                            .foregroundStyle(line.contains("Error") || line.contains("→ 5") ? Color.red : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .textSelection(.enabled)
                .padding(6)
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if lines.isEmpty { Text("No log yet").foregroundStyle(.secondary) }
            }
            .onChange(of: lines.count) {
                proxy.scrollTo(lines.count - 1, anchor: .bottom)
            }
            .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
        }
    }
}
