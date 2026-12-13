import CoreImage
import XCTest
@testable import BlitzRecorderApp

final class SmartMotionTests: XCTestCase {
    private let inset = CGRect(x: 0.72, y: 0.04, width: 0.23, height: 0.24)

    private func zoom(_ samples: [RecordingCursorSample]) -> ScreenZoomTrack {
        CursorZoomPlanning.plan(.init(samples: samples, duration: 12, trimOffset: 0, cuts: [], magnification: 2))
    }

    func testOneMoveForRelatedClicksWithAnticipationAndNoCursorChasing() {
        let track = zoom([
            .init(time: 2, x: 0.3, y: 0.45, clicked: true),
            .init(time: 2.12, x: 0.3, y: 0.45, clicked: true),
            .init(time: 2.5, x: 0.9, y: 0.8, clicked: false),
            .init(time: 2.8, x: 0.35, y: 0.46, clicked: true),
            .init(time: 4, x: 0.81, y: 0.45, clicked: true),
            .init(time: 6.7, x: 0.55, y: 0.6, clicked: true)
        ])
        XCTAssertEqual(track.keyframes.count, 6)
        XCTAssertGreaterThan(track.sample(at: 1.8).amount, 0)
        XCTAssertEqual(track.sample(at: 2.1).position, track.sample(at: 3.1).position)
        XCTAssertEqual(track.sample(at: 3.7).amount, 0.5)
        XCTAssertGreaterThan(track.sample(at: 3.7).position.x, track.sample(at: 3.1).position.x)
        XCTAssertLessThan(track.sample(at: 3.7).position.x, track.sample(at: 4).position.x)
        XCTAssertEqual(track.sample(at: 6.7).amount, 0)
    }

    func testRapidOppositeClicksStayWideAndLaterTargetsCanZoom() {
        let track = zoom([
            .init(time: 1.8, x: 0.1, y: 0.3, clicked: true),
            .init(time: 2, x: 0.9, y: 0.3, clicked: true),
            .init(time: 4, x: 0.8, y: 0.2, clicked: true)
        ])
        XCTAssertEqual(track.sample(at: 1.8).amount, 0)
        XCTAssertEqual(track.sample(at: 2).amount, 0)
        XCTAssertGreaterThan(track.sample(at: 4).amount, 0.45)
    }

    func testSpeechUsesSustainedPhrasesAndIgnoresBriefSounds() {
        let transcript = RecordingTranscript(
            version: 1, id: UUID(), mediaPath: "", generatedAt: Date(), duration: 10,
            confidence: 1, text: "", suggestedTitle: nil, speakers: [], segments: [],
            speechRanges: [.init(startTime: 0.1, endTime: 0.4), .init(startTime: 2, endTime: 3),
                           .init(startTime: 3.3, endTime: 4.1)]
        )
        XCTAssertEqual(CameraSpeech.phrases(transcript), [.init(start: 2, end: 4.1)])
        XCTAssertTrue(CameraSpeech.phrases(nil).isEmpty)
    }

    func testFastDragsHiddenClicksAndOffscreenClicksDoNotTriggerZoom() {
        XCTAssertTrue(zoom([
            .init(time: 1, x: 0.3, y: 0.4, clicked: true, visible: false),
            .init(time: 2, x: 1.1, y: 0.4, clicked: true),
            .init(time: 3, x: 0.1, y: 0.4, clicked: true),
            .init(time: 3.06, x: 0.2, y: 0.4, clicked: false),
            .init(time: 3.1, x: 0.3, y: 0.4, clicked: false),
            .init(time: 3.15, x: 0.4, y: 0.4, clicked: false)
        ]).isEmpty)
    }

    func testZoomStopsAtCutsAndSourceSwitchesAfterTrimming() {
        let track = CursorZoomPlanning.plan(.init(samples: [
            .init(time: 3, x: 0.3, y: 0.5, clicked: true),
            .init(time: 4.1, x: 0.8, y: 0.8, clicked: true),
            .init(time: 5.2, x: 0.2, y: 0.5, clicked: true),
            .init(time: 6, x: 0.3, y: 0.5, clicked: false, segment: 1)
        ], duration: 9, trimOffset: 1, cuts: [.init(start: 3, end: 3.5, kind: .manual, source: .user)], magnification: 2))
        XCTAssertGreaterThan(track.sample(at: 2).amount, 0.4)
        XCTAssertEqual(track.sample(at: 3.2).amount, 0)
        XCTAssertGreaterThan(track.sample(at: 4.2).amount, 0.4)
        XCTAssertEqual(track.sample(at: 5).amount, 0)
    }

    private struct Shot {
        let samples: [RecordingCursorSample]
        let time: Double
        var edits = TimelineEdits.empty
    }

    private func frame(_ shot: Shot) -> CGRect {
        var scene = RecordingScene(settings: RecordingSettings())
        scene.enabledSources = [.screen, .camera]
        scene.sceneLayout = SceneLayout(screenFrame: CGRect(x: 0, y: 0, width: 1, height: 1), cameraFrame: inset)
        scene.canvasPadding = 0
        scene.cameraFramePadding = 0
        scene.screenContentMode = .fit
        var edits = shot.edits
        edits.cameraFollowsZoom = true
        let context = CameraMotionContext(
            interactions: .init(.init(samples: shot.samples, trimOffset: 0)),
            timeMap: TimelineTimeMap(takeDuration: TimelineTimeMap.time(12), cuts: edits.cuts),
            canvas: CGSize(width: 1600, height: 900), screenAspect: 16.0 / 9
        )
        return TimelineOverlayRenderer.scene(.init(scene: scene, edits: edits, time: shot.time, cameraContext: context))
            .sceneLayout.cameraFrame
    }

    func testCameraClearsClickSmoothlyAndDoesNotCoverNextTarget() {
        let clicks = [RecordingCursorSample(time: 3, x: 0.85, y: 0.85, clicked: true)]
        let mid = frame(.init(samples: clicks, time: 2.65))
        let moved = frame(.init(samples: clicks, time: 3))
        XCTAssertLessThan(mid.midX, inset.midX)
        XCTAssertGreaterThan(mid.midX, moved.midX)
        XCTAssertLessThan(moved.maxX, 0.5)
        XCTAssertLessThan(moved.width, inset.width)
        XCTAssertEqual(frame(.init(samples: clicks, time: 5.2)), inset)
        let opposite = clicks + [.init(time: 3.4, x: 0.15, y: 0.85, clicked: true)]
        XCTAssertGreaterThan(frame(.init(samples: opposite, time: 3.4)).minY, 0.5)
        XCTAssertEqual(frame(.init(samples: clicks, time: 3)), moved)
    }

    func testCameraUsesProjectedClickLocationAfterAutoZoom() {
        var edits = TimelineEdits.empty
        let centered = [RecordingCursorSample(time: 3, x: 0.79, y: 0.78, clicked: true)]
        edits.zoom = zoom(centered)
        let anchored = frame(.init(samples: centered, time: 3, edits: edits))
        XCTAssertEqual(anchored.maxX, inset.maxX, accuracy: 0.001)
        XCTAssertEqual(anchored.width, inset.width * 0.75, accuracy: 0.001)
        let corner = [RecordingCursorSample(time: 3, x: 0.945, y: 0.945, clicked: true)]
        edits.zoom = zoom(corner)
        XCTAssertLessThan(frame(.init(samples: corner, time: 3, edits: edits)).maxX, 0.5)
        edits.zoom.isEnabled = false
        XCTAssertEqual(frame(.init(samples: corner, time: 3, edits: edits)), inset)
    }

    func testChangingCaptureSourceClearsEarlierCameraMotion() {
        let samples = [
            RecordingCursorSample(time: 3, x: 0.85, y: 0.85, clicked: true),
            RecordingCursorSample(time: 3.2, x: 0.85, y: 0.85, clicked: false, segment: 1)
        ]
        XCTAssertLessThan(frame(.init(samples: samples, time: 3, edits: .empty)).width, inset.width)
        XCTAssertEqual(frame(.init(samples: samples, time: 3.2, edits: .empty)), inset)
    }

    func testSpeechGrowsInsetOnlyDuringQuietCursorActivityAndPersists() throws {
        var edits = TimelineEdits.empty
        edits.cameraFollowsZoom = true
        edits.cameraSpeech = [.init(start: 1, end: 9)]
        let data = try JSONEncoder().encode(RecordingProject.TimelineEditsSnapshot(edits))
        let restored = try JSONDecoder().decode(RecordingProject.TimelineEditsSnapshot.self, from: data).edits
        XCTAssertEqual(restored, edits)
        let clicks = [RecordingCursorSample(time: 3, x: 0.4, y: 0.5, clicked: true)]
        XCTAssertLessThan(frame(.init(samples: clicks, time: 3, edits: restored)).width, inset.width)
        XCTAssertGreaterThan(frame(.init(samples: clicks, time: 6, edits: restored)).width, inset.width)
        XCTAssertEqual(frame(.init(samples: clicks, time: 10, edits: restored)), inset)
    }

    func testRemovedInteractionsLeaveNoCameraMotionOrClickRing() throws {
        var edits = TimelineEdits.empty
        edits.cuts = [.init(start: 2, end: 3, kind: .manual, source: .user)]
        let samples = [
            RecordingCursorSample(time: 2.96, x: 0.85, y: 0.85, clicked: true, rendered: true),
            RecordingCursorSample(time: 3.01, x: 0.2, y: 0.2, clicked: false, rendered: true)
        ]
        XCTAssertEqual(frame(.init(samples: samples, time: 3.01, edits: edits)), inset)
        let track = CursorPresentationTrack(.init(track: .init(version: 2, samples: samples), trimOffset: 0))
        let map = TimelineTimeMap(takeDuration: TimelineTimeMap.time(5), cuts: edits.cuts)
        let sample = try XCTUnwrap(track.sample(.init(time: 3.01, style: .standard, timeMap: map)))
        XCTAssertNil(sample.clickPosition)
        XCTAssertEqual(sample.position, CGPoint(x: 0.2, y: 0.2))
    }

    func testPointerDeceleratesOntoClickAndSpringsBack() throws {
        let samples = (0...20).map { index in
            RecordingCursorSample(time: 1 + Double(index) / 40, x: 0.2 + Double(index) * 0.03,
                                  y: 0.4, clicked: index == 16, rendered: true)
        }
        let track = CursorPresentationTrack(.init(track: .init(version: 2, samples: samples), trimOffset: 0))
        let moving = try XCTUnwrap(track.sample(.init(time: 1.21, style: .standard)))
        let press = try XCTUnwrap(track.sample(.init(time: 1.4, style: .standard)))
        let raw = try XCTUnwrap(track.sample(.init(time: 1.21, style: .init(smoothed: false))))
        XCTAssertEqual(raw.velocity, .zero)
        XCTAssertEqual(raw.rotation, 0)
        XCTAssertGreaterThan(moving.velocity.x, 0.5)
        XCTAssertGreaterThan(moving.rotation, 0)
        XCTAssertEqual(press.position.x, 0.68, accuracy: 0.0001)
        XCTAssertEqual(press.velocity, .zero)
        XCTAssertEqual(press.rotation, 0)
        XCTAssertLessThan(CursorPresentationRenderer.pressScale(at: 0.075), 1)
        XCTAssertGreaterThan(CursorPresentationRenderer.pressScale(at: 0.19), 1)
        XCTAssertEqual(CursorPresentationRenderer.pressScale(at: 0.36), 1)
    }

    func testDirectionalBlurChangesOnlyMovingSmoothedArtwork() throws {
        func pixels(_ velocity: CGPoint) throws -> Data {
            let sample = CursorPresentationSample(position: .zero, clickAge: .infinity, rotation: 0, velocity: velocity)
            let sprite = try XCTUnwrap(CursorPresentationRenderer.sprite(.init(
                sample: sample, style: .standard, sourceFrame: CGRect(x: 0, y: 0, width: 1600, height: 900))))
            return try XCTUnwrap(sprite.image.dataProvider?.data) as Data
        }
        XCTAssertEqual(try pixels(.zero), try pixels(CGPoint(x: 0.01, y: 0)))
        XCTAssertNotEqual(try pixels(.zero), try pixels(CGPoint(x: 2, y: 0)))
        XCTAssertNotEqual(try pixels(CGPoint(x: 2, y: 0)), try pixels(CGPoint(x: 0, y: 2)))
    }
}
