import AppKit
import Foundation
import MCP
import XCTest
@testable import BlitzRecorderApp

final class BlitzRecorderMCPServerTests: XCTestCase {
    @MainActor
    func testClientIdentifiersCanInitializeAndSelfProbeDoesNotReplaceClientActivity() async throws {
        let suite = "MCPServer.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let server = BlitzRecorderMCPServer(coordinator: coordinator)

        for client in ["codex", "claude-code", "claude-desktop", "cursor", "vscode", "windsurf", "gemini", "blitzrecorder-settings"] {
            let initialize = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"\#(client)","version":"1"}}}"#))
            let info = try XCTUnwrap((initialize["result"] as? [String: Any])?["serverInfo"] as? [String: Any], "\(client): \(initialize)")
            XCTAssertEqual(info["name"] as? String, "blitzrecorder")
        }

        XCTAssertEqual(server.lastClientHandshake?.name, "gemini")

        let invalid = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":4,"method":"initialize","params":{"protocolVersion":5,"capabilities":{},"clientInfo":{"name":"broken-client","version":"1"}}}"#))
        XCTAssertNotNil(invalid["error"])
        XCTAssertEqual(server.lastClientHandshake?.name, "gemini")

        let list = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let tools = try XCTUnwrap((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }.filter { !$0.hasPrefix("debug_") },
                       ["projects_list", "project_get", "project_transcript", "project_mistakes", "project_edit",
                        "project_frame", "projects_export_as_is", "export_status",
                        "live_transcript", "live_notes", "list_scenes", "switch_scene", "update_scene",
                        "set_scene_background", "preview_scene"])

        let call = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"projects_list","arguments":{"limit":1}}}"#))
        let result = try XCTUnwrap(call["result"] as? [String: Any], "\(call)")
        XCTAssertNotEqual(result["isError"] as? Bool, true)
    }

    private struct Request {
        let server: BlitzRecorderMCPServer
        let body: String
    }

    @MainActor
    private func send(_ request: Request) async throws -> [String: Any] {
        let response = await request.server.respond(to: HTTPRequest(method: "POST", headers: [
            "Content-Type": "application/json",
            "Accept": "application/json",
            "Origin": "http://localhost:\(BlitzRecorderMCPServer.port)",
            "MCP-Protocol-Version": "2025-06-18",
        ], body: Data(request.body.utf8), path: BlitzRecorderMCPServer.endpoint))
        XCTAssertEqual(response.statusCode, 200)
        let data = try XCTUnwrap(response.bodyData)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @MainActor
    func testFrameToolRejectsInvalidArguments() async throws {
        let suite = "MCPFrameArguments.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let server = BlitzRecorderMCPServer(coordinator: coordinator)
        let id = UUID().uuidString
        for arguments in [
            #"{"projectId":"\#(id)","source":"microphone","timeSeconds":0}"#,
            #"{"projectId":"\#(id)","source":"screen","timeSeconds":-1}"#,
            #"{"projectId":"\#(id)","source":"screen","timeSeconds":"0"}"#,
            #"{"projectId":"\#(id)","source":"screen"}"#
        ] {
            let response = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"project_frame","arguments":\#(arguments)}}"#))
            let result = try XCTUnwrap(response["result"] as? [String: Any])
            XCTAssertEqual(result["isError"] as? Bool, true)
        }
    }

    @MainActor
    func testProjectMistakesAndProjectEditApplyCutsWithRevisionChecks() async throws {
        let suite = "MCPProjectEdit.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        coordinator.settings.outputDirectory = directory
        let store = TakeFileStore()
        let take = try store.createTake(settings: coordinator.settings)
        let project = try store.loadRecordingProject(at: take.projectURL)

        let transcript = RecordingTranscript(
            version: 1,
            id: UUID(),
            mediaPath: take.audioURL.path,
            generatedAt: Date(),
            duration: 6.0,
            confidence: 0.95,
            text: "et ils peuvent vraiment et ils peuvent vraiment bénéficier",
            suggestedTitle: nil,
            speakers: [.init(id: "s1", name: "Virgile", context: "")],
            segments: [.init(id: UUID(), speakerID: "s1", startTime: 0.2, endTime: 4.0, text: "et ils peuvent vraiment et ils peuvent vraiment bénéficier", confidence: 0.95)],
            words: [
                TranscriptWord(text: "et", startTime: 0.2, endTime: 0.4, confidence: 0.95, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "ils", startTime: 0.45, endTime: 0.7, confidence: 0.95, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "peuvent", startTime: 0.75, endTime: 1.1, confidence: 0.95, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "vraiment", startTime: 1.15, endTime: 1.6, confidence: 0.95, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "et", startTime: 1.9, endTime: 2.1, confidence: 0.95, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "ils", startTime: 2.15, endTime: 2.4, confidence: 0.95, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "peuvent", startTime: 2.45, endTime: 2.8, confidence: 0.95, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "vraiment", startTime: 2.85, endTime: 3.3, confidence: 0.95, speakerID: "s1", source: .microphone),
                TranscriptWord(text: "bénéficier", startTime: 3.35, endTime: 4.0, confidence: 0.95, speakerID: "s1", source: .microphone),
            ],
            speechRanges: nil,
            quality: nil
        )
        let artifactStore = TranscriptArtifactStore()
        try artifactStore.save(.init(transcript: transcript, locations: artifactStore.locations(for: project)))

        let server = BlitzRecorderMCPServer(coordinator: coordinator)
        let id = project.id.uuidString

        // 1. project_mistakes finds the inline retake
        let mistakesResp = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"project_mistakes","arguments":{"projectId":"\#(id)"}}}"#))
        let mistakesResult = try XCTUnwrap(mistakesResp["result"] as? [String: Any])
        XCTAssertNotEqual(mistakesResult["isError"] as? Bool, true)
        let mistakesStructured = try XCTUnwrap(mistakesResult["structuredContent"] as? [String: Any])
        let mistakeList = try XCTUnwrap(mistakesStructured["mistakes"] as? [[String: Any]])
        XCTAssertEqual(mistakeList.count, 1)
        XCTAssertEqual(mistakeList[0]["kind"] as? String, "retake")
        XCTAssertEqual(mistakeList[0]["alreadyCut"] as? Bool, false)

        // 2. dryRun previews remove_mistakes without mutating revision
        let dryRunResp = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"project_edit","arguments":{"projectId":"\#(id)","dryRun":true,"operations":[{"type":"remove_mistakes","kinds":["retake"]}]}}}"#))
        let dryRunStructured = try XCTUnwrap((dryRunResp["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        XCTAssertEqual(dryRunStructured["dryRun"] as? Bool, true)
        XCTAssertEqual(dryRunStructured["cutCount"] as? Int, 1)
        XCTAssertEqual(dryRunStructured["editRevision"] as? Int, project.editRevision)

        // 3. Real edit persists the cut and increments editRevision
        let applyResp = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"project_edit","arguments":{"projectId":"\#(id)","baseRevision":\#(project.editRevision),"operations":[{"type":"remove_mistakes","kinds":["retake"]},{"type":"cut_range","startSeconds":4.5,"endSeconds":5.5}]}}}"#))
        let applyResult = try XCTUnwrap(applyResp["result"] as? [String: Any])
        XCTAssertNotEqual(applyResult["isError"] as? Bool, true)
        let applyStructured = try XCTUnwrap(applyResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(applyStructured["cutCount"] as? Int, 2)
        let newRevision = try XCTUnwrap(applyStructured["editRevision"] as? Int)
        XCTAssertGreaterThan(newRevision, project.editRevision)

        // 4. Stale baseRevision is rejected
        let staleResp = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"project_edit","arguments":{"projectId":"\#(id)","baseRevision":\#(project.editRevision),"operations":[{"type":"restore_range","startSeconds":4.5,"endSeconds":5.5}]}}}"#))
        let staleResult = try XCTUnwrap(staleResp["result"] as? [String: Any])
        XCTAssertEqual(staleResult["isError"] as? Bool, true)
    }
}

extension BlitzRecorderMCPServerTests {
    @MainActor
    func testSceneToolsProtectLiveOutputAndKeepImportedArtworkLocalToOneScene() async throws {
        let suite = "MCPStudio.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let server = BlitzRecorderMCPServer(coordinator: coordinator)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        server.sceneViewModel = vm
        let original = try XCTUnwrap(vm.selectedSceneID)
        let pause = try XCTUnwrap(vm.currentScenes.first { $0.snapshot.selectedScenePreset == .pause })
        let switchRequest = Request(server: server, body: #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"switch_scene","arguments":{"sceneId":"\#(pause.id)"}}}"#)
        vm.isLiveOutputOn = true
        let denied = try await send(switchRequest)
        XCTAssertEqual((denied["result"] as? [String: Any])?["isError"] as? Bool, true)
        XCTAssertEqual(vm.selectedSceneID, original)
        vm.isLiveOutputOn = false
        let image = try XCTUnwrap(CanvasBackgroundStyle.graphite.appearance.renderCGImage(pixelWidth: 32, pixelHeight: 32))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: file)
        _ = try await send(.init(server: server, body: #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"set_scene_background","arguments":{"sceneId":"\#(pause.id)","path":"\#(file.path)","includesPauseTitle":true}}}"#))
        XCTAssertEqual(vm.selectedSceneID, original)
        XCTAssertNil(coordinator.settings.sceneArtwork)
        let saved = try XCTUnwrap(vm.currentScenes.first { $0.id == pause.id }?.snapshot.sceneArtwork)
        let url = try XCTUnwrap(saved.style.customImageURL)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNotEqual(url, file)
        _ = try await send(switchRequest)
        XCTAssertEqual(vm.selectedSceneID, pause.id)
        XCTAssertEqual(RecordingScene(settings: coordinator.settings).pauseMessage, "")
        let reopened = RecorderStudioConfiguration(defaults: defaults)
        XCTAssertEqual(reopened.settings.sceneArtwork, saved)
        reopened.selectScene(id: original)
        XCTAssertNil(reopened.settings.sceneArtwork)
        XCTAssertEqual(reopened.settings.canvasBackgroundStyle, .black)
        reopened.selectScene(id: pause.id)
        XCTAssertEqual(reopened.settings.sceneArtwork, saved)
        reopened.setPauseMessage("Back in a minute")
        XCTAssertEqual(RecordingScene(settings: reopened.settings).pauseMessage, "Back in a minute")
    }
}
