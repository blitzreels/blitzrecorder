import AppKit
import SwiftUI

struct BlitzReelsHandoffPanel: View {
    let project: RecordingProject
    let settings: RecordingSettings
    let offer: BlitzReelsPitch.Offer
    let openExport: () -> Void
    @Bindable var handoff = BlitzReelsHandoffController.shared
    @State private var selection: URL?
    @State private var receipts: [BlitzReelsHandoffRecord] = []

    /// Where the flow stands. It picks the message and the one primary action in the footer.
    private enum Stage: Equatable {
        case signedOut, reconnect, connecting, disconnecting, noWorkspace, needsExport, ready, sending, sent(URL), failed
    }

    private struct Snapshot {
        let stage: Stage
        let files: [URL]
    }

    private var snapshot: Snapshot {
        let files = BlitzReelsExportFiles.files(project)
        return .init(stage: stage(files), files: files)
    }

    private func stage(_ files: [URL]) -> Stage {
        if handoff.isWorking {
            switch handoff.phase {
            case .connecting: return .connecting
            case .disconnecting: return .disconnecting
            default: return .sending
            }
        }
        guard let account = handoff.connection.account else {
            return handoff.connection.hasCredential ? .reconnect : .signedOut
        }
        if account.workspaces.isEmpty { return .noWorkspace }
        if files.isEmpty { return .needsExport }
        if handoff.projectID == project.id, handoff.selectedExportURL == selection, let url = handoff.createURL {
            return .sent(url)
        }
        if handoff.phase == .failed { return .failed }
        if let receipt = selectionReceipt, let assetID = receipt.assetID,
           receipt.organizationID == handoff.connection.selectedWorkspaceID {
            return .sent(handoff.connection.client.createURL(.init(assetID: assetID, organizationID: receipt.organizationID)))
        }
        return .ready
    }

    private func receipt(for url: URL) -> BlitzReelsHandoffRecord? {
        BlitzReelsExportFiles.sent(.init(fileURL: url, receipts: receipts))
    }

    private var selectionReceipt: BlitzReelsHandoffRecord? { selection.flatMap(receipt(for:)) }

    /// What each export row says about BlitzReels: uploading now, already there, or nothing.
    private func uploadMarks(_ files: [URL]) -> [URL: BlitzReelsUploadMark] {
        var marks: [URL: BlitzReelsUploadMark] = [:]
        for url in files {
            if handoff.isWorking, handoff.projectID == project.id, handoff.selectedExportURL == url,
               [.preparing, .uploading, .saving].contains(handoff.phase) {
                marks[url] = .uploading(handoff.phase == .uploading ? handoff.progress : nil)
            } else if let receipt = receipt(for: url) {
                marks[url] = .uploaded(receipt.sentAt)
            }
        }
        return marks
    }

    private var connectionFailed: Bool { handoff.phase == .connectionFailed || handoff.phase == .failed }

    var body: some View {
        let snapshot = self.snapshot
        BlitzReelsHandoffLayout(configuration: .init(
            offer: offer,
            account: handoff.connection.account,
            selectedWorkspaceID: handoff.connection.selectedWorkspaceID,
            selectWorkspace: handoff.selectWorkspace,
            files: snapshot.files,
            uploadMarks: uploadMarks(snapshot.files),
            selection: selection,
            select: select,
            isWorking: handoff.isWorking,
            status: status(snapshot.stage),
            buttons: buttons(snapshot.stage),
            connectionActions: connectionActions
        ))
        .task(id: "\(project.id)|\(String(describing: handoff.phase))") {
            receipts = BlitzReelsExportFiles.receipts(takeDirectoryPath: project.takeDirectoryPath)
        }
        .task(id: project.id) {
            let files = BlitzReelsExportFiles.files(project)
            let selected = handoff.projectID == project.id ? handoff.selectedExportURL : nil
            selection = selected.flatMap { files.contains($0) ? $0 : nil } ?? files.first
            await handoff.restoreConnection()
        }
        .onChange(of: handoff.selectedExportURL) { _, url in
            if handoff.projectID == project.id, let url, snapshot.files.contains(url) { selection = url }
        }
        .onChange(of: snapshot.files) { _, urls in
            if !urls.contains(where: { $0 == selection }) { selection = urls.first }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard awaitsBrowser else { return }
            Task { await handoff.restoreConnection() }
        }
    }

    /// A workspace, a plan or an account setup is being sorted out in the browser, so the account is read again on return.
    private var awaitsBrowser: Bool {
        guard !handoff.isWorking, let account = handoff.connection.account else { return handoff.setupURL != nil }
        return account.workspaces.isEmpty || handoff.upgradeURL != nil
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

    private func status(_ stage: Stage) -> BlitzReelsStatus {
        let workspace = handoff.connection.selectedWorkspace?.name ?? "BlitzReels"
        if handoff.phase == .connectionFailed, [.noWorkspace, .needsExport, .ready].contains(stage) {
            return .init(tone: .warning, title: "BlitzReels did not answer", detail: handoff.status, meter: .none)
        }
        switch stage {
        case .signedOut:
            return connectionFailed
                ? .init(tone: .warning, title: "Sign-in stopped", detail: handoff.status, meter: .none)
                : .init(tone: .plain, title: nil, detail: BlitzReelsPitch.trialTerms, meter: .none)
        case .reconnect:
            return .init(tone: .warning, title: handoff.setupURL == nil ? "Connect again" : "Finish your account setup",
                         detail: connectionFailed ? handoff.status : "Sign in again to send videos from this Mac.",
                         meter: .none)
        case .connecting:
            return .init(tone: .plain, title: "Waiting for sign-in",
                         detail: "Finish signing in to BlitzReels in your browser.", meter: .indeterminate)
        case .disconnecting:
            return .init(tone: .plain, title: "Disconnecting", detail: "Your exports stay on this Mac.", meter: .indeterminate)
        case .noWorkspace:
            return .init(tone: .plain, title: "No workspace yet",
                         detail: "Create or join a workspace in BlitzReels. It shows up here when you come back.", meter: .none)
        case .needsExport:
            return .init(tone: .plain, title: nil,
                         detail: "BlitzReels takes an exported video. Export once, then send it from here.", meter: .none)
        case .ready:
            return .init(tone: .plain, title: nil,
                         detail: handoff.phase == .cancelled
                            ? handoff.status
                            : "You choose captions and B\u{2011}roll in BlitzReels next.",
                         meter: .none)
        case .sending:
            switch handoff.phase {
            case .uploading:
                let fraction = min(1, max(0, handoff.progress ?? 0))
                let total = handoff.uploadByteCount ?? 0
                return .init(tone: .plain, title: "Uploading to \(workspace)",
                             detail: total > 0
                                ? HostingUploadBytes(sent: Int64(fraction * Double(total)), total: total).detail
                                    + ". Keep BlitzRecorder open."
                                : "Keep BlitzRecorder open.",
                             meter: .fraction(fraction))
            case .saving:
                return .init(tone: .plain, title: "Saving in BlitzReels", detail: "Upload complete. Almost there.",
                             meter: .indeterminate)
            default:
                return .init(tone: .plain, title: "Preparing your video", detail: handoff.status, meter: .indeterminate)
            }
        case .sent:
            let earlier = handoff.createURL == nil ? selectionReceipt?.sentAt : nil
            return .init(tone: .success, title: "In BlitzReels",
                         detail: earlier.map {
                             "Sent \($0.formatted(.relative(presentation: .named))). Choose captions and B\u{2011}roll there, then schedule the post."
                         } ?? (handoff.createURL == nil
                             ? "Already in BlitzReels. Choose captions and B\u{2011}roll there, then schedule the post."
                             : "It opened in your browser. Choose captions and B\u{2011}roll there, then schedule the post."),
                         meter: .none)
        case .failed:
            return .init(tone: .warning, title: "Upload stopped", detail: handoff.status, meter: .none)
        }
    }

    private func buttons(_ stage: Stage) -> [BlitzReelsHandoffButton] {
        var buttons: [BlitzReelsHandoffButton] = []
        if let url = handoff.upgradeURL {
            buttons.append(.init(title: "View BlitzReels plans", symbol: BlitzReelsPitch.openSymbol, emphasis: .accent,
                                 isEnabled: true) { NSWorkspace.shared.open(url) })
        }
        if let url = handoff.setupURL {
            buttons.append(.init(title: "Finish account setup", symbol: BlitzReelsPitch.openSymbol, emphasis: .accent,
                                 isEnabled: true) { NSWorkspace.shared.open(url) })
        }
        let primary: BlitzButtonEmphasis = buttons.isEmpty ? .accent : .secondary
        let canSend = selection != nil && handoff.connection.selectedWorkspace != nil
        switch stage {
        case .signedOut:
            buttons.append(.init(title: "Try BlitzReels free", symbol: BlitzReelsPitch.openSymbol, emphasis: primary,
                                 isEnabled: true, action: handoff.connect))
        case .reconnect:
            buttons.append(.init(title: "Reconnect to BlitzReels", symbol: "arrow.clockwise", emphasis: primary,
                                 isEnabled: true, action: handoff.connect))
        case .connecting, .disconnecting, .sending:
            buttons.append(.init(title: "Cancel", symbol: "xmark", emphasis: .secondary, isEnabled: true,
                                 action: handoff.cancel))
        case .noWorkspace:
            buttons.append(.init(title: "Open BlitzReels", symbol: BlitzReelsPitch.openSymbol, emphasis: primary,
                                 isEnabled: true) { NSWorkspace.shared.open(BlitzReelsPitch.dashboardURL) })
        case .needsExport:
            buttons.append(.init(title: "Export this video", symbol: BlitzSymbols.export, emphasis: primary,
                                 isEnabled: true, action: openExport))
        case .ready:
            buttons.append(.init(title: BlitzReelsPitch.sendTitle, symbol: BlitzReelsPitch.sendSymbol, emphasis: primary,
                                 isEnabled: canSend, action: send))
        case .sent(let url):
            buttons.append(.init(title: "Continue in BlitzReels", symbol: BlitzReelsPitch.openSymbol, emphasis: primary,
                                 isEnabled: true) { NSWorkspace.shared.open(url) })
        case .failed:
            buttons.append(.init(title: "Try again", symbol: "arrow.clockwise", emphasis: primary,
                                 isEnabled: canSend, action: send))
        }
        return buttons
    }

    private func select(_ url: URL) {
        guard !handoff.isWorking else { return }
        selection = url
        handoff.selectExport(.init(fileURL: url, project: project, settings: settings))
    }

    private func send() {
        guard let selection else { return }
        handoff.send(.init(fileURL: selection, project: project, settings: settings))
    }
}

/// One footer action. The last one is the way forward; a fix (plans, account setup) sits above it.
struct BlitzReelsHandoffButton: Identifiable {
    let title: String
    let symbol: String
    let emphasis: BlitzButtonEmphasis
    let isEnabled: Bool
    let action: @MainActor () -> Void

    var id: String { title }
}

/// The BlitzReels tab as plain values: the brand, where the video goes, which export, and one footer that
/// always says what happens next above the action for it.
struct BlitzReelsHandoffLayout: View {
    struct Configuration {
        let offer: BlitzReelsPitch.Offer
        let account: BlitzReelsAccount?
        let selectedWorkspaceID: String?
        let selectWorkspace: @MainActor (String) -> Void
        let files: [URL]
        let uploadMarks: [URL: BlitzReelsUploadMark]
        let selection: URL?
        let select: @MainActor (URL) -> Void
        let isWorking: Bool
        let status: BlitzReelsStatus
        let buttons: [BlitzReelsHandoffButton]
        let connectionActions: [BlitzMenuEntry]
    }

    let configuration: Configuration

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EditorInspectorMetrics.sectionSpacing) {
                BlitzReelsLockup(configuration: .init(
                    scale: .inspector, title: configuration.offer.headline, detail: BlitzReelsPitch.summary
                ))
                if let account = configuration.account {
                    sendCard(account)
                    if configuration.files.count > 1 { otherExports }
                    BlitzInlineActions(entries: configuration.connectionActions)
                        .controlSize(.small)
                        .padding(.leading, -8)
                } else {
                    BlitzReelsOutcomeList(outcomes: configuration.offer.outcomes)
                    actions
                }
            }
            .padding(.horizontal, EditorInspectorMetrics.horizontalPadding)
            .padding(.vertical, EditorInspectorMetrics.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeOut(duration: 0.15), value: configuration.status)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BlitzMaterialBackground(kind: .sidebar))
        .foregroundStyle(BlitzUI.primaryText)
        .tint(BlitzUI.accent)
    }

    /// The video, where it goes, how it stands and the one action, read top to bottom on one surface.
    private func sendCard(_ account: BlitzReelsAccount) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let selection = configuration.selection {
                BlitzReelsVideoHero(url: selection)
            } else {
                noExport
            }
            destination(account)
            actions
        }
        .padding(12)
        .background(BlitzUI.quietFill, in: .rect(cornerRadius: BlitzUI.cardRadius, style: .continuous))
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if configuration.status.title != nil || configuration.status.meter != .none {
                BlitzReelsStatusView(status: configuration.status)
            }
            VStack(spacing: 8) {
                ForEach(configuration.buttons) { button in
                    Button(action: button.action) {
                        Label(button.title, systemImage: button.symbol).frame(maxWidth: .infinity)
                    }
                    .blitzButton(button.emphasis)
                    .controlSize(.large)
                    .disabled(!button.isEnabled)
                }
            }
            if configuration.status.title == nil, configuration.status.meter == .none, !configuration.status.detail.isEmpty {
                Text(configuration.status.detail)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var noExport: some View {
        HStack(spacing: 12) {
            BlitzIconTile(symbolName: "film", isSelected: false, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("No export yet").font(BlitzType.label).foregroundStyle(BlitzUI.primaryText)
                Text("BlitzReels takes the exported file. Your exports show up here.")
                    .font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func destination(_ account: BlitzReelsAccount) -> some View {
        let name = account.user.display_name ?? account.user.email
        let workspace = account.workspaces.first { $0.id == configuration.selectedWorkspaceID } ?? account.workspaces.first
        return HStack(spacing: 8) {
            Text("To")
                .font(BlitzType.captionEmphasis)
                .foregroundStyle(BlitzUI.secondaryText)
                .frame(width: 22, alignment: .leading)
            BlitzAccountAvatar(configuration: .init(
                name: name, imageURL: account.user.avatar_url.flatMap(URL.init(string:)), size: 18
            ))
            if account.workspaces.count > 1 {
                BlitzGlassMenu(entries: account.workspaces.map { option in
                    .item(.init(title: option.name, systemImage: nil, isSelected: option.id == workspace?.id) {
                        configuration.selectWorkspace(option.id)
                    })
                }, menuWidth: 200) {
                    HStack(spacing: 4) {
                        Text(workspace?.name ?? "Choose a workspace").font(BlitzType.label)
                        BlitzMenuChevron()
                    }
                    .foregroundStyle(BlitzUI.primaryText)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                }
                .padding(.leading, -6)
                .fixedSize()
                .disabled(configuration.isWorking)
                .help("Choose the BlitzReels workspace")
            } else {
                Text(workspace?.name ?? "BlitzReels")
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 24)
        .help("\(name) · \(account.user.email)")
        .contextMenu { BlitzContextMenuItems(entries: configuration.connectionActions) }
    }

    private var otherExports: some View {
        let files = configuration.files
        return EditorInspectorSection(configuration: .init(title: "Exports", content: {
            VStack(spacing: 4) {
                ForEach(files, id: \.path) { url in
                    BlitzReelsExportRow(configuration: .init(
                        url: url,
                        choice: configuration.selection == url ? .selected : .unselected,
                        mark: configuration.uploadMarks[url],
                        select: { configuration.select(url) }
                    ))
                    .allowsHitTesting(!configuration.isWorking)
                }
            }
        }))
    }
}

/// The export about to go to BlitzReels: its first frame at its own shape, then its name and facts.
private struct BlitzReelsVideoHero: View {
    let url: URL
    @State private var metadata = RecordingFileMetadata.empty

    private static let wellHeight: CGFloat = 168

    private var facts: String {
        [metadata.durationLabel, metadata.sizeLabel, url.pathExtension.uppercased()]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous).fill(BlitzUI.insetWell)
                if let thumbnail = metadata.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 6, style: .continuous))
                        .shadow(color: BlitzUI.elevationShadow, radius: 10, y: 4)
                        .padding(10)
                } else {
                    Image(systemName: "film").font(BlitzType.glyph(20)).foregroundStyle(BlitzUI.secondaryText)
                }
            }
            .frame(height: Self.wellHeight)
            VStack(alignment: .leading, spacing: 3) {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(BlitzType.section)
                    .foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                Text(facts)
                    .font(BlitzType.caption.monospacedDigit())
                    .foregroundStyle(BlitzUI.secondaryText)
                    .lineLimit(1)
            }
        }
        .help("\(url.path)\nBlitzReels gets this file as exported. Export again to include later edits.")
        .task(id: url) { metadata = await RecordingFileMetadata.load(for: url) }
        .accessibilityElement(children: .combine)
    }
}

/// What the footer says about the connection or the send: one title, one sentence, and a bar while it works.
struct BlitzReelsStatus: Equatable {
    enum Tone { case plain, success, warning }
    enum Meter: Equatable { case none, indeterminate, fraction(Double) }

    let tone: Tone
    let title: String?
    let detail: String
    let meter: Meter
}

struct BlitzReelsStatusView: View {
    let status: BlitzReelsStatus

    private var fraction: Double? {
        if case .fraction(let value) = status.meter { return value }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = status.title {
                HStack(spacing: 6) {
                    switch status.tone {
                    case .plain:
                        EmptyView()
                    case .success:
                        Image(systemName: "checkmark.circle.fill")
                            .font(BlitzType.symbol(13)).foregroundStyle(BlitzUI.accent)
                    case .warning:
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(BlitzType.symbol(13)).foregroundStyle(BlitzUI.warning)
                    }
                    Text(title).font(BlitzType.section).foregroundStyle(BlitzUI.primaryText).lineLimit(1)
                    Spacer(minLength: 8)
                    if let fraction {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(BlitzType.label.monospacedDigit())
                            .foregroundStyle(BlitzUI.supportingText)
                            .contentTransition(.numericText(value: fraction))
                    }
                }
            }
            switch status.meter {
            case .none:
                EmptyView()
            case .indeterminate:
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(BlitzUI.accent)
                    .accessibilityLabel(status.title ?? status.detail)
            case .fraction(let value):
                BlitzReelsProgressBar(fraction: value, height: 4)
                    .accessibilityElement()
                    .accessibilityLabel(status.title ?? status.detail)
                    .accessibilityValue("\(Int((value * 100).rounded())) percent")
            }
            if !status.detail.isEmpty {
                Text(status.detail)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.15), value: fraction)
        .accessibilityElement(children: .combine)
    }
}

/// Where an export stands with BlitzReels. No mark means it was never sent.
enum BlitzReelsUploadMark: Equatable {
    /// Sending now; the fraction is known once the file itself is going up.
    case uploading(Double?)
    /// Saved in BlitzReels, at this time when the receipt kept it.
    case uploaded(Date?)
}

private struct BlitzReelsExportRow: View {
    enum Choice { case only, selected, unselected }

    struct Configuration {
        let url: URL
        let choice: Choice
        let mark: BlitzReelsUploadMark?
        let select: () -> Void
    }

    static let height: CGFloat = 56

    let configuration: Configuration
    @State private var metadata = RecordingFileMetadata.empty

    private var facts: String {
        [metadata.durationLabel, metadata.sizeLabel, configuration.url.pathExtension.uppercased()]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Group {
            if configuration.choice == .only {
                row.background(BlitzUI.controlFill, in: .rect(cornerRadius: BlitzUI.controlRadius, style: .continuous))
            } else {
                Button(action: configuration.select) { row }
                    .buttonStyle(BlitzSelectionButtonStyle(isSelected: configuration.choice == .selected, variant: .tile))
                    .accessibilityAddTraits(configuration.choice == .selected ? .isSelected : [])
            }
        }
        .help(configuration.url.lastPathComponent)
        .task(id: configuration.url) {
            metadata = await RecordingFileMetadata.load(for: configuration.url)
        }
    }

    private var row: some View {
        HStack(spacing: 10) {
            ZStack {
                Rectangle().fill(.black)
                if let thumbnail = metadata.thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "film").font(BlitzType.glyph(14)).foregroundStyle(BlitzUI.onMediaSecondaryText)
                }
            }
            .frame(width: 68, height: 44)
            .clipShape(.rect(cornerRadius: 4, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(configuration.url.lastPathComponent)
                    .font(BlitzType.label).foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    if let mark = configuration.mark { markLabel(mark) }
                    Text(facts)
                        .font(BlitzType.caption.monospacedDigit()).foregroundStyle(BlitzUI.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if configuration.choice != .only {
                Image(systemName: configuration.choice == .selected ? "checkmark.circle.fill" : "circle")
                    .font(BlitzType.glyph(15))
                    .foregroundStyle(configuration.choice == .selected ? BlitzUI.accent : BlitzUI.secondaryText)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(height: Self.height)
        .overlay(alignment: .bottom) {
            if case .uploading(let fraction) = configuration.mark {
                uploadBar(fraction)
            }
        }
        .contentShape(.rect)
        .animation(.easeOut(duration: 0.15), value: configuration.mark)
    }

    @ViewBuilder private func markLabel(_ mark: BlitzReelsUploadMark) -> some View {
        switch mark {
        case .uploading(let fraction):
            Image(systemName: "arrow.up.circle.fill")
                .font(BlitzType.glyph(11))
                .foregroundStyle(BlitzUI.accent)
            Text(fraction.map { "Uploading \(Int(($0 * 100).rounded()))% ·" } ?? "Uploading ·")
                .font(BlitzType.captionEmphasis.monospacedDigit())
                .foregroundStyle(BlitzUI.primaryText)
                .fixedSize()
        case .uploaded(let sentAt):
            Image(systemName: "checkmark.circle.fill")
                .font(BlitzType.glyph(11))
                .foregroundStyle(BlitzUI.accent)
                .help(sentAt.map { "Sent to BlitzReels \($0.formatted(.relative(presentation: .named)))" }
                      ?? "Sent to BlitzReels")
            Text("In BlitzReels ·")
                .font(BlitzType.captionEmphasis)
                .foregroundStyle(BlitzUI.primaryText)
                .fixedSize()
        }
    }

    private func uploadBar(_ fraction: Double?) -> some View {
        BlitzReelsProgressBar(fraction: fraction ?? 0, height: 3)
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
            .accessibilityHidden(true)
    }
}

/// The upload bar, drawn by hand so it keeps the accent when the window is not in front, which is where
/// people usually are while a video uploads.
struct BlitzReelsProgressBar: View {
    let fraction: Double
    let height: CGFloat

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(BlitzUI.quietFill)
                Capsule().fill(BlitzUI.accent)
                    .frame(width: max(height, proxy.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.15), value: fraction)
    }
}

#if DEBUG
enum BlitzReelsHandoffSamples {
    static let account = BlitzReelsAccount(
        user: .init(id: "user", email: "virgile@algomax.fr", display_name: "Virgile Rietsch", avatar_url: nil),
        workspaces: [.init(id: "algomax", name: "Algomax", plan: "growth", role: "owner", icon_url: nil)],
        default_workspace_id: "algomax"
    )
    static let files = [URL(fileURLWithPath: "/tmp/Launch week recap.mp4")]

    struct Request {
        let account: BlitzReelsAccount?
        let files: [URL]
        let marks: [URL: BlitzReelsUploadMark]
        let isWorking: Bool
        let status: BlitzReelsStatus
        let buttons: [BlitzReelsHandoffButton]
    }

    @MainActor static func layout(_ request: Request) -> some View {
        BlitzReelsHandoffLayout(configuration: .init(
            offer: BlitzReelsPitch.longVideoOffer, account: request.account,
            selectedWorkspaceID: request.account?.default_workspace_id, selectWorkspace: { _ in },
            files: request.files, uploadMarks: request.marks, selection: request.files.first, select: { _ in },
            isWorking: request.isWorking, status: request.status, buttons: request.buttons,
            connectionActions: [
                .item(.init(title: "Manage connection", systemImage: BlitzReelsPitch.openSymbol) {}),
                .item(.init(title: "Disconnect", systemImage: "xmark.circle") {})
            ]
        ))
        .frame(width: 340, height: 560)
    }
}

#Preview("BlitzReels tab: not connected") {
    BlitzReelsHandoffSamples.layout(.init(
        account: nil, files: [], marks: [:], isWorking: false,
        status: .init(tone: .plain, title: nil, detail: BlitzReelsPitch.trialTerms, meter: .none),
        buttons: [.init(title: "Try BlitzReels free", symbol: BlitzReelsPitch.openSymbol, emphasis: .accent,
                        isEnabled: true, action: {})]
    ))
}

#Preview("BlitzReels tab: uploading") {
    BlitzReelsHandoffSamples.layout(.init(
        account: BlitzReelsHandoffSamples.account, files: BlitzReelsHandoffSamples.files,
        marks: [BlitzReelsHandoffSamples.files[0]: .uploading(0.42)], isWorking: true,
        status: .init(tone: .plain, title: "Uploading to Algomax", detail: "512 MB of 1.2 GB. Keep BlitzRecorder open.",
                      meter: .fraction(0.42)),
        buttons: [.init(title: "Cancel", symbol: "xmark", emphasis: .secondary, isEnabled: true, action: {})]
    ))
}
#endif
