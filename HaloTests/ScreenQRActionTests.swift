import AppKit
import Testing
@testable import Halo

@MainActor
@Suite("Scan QR on screen (F-066)")
struct ScreenQRActionTests {
    @Test("Decodes a generated code")
    func decodes() {
        let image = WiFiSupport.qrImage("https://example.com/x")!
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        #expect(ScreenReading.qrStrings(in: cg) == ["https://example.com/x"])
    }

    @Test("Only web links can be opened")
    func webOnly() {
        #expect(ScreenQRAction.webURL("https://example.com") != nil)
        #expect(ScreenQRAction.webURL("file:///tmp/a") == nil)
        #expect(ScreenQRAction.webURL("halo://run") == nil)
    }
}
