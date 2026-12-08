#if DEBUG
import Foundation

/// Debug-build check of Send to BlitzReels: connect through the browser, read the account, send an exported MP4.
@MainActor
extension MCPDebugCameraService {
    struct BlitzReelsRequest {
        let action: String
        let projectPath: String?
        let filePath: String?
    }

    struct BlitzReelsReport: Codable {
        let hasCredential: Bool
        let accountEmail: String?
        let workspaces: [String]
        let selectedWorkspace: String?
        let isWorking: Bool
        let status: String
        let createURL: String?
        let sendableFiles: [String]
    }

    func blitzReels(_ request: BlitzReelsRequest) async throws -> BlitzReelsReport {
        let handoff = BlitzReelsHandoffController.shared
        var files: [URL] = []
        switch request.action {
        case "status":
            break
        case "restore":
            await handoff.restoreConnection()
        case "connect":
            handoff.connect()
            try await waitWhileWorking(handoff, seconds: 240)
        case "send":
            guard let coordinator, let projectPath = request.projectPath else { throw Failure.unavailable }
            guard !handoff.isWorking else { throw Failure.busy("sending another video to BlitzReels") }
            let project = try TakeFileStore().loadRecordingProject(at: URL(fileURLWithPath: projectPath))
            files = BlitzReelsExportFiles.files(project)
            let file = request.filePath.map { URL(fileURLWithPath: $0) } ?? files.first
            guard let file else { throw Failure.timedOut("finding an exported MP4 in \(projectPath)") }
            handoff.send(.init(fileURL: file, project: project, settings: coordinator.settings))
            try await waitWhileWorking(handoff, seconds: 1800)
        default:
            throw Failure.timedOut("action must be status, restore, connect or send")
        }
        let connection = handoff.connection
        return BlitzReelsReport(
            hasCredential: connection.hasCredential,
            accountEmail: connection.account?.user.email,
            workspaces: connection.account?.workspaces.map { "\($0.name) (\($0.plan ?? "no plan"))" } ?? [],
            selectedWorkspace: connection.selectedWorkspace?.name,
            isWorking: handoff.isWorking,
            status: handoff.status,
            createURL: handoff.createURL?.absoluteString,
            sendableFiles: files.map(\.path)
        )
    }

    private func waitWhileWorking(_ handoff: BlitzReelsHandoffController, seconds: Double) async throws {
        try await Task.sleep(for: .milliseconds(300))
        let deadline = Date().addingTimeInterval(seconds)
        while handoff.isWorking, Date() < deadline {
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}
#endif
