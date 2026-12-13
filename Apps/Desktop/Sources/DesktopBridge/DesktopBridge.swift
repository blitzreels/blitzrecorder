import BlitzRecorderDomain
import BlitzRecorderEngine
import CProjectLock
import Foundation

typealias Fields = [String: Any]

enum DesktopError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}

public enum DesktopBridge {
    public struct Request {
        let input: String
        let readSample: (DesktopVoiceSample) throws -> Data

        public init(input: String, readSample: @escaping (DesktopVoiceSample) throws -> Data) {
            self.input = input
            self.readSample = readSample
        }
    }

    public static func handleJSON(_ input: String) -> String {
        handleJSON(Request(input: input, readSample: { _ in
            throw DesktopError.invalid("Open the desktop app to listen to a speaker.")
        }))
    }

    public static func handleJSON(_ job: Request) -> String {
        let input = job.input
        do {
            let raw = Data(input.utf8)
            guard let request = try JSONSerialization.jsonObject(with: raw) as? Fields,
                  let command = request["command"] as? String else {
                throw DesktopError.invalid("Invalid desktop request.")
            }
            let payload: Fields
            switch command {
            case "setRecordingsFolder":
                guard let folder = request["folder"] as? String, FileManager.default.fileExists(atPath: folder) else {
                    throw DesktopError.invalid("Choose a recordings folder.")
                }
                UserDefaults.standard.set(folder, forKey: "recordingsFolder")
                payload = ["folder": folder]
            case "liveNotes":
                payload = try LiveSession.shared.handle(request)
            case "liveThumbnail":
                payload = try LiveDocument.thumbnail(request)
            case "desktopPhone":
                payload = try DesktopPhone.shared.handle(request)
            case "desktopReels":
                payload = try DesktopReels.shared.handle(request)
            case "hosting":
                payload = try DesktopHosting.shared.handle(request)
            case "libraryTrash":
                payload = try DesktopLocations.shared.trash(request)
            case "desktopImportBatch":
                payload = try DesktopVideoBatch(request).finish()
            case "desktopLocations":
                payload = try DesktopLocations.shared.handle(request)
            case "desktopLibrary":
                payload = try DesktopLibrary.list(request)
            case "musicDucking":
                payload = try DesktopMusic.ducking(request)
            case "previewSilence":
                payload = try DesktopProject(request: request).previewSilence(request)
            case "storeDesktopImage":
                payload = try DesktopImages.library.store(request)
            case "recentDesktopImages":
                payload = ["items": DesktopImages.library.recent()]
            case "importCameraLUT":
                payload = try DesktopGrade.importCube(request)
            case "desktopBackgrounds":
                let choices = DesktopBackground.catalog
                let motion = choices.compactMap { choice -> String? in
                    guard let key = choice["id"], let code = DesktopBackground.code(key),
                          DesktopBackground.animated(code) else { return nil }
                    return key
                }
                payload = ["presets": choices, "motion": motion, "aliases": DesktopBackground.aliases]
            case "desktopSpeechPlan":
                payload = try SpeechModels.shared.plan(request)
            case "notesModel":
                payload = try SpeechModels.notes.handle(request)
            case "speechModels":
                payload = try SpeechModels.shared.handle(request)
            case "voiceLibrary":
                payload = try VoiceLibrary.local.handle(.init(fields: request, read: job.readSample))
            case "editTranscriptSpeaker":
                payload = try DesktopProject(request: request).editSpeaker(.init(
                    fields: request, library: .local, read: job.readSample
                ))
            case "importWhisperJson", "desktopCaptionCues":
                let project = try DesktopProject(request: request)
                if command == "importWhisperJson" {
                    payload = try project.importSpeech(request)
                } else {
                    guard let transcript = try StudioBridge.openTake(at: project.directory).transcript else {
                        throw DesktopError.invalid("Generate a transcript first.")
                    }
                    payload = ["cues": try object(CaptionGenerator.cues(transcript))]
                }
            case "exportDesktopSubtitles":
                payload = try DesktopSubtitles(request).write(request)
            case "desktopCaptionTimeline":
                payload = try DesktopSubtitles(request).timeline()
            case "desktopCaptionImages":
                payload = try CaptionImages.shared.handle(request)
            case "desktopGeometry":
                payload = try DesktopGeometry.layers(request)
            case "desktopExportEstimates":
                payload = try DesktopExport.estimates(request)
            case "resolveDesktopScene":
                payload = try DesktopScene.resolve(request)
            case "desktopMetadata", "renameRecording", "saveDesktopEdit", "recordDesktopExport":
                let project = try DesktopProject(request: request)
                switch command {
                case "recordDesktopExport": payload = try project.recordExport(request)
                case "desktopMetadata": payload = try project.metadata()
                case "renameRecording": payload = try project.rename(request)
                default: payload = try project.save(request)
                }
            default:
                return StudioBridge.handleJSON(input)
            }
            return try reply(["ok": true, "payload": payload])
        } catch {
            return (try? reply(["ok": false, "error": error.localizedDescription]))
                ?? #"{"ok":false,"error":"Invalid desktop response."}"#
        }
    }

    private static func reply(_ fields: Fields) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: fields, options: [.withoutEscapingSlashes]), as: UTF8.self)
    }

    static func decode<T: Decodable>(_ raw: Any?) throws -> T {
        guard let raw else { throw DesktopError.invalid("Incomplete recording data.") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: raw, options: .fragmentsAllowed))
    }

    static func object<T: Encodable>(_ value: T) throws -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try JSONSerialization.jsonObject(with: encoder.encode(value))
    }
}

struct DesktopProject {
    let directory: URL
    let file: URL
    let state: Fields
    private let originalBytes: Data?

    var revision: Int { state["editRevision"] as? Int ?? 0 }

    func nextRevision(_ expected: Int?) throws -> Int {
        guard revision >= 0, revision < Int.max, expected == nil || expected == revision else {
            throw DesktopError.invalid("This recording changed in another editor. Reopen it before making more edits.")
        }
        return revision + 1
    }

    init(request: Fields) throws {
        guard let path = request["directory"] as? String, !path.isEmpty else {
            throw DesktopError.invalid("Select a recording.")
        }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        file = directory.appendingPathComponent(TakeFolderLayout.projectName)
        originalBytes = try Self.contents(file)
        state = try Self.document(originalBytes) ?? ["version": 1, "sources": []]
    }

    static func linkMedia(_ pair: (source: URL, target: URL)) -> Bool {
        #if os(Windows)
        return br_link_project_source(pair.source.path, pair.target.path) != 0
        #else
        return (try? FileManager.default.linkItem(at: pair.source, to: pair.target)) != nil
        #endif
    }

    static func read(_ file: URL) throws -> Fields? {
        try document(contents(file))
    }

    private static func contents(_ file: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        return try Data(contentsOf: file)
    }

    private static func document(_ bytes: Data?) throws -> Fields? {
        guard let bytes else { return nil }
        guard let value = try JSONSerialization.jsonObject(with: bytes) as? Fields else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return value
    }

    func write(_ data: Fields) throws -> Fields {
        let bytes = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
        let lock = directory.appendingPathComponent(".blitzrecorder-edit.lock").path.withCString(br_project_lock)
        guard lock != 0 else {
            throw DesktopError.invalid("Could not lock this project for editing. Check folder access or try again.")
        }
        defer { br_project_unlock(lock) }
        guard try Self.contents(file) == originalBytes else {
            throw DesktopError.invalid("This recording changed while saving. Reopen it to get the latest edits.")
        }
        try bytes.write(to: file, options: .atomic)
        return ["saved": true, "editRevision": data["editRevision"] as? Int ?? 0]
    }

    func metadata() throws -> Fields {
        let manager = FileManager.default
        let manifest = directory.appendingPathComponent(TakeFolderLayout.takeManifestName)
        let header = try Self.read(manifest)
        let fallback = header == nil ? directory : manifest
        let modified = try manager.attributesOfItem(atPath: fallback.path)[.modificationDate] as? Date ?? Date()
        let created = header?["createdAt"] as? String ?? state["createdAt"] as? String
            ?? ISO8601DateFormatter().string(from: modified)
        let records = state["exports"] as? [Fields] ?? []
        var exports: [Fields] = []
        for name in try manager.contentsOfDirectory(atPath: directory.path)
            where name.hasPrefix("export") && ["mp4", "mov", "m4v"].contains((name as NSString).pathExtension) {
            guard let attrs = try? manager.attributesOfItem(atPath: directory.appendingPathComponent(name).path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let date = attrs[.modificationDate] as? Date,
                  let bytes = attrs[.size] as? NSNumber else { continue }
            var asset: Fields = ["name": name, "bytes": bytes, "created": date.timeIntervalSince1970,
                                 "format": (name as NSString).pathExtension]
            if let record = records.last(where: { row in
                let basename = (row["path"] as? String)?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
                return (row["name"] as? String ?? basename) == name && row["fileSizeBytes"] as? Int == bytes.intValue &&
                ((row["createdAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
                    .map { abs($0.timeIntervalSince(date)) < 1.1 } ?? false)
            }) {
                for key in ["quality", "width", "height", "framesPerSecond", "duration", "videoBitrate", "format",
                            "audioQuality", "audioBitrate", "videoCodec", "playbackRate", "targetFileSize", "preset", "layout", "editRevision"] {
                    asset[key] = record[key]
                }
            }
            exports.append(asset)
        }
        exports.sort { ($0["created"] as? Double ?? 0) > ($1["created"] as? Double ?? 0) }
        let original: Fields = state["studioScene"] == nil ? state["settings"] as? Fields ?? [:] : [:]
        let extras = state["desktopEditor"] as? Fields ?? state["linuxEditor"] as? Fields ?? [:]
        let mac = MacProject(state)
        let projectId = state["id"] as? String ?? header?["id"] as? String ?? directory.lastPathComponent
        var info: Fields = ["projectId": projectId, "created": created, "exports": exports, "extras": extras,
                            "original": original, "isMacProject": mac != nil,
                            "hasLiveNotes": manager.fileExists(atPath: directory.appendingPathComponent(LiveDocument.filename).path)]
        info["sourceFiles"] = try DesktopLibrary.sourceFiles(in: directory)
        info["editRevision"] = revision
        info["importedAngles"] = state["importedAngles"] as? [Fields] ?? []
        if let cuts = state["cuts"] as? [Fields] { info["cuts"] = cuts }
        if let captions = state["captions"] as? Fields, captions["cues"] is [Fields] {
            info["captions"] = try DesktopBridge.object(DesktopBridge.decode(captions) as CaptionTrack)
        }
        if let mac, state["studioScene"] == nil {
            info.merge(try mac.imported()) { _, value in value }
            info["original"] = [:] as Fields
        }
        var settings = info["extras"] as? Fields ?? [:]
        info["missingBackgrounds"] = DesktopImages.names(in: settings).filter {
            DesktopImages.library.find($0, directory: directory.path) == nil
        }
        if var track = settings["music"] as? Fields {
            track["missing"] = DesktopMusic(track, directory: directory) == nil
            let name = track["title"] as? String ?? "Music"
            track["title"] = String(name.prefix(256))
            settings["music"] = track
            info["extras"] = settings
        }
        return info
    }

    func rename(_ request: Fields) throws -> Fields {
        guard let title = (request["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { throw DesktopError.invalid("Enter a recording name.") }
        if let expected = request["previousTitle"] as? String {
            let existing = (try? StudioBridge.loadTakeSummary(at: directory))?.title
            guard existing == expected else { return ["saved": false] }
        }
        var root = state
        root["title"] = title
        return try write(root)
    }

    func includeSources(_ root: inout Fields) throws {
        if let sources = root["sources"] as? [Fields], !sources.isEmpty { return }
        guard MacProject(root) == nil else { return }
        var roles: Set<String> = []
        root["sources"] = try DesktopLibrary.sourceFiles(in: directory).compactMap { file -> [String: String]? in
            guard let name = file["name"] as? String, let role = file["track"] as? String,
                  roles.insert(role).inserted else { return nil }
            return ["role": role == "systemAudio" ? "system-audio" : role, "path": name]
        }
    }

    func save(_ request: Fields) throws -> Fields {
        var scene: PortableSceneSnapshot = try DesktopBridge.decode(request["scene"])
        let cuts: [TimelineCut] = try DesktopBridge.decode(request["cuts"])
        guard let extras = request["extras"] as? Fields else {
            throw DesktopError.invalid("Incomplete edit settings.")
        }
        var root = state
        try includeSources(&root)
        if request["userEdit"] as? Bool == true {
            root["desktopEditedAt"] = ISO8601DateFormatter().string(from: Date())
            root["editRevision"] = try nextRevision(request["baseRevision"] as? Int)
        }
        scene.backgroundAnimated = extras["backgroundAnimated"] as? Bool ?? false
        root["scene"] = try DesktopBridge.object(scene.portableLayout)
        root["studioScene"] = try DesktopBridge.object(scene)
        root["cuts"] = try DesktopBridge.object(cuts)
        _ = try DesktopScene.audioRegions(extras)
        _ = try DesktopScene.privacyMasks(extras)
        _ = try DesktopScene.zoomKeyframes(extras)
        for part in extras["segments"] as? [Fields] ?? [] {
            _ = try DesktopTransition(part["transition"])
        }
        try DesktopImages.library.attach(extras, in: directory)
        var local = extras
        if var track = extras["music"] as? Fields {
            track.removeValue(forKey: "missing")
            local["music"] = track
        }
        root["desktopEditor"] = local
        root.removeValue(forKey: "linuxEditor")
        if let raw = request["captions"] {
            guard (raw as? Fields)?["cues"] is [Fields] else {
                throw DesktopError.invalid("Incomplete captions.")
            }
            let captions: CaptionTrack = try DesktopBridge.decode(raw)
            let encoded = try DesktopBridge.object(captions)
            root["captions"] = encoded
            if var edits = root["edits"] as? Fields {
                edits["captions"] = encoded
                root["edits"] = edits
            }
        }
        if let fields = root["studioScene"] as? Fields,
           let savedCuts = root["cuts"] as? [Fields] {
            let update = MacProject.Update(scene: fields, extras: extras, cuts: savedCuts,
                                           captions: root["captions"] as? Fields,
                                           zoomEvents: request["zoomEvents"] as? [Fields] ?? [])
            if let mac = MacProject(state) {
                root.merge(try mac.changes(update)) { _, value in value }
                if request["userEdit"] as? Bool != true { root["editRevision"] = try nextRevision(nil) }
                try DesktopMusic.writeMacState(root: &root, extras: extras,
                                               previous: state["desktopEditor"] as? Fields ?? [:], directory: directory)
            } else {
                root["desktopTransfer"] = try MacProject.transfer(update)
            }
        }
        return try write(root)
    }
}
