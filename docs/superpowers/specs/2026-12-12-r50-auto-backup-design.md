# R50 Auto Backup for iPadOS — Design

Status: DRAFT (awaiting owner approval). Feasibility: see `docs/feasibility-report.md`.
Date: 2026-12-12

## 1. Intent

The owner shoots with a Canon EOS R50 and carries an iPad Pro M5 (11-inch) and a
Kingston XS1000 2 TB USB-C SSD. They want to get every original file off the camera's
SD card (or the camera itself) and onto the SSD, using as little interaction as
possible, and to *know* that the backup is complete and bit-identical.

This is a backup tool, so being correct matters more than being automatic, and
automatic matters more than looking good. If a file is not on the SSD and verified,
the app must say so in plain terms.

## 2. Goals, non-goals, anti-goals

**Goals**
- Copy original CR3, JPEG, HEIF, and MP4 files byte for byte to the SSD.
- Put every file into a dated folder structure, using the capture date (owner decision).
- Verify every copy with SHA-256 before marking it as backed up.
- Detect duplicates across sessions so "only new files" really means new.
- Survive an SSD or SD unplug, an app kill, or a crash in the middle of a backup,
  then resume safely.
- Write a backup report for every run.
- Use the fewest taps that iPadOS honestly allows.

**Non-goals**
- Editing, previewing, rating, or culling photos.
- Uploading to the cloud.
- Syncing with Canon Camera Connect's private data.
- Being a general-purpose file manager.

**Anti-goals** (failures even if everything else works)
- Marking a file as backed up when it wasn't verified on the SSD.
- Modifying or deleting anything on the source, ever.
- Overwriting any existing file on the SSD.
- Dropping any file without saying so. Every file found must end up in the report as
  copied, duplicate, failed, or ignored, with a reason.
- Claiming that the app works in the background or unattended when iPadOS doesn't
  actually allow it.

## 3. Constraints

- The owner has **no Mac**. Development happens on Windows. The app is built and
  tested by GitHub Actions on macOS runners, in a **public** GitHub repo (free,
  unlimited macOS minutes).
- **Installation** is through **Swift Playgrounds on the iPad** with a free Apple ID. No
  paid Apple Developer Program for now.
  - Consequence (from research): the Playgrounds build has no background modes and
    unreliable App Shortcuts. Continuing a backup in the background and Shortcuts
    actions are therefore **deferred** until an Xcode-built, paid-account release. The
    engine is shaped so they can be added later without restructuring.
- Target: iPadOS 26 or later (27 is current), tested on the iPad Pro M5. The deployment
  target is the lowest version Swift Playgrounds builds for, but no lower than 17.
  Swift 6, SwiftUI.
- No third-party runtime dependencies.
  - XcodeGen is used only on CI, to generate the Xcode project used for UI tests. It
    never ships in the app.
- The simulator cannot exercise real hardware (SD reader, R50 over USB, XS1000).
  Hardware behavior is validated manually with the Phase 5 checklist.

## 4. Approaches (build and distribution)

| Approach | Trade-off | Decision |
|---|---|---|
| Cloud CI + TestFlight (paid developer account) | Full capabilities, signed builds that last 90 days, costs $99/year | Not chosen (cost) |
| **CI tests on simulator + install via Swift Playgrounds** | Free, and every installed build has passed the test suite. Some entitlements may be unavailable in Playgrounds. | **Chosen** |
| CI-built IPA + free sideload from Windows (for example Sideloadly) | Free, but builds expire every 7 days. A backup tool that silently stops launching is unacceptable. | Rejected |

How the chosen approach works:
1. Push to the public repo.
2. CI runs the unit tests and UI tests.
3. Only if everything passes, CI assembles `R50Backup.swiftpm` and publishes it as a
   downloadable artifact or release.
4. The owner opens that artifact in Swift Playgrounds on the iPad.

## 5. Decisions made with the owner

- No Mac; build and test on a GitHub Actions macOS runner; public repo.
- Install through Swift Playgrounds, gated on CI passing.
- Session folders are grouped by **capture date**, not backup date.
  - A run that spans several shooting days writes into several session folders.
  - A later run that finds more files from an existing day reuses that day's folder.
  - The year folder is the capture year.

## 6. Architecture

The code is split into separate modules. Everything that does not need UIKit, SwiftUI,
or real hardware lives in `BackupCore` (a plain Swift package) so it can be unit tested
on CI.

```
BackupCore (Swift package, no UI)
├── Sources      MediaSource protocol; FolderSource (SD card / any folder via security-scoped URL)
├── Inventory    enumerate source → [SourceItem] (name, size, dates, source id); camera system files flagged
├── Classify     content sniffing (magic bytes / ISO-BMFF brands), MP4 video-track dimensions, capture date
├── Plan         session path resolution, duplicate check against Ledger, capacity preflight → BackupPlan
├── Transfer     streaming copy with inline SHA-256, temp-file + atomic rename, timestamp preservation
├── Verify       re-read destination bypassing cache (F_NOCACHE), SHA-256 compare
├── Ledger       append-only record of verified files, stored on the SSD (+ mirror in app container)
├── Journal      per-run job state for crash/unplug recovery
├── Report       JSON + human-readable text + CSV per run
└── FileSystem   protocol over FileManager/FileHandle, with a fault-injecting test double

App (SwiftUI, iPadOS only)
├── CameraSource   ImageCaptureCore adapter conforming to MediaSource (Mode B, gated on the spike);
│                  streams ICCameraFile.requestReadData chunks straight into the Transfer pipeline
├── Access         document picker, bookmarks (best effort), drive identity check, one-tap re-pick
├── Engine         BackupEngine actor orchestrating Plan → Transfer → Verify → Report, publishing progress
├── Lifecycle      foreground-only run: idle timer off; on leaving foreground, beginBackgroundTask
│                  (~30 s) to flush the journal and pause cleanly → "Resume Backup" on return
└── UI             Dashboard, History, Settings
(deferred, paid-account build: BGContinuedProcessingTask, App Intents/Shortcuts)
```

Data flow:

```
Source (SD folder | camera) ──Inventory──► SourceItems
     ──Classify──► ClassifiedItems (category, captureDate, isSystemFile)
     ──Plan (Ledger, capacity)──► BackupPlan {toCopy, duplicates, ignored} ──► Journal (written to SSD)
     ──Transfer (per file: read → hash → write .part → fsync → rename → set dates)──► Journal: copied
     ──Verify (re-read SSD, compare hash)──► Journal: verified ──► Ledger append
     ──Report──► 05_BACKUP_REPORT in each touched session + .r50backup/runs/
```

A file is "backed up" only once it has a Ledger entry, and the Ledger is written only
after verification passes.

## 7. Folder layout and naming

```
<SSD root chosen by user>/
└── Canon_R50/
    ├── .r50backup/            app state on the SSD (hidden)
    │   ├── volume.json        drive identity (UUID made by the app), used when a bookmark fails
    │   ├── ledger.jsonl       one line per verified file
    │   ├── jobs/<jobId>.json  journal of in-progress / interrupted runs
    │   └── runs/<runId>.json  full report of every run (history)
    └── 2026/
        └── 2026-12-10_Session/
            ├── 01_RAW/        CR3
            ├── 02_JPEG/       JPG/JPEG
            ├── 03_VIDEO_4K/   MP4 whose video track is ≥ 3840×2160 (either orientation)
            ├── 04_OTHER/      MP4 below 4K, HEIF/HIF, anything unrecognised
            └── 05_BACKUP_REPORT/
```

- Keeping the ledger on the SSD means duplicate detection survives an app reinstall,
  which matters because Playgrounds reinstalls are common. The app keeps a mirror copy
  so it can show history while the SSD is unplugged.
- The original filename is always kept.
  - If a *different* file with the same name already exists in the target folder, the
    copy gets the suffix `_v2`, `_v3`, and so on (for example `IMG_1234_v2.CR3`). This
    happens when Canon's file counter wraps around.
  - The rename is recorded in the report.
- Existing files are never overwritten.
- Timestamps: the copy's modification date is set to the source's, and its creation
  date as well where the filesystem allows. On exFAT this is UNVERIFIED and goes on
  the hardware checklist.

## 8. Classification

The category comes from the file's *content*, not its extension. If the two disagree,
the content wins and a warning is logged in the report.

| Content signature | Category |
|---|---|
| ISO-BMFF `ftyp` brand `crx ` | RAW (CR3) |
| `FF D8 FF` | JPEG |
| ISO-BMFF `ftyp` `heix`/`heic`/`mif1` | OTHER (HEIF; the R50 writes it in HDR PQ mode) |
| ISO-BMFF video (`moov` with a `vide` handler track) | 4K if `max(w,h) ≥ 3840 && min(w,h) ≥ 2160` (from `tkhd`/sample description), otherwise OTHER |
| anything else | OTHER (copied anyway) |

- The MP4 box parser is pure Swift, reads only the box headers it needs, and is unit
  tested with synthetic files. AVFoundation is not required.
- **Camera system files** are not copied: `CANONMSC/`, `*.CTG`, `MISC/`, `._*`, and
  `.DS_Store`. They are listed under "Ignored (camera/system file)" in the report, so
  nothing is skipped silently.

**Capture date** (used to pick the session folder):
1. Stills (CR3/JPEG/HEIF): EXIF `DateTimeOriginal` through ImageIO
   (`CGImageSourceCopyPropertiesAtIndex`), read as the camera's local wall-clock time.
2. MP4: the `mvhd` creation time. Whether Canon writes it as UTC or as local time is
   UNVERIFIED and is a hardware checklist item (shoot a clip near midnight).
   *Builder's call:* if it turns out to be UTC, it is converted using the
   `OffsetTimeOriginal` of the nearest-in-time still on the same source. If no still
   has an offset, the iPad's current time zone is used and the file is flagged in the
   report. The Ledger stores the **raw** timestamp, not the derived folder date, so
   changing this rule later never breaks duplicate matching.
3. If neither is available, use the file's modification date and flag the file in the
   report.

## 9. Duplicate detection

- **Candidate duplicate:** the Ledger already has an entry with the same original name,
  size, and capture date.
- **Confirmed duplicate:** the source file's SHA-256 matches that Ledger entry *and* the
  file is still present at its recorded SSD path. Confirmed duplicates are skipped and
  counted.
- **Same content under a different name** (rare; normally only possible if someone
  renamed a file) is noticed only *after* copying, when the inline hash matches an
  existing Ledger entry. *Builder's call:* the new copy is kept, because the app never
  deletes a correctly written file. It gets its own Ledger entry, and the report lists
  it under "copied — same content already at <path>". Catching these before copying
  would need an extra full read of the whole card, which isn't worth it.
- **Mode "only new files"** (default): candidates are confirmed by hash before they are
  skipped. *Builder's call:* this costs a full read of the source for every candidate,
  but it is the only way to be sure. A "quick" mode that trusts name + size + date can
  be added later if it proves too slow on full cards.
- **Mode "all files" = full re-check of the card** (owner decision):
  - Every source file is read and hashed, regardless of the Ledger shortcut.
  - It is skipped only if a Ledger entry with the same hash exists **and** that SSD file
    is present with the same size.
  - Everything else (missing, or the SSD copy is damaged or absent) is copied.
  - It never creates byte-identical second copies.
  - Intended use: before formatting the card. The report labels the run "full card
    check".
  - A damaged SSD copy is not overwritten. The fresh copy gets a `_vN` name, and the
    damaged file is flagged in the report for the owner to delete.
- If a Ledger entry's SSD file is missing, the item is treated as not backed up and is
  copied again. The report notes it.

## 10. Transfer, verification, and recovery

**Per file:**
1. Open the source read-only. Nothing is ever written to the source.
2. Stream it in 8 MiB chunks. Each chunk goes into an incremental SHA-256 hash and is
   written to `<dest dir>/.<name>.r50part`.
3. `synchronize()` (fsync) the part file, close it, rename it to the final name, and set
   the timestamps.
4. Journal state becomes **copied**.
5. Verify: reopen the destination with `F_NOCACHE`, so the bytes come from the SSD and
   not from memory, hash it, and compare with the source hash.
   *Builder's call:* this read-back is the verification standard, the same one
   professional offload tools use. Whether `F_NOCACHE` really bypasses the cache on
   iPadOS's exFAT driver can't be observed from inside an app, so the limitation is
   stated in `known-limitations.md`. **Verify Backup**, run after unplugging and
   replugging the SSD, is the stronger check, and the report records whether a session
   has had one.
   - Match: journal state becomes **verified** and a Ledger entry is appended.
   - Mismatch: delete the bad copy, retry once, then mark the file **failed**.

**Before starting:** check that the SSD's free space covers the bytes to copy plus a
margin of 1% or 512 MB, whichever is larger. If it doesn't, the run is blocked and the
app shows how much space is needed versus how much is available. The space check runs
again at intervals during the run.

The research found the capacity keys may be unreliable on external drives. If capacity
can't be read, the dashboard shows "Free space: unknown" and the pre-flight check
becomes a warning instead of a block. If the drive fills up mid-copy (`ENOSPC`), the
run stops cleanly, the partial file is deleted, and the run is marked INCOMPLETE.

**Unplugging the SSD or the source:**
- iOS has no unmount notification, so an unplug shows up as an I/O error such as
  `EIO`, `ENXIO`, or `ENOENT`, or as an unreachable destination.
- On that error, the run is set to **interrupted**: the journal is flushed (if the SSD is
  still reachable; it is also mirrored in the app container), and the UI shows a red
  warning naming what was disconnected.
- No verified data is lost, because verified files are already in the Ledger.

**Resuming** (also offered on launch whenever an unfinished journal exists):
1. Delete any stale `.r50part` files.
2. Files in state *copied* are verified.
3. Files in state *pending* are copied, which needs the same source to be reconnected.
   *Builder's call:* the source is matched **per file**, not per card. Every pending
   file must exist at the same relative path with the same size and modification date
   (or the same camera object, for Mode B). Files that don't match are reported as
   "source changed — not resumed" and are re-planned in a new run. The volume UUID, if
   it can be read (added to the spike), is only used to show "same card / different
   card" in the UI.
4. If the source is not available, the app can still verify what was already copied,
   and the report says the run is incomplete.

**Verify Backup** (a separate action) re-hashes the files on the SSD against the Ledger,
for a whole session or for everything, and reports any mismatched or missing files.

## 11. Report (per run)

Each run writes the report in three forms:
- `report_<runId>.json` (machine-readable)
- `report_<runId>.txt` (human-readable summary)
- `files_<runId>.csv` (one row per file)

The report is written into `05_BACKUP_REPORT/` of every session folder the run touched,
and also to `.r50backup/runs/`.

It contains:
- Session date(s) and the run's start and end times
- Source: device type, plus volume name/UUID or camera model/serial
- Total files discovered
- Counts: RAW, JPEG, video (4K and other), other, and ignored system files
- Total source size
- Files copied and verified, failed (with the reason), duplicates skipped, renamed (`_vN`)
- Verification results
- Warnings: extension/content mismatches, capture date taken from the filesystem
- Final status: **COMPLETE** only if every non-ignored file ended up verified or a
  confirmed duplicate. Otherwise **INCOMPLETE**, with the count of files outstanding.

## 12. User interface

The UI is built last. The core and the hardware spikes come first.

**Dashboard** (single screen):
- Status tiles: Camera, SD card / source folder, SSD (name, free/total space), and the
  current run.
- Progress: files discovered; copy progress (files, bytes, speed, time left); verify
  progress.
- Result banner: green COMPLETE, amber INCOMPLETE, or red with the reason
  (SSD disconnected, not enough space, source missing).
- Actions: **Start Backup**, **Resume Backup** (shown when a journal exists),
  **Verify Backup**, **Open Backup Folder** (opens the Files app at that folder through
  a `shareddocuments://` URL; UNVERIFIED for external volumes), and **History**.

**Other screens:**
- **History:** list of past runs from the run reports; tap one to see its summary and
  failed files.
- **Settings:** choose the SSD destination folder (document picker, saved as a bookmark),
  choose the default mode (only new files / all files), and choose the source.

## 13. Automation (what iPadOS actually allows)

What the app will do on the free build path:
1. The user plugs in the SD reader (or camera) and the SSD, then opens the app.
2. While the app is open, it checks every few seconds whether the saved source and
   destination folders are reachable, and listens for `ICDeviceBrowser` camera events.
   The tiles turn green as each device appears.
3. If a bookmark no longer resolves, the tile says "Tap to reconnect". One document
   picker step follows, and the app confirms the drive by its `volume.json` identity.
4. The app shows the count of new files and the space needed.
5. The user taps **Start Backup**.
6. The app must stay open. The screen is kept awake, and a banner says so.
7. If the user leaves anyway, the run pauses cleanly and offers **Resume Backup** on
   return.

What it will not do: start on connect, run in the background, or offer Shortcuts
actions. iPadOS doesn't allow the first two at all, and the Playgrounds build can't do
the rest (see the feasibility report). Nothing in the UI implies otherwise.

**Mode C (wireless):** a documented workflow only.
1. Camera Connect transfers the wanted shots to the iPad for quick use.
2. Later, the card is backed up with Mode A, which remains the authoritative, verified
   copy.

A "back up from Photos" source is not built, because Photos may not return
byte-identical originals.

## 14. Repository and CI

```
/README.md
/docs/feasibility-report.md
/docs/architecture.md            (diagrams)
/docs/build-and-install.md
/docs/hardware-validation-checklist.md
/docs/known-limitations.md
/Packages/BackupCore/            Package.swift, Sources/, Tests/ (Swift Testing)
/App/Sources/                    SwiftUI app, adapters, intents
/App/UITests/
/project.yml                     XcodeGen spec → R50Backup.xcodeproj (CI only)
/scripts/make-playground.sh      assembles R50Backup.swiftpm from Packages/ + App/
/.github/workflows/ci.yml
```

CI steps (macOS runner, latest stable Xcode):
1. `xcodebuild test` on BackupCore against an iPad simulator.
2. Generate the project with XcodeGen, then build the app and run the UI tests on the
   iPad simulator.
3. Assemble `R50Backup.swiftpm` and check that it builds for the iOS simulator.
4. Upload it as an artifact. Steps 3–4 run only if steps 1–2 pass.

UI tests launch the app with a `-UITestFixtures` argument. This points the source at a
bundled fixture folder and the destination at a temporary folder, because XCUITest
can't reliably drive the system document picker. The tests then run
Start → verified → History.

## 15. Testing

**Unit tests** (BackupCore):
- Classification:
  - magic bytes for each type
  - extension mismatch
  - MP4 4K / FHD / vertical 4K / no video track
  - truncated or corrupt headers
- Capture date and session path:
  - EXIF present
  - fallback to the file date
  - year boundary
- Duplicates:
  - same name with different content (gets `_v2`)
  - same content with a different name
  - duplicates across sessions
  - Ledger entry whose SSD file is missing
- Integrity:
  - SHA-256 known-answer vectors
  - a destination corrupted after copy is detected
  - a `.r50part` file is never marked verified
- Recovery, using the fault-injecting file system:
  - I/O error mid-copy, then resume completes
  - stale part files are cleaned up
  - a source swapped for a different card is rejected
- Capacity: not enough space blocks the run.
- Report: counts and COMPLETE/INCOMPLETE logic.

**UI tests:** the primary workflow on fixtures, the "not enough space" warning
(injected), and the history list.

**Hardware:** the Phase 5 checklist (separate document).

## 16. Phases

0. **Feasibility** (done): `docs/feasibility-report.md`.
1. **Spike app** (throwaway, install via Playgrounds). It proves the APIs work on the
   real iPad before anything else is built. It is a bare screen of buttons and
   results, and it checks:
   - Playgrounds compiles ImageCaptureCore and CryptoKit.
   - The app can pick the SD card and the XS1000.
   - It can copy and SHA-256 one file, including one larger than 4 GB.
   - Free-space keys return a value.
   - File dates can be set on exFAT.
   - Bookmarks resolve after replug and relaunch.
   - The SD card's volume UUID and name can be read.
   - Free background test: does a Playgrounds build accept
     `BGTaskSchedulerPermittedIdentifiers` through `additionalInfoPlistContentFilePath`,
     and can it submit a `BGContinuedProcessingTask` that keeps copying after the user
     switches apps? If yes, background continuation moves into Phase 4 at no cost.
     If no, the free fallback is a CI-built app sideloaded with a free Apple ID (re-signed
     every 7 days, for example by AltStore's auto-refresh from the Windows PC). That is
     the owner's choice, made after the spike.
   - The R50 is detected, CR3/JPEG/MP4 are listed, and one download hash equals the
     same file's hash from the card.
   The results go back into the feasibility report and decide whether Mode B is built.
2. **MVP:**
   - BackupCore: inventory, classify, plan, transfer
   - minimal dashboard
3. **Reliability:** verification, Ledger, journal and resume, reports, and the full tests.
4. **Automation (free path):** foreground device and folder detection, the one-tap
   reconnect flow, and the reduced-tap Start flow. Shortcuts and background
   continuation are not in this phase. They wait for a paid-account Xcode build.
5. **Hardware validation** using the checklist.

## 17. Left to the builder

- Exact chunk size, retry and back-off details, and the polling interval.
- The JSON field names in the ledger, journal, and report.
- Visual styling, within native SwiftUI defaults.
- How Playgrounds packaging is assembled (copy versus local-package reference),
  whichever builds reliably.

## 18. Open items settled only by the Phase 1 spike

See the "Items only hardware can settle" section of `docs/feasibility-report.md`. If
the spike fails, the affected part changes as follows:
- **ImageCaptureCore fails:** Mode B is dropped, and the app explains why and uses
  Mode A.
- **Large files fail on exFAT:** the app warns and recommends formatting the XS1000 as
  APFS, which iPadOS can do itself.
- **Date setting fails:** dates are recorded in the report and ledger only.
