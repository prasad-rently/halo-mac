import Foundation
import IOKit.pwr_mgt

/// F-068. Stop the Mac and its display from sleeping for a while.
enum KeepAwakeAction: ActionFeature {
    private static var assertion: IOPMAssertionID = 0
    private static var timer: Task<Void, Never>?
    static var isActive: Bool { assertion != 0 }

    static var actions: [ActionItem] {
        [("awake.30", "Keep Awake for 30 Minutes"), ("awake.60", "Keep Awake for 1 Hour"),
         ("awake.on", "Keep Awake Until Stopped"), ("awake.off", "Allow Sleep Again")].map { id, name in
            .native(id, name, "Controls whether the Mac and display may sleep",
                    icon: id == "awake.off" ? "moon.zzz" : "cup.and.saucer.fill", color: "#f5a623",
                    keywords: ["caffeine", "awake", "sleep", "keep awake"])
        }
    }

    static func run(_ id: String, _ context: ActionContext) async {
        if id == "awake.off" {
            let was = isActive
            stop()
            return context.finish(true, was ? "✓ The Mac can sleep again." : "It was not being kept awake.")
        }
        let minutes = id == "awake.30" ? 30 : id == "awake.60" ? 60 : nil
        guard start(minutes: minutes) else { return context.finish(false, "macOS refused the request.") }
        context.finish(true, minutes.map { "✓ Awake for \($0) minutes." } ?? "✓ Awake until you stop it or quit Halo.")
    }

    static func start(minutes: Int?) -> Bool {
        stop()
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Halo Keep Awake" as CFString, &id)
        guard result == kIOReturnSuccess else { return false }
        assertion = id
        if let minutes {
            timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
                if !Task.isCancelled { stop() }
            }
        }
        return true
    }

    static func stop() {
        timer?.cancel()
        timer = nil
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
    }
}
