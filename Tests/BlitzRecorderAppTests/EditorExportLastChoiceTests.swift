@testable import BlitzRecorderApp
import Foundation
import XCTest

final class EditorExportLastChoiceTests: XCTestCase {
    func testLastChoicePersistsResolutionQualityFormatAndFPS() throws {
        let suite = "EditorExportLastChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertNil(EditorExportLastChoiceStore.load(defaults: defaults))

        EditorExportLastChoiceStore.save(
            format: .mp4,
            resolution: .p2160,
            framesPerSecond: 60,
            quality: .high,
            defaults: defaults
        )

        let restored = try XCTUnwrap(EditorExportLastChoiceStore.load(defaults: defaults))
        XCTAssertEqual(restored.preset, .custom)
        XCTAssertEqual(restored.format, .mp4)
        XCTAssertEqual(restored.resolution, .p2160)
        XCTAssertEqual(restored.framesPerSecond, 60)
        XCTAssertEqual(restored.quality, .high)
        XCTAssertEqual(restored.playbackRate, .normal)
        XCTAssertNil(restored.targetFileSize)
    }

    func testMasterQualityResolvesFormatToMOV() throws {
        let suite = "EditorExportLastChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        EditorExportLastChoiceStore.save(
            format: .mp4,
            resolution: .p1440,
            framesPerSecond: 30,
            quality: .proRes,
            defaults: defaults
        )

        let restored = try XCTUnwrap(EditorExportLastChoiceStore.load(defaults: defaults))
        XCTAssertEqual(restored.format, .mov)
        XCTAssertEqual(restored.resolution, .p1440)
        XCTAssertEqual(restored.quality, .proRes)
    }
}
