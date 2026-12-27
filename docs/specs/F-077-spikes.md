# F-077 — Phase 0 spike results

Measured 2026-12-27. Spike code is in [`spikes/f077/`](../../spikes/f077/); it is not part of any app target. Spec: [`F-077-halo-finder.md`](F-077-halo-finder.md).

**Machine:** Apple M5, 24 GB, macOS 27.0.1, internal APFS SSD, plus an external APFS SSD. **The test process did not have Full Disk Access or Accessibility.** Only counts and timings were recorded; no file names or paths from the machine.

## Verdicts

| Spike | Verdict | Change to the plan |
|---|---|---|
| S1 name index | **Go, with a change** | Search an in-memory table; SQLite only stores it. No FTS5 |
| S2 Spotlight | **Go, with a change** | Use word-prefix content predicates; never wait for a query to finish |
| S3 Trash | **Go** | SMB untested |
| S4 table and grid | **Go, with a change** | Request thumbnails only for cells that stay on screen; cap the cache by cost |
| S5 hotkey and panel | **Go** | A physical keypress still needs checking by hand |

## S1 — scan and name search

The home folder holds **3.34 million entries**, over three times the §11 reference size. `~/Library/Containers` and `Group Containers` were skipped (reading them prompts the user), and 52 folders were unreadable.

| Measure | Result |
|---|---|
| First scan and insert, 4 threads | 31 s (107,000 entries/s). The file cache could not be purged, so this is not a true cold scan |
| Walk only, warm: 1 / 4 / 8 threads | 110 s / 29 s / 22 s |
| `FileManager` enumerator, for comparison | 121 s |
| Index on disk: tables only / with FTS5 trigram `detail=none` / `detail=full` | 190 / 304 / 434 MB |

Per-keystroke latency over 3.33 million rows, 243 queries typed one letter at a time:

| Approach | p50 | p95 |
|---|---:|---:|
| SQLite `LIKE` scan (what the drive-indexer branch does) | 391 ms | 572 ms |
| FTS5 trigram, first 50 unranked | 2 ms | 8 ms |
| FTS5 trigram, ranked | 85 ms | 895 ms |
| In-memory table, substring | 27 ms | 43 ms |
| In-memory table, substring and subsequence | 54 ms | 96 ms |

Unranked FTS5 is fast but cannot rank, match initials or subsequences (FR-S4, FR-S5), or serve queries under three letters. So the index is held in memory and `DriveIndexStore`'s search is not reused; its SQLite approach is.

### The M1 code measured against §11

`spikes/f077/m1_bench.swift` runs the real `Halo/Core/Finder` sources.

| Measure | Target | 1.75 M entries (default exclusions) | 3.34 M (everything) |
|---|---|---|---|
| Name results per keystroke, p95 | < 100 ms | 27 ms | 50 ms (max 101) |
| First scan | < 5 min | 22 s | 37 s |
| Launch: load from disk | — | 1.7 s | 2.0 s |
| Memory after a launch | < 150 MB | **198 MB** | **285 MB** |
| Memory right after a first scan | — | about 290–400 MB | about 420–620 MB |
| Index on disk | < 500 MB | 126 MB | 225 MB |
| Create / rename / trash visible | < 5 s | 0.5 / 1.0 / 1.0 s | — |

A synthetic index of 1 million names searched at p95 17–26 ms and took 85 MB.

**Memory:** about 110 MB per million entries, so the target holds at the 1-million reference size but not on this machine. Memory after a first scan stays higher until restart. Both are open items.

Other findings:
- Listing a cloud-only folder must be prevented from downloading it (`IOPOL_MATERIALIZE_DATALESS_FILES_OFF`); such a folder then reads as an error, which is correct.
- Change notifications use real paths, so chosen folders must be resolved with `realpath` (`/tmp` is `/private/tmp`).
- The drive-indexer's Carbon `HotkeyManager` rewrite is sound and reusable.

## S2 — `NSMetadataQuery`

Test files were created by the spike and then looked up by a unique word.

| Place | By name | By content |
|---|---|---|
| Home folder, hidden file, `~/Library/Application Support`, `node_modules`, folder with `.metadata_never_index`, PDF, iCloud Drive, external SSD | found | found |
| `~/Library` (a plain subfolder) | found | **not found** |
| Inside a hidden folder | **not found** | **not found** |
| Inside a `*.noindex` folder | **not found** | **not found** |

"Not found" means not within 90 s. A renamed file appeared under its new name after 1.4–1.7 s.

| Content query, local computer, seven words | First results, median / worst | Finished, median / worst |
|---|---|---|
| `kMDItemTextContent LIKE[cd] '*word*'` | 122 ms / 1064 ms | 1643 ms / 20 s (cut off) |
| `kMDItemTextContent == "word*"cdw` | **9 ms / 26 ms** | **65 ms** / 20 s (cut off) |

The two return somewhat different counts, since one matches inside words. §11's "first content results < 500 ms" is met with the word-prefix form. Broad words can take over 20 s to finish, so results must stream and the query must be capped.

**Not tested:** anything with Full Disk Access granted; a volume with Spotlight turned off.

## S3 — `trashItem`

Each row used a file the spike had just created.

| Place | Result | Goes to | Put Back record written |
|---|---|---|---|
| Internal APFS | trashed | `~/.Trash` | yes |
| External SSD (APFS, ownership ignored) | trashed | volume `.Trashes` | could not read without Full Disk Access |
| iCloud Drive | trashed | iCloud `.Trash` | none found |
| iCloud Drive, cloud-only file | trashed, **stayed cloud-only** | iCloud `.Trash` | — |
| Disk image HFS+ / ExFAT / FAT32 | trashed | volume `.Trashes` | yes |
| Volume where `.Trashes` cannot be a folder | **refused** (`NSCocoaErrorDomain` 512), original untouched | — | — |

`NSWorkspace.recycle` behaved the same, so `trashItem` stays (SAFE-1, SAFE-2 hold).

**Not tested:** SMB or any network volume (none available); whether Finder actually offers **Put Back** (the record was read from `.DS_Store`, not clicked).

## S4 — AppKit table and card grid, 100,000 items

Hosted in SwiftUI over an `NSVisualEffectView` panel, scrolled by a display link asking for 60 Hz. "Late" means a frame gap over 25 ms.

| Measure | Table | Grid (custom layout) | Grid (flow layout) |
|---|---|---|---|
| First rows on screen (target < 300 ms) | 34 ms | 57 ms | 45 ms |
| Reorder and reload | 28 ms | 55 ms | 32 ms |
| Late frames at 1,200 pt/s | 0.8 % | 0.6 % | 0.8 % |
| Late frames at 6,000 pt/s | 1.3 % | 4.8 % | 4.1 % |
| Late frames dragging the scroller through all items | 8 % | **99 %** (about 24 fps) | **99 %** (about 30 fps) |
| Memory while scrolling | 59–76 MB | up to 367 MB | up to 363 MB |

The scroller-drag case stays at about 30 fps even with no thumbnails at all: every card on screen is replaced on every frame. Waiting 80 ms before asking for a thumbnail, with a 40 MB cache, cut memory to about 140 MB and requests from 5,816 to 1,737. The flow layout was no worse than the custom one.

So §11's "no dropped frames" holds for scrolling, not for dragging the scroller across 100,000 cards. A search shows far fewer results than that; accepted.

**Not tested:** a real drag to another app (only the pasteboard writer was checked); inline rename beyond the field editor opening; Reduce Transparency.

## S5 — ⌥Space

| Check | Result |
|---|---|
| `RegisterEventHotKey` for ⌥Space, ⌥⇧Space, ⌃⌥Space, ⌘⇧Space, without Accessibility | all succeed |
| Same, sandboxed (ad-hoc signed) | all succeed |
| Non-activating panel over another app's full-screen window, menu-bar-only and Dock app | on screen, key window, other app stays frontmost |
| Time until on screen (target < 100 ms) | 11–16 ms median, 53 ms worst |

**Not tested:** that pressing the keys calls the handler (posting a synthetic key needs a permission the test process lacked); conflicts with a launcher that already owns ⌥Space.
