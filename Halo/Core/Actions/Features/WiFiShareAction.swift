import AppKit
import SwiftUI

/// F-060. A QR code that phones scan to join the current network.
enum WiFiShareAction: ActionFeature {
    static var actions: [ActionItem] {
        [.native("wifi.share", "Share Wi-Fi as QR Code",
                 "Show a code that phones scan to join this network",
                 icon: "qrcode", color: "#00d4e8",
                 keywords: ["share wifi", "wifi qr", "guest wifi", "airdrop wifi"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        guard let ssid = await WiFiSupport.currentOrPickedSSID() else {
            return context.finish(false, "No Wi-Fi network found.")
        }
        context.log("Network: \(ssid). macOS may ask for an administrator password.")
        let password = await WiFiSupport.savedPassword(for: ssid)
        ActionPanel.show("Share Wi-Fi") { WiFiShareView(ssid: ssid, password: password ?? "") }
        context.finish(true, password == nil
            ? "Type the password in the panel to make the code."
            : "✓ Code ready.")
    }
}

private struct WiFiShareView: View {
    let ssid: String
    @State var password: String

    var body: some View {
        let image = WiFiSupport.qrImage(WiFiCredentials(ssid: ssid, password: password).qrPayload)
        VStack(spacing: 12) {
            Text(ssid).font(.headline)
            if let image {
                Image(nsImage: image).interpolation(.none).padding(12).background(Color.white)
            }
            SecureField("Password (leave empty for an open network)", text: $password)
            HStack {
                Button("AirDrop the code") {
                    guard let image else { return }
                    NSSharingService(named: .sendViaAirDrop)?.perform(withItems: [image])
                }
                Button("Copy image") {
                    guard let image else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                }
            }
            Text("Anyone who sees this code can join the network.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 320)
    }
}
