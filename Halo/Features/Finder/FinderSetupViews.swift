import AppKit
import SwiftUI

// MARK: - First run and settings  (F-077)

struct FinderPlace: Identifiable, Equatable {
    let path: String
    let title: String
    let detail: String
    let icon: String
    var id: String { path }

    static func available() -> [FinderPlace] {
        // A sandboxed build may only read folders the user picks.
        if FinderService.isSandboxed { return [] }
        let home = NSHomeDirectory()
        var places = [
            FinderPlace(path: home, title: "Home folder", detail: "Documents, Downloads, Desktop, iCloud Drive and more", icon: "house"),
            FinderPlace(path: "/Applications", title: "Applications", detail: "Installed apps", icon: "square.grid.2x2"),
        ]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey, .volumeIsBrowsableKey, .volumeIsRootFileSystemKey],
                                                            options: .skipHiddenVolumes) ?? []
        for url in volumes {
            let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsBrowsableKey, .volumeIsRootFileSystemKey])
            guard values?.volumeIsLocal == true, values?.volumeIsBrowsable == true,
                  values?.volumeIsRootFileSystem != true else { continue }
            places.append(FinderPlace(path: url.path, title: url.lastPathComponent, detail: "Connected drive", icon: "externaldrive"))
        }
        return places
    }
}

struct FinderFirstRun: View {
    @ObservedObject private var service = FinderService.shared
    @State private var chosen: Set<String> = []
    @State private var extra: [String] = []
    @State private var developer = false
    @State private var places: [FinderPlace] = []

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("What should Halo find?").font(HaloFont.display(24, weight: .bold)).foregroundColor(.haloText)
                Text("The index stays on this Mac. Nothing is uploaded.")
                    .font(HaloFont.body(13)).foregroundColor(.finderText2)
                access
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(places) { place in card(place) }
                    ForEach(extra, id: \.self) { path in
                        card(FinderPlace(path: path, title: (path as NSString).lastPathComponent,
                                         detail: "Chosen folder", icon: "folder"))
                    }
                }
                FinderPill(title: "Add folder…", icon: "plus", action: addFolder)
                Toggle("Also include developer folders (node_modules, build output)", isOn: $developer)
                    .toggleStyle(.switch)
                    .font(HaloFont.body(12))
                FinderPill(title: "Start indexing", prominent: true) {
                    var settings = service.settings
                    settings.roots = chosen.sorted()
                    settings.includeBuildFolders = developer
                    service.settings = settings
                }
                .disabled(chosen.isEmpty)
                .opacity(chosen.isEmpty ? 0.4 : 1)
                Text("macOS may ask before Halo reads Desktop, Documents, Downloads or a drive.")
                    .font(HaloFont.body(11)).foregroundColor(.finderText2)
            }
            .padding(28)
            .frame(maxWidth: 620)
            .finderSurface(radius: 28)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            places = FinderPlace.available()
            chosen = Set(places.prefix(2).map(\.path))
            service.refreshPermissions()
        }
    }

    @ViewBuilder
    private var access: some View {
        if FinderService.isSandboxed {
            Text("This build can only search folders you add.")
                .font(HaloFont.body(12)).foregroundColor(.haloAmber)
        } else if service.hasFullDiskAccess {
            Label("Full Disk Access is on", systemImage: "checkmark.circle")
                .font(HaloFont.body(12)).foregroundColor(.haloGreen)
        } else {
            HStack {
                Text("Full Disk Access is off, so Mail, Messages and some Library folders are left out.")
                    .font(HaloFont.body(12)).foregroundColor(.haloAmber)
                    .fixedSize(horizontal: false, vertical: true)
                FinderPill(title: "Turn on") { FinderStatusBanner.openFullDiskAccess() }
            }
        }
    }

    private func card(_ place: FinderPlace) -> some View {
        let on = chosen.contains(place.path)
        return Button {
            if on { chosen.remove(place.path) } else { chosen.insert(place.path) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: place.icon).font(.system(size: 18)).foregroundColor(.haloAccent).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.title).font(HaloFont.body(13, weight: .semibold)).foregroundColor(.haloText)
                    Text(place.detail).font(HaloFont.body(11)).foregroundColor(.finderText2).lineLimit(2)
                }
                Spacer()
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundColor(on ? .haloAccent : .finderText2)
            }
            .padding(14)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(on ? Color.haloAccent : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func addFolder() {
        for path in FinderFolderPicker.choose() where !extra.contains(path) {
            extra.append(path)
            chosen.insert(path)
        }
    }
}

enum FinderFolderPicker {
    @MainActor
    static func choose() -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls.map(\.path) : []
    }
}

struct FinderSettingsTab: View {
    @ObservedObject private var service = FinderService.shared
    @AppStorage(QuickSearchShortcut.defaultsKey) private var shortcut = QuickSearchShortcut.optionSpace.rawValue
    @State private var shortcutTaken = false
    @State private var confirmForget = false

    var body: some View {
        Form {
            Section("Quick Search") {
                Picker("Shortcut", selection: $shortcut) {
                    ForEach(QuickSearchShortcut.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if shortcutTaken {
                    Text("Another app is using that shortcut.").font(.caption).foregroundStyle(Color.haloAmber)
                }
            }
            Section("What gets searched") {
                Toggle("Hidden files", isOn: $service.settings.showHidden)
                Toggle("Inside files (uses Spotlight's content index)", isOn: $service.settings.searchInsideFiles)
                Toggle("Developer folders (node_modules, build output)", isOn: $service.settings.includeBuildFolders)
                folders("Places", \.roots)
                folders("Excluded places", \.excluded)
                folders("Private folders (names found, contents never searched)", \.privateFolders)
            }
            Section("Index") {
                Text("\(service.summary.files.formatted()) files")
                Toggle("Scan gently in Low Power Mode", isOn: $service.settings.pauseOnLowPower)
                HStack {
                    Button("Rebuild") { service.rebuild() }
                    Button("Forget Index", role: .destructive) { confirmForget = true }
                        .confirmationDialog("Forget the search index?", isPresented: $confirmForget) {
                            Button("Forget Index", role: .destructive) { Task { await service.forgetIndex() } }
                        } message: {
                            Text("Halo stops searching until you choose places again. Your files are not touched.")
                        }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: shortcut) { value in
            shortcutTaken = !QuickSearchHotKey.shared.register(QuickSearchShortcut(rawValue: value) ?? .optionSpace)
        }
    }

    private func folders(_ title: String, _ key: WritableKeyPath<FinderSettings, [String]>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Button("Add…") {
                    let added = FinderFolderPicker.choose().filter { !service.settings[keyPath: key].contains($0) }
                    service.settings[keyPath: key] += added
                }
            }
            ForEach(service.settings[keyPath: key], id: \.self) { path in
                HStack {
                    Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { service.settings[keyPath: key].removeAll { $0 == path } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove")
                }
            }
        }
    }
}
