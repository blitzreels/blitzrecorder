import AppKit
import BlitzRecorderCore
import SwiftUI

struct MainView: View {
    struct Configuration {
        let viewModel: RecorderViewModel
        let mcpServer: BlitzRecorderMCPServer
    }

    @Bindable var vm: RecorderViewModel
    private let mcpServer: BlitzRecorderMCPServer
    @State private var retainsEditor = false
    @State private var recorderWidth: CGFloat = 0
    @AppStorage("recorder.sourcesWidth") private var savedSourcesWidth = 232.0
    @State private var sourcesWidthDraft: Double?
    @AppStorage(StudioPanels.sourcesHiddenKey) private var sourcesHidden = false
    private static let sourcesWidthRange = 200.0...380.0

    init(configuration: Configuration) {
        vm = configuration.viewModel
        mcpServer = configuration.mcpServer
    }

    var body: some View {
        WorkspaceNavigation(vm: vm, recorder: vm, mcpServer: mcpServer) {
            ZStack {
                backgroundLayer
                recorderContent()
                    .opacity(vm.isStudioOnScreen ? 1 : 0)
                    .disabled(!vm.isStudioOnScreen)
                    .allowsHitTesting(vm.isStudioOnScreen)
                    .accessibilityHidden(!vm.isStudioOnScreen)

                if (retainsEditor || vm.studioMode == .edit) && vm.canOpenEditor && !vm.hasSeparateEditorWindow {
                    EditorView(vm: vm)
                        .id(vm.lastExportedProject?.id)
                        .opacity(vm.isEditorVisible ? 1 : 0)
                        .disabled(!vm.isEditorVisible)
                        .allowsHitTesting(vm.isEditorVisible)
                        .accessibilityHidden(!vm.isEditorVisible)
                }
                if vm.studioMode == .projects && !vm.isShowingSettings {
                    ProjectLibraryView(vm: vm)
                }
                if vm.isShowingSettings {
                    SettingsView(configuration: .init(viewModel: vm, mcpServer: mcpServer))
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            ExportResultToast(vm: vm)
                .padding(.trailing, 16)
                .padding(.bottom, 44)
        }
        .onChange(of: vm.studioMode, initial: true) { _, mode in
            if mode == .edit { retainsEditor = true }
        }
        .onChange(of: vm.showsLocalPreview, initial: true) { _, visible in
            vm.previewStage.isStudioOnScreen = visible
        }
        .disabled(vm.showsFirstRunOnboarding && !vm.isShowingSettings)
        .accessibilityHidden(vm.showsFirstRunOnboarding && !vm.isShowingSettings)
        .overlay {
            if vm.showsFirstRunOnboarding && !vm.isShowingSettings {
                RecordingAccessCover(vm: vm)
            }
        }
        .task {
            await vm.refreshSources()
            vm.syncSettings()
            vm.refreshTargetWindow()
            vm.loadRecentProjects()
        }
        .task(id: vm.isStudioOnScreen || vm.state != .idle) {
            guard vm.isStudioOnScreen || vm.state != .idle else { return }
            while !Task.isCancelled {
                vm.refreshScreenSourceAvailability()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .task(id: vm.state) {
            vm.refreshScreenSuggestion()
            guard vm.state == .recording else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                vm.refreshScreenSuggestion()
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in
            vm.refreshScreenSuggestion()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            vm.refreshTargetWindow()
        }
    }

    private func recorderContent() -> some View {
        let compactInputs = !sourcesHidden && vm.showsStudioInspector
            && recorderWidth < savedSourcesWidth + EditorPaneSizing.Pane.recorderInspector.minimum
                + EditorPaneSizing.Pane.recorderInspector.previewMinimum + 2 * EditorPaneSizing.dividerSize
        return VStack(spacing: 0) {
            CaptureCommandBar(vm: vm, compactInputs: compactInputs)
                .blitzWindowToolbar()
            recordContent(showSources: !sourcesHidden && !compactInputs)
                .modifier(ScenePicturesModifier(vm: vm))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { recorderWidth = $0 }
        .confirmationDialog(
            "\(vm.session.pendingMicrophoneFallback?.preferredName ?? "Your preferred mic") is not connected",
            isPresented: Binding(
                get: { vm.session.pendingMicrophoneFallback != nil },
                set: { if !$0 { vm.session.pendingMicrophoneFallback = nil } }
            ),
            presenting: vm.session.pendingMicrophoneFallback
        ) { missing in
            if let fallback = missing.fallbackName {
                Button("Record with \(fallback)") { vm.recordWithFallbackMicrophone() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { missing in
            Text(missing.fallbackName == nil
                ? "Connect it, then press Record."
                : "Connect it and press Record again, or record this take with another mic. Your preferred mic stays saved.")
        }
        .confirmationDialog(
            vm.session.pendingMutedMicrophone?.title ?? "",
            isPresented: Binding(
                get: { vm.session.pendingMutedMicrophone != nil },
                set: { if !$0 { vm.session.pendingMutedMicrophone = nil } }
            ),
            presenting: vm.session.pendingMutedMicrophone
        ) { muted in
            Button("Unmute and record") { vm.unmuteMicrophoneAndRecord() }
            Button(muted.recordAnywayTitle) { vm.recordWithMutedMicrophone() }
            Button("Cancel", role: .cancel) {}
        } message: { muted in
            Text(muted.message)
        }
        .dialogIcon(Image(systemName: BlitzSymbols.microphoneMuted))
        .dialogSuppressionToggle("Don't ask again until I unmute", isSuppressed: Binding(
            get: { MutedMicrophonePreference(defaults: .standard).skipsQuestion },
            set: { vm.setSkipsMutedMicrophoneQuestion($0) }
        ))
    }

    private func recordContent(showSources: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if showSources {
                SourcesSidebar(vm: vm)
                    .frame(width: sourcesWidthDraft ?? savedSourcesWidth)
                    .zIndex(1)
                BlitzPaneDivider(configuration: .init(
                    axis: .horizontal,
                    paneSide: .leading,
                    label: "Inputs width",
                    value: Binding(get: { sourcesWidthDraft ?? savedSourcesWidth }, set: { sourcesWidthDraft = $0 }),
                    bounds: Self.sourcesWidthRange,
                    defaultValue: 232,
                    onCommit: {
                        savedSourcesWidth = sourcesWidthDraft ?? savedSourcesWidth
                        sourcesWidthDraft = nil
                    }
                ))
            }

            RecorderInspectorSplitView(showsInspector: vm.showsStudioInspector) {
                VStack(spacing: 12) {
                    ZStack(alignment: .top) {
                        PreviewStageRepresentable(view: vm.previewStage)
                            .accessibilityElement()
                            .accessibilityLabel("Scene preview, \(vm.selectedSceneName)")
                            .accessibilityHint("Use the actions to choose which layer to edit.")
                            .accessibilityAction(named: "Edit screen") { vm.selectSource(.screen); vm.showsStudioInspector = true }
                            .accessibilityAction(named: "Edit camera") { vm.selectSource(.camera); vm.showsStudioInspector = true }
                            .accessibilityAction(named: "Edit background") { vm.selectBackgroundLayer(); vm.showsStudioInspector = true }
                            .opacity(vm.isLivePreviewEnabled ? 1 : 0)
                            .allowsHitTesting(vm.isLivePreviewEnabled)
                            .accessibilityHidden(!vm.isLivePreviewEnabled)

                        if vm.isLivePreviewEnabled {
                            if vm.screenNeedsPicking {
                                ScreenPickPromptOverlay(vm: vm)
                            }
                            SplitDividerOverlay(vm: vm)
                            SideSplitDividerOverlay(vm: vm)
                            CropToolbarOverlay(vm: vm)
                            ShortFormSafeZoneOverlay(vm: vm)
                        } else {
                            LivePreviewOffPlaceholder(vm: vm)
                        }

                        if let remaining = vm.session.countdownRemaining {
                            RecordingCountdownOverlay(configuration: .init(
                                remaining: remaining,
                                onCancel: vm.cancelCountdown
                            ))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    BottomDock(vm: vm)
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 12)
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                .background(BlitzUI.canvasBackground)
            } inspector: {
                RecorderLayerInspector(vm: vm)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var backgroundLayer: some View {
        BlitzUI.canvasBackground
            .ignoresSafeArea()
    }
}

struct LivePreviewOffPlaceholder: View {
    let vm: RecorderViewModel

    var body: some View {
        BlitzUI.canvasBackground
            .overlay {
                VStack(spacing: 12) {
                    Image(systemName: "eye.slash")
                        .font(BlitzType.glyph(28))
                        .foregroundStyle(BlitzUI.accent)
                    Text("Live preview is off")
                        .font(BlitzType.title)
                    Text(vm.previewOffDetail)
                        .font(BlitzType.body)
                        .foregroundStyle(BlitzUI.secondaryText)
                        .multilineTextAlignment(.center)
                    Button("Turn on preview") {
                        vm.setLivePreviewEnabled(true)
                    }
                    .blitzButton(.secondary)
                    .padding(.top, 4)
                }
                .padding(24)
            }
    }
}

@MainActor
extension View {
    func workspaceWindowSurface(vm: RecorderViewModel) -> some View {
        self
            .environment(\.workspaceRecorder, vm)
            .background(BlitzUI.panelBackground)
            .ignoresSafeArea(.container, edges: .top)
            .sheet(item: Binding(
                get: { vm.libraryActions.folderPrompt },
                set: { vm.libraryActions.folderPrompt = $0 }
            )) { prompt in
                ProjectFolderNameEditor(
                    prompt: prompt,
                    name: Binding(
                        get: { vm.libraryActions.folderNameDraft },
                        set: { vm.libraryActions.folderNameDraft = $0 }
                    ),
                    affectedCount: vm.folderPromptAffectedCount(prompt),
                    onSave: { vm.commitFolderPrompt(prompt) }, onCancel: { vm.libraryActions.folderPrompt = nil }
                )
            }
    }
}
