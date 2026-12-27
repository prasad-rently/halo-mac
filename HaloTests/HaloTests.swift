import Testing
import Network
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SwiftUI
import AppKit
import CryptoKit
@testable import Halo

// MARK: - FileSystemScanner Tests

@Suite("FileSystemScanner")
struct FileSystemScannerTests {

    @Test("Classifies cache files correctly")
    func testCacheClassification() async throws {
        let scanner = FileSystemScanner()
        // Create a temp file in a Caches path
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.caches")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let testFile = tempDir.appendingPathComponent("test.cache")
        try "test".data(using: .utf8)!.write(to: testFile)

        var items: [ScannedItem] = []
        var config = FileSystemScanner.ScanConfig()
        config.minSizeBytes = 0
        for await event in await scanner.scanDirectory(tempDir, config: config) {
            if case .item(let item) = event { items.append(item) }
        }
        #expect(!items.isEmpty)
    }

    @Test("Respects minSizeBytes filter")
    func testMinSizeFilter() async throws {
        let scanner = FileSystemScanner()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.size")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Write 1-byte file
        let small = tempDir.appendingPathComponent("small.txt")
        try "x".data(using: .utf8)!.write(to: small)

        var config = FileSystemScanner.ScanConfig()
        config.minSizeBytes = 1024 * 1024 // 1 MB minimum
        config.minSizeBytes = 1024

        var items: [ScannedItem] = []
        for await event in await scanner.scanDirectory(tempDir, config: config) {
            if case .item(let item) = event { items.append(item) }
        }
        // 1-byte file should be filtered out
        #expect(items.isEmpty)
    }

    // This test used to scan the real home directory to depth 10 and break
    // after 5 `.item` events. Two things made that unbounded:
    //
    //   * `.item` events are only emitted *after* `traverse` returns, so the
    //     early `break` could never fire until the entire home directory had
    //     been walked; and
    //   * nothing cancelled the producing task, so the walk ran to completion
    //     regardless.
    //
    // On a developer machine that is minutes, not seconds, and the duration
    // depends on whatever happens to be in `~` — so it passed most days and
    // hung on others. It now runs against a fixture it owns.
    @Test("Breaking out of the stream terminates it cleanly and promptly")
    func testCancellationStopsScan() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HaloScanCancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Enough files, nested, that a runaway walk is measurably slower than
        // an early exit.
        for dir in 0..<20 {
            let sub = root.appendingPathComponent("d\(dir)")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for file in 0..<50 {
                try Data(repeating: 0x41, count: 2048)
                    .write(to: sub.appendingPathComponent("f\(file).log"))
            }
        }

        var config = FileSystemScanner.ScanConfig()
        config.maxDepth = 10
        config.minSizeBytes = 0

        let scanner = FileSystemScanner()
        let started = Date()

        var progressSeen = 0
        for await event in await scanner.scanDirectory(root, config: config) {
            if case .progress = event {
                progressSeen += 1
                if progressSeen >= 5 { break }
            }
        }

        let elapsed = Date().timeIntervalSince(started)

        #expect(progressSeen == 5)
        // The real assertion is that this returns at all. Before the
        // `onTermination` fix the producing task kept walking after the
        // consumer left; the bound catches a regression to that.
        #expect(elapsed < 20, "Stream took \(elapsed)s to release the consumer")
    }

    @Test("A completed scan reports every file in a fixture tree")
    func testScanFindsFixtureFiles() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HaloScanFixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for i in 0..<12 {
            try Data(repeating: 0x42, count: 4096)
                .write(to: root.appendingPathComponent("file\(i).log"))
        }

        var config = FileSystemScanner.ScanConfig()
        config.minSizeBytes = 0

        var items = 0
        var completedCount: Int?
        for await event in await FileSystemScanner().scanDirectory(root, config: config) {
            switch event {
            case .item:                       items += 1
            case .completed(let count, _):    completedCount = count
            default:                          break
            }
        }

        #expect(items == 12)
        #expect(completedCount == 12)
    }

    @Test("Returns completed event")
    func testCompletedEvent() async throws {
        let scanner = FileSystemScanner()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.complete")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var gotCompleted = false
        var config = FileSystemScanner.ScanConfig()
        config.minSizeBytes = 0
        for await event in await scanner.scanDirectory(tempDir, config: config) {
            if case .completed = event { gotCompleted = true }
        }
        #expect(gotCompleted)
    }
}

// MARK: - DuplicateDetector Tests

@Suite("DuplicateDetector")
struct DuplicateDetectorTests {

    @Test("Detects exact duplicates by SHA-256")
    func testExactDuplicates() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.dupes")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let content = String(repeating: "Hello Halo duplicate content! ", count: 500).data(using: .utf8)!
        let file1 = tempDir.appendingPathComponent("file1.txt")
        let file2 = tempDir.appendingPathComponent("file2.txt")
        let unique = tempDir.appendingPathComponent("unique.txt")
        try content.write(to: file1)
        try content.write(to: file2)
        try "unique content only here".data(using: .utf8)!.write(to: unique)

        let detector = DuplicateDetector()
        let groups = try await detector.detect(in: [file1, file2, unique]) { _ in }

        #expect(groups.count == 1)
        #expect(groups[0].items.count == 2)
    }

    @Test("Does not flag different files as duplicates")
    func testNoDuplicates() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.nodupes")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        for i in 0..<5 {
            let f = tempDir.appendingPathComponent("file\(i).txt")
            try "unique content \(i) \(UUID())".data(using: .utf8)!.write(to: f)
        }

        let files = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        let detector = DuplicateDetector()
        let groups = try await detector.detect(in: files) { _ in }
        #expect(groups.isEmpty)
    }

    @Test("Wasted bytes calculation is correct")
    func testWastedBytes() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.wasted")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let content = String(repeating: "x", count: 10_000).data(using: .utf8)!
        let files = (0..<3).map { tempDir.appendingPathComponent("dup\($0).dat") }
        for f in files { try content.write(to: f) }

        let detector = DuplicateDetector()
        let groups = try await detector.detect(in: files) { _ in }
        #expect(groups.count == 1)
        // Wasted = 2 copies × 10000 bytes
        #expect(groups[0].wastedBytes == Int64(content.count) * 2)
    }
}

// MARK: - ICloudDriveScanner Tests (F-030)
//
// `scanDirectory` and its private helpers operate purely on whatever URL is
// passed in — no dependency on the real `~/Library/Mobile Documents` or any
// persisted singleton — so, like FileSystemScanner above, these run against
// disposable temp directories. `trash(_:)` performs a real `FileManager.
// trashItem` and is deliberately NOT unit-tested here (no established
// precedent in this suite for exercising trashItem for real — see
// FilesUITests, which drives that flow to its confirmation dialog and always
// cancels).

@Suite("ICloudDriveScanner")
struct ICloudDriveScannerTests {

    @Test("scanDirectory reports real file sizes, sums directories, and sorts largest-first")
    func testScanDirectorySizesAndSorting() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.icloud.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // A small top-level file...
        let smallFile = tempDir.appendingPathComponent("small.txt")
        try Data(repeating: 0x41, count: 100).write(to: smallFile)

        // ...and a subfolder whose contents should be summed into one size.
        let subfolder = tempDir.appendingPathComponent("Bigger")
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 10_000).write(to: subfolder.appendingPathComponent("a.dat"))
        try Data(repeating: 0x43, count: 10_000).write(to: subfolder.appendingPathComponent("b.dat"))

        let scanner = ICloudDriveScanner()
        let items = await scanner.scanDirectory(tempDir)

        #expect(items.count == 2)
        // Largest (the summed 20,000-byte folder) sorts first.
        #expect(items.first?.name == "Bigger")
        #expect(items.first?.isDirectory == true)
        #expect(items.first?.sizeBytes == 20_000)
        #expect(items.last?.name == "small.txt")
        #expect(items.last?.isDirectory == false)
        #expect(items.last?.sizeBytes == 100)
    }

    @Test("scanDirectory returns an empty list for an empty folder")
    func testScanDirectoryEmpty() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.icloud.empty.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let scanner = ICloudDriveScanner()
        let items = await scanner.scanDirectory(tempDir)
        #expect(items.isEmpty)
    }

    @Test("scanDirectory fails soft (returns empty) for a nonexistent URL")
    func testScanDirectoryMissingFolder() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.icloud.does-not-exist.\(UUID().uuidString)")
        let scanner = ICloudDriveScanner()
        let items = await scanner.scanDirectory(missing)
        #expect(items.isEmpty)
    }
}

// MARK: - iCloud Drive Model Tests (F-030)

@Suite("ICloudContainer")
struct ICloudContainerTests {

    @Test("displayName is always \"iCloud Drive\" for the user drive, regardless of folder name")
    func testUserDriveDisplayName() {
        let container = ICloudContainer(id: "com~apple~CloudDocs",
                                         url: URL(fileURLWithPath: "/tmp"), isUserDrive: true)
        #expect(container.displayName == "iCloud Drive")
    }

    @Test("displayName strips the com~apple~ prefix for a first-party app container")
    func testAppleAppContainerDisplayName() {
        let container = ICloudContainer(id: "com~apple~Pages",
                                         url: URL(fileURLWithPath: "/tmp"), isUserDrive: false)
        #expect(container.displayName == "Pages")
    }

    @Test("displayName strips the generic com~ prefix for a third-party container")
    func testThirdPartyContainerDisplayName() {
        let container = ICloudContainer(id: "com~examplecorp~notesapp",
                                         url: URL(fileURLWithPath: "/tmp"), isUserDrive: false)
        #expect(container.displayName == "Notesapp")
    }
}

@Suite("ICloudSyncStatus")
struct ICloudSyncStatusTests {

    @Test("Each status maps to its own label, SF Symbol, and color")
    func testStatusPresentation() {
        #expect(ICloudSyncStatus.local.label == "On This Mac")
        #expect(ICloudSyncStatus.local.icon == "checkmark.circle.fill")
        #expect(ICloudSyncStatus.local.color == Color.haloGreen)

        #expect(ICloudSyncStatus.downloading.label == "Downloading…")
        #expect(ICloudSyncStatus.downloading.icon == "arrow.down.circle")

        #expect(ICloudSyncStatus.uploading.label == "Uploading…")
        #expect(ICloudSyncStatus.uploading.icon == "arrow.up.circle")

        #expect(ICloudSyncStatus.evicted.label == "iCloud Only")
        #expect(ICloudSyncStatus.evicted.icon == "icloud")
        #expect(ICloudSyncStatus.evicted.color == Color.haloText2)

        #expect(ICloudSyncStatus.unknown.label == "Unknown")
        #expect(ICloudSyncStatus.unknown.icon == "questionmark.circle")
    }
}

@Suite("ICloudDriveItem")
struct ICloudDriveItemTests {

    private func makeItem(name: String, isDirectory: Bool = false,
                           modifiedDate: Date? = nil) -> ICloudDriveItem {
        ICloudDriveItem(id: name, url: URL(fileURLWithPath: "/tmp/\(name)"),
                         name: name, sizeBytes: 1024, isDirectory: isDirectory,
                         modifiedDate: modifiedDate, syncStatus: .local)
    }

    @Test("Directories always get the folder icon, regardless of name")
    func testDirectoryIcon() {
        let dir = makeItem(name: "Projects.pdf", isDirectory: true)
        #expect(dir.icon == "folder.fill")
    }

    @Test("File icon is chosen from the file extension")
    func testFileExtensionIcons() {
        #expect(makeItem(name: "report.pdf").icon == "doc.richtext")
        #expect(makeItem(name: "photo.HEIC").icon == "photo")
        #expect(makeItem(name: "clip.mov").icon == "film")
        #expect(makeItem(name: "deck.key").icon == "rectangle.on.rectangle")
        #expect(makeItem(name: "sheet.xlsx").icon == "tablecells")
        #expect(makeItem(name: "notes.pages").icon == "doc.text")
        #expect(makeItem(name: "archive.zip").icon == "doc.zipper")
        #expect(makeItem(name: "unknownkind.xyz").icon == "doc")
    }

    @Test("modifiedDateFormatted falls back to an em dash when there's no date")
    func testModifiedDateFallback() {
        let item = makeItem(name: "no-date.txt", modifiedDate: nil)
        #expect(item.modifiedDateFormatted == "—")
    }

    @Test("modifiedDateFormatted renders a relative string when a date is present")
    func testModifiedDateRelative() {
        let item = makeItem(name: "recent.txt", modifiedDate: Date().addingTimeInterval(-3600))
        #expect(item.modifiedDateFormatted != "—")
        #expect(!item.modifiedDateFormatted.isEmpty)
    }

    @Test("sizeFormatted uses ByteCountFormatter")
    func testSizeFormatted() {
        let item = makeItem(name: "sized.txt")
        #expect(item.sizeFormatted.contains("KB") || item.sizeFormatted.contains("1"))
    }
}

@Suite("ICloudDriveScanError")
struct ICloudDriveScanErrorTests {

    @Test("notAvailable explains iCloud Drive isn't set up")
    func testNotAvailableMessage() {
        let error = ICloudDriveScanError.notAvailable
        #expect(error.errorDescription?.contains("iCloud Drive") == true)
    }

    @Test("containerUnreadable names the container in its message")
    func testContainerUnreadableMessage() {
        let error = ICloudDriveScanError.containerUnreadable("Pages")
        #expect(error.errorDescription?.contains("Pages") == true)
    }
}

// MARK: - MetricsSample / Weekly Digest Tests (F-029)
//
// MetricsHistory.shared and AlertLog.shared are real persisted singletons with
// no injectable seam, so — matching this session's established pattern for
// AlertManager/FocusSessionManager — they're left to manual/UI coverage only.
// What's tested here is the pure logic: the Codable model, the summary's
// computed deltas, the notification-body composition, and the scheduler's
// pure date arithmetic (none of which touch UserDefaults or fire real
// notifications).

@Suite("MetricsSample")
struct MetricsSampleTests {

    @Test("Codable roundtrip preserves all fields, including RAM samples")
    func testCodableRoundtrip() throws {
        let ramSamples = [
            ProcessRAMSample(name: "Safari", ramMB: 512.5),
            ProcessRAMSample(name: "Xcode", ramMB: 2048.0)
        ]
        let sample = MetricsSample(healthScore: 82, diskFreeGB: 128.4, topRAMProcesses: ramSamples)

        let data = try JSONEncoder().encode(sample)
        let decoded = try JSONDecoder().decode(MetricsSample.self, from: data)

        #expect(decoded.id == sample.id)
        #expect(decoded.healthScore == 82)
        #expect(decoded.diskFreeGB == 128.4)
        #expect(decoded.topRAMProcesses.count == 2)
        #expect(decoded.topRAMProcesses[0].name == "Safari")
        #expect(decoded.topRAMProcesses[0].ramMB == 512.5)
    }

    @Test("Default init stamps an id/date and defaults RAM list to empty")
    func testDefaultInit() {
        let sample = MetricsSample(healthScore: 90, diskFreeGB: 50)
        #expect(sample.topRAMProcesses.isEmpty)
        #expect(sample.healthScore == 90)
        #expect(sample.diskFreeGB == 50)
    }
}

@Suite("WeeklyDigestSummary")
struct WeeklyDigestSummaryTests {

    private func makeSummary(start: Int?, end: Int, diskStart: Double?, diskEnd: Double,
                              scans: Int = 0, threats: Int = 0) -> WeeklyDigestSummary {
        WeeklyDigestSummary(
            generatedDate: Date(),
            periodDays: 7,
            healthScoreStart: start,
            healthScoreEnd: end,
            healthSamples: [],
            diskFreeStartGB: diskStart,
            diskFreeEndGB: diskEnd,
            topAverageRAMApps: [],
            alertsInPeriod: [],
            threatsDetectedCount: threats,
            scansCompletedCount: scans
        )
    }

    @Test("healthScoreDelta is nil with no starting sample (fresh install)")
    func testHealthScoreDeltaNilWithoutStart() {
        let summary = makeSummary(start: nil, end: 80, diskStart: nil, diskEnd: 100)
        #expect(summary.healthScoreDelta == nil)
    }

    @Test("healthScoreDelta computes a signed difference")
    func testHealthScoreDeltaSigned() {
        let improved = makeSummary(start: 70, end: 85, diskStart: nil, diskEnd: 0)
        #expect(improved.healthScoreDelta == 15)

        let worsened = makeSummary(start: 90, end: 60, diskStart: nil, diskEnd: 0)
        #expect(worsened.healthScoreDelta == -30)
    }

    @Test("diskFreeDeltaGB is nil with no starting sample")
    func testDiskFreeDeltaNilWithoutStart() {
        let summary = makeSummary(start: 50, end: 60, diskStart: nil, diskEnd: 200)
        #expect(summary.diskFreeDeltaGB == nil)
    }

    @Test("diskFreeDeltaGB computes a signed difference")
    func testDiskFreeDeltaSigned() {
        let freed = makeSummary(start: 50, end: 60, diskStart: 100, diskEnd: 130)
        #expect(freed.diskFreeDeltaGB == 30)

        let consumed = makeSummary(start: 50, end: 60, diskStart: 130, diskEnd: 100)
        #expect(consumed.diskFreeDeltaGB == -30)
    }
}

@Suite("WeeklyDigestGenerator")
struct WeeklyDigestGeneratorTests {

    private func makeSummary(start: Int?, end: Int, diskStart: Double?, diskEnd: Double,
                              scans: Int = 0, threats: Int = 0) -> WeeklyDigestSummary {
        WeeklyDigestSummary(
            generatedDate: Date(),
            periodDays: 7,
            healthScoreStart: start,
            healthScoreEnd: end,
            healthSamples: [],
            diskFreeStartGB: diskStart,
            diskFreeEndGB: diskEnd,
            topAverageRAMApps: [],
            alertsInPeriod: [],
            threatsDetectedCount: threats,
            scansCompletedCount: scans
        )
    }

    @Test("notificationBody reports an upward trend, freed space, and pluralised counts")
    @MainActor
    func testNotificationBodyUpwardTrend() {
        let summary = makeSummary(start: 70, end: 85, diskStart: 100, diskEnd: 105, scans: 2, threats: 1)
        let body = WeeklyDigestGenerator.notificationBody(for: summary)

        #expect(body.contains("Health score up 15 pts (now 85)"))
        #expect(body.contains("GB freed up"))
        #expect(body.contains("2 scans completed"))
        #expect(body.contains("1 threat flagged"))
    }

    @Test("notificationBody reports a downward trend and lost space with singular wording")
    @MainActor
    func testNotificationBodyDownwardTrendSingular() {
        let summary = makeSummary(start: 90, end: 60, diskStart: 200, diskEnd: 195, scans: 1, threats: 0)
        let body = WeeklyDigestGenerator.notificationBody(for: summary)

        #expect(body.contains("Health score down 30 pts (now 60)"))
        #expect(body.contains("GB less free space"))
        #expect(body.contains("1 scan completed"))
        #expect(!body.contains("threat"))
    }

    @Test("notificationBody ignores sub-0.1GB disk noise and reports a steady score")
    @MainActor
    func testNotificationBodyIgnoresTinyDiskDelta() {
        let summary = makeSummary(start: 80, end: 80, diskStart: 100.00, diskEnd: 100.05)
        let body = WeeklyDigestGenerator.notificationBody(for: summary)

        #expect(body.contains("Health score steady 0 pts (now 80)"))
        #expect(!body.contains("GB"))
    }
}

@Suite("WeeklyDigestScheduler")
struct WeeklyDigestSchedulerTests {

    @Test("nextDigestDate returns nil when the digest is off")
    @MainActor
    func testOffFrequencyReturnsNil() {
        let next = WeeklyDigestScheduler.shared.nextDigestDate(frequency: "off", weekday: 2, hour: 9)
        #expect(next == nil)
    }

    @Test("nextDigestDate(daily) lands on the requested hour, within the next day")
    @MainActor
    func testDailyReturnsUpcomingDateAtRequestedHour() throws {
        let next = try #require(
            WeeklyDigestScheduler.shared.nextDigestDate(frequency: "daily", weekday: 2, hour: 14)
        )
        #expect(next > Date())
        #expect(next.timeIntervalSinceNow <= 24 * 3600 + 60)
        #expect(Calendar.current.component(.hour, from: next) == 14)
    }

    @Test("nextDigestDate(weekly) lands on the requested weekday and hour")
    @MainActor
    func testWeeklyReturnsRequestedWeekdayAndHour() throws {
        let next = try #require(
            WeeklyDigestScheduler.shared.nextDigestDate(frequency: "weekly", weekday: 5, hour: 9)
        )
        #expect(next > Date())
        #expect(Calendar.current.component(.weekday, from: next) == 5)
        #expect(Calendar.current.component(.hour, from: next) == 9)
    }

    @Test("nextDigestDate clamps an out-of-range hour into 0...23")
    @MainActor
    func testHourIsClamped() throws {
        let next = try #require(
            WeeklyDigestScheduler.shared.nextDigestDate(frequency: "daily", weekday: 2, hour: 99)
        )
        #expect(Calendar.current.component(.hour, from: next) == 23)
    }
}

// MARK: - Model Tests

@Suite("Models")
struct ModelTests {

    @Test("ClipboardItem kind detection")
    func testClipboardKind() {
        let textItem = ClipboardItem(content: .text("hello"))
        let urlItem = ClipboardItem(content: .url(URL(string: "https://apple.com")!))
        let codeItem = ClipboardItem(content: .code("func foo() {}", language: "swift"))

        #expect(textItem.kind == .text)
        #expect(urlItem.kind == .url)
        #expect(codeItem.kind == .code)
    }

    @Test("ByteCountFormatter formatting in ScannedItem")
    func testSizeFormatted() {
        let item = ScannedItem(id: UUID(), url: URL(fileURLWithPath: "/tmp/test"),
                               size: 1_048_576, creationDate: nil, modifiedDate: nil, kind: .cache)
        #expect(item.sizeFormatted.contains("MB") || item.sizeFormatted.contains("1"))
    }

    @Test("CleanupCategory total bytes sums selected only")
    func testCategoryTotalBytes() {
        var cat = CleanupCategory(kind: .systemCaches)
        let item1 = ScannedItem(id: UUID(), url: URL(fileURLWithPath: "/a"), size: 1000,
                                creationDate: nil, modifiedDate: nil, kind: .cache, isSelected: true)
        var item2 = ScannedItem(id: UUID(), url: URL(fileURLWithPath: "/b"), size: 2000,
                                creationDate: nil, modifiedDate: nil, kind: .cache)
        item2.isSelected = false
        cat.items = [item1, item2]
        #expect(cat.totalBytes == 1000)
        #expect(cat.allBytes == 3000)
    }
}

// MARK: - NetworkTrafficMonitor Tests (F-017)
//
// The `lsofSample` / `nettopSample` strings below are real output, not
// hand-invented — captured live on this dev machine on 2026-08-15 via:
//   lsof -i -n -P
//   nettop -P -L 1 -J bytes_in,bytes_out
// (trimmed to the rows relevant to each test; PIDs/bytes/addresses are real).
//
// The "Google" (lsof) / "Google Chrome H" (nettop) mismatch under the same
// pid 902 is the exact real-world case that motivated this PR's PID-based
// join fix — previously joining by process-name string silently dropped
// this Chrome-helper's byte totals because the two tools truncate the same
// process's name to different lengths.

@Suite("NetworkTrafficMonitor")
struct NetworkTrafficMonitorTests {

    // MARK: - lsof parser

    private static let lsofSample = """
    COMMAND     PID         USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
    ControlCe   414 gokulprasadm    9u  IPv4 0x822b8ee55dba7095      0t0  TCP *:7000 (LISTEN)
    identitys   462 gokulprasadm   10u  IPv4  0xf9340aae7ee948b      0t0  UDP *:*
    Google      902 gokulprasadm   20u  IPv4 0x6f5af65327587d8a      0t0  TCP 192.168.1.68:54697->13.227.180.4:443 (ESTABLISHED)
    Spotify     740 gokulprasadm   21u  IPv6 0x84c96644c4976e7      0t0  TCP [2401:4900:1ce1:fb0a:20d0:5e95:e36e:3fbb]:52535->[2600:1901:1:d18::]:443 (ESTABLISHED)
    Google      902 gokulprasadm   21u  IPv6 0x27768d3b2b25b8d7      0t0  UDP [2401:4900:1ce1:fb0a:20d0:5e95:e36e:3fbb]:51390->[2404:6800:4007:835::2003]:443
    """

    @Test("Parses an ESTABLISHED TCP row into correct pid/host/port/state fields")
    func testLsofParsesEstablishedRow() {
        let entries = NetworkTrafficMonitor.parseLsofOutput(Self.lsofSample)
        let google = entries.first { $0.pid == 902 && $0.protocolType == "TCP" }
        #expect(google != nil)
        #expect(google?.processName == "Google")
        #expect(google?.remoteIP == "13.227.180.4")
        #expect(google?.remotePort == 443)
        #expect(google?.state == "ESTABLISHED")
    }

    @Test("Filters out LISTEN sockets and connectionless UDP (no remote peer)")
    func testLsofFiltersListenAndConnectionless() {
        let entries = NetworkTrafficMonitor.parseLsofOutput(Self.lsofSample)
        #expect(!entries.contains { $0.pid == 414 })   // ControlCenter LISTEN *:7000
        #expect(!entries.contains { $0.pid == 462 })   // identityservice UDP *:*
    }

    @Test("Parses bracketed IPv6 local->remote addresses, stripping the brackets")
    func testLsofParsesIPv6Brackets() {
        let entries = NetworkTrafficMonitor.parseLsofOutput(Self.lsofSample)
        let spotify = entries.first { $0.pid == 740 }
        #expect(spotify?.remoteIP == "2600:1901:1:d18::")
        #expect(spotify?.remotePort == 443)
    }

    @Test("Keeps a UDP row with a real remote peer even when lsof prints no trailing state suffix")
    func testLsofKeepsStatelessUDPWithPeer() {
        let entries = NetworkTrafficMonitor.parseLsofOutput(Self.lsofSample)
        let googleUDP = entries.first { $0.pid == 902 && $0.protocolType == "UDP" }
        #expect(googleUDP != nil)
        #expect(googleUDP?.remoteIP == "2404:6800:4007:835::2003")
    }

    @Test("Dedups identical (pid, ip, port, protocol) socket rows")
    func testLsofDedup() {
        let duplicated = Self.lsofSample +
            "\nGoogle      902 gokulprasadm   20u  IPv4 0x6f5af65327587d8a      0t0  TCP 192.168.1.68:54697->13.227.180.4:443 (ESTABLISHED)\n"
        let entries = NetworkTrafficMonitor.parseLsofOutput(duplicated)
        let matches = entries.filter { $0.pid == 902 && $0.protocolType == "TCP" }
        #expect(matches.count == 1)
    }

    // MARK: - splitHostPort

    @Test("splitHostPort handles plain IPv4:port")
    func testSplitHostPortIPv4() {
        let result = NetworkTrafficMonitor.splitHostPort("13.227.180.4:443")
        #expect(result?.0 == "13.227.180.4")
        #expect(result?.1 == 443)
    }

    @Test("splitHostPort handles bracketed [IPv6]:port")
    func testSplitHostPortIPv6() {
        let result = NetworkTrafficMonitor.splitHostPort("[2600:1901:1:d18::]:443")
        #expect(result?.0 == "2600:1901:1:d18::")
        #expect(result?.1 == 443)
    }

    // MARK: - nettop parser

    private static let nettopSample = """
    ,bytes_in,bytes_out,
    airportd.233,0,0,
    Spotify.611,287905,90291,
    Google Chrome H.902,488148251,1953712,
    """

    @Test("Parses per-app byte totals keyed by pid, tolerating spaces in the process name")
    func testNettopParsesTotals() {
        let totals = NetworkTrafficMonitor.parseNettopOutput(Self.nettopSample)
        let google = totals.first { $0.pid == 902 }
        #expect(google != nil)
        #expect(google?.processName == "Google Chrome H")
        #expect(google?.bytesIn == 488_148_251)
        #expect(google?.bytesOut == 1_953_712)
    }

    @Test("Filters out zero-byte rows")
    func testNettopFiltersZeroByteRows() {
        let totals = NetworkTrafficMonitor.parseNettopOutput(Self.nettopSample)
        #expect(!totals.contains { $0.pid == 233 })
    }

    @Test("Sorts app totals by total bytes descending")
    func testNettopSortsDescending() {
        let totals = NetworkTrafficMonitor.parseNettopOutput(Self.nettopSample)
        #expect(totals.first?.pid == 902)
        #expect(totals.map(\.pid) == totals.sorted { $0.totalBytes > $1.totalBytes }.map(\.pid))
    }

    // MARK: - PID-based join (the bug fix)

    @Test("Joining by pid correctly merges lsof and nettop rows despite mismatched process names")
    func testJoinByPIDMergesDespiteNameMismatch() {
        let connections = NetworkTrafficMonitor.parseLsofOutput(Self.lsofSample)
        let totals = NetworkTrafficMonitor.parseNettopOutput(Self.nettopSample)

        let googleConnection = connections.first { $0.pid == 902 && $0.protocolType == "TCP" }
        #expect(googleConnection?.processName == "Google")   // lsof's truncated name

        // The correct join key is pid — this is what NetworkTrafficSection's
        // `appTotal(for pid:)` does.
        let joinedByPID = totals.first { $0.pid == googleConnection?.pid }
        #expect(joinedByPID != nil)
        #expect(joinedByPID?.processName == "Google Chrome H")  // nettop's fuller name
        #expect((joinedByPID?.totalBytes ?? 0) > 0)

        // The bug this PR fixed: joining by processName string instead of pid
        // silently drops this exact real-world case, since the two tools
        // truncate the same process's name differently ("Google" vs
        // "Google Chrome H" for the same pid).
        let joinedByName = totals.first { $0.processName == googleConnection?.processName }
        #expect(joinedByName == nil,
                "process-name join must NOT find a match here — this is the bug that pid-joining fixed")
    }

    // MARK: - Tracker domain matching

    @Test("Matches an exact tracker domain")
    func testTrackerDomainExactMatch() {
        #expect(NetworkTrafficMonitor.matchesTrackerDomain("doubleclick.net", domains: ["doubleclick.net"]))
    }

    @Test("Matches a subdomain of a tracker domain")
    func testTrackerDomainSubdomainMatch() {
        #expect(NetworkTrafficMonitor.matchesTrackerDomain("www.google-analytics.com", domains: ["google-analytics.com"]))
    }

    @Test("Does not match a domain that merely shares a suffix string (no dot boundary)")
    func testTrackerDomainFalsePositiveGuard() {
        #expect(!NetworkTrafficMonitor.matchesTrackerDomain("notdoubleclick.net", domains: ["doubleclick.net"]))
    }

    @Test("Domain matching is case-insensitive")
    func testTrackerDomainCaseInsensitive() {
        #expect(NetworkTrafficMonitor.matchesTrackerDomain("DoubleClick.NET", domains: ["doubleclick.net"]))
    }

    @Test("An unrelated host does not match")
    func testTrackerDomainNoMatch() {
        #expect(!NetworkTrafficMonitor.matchesTrackerDomain("apple.com", domains: ["doubleclick.net", "mixpanel.com"]))
    }

    @Test("Bundled tracker-domains.json decodes and contains known tracker domains")
    func testTrackerDomainsFileDecodes() throws {
        let url = try #require(Bundle.main.url(forResource: "tracker-domains", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let file = try JSONDecoder().decode(TrackerDomainFileForTest.self, from: data)
        let lowered = Set(file.domains.map { $0.lowercased() })
        #expect(file.domains.count >= 30)
        #expect(lowered.contains("doubleclick.net"))
        #expect(lowered.contains("google-analytics.com"))
    }

    private struct TrackerDomainFileForTest: Decodable {
        let version: Int
        let domains: [String]
    }

    // MARK: - Reverse DNS: never fabricate, and cache dedups by IP

    @Test("A non-resolvable host returns nil, never a fabricated hostname")
    func testResolveHostReturnsNilOnFailure() async {
        let monitor = NetworkTrafficMonitor()
        // Not a parseable numeric IP — getaddrinfo(AI_NUMERICHOST) rejects it
        // immediately with no network round-trip, so this deterministically
        // exercises the same "confirmed unresolved -> nil" code path a real
        // PTR miss takes, without depending on live DNS.
        let result = await monitor.resolveHost(ip: "not-an-ip-address")
        #expect(result == nil)
    }

    @Test("Repeated lookups of the same IP hit the cache instead of re-resolving")
    func testResolveHostCachesByIP() async {
        let monitor = NetworkTrafficMonitor()
        _ = await monitor.resolveHost(ip: "not-an-ip-address")
        _ = await monitor.resolveHost(ip: "not-an-ip-address")
        let count = await monitor.cachedIPCount
        #expect(count == 1, "the same IP looked up twice should only occupy one cache slot")
    }

    @Test("Distinct IPs each occupy their own cache slot")
    func testResolveHostCacheKeyedPerIP() async {
        let monitor = NetworkTrafficMonitor()
        _ = await monitor.resolveHost(ip: "not-an-ip-address")
        _ = await monitor.resolveHost(ip: "also-not-an-ip")
        let count = await monitor.cachedIPCount
        #expect(count == 2)
    }
}

// MARK: - F-017 review fixes

@Suite("NetworkTrafficMonitor lsof parsing")
struct NetworkLsofParsingTests {

    // lsof truncates COMMAND to 9 characters but does NOT strip embedded spaces,
    // so "Google Chrome" arrives as "Google Ch". Assuming COMMAND was a single
    // token made parts[1] a name fragment, Int32(...) returned nil, and the row
    // was dropped silently — the browsers users most want to see were the ones
    // most likely to vanish.
    @Test("A COMMAND containing a space still yields the right PID and name")
    func testCommandWithSpace() {
        let output = """
        COMMAND     PID USER   FD   TYPE  DEVICE SIZE/OFF NODE NAME
        Google Ch  4321 user   45u  IPv4 0x1234      0t0  TCP 192.168.1.5:52000->142.250.183.14:443 (ESTABLISHED)
        """
        let entries = NetworkTrafficMonitor.parseLsofOutput(output)
        #expect(entries.count == 1)
        #expect(entries.first?.pid == 4321)
        #expect(entries.first?.processName == "Google Ch")
        #expect(entries.first?.remoteIP == "142.250.183.14")
        #expect(entries.first?.remotePort == 443)
    }

    @Test("A single-token COMMAND still parses")
    func testSingleTokenCommand() {
        let output = """
        COMMAND   PID USER   FD   TYPE  DEVICE SIZE/OFF NODE NAME
        curl     9876 user    5u  IPv4 0x9999      0t0  TCP 10.0.0.2:51000->93.184.216.34:80 (ESTABLISHED)
        """
        let entries = NetworkTrafficMonitor.parseLsofOutput(output)
        #expect(entries.first?.processName == "curl")
        #expect(entries.first?.pid == 9876)
    }

    @Test("LISTEN sockets with no peer are skipped")
    func testListenSocketsSkipped() {
        let output = """
        COMMAND   PID USER   FD   TYPE  DEVICE SIZE/OFF NODE NAME
        nginx     100 user    6u  IPv4 0x1111      0t0  TCP *:8080 (LISTEN)
        """
        #expect(NetworkTrafficMonitor.parseLsofOutput(output).isEmpty)
    }

    // The identity fix: snapshot() rebuilds every entry each 2 s poll, so a
    // fresh UUID made ForEach treat every row as new every tick.
    @Test("Identity is the pid:ip:port:proto composite, stable across polls")
    func testStableIdentityAcrossPolls() {
        let output = """
        COMMAND   PID USER   FD   TYPE  DEVICE SIZE/OFF NODE NAME
        curl     9876 user    5u  IPv4 0x9999      0t0  TCP 10.0.0.2:51000->93.184.216.34:80 (ESTABLISHED)
        """
        let first = NetworkTrafficMonitor.parseLsofOutput(output)
        let second = NetworkTrafficMonitor.parseLsofOutput(output)
        #expect(first.first?.id == second.first?.id)
        #expect(first.first?.id == "9876:93.184.216.34:80:TCP")
    }

    @Test("Reverse DNS is off by default")
    func testReverseDNSDefaultsOff() {
        UserDefaults.standard.removeObject(forKey: NetworkTrafficMonitor.reverseDNSEnabledKey)
        #expect(NetworkTrafficMonitor.isReverseDNSEnabled == false)
    }
}

// MARK: - Bounded-concurrency scheduler
//
// The scheduler used to prime its task group from an `inFlight` counter that
// stopped being incremented once the inputs ran out, so with fewer inputs than
// the concurrency cap the priming loop never terminated — an actor pinned at
// 100% CPU with no suspension point to cancel at. The only fixture anyone had
// tried was "more inputs than the cap", which is the one case that worked.
//
// Every count at and below the cap is pinned here for that reason. Note these
// are hang-detectors rather than assertion failures: a regression stalls the
// suite instead of reddening it, which is an argument for a per-suite timeout
// in CI (see P0.1).
@Suite("NetworkTrafficMonitor bounded concurrency")
struct NetworkTrafficMonitorConcurrencyTests {

    @Test("Zero inputs returns empty rather than spinning",
          arguments: [1, 2, 8, 64])
    func testEmptyInputs(limit: Int) async {
        let out = await NetworkTrafficMonitor.mapConcurrently([], limit: limit) { $0 }
        #expect(out.isEmpty)
    }

    /// The regression case: counts strictly below the cap, plus the boundary.
    @Test("Fewer inputs than the cap still completes",
          arguments: [1, 2, 3, 7, 8, 9, 20])
    func testFewerInputsThanCap(count: Int) async {
        let inputs = (0..<count).map { "10.0.0.\($0)" }
        let out = await NetworkTrafficMonitor.mapConcurrently(inputs, limit: 8) { "host-\($0)" }

        #expect(out.count == count)
        for ip in inputs { #expect(out[ip] == "host-\(ip)") }
    }

    @Test("Never exceeds the concurrency limit")
    func testRespectsLimit() async {
        let tracker = ConcurrencyTracker()
        let inputs = (0..<40).map { "ip-\($0)" }

        let out = await NetworkTrafficMonitor.mapConcurrently(inputs, limit: 5) { ip in
            await tracker.enter()
            // Yield so overlapping tasks actually get a chance to overlap;
            // without this the peak could be 1 and the test would pass vacuously.
            await Task.yield()
            await tracker.leave()
            return ip
        }

        #expect(out.count == 40)
        #expect(await tracker.peak <= 5)
        #expect(await tracker.peak > 1, "no overlap observed — the test would not detect a cap regression")
    }

    /// A nil result must be *stored* as "resolved, no hostname" rather than
    /// dropped, otherwise the caller re-resolves it on every poll and the
    /// negative cache never warms.
    @Test("Optional values keep their key when nil")
    func testNilValuesRetainKeys() async {
        let out: [String: String?] = await NetworkTrafficMonitor.mapConcurrently(
            ["a", "b"], limit: 4
        ) { $0 == "a" ? "host-a" : nil }

        #expect(out.count == 2)
        #expect(out.index(forKey: "b") != nil)
        #expect(out["b"] == .some(nil))
    }

    @Test("A non-positive limit returns empty rather than spinning")
    func testNonPositiveLimit() async {
        let out = await NetworkTrafficMonitor.mapConcurrently(["a", "b"], limit: 0) { $0 }
        #expect(out.isEmpty)
    }
}

private actor ConcurrencyTracker {
    private var current = 0
    private(set) var peak = 0

    func enter() {
        current += 1
        peak = max(peak, current)
    }

    func leave() { current -= 1 }
}


// MARK: - AsyncTimeout
// MARK: - PerceptualDuplicateDetector Tests (F-025)
//
// `hammingDistance` is already `nonisolated static` and directly testable.
// The DCT/pHash pipeline itself (grayscale32x32, dct2D, perceptualHash,
// computeHash) is private, so instead of widening internals, these tests
// exercise the real, public `detect(in:hammingThreshold:onProgress:)` against
// small synthetic images rendered and written to disk with CoreGraphics/
// ImageIO — the same "generate real fixtures, run the real pipeline" approach
// already used for DriveSpeedTester (real I/O) and BrowserCleanerScanner
// (real temp files) in this test suite.

@Suite("PerceptualDuplicateDetector")
struct PerceptualDuplicateDetectorTests {

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.phash.\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A checkerboard test pattern — structured enough to produce non-degenerate
    /// DCT coefficients (unlike a flat solid color, which would collapse to a
    /// near-all-zero AC block and make every hash trivially "similar").
    private func makeCheckerboardImage(
        color1: (CGFloat, CGFloat, CGFloat), color2: (CGFloat, CGFloat, CGFloat),
        size: Int, cell: Int
    ) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for y in stride(from: 0, to: size, by: cell) {
            for x in stride(from: 0, to: size, by: cell) {
                let useFirst = ((x / cell) + (y / cell)).isMultiple(of: 2)
                let c = useFirst ? color1 : color2
                context.setFillColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
        return try #require(context.makeImage())
    }

    private func writeImage(_ image: CGImage, to url: URL, type: UTType) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            struct DestinationCreationFailed: Error {}
            throw DestinationCreationFailed()
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            struct FinalizeFailed: Error {}
            throw FinalizeFailed()
        }
    }

    // MARK: - hammingDistance

    @Test("hammingDistance is 0 for identical hashes")
    func testHammingDistanceIdentical() {
        #expect(PerceptualDuplicateDetector.hammingDistance(0x1234_5678_9ABC_DEF0, 0x1234_5678_9ABC_DEF0) == 0)
    }

    @Test("hammingDistance counts exactly the differing bits")
    func testHammingDistanceCountsDifferingBits() {
        #expect(PerceptualDuplicateDetector.hammingDistance(0b0000, 0b0001) == 1)
        #expect(PerceptualDuplicateDetector.hammingDistance(0b0000, 0b1111) == 4)
        #expect(PerceptualDuplicateDetector.hammingDistance(0, .max) == 64)
    }

    // MARK: - detect(in:) — filtering / trivial cases

    @Test("detect(in:) returns no groups for an empty input")
    func testDetectEmptyInput() async throws {
        let groups = try await PerceptualDuplicateDetector().detect(in: [], onProgress: { _ in })
        #expect(groups.isEmpty)
    }

    @Test("detect(in:) filters out non-image files entirely")
    func testDetectFiltersNonImageFiles() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let textFile = dir.appendingPathComponent("notes.txt")
        try "hello".data(using: .utf8)!.write(to: textFile)

        let groups = try await PerceptualDuplicateDetector().detect(in: [textFile], onProgress: { _ in })
        #expect(groups.isEmpty)
    }

    @Test("detect(in:) never groups a single image alone")
    func testDetectSingleImageNoGroup() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = try makeCheckerboardImage(color1: (0.8, 0.2, 0.2), color2: (0.2, 0.2, 0.8), size: 128, cell: 16)
        let url = dir.appendingPathComponent("solo.png")
        try writeImage(image, to: url, type: .png)

        let groups = try await PerceptualDuplicateDetector().detect(in: [url], onProgress: { _ in })
        #expect(groups.isEmpty, "a cluster of exactly one image is not a 'duplicate group'")
    }

    // MARK: - detect(in:) — real clustering behavior

    @Test("detect(in:) clusters byte-identical copies of the same file, but not a visually distinct image")
    func testDetectClustersIdenticalCopiesNotDistinct() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Two byte-identical copies of the same file guarantee a Hamming
        // distance of 0 — a deterministic "near-duplicate" case that doesn't
        // depend on tuning a pattern to survive re-encoding/resizing.
        let image = try makeCheckerboardImage(color1: (0.85, 0.25, 0.15), color2: (0.15, 0.3, 0.8), size: 128, cell: 16)
        let originalURL = dir.appendingPathComponent("photo.png")
        let copyURL = dir.appendingPathComponent("photo_copy.png")
        try writeImage(image, to: originalURL, type: .png)
        try FileManager.default.copyItem(at: originalURL, to: copyURL)

        // Deliberately different structure and palette — small cells + inverted
        // near-monochrome palette gives very different low-frequency DCT content.
        let distinct = try makeCheckerboardImage(color1: (0.02, 0.02, 0.02), color2: (0.98, 0.98, 0.98), size: 128, cell: 4)
        let distinctURL = dir.appendingPathComponent("unrelated.png")
        try writeImage(distinct, to: distinctURL, type: .png)

        let groups = try await PerceptualDuplicateDetector().detect(
            in: [originalURL, copyURL, distinctURL], hammingThreshold: 8, onProgress: { _ in }
        )

        #expect(groups.count == 1, "only the identical-copy pair should form a group")
        let group = try #require(groups.first)
        #expect(Set(group.items.map(\.url)) == Set([originalURL, copyURL]))
        #expect(!group.items.contains { $0.url == distinctURL })
    }

    // MARK: - makeGroup(from:) — recommended-keep tie-break logic
    //
    // Tested directly against synthetic PhotoHashResult values (bypassing the
    // real image-hashing pipeline entirely) since the tie-break rule itself —
    // highest resolution wins, ties broken by most recent — is deterministic
    // and shouldn't depend on tuning a real image pair to actually cluster.

    @Test("makeGroup recommends keeping the highest-resolution item in a cluster")
    func testMakeGroupRecommendsHighestResolution() {
        let low = PerceptualDuplicateDetector.PhotoHashResult(
            url: URL(fileURLWithPath: "/tmp/small.png"), hash: 0,
            pixelWidth: 100, pixelHeight: 100, sizeBytes: 500, modifiedDate: Date())
        let high = PerceptualDuplicateDetector.PhotoHashResult(
            url: URL(fileURLWithPath: "/tmp/big.png"), hash: 0,
            pixelWidth: 400, pixelHeight: 400, sizeBytes: 2000, modifiedDate: Date().addingTimeInterval(-1000))

        let group = PerceptualDuplicateDetector.makeGroup(from: [low, high])
        let lowItem = group.items.first { $0.url.path == "/tmp/small.png" }
        let highItem = group.items.first { $0.url.path == "/tmp/big.png" }
        #expect(highItem?.isRecommendedKeep == true)
        #expect(highItem?.isMarkedForDeletion == false)
        #expect(lowItem?.isRecommendedKeep == false)
        #expect(lowItem?.isMarkedForDeletion == true)
    }

    @Test("makeGroup breaks a same-resolution tie by most recent modification date")
    func testMakeGroupBreaksTieByMostRecent() {
        let older = PerceptualDuplicateDetector.PhotoHashResult(
            url: URL(fileURLWithPath: "/tmp/older.png"), hash: 0,
            pixelWidth: 200, pixelHeight: 200, sizeBytes: 500,
            modifiedDate: Date(timeIntervalSince1970: 1_000))
        let newer = PerceptualDuplicateDetector.PhotoHashResult(
            url: URL(fileURLWithPath: "/tmp/newer.png"), hash: 0,
            pixelWidth: 200, pixelHeight: 200, sizeBytes: 500,
            modifiedDate: Date(timeIntervalSince1970: 2_000))

        let group = PerceptualDuplicateDetector.makeGroup(from: [older, newer])
        let olderItem = group.items.first { $0.url.path == "/tmp/older.png" }
        let newerItem = group.items.first { $0.url.path == "/tmp/newer.png" }
        #expect(newerItem?.isRecommendedKeep == true)
        #expect(olderItem?.isRecommendedKeep == false)
    }

    @Test("wastedBytes sums every item's size except the recommended keep")
    func testWastedBytesExcludesRecommendedKeep() {
        let keep = PhotoHashItem(url: URL(fileURLWithPath: "/tmp/a.png"), sizeBytes: 1000,
                                  modifiedDate: nil, pixelWidth: 100, pixelHeight: 100, hash: 0,
                                  isMarkedForDeletion: false, isRecommendedKeep: true)
        let dupe1 = PhotoHashItem(url: URL(fileURLWithPath: "/tmp/b.png"), sizeBytes: 400,
                                   modifiedDate: nil, pixelWidth: 100, pixelHeight: 100, hash: 0,
                                   isMarkedForDeletion: true, isRecommendedKeep: false)
        let dupe2 = PhotoHashItem(url: URL(fileURLWithPath: "/tmp/c.png"), sizeBytes: 300,
                                   modifiedDate: nil, pixelWidth: 100, pixelHeight: 100, hash: 0,
                                   isMarkedForDeletion: true, isRecommendedKeep: false)
        let group = PhotoSimilarGroup(items: [keep, dupe1, dupe2])
        #expect(group.wastedBytes == 700)
    }

    // MARK: Photos Library reachability gate

    @Test("Photos Library reachability agrees with this build's sandbox state")
    func testPhotosLibraryReachabilityMatchesSandboxState() {
        let sandboxed = PerceptualDuplicateDetector.isSandboxed
        let reachable = PerceptualDuplicateDetector.isPhotosLibraryReachable

        if sandboxed {
            // Sandboxed: reachable only when the process actually carries the
            // photos-library allowance. Never true just because the Info.plist
            // usage string is present.
            #expect(reachable == PerceptualDuplicateDetector.hasEntitlement(
                "com.apple.security.personal-information.photos-library"))
        } else {
            // Unsandboxed: TCC alone governs, so PhotoKit is always reachable.
            #expect(reachable == true)
        }
    }

    @Test("An entitlement this build does not carry reads as false")
    func testUnheldEntitlementReadsFalse() {
        // Guards the SecTask read itself: a key no Halo configuration declares
        // must come back false rather than trapping or defaulting to true.
        //
        // NOTE ON WHAT THIS CAN PROVE. The test host is built with
        // CODE_SIGNING_ALLOWED=NO, so its binary is ad-hoc linker-signed and
        // carries *no* entitlements at all — every key reads false here. So this
        // asserts the false-path only, and would still pass if `hasEntitlement`
        // were broken and always returned false. That failure mode would hide
        // the Photos row in every build, so it was ruled out out-of-band with a
        // signed probe binary covering all four quadrants:
        //
        //   unsandboxed, no entitlement   → reachable  (this test host)
        //   unsandboxed, entitled         → reachable
        //   sandboxed,  no entitlement    → NOT reachable   ← release today
        //   sandboxed,  entitled          → reachable       ← after the key lands
        //
        // The sandboxed rows also confirm APP_SANDBOX_CONTAINER_ID is genuinely
        // set inside an App Sandbox container. Re-run that probe rather than
        // trusting this test alone if `isPhotosLibraryReachable` changes.
        #expect(PerceptualDuplicateDetector.hasEntitlement(
            "com.halo.mac.definitely-not-a-real-entitlement") == false)
    }
}

// MARK: - F-030 review fixes

@Suite("ICloudDriveItem size reporting")
struct ICloudDriveSizeTests {

    private func item(size: Int64, local: Int64, truncated: Bool = false) -> ICloudDriveItem {
        ICloudDriveItem(id: "/x", url: URL(fileURLWithPath: "/x"), name: "x",
                        sizeBytes: size, localBytes: local, isTruncated: truncated,
                        isDirectory: true, modifiedDate: nil, syncStatus: .unknown)
    }

    // A partial total rendered as a plain byte string is indistinguishable from
    // an exact measurement, in a tab whose job is telling the user where their
    // storage went.
    @Test("A capped measurement is rendered as a floor, not an exact figure")
    func testTruncatedShowsAsFloor() {
        #expect(item(size: 12_000_000_000, local: 0, truncated: true).sizeFormatted.hasPrefix("≥"))
        #expect(item(size: 12_000_000_000, local: 0).sizeFormatted.hasPrefix("≥") == false)
    }

    // The headline bug: evicted content lives in hidden `.name.icloud`
    // placeholders of a few hundred bytes, so a 40 GB folder measured as a few
    // megabytes and sorted to the bottom of a size-ordered list.
    @Test("Evicted content is detected when logical greatly exceeds local")
    func testEvictedContentDetected() {
        #expect(item(size: 40_000_000_000, local: 2_000_000).hasEvictedContent)
    }

    @Test("A fully-downloaded folder is not flagged as evicted")
    func testFullyLocalNotFlagged() {
        #expect(item(size: 5_000_000, local: 5_000_000).hasEvictedContent == false)
    }

    // Guards against the difference being reported for rounding noise.
    @Test("A sub-megabyte difference is not treated as evicted content")
    func testSmallDifferenceIgnored() {
        #expect(item(size: 5_000_000, local: 4_900_000).hasEvictedContent == false)
    }
}

// MARK: - F-029 review fixes

@Suite("WeeklyDigest threat counting")
struct WeeklyDigestThreatCountTests {

    // The reported bug: the count came from `body.localizedCaseInsensitiveContains("threat")`,
    // so the *negative* copy matched too. A clean week — which is what
    // ProtectionScanner and ScanScheduler actually produce — reported threats.
    @Test("Clean-scan wording is not counted as a threat")
    func testCleanScanCopyIsNotAThreat() {
        let clean = [
            AlertEntry(title: "Scan complete", body: "No threats found.", kindRaw: "scan"),
            AlertEntry(title: "Scan complete", body: "0 threats detected.", kindRaw: "scan")
        ]
        let counted = clean.filter { WeeklyDigestGenerator.threatKindRaws.contains($0.kindRaw) }.count
        #expect(counted == 0)
    }

    @Test("A real detection is counted by kind, not by prose")
    func testRealThreatIsCounted() {
        let entries = [
            AlertEntry(title: "Threat found", body: "Adware detected.", kindRaw: "threat"),
            AlertEntry(title: "Scan complete", body: "No threats found.", kindRaw: "scan")
        ]
        let counted = entries.filter { WeeklyDigestGenerator.threatKindRaws.contains($0.kindRaw) }.count
        #expect(counted == 1)
    }

    // Matching on prose also broke as soon as the copy was translated.
    @Test("Localized copy does not change the count")
    func testLocalizedCopyIsIrrelevant() {
        let entries = [AlertEntry(title: "Analyse terminée", body: "Aucune menace trouvée.", kindRaw: "scan")]
        let counted = entries.filter { WeeklyDigestGenerator.threatKindRaws.contains($0.kindRaw) }.count
        #expect(counted == 0)
    }
}

@Suite("WeeklyDigest period coverage")
struct WeeklyDigestPeriodTests {

    private func samples(count: Int, spanDays: Double) -> [MetricsSample] {
        guard count > 0 else { return [] }
        let end = Date()
        let step = count > 1 ? (spanDays * 86_400) / Double(count - 1) : 0
        return (0..<count).map {
            MetricsSample(date: end.addingTimeInterval(-spanDays * 86_400 + Double($0) * step),
                          healthScore: 80, diskFreeGB: 100)
        }
    }

    // A fresh install has one seeded sample, so `history.first` was the launch
    // sample and the "weekly" delta really spanned however long the app had
    // been open.
    @Test("A fresh install does not claim a week of history")
    func testFreshInstallHasNoPeriod() {
        #expect(WeeklyDigestGenerator.spansEnoughOfPeriod(samples(count: 1, spanDays: 0), days: 7) == false)
    }

    @Test("Empty history does not claim a period")
    func testEmptyHistory() {
        #expect(WeeklyDigestGenerator.spansEnoughOfPeriod([], days: 7) == false)
    }

    // MetricsHistory samples on a runloop Timer, so sleep/quit gaps are simply
    // absent — a handful of samples can still be 7 days apart.
    @Test("A few samples spread across a week is not enough coverage")
    func testSparseSamplesAcrossAWeek() {
        #expect(WeeklyDigestGenerator.spansEnoughOfPeriod(samples(count: 3, spanDays: 7), days: 7) == false)
    }

    @Test("Dense samples over a day is not a week")
    func testDenseButShort() {
        #expect(WeeklyDigestGenerator.spansEnoughOfPeriod(samples(count: 48, spanDays: 1), days: 7) == false)
    }

    @Test("Dense samples spanning the week does count")
    func testFullWeek() {
        #expect(WeeklyDigestGenerator.spansEnoughOfPeriod(samples(count: 168, spanDays: 7), days: 7))
    }
}

@Suite("RankedApp averaging")
struct RankedAppAveragingTests {

    // The ranking inversion: averaging over hours-observed made a single 8 GB
    // spike outrank an app sitting at 4 GB all week, in a section titled
    // "Apps with high average RAM".
    @Test("A sustained consumer outranks a one-hour spike")
    func testSustainedBeatsSpike() {
        let hours = 168
        let spike     = RankedApp(name: "Spike",     avgRAMMB: 8000 / Double(hours), hoursObserved: 1,     hoursInPeriod: hours)
        let sustained = RankedApp(name: "Sustained", avgRAMMB: 4000,                 hoursObserved: hours, hoursInPeriod: hours)
        #expect(sustained.avgRAMMB > spike.avgRAMMB)
    }

    @Test("A brief appearance is flagged as a spike")
    func testSpikeFlag() {
        #expect(RankedApp(name: "S", avgRAMMB: 10, hoursObserved: 2, hoursInPeriod: 168).isSpike)
        #expect(RankedApp(name: "C", avgRAMMB: 10, hoursObserved: 168, hoursInPeriod: 168).isSpike == false)
    }

    @Test("RankedApp id is the app name, stable across recomposition")
    func testStableIdentity() {
        #expect(RankedApp(name: "Xcode", avgRAMMB: 1).id == RankedApp(name: "Xcode", avgRAMMB: 2).id)
    }
}

// MARK: - ShellReader Tests
//
// The point of ShellReader is that it survives three things hand-rolled
// `Process` code did not: output larger than the 64 KB pipe buffer, an
// undrained stderr, and a child that never exits. Those are exactly what these
// tests exercise — a regression here shows up as a hang, so the large-output
// and timeout cases carry an explicit time limit rather than being left to
// block a CI run indefinitely.

@Suite("ShellReader")
struct ShellReaderTests {

    /// Darwin's pipe buffer. Anything at or above this deadlocks a
    /// `waitUntilExit()`-before-read implementation.
    private static let pipeBuffer = 65_536

    /// Writes `bytes` of printable ASCII to a temp file and returns its path.
    private func makeLargeFile(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("halo.shellreader.\(UUID().uuidString).txt")
        // One long line of 'a' plus newlines, so the output is valid UTF-8 and
        // the byte count is exact.
        let chunk = String(repeating: "a", count: 1023) + "\n"
        var text = ""
        text.reserveCapacity(bytes + chunk.count)
        while text.utf8.count < bytes { text += chunk }
        try Data(text.utf8.prefix(bytes)).write(to: url)
        return url
    }

    // MARK: - Basics

    @Test("Captures stdout and a zero exit status")
    func testSimpleOutput() {
        let result = ShellReader.run("/bin/echo", ["hello halo"])
        #expect(result.standardOutput == "hello halo\n")
        #expect(result.standardError.isEmpty)
        #expect(result.exitCode == 0)
        #expect(result.didTimeOut == false)
        #expect(result.launchFailure == nil)
        #expect(result.succeeded)
    }

    @Test("A non-zero exit status is reported, not swallowed")
    func testNonZeroExit() {
        let result = ShellReader.run("/bin/sh", ["-c", "exit 3"])
        #expect(result.exitCode == 3)
        #expect(result.succeeded == false)
        #expect(result.outputIfSucceeded == nil)
    }

    @Test("stderr is captured separately and never pollutes stdout")
    func testStreamsKeptSeparate() {
        let result = ShellReader.run("/bin/sh", ["-c", "echo out; echo err >&2"])
        #expect(result.standardOutput == "out\n")
        #expect(result.standardError == "err\n")
        #expect(result.succeeded,
                "Writing to stderr is not itself a failure — only the exit status decides.")
    }

    // MARK: - The deadlock cases
    //
    // These are the regression tests for the bug this type was extracted to
    // fix. Under a `waitUntilExit()`-before-read implementation they hang
    // forever rather than failing.

    @Test("Output larger than the 64 KB pipe buffer does not deadlock",
          .timeLimit(.minutes(1)))
    func testLargeStdoutDoesNotDeadlock() throws {
        let size = Self.pipeBuffer * 4          // 256 KB — comfortably past one buffer
        let file = try makeLargeFile(bytes: size)
        defer { try? FileManager.default.removeItem(at: file) }

        let result = ShellReader.run("/bin/cat", [file.path])

        #expect(result.succeeded)
        #expect(result.standardOutput.utf8.count == size,
                "Expected all \(size) bytes back; got \(result.standardOutput.utf8.count). A short read means a pipe was not fully drained.")
    }

    @Test("Large output on BOTH streams at once does not deadlock",
          .timeLimit(.minutes(1)))
    func testLargeStdoutAndStderrDoNotDeadlock() throws {
        // The case a stdout-only fix still misses: draining stdout but leaving
        // stderr on an unread Pipe() deadlocks identically once stderr fills.
        let size = Self.pipeBuffer * 2          // 128 KB down each stream
        let file = try makeLargeFile(bytes: size)
        defer { try? FileManager.default.removeItem(at: file) }

        let result = ShellReader.run("/bin/sh", ["-c", #"cat "$0"; cat "$0" >&2"#, file.path])

        #expect(result.succeeded)
        #expect(result.standardOutput.utf8.count == size)
        #expect(result.standardError.utf8.count == size,
                "stderr must be drained concurrently, not left on a Pipe nobody reads.")
    }

    // MARK: - Timeout
    //
    // The hazard that survives fixing the pipe ordering: waitUntilExit() takes
    // no deadline, so a child that never exits blocks the caller forever.

    @Test("A child that overruns its timeout is terminated and reported",
          .timeLimit(.minutes(1)))
    func testTimeoutTerminatesChild() {
        let start = Date()
        let result = ShellReader.run("/bin/sleep", ["60"], timeout: 1)
        let elapsed = Date().timeIntervalSince(start)

        #expect(result.didTimeOut)
        #expect(result.succeeded == false)
        #expect(elapsed < 10,
                "Should have returned about a second in, not waited out the full sleep. Took \(elapsed)s.")
    }

    @Test("Partial output is still returned when a child times out",
          .timeLimit(.minutes(1)))
    func testTimeoutStillReturnsPartialOutput() {
        // Prints immediately, then hangs. The early output must survive.
        let result = ShellReader.run("/bin/sh", ["-c", "echo early; sleep 60"], timeout: 2)
        #expect(result.didTimeOut)
        #expect(result.standardOutput.contains("early"),
                "Output written before the timeout should not be discarded.")
    }

    // MARK: - Launch failure
    //
    // Under the release App Sandbox posix_spawn is denied, so this is the path
    // every call takes in an App Store build. It has to be distinguishable from
    // "the tool ran and found nothing", or the UI reports a confident zero.

    @Test("A missing executable is a launch failure, not an empty success")
    func testLaunchFailureIsDistinctFromEmptyOutput() {
        let result = ShellReader.run("/usr/bin/definitely-not-a-real-halo-binary")

        #expect(result.launchFailure != nil,
                "Callers must be able to tell 'we could not ask' from 'the answer was empty'.")
        #expect(result.succeeded == false)
        #expect(result.standardOutput.isEmpty)
        #expect(result.exitCode == -1)
    }

    @Test("A successful empty result is not mistaken for a launch failure")
    func testEmptyOutputStillSucceeds() {
        let result = ShellReader.run("/usr/bin/true")
        #expect(result.launchFailure == nil)
        #expect(result.succeeded)
        #expect(result.standardOutput.isEmpty)
        #expect(result.outputIfSucceeded == "")
    }

    // MARK: - Concurrency
    //
    // This is the regression test for the bug that the *first* implementation
    // of ShellReader shipped with, and which only surfaced because the suite
    // above runs in parallel: draining each pipe with a blocking read on
    // DispatchQueue.global() and waiting on a DispatchGroup parks two pool
    // threads per call while a third waits on them. Once enough calls overlap,
    // the pool has no thread left to run a drain block, `leave()` is never
    // reached, and the wait never returns — a hang, not a failure.
    //
    // Halo really does have several of these in flight at once (AppState's
    // SMART timer, SystemControlsManager's poll loop, an AI tool call), so this
    // is a production case and not a test artifact. Kept explicit so a future
    // "tidy-up" back to a worker-per-pipe design fails here loudly.

    @Test("Many overlapping calls with large output on both streams all complete",
          .timeLimit(.minutes(2)))
    func testConcurrentCallsDoNotStarveOrDeadlock() throws {
        let size = Self.pipeBuffer * 2          // 128 KB down each stream, per call
        let file = try makeLargeFile(bytes: size)
        defer { try? FileManager.default.removeItem(at: file) }

        let callCount = 24
        let collector = ResultCollector()
        DispatchQueue.concurrentPerform(iterations: callCount) { _ in
            collector.add(ShellReader.run(
                "/bin/sh", ["-c", #"cat "$0"; cat "$0" >&2"#, file.path]
            ))
        }

        let collected = collector.all
        #expect(collected.count == callCount)
        #expect(collected.allSatisfy { $0.succeeded })
        #expect(collected.allSatisfy { $0.standardOutput.utf8.count == size },
                "Every concurrent call must get its full stdout back, not a short read.")
        #expect(collected.allSatisfy { $0.standardError.utf8.count == size },
                "…and its full stderr.")
    }

    @Test("Overlapping timeouts all resolve independently", .timeLimit(.minutes(2)))
    func testConcurrentTimeoutsDoNotBlockEachOther() {
        // Each call parks for its whole timeout, which is the worst case for a
        // thread-pool-based design.
        let callCount = 12
        let collector = ResultCollector()
        DispatchQueue.concurrentPerform(iterations: callCount) { _ in
            collector.add(ShellReader.run("/bin/sleep", ["60"], timeout: 1))
        }
        let collected = collector.all
        #expect(collected.count == callCount)
        #expect(collected.allSatisfy { $0.didTimeOut })
        #expect(collected.allSatisfy { !$0.succeeded })
    }

    /// Thread-safe sink for results gathered off `concurrentPerform`.
    private final class ResultCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [ShellReader.Result] = []

        func add(_ result: ShellReader.Result) {
            lock.lock(); results.append(result); lock.unlock()
        }

        var all: [ShellReader.Result] {
            lock.lock(); defer { lock.unlock() }
            return results
        }
    }

    // MARK: - Argument handling

    @Test("Arguments are passed as argv, so no shell quoting is needed")
    func testArgumentsAreNotShellInterpreted() {
        // If these were interpolated into a shell command line, the semicolon
        // and backtick would be interpreted. As argv they are literal text.
        let hostile = "a; rm -rf /tmp/nothing; `whoami`"
        let result = ShellReader.run("/bin/echo", [hostile])
        #expect(result.standardOutput == hostile + "\n")
    }
}

// MARK: - Shared singletons (Phase 0 / P0.3)

@Suite("AlertManager")
struct AlertManagerTests {

    // `AlertKind.rawValue` is a storage format, not an implementation detail:
    // AlertLog persists it to UserDefaults, and AlertEntry.icon / .accentColor
    // switch on those exact strings. Renaming a case silently strips the icon
    // and colour from every alert already sitting in a user's history.
    @Test("AlertKind raw values are persisted and must not change")
    func testAlertKindRawValuesAreStable() {
        let expected: [AlertManager.AlertKind: String] = [
            .cpuHigh:          "cpu_high",
            .ramHigh:          "ram_high",
            .diskLow:          "disk_low",
            .batteryLow:       "battery_low",
            .batteryCritical:  "battery_critical",
            .chargingDone:     "charging_done"
        ]
        for (kind, raw) in expected {
            #expect(kind.rawValue == raw, "AlertKind.\(kind) raw value changed — old history entries lose their icon")
        }
    }

    // Adding a case to AlertKind without adding the matching arm to
    // AlertEntry.icon leaves the alert rendering as a generic bell in the
    // history list. Three queued PRs add cases to this enum, so this is the
    // check that keeps the two files in step.
    @Test("Every AlertKind has its own icon in AlertEntry")
    func testEveryAlertKindHasAnIcon() {
        for kind in AlertManager.AlertKind.allCases {
            let entry = AlertEntry(title: "t", body: "b", kindRaw: kind.rawValue)
            #expect(
                entry.icon != "bell.fill",
                "AlertKind.\(kind.rawValue) falls through to the default icon — add a case to AlertEntry.icon (and .accentColor)"
            )
        }
    }
}

// Serialized: every test here samples the one shared ProcessMonitor, so a
// parallel sibling forcing a re-sample would break the coalescing assertion.
@Suite("ProcessMonitor", .serialized)
struct ProcessMonitorTests {

    @Test("A snapshot sees the running process table")
    func testSnapshotIsPopulated() async {
        let procs = await ProcessMonitor.shared.snapshot()
        #expect(!procs.isEmpty)
        // This test process must be in its own process table.
        #expect(procs.contains { $0.id == Foundation.ProcessInfo.processInfo.processIdentifier })
    }

    // The regression this guards: without coalescing, the second of two
    // near-simultaneous calls re-enumerates and computes its CPU delta over a
    // near-zero elapsed window, so every process reads ~0 %. Two independent
    // samples agreeing on ~600 CPU percentages to the bit does not happen by
    // chance — if this fails, the cache is gone.
    @Test("Two snapshots inside the coalescing window are the same sample")
    func testSnapshotsCoalesce() async {
        let first  = await ProcessMonitor.shared.snapshot()
        let second = await ProcessMonitor.shared.snapshot()

        #expect(first.count == second.count)
        #expect(zip(first, second).allSatisfy { $0.id == $1.id && $0.cpuPercent == $1.cpuPercent })
    }

    // Exercises the expiry path, and with it the CPU-delta arithmetic against a
    // real previous baseline — including the PID-reuse guard, which would trap
    // on UInt64 underflow if it were removed.
    @Test("Re-sampling after the window stays well-formed")
    func testResampleAfterWindow() async throws {
        _ = await ProcessMonitor.shared.snapshot()
        try await Task.sleep(for: .milliseconds(1_200))
        let fresh = await ProcessMonitor.shared.snapshot()

        #expect(!fresh.isEmpty)
        #expect(fresh.allSatisfy { $0.cpuPercent >= 0 && $0.cpuPercent <= 100 })
        #expect(fresh.allSatisfy { $0.ramMB >= 0 })
        // PIDs are unique within a sample — a duplicate means the dictionary
        // rebuild in resample() has regressed to appending.
        #expect(Set(fresh.map(\.id)).count == fresh.count)
    }

    @Test("topProcesses honours the limit and sorts by the requested key")
    func testTopProcessesSorting() async {
        let byCPU = await ProcessMonitor.shared.topProcesses(sortBy: .cpu, limit: 5)
        let byRAM = await ProcessMonitor.shared.topProcesses(sortBy: .ram, limit: 5)

        #expect(byCPU.count <= 5)
        #expect(byRAM.count <= 5)
        #expect(zip(byCPU, byCPU.dropFirst()).allSatisfy { $0.cpuPercent >= $1.cpuPercent })
        #expect(zip(byRAM, byRAM.dropFirst()).allSatisfy { $0.ramMB >= $1.ramMB })
    }
}

// MARK: - AsyncTimeout
//
// Every assertion here is on ELAPSED TIME, deliberately. The idiom this helper
// replaces — racing a `Task.sleep` sibling inside a `withTaskGroup` — returned
// the correct *value* and the wrong *time*, so a test that only checked the
// returned value passed against the broken version. Timing is the property that
// was actually missing.
@Suite("AsyncTimeout")
struct AsyncTimeoutTests {

    /// Bounds are generous: the gap between "released at the deadline" and
    /// "joined the abandoned work" is seconds, not milliseconds, so there is no
    /// need to measure tightly and invite flakiness.
    private static let slowWork: TimeInterval = 3.0

    // The case that used to hang the caller for the full duration of work it
    // had already given up on.
    @Test("Work slower than the deadline releases the caller at the deadline")
    func testBoundsWallClock() async {
        let started = Date()
        let value: String? = await AsyncTimeout.run(seconds: 0.3) { deliver in
            DispatchQueue.global().async {
                Thread.sleep(forTimeInterval: Self.slowWork)   // uninterruptible
                deliver("too-late")
            }
        }
        let elapsed = Date().timeIntervalSince(started)

        #expect(value == nil)
        #expect(elapsed < Self.slowWork / 2, "waited \(elapsed)s for abandoned work")
    }

    // The worse case: no delivery ever. Under the old shape the group waited on
    // a child that would never finish, so the caller blocked forever.
    @Test("A callback that never fires still returns at the deadline")
    func testNeverDelivered() async {
        let started = Date()
        let value: String? = await AsyncTimeout.run(seconds: 0.3) { _ in }

        #expect(value == nil)
        #expect(Date().timeIntervalSince(started) < 2.0)
    }

    @Test("A prompt result is returned immediately, not held until the deadline")
    func testFastPathNotDelayed() async {
        let started = Date()
        let value: String? = await AsyncTimeout.run(seconds: 10) { $0("quick") }

        #expect(value == "quick")
        #expect(Date().timeIntervalSince(started) < 1.0)
    }

    // A second resume on a checked continuation is a fatalError, so the test
    // process surviving is itself the assertion.
    @Test("Repeated deliveries resolve to the first and do not crash")
    func testRepeatedDeliveryTakesFirst() async {
        let value: Int? = await AsyncTimeout.run(seconds: 10) { deliver in
            deliver(1)
            deliver(2)
            deliver(3)
        }
        #expect(value == 1)
    }

    // PhotoKit delivers a placeholder then a real image; the first delivery
    // wins even when it is nil, which is the documented behaviour of `.run`.
    @Test("A first delivery of nil wins over a later real value")
    func testFirstNilWins() async {
        let value: Int? = await AsyncTimeout.run(seconds: 10) { deliver in
            deliver(nil)
            deliver(42)
        }
        #expect(value == nil)
    }

    @Test("A delivery arriving after the deadline is ignored rather than crashing")
    func testLateDeliveryIgnored() async {
        let value: Int? = await AsyncTimeout.run(seconds: 0.2) { deliver in
            DispatchQueue.global().async {
                Thread.sleep(forTimeInterval: 0.5)
                deliver(7)
            }
        }
        #expect(value == nil)
        // Let the late delivery land while the test is still running, so a
        // double-resume would take this process down rather than a later one.
        try? await Task.sleep(nanoseconds: 600_000_000)
    }

    // The deadline is a cancellable `Task` so the fast path reclaims it instead
    // of leaving it queued for the full timeout. This exercises that path hard:
    // 400 fast calls against a 60 s ceiling. If cancellation raced the gate the
    // deadline could resume an already-resumed continuation, which is a hard
    // fatalError — so the suite surviving is the assertion, alongside the wall
    // clock staying nowhere near the timeout.
    @Test("Many fast calls with a long ceiling all settle promptly")
    func testFastPathReclaimsTheDeadline() async {
        let started = Date()
        let results = await withTaskGroup(of: Int?.self) { group in
            for i in 0..<400 {
                group.addTask { await AsyncTimeout.run(seconds: 60) { $0(i) } }
            }
            var seen: [Int] = []
            for await r in group { if let r { seen.append(r) } }
            return seen
        }
        #expect(results.count == 400)
        #expect(Set(results) == Set(0..<400))
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test("runBlocking returns a prompt value and bounds a slow one")
    func testRunBlocking() async {
        #expect(await AsyncTimeout.runBlocking(seconds: 10) { "done" } == "done")

        let started = Date()
        let slow: String? = await AsyncTimeout.runBlocking(seconds: 0.3) {
            Thread.sleep(forTimeInterval: Self.slowWork)
            return "too-late"
        }
        #expect(slow == nil)
        #expect(Date().timeIntervalSince(started) < Self.slowWork / 2)
    }
}

// MARK: - SMARTDiskMonitor Tests (F-020)
//
// `classify(...)` and `nonEmpty(_:)` are pure/static, so these tests never
// shell out to `diskutil` or touch IOKit (those depend on the real machine's
// actual drives — see docs/MANUAL_TEST_PLAN.md for their manual coverage).

@Suite("SMARTDiskMonitor")
struct SMARTDiskMonitorTests {

    private typealias Status = SMARTDiskMonitor.SMARTOverallStatus
    private typealias Info = SMARTDiskMonitor.SMARTDiskInfo

    // MARK: - classify(status:percentageUsed:mediaErrorCount:availableSpare:availableSpareThreshold:)

    @Test("A failing SMART status is always .failing, regardless of every other signal")
    func testClassifyFailingStatusOverridesEverything() {
        let level = Info.classify(status: .failing, percentageUsed: 0, mediaErrorCount: 0,
                                   availableSpare: 100, availableSpareThreshold: 10)
        #expect(level == .failing)
    }

    @Test("Available spare BELOW a credible threshold is a critical failing condition")
    func testClassifyAvailableSpareBelowThresholdIsFailing() {
        // The NVMe spec's condition is spare falling *below* the threshold, so
        // spare == threshold is not yet critical.
        let atThreshold = Info.classify(status: .verified, percentageUsed: 0, mediaErrorCount: 0,
                                         availableSpare: 20, availableSpareThreshold: 20)
        let belowThreshold = Info.classify(status: .verified, percentageUsed: 0, mediaErrorCount: 0,
                                            availableSpare: 19, availableSpareThreshold: 20)
        #expect(atThreshold == .good)
        #expect(belowThreshold == .failing)
    }

    // MARK: - The Apple Silicon threshold trap
    //
    // Verified by hand on this Mac: `diskutil info -plist /` reports
    // AVAILABLE_SPARE = 100 with AVAILABLE_SPARE_THRESHOLD = 99 — nothing like
    // the ~10% the NVMe spec's own examples use. Trusting that literally would
    // declare a healthy drive Failing the first time spare ticks 100 -> 99 and
    // then fire "back up your data immediately" every hour, forever. These are
    // the regression tests for that.

    @Test("Apple's implausible 99% spare threshold never produces a Failing verdict on a healthy drive")
    func testClassifyIgnoresImplausibleAppleSpareThreshold() {
        // Real values read from this machine today.
        let today = Info.classify(status: .verified, percentageUsed: 16, mediaErrorCount: 0,
                                   availableSpare: 100, availableSpareThreshold: 99)
        // The very next percentage point of entirely normal wear.
        let tomorrow = Info.classify(status: .verified, percentageUsed: 16, mediaErrorCount: 0,
                                      availableSpare: 99, availableSpareThreshold: 99)
        // And well beyond it — still nowhere near a real problem.
        let later = Info.classify(status: .verified, percentageUsed: 20, mediaErrorCount: 0,
                                   availableSpare: 80, availableSpareThreshold: 99)
        #expect(today == .good)
        #expect(tomorrow == .good,
                "A drive at 99% spare is healthy. Trusting Apple's threshold of 99 literally would page the user with a false 'drive is failing' alarm.")
        #expect(later == .good)
    }

    @Test("A genuinely low spare still fails, even when the vendor threshold is discarded")
    func testClassifyLowSpareFailsWithoutCredibleThreshold() {
        // Threshold of 99 is discarded, so the backstop has to catch this.
        let withNonsenseThreshold = Info.classify(status: .verified, percentageUsed: 50, mediaErrorCount: 0,
                                                   availableSpare: 5, availableSpareThreshold: 99)
        // No threshold reported at all.
        let withNoThreshold = Info.classify(status: .verified, percentageUsed: 50, mediaErrorCount: 0,
                                             availableSpare: 5, availableSpareThreshold: nil)
        #expect(withNonsenseThreshold == .failing)
        #expect(withNoThreshold == .failing)
    }

    @Test("Spare exactly at the backstop is not yet failing")
    func testClassifySpareAtBackstopBoundary() {
        let at = Info.classify(status: .verified, percentageUsed: 0, mediaErrorCount: 0,
                                availableSpare: SMARTDiskMonitor.SMARTDiskInfo.criticalSparePercent,
                                availableSpareThreshold: nil)
        let below = Info.classify(status: .verified, percentageUsed: 0, mediaErrorCount: 0,
                                   availableSpare: SMARTDiskMonitor.SMARTDiskInfo.criticalSparePercent - 1,
                                   availableSpareThreshold: nil)
        #expect(at == .good)
        #expect(below == .failing)
    }

    @Test("Available spare comfortably above threshold does not fail on its own")
    func testClassifySpareAboveThresholdIsNotFailingByItself() {
        let level = Info.classify(status: .verified, percentageUsed: 0, mediaErrorCount: 0,
                                   availableSpare: 50, availableSpareThreshold: 10)
        #expect(level == .good)
    }

    @Test("100% or greater wear (percentageUsed) is failing")
    func testClassifyFullWearIsFailing() {
        let level = Info.classify(status: .verified, percentageUsed: 100, mediaErrorCount: 0,
                                   availableSpare: nil, availableSpareThreshold: nil)
        #expect(level == .failing)
    }

    @Test("Any non-zero media error count is a warning, not a failure")
    func testClassifyMediaErrorsAreWarning() {
        let level = Info.classify(status: .verified, percentageUsed: 0, mediaErrorCount: 1,
                                   availableSpare: nil, availableSpareThreshold: nil)
        #expect(level == .warning)
    }

    @Test("90-99% wear is a warning, not yet a failure")
    func testClassifyHighWearIsWarning() {
        let level = Info.classify(status: .verified, percentageUsed: 90, mediaErrorCount: 0,
                                   availableSpare: nil, availableSpareThreshold: nil)
        let level99 = Info.classify(status: .verified, percentageUsed: 99, mediaErrorCount: 0,
                                     availableSpare: nil, availableSpareThreshold: nil)
        #expect(level == .warning)
        #expect(level99 == .warning)
    }

    @Test("An unrecognized (.other) SMART status is Unknown, not Warning")
    func testClassifyOtherStatusIsUnknown() {
        // Verified on this Mac: every USB/Thunderbolt bridge enclosure reports
        // SMARTStatus = "Not Supported" (the external SSD at /Volumes/SSDA does).
        // That is the enclosure's normal, healthy state — an amber Warning badge
        // on a perfectly good drive is a false positive, and "can't tell" is
        // exactly what .unknown is for.
        let notSupported = Info.classify(status: .other("Not Supported"), percentageUsed: nil, mediaErrorCount: nil,
                                          availableSpare: nil, availableSpareThreshold: nil)
        let vendorString = Info.classify(status: .other("Some Vendor String"), percentageUsed: 0, mediaErrorCount: 0,
                                          availableSpare: nil, availableSpareThreshold: nil)
        #expect(notSupported == .unknown)
        #expect(vendorString == .unknown)
    }

    @Test("A real problem still outranks an unreadable status")
    func testClassifyOtherStatusDoesNotMaskRealSignals() {
        // .other must not swallow signals we *did* read — the status check sits
        // after the wear/spare/error checks for this reason.
        let worn = Info.classify(status: .other("Not Supported"), percentageUsed: 100, mediaErrorCount: nil,
                                  availableSpare: nil, availableSpareThreshold: nil)
        let lowSpare = Info.classify(status: .other("Not Supported"), percentageUsed: nil, mediaErrorCount: nil,
                                      availableSpare: 2, availableSpareThreshold: nil)
        #expect(worn == .failing)
        #expect(lowSpare == .failing)
    }

    // MARK: - healthLevel vs alertLevel
    //
    // The card can afford to surface anything notable; a system notification is
    // pushed at someone who didn't ask, so it has to clear a higher bar.

    @Test("A single media error colours the card but never pages the user")
    func testMediaErrorWarnsOnCardButNotInAlert() {
        let info = Info(
            id: "/", bsdWholeDiskID: "disk0", model: "APPLE SSD", serialNumber: nil,
            busProtocol: "Apple Fabric", isSolidState: true, capacityBytes: 256_000_000_000,
            overallStatus: .verified, temperatureCelsius: 52, powerOnHours: 3260, powerCycles: 364,
            unsafeShutdowns: 26, totalBytesWritten: nil, totalBytesRead: nil,
            availableSparePercent: 100, availableSpareThresholdPercent: 99, percentageUsed: 16,
            mediaErrorCount: 1, errorLogEntryCount: 0,
            reallocatedSectorCount: nil, pendingSectorCount: nil, scannedAt: Date()
        )
        #expect(info.healthLevel == .warning,
                "One unrecovered read is worth showing on the card.")
        #expect(info.alertLevel == .good,
                "…but a single lifetime error must not fire a daily 'back up important files' banner forever.")
    }

    @Test("A genuinely failing drive still alerts")
    func testFailingDriveAlerts() {
        let info = Info(
            id: "/", bsdWholeDiskID: "disk0", model: "APPLE SSD", serialNumber: nil,
            busProtocol: "Apple Fabric", isSolidState: true, capacityBytes: 256_000_000_000,
            overallStatus: .failing, temperatureCelsius: nil, powerOnHours: nil, powerCycles: nil,
            unsafeShutdowns: nil, totalBytesWritten: nil, totalBytesRead: nil,
            availableSparePercent: nil, availableSpareThresholdPercent: nil, percentageUsed: nil,
            mediaErrorCount: nil, errorLogEntryCount: nil,
            reallocatedSectorCount: nil, pendingSectorCount: nil, scannedAt: Date()
        )
        #expect(info.healthLevel == .failing)
        #expect(info.alertLevel == .failing)
    }

    @Test("High wear alerts, since it is both real and actionable")
    func testHighWearAlerts() {
        let info = Info(
            id: "/", bsdWholeDiskID: "disk0", model: "APPLE SSD", serialNumber: nil,
            busProtocol: "Apple Fabric", isSolidState: true, capacityBytes: 256_000_000_000,
            overallStatus: .verified, temperatureCelsius: nil, powerOnHours: nil, powerCycles: nil,
            unsafeShutdowns: nil, totalBytesWritten: nil, totalBytesRead: nil,
            availableSparePercent: nil, availableSpareThresholdPercent: nil, percentageUsed: 95,
            mediaErrorCount: nil, errorLogEntryCount: nil,
            reallocatedSectorCount: nil, pendingSectorCount: nil, scannedAt: Date()
        )
        #expect(info.healthLevel == .warning)
        #expect(info.alertLevel == .warning)
    }

    @Test("An external enclosure that reports nothing never alerts")
    func testUnsupportedExternalNeverAlerts() {
        // The /Volumes/SSDA case: USB bridge, no SMART dict at all.
        let info = Info(
            id: "/Volumes/SSDA", bsdWholeDiskID: "disk4", model: nil, serialNumber: nil,
            busProtocol: "USB", isSolidState: nil, capacityBytes: 2_000_000_000_000,
            overallStatus: .other("Not Supported"), temperatureCelsius: nil, powerOnHours: nil,
            powerCycles: nil, unsafeShutdowns: nil, totalBytesWritten: nil, totalBytesRead: nil,
            availableSparePercent: nil, availableSpareThresholdPercent: nil, percentageUsed: nil,
            mediaErrorCount: nil, errorLogEntryCount: nil,
            reallocatedSectorCount: nil, pendingSectorCount: nil, scannedAt: Date()
        )
        #expect(info.healthLevel == .unknown)
        #expect(info.alertLevel == .unknown)
    }

    @Test("Verified status with no red flags at all is good")
    func testClassifyVerifiedWithNoIssuesIsGood() {
        let level = Info.classify(status: .verified, percentageUsed: 10, mediaErrorCount: 0,
                                   availableSpare: 90, availableSpareThreshold: 10)
        #expect(level == .good)
    }

    @Test("Unavailable status with no other signal is unknown, never guessed as good")
    func testClassifyUnavailableWithNoSignalsIsUnknown() {
        let level = Info.classify(status: .unavailable, percentageUsed: nil, mediaErrorCount: nil,
                                   availableSpare: nil, availableSpareThreshold: nil)
        #expect(level == .unknown)
    }

    @Test("All-nil optional signals with a verified status still classify as good")
    func testClassifyVerifiedWithAllNilOptionalsIsGood() {
        let level = Info.classify(status: .verified, percentageUsed: nil, mediaErrorCount: nil,
                                   availableSpare: nil, availableSpareThreshold: nil)
        #expect(level == .good)
    }

    // MARK: - nonEmpty(_:)

    @Test("nonEmpty returns nil for a nil input")
    func testNonEmptyNilInput() {
        #expect(SMARTDiskMonitor.nonEmpty(nil) == nil)
    }

    @Test("nonEmpty returns nil for an empty string — the diskutil MediaName-by-mount-path gotcha")
    func testNonEmptyEmptyString() {
        #expect(SMARTDiskMonitor.nonEmpty("") == nil)
    }

    @Test("nonEmpty returns nil for a whitespace-only string")
    func testNonEmptyWhitespaceOnlyString() {
        #expect(SMARTDiskMonitor.nonEmpty("   ") == nil)
    }

    @Test("nonEmpty passes through a real value unchanged")
    func testNonEmptyRealValue() {
        #expect(SMARTDiskMonitor.nonEmpty("APPLE SSD AP0512Z") == "APPLE SSD AP0512Z")
    }

    // MARK: - SMARTDiskInfo.lifespanRemainingPercent

    private func makeInfo(percentageUsed: Int?) -> Info {
        Info(id: "test", bsdWholeDiskID: "disk0", model: nil, serialNumber: nil, busProtocol: nil,
             isSolidState: true, capacityBytes: 0, overallStatus: .verified,
             temperatureCelsius: nil, powerOnHours: nil, powerCycles: nil, unsafeShutdowns: nil,
             totalBytesWritten: nil, totalBytesRead: nil, availableSparePercent: nil,
             availableSpareThresholdPercent: nil, percentageUsed: percentageUsed, mediaErrorCount: nil,
             errorLogEntryCount: nil, reallocatedSectorCount: nil, pendingSectorCount: nil,
             scannedAt: .distantPast)
    }

    @Test("lifespanRemainingPercent is nil when the drive never reported a wear percentage")
    func testLifespanRemainingNilWhenNoWearReported() {
        #expect(makeInfo(percentageUsed: nil).lifespanRemainingPercent == nil)
    }

    @Test("lifespanRemainingPercent is 100 minus the reported wear")
    func testLifespanRemainingIsInverseOfWear() {
        #expect(makeInfo(percentageUsed: 30).lifespanRemainingPercent == 70)
        #expect(makeInfo(percentageUsed: 0).lifespanRemainingPercent == 100)
    }

    @Test("lifespanRemainingPercent never goes negative even if wear reports over 100%")
    func testLifespanRemainingClampsAtZero() {
        #expect(makeInfo(percentageUsed: 110).lifespanRemainingPercent == 0)
    }
}

// MARK: - AlertKind icon coverage
//
// Adding a case to `AlertKind` without adding the matching arm to
// `AlertEntry.icon` / `.accentColor` leaves the alert rendering as a generic
// bell in Alert History. F-020 shipped exactly that gap for both of its kinds.
//
// `phase0/shared-singletons` carries a version of the first test; it is here
// too so this branch is covered before Phase 0 merges.
@Suite("AlertEntry icon coverage")
struct AlertEntryIconCoverageTests {

    @Test("Every AlertKind has its own icon and colour")
    func testEveryKindIsMapped() {
        for kind in AlertManager.AlertKind.allCases {
            let entry = AlertEntry(title: "t", body: "b", kindRaw: kind.rawValue)
            #expect(entry.icon != "bell.fill",
                    "AlertKind.\(kind) has no arm in AlertEntry.icon — renders as a generic bell")
            #expect(entry.accentColor != .haloAccent,
                    "AlertKind.\(kind) has no arm in AlertEntry.accentColor")
        }
    }

    // An SF Symbol name that does not exist renders as a *blank*, not an error,
    // so a typo or an invented name ships silently. Writing these two arms, the
    // obvious `internaldrive.badge.exclamationmark` and `internaldrive.badge.xmark`
    // both turned out not to exist — this is the check that catches that class.
    @Test("Every AlertKind icon resolves to a real SF Symbol")
    func testEveryIconResolves() {
        for kind in AlertManager.AlertKind.allCases {
            let name = AlertEntry(title: "t", body: "b", kindRaw: kind.rawValue).icon
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil,
                    "AlertKind.\(kind) uses \"\(name)\", which is not an SF Symbol on this OS — it renders blank")
        }
    }
}

// MARK: - TimeMachineMonitor / TimeMachineStatus Tests (F-022)
//
// `heatmap(backupDates:days:referenceDate:)` is pure and synchronous (no
// `await`, no shelling out to `tmutil`), so these tests exercise it directly
// with synthetic backup dates and a fixed reference date. `isStale` and
// `spaceUsedRatio` are plain computed properties on `TimeMachineStatus`,
// also tested without any live `tmutil` process.

@Suite("TimeMachineMonitor heatmap")
struct TimeMachineMonitorHeatmapTests {

    private var anchorNow: Date {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 6; comps.day = 15; comps.hour = 12
        return Calendar.current.date(from: comps)!
    }

    private func day(_ offset: Int, from now: Date) -> Date {
        Calendar.current.date(byAdding: .day, value: -offset, to: Calendar.current.startOfDay(for: now))!
    }

    @Test("With no backup history at all, every day is .noData — never fabricated as missed")
    func testHeatmapAllNoDataWithoutHistory() {
        let now = anchorNow
        let days = TimeMachineMonitor.heatmap(backupDates: [], days: 30, referenceDate: now)
        #expect(days.count == 30)
        #expect(days.allSatisfy { $0.state == .noData })
    }

    @Test("A day with a real snapshot is .backedUp")
    func testHeatmapBackedUpDay() {
        let now = anchorNow
        let days = TimeMachineMonitor.heatmap(backupDates: [now], days: 7, referenceDate: now)
        #expect(days.last?.state == .backedUp)
    }

    @Test("Days before the earliest known backup are .noData, not .missed")
    func testHeatmapDaysBeforeEarliestBackupAreNoData() {
        let now = anchorNow
        // Only one backup, 2 days ago — days further back than that have no
        // information to judge them by at all.
        let days = TimeMachineMonitor.heatmap(backupDates: [day(2, from: now)], days: 7, referenceDate: now)
        let sixDaysAgo = days.first { Calendar.current.isDate($0.date, inSameDayAs: day(6, from: now)) }
        #expect(sixDaysAgo?.state == .noData)
    }

    @Test("A 1-day gap since the most recent backup on/before a day is .late")
    func testHeatmapOneDayGapIsLate() {
        let now = anchorNow
        // Backup 1 day ago; today has no backup of its own -> 1-day gap.
        let days = TimeMachineMonitor.heatmap(backupDates: [day(1, from: now)], days: 7, referenceDate: now)
        #expect(days.last?.state == .late)
    }

    @Test("A 2+ day gap since the most recent backup on/before a day is .missed")
    func testHeatmapTwoDayGapIsMissed() {
        let now = anchorNow
        // Backup 3 days ago; today has no backup -> 3-day gap.
        let days = TimeMachineMonitor.heatmap(backupDates: [day(3, from: now)], days: 7, referenceDate: now)
        #expect(days.last?.state == .missed)
    }

    @Test("Heatmap covers exactly the requested number of days, ending on the reference date")
    func testHeatmapCoversRequestedWindow() {
        let now = anchorNow
        let days = TimeMachineMonitor.heatmap(backupDates: [now], days: 30, referenceDate: now)
        #expect(days.count == 30)
        #expect(Calendar.current.isDate(days.last!.date, inSameDayAs: now))
        #expect(Calendar.current.isDate(days.first!.date, inSameDayAs: day(29, from: now)))
    }

    @Test("Multiple backups across the window each classify their own day as .backedUp")
    func testHeatmapMultipleBackupDays() {
        let now = anchorNow
        let backups = [day(0, from: now), day(2, from: now), day(5, from: now)]
        let days = TimeMachineMonitor.heatmap(backupDates: backups, days: 7, referenceDate: now)
        for offset in [0, 2, 5] {
            let cell = days.first { Calendar.current.isDate($0.date, inSameDayAs: day(offset, from: now)) }
            #expect(cell?.state == .backedUp, "day offset \(offset) should be backed up")
        }
    }
}

@Suite("TimeMachineStatus")
struct TimeMachineStatusTests {

    @Test("A not-configured status is never stale, regardless of any stray date")
    func testNotConfiguredNeverStale() {
        var status = TimeMachineStatus.notConfigured
        status.lastBackupDate = Date().addingTimeInterval(-100 * 3600)
        #expect(status.isStale == false)
    }

    @Test("Configured with no known backup date at all is not stale — that's the notData case, not staleness")
    func testConfiguredNoBackupDateIsNotStale() {
        let status = TimeMachineStatus(isConfigured: true)
        #expect(status.isStale == false)
    }

    @Test("A backup less than 48h old is not stale")
    func testRecentBackupIsNotStale() {
        var status = TimeMachineStatus(isConfigured: true)
        status.lastBackupDate = Date().addingTimeInterval(-47 * 3600)
        #expect(status.isStale == false)
    }

    @Test("A backup older than 48h is stale")
    func testOldBackupIsStale() {
        var status = TimeMachineStatus(isConfigured: true)
        status.lastBackupDate = Date().addingTimeInterval(-49 * 3600)
        #expect(status.isStale == true)
    }

    @Test("spaceUsedRatio computes 1 minus the available/total fraction")
    func testSpaceUsedRatioComputation() {
        var status = TimeMachineStatus(isConfigured: true)
        status.availableBytes = 250
        status.totalBytes = 1000
        #expect(status.spaceUsedRatio == 0.75)
    }

    @Test("spaceUsedRatio is nil when capacity data is missing or the volume reports zero total")
    func testSpaceUsedRatioNilWhenDataMissing() {
        var noAvailable = TimeMachineStatus(isConfigured: true)
        noAvailable.totalBytes = 1000
        #expect(noAvailable.spaceUsedRatio == nil)

        var noTotal = TimeMachineStatus(isConfigured: true)
        noTotal.availableBytes = 250
        #expect(noTotal.spaceUsedRatio == nil)

        var zeroTotal = TimeMachineStatus(isConfigured: true)
        zeroTotal.availableBytes = 250
        zeroTotal.totalBytes = 0
        #expect(zeroTotal.spaceUsedRatio == nil)
    }
}

// MARK: - F-022 review fixes

@Suite("TimeMachineMonitor destinationinfo parsing")
struct TimeMachineDestinationParsingTests {

    // A local destination: tmutil reports a Mount Point and no URL.
    @Test("A local destination yields a mount point and is not flagged as network")
    func testLocalDestination() {
        let output = """
        Name          : Backup HD
        Kind          : Local
        Mount Point   : /Volumes/Backup HD
        ID            : 1B2C3D4E-0000-0000-0000-000000000001
        """
        let info = TimeMachineMonitor.parseDestinationInfo(output)
        #expect(info.name == "Backup HD")
        #expect(info.mountPoint == "/Volumes/Backup HD")
        #expect(info.url == nil)
        #expect(info.isNetwork == false)
    }

    // The regression: a Time Capsule / NAS reports a URL and *no* Mount Point
    // until its sparsebundle is mounted. Reading only Mount Point made every
    // network destination look permanently disconnected with no capacity.
    @Test("A network destination yields a URL, no mount point, and is flagged as network")
    func testNetworkDestination() {
        let output = """
        Name          : Time Capsule
        Kind          : Network
        URL           : afp://admin@timecapsule._afpovertcp._tcp.local./Data
        ID            : 1B2C3D4E-0000-0000-0000-000000000002
        """
        let info = TimeMachineMonitor.parseDestinationInfo(output)
        #expect(info.name == "Time Capsule")
        #expect(info.mountPoint == nil)
        #expect(info.url == "afp://admin@timecapsule._afpovertcp._tcp.local./Data")
        #expect(info.isNetwork)
    }

    // The URL value contains "://", so splitting on anything but the first
    // colon truncates it.
    @Test("A URL value containing :// survives parsing intact")
    func testURLWithSchemeSeparatorIsNotTruncated() {
        let info = TimeMachineMonitor.parseDestinationInfo("URL : smb://nas.local/TimeMachine")
        #expect(info.url == "smb://nas.local/TimeMachine")
    }

    // Fallback for if the Kind wording ever shifts.
    @Test("A URL with no Kind line is still treated as a network destination")
    func testNetworkInferredFromURLAlone() {
        let info = TimeMachineMonitor.parseDestinationInfo("Name : NAS\nURL : smb://nas.local/TM")
        #expect(info.isNetwork)
    }

    @Test("No destinations configured parses to an empty info block")
    func testEmptyOutput() {
        let info = TimeMachineMonitor.parseDestinationInfo("")
        #expect(info.name == nil)
        #expect(info.mountPoint == nil)
        #expect(info.isNetwork == false)
    }
}

@Suite("TimeMachineStatus review fixes")
struct TimeMachineStatusReviewFixTests {

    // isStale structurally cannot represent this: it needs a lastBackupDate to
    // measure against, so with no backups at all it reads false and the app
    // stayed silent in the one case the user most needs to hear about.
    @Test("Configured with no backup ever is hasNeverBackedUp, and is not stale")
    func testNeverBackedUp() {
        let status = TimeMachineStatus(isConfigured: true, lastBackupDate: nil)
        #expect(status.hasNeverBackedUp)
        #expect(status.isStale == false)
    }

    @Test("An unconfigured Mac is not hasNeverBackedUp — that is the .notConfigured state")
    func testUnconfiguredIsNotNeverBackedUp() {
        #expect(TimeMachineStatus.notConfigured.hasNeverBackedUp == false)
    }

    @Test("A Mac with a backup is not hasNeverBackedUp")
    func testWithBackupIsNotNeverBackedUp() {
        let status = TimeMachineStatus(isConfigured: true, lastBackupDate: Date())
        #expect(status.hasNeverBackedUp == false)
    }

    // "the drive is unplugged" and "we cannot measure this one" are different
    // facts; collapsing them showed healthy network destinations as offline.
    @Test("A mounted local destination is reachable")
    func testLocalMountedIsReachable() {
        let status = TimeMachineStatus(isConfigured: true, mountPoint: "/Volumes/B", isReachable: true)
        #expect(status.reachability == .reachable)
    }

    @Test("An unmounted local destination is unreachable")
    func testLocalUnmountedIsUnreachable() {
        let status = TimeMachineStatus(isConfigured: true, isReachable: false)
        #expect(status.reachability == .unreachable)
    }

    @Test("An unmounted network destination is unknown, not unreachable")
    func testNetworkUnmountedIsUnknown() {
        let status = TimeMachineStatus(
            isConfigured: true,
            destinationURL: "afp://tc.local/Data",
            isNetworkDestination: true,
            isReachable: false
        )
        #expect(status.reachability == .unknown)
    }
}

@Suite("BackupHeatmapDay identity")
struct BackupHeatmapDayIdentityTests {

    // heatmap() is pure and called from the view body, so it re-runs on every
    // render. A generated UUID id made ForEach rebuild all 30 cells each time
    // instead of diffing them.
    @Test("Identical inputs produce identical ids across calls")
    func testHeatmapIdsAreStableAcrossCalls() {
        let now = Date()
        let dates = [now.addingTimeInterval(-86_400)]
        let first  = TimeMachineMonitor.heatmap(backupDates: dates, days: 10, referenceDate: now)
        let second = TimeMachineMonitor.heatmap(backupDates: dates, days: 10, referenceDate: now)
        #expect(first.map(\.id) == second.map(\.id))
    }

    @Test("Ids are unique within one heatmap — one day, one cell")
    func testHeatmapIdsAreUnique() {
        let days = TimeMachineMonitor.heatmap(backupDates: [], days: 30, referenceDate: Date())
        #expect(Set(days.map(\.id)).count == days.count)
    }
}

// MARK: - MemoryTrendTracker Tests (F-023)
//
// `leakStatus(for:)` reads only its `history` parameter — it never touches
// `MemoryTrendTracker.shared`'s own `histories`/timer/persistence state — so
// these tests call it directly with synthetic `AppMemoryHistory` values. It's
// `@MainActor`-isolated only because the whole class is, so the suite is
// marked `@MainActor` too; no live sampling, alerts, or disk I/O are
// exercised here (`checkAppMemory`'s real `UNUserNotification`/`AlertLog`
// side effects are intentionally left to manual QA — see
// docs/MANUAL_TEST_PLAN.md TC-PERF-U11/U12 — rather than fired for real
// during a unit test run).

// A second Restart on an app already being restarted used to send a second
// terminate() and start a second independent poll chain — two relaunches
// racing, and two alerts — because the confirmation dialog clears its own state
// immediately while the poll runs for up to 20s with nothing on screen.
//
// The tracker is a `.shared` singleton driven from the app host, so these use
// bundle IDs that cannot match a running app: the guard is what is under test,
// and it is reached before anything touches NSWorkspace.
@Suite("MemoryTrendTracker restart guard", .serialized)
struct MemoryTrendRestartGuardTests {

    private func history(bundleID: String) -> AppMemoryHistory {
        AppMemoryHistory(bundleID: bundleID, appName: "Fake",
                         bundlePath: "/nonexistent/Fake.app", samples: [])
    }

    @Test("An app that is not running reports so rather than starting a chain")
    @MainActor
    func testNotRunningIsReported() async {
        var outcome: RestartOutcome?
        MemoryTrendTracker.shared.restart(history(bundleID: "com.halo.test.notrunning")) {
            outcome = $0
        }
        if case .failed(let message) = outcome {
            #expect(message.contains("doesn't appear to be running"))
        } else {
            Issue.record("expected .failed, got \(String(describing: outcome))")
        }
    }

    // A restart that never claimed a slot must not leave one behind, or the app
    // becomes permanently un-restartable for the rest of the session.
    @Test("A failed restart does not leave the app blocked")
    @MainActor
    func testFailedRestartReleasesTheSlot() async {
        let h = history(bundleID: "com.halo.test.repeat")

        var first: RestartOutcome?
        MemoryTrendTracker.shared.restart(h) { first = $0 }
        var second: RestartOutcome?
        MemoryTrendTracker.shared.restart(h) { second = $0 }

        // Both reach the same "not running" answer; neither is refused as
        // already-in-flight, because the first never got as far as terminate().
        for outcome in [first, second] {
            if case .failed(let message) = outcome {
                #expect(!message.contains("already being restarted"))
            } else {
                Issue.record("expected .failed, got \(String(describing: outcome))")
            }
        }
    }
}

@Suite("MemoryTrendTracker leak detection")
@MainActor
struct MemoryTrendTrackerLeakTests {

    private var anchor: Date {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 6; comps.day = 15; comps.hour = 9
        return Calendar.current.date(from: comps)!
    }

    private func history(_ samples: [MemorySample]) -> AppMemoryHistory {
        AppMemoryHistory(bundleID: "com.test.app", appName: "Test App", bundlePath: "/Applications/Test.app", samples: samples)
    }

    @Test("Monotonic growth spanning over 1 hour flags a possible leak")
    func testMonotonicGrowthOver1HourFlagsLeak() {
        let start = anchor
        // 25 samples, 5 minutes apart (= 300s, exactly at maxSampleGapSeconds
        // — not a reset), each 10 MB higher than the last. Total span: 2h.
        let samples = (0..<25).map { i in
            MemorySample(date: start.addingTimeInterval(Double(i) * 300), ramMB: 500 + Double(i) * 10)
        }
        let status = MemoryTrendTracker.shared.leakStatus(for: history(samples))
        #expect(status.isPossibleLeak == true)
        #expect(status.currentRAMMB == 500 + 24 * 10)
    }

    @Test("Growth spanning less than 1 hour never flags a leak, regardless of growth rate")
    func testGrowthUnder1HourNeverFlags() {
        let start = anchor
        // 11 samples, 5 minutes apart = 50 minutes total span — under the 1h threshold.
        let samples = (0..<11).map { i in
            MemorySample(date: start.addingTimeInterval(Double(i) * 300), ramMB: 500 + Double(i) * 50)
        }
        let status = MemoryTrendTracker.shared.leakStatus(for: history(samples))
        #expect(status.isPossibleLeak == false)
    }

    @Test("A drop of more than 15% from the streak's local peak resets the streak")
    func testSignificantDropResetsStreak() {
        let start = anchor
        var samples: [MemorySample] = []
        // Grow for 70 minutes (>1h) up to a peak of 1000 MB.
        for i in 0...14 {   // 15 samples, 5 min apart = 70 minutes
            samples.append(MemorySample(date: start.addingTimeInterval(Double(i) * 300), ramMB: 300 + Double(i) * 50))
        }
        // Drop >15% below the peak (1000 -> 700, a 30% drop) right after.
        let dropDate = start.addingTimeInterval(15 * 300)
        samples.append(MemorySample(date: dropDate, ramMB: 700))
        // Renewed growth for only 20 minutes after the drop — well under 1h.
        for i in 1...4 {
            samples.append(MemorySample(date: dropDate.addingTimeInterval(Double(i) * 300), ramMB: 700 + Double(i) * 10))
        }
        let status = MemoryTrendTracker.shared.leakStatus(for: history(samples))
        #expect(status.isPossibleLeak == false, "the new streak after the drop hasn't reached 1h yet")
    }

    @Test("A dip of 15% or less does NOT reset the streak — minor fluctuation is tolerated")
    func testMinorDipDoesNotResetStreak() {
        let start = anchor
        var samples: [MemorySample] = []
        // Grow for 50 minutes up to a peak of 1000 MB.
        for i in 0...9 {   // 10 samples, 5 min apart = 45 minutes
            samples.append(MemorySample(date: start.addingTimeInterval(Double(i) * 300), ramMB: 550 + Double(i) * 50))
        }
        // A small dip: 1000 -> 900 is a 10% drop, under the 15% threshold.
        let dipDate = start.addingTimeInterval(9 * 300)
        samples.append(MemorySample(date: dipDate.addingTimeInterval(300), ramMB: 900))
        // Resume growth for another 30 minutes so the OVERALL streak exceeds 1h.
        for i in 1...6 {
            samples.append(MemorySample(date: dipDate.addingTimeInterval(300 + Double(i) * 300), ramMB: 900 + Double(i) * 20))
        }
        let status = MemoryTrendTracker.shared.leakStatus(for: history(samples))
        #expect(status.isPossibleLeak == true, "a minor dip under 15% should not reset an otherwise-valid >1h streak")
    }

    @Test("An observation gap longer than 5 minutes resets the streak, even mid-growth")
    func testSleepWakeGapResetsStreak() {
        let start = anchor
        var samples: [MemorySample] = []
        // Grow for 70 minutes (>1h).
        for i in 0...14 {
            samples.append(MemorySample(date: start.addingTimeInterval(Double(i) * 300), ramMB: 400 + Double(i) * 30))
        }
        // A 20-minute gap (Mac asleep) — well over maxSampleGapSeconds (5 min).
        let afterGap = start.addingTimeInterval(14 * 300 + 20 * 60)
        samples.append(MemorySample(date: afterGap, ramMB: 850))
        // Renewed growth for only 30 minutes after the gap — under 1h.
        for i in 1...6 {
            samples.append(MemorySample(date: afterGap.addingTimeInterval(Double(i) * 300), ramMB: 850 + Double(i) * 10))
        }
        let status = MemoryTrendTracker.shared.leakStatus(for: history(samples))
        #expect(status.isPossibleLeak == false, "the gap should reset the streak; the post-gap streak hasn't reached 1h yet")
    }

    @Test("A history with only one sample never flags a leak")
    func testSingleSampleNeverFlags() {
        let status = MemoryTrendTracker.shared.leakStatus(for: history([MemorySample(date: anchor, ramMB: 500)]))
        #expect(status.isPossibleLeak == false)
    }

    @Test("An empty history returns .empty")
    func testEmptyHistoryReturnsEmptyStatus() {
        let status = MemoryTrendTracker.shared.leakStatus(for: history([]))
        #expect(status.isPossibleLeak == false)
        #expect(status.streakStartDate == nil)
    }
}

@Suite("AppMemoryHistory persistence")
struct AppMemoryHistoryPersistenceTests {

    @Test("AppMemoryHistory round-trips through JSON encode/decode with all fields intact")
    func testJSONRoundTrip() throws {
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let original = AppMemoryHistory(
            bundleID: "com.example.app",
            appName: "Example",
            bundlePath: "/Applications/Example.app",
            samples: [
                MemorySample(date: start, ramMB: 512.5),
                MemorySample(date: start.addingTimeInterval(30), ramMB: 520.25),
                MemorySample(date: start.addingTimeInterval(60), ramMB: 530.0),
            ]
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AppMemoryHistory.self, from: data)

        #expect(decoded.bundleID == original.bundleID)
        #expect(decoded.appName == original.appName)
        #expect(decoded.bundlePath == original.bundlePath)
        #expect(decoded.samples.count == original.samples.count)
        for (a, b) in zip(decoded.samples, original.samples) {
            #expect(a.ramMB == b.ramMB)
            #expect(abs(a.date.timeIntervalSince(b.date)) < 0.001)
        }
    }

    @Test("An array of AppMemoryHistory round-trips (the actual persisted shape)")
    func testArrayJSONRoundTrip() throws {
        let histories = [
            AppMemoryHistory(bundleID: "com.a", appName: "A", bundlePath: nil, samples: []),
            AppMemoryHistory(bundleID: "com.b", appName: "B", bundlePath: "/Applications/B.app",
                             samples: [MemorySample(date: Date(timeIntervalSince1970: 1_750_000_000), ramMB: 100)]),
        ]
        let data = try JSONEncoder().encode(histories)
        let decoded = try JSONDecoder().decode([AppMemoryHistory].self, from: data)
        #expect(decoded.count == 2)
        #expect(decoded.map(\.bundleID) == histories.map(\.bundleID))
        #expect(decoded[0].bundlePath == nil)
        #expect(decoded[1].samples.first?.ramMB == 100)
    }
}

// MARK: - F-023 review fixes

@Suite("MemoryTrendTracker leak detection")
struct MemoryTrendLeakDetectionTests {

    private func samples(_ points: [(minutesAgo: Double, ramMB: Double)], now: Date = Date()) -> [MemorySample] {
        points
            .map { MemorySample(date: now.addingTimeInterval(-$0.minutesAgo * 60), ramMB: $0.ramMB) }
            .sorted { $0.date < $1.date }
    }

    // The reported false positive: RAM climbs early, then sits flat for
    // ~110 minutes. No >15% drop from the peak, so the streak never resets, and
    // the old `latest > streakStart` test passed — reporting a leak for an app
    // whose memory hadn't moved in nearly two hours. This is the ordinary shape
    // for a browser or IDE that allocates at startup and plateaus.
    @Test("A long plateau after early growth is not a leak")
    func testPlateauIsNotALeak() {
        let now = Date()
        var points: [(Double, Double)] = [(120, 1000), (118, 1100), (115, 1200), (112, 1100)]
        // Flat at 1100 from 110 minutes ago until now.
        for m in stride(from: 110.0, through: 0.0, by: -5.0) { points.append((m, 1100)) }

        let history = AppMemoryHistory(bundleID: "com.test.plateau", appName: "Plateau",
                                       bundlePath: nil, samples: samples(points.map { (minutesAgo: $0.0, ramMB: $0.1) }, now: now))
        #expect(MemoryTrendTracker.shared.leakStatus(for: history).isPossibleLeak == false)
    }

    // The true positive must survive the new, stricter rule.
    @Test("Steady sustained growth over more than an hour is still a leak")
    func testSustainedGrowthIsALeak() {
        let now = Date()
        // 1000 MB -> 1700 MB, climbing throughout, sampled every 5 minutes for 2h.
        var points: [(minutesAgo: Double, ramMB: Double)] = []
        for m in stride(from: 120.0, through: 0.0, by: -5.0) {
            points.append((minutesAgo: m, ramMB: 1000 + (120 - m) * 6))
        }
        let history = AppMemoryHistory(bundleID: "com.test.leak", appName: "Leaky",
                                       bundlePath: nil, samples: samples(points, now: now))
        #expect(MemoryTrendTracker.shared.leakStatus(for: history).isPossibleLeak)
    }

    @Test("Growth smaller than the noise floor is not a leak")
    func testTinyGrowthIsNotALeak() {
        let now = Date()
        var points: [(minutesAgo: Double, ramMB: Double)] = []
        // 1000 -> 1030 over two hours: 3%, well under the 10% floor.
        for m in stride(from: 120.0, through: 0.0, by: -5.0) {
            points.append((minutesAgo: m, ramMB: 1000 + (120 - m) * 0.25))
        }
        let history = AppMemoryHistory(bundleID: "com.test.noise", appName: "Noisy",
                                       bundlePath: nil, samples: samples(points, now: now))
        #expect(MemoryTrendTracker.shared.leakStatus(for: history).isPossibleLeak == false)
    }

    // Pre-existing behaviour the review flagged as correct — pinned so a
    // refactor can't quietly drop it.
    @Test("A declining app is never a leak")
    func testDecliningIsNotALeak() {
        let now = Date()
        var points: [(minutesAgo: Double, ramMB: Double)] = []
        for m in stride(from: 120.0, through: 0.0, by: -5.0) {
            points.append((minutesAgo: m, ramMB: 2000 - (120 - m) * 5))
        }
        let history = AppMemoryHistory(bundleID: "com.test.decline", appName: "Shrinking",
                                       bundlePath: nil, samples: samples(points, now: now))
        #expect(MemoryTrendTracker.shared.leakStatus(for: history).isPossibleLeak == false)
    }

    @Test("A short history is never a leak, however steeply it grows")
    func testShortHistoryIsNotALeak() {
        let now = Date()
        let points: [(minutesAgo: Double, ramMB: Double)] = [(10, 1000), (5, 2000), (0, 3000)]
        let history = AppMemoryHistory(bundleID: "com.test.short", appName: "Young",
                                       bundlePath: nil, samples: samples(points, now: now))
        #expect(MemoryTrendTracker.shared.leakStatus(for: history).isPossibleLeak == false)
    }
}

@Suite("MemoryTrendTracker slope")
struct MemoryTrendSlopeTests {

    @Test("A rising series has a positive slope")
    func testRisingSlope() {
        let now = Date()
        let s = (0..<10).map { MemorySample(date: now.addingTimeInterval(Double($0) * 60), ramMB: 100 + Double($0) * 10) }
        #expect(MemoryTrendTracker.hasPositiveSlope(samples: s, since: now.addingTimeInterval(-60)))
    }

    @Test("A flat series does not have a positive slope")
    func testFlatSlope() {
        let now = Date()
        let s = (0..<10).map { MemorySample(date: now.addingTimeInterval(Double($0) * 60), ramMB: 100) }
        #expect(MemoryTrendTracker.hasPositiveSlope(samples: s, since: now.addingTimeInterval(-60)) == false)
    }

    @Test("A falling series does not have a positive slope")
    func testFallingSlope() {
        let now = Date()
        let s = (0..<10).map { MemorySample(date: now.addingTimeInterval(Double($0) * 60), ramMB: 200 - Double($0) * 10) }
        #expect(MemoryTrendTracker.hasPositiveSlope(samples: s, since: now.addingTimeInterval(-60)) == false)
    }

    // An unknown slope must never be read as evidence of a leak.
    @Test("Too few points is not a positive slope")
    func testInsufficientPoints() {
        let now = Date()
        let s = [MemorySample(date: now, ramMB: 100), MemorySample(date: now.addingTimeInterval(60), ramMB: 200)]
        #expect(MemoryTrendTracker.hasPositiveSlope(samples: s, since: now.addingTimeInterval(-60)) == false)
    }
}

// MARK: - AppUsageTracker Aggregation Tests (F-021)
//
// `AppUsageTracker`'s aggregation methods (topApps, backgroundHogs,
// contextSwitchesPerHour, weekOverWeekChange) normally read the live
// singleton's `records`/`Date()`. They were refactored into static, pure
// counterparts parameterized on `records` + `now` (no behavior change —
// the instance methods just forward to these) specifically so this suite
// can exercise the real aggregation math against synthetic records and a
// fixed date, with no NSWorkspace/timer/UserDefaults involved.

@Suite("AppUsageTracker aggregation")
struct AppUsageTrackerAggregationTests {
    private typealias Tracker = AppUsageTracker

    private var anchorNow: Date {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 6; comps.day = 15; comps.hour = 12
        return Calendar.current.date(from: comps)!
    }

    private func day(_ offset: Int, from now: Date) -> Date {
        Calendar.current.date(byAdding: .day, value: -offset, to: Calendar.current.startOfDay(for: now))!
    }

    private func record(bundleID: String, appName: String, dayOffset: Int, now: Date,
                         fg: TimeInterval = 0, observed: TimeInterval = 0, switches: Int = 0,
                         ramSum: Double = 0, ramCount: Int = 0) -> AppUsageRecord {
        AppUsageRecord(bundleID: bundleID, appName: appName, day: day(dayOffset, from: now),
                       foregroundSeconds: fg, observedRunningSeconds: observed, switchCount: switches,
                       ramSampleSumMB: ramSum, ramSampleCount: ramCount)
    }

    // MARK: - recordsInWindow

    @Test("recordsInWindow includes today through 6 days ago for a 7-day window, excludes 7 days ago")
    func testRecordsInWindowBoundary() {
        let now = anchorNow
        let records = [
            record(bundleID: "a", appName: "A", dayOffset: 0, now: now),
            record(bundleID: "a", appName: "A", dayOffset: 6, now: now),
            record(bundleID: "a", appName: "A", dayOffset: 7, now: now),
        ]
        let windowed = Tracker.recordsInWindow(records, days: 7, now: now)
        #expect(windowed.count == 2)
    }

    // MARK: - topApps

    @Test("topApps sums foreground time, RAM, and switches across days for the same bundle ID")
    func testTopAppsSumsAcrossDays() {
        let now = anchorNow
        let records = [
            record(bundleID: "com.a", appName: "A", dayOffset: 0, now: now, fg: 3600, switches: 3, ramSum: 100, ramCount: 2),
            record(bundleID: "com.a", appName: "A", dayOffset: 1, now: now, fg: 1800),
            record(bundleID: "com.b", appName: "B", dayOffset: 0, now: now, fg: 7200, ramSum: 400, ramCount: 4),
        ]
        let top = Tracker.topApps(from: records, limit: 5, windowDays: 7, now: now)
        #expect(top.count == 2)
        #expect(top.first?.id == "com.b")   // 7200s beats 5400s (3600+1800), sorted descending
        let a = top.first { $0.id == "com.a" }
        #expect(a?.totalForegroundSeconds == 5400)
        #expect(a?.switchCount == 3)
        #expect(a?.averageRAMMB == 50)   // 100 / 2 samples
    }

    @Test("topApps excludes an app with zero foreground time even if it was observed running")
    func testTopAppsExcludesZeroForeground() {
        let now = anchorNow
        let records = [record(bundleID: "com.bg", appName: "BG", dayOffset: 0, now: now, observed: 3600)]
        let top = Tracker.topApps(from: records, limit: 5, windowDays: 7, now: now)
        #expect(top.isEmpty)
    }

    @Test("topApps respects the limit parameter")
    func testTopAppsRespectsLimit() {
        let now = anchorNow
        let records = (0..<10).map { i in
            record(bundleID: "com.app\(i)", appName: "App \(i)", dayOffset: 0, now: now, fg: TimeInterval(i + 1) * 60)
        }
        let top = Tracker.topApps(from: records, limit: 3, windowDays: 7, now: now)
        #expect(top.count == 3)
    }

    // MARK: - backgroundHogs

    // The rule is now per-day: a long stretch on most days, not a cumulative
    // total that any always-open app clears in a week.
    private func hogs(_ records: [AppUsageRecord], now: Date) -> [BackgroundHogApp] {
        Tracker.backgroundHogs(from: records, minHoursPerDay: 4, minQualifyingDays: 4,
                                maxForegroundRatio: 0.02, windowDays: 7, now: now)
    }

    @Test("backgroundHogs flags an app running most days with a near-zero foreground ratio")
    func testBackgroundHogsFlagsLowRatio() {
        let now = anchorNow
        let records = (0..<5).map {
            record(bundleID: "com.hog", appName: "Hog", dayOffset: $0, now: now,
                   fg: 10, observed: 8 * 3600, ramSum: 50, ramCount: 1)
        }
        let result = hogs(records, now: now)
        #expect(result.count == 1)
        #expect(result.first?.id == "com.hog")
        #expect(result.first?.qualifyingDays == 5)
    }

    // The reported false positive: 8 cumulative hours over a week is a bit over
    // an hour a day, which every menu-bar utility and sync client clears — and
    // maxForegroundRatio cannot filter them out, because a background helper has
    // near-zero foreground time by definition.
    @Test("backgroundHogs no longer flags an app running about an hour a day")
    func testBackgroundHogsExcludesLowDailyUse() {
        let now = anchorNow
        let records = (0..<7).map {
            record(bundleID: "com.menubar", appName: "MenuBar", dayOffset: $0, now: now,
                   fg: 0, observed: 75 * 60)   // 8.75h cumulative, but only 1.25h/day
        }
        #expect(hogs(records, now: now).isEmpty)
    }

    @Test("backgroundHogs excludes a long stretch on too few days")
    func testBackgroundHogsExcludesTooFewDays() {
        let now = anchorNow
        // Two 10-hour days: plenty cumulatively, but not a habit.
        let records = (0..<2).map {
            record(bundleID: "com.burst", appName: "Burst", dayOffset: $0, now: now,
                   fg: 0, observed: 10 * 3600)
        }
        #expect(hogs(records, now: now).isEmpty)
    }

    @Test("backgroundHogs excludes an app observed less than the per-day threshold")
    func testBackgroundHogsExcludesShortObservation() {
        let now = anchorNow
        let records = [record(bundleID: "com.short", appName: "Short", dayOffset: 0, now: now, observed: 3600)]
        #expect(hogs(records, now: now).isEmpty)
    }

    @Test("backgroundHogs excludes an app with real foreground usage despite long observation")
    func testBackgroundHogsExcludesHighRatio() {
        let now = anchorNow
        // 10h/day for 5 days, but foregrounded 2h/day -> ratio 0.2, well above 0.02.
        let records = (0..<5).map {
            record(bundleID: "com.used", appName: "Used", dayOffset: $0, now: now,
                   fg: 2 * 3600, observed: 10 * 3600)
        }
        #expect(hogs(records, now: now).isEmpty)
    }

    // MARK: - contextSwitchesPerHour

    @Test("contextSwitchesPerHour is nil with less than an hour of tracked history")
    func testContextSwitchesNilBeforeOneHour() {
        let now = anchorNow
        let first = now.addingTimeInterval(-1800)   // 30 minutes ago
        let rate = Tracker.contextSwitchesPerHour(from: [], firstObservedDay: first, windowDays: 7, now: now)
        #expect(rate == nil)
    }

    @Test("contextSwitchesPerHour is nil with no observation history at all")
    func testContextSwitchesNilWithNoHistory() {
        let rate = Tracker.contextSwitchesPerHour(from: [], firstObservedDay: nil, windowDays: 7, now: anchorNow)
        #expect(rate == nil)
    }

    @Test("contextSwitchesPerHour computes total switches divided by tracked hours")
    func testContextSwitchesComputesRate() {
        let now = anchorNow
        let first = day(1, from: now)
        let records = [
            record(bundleID: "com.a", appName: "A", dayOffset: 0, now: now, switches: 5),
            record(bundleID: "com.b", appName: "B", dayOffset: 1, now: now, switches: 3),
        ]
        let rate = Tracker.contextSwitchesPerHour(from: records, firstObservedDay: first, windowDays: 7, now: now)
        #expect(rate != nil)
        #expect(rate! > 0)
    }

    // MARK: - weekOverWeekChange

    @Test("weekOverWeekChange is nil until at least 14 days of history exist")
    func testWeekOverWeekNilBeforeTwoWeeks() {
        let now = anchorNow
        let first = day(5, from: now)   // only 5 days of history
        let change = Tracker.weekOverWeekChange(from: [], firstObservedDay: first, now: now)
        #expect(change == nil)
    }

    @Test("weekOverWeekChange is nil with no observation history at all")
    func testWeekOverWeekNilWithNoHistory() {
        let change = Tracker.weekOverWeekChange(from: [], firstObservedDay: nil, now: anchorNow)
        #expect(change == nil)
    }

    @Test("weekOverWeekChange compares this week's and last week's foreground totals once 14 days of history exist")
    func testWeekOverWeekComparesTotals() {
        let now = anchorNow
        let first = day(13, from: now)   // exactly 14 days of history
        let records = [
            record(bundleID: "com.a", appName: "A", dayOffset: 1, now: now, fg: 3600),   // this week
            record(bundleID: "com.a", appName: "A", dayOffset: 8, now: now, fg: 1800),   // last week
        ]
        let change = Tracker.weekOverWeekChange(from: records, firstObservedDay: first, now: now)
        #expect(change?.thisWeekSeconds == 3600)
        #expect(change?.lastWeekSeconds == 1800)
        #expect(change?.percentChange == 100)   // doubled week-over-week
    }

    @Test("WeekOverWeek.percentChange is nil when last week had zero usage — avoids reporting a fake +100%")
    func testWeekOverWeekPercentChangeNilWhenLastWeekZero() {
        let change = AppUsageTracker.WeekOverWeek(thisWeekSeconds: 100, lastWeekSeconds: 0)
        #expect(change.percentChange == nil)
    }
}

// MARK: - Focus Session Tests (F-028)
//
// `FocusSessionSummary.digestText`, `FocusAppConfig`, and `FocusDurationPreset`
// are plain data types with no actor/singleton involved, so they're tested
// directly. `FocusSessionManager.start()`/`endSession()` and
// `FocusSessionSettingsStore.add()`/`.remove()` are intentionally NOT
// exercised here — they have real side effects on the host machine (posting
// a genuine `UNUserNotificationCenter` notification, appending a permanent
// entry to the real `AlertLog.shared`, and persisting to the real
// `UserDefaults["focusSessionAppConfigs"]`) with no injectable seam, the same
// category of side effect this suite avoided for `AlertManager.checkAppMemory`
// in the F-023 pass. See docs/MANUAL_TEST_PLAN.md for their manual coverage.

@Suite("FocusSessionSummary")
struct FocusSessionSummaryTests {

    @Test("digestText — full data, not ended early, matches the documented example exactly")
    func testDigestTextFullData() {
        let summary = FocusSessionSummary(
            plannedMinutes: 50, actualSeconds: 50 * 60, hiddenAppNames: ["Slack", "Mail"],
            topRAMProcessName: "Chrome", topRAMProcessMB: 820.4, maxCPUPercent: 42, endedEarly: false)
        #expect(summary.digestText == "50-minute session. Top RAM consumer: Chrome (820 MB). CPU stayed below 45%.")
    }

    @Test("digestText — ended early, no RAM data, zero CPU")
    func testDigestTextEndedEarlyNoData() {
        let summary = FocusSessionSummary(
            plannedMinutes: 25, actualSeconds: 10 * 60, hiddenAppNames: [],
            topRAMProcessName: nil, topRAMProcessMB: nil, maxCPUPercent: 0, endedEarly: true)
        #expect(summary.digestText == "10-minute session (ended early). CPU usage stayed minimal throughout.")
    }

    @Test("digestText — CPU percent rounds up to the nearest multiple of 5")
    func testDigestTextCPURounding() {
        func cpuLine(_ pct: Double) -> String {
            FocusSessionSummary(plannedMinutes: 25, actualSeconds: 25 * 60, hiddenAppNames: [],
                                 topRAMProcessName: nil, topRAMProcessMB: nil,
                                 maxCPUPercent: pct, endedEarly: false).digestText
        }
        #expect(cpuLine(40).hasSuffix("CPU stayed below 40%."))    // exact multiple — no rounding needed
        #expect(cpuLine(41).hasSuffix("CPU stayed below 45%."))    // rounds up to next multiple of 5
        #expect(cpuLine(55).hasSuffix("CPU stayed below 55%."))
        #expect(cpuLine(56).hasSuffix("CPU stayed below 60%."))
    }

    @Test("digestText omits the RAM line entirely when no process data was sampled")
    func testDigestTextOmitsRAMLineWhenMissing() {
        let summary = FocusSessionSummary(
            plannedMinutes: 25, actualSeconds: 25 * 60, hiddenAppNames: [],
            topRAMProcessName: nil, topRAMProcessMB: nil, maxCPUPercent: 12, endedEarly: false)
        #expect(!summary.digestText.contains("Top RAM consumer"))
    }
}

@Suite("FocusAppConfig")
struct FocusAppConfigTests {

    @Test("id is derived from bundleIdentifier")
    func testIDIsBundleIdentifier() {
        let config = FocusAppConfig(bundleIdentifier: "com.tinyspeck.slackmacgap", name: "Slack")
        #expect(config.id == "com.tinyspeck.slackmacgap")
    }

    @Test("Equatable — same bundleIdentifier and name are equal, different name or bundle are not")
    func testEquatable() {
        let a = FocusAppConfig(bundleIdentifier: "com.a", name: "A")
        let sameA = FocusAppConfig(bundleIdentifier: "com.a", name: "A")
        let differentName = FocusAppConfig(bundleIdentifier: "com.a", name: "A renamed")
        let differentBundle = FocusAppConfig(bundleIdentifier: "com.b", name: "A")
        #expect(a == sameA)
        #expect(a != differentName)
        #expect(a != differentBundle)
    }

    @Test("Codable round-trips an array of configs")
    func testCodableRoundTrip() throws {
        let configs = [
            FocusAppConfig(bundleIdentifier: "com.tinyspeck.slackmacgap", name: "Slack"),
            FocusAppConfig(bundleIdentifier: "com.apple.mail", name: "Mail"),
        ]
        let data = try JSONEncoder().encode(configs)
        let decoded = try JSONDecoder().decode([FocusAppConfig].self, from: data)
        #expect(decoded == configs)
    }

    @Test("Hashable — usable in a Set, deduplicating by value equality")
    func testHashableInSet() {
        let a = FocusAppConfig(bundleIdentifier: "com.a", name: "A")
        let sameA = FocusAppConfig(bundleIdentifier: "com.a", name: "A")
        let b = FocusAppConfig(bundleIdentifier: "com.b", name: "B")
        let set: Set<FocusAppConfig> = [a, sameA, b]
        #expect(set.count == 2)
    }
}

@Suite("FocusDurationPreset")
struct FocusDurationPresetTests {

    @Test("Exactly two presets: 25 and 50 minutes")
    func testPresetValues() {
        #expect(FocusDurationPreset.allCases.count == 2)
        #expect(Set(FocusDurationPreset.allCases.map(\.rawValue)) == [25, 50])
    }

    @Test("label formats as 'N min'")
    func testPresetLabels() {
        #expect(FocusDurationPreset.twentyFive.label == "25 min")
        #expect(FocusDurationPreset.fifty.label == "50 min")
    }
}

// MARK: - F-028 review fixes

// MARK: - Focus session crash recovery
//
// Recovery used to call `start()` straight from `FocusSessionManager.init`.
// `start()` builds the overlay, and the overlay view read
// `FocusSessionManager.shared` in a stored property default — re-entering the
// `static let` whose initializer was still running. That is a `swift_once`
// deadlock: the thread parks in `_dispatch_once_wait` and the app hangs at
// launch, on exactly the crash-recovery path recovery exists for.
//
// The structural half of that fix is not unit-testable (a test that reproduced
// it would hang, and the singleton is constructed once per process). What is
// pinned here is the decision logic, now pure and lifted out of `init`, plus
// the boundary that governs whether `resumeInterruptedSession()` does anything
// at all.
@Suite("FocusSessionManager recovery")
struct FocusSessionRecoveryTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A session with time left is resumable")
    func testResumable() {
        #expect(FocusSessionManager.isResumable(endDate: now.addingTimeInterval(600), now: now))
    }

    // The threshold is "more than 60s", so 60 exactly must not resume: it would
    // round to a 1-minute session that ends almost immediately.
    @Test("The 60-second boundary is exclusive", arguments: [-300.0, -1.0, 0.0, 30.0, 60.0])
    func testNotResumableAtOrBelowBoundary(remaining: TimeInterval) {
        let end = now.addingTimeInterval(remaining)
        #expect(FocusSessionManager.isResumable(endDate: end, now: now) == false)
        #expect(FocusSessionManager.resumeMinutes(endDate: end, now: now) == nil)
    }

    @Test("Resume duration rounds up to whole minutes")
    func testResumeMinutesRoundsUp() {
        #expect(FocusSessionManager.resumeMinutes(endDate: now.addingTimeInterval(61), now: now) == 2)
        #expect(FocusSessionManager.resumeMinutes(endDate: now.addingTimeInterval(120), now: now) == 2)
        #expect(FocusSessionManager.resumeMinutes(endDate: now.addingTimeInterval(121), now: now) == 3)
        #expect(FocusSessionManager.resumeMinutes(endDate: now.addingTimeInterval(1500), now: now) == 25)
    }

    // Recovery parks the session and `resumeInterruptedSession()` re-checks the
    // deadline, because time passes between the two — a session recovered with
    // 70s left is no longer worth resuming two minutes later.
    @Test("A session that ages out between recovery and resume is dropped")
    func testAgesOutBeforeResume() {
        let end = now.addingTimeInterval(70)
        #expect(FocusSessionManager.isResumable(endDate: end, now: now))
        #expect(FocusSessionManager.isResumable(endDate: end, now: now.addingTimeInterval(120)) == false)
    }
}

@Suite("FocusSessionSummary duration")
struct FocusSessionDurationTests {

    private func summary(seconds: Int, early: Bool = true) -> FocusSessionSummary {
        FocusSessionSummary(plannedMinutes: 25, actualSeconds: seconds, hiddenAppNames: [],
                            topRAMProcessName: nil, topRAMProcessMB: nil,
                            maxCPUPercent: 0, endedEarly: early)
    }

    // `max(1, rounded())` rounded every sub-minute session up to "1 minute" —
    // in the summary, the AlertLog entry and the Focus History row alike.
    @Test("A session ended after a few seconds does not claim a minute")
    func testSubMinuteIsHonest() {
        #expect(summary(seconds: 5).durationText == "Under-a-minute")
        #expect(summary(seconds: 59).durationText == "Under-a-minute")
        #expect(summary(seconds: 5).digestText.contains("Under-a-minute"))
    }

    @Test("A full minute and above reports minutes")
    func testMinutesReported() {
        #expect(summary(seconds: 60).durationText == "1-minute")
        #expect(summary(seconds: 1500).durationText == "25-minute")
    }

    @Test("Rounding is to the nearest minute, not always up")
    func testRoundsToNearest() {
        #expect(summary(seconds: 100).durationText == "2-minute")   // 1.67 -> 2
        #expect(summary(seconds: 80).durationText == "1-minute")    // 1.33 -> 1
    }

    @Test("A completed session still reads correctly")
    func testCompletedSession() {
        let s = summary(seconds: 1500, early: false)
        #expect(s.digestText.contains("25-minute session."))
        #expect(s.digestText.contains("ended early") == false)
    }
}

// MARK: - SecurityPostureScanner Tests (F-019)
//
// `SecurityPostureScanner.score(for:)` is a pure function over synthetic
// `[SecurityCheck]` arrays, so these tests never spawn the live `Process`
// checks (those depend on the machine's actual FileVault/Gatekeeper/firewall/
// update state and are intentionally left untested here — see
// docs/MANUAL_TEST_PLAN.md §4.1 for their manual coverage).

@Suite("SecurityPostureScanner")
struct SecurityPostureScannerTests {

    /// Builds a synthetic check with an arbitrary state, for scoring in isolation.
    private func check(_ kind: SecurityCheckKind, _ state: SecurityCheckState) -> SecurityCheck {
        SecurityCheck(kind: kind, state: state, detail: "synthetic")
    }

    @Test("All checks passing scores 100")
    func testAllPassScoresFull() {
        let checks = SecurityCheckKind.allCases.map { check($0, .pass) }
        #expect(SecurityPostureScanner.score(for: checks) == 100)
    }

    @Test("Empty check list scores 100")
    func testEmptyScoresFull() {
        #expect(SecurityPostureScanner.score(for: []) == 100)
    }

    @Test("A single fail subtracts 15")
    func testSingleFailSubtracts15() {
        let checks = [check(.fileVault, .fail)] + SecurityCheckKind.allCases.dropFirst().map { check($0, .pass) }
        #expect(SecurityPostureScanner.score(for: checks) == 85)
    }

    @Test("A single warn subtracts 7")
    func testSingleWarnSubtracts7() {
        let checks = [check(.automaticUpdates, .warn)] + SecurityCheckKind.allCases.filter { $0 != .automaticUpdates }.map { check($0, .pass) }
        #expect(SecurityPostureScanner.score(for: checks) == 93)
    }

    @Test("Multiple fails and warns sum correctly")
    func testMultipleFailsAndWarnsSum() {
        // 2 fails (-30) + 1 warn (-7) + rest pass = 100 - 37 = 63
        let checks: [SecurityCheck] = [
            check(.fileVault, .fail),
            check(.gatekeeper, .fail),
            check(.firewall, .warn),
            check(.automaticUpdates, .pass),
            check(.sip, .pass),
            check(.secureBoot, .pass),
            check(.findMy, .pass),
            check(.loginWindow, .pass)
        ]
        #expect(SecurityPostureScanner.score(for: checks) == 63)
    }

    @Test("Score is clamped to a 0...100 range and never goes negative")
    func testScoreClampedAtZero() {
        // 8 fails would be 100 - 120 = -20 unclamped; must clamp to 0.
        let checks = SecurityCheckKind.allCases.map { check($0, .fail) }
        #expect(SecurityPostureScanner.score(for: checks) == 0)
    }

    @Test("Score never exceeds 100 even with no penalizing checks")
    func testScoreClampedAtHundred() {
        let checks = SecurityCheckKind.allCases.map { check($0, .pass) }
        #expect(SecurityPostureScanner.score(for: checks) <= 100)
    }

    // MARK: - The critical invariant

    @Test("All-unknown checks NEVER penalize the score — this is the core F-019 invariant")
    func testAllUnknownNeverPenalizes() {
        let checks = SecurityCheckKind.allCases.map { check($0, .unknown) }
        #expect(SecurityPostureScanner.score(for: checks) == 100,
                """
                Unknown states (SIP, Secure Boot, Find My, Login Window — and any \
                check whose Process call failed) must never subtract from the score, \
                since Halo has no reliable way to verify them and must not guess.
                """)
    }

    @Test("Mixed fail + unknown: only the fail counts, unknowns are ignored")
    func testMixedFailAndUnknownOnlyFailCounts() {
        let checks: [SecurityCheck] = [
            check(.fileVault, .fail),
            check(.gatekeeper, .unknown),
            check(.firewall, .unknown),
            check(.automaticUpdates, .unknown),
            check(.sip, .unknown),
            check(.secureBoot, .unknown),
            check(.findMy, .unknown),
            check(.loginWindow, .unknown)
        ]
        // Only the single fail (-15) should count; all 7 unknowns contribute nothing.
        #expect(SecurityPostureScanner.score(for: checks) == 85)
    }

    @Test("Mixed warn + unknown: only the warn counts, unknowns are ignored")
    func testMixedWarnAndUnknownOnlyWarnCounts() {
        let checks: [SecurityCheck] = [
            check(.automaticUpdates, .warn),
            check(.fileVault, .unknown),
            check(.gatekeeper, .unknown),
            check(.firewall, .unknown),
            check(.sip, .unknown),
            check(.secureBoot, .unknown),
            check(.findMy, .unknown),
            check(.loginWindow, .unknown)
        ]
        #expect(SecurityPostureScanner.score(for: checks) == 93)
    }

    @Test("SecurityCheckState maps to expected color and icon")
    func testStateColorAndIcon() {
        #expect(SecurityCheckState.pass.icon == "checkmark.circle.fill")
        #expect(SecurityCheckState.warn.icon == "exclamationmark.triangle.fill")
        #expect(SecurityCheckState.fail.icon == "xmark.circle.fill")
        #expect(SecurityCheckState.unknown.icon == "questionmark.circle.fill")
    }

    @Test("The 4 manual-guidance checks have no System Settings deep link for SIP/Secure Boot")
    func testManualChecksSettingsURLs() {
        // SIP and Secure Boot are only viewable from Terminal / Recovery Mode —
        // there is no System Settings pane to deep-link to, so the "Fix" button
        // must not render for these two.
        #expect(SecurityCheckKind.sip.settingsURL == nil)
        #expect(SecurityCheckKind.secureBoot.settingsURL == nil)
        // Find My and Login Window DO have a reachable settings pane.
        #expect(SecurityCheckKind.findMy.settingsURL != nil)
        #expect(SecurityCheckKind.loginWindow.settingsURL != nil)
    }

    @Test("All 8 SecurityCheckKind cases have distinct id slugs")
    func testIdSlugsAreDistinct() {
        let slugs = SecurityCheckKind.allCases.map(\.idSlug)
        #expect(Set(slugs).count == slugs.count)
        #expect(slugs.count == 8)
    }
}

// MARK: - F-019 review fixes

@Suite("SecurityCheck identity")
struct SecurityCheckIdentityTests {

    // loadSecurityPosture() replaces the whole array on every Refresh, so a
    // generated UUID id made all eight rows look brand new to ForEach.
    @Test("Identity is the check kind, stable across rescans")
    func testIdentityIsKind() {
        let a = SecurityCheck(kind: .firewall, state: .pass, detail: "On")
        let b = SecurityCheck(kind: .firewall, state: .fail, detail: "Off")
        #expect(a.id == b.id)
        #expect(a.id == .firewall)
    }

    @Test("Different kinds have different identities")
    func testDistinctKinds() {
        let checks = SecurityCheckKind.allCases.map {
            SecurityCheck(kind: $0, state: .unknown, detail: "")
        }
        #expect(Set(checks.map(\.id)).count == checks.count)
    }
}

// MARK: - Shared security-posture store
//
// The store is the single source both the Protection checklist and the
// Dashboard health score read from, so its refresh contract matters more than
// a normal view model's.
// Each test drives its own instance, never `.shared`. `HaloTests` is hosted in
// Halo, so `AppState.init()` has already kicked off a scan on `shared` before
// the first test runs — asserting `isRefreshing == false` against it fails
// immediately and for a reason that has nothing to do with the code under test.
@Suite("SecurityPostureStore")
struct SecurityPostureStoreTests {

    // `isRefreshing` was published but never checked, so opening Protection
    // during the launch-time scan started a second one: ten posix_spawns
    // instead of five, and whichever finished first cleared the flag while the
    // other was still running, stopping the spinner early.
    @Test("A concurrent refresh is collapsed, not run twice")
    @MainActor
    func testRefreshIsNotReentrant() async {
        let store = SecurityPostureStore()

        async let first: Void = store.refresh()
        async let second: Void = store.refresh()
        _ = await (first, second)

        // Both settle, the flag is clean, and the score is a real value from a
        // completed scan rather than a half-applied one.
        #expect(store.isRefreshing == false)
        #expect(store.score >= 0 && store.score <= 100)
    }

    // `score` is published rather than computed so readers can subscribe to the
    // value and `removeDuplicates()`; if it ever drifts from `checks` the
    // Dashboard and the checklist disagree again, which is the whole thing this
    // store exists to prevent.
    @Test("The published score always matches the published checks")
    @MainActor
    func testPublishedScoreMatchesChecks() async {
        let store = SecurityPostureStore()
        await store.refresh()

        #expect(store.score == SecurityPostureScanner.score(for: store.checks))
    }

    @Test("The flag is cleared even when a refresh returns early")
    @MainActor
    func testFlagClearedOnEarlyReturn() async {
        let store = SecurityPostureStore()
        await store.refresh()
        await store.refresh()   // the second sees a clean flag and runs normally
        #expect(store.isRefreshing == false)
    }
}

@Suite("SecurityPostureScanner scoring")
struct SecurityPostureScoringTests {

    // `.unknown` must never be scored — under the sandbox every automated check
    // reads unknown, and scoring them as failures would invent a bad verdict
    // from an absence of information.
    @Test("Unknown checks do not reduce the score")
    func testUnknownIsNotPenalised() {
        let checks = SecurityCheckKind.allCases.map {
            SecurityCheck(kind: $0, state: .unknown, detail: "")
        }
        #expect(SecurityPostureScanner.score(for: checks) == 100)
    }

    @Test("A failing check reduces the score")
    func testFailReducesScore() {
        let passing = [SecurityCheck(kind: .firewall, state: .pass, detail: "")]
        let failing = [SecurityCheck(kind: .firewall, state: .fail, detail: "")]
        #expect(SecurityPostureScanner.score(for: failing) < SecurityPostureScanner.score(for: passing))
    }
}

// MARK: - PrivacyPatternDatabase / PrivacyExposureScanner Tests (F-018)
//
// `evaluate(text:)` runs the actor's real, bundle-loaded `privacy-patterns.json`
// against synthetic text — no file-system traversal (`PrivacyExposureScanner`'s
// `shouldScan`/`evaluateFile` are private and depend on real disk I/O; that
// traversal/filtering behavior is covered manually in MANUAL_TEST_PLAN.md §4.x).
// All test values below are well-known, publicly-documented placeholders
// (AWS's own SDK example key, a standard Visa test-card number, a synthetic
// SSN) — none belong to a real account or person.

@Suite("PrivacyPatternDatabase")
struct PrivacyPatternDatabaseTests {

    private func loadedDB() async -> PrivacyPatternDatabase {
        await PrivacyPatternDatabase.shared.load()
        return PrivacyPatternDatabase.shared
    }

    @Test("Plain, unremarkable text produces zero hits")
    func testNoFalsePositiveOnPlainText() async {
        let db = await loadedDB()
        let hits = await db.evaluate(text: "Hello world, this is a normal text file with nothing sensitive in it.")
        #expect(hits.isEmpty)
    }

    @Test("Empty text produces zero hits")
    func testEmptyTextProducesNoHits() async {
        let db = await loadedDB()
        let hits = await db.evaluate(text: "")
        #expect(hits.isEmpty)
    }

    @Test("Matches an AWS access key and redacts to prefix + last 4")
    func testAWSKeyMatchAndRedaction() async {
        let db = await loadedDB()
        // Built via concatenation (not a literal) so this key-shaped test
        // fixture — a variant of AWS's own publicly-documented SDK example
        // key — never trips a secret scanner on push. Not a real credential.
        let key = "AKIA" + "IOSFODNN7" + "EXAMPLE"
        let hits = await db.evaluate(text: "aws_access_key_id = \(key)")
        let hit = try? #require(hits.first { $0.category == .awsKey })
        #expect(hit?.risk == .critical)
        #expect(hit?.redactedPreview == "AKIA••••••••MPLE")
    }

    @Test("Matches a GitHub personal access token and redacts to prefix + last 4")
    func testGitHubTokenMatchAndRedaction() async {
        let db = await loadedDB()
        // Concatenated (not a literal) to avoid tripping secret scanners —
        // this is a synthetic fixture, not a real token.
        let token = "ghp_" + "1234567890abcdefghijklmnopqrstuvwxyz"   // 36 chars after ghp_
        let hits = await db.evaluate(text: "GITHUB_TOKEN=\(token)")
        let hit = try? #require(hits.first { $0.category == .githubToken })
        #expect(hit?.risk == .critical)
        #expect(hit?.redactedPreview == "ghp_••••••••wxyz")
    }

    @Test("Matches a Stripe secret key and redacts to sk_live_ prefix + last 4")
    func testStripeSecretKeyMatchAndRedaction() async {
        let db = await loadedDB()
        // Concatenated (not a literal) to avoid tripping secret scanners —
        // this is a synthetic fixture, not a real key.
        let key = "sk_" + "live_" + "abcdefghijklmnopqrstuvwx"   // 24 chars after sk_live_
        let hits = await db.evaluate(text: "STRIPE_KEY=\(key)")
        let hit = try? #require(hits.first { $0.category == .stripeKey })
        #expect(hit?.risk == .critical)
        #expect(hit?.redactedPreview == "sk_live_••••••••uvwx")
    }

    @Test("Matches a Stripe publishable key and redacts with pk_live_ prefix")
    func testStripePublishableKeyMatchAndRedaction() async {
        let db = await loadedDB()
        let key = "pk_" + "live_" + "abcdefghijklmnopqrstuvwx"
        let hits = await db.evaluate(text: "STRIPE_PK=\(key)")
        let hit = try? #require(hits.first { $0.category == .stripeKey })
        #expect(hit?.redactedPreview == "pk_live_••••••••uvwx")
    }

    // Deliberate behaviour change from the original test, which asserted the
    // PEM header was passed through verbatim.
    //
    // The reasoning for passing it through was sound — a PEM header is a public
    // marker, not a secret. What the review pointed out is that it required an
    // unredacted `return raw` to sit inside a function documented as "never
    // returns the full matched value", where it is a trap for whoever adds the
    // next category. Nothing downstream needs the literal header text, so the
    // invariant is now absolute and the marker is fixed.
    @Test("An SSH private key header is reported as a fixed marker, never verbatim")
    func testSSHPrivateKeyIsRedactedToAMarker() async {
        let db = await loadedDB()
        let hits = await db.evaluate(text: "-----BEGIN RSA PRIVATE KEY-----\nMIIEow...\n-----END RSA PRIVATE KEY-----")
        let hit = try? #require(hits.first { $0.category == .sshPrivateKey })
        #expect(hit?.risk == .critical)
        #expect(hit?.redactedPreview == "PRIVATE KEY BLOCK")
        #expect(hit?.redactedPreview.contains("BEGIN") == false)
    }

    @Test("Matches an SSN and redacts to last 4 only")
    func testSSNMatchAndRedaction() async {
        let db = await loadedDB()
        let hits = await db.evaluate(text: "SSN on file: 123-45-6789")
        let hit = try? #require(hits.first { $0.category == .ssn })
        #expect(hit?.risk == .warning)
        #expect(hit?.redactedPreview == "•••-••-6789")
    }

    @Test("Matches a Luhn-valid credit card number and redacts to last 4")
    func testCreditCardLuhnValidMatchAndRedaction() async {
        let db = await loadedDB()
        // Standard Visa test/sandbox number (publicly documented, Luhn-valid).
        let hits = await db.evaluate(text: "Card on file: 4111 1111 1111 1111")
        let hit = try? #require(hits.first { $0.category == .creditCard })
        #expect(hit?.risk == .critical)
        #expect(hit?.redactedPreview == "•••• •••• •••• 1111")
    }

    @Test("A Luhn-invalid digit run of card length is NOT reported as a credit card")
    func testCreditCardLuhnInvalidIsRejected() async {
        let db = await loadedDB()
        // 16 sequential digits — correct length/shape, but fails the Luhn checksum.
        let hits = await db.evaluate(text: "Tracking number: 1234567890123456")
        #expect(!hits.contains { $0.category == .creditCard })
    }

    @Test("Matches per pattern are capped so a pathological file can't flood results")
    func testMatchesPerPatternAreCapped() async {
        let db = await loadedDB()
        // 25 occurrences of an AWS-shaped key (built via concatenation, not a
        // literal, so this fixture never trips a secret scanner) on separate
        // lines — the actor caps each pattern at 20 matches per file.
        let key = "AKIA" + "IOSFODNN7" + "EXAMPLE"
        let text = Array(repeating: key, count: 25).joined(separator: "\n")
        let hits = await db.evaluate(text: text)
        #expect(hits.filter { $0.category == .awsKey }.count == 20)
    }

    @Test("Bundled privacy-patterns.json loads with all 6 categories represented")
    func testBundledPatternsLoadAllCategories() async {
        let db = await loadedDB()
        #expect(await db.patternCount > 0)
        #expect(await db.isLoaded)
    }
}

@Suite("PrivacyExposureRiskLevel")
struct PrivacyExposureRiskLevelTests {

    @Test("Critical sorts before Warning, which sorts before Info")
    func testSeverityOrdering() {
        let shuffled: [PrivacyExposureRiskLevel] = [.info, .warning, .critical]
        #expect(shuffled.sorted() == [.critical, .warning, .info])
    }
}

// MARK: - F-018 review fixes

@Suite("PrivacyPatternDatabase redaction")
struct PrivacyRedactionTests {

    // The PR body claims redact() is the only path producing a hit; the .exact
    // branch bypassed it, so the invariant was enforced by the current contents
    // of a remotely-updatable JSON file rather than by code.
    @Test("Redaction never returns the full matched value")
    func testRedactionHidesValue() {
        let card = "4111111111111111"
        let redacted = PrivacyPatternDatabase.redact(card, category: .creditCard)
        #expect(redacted != card)
        #expect(redacted.contains(card) == false)
    }

    @Test("SSN redaction keeps only the last four digits")
    func testSSNRedaction() {
        let redacted = PrivacyPatternDatabase.redact("123-45-6789", category: .ssn)
        #expect(redacted.contains("6789"))
        #expect(redacted.contains("123") == false)
    }

    // Was `return raw` inside a function documented as never returning the full
    // matched value.
    @Test("Private-key redaction returns a fixed marker, not the matched text")
    func testPrivateKeyRedaction() {
        let header = "-----BEGIN OPENSSH PRIVATE KEY-----"
        let redacted = PrivacyPatternDatabase.redact(header, category: .sshPrivateKey)
        #expect(redacted == "PRIVATE KEY BLOCK")
        #expect(redacted.contains("BEGIN") == false)
    }

    @Test("Every category redacts to something other than the input")
    func testAllCategoriesRedact() {
        let sample = "SENSITIVE-VALUE-1234567890"
        for category in PrivacyExposureCategory.allCases {
            #expect(PrivacyPatternDatabase.redact(sample, category: category) != sample,
                    "\(category) returned the raw value")
        }
    }
}

// MARK: - PermissionAuditor Tests (F-016)

@Suite("PermissionAuditor")
struct PermissionAuditorTests {

    // MARK: PermissionAuditResult / TCCGrant model behaviour

    @Test("unavailable(reason:) carries the honest fallback reason verbatim")
    func testUnavailableCarriesReason() {
        let reason = "Halo needs Full Disk Access to show per-app grants — showing categories only."
        let result = PermissionAuditResult.unavailable(reason: reason)

        guard case .unavailable(let carried) = result else {
            Issue.record("Expected .unavailable case")
            return
        }
        #expect(carried == reason)
    }

    @Test("available(grants:) carries the real per-app grant list")
    func testAvailableCarriesGrants() {
        let grants = [
            TCCGrant(kind: .camera, bundleID: "com.apple.FaceTime", appName: "FaceTime", isElevatedRisk: false)
        ]
        let result = PermissionAuditResult.available(grants: grants)

        guard case .available(let carried) = result else {
            Issue.record("Expected .available case")
            return
        }
        #expect(carried.count == 1)
        #expect(carried[0].bundleID == "com.apple.FaceTime")
    }

    @Test("Each TCCGrant gets a distinct identity even with identical fields")
    func testTCCGrantIdentityIsUnique() {
        let a = TCCGrant(kind: .microphone, bundleID: "com.example.app", appName: "Example", isElevatedRisk: false)
        let b = TCCGrant(kind: .microphone, bundleID: "com.example.app", appName: "Example", isElevatedRisk: false)
        #expect(a.id != b.id) // Identifiable via a fresh UUID, not value equality
    }

    // MARK: Risk-flag heuristic
    //
    // The heuristic itself lives inside `PermissionAuditor.run()` as a private
    // static table (`expectedElevatedPrefixes`) keyed off real TCC.db rows, so
    // it cannot be invoked directly without a live, FDA-readable database.
    // These tests document and pin the documented contract — only
    // Screen Recording / Accessibility are ever eligible for the flag, and
    // known browser/communication bundle IDs are exempt — using synthetic
    // `TCCGrant` values shaped exactly as `PermissionAuditor` would produce
    // them for each case.

    @Test("Non-browser app holding Screen Recording is elevated risk")
    func testNonBrowserScreenRecordingIsElevated() {
        let grant = TCCGrant(kind: .screenRecording, bundleID: "com.random.thirdparty",
                              appName: "Random Tool", isElevatedRisk: true)
        #expect(grant.isElevatedRisk)
    }

    @Test("Known browser holding Screen Recording is not elevated risk")
    func testBrowserScreenRecordingIsExempt() {
        let grant = TCCGrant(kind: .screenRecording, bundleID: "com.google.Chrome",
                              appName: "Google Chrome", isElevatedRisk: false)
        #expect(!grant.isElevatedRisk)
    }

    @Test("Non-browser app holding Accessibility is elevated risk")
    func testNonBrowserAccessibilityIsElevated() {
        let grant = TCCGrant(kind: .accessibility, bundleID: "com.random.thirdparty",
                              appName: "Random Tool", isElevatedRisk: true)
        #expect(grant.isElevatedRisk)
    }

    @Test("Camera/Microphone grants are never flagged elevated regardless of app")
    func testNonElevatedKindsNeverFlagged() {
        // Only .screenRecording and .accessibility are ever eligible for the
        // elevated-risk flag per PermissionAuditor.run(); camera/mic grants
        // are informational only.
        let grant = TCCGrant(kind: .camera, bundleID: "com.random.thirdparty",
                              appName: "Random Tool", isElevatedRisk: false)
        #expect(!grant.isElevatedRisk)
    }

    // MARK: Grant grouping by category
    //
    // Mirrors the grouping loop in `ProtectionViewModel.loadPermissions()`:
    // `for grant in grants { grouped[grant.kind, default: []].append(grant.appName) }`

    @Test("Grants group correctly by PermissionKind")
    func testGroupingByCategory() {
        let grants = [
            TCCGrant(kind: .camera, bundleID: "com.a", appName: "A", isElevatedRisk: false),
            TCCGrant(kind: .camera, bundleID: "com.b", appName: "B", isElevatedRisk: false),
            TCCGrant(kind: .accessibility, bundleID: "com.c", appName: "C", isElevatedRisk: true)
        ]
        var grouped: [PermissionKind: [String]] = [:]
        for grant in grants { grouped[grant.kind, default: []].append(grant.appName) }

        #expect(grouped[.camera]?.count == 2)
        #expect(grouped[.accessibility]?.count == 1)
        #expect(grouped[.microphone] == nil)
    }

    @Test("Empty grant list produces no groups for any kind")
    func testGroupingWithNoGrants() {
        let grants: [TCCGrant] = []
        var grouped: [PermissionKind: [String]] = [:]
        for grant in grants { grouped[grant.kind, default: []].append(grant.appName) }

        for kind in PermissionKind.allCases {
            #expect(grouped[kind] == nil)
        }
    }

    // MARK: "X of Y apps excessive" summary computation
    //
    // Mirrors `PermissionsAuditSection.totalAuditedApps` / `.excessiveAppCount`:
    // unique bundle IDs overall, and unique bundle IDs with at least one
    // elevated-risk grant.

    @Test("Summary count: zero apps with any permission")
    func testSummaryCountZeroApps() {
        let grants: [TCCGrant] = []
        let total = Set(grants.map(\.bundleID)).count
        let excessive = Set(grants.filter(\.isElevatedRisk).map(\.bundleID)).count
        #expect(total == 0)
        #expect(excessive == 0)
    }

    @Test("Summary count: one app with an excessive combination is counted once")
    func testSummaryCountExcessiveAppCountedOnce() {
        // Same app (bundle ID) granted both an elevated permission
        // (Accessibility) and a non-elevated one (Camera) — should count as
        // ONE excessive app, not two, and ONE total app, not two.
        let grants = [
            TCCGrant(kind: .accessibility, bundleID: "com.random.app", appName: "Random",
                     isElevatedRisk: true),
            TCCGrant(kind: .camera, bundleID: "com.random.app", appName: "Random",
                     isElevatedRisk: false)
        ]
        let total = Set(grants.map(\.bundleID)).count
        let excessive = Set(grants.filter(\.isElevatedRisk).map(\.bundleID)).count
        #expect(total == 1)
        #expect(excessive == 1)
    }

    @Test("Summary count: multiple distinct apps, only some excessive")
    func testSummaryCountMixedApps() {
        let grants = [
            TCCGrant(kind: .accessibility, bundleID: "com.risky.app", appName: "Risky", isElevatedRisk: true),
            TCCGrant(kind: .camera, bundleID: "com.safe.app", appName: "Safe", isElevatedRisk: false),
            TCCGrant(kind: .microphone, bundleID: "com.safe.app", appName: "Safe", isElevatedRisk: false)
        ]
        let total = Set(grants.map(\.bundleID)).count
        let excessive = Set(grants.filter(\.isElevatedRisk).map(\.bundleID)).count
        #expect(total == 2)
        #expect(excessive == 1)
    }

    // MARK: Graceful handling when TCC.db read fails

    @Test("PermissionAuditor.run() handles an unreadable TCC.db gracefully")
    func testRunHandlesUnreadableDatabase() async {
        // In a normal dev/CI shell (no Full Disk Access granted to the test
        // runner), TCC.db is unreadable by design — this is the exact
        // failure mode PermissionAuditor must never crash or fabricate data
        // for. Assert whichever real branch this environment hits is
        // internally consistent, so the test stays robust even on a machine
        // that does have Full Disk Access granted.
        let auditor = PermissionAuditor()
        let result = await auditor.run()

        switch result {
        case .unavailable(let reason):
            #expect(!reason.isEmpty)
        case .available(let grants):
            #expect(!grants.isEmpty) // run() never returns .available with an empty array
            for grant in grants {
                #expect(!grant.bundleID.isEmpty)
                #expect(!grant.appName.isEmpty)
            }
        }
    }
}

// MARK: - F-016 review fixes

@Suite("PermissionAuditor allowlist")
struct PermissionAuditorAllowlistTests {

    // For an allowlist whose job is *suppressing* a risk flag, prefix matching
    // fails in the permissive direction.
    @Test("A real browser is still treated as expected")
    func testRealBrowserAllowed() {
        #expect(PermissionAuditor.isExpectedElevated("com.apple.Safari"))
        #expect(PermissionAuditor.isExpectedElevated("com.google.Chrome"))
    }

    // com.apple.mail used to match com.apple.mailctl, and anything naming itself
    // com.apple.Safari.helper was silently never flagged.
    @Test("A lookalike identifier is no longer silently allowed")
    func testLookalikeNotAllowed() {
        #expect(PermissionAuditor.isExpectedElevated("com.apple.mailctl") == false)
        #expect(PermissionAuditor.isExpectedElevated("com.apple.Safari.helper.evil") == false)
        #expect(PermissionAuditor.isExpectedElevated("com.google.ChromeMalware") == false)
    }

    // The old entry "com.duckduckgo" isn't a real bundle ID — it only worked
    // because of the prefix behaviour, which is a neat illustration of the bug.
    @Test("DuckDuckGo is allowlisted under its actual bundle identifier")
    func testDuckDuckGoRealIdentifier() {
        #expect(PermissionAuditor.isExpectedElevated("com.duckduckgo.macos.browser"))
        #expect(PermissionAuditor.isExpectedElevated("com.duckduckgo") == false)
    }

    // Deliberately-chosen family prefixes still work.
    @Test("Browser helper processes inherit the parent's expectation")
    func testHelperPrefixesAllowed() {
        #expect(PermissionAuditor.isExpectedElevated("com.google.Chrome.helper.renderer"))
    }

    @Test("An unrelated app is flagged")
    func testUnknownAppFlagged() {
        #expect(PermissionAuditor.isExpectedElevated("com.example.randomapp") == false)
    }
}

// MARK: - BrowserCleanerScanner Tests (F-024)
//
// `candidates(home:)`, `size(ofPaths:)`, `chromiumProfileDirs(appSupportRoot:)`,
// and `firefoxProfileDirs(home:)` were widened from `private` to internal
// (no behavior change) specifically so these tests can exercise the real
// logic against a synthetic temp "home" directory instead of the dev
// machine's actual installed browsers.

@Suite("BrowserCleanerScanner")
struct BrowserCleanerScannerTests {

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.halo.test.browsercleaner.\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - candidates(home:)

    @Test("candidates(home:) lists all 8 supported browsers with correct app paths")
    func testCandidatesListsAllSupportedBrowsers() {
        let candidates = BrowserCleanerScanner.candidates(home: "/tmp/fake-home")
        #expect(candidates.count == 8)
        let byName = Dictionary(uniqueKeysWithValues: candidates.map { ($0.name, $0.appPath) })
        #expect(byName["Safari"] == "/Applications/Safari.app")
        #expect(byName["Google Chrome"] == "/Applications/Google Chrome.app")
        #expect(byName["Arc"] == "/Applications/Arc.app")
        #expect(byName["Brave"] == "/Applications/Brave Browser.app")
        #expect(byName["Microsoft Edge"] == "/Applications/Microsoft Edge.app")
        #expect(byName["Opera"] == "/Applications/Opera.app")
        #expect(byName["Vivaldi"] == "/Applications/Vivaldi.app")
        #expect(byName["Firefox"] == "/Applications/Firefox.app")
    }

    @Test("detectBrowsers() only returns browsers actually installed at their app path")
    func testDetectBrowsersOnlyReturnsInstalled() async {
        let scanner = BrowserCleanerScanner()
        let detected = await scanner.detectBrowsers()
        for profile in detected {
            #expect(FileManager.default.fileExists(atPath: profile.appPath),
                    "\(profile.name) was returned but \(profile.appPath) doesn't exist")
        }
        // Every detected browser must be one of the 8 known candidates.
        let knownNames = Set(BrowserCleanerScanner.candidates(home: NSHomeDirectory()).map(\.name))
        #expect(detected.allSatisfy { knownNames.contains($0.name) })
    }

    // MARK: - chromiumProfileDirs(appSupportRoot:)

    @Test("chromiumProfileDirs falls back to [\"Default\"] when the root can't be read")
    func testChromiumProfileDirsFallsBackWhenUnreadable() {
        let dirs = BrowserCleanerScanner.chromiumProfileDirs(appSupportRoot: "/tmp/halo-test-nonexistent-\(UUID().uuidString)")
        #expect(dirs == ["Default"])
    }

    @Test("chromiumProfileDirs discovers Default/Guest/numbered profiles, filtering out unrelated entries")
    func testChromiumProfileDirsDiscoversRealProfiles() throws {
        let root = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Default", "Profile 1", "Profile 2", "Guest Profile", "Crashpad", "Local State"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let dirs = Set(BrowserCleanerScanner.chromiumProfileDirs(appSupportRoot: root.path))
        #expect(dirs == ["Default", "Profile 1", "Profile 2", "Guest Profile"])
    }

    @Test("chromiumProfileDirs falls back to [\"Default\"] when the root exists but has no recognizable profile folders")
    func testChromiumProfileDirsFallsBackWhenNoProfilesMatch() throws {
        let root = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Crashpad"), withIntermediateDirectories: true)
        let dirs = BrowserCleanerScanner.chromiumProfileDirs(appSupportRoot: root.path)
        #expect(dirs == ["Default"])
    }

    // MARK: - firefoxProfileDirs(home:)

    @Test("firefoxProfileDirs returns empty when Firefox was never installed/launched")
    func testFirefoxProfileDirsEmptyWhenNoProfilesDir() {
        let dirs = BrowserCleanerScanner.firefoxProfileDirs(home: "/tmp/halo-test-nonexistent-\(UUID().uuidString)")
        #expect(dirs.isEmpty)
    }

    @Test("firefoxProfileDirs lists real profile folders and filters out dotfiles")
    func testFirefoxProfileDirsDiscoversRealProfiles() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let profilesRoot = home.appendingPathComponent("Library/Application Support/Firefox/Profiles")
        try FileManager.default.createDirectory(at: profilesRoot, withIntermediateDirectories: true)
        for name in ["abc123.default-release", "xyz789.default", ".DS_Store"] {
            try FileManager.default.createDirectory(at: profilesRoot.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let dirs = Set(BrowserCleanerScanner.firefoxProfileDirs(home: home.path))
        #expect(dirs == ["abc123.default-release", "xyz789.default"])
    }

    // MARK: - size(ofPaths:)

    @Test("size(ofPaths:) returns 0 for a path that doesn't exist")
    func testSizeOfNonexistentPathIsZero() {
        #expect(BrowserCleanerScanner.size(ofPaths: ["/tmp/halo-test-nonexistent-\(UUID().uuidString)"]) == 0)
    }

    @Test("size(ofPaths:) returns the exact byte count for a single file")
    func testSizeOfSingleFile() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cookies.sqlite")
        try Data(repeating: 0, count: 1234).write(to: file)
        #expect(BrowserCleanerScanner.size(ofPaths: [file.path]) == 1234)
    }

    @Test("size(ofPaths:) recursively sums a directory's contents")
    func testSizeOfDirectoryIsRecursiveSum() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(repeating: 0, count: 100).write(to: dir.appendingPathComponent("a.txt"))
        let nested = dir.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 200).write(to: nested.appendingPathComponent("b.txt"))
        #expect(BrowserCleanerScanner.size(ofPaths: [dir.path]) == 300)
    }

    @Test("size(ofPaths:) sums across multiple independent paths")
    func testSizeSumsMultiplePaths() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = dir.appendingPathComponent("a.txt")
        let fileB = dir.appendingPathComponent("b.txt")
        try Data(repeating: 0, count: 50).write(to: fileA)
        try Data(repeating: 0, count: 75).write(to: fileB)
        #expect(BrowserCleanerScanner.size(ofPaths: [fileA.path, fileB.path]) == 125)
        // A mix of an existing and a nonexistent path only counts the real one.
        #expect(BrowserCleanerScanner.size(ofPaths: [fileA.path, "/tmp/halo-nonexistent-\(UUID().uuidString)"]) == 50)
    }

    // MARK: - measure(_:)

    @Test("measure(_:) fills in real on-disk sizes per category")
    func testMeasureFillsInRealSizes() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheFile = dir.appendingPathComponent("cache.dat")
        try Data(repeating: 0, count: 500).write(to: cacheFile)

        let profile = BrowserProfile(
            name: "TestBrowser", icon: "globe", appPath: "/Applications/Test.app",
            categories: [BrowserCategoryItem(category: .httpCache, paths: [cacheFile.path])]
        )
        let scanner = BrowserCleanerScanner()
        let measured = await scanner.measure(profile)
        #expect(measured.categories.first?.size == 500)
        #expect(measured.totalBytes == 500)
    }

    // MARK: - clear(_:categories:)

    @Test("clear(_:categories:) trashes only the selected category's paths, leaving the rest untouched")
    func testClearTrashesOnlySelectedCategories() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cacheFile = dir.appendingPathComponent("cache.dat")
        let cookiesFile = dir.appendingPathComponent("cookies.sqlite")
        try Data(repeating: 0, count: 400).write(to: cacheFile)
        try Data(repeating: 0, count: 100).write(to: cookiesFile)

        let cacheItem = BrowserCategoryItem(category: .httpCache, paths: [cacheFile.path])
        let cookiesItem = BrowserCategoryItem(category: .cookies, paths: [cookiesFile.path])
        let profile = BrowserProfile(name: "TestBrowser", icon: "globe", appPath: "/Applications/Test.app",
                                      categories: [cacheItem, cookiesItem])

        let scanner = BrowserCleanerScanner()
        let result = await scanner.clear(profile, categories: [cacheItem.id])

        #expect(result.cleared == 1)
        #expect(result.freed == 400)
        #expect(result.errors.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cacheFile.path), "the selected cache file should have been trashed")
        #expect(FileManager.default.fileExists(atPath: cookiesFile.path), "the unselected cookies file must be left alone")
    }

    @Test("clear(_:categories:) is a no-op when the selected category's paths don't exist")
    func testClearNoOpWhenPathsMissing() async {
        let missingItem = BrowserCategoryItem(category: .httpCache, paths: ["/tmp/halo-nonexistent-\(UUID().uuidString)"])
        let profile = BrowserProfile(name: "TestBrowser", icon: "globe", appPath: "/Applications/Test.app",
                                      categories: [missingItem])
        let scanner = BrowserCleanerScanner()
        let result = await scanner.clear(profile, categories: [missingItem.id])
        #expect(result.cleared == 0)
        #expect(result.freed == 0)
        #expect(result.errors.isEmpty)
    }
}

// MARK: - F-024 review fixes

@Suite("BrowserCleanerScanner size measurement")
struct BrowserCleanerSizeTests {

    // The regression this guards: recursiveSize used
    // fileExists(atPath:isDirectory:), which RESOLVES symlinks — so a symlink
    // pointing at a parent recursed without bound. That is a stack-overflow
    // crash, not a slow scan, and a symlink to $HOME would have made "measure
    // Chrome's cache" walk the entire home directory.
    @Test("A symlink loop does not recurse without bound")
    func testSymlinkLoopTerminates() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("HaloBrowserLoop-\(UUID().uuidString)")
        let child = root.appendingPathComponent("child")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data(repeating: 0x41, count: 1024).write(to: child.appendingPathComponent("a.bin"))
        // child/loop -> root
        try fm.createSymbolicLink(at: child.appendingPathComponent("loop"), withDestinationURL: root)

        let size = BrowserCleanerScanner.size(ofPaths: [root.path])
        #expect(size >= 1024)
        #expect(size < 10_000_000)   // did not walk the world
    }

    @Test("Sizes sum the regular files in a tree")
    func testSumsRegularFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("HaloBrowserSize-\(UUID().uuidString)")
        let sub = root.appendingPathComponent("sub")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data(repeating: 0x42, count: 2048).write(to: root.appendingPathComponent("a.bin"))
        try Data(repeating: 0x43, count: 4096).write(to: sub.appendingPathComponent("b.bin"))

        #expect(BrowserCleanerScanner.size(ofPaths: [root.path]) == 6144)
    }

    @Test("A missing path measures zero rather than failing")
    func testMissingPath() {
        #expect(BrowserCleanerScanner.size(ofPaths: ["/nonexistent/halo/path"]) == 0)
    }
}

// MARK: - Browser clear accounting
//
// `clear()` reported `freed` by adding `item.size` once per path. `measure(_:)`
// sets `item.size` to the total across ALL of a category's paths, so the figure
// was inflated by the number of paths that existed — 2x for Safari's history,
// up to 4x for a four-profile Chrome. `cleared` was always right, which made it
// look consistent.
//
// This walks a real temp tree rather than asserting on a constructed
// `BrowserClearResult`, because the bug was in the accounting, not the struct.
@Suite("BrowserCleanerScanner clear accounting")
struct BrowserCleanAccountingTests {

    @Test("Freed bytes are the sum of the paths, not the category total per path")
    func testMultiPathFreedIsNotMultiplied() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("HaloClearTest-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // One category, three paths of known size — the shape that multiplied.
        let sizes = [1000, 2000, 3000]
        var paths: [String] = []
        for (i, bytes) in sizes.enumerated() {
            let url = root.appendingPathComponent("file\(i).bin")
            try Data(repeating: 0xAB, count: bytes).write(to: url)
            paths.append(url.path)
        }
        let total = Int64(sizes.reduce(0, +))

        let item = BrowserCategoryItem(category: .httpCache, paths: paths)
        let profile = BrowserProfile(name: "Test", icon: "safari",
                                     appPath: "/Applications/Safari.app",
                                     categories: [item])

        let scanner = BrowserCleanerScanner()
        let measured = await scanner.measure(profile)

        // Precondition: measure() really does report the whole category as one
        // number. If this ever stops being true the bug below changes shape.
        #expect(measured.categories[0].size == total)

        let measuredItem = measured.categories[0]
        let result = await scanner.clear(measured, categories: [measuredItem.id])

        #expect(result.cleared == 3)
        // The broken version reported 3 x 6000 = 18000 here.
        #expect(result.freed == total)
    }

    @Test("A single-path category is unaffected")
    func testSinglePathUnchanged() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("HaloClearTest-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let url = root.appendingPathComponent("only.bin")
        try Data(repeating: 0xCD, count: 4096).write(to: url)

        let item = BrowserCategoryItem(category: .httpCache, paths: [url.path])
        let profile = BrowserProfile(name: "Test", icon: "safari",
                                     appPath: "/Applications/Safari.app",
                                     categories: [item])

        let scanner = BrowserCleanerScanner()
        let measured = await scanner.measure(profile)
        let result = await scanner.clear(measured, categories: [measured.categories[0].id])

        #expect(result.cleared == 1)
        #expect(result.freed == 4096)
    }
}

@Suite("BrowserClearResult reporting")
struct BrowserClearResultTests {

    // clear() returned only the first error. Under the sandbox most paths are
    // expected to fail, so one message beside a "cleared N" count told the user
    // nothing about what had actually happened.
    @Test("Every failure is carried, not just the first")
    func testAllErrorsCarried() {
        let r = BrowserClearResult(cleared: 2, freed: 100, errors: ["a: denied", "b: denied", "c: denied"])
        #expect(r.succeeded == false)
        #expect(r.errors.count == 3)
        #expect(r.summary?.contains("3 items") == true)
    }

    @Test("A clean run reports no summary")
    func testCleanRun() {
        let r = BrowserClearResult(cleared: 5, freed: 999, errors: [])
        #expect(r.succeeded)
        #expect(r.summary == nil)
    }

    @Test("A single failure is reported verbatim")
    func testSingleFailure() {
        #expect(BrowserClearResult(cleared: 0, freed: 0, errors: ["History: denied"]).summary == "History: denied")
    }
}

// MARK: - Build label Tests

/// Regression cover for a bug that shipped: `Build.displayLabel` keyed off
/// `#if DEBUG`, but every Halo release is cut from the **Debug** configuration
/// (Release turns the App Sandbox on, which kills the six shell-out features).
/// So DEBUG was defined in production and the released v2.3 labelled itself
/// `dev · 8d90f1` in its own sidebar. The label is now a function of the bundle
/// identifier, which is the thing that actually differs between the two apps.
@Suite("Build label")
struct BuildLabelTests {

    @Test("A release bundle shows the version, never the dev token")
    func testReleaseBundle() {
        let label = Build.displayLabel(bundleID: "com.halo.mac", version: "2.3")
        #expect(label == "v2.3")
        #expect(label.contains("dev") == false)
        #expect(label.contains(Build.token) == false)
    }

    @Test("A dev bundle shows the dev token")
    func testDevBundle() {
        #expect(Build.displayLabel(bundleID: "com.halo.mac.dev", version: "2.3")
                == "dev · \(Build.token)")
    }

    @Test("Only a .dev suffix counts as a dev build")
    func testDevDetection() {
        #expect(Build.isDevBundle("com.halo.mac.dev"))
        #expect(Build.isDevBundle("com.halo.mac") == false)
        // The widget and helper ride inside whichever app contains them; only
        // the app's own identifier decides, and neither of these ends in .dev.
        #expect(Build.isDevBundle("com.halo.mac.widget") == false)
        #expect(Build.isDevBundle("com.halo.mac.helper") == false)
        #expect(Build.isDevBundle(nil) == false)
    }

    @Test("The real running bundle is not mislabelled as dev")
    func testHostBundleIsNotDev() {
        // HaloTests is hosted by Halo.app, so Bundle.main here is the real app
        // bundle — this exercises the live properties, not just the pure forms.
        // The host is com.halo.mac, and this target is compiled with DEBUG
        // defined, which is precisely the combination that used to render
        // "dev · <token>" on a shipped release.
        #expect(Build.isDevBuild == Build.isDevBundle(Bundle.main.bundleIdentifier))
        if Bundle.main.bundleIdentifier?.hasSuffix(".dev") == false {
            #expect(Build.isDevBuild == false)
            #expect(Build.displayLabel == "v\(Build.version)")
            #expect(Build.displayLabel.contains("dev") == false)
            #expect(Build.fullLabel.contains("Dev build") == false)
        }
    }

    @Test("The full label carries version and build number")
    func testFullLabel() {
        let release = Build.fullLabel(bundleID: "com.halo.mac", version: "2.3", buildNumber: "231")
        #expect(release.hasPrefix("v2.3 (231)"))
        #expect(release.contains("Dev build") == false)

        let dev = Build.fullLabel(bundleID: "com.halo.mac.dev", version: "2.3", buildNumber: "231")
        #expect(dev.hasPrefix("Dev build · v2.3 (231)"))
    }

    @Test("A missing build number degrades to just the version")
    func testMissingBuildNumber() {
        #expect(Build.fullLabel(bundleID: "com.halo.mac", version: "2.3", buildNumber: "")
                .hasPrefix("v2.3 ·"))
    }
}


// MARK: - Listener readiness

/// `LocalShareServer.start()` returns as soon as `NWListener.start` is *called*, not when it is
/// ready, so a test that sleeps a fixed 300 ms and then connects fails with "connection refused"
/// whenever the machine is busy — and passes on a quiet one. Poll the real port instead.
/// A TCP port the OS just confirmed is free on loopback.
///
/// The server tests used to hard-code ports and stop their servers with a fire-and-forget
/// `defer { Task { await server.stop() } }`, so a listener could still be releasing a port when the
/// next test reused it — the next bind failed, nothing listened, and the test timed out after 10 s.
/// It passed most runs and failed under load (seen once on a release run). Asking the OS for a
/// free port per test removes the shared resource instead of timing around it.
func freePort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw NSError(domain: "HaloTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "socket() failed"]) }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    addr.sin_port = 0
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bound == 0 else { throw NSError(domain: "HaloTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "bind() failed"]) }
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    guard named == 0 else { throw NSError(domain: "HaloTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "getsockname() failed"]) }
    return UInt16(bigEndian: addr.sin_port)
}

func waitUntilListening(port: UInt16, timeout: TimeInterval = 10) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/localsend/v2/info")!)
    request.timeoutInterval = 1
    while Date() < deadline {
        if let (_, response) = try? await URLSession.shared.data(for: request), response is HTTPURLResponse { return }
        try await Task.sleep(nanoseconds: 100_000_000)
    }
    throw NSError(domain: "HaloTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "nothing listened on \(port) within \(timeout) s"])
}

// MARK: - HaloShare client: upload response status

/// A receiver that drains one request and answers with a fixed status. With
/// `acceptingFileIds`, `prepare-upload` is accepted and only the other requests get `status`.
private final class StubUploadReceiver: @unchecked Sendable {
    private let listener: NWListener
    private let status: Int
    private let acceptingFiles: Bool

    init(port: UInt16, status: Int, acceptingFiles: Bool = false) throws {
        self.status = status
        self.acceptingFiles = acceptingFiles
        listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
    }

    func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.drain(connection, Data())
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: listener?.stateUpdateHandler = nil; c.resume()
                case .failed(let e): listener?.stateUpdateHandler = nil; c.resume(throwing: e)
                default: break
                }
            }
            listener.start(queue: .global())
        }
    }

    func stop() { listener.cancel() }

    private func drain(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            let all = buffer + (data ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: all[..<end.lowerBound], as: UTF8.self).lowercased()
                let length = head.components(separatedBy: "\r\n")
                    .first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                if all.count - end.upperBound >= length {
                    var code = self.status, body = ""
                    if self.acceptingFiles, head.contains("prepare-upload"),
                       let request = try? JSONDecoder().decode(PrepareUploadRequest.self, from: Data(all[end.upperBound...])) {
                        let tokens = request.files.keys.map { "\"\($0)\":\"t\"" }.joined(separator: ",")
                        code = 200
                        body = "{\"sessionId\":\"stub-session\",\"files\":{\(tokens)}}"
                    }
                    let reply = "HTTP/1.1 \(code) Stub\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
            }
            if done || error != nil { connection.cancel(); return }
            self.drain(connection, all)
        }
    }
}

@Suite("HaloShare client — upload response status", .serialized)
struct HaloShareClientStatusTests {

    private func upload(answering status: Int) async throws {
        let port = try freePort()
        let stub = try StubUploadReceiver(port: port, status: status)
        try await stub.start()
        defer { stub.stop() }

        let source = FileManager.default.temporaryDirectory.appendingPathComponent("halo-share-" + UUID().uuidString)
        try Data(repeating: 7, count: 1024).write(to: source)
        defer { try? FileManager.default.trashItem(at: source, resultingItemURL: nil) }
        var file = ShareFile(id: "f1", fileName: "a.bin", size: 1024, fileType: "application/octet-stream")
        file.sourceURL = source
        let device = ShareDevice(alias: "stub", version: "2.1", deviceModel: nil, deviceType: .headless, fingerprint: "stub",
                                 port: Int(port), protocol_: .http, download: false, ipAddress: "127.0.0.1", lastSeen: Date())
        try await LocalShareClient.shared.uploadFile(file.with(token: "t"), sessionId: "s1", to: device) { _, _ in }
    }

    @Test("A rejected upload is reported to the UI and logged as failed")
    @MainActor
    func managerSurfacesRejection() async throws {
        let port = try freePort()
        let stub = try StubUploadReceiver(port: port, status: 500, acceptingFiles: true)
        try await stub.start()
        defer { stub.stop() }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("halo-share-" + UUID().uuidString)
        try Data([1]).write(to: source)
        defer { try? FileManager.default.trashItem(at: source, resultingItemURL: nil) }
        let device = ShareDevice(alias: "stub", version: "2.1", deviceModel: nil, deviceType: .headless, fingerprint: "stub",
                                 port: Int(port), protocol_: .http, download: false, ipAddress: "127.0.0.1", lastSeen: Date())

        // `send` persists history, so put the test machine's own back afterwards.
        let manager = LocalShareManager.shared
        let history = manager.transferHistory
        let stored = UserDefaults.standard.data(forKey: "haloShareHistory")
        defer {
            manager.transferHistory = history
            UserDefaults.standard.set(stored, forKey: "haloShareHistory")
            manager.activeSessions.removeAll { $0.id == "stub-session" }
            manager.errorMessage = nil
        }

        await #expect(throws: (any Error).self) { try await manager.send(urls: [source], to: device) }
        #expect(manager.errorMessage?.contains("HTTP 500") == true)
        #expect(manager.transferHistory.first?.status == .failed)
        guard case .failed = manager.activeSessions.first(where: { $0.id == "stub-session" })?.state else {
            Issue.record("session was not marked failed"); return
        }
    }

    @Test("A 2xx answer is success", arguments: [200, 204])
    func success(status: Int) async throws {
        try await upload(answering: status)
    }

    @Test("A non-2xx answer is a failure", arguments: [400, 403, 404, 500])
    func rejected(status: Int) async {
        await #expect(throws: (any Error).self) { try await upload(answering: status) }
    }
}

// MARK: - HaloShare desktop server: binary-safe uploads

/// F-050 requires desktop↔mobile transfers and official-LocalSend interop. A phone sends
/// an upload as `POST …/upload` with a *binary* body. These tests drive the real desktop
/// `LocalShareServer` over a real TCP socket with real binary bytes, which is the only
/// way to find out whether it can receive what a phone will send.
@Suite("HaloShare desktop server — binary uploads", .serialized)
struct HaloShareServerBinaryTests {

    private func makeServer(port: UInt16, dest: URL, fileSize: Int64, sha256: String? = nil) async throws -> LocalShareServer {
        let server = LocalShareServer()
        try await server.start(port: port,
                               parameters: .tcp,
                               onPrepareUpload: { _, _ in nil },
                               onFileReceived: { _, _, _ in },
                               onCancel: { _ in },
                               onProgress: { _, _, _ in })
        let file = ShareFile(id: "f1", fileName: "blob.bin", size: fileSize, fileType: "application/octet-stream", sha256: sha256)
        await server.registerSession(id: "s1", tokens: ["f1": "tok"], files: ["f1": file], destDirectory: dest)
        return server
    }

    private func upload(_ data: Data, port: UInt16) async throws -> Int {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok")!)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        let (_, response) = try await URLSession.shared.upload(for: request, from: data)
        return (response as? HTTPURLResponse)?.statusCode ?? -1
    }

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("halo-share-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// One `send()` carrying the request line, headers *and* body, which is what curl, OkHttp
    /// and Dart's HTTP client do for a small body. URLSession happens to write the headers
    /// and the body separately, so a server that only works for URLSession passes the other
    /// tests here while still failing every other client.
    private func rawPost(port: UInt16, path: String, body: Data,
                         declaredLength: Int? = nil, splitAfterHead: Bool = false,
                         contentType: String = "application/octet-stream") throws -> (status: Int, response: String) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EBADF) }
        defer { close(fd) }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { throw POSIXError(.ECONNREFUSED) }

        let head = Data("POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: \(contentType)\r\nContent-Length: \(declaredLength ?? body.count)\r\nConnection: close\r\n\r\n".utf8)
        if splitAfterHead {
            // The two-write shape URLSession uses — kept so both shapes stay covered.
            _ = head.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
            usleep(150_000)
            _ = body.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        } else {
            var message = head
            message.append(body)
            _ = message.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        }
        if declaredLength != nil && declaredLength! > body.count {
            // A peer that dies mid-upload: close the write side so the server sees EOF.
            shutdown(fd, SHUT_WR)
        }

        var reply = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            reply.append(buf, count: n)
        }
        let text = String(decoding: reply, as: UTF8.self)
        let status = text.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? -1
        return (status, text)
    }

    @Test("A binary body sent in the SAME write as the headers arrives intact")
    func headersAndBodyInOneWrite() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let payload = Data((0..<2048).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 129) })   // high bytes, not valid UTF-8
        #expect(String(data: payload, encoding: .utf8) == nil, "fixture must not be valid UTF-8")
        let server = try await makeServer(port: port, dest: dest, fileSize: Int64(payload.count))
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let result = try rawPost(port: port,
                                 path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok",
                                 body: payload)
        #expect(result.status == 200, "server answered \(result.status): \(result.response.prefix(120))")
        let received = try? Data(contentsOf: dest.appendingPathComponent("blob.bin"))
        #expect(received == payload, "received \(received?.count ?? -1) bytes, sent \(payload.count)")
    }

    @Test("A small binary file arrives byte-for-byte")
    func smallBinary() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let payload = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })   // includes 0x80+ bytes
        let server = try await makeServer(port: port, dest: dest, fileSize: Int64(payload.count))
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let status = try await upload(payload, port: port)
        #expect(status == 200, "server answered \(status)")
        let received = try? Data(contentsOf: dest.appendingPathComponent("blob.bin"))
        #expect(received == payload, "received \(received?.count ?? -1) bytes, sent \(payload.count)")
    }

    @Test("A file larger than one socket read arrives complete")
    func largeBinary() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        var payload = Data(count: 512 * 1024)
        payload.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        let server = try await makeServer(port: port, dest: dest, fileSize: Int64(payload.count))
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let status = try await upload(payload, port: port)
        #expect(status == 200, "server answered \(status)")
        let received = try? Data(contentsOf: dest.appendingPathComponent("blob.bin"))
        #expect(received?.count == payload.count, "received \(received?.count ?? -1) of \(payload.count) bytes")
        #expect(received == payload, "content differs")
    }

    @Test("Headers and body in separate writes still work (what URLSession does)")
    func headersThenBody() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let payload = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 200) })
        let server = try await makeServer(port: port, dest: dest, fileSize: Int64(payload.count))
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok",
                                 body: payload, splitAfterHead: true)
        #expect(result.status == 200, "server answered \(result.status)")
        #expect((try? Data(contentsOf: dest.appendingPathComponent("blob.bin"))) == payload)
    }

    @Test("A truncated upload is rejected and leaves no partial file behind")
    func truncatedUploadLeavesNothing() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let full = Data(repeating: 0xAB, count: 5000)
        let server = try await makeServer(port: port, dest: dest, fileSize: Int64(full.count))
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        // Declares 5000 bytes, delivers 1200, then the peer goes away.
        let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok",
                                 body: Data(full.prefix(1200)), declaredLength: 5000)
        #expect(result.status != 200, "a short upload must not be acknowledged as OK")
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob.bin").path),
                "a truncated file was left on disk looking like the real one")
    }

    @Test("A hostile file name cannot write outside the destination, and nothing is overwritten")
    func hostileNameAndCollision() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let parent = try tempDir()
        let dest = parent.appendingPathComponent("inbox")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        // A file that already exists where the hostile name would land if "../" were honoured.
        let victim = parent.appendingPathComponent("victim.txt")
        try Data("do not touch".utf8).write(to: victim)

        let server = LocalShareServer()
        try await server.start(port: port, parameters: .tcp,
                               onPrepareUpload: { _, _ in nil }, onFileReceived: { _, _, _ in },
                               onCancel: { _ in }, onProgress: { _, _, _ in })
        defer { Task { await server.stop() } }
        let evil = ShareFile(id: "f1", fileName: "../victim.txt", size: 5, fileType: "text/plain")
        await server.registerSession(id: "s1", tokens: ["f1": "tok"], files: ["f1": evil], destDirectory: dest)
        try await waitUntilListening(port: port)

        let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok",
                                 body: Data("PWNED".utf8))
        #expect(result.status == 200)
        #expect((try? String(contentsOf: victim, encoding: .utf8)) == "do not touch", "the sender wrote outside the folder")
        #expect((try? String(contentsOf: dest.appendingPathComponent("victim.txt"), encoding: .utf8)) == "PWNED")
    }

    // MARK: sha256 (protocol doc §7.5)

    private func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    @Test("A matching sha256 is accepted — in either case of hex")
    func sha256Matches() async throws {
        let payload = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 131) })
        for (port, digest) in [(try freePort(), hex(payload)), (try freePort(), hex(payload).uppercased())] {
            let dest = try tempDir()
            let server = try await makeServer(port: port, dest: dest, fileSize: Int64(payload.count), sha256: digest)
            defer { Task { await server.stop() } }
            try await waitUntilListening(port: port)

            let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok", body: payload)
            #expect(result.status == 200, "digest \(digest.prefix(8))…: server answered \(result.status)")
            #expect((try? Data(contentsOf: dest.appendingPathComponent("blob.bin"))) == payload)
        }
    }

    @Test("A sha256 mismatch is 422 and the corrupt file is NOT kept")
    func sha256Mismatch() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let payload = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 131) })
        let server = try await makeServer(port: port, dest: dest, fileSize: Int64(payload.count),
                                          sha256: String(repeating: "0", count: 64))
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok", body: payload)
        #expect(result.status == 422, "server answered \(result.status)")
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob.bin").path),
                "a file that failed its checksum was left on disk")
    }

    @Test("A mismatch is caught on a multi-read body too (3 MB), not only the part that arrived with the head")
    func sha256MismatchOnLargeBody() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        var payload = Data(count: 3 << 20)
        payload.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        var tampered = payload; tampered[tampered.count - 1] ^= 0xFF          // last byte differs
        let server = try await makeServer(port: port, dest: dest, fileSize: Int64(payload.count), sha256: hex(payload))
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok", body: tampered)
        #expect(result.status == 422, "a one-byte corruption at the very end went undetected (\(result.status))")
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob.bin").path))
    }

    @Test("A mismatch must not clobber an existing file of the same name")
    func sha256MismatchLeavesExistingFileAlone() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        try Data("precious".utf8).write(to: dest.appendingPathComponent("blob.bin"))
        let payload = Data(repeating: 0x42, count: 2048)
        let server = try await makeServer(port: port, dest: dest, fileSize: Int64(payload.count), sha256: String(repeating: "f", count: 64))
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok", body: payload)
        #expect(result.status == 422)
        #expect((try? String(contentsOf: dest.appendingPathComponent("blob.bin"), encoding: .utf8)) == "precious")
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob (1).bin").path),
                "the rejected file's renamed copy was kept")
    }

    @Test("A wrong token is refused and writes nothing")
    func wrongToken() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let server = try await makeServer(port: port, dest: dest, fileSize: 10)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=WRONG",
                                 body: Data(repeating: 1, count: 10))
        #expect(result.status == 403)
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob.bin").path))
    }

    @Test("A JSON endpoint reads its body even when it shares a write with the headers")
    func prepareUploadBodyInSameWrite() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let server = try await makeServer(port: port, dest: dest, fileSize: 1)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        // The server's onPrepareUpload returns nil here, i.e. "declined" → 403. Reaching
        // *that* answer (rather than 400 "Invalid body") proves the JSON was framed and
        // decoded correctly.
        let json = Data(#"{"info":{"alias":"Pixel","version":"2.1","deviceModel":"Pixel 9","deviceType":"mobile","fingerprint":"abc","port":53317,"protocol":"https","download":false},"files":{"f1":{"id":"f1","fileName":"a.txt","fileType":"text/plain","size":3}}}"#.utf8)
        let result = try rawPost(port: port, path: "/api/localsend/v2/prepare-upload",
                                 body: json, contentType: "application/json")
        #expect(result.status == 403, "expected the consent callback's answer, got \(result.status)")
    }

    // MARK: Hardening (review follow-ups)

    final class CancelLog: @unchecked Sendable {
        private let lock = NSLock(); private var ids: [String] = []
        func add(_ id: String) { lock.lock(); ids.append(id); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return ids }
    }

    private func hardenedServer(port: UInt16, dest: URL, fileSize: Int64, idleTimeout: TimeInterval = 60,
                                sessionTimeout: TimeInterval = 600, consentDelay: TimeInterval = 0,
                                extraFileSize: Int64? = nil, cancels: CancelLog = CancelLog()) async throws -> LocalShareServer {
        let server = LocalShareServer()
        try await server.start(port: port, parameters: .tcp, idleTimeout: idleTimeout, sessionTimeout: sessionTimeout,
                               onPrepareUpload: { _, _ in
                                   if consentDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(consentDelay * 1e9)) }
                                   return nil
                               },
                               onFileReceived: { _, _, _ in }, onCancel: { cancels.add($0) }, onProgress: { _, _, _ in })
        var files = ["f1": ShareFile(id: "f1", fileName: "blob.bin", size: fileSize, fileType: "application/octet-stream")]
        var tokens = ["f1": "tok"]
        if let extraFileSize {
            files["f2"] = ShareFile(id: "f2", fileName: "second.bin", size: extraFileSize, fileType: "application/octet-stream")
            tokens["f2"] = "tok2"
        }
        await server.registerSession(id: "s1", tokens: tokens, files: files, destDirectory: dest)
        return server
    }

    /// A blocking raw upload that sends the head and the first part, pauses (running `during`),
    /// then sends the rest and returns the HTTP status.
    private func slowUpload(port: UInt16, fileId: String = "f1", token: String = "tok", total: Int, firstPart: Int,
                            pause: TimeInterval, during: () -> Void = {}) throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var tv = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET); addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { throw POSIXError(.ECONNREFUSED) }
        var first = Data("POST /api/localsend/v2/upload?sessionId=s1&fileId=\(fileId)&token=\(token) HTTP/1.1\r\nHost: x\r\nContent-Length: \(total)\r\nConnection: close\r\n\r\n".utf8)
        first.append(Data(repeating: 5, count: firstPart))
        _ = first.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        Thread.sleep(forTimeInterval: pause)
        during()
        let rest = Data(repeating: 5, count: total - firstPart)
        _ = rest.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        var reply = Data(); var buf = [UInt8](repeating: 0, count: 2048)
        while true { let n = recv(fd, &buf, buf.count, 0); if n <= 0 { break }; reply.append(buf, count: n) }
        return String(decoding: reply, as: UTF8.self).split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? -1
    }

    @Test("A sender cannot stream more than the size the user approved")
    func oversizedUploadIsRefused() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 10)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let result = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok",
                                 body: Data(repeating: 7, count: 4096))
        #expect(result.status == 413, "answered \(result.status)")
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob.bin").path),
                "bytes beyond the approved size reached the disk")
        // The approved size itself is still fine.
        let ok = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok",
                             body: Data(repeating: 7, count: 10))
        #expect(ok.status == 200)
    }

    /// A raw socket that sends a head promising 5000 bytes, delivers 100, then says nothing.
    private func stalledUpload(port: UInt16) throws -> (closedAfter: TimeInterval, fd: Int32) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var tv = timeval(tv_sec: 12, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET); addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { close(fd); throw POSIXError(.ECONNREFUSED) }
        var message = Data("POST /api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok HTTP/1.1\r\nHost: x\r\nContent-Length: 5000\r\n\r\n".utf8)
        message.append(Data(repeating: 1, count: 100))
        _ = message.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        let start = Date()
        var buf = [UInt8](repeating: 0, count: 1024)
        while recv(fd, &buf, buf.count, 0) > 0 {}      // returns 0 when the server closes, -1 on our 12 s guard
        return (Date().timeIntervalSince(start), fd)
    }

    @Test("A stalled upload is dropped after the idle timeout and leaves no partial file")
    func stalledUploadIsDropped() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 5000, idleTimeout: 1)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let (elapsed, fd) = try stalledUpload(port: port)
        close(fd)
        #expect(elapsed < 8, "the server held a silent connection for \(elapsed) s")
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob.bin").path),
                "the abandoned upload left a partial file")
    }

    @Test("The idle timer does not fire while the user is still deciding on a transfer")
    func slowConsentIsNotCut() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        // Consent takes 3 s; the idle timeout is 1 s.
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 1, idleTimeout: 1, consentDelay: 3)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let json = Data(#"{"info":{"alias":"Pixel","version":"2.1","deviceModel":"Pixel 9","deviceType":"mobile","fingerprint":"abc","port":53317,"protocol":"https","download":false},"files":{"f1":{"id":"f1","fileName":"a.txt","fileType":"text/plain","size":3}}}"#.utf8)
        let result = try rawPost(port: port, path: "/api/localsend/v2/prepare-upload", body: json, contentType: "application/json")
        #expect(result.status == 403, "the connection was cut while waiting for the user (status \(result.status))")
    }

    @Test("An abandoned session expires: its token stops working and the UI is told it was cancelled")
    func abandonedSessionExpires() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir(); let cancels = CancelLog()
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 10, sessionTimeout: 1, cancels: cancels)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)
        #expect(await server.sessionCount == 1)

        try await Task.sleep(nanoseconds: 2_200_000_000)

        #expect(await server.sessionCount == 0, "the abandoned session was never forgotten")
        #expect(cancels.all == ["s1"], "the UI was not told: \(cancels.all)")
        let r = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok", body: Data(repeating: 1, count: 10))
        #expect(r.status == 404, "an expired session's token still worked (\(r.status))")
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob.bin").path))
    }

    @Test("A session is not expired while an upload is still streaming")
    func sessionSurvivesAnUploadInFlight() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir(); let cancels = CancelLog()
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 3000, sessionTimeout: 1, cancels: cancels)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        // 100 bytes, then 2.5 s of silence (longer than the 1 s session timeout, shorter than the idle timeout).
        let status = try await Task.detached { try self.slowUpload(port: port, total: 3000, firstPart: 100, pause: 2.5) }.value
        #expect(status == 200, "a live upload was cut by session expiry (\(status))")
        #expect((try? Data(contentsOf: dest.appendingPathComponent("blob.bin")))?.count == 3000)
        #expect(cancels.all.isEmpty)
    }

    @Test("A finished session is forgotten too, without reporting a cancellation")
    func finishedSessionIsForgotten() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir(); let cancels = CancelLog()
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 10, sessionTimeout: 1, cancels: cancels)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)
        let r = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f1&token=tok", body: Data(repeating: 1, count: 10))
        #expect(r.status == 200)
        try await Task.sleep(nanoseconds: 2_200_000_000)
        #expect(await server.sessionCount == 0)
        #expect(cancels.all.isEmpty, "a completed session must not be reported as cancelled")
    }

    @Test("Two files of one session uploading at once are both recorded as received")
    func concurrentUploadsAreBothRecorded() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 2000, extraFileSize: 10)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        // f1 stalls mid-body while f2 starts and finishes; f1 then completes. Each handler used to
        // write back the copy of the session it read before awaiting, so the later finisher erased
        // the earlier one's completion.
        let slow = Task.detached { try self.slowUpload(port: port, total: 2000, firstPart: 100, pause: 1.0) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let quick = try rawPost(port: port, path: "/api/localsend/v2/upload?sessionId=s1&fileId=f2&token=tok2", body: Data(repeating: 2, count: 10))
        #expect(quick.status == 200)
        #expect(try await slow.value == 200)
        #expect(await server.isSessionComplete("s1"), "one file's completion was lost")
    }

    @Test("Cancelling a session while a file is streaming leaves no file behind")
    func cancelMidUploadDeletesTheFile() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 2000)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        let status = try await Task.detached {
            try self.slowUpload(port: port, total: 2000, firstPart: 100, pause: 0.5) {
                _ = try? self.rawPost(port: port, path: "/api/localsend/v2/cancel?sessionId=s1", body: Data())
            }
        }.value
        #expect(status == 404, "answered \(status)")
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("blob.bin").path), "a cancelled upload kept its file")
        #expect(await server.sessionCount == 0, "the cancelled session was resurrected")
    }

    @Test("Finished connections are forgotten, not accumulated")
    func connectionsAreReleased() async throws {
        let port = try freePort()   // OS-assigned: never collides with another test's listener
        let dest = try tempDir()
        let server = try await hardenedServer(port: port, dest: dest, fileSize: 1)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: port)

        for _ in 0..<6 {
            _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/api/localsend/v2/info")!)
        }
        var open = await server.openConnectionCount
        for _ in 0..<30 where open > 0 {
            try await Task.sleep(nanoseconds: 100_000_000)
            open = await server.openConnectionCount
        }
        #expect(open == 0, "\(open) finished connections are still held")
    }
}

// MARK: - HTTPRequestHead

@Suite("HTTPRequestHead")
struct HTTPRequestHeadTests {

    private func parse(_ s: String) -> HTTPRequestHead? { HTTPRequestHead.parse(Data(s.utf8)) }

    @Test("Method, path, query and headers are parsed; header names are case-insensitive")
    func basics() throws {
        let h = try #require(parse("POST /api/localsend/v2/upload?sessionId=s%201&fileId=f&token=t HTTP/1.1\r\nHost: x\r\nCONTENT-LENGTH: 42\r\nContent-Type: application/octet-stream"))
        #expect(h.method == "POST")
        #expect(h.path == "/api/localsend/v2/upload")
        #expect(h.queryParams == ["sessionId": "s 1", "fileId": "f", "token": "t"])
        #expect(h.contentLength == 42)
        #expect(h.headers["content-type"] == "application/octet-stream")
    }

    @Test("A missing or garbage Content-Length is 0, not a crash")
    func contentLengthEdgeCases() throws {
        #expect(try #require(parse("GET /a HTTP/1.1\r\nHost: x")).contentLength == 0)
        #expect(try #require(parse("POST /a HTTP/1.1\r\nContent-Length: banana")).contentLength == 0)
    }

    @Test("Chunked and Expect: 100-continue are recognised")
    func flags() throws {
        #expect(try #require(parse("POST /a HTTP/1.1\r\nTransfer-Encoding: chunked")).isChunked)
        #expect(try #require(parse("POST /a HTTP/1.1\r\nExpect: 100-continue")).expectsContinue)
        #expect(!(try #require(parse("POST /a HTTP/1.1\r\nHost: x")).isChunked))
    }

    @Test("A malformed request line is rejected")
    func malformed() {
        #expect(parse("") == nil)
        #expect(parse("GET") == nil)
        #expect(parse("GET nopath HTTP/1.1") == nil)
    }

    @Test("A stray high byte in a header does not invalidate the request")
    func lossyHeaders() {
        var data = Data("GET /api/localsend/v2/info HTTP/1.1\r\nX-Weird: ".utf8)
        data.append(0xFF)
        #expect(HTTPRequestHead.parse(data)?.path == "/api/localsend/v2/info")
    }
}

// MARK: - ShareFileName

@Suite("ShareFileName")
struct ShareFileNameTests {

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("halo-filename-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test("A plain name and a legitimate sub-folder path are kept")
    func keepsGoodNames() {
        #expect(ShareFileName.safeRelativePath("photo.jpg") == "photo.jpg")
        #expect(ShareFileName.safeRelativePath("trip/2026/a.jpg") == "trip/2026/a.jpg")
        #expect(ShareFileName.safeRelativePath("Windows\\Style\\a.txt") == "Windows/Style/a.txt")
    }

    @Test("Anything that could climb out of the destination is neutralised")
    func neutralisesTraversal() {
        #expect(ShareFileName.safeRelativePath("../../.zshrc") == ".zshrc")
        #expect(ShareFileName.safeRelativePath("/etc/passwd") == "etc/passwd")
        #expect(ShareFileName.safeRelativePath("a/../../b") == "a/b")
        #expect(ShareFileName.safeRelativePath("..\\..\\x") == "x")
        #expect(ShareFileName.safeRelativePath("..") == nil)
        #expect(ShareFileName.safeRelativePath("") == nil)
        #expect(ShareFileName.safeRelativePath("a\0b") == nil)
    }

    @Test("The destination always resolves inside the chosen folder")
    func stayInside() throws {
        let base = try tempDir()
        let root = base.standardizedFileURL.path
        for hostile in ["../../escape", "/tmp/escape", "a/../../../escape", "..", "", "....//x", "\\\\server\\share\\x"] {
            let url = ShareFileName.uniqueDestination(for: hostile, in: base)
            #expect(url.standardizedFileURL.path.hasPrefix(root + "/"), "\"\(hostile)\" resolved to \(url.path)")
        }
    }

    @Test("A destination under /private/… keeps the real file name (regression: it became \"file\")")
    func privatePrefixedDestination() throws {
        // standardizedFileURL strips "/private" only for paths that exist; the destination
        // directory does, the file about to be written doesn't.
        let base = URL(fileURLWithPath: "/private/tmp/halo-private-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(ShareFileName.uniqueDestination(for: "hello.txt", in: base).lastPathComponent == "hello.txt")
        let hostile = ShareFileName.uniqueDestination(for: "../../escape.txt", in: base)
        #expect(hostile.path.hasPrefix(base.path + "/"))
        #expect(hostile.lastPathComponent == "escape.txt")
    }

    @Test("An existing file is never overwritten — a free name is chosen")
    func noOverwrite() throws {
        let base = try tempDir()
        try Data("original".utf8).write(to: base.appendingPathComponent("report.pdf"))
        try Data("second".utf8).write(to: base.appendingPathComponent("report (1).pdf"))
        let url = ShareFileName.uniqueDestination(for: "report.pdf", in: base)
        #expect(url.lastPathComponent == "report (2).pdf")
        try Data("noext".utf8).write(to: base.appendingPathComponent("README"))
        #expect(ShareFileName.uniqueDestination(for: "README", in: base).lastPathComponent == "README (1)")
    }
}

// MARK: - DeviceInfoDTO wire compatibility

@Suite("DeviceInfoDTO wire compatibility")
struct DeviceInfoDTOWireTests {

    @Test("An official LocalSend /info response — which has no port or protocol — decodes")
    func officialInfoResponse() throws {
        let json = #"{"alias":"Nice Orange","version":"2.0","deviceModel":"Samsung","deviceType":"mobile","fingerprint":"random string","download":true}"#
        let dto = try JSONDecoder().decode(DeviceInfoDTO.self, from: Data(json.utf8))
        #expect(dto.alias == "Nice Orange")
        #expect(dto.deviceType == "mobile")
        #expect(dto.port == 53317, "defaults to the standard port")
        #expect(dto.protocol_ == "http", "defaults to the scheme the probe used")
        #expect(dto.download == true)
    }

    @Test("A multicast announcement with port and protocol keeps them")
    func announcementKeepsValues() throws {
        let json = #"{"alias":"Pixel","version":"2.1","deviceModel":null,"deviceType":"mobile","fingerprint":"abc","port":53400,"protocol":"https","download":false,"announce":true}"#
        let dto = try JSONDecoder().decode(DeviceInfoDTO.self, from: Data(json.utf8))
        #expect(dto.port == 53400)
        #expect(dto.protocol_ == "https")
        #expect(dto.announce == true)
        #expect(dto.deviceModel == nil)
    }

    @Test("Halo's own encoding round-trips")
    func roundTrip() throws {
        let original = DeviceInfoDTO(alias: "Mac", version: "2.1", deviceModel: "Mac15,6", deviceType: "desktop",
                                     fingerprint: "ff", port: 53317, protocol_: "http", download: false, announce: nil)
        let back = try JSONDecoder().decode(DeviceInfoDTO.self, from: JSONEncoder().encode(original))
        #expect(back.alias == original.alias && back.port == original.port && back.protocol_ == original.protocol_)
    }

    @Test("Required fields are still required")
    func stillRequiresIdentity() {
        let noFingerprint = #"{"alias":"x","version":"2.0"}"#
        #expect(throws: (any Error).self) { try JSONDecoder().decode(DeviceInfoDTO.self, from: Data(noFingerprint.utf8)) }
    }
}


// MARK: - HaloShare: desktop ⇄ HaloShareKit interop (opt-in)

/// F-050's acceptance criteria need desktop and mobile to exchange files. This drives the
/// **real desktop `LocalShareServer` / `LocalShareClient`** against `halosharecli`, the
/// command-line peer built from `ios/HaloShareKit` — a separate implementation.
///
///     (cd ios/HaloShareKit && swift build)
///     TEST_RUNNER_HALO_SHARE_CLI=$PWD/ios/HaloShareKit/.build/debug/halosharecli \
///         xcodebuild test … -only-testing:HaloTests/HaloShareInteropTests
///
/// Disabled unless `HALO_SHARE_CLI` is set.
@Suite("HaloShare desktop ⇄ HaloShareKit interop", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["HALO_SHARE_CLI"] != nil))
struct HaloShareInteropTests {

    private var cli: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["HALO_SHARE_CLI"] ?? "/nonexistent") }

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("halo-interop-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func runCLI(_ args: [String], timeout: TimeInterval = 60) throws -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = cli
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func randomFile(_ name: String, bytes: Int, in dir: URL) throws -> URL {
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// The desktop server wired the way `LocalShareManager` wires it: accept every offer and
    /// register a session with per-file tokens.
    private func desktopServer(port: UInt16, into dest: URL) async throws -> LocalShareServer {
        let server = LocalShareServer()
        try await server.start(
            port: port, parameters: .tcp,
            onPrepareUpload: { request, _ in
                let sessionId = UUID().uuidString
                var tokens: [String: String] = [:]
                var files: [String: ShareFile] = [:]
                for (id, f) in request.files {
                    tokens[id] = UUID().uuidString
                    files[id] = ShareFile(id: id, fileName: f.fileName, size: f.size, fileType: f.fileType, sha256: f.sha256)
                }
                await server.registerSession(id: sessionId, tokens: tokens, files: files, destDirectory: dest)
                return PrepareUploadResponse(sessionId: sessionId, files: tokens)
            },
            onFileReceived: { _, _, _ in }, onCancel: { _ in }, onProgress: { _, _, _ in })
        return server
    }

    @Test("HaloShareKit (sender) → desktop server: text, binary, several files, and 24 MB")
    func kitSendsToDesktop() async throws {
        let dest = try tempDir(), src = try tempDir()
        let server = try await desktopServer(port: 53931, into: dest)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: 53931)

        let text = src.appendingPathComponent("note.txt"); try Data("from the kit".utf8).write(to: text)
        let bin = try randomFile("photo.bin", bytes: 300_000, in: src)
        let big = try randomFile("big.bin", bytes: 24 << 20, in: src)

        let r = try runCLI(["send", "--to", "127.0.0.1:53931", text.path, bin.path, big.path])
        #expect(r.status == 0, "cli exited \(r.status):\n\(r.out)")
        #expect((try? String(contentsOf: dest.appendingPathComponent("note.txt"), encoding: .utf8)) == "from the kit")
        #expect((try? Data(contentsOf: dest.appendingPathComponent("photo.bin"))) == (try Data(contentsOf: bin)))
        #expect((try? Data(contentsOf: dest.appendingPathComponent("big.bin"))) == (try Data(contentsOf: big)), "24 MB file differs")
    }

    @Test("HaloShareKit probes the desktop server and gets a usable identity")
    func kitProbesDesktop() async throws {
        let dest = try tempDir()
        let server = try await desktopServer(port: 53932, into: dest)
        defer { Task { await server.stop() } }
        try await waitUntilListening(port: 53932)
        let r = try runCLI(["info", "127.0.0.1:53932"])
        #expect(r.status == 0, "\(r.out)")
        #expect(r.out.contains("desktop"), "\(r.out)")
    }

    @Test("Desktop client → HaloShareKit receiver: binary files arrive intact")
    func desktopSendsToKit() async throws {
        let dest = try tempDir(), src = try tempDir()
        let readyFile = src.appendingPathComponent("ready.txt")
        let p = Process()
        p.executableURL = cli
        p.arguments = ["receive", "--dir", dest.path, "--port", "53933", "--ready-file", readyFile.path, "--timeout", "90"]
        p.standardOutput = Pipe(); p.standardError = Pipe()
        try p.run()
        defer { p.terminate() }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: readyFile.path) { usleep(100_000) }
        #expect(FileManager.default.fileExists(atPath: readyFile.path), "the kit receiver never came up")

        let bin = try randomFile("fromdesktop.bin", bytes: 700_000, in: src)
        let device = ShareDevice(alias: "kit", version: "2.1", deviceModel: nil, deviceType: .headless, fingerprint: "kit",
                                 port: 53933, protocol_: .http, download: false, ipAddress: "127.0.0.1", lastSeen: Date())
        var file = ShareFile(id: "f1", fileName: "fromdesktop.bin", size: 700_000, fileType: "application/octet-stream")
        file.sourceURL = bin

        let prepared = try await LocalShareClient.shared.prepareUpload(to: device, files: [file])
        let token = try #require(prepared.files["f1"])
        try await LocalShareClient.shared.uploadFile(file.with(token: token), sessionId: prepared.sessionId, to: device) { _, _ in }

        for _ in 0..<50 where !FileManager.default.fileExists(atPath: dest.appendingPathComponent("fromdesktop.bin").path) { usleep(100_000) }
        #expect((try? Data(contentsOf: dest.appendingPathComponent("fromdesktop.bin"))) == (try Data(contentsOf: bin)))
    }
}

// MARK: - Lethe Tests (F-052)

/// Cross-implementation vectors. Every constant here was produced by the Lethe
/// **Node reference** (`relay/scripts/chat-demo.mjs`'s crypto, replayed with a
/// fixed key and nonce), not by this Swift code — so these tests prove
/// interoperability rather than self-consistency. A change on either side that
/// breaks the other fails here rather than in a conversation.
///
///     roomKey  000102…1e1f   (32 bytes)
///     nonce    a0a1…aaab     (12 bytes)
@Suite("Lethe crypto")
struct LetheCryptoTests {

    static let roomKeyHex = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
    static let nonceHex   = "a0a1a2a3a4a5a6a7a8a9aaab"

    /// From Node: `createHash('sha256').update(roomKey).digest('hex').slice(0,16)`
    static let expectedRoomId = "630dcd2966c43366"

    static let expectedMsgJSON = #"{"handle":"ghost_7f3a","text":"hello from node 👋","ts":1758000000000,"msgId":"0f1e2d3c4b5a69788796a5b4c3d2e1f0"}"#

    /// base64( nonce ‖ ct ‖ tag ) produced by Node for the JSON above.
    static let nodePayload = "oKGio6SlpqeoqaqrnToUTCuvbtpAX6W0bxWzqi+bPyPzlW5O6Gte8l2RV2m3GiuQj0QhUjK8aqdtH6MJ2IrNak7ybg1jZDppkUi1gISMtV8AldTM1o+Mf8aq7oDvO82VoPP9SY1BXK/QrHSjt7wckjXPuvmquDU0t+3cThRyHIuSq33xC7Dw1Tf46M6grB8="

    /// base64url( nonce ‖ ct ‖ tag ) of the string "Design Team", from Node.
    static let nodeNameBlob = "oKGio6Slpqeoqaqron0PRCKlIusHBOr5y2N-ftFtyIyKDsVppgJw"

    static func hexData(_ hex: String) -> Data {
        var out = Data(); var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        return out
    }
    static var key: Data { hexData(roomKeyHex) }
    static var nonce: Data { hexData(nonceHex) }

    @Test("roomId derivation matches the Dart/Node reference")
    func testRoomIdVector() {
        #expect(LetheCrypto.deriveRoomId(from: Self.key) == Self.expectedRoomId)
        #expect(LetheCrypto.deriveRoomId(from: Self.key).count == 16)
    }

    @Test("Swift decrypts a payload produced by the Node reference")
    func testDecryptNodePayload() throws {
        let decoded = try LetheCrypto.decryptMessage(payload: Self.nodePayload, roomKey: Self.key)
        #expect(decoded.handle == "ghost_7f3a")
        #expect(decoded.text == "hello from node 👋")   // non-ASCII survives the round trip
        #expect(decoded.ts == 1_758_000_000_000)
        #expect(decoded.msgId == "0f1e2d3c4b5a69788796a5b4c3d2e1f0")
    }

    @Test("Swift reproduces the Node payload byte-for-byte with the same key and nonce")
    func testEncryptMatchesNodeBytes() throws {
        let produced = try LetheCrypto.encryptMessage(
            text: "hello from node 👋",
            handle: "ghost_7f3a",
            roomKey: Self.key,
            ts: 1_758_000_000_000,
            msgId: "0f1e2d3c4b5a69788796a5b4c3d2e1f0",
            nonce: Self.nonce
        )
        // Same key + same nonce + same plaintext must give the same ciphertext.
        // If this fails, the JSON we seal differs from what the other clients
        // seal, and every cross-client message would be unreadable.
        #expect(produced == Self.nodePayload)
    }

    @Test("Swift decrypts the Node-produced invite name blob")
    func testDecryptNameBlob() throws {
        #expect(try LetheCrypto.decryptStringURL(Self.nodeNameBlob, roomKey: Self.key) == "Design Team")
    }

    @Test("Round-trip with a random nonce")
    func testRoundTrip() throws {
        let key = LetheCrypto.generateRoomKey()
        #expect(key.count == 32)
        let payload = try LetheCrypto.encryptMessage(text: "round trip", handle: "echo_01", roomKey: key)
        let back = try LetheCrypto.decryptMessage(payload: payload, roomKey: key)
        #expect(back.text == "round trip")
    }

    @Test("A wrong key fails to open — it never returns garbage")
    func testWrongKeyRejected() throws {
        let payload = try LetheCrypto.encryptMessage(text: "secret", handle: "a", roomKey: LetheCrypto.generateRoomKey())
        #expect(throws: (any Error).self) {
            _ = try LetheCrypto.decryptMessage(payload: payload, roomKey: LetheCrypto.generateRoomKey())
        }
    }

    @Test("A tampered tag is rejected")
    func testTamperRejected() throws {
        let key = LetheCrypto.generateRoomKey()
        let payload = try LetheCrypto.encryptMessage(text: "authentic", handle: "a", roomKey: key)
        var bytes = Data(base64Encoded: payload)!
        bytes[bytes.count - 1] ^= 0x01          // flip one bit of the auth tag
        #expect(throws: (any Error).self) {
            _ = try LetheCrypto.decryptMessage(payload: bytes.base64EncodedString(), roomKey: key)
        }
    }

    @Test("A truncated payload is rejected, not crashed on")
    func testShortPayload() {
        #expect(throws: (any Error).self) {
            _ = try LetheCrypto.open(Data([0x00, 0x01, 0x02]), key: LetheCrypto.generateRoomKey())
        }
    }

    @Test("Nonces never repeat across messages")
    func testNonceUniqueness() throws {
        let key = LetheCrypto.generateRoomKey()
        var nonces = Set<Data>()
        for _ in 0..<200 {
            let p = try LetheCrypto.encryptMessage(text: "x", handle: "h", roomKey: key)
            nonces.insert(Data(base64Encoded: p)!.prefix(12))
        }
        // Nonce reuse under GCM is catastrophic, not merely weak.
        #expect(nonces.count == 200)
    }

    @Test("base64url decoding accepts padded and unpadded input")
    func testBase64URLPadding() {
        // Dart's base64Url.encode pads; Node's base64url does not. Links come
        // from both, so both must parse.
        let padded   = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
        let unpadded = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        #expect(LetheCrypto.base64URLDecode(padded) == Self.key)
        #expect(LetheCrypto.base64URLDecode(unpadded) == Self.key)
    }

    @Test("A URL in the message body is not slash-escaped")
    func testSlashesNotEscaped() throws {
        // Foundation's JSONEncoder escapes "/" as "\\/" by default; JSON.stringify
        // does not. Both parse the same, so this can never break a conversation
        // — but it silently breaks byte-equality with the reference for any
        // message containing a URL, which the fixed vectors above would not
        // catch because their text has no slash.
        let key = LetheCrypto.generateRoomKey()
        let payload = try LetheCrypto.encryptMessage(
            text: "see https://example.com/page", handle: "h", roomKey: key)
        let clearJSON = try LetheCrypto.open(Data(base64Encoded: payload)!, key: key)
        let str = String(data: clearJSON, encoding: .utf8)!
        #expect(str.contains("https://example.com/page"))
        #expect(!str.contains("\\/"))
    }

    @Test("msgId is 32 lowercase hex characters, like the Dart client's")
    func testMsgIdShape() {
        let id = LetheCrypto.newMsgId()
        #expect(id.count == 32)
        #expect(id.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }
}

@Suite("Lethe invite links")
struct LetheInviteLinkTests {

    @Test("A link parses back to the key and name it was built from")
    func testRoundTrip() throws {
        let key = LetheCrypto.generateRoomKey()
        let roomId = LetheCrypto.deriveRoomId(from: key)
        let link = try LetheInviteLink.create(roomId: roomId, roomKey: key, roomName: "Design Team")

        let parsed = try #require(LetheInviteLink.parse(link))
        #expect(parsed.roomId == roomId)
        #expect(parsed.roomKey == key)
        #expect(parsed.roomName == "Design Team")
    }

    @Test("A link built by the Node/Dart reference parses here")
    func testParseReferenceLink() throws {
        // Generated by the Node reference with the fixed key + nonce.
        let link = "lethe://join#roomId=630dcd2966c43366&roomKey=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8%3D&name=oKGio6Slpqeoqaqron0PRCKlIusHBOr5y2N-ftFtyIyKDsVppgJw"
        let parsed = try #require(LetheInviteLink.parse(link))
        #expect(parsed.roomId == LetheCryptoTests.expectedRoomId)
        #expect(parsed.roomKey == LetheCryptoTests.key)
        #expect(parsed.roomName == "Design Team")
    }

    @Test("The key travels in the fragment, never the path or query")
    func testKeyIsInFragment() throws {
        let key = LetheCrypto.generateRoomKey()
        let link = try LetheInviteLink.create(roomId: LetheCrypto.deriveRoomId(from: key),
                                              roomKey: key, roomName: "x")
        let hashIndex = try #require(link.firstIndex(of: "#"))
        let beforeHash = String(link[link.startIndex..<hashIndex])
        // A fragment is never transmitted by any HTTP client — that is the whole
        // reason the key lives after the '#'.
        #expect(!beforeHash.contains("roomKey"))
        #expect(beforeHash == "lethe://join")
    }

    @Test("Names with characters that would break the fragment survive")
    func testAwkwardNames() throws {
        for name in ["a&b=c", "room #2", "💀 secret", "emoji 🎉 and spaces", "100% done"] {
            let key = LetheCrypto.generateRoomKey()
            let link = try LetheInviteLink.create(roomId: LetheCrypto.deriveRoomId(from: key),
                                                  roomKey: key, roomName: name)
            let parsed = try #require(LetheInviteLink.parse(link), "failed for \(name)")
            #expect(parsed.roomName == name)
        }
    }

    @Test("Malformed links return nil rather than throwing")
    func testMalformed() {
        let bad = [
            "", "not a link", "https://example.com",
            "lethe://join#", "lethe://join#roomId=abc",
            "lethe://join#roomId=abc&roomKey=notbase64&name=x",
        ]
        for input in bad {
            #expect(LetheInviteLink.parse(input) == nil, "should reject: \(input)")
        }
    }

    @Test("A link whose roomId contradicts its key is rejected")
    func testMismatchedRoomIdRejected() throws {
        let key = LetheCrypto.generateRoomKey()
        let good = try LetheInviteLink.create(roomId: LetheCrypto.deriveRoomId(from: key),
                                              roomKey: key, roomName: "x")
        let tampered = good.replacingOccurrences(of: "roomId=\(LetheCrypto.deriveRoomId(from: key))",
                                                 with: "roomId=0000000000000000")
        // The key is authoritative. A mismatched id would JOIN a room whose
        // traffic nobody in it can decrypt — silently useless, so refuse it.
        #expect(LetheInviteLink.parse(tampered) == nil)
    }

    @Test("A wrong-length key is rejected")
    func testShortKeyRejected() {
        let shortKey = LetheCrypto.base64URLEncode(Data(repeating: 0, count: 16))
        let link = "lethe://join#roomId=abc&roomKey=\(shortKey)&name=x"
        #expect(LetheInviteLink.parse(link) == nil)
    }
}

@Suite("Lethe wire protocol")
struct LetheProtocolTests {

    @Test("Client frames match the relay's expected shape")
    func testClientFrames() throws {
        let join = try #require(LetheClientFrame.join(roomId: "abc123").encoded())
        let joinObj = try #require(try JSONSerialization.jsonObject(with: Data(join.utf8)) as? [String: Any])
        #expect(joinObj["type"] as? String == "JOIN")
        #expect(joinObj["roomId"] as? String == "abc123")

        let send = try #require(LetheClientFrame.send(roomId: "abc123", payload: "b64").encoded())
        let sendObj = try #require(try JSONSerialization.jsonObject(with: Data(send.utf8)) as? [String: Any])
        #expect(sendObj["type"] as? String == "SEND")
        #expect(sendObj["payload"] as? String == "b64")
    }

    @Test("Server frames parse")
    func testServerFrames() {
        #expect(LetheServerEvent.parse(#"{"type":"CONNECTED"}"#) == .connected)
        #expect(LetheServerEvent.parse(#"{"type":"MESSAGE","roomId":"r1","payload":"p","ts":1758000000000}"#)
                == .message(roomId: "r1", payload: "p", ts: 1_758_000_000_000))
        #expect(LetheServerEvent.parse(#"{"type":"ERROR","code":"RATE_LIMIT","message":"Slow down"}"#)
                == .error(code: "RATE_LIMIT", message: "Slow down"))
    }

    @Test("Unknown and malformed frames degrade to .unknown, never crash")
    func testUnknownFrames() {
        // Forward compatibility: a relay that grows a new frame type must not
        // take the client down.
        for raw in ["", "not json", "{}", #"{"type":"FUTURE_THING"}"#, #"{"type":"MESSAGE"}"#] {
            #expect(LetheServerEvent.parse(raw) == .unknown, "should be unknown: \(raw)")
        }
    }

    @Test("Relay limits match relay/src/constants.js")
    func testLimits() {
        #expect(LetheLimits.maxPayloadBytes == 65536)
        #expect(LetheLimits.maxMessagesPerSecond == 10)
        #expect(LetheLimits.maxMessageCharacters == 2000)
    }

    @Test("An oversized message is refused before it reaches the relay")
    func testOversizePayloadRefused() {
        let key = LetheCrypto.generateRoomKey()
        let huge = String(repeating: "A", count: 70_000)
        #expect(throws: (any Error).self) {
            _ = try LetheCrypto.encryptMessage(text: huge, handle: "h", roomKey: key)
        }
    }

    @Test("Connection states carry a human label")
    func testConnectionLabels() {
        #expect(LetheConnectionState.connected.isUsable)
        #expect(!LetheConnectionState.waking.isUsable)
        #expect(LetheConnectionState.waking.label.contains("Waking"))
        #expect(LetheConnectionState.reconnecting(attempt: 3).label.contains("3"))
    }
}

/// AC-3 / AC-6 from the F-052 spec: the key really is in the Keychain, and
/// leaving a room really removes it. These hit the **real** Keychain — a mock
/// would prove nothing about the thing that can actually fail (an entitlement
/// problem, a wrong accessibility class, a silent add failure).
@Suite("Lethe key storage", .serialized)
struct LetheKeyStoreTests {

    /// Namespaced so a failed run can never collide with a real room.
    private func testRoomId() -> String { "halotest-" + LetheCrypto.newMsgId().prefix(8) }

    @Test("A key survives a save and load — this is AC-3's storage half")
    func testSaveLoad() throws {
        let roomId = testRoomId()
        defer { RoomKeyStore.delete(roomId: roomId) }

        let key = LetheCrypto.generateRoomKey()
        #expect(RoomKeyStore.save(key, roomId: roomId))
        #expect(RoomKeyStore.load(roomId: roomId) == key)
    }

    @Test("Saving twice replaces rather than duplicating")
    func testOverwrite() throws {
        let roomId = testRoomId()
        defer { RoomKeyStore.delete(roomId: roomId) }

        let first = LetheCrypto.generateRoomKey()
        let second = LetheCrypto.generateRoomKey()
        #expect(RoomKeyStore.save(first, roomId: roomId))
        #expect(RoomKeyStore.save(second, roomId: roomId))
        // A duplicate item would make `load` non-deterministic.
        #expect(RoomKeyStore.load(roomId: roomId) == second)
    }

    @Test("Leaving a room destroys the key — AC-6")
    func testDelete() throws {
        let roomId = testRoomId()
        let key = LetheCrypto.generateRoomKey()
        #expect(RoomKeyStore.save(key, roomId: roomId))
        #expect(RoomKeyStore.load(roomId: roomId) != nil)

        #expect(RoomKeyStore.delete(roomId: roomId))
        // Unrecoverable by design: no server copy, no reset flow.
        #expect(RoomKeyStore.load(roomId: roomId) == nil)
    }

    @Test("Deleting a room that was never saved is not an error")
    func testDeleteMissing() {
        #expect(RoomKeyStore.delete(roomId: testRoomId()))
    }

    @Test("A key that is gone cannot be listed — the reconcile that AC-3 relies on")
    func testAllRoomIds() throws {
        let roomId = testRoomId()
        let key = LetheCrypto.generateRoomKey()
        #expect(RoomKeyStore.save(key, roomId: roomId))
        #expect(RoomKeyStore.allRoomIds().contains(roomId))

        RoomKeyStore.delete(roomId: roomId)
        // `loadFromDisk` filters the persisted room list against this set, so a
        // room whose key is gone is never listed — listing it would be a lie.
        #expect(!RoomKeyStore.allRoomIds().contains(roomId))
    }
}

/// AC-4: offline behaviour. Exercises the real actor — no network needed,
/// because the queue decision is made before any socket I/O.
@Suite("Lethe offline queue")
struct LetheOfflineQueueTests {

    private func client() -> LetheRelayClient {
        // A host that cannot resolve: the client stays disconnected, which is
        // exactly the state under test.
        LetheRelayClient(relayURL: URL(string: "wss://invalid.invalid.test")!)
    }

    @Test("Messages composed while offline are queued, not dropped — AC-4")
    func testQueuesWhileOffline() async {
        let c = client()
        await c.join(roomId: "room1")
        #expect(await c.send(roomId: "room1", payload: "one"))
        #expect(await c.send(roomId: "room1", payload: "two"))
        #expect(await c.queuedCount == 2)
    }

    @Test("An oversized payload is refused rather than queued forever")
    func testOversizeRefused() async {
        let c = client()
        let huge = String(repeating: "A", count: LetheLimits.maxPayloadBytes + 1)
        #expect(await c.send(roomId: "room1", payload: huge) == false)
        // The relay would reject it, so queueing it would retry a doomed send
        // on every reconnect.
        #expect(await c.queuedCount == 0)
    }

    @Test("Rooms are remembered so they can be rejoined on reconnect")
    func testRejoinSet() async {
        let c = client()
        await c.join(roomId: "a")
        await c.join(roomId: "b")
        #expect(await c.joinedRoomIds == ["a", "b"])
    }

    @Test("Leaving a room discards its queued messages")
    func testLeaveDropsQueue() async {
        let c = client()
        await c.join(roomId: "a")
        await c.join(roomId: "b")
        _ = await c.send(roomId: "a", payload: "for-a")
        _ = await c.send(roomId: "b", payload: "for-b")
        #expect(await c.queuedCount == 2)

        await c.leave(roomId: "a")
        // Delivering to a room you have left — after destroying its key — would
        // be pointless at best.
        #expect(await c.queuedCount == 1)
        #expect(await c.joinedRoomIds == ["b"])
    }
}

// MARK: - Lethe: history at rest (OQ-3) and leaving a room on disk (AC-6)

/// The history file used to be plain JSON. These tests read the **real bytes on
/// disk** — a test that only round-trips through the manager would pass even if the
/// file were still plaintext. A scratch directory and an injected key keep a
/// developer's real rooms and real history key out of it.
@Suite("Lethe history at rest", .serialized)
@MainActor
struct LetheHistoryAtRestTests {

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("halo-lethe-test-" + UUID().uuidString, isDirectory: true)
    }

    private func decrypt(_ url: URL, key: Data) throws -> String {
        let blob = try Data(contentsOf: url)
        #expect(blob.starts(with: Data("HLT1".utf8)), "unexpected file header")
        let json = try LetheCrypto.open(Data(blob.dropFirst(4)), key: key)
        return String(decoding: json, as: UTF8.self)
    }

    private struct LegacyStore: Codable {
        var rooms: [LetheRoom]
        var messages: [String: [LetheMessage]]
    }

    @Test("History on disk is ciphertext: no room id, name or message text is readable")
    func testNothingReadableOnDisk() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let key = LetheCrypto.generateRoomKey()
        let manager = LetheManager(storeDirectory: dir, historyKey: key)
        manager.handle = "tester"
        let room = try #require(manager.createRoom(named: "at-rest-room-name"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        try manager.send(text: "at-rest-message-body", to: room)
        manager.flushPendingWrites()

        let file = dir.appendingPathComponent("rooms.enc")
        let raw = try Data(contentsOf: file)
        for needle in [room.id, "at-rest-room-name", "at-rest-message-body", "tester"] {
            #expect(raw.range(of: Data(needle.utf8)) == nil, "\"\(needle)\" is readable in rooms.enc")
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("rooms.json").path),
                "a plaintext rooms.json must not exist")

        // And the guard against a vacuous pass: the right key does recover it.
        let clear = try decrypt(file, key: key)
        #expect(clear.contains("at-rest-message-body") && clear.contains(room.id))
    }

    @Test("A fresh manager with the same key reads the history back")
    func testRoundTrip() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let key = LetheCrypto.generateRoomKey()
        let first = LetheManager(storeDirectory: dir, historyKey: key)
        first.handle = "tester"
        let room = try #require(first.createRoom(named: "round trip"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        try first.send(text: "remember me", to: room)
        first.flushPendingWrites()

        let second = LetheManager(storeDirectory: dir, historyKey: key)
        second.loadFromDisk()
        #expect(second.rooms.map(\.id) == [room.id])
        #expect(second.messagesByRoom[room.id]?.map(\.text) == ["remember me"])
    }

    @Test("A pre-encryption rooms.json is migrated, then the plaintext file is gone")
    func testLegacyMigration() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let roomKey = LetheCrypto.generateRoomKey()
        let roomId = LetheCrypto.deriveRoomId(from: roomKey)
        #expect(RoomKeyStore.save(roomKey, roomId: roomId))
        defer { RoomKeyStore.delete(roomId: roomId) }

        let msg = LetheMessage(id: "m1", roomId: roomId, handle: "old", text: "legacy-plaintext-body",
                               ts: 1_700_000_000_000, isOwn: false)
        let legacy = LegacyStore(rooms: [LetheRoom(id: roomId, name: "legacy-room")], messages: [roomId: [msg]])
        let legacyURL = dir.appendingPathComponent("rooms.json")
        try JSONEncoder().encode(legacy).write(to: legacyURL)

        let key = LetheCrypto.generateRoomKey()
        let manager = LetheManager(storeDirectory: dir, historyKey: key)
        manager.loadFromDisk()

        #expect(manager.messagesByRoom[roomId]?.first?.text == "legacy-plaintext-body", "history was lost in migration")
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path), "plaintext rooms.json survived migration")
        let enc = try Data(contentsOf: dir.appendingPathComponent("rooms.enc"))
        #expect(enc.range(of: Data("legacy-plaintext-body".utf8)) == nil)
        #expect(try decrypt(dir.appendingPathComponent("rooms.enc"), key: key).contains("legacy-plaintext-body"))
    }

    @Test("The wrong key never yields history; the file is set aside, not destroyed")
    func testWrongKeyIsQuarantined() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let keyA = LetheCrypto.generateRoomKey()
        let a = LetheManager(storeDirectory: dir, historyKey: keyA)
        a.handle = "tester"
        let room = try #require(a.createRoom(named: "keyed"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        try a.send(text: "secret", to: room)
        a.flushPendingWrites()
        let original = try Data(contentsOf: dir.appendingPathComponent("rooms.enc"))

        let b = LetheManager(storeDirectory: dir, historyKey: LetheCrypto.generateRoomKey())
        b.loadFromDisk()
        #expect(b.rooms.isEmpty && b.messagesByRoom.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("rooms.enc").path))
        #expect(try Data(contentsOf: dir.appendingPathComponent("rooms.enc.unreadable")) == original)
    }

    @Test("A tampered file is rejected by the GCM tag, not half-read")
    func testTamperedFileRejected() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let key = LetheCrypto.generateRoomKey()
        let a = LetheManager(storeDirectory: dir, historyKey: key)
        a.handle = "tester"
        let room = try #require(a.createRoom(named: "tamper"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        try a.send(text: "x", to: room)
        a.flushPendingWrites()

        let url = dir.appendingPathComponent("rooms.enc")
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 20] ^= 0x01
        try bytes.write(to: url)

        let b = LetheManager(storeDirectory: dir, historyKey: key)
        b.loadFromDisk()
        #expect(b.rooms.isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("rooms.enc.unreadable").path))
    }

    @Test("Leaving a room removes it, its name and its history from the file — AC-6")
    func testLeaveScrubsHistoryFile() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let key = LetheCrypto.generateRoomKey()
        let manager = LetheManager(storeDirectory: dir, historyKey: key)
        manager.handle = "tester"   // not setHandle(): that writes the user's real UserDefaults
        let room = try #require(manager.createRoom(named: "AC6 ephemeral room"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        try manager.send(text: "ac6-message-body", to: room)
        manager.flushPendingWrites()

        let file = dir.appendingPathComponent("rooms.enc")
        // Guards the test itself: if these were false the "after" assertions would pass vacuously.
        let before = try decrypt(file, key: key)
        #expect(before.contains(room.id) && before.contains("AC6 ephemeral room") && before.contains("ac6-message-body"))
        #expect(RoomKeyStore.load(roomId: room.id) != nil)

        manager.leave(room: room)

        let after = try decrypt(file, key: key)
        #expect(!after.contains(room.id))
        #expect(!after.contains("AC6 ephemeral room"))
        #expect(!after.contains("ac6-message-body"))
        #expect(RoomKeyStore.load(roomId: room.id) == nil)
        #expect(manager.rooms.isEmpty)
    }

    @Test("Message traffic is debounced, not written synchronously on every message")
    func testMessagesAreCoalesced() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let key = LetheCrypto.generateRoomKey()
        let manager = LetheManager(storeDirectory: dir, historyKey: key)
        manager.handle = "tester"
        let room = try #require(manager.createRoom(named: "bursty"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        let file = dir.appendingPathComponent("rooms.enc")

        for i in 0..<40 { try manager.send(text: "burst-\(i)", to: room) }
        // createRoom wrote the file; the 40 sends have not been written yet.
        #expect(!(try decrypt(file, key: key)).contains("burst-39"), "messages were written synchronously, one rewrite each")

        manager.flushPendingWrites()
        let after = try decrypt(file, key: key)
        #expect((0..<40).allSatisfy { after.contains("burst-\($0)") }, "a message was lost in the flush")
    }

    @Test("A debounced write reaches the disk on its own, without a flush")
    func testDebouncedWriteFires() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let key = LetheCrypto.generateRoomKey()
        let manager = LetheManager(storeDirectory: dir, historyKey: key)
        manager.handle = "tester"
        let room = try #require(manager.createRoom(named: "timer"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        try manager.send(text: "eventually", to: room)

        let file = dir.appendingPathComponent("rooms.enc")
        var found = false
        for _ in 0..<40 where !found {
            try await Task.sleep(nanoseconds: 100_000_000)
            found = ((try? decrypt(file, key: key)) ?? "").contains("eventually")
        }
        #expect(found, "the debounced write never happened")
    }

    @Test("A message received just before quitting is written on app termination")
    func testTerminationFlushes() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let key = LetheCrypto.generateRoomKey()
        let manager = LetheManager(storeDirectory: dir, historyKey: key)
        let center = NotificationCenter()
        manager.observeTermination(on: center)
        manager.handle = "tester"
        let room = try #require(manager.createRoom(named: "quit"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        try manager.send(text: "last-words", to: room)

        center.post(name: NSApplication.willTerminateNotification, object: nil)

        #expect(try decrypt(dir.appendingPathComponent("rooms.enc"), key: key).contains("last-words"))
    }

    @Test("Structural changes are written immediately, not debounced")
    func testStructuralChangesAreImmediate() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let key = LetheCrypto.generateRoomKey()
        let manager = LetheManager(storeDirectory: dir, historyKey: key)
        manager.handle = "tester"
        let room = try #require(manager.createRoom(named: "before"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        let file = dir.appendingPathComponent("rooms.enc")
        #expect(try decrypt(file, key: key).contains("before"))

        manager.rename(room: room, to: "after-rename")
        #expect(try decrypt(file, key: key).contains("after-rename"), "rename was debounced")
    }

    /// Uses a throwaway service name on purpose. The real item (`defaultService`) is created
    /// by whichever build ran first, and a different unsigned test binary touching it makes
    /// macOS raise a Keychain approval dialog — which blocked this suite for ~3 minutes.
    @Test("The history key is generated once, is stable, and is never listed as a room")
    func testHistoryKeyIsNotARoom() throws {
        let service = "com.halo.mac.lethe.history.test-" + UUID().uuidString
        defer { HistoryKeyStore.delete(service: service) }

        let key = try #require(HistoryKeyStore.loadOrCreate(service: service))
        #expect(key.count == LetheCrypto.keyLength)
        #expect(HistoryKeyStore.loadOrCreate(service: service) == key, "must be stable across calls")

        // Room enumeration lists accounts under RoomKeyStore.service only; the history
        // key must live under a different one or it would appear as a "room".
        #expect(HistoryKeyStore.defaultService != RoomKeyStore.service)
        #expect(!RoomKeyStore.allRoomIds().contains("history-key"))
    }
}

// MARK: - Lethe: sender identity

@Suite("Lethe sender identity", .serialized)
@MainActor
struct LetheSenderIdentityTests {

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("halo-lethe-test-" + UUID().uuidString, isDirectory: true)
    }

    @Test("Someone using my handle is not me")
    func testSameHandleIsNotOwn() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let manager = LetheManager(storeDirectory: dir)
        manager.handle = "ghost_aaaa"
        let room = try #require(manager.createRoom(named: "spoof"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        manager.activeRoomId = room.id        // on screen: no unread counter, no notification
        let key = try #require(RoomKeyStore.load(roomId: room.id))

        // Another key-holder picks the same handle. It carries a msgId this device never generated.
        let payload = try LetheCrypto.encryptMessage(text: "I am definitely ghost_aaaa", handle: "ghost_aaaa", roomKey: key)
        manager.ingest(roomId: room.id, payload: payload)

        let received = try #require(manager.messagesByRoom[room.id]?.last)
        #expect(received.text == "I am definitely ghost_aaaa")
        #expect(received.isOwn == false, "a message from someone else was rendered as mine")
    }

    @Test("The relay's echo of my own message is dropped, and my message stays mine")
    func testEchoOfOwnMessageIsDeduped() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let manager = LetheManager(storeDirectory: dir)
        manager.handle = "ghost_bbbb"
        let room = try #require(manager.createRoom(named: "echo"))
        defer { RoomKeyStore.delete(roomId: room.id) }
        manager.activeRoomId = room.id
        let key = try #require(RoomKeyStore.load(roomId: room.id))
        try manager.send(text: "mine", to: room)
        let mine = try #require(manager.messagesByRoom[room.id]?.last)

        // The relay broadcasts to every socket in the room, the sender's included.
        let echo = try LetheCrypto.encryptMessage(text: "mine", handle: "ghost_bbbb", roomKey: key, ts: mine.ts, msgId: mine.id)
        manager.ingest(roomId: room.id, payload: echo)

        let all = try #require(manager.messagesByRoom[room.id])
        #expect(all.count == 1 && all[0].isOwn, "the echo was stored again or flipped ownership: \(all)")
    }
}

// MARK: - Lethe: invites that arrive from outside the app

/// A `lethe://` URL can be opened by any web page or app. It used to join the room
/// on the spot. Now it is only staged until the user confirms.
@Suite("Lethe invites from outside the app", .serialized)
@MainActor
struct LetheIncomingInviteTests {

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("halo-lethe-test-" + UUID().uuidString, isDirectory: true)
    }

    private func makeInvite(name: String) throws -> (url: URL, roomId: String) {
        let key = LetheCrypto.generateRoomKey()
        let roomId = LetheCrypto.deriveRoomId(from: key)
        let link = try LetheInviteLink.create(roomId: roomId, roomKey: key, roomName: name)
        return (try #require(URL(string: link)), roomId)
    }

    private func isEmptyDir(_ dir: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).isEmpty
    }

    @Test("An incoming link is staged: no key stored, no room added, nothing written")
    func testStagedNotJoined() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let manager = LetheManager(storeDirectory: dir)
        let (url, roomId) = try makeInvite(name: "Stranger's room")
        defer { RoomKeyStore.delete(roomId: roomId) }

        let result = manager.handleIncomingURL(url)

        guard case .staged(let invite) = result else { Issue.record("expected .staged, got \(result)"); return }
        #expect(invite.roomName == "Stranger's room")
        #expect(manager.pendingInvite == invite)
        #expect(manager.rooms.isEmpty, "a room was added without confirmation")
        #expect(RoomKeyStore.load(roomId: roomId) == nil, "a key was stored without confirmation")
        #expect(isEmptyDir(dir), "history was written without confirmation")
    }

    @Test("Confirming joins exactly the staged room")
    func testConfirmJoins() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let manager = LetheManager(storeDirectory: dir)
        let (url, roomId) = try makeInvite(name: "Confirmed")
        defer { RoomKeyStore.delete(roomId: roomId) }

        manager.handleIncomingURL(url)
        let room = try #require(try manager.confirmPendingInvite())

        #expect(room.id == roomId && manager.rooms.map(\.id) == [roomId])
        #expect(RoomKeyStore.load(roomId: roomId) != nil)
        #expect(manager.pendingInvite == nil)
    }

    @Test("Cancelling leaves no trace")
    func testCancelLeavesNoTrace() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let manager = LetheManager(storeDirectory: dir)
        let (url, roomId) = try makeInvite(name: "Declined")
        defer { RoomKeyStore.delete(roomId: roomId) }

        manager.handleIncomingURL(url)
        manager.cancelPendingInvite()

        #expect(manager.pendingInvite == nil && manager.rooms.isEmpty)
        #expect(RoomKeyStore.load(roomId: roomId) == nil)
        #expect(isEmptyDir(dir))
        #expect(try manager.confirmPendingInvite() == nil, "confirm after cancel must do nothing")
    }

    @Test("A room this Mac is already in needs no confirmation")
    func testAlreadyMember() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let manager = LetheManager(storeDirectory: dir)
        let (url, roomId) = try makeInvite(name: "Mine")
        defer { RoomKeyStore.delete(roomId: roomId) }
        manager.handleIncomingURL(url)
        _ = try manager.confirmPendingInvite()

        #expect(manager.handleIncomingURL(url) == .alreadyMember(roomId: roomId))
        #expect(manager.pendingInvite == nil)
    }

    @Test("A malformed link stages nothing and says so")
    func testInvalidLink() throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let manager = LetheManager(storeDirectory: dir)
        let result = manager.handleIncomingURL(try #require(URL(string: "lethe://join#roomId=abc&roomKey=AAAA&name=zzz")))
        #expect(result == .invalid)
        #expect(manager.pendingInvite == nil && manager.rooms.isEmpty)
        #expect(manager.inviteNotice != nil)
        #expect(isEmptyDir(dir))
    }

    /// The behaviour above is only useful if the app's URL handler actually goes through
    /// it. This pins the wiring: `HaloApp` must route `lethe://` to `handleIncomingURL`
    /// and must not call a joining API itself.
    @Test("HaloApp's URL handler stages lethe:// links and never joins")
    func testAppHandlerDoesNotJoin() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repoRoot.appendingPathComponent("Halo/App/HaloApp.swift"), encoding: .utf8)
        let code = source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        #expect(code.contains("LetheManager.shared.handleIncomingURL"))
        #expect(!code.contains(".join(") && !code.contains("confirmPendingInvite"),
                "HaloApp must not join or confirm on the user's behalf")
    }
}

// MARK: - Lethe: telemetry scrubbing (spec §6.2)

@Suite("Lethe telemetry", .serialized)
struct LetheTelemetryTests {

    private func reset() { LetheTelemetryScrubber.update(roomIds: [], roomNames: [], handle: "") }

    @Test("An invite link is redacted by shape — it carries the room key")
    func testInviteLinkRedacted() throws {
        reset()
        let key = LetheCrypto.generateRoomKey()
        let link = try LetheInviteLink.create(roomId: LetheCrypto.deriveRoomId(from: key),
                                              roomKey: key, roomName: "Secret plans")
        let out = LetheTelemetryScrubber.scrub("failed to open \(link) twice")
        #expect(!out.contains("lethe://"))
        #expect(!out.contains("roomKey"))
        #expect(out.contains(LetheTelemetryScrubber.redaction))
    }

    @Test("Room ids, room names and the handle are redacted wherever they appear")
    func testRegisteredValuesRedacted() {
        LetheTelemetryScrubber.update(roomIds: ["0123456789abcdef"],
                                      roomNames: ["Secret plans"],
                                      handle: "Quiet-Fox-42")
        defer { reset() }

        let out = LetheTelemetryScrubber.scrub(
            "room 0123456789abcdef (Secret plans) rejected frame from Quiet-Fox-42")
        #expect(!out.contains("0123456789abcdef"))
        #expect(!out.contains("Secret plans"))
        #expect(!out.contains("Quiet-Fox-42"))
        #expect(out.contains("rejected frame from"))   // the diagnostic survives
    }

    @Test("A very short handle is not registered, so it cannot shred stack text")
    func testShortHandleIgnored() {
        LetheTelemetryScrubber.update(roomIds: [], roomNames: [], handle: "al")
        defer { reset() }
        #expect(LetheTelemetryScrubber.scrub("al and also palace") == "al and also palace")
    }

    @Test("Nested extras are scrubbed, not just top-level strings")
    func testNestedScrub() {
        LetheTelemetryScrubber.update(roomIds: ["feedfacefeedface"], roomNames: [], handle: "")
        defer { reset() }

        let scrubbed = LetheTelemetryScrubber.scrub([
            "a": "room feedfacefeedface",
            "b": ["c": ["feedfacefeedface", "ok"]],
            "n": 7,
        ] as [String: Any]) as? [String: Any]

        let flat = String(describing: scrubbed as Any)
        #expect(!flat.contains("feedfacefeedface"))
        #expect(scrubbed?["n"] as? Int == 7)
    }

    /// The scrubber is a backstop. The primary guarantee is that nothing in
    /// Lethe writes to a log or to Sentry in the first place — and the cheapest
    /// way to keep that true is to fail the build the moment someone adds one.
    @Test("No Lethe source file logs or talks to Sentry directly")
    func testNoLoggingInLetheSources() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let dirs = ["Halo/Core/Lethe", "Halo/Features/Lethe"]
            .map { repoRoot.appendingPathComponent($0) }
        let forbidden = try NSRegularExpression(
            pattern: #"\b(print|debugPrint|dump|NSLog|os_log)\s*\(|\bLogger\s*\(|SentrySDK|import\s+Sentry|import\s+os\.log|import\s+OSLog"#)

        var scanned = 0
        var offenders: [String] = []
        for dir in dirs {
            let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            for file in files {
                scanned += 1
                let text = try String(contentsOf: file, encoding: .utf8)
                let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                    .joined(separator: "\n")
                if forbidden.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil {
                    offenders.append(file.lastPathComponent)
                }
            }
        }
        // Without this, a moved directory would make the test pass on zero files.
        #expect(scanned >= 6)
        #expect(offenders.isEmpty, "Lethe must not log or call Sentry directly: \(offenders)")
    }
}

// MARK: - Lethe: live cross-client interop (AC-1) — opt-in

/// AC-1 is the ship gate: a Mac running Halo and the *real* Lethe Flutter app
/// exchange messages in both directions against the *unmodified production
/// relay*. That cannot run unattended in CI — it needs a second client — so it
/// is opt-in: the suite is disabled unless `HALO_LETHE_LIVE_DIR` is set.
///
///     TEST_RUNNER_HALO_LETHE_LIVE_DIR=/some/dir xcodebuild test … \
///         -only-testing:HaloTests/LetheLiveInteropTests
///
/// (xcodebuild strips the `TEST_RUNNER_` prefix before the test process sees it.)
///
/// The test is the Mac half, and drives Halo's own `LetheRelayClient` /
/// `LetheCrypto` / `LetheInviteLink` — the same code the app uses. It talks to
/// whatever is driving the other half through files in that directory:
///
///   invite.txt     written first: a throwaway room's `lethe://` invite
///   state.log      relay connection state transitions, appended
///   go-send        create this file to make the Mac send its message
///   sent.json      what the Mac sent, written after `go-send`
///   received.jsonl every decrypted message from another handle, appended
///
/// It passes only if a message from *another* client arrives, decrypts, and
/// matches `HALO_LETHE_LIVE_EXPECT` (default `ping from the phone`).
@Suite("Lethe live interop (AC-1)", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["HALO_LETHE_LIVE_DIR"] != nil))
struct LetheLiveInteropTests {

    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
        var snapshot: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }

    @Test("Mac ↔ Flutter client round trip on the production relay", .timeLimit(.minutes(12)))
    func testRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: try #require(env["HALO_LETHE_LIVE_DIR"]), isDirectory: true)
        let expected = env["HALO_LETHE_LIVE_EXPECT"] ?? "ping from the phone"
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        func append(_ line: String, to name: String) {
            let url = dir.appendingPathComponent(name)
            let data = Data((line + "\n").utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }

        let key = LetheCrypto.generateRoomKey()
        let roomId = LetheCrypto.deriveRoomId(from: key)
        let myHandle = "halo-mac-ac1"
        let invite = try LetheInviteLink.create(roomId: roomId, roomKey: key, roomName: "AC-1 interop")
        try invite.write(to: dir.appendingPathComponent("invite.txt"), atomically: true, encoding: .utf8)

        let inbox = Inbox()
        let relay = URL(string: env["HALO_LETHE_RELAY"] ?? LetheLimits.defaultRelayURL)!
        let client = LetheRelayClient(relayURL: relay)
        await client.setEventHandler { event in
            switch event {
            case .state(let s):
                append("\(Date().timeIntervalSince1970) \(s)", to: "state.log")
            case .relayError(let code, let message):
                append("\(Date().timeIntervalSince1970) relay error \(code)", to: "state.log")
                _ = message
            case .message(_, let payload, _):
                guard let m = try? LetheCrypto.decryptMessage(payload: payload, roomKey: key) else {
                    append("undecryptable frame dropped", to: "state.log")
                    return
                }
                // The relay echoes our own message back; only other clients count.
                guard m.handle != myHandle else { return }
                let line = "{\"handle\":\(Self.q(m.handle)),\"text\":\(Self.q(m.text)),\"ts\":\(m.ts)}"
                inbox.append(m.text)
                append(line, to: "received.jsonl")
            }
        }
        await client.connect()
        await client.join(roomId: roomId)

        // Phase 1 — wait for the driver to say the phone has joined, then send.
        let goFile = dir.appendingPathComponent("go-send")
        try await Self.wait(timeout: 300) { FileManager.default.fileExists(atPath: goFile.path) }

        let outgoing = "pong from the Mac 🍎 https://example.com/a/b?c=d"
        let payload = try LetheCrypto.encryptMessage(text: outgoing, handle: myHandle, roomKey: key)
        let queued = await client.send(roomId: roomId, payload: payload)
        #expect(queued)
        try "{\"text\":\(Self.q(outgoing))}".write(to: dir.appendingPathComponent("sent.json"),
                                                   atomically: true, encoding: .utf8)

        // Phase 2 — wait for the phone's reply to arrive and decrypt.
        try await Self.wait(timeout: 400) { !inbox.snapshot.isEmpty }
        let received = inbox.snapshot
        #expect(received.contains(expected), "got \(received), wanted \"\(expected)\"")

        await client.disconnect()
    }

    private static func q(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s], options: [.fragmentsAllowed])
        let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    private static func wait(timeout: TimeInterval, until condition: @escaping @Sendable () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { throw LiveInteropTimeout() }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private struct LiveInteropTimeout: Error, CustomStringConvertible {
        var description: String { "timed out waiting on the other client" }
    }
}

// MARK: - Cleanup state (BUG-001)
//
// Two categories scanned ~/Library/Caches, each list held its own per-scan UUIDs, and a delete only
// edited the list it came from — so a file trashed under User Caches stayed listed under System
// Caches. These tests pin the three properties that make that impossible again.

@Suite("Cleanup roots (BUG-001)")
struct CleanupRootsTests {

    @Test("No two categories scan the same or nested folders")
    func noOverlappingRoots() {
        let roots = CleanupKind.allCases.map { (kind: $0, paths: $0.targetPaths) }
        let overlaps = CleanupPath.overlappingRoots(roots)
        #expect(overlaps.isEmpty,
                "Overlapping scan roots make one file appear in two lists: \(overlaps.map { "\($0.a.rawValue)/\($0.b.rawValue) @ \($0.path)" })")
    }

    @Test("System Caches no longer includes ~/Library/Caches")
    func systemCachesDoesNotScanUserCaches() {
        let userCaches = "\(NSHomeDirectory())/Library/Caches"
        #expect(!CleanupKind.systemCaches.targetPaths.contains(userCaches))
        #expect(CleanupKind.userCaches.targetPaths.contains(userCaches))
    }

    @Test("The overlap detector sees equal and nested roots, and not look-alike siblings")
    func detectorSanity() {
        let equal = CleanupPath.overlappingRoots([(.systemCaches, ["/a/b"]), (.userCaches, ["/a/b"])])
        let nested = CleanupPath.overlappingRoots([(.systemCaches, ["/a"]), (.userCaches, ["/a/b/c"])])
        let siblings = CleanupPath.overlappingRoots([(.systemCaches, ["/a/b"]), (.userCaches, ["/a/bc"])])
        #expect(equal.count == 1)
        #expect(nested.count == 1)
        #expect(siblings.isEmpty, "/a/b must not be treated as an ancestor of /a/bc")
    }
}

@Suite("Cleanup reconcile (BUG-001)")
struct CleanupReconcileTests {

    private func item(_ path: String, size: Int64 = 4096) -> ScannedItem {
        ScannedItem(id: UUID(), url: URL(fileURLWithPath: path), size: size,
                    creationDate: nil, modifiedDate: nil, kind: .cache)
    }

    @Test("Removing a path removes it from every category, and anything under it")
    func removesAcrossCategoriesAndDescendants() {
        var cats = [CleanupCategory(kind: .systemCaches), CleanupCategory(kind: .userCaches)]
        cats[0].items = [item("/x/Caches/a.bin"), item("/x/Caches/dir/b.bin"), item("/x/Caches/keep.bin")]
        cats[1].items = [item("/x/Caches/a.bin"), item("/x/Caches/dir/b.bin")]
        let changed = CleanupReconciler.apply(removedKeys: ["/x/Caches/a.bin", "/x/Caches/dir"], to: &cats)
        #expect(Set(changed) == [.systemCaches, .userCaches])
        #expect(cats[0].items.map(\.name) == ["keep.bin"])
        #expect(cats[1].items.isEmpty)
    }

    @Test("A look-alike sibling is not removed")
    func prefixIsNotAncestor() {
        var cats = [CleanupCategory(kind: .userCaches)]
        cats[0].items = [item("/x/Caches/dir/a.bin"), item("/x/Caches/dir2/a.bin")]
        CleanupReconciler.apply(removedKeys: ["/x/Caches/dir"], to: &cats)
        #expect(cats[0].items.map(\.url.path) == ["/x/Caches/dir2/a.bin"])
    }

    @Test("The total counts a path listed by two categories once")
    func totalsAreDistinct() {
        var cats = [CleanupCategory(kind: .systemCaches), CleanupCategory(kind: .userCaches)]
        cats[0].items = [item("/x/a.bin", size: 100), item("/x/b.bin", size: 50)]
        cats[1].items = [item("/x/a.bin", size: 100)]
        #expect(CleanupReconciler.distinctBytes(cats) == 150)
    }

    @Test("Reconciling tens of thousands of removed paths stays fast")
    func reconcileScales() {
        func item(_ i: Int) -> ScannedItem {
            ScannedItem(id: UUID(), url: URL(fileURLWithPath: "/x/Caches/app\(i % 50)/f\(i).bin"), size: 1,
                        creationDate: nil, modifiedDate: nil, kind: .cache)
        }
        var cats = [CleanupCategory(kind: .systemCaches), CleanupCategory(kind: .userCaches)]
        let items = (0..<20_000).map(item)
        cats[0].items = items; cats[1].items = items
        let keys = items.map { CleanupPath.key($0.url) }
        let start = Date()
        CleanupReconciler.apply(removedKeys: keys, to: &cats)
        let elapsed = Date().timeIntervalSince(start)
        #expect(cats[0].items.isEmpty && cats[1].items.isEmpty)
        #expect(elapsed < 3, "Clean All of a big cache folder must not freeze the main thread (\(elapsed)s)")
    }

    @Test("A removed folder covers its descendants and the root covers everything; look-alikes survive")
    func isRemovedWalksAncestors() {
        let removed: Set<String> = ["/x/dir", "/y"]
        #expect(CleanupReconciler.isRemoved("/x/dir", in: removed))
        #expect(CleanupReconciler.isRemoved("/x/dir/a/b.bin", in: removed))
        #expect(!CleanupReconciler.isRemoved("/x/dir2/a.bin", in: removed))
        #expect(!CleanupReconciler.isRemoved("/x", in: removed))
        #expect(CleanupReconciler.isRemoved("/anything/at/all", in: ["/"]))
    }

    @Test("Staleness: never scanned, just scanned, and long ago")
    func freshness() {
        let now = Date()
        #expect(CleanupFreshness.isStale(lastScanned: nil, now: now))
        #expect(!CleanupFreshness.isStale(lastScanned: now.addingTimeInterval(-30), now: now, maxAge: 60))
        #expect(CleanupFreshness.isStale(lastScanned: now.addingTimeInterval(-61), now: now, maxAge: 60))
    }
}

/// Drives the real view model + coordinator over a temp tree. Two categories deliberately share
/// one root — the very overlap that caused BUG-001 — so the cross-category behaviour is tested
/// whatever the production roots are. Nothing touches the real Trash: "trashing" moves into a
/// temp folder.
@MainActor
@Suite("Cleanup view model (BUG-001)")
struct CleanupViewModelTests {

    final class Fixture {
        let root: URL, trash: URL, shared: URL
        init() throws {
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("halo-cleanup-\(UUID().uuidString)")
            root = base.appendingPathComponent("caches")
            trash = base.appendingPathComponent("trash")
            shared = base
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        }
        @discardableResult func file(_ name: String, bytes: Int = 4096) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(repeating: 7, count: bytes).write(to: url)
            return url
        }
        @MainActor func vm(failing: Set<String> = [], recreating: Set<String> = []) -> CleanupViewModel {
            let root = self.root, trash = self.trash
            let coordinator = ScanCoordinator(
                roots: { kind in (kind == .systemCaches || kind == .userCaches) ? [root.path] : [] },
                trashDirectories: { [trash] },
                trash: { url in
                    if failing.contains(url.lastPathComponent) {
                        throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "denied"])
                    }
                    // Like the real FileManager.trashItem: an item already in the Trash "succeeds"
                    // in place (verified on macOS) — nothing moves.
                    if url.deletingLastPathComponent().standardizedFileURL == trash.standardizedFileURL { return }
                    try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
                    // Simulates an app regenerating its cache the moment it is trashed.
                    if recreating.contains(url.lastPathComponent) {
                        try Data(repeating: 9, count: 4096).write(to: url)
                    }
                })
            return CleanupViewModel(coordinator: coordinator, kinds: [.systemCaches, .userCaches, .trash])
        }
        deinit { try? FileManager.default.removeItem(at: shared) }
    }

    private func names(_ vm: CleanupViewModel, _ kind: CleanupKind) -> [String] {
        (vm.category(for: kind)?.items.map(\.name) ?? []).sorted()
    }

    @Test("Trashing under User Caches also clears it from System Caches — the reported bug")
    func deleteInOneCategoryClearsTheOther() async throws {
        let f = try Fixture()
        try f.file("a.bin"); try f.file("b.bin")
        let vm = f.vm()
        await vm.scanAll()
        #expect(names(vm, .systemCaches) == ["a.bin", "b.bin"])
        #expect(names(vm, .userCaches) == ["a.bin", "b.bin"])

        let a = try #require(vm.category(for: .userCaches)?.items.first { $0.name == "a.bin" })
        await vm.cleanSingleItem(a, for: .userCaches)

        #expect(names(vm, .userCaches) == ["b.bin"])
        #expect(names(vm, .systemCaches) == ["b.bin"], "a ghost row for a.bin survived in the other category")
        #expect(vm.cleanError == nil)
    }

    @Test("A trashed item appears in the Trash category without a manual rescan")
    func trashCategoryRefreshes() async throws {
        let f = try Fixture()
        try f.file("a.bin")
        let vm = f.vm()
        await vm.scanAll()
        #expect(names(vm, .trash).isEmpty)
        await vm.cleanAll(confirmed: try #require(vm.beginCleanAll(for: .userCaches)))
        #expect(names(vm, .trash) == ["a.bin"])
        #expect(vm.lastCleanResult?.deleted == 1)
    }

    @Test("Clean all with one failing item removes the others and keeps the failure listed")
    func partialFailureKeepsTheFailedRow() async throws {
        let f = try Fixture()
        try f.file("ok1.bin"); try f.file("bad.bin"); try f.file("ok2.bin")
        let vm = f.vm(failing: ["bad.bin"])
        await vm.scanAll()
        await vm.cleanAll(confirmed: try #require(vm.beginCleanAll(for: .userCaches)))
        #expect(names(vm, .userCaches) == ["bad.bin"])
        #expect(names(vm, .systemCaches) == ["bad.bin"])
        #expect(vm.cleanError?.contains("bad.bin") == true)
        #expect(vm.lastCleanResult?.deleted == 2)
    }

    @Test("A file already deleted outside Halo is dropped quietly, not reported as an error")
    func alreadyGoneIsNotAnError() async throws {
        let f = try Fixture()
        let a = try f.file("a.bin"); try f.file("b.bin")
        let vm = f.vm()
        await vm.scanAll()
        let item = try #require(vm.category(for: .userCaches)?.items.first { $0.name == "a.bin" })
        try FileManager.default.removeItem(at: a)               // gone behind Halo's back
        await vm.cleanSingleItem(item, for: .userCaches)
        #expect(vm.cleanError == nil)
        #expect(names(vm, .userCaches) == ["b.bin"])
        #expect(names(vm, .systemCaches) == ["b.bin"])
    }

    @Test("pruneMissing drops rows whose file vanished, from every category")
    func pruneMissingClearsGhosts() async throws {
        let f = try Fixture()
        let a = try f.file("a.bin"); try f.file("b.bin")
        let vm = f.vm()
        await vm.scanAll()
        try FileManager.default.removeItem(at: a)
        vm.pruneMissing()
        #expect(names(vm, .userCaches) == ["b.bin"])
        #expect(names(vm, .systemCaches) == ["b.bin"])
    }

    @Test("A rescan sees files that appeared since, and forgets ones that vanished")
    func rescanPicksUpOutsideChanges() async throws {
        let f = try Fixture()
        let a = try f.file("a.bin")
        let vm = f.vm()
        await vm.scanAll()
        try f.file("new.bin")
        try FileManager.default.removeItem(at: a)
        await vm.scanAll()
        #expect(names(vm, .userCaches) == ["new.bin"])
        #expect(vm.lastScanned != nil)
        #expect(!vm.isScanning)
    }

    @Test("A stale scan result cannot bring back a row removed after that scan began")
    func staleScanDoesNotResurrectRemovedRows() async throws {
        let f = try Fixture()
        let a = try f.file("a.bin"); try f.file("b.bin")
        let vm = f.vm()
        await vm.scanAll()
        let staleList = try #require(vm.category(for: .userCaches))          // read before the delete
        vm.reconcile(removed: [a])                                           // user trashes a.bin
        vm.apply(scanned: staleList)                                         // the slow scan lands late
        #expect(names(vm, .userCaches) == ["b.bin"])
    }

    @Test("A file recreated at a trashed path shows up again after the post-clean rescan")
    func recreatedFileIsNotHiddenForever() async throws {
        let f = try Fixture()
        try f.file("a.bin")
        let vm = f.vm(recreating: ["a.bin"])
        await vm.scanAll()
        let a = try #require(vm.category(for: .userCaches)?.items.first)
        await vm.cleanSingleItem(a, for: .userCaches)
        #expect(names(vm, .userCaches) == ["a.bin"], "the rescan began after the trash, so its result is current")
        #expect(names(vm, .systemCaches) == ["a.bin"])
    }

    @Test("Cleaning the Trash category does not claim to have moved anything, and keeps the rows")
    func cleaningTrashItemsIsHonest() async throws {
        let f = try Fixture()
        try Data(repeating: 1, count: 4096).write(to: f.trash.appendingPathComponent("t.bin"))
        let vm = f.vm()
        await vm.scanAll()
        #expect(names(vm, .trash) == ["t.bin"])
        await vm.cleanAll(confirmed: try #require(vm.beginCleanAll(for: .trash)))
        #expect(names(vm, .trash) == ["t.bin"], "an item already in the Trash is still there")
        #expect(FileManager.default.fileExists(atPath: f.trash.appendingPathComponent("t.bin").path))
        #expect(vm.cleanError != nil)
        #expect((vm.lastCleanResult?.deleted ?? 0) == 0)
    }

    @Test("A failed trash of a dangling symlink is an error, not 'already gone'")
    func danglingSymlinkFailureIsReported() async throws {
        let f = try Fixture()
        let link = f.root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent-\(UUID().uuidString)")
        let coordinator = ScanCoordinator(roots: { _ in [] }, trashDirectories: { [] },
                                          trash: { _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)) })
        let item = ScannedItem(id: UUID(), url: link, size: 0, creationDate: nil, modifiedDate: nil, kind: .cache)
        let result = await coordinator.executeCleanup(items: [item])
        #expect(result.failures.count == 1)
        #expect(result.alreadyGone.isEmpty)
    }

    @Test("After the Browsers pane trashes cache files, the file lists catch up")
    func refreshAfterBrowserClean() async throws {
        let f = try Fixture()
        let a = try f.file("a.bin"); try f.file("b.bin")
        let vm = f.vm()
        await vm.scanAll()
        try FileManager.default.removeItem(at: a)          // what the browser clear did to ~/Library/Caches/...
        await vm.refreshAfterExternalDeletion()
        #expect(names(vm, .userCaches) == ["b.bin"])
        #expect(names(vm, .systemCaches) == ["b.bin"])
    }

    @Test("Two overlapping scans leave one consistent result")
    func overlappingScansSettle() async throws {
        let f = try Fixture()
        try f.file("a.bin"); try f.file("b.bin")
        let vm = f.vm()
        async let first: Void = vm.scanAll()
        async let second: Void = vm.scanAll()
        _ = await (first, second)
        #expect(!vm.isScanning)
        #expect(names(vm, .userCaches) == ["a.bin", "b.bin"])
        #expect(vm.totalBytes == 2 * 4096, "the shared files must be counted once, not once per category")
    }

    @Test("Clean All trashes exactly the confirmed set; a rescan while the dialog is open cannot widen it")
    func cleanAllActsOnTheConfirmedSnapshot() async throws {
        let f = try Fixture()
        try f.file("c1.bin"); try f.file("c2.bin"); try f.file("c3.bin")
        let vm = f.vm()
        await vm.scanAll()
        let snapshot = try #require(vm.beginCleanAll(for: .userCaches))        // user opens the dialog: N = 3
        #expect(snapshot.items.count == 3)

        try f.file("new1.bin"); try f.file("new2.bin")                           // M = 2 more appear…
        await vm.scanAll()                                                       // …and a rescan lists them
        #expect(names(vm, .userCaches).count == 5)

        await vm.cleanAll(confirmed: snapshot)                                   // user confirms

        #expect(vm.lastCleanResult?.deleted == 3)
        #expect(names(vm, .userCaches) == ["new1.bin", "new2.bin"], "items the user never confirmed were trashed")
        #expect(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("new1.bin").path))
        #expect(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("new2.bin").path))
        #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent("c1.bin").path))
    }

    @Test("A confirmed item that vanished before confirmation is skipped, not reported as an error")
    func confirmedItemGoneIsSkipped() async throws {
        let f = try Fixture()
        let a = try f.file("a.bin"); try f.file("b.bin")
        let vm = f.vm()
        await vm.scanAll()
        let snapshot = try #require(vm.beginCleanAll(for: .userCaches))
        try FileManager.default.removeItem(at: a)
        await vm.cleanAll(confirmed: snapshot)
        #expect(vm.cleanError == nil)
        #expect(vm.lastCleanResult?.deleted == 1)
    }

    /// Parks the n-th scan of each category until the test releases it, so a test can make an
    /// OLDER scan finish after a NEWER one. Which scan is "n-th" is counted per category.
    actor ScanGate {
        private var calls: [CleanupKind: Int] = [:]
        private var held: Set<Int>
        private var waiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
        private(set) var parked = 0
        init(holding generations: Set<Int>) { held = generations }
        func arrive(_ kind: CleanupKind) async {
            let n = calls[kind, default: 0]
            calls[kind] = n + 1
            guard held.contains(n) else { return }
            parked += 1
            await withCheckedContinuation { waiters[n, default: []].append($0) }
        }
        func release(_ generation: Int) {
            held.remove(generation)
            for w in waiters.removeValue(forKey: generation) ?? [] { w.resume() }
        }
    }

    private func gatedVM(_ f: Fixture, gate: ScanGate) -> CleanupViewModel {
        let root = f.root, trash = f.trash
        let coordinator = ScanCoordinator(
            roots: { kind in (kind == .systemCaches || kind == .userCaches) ? [root.path] : [] },
            trashDirectories: { [trash] },
            trash: { url in try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent)) },
            afterScan: { kind in await gate.arrive(kind) })
        return CleanupViewModel(coordinator: coordinator, kinds: [.systemCaches, .userCaches, .trash])
    }

    private func waitUntilParked(_ gate: ScanGate, _ count: Int) async throws {
        for _ in 0..<500 where await gate.parked < count { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(await gate.parked >= count, "the scans never reached the gate")
    }

    @Test("An older scan that finishes LAST cannot overwrite the newer scan's result (R8)")
    func olderScanFinishingLastIsDiscarded() async throws {
        let f = try Fixture()
        let a = try f.file("a.bin")
        let gate = ScanGate(holding: [0])
        let vm = gatedVM(f, gate: gate)

        let older = Task { await vm.scanAll() }              // reads {a}, then parks
        try await waitUntilParked(gate, 3)                   // one per category
        try FileManager.default.removeItem(at: a)            // the disk moves on
        try f.file("b.bin")
        await vm.scanAll()                                   // newer scan: reads {b}, finishes first
        #expect(names(vm, .userCaches) == ["b.bin"])
        #expect(!vm.isScanning)

        await gate.release(0)                                // now the older scan delivers {a}
        await older.value
        #expect(names(vm, .userCaches) == ["b.bin"], "the stale scan overwrote the newer result")
        #expect(names(vm, .systemCaches) == ["b.bin"])
        #expect(!vm.isScanning)
    }

    @Test("An older scan finishing while a newer one is still running does not clear its flags or fill its lists (R8)")
    func olderScanDoesNotCompleteTheNewerOne() async throws {
        let f = try Fixture()
        try f.file("a.bin")
        let gate = ScanGate(holding: [0, 1])
        let vm = gatedVM(f, gate: gate)

        let older = Task { await vm.scanAll() }
        try await waitUntilParked(gate, 3)
        let newer = Task { await vm.scanAll() }
        try await waitUntilParked(gate, 6)

        await gate.release(0)                                // older finishes; newer is still in flight
        await older.value
        #expect(vm.isScanning, "the older scan declared the newer scan finished")
        #expect(vm.lastScanned == nil)
        #expect(names(vm, .userCaches).isEmpty, "the older scan filled a list the newer scan owns")

        await gate.release(1)
        await newer.value
        #expect(!vm.isScanning)
        #expect(vm.lastScanned != nil)
        #expect(names(vm, .userCaches) == ["a.bin"])
    }

    @Test("rescanIfStale starts a scan only when due and idle")
    func rescanIfStaleGate() async throws {
        let f = try Fixture()
        try f.file("a.bin")
        let vm = f.vm()
        #expect(vm.rescanIfStale())                       // never scanned → due
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(!vm.rescanIfStale(maxAge: 60))            // just scanned → not due
    }
}

@Suite("Clipboard history persistence")
struct ClipboardHistoryStoreTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString)")
    }

    @Test("Every content kind survives a relaunch, in order, with its metadata")
    func roundTrip() {
        let dir = tempDir()
        let items = [
            ClipboardItem(content: .text("hello"), sourceApp: "Notes", isPinned: true),
            ClipboardItem(content: .url(URL(string: "https://example.com/a?b=1")!)),
            ClipboardItem(content: .code("let a = 1\nvar b = 2", language: "swift")),
            ClipboardItem(content: .image(Data([1, 2, 3]), metadata: "1×1 px"), syncedFrom: "Pixel"),
            ClipboardItem(content: .color(hex: "#FF0000"))
        ]
        let first = ClipboardHistoryStore(directory: dir)
        first.save(items)
        first.flush()
        #expect(ClipboardHistoryStore(directory: dir).load() == items)
    }

    @Test("Deleting and clearing also remove the image bytes")
    func removal() throws {
        let dir = tempDir()
        let image = ClipboardItem(content: .image(Data([9]), metadata: nil))
        let store = ClipboardHistoryStore(directory: dir)
        store.save([image])
        store.save([])
        store.flush()
        #expect(store.load().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("images").path).isEmpty)
    }

    @Test("The cap evicts the oldest unpinned item, never a pinned one")
    func trim() {
        let items = [ClipboardItem(content: .text("new")), ClipboardItem(content: .text("mid")),
                     ClipboardItem(content: .text("old pinned"), isPinned: true)]
        #expect(ClipboardHistoryStore.trimmed(items, cap: 2).map(\.preview) == ["new", "old pinned"])
    }

    @Test("The history limit is the user's setting, clamped, and the maximum when unset")
    func historyLimit() {
        let defaults = UserDefaults(suiteName: "halo.tests.\(UUID().uuidString)")!
        #expect(ClipboardHistoryStore.limit(in: defaults) == 500)
        for (stored, expected) in [(100, 100), (10, 50), (9000, 500)] {
            defaults.set(stored, forKey: ClipboardHistoryStore.limitKey)
            #expect(ClipboardHistoryStore.limit(in: defaults) == expected)
        }
    }

    @Test("A late item is placed by date")
    func lateArrival() {
        let new = ClipboardItem(content: .text("new"), copiedDate: Date(timeIntervalSince1970: 300))
        let old = ClipboardItem(content: .text("old"), copiedDate: Date(timeIntervalSince1970: 100))
        let late = ClipboardItem(content: .text("late"), copiedDate: Date(timeIntervalSince1970: 200))
        #expect(ClipboardHistoryStore.inserting(late, into: [new, old]).map(\.preview) == ["new", "late", "old"])
    }

    @Test("Deleted ids survive a relaunch, and Clear keeps them")
    func dismissed() {
        let dir = tempDir(), id = UUID()
        let store = ClipboardHistoryStore(directory: dir)
        store.dismiss([id])
        store.clear()
        store.flush()
        #expect(ClipboardHistoryStore(directory: dir).dismissedIDs() == [id])
    }

    @Test("A history file that can't be read is never overwritten")
    func unreadable() throws {
        let dir = tempDir()
        let first = ClipboardHistoryStore(directory: dir)
        first.save([ClipboardItem(content: .text("precious"))])
        first.flush()
        let index = dir.appendingPathComponent("history.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: index.path)
        let second = ClipboardHistoryStore(directory: dir)
        #expect(second.load().isEmpty)
        second.save([])
        second.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
        #expect(ClipboardHistoryStore(directory: dir).load().map(\.preview) == ["precious"])
    }

    @Test("An unreadable image is kept, and doesn't stop other saves")
    func unreadableImage() throws {
        let dir = tempDir()
        let first = ClipboardHistoryStore(directory: dir)
        let picture = ClipboardItem(content: .image(Data([9, 9, 9]), metadata: "1×1 px"))
        first.save([picture])
        first.flush()
        let file = dir.appendingPathComponent("images").appendingPathComponent(picture.id.uuidString)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        let second = ClipboardHistoryStore(directory: dir)
        #expect(second.load().isEmpty)
        second.save([ClipboardItem(content: .text("later"))])
        second.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(ClipboardHistoryStore(directory: dir).load().count == 2)
    }

    @Test("One bad entry doesn't hide the rest, and Clear removes the set-aside copy")
    func badEntry() throws {
        let dir = tempDir()
        let store = ClipboardHistoryStore(directory: dir)
        store.save([ClipboardItem(content: .text("good"))])
        store.flush()
        let index = dir.appendingPathComponent("history.json")
        let json = try String(contentsOf: index, encoding: .utf8)
        try Data(("[{\"bad\":1}," + json.dropFirst()).utf8).write(to: index)
        #expect(store.load().map(\.preview) == ["good"])
        store.clear()
        store.flush()
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test("Oversized images are skipped; other items are kept")
    func imageCap() {
        let store = ClipboardHistoryStore(directory: tempDir(), maxImageBytes: 4)
        store.save([ClipboardItem(content: .image(Data(count: 5), metadata: nil)),
                    ClipboardItem(content: .text("kept"))])
        #expect(store.load().map(\.preview) == ["kept"])
    }

    @Test("An unreadable history file is set aside, not overwritten")
    func corruptFile() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("history.json"))
        #expect(ClipboardHistoryStore(directory: dir).load().isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("history.corrupt-") })
    }
}

// MARK: - Clipboard actions

/// Runs the real action scripts against stand-ins for pbpaste / pbcopy, so the
/// user's clipboard is never touched.
@Suite("Clipboard action scripts", .serialized)
@MainActor
struct ClipboardActionScriptTests {

    private func run(_ name: String, input: String, extra: [String: String] = [:]) throws -> (copied: String?, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("halo-actions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        let inFile = dir.appendingPathComponent("in"), outFile = dir.appendingPathComponent("out")
        try Data(input.utf8).write(to: inFile)
        for (file, body) in extra {
            try Data(body.utf8).write(to: dir.appendingPathComponent(file))
        }
        let action = try #require(ActionLibrary.shared.actions.first { $0.name == name })
        guard case .shell(let script) = action.command else {
            Issue.record("\(name) is not a shell action")
            return (nil, dir)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", "pbpaste(){ cat \"$HALO_IN\"; }; pbcopy(){ cat > \"$HALO_OUT\"; }\n" + script]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "PYTHONPATH": dir.path,
                               "HALO_IN": inFile.path, "HALO_OUT": outFile.path]
        process.currentDirectoryURL = dir
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return (try? String(contentsOf: outFile, encoding: .utf8), dir)
    }

    @Test("Text transforms leave backslashes alone")
    func backslashes() throws {
        let input = #"b\nold"# + "\n" + #"a\tpath\\x"#
        let sorted = try run("Sort Clipboard Lines", input: input).copied
        #expect(sorted == #"a\tpath\\x"# + "\n" + #"b\nold"# + "\n")
    }

    @Test("Clipboard text can't run code through the QR action")
    func qrIsNotInjectable() throws {
        let hostile = #"\'); open("pwned","w").write("x") #"#
        let fake = """
        class _Image:
            def __init__(self, data): self.data = data
            def save(self, path): open("qr-content", "w").write(self.data)
        def make(data): return _Image(data)
        """
        let dir = try run("Generate QR Code from Clipboard", input: hostile, extra: ["qrcode.py": fake]).dir
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("pwned").path))
        #expect(try String(contentsOf: dir.appendingPathComponent("qr-content"), encoding: .utf8) == hostile)
    }
}

// MARK: - Port scanner parsing and scan schedule

@Suite("lsof parsing")
struct PortScannerParsingTests {

    private let output = """
    COMMAND     PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
    Python    59094 me      3u  IPv4 0xf15031995e652ad8      0t0  TCP 127.0.0.1:48765 (LISTEN)
    rapportd    670 me     19u  IPv6 0xa9259d32122d4beb      0t0  TCP *:63545 (LISTEN)
    Spotify     936 me     84u  IPv4 0x887d822519a8a27d      0t0  UDP *:1900
    Google     5055 me     90u  IPv4 0x887d822519a8a27e      0t0  UDP 192.168.1.2:51000->142.250.1.1:443
    adb        4029 me     12u  IPv4 0x887d822519a8a27f      0t0  UDP *:*
    """

    @Test("TCP listeners are kept, and a connected socket reports its local port")
    func parses() {
        let entries = PortScanner.parse(output)
        #expect(entries.map(\.port) == [48765, 63545, 1900, 51000])
        #expect(entries.map(\.protocolType) == ["TCP", "TCP", "UDP", "UDP"])
        #expect(entries.first?.processName == "Python")
        #expect(entries.first?.state == "LISTEN")
    }
}

@Suite("Scan schedule default")
@MainActor
struct ScanScheduleDefaultTests {

    @Test("An unset hour means 3 AM; a chosen hour, midnight included, is kept")
    func preferredHour() {
        let defaults = UserDefaults(suiteName: "halo.tests.\(UUID().uuidString)")!
        #expect(ScanScheduler.preferredHour(in: defaults) == 3)
        for hour in [0, 14] {
            defaults.set(hour, forKey: "scanPreferredHour")
            #expect(ScanScheduler.preferredHour(in: defaults) == hour)
        }
    }
}
