import AppKit

/// F-067. Strip tracking parameters from a copied link.
enum CleanLinkAction: ActionFeature {
    static var actions: [ActionItem] {
        [.native("link.clean", "Clean Copied Link",
                 "Remove tracking parts from the link on the clipboard",
                 icon: "link.badge.plus", color: "#00d4e8",
                 keywords: ["clean url", "tracking", "utm", "share link"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        guard let cleaned = clean(text) else { return context.finish(false, "The clipboard is not a web link.") }
        guard cleaned != text.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return context.finish(true, "✓ Nothing to remove.")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cleaned, forType: .string)
        context.finish(true, "✓ Cleaned link copied.")
    }

    private static let tracking: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "yclid", "gbraid", "wbraid", "mc_cid", "mc_eid",
        "igshid", "_hsenc", "_hsmi", "ref_src",
    ]
    /// `si` means "share id" on these sites only; elsewhere it may matter.
    private static let shareIDHosts = ["youtube.com", "youtu.be", "open.spotify.com"]

    static func clean(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), let host = parts.host else { return nil }
        guard let items = parts.percentEncodedQueryItems else { return trimmed }
        let shareID = shareIDHosts.contains { host == $0 || host.hasSuffix("." + $0) }
        let kept = items.filter { item in
            let name = item.name.lowercased()
            return !(name.hasPrefix("utm_") || tracking.contains(name) || (shareID && name == "si"))
        }
        if kept.count == items.count { return trimmed }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return parts.string
    }
}
