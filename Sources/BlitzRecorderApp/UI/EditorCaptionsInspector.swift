import SwiftUI

struct EditorCaptionsInspector: View {
    struct Configuration {
        let vm: RecorderViewModel
        let playback: EditorPlaybackController
        let transcript: RecordingTranscript?
        let selectedID: Binding<UUID?>
    }

    let configuration: Configuration
    @State private var isGenerating = false
    @State private var pendingProject: String?
    @State private var error: String?
    private var selectedID: UUID? {
        get { configuration.selectedID.wrappedValue }
        nonmutating set { configuration.selectedID.wrappedValue = newValue }
    }
    @State private var draft = ""
    @State private var draftID: UUID?
    @State private var draftProjectPath: String?
    @FocusState private var isTextFocused: Bool
    @State private var pendingSave: Task<Void, Never>?
    @State private var showsReplaceConfirmation = false

    private var project: RecordingProject? { configuration.vm.editorProject }
    private var track: CaptionTrack { project?.edits.captions ?? .empty }
    private var controller: LocalTranscriptionController { configuration.vm.transcriptionController }
    private var status: TranscriptionJobStatus { controller.jobStatuses[project?.projectPath ?? ""] ?? .notGenerated }

    var body: some View {
        ScrollViewReader { proxy in
            EditorInspectorPane(configuration: .init(
                title: "Captions",
                detail: "Turn what you say into captions, made on this Mac.",
                showsFooter: true,
                content: {
                    VStack(alignment: .leading, spacing: EditorInspectorMetrics.sectionSpacing) {
                        if track.cues.isEmpty {
                            Text("Captions follow your voice word by word. You can restyle and correct them after.")
                                .font(BlitzType.body).foregroundStyle(BlitzUI.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            if selectedID != nil {
                                EditorInspectorSection(configuration: .init(title: "Edit caption", content: { textEditor }))
                                    .id("caption-editor")
                            } else {
                                Text("Select a caption below or on the timeline to edit its words.")
                                    .font(BlitzType.body).foregroundStyle(BlitzUI.secondaryText)
                            }
                            Toggle("Show captions", isOn: binding(\.isEnabled))
                                .toggleStyle(.blitzSwitch)
                                .help("Show or hide captions in preview and every export. Your caption text stays saved.")
                            if track.isEnabled {
                                EditorInspectorSection(configuration: .init(title: "Style", content: { appearance }))
                            }
                            EditorInspectorSection(configuration: .init(
                                title: track.cues.count == 1 ? "1 caption" : "\(track.cues.count) captions",
                                content: { captionList }))
                        }
                    }
                },
                footer: { footer }
            ))
            .onAppear { loadSelectedText() }
            .onChange(of: selectedID) {
                flushText()
                loadSelectedText()
                if selectedID != nil { proxy.scrollTo("caption-editor", anchor: .top) }
            }
            .onChange(of: draft) { scheduleSave() }
            .onDisappear { flushText() }
            .onChange(of: configuration.transcript) { generateWhenReady() }
            .onChange(of: status) { generateWhenReady() }
            .onChange(of: project?.projectPath) {
                pendingProject = nil
                selectedID = nil
                error = nil
                pendingSave?.cancel()
                pendingSave = nil
                draftID = nil
                draftProjectPath = nil
            }
            .onChange(of: track.cues) {
                if let selectedID, let cue = track.cues.first(where: { $0.id == selectedID }) {
                    if pendingSave == nil { draft = cue.text }
                } else { selectedID = nil }
            }
            .confirmationDialog("Replace caption text from the transcript?", isPresented: $showsReplaceConfirmation) {
                Button("Replace captions", role: .destructive, action: requestGeneration)
            } message: {
                Text("This replaces your caption corrections. Style stays the same. You can undo the replacement.")
            }
        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach(CaptionStyle.allCases, id: \.self) { style in
                    BlitzVisualChoice(configuration: .init(
                        title: style.title,
                        help: style == .outline ? "White text with a black border" : "White text on a dark background",
                        previewShape: .strip,
                        isSelected: track.style == style,
                        action: { binding(\.style).wrappedValue = style },
                        preview: { CaptionStylePreview(style: style) }
                    ))
                }
            }
            EditorInspectorRow(configuration: .init(title: "Size") {
                BlitzSegmentedPicker(configuration: .init(title: "Caption size", options: CaptionSize.allCases,
                    selection: binding(\.size), label: { $0.title }))
                .controlSize(.small)
            })
            EditorInspectorRow(configuration: .init(title: "Position") {
                BlitzSegmentedPicker(configuration: .init(title: "Caption position", options: CaptionPosition.allCases,
                selection: Binding(get: { track.position }, set: { value in
                    var updated = track
                    updated.position = value
                    updated.frame = nil
                    apply(.init(track: updated, actionName: "Move Captions"))
                }), label: { $0.title }))
                .controlSize(.small)
            })
            Toggle("Shadow", isOn: binding(\.shadow)).toggleStyle(.blitzSwitch)
        }
    }

    private var textEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Caption text", text: $draft, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.plain)
                .font(BlitzType.body)
                .padding(12)
                .blitzFieldChrome(isFocused: isTextFocused)
                .focused($isTextFocused)
                .accessibilityLabel("Edit caption text")
                .onSubmit(flushText)
            HStack {
                Text("Saves as you type")
                    .font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                Spacer()
                Button("Done") {
                    flushText()
                    selectedID = nil
                    isTextFocused = false
                }
                .blitzButton(.secondary).controlSize(.small)
            }
        }
    }

    private var captionList: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(track.cues) { cue in
                    Button {
                        flushText()
                        selectedID = cue.id
                        loadSelectedText()
                        isTextFocused = true
                        configuration.playback.pauseForEditing()
                        configuration.playback.seek(to: cue.start)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(cue.text).font(BlitzType.body).fixedSize(horizontal: false, vertical: true)
                            Text("\(SilenceTime.label(cue.start))–\(SilenceTime.label(cue.end))")
                                .font(BlitzType.caption.monospacedDigit()).foregroundStyle(BlitzUI.secondaryText)
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(BlitzSelectionButtonStyle(isSelected: selectedID == cue.id, variant: .tile))
                    .accessibilityLabel("Edit caption: \(cue.text)")
                    .help("Edit this caption’s words")
                }
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if let error {
            Text(error).font(BlitzType.caption).foregroundStyle(BlitzUI.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
        if isGenerating {
            ProgressView("Preparing captions…").font(BlitzType.body)
        } else if status.isRunning {
            TranscriptionActivityView(configuration: .init(status: status,
                detail: controller.jobDetails[project?.projectPath ?? ""],
                startedAt: controller.jobStartedAt[project?.projectPath ?? ""]))
            ProgressView().progressViewStyle(.linear)
        } else if case .downloading(let progress, let phase) = controller.modelState, pendingProject != nil {
            Text("Getting voice-to-text ready (one time) · \(phase)").font(BlitzType.body)
            ProgressView(value: progress)
        } else if status == .noAudio {
            Text("This video has no sound to turn into captions.").font(BlitzType.body)
        } else {
            if case .failed(let message) = status {
                Text(message).font(BlitzType.caption).foregroundStyle(BlitzUI.warning)
            }
            if case .failed(let message) = controller.modelState, pendingProject != nil {
                Text(message).font(BlitzType.caption).foregroundStyle(BlitzUI.warning)
            }
            Button {
                if track.cues.isEmpty { requestGeneration() } else { showsReplaceConfirmation = true }
            } label: {
                Label(track.cues.isEmpty ? "Generate captions" : "Regenerate captions", systemImage: "captions.bubble")
                    .frame(maxWidth: .infinity)
            }
            .blitzButton(track.cues.isEmpty ? .accent : .secondary)
            .disabled(project == nil)
            if configuration.transcript == nil, !controller.modelState.isReady {
                Text("The first time takes a little longer. Your video never leaves this Mac.")
                    .font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
            }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<CaptionTrack, Value>) -> Binding<Value> {
        Binding(get: { track[keyPath: keyPath] }, set: { value in
            var updated = track
            updated[keyPath: keyPath] = value
            apply(.init(track: updated, actionName: "Change Captions"))
        })
    }

    private struct Change {
        let track: CaptionTrack
        let actionName: String
    }

    private func apply(_ change: Change) {
        guard var edits = configuration.vm.editorProject?.edits else { return }
        edits.captions = change.track
        configuration.playback.pauseForEditing()
        error = configuration.vm.applyTimelineEdits(.init(edits: edits, actionName: change.actionName))
            ? nil : configuration.vm.detailMessage
    }

    private func requestGeneration() {
        error = nil
        guard let project else { return }
        if let transcript = configuration.transcript { generate(transcript) }
        else {
            pendingProject = project.projectPath
            controller.retry(.project(URL(fileURLWithPath: project.projectPath)))
        }
    }

    private func generateWhenReady() {
        guard pendingProject == project?.projectPath, let transcript = configuration.transcript,
              !status.isRunning else { return }
        pendingProject = nil
        generate(transcript)
    }

    private func generate(_ transcript: RecordingTranscript) {
        guard !isGenerating, let path = project?.projectPath else { return }
        isGenerating = true
        Task { @MainActor in
            let cues = await Task.detached(priority: .userInitiated) { CaptionGenerator.cues(transcript) }.value
            isGenerating = false
            guard configuration.vm.editorProject?.projectPath == path else { return }
            guard !cues.isEmpty else { error = "No speech was found in this transcript."; return }
            var updated = configuration.vm.editorProject?.edits.captions ?? .empty
            updated.cues = cues
            updated.isEnabled = true
            apply(.init(track: updated, actionName: "Generate Captions"))
        }
    }

    private func loadSelectedText() {
        draftID = selectedID
        draftProjectPath = project?.projectPath
        if let selectedID, let cue = track.cues.first(where: { $0.id == selectedID }) {
            draft = cue.text
        } else {
            draft = ""
        }
    }

    private func scheduleSave() {
        guard let draftID, draftProjectPath == project?.projectPath,
              let cue = track.cues.first(where: { $0.id == draftID }),
              cue.text != draft.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        pendingSave?.cancel()
        pendingSave = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            flushText()
        }
    }

    private func flushText() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let draftID, draftProjectPath == project?.projectPath,
              let updated = CaptionTextEditing.applying(.init(track: track, id: draftID, text: draft)) else { return }
        apply(.init(track: updated, actionName: "Edit Caption Text"))
    }
}

struct CaptionStylePreview: View {
    let style: CaptionStyle

    var body: some View {
        ZStack {
            BlitzUI.cardFill
            if let sprite {
                Image(decorative: sprite.image, scale: 1).resizable().aspectRatio(contentMode: .fit).padding(5)
            }
        }
    }

    private var sprite: CanvasSprite? {
        var track = CaptionTrack.empty
        track.style = style
        return CaptionRenderer.sprite(.init(.init(
            cue: .init(id: UUID(), start: 0, end: 1, text: "Your words", words: []),
            track: track, canvasSize: CGSize(width: 640, height: 360))))
    }
}
