import Testing
import AppKit
import SwiftUI
@testable import Halo

// F-077 — draws Quick Search offscreen over made-up files, so the layout can be
// looked at. Runs only when HALO_RENDER_DIR names a folder for the pictures.

@MainActor
struct FinderRenderingTests {

    nonisolated static let output = ProcessInfo.processInfo.environment["HALO_RENDER_DIR"]

    private func picture<V: View>(_ view: V, size: CGSize, to name: String) async throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color.haloBackground).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        try await Task.sleep(nanoseconds: 700_000_000)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: Self.output!).appendingPathComponent(name))
        window.close()
    }

    @Test(.enabled(if: output != nil))
    func quickSearch() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("halo-render-\(UUID())")
        let files = base.appendingPathComponent("files")
        defer { try? FileManager.default.removeItem(at: base) }
        for (path, text) in [("Documents/Invoice 0412 signed.pdf", "a"), ("Downloads/Invoice pack March.pdf", "bb"),
                             ("Documents/Clients/Draft invoice.txt", "ccc"), ("Pictures/Whiteboard 12.jpg", "d")] {
            let url = files.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: false, encoding: .utf8)
        }
        let suite = "halo-render-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = FinderService(folder: base.appendingPathComponent("store"), defaults: defaults)
        var settings = FinderSettings(roots: [files.path])
        settings.searchInsideFiles = false
        service.settings = settings
        await service.start()
        for _ in 0..<100 where service.state != .ready { try await Task.sleep(nanoseconds: 50_000_000) }
        try #require(service.state == .ready)

        let model = FinderViewModel(service: service)
        let size = CGSize(width: 760, height: 520)
        model.text = "invoice over 1 kb"
        model.text = "invoice"
        try await Task.sleep(nanoseconds: 600_000_000)
        try await picture(QuickSearchView(model: model), size: size, to: "quick-results.png")
        model.show(.actions)
        try await picture(QuickSearchView(model: model), size: size, to: "quick-actions.png")
        model.requestTrash()
        try await picture(QuickSearchView(model: model), size: size, to: "quick-trash.png")
        model.overlay = nil
        service.save(search: "kind:pdf", named: "All PDFs")
        FinderRouter.shared.pending = "invoice"
        try await picture(FinderPageView(service: service), size: CGSize(width: 1200, height: 700), to: "page.png")
        try await picture(FinderFirstRun(), size: CGSize(width: 800, height: 700), to: "first-run.png")
        model.text = "zebra ext:key"
        try await Task.sleep(nanoseconds: 600_000_000)
        try await picture(QuickSearchView(model: model), size: size, to: "quick-nothing.png")
    }
}
