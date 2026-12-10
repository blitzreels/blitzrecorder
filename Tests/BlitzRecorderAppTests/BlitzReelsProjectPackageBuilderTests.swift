import CoreMedia
import Foundation
import XCTest
@testable import BlitzRecorderApp

final class BlitzReelsProjectPackageBuilderTests: XCTestCase {
    func testCompilesMultiLayerManifestPreservingSeparateTracksCutsAndTranscript() throws {
        var settings = RecordingSettings()
        settings.layout = .vertical
        settings.outputResolution = .p1080
        settings.framesPerSecond = 30
        settings.enabledSources = [.screen, .camera, .microphone]
        settings.microphoneGain = 1.2
        settings.sceneLayout = SceneLayout(
            screenFrame: CGRect(x: 0, y: 0.5, width: 1, height: 0.5),
            cameraFrame: CGRect(x: 0, y: 0, width: 1, height: 0.5),
            layerOrder: [.screen, .camera],
            cameraMask: .rectangle
        )

        let scene = RecordingScene(settings: settings)
        let events = [RecordingSceneEvent(time: 0, scene: scene, transition: .cut)]
        let sources = [
            FinalExportSourceInput(kind: .screen, feed: "screen", duration: CMTime(seconds: 10, preferredTimescale: 600), timelineOffset: .zero),
            FinalExportSourceInput(kind: .camera, feed: "camera", duration: CMTime(seconds: 10, preferredTimescale: 600), timelineOffset: .zero),
        ]
        // Cut out a 2-second silence/retake from 3.0s to 5.0s -> 8s edited output in two kept pieces: [0..3] and [5..10]
        let cuts = [TimelineCut(start: 3.0, end: 5.0, kind: .silence, source: .automatic, isEnabled: true)]
        let plan = try FinalExportPlanning.plan(
            settings: settings,
            sceneEvents: events,
            sources: sources,
            cuts: cuts
        )

        let project = RecordingProject(
            version: 1,
            id: UUID(),
            createdAt: Date(),
            updatedAt: Date(),
            title: "Multi-layer demo",
            projectPath: "/tmp/take/project.blitzrecorder.json",
            takeDirectoryPath: "/tmp/take",
            finalVideoPath: nil,
            settings: .init(
                layout: settings.layout.rawValue,
                outputResolution: settings.outputResolution.rawValue,
                outputVideoFormat: "mp4",
                framesPerSecond: 30,
                enabledSources: ["screen", "camera", "microphone"],
                hiddenSources: [],
                microphoneGain: 1.2,
                systemAudioGain: 1.0,
                canvasBackgroundStyle: settings.canvasBackgroundStyle.rawValue,
                canvasBackgroundAnimated: false,
                canvasPadding: 0,
                screenCornerRadius: 0,
                screenShadowEnabled: false,
                screenContentMode: "fit",
                cameraContentMode: "fill",
                cameraFramePadding: 0,
                cameraShadowEnabled: false,
                cameraCornerRadius: 0.05
            ),
            sources: [],
            sceneEvents: []
        )

        let transcript = RecordingTranscript(
            version: 1,
            id: UUID(),
            mediaPath: "/tmp/take/audio.m4a",
            generatedAt: Date(),
            duration: 10,
            confidence: 0.95,
            text: "Hello BlitzReels",
            suggestedTitle: nil,
            speakers: [.init(id: "s1", name: "Virgile", context: "")],
            segments: [.init(id: UUID(), speakerID: "s1", startTime: 0.5, endTime: 2.5, text: "Hello BlitzReels", confidence: 0.95)],
            words: [
                TranscriptWord(text: "Hello", startTime: 0.5, endTime: 1.2, confidence: 0.96, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "BlitzReels", startTime: 1.3, endTime: 2.5, confidence: 0.94, speakerID: "s1", source: .microphone),
            ],
            speechRanges: nil,
            quality: nil
        )

        let manifest = BlitzReelsProjectPackageBuilder.compile(.init(
            organizationID: "30000000-0000-4000-8000-000000000001",
            project: project,
            settings: settings,
            exportPlan: plan,
            assetIDsByRole: [
                "screen": "40000000-0000-4000-8000-000000000001",
                "camera": "40000000-0000-4000-8000-000000000002",
                "microphone": "40000000-0000-4000-8000-000000000003",
            ],
            audioTracks: [
                .init(role: "microphone", url: URL(fileURLWithPath: "/tmp/take/audio.m4a"), sourceOffsetSeconds: 0, durationSeconds: 10, volume: 1.2)
            ],
            transcript: transcript
        ))

        XCTAssertEqual(manifest.canvas.aspect_ratio, "9:16")
        XCTAssertEqual(manifest.video_segments.count, 2)
        XCTAssertEqual(manifest.video_segments[0].output_start_seconds, 0, accuracy: 0.01)
        XCTAssertEqual(manifest.video_segments[0].output_duration_seconds, 3, accuracy: 0.01)
        XCTAssertEqual(manifest.video_segments[1].output_start_seconds, 3, accuracy: 0.01)
        XCTAssertEqual(manifest.video_segments[1].output_duration_seconds, 5, accuracy: 0.01)

        // Each segment preserves BOTH camera (topmost, layer_index 0) and screen (behind, layer_index 1) separately!
        let firstLayers = manifest.video_segments[0].layers
        XCTAssertEqual(firstLayers.map(\.role), ["camera", "screen"])
        XCTAssertEqual(firstLayers.map(\.layer_index), [0, 1])
        XCTAssertEqual(firstLayers[0].volume, 0)
        XCTAssertEqual(firstLayers[1].volume, 0)
        // Second segment starts at source 5.0s (skipping the 3..5s cut)
        XCTAssertEqual(manifest.video_segments[1].layers[0].source_start_seconds, 5, accuracy: 0.01)
        XCTAssertEqual(manifest.video_segments[1].layers[0].source_end_seconds, 10, accuracy: 0.01)

        // Separate microphone audio track matches the exact two kept ranges
        XCTAssertEqual(manifest.audio_segments.count, 2)
        XCTAssertEqual(manifest.audio_segments[0].source_start_seconds, 0, accuracy: 0.01)
        XCTAssertEqual(manifest.audio_segments[0].source_end_seconds, 3, accuracy: 0.01)
        XCTAssertEqual(manifest.audio_segments[0].volume, 1.2, accuracy: 0.01)
        XCTAssertEqual(manifest.audio_segments[1].source_start_seconds, 5, accuracy: 0.01)
        XCTAssertEqual(manifest.audio_segments[1].source_end_seconds, 10, accuracy: 0.01)

        // Transcript binds to the microphone asset with word-level timings
        XCTAssertEqual(manifest.transcript?.source_media_asset_id, "40000000-0000-4000-8000-000000000003")
        XCTAssertEqual(manifest.transcript?.segments.first?.words?.map(\.word), ["Hello", "BlitzReels"])
    }

    func testBridgesScreenZoomKeyframesAndHouseAvatarCardDocking() throws {
        var settings = RecordingSettings()
        settings.layout = .vertical
        settings.outputResolution = .p1080
        settings.framesPerSecond = 30
        settings.enabledSources = [.screen, .camera]
        settings.sceneLayout = SceneLayout(
            screenFrame: CGRect(x: 0, y: 0.5, width: 1, height: 0.5),
            cameraFrame: CGRect(x: 0, y: 0, width: 1, height: 0.5),
            layerOrder: [.screen, .camera],
            cameraMask: .rectangle
        )

        let scene = RecordingScene(settings: settings)
        let events = [RecordingSceneEvent(time: 0, scene: scene, transition: .cut)]
        let sources = [
            FinalExportSourceInput(kind: .screen, feed: "screen", duration: CMTime(seconds: 8, preferredTimescale: 600), timelineOffset: .zero),
            FinalExportSourceInput(kind: .camera, feed: "camera", duration: CMTime(seconds: 8, preferredTimescale: 600), timelineOffset: .zero),
        ]
        let plan = try FinalExportPlanning.plan(
            settings: settings,
            sceneEvents: events,
            sources: sources,
            cuts: []
        )

        var edits = TimelineEdits.empty
        edits.zoom = ScreenZoomTrack(
            keyframes: [
                ScreenZoomKeyframe(time: 0, amount: 0, position: .zero, easing: .easeInOut),
                ScreenZoomKeyframe(time: 2.0, amount: 0.5, position: CGPoint(x: 0.4, y: -0.2), easing: .easeInOut),
                ScreenZoomKeyframe(time: 5.0, amount: 0.5, position: CGPoint(x: 0.4, y: -0.2), easing: .linear),
                ScreenZoomKeyframe(time: 6.0, amount: 0, position: .zero, easing: .easeInOut),
            ],
            generatedFromCursor: true,
            intensity: 2.0
        )

        var project = RecordingProject(
            version: 1,
            id: UUID(),
            createdAt: Date(),
            updatedAt: Date(),
            title: "Zoom + House Card",
            projectPath: "/tmp/take/project.blitzrecorder.json",
            takeDirectoryPath: "/tmp/take",
            finalVideoPath: nil,
            settings: .init(
                layout: settings.layout.rawValue,
                outputResolution: settings.outputResolution.rawValue,
                outputVideoFormat: "mp4",
                framesPerSecond: 30,
                enabledSources: ["screen", "camera"],
                hiddenSources: [],
                microphoneGain: 1.0,
                systemAudioGain: 1.0,
                canvasBackgroundStyle: settings.canvasBackgroundStyle.rawValue,
                canvasBackgroundAnimated: false,
                canvasPadding: 0,
                screenCornerRadius: 0,
                screenShadowEnabled: false,
                screenContentMode: "fit",
                cameraContentMode: "fill",
                cameraFramePadding: 0,
                cameraShadowEnabled: false,
                cameraCornerRadius: 0
            ),
            sources: [],
            sceneEvents: []
        )
        project.timelineEdits = RecordingProject.TimelineEditsSnapshot(edits)

        let manifest = BlitzReelsProjectPackageBuilder.compile(.init(
            organizationID: "30000000-0000-4000-8000-000000000001",
            project: project,
            settings: settings,
            exportPlan: plan,
            assetIDsByRole: [
                "screen": "40000000-0000-4000-8000-000000000001",
                "camera": "40000000-0000-4000-8000-000000000002",
            ],
            audioTracks: [],
            transcript: nil,
            framingPreset: .houseAvatarCard
        ))

        XCTAssertEqual(manifest.framing_preset, "house_avatar_card")
        let layers = try XCTUnwrap(manifest.video_segments.first?.layers)
        let cameraLayer = try XCTUnwrap(layers.first { $0.role == "camera" })
        let screenLayer = try XCTUnwrap(layers.first { $0.role == "screen" })

        // Camera docked cleanly to House Style bottom avatar card (90, 1110, 900x760, r=18)
        XCTAssertEqual(cameraLayer.canvas_rect.x, 90, accuracy: 0.5)
        XCTAssertEqual(cameraLayer.canvas_rect.y, 1110, accuracy: 0.5)
        XCTAssertEqual(cameraLayer.canvas_rect.width, 900, accuracy: 0.5)
        XCTAssertEqual(cameraLayer.canvas_rect.height, 760, accuracy: 0.5)
        XCTAssertEqual(cameraLayer.mask_shape, "rounded")
        XCTAssertEqual(cameraLayer.mask_radius, 18, accuracy: 0.5)
        XCTAssertNil(cameraLayer.zoom_keyframes)

        // Screen docked cleanly above it + carries all zoom keyframes (0s, 2s, 5s, 6s, 8s)
        XCTAssertEqual(screenLayer.canvas_rect.x, 60, accuracy: 0.5)
        XCTAssertEqual(screenLayer.canvas_rect.y, 180, accuracy: 0.5)
        XCTAssertEqual(screenLayer.canvas_rect.width, 960, accuracy: 0.5)
        XCTAssertEqual(screenLayer.canvas_rect.height, 640, accuracy: 0.5)
        let zooms = try XCTUnwrap(screenLayer.zoom_keyframes)
        XCTAssertEqual(zooms.count, 5)
        XCTAssertEqual(zooms[0].scale, 1.0, accuracy: 0.01)
        XCTAssertEqual(zooms[1].time_offset_seconds, 2.0, accuracy: 0.01)
        XCTAssertEqual(zooms[1].scale, 2.0, accuracy: 0.01)
        XCTAssertEqual(zooms[1].focus_x, 0.4, accuracy: 0.01)
        XCTAssertEqual(zooms[1].focus_y, -0.2, accuracy: 0.01)
        XCTAssertEqual(zooms[4].scale, 1.0, accuracy: 0.01)
    }
}
