import SwiftUI
import UIKit

struct StatusDot: View {
    let state: String
    var size: CGFloat = 9

    private var color: Color {
        switch state {
        case "running": .green
        case "starting": .yellow
        case "waiting": .blue
        case "failed": .red
        default: Color(.tertiaryLabel)
        }
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: state == "running" ? .green.opacity(0.6) : .clear, radius: 3)
    }
}

/// The project's icon, loaded from the Mac, with a symbol while it loads.
struct RemoteIcon: View {
    let project: RemoteProject
    var size: CGFloat = 44
    @Environment(RemoteStore.self) private var store

    private var symbol: String {
        switch project.kind {
        case "site": "globe"
        case "app": "app.dashed"
        default: "terminal.fill"
        }
    }

    var body: some View {
        Group {
            if let image = store.icons[project.id] {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                    .overlay(Image(systemName: symbol).font(.system(size: size * 0.42)).foregroundStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .task(id: project.id) { await store.loadIcon(project) }
        .accessibilityHidden(true)
    }
}

/// Small app mark: the Hostbar H with its green knob on a dark tile.
struct HostbarMark: View {
    var size: CGFloat = 96

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.19), Color(white: 0.04)], startPoint: .top, endPoint: .bottom))
            .overlay(Image("Mark").resizable().scaledToFit().padding(size * 0.2))
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .accessibilityHidden(true)
    }
}

/// Delete-type label: red icon and red text, also inside menus (house rule).
/// iOS menus re-tint symbol images, so the symbol is drawn into a plain bitmap first.
struct DestructiveLabel: View {
    let title: String
    var systemImage = "trash"

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(uiImage: Self.redSymbol(systemImage))
        }
        .foregroundStyle(.red)
    }

    static func redSymbol(_ name: String) -> UIImage {
        let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        guard let symbol = UIImage(systemName: name, withConfiguration: config)?
            .withTintColor(.systemRed, renderingMode: .alwaysOriginal) else { return UIImage() }
        let bitmap = UIGraphicsImageRenderer(size: symbol.size).image { _ in
            symbol.draw(in: CGRect(origin: .zero, size: symbol.size))
        }
        return bitmap.withRenderingMode(.alwaysOriginal)
    }
}

extension View {
    /// Soft scroll edges (the iOS 26 look) on every scroll view, list and form.
    func softScrollEdges() -> some View {
        scrollEdgeEffectStyle(.soft, for: .all)
    }
}
