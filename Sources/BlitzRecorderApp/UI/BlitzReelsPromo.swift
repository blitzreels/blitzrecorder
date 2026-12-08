import AppKit
import SwiftUI

@MainActor
enum BlitzReelsPitch {
    struct Outcome: Identifiable {
        let symbol: String
        let title: String
        let detail: String

        var id: String { title }
    }

    struct Offer {
        let headline: String
        let outcomes: [Outcome]
    }

    static let tagline = "AI clipping and post scheduling"
    static let summary = "BlitzReels is an AI clipping and post scheduling service."
    static let shortFormLimit: Double = 5 * 60
    static let shortFormNudge = "Short video? Add captions and schedule it with BlitzReels."
    static let shortFormNudgeShort = "Caption and schedule it."
    static let shortFormDetail = "Add captions and B\u{2011}roll in BlitzReels, then schedule it on YouTube Shorts, TikTok and LinkedIn."
    static let sidebarHeadline = "Edit and post with AI"
    static let sidebarDetail = "Clips your recordings and schedules the posts."
    static let trialTerms = "Free for 7 days, no card needed. Scheduling is on the Growth and Agency plans."
    static let sendTitle = "Send to BlitzReels"
    /// Sending a video to BlitzReels, on every surface that offers it.
    static let sendSymbol = "paperplane"
    /// Anything that continues in BlitzReels in the browser.
    static let openSymbol = "arrow.up.right.square"
    static let longVideoOffer = Offer(headline: "Turn this video into a week of posts", outcomes: [
        .init(symbol: "sparkles", title: "AI finds your best moments",
              detail: "Get short vertical clips from this one video."),
        .init(symbol: "captions.bubble", title: "Add captions and B-roll",
              detail: "Then fix any word or cut in the timeline."),
        .init(symbol: "calendar", title: "Schedule your week of posts",
              detail: "YouTube Shorts, TikTok and LinkedIn.")
    ])
    static let shortVideoOffer = Offer(headline: "Caption this video and schedule the post", outcomes: [
        .init(symbol: "captions.bubble", title: "Add captions and B-roll",
              detail: "Then fix any word or cut in the timeline."),
        .init(symbol: "calendar", title: "Schedule the post",
              detail: "YouTube Shorts, TikTok and LinkedIn."),
        .init(symbol: "sparkles", title: "Clip your longer videos",
              detail: "AI finds the best moments in videos over 5 minutes.")
    ])

    /// The official BlitzReels mark. It keeps its own colors in light and dark.
    static let mark = bundledImage("BlitzReelsMark")

    static func isShortForm(_ timeline: EditorTimelineProjection) -> Bool {
        timeline.duration > 0 && timeline.duration <= shortFormLimit
    }

    static func offer(for timeline: EditorTimelineProjection) -> Offer {
        isShortForm(timeline) ? shortVideoOffer : longVideoOffer
    }

    /// Logo files are far larger than they are drawn, so they are scaled down with the smooth filter.
    static func bundledImage(_ name: String) -> Image? {
        Bundle.main.url(forResource: name, withExtension: "png")
            .flatMap(NSImage.init(contentsOf:))
            .map { Image(nsImage: $0).interpolation(.high) }
    }

    static var trialURL: URL {
        let origin = BlitzReelsHandoffController.shared.connection.client.origin
        var parts = URLComponents(url: origin.appendingPathComponent("register"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            .init(name: "utm_source", value: "blitzrecorder"),
            .init(name: "utm_medium", value: "app"),
            .init(name: "utm_campaign", value: "sidebar_card")
        ]
        return parts.url!
    }

    static var dashboardURL: URL {
        BlitzReelsHandoffController.shared.connection.client.origin.appendingPathComponent("dashboard")
    }

    static var connectionSettingsURL: URL {
        BlitzReelsHandoffController.shared.connection.client.origin.appendingPathComponent("dashboard/settings")
    }
}

/// The official BlitzReels wordmark, in the variant made for the current appearance.
/// Size it with a height only (`.frame(height:)`) so it keeps its proportions and starts at the leading edge.
struct BlitzReelsBrand: View {
    private static let onDark = BlitzReelsPitch.bundledImage("BlitzReelsWordmarkWhite")
    private static let onLight = BlitzReelsPitch.bundledImage("BlitzReelsWordmarkDark")

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let image = colorScheme == .dark ? Self.onDark : Self.onLight {
                image.resizable().aspectRatio(contentMode: .fit)
            } else {
                Text("BlitzReels").font(BlitzType.title)
            }
        }
        .accessibilityLabel("BlitzReels")
    }
}

/// The wordmark over a title and one sentence. Every BlitzReels surface opens with this, at its own scale.
struct BlitzReelsLockup: View {
    enum Scale {
        case sidebar, canvas, inspector

        var wordmarkHeight: CGFloat {
            switch self {
            case .sidebar: 14
            case .canvas: 16
            case .inspector: 20
            }
        }

        var titleFont: Font {
            switch self {
            case .sidebar: BlitzType.strong
            case .canvas: BlitzType.headline
            case .inspector: BlitzType.title
            }
        }

        var detailFont: Font { self == .sidebar ? BlitzType.caption : BlitzType.body }
        var wordmarkGap: CGFloat { self == .inspector ? 14 : 8 }
        var textGap: CGFloat { self == .sidebar ? 2 : 4 }
    }

    struct Configuration {
        let scale: Scale
        let title: String
        let detail: String
    }

    let configuration: Configuration

    var body: some View {
        let scale = configuration.scale
        VStack(alignment: .leading, spacing: scale.wordmarkGap) {
            BlitzReelsBrand().frame(height: scale.wordmarkHeight)
            VStack(alignment: .leading, spacing: scale.textGap) {
                Text(configuration.title)
                    .font(scale.titleFont)
                    .foregroundStyle(BlitzUI.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(configuration.detail)
                    .font(scale.detailFont)
                    .foregroundStyle(scale == .sidebar ? BlitzUI.secondaryText : BlitzUI.supportingText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BlitzReelsOutcomeList: View {
    let outcomes: [BlitzReelsPitch.Outcome]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(outcomes) { outcome in
                HStack(alignment: .center, spacing: 12) {
                    BlitzIconTile(symbolName: outcome.symbol, isSelected: false, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(outcome.title).font(BlitzType.strong).foregroundStyle(BlitzUI.primaryText)
                        Text(outcome.detail).font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct AppSidebarBlitzReelsCard: View {
    @AppStorage("blitzReels.sidebarCardDismissed") private var isDismissed = false
    private let connection = BlitzReelsHandoffController.shared.connection

    private var isConnected: Bool { connection.account != nil }

    var body: some View {
        if !isDismissed {
            VStack(alignment: .leading, spacing: 10) {
                BlitzReelsLockup(configuration: .init(
                    scale: .sidebar, title: BlitzReelsPitch.sidebarHeadline, detail: BlitzReelsPitch.sidebarDetail
                ))
                Button {
                    NSWorkspace.shared.open(isConnected ? BlitzReelsPitch.dashboardURL : BlitzReelsPitch.trialURL)
                } label: {
                    Label(isConnected ? "Open BlitzReels" : "Try free for 7 days", systemImage: BlitzReelsPitch.openSymbol)
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(isConnected ? .secondary : .accent)
                .controlSize(.small)
                .help(isConnected ? "Open your BlitzReels dashboard in the browser" : BlitzReelsPitch.trialTerms)
            }
            .padding(10)
            .overlay(alignment: .topTrailing) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { isDismissed = true }
                } label: {
                    Image(systemName: "xmark").frame(width: 12, height: 12)
                }
                .blitzButton(.quiet)
                .controlSize(.mini)
                .padding(5)
                .help("Hide from the sidebar")
                .accessibilityLabel("Hide BlitzReels from the sidebar")
            }
            .background(BlitzUI.controlFill, in: .rect(cornerRadius: BlitzUI.cardRadius))
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("BlitzReels")
        }
    }
}

struct EditorExportBlitzReelsOffer: View {
    let send: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                BlitzReelsBrand().frame(height: 13)
                Text(BlitzReelsPitch.tagline)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(BlitzReelsPitch.sendTitle, systemImage: BlitzReelsPitch.sendSymbol, action: send)
                .blitzButton(.accent)
                .controlSize(.small)
                .fixedSize()
        }
        .help(BlitzReelsPitch.summary)
    }
}

struct EditorOutputsBlitzReelsRow: View {
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                BlitzReelsBrand().frame(height: 13)
                Spacer(minLength: 4)
                Text("Clip and schedule")
                    .font(BlitzType.caption)
                    .foregroundStyle(isHovering ? BlitzUI.primaryText : BlitzUI.supportingText)
                Image(systemName: "chevron.right")
                    .font(BlitzType.symbol(10))
                    .foregroundStyle(isHovering ? BlitzUI.supportingText : BlitzUI.secondaryText)
            }
            .frame(height: 28)
            .padding(.horizontal, 8)
            .background(isHovering ? BlitzUI.quietFill : .clear, in: .rect(cornerRadius: BlitzUI.controlRadius, style: .continuous))
            .padding(.horizontal, -8)
            .contentShape(.rect)
        }
        .buttonStyle(BlitzPressButtonStyle())
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help(BlitzReelsPitch.summary)
        .accessibilityLabel("BlitzReels: clip and schedule")
    }
}

struct EditorShortFormBlitzReelsNudge: View {
    struct Configuration {
        let open: () -> Void
        let dismiss: () -> Void
    }

    let configuration: Configuration

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let mark = BlitzReelsPitch.mark {
                    mark.resizable().aspectRatio(contentMode: .fit)
                } else {
                    BlitzReelsBrand()
                }
            }
            .frame(height: 16)
            .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                nudgeText(BlitzReelsPitch.shortFormNudge)
                nudgeText(BlitzReelsPitch.shortFormNudgeShort)
            }
            .help(BlitzReelsPitch.shortFormDetail)
            Spacer(minLength: 4)
            Button(BlitzReelsPitch.sendTitle, systemImage: BlitzReelsPitch.sendSymbol, action: configuration.open)
                .blitzButton(.accent)
                .controlSize(.small)
                .fixedSize()
            Button(action: configuration.dismiss) { Image(systemName: "xmark") }
                .blitzButton(.quiet)
                .controlSize(.small)
                .help("Hide for this video")
                .accessibilityLabel("Hide BlitzReels suggestion for this video")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: .rect(cornerRadius: BlitzUI.cardRadius))
        .shadow(color: BlitzUI.deepShadow, radius: 14, y: 6)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("BlitzReels suggestion")
    }

    private func nudgeText(_ text: String) -> some View {
        Text(text)
            .font(BlitzType.label)
            .foregroundStyle(BlitzUI.primaryText)
            .lineLimit(1)
            .fixedSize()
    }
}

#Preview("BlitzReels card and suggestion") {
    VStack(alignment: .leading, spacing: 24) {
        AppSidebarBlitzReelsCard().frame(width: MainWindowChrome.sidebarWidth - 20)
        EditorShortFormBlitzReelsNudge(configuration: .init(open: {}, dismiss: {}))
        EditorOutputsBlitzReelsRow(open: {}).frame(width: 300)
    }
    .padding(24)
    .background(BlitzUI.panelBackground)
}
