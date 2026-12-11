#if BG_PROBE
import SwiftUI
import UIKit
import BackgroundTasks

/// Tests whether a Swift Playgrounds build can run a BGContinuedProcessingTask (iPadOS 26+).
/// Only compiled into the R50SpikeBG variant, whose Info.plist adds the permitted identifier.
///
/// The task runs for about 3 minutes of 200 MB write + verify cycles, logging a tick every
/// 10 s with the app state. It reports PASS only if ticks were logged while the app was in
/// the background and every cycle verified. Finishing entirely in the foreground is INFO,
/// because then background continuation was never exercised.
enum BackgroundProbe {
    static let identifier = "io.github.r50backup.spikebg.copy.probe"
    static let runSeconds: TimeInterval = 180
    static let cycleMegabytes = 200
    static let tickSeconds: TimeInterval = 10

    private static let destination = LockedBox<URL?>(nil)
    private static let workQueue = DispatchQueue(label: "io.github.r50backup.spikebg.work", qos: .utility)

    static func register() {
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
                start(continued)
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
        guard let dest = writableDestination("bg-submit") else { return }
        destination.set(dest)
        if #available(iOS 26.0, *) {
            let request = BGContinuedProcessingTaskRequest(
                identifier: identifier,
                title: "R50 spike",
                subtitle: "3-minute write/verify test"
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

    /// Logs synchronously on the main thread. Used for the final result line, which must be
    /// written before setTaskCompleted, after which the app may be suspended at once.
    /// Must not be called from the main thread.
    private static func logNow(_ probe: String, _ outcome: Outcome, _ detail: String) {
        DispatchQueue.main.sync {
            MainActor.assumeIsolated { SpikeLog.shared.record(probe, outcome, detail) }
        }
    }

    private static func appStateName() -> (name: String, isBackground: Bool) {
        let state = DispatchQueue.main.sync { MainActor.assumeIsolated { UIApplication.shared.applicationState } }
        switch state {
        case .active: return ("active", false)
        case .inactive: return ("inactive", false)
        case .background: return ("background", true)
        @unknown default: return ("unknown", false)
        }
    }

    /// Returns from the scheduler's callback at once and does the work on our own queue, so the
    /// expiration handler can always be delivered and set the cancel flag.
    @available(iOS 26.0, *)
    private static func start(_ task: BGContinuedProcessingTask) {
        let flag = CancelFlag()
        task.expirationHandler = { flag.set() }
        task.progress.totalUnitCount = Int64(runSeconds)
        workQueue.async { run(task, flag: flag) }
    }

    @available(iOS 26.0, *)
    private static func run(_ task: BGContinuedProcessingTask, flag: CancelFlag) {
        slog("bg-run", .info, "handler started")
        guard let dest = destination.get() else {
            logNow("bg-run", .fail, "no destination")
            task.setTaskCompleted(success: false)
            return
        }

        let started = Date()
        var lastTick = Date.distantPast
        var backgroundTicks = 0
        var totalTicks = 0
        var cycles = 0
        var verifiedCycles = 0
        var totalBytes: Int64 = 0

        func tickIfDue() {
            let elapsed = Date().timeIntervalSince(started)
            task.progress.completedUnitCount = Int64(min(elapsed, runSeconds))
            guard Date().timeIntervalSince(lastTick) >= tickSeconds else { return }
            lastTick = Date()
            let state = appStateName()
            totalTicks += 1
            if state.isBackground { backgroundTicks += 1 }
            slog("bg-tick", .info, "t=\(Int(elapsed)) s, \(megabytes(totalBytes)) MB done, appState=\(state.name)")
        }

        do {
            let dir = try spikeTestDirectory(in: dest)
            let url = dir.appendingPathComponent("bg-cycle.bin")
            while Date().timeIntervalSince(started) < runSeconds {
                if flag.isSet { throw CancellationError() }
                try? FileManager.default.removeItem(at: url)
                cycles += 1
                let result = try writeVerifyPattern(to: url, megabytes: cycleMegabytes, progress: { _ in
                    tickIfDue()
                }, shouldCancel: { flag.isSet })
                totalBytes += result.bytes
                if result.writtenSHA256 == result.readBack.hex { verifiedCycles += 1 }
                tickIfDue()
            }
            try? FileManager.default.removeItem(at: url)

            let summary = "\(cycles) cycles (\(megabytes(totalBytes)) MB), \(verifiedCycles) verified, \(backgroundTicks) of \(totalTicks) ticks while backgrounded"
            if verifiedCycles != cycles {
                logNow("bg-run", .fail, "hash mismatch in some cycles: \(summary)")
                task.setTaskCompleted(success: false)
            } else if backgroundTicks > 0 {
                logNow("bg-run", .pass, "work continued in the background: \(summary)")
                task.setTaskCompleted(success: true)
            } else {
                logNow("bg-run", .info, "finished but never ran while backgrounded — background NOT exercised; switch apps sooner and repeat: \(summary)")
                task.setTaskCompleted(success: true)
            }
        } catch is CancellationError {
            let elapsed = Int(Date().timeIntervalSince(started))
            logNow("bg-run", .fail, "expired by the system after \(elapsed) s, \(cycles) cycles, \(backgroundTicks) ticks while backgrounded")
            task.setTaskCompleted(success: false)
        } catch {
            logNow("bg-run", .fail, "\(describe(error)) after \(cycles) cycles")
            task.setTaskCompleted(success: false)
        }
    }
}

struct BackgroundProbeSection: View {
    @ObservedObject private var folders = Folders.shared

    var body: some View {
        Section("Background (iPadOS 26+)") {
            Button("Start 3-minute background test") { BackgroundProbe.submit() }
                .disabled(folders.destination == nil)
            Text("Within 15 seconds of tapping, switch to another app. Stay away for 2 minutes, then come back.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
#endif
