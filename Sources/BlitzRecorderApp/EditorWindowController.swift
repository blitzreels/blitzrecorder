import AppKit
import SwiftUI

struct EditorWindowRequest {
    let project: RecordingProjectHistory.Entry?
    let presentsExport: Bool
    var destination = EditorExportDestination.file
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    struct Configuration {
        let recorder: RecorderViewModel
        let mcpServer: BlitzRecorderMCPServer
        let updateController: AppUpdateController
        let showRecorder: () -> Void
        let showSettings: (SettingsPane?) -> Void
        let historyChanged: () -> Void
        let closed: () -> Void
    }

    let viewModel: RecorderViewModel
    private let configuration: Configuration

    init(_ configuration: Configuration) {
        self.configuration = configuration
        viewModel = RecorderViewModel(coordinator: configuration.recorder.coordinator, previewStage: PreviewStageView())
        viewModel.showsFirstRunOnboarding = false
        viewModel.onShowRecorder = configuration.showRecorder
        viewModel.onPresentSettings = configuration.showSettings

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "BlitzRecorder Editor"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .automatic
        window.tabbingIdentifier = MainWindowChrome.tabbingIdentifier
        window.collectionBehavior = [.moveToActiveSpace]
        MainWindowChrome.configure(window)
        window.center()
        super.init(window: window)
        window.delegate = self

        viewModel.onProjectOpened = { [weak self] in self?.updateTitle() }
        viewModel.onEditorHistoryChanged = { [weak self] in
            self?.updateTitle()
            configuration.historyChanged()
        }
        viewModel.onFillEditorWindow = { [weak window] in
            guard let window, let frame = window.screen?.visibleFrame else { return }
            window.setFrame(frame, display: true, animate: true)
        }
        let host = NSHostingView(rootView: EditorWindowView(
            vm: viewModel, recorder: configuration.recorder, mcpServer: configuration.mcpServer
        ).environmentObject(configuration.updateController))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        window.contentMinSize = MainWindowController.minimumWindowContentSize
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(_ request: EditorWindowRequest) {
        adoptSharedSettings()
        if let project = request.project {
            viewModel.openProject(project)
        }
        if request.presentsExport, viewModel.isEditorVisible,
           request.project == nil || request.project?.id == viewModel.lastExportedProject?.id {
            viewModel.exports.editorExportDestination = request.destination
            viewModel.exports.isEditorExportPresented = true
        }
        updateTitle()
        showWindow(nil)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        adoptSharedSettings()
        configuration.historyChanged()
    }

    /// Settings such as the export folder change in the main window; this window reads them when it comes back.
    private func adoptSharedSettings() {
        viewModel.settings = configuration.recorder.coordinator.settings
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.studioMode = .projects
        window?.contentView = nil
        configuration.closed()
    }

    private func updateTitle() {
        window?.title = viewModel.isEditorVisible
            ? "BlitzRecorder Editor — \(viewModel.lastExportedProject?.displayTitle ?? "Video")"
            : "BlitzRecorder Editor — Library"
    }
}

private struct EditorWindowView: View {
    @Bindable var vm: RecorderViewModel
    let recorder: RecorderViewModel
    let mcpServer: BlitzRecorderMCPServer

    var body: some View {
        WorkspaceNavigation(vm: vm, recorder: recorder, mcpServer: mcpServer) {
            if vm.isEditorVisible {
                EditorView(vm: vm).id(vm.lastExportedProject?.id)
            } else {
                ProjectLibraryView(vm: vm)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            ExportResultToast(vm: vm).padding(16)
        }
    }
}
