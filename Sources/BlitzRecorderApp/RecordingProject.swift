import CoreGraphics
import Foundation

struct SourceTakeManifest: Codable, Equatable {
    struct SourceFile: Codable, Equatable {
        let role: String
        let path: String
        var bookmarkData: Data? = nil
    }

    let version: Int
    let updatedAt: Date
    let layout: String
    let outputResolution: String
    let outputVideoFormat: String
    let framesPerSecond: Int
    let enabledSources: [String]
    let sources: [SourceFile]
    let finalVideoPath: String?
}

struct RecordingProject: Codable, Equatable {
    struct SourceFile: Codable, Equatable {
        let role: String
        var path: String
        var exists: Bool
        var bookmarkData: Data? = nil
        var resourceAccess: RecordingSourceAccess? = nil

        enum CodingKeys: String, CodingKey {
            case role, path, exists, bookmarkData
        }
    }

    struct SettingsSnapshot: Codable, Equatable {
        var layout: String
        let outputResolution: String
        let outputVideoFormat: String
        var audioQuality: String? = nil
        let framesPerSecond: Int
        var enabledSources: [String]
        let hiddenSources: [String]
        let microphoneGain: Double?
        let systemAudioGain: Double?
        let canvasBackgroundStyle: String
        let canvasBackgroundAnimated: Bool
        let canvasPadding: Double
        let screenCornerRadius: Double?
        let screenShadowEnabled: Bool?
        let screenContentMode: String?
        let cameraContentMode: String
        let cameraFramePadding: Double
        let cameraShadowEnabled: Bool
        let cameraCornerRadius: Double?
    }

    struct ExportRecord: Codable, Equatable, Identifiable {
        let id: UUID
        let createdAt: Date
        let path: String
        let format: String
        let resolution: String
        let framesPerSecond: Int
        let quality: String
        let fileSizeBytes: Int64?
        var layout: String? = nil
        var width: Int? = nil
        var height: Int? = nil
        /// Set when the person picked a file size instead of the quality tier's default.
        var videoBitrate: Int? = nil
        /// Missing on exports made before speed was recorded, which ran at 1×.
        var playbackRate: Double? = nil
        /// The project's `editRevision` the export was rendered from. Missing on exports made before it was recorded,
        /// whose edits are unknown.
        var editRevision: Int? = nil
    }

    let version: Int
    let id: UUID
    let createdAt: Date
    let updatedAt: Date
    let title: String
    let projectPath: String
    let takeDirectoryPath: String
    let finalVideoPath: String?
    let timelineTrimOffsetSeconds: Double
    let sourceTimelineOffsetSeconds: [String: Double]
    var settings: SettingsSnapshot
    let sources: [SourceFile]
    var sceneEvents: [SceneEventSnapshot]
    let chapters: [ChapterSnapshot]
    let editorTimeline: TimelineSnapshot
    let editorState: EditorStateSnapshot
    let exports: [ExportRecord]
    var timelineEdits: TimelineEditsSnapshot
    let analysis: AnalysisSnapshot
    /// Where each angle of a multicam project sits on the timeline; empty for recorded takes.
    var cameraAngles: [CameraAngleRecord] = []
    /// The angle whose sound plays as the program audio in a multicam project.
    var programAudioRole: String?
    /// Counts saved changes to what the editor edits (scenes, settings, chapters, editor state and timeline edits).
    /// Exports and renames leave it alone because editor writes keep those fields from disk.
    var editRevision = 0

    enum CodingKeys: String, CodingKey {
        case version
        case id
        case createdAt
        case updatedAt
        case title
        case projectPath
        case takeDirectoryPath
        case finalVideoPath
        case timelineTrimOffsetSeconds
        case sourceTimelineOffsetSeconds
        case settings
        case sources
        case sceneEvents
        case chapters
        case editorTimeline = "timeline"
        case editorState
        case exports
        case timelineEdits
        case analysis
        case editRevision
        case cameraAngles
        case programAudioRole
        case cuts
        case scene
    }

    init(
        version: Int,
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        title: String,
        projectPath: String,
        takeDirectoryPath: String,
        finalVideoPath: String?,
        settings: SettingsSnapshot,
        sources: [SourceFile],
        sceneEvents: [SceneEventSnapshot],
        chapters: [ChapterSnapshot] = [],
        editorTimeline: TimelineSnapshot = .empty,
        editorState: EditorStateSnapshot = .empty,
        exports: [ExportRecord] = [],
        timelineTrimOffsetSeconds: Double = 0,
        sourceTimelineOffsetSeconds: [String: Double] = [:],
        timelineEdits: TimelineEditsSnapshot = .empty,
        analysis: AnalysisSnapshot = .empty
    ) {
        self.timelineEdits = timelineEdits
        self.analysis = analysis
        self.version = version
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.title = title
        self.projectPath = projectPath
        self.takeDirectoryPath = takeDirectoryPath
        self.finalVideoPath = finalVideoPath
        self.timelineTrimOffsetSeconds = timelineTrimOffsetSeconds
        self.sourceTimelineOffsetSeconds = sourceTimelineOffsetSeconds
        self.settings = settings
        self.sources = sources
        self.sceneEvents = sceneEvents
        self.chapters = chapters
        self.editorTimeline = editorTimeline
        self.editorState = editorState
        self.exports = exports
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decode(Int.self, forKey: .version)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.title = try container.decode(String.self, forKey: .title)
        self.projectPath = try container.decode(String.self, forKey: .projectPath)
        self.takeDirectoryPath = try container.decode(String.self, forKey: .takeDirectoryPath)
        self.finalVideoPath = try container.decodeIfPresent(String.self, forKey: .finalVideoPath)
        self.timelineTrimOffsetSeconds = try container.decodeIfPresent(
            Double.self,
            forKey: .timelineTrimOffsetSeconds
        ) ?? 0
        self.sourceTimelineOffsetSeconds = try container.decodeIfPresent(
            [String: Double].self,
            forKey: .sourceTimelineOffsetSeconds
        ) ?? [:]
        self.settings = try container.decode(SettingsSnapshot.self, forKey: .settings)
        self.sources = try container.decode([SourceFile].self, forKey: .sources)
        self.sceneEvents = try container.decode([SceneEventSnapshot].self, forKey: .sceneEvents)
        self.chapters = try container.decodeIfPresent([ChapterSnapshot].self, forKey: .chapters) ?? []
        self.editorTimeline = try container.decodeIfPresent(TimelineSnapshot.self, forKey: .editorTimeline) ?? .empty
        self.editorState = try container.decodeIfPresent(EditorStateSnapshot.self, forKey: .editorState) ?? .empty
        self.exports = try container.decodeIfPresent([ExportRecord].self, forKey: .exports) ?? []
        self.timelineEdits = try container.decodeIfPresent(TimelineEditsSnapshot.self, forKey: .timelineEdits) ?? .empty
        self.analysis = try container.decodeIfPresent(AnalysisSnapshot.self, forKey: .analysis) ?? .empty
        self.editRevision = try container.decodeIfPresent(Int.self, forKey: .editRevision) ?? 0
        self.cameraAngles = try container.decodeIfPresent([CameraAngleRecord].self, forKey: .cameraAngles) ?? []
        self.programAudioRole = try container.decodeIfPresent(String.self, forKey: .programAudioRole)
        _ = try container.decodeIfPresent([TimelineCut].self, forKey: .cuts)
        _ = try container.decodeIfPresent(PortableSceneLayout.self, forKey: .scene)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(id, forKey: .id)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(title, forKey: .title)
        try container.encode(projectPath, forKey: .projectPath)
        try container.encode(takeDirectoryPath, forKey: .takeDirectoryPath)
        try container.encodeIfPresent(finalVideoPath, forKey: .finalVideoPath)
        try container.encode(timelineTrimOffsetSeconds, forKey: .timelineTrimOffsetSeconds)
        try container.encode(sourceTimelineOffsetSeconds, forKey: .sourceTimelineOffsetSeconds)
        try container.encode(settings, forKey: .settings)
        try container.encode(sources, forKey: .sources)
        try container.encode(sceneEvents, forKey: .sceneEvents)
        try container.encode(chapters, forKey: .chapters)
        try container.encode(editorTimeline, forKey: .editorTimeline)
        try container.encode(editorState, forKey: .editorState)
        try container.encode(exports, forKey: .exports)
        if !timelineEdits.isEmpty {
            try container.encode(timelineEdits, forKey: .timelineEdits)
        }
        if !analysis.isEmpty {
            try container.encode(analysis, forKey: .analysis)
        }
        try container.encode(editRevision, forKey: .editRevision)
        if !cameraAngles.isEmpty {
            try container.encode(cameraAngles, forKey: .cameraAngles)
        }
        try container.encodeIfPresent(programAudioRole, forKey: .programAudioRole)
        try container.encode(timelineEdits.edits.cuts, forKey: .cuts)
        try container.encode(portableSceneLayout, forKey: .scene)
    }

    func hasSameEdits(as other: RecordingProject) -> Bool {
        sceneEvents == other.sceneEvents && settings == other.settings && chapters == other.chapters
            && editorState == other.editorState && timelineEdits == other.timelineEdits
            && cameraAngles == other.cameraAngles && programAudioRole == other.programAudioRole
    }

    /// This copy's edits on top of what `saved` says about everything else: a rename, a finished export or new
    /// analysis saved while this edit waited keeps its values.
    func keepingSavedMetadata(from saved: RecordingProject) -> RecordingProject {
        var merged = RecordingProject(
            version: version, id: id, createdAt: createdAt, updatedAt: max(updatedAt, saved.updatedAt),
            title: saved.title, projectPath: projectPath, takeDirectoryPath: takeDirectoryPath,
            finalVideoPath: saved.finalVideoPath, settings: settings, sources: sources, sceneEvents: sceneEvents,
            chapters: chapters, editorTimeline: editorTimeline, editorState: editorState, exports: saved.exports,
            timelineTrimOffsetSeconds: timelineTrimOffsetSeconds, sourceTimelineOffsetSeconds: sourceTimelineOffsetSeconds,
            timelineEdits: timelineEdits, analysis: saved.analysis
        )
        merged.editRevision = editRevision
        merged.cameraAngles = cameraAngles
        merged.programAudioRole = programAudioRole
        return merged
    }

    var portableSceneLayout: PortableSceneLayout {
        let layout = selectedOutputLayout
        let variant = edits.outputVariants.first { $0.layout == layout }
        guard let snapshot = (variant?.scenes ?? sceneEvents).last?.scene else {
            return .screenOnly
        }
        let dimensions = (OutputResolution(rawValue: settings.outputResolution) ?? .p1080).dimensions(for: layout)
        let screen = snapshot.sceneLayout.screenFrame.rect
        let camera = snapshot.sceneLayout.cameraFrame.rect
        let cameraOn = snapshot.enabledSources.contains(CaptureSource.camera.rawValue)
        return PortableSceneLayout(
            canvasWidth: dimensions.width,
            canvasHeight: dimensions.height,
            screen: NormalizedRect(
                x: screen.minX,
                y: 1 - screen.maxY,
                width: screen.width,
                height: screen.height
            ),
            camera: cameraOn
                ? NormalizedRect(
                    x: camera.minX,
                    y: 1 - camera.maxY,
                    width: camera.width,
                    height: camera.height
                )
                : nil,
            cameraShape: snapshot.sceneLayout.sceneCameraMask.portableShape
        )
    }

    var edits: TimelineEdits {
        timelineEdits.edits
    }

    private struct DesktopImport: Decodable {
        struct Editor: Decodable {
            let hiddenVideoSources: [String]?
            let mutedAudioSources: [String]
            let backgroundMusicPath: String?
            let backgroundMusicVolume: Double?
            let exportRecipe: ExportRecipeSnapshot?
            let audioLevels: EditorAudioLevels?
        }

        struct Transfer: Decodable {
            let version: Int
            let settings: SettingsSnapshot
            let sceneEvents: [SceneEventSnapshot]
            let timelineEdits: TimelineEditsSnapshot
            let editorState: Editor
            let updatedAt: Date
            let hasCanvasMasks: Bool
        }

        struct Effects: Decodable {
            struct Mask: Decodable { let source: String? }
            struct Browser: Decodable {
                struct Options: Decodable { let enabled: Bool }
                let options: Options
            }
            let masks: [Mask]?
            let browserPrivacy: Browser?
        }

        let title: String?
        let editRevision: Int?
        let captions: CaptionTrack?
        let desktopTransfer: Transfer?
        let desktopEditor: Effects?
        let linuxEditor: Effects?
        let exports: [ExportRecord]?

        func validate() throws {
            let effects = desktopEditor ?? linuxEditor
            let masks = effects?.masks ?? []
            if let transfer = desktopTransfer {
                guard transfer.version == 1, !transfer.sceneEvents.isEmpty else {
                    throw RecorderError.mediaWriteFailed("Update BlitzRecorder to open this desktop project.")
                }
                guard !transfer.hasCanvasMasks, masks.count == transfer.timelineEdits.privacyMasks.count else {
                    throw RecorderError.mediaWriteFailed("Use Screen or Camera for each privacy mask on Windows or Linux before opening this project on Mac.")
                }
            } else if !masks.isEmpty || effects?.browserPrivacy?.options.enabled == true {
                throw RecorderError.mediaWriteFailed("Save this project in the latest Windows or Linux editor to bring its privacy masks to Mac.")
            }
        }

        func editor(in directory: URL) throws -> EditorStateSnapshot {
            guard let editor = desktopTransfer?.editorState else { return .empty }
            var musicPath: String?
            if let name = editor.backgroundMusicPath {
                let url = directory.appendingPathComponent(name)
                guard name.hasPrefix("music-"), name.hasSuffix(".wav"), url.lastPathComponent == name,
                      url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
                        == directory.resolvingSymlinksInPath().standardizedFileURL.path else {
                    throw RecorderError.mediaWriteFailed("The music track is outside the recording folder.")
                }
                musicPath = url.path
            }
            return EditorStateSnapshot(hiddenVideoSources: editor.hiddenVideoSources ?? [], mutedAudioSources: editor.mutedAudioSources,
                                       backgroundMusicPath: musicPath, backgroundMusicBookmarkData: nil,
                                       backgroundMusicVolume: editor.backgroundMusicVolume, exportRecipe: editor.exportRecipe,
                                       audioLevels: editor.audioLevels)
        }

        func history(in directory: URL) -> [ExportRecord] {
            (exports ?? []).compactMap { record in
                guard let name = record.path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init),
                      name.hasPrefix("export"), let format = OutputVideoFormat(rawValue: record.format),
                      name.hasSuffix("." + format.fileExtension) else { return nil }
                let url = directory.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: url.path),
                      url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
                        == directory.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
                return ExportRecord(id: record.id, createdAt: record.createdAt, path: url.path, format: record.format,
                                    resolution: record.resolution, framesPerSecond: record.framesPerSecond,
                                    quality: record.quality, fileSizeBytes: record.fileSizeBytes, layout: record.layout,
                                    width: record.width, height: record.height, videoBitrate: record.videoBitrate,
                                    playbackRate: record.playbackRate, editRevision: record.editRevision)
            }
        }
    }

    var backgroundFiles: Set<ProjectBackgroundImage> {
        let styles = [settings.canvasBackgroundStyle] + sceneEvents.map(\.scene.canvasBackgroundStyle)
        return Set(styles.compactMap(ProjectBackgroundImage.init))
    }

    func attachBackgrounds(to projectURL: URL, library: URL = CanvasBackgroundLibrary.directory) throws {
        let folder = ProjectBackgroundImage.projectFolder(projectURL.deletingLastPathComponent())
        for image in backgroundFiles { try image.copyIfNeeded(from: library, to: folder) }
    }

    func restoreBackgrounds(in library: URL = CanvasBackgroundLibrary.directory) {
        let directory = URL(fileURLWithPath: takeDirectoryPath, isDirectory: true)
        let folder = ProjectBackgroundImage.projectFolder(directory)
        for image in backgroundFiles { _ = try? image.copyIfNeeded(from: folder, to: library) }
    }

    static func importedPortable(from data: Data, projectURL: URL) throws -> RecordingProject {
        let portable = try JSONDecoder().decode(PortableProject.self, from: data)
        let desktop = try TakeFileStore.projectDecoder().decode(DesktopImport.self, from: data)
        try desktop.validate()
        let transfer = desktop.desktopTransfer
        let takeDir = projectURL.deletingLastPathComponent()
        let manifest = try? TakeJSON.read(
            TakeManifest.self,
            from: takeDir.appendingPathComponent(TakeFolderLayout.takeManifestName)
        )
        let now = Date()
        var settings = RecordingSettings()
        let width = portable.scene.canvasWidth
        let height = portable.scene.canvasHeight
        settings.layout = width == height ? .square : width < height ? .vertical : .horizontal
        settings.enabledSources = Set(portable.sources.compactMap { captureSource(forPortableRole: $0.role) })
        if settings.enabledSources.intersection([.screen, .camera]).isEmpty {
            settings.enabledSources.insert(.screen)
        }
        settings.sceneLayout.screenFrame = CGRect(
            x: portable.scene.screen.x,
            y: 1 - portable.scene.screen.y - portable.scene.screen.height,
            width: portable.scene.screen.width,
            height: portable.scene.screen.height
        )
        if let camera = portable.scene.camera ?? (portable.hasCamera ? NormalizedRect.cameraPip : nil) {
            settings.sceneLayout.cameraFrame = CGRect(
                x: camera.x,
                y: 1 - camera.y - camera.height,
                width: camera.width,
                height: camera.height
            )
        }
        settings.sceneLayout.cameraMask = SceneCameraMask(portable.scene.cameraShape)
        var edits = transfer?.timelineEdits.edits ?? .empty
        edits.cuts = portable.cuts
        if let captions = desktop.captions { edits.captions = captions }
        var roles = Set<String>()
        let sources = try portable.sources.map { source -> SourceFile in
            let absolute = takeDir.appendingPathComponent(source.path)
            guard roles.insert(source.role).inserted, source.path == absolute.lastPathComponent,
                  absolute.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
                    == takeDir.resolvingSymlinksInPath().standardizedFileURL.path else {
                throw RecorderError.mediaWriteFailed("Check the source files in this desktop recording.")
            }
            let exists = FileManager.default.fileExists(atPath: absolute.path)
            return SourceFile(role: source.role, path: absolute.path, exists: exists)
        }
        var snapshot = transfer?.settings ?? SettingsSnapshot(settings)
        snapshot.enabledSources = settings.enabledSources.map(\.rawValue).sorted()
        let history = desktop.history(in: takeDir)
        let exported = takeDir.appendingPathComponent(TakeFolderLayout.exportName)
        let latest = history.max { $0.createdAt < $1.createdAt }?.path
        var project = RecordingProject(
            version: portable.version,
            id: manifest?.id ?? UUID(),
            createdAt: manifest?.createdAt ?? now,
            updatedAt: transfer?.updatedAt ?? now,
            title: desktop.title ?? takeDir.lastPathComponent,
            projectPath: projectURL.path,
            takeDirectoryPath: takeDir.path,
            finalVideoPath: latest ?? (FileManager.default.fileExists(atPath: exported.path) ? exported.path : nil),
            settings: snapshot,
            sources: sources,
            sceneEvents: transfer?.sceneEvents ?? [SceneEventSnapshot(RecordingSceneEvent(time: 0, scene: RecordingScene(settings: settings)))],
            editorState: try desktop.editor(in: takeDir),
            exports: history,
            timelineEdits: TimelineEditsSnapshot(edits)
        )
        project.editRevision = max(0, desktop.editRevision ?? 0)
        return project
    }

    static func captureSource(forPortableRole role: String) -> CaptureSource? {
        switch role {
        case "screen":
            return .screen
        case "camera":
            return .camera
        case "microphone":
            return .microphone
        case "systemAudio":
            return .systemAudio
        default:
            return CaptureSource(rawValue: role)
        }
    }
}

extension RecordingProject.SettingsSnapshot {
    init(_ settings: RecordingSettings) {
        self.layout = settings.layout.rawValue
        self.outputResolution = settings.outputResolution.rawValue
        self.outputVideoFormat = settings.outputVideoFormat.rawValue
        self.audioQuality = settings.audioQuality.rawValue
        self.framesPerSecond = settings.framesPerSecond
        self.enabledSources = settings.enabledSources.map(\.rawValue).sorted()
        self.hiddenSources = settings.hiddenSources.map(\.rawValue).sorted()
        self.microphoneGain = settings.microphoneGain
        self.systemAudioGain = settings.systemAudioGain
        self.canvasBackgroundStyle = settings.canvasBackgroundStyle.rawValue
        self.canvasBackgroundAnimated = settings.canvasBackgroundAnimated
        self.canvasPadding = Double(settings.canvasPadding)
        self.screenCornerRadius = Double(settings.screenCornerRadius)
        self.screenShadowEnabled = settings.screenShadowEnabled
        self.screenContentMode = settings.screenContentMode.rawValue
        self.cameraContentMode = settings.cameraContentMode.rawValue
        self.cameraFramePadding = Double(settings.cameraFramePadding)
        self.cameraShadowEnabled = settings.cameraShadowEnabled
        self.cameraCornerRadius = Double(settings.cameraCornerRadius)
    }
}
