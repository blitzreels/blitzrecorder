import BlitzRecorderDomain
import Foundation
import XCTest
@testable import DesktopBridge

final class AgentExportTests: XCTestCase {
    typealias Fixture = AgentEditingTests.Fixture
    private let manager = FileManager.default

    func testSnapshotPreservesOriginalsAndProtectsNames() throws {
        let fixture = try Fixture()
        defer { try? manager.removeItem(at: fixture.root) }
        let root = fixture.server().root
        let reserved = root.appendingPathComponent("demo-take.mp4")
        let bytes = Data(repeating: 19, count: 260)
        let project = try Data(contentsOf: fixture.file)
        try Data([1]).write(to: reserved)
        let renderer = AgentRenderer(root: root) { workspace in
            let snapshot = workspace.appendingPathComponent("take-agent")
            let document = try DesktopProject(request: ["directory": snapshot.path])
            XCTAssertEqual(document.revision, 2)
            XCTAssertEqual(try Data(contentsOf: snapshot.appendingPathComponent("screen.mp4")), Data([1]))
            XCTAssertFalse(self.manager.fileExists(atPath: snapshot.appendingPathComponent("export.mp4").path))
            try Data([2]).write(to: snapshot.appendingPathComponent(TakeFolderLayout.projectName))
            try bytes.write(to: snapshot.appendingPathComponent("export.mp4"))
        }
        let result = try renderer.export(.init(directory: fixture.folder.resolvingSymlinksInPath(), revision: 2,
                                               destination: root, title: "../../DeMo - Take"))
        XCTAssertEqual(result.lastPathComponent, "demo-take-2.mp4")
        XCTAssertEqual(try Data(contentsOf: result), bytes)
        XCTAssertEqual(try Data(contentsOf: reserved), Data([1]))
        XCTAssertEqual(try Data(contentsOf: fixture.file), project)
        XCTAssertFalse(try manager.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".BlitzRecorder-Render-") })
    }

    func testRejectsOutsideAndStaleProjects() throws {
        let fixture = try Fixture()
        defer { try? manager.removeItem(at: fixture.root) }
        let root = fixture.server().root
        let renderer = AgentRenderer(root: root) { _ in XCTFail("Unexpected render") }
        XCTAssertThrowsError(try AgentRenderer.destination((root, root.deletingLastPathComponent().path)))
        XCTAssertThrowsError(try AgentRenderer.destination((root, ".")))
        XCTAssertThrowsError(try AgentRenderer.destination((root, fixture.file.path)))
        #if !os(Windows)
        let link = root.appendingPathComponent("alias")
        try manager.createSymbolicLink(at: link, withDestinationURL: root.deletingLastPathComponent())
        XCTAssertThrowsError(try AgentRenderer.destination((root, link.path)))
        #endif
        XCTAssertThrowsError(try renderer.export(.init(directory: fixture.folder.resolvingSymlinksInPath(),
                                                       revision: 0, destination: root, title: "Test")))
    }

    func testQueueReportsFailedRendersAndRejectsDuplicateJobs() throws {
        let fixture = try Fixture()
        let root = fixture.server().root
        defer { try? manager.removeItem(at: fixture.root) }
        let wait = DispatchSemaphore(value: 0)
        let queue = AgentExports(AgentRenderer(root: root) { _ in
            _ = wait.wait(timeout: .now() + 10)
            throw DesktopError.invalid("Missing track")
        })
        let project = try XCTUnwrap(DesktopAgent.Project(fixture.folder.resolvingSymlinksInPath()))
        let requests: Fields = ["projectIds": ["test", "Test"]]
        XCTAssertThrowsError(try queue.start((requests, [])))
        let job = try queue.start((requests, [project]))
        let id = try XCTUnwrap(job["jobID"] as? String)
        XCTAssertEqual(job["projectCount"] as? Int, 1)
        XCTAssertThrowsError(try queue.start((requests, [project])))
        wait.signal()
        queue.wait()
        let result = try queue.status(["jobId": id])
        XCTAssertEqual(result["status"] as? String, "completed_with_errors")
        XCTAssertEqual((result["failed"] as? [Fields])?.first?["error"] as? String, "Missing track")
        XCTAssertTrue((result["completed"] as? [Fields])?.isEmpty == true)
        XCTAssertFalse(try manager.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".BlitzRecorder-Render-") })
    }
}
