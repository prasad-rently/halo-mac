import AppKit
import Combine
import SwiftUI

// MARK: - FinderViewModel  (F-077)
//
// The state of one search surface: the Quick Search panel and the Halo page
// each have their own, over the same FinderService.

@MainActor
final class FinderViewModel: ObservableObject {

    /// What is drawn over the results.
    enum Overlay: Equatable {
        case actions
        case openWith
        case send
        case tags
        case info
        case preview
        case trash(TrashPlan)
    }

    @Published var text = "" { didSet { if text != oldValue { movedByArrows = false; refresh() } } }
    @Published var scope = SearchScope.everywhere { didSet { refresh() } }
    @Published var includeHidden = false { didSet { if includeHidden != oldValue { refresh() } } }
    @Published var sort = ResultSort.relevance { didSet { refresh() } }

    @Published private(set) var outcome = SearchOutcome()
    @Published private(set) var contents: [SearchResult] = []
    @Published private(set) var diagnosis: SearchDiagnosis?
    @Published private(set) var searching = false
    @Published private(set) var selection: Set<String> = []
    @Published private(set) var cursor: String?
    @Published var overlay: Overlay?
    @Published var notice: String?

    /// Space opens Quick Look only once the arrows have been used, so that
    /// typing a space stays typing.
    private(set) var movedByArrows = false

    let service: FinderService
    private var task: Task<Void, Never>?
    private var watching: AnyCancellable?

    /// Set by whoever shows this model.
    var onDismiss: () -> Void = {}
    var onShowInHalo: ((String) -> Void)?

    init(service: FinderService? = nil) {
        let service = service ?? .shared
        self.service = service
        includeHidden = service.settings.showHidden
        watching = service.$revision.dropFirst()
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh(keepSelection: true) }
    }

    var request: SearchRequest {
        SearchRequest(text: text, scope: scope, includeHidden: includeHidden, sort: sort)
    }

    var results: [SearchResult] { outcome.names + contents }

    var selectedItems: [IndexedItem] { results.filter { selection.contains($0.id) }.map(\.item) }

    var current: SearchResult? { results.first { $0.id == cursor } }

    // MARK: Searching

    func refresh(keepSelection: Bool = false) {
        task?.cancel()
        let request = request
        searching = true
        task = Task { [weak self] in
            guard let service = self?.service else { return }
            let outcome = await service.search(request)
            guard let self, !Task.isCancelled else { return }
            self.outcome = outcome
            self.contents = []
            self.diagnosis = nil
            self.restoreSelection(keep: keepSelection)

            // Text inside files waits for a pause in typing.
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            let contents = await service.contents(for: outcome, request: request)
            if Task.isCancelled { return }
            self.contents = contents
            self.searching = false
            self.restoreSelection(keep: true)
            if outcome.total + contents.count == 0 && !outcome.query.isEmpty {
                self.diagnosis = await service.diagnose(request, outcome: outcome)
            }
        }
    }

    private func restoreSelection(keep: Bool) {
        let ids = results.map(\.id)
        if keep, let cursor, ids.contains(cursor) {
            selection.formIntersection(ids)
            return
        }
        cursor = ids.first
        selection = Set(ids.prefix(1))
    }

    /// Drops a plain-English or operator filter by removing its words.
    func remove(_ filter: SearchFilter) {
        text = QueryParser.removing(filter, from: text)
    }

    // MARK: Selecting

    func move(by step: Int) {
        let ids = results.map(\.id)
        guard !ids.isEmpty else { return }
        let index = cursor.flatMap { ids.firstIndex(of: $0) } ?? -1
        let next = ids[min(max(index + step, 0), ids.count - 1)]
        cursor = next
        selection = [next]
        movedByArrows = true
    }

    func select(_ result: SearchResult, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if modifiers.contains(.command) {
            if selection.contains(result.id) { selection.remove(result.id) } else { selection.insert(result.id) }
        } else if modifiers.contains(.shift), let from = results.firstIndex(where: { $0.id == cursor }),
                  let to = results.firstIndex(where: { $0.id == result.id }) {
            selection = Set(results[min(from, to)...max(from, to)].map(\.id))
        } else {
            selection = [result.id]
        }
        cursor = result.id
        movedByArrows = true
    }

    // MARK: Acting

    func open(_ items: [IndexedItem]? = nil) {
        let items = items ?? selectedItems
        guard !items.isEmpty else { return }
        items.forEach { service.recordOpen($0.path) }
        FileActions.open(items)
        overlay = nil
        onDismiss()
    }

    func open(with app: URL) {
        let items = selectedItems
        items.forEach { service.recordOpen($0.path) }
        FileActions.open(items, with: app)
        overlay = nil
        onDismiss()
    }

    func reveal() {
        guard !selectedItems.isEmpty else { return }
        FileActions.reveal(selectedItems)
        overlay = nil
        onDismiss()
    }

    func copyFiles() {
        guard !selectedItems.isEmpty else { return }
        FileActions.copyFiles(selectedItems)
        overlay = nil
        notice = selectedItems.count == 1 ? "File copied" : "\(selectedItems.count) files copied"
    }

    func copy(_ form: FileActions.TextForm) {
        guard !selectedItems.isEmpty else { return }
        FileActions.copy(selectedItems, as: form)
        overlay = nil
        notice = "\(form.title) copied"
    }

    /// The context menu acts on the row under the pointer, or on the whole
    /// selection when that row is part of it.
    func copy(_ form: FileActions.TextForm, from result: SearchResult) {
        if !selection.contains(result.id) { select(result, modifiers: []) }
        copy(form)
    }

    func show(_ overlay: Overlay) {
        guard !selectedItems.isEmpty else { return }
        self.overlay = overlay
    }

    func share() {
        guard !selectedItems.isEmpty, let view = NSApp.keyWindow?.contentView else { return }
        overlay = nil
        FileActions.share(selectedItems, from: view)
    }

    func send(to device: ShareDevice) {
        let urls = selectedItems.map(\.url)
        overlay = nil
        notice = "Sending to \(device.alias)…"
        Task { [weak self] in
            do {
                try await LocalShareManager.shared.send(urls: urls, to: device)
                self?.notice = "Sent to \(device.alias)"
            } catch {
                self?.notice = "\(device.alias) did not take the files."
            }
        }
    }

    func requestTrash() {
        guard !selectedItems.isEmpty else { return }
        overlay = .trash(TrashPlan.make(selectedItems))
    }

    func confirmTrash(_ plan: TrashPlan) {
        overlay = nil
        Task { await moveToTrash(plan) }
    }

    private func moveToTrash(_ plan: TrashPlan) async {
        _ = await service.operations.trash(plan.items.map(\.path))
        var result = TrashResult()
        for item in plan.items {
            if FileStamp.exists(item.path) { result.failed.append(item.name) } else { result.moved.append(item.path) }
        }
        notice = result.message ?? (result.moved.count == 1 ? "Moved to Trash" : "\(result.moved.count) moved to Trash")
        // The change watcher will catch up; drop the rows now.
        outcome.names.removeAll { result.moved.contains($0.id) }
        outcome.total = max(outcome.names.count, outcome.total - result.moved.count)
        contents.removeAll { result.moved.contains($0.id) }
        restoreSelection(keep: false)
    }

    // MARK: Keys

    /// Returns true when the key was used. `textSelected` leaves ⌘C to the
    /// search field.
    func handle(_ event: NSEvent, textSelected: Bool) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.keyCode == 53 {  // esc
            if overlay != nil { overlay = nil } else if !text.isEmpty { text = "" } else { onDismiss() }
            return true
        }
        // The tag field takes its own keys.
        if overlay == .tags { return false }
        if case .trash = overlay { return false }

        switch (event.keyCode, flags) {
        case (125, []): move(by: 1); return true
        case (126, []): move(by: -1); return true
        case (36, []), (76, []): open(); return true
        case (36, .command): onShowInHalo?(text); return onShowInHalo != nil
        case (51, .command): requestTrash(); return true
        case (49, []) where movedByArrows || overlay == .preview:
            if overlay == .preview { overlay = nil } else { show(.preview) }
            return true
        default: break
        }
        if flags == .command {
            switch key {
            case "k": if overlay == .actions { overlay = nil } else { show(.actions) }
            case "y": if overlay == .preview { overlay = nil } else { show(.preview) }
            case "r": reveal()
            case "o": show(.openWith)
            case "i": show(.info)
            case "t": show(.tags)
            case "c" where !textSelected && !selectedItems.isEmpty: copyFiles()
            default: return false
            }
            return true
        }
        if flags == [.command, .option], key == "c" { copy(.path); return true }
        if flags == [.command, .shift], key == "c" { copy(.name); return true }
        if flags == [.command, .control], key == "c" { copy(.folderPath); return true }
        if flags == [.command, .option, .shift], key == "c" { copy(.details); return true }
        if flags == [.command, .shift], key == "s" { share(); return true }
        if flags == [.command, .shift], key == "h" { show(.send); return true }
        return false
    }
}
