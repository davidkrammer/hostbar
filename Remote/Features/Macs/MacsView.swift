import SwiftUI

/// Paired Macs: switch between them, pair another, remove one.
struct MacsView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var macToRemove: PairedMac?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.macs) { mac in
                        Button {
                            store.select(mac.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "desktopcomputer")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mac.name).foregroundStyle(.primary)
                                    Text(mac.hosts.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if mac.id == store.currentID {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(role: .destructive) { macToRemove = mac } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) { macToRemove = mac } label: {
                                DestructiveLabel(title: "Remove")
                            }
                        }
                    }
                } header: {
                    Text("Macs")
                }

                Section {
                    NavigationLink {
                        PairView { dismiss() }
                    } label: {
                        Label("Pair Another Mac", systemImage: "plus")
                    }
                }

                if let current = store.current {
                    Section {
                        Button(role: .destructive) { macToRemove = current } label: {
                            DestructiveLabel(title: "Remove \(current.name)")
                        }
                    } footer: {
                        Text("Away from home, Hostbar reaches your Mac through Tailscale when both devices are signed in to the same Tailscale account. At home the connection is plain HTTP inside your network, protected by the pairing token.")
                    }
                }
            }
            .softScrollEdges()
            .navigationTitle("Macs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Remove \(macToRemove?.name ?? "this Mac")?", isPresented: Binding(get: { macToRemove != nil }, set: { if !$0 { macToRemove = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    if let mac = macToRemove { store.remove(mac) }
                    macToRemove = nil
                    if store.macs.isEmpty { dismiss() }
                }
            } message: {
                Text("This iPhone forgets the Mac and its token. Nothing changes on the Mac.")
            }
        }
        .softScrollEdges()
    }
}
