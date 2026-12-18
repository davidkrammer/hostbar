import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct StatusDot: View {
    let state: ServerState
    var size: CGFloat = 9

    var color: Color {
        switch state {
        case .running: .green
        case .starting: .yellow
        case .waiting: .blue
        case .failed: .red
        case .stopped: .secondary.opacity(0.5)
        }
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: state == .running ? .green.opacity(0.6) : .clear, radius: 3)
            .accessibilityLabel(state.title)
    }
}

struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = Self.render(text) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(8)
                .background(.white, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    static func render(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Delete-type label: red icon and red text (house rule for destructive controls).
struct DestructiveLabel: View {
    let title: String
    var systemImage = "trash"

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(nsImage: Self.redSymbol(systemImage))
        }
        .foregroundStyle(.red)
    }

    static func redSymbol(_ name: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            .applying(.init(paletteColors: [.systemRed]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) ?? NSImage()
        // Draw into a plain bitmap so menus don't re-tint the icon.
        let bitmap = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
        bitmap.isTemplate = false
        return bitmap
    }
}

func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
