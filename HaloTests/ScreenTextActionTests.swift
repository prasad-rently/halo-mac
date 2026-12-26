import AppKit
import Testing
@testable import Halo

@Suite("Copy text from screen (F-065)")
struct ScreenTextActionTests {
    @Test("Reads text drawn into an image")
    func reads() {
        let image = NSImage(size: NSSize(width: 600, height: 120), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("HALO 2026" as NSString).draw(at: NSPoint(x: 20, y: 30),
                withAttributes: [.font: NSFont.systemFont(ofSize: 56), .foregroundColor: NSColor.black])
            return true
        }
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        #expect(ScreenReading.text(in: cg).contains("HALO"))
    }
}
