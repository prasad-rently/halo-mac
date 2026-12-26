import AppKit
import PDFKit
import UniformTypeIdentifiers

/// F-071. Merge PDFs, or make one smaller.
enum PDFToolsAction: ActionFeature {
    static var actions: [ActionItem] {
        [.native("pdf.merge", "Merge PDFs", "Join several PDFs into one",
                 icon: "doc.on.doc.fill", color: "#ff4d6a", keywords: ["pdf", "merge", "combine", "join"]),
         .native("pdf.compress", "Compress PDF", "Save a smaller copy of a PDF",
                 icon: "arrow.down.doc.fill", color: "#ff4d6a", keywords: ["pdf", "compress", "shrink", "reduce"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        NSApp.activate(ignoringOtherApps: true)
        let open = NSOpenPanel()
        open.allowedContentTypes = [.pdf]
        open.allowsMultipleSelection = id == "pdf.merge"
        open.message = id == "pdf.merge" ? "Choose the PDFs, in the order of their names." : "Choose a PDF."
        guard open.runModal() == .OK, !open.urls.isEmpty else { return context.finish(true, "Cancelled.") }
        let sources = open.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if id == "pdf.merge", sources.count < 2 { return context.finish(false, "Choose at least two PDFs.") }

        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        save.nameFieldStringValue = id == "pdf.merge"
            ? "Merged.pdf" : sources[0].deletingPathExtension().lastPathComponent + " (small).pdf"
        guard save.runModal() == .OK, let destination = save.url else { return context.finish(true, "Cancelled.") }
        do {
            let data = id == "pdf.merge" ? try merged(sources) : try compressed(sources[0])
            try data.write(to: destination, options: .atomic)
            context.finish(true, "✓ Saved \(destination.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))).")
        } catch {
            context.finish(false, error.localizedDescription)
        }
    }

    enum Failure: LocalizedError {
        case unreadable(String), notSmaller, needsNewerMac
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "Could not read \(name). It may be damaged or password-protected."
            case .needsNewerMac: return "Compressing needs macOS 13.4 or later."
            case .notSmaller: return "This PDF cannot be made smaller, so nothing was saved."
            }
        }
    }

    private static func document(_ url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: url), !document.isLocked else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        return document
    }

    static func merged(_ urls: [URL]) throws -> Data {
        let result = PDFDocument()
        // The sources must outlive the write: copied pages still draw from them.
        let sources = try urls.map(document)
        for source in sources {
            for index in 0..<source.pageCount {
                if let page = source.page(at: index)?.copy() as? PDFPage {
                    result.insert(page, at: result.pageCount)
                }
            }
        }
        guard let data = result.dataRepresentation() else { throw Failure.unreadable("the result") }
        withExtendedLifetime(sources) {}
        return data
    }

    static func compressed(_ url: URL) throws -> Data {
        let source = try document(url)
        guard #available(macOS 13.4, *) else { throw Failure.needsNewerMac }
        let options: [PDFDocumentWriteOption: Any] = [.saveImagesAsJPEGOption: true,
                                                      .optimizeImagesForScreenOption: true]
        guard let data = source.dataRepresentation(options: options) else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        let before = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard data.count < before else { throw Failure.notSmaller }
        return data
    }
}
