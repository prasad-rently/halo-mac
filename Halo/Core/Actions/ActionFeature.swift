import AppKit
import SwiftUI

// MARK: - ActionFeature
//
// v2.7: a self-contained group of native (Swift) actions. Each feature lives in its own
// file under Core/Actions/Features and is listed once in `ActionRegistry`, so adding or
// changing one does not touch the shared library or runner.

@MainActor
protocol ActionFeature {
    /// Every item's command must be `.native("<id>")`, with an id this feature handles.
    static var actions: [ActionItem] { get }
    static func run(_ id: String, _ context: ActionContext) async
}

/// What a running action may do: report progress, finish, and show a small panel.
@MainActor
struct ActionContext {
    let appState: AppState
    let log: (String) -> Void
    /// Call exactly once. `success == false` marks the run as failed.
    let finish: (_ success: Bool, _ line: String) -> Void
}

extension ActionItem {
    static func native(_ id: String, _ name: String, _ subtitle: String, icon: String,
                       color: String = "#4f7cff", keywords: [String]) -> ActionItem {
        ActionItem(name: name, subtitle: subtitle, icon: icon, iconColorHex: color,
                   category: .everyday, keywords: keywords, command: .native(id),
                   requiresPrivilege: false, isBuiltIn: true)
    }
}

@MainActor
enum ActionRegistry {
    static let features: [any ActionFeature.Type] = [
        WiFiPasswordAction.self,
        WiFiShareAction.self,
        WiFiJoinAction.self,
        DuplicateTabsAction.self,
        JiraTicketAction.self,
        ScreenTextAction.self,
        ScreenQRAction.self,
        CleanLinkAction.self,
        KeepAwakeAction.self,
        AudioOutputAction.self,
        NetworkFixAction.self,
        PDFToolsAction.self,
        WorkRoutineAction.self,
    ]

    static var actions: [ActionItem] { features.flatMap { $0.actions } }

    static func feature(for id: String) -> (any ActionFeature.Type)? {
        features.first { $0.actions.contains { $0.command == .native(id) } }
    }
}

// MARK: - ActionPanel

/// One floating panel for actions that need to show something (a QR code, a list to
/// confirm). Works from both the Actions screen and the ⌘⇧A picker.
@MainActor
enum ActionPanel {
    private static var panel: NSPanel?

    static func show<Content: View>(_ title: String, @ViewBuilder content: () -> Content) {
        close()
        let hosting = NSHostingController(rootView: content()
            .padding(20)
            .background(Color.haloSurface)
            .preferredColorScheme(.dark))
        let p = NSPanel(contentViewController: hosting)
        p.title = title
        p.styleMask = [.titled, .closable]
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.center()
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        panel = p
    }

    static func close() {
        panel?.close()
        panel = nil
    }
}
