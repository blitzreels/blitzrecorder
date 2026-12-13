import Foundation
import XCTest
@testable import DesktopBridge

final class LibraryLocationTests: XCTestCase {
    let manager = FileManager.default

    private func sample(_ folder: URL) throws {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"sources":[{"role":"screen","path":"screen.mp4"}],"version":1}"#.utf8)
            .write(to: folder.appendingPathComponent("project.blitzrecorder.json"))
        try Data([1, 2, 3]).write(to: folder.appendingPathComponent("screen.mp4"))
    }

    func testAddingALibraryDoesNotMoveMediaOrGrantAccessToAnUnlistedFolder() throws {
        let home = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: home) }
        let current = home.appendingPathComponent("My recordings")
        let disk = home.appendingPathComponent("External SSD")
        let mobile = disk.appendingPathComponent("BlitzRecorder")
        let take = mobile.appendingPathComponent("BlitzRecorder Source Takes/Été")
        let direct = current.appendingPathComponent("take-1")
        let elsewhere = home.appendingPathComponent("Private")
        let side = elsewhere.appendingPathComponent("take-private")
        for folder in [take, direct, side] { try sample(folder) }
        let config = home.appendingPathComponent("Settings/Libraries.json")
        let db = DesktopLocations(file: config)
        var request: Fields = ["root": current.path, "action": "review", "useLibraries": true]
        let discovered = try db.handle(request, search: [mobile, mobile, current])
        XCTAssertEqual((discovered["suggestions"] as? [Fields])?.count, 1)
        XCTAssertEqual((discovered["locations"] as? [Fields])?.first?["count"] as? Int, 1)
        XCTAssertEqual((try DesktopLibrary.list(request, locations: db)["items"] as? [Fields])?.count, 1)
        request["action"] = "include"
        request["folder"] = elsewhere.path
        XCTAssertThrowsError(try db.handle(request, search: [mobile]))
        request["folder"] = mobile.path
        let result = try db.handle(request, search: [mobile])
        XCTAssertEqual((result["suggestions"] as? [Fields])?.count, 0)
        XCTAssertEqual((result["locations"] as? [Fields])?.count, 2)
        let restarted = DesktopLocations(file: config)
        let items = try XCTUnwrap(try DesktopLibrary.list(request, locations: restarted)["items"] as? [Fields])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual((try DesktopLibrary.list(["root": current.path], locations: restarted)["items"] as? [Fields])?.count, 1)
        request["action"] = "add"
        let duplicate = try restarted.handle(request, search: [])
        XCTAssertEqual((duplicate["locations"] as? [Fields])?.count, 2)
        request["action"] = "trash"
        request["items"] = [direct.path, take.path, side.path]
        let moved = try db.trash(request)
        XCTAssertEqual((moved["errors"] as? [String])?.count, 1)
        XCTAssertTrue(manager.fileExists(atPath: side.path))
        XCTAssertFalse(manager.fileExists(atPath: take.path))
        request["action"] = "list"
        let trash = try XCTUnwrap(try restarted.trash(request)["items"] as? [Fields])
        XCTAssertEqual(trash.count, 2)
        request["action"] = "restore"
        request["items"] = trash.compactMap { $0["id"] as? String }
        XCTAssertEqual((try restarted.trash(request)["items"] as? [Fields])?.count, 2)
        XCTAssertTrue(manager.fileExists(atPath: take.path))
        let disconnected = home.appendingPathComponent("Offline")
        try manager.moveItem(at: disk, to: disconnected)
        request["action"] = "review"
        let offline = try XCTUnwrap(try restarted.handle(request, search: [])["locations"] as? [Fields])
        XCTAssertEqual(offline.last?["connected"] as? Bool, false)
        XCTAssertNil(offline.last?["count"])
        XCTAssertEqual((try DesktopLibrary.list(request, locations: restarted)["items"] as? [Fields])?.count, 1)
        XCTAssertFalse(manager.fileExists(atPath: disk.path))
        try manager.moveItem(at: disconnected, to: disk)
        XCTAssertEqual((try DesktopLibrary.list(request, locations: restarted)["items"] as? [Fields])?.count, 2)
        request["action"] = "remove"
        _ = try db.handle(request, search: [])
        XCTAssertEqual((try DesktopLibrary.list(request, locations: restarted)["items"] as? [Fields])?.count, 1)
        XCTAssertTrue(manager.fileExists(atPath: take.path))
        request["folder"] = current.path
        XCTAssertThrowsError(try db.handle(request, search: []))
    }
}
