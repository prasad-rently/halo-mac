import AppKit

/// F-059. Replaces the old shell action: `networksetup -getairportnetwork` reports
/// "not associated" on current macOS even when connected.
enum WiFiPasswordAction: ActionFeature {
    static var actions: [ActionItem] {
        [.native("wifi.password", "Show Wi-Fi Password",
                 "Copy the saved password of the current Wi-Fi network",
                 icon: "wifi.circle.fill", color: "#00d4e8",
                 keywords: ["wifi password", "wi-fi password", "wifi key", "network password"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        guard let ssid = await WiFiSupport.currentOrPickedSSID() else {
            return context.finish(false, "No Wi-Fi network found.")
        }
        context.log("Network: \(ssid)")
        context.log("macOS may ask for an administrator password.")
        guard let password = await WiFiSupport.savedPassword(for: ssid) else {
            return context.finish(false, "Could not read a saved password (cancelled, open network, or not saved).")
        }
        // Marked concealed so clipboard history never records it.
        ClipboardPrivacy.writeConcealed(password)
        context.finish(true, "✓ Password copied to the clipboard.")
    }
}
