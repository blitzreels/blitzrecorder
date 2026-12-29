import AppKit
import SwiftUI

enum LibraryDetailTab: String, CaseIterable {
    case transcript = "Transcript", files = "Files", exports = "Exports", notes = "Notes"
}

extension ProjectLibraryView {
    @ViewBuilder
    var projectDetail: some View {
        if vm.projectLibraryNavigation.selectedProjectIDs.count > 1 {
            bulkSelectionDetail
        } else if let project = selectedProject {
            let request = ProjectActionsRequest(project: project, context: aiContext(for: project))
            VStack(spacing: 0) {
                detailHeader(request)
                    .padding(.horizontal, 32)
                    .padding(.top, 22)
                    .padding(.bottom, 6)
                GeometryReader { proxy in
                    ScrollView {
                        overviewColumn(request, layout: ProjectLibraryOverviewSizing.layout(.init(
                            viewportSize: proxy.size
                        )))
                        .padding(.horizontal, 32)
                        .padding(.vertical, 16)
                    }
                    .id(project.id)
                }
            }
            .background(BlitzUI.projectLibraryBackground)
            .clipped()
        } else {
            detailEmptyState
        }
    }

    private func overviewColumn(
        _ request: ProjectActionsRequest,
        layout: ProjectLibraryOverviewLayout
    ) -> some View {
        let project = request.project
        return VStack(alignment: .leading, spacing: 16) {
            detailPreview(project, overviewLayout: layout)
            BlitzSegmentedPicker(configuration: .init(
                title: "Recording details", options: LibraryDetailTab.allCases,
                selection: $detailTab, label: { $0.rawValue }
            ))
            .frame(maxWidth: 450)
            switch detailTab {
            case .transcript:
                if let matches = transcriptMatches[project.id], !matches.isEmpty {
                    HStack {
                        Text(matches.count == 1 ? "1 matching moment" : "\(matches.count) matching moments")
                            .font(BlitzType.section)
                        Spacer()
                        Button("Show full transcript") { vm.projectLibraryNavigation.searchText = "" }
                            .blitzButton(.quiet)
                            .controlSize(.small)
                    }
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(matches) { match in
                            Button {
                                projectPlayback.playFromOutput(match.time)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "play.fill")
                                    Text(ProjectLibraryMetadata.durationLabel(match.time)).monospacedDigit()
                                    Text(highlightedMatch(match.text))
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .foregroundStyle(BlitzUI.primaryText)
                                    Spacer(minLength: 0)
                                }
                                .font(BlitzType.body)
                                .foregroundStyle(BlitzUI.accent)
                                .contentShape(.rect)
                            }
                            .blitzButton(.quiet)
                            .help("Play from this sentence")
                            .disabled(playbackProjectID != project.id || playbackLoadError != nil)
                        }
                    }
                } else {
                    transcriptHeader(project)
                    transcriptBody(project)
                }
            case .files:
                detailMetadata(project)
                projectMedia(project)
                BlitzInlineActions(entries: projectActions(request)).disabled(vm.projectTrash.isWorking)
                ProjectSyncReportSection(takeDirectory: project.takeDirectory)
            case .exports:
                exportHistory(project)
            case .notes:
                ProjectCallNotesSection(takeDirectory: project.takeDirectory)
            }
        }
        .frame(maxWidth: layout.contentWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func highlightedMatch(_ text: String) -> AttributedString {
        let term = vm.projectLibraryNavigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var line = AttributedString(text)
        if let range = line.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            line[range].foregroundColor = BlitzUI.accent
            line[range].font = BlitzType.strong
        }
        return line
    }

    private func detailPreview(
        _ project: RecordingProjectHistory.Entry,
        overviewLayout: ProjectLibraryOverviewLayout
    ) -> some View {
        let metadata = metadataByProjectID[project.id] ?? .empty
        return HStack(spacing: 0) {
            Spacer(minLength: 0)
            ProjectLibraryPlayerSurface(configuration: .init(
                title: displayTitle(project),
                controller: projectPlayback,
                isCurrentProject: playbackProjectID == project.id,
                fallbackThumbnail: metadata.thumbnail,
                waveformSamples: playbackWaveformSamples,
                loadError: playbackLoadError ?? projectPlayback.loadError,
                maximumSize: overviewLayout.playerMaximumSize
            ))
            Spacer(minLength: 0)
        }
    }

    private func detailHeader(_ request: ProjectActionsRequest) -> some View {
        let project = request.project
        let actions = detailActions(request)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                detailHeading(project)
                    .frame(minWidth: 340, maxWidth: .infinity, alignment: .leading)
                actions
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 18) {
                detailHeading(project)
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .blitzContextMenu(projectMenu(project.id))
    }

    private func detailHeading(_ project: RecordingProjectHistory.Entry) -> some View {
        let status = vm.transcriptionController.status(for: project)
        let recordedAt = project.recordedAt
        let metadata = metadataByProjectID[project.id] ?? .empty
        let presentation = ProjectTitlePresentation(.init(title: displayTitle(project), known: vm.folderIndex.known))
        let facts = [recordedAt.formatted(date: .abbreviated, time: .shortened), metadata.durationLabel, presentation.context]
            .compactMap { $0 }
        return VStack(alignment: .leading, spacing: 8) {
            Text(presentation.title)
                .font(BlitzType.largeTitle)
                .foregroundStyle(BlitzUI.primaryText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture(count: 2) { beginRename(project) }
                .help("\(presentation.title)\nDouble-click to rename")

            HStack(spacing: 6) {
                Text(facts.joined(separator: " · "))
                    .foregroundStyle(BlitzUI.secondaryText)
                    .monospacedDigit()
                    .lineLimit(2)
                    .help("Recorded \(recordedAt.formatted(date: .long, time: .shortened))")
                Text("·").foregroundStyle(BlitzUI.tertiaryText)
                if status.isRunning {
                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                }
                Text(transcriptStatusLabel(status))
                    .foregroundStyle(transcriptStatusColor(status) == BlitzUI.warning ? BlitzUI.warning : BlitzUI.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(BlitzType.body)
            if vm.lastExportedProject?.id == project.id, let warning = vm.lastExportWarning {
                Text(warning)
                    .font(BlitzType.body)
                    .foregroundStyle(BlitzUI.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = sharing.sharedURL(forProject: project.projectPath) {
                HostedVideoLinkActions(url: url).controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailActions(_ request: ProjectActionsRequest) -> some View {
        let edit = editRecordingAction(request.project)
        let copy = ProjectAIPromptButton(context: request.context, emphasis: .secondary)
        let output = outputActions(request.project)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                edit
                output
                copy
            }.fixedSize()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    edit
                    copy
                }
                output
            }
        }
        .disabled(vm.projectTrash.isWorking)
    }

    private func outputActions(_ project: RecordingProjectHistory.Entry) -> some View {
        HStack(spacing: 8) {
            Button("Export", systemImage: BlitzSymbols.export) { vm.exportProject(project) }
                .blitzButton(.secondary)
                .help("Choose settings and save a video to your Mac")
            Button("Share", systemImage: BlitzSymbols.share) { vm.shareProject(project) }
                .blitzButton(.secondary)
                .help("Review sharing options before creating a watch link")
        }
        .disabled(vm.isExporting || !vm.canOpenProjectEditor)
    }

    func aiContext(for project: RecordingProjectHistory.Entry) -> ProjectAIPrompt.Context {
        .init(
            projectId: project.id,
            title: displayTitle(project),
            recordedAt: project.recordedAt,
            previewDurationSeconds: metadataByProjectID[project.id]?.durationSeconds,
            previewQuality: metadataByProjectID[project.id]?.videoQuality?.label,
            sources: metadataByProjectID[project.id]?.sourceRoles.sorted() ?? [],
            projectFolder: project.takeDirectoryPath,
            exportedVideos: ProjectAIPrompt.exportedVideos(.init(
                records: project.exports ?? [], finalVideoPath: project.finalVideoPath))
        )
    }

    private struct ProjectActionsRequest {
        let project: RecordingProjectHistory.Entry
        let context: ProjectAIPrompt.Context
    }

    private func projectActions(_ request: ProjectActionsRequest) -> [BlitzMenuEntry] {
        let project = request.project
        var entries: [BlitzMenuEntry] = [
            .item(.init(title: "Rename", subtitle: "Rename this recording (or double-click the title)",
                        systemImage: BlitzSymbols.rename, action: { beginRename(project) }))
        ]
        if let url = sharing.sharedURL(forProject: project.projectPath) {
            entries.append(.item(.init(title: "Copy link", subtitle: "Copy the watch link", systemImage: BlitzSymbols.copyLink,
                                       action: { BlitzClipboard.copyInBackground(url.absoluteString) })))
        }
        entries += ProjectCopyActions.entries(.init(
            projectFolder: project.takeDirectoryPath, exportedVideos: request.context.exportedVideos))
        entries.append(.item(.init(title: "Delete", subtitle: "Move to Trash (⌫)", systemImage: BlitzSymbols.delete,
                                   isDestructive: true, action: { queueDeletion([project]) })))
        return entries
    }

    private func editRecordingAction(_ project: RecordingProjectHistory.Entry) -> some View {
        EditRecordingButton(configuration: .init(
            title: "Edit recording",
            isLoading: openingProjectID == project.id,
            help: "Open this recording in the editor",
            placement: .page,
            action: {
                openingProjectID = project.id
                Task {
                    await Task.yield()
                    vm.openProject(project)
                    openingProjectID = nil
                }
            }
        ))
        .disabled(!vm.canOpenProjectEditor)
    }

    private func detailMetadata(
        _ project: RecordingProjectHistory.Entry
    ) -> some View {
        let metadata = metadataByProjectID[project.id] ?? .empty
        let facts = [metadata.videoQuality?.label, metadata.sourceSummary, metadata.sizeLabel].compactMap { $0 }
        return Text(facts.joined(separator: " · "))
            .font(BlitzType.body)
            .foregroundStyle(BlitzUI.secondaryText)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .help(metadata.videoQuality?.detail ?? "No readable video metadata")
    }

    private var detailEmptyState: some View {
        let hasFilters = vm.projectLibraryNavigation.filters.activeCount > 0 || vm.projectLibraryNavigation.stage != .all
        let configuration: BlitzEmptyState.Configuration
        if vm.recentProjects.isEmpty {
            configuration = .init(
                symbol: "record.circle", title: "No recordings yet",
                detail: vm.projectTrash.canRestore
                    ? "Restore a recording above or start a new one."
                    : "Your first recording will show up here.",
                action: .init(title: "New Recording", run: vm.startNewRecording))
        } else if filteredProjects.isEmpty {
            configuration = .init(
                symbol: "magnifyingglass", title: "No recordings found",
                detail: "Try a different search or clear the filters.",
                action: hasFilters ? .init(title: "Clear filters", run: {
                    vm.projectLibraryNavigation.stage = .all
                    vm.projectLibraryNavigation.filters = .init(sort: vm.projectLibraryNavigation.filters.sort)
                }) : nil)
        } else {
            configuration = .init(symbol: BlitzSymbols.library, title: "Select a recording",
                                  detail: "Choose one from the list to play it.", action: nil)
        }
        return BlitzEmptyState(configuration: configuration)
            .background(BlitzUI.projectLibraryBackground)
    }

}
