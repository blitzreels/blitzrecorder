import AppKit
import SwiftUI

/// Single compact AI & Copy glass popover replacing cluttered inline "Copy ..." buttons.
/// Dynamically detects installed AI apps on this Mac (without imposing any single client),
/// shows linked BlitzReels/local context once at the top, and uses tight single-line rows.
struct ProjectAIMenu: View {
    enum Style {
        case toolbar
        case panelFill
    }

    let context: ProjectAIPrompt.Context
    var includeCopyPaths: Bool = true
    var style: Style = .toolbar

    @State private var isPresented = false
    @State private var feedbackLabel: String?
    @State private var feedbackTask: Task<Void, Never>?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let installedClients = DetectedAIClients.installed(
            preferredClientName: BlitzRecorderMCPServer.latestObservedClientName
        )
        Button {
            isPresented.toggle()
        } label: {
            triggerLabel(installedClients: installedClients)
                .contentShape(.rect)
        }
        .buttonStyle(BlitzMenuTriggerStyle(
            isPresented: isPresented,
            variant: style == .toolbar ? .borderless : .field
        ))
        .onChange(of: isEnabled) {
            if !isEnabled { isPresented = false }
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ProjectAIPopoverContent(
                context: context,
                installedClients: installedClients,
                includeCopyPaths: includeCopyPaths,
                onOpenClient: { client in
                    isPresented = false
                    let prompt = ProjectAIPrompt.text(context)
                    Task { @MainActor in
                        let copied = await DetectedAIClients.copyPromptAndOpen(client, prompt: prompt)
                        showFeedback(copied ? "Opened \(client.name)" : "Copy failed")
                    }
                },
                onCopy: { text, feedback in
                    isPresented = false
                    copyText(text, feedback: feedback)
                }
            )
        }
        .help(helpText(installedClients: installedClients))
        .onDisappear { feedbackTask?.cancel() }
    }

    @ViewBuilder
    private func triggerLabel(installedClients: [DetectedAIClient]) -> some View {
        let title = feedbackLabel ?? (style == .panelFill ? "Edit with AI" : "AI")
        let symbol = feedbackLabel == nil ? "sparkles" : "checkmark"
        switch style {
        case .toolbar:
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(feedbackLabel != nil || context.blitzReels != nil ? BlitzUI.accent : BlitzUI.primaryText)
                    .contentTransition(.symbolEffect(.replace))
                Text(title)
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(1)
                BlitzMenuChevron()
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .overlay {
                RoundedRectangle(cornerRadius: BlitzControlMetrics.radius, style: .continuous)
                    .strokeBorder(isPresented ? BlitzUI.accent.opacity(0.45) : BlitzUI.panelStroke, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        case .panelFill:
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(feedbackLabel != nil ? BlitzUI.accent : BlitzUI.primaryText)
                    .contentTransition(.symbolEffect(.replace))
                Text(title)
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if feedbackLabel == nil, !installedClients.isEmpty {
                    detectedAppIconStack(installedClients)
                }
                BlitzMenuChevron()
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 34)
        }
    }

    private func detectedAppIconStack(_ clients: [DetectedAIClient]) -> some View {
        HStack(spacing: -5) {
            ForEach(Array(clients.prefix(3))) { client in
                Image(nsImage: client.icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                    .clipShape(.rect(cornerRadius: 4, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(BlitzUI.panelBackground, lineWidth: 1)
                    }
            }
        }
        .accessibilityHidden(true)
    }

    private func helpText(installedClients: [DetectedAIClient]) -> String {
        if installedClients.isEmpty {
            return "Copy AI context prompt or project paths"
        }
        let names = installedClients.prefix(3).map(\.name).joined(separator: ", ")
        return "Send prompt to your AI app (\(names)) or copy project paths"
    }

    private func copyText(_ text: String, feedback: String) {
        Task { @MainActor in
            let copied = await BlitzClipboard.copy(text)
            showFeedback(copied ? feedback : "Copy failed")
        }
    }

    private func showFeedback(_ text: String) {
        feedbackTask?.cancel()
        feedbackLabel = text
        feedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            feedbackLabel = nil
        }
    }
}

private struct ProjectAIPopoverContent: View {
    let context: ProjectAIPrompt.Context
    let installedClients: [DetectedAIClient]
    let includeCopyPaths: Bool
    let onOpenClient: (DetectedAIClient) -> Void
    let onCopy: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            contextHeader
                .padding(.bottom, 8)

            if !installedClients.isEmpty {
                sectionHeader(
                    title: "Open in",
                    detail: "Copies prompt & opens app"
                )
                VStack(spacing: 2) {
                    ForEach(installedClients) { client in
                        ProjectAIClientRow(client: client) {
                            onOpenClient(client)
                        }
                    }
                }
                .padding(.bottom, 4)
            }

            ProjectAIActionRow(
                title: "Copy AI prompt",
                trailingText: "Any AI / CLI",
                systemImage: BlitzSymbols.copyLink
            ) {
                onCopy(ProjectAIPrompt.text(context), "Copied")
            }

            if includeCopyPaths {
                Divider()
                    .overlay(BlitzUI.separator)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)

                sectionHeader(title: "Copy", detail: nil)
                VStack(spacing: 2) {
                    if let blitzReels = context.blitzReels {
                        ProjectAIActionRow(
                            title: "BlitzReels link",
                            trailingText: String(blitzReels.projectId.prefix(12)),
                            systemImage: BlitzSymbols.openLink
                        ) {
                            onCopy(blitzReels.projectUrl, "Copied link")
                        }
                    }
                    ProjectAIActionRow(
                        title: "Project folder",
                        trailingText: URL(fileURLWithPath: context.projectFolder).lastPathComponent,
                        systemImage: BlitzSymbols.folder
                    ) {
                        onCopy(context.projectFolder, "Copied path")
                    }
                    if let video = context.exportedVideos.first {
                        ProjectAIActionRow(
                            title: "Latest export",
                            trailingText: URL(fileURLWithPath: video.path).lastPathComponent,
                            systemImage: BlitzSymbols.copyLink
                        ) {
                            onCopy(video.path, "Copied path")
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 288)
        .background(BlitzUI.panelBackground)
    }

    private var contextHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(context.blitzReels != nil ? BlitzUI.accent : BlitzUI.secondaryText)
                    .frame(width: 6, height: 6)
                Text(context.blitzReels != nil ? "BlitzReels project linked" : "Local MCP context ready")
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(BlitzUI.primaryText)
                Spacer(minLength: 4)
                if let look = context.blitzReels?.lookId {
                    Text(look == "house" ? "House Style" : look)
                        .font(BlitzType.footnote)
                        .foregroundStyle(BlitzUI.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(BlitzUI.accent.opacity(0.14), in: Capsule())
                }
            }
            Text(contextSummary)
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BlitzUI.insetWell, in: .rect(cornerRadius: BlitzUI.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
                .strokeBorder(BlitzUI.separator, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var contextSummary: String {
        var parts: [String] = []
        if let ref = context.blitzReels {
            parts.append(ref.projectId)
        }
        if !context.sources.isEmpty {
            parts.append(context.sources.map(\.capitalized).joined(separator: " + "))
        }
        if !context.exportedVideos.isEmpty {
            parts.append("\(context.exportedVideos.count) export\(context.exportedVideos.count == 1 ? "" : "s")")
        }
        return parts.isEmpty ? context.title : parts.joined(separator: " · ")
    }

    private func sectionHeader(title: String, detail: String?) -> some View {
        HStack(spacing: 6) {
            BlitzUI.sectionLabel(title)
            Spacer(minLength: 4)
            if let detail {
                Text(detail)
                    .font(BlitzType.footnote)
                    .foregroundStyle(BlitzUI.tertiaryText)
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }
}

private struct ProjectAIClientRow: View {
    let client: DetectedAIClient
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(nsImage: client.icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .clipShape(.rect(cornerRadius: 5, style: .continuous))
                Text(client.name)
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if client.isRecentlyConnected {
                    Text("Connected")
                        .font(BlitzType.footnote)
                        .foregroundStyle(BlitzUI.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(BlitzUI.accent.opacity(0.14), in: Capsule())
                }
                Image(systemName: "arrow.up.right")
                    .font(BlitzType.glyph(10))
                    .foregroundStyle(isHovering ? BlitzUI.primaryText : BlitzUI.tertiaryText)
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovering ? BlitzUI.selectedFill : .clear,
                in: .rect(cornerRadius: BlitzUI.controlRadius, style: .continuous)
            )
            .contentShape(.rect(cornerRadius: BlitzUI.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Copy AI prompt and open \(client.name)")
    }
}

private struct ProjectAIActionRow: View {
    let title: String
    let trailingText: String
    let systemImage: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                BlitzSymbol(configuration: .init(name: systemImage, size: 13))
                    .foregroundStyle(isHovering ? BlitzUI.primaryText : BlitzUI.secondaryText)
                    .frame(width: 20, height: 20)
                Text(title)
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(trailingText)
                    .font(BlitzType.caption)
                    .foregroundStyle(isHovering ? BlitzUI.supportingText : BlitzUI.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 112, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovering ? BlitzUI.selectedFill : .clear,
                in: .rect(cornerRadius: BlitzUI.controlRadius, style: .continuous)
            )
            .contentShape(.rect(cornerRadius: BlitzUI.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
