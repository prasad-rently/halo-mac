import Testing
@testable import Halo

@MainActor
@Suite("Switch audio output (F-069)")
struct AudioOutputActionTests {
    @Test("Listed devices have names (a CI machine may have none)")
    func names() {
        #expect(AudioOutputAction.outputDevices().allSatisfy { !$0.name.isEmpty })
    }
}
