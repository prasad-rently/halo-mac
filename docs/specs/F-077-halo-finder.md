# F-077 — Halo Files: smart file manager and Quick Search (BRD)

> **Status:** 📝 In implementation: spikes and search engine in [#110](https://github.com/prasad-rently/halo-mac/pull/110) and [#111](https://github.com/prasad-rently/halo-mac/pull/111). **Target: v2.8, the whole feature** (decided by the owner 2026-12-28, replacing "search first"). **Platform:** Desktop (mobile: 🟡 iOS / 🟡 Android, see §14).
> **Relates to:** Files module, F-030 (iCloud Drive), F-038, F-046/F-047 (AI), F-050 HaloShare, F-071 (PDF tools), unmerged external drive indexer (`feat/f051-external-drive-indexer`).
> **Naming:** the feature is called **Halo Files** (owner, 2026-12-28). Earlier drafts and the screen designs say "Halo Search" or "Halo Finder".
> **F-id note:** `F-077` is the first ID after the v2.7 range (F-059 – F-076). The external drive indexer branch also calls itself `F-051`, which collides with Lucky Draw.

---

## 1. Summary

Halo Files lists and finds every file on the Mac. It has two surfaces over one index:

1. **Quick Search** — a floating panel on a global hotkey, over any app: type, see results, act on them.
2. **The browser window** — a file manager with the everyday Finder features, plus better search, sorting, arranging, properties, sharing and editing.

What makes it "smart" is not one AI feature. It is (a) search that is complete, instant and explains itself, (b) arrangements based on what a file *is and where it came from*, not only name and date, and (c) safe, undoable actions on any result.

All of it is planned for v2.8. A few Finder features are not reachable at all (§9.5). §6 lists each one with its phase.

---

## 2. Goals / Non-Goals

**Goals**

- Find any file the user is allowed to read, by name, path, content, metadata or plain-English description.
- Include what Spotlight and Finder hide by default (hidden files, `~/Library`, excluded folders), behind a clear toggle.
- Cover the daily Finder workflow well enough that a user can stay in Halo.
- Act on results where they are: open, preview, reveal, share, edit, rename, move, trash.
- Offer new ways of sorting and arranging.
- Keep everything local by default. No file name or content leaves the Mac without an explicit opt-in.
- Move to Trash by default. Permanent Delete and Empty Trash exist only as separate, explicitly confirmed commands (§10.1).

**Non-Goals**

- Replacing Finder as a system component: desktop icons, Open/Save dialogs, Dock, Trash behaviour, Finder Sync extensions.
- Secure erase, or any permanent deletion that the user did not explicitly confirm.
- A sandboxed / App Store version of the whole-disk feature (§9.3).
- Indexing Mail messages or other apps' private databases.
- Being a general app launcher or a Raycast/Alfred extension platform. Halo's Actions module already covers commands.
- Version control, cloud-drive sync client, or FTP server.

---

## 3. Decisions & Assumptions

Defaults chosen so the spec is concrete. Unresolved ones are in §13.

| # | Decision | Rationale |
|---|----------|-----------|
| D1 | **Search ships first, browsing second.** | Search is where Finder is weakest and where Halo can be clearly better. A half-finished file manager is worse than none. |
| D2 | **Two index sources, one result list:** Spotlight (`NSMetadataQuery`) for content and rich metadata; Halo's own name/path index for completeness. | Spotlight already has content and metadata but skips hidden and excluded places and can be stale or incomplete ([Eclectic Light](https://eclecticlight.co/2025/09/04/quirks-of-spotlight-local-search/)). Everything-style tools show a name index is cheap and instant. |
| D3 | **Own index in SQLite** (`import SQLite3`, system library, no new package). | Millions of paths cannot live in JSON or memory. The unmerged drive indexer already chose this (`DriveIndexStore`). |
| D4 | **Cold scan with `getattrlistbulk`, live updates with FSEvents** (saved event ID to resume). | The approach used by open-source Mac equivalents ([EveryMac](https://github.com/northbeam-dev/EveryMac), [fsearch](https://ai.satyajit.si/articles/fsearch)). macOS has no public equivalent of reading the NTFS file table as Everything does. |
| D5 | **Require the unsandboxed build.** | Releases are built from the Debug configuration today. Sandboxed, this feature can only see folders the user picks. |
| D6 | **Global hotkey through Carbon `RegisterEventHotKey`**, default ⌥Space, user-changeable. | Needs no Accessibility permission and consumes the keystroke; `NSEvent` monitors (used by the current pickers) do neither. The unmerged indexer branch already rewrote `HotkeyManager` this way. |
| D7 | **AppKit table and collection views** wrapped for SwiftUI. | 100k-row folders, type-select, drag and drop, inline rename and column customisation are not dependable in SwiftUI `Table` on macOS 13. To be confirmed by spike S4. |
| D8 | **Natural-language search is a local parser first.** It turns text into visible, editable filter chips. A language model is optional and later. | Predictable, offline, and the user can see and fix what was understood. |
| D9 | **Every change is journalled and undoable**; destructive steps go to the Trash (§10). | Project rule, and Finder users expect ⌘Z. |
| D10 | **New sidebar module `.finder`**; the existing Files module keeps its analysis tabs and gains "Show in Halo Files". | Avoids overloading a module that is about cleanup. See OQ-4. |

---

## 4. Users and use cases

| User | Needs |
|------|-------|
| **Everyday user** | "Where is the PDF I downloaded last week?" Open it, send it. |
| **Developer** | Find files Spotlight hides (`.env`, `~/Library`, build folders); regex; open in editor; copy path. |
| **Creative / media worker** | Filter by dimensions, duration, codec; preview; batch rename and convert. |
| **Organiser** | Clear a messy Downloads folder; find duplicates, old versions, large stale files. |
| **External-drive owner** | Search drives that are not plugged in. |

| ID | Use case |
|----|----------|
| UC-1 | Press the hotkey in any app, type part of a name, press Return to open. |
| UC-2 | Type "photos from AirDrop last month over 5 MB"; adjust the chips; select all; share. |
| UC-3 | Search text inside documents and jump to the file, with a snippet. |
| UC-4 | Browse a folder in two panes and move files between them, then undo. |
| UC-5 | Open Downloads arranged by where each file came from; trash a whole group after review. |
| UC-6 | See every property of a file, including checksum, source URL and signature. |
| UC-7 | Save a search as a smart folder that stays current. |
| UC-8 | Send a result to a phone with HaloShare without opening a file dialog. |

---

## 5. Research: what others do well

Based on vendor pages, documentation and third-party reviews read in December 2026, plus general product knowledge. **Nothing here was tested hands-on**; several reviews are written by competitors.

| Product | Worth copying |
|---------|---------------|
| **Finder** ([Apple guide](https://support.apple.com/guide/mac-help/organize-your-files-in-the-finder-mchlp2605/mac)) | Four views, tags, [Smart Folders](https://support.apple.com/guide/mac-help/create-or-change-a-smart-folder-on-mac-mchlp2804/mac), [batch rename](https://support.apple.com/guide/mac-help/rename-files-folders-and-disks-on-mac-mchlp1144/mac), Quick Actions; macOS 26 added [folder colours and symbols](https://images.apple.com/os/pdf/All_New_Features_macOS_Tahoe_Sept_2025.pdf) and [fit-to-name columns](https://daringfireball.net/2026/01/resize_columns_to_fit_filenames) |
| **Spotlight** (macOS 26/27) | Categories, actions, clipboard history; macOS 27 adds a ["Search or Ask"](https://9to5mac.com/2026/09/17/macos-27-golden-gate-siri-ai-top-features-apples-assistant-finally-comes-to-life-video/) Siri entry. This is the bar to beat on content and language search |
| **Path Finder** ([features](https://cocoatech.io/features/)) | Dual pane, **Drop Stack** (collect from many folders, act once), folder compare, info modules |
| **ForkLift** ([site](https://binarynights.com/)) | Stacked **multi-rename rules** with saved presets, folder compare/sync, browse archives and servers as folders |
| **Commander One / QSpace** ([comparison](https://pizazoo.com/blog/finder-alternatives-mac/)) | Unlimited tabs, multi-pane layouts, saved workspaces, remote connections |
| **Raycast / Alfred** | Keyboard-first panel with an action menu per result; Alfred's [File Buffer](https://www.alfredapp.com/help/workflows/actions/file-buffer/) and [Universal Actions](https://www.alfredapp.com/help/features/universal-actions/) |
| **HoudahSpot** ([blog, vendor](https://blog.houdah.com/2026/03/launcher-not-file-search-app-macos/)) | Visual query builder with any/all/none groups, saved searches, choose result columns |
| **Everything** ([syntax](https://www.voidtools.com/support/everything/searching/), [functions](https://www.voidtools.com/support/everything/search_functions/)) | Instant as-you-type name search; `size:`, `dm:`, `ext:`, `content:`, regex, wildcards |
| **Listary** | Double-tap hotkey, learns what you pick, works inside file dialogs |
| **Directory Opus** ([review](https://mundobytes.com/en/Improve-your-file-explorer-with-Directory-Opus-or-Xyplorer/)) | Saved per-folder view settings, **flat view** (all files under a folder in one list), deep customisation |
| **Total Commander** | Keyboard-only operation, two panels, queued copies, search by Everything |
| **Windows Explorer** ([2026 changes](https://pureinfotech.com/windows-11-file-explorer-changes-2026/)) | Tabs, Gallery, native archive formats, names the app that is locking a file |
| **PowerToys** ([docs](https://learn.microsoft.com/en-us/windows/powertoys/)) | Peek (preview), PowerRename (regex + preview + undo), File Locksmith, Image Resizer |
| **Files (Windows)** ([site](https://files.community/)) | Tabs, dual pane, column view, coloured tags, Git in the browser |
| **Nautilus / Dolphin / Nemo / Thunar** ([overview](https://itsfoss.com/file-managers-linux/)) | Dolphin: split view, embedded terminal, Git, service menus. Nemo: tree sidebar, user actions, open as root, visible copy progress. Thunar: bulk renamer and custom actions |
| **Ulauncher** ([site](https://ulauncher.io/)) | Fuzzy matching that tolerates typos and remembers past picks; extensions |
| **AI organisers** ([roundup](https://zushapp.com/blog/best-ai-file-organizers-mac)) | Meaning-based search, content-based rename suggestions, **propose then approve** before anything moves |
| **Research** ([Lifestreams/TagTree](https://karl-voit.at/tagstore/downloads/Voit2011.pdf), [tags vs folders](https://asistdl.onlinelibrary.wiley.com/doi/10.1002/meet.2008.1450450214)) | Timeline views; many paths to one file. Tags alone have not been shown to beat folders, so arrangements should be *extra* views, not a replacement |

### 5.1 Comparison and adoption

✅ has it · 🟡 partly, or via add-on · — not known to have it. "?" = not checked. Cells are best knowledge, not tested.
Columns: **Fi** Finder+Spotlight · **PF** Path Finder · **FL** ForkLift/Commander One/QSpace · **RA** Raycast/Alfred · **HS** HoudahSpot · **Win** Explorer+PowerToys · **Ev** Everything/Listary · **DO** Directory Opus/Total Commander · **Lx** Nautilus/Dolphin/Nemo/Thunar

| Feature | Fi | PF | FL | RA | HS | Win | Ev | DO | Lx | Halo |
|---|---|---|---|---|---|---|---|---|---|---|
| Instant name search, whole disk incl. hidden | 🟡 | 🟡 | 🟡 | 🟡 | 🟡 | 🟡 | ✅ | 🟡 | 🟡 | **v2.8** |
| Content search with snippet | 🟡 | 🟡 | — | 🟡 | ✅ | 🟡 | 🟡 | ✅ | 🟡 | **v2.8** |
| Visual query builder / filter chips | 🟡 | 🟡 | — | — | ✅ | 🟡 | 🟡 | 🟡 | 🟡 | **v2.8** chips and builder |
| Regex / operator syntax | — | 🟡 | 🟡 | — | 🟡 | 🟡 | ✅ | ✅ | 🟡 | **v2.8** |
| Natural-language query | 🟡 | — | — | 🟡 | — | 🟡 | — | — | — | **v2.8** (rules), v3 (model) |
| Global quick-search panel | ✅ | — | — | ✅ | 🟡 | 🟡 | ✅ | — | 🟡 | **v2.8** |
| Actions on a result | 🟡 | 🟡 | — | ✅ | 🟡 | 🟡 | ✅ | 🟡 | — | **v2.8** |
| Tabs | ✅ | ✅ | ✅ | — | — | ✅ | — | ✅ | ✅ | v2.8 |
| Dual / multi pane | — | ✅ | ✅ | — | — | — | — | ✅ | 🟡 | v2.8 |
| Drop Stack / file buffer | — | ✅ | 🟡 | ✅ | — | — | — | 🟡 | — | v2.8 |
| Flat view | — | ? | ? | — | ✅ | — | ✅ | ✅ | — | v2.8 |
| Batch rename with preview | 🟡 | ✅ | ✅ | — | — | ✅ | 🟡 | ✅ | ✅ | v2.8 |
| Folder compare / sync | — | ✅ | ✅ | — | — | — | — | ✅ | — | Later |
| Remote (SFTP, S3) | 🟡 | 🟡 | ✅ | — | — | 🟡 | 🟡 | 🟡 | ✅ | Later |
| Archives browsed as folders | — | 🟡 | ✅ | — | — | 🟡 | — | ✅ | ✅ | Later |
| "Which app has this file open" | — | 🟡 | — | — | — | ✅ | — | 🟡 | — | v2.8 |
| Git status in list | — | 🟡 | 🟡 | — | — | — | — | 🟡 | 🟡 | v2.8 |
| User-defined actions | ✅ | ✅ | 🟡 | ✅ | — | 🟡 | 🟡 | ✅ | ✅ | **v2.8** (Halo Actions) |
| Arrange by origin / work session / version family | — | — | — | — | — | — | — | — | — | v2.8 |

---

## 6. Finder parity list

Phase: **8** = v2.8 · **L** = later · **✗** = will not or cannot.

| Area | Feature | Phase | Note |
|---|---|---|---|
| Views | List, Icon | 8 | |
| | Column, Gallery | 8 | |
| | Per-folder view settings, column choice and width | 8 | |
| Navigation | Sidebar (favourites, volumes, iCloud, tags), back/forward/up, path bar, Go to Folder, tabs, multiple windows, status bar | 8 | |
| | Recents | 8 | From Spotlight last-used date plus Halo's own opens |
| | Toolbar customisation | L | |
| Selection & input | Multi-select, type-to-select, keyboard navigation, Finder shortcuts | 8 | |
| | Drag and drop within Halo and with other apps | 8 | |
| File operations | New folder, rename, copy, cut/paste-move, duplicate, move to Trash, undo/redo | 8 | §10 rules |
| | Copy/move progress, pause, cancel, conflict sheet (keep both / replace / skip) | 8 | |
| | Make alias | 8 | |
| | Compress to zip / expand | 8 | |
| | Batch rename | 8 | |
| | Put Back from Trash | 8 | Own journal; spike S3 |
| | Empty Trash, Permanent Delete | 8 | Explicit confirmation, cannot be undone (SAFE-10) |
| | Copy path, name, folder path and other details | 8 | One click or shortcut from every result, row and inspector field |
| Preview | Quick Look (space bar), thumbnails, preview pane | 8 | |
| | Markup / rotate / trim from preview | 8 | |
| Organising | Sort and group, folders on top | 8 | |
| | Tags: show, add, remove, filter | 8 | |
| | Folder colour and symbol | L | No public API confirmed |
| | Smart Folders (saved searches) | 8 | Halo-owned; reading `.savedSearch` files is L |
| | Stacks on the desktop | ✗ | Desktop belongs to Finder |
| Info | Get Info: kind, size, dates, permissions, Open With, comments | 8 | Read; editing permissions and comments included |
| Open | Open, Open With, set default app | 8 | |
| Share | System share sheet, AirDrop | 8 | |
| | iCloud collaboration links | L | Spike needed |
| | Burn disc | ✗ | |
| Volumes | Eject, show free space | 8 | |
| | Connect to server (SMB) | 8 | System mounts it; Halo browses it |
| | iCloud download / remove download | 8 | |
| System | Desktop icons, Open/Save dialogs, Dock Trash | ✗ | §9.5 |

---

## 7. Functional requirements — smart features

### 7.1 Search

| ID | Requirement | Phase |
|----|-------------|:--:|
| FR-S1 | Results appear as the user types; name matches first, content matches stream in after. | 8 |
| FR-S2 | Scope picker: This folder · Home · This Mac · chosen volumes. | 8 |
| FR-S3 | Operators: quoted phrase, `-exclude`, `OR`, `*` `?`, `ext:`, `kind:`, `size:>10mb`, `modified:7d`, `created:`, `in:`, `tag:`, `from:`, `content:`, `regex:`. | 8 |
| FR-S4 | Typo-tolerant fuzzy matching on names; camelCase and initials (`hfr` → `HaloFinderReport`). | 8 |
| FR-S5 | Ranking by match quality, then frecency (opens made through Halo, and last-used date), then location (Documents above caches). | 8 |
| FR-S6 | Every result can answer **"why is this here?"**: which field matched, with a highlighted snippet. | 8 |
| FR-S7 | Plain-English queries become filter chips ("pdfs from last week bigger than 2 mb"). Unrecognised words stay as name text. Runs locally. | 8 |
| FR-S8 | **"Can't find it?"** explains: excluded folder, hidden file, not yet indexed, missing permission, unmounted drive — with a button to widen the search. | 8 |
| FR-S9 | Save a search as a smart folder in the search page's sidebar; optional result-count badge. | 8 |
| FR-S10 | Search image text (OCR) and, for chosen folders, meaning-based search using the on-device embedder. | 8 |
| FR-S11 | Offline catalogue of external drives. | 8 |
| FR-S12 | Ask an AI provider or on-device model ("the invoice from the plumber"), opt-in, showing what will be sent first. | L |

### 7.2 Opening

| ID | Requirement | Phase |
|----|-------------|:--:|
| FR-O0 | Copy the full path, name, folder path, size or any inspector field with one click or shortcut, for one or many items (owner requirement). | 8 |
| FR-O1 | Open, Open With (all capable apps), reveal in Finder, open containing folder. | 8 |
| FR-O2 | Keyboard action menu (⌘K) on any result, including Halo Actions that accept files. | 8 |
| FR-O3 | Open in Terminal / editor; copy path, quoted path, file URL, name, relative path. | 8 |
| FR-O4 | Rules: "open `.log` under `~/Projects` in …" applied only to opens from Halo, without changing system defaults. | 8 |
| FR-O5 | Workspaces: save a set of files/folders and open them together. | 8 |

### 7.3 Sharing

| ID | Requirement | Phase |
|----|-------------|:--:|
| FR-H1 | System share sheet, AirDrop, attach to Mail. | 8 |
| FR-H2 | Send with HaloShare to a discovered device. | 8 |
| FR-H3 | "Share safely": offer a copy with photo location/EXIF or document author removed. The original is untouched. | 8 |
| FR-H4 | Warn before sharing a file the Privacy Exposure scanner's patterns flag (keys, card numbers). | 8 |
| FR-H5 | Zip-then-share for folders and multiple files. No password option: the built-in zip encryption is weak. | 8 |

### 7.4 Editing

Halo is not an editor suite. It does small edits where opening an app is overkill. Edits **save a new file by default**; overwriting first puts the original in the Trash.

| ID | Requirement | Phase |
|----|-------------|:--:|
| FR-E1 | Tag editing. | 8 |
| FR-E0 | Inline rename. | 8 |
| FR-E2 | Batch rename: stacked rules (replace, regex, case, numbering, date, metadata tokens), live preview, conflict check, one-step undo, presets. | 8 |
| FR-E3 | Text and code editing in the preview pane, with syntax highlighting (reuse F-038). | 8 |
| FR-E4 | Images: rotate, crop, resize, convert. PDFs: merge, compress (reuse F-071). Media: trim, extract audio. | 8 |
| FR-E5 | Permissions, locked flag, extension hidden, comments. | 8 |

### 7.5 Properties (Inspector)

| ID | Requirement | Phase |
|----|-------------|:--:|
| FR-P1 | Finder's Get Info fields; folder size computed in the background and marked while partial. | 8 |
| FR-P2 | Media and document metadata: dimensions, camera, GPS, duration, codec, page count, author. | 8 |
| FR-P3 | **Origin:** download URL / sender from `kMDItemWhereFroms`, quarantine flag. Labelled as informational: any process can write these. | 8 |
| FR-P4 | SHA-256 on demand, with "paste to compare". | 8 |
| FR-P5 | Multi-selection totals and what they have in common. | 8 |
| FR-P6 | App bundle and binary signature status; which process has the file open; Git status and last commit. | 8 |
| FR-P7 | Related files: exact duplicates, similar photos, other versions. | 8 |

### 7.6 Sorting and arranging

Standard: name (natural order), kind, size, three dates, tags; **up to three sort keys**; group by any of them; flat view; saved per folder (phase 9). In v2.8, search results sort by relevance, name, kind, size or date.

New arrangements, all **read-only views** that never move files:

| ID | Arrangement | What it does | Signal | Phase |
|----|-------------|--------------|--------|:--:|
| FR-A1 | **Sessions** | Groups files worked on in one sitting ("Tue afternoon · 14 files") | Gaps between modified/added times | 8 |
| FR-A2 | **Origin** | Groups by website, AirDrop sender, mail sender, "made on this Mac" | Where-from metadata | 8 |
| FR-A3 | **Frecency** | What you actually use, first | Halo opens + last-used date | 8 |
| FR-A4 | **Version families** | Collapses `report.docx`, `report v2`, `report final (1)` into one row, newest on top | Name stems + content hash | 8 |
| FR-A5 | **Needs attention** | Large, old, duplicated or never opened since download, with the reason shown | Size, dates, duplicate detector | 8 |
| FR-A6 | **Projects** | Treats a folder with `.git`, `package.json`, `.xcodeproj` etc. as one unit with type and last activity | Marker files | 8 |
| FR-A7 | **Timeline** | Scrollable time axis with thumbnails | Dates | 8 |
| FR-A8 | **Topics** | Clusters documents by meaning | On-device embeddings | L |
| FR-A9 | **Tidy suggestions** | Proposes moves and names; nothing happens until approved; one-step undo | Rules, later a model | L |

"Last used" only reflects what macOS records, and Halo only knows about opens it performed. Views that depend on them say so.

---

## 8. Quick Search

| ID | Requirement |
|----|-------------|
| FR-Q1 | Global hotkey (default ⌥Space, configurable) toggles a floating panel over any app, including full screen. Never silently takes ⌘Space; a user who wants it must first free it in System Settings. |
| FR-Q2 | Same index and operators as the window. Sections: Files, Folders, Apps, Smart Folders, Recent. |
| FR-Q3 | ↩ open · ⌘↩ show in the Halo search page · ⌘R reveal in Finder · Space/⌘Y Quick Look · ⌘K actions · ⌘C copy file · ⌥⌘C copy path · ⌘⌫ trash (confirm). |
| FR-Q4 | Drag a result straight into another app. |
| FR-Q5 | Empty query shows recent and frequent files. |
| FR-Q6 | Drop Stack: collect several results, then move, share or zip them together (phase 9). |
| FR-Q7 | Never shows a result the current permissions cannot open; says when permissions limit results. |
| FR-Q8 | Also reachable from the menu bar icon and a Shortcuts intent ("Search files with Halo"). |

Phase 8 except FR-Q6. The panel reuses the pattern of the existing pickers, which today is copied three times; this is the point to make it one shared component.

---

## 9. Architecture and macOS constraints

### 9.1 Components

```
Halo/Core/Finder/
  FileIndexStore      actor, SQLite: path, name, size, dates, flags, volume UUID; trigram/FTS5 name search
  IndexCrawler        actor, getattrlistbulk cold scan, throttled, resumable
  IndexWatcher        FSEvents stream; persists last event ID; rescans on "must scan subdirs"
  SpotlightSearcher   NSMetadataQuery wrapper (content, metadata, where-from)
  SearchEngine        parse → plan → query both → merge, rank, explain
  QueryParser         operators + plain-English rules → filter chips
  FileOperationEngine actor, copy/move/rename/trash, progress, conflicts
  OperationJournal    undo/redo records, persisted
  DirectoryModel      one folder's listing, sort, group, arrangement (v2.8)
Halo/Features/Finder/
  SearchPage (results, filters, saved searches), Inspector,
  QuickSearchPanel, FinderSettings
  v2.8: FinderWindow, list/icon views (AppKit wrapped), Sidebar, PathBar
```

### 9.2 Indexing sources

| Source | Gives | Limits |
|---|---|---|
| `NSMetadataQuery` (Spotlight) | Content, rich metadata, live updates | Skips hidden and excluded places; some network and external volumes unindexed; can be incomplete or off; query syntax differs from `mdfind` |
| Core Spotlight | For publishing an app's own items | **No public API to search other apps' items** |
| Halo name index | Every readable path, hidden included, offline volumes | Names and file-system metadata only; costs disk, first-scan time, upkeep |
| FSEvents | Change notifications, resumable | Folder-level; can coalesce or drop, so periodic reconcile is required |

If Spotlight is off or incomplete, the UI says content search is limited; name search still works.

### 9.3 Sandbox and the builds we ship

`scripts/build-dmg.sh` defaults to **Debug**: unsandboxed, Apple Development signature, not notarised. Releases ship that way today.

| | Debug-signed (shipping) | Sandboxed Release (`Halo.entitlements`) |
|---|---|---|
| List and index the disk | ✅ subject to TCC | ❌ only folders the user picks (security-scoped bookmarks); Full Disk Access does not lift the sandbox ([forum](https://developer.apple.com/forums/thread/807142)) |
| External volumes | ✅ with prompt | 🟡 per-drive grant |
| Helper tools (`lsof`, etc.) | ✅ | ❌ |

v2.8 therefore targets the current build. Under sandbox the module must degrade to "choose folders" with a plain explanation, not break. A future notarised Developer ID build (hardened runtime, unsandboxed) keeps full function and needs the paid account (V2.7-05).

### 9.4 Permissions

- **Without Full Disk Access:** macOS prompts per protected area (Desktop, Documents, Downloads, iCloud Drive, removable and network volumes); Mail, Messages, Safari data and similar stay invisible.
- **With Full Disk Access:** recommended at onboarding, never required. Halo cannot grant it or prompt for it: it deep-links to System Settings and detects the result (reuse `PermissionAuditor`).
- Removable and network volume usage strings must be added to `Info.plist`.
- Grants are tied to code signature. A certificate change can silently drop them; detect and re-guide.
- Press reports Apple is adding friction to Full Disk Access ([digitaltrends](https://digitaltrends.com/computing/apple-is-putting-the-brakes-on-unrestricted-mac-access-as-ai-agents-grow-more-capable/)). Details unverified (risk R-2).

### 9.5 What cannot be done

| Not possible (or unsupported) | Consequence |
|---|---|
| Remove or replace Finder; take over desktop icons or Open/Save dialogs | Halo Files lives alongside Finder |
| Officially become the default folder viewer | Some apps' "Reveal in Finder" will still open Finder. An undocumented `NSFileViewer` preference is used by some file managers; not proposed for v2.8 |
| Read SIP-protected or other users' files without authority | Shown as "no access" |
| Search Mail or Messages content through Spotlight ([report](https://mjtsai.com/blog/2019/08/29/spotlight-excludes-mail-folder-on-macos-10-15/)) | Out of scope |
| Search Spotlight's Core Spotlight items from other apps | Some app content Spotlight shows will not appear |
| Force "Put Back" to work for items Halo trashes (to verify, S3) | Halo keeps its own journal |
| Download cloud-only files to search their content without consuming space | Cloud-only files are searched by name; content is not forced to download |

### 9.6 Reuse of existing Halo code

| Need | Reuse | Change needed |
|---|---|---|
| Drive index store, mount detection, Carbon hotkey | `feat/f051-external-drive-indexer` (`DriveIndexStore`, `DriveMonitor`, `HotkeyManager` rewrite) | Unmerged; expect rebase conflicts. Add FSEvents and full-disk scope, which its spec excluded |
| Floating panel | Clipboard / Quick Action / AI Quick Ask pickers | Extract one shared panel controller |
| Exact duplicates, similar photos | `DuplicateDetector`, `PerceptualDuplicateDetector` | Accept a file list; today size and count caps apply |
| Treemap / folder sizes | SpaceLens | Its 20,000-files-per-child cap undercounts; use the index |
| Traversal and cancellable stream | `FileSystemScanner` | Not suitable as the crawler: depth 5, skips hidden, yields at the end |
| Downloads grouping and organise | `DownloadsViewModel` | Becomes a saved arrangement |
| iCloud status | `ICloudDriveScanner` | Add download / evict |
| Send to device | `LocalShareManager.send(urls:to:)` | Verify HTTP status handling first: a rejected upload may look successful |
| On-device embeddings and parsing | `Core/RAG` (`Embedder`, `DocumentParser`) | It indexes only files the user adds, 500 documents max; meaning search stays per chosen folder |
| AI providers | F-046 | A file-search tool, off by default |
| Open-with / last used / icons | `NSWorkspace`, `AppScanner` | — |
| Security-scoped bookmarks | `BuildArtifactsViewModel` | For the sandbox fallback |
| Highlighting, code editing view | F-038 | — |
| Protected-access detection | `PermissionAuditor` | — |
| Subprocesses | `ShellReader` only | — |
| Sensitive-content patterns | `PrivacyPatternDatabase` | For FR-H4 |

New to the codebase: `NSMetadataQuery`, FSEvents and Quick Look (none are used on desktop today).

---

## 10. Privacy and file safety

### 10.1 File-operation rules (mandatory)

| # | Rule |
|---|------|
| SAFE-1 | Delete means `FileManager.trashItem` by default. `removeItem` is used only by the two commands in SAFE-10. |
| SAFE-2 | If a volume has no Trash and `trashItem` fails, **refuse**. Never fall back to deleting. |
| SAFE-3 | **Replace** on a name conflict first trashes the existing item, then writes. |
| SAFE-4 | **Move across volumes** is copy → verify (size, and hash for edits/large sets) → trash the source. `moveItem` across volumes removes the source and is not used. |
| SAFE-5 | Every copy is written to a temporary name and renamed on success; cancel or failure leaves the originals untouched. Halo's own partial copy is moved to Trash. |
| SAFE-6 | Confirmation for trash, permanent delete, empty trash, replace, batch rename, permission change and any operation on more than 50 items. The sheet lists what will change. |
| SAFE-7 | Operations on app bundles, `~/Library`, package contents or system paths show an extra warning; system paths are read-only. |
| SAFE-8 | Everything goes into the operation journal for undo. Undo checks the file is unchanged first and stops if it is not. |
| SAFE-9 | Never follow a symlink into a delete or recursive operation. |
| SAFE-10 | **Permanent Delete and Empty Trash** (owner requirement, 2026-12-28). A scoped exception to Halo's "always trash, never remove" rule. Separate commands with their own confirmation that lists the items, count and size and says **this cannot be undone**; Cancel is the default button. Never the target of ⌘⌫, never a fallback when trashing fails, never run by an AI tool, Shortcut or automation. Not offered for system paths. All `removeItem` calls live in one named file. Tests delete only files they created themselves. |

### 10.2 Privacy

- The index is a list of every file name on the Mac. It stays in `Application Support/Halo/finder/`, owner-readable only, excluded from backups and never synced.
- User-set exclusions (folders, volumes, patterns); "private folder" keeps content out of search; "Forget index" clears the tables.
- No file name, path, query or content in logs, Sentry events or breadcrumbs, or widgets. Source-scan test, as Lethe does.
- Network use: none for search. AI features are opt-in per use and show what is sent.
- The AI Assistant tool that can search files is off by default.

---

## 11. Performance targets

Reference machine: Apple silicon, internal SSD, **1 million files**. Targets to validate in spikes, not measured results.

| Measure | Target |
|---|---|
| Quick Search panel visible after hotkey | < 100 ms |
| Name results per keystroke (p95) | < 100 ms |
| First content results | < 500 ms |
| First scan, background, resumable | < 5 min; usable for scanned folders meanwhile |
| Change visible in results | < 5 s |
| Open a folder of 10,000 items | < 300 ms to first rows |
| Scroll 100,000 rows | No dropped frames at 60 Hz |
| Extra resident memory at idle | < 150 MB |
| Index size on disk | < 500 MB |
| Idle CPU | < 1% |

Crawling and reconciling pause on Low Power Mode and high load.

---

## 12. Phasing

Sizes are relative (S/M/L), not calendar estimates.

### Phase 0 — Spikes (gate)

| # | Question | Pass |
|---|---|---|
| S1 | `getattrlistbulk` + SQLite on a real home folder: scan time, size, query latency | Meets §11 |
| S2 | `NSMetadataQuery` with and without Full Disk Access: coverage and latency | Gaps documented |
| S3 | `trashItem` on internal, external, SMB, iCloud; does Put Back appear? | Behaviour table |
| S4 | AppKit table and card grid in SwiftUI with 100k items, thumbnails over translucent panels, inline rename, drag and drop | Meets §11 |
| S5 | ⌥Space via `RegisterEventHotKey`, panel over full-screen apps | Works without Accessibility |

### v2.8 — "Halo Files" (everything, decided 2026-12-28)

Built in this order, so that search is usable first. Nothing here moves to a later version without the owner's say.

| Order | Milestone | Content | Size |
|---|---|---|---|
| 1 | M1 | Index: crawler, store, watcher, exclusions, permission onboarding | L |
| 2 | M2 | Search engine, operators, plain-English chips, Spotlight content, ranking with frecency, "why" and "can't find it" | L |
| 3 | M3 | Quick Search panel and actions; search page with results, filters and saved searches | M |
| 4 | M6 | Inspector, Quick Look, Open With, share sheet, HaloShare, tags, copy path and details, move to Trash | M |
| 5 | M5 | Safe operations with journal and undo, rename, copy, move, drag and drop, Permanent Delete, Empty Trash | L |
| 6 | M4 | Browser window: list and icon views, sidebar, path bar, tabs, sort/group/flat | L |
| 7 | M7 | Sessions, Origin and Frecency arrangements | M |
| 8 | M8 | Dual pane, column and gallery views, batch rename, Drop Stack, small editors, compress/expand, version families, needs attention, projects, timeline, OCR and meaning search, external-drive catalogue, share-safely | L |

**Screen designs for M4 – M8 do not exist yet** (§15).

### Later
SFTP/S3, archive browsing, folder compare and sync, topic clustering, tidy suggestions, model-based questions, notarised build.

### 12.1 v2.8 acceptance criteria

| # | Criterion |
|---|---|
| AC-1 | A file created, renamed or trashed in Finder is reflected in Halo search within 5 s. |
| AC-2 | A hidden file and a file under a Spotlight-excluded folder are found by name. |
| AC-3 | A phrase inside a PDF is found, with a snippet. |
| AC-4 | §11 targets measured and recorded on a ≥1M-file machine. |
| AC-5 | A trashed result is recoverable from the macOS Trash; on a volume with no Trash the action is refused; a test asserts `removeItem` appears only in the SAFE-10 file. |
| AC-8 | Without Full Disk Access the module works and says what is missing. |
| AC-9 | Sandboxed build degrades to chosen folders with no crash or silent empty result. |
| AC-10 | No path or query appears in logs or Sentry payloads. |
| AC-11 | Every row in §6 marked **8**, and every FR, is clicked through in the running app. |
| AC-12 | Permanent Delete and Empty Trash require the SAFE-10 confirmation; tested only on files the test created. |
| AC-6 | Cancelling a large copy midway leaves source and destination consistent; replace and cross-volume move leave every original recoverable. |
| AC-7 | Undo reverses rename, move, copy and trash; it refuses safely when the file changed since. |

---

## 13. Risks and open questions

### Risks

| # | Risk | Mitigation |
|---|---|---|
| R-1 | **Scope.** The whole feature is in v2.8, and users compare with Finder's edge cases | Build in milestone order so search is usable first; keep Finder one keystroke away |
| R-2 | Apple tightens Full Disk Access or TCC | Feature degrades to chosen folders |
| R-3 | A file-operation bug loses data | §10, journal, tests on a scratch volume before UI |
| R-4 | macOS 27 Spotlight and Siri AI cover much of the language search | Lead on completeness, operators, explanation, arrangements and actions; local-only |
| R-5 | Index cost (disk, battery) on large or developer machines | Default exclusions for `node_modules`, `DerivedData` (searchable on request); throttling |
| R-6 | Dev-signed, un-notarised builds lose permissions or are blocked by Gatekeeper | Re-guide; notarise when the account exists |
| R-7 | Base-branch conflicts: v2.7 has many open PRs and the indexer branch is stale | Start after v2.7 merges |

### Owner decisions (2026-12-28)

| # | Question | Decision |
|---|----------|----------|
| OQ-1 | Name | **Halo Files** |
| OQ-2 | v2.8 scope | **Everything in v2.8** (replaces "search first" of 2026-12-27) |
| OQ-3 | Hotkey | ⌥Space, changeable |
| OQ-4 | Module | New sidebar module; copying the file path and other details must be easy |
| OQ-5 | Drive indexer | Revive its store and hotkey code |
| OQ-6 | Deletion | **Empty Trash and Permanent Delete are required** (SAFE-10) |
| OQ-7 | Build | Unsandboxed, with Full Disk Access |
| OQ-8 | AI | On-device only |
| OQ-9 | SFTP / remote | A later version |

---

## 14. Mobile parity (mandatory rule)

Study recorded in [`../HALO_MOBILE_ROADMAP.md`](../HALO_MOBILE_ROADMAP.md) §9.

- **iOS 🟡 Adapt:** no whole-device access. Only Halo's own files and folders the user picks ([directory access](https://developer.apple.com/documentation/uikit/providing-access-to-directories)). No Quick Search over other apps.
- **Android 🟡 Adapt:** a file manager is a permitted use of [All files access](https://support.google.com/googleplay/android-developer/answer/10467955?hl=en), subject to Play review; other apps' private folders stay closed. Sideloaded builds avoid the review but not the permission.
- **Priority P2,** after the desktop v2.8. The query syntax and arrangement rules should be written as portable specs with shared fixtures.

---

## 15. Screen design (v2.8)

Static screens for the search surfaces, **approved by the owner on 2026-12-27**. All file names and figures in them are made up, and they still carry the working name "Halo Search".

**Not designed yet, needed before their UI is built:** the browser window and its views, copy/move progress and conflicts, undo, the Permanent Delete and Empty Trash confirmations, and copy-path controls.

| Screen | Covers |
|---|---|
| [Layouts and flow](F-077-screens/00-wireframes.png) | — |
| [Quick Search, empty query](F-077-screens/01-quick-search-empty.png) | FR-Q1, FR-Q5 |
| [Results with understood filters and preview](F-077-screens/02-quick-search-results.png) | FR-S1, S6, S7 |
| [Action menu](F-077-screens/03-quick-search-actions.png) | FR-O2, FR-Q3 |
| [Nothing found: why, and the fix](F-077-screens/04-nothing-found.png) | FR-S8 |
| [Search page with inspector](F-077-screens/05-search-page.png) | FR-S9, FR-P1–P5 |
| [Move to Trash confirmation](F-077-screens/06-trash-confirm.png) | SAFE-1, 2, 6 |
| [First run: choose places](F-077-screens/07-first-run.png) | §9.4 |
| [Search settings](F-077-screens/08-settings.png) | §10.2, D6 |
| [Banners and states](F-077-screens/09-states.png) | §9, §11 |

**Visual direction: floating, not boxed** (owner request, 2026-12-27: a modern look instead of the boxed look of Finder and similar apps)

- Translucent panels float over the desktop: a pill search bar, a results surface, a sidebar card, an inspector card and a bottom action dock. Corner radius 14–32.
- No divider lines and no column grid. Grouping comes from spacing and soft fills; buttons and filters are pills.
- Thumbnails first. The search page shows a card grid grouped by time, with a list view as a toggle for dense work.
- One accent gradient (`haloAccent` to `haloAccent2`) marks the selection and the primary button.

**Implementation notes**

- macOS 13 is the floor, so translucency uses `NSVisualEffectView` materials. Newer system glass effects are optional, behind an availability check.
- With Reduce Transparency on, panels become solid `haloSurface`; with Increase Contrast on, they gain a visible border.
- The card grid needs an `NSCollectionView` (D7) with lazy, cancellable Quick Look thumbnails and a placeholder while loading. Spike S4 covers it, including blur cost while scrolling.
- Halo stays dark only. Secondary and tertiary text are lighter than `haloText2`/`haloText3` so they stay readable on translucent panels.
- The rest of Halo keeps its current card style. Whether to bring this look to other modules is a separate decision.
- Focus stays in the search field while the arrow keys move the selection. The inspector shows beside results from 1100 px wide; below that it is a toggle.
- Partial index, missing permission and unavailable content search are always stated on screen.
- Not yet designed: list view, saved-search editor, "+ Filter" menu, tag editor, hotkey recorder, share and HaloShare device pickers.
