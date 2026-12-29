# Halo — AI Agent Memory

This file is the primary context source for Claude (and any AI agent) working on this codebase. Read it fully before making any change. Deeper references: `docs/ARCHITECTURE.md`, `docs/WIDGET.md`, `docs/DESIGN_SYSTEM.md`, `docs/ROADMAP.md`.

> **🔴 MANDATORY — Mobile parity rule.** Every new desktop feature (`F-xxx`) is
> **not "done"** until it has a **mobile feasibility study** (iOS + Android) and a
> row in **[`docs/HALO_MOBILE_ROADMAP.md`](docs/HALO_MOBILE_ROADMAP.md)**. Do the
> feasibility study *before* adding the feature to the mobile backlog. That doc is
> the single source of truth for Halo-mobile development. See its §0 governance.

---

## Identity

| Field | Value |
|-------|-------|
| App name | Halo |
| Tagline | Your Mac. Elevated. |
| Bundle ID | `com.halo.mac` |
| Widget bundle ID | `com.halo.mac.widget` |
| App Group | `R7S39UR27F.group.com.halo.mac` (**team-prefixed — see gotcha 27**) |
| Min macOS | 13.0 (Ventura) |
| Language | Swift 5.9 / SwiftUI |
| Architecture | MVVM + Actors + Swift Concurrency |
| Dev Team ID | R7S39UR27F |
| Signing cert | **per-machine — discover it, do not hardcode.** `security find-identity -v -p codesigning`. Historically documented as `Apple Development: MobileApp Developers (ZWA6Q77327)`, which is *not* present on every dev machine (2026-09-06: the only identity was `Apple Development: Gokul M (KJ32TS3953)`). |

---

## Directory Layout

```
Halo/
├── Halo.xcodeproj/project.pbxproj  ← all targets, phases, configs
├── Halo/                            ← main app target
│   ├── App/
│   │   ├── HaloApp.swift            @main entry, MenuBarExtra, Settings, Sentry init
│   │   ├── AppState.swift           @MainActor ObservableObject — central store
│   │   └── ContentView.swift        NavigationSplitView + sidebar routing
│   ├── Core/
│   │   ├── Models/Models.swift      all value-type data models
│   │   ├── HotkeyManager.swift      global NSEvent monitor for ⌘⇧V
│   │   ├── AlertLog.swift           @MainActor singleton — 50-item persisted alert history
│   │   ├── AlertManager.swift       UNUserNotification + AlertLog bridge
│   │   ├── ReportGenerator.swift    PDFKit 4-page PDF report export
│   │   ├── ScanScheduler.swift      NSBackgroundActivityScheduler wrapper
│   │   ├── ShellReader.swift        the ONLY place Halo spawns a Process — see gotcha 20
│   │   └── Scanner/
│   │       ├── SystemMonitor.swift       CPU/RAM/disk/battery/network
│   │       ├── FileSystemScanner.swift   async actor, AsyncStream
│   │       ├── ScanCoordinator.swift     orchestrates Smart Scan
│   │       ├── DuplicateDetector.swift   SHA-256 3-phase detection
│   │       ├── ClipboardMonitor.swift    NSPasteboard polling
│   │       ├── SignatureDatabase.swift   actor; loads signatures.json + HTTPS delta updates
│   │       ├── ProtectionScanner.swift   async; uses SignatureDatabase for threat detection
│   │       ├── LoginItemScanner.swift    actor; enumerates LaunchAgent/Daemon plists
│   │       ├── AppScanner.swift          actor; enumerates apps + leftover detection
│   │       ├── DriveSpeedTester.swift     actor; internal/external drive read+write benchmark (F-043)
│   │       └── BrowserCleanerScanner.swift actor; per-category browser data detect/measure/clear (F-024)
│   │       └── PerceptualDuplicateDetector.swift  actor; DCT pHash near-duplicate photo finder (F-025)
│   │       └── ICloudDriveScanner.swift   actor; local ~/Library/Mobile Documents/ analyzer (F-030)
│   │       ├── PrivacyExposureScanner.swift  actor; scans Downloads/Documents/Desktop for exposed secrets (F-018)
│   │       └── PrivacyPatternDatabase.swift  actor; loads privacy-patterns.json, matches + redacts (F-018)
│   │       └── SMARTDiskMonitor.swift     actor; diskutil-backed S.M.A.R.T./NVMe health reader (F-020)
│   ├── DesignSystem/DesignSystem.swift   colours, components, typography
│   ├── Intents/
│   │   ├── GetHealthScoreIntent.swift
│   │   ├── GetCPUUsageIntent.swift
│   │   ├── GetBatteryHealthIntent.swift
│   │   ├── GetDiskSpaceIntent.swift
│   │   ├── RunSmartScanIntent.swift
│   │   ├── RunActionIntent.swift
│   │   ├── GetClipboardHistoryIntent.swift
│   │   ├── ExportReportIntent.swift
│   │   └── HaloShortcutsProvider.swift
│   ├── Features/
│   │   ├── Dashboard/DashboardView.swift      health score, metrics, AlertHistorySection, Export Report
│   │   ├── Cleanup/CleanupView.swift
│   │   ├── Cleanup/BrowserCleanerView.swift    "Browsers" tab (F-024)
│   │   ├── Protection/ProtectionView.swift
│   │   ├── Performance/PerformanceView.swift  login items via LoginItemScanner
│   │   ├── Applications/ApplicationsView.swift AppScanner + deep uninstall
│   │   ├── Files/FilesView.swift              SpaceLens + Exact Duplicates + Similar Photos + LargeFiles + Downloads + Drive Speed tabs
│   │   ├── Files/DriveSpeedView.swift          drive read/write benchmark screen (F-043)
│   │   ├── Files/SimilarPhotosView.swift       perceptual-hash near-duplicate photo finder (F-025)
│   │   ├── Files/FilesView.swift              SpaceLens + Duplicates + LargeFiles + Downloads + Drive Speed + iCloud Drive tabs
│   │   ├── Files/DriveSpeedView.swift          drive read/write benchmark screen (F-043)
│   │   ├── Files/ICloudDriveView.swift         iCloud Drive local folder analyzer screen (F-030)
│   │   ├── Files/DriveHealthSection.swift      S.M.A.R.T. drive health card, shown in Drive Speed tab (F-020)
│   │   ├── Clipboard/
│   │   │   ├── ClipboardView.swift
│   │   │   ├── ClipboardMonitor.swift
│   │   │   └── ClipboardQuickPickerView.swift
│   │   ├── MenuBar/MenuBarView.swift          MenuBarDisplayStyle enum + MenuBarIconView
│   │   ├── SmartScan/SmartScanView.swift
│   │   └── Onboarding/OnboardingView.swift    scan schedule + menu bar style + login item settings
│   └── Resources/
│       ├── Info.plist                  SentryDSN placeholder, BGTaskSchedulerPermittedIdentifiers
│       ├── PrivacyInfo.xcprivacy
│       ├── signatures.json             45 malware/adware/PUP/hijacker/keylogger signatures
│       ├── Halo.entitlements           release / App Store (sandboxed)
│       └── Halo-Debug.entitlements     debug (sandbox OFF — AX monitor needs it)
├── HaloWidget/                       ← widget extension target
│   ├── HaloWidget.swift              timeline provider + 3 size views
│   ├── HaloWidgetBundle.swift        @main WidgetBundle
│   ├── Info.plist
│   └── HaloWidget.entitlements
├── Shared/
│   └── HaloSharedData.swift          HaloWidgetData: Codable — compiled into BOTH targets
├── HaloTests/HaloTests.swift
├── Package.swift                     SPM manifest (Sentry 8.x dependency)
├── README.md
├── CLAUDE.md                         ← this file
└── docs/
    ├── ARCHITECTURE.md
    ├── WIDGET.md
    ├── DESIGN_SYSTEM.md
    ├── ROADMAP.md
    └── FEATURE_ROADMAP.md
```

---

## Design Tokens (quick reference)

| Color property | Hex | Role |
|----------------|-----|------|
| `.haloBackground` / `wBackground` | `#080c14` | Deepest background layer |
| `.haloSurface` / `wSurface` | `#0d1220` | Cards, panels |
| `.haloSurface2` | `#131928` | Nested containers |
| `.haloAccent` / `wAccent` | `#4f7cff` | Primary actions |
| `.haloAccent2` / `wAccent2` | `#7b5ea7` | Accent gradient pair |
| `.haloGreen` / `wGreen` | `#22d97a` | Success / healthy |
| `.haloAmber` / `wAmber` | `#f5a623` | Warning / medium |
| `.haloRed` / `wRed` | `#ff4d6a` | Error / critical |
| `.haloCyan` | `#00d4e8` | URL clipboard items |
| `.haloPurple` | `#b06cff` | Code clipboard items |

- Main app tokens → `DesignSystem/DesignSystem.swift`
- Widget tokens → inlined in `HaloWidget/HaloWidget.swift` (must stay in sync)
- **Dark-only app.** Never use adaptive colours.

---

## Key Patterns

### ViewModels
```swift
@MainActor final class FooViewModel: ObservableObject { ... }
```
Owned by feature `View` as `@StateObject`. Never stored in `AppState`.

### Actors for concurrent work
```swift
actor FileSystemScanner { ... }
actor DuplicateDetector { ... }
actor ScanCoordinator { ... }
actor SignatureDatabase { ... }
actor LoginItemScanner { ... }
actor AppScanner { ... }
actor BrowserCleanerScanner { ... }
```

### File deletion — mandatory rule
```swift
// ALWAYS use trashItem — NEVER removeItem
try FileManager.default.trashItem(at: url, resultingItemURL: nil)
```

> **Sanctioned exception — Lucky Draw avatar copies (F-053, owner-approved 2026-10-27).**
> `AvatarStore` (`Halo/Core/LuckyDraw/AvatarStore.swift`) removes Halo's *own* downsampled photo copies
> under `Application Support/Halo/luckydraw/avatars/` with `removeItem` — trashing up to 500 of them
> would only litter the user's Trash. Every removal goes through `removeInsideRoot`, which refuses any
> URL outside that folder — by path *and* after resolving symlinks in its parent chain, so a symlinked roster
> folder can't redirect a delete elsewhere. **Do not copy this pattern for user content: only Halo's own
> derived data qualifies.** (Several other modules already `removeItem` their own caches and scratch files —
> `MemoryTrendTracker`, `RAGVectorStore`, `LocalShareServer`; this exception is the one that deletes files
> *named by a roster file*, hence the extra containment.) 
> The only other `unlink` in the app is `DriveSpeedTester`'s scratch file (gotcha 19).

> **Second sanctioned exception — F-054 "Move to Trash and empty those items" (owner-approved 2026-10-27, scoped by D-02).**
> `BuildArtifactRemover.trashAndEmpty` (`Halo/Core/Scanner/BuildArtifactRemover.swift`) calls `trashItem` on each
> build folder the user selected and then permanently removes **only the exact URL that call returned** in `resultingItemURL`
> — so the user gets the space back now instead of after an Empty Trash. The one `removeItem` lives in
> `permanentlyRemoveTrashed`, and is reachable only when **all** of these hold: (1) the item is **Safe-class and git-verified**
> (`permanentRemovalEligible` — Needs-network, Caution, non-git/Unverified and Xcode-global items are refused) **and git is asked again at removal
time** (`reverifyGitIgnored`: still ignored, nothing tracked, still a direct child of its project — the scan may be hours old); (2) the URL is the
> one `trashItem` returned in this operation — **never** reconstructed from a name, **never** found by enumerating a Trash,
> and no "empty trash" API is ever called (the user's unrelated Trash contents are untouchable); (3) it is verified to sit strictly
> inside a Trash directory (`~/.Trash` or a volume `.Trashes/<uid>`), after resolving symlinks in its parent chain, and is not itself
> a symlink; (4) the build allows it — `permanentRemovalAvailable` is **false in a sandboxed build** (spike S-B could not show the
> sandbox permits it; see `docs/specs/F-054-spikes.md`), where the button is hidden and `trashAndEmpty` refuses everything;
> (5) the review sheet requires the user to pass **a second confirmation** that says the folders are unrecoverable — enforced by the UI, not by the remover, so any new
caller of `trashAndEmpty` must provide its own. If `trashItem` fails,
> or returns no URL, the item is **not** removed and is reported. **Do not copy this pattern: it exists because the thing
> deleted is regenerable build output the user just selected, and because the deletion is bound to the URL the system handed back.**

### All deletions require confirmation
Show a review sheet before any destructive action. Users must explicitly confirm.

### Updating AppState from a background actor
```swift
await MainActor.run { appState.somePublished = value }
```

### await with ?? or || — NEVER use autoclosure form
```swift
// ❌ WRONG — ?? and || use @autoclosure, await cannot appear inside
let result = await scanA(x) ?? (await scanB(x))
let bad = await checkA(x) || (await checkB(x))

// ✅ CORRECT — use explicit let bindings
let hitA = await scanA(x)
let hitB = hitA == nil ? await scanB(x) : nil
let result = hitA ?? hitB

if await checkA(x) != nil { return true }
if await checkB(x) != nil { return true }
```

### Stateless generators — use class, not actor
If a type is purely computational (no mutable state, no need for isolation), use
`final class: @unchecked Sendable` instead of `actor`. Using `actor` on a stateless
generator causes escaping closure captures to fail with "actor-isolated value cannot
be captured in a nonisolated closure."

---

## AppState — Central Store

`Halo/App/AppState.swift`

- Two timers:
  - `metricsTimer` — fires every **2 s** → `refreshMetrics()` → writes data to App Group container
  - `widgetReloadTimer` — fires every **60 s** → `WidgetCenter.shared.reloadAllTimelines()`
- `writeWidgetData()` saves `HaloWidgetData` to `UserDefaults(suiteName: "R7S39UR27F.group.com.halo.mac")` — do **NOT** call `reloadAllTimelines()` here (budget will be exhausted)
- `calculateHealthScore()` — subtracts from 100 based on CPU/RAM/disk/battery thresholds
- Clipboard cap: 500 items in memory; top 5 text/code/URL snippets forwarded to widget

---

## Widget Pipeline (critical — frequently asked about)

```
AppState (every 2 s)  →  writeWidgetData()  →  UserDefaults(R7S39UR27F.group.com.halo.mac)
AppState (every 60 s) →  reloadAllTimelines()
                              └─► HaloProvider.getTimeline()
                                    └─► HaloWidgetData.load()  [reads fresh container]
                                          └─► 5 entries × 1 min apart
                                                └─► WidgetKit renders view
```

**Why 60 s, not 2 s?** macOS throttles reloadAllTimelines() to ~40–70/hr. At 2 s cadence the budget is exhausted in 2 minutes and the widget freezes. 60 s (= 60/hr) stays within budget while the shared container stays ≤2 s stale.

**Validating the pipeline:**
```bash
python3 -c "
import plistlib, json
with open('$HOME/Library/Group Containers/R7S39UR27F.group.com.halo.mac/Library/Preferences/R7S39UR27F.group.com.halo.mac.plist','rb') as f:
    d = plistlib.load(f)
print(json.dumps(json.loads(d['haloWidgetData']), indent=2))
"
```

---

## Build & Sign (command-line, no Xcode account needed)

> **There is no `Halo` scheme.** Only `HaloTests`, `HaloUITests`, `HaloWidget` and
> `HaloHelper` are shared (`Halo.xcodeproj/xcshareddata/xcschemes/` holds just the
> first two; `xcodebuild -list` shows the rest). `-scheme Halo` fails with
> *"does not contain a scheme named Halo"*. Build the **target** instead — and note
> `-derivedDataPath` requires a scheme, so set `SYMROOT`/`OBJROOT` directly.

> **Build into a CLEAN `SYMROOT` for anything you intend to sign.** A `SYMROOT`
> previously used for a test build leaves `HaloTests.xctest`,
> `Testing.framework`, `XCTest*.framework` and `libXCTest*.dylib` *inside*
> `Halo.app`. They are test-only, they would ship, and they break signing:
> `codesign --verify --deep --strict` fails with *"code object is not signed at
> all"* and then *"a sealed resource is missing or invalid"* as you chase them
> one by one. `rm -rf "$SYMROOT"` first — verified 2026-09-06.

```bash
# 1. Build (signing disabled so xcodebuild doesn't demand a provisioning profile)
#    -target Halo also builds and embeds HaloWidget.appex and HaloHelper.xpc.
rm -rf /tmp/HaloBuild/Build/Products          # see the clean-SYMROOT note above
xcodebuild -project Halo.xcodeproj \
  -target Halo -configuration Debug \
  SYMROOT=/tmp/HaloBuild/Build/Products \
  OBJROOT=/tmp/HaloBuild/Build/Intermediates.noindex \
  CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" \
  COMPILER_INDEX_STORE_ENABLE=NO \
  build          # COMPILER_INDEX_STORE_ENABLE=NO: required once any SPM package is present (gotcha 30)

APP="/tmp/HaloBuild/Build/Products/Debug/Halo.app"

# Discover the signing identity rather than hardcoding one — the cert in the
# Identity table above is not on every machine.
CERT=$(security find-identity -v -p codesigning \
        | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' | head -1)
[ -n "$CERT" ] || { echo "no codesigning identity found"; exit 1; }
echo "signing with: $CERT"


# 2. Sign: dylibs → Sentry.framework → HaloHelper.xpc → widget appex → outer app
#    ORDER MATTERS — every nested code object must be signed before its container.
find "$APP" -name "*.dylib" | while read d; do
  codesign --force --sign "$CERT" --timestamp=none "$d"
done
# Sign Sentry framework if present
if [ -d "$APP/Contents/Frameworks/Sentry.framework" ]; then
  codesign --force --sign "$CERT" --timestamp=none \
    "$APP/Contents/Frameworks/Sentry.framework"
fi
# The F-002 XPC helper. Omitting this is why the outer signature fails with
# "In subcomponent: .../XPCServices/HaloHelper.xpc".
codesign --force --sign "$CERT" \
  --entitlements HaloHelper/HaloHelper.entitlements --timestamp=none \
  "$APP/Contents/XPCServices/HaloHelper.xpc"
codesign --force --sign "$CERT" \
  --entitlements HaloWidget/HaloWidget.entitlements --timestamp=none \
  "$APP/Contents/PlugIns/HaloWidget.appex"
codesign --force --sign "$CERT" \
  --entitlements Halo/Halo-Debug.entitlements --timestamp=none "$APP"

# 3. Install & register widget
cp -R "$APP" ~/Applications/Halo.app
pluginkit -a ~/Applications/Halo.app/Contents/PlugIns/HaloWidget.appex

# 4. Verify
codesign --verify --deep --strict ~/Applications/Halo.app && echo "OK"
./scripts/audit-entitlements.sh --probe   # proves the widget can actually see the app's data (gotcha 27)
```

---

## Sentry Crash Reporting

- Sentry SDK 8.x declared as `XCRemoteSwiftPackageReference` in `project.pbxproj` (ID 5003). Also in `Package.swift` but xcodebuild uses pbxproj exclusively.
- DSN stored in `Info.plist["SentryDSN"]` as `SENTRY_DSN_PLACEHOLDER`. **Replace with real DSN before release. NEVER commit the real DSN.**
- Initialised in `HaloApp.configureSentry()` — only activates when `UserDefaults["enableAnalytics"] == true` (user opt-in, defaults to `false`).
- `options.sendDefaultPii = false` — no PII ever sent.
- `options.sampleRate = 0.0` in DEBUG builds; `1.0` in release.
- Key: `"SentryEnabled"` in Info.plist is informational only; the real guard is `enableAnalytics`.

---

## SignatureDatabase

`Halo/Core/Scanner/SignatureDatabase.swift`

- Singleton actor: `SignatureDatabase.shared`
- Loads `signatures.json` from Bundle at launch; merges with cached update from UserDefaults if newer version found.
- `func load() async` — bundle-first, cached-update-wins (called once from `HaloApp.init`)
- `func checkForUpdate() async` — `URLSession` GET to `https://api.halo.mac/signatures/latest.json`; graceful failure on error
- `func matches(keyword: String) -> (kind: ThreatKind, risk: ThreatRisk)?` — O(1) flat dictionary lookup
- `var signatureCount: Int`
- `ProtectionScanner` delegates all threat checks to `SignatureDatabase.shared.matches(keyword:)`

`signatures.json` schema:
```json
{
  "version": 1,
  "updated": "2026-05-28",
  "signatures": [
    { "keyword": "genieo", "kind": "adware", "risk": "high" }
  ]
}
```

---

## ScanScheduler

`Halo/Core/ScanScheduler.swift`

- `@MainActor final class ScanScheduler` — singleton `ScanScheduler.shared`
- Call `ScanScheduler.shared.start(appState:)` once from `HaloApp` (via `.task` modifier on `WindowGroup` content)
- Uses `NSBackgroundActivityScheduler` (macOS equivalent of iOS `BGTaskScheduler`)
- `NSBackgroundActivityScheduler.Result` has `.finished` and `.deferred` — **not** `.success`
- Watches `UserDefaults.didChangeNotification` to re-schedule when scan preferences change
- `func nextScanDate(frequency:weekday:hour:) -> Date?` — uses `Calendar.nextDate(after:matching:)`
- `var nextFireDate: Date?` — published for UI display ("Next: Tuesday at 3:00 AM")
- UserDefaults keys:
  - `"scanFrequency"` — `"daily"` / `"weekly"` (default) / `"monthly"`
  - `"scanPreferredWeekday"` — `Int` 1=Sun…7=Sat (default `2` = Monday)
  - `"scanPreferredHour"` — `Int` 0–23 (default `3` = 3 AM)

---

## AlertLog

`Halo/Core/AlertLog.swift`

- `@MainActor final class AlertLog: ObservableObject` — singleton `AlertLog.shared`
- Persists to `UserDefaults["haloAlertLog"]` as JSON-encoded `[AlertEntry]`
- `struct AlertEntry: Identifiable, Codable` — `id`, `date`, `title`, `body`, `kindRaw`, `isRead`, `icon`, `accentColor`
- `func append(title:body:kindRaw:)` — inserts at index 0, caps at 50 entries
- `func markAllRead()`, `func markRead(_:)`, `func clearAll()`
- `AlertManager.fire()` calls `AlertLog.shared.append(...)` after posting `UNUserNotification`

---

## ReportGenerator

`Halo/Core/ReportGenerator.swift`

- `final class ReportGenerator: @unchecked Sendable` — **NOT** an actor (stateless computation; actor isolation causes escaping closure capture failures)
- Singleton: `ReportGenerator.shared`
- `struct ReportSnapshot: Sendable` — captures all `AppState` data on `@MainActor`
  - `@MainActor static func capture(from appState: AppState) -> ReportSnapshot`
- `func generate(snapshot: ReportSnapshot) -> PDFDocument` — 4-page A4 PDF
  - Page 1: Cover — health score ring, app name, date
  - Page 2: System Overview — CPU/RAM/disk/battery metrics
  - Page 3: Storage & Battery — disk breakdown, battery cycles
  - Page 4: Alert History — recent `AlertEntry` items
- `@MainActor static func presentSavePanel(document: PDFDocument)` — `NSSavePanel`
- Uses CoreText `CTFrameDraw` for text; `DrawablePDFPage: PDFPage` subclass overrides `func bounds(for box: PDFDisplayBox) -> CGRect` (**not** `var bounds`)

---

## MetricsHistory / WeeklyDigestGenerator (F-029)

`Halo/Core/MetricsHistory.swift` + `Halo/Core/WeeklyDigestGenerator.swift` + `Halo/Features/Dashboard/HealthTrendCard.swift`

- `@MainActor final class MetricsHistory: ObservableObject` — singleton `MetricsHistory.shared`
- Rolling store of **hourly** samples (`MetricsSample`: healthScore, diskFreeGB, top-5 RAM processes), capped at 168 (7 days), persisted to `UserDefaults["haloMetricsHistory"]` as JSON
- Sampled by `AppState.metricsHistoryTimer` — a **dedicated 3600 s timer**, deliberately separate from the existing 2 s `metricsTimer`. Do **not** hook history sampling into the 2 s tick — same class of mistake the widget pipeline's 60 s reload timer avoids (see Widget Pipeline section above), just at a different order of magnitude (would be ~1,800x too much data for a week).
- `AppState.recordMetricsHistorySample()` calls `ProcessMonitor.topProcesses(sortBy: .ram, limit: 5)` (already used by Performance's Top Processes section) to get real per-app RAM at sample time
- `HealthTrendCard` — new Dashboard card (mirrors `NetworkSparklineCard`'s Swift Charts pattern) rendering the 7-day health-score sparkline from `MetricsHistory.shared.recent(days: 7)`
- `WeeklyDigestGenerator` — `@MainActor enum`, stateless: `composeSummary(from:)` builds a `WeeklyDigestSummary` from `MetricsHistory` + `AlertLog`; `postDigestNotification(summary:)` fires the local notification with a "View Report" `UNNotificationAction`; `exportAndPresentReport(appState:)` and `shareReportPDF(appState:)` reuse `ReportGenerator` for the PDF (save panel / `NSSharingServicePicker` respectively)
- `WeeklyDigestScheduler` — `@MainActor final class`, singleton `.shared` — `NSBackgroundActivityScheduler` wrapper, exact same pattern as `ScanScheduler` but with its own `com.halo.mac.weeklydigest` identifier so it's fully independent of the Smart Scan schedule. `start(appState:)` called once from `HaloApp`'s `.task`, right after `ScanScheduler.shared.start(appState:)`.
- `DigestNotificationDelegate: NSObject, UNUserNotificationCenterDelegate` — handles the "View Report" action tap; uses `AppState.shared` rather than holding its own reference (UNUserNotificationCenterDelegate requires NSObjectProtocol, so this is a small dedicated class rather than making `AppState` itself `NSObject`-based)
- UserDefaults keys: `"weeklyDigestEnabled"` (Bool, default `false`), `"weeklyDigestFrequency"` (`"daily"`/`"weekly"`, default `"weekly"`), `"weeklyDigestWeekday"` (Int, default `2` = Monday), `"weeklyDigestHour"` (Int, default `9`)
- **Honesty scope (see `docs/FEATURE_ROADMAP.md` F-029 "As actually built"):** "top storage growers" is a real week-over-week disk-free delta, not a file-growth audit; "high-RAM apps" is real but hourly-sampled (not continuous); "backup status" is omitted entirely (no Time Machine integration yet — that's F-022)

## LoginItemScanner / LaunchAtLoginManager

`Halo/Core/Scanner/LoginItemScanner.swift`

- `actor LoginItemScanner` — enumerates `~/Library/LaunchAgents` and `/Library/LaunchAgents`/`/Library/LaunchDaemons` for plists with `RunAtLoad || KeepAlive`
- Returns `[LoginItem]` sorted suspicious-first
- **No `SMAppService.loginItemServices(forBundleIdentifier:)`** — that API does not exist
- `enum LaunchAtLoginManager` — manages Halo's own login item only:
  - `static var isEnabled: Bool` — checks `SMAppService.mainApp.status == .enabled`
  - `@discardableResult static func setEnabled(_ enabled: Bool) -> Bool`
- `PerformanceView` calls `LaunchAtLoginManager.setEnabled(_:)` for `.appService` items only

---

## AppScanner

`Halo/Core/Scanner/AppScanner.swift`

- `actor AppScanner` — enumerates `/Applications` and `~/Applications`
- `func scanApps() async -> [InstalledApp]` — reads `Info.plist` per app bundle
- `func scanLeftovers(for app: InstalledApp) async -> [AppLeftover]` — checks 12 standard paths:
  - `~/Library/Preferences`, `~/Library/Application Support` (×2), `~/Library/Caches` (×2),
    `~/Library/Containers`, `~/Library/Group Containers`, `~/Library/Logs` (×2),
    `~/Library/Cookies`, `~/Library/Saved Application State`, `~/Library/WebKit`,
    `~/Library/LaunchAgents`
- `func uninstall(_ app: InstalledApp) async -> (Bool, String?)` — trashItem app bundle; trashItem each leftover
- `private func spotlightLastUsed(at url: URL) -> Date?` — via `NSMetadataItem(url:).value(forAttribute: "kMDItemLastUsedDate")` (NOT `getxattr` — that does not work for `.app` bundles)
- `LeftoverKind` cases in `Models.swift`: `.preferences`, `.appSupport`, `.caches`, `.containers`, `.groupContainers`, `.logs`, `.savedState`, `.cookies`, `.webkit`, `.launchAgent`

---

## DriveSpeedTester (F-043 / NFeat-121)

`Halo/Core/Scanner/DriveSpeedTester.swift` + `Halo/Features/Files/DriveSpeedView.swift`

- `actor DriveSpeedTester` — read/write throughput benchmark for internal & external drives. Surfaced as the **"Drive Speed"** tab in the Files module.
- `func availableVolumes() -> [DriveVolume]` — `FileManager.mountedVolumeURLs`, filtered to **local + browsable**, sorted internal-first.
- `func run(volume:size:progress:) async throws -> DriveSpeedResult` — 3-pass sequential write then read.
- **Accuracy techniques (do not remove):**
  - `fcntl(fd, F_NOCACHE, 1)` on the scratch fd → bypasses buffer cache (otherwise the read test just measures RAM).
  - `fcntl(fd, F_FULLFSYNC)` after writes → flushes the drive's own write-back cache to media.
  - Write buffer filled with `arc4random_buf` random bytes → defeats compressing/dedup controllers.
- **Average vs Optimal:** each 8 MB chunk is timed. `average = total ÷ total time` (sustained); `optimal = max chunk` (peak). Both reported for read and write.
- `DriveTestSize`: `.quick` (128 MB) / `.standard` (512 MB) / `.thorough` (1 GB).
- **Scratch file:** internal → `FileManager.temporaryDirectory`; external → `<volume>/.HaloSpeedTest/`. Removed via `unlink` in a `defer` — this is Halo's own temp data, the one sanctioned exception to the trashItem-only rule (commented in source).
- `DriveSpeedError.notWritable` surfaces as a friendly banner when a volume is read-only or sandbox-blocked.
- `@MainActor DriveSpeedViewModel` owns the run `Task`; the actor's `@Sendable` progress callback hops to `MainActor` to update published state.

---

## BrowserCleanerScanner (F-024)

`Halo/Core/Scanner/BrowserCleanerScanner.swift` + `Halo/Features/Cleanup/BrowserCleanerView.swift`

- `actor BrowserCleanerScanner` — per-category browser data detect/measure/clear. Surfaced as the **"Browsers"** tab in the Cleanup module. More granular sibling to `ProtectionScanner.detectInstalledBrowsers()`'s whole-browser "clear everything" model (that model is untouched).
- `func detectBrowsers() -> [BrowserProfile]` — filters candidates to only browsers actually installed at their `/Applications/<Name>.app` path.
- `func measure(_ profile: BrowserProfile) -> BrowserProfile` — fills in real on-disk sizes per category.
- `func clear(_ profile:categories:) -> (cleared: Int, freed: Int64, error: String?)` — `trashItem`-only; only called after the review sheet is confirmed.
- **Browsers covered:** Safari, Google Chrome, Arc, Brave, Microsoft Edge, Opera, Vivaldi, Firefox — detection is dynamic (`FileManager.fileExists`), not hardcoded to what's on the dev machine.
- **Chromium profile discovery is dynamic** (`chromiumProfileDirs`) — real installs commonly have several (`Default`, `Profile 1`, `Profile 2`, …); falls back to `["Default"]` if the user-data root can't be read yet.
- **Firefox profile discovery is dynamic** (`firefoxProfileDirs`) — profile folder names are randomized (`<hash>.default-release`), so they're listed rather than assumed.
- **Path confidence levels (see source comments):** Chrome + Arc paths verified live via `ls`/`find` on the dev machine; Safari paths reused verbatim from `ProtectionScanner`; Brave/Edge/Opera/Vivaldi/Firefox paths are long-stable, documented vendor file names but **unverified live** (not installed on the dev machine) — do not assume they're wrong, but don't assume they're bug-for-bug verified either.
- `BrowserDataCategory` cases in `Models.swift`: `.httpCache`, `.gpuCache`, `.history`, `.cookies`, `.sessions`, `.crashReports`, `.webStorage`, `.downloadHistory` — not every browser gets every category (e.g. Safari has no `.gpuCache` or `.webStorage`; only created when a verified real path exists).
- `CleanupKind.browsers.dataPaths` intentionally returns `[]` — Browsers uses its own actor/pipeline, not `FileSystemScanner`/`ScanCoordinator`.
- `@MainActor BrowserCleanerViewModel` — `loadAll()` detects + measures concurrently via `withTaskGroup`, then restores original detection order (task-group completion order is nondeterministic); pre-selects only categories that `hasData`.
## PerceptualDuplicateDetector (F-025)

`Halo/Core/Scanner/PerceptualDuplicateDetector.swift` + `Halo/Features/Files/SimilarPhotosView.swift`

- `actor PerceptualDuplicateDetector` — finds *visually* similar images (near-duplicates), unlike `DuplicateDetector` which is bit-exact SHA-256. Surfaced as the **"Similar Photos"** tab in the Files module (the old "Duplicates" tab is renamed **"Exact Duplicates"**).
- **Algorithm (standard DCT-based pHash):** 64px `ImageIO` thumbnail → 32×32 8-bit grayscale (`CGContext`) → naive separable 2-D DCT-II → top-left 8×8 low-frequency block → threshold each of the 64 AC coefficients (DC term excluded) against their median → 64-bit fingerprint.
- `func detect(in:hammingThreshold:onProgress:) async throws -> [PhotoSimilarGroup]` — loose-file path; default threshold ≤8 of 64 bits (UI-adjustable 1–20).
- Clustering is union-find over pairwise Hamming distance, via a generic `clusterByHash<T>` helper shared with the Photos Library path.
- "Recommended keep": highest resolution (`megapixels`) wins; ties broken by most recent `modifiedDate`.
- Loose-file deletion is `FileManager.trashItem` only, behind a `confirmationDialog` — never `removeItem`.
- **Photos Library path (stretch goal, real code but NOT runtime-tested — see F-025 PR):** `photosLibraryAuthorizationStatus`, `requestPhotosLibraryAuthorization()` (real `PHPhotoLibrary.requestAuthorization(for: .readWrite)`), `detectInPhotosLibrary(hammingThreshold:assetCap:onProgress:)` (up to 3,000 most-recent `PHAsset`s via `PHImageManager`), `deletePhotosLibraryAssets(localIdentifiers:)` (`PHAssetChangeRequest.deleteAssets` → Photos "Recently Deleted", the PhotoKit equivalent of `trashItem`). **The entitlement is in `Halo-Debug.entitlements` ONLY, deliberately** — not in `Halo.entitlements`; the comment in that file explains why. `NSPhotoLibraryUsageDescription` *is* in `Info.plist` for every configuration. Because those two disagree, the row is gated: `PerceptualDuplicateDetector.isPhotosLibraryReachable` is true only when unsandboxed (debug — TCC alone governs, and the entitlement is a no-op there) or sandboxed **and** actually holding the key, and `SimilarPhotosView` hides the Photos Library row entirely when it is false. Without that gate a release build offered a button the sandbox always denied, then told the user to fix it in System Settings — advice that can never work. The check reads the entitlement at runtime via `SecTask`, so **adding the key to `Halo.entitlements` is the only change needed to light the feature back up.** Still needs a real permission-grant test pass against an actual library before being considered verified, and note it requests `.readWrite` (not `.readOnly`) because deletion uses `PHAssetChangeRequest`.
- Models in `Models.swift`: `PhotoHashItem` / `PhotoSimilarGroup` (loose files), `PhotoAssetHashItem` / `PhotoAssetSimilarGroup` (Photos Library — no `URL`, so their own lightweight types).
- `@MainActor SimilarPhotosViewModel` scans `~/Pictures`, `~/Downloads`, `~/Desktop` by default (or a user-chosen folder via `NSOpenPanel`), bounded to 20,000 files — same cap policy as `DuplicateFinderViewModel`.
## ICloudDriveScanner (F-030)

`Halo/Core/Scanner/ICloudDriveScanner.swift` + `Halo/Features/Files/ICloudDriveView.swift`

- **Scope note (read this first):** this is a LOCAL analyzer of `~/Library/Mobile Documents/` — the on-disk mirror of iCloud Drive — not a full-account iCloud storage report. There is no public API (CloudKit, `NSUbiquitousKeyValueStore`, or otherwise) that returns a third-party app's total iCloud account quota/usage or a category breakdown (Drive/Photos/Backups/Mail/etc). `CKContainer.default().accountStatus` only reports sign-in state, never a storage number, entitlement or not. Those numbers are only visible in System Settings' own iCloud pane. See `docs/FEATURE_ROADMAP.md` F-030 "As actually built" for the full writeup — the donut-chart-by-category, quota progress bar, and "old device backups" detector from the original spec were all dropped as infeasible.
- `actor ICloudDriveScanner` — enumerates `~/Library/Mobile Documents/`. Surfaced as the **"iCloud Drive"** tab in the Files module.
- `func availableContainers() -> [ICloudContainer]` — every top-level folder under Mobile Documents; `com~apple~CloudDocs` (the user-visible "iCloud Drive") sorted first, every other sibling is a per-app ubiquity container.
- `func scanDirectory(_ url: URL) async -> [ICloudDriveItem]` — top-level entries of any folder, real sizes (directories summed, capped at 20,000 files — same bound/rationale as `SpaceLensViewModel.directorySize`), real modified dates.
- **Real per-item sync status** via `URLResourceKey.ubiquitousItemDownloadingStatusKey` + `isUploading`/`isDownloading` — populated by the OS for any URL under a ubiquity container, no entitlement needed. Deliberately not `NSMetadataQuery`: the resource-key read is synchronous per-URL with no run-loop/notification machinery, and is equally real for this use case.
- `func trash(_ item:) -> (success: Bool, errorMessage: String?)` — `trashItem` only, called after the mandatory confirmation dialog in `ICloudDriveView`.
- `ICloudDriveViewModel` — breadcrumb drill-down mirrors `SpaceLensViewModel`'s navigation model (container picker instead of `NSOpenPanel`, since containers are fixed OS locations, not user-chosen folders).
## PrivacyExposureScanner / PrivacyPatternDatabase (F-018)

`Halo/Core/Scanner/PrivacyExposureScanner.swift` + `Halo/Core/Scanner/PrivacyPatternDatabase.swift` + `Halo/Features/Protection/ProtectionView.swift` (`PrivacyExposureSection`)

- `actor PrivacyExposureScanner` — recursive, read-only scan of Downloads/Documents/Desktop (iCloud Drive local folder is opt-in, off by default) for files containing sensitive data. `func scan(locations:config:) -> AsyncStream<ScanEvent>`.
- Skips: symlinks; a fixed noise-directory denylist (`.git`, `node_modules`, `Library`, `DerivedData`, `.build`, etc.); files > 10 MB (`ScanConfig.maxFileSizeBytes`); a large binary-extension denylist; anything that fails a null-byte peek heuristic on the first 8 KB (`ScanConfig.peekBytes`) — this catches misnamed/extension-less binaries the extension list misses.
- `actor PrivacyPatternDatabase` — singleton `.shared`; mirrors `SignatureDatabase`'s bundle-first / cached-update-wins load from `Halo/Resources/privacy-patterns.json`. **All matching and redaction happen inside this actor** — `func evaluate(text:) -> [PrivacyPatternHit]` returns only pre-redacted previews; the full matched secret never leaves the actor's local scope.
- Three match types in `privacy-patterns.json`: `"exact"` (SSH PEM headers), `"regex"` (AWS/GitHub/Stripe key prefixes, SSN), `"luhnCandidate"` (credit card digit runs — regex finds candidates, each is Luhn-checksum validated before being reported; this is what keeps the false-positive rate down versus a raw digit-count regex).
- **Detection categories:** `PrivacyExposureCategory` — `.creditCard`, `.awsKey`, `.githubToken`, `.stripeKey`, `.sshPrivateKey`, `.ssn`. "Hardcoded passwords in config files" from the original brainstorm was deliberately **not** implemented — no prefix/checksum precision exists for that shape, and a generic key=value heuristic would flood results with false positives.
- **Redaction is mandatory, not incidental** — `PrivacyPatternDatabase.redact(_:category:)` is the only path that produces a `PrivacyPatternHit`'s `redactedPreview` (e.g. `sk_live_••••••••3f2a`, `•••• •••• •••• 3f2a`). No `print`/`NSLog`/`os_log` call anywhere in this feature touches a raw matched value; findings live only in `ProtectionViewModel.privacyFindings` for the current session — never persisted to disk or `UserDefaults`.
- **Find-only, no delete path** — the only action on a `PrivacyExposureFinding` is `ProtectionViewModel.revealInFinder(_:)` (`NSWorkspace.activateFileViewerSelecting`). There is no quarantine/delete capability anywhere in this feature, by design.
- `PrivacyScanLocation.defaultLocations` = Downloads/Documents/Desktop; `PrivacyScanLocation.iCloudDriveLocation()` resolves lazily (not a stored static) since `url(forUbiquityContainerIdentifier:)` can block briefly — only called when the user opts in via the iCloud toggle.
## MemoryTrendTracker (F-023)

`Halo/Core/Scanner/MemoryTrendTracker.swift` + `Halo/Features/Performance/MemoryTrendsSection.swift`

- `@MainActor final class MemoryTrendTracker: ObservableObject` — singleton `MemoryTrendTracker.shared`, started once via `MemoryTrendTracker.shared.start()` from `AppState.init()` (same pattern as `ScanScheduler.shared.start(appState:)`). Runs continuously regardless of whether the Performance view is visible — unlike `TopProcessesSection`'s view-lifetime timer, leak detection needs an uninterrupted sample history.
- **EXTENDS, not replaces**, the existing `ProcessMonitor` — adds `ProcessMonitor.AppRAMSample` + `func runningAppRAMSamples() -> [AppRAMSample]`, which reuses the same `proc_taskinfo` resident-size read as the Top Processes list but re-keys by **bundle ID** (via `NSRunningApplication`) instead of PID, and skips the CPU-delta bookkeeping F-023 doesn't need.
- Samples every **30 s**, rolling **2-hour** window per app (`AppMemoryHistory.samples: [MemorySample]`, ~240 samples/app at steady state).
- **Persistence:** JSON file at `Application Support/Halo/memoryTrendHistory.json` — **not** UserDefaults, because ~240 samples × several tracked apps grows past what a single plist should carry (UserDefaults is loaded entirely into memory as one plist; a dedicated file scales better). Not SQLite either — this codebase has no SQLite/CoreData dependency (see `AlertLog` for the same JSON-in-UserDefaults precedent this pattern extends to a file).
- **Leak detection — `func leakStatus(for:) -> MemoryLeakStatus`:** walks samples oldest→newest tracking a monotonic-growth "streak". Concrete thresholds (documented in-source and in `docs/FEATURE_ROADMAP.md`'s F-023 "As actually built"):
  - `significantDropFraction = 0.15` — a **>15% drop from the streak's local peak** resets the streak.
  - `maxSampleGapSeconds = 300` (5× the sample interval) — an observation gap bigger than this also resets the streak (Halo/the Mac was very likely asleep across it, so "monotonic" can't be claimed through it).
  - `leakWindowSeconds = 3600` — the surviving streak must span **more than 1 hour of real data** before the "Possible memory leak" badge shows. Because a streak can never outlast how long the app has actually been observed, this single check also satisfies "don't flag a just-launched app" — no separate guard needed.
  - Result is **always recomputed fresh** from persisted samples — never cached/persisted itself — so a stale flag can never survive a real RAM drop.
- **Alert:** `AlertManager.checkAppMemory(appName:bundleID:ramMB:)` — a **new** entry point (distinct from `evaluate()`) called after every 30 s sample round, with its own `lastFiredPerApp: [String: Date]` cooldown dictionary keyed by bundle ID so one app crossing the threshold doesn't suppress another's alert. Default threshold **2 GB**, user-configurable via `UserDefaults["memoryLeakAlertThresholdGB"]` (exposed as a `Stepper` in `MemoryTrendsSection`). New `AlertManager.AlertKind.appMemoryHigh` case; `AlertLog` icon `memorychip.fill` / color `.haloAmber`.
- **Restart:** `MemoryTrendTracker.restart(_:)` — `NSRunningApplication.terminate()` then, after a 1.5 s grace period (falling back to `forceTerminate()` if still running), `NSWorkspace.shared.openApplication(at:configuration:)` using the persisted `bundlePath`. **Always gated behind a `.confirmationDialog`** in `MemoryTrendsSection` (CLAUDE.md's "disruptive actions require confirmation" rule — terminating another app counts, even when the goal is to relaunch it), and only offered on apps the badge has flagged.
- `MemoryTrendsSection` — sub-section directly below `TopProcessesSection` in `PerformanceView`; per-app sparkline via Swift `Charts` (same `AreaMark`/`LineMark` pattern as `NetworkSparklineCard`), badge + "Restart App" button only on flagged rows, filters out sub-50 MB helper processes as noise.
## SMARTDiskMonitor (F-020)

`Halo/Core/Scanner/SMARTDiskMonitor.swift` + `Halo/Features/Files/DriveHealthSection.swift`

- `actor SMARTDiskMonitor` — read-only S.M.A.R.T./NVMe health reader. Surfaced as a **"Drive Health"** card in the Files → **Drive Speed** tab, below the volume picker (same tab as F-043, not Dashboard/Performance).
- **Primary data path is `diskutil info -plist <path>` (a `Process` shell-out), NOT raw IOKit.** On Apple Silicon, `IOServiceMatching("IOBlockStorageDriver")` only exposes aggregate I/O `Statistics` (no SMART data), and `IONVMeBlockDevice`/`IOAHCIBlockDevice` (what the existing P3-07 `DiskHealthMonitor` in Cleanup matches against) don't resolve to any service at all — confirmed by hand with a standalone IOKit probe, this is why P3-07's panel always shows "N/A" here.
- `IOServiceMatching("IONVMeController")` **does** work on Apple Silicon and is used only to recover the serial number (diskutil never reports one) — matched by "Model Number" against the model diskutil already gave us.
- **Gotcha — `MediaName` is empty when queried by mount path.** `diskutil info -plist /` (or any volume mount path) returns SMART data fine but an **empty string** for `MediaName`; it's only populated when diskutil is queried by the physical whole-disk BSD id (e.g. `disk0`). `scan(path:id:)` computes `bsdWholeDiskID` anyway (for display) and now falls back to a second diskutil query against it whenever the first `MediaName` is empty — without this, `model` (and therefore the IOKit serial lookup, which matches by model) would always be `nil`.
- **NVMe vs ATA:** reallocated/pending sector counts (ATA SMART attrs 5/197) are permanently `nil` — not a failed read, NVMe's Health Info Log has no equivalent concept. `AVAILABLE_SPARE`/`AVAILABLE_SPARE_THRESHOLD` and `MEDIA_ERRORS` are the NVMe analogs, surfaced instead. No manufacturer TBW-rating lookup table — NVMe's own `PERCENTAGE_USED` wear indicator is used directly for the lifespan-remaining bar (`100 - percentageUsed`).
- Every field diskutil/IOKit doesn't report renders **"Not available on this drive"** in the UI — never a zeroed or guessed value.
- `SMARTTemperatureHistory` — `@MainActor` singleton, rolling 24h sample store (max 288 samples @ 5-min cadence), persisted to `UserDefaults["haloSMARTTemperatureHistory"]`. Internal boot drive only — external drives aren't guaranteed to stay connected.
- `AppState.startSMARTMonitoring()` — one check at launch + a 300s timer against the boot volume (`path: "/"`); feeds `SMARTTemperatureHistory.record(celsius:)` and `AlertManager.evaluateSMART(model:healthLevel:)`. `diskutil info` is cheap but there's no reason to run it on the 2s metrics loop.
- `AlertManager.evaluateSMART` — fires `.diskSmartFailing` (1h cooldown) or `.diskSmartWarning` (24h cooldown); `.good`/`.unknown` never fire (an unreadable status isn't evidence of a problem).

---

## MenuBar Display Styles

`Halo/Features/MenuBar/MenuBarView.swift`

```swift
enum MenuBarDisplayStyle: String, CaseIterable, Identifiable {
    case icon             // Halo icon only (default)
    case textStats        // "CPU 42% · RAM 61%"
    case miniBar          // 4px capsule progress bars for CPU and RAM
    case dot              // coloured dot (green/amber/red) based on system pressure
    case custom           // User-defined format string with tokens
    case sessionCountdown // F-028: live Focus Session countdown — not user-selectable
}
```

- Persisted via `@AppStorage("menuBarDisplayStyle")` in `MenuBarIconView`
- `MiniProgressBar` — private 4px capsule progress indicator in `.miniBar` style
- **Custom format strings** (F-036): `@AppStorage("menuBarFormatString")` — user-editable template with 11 tokens:
  - `{cpu}`, `{ram}`, `{ram_used}`, `{ram_total}`, `{disk}`, `{disk_free}`, `{battery}`, `{net_down}`, `{net_up}`, `{health}`, `{temp}`
  - 5 presets: Minimal (`{cpu}%`), Standard (`CPU {cpu}% · RAM {ram}%`), Full, Network (`↓{net_down} ↑{net_up}`), Battery Focus
  - `MenuBarFormatRenderer.render(format:values:)` — replaces tokens with live values from `MenuBarTokenValues`
  - `MenuBarStyleSelector` — in-app editor with live preview, preset buttons, clickable token grid
- **`MenuBarDisplayStyle.selectable`** (F-028): `allCases` minus `.sessionCountdown` — the only list ever shown in a manual picker (Settings' segmented picker, `MenuBarStyleSelector`). `.sessionCountdown` is switched to automatically by `MenuBarIconView.effectiveStyle` whenever `FocusSessionManager.shared.isActive == true`, and reverts to the user's stored style the instant the session ends. Same "excluded from manual selection" pattern as `AppModule.reorderable` excluding the pinned `.dashboard`.

---

## Focus Session Manager (F-028)

`Halo/Core/FocusSessionManager.swift` + `Halo/Features/Dashboard/FocusSessionOverlayView.swift`

- `@MainActor final class FocusSessionManager: ObservableObject` — singleton `FocusSessionManager.shared`. Owns a 1 s countdown `Timer` + a 5 s sampling `Timer`.
- `func start(minutes:bundleIDsToHide:)` — hides (never quits) every running app whose bundle ID is in the list via `NSRunningApplication.hide()`; every hidden app is `unhide()`-d in `finish(early:)`, win or lose. The Dashboard's `FocusSessionCard` confirms with the user first, listing the exact apps that will be hidden, before calling `start`.
- Sampling reuses the existing `ProcessMonitor` actor (same one behind Performance → Top Processes) at `sortBy: .ram, limit: 3` every 5 s, tracking the session's peak-RAM process name/MB, plus `AppState.shared?.cpuUsage` for a peak-CPU read — the end-of-session summary (`FocusSessionSummary.digestText`) is built entirely from these real samples.
- On end: fires a `UNUserNotificationCenter` notification and appends to the existing `AlertLog` with `kindRaw: "focus"` — no parallel history store. Dashboard's `FocusHistorySection` reads `AlertLog.entries.filter { $0.kindRaw == "focus" }`.
- `FocusSessionOverlayController` — floating `NSPanel`, same non-activating/`.floating`-level pattern as `QuickActionPickerController`/`ClipboardQuickPickerController`. Unlike those pickers it does **not** hide on losing key status — it's meant to stay visible for the whole session. Its own close button calls `dismissOverlay()` (hides the panel only), never `endSession()`; the countdown keeps running in the menu bar and can be reopened via `reopenOverlay()`.
- `FocusSessionSettingsStore` (same file) — persists the "apps to hide" list (`[FocusAppConfig]`, JSON in `UserDefaults["focusSessionAppConfigs"]`) edited from the new Settings → Focus tab (`FocusSessionSettingsTab` in `OnboardingView.swift`).
- **Notification suppression — deliberately NOT implemented.** The original idea sheet said this feature should suppress macOS notification banners via `INFocusStatusCenter`. That API only lets an app report its *own* focus state for other apps to voluntarily respect; it cannot toggle system Focus/DND or silence other apps' notifications, and no public API can. `openSystemFocusSettings()` is the honest replacement — a one-click deep link (`x-apple.systempreferences:com.apple.Notifications-Settings.extension`) so the user turns on a Focus mode themselves. See the file-header comment in `FocusSessionManager.swift` for the full writeup.

---

## Shared singletons — AlertManager & ProcessMonitor

Both are `.shared` with a **private `init`**, matching `AlertLog.shared` beside them. The private
init is the point: it is what stops a fourth instance reappearing in the next feature branch.

**`AlertManager.shared`** — `Halo/Core/AlertManager.swift`
The `lastFired` cooldown dictionary is per-instance state, so a second `AlertManager` starts with
an empty one and the same alert fires twice inside its own cooldown window. Every `evaluate*`
entry point must reach the same instance for "once per day" to mean once per day.

`AlertKind.rawValue` is a **persisted format**, not an implementation detail: `AlertLog` writes it
to `UserDefaults`, and `AlertEntry.icon` / `.accentColor` switch on those exact strings. Adding a
case is fine; renaming one silently strips the icon and colour from every alert already in a
user's history. **A new case needs a matching arm in both `AlertEntry.icon` and
`AlertEntry.accentColor`** — otherwise the alert renders as a generic bell. `HaloTests` enforces
this (`AlertManagerTests`).

**`ProcessMonitor.shared`** — `Halo/Core/Scanner/ProcessMonitor.swift`
One CPU baseline for the whole app. Per-caller instances each kept their own ~600-entry
`previousCPUInfo`, reported 0 % CPU on their first call (no baseline to diff against), and made
two surfaces quote different CPU numbers for the same process because their sampling windows
differed.

Three things in this actor are load-bearing — do not "tidy" them away:

- **The 1 s coalescing window.** Sharing one instance means two callers can land milliseconds
  apart. Without the cache the second call computes its CPU delta over a near-zero `elapsed` and
  every process reads ~0 %. The window is well under the fastest real caller (the 3 s Top
  Processes timer), so that caller still re-samples every tick.
- **`previousCPUInfo` is rebuilt, not mutated.** It used to only ever gain entries, so it kept a
  row for every PID the app had ever seen and grew without bound.
- **The `total >= previous` guard.** macOS recycles PIDs, so a slot can come back pointing at a
  younger process with a smaller cumulative counter. `total - previous` is `UInt64` subtraction,
  which **traps on underflow** — an outright crash. A shared instance holds its baseline for the
  whole app lifetime, so it meets PID reuse far more often than a per-view instance did.

One `proc_pidinfo()` per PID per sample. The previous version called it twice — once to read the
process, once to record the CPU snapshot — doubling the syscall count of every sample.

---

## Entitlements

| File | Sandbox | When |
|------|---------|------|
| `Halo-Debug.entitlements` | **OFF** | Debug builds — required for global NSEvent monitor |
| `Halo.entitlements` | **ON** (with `~/Library` exceptions) | App Store / release |
| `HaloWidget.entitlements` | **ON** | Widget extension always |

All three entitlement files include `com.apple.security.application-groups = [R7S39UR27F.group.com.halo.mac]`,
and **all three must keep it** — `scripts/audit-entitlements.sh` enforces this. See gotcha 27.

---

## Modules Status

| Module | View | ViewModel | Scanner | Tests |
|--------|------|-----------|---------|-------|
| Dashboard | ✅ | AppState | SystemMonitor | — |
| Cleanup | ✅ | CleanupViewModel | FileSystemScanner | — |
| Cleanup (Browsers) | ✅ | BrowserCleanerViewModel | BrowserCleanerScanner | — |
| Protection | ✅ | ProtectionViewModel | SignatureDatabase ✅ | — |
| Protection | ✅ | ProtectionViewModel | SignatureDatabase ✅ + PrivacyExposureScanner ✅ | — |
| Performance | ✅ | PerformanceViewModel | SystemMonitor + LoginItemScanner | — |
| Applications | ✅ | ApplicationsViewModel | AppScanner | — |
| Files (SpaceLens) | ✅ | SpaceLensViewModel | — | — |
| Files (Duplicates) | ✅ | DuplicateFinderViewModel | DuplicateDetector | ✅ |
| Files (Drive Speed) | ✅ | DriveSpeedViewModel | DriveSpeedTester | ✅ |
| Files (Similar Photos) | ✅ | SimilarPhotosViewModel | PerceptualDuplicateDetector | — |
| Files (iCloud Drive) | ✅ | ICloudDriveViewModel | ICloudDriveScanner | — |
| Files (Drive Speed) | ✅ | DriveSpeedViewModel | DriveSpeedTester + SMARTDiskMonitor (F-020) | ✅ |
| Clipboard | ✅ | ClipboardViewModel | ClipboardMonitor | ✅ |
| Actions | ✅ | ActionsViewModel | ActionRunner + ActionLibrary | — |
| Ports | ✅ | PortManagerViewModel | PortScanner | — |
| Menu Bar | ✅ | MenuBarManager | SystemMonitor | — |
| Smart Scan | ✅ | ScanScheduler | ScanCoordinator | — |
| Onboarding / Settings | ✅ | @AppStorage | — | — |
| Widget | ✅ | HaloProvider | — | — |
| Alert History | ✅ | AlertLog | AlertManager | — |
| Report Export | ✅ | ReportGenerator | — | — |
| Siri Shortcuts | ✅ | HaloShortcutsProvider | 8 AppIntents | — |
| Focus Session | ✅ | FocusSessionManager | ProcessMonitor (reused) | — |
| Dashboard — App Usage Insights | ✅ | AppUsageTracker | AppUsageTracker | — |
| Performance (Memory Trends) | ✅ | MemoryTrendTracker (self-published) | ProcessMonitor.runningAppRAMSamples() | — |
| Lucky Draw | ✅ | LuckyDrawViewModel + LuckyDrawStore | DrawEngine + SpinnerAnimator | ✅ |
| Lethe (F-052) | ✅ | LetheManager | LetheRelayClient + LetheCrypto | ✅ |
| Messages — SMS console (F-044) | ✅ | SMSConsoleViewModel | SMSSyncClient + FirebaseRTDBClient (REST) | ✅ (stubbed network) |
| Expenditure (F-048) | ✅ | ExpenditureViewModel | TransactionParser + TransactionPipeline | ✅ |
| Clipboard Sync (F-045) | ✅ | ClipboardSyncService | FirebaseRTDBClient (REST) + CryptoService | ✅ |
| Context files / RAG (F-047 Ph.3) | ✅ | RAGContextViewModel | RAGService + RAGVectorStore | ✅ |

---

## project.pbxproj UUIDs (do not change)

| UUID | What it is |
|------|-----------|
| `000000000000000000002000` | HaloWidget.appex file ref |
| `000000000000000000002002` | HaloWidgetBundle.swift file ref |
| `000000000000000000002003` | HaloWidget.swift file ref |
| `000000000000000000002017` | WidgetKit.framework file ref |
| `000000000000000000002018` | WidgetKit.framework in Frameworks (main app) |
| `000000000000000000002019` | HaloSharedData.swift in Sources (Widget) |
| `000000000000000000002020` | HaloSharedData.swift file ref |
| `000000000000000000002021` | HaloSharedData.swift in Sources (Main) |
| `000000000000000000002022` | Shared group |
| `4001` / `4002` | signatures.json file ref / resource build file |
| `4003` / `4004` | SignatureDatabase.swift file ref / sources build file |
| `4005` / `4006` | ScanScheduler.swift file ref / sources build file |
| `4007` / `4008` | LoginItemScanner.swift file ref / sources build file |
| `4009` / `4010` | AppScanner.swift file ref / sources build file |
| `4011` / `4012` | AlertLog.swift file ref / sources build file |
| `4013` / `4014` | ReportGenerator.swift file ref / sources build file |
| `8171` / `8172` | AsyncTimeout.swift file ref / sources build file |
| `8201` / `8202` | LetheModels.swift file ref / sources build file |
| `8203` / `8204` | LetheCrypto.swift file ref / sources build file |
| `8205` / `8206` | RoomKeyStore.swift file ref / sources build file |
| `8207` / `8208` | LetheInviteLink.swift file ref / sources build file |
| `8209` / `8210` | LetheRelayClient.swift file ref / sources build file |
| `8211` / `8212` | LetheManager.swift file ref / sources build file |
| `8213` / `8214` | LetheView.swift file ref / sources build file |
| `8215` / `8216` | LetheSheets.swift file ref / sources build file |
| `5001` | Sentry in Frameworks build file |
| `5002` | XCSwiftPackageProductDependency (Sentry) |
| `5003` | XCRemoteSwiftPackageReference (sentry-cocoa) |
| `6001` / `6002` | ActionModels.swift file ref / sources build file |
| `6003` / `6004` | ActionLibrary.swift file ref / sources build file |
| `6005` / `6006` | ActionRunner.swift file ref / sources build file |
| `6007` / `6008` | QuickActionPickerView.swift file ref / sources build file |
| `6009` / `6010` | ActionsView.swift file ref / sources build file |
| `6011` / `6012` | CustomActionEditor.swift file ref / sources build file |
| `8001` / `8002` | PortScanner.swift file ref / sources build file |
| `8003` / `8004` | PortManagerView.swift file ref / sources build file |
| `8005` / `8006` | PortManagerViewModel.swift file ref / sources build file |
| `8007` / `8008` | DownloadsView.swift file ref / sources build file |
| `8009` / `8010` | DownloadsViewModel.swift file ref / sources build file |
| `8011` / `8012` | CelebrationOverlay.swift file ref / sources build file |
| `8013` / `8014` | CodeBeautifierView.swift file ref / sources build file |
| `8015` / `8016` | CodeTheme.swift file ref / sources build file |
| `8017` / `8018` | SyntaxHighlighter.swift file ref / sources build file |
| `8019` / `8020` | IdleAppMonitor.swift file ref / sources build file |
| `8021` / `8022` | IdleAppsSection.swift file ref / sources build file |
| `8023` / `8024` | SnippetManager.swift file ref / sources build file |
| `8025` / `8026` | SnippetEditorView.swift file ref / sources build file |
| `8027` / `8028` | SnippetListSection.swift file ref / sources build file |
| `8029` / `8030` | ActionShareManager.swift file ref / sources build file |
| `8031` / `8032` | SecurityPostureScanner.swift file ref / sources build file |
| `8043` / `8044` | SMARTDiskMonitor.swift file ref / sources build file |
| `8045` / `8046` | DriveHealthSection.swift file ref / sources build file |
| `8053` / `8054` | TimeMachineMonitor.swift file ref / sources build file |
| `8055` / `8056` | BackupHealthCard.swift file ref / sources build file |
| `8063` / `8064` | BrowserCleanerScanner.swift file ref / sources build file |
| `8065` / `8066` | BrowserCleanerView.swift file ref / sources build file |
| `8073` / `8074` | MetricsHistory.swift file ref / sources build file |
| `8075` / `8076` | WeeklyDigestGenerator.swift file ref / sources build file |
| `8077` / `8078` | HealthTrendCard.swift file ref / sources build file |
| `8083` / `8084` | PrivacyExposureScanner.swift file ref / sources build file |
| `8085` / `8086` | PrivacyPatternDatabase.swift file ref / sources build file |
| `8087` / `8088` | privacy-patterns.json file ref / resource build file |
| `8093` / `8094` | NetworkTrafficMonitor.swift file ref / sources build file |
| `8095` / `8096` | NetworkTrafficSection.swift file ref / sources build file |
| `8097` / `8098` | tracker-domains.json file ref / resource build file |
| `8103` / `8104` | AppUsageTracker.swift file ref / sources build file |
| `8105` / `8106` | AppUsageInsightsSection.swift file ref / sources build file |
| `8113` / `8114` | MemoryTrendTracker.swift file ref / sources build file |
| `8115` / `8116` | MemoryTrendsSection.swift file ref / sources build file |
| `8123` / `8124` | PerceptualDuplicateDetector.swift file ref / sources build file |
| `8125` / `8126` | SimilarPhotosView.swift file ref / sources build file |
| `8133` / `8134` | FocusSessionManager.swift file ref / sources build file |
| `8135` / `8136` | FocusSessionOverlayView.swift file ref / sources build file |
| `8143` / `8144` | ICloudDriveScanner.swift file ref / sources build file |
| `8145` / `8146` | ICloudDriveView.swift file ref / sources build file |
| `8153` / `8154` | PermissionAuditor.swift file ref / sources build file |
| `8163` / `8164` | ShellReader.swift file ref / sources build file |
| `8181` / `8182` | DrawModels.swift file ref / sources build file |
| `8183` / `8184` | DrawEngine.swift file ref / sources build file |
| `8185` / `8186` | SpinnerAnimator.swift file ref / sources build file |
| `8187` / `8188` | LuckyDrawStore.swift file ref / sources build file |
| `8189` / `8190` | LuckyDrawViewModel.swift file ref / sources build file |
| `8191` / `8192` | SpinnerWheelView.swift file ref / sources build file |
| `8193` / `8194` | RosterPanelView.swift file ref / sources build file |
| `8195` / `8196` | DrawResultOverlay.swift file ref / sources build file |
| `8197` / `8198` | LuckyDrawView.swift file ref / sources build file |
| `8199` / `8200` | LuckyDrawTests.swift file ref / sources build file (HaloTests) |
| `8217` / `8218` | RosterImport.swift file ref / sources build file |
| `8219` / `8220` | LuckyDrawSound.swift file ref / sources build file |
| `8221` / `8222` | DrawSequenceOverlay.swift file ref / sources build file |
| `9001` / `9002` | GetHealthScoreIntent.swift file ref / sources build file |
| `9003` / `9004` | GetCPUUsageIntent.swift file ref / sources build file |
| `9005` / `9006` | GetBatteryHealthIntent.swift file ref / sources build file |
| `9007` / `9008` | GetDiskSpaceIntent.swift file ref / sources build file |
| `9009` / `9010` | RunSmartScanIntent.swift file ref / sources build file |
| `9011` / `9012` | RunActionIntent.swift file ref / sources build file |
| `9013` / `9014` | GetClipboardHistoryIntent.swift file ref / sources build file |
| `9015` / `9016` | ExportReportIntent.swift file ref / sources build file |
| `9017` / `9018` | HaloShortcutsProvider.swift file ref / sources build file |

---

### Reserved ID blocks — claim one before adding a file

> **v2.5 note:** files added with `scripts/add_source_files.rb` (the xcodeproj gem) get **random** 24-hex ids, which cannot collide; the reserved blocks below matter only for ids you assign **by hand**. v2.5 added ~35 files this way and claimed no block. Do not hand-merge `project.pbxproj` after a conflict — its sorted blocks interleave and a wrong merge silently drops a file from Sources; take one side and re-add files with the script (the xcodeproj gem ships inside Homebrew's fastlane: `GEM_PATH=/opt/homebrew/Cellar/fastlane/*/libexec`).

Object IDs in `project.pbxproj` are written zero-padded to 24 characters
(`000000000000000000008163`); the table above abbreviates them to the last four
digits. Every new source file needs **two** — a `PBXFileReference` and a
`PBXBuildFile` — and they must be unique across the whole project.

Duplicate IDs **fail quietly**. Xcode does not error on two objects sharing an ID;
it resolves the ID to one of them, and the other file silently drops out of its
Sources phase. The symptom arrives later as a missing symbol with nothing obvious
connecting it to the project file.

That already happened once: #21, #13 and #9 each independently picked `8031`/`8032`
for three different scanners, because each branched off `main` and took "the next
free pair" without seeing the others. **Pick from a free block below and add your row
before writing the file** — the table is the only thing that makes a claim visible to
a branch that has not merged yet.

| Block | Owner | Status |
|-------|-------|--------|
| `8001`–`8030` | shipped features (see the table above) | taken |
| `8031`–`8032` | F-019 Security Posture (#21) | claimed |
| `8043`–`8046` | F-020 S.M.A.R.T. Disk Health (#20) | claimed |
| `8053`–`8056` | F-022 Time Machine Monitor (#16) | claimed |
| `8063`–`8066` | F-024 Browser Cleaner (#15) | claimed |
| `8073`–`8078` | F-029 Weekly Digest (#11) | claimed |
| `8083`–`8088` | F-018 Privacy Exposure Scanner (#18) | claimed |
| `8093`–`8098` | F-017 Network Traffic Monitor (#17) | claimed |
| `8103`–`8106` | F-021 App Usage Analytics (#10) | claimed |
| `8113`–`8116` | F-023 Memory Leak Tracker (#13) | claimed — moved off `8031` |
| `8123`–`8126` | F-025 Duplicate Photos (#19) | claimed |
| `8133`–`8136` | F-028 Focus Session (#14) | claimed |
| `8143`–`8146` | F-030 iCloud Drive Analyzer (#12) | claimed |
| `8153`–`8154` | F-016 Permission Auditor (#9) | claimed — moved off `8031` |
| `8163`–`8164` | `ShellReader` (Phase 0 / P0.2) | claimed |
| `8171`–`8172` | `AsyncTimeout` (Phase 0 / P0.5) | claimed |
| `8181`–`8200` | F-051 Lucky Draw Spinner Wheel | claimed |
| `8201`–`8216` | F-052 Lethe ephemeral chat | claimed |
| `8217`–`8224` | F-051 Lucky Draw follow-up pass (import, sound, draw-N) | claimed |
| `8225`–`8244` | F-053 Lucky Draw Avatars (spec `docs/specs/F-053-lucky-draw-avatars.md`; PR #54 added its files with `add_source_files.rb` → random ids, so this block is unused unless ids are hand-assigned) | claimed |
| `8245`–`8264` | F-054 Build Artifact Cleaner (`docs/specs/F-054-build-artifact-cleaner.md`; built with `add_source_files.rb` → random ids, so this block is unused unless ids are hand-assigned) | claimed |
| `8265`–`8284` | F-054 v2.6 build — pane, view model, tests (added with `add_source_files.rb` → random ids; unused unless ids are hand-assigned) | claimed |
| `8285`+ | — | **free — take the next block from here** |

Auditing the whole batch for collisions:

```bash
git show main:Halo.xcodeproj/project.pbxproj | grep -oE '\b[0-9A-F]{24}\b' | sort -u > /tmp/main-ids
for b in $(git branch --no-merged main --format='%(refname:short)'); do
  git show "$b":Halo.xcodeproj/project.pbxproj 2>/dev/null \
    | grep -oE '\b[0-9A-F]{24}\b' | sort -u \
    | comm -13 /tmp/main-ids - | sed "s|$| $b|"
done | sort > /tmp/pbx-claims
awk '{print $1}' /tmp/pbx-claims | uniq -d | while read id; do
  branches=($(grep "^$id " /tmp/pbx-claims | awk '{print $2}'))
  # Inherited, not claimed twice: if the branches share an ancestor that already
  # carries the ID, they are all looking at one object.
  base=$(git merge-base --octopus $branches 2>/dev/null)
  if [ -n "$base" ] && git show "$base":Halo.xcodeproj/project.pbxproj 2>/dev/null \
       | grep -q "$id"; then
    continue
  fi
  echo "$id  <-  ${branches[*]}"
done
```

Silence means no collisions. Anything printed is claimed by more than one
unmerged branch, and the line names them.

`--no-merged main` is load-bearing: without it the scan also reports branches that
merely share lineage — `feature/upcoming-features` descends from the already-merged
`feature/f-043-drive-speed-test`, so they hold eight IDs in common quite legitimately.
A check that prints eight false positives every run is one people learn to ignore.

The `merge-base --octopus` step is there for the same reason, one level up. A Phase 0
branch that adds a file and is then *merged* into feature branches puts its IDs on all
of them legitimately — P0.5 (`AsyncTimeout`, `8171`/`8172`) is merged into both #17 and
#19, so a naive scan reports a three-way collision on a single object. Checking whether
the claimants share an ancestor that already carries the ID tells inheritance from a
genuine double-claim. Two branches that independently picked the same ID have no such
ancestor, so real collisions still print.

---

## PortScanner

`Halo/Core/Scanner/PortScanner.swift`

- `actor PortScanner` — parses `lsof -iTCP -sTCP:LISTEN -P -n` and `lsof -iUDP -P -n`
- `func scan() async -> [PortEntry]` — returns deduplicated, port-sorted list
- `func killProcess(pid:force:) async -> (Bool, String)` — sends SIGTERM or SIGKILL
- Process path resolution via `ps -p <pid> -o comm=`
- `PortEntry` model: `pid`, `processName`, `processPath`, `port`, `protocolType`, `state`, `friendlyName`
- `NamedPort` model: user-assigned `port → name` mapping, persisted to `UserDefaults["haloNamedPorts"]`
- `KillSignalPreference` enum: `.ask` / `.sigterm` / `.sigkill`, persisted to `UserDefaults["haloKillSignalPref"]`

---

## NetworkTrafficMonitor (F-017)

`Halo/Core/Scanner/NetworkTrafficMonitor.swift` + `Halo/Features/Performance/NetworkTrafficSection.swift`

- `actor NetworkTrafficMonitor` — read-only per-process network visibility, surfaced as a collapsible sub-section inside the existing Network card in the Performance module (`NetworkDetailSection.swift`).
- **Honesty constraint (do not weaken):** no public macOS API — sandboxed or not, short of a Network Extension / `NEFilterDataProvider` entitlement Halo does not have — reveals the DNS hostname or TLS SNI a process actually requested. `lsof`/`proc_pidinfo` only expose the raw remote IP:port.
  - Real: open outbound sockets via `lsof -i -n -P` (only `local->remote` rows kept — LISTEN/connectionless UDP filtered out); real per-app byte totals via `nettop -P -L 1 -J bytes_in,bytes_out`.
  - Best-effort, never fabricated: reverse DNS via `getaddrinfo` + `getnameinfo(..., NI_NAMEREQD)`, cached (capped dict, oldest-evicted) so the same IP is never re-resolved every 2 s tick. `resolvedHost` is `nil` — never a guess — when resolution fails. UI column is literally labeled "Remote Host (best-effort)".
  - `isSuspicious` only set when a hostname **actually resolved** and matched `tracker-domains.json` (40 bundled ad/analytics/telemetry domains, same JSON pattern as `signatures.json` but no update endpoint yet). An unresolved IP is never flagged.
- **Join key is `pid`, not `processName`** — `lsof`'s COMMAND column and `nettop`'s process-name column truncate the same process's name to different lengths (verified live: `lsof` shows `Google` for a Chrome helper pid that `nettop` shows as `Google Chrome H`). Matching by name string silently drops real data; `AppNetworkTotal.pid` is the only reliable shared key.
- `func snapshot() async -> NetworkTrafficSnapshot` — connections + appTotals + topTalker, fetched concurrently (`async let`) then reverse-DNS-annotated per unique IP.
- `NetworkTrafficSection` — `@State private var monitor`, polls every 2 s via its own `Task` while `isExpanded`; filter by app name; sort `.recency` / `.app` / `.traffic` (joined via `appTotal(for: pid)`).
- Models in `Models.swift`: `NetworkConnectionEntry`, `AppNetworkTotal` (keyed by `pid`), `NetworkTrafficSnapshot`.
## AppUsageTracker (F-021)

`Halo/Core/AppUsageTracker.swift` + `Halo/Features/Dashboard/AppUsageInsightsSection.swift`

- `@MainActor final class AppUsageTracker: ObservableObject` — singleton `AppUsageTracker.shared`, same singleton style as `AlertLog`
- **Hard honesty limitation (do not paper over this):** there is no macOS API a third-party app can use to read OS-level Screen Time history. `FamilyControls`/`ManagedSettings` are parental-control frameworks gated behind an entitlement Halo does not have. This tracker only ever knows about time it personally observed **while Halo itself was running** — if the Mac was asleep or Halo wasn't launched, that time is not counted, never estimated or backfilled. Every UI surface says "Based on time Halo has been running."
- Data source: `NSWorkspace.didActivateApplicationNotification` (same event `IdleAppMonitor` (F-039) already observes for its own purpose) for exact context-switch counts, plus a single repeating **30 s timer** as the source of truth for all durations (`observedRunningSeconds` for every running regular app, `foregroundSeconds` + one RAM sample for whichever app is frontmost at each tick).
- **Why tick-based, not elapsed-since-activation:** a suspended `Timer` doesn't fire during sleep, so a Mac asleep for 5 hours with an app frontmost correctly adds zero foreground hours. Elapsed-time math (`Date().timeIntervalSince(activatedAt)`) would incorrectly count the whole sleep duration as usage.
- RAM sampling reuses the same `ps -p <pid> -o rss=` technique as `IdleAppMonitor`'s `getProcessRAM`.
- Persists `[AppUsageRecord]` (one record per app per day) as JSON to `UserDefaults["haloAppUsageHistory"]`, pruned to a rolling **14-day** window (7 days for the headline chart/background-hogs, 14 so a week-over-week comparison is possible once there's enough history — same cap-and-persist pattern as `AlertLog`, just date-windowed instead of count-capped).
- `func topApps(limit:) -> [AppUsageSummary]` — top apps by foreground time, past 7 days
- `func backgroundHogs(minObservedHours:maxForegroundRatio:) -> [BackgroundHogApp]` — apps observed running 8h+ with near-zero foreground ratio
- `func contextSwitchesPerHour() -> Double?` — `nil` until ≥1 hour of real history exists (avoids a wild rate from a few minutes of data)
- `func weekOverWeekChange() -> WeekOverWeek?` — `nil` until Halo has observed ≥14 days (otherwise "last week" would be silently zero and show a fake +100%)
- `enabledDefaultsKey = "haloAppUsageTrackingEnabled"` — off by default, same opt-in convention as `enableAnalytics`; toggle lives in Settings → General → Privacy (`OnboardingView.swift`'s `SettingsView`)
- `startIfEnabled()` called once from `HaloApp`'s `.task`; `setTrackingEnabled(_:)` called from the Settings toggle to start/stop live
- `AppUsageInsightsSection` — expandable `HaloCard` on the Dashboard below `HealthAndMetrics()`: `Charts` `BarMark` bar chart of top 5 apps, Background Hogs list, context-switching + week-over-week stat tiles; shows a disabled/collecting-data state when tracking is off or there's no data yet

---

## Siri Shortcuts / App Intents (F-042)

`Halo/Intents/`

- 8 `AppIntent` structs + 1 `AppShortcutsProvider`, compiled into the main app target
- Intents read live metrics from `AppState.shared` (set by HaloApp on launch)
- `HaloShortcutsProvider` registers all 8 intents with Siri phrases for voice invocation

### Intent catalog

| Intent | File | Input | Output |
|--------|------|-------|--------|
| GetHealthScoreIntent | `GetHealthScoreIntent.swift` | — | `Int` (0–100) |
| GetCPUUsageIntent | `GetCPUUsageIntent.swift` | — | `Double` (%) |
| GetBatteryHealthIntent | `GetBatteryHealthIntent.swift` | — | `String` (summary) |
| GetDiskSpaceIntent | `GetDiskSpaceIntent.swift` | — | `String` (summary) |
| RunSmartScanIntent | `RunSmartScanIntent.swift` | — | `String` (result) |
| RunActionIntent | `RunActionIntent.swift` | `HaloAction` entity | `String` (output) |
| GetClipboardHistoryIntent | `GetClipboardHistoryIntent.swift` | `count: Int` (1–10) | `[String]` |
| ExportReportIntent | `ExportReportIntent.swift` | — | `IntentFile` (PDF) |

### Key types

- `HaloAction: AppEntity` — wraps `ActionItem.stableKey` as ID for Shortcuts discovery
- `HaloActionQuery: EntityQuery` — provides `suggestedEntities()` from `ActionLibrary.shared.actions`
- `IntentError` — shared error enum: `.appNotRunning`, `.reportGenerationFailed`, `.actionNotFound`
- `AppState.shared: AppState?` — static reference set by HaloApp for intents to access live metrics

---

## Lucky Draw (F-051)

`Halo/Core/LuckyDraw/` + `Halo/Features/LuckyDraw/` + `CelebrationType.luckyDrawWinner`

- New sidebar module `AppModule.luckyDraw` (in `reorderable`, so the user places it).
  Add any number of names, spin, reveal one winner. Halo's first purely social surface:
  no scanning, no system access, **no network and no `Process`** anywhere in it.
- **`DrawEngine` picks the winner before the wheel moves.** `SystemRandomNumberGenerator`
  chooses the index, then the wheel animates to a pre-computed angle. Simulating friction
  and reading off whatever lands under the pointer would make the distribution a property
  of the physics code — much harder to prove uniform, trivially skewed by one rounding
  bug. The in-app **Fairness** popover states this; keep the two in agreement.
  `DrawEngine.segmentIndex(atAngle:count:)` is the *single* definition of "what is under
  the pointer" and is used by both the renderer and the tests — the 0°/360° seam bug
  hides in that arithmetic, and `LuckyDrawTests` checks every entry count 1…500.
- **`SpinnerAnimator` is pure functions of elapsed time** — angle, velocity, wind-up,
  phase. Nothing in the render pass holds frame-to-frame state, which is why the ratchet
  pointer can never drift out of sync with the wheel: its deflection is a closed-form
  damped oscillation of *time since the last segment boundary*, derived from the current
  angle and velocity, not an integrated spring.
- **Decay exponent is `3.4`, and that number is tuned, not arbitrary.** The spec started
  at 4.2; at 4.2 the final 0.8 s falls to ~2 °/s and reads as a frozen app rather than
  as suspense. `SpinnerAnimatorTests` pins the last second into a 12–90 °/s band.
- **`SegmentPalette` brightness is load-bearing.** Fills sweep the arc Halo's own accent
  gradient already travels (blue ≈210° → violet ≈276°) with brightness alternating
  **0.56 / 0.40**; neighbours separate on luminance parity, not hue. The first cut used
  0.32/0.24 to sit politely on `haloSurface` and the wheel read as unfinished — near-black
  wedges with no colour in them. Cyan is deliberately outside the range: at these
  brightnesses it is the one Halo hue that puts the label contrast at risk. Because every
  fill is built to carry **one** near-white label colour, `SegmentPaletteTests` fails the
  build if any fill drops below 4.5:1 against it.
- **Retired ≠ excluded ≠ deleted.** `isRetired` (won this round, cleared by Put back or
  Reset) and `isExcluded` (user silenced them) are independent flags; nothing the user
  typed is ever destroyed by the app's own mechanics.
- **Put back keeps its row in the log.** `DrawResult.wasReturned` is set and the entry
  becomes eligible again — the log is a record of *draws*, not a mirror of the retired
  set, and erasing the row would quietly rewrite the history of the round. **Reset draw**
  is the only thing that clears the log, and it leaves exclusions alone. All three
  mutations live on `DrawRoster` (a value type) rather than in the store, so they are
  tested without going near Application Support.
- Persisted as JSON at `Application Support/Halo/luckyDraw.json` (the `MemoryTrendTracker`
  precedent, not `AlertLog`'s UserDefaults one). A file that fails to decode is **moved to
  `luckyDraw.corrupt.json`**, never overwritten — it is the user's typed data.
- **The Space shortcut is `nil` while the name field has focus.** Otherwise typing
  "Anna Maria" spins the wheel mid-word.
- Confetti reuses `CelebrationManager` — one engine, one `enableCelebrations` toggle.
  `CelebrationManager.focusPoint` was added for it: the overlay spans the whole window,
  so without a focus the poppers fire from the window's corners and half the confetti
  lands behind the sidebar. `LuckyDrawView` reports the wheel centre up through a
  `PreferenceKey`.
- Reduced Motion (`@Environment(\.accessibilityReduceMotion)`) gets a **different
  presentation, not a shortened spin**: the wheel does not rotate at all, the winning
  segment is highlighted, and the card fades in without scale, blur, stagger, shockwave
  or confetti.

### Follow-up pass (the six items the first pass left unbuilt)

- **`RosterImport` is pure.** It decides what a paste or a dropped file *means* and which
  labels are duplicates, with no store or view in sight. `.csv` with several rows takes
  the **first column** of each row (quote-aware); a single row is a comma list like a
  paste; **no header row is guessed at and dropped** — silently discarding something the
  user may have meant is worse than one chip to delete. Duplicates compare the
  **stored** (60-char-truncated) form, case/accent/whitespace-insensitively, and the
  *repeat* is the duplicate, not the first occurrence. The roster panel *classifies
  first, adds second* (`prepareImport` → `commitImport`) and asks Keep both / Skip
  duplicates (FR-4) — nothing is ever merged silently.
- **Adding a field to `DrawRoster` needs `decodeIfPresent`.** `loadFromDisk()` answers
  *any* decode failure by moving the whole file to `luckyDraw.corrupt.json` and starting
  empty, so a synthesized decoder meeting a missing `soundEnabled` would have sent every
  existing user's rosters to the corrupt backup. `DrawRoster.init(from:)` defaults every
  later-added field, and `DrawRosterPersistenceTests` decodes a file written *before* the
  field existed. Do the same for the next field.
- **Draw N in a row = `DrawSequence`** (pure). Winners within a run are drawn **without
  replacement regardless of Retire-winners**; N is clamped to 2…10 and to the number
  eligible. **Stop never interrupts a spin already turning** (FR-18 — that would invite
  "re-roll until I like it"); it only prevents the next spin. One winners-list card at
  the end, not N reveals.
- **Sound (D9) is opt-in, per roster, default off — the first audio Halo makes.** The
  cues are *synthesised in code* (`SoundSynth`): no bundled asset, deterministic, so
  tests assert non-silent / non-clipping / decays-to-silence and a valid WAV. Tick times
  are computed up front from the plan (`RatchetSchedule`) by sampling the pure
  `SpinnerAnimator` angle and detecting `segmentIndex` changes, capped at **20/s**;
  nothing couples to the audio clock. After the last boundary the wheel only creeps
  *inside* the winning segment, so the ratchet legitimately falls silent before the wheel
  stops. Reduced Motion gets the chime but no ticks (the wheel does not turn).
- **Keyboard (FR-17):** ⌘N new roster, ⌘⇧R reset (opens the *same confirmation* as the
  button — a shortcut is not a reason to skip "this clears the log"), Esc dismisses the
  result, ⌫ removes the selected chip. ⌫ is a hidden `.keyboardShortcut(.delete)` button
  that is **disabled whenever any text field has focus** — including the roster-rename
  field, via `externalFieldActive` — so Backspace keeps deleting characters.
- **What is verified and what is not.** Unit-tested: import/duplicates/CSV/encodings,
  sequences (incl. end-to-end distinct winners via the real engine), migration,
  duplication, tick scheduling, synthesis, WAV. Rendered offscreen and inspected:
  the whole screen, roster panel, winners overlay (`LuckyDrawRenderingTests`;
  `HALO_RENDER_DIR` writes PNGs). **Not verified in a running app:** the drop gesture,
  the ⌫/⌘N/⌘⇧R key paths, the double- vs single-tap on chips, and — because nothing here
  can be heard — that the cues *sound* right. `docs/MANUAL_TEST_PLAN.md` §20.2 lists them.

## Mobile (F-049 / F-050) — `ios/` and `android/`

`ios/HaloShareKit` (SwiftPM) + `ios/HaloMobile` (SwiftUI app, generated by XcodeGen from `project.yml`) and `android/haloshare` (pure Kotlin/JVM) + `android/app` (Compose). Contract: `docs/HALOSHARE_PROTOCOL.md`; requirements and verification records: `docs/specs/F-049-F-050-mobile-requirements.md`; run instructions: `ios/README.md`, `android/README.md`.

- **The cloud features are NOT started** (SMS, clipboard, QR pairing): they need F-044's `Halo/Core/Cloud`, which is not on the integration line. The apps label them "Not yet".
- **Test against an *independent* HTTP client, not only your own.** The desktop server answered `400` to any upload not sent the way URLSession happens to send it, and Halo-to-Halo tests could never see it. `curl`, raw sockets (one-write *and* two-write shapes), and the other platform's implementation are part of every suite.
- **Never decide containment with `standardizedFileURL`.** It strips `/private` only for paths that *exist*; the destination dir does and the not-yet-written file doesn't, so the check failed and every file was saved as `"file"`. Build the path component by component and compare prefixes as plain strings (`SafeFileName`, `ShareFileName`).
- **A cancel notification must not use an API that throws when the Task is cancelled.** `session.data(for:)` from inside a cancelled Task throws immediately, so `POST /cancel` never left the device. Use a completion-handler data task.
- **Loopback is too fast to cancel a real upload** (100 MB in ~0.1 s). Test cancellation against a receiver that stops reading (`StallingReceiver`), never a race.
- **`.gitignore` has a blanket `Packages/` rule** (SwiftPM checkouts). A package at `ios/Packages/…` is silently untracked — which is why the Kit lives at `ios/HaloShareKit`.
- **Receivers refuse more than was approved (`413`) and drop silent connections after an idle timeout —
  but the timer is paused while the user is deciding.** Desktop, iOS kit and Android all cap `Content-Length`
  to the announced size. The iOS idle watchdog once cut a connection during a >60 s consent; both desktop
  and iOS now pause it around the consent handler (`slowConsentIsNotCut` tests, all three platforms).
- **HaloShare sessions expire (default 10 min idle, none in flight).** Desktop, iOS kit and Android all sweep
  lazily (on prepare/upload) and on a timer; an expired incomplete session is reported as cancelled so the UI
  and the Mac's power assertion are released. Desktop session state is mutated through
  `activeSessions[id]?` — never a copy held across an `await` — after a copy-and-write-back lost one file's
  completion when two files of a session uploaded at once (`concurrentUploadsAreBothRecorded`).
- **Lethe**: a received message is never `isOwn` (a handle is a free-text label; own sends are recorded by
  `msgId` in `send`, so the relay's echo is dropped as a duplicate). History writes: *structural* changes
  (create/join/leave/rename/migration) are synchronous so "leave" has scrubbed the file on return; *message
  traffic* is debounced 0.5 s and encoded/encrypted/written on a serial background queue, flushed on
  `willTerminateNotification`. Tests must call `flushPendingWrites()` before reading `rooms.enc` after a send.
- **Lucky Draw flushes pending edits on `willTerminateNotification`** (saves are debounced 0.6 s), and CSV
  export prefixes `= + - @` cells with `'` so a name cannot become a spreadsheet formula.
- **Plain HTTP is a stated trade-off (MD1)**, not an oversight: it matches what desktop serves. Android allows cleartext app-wide for LAN peers.
- Opt-in live tests: `HaloShareInteropTests` (desktop ⇄ Swift CLI, `HALO_SHARE_CLI`), `LetheLiveInteropTests` (`HALO_LETHE_LIVE_DIR`), Kotlin `CrossImplementationTest` (`HALO_SHARE_CLI`).

## Lucky Draw Avatars (F-053)

`Halo/Core/LuckyDraw/Avatar{Models,Store}.swift` + `Halo/Features/LuckyDraw/Avatar{View,PickerView}.swift` · spec: `docs/specs/F-053-lucky-draw-avatars.md`

Each `DrawEntry` has an optional `avatar: EntryAvatar?` — `.emoji`, `.photo(fileName:)`, and the reserved
`.animated` / `.character` (no art ships yet, so they render as a monogram and the picker doesn't offer them).
`nil` = a derived monogram. Per-roster `AvatarDisplayMode` (`.auto` default: avatar only where one was chosen,
so an existing roster looks exactly as before).

- **An avatar never influences a draw.** `DrawEngine`/`SpinnerAnimator` don't read these types;
  `DrawFairnessWithAvatarsTests` pins it.
- **Photos are copied in** (centre- or face-cropped to a 256-px JPEG, in `luckydraw/avatars/<rosterID>/<UUID>.jpg`),
  never referenced by path. The stored file name is **untrusted input**: `AvatarFileName.isValid` (UUID + `.jpg`) at
  decode *and* at every resolve, plus an `isInside` check — a hand-edited roster file can't point outside the folder.
  Decode is bounded *before* it happens: 50 MB file cap, then pixel dimensions from the header (100 MP cap).
  Nothing here touches the network; photos are not in the CSV, the report or Sentry.
- **Unknown or invalid avatars decode to "no avatar", never an error** — a thrown error in `LuckyDrawStore.loadFromDisk`
  moves the whole roster file to the corrupt backup (the `soundEnabled` lesson, `DrawRoster.init(from:)`).
- **Vision (face crop) can stall.** In a test host, concurrent `VNImageRequestHandler` calls blocked forever. `AvatarStore`
  runs it on its own GCD thread with a 4 s timeout and falls back to the centre crop; tests turn it off with `detectFaces: false`
  (one test exercises it). **Blocking imports run on GCD, not the cooperative pool** (gotcha 20's starvation) — `importPhotoAsync`.
- **The orphan sweep deletes files**, so it runs only after a *successful* roster read (`loadedCleanly`) — an unreadable file
  must not make every photo look unreferenced. `LuckyDrawStoreAvatarTests.sweepIsSafe` guards it. It also treats photos named by
  `luckyDraw.corrupt.json` (and any `luckyDraw*.json`/`.bak` beside the live file) as live — parsed leniently by
  `LuckyDrawStore.recoveryReferences` — and **skips the sweep entirely** if such a file can't be parsed: otherwise the first
  clean launch after a corruption would delete the photos the recovery file points at.
- `AvatarImageCache` is a lock-based class, not `@MainActor`: the wheel's `Canvas` renderer isn't main-actor isolated, and a
  not-yet-decoded photo must never block it. It returns another decoded size of the same photo while the right one loads.
- Wheel: avatars stay **upright**, drawn only up to `SpinnerWheelView.avatarLimit` (40, **provisional — never measured**;
  F-053 spike S3). Not verified at 60 fps on any machine.
- Remove paths cascade (`removeEntry`, `clearEntries`, `deleteSelected`, "Clear all photos"). `removeEntry` reads the
  avatar from the roster, not from the caller's possibly-stale copy (a test caught that leak).

---

## Build Artifact Cleaner (F-054)

`Halo/Core/Scanner/BuildArtifactScanner.swift` + `BuildArtifactRemover.swift` + `Halo/Resources/build-artifact-catalog.json` +
`Halo/Features/Cleanup/BuildArtifactsViewModel.swift` + `BuildArtifactsView.swift` · spec: `docs/specs/F-054-build-artifact-cleaner.md` ·
spikes: `docs/specs/F-054-spikes.md`

- Cleanup **"Build Artifacts"** pane (`CleanupKind.buildArtifacts`, own actor + view model like `.browsers`; `targetPaths == []`). Finds regenerable
  build output (`node_modules`, `target/`, `.build/`, `build/`, `.gradle/`, `.dart_tool/`, …) across the user's project roots, ranked by size, each with
  a regeneration hint and a class: **Safe**, **Needs network**, **Caution**. The catalogue is data (`build-artifact-catalog.json`, bundle-first); MVP toolchains
  enabled: Xcode, SwiftPM, Node (+ Next/Nuxt/Vite), Rust, Gradle/Android, Flutter; the rest ship disabled.
- **Never offer a guess.** Detection needs a **marker pair** (artifact name + a sibling project file; symlinked markers/artifacts never count). In a git work tree
  `GitGate` requires nothing under the folder to be tracked (`git ls-files`) — and for `dist`/`.next`/`Pods`-style rules a positive `git check-ignore`. **git runs only through
  `ShellReader`**, via `GitGate.locateGit()` which never spawns the `/usr/bin/git` Command-Line-Tools shim. When git cannot answer (sandbox, no git) the item is **Unverified**,
  Move-to-Trash-only, never smart-selected; git-required rules are dropped; the pane says so (spike S-A). A project under Mercurial/Subversion/Fossil (`.hg`, `.svn`, …)
  is treated the same way — Halo cannot ask those tools what is tracked, so it is never "not a repo".
- **Hard stops regardless of catalogue or caller:** `BuildArtifactSafety.isNeverTouch` — Xcode `Archives`, `CoreSimulator/Devices|Volumes|Cryptex|Profiles/Runtimes`, `*.xcarchive`;
  default excluded roots (`~/Library`, `~/Downloads` (D-03), `~/.Trash`, `/System`, `/Applications`, `/Library`); symlinks never followed; the removal preflight re-checks each folder
  is still a real directory immediately before acting.
- **One owner per path (BUG-001).** `.xcodeData` is retired from the Cleanup sidebar (`CleanupKind.cleanupPaneKinds`) and owns no roots; DerivedData + `CoreSimulator/Caches` are
  listed by this pane's scanner (`xcodeGlobalItems`, toolchain "Xcode (global)"), and Smart Scan's Xcode line is sourced from the same function (D-04). Items are keyed by
  resolved path, and removals are reported through `onRemoved` → `CleanupViewModel.reconcile(removed:)` so every other list forgets them at once. `CleanupPath.overlappingRoots` +
  `BuildArtifactRootsTests` guard the fixed roots; user roots are pruned of nesting by `BuildArtifactRootsStore.pruneNested` and `~/Downloads` is excluded even if added.
- **Sizes are exact:** `BuildArtifactScanner.exactSize` — allocated size, no file cap, hidden files included, symlinks not followed (the `SpaceLensViewModel` helper caps at 20,000 files).
- **Removal:** default **Move to Trash** (`trashItem`, recoverable — frees no space until the Trash is emptied, and the sheet/banner say so). The second action is the
  sanctioned exception documented under "File deletion — mandatory rule" above; it is hidden in a sandboxed build. The review sheet acts on a **frozen snapshot**
  (a rescan landing while it is open changes nothing it will delete); Cancel deletes nothing; partial failure removes only the rows that really moved.
- Sandboxed build: roots must be user-granted (`NSOpenPanel` → security-scoped bookmark via `BuildArtifactRootsStore`); with none granted the pane shows *Choose folders…*, never an empty list.
- Tests: `HaloTests/BuildArtifactTests.swift` (catalogue, fixture tree, negative cases, real-`git init` gate tests, `du` agreement on a 21,000-file tree, Trash-sentinel remover
  tests on a stand-in Trash, roots invariant, view-model selection/review/supersession). Real deletion tests run on temp dirs only.

## Halo Files (F-077, v2.8)

`Halo/Core/Finder/` + `Halo/Features/Finder/` · spec: `docs/specs/F-077-halo-finder.md` · screens: `docs/specs/F-077-screens/` · spikes: `docs/specs/F-077-spikes.md`

- Sidebar module **Halo Files** (`AppModule.search`) and a floating **Quick Search** panel (default ⌥Space, Carbon `RegisterEventHotKey`, no Accessibility needed). `FinderService.shared` owns the index, watcher, settings, recents and saved searches.
- **Names are searched in memory** (`NameIndex`, flat columns, `concurrentPerform`); SQLite only persists. FTS5 and `LIKE` were measured and rejected. Keep the search loop free of per-row allocations.
- **Spotlight only for text, tags and origin**, with word-prefix predicates (`word*`); substring ones are far slower. Queries are time-limited.
- **Nothing is read until the user picks places.** Index lives in `Application Support/Halo/finder/`, owner-only, excluded from backups. Never log or report a name, path or query (`FinderSourceRuleTests` enforces no `print`/`Logger`/Sentry calls).
- **The module never deletes.** `trashItem` only; a drive that refuses the Trash keeps its file (same test forbids `removeItem`/`unlink` under `Finder/`).
- **Known limit:** memory is about 110 MB per million indexed files, over the 150 MB target on large disks.

---

## Lethe — Anonymous Ephemeral Chat (F-052)

`Halo/Core/Lethe/` + `Halo/Features/Lethe/` · spec: `docs/specs/F-052-lethe-ephemeral-chat.md`

A **native Swift client for an existing product**, not a new protocol. Lethe
(`~/Github/Lethe`) is anonymous ephemeral group chat that already ships as a
Flutter app for iOS/Android/Web against a stateless Node relay live at
`wss://lethe-relay.onrender.com`. This module speaks the same wire protocol, so a
Mac and a phone sit in the same room.

- **Sidebar module `.lethe`**, in `reorderable`. Unread badge via `LetheManager.shared.totalUnread`.
- **`LetheCrypto`** — AES-256-GCM. The wire payload is
  `base64(nonce[12] ‖ ciphertext ‖ tag[16])`, which is exactly CryptoKit's
  `AES.GCM.SealedBox.combined`, so there is no hand-rolled framing.
- **`roomId = first 16 hex chars of SHA-256(roomKey)`** — must match
  `deriveRoomId` in the Dart client or the two clients land in different rooms.
- **`RoomKeyStore`** — keys in the **Keychain** (`com.halo.mac.lethe`,
  `WhenUnlockedThisDeviceOnly`, never iCloud-synced). Never in UserDefaults or
  the JSON store.
- **History** — `Application Support/Halo/lethe/rooms.enc`: `"HLT1"` ‖ AES-256-GCM
  of the JSON store (the `MemoryTrendTracker` precedent for location; this codebase
  has no SQLite/CoreData dependency). The key is `HistoryKeyStore`
  (`com.halo.mac.lethe.history`, Keychain, ThisDeviceOnly) — a **different service**
  from room keys so it never appears in `RoomKeyStore.allRoomIds()`. **Fail closed:**
  no key ⇒ nothing is written, never a plaintext fallback. An unreadable file
  (wrong key / tampered) is moved to `rooms.enc.unreadable`, not overwritten. A legacy
  plaintext `rooms.json` is migrated and removed on load (OQ-3, resolved).
- **`lethe://` links from outside the app are staged, never joined.**
  `LetheManager.handleIncomingURL` sets `pendingInvite`; `LetheView` shows
  `LetheInviteConfirmSheet`; only `confirmPendingInvite()` saves the key and joins.
  `HaloApp.onOpenURL` must not call a joining API (a test scans for it).
- **`LetheRelayClient`** — `actor`, one `URLSessionWebSocketTask` for *all*
  rooms (the protocol carries `roomId` per frame), exponential backoff with
  jitter, offline queue, client-side 10 msg/sec limit matching the relay.
- **`AlertKind.letheMessage`** — the notification body carries the room and
  sender but **never the message text**: notification content is rendered by the
  OS and can be mirrored to other devices or shown on a lock screen. It also
  deliberately bypasses the `lastFired` cooldown — that contract is for
  recurring system conditions, and suppressing a second chat message for an hour
  would silently hide a conversation.

### Three traps, each of which cost a red test

1. **JSON key order is part of the wire contract.** The same plaintext under the
   same key and nonce must produce the same ciphertext as the Dart/Node clients.
   `JSONEncoder` does **not** emit in property-declaration order — measured, it
   gave `ts, text, msgId, handle` — and `JSONSerialization` on a Dictionary has
   no order at all (`.sortedKeys` gives `handle, msgId, text, ts`). The payload
   JSON is therefore **built by hand** in `handle, text, ts, msgId` order. Do not
   "tidy" it into an encoder.
2. **Foundation escapes `/` as `\/`; `JSON.stringify` does not.** Both parse the
   same, so it can never break a conversation — but it breaks byte-equality with
   the reference for any message containing a URL. There is a dedicated test,
   because the fixed vectors' text has no slash and would not catch it.
3. **The relay echoes your own message back to you**, and replays its 50-message
   buffer on JOIN. `LetheManager.seenMessageIds` dedups by `msgId`; sent messages
   are recorded as seen at send time so the echo is dropped rather than shown twice.

### Verified, not assumed

- **Live bidirectional interop** with the Node reference client on the
  production relay: both ends independently derived the same `roomId` and each
  read the other's message, emoji intact.
- **Nothing readable on the wire** — a third client joined the room *without* the
  key and captured the frames; the payload is opaque base64 and the sender's
  handle is absent too (it is inside the encryption).
- **Cross-implementation vectors** in `LetheCryptoTests` were generated by the
  Node reference, not by this Swift code, so they prove interoperability rather
  than self-consistency.

### Sandbox note

Unlike the six `ShellReader` features, Lethe needs **no subprocess** — network +
crypto + local storage only. `com.apple.security.network.client` is in both
entitlement files, so this module works fully in a sandboxed build.

---

## Cloud line — F-044 / F-045 / F-048 (v2.5)

`Halo/Core/Cloud/` + `Halo/Features/{SMSConsole,ClipboardSync,Expenditure}/` · plan: `docs/V2_5_PLAN.md` · contract: `docs/specs/crypto-parity.md`

The user's **own** Firebase ("BYOB"), configured at runtime (no bundled plist). Halo never sees the data in the clear off-device: payloads are end-to-end encrypted with a key derived from a passphrase.

- **`FirebaseRTDBClient` is REST, not firebase-ios-sdk — and must stay that way** (gotcha 29). Identity Toolkit sign-in + RTDB REST (`<db>/<path>.json?auth=`) + the SSE stream for live `child_added`. Tokens live in memory only; the credential is re-presented on launch. https-only database URL (the token rides in the query string); the password only ever goes to Google's identity host. Same surface as the old SDK actor: `configure`, `signIn`, `signOut`, `testConnection`, `set/get/removeValue`, `observeChildAdded` → `RTDBObserverHandle`.
- **`CryptoService`** — `v1:` + base64(AES-256-GCM(key, plaintext, AAD `halo.cloud.v1`)); key = PBKDF2-HMAC-SHA256(NFC passphrase, salt, **600 000** rounds). Legacy unprefixed (v0) boxes still decrypt, read-only. `deriveKey` refuses an empty passphrase, a salt under 16 bytes and under 100 000 rounds. `randomBytes` **throws** — an ignored `SecRandomCopyBytes` status once meant a zero salt. The iteration count is stored in `CloudConfigStore.kdfIterations` and carried in the pairing payload (schema 2, checksummed); a salt with no stored count derives at the legacy 200 000, never the new default, or it would derive a different key.
- **`PassphrasePolicy`** (≥12 characters after NFC, ≥6 distinct, counted as grapheme clusters) is a floor for **choosing** a key — enforced at setup and re-key, advice-only at unlock so an existing weak key is warned about, not locked out. `deriveKey` does not enforce it.
- **`CloudPairingPayload`** — schema 1 (no iterations) still decodes as 200 000; schema 2 covers `iterations` in the checksum so the cost can't be downgraded in transit.
- **Parity with Android** — `docs/specs/crypto-parity-vectors.v2.json` is generated by `scripts/gen_crypto_vectors.swift`; `CryptoParityTests` (Swift) and `android/halocloud` `ParityTest` (Kotlin, `./gradlew :halocloud:test`) both read it. Changing any byte of the wire format is a coordinated change.
- **Notifications never carry SMS text** (`SMSSyncClient.newMessageNotification`): the OS renders them, mirrors them, and `AlertManager.fireExternal` writes them to `AlertLog` (plaintext UserDefaults, printed in the PDF report). Sender only.
- **`CloudTelemetryScrubber`** redacts `?auth=`/`key=`/`token=` values, JWTs and credential JSON from Sentry; every hook goes through `HaloApp.scrubTelemetry`, which applies it with the Lethe scrubber.
- **`ClipboardPrivacy`** — items carrying `org.nspasteboard.ConcealedType`/`TransientType`/`AutoGeneratedType` (and a few older vendor markers) are never recorded, so never synced. Independent of the opt-in "don't sync likely secrets" content filter.
- **Open-database warning** — "Test connection" also does an unauthenticated `shallow=true` read; a 200 means the rules are in test mode and the setup screen says so.
- **Honest status:** unit-tested against a stubbed network; **never run against a live Firebase project or a phone.** F-048's parser has never seen real synced SMS.

## Context files / local retrieval — F-047 Phase 3 (v2.5)

`Halo/Core/RAG/` + `Halo/Features/AIAssistant/RAGContextView.swift`

- **Everything is local**: parse → chunk → embed → store → search. No network, no subprocess, no model download.
- `DocumentParser` (text/Markdown/CSV/code line-tracked; HTML tag-stripped — AppKit's HTML importer is main-thread/WebKit only; PDF per page; RTF/DOCX/DOC/ODT via AppKit), `Chunker` (paragraph → line → sentence → hard wrap; "p. 3" / "lines 40–58" locators; code and CSV rows never split), `TextEmbedder` (Apple's on-device `NLEmbedding` when present, else the deterministic `HashingEmbedder` — **FNV-1a, not `hashValue`**, so a persisted index stays valid), `RAGVectorStore` (brute-force cosine via vDSP; `index.json` + `vectors.bin`; a different embedder or truncated file is set aside, never compared), `RAGService` (SHA-256 "unchanged" detection, bounded: 500 files / 50k passages / 25 MB / 2M chars).
- **The one privacy decision:** the assistant's `search_context` tool is **opt-in and off by default** (`RAGSettings.assistantMaySearch`), because a tool result goes into the conversation and so, with a cloud provider selected, excerpts of the user's files go to that provider. Registered only when enabled **and** something is indexed (`ToolRegistry.live`); the executor re-checks in case a model names it anyway. Read-only, so it auto-runs.
- Excerpts reach the model labelled as **untrusted data** (prompt-injection hygiene), numbered `[n]`, and named by file + locator — **never an absolute path**.
- **Known limit, measured:** with the on-device model 3 of 4 paraphrased test questions find the right file. Semantic quality is modest. Not built: MLX local generation, OCR (scanned PDFs say so), hybrid BM25 fusion.

## HaloShare TLS pinning (v2.5)

`LocalShareClient` pins each **https** peer's certificate (lower-case hex SHA-256 of the DER) to the fingerprint it announced — by `host:port`, **fail-closed** when no pin is known (`TLSManager.shouldTrustServer(challenge:expectedFingerprint:)`). It used to trust any certificate; the official LocalSend app announces https by default.

---

## Known Gotchas

1. **Widget reload budget** — never call `reloadAllTimelines()` more than once/min. Already handled by `widgetReloadTimer`.
2. **Signing order** — dylibs → Sentry.framework → **HaloHelper.xpc** → widget appex → outer app. Wrong order = TeamIdentifier mismatch crash. **Every nested code object must be signed before its container**, so a missed one fails the outer signature with *"In subcomponent: …"* naming it. `HaloHelper.xpc` (F-002) is the one the recipe used to omit. See **Build & Sign** above for the full sequence, and its clean-`SYMROOT` warning — test-build leftovers inside `Halo.app` break signing the same way.
3. **Widget gallery** — macOS only discovers widgets from apps in `/Applications` or `~/Applications`.
4. **`containerBackground` availability** — must be wrapped in `if #available(macOS 14.0, *)`.
5. **Global NSEvent monitor** — requires Accessibility permission + sandbox off (debug) or XPC helper (release).
6. **`HaloSharedData.swift`** — compiled into both targets. Changes must be backward-compatible JSON or versioned.
7. **`await` in `??` / `||`** — both operators use `@autoclosure`; `await` cannot appear in their right-hand side. Use explicit `let` bindings.
8. **`NSBackgroundActivityScheduler.Result`** — cases are `.finished` and `.deferred`, **not** `.success`.
9. **`SMAppService.loginItemServices(forBundleIdentifier:)`** — does not exist. Use `SMAppService.mainApp` for Halo's own login item only.
10. **`PDFPage.bounds` override** — override `func bounds(for box: PDFDisplayBox) -> CGRect`, not `var bounds`.
11. **Sentry in xcodebuild** — must be declared as `XCRemoteSwiftPackageReference` in `project.pbxproj`. `Package.swift` alone is ignored by `xcodebuild -project`.
12. **Sentry DSN** — `Info.plist["SentryDSN"]` must equal `"SENTRY_DSN_PLACEHOLDER"` in source. Replace only in production build pipeline; never commit the real DSN.
13. **`options.enableUserInteractionTracing`** — does not exist in Sentry 8.x for macOS. Do not add it.
14. **`InstalledApp.isUnused`** — `nil` lastUsedDate means Spotlight returned nothing (unknown), treated as `false` (not unused). Only mark unused when date is present AND > 90 days ago.
15. **`NSMetadataItem` vs `getxattr`** — `getxattr` cannot read `kMDItemLastUsedDate` from `.app` bundles. Always use `NSMetadataItem(url:).value(forAttribute:)` for Spotlight metadata on app bundles.
16. **`EditMode` is iOS-only** — `\.editMode` environment key does not exist on macOS. `List + .onMove` is always drag-active on macOS without any `EditMode`. Do not use `.environment(\.editMode, ...)` in macOS code.
17. **VPN detection** — use two-rule strategy: (1) definitive protocol prefixes (`ppp`, `ipsec`, `tap`), then (2) `utun` with active IPv4 AND `path.usesInterfaceType(.other)`. iCloud Private Relay uses `utun` but `.cellular`/`.wifi` path type, so rule 2 correctly excludes it.
18. **Battery health label** — factor cycle count FIRST, then capacity ratio. Cycles < 100 → "Excellent"; < 300 → "Good"; only fall back to capacity ratio for older batteries with known cycles.
19. **Drive speed benchmark accuracy** — the scratch fd MUST set `fcntl(fd, F_NOCACHE, 1)` (else reads measure RAM) and `fcntl(fd, F_FULLFSYNC)` after writes (else writes measure the SSD's DRAM cache). Write buffer must be random (`arc4random_buf`), not zeros — zeros let compressing controllers report fake speeds. The scratch file is `unlink`-ed (not trashed) — the only sanctioned exception to the trashItem rule, because it's Halo's own temp data that must vanish immediately.
20. **Never hand-roll a `Process`. Use `ShellReader`.** `Halo/Core/ShellReader.swift` is the only place in the app that should spawn a subprocess, because three separate traps have to be handled together and each one was live in shipped code before it was extracted:
    - **Pipe deadlock.** `waitUntilExit()` *before* `readDataToEndOfFile()` hangs forever once the child writes past the 64 KB pipe buffer — the child blocks in `write(2)`, the parent is parked in `waitUntilExit()`, and `Task.cancel()` cannot interrupt a thread blocked there. Measured: `lsof -i -n -P` is ~10 KB across 87 connections, so ~550 connections reaches the limit — a loaded machine, not a typical one, but unrecoverable when it happens. Reading before waiting fixes stdout only; an undrained stderr (`process.standardError = Pipe()` that nothing reads) deadlocks identically.
    - **No timeout.** The hazard that survives fixing the pipe order. `waitUntilExit()` takes no deadline, so `lsof` on a dead NFS mount or `diskutil` on a failing drive blocks the caller forever. Every `ShellReader` call is bounded and escalates SIGTERM → SIGKILL.
    - **Thread-pool starvation.** The natural fix — one blocking read dispatched per pipe onto `DispatchQueue.global()`, joined with a `DispatchGroup` — *also* deadlocks, and this one is subtle: each call parks two pool threads on a blocking read while a third waits on them, so once enough calls overlap the pool has no thread left to run a drain block and `leave()` is never reached. Halo genuinely has several in flight at once (AppState's SMART timer, `SystemControlsManager`'s poll loop, an AI tool call), and a parallel test run reproduced it in seconds. `ShellReader` therefore multiplexes both descriptors with `poll(2)` **on the calling thread** — no worker threads, nothing to starve. Do not "tidy" this back into a worker-per-pipe design; `HaloTests`' ShellReader suite has explicit regression tests for all three traps.

    Also: `ShellReader` is synchronous and blocking by design (callers are already inside an `actor` or a detached `Task`) — **never call it from the main actor**. It reports a denied `posix_spawn` as `launchFailure`, which is how every call behaves under the release App Sandbox, so callers can distinguish "we were not allowed to ask" from "the tool found nothing". The one sanctioned exception is `ActionRunner`'s live-output path, which needs `readabilityHandler` streaming to relay stdout line-by-line to the UI and so cannot use a batch reader.
21. **Timing out callback work** — never race a `Task.sleep` sibling inside a
   `withTaskGroup` and take `group.next()`. It bounds the returned *value* but not
   the *time*: `withTaskGroup` joins every child before returning, and
   `group.cancelAll()` cannot interrupt a `withCheckedContinuation` around a
   blocking call or a framework callback, so the group waits on the work you just
   abandoned. Measured: a 1.5 s "ceiling" over 5 s of work returns nil after
   5.01 s, and work that never calls back blocks forever. Use `AsyncTimeout.run`
   (or `.runBlocking`), which resumes one continuation from whichever of the
   callback or the deadline arrives first. Note it bounds the *caller*, not the
   work — the abandoned operation still runs to completion.

---

22. **`diskutil info -plist` by mount path returns an empty `MediaName`** — only populated when queried by the physical whole-disk BSD id (e.g. `disk0`). `SMARTDiskMonitor.scan(path:id:)` must fall back to a second `diskutil` query against the resolved whole-disk id whenever the first `MediaName` is empty, or `model` (and the IOKit serial-number lookup, which matches by model) silently comes back `nil` for every scan.
23. **NVMe vs ATA SMART fields** — `IOBlockStorageDriver`/`IONVMeBlockDevice`/`IOAHCIBlockDevice` do not expose SMART data on Apple Silicon (confirmed via IOKit probe); only `diskutil info -plist` and `IONVMeController` (for serial number only) do. Reallocated/pending sector counts (ATA attrs 5/197) don't exist for NVMe — always `nil`, never fake a value.
24. **`AVAILABLE_SPARE_THRESHOLD` is 99 on Apple Silicon — never compare against it literally.** Verified on this Mac: `diskutil info -plist /` reports `AVAILABLE_SPARE = 100` with `AVAILABLE_SPARE_THRESHOLD = 99`, nothing like the ~10% the NVMe spec's own examples use. A literal `spare <= threshold` check therefore declares a perfectly healthy drive **Failing** the first time spare ticks 100 → 99 on normal wear, which then fires `.diskSmartFailing` ("back up your data immediately") every hour indefinitely. `SMARTDiskInfo.classify` guards this two ways: it ignores any threshold above `maxCredibleSpareThreshold` (50) and uses the spec's strict `<` rather than `<=`, with a threshold-independent `criticalSparePercent` (10) backstop for genuinely low spare. Regression-tested in `HaloTests`.
25. **`SMARTStatus = "Not Supported"` is the healthy state for USB/Thunderbolt enclosures, not a warning.** Verified on this Mac: an external USB SSD reports `"Not Supported"` and publishes no SMART dictionary at all, because bridge chipsets don't pass the health log through. Mapping an unrecognised status to `.warning` puts an amber badge on a perfectly good drive — `.other` must classify as `.unknown` ("can't tell"), the same discipline F-019's security checks use for values Halo cannot verify. The status check must also sit *after* the wear/spare/error checks so it can't mask a signal that was successfully read.
26. **Card badge vs system notification are different bars.** `SMARTDiskInfo.healthLevel` drives the Drive Health card (a surface the user chose to open, so it can surface anything notable); `SMARTDiskInfo.alertLevel` is what `AlertManager.evaluateSMART` acts on and is deliberately stricter. A non-zero `MEDIA_ERRORS` count colours the badge but does **not** notify — one unrecovered read over a drive's lifetime isn't evidence of failure, and with `.diskSmartWarning`'s 24 h cooldown it would otherwise nag daily forever with no action the user can take. Pass `alertLevel`, never `healthLevel`, to `evaluateSMART`.

27. **The App Group must be TEAM-PREFIXED, declared by every writer, and proven across processes.**
    `HaloWidget.appex` is sandboxed (WidgetKit requires it) and can read **only** the group
    container. Three separate things have to be right, and each fails *silently* — the widget
    renders **plausible** zeros (0 % CPU, 8 GB RAM, no clipboard items) and looks stuck rather
    than broken:

    1. **Every writer declares the group.** Without `com.apple.security.application-groups`
       the main app's `UserDefaults(suiteName:)` neither fails nor returns nil — it resolves to
       `~/Library/Preferences/<group>.plist`, a different file the widget cannot reach. This
       shipped: `7f91bbb` (2026-05-07) removed the key from `Halo-Debug.entitlements`, on the
       basis that *"release builds retain it"* — but every shipped DMG is built from the **Debug**
       configuration, so the widget was dead for four months.
    2. **The ID must be `<TEAMID>.group.…`, not iOS-style `group.…`.** Measured 2026-10-25 on
       macOS 27.0.1 with probes signed exactly like the DMG (Apple Development certificate, no
       provisioning profile): with `group.com.halo.mac` an unsandboxed writer's value is read
       back as `nil` by a second process **and by a sandboxed reader**; with
       `R7S39UR27F.group.com.halo.mac` it shares correctly in both directions. On macOS 15+ an
       unprefixed group no profile authorises is access-controlled and writes are dropped without
       an error. `containerURL(forSecurityApplicationGroupIdentifier:)` still returns a path and
       `UserDefaults(suiteName:)` still reads back what it wrote *inside that process*, so every
       cheap check passes. **An earlier version of this note claimed "verified 2026-09-12" that
       the unprefixed form works. It did not — v2.3-beta.2 and v2.4.0-beta.1 shipped a blank
       widget on the strength of it.** Do not "simplify" the ID back to `group.…`.
    3. **The constant and every entitlement must agree.** `HaloWidgetData.suiteName`
       (`Shared/HaloSharedData.swift`) is compiled into both targets and must equal the string in
       all four entitlement files (`Halo`, `Halo-Debug`, `HaloWidget`, `HaloHelper`). The recipe
       signs with the raw `.entitlements` files, so `$(TeamIdentifierPrefix)` is **not** expanded —
       the team ID is a literal in all five places (forks: change them together).

    The `?? UserDefaults.standard` fallback in `HaloSharedData` cannot rescue any of this:
    `UserDefaults(suiteName:)` succeeds in every process.

    **Guards:** `scripts/audit-entitlements.sh` (static: derives the group from the code, requires
    the team prefix, plist-aware so a commented-out key doesn't count) and
    `scripts/audit-entitlements.sh --probe` (behavioural: signs two probe bundles with the REAL
    entitlement files — one unsandboxed as the app, one sandboxed as the widget — and requires each
    to read what the other wrote). Run `--probe` before any release. `HaloTests`
    `AppGroupContractTests` is the always-on version.

28. **Never put a restricted entitlement in `Halo-Debug.entitlements`.** Every DMG is signed with a
    development certificate and **no provisioning profile**. `keychain-access-groups` (and anything
    `com.apple.developer.*`) is restricted: measured, the same build carrying it is **SIGKILLed by
    macOS at launch** (exit 137), while without it the app runs. `AppGroupContractTests` fails if one
    appears.

29. **firebase-ios-sdk cannot sign in from a DMG — the cloud client is REST.** FirebaseAuth persists
    its session with `kSecUseDataProtectionKeychain = true`, which macOS only grants to an app holding
    `keychain-access-groups` (restricted — see 28). Measured with a probe signed like the DMG:
    `SecItemAdd` data-protection keychain → **-34018**, legacy keychain → 0. So the SDK *builds and
    links* (the July "spike passed") yet cannot authenticate in any shipped DMG. `FirebaseRTDBClient`
    therefore speaks Identity Toolkit + RTDB REST directly with in-memory tokens and needs no keychain
    entitlement. Do not reintroduce the SDK without a provisioning-profile distribution story.

30. **With any SPM package present, `-target Halo` builds need `COMPILER_INDEX_STORE_ENABLE=NO`** or
    Xcode fails on a malformed `-I…/include/v5/records` index-store path (an explicit-module quirk,
    not a code error). Add it to the build recipe's flags.

31. **Full-pane empty states use `.boundedEmptyState()` — the "sidebar scroll lock".** Selecting a
    module whose detail view is a `VStack { … }.frame(maxWidth: .infinity, maxHeight: .infinity)`
    empty state ("Connect your …", "No … yet") has made `NavigationSplitView` mis-lay-out the **sidebar**
    column: header and storage indicator vanish, the list shifts up under the traffic lights, and it
    stops scrolling. Nothing in `SidebarView` is at fault, which is why fixes aimed there never worked.
    It has happened **four times** (AI Assistant `f787e9c`, Lethe `54c7884`, Messages and Expenditure
    2026-10-27). Root such an empty state with `.boundedEmptyState()` (`DesignSystem.swift`) — a
    `ScrollView` with `minHeight`, not an infinite max-height. **The mechanism is empirical, not
    proven:** other shipped views use the same unbounded frame without the symptom
    (`ClipboardEmptyState`, `AppDetailEmptyState`, Cleanup/BrowserCleaner scanning states, Files tab
    empty states), so this is a remedy to apply when the symptom appears, not a lint rule — and
    "every other detail view is ScrollView-rooted" is *not* true. Not yet audited on screen:
    Messages' connected-but-no-thread-selected pane (`SMSConsoleView.messagesColumn`) and
    `LuckyDrawView`'s root.

---

## Reorderable Sidebar Modules

`Halo/App/AppState.swift` + `Halo/App/ContentView.swift`

- `AppState.moduleOrder: [AppModule]` — persisted to `UserDefaults["moduleOrder"]` as `[String]` rawValues
- `AppModule.reorderable` — static list of the 6 user-reorderable modules (excludes `.dashboard` which is always pinned)
- `moveModules(from:to:)` + `saveModuleOrder()` on `AppState`
- **Forward-compat:** any new module not in the saved array is appended so it always appears after upgrades
- **SidebarView** — `@State private var isEditing: Bool`; toggle button (`slider.horizontal.3` / `checkmark.circle.fill`) in header
- In edit mode: Dashboard row is hidden, section label changes to "Drag to reorder", `SidebarItem` shows `≡` handle and dims to 80% opacity; navigation is suppressed
- Module list uses `List { ForEach(appState.moduleOrder).onMove }` with `.listStyle(.plain)`, `.scrollContentBackground(.hidden)`, `.scrollDisabled(true)`, `.frame(height: CGFloat(count) * 44)`
- No `.environment(\.editMode, ...)` — macOS does not support `EditMode`

---

## Skipped Features (user decision)

| Feature | Why skipped |
|---------|------------|
| F-003 StoreKit 2 ProManager | User chose to skip in-app purchases |
| F-007 App Store submission assets | User chose to skip |
| F-013 iCloud Clipboard Sync | Depends on F-003 (Pro tier) — skipped |

---

## Completed Features (F-001 – F-015 minus skipped)

| ID | Feature | Status |
|----|---------|--------|
| F-001 | Core app + all base modules | ✅ Done |
| F-002 | XPC Helper (privileged ops) | ✅ Done |
| F-003 | StoreKit 2 ProManager | ⏭ Skipped |
| F-004 | SignatureDatabase (real malware definitions) | ✅ Done |
| F-005 | Sentry crash reporting | ✅ Done |
| F-006 | BGTask / Scheduled Smart Scan | ✅ Done |
| F-007 | App Store submission assets | ⏭ Skipped |
| F-008 | Menu Bar display styles | ✅ Done |
| F-009 | Login Item scanner (real plist enumeration) | ✅ Done |
| F-010 | Deep Application uninstaller (AppScanner) | ✅ Done |
| F-011 | Alert history log | ✅ Done |
| F-012 | PDF report export | ✅ Done |
| F-013 | iCloud Clipboard Sync | ⏭ Skipped |
| F-014 | Launch at Login toggle | ✅ Done |
| F-015 | Custom scan schedule (day + hour picker) | ✅ Done |

---

## Bug Fixes & Polish (v2.1 — 2026-05-29)

### Performance Module
| Fix | File | Detail |
|-----|------|--------|
| Battery health label | `BatteryDetailSection.swift` | Cycle count checked first (< 100 → Excellent, < 300 → Good) before capacity ratio |
| Free RAM accuracy | `PerformanceView.swift` | Uses real `host_statistics64` / `vm_statistics64_data_t` inactive page count via `import Darwin` |
| Top Processes spinner | `TopProcessesSection.swift` | `hasLoaded` flag — spinner only shown on first load; empty-state text shown after |
| CPU/RAM picker alignment | `TopProcessesSection.swift` | Picker moved to its own `HStack` row below section header; no longer overlaps Hide/Show |
| Sensors unavailable message | `SensorsSection.swift` | Replaced bare text with `HaloCard` containing full explanation of Apple Silicon SMC limitations |
| VPN false positive | `NetworkDetailMonitor.swift` | Two-rule strategy: definitive protocols first, then `utun` + `path.usesInterfaceType(.other)` (excludes iCloud Private Relay) |
| Speed test reliability | `SpeedTestService.swift` | 25 MB download (was 5 MB), 64 KB chunk reads, 10-ping median RTT (was 5-ping mean), 5 MB upload, warm-up request |
| Login Items "Manage All" | `PerformanceView.swift` | Opens `x-apple.systempreferences:com.apple.LoginItems-Settings.extension` via `NSWorkspace` |

### Applications Module
| Fix | File | Detail |
|-----|------|--------|
| "Unused" false positive | `AppScanner.swift` + `Models.swift` | `spotlightLastUsed` rewritten to use `NSMetadataItem`; `isUnused` returns `false` for `nil` date (unknown ≠ unused) |
| Uninstall non-functional | `ApplicationsView.swift` | Confirmation dialog before destructive action; real `trashItem` for app bundle + selected leftovers; error banner on failure |

### Sidebar Enhancement
| Feature | Files | Detail |
|---------|-------|--------|
| Reorderable modules | `AppState.swift`, `ContentView.swift` | Drag-to-reorder sidebar via `List + .onMove`; order persisted to `UserDefaults["moduleOrder"]`; edit mode toggle in header |

---

## Actions Module

`Halo/Core/Actions/` + `Halo/Features/Actions/`

### Architecture

| File | Role |
|------|------|
| `ActionModels.swift` | All value types: `ActionItem`, `ActionCategory`, `ActionCommand`, `ActionExecution`, `ActionExecutionState` |
| `ActionLibrary.swift` | `@MainActor` singleton — predefined action registry, custom action CRUD, fuzzy search, usage tracking |
| `ActionRunner.swift` | `@MainActor` singleton — async execution engine, stdout streaming, privilege escalation, execution history |
| `ActionsView.swift` + `ActionsViewModel` | Module view: category tile grid, execution history list, custom actions section |
| `QuickActionPickerView.swift` + `QuickActionPickerController` | Floating `NSPanel` overlay, identical pattern to `ClipboardQuickPickerView` |
| `CustomActionEditor.swift` | Sheet for create/edit custom actions: name, icon, keywords, script, sudo toggle |

### Key Patterns

**ActionCommand** — two cases:
```swift
enum ActionCommand: Codable {
    case builtIn(BuiltInAction)   // calls into AppState directly
    case shell(String)             // /bin/zsh -c script
}
```

**Privilege escalation** — commands with `requiresPrivilege = true` run via:
```
osascript -e 'do shell script "…" with administrator privileges'
```
This presents the native macOS auth dialog. Multi-line scripts are collapsed to `; ` for osascript.

**Fuzzy search** — multi-term word matching across name + subtitle + keywords:
- Exact word match → score 100
- Prefix match → score 80
- Substring match → score 60
- Character subsequence → score 30
- All terms must match (AND logic); sorted by score then by usage count

**Quick Action Picker shortcut** — `⌘⇧A` (keyCode `0`, modifiers `.command + .shift`).
Registered alongside the clipboard shortcut in `HotkeyManager.start()`. Toggle behaviour: second press dismisses the panel.

**Predefined actions** (108 built-in):
- **Xcode** (4): Clear Derived Data, Clear SPM Cache, Reset iOS Simulators, Kill Xcode
- **Developer** (11): Remove node_modules, Clear npm Cache, Clear Yarn Cache, Kill Process on Port, Show All Listening Ports, Copy SSH Public Key, Clear CocoaPods Cache, Clear Gradle Cache, Docker System Prune, Clear pip Cache, Clear Homebrew Cache
- **System** (25): Flush DNS Cache (sudo), Purge Inactive RAM (sudo), Empty Trash, Rebuild Spotlight Index (sudo), Repair Disk Permissions, Toggle Microphone, Camera Privacy Settings, Restart Finder, Restart Dock, Restart Menu Bar, Toggle Hidden Files, Remove .DS_Store Files, Show Disk Usage by Folder, Lock Screen, Set Volume to 0% (Mute), Set Volume to 50%, Generate Secure Password, Generate UUID, Remove ._ Resource Fork Files, Clear Font Caches (sudo), Clear User Logs, Remove Broken Symlinks, Flush QuickLook Cache, Rebuild Launch Services Database, Kill All Background Apps
- **Network** (5): Run Speed Test, Check Connectivity, Show Network Interfaces, Show Public IP Address, Show Wi-Fi Password
- **Files** (2): Show Largest Files, Eject All External Disks
- **Clipboard** (15): Format JSON, Minify JSON, Count Words, Sort Lines, URL Encode/Decode, Base64 Encode/Decode, UPPERCASE, lowercase, Remove Duplicates, Strip Formatting, Hash SHA-256, Generate QR Code, Beautify Code
- **Creative** (10): Clear caches for FCP, Motion, DaVinci Resolve, Premiere, After Effects, Photoshop, Lightroom, Figma, Logic Pro, Sketch
- **Media** (8): Convert HEIC→JPEG, Optimise Images, Get Video Info, Extract Audio, Create GIF, Take Screenshot, Screen Recording, Resize to 1080p
- **Halo** (3): Run Smart Scan, Export Health Report, Clear Clipboard History
- **Dock & Desktop** (14): Add Dock Spacer, Add Small Spacer, Reset Dock, Toggle Auto-Hide, Remove/Restore Auto-Hide Delay, Minimize Effect (Suck/Scale/Genie), Hide/Show Recent Apps, Dock Position (Left/Right/Bottom)
- **Display** (6): Toggle Dark Mode, Screenshot to Clipboard, Screenshot Region, Screenshot with Timer, Toggle Desktop Icons, Open Display Settings
- **Audio** (5): Mute Microphone, Unmute Microphone, Set Volume 25%, Set Volume 75%, Toggle Do Not Disturb

**Custom actions** persisted to `UserDefaults["haloCustomActions"]` as JSON-encoded `[ActionItem]`.
Usage counts persisted separately to `UserDefaults["haloActionUsage"]` so built-in counts survive app updates.

### Execution History

`ActionRunner.executions: [ActionExecution]` — ordered most-recent-first, capped at 50.
Each `ActionExecution` has:
- `state: ActionExecutionState` — `.queued / .running / .completed / .failed(String)`
- `outputLines: [String]` — streamed stdout/stderr (collapsible in `ExecutionRow`)
- `progress: Double` — `-1` = indeterminate spinner, `1.0` = complete bar
- `duration: String` — formatted elapsed time
