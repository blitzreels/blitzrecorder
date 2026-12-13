import SwiftUI

enum BlitzVisualPreviewShape {
    case strip
    case widescreen
}

struct BlitzVisualChoice<Preview: View>: View {
    struct Configuration {
        let title: String
        let help: String
        let previewShape: BlitzVisualPreviewShape
        let isSelected: Bool
        let action: () -> Void
        let preview: () -> Preview
    }

    let configuration: Configuration

    var body: some View {
        Button(action: configuration.action) {
            VStack(spacing: 8) {
                sizedPreview
                    .clipShape(.rect(cornerRadius: 5))
                    .accessibilityHidden(true)
                Text(configuration.title)
                    .font(BlitzType.captionEmphasis)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(8)
        }
        .buttonStyle(BlitzSelectionButtonStyle(isSelected: configuration.isSelected, variant: .tile))
        .accessibilityLabel(configuration.title)
        .accessibilityAddTraits(configuration.isSelected ? .isSelected : [])
        .help(configuration.help)
    }

    @ViewBuilder private var sizedPreview: some View {
        switch configuration.previewShape {
        case .strip: configuration.preview().frame(height: 52)
        case .widescreen: configuration.preview().aspectRatio(16.0 / 9.0, contentMode: .fit)
        }
    }
}

struct BlitzInspectorDisclosure<Content: View>: View {
    struct Configuration {
        let title: String
        let detail: String?
        let isExpanded: Binding<Bool>
        let content: () -> Content
    }

    let configuration: Configuration
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                configuration.isExpanded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 8) {
                    Text(configuration.title)
                        .foregroundStyle(controlSize == .large ? BlitzUI.primaryText : BlitzUI.secondaryText)
                    Spacer(minLength: 0)
                    if let detail = configuration.detail {
                        Text(detail)
                            .font(controlSize == .large ? BlitzType.body : BlitzType.caption)
                            .foregroundStyle(controlSize == .large ? BlitzUI.supportingText : BlitzUI.secondaryText)
                    }
                    Image(systemName: configuration.isExpanded.wrappedValue ? "chevron.up" : "chevron.down")
                        .font(BlitzType.glyph(controlSize == .large ? 11 : 9))
                }
                .frame(maxWidth: .infinity)
            }
            .blitzButton(.quiet)
            .padding(.horizontal, -BlitzControlMetrics.horizontalPadding(controlSize))
            .accessibilityLabel(configuration.title)
            .accessibilityValue(configuration.isExpanded.wrappedValue ? "Expanded" : "Collapsed")
            if configuration.isExpanded.wrappedValue {
                configuration.content()
            }
        }
    }
}

struct BlitzInspectorHeading: View {
    struct Configuration {
        let title: String
        let detail: String?
    }

    let configuration: Configuration

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(configuration.title)
                .font(BlitzType.section)
                .foregroundStyle(BlitzUI.primaryText)
            Spacer(minLength: 0)
            if let detail = configuration.detail {
                Text(detail)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

enum InspectorValueScale {
    case number, percent, cropZoom, toolbarSize, readOnly

    func display(_ value: Double) -> Double {
        switch self {
        case .number, .readOnly: value
        case .percent: value * 100
        case .cropZoom: 100 / max(0.25, 1 - value)
        case .toolbarSize: (1 + value / 80) * 100
        }
    }

    struct Entry {
        let text: String
        let range: ClosedRange<Double>
        let step: Double
    }

    func resolve(_ entry: Entry) -> Double? {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
        guard let number = Double(text), number.isFinite else { return nil }
        let raw: Double
        switch self {
        case .number: raw = number
        case .percent: raw = number / 100
        case .cropZoom:
            guard number > 0 else { return nil }
            raw = 1 - 100 / number
        case .toolbarSize: raw = (number / 100 - 1) * 80
        case .readOnly: return nil
        }
        let tolerance = 0.0000001
        guard raw >= entry.range.lowerBound - tolerance, raw <= entry.range.upperBound + tolerance else { return nil }
        let snapped = entry.step > 0 ? (raw / entry.step).rounded() * entry.step : raw
        return min(entry.range.upperBound, max(entry.range.lowerBound, snapped))
    }
}

struct BlitzInspectorSlider: View {
    struct Configuration {
        let title: String
        let value: Binding<Double>
        let range: ClosedRange<Double>
        let step: Double
        let valueLabel: String
        let input: InspectorValueScale
        let onEditingChanged: (Bool) -> Void
        let onReset: (() -> Void)?
    }

    let configuration: Configuration
    @Environment(\.controlSize) private var controlSize

    @State private var draft = ""
    @State private var editing = false
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var proposed: Double? {
        configuration.input.resolve(.init(text: draft, range: configuration.range, step: configuration.step))
    }

    private func number(_ value: Double) -> String {
        configuration.input.display(value).formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
    }

    private func submit() {
        guard let value = proposed else { return }
        editing = false
        guard abs(value - configuration.value.wrappedValue) > 0.0000001 else { return }
        configuration.onEditingChanged(true)
        configuration.value.wrappedValue = value
        configuration.onEditingChanged(false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                title
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture(count: 2) { configuration.onReset?() }
                    .help(configuration.onReset == nil ? configuration.title : "Double-click to reset \(configuration.title.lowercased())")
                if let reset = configuration.onReset {
                    Button {
                        editing = false
                        reset()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .blitzButton(.quiet)
                    .controlSize(.mini)
                    .opacity(hovering || editing ? 1 : 0.55)
                    .accessibilityLabel("Reset \(configuration.title)")
                    .help("Reset \(configuration.title.lowercased())")
                }
                valueText
            }
            BlitzSlider(configuration: .init(
                title: configuration.title,
                value: configuration.value,
                range: configuration.range,
                step: configuration.step,
                valueLabel: configuration.valueLabel,
                onEditingChanged: configuration.onEditingChanged
            ))
            .accessibilityActions {
                if let onReset = configuration.onReset {
                    Button("Reset", action: onReset)
                }
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if let onReset = configuration.onReset {
                Button("Reset \(configuration.title.lowercased())", action: onReset)
            }
        }
    }

    private var title: some View {
        Text(configuration.title)
            .font(controlSize == .large ? BlitzType.section : BlitzType.label)
            .foregroundStyle(BlitzUI.supportingText)
            .lineLimit(1)
    }

    @ViewBuilder
    private var valueText: some View {
        if editing {
            TextField(configuration.title, text: $draft)
                .textFieldStyle(.plain)
                .font(BlitzType.numeric)
                .foregroundStyle(proposed == nil ? BlitzUI.warning : BlitzUI.primaryText)
                .multilineTextAlignment(.trailing)
                .padding(.horizontal, 7)
                .frame(width: 74, height: 24)
                .blitzFieldChrome(isFocused: focused)
                .focused($focused)
                .onAppear { focused = true }
                .onChange(of: focused) { if !focused { editing = false } }
                .onSubmit(submit)
                .onExitCommand { editing = false }
                .help("Enter \(number(configuration.range.lowerBound)) to \(number(configuration.range.upperBound)). Return to apply, Esc to cancel.")
        } else if configuration.input == .readOnly {
            Text(configuration.valueLabel).font(BlitzType.numeric)
        } else {
            Button {
                draft = number(configuration.value.wrappedValue)
                editing = true
            } label: {
                Text(configuration.valueLabel)
                    .monospacedDigit()
                    .frame(minWidth: 34, alignment: .trailing)
            }
            .blitzButton(.secondary)
            .controlSize(.mini)
            .accessibilityLabel("Edit \(configuration.title)")
            .accessibilityValue(configuration.valueLabel)
            .help("Click to type a value")
        }
    }
}

struct BlitzBackgroundPicker: View {
    let configuration: BlitzBackgroundPalette.Configuration
    @State private var isPresented = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 12) {
                CanvasBackgroundSwatchCache.image(configuration.selection)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 40)
                    .clipped()
                    .clipShape(.rect(cornerRadius: BlitzUI.controlRadius - 2))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Background")
                        .font(BlitzType.captionEmphasis)
                        .foregroundStyle(BlitzUI.secondaryText)
                    Text(configuration.selection.displayName)
                        .font(BlitzType.label)
                        .foregroundStyle(BlitzUI.primaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                BlitzMenuChevron()
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(BlitzMenuTriggerStyle(isPresented: isPresented))
        .accessibilityLabel("Canvas background")
        .accessibilityValue(configuration.selection.displayName)
        .help("Choose a canvas background for this segment")
        .onChange(of: isEnabled) {
            if !isEnabled { isPresented = false }
        }
        .popover(isPresented: $isPresented, arrowEdge: .leading) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    BlitzInspectorHeading(configuration: .init(title: "Background", detail: nil))
                    BlitzBackgroundPalette(
                        configuration: .init(
                            selection: configuration.selection,
                            onSelect: configuration.onSelect
                        ))
                }
                .padding(16)
            }
            .scrollIndicators(.never)
            .frame(width: 320, height: 560)
        }
    }
}

/// A few backgrounds one click away, plus the full chooser behind More.
struct EditorBackgroundSwatches: View {
    let configuration: BlitzBackgroundPalette.Configuration
    let hasVisibleBackground: Bool
    @State private var showsAll = false

    private static let featured: [CanvasBackgroundStyle] = [
        .tide, .bloom, .linen, .iris, .midnight, .graphite,
    ]

    private var swatches: [CanvasBackgroundStyle] {
        let featured = Self.featured
        guard !featured.contains(configuration.selection) else { return featured }
        return [configuration.selection] + featured.dropLast()
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(swatches, id: \.self) { style in
                let isSelected = hasVisibleBackground && style == configuration.selection
                Button { configuration.onSelect(style) } label: {
                    CanvasBackgroundSwatchCache.image(style)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .clipShape(.rect(cornerRadius: BlitzUI.controlRadius - 3))
                        .padding(3)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
                                    .strokeBorder(BlitzUI.accent, lineWidth: 2)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(style.displayName)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .help(style.displayName)
            }
            Button("More") { showsAll.toggle() }
                .blitzButton(.quiet)
                .controlSize(.small)
                .fixedSize()
                .help("All backgrounds")
                .popover(isPresented: $showsAll, arrowEdge: .leading) {
                    ScrollView {
                        BlitzBackgroundPalette(configuration: configuration).padding(16)
                    }
                    .scrollIndicators(.never)
                    .frame(width: 320, height: 560)
                }
        }
    }
}

struct BlitzBackgroundPalette: View {
    struct Configuration {
        let selection: CanvasBackgroundStyle
        let onSelect: (CanvasBackgroundStyle) -> Void
    }

    let configuration: Configuration

    var body: some View {
        CanvasBackgroundChooser(configuration: .init(selection: configuration.selection, onSelect: configuration.onSelect))
    }
}
