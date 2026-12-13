import SwiftUI

struct AppearanceSettingsPage: View {
    @AppStorage(BlitzPreviewPreferences.animatePreviewsKey) private var animatePreviews = true
    @Bindable private var theme = BlitzThemeStore.shared
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                SettingsPageHeader(.init(
                    title: "Appearance",
                    detail: "Choose a color and finish. Changes apply immediately.",
                    status: nil
                ))

                AppearancePreview(configuration: .init(isDark: isDark, accent: theme.accent, tint: theme.tint))
                    .frame(maxWidth: 560)
                    .shadow(color: BlitzUI.elevationShadow, radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 22) {
                    group(title: .accent) {
                        HStack(spacing: 14) {
                            ForEach(BlitzAccentTheme.allCases) { option in swatch(option) }
                            Text(theme.accent.title).font(BlitzType.label).foregroundStyle(BlitzUI.supportingText)
                        }
                    }

                    group(title: .finish) {
                        BlitzSegmentedPicker(configuration: .init(
                            title: "Finish", options: BlitzFinish.allCases, selection: $theme.finish, label: { $0.title }
                        ))
                        .controlSize(.regular)
                        .fixedSize()
                        Text(finishDetail)
                            .font(BlitzType.caption)
                            .foregroundStyle(BlitzUI.supportingText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .overlay(alignment: .topTrailing) {
                    Button(action: theme.useSatinSilver) {
                        Label("Satin Silver", systemImage: theme.usesSatinSilver ? "checkmark" : "circle.lefthalf.filled")
                    }
                    .blitzButton(.secondary)
                    .controlSize(.small)
                    .accessibilityAddTraits(theme.usesSatinSilver ? [.isSelected] : [])
                    .help("Graphite accent, satin finish and neutral background")
                }

                group(title: .mode) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(BlitzAppearanceMode.allCases) { mode in modeCard(mode) }
                    }
                }

                group(title: .background) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(BlitzSurfaceTint.allCases) { tint in toneCard(tint) }
                    }
                }
                Toggle(isOn: $animatePreviews) {
                    SettingsRowLabel(.init(title: "Animate setting previews",
                        detail: "Play previews when hovering over editor tools and library thumbnails."))
                }
                .toggleStyle(.blitzSwitch)
                .settingsRow()
                .settingsCard()
            }
            .settingsPageContent()
        }
        .background(BlitzUI.projectLibraryBackground)
    }

    private var finishDetail: String {
        switch theme.finish {
        case .matte: "Flat controls and a solid progress bar."
        case .satin: "A soft highlight along the top of each control."
        case .glow: "Color gradients and a glow around primary actions."
        }
    }

    private enum GroupTitle: String {
        case finish = "Finish"
        case mode = "Mode", accent = "Accent", background = "Background"
    }

    private func group<Content: View>(title: GroupTitle, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title.rawValue).font(BlitzType.section).foregroundStyle(BlitzUI.primaryText)
                switch title {
                case .mode:
                    SettingReset(title: title.rawValue, modified: theme.mode != .dark) {
                        theme.mode = .dark
                        theme.applyAppearance()
                    }
                case .accent:
                    SettingReset(title: title.rawValue, modified: theme.accent != .mint) { theme.accent = .mint }
                case .finish:
                    SettingReset(title: title.rawValue, modified: theme.finish != .glow) { theme.finish = .glow }
                case .background:
                    SettingReset(title: title.rawValue, modified: theme.tint != .neutral) { theme.tint = .neutral }
                }
            }
            content()
        }
    }

    private struct Card {
        let title: String
        let detail: String
        let isSelected: Bool
        let select: () -> Void
    }

    private func card<Preview: View>(_ card: Card, @ViewBuilder preview: () -> Preview) -> some View {
        Button(action: card.select) {
            VStack(alignment: .leading, spacing: 8) {
                preview()
                    .overlay {
                        RoundedRectangle(cornerRadius: BlitzUI.cardRadius, style: .continuous)
                            .strokeBorder(card.isSelected ? BlitzUI.accent : .clear, lineWidth: 2)
                            .padding(-3)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.title)
                        .font(BlitzType.label)
                        .foregroundStyle(BlitzUI.primaryText)
                    Text(card.detail)
                        .font(BlitzType.caption)
                        .foregroundStyle(BlitzUI.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 2)
            }
            .padding(3)
            .frame(maxWidth: 180, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(BlitzPressButtonStyle())
        .accessibilityLabel(card.title)
        .accessibilityHint(card.detail)
        .accessibilityAddTraits(card.isSelected ? [.isSelected] : [])
    }

    private func modeCard(_ mode: BlitzAppearanceMode) -> some View {
        card(.init(title: mode.title, detail: modeDetail(mode), isSelected: theme.mode == mode, select: {
            theme.mode = mode
            theme.applyAppearance()
        })) {
            let light = AppearancePreview(configuration: .init(isDark: false, accent: theme.accent, tint: theme.tint))
            let dark = AppearancePreview(configuration: .init(isDark: true, accent: theme.accent, tint: theme.tint))
            switch mode {
            case .light: light
            case .dark: dark
            case .system:
                light.overlay {
                    dark.mask { GeometryReader { proxy in Rectangle().frame(width: proxy.size.width / 2).offset(x: proxy.size.width / 2) } }
                }
            }
        }
    }

    private func modeDetail(_ mode: BlitzAppearanceMode) -> String {
        switch mode {
        case .system: "Follows your Mac"
        case .light: "Bright, like paper"
        case .dark: "Easy on the eyes"
        }
    }

    private func toneCard(_ tint: BlitzSurfaceTint) -> some View {
        card(.init(title: tint.title, detail: toneDetail(tint), isSelected: theme.tint == tint, select: { theme.tint = tint })) {
            AppearancePreview(configuration: .init(isDark: isDark, accent: theme.accent, tint: tint))
        }
    }

    private func toneDetail(_ tint: BlitzSurfaceTint) -> String {
        switch tint {
        case .neutral: "Pure greys"
        case .cool: "A hint of blue"
        case .warm: "A hint of warmth"
        }
    }

    private func swatch(_ option: BlitzAccentTheme) -> some View {
        let isSelected = theme.accent == option
        return Button { theme.accent = option } label: {
            Circle()
                .fill(theme.finish.fill((option.accentPair.color, option.highlightPair.color)))
                .frame(width: 26, height: 26)
                .overlay {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(BlitzType.symbol(11))
                            .foregroundStyle(option.onAccentPair.color)
                    }
                }
                .padding(3)
                .overlay { Circle().strokeBorder(isSelected ? option.accentPair.color : .clear, lineWidth: 2) }
        }
        .buttonStyle(BlitzPressButtonStyle())
        .help(option.title)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
