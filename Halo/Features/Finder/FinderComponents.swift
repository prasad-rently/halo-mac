import AppKit
import Quartz
import QuickLookThumbnailing
import SwiftUI

// MARK: - Surfaces
//
// Floating, translucent, rounded, no dividers (spec §15). Reduce Transparency
// makes surfaces solid; Increase Contrast adds a border.

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}

private struct FinderSurface: ViewModifier {
    var radius: CGFloat
    var floating: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if reduceTransparency {
                    shape.fill(Color.haloSurface)
                } else if floating {
                    VisualEffect().overlay(Color.haloSurface.opacity(0.72)).clipShape(shape)
                } else {
                    shape.fill(Color.haloSurface.opacity(0.85))
                }
            }
            .overlay(shape.strokeBorder(Color.white.opacity(contrast == .increased ? 0.45 : 0.08)))
    }
}

extension View {
    /// `floating` blurs what is behind the window.
    func finderSurface(radius: CGFloat = 24, floating: Bool = false) -> some View {
        modifier(FinderSurface(radius: radius, floating: floating))
    }
}

/// Secondary text, light enough for contrast on the translucent surfaces.
extension Color {
    static let finderText2 = Color(hex: "#a7b0c4")
}

struct FinderPill: View {
    var title: String
    var icon: String?
    var prominent = false
    var tint: Color?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                if !title.isEmpty { Text(title).lineLimit(1) }
            }
            .font(HaloFont.body(12, weight: .medium))
            .foregroundColor(tint ?? .haloText)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                if prominent {
                    Capsule().fill(LinearGradient(colors: [.haloAccent, .haloAccent2],
                                                  startPoint: .leading, endPoint: .trailing))
                } else {
                    Capsule().fill(Color.white.opacity(0.09))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Thumbnails
//
// Loaded after a short pause so that dragging the scroll bar does not start a
// request per card, and cached by cost (spike S4).

@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() { cache.totalCostLimit = 64_000_000 }

    func image(for item: IndexedItem, size: CGFloat) async -> NSImage? {
        let key = "\(Int(size))|\(Int(item.modified.timeIntervalSince1970))|\(item.path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        // A cloud-only file would be downloaded to make a picture of it.
        guard !item.isCloudOnly, !item.isDirectory else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: size, height: size),
                                                   scale: 2, representationTypes: .thumbnail)
        guard let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        else { return nil }
        let image = made.nsImage
        cache.setObject(image, forKey: key, cost: made.cgImage.bytesPerRow * made.cgImage.height)
        return image
    }
}

struct FinderThumbnail: View {
    let item: IndexedItem
    var size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .task(id: item.path) {
            image = nil
            try? await Task.sleep(nanoseconds: 80_000_000)
            if Task.isCancelled { return }
            image = await ThumbnailCache.shared.image(for: item, size: size)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Text

enum FinderText {
    static func place(_ item: IndexedItem) -> String {
        let home = NSHomeDirectory()
        var parent = item.parentPath
        if parent == home { return "Home" }
        if parent.hasPrefix(home + "/") { parent = String(parent.dropFirst(home.count + 1)) }
        return parent.split(separator: "/").suffix(3).joined(separator: " / ")
    }

    static func size(_ item: IndexedItem) -> String {
        item.isDirectory ? "Folder" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
    }

    /// The name with the typed words picked out.
    static func highlighted(_ name: String, words: [String]) -> AttributedString {
        var text = AttributedString(name)
        for word in words {
            if let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                text[range].foregroundColor = .haloAccent
            }
        }
        return text
    }
}

// MARK: - Rows

struct FinderResultRow: View {
    let result: SearchResult
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            FinderThumbnail(item: result.item, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(FinderText.highlighted(result.item.name, words: result.highlights))
                    .font(HaloFont.body(13, weight: .semibold))
                    .foregroundColor(.haloText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(HaloFont.body(11))
                    .foregroundColor(.finderText2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if result.item.isCloudOnly {
                Image(systemName: "icloud").foregroundColor(.finderText2).help("In iCloud, not downloaded")
            }
            Text(FinderText.size(result.item))
                .font(HaloFont.body(11))
                .foregroundColor(.finderText2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(selected ? Color.haloAccent.opacity(0.28) : .clear))
        .contentShape(Rectangle())
        .help(result.reason)
        .onDrag { NSItemProvider(contentsOf: result.item.url) ?? NSItemProvider() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(result.reason)
    }

    private var subtitle: String {
        if case .spotlight(let snippet?) = result.source { return snippet }
        return FinderText.place(result.item)
    }
}

// MARK: - Key handling

/// Sees key presses in its own window before the search field does.
struct FinderKeys: NSViewRepresentable {
    var handle: (NSEvent, _ textSelected: Bool) -> Bool

    final class Coordinator {
        var monitor: Any?
        var handle: ((NSEvent, Bool) -> Bool)?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.handle = handle
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view, weak coordinator] event in
            guard let window = view?.window, event.window === window, window.attachedSheet == nil else { return event }
            let textSelected = (window.firstResponder as? NSTextView).map { $0.selectedRange().length > 0 } ?? false
            return coordinator?.handle?(event, textSelected) == true ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.handle = handle }
}
