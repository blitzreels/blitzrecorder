import Foundation
import XCTest
@testable import BlitzRecorderApp

final class DetectedAIClientsTests: XCTestCase {
    @MainActor
    func testDetectsOnlyInstalledAppsAndPrioritizesConnectedMCPClient() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("blitzrecorder-ai-clients-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let claudeApp = tempDir.appendingPathComponent("Claude.app", isDirectory: true)
        let cursorApp = tempDir.appendingPathComponent("Cursor.app", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cursorApp, withIntermediateDirectories: true)

        let detected = DetectedAIClients.installed(
            preferredClientName: "cursor-mcp",
            applicationDirectories: [tempDir]
        )

        XCTAssertTrue(detected.contains(where: { $0.id == "claude" && $0.appURL.path == claudeApp.path }))
        XCTAssertTrue(detected.contains(where: { $0.id == "cursor" && $0.appURL.path == cursorApp.path }))
        XCTAssertEqual(detected.first?.id, "cursor")
        XCTAssertEqual(detected.first?.isRecentlyConnected, true)
    }

    func testProjectAIPromptIncludesBlitzReelsContextWhenPresent() {
        let projectId = UUID()
        let prompt = ProjectAIPrompt.text(.init(
            projectId: projectId,
            title: "Launch Demo",
            recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
            previewDurationSeconds: 42,
            previewQuality: "1080p",
            sources: ["camera", "screen"],
            projectFolder: "/tmp/launch-demo",
            exportedVideos: [],
            blitzReels: .init(
                projectId: "proj_123",
                projectUrl: "https://blitzreels.com/dashboard/projects/proj_123",
                lookId: "house"
            )
        ))

        XCTAssertTrue(prompt.contains("proj_123"))
        XCTAssertTrue(prompt.contains("https://blitzreels.com/dashboard/projects/proj_123"))
        XCTAssertTrue(prompt.contains("look: house"))
        XCTAssertTrue(prompt.contains("blitzreels projects preview-frames --project-id proj_123 --auto --safe-zone universal"))
    }
}
