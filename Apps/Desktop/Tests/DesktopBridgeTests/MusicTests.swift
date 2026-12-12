import Foundation
import XCTest
@testable import DesktopBridge

final class MusicTests: XCTestCase {
    let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,1,0,2,0,
                     128,187,0,0,0,238,2,0,4,0,16,0,100,97,116,97,4,0,0,0,2,0,3,0])

    func testOnlyLocalWaveFilesAreUsedInEdits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Music \(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = "music-\(UUID().uuidString).wav"
        let file = directory.appendingPathComponent(name)
        try wave.write(to: file)
        let request: Fields = ["directory": directory.path, "exporting": true]
        let track: Fields = ["file": name, "volume": 0.7]
        let style = try DesktopMusic.render(request, track: track)
        XCTAssertEqual(style["musicVolume"] as? Double, 0.7)
        XCTAssertEqual(style["musicFrames"] as? Int, 1)
        XCTAssertFalse(DesktopMusic.name("../\(name)"))
        XCTAssertThrowsError(try DesktopMusic.render(request, track: ["file": "audio.m4a"]))
        var root: Fields = ["editorState": ["backgroundMusicPath": "/Music/Original.mp3", "backgroundMusicBookmarkData": "sample"]]
        let changed: Fields = ["musicChanged": true, "music": track]
        try DesktopMusic.writeMacState(root: &root, extras: changed, previous: [:], directory: directory)
        XCTAssertEqual((root["editorState"] as? Fields)?["backgroundMusicVolume"] as? Double, 0.7)
        XCTAssertNil((root["editorState"] as? Fields)?["backgroundMusicBookmarkData"])
        try DesktopMusic.writeMacState(root: &root, extras: [:], previous: changed, directory: directory)
        XCTAssertEqual((root["editorState"] as? Fields)?["backgroundMusicBookmarkData"] as? String, "sample")
        try Data(wave.dropLast()).write(to: file)
        XCTAssertThrowsError(try DesktopMusic.render(request, track: track))
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try DesktopMusic.render(request, track: track))
        XCTAssertTrue(try DesktopMusic.render(request, track: ["file": name, "muted": true]).isEmpty)
        XCTAssertTrue(try DesktopMusic.render(["directory": directory.path], track: track).isEmpty)
    }
}
