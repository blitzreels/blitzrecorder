import AppKit
import XCTest
@testable import BlitzRecorderApp

final class CursorEffectTests: XCTestCase {
    func testLegacyStyleAndNewEffectsSurviveReopen() throws {
        let old = Data(#"{"smoothed":true,"scale":1.5,"emphasizesClicks":true}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(CursorPresentationStyle.self, from: old), .standard)
        for ink in CursorInk.allCases {
            for effect in CursorClickEffect.allCases {
                var edits = TimelineEdits.empty
                edits.cursorStyle = .init(ink: ink, effect: effect)
                let data = try JSONEncoder().encode(RecordingProject.TimelineEditsSnapshot(edits))
                let reopened = try JSONDecoder().decode(RecordingProject.TimelineEditsSnapshot.self, from: data)
                XCTAssertEqual(reopened.edits.cursorStyle, edits.cursorStyle)
            }
        }
    }

    func testClickRemainsAtTheTargetAsPointerMovesAndResetsBetweenSources() throws {
        let track = CursorPresentationTrack(.init(track: .init(version: 2, samples: [
            .init(time: 1, x: 0.1, y: 0.2, clicked: true, rendered: true),
            .init(time: 1.1, x: 0.8, y: 0.7, clicked: false, rendered: true),
            .init(time: 1.2, x: 0.5, y: 0.6, clicked: false, rendered: true, segment: 1)
        ]), trimOffset: 1))
        let style = CursorPresentationStyle(smoothed: false, ink: .mint, effect: .ripple)
        let sample = try XCTUnwrap(track.sample(.init(time: 0.1, style: style)))
        let frame = CGRect(x: -100, y: 10, width: 2000, height: 1000)
        let request = CursorPresentationRenderer.Request(sample: sample, style: style, sourceFrame: frame)
        let click = try XCTUnwrap(CursorPresentationRenderer.clickSprite(request))
        let pointer = try XCTUnwrap(CursorPresentationRenderer.sprite(request))
        XCTAssertEqual(click.frame.midX, 100, accuracy: 0.01)
        XCTAssertEqual(click.frame.midY, 210, accuracy: 0.01)
        XCTAssertEqual(pointer.frame.midX, 1500, accuracy: 0.01)
        XCTAssertEqual(pointer.frame.midY, 710, accuracy: 0.01)
        let changed = try XCTUnwrap(track.sample(.init(time: 0.2, style: style)))
        XCTAssertNil(CursorPresentationRenderer.clickSprite(.init(sample: changed, style: style, sourceFrame: frame)))
    }

    func testPreviewAndExportFlipAroundTheSourceAndKeepTheClickHotspot() throws {
        let source = CGRect(x: -20, y: 80, width: 1000, height: 500)
        let sample = CursorPresentationSample(position: CGPoint(x: 0.6, y: 0.2), clickAge: 0.12, rotation: 0,
                                              clickPosition: CGPoint(x: 0.4, y: 0.7))
        let request = CursorPresentationRenderer.Request(sample: sample, style: .init(effect: .ripple),
                                                         sourceFrame: CGRect(origin: .zero, size: source.size))
        let click = try XCTUnwrap(CursorPresentationRenderer.clickSprite(request)).lowerLeftFrame(in: source)
        let pointer = try XCTUnwrap(CursorPresentationRenderer.sprite(request)).lowerLeftFrame(in: source)
        XCTAssertEqual(click.midX, 380, accuracy: 0.01)
        XCTAssertEqual(click.midY, 230, accuracy: 0.01)
        XCTAssertEqual(pointer.midX, 580, accuracy: 0.01)
        XCTAssertEqual(pointer.midY, 480, accuracy: 0.01)
    }

    func testCacheSeparatesEffectsAndDisabledClicksLeaveNoArtwork() throws {
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        var sample = CursorPresentationSample(position: .zero, clickAge: 0.16, rotation: 0)
        var artwork = Set<Data>()
        for effect in CursorClickEffect.allCases {
            var style = CursorPresentationStyle(effect: effect)
            let sprite = try XCTUnwrap(CursorPresentationRenderer.clickSprite(.init(sample: sample, style: style, sourceFrame: frame)))
            XCTAssertTrue(artwork.insert(try XCTUnwrap(sprite.image.dataProvider?.data) as Data).inserted)
            style.emphasizesClicks = false
            XCTAssertNil(CursorPresentationRenderer.clickSprite(.init(sample: sample, style: style, sourceFrame: frame)))
        }
        sample = .init(position: .zero, clickAge: 0.6, rotation: 0)
        for ink in CursorInk.allCases {
            let style = CursorPresentationStyle(ink: ink, effect: .ripple)
            XCTAssertNil(CursorPresentationRenderer.clickSprite(.init(sample: sample, style: style, sourceFrame: frame)))
            let sprite = try XCTUnwrap(CursorPresentationRenderer.sprite(.init(sample: sample, style: style, sourceFrame: frame)))
            XCTAssertTrue(artwork.insert(try XCTUnwrap(sprite.image.dataProvider?.data) as Data).inserted)
        }
    }
}
