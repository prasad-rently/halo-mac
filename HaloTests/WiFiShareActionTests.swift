import Testing
@testable import Halo

@Suite("Wi-Fi QR payload (F-060)")
struct WiFiShareActionTests {
    @Test("Special characters are escaped and survive a round trip")
    func roundTrip() {
        let original = WiFiCredentials(ssid: #"Cafe;Guest:"1""#, password: #"a\b,c;d"#)
        #expect(WiFiCredentials(payload: original.qrPayload) == original)
    }

    @Test("An empty password makes an open-network code")
    func openNetwork() {
        #expect(WiFiCredentials(ssid: "Free", password: "").qrPayload == "WIFI:T:nopass;S:Free;P:;;")
    }
}
