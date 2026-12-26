import Foundation
import Testing
@testable import Halo

@MainActor
@Suite("Work routine (F-072)")
struct WorkRoutineActionTests {
    @Test("The app list is saved without repeats")
    func saves() {
        let name = "halo.tests.work.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let app = URL(fileURLWithPath: "/Applications/Safari.app")
        WorkRoutineAction.save([app, app], defaults)
        #expect(WorkRoutineAction.savedApps(defaults).map(\.path) == [app.path])
    }
}
