import Foundation
import XCTest
@testable import DesktopBridge

final class AgentTests: XCTestCase {
    private func parse(_ raw: String?) throws -> Fields {
        let data = Data(try XCTUnwrap(raw).utf8)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? Fields)
    }

    private func content(_ response: Fields) throws -> Fields {
        let content = try XCTUnwrap((response["content"] as? [Fields])?.first)
        return try parse(content["text"] as? String)
    }

    func testReadOnlyHandshakeAndErrors() throws {
        let server = DesktopAgent((folder: FileManager.default.temporaryDirectory.path, frame: { _ in Data() }, editor: nil))
        XCTAssertNil(server.reply(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        let request = #"{"jsonrpc":"2.0","id":"abc","method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#
        let hello = try parse(server.reply(request))
        XCTAssertEqual(hello["id"] as? String, "abc")
        XCTAssertEqual((hello["result"] as? Fields)?["protocolVersion"] as? String, "2025-03-26")
        let capabilities = try parse(server.reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let items = try XCTUnwrap((capabilities["result"] as? Fields)?["tools"] as? [Fields])
        XCTAssertEqual(items.count, 5)
        for item in items { XCTAssertEqual((item["annotations"] as? Fields)?["readOnlyHint"] as? Bool, true) }
        let rejected = try parse(server.reply(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"project_edit"}}"#))
        XCTAssertEqual((rejected["error"] as? Fields)?["code"] as? Int, -32602)
        XCTAssertNotNil(try parse(server.reply("no JSON"))["error"])
    }

    func testExplicitLibraryScopeAndFrames() throws {
        let fm = FileManager.default
        let outer = fm.temporaryDirectory.appendingPathComponent("Agent Test \(UUID())", isDirectory: true)
        let root = outer.appendingPathComponent("Library", isDirectory: true)
        let folder = root.appendingPathComponent("project-1", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outer) }
        let file = folder.appendingPathComponent("screen.mp4")
        try Data([1]).write(to: file)
        try Data(#"{"id":"sample","title":"Review","createdAt":"2026-03-04T12:20:30Z"}"#.utf8)
            .write(to: folder.appendingPathComponent("project.blitzrecorder.json"))
        let source = outer.appendingPathComponent("private", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data([2]).write(to: source.appendingPathComponent("camera.mp4"))
        #if !os(Windows)
        try fm.createSymbolicLink(at: root.appendingPathComponent("outside"), withDestinationURL: source)
        #endif
        let server = DesktopAgent((folder: root.path, frame: { frame in
            XCTAssertTrue(frame.path.hasSuffix("screen.mp4"))
            XCTAssertEqual(frame.seconds, 1)
            return Data([0xff, 0xd8, 0xff, 0xd9])
        }, editor: nil))
        let all = try content(server.call(name: "projects_list", arguments: [:]))
        XCTAssertEqual(all["total"] as? Int, 1)
        XCTAssertEqual((all["projects"] as? [Fields])?.first?["projectId"] as? String, "sample")
        let matches = try content(server.call(name: "projects_list", arguments: ["query": "rev", "hasTranscript": false]))
        XCTAssertEqual(matches["total"] as? Int, 1)
        let filtered = try content(server.call(name: "projects_list", arguments: ["recordedAfter": "2026-06-01T00:00:00Z"]))
        XCTAssertEqual(filtered["total"] as? Int, 0)
        let details = try content(server.call(name: "project_get", arguments: ["projectId": "sample"]))
        XCTAssertEqual(details["sources"] as? [String], ["screen"])
        XCTAssertThrowsError(try server.call(name: "project_get", arguments: ["projectId": "../private"]))
        XCTAssertThrowsError(try server.call(name: "project_transcript", arguments: ["projectId": "sample"]))
        var request: Fields = ["projectId": "sample", "source": "screen", "timeSeconds": 1.0]
        let image = try server.call(name: "project_frame", arguments: request)
        XCTAssertEqual((image["content"] as? [Fields])?.first?["mimeType"] as? String, "image/jpeg")
        request["source"] = "../private/camera"
        XCTAssertThrowsError(try server.call(name: "project_frame", arguments: request))
        #if !os(Windows)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("camera.mp4"), withDestinationURL: source.appendingPathComponent("camera.mp4"))
        XCTAssertThrowsError(try server.call(name: "project_get", arguments: ["projectId": "sample"]))
        #endif
    }
}
