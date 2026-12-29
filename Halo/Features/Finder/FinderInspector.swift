import SwiftUI

// MARK: - Inspector  (F-077 M6)

struct FinderInspector: View {
    let items: [IndexedItem]

    @State private var details: FileDetails?
    @State private var folder: FileDetails.FolderSize?
    @State private var digest: String?
    @State private var computing = false
    @State private var pasted = ""
    @State private var copied: String?
    @State private var hashTask: Task<Void, Never>?

    private var item: IndexedItem? { items.count == 1 ? items.first : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let item {
                    one(item)
                } else if items.isEmpty {
                    Text("Select a file to see its details.")
                        .font(HaloFont.body(12)).foregroundColor(.finderText2)
                } else {
                    Text("\(items.count) items").font(HaloFont.display(16, weight: .bold)).foregroundColor(.haloText)
                    section("", FileDetails.summary(of: items))
                    HStack(spacing: 6) {
                        FinderPill(title: "Copy Paths", icon: "doc.on.doc") {
                            copy("Paths", FileActions.text(of: items, as: .path))
                        }
                        FinderPill(title: "Copy Details") { copy("Details", FileActions.text(of: items, as: .details)) }
                    }
                    if let copied {
                        Text("\(copied) copied").font(HaloFont.body(10.5)).foregroundColor(.haloGreen)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .task(id: items.map(\.path)) { await load() }
        .onDisappear { hashTask?.cancel() }
    }

    @ViewBuilder
    private func one(_ item: IndexedItem) -> some View {
        FinderThumbnail(item: item, size: 120).frame(maxWidth: .infinity)
        HStack(alignment: .top) {
            Text(item.name)
                .font(HaloFont.display(15, weight: .bold))
                .foregroundColor(.haloText)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            copyButton("Name", item.name)
        }
        HStack(spacing: 6) {
            FinderPill(title: "Copy Path", icon: "doc.on.doc") { copy("Path", item.path) }
            FinderPill(title: "Copy Details") { copy("Details", details(of: item)) }
        }
        if let copied {
            Text("\(copied) copied").font(HaloFont.body(10.5)).foregroundColor(.haloGreen)
        }
        if let details {
            if !details.tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(details.tags, id: \.self) { tag in
                        Text(tag).font(HaloFont.body(11, weight: .medium)).foregroundColor(.haloText)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.haloAccent.opacity(0.25)))
                    }
                }
            }
            section("", details.general + (folder.map { [FileDetails.Row(label: "Size", value: describe($0))] } ?? []))
            section("", details.media)
            section("Where from", details.origin)
            if !details.origin.isEmpty {
                Text("“From” is recorded by apps and is not proof of source.")
                    .font(HaloFont.body(10.5)).foregroundColor(.finderText2)
            }
            section("Where", [FileDetails.Row(label: "Folder", value: item.parentPath),
                              FileDetails.Row(label: "Path", value: item.path)])
            if !item.isDirectory && !item.isCloudOnly { checksum(item) }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [FileDetails.Row]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                if !title.isEmpty {
                    Text(title).font(HaloFont.body(11, weight: .bold)).foregroundColor(.finderText2)
                }
                ForEach(rows) { row in
                    HStack(alignment: .top) {
                        Text(row.label).foregroundColor(.finderText2).frame(width: 84, alignment: .leading)
                        Text(row.value).foregroundColor(.haloText).textSelection(.enabled)
                        Spacer(minLength: 4)
                        copyButton(row.label, row.value)
                    }
                    .font(HaloFont.body(11.5))
                }
            }
        }
    }

    private func copyButton(_ label: String, _ value: String) -> some View {
        Button { copy(label, value) } label: {
            Image(systemName: "doc.on.doc").font(.system(size: 9.5)).foregroundColor(.finderText2)
        }
        .buttonStyle(.plain)
        .help("Copy \(label.lowercased())")
        .accessibilityLabel("Copy \(label.lowercased())")
    }

    private func copy(_ label: String, _ value: String) {
        FileActions.copy(text: value)
        copied = label
    }

    /// Everything the inspector is showing, as "Label: value" lines.
    private func details(of item: IndexedItem) -> String {
        var rows = (details?.general ?? []) + (details?.media ?? []) + (details?.origin ?? [])
        if let folder { rows.append(FileDetails.Row(label: "Size", value: describe(folder))) }
        var lines = ["Name: \(item.name)", "Path: \(item.path)"] + rows.map { "\($0.label): \($0.value)" }
        if let digest { lines.append("SHA-256: \(digest)") }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func checksum(_ item: IndexedItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("SHA-256").font(HaloFont.body(11, weight: .bold)).foregroundColor(.finderText2)
                Spacer()
                if computing {
                    ProgressView().controlSize(.small)
                } else if digest == nil {
                    FinderPill(title: "Compute") { compute(item) }
                }
            }
            if let digest {
                Text(digest).font(HaloFont.mono(10.5)).foregroundColor(.haloText).textSelection(.enabled)
                TextField("Paste to compare", text: $pasted).textFieldStyle(.roundedBorder)
                if !pasted.isEmpty {
                    let same = FileDetails.matches(pasted, digest: digest)
                    Label(same ? "Matches" : "Does not match", systemImage: same ? "checkmark.circle" : "xmark.circle")
                        .font(HaloFont.body(11.5))
                        .foregroundColor(same ? .haloGreen : .haloRed)
                }
            }
        }
    }

    private func describe(_ size: FileDetails.FolderSize) -> String {
        let bytes = ByteCountFormatter.string(fromByteCount: size.bytes, countStyle: .file)
        return "\(bytes) in \(size.files) files" + (size.finished ? "" : " so far…")
    }

    private func compute(_ item: IndexedItem) {
        computing = true
        let url = item.url
        hashTask = Task {
            let task = Task.detached(priority: .userInitiated) { FileDetails.sha256(of: url) }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { digest = result; computing = false }
        }
    }

    private func load() async {
        hashTask?.cancel()
        details = nil
        folder = nil
        digest = nil
        computing = false
        pasted = ""
        copied = nil
        guard let item else { return }
        // Arrowing through a list should not read every file passed over.
        try? await Task.sleep(nanoseconds: 100_000_000)
        if Task.isCancelled { return }
        details = FileDetails.load(item)
        guard item.isDirectory else { return }
        let path = item.path
        let (updates, continuation) = AsyncStream.makeStream(of: FileDetails.FolderSize.self)
        let task = Task.detached(priority: .utility) {
            continuation.yield(FileDetails.folderSize(of: path) { continuation.yield($0) })
            continuation.finish()
        }
        await withTaskCancellationHandler {
            for await size in updates where !Task.isCancelled { folder = size }
        } onCancel: { task.cancel() }
    }
}
