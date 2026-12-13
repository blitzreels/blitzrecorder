import Foundation
import XCTest
@testable import DesktopBridge

final class SpeechModelTests: XCTestCase {
    let model = SpeechModel(id: "test", name: "Test", detail: "", filename: "speech test.bin", size: 3,
                            digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    func testInstalledFileRequiresBothLengthAndContentAndCanBeRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Model é " + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let models = SpeechModels(folder: folder, models: [model])
        let target = folder.appendingPathComponent(model.filename)
        func ready() throws -> Bool {
            let result = try models.handle(["action": "list"])
            return try XCTUnwrap((result["models"] as? [Fields])?.first?["installed"] as? Bool)
        }
        let request: Fields = ["model": model.id]
        XCTAssertFalse(try ready())
        XCTAssertThrowsError(try models.plan(request))
        try Data("ab".utf8).write(to: target)
        XCTAssertFalse(try ready())
        XCTAssertThrowsError(try models.plan(request))
        try Data("abd".utf8).write(to: target)
        XCTAssertThrowsError(try models.plan(request))
        try Data("abc".utf8).write(to: target)
        XCTAssertTrue(try ready())
        XCTAssertEqual(try models.plan(request)["modelPath"] as? String, target.path)
        XCTAssertNil(try models.plan(["model": "base"])["modelPath"])
        XCTAssertThrowsError(try models.handle(["action": "remove", "model": "../file"]))
        XCTAssertThrowsError(try models.plan(["model": "ftp://unknown.invalid"]))
        _ = try models.handle(["action": "remove", "model": model.id])
        XCTAssertFalse(try ready())
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testDownloadWhenRequested() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["BR_SPEECH_TEST_DIRECTORY"] else {
            throw XCTSkip("Set BR_SPEECH_TEST_DIRECTORY to exercise an optional model download.")
        }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let id = environment["BR_SPEECH_TEST_MODEL"] ?? "whisperLargeTurbo"
        let catalog = SpeechModel.models + [.notes]
        let models = SpeechModels(folder: folder, models: catalog)
        let request: Fields = ["model": id, "action": "install"]
        func status() throws -> Fields {
            let result = try models.handle(["action": "list"])
            return try XCTUnwrap((result["models"] as? [Fields])?.first { $0["id"] as? String == id })
        }
        if try status()["installed"] as? Bool != true {
            _ = try models.handle(request)
            _ = try models.handle(["model": id, "action": "cancel"])
            XCTAssertNil(try status()["received"])
            _ = try models.handle(request)
        }
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            let info = try status()
            if let message = info["error"] as? String { XCTFail(message); return }
            if info["installed"] as? Bool == true { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let path = try XCTUnwrap(try models.plan(["model": id])["modelPath"] as? String)
        try XCTUnwrap(catalog.first { $0.id == id }).verify(URL(fileURLWithPath: path))
    }
}
