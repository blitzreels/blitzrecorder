import AppKit
import XCTest
@testable import BlitzRecorderApp

@MainActor
final class LocalExportProgressTests: XCTestCase {
    func testSkimmingStaysInsideTheExportedVideo() {
        XCTAssertEqual(ExportSkimPosition(-0.2).seconds(in: 6), 0)
        XCTAssertEqual(ExportSkimPosition(0.5).seconds(in: 6), 3)
        XCTAssertLessThan(ExportSkimPosition(1.2).seconds(in: 6), 6)
        XCTAssertEqual(ExportSkimPosition(1).seconds(in: 0.01), 0)
        XCTAssertEqual(ExportSkimPosition(.nan).seconds(in: 6), 0)
        XCTAssertEqual(ExportSkimPosition(1).seconds(in: .infinity), 0)
    }

    func testSkimmingUsesLatestPointerPositionAndClearsWhenLeaving() async throws {
        let fixture = try SyntheticRecording()
        try await fixture.writeVideo(.init(url: fixture.take.screenURL, frames: 120))
        let skimmer = ExportSkimmer()
        let task = Task { await skimmer.read(fixture.take.screenURL) }
        defer { task.cancel() }
        skimmer.move(.init(0.25))
        for _ in 0..<200 where skimmer.preview == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(skimmer.timeLabel, "0:01")
        XCTAssertLessThanOrEqual(try XCTUnwrap(skimmer.preview).width, 440)
        for i in 26...75 { skimmer.move(.init(Double(i) / 100)) }
        for _ in 0..<200 where skimmer.timeLabel != "0:03" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(skimmer.timeLabel, "0:03")
        skimmer.move(.init(0.2))
        skimmer.move(nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(skimmer.preview)
        XCTAssertNil(skimmer.timeLabel)
    }

    func testSavedMomentFollowsTheFinishedProjectOnly() throws {
        let fixture = try SyntheticRecording()
        let suite = "RecordingSaved.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        RecordingSettingsStore.save(fixture.settings, defaults: defaults)
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        defer { vm.prepareForWindowClose() }
        vm.session.stoppedDuration = 78
        vm.applyState(.idle)
        vm.applyPostRecordingProjectOutput(.init(projectURL: fixture.take.projectURL,
            sourceDirectory: fixture.take.scratchDirectory, warning: nil))
        let saved = try XCTUnwrap(vm.session.savedRecording)
        XCTAssertEqual(saved.projectID, vm.lastExportedProject?.id)
        XCTAssertEqual(saved.seconds, 78)
        vm.applyState(.starting)
        XCTAssertNil(vm.session.savedRecording)
        XCTAssertEqual(vm.session.stoppedDuration, 0)
    }

    func testProgressCombinesLayoutsAndResetsBetweenFiles() {
        let state = EditorExportState()
        state.isExportingVariants = true
        state.variantExportTotal = 2
        state.exportProgress = 1
        XCTAssertEqual(state.totalProgress, 0)
        state.variantExportIndex = 1
        XCTAssertEqual(state.totalProgress, 0.5)
        state.variantExportIndex = 2
        state.exportProgress = 0
        XCTAssertEqual(state.totalProgress, 0.5)
        state.exportProgress = 0.4
        XCTAssertEqual(state.totalProgress, 0.7, accuracy: 0.001)
        XCTAssertEqual(state.exportStage, "Exporting video 2 of 2")
        state.exportProgress = .nan
        XCTAssertEqual(state.totalProgress, 0.5)
        state.exportProgress = 1.01
        XCTAssertEqual(state.totalProgress, 1)
    }

    func testTimeEstimateWaitsForMeasuredProgress() {
        XCTAssertNil(LocalExportTiming(fraction: 0, elapsed: 10).remaining)
        XCTAssertNil(LocalExportTiming(fraction: 0.7, elapsed: 1).remaining)
        XCTAssertEqual(LocalExportTiming(fraction: 0.25, elapsed: 10).remaining, 30)
        XCTAssertNil(LocalExportTiming(fraction: 1, elapsed: 15).remaining)
    }

    func testMinimizedPreviewSkipsFramesAndNewLayoutResetsTheSampler() async throws {
        let fixture = try SyntheticRecording()
        let run = LocalVideoExport(details: .init(projectID: UUID(), title: "Test", format: .mov,
            resolution: .p1080, fps: 24, estimatedSize: "≈ 5 MB"), layout: .horizontal)
        run.begin(.horizontal)
        let first = try XCTUnwrap(run.sampler)
        run.minimized = true
        first.sample(.init(buffer: fixture.pixels, time: 4))
        run.minimized = false
        first.sample(.init(buffer: fixture.pixels, time: 2))
        for _ in 0..<200 where run.frame == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(run.frame?.width, 384)
        XCTAssertEqual(run.frame?.height, 216)
        run.begin(.vertical)
        XCTAssertNil(run.frame)
        XCTAssertFalse(run.sampler === first)
        XCTAssertTrue(run.summary.contains("1080 × 1920"))
        XCTAssertTrue(run.summary.contains("24 fps"))
        XCTAssertTrue(run.summary.contains("MOV"))
    }

    func testRealExportProducesCompositedPreviewAndReopensWithOutput() async throws {
        let fixture = try SyntheticRecording()
        try await fixture.writeVideo(.init(url: fixture.take.screenURL, frames: 60))
        let suite = "LocalExport.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        RecordingSettingsStore.save(fixture.settings, defaults: defaults)
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let store = TakeFileStore()
        let project = try store.loadRecordingProject(at: fixture.take.projectURL)
        let run = LocalVideoExport(details: .init(projectID: project.id, title: project.title, format: .mp4,
            resolution: .p720, fps: 24, estimatedSize: "≈ 2 MB"), layout: .horizontal)
        run.begin(.horizontal)
        let output = fixture.root.appendingPathComponent("Preview.mp4")
        let result = try await coordinator.exportProjectForAgent(.init(
            preview: run.sampler, outputLayout: .horizontal, projectURL: fixture.take.projectURL, outputFormat: .mp4,
            performanceProfile: .resolved(preset: .custom, sourceResolution: .p720, sourceFramesPerSecond: 30,
                customResolution: .p720, customFramesPerSecond: 24, customVideoQuality: .web),
            destinationURL: output, hiddenVideoSources: [], mutedAudioSources: [], backgroundMusic: nil))
        for _ in 0..<200 where run.frame == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(run.frame?.width, 384)
        XCTAssertEqual(run.frame?.height, 216)
        XCTAssertEqual(result.url, output)
        let saved = try store.loadRecordingProject(at: fixture.take.projectURL)
        XCTAssertEqual(saved.exports.last?.path, output.path)
        XCTAssertEqual(saved.exports.last?.framesPerSecond, 24)
        XCTAssertEqual(saved.settings.framesPerSecond, project.settings.framesPerSecond)
    }

    func testMinimizeAndRestoreDuringBatchKeepsBothFilesWithOriginalProject() async throws {
        let fixture = try SyntheticRecording()
        try await fixture.writeVideo(.init(url: fixture.take.screenURL, frames: 30))
        let suite = "LocalBatch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        RecordingSettingsStore.save(fixture.settings, defaults: defaults)
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        defer { vm.prepareForWindowClose() }
        let project = try TakeFileStore().loadRecordingProject(at: fixture.take.projectURL)
        vm.lastExportedProject = project
        vm.lastExportedSourceTakeURL = fixture.take.projectURL.deletingLastPathComponent()
        vm.studioMode = .edit
        coordinator.onExportProjectChanged = { [weak vm] in vm?.applyExportProject($0) }
        coordinator.onExportProgress = { [weak vm] in vm?.exports.exportProgress = $0 }
        var files: [URL] = []
        let profile = ExportPerformanceProfile.resolved(preset: .custom, sourceResolution: .p720,
            sourceFramesPerSecond: 30, customResolution: .p720, customFramesPerSecond: 24, customVideoQuality: .web)
        vm.exportOutputVariants(.init(
            local: .init(projectID: project.id, title: project.title, format: .mp4,
                         resolution: .p720, fps: 24, estimatedSize: "≈ 3 MB"),
            export: .init(outputFormat: .mp4, performanceProfile: profile, hiddenVideoSources: [],
                          mutedAudioSources: [], backgroundMusic: nil),
            layouts: [.horizontal, .square], onCompletion: { files = $0 }))
        let active = try XCTUnwrap(vm.exports.localExport)
        XCTAssertTrue(vm.showsExportCard)
        active.minimized = true
        XCTAssertFalse(vm.showsExportCard)
        vm.restoreLocalExport()
        XCTAssertTrue(vm.showsExportCard)
        for _ in 0..<1000 where vm.isExporting { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(vm.exports.lastExportError)
        XCTAssertFalse(vm.isExporting)
        XCTAssertNil(vm.exports.localExport)
        XCTAssertEqual(vm.exports.localResultProjectID, project.id)
        XCTAssertEqual(active.layout, .square)
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(vm.exports.variantExportURLs, files)
        XCTAssertEqual(vm.exports.lastExportSucceededURL, files.last)
        XCTAssertTrue(files.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == fixture.root.standardizedFileURL })
    }
}
