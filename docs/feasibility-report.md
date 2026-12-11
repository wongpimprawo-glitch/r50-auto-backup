# R50 Auto Backup — iPadOS Feasibility Report

Date: 2026-12-12
Target: iPad Pro M5 (11-inch). The current release is iPadOS 27; the app must support 26 or later. The camera is a Canon EOS R50 and the destination is a Kingston XS1000 2 TB (exFAT as shipped).
Build path: no Mac. GitHub Actions macOS runners build and test the app, and Swift Playgrounds on the iPad installs it with a free Apple ID.

Classifications:
- **(1) Fully supported** — works with public APIs and no user steps.
- **(2) Supported with user interaction** — works with public APIs, but the user must take a step: pick a folder, approve a prompt, or tap a button.
- **(3) Not supported** — no public iPadOS API does it.

Anything marked **UNVERIFIED** has no documentation or credible report behind it. It must be proven on the real hardware in the Phase 1 spike, before anything is built on top of it.

---

## Summary table

| Capability | Class | Notes |
|---|---|---|
| Read/write the XS1000 (exFAT) | **2** | The user picks the folder in the document picker. iPadOS supports exFAT, APFS, HFS+ and FAT32. |
| Read an SD card through a USB-C reader | **2** | It appears in Files › Locations, and the user picks it. |
| Remember the SSD/SD folders across unplug or relaunch (bookmarks) | **2, unreliable** | Apple DTS says bookmarks to external volumes are "not reliable enough". The app must handle re-picking the folder gracefully. |
| Be told when an SD card or SSD is plugged in | **3** | There is no mount notification on iPadOS. The app can only notice while it is open, by checking. |
| Read free space on the SSD | **UNVERIFIED** | The capacity keys may return nothing or a wrong value for external drives. A fallback is needed. |
| Files over 4 GB on exFAT | **UNVERIFIED** | exFAT allows them. Older iPadOS versions had reports of large copies failing. |
| Preserve file dates on exFAT | **UNVERIFIED** | |
| R50 → iPad by USB cable (ImageCaptureCore / PTP) | **2, at risk** | The API exists (iPadOS 13/14+), the user must approve access, and the app must be in the foreground. It reads original bytes. There are field reports of detection and authorization bugs. |
| Detect the camera being plugged in | **2** | Only while the app is open (foreground). |
| Canon Camera Connect integration | **3** | No public URL scheme, extension, shared container or SDK. |
| Canon CCAPI (Wi‑Fi HTTP API) | **2, gated** | The R50 is supported but needs activation by Canon. Registration is for companies, at Canon's discretion; Canon Asia accepts legal entities only. Not usable by an individual without Canon's approval. |
| Copy keeps running after switching apps (`BGContinuedProcessingTask`) | **2 with a paid account / 3 in Swift Playgrounds** | iPadOS 26+ lets a backup the user started continue in the background. The Swift Playgrounds capability list has no background modes, so this is not available on the free build path. |
| Start a backup automatically on connect | **3** | Apple explicitly says continued-processing tasks must not be used for automatic backups or syncing. Nothing wakes the app on connect. |
| Shortcuts action "Back up R50" (App Intents) | **2 with Xcode / likely 3 in Swift Playgrounds** | The App Intents API supports it, but Playgrounds-built apps have been reported not to register App Shortcuts. |
| Shortcuts automation "when drive/camera connected" | **3** | The "External Drive" trigger exists only on macOS. There is no camera trigger. |
| Notice photos imported to Photos by another app | **2** | Only while the app runs, or on the next launch (`fetchPersistentChanges`). There is no background wake. |
| Get original CR3 bytes back from the Photos library | **UNVERIFIED** | `PHAssetResourceManager` returns resources, but byte-identity to the camera's file is not guaranteed. |

**Bottom line**

- Reliable, verified backup from an **SD card** to the **XS1000** is achievable with public APIs (Mode A).
- It needs a few user taps per session: plug in, open the app, tap Start, and sometimes re-pick a folder.
- Direct USB import from the R50 (Mode B) is possible but at risk, and must be proven on hardware.
- Wireless import (Mode C) has no direct path for an individual developer, so it becomes a documented two-step workflow.
- Fully unattended or automatic-on-connect backup is **not possible** on iPadOS.

---

## 1. External USB storage (Kingston XS1000)

- **Filesystems:** iPadOS reads and writes APFS, APFS encrypted, HFS+, exFAT, FAT32 and FAT on a single-partition drive.
  - The XS1000 ships as exFAT, which works.
  - Source: https://support.apple.com/guide/ipad/connect-external-storage-devices-ipad75b7b23f/ipados
- **Write access — (2):**
  - Use `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`. It returns a security-scoped URL with recursive read/write access.
  - Use `startAccessingSecurityScopedResource()` and coordinate the reads and writes with `NSFileCoordinator`.
  - Source: https://developer.apple.com/documentation/uikit/providing-access-to-directories
- **Persistence — (2), unreliable:**
  - Bookmark data can be saved. After unplug/replug or reboot, developers report the volume path changes and resolution fails (`NSFileProviderErrorDomain -2001`).
  - Apple DTS (Dec 2025) calls volume bookmarks "not reliable enough for a volume-focused product."
  - Sources: https://developer.apple.com/forums/thread/750286, https://developer.apple.com/forums/thread/810762
  - **Design consequence:** the app writes a small identity file on the SSD (`Canon_R50/.r50backup/volume.json`). When a bookmark fails, the user re-picks the folder in one tap. The app then confirms that it is the same backup drive, so the history and duplicate ledger carry over.
- **Mount detection — (3):** DTS confirms there is no public API that notifies an app when USB storage connects. `mountedVolumeURLs` does not list external drives on iPadOS.
- **Free space — UNVERIFIED:**
  - Querying `volumeAvailableCapacityKey` on the picked URL may return nil or a wrong value. iOS 27 also truncates it to 3 significant digits.
  - **Design consequence:** if capacity is unknown, the dashboard says "Free space: unknown". The pre-flight check becomes a warning instead of a block. Running out of space mid-copy (`ENOSPC`) stops the run cleanly and marks it INCOMPLETE, so no partial file is ever marked verified.
- **Files over 4 GB on exFAT — UNVERIFIED:**
  - The R50's 4K clips can approach or exceed 4 GB.
  - Older reports (iPadOS 13–17) describe Files-app copies over about 4 GB failing on exFAT. Our own streaming copy is a different code path, but it must be proven on hardware.
  - Source: https://forums.macrumors.com/threads/ipados-files-app-4gb-limitation-on-exfat.2196645
- **Setting file dates on exFAT — UNVERIFIED.** If it fails, the original dates are still kept in the report, the ledger and the EXIF inside the file.

## 2. SD card through a USB-C card reader (Mode A — primary)

- **Access — (2):** the card appears in Files › Browse › Locations and can be picked as a folder (the `DCIM` folder or the card root). The app only reads from it and never writes to it.
- **Photos auto-import:** on iPadOS 18 and later, Photos no longer opens itself on insertion.
  - The user opens the import screen manually: Photos › Collections › Devices.
  - Whether Photos and our app reading the card at the same time causes problems is UNVERIFIED.
  - Source: https://support.apple.com/en-us/118280
- **Notification of insertion — (3).** While the app is open, it re-checks whether the saved source folder is reachable every few seconds and shows "SD card connected" when it is.
- **Conclusion:** Mode A is **feasible** and is the primary backup method.

## 3. R50 over USB cable (Mode B — ImageCaptureCore)

- **API:** `ICDeviceBrowser`, `ICCameraDevice` and `ICCameraFile` have been available since iOS 13, and `requestContentsAuthorization` / `requestControlAuthorization` since iOS 14.
  - `ICCameraFile.requestReadData(atOffset:length:)` and `requestDownload` read the camera's file directly. No transcoding is documented, so original bytes are expected.
  - Source: https://developer.apple.com/documentation/imagecapturecore/iccamerafile
- **The camera side:**
  - Canon documents a wired smartphone connection for the R50 and lists certified USB-C cables (IFC-100U / IFC-400U).
  - The camera's "Choose USB connection app" menu must be set to **Photo Import/Remote Control**, which is standard PTP. "Canon app(s) for iPhone" is for Camera Connect. That menu is documented for the R8; the R50 wording is UNVERIFIED.
  - Canon does not mention iPad specifically.
  - Sources: https://personal.canon.jp/product/camera/eos/r50/feature/communication, https://cam.start.canon/en/H001/supplement_0140.html
- **Proof it can work:** Lightroom for iPad imports RAW files from USB cameras in PTP mode.
- **Risks:**
  - Reports of cameras not being detected and of empty file lists.
  - On iOS 26.1 beta, the authorization calls never prompted (FB20415228).
  - An R5 Mark II dropped its connection repeatedly during import on iPadOS 18.
  - Sources: https://developer.apple.com/forums/thread/802285, https://developer.apple.com/forums/thread/751312, https://community.usa.canon.com/t5/EOS-DSLR-Mirrorless-Cameras/EOS-R5-Mark-II-USB-C-transfer-issues-to-iPad-OS-version-18-photo/m-p/502366
- **Background:** device events arrive in the foreground only.
- **Conclusion:** Mode B is **(2), at risk**.
  - It is built behind the same pipeline as Mode A: the same verification, ledger and reports.
  - Before investing in it, the Phase 1 spike must show that the R50 is detected, that CR3, JPEG and MP4 are all listed, and that one download is byte-identical to the same file read from the SD card.
  - If the spike fails, the app falls back to Mode A and explains why.

## 4. Wireless (Mode C)

- **Camera Connect — (3):** no public integration of any kind. The app will not read Camera Connect's private data and will not reverse-engineer it.
- **Canon CCAPI — (2), gated:**
  - The R50 is on Canon's CCAPI list as "activation required". The API supports listing and retrieving images over Wi‑Fi.
  - Registration requires agreeing to Canon's licence.
    - Canon Japan accepts mainly companies, and individuals only at its discretion.
    - Canon Asia accepts legal entities only, takes 2–4 weeks, and requires a desktop activation tool.
  - Sources: https://personal.canon.jp/product/camera/software/api-package, https://asia.canon/en/campaign/developerresources/camera/cap
  - Not planned. It can be revisited if Canon grants the owner access.
- **image.canon:** a cloud service. It uploads originals and keeps them for 30 days, but it is a detour through the internet, not a local path to the SSD.
- **Practical workflow (documented, not automated):**
  1. Use Camera Connect to transfer the wanted shots to the iPad for quick use. Camera Connect typically saves JPEGs to Photos.
  2. Later, back up the **card itself** with Mode A. That remains the authoritative, verified copy of every original.
  - A "back up from Photos" source is *not* planned: Photos may not return byte-identical originals, which would undermine the integrity guarantee.

## 5. Background execution and automation

- **`BGContinuedProcessingTask` (iPadOS 26+):**
  - Lets a task the user started in the app continue after they switch apps.
  - Requirements:
    - The task must begin from an explicit tap in the foreground.
    - It must report progress regularly. Tasks without progress updates are terminated first, and some were cancelled after about 20 s without updates.
    - The user can cancel it from a system Live Activity.
  - Swiping the app away cancels it.
  - Apple says not to use it for automatic backups or syncing. A user-tapped "Back up now" qualifies.
  - Sources: https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask, https://developer.apple.com/videos/play/wwdc2025/227/
  - **The Swift Playgrounds capability list has no Background Modes or task identifiers, so this is not available on the free build path.** It becomes possible later with an Xcode build and a paid developer account; the engine is designed so it can be added without restructuring.
  - Source: https://developer.apple.com/documentation/swift-playgrounds/project-capabilities
- **`beginBackgroundTask`:** about 30 s. It is used only to flush the journal and pause cleanly when the app leaves the foreground.
- **`BGProcessingTask`:** scheduled by the system, not by the user. Not suitable.
- **App Intents / Shortcuts:**
  - `supportedModes` (26+) can run an intent without opening the app.
  - However, apps built in Swift Playgrounds have been reported not to register App Shortcuts, so this is **deferred** until there is an Xcode-built release.
  - Source: https://developer.apple.com/forums/thread/843454
- **Shortcuts automation triggers for drive or camera connection — (3):** macOS only. Source: https://support.apple.com/125148

**What the app will honestly do (free build path):**
1. The user plugs in the SD reader and the SSD, then opens the app.
2. The app sees both saved folders, or asks the user to re-pick one in a single tap.
3. It shows the new-file count.
4. The user taps **Start Backup**.
5. **The app must stay open** until it finishes. The screen is kept awake, and a clear banner says so.
6. If the user leaves anyway, the run pauses cleanly and offers **Resume Backup** on return.

## 6. Building without a Mac

- **GitHub Actions macOS runners** build the app and run the unit and UI tests on the iPad simulator. This is free for public repositories and needs no Apple account for simulator builds.
- **TestFlight from CI** is possible, but it needs the paid Apple Developer Program. Not chosen.
- **Swift Playgrounds:**
  - It builds and installs `.swiftpm` app projects on the iPad with a free Apple ID.
  - Limitations: no background modes, App Shortcuts are unreliable, and its SDK lags behind Xcode (4.7, March 2026).
  - Whether ImageCaptureCore and CryptoKit compile and run in a Playgrounds-built app is UNVERIFIED. This is the first thing the Phase 1 spike checks.
- **Free sideload from Windows:** builds expire every 7 days and only 3 apps are allowed. Rejected.

---

## Items only hardware can settle (Phase 1 spike, then the Phase 5 checklist)

1. A Swift Playgrounds build compiles and runs on the iPad with ImageCaptureCore, CryptoKit and the document picker.
2. The SD card and the XS1000 can both be picked, and read/write works on the XS1000 in exFAT.
3. Bookmarks either survive unplug/replug and relaunch, or the re-pick flow restores the same drive identity.
4. Free-space keys return a sensible value for the XS1000, or the fallback engages.
5. A file over 4 GB copies and verifies on exFAT.
6. File dates are preserved on exFAT.
7. The R50 is detected by `ICDeviceBrowser` in "Photo Import/Remote Control" mode, the authorization prompt appears, CR3/JPEG/MP4 are all listed, and one download's SHA-256 equals the same file read from the SD card.
8. The R50's USB session stays up through a full-card transfer (power, auto power-off, cable).
9. The MP4 capture timestamp is local time or UTC (shoot a clip near midnight).
10. Reading the card while Photos is open causes no conflicts.
