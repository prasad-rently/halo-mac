import AppKit
import SwiftUI

/// F-064. Open a Jira ticket from its key on the clipboard. No token or API: links only.
enum JiraTicketAction: ActionFeature {
    static let baseKey = "jiraBaseURL"

    static var actions: [ActionItem] {
        [.native("jira.open", "Open Jira Ticket",
                 "Copy a key such as ABC-123, then run this",
                 icon: "ticket", keywords: ["jira", "ticket", "issue"]),
         .native("jira.mine", "My Open Jira Tickets",
                 "Open the list of unresolved tickets assigned to you",
                 icon: "list.bullet.rectangle", keywords: ["jira", "my tickets", "assigned"]),
         .native("jira.setup", "Set Jira Address",
                 "Change which Jira site the ticket actions open",
                 icon: "gearshape", keywords: ["jira", "settings", "url"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        let base = baseURL(from: UserDefaults.standard.string(forKey: baseKey) ?? "")
        let key = ticketKey(in: NSPasteboard.general.string(forType: .string) ?? "")
        switch id {
        case "jira.open":
            if let base, let key {
                NSWorkspace.shared.open(ticketURL(base: base, key: key))
                return context.finish(true, "✓ Opened \(key).")
            }
        case "jira.mine":
            if let base {
                NSWorkspace.shared.open(myTicketsURL(base: base))
                return context.finish(true, "✓ Opened your tickets.")
            }
        default: break
        }
        ActionPanel.show("Jira") { JiraSetupView(key: key ?? "", askForKey: id == "jira.open") }
        context.finish(true, "Fill in the panel.")
    }

    static func ticketKey(in text: String) -> String? {
        text.range(of: #"\b[A-Z][A-Z0-9_]+-[0-9]+\b"#, options: .regularExpression).map { String(text[$0]) }
    }

    /// Accepts "company.atlassian.net" or a full https address. Anything else is refused.
    static func baseURL(from text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "https://" + value }
        while value.hasSuffix("/") { value.removeLast() }
        guard let url = URL(string: value), url.scheme == "https", url.host?.contains(".") == true else { return nil }
        return url
    }

    static func ticketURL(base: URL, key: String) -> URL {
        base.appendingPathComponent("browse").appendingPathComponent(key)
    }

    static func myTicketsURL(base: URL) -> URL {
        var parts = URLComponents(url: base.appendingPathComponent("issues/"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "jql",
                                         value: "assignee = currentUser() AND resolution = Unresolved ORDER BY updated DESC")]
        return parts.url!
    }
}

private struct JiraSetupView: View {
    @AppStorage(JiraTicketAction.baseKey) private var base = ""
    @State var key: String
    let askForKey: Bool

    var body: some View {
        let url = JiraTicketAction.baseURL(from: base)
        VStack(alignment: .leading, spacing: 10) {
            Text("Jira address")
            TextField("company.atlassian.net", text: $base)
            if askForKey {
                Text("Ticket key")
                TextField("ABC-123", text: $key)
            }
            HStack {
                Spacer()
                Button(askForKey ? "Open" : "Done") {
                    if askForKey, let url, let found = JiraTicketAction.ticketKey(in: key.uppercased()) {
                        NSWorkspace.shared.open(JiraTicketAction.ticketURL(base: url, key: found))
                    }
                    ActionPanel.close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(url == nil || (askForKey && JiraTicketAction.ticketKey(in: key.uppercased()) == nil))
            }
        }
        .frame(width: 320)
    }
}
