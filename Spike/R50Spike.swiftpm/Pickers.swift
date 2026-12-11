import SwiftUI
import UniformTypeIdentifiers

enum FolderRole: String {
    case source, destination
}

/// The single document picker used by every probe. Only one `.fileImporter` modifier exists
/// in the app (on ContentView), because several of them on sibling views conflict.
@MainActor
final class Importer: ObservableObject {
    static let shared = Importer()

    @Published var isPresented = false
    private(set) var types: [UTType] = [.folder]
    private(set) var directory: URL?
    private var onPick: ((URL) -> Void)?
    private var label = "picker"

    func request(_ label: String, types: [UTType], directory: URL? = nil, onPick: @escaping (URL) -> Void) {
        self.label = label
        self.types = types
        self.directory = directory
        self.onPick = onPick
        isPresented = true
    }

    func complete(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            if let url = urls.first { onPick?(url) }
        case .failure(let error):
            SpikeLog.shared.record(label, .fail, describe(error))
        }
        onPick = nil
    }

    func cancel() {
        SpikeLog.shared.record(label, .info, "cancelled")
        onPick = nil
    }
}

/// The picked source and destination folders. Security-scoped access is started when a
/// folder is picked or resolved and kept open for the app's lifetime.
@MainActor
final class Folders: ObservableObject {
    static let shared = Folders()

    @Published var source: URL?
    @Published var destination: URL?

    private var accessing: [URL] = []

    func setPicked(_ url: URL, role: FolderRole) {
        if url.startAccessingSecurityScopedResource() {
            accessing.append(url)
        } else {
            SpikeLog.shared.record("picker", .info, "startAccessingSecurityScopedResource returned false for \(role.rawValue)")
        }
        switch role {
        case .source: source = url
        case .destination: destination = url
        }
        let info = volumeInfo(for: url)
        SpikeLog.shared.record("picker", .pass, "\(role.rawValue) = \(url.lastPathComponent) on volume \(info["volumeName"] ?? "nil") (format \(info["format"] ?? "nil"), isInternal=\(info["isInternal"] ?? "nil"))")
        do {
            let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: "bookmark.\(role.rawValue)")
            SpikeLog.shared.record("bookmark-save-\(role.rawValue)", .pass, "\(data.count) bytes")
        } catch {
            SpikeLog.shared.record("bookmark-save-\(role.rawValue)", .fail, describe(error))
        }
    }

    @discardableResult
    func resolveSaved() -> [FolderRole: Result<URL, Error>] {
        var results: [FolderRole: Result<URL, Error>] = [:]
        for role in [FolderRole.source, .destination] {
            guard let data = UserDefaults.standard.data(forKey: "bookmark.\(role.rawValue)") else {
                SpikeLog.shared.record("bookmark-\(role.rawValue)", .info, "no saved bookmark")
                continue
            }
            var stale = false
            do {
                let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
                let started = url.startAccessingSecurityScopedResource()
                if started { accessing.append(url) }
                let reachable = (try? url.checkResourceIsReachable()) ?? false
                SpikeLog.shared.record(
                    "bookmark-\(role.rawValue)",
                    reachable ? .pass : .fail,
                    "resolved, stale=\(stale), access=\(started), reachable=\(reachable), path=\(url.lastPathComponent)"
                )
                if reachable {
                    switch role {
                    case .source: source = url
                    case .destination: destination = url
                    }
                }
                results[role] = .success(url)
            } catch {
                SpikeLog.shared.record("bookmark-\(role.rawValue)", .fail, describe(error))
                results[role] = .failure(error)
            }
        }
        return results
    }
}

/// `<destination>/R50Spike_Test/`, created if needed. The spike writes nowhere else.
func spikeTestDirectory(in destination: URL) throws -> URL {
    let dir = destination.appendingPathComponent("R50Spike_Test", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// The destination, if it is safe to write to. Otherwise logs FAIL and returns nil.
/// Guards the rule "never write to the source": refuses a destination on the source's volume,
/// on the iPad's internal volume, or overlapping the source folder. Requires the source to be
/// picked first so the comparison is possible.
@MainActor
func writableDestination(_ probe: String) -> URL? {
    let folders = Folders.shared
    guard let dest = folders.destination else {
        SpikeLog.shared.record(probe, .fail, "pick the SSD destination folder first")
        return nil
    }
    guard let source = folders.source else {
        SpikeLog.shared.record(probe, .fail, "pick the SD card / source folder first, so the app can confirm the destination is a different drive")
        return nil
    }
    if let reason = unsafeDestinationReason(dest, source: source) {
        SpikeLog.shared.record(probe, .fail, "refusing to write: \(reason)")
        return nil
    }
    return dest
}

func unsafeDestinationReason(_ dest: URL, source: URL) -> String? {
    let d = volumeInfo(for: dest)
    let s = volumeInfo(for: source)
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let internalVolume = volumeInfo(for: docs)

    if d["isInternal"] == "true" {
        return "destination volume reports isInternal=true"
    }
    if let uuid = d["volumeUUID"], uuid != "nil" {
        if uuid == internalVolume["volumeUUID"] { return "destination is on the iPad's internal volume" }
        if uuid == s["volumeUUID"] { return "destination is on the same volume as the source" }
    }
    if let name = d["volumeName"], name != "nil", name == s["volumeName"], d["totalCapacity"] == s["totalCapacity"] {
        return "destination volume has the same name and size as the source volume"
    }
    let sp = source.standardizedFileURL.path
    let dp = dest.standardizedFileURL.path
    if dp.hasPrefix(sp) || sp.hasPrefix(dp) {
        return "destination and source folders overlap"
    }
    return nil
}
