import AVFoundation
import XCTest
@testable import BlitzRecorderApp

final class TmpExportBenchTests: XCTestCase {
    func testExportBench() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let projectPath = environment["BENCH_PROJECT"] else { throw XCTSkip("bench only") }
        let popout = environment["BENCH_POPOUT"] != "0"
        let output = URL(fileURLWithPath: environment["BENCH_DIR"] ?? "/Volumes/harddrive/tmp-export-bench", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let store = TakeFileStore()
        let project = try store.loadRecordingProject(at: URL(fileURLWithPath: projectPath))
        var base = RecordingSettings()
        base.outputDirectory = output
        let exportSettings = store.recordingSettings(from: project, baseSettings: base, outputFormat: .mp4)
        let take = store.recordingTake(from: project, settings: exportSettings, outputFormat: .mp4)
        let profile = ExportPerformanceProfile(preset: .custom, resolution: .p1080, framesPerSecond: 30, videoQuality: .high)
        let request = ProjectExportRequest(projectURL: URL(fileURLWithPath: projectPath), outputFormat: .mp4,
            performanceProfile: profile, destinationURL: output.appendingPathComponent("bench-\(popout ? "popout" : "plain").mp4"),
            hiddenVideoSources: [], mutedAudioSources: [], backgroundMusic: nil)
        let context = ProjectExportRenderPlan.context(request: request, captureSettings: exportSettings,
            exportSettings: exportSettings, take: take, originalSceneEvents: store.sceneEvents(from: project),
            outputProject: project, outputSceneEvents: store.sceneEvents(from: project))
        let events = context.renderSceneEvents.map { event -> RecordingSceneEvent in
            var scene = event.scene
            if !popout, scene.sceneLayout.cameraMask == .popout { scene.sceneLayout.cameraMask = .rectangle }
            return RecordingSceneEvent(time: event.time, scene: scene, transition: event.transition)
        }
        let renderSettings = context.renderSettings
        try? FileManager.default.removeItem(at: request.destinationURL)
        func cpuSeconds() -> Double {
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        let cpuStart = cpuSeconds()
        let start = CFAbsoluteTimeGetCurrent()
        let url = try await Merger.exportFinalVideo(FinalVideoExportRequest(take: context.take,
            settings: renderSettings, sceneEvents: events, backgroundMusic: nil,
            destinationURL: request.destinationURL, progressHandler: nil, timelineEdits: project.edits))
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        let cpu = cpuSeconds() - cpuStart
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        print(String(format: "EXPORT_BENCH popout=%@ cpu=%.1fs elapsed=%.1fs speed=%.2fx size=%.1fMB",
                     popout.description, cpu, elapsed, duration / elapsed, Double(size) / 1e6))
    }
}
