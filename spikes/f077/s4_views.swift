// F-077 spike S4: AppKit table and card grid, 100k items, Quick Look
// thumbnails, translucent panel, hosted in SwiftUI. All items are made up.
//
//   xcrun swiftc -O -parse-as-library s4_views.swift -o s4
//   ./s4 <workDir> table|grid|flowgrid [seconds] [--snapshot]
import AppKit
import QuartzCore
import QuickLookThumbnailing
import SwiftUI

func now() -> Double { CACurrentMediaTime() }

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return Double(info.phys_footprint) / 1_048_576
}

struct Item { let name: String; let detail: String; let url: URL; var id: Int }

// MARK: - Source files for thumbnails

func makeSources(_ dir: URL, count: Int) -> [URL] {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (0..<count).map { i in
        let isPDF = i % 3 == 0
        let url = dir.appendingPathComponent("sample\(i).\(isPDF ? "pdf" : "png")")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let w = 1200, h = 800
        func paint(_ c: CGContext) {
            c.setFillColor(NSColor(hue: CGFloat(i % 37) / 37, saturation: 0.6, brightness: 0.7, alpha: 1).cgColor)
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.setFillColor(NSColor.white.cgColor)
            for k in 0..<12 { c.fill(CGRect(x: 100, y: 100 + k * 50, width: 300 + (i * 31 + k * 97) % 600, height: 20)) }
        }
        if isPDF {
            var box = CGRect(x: 0, y: 0, width: w, height: h)
            let c = CGContext(url as CFURL, mediaBox: &box, nil)!
            c.beginPDFPage(nil); paint(c); c.endPDFPage(); c.closePDF()
        } else {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            paint(c)
            let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, c.makeImage()!, nil)
            CGImageDestinationFinalize(dest)
        }
        return url
    }
}

// MARK: - Thumbnails

final class Thumbs {
    static let shared = Thumbs()
    let cache = NSCache<NSNumber, NSImage>()
    var requested = 0, delivered = 0, cancelled = 0, failed = 0
    var latencies: [Double] = []
    let off = CommandLine.arguments.contains("--nothumbs")
    let deferred = CommandLine.arguments.contains("--defer")
    init() {
        if deferred { cache.totalCostLimit = 40 << 20 } else { cache.countLimit = 600 }
    }

    func load(_ item: Item, size: CGSize, stillWanted: @escaping () -> Bool, apply: @escaping (NSImage) -> Void) -> QLThumbnailGenerator.Request? {
        if off { return nil }
        if let img = cache.object(forKey: item.id as NSNumber) { apply(img); return nil }
        // Deferred: only ask once a cell has stayed put for a moment.
        if deferred {
            let id = item.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                guard stillWanted() else { return }
                self.requested += 1
                let request = QLThumbnailGenerator.Request(fileAt: item.url, size: size, scale: 2, representationTypes: .thumbnail)
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                    DispatchQueue.main.async {
                        guard let rep else { return }
                        self.delivered += 1
                        self.cache.setObject(rep.nsImage, forKey: id as NSNumber,
                                             cost: rep.cgImage.bytesPerRow * rep.cgImage.height)
                        apply(rep.nsImage)
                    }
                }
            }
            return nil
        }
        let r = QLThumbnailGenerator.Request(fileAt: item.url, size: size, scale: 2, representationTypes: .thumbnail)
        requested += 1
        let t = now()
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { rep, error in
            DispatchQueue.main.async {
                if let rep {
                    self.delivered += 1
                    self.latencies.append(now() - t)
                    self.cache.setObject(rep.nsImage, forKey: item.id as NSNumber)
                    apply(rep.nsImage)
                } else if (error as NSError?)?.code != QLThumbnailError.requestCancelled.rawValue {
                    self.failed += 1
                }
            }
        }
        return r
    }

    func cancel(_ r: QLThumbnailGenerator.Request?) {
        if let r { QLThumbnailGenerator.shared.cancel(r); cancelled += 1 }
    }
}

// MARK: - Table

final class RowCell: NSTableCellView {
    let thumb = NSImageView()
    let title = NSTextField(labelWithString: "")
    let sub = NSTextField(labelWithString: "")
    var request: QLThumbnailGenerator.Request?
    var itemID = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.isEditable = true
        title.textColor = .white
        sub.textColor = NSColor(white: 1, alpha: 0.6)
        sub.font = .systemFont(ofSize: 11)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        textField = title
        imageView = thumb
        [thumb, title, sub].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        thumb.frame = NSRect(x: 6, y: 4, width: 36, height: 36)
        title.frame = NSRect(x: 52, y: 22, width: bounds.width - 60, height: 18)
        sub.frame = NSRect(x: 52, y: 5, width: bounds.width - 60, height: 15)
    }
}

final class TableSource: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var items: [Item] = []
    var cellsMade = 0
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? RowCell ?? {
            let c = RowCell(frame: .zero); c.identifier = id; cellsMade += 1; return c
        }()
        let item = items[row]
        Thumbs.shared.cancel(cell.request)
        cell.itemID = item.id
        cell.title.stringValue = item.name
        cell.sub.stringValue = item.detail
        cell.thumb.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        cell.request = Thumbs.shared.load(item, size: CGSize(width: 36, height: 36), stillWanted: { [weak cell] in cell?.itemID == item.id }) { [weak cell] img in
            guard let cell, cell.itemID == item.id else { return }
            cell.thumb.image = img
            cell.request = nil
        }
        return cell
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        items[row].url as NSURL
    }
}

// MARK: - Grid

final class Card: NSCollectionViewItem {
    let thumb = NSImageView()
    let nameLabel = NSTextField(labelWithString: "")
    let sub = NSTextField(labelWithString: "")
    var request: QLThumbnailGenerator.Request?
    var itemID = -1

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 170, height: 160))
        view.wantsLayer = true
        view.layer?.cornerRadius = 14
        view.layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
        thumb.frame = NSRect(x: 8, y: 48, width: 154, height: 104)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 10
        thumb.layer?.masksToBounds = true
        nameLabel.frame = NSRect(x: 10, y: 24, width: 150, height: 17)
        nameLabel.textColor = .white
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.isEditable = true
        sub.frame = NSRect(x: 10, y: 7, width: 150, height: 15)
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = NSColor(white: 1, alpha: 0.6)
        [thumb, nameLabel, sub].forEach(view.addSubview)
        textField = nameLabel
        imageView = thumb
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        Thumbs.shared.cancel(request)
        request = nil
    }
    func configure(_ item: Item) {
        Thumbs.shared.cancel(request)
        itemID = item.id
        nameLabel.stringValue = item.name
        sub.stringValue = item.detail
        thumb.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        request = Thumbs.shared.load(item, size: CGSize(width: 154, height: 104), stillWanted: { [weak self] in self?.itemID == item.id }) { [weak self] img in
            guard let self, self.itemID == item.id else { return }
            self.thumb.image = img
            self.request = nil
        }
    }
}

/// Fixed-size grid whose attributes are arithmetic, so 100k items cost nothing to lay out.
final class FixedGridLayout: NSCollectionViewLayout {
    let item = NSSize(width: 170, height: 160), gap: CGFloat = 14
    var columns = 1, count = 0, width: CGFloat = 0
    override func prepare() {
        guard let cv = collectionView else { return }
        width = cv.enclosingScrollView?.contentSize.width ?? cv.bounds.width
        columns = max(1, Int((width - gap) / (item.width + gap)))
        count = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
    }
    override var collectionViewContentSize: NSSize {
        NSSize(width: width, height: CGFloat((count + columns - 1) / columns) * (item.height + gap) + gap)
    }
    func attributes(_ i: Int) -> NSCollectionViewLayoutAttributes {
        let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: i, section: 0))
        a.frame = NSRect(x: gap + CGFloat(i % columns) * (item.width + gap),
                         y: gap + CGFloat(i / columns) * (item.height + gap),
                         width: item.width, height: item.height)
        return a
    }
    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard count > 0 else { return [] }
        let row = item.height + gap
        let first = max(0, Int(rect.minY / row) * columns)
        let last = min(count, (Int(rect.maxY / row) + 1) * columns)
        return first < last ? (first..<last).map(attributes) : []
    }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        attributes(indexPath.item)
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { newBounds.width != width }
}

final class GridSource: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    var items: [Item] = []
    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
    func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt ip: IndexPath) -> NSCollectionViewItem {
        let card = cv.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("card"), for: ip) as! Card
        card.configure(items[ip.item])
        return card
    }
    func collectionView(_ cv: NSCollectionView, pasteboardWriterForItemAt ip: IndexPath) -> NSPasteboardWriting? {
        items[ip.item].url as NSURL
    }
}

// MARK: - SwiftUI host

struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct Hosted: NSViewRepresentable {
    let view: NSScrollView
    func makeNSView(context: Context) -> NSScrollView { view }
    func updateNSView(_ v: NSScrollView, context: Context) {}
}

struct Root: View {
    let scroll: NSScrollView
    var body: some View {
        ZStack {
            Glass()
            Hosted(view: scroll)
                .background(Color(red: 0.05, green: 0.07, blue: 0.13).opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .padding(16)
        }
    }
}

// MARK: - Harness

final class Harness: NSObject, NSApplicationDelegate {
    let work: URL, mode: String, seconds: Double, snapshot: Bool
    var window: NSWindow!
    let scroll = NSScrollView()
    let tableSource = TableSource(), gridSource = GridSource()
    var table: NSTableView?, grid: NSCollectionView?
    var link: CADisplayLink?
    var stamps: [Double] = [], work_ms: [Double] = []
    var phase = 0, phaseStart = 0.0, y: CGFloat = 0
    var phases: [(String, CGFloat?)] = []

    init(work: URL, mode: String, seconds: Double, snapshot: Bool) {
        self.work = work; self.mode = mode; self.seconds = seconds; self.snapshot = snapshot
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let sources = makeSources(work.appendingPathComponent("thumbsrc"), count: 1200)
        let words = ["Report", "Invoice", "Draft", "Photo", "Scan", "Notes", "Budget", "Plan", "Summary", "Design"]
        let items = (0..<100_000).map { i in
            Item(name: "\(words[i % words.count]) \(words[(i / 7) % words.count]) \(i).pdf",
                 detail: "Folder \(i % 300) · \(1 + i % 900) KB", url: sources[i % sources.count], id: i)
        }
        let before = footprintMB()
        print("memory before views: \(Int(before)) MB")

        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1100, height: 720),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.level = .floating  // keep it unobscured, so frames are really drawn
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        window.contentView = NSHostingView(rootView: Root(scroll: scroll))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))

        let t = now()
        if mode == "table" {
            let tv = NSTableView()
            tv.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c")))
            tv.tableColumns[0].width = 1040
            tv.headerView = nil
            tv.rowHeight = 44
            tv.backgroundColor = .clear
            tv.style = .inset
            tv.allowsTypeSelect = true
            tv.allowsMultipleSelection = true
            tv.setDraggingSourceOperationMask(.copy, forLocal: false)
            tableSource.items = items
            tv.dataSource = tableSource
            tv.delegate = tableSource
            scroll.documentView = tv
            table = tv
        } else {
            let cv = NSCollectionView()
            if mode == "flowgrid" {
                let flow = NSCollectionViewFlowLayout()
                flow.itemSize = NSSize(width: 170, height: 160)
                flow.minimumLineSpacing = 14
                cv.collectionViewLayout = flow
            } else {
                cv.collectionViewLayout = FixedGridLayout()
            }
            cv.register(Card.self, forItemWithIdentifier: NSUserInterfaceItemIdentifier("card"))
            cv.backgroundColors = [.clear]
            cv.isSelectable = true
            cv.setDraggingSourceOperationMask(.copy, forLocal: false)
            gridSource.items = items
            cv.dataSource = gridSource
            cv.delegate = gridSource
            cv.frame = NSRect(origin: .zero, size: scroll.contentSize)
            scroll.documentView = cv
            cv.reloadData()
            grid = cv
        }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        print(String(format: "first rows on screen: %.0f ms (100,000 items)", (now() - t) * 1000))

        // Re-sort (reverse) and reload.
        let s = now()
        if let table { tableSource.items.reverse(); table.reloadData() }
        if let grid { gridSource.items.reverse(); grid.reloadData() }
        window.layoutIfNeeded(); window.displayIfNeeded(); CATransaction.flush()
        print(String(format: "reorder and reload: %.0f ms", (now() - s) * 1000))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.startScrolling() }
    }

    func startScrolling() {
        print("memory with views, idle: \(Int(footprintMB())) MB")
        print(String(format: "display: %d Hz, window visible: %@", window.screen?.maximumFramesPerSecond ?? 0,
                     window.occlusionState.contains(.visible) ? "yes" : "NO (frame numbers not valid)"))
        // nil step = jump through the whole list, like dragging the scroller.
        phases = [("steady scroll, 1,200 pt/s", 1200), ("fast scroll, 6,000 pt/s", 6000), ("scroller drag, whole list", nil)]
        link = window.contentView!.displayLink(target: self, selector: #selector(tick(_:)))
        // Ask for 60 Hz, the rate the §11 target is written for.
        link!.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link!.add(to: .main, forMode: .common)
        phaseStart = now()
    }

    @objc func tick(_ l: CADisplayLink) {
        let t = now()
        stamps.append(t)
        let height = scroll.documentView!.frame.height - scroll.contentSize.height
        let (label, speed) = phases[phase]
        if let speed {
            let dt = stamps.count > 1 ? t - stamps[stamps.count - 2] : 1.0 / 60
            y = min(height, y + speed * CGFloat(min(dt, 0.05)))
        } else {
            y = height * CGFloat((t - phaseStart) / seconds)
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        work_ms.append((now() - t) * 1000)

        if t - phaseStart >= seconds {
            let gaps = zip(stamps.dropFirst(), stamps).map { ($0 - $1) * 1000 }.sorted()
            let w = work_ms.sorted()
            let late = gaps.filter { $0 > 25 }.count  // missed at least one 60 Hz frame
            print(String(format: "%@: %d frames, gap p50 %.1f / p95 %.1f / max %.1f ms, frames late %d (%.1f%%), main-thread work p95 %.1f / max %.1f ms, memory %d MB",
                         label, gaps.count, gaps[gaps.count / 2], gaps[Int(Double(gaps.count) * 0.95)], gaps.last ?? 0,
                         late, Double(late) / Double(gaps.count) * 100,
                         w[Int(Double(w.count) * 0.95)], w.last ?? 0, Int(footprintMB())))
            stamps = []; work_ms = []; y = 0
            phase += 1
            phaseStart = now()
            if phase == phases.count { l.invalidate(); finish() }
        }
    }

    func finish() {
        let th = Thumbs.shared, lat = th.latencies.sorted()
        print(String(format: "thumbnails: %d requested, %d delivered, %d cancelled, %d failed, latency p50 %.0f / p95 %.0f ms",
                     th.requested, th.delivered, th.cancelled, th.failed,
                     lat.isEmpty ? 0 : lat[lat.count / 2] * 1000, lat.isEmpty ? 0 : lat[Int(Double(lat.count) * 0.95)] * 1000))
        // Back to the top, then check inline rename and the drag pasteboard.
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        window.layoutIfNeeded(); window.displayIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            var editing = false
            var writes = false
            if let t = self.table {
                t.selectRowIndexes([0], byExtendingSelection: false)
                t.editColumn(0, row: 0, with: nil, select: true)
                editing = t.currentEditor() != nil || self.window.firstResponder is NSTextView
                writes = self.tableSource.tableView(t, pasteboardWriterForRow: 0) != nil
            }
            if let g = self.grid, let card = g.item(at: IndexPath(item: 0, section: 0)) as? Card {
                editing = self.window.makeFirstResponder(card.nameLabel) && card.nameLabel.currentEditor() != nil
                writes = self.gridSource.collectionView(g, pasteboardWriterForItemAt: IndexPath(item: 0, section: 0)) != nil
            }
            print("inline rename field editor opened: \(editing ? "yes" : "no"); drag source writes a file URL: \(writes ? "yes" : "no") (a real drag was not performed)")
            if self.snapshot {
                self.window.makeFirstResponder(nil)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l", "\(self.window.windowNumber)", self.work.appendingPathComponent("s4-\(self.mode).png").path]
                try? p.run(); p.waitUntilExit()
                print("snapshot exit: \(p.terminationStatus)")
            }
            NSApp.terminate(nil)
        }
    }
}

@main struct Main {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let a = CommandLine.arguments
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let h = Harness(work: URL(fileURLWithPath: a[1]), mode: a[2], seconds: a.count > 3 ? Double(a[3]) ?? 8 : 8,
                        snapshot: a.contains("--snapshot"))
        app.delegate = h
        app.run()
    }
}
