import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            if isSandboxed {
                FolderSettings()
                    .tabItem { Label("Folders", systemImage: "folder") }
            }
            AgentSettings()
                .tabItem { Label("Agents", systemImage: "sparkles") }
        }
        .frame(width: 600, height: 440)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Toggle("Open Hostbar at login", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            Text("Projects set to On, or inside a schedule window, start again automatically when Hostbar opens. Closing the window keeps the servers running in the menu bar.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct FolderSettings: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                if model.folders.isEmpty {
                    Text("No folders yet").foregroundStyle(.secondary)
                }
                ForEach(model.folders) { folder in
                    HStack {
                        Image(systemName: "folder")
                        Text(folder.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle.fill") { model.removeAllowedFolder(folder.id) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                    }
                }
                Button("Add Folder…", systemImage: "plus") { pick() }
                    .buttonStyle(.borderless)
            } header: {
                Text("Allowed folders")
            } footer: {
                Text("Agents and the CLI can add projects anywhere inside these folders, e.g. ~/Random Projects. Folders you drag into Hostbar work without this.")
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Allow"
        panel.message = "Choose folders that agents may add projects from"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            do { try model.addAllowedFolder(url) } catch { self.error = error.localizedDescription }
        }
    }
}

private struct AgentSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showToken = false
    @State private var portText = ""
    @State private var portError: String?
    @State private var confirmNewToken = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: model.controlStatus)
                LabeledContent("MCP URL") {
                    HStack {
                        Text(model.mcpURL).font(.body.monospaced()).textSelection(.enabled)
                        Button("Copy", systemImage: "doc.on.doc") { copyToPasteboard(model.mcpURL) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                LabeledContent("Token") {
                    HStack {
                        Text(showToken ? model.settings.token : String(repeating: "•", count: 16))
                            .font(.body.monospaced()).textSelection(.enabled).lineLimit(1)
                        Button(showToken ? "Hide" : "Show") { showToken.toggle() }.buttonStyle(.borderless)
                        Button("Copy", systemImage: "doc.on.doc") { copyToPasteboard(model.settings.token) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                LabeledContent("Port") {
                    HStack {
                        TextField("Port", text: $portText).labelsHidden().frame(width: 80).multilineTextAlignment(.trailing)
                            .onSubmit(applyPort)
                        if portText != String(model.settings.controlPort) { Button("Apply", action: applyPort) }
                    }
                }
                if let portError { Text(portError).foregroundStyle(.red) }
            } header: {
                Text("Agent access (MCP)")
            } footer: {
                Text("Only reachable from this Mac (127.0.0.1). Every request needs the token.")
            }
            Section("Connect an agent") {
                Button("Copy Claude Code command", systemImage: "terminal") {
                    copyToPasteboard("claude mcp add --scope user --transport http hostbar \(model.mcpURL) --header \"Authorization: Bearer \(model.settings.token)\"")
                }
                Button("Copy MCP JSON config", systemImage: "curlybraces") {
                    copyToPasteboard("""
                    {"mcpServers":{"hostbar":{"type":"http","url":"\(model.mcpURL)","headers":{"Authorization":"Bearer \(model.settings.token)"}}}}
                    """)
                }
                Button("Copy CLI setup command", systemImage: "apple.terminal") {
                    copyToPasteboard("hostbar setup \(model.mcpURL) \(model.settings.token)")
                }
                Text("Run it once in Terminal; the `hostbar` CLI then saves the URL and token in ~/.config/hostbar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("New Token…") { confirmNewToken = true }
            } footer: {
                Text("Connected agents need the new token afterwards.")
            }
        }
        .formStyle(.grouped)
        .onAppear { portText = String(model.settings.controlPort) }
        .alert("Create a new token?", isPresented: $confirmNewToken) {
            Button("Cancel", role: .cancel) {}
            Button("New Token", role: .destructive) { model.regenerateToken() }
        } message: {
            Text("Agents using the old token lose access until you update them.")
        }
    }

    private func applyPort() {
        guard let port = Int(portText) else { portError = "Enter a number."; return }
        do { try model.setControlPort(port); portError = nil } catch { portError = error.localizedDescription }
    }
}
