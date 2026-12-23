import CoreGraphics
import CoreMedia
import Foundation

extension TakeFileStore {
    func recordingTake(
        from project: RecordingProject,
        settings: RecordingSettings,
        outputFormat: OutputVideoFormat
    ) -> RecordingTake {
        let scratchDirectory = URL(fileURLWithPath: project.takeDirectoryPath, isDirectory: true)
        let sourceURLByRole = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.role, URL(fileURLWithPath: $0.path)) })
        return RecordingTake(
            scratchDirectory: scratchDirectory,
            screenURL: sourceURLByRole["screen"] ?? scratchDirectory.appendingPathComponent("screen.mov"),
            cameraURL: sourceURLByRole["camera"] ?? scratchDirectory.appendingPathComponent("camera.mov"),
            audioURL: sourceURLByRole["microphone"] ?? scratchDirectory.appendingPathComponent("audio.m4a"),
            systemAudioURL: sourceURLByRole["systemAudio"] ?? scratchDirectory.appendingPathComponent("system-audio.m4a"),
            transcriptURL: sourceURLByRole["transcript"] ?? scratchDirectory.appendingPathComponent("transcript.txt"),
            finalVideoURL: finalVideoURL(slug: project.title, settings: settings, outputFormat: outputFormat),
            outputVideoFormat: outputFormat,
            titleSlug: project.title,
            timelineTrimOffset: CMTime(
                seconds: max(0, project.timelineTrimOffsetSeconds),
                preferredTimescale: 600
            ),
            sourceTimelineOffsets: Dictionary(uniqueKeysWithValues: project.sourceTimelineOffsetSeconds.compactMap {
                key, seconds in
                guard let source = CaptureSource(rawValue: key) else { return nil }
                return (
                    source,
                    CMTime(seconds: max(0, seconds), preferredTimescale: 600)
                )
            }),
            sourceReferences: project.sources.filter { $0.bookmarkData != nil },
            cameraAngleFiles: NumberedSourceTracks.cameraAngles.files(sourceURLByRole: sourceURLByRole),
            cameraAngles: project.cameraAngles,
            programAudioRole: project.programAudioRole,
            microphoneTrackFiles: NumberedSourceTracks.microphones.files(sourceURLByRole: sourceURLByRole)
        )
    }

    func recordingSettings(
        from project: RecordingProject,
        baseSettings: RecordingSettings,
        outputFormat: OutputVideoFormat
    ) -> RecordingSettings {
        project.restoreBackgrounds()
        var settings = baseSettings
        settings.voiceCleanup = project.edits.voiceCleanup
        settings.layout = CaptureLayout(rawValue: project.settings.layout) ?? settings.layout
        settings.outputResolution = OutputResolution(rawValue: project.settings.outputResolution) ?? settings.outputResolution
        settings.outputVideoFormat = outputFormat
        if let quality = project.settings.audioQuality.flatMap(AudioQuality.init(rawValue:)) {
            settings.audioQuality = quality
        }
        settings.framesPerSecond = RecordingSettings.supportedFrameRates.contains(project.settings.framesPerSecond)
            ? project.settings.framesPerSecond
            : settings.framesPerSecond
        settings.enabledSources = Set(project.settings.enabledSources.compactMap(CaptureSource.init(rawValue:)))
        settings.hiddenSources = Set(project.settings.hiddenSources.compactMap(CaptureSource.init(rawValue:)))
        settings.microphoneGain = CaptureValueClamps.gain(project.settings.microphoneGain ?? settings.microphoneGain)
        settings.systemAudioGain = CaptureValueClamps.gain(project.settings.systemAudioGain ?? settings.systemAudioGain)
        settings.canvasBackgroundStyle = CanvasBackgroundStyle(rawValue: project.settings.canvasBackgroundStyle) ?? settings.canvasBackgroundStyle
        settings.canvasBackgroundAnimated = project.settings.canvasBackgroundAnimated
        settings.canvasPadding = CGFloat(project.settings.canvasPadding)
        settings.screenCornerRadius = CGFloat(project.settings.screenCornerRadius ?? 0)
        settings.screenShadowEnabled = project.settings.screenShadowEnabled ?? false
        settings.screenContentMode = project.settings.screenContentMode
            .flatMap(CameraContentMode.init(rawValue:)) ?? settings.screenContentMode
        settings.cameraContentMode = CameraContentMode(rawValue: project.settings.cameraContentMode) ?? settings.cameraContentMode
        settings.cameraFramePadding = 0
        settings.cameraShadowEnabled = project.settings.cameraShadowEnabled
        settings.cameraCornerRadius = project.settings.cameraCornerRadius.map { CGFloat($0) } ?? SceneLayoutProjection.defaultCameraCornerRadius
        settings.savesSourceFiles = true

        if let firstScene = sceneEvents(from: project).first?.scene {
            settings.sceneLayout = firstScene.sceneLayout
            settings.screenCrop = firstScene.screenSourceGeometry.normalizedCrop
            settings.usesPickedScreenContent = firstScene.screenSourceGeometry.usesPickedContent
            settings.selectedDisplayID = firstScene.screenSourceGeometry.selectedDisplayID
            settings.cameraCropAmount = firstScene.cameraCropAmount
            settings.cameraCropPosition = firstScene.cameraCropPosition
            settings.secondCameraCropAmount = firstScene.secondCameraCropAmount
            settings.secondCameraCropPosition = firstScene.secondCameraCropPosition
            settings.screenCornerRadius = firstScene.screenCornerRadius
            settings.screenShadowEnabled = firstScene.screenShadowEnabled
            settings.cameraCornerRadius = firstScene.cameraCornerRadius
            settings.screenContentMode = firstScene.screenContentMode
        }
        return settings
    }

    func sceneEvents(from project: RecordingProject) -> [RecordingSceneEvent] {
        sceneEvents(from: project.sceneEvents)
    }

    func sceneEvents(from snapshots: [RecordingProject.SceneEventSnapshot]) -> [RecordingSceneEvent] {
        snapshots.compactMap { event in
            guard let scene = RecordingScene(snapshot: event.scene) else { return nil }
            return RecordingSceneEvent(
                time: event.time,
                scene: scene,
                transition: RecordingSceneTransition(snapshot: event.transition)
            )
        }
    }

    func updateProjectSceneEvent(
        at projectURL: URL,
        eventIndex: Int,
        correction: RecordingProjectSceneCorrection,
        baseSettings: RecordingSettings
    ) throws -> RecordingProject {
        let project = try loadRecordingProject(at: projectURL)
        var sceneEvents = sceneEvents(from: project)
        guard sceneEvents.indices.contains(eventIndex) else {
            throw RecorderError.mediaWriteFailed("Scene event no longer exists in this project.")
        }

        let requestedVideoSources = correction.videoSources
        let availableVideoSources = availableRecordedVideoSources(in: project)
        guard requestedVideoSources.isSubset(of: availableVideoSources) else {
            throw RecorderError.mediaWriteFailed("That scene correction requires a source file that is missing from this project.")
        }
        let layout = recordingSettings(
            from: project,
            baseSettings: baseSettings,
            outputFormat: project.outputVideoFormat(fallback: baseSettings.outputVideoFormat)
        ).layout
        let correctedScene = sceneEvents[eventIndex].scene.corrected(correction, layout: layout)
        sceneEvents[eventIndex] = RecordingSceneEvent(
            time: sceneEvents[eventIndex].time,
            scene: correctedScene,
            transition: sceneEvents[eventIndex].transition
        )
        return try rewriteProject(.init(project: project, projectURL: projectURL, baseSettings: baseSettings,
                                        sceneEvents: sceneEvents))
    }

    struct ProgramAudioChange {
        let projectURL: URL
        /// The angle whose sound becomes the program audio.
        let role: String
        /// That angle's sound, already extracted and placed like the angle.
        let soundURL: URL
    }

    /// Plays another angle's sound as the program audio of a multicam project. The sound file is one the editor
    /// extracted for that angle, so switching back and forth never extracts twice.
    struct CameraAngleRename {
        let projectURL: URL
        let role: String
        /// What the person calls the camera, such as the speaker it frames.
        let title: String
    }

    func renameProjectCameraAngle(_ rename: CameraAngleRename, baseSettings: RecordingSettings) throws -> RecordingProject {
        let project = try loadRecordingProject(at: rename.projectURL)
        let title = rename.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = project.cameraAngles.firstIndex(where: { $0.role == rename.role }) else {
            throw RecorderError.mediaWriteFailed("This camera is no longer part of the project.")
        }
        let outputFormat = project.outputVideoFormat(fallback: baseSettings.outputVideoFormat)
        let settings = recordingSettings(from: project, baseSettings: baseSettings, outputFormat: outputFormat)
        let current = recordingTake(from: project, settings: settings, outputFormat: outputFormat)
        var angles = current.cameraAngles
        angles[angles.firstIndex { $0.role == rename.role } ?? index].title = title
        let take = RecordingTake(
            scratchDirectory: current.scratchDirectory, screenURL: current.screenURL, cameraURL: current.cameraURL,
            audioURL: current.audioURL, systemAudioURL: current.systemAudioURL, transcriptURL: current.transcriptURL,
            finalVideoURL: current.finalVideoURL, outputVideoFormat: current.outputVideoFormat,
            titleSlug: current.titleSlug, timelineTrimOffset: current.timelineTrimOffset,
            sourceTimelineOffsets: current.sourceTimelineOffsets,
            sourceReferences: current.sourceReferences, cameraAngleFiles: current.cameraAngleFiles,
            cameraAngles: angles, programAudioRole: current.programAudioRole,
            microphoneTrackFiles: current.microphoneTrackFiles
        )
        try writeRecordingProject(
            for: take, settings: settings, sceneEvents: sceneEvents(from: project),
            finalVideoURL: project.finalVideoPath.map(URL.init(fileURLWithPath:)),
            chapters: project.chapters, editorTimeline: project.editorTimeline
        )
        return try loadRecordingProject(at: rename.projectURL)
    }

    func updateProjectProgramAudio(_ change: ProgramAudioChange, baseSettings: RecordingSettings) throws -> RecordingProject {
        let project = try loadRecordingProject(at: change.projectURL)
        guard let angle = project.cameraAngles.record(role: change.role) else {
            throw RecorderError.mediaWriteFailed("This camera is no longer part of the project.")
        }
        let outputFormat = project.outputVideoFormat(fallback: baseSettings.outputVideoFormat)
        let settings = recordingSettings(from: project, baseSettings: baseSettings, outputFormat: outputFormat)
        let current = recordingTake(from: project, settings: settings, outputFormat: outputFormat)
        var offsets = current.sourceTimelineOffsets
        offsets[.microphone] = CMTime(seconds: max(0, angle.offsetSeconds), preferredTimescale: 600)
        let take = RecordingTake(
            scratchDirectory: current.scratchDirectory, screenURL: current.screenURL, cameraURL: current.cameraURL,
            audioURL: change.soundURL, systemAudioURL: current.systemAudioURL, transcriptURL: current.transcriptURL,
            finalVideoURL: current.finalVideoURL, outputVideoFormat: current.outputVideoFormat,
            titleSlug: current.titleSlug, timelineTrimOffset: current.timelineTrimOffset, sourceTimelineOffsets: offsets,
            sourceReferences: current.sourceReferences, cameraAngleFiles: current.cameraAngleFiles,
            cameraAngles: current.cameraAngles, programAudioRole: change.role,
            microphoneTrackFiles: current.microphoneTrackFiles
        )
        try writeRecordingProject(
            for: take, settings: settings, sceneEvents: sceneEvents(from: project),
            finalVideoURL: project.finalVideoPath.map(URL.init(fileURLWithPath:)),
            chapters: project.chapters, editorTimeline: project.editorTimeline
        )
        return try loadRecordingProject(at: change.projectURL)
    }

    func updateProjectScene(
        at projectURL: URL,
        eventIndex: Int,
        baseSettings: RecordingSettings,
        mutate: (inout RecordingScene) -> Void
    ) throws -> RecordingProject {
        let project = try loadRecordingProject(at: projectURL)
        var sceneEvents = sceneEvents(from: project)
        guard sceneEvents.indices.contains(eventIndex) else {
            throw RecorderError.mediaWriteFailed("Scene event no longer exists in this project.")
        }

        var scene = sceneEvents[eventIndex].scene
        mutate(&scene)
        sceneEvents[eventIndex] = RecordingSceneEvent(
            time: sceneEvents[eventIndex].time,
            scene: scene,
            transition: sceneEvents[eventIndex].transition
        )
        return try rewriteProject(.init(project: project, projectURL: projectURL, baseSettings: baseSettings,
                                        sceneEvents: sceneEvents))
    }

    func insertProjectSceneEvent(
        at projectURL: URL,
        time: Double,
        baseSettings: RecordingSettings
    ) throws -> RecordingProject {
        let project = try loadRecordingProject(at: projectURL)
        var sceneEvents = sceneEvents(from: project)
        guard !sceneEvents.isEmpty else {
            throw RecorderError.mediaWriteFailed("This project has no scene timeline to split.")
        }
        guard time > 0.05 else {
            throw RecorderError.mediaWriteFailed("Move the playhead past the start before splitting.")
        }
        guard !sceneEvents.contains(where: { abs($0.time - time) < 0.05 }) else {
            throw RecorderError.mediaWriteFailed("A cut already exists at this playhead position.")
        }

        let sourceIndex = sceneEvents.lastIndex { $0.time < time } ?? 0
        let sourceEvent = sceneEvents[sourceIndex]
        sceneEvents.append(RecordingSceneEvent(time: time, scene: sourceEvent.scene, transition: .cut))
        sceneEvents.sort { $0.time < $1.time }
        return try rewriteProject(.init(project: project, projectURL: projectURL, baseSettings: baseSettings,
                                        sceneEvents: sceneEvents))
    }

    func removeProjectSceneEvent(
        at projectURL: URL,
        eventIndex: Int,
        baseSettings: RecordingSettings
    ) throws -> RecordingProject {
        let project = try loadRecordingProject(at: projectURL)
        var sceneEvents = sceneEvents(from: project)
        guard sceneEvents.indices.contains(eventIndex), eventIndex > 0 else {
            throw RecorderError.mediaWriteFailed("Select a cut after the first segment to remove it.")
        }
        sceneEvents.remove(at: eventIndex)
        return try rewriteProject(.init(project: project, projectURL: projectURL, baseSettings: baseSettings,
                                        sceneEvents: sceneEvents))
    }

    func restoreProjectSceneTimeline(
        _ request: RecordingProjectSceneRestoreRequest
    ) throws -> RecordingProject {
        let currentProject = try loadRecordingProject(at: request.projectURL)
        guard currentProject.id == request.snapshot.id else {
            throw RecorderError.mediaWriteFailed("The undo history belongs to another project.")
        }
        let sceneEvents = sceneEvents(from: request.snapshot)
        guard !sceneEvents.isEmpty else {
            throw RecorderError.mediaWriteFailed("The undo state has no scene timeline.")
        }
        return try rewriteProject(.init(
            project: currentProject,
            projectURL: request.projectURL,
            baseSettings: request.baseSettings,
            sceneEvents: sceneEvents,
            editorState: request.snapshot.editorState,
            timelineEdits: request.snapshot.timelineEdits
        ))
    }

    func updateProjectTimelineEdits(
        _ request: RecordingProjectTimelineEditsUpdateRequest
    ) throws -> RecordingProject {
        let project = try loadRecordingProject(at: request.projectURL)
        return try rewriteProject(.init(
            project: project,
            projectURL: request.projectURL,
            baseSettings: request.baseSettings,
            editorState: project.editorState,
            timelineEdits: RecordingProject.TimelineEditsSnapshot(request.edits)
        ))
    }

    func updateProjectEditorState(
        _ request: RecordingProjectEditorStateUpdateRequest
    ) throws -> RecordingProject {
        try rewriteProject(.init(
            project: loadRecordingProject(at: request.projectURL),
            projectURL: request.projectURL,
            baseSettings: request.baseSettings,
            editorState: request.editorState
        ))
    }

    struct ChapterAddition: Sendable {
        let projectURL: URL
        let chapters: [RecordingProject.ChapterSnapshot]
        let baseSettings: RecordingSettings
    }

    /// Adds chapters, such as moments marked during a call, beside the project's own. Holds the write lock for the
    /// whole read-modify-write, and skips a chapter already at the same time.
    func addProjectChapters(_ addition: ChapterAddition) throws -> RecordingProject {
        Self.projectWriteLock.lock()
        defer { Self.projectWriteLock.unlock() }
        let project = try loadRecordingProject(at: addition.projectURL)
        let added = addition.chapters.filter { new in !project.chapters.contains { abs($0.time - new.time) < 0.5 } }
        guard !added.isEmpty else { return project }
        return try rewriteProject(.init(
            project: project, projectURL: addition.projectURL, baseSettings: addition.baseSettings,
            chapters: (project.chapters + added).sorted { $0.time < $1.time }
        ))
    }

    struct LateCamera: Sendable {
        let projectURL: URL
        let baseSettings: RecordingSettings
    }

    /// Shows an iPhone clip that reached the take folder after its project was saved. Returns false when the
    /// project already shows it.
    func addLateCamera(_ late: LateCamera) throws -> Bool {
        Self.projectWriteLock.lock()
        defer { Self.projectWriteLock.unlock() }
        var project = try loadRecordingProject(at: late.projectURL)
        guard !project.sources.contains(where: { $0.role == "camera" && $0.exists }) else { return false }
        let camera = CaptureSource.camera.rawValue
        if !project.settings.enabledSources.contains(camera) { project.settings.enabledSources.append(camera) }
        _ = try rewriteProject(.init(project: project, projectURL: late.projectURL, baseSettings: late.baseSettings))
        return true
    }

    struct ProjectEditGuard {
        let projectURL: URL
        let expectedEditRevision: Int
    }

    /// Runs `write` only if the saved project is still the revision the editor loaded, so an edit made from a
    /// stale copy never overwrites a newer one. Throws `ProjectEditConflict` with the saved project otherwise.
    func editProject(
        _ editGuard: ProjectEditGuard,
        write: () throws -> RecordingProject
    ) throws -> RecordingProject {
        Self.projectWriteLock.lock()
        defer { Self.projectWriteLock.unlock() }
        let current = try loadRecordingProject(at: editGuard.projectURL)
        guard current.editRevision == editGuard.expectedEditRevision else {
            throw ProjectEditConflict(current: current)
        }
        return try write()
    }

    private struct ProjectRewrite {
        let project: RecordingProject
        let projectURL: URL
        let baseSettings: RecordingSettings
        var sceneEvents: [RecordingSceneEvent]?
        var editorState: RecordingProject.EditorStateSnapshot?
        var timelineEdits: RecordingProject.TimelineEditsSnapshot?
        var chapters: [RecordingProject.ChapterSnapshot]?
    }

    /// Fields left `nil` keep what the saved project already has.
    private func rewriteProject(_ rewrite: ProjectRewrite) throws -> RecordingProject {
        let project = rewrite.project
        let outputFormat = project.outputVideoFormat(fallback: rewrite.baseSettings.outputVideoFormat)
        var settings = recordingSettings(from: project, baseSettings: rewrite.baseSettings, outputFormat: outputFormat)
        if let editedSceneEvents = rewrite.sceneEvents {
            settings = settingsBySyncingEnabledVideoSources(settings, sceneEvents: editedSceneEvents)
        }
        let take = recordingTake(from: project, settings: settings, outputFormat: outputFormat)
        try writeRecordingProject(
            for: take,
            settings: settings,
            sceneEvents: rewrite.sceneEvents ?? sceneEvents(from: project),
            finalVideoURL: project.finalVideoPath.map(URL.init(fileURLWithPath:)),
            chapters: rewrite.chapters ?? project.chapters,
            editorTimeline: project.editorTimeline,
            editorState: rewrite.editorState,
            timelineEdits: rewrite.timelineEdits
        )
        return try loadRecordingProject(at: rewrite.projectURL)
    }

    private func settingsBySyncingEnabledVideoSources(
        _ settings: RecordingSettings,
        sceneEvents: [RecordingSceneEvent]
    ) -> RecordingSettings {
        let videoSources: Set<CaptureSource> = [.screen, .camera]
        let editedVideoSources = Set(sceneEvents.flatMap(\.scene.enabledSources).filter(videoSources.contains))
        guard !editedVideoSources.isEmpty else { return settings }

        var updated = settings
        let audioSources = updated.enabledSources.subtracting(videoSources)
        updated.enabledSources = audioSources.union(editedVideoSources)
        updated.hiddenSources.subtract(videoSources)
        return updated
    }

    private func availableRecordedVideoSources(in project: RecordingProject) -> Set<CaptureSource> {
        Set(project.sources.compactMap { source in
            guard FileManager.default.fileExists(atPath: source.path),
                  let captureSource = RecordingProject.captureSource(forPortableRole: source.role),
                  captureSource == .screen || captureSource == .camera else {
                return nil
            }
            return captureSource
        })
    }
}

extension RecordingProject {
    func outputVideoFormat(fallback: OutputVideoFormat) -> OutputVideoFormat {
        OutputVideoFormat(rawValue: settings.outputVideoFormat) ?? fallback
    }
}
