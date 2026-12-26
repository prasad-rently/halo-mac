import AppKit
import SwiftUI

/// F-063. Close tabs that are open more than once in Chrome or Safari, after a review.
enum DuplicateTabsAction: ActionFeature {
    struct Tab: Equatable {
        let window: Int
        let index: Int
        let url: String
        let isActive: Bool
    }

    static var actions: [ActionItem] {
        [.native("tabs.dedupe.chrome", "Close Duplicate Chrome Tabs",
                 "Review and close tabs that are open more than once",
                 icon: "square.on.square", color: "#f5a623",
                 keywords: ["duplicate tabs", "chrome tabs", "clean tabs"]),
         .native("tabs.dedupe.safari", "Close Duplicate Safari Tabs",
                 "Review and close tabs that are open more than once",
                 icon: "safari", color: "#f5a623",
                 keywords: ["duplicate tabs", "safari tabs", "clean tabs"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        let chrome = id == "tabs.dedupe.chrome"
        let app = chrome ? "Google Chrome" : "Safari"
        let bundleID = chrome ? "com.google.Chrome" : "com.apple.Safari"
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            return context.finish(false, "\(app) is not running.")
        }
        let listing = await osascript(listScript(app: app, chrome: chrome))
        guard listing.succeeded else { return context.finish(false, explain(listing, app: app)) }
        let extra = duplicates(in: parse(listing.standardOutput))
        guard !extra.isEmpty else { return context.finish(true, "✓ No duplicate tabs.") }

        ActionPanel.show("Duplicate tabs") {
            DuplicateTabsView(app: app, tabs: extra) {
                ActionPanel.close()
                Task { _ = await osascript(closeScript(app: app, tabs: extra)) }
            }
        }
        context.finish(true, "Found \(extra.count) duplicate tab\(extra.count == 1 ? "" : "s"). Confirm in the panel.")
    }

    /// Every tab to close: all but one per address, keeping a window's active tab if it has it.
    static func duplicates(in tabs: [Tab]) -> [Tab] {
        Dictionary(grouping: tabs, by: \.url).values.flatMap { group -> [Tab] in
            guard group.count > 1 else { return [] }
            let keep = group.firstIndex(where: \.isActive) ?? 0
            return group.enumerated().filter { $0.offset != keep }.map(\.element)
        }
        .sorted { ($0.window, $0.index) < ($1.window, $1.index) }
    }

    static func parse(_ output: String) -> [Tab] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, let window = Int(parts[0]), let index = Int(parts[1]),
                  !parts[3].isEmpty, parts[3] != "missing value" else { return nil }
            return Tab(window: window, index: index, url: String(parts[3]), isActive: parts[2] == "1")
        }
    }

    static func listScript(app: String, chrome: Bool) -> String {
        let active = chrome ? "active tab index of w" : "index of current tab of w"
        return """
        set sep to character id 9
        tell application "\(app)"
            set out to ""
            repeat with w in windows
                try
                    set a to \(active)
                    set n to 0
                    repeat with t in tabs of w
                        set n to n + 1
                        set flag to 0
                        if n = a then set flag to 1
                        set out to out & (id of w) & sep & n & sep & flag & sep & (URL of t) & linefeed
                    end repeat
                end try
            end repeat
            return out
        end tell
        """
    }

    /// Closes from the highest index down, and only if the address still matches.
    static func closeScript(app: String, tabs: [Tab]) -> String {
        let steps = tabs.sorted { ($0.window, $0.index) > ($1.window, $1.index) }.map { tab in
            let url = tab.url.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return """
                try
                    if URL of tab \(tab.index) of window id \(tab.window) is "\(url)" then close tab \(tab.index) of window id \(tab.window)
                end try
            """
        }
        return "tell application \"\(app)\"\n" + steps.joined(separator: "\n") + "\nend tell"
    }

    private static func osascript(_ source: String) async -> ShellReader.Result {
        await Task.detached { ShellReader.run("/usr/bin/osascript", ["-e", source], timeout: 60) }.value
    }

    private static func explain(_ result: ShellReader.Result, app: String) -> String {
        result.standardError.contains("-1743")
            ? "Allow Halo to control \(app) in System Settings → Privacy & Security → Automation."
            : "Could not read \(app)'s tabs."
    }
}

private struct DuplicateTabsView: View {
    let app: String
    let tabs: [DuplicateTabsAction.Tab]
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("These extra copies will be closed in \(app). One of each stays open.")
            List(Array(tabs.enumerated()), id: \.offset) { _, tab in
                Text(tab.url).lineLimit(1).truncationMode(.middle).font(.caption)
            }
            .frame(height: 220)
            HStack {
                Spacer()
                Button("Cancel") { ActionPanel.close() }
                Button("Close \(tabs.count) tabs", role: .destructive, action: close)
            }
        }
        .frame(width: 460)
    }
}
