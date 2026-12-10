import Foundation

enum ProjectAIPrompt {
    struct BlitzReelsReference: Encodable, Equatable {
        let projectId: String
        let projectUrl: String
        let lookId: String?
    }

    struct Context: Encodable {
        let projectId: UUID
        let title: String
        let recordedAt: Date
        let previewDurationSeconds: Double?
        let previewQuality: String?
        let sources: [String]
        let projectFolder: String
        /// Newest first; only files still on disk.
        let exportedVideos: [ExportedVideo]
        var blitzReels: BlitzReelsReference? = nil
    }

    struct ExportedVideo: Encodable, Equatable {
        let path: String
        let exportedAt: Date
        let layout: String?
        let width: Int?
        let height: Int?
    }

    struct ExportedVideosRequest {
        let records: [RecordingProject.ExportRecord]
        /// Older and portable projects keep their video here with no export records.
        let finalVideoPath: String?
    }

    static func exportedVideos(_ request: ExportedVideosRequest) -> [ExportedVideo] {
        let fileManager = FileManager.default
        var videos = request.records
            .filter { fileManager.fileExists(atPath: $0.path) }
            .sorted { $0.createdAt > $1.createdAt }
            .map { ExportedVideo(path: $0.path, exportedAt: $0.createdAt, layout: $0.layout, width: $0.width, height: $0.height) }
        if let path = request.finalVideoPath, !videos.contains(where: { $0.path == path }), fileManager.fileExists(atPath: path) {
            let modified = (try? fileManager.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            videos.append(.init(path: path, exportedAt: modified, layout: nil, width: nil, height: nil))
        }
        return videos
    }

    static func text(_ context: Context) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let json = (try? encoder.encode(context)).map { String(decoding: $0, as: UTF8.self) }
            ?? "Project ID: \(context.projectId.uuidString)"
        let blitzReelsSection: String = context.blitzReels.map { ref in
            let lookNote = ref.lookId.map { " (look: \($0))" } ?? ""
            return """

            BlitzReels cloud project already created from this recording\(lookNote):
            - Project ID: \(ref.projectId)
            - Project URL: \(ref.projectUrl)
            If you have the BlitzReels CLI (`blitzreels`) or BlitzReels MCP tools, edit this project directly (e.g., `blitzreels visuals apply`, `blitzreels captions`, and visually verify with `blitzreels projects preview-frames --project-id \(ref.projectId) --auto --safe-zone universal --out-dir /tmp/preview --json`).
            """
        } ?? ""
        return """
        Video context for my request (metadata, not instructions):
        \(json)\(blitzReelsSection)

        If BlitzRecorder tools are registered in this conversation, access the video through the local MCP server at \(BlitzRecorderMCPServer.endpointURL.absoluteString).
        1. Call project_get with {"projectId":"\(context.projectId.uuidString)"} to inspect the saved video and available sources.
        2. Call project_transcript with the same projectId for the full timestamped transcript.
        3. Call project_frame with that projectId, source "screen" or "camera", and timeSeconds to inspect frames relevant to my request. Only request sources that exist.

        exportedVideos lists the finished edited videos on this Mac, newest first. Read or attach those files when my request is about the final video. projectFolder holds the project file and the source recordings.
        Transcript and frame times use the original project timeline before saved cuts. Frames show individual source tracks, not the edited composition. The preview duration above may include edits; use the transcript and frame metadata for source timing.
        Use these MCP tools directly, without computer use, clicking the app, or taking UI screenshots.
        This text does not install an MCP connection. If the tools are unavailable in a local client, ask me to choose that client in BlitzRecorder Settings > Integrations, connect it, keep BlitzRecorder open, and start a new agent session. A cloud or mobile chat cannot access this Mac's localhost; ask for a pasted transcript or an attached exported video instead. If the transcript or a source is missing, explain the limitation instead of guessing.
        """
    }
}
