import AppKit
import SwiftUI

struct ProjectLibraryRenameRequest {
    let project: RecordingProjectHistory.Entry
    let title: String
}

struct ProjectTranscriptTitleRequest {
    let project: RecordingProjectHistory.Entry
    let transcript: String
}

struct ProjectTranscriptSpeakerRenameRequest {
    let project: RecordingProjectHistory.Entry
    let rename: TranscriptSpeakerRenameRequest
}

struct ProjectLibraryNavigationState: Equatable {
    enum Section: String, CaseIterable {
        case recordings = "Recordings"
        case shared = "Shared"
    }
    var section: Section = .recordings
    var folderScope: ProjectFolderScope?
    var selectedProjectIDs: Set<UUID> = []
    var searchText = ""
    var filters = ProjectLibraryFilters()
    var stage = LibraryStage.all

    mutating func reconcileSelection(availableProjectIDs: [UUID]) {
        let validSelection = selectedProjectIDs.intersection(availableProjectIDs)
        let nextSelection = validSelection.isEmpty
            ? Set(availableProjectIDs.prefix(1))
            : validSelection
        guard nextSelection != selectedProjectIDs else { return }
        selectedProjectIDs = nextSelection
    }

    struct Removal {
        let previousOrder: [UUID]
        let removedIDs: Set<UUID>
        let availableIDs: [UUID]
    }

    mutating func reconcileAfterRemoval(_ request: Removal) {
        let remaining = selectedProjectIDs.subtracting(request.removedIDs).intersection(request.availableIDs)
        if !remaining.isEmpty {
            selectedProjectIDs = remaining
            return
        }
        let anchor = request.previousOrder.firstIndex { selectedProjectIDs.contains($0) } ?? 0
        let available = Set(request.availableIDs)
        let next = request.previousOrder.dropFirst(anchor).first { available.contains($0) }
            ?? request.previousOrder.prefix(anchor).last { available.contains($0) }
            ?? request.availableIDs.first
        selectedProjectIDs = next.map { [$0] } ?? []
    }
}

struct ProjectLibraryView: View {
    @Bindable var vm: RecorderViewModel
    @Bindable var sharing = HostedVideoShareController.shared
    @State var dropTargetID: String?
    @AppStorage("library.foldersExpanded") var foldersExpanded = true
    @State var openingProjectID: UUID?
    @State private var projectsPendingDeletion: [RecordingProjectHistory.Entry] = []
    @State private var projectPendingRename: RecordingProjectHistory.Entry?
    @State var titleGenerationProjectID: UUID?
    let metadataStore = ProjectLibraryMetadataStore.shared
    var metadataByProjectID: [UUID: ProjectLibraryMetadata] { metadataStore.metadata }

    private var sharingShowcase: [HostedSharingShowcaseItem] {
        Array(vm.recentProjects.lazy.compactMap { entry -> HostedSharingShowcaseItem? in
            guard let metadata = metadataByProjectID[entry.id], let image = metadata.thumbnail else { return nil }
            return .init(id: entry.id, title: ProjectFolderTitle.baseTitle(entry.title),
                         duration: metadata.durationLabel, image: image)
        }.prefix(3))
    }
    @AppStorage("library.display") var display = LibraryDisplay.list
    @State var detailTab = LibraryDetailTab.transcript
    @State var gridAnchor: UUID?
    @State var showsFilters = false
    @State var transcriptSearch = ProjectTranscriptSearch()
    @State var transcriptMatches: [UUID: [ProjectTranscriptMatch]] = [:]
    @State private var filteredMemo = DerivedValueMemo<FilteredProjectsKey, [RecordingProjectHistory.Entry]>()
    @State var isSearchingTranscripts = false
    @State var transcriptByProjectID: [UUID: RecordingTranscript] = [:]
    @State var transcriptUnavailableIDs: Set<UUID> = []
    @State var projectPlayback = EditorPlaybackController()
    @State var projectWaveformLibrary = EditorMediaLibrary()
    @State var playbackProjectID: UUID?
    @State var playbackProjectPath: String?
    @State var playbackWaveformSamples: [Float] = []
    @State var playbackLoadError: String?
    @State var mediaAssets: [EditorAsset] = []
    @State var mediaAssetsProjectID: UUID?
    @State var isLoadingMediaAssets = false
    @State var hoveredBulkProjectID: UUID?
    @Namespace var libraryFocus
    @FocusState var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            commandBar
                .blitzWindowToolbar()
            ZStack {
                VStack(spacing: 0) {
                    projectActionErrorBar
                    trashStatusBar
                    folderStatusBar
                    ProjectLibraryLocationsBar(vm: vm)
                    HStack(spacing: 0) {
                        projectSidebar
                            .shadow(color: BlitzUI.elevationShadow, radius: 8, x: 2)
                            .zIndex(1)
                        projectDetail
                    }
                }
                .projectLibraryVideoDrop(vm)
                .opacity(workPolicy.loadsLocalProjects ? 1 : 0)
                .disabled(!workPolicy.loadsLocalProjects)
                .allowsHitTesting(workPolicy.loadsLocalProjects)
                .accessibilityHidden(!workPolicy.loadsLocalProjects)

                if vm.projectLibraryNavigation.section == .shared {
                    HostedVideoLibraryView(controller: sharing, showRecordings: {
                        vm.projectLibraryNavigation.section = .recordings
                    }, thumbnail: { video in
                        guard let path = sharing.projectPath(for: video),
                              let project = vm.recentProjects.first(where: { $0.projectPath == path }) else { return nil }
                        return metadataByProjectID[project.id]?.thumbnail
                    }, showcase: sharingShowcase)
                }
            }
        }
        .background(BlitzUI.projectLibraryBackground)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .task {
            vm.refreshProjectsInBackground()
            selectFirstProjectIfNeeded()
            await sharing.refresh()
        }
        .task(id: metadataTaskID) {
            await loadMetadata()
        }
        .task(id: transcriptSearchTaskID) {
            await searchTranscripts()
        }
        .task(id: transcriptTaskID) {
            await loadSelectedTranscript()
        }
        .task(id: playbackTaskID) {
            await loadSelectedPlayback()
        }
        .task(id: waveformTaskID) {
            await loadSelectedWaveform()
        }
        .task(id: mediaTaskID) {
            await loadSelectedMediaAssets()
        }
        .onReceive(NotificationCenter.default.publisher(for: TranscriptSpeakerUndo.didChange)) { _ in
            Task { await loadSelectedTranscript() }
        }
        .onChange(of: vm.projectLibraryNavigation.searchText) {
            if !vm.projectLibraryNavigation.searchText.isEmpty { detailTab = .transcript }
        }
        .onChange(of: filteredProjects.map(\.id)) {
            if !vm.projectTrash.isWorking { selectFirstProjectIfNeeded() }
        }
        .onChange(of: vm.projectLibraryNavigation.section) {
            if vm.projectLibraryNavigation.section == .shared {
                isSearchFocused = false
                showsFilters = false
                projectPlayback.teardown()
            }
        }
        .onDisappear {
            projectPlayback.teardown()
        }
        .alert(deletionAlertTitle, isPresented: deletionConfirmationBinding, presenting: projectsPendingDeletion) { projects in
            Button("Cancel", role: .cancel) {
                projectsPendingDeletion = []
            }
            Button("Move to Trash", role: .destructive) {
                projectsPendingDeletion = []
                projectPlayback.pauseForEditing()
                Task { await vm.deleteProjects(projects) }
            }
        } message: { projects in
            Text(deletionAlertMessage(projects))
        }
        .sheet(isPresented: renameConfirmationBinding) {
            if let project = projectPendingRename {
                ProjectRecordingRenameEditor(.init(
                    project: project, index: vm.folderIndex, library: vm.recentProjects,
                    onSave: { title in
                        vm.moveProjects(.init(titles: [project.id: title], message: "Renamed recording", folderRename: nil))
                        projectPendingRename = nil
                    },
                    onCancel: { projectPendingRename = nil }
                ))
            }
        }
    }

    private var commandBarTitle: String {
        if vm.projectLibraryNavigation.section == .shared { return ProjectLibraryNavigationState.Section.shared.rawValue }
        return vm.projectLibraryNavigation.folderScope?.title ?? "Library"
    }

    private var commandBar: some View {
        BlitzAdaptiveRow() {
            Text(commandBarTitle)
                .font(BlitzType.section)
                .foregroundStyle(BlitzUI.primaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(commandBarTitle)

            HStack(spacing: 12) {
                if workPolicy.loadsLocalProjects && vm.projectLibraryNavigation.folderScope == nil {
                    BlitzSegmentedPicker(configuration: .init(
                        title: "Library view", options: LibraryDisplay.allCases,
                        selection: $display, label: { $0.rawValue },
                        symbolName: { $0 == .list ? "list.bullet" : "square.grid.2x2" }
                    ))
                    .controlSize(.small)
                    .fixedSize()
                }
                Button("Import video…", systemImage: BlitzSymbols.saveToMac, action: vm.chooseVideoToImport)
                    .blitzButton(.secondary)
                    .disabled(!vm.canImportVideos)
                    .keyboardShortcut("i", modifiers: .command)
                    .help("Create editable projects from MP4, MOV, or M4V videos, or drag them here from Finder (⌘I)")
            }
        }
    }

    @ViewBuilder
    private var projectActionErrorBar: some View {
        if let error = vm.projectLibraryError {
            BlitzAdaptiveRow() {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
                Button("Dismiss") {
                    vm.projectLibraryError = nil
                }
                .blitzButton(.secondary)
            }
            .blitzWorkspaceToolbar()
        }
    }

    @ViewBuilder
    private var trashStatusBar: some View {
        if vm.projectTrash.status != nil || vm.projectTrash.canRestore {
            HStack(spacing: 12) {
                if vm.projectTrash.isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    BlitzSymbol(configuration: .init(name: BlitzSymbols.delete, size: 16))
                }
                Text(vm.projectTrash.status ?? "Projects in Trash")
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer(minLength: 8)
                if vm.projectTrash.restorableCount > 0 {
                    Button(vm.projectTrash.restorableCount == 1 ? "Restore project" : "Restore \(vm.projectTrash.restorableCount) projects") {
                        Task { await vm.restoreTrashedProjects() }
                    }
                    .blitzButton(.secondary)
                    .disabled(!vm.projectTrash.canRestore)
                }
                if !vm.projectTrash.isWorking && !vm.projectTrash.canRestore {
                    BlitzToolbarButton(configuration: .init(
                        title: "Dismiss", symbolName: "xmark", showsTitle: false,
                        action: vm.projectTrash.dismissStatus
                    ))
                }
            }
            .blitzWorkspaceToolbar()
        }
    }

    @ViewBuilder
    private var folderStatusBar: some View {
        if let status = vm.libraryActions.folderExportStatus {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(status)
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .blitzWorkspaceToolbar()
        } else if let undo = vm.libraryActions.folderMoveUndo {
            HStack(spacing: 12) {
                BlitzSymbol(configuration: .init(name: BlitzSymbols.folder, size: 16))
                Text(undo.message)
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Undo") { vm.undoFolderMove() }
                    .blitzButton(.secondary)
                BlitzToolbarButton(configuration: .init(
                    title: "Dismiss", symbolName: "xmark", showsTitle: false,
                    action: { vm.libraryActions.folderMoveUndo = nil }
                ))
            }
            .blitzWorkspaceToolbar()
        }
    }

    func displayTitle(
        _ project: RecordingProjectHistory.Entry
    ) -> String {
        project.displayTitle
    }

    private func selectFirstProjectIfNeeded() {
        vm.projectLibraryNavigation.reconcileSelection(availableProjectIDs: filteredProjects.map(\.id))
    }

    struct FilteredProjectsKey: Equatable {
        let entriesRevision: Int
        let pinsRevision: Int
        let metadataRevision: Int
        let query: String
        let scope: ProjectFolderScope?
        let filters: ProjectLibraryFilters
        let stage: LibraryStage
        let sharedIDs: Set<UUID>
        let transcriptMatchIDs: Set<UUID>
        let transcriptReadyIDs: Set<UUID>
        let day: Date
    }

    /// Read many times per update; worked out again only when the list, a filter or the loaded details change.
    var filteredProjects: [RecordingProjectHistory.Entry] {
        let projects = vm.recentProjects
        let navigation = vm.projectLibraryNavigation
        let filters = navigation.filters
        let scope = navigation.folderScope
        let metadata = metadataByProjectID
        let matches = transcriptMatches
        let index = vm.folderIndex
        let titleMatches = vm.filteredLibraryProjects
        var transcriptReadyIDs = Set<UUID>()
        if filters.transcript != .any {
            for project in projects {
                if case .ready = vm.transcriptionController.status(for: project) { transcriptReadyIDs.insert(project.id) }
            }
        }
        let now = Date()
        let key = FilteredProjectsKey(
            entriesRevision: vm.coordinator.projectLibrary.revision,
            pinsRevision: ProjectFolderStore.shared.revision,
            metadataRevision: metadataStore.revision,
            query: navigation.searchText,
            scope: scope,
            filters: filters,
            stage: navigation.stage,
            sharedIDs: navigation.stage == .shared
                ? Set(projects.filter { sharing.sharedURL(forProject: $0.projectPath) != nil }.map(\.id)) : [],
            transcriptMatchIDs: Set(matches.keys),
            transcriptReadyIDs: transcriptReadyIDs,
            day: Calendar.current.startOfDay(for: now)
        )
        return filteredMemo.value(.init(key: key) {
            let titleMatchIDs = Set(titleMatches.map(\.id))
            return filters.apply(.init(
                projects: projects.filter { entry in
                    navigation.stage.matches(.init(project: entry, revision: metadata[entry.id]?.editRevision,
                                                   shared: key.sharedIDs.contains(entry.id)))
                        && (titleMatchIDs.contains(entry.id) || matches[entry.id] != nil)
                        && scope.map { $0.contains(index.resolved(entry)) } != false
                }, metadata: metadata,
                transcriptReadyIDs: transcriptReadyIDs,
                now: now, calendar: .current
            ))
        })
    }

    var selectedProject: RecordingProjectHistory.Entry? {
        guard vm.projectLibraryNavigation.selectedProjectIDs.count == 1,
              let selectedProjectID = vm.projectLibraryNavigation.selectedProjectIDs.first else {
            return nil
        }
        return vm.recentProjects.first { $0.id == selectedProjectID }
    }

    var selectedTranscript: RecordingTranscript? {
        guard let selectedProject else { return nil }
        return transcriptByProjectID[selectedProject.id]
    }

    private var deletionConfirmationBinding: Binding<Bool> {
        Binding(
            get: { !projectsPendingDeletion.isEmpty },
            set: { isPresented in
                if !isPresented {
                    projectsPendingDeletion = []
                }
            }
        )
    }

    private var deletionAlertTitle: String {
        projectsPendingDeletion.count == 1
            ? "Move project to Trash?"
            : "Move \(projectsPendingDeletion.count) projects to Trash?"
    }

    private func deletionAlertMessage(_ projects: [RecordingProjectHistory.Entry]) -> String {
        let names = projects.prefix(3).map { "“\(displayTitle($0))”" }.joined(separator: "\n")
        let remaining = projects.count > 3 ? "\n…and \(projects.count - 3) more" : ""
        return names + remaining + "\n\nSources and saved edits move to Trash. "
            + "Exported videos in the output folder stay in place. You can restore these projects afterward."
    }

    func projects(
        for selection: Set<UUID>
    ) -> [RecordingProjectHistory.Entry] {
        let candidates = selection.count == 1 ? vm.recentProjects : filteredProjects
        return candidates.filter { selection.contains($0.id) }
    }

    func queueDeletion(
        _ projects: [RecordingProjectHistory.Entry]
    ) {
        guard !vm.projectTrash.isWorking, !projects.isEmpty else { return }
        if let reason = vm.projectTrashBlockingReason {
            vm.projectLibraryError = reason
            return
        }
        vm.projectLibraryError = nil
        projectsPendingDeletion = projects
    }

    private var renameConfirmationBinding: Binding<Bool> {
        Binding(
            get: { projectPendingRename != nil },
            set: { isPresented in
                if !isPresented {
                    projectPendingRename = nil
                }
            }
        )
    }

    func beginRename(
        _ project: RecordingProjectHistory.Entry
    ) {
        projectPendingRename = project
    }

}
