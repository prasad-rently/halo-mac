import AppKit
import SwiftUI

// MARK: - Search page  (F-077)

/// Lets Quick Search hand a query to the page.
@MainActor
final class FinderRouter: ObservableObject {
    static let shared = FinderRouter()
    @Published var pending: String?
    private init() {}
}

struct FinderPageView: View {
    @ObservedObject private var service: FinderService
    @ObservedObject private var router = FinderRouter.shared
    @StateObject private var model: FinderViewModel
    @AppStorage("haloFinder.grid") private var grid = true
    @State private var showInspector = false
    @State private var savingName = ""
    @State private var saving = false
    @State private var counts: [UUID: Int] = [:]
    @FocusState private var searchFocused: Bool

    init(service: FinderService? = nil) {
        let service = service ?? .shared
        self.service = service
        _model = StateObject(wrappedValue: FinderViewModel(service: service))
    }

    var body: some View {
        Group {
            if case .notSetUp = service.state {
                FinderFirstRun()
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            await service.start()
            take(router.pending)
            model.refresh()
        }
        .onChange(of: router.pending) { take($0) }
    }

    private func take(_ text: String?) {
        guard let text else { return }
        router.pending = nil
        model.text = text
        searchFocused = true
    }

    private var content: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 1100
            HStack(alignment: .top, spacing: 14) {
                if geometry.size.width >= 700 {
                    sidebar.frame(width: 190)
                }
                main
                if wide || showInspector {
                    FinderInspector(items: model.selectedItems)
                        .frame(width: 270)
                        .finderSurface(radius: 22)
                }
            }
            .padding(16)
        }
        .background(FinderKeys { model.handle($0, textSelected: $1) })
        .overlay { FinderOverlayView(model: model) }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                heading("Saved searches")
                if service.savedSearches.isEmpty {
                    Text("Search, then press the star.").font(HaloFont.body(11)).foregroundColor(.finderText2)
                }
                ForEach(service.savedSearches) { saved in
                    row(saved.name, "star", count: counts[saved.id]) { model.text = saved.query }
                        .contextMenu { Button("Remove") { service.remove(saved) } }
                }
                heading("Places")
                row("This Mac", "laptopcomputer") { model.scope = .everywhere }
                row("Home", "house") { model.scope = .home }
                ForEach(places, id: \.self) { path in
                    row((path as NSString).lastPathComponent, "folder") { model.scope = .folder(path) }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .finderSurface(radius: 22)
        .task(id: "\(service.revision)-\(service.savedSearches.count)") {
            var fresh: [UUID: Int] = [:]
            for saved in service.savedSearches {
                fresh[saved.id] = await service.search(SearchRequest(text: saved.query)).total
            }
            counts = fresh
        }
    }

    private var places: [String] {
        let home = NSHomeDirectory()
        let usual = ["Desktop", "Documents", "Downloads"].map { home + "/" + $0 }
            .filter { FileManager.default.fileExists(atPath: $0) }
        return usual + service.summary.roots.filter { $0 != home }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(HaloFont.body(11, weight: .bold)).foregroundColor(.finderText2).padding(.top, 8)
    }

    private func row(_ title: String, _ icon: String, count: Int? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 16).foregroundColor(.haloAccent)
                Text(title).lineLimit(1)
                Spacer()
                if let count { Text("\(count)").foregroundColor(.finderText2) }
            }
            .font(HaloFont.body(12.5))
            .foregroundColor(.haloText)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Main column

    private var main: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundColor(.haloAccent)
                TextField("Search files, or describe what you need", text: $model.text)
                    .textFieldStyle(.plain)
                    .font(HaloFont.body(15))
                    .focused($searchFocused)
                    .accessibilityLabel("Search files")
                if model.searching { ProgressView().controlSize(.small) }
                if !model.text.isEmpty {
                    Button { savingName = model.text; saving = true } label: { Image(systemName: "star") }
                        .buttonStyle(.plain)
                        .help("Save this search")
                        .popover(isPresented: $saving) { savePopover }
                }
                FinderScopeMenu(model: model)
            }
            .padding(.horizontal, 18)
            .frame(height: 46)
            .finderSurface(radius: 23)

            FinderChips(model: model)
            HStack {
                Picker("Sort", selection: $model.sort) {
                    ForEach(ResultSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Spacer()
                Picker("View", selection: $grid) {
                    Image(systemName: "square.grid.2x2").tag(true).accessibilityLabel("Grid")
                    Image(systemName: "list.bullet").tag(false).accessibilityLabel("List")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                FinderPill(title: "", icon: "info.circle") { showInspector.toggle() }
                    .accessibilityLabel("Inspector")
            }
            FinderStatusBanner(service: service)

            if model.results.isEmpty && !model.outcome.query.isEmpty && !model.searching {
                FinderNothingFound(model: model)
            } else {
                results
            }
            if !model.selection.isEmpty { dock }
            if let notice = model.notice {
                Text(notice).font(HaloFont.body(11)).foregroundColor(.haloText)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var savePopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $savingName).frame(width: 200)
            Button("Save Search") {
                service.save(search: model.text, named: savingName)
                saving = false
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }

    /// Results under Today, Yesterday and so on; other sort orders stay in one
    /// run.
    private var groups: [(title: String, items: [SearchResult])] {
        guard model.sort == .newest || model.outcome.query.isEmpty else {
            return [("Name matches", model.outcome.names), ("Inside the file", model.contents)]
                .filter { !$0.items.isEmpty }
        }
        let calendar = Calendar.current
        let week = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: Date())) ?? Date()
        var buckets: [(String, [SearchResult])] = [("Today", []), ("Yesterday", []),
                                                   ("Earlier this week", []), ("Older", [])]
        for result in model.results.sorted(by: { $0.item.modified > $1.item.modified }) {
            let date = result.item.modified
            let slot = calendar.isDateInToday(date) ? 0 : calendar.isDateInYesterday(date) ? 1 : date >= week ? 2 : 3
            buckets[slot].1.append(result)
        }
        return buckets.filter { !$0.1.isEmpty }.map { (title: $0.0, items: $0.1) }
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(groups, id: \.title) { group in
                        Text(group.title).font(HaloFont.body(11, weight: .bold)).foregroundColor(.finderText2)
                        if grid {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 10)],
                                      spacing: 10) {
                                ForEach(group.items) { cell(card($0), $0) }
                            }
                        } else {
                            ForEach(group.items) { result in
                                cell(FinderResultRow(result: result, selected: model.selection.contains(result.id)), result)
                            }
                        }
                    }
                }
            }
            .onChange(of: model.cursor) { if let id = $0 { proxy.scrollTo(id) } }
        }
    }

    private func cell<V: View>(_ view: V, _ result: SearchResult) -> some View {
        view
            .id(result.id)
            .onTapGesture(count: 2) { model.open([result.item]) }
            .simultaneousGesture(TapGesture().onEnded { searchFocused = true; model.select(result) })
            .contextMenu {
                Button("Open") { model.open([result.item]) }
                Button("Reveal in Finder") { FileActions.reveal([result.item]) }
                Divider()
                FinderCopyMenu(model: model, result: result)
                Divider()
                Button("Actions…") { model.select(result, modifiers: []); model.show(.actions) }
            }
    }

    private func card(_ result: SearchResult) -> some View {
        VStack(spacing: 6) {
            FinderThumbnail(item: result.item, size: 92)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.05)))
            Text(FinderText.highlighted(result.item.name, words: result.highlights))
                .font(HaloFont.body(12, weight: .semibold))
                .foregroundColor(.haloText)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(FinderText.place(result.item))
                .font(HaloFont.body(10.5)).foregroundColor(.finderText2).lineLimit(1)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(model.selection.contains(result.id) ? Color.haloAccent.opacity(0.28) : .clear))
        .contentShape(Rectangle())
        .help(result.reason)
        .onDrag { NSItemProvider(contentsOf: result.item.url) ?? NSItemProvider() }
        .accessibilityElement(children: .combine)
        .accessibilityHint(result.reason)
        .accessibilityAddTraits(model.selection.contains(result.id) ? .isSelected : [])
    }

    private var dock: some View {
        HStack(spacing: 8) {
            Text("\(model.selection.count) selected").font(HaloFont.body(12)).foregroundColor(.finderText2)
            Spacer()
            FinderPill(title: "Open", prominent: true) { model.open() }
            FinderPill(title: "Reveal", icon: "folder") { model.reveal() }
            FinderPill(title: "Share", icon: "square.and.arrow.up") { model.share() }
            FinderPill(title: "Actions", icon: "ellipsis") { model.show(.actions) }
            FinderPill(title: "", icon: "trash", tint: .haloRed) { model.requestTrash() }
                .accessibilityLabel("Move to Trash")
        }
        .padding(10)
        .finderSurface(radius: 22)
    }
}
