import AppKit

/// F-065. Drag over part of the screen and get its text on the clipboard.
enum ScreenTextAction: ActionFeature {
    static var actions: [ActionItem] {
        [.native("screen.text", "Copy Text from Screen",
                 "Select an area and copy the text in it",
                 icon: "text.viewfinder", color: "#b06cff",
                 keywords: ["ocr", "read screen", "extract text", "copy text"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        guard let image = await ScreenReading.captureSelection() else {
            return context.finish(true, "Nothing selected.")
        }
        let text = await Task.detached { ScreenReading.text(in: image) }.value
        guard !text.isEmpty else { return context.finish(false, "No text found in that area.") }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        context.finish(true, "✓ Copied \(text.split(separator: "\n").count) line(s).")
    }
}
