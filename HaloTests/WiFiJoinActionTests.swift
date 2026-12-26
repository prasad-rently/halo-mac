import Testing
@testable import Halo

@MainActor
@Suite("Join Wi-Fi from QR (F-061)")
struct WiFiJoinActionTests {
    @Test("Picks the Wi-Fi code and ignores other codes")
    func picksWiFi() {
        let found = WiFiJoinAction.credentials(in: ["https://example.com", "WIFI:S:Lab;T:WPA;P:secret99;;"])
        #expect(found == WiFiCredentials(ssid: "Lab", password: "secret99"))
    }

    @Test("A code without a network name is rejected")
    func needsName() {
        #expect(WiFiJoinAction.credentials(in: ["WIFI:T:WPA;P:x;;", "hello"]) == nil)
    }
}
