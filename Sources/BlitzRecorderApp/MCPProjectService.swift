import AVFoundation
import Foundation

@MainActor
final class MCPProjectService {
    private struct SelectedProject {
        let entry: RecordingProjectHistory.Entry
        let project: RecordingProject
    }

    private struct RunJobRequest {
        let jobID: UUID
        let projects: [SelectedProject]
        let outputDirectory: URL
    }

    private struct JobUpdate {
        let job: MCPExportJobResponse
        let status: String
        let currentProjectID: UUID?
        let pendingProjectIDs: [UUID]
        let completed: [MCPExportJobResponse.CompletedExport]
        let failed: [MCPExportJobResponse.FailedExport]
    }

    struct MakeExportRequest {
        let project: RecordingProject
        let outputDirectory: URL
    }

    typealias DeepRetakeScanner = @Sendable (
        LocalTranscriptionEngine.CollapsedRetakeScanRequest
    ) async throws -> LocalTranscriptionEngine.CollapsedRetakeScanResult

    private let coordinator: RecorderCoordinator
    private let fileStore: TakeFileStore
    private let transcriptStore: TranscriptArtifactStore
    private let deepRetakeEngine: LocalTranscriptionEngine
    private let deepRetakeScanner: DeepRetakeScanner?
    private var jobs: [UUID: MCPExportJobResponse] = [:]
    private var activeExportTask: Task<Void, Never>?

    init(
        coordinator: RecorderCoordinator,
        deepRetakeScanner: DeepRetakeScanner? = nil
    ) {
        self.coordinator = coordinator
        self.deepRetakeScanner = deepRetakeScanner
        self.deepRetakeEngine = LocalTranscriptionEngine()
        fileStore = TakeFileStore()
        transcriptStore = TranscriptArtifactStore()
    }

    func listProjects(_ request: MCPProjectListRequest) -> MCPProjectsResponse {
        let projects = projectEntries().map { entry in
            let project = try? loadProject(entry)
            let hasTranscript = project.map(transcriptExists) ?? false
            let requiredSources = project.map(requiredCaptureSources) ?? []
            let missingCaptureSourceRoles = missingRoles(requiredSources)
            return MCPProjectSummary(
                id: entry.id,
                title: entry.displayTitle,
                recordedAt: entry.recordedAt,
                updatedAt: entry.updatedAt,
                sourceResolution: project?.settings.outputResolution,
                sourceFramesPerSecond: project?.settings.framesPerSecond,
                captureSourceRoles: requiredSources.map(\.role).sorted(),
                missingCaptureSourceRoles: missingCaptureSourceRoles,
                canExport: project != nil && missingCaptureSourceRoles.isEmpty,
                hasTranscript: hasTranscript,
                exportCount: project?.exports.count ?? entry.exports?.count ?? 0
            )
        }
        .filter { project in
            if let query = request.query,
               !project.title.localizedCaseInsensitiveContains(query) {
                return false
            }
            if let recordedAfter = request.recordedAfter, project.recordedAt < recordedAfter {
                return false
            }
            if let recordedBefore = request.recordedBefore, project.recordedAt >= recordedBefore {
                return false
            }
            if let hasTranscript = request.hasTranscript,
               project.hasTranscript != hasTranscript {
                return false
            }
            return true
        }
        .sorted { lhs, rhs in
            if lhs.recordedAt != rhs.recordedAt {
                return lhs.recordedAt > rhs.recordedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let selected = Array(projects.dropFirst(request.offset).prefix(request.limit))
        return MCPProjectsResponse(
            projects: selected,
            totalMatched: projects.count,
            returned: selected.count,
            offset: request.offset
        )
    }

    func projectDetails(projectID: UUID) throws -> MCPProjectDetailsResponse {
        let selectedProject = try selectedProject(id: projectID)
        let project = selectedProject.project
        let requiredSources = requiredCaptureSources(project)
        let missingCaptureSourceRoles = missingRoles(requiredSources)
        let profile = exportProfile(project)
        let hasTranscript = transcriptExists(project)
        return MCPProjectDetailsResponse(
            id: project.id,
            title: selectedProject.entry.displayTitle,
            recordedAt: selectedProject.entry.recordedAt,
            updatedAt: project.updatedAt,
            editRevision: project.editRevision,
            sourceResolution: project.settings.outputResolution,
            sourceFramesPerSecond: project.settings.framesPerSecond,
            sources: requiredSources.map { source in
                .init(
                    role: source.role,
                    path: source.path,
                    exists: source.exists && FileManager.default.fileExists(atPath: source.path)
                )
            },
            missingCaptureSourceRoles: missingCaptureSourceRoles,
            canExport: missingCaptureSourceRoles.isEmpty,
            hasTranscript: hasTranscript,
            cuts: Self.cutResponses(project.edits.cuts),
            exportRecipe: .init(
                format: OutputVideoFormat.mp4.rawValue,
                resolution: profile.resolution.rawValue,
                framesPerSecond: profile.framesPerSecond,
                quality: profile.videoQuality.rawValue
            ),
            exports: project.exports.sorted { $0.createdAt > $1.createdAt }.map { export in
                .init(
                    id: export.id,
                    createdAt: export.createdAt,
                    path: export.path,
                    exists: FileManager.default.fileExists(atPath: export.path),
                    format: export.format,
                    resolution: export.resolution,
                    framesPerSecond: export.framesPerSecond,
                    quality: export.quality,
                    fileSizeBytes: export.fileSizeBytes
                )
            }
        )
    }

    func frame(_ request: MCPProjectFrameRequest) async throws -> MCPProjectFrameResponse {
        let selected = try selectedProject(id: request.projectID)
        return try await MCPProjectFrameRenderer.render(.init(project: selected.project, frame: request))
    }

    func transcript(_ request: MCPTranscriptRequest) throws -> MCPTranscriptResponse {
        let selectedProject = try selectedProject(id: request.projectID)
        let transcriptURL = transcriptStore.locations(for: selectedProject.project).jsonURL
        guard FileManager.default.fileExists(atPath: transcriptURL.path) else {
            throw MCPProjectServiceError.transcriptNotFound(request.projectID)
        }
        let transcript = try transcriptStore.load(from: transcriptURL)
        return MCPTranscriptResponse(
            projectID: request.projectID,
            title: selectedProject.entry.displayTitle,
            duration: transcript.duration,
            wordCount: transcript.wordCount,
            speakerCount: transcript.speakerCount,
            transcript: transcript.formattedText,
            quality: transcript.quality
        )
    }

    func mistakes(projectID: UUID) async throws -> MCPProjectMistakesResponse {
        try await mistakes(.init(projectID: projectID))
    }

    func mistakes(_ request: MCPProjectMistakesRequest) async throws -> MCPProjectMistakesResponse {
        let selectedProject = try selectedProject(id: request.projectID)
        let project = selectedProject.project
        let resolved = try await detectMistakes(
            project: project,
            projectID: request.projectID,
            deepAudioScan: request.deepAudioScan,
            language: request.language,
            vocabularyTerms: request.vocabularyTerms
        )
        let enabledCuts = project.edits.enabledCuts
        let items = resolved.mistakes.map { mistake in
            let alreadyCut = enabledCuts.contains { cut in
                cut.start <= mistake.start + 0.05 && cut.end >= mistake.end - 0.05
            }
            return MCPProjectMistakesResponse.Item(
                kind: Self.mistakeKindName(mistake.kind),
                startSeconds: Self.roundedSeconds(mistake.start),
                endSeconds: Self.roundedSeconds(mistake.end),
                durationSeconds: Self.roundedSeconds(mistake.duration),
                text: mistake.text,
                alreadyCut: alreadyCut
            )
        }
        return MCPProjectMistakesResponse(
            projectID: request.projectID,
            title: selectedProject.entry.displayTitle,
            editRevision: project.editRevision,
            isConversation: resolved.isConversation,
            detectionMode: resolved.deepAudioPiecesScanned != nil ? "transcript+deep_audio" : "transcript",
            deepAudioPiecesScanned: resolved.deepAudioPiecesScanned,
            mistakes: items
        )
    }

    private func detectMistakes(
        project: RecordingProject,
        projectID: UUID,
        deepAudioScan: Bool,
        language: TranscriptionLanguage,
        vocabularyTerms: [String]
    ) async throws -> DetectedMistakes {
        let transcriptURL = transcriptStore.locations(for: project).jsonURL
        let transcriptExistsOnDisk = FileManager.default.fileExists(atPath: transcriptURL.path)
        if !transcriptExistsOnDisk && !deepAudioScan {
            throw MCPProjectServiceError.transcriptNotFound(projectID)
        }

        let transcript = transcriptExistsOnDisk ? try transcriptStore.load(from: transcriptURL) : nil
        let heard = transcript == nil ? nil : await hear(project)
        let transcriptDetection = transcript.map { MistakeDetection.find(.init(transcript: $0, levels: heard?.levels)) }
        let baseMistakes = transcriptDetection?.mistakes ?? []
        let isConversation = transcriptDetection?.isConversation ?? false

        guard deepAudioScan, !isConversation else {
            return .init(mistakes: baseMistakes, isConversation: isConversation, deepAudioPiecesScanned: nil,
                         heard: heard)
        }

        let scanRequest = LocalTranscriptionEngine.CollapsedRetakeScanRequest(
            source: .project(URL(fileURLWithPath: project.projectPath)),
            language: language,
            preferredModel: nil,
            vocabularyTerms: vocabularyTerms
        )
        let scanResult: LocalTranscriptionEngine.CollapsedRetakeScanResult
        if let scanner = deepRetakeScanner {
            scanResult = try await scanner(scanRequest)
        } else {
            scanResult = try await deepRetakeEngine.scanCollapsedRetakes(scanRequest)
        }
        let merged = ChunkedRetakeDetector.merge(
            transcriptMistakes: baseMistakes,
            chunkedRetakes: scanResult.retakes
        )
        return .init(mistakes: merged, isConversation: false, deepAudioPiecesScanned: scanResult.piecesScanned,
                     heard: heard)
    }

    private struct DetectedMistakes {
        let mistakes: [Mistake]
        let isConversation: Bool
        let deepAudioPiecesScanned: Int?
        let heard: HeardAudio?
    }

    private struct HeardAudio {
        let levels: SpeechLevels
        let duration: Double
    }

    /// The loudness of the recording. Without it mistakes are still found, on the rougher times of the transcript.
    private func hear(_ project: RecordingProject) async -> HeardAudio? {
        guard let source = project.silenceAudioSources.first else { return nil }
        do {
            let duration = try await Self.audioDuration(url: source.url)
            let windows = try await SilenceDetection.cachedWindows(.init(
                audioURL: source.url, takeDuration: duration, sourceOffset: source.offset, minimumSilence: 0.5,
                thresholdDB: SilenceEditingSession.defaultThreshold, previousCuts: []
            ))
            return SpeechLevels(windows: windows).map { .init(levels: $0, duration: duration) }
        } catch {
            CaptureLog.failure(.init(what: "Reading the audio to place mistakes", error: error))
            return nil
        }
    }

    func editProject(_ request: MCPProjectEditRequest) async throws -> MCPProjectEditResponse {
        guard !request.operations.isEmpty else {
            throw MCPProjectServiceError.invalidEdit("Provide at least one edit operation.")
        }
        let selectedProject = try selectedProject(id: request.projectID)
        let project = selectedProject.project
        if let expected = request.baseRevision, project.editRevision != expected {
            throw MCPProjectServiceError.revisionConflict(expected: expected, current: project.editRevision)
        }

        var edits = project.edits
        var appliedDescriptions: [String] = []

        for operation in request.operations {
            switch operation {
            case .cutRange(let startSeconds, let endSeconds, let kind):
                guard startSeconds.isFinite, endSeconds.isFinite, startSeconds >= 0, endSeconds > startSeconds + 0.02 else {
                    throw MCPProjectServiceError.invalidEdit("cut_range requires 0 <= startSeconds < endSeconds (at least 0.02 s).")
                }
                edits.cuts.append(TimelineCut(
                    start: startSeconds,
                    end: endSeconds,
                    kind: kind,
                    source: .automatic,
                    isEnabled: true
                ))
                edits.cuts.sort { $0.start < $1.start }
                appliedDescriptions.append("cut_range(\(Self.roundedSeconds(startSeconds))..\(Self.roundedSeconds(endSeconds))s)")

            case .restoreRange(let startSeconds, let endSeconds):
                guard startSeconds.isFinite, endSeconds.isFinite, startSeconds >= 0, endSeconds > startSeconds else {
                    throw MCPProjectServiceError.invalidEdit("restore_range requires 0 <= startSeconds < endSeconds.")
                }
                edits.cuts = Self.restoringRange(start: startSeconds, end: endSeconds, from: edits.cuts)
                appliedDescriptions.append("restore_range(\(Self.roundedSeconds(startSeconds))..\(Self.roundedSeconds(endSeconds))s)")

            case .removeMistakes(let kinds, let deepAudioScan, let language, let vocabularyTerms):
                let detection = try await detectMistakes(
                    project: project,
                    projectID: request.projectID,
                    deepAudioScan: deepAudioScan,
                    language: language,
                    vocabularyTerms: vocabularyTerms
                )
                let allowedKinds = Set(kinds.isEmpty ? Mistake.Kind.allCases : kinds)
                let candidates = detection.mistakes.filter { mistake in
                    allowedKinds.contains(mistake.kind)
                        && !edits.enabledCuts.contains { cut in
                            cut.start <= mistake.start + 0.05 && cut.end >= mistake.end - 0.05
                        }
                }
                let ranges = CleanupEdits.ranges(.init(
                    mistakes: candidates, edits: edits, levels: detection.heard?.levels,
                    duration: detection.heard?.duration ?? 0
                ))
                for range in ranges where range.end - range.start > 0.02 {
                    edits.cuts.append(TimelineCut(
                        start: range.start,
                        end: range.end,
                        kind: .manual,
                        source: .automatic,
                        isEnabled: true
                    ))
                }
                edits.cuts.sort { $0.start < $1.start }
                appliedDescriptions.append(
                    deepAudioScan
                        ? "remove_mistakes(deep_audio,\(candidates.count))"
                        : "remove_mistakes(\(candidates.count))"
                )

            case .removePauses(let minimumSilenceSeconds, let thresholdDB, let paddingBefore, let paddingAfter):
                guard let audioSource = project.silenceAudioSources.first else {
                    throw MCPProjectServiceError.invalidEdit("This project has no readable audio source for pause detection.")
                }
                let takeDuration = try await Self.audioDuration(url: audioSource.url)
                let transcriptURL = transcriptStore.locations(for: project).jsonURL
                let transcript = FileManager.default.fileExists(atPath: transcriptURL.path)
                    ? try? transcriptStore.load(from: transcriptURL) : nil
                let isConversation = transcript.map(MistakeDetection.isConversation) ?? false
                let detectedCuts = try await SilenceDetection.detect(.init(
                    audioURL: audioSource.url,
                    takeDuration: takeDuration,
                    sourceOffset: audioSource.offset,
                    minimumSilence: max(0.1, minimumSilenceSeconds ?? 0.5),
                    thresholdDB: thresholdDB ?? SilenceEditingSession.defaultThreshold,
                    previousCuts: edits.cuts,
                    paddingBefore: max(0, paddingBefore ?? 0.18),
                    paddingAfter: max(0, paddingAfter ?? 0.18),
                    speechRanges: transcript?.silenceProtectedRanges ?? []
                ))
                edits.cuts.removeAll { $0.kind == .silence }
                edits.cuts.append(contentsOf: detectedCuts)
                edits.cuts.sort { $0.start < $1.start }
                edits.cuts = CleanupEdits.closingPauses(.init(
                    edits: edits, levels: isConversation ? nil : await hear(project)?.levels, duration: takeDuration
                ))
                appliedDescriptions.append("remove_pauses(\(detectedCuts.count))")
            }
        }

        let previousRevision = project.editRevision
        var finalRevision = previousRevision
        var finalCuts = edits.cuts

        if !request.dryRun {
            let projectURL = URL(fileURLWithPath: selectedProject.entry.projectPath)
            let expectedRevision = request.baseRevision ?? previousRevision
            let saved: RecordingProject
            do {
                saved = try fileStore.editProject(.init(
                    projectURL: projectURL,
                    expectedEditRevision: expectedRevision
                )) {
                    try coordinator.updateProjectTimelineEdits(.init(
                        projectURL: projectURL,
                        edits: edits,
                        baseSettings: coordinator.settings
                    ))
                }
            } catch let conflict as ProjectEditConflict {
                throw MCPProjectServiceError.revisionConflict(
                    expected: expectedRevision,
                    current: conflict.current.editRevision
                )
            }
            finalRevision = saved.editRevision
            finalCuts = saved.edits.cuts
        }

        let maxCutEnd = finalCuts.filter(\.isEnabled).map(\.end).max() ?? 0
        let removedSeconds = TimelineTimeMap(
            takeDuration: TimelineTimeMap.time(maxCutEnd),
            cuts: finalCuts.filter(\.isEnabled)
        ).removedDuration

        return MCPProjectEditResponse(
            projectID: request.projectID,
            title: selectedProject.entry.displayTitle,
            previousRevision: previousRevision,
            editRevision: finalRevision,
            dryRun: request.dryRun,
            cutCount: finalCuts.filter(\.isEnabled).count,
            removedSeconds: Self.roundedSeconds(removedSeconds),
            appliedOperations: appliedDescriptions,
            cuts: Self.cutResponses(finalCuts)
        )
    }

    private static func cutResponses(_ cuts: [TimelineCut]) -> [MCPProjectDetailsResponse.Cut] {
        cuts.sorted { $0.start < $1.start }.map { cut in
            .init(
                id: cut.id,
                startSeconds: roundedSeconds(cut.start),
                endSeconds: roundedSeconds(cut.end),
                kind: cut.kind.rawValue,
                source: cut.source.rawValue,
                isEnabled: cut.isEnabled
            )
        }
    }

    private static func restoringRange(start: Double, end: Double, from cuts: [TimelineCut]) -> [TimelineCut] {
        var result: [TimelineCut] = []
        for cut in cuts {
            guard cut.isEnabled else {
                result.append(cut)
                continue
            }
            if cut.end <= start || cut.start >= end {
                result.append(cut)
                continue
            }
            if cut.start < start {
                var left = cut
                left.end = start
                if left.end - left.start > 0.02 { result.append(left) }
            }
            if cut.end > end {
                let right = TimelineCut(
                    start: end,
                    end: cut.end,
                    kind: cut.kind,
                    source: cut.source,
                    isEnabled: cut.isEnabled
                )
                if right.end - right.start > 0.02 { result.append(right) }
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func audioDuration(url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            throw MCPProjectServiceError.invalidEdit("Could not read audio duration for pause detection.")
        }
        return duration
    }

    private static func mistakeKindName(_ kind: Mistake.Kind) -> String {
        switch kind {
        case .retake: "retake"
        case .sound: "sound"
        case .filler: "filler"
        }
    }

    private static func roundedSeconds(_ value: Double) -> Double {
        (value * 1000).rounded() / 1000
    }

    func startExport(_ request: MCPExportStartRequest) throws -> MCPExportJobResponse {
        guard !request.projectIDs.isEmpty else {
            throw MCPProjectServiceError.emptyProjectSelection
        }
        guard activeExportTask == nil else {
            throw MCPProjectServiceError.exportAlreadyRunning
        }
        let outputDirectory = try resolveOutputDirectory(request.outputDirectory)

        var seen = Set<UUID>()
        let projects = try request.projectIDs.compactMap { id -> SelectedProject? in
            guard seen.insert(id).inserted else { return nil }
            return try selectedProject(id: id)
        }
        let jobID = UUID()
        let response = MCPExportJobResponse(
            jobID: jobID,
            status: "queued",
            outputDirectory: outputDirectory.path,
            projectCount: projects.count,
            currentProjectID: nil,
            pendingProjectIDs: projects.map(\.project.id),
            completed: [],
            failed: []
        )
        jobs[jobID] = response
        activeExportTask = Task { @MainActor [weak self] in
            await self?.runJob(.init(
                jobID: jobID,
                projects: projects,
                outputDirectory: outputDirectory
            ))
        }
        return response
    }

    func exportStatus(jobID: UUID) throws -> MCPExportJobResponse {
        guard let job = jobs[jobID] else {
            throw MCPProjectServiceError.exportJobNotFound(jobID)
        }
        return job
    }

    func makeExportRequest(_ request: MakeExportRequest) throws -> ProjectExportRequest {
        let project = request.project
        let profile = exportProfile(project)
        let destinationURL = coordinator.uniqueOutputURL(
            request.outputDirectory
                .appendingPathComponent(ProjectExportFilename.slug(from: project.title))
                .appendingPathExtension(OutputVideoFormat.mp4.fileExtension)
        )
        return ProjectExportRequest(
            projectURL: URL(fileURLWithPath: project.projectPath),
            outputFormat: .mp4,
            performanceProfile: profile,
            destinationURL: destinationURL,
            hiddenVideoSources: Set(
                project.editorState.hiddenVideoSources.compactMap(SceneLayerKind.init(rawValue:))
            ),
            mutedAudioSources: Set(
                project.editorState.mutedAudioSources.compactMap(CaptureSource.init(rawValue:))
            ),
            backgroundMusic: backgroundMusic(project.editorState),
            playbackRate: ExportPlaybackRate(clamping: project.editorState.exportRecipe?.playbackRate ?? 1).value
        )
    }

    private func runJob(_ request: RunJobRequest) async {
        guard var job = jobs[request.jobID] else { return }
        job = response(.init(
            job: job,
            status: "running",
            currentProjectID: nil,
            pendingProjectIDs: job.pendingProjectIDs,
            completed: job.completed,
            failed: job.failed
        ))
        jobs[request.jobID] = job

        for selectedProject in request.projects {
            guard !Task.isCancelled else { break }
            let pendingProjectIDs = job.pendingProjectIDs.filter {
                $0 != selectedProject.project.id
            }
            job = response(.init(
                job: job,
                status: "running",
                currentProjectID: selectedProject.project.id,
                pendingProjectIDs: pendingProjectIDs,
                completed: job.completed,
                failed: job.failed
            ))
            jobs[request.jobID] = job
            do {
                let exportRequest = try makeExportRequest(.init(
                    project: selectedProject.project,
                    outputDirectory: request.outputDirectory
                ))
                let output = try await coordinator.exportProjectForAgent(exportRequest)
                var completed = job.completed
                completed.append(.init(
                    projectID: selectedProject.project.id,
                    title: selectedProject.entry.displayTitle,
                    path: output.url.path
                ))
                job = response(.init(
                    job: job,
                    status: job.status,
                    currentProjectID: nil,
                    pendingProjectIDs: job.pendingProjectIDs,
                    completed: completed,
                    failed: job.failed
                ))
            } catch {
                var failed = job.failed
                failed.append(.init(
                    projectID: selectedProject.project.id,
                    title: selectedProject.entry.displayTitle,
                    error: error.localizedDescription
                ))
                job = response(.init(
                    job: job,
                    status: job.status,
                    currentProjectID: nil,
                    pendingProjectIDs: job.pendingProjectIDs,
                    completed: job.completed,
                    failed: failed
                ))
            }
            jobs[request.jobID] = job
        }

        let finalStatus = job.failed.isEmpty ? "completed" : "completed_with_errors"
        job = response(.init(
            job: job,
            status: finalStatus,
            currentProjectID: nil,
            pendingProjectIDs: job.pendingProjectIDs,
            completed: job.completed,
            failed: job.failed
        ))
        jobs[request.jobID] = job
        activeExportTask = nil
    }

    private func response(_ request: JobUpdate) -> MCPExportJobResponse {
        MCPExportJobResponse(
            jobID: request.job.jobID,
            status: request.status,
            outputDirectory: request.job.outputDirectory,
            projectCount: request.job.projectCount,
            currentProjectID: request.currentProjectID,
            pendingProjectIDs: request.pendingProjectIDs,
            completed: request.completed,
            failed: request.failed
        )
    }

    func resolveOutputDirectory(_ requestedDirectory: URL?) throws -> URL {
        let configuredDirectory = coordinator.settings.outputDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard let requestedDirectory else {
            return configuredDirectory
        }
        let resolvedDirectory = requestedDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let configuredPath = configuredDirectory.path
        let requestedPath = resolvedDirectory.path
        guard requestedPath == configuredPath
                || requestedPath.hasPrefix(configuredPath + "/") else {
            throw MCPProjectServiceError.outputDirectoryNotAuthorized(
                requested: requestedPath,
                configured: configuredPath
            )
        }
        let access = try fileStore.prepareOutputDirectory(settings: coordinator.settings)
        defer { access.stop() }
        try FileManager.default.createDirectory(
            at: resolvedDirectory,
            withIntermediateDirectories: true
        )
        return resolvedDirectory
    }

    private func projectEntries() -> [RecordingProjectHistory.Entry] {
        fileStore.loadProjectHistory(settings: coordinator.settings).entries
    }

    private func requiredCaptureSources(
        _ project: RecordingProject
    ) -> [RecordingProject.SourceFile] {
        let enabledSources = Set(project.settings.enabledSources)
        return project.sources.filter { source in
            guard let rawValue = captureSourceRawValue(role: source.role) else { return false }
            return enabledSources.contains(rawValue)
        }
    }

    private func missingRoles(_ sources: [RecordingProject.SourceFile]) -> [String] {
        sources.filter { !FileManager.default.fileExists(atPath: $0.path) }.map(\.role).sorted()
    }

    private func transcriptExists(_ project: RecordingProject) -> Bool {
        FileManager.default.fileExists(atPath: transcriptStore.locations(for: project).jsonURL.path)
    }

    private func captureSourceRawValue(role: String) -> String? {
        switch role {
        case "screen": CaptureSource.screen.rawValue
        case "camera": CaptureSource.camera.rawValue
        case "microphone": CaptureSource.microphone.rawValue
        case "systemAudio": CaptureSource.systemAudio.rawValue
        case _ where NumberedSourceTracks.cameraAngles.number(role: role) != nil: CaptureSource.camera.rawValue
        case _ where NumberedSourceTracks.microphones.number(role: role) != nil: CaptureSource.microphone.rawValue
        default: nil
        }
    }

    private func selectedProject(id: UUID) throws -> SelectedProject {
        guard let entry = projectEntries().first(where: { $0.id == id }) else {
            throw MCPProjectServiceError.projectNotFound(id)
        }
        return SelectedProject(entry: entry, project: try loadProject(entry))
    }

    private func loadProject(_ entry: RecordingProjectHistory.Entry) throws -> RecordingProject {
        try fileStore.loadRecordingProject(at: URL(fileURLWithPath: entry.projectPath))
    }

    private func exportProfile(_ project: RecordingProject) -> ExportPerformanceProfile {
        let sourceResolution = OutputResolution(rawValue: project.settings.outputResolution) ?? .p1080
        guard let recipe = project.editorState.exportRecipe,
              let preset = ExportPerformancePreset(rawValue: recipe.preset),
              let resolution = OutputResolution(rawValue: recipe.resolution),
              let quality = ExportVideoQuality(rawValue: recipe.quality) else {
            return ExportPerformanceProfile(
                preset: .custom,
                resolution: sourceResolution,
                framesPerSecond: project.settings.framesPerSecond,
                videoQuality: .high
            )
        }
        return ExportPerformanceProfile.resolved(
            preset: preset,
            sourceResolution: sourceResolution,
            sourceFramesPerSecond: project.settings.framesPerSecond,
            customResolution: resolution,
            customFramesPerSecond: recipe.framesPerSecond,
            customVideoQuality: quality
        )
    }

    private func backgroundMusic(
        _ state: RecordingProject.EditorStateSnapshot
    ) -> ExportBackgroundMusic? {
        EditorBackgroundMusicResolution.resolve(.init(
            path: state.backgroundMusicPath,
            bookmarkData: state.backgroundMusicBookmarkData,
            volume: state.backgroundMusicVolume
        )).music
    }
}
