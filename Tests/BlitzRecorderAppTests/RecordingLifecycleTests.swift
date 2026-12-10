import AVFoundation
import AudioToolbox
import BlitzRecorderCore
import CoreGraphics
import CoreVideo
import Foundation
import ScreenCaptureKit
import XCTest
@testable import BlitzRecorderApp

final class RecordingLifecycleTests: XCTestCase {
    func testFractionalSpeedExportsCutVideoAndAudioWithoutCompositionGaps() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: settings.outputDirectory) }
        settings.enabledSources = [.screen, .microphone]
        settings.outputResolution = .p720
        let take = try TakeFileStore().createTake(settings: settings)
        try writeTestMovie(url: take.screenURL, codec: .h264,
                           color: (blue: 0, green: 0, red: 255, alpha: 255), frameCount: 90)
        try writeSilentAudioFile(url: take.audioURL)
        var edits = TimelineEdits.empty
        edits.cuts = [
            .init(start: 113.0 / 600, end: 244.0 / 600, kind: .manual, source: .user),
            .init(start: 791.0 / 600, end: 997.0 / 600, kind: .silence, source: .automatic)
        ]
        let sourceDuration = try await AVURLAsset(url: take.screenURL).load(.duration)
        let expected = TimelineTimeMap(takeDuration: sourceDuration, cuts: edits.cuts, playbackRate: 1.3)
        let output = try await Merger.exportFinalVideo(.init(take: take, settings: settings,
            sceneEvents: [], backgroundMusic: nil, destinationURL: nil, progressHandler: nil,
            timelineEdits: edits, playbackRate: 1.3))
        let inspection = try await SyntheticRecording.inspectVideo(output)
        XCTAssertGreaterThan(inspection.frames, 0)
        XCTAssertEqual(inspection.duration, expected.outputDuration.seconds, accuracy: 0.05)
        let audioTracks = try await AVURLAsset(url: output).loadTracks(withMediaType: .audio)
        XCTAssertFalse(audioTracks.isEmpty)
    }

    func testExportPreservesVideoWithSubframeLeadingTimestampGap() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: settings.outputDirectory) }
        settings.enabledSources = [.screen]
        settings.outputResolution = .p720
        let take = try TakeFileStore().createTake(settings: settings)
        try writeTestMovie(url: take.screenURL, codec: .h264,
                           color: (blue: 0, green: 0, red: 255, alpha: 255), frameCount: 30,
                           firstPresentationTime: CMTime(value: 1, timescale: 600))
        let result = try await Merger.exportFinalVideo(take: take, settings: settings)
        let pixel = try await samplePixelColors(in: result, normalizedPoints: [CGPoint(x: 0.5, y: 0.5)], at: .zero)[0]
        XCTAssertGreaterThan(pixel.red, 180)
        XCTAssertLessThan(pixel.blue, 40)
        let inspection = try await SyntheticRecording.inspectVideo(result)
        XCTAssertGreaterThan(inspection.frames, 0)
        XCTAssertEqual(inspection.duration, 1, accuracy: 0.05)
    }

    @MainActor
    func testFullDisplayZoomExportMatchesPreviewGeometry() async throws {
        for contentMode in [CameraContentMode.fit, .fill] {
            var settings = RecordingSettings()
            settings.outputDirectory = temporaryDirectory()
            settings.layout = .horizontal
            settings.enabledSources = [.screen]
            settings.outputResolution = .p720
            settings.screenContentMode = contentMode
            settings.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .horizontal)
            let take = try TakeFileStore().createTake(settings: settings)
            try writeCoordinateGradientMovie(url: take.screenURL, width: 160, height: 120)
            var edits = TimelineEdits.empty
            edits.zoom = .init(keyframes: [.init(time: 0, amount: 0.5, position: CGPoint(x: 0.4, y: -0.5))],
                               generatedFromCursor: true, intensity: 2)
            let scene = TimelineOverlayRenderer.scene(.init(
                scene: RecordingScene(settings: settings), edits: edits, time: 0.1))
            let canvas = CGRect(x: 0, y: 0, width: 1280, height: 720)
            let frame = SceneRenderGeometry(canvas: canvas, scene: scene, origin: .upperLeft)
                .sourceFrame(for: .screen, sourceAspectRatio: 4.0 / 3)
            let point = CGPoint(x: 0.25, y: 0.3)
            let expectedX = (point.x * canvas.width - frame.minX) / frame.width
            let expectedY = (point.y * canvas.height - frame.minY) / frame.height
            let result = try await Merger.exportFinalVideo(.init(take: take, settings: settings,
                sceneEvents: [.init(time: 0, scene: RecordingScene(settings: settings))],
                backgroundMusic: nil, destinationURL: nil, progressHandler: nil, timelineEdits: edits))
            let pixel = try await samplePixelColors(in: result, normalizedPoints: [point],
                                                   at: CMTime(seconds: 0.1, preferredTimescale: 600))[0]
            let expected = try await samplePixelColors(in: take.screenURL,
                normalizedPoints: [CGPoint(x: expectedX, y: expectedY)],
                at: CMTime(seconds: 0.1, preferredTimescale: 600))[0]
            XCTAssertEqual(pixel.red, expected.red, accuracy: 24)
            XCTAssertEqual(pixel.green, expected.green, accuracy: 24)
        }
    }

    @MainActor
    func testCursorAndCameraMotionPersistPreviewAndExportWithoutChangingSources() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.layout = .horizontal
        settings.enabledSources = [.screen, .camera]
        settings.outputResolution = .p720
        settings.sceneLayout = SceneLayout(
            screenFrame: CGRect(x: 0, y: 0, width: 1, height: 1),
            cameraFrame: CGRect(x: 0.7, y: 0.65, width: 0.25, height: 0.3))
        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(url: take.screenURL, codec: .h264,
                           color: (blue: 0, green: 0, red: 255, alpha: 255))
        try writeTestMovie(url: take.cameraURL, codec: .h264,
                           color: (blue: 255, green: 0, red: 0, alpha: 255))
        let sourceData = try Data(contentsOf: take.screenURL)
        let track = RecordingCursorTrack(version: 2, samples: (0..<30).map { index in
            .init(time: Double(index) / 60, x: 0.5, y: 0.5, clicked: false, rendered: true)
        })
        let trackData = try JSONEncoder().encode(track)
        let trackURL = take.scratchDirectory.appendingPathComponent("cursor-track.json")
        try trackData.write(to: trackURL)
        let original = try store.loadRecordingProject(at: take.projectURL)
        var edits = TimelineEdits.empty
        edits.cameraFollowsZoom = true
        edits.cursorStyle.scale = 3
        edits.zoom = .init(keyframes: [.init(time: 0, amount: 0.5, position: .zero)],
                           generatedFromCursor: true, intensity: 2)
        let edited = try store.updateProjectTimelineEdits(.init(
            projectURL: take.projectURL, edits: edits, baseSettings: settings))
        XCTAssertEqual(try store.loadRecordingProject(at: take.projectURL).edits, edits)
        let controller = EditorPlaybackController()
        await controller.load(project: edited, baseSettings: settings)
        defer { controller.teardown() }
        XCTAssertTrue(controller.isReady, controller.loadError ?? "")
        let previewScene = try XCTUnwrap(controller.scene(at: 0.1))
        XCTAssertEqual(previewScene.sceneLayout.cameraFrame.width, 0.1875, accuracy: 0.001)
        XCTAssertNotNil(controller.cursorTrack.sample(.init(time: 0.1, style: edits.cursorStyle)))
        let result = try await Merger.exportFinalVideo(.init(take: take, settings: settings,
            sceneEvents: store.sceneEvents(from: edited), backgroundMusic: nil, destinationURL: nil,
            progressHandler: nil, timelineEdits: edits))
        let dimensions = settings.outputResolution.dimensions(for: settings.layout)
        let canvas = CGRect(x: 0, y: 0, width: dimensions.width, height: dimensions.height)
        let geometry = SceneRenderGeometry(canvas: canvas, scene: previewScene, origin: .upperLeft)
        let sourceFrame = geometry.sourceFrame(for: .screen, sourceAspectRatio: 1,
            sourceCropAmount: previewScene.screenCropAmount, sourceCropPosition: previewScene.screenCropPosition)
        let sprite = try XCTUnwrap(CursorPresentationRenderer.sprite(.init(
            sample: .init(position: CGPoint(x: 0.5, y: 0.5), clickAge: 1, rotation: 0),
            style: edits.cursorStyle, sourceFrame: sourceFrame)))
        let pixels = try await samplePixelColors(in: result, normalizedPoints: [
            CGPoint(x: (sprite.frame.midX + sprite.frame.width * 5 / 128) / canvas.width,
                    y: (sprite.frame.midY + sprite.frame.height * 12 / 128) / canvas.height),
            CGPoint(x: 0.725, y: 0.15),
            CGPoint(x: geometry.targetRect(for: .camera).midX / canvas.width,
                    y: geometry.targetRect(for: .camera).midY / canvas.height)
        ], at: CMTime(seconds: 0.1, preferredTimescale: 600))
        XCTAssertLessThan(pixels[0].red, 150)
        XCTAssertLessThan(pixels[0].blue, 120)
        XCTAssertGreaterThan(pixels[1].red, 140)
        XCTAssertGreaterThan(pixels[2].blue, 140)
        XCTAssertEqual(try Data(contentsOf: take.screenURL), sourceData)
        XCTAssertEqual(try Data(contentsOf: trackURL), trackData)
        let restored = try store.restoreProjectSceneTimeline(.init(
            projectURL: take.projectURL, snapshot: original, baseSettings: settings))
        XCTAssertEqual(restored.edits, .empty)
    }

    @MainActor
    func testTimelineCutsPersistReloadPlaybackAndExportTheSameDuration() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .microphone]
        settings.outputResolution = .p720
        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(url: take.screenURL, codec: .h264,
                           color: (blue: 255, green: 0, red: 0, alpha: 255), frameCount: 12)
        try writeSilentAudioFile(url: take.audioURL)
        let original = try store.loadRecordingProject(at: take.projectURL)
        let controller = EditorPlaybackController()
        await controller.load(project: original, baseSettings: settings)
        defer { controller.teardown() }
        let edits = TimelineEdits(cuts: [.init(start: 0.1, end: 0.2, kind: .manual, source: .user)],
            textOverlays: [.init(start: 0, end: 1, text: "Title", frame: TextOverlay.defaultFrame(for: .title), style: .title)], zoom: .empty)
        let uncutDuration = controller.outputDuration
        await controller.refresh(.init(project: original, baseSettings: settings, previewCuts: edits.enabledCuts, preservesPreviewSceneOverride: false))
        XCTAssertTrue(controller.isReady, controller.loadError ?? "")
        XCTAssertEqual(controller.outputDuration, uncutDuration - 0.1, accuracy: 0.01)
        XCTAssertEqual(try store.loadRecordingProject(at: take.projectURL).edits, .empty)
        await controller.refresh(.init(project: original, baseSettings: settings, previewCuts: [], preservesPreviewSceneOverride: false))
        XCTAssertEqual(controller.outputDuration, uncutDuration, accuracy: 0.01)
        let edited = try store.updateProjectTimelineEdits(.init(projectURL: take.projectURL, edits: edits, baseSettings: settings))
        XCTAssertEqual(edited.edits, edits)
        await controller.refresh(.init(project: edited, baseSettings: settings, previewCuts: nil, preservesPreviewSceneOverride: false))
        XCTAssertEqual(controller.outputDuration, uncutDuration - 0.1, accuracy: 0.01)
        XCTAssertTrue(controller.isReady, controller.loadError ?? "")
        let playback = try await Merger.editorPlaybackComposition(take: take, settings: settings,
            sceneEvents: store.sceneEvents(from: edited), cuts: edits.enabledCuts)
        let audio = try XCTUnwrap(playback.audioInputs.first)
        XCTAssertEqual(audio.track.segments.filter { !$0.isEmpty }.count, 2)
        let result = try await Merger.exportFinalVideo(.init(take: take, settings: settings,
            sceneEvents: store.sceneEvents(from: edited), backgroundMusic: nil, destinationURL: nil,
            progressHandler: nil, timelineEdits: edits))
        let duration = try await AVURLAsset(url: result).load(.duration)
        XCTAssertEqual(duration.seconds, playback.duration.seconds, accuracy: 0.05)
        let restored = try store.restoreProjectSceneTimeline(.init(projectURL: take.projectURL, snapshot: original, baseSettings: settings))
        XCTAssertEqual(restored.edits, .empty)
    }

    @MainActor
    func testVoiceCleanupRefreshPreservesVideoPlayerPlayheadAndPreviewCuts() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .microphone]
        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(url: take.screenURL, codec: .h264,
                           color: (blue: 255, green: 0, red: 0, alpha: 255), frameCount: 45)
        try writeSilentAudioFile(url: take.audioURL)
        try store.writeRecordingProject(for: take, settings: settings,
                                        sceneEvents: [.init(time: 0, scene: RecordingScene(settings: settings))],
                                        finalVideoURL: nil)
        let project = try store.loadRecordingProject(at: take.projectURL)
        let controller = EditorPlaybackController()
        defer { controller.teardown() }
        let previewCuts = [TimelineCut(start: 0.1, end: 0.2, kind: .silence, source: .user)]
        await controller.refresh(.init(project: project, baseSettings: settings, previewCuts: previewCuts,
                                       preservesPreviewSceneOverride: false))
        let scene = try XCTUnwrap(controller.scene(at: 0))
        let player = try XCTUnwrap(controller.videoPlayer(for: .screen, scene: scene))
        let duration = controller.outputDuration
        controller.scrub(to: 0.3)
        controller.endScrub()
        var edits = project.edits
        edits.voiceCleanup.isEnabled = true
        let edited = try store.updateProjectTimelineEdits(.init(projectURL: take.projectURL, edits: edits,
                                                                baseSettings: settings))
        await controller.refresh(.init(project: edited, baseSettings: settings, previewCuts: previewCuts,
                                       preservesPreviewSceneOverride: false))
        XCTAssertTrue(controller.isReady, controller.loadError ?? "")
        XCTAssertNotNil(controller.heardMicrophoneURL)
        XCTAssertTrue(player === controller.videoPlayer(for: .screen, scene: scene))
        XCTAssertEqual(controller.currentTime, 0.3, accuracy: 0.01)
        XCTAssertEqual(controller.outputDuration, duration, accuracy: 0.01)
        XCTAssertTrue(edited.edits.cuts.isEmpty)
    }

    func testRecorderWindowCanOnlyCloseWhileIdle() {
        XCTAssertTrue(RecordingState.idle.allowsWindowClose)
        XCTAssertFalse(RecordingState.starting.allowsWindowClose)
        XCTAssertFalse(RecordingState.recording.allowsWindowClose)
        XCTAssertFalse(RecordingState.paused.allowsWindowClose)
        XCTAssertFalse(RecordingState.finishing.allowsWindowClose)
    }

    func testCaptureSourceRunSummaryRequiresVideoMedia() {
        let audioOnly = CaptureSourceRunSummary(completions: [
            .microphone: .wrote(URL(fileURLWithPath: "/tmp/audio.m4a"))
        ])
        XCTAssertFalse(audioOnly.hasVideoMedia)

        let screenVideo = CaptureSourceRunSummary(completions: [
            .screen: .wrote(URL(fileURLWithPath: "/tmp/screen.mov"))
        ])
        XCTAssertTrue(screenVideo.hasVideoMedia)

        let emptyCamera = CaptureSourceRunSummary(completions: [
            .camera: .empty(URL(fileURLWithPath: "/tmp/camera.mov"))
        ])
        XCTAssertFalse(emptyCamera.hasVideoMedia)
    }

    func testCaptureSourceRunSummarySanitizesRemoteIPhoneNoFramesFailure() {
        let summary = CaptureSourceRunSummary(
            completions: [.camera: .empty(URL(fileURLWithPath: "/tmp/camera.mov"))],
            stopFailures: [
                .camera: "Remote iPhone transfer failed: iPhone recording failed before stop: Cannot Complete Action. No video frames captured"
            ]
        )

        XCTAssertEqual(
            summary.stopFailureWarning,
            "Some sources stopped with errors: Camera: iPhone camera did not save usable video. Keep BlitzRecorder Camera open until recording stops, then retry."
        )
    }

    func testTakeFileStoreCreatesAndCleansScratchDirectory() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true

        let store = TakeFileStore()
        let take = try store.createTake(
            settings: settings,
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: take.scratchDirectory.path))
        XCTAssertEqual(take.screenURL.lastPathComponent, "screen.mov")
        XCTAssertEqual(take.cameraURL.lastPathComponent, "camera.mov")
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.sourceManifestURL.path))
        XCTAssertEqual(take.finalVideoURL.lastPathComponent, "\(String(take.scratchDirectory.lastPathComponent.prefix(19)))-final.mov")

        store.cleanupIntermediateFiles(for: take, settings: settings)

        XCTAssertFalse(FileManager.default.fileExists(atPath: take.scratchDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: settings.outputDirectory.appendingPathComponent("BlitzRecorder Source Takes").path
        ))
    }

    func testTakeFileStoreWritesSourceTakeManifest() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true
        settings.enabledSources = [.screen, .camera, .microphone]
        settings.outputResolution = .p720
        settings.outputVideoFormat = .mp4

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)

        let data = try Data(contentsOf: take.sourceManifestURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(SourceTakeManifest.self, from: data)

        XCTAssertEqual(manifest.version, 1)
        XCTAssertEqual(manifest.layout, CaptureLayout.vertical.rawValue)
        XCTAssertEqual(manifest.outputResolution, OutputResolution.p720.rawValue)
        XCTAssertEqual(manifest.outputVideoFormat, OutputVideoFormat.mp4.rawValue)
        XCTAssertEqual(manifest.enabledSources, ["Camera", "Microphone", "Screen"])
        XCTAssertTrue(manifest.sources.contains { $0.role == "screen" && $0.path == take.screenURL.path })
        XCTAssertNil(manifest.finalVideoPath)
    }

    func testTakeFileStoreKeepsSourceVideosInEditableMovContainer() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true
        settings.outputVideoFormat = .mp4

        let take = try TakeFileStore().createTake(settings: settings)

        XCTAssertEqual(take.screenURL.pathExtension, "mov")
        XCTAssertEqual(take.cameraURL.pathExtension, "mov")
        XCTAssertEqual(take.finalVideoURL.pathExtension, "mp4")
    }

    func testTakeFileStoreWritesRecoverableProjectByDefault() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()

        let take = try TakeFileStore().createTake(settings: settings)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let project = try decoder.decode(RecordingProject.self, from: Data(contentsOf: take.projectURL))
        let history = try decoder.decode(
            RecordingProjectHistory.self,
            from: Data(contentsOf: TakeFileStore().projectHistoryURL(for: settings))
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: take.sourceManifestURL.path))
        XCTAssertEqual(project.version, 1)
        XCTAssertEqual(project.takeDirectoryPath, take.scratchDirectory.path)
        XCTAssertEqual(project.projectPath, take.projectURL.path)
        XCTAssertEqual(project.sceneEvents.count, 1)
        XCTAssertTrue(project.sources.contains { $0.role == "screen" && $0.path == take.screenURL.path })
        XCTAssertEqual(history.entries.first?.projectPath, take.projectURL.path)
    }

    func testTakeFileStoreDeletesProjectAndHistoryButKeepsExportedVideo() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let exportURL = settings.outputDirectory.appendingPathComponent("finished.mov")
        try Data("export".utf8).write(to: exportURL)
        let project = try XCTUnwrap(store.loadProjectHistory(settings: settings).entries.first)

        try store.deleteProject(RecordingProjectDeletionRequest(
            project: project,
            settings: settings,
            disposition: .permanent
        ))

        XCTAssertFalse(FileManager.default.fileExists(atPath: take.scratchDirectory.path))
        XCTAssertTrue(store.loadProjectHistory(settings: settings).entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportURL.path))
    }

    func testRecordingProjectPersistsChaptersAndEditorTimeline() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let chapters = [
            RecordingProject.ChapterSnapshot(
                id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                time: 1.2,
                endTime: 4.8,
                title: "Setup",
                summary: "Intro and context",
                confidence: 0.92
            )
        ]
        let timeline = RecordingProject.TimelineSnapshot(
            tracks: [
                .init(id: "video-camera", kind: "video", title: "Camera", sourceRole: "camera")
            ],
            clips: [
                .init(
                    id: "clip-camera",
                    trackID: "video-camera",
                    sourceRole: "camera",
                    time: 0,
                    duration: 5,
                    startOffset: 0,
                    frame: RecordingProject.RectValue(CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6)),
                    crop: nil,
                    opacity: 1,
                    layerOrder: 1
                )
            ],
            keyframes: [
                .init(
                    id: "kf-camera-x",
                    clipID: "clip-camera",
                    property: "frame.x",
                    time: 1,
                    value: 0.15,
                    easing: "linear"
                )
            ]
        )

        try store.writeRecordingProject(
            for: take,
            settings: settings,
            sceneEvents: [RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings))],
            finalVideoURL: nil,
            chapters: chapters,
            editorTimeline: timeline
        )
        let project = try store.loadRecordingProject(at: take.projectURL)

        XCTAssertEqual(project.chapters, chapters)
        XCTAssertEqual(project.editorTimeline, timeline)
    }

    func testRecordingProjectPersistsEditorStateAndExportHistoryWithoutChangingCaptureFPS() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.framesPerSecond = 30

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let editorState = RecordingProject.EditorStateSnapshot(
            hiddenVideoSources: [SceneLayerKind.camera.rawValue],
            mutedAudioSources: [CaptureSource.microphone.rawValue],
            backgroundMusicPath: "/tmp/music.m4a",
            backgroundMusicBookmarkData: nil,
            backgroundMusicVolume: 0.24,
            exportRecipe: .init(
                preset: ExportPerformancePreset.custom.rawValue,
                format: OutputVideoFormat.mov.rawValue,
                resolution: OutputResolution.p1080.rawValue,
                framesPerSecond: 24,
                quality: ExportVideoQuality.high.rawValue,
                targetFileSize: nil
            )
        )
        let export = RecordingProject.ExportRecord(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            path: settings.outputDirectory.appendingPathComponent("finished.mov").path,
            format: OutputVideoFormat.mov.rawValue,
            resolution: OutputResolution.p1080.rawValue,
            framesPerSecond: 24,
            quality: ExportVideoQuality.high.rawValue,
            fileSizeBytes: 1_024
        )

        try store.writeRecordingProject(
            for: take,
            settings: settings,
            sceneEvents: [RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings))],
            finalVideoURL: URL(fileURLWithPath: export.path),
            editorState: editorState,
            exportRecord: export
        )
        let project = try store.loadRecordingProject(at: take.projectURL)
        let historyEntry = try XCTUnwrap(store.loadProjectHistory(settings: settings).entries.first)

        XCTAssertEqual(project.settings.framesPerSecond, 30)
        XCTAssertEqual(project.editorState, editorState)
        XCTAssertEqual(project.exports, [export])
        XCTAssertEqual(historyEntry.createdAt, project.createdAt)
        XCTAssertEqual(historyEntry.exports, [export])

        let updatedState = RecordingProject.EditorStateSnapshot(
            hiddenVideoSources: [],
            mutedAudioSources: [],
            backgroundMusicPath: nil,
            backgroundMusicBookmarkData: nil,
            backgroundMusicVolume: nil,
            exportRecipe: editorState.exportRecipe
        )
        let updatedProject = try store.updateProjectEditorState(.init(
            projectURL: take.projectURL,
            editorState: updatedState,
            baseSettings: settings
        ))

        XCTAssertEqual(updatedProject.editorState, updatedState)
        XCTAssertEqual(updatedProject.exports, [export])
        XCTAssertEqual(updatedProject.settings.framesPerSecond, 30)
    }

    func testRecordingProjectPersistsCaptureTimelineSync() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()

        let store = TakeFileStore()
        var take = try store.createTake(settings: settings)
        take.timelineTrimOffset = CMTime(seconds: 0.5, preferredTimescale: 600)
        take.sourceTimelineOffsets = [
            .microphone: CMTime(seconds: 0.1, preferredTimescale: 600)
        ]

        try store.writeRecordingProject(
            for: take,
            settings: settings,
            sceneEvents: [RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings))],
            finalVideoURL: nil
        )
        let project = try store.loadRecordingProject(at: take.projectURL)
        let restoredTake = store.recordingTake(
            from: project,
            settings: settings,
            outputFormat: settings.outputVideoFormat
        )

        XCTAssertEqual(project.timelineTrimOffsetSeconds, 0.5, accuracy: 0.0001)
        XCTAssertEqual(project.sourceTimelineOffsetSeconds[CaptureSource.microphone.rawValue], 0.1)
        XCTAssertEqual(restoredTake.timelineTrimOffset.seconds, 0.5, accuracy: 0.0001)
        XCTAssertEqual(restoredTake.sourceTimelineOffsets[.microphone]?.seconds ?? -1, 0.1, accuracy: 0.0001)
    }

    func testRecordingProjectDecodesLegacyProjectWithoutChaptersOrTimeline() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let data = try Data(contentsOf: take.projectURL)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "chapters")
        object.removeValue(forKey: "timeline")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let project = try decoder.decode(RecordingProject.self, from: legacyData)

        XCTAssertTrue(project.chapters.isEmpty)
        XCTAssertTrue(project.editorTimeline.tracks.isEmpty)
        XCTAssertTrue(project.editorTimeline.clips.isEmpty)
        XCTAssertTrue(project.editorTimeline.keyframes.isEmpty)
        XCTAssertEqual(project.editorState, .empty)
        XCTAssertTrue(project.exports.isEmpty)
    }

    func testTakeFileStoreRehydratesRecoverableProjectForExport() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.outputVideoFormat = .mov
        settings.canvasPadding = 0.08

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let project = try store.loadRecordingProject(at: take.projectURL)
        let exportSettings = store.recordingSettings(
            from: project,
            baseSettings: settings,
            outputFormat: .mp4
        )
        let exportTake = store.recordingTake(
            from: project,
            settings: exportSettings,
            outputFormat: .mp4
        )
        let sceneEvents = store.sceneEvents(from: project)

        XCTAssertEqual(exportSettings.outputVideoFormat, .mp4)
        XCTAssertEqual(exportSettings.canvasPadding, 0.08, accuracy: 0.0001)
        XCTAssertEqual(exportTake.scratchDirectory, take.scratchDirectory)
        XCTAssertEqual(exportTake.screenURL, take.screenURL)
        XCTAssertEqual(exportTake.finalVideoURL.pathExtension, "mp4")
        XCTAssertEqual(sceneEvents.count, 1)
        XCTAssertEqual(sceneEvents.first?.scene.sceneLayout, settings.sceneLayout)
    }

    func testTakeFileStoreUpdatesRecoverableProjectSceneCorrection() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.layout = .vertical
        settings.enabledSources = [.screen, .camera, .microphone]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try Data().write(to: take.screenURL)
        try Data().write(to: take.cameraURL)
        let updatedProject = try store.updateProjectSceneEvent(
            at: take.projectURL,
            eventIndex: 0,
            correction: .cameraOnly,
            baseSettings: settings
        )
        let scene = try XCTUnwrap(store.sceneEvents(from: updatedProject).first?.scene)

        XCTAssertEqual(scene.enabledSources, [.camera, .microphone])
        XCTAssertEqual(updatedProject.settings.enabledSources, ["Camera", "Microphone"])
        XCTAssertEqual(updatedProject.settings.hiddenSources, [])
        XCTAssertEqual(
            scene.sceneLayout,
            SceneLayout.presetLayout(
                .webcamFullscreen,
                for: .vertical,
                screenAspectRatio: scene.screenSourceGeometry.aspectRatio()
            )
        )
        XCTAssertEqual(store.loadProjectHistory(settings: settings).entries.first?.projectPath, take.projectURL.path)
    }

    func testTakeFileStorePersistsEditorScreenZoom() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try Data().write(to: take.screenURL)
        let updatedProject = try store.updateProjectScene(
            at: take.projectURL,
            eventIndex: 0,
            baseSettings: settings
        ) { scene in
            scene.screenCropAmount = CGPoint(x: 0.35, y: 0.35)
        }
        let reloadedProject = try store.loadRecordingProject(at: take.projectURL)

        XCTAssertEqual(
            store.sceneEvents(from: updatedProject).first?.scene.screenCropAmount,
            CGPoint(x: 0.35, y: 0.35)
        )
        XCTAssertEqual(
            store.sceneEvents(from: reloadedProject).first?.scene.screenCropAmount,
            CGPoint(x: 0.35, y: 0.35)
        )
    }

    func testTakeFileStoreRejectsSceneCorrectionForMissingSourceFile() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.layout = .vertical
        settings.enabledSources = [.screen, .camera]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try Data().write(to: take.screenURL)

        XCTAssertThrowsError(try store.updateProjectSceneEvent(
            at: take.projectURL,
            eventIndex: 0,
            correction: .cameraOnly,
            baseSettings: settings
        )) { error in
            XCTAssertTrue(error.recorderFailureDescription.contains("missing from this project"))
        }
    }

    func testTakeFileStoreInsertsProjectSceneEventForCut() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.layout = .horizontal
        settings.enabledSources = [.screen, .camera]
        settings.sceneLayout.cameraFrame = CGRect(x: 0.1, y: 0.1, width: 0.35, height: 0.35)

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let updatedProject = try store.insertProjectSceneEvent(
            at: take.projectURL,
            time: 1.25,
            baseSettings: settings
        )

        XCTAssertEqual(updatedProject.sceneEvents.map(\.time), [0, 1.25])
        let sceneEvents = store.sceneEvents(from: updatedProject)
        XCTAssertEqual(sceneEvents[1].scene.sceneLayout, settings.sceneLayout)
        XCTAssertEqual(updatedProject.settings.enabledSources, ["Camera", "Screen"])
        XCTAssertEqual(store.loadProjectHistory(settings: settings).entries.first?.projectPath, take.projectURL.path)
    }

    func testTakeFileStoreRemovesProjectSceneEventCut() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        _ = try store.insertProjectSceneEvent(
            at: take.projectURL,
            time: 1.25,
            baseSettings: settings
        )
        let updatedProject = try store.removeProjectSceneEvent(
            at: take.projectURL,
            eventIndex: 1,
            baseSettings: settings
        )

        XCTAssertEqual(updatedProject.sceneEvents.map(\.time), [0])
        XCTAssertThrowsError(try store.removeProjectSceneEvent(
            at: take.projectURL,
            eventIndex: 0,
            baseSettings: settings
        )) { error in
            XCTAssertTrue(error.recorderFailureDescription.contains("after the first segment"))
        }
    }

    func testEditorAssetsHideMissingInactiveSources() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try Data().write(to: take.screenURL)
        try Data().write(to: take.cameraURL)
        let project = try store.loadRecordingProject(at: take.projectURL)
        let assets = EditorAsset.assets(project: project, finalVideoURL: nil)

        XCTAssertEqual(assets.map(\.kind), [.screen, .camera])
        XCTAssertFalse(assets.contains { $0.title == "Transcript" })
        XCTAssertFalse(assets.contains { $0.kind == .microphone })
        XCTAssertFalse(assets.contains { $0.kind == .systemAudio })
    }

    func testEditorAssetsShowMissingSceneAudioSources() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try Data().write(to: take.screenURL)
        try Data().write(to: take.cameraURL)

        var sceneSettings = settings
        sceneSettings.enabledSources = [.screen, .camera, .microphone]
        let sceneEvent = RecordingSceneEvent(time: 0, scene: RecordingScene(settings: sceneSettings))
        try store.writeRecordingProject(
            for: take,
            settings: settings,
            sceneEvents: [sceneEvent],
            finalVideoURL: nil
        )

        let project = try store.loadRecordingProject(at: take.projectURL)
        let assets = EditorAsset.assets(project: project, finalVideoURL: nil)
        let microphoneAsset = try XCTUnwrap(assets.first { $0.kind == .microphone })

        XCTAssertEqual(assets.map(\.kind), [.screen, .camera, .microphone])
        XCTAssertFalse(microphoneAsset.exists)
    }

    func testEditorPlaybackCompositionRendersSourceFrame() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.layout = .horizontal
        settings.outputResolution = .p720
        settings.sceneLayout = SceneLayout.presetLayout(.cameraInset, for: .horizontal)

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: take,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        let generator = AVAssetImageGenerator(asset: playback.composition)
        generator.videoComposition = playback.videoComposition(hiding: [])
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        let image = try await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
        let colors = try samplePixelColors(
            in: image,
            normalizedPoints: [
                CGPoint(x: 0.5, y: 0.5),
                CGPoint(x: 0.82, y: 0.76)
            ]
        )

        XCTAssertTrue(colors.contains { color in
            color.red > 40 || color.green > 40 || color.blue > 40
        })
    }

    @MainActor
    func testEditorSceneRefreshPreservesReadyPlayer() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]
        settings.layout = .horizontal
        settings.outputResolution = .p720
        settings.sceneLayout.screenFrame = CGRect(x: 0.05, y: 0.1, width: 0.7, height: 0.7)

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255),
            frameCount: 90
        )

        let initialProject = try store.updateProjectScene(
            at: take.projectURL,
            eventIndex: 0,
            baseSettings: settings
        ) { _ in }
        let controller = EditorPlaybackController()
        await controller.load(project: initialProject, baseSettings: settings)
        let initialPlayer = try XCTUnwrap(controller.videoPlayer(for: .screen, scene: RecordingScene(settings: RecordingSettings())))
        let initialPreviewRevision = controller.previewSceneRevision
        var livePreviewScene = try XCTUnwrap(controller.scene(at: 0))
        livePreviewScene.canvasPadding = 0.1
        livePreviewScene.screenCornerRadius = 0.12
        livePreviewScene.screenShadowEnabled = true
        controller.setPreviewSceneOverride(livePreviewScene, at: 0)

        XCTAssertGreaterThan(controller.previewSceneRevision, initialPreviewRevision)
        XCTAssertEqual(controller.scene(at: 0)?.canvasPadding, 0.1)
        XCTAssertEqual(controller.scene(at: 0)?.screenCornerRadius, 0.12)
        XCTAssertEqual(controller.scene(at: 0)?.screenShadowEnabled, true)

        let canvasProject = try store.updateProjectScene(
            at: take.projectURL,
            eventIndex: 0,
            baseSettings: settings
        ) { scene in
            scene.canvasPadding = livePreviewScene.canvasPadding
            scene.screenCornerRadius = livePreviewScene.screenCornerRadius
            scene.screenShadowEnabled = livePreviewScene.screenShadowEnabled
        }
        await controller.refresh(.init(
            project: canvasProject,
            baseSettings: settings, previewCuts: nil,
            preservesPreviewSceneOverride: true
        ))

        XCTAssertTrue(initialPlayer === controller.videoPlayer(for: .screen, scene: RecordingScene(settings: RecordingSettings())))
        XCTAssertEqual(controller.scene(at: 0)?.canvasPadding, 0.1)
        XCTAssertEqual(controller.scene(at: 0)?.screenCornerRadius, 0.12)
        XCTAssertEqual(controller.scene(at: 0)?.screenShadowEnabled, true)

        XCTAssertTrue(controller.isReady)

        let view = EditorCompositedPlayerView(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        view.controller = controller
        view.configure(renderSize: controller.renderSize)
        view.refresh()
        let canvas = try XCTUnwrap(view.layer?.sublayers?.first)
        let source = try XCTUnwrap(canvas.sublayers?.last)
        let clip = try XCTUnwrap(source.sublayers?.first)
        let playerLayer = try XCTUnwrap(clip.sublayers?.first as? AVPlayerLayer)
        let initialShadow = try XCTUnwrap(source.shadowPath)
        let initialFrame = source.frame
        view.refresh()
        XCTAssertTrue(source.shadowPath === initialShadow)

        livePreviewScene.canvasPadding = 0.2
        controller.setPreviewSceneOverride(livePreviewScene, at: 0)
        view.refresh()
        XCTAssertNotEqual(source.frame, initialFrame)

        let editedFrame = source.frame
        view.setFrameSize(CGSize(width: 320, height: 180))
        view.refresh()
        XCTAssertEqual(source.frame.width, editedFrame.width / 2, accuracy: 0.01)

        controller.setHidden(true, kind: .screen)
        view.refresh()
        XCTAssertTrue(source.isHidden)
        controller.setHidden(false, kind: .screen)
        view.refresh()
        XCTAssertFalse(source.isHidden)

        await controller.load(project: canvasProject, baseSettings: settings)
        view.refresh()
        let reloadedPlayerLayer = try XCTUnwrap(clip.sublayers?.first as? AVPlayerLayer)
        XCTAssertFalse(reloadedPlayerLayer === playerLayer)
        XCTAssertNil(playerLayer.player)
        XCTAssertFalse(initialPlayer === reloadedPlayerLayer.player)
        XCTAssertTrue(reloadedPlayerLayer.player === controller.videoPlayer(for: .screen, scene: RecordingScene(settings: RecordingSettings())))

        EditorCompositedPlayer.dismantleNSView(view, coordinator: ())
        XCTAssertNil(reloadedPlayerLayer.player)
        view.refresh()
        let reattachedPlayerLayer = try XCTUnwrap(clip.sublayers?.first as? AVPlayerLayer)
        XCTAssertTrue(reattachedPlayerLayer.player === controller.videoPlayer(for: .screen, scene: RecordingScene(settings: RecordingSettings())))
        view.teardown()
        controller.teardown()
    }

    @MainActor
    func testEditorCanvasUsesSceneLayerOrder() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.layout = .horizontal
        settings.outputResolution = .p720
        settings.sceneLayout.layerOrder = [.camera, .screen]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        for url in [take.screenURL, take.cameraURL] {
            try writeTestMovie(
                url: url,
                codec: .h264,
                color: (blue: 255, green: 0, red: 0, alpha: 255),
                frameCount: 30
            )
        }
        let project = try store.loadRecordingProject(at: take.projectURL)
        let controller = EditorPlaybackController()
        await controller.load(project: project, baseSettings: settings)
        let view = EditorCompositedPlayerView(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        defer {
            view.teardown()
            controller.teardown()
        }
        view.controller = controller
        view.configure(renderSize: controller.renderSize)
        view.refresh()

        let canvas = try XCTUnwrap(view.layer?.sublayers?.first)
        let sources = try XCTUnwrap(canvas.sublayers?.filter {
            $0.sublayers?.first?.sublayers?.first is AVPlayerLayer
        })
        let screen = try XCTUnwrap(sources.first {
            ($0.sublayers?.first?.sublayers?.first as? AVPlayerLayer)?.player === controller.videoPlayer(for: .screen, scene: RecordingScene(settings: RecordingSettings()))
        })
        let camera = try XCTUnwrap(sources.first {
            ($0.sublayers?.first?.sublayers?.first as? AVPlayerLayer)?.player === controller.videoPlayer(for: .camera, scene: RecordingScene(settings: RecordingSettings()))
        })
        XCTAssertGreaterThan(screen.zPosition, camera.zPosition)

        var scene = try XCTUnwrap(controller.scene(at: 0))
        scene.sceneLayout.layerOrder = [.screen, .camera]
        controller.setPreviewSceneOverride(scene, at: 0)
        view.refresh()
        XCTAssertGreaterThan(camera.zPosition, screen.zPosition)
    }

    func testEditorPlaybackPlayerItemProducesVideoOutputFrame() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.layout = .horizontal
        settings.outputResolution = .p720
        settings.sceneLayout = SceneLayout.presetLayout(.webcamLeft, for: .horizontal)

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255),
            frameCount: 90
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            frameCount: 90
        )

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: take,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        let item = playback.playerItem()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        let targetTime = CMTime(seconds: 1, preferredTimescale: 600)
        await player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        try await Task.sleep(for: .milliseconds(350))
        player.pause()

        let itemTime = player.currentTime()
        let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
            ?? output.copyPixelBuffer(forItemTime: targetTime, itemTimeForDisplay: nil)
        guard let pixelBuffer else {
            return XCTFail("Editor AVPlayerItem produced no video frame")
        }
        let center = samplePixelColor(
            in: pixelBuffer,
            x: CVPixelBufferGetWidth(pixelBuffer) / 2,
            y: CVPixelBufferGetHeight(pixelBuffer) / 2
        )

        XCTAssertTrue(center.red > 40 || center.green > 40 || center.blue > 40)
    }

    func testEditorPlaybackInfersLegacyCameraStartupOffsetFromShorterSidecar() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.layout = .vertical
        settings.outputResolution = .p720
        settings.sceneLayout = SceneLayout.presetLayout(.screenTop50, for: .vertical)

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255),
            frameCount: 90
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            frameCount: 75
        )

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: take,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        let cameraInput = try XCTUnwrap(playback.sourceInputs.first { $0.kind == .camera })
        let screenInput = try XCTUnwrap(playback.sourceInputs.first { $0.kind == .screen })

        XCTAssertEqual(cameraInput.timelineOffset.seconds, 0.5, accuracy: 0.05)
        XCTAssertEqual(playback.duration.seconds, screenInput.duration.seconds, accuracy: 0.05)
    }

    func testEditorPlaybackBuildsTrimmedPerSourceVideoAsset() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]
        settings.outputResolution = .p720

        let store = TakeFileStore()
        var take = try store.createTake(settings: settings)
        take.timelineTrimOffset = CMTime(seconds: 0.5, preferredTimescale: 600)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255),
            frameCount: 60
        )

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: take,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        let videoAsset = try XCTUnwrap(playback.videoAsset(for: .screen))
        let videoDuration = try await videoAsset.load(.duration)
        let screenInput = try XCTUnwrap(playback.sourceInputs.first { $0.kind == .screen })

        XCTAssertEqual(screenInput.timelineOffset.seconds, -0.5, accuracy: 0.0001)
        XCTAssertEqual(videoDuration.seconds, 1.5, accuracy: 0.05)
        XCTAssertEqual(playback.duration.seconds, 1.5, accuracy: 0.05)
    }

    func testEditorPlaybackTrimsAudioFromItsCapturedClockOrigin() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.microphone]
        settings.outputResolution = .p720

        let store = TakeFileStore()
        var take = try store.createTake(settings: settings)
        take.timelineTrimOffset = CMTime(seconds: 0.4, preferredTimescale: 600)
        take.sourceTimelineOffsets = [
            .microphone: CMTime(seconds: 0.1, preferredTimescale: 600)
        ]
        try writeSilentAudioFile(url: take.audioURL)

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: take,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        let input = try XCTUnwrap(playback.audioInputs.first)

        XCTAssertEqual(input.track.timeRange.start.seconds, 0, accuracy: 0.0001)
        XCTAssertEqual(input.track.timeRange.duration.seconds, 0.2, accuracy: 0.03)
        XCTAssertEqual(playback.duration.seconds, 0.2, accuracy: 0.03)
    }

    func testEditorPlaybackTrimsProcessedCameraLeadInUsingRawCameraTiming() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.layout = .horizontal
        settings.outputResolution = .p720
        settings.sceneLayout = SceneLayout.presetLayout(.webcamLeft, for: .horizontal)

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let processedCameraURL = take.scratchDirectory.appendingPathComponent("camera-background-removed.mov")
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255),
            frameCount: 60
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            frameCount: 60,
            firstPresentationTime: CMTime(seconds: 0.3, preferredTimescale: 600)
        )
        try writeTestMovie(
            url: processedCameraURL,
            codec: .proRes4444,
            color: (blue: 0, green: 0, red: 255, alpha: 128),
            frameCount: 69
        )
        let processedTake = RecordingTake(
            scratchDirectory: take.scratchDirectory,
            screenURL: take.screenURL,
            cameraURL: processedCameraURL,
            audioURL: take.audioURL,
            systemAudioURL: take.systemAudioURL,
            transcriptURL: take.transcriptURL,
            finalVideoURL: take.finalVideoURL,
            outputVideoFormat: take.outputVideoFormat,
            titleSlug: take.titleSlug
        )

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: processedTake,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        let cameraInput = try XCTUnwrap(playback.sourceInputs.first { $0.kind == .camera })

        XCTAssertEqual(cameraInput.timelineOffset.seconds, 0.3, accuracy: 0.05)
        XCTAssertEqual(cameraInput.sourceStartOffset.seconds, 0.3, accuracy: 0.05)
    }

    func testEditorSceneTitleUsesVisibleFullFrameLayer() {
        var layout = SceneLayout()
        layout.screenFrame = CGRect(x: -1.0802469135802468, y: 0, width: 3.1604938271604937, height: 1)
        layout.cameraFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
        layout.layerOrder = [.screen, .camera]
        let scene = RecordingScene(
            enabledSources: [.screen, .camera],
            sceneLayout: layout
        )

        XCTAssertEqual(EditorSceneTitle.title(for: scene), "Camera")
    }

    func testEditorSceneTitleKeepsScreenAndCameraWhenBothAreVisible() {
        let scene = RecordingScene(
            enabledSources: [.screen, .camera],
            sceneLayout: SceneLayout.presetLayout(.cameraInset, for: .vertical)
        )

        XCTAssertEqual(EditorSceneTitle.title(for: scene), "Screen + Camera")
    }

    func testEditorPlaybackPlayerItemProducesFrameWithTransparentCamera() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.layout = .vertical
        settings.outputResolution = .p720
        settings.sceneLayout = SceneLayout.presetLayout(.screenTop50, for: .vertical)

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255),
            frameCount: 90
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .proRes4444,
            color: (blue: 0, green: 0, red: 255, alpha: 96),
            frameCount: 90
        )

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: take,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        let item = playback.playerItem()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        let targetTime = CMTime(seconds: 1, preferredTimescale: 600)
        await player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        defer { player.pause() }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var pixelBuffer: CVPixelBuffer?
        while ProcessInfo.processInfo.systemUptime < deadline {
            pixelBuffer = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil)
                ?? output.copyPixelBuffer(forItemTime: targetTime, itemTimeForDisplay: nil)
            if pixelBuffer != nil || item.status == .failed {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard let pixelBuffer else {
            return XCTFail("Editor AVPlayerItem produced no transparent-camera video frame; status=\(item.status.rawValue)")
        }
        let center = samplePixelColor(
            in: pixelBuffer,
            x: CVPixelBufferGetWidth(pixelBuffer) / 2,
            y: CVPixelBufferGetHeight(pixelBuffer) / 2
        )

        XCTAssertTrue(center.red > 40 || center.green > 40 || center.blue > 40)
    }

    func testEditorPlaybackCompositionPlaysAudioOnlyProject() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.microphone]
        settings.layout = .horizontal
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let writer = try AudioSampleFileWriter(url: take.audioURL)
        for packet in 0..<12 {
            let sampleBuffer = try makeSilentAudioSampleBuffer(
                presentationTime: CMTime(value: CMTimeValue(packet * 480), timescale: 48_000),
                frames: 480
            )
            writer.append(sampleBuffer)
        }
        let completion = try await writer.finish()
        XCTAssertTrue(completion.wroteMedia)
        let sidecarAsset = AVURLAsset(url: take.audioURL)
        let sidecarTracks = try await sidecarAsset.loadTracks(withMediaType: .audio)
        let sidecarDuration = try await sidecarAsset.load(.duration)

        XCTAssertEqual(sidecarTracks.count, 1)
        XCTAssertGreaterThan(sidecarDuration.seconds, 0)

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: take,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        _ = playback.playerItem()
        let audioTracks = try await playback.composition.loadTracks(withMediaType: .audio)

        XCTAssertEqual(playback.audioInputs.map(\.source), [.microphone])
        XCTAssertGreaterThan(playback.duration.seconds, 0)
        XCTAssertEqual(audioTracks.count, 1)
    }

    func testEditorPlaybackCompositionLeavesOutAudioOfDisabledSourcesLikeTheExport() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]
        settings.layout = .horizontal
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255),
            frameCount: 30
        )
        let writer = try AudioSampleFileWriter(url: take.audioURL)
        for packet in 0..<12 {
            let sampleBuffer = try makeSilentAudioSampleBuffer(
                presentationTime: CMTime(value: CMTimeValue(packet * 480), timescale: 48_000),
                frames: 480
            )
            writer.append(sampleBuffer)
        }
        let completion = try await writer.finish()
        XCTAssertTrue(completion.wroteMedia)

        let project = try store.loadRecordingProject(at: take.projectURL)
        let playback = try await Merger.editorPlaybackComposition(
            take: take,
            settings: settings,
            sceneEvents: store.sceneEvents(from: project)
        )
        _ = playback.playerItem()
        let audioTracks = try await playback.composition.loadTracks(withMediaType: .audio)

        XCTAssertEqual(playback.audioInputs.map(\.source), [])
        XCTAssertEqual(audioTracks.count, 0)
    }

    func testTakeFileStoreCanOptOutOfRecoverableProjectFiles() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = false

        let take = try TakeFileStore().createTake(settings: settings)

        XCTAssertFalse(FileManager.default.fileExists(atPath: take.sourceManifestURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.projectURL.path))
    }

    func testTakeFileStorePrefixesGeneratedSlugWithTakeDate() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true

        let store = TakeFileStore()
        let take = try store.createTake(
            settings: settings,
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let datePrefix = String(take.scratchDirectory.lastPathComponent.prefix(19))

        XCTAssertEqual(
            store.datedSlug(for: take, slug: "better-video-title"),
            "\(datePrefix)-better-video-title"
        )
        XCTAssertEqual(
            store.datedSlug(for: take, slug: "2023-11-14-22-13-20-better-video-title"),
            "2023-11-14-22-13-20-better-video-title"
        )
        XCTAssertEqual(
            store.datedSlug(for: take, slug: nil),
            datePrefix
        )
    }

    func testTitleGeneratorRejectsLowSignalTranscript() async {
        do {
            _ = try await TitleGenerator().title(.init(transcript: "Um. Yeah. Thank you."))
            XCTFail("Expected a low-signal transcript to be rejected")
        } catch TranscriptTitleGenerationError.transcriptTooShort {
        } catch {
            XCTFail("Unexpected title generation error: \(error)")
        }
    }

    func testOutputDirectoryPreflightRequiresWritableExportFolder() throws {
        var settings = RecordingSettings()
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("BlitzRecorderTests-\(UUID().uuidString)")
        try "not a directory".write(to: fileURL, atomically: true, encoding: .utf8)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: fileURL)
        }
        settings.outputDirectory = fileURL.appendingPathComponent("child", isDirectory: true)

        XCTAssertThrowsError(try TakeFileStore().prepareOutputDirectory(settings: settings)) { error in
            guard case RecorderError.outputDirectoryUnavailable = error else {
                return XCTFail("Expected outputDirectoryUnavailable, got \(error)")
            }
        }
    }

    func testOutputDirectoryPreflightCreatesWritableScratchRoot() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()

        let access = try TakeFileStore().prepareOutputDirectory(settings: settings)
        defer { access.stop() }

        XCTAssertTrue(FileManager.default.fileExists(atPath: settings.outputDirectory.path))
    }

    func testOutputDirectoryPreflightExplainsPermissionRecovery() throws {
        var settings = RecordingSettings()
        let blockedDirectory = temporaryDirectory()
        try FileManager.default.createDirectory(at: blockedDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blockedDirectory.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blockedDirectory.path)
            try? FileManager.default.removeItem(at: blockedDirectory)
        }
        settings.outputDirectory = blockedDirectory

        XCTAssertThrowsError(try TakeFileStore().prepareOutputDirectory(settings: settings)) { error in
            guard case RecorderError.outputDirectoryUnavailable(let reason) = error else {
                return XCTFail("Expected outputDirectoryUnavailable, got \(error)")
            }
            XCTAssertTrue(reason.contains("Choose this folder again in Export Settings"))
        }
    }

    func testAvailableCapacityFallsBackWhenImportantUsageCapacityIsZero() {
        let capacity = TakeFileStore.availableCapacityForRecording(
            importantUsageCapacity: 0,
            fallbackCapacity: 501_766_684_672,
            fileSystemCapacity: nil
        )

        XCTAssertEqual(capacity, 501_766_684_672)
        XCTAssertGreaterThan(capacity ?? 0, TakeFileStore.minimumAvailableCapacityBytes)
    }

    func testAvailableCapacityFallsBackToFileSystemCapacityForExternalVolumes() {
        let capacity = TakeFileStore.availableCapacityForRecording(
            importantUsageCapacity: 0,
            fallbackCapacity: 0,
            fileSystemCapacity: 501_766_684_672
        )

        XCTAssertEqual(capacity, 501_766_684_672)
        XCTAssertGreaterThan(capacity ?? 0, TakeFileStore.minimumAvailableCapacityBytes)
    }

    func testAvailableCapacityStillBlocksWhenNoCapacityIsReported() {
        let capacity = TakeFileStore.availableCapacityForRecording(
            importantUsageCapacity: 0,
            fallbackCapacity: nil,
            fileSystemCapacity: nil
        )

        XCTAssertEqual(capacity, 0)
        XCTAssertLessThan(capacity ?? .max, TakeFileStore.minimumAvailableCapacityBytes)
    }

    func testRemoteCameraPendingImportStorePersistsRecoveryMetadata() throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()

        let store = RemoteCameraPendingImportStore()
        let takeID = UUID()
        let pendingImport = RemoteCameraPendingImport(
            takeID: takeID,
            serviceID: "iphone-15-pro",
            scratchDirectory: settings.outputDirectory.appendingPathComponent("scratch", isDirectory: true),
            destinationURL: settings.outputDirectory.appendingPathComponent("scratch/camera.mov"),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            expectedByteCount: nil
        )

        store.upsert(pendingImport, settings: settings)
        XCTAssertEqual(store.all(settings: settings), [pendingImport])

        store.updateExpectedByteCount(takeID: takeID, expectedByteCount: 42, settings: settings)
        XCTAssertEqual(store.all(settings: settings).first?.expectedByteCount, 42)

        store.remove(takeID: takeID, settings: settings)
        XCTAssertTrue(store.all(settings: settings).isEmpty)
    }

    @MainActor
    func testCaptureSourceRunStartPropagatesCameraStartupFailure() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.camera, .microphone]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let cameraRecorder = FailingCameraCaptureRecorder(error: RecorderError.cameraDidNotStart)
        let microphoneRecorder = SpyMicrophoneCaptureRecorder()
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: NoopScreenCaptureRecorder(),
            cameraRecorder: cameraRecorder,
            audioRecorder: microphoneRecorder,
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        do {
            try await run.start()
            XCTFail("Expected Camera startup failure")
        } catch {
            XCTAssertEqual(error.localizedDescription, RecorderError.cameraDidNotStart.localizedDescription)
        }
        XCTAssertEqual(cameraRecorder.startCount, 1)
        XCTAssertEqual(microphoneRecorder.startCount, 1)
    }

    @MainActor
    func testCaptureSourceRunStartCleansUpAttemptedSourcesAfterFailure() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .microphone]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let screenRecorder = SpyScreenCaptureRecorder(stopCompletion: .empty(take.screenURL))
        let microphoneRecorder = FailingStartMicrophoneCaptureRecorder(error: RecorderError.microphoneUnavailable)
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: screenRecorder,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: microphoneRecorder,
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        do {
            try await run.start()
            XCTFail("Expected microphone startup failure")
        } catch {
            XCTAssertEqual(error.localizedDescription, RecorderError.microphoneUnavailable.localizedDescription)
        }

        XCTAssertEqual(screenRecorder.stopCount, 1)
        XCTAssertEqual(microphoneRecorder.stopCount, 1)
    }

    @MainActor
    func testCaptureSourceRunPassesSharedTimelineStartToSources() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .microphone]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let timelineStart = CMTime(value: 42, timescale: 1_000)
        let screenRecorder = SpyScreenCaptureRecorder(stopCompletion: .empty(take.screenURL))
        let microphoneRecorder = SpyMicrophoneCaptureRecorder()
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            timelineStartTime: timelineStart,
            screenRecorder: screenRecorder,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: microphoneRecorder,
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        let start = try await run.start()
        _ = await run.stop()

        XCTAssertEqual(start.timelineStartTime, timelineStart)
        XCTAssertEqual(screenRecorder.capturedTimelineStartTime, timelineStart)
        XCTAssertEqual(microphoneRecorder.capturedTimelineStartTime, timelineStart)
    }

    @MainActor
    func testCaptureSourceRunCanStartScreenSourceAfterRecordingStarts() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.microphone]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let timelineStart = CMTime(value: 42, timescale: 1_000)
        let screenRecorder = SpyScreenCaptureRecorder(stopCompletion: .wrote(take.screenURL))
        let microphoneRecorder = SpyMicrophoneCaptureRecorder()
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            timelineStartTime: timelineStart,
            screenRecorder: screenRecorder,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: microphoneRecorder,
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        try await run.start()
        var updatedSettings = settings
        updatedSettings.enabledSources = [.screen, .microphone]
        try await run.startEnabledSources(settings: updatedSettings, pickedScreenFilter: nil)
        let summary = await run.stop()

        XCTAssertEqual(microphoneRecorder.startCount, 1)
        XCTAssertEqual(screenRecorder.startCount, 1)
        XCTAssertEqual(screenRecorder.capturedTimelineStartTime, timelineStart)
        XCTAssertEqual(summary.completions[.screen], .wrote(take.screenURL))
    }

    @MainActor
    func testCaptureSourceRunUpdatesActiveScreenCaptureSettings() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let screenRecorder = SpyScreenCaptureRecorder(stopCompletion: .wrote(take.screenURL))
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: screenRecorder,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: SpyMicrophoneCaptureRecorder(),
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        try await run.start()
        var updatedSettings = settings
        updatedSettings.screenCrop = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.6)
        try await run.updateScreenCapture(settings: updatedSettings, pickedScreenFilter: nil)

        XCTAssertEqual(screenRecorder.startCount, 1)
        XCTAssertEqual(screenRecorder.updateCount, 1)
        XCTAssertEqual(screenRecorder.updatedSettings?.screenCrop, updatedSettings.screenCrop)
        _ = await run.stop()
    }

    @MainActor
    func testCaptureSourceRunRetargetsScreenAndSystemAudioTogether() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .systemAudio]

        let take = try TakeFileStore().createTake(settings: settings)
        let screenRecorder = SpyScreenCaptureRecorder(stopCompletion: .wrote(take.screenURL))
        let systemAudioRecorder = SpySystemAudioCaptureRecorder()
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: screenRecorder,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: SpyMicrophoneCaptureRecorder(),
            systemAudioRecorder: systemAudioRecorder
        )

        try await run.start()
        try await run.updateScreenCapture(settings: settings, pickedScreenFilter: nil)

        XCTAssertEqual(screenRecorder.updateCount, 1)
        XCTAssertEqual(systemAudioRecorder.updateCount, 1)
        _ = await run.stop()
    }

    @MainActor
    func testCaptureSourceRunRollsBackBothStreamsWhenRetargetFails() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .systemAudio]

        let take = try TakeFileStore().createTake(settings: settings)
        let screenRecorder = SpyScreenCaptureRecorder(stopCompletion: .wrote(take.screenURL))
        let systemAudioRecorder = SpySystemAudioCaptureRecorder(failOnUpdateCount: 1)
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: screenRecorder,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: SpyMicrophoneCaptureRecorder(),
            systemAudioRecorder: systemAudioRecorder
        )

        try await run.start()
        var updatedSettings = settings
        updatedSettings.screenCrop = CGRect(x: 0.2, y: 0.1, width: 0.6, height: 0.8)

        do {
            try await run.updateScreenCapture(settings: updatedSettings, pickedScreenFilter: nil)
            XCTFail("Expected the system-audio retarget to fail")
        } catch {}

        XCTAssertEqual(screenRecorder.updateCount, 2)
        XCTAssertNil(screenRecorder.updatedSettings?.screenCrop)
        XCTAssertEqual(systemAudioRecorder.updateCount, 2)
        _ = await run.stop()
    }

    @MainActor
    func testCaptureSourceRunPausesScreenSourceAddedWhilePaused() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.microphone]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let screenRecorder = SpyScreenCaptureRecorder(stopCompletion: .empty(take.screenURL))
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: screenRecorder,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: SpyMicrophoneCaptureRecorder(),
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        try await run.start()
        run.pause()
        var updatedSettings = settings
        updatedSettings.enabledSources = [.screen, .microphone]
        try await run.startEnabledSources(settings: updatedSettings, pickedScreenFilter: nil)

        XCTAssertEqual(screenRecorder.pauseCount, 1)
        _ = await run.stop()
    }

    @MainActor
    func testCaptureSourceRunStartsEnabledSourcesBeforeWaitingForStartupCompletionAndStopsEverySource() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera, .microphone, .systemAudio]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let order = OrderedCaptureEvents()
        let startup = ConcurrentStartupProbe()
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: BlockingScreenCaptureRecorder(startup: startup, order: order),
            cameraRecorder: BlockingCameraCaptureRecorder(startup: startup, order: order),
            audioRecorder: BlockingMicrophoneCaptureRecorder(startup: startup, order: order),
            systemAudioRecorder: BlockingSystemAudioCaptureRecorder(startup: startup, order: order)
        )

        let startTask = Task { @MainActor in
            try await run.start()
        }
        await startup.waitUntilStarted(count: 4, timeout: 1)
        let startedSources = await startup.startedSnapshot
        XCTAssertEqual(startedSources.count, 4)
        XCTAssertEqual(Set(startedSources), Set([.screen, .microphone, .systemAudio, .camera]))

        await startup.releaseAll()
        _ = try await startTask.value
        _ = await run.stop()

        XCTAssertEqual(Set(order.stopped), Set([.microphone, .systemAudio, .camera, .screen]))
    }

    @MainActor
    func testCaptureSourceRunSwitchesMicrophoneWithoutStoppingOtherSources() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .microphone]
        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let microphone = SpyMicrophoneCaptureRecorder()
        let screen = OrderedScreenCaptureRecorder(order: OrderedCaptureEvents())
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: screen,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: microphone,
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        _ = try await run.start()
        try await run.switchMicrophone(to: "replacement-microphone")

        XCTAssertEqual(microphone.switchedDeviceIDs, ["replacement-microphone"])
        _ = await run.stop()
    }

    @MainActor
    func testCaptureSourceRunCanUseRemoteCameraAdapterForCameraSource() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let localCamera = FailingCameraCaptureRecorder(error: RecorderError.cameraDidNotStart)
        let remoteCamera = SpyRemoteCameraCaptureRecorder(completion: .wrote(take.cameraURL))
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: SpyScreenCaptureRecorder(stopCompletion: .wrote(take.screenURL)),
            cameraRecorder: localCamera,
            remoteCameraRecorder: remoteCamera,
            audioRecorder: SpyMicrophoneCaptureRecorder(),
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        let start = try await run.start()
        let summary = await run.stop()

        XCTAssertEqual(localCamera.startCount, 0)
        XCTAssertEqual(remoteCamera.startCount, 1)
        XCTAssertEqual(remoteCamera.stopCount, 1)
        XCTAssertEqual(remoteCamera.capturedHostTimelineStartTime, start.hostTimelineStartTime)
        XCTAssertEqual(remoteCamera.capturedStartSettings?.selectedCameraID, settings.selectedCameraID)
        XCTAssertEqual(summary.completions[.camera], .wrote(take.cameraURL))
    }

    @MainActor
    func testCaptureSourceRunStopPreservesVideoCompletionWhenAudioStopFails() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .microphone]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let screenRecorder = SpyScreenCaptureRecorder(stopCompletion: .wrote(take.screenURL))
        let microphoneRecorder = FailingStopMicrophoneCaptureRecorder(error: RecorderError.microphoneUnavailable)
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: screenRecorder,
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: microphoneRecorder,
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        try await run.start()
        let summary = await run.stop()

        XCTAssertTrue(summary.hasVideoMedia)
        XCTAssertEqual(summary.completions[.screen], .wrote(take.screenURL))
        XCTAssertEqual(summary.stopFailures[.microphone], RecorderError.microphoneUnavailable.localizedDescription)
        XCTAssertTrue(summary.stopFailureWarning?.contains("Microphone") == true)
        XCTAssertEqual(
            summary.savedRecordingStopWarning,
            "Microphone audio could not be finalized. Saved video is intact, but that audio track may be missing."
        )
        XCTAssertEqual(screenRecorder.stopCount, 1)
        XCTAssertEqual(microphoneRecorder.stopCount, 1)
    }

    @MainActor
    func testCaptureSourceRunPreservesCompletedAudioWhenStopReportsError() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .systemAudio]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let systemAudioRecorder = CompletedStopFailureSystemAudioCaptureRecorder(
            completion: .wrote(take.systemAudioURL),
            error: RecorderError.captureStreamStopped("display went away")
        )
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: SpyScreenCaptureRecorder(stopCompletion: .wrote(take.screenURL)),
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: SpyMicrophoneCaptureRecorder(),
            systemAudioRecorder: systemAudioRecorder
        )

        try await run.start()
        let summary = await run.stop()

        XCTAssertEqual(summary.completions[.systemAudio], .wrote(take.systemAudioURL))
        XCTAssertTrue(summary.stopFailures[.systemAudio]?.contains("display went away") == true)
        XCTAssertNil(summary.savedRecordingStopWarning)
    }

    @MainActor
    func testCaptureSourceRunWarnsWhenMicrophoneSynchronizationFails() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .microphone]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let microphoneRecorder = FailingSynchronizationMicrophoneCaptureRecorder(
            completion: .wrote(take.audioURL),
            error: RecorderError.mediaWriteFailed("timing correction failed")
        )
        let run = CaptureSourceRun(
            take: take,
            settings: settings,
            pickedScreenFilter: nil,
            screenRecorder: SpyScreenCaptureRecorder(stopCompletion: .wrote(take.screenURL)),
            cameraRecorder: FailingCameraCaptureRecorder(error: RecorderError.noCamera),
            audioRecorder: microphoneRecorder,
            systemAudioRecorder: NoopSystemAudioCaptureRecorder()
        )

        try await run.start()
        let summary = await run.stop()

        XCTAssertEqual(summary.completions[.microphone], .wrote(take.audioURL))
        XCTAssertEqual(summary.synchronizationFailures, [.microphone])
        XCTAssertEqual(
            summary.savedRecordingStopWarning,
            "Microphone timing could not be corrected. Saved video is intact, but that audio may drift."
        )
    }

    func testDirectMovieWriterRetimesAudioAgainstHostClock() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .microphone]
        settings.outputResolution = .p720
        settings.framesPerSecond = 30

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let writer = try DirectMovieWriter(take: take, settings: settings)
        let distantAudioPTS = CMTime(seconds: 100_000, preferredTimescale: 48_000)
        let audioSample = try makeSilentAudioSampleBuffer(
            presentationTime: distantAudioPTS,
            frames: 480
        )

        writer.appendAudio(audioSample, source: .microphone)

        let start = CMClockGetTime(CMClockGetHostTimeClock())
        for frame in 0..<12 {
            let sourceTime = CMTimeAdd(start, CMTime(value: CMTimeValue(frame), timescale: 30))
            writer.appendVideo(sourceTime: sourceTime) { [weak self] pixelBuffer in
                self?.fill(pixelBuffer, color: (blue: 40, green: 120, red: 220, alpha: 255))
                return true
            }
        }

        let completion = try await writer.finish()

        XCTAssertTrue(completion.wroteMedia)
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.finalVideoURL.path))
    }

    func testVideoFileWriterFallsBackWhenTimelineUsesDifferentClock() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("video.mov")
        let writer = try VideoFileWriter(
            url: url,
            width: 64,
            height: 64,
            bitrate: 1_000_000,
            fps: 30,
            outputFormat: .mov,
            timelineStartTime: CMTime(seconds: 100_000, preferredTimescale: 1_000_000_000)
        )

        for frame in 0..<12 {
            let sampleBuffer = try makeVideoSampleBuffer(
                presentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)
            )
            writer.append(sampleBuffer)
        }

        let completion = try await writer.finish()

        XCTAssertTrue(completion.wroteMedia)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testVideoFileWriterPreservesLeadingTimelineGap() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("video.mov")
        let writer = try VideoFileWriter(
            url: url,
            width: 64,
            height: 64,
            bitrate: 1_000_000,
            fps: 30,
            outputFormat: .mov,
            timelineStartTime: .zero
        )

        for frame in 0..<12 {
            let sampleBuffer = try makeVideoSampleBuffer(
                presentationTime: CMTime(seconds: 0.5 + Double(frame) / 30.0, preferredTimescale: 600)
            )
            writer.append(sampleBuffer)
        }

        let completion = try await writer.finish()
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)

        XCTAssertTrue(completion.wroteMedia)
        XCTAssertGreaterThan(duration.seconds, 0.65)
    }

    func testAudioSampleFileWriterFallsBackWhenTimelineUsesDifferentClock() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("audio.m4a")
        let writer = try AudioSampleFileWriter(
            url: url,
            timelineStartTime: CMTime(seconds: 100_000, preferredTimescale: 1_000_000_000)
        )

        for packet in 0..<12 {
            let sampleBuffer = try makeSilentAudioSampleBuffer(
                presentationTime: CMTime(value: CMTimeValue(packet * 480), timescale: 48_000),
                frames: 480
            )
            writer.append(sampleBuffer)
        }

        let completion = try await writer.finish()

        XCTAssertTrue(completion.wroteMedia)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testAudioSampleFileWriterFallsBackWhenAudioClockLeadsTimeline() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("audio.m4a")
        let writer = try AudioSampleFileWriter(
            url: url,
            timelineStartTime: CMTime(seconds: 10, preferredTimescale: 48_000)
        )

        for packet in 0..<12 {
            let sampleBuffer = try makeSilentAudioSampleBuffer(
                presentationTime: CMTime(value: CMTimeValue(packet * 480), timescale: 48_000),
                frames: 480
            )
            writer.append(sampleBuffer)
        }

        let completion = try await writer.finish()

        XCTAssertTrue(completion.wroteMedia)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testAudioSampleFileWriterUsesFirstSampleFormat() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("audio.m4a")
        let writer = try AudioSampleFileWriter(url: url)

        for packet in 0..<12 {
            let sampleBuffer = try makeSilentAudioSampleBuffer(
                presentationTime: CMTime(value: CMTimeValue(packet * 441), timescale: 44_100),
                frames: 441,
                sampleRate: 44_100
            )
            writer.append(sampleBuffer)
        }

        let completion = try await writer.finish()
        let asset = AVURLAsset(url: try XCTUnwrap(completion.url))
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let formatDescriptions = try await XCTUnwrap(audioTracks.first).load(.formatDescriptions)
        let audioDescription = try XCTUnwrap(try XCTUnwrap(formatDescriptions.first).audioStreamBasicDescription)

        XCTAssertTrue(completion.wroteMedia)
        XCTAssertEqual(audioDescription.mSampleRate, 44_100, accuracy: 1)
    }

    func testAudioSampleFileWriterSurvivesMicrophoneTimestampReset() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("audio.m4a")
        let writer = try AudioSampleFileWriter(url: url)

        for packet in 0..<12 {
            writer.append(try makeSilentAudioSampleBuffer(
                presentationTime: CMTime(value: CMTimeValue(packet * 480), timescale: 48_000),
                frames: 480
            ))
        }
        for packet in 0..<12 {
            writer.append(try makeSilentAudioSampleBuffer(
                presentationTime: CMTime(value: CMTimeValue(packet * 480), timescale: 48_000),
                frames: 480
            ))
        }

        let completion = try await writer.finish()
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)

        XCTAssertTrue(completion.wroteMedia)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertGreaterThan(duration.seconds, 0.2)
    }

    func testMergerExportsWithTransparentCameraIntermediate() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.removesCameraBackgroundAfterRecording = true
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        let transparentCameraURL = take.scratchDirectory.appendingPathComponent("camera-background-removed.mov")
        try writeTestMovie(
            url: transparentCameraURL,
            codec: .proRes4444,
            color: (blue: 0, green: 0, red: 255, alpha: 96)
        )
        let processedTake = RecordingTake(
            scratchDirectory: take.scratchDirectory,
            screenURL: take.screenURL,
            cameraURL: transparentCameraURL,
            audioURL: take.audioURL,
            systemAudioURL: take.systemAudioURL,
            transcriptURL: take.transcriptURL,
            finalVideoURL: take.finalVideoURL,
            outputVideoFormat: take.outputVideoFormat,
            titleSlug: take.titleSlug
        )

        let outputURL = try await Merger.exportFinalVideo(take: processedTake, settings: settings)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
    }

    func testMergerSkipsUnreadableCameraFileAndExportsScreenVideo() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        XCTAssertTrue(FileManager.default.createFile(atPath: take.cameraURL.path, contents: Data()))

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))

        let asset = AVURLAsset(url: outputURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(videoTracks.count, 1)
    }

    func testMergerExportsRemoteCameraWithSubframePositiveTimelineOffset() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )
        try writeRemoteCameraManifest(
            for: take.cameraURL,
            hostTimelineStartTime: 1_000_000_000,
            estimatedHostStartTime: 1_219_230_583
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
    }

    func testMergerIgnoresHiddenCameraFileWhenExportingScreenOnly() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.hiddenSources = [.camera]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            frameCount: 3
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))

        let asset = AVURLAsset(url: outputURL)
        let duration = try await asset.load(.duration)
        XCTAssertGreaterThan(duration.seconds, 0.35)
    }

    func testMergerCanRevealInitiallyHiddenScreenAfterSceneSwitch() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.hiddenSources = [.screen]
        settings.sceneLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)
        settings.canvasBackgroundStyle = .black
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        var stackedSettings = settings
        stackedSettings.hiddenSources = []
        stackedSettings.sceneLayout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)

        let outputURL = try await Merger.exportFinalVideo(
            take: take,
            settings: settings,
            sceneEvents: [
                RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings)),
                RecordingSceneEvent(time: 0.2, scene: RecordingScene(settings: stackedSettings))
            ]
        )

        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(x: 0.5, y: 0.1),
                CGPoint(x: 0.5, y: 0.2),
                CGPoint(x: 0.5, y: 0.3),
                CGPoint(x: 0.5, y: 0.8)
            ],
            at: CMTime(seconds: 0.3, preferredTimescale: 600)
        )
        XCTAssertTrue(
            sampledColors.contains { color in
                color.blue > 140 && color.blue > color.red * 2 && color.blue > color.green * 2
            },
            "Expected the initially hidden screen track to render after switching to stacked layout."
        )
    }

    func testMergerCrossfadesSourceVisibilityDuringSceneSwitch() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.hiddenSources = [.camera]
        settings.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        settings.framesPerSecond = 60
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        var cameraSettings = settings
        cameraSettings.hiddenSources = [.screen]
        cameraSettings.sceneLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)

        let outputURL = try await Merger.exportFinalVideo(
            take: take,
            settings: settings,
            sceneEvents: [
                RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings)),
                RecordingSceneEvent(
                    time: 0.2,
                    scene: RecordingScene(settings: cameraSettings),
                    transition: RecordingSceneTransition(duration: 0.4, curve: .linear)
                )
            ]
        )

        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [CGPoint(x: 0.5, y: 0.5)],
            at: CMTime(seconds: 0.4, preferredTimescale: 600)
        )
        let color = sampledColors[0]
        XCTAssertGreaterThan(color.red, 60, "Expected camera contribution in mid-transition color: \(color)")
        XCTAssertGreaterThan(color.blue, 80, "Expected screen contribution in mid-transition color: \(color)")
        XCTAssertLessThan(color.red, 210, "Expected camera not to fully replace screen mid-transition: \(color)")
        XCTAssertLessThan(color.blue, 210, "Expected screen not to fully replace camera mid-transition: \(color)")
    }

    func testMergerRendersScreenTop50AfterWebcamFullscreenSceneSwitch() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.hiddenSources = [.screen]
        settings.sceneLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        var splitSettings = settings
        splitSettings.hiddenSources = []
        splitSettings.sceneLayout = SceneLayout.presetLayout(.screenTop50, for: .vertical)

        let outputURL = try await Merger.exportFinalVideo(
            take: take,
            settings: settings,
            sceneEvents: [
                RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings)),
                RecordingSceneEvent(time: 0.2, scene: RecordingScene(settings: splitSettings))
            ]
        )

        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(x: 0.5, y: 0.25),
                CGPoint(x: 0.5, y: 0.75)
            ],
            at: CMTime(seconds: 0.3, preferredTimescale: 600)
        )
        let bottomScreen = sampledColors[0]
        let topCamera = sampledColors[1]

        XCTAssertGreaterThan(bottomScreen.blue, 140)
        XCTAssertGreaterThan(topCamera.red, 140)
    }

    func testMergerPreservesCanvasPaddingAndBackgroundInFinalExport() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]
        settings.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        settings.canvasPadding = 0.12
        settings.screenContentMode = .fit
        settings.canvasBackgroundStyle = .ocean
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(x: 0.02, y: 0.5),
                CGPoint(x: 0.5, y: 0.5)
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )
        let paddedEdge = sampledColors[0]
        let screenCenter = sampledColors[1]
        XCTAssertGreaterThan(paddedEdge.green + paddedEdge.blue, 40)
        XCTAssertLessThan(paddedEdge.red, 80)
        XCTAssertGreaterThan(screenCenter.red, 140)
    }

    func testMergerFillsPaddedStackedCameraSlotToRightEdge() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.sceneLayout = SceneLayout.presetLayout(.screenTop50, for: .vertical)
        settings.canvasPadding = 0.08
        settings.canvasBackgroundStyle = .ocean
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let dimensions = settings.outputResolution.dimensions(for: settings.layout)
        let renderSize = CGSize(width: dimensions.width, height: dimensions.height)
        let cameraRect = SceneLayoutProjection.projectedFrame(
            for: .camera,
            in: CGRect(origin: .zero, size: renderSize),
            sceneLayout: settings.sceneLayout,
            enabledSources: settings.enabledSources,
            canvasPadding: settings.canvasPadding,
            origin: .upperLeft,
            fillsCanvasWhenOnlyVideoSource: true
        )
        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(
                    x: cameraRect.midX / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                ),
                CGPoint(
                    x: (cameraRect.minX + 6) / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                ),
                CGPoint(
                    x: (cameraRect.maxX - 24) / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                ),
                CGPoint(
                    x: min(0.99, (cameraRect.maxX + 12) / renderSize.width),
                    y: cameraRect.midY / renderSize.height
                )
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )
        let insideRightEdge = sampledColors[2]
        let outsidePadding = sampledColors[3]
        XCTAssertGreaterThan(insideRightEdge.red, 140, "insideRightEdge=\(insideRightEdge)")
        XCTAssertLessThan(insideRightEdge.green + insideRightEdge.blue, 120, "insideRightEdge=\(insideRightEdge)")
        XCTAssertLessThan(outsidePadding.red, 120)
        XCTAssertGreaterThan(outsidePadding.green + outsidePadding.blue, 40)
    }

    func testMergerCameraCropSamplesSelectedSourceAreaInPaddedStackedSlot() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.sceneLayout = SceneLayout.presetLayout(.screenTop50, for: .vertical)
        settings.canvasPadding = 0.02
        settings.canvasBackgroundStyle = .silver
        settings.cameraCropAmount = CGPoint(x: 0.2904946280883587, y: 0.2904946280883587)
        settings.cameraCropPosition = CGPoint(x: -0.0035897796860702453, y: 0.4854035047305225)
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeCoordinateGradientMovie(
            url: take.cameraURL,
            width: 160,
            height: 90
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let dimensions = settings.outputResolution.dimensions(for: settings.layout)
        let renderSize = CGSize(width: dimensions.width, height: dimensions.height)
        let cameraRect = SceneLayoutProjection.projectedFrame(
            for: .camera,
            in: CGRect(origin: .zero, size: renderSize),
            sceneLayout: settings.sceneLayout,
            enabledSources: settings.enabledSources,
            canvasPadding: settings.canvasPadding,
            origin: .upperLeft,
            fillsCanvasWhenOnlyVideoSource: true
        )
        let sampledColor = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(
                    x: cameraRect.midX / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                )
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )[0]
        let expectedCrop = SourceCropGeometry.cropRectangle(
            source: CGRect(x: 0, y: 0, width: 160, height: 90),
            target: cameraRect,
            sourceCropAmount: settings.cameraCropAmount,
            // Export compensates for the previews' y-up crop space by negating
            // crop-Y (see Merger.exportCropCompensated), so the sampled region
            // mirrors vertically relative to the raw crop position.
            sourceCropPosition: CGPoint(x: settings.cameraCropPosition.x, y: -settings.cameraCropPosition.y)
        )
        let expectedColor = try await samplePixelColors(
            in: take.cameraURL,
            normalizedPoints: [
                CGPoint(
                    x: expectedCrop.midX / 160,
                    y: expectedCrop.midY / 90
                )
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )[0]

        XCTAssertEqual(sampledColor.red, expectedColor.red, accuracy: 24)
        XCTAssertEqual(sampledColor.green, expectedColor.green, accuracy: 18)
    }

    func testMergerKeepsPaddedSourceCornersSquareInFinalExport() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]
        settings.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        settings.canvasPadding = 0.12
        settings.screenContentMode = .fit
        settings.canvasBackgroundStyle = .ocean
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let dimensions = settings.outputResolution.dimensions(for: settings.layout)
        let geometry = SceneRenderGeometry(
            canvas: CGRect(
                origin: .zero,
                size: CGSize(width: dimensions.width, height: dimensions.height)
            ),
            scene: RecordingScene(settings: settings),
            origin: .upperLeft
        )
        let sourceRect = geometry.sourceFrame(for: .screen, sourceAspectRatio: 1)
        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(
                    x: (sourceRect.minX + 20) / CGFloat(dimensions.width),
                    y: (sourceRect.minY + 20) / CGFloat(dimensions.height)
                ),
                CGPoint(x: 0.5, y: 0.5)
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )

        let squareCorner = sampledColors[0]
        let screenCenter = sampledColors[1]
        XCTAssertGreaterThan(squareCorner.red, 140)
        XCTAssertLessThan(squareCorner.green + squareCorner.blue, 120)
        XCTAssertGreaterThan(screenCenter.red, 140)
    }

    func testMergerRendersScreenShadowIndependentlyFromPadding() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]
        settings.canvasPadding = 0.12
        settings.canvasBackgroundStyle = .studioPaperWhite
        settings.screenShadowEnabled = true
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 0, alpha: 255)
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        var settingsWithoutShadow = settings
        settingsWithoutShadow.screenShadowEnabled = false
        let outputWithoutShadowURL = try await Merger.exportFinalVideo(
            take: take,
            settings: settingsWithoutShadow
        )
        let dimensions = settings.outputResolution.dimensions(for: settings.layout)
        let renderSize = CGSize(width: dimensions.width, height: dimensions.height)
        let geometry = SceneRenderGeometry(
            canvas: CGRect(origin: .zero, size: renderSize),
            scene: RecordingScene(settings: settings),
            origin: .upperLeft
        )
        let sourceRect = geometry.visibleSourceRect(for: .screen, sourceAspectRatio: 1)
        let shadowPoints = [
            CGPoint(x: sourceRect.midX, y: sourceRect.maxY + 8),
            CGPoint(x: sourceRect.maxX + 8, y: sourceRect.midY),
            CGPoint(x: sourceRect.midX, y: sourceRect.minY - 8),
            CGPoint(x: sourceRect.minX - 8, y: sourceRect.midY)
        ]
        .map { point in
            CGPoint(
                x: point.x / renderSize.width,
                y: point.y / renderSize.height
            )
        }
        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: shadowPoints,
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )
        let sampledColorsWithoutShadow = try await samplePixelColors(
            in: outputWithoutShadowURL,
            normalizedPoints: shadowPoints,
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )

        let shadowDarkensBackground = zip(sampledColors, sampledColorsWithoutShadow).contains {
            shadowEdge,
            clearBackground in
            shadowEdge.red < clearBackground.red
                && shadowEdge.green < clearBackground.green
                && shadowEdge.blue < clearBackground.blue
        }
        XCTAssertTrue(shadowDarkensBackground)
    }

    func testMergerRendersCameraShadowOverScreenInFinalExport() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720
        settings.layout = .vertical
        settings.cameraShadowEnabled = true
        var layout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        layout.cameraFrame = CGRect(x: 0.35, y: 0.35, width: 0.4, height: 0.225)
        layout.layerOrder = [.screen, .camera]
        settings.sceneLayout = layout

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 255, red: 255, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let renderSize = CGSize(width: 720, height: 1280)
        let cameraRect = SceneRenderGeometry(
            canvas: CGRect(origin: .zero, size: renderSize),
            scene: RecordingScene(settings: settings),
            origin: .upperLeft
        ).targetRect(for: .camera)
        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(
                    x: (cameraRect.maxX + 8) / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                ),
                CGPoint(
                    x: cameraRect.midX / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                )
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )
        let shadowEdgeColor = sampledColors[0]
        let cameraCenterColor = sampledColors[1]

        XCTAssertLessThan(shadowEdgeColor.red, 245)
        XCTAssertLessThan(shadowEdgeColor.green, 245)
        XCTAssertLessThan(shadowEdgeColor.blue, 245)
        XCTAssertGreaterThan(cameraCenterColor.red, 180)
        XCTAssertLessThan(cameraCenterColor.green, 80)
        XCTAssertLessThan(cameraCenterColor.blue, 80)
    }

    func testMergerSuppressesCameraShadowBehindScreenInFinalExport() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720
        settings.layout = .vertical
        settings.cameraShadowEnabled = true
        var layout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        layout.cameraFrame = CGRect(x: 0.35, y: 0.35, width: 0.4, height: 0.225)
        layout.layerOrder = [.camera, .screen]
        settings.sceneLayout = layout

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 255, red: 255, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let renderSize = CGSize(width: 720, height: 1280)
        let cameraRect = SceneRenderGeometry(
            canvas: CGRect(origin: .zero, size: renderSize),
            scene: RecordingScene(settings: settings),
            origin: .upperLeft
        ).targetRect(for: .camera)
        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(
                    x: (cameraRect.maxX + 8) / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                ),
                CGPoint(
                    x: cameraRect.midX / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                )
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )

        for color in sampledColors {
            XCTAssertGreaterThan(color.red, 245)
            XCTAssertGreaterThan(color.green, 245)
            XCTAssertGreaterThan(color.blue, 245)
        }
    }

    func testMergerSuppressesCameraShadowWhenCameraVideoIsMissing() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720
        settings.layout = .vertical
        settings.cameraShadowEnabled = true
        var layout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        layout.cameraFrame = CGRect(x: 0.35, y: 0.35, width: 0.4, height: 0.225)
        layout.layerOrder = [.screen, .camera]
        settings.sceneLayout = layout

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 255, red: 255, alpha: 255)
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let renderSize = CGSize(width: 720, height: 1280)
        let cameraRect = SceneRenderGeometry(
            canvas: CGRect(origin: .zero, size: renderSize),
            scene: RecordingScene(settings: settings),
            origin: .upperLeft
        ).targetRect(for: .camera)
        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(
                    x: (cameraRect.maxX + 8) / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                )
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )

        let shadowEdgeColor = sampledColors[0]
        XCTAssertGreaterThan(shadowEdgeColor.red, 245)
        XCTAssertGreaterThan(shadowEdgeColor.green, 245)
        XCTAssertGreaterThan(shadowEdgeColor.blue, 245)
    }

    func testMergerSuppressesCameraShadowBeforeDelayedCameraStarts() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720
        settings.layout = .vertical
        settings.cameraShadowEnabled = true
        var layout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        layout.cameraFrame = CGRect(x: 0.35, y: 0.35, width: 0.4, height: 0.225)
        layout.layerOrder = [.screen, .camera]
        settings.sceneLayout = layout

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 255, red: 255, alpha: 255)
        )
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )
        try writeRemoteCameraManifest(
            for: take.cameraURL,
            hostTimelineStartTime: 1_000_000_000,
            estimatedHostStartTime: 1_200_000_000
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let renderSize = CGSize(width: 720, height: 1280)
        let cameraRect = SceneRenderGeometry(
            canvas: CGRect(origin: .zero, size: renderSize),
            scene: RecordingScene(settings: settings),
            origin: .upperLeft
        ).targetRect(for: .camera)
        let sampledColors = try await samplePixelColors(
            in: outputURL,
            normalizedPoints: [
                CGPoint(
                    x: (cameraRect.maxX + 8) / renderSize.width,
                    y: cameraRect.midY / renderSize.height
                )
            ],
            at: CMTime(seconds: 0.1, preferredTimescale: 600)
        )

        let shadowEdgeColor = sampledColors[0]
        XCTAssertGreaterThan(shadowEdgeColor.red, 245)
        XCTAssertGreaterThan(shadowEdgeColor.green, 245)
        XCTAssertGreaterThan(shadowEdgeColor.blue, 245)
    }

    func testMergerExportsCameraOnlyRemoteCameraWithoutTimelineGap() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.camera]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )
        try writeRemoteCameraManifest(
            for: take.cameraURL,
            hostTimelineStartTime: 1_000_000_000,
            estimatedHostStartTime: 1_200_000_000
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
    }

    func testMergerTrimsCameraOnlyRemotePrerollBeforeTimelineStart() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.camera]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )
        try writeRemoteCameraManifest(
            for: take.cameraURL,
            hostTimelineStartTime: 1_300_000_000,
            estimatedHostStartTime: 1_100_000_000
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let asset = AVURLAsset(url: outputURL)
        let duration = try await asset.load(.duration)

        XCTAssertEqual(duration.seconds, 0.2, accuracy: 0.08)
    }

    func testMergerExportsWithTimelineBackgroundChanges() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720
        settings.canvasBackgroundStyle = .black

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )

        var changedSettings = settings
        changedSettings.canvasBackgroundStyle = .aurora
        let outputURL = try await Merger.exportFinalVideo(
            take: take,
            settings: settings,
            sceneEvents: [
                RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings)),
                RecordingSceneEvent(time: 0.2, scene: RecordingScene(settings: changedSettings))
            ]
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
    }

    func testMergerMutesRemoteCameraEmbeddedAudio() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.camera]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            includeAudio: true
        )

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let asset = AVURLAsset(url: outputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        XCTAssertEqual(audioTracks.count, 0)
    }

    func testMergerKeepsMicrophoneAudioWithRemoteCameraEmbeddedAudio() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.camera, .microphone]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)

        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            includeAudio: true
        )
        try writeSilentAudioFile(url: take.audioURL)

        let outputURL = try await Merger.exportFinalVideo(take: take, settings: settings)
        let asset = AVURLAsset(url: outputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        XCTAssertEqual(audioTracks.count, 1)
    }

    func testMergerLoopsOptionalBackgroundMusicAcrossExport() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(
            at: take.scratchDirectory,
            withIntermediateDirectories: true
        )
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255),
            frameCount: 45
        )
        let musicURL = take.scratchDirectory.appendingPathComponent("music.m4a")
        try writeSilentAudioFile(url: musicURL)

        let outputURL = try await Merger.exportFinalVideo(FinalVideoExportRequest(
            take: take,
            settings: settings,
            sceneEvents: [],
            backgroundMusic: ExportBackgroundMusic(url: musicURL, volume: 0.18),
            destinationURL: nil,
            progressHandler: nil
        ))
        let asset = AVURLAsset(url: outputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let audioDuration = try await XCTUnwrap(audioTracks.first).load(.timeRange).duration

        XCTAssertEqual(audioTracks.count, 1)
        XCTAssertEqual(audioDuration.seconds, 1.5, accuracy: 0.08)
    }

    func testMergerFailsWhenMicrophoneIsEnabledButAudioSidecarIsMissing() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.camera, .microphone]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try FileManager.default.createDirectory(at: take.scratchDirectory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            includeAudio: true
        )

        do {
            _ = try await Merger.exportFinalVideo(take: take, settings: settings)
            XCTFail("Expected export to fail when microphone audio is required but missing")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Microphone audio"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.finalVideoURL.path))
    }

    func testCameraBackgroundPostProcessorWritesTransparentIntermediate() async throws {
        let directory = temporaryDirectory()
        let inputURL = directory.appendingPathComponent("camera.mov")
        let outputURL = directory.appendingPathComponent("camera-background-removed.mov")

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try writeTestMovie(
            url: inputURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )

        let processedURL = try await CameraBackgroundPostProcessor.removeBackground(
            from: inputURL,
            to: outputURL
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: processedURL.path))

        let asset = AVURLAsset(url: processedURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
    }

    @MainActor
    func testTakeFinalizerKeepsRecoveryFilesWhenNoVideoFramesWereCaptured() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera]

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let finalizer = TakeFinalizer()

        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(completions: [
                .screen: .empty(take.screenURL),
                .camera: .empty(take.cameraURL)
            ])
        )

        guard case .recoveryFiles(let recoveryTake, let reason) = outcome else {
            return XCTFail("Expected recovery files outcome")
        }
        XCTAssertEqual(reason, "No video frames captured")
        XCTAssertEqual(recoveryTake.scratchDirectory, take.scratchDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.scratchDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.projectURL.path))
        XCTAssertEqual(store.loadProjectHistory(settings: settings).entries.first?.projectPath, take.projectURL.path)
        XCTAssertTrue(outcome.userMessage.contains("No video frames captured"))
    }

    @MainActor
    func testTakeFinalizerPreparesEditableProjectInsteadOfDefaultExport() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true
        settings.enabledSources = [.screen]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720
        settings.microphoneGain = 0.35
        settings.systemAudioGain = 1.65

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )

        let finalizer = TakeFinalizer()
        var changedSettings = settings
        changedSettings.sceneLayout.cameraFrame = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3)
        let sceneEvents = [
            RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings)),
            RecordingSceneEvent(time: 1.25, scene: RecordingScene(settings: changedSettings), transition: .sceneSwitch)
        ]
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(completions: [
                .screen: .wrote(take.screenURL)
            ]),
            sceneEvents: sceneEvents
        )

        guard case .projectReady(let projectTake) = outcome else {
            return XCTFail("Expected editable project outcome")
        }

        XCTAssertEqual(projectTake.scratchDirectory, take.scratchDirectory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.finalVideoURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.scratchDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.screenURL.path))

        let data = try Data(contentsOf: take.sourceManifestURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(SourceTakeManifest.self, from: data)
        XCTAssertNil(manifest.finalVideoPath)
        let project = try decoder.decode(RecordingProject.self, from: Data(contentsOf: take.projectURL))
        XCTAssertNil(project.finalVideoPath)
        XCTAssertEqual(project.settings.microphoneGain, 0.35)
        XCTAssertEqual(project.settings.systemAudioGain, 1.65)
        XCTAssertEqual(project.sceneEvents.count, 2)
        XCTAssertEqual(project.sceneEvents[1].time, 1.25)
        XCTAssertTrue(project.sources.contains { $0.role == "screen" && $0.exists })
        var changedBaseSettings = settings
        changedBaseSettings.microphoneGain = 2.0
        changedBaseSettings.systemAudioGain = 0
        let restoredSettings = store.recordingSettings(
            from: project,
            baseSettings: changedBaseSettings,
            outputFormat: settings.outputVideoFormat
        )
        XCTAssertEqual(restoredSettings.microphoneGain, 0.35)
        XCTAssertEqual(restoredSettings.systemAudioGain, 1.65)
        let history = store.loadProjectHistory(settings: settings)
        XCTAssertEqual(history.entries.first?.projectPath, take.projectURL.path)
        XCTAssertTrue(outcome.userMessage.contains("Project ready:"))
    }

    @MainActor
    func testTakeFinalizerPreparesEditableProjectWhenMicrophoneAudioIsMissing() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.camera, .microphone]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            includeAudio: true
        )

        let finalizer = TakeFinalizer()
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(completions: [
                .camera: .wrote(take.cameraURL),
                .microphone: .empty(take.audioURL)
            ])
        )

        guard case .projectReadyWithWarning(let projectTake, let warning) = outcome else {
            return XCTFail("Expected editable project with warning when microphone audio is missing")
        }
        XCTAssertEqual(projectTake.scratchDirectory, take.scratchDirectory)
        XCTAssertTrue(warning.contains("Microphone audio"))
        XCTAssertTrue(outcome.projectOutput()?.userMessage.contains("Project ready:") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.scratchDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.projectURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.finalVideoURL.path))

        let project = try store.loadRecordingProject(at: take.projectURL)
        XCTAssertFalse(project.settings.enabledSources.contains("Microphone"))
        let restoredSettings = store.recordingSettings(
            from: project,
            baseSettings: settings,
            outputFormat: settings.outputVideoFormat
        )
        XCTAssertFalse(restoredSettings.enabledSources.contains(.microphone))
    }

    @MainActor
    func testTakeFinalizerSavesVideoWhenMicrophoneStopFailed() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = false
        settings.enabledSources = [.camera, .microphone]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            includeAudio: true
        )

        let finalizer = TakeFinalizer()
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(
                completions: [
                    .camera: .wrote(take.cameraURL)
                ],
                stopFailures: [
                    .microphone: RecorderError.microphoneUnavailable.localizedDescription
                ]
            )
        )

        guard case .saved(let outputURL, _) = outcome else {
            return XCTFail("Expected saved video when microphone stop already failed")
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
        let asset = AVURLAsset(url: outputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 0)
    }

    @MainActor
    func testTakeFinalizerKeepsRecoveryFilesWhenVisibleIPhoneCameraMediaIsMissing() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera, .microphone]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )

        let finalizer = TakeFinalizer()
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(
                completions: [
                    .screen: .wrote(take.screenURL),
                    .camera: .empty(take.cameraURL)
                ],
                stopFailures: [
                    .microphone: RecorderError.microphoneUnavailable.localizedDescription
                ]
            )
        )

        guard case .recoveryFiles(let recoveryTake, let reason) = outcome else {
            return XCTFail("Expected recovery files when visible iPhone camera media is missing")
        }

        XCTAssertEqual(recoveryTake.scratchDirectory, take.scratchDirectory)
        XCTAssertTrue(reason.contains("iPhone camera video"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.scratchDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.finalVideoURL.path))
    }

    @MainActor
    func testTakeFinalizerExportsScreenOnlyWhenHiddenIPhoneCameraMediaIsMissing() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = false
        settings.enabledSources = [.screen, .camera]
        settings.hiddenSources = [.camera]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )

        let finalizer = TakeFinalizer()
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(
                completions: [
                    .screen: .wrote(take.screenURL),
                    .camera: .empty(take.cameraURL)
                ],
                stopFailures: [:]
            )
        )

        guard case .saved(let outputURL, _) = outcome else {
            return XCTFail("Expected screen-only export to ignore hidden iPhone camera media")
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
    }

    @MainActor
    func testTakeFinalizerMergesAudioForTransparentCameraOnlyExport() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = false
        settings.enabledSources = [.camera, .systemAudio]
        settings.removesCameraBackgroundAfterRecording = true
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255)
        )
        try writeSilentAudioFile(url: take.systemAudioURL)

        let finalizer = TakeFinalizer()
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(completions: [
                .camera: .wrote(take.cameraURL),
                .systemAudio: .wrote(take.systemAudioURL)
            ])
        )

        guard case .saved(let outputURL, _) = outcome else {
            return XCTFail("Expected saved outcome")
        }

        XCTAssertFalse(outputURL.lastPathComponent.contains("transparent-webcam"))
        let asset = AVURLAsset(url: outputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 1)
    }

    @MainActor
    func testTakeFinalizerKeepsWrittenSystemAudioDespiteStopWarning() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = false
        settings.enabledSources = [.screen, .systemAudio]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )
        try writeSilentAudioFile(url: take.systemAudioURL)

        let finalizer = TakeFinalizer()
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(
                completions: [
                    .screen: .wrote(take.screenURL),
                    .systemAudio: .wrote(take.systemAudioURL)
                ],
                stopFailures: [
                    .systemAudio: RecorderError.captureStreamStopped("display went away").localizedDescription
                ]
            )
        )

        guard case .saved(let outputURL, _) = outcome else {
            return XCTFail("Expected saved outcome")
        }

        let asset = AVURLAsset(url: outputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 1)
    }

    @MainActor
    func testTakeFinalizerSavesVideoWhenSystemAudioHasNoSamples() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = false
        settings.enabledSources = [.screen, .systemAudio]
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.screenURL,
            codec: .h264,
            color: (blue: 255, green: 0, red: 0, alpha: 255)
        )

        let finalizer = TakeFinalizer()
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(completions: [
                .screen: .wrote(take.screenURL),
                .systemAudio: .empty(take.systemAudioURL)
            ])
        )

        guard case .saved(let outputURL, _) = outcome else {
            return XCTFail("Expected saved outcome")
        }

        let asset = AVURLAsset(url: outputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 0)
    }

    @MainActor
    func testTakeFinalizerMutesRemoteCameraEmbeddedAudio() async throws {
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = false
        settings.enabledSources = [.camera]
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        settings.framesPerSecond = 30
        settings.outputResolution = .p720

        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try writeTestMovie(
            url: take.cameraURL,
            codec: .h264,
            color: (blue: 0, green: 0, red: 255, alpha: 255),
            includeAudio: true
        )

        let finalizer = TakeFinalizer()
        let outcome = await finalizer.finalize(
            take: take,
            settings: settings,
            captureSummary: CaptureSourceRunSummary(completions: [
                .camera: .wrote(take.cameraURL)
            ])
        )

        guard case .saved(let outputURL, _) = outcome else {
            return XCTFail("Expected saved outcome")
        }

        let asset = AVURLAsset(url: outputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 0)
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BlitzRecorderTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    private func writeTestMovie(
        url: URL,
        codec: AVVideoCodecType,
        color: (blue: UInt8, green: UInt8, red: UInt8, alpha: UInt8),
        includeAudio: Bool = false,
        frameCount: Int = 12,
        firstPresentationTime: CMTime = .zero
    ) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: 64,
                AVVideoHeightKey: 64
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        let audioInput: AVAssetWriterInput?
        if includeAudio {
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 64_000
                ]
            )
            XCTAssertTrue(writer.canAdd(input))
            writer.add(input)
            audioInput = input
        } else {
            audioInput = nil
        }
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else {
            throw RecorderError.writerNotReady
        }
        for frame in 0..<frameCount {
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
            guard let pixelBuffer else {
                throw RecorderError.writerNotReady
            }
            fill(pixelBuffer, color: color)
            while !input.isReadyForMoreMediaData {
                usleep(1_000)
            }
            let presentationTime = CMTimeAdd(
                firstPresentationTime,
                CMTime(value: CMTimeValue(frame), timescale: 30)
            )
            XCTAssertTrue(adaptor.append(pixelBuffer, withPresentationTime: presentationTime))
        }

        if let audioInput {
            let sampleBuffer = try makeSilentAudioSampleBuffer(
                presentationTime: .zero,
                frames: 24_000
            )
            while !audioInput.isReadyForMoreMediaData {
                usleep(1_000)
            }
            XCTAssertTrue(audioInput.append(sampleBuffer))
            audioInput.markAsFinished()
        }
        input.markAsFinished()
        let expectation = expectation(description: "movie writer finished")
        writer.finishWriting {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)
        if let error = writer.error {
            throw error
        }
    }

    private func writeCoordinateGradientMovie(
        url: URL,
        width: Int,
        height: Int,
        frameCount: Int = 12
    ) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else {
            throw RecorderError.writerNotReady
        }
        for frame in 0..<frameCount {
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
            guard let pixelBuffer else {
                throw RecorderError.writerNotReady
            }
            fillCoordinateGradient(pixelBuffer)
            while !input.isReadyForMoreMediaData {
                usleep(1_000)
            }
            XCTAssertTrue(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }

        input.markAsFinished()
        let expectation = expectation(description: "gradient movie writer finished")
        writer.finishWriting {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)
        if let error = writer.error {
            throw error
        }
    }

    private func samplePixelColors(
        in url: URL,
        normalizedPoints: [CGPoint],
        at time: CMTime
    ) async throws -> [(red: Int, green: Int, blue: Int, alpha: Int)] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)

        let image = try await generator.image(at: time).image
        return try samplePixelColors(in: image, normalizedPoints: normalizedPoints)
    }

    private func samplePixelColors(
        in image: CGImage,
        normalizedPoints: [CGPoint]
    ) throws -> [(red: Int, green: Int, blue: Int, alpha: Int)] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw RecorderError.exportUnavailable
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        return normalizedPoints.map { point in
            let x = min(width - 1, max(0, Int((point.x * CGFloat(width)).rounded(.down))))
            let y = min(height - 1, max(0, Int((point.y * CGFloat(height)).rounded(.down))))
            let index = (y * width + x) * 4
            return (
                red: Int(pixels[index]),
                green: Int(pixels[index + 1]),
                blue: Int(pixels[index + 2]),
                alpha: Int(pixels[index + 3])
            )
        }
    }

    private func samplePixelColor(
        in pixelBuffer: CVPixelBuffer,
        x: Int,
        y: Int
    ) -> (red: Int, green: Int, blue: Int, alpha: Int) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return (0, 0, 0, 0)
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let clampedX = min(width - 1, max(0, x))
        let clampedY = min(height - 1, max(0, y))
        let index = clampedY * bytesPerRow + clampedX * 4
        let bytes = baseAddress.assumingMemoryBound(to: UInt8.self)
        return (
            red: Int(bytes[index + 2]),
            green: Int(bytes[index + 1]),
            blue: Int(bytes[index]),
            alpha: Int(bytes[index + 3])
        )
    }

    private func fill(
        _ pixelBuffer: CVPixelBuffer,
        color: (blue: UInt8, green: UInt8, red: UInt8, alpha: UInt8)
    ) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        for y in 0..<height {
            let row = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let index = x * 4
                row[index] = color.blue
                row[index + 1] = color.green
                row[index + 2] = color.red
                row[index + 3] = color.alpha
            }
        }
    }

    private func fillCoordinateGradient(_ pixelBuffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                buffer[offset] = 0
                buffer[offset + 1] = UInt8((CGFloat(y) / CGFloat(max(1, height - 1)) * 255).rounded())
                buffer[offset + 2] = UInt8((CGFloat(x) / CGFloat(max(1, width - 1)) * 255).rounded())
                buffer[offset + 3] = 255
            }
        }
    }

    private func makeVideoSampleBuffer(presentationTime: CMTime) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        let pixelBufferStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_32BGRA,
            [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ] as CFDictionary,
            &pixelBuffer
        )
        guard pixelBufferStatus == kCVReturnSuccess, let pixelBuffer else {
            throw RecorderError.writerNotReady
        }

        fill(pixelBuffer, color: (blue: 255, green: 0, red: 0, alpha: 255))

        var formatDescription: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let formatDescription else {
            throw RecorderError.writerNotReady
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            throw RecorderError.writerNotReady
        }
        return sampleBuffer
    }

    private func makeSilentAudioSampleBuffer(
        presentationTime: CMTime,
        frames: CMItemCount,
        sampleRate: Double = 48_000
    ) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        let formatStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &description,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let formatDescription else {
            throw RecorderError.writerNotReady
        }

        let byteCount = Int(frames) * Int(description.mBytesPerFrame)
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == noErr, let blockBuffer else {
            throw RecorderError.writerNotReady
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: frames,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            throw RecorderError.writerNotReady
        }
        return sampleBuffer
    }

    private func writeSilentAudioFile(url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 64_000
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let sampleBuffer = try makeSilentAudioSampleBuffer(
            presentationTime: .zero,
            frames: 24_000
        )
        while !input.isReadyForMoreMediaData {
            usleep(1_000)
        }
        XCTAssertTrue(input.append(sampleBuffer))
        input.markAsFinished()

        let expectation = expectation(description: "audio writer finished")
        writer.finishWriting {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)
        if let error = writer.error {
            throw error
        }
    }

    private func writeRemoteCameraManifest(
        for cameraURL: URL,
        hostTimelineStartTime: UInt64,
        estimatedHostStartTime: UInt64
    ) throws {
        let manifest = RemoteCameraTransferManifest(
            takeID: UUID(),
            recordingID: UUID(),
            fileName: cameraURL.lastPathComponent,
            byteCount: 0,
            durationSeconds: 0.4,
            hostTimelineStartTime: hostTimelineStartTime,
            estimatedHostStartTime: estimatedHostStartTime
        )
        let encoder = JSONEncoder()
        let data = try encoder.encode(manifest)
        try data.write(
            to: cameraURL.deletingPathExtension().appendingPathExtension("remote-camera-manifest.json"),
            options: .atomic
        )
    }
}

private final class NoopScreenCaptureRecorder: ScreenCaptureRecording {
    func start(url: URL, settings: RecordingSettings, filter pickedFilter: SCContentFilter?, timelineStartTime: CMTime?) async throws {}
    func update(settings: RecordingSettings, filter pickedFilter: SCContentFilter?) async throws {}
    func pause() {}
    func resume() {}
    func stop() async throws -> MediaWriterCompletion { .empty() }
}

private final class OrderedCaptureEvents {
    private let lock = NSLock()
    private var startedSources: [CaptureSource] = []
    private var stoppedSources: [CaptureSource] = []

    var started: [CaptureSource] { lock.withLock { startedSources } }
    var stopped: [CaptureSource] { lock.withLock { stoppedSources } }

    func start(_ source: CaptureSource) {
        lock.withLock { startedSources.append(source) }
    }

    func stop(_ source: CaptureSource) {
        lock.withLock { stoppedSources.append(source) }
    }
}

private actor ConcurrentStartupProbe {
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var waitContinuations: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var timeoutTasks: [Task<Void, Never>] = []
    private var startedSources: [CaptureSource] = []

    var startedSnapshot: [CaptureSource] {
        startedSources
    }

    func waitForStart(_ source: CaptureSource) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            startedSources.append(source)
            startContinuations.append(continuation)
            let readyContinuations = waitContinuations.filter { startedSources.count >= $0.count }.map(\.continuation)
            waitContinuations.removeAll { startedSources.count >= $0.count }
            readyContinuations.forEach { $0.resume() }
        }
    }

    func waitUntilStarted(count: Int, timeout: TimeInterval) async {
        if startedSnapshot.count >= count {
            return
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if startedSources.count >= count {
                continuation.resume()
                return
            }
            waitContinuations.append((count, continuation))
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                await self?.releaseWaiter(count: count)
            }
            timeoutTasks.append(timeoutTask)
        }

    }

    func releaseAll() {
        let continuations = startContinuations
        startContinuations.removeAll()
        let tasks = timeoutTasks
        timeoutTasks.removeAll()
        tasks.forEach { $0.cancel() }
        continuations.forEach { $0.resume() }
    }

    private func releaseWaiter(count: Int) {
        guard let index = waitContinuations.firstIndex(where: { $0.count == count }) else { return }
        let continuation = waitContinuations.remove(at: index).continuation
        continuation.resume()
    }
}

private final class BlockingScreenCaptureRecorder: ScreenCaptureRecording {
    private let startup: ConcurrentStartupProbe
    private let order: OrderedCaptureEvents

    init(startup: ConcurrentStartupProbe, order: OrderedCaptureEvents) {
        self.startup = startup
        self.order = order
    }

    func start(url: URL, settings: RecordingSettings, filter pickedFilter: SCContentFilter?, timelineStartTime: CMTime?) async throws {
        await startup.waitForStart(.screen)
    }

    func update(settings: RecordingSettings, filter pickedFilter: SCContentFilter?) async throws {}
    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        order.stop(.screen)
        return .empty()
    }
}

private final class BlockingCameraCaptureRecorder: CameraCaptureRecording {
    private let startup: ConcurrentStartupProbe
    private let order: OrderedCaptureEvents

    init(startup: ConcurrentStartupProbe, order: OrderedCaptureEvents) {
        self.startup = startup
        self.order = order
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        await startup.waitForStart(.camera)
    }

    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        order.stop(.camera)
        return .empty()
    }
}

private final class BlockingMicrophoneCaptureRecorder: MicrophoneCaptureRecording {
    private let startup: ConcurrentStartupProbe
    private let order: OrderedCaptureEvents

    init(startup: ConcurrentStartupProbe, order: OrderedCaptureEvents) {
        self.startup = startup
        self.order = order
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        await startup.waitForStart(.microphone)
    }

    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        order.stop(.microphone)
        return .empty()
    }
}

private final class BlockingSystemAudioCaptureRecorder: SystemAudioCaptureRecording {
    private let startup: ConcurrentStartupProbe
    private let order: OrderedCaptureEvents

    init(startup: ConcurrentStartupProbe, order: OrderedCaptureEvents) {
        self.startup = startup
        self.order = order
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        await startup.waitForStart(.systemAudio)
    }

    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        order.stop(.systemAudio)
        return .empty()
    }
}

private final class OrderedScreenCaptureRecorder: ScreenCaptureRecording {
    private let order: OrderedCaptureEvents

    init(order: OrderedCaptureEvents) {
        self.order = order
    }

    func start(url: URL, settings: RecordingSettings, filter pickedFilter: SCContentFilter?, timelineStartTime: CMTime?) async throws {
        order.start(.screen)
    }

    func update(settings: RecordingSettings, filter pickedFilter: SCContentFilter?) async throws {}
    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        order.stop(.screen)
        return .empty()
    }
}

private final class OrderedCameraCaptureRecorder: CameraCaptureRecording {
    private let order: OrderedCaptureEvents

    init(order: OrderedCaptureEvents) {
        self.order = order
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        order.start(.camera)
    }

    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        order.stop(.camera)
        return .empty()
    }
}

private final class OrderedMicrophoneCaptureRecorder: MicrophoneCaptureRecording {
    private let order: OrderedCaptureEvents

    init(order: OrderedCaptureEvents) {
        self.order = order
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        order.start(.microphone)
    }

    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        order.stop(.microphone)
        return .empty()
    }
}

private final class OrderedSystemAudioCaptureRecorder: SystemAudioCaptureRecording {
    private let order: OrderedCaptureEvents

    init(order: OrderedCaptureEvents) {
        self.order = order
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        order.start(.systemAudio)
    }

    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        order.stop(.systemAudio)
        return .empty()
    }
}

private final class SpyScreenCaptureRecorder: ScreenCaptureRecording {
    private(set) var startCount = 0
    private(set) var updateCount = 0
    private(set) var stopCount = 0
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var updatedSettings: RecordingSettings?
    private(set) var capturedTimelineStartTime: CMTime?
    let stopCompletion: MediaWriterCompletion

    init(stopCompletion: MediaWriterCompletion) {
        self.stopCompletion = stopCompletion
    }

    func start(url: URL, settings: RecordingSettings, filter pickedFilter: SCContentFilter?, timelineStartTime: CMTime?) async throws {
        startCount += 1
        capturedTimelineStartTime = timelineStartTime
    }

    func update(settings: RecordingSettings, filter pickedFilter: SCContentFilter?) async throws {
        updateCount += 1
        updatedSettings = settings
    }

    func pause() {
        pauseCount += 1
    }

    func resume() {
        resumeCount += 1
    }

    func stop() async throws -> MediaWriterCompletion {
        stopCount += 1
        return stopCompletion
    }
}

private final class FailingCameraCaptureRecorder: CameraCaptureRecording {
    let error: Error
    private(set) var startCount = 0

    init(error: Error) {
        self.error = error
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        startCount += 1
        throw error
    }

    func pause() {}
    func resume() {}
    func stop() async throws -> MediaWriterCompletion { .empty() }
}

private final class SpyRemoteCameraCaptureRecorder: RemoteCameraCaptureRecording {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var capturedHostTimelineStartTime: UInt64?
    private(set) var capturedStartSettings: RecordingSettings?
    private(set) var capturedStopSettings: RecordingSettings?
    let completion: MediaWriterCompletion

    init(completion: MediaWriterCompletion) {
        self.completion = completion
    }

    func startRemoteCamera(take: RecordingTake, settings: RecordingSettings, hostTimelineStartTime: UInt64) async throws {
        startCount += 1
        capturedStartSettings = settings
        capturedHostTimelineStartTime = hostTimelineStartTime
    }

    func pauseRemoteCamera() {
        pauseCount += 1
    }

    func resumeRemoteCamera() {
        resumeCount += 1
    }

    func stopRemoteCamera(take: RecordingTake, settings: RecordingSettings) async throws -> MediaWriterCompletion {
        stopCount += 1
        capturedStopSettings = settings
        return completion
    }
}

private final class SpyMicrophoneCaptureRecorder: MicrophoneCaptureRecording {
    private(set) var startCount = 0
    private(set) var capturedTimelineStartTime: CMTime?
    private(set) var switchedDeviceIDs: [String] = []

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        startCount += 1
        capturedTimelineStartTime = timelineStartTime
    }

    func pause() {}
    func resume() {}
    func switchMicrophone(to deviceID: String) async throws {
        switchedDeviceIDs.append(deviceID)
    }
    func stop() async throws -> MediaWriterCompletion { .empty() }
}

private final class FailingStartMicrophoneCaptureRecorder: MicrophoneCaptureRecording {
    let error: Error
    private(set) var stopCount = 0

    init(error: Error) {
        self.error = error
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {
        throw error
    }

    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        stopCount += 1
        return .empty()
    }
}

private final class FailingStopMicrophoneCaptureRecorder: MicrophoneCaptureRecording {
    let error: Error
    private(set) var stopCount = 0

    init(error: Error) {
        self.error = error
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {}
    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        stopCount += 1
        throw error
    }
}

private final class FailingSynchronizationMicrophoneCaptureRecorder: MicrophoneCaptureRecording {
    let completion: MediaWriterCompletion
    let error: Error

    init(completion: MediaWriterCompletion, error: Error) {
        self.completion = completion
        self.error = error
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {}
    func pause() {}
    func resume() {}
    func stop() async throws -> MediaWriterCompletion { completion }
    func finalizeSynchronization() async throws { throw error }
}

private final class NoopSystemAudioCaptureRecorder: SystemAudioCaptureRecording {
    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {}
    func pause() {}
    func resume() {}
    func stop() async throws -> MediaWriterCompletion { .empty() }
}

private final class SpySystemAudioCaptureRecorder: SystemAudioCaptureRecording {
    private(set) var updateCount = 0
    private let failOnUpdateCount: Int?

    init(failOnUpdateCount: Int? = nil) {
        self.failOnUpdateCount = failOnUpdateCount
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {}
    func update(_ request: SystemAudioUpdateRequest) async throws {
        updateCount += 1
        if updateCount == failOnUpdateCount {
            throw RecorderError.screenSourceUnavailable("System audio test source")
        }
    }
    func pause() {}
    func resume() {}
    func stop() async throws -> MediaWriterCompletion { .empty() }
}

private final class CompletedStopFailureSystemAudioCaptureRecorder: SystemAudioCaptureRecording {
    let completion: MediaWriterCompletion
    let error: Error

    init(completion: MediaWriterCompletion, error: Error) {
        self.completion = completion
        self.error = error
    }

    func start(url: URL, settings: RecordingSettings, timelineStartTime: CMTime?) async throws {}
    func pause() {}
    func resume() {}

    func stop() async throws -> MediaWriterCompletion {
        throw CaptureSourceStopFailure(completion: completion, underlyingError: error)
    }
}
