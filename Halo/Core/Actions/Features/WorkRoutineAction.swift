import AppKit
import SwiftUI

/// F-072. Open or quit a chosen set of apps in one step.
enum WorkRoutineAction: ActionFeature {
    static let storeKey = "workRoutineAppPaths"

    static var actions: [ActionItem] {
        [.native("work.start", "Start Work", "Open your work apps", icon: "sunrise.fill",
                 color: "#22d97a", keywords: ["start work", "open apps", "morning"]),
         .native("work.end", "End Work", "Quit your work apps", icon: "sunset.fill",
                 color: "#f5a623", keywords: ["end work", "quit apps", "log off"]),
         .native("work.setup", "Choose Work Apps", "Set what Start Work and End Work use",
                 icon: "checklist", keywords: ["work apps", "routine", "setup"])]
    }

    static func savedApps(_ defaults: UserDefaults = .standard) -> [URL] {
        (defaults.stringArray(forKey: storeKey) ?? []).map { URL(fileURLWithPath: $0) }
    }

    static func save(_ apps: [URL], _ defaults: UserDefaults = .standard) {
        var seen = Set<String>()
        defaults.set(apps.map(\.path).filter { seen.insert($0).inserted }, forKey: storeKey)
    }

    static func run(_ id: String, _ context: ActionContext) async {
        let apps = savedApps()
        if id == "work.setup" || apps.isEmpty {
            ActionPanel.show("Work apps") { WorkAppsView(apps: apps) }
            return context.finish(true, "Choose your apps in the panel.")
        }
        if id == "work.start" {
            var failed: [String] = []
            for app in apps {
                do { _ = try await NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                catch { failed.append(app.deletingPathExtension().lastPathComponent) }
            }
            return context.finish(failed.isEmpty, failed.isEmpty
                ? "✓ Opened \(apps.count) app(s)." : "Could not open: \(failed.joined(separator: ", ")).")
        }
        let paths = Set(apps.map(\.standardizedFileURL.path))
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL.map { paths.contains($0.standardizedFileURL.path) } == true
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        guard !running.isEmpty else { return context.finish(true, "None of your work apps are running.") }
        ActionPanel.show("End work") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Quit these apps? Each may ask you to save first.")
                ForEach(running, id: \.processIdentifier) { Text("• \($0.localizedName ?? "App")") }
                HStack {
                    Spacer()
                    Button("Cancel") { ActionPanel.close(); context.finish(true, "Cancelled.") }
                    Button("Quit \(running.count)") {
                        ActionPanel.close()
                        // A normal quit only, never a force quit.
                        running.forEach { $0.terminate() }
                        context.finish(true, "✓ Asked \(running.count) app(s) to quit.")
                    }
                }
            }.frame(width: 320)
        }
    }
}

private struct WorkAppsView: View {
    @State var apps: [URL]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(apps, id: \.path) { app in
                HStack {
                    Text(app.deletingPathExtension().lastPathComponent)
                    Spacer()
                    Button("Remove") { apps.removeAll { $0 == app }; WorkRoutineAction.save(apps) }
                }
            }
            HStack {
                Button("Add apps…") {
                    let open = NSOpenPanel()
                    open.directoryURL = URL(fileURLWithPath: "/Applications")
                    open.allowedContentTypes = [.application]
                    open.allowsMultipleSelection = true
                    if open.runModal() == .OK {
                        apps += open.urls.filter { !apps.contains($0) }
                        WorkRoutineAction.save(apps)
                    }
                }
                Spacer()
                Button("Done") { ActionPanel.close() }
            }
        }.frame(width: 340)
    }
}
