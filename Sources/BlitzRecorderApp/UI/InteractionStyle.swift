import AppKit
import SwiftUI

private struct BlitzGlassSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let radius = min(cornerRadius, 10)
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct BlitzCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 12
    var selected: Bool = false

    func body(content: Content) -> some View {
        content
            .background(selected ? BlitzUI.selectedFill : BlitzUI.cardFill, in: .rect(cornerRadius: cornerRadius))
    }
}

struct BlitzSelectionButtonStyle: ButtonStyle {
    enum Variant: Equatable {
        /// Tiles and rows: a raised fill and mint content when chosen.
        case tile
        case sidebar(isHovered: Bool)
        /// A segment of a segmented control: white text when chosen. The picker draws the lit plate behind it,
        /// so the plate can slide from one segment to the next.
        case segment
        /// A key of the studio dock: the dock draws the lit plate and the colors, the style answers the pointer.
        case key(cornerRadius: CGFloat)
    }

    let isSelected: Bool
    let variant: Variant
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var foreground: Color {
        switch variant {
        case .tile, .sidebar, .key: isSelected ? BlitzUI.accent : BlitzUI.secondaryText
        case .segment: isSelected ? BlitzUI.primaryText : (isHovering && isEnabled ? BlitzUI.supportingText : BlitzUI.secondaryText)
        }
    }

    private var cornerRadius: CGFloat {
        if case let .key(radius) = variant { radius } else { BlitzUI.controlRadius }
    }

    private var drawsSelection: Bool {
        switch variant {
        case .tile, .sidebar: true
        case .segment, .key: false
        }
    }

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let hovered = if case let .sidebar(active) = variant { active } else { isHovering }
        let button = configuration.label
            .foregroundStyle(foreground)
            .background {
                if isSelected && drawsSelection {
                    shape.fill(LinearGradient(colors: [BlitzUI.accent.opacity(0.17), BlitzUI.accent.opacity(0.065)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    shape.strokeBorder(BlitzUI.accent.opacity(0.3), lineWidth: 1)
                } else if !isSelected {
                    shape.fill(isEnabled && hovered ? BlitzUI.quietFill : Color.clear)
                }
            }
            .contentShape(.rect(cornerRadius: cornerRadius))
            .blitzFocusRing(cornerRadius: cornerRadius)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.97 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1) : 0.38)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isSelected)
        if case .sidebar = variant {
            button.transaction { $0.animation = nil }
        } else {
            button
                .onHover { isHovering = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovering)
        }
    }
}

struct BlitzToolbarButton: View {
    struct Configuration {
        let title: String
        let symbolName: String
        let showsTitle: Bool
        let action: () -> Void
    }

    let configuration: Configuration

    var body: some View {
        Button(action: configuration.action) {
            HStack(spacing: 7) {
                BlitzSymbol(configuration: .init(name: configuration.symbolName, size: 16))
                if configuration.showsTitle {
                    Text(configuration.title)
                        .font(BlitzType.label)
                }
            }
        }
        .blitzButton(.quiet)
        .accessibilityLabel(configuration.title)
    }
}

private struct BlitzWorkspaceToolbarModifier: ViewModifier {
    @Environment(\.controlSize) private var controlSize

    func body(content: Content) -> some View {
        content
            .frame(height: controlSize == .large || controlSize == .extraLarge ? 56 : 36)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(BlitzUI.projectLibraryBackground)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(BlitzUI.separator)
                    .frame(height: 1)
                    .allowsHitTesting(false)
            }
    }
}

enum BlitzTabSymbolPlacement {
    case leading
    case above
}

struct BlitzTab: View {
    struct Configuration {
        let title: String
        let symbolName: String?
        var symbolPlacement: BlitzTabSymbolPlacement = .leading
        let isSelected: Bool
        let expands: Bool
        let action: () -> Void
    }

    let configuration: Configuration
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        Button(action: configuration.action) {
            let layout = configuration.symbolPlacement == .above
                ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                if let symbolName = configuration.symbolName {
                    BlitzSymbol(configuration: .init(name: symbolName, size: 16))
                        .symbolVariant(configuration.isSelected ? .fill : .none)
                        .foregroundStyle(configuration.isSelected ? BlitzUI.accent : BlitzUI.secondaryText)
                }
                Text(configuration.title)
                    .font(configuration.symbolPlacement == .above ? BlitzType.footnote : controlSize == .large ? BlitzType.control(13) : BlitzType.captionEmphasis)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, controlSize == .mini || controlSize == .large ? 6 : 10)
            .frame(maxWidth: configuration.expands ? .infinity : nil)
            .frame(height: configuration.symbolPlacement == .above ? 48 : controlSize == .large ? 40 : 32)
        }
        .buttonStyle(BlitzSelectionButtonStyle(isSelected: configuration.isSelected, variant: .tile))
        .accessibilityAddTraits(configuration.isSelected ? [.isSelected] : [])
    }
}

struct BlitzSegmentedPicker<Value: Hashable>: View {
    struct Configuration {
        let title: String
        let options: [Value]
        let selection: Binding<Value>
        let label: (Value) -> String
        var image: (Value) -> Image? = { _ in nil }
        var symbolName: (Value) -> String? = { _ in nil }
        var isOptionEnabled: (Value) -> Bool = { _ in true }
        var help: (Value) -> String? = { _ in nil }
    }

    let configuration: Configuration

    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var plate

    var body: some View {
        HStack(spacing: 2) {
            ForEach(configuration.options, id: \.self) { value in
                let isSelected = configuration.selection.wrappedValue == value
                Button {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.12)) {
                        configuration.selection.wrappedValue = value
                    }
                } label: {
                    HStack(spacing: 6) {
                        if let image = configuration.image(value) {
                            image.resizable().scaledToFit().frame(width: 20, height: 16)
                                .accessibilityHidden(true)
                        } else if let symbolName = configuration.symbolName(value) {
                            BlitzSymbol(configuration: .init(name: symbolName, size: 16))
                                .symbolVariant(isSelected ? .fill : .none)
                                .foregroundStyle(isSelected ? BlitzUI.accent : BlitzUI.secondaryText)
                        }
                        Text(configuration.label(value))
                            .font(controlSize == .large ? BlitzType.control(13) : BlitzType.captionEmphasis)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, controlSize == .mini || controlSize == .large ? 6 : 10)
                    .frame(maxWidth: .infinity)
                    .frame(height: controlSize == .large ? 40 : (controlSize == .small ? 26 : 30))
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
                                .fill(LinearGradient(colors: [BlitzUI.segmentFill, BlitzUI.segmentFill.opacity(0.72)],
                                                      startPoint: .top, endPoint: .bottom))
                                .overlay { BlitzEdgeHighlight(cornerRadius: BlitzUI.controlRadius) }
                                .shadow(color: BlitzUI.deepShadow, radius: 2, y: 1)
                                .matchedGeometryEffect(id: "plate", in: plate)
                        }
                    }
                }
                .buttonStyle(BlitzSelectionButtonStyle(isSelected: isSelected, variant: .segment))
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .disabled(!configuration.isOptionEnabled(value))
                .help(configuration.help(value) ?? "")
            }
        }
        .blitzTabGroup()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(configuration.title)
    }
}

/// Pages inside one panel (Looks · Adjust · Profile): plain titles with a mint bar under the open page, so they
/// never look like an option you are setting.
struct BlitzTabBar<Value: Hashable>: View {
    struct Configuration {
        let title: String
        let options: [Value]
        let selection: Binding<Value>
        let label: (Value) -> String
    }

    let configuration: Configuration
    @State private var hovered: Value?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    var body: some View {
        HStack(spacing: 16) {
            ForEach(configuration.options, id: \.self) { value in
                let isSelected = configuration.selection.wrappedValue == value
                Button {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.15)) {
                        configuration.selection.wrappedValue = value
                    }
                } label: {
                    VStack(spacing: 6) {
                        Text(configuration.label(value))
                            .font(BlitzType.label)
                            .foregroundStyle(isSelected || hovered == value ? BlitzUI.primaryText : BlitzUI.secondaryText)
                            .lineLimit(1)
                        ZStack {
                            Color.clear.frame(height: 2)
                            if isSelected {
                                Capsule()
                                    .fill(BlitzUI.accent)
                                    .frame(height: 2)
                                    .matchedGeometryEffect(id: "underline", in: underline)
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? value : (hovered == value ? nil : hovered) }
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .animation(.easeOut(duration: 0.12), value: isSelected)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(configuration.title)
    }
}

struct BlitzToolTabBar<Value: Hashable>: View {
    struct Configuration {
        let title: String
        let options: [Value]
        let selection: Value
        let label: (Value) -> String
        let symbolName: (Value) -> String
        let brandImage: (Value) -> Image?
        let help: (Value) -> String
        let isOptionEnabled: (Value) -> Bool
        let select: (Value) -> Void
    }

    let configuration: Configuration

    /// A labeled tool rail on the inspector's outer edge (as in Descript, Riverside, VEED):
    /// every tool keeps its name, and the rail scales to any number of tools without crowding.
    static var railWidth: CGFloat { 64 }

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 2) {
                ForEach(configuration.options, id: \.self) { option in
                    let isSelected = configuration.selection == option
                    Button { configuration.select(option) } label: {
                        VStack(spacing: 4) {
                            icon(option)
                            Text(configuration.label(option))
                                .font(BlitzType.captionEmphasis)
                                .foregroundStyle(isSelected ? BlitzUI.accent : BlitzUI.secondaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(width: Self.railWidth - 12, height: 50)
                        .contentShape(.rect)
                    }
                    .buttonStyle(BlitzSelectionButtonStyle(isSelected: isSelected, variant: .tile))
                    .disabled(!configuration.isOptionEnabled(option))
                    .help(configuration.help(option) == configuration.label(option)
                          ? configuration.label(option)
                          : "\(configuration.label(option)): \(configuration.help(option))")
                    .accessibilityLabel(configuration.label(option))
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
            .padding(.vertical, 10)
            .frame(width: Self.railWidth)
        }
        .scrollIndicators(.never)
        .frame(width: Self.railWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(BlitzUI.insetWell)
        .overlay(alignment: .leading) {
            Rectangle().fill(BlitzUI.separator).frame(width: 1).allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(configuration.title)
    }

    @ViewBuilder private func icon(_ option: Value) -> some View {
        let isSelected = configuration.selection == option
        if let brand = configuration.brandImage(option) {
            brand.resizable().aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
        } else {
            BlitzSymbol(configuration: .init(name: configuration.symbolName(option), size: 18))
                .symbolVariant(isSelected ? .fill : .none)
                .foregroundStyle(isSelected ? BlitzUI.accent : BlitzUI.secondaryText)
        }
    }
}

private struct BlitzTabGroupModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(3)
            .background(BlitzUI.insetWell, in: .rect(cornerRadius: BlitzUI.controlRadius + 3, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BlitzUI.controlRadius + 3, style: .continuous)
                    .strokeBorder(BlitzUI.separator, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func blitzWorkspaceToolbar() -> some View {
        modifier(BlitzWorkspaceToolbarModifier())
    }

    func blitzTabGroup() -> some View {
        modifier(BlitzTabGroupModifier())
    }

    func blitzGlassSurface(cornerRadius: CGFloat) -> some View {
        modifier(BlitzGlassSurfaceModifier(cornerRadius: cornerRadius))
    }

    func blitzCard(cornerRadius: CGFloat = 12, selected: Bool = false) -> some View {
        modifier(BlitzCardModifier(cornerRadius: cornerRadius, selected: selected))
    }

}
