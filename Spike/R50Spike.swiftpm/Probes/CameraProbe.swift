import SwiftUI
import ImageCaptureCore
import CryptoKit

/// ImageCaptureCore probe: detect the R50 over USB (PTP), list its files, and stream-hash one
/// file without writing it anywhere. Nothing on the camera is modified.
/// Not @MainActor: ImageCaptureCore's delegate protocols are nonisolated; UI state is
/// published on the main queue explicitly.
final class CameraProbe: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    @Published var files: [ICCameraFile] = []
    @Published var status = "idle"
    @Published var busy = false

    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?
    private var started = false
    private let pendingRead = LockedBox<ReadOnce?>(nil)

    func start() {
        browser.delegate = self
        slog("camera-auth", .info, "contents status before request: \(browser.contentsAuthorizationStatus.rawValue)")
        slog("camera-auth", .info, "control status before request: \(browser.controlAuthorizationStatus.rawValue)")

        browser.requestContentsAuthorization { status in
            slog("camera-auth", .info, "contents authorization = \(status.rawValue)")
            self.browser.requestControlAuthorization { status in
                slog("camera-auth", .info, "control authorization = \(status.rawValue)")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            let contents = self.browser.contentsAuthorizationStatus
            let control = self.browser.controlAuthorizationStatus
            if contents == .notDetermined || control == .notDetermined {
                slog("camera-auth", .info, "still notDetermined after 30 s (contents=\(contents.rawValue), control=\(control.rawValue)) — if NO permission prompt appeared, this matches the iOS 26.1 bug FB20415228; if a prompt is waiting, answer it")
            }
        }

        if !started {
            browser.start()
            started = true
        }
        setStatus("searching…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            if self.camera == nil {
                slog("camera-detected", .info, "no camera found after 20 s — check camera menu \"Choose USB connection app\" = Photo Import/Remote Control")
                self.setStatus("no camera")
            }
        }
    }

    func hashFirst(ofExtension ext: String) async {
        let list = await MainActor.run { self.files }
        guard let file = list.first(where: { ($0.name ?? "").uppercased().hasSuffix("." + ext.uppercased()) }) else {
            slog("camera-read", .fail, "no .\(ext) file on camera")
            return
        }
        let name = file.name ?? "?"
        let size = file.fileSize
        if size <= 0 {
            slog("camera-read", .fail, "\(name): camera reports fileSize \(size); nothing to read")
            return
        }
        await MainActor.run { self.busy = true }
        setStatus("reading \(name)…")
        let start = Date()
        var hasher = SHA256()
        var offset: off_t = 0
        let chunk: off_t = 8 << 20
        do {
            while offset < size {
                let length = min(chunk, size - offset)
                let data: Data = try await withCheckedThrowingContinuation { continuation in
                    let once = ReadOnce(continuation)
                    self.pendingRead.set(once)
                    // ImageCaptureCore may never call back after a disconnect; don't wait forever.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
                        once.fail(ProbeError("no response from camera for 30 s"))
                    }
                    file.requestReadData(atOffset: offset, length: length) { data, error in
                        if let error {
                            once.fail(error)
                        } else if let data {
                            once.succeed(data)
                        } else {
                            once.fail(ProbeError("no data and no error"))
                        }
                    }
                }
                pendingRead.set(nil)
                if data.isEmpty { throw ProbeError("empty read at offset \(offset)") }
                hasher.update(data: data)
                offset += off_t(data.count)
                setStatus("read \(megabytes(Int64(offset))) / \(megabytes(Int64(size))) MB")
            }
            let seconds = Date().timeIntervalSince(start)
            let hex = hasher.finalize().hex
            let rate = Double(offset) / 1_000_000 / max(seconds, 0.001)
            slog("camera-read", offset == size ? .pass : .fail,
                 "\(name) \(offset) of \(size) B in \(String(format: "%.1f", seconds)) s (\(String(format: "%.1f", rate)) MB/s)")
            slog("sha256-full", .info, "\(name) via camera: \(hex)")
        } catch {
            pendingRead.set(nil)
            slog("camera-read", .fail, "\(name): \(describe(error)) after \(offset) bytes")
        }
        await MainActor.run { self.busy = false }
        setStatus("idle")
    }

    private func setStatus(_ text: String) {
        DispatchQueue.main.async { self.status = text }
    }

    // MARK: ICDeviceBrowserDelegate

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let cam = device as? ICCameraDevice else {
            slog("camera-detected", .info, "non-camera device added: \(device.name ?? "?")")
            return
        }
        camera = cam
        cam.delegate = self
        slog("camera-detected", .pass, cam.name ?? "unnamed camera")
        setStatus("opening session…")
        cam.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        slog("camera", .info, "disconnected (browser): \(device.name ?? "?")")
        pendingRead.get()?.fail(ProbeError("camera disconnected"))
        if device === camera {
            camera = nil
            DispatchQueue.main.async { self.files = [] }
            setStatus("disconnected")
        }
    }

    // MARK: ICDeviceDelegate

    func didRemove(_ device: ICDevice) {
        slog("camera", .info, "disconnected (device)")
        pendingRead.get()?.fail(ProbeError("camera disconnected"))
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error {
            slog("camera-session", .fail, describe(error))
        } else {
            slog("camera-session", .pass, "session open, waiting for catalog")
            setStatus("waiting for catalog…")
        }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        slog("camera", .info, "session closed \(error.map(describe) ?? "")")
    }

    // MARK: ICCameraDeviceDelegate

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        let all = (device.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
        var counts: [String: Int] = [:]
        for f in all {
            let ext = ((f.name ?? "") as NSString).pathExtension.uppercased()
            let key = ["CR3", "JPG", "JPEG", "MP4", "HIF", "HEIF"].contains(ext) ? (ext == "JPEG" ? "JPG" : (ext == "HEIF" ? "HIF" : ext)) : "other"
            counts[key, default: 0] += 1
        }
        let line = ["CR3", "JPG", "MP4", "HIF", "other"].map { "\($0)=\(counts[$0] ?? 0)" }.joined(separator: " ")
        slog("camera-catalog", .info, "\(all.count) files: \(line)")
        let missing = ["CR3", "JPG", "MP4"].filter { (counts[$0] ?? 0) == 0 }
        if missing.isEmpty {
            slog("camera-formats", .pass, "CR3, JPG and MP4 all listed")
        } else {
            slog("camera-formats", .fail, "missing \(missing.joined(separator: ", "))")
        }
        DispatchQueue.main.async {
            self.files = all
            self.status = "\(all.count) files"
        }
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        slog("camera", .info, "access restriction removed")
    }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        slog("camera", .info, "access restriction enabled (camera locked?)")
    }
}

struct CameraProbeSection: View {
    @StateObject private var probe = CameraProbe()

    var body: some View {
        Section("Camera (USB / ImageCaptureCore)") {
            Button("Find camera") { probe.start() }
            Button("Hash first CR3 via camera") {
                Task { await probe.hashFirst(ofExtension: "CR3") }
            }
            .disabled(probe.files.isEmpty || probe.busy)
            Button("Hash first MP4 via camera") {
                Task { await probe.hashFirst(ofExtension: "MP4") }
            }
            .disabled(probe.files.isEmpty || probe.busy)
            LabeledContent("Status", value: probe.status)
        }
    }
}

/// Resumes a read continuation exactly once, whichever comes first: the camera's callback,
/// a disconnect, or the timeout.
final class ReadOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    init(_ continuation: CheckedContinuation<Data, Error>) {
        self.continuation = continuation
    }

    func succeed(_ data: Data) { take()?.resume(returning: data) }
    func fail(_ error: Error) { take()?.resume(throwing: error) }

    private func take() -> CheckedContinuation<Data, Error>? {
        lock.lock()
        defer { lock.unlock() }
        let c = continuation
        continuation = nil
        return c
    }
}
