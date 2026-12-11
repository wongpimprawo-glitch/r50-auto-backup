# Phase 1 — Hardware Spike Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a throwaway iPad app, installed through Swift Playgrounds, that proves or disproves each hardware assumption in the feasibility report. Each probe produces a PASS, FAIL or INFO line in a report the owner can send back.

**Architecture:**
- One Swift Playgrounds app package (`R50Spike.swiftpm`), a single screen with one button per probe, plus a shared log.
- A CI script derives a second variant (`R50SpikeBG.swiftpm`) that adds the background-task Info.plist keys. A Playgrounds rejection of those keys therefore can't block the main spike.
- GitHub Actions compiles both variants for the iOS simulator and uploads them as zip artifacts.
- There is no Mac and no local compiler. **CI is the only build check.**

**Tech Stack:** Swift (tools 5.9, language mode 5), SwiftUI, CryptoKit, ImageCaptureCore, BackgroundTasks, GitHub Actions on `macos-26`.

**Spec:** `docs/superpowers/specs/2026-12-12-r50-auto-backup-design.md` (§16 Phase 1, §18) and `docs/feasibility-report.md` (section "Items only hardware can settle").

## Global Constraints

- Throwaway spike. It has no unit tests; the CI build is its gate. None of its code is carried into the product without passing back through review.
- There is no Mac. Every compile happens on GitHub Actions; nothing is built locally on Windows.
- The repo is **public**. Commit no personal data: no names, emails, serial numbers or file hashes from the owner's cards. Bundle IDs use `io.github.r50backup.*`.
- No third-party dependencies in the app.
- The spike **never writes to, renames, or deletes anything in the source (SD card or camera)**. It writes only inside the destination folder the user picked, under a `R50Spike_Test/` subfolder.
- Deployment target is iPadOS 17.0, and the device family is iPad only. iOS 26 APIs go behind `if #available(iOS 26.0, *)`.
- Package layout follows the Swift Playgrounds app template: `targets: [.executableTarget(name: "AppModule", path: ".")]`.

## Review Focus

1. **User cancels a folder picker.** The probe logs `INFO cancelled` and the app stays usable. It must not crash or log FAIL. (Task 2)
2. **SSD unplugged mid-write.** The copy or large-file probe catches the I/O error, logs `FAIL <probe>: <errno/description> after <bytes> bytes`, closes its handles, and the app keeps running. (Task 3)
3. **Picked "destination" is actually on the iPad's internal storage, not the SSD.** The volume probe prints the volume name and format so this is obvious, and the copy probe prints the volume name with its result. (Task 2, Task 3)
4. **R50 in the wrong USB mode, or off.** The camera probe logs `INFO no camera found after 20 s — check camera menu "Choose USB connection app" = Photo Import/Remote Control` and doesn't hang. (Task 4)
5. **App killed or backgrounded mid-probe.** Every log line is appended to a file in the app's Documents folder as it is written, so the report survives termination. Relaunching shows the previous lines, marked `— app relaunched —`. (Task 1)

---

## File Structure

```
.gitignore
README.md                                   one-paragraph project intro + link to docs
.github/workflows/spike.yml                 build both variants on macos-26, upload zips
scripts/make-bg-variant.sh                  copies R50Spike.swiftpm → R50SpikeBG.swiftpm, injects BG plist + flag
Spike/R50Spike.swiftpm/
  Package.swift
  SpikeApp.swift                            @main App
  ContentView.swift                         probe buttons + log list + export buttons
  SpikeLog.swift                            log model, file persistence, report text
  Pickers.swift                             folder picking + bookmark save/resolve
  Probes/VolumeProbe.swift                  capacity, UUID, name, format, date-setting
  Probes/CopyHashProbe.swift                streaming copy + SHA-256 + F_NOCACHE read-back; 4.5 GB synthetic
  Probes/CameraProbe.swift                  ImageCaptureCore detect/authorize/list/stream-hash
  Probes/BackgroundProbe.swift              BGContinuedProcessingTask (compiled only with BG_PROBE)
docs/spike-test-procedure.md                owner's step-by-step on the iPad
docs/build-and-install.md                   getting the zip onto the iPad and into Playgrounds
```

---

### Task 1: Repo, CI, and the spike shell (log + export)

**Files:**
- Create: `.gitignore`, `README.md`, `.github/workflows/spike.yml`, `scripts/make-bg-variant.sh`
- Create: `Spike/R50Spike.swiftpm/Package.swift`, `SpikeApp.swift`, `ContentView.swift`, `SpikeLog.swift`
- Commit the existing `docs/` (design, feasibility report, this plan).

**Interfaces:**
- Produces:
  - `enum Outcome: String { case pass = "PASS", fail = "FAIL", info = "INFO" }`
  - `@MainActor final class SpikeLog: ObservableObject`, containing:
    - `static let shared: SpikeLog`
    - `@Published private(set) var lines: [String]`
    - `func record(_ probe: String, _ outcome: Outcome, _ detail: String)`: formats `"[HH:mm:ss] OUTCOME probe: detail"`, appends to `lines`, and appends the same line plus `\n` to `Documents/spike-log.txt` immediately.
    - `func reportText() -> String`: a header (app variant, iPadOS version from `UIDevice.current.systemVersion`, device model identifier, date) followed by all lines.
    - `func clear()`
  - `ContentView` holds a `Section` per probe group; later tasks add their buttons via `struct VolumeProbeSection: View`, `CopyHashProbeSection`, `CameraProbeSection`, and `BackgroundProbeSection`.

- [ ] **Step 1: Write `Package.swift`** with exactly these values:

```swift
// swift-tools-version: 5.9
import PackageDescription
import AppleProductTypes

let package = Package(
    name: "R50Spike",
    platforms: [.iOS("17.0")],
    products: [
        .iOSApplication(
            name: "R50Spike",
            targets: ["AppModule"],
            bundleIdentifier: "io.github.r50backup.spike",
            displayVersion: "0.1",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .camera),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [.pad],
            supportedInterfaceOrientations: [.portrait, .landscapeRight, .landscapeLeft, .portraitUpsideDown(.when(deviceFamilies: [.pad]))]
        )
    ],
    targets: [
        .executableTarget(name: "AppModule", path: ".")
    ]
)
```

- [ ] **Step 2: Implement `SpikeLog`, `SpikeApp` and `ContentView`**
  - On init, `SpikeLog` loads any existing `spike-log.txt` into `lines` and, if it was non-empty, records `INFO app: — app relaunched —` (Review Focus 5).
  - `ContentView` contains:
    - a `List` of probe sections (placeholders for now)
    - a scrolling log
    - a **Copy report** button (`UIPasteboard.general.string = reportText()`)
    - a **Clear log** button
  - Keep `UIApplication.shared.isIdleTimerDisabled = true` while the app is active.

- [ ] **Step 3: Write `scripts/make-bg-variant.sh`**
  - Usage: `make-bg-variant.sh <src.swiftpm> <dst.swiftpm>`.
  - It copies the directory and edits the copy's `Package.swift`:
    - `name`/`name:` change from `R50Spike` to `R50SpikeBG`
    - `bundleIdentifier` becomes `io.github.r50backup.spikebg`
    - add `additionalInfoPlistContentFilePath: "BGInfo.plist",` after `supportedInterfaceOrientations: [...]` (add a comma)
    - the target becomes `.executableTarget(name: "AppModule", path: ".", exclude: ["BGInfo.plist"], swiftSettings: [.define("BG_PROBE")])`
  - It writes `BGInfo.plist` containing:
    - `BGTaskSchedulerPermittedIdentifiers = ["io.github.r50backup.spikebg.copy.*"]`
    - `UIBackgroundModes = ["processing"]`
  - The script exits non-zero if any edit didn't match (check with `grep -q` after each `sed`).

- [ ] **Step 4: Write `.github/workflows/spike.yml`**
  - Trigger on push and `workflow_dispatch`; `runs-on: macos-26`.
  - Steps:
    1. checkout
    2. `xcodebuild -version`
    3. run `scripts/make-bg-variant.sh Spike/R50Spike.swiftpm build/R50SpikeBG.swiftpm`
    4. for each of `Spike/R50Spike.swiftpm` and `build/R50SpikeBG.swiftpm`, `cd` into it and run:

```bash
xcodebuild -scheme <Name> -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

    5. zip each package as `R50Spike.swiftpm.zip` / `R50SpikeBG.swiftpm.zip` with `ditto -c -k --keepParent`
    6. upload both with `actions/upload-artifact@v4` (`name: spike-packages`, `retention-days: 30`)
  - If `xcodebuild` can't find a scheme, the step lists schemes (`xcodebuild -list`) before failing, so the log shows the right name.

- [ ] **Step 5: Owner confirms the GitHub repo.** Creating a public repo publishes the code, so ask the owner before running:

```bash
gh repo create r50-auto-backup --public --source . --remote origin
```

  If `gh auth status` fails, the owner logs in first (`gh auth login`); we never handle their credentials.

- [ ] **Step 6: Commit and push**

```bash
git add -A && git commit -m "chore: spike shell, CI for Playgrounds packages, design docs" && git push -u origin main
```

- [ ] **Step 7: Verify CI**

Run: `gh run watch --exit-status`
Expected: both `xcodebuild … build` steps print `** BUILD SUCCEEDED **`, and the run has a `spike-packages` artifact.
If the BG variant fails only at the `additionalInfoPlistContentFilePath` line, record that (it is itself a spike result). Then make the workflow build the BG variant with `continue-on-error: true`, so the main package still ships.

---

### Task 2: Folder pickers, bookmarks, and the volume probe

**Files:**
- Create: `Spike/R50Spike.swiftpm/Pickers.swift`, `Spike/R50Spike.swiftpm/Probes/VolumeProbe.swift`
- Modify: `ContentView.swift` (add `VolumeProbeSection`)

**Interfaces:**
- Consumes: `SpikeLog.shared.record`
- Produces:
  - `@MainActor final class Folders: ObservableObject` (`static let shared`), containing:
    - `@Published var source: URL?` and `@Published var destination: URL?`
    - `func setPicked(_ url: URL, role: FolderRole)`: starts security-scoped access (kept open for the app's lifetime) and saves `url.bookmarkData(options: .minimalBookmark)` in `UserDefaults` under `"bookmark.source"` / `"bookmark.destination"`.
    - `func resolveSaved() -> [FolderRole: Result<URL, Error>]`: uses `URL(resolvingBookmarkData:bookmarkDataIsStale:)` and logs `isStale`.
  - `enum FolderRole: String { case source, destination }`
  - `func volumeInfo(for url: URL) -> [String: String]` in `VolumeProbe.swift`

- [ ] **Step 1: Implement the pickers** with SwiftUI `.fileImporter(isPresented:allowedContentTypes: [.folder])`. There are two buttons, **Pick SD card / source folder** and **Pick SSD destination folder**.
  - Cancel → `record("picker", .info, "cancelled")` (Review Focus 1).
  - Success → record `PASS picker: <role> = <lastPathComponent> on volume <volumeName>`.

- [ ] **Step 2: Implement the button "Volume info (source + destination)".**
  - For each picked URL, read and log as INFO (each value or `nil`):
    - `volumeNameKey`, `volumeUUIDStringKey`, `volumeLocalizedFormatDescriptionKey`
    - `volumeTotalCapacityKey`, `volumeAvailableCapacityKey`, `volumeAvailableCapacityForImportantUsageKey`, `volumeIsRemovableKey`, `volumeIsInternalKey`
  - Then log:
    - `PASS capacity` if `volumeAvailableCapacityKey` is non-nil and greater than 0 on the destination, otherwise `FAIL capacity: unreadable`.
    - `PASS volume-uuid` / `FAIL volume-uuid` for the source (feasibility item: SD UUID).

- [ ] **Step 3: Implement the button "Set file dates on destination".**
  1. Create `R50Spike_Test/dates-test.bin` (1 KB) in the destination.
  2. Set `.creationDate` and `.modificationDate` to `2024-01-02 03:04:05 +0000` with `FileManager.setAttributes`.
  3. Read them back.
  4. Log PASS for each date that matches within 2 s, and FAIL for each that doesn't, with the read-back value (exFAT has 2 s modification-time resolution on some implementations).

- [ ] **Step 3b: Add the button "Save report to SSD folder".** It writes `R50Spike_Test/spike-report-<yyyyMMdd-HHmmss>.txt` into the destination and is disabled until a destination has been picked.

- [ ] **Step 4: Implement the button "Resolve saved bookmarks".** Run `resolveSaved()` and, for each role, log `PASS bookmark-<role>: resolved, stale=<bool>, path=<lastPathComponent>` or `FAIL bookmark-<role>: <error domain/code>`. Also run this automatically once at app launch, so a relaunch test needs no tap.

- [ ] **Step 5: Commit and push**

```bash
git add Spike && git commit -m "spike: folder pickers, bookmarks, volume and date probes" && git push
```

- [ ] **Step 6: Verify CI**

Run: `gh run watch --exit-status`
Expected: `** BUILD SUCCEEDED **` for R50Spike.

---

### Task 3: Copy + SHA-256 probe and the >4 GB probe

**Files:**
- Create: `Spike/R50Spike.swiftpm/Probes/CopyHashProbe.swift`
- Modify: `ContentView.swift` (add `CopyHashProbeSection`)

**Interfaces:**
- Consumes: `Folders.shared.source/destination`, `SpikeLog.shared.record`
- Produces:
  - `struct CopyResult { let bytes: Int64; let sourceSHA256: String; let readBackSHA256: String; let seconds: Double }`
  - `func streamCopy(from src: URL, to dst: URL, chunk: Int = 8 << 20, progress: @escaping (Int64) -> Void) async throws -> CopyResult`
  - `func sha256NoCache(_ url: URL, chunk: Int = 8 << 20) throws -> String`
  - The background probe (Task 5) reuses `sha256NoCache` and `streamCopy`.

- [ ] **Step 1: Implement `streamCopy`.**
  1. Read `src` with `FileHandle(forReadingFrom:)` in `chunk` slices, and feed each slice to `SHA256()` (CryptoKit, incremental).
  2. Write to `dst` + `.r50part` with `FileHandle(forWritingTo:)` (create the file first).
  3. `synchronize()`, close, `moveItem` to `dst`.
  4. Then `readBackSHA256 = try sha256NoCache(dst)`.
  - Hashes are lowercase hex.
  - Run it off the main actor with `Task.detached`, reporting progress at most once a second.
  - Any thrown error is logged as `FAIL copy: <error> after <bytes> bytes`. The `.r50part` file is left in place and its name logged, which shows what an unplug leaves behind (Review Focus 2).

- [ ] **Step 2: Implement `sha256NoCache`.** Use `open(path, O_RDONLY)`, `fcntl(fd, F_NOCACHE, 1)` (log a FAIL if it returns -1), a `read` loop, and `close`.

- [ ] **Step 3: Implement the button "Copy one file from source".**
  1. `.fileImporter` with `allowedContentTypes: [.item]`, starting in the source folder, so the owner picks one CR3, then one MP4.
  2. Copy into `R50Spike_Test/` on the destination.
  3. Log `PASS copy: <name> <bytes> B, <MB/s> MB/s, sha256 <first 12 hex>… match` when the two hashes are equal, otherwise `FAIL copy: hash mismatch`.
  4. Log the destination volume name with the result (Review Focus 3).
  5. Also log `INFO sha256-full <name>: <full hex>` so it can be compared with the camera probe (Task 4).

- [ ] **Step 4: Implement the button "Write + verify 4.5 GB test file".**
  1. Write `R50Spike_Test/large-4500MB.bin` directly on the destination as 4,500 chunks of 1,048,576 bytes. Chunk `i` is filled with the byte `UInt8(i % 251)`.
  2. Hash while writing, then `synchronize`, close, and run `sha256NoCache`.
  3. Log `PASS large-file: 4718592000 B written and verified on <volume> (<format>)`, or FAIL with the byte offset where it stopped.
  4. Show live progress, and a **Cancel** button that stops after the current chunk and deletes the partial file.

- [ ] **Step 5: Implement the button "Delete spike test files".** It removes `R50Spike_Test/` from the **destination only**. The confirmation dialog shows the full destination path.

- [ ] **Step 6: Commit and push**

```bash
git add Spike && git commit -m "spike: streaming copy with SHA-256 and F_NOCACHE read-back, 4.5 GB probe" && git push
```

- [ ] **Step 7: Verify CI**

Run: `gh run watch --exit-status`
Expected: `** BUILD SUCCEEDED **`.

---

### Task 4: Camera probe (ImageCaptureCore)

**Files:**
- Create: `Spike/R50Spike.swiftpm/Probes/CameraProbe.swift`
- Modify: `ContentView.swift` (add `CameraProbeSection`)

**Interfaces:**
- Consumes: `SpikeLog.shared.record`, `Folders.shared.destination`
- Produces: `@MainActor final class CameraProbe: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate`, with:
  - `func start()`
  - `func hashFirst(ofExtension ext: String) async`
  - `@Published var files: [ICCameraFile]`

- [ ] **Step 1: Implement the button "Find camera".**
  1. Create `ICDeviceBrowser`, set its delegate, and call `requestContentsAuthorization` and then `requestControlAuthorization`. Log each result's raw value as INFO, and log FAIL if either is still `.notDetermined` after 10 s (the known iOS 26.1 bug).
  2. `start()` the browser.
  3. On `didAdd` of an `ICCameraDevice`, log `PASS camera-detected: <name>` (the model name only, never the serial number) and call `requestOpenSession()`.
  4. If no device arrives within 20 s, log the Review Focus 4 message.

- [ ] **Step 2: Catalog.** On `deviceDidBecomeReady(withCompleteContentCatalog:)`:
  - Group `mediaFiles` (cast to `ICCameraFile`) by uppercase extension.
  - Log `INFO camera-catalog: CR3=<n> JPG=<n> MP4=<n> HIF=<n> other=<n>`.
  - Log `PASS camera-formats` if CR3, JPG and MP4 are each at least 1, otherwise `FAIL camera-formats: missing <list>`. The owner shoots at least one of each before the test.

- [ ] **Step 3: Implement the buttons "Hash first CR3 via camera" and "Hash first MP4 via camera".**
  - Read the file with `requestReadData(atOffset:length:completion:)` in 8 MiB chunks into an incremental SHA256, and log `INFO sha256-full <originalFilename>: <hex>`, the MB/s rate, and the elapsed time.
  - Nothing is written to disk.
  - Log `PASS camera-read` if the total bytes equal `fileSize`.
  - The owner compares this hash with the Task 3 hash of the same file read from the SD card. The test procedure in Task 6 says how; equal hashes mean original bytes.

- [ ] **Step 4: Log disconnects.** On `didRemove` or `didCloseSessionWithError`, log `INFO camera: disconnected <error>`. A disconnect during a read logs `FAIL camera-read: disconnected after <bytes>`.

- [ ] **Step 5: Commit and push**

```bash
git add Spike && git commit -m "spike: ImageCaptureCore detection, catalog, streamed hash" && git push
```

- [ ] **Step 6: Verify CI**

Run: `gh run watch --exit-status`
Expected: `** BUILD SUCCEEDED **`.

---

### Task 5: Background-continuation probe (BG variant only)

**Files:**
- Create: `Spike/R50Spike.swiftpm/Probes/BackgroundProbe.swift`. The whole file is wrapped in `#if BG_PROBE … #endif`, so the main variant compiles it to nothing.
- Modify: `ContentView.swift`. Add `BackgroundProbeSection` inside `#if BG_PROBE`; otherwise show a row reading `Background probe: use the R50SpikeBG build`.
- Modify: `SpikeApp.swift`. In `init()`, inside `#if BG_PROBE`, register the handler.

**Interfaces:**
- Consumes: `streamCopy`/`sha256NoCache` (Task 3), `SpikeLog.shared.record`
- Produces:
  - `enum BackgroundProbe { static let identifier = "io.github.r50backup.spikebg.copy.probe"; static func register(); static func submit() }`

- [ ] **Step 1: Implement registration.** Call `BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil)`. When registration returns false, log `FAIL bg-register` (that likely means Playgrounds ignored the plist).
  - The handler casts to `BGContinuedProcessingTask` (iOS 26). It runs the large-file loop from Task 3 Step 4 at 2,000 MB instead of 4,500, updating `task.progress.totalUnitCount = 2000` and `completedUnitCount` once per MB.
  - It logs `INFO bg-tick <MB> appState=<active|background|inactive>` every 100 MB. Those lines are flushed to the file, so the owner can see whether work continued while the app was in the background.
  - When done: `task.setTaskCompleted(success:)` and `PASS bg-run: finished, <n> ticks while backgrounded`.
  - On `task.expirationHandler`: log `FAIL bg-run: expired at <MB> MB` and stop.

- [ ] **Step 2: Implement the button "Start 2 GB background test".**
  - `if #available(iOS 26.0, *)`: build `BGContinuedProcessingTaskRequest(identifier: identifier, title: "R50 spike", subtitle: "Writing 2 GB test file")` and `submit` it. Log `PASS bg-submit` or `FAIL bg-submit: <error>`.
  - Otherwise log `INFO bg: requires iPadOS 26`.
  - The on-screen instruction under the button: "After tapping, switch to another app for 2 minutes, then come back."

- [ ] **Step 3: Commit and push**

```bash
git add Spike && git commit -m "spike: BGContinuedProcessingTask probe in BG variant" && git push
```

- [ ] **Step 4: Verify CI**

Run: `gh run watch --exit-status`
Expected: R50Spike `** BUILD SUCCEEDED **`, and R50SpikeBG either succeeds or fails only on the plist injection (see Task 1 Step 7, where that failure is recorded as a result).

---

### Task 6: Owner's test procedure and install guide

**Files:**
- Create: `docs/build-and-install.md`, `docs/spike-test-procedure.md`
- Modify: `README.md` (link both)

**Interfaces:**
- Consumes: the button labels from Tasks 1–5, verbatim.

- [ ] **Step 1: Write `docs/build-and-install.md`.**
  - Get the zip onto the iPad: open the latest green run's `spike-packages` artifact in Safari on the iPad (signed in to GitHub), download it, and unzip it in Files.
  - Open the `.swiftpm` in Swift Playgrounds and run it with ▶. Install it to the Home Screen from the Playgrounds app menu ("Install on this iPad" / the Playgrounds equivalent).
  - Note that a free Apple ID is enough.
  - Mark the three Playgrounds menu wordings as "may differ by Playgrounds version".

- [ ] **Step 2: Write `docs/spike-test-procedure.md`**, a numbered checklist where every item names the button to tap and the PASS line expected. It covers, in order:
  1. Preparation:
     - Shoot ≥1 CR3, ≥1 JPEG, ≥1 4K MP4 and ≥1 FHD MP4 on the R50.
     - Back up nothing else on that card yet.
     - Shoot one MP4 near midnight and note the wall-clock time (for the later UTC check).
  2. Plug in the SD reader and the XS1000. Pick the source, then the destination. Run **Volume info**.
  3. Run **Set file dates**.
  4. Run **Copy one file** twice: the CR3, then the largest MP4.
  5. Run **Write + verify 4.5 GB**.
  6. Bookmark test:
     - Unplug and replug the XS1000 and run **Resolve saved bookmarks**.
     - Force-quit the app, relaunch, and check the automatic bookmark lines.
  7. SSD unplug test: start the 4.5 GB probe and unplug the SSD at about 30%. Expected: a FAIL line, no crash.
  8. Camera test:
     - Set the R50's "Choose USB connection app" to **Photo Import/Remote Control** and connect it with a data cable.
     - Run **Find camera**, then **Hash first CR3 via camera**.
     - Pick the same CR3 from the card with **Copy one file**, and compare the two `sha256-full` lines.
  9. Photos conflict: open Photos › Collections › Devices with the card inserted, switch back, and run **Copy one file** again. Expected: PASS, with the same hash as before.
  10. Background test (BG build): **Start 2 GB background test**, switch apps for 2 minutes, come back, and read the `bg-tick` lines.
  11. Tap **Save report to SSD folder** and **Copy report**, then paste the report into the chat.
  - Privacy note: the report contains volume names and capacities but no photos. It is safe to paste. Only the file hashes reveal anything, and they reveal nothing about image content.

- [ ] **Step 3: Commit and push**

```bash
git add docs README.md && git commit -m "docs: spike install guide and hardware test procedure" && git push
```

- [ ] **Step 4: Verify**

Run: `gh run watch --exit-status`
Expected: green. Every button label named in `spike-test-procedure.md` appears verbatim in `ContentView.swift`. Check with:

```bash
grep -c "<label>" Spike/R50Spike.swiftpm/ContentView.swift
```

That command must return ≥1 for each label.

---

## After the spike

The owner runs the procedure and pastes the report. Each result is then written into `docs/feasibility-report.md` (UNVERIFIED → PASS/FAIL with the date), and the design's §18 fallbacks are applied. Phases 2–3 (BackupCore with full tests, the MVP, reliability) get their own plan, written against those results.
