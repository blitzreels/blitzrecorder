import CoreGraphics
import XCTest
@testable import BlitzRecorderApp

final class ProjectLibraryPlaybackPresentationTests: XCTestCase {
    func testSelectionSummaryCombinesDurationAndProjectSize() {
        let summary = ProjectLibrarySelectionSummary([
            ProjectLibraryMetadata(
                thumbnail: nil,
                durationSeconds: 75,
                sourceSummary: "Screen",
                sizeBytes: 1_000_000, videoQuality: nil, sourceRoles: ["screen"]
            ),
            ProjectLibraryMetadata(
                thumbnail: nil,
                durationSeconds: 3_600,
                sourceSummary: "Camera",
                sizeBytes: 2_000_000, videoQuality: nil, sourceRoles: ["camera"]
            )
        ])

        XCTAssertEqual(summary.durationLabel, "1:01:15")
        XCTAssertEqual(summary.sizeBytes, 3_000_000)
    }

    func testMediaInventorySummaryCountsEveryCaptureType() {
        let summary = ProjectMediaInventorySummary(
            screenCaptureCount: 2,
            cameraCaptureCount: 1,
            audioTrackCount: 2
        )

        XCTAssertEqual(
            summary.label,
            "2 Screen captures · 1 Camera capture · 2 audio tracks"
        )
    }

    func testEmptyMediaInventoryExplainsMissingCaptureFiles() {
        let summary = ProjectMediaInventorySummary(
            screenCaptureCount: 0,
            cameraCaptureCount: 0,
            audioTrackCount: 0
        )

        XCTAssertEqual(summary.label, "No original capture files available")
    }

    func testPortraitVideoUsesPortraitSurface() {
        let layout = ProjectLibraryPlayerSizing.layout(.init(
            contentSize: CGSize(width: 1080, height: 1920),
            maximumSize: CGSize(width: 720, height: 420)
        ))

        XCTAssertEqual(layout.videoSize.width, 236.25, accuracy: 0.001)
        XCTAssertEqual(layout.videoSize.height, 420, accuracy: 0.001)
        XCTAssertEqual(layout.transportWidth, 720, accuracy: 0.001)
    }

    func testLandscapeVideoUsesLandscapeSurface() {
        let layout = ProjectLibraryPlayerSizing.layout(.init(
            contentSize: CGSize(width: 1920, height: 1080),
            maximumSize: CGSize(width: 720, height: 420)
        ))

        XCTAssertEqual(layout.videoSize.width, 720, accuracy: 0.001)
        XCTAssertEqual(layout.videoSize.height, 405, accuracy: 0.001)
        XCTAssertEqual(layout.transportWidth, 720, accuracy: 0.001)
    }

    func testOverviewUsesAvailableSpaceInARegularWindow() {
        let layout = ProjectLibraryOverviewSizing.layout(.init(
            viewportSize: CGSize(width: 1_100, height: 560)
        ))

        XCTAssertEqual(layout.contentWidth, 1_032, accuracy: 0.001)
        XCTAssertEqual(layout.playerMaximumSize.width, 1_032, accuracy: 0.001)
        XCTAssertEqual(layout.playerMaximumSize.height, 410, accuracy: 0.001)
    }

    func testOverviewGrowthIsCappedOnLargeDisplays() {
        let layout = ProjectLibraryOverviewSizing.layout(.init(
            viewportSize: CGSize(width: 1_600, height: 1_000)
        ))

        XCTAssertEqual(layout.contentWidth, 1_080, accuracy: 0.001)
        XCTAssertEqual(layout.playerMaximumSize.width, 1_080, accuracy: 0.001)
        XCTAssertEqual(layout.playerMaximumSize.height, 640, accuracy: 0.001)
    }

    func testDetailTabChangeDoesNotReloadCurrentProject() {
        let shouldReload = ProjectLibraryPlaybackReloadPolicy.shouldReload(.init(
            selectedProjectPath: "/recordings/project.json",
            loadedProjectPath: "/recordings/project.json",
            hasActivePlayback: true
        ))

        XCTAssertFalse(shouldReload)
    }

    func testProjectChangeReloadsPlayback() {
        let shouldReload = ProjectLibraryPlaybackReloadPolicy.shouldReload(.init(
            selectedProjectPath: "/recordings/new/project.json",
            loadedProjectPath: "/recordings/old/project.json",
            hasActivePlayback: true
        ))

        XCTAssertTrue(shouldReload)
    }

    func testEditedPreviewPrefersNewestExistingExport() {
        let older = exportRecord(path: "/tmp/old-export.mov", createdAt: 1)
        let newer = exportRecord(path: "/tmp/new-export.mov", createdAt: 2)
        let url = ProjectLibraryPreviewMedia.editedVideoURL(.init(
            exports: [older, newer],
            finalVideoPath: "/tmp/final.mov",
            editRevision: 0,
            layout: "horizontal",
            fileExists: { $0 == "/tmp/new-export.mov" || $0 == "/tmp/final.mov" }
        ))

        XCTAssertEqual(url?.path, "/tmp/new-export.mov")
    }

    func testEditedPreviewFallsBackToFinalVideoWhenExportsAreMissing() {
        let missing = exportRecord(path: "/tmp/missing-export.mov", createdAt: 2)
        let url = ProjectLibraryPreviewMedia.editedVideoURL(.init(
            exports: [missing],
            finalVideoPath: "/tmp/final.mov",
            editRevision: 0,
            layout: "horizontal",
            fileExists: { $0 == "/tmp/final.mov" }
        ))

        XCTAssertEqual(url?.path, "/tmp/final.mov")
    }

    func testEditedPreviewIsNilWhenNoEditedFileExists() {
        let missing = exportRecord(path: "/tmp/missing-export.mov", createdAt: 1)
        let url = ProjectLibraryPreviewMedia.editedVideoURL(.init(
            exports: [missing],
            finalVideoPath: "/tmp/missing-final.mov",
            editRevision: 0,
            layout: "horizontal",
            fileExists: { _ in false }
        ))

        XCTAssertNil(url)
    }

    private func exportRecord(path: String, createdAt: TimeInterval) -> RecordingProject.ExportRecord {
        RecordingProject.ExportRecord(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: createdAt),
            path: path,
            format: "mov",
            resolution: "1080p",
            framesPerSecond: 24,
            quality: "high",
            fileSizeBytes: 1_024,
            editRevision: 0
        )
    }
    func testSharedLibraryNeverStartsLocalMediaWork() {
        for exporting in [false, true] {
            let policy = ProjectLibraryWorkPolicy(section: .shared, isExporting: exporting)
            XCTAssertFalse(policy.loadsLocalProjects)
            XCTAssertFalse(policy.preparesPlayback)
            XCTAssertFalse(policy.generatesThumbnails)
            XCTAssertFalse(policy.analyzesAudio)
        }
    }

    func testExportAutomaticallyPreparesPlaybackWhileDeferringBackgroundAnalysis() {
        let automatic = ProjectLibraryWorkPolicy(section: .recordings, isExporting: true)
        XCTAssertTrue(automatic.loadsLocalProjects)
        XCTAssertTrue(automatic.preparesPlayback)
        XCTAssertFalse(automatic.generatesThumbnails)
        XCTAssertFalse(automatic.analyzesAudio)
        let finished = ProjectLibraryWorkPolicy(section: .recordings, isExporting: false)
        XCTAssertTrue(finished.preparesPlayback)
        XCTAssertTrue(finished.generatesThumbnails)
        XCTAssertTrue(finished.analyzesAudio)
    }

    @MainActor
    func testMetadataLoadedDuringExportStillGeneratesThumbnailAfterExport() throws {
        let fixture = try SyntheticRecording()
        let entry = try XCTUnwrap(TakeFileStore().loadProjectHistory(settings: fixture.settings).entries.first)
        let store = ProjectLibraryMetadataStore()
        store.store(.init(values: [(entry, .empty)], generatesThumbnails: false))
        XCTAssertFalse(store.needsLoad(.init(entry: entry, generatesThumbnails: false)))
        XCTAssertTrue(store.needsLoad(entry))
        store.store([(entry, .empty)])
        XCTAssertFalse(store.needsLoad(entry))
    }

    @MainActor
    func testCompositionPlaybackAdvancesOutputTimeInsideSingleSceneAndSyncsOnPause() async throws {
        let fixture = try SyntheticRecording()
        try await fixture.writeVideo(.init(url: fixture.take.screenURL, frames: 90))
        let project = try TakeFileStore().loadRecordingProject(at: fixture.take.projectURL)
        let playback = EditorPlaybackController()
        defer { playback.teardown() }

        await playback.load(project: project, baseSettings: fixture.settings)
        XCTAssertTrue(playback.isReady, playback.loadError ?? "Playback did not become ready")
        _ = playback.scene(at: 0)

        playback.togglePlayback()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(playback.isPlaying)
        XCTAssertEqual(playback.currentTime, 0, accuracy: 0.01)
        let liveOutputTime = playback.displayOutputTime()
        XCTAssertGreaterThan(liveOutputTime, 0.1)
        XCTAssertEqual(playback.nowPlayingTime, liveOutputTime, accuracy: 0.05)

        playback.togglePlayback()
        XCTAssertFalse(playback.isPlaying)
        XCTAssertGreaterThan(playback.currentTime, 0.1)
        XCTAssertGreaterThan(playback.displayOutputTime(), 0.1)
    }

}
