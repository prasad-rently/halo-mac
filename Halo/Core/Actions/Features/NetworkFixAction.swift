import Foundation
import SwiftUI

/// F-070. Turn Wi-Fi off and on, then check that the internet answers.
enum NetworkFixAction: ActionFeature {
    static var actions: [ActionItem] {
        [.native("network.fix", "Reset Wi-Fi Connection",
                 "Turn Wi-Fi off and on, then test the connection",
                 icon: "wifi.exclamationmark", color: "#00d4e8",
                 keywords: ["fix network", "restart wifi", "no internet", "reconnect"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        ActionPanel.show("Reset Wi-Fi") {
            VStack(spacing: 10) {
                Text("Wi-Fi will drop for a few seconds. Calls and downloads are interrupted.")
                HStack {
                    Button("Cancel") { ActionPanel.close(); context.finish(true, "Cancelled.") }
                    Button("Reset Wi-Fi") { ActionPanel.close(); Task { await reset(context) } }
                }
            }.frame(width: 340)
        }
    }

    private static func power(_ on: Bool, _ interface: String) async -> Bool {
        await Task.detached {
            ShellReader.run("/usr/sbin/networksetup",
                            ["-setairportpower", interface, on ? "on" : "off"]).succeeded
        }.value
    }

    private static func reset(_ context: ActionContext) async {
        let interface = WiFiSupport.interfaceName
        context.log("Turning Wi-Fi off…")
        guard await power(false, interface) else { return context.finish(false, "Could not turn Wi-Fi off.") }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        context.log("Turning Wi-Fi on…")
        guard await power(true, interface) else { return context.finish(false, "Could not turn Wi-Fi back on.") }
        let probe = URL(string: "https://captive.apple.com/hotspot-detect.html")!
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            var request = URLRequest(url: probe, cachePolicy: .reloadIgnoringLocalCacheData)
            request.timeoutInterval = 4
            if let (_, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                return context.finish(true, "✓ Wi-Fi is back and the internet answers.")
            }
        }
        context.finish(false, "Wi-Fi is on, but the internet did not answer within 20 seconds.")
    }
}
