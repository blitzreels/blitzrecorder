import AppKit
import ImageIO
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
    ] + sceneTools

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


extension BlitzRecorderMCPServer {
    nonisolated static let sceneTools: [Tool] = {
        let id: Value = .object(["type": "string", "format": "uuid"])
        let flag: Value = .object(["type": "boolean", "description": "Set true only for an explicitly requested change during live output or recording."])
        let target: Value = .object(["type": "object", "properties": .object([
            "sceneId": id, "phase": .object(["type": "number", "minimum": 0, "maximum": 1,
                                             "description": "Position within the loop. 0 and 1 are the same frame."])
        ]),
                                     "required": ["sceneId"], "additionalProperties": false])
        let frame: Value = .object(["type": "array", "items": .object(["type": "number"]), "minItems": 4, "maxItems": 4])
        return [
            Tool(name: "list_scenes", description: "List saved scenes for every format and check active studio output.",
                 inputSchema: .object(["type": "object", "properties": .object([:]), "additionalProperties": false]),
                 annotations: readOnlyAnnotations),
            Tool(name: "switch_scene", description: "Select a scene in the current format. This can change the picture on air.",
                 inputSchema: .object(["type": "object", "properties": .object(["sceneId": id, "allowLive": flag]),
                                       "required": ["sceneId"], "additionalProperties": false])),
            Tool(name: "update_scene", description: "Adjust the selected scene. Frames are [x,y,width,height] in unit coordinates from bottom left. Editing the shared pause message restores the title overlay.",
                 inputSchema: .object(["type": "object", "properties": .object([
                    "sceneId": id, "allowLive": flag, "cameraFrame": frame, "screenFrame": frame,
                    "pauseMessage": .object(["type": "string", "maxLength": 180])
                 ]), "required": ["sceneId"], "additionalProperties": false])),
            Tool(name: "set_scene_background", description: "Import a local PNG, JPEG or 8-second 30 fps MP4 loop (video only) for one scene without selecting it. Use includesPauseTitle for a finished break card. Use reset to restore the shared background.",
                 inputSchema: .object(["type": "object", "properties": .object([
                    "sceneId": id, "allowLive": flag, "path": .object(["type": "string"]),
                    "includesPauseTitle": .object(["type": "boolean"]), "reset": .object(["type": "boolean"])
                 ]), "required": ["sceneId"], "additionalProperties": false])),
            Tool(name: "preview_scene", description: "Render a scene without switching. Screen and camera are represented by labeled placeholders. Pause cards include their final artwork.",
                 inputSchema: target, annotations: readOnlyAnnotations)
        ]
    }()

    private struct StudioState: Codable {
        struct Item: Codable {
            let format: String
            let sceneId: UUID
            let name: String
            let selected: Bool
            let pause: Bool
            let hasArtwork: Bool
            let animated: Bool
            let includesPauseTitle: Bool
            let screenFrame: [CGFloat]
            let cameraFrame: [CGFloat]
        }
        let format: String
        let liveOutput: Bool
        let recordingState: String
        let scenes: [Item]

        @MainActor init(_ vm: RecorderViewModel) {
            format = vm.settings.layout.rawValue
            liveOutput = vm.isLiveOutputOn
            recordingState = String(describing: vm.coordinator.state)
            func values(_ f: CGRect) -> [CGFloat] { [f.minX, f.minY, f.width, f.height] }
            scenes = vm.allScenes.map { scene in
                let layout = vm.sceneLayout(scene)
                return Item(format: scene.layout.rawValue, sceneId: scene.id, name: vm.sceneLabel(scene), selected: scene.id == vm.selectedSceneID,
                            pause: scene.snapshot.selectedScenePreset == .pause, hasArtwork: scene.snapshot.sceneArtwork != nil,
                            animated: scene.snapshot.sceneArtwork?.style.loopVideoURL != nil,
                            includesPauseTitle: scene.snapshot.sceneArtwork?.includesPauseTitle == true,
                            screenFrame: values(layout.screenFrame), cameraFrame: values(layout.cameraFrame))
            }
        }
    }

    func callSceneTool(_ request: CallTool.Parameters) -> CallTool.Result {
        guard let vm = sceneViewModel else { return Self.errorResult("Open the BlitzRecorder studio first.") }
        let args = request.arguments ?? [:]
        do {
            if request.name == "list_scenes" { return try Self.result(StudioState(vm)) }
            guard let id = args["sceneId"]?.stringValue.flatMap(UUID.init(uuidString:)),
                  let scene = vm.allScenes.first(where: { $0.id == id }) else {
                return Self.errorResult("Unknown scene. Call list_scenes.")
            }
            let selected = id == vm.selectedSceneID
            let pause = scene.snapshot.selectedScenePreset == .pause
            if request.name == "preview_scene" {
                var settings = selected ? vm.settings : scene.snapshot.applying(to: vm.settings)
                settings.layout = scene.layout
                let phase: Double
                switch args["phase"] {
                case .double(let n): phase = n
                case .int(let n): phase = Double(n)
                case nil: phase = 0
                default: return Self.errorResult("Expected a numeric animation phase.")
                }
                guard (0...1).contains(phase) else { return Self.errorResult("Phase must be between 0 and 1.") }
                return try Self.scenePreview(.init(settings: settings, phase: phase))
            }
            let allowLive = try Self.optionalBool(.init(key: "allowLive", arguments: args)) ?? false
            guard vm.canSwitchScene else { return Self.errorResult("Scene changes are locked.") }
            guard allowLive || (!vm.isLiveOutputOn && vm.coordinator.state == .idle) else {
                return Self.errorResult("Live output or recording is active. Explicit allowLive required.")
            }
            switch request.name {
            case "switch_scene":
                guard scene.layout == vm.settings.layout else { return Self.errorResult("Choose a scene in the current format.") }
                if !selected { vm.selectScene(id) }
            case "set_scene_background":
                let reset = try Self.optionalBool(.init(key: "reset", arguments: args)) ?? false
                let title = try Self.optionalBool(.init(key: "includesPauseTitle", arguments: args)) ?? false
                guard !title || (pause && !reset) else { return Self.errorResult("Only pause artwork can include a title.") }
                let path = try Self.optionalString(.init(key: "path", arguments: args))
                guard reset == (path == nil) else { return Self.errorResult("Provide either an image path or reset=true.") }
                let artwork = try path.map { SceneArtwork(style: try Self.importArtwork($0), includesPauseTitle: title) }
                let studio = vm.coordinator.studio
                if selected {
                    studio.settings.sceneArtwork = artwork
                    studio.persist()
                    studio.updateRecordingScene?(.cut)
                    vm.syncSettings()
                } else {
                    var snapshot = scene.snapshot
                    snapshot.sceneArtwork = artwork
                    snapshot.canvasBackgroundStyle = artwork?.style ?? vm.settings.sharedBackgroundStyle
                    snapshot.canvasBackgroundAnimated = artwork.map { $0.style.loopVideoURL != nil } ?? vm.settings.sharedBackgroundAnimated
                    guard let index = studio.scenes(for: scene.layout).firstIndex(where: { $0.id == id }) else {
                        return Self.errorResult("The scene no longer exists.")
                    }
                    studio.sceneLibrary.scenesByLayout[scene.layout]?[index].snapshot = snapshot
                    studio.saveSceneLibrary()
                }
                vm.sceneLibraryRevision += 1
            case "update_scene":
                guard selected, vm.canEditScene else { return Self.errorResult("Select an editable scene first.") }
                let message = try Self.optionalString(.init(key: "pauseMessage", arguments: args))
                let camera = try args["cameraFrame"].map(Self.sceneFrame)
                let screen = try args["screenFrame"].map(Self.sceneFrame)
                if let message {
                    guard pause, message.count <= 180, camera == nil, screen == nil else {
                        return Self.errorResult("Provide only a pause message of up to 180 characters on a pause scene.")
                    }
                    vm.setPauseMessage(message)
                } else {
                    guard !pause, camera != nil || screen != nil else { return Self.errorResult("Provide a frame for a video scene.") }
                    if let camera { vm.coordinator.setSceneLayer(.camera, frame: camera) }
                    if let screen { vm.coordinator.setSceneLayer(.screen, frame: screen) }
                    vm.syncSettingsAfterSceneChange()
                }
            default: return Self.errorResult("Unknown scene tool.")
            }
            return try Self.result(StudioState(vm))
        } catch { return Self.errorResult(error.localizedDescription) }
    }

    private static func sceneFrame(_ value: Value) throws -> CGRect {
        guard case .array(let array) = value, array.count == 4 else {
            throw MCPToolArgumentError.invalid("Expected [x,y,width,height].")
        }
        let v = try array.map { number -> CGFloat in
            switch number {
            case .int(let n): return CGFloat(n)
            case .double(let n): return CGFloat(n)
            default: throw MCPToolArgumentError.invalid("Frame values must be numeric.")
            }
        }
        guard v[0] >= 0, v[1] >= 0, v[2] >= SceneLayerResizing.minimumSize, v[3] >= SceneLayerResizing.minimumSize,
              v[0] + v[2] <= 1, v[1] + v[3] <= 1 else { throw MCPToolArgumentError.invalid("Frame must fit the canvas.") }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }

    private static func importArtwork(_ path: String) throws -> CanvasBackgroundStyle {
        let url = URL(fileURLWithPath: path)
        if path.hasPrefix("/"), url.pathExtension.lowercased() == "mp4" {
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
                  let bytes = info.fileSize, bytes <= 64 * 1024 * 1024, CanvasVideoLoop.canImport(url) else {
                throw MCPToolArgumentError.invalid("Use an 8-second, 30 fps, upright MP4 up to 64 MB.")
            }
            return try CanvasBackgroundLibrary.importImage(from: url)
        }
        guard path.hasPrefix("/"), ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased()),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
              let bytes = info.fileSize, bytes <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) as String?, ["public.png", "public.jpeg"].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(w), (1...8192).contains(h), w * h <= 32_000_000,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            throw MCPToolArgumentError.invalid("Expected a readable local PNG or JPEG up to 32 MB and 32 megapixels.")
        }
        return try CanvasBackgroundLibrary.importImage(from: url)
    }

    private struct ScenePreviewRequest {
        let settings: RecordingSettings
        let phase: Double
    }

    private static func scenePreview(_ request: ScenePreviewRequest) throws -> CallTool.Result {
        let settings = request.settings
        let ratio = settings.layout.aspectRatio
        let width = Int((1080 * max(1, ratio)).rounded())
        let height = Int((1080 / min(1, ratio)).rounded())
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let scene = RecordingScene(settings: settings)
        guard let image = scene.canvasBackgroundStyle.appearance.renderCGImage(pixelWidth: width, pixelHeight: height, animationPhase: scene.canvasBackgroundAnimated ? request.phase : nil),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw MCPToolArgumentError.invalid("Could not render the background.")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.draw(image, in: rect)
        if let message = scene.pauseMessage {
            if let title = PauseCard.picture(.init(message: message, canvasSize: rect.size)) {
                context.cgContext.draw(title, in: rect)
            }
        } else {
            let geometry = SceneRenderGeometry(canvas: rect, scene: scene, origin: .lowerLeft)
            for layer in geometry.activeLayerOrder {
                let box = geometry.targetRect(for: layer)
                (layer.isCamera ? NSColor.systemIndigo : NSColor.darkGray).setFill()
                box.fill()
                let label = NSAttributedString(string: layer.rawValue, attributes: [
                    .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 36, weight: .semibold)
                ])
                label.draw(at: CGPoint(x: box.midX - label.size().width / 2, y: box.midY - label.size().height / 2))
            }
        }
        if let card = LaunchCard.shared.picture(settings.launchOverlay) {
            context.cgContext.draw(card, in: settings.launchOverlay.frame(in: rect.size))
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw MCPToolArgumentError.invalid("Could not encode the preview.")
        }
        return .init(content: [.image(data: data.base64EncodedString(), mimeType: "image/png", annotations: nil, _meta: nil)], isError: false)
    }
}
