import Testing
@testable import Halo

@MainActor
@Suite("Close duplicate tabs (F-063)")
struct DuplicateTabsActionTests {
    private func tab(_ w: Int, _ i: Int, _ url: String, active: Bool = false) -> DuplicateTabsAction.Tab {
        .init(window: w, index: i, url: url, isActive: active)
    }

    @Test("Keeps one of each address, preferring the active tab")
    func keepsActive() {
        let extra = DuplicateTabsAction.duplicates(in: [
            tab(1, 1, "https://a"), tab(1, 2, "https://b"), tab(2, 1, "https://a", active: true),
        ])
        #expect(extra == [tab(1, 1, "https://a")])
    }

    @Test("Parses the listing and skips unreadable rows")
    func parses() {
        let tabs = DuplicateTabsAction.parse("7\t1\t1\thttps://a\n7\t2\t0\tmissing value\ngarbage\n")
        #expect(tabs == [tab(7, 1, "https://a", active: true)])
    }

    @Test("Closes from the highest index down and quotes the address safely")
    func closeOrder() {
        let script = DuplicateTabsAction.closeScript(app: "Safari",
            tabs: [tab(1, 2, "https://a"), tab(1, 5, #"https://q?x="y""#)])
        #expect(script.range(of: "tab 5")!.lowerBound < script.range(of: "tab 2")!.lowerBound)
        #expect(script.contains(#"x=\"y\""#))
    }

    @Test("The listing separates fields with a real tab character, not a browser tab")
    func separator() {
        let script = DuplicateTabsAction.listScript(app: "Safari", chrome: false)
        #expect(script.contains("character id 9"))
        #expect(!script.contains("& tab &"))
    }
}
