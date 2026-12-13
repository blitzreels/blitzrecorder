import SwiftUI

struct EditorLayoutInspector: View {
    @Bindable var vm: RecorderViewModel
    let playback: EditorPlaybackController
    let sceneEvents: [RecordingSceneEvent]
    let captureLayout: CaptureLayout?
    let canvasAspectRatio: CGFloat
    let recordedVideoSources: Set<CaptureSource>
    let scenePresetPreview: BlitzScenePreview
    /// The file each canvas layer shows in the current scene.
    let layerAssetIDs: [SceneLayerKind: String]
    /// The layer picked on the canvas, so its section reads as the one being edited.
    let selectedSource: SceneLayerKind?
    @Binding var screenZoomDraft: Double?
    @Binding var cameraZoomDraft: Double?
    @Binding var sourceCropDraft: EditorSourceCropDraft?
    @Binding var canvasSceneDraft: RecordingScene?
    @Binding var canvasCommitTask: Task<Void, Never>?
    @Binding var preservesCanvasPreviewOnNextProjectRefresh: Bool
    @Binding var selection: EditorSelection?
    @Binding var editErrorMessage: String?
    @State private var screenHeightDraft: Double?
    @State private var cameraWidthDraft: Double?
    @State var showsFrameDetails = false
    @State private var popoutHeadroomDraft: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: EditorInspectorMetrics.sectionSpacing) {
            if let scene = displayedCanvasScene, sourceCropDraft == nil {
                VStack(alignment: .leading, spacing: 8) {
                    BlitzInspectorHeading(configuration: .init(
                        title: "Canvas look",
                        detail: sceneEvents.count > 1 ? "Part \(currentEventIndex + 1) of \(sceneEvents.count)" : "Whole video"
                    ))
                    CanvasLookRow(configuration: .init(
                        scene: scene, preview: scenePresetPreview, scope: "this segment",
                        hover: { look in
                            guard let look, canvasSceneDraft == nil else {
                                playback.previewCanvasLook(nil)
                                return
                            }
                            var preview = scene
                            look.apply(to: &preview)
                            playback.previewCanvasLook(preview)
                        }, select: applyCanvasLook
                    ))
                }
            }
            if sourceCropDraft == nil, currentEventIndex > 0, sceneEvents.indices.contains(currentEventIndex) {
                transitionSection(sceneEvents[currentEventIndex])
            }
            sceneControlsSection
            backgroundSection
            if renders(.screen) {
                sourceSection(.screen) { screenControls }
            }
            if renders(.camera) {
                sourceSection(.camera) { cameraControlsSection }
            }
            if showsSecondCamera {
                sourceSection(.secondCamera) { secondCameraControls }
            }
            cameraTilesSection
        }
        .onChange(of: currentEventIndex) { playback.previewCanvasLook(nil) }
    }

    private func transitionSection(_ event: RecordingSceneEvent) -> some View {
        let duration = event.transition.duration
        let detail = event.transition.isCut ? "Instant" : "\((duration * 1000).formatted(.number.precision(.fractionLength(0)))) ms"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                BlitzInspectorHeading(configuration: .init(title: "Transition", detail: detail))
                Button {
                    playback.play(from: max(0, event.time - 0.25))
                } label: {
                    Label("Replay", systemImage: "arrow.counterclockwise")
                }
                .blitzButton(.quiet)
                .controlSize(.small)
                .disabled(!playback.isReady || canvasCommitTask != nil)
                .help("Play from just before this part starts")
            }
            BlitzSegmentedPicker<SceneTransitionPreset?>(configuration: .init(
                title: "Transition into this part",
                options: SceneTransitionPreset.allCases.map(Optional.some),
                selection: Binding(get: { SceneTransitionPreset.matching(event.transition) }, set: { choice in
                    guard let choice else { return }
                    let index = currentEventIndex
                    playback.pauseForEditing()
                    if vm.applySceneTransition(.init(index: index, preset: choice, timelineDuration: timelineDuration)) {
                        selection = .segment(index)
                    } else {
                        editErrorMessage = vm.detailMessage
                    }
                }),
                label: { $0?.rawValue ?? "" },
                help: { choice in
                    switch choice {
                    case .cut: "Switch immediately"
                    case .quick: "Move quickly and settle in 0.2 seconds"
                    case .smooth: "Ease in and out over 0.35 seconds"
                    case .glide: "Start and finish gently over 0.55 seconds"
                    case nil: nil
                    }
                }
            ))
            .controlSize(.small)
        }
    }

    var showsSecondCamera: Bool {
        renders(.camera) && currentEventScene?.sceneLayout.secondCameraFrame != nil
    }

    private func sectionTitle(_ kind: SceneLayerKind) -> String {
        switch kind {
        case .screen: "Screen"
        case .camera: showsSecondCamera ? "Camera 1" : "Camera"
        case .secondCamera: "Camera 2"
        }
    }

    @ViewBuilder
    private var secondCameraControls: some View {
        if sourceCropDraft?.kind == .secondCamera {
            Text("Drag the frame on the video, then click Done.")
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
        } else if sourceCropDraft == nil {
            Button { beginEditorSourceCrop(.secondCamera) } label: {
                Label("Crop", systemImage: "crop").lineLimit(1).frame(maxWidth: .infinity)
            }
            .blitzButton(.secondary)
            .help("Choose the part of Camera 2 that fills its frame. Done applies it; Cancel keeps the current framing.")
        }
    }

    /// Spacing and shape of the two camera tiles, from presets so both tiles always stay even.
    @ViewBuilder
    private var cameraTilesSection: some View {
        if showsSecondCamera, sourceCropDraft == nil, let scene = currentEventScene {
            let context = EditorSceneTiles.Context(scene: scene, layout: captureLayout ?? .horizontal,
                                                   sourceAspectRatios: playback.sourceAspectRatios(for: scene))
            VStack(alignment: .leading, spacing: 12) {
                Text("Tiles")
                    .font(BlitzType.section)
                    .foregroundStyle(BlitzUI.primaryText)
                    .frame(minHeight: 24)
                SceneTileControls(configuration: .init(
                    tiles: EditorSceneTiles.current(context),
                    layout: context.layout,
                    cameraAspectRatio: EditorSceneTiles.cameraAspectRatio(context),
                    includesScreen: EditorSceneTiles.includesScreen(scene),
                    apply: { tiles in
                        playback.pauseForEditing()
                        if !vm.applyProjectSceneEdit(eventIndex: currentEventIndex,
                                                     EditorSceneTiles.edit(.init(tiles: tiles, context: context))) {
                            editErrorMessage = vm.detailMessage
                        }
                    }
                ))
            }
        }
    }

    private func renders(_ source: CaptureSource) -> Bool {
        currentEventScene?.renderedSources.contains(source) == true
    }

    private func sourceSection<Content: View>(
        _ kind: SceneLayerKind,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(sectionTitle(kind))
                    .font(BlitzType.section)
                    .foregroundStyle(BlitzUI.primaryText)
                Spacer(minLength: 0)
                if isFramingChanged(kind) {
                    Button("Reset") { resetFraming(kind) }
                        .blitzButton(.quiet)
                        .controlSize(.small)
                        .help("Back to the layout's own framing")
                }
            }
            .frame(minHeight: 24)
            content()
        }
        .padding(selectedSource == kind ? 10 : 0)
        .background {
            if selectedSource == kind { BlitzSelectedBackground(cornerRadius: BlitzUI.cardRadius) }
        }
        .padding(selectedSource == kind ? -10 : 0)
        .animation(.easeOut(duration: 0.12), value: selectedSource)
    }

    var currentEventIndex: Int {
        EditorTimelineIndex.eventIndex(at: playback.currentTime, in: sceneEvents)
    }

    private var currentEventScene: RecordingScene? {
        sceneEvents.indices.contains(currentEventIndex) ? sceneEvents[currentEventIndex].scene : nil
    }

    var displayedCanvasScene: RecordingScene? {
        canvasSceneDraft ?? currentEventScene
    }

    @ViewBuilder
    private var sceneControlsSection: some View {
        if let scene = currentEventScene, captureLayout != nil {
            VStack(alignment: .leading, spacing: 12) {
                BlitzInspectorHeading(configuration: .init(title: "Composition", detail: nil))
                LazyVGrid(columns: scenePresetColumns, spacing: 8) {
                    ForEach(
                        (ScenePreset.allCases + (playback.hasSecondCamera ? ScenePreset.twoCameraPresets : [])).filter {
                            $0.supports(captureLayout ?? .horizontal)
                                && $0.requiredVideoSources.isSubset(of: recordedVideoSources)
                        },
                        id: \.self
                    ) { preset in
                        let layout = editorLayout(for: preset)
                        BlitzScenePresetCard(
                            preset: preset,
                            layout: captureLayout ?? .horizontal,
                            isSelected: EditorScenePresetSelection.isSelected(
                                .init(preset: preset, scene: scene, layout: layout)),
                            isEnabled: true,
                            availableSources: recordedVideoSources,
                            preview: scenePresetPreview
                        ) {
                            applyScenePreset(.init(preset: preset, eventIndex: currentEventIndex))
                        }
                        .help(
                            "\(preset.compactTitle) for this whole part. Right-click to use it from the playhead on. "
                                + "Drag the screen or camera on the video to move them."
                        )
                        .contextMenu {
                            Button("Use from the playhead on", systemImage: BlitzSymbols.edit) {
                                applyScenePresetFromPlayhead(preset)
                            }
                            .disabled(!canSplitAtPlayhead)
                            Button("Use for this whole part") {
                                applyScenePreset(.init(preset: preset, eventIndex: currentEventIndex))
                            }
                        }
                    }
                }
                BlitzInlineActions(entries: [.item(.init(
                    title: "Split at playhead",
                    subtitle: "Start a new part here, so the layout can change from this point on. "
                        + "Right-click a layout to split and use it in one step.",
                    systemImage: BlitzSymbols.edit,
                    isEnabled: canSplitAtPlayhead,
                    action: { _ = splitAtPlayhead() }
                ))])
                arrangementControls(scene)
            }
        }
    }

    private var scenePresetColumns: [GridItem] {
        [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
    }

    @ViewBuilder
    private var screenControls: some View {
        if sceneEvents.count > 1 {
            Text("Changes apply to part \(currentEventIndex + 1)")
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
        }
        if sourceCropDraft?.kind != .screen {
            SourceFramingPicker(selection: segmentSceneBinding(\.screenContentMode, fallback: .fill))
            BlitzInspectorSlider(
            configuration: .init(
                title: "Zoom",
                value: screenZoomBinding,
                range: 0...0.75,
                step: 0.001,
                valueLabel: EditorSourceZoom.label(screenZoomValue),
                input: .cropZoom,
                onEditingChanged: { if !$0 { commitScreenZoom() } },
                onReset: {
                    previewScreenZoom(0)
                    commitScreenZoom()
                }
            ))
            .help("Zoom into the screen recording")
        }
        if sourceCropDraft?.kind == .screen {
            Text("Drag the frame on the video, then click Done.")
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
        } else if sourceCropDraft == nil {
            Button { beginEditorSourceCrop(.screen) } label: {
                Label("Crop", systemImage: "crop").lineLimit(1).frame(maxWidth: .infinity)
            }
            .blitzButton(.secondary)
            .help("Choose the part of your screen that fills its frame. Done applies it; Cancel keeps the current framing.")
        }
    }

    @ViewBuilder
    private var cameraControlsSection: some View {
        if let scene = currentEventScene, scene.enabledSources.contains(.camera) {
            VStack(alignment: .leading, spacing: 14) {
                if sourceCropDraft?.kind != .camera,
                   SceneLayout.isCameraInsetFrame(scene.sceneLayout.cameraFrame) {
                    CameraInsetFrameControlPanel(configuration: editorCameraInsetConfiguration)
                }

                CameraImageControls(configuration: editorCameraImageConfiguration)

                if showsEditorCameraShadow && sourceCropDraft?.kind != .camera {
                    Toggle("Shadow", isOn: segmentSceneBinding(\.cameraShadowEnabled, fallback: false))
                        .toggleStyle(.blitzSwitch)
                        .help("Add a soft shadow under the camera")
                }
            }
        }
    }

    /// The studio's Arrangement, Order, Screen and Pop out height, so a part reads and changes like its scene did.
    @ViewBuilder
    private func arrangementControls(_ scene: RecordingScene) -> some View {
        if scene.renderedSources.isSuperset(of: [.screen, .camera]), scene.sceneLayout.secondCameraFrame == nil {
            let canvas = captureLayout ?? .horizontal
            let context = SceneArrangementLayout.Context(current: scene.sceneLayout, layout: canvas,
                                                         visibleSources: scene.renderedSources)
            let arrangement = SceneArrangementLayout.arrangement(context)
            let isVertical = canvas == .vertical
            SceneLayoutChoiceRow(configuration: .init(
                title: "Arrangement",
                options: [SceneCameraArrangement.split, .floating, .popOut],
                selection: arrangement,
                label: {
                    switch $0 {
                    case .split: isVertical ? "Stacked" : "Side by side"
                    case .floating: "Floating"
                    case .popOut: "Pop out"
                    }
                },
                help: {
                    switch $0 {
                    case .split: "The screen and camera each get their own space"
                    case .floating: "The camera floats over the screen"
                    case .popOut: "Your head breaks out of the camera frame. Your room stays inside."
                    }
                },
                sceneLayout: { SceneArrangementLayout.layout(.init(context: context, arrangement: $0)) },
                layout: canvas,
                preview: scenePresetPreview,
                select: { applyArrangementLayout(SceneArrangementLayout.layout(.init(context: context, arrangement: $0))) }
            ))
            if !isVertical, let side = scene.sceneLayout.cameraSide, arrangement == .split {
                cameraWidthControl(.init(scene: scene, canvas: canvas, side: side))
            }
            if let splitHeight = scene.sceneLayout.screenSplitHeight {
                if arrangement == .split {
                    SceneLayoutChoiceRow(configuration: .init(
                        title: "Order",
                        options: [false, true],
                        selection: scene.sceneLayout.cameraOnTop,
                        label: { $0 ? "Camera on top" : "Screen on top" },
                        help: { $0 ? "The camera sits above the screen" : "The screen sits above the camera" },
                        sceneLayout: {
                            SceneArrangementLayout.stacked(.init(
                                current: scene.sceneLayout, screenHeight: splitHeight, cameraOnTop: $0))
                        },
                        layout: canvas,
                        preview: scenePresetPreview,
                        select: {
                            applyArrangementLayout(SceneArrangementLayout.stacked(.init(
                                current: scene.sceneLayout, screenHeight: splitHeight, cameraOnTop: $0)))
                        }
                    ))
                }
                BlitzInspectorSlider(configuration: .init(
                    title: "Screen",
                    value: Binding(get: { screenHeightDraft ?? Double(splitHeight) }, set: { screenHeightDraft = $0 }),
                    range: Double(SceneLayout.minimumScreenSplitHeight)...Double(SceneLayout.maximumScreenSplitHeight),
                    step: 0.005,
                    valueLabel: "\(Int(((screenHeightDraft ?? Double(splitHeight)) * 100).rounded()))%",
                    input: .percent,
                    onEditingChanged: { editing in
                        guard !editing, let draft = screenHeightDraft else { return }
                        screenHeightDraft = nil
                        applyArrangementLayout(SceneArrangementLayout.stacked(.init(
                            current: scene.sceneLayout, screenHeight: CGFloat(draft),
                            cameraOnTop: scene.sceneLayout.cameraOnTop)))
                    },
                    onReset: {
                        applyArrangementLayout(SceneArrangementLayout.stacked(.init(
                            current: scene.sceneLayout, screenHeight: SceneLayout.defaultScreenSplitHeight,
                            cameraOnTop: scene.sceneLayout.cameraOnTop)))
                    }
                ))
                .help("How much of the height the screen takes")
                if arrangement == .popOut {
                    let headroom = popoutHeadroomDraft ?? Double(scene.sceneLayout.cameraPopoutHeadroom)
                    BlitzInspectorSlider(configuration: .init(
                        title: "Pop out height",
                        value: Binding(get: { headroom }, set: { popoutHeadroomDraft = $0 }),
                        range: Double(CameraPopoutStyle.headroomRange.lowerBound)...Double(
                            CameraPopoutStyle.headroomRange.upperBound),
                        step: 0.01,
                        valueLabel: "\(Int((headroom * 100).rounded()))%",
                        input: .percent,
                        onEditingChanged: { editing in
                            guard !editing, let draft = popoutHeadroomDraft else { return }
                            popoutHeadroomDraft = nil
                            applyArrangementLayout(SceneArrangementLayout.withPopoutHeadroom(.init(
                                current: scene.sceneLayout, headroom: CGFloat(draft))))
                        },
                        onReset: {
                            applyArrangementLayout(SceneArrangementLayout.withPopoutHeadroom(.init(
                                current: scene.sceneLayout, headroom: CameraPopoutStyle.defaultHeadroom)))
                        }
                    ))
                    .help("How much of you breaks out above the camera box. "
                        + "Your picture keeps its size; the screen comes down over the box.")
                }
            }
        }
    }

    private struct CameraWidthContext {
        let scene: RecordingScene
        let canvas: CaptureLayout
        let side: SceneCameraSide
    }

    private func cameraWidthControl(_ context: CameraWidthContext) -> some View {
        let width = cameraWidthDraft ?? Double(context.scene.sceneLayout.cameraFrame.width)
        func layout(_ value: Double) -> SceneLayout {
            SceneLayout.sideBySideLayout(.init(cameraWidth: CGFloat(value), cameraSide: context.side))
        }
        return BlitzInspectorSlider(configuration: .init(
            title: "Camera width",
            value: Binding(get: { width }, set: { value in
                if cameraWidthDraft == nil { playback.pauseForEditing() }
                cameraWidthDraft = value
                var preview = context.scene
                preview.sceneLayout = layout(value)
                playback.setPreviewSceneOverride(preview, at: playback.currentTime)
            }),
            range: Double(SceneLayout.minimumSideBySideCameraWidth)...Double(SceneLayout.maximumSideBySideCameraWidth),
            step: 0.005,
            valueLabel: width.formatted(.percent.precision(.fractionLength(0...1))),
            input: .percent,
            onEditingChanged: { editing in
                guard !editing, let draft = cameraWidthDraft else { return }
                cameraWidthDraft = nil
                playback.setPreviewSceneOverride(nil, at: playback.currentTime)
                applyArrangementLayout(layout(draft))
            },
            onReset: {
                applyArrangementLayout(layout(Double(SceneLayout.defaultSideBySideCameraWidth(for: context.canvas))))
            }
        ))
        .help("Adjust the space shared by the camera and screen in this segment")
    }

    private func applyArrangementLayout(_ layout: SceneLayout) {
        guard let scene = currentEventScene, scene.sceneLayout != layout else { return }
        playback.pauseForEditing()
        guard vm.applyProjectSceneEdit(eventIndex: currentEventIndex, { $0.sceneLayout = layout }) else {
            editErrorMessage = vm.detailMessage
            return
        }
        selection = .segment(currentEventIndex)
    }

    private func editorLayout(for preset: ScenePreset) -> SceneLayout {
        SceneLayout.presetLayout(
            preset,
            for: captureLayout ?? .horizontal,
            screenAspectRatio: playback.sourceAspectRatios[.screen] ?? SceneLayout.defaultScreenAspectRatio,
            cameraAspectRatio: playback.sourceAspectRatios[.camera] ?? SceneLayout.cameraAspectRatio
        )
    }

    private var timelineDuration: Double {
        EditorSessionMetrics.timelineDuration(playbackDuration: playback.duration,
                                              lastEventTime: sceneEvents.last?.time ?? 0)
    }

    private var canSplitAtPlayhead: Bool {
        EditorSceneSplit.canSplit(.init(
            time: playback.currentTime,
            duration: timelineDuration,
            eventTimes: sceneEvents.map(\.time)
        ))
    }

    private func splitAtPlayhead() -> Int? {
        playback.pauseForEditing()
        guard let index = vm.splitProjectScene(.init(
            time: playback.currentTime,
            duration: timelineDuration
        )) else {
            editErrorMessage = vm.detailMessage
            return nil
        }
        selection = .segment(index)
        return index
    }

    private func applyScenePresetFromPlayhead(_ preset: ScenePreset) {
        guard let index = splitAtPlayhead() else { return }
        applyScenePreset(.init(preset: preset, eventIndex: index))
    }

    private struct PresetApplication {
        let preset: ScenePreset
        let eventIndex: Int
    }

    private func applyScenePreset(_ application: PresetApplication) {
        let preset = application.preset
        let index = application.eventIndex
        if let correction = EditorScenePresetSourceCorrection.correction(for: preset) {
            playback.pauseForEditing()
            guard vm.applyProjectSceneCorrection(.init(eventIndex: index, correction: correction)) else {
                editErrorMessage = vm.detailMessage
                return
            }
            selection = .segment(index)
            return
        }
        let layout = editorLayout(for: preset)
        let angles = vm.lastExportedProject?.cameraAngles ?? []
        let canvas = captureLayout ?? .horizontal
        playback.pauseForEditing()
        guard
            vm.applyProjectSceneEdit(
                eventIndex: index,
                { scene in
                    scene.sceneLayout = layout
                    scene.cameraContentMode = .fill
                    let video = preset.requiredVideoSources
                    scene.enabledSources.subtract([.screen, .camera])
                    scene.enabledSources.formUnion(video)
                    for source in video { scene.sourceOpacities[source] = 1 }
                    if layout.secondCameraFrame != nil {
                        if let speakers = MulticamShot.speakers(in: angles) {
                            scene.cameraFeeds = CameraFeeds(camera: speakers.left, secondCamera: speakers.right)
                            let shot = MulticamShot.sideBySide(left: speakers.left, right: speakers.right)
                            MulticamShot.frameSpeakers(in: &scene, .init(
                                angles: angles, canvas: canvas, framing: .standard(for: shot)))
                        } else {
                            scene.cameraFeeds = .main
                        }
                    }
                })
        else {
            editErrorMessage = vm.detailMessage
            return
        }
        selection = .segment(index)
    }

    private var screenZoomValue: Double {
        EditorSourceZoom.value(draft: screenZoomDraft, amount: currentEventScene?.screenCropAmount ?? .zero)
    }

    private var screenZoomBinding: Binding<Double> {
        Binding(
            get: { screenZoomValue },
            set: { previewScreenZoom($0) }
        )
    }

    private func previewScreenZoom(_ zoom: Double) {
        guard var scene = currentEventScene else { return }
        let clamped = EditorSourceZoom.clamped(zoom)
        if screenZoomDraft == nil {
            playback.pauseForEditing()
        }
        screenZoomDraft = clamped
        scene.screenCropAmount = EditorSourceZoom.amount(clamped)
        playback.setPreviewSceneOverride(scene, at: playback.currentTime)
    }

    private func commitScreenZoom() {
        guard let zoom = screenZoomDraft else { return }
        let index = currentEventIndex
        let succeeded = vm.applyProjectSceneEdit(eventIndex: index) { scene in
            scene.screenCropAmount = EditorSourceZoom.amount(zoom)
        }
        screenZoomDraft = nil
        if !succeeded {
            playback.setPreviewSceneOverride(nil, at: playback.currentTime)
            editErrorMessage = vm.detailMessage
        }
    }

    private var cameraZoomValue: Double {
        EditorSourceZoom.value(draft: cameraZoomDraft, amount: currentEventScene?.cameraCropAmount ?? .zero)
    }

    private var cameraZoomBinding: Binding<Double> {
        Binding(
            get: { cameraZoomValue },
            set: { previewCameraZoom($0) }
        )
    }

    private func previewCameraZoom(_ zoom: Double) {
        guard var scene = currentEventScene else { return }
        let clamped = EditorSourceZoom.clamped(zoom)
        if cameraZoomDraft == nil {
            playback.pauseForEditing()
        }
        cameraZoomDraft = clamped
        scene.cameraContentMode = .fill
        scene.cameraCropAmount = EditorSourceZoom.amount(clamped)
        if clamped < 0.001 {
            scene.cameraCropPosition = .zero
        }
        playback.setPreviewSceneOverride(scene, at: playback.currentTime)
    }

    private func commitCameraZoom() {
        guard let zoom = cameraZoomDraft else { return }
        let index = currentEventIndex
        let succeeded = vm.applyProjectSceneEdit(eventIndex: index) { scene in
            scene.cameraContentMode = .fill
            scene.cameraCropAmount = EditorSourceZoom.amount(zoom)
            if zoom < 0.001 {
                scene.cameraCropPosition = .zero
            }
        }
        cameraZoomDraft = nil
        if !succeeded {
            playback.setPreviewSceneOverride(nil, at: playback.currentTime)
            editErrorMessage = vm.detailMessage
        }
    }

    private func beginEditorSourceCrop(_ kind: SceneLayerKind) {
        guard let draft = EditorSourceCropSession.begin(.init(
            kind: kind, eventIndex: currentEventIndex, sceneEvents: sceneEvents
        )) else { return }
        playback.pauseForEditing()
        screenZoomDraft = nil
        cameraZoomDraft = nil
        sourceCropDraft = draft
        if kind.isCamera, let assetID = layerAssetIDs[kind] {
            selection = .asset(assetID)
        }
    }

    private func resetEditorSourceCrop() {
        if let sourceCropDraft {
            self.sourceCropDraft = EditorSourceCropSession.resetting(sourceCropDraft)
            return
        }
        previewCameraZoom(0)
        commitCameraZoom()
    }

    private var editorCameraInsetConfiguration: CameraInsetFrameControlsConfiguration {
        let layout = captureLayout ?? .horizontal
        let sceneLayout = currentEventScene?.sceneLayout ?? SceneLayout(cameraFrame: .zero)
        let frame = sceneLayout.cameraFrame
        return CameraInsetFrameControlsConfiguration(
            alignment: Binding(
                get: { SceneLayout.cameraInsetAlignment(for: frame) },
                set: { applyEditorCameraInsetChange(.alignment($0)) }
            ),
            alignments: CameraInsetAlignment.allCases,
            shape: Binding(
                get: { sceneLayout.cameraInsetShape(in: layout) },
                set: { applyEditorCameraInsetChange(.shape($0)) }
            ),
            shapes: CameraInsetShape.allCases,
            size: Binding(
                get: { Double(sceneLayout.cameraInsetSize(in: layout)) },
                set: { applyEditorCameraInsetChange(.size(CGFloat($0))) }
            ),
            sizeRange: Double(SceneLayout.minimumCameraInsetSize)...Double(
                SceneLayout.maximumCameraInsetSize(for: layout)
            )
        )
    }

    private func applyEditorCameraInsetChange(_ change: EditorCameraInsetControlChange) {
        guard let scene = currentEventScene, let layout = captureLayout else { return }
        let frame = scene.sceneLayout.cameraFrame
        var alignment = SceneLayout.cameraInsetAlignment(for: frame)
        var shape = scene.sceneLayout.cameraInsetShape(in: layout)
        var size = scene.sceneLayout.cameraInsetSize(in: layout)

        switch change {
        case .alignment(let value):
            alignment = value
        case .shape(let value):
            shape = value
        case .size(let value):
            size = value
        }

        let sourceAspectRatio = playback.sourceAspectRatios[.camera] ?? SceneLayout.cameraAspectRatio
        let nextFrame = SceneLayout.cameraInsetFrame(
            for: layout,
            alignment: alignment,
            shape: shape,
            size: size,
            sourceAspectRatio: sourceAspectRatio
        )
        playback.pauseForEditing()
        guard vm.applyProjectSceneEdit(eventIndex: currentEventIndex, { editedScene in
            editedScene.sceneLayout.cameraFrame = nextFrame
            editedScene.sceneLayout.cameraMask = shape.cameraMask
        }) else {
            editErrorMessage = vm.detailMessage
            return
        }
    }

    private var showsEditorCameraShadow: Bool {
        let scene = sourceCropDraft?.scene ?? currentEventScene
        return scene.map { SceneLayout.isCameraInsetFrame($0.sceneLayout.cameraFrame) } ?? false
    }

    private var editorCameraImageConfiguration: CameraImageControlsConfiguration {
        let scene = sourceCropDraft?.scene ?? currentEventScene
        let position = scene?.cameraCropPosition ?? .zero
        let amount = scene?.cameraCropAmount ?? .zero
        let isCentered = max(amount.x, amount.y) < 0.001
            && abs(position.x) < 0.001
            && abs(position.y) < 0.001
        return CameraImageControlsConfiguration(
            contentMode: segmentSceneBinding(\.cameraContentMode, fallback: .fill),
            cropZoom: cameraZoomBinding,
            isCropModeEnabled: sourceCropDraft?.kind == .camera,
            showsContentMode: !showsEditorCameraShadow,
            isResetDisabled: isCentered,
            showsResetButton: false,
            onCropZoomEditingChanged: { isEditing in
                if !isEditing {
                    commitCameraZoom()
                }
            },
            onBeginCrop: { beginEditorSourceCrop(.camera) },
            onResetCrop: resetEditorSourceCrop
        )
    }

    private func isFramingChanged(_ kind: SceneLayerKind) -> Bool {
        guard let scene = currentEventScene else { return false }
        let amount = scene.sourceCropAmount(for: kind)
        let position = scene.sourceCropPosition(for: kind)
        let mode = kind == .screen ? scene.screenContentMode : scene.cameraContentMode
        return max(amount.x, amount.y) > 0.001 || abs(position.x) > 0.001 || abs(position.y) > 0.001 || mode != .fill
    }

    private func resetFraming(_ kind: SceneLayerKind) {
        playback.pauseForEditing()
        screenZoomDraft = nil
        cameraZoomDraft = nil
        sourceCropDraft = nil
        guard vm.applyProjectSceneEdit(eventIndex: currentEventIndex, { scene in
            if kind == .screen {
                scene.screenCropAmount = .zero
                scene.screenCropPosition = .zero
                scene.screenContentMode = .fill
            } else if kind == .secondCamera {
                scene.secondCameraCropAmount = .zero
                scene.secondCameraCropPosition = .zero
            } else {
                scene.cameraCropAmount = .zero
                scene.cameraCropPosition = .zero
                scene.cameraContentMode = .fill
            }
        }) else {
            editErrorMessage = vm.detailMessage
            return
        }
    }

    private func segmentSceneBinding<Value>(
        _ keyPath: WritableKeyPath<RecordingScene, Value>,
        fallback: Value
    ) -> Binding<Value> {
        let index = currentEventIndex
        let value = currentEventScene?[keyPath: keyPath] ?? fallback
        return Binding(
            get: { value },
            set: { newValue in
                vm.applyProjectSceneEdit(eventIndex: index) { $0[keyPath: keyPath] = newValue }
            }
        )
    }
}
