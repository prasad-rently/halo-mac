import Testing
@testable import Halo

@MainActor
@Suite("Keep awake (F-068)", .serialized)
struct KeepAwakeActionTests {
    @Test("Starting holds one assertion and stopping releases it")
    func startStop() {
        #expect(KeepAwakeAction.start(minutes: 30))
        #expect(KeepAwakeAction.start(minutes: nil))
        #expect(KeepAwakeAction.isActive)
        KeepAwakeAction.stop()
        #expect(!KeepAwakeAction.isActive)
    }
}
