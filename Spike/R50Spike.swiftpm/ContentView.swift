import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject private var log = SpikeLog.shared
    @ObservedObject private var importer = Importer.shared
    @ObservedObject private var folders = Folders.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                List {
                    VolumeProbeSection()
                    CopyHashProbeSection()
                    CameraProbeSection()
                    #if BG_PROBE
                    BackgroundProbeSection()
                    #else
                    Section("Background") {
                        Text("Background probe: use the R50SpikeBG build")
                            .foregroundStyle(.secondary)
                    }
                    #endif
                    reportSection
                }
                .frame(maxWidth: 440)

                Divider()
                logView
            }
            .navigationTitle(SpikeLog.variant)
            .navigationBarTitleDisplayMode(.inline)
        }
        .fileImporter(
            isPresented: $importer.isPresented,
            allowedContentTypes: importer.types,
            allowsMultipleSelection: false,
            onCompletion: { result in importer.complete(result) },
            onCancellation: { importer.cancel() }
        )
        .fileDialogDefaultDirectory(importer.directory)
        .onChange(of: scenePhase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = (phase == .active)
            SpikeLog.shared.record("app", .info, "scenePhase=\(String(describing: phase))")
        }
        .task {
            UIApplication.shared.isIdleTimerDisabled = true
            _ = Folders.shared.resolveSaved()
        }
    }

    private var reportSection: some View {
        Section("Report") {
            Button("Copy report") {
                UIPasteboard.general.string = log.reportText()
                log.record("report", .info, "copied to clipboard (\(log.lines.count) lines)")
            }
            Button("Save report to SSD folder") {
                saveReport()
            }
            .disabled(folders.destination == nil)
            Button("Clear log", role: .destructive) {
                log.clear()
            }
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(log.lines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(color(for: line))
                            .textSelection(.enabled)
                            .id(index)
                    }
                }
                .padding(8)
            }
            .onChange(of: log.lines.count) { _, count in
                if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func color(for line: String) -> Color {
        if line.contains("] PASS ") { return .green }
        if line.contains("] FAIL ") { return .red }
        return .primary
    }

    private func saveReport() {
        guard let dest = writableDestination("report") else { return }
        do {
            let dir = try spikeTestDirectory(in: dest)
            let url = dir.appendingPathComponent("spike-report-\(fileStamp()).txt")
            try log.reportText().data(using: .utf8)!.write(to: url)
            log.record("report", .pass, "saved \(url.lastPathComponent)")
        } catch {
            log.record("report", .fail, "save failed: \(describe(error))")
        }
    }
}
