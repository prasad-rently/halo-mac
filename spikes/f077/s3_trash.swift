// F-077 spike S3: FileManager.trashItem across volume types.
// Only ever touches files it has just created itself.
//
//   xcrun swiftc -O s3_trash.swift -o s3
//   ./s3 [--recycle] <dir> <label> [<dir> <label>]...
//
// --recycle uses NSWorkspace.recycle instead of trashItem, for comparison.
import AppKit
import Foundation

let fm = FileManager.default
var args = Array(CommandLine.arguments.dropFirst())
let useRecycle = args.first == "--recycle"
if useRecycle { args.removeFirst() }

/// True when the Trash's .DS_Store holds a Put Back record ("ptbL"/"ptbN")
/// close to our file name. Returns nil when the .DS_Store cannot be read.
func putBackRecord(trashDir: URL, name: String) -> String {
    let store = trashDir.appendingPathComponent(".DS_Store")
    for _ in 0..<20 {
        do {
            let data = try Data(contentsOf: store)
            let utf16 = name.data(using: .utf16BigEndian)!
            var from = data.startIndex
            while let r = data.range(of: utf16, in: from..<data.endIndex) {
                let tail = data[r.upperBound..<min(data.endIndex, r.upperBound + 4)]
                if tail == Data("ptbL".utf8) || tail == Data("ptbN".utf8) { return "yes" }
                from = r.upperBound
            }
        } catch let e as NSError where e.code == NSFileReadNoPermissionError {
            return "unreadable (no Full Disk Access)"
        } catch {}
        Thread.sleep(forTimeInterval: 0.5)
    }
    return "no record after 10 s"
}

print("| place | method | result | landed in | Put Back record |")
print("|---|---|---|---|---|")
let method = useRecycle ? "NSWorkspace.recycle" : "trashItem"
while args.count >= 2 {
    let dir = URL(fileURLWithPath: args.removeFirst())
    let label = args.removeFirst()
    let name = "halo-spike-f077-\(UInt32.random(in: 0x100000...0xffffff)).txt"
    let folder = dir.appendingPathComponent("HaloSpikeF077")
    let file = folder.appendingPathComponent(name)
    do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try "spike file, safe to delete\n".write(to: file, atomically: false, encoding: .utf8)
    } catch {
        print("| \(label) | \(method) | could not create test file (\((error as NSError).code)) | — | — |")
        continue
    }
    var landed: URL?
    var failure: NSError?
    if useRecycle {
        var done = false
        NSWorkspace.shared.recycle([file]) { map, error in
            landed = map[file] ?? map.values.first
            failure = error as NSError?
            done = true
        }
        let deadline = Date(timeIntervalSinceNow: 15)
        while !done && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    } else {
        do {
            var out: NSURL?
            try fm.trashItem(at: file, resultingItemURL: &out)
            landed = out as URL?
        } catch { failure = error as NSError }
    }
    let stillThere = fm.fileExists(atPath: file.path)
    if let landed {
        let trash = landed.deletingLastPathComponent()
        // Describe the Trash by its folder names only, not by a full path.
        let comps = trash.pathComponents
        let shown = comps.contains(".Trashes") ? "volume .Trashes/<uid>"
            : comps.last == ".Trash" ? (comps.contains("Mobile Documents") ? "iCloud .Trash" : "~/.Trash") : "other"
        print("| \(label) | \(method) | trashed | \(shown) | \(putBackRecord(trashDir: trash, name: landed.lastPathComponent)) |")
    } else {
        print("| \(label) | \(method) | refused: \(failure?.domain ?? "?") \(failure?.code ?? 0); original \(stillThere ? "still there" : "GONE") | — | — |")
    }
}
