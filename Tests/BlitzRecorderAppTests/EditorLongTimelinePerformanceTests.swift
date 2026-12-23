import AVFoundation
import CoreGraphics
import CoreMedia
import XCTest
@testable import BlitzRecorderApp

final class EditorLongTimelinePerformanceTests: XCTestCase {
    func testZoomedOutHourTimelineBoundsTrimHandlesAndLooksUpPreviousClipInConstantTime() {
        let cuts = (0..<1_500).map { index in
            TimelineCut(
                start: Double(index) * 2.4 + 1.0,
                end: Double(index) * 2.4 + 1.8,
                kind: .silence,
                source: .automatic
            )
        }
        let layout = EditorClipSpine.layout(.init(edits: .empty, duration: 3_600, silenceCuts: cuts))
        XCTAssertGreaterThan(layout.clips.count, 2_500)

        let viewport = EditorTimelineViewport(lowerBound: 0, upperBound: 1_200)
        let pixelsPerSecond: CGFloat = 1_200 / 3_600
        let runs = layout.runs(.init(viewport: viewport, pixelsPerSecond: pixelsPerSecond))
        XCTAssertGreaterThan(runs.count, 500)

        let trimmableUnselected = EditorVideoClipLayout.trimmableRuns(.init(
            runs: runs,
            selectedRanges: [],
            hoveredRange: nil,
            trimHandleRun: nil,
            isTrimming: false
        ))
        XCTAssertTrue(trimmableUnselected.isEmpty)

        let hovered = runs[runs.count / 2].clip.range
        let trimmableHovered = EditorVideoClipLayout.trimmableRuns(.init(
            runs: runs,
            selectedRanges: [],
            hoveredRange: hovered,
            trimHandleRun: nil,
            isTrimming: false
        ))
        XCTAssertEqual(trimmableHovered.count, 1)
        XCTAssertEqual(trimmableHovered.first?.clip.range, hovered)

        let manySelected = runs.prefix(400).map(\.clip.range)
        let trimmableManySelected = EditorVideoClipLayout.trimmableRuns(.init(
            runs: runs,
            selectedRanges: manySelected,
            hoveredRange: nil,
            trimHandleRun: nil,
            isTrimming: false
        ))
        XCTAssertTrue(trimmableManySelected.isEmpty)

        let middleClip = layout.clips[layout.clips.count / 2]
        XCTAssertEqual(layout.previous(before: middleClip)?.id, layout.clips[middleClip.index - 1].id)
        XCTAssertNil(layout.previous(before: layout.clips[0]))
    }

    func testFinalExportPlanCoalescesIdenticalRenderSegmentsAcrossThousandSilenceCuts() throws {
        var settings = RecordingSettings()
        settings.enabledSources = [.camera]
        let cuts = (0..<1_500).map { index in
            TimelineCut(
                start: Double(index) * 2.4 + 1.0,
                end: Double(index) * 2.4 + 1.8,
                kind: .silence,
                source: .automatic
            )
        }
        let source = FinalExportSourceInput(
            kind: .camera,
            duration: CMTime(seconds: 3_600, preferredTimescale: 600),
            timelineOffset: .zero
        )
        let start = ContinuousClock.now
        let plan = try FinalExportPlanning.plan(
            settings: settings,
            sceneEvents: [RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings))],
            sources: [source],
            cuts: cuts
        )
        XCTAssertLessThan(start.duration(to: .now), .seconds(0.5))
        XCTAssertEqual(plan.renderSegments.count, 1)
        XCTAssertEqual(plan.renderSegments[0].timeRange.duration.seconds, plan.duration.seconds, accuracy: 0.01)
    }

    func testHourLongSilenceWindowsMergeQuicklyForTranscriptItems() {
        let windows = (0..<180_000).map { index in
            let start = Double(index) / 50.0
            let loud = (index / 100) % 2 == 0
            return SilenceWindow(start: start, end: start + 0.02, decibels: loud ? -18 : -70)
        }
        let transcript = RecordingTranscriptAssembler.assemble(.init(
            mediaPath: "/hour.m4a",
            generatedAt: Date(timeIntervalSince1970: 0),
            duration: 3_600,
            confidence: 0.95,
            text: "hello world",
            suggestedTitle: nil,
            words: [
                .init(text: "hello", startTime: 0.1, endTime: 0.5, confidence: 0.95),
                .init(text: "world", startTime: 0.6, endTime: 1.0, confidence: 0.95)
            ],
            diarizedIntervals: []
        ))
        let start = ContinuousClock.now
        let items = EditorTranscriptTimeline.items(.init(
            transcript: transcript,
            windows: windows,
            threshold: -42,
            duration: 3_600
        ))
        XCTAssertLessThan(start.duration(to: .now), .seconds(0.5))
        XCTAssertGreaterThan(items.filter { $0.kind == .nonDialogue }.count, 800)
    }

    func testFilmstripCachePersistsFramesAndStaysWithinBudget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("phone.mov")
        try Data([1, 2, 3, 4]).write(to: source)
        let key = EditorFilmstripCache.Key(file: try XCTUnwrap(MediaFileFingerprint(url: source)))
        let image = try makeTestImage(width: 160, height: 90)
        let cacheDir = root.appendingPathComponent("filmstrips")
        let cache = EditorFilmstripCache(.init(directory: cacheDir, byteLimit: 1_000_000))
        await cache.save(.init(key: key, frames: [0: image, 12: image, 95: image]))

        let reopened = EditorFilmstripCache(.init(directory: cacheDir, byteLimit: 1_000_000))
        let rawLoaded = await reopened.load(key)
        let loaded = try XCTUnwrap(rawLoaded)
        XCTAssertEqual(Set(loaded.keys), Set([0, 12, 95]))
        XCTAssertEqual(loaded[0]?.width, 160)
        XCTAssertEqual(loaded[0]?.height, 90)

        try Data([9, 8, 7, 6, 5]).write(to: source)
        let changedKey = EditorFilmstripCache.Key(file: try XCTUnwrap(MediaFileFingerprint(url: source)))
        let stale = await reopened.load(changedKey)
        XCTAssertNil(stale)
    }

    func testFilmstripToleranceScalesForLongPhoneVideos() {
        XCTAssertGreaterThanOrEqual(EditorMediaLibrary.filmstripTimeTolerance(step: 18.75), 2.0)
        XCTAssertLessThanOrEqual(EditorMediaLibrary.filmstripTimeTolerance(step: 18.75), 2.5)
        XCTAssertLessThan(EditorMediaLibrary.filmstripTimeTolerance(step: 0.2), 0.1)
    }

    @MainActor
    func testSingleVideoEditorLoadSkipsRedundantVideoWaveformUnlessMulticam() async throws {
        let fixture = try SyntheticRecording()
        let url = fixture.take.cameraURL
        try await fixture.writeVideo(.init(url: url, frames: 30))
        let asset = EditorAsset.output(url: url)
        let library = EditorMediaLibrary()
        await library.loadAssets([asset])
        XCTAssertNil(library.timelineWaveforms[asset.id])
    }

    func testAudioTrackSelectionSkipsIPhoneSpatialDuplicateWhileKeepingDistinctTracks() {
        let aac: FourCharCode = kAudioFormatMPEG4AAC
        let apac = VideoProjectImporter.appleSpatialAudioSubType

        // iPhone Spatial Audio companion in same alternate group -> keeps only primary AAC track (passthrough!)
        XCTAssertEqual(
            VideoProjectImporter.selectedAudioTrackIndices([
                .init(isEnabled: true, alternateGroupID: 1, mediaSubType: aac),
                .init(isEnabled: true, alternateGroupID: 1, mediaSubType: apac)
            ]),
            [0]
        )

        // iPhone APAC track without alternate group -> still drops spatial duplicate
        XCTAssertEqual(
            VideoProjectImporter.selectedAudioTrackIndices([
                .init(isEnabled: true, alternateGroupID: 0, mediaSubType: aac),
                .init(isEnabled: true, alternateGroupID: 0, mediaSubType: apac)
            ]),
            [0]
        )

        // Two distinct enabled AAC tracks (e.g. OBS mic + desktop audio) -> keeps both to mix
        XCTAssertEqual(
            VideoProjectImporter.selectedAudioTrackIndices([
                .init(isEnabled: true, alternateGroupID: 0, mediaSubType: aac),
                .init(isEnabled: true, alternateGroupID: 0, mediaSubType: aac)
            ]),
            [0, 1]
        )
    }

    func testScrubToleranceAdaptsForLongAndCutHeavyTimelines() {
        XCTAssertEqual(EditorPlaybackController.scrubToleranceSeconds(duration: 120, cutCount: 10), 0.1, accuracy: 0.001)
        XCTAssertEqual(EditorPlaybackController.scrubToleranceSeconds(duration: 3_600, cutCount: 0), 0.5, accuracy: 0.001)
        XCTAssertEqual(EditorPlaybackController.scrubToleranceSeconds(duration: 180, cutCount: 500), 0.5, accuracy: 0.001)
    }

    private func makeTestImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }
}
