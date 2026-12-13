import AppKit
import SwiftUI

enum SettingsPane: Int, CaseIterable, Identifiable {
    case recording
    case appearance
    case speakers
    case devices
    case permissions
    case accounts
    case agents
    case about
    case files
    case transcription
#if DEBUG
    case uiKit
#endif

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .speakers: return "Speakers"
        case .recording: return "Recording"
        case .files: return "Files & Quality"
        case .transcription: return "Transcription"
        case .appearance: return "Appearance"
        case .devices: return "iPhone Camera"
        case .permissions: return "Permissions"
        case .accounts: return "Accounts"
        case .agents: return "Integrations"
        case .about: return "About"
#if DEBUG
        case .uiKit: return "UI Kit"
#endif
        }
    }

    var subtitle: String {
        switch self {
        case .speakers: return "Saved voices and samples"
        case .recording: return "Profiles, countdown and controls"
        case .files: return "Storage, folders and encoding"
        case .transcription: return "Speech models and live notes"
        case .appearance: return "Light, dark and accent"
        case .devices: return "iPhone camera and pairing"
        case .permissions: return "macOS capture permissions"
        case .accounts: return "BlitzRecorder and BlitzReels"
        case .agents: return "Connect AI agents over MCP"
        case .about: return "Version, help, and source code"
#if DEBUG
        case .uiKit: return "Dev builds only"
#endif
        }
    }

    var systemImage: String {
        switch self {
        case .speakers: return "person.wave.2"
        case .recording: return "record.circle"
        case .files: return "internaldrive"
        case .transcription: return "text.quote"
        case .appearance: return "paintpalette"
        case .devices: return "iphone.gen3"
        case .permissions: return "lock.shield"
        case .accounts: return "person.crop.circle"
        case .agents: return "terminal"
        case .about: return "info.circle"
#if DEBUG
        case .uiKit: return "swatchpalette"
#endif
        }
    }
}

enum RecordingSection: String, CaseIterable {
    case profiles = "Recording profiles"
    case before = "Preview & countdown"
    case effects = "Cursor & Chrome blur"
    case during = "Recording controls"
    case after = "After recording"
    case quality = "Video & audio quality"
    case advanced = "Bitrate & audio format"
    case storage = "Storage folders"
    case transcript = "Transcription & notes"

    var pane: SettingsPane {
        switch self {
        case .quality, .advanced, .storage: .files
        case .transcript: .transcription
        default: .recording
        }
    }

    var keywords: String {
        switch self {
        case .profiles: "save setup preset scene"
        case .before: "record BlitzRecorder UI sharing live preview timer delay"
        case .effects: "mouse pointer privacy address bar search tabs browser click animation"
        case .during: "hide show floating discreet shortcut"
        case .after: "stop open editor projects library"
        case .quality: "fps frame rate resolution format mov mp4 4k size"
        case .advanced: "custom automatic mbps source tracks wav aac compression"
        case .storage: "locations library folder change disk exports files destination"
        case .transcript: "transcribe automatically model vocabulary language screen speech titles live notes"
        }
    }
}

struct SettingsResult: Identifiable {
    let pane: SettingsPane
    let section: RecordingSection?
    var title: String { section?.rawValue ?? pane.title }
    var id: String { title }

    static func search(_ query: String) -> [SettingsResult] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let sections = RecordingSection.allCases.map { Self(pane: $0.pane, section: $0) }
        let pages = SettingsPane.allCases.filter { pane in !sections.contains { $0.pane == pane } }
            .map { Self(pane: $0, section: nil) }
        return (sections + pages).filter { result in
            let extra: String
            switch result.pane {
            case .appearance: extra = "theme color tint background mode animate setting previews"
            case .permissions: extra = "microphone mic camera system audio screen recording access privacy"
            case .agents: extra = "claude extension server"
            case .accounts: extra = "sign in login share links"
            case .speakers: extra = "identify detect recognition"
            case .about: extra = "updates release notes github"
            default: extra = ""
            }
            let keywords = [result.title, result.pane.title, result.section?.keywords ?? result.pane.subtitle, extra]
                .joined(separator: " ")
            return terms.allSatisfy { keywords.localizedCaseInsensitiveContains(String($0)) }
        }
    }
}

struct SettingsView: View {
    struct Configuration {
        let viewModel: RecorderViewModel
        let mcpServer: BlitzRecorderMCPServer
    }

    @Bindable private var vm: RecorderViewModel
    @State private var query = ""
    @State private var hoveredResultID: SettingsResult.ID?
    @FocusState private var searching: Bool
    @State private var target: RecordingSection?
    private let mcpServer: BlitzRecorderMCPServer

    init(configuration: Configuration) {
        vm = configuration.viewModel
        mcpServer = configuration.mcpServer
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                if vm.studioMode == .record {
                    Button("Back to recorder", systemImage: "chevron.left", action: vm.dismissSettings)
                        .blitzButton(.secondary)
                        .controlSize(.small)
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back to recorder (⌘[)")
                    Rectangle().fill(BlitzUI.separator).frame(width: 1, height: 16)
                }
                Text("Settings")
                    .font(BlitzType.section)

                Spacer()
            }
            .blitzWindowToolbar()

            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(BlitzUI.separator).frame(width: 1)
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(BlitzUI.projectLibraryBackground)
        .tint(BlitzUI.accent)
        .onAppear { NowPlayingController.shared.perform(.pause) }
    }

    private var sidebar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(BlitzUI.secondaryText)
                TextField("Search settings", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit {
                        if let first = SettingsResult.search(query).first { select(first) }
                    }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(BlitzPressButtonStyle())
                        .accessibilityLabel("Clear search")
                }
            }
            .font(BlitzType.body)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .blitzFieldChrome(isFocused: searching)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        group(.init(title: "General", panes: [.appearance, .permissions, .about]))
                        group(.init(title: "Capture & files", panes: [.recording, .files, .transcription, .speakers]))
                        group(.init(title: "Connections", panes: [.devices, .accounts, .agents]))
#if DEBUG
                        group(.init(title: "Developer", panes: [.uiKit]))
#endif
                    } else {
                        let results = SettingsResult.search(query)
                        VStack(alignment: .leading, spacing: 3) {
                            if results.isEmpty {
                                Text("No matching settings")
                                    .font(BlitzType.body)
                                    .foregroundStyle(BlitzUI.secondaryText)
                                    .padding(8)
                            }
                            ForEach(results) { result in row(result) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 226)
        .background(BlitzMaterialBackground(kind: .content))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
        .onChange(of: query) { hoveredResultID = nil }
    }

    private struct PaneGroup {
        let title: String
        let panes: [SettingsPane]
    }

    private func group(_ group: PaneGroup) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            BlitzUI.sectionLabel(group.title).padding(.leading, 8).padding(.bottom, 3)
            ForEach(group.panes) { pane in row(.init(pane: pane, section: nil)) }
        }
    }

    private func select(_ result: SettingsResult) {
        target = result.section
        vm.selectedSettingsPane = result.pane
        query = ""
        searching = false
    }

    private func row(_ result: SettingsResult) -> some View {
        let selected = vm.selectedSettingsPane == result.pane && (result.section == nil || result.section == target)
        return Button { select(result) } label: {
            HStack(spacing: 10) {
                Image(systemName: result.pane.systemImage)
                    .symbolVariant(selected ? .fill : .none)
                    .font(BlitzType.glyph(14))
                    .foregroundStyle(selected ? BlitzUI.accent : BlitzUI.secondaryText)
                    .frame(width: 20)
                Text(result.title)
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 34)
            .contentShape(.rect)
        }
        .buttonStyle(BlitzSelectionButtonStyle(isSelected: selected, variant: .sidebar(isHovered: hoveredResultID == result.id)))
        .onHover { inside in
            if inside {
                hoveredResultID = result.id
            } else if hoveredResultID == result.id {
                hoveredResultID = nil
            }
        }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(result.pane.subtitle)
    }

    @ViewBuilder
    private var detail: some View {
        switch vm.selectedSettingsPane {
        case .recording, .files, .transcription:
            RecordingSettingsPage(vm: vm, pane: vm.selectedSettingsPane, target: $target)
                .id(vm.selectedSettingsPane)
        case .appearance:
            AppearanceSettingsPage()
        case .speakers:
            SpeakersSettingsPage(projects: vm.recentProjects, openRecording: { project in
                vm.projectLibraryNavigation.section = .recordings
                vm.projectLibraryNavigation.searchText = ""
                vm.projectLibraryNavigation.stage = .all
                vm.projectLibraryNavigation.filters = ProjectLibraryFilters()
                vm.projectLibraryNavigation.selectedProjectIDs = [project.id]
                vm.showProjects()
            })
        case .devices:
            RemoteCameraPage(vm: vm)
        case .permissions:
            PermissionsPage(vm: vm)
        case .accounts:
            AccountsSettingsPage(vm: vm)
        case .agents:
            AgentsSettingsPage(mcpServer: mcpServer)
        case .about:
            AboutSettingsPage()
#if DEBUG
        case .uiKit:
            BlitzUIKitView()
#endif
        }
    }

}
