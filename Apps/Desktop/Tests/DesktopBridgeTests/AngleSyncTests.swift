import Foundation
import XCTest
@testable import DesktopBridge

final class AngleSyncTests: XCTestCase {
    private func signal(_ seed: UInt64) -> [Float] {
        var state = seed
        return (0..<18_000).map { _ in
            state = state &* 6364136223846793005 &+ 1
            return Float(state >> 44) / Float(1 << 20)
        }
    }

    func testOffsetsInEitherDirectionWithMissingAudioAndDifferentGains() throws {
        let room = signal(13)
        var clipped = room[125..<17_300].map { $0 * 0.62 }
        clipped.replaceSubrange(1200..<1680, with: [Float](repeating: 0, count: 480))
        let first = DesktopAngleSync.onsets(loudness: room)
        let second = DesktopAngleSync.onsets(loudness: clipped)
        let match = try XCTUnwrap(DesktopAngleSync.place(.init(reference: first, other: second)))
        XCTAssertEqual(match.offset, 1.25, accuracy: 0.004)
        XCTAssertTrue(match.isConfident)
        XCTAssertEqual(match.checks.count, 3)
        let reverse = try XCTUnwrap(DesktopAngleSync.place(.init(reference: second, other: first)))
        XCTAssertEqual(reverse.offset, -1.25, accuracy: 0.004)
        XCTAssertTrue(reverse.isConfident)
    }

    func testUnrelatedVideosAndSilenceStaySeparate() {
        let anchor = DesktopAngleSync.onsets(loudness: signal(1))
        for values in [signal(2), [Float](repeating: 0, count: 10_000), [], Array(signal(1).prefix(100))] {
            let other = DesktopAngleSync.onsets(loudness: values)
            XCTAssertLessThan(DesktopAngleSync.place(.init(reference: anchor, other: other))?.confidence ?? 0, 0.5)
        }
    }

    func testImportRejectsTraversalAndLinkedTakes() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stage = root.appendingPathComponent(".BlitzRecorder-Import-sample")
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        var request: Fields = ["root": root.path, "stage": "../private", "entries": [["name": "take-1", "title": "Video"]]]
        XCTAssertThrowsError(try DesktopVideoBatch(request))
        request["stage"] = stage.lastPathComponent
        request["entries"] = [["name": "take-1/../other", "title": "Video"]]
        XCTAssertThrowsError(try DesktopVideoBatch(request))
        #if !os(Windows)
        try manager.createSymbolicLink(at: stage.appendingPathComponent("take-1"), withDestinationURL: root)
        request["entries"] = [["name": "take-1", "title": "Video"]]
        XCTAssertThrowsError(try DesktopVideoBatch(request))
        #endif
    }
}
