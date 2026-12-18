import SwiftUI

@main
struct HostbarRemoteApp: App {
    @State private var store = RemoteStore()
    @State private var badLink = false

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .softScrollEdges()
                .onOpenURL { url in
                    if let info = PairingInfo(link: url.absoluteString) {
                        store.pair(info)
                    } else {
                        badLink = true
                    }
                }
                .alert("This link can't pair a Mac", isPresented: $badLink) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Open Hostbar › Settings › iPhone on your Mac and use the code shown there.")
                }
        }
    }
}

struct RootView: View {
    @Environment(RemoteStore.self) private var store

    var body: some View {
        if store.macs.isEmpty {
            NavigationStack {
                PairView()
            }
            .softScrollEdges()
        } else {
            ProjectListView()
        }
    }
}
