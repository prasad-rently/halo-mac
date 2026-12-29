import Quartz
import SwiftUI

// MARK: - Overlays  (F-077)
//
// The ⌘K action sheet and the panels it leads to, shared by Quick Search and
// the search page.

struct FinderOverlayView: View {
    @ObservedObject var model: FinderViewModel

    var body: some View {
        if let overlay = model.overlay {
            ZStack {
                Color.black.opacity(0.35).onTapGesture { model.overlay = nil }
                Group {
                    switch overlay {
                    case .actions: FinderActionSheet(model: model).frame(width: 340)
                    case .openWith: FinderOpenWith(model: model).frame(width: 320)
                    case .send: FinderSend(model: model).frame(width: 320)
                    case .tags: FinderTagEditor(model: model).frame(width: 340)
                    case .info: FinderInspector(items: model.selectedItems).frame(width: 320, height: 420)
                    case .preview: FinderPreview(model: model).frame(maxWidth: 640, maxHeight: 460)
                    case .trash(let plan): FinderTrashConfirm(model: model, plan: plan).frame(width: 420)
                    }
                }
                .finderSurface(radius: 24, floating: true)
                .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
                .padding(16)
            }
        }
    }
}

struct FinderActionSheet: View {
    @ObservedObject var model: FinderViewModel

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                tile("Open", "arrow.up.forward.square", "↩", .haloAccent) { model.open() }
                tile("Preview", "eye", "⌘Y", .haloCyan) { model.show(.preview) }
                tile("Share", "square.and.arrow.up", "⌘⇧S", .haloGreen) { model.share() }
                tile("Send", "paperplane", "⌘⇧H", .haloPurple) { model.show(.send) }
            }
            VStack(spacing: 0) {
                row("Open With…", "⌘O") { model.show(.openWith) }
                row("Get Info", "⌘I") { model.show(.info) }
                row("Reveal in Finder", "⌘R") { model.reveal() }
                row("Copy File", "⌘C") { model.copyFiles() }
                row("Copy Path", "⌥⌘C") { model.copy(.path) }
                row("Copy Name", "⇧⌘C") { model.copy(.name) }
                row("Copy Folder Path", "⌃⌘C") { model.copy(.folderPath) }
                row("Copy Details", "⌥⇧⌘C") { model.copy(.details) }
                Menu {
                    ForEach(FileActions.TextForm.allCases, id: \.self) { form in
                        Button(form.title) { model.copy(form) }
                    }
                } label: {
                    Text("Copy As").font(HaloFont.body(12.5)).foregroundColor(.haloText)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                row("Open in Terminal", "") {
                    if let item = model.selectedItems.first { FileActions.openInTerminal(item) }
                    model.overlay = nil
                    model.onDismiss()
                }
                row("AirDrop", "") { model.overlay = nil; FileActions.airDrop(model.selectedItems) }
                row("Attach to Mail", "") { model.overlay = nil; FileActions.mail(model.selectedItems) }
                row("Edit Tags…", "⌘T") { model.show(.tags) }
            }
            Button { model.requestTrash() } label: {
                Text("Move to Trash…  ⌘⌫")
                    .font(HaloFont.body(13, weight: .semibold))
                    .foregroundColor(.haloRed)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Color.haloRed.opacity(0.16)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
    }

    private func tile(_ title: String, _ icon: String, _ keys: String, _ color: Color,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17)).foregroundColor(color)
                Text(title).font(HaloFont.body(12, weight: .semibold)).foregroundColor(.haloText)
                Text(keys).font(HaloFont.body(10)).foregroundColor(.finderText2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row(_ title: String, _ keys: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(HaloFont.body(12.5)).foregroundColor(.haloText)
                Spacer()
                Text(keys).font(HaloFont.body(11)).foregroundColor(.finderText2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct FinderOpenWith: View {
    @ObservedObject var model: FinderViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Open With").font(HaloFont.display(15, weight: .bold)).foregroundColor(.haloText)
            let apps = model.selectedItems.first.map(FileActions.applications(toOpen:)) ?? []
            if apps.isEmpty {
                Text("No app says it can open this.").font(HaloFont.body(12)).foregroundColor(.finderText2)
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(apps, id: \.self) { app in
                        Button { model.open(with: app) } label: {
                            HStack {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                                    .resizable().frame(width: 22, height: 22)
                                Text(app.deletingPathExtension().lastPathComponent)
                                    .font(HaloFont.body(12.5)).foregroundColor(.haloText)
                                Spacer()
                            }
                            .padding(5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(16)
    }
}

private struct FinderSend: View {
    @ObservedObject var model: FinderViewModel
    @ObservedObject private var share = LocalShareManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Send with HaloShare").font(HaloFont.display(15, weight: .bold)).foregroundColor(.haloText)
            if share.discoveredDevices.isEmpty {
                Text("Looking for devices on this network…")
                    .font(HaloFont.body(12)).foregroundColor(.finderText2)
            }
            ForEach(share.discoveredDevices) { device in
                FinderPill(title: device.alias, icon: "paperplane") { model.send(to: device) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .task { await share.start() }
    }
}

private struct FinderTagEditor: View {
    @ObservedObject var model: FinderViewModel
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tags").font(HaloFont.display(15, weight: .bold)).foregroundColor(.haloText)
            TextField("Work, Paid", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
            Text("Separate tags with commas. These are the tags Finder shows.")
                .font(HaloFont.body(11)).foregroundColor(.finderText2)
            HStack {
                Spacer()
                FinderPill(title: "Cancel") { model.overlay = nil }
                FinderPill(title: "Save", prominent: true, action: save)
            }
        }
        .padding(16)
        .onAppear {
            if let item = model.selectedItems.first, model.selectedItems.count == 1 {
                text = FileActions.tags(of: item).joined(separator: ", ")
            }
            focused = true
        }
    }

    private func save() {
        let tags = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let refused = model.selectedItems.filter { !FileActions.setTags(tags, on: $0) }
        model.overlay = nil
        model.notice = refused.isEmpty ? "Tags saved" : "Some files would not take tags."
    }
}

private struct QuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem as? NSURL != url as NSURL { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

private struct FinderPreview: View {
    @ObservedObject var model: FinderViewModel

    var body: some View {
        if let item = model.current?.item {
            VStack(spacing: 8) {
                Text(item.name).font(HaloFont.body(12, weight: .semibold)).foregroundColor(.haloText).lineLimit(1)
                if item.isCloudOnly {
                    Text("This file is in iCloud and not downloaded. Open it to download it.")
                        .font(HaloFont.body(12)).foregroundColor(.finderText2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    QuickLookView(url: item.url)
                }
            }
            .padding(14)
        }
    }
}

struct FinderTrashConfirm: View {
    @ObservedObject var model: FinderViewModel
    let plan: TrashPlan

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "trash").font(.system(size: 30)).foregroundColor(.haloRed)
            Text(title).font(HaloFont.display(18, weight: .bold)).foregroundColor(.haloText)
            if !plan.items.isEmpty {
                Text("\(ByteCountFormatter.string(fromByteCount: plan.totalSize, countStyle: .file)) · restore from the Trash in Finder")
                    .font(HaloFont.body(12)).foregroundColor(.finderText2)
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(plan.items) { item in
                            HStack {
                                Text(item.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(FinderText.size(item)).foregroundColor(.finderText2)
                            }
                            .font(HaloFont.body(12))
                            .foregroundColor(.haloText)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(Color.white.opacity(0.06)))
                            .help(item.path)
                        }
                    }
                }
                .frame(maxHeight: min(CGFloat(plan.items.count) * 32, 180))
            }
            ForEach(notes, id: \.self) { note in
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(HaloFont.body(11.5))
                    .foregroundColor(.haloAmber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                FinderPill(title: "Cancel") { model.overlay = nil }
                if !plan.items.isEmpty {
                    FinderPill(title: "Move to Trash", icon: "trash", tint: .haloRed) { model.confirmTrash(plan) }
                }
            }
        }
        .padding(20)
    }

    private var title: String {
        if plan.items.isEmpty { return "Nothing can be moved" }
        return plan.items.count == 1 ? "Move 1 item to Trash?" : "Move \(plan.items.count) items to Trash?"
    }

    private var notes: [String] {
        var notes = plan.warnings
        if !plan.noTrash.isEmpty {
            notes.append("\(plan.noTrash.count) stay put: that drive has no Trash.")
        }
        if !plan.refused.isEmpty {
            notes.append("\(plan.refused.count) stay put: system and main folders are not moved.")
        }
        return notes
    }
}

/// Copy entries for a result's context menu.
struct FinderCopyMenu: View {
    @ObservedObject var model: FinderViewModel
    let result: SearchResult

    var body: some View {
        Button("Copy Path") { model.copy(.path, from: result) }
        Button("Copy Name") { model.copy(.name, from: result) }
        Button("Copy Folder Path") { model.copy(.folderPath, from: result) }
        Button("Copy Details") { model.copy(.details, from: result) }
        Menu("Copy As") {
            ForEach(FileActions.TextForm.allCases, id: \.self) { form in
                Button(form.title) { model.copy(form, from: result) }
            }
        }
    }
}
