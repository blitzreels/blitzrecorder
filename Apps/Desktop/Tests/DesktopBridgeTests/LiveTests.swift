import BlitzRecorderEngine
import Foundation
import XCTest
@testable import DesktopBridge

final class LiveTests: XCTestCase {
    let source = TranscriptWord.Source.microphone

    func testSplitAudioTracksAndPauseClock() throws {
        var track = LiveAudio(source: source)
        let signal = [Int16](repeating: 545, count: 48_000 * 2 * 13)
        let pcm = signal.withUnsafeBytes { Data($0) }
        XCTAssertTrue(try track.receive(.init(source: source, start: 5, pcm: pcm.prefix(4))).isEmpty)
        let windows = try track.receive(.init(source: source, start: 5 + 1.0 / 48000, pcm: pcm.dropFirst(4)))
        XCTAssertEqual(windows.map(\.start), [5, 9.75])
        XCTAssertEqual(windows.map(\.fresh), [5, 11])
        XCTAssertEqual(windows.map(\.end), [11, 17])
        XCTAssertEqual(windows[0].samples.last, 545)
        XCTAssertEqual(windows[0].wav.count, 192_044)
        let beforePause = try track.receive(.init(source: source, start: 22, pcm: pcm.prefix(96000)))
        XCTAssertEqual(beforePause.first?.end, 18)
        XCTAssertEqual(track.drain().first?.end, 22.5)
        XCTAssertTrue(track.drain().isEmpty)
        XCTAssertTrue(try track.receive(.init(source: source, start: 23, pcm: Data(count: 6 * 192000))).isEmpty)
        XCTAssertThrowsError(try track.receive(.init(source: .systemAudio, start: 0, pcm: Data())))
        XCTAssertThrowsError(try track.receive(.init(source: source, start: 0, pcm: Data(count: 3))))
    }

    func testCallEchoAndMarkedTranscript() throws {
        var doc = LiveDocument()
        let text = "Sarah will send the logo tomorrow."
        doc.append([.init(source: .microphone, start: 0.3, end: 3, text: text),
                    .init(source: .systemAudio, start: 0.6, end: 3, text: text),
                    .init(source: .microphone, start: 90, end: 91, text: "Thanks.")])
        XCTAssertEqual(doc.lines.count, 2)
        XCTAssertTrue(doc.addMark(2))
        XCTAssertFalse(doc.addMark(4))
        doc.nameMarks()
        XCTAssertEqual(doc.marks.first?.title, text)
        XCTAssertEqual(doc.transcript(1), "[1:30] You: Thanks.")
        XCTAssertTrue(doc.transcript(nil).contains("Call: " + text))
        XCTAssertTrue(doc.markdown.contains("[0:02] " + text))
    }

    func testSessionAndAgentRespectScreenConsent() throws {
        let root = try LiveTool.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = LiveSession(root: root)
        let agent = DesktopAgent((folder: root.path, frame: { _ in Data() }, editor: nil))
        func content(_ name: String) throws -> Fields {
            let response = try agent.call(name: name, arguments: [:])
            let text = try XCTUnwrap((response["content"] as? [Fields])?.first?["text"] as? String)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Fields)
        }
        let take = root.appendingPathComponent("take-fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: take, withIntermediateDirectories: false)
        var call: Fields = ["directory": take.path, "action": "start", "language": "en", "listens": true]
        XCTAssertThrowsError(try session.handle(call))
        let marker = take.appendingPathComponent(".blitzrecorder-recording")
        try Data().write(to: marker)
        let initial = try session.handle(call)
        XCTAssertEqual((initial["document"] as? Fields)?["recording"] as? Bool, true)
        XCTAssertThrowsError(try session.handle(call))
        XCTAssertEqual(try content("live_transcript")["recording"] as? Bool, true)
        call["action"] = "mark"
        call["time"] = 0.2
        call["text"] = "Do not retain this"
        call["image"] = Data([0xff, 0xd8, 0xff, 0xd9]).base64EncodedString()
        _ = try session.handle(call)
        let live = try content("live_notes")
        XCTAssertEqual(live["markedMoments"] as? [String], ["[0:00] Marked moment"])
        XCTAssertEqual(live["screen"] as? [String], [])
        let saved = try XCTUnwrap(LiveDocument.read(take))
        XCTAssertNil(saved.marks.first?.screenshot)
        let storage = take.appendingPathComponent("live-notes.md")
        XCTAssertFalse(try String(contentsOf: storage, encoding: .utf8).contains("Do not retain"))
        call["action"] = "end"
        _ = try session.handle(call)
        try FileManager.default.removeItem(at: marker)
        try Data("{}".utf8).write(to: take.appendingPathComponent("project.blitzrecorder.json"))
        XCTAssertEqual(try content("live_transcript")["recording"] as? Bool, false)
        XCTAssertEqual(try LiveDocument.read(take)?.recording, false)
    }

    func testScreenshotRetentionAndTraversal() throws {
        let folder = try LiveTool.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var doc = LiveDocument(recording: true, takeDirectory: folder.path)
        let image = Data([0xff, 0xd8, 0xff, 0xd9]).base64EncodedString()
        let moment: Fields = ["action": "mark", "time": 9.5, "image": image, "text": "Read https://example.com/on-screen"]
        XCTAssertTrue(try doc.observe((moment, true)))
        XCTAssertFalse(try doc.observe((moment, true)))
        XCTAssertEqual(doc.screenMoments.first?.links, ["https://example.com/on-screen"])
        let screenshot = try XCTUnwrap(doc.marks.first?.screenshot)
        XCTAssertEqual(try LiveDocument.thumbnail(["directory": folder.path, "image": screenshot])["jpeg"] as? String, image)
        XCTAssertThrowsError(try LiveDocument.thumbnail(["directory": folder.path, "image": "live-notes/../mark-9.jpg"]))
        #if !os(Windows)
        let link = folder.appendingPathComponent("live-notes/mark-22.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent(screenshot))
        XCTAssertThrowsError(try LiveDocument.thumbnail(["directory": folder.path, "image": "live-notes/mark-22.jpg"]))
        #endif
    }

    func testOnDeviceNotes() throws {
        let env = ProcessInfo.processInfo.environment
        guard let exe = env["BR_NOTES_TEST_TOOL"], let model = env["BR_NOTES_TEST_MODEL"] else {
            throw XCTSkip("Set BR_NOTES_TEST_TOOL and BR_NOTES_TEST_MODEL to use local model files.")
        }
        let sentences = [
            "The project team agreed to ship the blue design on Friday.",
            "Sarah will send the logo tomorrow.",
            "The budget is still open.",
            "Can we get approval by Wednesday?"
        ]
        let lines = sentences.enumerated().map {
            LiveDocument.Line(source: source, start: Double($0.offset) * 5, end: Double($0.offset + 1) * 5, text: $0.element)
        }
        let doc = LiveDocument(language: "en", lines: lines)
        let request = LiveWriter.Request(document: doc, question: nil, executable: URL(fileURLWithPath: exe),
                                         model: URL(fileURLWithPath: model), progress: nil)
        guard case let .notes(value) = try LiveWriter.write(request) else { return XCTFail("No notes") }
        print(value.markdown)
        XCTAssertTrue(value.actionItems.contains { $0.contains(sentences[1]) })
        XCTAssertFalse(value.followUpEmail?.isEmpty ?? true)
        guard case let .answer(answer) = try LiveWriter.write(.init(document: doc, question: "Who will send the logo?",
            executable: request.executable, model: request.model, progress: nil)) else { return XCTFail("No answer") }
        print(answer)
        XCTAssertTrue(answer.contains("Sarah"))
    }
}
