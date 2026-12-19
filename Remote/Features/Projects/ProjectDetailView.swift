import SwiftUI

struct ProjectDetailView: View {
    let projectID: String
    @Environment(RemoteStore.self) private var store
    @State private var logs = ""
    @State private var confirmRemove = false
    @State private var editingPort = false
    @State private var portText = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let project = store.project(projectID) {
            List {
                header(project)

                let addresses = store.addresses(for: project)
                if project.state == "running", !addresses.isEmpty {
                    Section {
                        ForEach(addresses, id: \.self) { address in
                            AddressRow(address: address)
                        }
                    } header: {
                        Text("Open in Safari")
                    } footer: {
                        Text(addresses.contains { $0.title == "Tailscale" }
                             ? "Name and IP address work on your home network, Tailscale works anywhere."
                             : "Tap to open, touch and hold to copy.")
                    }
                }

                Section {
                    Picker("Runs", selection: Binding(
                        get: { project.prefersSchedule },
                        set: { uses in Task { await store.setUsesSchedule(project, uses) } }
                    )) {
                        Text("Always").tag(false)
                        Text("On a schedule").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())

                    if project.prefersSchedule {
                        ForEach(Array(project.windows.enumerated()), id: \.offset) { _, window in
                            HStack {
                                Text(ScheduleText.days(window.days))
                                Spacer()
                                Text("\(window.start) – \(window.end)")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        NavigationLink {
                            ScheduleEditView(project: project)
                        } label: {
                            Label("Edit Schedule", systemImage: "calendar")
                        }
                    }
                } header: {
                    Text("When it's on")
                } footer: {
                    if project.prefersSchedule {
                        Text("Runs only inside these times while the switch is on.")
                    }
                }

                Section("Details") {
                    if project.hasPort {
                        Button {
                            portText = String(project.port)
                            editingPort = true
                        } label: {
                            LabeledContent("Port") {
                                HStack(spacing: 6) {
                                    Text(String(project.port)).monospacedDigit()
                                    Image(systemName: "pencil").font(.footnote)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Port \(project.port)")
                        .accessibilityHint("Change the port")
                    }
                    if let command = project.command, !command.isEmpty {
                        LabeledContent("Command") {
                            Text(command).font(.footnote.monospaced()).multilineTextAlignment(.trailing)
                        }
                    }
                    LabeledContent(project.isApp ? "App" : "Folder") {
                        Text(project.path)
                            .font(.footnote)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Section("Log") {
                    if logs.isEmpty {
                        Text("Nothing yet").foregroundStyle(.secondary)
                    } else {
                        Text(logs)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .softScrollEdges()
            .navigationTitle(project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        if project.isOn {
                            Button(project.isApp ? "Quit and Reopen" : "Restart", systemImage: "arrow.clockwise") {
                                Task { await store.restart(project) }
                            }
                        }
                        Button(role: .destructive) { confirmRemove = true } label: {
                            DestructiveLabel(title: "Remove from Hostbar")
                        }
                    }
                }
            }
            .alert("Port", isPresented: $editingPort) {
                TextField("Port", text: $portText).keyboardType(.numberPad)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    if let port = Int(portText), port != project.port {
                        Task { await store.setPort(project, port) }
                    }
                }
            } message: {
                Text(project.isOn ? "Between 1024 and 65535. The server restarts on the new port." : "Between 1024 and 65535.")
            }
            .alert("Remove \(project.name)?", isPresented: $confirmRemove) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    Task {
                        await store.removeProject(project)
                        dismiss()
                    }
                }
            } message: {
                Text(project.isApp ? "Hostbar on your Mac stops managing it. The app stays installed." : "Its server stops. The folder stays on the Mac.")
            }
            .task(id: projectID) {
                while !Task.isCancelled {
                    if let current = store.project(projectID), let text = await store.logs(current) {
                        logs = text.split(separator: "\n").suffix(40).joined(separator: "\n")
                    }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        } else {
            ContentUnavailableView("Project removed", systemImage: "questionmark.folder")
        }
    }

    private func header(_ project: RemoteProject) -> some View {
        Section {
            HStack(spacing: 14) {
                RemoteIcon(project: project, size: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text(project.name)
                        .font(.title3.bold())
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        StatusDot(state: project.state)
                        Text(project.statusText)
                            .font(.subheadline)
                            .foregroundStyle(project.state == "failed" ? Color.red : Color.secondary)
                            .lineLimit(3)
                    }
                }
                Spacer(minLength: 8)
                Toggle("On", isOn: Binding(
                    get: { project.isOn },
                    set: { on in Task { await store.setOn(project, on) } }
                ))
                .labelsHidden()
            }
            .padding(.vertical, 6)
        }
    }
}

enum ScheduleText {
    static let order = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    static let short = ["mon": "Mo", "tue": "Tu", "wed": "We", "thu": "Th", "fri": "Fr", "sat": "Sa", "sun": "Su"]

    /// "Mon–Fri", "Sat, Sun", "Every day".
    static func days(_ keys: [String]) -> String {
        let set = Set(keys)
        if set.count == 7 { return "Every day" }
        if set == ["mon", "tue", "wed", "thu", "fri"] { return "Mon–Fri" }
        if set == ["sat", "sun"] { return "Weekend" }
        return order.filter(set.contains).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: ", ")
    }
}

/// One way to reach the project: tap opens Safari, the button shares, touch and hold copies.
private struct AddressRow: View {
    let address: ProjectAddress

    var body: some View {
        HStack(spacing: 12) {
            Link(destination: address.url) {
                HStack(spacing: 12) {
                    Image(systemName: "safari")
                        .font(.title3)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(address.display)
                            .font(.callout.monospaced())
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(address.title)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Open \(address.display) in Safari")
            .accessibilityHint(address.title)

            ShareLink(item: address.url) {
                Image(systemName: "square.and.arrow.up")
                    .font(.body)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Share \(address.display)")
        }
        .buttonStyle(.borderless)
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.url = address.url }
            ShareLink(item: address.url)
            Link(destination: address.url) { Label("Open in Safari", systemImage: "safari") }
        }
    }
}
