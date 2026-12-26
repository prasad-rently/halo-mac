import AppKit
import CoreImage.CIFilterBuiltins
import CoreLocation
import CoreWLAN
import SwiftUI

/// A network as carried in the standard `WIFI:` QR payload.
struct WiFiCredentials: Equatable {
    var ssid: String
    var password: String
    var security: String = "WPA"   // WPA, WEP or nopass
    var hidden: Bool = false

    var qrPayload: String {
        func esc(_ s: String) -> String {
            s.reduce(into: "") { out, c in
                if "\\;,:\"".contains(c) { out.append("\\") }
                out.append(c)
            }
        }
        let type = password.isEmpty ? "nopass" : security
        return "WIFI:T:\(type);S:\(esc(ssid));P:\(esc(password));\(hidden ? "H:true;" : "");"
    }

    init(ssid: String, password: String, security: String = "WPA", hidden: Bool = false) {
        self.ssid = ssid; self.password = password; self.security = security; self.hidden = hidden
    }

    init?(payload: String) {
        guard payload.uppercased().hasPrefix("WIFI:") else { return nil }
        var fields: [String: String] = [:]
        var current = "", escaped = false
        func commit() {
            if let colon = current.firstIndex(of: ":") {
                fields[current[..<colon].uppercased()] = String(current[current.index(after: colon)...])
            }
            current = ""
        }
        for c in payload.dropFirst(5) {
            if escaped { current.append(c); escaped = false }
            else if c == "\\" { escaped = true }
            else if c == ";" { commit() }
            else { current.append(c) }
        }
        commit()
        guard let name = fields["S"], !name.isEmpty else { return nil }
        self.init(ssid: name, password: fields["P"] ?? "",
                  security: fields["T"].flatMap { $0.isEmpty ? nil : $0 } ?? "nopass",
                  hidden: fields["H"]?.lowercased() == "true")
    }
}

@MainActor
enum WiFiSupport {
    private static let location = CLLocationManager()

    static var interfaceName: String { CWWiFiClient.shared().interface()?.interfaceName ?? "en0" }

    /// macOS hides the network name without location access, so ask once and wait briefly.
    static func currentSSID() async -> String? {
        if let name = CWWiFiClient.shared().interface()?.ssid() { return name }
        guard location.authorizationStatus == .notDetermined else { return nil }
        location.requestWhenInUseAuthorization()
        for _ in 0..<60 where location.authorizationStatus == .notDetermined {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return CWWiFiClient.shared().interface()?.ssid()
    }

    /// The current network, or one the user picks from the saved list when macOS will not say.
    static func currentOrPickedSSID() async -> String? {
        if let name = await currentSSID() { return name }
        let interface = interfaceName
        let listing = await Task.detached {
            ShellReader.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", interface]).standardOutput
        }.value
        let names = listing.split(separator: "\n").dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return nil }
        return await choose("Which network?", from: names,
                            note: "macOS did not say which network you are on. Turn on Location Services for Halo to skip this.")
    }

    /// Reads the saved password. macOS shows its own administrator prompt.
    static func savedPassword(for ssid: String) async -> String? {
        let result = await Task.detached {
            ShellReader.run("/usr/bin/security",
                            ["find-generic-password", "-D", "AirPort network password", "-a", ssid, "-w"],
                            timeout: 120)
        }.value
        guard result.succeeded else { return nil }
        let password = result.standardOutput.trimmingCharacters(in: .newlines)
        return password.isEmpty ? nil : password
    }

    /// Joins with CoreWLAN, so the password never appears in a process argument list.
    /// Returns nil on success, otherwise what went wrong.
    static func join(_ credentials: WiFiCredentials) async -> String? {
        await Task.detached { () -> String? in
            guard let interface = CWWiFiClient.shared().interface() else { return "No Wi-Fi interface." }
            do {
                let found = try interface.scanForNetworks(withName: credentials.ssid)
                guard let network = found.max(by: { $0.rssiValue < $1.rssiValue }) else {
                    return "That network is not in range."
                }
                try interface.associate(to: network,
                                        password: credentials.password.isEmpty ? nil : credentials.password)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
    }

    static func qrImage(_ text: String, side: CGFloat = 260) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = side / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }

    static func choose(_ title: String, from options: [String], note: String? = nil) async -> String? {
        await withCheckedContinuation { continuation in
            var done = false
            let finish: (String?) -> Void = { value in
                guard !done else { return }
                done = true
                ActionPanel.close()
                continuation.resume(returning: value)
            }
            ActionPanel.show(title) {
                VStack(alignment: .leading, spacing: 8) {
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(options, id: \.self) { name in
                                Button(name) { finish(name) }.buttonStyle(.plain).padding(.vertical, 3)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: min(CGFloat(options.count) * 26, 260))
                    Button("Cancel") { finish(nil) }
                }
                .frame(width: 300)
                .onDisappear { finish(nil) }
            }
        }
    }
}
