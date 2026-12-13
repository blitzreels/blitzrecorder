import Foundation
import XCTest
@testable import DesktopBridge

final class ExportTests: XCTestCase {
    func testProfilesMatchMacWebAndHigh() {
        let web = DesktopExport(width: 1080, height: 1920, fps: 30, settings: ["quality": "web"], duration: 12)
        XCTAssertEqual(web.bitrate, 5_000_000)
        XCTAssertEqual(web.layout, "Shorts 9:16")
        let high = DesktopExport(width: 1920, height: 1080, fps: 60, settings: [:], duration: 60)
        XCTAssertEqual(high.bitrate, 20_000_000)
        let archive = DesktopExport(width: 3840, height: 2160, fps: 60, settings: [:], duration: 1)
        XCTAssertEqual(archive.bitrate, 70_000_000)
        XCTAssertEqual(archive.resolution, "4K")
        let target = DesktopExport(width: 1080, height: 1080, fps: 30, settings: ["targetMB": 12.0], duration: 12)
        XCTAssertEqual(target.bitrate, 7_688_000)
        XCTAssertEqual(target.recipe["targetFileSize"] as? Int64, 12_000_000)
        let tiny = DesktopExport(width: 1920, height: 1080, fps: 30, settings: ["targetMB": 1.0], duration: 600)
        XCTAssertEqual(tiny.bitrate, 400_000)
    }

    func testExportCodecsSpeedAndFileSizeMatchTheMacProfiles() {
        let compact = DesktopExport(width: 1920, height: 1080, fps: 30,
                                    settings: ["quality": "compact", "playbackRate": 1.55], duration: 16)
        XCTAssertEqual(compact.bitrate, 2_500_000)
        XCTAssertEqual(compact.audioBitrate, 96_000)
        XCTAssertEqual(compact.codec, "hevc")
        XCTAssertEqual(compact.duration, 10)
        XCTAssertEqual(compact.recipe["playbackRate"] as? Double, 1.6)
        let master = DesktopExport(width: 1080, height: 1920, fps: 30,
                                   settings: ["quality": "proRes", "format": "m4v", "targetMB": 12], duration: 3)
        XCTAssertEqual(master.bitrate, 147_000_000)
        XCTAssertEqual(master.audioBitrate, 320_000)
        XCTAssertEqual(master.codec, "prores")
        XCTAssertEqual(master.format, "mov")
        XCTAssertNil(master.targetMB)
        let limited = DesktopExport(width: 1080, height: 1920, fps: 30,
                                    settings: ["playbackRate": 4.0, "targetMB": 12.0], duration: 24)
        XCTAssertEqual(limited.playbackRate, 2)
        XCTAssertEqual(limited.bitrate, 7_688_000)
    }

    func testBatchSizeReflectsLayoutSpeedAudioAndEncoder() throws {
        let options: Fields = ["width": 1920, "height": 1080, "fps": 30,
                               "settings": ["quality": "compact", "playbackRate": 1.5]]
        var square = options
        square["width"] = 1080
        square["settings"] = ["quality": "proRes", "format": "mp4"]
        let args: Fields = ["choices": [options, square], "duration": 12.0, "hasAudio": false]
        let result = try DesktopExport.estimates(args)
        let profiles = try XCTUnwrap(result["profiles"] as? [Fields])
        XCTAssertEqual(profiles[0]["bytes"] as? Int64, 2_500_000)
        XCTAssertEqual(profiles[0]["duration"] as? Double, 8)
        XCTAssertEqual(profiles[1]["outputFormat"] as? String, "mov")
        XCTAssertEqual(profiles[1]["bytes"] as? Int64, 124_031_250)
        var withAudio = args
        withAudio["hasAudio"] = true
        let populated = try XCTUnwrap(DesktopExport.estimates(withAudio)["profiles"] as? [Fields])
        XCTAssertEqual(populated[0]["bytes"] as? Int64, 2_596_000)
        XCTAssertThrowsError(try DesktopExport.estimates(["duration": 12.0, "choices": [[String: Any]()] ]))
    }

    func testRecordingExportsIsIdempotentAndPreservesCaptureMetadata() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Export \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("project.blitzrecorder.json")
        let original: Fields = ["createdAt": "2026-03-19T13:12:34Z", "settings": ["framesPerSecond": 30], "exports": [["path": "unrelated.mov"]]]
        try JSONSerialization.data(withJSONObject: original).write(to: file)
        var args: Fields = ["directory": directory.path, "renderedRevision": 0, "width": 640, "height": 360, "framesPerSecond": 24, "duration": 8.0,
                            "settings": ["quality": "web"]]
        for name in ["export.mp4", "export-2.mp4", "export-2026-12-11-211020-67ac.mp4"] {
            args["name"] = name
            try Data(repeating: 3, count: 100).write(to: directory.appendingPathComponent(name))
            for _ in 0..<2 { _ = try DesktopProject(request: args).recordExport(args) }
        }
        let saved = try DesktopProject(request: args)
        let records = try XCTUnwrap(saved.state["exports"] as? [Fields])
        XCTAssertEqual(records.count, 4)
        XCTAssertEqual(records[0]["path"] as? String, "unrelated.mov")
        XCTAssertEqual((saved.state["settings"] as? Fields)?["framesPerSecond"] as? Int, 30)
        let metadata = try saved.metadata()
        XCTAssertEqual(metadata["created"] as? String, "2026-03-19T13:12:34Z")
        let variants = try XCTUnwrap(metadata["exports"] as? [Fields])
        XCTAssertEqual(variants.count, 3)
        XCTAssertTrue(variants.allSatisfy { $0["editRevision"] as? Int == 0 })
        XCTAssertTrue(variants.allSatisfy { $0["framesPerSecond"] as? Int == 24 && $0["quality"] as? String == "web" })
        args["name"] = "screen.mp4"
        XCTAssertThrowsError(try saved.recordExport(args))
    }
}
