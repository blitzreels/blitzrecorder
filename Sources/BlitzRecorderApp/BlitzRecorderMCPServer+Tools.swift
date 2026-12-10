import Foundation
import MCP

extension BlitzRecorderMCPServer {
    struct ToolCall {
        let parameters: CallTool.Parameters
        let service: MCPProjectService
    }

    nonisolated static func callTool(_ call: ToolCall) async -> CallTool.Result {
        let arguments = call.parameters.arguments
        let projectService = call.service
        do {
            switch call.parameters.name {
            case "projects_list":
                let request = try Self.projectListRequest(arguments)
                return try await Self.result(projectService.listProjects(request))
            case "project_get":
                let projectID = try Self.projectID(arguments)
                return try await Self.result(projectService.projectDetails(projectID: projectID))
            case "project_transcript":
                let projectID = try Self.projectID(arguments)
                return try await Self.result(projectService.transcript(.init(projectID: projectID)))
            case "project_mistakes":
                let request = try Self.mistakesRequest(arguments)
                return try await Self.result(projectService.mistakes(request))
            case "project_edit":
                let request = try Self.projectEditRequest(arguments)
                return try await Self.result(projectService.editProject(request))
            case "project_frame":
                let frame = try await projectService.frame(Self.frameRequest(arguments))
                let result = try Self.result(frame.metadata)
                return .init(
                    content: result.content + [.image(
                        data: frame.jpeg.base64EncodedString(), mimeType: "image/jpeg", annotations: nil, _meta: nil
                    )],
                    structuredContent: result.structuredContent,
                    isError: false
                )
            case "projects_export_as_is":
                let request = try Self.exportStartRequest(arguments)
                return try await Self.result(projectService.startExport(request))
            case "live_transcript":
                let minutes = arguments?["lastMinutes"].flatMap { value -> Double? in
                    if case .double(let number) = value { return number }
                    if case .int(let number) = value { return Double(number) }
                    return nil
                }
                return try await Self.result(MainActor.run { LiveTranscriptResponse(LiveCallSession.shared, minutes) })
            case "live_notes":
                return try await Self.result(MainActor.run { LiveNotesResponse(LiveCallSession.shared) })
            case "export_status":
                let jobID = try Self.jobID(arguments)
                return try await Self.result(projectService.exportStatus(jobID: jobID))
            default:
                return Self.errorResult("Unknown BlitzRecorder tool: \(call.parameters.name).")
            }
        } catch {
            return Self.errorResult(error.localizedDescription)
        }
    }

    nonisolated private static let readOnlyAnnotations = Tool.Annotations(
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
    )

    nonisolated private static let projectIDInputSchema: Value = .object([
        "type": "object",
        "properties": .object([
            "projectId": .object([
                "type": "string",
                "description": "Project UUID returned by projects_list.",
            ]),
        ]),
        "required": ["projectId"],
        "additionalProperties": false,
    ])

    nonisolated static let tools: [Tool] = [
        Tool(
            name: "projects_list",
            title: "List BlitzRecorder projects",
            description: "List local BlitzRecorder projects with transcript and export availability.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "query": .object([
                        "type": "string",
                        "description": "Optional case-insensitive title search.",
                    ]),
                    "recordedAfter": .object([
                        "type": "string",
                        "format": "date-time",
                        "description": "Include projects recorded at or after this ISO-8601 timestamp.",
                    ]),
                    "recordedBefore": .object([
                        "type": "string",
                        "format": "date-time",
                        "description": "Include projects recorded before this ISO-8601 timestamp.",
                    ]),
                    "hasTranscript": .object([
                        "type": "boolean",
                        "description": "Optionally filter by saved transcript availability.",
                    ]),
                    "limit": .object([
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 200,
                        "default": 50,
                        "description": "Maximum projects to return.",
                    ]),
                    "offset": .object([
                        "type": "integer",
                        "minimum": 0,
                        "default": 0,
                        "description": "Number of matching projects to skip.",
                    ]),
                ]),
                "additionalProperties": false,
            ]),
            annotations: readOnlyAnnotations
        ),
        Tool(
            name: "project_get",
            title: "Inspect a BlitzRecorder project",
            description: "Inspect source readiness, saved export recipe, and prior exports for one project.",
            inputSchema: projectIDInputSchema,
            annotations: readOnlyAnnotations
        ),
        Tool(
            name: "project_transcript",
            title: "Inspect a project transcript",
            description: "Read the saved local transcript for one BlitzRecorder project.",
            inputSchema: projectIDInputSchema,
            annotations: readOnlyAnnotations
        ),
        Tool(
            name: "project_mistakes",
            title: "Detect mistakes and retakes",
            description: "Detect repeated takes (prefix, mid-sentence tail-to-head, and inline restarts), filler words, and wordless sounds from a project's saved transcript. Set deepAudioScan=true to run an isolated chunked audio pass (zero cross-chunk Whisper conditioning) that catches Whisper-collapsed retakes.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "projectId": .object([
                        "type": "string",
                        "description": "Project UUID returned by projects_list.",
                    ]),
                    "deepAudioScan": .object([
                        "type": "boolean",
                        "default": false,
                        "description": "Run isolated chunked audio transcription to catch Whisper-collapsed retakes.",
                    ]),
                    "language": .object([
                        "type": "string",
                        "enum": ["auto", "fr", "en"],
                        "description": "Optional spoken language hint for deepAudioScan.",
                    ]),
                    "vocabulary": .object([
                        "type": "array",
                        "items": .object(["type": "string"]),
                        "description": "Optional proper nouns/terms (e.g. BlitzReels, Affonso, Uneed) for deepAudioScan.",
                    ]),
                ]),
                "required": ["projectId"],
                "additionalProperties": false,
            ]),
            annotations: readOnlyAnnotations
        ),
        Tool(
            name: "project_edit",
            title: "Edit a BlitzRecorder project timeline",
            description: "Apply atomic, revision-checked timeline edits (cut_range, restore_range, remove_mistakes, remove_pauses) to a local BlitzRecorder project. Supports dryRun to preview cuts before saving.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "projectId": .object([
                        "type": "string",
                        "description": "Project UUID returned by projects_list.",
                    ]),
                    "baseRevision": .object([
                        "type": "integer",
                        "minimum": 0,
                        "description": "Optional expected editRevision from project_get to prevent overwriting newer editor edits.",
                    ]),
                    "dryRun": .object([
                        "type": "boolean",
                        "default": false,
                        "description": "Preview the resulting cuts without saving to disk.",
                    ]),
                    "operations": .object([
                        "type": "array",
                        "minItems": 1,
                        "items": .object([
                            "type": "object",
                            "properties": .object([
                                "type": .object([
                                    "type": "string",
                                    "enum": ["cut_range", "restore_range", "remove_mistakes", "remove_pauses"],
                                ]),
                                "startSeconds": .object(["type": "number", "minimum": 0]),
                                "endSeconds": .object(["type": "number", "minimum": 0]),
                                "kind": .object(["type": "string", "enum": ["manual", "silence"]]),
                                "kinds": .object([
                                    "type": "array",
                                    "items": .object(["type": "string", "enum": ["retake", "filler", "sound"]]),
                                ]),
                                "deepAudioScan": .object(["type": "boolean", "default": false]),
                                "language": .object(["type": "string", "enum": ["auto", "fr", "en"]]),
                                "vocabulary": .object([
                                    "type": "array",
                                    "items": .object(["type": "string"]),
                                ]),
                                "minimumSilenceSeconds": .object(["type": "number", "minimum": 0.1]),
                                "thresholdDB": .object(["type": "number"]),
                                "paddingBefore": .object(["type": "number", "minimum": 0]),
                                "paddingAfter": .object(["type": "number", "minimum": 0]),
                            ]),
                            "required": ["type"],
                            "additionalProperties": false,
                        ]),
                    ]),
                ]),
                "required": ["projectId", "operations"],
                "additionalProperties": false,
            ]),
            annotations: .init(
                readOnlyHint: false,
                destructiveHint: false,
                idempotentHint: false,
                openWorldHint: false
            )
        ),
        Tool(
            name: "project_frame",
            title: "Inspect a recorded video frame",
            description: "Return a JPEG frame from a project's screen, camera or camera-angle track (camera-2, camera-3), "
                + "without opening the app UI. "
                + "timeSeconds uses the original project timeline, matching project_transcript before saved cuts. "
                + "This is original source footage, not the edited composition. Use project_get to find available tracks.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "projectId": .object(["type": "string", "description": "Project UUID from projects_list."]),
                    "source": .object([
                        "type": "string",
                        "pattern": "^(screen|camera(-([2-9]|[1-9][0-9]+))?)$",
                        "description": "screen, camera, or a camera angle such as camera-2. project_get lists the roles.",
                    ]),
                    "timeSeconds": .object(["type": "number", "minimum": 0]),
                ]),
                "required": ["projectId", "source", "timeSeconds"],
                "additionalProperties": false,
            ]),
            annotations: readOnlyAnnotations
        ),
        Tool(
            name: "projects_export_as_is",
            title: "Export projects as MP4",
            description: "Queue unchanged BlitzRecorder projects for sequential MP4 export.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "projectIds": .object([
                        "type": "array",
                        "items": .object(["type": "string"]),
                        "minItems": 1,
                        "description": "Project UUIDs returned by projects_list.",
                    ]),
                    "outputDirectory": .object([
                        "type": "string",
                        "description": "Optional absolute output directory. It must be the configured export folder or one of its subfolders.",
                    ]),
                ]),
                "required": ["projectIds"],
                "additionalProperties": false,
            ]),
            annotations: .init(
                readOnlyHint: false,
                destructiveHint: false,
                idempotentHint: false,
                openWorldHint: false
            )
        ),
        Tool(
            name: "export_status",
            title: "Check export status",
            description: "Check progress and output paths for a BlitzRecorder MCP export job.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "jobId": .object([
                        "type": "string",
                        "description": "Export job UUID returned by projects_export_as_is.",
                    ]),
                ]),
                "required": ["jobId"],
                "additionalProperties": false,
            ]),
            annotations: readOnlyAnnotations
        ),
        Tool(
            name: "live_transcript",
            title: "Read the call being recorded",
            description: "Transcript of the take being recorded right now (or the last one), about 15 seconds behind. "
                + "\"You\" is the microphone, \"Call\" is the other side. Times are minutes into the take.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "lastMinutes": .object([
                        "type": "number",
                        "minimum": 0.5,
                        "description": "Only return lines from the last few minutes.",
                    ]),
                ]),
                "additionalProperties": false,
            ]),
            annotations: readOnlyAnnotations
        ),
        Tool(
            name: "live_notes",
            title: "Read running notes of the call",
            description: "Running summary, decisions, to-dos and open questions of the take being recorded, "
                + "the moments the user marked, what was on screen (app, window, visible text and links) and when, "
                + "and once recording stops a recap with a follow-up email.",
            inputSchema: .object(["type": "object", "properties": .object([:]), "additionalProperties": false]),
            annotations: readOnlyAnnotations
        ),
    ]

    private struct ArgumentRequest {
        let key: String
        let arguments: [String: Value]?
    }

    nonisolated private static func projectListRequest(
        _ arguments: [String: Value]?
    ) throws -> MCPProjectListRequest {
        let query = try optionalString(.init(key: "query", arguments: arguments))
        let recordedAfter = try optionalDate(.init(key: "recordedAfter", arguments: arguments))
        let recordedBefore = try optionalDate(.init(key: "recordedBefore", arguments: arguments))
        if let recordedAfter, let recordedBefore, recordedAfter >= recordedBefore {
            throw MCPToolArgumentError.invalid("recordedAfter must be earlier than recordedBefore.")
        }
        let hasTranscript = try optionalBool(.init(key: "hasTranscript", arguments: arguments))
        let limit = try optionalInt(.init(key: "limit", arguments: arguments)) ?? 50
        let offset = try optionalInt(.init(key: "offset", arguments: arguments)) ?? 0
        guard (1...200).contains(limit) else {
            throw MCPToolArgumentError.invalid("limit must be between 1 and 200.")
        }
        guard offset >= 0 else {
            throw MCPToolArgumentError.invalid("offset must be zero or greater.")
        }
        return MCPProjectListRequest(
            query: query?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            recordedAfter: recordedAfter,
            recordedBefore: recordedBefore,
            hasTranscript: hasTranscript,
            limit: limit,
            offset: offset
        )
    }

    nonisolated private static func projectID(_ arguments: [String: Value]?) throws -> UUID {
        try uuid(.init(key: "projectId", arguments: arguments))
    }

    nonisolated private static func parseTranscriptionLanguage(_ raw: String?) throws -> TranscriptionLanguage {
        guard let raw else { return .automatic }
        switch raw.lowercased() {
        case "auto", "automatic": return .automatic
        case "fr", "french": return .french
        case "en", "english": return .english
        default:
            throw MCPToolArgumentError.invalid("language must be auto, fr, or en.")
        }
    }

    nonisolated private static func parseVocabulary(_ value: Value?) throws -> [String] {
        guard let value else { return [] }
        guard case .array(let array) = value else {
            throw MCPToolArgumentError.invalid("vocabulary must be an array of strings.")
        }
        return try array.map { item in
            guard let text = item.stringValue else {
                throw MCPToolArgumentError.invalid("vocabulary entries must be strings.")
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    nonisolated private static func mistakesRequest(_ arguments: [String: Value]?) throws -> MCPProjectMistakesRequest {
        let projectID = try projectID(arguments)
        let deepAudioScan = try optionalBool(.init(key: "deepAudioScan", arguments: arguments)) ?? false
        let language = try parseTranscriptionLanguage(try optionalString(.init(key: "language", arguments: arguments)))
        let vocabulary = try parseVocabulary(arguments?["vocabulary"])
        return MCPProjectMistakesRequest(
            projectID: projectID,
            deepAudioScan: deepAudioScan,
            language: language,
            vocabularyTerms: vocabulary
        )
    }

    nonisolated private static func frameRequest(_ arguments: [String: Value]?) throws -> MCPProjectFrameRequest {
        let projectID = try projectID(arguments)
        guard let rawSource = arguments?["source"]?.stringValue,
              let source = MCPProjectFrameSource(rawValue: rawSource) else {
            throw MCPToolArgumentError.invalid("source must be screen, camera, or a camera angle such as camera-2.")
        }
        let time: Double
        switch arguments?["timeSeconds"] {
        case .int(let value): time = Double(value)
        case .double(let value): time = value
        default: throw MCPProjectFrameError.invalidTime
        }
        guard time.isFinite, time >= 0 else { throw MCPProjectFrameError.invalidTime }
        return .init(projectID: projectID, source: source, timeSeconds: time)
    }

    nonisolated private static func jobID(_ arguments: [String: Value]?) throws -> UUID {
        try uuid(.init(key: "jobId", arguments: arguments))
    }

    nonisolated private static func projectIDs(_ arguments: [String: Value]?) throws -> [UUID] {
        guard let values = arguments?["projectIds"]?.arrayValue, !values.isEmpty else {
            throw MCPToolArgumentError.invalid("projectIds must contain at least one project UUID.")
        }
        return try values.map { value in
            guard let rawValue = value.stringValue, let id = UUID(uuidString: rawValue) else {
                throw MCPToolArgumentError.invalid("projectIds contains an invalid UUID.")
            }
            return id
        }
    }

    nonisolated private static func projectEditRequest(
        _ arguments: [String: Value]?
    ) throws -> MCPProjectEditRequest {
        let projectID = try Self.projectID(arguments)
        let baseRevision = try optionalInt(.init(key: "baseRevision", arguments: arguments))
        let dryRun = try optionalBool(.init(key: "dryRun", arguments: arguments)) ?? false
        guard case .array(let rawOps) = arguments?["operations"], !rawOps.isEmpty else {
            throw MCPToolArgumentError.invalid("operations must be a non-empty array.")
        }
        let operations: [MCPProjectEditOperation] = try rawOps.map { item in
            guard case .object(let dict) = item, let type = dict["type"]?.stringValue else {
                throw MCPToolArgumentError.invalid("Each operation must be an object with a string type.")
            }
            switch type {
            case "cut_range":
                guard let start = numberValue(dict["startSeconds"]),
                      let end = numberValue(dict["endSeconds"]) else {
                    throw MCPToolArgumentError.invalid("cut_range requires numeric startSeconds and endSeconds.")
                }
                let kindRaw = dict["kind"]?.stringValue ?? "manual"
                guard let kind = TimelineCutKind(rawValue: kindRaw) else {
                    throw MCPToolArgumentError.invalid("cut_range kind must be manual or silence.")
                }
                return .cutRange(startSeconds: start, endSeconds: end, kind: kind)
            case "restore_range":
                guard let start = numberValue(dict["startSeconds"]),
                      let end = numberValue(dict["endSeconds"]) else {
                    throw MCPToolArgumentError.invalid("restore_range requires numeric startSeconds and endSeconds.")
                }
                return .restoreRange(startSeconds: start, endSeconds: end)
            case "remove_mistakes":
                var parsedKinds: [Mistake.Kind] = []
                if let rawKinds = dict["kinds"] {
                    guard case .array(let array) = rawKinds else {
                        throw MCPToolArgumentError.invalid("remove_mistakes kinds must be an array.")
                    }
                    for value in array {
                        switch value.stringValue {
                        case "retake": parsedKinds.append(.retake)
                        case "filler": parsedKinds.append(.filler)
                        case "sound": parsedKinds.append(.sound)
                        default:
                            throw MCPToolArgumentError.invalid("Invalid mistake kind: \(value.stringValue ?? "unknown").")
                        }
                    }
                }
                let deepAudioScan = dict["deepAudioScan"]?.boolValue ?? false
                let language = try parseTranscriptionLanguage(dict["language"]?.stringValue)
                let vocabulary = try parseVocabulary(dict["vocabulary"])
                return .removeMistakes(
                    kinds: parsedKinds,
                    deepAudioScan: deepAudioScan,
                    language: language,
                    vocabularyTerms: vocabulary
                )
            case "remove_pauses":
                return .removePauses(
                    minimumSilenceSeconds: dict["minimumSilenceSeconds"].flatMap(numberValue),
                    thresholdDB: dict["thresholdDB"].flatMap(numberValue),
                    paddingBefore: dict["paddingBefore"].flatMap(numberValue),
                    paddingAfter: dict["paddingAfter"].flatMap(numberValue)
                )
            default:
                throw MCPToolArgumentError.invalid("Unsupported edit operation type: \(type).")
            }
        }
        return MCPProjectEditRequest(
            projectID: projectID,
            baseRevision: baseRevision,
            dryRun: dryRun,
            operations: operations
        )
    }

    nonisolated private static func numberValue(_ value: Value?) -> Double? {
        guard let value else { return nil }
        if case .double(let number) = value { return number }
        if case .int(let number) = value { return Double(number) }
        return nil
    }

    nonisolated private static func exportStartRequest(
        _ arguments: [String: Value]?
    ) throws -> MCPExportStartRequest {
        let projectIDs = try projectIDs(arguments)
        let outputDirectoryPath = try optionalString(.init(
            key: "outputDirectory",
            arguments: arguments
        ))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let outputDirectoryPath, !outputDirectoryPath.isEmpty else {
            return MCPExportStartRequest(projectIDs: projectIDs, outputDirectory: nil)
        }
        guard outputDirectoryPath.hasPrefix("/") else {
            throw MCPToolArgumentError.invalid("outputDirectory must be an absolute path.")
        }
        return MCPExportStartRequest(
            projectIDs: projectIDs,
            outputDirectory: URL(fileURLWithPath: outputDirectoryPath, isDirectory: true)
        )
    }

    nonisolated private static func uuid(_ request: ArgumentRequest) throws -> UUID {
        guard let rawValue = request.arguments?[request.key]?.stringValue,
              let id = UUID(uuidString: rawValue) else {
            throw MCPToolArgumentError.invalid("\(request.key) must be a valid UUID.")
        }
        return id
    }

    nonisolated private static func optionalString(
        _ request: ArgumentRequest
    ) throws -> String? {
        guard let value = request.arguments?[request.key] else { return nil }
        guard let string = value.stringValue else {
            throw MCPToolArgumentError.invalid("\(request.key) must be a string.")
        }
        return string
    }

    nonisolated private static func optionalBool(
        _ request: ArgumentRequest
    ) throws -> Bool? {
        guard let value = request.arguments?[request.key] else { return nil }
        guard let bool = value.boolValue else {
            throw MCPToolArgumentError.invalid("\(request.key) must be a boolean.")
        }
        return bool
    }

    nonisolated private static func optionalInt(
        _ request: ArgumentRequest
    ) throws -> Int? {
        guard let value = request.arguments?[request.key] else { return nil }
        guard let int = value.intValue else {
            throw MCPToolArgumentError.invalid("\(request.key) must be an integer.")
        }
        return int
    }

    nonisolated private static func optionalDate(
        _ request: ArgumentRequest
    ) throws -> Date? {
        guard let rawValue = try optionalString(request) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: rawValue) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: rawValue) else {
            throw MCPToolArgumentError.invalid("\(request.key) must be an ISO-8601 timestamp.")
        }
        return date
    }

    nonisolated private static func result<Output: Codable>(_ output: Output) throws -> CallTool.Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(output)
        let text = String(decoding: data, as: UTF8.self)
        let structuredContent = try JSONDecoder().decode(Value.self, from: data)
        return CallTool.Result(
            content: [.text(text: text, annotations: nil, _meta: nil)],
            structuredContent: Optional.some(structuredContent),
            isError: false
        )
    }

    nonisolated static func errorResult(_ message: String) -> CallTool.Result {
        .init(
            content: [.text(text: message, annotations: nil, _meta: nil)],
            isError: true
        )
    }
}

extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private enum MCPToolArgumentError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message):
            return message
        }
    }
}

struct LiveTranscriptResponse: Codable {
    let recording: Bool
    let language: String?
    let transcript: String
    let lineCount: Int

    @MainActor
    init(_ session: LiveCallSession, _ lastMinutes: Double?) {
        recording = session.status == .listening
        language = session.language
        transcript = session.transcriptText(lastMinutes: lastMinutes)
        lineCount = session.lines.count
    }
}

struct LiveNotesResponse: Codable {
    let recording: Bool
    let notes: LiveCallNotes
    let recap: LiveCallRecap?
    let markedMoments: [String]
    let screen: [String]

    @MainActor
    init(_ session: LiveCallSession) {
        recording = session.status == .listening
        notes = session.notes
        recap = session.recap
        markedMoments = session.marks.map {
            "[\(LiveCallSession.timestamp($0.time))] \($0.title ?? "Marked moment")" + ($0.summary.map { ": \($0)" } ?? "")
        }
        screen = session.screenMoments.map {
            LiveCallSession.text($0) + ($0.links.isEmpty ? "" : " (\($0.links.joined(separator: ", ")))")
        }
    }
}

