#if BG_PROBE
import SwiftUI
import UIKit
import BackgroundTasks

/// Tests whether a Swift Playgrounds build can run a BGContinuedProcessingTask (iPadOS 26+).
/// Only compiled into the R50SpikeBG variant, whose Info.plist adds the permitted identifier.
enum BackgroundProbe {
    static let identifier = "io.github.r50backup.spikebg.copy.probe"
    static let megabytesToWrite = 2000

    private static let destination = LockedBox<URL?>(nil)

    static func register() {
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
                run(continued)
            } else {
                slog("bg-run", .fail, "handler got \(type(of: task)), not BGContinuedProcessingTask")
                task.setTaskCompleted(success: false)
            }
        }
        slog("bg-register", ok ? .pass : .fail,
             ok ? "registered \(identifier)" : "register returned false (Info.plist identifier missing? Playgrounds may have ignored BGInfo.plist)")
    }

    @MainActor
    static func submit() {
        guard let dest = Folders.shared.destination else {
            SpikeLog.shared.record("bg-submit", .fail, "pick the SSD destination folder first")
            return
        }
        destination.set(dest)
        if #available(iOS 26.0, *) {
            let request = BGContinuedProcessingTaskRequest(
                identifier: identifier,
                title: "R50 spike",
                subtitle: "Writing 2 GB test file"
            )
            do {
                try BGTaskScheduler.shared.submit(request)
                SpikeLog.shared.record("bg-submit", .pass, "submitted \(identifier)")
            } catch {
                SpikeLog.shared.record("bg-submit", .fail, describe(error))
            }
        } else {
            SpikeLog.shared.record("bg", .info, "requires iPadOS 26")
        }
    }

    @available(iOS 26.0, *)
    private static func run(_ task: BGContinuedProcessingTask) {
        let flag = CancelFlag()
        task.expirationHandler = { flag.set() }
        task.progress.totalUnitCount = Int64(megabytesToWrite)
        slog("bg-run", .info, "handler started")

        guard let dest = destination.get() else {
            slog("bg-run", .fail, "no destination")
            task.setTaskCompleted(success: false)
            return
        }

        var lastMB = 0
        var backgroundTicks = 0
        do {
            let dir = try spikeTestDirectory(in: dest)
            let url = dir.appendingPathComponent("bg-2000MB.bin")
            try? FileManager.default.removeItem(at: url)
            let result = try writeVerifyPattern(to: url, megabytes: megabytesToWrite, progress: { mb in
                lastMB = mb
                task.progress.completedUnitCount = Int64(mb)
                if mb % 100 == 0 {
                    let state = DispatchQueue.main.sync { MainActor.assumeIsolated { UIApplication.shared.applicationState } }
                    let name: String
                    switch state {
                    case .active: name = "active"
                    case .inactive: name = "inactive"
                    case .background:
                        name = "background"
                        backgroundTicks += 1
                    @unknown default: name = "unknown"
                    }
                    slog("bg-tick", .info, "\(mb) MB appState=\(name)")
                }
            }, shouldCancel: { flag.isSet })
            let match = result.writtenSHA256 == result.readBackSHA256
            slog("bg-run", match ? .pass : .fail,
                 "finished \(result.bytes) B, \(match ? "verified" : "MISMATCH"), \(backgroundTicks) ticks while backgrounded")
            task.setTaskCompleted(success: match)
        } catch is CancellationError {
            slog("bg-run", .fail, "expired at \(lastMB) MB (\(backgroundTicks) ticks while backgrounded)")
            task.setTaskCompleted(success: false)
        } catch {
            slog("bg-run", .fail, "\(describe(error)) at \(lastMB) MB")
            task.setTaskCompleted(success: false)
        }
    }
}

struct BackgroundProbeSection: View {
    @ObservedObject private var folders = Folders.shared

    var body: some View {
        Section("Background (iPadOS 26+)") {
            Button("Start 2 GB background test") { BackgroundProbe.submit() }
                .disabled(folders.destination == nil)
            Text("After tapping, switch to another app for 2 minutes, then come back.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
#endif
