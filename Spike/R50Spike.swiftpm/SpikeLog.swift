import SwiftUI
import UIKit

enum Outcome: String {
    case pass = "PASS", fail = "FAIL", info = "INFO"
}

/// Log shared by every probe. Each line is appended to Documents/spike-log.txt the moment
/// it is recorded, so the report survives the app being killed or backgrounded.
@MainActor
final class SpikeLog: ObservableObject {
    static let shared = SpikeLog()

    #if BG_PROBE
    static let variant = "R50SpikeBG"
    #else
    static let variant = "R50Spike"
    #endif

    @Published private(set) var lines: [String] = []

    private let fileURL: URL
    private let timeFormatter: DateFormatter

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("spike-log.txt")
        timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.dateFormat = "HH:mm:ss"
        if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
            let existing = text.split(separator: "\n").map(String.init)
            lines = existing
            if !existing.isEmpty {
                record("app", .info, "— app relaunched —")
            }
        }
    }

    func record(_ probe: String, _ outcome: Outcome, _ detail: String) {
        let line = "[\(timeFormatter.string(from: Date()))] \(outcome.rawValue) \(probe): \(detail)"
        lines.append(line)
        appendToFile(line + "\n")
    }

    func reportText() -> String {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var header = "R50 spike report\n"
        header += "variant: \(Self.variant)\n"
        header += "iPadOS: \(UIDevice.current.systemVersion)\n"
        header += "model: \(Self.modelIdentifier())\n"
        header += "date: \(stamp)\n"
        header += String(repeating: "-", count: 40) + "\n"
        return header + lines.joined(separator: "\n") + "\n"
    }

    func clear() {
        lines = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func appendToFile(_ text: String) {
        let data = Data(text.utf8)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL)
        }
    }

    static func modelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: info.machine)) {
                String(cString: $0)
            }
        }
    }
}

/// Log from any thread. Hops to the main actor.
func slog(_ probe: String, _ outcome: Outcome, _ detail: String) {
    Task { @MainActor in
        SpikeLog.shared.record(probe, outcome, detail)
    }
}

func describe(_ error: Error) -> String {
    let ns = error as NSError
    return "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
}

struct ProbeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Thread-safe flag used to cancel long-running probes from the UI or an expiration handler.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// Thread-safe box for handing a value to a background-task handler.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: T) { lock.lock(); value = newValue; lock.unlock() }
}

func megabytes(_ bytes: Int64) -> String {
    String(format: "%.1f", Double(bytes) / 1_000_000)
}

func fileStamp() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f.string(from: Date())
}
