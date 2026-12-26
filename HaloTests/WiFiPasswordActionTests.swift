import Testing
@testable import Halo

@MainActor
@Suite("Show Wi-Fi Password action (F-059)")
struct WiFiPasswordActionTests {
    @Test("Is listed once, as a native action")
    func listedOnce() {
        let matches = ActionLibrary.shared.actions.filter { $0.name == "Show Wi-Fi Password" }
        #expect(matches.count == 1)
        #expect(matches.first?.command == .native("wifi.password"))
    }
}
