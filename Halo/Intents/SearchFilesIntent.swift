import AppIntents

// MARK: - SearchFilesIntent  (F-077 FR-Q8)

struct SearchFilesIntent: AppIntent {
    static var title: LocalizedStringResource = "Search files with Halo"
    static var description = IntentDescription("Opens Halo's Quick Search panel.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickSearchController.shared.show()
        return .result()
    }
}
