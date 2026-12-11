import SwiftUI
import CryptoKit
import Darwin

struct CopyResult {
    let bytes: Int64
    let sourceSHA256: String
    let readBack: HashRead
    let fullSync: Bool
    let seconds: Double
}

struct CopyFailure: Error {
    let underlying: Error
    let bytes: Int64
    let partURL: URL
}

struct PatternResult {
    let bytes: Int64
    let writtenSHA256: String
    let readBack: HashRead
    let fullSync: Bool
    let seconds: Double
}

struct PatternFailure: Error {
    let underlying: Error
    let bytes: Int64
}

/// A SHA-256 computed by reading a file, and whether F_NOCACHE was in effect for the read.
struct HashRead {
    let hex: String
    let cacheBypassed: Bool
}

extension SHA256.Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

private func posixError(_ operation: String) -> ProbeError {
    let code = errno
    return ProbeError("\(operation) failed: errno \(code) \(String(cString: strerror(code)))")
}

/// Sets F_NOCACHE on a write handle so written pages are not kept in memory, which lets the
/// read-back hit the device. Returns whether the flag was accepted.
@discardableResult
private func disableWriteCache(_ handle: FileHandle) -> Bool {
    fcntl(handle.fileDescriptor, F_NOCACHE, 1) != -1
}

/// F_FULLFSYNC asks the drive itself to flush its write cache. Falls back to fsync.
/// Returns true if F_FULLFSYNC succeeded.
private func fullSync(_ handle: FileHandle) throws -> Bool {
    if fcntl(handle.fileDescriptor, F_FULLFSYNC) != -1 { return true }
    try handle.synchronize()
    return false
}

/// Streams `src` into `dst` + ".r50part", hashing as it reads, writing with F_NOCACHE, then
/// F_FULLFSYNC, renames to `dst`, and re-reads `dst` with F_NOCACHE.
/// Never overwrites an existing `dst`. On failure the .r50part file is left in place, so the
/// caller can report what an unplug leaves behind.
func streamCopy(from src: URL, to dst: URL, chunk: Int = 8 << 20, progress: @escaping (Int64) -> Void) async throws -> CopyResult {
    let start = Date()
    let part = dst.deletingLastPathComponent().appendingPathComponent(dst.lastPathComponent + ".r50part")
    var hasher = SHA256()
    var total: Int64 = 0
    var synced = false
    do {
        if FileManager.default.fileExists(atPath: dst.path) {
            throw ProbeError("destination already exists: \(dst.lastPathComponent)")
        }
        guard FileManager.default.createFile(atPath: part.path, contents: nil) else {
            throw ProbeError("cannot create \(part.lastPathComponent)")
        }
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: part)
        var outputClosed = false
        defer { if !outputClosed { try? output.close() } }
        disableWriteCache(output)

        var lastReport = Date.distantPast
        while true {
            try Task.checkCancellation()
            let done: Bool = try autoreleasepool {
                guard let data = try input.read(upToCount: chunk), !data.isEmpty else { return true }
                hasher.update(data: data)
                try output.write(contentsOf: data)
                total += Int64(data.count)
                return false
            }
            if done { break }
            if Date().timeIntervalSince(lastReport) >= 1 {
                lastReport = Date()
                progress(total)
            }
        }
        synced = try fullSync(output)
        try output.close()
        outputClosed = true
        try FileManager.default.moveItem(at: part, to: dst)
    } catch {
        throw CopyFailure(underlying: error, bytes: total, partURL: part)
    }
    progress(total)
    let sourceHash = hasher.finalize().hex
    let readBack = try sha256NoCache(dst)
    return CopyResult(bytes: total, sourceSHA256: sourceHash, readBack: readBack, fullSync: synced, seconds: Date().timeIntervalSince(start))
}

/// SHA-256 of a file read with F_NOCACHE requested.
/// Note: pages already in memory may still be served from RAM; only a re-read after the
/// volume has been unplugged and replugged is guaranteed cold. See "Re-verify test files".
func sha256NoCache(_ url: URL, chunk: Int = 8 << 20) throws -> HashRead {
    let fd = open(url.path, O_RDONLY)
    guard fd >= 0 else { throw posixError("open \(url.lastPathComponent)") }
    defer { close(fd) }
    let bypassed = fcntl(fd, F_NOCACHE, 1) != -1
    var hasher = SHA256()
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16_384)
    defer { buffer.deallocate() }
    while true {
        let n = read(fd, buffer, chunk)
        if n < 0 { throw posixError("read \(url.lastPathComponent)") }
        if n == 0 { break }
        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
    }
    return HashRead(hex: hasher.finalize().hex, cacheBypassed: bypassed)
}

/// Writes `megabytes` chunks of 1,048,576 bytes to `url` (chunk i filled with UInt8(i % 251)),
/// hashing as it writes, with F_NOCACHE and F_FULLFSYNC, then verifies with `sha256NoCache`.
/// `progress` is called after each MB with the count written. Cancelling deletes the partial file.
func writeVerifyPattern(to url: URL, megabytes: Int, progress: (Int) -> Void, shouldCancel: () -> Bool) throws -> PatternResult {
    let start = Date()
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
        throw ProbeError("cannot create \(url.lastPathComponent)")
    }
    var hasher = SHA256()
    var written: Int64 = 0
    var synced = false
    do {
        let handle = try FileHandle(forWritingTo: url)
        var closed = false
        defer { if !closed { try? handle.close() } }
        disableWriteCache(handle)
        for i in 0..<megabytes {
            if shouldCancel() {
                try? handle.close()
                closed = true
                try? FileManager.default.removeItem(at: url)
                throw CancellationError()
            }
            try autoreleasepool {
                let chunk = Data(repeating: UInt8(i % 251), count: 1 << 20)
                hasher.update(data: chunk)
                try handle.write(contentsOf: chunk)
                written += Int64(chunk.count)
            }
            progress(i + 1)
        }
        synced = try fullSync(handle)
        try handle.close()
        closed = true
    } catch is CancellationError {
        throw CancellationError()
    } catch {
        throw PatternFailure(underlying: error, bytes: written)
    }
    let expected = hasher.finalize().hex
    let readBack = try sha256NoCache(url)
    return PatternResult(bytes: written, writtenSHA256: expected, readBack: readBack, fullSync: synced, seconds: Date().timeIntervalSince(start))
}

/// Describes how strong a read-back verification was, for the log line.
func verificationNote(cacheBypassed: Bool, fullSync: Bool) -> String {
    let cache = cacheBypassed ? "F_NOCACHE on" : "F_NOCACHE REFUSED"
    let sync = fullSync ? "F_FULLFSYNC ok" : "F_FULLFSYNC unsupported, fsync used"
    return "read-back match (\(cache), \(sync); cache not excluded — run Re-verify after replug)"
}

/// Expected hashes of files the spike wrote, so they can be re-verified after the SSD is
/// unplugged and replugged (a guaranteed cold read). Keyed by file name in R50Spike_Test/.
enum TestFileManifest {
    private static let key = "spike.manifest"

    static func record(_ name: String, sha256: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        all[name] = sha256
        UserDefaults.standard.set(all, forKey: key)
    }

    static func all() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

@MainActor
final class CopyProbeModel: ObservableObject {
    @Published var status = "idle"
    @Published var running = false
    private var cancelFlag = CancelFlag()

    func copy(_ src: URL) {
        guard let dest = writableDestination("copy") else { return }
        let scoped = src.startAccessingSecurityScopedResource()
        let volume = volumeInfo(for: dest)["volumeName"] ?? "?"
        running = true
        status = "copying \(src.lastPathComponent)…"
        Task.detached {
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            do {
                let dir = try spikeTestDirectory(in: dest)
                let targetName = "\(fileStamp())_\(src.lastPathComponent)"
                let target = dir.appendingPathComponent(targetName)
                let r = try await streamCopy(from: src, to: target) { bytes in
                    Task { @MainActor in self.status = "copied \(megabytes(bytes)) MB" }
                }
                let rate = Double(r.bytes) / 1_000_000 / max(r.seconds, 0.001)
                let match = r.sourceSHA256 == r.readBack.hex
                if match {
                    TestFileManifest.record(targetName, sha256: r.sourceSHA256)
                    slog("copy", .pass,
                         "\(src.lastPathComponent) \(r.bytes) B, \(String(format: "%.1f", rate)) MB/s incl. verify, sha256 \(r.sourceSHA256.prefix(12))…, \(verificationNote(cacheBypassed: r.readBack.cacheBypassed, fullSync: r.fullSync)), on volume \(volume)")
                } else {
                    slog("copy", .fail,
                         "\(src.lastPathComponent) hash MISMATCH: source \(r.sourceSHA256.prefix(12))…, read-back \(r.readBack.hex.prefix(12))… on volume \(volume)")
                }
                slog("sha256-full", .info, "\(src.lastPathComponent): \(r.sourceSHA256)")
            } catch let failure as CopyFailure {
                slog("copy", .fail, "\(describe(failure.underlying)) after \(failure.bytes) bytes; part file left: \(failure.partURL.lastPathComponent)")
            } catch {
                slog("copy", .fail, describe(error))
            }
            await MainActor.run {
                self.running = false
                self.status = "idle"
            }
        }
    }

    func writeLarge() {
        guard let dest = writableDestination("large-file") else { return }
        let info = volumeInfo(for: dest)
        let flag = CancelFlag()
        cancelFlag = flag
        running = true
        status = "writing 4.5 GB…"
        Task.detached {
            var lastMB = 0
            do {
                let dir = try spikeTestDirectory(in: dest)
                let name = "large-4500MB.bin"
                let url = dir.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: url)
                var lastUI = Date.distantPast
                let r = try writeVerifyPattern(to: url, megabytes: 4500, progress: { mb in
                    lastMB = mb
                    if Date().timeIntervalSince(lastUI) >= 1 {
                        lastUI = Date()
                        Task { @MainActor in self.status = "written \(mb) / 4500 MB" }
                    }
                }, shouldCancel: { flag.isSet })
                let match = r.writtenSHA256 == r.readBack.hex
                let rate = Double(r.bytes) / 1_000_000 / max(r.seconds, 0.001)
                if match {
                    TestFileManifest.record(name, sha256: r.writtenSHA256)
                    slog("large-file", .pass,
                         "\(r.bytes) B written on \(info["volumeName"] ?? "?") (\(info["format"] ?? "?")), \(String(format: "%.1f", rate)) MB/s incl. verify, \(verificationNote(cacheBypassed: r.readBack.cacheBypassed, fullSync: r.fullSync))")
                } else {
                    slog("large-file", .fail, "hash MISMATCH after writing \(r.bytes) B on \(info["volumeName"] ?? "?")")
                }
            } catch is CancellationError {
                slog("large-file", .info, "cancelled at \(lastMB) MB; partial file deleted")
            } catch let failure as PatternFailure {
                slog("large-file", .fail, "\(describe(failure.underlying)) at byte offset \(failure.bytes)")
            } catch {
                slog("large-file", .fail, describe(error))
            }
            await MainActor.run {
                self.running = false
                self.status = "idle"
            }
        }
    }

    /// Re-hashes every file the spike wrote and verified, against the hash recorded at write
    /// time. Run after unplugging and replugging the SSD: the remount guarantees the bytes are
    /// read from the drive, not from memory.
    func reverify() {
        guard let dest = Folders.shared.destination else {
            SpikeLog.shared.record("reverify", .fail, "pick the SSD destination folder first")
            return
        }
        let expected = TestFileManifest.all()
        if expected.isEmpty {
            SpikeLog.shared.record("reverify", .info, "no verified test files recorded yet")
            return
        }
        running = true
        status = "re-verifying \(expected.count) files…"
        Task.detached {
            let dir = dest.appendingPathComponent("R50Spike_Test", isDirectory: true)
            var passed = 0
            for name in expected.keys.sorted() {
                let url = dir.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    slog("reverify", .info, "\(name): not on this destination (skipped)")
                    continue
                }
                do {
                    let r = try sha256NoCache(url)
                    if r.hex == expected[name] {
                        passed += 1
                        slog("reverify", .pass, "\(name): matches hash recorded at write time")
                    } else {
                        slog("reverify", .fail, "\(name): MISMATCH (now \(r.hex.prefix(12))…, recorded \(expected[name]!.prefix(12))…)")
                    }
                } catch {
                    slog("reverify", .fail, "\(name): \(describe(error))")
                }
            }
            slog("reverify", .info, "\(passed) of \(expected.count) recorded files matched")
            await MainActor.run {
                self.running = false
                self.status = "idle"
            }
        }
    }

    func cancel() {
        cancelFlag.set()
    }

    func deleteTestFiles() {
        let log = SpikeLog.shared
        guard let dest = writableDestination("cleanup") else { return }
        let dir = dest.appendingPathComponent("R50Spike_Test", isDirectory: true)
        do {
            try FileManager.default.removeItem(at: dir)
            TestFileManifest.clear()
            log.record("cleanup", .pass, "deleted R50Spike_Test on destination")
        } catch {
            log.record("cleanup", .fail, describe(error))
        }
    }
}

struct CopyHashProbeSection: View {
    @StateObject private var model = CopyProbeModel()
    @ObservedObject private var folders = Folders.shared
    @State private var confirmDelete = false

    var body: some View {
        Section("Copy + SHA-256") {
            Button("Copy one file from source") {
                Importer.shared.request("copy-picker", types: [.item], directory: folders.source) { url in
                    model.copy(url)
                }
            }
            .disabled(model.running || folders.destination == nil)

            Button("Write + verify 4.5 GB test file") { model.writeLarge() }
                .disabled(model.running || folders.destination == nil)

            Button("Cancel") { model.cancel() }
                .disabled(!model.running)

            Button("Re-verify test files (after replug)") { model.reverify() }
                .disabled(model.running || folders.destination == nil)

            LabeledContent("Status", value: model.status)

            Button("Delete spike test files", role: .destructive) { confirmDelete = true }
                .disabled(model.running || folders.destination == nil)
                .confirmationDialog(
                    "Delete \(folders.destination?.appendingPathComponent("R50Spike_Test").path ?? "")?",
                    isPresented: $confirmDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { model.deleteTestFiles() }
                }
        }
    }
}
