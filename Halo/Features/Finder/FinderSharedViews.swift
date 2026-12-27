import AppKit
import SwiftUI

// MARK: - Pieces both search surfaces use  (F-077)

struct FinderScopeMenu: View {
    @ObservedObject var model: FinderViewModel

    var body: some View {
        Menu {
            Button("This Mac") { model.scope = .everywhere }
            Button("Home") { model.scope = .home }
            Button("Folder…") { choose() }
            Divider()
            Toggle("Include hidden files", isOn: $model.includeHidden)
        } label: {
            Text(title)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Search scope: \(title)")
    }

    private var title: String {
        switch model.scope {
        case .everywhere: return "This Mac"
        case .home: return "Home"
        case .folder(let path): return (path as NSString).lastPathComponent
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { model.scope = .folder(url.path) }
    }
}

struct FinderChips: View {
    @ObservedObject var model: FinderViewModel

    var body: some View {
        let filters = model.outcome.query.filters
        if !filters.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(filters) { filter in
                        FinderPill(title: filter.label + "  ×") { model.remove(filter) }
                            .accessibilityLabel("Remove filter \(filter.label)")
                    }
                    if filters.contains(where: \.understood) {
                        Text("understood from your words").font(HaloFont.body(11)).foregroundColor(.finderText2)
                    }
                }
            }
        }
    }
}

/// Says when results may be partial (spec screen 09).
struct FinderStatusBanner: View {
    @ObservedObject var service: FinderService

    var body: some View {
        switch service.state {
        case .loading:
            banner("Loading the index…", "hourglass")
        case .indexing(let files):
            banner("Indexing: \(files.formatted()) files so far. Results are partial.", "arrow.triangle.2.circlepath",
                   button: "Pause") { service.pause() }
        case .paused(let files):
            banner("Indexing is paused at \(files.formatted()) files.", "pause.circle",
                   button: "Resume") { service.resume() }
        case .failed(let message):
            banner(message, "exclamationmark.triangle", button: "Rebuild") { service.rebuild() }
        case .ready:
            if !service.summary.offlineRoots.isEmpty {
                let names = service.summary.offlineRoots.map { ($0 as NSString).lastPathComponent }
                banner("Not connected: \(names.joined(separator: ", "))", "externaldrive.badge.xmark")
            } else if !service.hasFullDiskAccess && !FinderService.isSandboxed {
                banner("Limited access: some folders may be missing.", "lock",
                       button: "Turn on") { FinderStatusBanner.openFullDiskAccess() }
            }
        case .notSetUp:
            EmptyView()
        }
    }

    static func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    private func banner(_ text: String, _ icon: String, button: String? = nil,
                        action: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundColor(.haloAmber)
            Text(text).font(HaloFont.body(12)).foregroundColor(.haloText).lineLimit(2)
            Spacer()
            if let button { FinderPill(title: button, action: action) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.haloAmber.opacity(0.12)))
    }
}

/// No dead ends: every reason comes with its fix (FR-S8).
struct FinderNothingFound: View {
    @ObservedObject var model: FinderViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 26)).foregroundColor(.haloAmber)
                Text("Nothing found").font(HaloFont.display(18, weight: .bold)).foregroundColor(.haloText)
                if let why = model.diagnosis {
                    ForEach(reasons(why), id: \.title) { reason in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(reason.title).font(HaloFont.body(12.5, weight: .semibold)).foregroundColor(.haloText)
                                Text(reason.detail).font(HaloFont.body(11)).foregroundColor(.finderText2)
                            }
                            Spacer()
                            if let button = reason.button { FinderPill(title: button, action: reason.action) }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.05)))
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private struct Reason {
        var title: String
        var detail: String
        var button: String?
        var action: () -> Void = {}
    }

    private func reasons(_ why: SearchDiagnosis) -> [Reason] {
        var list: [Reason] = []
        if why.matchesElsewhere > 0 {
            list.append(Reason(title: "\(why.matchesElsewhere) elsewhere on this Mac", detail: "The scope is narrowed",
                               button: "Search This Mac") { model.scope = .everywhere })
        }
        if why.hiddenMatches > 0 {
            list.append(Reason(title: "\(why.hiddenMatches) among hidden files", detail: "Hidden files are off",
                               button: "Include them") { model.includeHidden = true })
        }
        if why.matchesWithoutFilters > 0 {
            list.append(Reason(title: "\(why.matchesWithoutFilters) match the name alone", detail: "A filter leaves them out",
                               button: "Drop filters") {
                for filter in model.outcome.query.filters { model.text = QueryParser.removing(filter, from: model.text) }
            })
        }
        if why.indexIncomplete {
            list.append(Reason(title: "Indexing has not finished", detail: "Some files are not listed yet"))
        }
        if !why.skippedFolderNames.isEmpty {
            list.append(Reason(title: "Some folders are skipped", detail: why.skippedFolderNames.joined(separator: ", ")))
        }
        if why.needsFullDiskAccess {
            list.append(Reason(title: "Folders Halo cannot read", detail: "Full Disk Access is off",
                               button: "Open Settings") { FinderStatusBanner.openFullDiskAccess() })
        }
        if !why.offlineRoots.isEmpty {
            list.append(Reason(title: "A drive is not connected",
                               detail: why.offlineRoots.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")))
        }
        return list
    }
}
