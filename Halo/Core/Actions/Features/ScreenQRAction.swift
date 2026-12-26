import AppKit
import SwiftUI

/// F-066. Read a QR code that is on screen.
enum ScreenQRAction: ActionFeature {
    static var actions: [ActionItem] {
        [.native("screen.qr", "Scan QR Code on Screen",
                 "Select a code and copy what it says",
                 icon: "viewfinder", color: "#b06cff",
                 keywords: ["qr", "scan code", "read qr", "barcode"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        guard let image = await ScreenReading.captureSelection() else {
            return context.finish(true, "Nothing selected.")
        }
        guard let content = ScreenReading.qrStrings(in: image).first else {
            return context.finish(false, "No QR code found in that area.")
        }
        if content.uppercased().hasPrefix("WIFI:") {
            return context.finish(true, "That is a Wi-Fi code. Use \"Join Wi-Fi from QR Code\".")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        if let url = webURL(content) {
            // Never opened without asking: a code can point anywhere.
            ActionPanel.show("QR code") {
                VStack(spacing: 10) {
                    Text(content).textSelection(.enabled).lineLimit(4)
                    HStack {
                        Button("Close") { ActionPanel.close() }
                        Button("Open link") { NSWorkspace.shared.open(url); ActionPanel.close() }
                    }
                }.frame(width: 360)
            }
        }
        context.finish(true, "✓ Copied the code's content.")
    }

    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return url
    }
}
