import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation
import XCTest
@testable import DesktopBridge

final class AgentEditingTests: XCTestCase {
    struct Fixture {
        let root: URL
        let folder: URL
        let file: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("Agent edit \(UUID())", isDirectory: true)
            folder = root.appendingPathComponent("Desktop", isDirectory: true)
            file = folder.appendingPathComponent(TakeFolderLayout.projectName)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["screen.mp4", "audio.m4a"] {
                try Data([1]).write(to: folder.appendingPathComponent(name))
            }
            try Data(#"{"id":"test","editRevision":2,"title":"Recording","cuts":[],"other":{"keep":"value"}}"#.utf8)
                .write(to: file)
        }

        func document() throws -> DesktopProject {
            try DesktopProject(request: ["directory": folder.path])
        }

        func server() -> DesktopAgent {
            DesktopAgent((folder: root.path, frame: { _ in Data() }, editor: (duration: { _ in 5 }, levels: { _ in
                (0..<100).map { (30..<70).contains($0) ? -70 : -16 }
            })))
        }

        func call(_ arguments: Fields) throws -> Fields {
            var fields = arguments
            fields["projectId"] = "test"
            let reply = try server().call(name: "project_edit", arguments: fields)
            let summary = try XCTUnwrap((reply["content"] as? [Fields])?.first?["text"] as? String)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(summary.utf8)) as? Fields)
        }
    }

    private let cut: Fields = ["type": "cut_range", "startSeconds": 0.25, "endSeconds": 2.75]
    private let restore: Fields = ["type": "restore_range", "startSeconds": 0.5, "endSeconds": 2.0]

    func testAtomicEditsAndRestoringInteriorRange() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let original = try Data(contentsOf: fixture.file)
        let preview = try fixture.call(["operations": [cut, restore], "baseRevision": 2, "dryRun": true])
        XCTAssertEqual(preview["cutCount"] as? Int, 2)
        XCTAssertEqual(preview["editRevision"] as? Int, 2)
        XCTAssertEqual(preview["removedSeconds"] as? Double, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.file), original)
        let result = try fixture.call(["operations": [cut, restore], "baseRevision": 2])
        XCTAssertEqual(result["editRevision"] as? Int, 3)
        let project = try fixture.document()
        let cuts: [TimelineCut] = try DesktopBridge.decode(project.state["cuts"])
        let opened = try StudioBridge.openTake(at: fixture.folder)
        XCTAssertEqual(opened.take.cuts, cuts)
        XCTAssertEqual(cuts.map(\.start), [0.25, 2])
        XCTAssertEqual(cuts.map(\.end), [0.5, 2.75])
        XCTAssertEqual(Set(cuts.map(\.id)).count, 2)
        XCTAssertEqual((project.state["other"] as? Fields)?["keep"] as? String, "value")
        XCTAssertThrowsError(try fixture.call(["operations": [restore], "baseRevision": 2]))
        XCTAssertEqual(try fixture.document().revision, 3)
    }

    func testNoPartialSaveOrSilentFallbackToWrite() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let before = try Data(contentsOf: fixture.file)
        let failures: [Fields] = [
            ["type": "restore_range", "startSeconds": -1, "endSeconds": 2],
            ["type": "cut_range", "startSeconds": 0.0, "endSeconds": 5],
            ["type": "cut_range", "startSeconds": 4.0, "endSeconds": 9],
            ["type": "remove_pauses", "thresholdDB": 30],
            ["type": "remove_mistakes", "deepAudioScan": true],
            ["type": "remove_mistakes", "kinds": ["sound"]]
        ]
        for operation in failures {
            XCTAssertThrowsError(try fixture.call(["operations": [cut, operation]]))
        }
        XCTAssertThrowsError(try fixture.call(["operations": [cut], "dryRun": "true"]))
        XCTAssertThrowsError(try fixture.call(["operations": [cut], "baseRevision": true]))
        XCTAssertThrowsError(try fixture.call(["operations": [cut], "directory": "/tmp"]))
        XCTAssertEqual(try Data(contentsOf: fixture.file), before)
    }

    func testEditorAndAgentCannotOverwriteEachOther() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let stale = try fixture.document()
        _ = try fixture.call(["operations": [cut]])
        XCTAssertThrowsError(try stale.rename(["title": "Overwritten"]))
        let current = try fixture.document()
        let take = try StudioBridge.loadTakeSummary(at: fixture.folder)
        let request: Fields = ["userEdit": true, "baseRevision": 2, "scene": try DesktopBridge.object(take.scene),
                               "cuts": [], "extras": [:] as Fields]
        XCTAssertThrowsError(try current.save(request))
        var fresh = request
        fresh["baseRevision"] = 3
        XCTAssertEqual(try current.save(fresh)["editRevision"] as? Int, 4)
        XCTAssertEqual(try fixture.document().revision, 4)
        XCTAssertEqual(try fixture.document().state["title"] as? String, "Recording")
    }

    func testPauseDetectionAndTranscriptMistakes() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let remove: Fields = ["type": "remove_pauses", "paddingBefore": 0.1, "paddingAfter": 0.25]
        let preview = try fixture.call(["operations": [remove], "dryRun": true])
        XCTAssertEqual(preview["cutCount"] as? Int, 1)
        XCTAssertEqual(try XCTUnwrap(preview["removedSeconds"] as? Double), 1.65, accuracy: 0.01)
        let transcript = RecordingTranscript(
            version: 1, id: UUID(), mediaPath: "audio.m4a", generatedAt: Date(), duration: 5, confidence: 1,
            text: "Well um okay", suggestedTitle: nil, speakers: [], segments: [],
            words: [.init(text: "Well", startTime: 0.1, endTime: 0.45, confidence: 1),
                    .init(text: "um", startTime: 0.48, endTime: 0.76, confidence: 1),
                    .init(text: "okay", startTime: 0.8, endTime: 1.0, confidence: 1)]
        )
        try TakeJSON.write(transcript, to: fixture.folder.appendingPathComponent(TakeFolderLayout.transcriptName))
        let mistakes: Fields = ["type": "remove_mistakes", "kinds": ["filler"]]
        let changes = try fixture.call(["operations": [mistakes, mistakes]])
        let cuts = try XCTUnwrap(changes["cuts"] as? [Fields])
        XCTAssertEqual(cuts.count, 1)
        XCTAssertEqual(cuts.first?["startSeconds"] as? Double, 0.48)
        XCTAssertEqual(cuts.first?["endSeconds"] as? Double, 0.76)
    }
}
