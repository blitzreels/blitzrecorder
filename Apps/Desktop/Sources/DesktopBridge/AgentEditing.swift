import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation

extension DesktopAgent {
    static var editTool: Fields {
        let seconds: Fields = ["type": "number", "minimum": 0]
        let changes: Fields = [
            "type": ["type": "string", "enum": ["cut_range", "restore_range", "remove_mistakes", "remove_pauses"]] as Fields,
            "startSeconds": seconds, "endSeconds": seconds,
            "kind": ["type": "string", "enum": ["manual", "silence"]] as Fields,
            "kinds": ["type": "array", "items": ["type": "string", "enum": ["retake", "sound", "filler"]] as Fields] as Fields,
            "minimumSilenceSeconds": ["type": "number", "minimum": 0.1, "maximum": 3] as Fields,
            "thresholdDB": ["type": "number", "minimum": -70, "maximum": -5] as Fields,
            "paddingBefore": seconds, "paddingAfter": seconds
        ]
        let operation: Fields = ["type": "object", "properties": changes, "required": ["type"], "additionalProperties": false]
        let parameters: Fields = [
            "projectId": ["type": "string"],
            "baseRevision": ["type": "integer", "minimum": 0] as Fields,
            "dryRun": ["type": "boolean", "default": false] as Fields,
            "operations": ["type": "array", "minItems": 1, "maxItems": 1000, "items": operation] as Fields
        ]
        return [
            "name": "project_edit",
            "description": "Edit timeline cuts in original recording seconds. Use project_get for baseRevision. "
                + "Preview with dryRun. Removing mistakes requires a saved transcript. Source media is preserved.",
            "inputSchema": ["type": "object", "properties": parameters, "required": ["projectId", "operations"],
                            "additionalProperties": false] as Fields,
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": false, "idempotentHint": false]
        ]
    }

    private struct Edit: Decodable {
        let baseRevision: Int?
        let dryRun: Bool?
        let operations: [Operation]
    }

    private struct Operation: Decodable {
        enum Action: String, Decodable {
            case cut = "cut_range"
            case restore = "restore_range"
            case mistakes = "remove_mistakes"
            case pauses = "remove_pauses"
        }

        let type: Action
        let startSeconds: Double?
        let endSeconds: Double?
        let kind: TimelineCutKind?
        let kinds: [String]?
        let minimumSilenceSeconds: Double?
        let thresholdDB: Double?
        let paddingBefore: Double?
        let paddingAfter: Double?

        func range(_ duration: Double) throws -> Range<Double> {
            guard let start = startSeconds, let end = endSeconds, start >= 0, end <= duration + 0.001,
                  min(end, duration) > start + (type == .cut ? 0.02 : 0) else {
                throw DesktopError.invalid("Use a positive range within the original recording. A cut must exceed 0.02 seconds.")
            }
            return start..<min(end, duration)
        }

        func silence() throws -> SilenceRemovalSettings {
            var options = SilenceRemovalSettings.standard
            options.automaticThreshold = false
            options.minimumDuration = minimumSilenceSeconds ?? 0.5
            options.threshold = thresholdDB ?? -42
            options.paddingBefore = paddingBefore ?? 0.18
            options.paddingAfter = paddingAfter ?? 0.18
            options.linkedPadding = false
            options.customized = true
            guard (0.1...3).contains(options.minimumDuration), SilenceRemovalSettings.thresholdRange.contains(options.threshold),
                  options.paddingBefore >= 0, options.paddingAfter >= 0 else {
                throw DesktopError.invalid("Check the silence duration, threshold and padding.")
            }
            return options
        }
    }

    private static func restored(_ input: (range: Range<Double>, cuts: [TimelineCut])) -> [TimelineCut] {
        let start = input.range.lowerBound, end = input.range.upperBound
        var result: [TimelineCut] = []
        for var cut in input.cuts {
            if !cut.isEnabled || cut.end <= start || cut.start >= end {
                result.append(cut)
                continue
            }
            if cut.end > end + 0.02 {
                result.append(TimelineCut(start: end, end: cut.end, kind: cut.kind, source: cut.source))
            }
            if start > cut.start + 0.02 {
                cut.end = start
                result.append(cut)
            }
        }
        return result
    }

    private static func validate(_ arguments: Fields) throws -> Edit {
        guard Set(arguments.keys).isSubset(of: ["projectId", "operations", "dryRun", "baseRevision"]),
              let operations = arguments["operations"] as? [Fields], (1...1000).contains(operations.count),
              let request = try? DesktopBridge.decode(arguments) as Edit else {
            throw DesktopError.invalid("Provide valid operations, a nonnegative integer baseRevision and a boolean dryRun.")
        }
        for (fields, operation) in zip(operations, request.operations) {
            let keys: Set<String>
            switch operation.type {
            case .cut: keys = ["type", "startSeconds", "endSeconds", "kind"]
            case .restore: keys = ["type", "startSeconds", "endSeconds"]
            case .mistakes: keys = ["type", "kinds"]
            case .pauses: keys = ["type", "minimumSilenceSeconds", "thresholdDB", "paddingBefore", "paddingAfter"]
            }
            guard Set(fields.keys).isSubset(of: keys) else {
                throw DesktopError.invalid("Unsupported option for \(operation.type.rawValue).")
            }
        }
        return request
    }

    func edit(_ input: (project: Project, media: EditorMedia, arguments: Fields)) throws -> Fields {
        let project = input.project
        let request = try Self.validate(input.arguments)
        let document = try DesktopProject(request: ["directory": project.directory.path])
        guard project.revision == document.revision, !DesktopLibrary.hasRecordingLock(project.directory) else {
            throw DesktopError.invalid("The recording changed. Read the latest project before editing.")
        }
        let next = try document.nextRevision(request.baseRevision)
        guard let path = project.take.screenPath ?? project.take.cameraPath else {
            throw DesktopError.invalid("Select a project with an original video.")
        }
        let duration = try input.media.duration(path)
        guard duration.isFinite, (0.1...86400).contains(duration) else {
            throw DesktopError.invalid("Could not read the recording duration. Choose a video up to 24 hours long.")
        }
        var cuts: [TimelineCut] = try DesktopBridge.decode(project.cuts)
        var actions: [String] = []
        var analysis: StudioOpenTakePayload?
        var levels: [Double]?
        for operation in request.operations {
            switch operation.type {
            case .cut:
                let range = try operation.range(duration)
                cuts.append(TimelineCut(start: range.lowerBound, end: range.upperBound, kind: operation.kind ?? .manual,
                                        source: .automatic))
                actions.append("cut_range(\(range.lowerBound)..\(range.upperBound)s)")
            case .restore:
                let range = try operation.range(duration)
                cuts = Self.restored((range, cuts))
                actions.append("restore_range(\(range.lowerBound)..\(range.upperBound)s)")
            case .mistakes:
                if analysis == nil { analysis = try StudioBridge.openTake(at: project.directory) }
                guard let analysis, analysis.transcript != nil else {
                    throw DesktopError.invalid("Generate the transcript in the editor before removing mistakes.")
                }
                let allowed = Set(["retake", "sound", "filler"])
                var kinds = Set(operation.kinds ?? [])
                if kinds.isEmpty { kinds = allowed }
                guard kinds.isSubset(of: allowed) else { throw DesktopError.invalid("Choose retake, sound or filler.") }
                let previous = cuts.count
                for item in analysis.mistakes where kinds.contains(item.kind) && item.start < duration {
                    let end = min(item.end, duration), start = max(item.start, 0)
                    guard end > start + 0.02, !cuts.contains(where: {
                        $0.isEnabled && $0.start <= start + 0.05 && $0.end >= end - 0.05
                    }) else { continue }
                    cuts.append(TimelineCut(start: start, end: end, kind: .manual, source: .automatic))
                }
                actions.append("remove_mistakes(\(cuts.count - previous))")
            case .pauses:
                let settings = try operation.silence()
                if analysis == nil { analysis = try StudioBridge.openTake(at: project.directory) }
                guard let audio = project.take.microphonePath ?? project.take.systemAudioPath else {
                    throw DesktopError.invalid("Choose a recording with microphone or system audio.")
                }
                if levels == nil { levels = try input.media.levels(audio) }
                guard let levels, !levels.isEmpty, levels.count <= 86400 * 20 else {
                    throw DesktopError.invalid("Could not measure the audio levels.")
                }
                let detected = PortableSilenceDetector.detect(
                    rmsDb: levels, frameDuration: 0.05, settings: settings,
                    protectedRanges: analysis?.transcript?.silenceProtectedRanges ?? []
                )
                let prior = cuts.filter { $0.kind == .silence && !$0.isEnabled }
                cuts.removeAll { $0.kind == .silence }
                var count = 0
                for var cut in detected {
                    cut.end = min(cut.end, duration)
                    guard cut.end > cut.start + 0.02 else { continue }
                    cut.isEnabled = !prior.contains { min($0.end, cut.end) > max($0.start, cut.start) }
                    cuts.append(cut)
                    if cut.isEnabled { count += 1 }
                }
                actions.append("remove_pauses(\(count))")
            }
        }
        cuts.sort { $0.start < $1.start }
        let timing = TimelineTimeMap(takeDuration: MediaTime(seconds: duration), cuts: cuts)
        guard timing.outputDuration.seconds >= 0.1 else {
            throw DesktopError.invalid("Keep at least 0.1 seconds of your recording.")
        }
        let dryRun = request.dryRun ?? false
        if !dryRun { try document.commitCuts((cuts: cuts, revision: next)) }
        let summary: [Fields] = cuts.map { cut in
            ["id": cut.id.uuidString, "startSeconds": cut.start, "endSeconds": cut.end,
             "kind": cut.kind.rawValue, "source": cut.source.rawValue, "isEnabled": cut.isEnabled]
        }
        return [
            "projectID": project.id, "projectId": project.id, "title": project.take.title,
            "previousRevision": document.revision, "editRevision": dryRun ? document.revision : next,
            "dryRun": dryRun, "cutCount": cuts.count, "removedSeconds": timing.removedDuration,
            "appliedOperations": actions, "cuts": summary
        ]
    }
}

extension DesktopProject {
    func commitCuts(_ input: (cuts: [TimelineCut], revision: Int)) throws {
        var root = state
        guard let encoded = try DesktopBridge.object(input.cuts) as? [Fields] else {
            throw DesktopError.invalid("Could not save this set of edits.")
        }
        try includeSources(&root)
        root["cuts"] = encoded
        if state["timelineEdits"] != nil || MacProject(state) != nil {
            var timeline = state["timelineEdits"] as? Fields ?? [:]
            timeline["cuts"] = encoded.map { item in
                var cut = item
                cut["enabled"] = cut.removeValue(forKey: "isEnabled") ?? true
                return cut
            }
            root["timelineEdits"] = timeline
        }
        let updated = ISO8601DateFormatter().string(from: Date())
        root["desktopEditedAt"] = updated
        if root["updatedAt"] != nil { root["updatedAt"] = updated }
        if var transfer = state["desktopTransfer"] as? Fields {
            transfer["updatedAt"] = updated
            root["desktopTransfer"] = transfer
        }
        root["editRevision"] = input.revision
        _ = try write(root)
    }
}
