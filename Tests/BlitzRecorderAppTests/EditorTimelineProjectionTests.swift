import XCTest

@testable import BlitzRecorderApp

final class EditorTimelineProjectionTests: XCTestCase {
    func testRemovedSilenceClosesGapsAndSeeksToNextKeptFrame() {
        let cuts = [
            TimelineCut(start: 0, end: 1, kind: .silence, source: .automatic),
            TimelineCut(start: 3, end: 5, kind: .silence, source: .automatic),
            TimelineCut(start: 9, end: 10, kind: .silence, source: .automatic),
        ]
        let projection = EditorTimelineProjection(.init(duration: 10, cuts: cuts))
        XCTAssertEqual(projection.duration, 6)
        XCTAssertEqual(projection.takeTime(0), 1)
        XCTAssertEqual(projection.takeTime(2), 5)
        XCTAssertEqual(projection.takeTime(6), 9)
        XCTAssertEqual(projection.displayTime(4), 2)
        XCTAssertEqual(projection.displayTime(7), 4)
        let fragments = projection.visibleFragments(.init(start: 1, end: 3))
        XCTAssertEqual(
            fragments,
            [
                .init(takeStart: 2, takeEnd: 3, start: 1),
                .init(takeStart: 5, takeEnd: 6, start: 2),
            ])
    }

    func testBothDragDirectionsDeleteTheWholeClipBetweenCuts() throws {
        var edits = TimelineEdits.empty
        edits.cuts = [
            .init(start: 5, end: 8, kind: .silence, source: .automatic),
            .init(start: 10, end: 11, kind: .silence, source: .automatic)
        ]
        let projection = EditorTimelineProjection(.init(duration: 14, cuts: edits.cuts))
        let targets = EditorTimelineSnapTargets([5, 7])
        for (anchor, head) in [(503, 698), (698, 503)] {
            let drag = try XCTUnwrap(EditorTimelineRangeDrag.resolve(.init(
                anchorX: CGFloat(anchor), headX: CGFloat(head), pixelsPerSecond: 100,
                projection: projection, targets: targets
            )))
            XCTAssertEqual(drag.range, .init(start: 8, end: 10))
            let saved = try XCTUnwrap(EditorTimeRange.removing(.init(
                range: drag.range, edits: edits, takeDuration: 14
            )))
            let clips = EditorClipSpine.layout(.init(edits: saved, duration: 14)).clips
            XCTAssertEqual(clips.map(\.range), [.init(start: 0, end: 5), .init(start: 11, end: 14)])
        }
        let free = EditorTimelineRangeDrag.resolve(.init(
            anchorX: 503, headX: 698, pixelsPerSecond: 100, projection: projection, targets: nil
        ))
        XCTAssertEqual(free?.range, .init(start: 8.03, end: 9.98))
        XCTAssertEqual(projection.takeRange(.init(start: 4, end: 6)), .init(start: 4, end: 9))
        XCTAssertEqual(projection.takeRange(.init(start: 5, end: 5)), .init(start: 8, end: 8))
    }

    func testRangeAtFractionalJoinOnLongTimelineUsesTheCorrectSide() throws {
        let cuts = (0..<4096).map { index in
            TimelineCut(start: Double(index) + 0.125, end: Double(index) + 0.375, kind: .manual, source: .user)
        }
        let projection = EditorTimelineProjection(.init(duration: 4096, cuts: cuts))
        let join = try XCTUnwrap(projection.fragments.last).start
        let tick = 1.0 / Double(TimelineTimeMap.timescale)
        let before = try XCTUnwrap(projection.takeRange(.init(start: join, end: join - tick)))
        let after = try XCTUnwrap(projection.takeRange(.init(start: join, end: join + tick)))
        XCTAssertEqual(before.end, 4095.125)
        XCTAssertEqual(after.start, 4095.375)
        XCTAssertEqual(before.duration, tick, accuracy: 1e-9)
        XCTAssertEqual(after.duration, tick, accuracy: 1e-9)
    }

    func testMappedWaveformDoesNotIncludeDeletedPeaks() {
        let waveform = EditorAudioWaveform(.init(peaks: [0.2, 0.2, 1, 1, 0.4, 0.4]))
        let projection = EditorTimelineProjection(
            .init(
                duration: 6,
                cuts: [
                    TimelineCut(start: 2, end: 4, kind: .silence, source: .automatic)
                ]))
        let peaks = projection.visibleFragments(.init(start: 1, end: 3)).map {
            waveform.amplitude(.init(start: $0.takeStart / 6, end: $0.takeEnd / 6))
        }
        XCTAssertEqual(peaks, [0.2, 0.4])
        let bands = SilenceTimelineBands.visible(
            .init(
                cuts: [.init(start: 2, end: 4, kind: .silence, source: .automatic)],
                projection: projection, pixelsPerSecond: 100, viewport: .init(lowerBound: 0, upperBound: 400)
            ))
        XCTAssertTrue(bands.isEmpty)
    }

    func testProjectionMatchesPlaybackMapWithHundredsOfCuts() {
        let cuts = (0..<181).map {
            TimelineCut(
                start: Double($0) * 10 + 2, end: Double($0) * 10 + 2.576,
                kind: .silence, source: .automatic)
        }
        let projection = EditorTimelineProjection(.init(duration: 1_978, cuts: cuts))
        let map = TimelineTimeMap(takeDuration: TimelineTimeMap.time(1_978), cuts: cuts)
        XCTAssertEqual(projection.duration, map.outputDuration.seconds)
        for time in stride(from: 0.0, through: projection.duration, by: 0.37) {
            XCTAssertEqual(projection.takeTime(time), map.takeSeconds(forOutputSeconds: time), accuracy: 0.002)
            XCTAssertEqual(projection.displayTime(projection.takeTime(time)), time, accuracy: 0.002)
        }
        let restored = EditorTimelineProjection(.init(duration: 1_978, cuts: []))
        XCTAssertEqual(restored.duration, 1_978)
        XCTAssertEqual(restored.takeTime(600), 600)
    }
}
