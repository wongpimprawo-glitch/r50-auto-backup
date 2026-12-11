import SwiftUI

/// Volume facts for the volume holding `url`. Values that can't be read are "nil".
func volumeInfo(for url: URL) -> [String: String] {
    let keys: Set<URLResourceKey> = [
        .volumeNameKey,
        .volumeUUIDStringKey,
        .volumeLocalizedFormatDescriptionKey,
        .volumeTotalCapacityKey,
        .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey,
        .volumeIsRemovableKey,
        .volumeIsInternalKey,
    ]
    var info: [String: String] = [:]
    do {
        let v = try url.resourceValues(forKeys: keys)
        info["volumeName"] = v.volumeName ?? "nil"
        info["volumeUUID"] = v.volumeUUIDString ?? "nil"
        info["format"] = v.volumeLocalizedFormatDescription ?? "nil"
        info["totalCapacity"] = v.volumeTotalCapacity.map { String($0) } ?? "nil"
        info["availableCapacity"] = v.volumeAvailableCapacity.map { String($0) } ?? "nil"
        info["availableForImportantUsage"] = v.volumeAvailableCapacityForImportantUsage.map { String($0) } ?? "nil"
        info["isRemovable"] = v.volumeIsRemovable.map { String($0) } ?? "nil"
        info["isInternal"] = v.volumeIsInternal.map { String($0) } ?? "nil"
    } catch {
        info["error"] = describe(error)
    }
    return info
}

struct VolumeProbeSection: View {
    @ObservedObject private var folders = Folders.shared

    var body: some View {
        Section("Storage") {
            Button("Pick SD card / source folder") {
                Importer.shared.request("picker", types: [.folder]) { url in
                    Folders.shared.setPicked(url, role: .source)
                }
            }
            Button("Pick SSD destination folder") {
                Importer.shared.request("picker", types: [.folder]) { url in
                    Folders.shared.setPicked(url, role: .destination)
                }
            }
            LabeledContent("Source", value: folders.source?.lastPathComponent ?? "—")
            LabeledContent("Destination", value: folders.destination?.lastPathComponent ?? "—")

            Button("Volume info (source + destination)") { runVolumeInfo() }
            Button("Set file dates on destination") { runDatesTest() }
                .disabled(folders.destination == nil)
            Button("Resolve saved bookmarks") { Folders.shared.resolveSaved() }
        }
    }

    private func runVolumeInfo() {
        let log = SpikeLog.shared
        for (role, url) in [("source", folders.source), ("destination", folders.destination)] {
            guard let url else {
                log.record("volume-\(role)", .info, "not picked")
                continue
            }
            let info = volumeInfo(for: url)
            for key in info.keys.sorted() {
                log.record("volume-\(role)", .info, "\(key) = \(info[key]!)")
            }
            if role == "destination" {
                if let cap = Int64(info["availableCapacity"] ?? ""), cap > 0 {
                    log.record("capacity", .pass, "\(cap) bytes free on \(info["volumeName"] ?? "?")")
                } else {
                    log.record("capacity", .fail, "unreadable (availableCapacity = \(info["availableCapacity"] ?? "nil"))")
                }
            } else {
                if let uuid = info["volumeUUID"], uuid != "nil" {
                    log.record("volume-uuid", .pass, "source volume UUID readable")
                } else {
                    log.record("volume-uuid", .fail, "source volume UUID not readable")
                }
            }
        }
    }

    private func runDatesTest() {
        let log = SpikeLog.shared
        guard let dest = writableDestination("dates") else { return }
        // 2024-01-02 03:04:05 UTC
        let target = Date(timeIntervalSince1970: 1_704_164_645)
        do {
            let dir = try spikeTestDirectory(in: dest)
            let url = dir.appendingPathComponent("dates-test.bin")
            try? FileManager.default.removeItem(at: url)
            try Data(repeating: 0xAB, count: 1024).write(to: url)
            do {
                try FileManager.default.setAttributes([.creationDate: target, .modificationDate: target], ofItemAtPath: url.path)
            } catch {
                log.record("dates", .fail, "setAttributes threw: \(describe(error))")
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            for (name, key) in [("creationDate", FileAttributeKey.creationDate), ("modificationDate", .modificationDate)] {
                if let value = attrs[key] as? Date {
                    let ok = abs(value.timeIntervalSince(target)) <= 2
                    log.record("dates-\(name)", ok ? .pass : .fail, "read back \(value) (wanted \(target))")
                } else {
                    log.record("dates-\(name)", .fail, "not readable")
                }
            }
        } catch {
            log.record("dates", .fail, describe(error))
        }
    }
}
