import SwiftUI

struct WorkspaceNavigation<Content: View>: View {
    @Bindable var vm: RecorderViewModel
    let recorder: RecorderViewModel
    let mcpServer: BlitzRecorderMCPServer
    @ViewBuilder let content: () -> Content
    @AppStorage(StudioPanels.appSidebarHiddenKey) private var isSidebarHidden = false

    var body: some View {
        HStack(spacing: 0) {
            if !isSidebarHidden {
                AppSidebar(vm: vm, recorder: recorder, mcpServer: mcpServer)
                    .zIndex(1)
            }
            content()
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: MainWindowChrome.toolbarLeadingGap) {
                SidebarToggleButton(isHidden: $isSidebarHidden)
                if isSidebarHidden {
                    Button {
                        vm.showSidebarDestination(.settings)
                    } label: {
                        Image(systemName: "gearshape")
                            .font(BlitzType.symbol(14))
                            .frame(width: MainWindowChrome.toolbarIconWidth)
                    }
                    .blitzButton(.quiet)
                    .controlSize(.small)
                    .accessibilityLabel("Settings")
                    .help("Settings (⌘,)")
                }
            }
            .frame(height: MainWindowChrome.toolbarHeight)
            .padding(.leading, MainWindowChrome.trafficLightsWidth + MainWindowChrome.toolbarLeadingGap)
        }
        .background { AppSidebarShortcuts(vm: vm) }
        .environment(\.hasAppSidebar, !isSidebarHidden)
        .environment(\.windowToolbarLeadingInset, toolbarLeadingInset)
        .workspaceWindowSurface(vm: vm)
    }

    private var toolbarLeadingInset: CGFloat {
        let buttonWidth = MainWindowChrome.toolbarIconWidth + 2 * BlitzControlMetrics.horizontalPadding(.small)
        let gap = MainWindowChrome.toolbarLeadingGap
        let first = MainWindowChrome.trafficLightsWidth + buttonWidth + 2 * gap
        return isSidebarHidden ? first + buttonWidth + gap : first - MainWindowChrome.sidebarWidth
    }
}

struct SidebarToggleButton: View {
    @Binding var isHidden: Bool

    var body: some View {
        Button {
            isHidden.toggle()
        } label: {
            Image(systemName: "sidebar.left")
                .font(BlitzType.symbol(14))
                .frame(width: MainWindowChrome.toolbarIconWidth)
        }
        .blitzButton(.secondary)
        .controlSize(.small)
        .accessibilityLabel(isHidden ? "Show sidebar" : "Hide sidebar")
        .help(isHidden ? "Show sidebar (⌃⌘S)" : "Hide sidebar (⌃⌘S)")
    }
}

struct AppSidebar: View {
    @Bindable var vm: RecorderViewModel
    let recorder: RecorderViewModel
    let mcpServer: BlitzRecorderMCPServer

    @EnvironmentObject private var updates: AppUpdateController
    @AppStorage("blitzReels.sidebarCardDismissed") private var promoDismissed = false
    @State private var showUpdate = false
    @State private var showTransfer = false
    @State private var showPromo = false

    var body: some View {
        let selection = vm.sidebarDestination
        let agents = selection == .settings && vm.selectedSettingsPane == .agents
        VStack(spacing: 5) {
            WorkspaceButton(title: studioTitle, symbol: recorder.state == .paused ? "pause.circle" : "video",
                            help: studioHelp, selected: selection == .record,
                            badge: recorder.state == .idle ? nil : .recording, action: vm.startNewRecording)
                .disabled(vm.projectTrash.isWorking)
                .accessibilityLabel("Studio")
                .accessibilityValue(studioHelp)
            WorkspaceButton(title: "Library", symbol: BlitzSymbols.library,
                            help: "All recordings (⌘1) · \(vm.recentProjects.count)", selected: inLibrary, badge: nil) {
                vm.showSidebarDestination(.recordings)
            }
            .disabled(!vm.canShowProjects)
            WorkspaceButton(title: "Editor", symbol: BlitzSymbols.edit, help: editorHelp,
                            selected: selection == .editor, badge: nil) {
                vm.showSidebarDestination(.editor)
            }
            .disabled(!vm.canOpenEditorFromSidebar)
            WorkspaceButton(title: "Shared", symbol: BlitzSymbols.share, help: "Shared videos (⌘2)",
                            selected: selection == .shared, badge: nil) {
                vm.showSidebarDestination(.shared)
            }
            .disabled(!vm.canShowProjects)

            Spacer(minLength: 8)
            activity
            BlitzUI.toolbarDivider.frame(width: 38, height: 1).padding(.vertical, 6)
            WorkspaceAgentsButton(mcpServer: mcpServer, selected: agents) {
                vm.showAgentSettings()
            }
            WorkspaceButton(title: "Settings", symbol: "gearshape", help: "Settings (⌘,)",
                            selected: selection == .settings && !agents, badge: nil) {
                vm.showSidebarDestination(.settings)
            }
        }
        .padding(.top, MainWindowChrome.toolbarHeight + 4)
        .padding(.bottom, 10)
        .frame(width: MainWindowChrome.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(BlitzUI.toolbarBackground)
        .overlay(alignment: .trailing) { BlitzUI.toolbarDivider.frame(width: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App navigation")
    }

    private var inLibrary: Bool {
        switch vm.sidebarDestination {
        case .recordings, .folder: true
        default: false
        }
    }

    private var studioTitle: String {
        switch recorder.state {
        case .idle: "Studio"
        case .recording, .paused: recorder.formattedElapsed
        case .starting: "Starting"
        case .finishing: "Saving"
        }
    }

    private var studioHelp: String {
        switch recorder.state {
        case .idle: vm.newRecordingFolder.map { "Record into \($0.title) (⌘N)" } ?? "Recording studio (⌘N)"
        case .recording: "Recording · \(studioTitle)"
        case .paused: "Paused · \(studioTitle)"
        case .starting, .finishing: studioTitle
        }
    }

    private var editorHelp: String {
        if let title = vm.lastExportedProject?.title {
            return "Resume editing \(ProjectTitlePresentation(.init(title: title, known: vm.folderIndex.known)).title) (⌘3)"
        }
        if let project = vm.sidebarEditorProject { return "Edit \(project.title) (⌘3)" }
        return "Import a video to edit (⌘3)"
    }

    @ViewBuilder private var activity: some View {
        if recorder.state == .idle, updates.updateVersion != nil {
            Button { showUpdate.toggle() } label: {
                Image(systemName: "arrow.down.circle").font(BlitzType.symbol(17))
            }
            .blitzButton(.quiet)
            .controlSize(.regular)
            .help("Software update")
            .accessibilityLabel("Software update")
            .popover(isPresented: $showUpdate, arrowEdge: .trailing) {
                AppUpdateSidebarCard().frame(width: MainWindowChrome.sidebarCardWidth).padding(10)
            }
        }
        if let local = vm.exports.localExport, !vm.showsExportCard {
            LocalExportSidebarItem(export: local, state: vm.exports, restore: vm.restoreLocalExport)
        }
        let handoff = BlitzReelsHandoffController.shared
        if let transfer = handoff.transfer {
            Button { showTransfer.toggle() } label: {
                VStack(spacing: 4) {
                    reelsMark
                    if let progress = handoff.transferStatus(transfer).fraction {
                        BlitzTransferProgress(fraction: progress, height: 4).frame(width: 36)
                    } else if handoff.isWorking {
                        ProgressView().controlSize(.mini)
                    }
                }
            }
            .blitzButton(.quiet)
            .controlSize(.small)
            .help("BlitzReels transfer")
            .accessibilityLabel("BlitzReels transfer")
            .popover(isPresented: $showTransfer, arrowEdge: .trailing) {
                BlitzReelsSidebarTransfer(handoff: handoff, transfer: transfer) {
                    showTransfer = false
                    vm.showBlitzReelsTransfer(transfer.projectID)
                }
                .frame(width: MainWindowChrome.sidebarCardWidth).padding(10)
            }
        } else if !promoDismissed, handoff.connection.account == nil, recorder.state == .idle,
                  vm.exports.localExport == nil {
            Button { showPromo.toggle() } label: {
                VStack(spacing: 4) {
                    reelsMark
                    Text("BlitzReels").font(BlitzType.captionEmphasis)
                }
                .foregroundStyle(BlitzUI.secondaryText)
            }
            .blitzButton(.quiet)
            .controlSize(.mini)
            .accessibilityLabel("BlitzReels")
            .help(BlitzReelsPitch.sidebarHeadline)
            .popover(isPresented: $showPromo, arrowEdge: .trailing) {
                AppSidebarBlitzReelsCard().frame(width: MainWindowChrome.sidebarCardWidth).padding(10)
            }
        }
    }

    @ViewBuilder private var reelsMark: some View {
        if let mark = BlitzReelsPitch.mark {
            mark.resizable().scaledToFit().frame(width: 21, height: 21)
        } else {
            Image(systemName: BlitzReelsPitch.sendSymbol).font(BlitzType.symbol(16))
        }
    }
}

struct AppSidebarShortcuts: View {
    @Bindable var vm: RecorderViewModel
    @State private var studioExitDestination: AppSidebarDestination = .recordings

    var body: some View {
        ZStack {
            if let destination = backDestination {
                shortcut(.init(title: "Back", key: "[", modifiers: .command) {
                    vm.showSidebarDestination(destination)
                })
            }
            shortcut(.init(title: "New Recording", key: "n", modifiers: .command) { vm.startNewRecording() })
            shortcut(.init(title: "Show Recordings", key: "1", modifiers: .command) { vm.showSidebarDestination(.recordings) })
            shortcut(.init(title: "Show Shared", key: "2", modifiers: .command) { vm.showSidebarDestination(.shared) })
            shortcut(.init(title: "Show Editor", key: "3", modifiers: .command) {
                if vm.canOpenEditorFromSidebar { vm.showSidebarDestination(.editor) }
            })
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
        .onChange(of: vm.sidebarDestination) { previous, destination in
            guard destination == .record, previous != .settings else { return }
            studioExitDestination = previous == .editor ? .editor : .recordings
        }
    }

    private var backDestination: AppSidebarDestination? {
        if vm.isStudioOnScreen {
            return studioExitDestination == .editor && vm.canOpenEditorFromSidebar ? .editor : .recordings
        }
        return vm.isEditorVisible ? .recordings : nil
    }

    private struct Shortcut {
        let title: String
        let key: KeyEquivalent
        let modifiers: EventModifiers
        let action: () -> Void
    }

    private func shortcut(_ shortcut: Shortcut) -> some View {
        Button(shortcut.title, action: shortcut.action)
            .keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    }
}
