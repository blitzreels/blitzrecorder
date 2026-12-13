import BlitzRecorderEngine
import Foundation

struct ReelsAsset {
    let source: URL
    let bytes: Int
    let modified: Date
    let role: String
    let label: String
    let audio: Bool

    init(directory: URL, name: String, role: String, label: String) throws {
        guard !name.contains("/"), !name.contains("\\"), !name.contains(":"),
              ["mp4","m4a","mov","wav","caf"].contains((name as NSString).pathExtension) else {
            throw DesktopError.invalid("Choose a media file from this recording.")
        }
        let url = directory.appendingPathComponent(name)
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular,
              let size = info[.size] as? NSNumber, size.intValue > 0, let date = info[.modificationDate] as? Date else {
            throw DesktopError.invalid("Reopen the recording before sending the file.")
        }
        guard size.int64Value <= 5 * 1024 * 1024 * 1024 else { throw DesktopError.invalid("Each BlitzReels file must be 5 GB or smaller.") }
        self.source = url
        bytes = size.intValue
        modified = date
        self.role = role
        self.label = label
        audio = role == "microphone" || role == "systemAudio"
    }

    var contentType: String { audio ? "audio/mp4" : "video/mp4" }
    var name: String { String(label.prefix(170)) + (audio ? ".m4a" : ".mp4") }

    func unchanged() throws {
        let info = try FileManager.default.attributesOfItem(atPath: source.path)
        guard info[.type] as? FileAttributeType == .typeRegular, info[.modificationDate] as? Date == modified,
              (info[.size] as? NSNumber)?.intValue == bytes else {
            throw DesktopError.invalid("The recording changed. Reopen it before sending.")
        }
    }

    func materialize(folder: URL, cancelled: () -> Bool) throws -> URL {
        try unchanged()
        if source.pathExtension == (audio ? "m4a" : "mp4") { return source }
        let url = folder.appendingPathComponent(role + (audio ? ".m4a" : ".mp4"))
        let process = Process()
        process.executableURL = PhoneMonitor.decoder
        let codec = audio ? ["-map","0:a:0","-c:a","aac","-b:a","256k"] : ["-map","0:v:0","-c:v","copy"]
        process.arguments = ["-n","-nostdin","-v","error","-protocol_whitelist","file","-i",source.path] +
            codec + ["-map_metadata","-1","-movflags","+faststart",url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        while process.isRunning {
            if cancelled() { process.terminate(); process.waitUntilExit(); throw CancellationError() }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard process.terminationStatus == 0 else {
            throw DesktopError.invalid("Could not prepare \(label). Send a finished video instead.")
        }
        try unchanged()
        return url
    }
}

struct ReelsPackage {
    let title: String
    let projectID: String
    let revision: Int
    let assets: [ReelsAsset]
    let video: [Fields]
    let audio: [Fields]
    let canvas: Fields
    let transcript: Fields?
    let transcriptTrack: String?
    let finished: Bool
    let directory: URL
    let houseStyle: Bool

    static func protected(_ extras: Fields) -> Bool {
        if let masks = extras["masks"], (masks as? [Fields])?.isEmpty != true { return true }
        let browser = extras["browserPrivacy"] as? Fields
        return (browser?["options"] as? Fields)?["enabled"] as? Bool == true
    }

    static func title(_ text: String?) -> String {
        let stripped = (text ?? "").components(separatedBy: .controlCharacters.union(.init(charactersIn: "/\\")))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? "Recording" : String(stripped.prefix(90))
    }

    init(_ request: Fields) throws {
        let project = try DesktopProject(request: request)
        let metadata = try project.metadata()
        let folder = project.directory
        let saved = metadata["extras"] as? Fields ?? [:]
        let active = request["extras"] as? Fields ?? [:]
        guard request["baseRevision"] as? Int == project.revision else {
            throw DesktopError.invalid("A newer edit is available. Reopen this recording before sending.")
        }
        title = Self.title(request["title"] as? String)
        revision = project.revision
        projectID = String((metadata["projectId"] as? String ?? folder.lastPathComponent).prefix(120))
        directory = folder
        houseStyle = request["style"] as? String == "house"
        finished = request["mode"] as? String == "video"
        let restricted = Self.protected(saved) || Self.protected(active)
        if finished {
            guard let name = request["name"] as? String, name.hasSuffix(".mp4"),
                  let item = (metadata["exports"] as? [Fields])?.first(where: { $0["name"] as? String == name }),
                  !restricted || item["editRevision"] as? Int == project.revision else {
                throw DesktopError.invalid("Export an MP4 with your current privacy settings before sending.")
            }
            assets = [try ReelsAsset(directory: folder, name: name, role: "video", label: title)]
            video = []
            audio = []
            canvas = [:]
            transcript = nil
            transcriptTrack = nil
            return
        }
        guard request["mode"] as? String == "project", !restricted else {
            throw DesktopError.invalid("Send a finished video to keep masked information private.")
        }
        guard let files = metadata["sourceFiles"] as? [Fields], let kept = request["keptRanges"] as? [Fields] else {
            throw DesktopError.invalid("Open the editor to review your original tracks.")
        }
        let style = try DesktopScene.resolve(request)
        guard (style["masks"] as? [Fields])?.isEmpty == true else {
            throw DesktopError.invalid("A privacy mask requires a finished video.")
        }
        let timeline = try ReelsTimeline(style: style, tracks: Set(files.compactMap { $0["track"] as? String }),
                                         state: project.state, ranges: kept)
        video = try timeline.video()
        audio = try timeline.audio()
        canvas = timeline.canvas
        let layers = video.flatMap { $0["layers"] as? [Fields] ?? [] }
        let roles = Set((layers + audio).compactMap { $0["role"] as? String })
        var sources: [ReelsAsset] = []
        for role in roles.sorted() {
            let matching = files.filter { $0["track"] as? String == role }
            guard matching.count == 1, let info = matching.first, let name = info["name"] as? String else {
                throw DesktopError.invalid("Relink the original \(role) track before sending.")
            }
            let label = info["label"] as? String ?? role
            sources.append(try ReelsAsset(directory: folder, name: name, role: role, label: label))
        }
        assets = sources
        let track = roles.contains("microphone") ? "microphone" :
            roles.contains("systemAudio") ? "systemAudio" : sources.first?.role
        transcriptTrack = track
        if let track, request["includeTranscript"] as? Bool == true {
            transcript = try Self.words(directory: folder, offset: timeline.sourceTime(role: track, time: 0))
        } else { transcript = nil }
    }

    static func words(directory: URL, offset: Double) throws -> Fields? {
        guard let transcript = try StudioBridge.openTake(at: directory).transcript else { return nil }
        let words = (transcript.words ?? []).sorted { $0.startTime < $1.startTime }
        var segments: [Fields] = []
        for segment in transcript.segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let start = max(0, segment.startTime + offset)
            var fields: Fields = ["start_seconds": start, "end_seconds": max(start + 0.01, segment.endTime + offset),
                                  "text": String(text.prefix(980)), "confidence": min(1, max(0, Double(segment.confidence)))]
            let name = transcript.speakerName(for: segment.speakerID)
            if !name.isEmpty {
                fields["speaker_label"] = String(name.prefix(55))
            }
            var tokens: [Fields] = []
            var lower = 0, upper = words.count
            while lower < upper {
                let mid = (lower + upper) / 2
                if words[mid].startTime < segment.startTime - 0.05 { lower = mid + 1 } else { upper = mid }
            }
            for word in words[lower...] {
                if word.startTime >= segment.endTime + 0.05 || tokens.count == 500 { break }
                let value = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.isEmpty || word.endTime > segment.endTime + 0.05 { continue }
                let position = max(0, word.startTime + offset)
                tokens.append(["word": String(value.prefix(95)), "start_seconds": position,
                               "end_seconds": max(position + 0.005, word.endTime + offset),
                               "confidence": min(1, max(0, Double(word.confidence)))])
            }
            if !tokens.isEmpty { fields["words"] = tokens }
            segments.append(fields)
        }
        if segments.isEmpty { return nil }
        guard segments.count <= 5000 else { throw DesktopError.invalid("Send this project without its transcript or trim it first.") }
        return ["segments": segments]
    }

    func validate() throws {
        guard try DesktopProject(request: ["directory": directory.path]).revision == revision else {
            throw DesktopError.invalid("The recording has been edited. Reopen it before sending.")
        }
        for item in assets { try item.unchanged() }
    }

    func manifest(organization: String, ids: [String: String]) throws -> Fields {
        func resolved(_ item: Fields) throws -> Fields {
            guard let role = item["role"] as? String, let id = ids[role], UUID(uuidString: id) != nil else {
                throw DesktopError.invalid("Finish uploading this recording first.")
            }
            var layer = item
            layer["media_asset_id"] = id
            return layer
        }
        let scenes = try video.map { item -> Fields in
            var segment = item
            segment["layers"] = try (item["layers"] as? [Fields] ?? []).map(resolved)
            return segment
        }
        var fields: Fields = [
            "organization_id": organization, "source_project_id": projectID, "title": title, "edit_revision": revision,
            "framing_preset": houseStyle ? "house_avatar_card" : "as_edited", "canvas": canvas,
            "video_segments": scenes, "audio_segments": try audio.map(resolved)
        ]
        if houseStyle { fields["auto_look_id"] = "house" }
        if var transcript, let track = transcriptTrack, let id = ids[track] {
            transcript["source_media_asset_id"] = id
            fields["transcript"] = transcript
        }
        return fields
    }
}
