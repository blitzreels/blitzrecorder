import SwiftUI

struct EditorInspector: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsDetail = false
    @Bindable var vm: RecorderViewModel
    var playback: EditorPlaybackController
    @Binding var inspectorTab: EditorInspectorTab
    @Binding var backgroundMusic: ExportBackgroundMusic?
    @Binding var backgroundMusicBookmarkData: Data?
    var persistEditorState: (String) -> Void
    var privacy: PrivacyEditingSession
    var silence: SilenceEditingSession
    var transcript: RecordingTranscript?
    var project: RecordingProject?
    var sceneEvents: [RecordingSceneEvent]
    var captureLayout: CaptureLayout?
    var canvasAspectRatio: CGFloat
    var recordedVideoSources: Set<CaptureSource>
    var scenePresetPreview: BlitzScenePreview
    let layerAssetIDs: [SceneLayerKind: String]
    var selectedSource: SceneLayerKind?
    @Binding var screenZoomDraft: Double?
    @Binding var cameraZoomDraft: Double?
    @Binding var sourceCropDraft: EditorSourceCropDraft?
    @Binding var canvasSceneDraft: RecordingScene?
    @Binding var canvasCommitTask: Task<Void, Never>?
    @Binding var preservesCanvasPreviewOnNextProjectRefresh: Bool
    @Binding var selection: EditorSelection?
    @Binding var editErrorMessage: String?
    var textSelection: Binding<UUID?>
    var zoomSelection: Binding<UUID?>
    /// The Cameras tab's cameras and actions; nil for a recorded take.
    var cameras: EditorCamerasInspector.Configuration?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                inspectorContent
                    .transition(.opacity)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: inspectorTab)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                BlitzMaterialBackground(kind: .sidebar)
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [BlitzUI.accent.opacity(0.035), .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 126)
                    }
            }
            EditorInspectorTabBar(configuration: .init(selection: $inspectorTab, showsCameras: cameras != nil))
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if inspectorTab.sections.count > 1 {
                BlitzSegmentedPicker(configuration: .init(
                    title: inspectorTab.toolName, options: inspectorTab.sections,
                    selection: $inspectorTab, label: { $0.rawValue }, symbolName: { $0.systemImage }
                ))
                .controlSize(.small)
            } else {
                Text(inspectorTab.rawValue)
                    .font(BlitzType.title)
                    .foregroundStyle(BlitzUI.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            Button { showsDetail.toggle() } label: {
                Image(systemName: "info.circle").font(BlitzType.glyph(14))
            }
            .blitzButton(.quiet)
            .controlSize(.mini)
            .accessibilityLabel("About \(inspectorTab.rawValue)")
            .help(inspectorTab.detail)
            .popover(isPresented: $showsDetail, arrowEdge: .bottom) {
                Text(inspectorTab.detail)
                    .font(BlitzType.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 212, alignment: .leading)
                    .padding(14)
            }
        }
        .padding(.horizontal, EditorInspectorMetrics.horizontalPadding)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var inspectorContent: some View {
        switch inspectorTab {
        case .cameras:
            if let cameras {
                EditorInspectorPane(configuration: .init(
                    showsFooter: false,
                    content: { EditorCamerasInspector(configuration: cameras) },
                    footer: { EmptyView() }
                ))
            }
        case .audio:
            EditorInspectorPane(configuration: .init(
                showsFooter: false,
                content: {
                    EditorAudioInspector(configuration: .init(
                        vm: vm, playback: playback, hasMusic: backgroundMusic != nil,
                        music: {
                            EditorBackgroundMusicControl(
                                backgroundMusic: $backgroundMusic,
                                backgroundMusicBookmarkData: $backgroundMusicBookmarkData,
                                persist: persistEditorState
                            )
                        }
                    ))
                },
                footer: { EmptyView() }
            ))
        case .color:
            EditorInspectorPane(configuration: .init(
                showsFooter: false,
                content: { EditorColorInspector(vm: vm, playback: playback, project: project) },
                footer: { EmptyView() }
            ))
        case .privacy:
            EditorPrivacyInspector(configuration: .init(vm: vm, playback: playback, session: privacy))
        case .silence:
            SilenceInspectorPane(session: silence)
        case .mistakes:
            MistakesInspectorPane(configuration: .init(
                session: silence, selection: $selection,
                generateTranscript: {
                    guard let project else { return }
                    vm.transcriptionController.retry(.project(URL(fileURLWithPath: project.projectPath)))
                }
            ))
        case .captions:
            EditorCaptionsInspector(configuration: .init(vm: vm, playback: playback, transcript: transcript, selectedID: Binding(get: {
                if case .placed(let id) = selection, id.kind == .caption { return id.value }
                return nil
            }, set: { value in
                selection = value.map { .placed(.init(kind: .caption, value: $0)) }
            })))
        case .text:
            EditorTextInspector(configuration: .init(
                vm: vm, playback: playback, preview: scenePresetPreview,
                scene: canvasSceneDraft ?? displayedEventScene ?? RecordingScene(settings: vm.settings),
                layout: captureLayout ?? vm.settings.layout,
                selectedID: textSelection
            ))
        case .zoom:
            TimelineEditingPanel(configuration: .init(
                vm: vm, playback: playback,
                preview: scenePresetPreview,
                transcript: transcript, selectedKeyframeID: zoomSelection
            ))
        case .layout:
            EditorInspectorPane(configuration: .init(
                showsFooter: false,
                content: {
                    EditorLayoutInspector(
                        vm: vm,
                        playback: playback,
                        sceneEvents: sceneEvents,
                        captureLayout: captureLayout,
                        canvasAspectRatio: canvasAspectRatio,
                        recordedVideoSources: recordedVideoSources,
                        scenePresetPreview: scenePresetPreview,
                        layerAssetIDs: layerAssetIDs,
                        selectedSource: selectedSource,
                        screenZoomDraft: $screenZoomDraft,
                        cameraZoomDraft: $cameraZoomDraft,
                        sourceCropDraft: $sourceCropDraft,
                        canvasSceneDraft: $canvasSceneDraft,
                        canvasCommitTask: $canvasCommitTask,
                        preservesCanvasPreviewOnNextProjectRefresh: $preservesCanvasPreviewOnNextProjectRefresh,
                        selection: $selection,
                        editErrorMessage: $editErrorMessage
                    )
                },
                footer: { EmptyView() }
            ))
        }
    }

    private var displayedEventScene: RecordingScene? {
        let index = EditorTimelineIndex.eventIndex(at: playback.currentTime, in: sceneEvents)
        return sceneEvents.indices.contains(index) ? sceneEvents[index].scene : nil
    }

}
