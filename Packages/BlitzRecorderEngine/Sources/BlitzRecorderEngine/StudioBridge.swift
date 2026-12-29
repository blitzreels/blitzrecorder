import BlitzRecorderDomain
import Foundation

/// Portable take summary discovered from a BlitzRecorder output root (supports both Mac `.mov` and Windows `.mp4`).
public struct StudioTakeSummary: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let directory: String
    public let screenPath: String?
    public let cameraPath: String?
    public let microphonePath: String?
    public let systemAudioPath: String?
    public let exportPath: String?
    public let transcriptPath: String?
    public let scene: PortableSceneSnapshot
    public let cuts: [TimelineCut]

    public init(
        id: String,
        title: String,
        directory: String,
        screenPath: String?,
        cameraPath: String?,
        microphonePath: String?,
        systemAudioPath: String?,
        exportPath: String?,
        transcriptPath: String?,
        scene: PortableSceneSnapshot,
        cuts: [TimelineCut]
    ) {
        self.id = id
        self.title = title
        self.directory = directory
        self.screenPath = screenPath
        self.cameraPath = cameraPath
        self.microphonePath = microphonePath
        self.systemAudioPath = systemAudioPath
        self.exportPath = exportPath
        self.transcriptPath = transcriptPath
        self.scene = scene
        self.cuts = cuts
    }
}

public struct StudioMistakeSummary: Codable, Equatable, Sendable {
    public let kind: String
    public let start: Double
    public let end: Double
    public let text: String

    public init(_ mistake: Mistake) {
        switch mistake.kind {
        case .retake: self.kind = "retake"
        case .sound: self.kind = "sound"
        case .filler: self.kind = "filler"
        }
        self.start = mistake.start
        self.end = mistake.end
        self.text = mistake.text
    }
}

public struct StudioKeptRangeSummary: Codable, Equatable, Sendable {
    public let takeStart: Double
    public let takeEnd: Double
    public let outputStart: Double
    public let outputEnd: Double
}

public struct StudioRemovedRangeSummary: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let duration: Double
}

public struct StudioTimeMapSummary: Codable, Equatable, Sendable {
    public let takeDuration: Double
    public let editedDuration: Double
    public let removedDuration: Double
    public let keptRanges: [StudioKeptRangeSummary]
    public let removedRanges: [StudioRemovedRangeSummary]

    public init(timeMap: TimelineTimeMap) {
        self.takeDuration = timeMap.takeDuration.seconds
        self.editedDuration = timeMap.outputDuration.seconds
        self.removedDuration = max(0, timeMap.takeDuration.seconds - timeMap.outputDuration.seconds)
        self.keptRanges = timeMap.keptRanges.map {
            StudioKeptRangeSummary(
                takeStart: $0.takeStart.seconds,
                takeEnd: $0.takeEnd.seconds,
                outputStart: $0.outputStart.seconds,
                outputEnd: $0.outputEnd.seconds
            )
        }
        self.removedRanges = timeMap.removedRanges.map {
            StudioRemovedRangeSummary(start: $0.start, end: $0.end, duration: $0.duration)
        }
    }
}

public struct StudioMistakeCutsResult: Codable, Equatable, Sendable {
    public let cuts: [TimelineCut]
    public let addedCount: Int
    public let timeMap: StudioTimeMapSummary
}

public struct StudioSrtExportResult: Codable, Equatable, Sendable {
    public let outputPath: String
    public let cueCount: Int
}

public struct StudioSilenceCutsResult: Codable, Equatable, Sendable {
    public let cuts: [TimelineCut]
    public let silenceCount: Int
    public let timeMap: StudioTimeMapSummary
}

public struct StudioCursorZoomPayload: Codable, Equatable, Sendable {
    public let sampleCount: Int
    public let clickCount: Int
    public let events: [PortableZoomEvent]
}

public struct StudioOpenTakePayload: Codable, Equatable, Sendable {
    public let take: StudioTakeSummary
    public let renderScene: PortableRenderScene
    public let transcript: RecordingTranscript?
    public let mistakes: [StudioMistakeSummary]
    public let timeMap: StudioTimeMapSummary?
    public let captions: CaptionTrack
}

/// Typed JSON-RPC request handled by `StudioBridge` for the Windows WebView2 host and CLI.
public enum StudioBridgeCommand: Codable, Sendable {
    case listTakes(root: String)
    case openTake(directory: String)
    case resolveScene(scene: PortableSceneSnapshot, screenAspect: Double?, cameraAspect: Double?)
    case applyPreset(preset: String, layout: String)
    case saveProject(directory: String, scene: PortableSceneSnapshot, cuts: [TimelineCut])
    case computeTimeMap(duration: Double, cuts: [TimelineCut])
    case applyMistakeCuts(directory: String, kinds: [String])
    case saveCaptions(directory: String, captions: CaptionTrack)
    case exportSrt(directory: String, captions: CaptionTrack, cuts: [TimelineCut], duration: Double)
    case importWhisperJson(directory: String, whisperJsonPath: String, duration: Double?)
    case detectSilenceCuts(directory: String, rmsDb: [Double], frameDuration: Double, thresholdDb: Double?, minimumDuration: Double?)
    case loadCursorZoom(directory: String, targetScale: Double?)

    private enum CodingKeys: String, CodingKey {
        case command, root, directory, scene, screenAspect, cameraAspect, cuts, preset, layout, duration, kinds, captions, whisperJsonPath, rmsDb, frameDuration, thresholdDb, minimumDuration, targetScale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let cmd = try c.decode(String.self, forKey: .command)
        switch cmd {
        case "listTakes":
            self = .listTakes(root: try c.decode(String.self, forKey: .root))
        case "openTake":
            self = .openTake(directory: try c.decode(String.self, forKey: .directory))
        case "resolveScene":
            self = .resolveScene(
                scene: try c.decode(PortableSceneSnapshot.self, forKey: .scene),
                screenAspect: try c.decodeIfPresent(Double.self, forKey: .screenAspect),
                cameraAspect: try c.decodeIfPresent(Double.self, forKey: .cameraAspect)
            )
        case "applyPreset":
            self = .applyPreset(
                preset: try c.decode(String.self, forKey: .preset),
                layout: try c.decodeIfPresent(String.self, forKey: .layout) ?? CaptureLayout.horizontal.rawValue
            )
        case "saveProject":
            self = .saveProject(
                directory: try c.decode(String.self, forKey: .directory),
                scene: try c.decode(PortableSceneSnapshot.self, forKey: .scene),
                cuts: try c.decodeIfPresent([TimelineCut].self, forKey: .cuts) ?? []
            )
        case "computeTimeMap":
            self = .computeTimeMap(
                duration: try c.decode(Double.self, forKey: .duration),
                cuts: try c.decodeIfPresent([TimelineCut].self, forKey: .cuts) ?? []
            )
        case "applyMistakeCuts":
            self = .applyMistakeCuts(
                directory: try c.decode(String.self, forKey: .directory),
                kinds: try c.decodeIfPresent([String].self, forKey: .kinds) ?? ["retake", "filler", "sound"]
            )
        case "saveCaptions":
            self = .saveCaptions(
                directory: try c.decode(String.self, forKey: .directory),
                captions: try c.decode(CaptionTrack.self, forKey: .captions)
            )
        case "exportSrt":
            self = .exportSrt(
                directory: try c.decode(String.self, forKey: .directory),
                captions: try c.decode(CaptionTrack.self, forKey: .captions),
                cuts: try c.decodeIfPresent([TimelineCut].self, forKey: .cuts) ?? [],
                duration: try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
            )
        case "importWhisperJson":
            self = .importWhisperJson(
                directory: try c.decode(String.self, forKey: .directory),
                whisperJsonPath: try c.decode(String.self, forKey: .whisperJsonPath),
                duration: try c.decodeIfPresent(Double.self, forKey: .duration)
            )
        case "detectSilenceCuts":
            self = .detectSilenceCuts(
                directory: try c.decode(String.self, forKey: .directory),
                rmsDb: try c.decode([Double].self, forKey: .rmsDb),
                frameDuration: try c.decodeIfPresent(Double.self, forKey: .frameDuration) ?? 0.05,
                thresholdDb: try c.decodeIfPresent(Double.self, forKey: .thresholdDb),
                minimumDuration: try c.decodeIfPresent(Double.self, forKey: .minimumDuration)
            )
        case "loadCursorZoom":
            self = .loadCursorZoom(
                directory: try c.decode(String.self, forKey: .directory),
                targetScale: try c.decodeIfPresent(Double.self, forKey: .targetScale)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .command,
                in: c,
                debugDescription: "Unknown StudioBridge command: \(cmd)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .listTakes(let root):
            try c.encode("listTakes", forKey: .command)
            try c.encode(root, forKey: .root)
        case .openTake(let directory):
            try c.encode("openTake", forKey: .command)
            try c.encode(directory, forKey: .directory)
        case .resolveScene(let scene, let screenAspect, let cameraAspect):
            try c.encode("resolveScene", forKey: .command)
            try c.encode(scene, forKey: .scene)
            try c.encodeIfPresent(screenAspect, forKey: .screenAspect)
            try c.encodeIfPresent(cameraAspect, forKey: .cameraAspect)
        case .applyPreset(let preset, let layout):
            try c.encode("applyPreset", forKey: .command)
            try c.encode(preset, forKey: .preset)
            try c.encode(layout, forKey: .layout)
        case .saveProject(let directory, let scene, let cuts):
            try c.encode("saveProject", forKey: .command)
            try c.encode(directory, forKey: .directory)
            try c.encode(scene, forKey: .scene)
            try c.encode(cuts, forKey: .cuts)
        case .computeTimeMap(let duration, let cuts):
            try c.encode("computeTimeMap", forKey: .command)
            try c.encode(duration, forKey: .duration)
            try c.encode(cuts, forKey: .cuts)
        case .applyMistakeCuts(let directory, let kinds):
            try c.encode("applyMistakeCuts", forKey: .command)
            try c.encode(directory, forKey: .directory)
            try c.encode(kinds, forKey: .kinds)
        case .saveCaptions(let directory, let captions):
            try c.encode("saveCaptions", forKey: .command)
            try c.encode(directory, forKey: .directory)
            try c.encode(captions, forKey: .captions)
        case .exportSrt(let directory, let captions, let cuts, let duration):
            try c.encode("exportSrt", forKey: .command)
            try c.encode(directory, forKey: .directory)
            try c.encode(captions, forKey: .captions)
            try c.encode(cuts, forKey: .cuts)
            try c.encode(duration, forKey: .duration)
        case .importWhisperJson(let directory, let whisperJsonPath, let duration):
            try c.encode("importWhisperJson", forKey: .command)
            try c.encode(directory, forKey: .directory)
            try c.encode(whisperJsonPath, forKey: .whisperJsonPath)
            try c.encodeIfPresent(duration, forKey: .duration)
        case .detectSilenceCuts(let directory, let rmsDb, let frameDuration, let thresholdDb, let minimumDuration):
            try c.encode("detectSilenceCuts", forKey: .command)
            try c.encode(directory, forKey: .directory)
            try c.encode(rmsDb, forKey: .rmsDb)
            try c.encode(frameDuration, forKey: .frameDuration)
            try c.encodeIfPresent(thresholdDb, forKey: .thresholdDb)
            try c.encodeIfPresent(minimumDuration, forKey: .minimumDuration)
        case .loadCursorZoom(let directory, let targetScale):
            try c.encode("loadCursorZoom", forKey: .command)
            try c.encode(directory, forKey: .directory)
            try c.encodeIfPresent(targetScale, forKey: .targetScale)
        }
    }
}

/// Pure-Swift bridge connecting Windows WebView2 / CLI directly to `BlitzRecorderDomain` and `BlitzRecorderEngine`.
public enum StudioBridge: Sendable {
    public static func handleJSON(_ input: String) -> String {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]

        do {
            let command = try decoder.decode(StudioBridgeCommand.self, from: Data(input.utf8))
            let data: Data
            switch command {
            case .listTakes(let root):
                let takes = scanTakes(in: URL(fileURLWithPath: root, isDirectory: true))
                data = try encoder.encode(Envelope(ok: true, payload: takes, error: nil))
            case .openTake(let directory):
                let payload = try openTake(at: URL(fileURLWithPath: directory, isDirectory: true))
                data = try encoder.encode(Envelope(ok: true, payload: payload, error: nil))
            case .resolveScene(let scene, let screenAspect, let cameraAspect):
                var aspects: [PortableLayerKind: Double] = [:]
                if let screenAspect { aspects[.screen] = screenAspect }
                if let cameraAspect { aspects[.camera] = cameraAspect }
                let resolved = PortableSceneResolver.resolve(scene: scene, sourceAspects: aspects, origin: .upperLeft)
                data = try encoder.encode(Envelope(ok: true, payload: resolved, error: nil))
            case .applyPreset(let presetRaw, let layoutRaw):
                let preset = ScenePreset(rawValue: presetRaw) ?? .cameraInset
                let layout = CaptureLayout(rawValue: layoutRaw) ?? .horizontal
                let snapshot = preset.portableSnapshot(for: layout)
                data = try encoder.encode(Envelope(ok: true, payload: snapshot, error: nil))
            case .saveProject(let directory, let scene, let cuts):
                try saveProjectEdits(
                    in: URL(fileURLWithPath: directory, isDirectory: true),
                    scene: scene,
                    cuts: cuts
                )
                data = try encoder.encode(Envelope(ok: true, payload: SaveAck(saved: true), error: nil))
            case .computeTimeMap(let duration, let cuts):
                let timeMap = TimelineTimeMap(takeDuration: MediaTime(seconds: max(0, duration)), cuts: cuts)
                data = try encoder.encode(Envelope(ok: true, payload: StudioTimeMapSummary(timeMap: timeMap), error: nil))
            case .applyMistakeCuts(let directory, let kinds):
                let result = try applyMistakeCuts(
                    in: URL(fileURLWithPath: directory, isDirectory: true),
                    kinds: Set(kinds)
                )
                data = try encoder.encode(Envelope(ok: true, payload: result, error: nil))
            case .saveCaptions(let directory, let captions):
                try saveCaptions(in: URL(fileURLWithPath: directory, isDirectory: true), captions: captions)
                data = try encoder.encode(Envelope(ok: true, payload: SaveAck(saved: true), error: nil))
            case .exportSrt(let directory, let captions, let cuts, let duration):
                let result = try exportSrt(
                    in: URL(fileURLWithPath: directory, isDirectory: true),
                    captions: captions,
                    cuts: cuts,
                    duration: duration
                )
                data = try encoder.encode(Envelope(ok: true, payload: result, error: nil))
            case .importWhisperJson(let directory, let whisperJsonPath, let duration):
                let payload = try importWhisperJson(
                    in: URL(fileURLWithPath: directory, isDirectory: true),
                    whisperJsonURL: URL(fileURLWithPath: whisperJsonPath),
                    fallbackDuration: duration ?? 0
                )
                data = try encoder.encode(Envelope(ok: true, payload: payload, error: nil))
            case .detectSilenceCuts(let directory, let rmsDb, let frameDuration, let thresholdDb, let minimumDuration):
                let result = try applySilenceCuts(
                    in: URL(fileURLWithPath: directory, isDirectory: true),
                    rmsDb: rmsDb,
                    frameDuration: frameDuration,
                    thresholdDb: thresholdDb,
                    minimumDuration: minimumDuration
                )
                data = try encoder.encode(Envelope(ok: true, payload: result, error: nil))
            case .loadCursorZoom(let directory, let targetScale):
                let payload = loadCursorZoom(
                    in: URL(fileURLWithPath: directory, isDirectory: true),
                    targetScale: targetScale ?? 1.65
                )
                data = try encoder.encode(Envelope(ok: true, payload: payload, error: nil))
            }
            return String(decoding: data, as: UTF8.self)
        } catch {
            let errData = (try? encoder.encode(Envelope<SaveAck>(ok: false, payload: nil, error: error.localizedDescription)))
                ?? Data("{\"ok\":false,\"error\":\"encoding failure\"}".utf8)
            return String(decoding: errData, as: UTF8.self)
        }
    }

    public static func scanTakes(in root: URL) -> [StudioTakeSummary] {
        let fm = FileManager.default
        let searchRoots = [
            root,
            root.appendingPathComponent("BlitzRecorder Source Takes", isDirectory: true)
        ]
        var results: [StudioTakeSummary] = []
        var seen = Set<String>()

        for searchRoot in searchRoots {
            guard let items = try? fm.contentsOfDirectory(
                at: searchRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items {
                guard (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let key = item.standardizedFileURL.path
                guard seen.insert(key).inserted else { continue }
                if let summary = try? loadTakeSummary(at: item) {
                    results.append(summary)
                }
            }
        }
        return results.sorted { $0.id > $1.id }
    }

    public static func loadTakeSummary(at directory: URL) throws -> StudioTakeSummary {
        let fm = FileManager.default
        let projectURL = directory.appendingPathComponent(TakeFolderLayout.projectName)
        let project = try? TakeJSON.read(PortableProject.self, from: projectURL)

        let screen = existingFile(in: directory, names: [TakeFolderLayout.screenName, "screen.mov"])
        let camera = existingFile(in: directory, names: [TakeFolderLayout.cameraName, "camera.mov"])
        let mic = existingFile(in: directory, names: [TakeFolderLayout.microphoneName])
        let sys = existingFile(in: directory, names: [TakeFolderLayout.systemAudioName])
        let exported = existingFile(in: directory, names: [TakeFolderLayout.exportName])
        let transcript = existingFile(in: directory, names: [TakeFolderLayout.transcriptName])

        guard project != nil || screen != nil || camera != nil else {
            throw BridgeError.notATakeDirectory(directory.path)
        }

        // Read optional title or studioScene without breaking Mac-only keys.
        var title = directory.lastPathComponent
        var scene = project.map { PortableSceneSnapshot(portableLayout: $0.scene) } ?? .screenWithCameraPip

        if fm.fileExists(atPath: projectURL.path),
           let raw = try? Data(contentsOf: projectURL),
           let dict = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            if let t = dict["title"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                title = t
            }
            if let studioObj = dict["studioScene"] as? [String: Any],
               let studioData = try? JSONSerialization.data(withJSONObject: studioObj),
               let decoded = try? JSONDecoder().decode(PortableSceneSnapshot.self, from: studioData) {
                scene = decoded
            }
        }

        scene.screenEnabled = scene.screenEnabled && screen != nil
        scene.cameraEnabled = scene.cameraEnabled && camera != nil
        if !scene.screenEnabled && !scene.cameraEnabled {
            if screen != nil {
                scene = PortableSceneSnapshot(portableLayout: .screenOnly)
            } else if camera != nil {
                scene = .cameraOnly
            }
        }

        return StudioTakeSummary(
            id: directory.lastPathComponent,
            title: title,
            directory: directory.path,
            screenPath: screen?.path,
            cameraPath: camera?.path,
            microphonePath: mic?.path,
            systemAudioPath: sys?.path,
            exportPath: exported?.path,
            transcriptPath: transcript?.path,
            scene: scene,
            cuts: project?.cuts ?? []
        )
    }

    public static func openTake(at directory: URL) throws -> StudioOpenTakePayload {
        let summary = try loadTakeSummary(at: directory)
        let renderScene = PortableSceneResolver.resolve(scene: summary.scene, origin: .upperLeft)
        var transcript: RecordingTranscript? = nil
        if let transcriptPath = summary.transcriptPath {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let data = try? Data(contentsOf: URL(fileURLWithPath: transcriptPath)) {
                transcript = try? decoder.decode(RecordingTranscript.self, from: data)
            }
        }
        let mistakes = transcript.map {
            MistakeDetection.find(.init(transcript: $0, levels: nil)).mistakes.map(StudioMistakeSummary.init)
        } ?? []
        let timeMap: StudioTimeMapSummary? = transcript.map {
            StudioTimeMapSummary(
                timeMap: TimelineTimeMap(takeDuration: MediaTime(seconds: max(0, $0.duration)), cuts: summary.cuts)
            )
        }
        var captions = loadCaptions(in: directory)
        if captions.cues.isEmpty, let transcript {
            captions.cues = CaptionGenerator.cues(transcript)
        }

        return StudioOpenTakePayload(
            take: summary,
            renderScene: renderScene,
            transcript: transcript,
            mistakes: mistakes,
            timeMap: timeMap,
            captions: captions
        )
    }

    public static func loadCaptions(in directory: URL) -> CaptionTrack {
        let projectURL = directory.appendingPathComponent(TakeFolderLayout.projectName)
        guard let raw = try? Data(contentsOf: projectURL),
              let dict = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            return .empty
        }
        if let edits = dict["edits"] as? [String: Any],
           let capObj = edits["captions"] as? [String: Any],
           let capData = try? JSONSerialization.data(withJSONObject: capObj),
           let decoded = try? JSONDecoder().decode(CaptionTrack.self, from: capData) {
            return decoded
        }
        if let capObj = dict["captions"] as? [String: Any],
           let capData = try? JSONSerialization.data(withJSONObject: capObj),
           let decoded = try? JSONDecoder().decode(CaptionTrack.self, from: capData) {
            return decoded
        }
        return .empty
    }

    public static func saveCaptions(in directory: URL, captions: CaptionTrack) throws {
        let projectURL = directory.appendingPathComponent(TakeFolderLayout.projectName)
        var root = try readProjectForUpdate(projectURL)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(captions))
        root["captions"] = encoded
        if var edits = root["edits"] as? [String: Any] {
            edits["captions"] = encoded
            root["edits"] = edits
        }
        let outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: projectURL, options: .atomic)
    }

    public static func exportSrt(
        in directory: URL,
        captions: CaptionTrack,
        cuts: [TimelineCut],
        duration: Double
    ) throws -> StudioSrtExportResult {
        let cues = CaptionSubtitleExporter.editedOutputCues(track: captions, cuts: cuts, takeDuration: duration)
        let srt = CaptionSubtitleExporter.srt(track: captions, cuts: cuts, takeDuration: duration)
        let outURL = directory.appendingPathComponent("captions.srt")
        try Data(srt.utf8).write(to: outURL, options: .atomic)
        return StudioSrtExportResult(outputPath: outURL.path, cueCount: cues.count)
    }

    public static func importWhisperJson(
        in directory: URL,
        whisperJsonURL: URL,
        fallbackDuration: Double
    ) throws -> StudioOpenTakePayload {
        let jsonData = try Data(contentsOf: whisperJsonURL)
        let mediaName = FileManager.default.fileExists(atPath: directory.appendingPathComponent("screen.mp4").path)
            ? "screen.mp4"
            : "screen.mov"
        let transcript = try WhisperTranscriptImporter.parse(
            jsonData: jsonData,
            mediaPath: mediaName,
            fallbackDuration: fallbackDuration
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let transcriptURL = directory.appendingPathComponent(TakeFolderLayout.transcriptName)
        try encoder.encode(transcript).write(to: transcriptURL, options: .atomic)

        var captions = loadCaptions(in: directory)
        captions.cues = CaptionGenerator.cues(transcript)
        try saveCaptions(in: directory, captions: captions)
        return try openTake(at: directory)
    }

    public static func applySilenceCuts(
        in directory: URL,
        rmsDb: [Double],
        frameDuration: Double,
        thresholdDb: Double?,
        minimumDuration: Double?
    ) throws -> StudioSilenceCutsResult {
        let opened = try openTake(at: directory)
        var settings = SilenceRemovalSettings.standard
        if let thresholdDb {
            settings.automaticThreshold = false
            settings.threshold = thresholdDb
            settings.customized = true
        }
        if let minimumDuration {
            settings.minimumDuration = minimumDuration
            settings.customized = true
        }
        let protected = opened.transcript?.silenceProtectedRanges ?? []
        let silenceCuts = PortableSilenceDetector.detect(
            rmsDb: rmsDb,
            frameDuration: frameDuration,
            settings: settings,
            protectedRanges: protected
        )
        // Preserve manual user cuts while replacing prior automatic silence cuts cleanly.
        var merged = opened.take.cuts.filter { !($0.kind == .silence && $0.source == .automatic) }
        merged.append(contentsOf: silenceCuts)
        merged.sort { $0.start < $1.start }
        try saveProjectEdits(in: directory, scene: opened.take.scene, cuts: merged)
        let totalDuration = max(Double(rmsDb.count) * frameDuration, opened.transcript?.duration ?? 0)
        let timeMap = StudioTimeMapSummary(
            timeMap: TimelineTimeMap(takeDuration: MediaTime(seconds: max(0, totalDuration)), cuts: merged)
        )
        return StudioSilenceCutsResult(cuts: merged, silenceCount: silenceCuts.count, timeMap: timeMap)
    }

    public static func loadCursorZoom(
        in directory: URL,
        targetScale: Double = 1.65
    ) -> StudioCursorZoomPayload {
        let cursorURL = directory.appendingPathComponent("cursor-track.json")
        guard let data = try? Data(contentsOf: cursorURL),
              let track = try? JSONDecoder().decode(PortableCursorTrack.self, from: data) else {
            return StudioCursorZoomPayload(sampleCount: 0, clickCount: 0, events: [])
        }
        let clicks = track.samples.filter(\.clicked).count
        let events = PortableCursorZoomEvaluator.buildEvents(from: track, targetScale: targetScale)
        return StudioCursorZoomPayload(sampleCount: track.samples.count, clickCount: clicks, events: events)
    }

    public static func applyMistakeCuts(
        in directory: URL,
        kinds: Set<String>
    ) throws -> StudioMistakeCutsResult {
        let opened = try openTake(at: directory)
        var mergedCuts = opened.take.cuts
        var added = 0
        for mistake in opened.mistakes where kinds.contains(mistake.kind) {
            guard mistake.end > mistake.start + 0.02 else { continue }
            let alreadyCovered = mergedCuts.contains { existing in
                existing.isEnabled && existing.start <= mistake.start + 0.05 && existing.end >= mistake.end - 0.05
            }
            if !alreadyCovered {
                mergedCuts.append(
                    TimelineCut(
                        start: mistake.start,
                        end: mistake.end,
                        kind: .manual,
                        source: .automatic,
                        isEnabled: true
                    )
                )
                added += 1
            }
        }
        mergedCuts.sort { $0.start < $1.start }
        try saveProjectEdits(in: directory, scene: opened.take.scene, cuts: mergedCuts)
        let duration = opened.transcript?.duration ?? (mergedCuts.map(\.end).max() ?? 0)
        let timeMap = StudioTimeMapSummary(
            timeMap: TimelineTimeMap(takeDuration: MediaTime(seconds: max(0, duration)), cuts: mergedCuts)
        )
        return StudioMistakeCutsResult(cuts: mergedCuts, addedCount: added, timeMap: timeMap)
    }

    /// Atomically updates `project.blitzrecorder.json` while preserving every existing Mac-specific key.
    public static func saveProjectEdits(
        in directory: URL,
        scene: PortableSceneSnapshot,
        cuts: [TimelineCut]
    ) throws {
        let projectURL = directory.appendingPathComponent(TakeFolderLayout.projectName)
        var root = try readProjectForUpdate(projectURL)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        root["scene"] = try JSONSerialization.jsonObject(with: encoder.encode(scene.portableLayout))
        root["studioScene"] = try JSONSerialization.jsonObject(with: encoder.encode(scene))
        root["cuts"] = try JSONSerialization.jsonObject(with: encoder.encode(cuts))

        let outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: projectURL, options: .atomic)
    }

    private static func readProjectForUpdate(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ["version": 1, "sources": []]
        }
        let existing = try Data(contentsOf: url)
        guard let root = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return root
    }

    private static func existingFile(in directory: URL, names: [String]) -> URL? {
        let fm = FileManager.default
        for name in names {
            let candidate = directory.appendingPathComponent(name)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private struct Envelope<T: Encodable>: Encodable {
        let ok: Bool
        let payload: T?
        let error: String?
    }

    private struct SaveAck: Encodable {
        let saved: Bool
    }

    public enum BridgeError: LocalizedError {
        case notATakeDirectory(String)

        public var errorDescription: String? {
            switch self {
            case .notATakeDirectory(let path):
                return "Directory is not a BlitzRecorder take: \(path)"
            }
        }
    }
}
