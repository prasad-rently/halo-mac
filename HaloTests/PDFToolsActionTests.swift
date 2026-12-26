import AppKit
import PDFKit
import Testing
@testable import Halo

@MainActor
@Suite("PDF tools (F-071)")
struct PDFToolsActionTests {
    private func makePDF(pages: Int) throws -> URL {
        let document = PDFDocument()
        for _ in 0..<pages {
            let image = NSImage(size: NSSize(width: 100, height: 100), flipped: false) { rect in
                NSColor.red.setFill(); rect.fill(); return true
            }
            document.insert(PDFPage(image: image)!, at: document.pageCount)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        #expect(document.write(to: url))
        return url
    }

    @Test("Merging keeps every page")
    func merge() throws {
        let a = try makePDF(pages: 2), b = try makePDF(pages: 3)
        defer { unlink(a.path); unlink(b.path) }
        #expect(PDFDocument(data: try PDFToolsAction.merged([a, b]))?.pageCount == 5)
    }

    @Test("An unreadable file is reported, not skipped")
    func unreadable() {
        #expect(throws: (any Error).self) {
            try PDFToolsAction.merged([URL(fileURLWithPath: "/nonexistent.pdf")])
        }
    }
}
