import Observation
import SwiftUI

@MainActor
@Observable
final class SilenceEditingSession {
    struct Request {
        let vm: RecorderViewModel
        let playback: EditorPlaybackController
        let project: RecordingProject
    }
    var intensity = 1.0
    static let defaultThreshold = -42.0
    var threshold = SilenceEditingSession.defaultThreshold
    var automaticThreshold = true
    var minimumDuration = 0.5
    var paddingBefore = 0.3
    var paddingAfter = 0.3
    var linkedPadding = true
    var minimumAudio = SilenceRemovalSettings.standard.minimumAudio
    var customized = false
    private var previousIntensity = 1.0
    private(set) var skipSilence = false
    private(set) var cuts: [TimelineCut] = []
    private var baseCuts: [TimelineCut] = []
    private var transcript: RecordingTranscript?
    /// The transcript with its words moved onto the sound, once the audio is read.
    @ObservationIgnored private var timedTranscript: RecordingTranscript?
    @ObservationIgnored private var levels: SpeechLevels?
    @ObservationIgnored private var isConversation = false
    private(set) var loadingTranscript = false
    private var transcriptCuts: [TimelineCut] = []
    private var detectedTranscriptItems: [EditorTranscriptItem] = []
    private(set) var transcriptItems: [EditorTranscriptItem] = []
    private(set) var nonDialogueRanges: [EditorTimeRange] = []
    private var detectedMistakes: [Mistake] = []
    @ObservationIgnored private var deepRetakes: [Mistake] = []
    /// The proposed pauses and every mistake cut together. Nil when there is no mistake to cut.
    private var cleanedCuts: [TimelineCut]?
    /// How much shorter the recording gets with both cut.
    private(set) var cleanedDuration = 0.0
    /// Slips that are still in the recording.
    private(set) var mistakes: [Mistake] = []
    /// Several people talk in this recording, so no mistakes were looked for.
    private(set) var mistakesAreForConversation = false
    private(set) var isDeepScanningMistakes = false
    private(set) var deepScanMessage: String?
    private var deepScanTask: Task<Void, Never>?
    private let deepRetakeEngine = LocalTranscriptionEngine()
    /// The recording as it stands, to place a mistake on the edited timeline.
    private(set) var keptProjection = EditorTimelineProjection(.init(duration: 0, cuts: []))
    private(set) var windows: [SilenceWindow] = []
    private(set) var loading = false
    private(set) var scanProgress: Double?
    private(set) var preparingPreview = false
    private(set) var calculating = false
    private(set) var metrics = SilenceTimelineMetrics(.init(duration: 0, proposed: [], saved: []))
    private(set) var error: String?
    private(set) var duration = 0.0
    private(set) var sourceName = "Audio"
    private(set) var audioSourcePaths: Set<String> = []
    @ObservationIgnored private var request: Request?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var calculationTask: Task<Void, Never>?
    @ObservationIgnored private var mistakeTask: Task<Void, Never>?
    @ObservationIgnored private var sourceURL: URL?
    @ObservationIgnored private var sourceOffset = 0.0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var active = false
    /// What a project without saved settings opened with, so moving a slider (which updates the remembered
    /// settings) still counts as a change to apply.
    @ObservationIgnored private var unsavedBaseline = SilenceRemovalSettings.standard

    var removedDuration: Double { timeMap.removedDuration }
    var timeMap: TimelineTimeMap { .init(takeDuration: TimelineTimeMap.time(duration), cuts: cuts.filter(\.isEnabled)) }
    var suggestsPauses: Bool { intensity > 0 }
    var canClassify: Bool { active && !loading && !calculating && !windows.isEmpty }
    var waitingForTranscript: Bool {
        loadingTranscript || request.map { $0.vm.transcriptionController.jobStatuses[$0.project.projectPath]?.isRunning == true } == true
    }

    var transcriptStatus: TranscriptionJobStatus? {
        request.flatMap { $0.vm.transcriptionController.jobStatuses[$0.project.projectPath] }
    }

    var settingsSnapshot: SilenceRemovalSettings {
        .init(intensity: intensity, threshold: threshold, automaticThreshold: automaticThreshold,
              minimumDuration: minimumDuration, paddingBefore: paddingBefore, paddingAfter: paddingAfter,
              linkedPadding: linkedPadding, minimumAudio: minimumAudio, customized: customized)
    }

    var hasSettingsChanges: Bool {
        var saved = request?.vm.lastExportedProject?.edits.silenceSettings ?? unsavedBaseline
        var current = settingsSnapshot
        if saved.automaticThreshold && current.automaticThreshold {
            saved.threshold = 0
            current.threshold = 0
        }
        return saved != current
    }

    var hasChanges: Bool { metrics.hasChanges || (hasSettingsChanges && !hasRemovedSilence) }

    var canApply: Bool {
        active && !loading && !calculating && !preparingPreview && error == nil && !windows.isEmpty && hasChanges
            && metrics.outputDuration >= 0.1
    }

    var hasRemovedSilence: Bool {
        request?.vm.lastExportedProject?.edits.enabledCuts.contains { $0.kind == .silence } ?? false
    }

    func prepare(_ request: Request) {
        guard request.playback.duration > 0 else { return }
        if let previous = self.request, active,
            previous.project.projectPath == request.project.projectPath,
            previous.project.timelineTrimOffsetSeconds == request.project.timelineTrimOffsetSeconds,
            duration == request.playback.duration
        {
            self.request = request
            let settingsChanged = previous.project.edits.silenceSettings != request.project.edits.silenceSettings
            if settingsChanged { restoreSettings(request.project.edits.silenceSettings) }
            if settingsChanged || previous.project.edits.cuts != request.project.edits.cuts
                || previous.project.edits.silenceOverrides != request.project.edits.silenceOverrides {
                baseCuts = request.project.edits.cuts
                refreshTranscriptCuts()
                updateMetrics()
                if !usesSavedSilenceCuts { recalculate() }
                if skipSilence && usesSavedSilenceCuts { updatePreview() }
            }
            return
        }
        cancel()
        self.request = request
        active = true
        restoreSettings(request.project.edits.silenceSettings)
        duration = request.playback.duration
        baseCuts = request.project.edits.cuts
        windows = []
        levels = nil
        timeTranscript()
        transcriptCuts = []
        detectedTranscriptItems = []
        transcriptItems = []
        nonDialogueRanges = []
        error = nil
        skipSilence = false
        updateMetrics()
        let sources = request.project.silenceAudioSources
        audioSourcePaths = Set(sources.filter { ["microphone", "systemAudio"].contains($0.role) }.map(\.url.path))
        guard let source = sources.first else {
            error = SilenceDetectionError.noAudio.localizedDescription
            return
        }
        sourceURL = source.url
        sourceOffset = source.offset
        sourceName =
            sources.count > 1
            ? "Mic + Mac audio"
            : source.role == "microphone"
                ? "Microphone" : source.role == "systemAudio" ? "Mac audio" : "Recording audio"
        loading = true
        scanProgress = 0
        let currentGeneration = generation
        let configs = sources.enumerated().map { index, source in
            var config = SilenceDetectionRequest(
                audioURL: source.url, takeDuration: duration, sourceOffset: source.offset,
                minimumSilence: minimumDuration, thresholdDB: threshold, previousCuts: cuts)
            let count = Double(sources.count)
            config.onProgress = { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.generation == currentGeneration, self.loading else { return }
                    self.scanProgress = max(self.scanProgress ?? 0, (Double(index) + fraction) / count)
                }
            }
            return config
        }
        let shouldSuggestThreshold = automaticThreshold
        analysisTask = Task {
            do {
                let task = Task.detached(priority: .userInitiated) {
                    var tracks: [[SilenceWindow]] = []
                    for config in configs { tracks.append(try await SilenceDetection.cachedWindows(config)) }
                    let combined = SilenceDetection.combinedWindows(tracks)
                    let suggested = shouldSuggestThreshold ? SilenceDetection.suggestedThreshold(combined) : nil
                    return (windows: combined, levels: SpeechLevels(windows: combined), suggested: suggested)
                }
                let result = try await withTaskCancellationHandler(
                    operation: { try await task.value }, onCancel: { task.cancel() })
                guard !Task.isCancelled, currentGeneration == generation else { return }
                windows = result.windows
                levels = result.levels
                timeTranscript()
                findMistakes()
                loading = false
                scanProgress = nil
                if automaticThreshold, let suggested = result.suggested { threshold = suggested }
                if usesSavedSilenceCuts {
                    refreshTranscriptCuts()
                    updateMetrics()
                } else {
                    recalculate()
                }
            } catch {
                guard !Task.isCancelled, currentGeneration == generation else { return }
                loading = false
                scanProgress = nil
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() {
        active = false
        generation += 1
        analysisTask?.cancel()
        previewTask?.cancel()
        calculationTask?.cancel()
        calculating = false
        loading = false
        scanProgress = nil
        preparingPreview = false
    }

    func setPreviewEnabled(_ enabled: Bool) {
        guard skipSilence != enabled else { return }
        skipSilence = enabled
        updatePreview()
    }

    func apply() -> Bool {
        canApply && save(.init(cuts: cuts, actionName: "Remove Silence"))
    }

    var canRemoveSilenceAndMistakes: Bool {
        canRemoveMistakes && !loading && !calculating && !preparingPreview && error == nil && !windows.isEmpty
            && cleanedCuts != nil
    }

    /// Both in one step, so one undo brings both back.
    @discardableResult
    func removeSilenceAndMistakes() -> Bool {
        guard canRemoveSilenceAndMistakes, let cleanedCuts else { return false }
        return save(.init(cuts: cleanedCuts, actionName: "Remove Silence and Mistakes"))
    }

    private struct SaveRequest {
        let cuts: [TimelineCut]
        let actionName: String
    }

    private func save(_ change: SaveRequest) -> Bool {
        guard let request else { return false }
        var edits = request.vm.lastExportedProject?.edits ?? request.project.edits
        edits.cuts = change.cuts
        edits.silenceRemovalApplied = true
        edits.silenceSettings = settingsSnapshot
        rememberSettings()
        previewTask?.cancel()
        request.playback.pauseForEditing()
        guard request.vm.applyTimelineEdits(.init(edits: edits, actionName: change.actionName)) else {
            error = request.vm.detailMessage
            return false
        }
        preparingPreview = false
        skipSilence = false
        baseCuts = edits.cuts
        updateMetrics()
        return true
    }

    /// Drops a pending re-cut and goes back to the settings the saved cuts were made with.
    func keepCurrentCuts() {
        guard let request, let edits = request.vm.lastExportedProject?.edits else { return }
        calculationTask?.cancel()
        calculating = false
        error = nil
        restoreSettings(edits.silenceSettings)
        baseCuts = edits.cuts
        skipSilence = false
        refreshTranscriptCuts()
        updateMetrics()
        updatePreview()
    }

    func restoreSilence() {
        guard let request, var edits = request.vm.lastExportedProject?.edits else { return }
        previewTask?.cancel()
        preparingPreview = false
        skipSilence = false
        request.playback.pauseForEditing()
        edits.cuts.removeAll { $0.kind == .silence }
        edits.silenceRemovalApplied = false
        if request.vm.applyTimelineEdits(.init(edits: edits, actionName: "Restore Silence")) {
            baseCuts = edits.cuts
        } else {
            error = request.vm.detailMessage
        }
        updateMetrics()
    }

    func changeIntensity() {
        customized = false
        switch Int(intensity.rounded()) {
        case 0: break
        case 1:
            minimumDuration = 0.5
            paddingBefore = 0.3
            paddingAfter = 0.3
        case 2:
            minimumDuration = 0.3
            paddingBefore = 0.15
            paddingAfter = 0.15
        default:
            minimumDuration = 0.15
            paddingBefore = 0.05
            paddingAfter = 0.05
        }
        minimumAudio = SilenceRemovalSettings.defaultMinimumAudio(for: intensity.rounded())
        recalculate()
    }

    func setSuggestionsEnabled(_ enabled: Bool) {
        guard enabled != suggestsPauses else { return }
        if enabled {
            intensity = previousIntensity
        } else {
            previousIntensity = intensity
            intensity = 0
        }
        recalculate()
    }

    func selectPacing(_ pacing: SilencePacing) {
        intensity = Double(pacing.rawValue)
        changeIntensity()
        rememberSettings()
    }

    /// A fine-tune slider or switch moved: the settings become custom and the next project starts from them.
    func customize() {
        customized = true
        rememberSettings()
        recalculate()
    }

    private func rememberSettings() {
        SilenceSettingsPreference().remember(settingsSnapshot)
    }

    /// Moving the quiet level takes over from the automatic one, which starts the slider where it stood.
    func setThreshold(_ value: Double) {
        guard value != threshold || automaticThreshold else { return }
        automaticThreshold = false
        threshold = value
        rememberSettings()
        recalculate()
    }

    func useAutomaticThreshold() {
        automaticThreshold = true
        threshold = windows.isEmpty ? Self.defaultThreshold : SilenceDetection.suggestedThreshold(windows)
        rememberSettings()
        recalculate()
    }

    private func configuration() -> SilenceDetectionRequest {
        .init(
            audioURL: sourceURL ?? URL(fileURLWithPath: "/"), takeDuration: duration, sourceOffset: sourceOffset,
            minimumSilence: minimumDuration, thresholdDB: threshold, previousCuts: cuts,
            paddingBefore: paddingBefore, paddingAfter: paddingAfter, minimumAudio: minimumAudio,
            overrides: request?.vm.lastExportedProject?.edits.silenceOverrides ?? [],
            speechRanges: timedTranscript?.silenceProtectedRanges ?? [],
            levels: soloLevels)
    }

    func recalculate() {
        guard active, !loading, !windows.isEmpty else { return }
        calculationTask?.cancel()
        error = nil
        calculating = true
        let windows = windows
        let configuration = configuration()
        let transcriptRequest = transcriptItemsRequest()
        let noCuts = !suggestsPauses
        calculationTask = Task {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            let task = Task.detached(priority: .userInitiated) {
                let items = transcriptRequest.map(EditorTranscriptTimeline.items) ?? []
                let cuts = noCuts
                    ? SilenceDetection.applyingOverrides(.init(
                        cuts: configuration.previousCuts.filter { $0.source == .user },
                        overrides: configuration.overrides
                    ))
                    : SilenceDetection.cuts(.init(windows: windows, configuration: configuration))
                return (items: items, cuts: cuts)
            }
            let result = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled else { return }
            applyTranscriptItems(result.items)
            baseCuts = result.cuts
            calculating = false
            updateMetrics()
            if skipSilence { updatePreview() }
        }
    }

    func classification(_ range: EditorTimeRange) -> SilenceClassification {
        SilenceTimelineBands.classification(.init(range: range, cuts: cuts))
    }

    func toggle(_ range: EditorTimeRange) {
        classify(.init(range: range, classification: classification(range) == .silence ? .sound : .silence))
    }

    struct ClassificationRequest {
        let range: EditorTimeRange
        let classification: SilenceClassification
    }

    func classify(_ change: ClassificationRequest) {
        classifyTogether([change])
    }

    func toggleRanges(_ ranges: [EditorTimeRange]) {
        classifyTogether(ranges.map {
            .init(range: $0, classification: classification($0) == .silence ? .sound : .silence)
        })
    }

    func classifyTogether(_ changes: [ClassificationRequest]) {
        guard canClassify, !changes.isEmpty, let request, let project = request.vm.lastExportedProject else { return }
        var edits = project.edits
        for change in changes {
            guard let updated = SilenceDetection.classifying(.init(
                range: change.range, classification: change.classification, edits: edits, duration: duration
            )) else {
                error = "Keep at least 0.1 seconds of the recording. This marking was not saved."
                return
            }
            edits = updated
        }
        let actionName = changes.allSatisfy { $0.classification == .sound } ? "Mark as Sound"
            : changes.allSatisfy { $0.classification == .silence } ? "Mark as Silence" : "Switch Sound and Silence"
        request.playback.pauseForEditing()
        guard request.vm.applyTimelineEdits(.init(edits: edits, actionName: actionName)) else {
            error = request.vm.detailMessage
            return
        }
        calculationTask?.cancel()
        calculating = false
        error = nil
        baseCuts = edits.silenceRemovalApplied ? edits.cuts
            : SilenceDetection.applyingOverrides(.init(cuts: baseCuts, overrides: edits.silenceOverrides))
        if let updatedProject = request.vm.lastExportedProject {
            self.request = .init(vm: request.vm, playback: request.playback, project: updatedProject)
        }
        updateMetrics()
        if skipSilence { updatePreview() }
    }

    private var usesSavedSilenceCuts: Bool {
        guard let edits = request?.vm.lastExportedProject?.edits else { return false }
        return edits.silenceRemovalApplied || edits.enabledCuts.contains { $0.kind == .silence }
    }

    func setTranscriptLoading(_ loading: Bool) {
        loadingTranscript = loading
    }

    func setTranscript(_ transcript: RecordingTranscript?) {
        guard self.transcript != transcript else { return }
        self.transcript = transcript
        deepScanTask?.cancel()
        isDeepScanningMistakes = false
        deepScanMessage = nil
        deepRetakes = []
        detectedMistakes = []
        mistakesAreForConversation = false
        timeTranscript()
        findMistakes()
        refreshTranscriptCuts()
        updateMetrics()
        if minimumAudio > 0, !usesSavedSilenceCuts || baseCuts != request?.vm.lastExportedProject?.edits.cuts {
            recalculate()
        }
    }

    private func timeTranscript() {
        isConversation = transcript.map(MistakeDetection.isConversation) ?? false
        timedTranscript = levels.flatMap { transcript?.aligned(to: $0) } ?? transcript
    }

    private var soloLevels: SpeechLevels? { isConversation ? nil : levels }

    private func refreshTranscriptCuts() {
        applyTranscriptItems(transcriptItemsRequest().map(EditorTranscriptTimeline.items) ?? [])
    }

    private func transcriptItemsRequest() -> EditorTranscriptTimeline.Request? {
        timedTranscript.map {
            .init(transcript: $0, windows: windows, threshold: threshold, duration: duration,
                  paddingBefore: paddingBefore, paddingAfter: paddingAfter, minimumSilence: minimumDuration)
        }
    }

    /// Slider moves work this out off the main thread, after the debounce, in `recalculate`.
    private func applyTranscriptItems(_ items: [EditorTranscriptItem]) {
        detectedTranscriptItems = items
        transcriptCuts = items.filter { $0.kind == .nonDialogue }
            .map { .init(start: $0.range.start, end: $0.range.end, kind: .silence, source: .automatic) }
    }

    var canRemoveNonDialogue: Bool {
        canClassify && !nonDialogueRanges.isEmpty
    }

    func removeNonDialogue() {
        guard canRemoveNonDialogue, let request, let project = request.vm.lastExportedProject else { return }
        guard let edits = EditorTimeRange.removingTogether(.init(
            ranges: nonDialogueRanges, kind: .silence, edits: project.edits, takeDuration: duration)) else {
            error = "Keep at least 0.1 seconds of the recording."
            return
        }
        request.playback.pauseForEditing()
        if request.vm.applyTimelineEdits(.init(edits: edits, actionName: "Remove Silence Without Dialogue")) {
            baseCuts = edits.cuts
            updateMetrics()
        } else {
            error = request.vm.detailMessage
        }
    }

    /// Read off the main thread: a long transcript takes tens of milliseconds to compare.
    private func findMistakes() {
        mistakeTask?.cancel()
        guard let transcript else { return }
        let levels = levels
        mistakeTask = Task {
            let found = await Task.detached(priority: .userInitiated) {
                MistakeDetection.find(.init(transcript: transcript, levels: levels))
            }.value
            guard !Task.isCancelled, self.transcript?.id == transcript.id else { return }
            detectedMistakes = deepRetakes.isEmpty ? found.mistakes : ChunkedRetakeDetector.merge(
                transcriptMistakes: found.mistakes, chunkedRetakes: deepRetakes
            )
            mistakesAreForConversation = found.isConversation
            updateMetrics()
        }
    }

    /// Runs an isolated, zero-context chunked audio scan to surface Whisper-collapsed retakes in the Mistakes pane.
    func runDeepRetakeScan() {
        guard !isDeepScanningMistakes,
              !mistakesAreForConversation,
              let request,
              let project = request.vm.lastExportedProject else { return }
        deepScanTask?.cancel()
        isDeepScanningMistakes = true
        deepScanMessage = "Scanning speech pieces for hidden retakes…"
        let projectURL = URL(fileURLWithPath: project.projectPath)
        let projectID = project.id
        let engine = deepRetakeEngine
        deepScanTask = Task {
            do {
                let profiles = (try? await SpeakerVoiceStore.shared.profiles()) ?? []
                let scan = try await engine.scanCollapsedRetakes(.init(
                    source: .project(projectURL),
                    language: .automatic,
                    preferredModel: nil,
                    vocabularyTerms: profiles.map(\.name)
                ))
                guard !Task.isCancelled,
                      self.request?.vm.lastExportedProject?.id == projectID else { return }
                deepRetakes = scan.retakes
                let beforeCount = detectedMistakes.filter { $0.kind == .retake }.count
                detectedMistakes = ChunkedRetakeDetector.merge(
                    transcriptMistakes: detectedMistakes,
                    chunkedRetakes: scan.retakes
                )
                let afterCount = detectedMistakes.filter { $0.kind == .retake }.count
                let added = max(0, afterCount - beforeCount)
                deepScanMessage = added == 0
                    ? "Scanned \(scan.piecesScanned) speech pieces · no extra retakes."
                    : "Scanned \(scan.piecesScanned) speech pieces · found \(added) more \(added == 1 ? "retake" : "retakes")."
                isDeepScanningMistakes = false
                updateMetrics()
            } catch is CancellationError {
                isDeepScanningMistakes = false
                deepScanMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                isDeepScanningMistakes = false
                deepScanMessage = error.localizedDescription
            }
        }
    }

    var hasTranscript: Bool { transcript != nil }

    /// A sound without words only counts once the audio is read and at least 0.1 seconds of it are louder than
    /// the quiet level. A stretch the transcript heard as a voice but that is quiet is a pause, not a mistake.
    private func isAudible(_ mistake: Mistake) -> Bool {
        var lower = 0
        var upper = windows.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if windows[middle].end > mistake.start { upper = middle } else { lower = middle + 1 }
        }
        var loud = 0.0
        for window in windows[lower...] {
            guard window.start < mistake.end else { break }
            if window.decibels > threshold { loud += min(window.end, mistake.end) - max(window.start, mistake.start) }
            if loud >= 0.1 { return true }
        }
        return false
    }

    var canRemoveMistakes: Bool { active && request?.playback.isReady == true }

    private func ranges(of mistakes: [Mistake]) -> [EditorTimeRange] {
        mistakes.map { .init(start: $0.start, end: $0.end) }
    }

    /// These mistakes as one timeline selection, with the playhead on the first so it can be heard.
    func review(_ mistakes: [Mistake]) -> SilenceSegmentSelection? {
        guard let request, let selection = SilenceSegmentSelection(ranges: ranges(of: mistakes)) else { return nil }
        request.playback.pauseForEditing()
        request.playback.seek(to: selection.bounds.start)
        return selection
    }

    @discardableResult
    func remove(_ mistakes: [Mistake]) -> Bool {
        guard canRemoveMistakes, !mistakes.isEmpty, let request, let project = request.vm.lastExportedProject else {
            return false
        }
        guard let edits = CleanupEdits.removing(.init(
            mistakes: mistakes, edits: project.edits, levels: soloLevels, duration: duration)) else {
            error = "Keep at least 0.1 seconds of the recording."
            return false
        }
        request.playback.pauseForEditing()
        guard request.vm.applyTimelineEdits(.init(edits: edits, actionName: "Remove Mistakes")) else {
            error = request.vm.detailMessage
            return false
        }
        baseCuts = edits.cuts
        updateMetrics()
        return true
    }

    private func updateMetrics() {
        let saved = request?.vm.lastExportedProject?.edits ?? .empty
        keptProjection = EditorTimelineProjection(.init(duration: duration, cuts: saved.cuts))
        mistakes = detectedMistakes.filter {
            $0.end <= duration && keptProjection.displayTime($0.end) - keptProjection.displayTime($0.start) > 0.05
                && ($0.kind != .sound || isAudible($0))
        }
        let proposal = SilenceCutProposal(.init(
            duration: duration, baseCuts: baseCuts, transcriptCuts: transcriptCuts, saved: saved,
            suggestsPauses: suggestsPauses, levels: soloLevels
        ))
        nonDialogueRanges = proposal.nonDialogueRanges
        cuts = proposal.cuts
        transcriptItems = EditorTranscriptTimeline.classifiedItems(.init(items: detectedTranscriptItems, cuts: cuts))
        metrics = SilenceTimelineMetrics(
            .init(
                duration: duration, proposed: cuts,
                saved: request?.vm.lastExportedProject?.edits.cuts ?? []
            ))
        updateCleanedCuts(saved)
    }

    private func updateCleanedCuts(_ saved: TimelineEdits) {
        cleanedCuts = nil
        cleanedDuration = 0
        guard !mistakes.isEmpty else { return }
        var edits = saved
        edits.cuts = cuts
        let proposed = EditorTimelineProjection(.init(duration: duration, cuts: cuts))
        let remaining = mistakes.filter { proposed.displayTime($0.end) - proposed.displayTime($0.start) > 0.02 }
        let cleaned = remaining.isEmpty ? edits : CleanupEdits.removing(.init(
            mistakes: remaining, edits: edits, levels: soloLevels, duration: duration
        ))
        guard let cleaned else { return }
        cleanedCuts = cleaned.cuts
        cleanedDuration = SilenceTimelineMetrics(.init(
            duration: duration, proposed: cleaned.cuts, saved: saved.cuts
        )).newRemovedDuration
    }

    private func restoreSettings(_ saved: SilenceRemovalSettings?) {
        let value = (saved ?? SilenceSettingsPreference().settings).sanitized
        if saved == nil { unsavedBaseline = value }
        intensity = value.intensity
        threshold = value.threshold
        automaticThreshold = value.automaticThreshold
        minimumDuration = value.minimumDuration
        paddingBefore = value.paddingBefore
        paddingAfter = value.paddingAfter
        linkedPadding = value.linkedPadding
        minimumAudio = value.minimumAudio
        customized = value.customized
        previousIntensity = max(1, value.intensity)
    }

    func previewCuts(for project: RecordingProject) -> [TimelineCut]? {
        guard active, skipSilence, let previous = request?.project,
              previous.projectPath == project.projectPath,
              previous.timelineTrimOffsetSeconds == project.timelineTrimOffsetSeconds,
              previous.edits.cuts == project.edits.cuts,
              previous.edits.silenceSettings == project.edits.silenceSettings,
              previous.edits.silenceOverrides == project.edits.silenceOverrides,
              metrics.outputDuration >= 0.1 else { return nil }
        return cuts.filter(\.isEnabled)
    }

    func updatePreview() {
        guard active, let request, !loading else { return }
        previewTask?.cancel()
        guard let project = request.vm.lastExportedProject, project.id == request.project.id else { return }
        let previewCuts: [TimelineCut]? = skipSilence ? cuts.filter(\.isEnabled) : nil
        let proposed = previewCuts ?? project.edits.enabledCuts
        guard
            TimelineTimeMap(takeDuration: TimelineTimeMap.time(duration), cuts: proposed).outputDuration.seconds >= 0.1
        else {
            error = "These settings remove the whole recording. Lower the quiet level or keep a segment."
            return
        }
        preparingPreview = true
        previewTask = Task {
            guard !Task.isCancelled else { return }
            await request.playback.refresh(.init(
                project: project, baseSettings: request.vm.settings, previewCuts: previewCuts,
                preservesPreviewSceneOverride: false
            ))
            guard !Task.isCancelled else { return }
            preparingPreview = false
            if let loadError = request.playback.loadError { error = loadError }
        }
    }
}
