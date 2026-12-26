import Testing
@testable import Halo

@MainActor
@Suite("Reset Wi-Fi (F-070)")
struct NetworkFixActionTests {
    @Test("Registered as one native action")
    func registered() {
        #expect(NetworkFixAction.actions.map(\.command) == [.native("network.fix")])
    }
}
