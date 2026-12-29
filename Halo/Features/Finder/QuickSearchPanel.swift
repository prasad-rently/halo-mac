import AppKit
import SwiftUI

// MARK: - Quick Search  (F-077 M3)

struct QuickSearchView: View {
    @ObservedObject var model: FinderViewModel
    @ObservedObject private var service: FinderService
    @FocusState private var searchFocused: Bool

    init(model: FinderViewModel) {
        self.model = model
        service = model.service
    }

    var body: some View {
        VStack(spacing: 14) {
            searchBar
            surface
        }
        .frame(width: 760, height: 520, alignment: .top)
        .background(FinderKeys { model.handle($0, textSelected: $1) })
        .onAppear { searchFocused = true; model.refresh() }
        .onChange(of: model.overlay) { if $0 == nil { searchFocused = true } }
    }

    private var searchBar: some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass").font(.system(size: 18)).foregroundColor(.haloAccent)
            TextField("Search files, or describe what you need", text: $model.text)
                .textFieldStyle(.plain)
                .font(HaloFont.body(20))
                .foregroundColor(.haloText)
                .focused($searchFocused)
                .accessibilityLabel("Search files")
            if model.searching { ProgressView().controlSize(.small) }
            FinderScopeMenu(model: model)
        }
        .padding(.horizontal, 22)
        .frame(height: 60)
        .finderSurface(radius: 30, floating: true)
    }

    private var surface: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .notSetUp = service.state {
                setUp
            } else {
                FinderChips(model: model)
                FinderStatusBanner(service: service)
                if model.results.isEmpty && !model.outcome.query.isEmpty && !model.searching {
                    FinderNothingFound(model: model)
                } else {
                    results
                }
            }
            Spacer(minLength: 0)
            footer
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .finderSurface(radius: 28, floating: true)
        .overlay { FinderOverlayView(model: model).clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous)) }
    }

    private var results: some View {
        HStack(alignment: .top, spacing: 14) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if model.outcome.query.isEmpty {
                            savedSearches
                            section("Pick up where you left off", model.outcome.names)
                        } else {
                            section("Name matches", model.outcome.names)
                            section("Inside the file", model.contents)
                        }
                    }
                }
                .onChange(of: model.cursor) { if let id = $0 { proxy.scrollTo(id) } }
            }
            if let current = model.current {
                preview(current).frame(width: 220)
            }
        }
    }

    @ViewBuilder
    private var savedSearches: some View {
        if !service.savedSearches.isEmpty {
            Text("Saved searches").font(HaloFont.body(11, weight: .bold)).foregroundColor(.finderText2)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(service.savedSearches) { saved in
                        FinderPill(title: saved.name, icon: "star") { model.text = saved.query }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [SearchResult]) -> some View {
        if !list.isEmpty {
            Text(title)
                .font(HaloFont.body(11, weight: .bold))
                .foregroundColor(.finderText2)
                .padding(.top, 6)
            ForEach(list) { result in
                FinderResultRow(result: result, selected: model.selection.contains(result.id))
                    .id(result.id)
                    .onTapGesture(count: 2) { model.open([result.item]) }
                    .simultaneousGesture(TapGesture().onEnded { model.select(result) })
                    .contextMenu { FinderCopyMenu(model: model, result: result) }
            }
        }
    }

    private func preview(_ result: SearchResult) -> some View {
        VStack(spacing: 10) {
            FinderThumbnail(item: result.item, size: 130)
            Text(result.item.name)
                .font(HaloFont.body(13, weight: .semibold))
                .foregroundColor(.haloText)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Text("\(FinderText.size(result.item)) · \(result.item.modified.formatted(date: .abbreviated, time: .omitted))")
                .font(HaloFont.body(11)).foregroundColor(.finderText2)
            Text(result.reason)
                .font(HaloFont.body(11))
                .foregroundColor(.finderText2)
                .multilineTextAlignment(.center)
                .lineLimit(4)
            HStack(spacing: 6) {
                FinderPill(title: "Open", prominent: true) { model.open() }
                FinderPill(title: "", icon: "eye") { model.show(.preview) }.accessibilityLabel("Preview")
                FinderPill(title: "", icon: "ellipsis") { model.show(.actions) }.accessibilityLabel("Actions")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.05)))
    }

    private var setUp: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass.circle").font(.system(size: 34)).foregroundColor(.haloAccent)
            Text("Choose what Halo should find")
                .font(HaloFont.display(18, weight: .bold)).foregroundColor(.haloText)
            Text("Nothing is read until you pick places.")
                .font(HaloFont.body(12)).foregroundColor(.finderText2)
            FinderPill(title: "Set up search", prominent: true) { model.onShowInHalo?("") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let notice = model.notice {
                Text(notice).foregroundColor(.haloText)
            } else if model.outcome.query.isEmpty {
                Text("\(service.summary.files.formatted()) files indexed")
            } else {
                Text("\(model.results.count) results · \(String(format: "%.2f", model.outcome.seconds)) s")
            }
            Spacer()
            Button("Show in Halo ⌘↩") { model.onShowInHalo?(model.text) }.buttonStyle(.plain)
            Button("Actions ⌘K") { model.show(.actions) }.buttonStyle(.plain)
        }
        .font(HaloFont.body(11))
        .foregroundColor(.finderText2)
    }
}

// MARK: - Panel

/// A borderless panel that takes typing without bringing Halo forward.
private final class SearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class QuickSearchController: NSObject, NSWindowDelegate {

    static let shared = QuickSearchController()

    private var panel: NSPanel?
    private var model: FinderViewModel?

    /// Opens the search page with a query.
    var onShowInHalo: (String) -> Void = { _ in }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        if isVisible { hide() } else { show() }
    }

    func show() {
        hide()
        let model = FinderViewModel()
        model.onDismiss = { [weak self] in self?.hide() }
        model.onShowInHalo = { [weak self] text in
            self?.hide()
            self?.onShowInHalo(text)
        }
        let panel = SearchPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: QuickSearchView(model: model).preferredColorScheme(.dark))
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: area.midX - 380, y: area.maxY - area.height * 0.14 - 520))
        }
        self.panel = panel
        self.model = model
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        model = nil
    }

    /// Clicking elsewhere closes it, except while its own share menu is up or a
    /// question is waiting for an answer.
    func windowDidResignKey(_ notification: Notification) {
        if case .trash = model?.overlay { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, !panel.isKeyWindow else { return }
            if NSApp.keyWindow == nil || NSApp.keyWindow?.parent !== panel { self.hide() }
        }
    }
}
