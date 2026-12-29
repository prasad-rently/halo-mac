// Benchmarks the real M1 index code. Prints counts and timings only.
//
//   xcrun swiftc -O -parse-as-library -swift-version 5 ../../Halo/Core/Finder/*.swift m1_bench.swift -o m1 -lsqlite3
//   ./m1 scan <rootToIndex> <workDir>      synthetic search, scan, change latency
//   ./m1 reload <indexDir>                 launch-time load, memory and search
import Foundation

func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return Int(info.phys_footprint / 1_048_576)
}

func pct(_ xs: [Double], _ p: Double) -> Int {
    let s = xs.sorted()
    return Int(s[min(s.count - 1, Int(Double(s.count) * p))])
}

func keystrokes(_ terms: [String]) -> [String] {
    terms.flatMap { term in (1...term.count).map { String(term.prefix($0)) } }
}

let terms = ["report", "invoice", "readme", "config", "meeting", "halofinder", "package.json",
             "screen shot", "img_2024", "zzqxvw", "pdfs last week over 2 mb", "ext:swift view",
             "raedme", "hfr", "*.png icon"]

func criteria(_ text: String) -> (NameIndex.Criteria, [String]) {
    let query = QueryParser.parse(text)
    var c = NameIndex.Criteria()
    c.groups = query.groups.map { $0.map(NameIndex.fold) }
    var scopes: [String] = []
    for filter in query.filters {
        switch filter.value {
        case .extensions(let list): c.suffixes += list.map { NameIndex.fold("." + $0) }
        case .kind(let kind): c.suffixes += kind.extensions.map { NameIndex.fold("." + $0) }
        case .minSize(let v): c.minSize = v
        case .modifiedSince(let d): c.modifiedSince = Int64(d.timeIntervalSince1970)
        case .folder(let f): scopes.append(f)
        default: break
        }
    }
    return (c, scopes)
}

func report(_ label: String, _ run: (NameIndex.Criteria, [String]) async -> Void) async {
    var times: [Double] = []
    for text in keystrokes(terms) {
        let (c, scopes) = criteria(text)
        let t = now()
        await run(c, scopes)
        times.append((now() - t) * 1000)
    }
    print("\(label) (\(times.count) keystrokes): p50 \(pct(times, 0.5)) ms, p95 \(pct(times, 0.95)) ms, max \(pct(times, 1)) ms")
}

func synthetic(_ count: Int) async {
    let words = ["report", "invoice", "draft", "photo", "scan", "notes", "budget", "plan", "config",
                 "index", "main", "test", "view", "model", "Halo", "Finder", "client", "meeting"]
    let before = footprintMB()
    var index = NameIndex()
    index.reserve(count)
    for i in 0..<count {
        let name = "\(words[i % words.count])_\(words[(i / 13) % words.count])_\(i).\(["pdf", "png", "swift", "json"][i % 4])"
        index.append(IndexRow(id: Int32(i + 1), directory: 1, name: name, size: Int64(i), modified: 1_700_000_000,
                              created: 1_700_000_000, flags: []))
    }
    print("synthetic \(count) names: +\(footprintMB() - before) MB")
    await report("  search") { c, _ in _ = index.search(c) }
    await report("  search with typo pass") { c, _ in
        var c = c
        c.allowTypo = true
        _ = index.search(c)
    }
}

@main struct Main {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let args = CommandLine.arguments

        if args[1] == "reload" {
            let index = try FileIndex(folder: URL(fileURLWithPath: args[2]))
            let t = now()
            let usable = try await index.load(rules: ExclusionRules())
            let summary = await index.summary()
            print("  reload in a fresh process: \(summary.files) entries in \(String(format: "%.1f", now() - t)) s, complete: \(usable), memory \(footprintMB()) MB")
            await report("  search") { c, scopes in _ = await index.search(c, folderScope: scopes) }
            return
        }

        await synthetic(1_000_000)
        let root = args[2]
        let work = URL(fileURLWithPath: args[3])
        var rules = ExclusionRules()
        rules.folderNames = ExclusionRules.trashFolderNames
        rules.paths = ExclusionRules.promptingPaths(home: root)

        for (name, label, extra) in [("m1-default", "build folders skipped (default)", ExclusionRules.buildFolderNames),
                                     ("m1-all", "everything", [])] {
            var r = rules
            r.folderNames.formUnion(extra)
            let index = try FileIndex(folder: work.appendingPathComponent(name))
            let t = now()
            await index.rebuild(roots: [root], rules: r, threads: 4)
            let summary = await index.summary()
            print("\(label): \(summary.files) entries, scan \(String(format: "%.1f", now() - t)) s, \(summary.unreadableFolders) unreadable folders, memory after first scan \(footprintMB()) MB")
        }

        // AC-1: how long until a create, rename and delete show up through FSEvents.
        let test = work.appendingPathComponent("watch")
        try FileManager.default.createDirectory(at: test, withIntermediateDirectories: true)
        let index = try FileIndex(folder: work.appendingPathComponent("m1-watch"))
        await index.rebuild(roots: [test.path], rules: ExclusionRules(), threads: 2)
        let watcher = IndexWatcher { changes, _ in
            Task { await index.apply(changes: changes.map { ($0.path, $0.recursive) }) }
        }
        watcher.start(roots: [FileIndex.canonical(test.path)], since: nil)
        try await Task.sleep(nanoseconds: 500_000_000)

        func wait(_ name: String, _ expected: Int) async -> Double {
            var c = NameIndex.Criteria()
            c.groups = [[NameIndex.fold(name)]]
            c.subsequence = false
            c.includeHidden = true
            let t = now()
            while now() - t < 15 {
                let found = await index.search(c).hits.filter { $0.item.name == name }.count
                if found == expected { return now() - t }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return -1
        }
        let sub = test.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let a = sub.appendingPathComponent("watched-alpha.txt"), b = sub.appendingPathComponent("watched-beta.txt")
        try "x".write(to: a, atomically: false, encoding: .utf8)
        print(String(format: "create visible after %.2f s", await wait("watched-alpha.txt", 1)))
        try FileManager.default.moveItem(at: a, to: b)
        let renamed = await wait("watched-beta.txt", 1)
        let old = await wait("watched-alpha.txt", 0)
        print(String(format: "rename visible after %.2f s (old name gone after a further %.2f s)", renamed, old))
        try FileManager.default.trashItem(at: b, resultingItemURL: nil)
        print(String(format: "trash visible after %.2f s", await wait("watched-beta.txt", 0)))
        watcher.stop()
    }
}
