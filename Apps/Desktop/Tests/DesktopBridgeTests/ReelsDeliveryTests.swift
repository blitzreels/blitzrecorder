import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation
import XCTest
@testable import DesktopBridge

final class ReelsDeliveryTests: XCTestCase {
    private func sample(_ folder: URL) throws -> Fields {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project: Fields = ["id": UUID().uuidString, "version": 1, "editRevision": 6, "title": "Synthetic example",
                               "sources": [["role": "screen", "path": "screen.mp4"], ["role": "camera", "path": "camera.mp4"],
                                            ["role": "microphone", "path": "audio.m4a"]]]
        try JSONSerialization.data(withJSONObject: project).write(to: folder.appendingPathComponent("project.blitzrecorder.json"))
        for (number, name) in ["screen.mp4", "camera.mp4", "audio.m4a", "system-audio.m4a", "export.mp4"].enumerated() {
            try Data(repeating: UInt8(number), count: 100).write(to: folder.appendingPathComponent(name))
        }
        let scene = try DesktopBridge.object(ScenePreset.cameraInset.portableSnapshot(for: .horizontal))
        let changes: Fields = ["time": 0.6, "layout": ["cameraEnabled": false]]
        let levels: Fields = ["source": "Microphone", "volume": 0.0, "start": 2.4, "end": 2.8]
        let keys: [Fields] = [0.0, 0.5, 1.0, 3.0].map { (time: Double) -> Fields in
            ["time": time, "amount": time == 0.5 ? 0.5 : 0.0, "position": ["x": 0.1, "y": -0.2], "easing": "linear"]
        }
        let extras: Fields = ["segments": [changes], "systemAudioVolume": 0.0, "microphoneVolume": 0.7,
                              "zoomKeyframes": keys, "audioRegions": [levels]]
        let input = ["width": 640.0, "height": 360.0]
        return ["directory": folder.path, "scene": scene, "inputs": ["screen": input, "camera": input],
                "extras": extras, "title": "Test/project", "baseRevision": 6, "mode": "project",
                "keptRanges": [["takeStart": 0.0, "takeEnd": 1.0], ["takeStart": 2.0, "takeEnd": 3.0]]]
    }

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BlitzRecorder reel test \(UUID().uuidString)")
    }

    func testLayersKeepCutsAndZoomAndNeverSendMutedOrMaskedSources() throws {
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var request = try sample(folder)
        let plan = try ReelsPackage(request)
        XCTAssertEqual(plan.video.count, 3)
        XCTAssertEqual(plan.audio.count, 3)
        XCTAssertEqual(plan.assets.map(\.role), ["camera", "microphone", "screen"])
        let ids = Dictionary(uniqueKeysWithValues: plan.assets.map { ($0.role, UUID().uuidString) })
        let sent = try plan.manifest(organization: UUID().uuidString, ids: ids)
        let video = try XCTUnwrap(sent["video_segments"] as? [Fields])
        let layers = try XCTUnwrap(video[0]["layers"] as? [Fields])
        XCTAssertEqual(layers[0]["role"] as? String, "camera")
        XCTAssertEqual(layers[0]["layer_index"] as? Int, 0)
        XCTAssertEqual(layers[1]["media_asset_id"] as? String, ids["screen"])
        let zoom = try XCTUnwrap(layers[1]["zoom_keyframes"] as? [Fields])
        XCTAssertEqual(zoom[1]["scale"] as? Double, 2)
        XCTAssertEqual(video[2]["output_start_seconds"] as? Double, 1)
        XCTAssertEqual((video[2]["layers"] as? [Fields])?.first?["source_start_seconds"] as? Double, 2)
        XCTAssertEqual(plan.audio[2]["source_start_seconds"] as? Double, 2.8)
        let data = try JSONSerialization.data(withJSONObject: sent, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(folder.path))
        if let location = ProcessInfo.processInfo.environment["BR_REELS_MANIFEST_DIRECTORY"] {
            try data.write(to: URL(fileURLWithPath: location).appendingPathComponent("handoff-test.json"), options: .withoutOverwriting)
        }
        request["extras"] = ["masks": [["source": "screen"]]]
        XCTAssertThrowsError(try ReelsPackage(request))
        request["extras"] = ["browserPrivacy": ["options": ["enabled": true]]]
        XCTAssertThrowsError(try ReelsPackage(request))
        request["mode"] = "video"
        request["name"] = "screen.mp4"
        XCTAssertThrowsError(try ReelsPackage(request))
        request["name"] = "export.mp4"
        XCTAssertThrowsError(try ReelsPackage(request))
        request["width"] = 640
        request["height"] = 360
        request["framesPerSecond"] = 30
        request["duration"] = 3.0
        request["renderedRevision"] = 6
        _ = try DesktopProject(request: request).recordExport(request)
        XCTAssertEqual(try ReelsPackage(request).assets.map(\.role), ["video"])
        request["baseRevision"] = 5
        XCTAssertThrowsError(try ReelsPackage(request))
        try Data([2]).write(to: folder.appendingPathComponent("audio.m4a"))
        XCTAssertThrowsError(try plan.validate())
    }

    func testDesktopBridgeRequiresReviewAndCanOpenTheFinishedTransfer() throws {
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var input = try sample(folder)
        let service = ReelsTestServer()
        let vault = ReelsTestVault()
        var opened: URL?
        let connection = ReelsConnection(service: service, vault: vault) { url in
            if url.host == "blitzreels.com" { opened = url }
            else { try service.open(url) }
        }
        let controller = DesktopReels(connection: connection, receipts: .init(folder: folder.appendingPathComponent("Receipts")))
        func run(_ action: String) throws -> Fields {
            input["action"] = action
            var status = try controller.handle(input)
            let timeout = Date().addingTimeInterval(6)
            while status["busy"] as? Bool == true && Date() < timeout {
                Thread.sleep(forTimeInterval: 0.01)
                status = try controller.handle(["action": "status"])
            }
            XCTAssertNotEqual(status["busy"] as? Bool, true)
            XCTAssertFalse(String(describing: status).contains("test_access"))
            XCTAssertFalse(String(describing: status).contains("test_refresh"))
            return status
        }
        XCTAssertEqual((try run("plan")["tracks"] as? [Fields])?.count, 3)
        XCTAssertNil(try run("restore")["account"])
        let account = try XCTUnwrap(try run("connect")["account"] as? Fields)
        XCTAssertEqual(account["selected"] as? String, service.workspace)
        input["workspace"] = service.workspace
        _ = try run("select")
        let unconfirmed = try run("send")
        XCTAssertEqual(unconfirmed["phase"] as? String, "failed")
        XCTAssertTrue((unconfirmed["message"] as? String)?.contains("Review the original") == true)
        XCTAssertThrowsError(try run("open"))
        let projectID = UUID().uuidString
        service.handler = { query in
            if query.path.hasSuffix("/init") {
                return ["upload_url": "https://bucket.r2.cloudflarestorage.com/test", "storage_key": UUID().uuidString]
            }
            if query.path.hasSuffix("/finalize") { return ["id": UUID().uuidString, "processing_status": "ready"] }
            XCTAssertTrue(query.path.hasSuffix("/handoff"))
            return ["project_id": projectID]
        }
        var names = Set<String>()
        service.put = { file in
            names.insert(file.source.lastPathComponent)
            file.progress(1)
        }
        input["confirmedOriginals"] = true
        let sent = try run("send")
        XCTAssertEqual(sent["phase"] as? String, "sent", sent["message"] as? String ?? "")
        XCTAssertNotNil(sent["url"])
        XCTAssertNil(opened)
        _ = try run("open")
        XCTAssertEqual(opened?.path, "/dashboard/projects/\(projectID)")
        XCTAssertEqual(names, ["screen.mp4","camera.mp4","audio.m4a"])
        XCTAssertNil(try run("disconnect")["account"])
        XCTAssertTrue(service.revoked)
        XCTAssertNil(vault.item)
        XCTAssertThrowsError(try run("open"))
    }

    func testResumeAfterPutDoesNotRepeatUploadOrConfuseWorkspaces() throws {
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = try sample(folder)
        let package = try ReelsPackage(request)
        let service = ReelsTestServer()
        let access = ReelsConnection(service: service, vault: ReelsTestVault(), openURL: service.open)
        try access.connect(interactive: true, preferred: nil, cancelled: { false })
        let destination = try ReelsDestination(connection: access, workspace: service.workspace)
        XCTAssertThrowsError(try ReelsDestination(connection: access, workspace: "different"))
        let folderURL = folder.appendingPathComponent("Receipts")
        let receipts = ReelsReceiptStore(folder: folderURL)
        let project = UUID().uuidString
        var attempts: [String: String] = [:]
        var uploads = 0
        var stopOnce = true
        var projects = Set<String>()
        service.handler = { query in
            let body = query.body ?? [:]
            if query.path.hasPrefix("api/blitzrecorder/media/"), query.body == nil {
                let name = String(query.path.dropFirst("api/blitzrecorder/media/".count))
                return ["id": String(name.prefix(36))]
            }
            XCTAssertEqual(body["organization_id"] as? String, service.workspace)
            let key = try XCTUnwrap(query.key)
            if query.path.hasSuffix("projects/handoff") {
                XCTAssertEqual((body["video_segments"] as? [Fields])?.count, 3)
                projects.insert(key)
                return ["project_id": project]
            }
            let name = try XCTUnwrap(body["file_name"] as? String)
            if query.path.hasSuffix("/init") {
                attempts[name] = key
                return ["upload_url": "https://bucket.r2.cloudflarestorage.com/test", "storage_key": "test-key"]
            }
            XCTAssertEqual(attempts[name], key)
            XCTAssertTrue(query.path.hasSuffix("/finalize"))
            XCTAssertEqual(body["storage_key"] as? String, "test-key")
            if stopOnce { stopOnce = false; throw DesktopError.invalid("Offline") }
            return ["id": UUID().uuidString, "processing_status": "ready"]
        }
        service.put = { file in
            XCTAssertEqual(file.size, 100)
            XCTAssertTrue(["audio/mp4", "video/mp4"].contains(file.type))
            file.progress(1)
            uploads += 1
        }
        let job = ReelsDelivery(connection: access, destination: destination, receipts: receipts, cancelled: { false },
                                progress: { _, fraction in XCTAssertTrue((0...1).contains(fraction)) })
        XCTAssertThrowsError(try job.run(package))
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(try job.run(package).path, "/dashboard/projects/\(project)")
        XCTAssertEqual(uploads, 3)
        _ = try job.run(package)
        XCTAssertEqual(uploads, 3)
        XCTAssertEqual(projects.count, 1)
        let files = try FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("https://") || text.contains("test_access") || text.contains("test_refresh"))
        }
        var finished = request
        finished["mode"] = "video"
        finished["name"] = "export.mp4"
        let link = try job.run(ReelsPackage(finished))
        XCTAssertEqual(link.path, "/dashboard/create")
        XCTAssertTrue(link.absoluteString.contains(service.workspace))
        XCTAssertEqual(uploads, 4)
    }
}
