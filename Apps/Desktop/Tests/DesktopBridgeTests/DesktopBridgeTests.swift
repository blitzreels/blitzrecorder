import Foundation
import XCTest
@testable import DesktopBridge

final class DesktopBridgeTests: XCTestCase {
    private func call(_ request: Fields) throws -> Fields {
        let input = try JSONSerialization.data(withJSONObject: request)
        let reply = DesktopBridge.handleJSON(String(decoding: input, as: UTF8.self))
        let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? Fields)
        guard let payload = result["payload"] as? Fields else {
            throw DesktopError.invalid(result["error"] as? String ?? "Missing result")
        }
        return payload
    }

    private func preset(_ name: String) throws -> Fields {
        try call(["command": "applyPreset", "preset": name, "layout": "YouTube 16:9"])
    }

    func testSharedSceneResolution() throws {
        let scene = try preset("Camera Inset")
        let cameraOnly = try preset("Webcam Fullscreen")
        let args: Fields = ["command": "resolveDesktopScene", "scene": scene,
                            "inputs": ["screen": ["width": 1080, "height": 1920]],
                            "extras": ["segments": [["time": 2.5, "layout": cameraOnly]], "microphoneVolume": 0]]
        let render = try call(args)
        XCTAssertLessThan(try XCTUnwrap(render["screenW"] as? Double), 0.4)
        XCTAssertEqual(render["microphoneVolume"] as? Double, 0)
        let segments = try XCTUnwrap(render["segments"] as? [Fields])
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments.last?["time"] as? Double, 2.5)
        XCTAssertEqual((segments.last?["style"] as? Fields)?["screenEnabled"] as? Bool, false)
    }

    func testEditingKeepsProjectDataAndReadsLegacySettings() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("Édit \(UUID())", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let project = directory.appendingPathComponent("project.blitzrecorder.json")
        let initial: Fields = ["linuxEditor": ["notes": "legacy"], "settings": ["canvasPadding": 0.2],
                               "edits": ["markers": [1]], "future": true, "version": 1, "sources": []]
        try JSONSerialization.data(withJSONObject: initial).write(to: project)
        try Data([1]).write(to: directory.appendingPathComponent("export.mp4"))
        let request: Fields = ["directory": directory.path, "command": "desktopMetadata"]
        let original = try call(request)
        XCTAssertEqual((original["exports"] as? [Fields])?.first?["bytes"] as? Int, 1)
        XCTAssertEqual((original["extras"] as? Fields)?["notes"] as? String, "legacy")
        XCTAssertEqual((original["original"] as? Fields)?["canvasPadding"] as? Double, 0.2)
        var save: Fields = ["directory": directory.path, "command": "saveDesktopEdit", "scene": try preset("Camera Inset"),
                            "cuts": [], "extras": ["notes": "A / B"]]
        _ = try call(save)
        _ = try call(["command": "renameRecording", "directory": directory.path, "title": "  Été "])
        let data = try Data(contentsOf: project)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? Fields)
        XCTAssertEqual(root["title"] as? String, "Été")
        XCTAssertEqual(root["future"] as? Bool, true)
        XCTAssertEqual((root["edits"] as? Fields)?["markers"] as? [Int], [1])
        XCTAssertNil(root["linuxEditor"])
        XCTAssertNotNil(root["studioScene"])
        XCTAssertEqual((try call(request)["extras"] as? Fields)?["notes"] as? String, "A / B")
        save["captions"] = ["invalid": true]
        XCTAssertThrowsError(try call(save))
        XCTAssertEqual(data, try Data(contentsOf: project))
    }
}
