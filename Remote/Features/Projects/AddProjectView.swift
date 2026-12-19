import SwiftUI

/// Add a folder or a Mac app from the phone: browse the Mac, tap to add.
struct AddProjectView: View {
    let onAdded: (RemoteProject) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BrowseView(path: nil) { project in
                onAdded(project)
                dismiss()
            }
            .navigationDestination(for: String.self) { path in
                BrowseView(path: path) { project in
                    onAdded(project)
                    dismiss()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .softScrollEdges()
    }
}

private struct BrowseView: View {
    let path: String?
    let onAdded: (RemoteProject) -> Void
    @Environment(RemoteStore.self) private var store
    @State private var result: BrowseResult?
    @State private var errorMessage: String?
    @State private var adding: String?
    @State private var portText = ""
    @State private var addError: String?
    @FocusState private var portFocused: Bool

    var body: some View {
        List {
            if let result {
                if let places = result.places {
                    placesSection(places)
                } else {
                    folderSections(result)
                }
            } else if let errorMessage {
                ContentUnavailableView("Can't open this folder", systemImage: "folder.badge.questionmark", description: Text(errorMessage))
            }
        }
        .softScrollEdges()
        .overlay {
            if result == nil && errorMessage == nil { ProgressView() }
        }
        .navigationTitle(path == nil ? "Add to Hostbar" : (result?.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .disabled(adding != nil)
        .task(id: path) { await load() }
        // The list's alert can't show over this sheet.
        .alert("Couldn't add it", isPresented: Binding(get: { addError != nil }, set: { if !$0 { addError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(addError ?? "")
        }
    }

    private func placesSection(_ places: [BrowseResult.Place]) -> some View {
        Section {
            ForEach(places, id: \.path) { place in
                NavigationLink(value: place.path) {
                    Label(place.name, systemImage: symbol(for: place))
                }
            }
        } footer: {
            Text("Pick a project folder or a Mac app. Hostbar works out how to run it; you switch it on afterwards.")
        }
    }

    @ViewBuilder
    private func folderSections(_ result: BrowseResult) -> some View {
        let entries = result.entries ?? []
        if let folder = result.path, folder != "/Applications", result.parent != nil {
            Section {
                Button {
                    Task { await add(folder, port: Int(portText) ?? result.port) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: result.added == true ? "checkmark.circle.fill" : "plus.circle.fill")
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.added == true ? "Already in Hostbar" : "Add \"\(result.name ?? "this folder")\"")
                                .font(.body.weight(.semibold))
                            Text(describe(result.detected))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        if adding == folder { ProgressView() }
                    }
                }
                .disabled(result.added == true)
                if result.added != true, let port = result.port, port > 0 {
                    // The whole row edits the port, not just the number.
                    TextField("Port", text: $portText, prompt: Text(String(port)))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .focused($portFocused)
                        .padding(.leading, 60)
                        .overlay(alignment: .leading) {
                            Text("Port").allowsHitTesting(false)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { portFocused = true }
                }
            } footer: {
                if result.added != true, let port = result.port, port > 0 {
                    Text("The project's own port, or the next free one. Change it if you like.")
                }
            }
        }
        let apps = entries.filter(\.isApp)
        let folders = entries.filter { !$0.isApp }
        if !apps.isEmpty {
            Section("Apps") {
                ForEach(apps) { app in
                    Button {
                        Task { await add(app.path) }
                    } label: {
                        HStack(spacing: 12) {
                            PathIcon(path: app.path)
                            Text(app.name).foregroundStyle(.primary)
                            Spacer()
                            if adding == app.path {
                                ProgressView()
                            } else if app.added {
                                Text("Added").foregroundStyle(.secondary)
                            } else {
                                Image(systemName: "plus.circle").foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(app.added)
                }
            }
        }
        if !folders.isEmpty {
            Section("Folders") {
                ForEach(folders) { folder in
                    NavigationLink(value: folder.path) {
                        HStack {
                            Label(folder.name, systemImage: "folder")
                            if folder.added {
                                Spacer()
                                Text("Added").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        if entries.isEmpty && result.parent == nil {
            Text("Empty folder").foregroundStyle(.secondary)
        }
    }

    private func describe(_ detected: String?) -> String {
        guard let detected, !detected.isEmpty else { return "" }
        return detected == "Website" ? "Website · Hostbar serves the files" : "Runs " + detected
    }

    private func symbol(for place: BrowseResult.Place) -> String {
        switch place.name {
        case "Applications": "square.grid.3x3.fill"
        case "Home": "house"
        case "Desktop": "menubar.dock.rectangle"
        case "Documents": "doc"
        case "Downloads": "arrow.down.circle"
        default: "folder"
        }
    }

    private func load() async {
        do {
            result = try await store.browse(path)
            if let port = result?.port, port > 0 { portText = String(port) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add(_ path: String, port: Int? = nil) async {
        adding = path
        defer { adding = nil }
        do {
            let project = try await store.add(path: path, port: port.flatMap { $0 > 0 ? $0 : nil })
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onAdded(project)
        } catch {
            addError = error.localizedDescription
        }
    }
}

/// Finder icon of a file or app on the Mac.
private struct PathIcon: View {
    let path: String
    @Environment(RemoteStore.self) private var store

    var body: some View {
        Group {
            if let image = store.pathIcons[path] {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(.tertiarySystemFill))
            }
        }
        .frame(width: 32, height: 32)
        .task(id: path) { await store.loadPathIcon(path) }
    }
}
