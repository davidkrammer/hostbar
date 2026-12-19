import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            PhoneSettings()
                .tabItem { Label("iPhone", systemImage: "iphone") }
            AgentSettings()
                .tabItem { Label("Agents", systemImage: "sparkles") }
        }
        .frame(width: 620, height: 520)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    private let updater = Updater.shared
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

    var body: some View {
        Form {
            Toggle("Open Hostbar at login", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            Text("Everything that is switched on starts again when Hostbar opens. Closing the window keeps it all running from the menu bar. Quitting Hostbar stops its servers and commands; Mac apps keep running.")
                .font(.callout).foregroundStyle(.secondary)

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecks },
                    set: { updater.setAutomaticallyChecks($0) }
                ))
                LabeledContent("Version \(Self.version)") {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheck)
                }
            }
        }
        .formStyle(.grouped)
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
                Text(model.remoteAccess ? "Reachable from this Mac and, for the iPhone app, from your network and Tailscale. Every request needs the token." : "Only reachable from this Mac (127.0.0.1). Every request needs the token.")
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

private struct PhoneSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Toggle("Allow the iPhone app to connect", isOn: Binding(
                    get: { model.remoteAccess },
                    set: { model.setRemoteAccess($0) }
                ))
            } footer: {
                Text("Hostbar for iPhone can switch projects on and off, change schedules and read logs. Pairing gives the iPhone a secret token, so only devices you pair can connect.")
            }
            if model.remoteAccess {
                Section("Pair your iPhone") {
                    HStack(alignment: .top, spacing: 18) {
                        QRCodeView(text: model.pairingLink)
                            .frame(width: 170, height: 170)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Open Hostbar on your iPhone and scan this code.").font(.callout.weight(.medium))
                            Text("The code contains this Mac's addresses and the access token. Don't share it.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Copy Pairing Link", systemImage: "link") { copyToPasteboard(model.pairingLink) }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    let lan = NetworkInfo.lanAddresses()
                    let tailscale = NetworkInfo.tailscaleAddresses()
                    LabeledContent("Home network", value: lan.isEmpty ? "Not connected" : lan.joined(separator: ", "))
                    LabeledContent("Tailscale", value: tailscale.isEmpty ? "Not running" : tailscale.joined(separator: ", "))
                    if let host = NetworkInfo.localHostName() {
                        LabeledContent("Name", value: host)
                    }
                    LabeledContent("Port", value: String(model.settings.controlPort))
                } header: {
                    Text("Addresses")
                } footer: {
                    Text("At home the iPhone connects over your network. Away from home it works through Tailscale: install it on the Mac and the iPhone and sign in to the same account. Tailscale traffic is encrypted; on your home network the connection is plain HTTP, so only pair on networks you trust.")
                }
            }
        }
        .formStyle(.grouped)
    }
}
