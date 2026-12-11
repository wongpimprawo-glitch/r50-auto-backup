import SwiftUI
import CryptoKit
import Darwin

struct CopyResult {
    let bytes: Int64
    let sourceSHA256: String
    let readBackSHA256: String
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
    let readBackSHA256: String
    let seconds: Double
}

struct PatternFailure: Error {
    let underlying: Error
    let bytes: Int64
}

extension SHA256.Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

private func posixError(_ operation: String) -> ProbeError {
    let code = errno
    return ProbeError("\(operation) failed: errno \(code) \(String(cString: strerror(code)))")
}

/// Streams `src` into `dst` + ".r50part", hashing as it reads, then fsyncs, renames to `dst`,
/// and re-reads `dst` with the page cache bypassed. Never overwrites an existing `dst`.
/// On failure the .r50part file is left in place, so the caller can report what an unplug leaves.
func streamCopy(from src: URL, to dst: URL, chunk: Int = 8 << 20, progress: @escaping (Int64) -> Void) async throws -> CopyResult {
    let start = Date()
    let part = dst.deletingLastPathComponent().appendingPathComponent(dst.lastPathComponent + ".r50part")
    var hasher = SHA256()
    var total: Int64 = 0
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

        var lastReport = Date.distantPast
        while true {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: chunk), !data.isEmpty else { break }
            hasher.update(data: data)
            try output.write(contentsOf: data)
            total += Int64(data.count)
            if Date().timeIntervalSince(lastReport) >= 1 {
                lastReport = Date()
                progress(total)
            }
        }
        try output.synchronize()
        try output.close()
        outputClosed = true
        try FileManager.default.moveItem(at: part, to: dst)
    } catch {
        throw CopyFailure(underlying: error, bytes: total, partURL: part)
    }
    progress(total)
    let sourceHash = hasher.finalize().hex
    let readBack = try sha256NoCache(dst)
    return CopyResult(bytes: total, sourceSHA256: sourceHash, readBackSHA256: readBack, seconds: Date().timeIntervalSince(start))
}

/// SHA-256 of a file read with F_NOCACHE, so the bytes come from the device, not memory.
func sha256NoCache(_ url: URL, chunk: Int = 8 << 20) throws -> String {
    let fd = open(url.path, O_RDONLY)
    guard fd >= 0 else { throw posixError("open \(url.lastPathComponent)") }
    defer { close(fd) }
    if fcntl(fd, F_NOCACHE, 1) == -1 {
        let code = errno
        slog("nocache", .fail, "fcntl(F_NOCACHE) errno \(code) on \(url.lastPathComponent)")
    }
    var hasher = SHA256()
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16_384)
    defer { buffer.deallocate() }
    while true {
        let n = read(fd, buffer, chunk)
        if n < 0 { throw posixError("read \(url.lastPathComponent)") }
        if n == 0 { break }
        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
    }
    return hasher.finalize().hex
}

/// Writes `megabytes` chunks of 1,048,576 bytes to `url` (chunk i filled with UInt8(i % 251)),
/// hashing as it writes, then fsyncs and verifies with `sha256NoCache`.
/// `progress` is called after each MB with the count written. Cancelling deletes the partial file.
func writeVerifyPattern(to url: URL, megabytes: Int, progress: (Int) -> Void, shouldCancel: () -> Bool) throws -> PatternResult {
    let start = Date()
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
        throw ProbeError("cannot create \(url.lastPathComponent)")
    }
    var hasher = SHA256()
    var written: Int64 = 0
    do {
        let handle = try FileHandle(forWritingTo: url)
        var closed = false
        defer { if !closed { try? handle.close() } }
        for i in 0..<megabytes {
            if shouldCancel() {
                try? handle.close()
                closed = true
                try? FileManager.default.removeItem(at: url)
                throw CancellationError()
            }
            let chunk = Data(repeating: UInt8(i % 251), count: 1 << 20)
            hasher.update(data: chunk)
            try handle.write(contentsOf: chunk)
            written += Int64(chunk.count)
            progress(i + 1)
        }
        try handle.synchronize()
        try handle.close()
        closed = true
    } catch is CancellationError {
        throw CancellationError()
    } catch {
        throw PatternFailure(underlying: error, bytes: written)
    }
    let expected = hasher.finalize().hex
    let readBack = try sha256NoCache(url)
    return PatternResult(bytes: written, writtenSHA256: expected, readBackSHA256: readBack, seconds: Date().timeIntervalSince(start))
}

@MainActor
final class CopyProbeModel: ObservableObject {
    @Published var status = "idle"
    @Published var running = false
    private var cancelFlag = CancelFlag()

    func copy(_ src: URL) {
        let log = SpikeLog.shared
        guard let dest = Folders.shared.destination else {
            log.record("copy", .fail, "pick the SSD destination folder first")
            return
        }
        let scoped = src.startAccessingSecurityScopedResource()
        let volume = volumeInfo(for: dest)["volumeName"] ?? "?"
        running = true
        status = "copying \(src.lastPathComponent)…"
        Task.detached {
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            do {
                let dir = try spikeTestDirectory(in: dest)
                let target = dir.appendingPathComponent("\(fileStamp())_\(src.lastPathComponent)")
                let r = try await streamCopy(from: src, to: target) { bytes in
                    Task { @MainActor in self.status = "copied \(megabytes(bytes)) MB" }
                }
                let rate = Double(r.bytes) / 1_000_000 / max(r.seconds, 0.001)
                let match = r.sourceSHA256 == r.readBackSHA256
                slog("copy", match ? .pass : .fail,
                     "\(src.lastPathComponent) \(r.bytes) B, \(String(format: "%.1f", rate)) MB/s, sha256 \(r.sourceSHA256.prefix(12))… \(match ? "match" : "MISMATCH read-back \(r.readBackSHA256.prefix(12))…") on volume \(volume)")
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
        let log = SpikeLog.shared
        guard let dest = Folders.shared.destination else {
            log.record("large-file", .fail, "pick the SSD destination folder first")
            return
        }
        let info = volumeInfo(for: dest)
        let flag = CancelFlag()
        cancelFlag = flag
        running = true
        status = "writing 4.5 GB…"
        Task.detached {
            var lastMB = 0
            do {
                let dir = try spikeTestDirectory(in: dest)
                let url = dir.appendingPathComponent("large-4500MB.bin")
                try? FileManager.default.removeItem(at: url)
                var lastUI = Date.distantPast
                let r = try writeVerifyPattern(to: url, megabytes: 4500, progress: { mb in
                    lastMB = mb
                    if Date().timeIntervalSince(lastUI) >= 1 {
                        lastUI = Date()
                        Task { @MainActor in self.status = "written \(mb) / 4500 MB" }
                    }
                }, shouldCancel: { flag.isSet })
                let match = r.writtenSHA256 == r.readBackSHA256
                let rate = Double(r.bytes) / 1_000_000 / max(r.seconds, 0.001)
                slog("large-file", match ? .pass : .fail,
                     "\(r.bytes) B written and \(match ? "verified" : "MISMATCH") on \(info["volumeName"] ?? "?") (\(info["format"] ?? "?")), \(String(format: "%.1f", rate)) MB/s incl. verify")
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

    func cancel() {
        cancelFlag.set()
    }

    func deleteTestFiles() {
        let log = SpikeLog.shared
        guard let dest = Folders.shared.destination else { return }
        let dir = dest.appendingPathComponent("R50Spike_Test", isDirectory: true)
        do {
            try FileManager.default.removeItem(at: dir)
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
