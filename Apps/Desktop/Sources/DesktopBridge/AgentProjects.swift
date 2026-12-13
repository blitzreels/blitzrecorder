import BlitzRecorderEngine
import Foundation

extension DesktopAgent {
    struct Project {
        let directory: URL
        let take: StudioTakeSummary
        let id: String
        let recordedAt: String
        let exports: [Fields]
        let cuts: Any
        let revision: Int

        init?(_ directory: URL) {
            guard !DesktopLibrary.hasRecordingLock(directory),
                  let files = try? FileManager.default.contentsOfDirectory(at: directory,
                        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  files.allSatisfy({ url in
                      guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
                      else { return false }
                      return values.isSymbolicLink != true && (values.isDirectory == true || values.isRegularFile == true)
                  }),
                  let take = try? StudioBridge.loadTakeSummary(at: directory),
                  let data = try? DesktopProject(request: ["directory": directory.path]).metadata(),
                  let id = data["projectId"] as? String, let date = data["created"] as? String else { return nil }
            self.directory = directory
            self.take = take
            self.id = id
            recordedAt = date
            exports = data["exports"] as? [Fields] ?? []
            revision = data["editRevision"] as? Int ?? 0
            cuts = data["cuts"] ?? (try? DesktopBridge.object(take.cuts)) ?? []
        }

        var overview: Fields {
            let sources = ["screen": take.screenPath, "camera": take.cameraPath, "microphone": take.microphonePath,
                           "systemAudio": take.systemAudioPath].compactMapValues { $0 }
            return ["projectId": id, "projectID": id, "editRevision": revision, "title": take.title, "recordedAt": recordedAt, "sources": sources.keys.sorted(),
                    "hasTranscript": take.transcriptPath != nil, "hasExport": !exports.isEmpty]
        }
    }

    private func projects() -> [Project] {
        let folders = [root, root.appendingPathComponent("BlitzRecorder Source Takes", isDirectory: true)]
        return folders.flatMap { folder -> [Project] in
            guard folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.standardizedFileURL.path,
                  let items = try? FileManager.default.contentsOfDirectory(at: folder,
                       includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            else { return [] }
            return items.compactMap { url -> Project? in
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true,
                      url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
                else { return nil }
                return Project(url)
            }
        }.sorted { $0.recordedAt > $1.recordedAt }
    }

    private func list(_ args: Fields) throws -> Fields {
        let formatter = ISO8601DateFormatter()
        func date(_ string: String) throws -> Date {
            if let date = formatter.date(from: string) { return date }
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = fractional.date(from: string) else { throw DesktopError.invalid("Use an ISO-8601 timestamp.") }
            return date
        }
        let from = try (args["recordedAfter"] as? String).map(date) ?? .distantPast
        let to = try (args["recordedBefore"] as? String).map(date) ?? .distantFuture
        let query = args["query"] as? String ?? ""
        let results = projects().filter { project in
            if !query.isEmpty && !project.take.title.localizedCaseInsensitiveContains(query) { return false }
            if let has = args["hasTranscript"] as? Bool, has != (project.take.transcriptPath != nil) { return false }
            guard let recorded = try? date(project.recordedAt) else { return false }
            return from <= recorded && recorded < to
        }
        let offset = max(0, args["offset"] as? Int ?? 0)
        let limit = min(200, max(1, args["limit"] as? Int ?? 50))
        let page = results.dropFirst(offset).prefix(limit)
        return ["projects": page.map(\.overview), "total": results.count, "offset": offset, "limit": limit]
    }

    func call(name: String, arguments: Fields) throws -> Fields {
        func result(_ object: Fields) throws -> Fields {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
            return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
        }
        if name == "projects_list" { return try result(list(arguments)) }
        if let exports {
            if name == "projects_export_as_is" { return try result(exports.start((arguments, projects()))) }
            if name == "export_status" { return try result(exports.status(arguments)) }
        }
        guard let id = arguments["projectId"] as? String else { throw DesktopError.invalid("Select a project ID.") }
        let matching = projects().filter { $0.id.caseInsensitiveCompare(id) == .orderedSame }
        guard matching.count == 1, let project = matching.first else { throw DesktopError.invalid("Select one available project.") }
        switch name {
        case "project_edit":
            guard let editor else { throw DesktopError.invalid("This connection is read-only.") }
            return try result(edit((project: project, media: editor, arguments: arguments)))
        case "project_get":
            var info = project.overview
            info["cuts"] = project.cuts
            if let editor, let path = project.take.screenPath ?? project.take.cameraPath {
                let seconds = try? editor.duration(path)
                if let seconds, seconds.isFinite, seconds > 0 { info["takeDurationSeconds"] = seconds }
            }
            info["exports"] = project.exports
            info["projectFolder"] = project.directory.path
            return try result(info)
        case "project_transcript", "project_mistakes":
            let opened = try StudioBridge.openTake(at: project.directory)
            guard let transcript = opened.transcript else { throw DesktopError.invalid("Generate the transcript in the editor first.") }
            if name == "project_mistakes" {
                return try result(["projectId": id, "mistakes": try DesktopBridge.object(opened.mistakes)])
            }
            return try result(["projectId": id, "duration": transcript.duration, "text": transcript.text,
                               "segments": try DesktopBridge.object(transcript.segments)])
        case "project_frame":
            guard let seconds = arguments["timeSeconds"] as? Double, seconds.isFinite, (0...864000).contains(seconds),
                  let source = arguments["source"] as? String, ["screen", "camera"].contains(source),
                  let path = source == "screen" ? project.take.screenPath : project.take.cameraPath else {
                throw DesktopError.invalid("Choose an available screen or camera track and a nonnegative time.")
            }
            let data = try frame(Frame(path: path, seconds: seconds))
            guard data.starts(with: [0xff, 0xd8]), data.count <= 4 * 1024 * 1024 else {
                throw DesktopError.invalid("Could not decode a frame at this time.")
            }
            return ["content": [["type": "image", "mimeType": "image/jpeg", "data": data.base64EncodedString()]]]
        default:
            throw DesktopError.invalid("Unknown tool.")
        }
    }
}
