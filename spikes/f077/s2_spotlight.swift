// F-077 spike S2: NSMetadataQuery coverage and latency.
// Only files this spike creates are named in the output; everything else is a count.
//
//   xcrun swiftc -O s2_spotlight.swift -o s2
//   ./s2 latency                       query latency and result counts
//   ./s2 coverage [extraDir label]...  create test files, wait, report which are found
//   ./s2 rename                        how long a rename takes to show up
import AppKit
import CoreText
import Foundation

struct Result { var count: Int; var firstMs: Double?; var doneMs: Double; var timedOut: Bool }

func query(_ predicate: NSPredicate, scopes: [Any], timeout: Double = 20) -> Result {
    let q = NSMetadataQuery()
    q.predicate = predicate
    q.searchScopes = scopes
    q.notificationBatchingInterval = 0.05
    let start = Date()
    var first: Double?, done: Double?
    let nc = NotificationCenter.default
    let a = nc.addObserver(forName: .NSMetadataQueryGatheringProgress, object: q, queue: nil) { _ in
        if first == nil && q.resultCount > 0 { first = -start.timeIntervalSinceNow * 1000 }
    }
    let b = nc.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: nil) { _ in
        done = -start.timeIntervalSinceNow * 1000
    }
    guard q.start() else { return Result(count: -1, firstMs: nil, doneMs: 0, timedOut: false) }
    while done == nil && -start.timeIntervalSinceNow < timeout {
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
    }
    q.stop()
    nc.removeObserver(a); nc.removeObserver(b)
    let n = q.resultCount
    return Result(count: n, firstMs: first ?? (n > 0 ? done : nil), doneMs: done ?? timeout * 1000, timedOut: done == nil)
}

func nameQuery(_ s: String) -> NSPredicate { NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\(s)*") }
func contentQuery(_ s: String) -> NSPredicate { NSPredicate(format: "kMDItemTextContent LIKE[cd] %@", "*\(s)*") }

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser

func ms(_ v: Double?) -> String { v.map { String(format: "%.0f ms", $0) } ?? "none" }

func latency() {
    let scopes: [(String, [Any])] = [("home", [NSMetadataQueryUserHomeScope]),
                                     ("local computer", [NSMetadataQueryLocalComputerScope])]
    for (label, scope) in scopes {
        let all = query(NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey), scopes: scope, timeout: 120)
        print("\(label): every item Spotlight returns = \(all.count)\(all.timedOut ? " (timed out)" : ""), \(ms(all.doneMs))")
        for (kind, make) in [("name", nameQuery), ("content", contentQuery)] {
            var firsts: [Double] = [], dones: [Double] = [], counts: [Int] = []
            for term in ["report", "invoice", "readme", "config", "meeting", "halo", "zzqxv"] {
                let r = query(make(term), scopes: scope)
                if let f = r.firstMs { firsts.append(f) }
                dones.append(r.doneMs); counts.append(r.count)
            }
            firsts.sort(); dones.sort()
            print("  \(kind) queries: first result median \(ms(firsts.isEmpty ? nil : firsts[firsts.count / 2])), worst \(ms(firsts.last)); finished median \(ms(dones[dones.count / 2])), worst \(ms(dones.last)); result counts \(counts)")
        }
    }
}

func makePDF(_ url: URL, _ text: String) {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(
        string: text, attributes: [.font: NSFont.systemFont(ofSize: 18)]))
    ctx.textPosition = CGPoint(x: 72, y: 700)
    CTLineDraw(line, ctx)
    ctx.endPDFPage(); ctx.closePDF()
}

struct Probe { let label: String; let url: URL; let token: String; let phrase: String }

func coverage(_ extras: [(String, String)]) {
    let run = String(UInt32.random(in: 0x100000...0xffffff), radix: 16)
    let base = home.appendingPathComponent("HaloSpikeF077")
    var places: [(String, URL)] = [
        ("home folder", base.appendingPathComponent("a.txt")),
        ("hidden file", base.appendingPathComponent(".b.txt")),
        ("inside hidden folder", base.appendingPathComponent(".hidden/c.txt")),
        ("~/Library", home.appendingPathComponent("Library/HaloSpikeF077/d.txt")),
        ("~/Library/Application Support", home.appendingPathComponent("Library/Application Support/HaloSpikeF077/e.txt")),
        ("node_modules", base.appendingPathComponent("node_modules/pkg/f.txt")),
        ("*.noindex folder", base.appendingPathComponent("skip.noindex/g.txt")),
        (".metadata_never_index folder", base.appendingPathComponent("never/h.txt")),
        ("PDF in home folder", base.appendingPathComponent("i.pdf")),
        ("iCloud Drive", home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/HaloSpikeF077/j.txt")),
    ]
    for (i, x) in extras.enumerated() {
        places.append((x.1, URL(fileURLWithPath: x.0).appendingPathComponent("HaloSpikeF077/x\(i).txt")))
    }
    var probes: [Probe] = []
    let created = Date()
    for (i, (label, url)) in places.enumerated() {
        // Tag each file so only our own files can match.
        let token = "halospike\(run)n\(i)"
        let phrase = "zqphrase\(run)c\(i)"
        let final = url.deletingLastPathComponent().appendingPathComponent(
            (url.lastPathComponent.hasPrefix(".") ? "." : "") + token + "." + url.pathExtension)
        do {
            try fm.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
            if label == ".metadata_never_index folder" {
                try Data().write(to: final.deletingLastPathComponent().appendingPathComponent(".metadata_never_index"))
            }
            if final.pathExtension == "pdf" { makePDF(final, "Test document \(phrase) for the spike") }
            else { try "Test document \(phrase) for the spike\n".write(to: final, atomically: true, encoding: .utf8) }
            probes.append(Probe(label: label, url: final, token: token, phrase: phrase))
        } catch {
            print("\(label): could not create (\((error as NSError).code))")
        }
    }
    var named: [String: Double] = [:], contented: [String: Double] = [:]
    let scope: [Any] = [NSMetadataQueryLocalComputerScope]
    while -created.timeIntervalSinceNow < 90 {
        for p in probes where named[p.label] == nil || contented[p.label] == nil {
            if named[p.label] == nil && query(nameQuery(p.token), scopes: scope, timeout: 5).count > 0 {
                named[p.label] = -created.timeIntervalSinceNow
            }
            if contented[p.label] == nil && query(contentQuery(p.phrase), scopes: scope, timeout: 5).count > 0 {
                contented[p.label] = -created.timeIntervalSinceNow
            }
        }
        if probes.allSatisfy({ named[$0.label] != nil && contented[$0.label] != nil }) { break }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
    }
    print("| place | found by name | found by content |")
    print("|---|---|---|")
    for p in probes {
        func cell(_ t: Double?) -> String { t.map { String(format: "yes (≤%.0f s)", $0.rounded(.up)) } ?? "no (90 s)" }
        print("| \(p.label) | \(cell(named[p.label])) | \(cell(contented[p.label])) |")
    }
}

func rename() {
    let base = home.appendingPathComponent("HaloSpikeF077")
    try? fm.createDirectory(at: base, withIntermediateDirectories: true)
    var times: [Double] = []
    for i in 0..<5 {
        let token = "halorename\(UInt32.random(in: 0...0xffffff))"
        let old = base.appendingPathComponent("\(token)-old.txt")
        let new = base.appendingPathComponent("\(token)-new\(i).txt")
        try! "x".write(to: old, atomically: true, encoding: .utf8)
        let t0 = Date()
        while query(nameQuery("\(token)-old"), scopes: [NSMetadataQueryUserHomeScope], timeout: 5).count == 0 && -t0.timeIntervalSinceNow < 30 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        }
        try! fm.moveItem(at: old, to: new)
        let t = Date()
        while query(nameQuery("\(token)-new"), scopes: [NSMetadataQueryUserHomeScope], timeout: 5).count == 0 && -t.timeIntervalSinceNow < 30 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        times.append(-t.timeIntervalSinceNow)
    }
    print("rename visible after (s): " + times.map { String(format: "%.2f", $0) }.joined(separator: ", "))
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "latency": latency()
case "coverage":
    var extras: [(String, String)] = []
    var rest = Array(args.dropFirst())
    while rest.count >= 2 { extras.append((rest.removeFirst(), rest.removeFirst())) }
    coverage(extras)
case "rename": rename()
default: print("usage: s2 latency | coverage [dir label]... | rename")
}
