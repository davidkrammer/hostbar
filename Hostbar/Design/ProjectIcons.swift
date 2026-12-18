import AppKit
import SwiftUI

/// Finds an icon for each project: a custom one, the app's own icon, or the site's
/// favicon/logo. Projects without one get a symbol for their kind.
@MainActor
enum ProjectIcons {
    private static var cache: [String: NSImage?] = [:]

    /// Files checked in a project folder, best first.
    static let candidates = [
        "favicon.svg", "favicon.png", "apple-touch-icon.png", "icon.svg", "icon.png", "logo.svg", "logo.png", "favicon.ico",
        "public/favicon.svg", "public/favicon.png", "public/apple-touch-icon.png", "public/icon.svg", "public/icon.png",
        "public/logo.svg", "public/logo.png", "public/favicon.ico",
        "static/favicon.svg", "static/favicon.png", "static/favicon.ico",
        "app/icon.svg", "app/icon.png", "app/apple-icon.png", "app/favicon.ico",
        "src/app/icon.svg", "src/app/icon.png", "src/app/apple-icon.png", "src/app/favicon.ico",
        "assets/icon.png", "assets/logo.png", "images/icon.png", "img/icon.png",
    ]

    static func image(for p: Project) -> NSImage? {
        let key = "\(p.id)|\(p.path)|\(p.customIcon ?? "")|\(p.kind.rawValue)"
        if let hit = cache[key] { return hit }
        let image = load(p)
        cache[key] = image
        return image
    }

    private static func load(_ p: Project) -> NSImage? {
        if let file = p.customIcon, let image = NSImage(contentsOf: AppModel.iconsFolder.appendingPathComponent(file)) {
            return image
        }
        if p.kind == .app { return NSWorkspace.shared.icon(forFile: p.path) }
        let fm = FileManager.default
        for name in candidates {
            let url = p.folderURL.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path), let image = NSImage(contentsOf: url), image.size.width >= 16 { return image }
        }
        return xcodeAppIcon(in: p.folderURL)
    }

    /// The largest PNG of an Xcode asset catalog's AppIcon, a level or two deep.
    private static func xcodeAppIcon(in folder: URL) -> NSImage? {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        for case let url as URL in walker {
            if walker.level > 3 { walker.skipDescendants(); continue }
            if ["node_modules", "build", "DerivedData", ".build", "Pods"].contains(url.lastPathComponent) { walker.skipDescendants(); continue }
            guard url.lastPathComponent == "AppIcon.appiconset" else { continue }
            let pngs = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey]))?
                .filter { $0.pathExtension == "png" } ?? []
            let biggest = pngs.max { size(of: $0) < size(of: $1) }
            return biggest.flatMap { NSImage(contentsOf: $0) }
        }
        return nil
    }

    private static func size(of url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    static func symbol(for p: Project) -> String {
        switch p.kind {
        case .site: return "globe"
        case .app: return "app.dashed"
        case .command:
            let c = p.command.lowercased()
            if ["npm", "pnpm", "yarn", "bun", "node", "npx", "deno"].contains(where: { c.hasPrefix($0) }) { return "shippingbox.fill" }
            if c.contains("python") || c.contains("uvicorn") || c.contains("flask") { return "chevron.left.forwardslash.chevron.right" }
            return "terminal.fill"
        }
    }

    static func tint(for p: Project) -> Color {
        let palette: [Color] = [.blue, .green, .orange, .pink, .purple, .teal, .indigo, .red, .mint, .cyan]
        let hash = p.name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return palette[hash % palette.count]
    }

    static func invalidate() { cache.removeAll() }

    /// PNG of the project's icon (or its symbol on a coloured tile) for the iPhone app.
    static func png(for p: Project, size: CGFloat = 128) -> Data? {
        if let image = image(for: p) { return pngData(image, size: size) }
        let renderer = ImageRenderer(content: ProjectIconView(project: p, size: size))
        renderer.scale = 1
        return renderer.nsImage.flatMap { pngData($0, size: size) }
    }

    static func pngData(_ image: NSImage, size: CGFloat) -> Data? {
        let pixels = Int(size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let s = image.size
        let scale = min(size / max(s.width, 1), size / max(s.height, 1))
        let w = s.width * scale, h = s.height * scale
        image.draw(in: NSRect(x: (size - w) / 2, y: (size - h) / 2, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

/// A project's icon: its own image, or a symbol on a soft coloured tile.
struct ProjectIconView: View {
    let project: Project
    var size: CGFloat = 28
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        let _ = model?.iconVersion
        Group {
            if let image = ProjectIcons.image(for: project) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: project.kind == .app ? 0 : size * 0.22, style: .continuous))
            } else {
                let tint = ProjectIcons.tint(for: project)
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(tint.gradient)
                    .overlay {
                        Image(systemName: ProjectIcons.symbol(for: project))
                            .font(.system(size: size * 0.48, weight: .semibold))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: size, height: size)
    }
}
