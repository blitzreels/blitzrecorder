import AppKit
import SwiftUI

struct BlitzReelsDeliveryPlan {
    let tracks: [BlitzReelsOriginalTrackFile]
    let files: [URL]
    let current: URL?
    let protected: Bool
    let layout: SceneLayout
    let sourceSummary: String

    struct Request {
        let project: RecordingProject
        let settings: RecordingSettings
    }

    init(_ request: Request) {
        let project = request.project
        let settings = request.settings
        let store = TakeFileStore()
        let resolved = store.recordingSettings(from: project, baseSettings: settings, outputFormat: .mp4)
        let scenes = store.sceneEvents(from: project)
        layout = scenes.first?.scene.sceneLayout ?? resolved.sceneLayout
        tracks = BlitzReelsProjectPackageBuilder.originalSourceFiles(
            for: project, settings: resolved, sceneEvents: scenes)
        protected = project.edits.chromePrivacy?.options.enabled == true || !project.edits.privacyMasks.isEmpty
        let available = BlitzReelsExportFiles.files(project)
        let latest = ProjectLibraryPreviewMedia.editedVideoURL(for: project)
        let matching = latest.flatMap { available.contains($0) ? $0 : nil }
        let safe = !protected || project.exports.contains { record in
            record.path == matching?.path && record.editRevision == project.editRevision
        }
        current = safe ? matching : nil
        files = protected ? [] : available.filter { $0 != matching }
        sourceSummary = Self.summary(tracks)
    }

    var hasLayers: Bool { tracks.contains(where: \.isVideo) }

    func resolve(_ preferred: BlitzReelsDeliveryMode) -> BlitzReelsDeliveryMode {
        hasLayers ? preferred : .video
    }

    private static func summary(_ tracks: [BlitzReelsOriginalTrackFile]) -> String {
        let bytes = tracks.compactMap { try? $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        let count = tracks.count == 1 ? "1 source file" : "\(tracks.count) source files"
        guard bytes.count == tracks.count else { return count }
        return count + " · " + ByteCountFormatter.string(fromByteCount: Int64(bytes.reduce(0, +)), countStyle: .file)
    }
}

struct BlitzReelsHandoffPanel: View {
    let project: RecordingProject
    let settings: RecordingSettings
    let offer: BlitzReelsPitch.Offer
    let export: Export
    @Bindable var handoff = BlitzReelsHandoffController.shared
    @State private var mode = BlitzReelsDeliveryMode.video
    @State private var look = BlitzReelsHandoffStyleChoice.asEdited
    @State private var previous: URL?
    @State private var receipts = BlitzReelsReceipts()
    @State private var choosingAgain = false
    @State private var cachedPlan: BlitzReelsDeliveryPlan?
    @State private var requestedFile: URL?
    @State private var restoringAccount = false
    private var loaded: Bool { cachedPlan != nil }
    @Environment(\.dismiss) private var dismiss

    struct Export {
        let busy: Bool
        let estimate: String
        let start: () -> Void
    }

    private var plan: BlitzReelsDeliveryPlan { cachedPlan ?? .init(.init(project: project, settings: settings)) }
    private var selection: URL? { mode == .video ? previous ?? plan.current : nil }
    private var account: BlitzReelsAccount? { handoff.connection.account }
    private var workspace: String { handoff.connection.selectedWorkspace?.name ?? "BlitzReels" }
    private var transfer: BlitzReelsHandoffController.Transfer? {
        guard let item = handoff.transfer, item.projectID == project.id,
              item.destination == handoff.connection.receiptDestination else { return nil }
        return item
    }

    private var receipt: BlitzReelsHandoffRecord? {
        guard let destination = handoff.connection.receiptDestination else { return nil }
        if mode == .project {
            return receipts.completedProject(.init(destination: destination, revision: project.editRevision, lookID: look.autoLookID))
        }
        guard let selection else { return nil }
        return receipts.latest(.init(destination: destination, match: .completedExport(selection)))
    }

    private var completion: URL? {
        guard !choosingAgain, !handoff.isWorking, !failed else { return nil }
        if let item = transfer, item.mode == mode, item.revision == project.editRevision,
           mode == .project ? item.look == look : handoff.selectedExportURL == selection,
           let url = handoff.createURL { return url }
        if let url = receipt?.projectURL { return URL(string: url) }
        guard let record = receipt, let id = record.assetID else { return nil }
        return handoff.connection.client.createURL(.init(assetID: id, organizationID: record.organizationID))
    }

    private var failed: Bool { transfer?.revision == project.editRevision && handoff.phase == .failed }
    private var accessURL: URL? {
        handoff.setupURL ?? (transfer == nil ? nil : handoff.upgradeURL)
    }
    private var ready: Bool { handoff.connection.selectedWorkspace != nil }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if handoff.isWorking, let item = handoff.transfer {
                        if item.projectID == project.id {
                            header
                        } else {
                            Text(item.title).font(BlitzType.section).lineLimit(1)
                        }
                        BlitzReelsActivityView(activity: handoff.transferStatus(item))
                        Label("You can keep editing. Leave BlitzRecorder open.", systemImage: "info.circle")
                            .font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                    } else if handoff.isWorking || restoringAccount {
                        let title = restoringAccount ? "Loading workspaces" :
                            handoff.phase == .disconnecting ? "Disconnecting" : "Connecting to BlitzReels"
                        BlitzReelsActivityView(activity: .init(title: title,
                            detail: restoringAccount ? "Checking your BlitzReels account…" : handoff.status,
                            fraction: nil, steps: nil))
                    } else if let account {
                        header
                        destination(account)
                        if let url = completion {
                            BlitzReelsNotice(success: true, title: "Ready in \(workspace)",
                                detail: mode == .project ? "Your editable project is in BlitzReels." : "Your video is in BlitzReels.")
                            HStack {
                                Button("Change options") { choosingAgain = true }
                                    .blitzButton(.quiet).controlSize(.small)
                                Spacer()
                                if mode == .project, let context = aiEditContext(url) {
                                    ProjectAIMenu(context: context, includeCopyPaths: false)
                                }
                            }
                        } else if ready && loaded {
                            options
                        } else if account.workspaces.isEmpty {
                            Text("Create or join a workspace in BlitzReels, then return here.").font(BlitzType.body)
                        }
                    } else {
                        BlitzReelsLockup(configuration: .init(scale: .inspector, title: offer.headline, detail: BlitzReelsPitch.summary))
                        BlitzReelsOutcomeList(outcomes: offer.outcomes)
                        if !handoff.connection.hasCredential {
                            Text(BlitzReelsPitch.trialTerms).font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                        }
                    }
                    if !restoringAccount && (failed || handoff.phase == .connectionFailed) {
                        BlitzReelsNotice(success: false, title: failed ? "Upload stopped" : "Check your connection",
                                         detail: handoff.status)
                    } else if handoff.phase == .cancelled {
                        Text(handoff.status).font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.bottom, 14)
            }
            Divider()
            footer.padding(.horizontal, 22).padding(.vertical, 16)
        }
        .task(id: project.id) {
            requestedFile = handoff.consumeRequestedExport(project.id)
            restore()
            restoringAccount = account == nil && !handoff.isWorking && handoff.connection.hasCredential
            await handoff.restoreConnection()
            restoringAccount = false
        }
        .onChange(of: handoff.connection.receiptDestination) { _, _ in restore() }
        .onChange(of: handoff.phase) { _, phase in
            if phase == .sent || phase == .failed { restore() }
        }
        .onChange(of: project.editRevision) { _, _ in
            requestedFile = nil
            restore()
        }
        .onChange(of: project.exports) { _, _ in restore() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if accessURL != nil || account?.workspaces.isEmpty == true {
                Task { await handoff.restoreConnection() }
            }
        }
    }

    private func restore() {
        let plan = BlitzReelsDeliveryPlan(.init(project: project, settings: settings))
        cachedPlan = plan
        receipts = (try? BlitzReelsReceipts.Store(takeDirectoryPath: project.takeDirectoryPath).read()) ?? .init()
        let explicit = requestedFile.flatMap { plan.current == $0 || plan.files.contains($0) ? $0 : nil }
        let active = transfer.flatMap { $0.revision == project.editRevision ? $0 : nil }
        let requested = explicit ?? (active?.mode == .video ? handoff.selectedExportURL : nil)
        previous = requested.flatMap { plan.files.contains($0) ? $0 : nil }
        let preferred = active?.mode ?? handoff.preferences?.mode ?? .project
        mode = explicit == nil ? plan.resolve(preferred) : .video
        look = active.flatMap { $0.mode == .project ? $0.look : nil } ?? handoff.preferences?.look ?? .asEdited
        choosingAgain = false
    }

    private var header: some View {
        BlitzReelsMediaHeader(title: project.displayTitle, projectID: project.id, file: selection,
            poster: plan.tracks.first(where: \.isVideo)?.url, protected: plan.protected, summary: mode == .project ? plan.sourceSummary : "Current edit · \(export.estimate)")
    }

    private func destination(_ account: BlitzReelsAccount) -> some View {
        HStack(spacing: 8) {
            Text("Workspace").font(BlitzType.label).foregroundStyle(BlitzUI.secondaryText)
            Spacer()
            if account.workspaces.count > 1 {
                BlitzDropdown(configuration: .init(title: "Workspace", selection: Binding(
                    get: { handoff.connection.selectedWorkspaceID ?? "" }, set: handoff.selectWorkspace),
                    options: account.workspaces.map { .init(value: $0.id, title: $0.name, detail: $0.role) }, width: .content))
            } else {
                Text(account.workspaces.first?.name ?? "No workspace").font(BlitzType.label).lineLimit(1)
            }
            BlitzGlassMenu(trigger: .field, entries: connectionActions, menuWidth: 240) {
                Image(systemName: "person.crop.circle").frame(width: 24, height: 24)
            }
            .accessibilityLabel("BlitzReels account")
            .help(account.user.email)
        }
        .disabled(handoff.isWorking)
    }

    private var options: some View {
        let plan = self.plan
        return VStack(alignment: .leading, spacing: 12) {
            BlitzSegmentedPicker(configuration: .init(title: "Send as", options: BlitzReelsDeliveryMode.allCases,
                selection: Binding(get: { mode }, set: { choice in
                    mode = plan.resolve(choice)
                    handoff.preferences?.mode = mode
                    previous = nil
                    changeOptions()
                }), label: \.title, symbolName: \.symbol, isOptionEnabled: { $0 == .video || plan.hasLayers }))
                .controlSize(.large)
            if mode == .project {
                BlitzReelsLookPicker(look: Binding(get: { look }, set: {
                    look = $0
                    handoff.preferences?.look = $0
                    changeOptions()
                }), tracks: plan.tracks, layout: plan.layout, portrait: project.settings.layout == CaptureLayout.vertical.rawValue)
                note(.init(text: "Uploads original files, including parts you cut out.", symbol: "info.circle"))
            } else if plan.protected {
                note(.init(text: "Privacy blur is on. Only the current finished video can be sent. Your originals stay on this Mac.",
                     symbol: "lock.shield"))
            } else {
                if !plan.files.isEmpty {
                    versionPicker(plan)
                }
                if previous != nil {
                    note(.init(text: "This is an earlier export. Later edits won’t be included.", symbol: "clock.arrow.circlepath"))
                } else if plan.current == nil {
                    note(.init(text: export.busy ? "Wait for the other export to finish." :
                        "BlitzRecorder will export your current edit and send one MP4.", symbol: "film"))
                } else {
                    note(.init(text: "Sends the finished video as shown. Screen and camera are combined.", symbol: "film"))
                }
                if !plan.hasLayers {
                    note(.init(text: "Separate source tracks aren’t available for this recording.", symbol: "info.circle"))
                }
            }
        }
    }

    private struct Note {
        let text: String
        let symbol: String
    }

    private func note(_ item: Note) -> some View {
        Label(item.text, systemImage: item.symbol).font(BlitzType.caption)
            .foregroundStyle(BlitzUI.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    private func versionPicker(_ plan: BlitzReelsDeliveryPlan) -> some View {
        HStack {
            Text("Video version").font(BlitzType.label).foregroundStyle(BlitzUI.secondaryText)
            Spacer()
            BlitzDropdown<URL?>(configuration: .init(title: "Video version",
                selection: Binding(get: { previous }, set: { previous = $0; changeOptions() }),
                options: [.init(value: nil, title: "Current edit", detail: plan.current?.lastPathComponent)] +
                    plan.files.map { url in
                        .init(value: url, title: url.lastPathComponent,
                              detail: project.exports.first { $0.path == url.path }?.createdAt.formatted())
                    }, width: .content))
        }
    }

    private func changeOptions() {
        requestedFile = nil
        choosingAgain = false
        if transfer != nil { handoff.dismissTransfer() }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if restoringAccount {
                Button("Close") { dismiss() }.blitzButton(.secondary)
            } else if handoff.isWorking {
                if handoff.transfer != nil {
                    Button(handoff.phase == .exporting ? "Stop after export" : "Cancel upload") { handoff.cancel() }
                        .blitzButton(.quiet)
                    primary(.init(title: "Keep editing", symbol: "arrow.down.right.and.arrow.up.left", action: { dismiss() }))
                } else {
                    Button("Cancel") { handoff.cancel() }.blitzButton(.secondary)
                }
            } else if let accessURL {
                primary(.init(title: handoff.setupURL != nil ? "Finish account setup" : "View plans",
                        symbol: BlitzReelsPitch.openSymbol, action: { NSWorkspace.shared.open(accessURL) }))
            } else if account == nil {
                primary(.init(title: handoff.connection.hasCredential ? "Reconnect to BlitzReels" : "Connect BlitzReels",
                        symbol: BlitzReelsPitch.openSymbol, action: handoff.connect))
            } else if !ready {
                primary(.init(title: "Open BlitzReels", symbol: BlitzReelsPitch.openSymbol,
                        action: { NSWorkspace.shared.open(BlitzReelsPitch.dashboardURL) }))
            } else if let url = completion {
                primary(.init(title: "Open in BlitzReels", symbol: BlitzReelsPitch.openSymbol, action: { NSWorkspace.shared.open(url) }))
            } else {
                let render = mode == .video && selection == nil
                let videoTitle = render ? "Export and send video" : previous == nil ? "Send video" : "Send previous export"
                let title = mode == .project ? "Send editable project" : videoTitle
                primary(.init(title: failed ? "Retry · \(title)" : title, symbol: BlitzReelsPitch.sendSymbol, action: send))
                    .disabled(!loaded || (render && export.busy) || (mode == .project && !plan.hasLayers))
            }
        }
    }

    private struct PrimaryAction {
        let title: String
        let symbol: String
        let action: () -> Void
    }

    private func primary(_ item: PrimaryAction) -> some View {
        Button(action: item.action) {
            Label(item.title, systemImage: item.symbol).frame(maxWidth: .infinity)
        }.blitzButton(.accent).controlSize(.large)
    }

    private func send() {
        requestedFile = nil
        choosingAgain = false
        let live = BlitzReelsDeliveryPlan(.init(project: project, settings: settings))
        guard live.current == plan.current, live.files == plan.files, live.tracks == plan.tracks,
              live.protected == plan.protected else { restore(); return }
        if mode == .project {
            guard plan.hasLayers else { return }
            handoff.sendOriginalLayers(.init(project: project, settings: settings,
                framingPreset: look.framingPreset, autoLookID: look.autoLookID))
        } else if let selection {
            guard selection == plan.current || plan.files.contains(selection) else { restore(); return }
            handoff.send(.init(fileURL: selection, project: project, settings: settings))
        } else {
            export.start()
        }
    }

    private var connectionActions: [BlitzMenuEntry] {
        [
            .item(.init(title: "Manage connection", subtitle: "Open your BlitzReels settings in the browser",
                        systemImage: BlitzReelsPitch.openSymbol) {
                NSWorkspace.shared.open(BlitzReelsPitch.connectionSettingsURL)
            }),
            .item(.init(title: "Disconnect", subtitle: "Stop sending videos to BlitzReels from this Mac",
                        systemImage: "xmark.circle", isEnabled: !handoff.isWorking) {
                handoff.disconnect()
            })
        ]
    }

    private func aiEditContext(_ url: URL) -> ProjectAIPrompt.Context? {
        let exportedVideos = ProjectAIPrompt.exportedVideos(.init(
            records: project.exports, finalVideoPath: project.finalVideoPath))
        let reference: ProjectAIPrompt.BlitzReelsReference? = receipt.flatMap { record in
            guard let id = record.projectID, let projectURL = record.projectURL else { return nil }
            return .init(projectId: id, projectUrl: projectURL, lookId: record.lookID)
        } ?? (url.pathComponents.last.map { id in
            .init(projectId: id, projectUrl: url.absoluteString, lookId: look.autoLookID)
        })
        return .init(
            projectId: project.id,
            title: project.displayTitle,
            recordedAt: project.createdAt,
            previewDurationSeconds: nil,
            previewQuality: nil,
            sources: project.sources.filter(\.exists).map(\.role).sorted(),
            projectFolder: project.takeDirectoryPath,
            exportedVideos: exportedVideos,
            blitzReels: reference
        )
    }
}

enum BlitzReelsHandoffStyleChoice: String, CaseIterable, Equatable, Identifiable {
    case asEdited
    case houseStyle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .asEdited: "As edited"
        case .houseStyle: "House Style"
        }
    }

    var subtitle: String {
        switch self {
        case .asEdited: "Keep the framing you chose in BlitzRecorder."
        case .houseStyle: "Highlight spoken words in serif captions and add a camera card in portrait."
        }
    }

    var framingPreset: BlitzReelsHandoffFramingPreset {
        switch self {
        case .asEdited: .asEdited
        case .houseStyle: .houseAvatarCard
        }
    }

    var autoLookID: String? {
        switch self {
        case .asEdited: nil
        case .houseStyle: "house"
        }
    }
}

private struct BlitzReelsNotice: View {
    let success: Bool
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(BlitzType.symbol(13))
                    .foregroundStyle(success ? BlitzUI.accent : BlitzUI.warning)
                Text(title).font(BlitzType.section).foregroundStyle(BlitzUI.primaryText)
            }
            Text(detail)
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BlitzReelsMediaHeader: View {
    let title: String
    let projectID: UUID
    let file: URL?
    let poster: URL?
    let protected: Bool
    let summary: String
    @State private var metadata = RecordingFileMetadata.empty

    var body: some View {
        let library = ProjectLibraryMetadataStore.shared.metadata[projectID]
        let fallback = library?.thumbnail == nil && !protected ? poster : nil
        let image = file != nil ? metadata.thumbnail : library?.thumbnail ?? metadata.thumbnail
        HStack(spacing: 12) {
            ZStack {
                BlitzUI.insetWell
                if !protected, let image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: protected ? "lock.shield.fill" : "film")
                        .font(BlitzType.glyph(20)).foregroundStyle(BlitzUI.secondaryText)
                }
            }
            .frame(width: 100, height: 56)
            .clipShape(.rect(cornerRadius: BlitzUI.controlRadius))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(BlitzType.section).foregroundStyle(BlitzUI.primaryText).lineLimit(1)
                if let file {
                    Text(file.lastPathComponent).font(BlitzType.caption).lineLimit(1).truncationMode(.middle)
                    Text([metadata.durationLabel, metadata.sizeLabel, file.pathExtension.uppercased()]
                        .compactMap { $0 }.joined(separator: " · ")).font(BlitzType.caption.monospacedDigit())
                } else {
                    Text([library?.durationLabel, summary].compactMap { $0 }.joined(separator: " · "))
                        .font(BlitzType.caption.monospacedDigit())
                }
            }
            .foregroundStyle(BlitzUI.secondaryText)
        }
        .task(id: file ?? fallback) {
            metadata = .empty
            guard let url = file ?? fallback, !protected else { return }
            let value = await RecordingFileMetadata.load(for: url)
            if !Task.isCancelled { metadata = value }
        }
        .accessibilityElement(children: .combine)
    }
}

struct BlitzReelsLookPicker: View {
    @Binding var look: BlitzReelsHandoffStyleChoice
    let tracks: [BlitzReelsOriginalTrackFile]
    let layout: SceneLayout
    let portrait: Bool
    @State private var screen: NSImage?
    @State private var camera: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Look in BlitzReels").font(BlitzType.captionEmphasis).foregroundStyle(BlitzUI.secondaryText)
            HStack(spacing: 8) {
                ForEach(BlitzReelsHandoffStyleChoice.allCases) { choice in
                    Button { look = choice } label: {
                        HStack(spacing: 6) {
                            preview(choice)
                            Text(choice.title).font(BlitzType.label).lineLimit(1).minimumScaleFactor(0.9)
                            Spacer(minLength: 0)
                            Image(systemName: choice == look ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(choice == look ? BlitzUI.accent : BlitzUI.secondaryText)
                        }
                    }
                    .blitzButton(choice == look ? .emphasized : .secondary)
                    .controlSize(.large)
                    .accessibilityLabel(choice.title)
                    .accessibilityAddTraits(choice == look ? .isSelected : [])
                    .help(choice.subtitle)
                }
            }
            Text(look == .asEdited ? "Keep your framing and edit the tracks separately." :
                portrait && camera != nil ? "Camera card and serif captions with word highlighting." :
                "Serif captions with word highlighting. Camera cards apply to portrait projects.")
                .font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: tracks) {
            screen = nil
            camera = nil
            if let url = tracks.first(where: { $0.role == "screen" })?.url {
                let frame = await RecordingFileMetadata.load(for: url)
                guard !Task.isCancelled else { return }
                screen = frame.thumbnail
            }
            if let url = tracks.first(where: { $0.role == "camera" })?.url {
                let frame = await RecordingFileMetadata.load(for: url)
                guard !Task.isCancelled else { return }
                camera = frame.thumbnail
            }
        }
    }

    private func preview(_ choice: BlitzReelsHandoffStyleChoice) -> some View {
        let house = choice == .houseStyle
        let card = house && portrait && camera != nil && screen != nil
        let width: CGFloat = portrait ? 29 : 64
        let height: CGFloat = portrait ? 51 : 38
        let screenFrame = card ? CGRect(x: 0, y: 0.44, width: 1, height: 0.56) : layout.screenFrame
        let cameraFrame = card ? CGRect(x: 0.083, y: 0.026, width: 0.834, height: 0.396) : layout.cameraFrame
        return ZStack {
            BlitzUI.insetWell
            ForEach(layout.layerOrder, id: \.self) { source in
                let frame = source == .screen ? screenFrame : cameraFrame
                if let image = source == .screen ? screen : camera {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: width * frame.width, height: height * frame.height)
                        .clipShape(.rect(cornerRadius: source == .camera ? 2 : 0))
                        .position(x: width * frame.midX, y: height * (1 - frame.midY))
                }
            }
            if house {
                (Text("Your ").foregroundColor(.white) + Text("story").foregroundColor(.yellow))
                    .font(BlitzType.caption.bold()).fontDesign(.serif).minimumScaleFactor(0.65).lineLimit(1)
                    .padding(.horizontal, 3).background(.black.opacity(0.7), in: .rect(cornerRadius: 2))
                    .frame(width: width, height: height).offset(y: card ? -4 : 0)
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityHidden(true)
    }
}

extension BlitzReelsHandoffController {
    func transferStatus(_ item: Transfer) -> BlitzReelsActivity {
        let steps = BlitzReelsActivity.Steps(phase: phase, includesExport: includesExport, hasUploadedLayers: progress != nil)
        switch phase {
        case .failed:
            return .init(title: "Upload stopped", detail: status, fraction: nil, steps: nil)
        case .sent:
            return .init(title: "Ready in \(item.workspace)", detail: item.title, fraction: nil, steps: nil)
        case .exporting:
            return .init(title: "Exporting video", detail: "Next, upload to \(item.workspace)",
                         fraction: fraction, steps: steps)
        case .uploading:
            let detail: String
            if item.mode == .video, let bytes = uploadByteCount, let fraction {
                detail = HostingUploadBytes(sent: Int64(fraction * Double(bytes)), total: bytes).detail
            } else {
                detail = status
            }
            return .init(title: "Uploading to \(item.workspace)", detail: detail, fraction: fraction, steps: steps)
        case .saving:
            return .init(title: "Saving in \(item.workspace)", detail: status, fraction: nil, steps: steps)
        default:
            return .init(title: "Preparing upload", detail: status,
                         fraction: item.mode == .project ? progress : nil, steps: steps)
        }
    }
}

struct BlitzReelsSidebarTransfer: View {
    let handoff: BlitzReelsHandoffController
    let transfer: BlitzReelsHandoffController.Transfer
    let show: () -> Void

    var body: some View {
        let status = handoff.transferStatus(transfer)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                BlitzReelsBrand().frame(height: 13)
                Spacer(minLength: 4)
                if handoff.isWorking {
                    if let fraction = status.fraction {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(BlitzType.numeric)
                    }
                } else {
                    Button { handoff.dismissTransfer() } label: { Image(systemName: "xmark") }
                        .blitzButton(.quiet).controlSize(.mini).accessibilityLabel("Dismiss upload")
                }
            }
            Text(transfer.title).font(BlitzType.caption).lineLimit(1)
            Text(status.title).font(BlitzType.caption).lineLimit(1)
                .foregroundStyle(handoff.phase == .failed ? BlitzUI.warning : BlitzUI.secondaryText)
            if handoff.isWorking {
                BlitzTransferProgress(fraction: status.fraction, height: 5).padding(.vertical, 3)
            }
            Button {
                if let url = handoff.createURL { NSWorkspace.shared.open(url) } else { show() }
            } label: {
                Text(handoff.createURL == nil ? "View upload" : "Open in BlitzReels").frame(maxWidth: .infinity)
            }.blitzButton(.secondary).controlSize(.small)
        }
        .padding(10)
        .background(BlitzUI.quietFill, in: .rect(cornerRadius: BlitzUI.cardRadius))
        .accessibilityElement(children: .contain)
    }
}
