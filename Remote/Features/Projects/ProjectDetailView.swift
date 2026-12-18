import SwiftUI

struct ProjectDetailView: View {
    let projectID: String
    @Environment(RemoteStore.self) private var store
    @State private var logs = ""

    var body: some View {
        if let project = store.project(projectID) {
            List {
                header(project)

                if project.state == "running", let url = store.url(for: project) {
                    Section {
                        Link(destination: url) {
                            Label("Open in Safari", systemImage: "safari")
                        }
                        ShareLink(item: url) {
                            Label("Share Link", systemImage: "square.and.arrow.up")
                        }
                    } footer: {
                        Text(url.absoluteString).font(.footnote.monospaced())
                    }
                }

                if project.isOn {
                    Section {
                        Button {
                            Task { await store.restart(project) }
                        } label: {
                            Label(project.isApp ? "Quit and Reopen" : "Restart", systemImage: "arrow.clockwise")
                        }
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
                    Text(project.prefersSchedule
                         ? "Runs only inside these times while the switch is on."
                         : (project.isApp ? "Opens the app, and opens it again if it quits." : "Runs whenever the switch is on, and starts again after a crash."))
                }

                Section("Details") {
                    LabeledContent("Type", value: project.kindTitle)
                    if project.hasPort {
                        LabeledContent("Port", value: String(project.port))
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
