import SwiftUI

struct AppSidebarRow: View {
    struct Item {
        let destination: AppSidebarDestination
        let title: String
        let symbol: String
        let detail: String?
        let trailing: String?
        let enabled: Bool
    }

    struct Configuration {
        let item: Item
        let isSelected: Bool
        let isDropTarget: Bool
        let action: () -> Void
    }

    static let inset: CGFloat = 10
    static let height: CGFloat = 32

    let configuration: Configuration
    @State private var isHovering = false

    private var item: Item { configuration.item }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
        if configuration.isSelected || configuration.isDropTarget {
            BlitzSelectedBackground(cornerRadius: BlitzUI.controlRadius)
        } else {
            shape.fill(isHovering && item.enabled ? BlitzUI.quietFill : .clear)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: configuration.action) {
                HStack(spacing: 10) {
                    Image(systemName: item.symbol)
                        .font(BlitzType.symbol(14))
                        .symbolVariant(configuration.isSelected ? .fill : .none)
                        .foregroundStyle(configuration.isSelected ? BlitzUI.accent : BlitzUI.secondaryText)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(BlitzType.navigation)
                            .foregroundStyle(configuration.isSelected ? BlitzUI.primaryText : BlitzUI.supportingText)
                            .lineLimit(1)
                        if let detail = item.detail {
                            Text(detail)
                                .font(BlitzType.caption)
                                .foregroundStyle(BlitzUI.secondaryText)
                                .monospacedDigit()
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 4)
                    if let trailing = item.trailing {
                        Text(trailing)
                            .font(BlitzType.caption)
                            .monospacedDigit()
                            .foregroundStyle(BlitzUI.tertiaryText)
                    }
                }
                .padding(.horizontal, Self.inset)
                .frame(minHeight: Self.height)
                .padding(.vertical, item.detail == nil ? 0 : 3)
                .contentShape(.rect)
            }
            .buttonStyle(BlitzPressButtonStyle())
            .disabled(!item.enabled)
            .accessibilityAddTraits(configuration.isSelected ? .isSelected : [])
            .accessibilityLabel(item.title)
            .accessibilityValue(item.detail ?? item.trailing ?? "")
        }
        .background { background }
        .opacity(item.enabled ? 1 : 0.45)
        .onHover { isHovering = $0 }
    }
}

struct WorkspaceButton: View {
    let title: String
    let symbol: String
    let help: String
    let selected: Bool
    let badge: BlitzStatusTone?
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .font(BlitzType.symbol(17))
                    .frame(width: 26, height: 22)
                    .overlay(alignment: .topTrailing) {
                        if let badge {
                            BlitzStatusDot(tone: badge, diameter: 6)
                                .offset(x: 3)
                        }
                    }
                Text(title)
                    .font(BlitzType.captionEmphasis)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? BlitzUI.primaryText : BlitzUI.secondaryText)
            .frame(width: 60, height: 54)
            .contentShape(.rect)
        }
        .buttonStyle(BlitzPressButtonStyle())
        .background {
            if selected {
                BlitzSelectedBackground(cornerRadius: BlitzUI.controlRadius)
            } else if hovering {
                RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous).fill(BlitzUI.quietFill)
            }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hovering)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(help)
    }

    @State private var hovering = false
}

struct WorkspaceAgentsButton: View {
    let mcpServer: BlitzRecorderMCPServer
    let selected: Bool
    let action: () -> Void

    private var status: BlitzRecorderMCPServerStatus { mcpServer.status }

    var body: some View {
        WorkspaceButton(title: "Agents", symbol: "terminal", help: "AI agents: \(status.title). \(help)",
                        selected: selected, badge: tone, action: action)
            .accessibilityValue(status.title)
    }

    private var tone: BlitzStatusTone {
        switch status {
        case .running: .ready
        case .portInUse, .failed: .warning
        case .disabled, .stopped, .starting: .muted
        }
    }

    private var help: String {
        let handshake = mcpServer.lastClientHandshake.map {
            " \($0.name) last connected at \($0.date.formatted(date: .omitted, time: .shortened))."
        } ?? ""
        let reach = status.servesAgents
            ? "Claude Code, Codex and other MCP clients can use your recordings."
            : "MCP clients cannot reach BlitzRecorder right now."
        return "\(reach) \(status.detail)\(handshake)"
    }
}
