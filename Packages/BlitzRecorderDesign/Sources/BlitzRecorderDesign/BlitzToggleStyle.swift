import SwiftUI

public struct BlitzToggleStyle: ToggleStyle {
    public enum Presentation {
        case switchRow
        case switchOnly
        case checkbox
    }

    let presentation: Presentation
    var isCompact = false

    public init(presentation: Presentation, isCompact: Bool = false) {
        self.presentation = presentation
        self.isCompact = isCompact
    }
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    @ViewBuilder
    public func makeBody(configuration: Configuration) -> some View {
        #if os(macOS)
        if presentation == .checkbox {
            drawn(configuration)
        } else {
            nativeSwitch(configuration)
        }
        #else
        drawn(configuration)
        #endif
    }

    #if os(macOS)
    /// The real macOS switch, so it gets the system's knob, press, drag and Liquid Glass on Tahoe.
    private func nativeSwitch(_ configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            if presentation == .switchRow {
                configuration.label
                    .font(BlitzType.control(BlitzControlMetrics.fontSize(controlSize)))
                    .foregroundStyle(isEnabled ? BlitzUI.primaryText : BlitzUI.tertiaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
            }
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(BlitzUI.accent)
                .controlSize(isCompact ? .mini : .small)
        }
        .padding(.vertical, presentation == .switchRow ? 4 : 0)
        .frame(minHeight: presentation == .switchRow ? max(28, BlitzControlMetrics.height(controlSize)) : nil)
    }
    #endif

    private func drawn(_ configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 10) {
                if presentation == .checkbox {
                    checkbox(isOn: configuration.isOn)
                }
                if presentation != .switchOnly {
                    configuration.label
                        .font(BlitzType.control(BlitzControlMetrics.fontSize(controlSize)))
                        .foregroundStyle(BlitzUI.primaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if presentation == .switchRow {
                    Spacer(minLength: 12)
                }
                if presentation != .checkbox {
                    switchTrack(isOn: configuration.isOn)
                }
            }
            .padding(.vertical, 4)
            .frame(minHeight: max(28, BlitzControlMetrics.height(controlSize)))
            .contentShape(.rect(cornerRadius: BlitzControlMetrics.radius))
            .background(
                isEnabled && isHovering ? BlitzUI.quietFill : .clear,
                in: .rect(cornerRadius: BlitzControlMetrics.radius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: BlitzControlMetrics.radius)
                    .strokeBorder(isFocused && isEnabled ? BlitzUI.accent : .clear, lineWidth: 2)
                    .padding(-3)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(BlitzPressButtonStyle())
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: configuration.isOn)
        .accessibilityRepresentation {
            #if os(macOS)
            if presentation == .checkbox {
                Toggle(isOn: configuration.$isOn) {
                    configuration.label.accessibilityElement(children: .combine)
                }
                    .toggleStyle(.checkbox)
                    .disabled(!isEnabled)
            } else {
                Toggle(isOn: configuration.$isOn) {
                    configuration.label.accessibilityElement(children: .combine)
                }
                    .toggleStyle(.switch)
                    .disabled(!isEnabled)
            }
            #else
            Toggle(isOn: configuration.$isOn) {
                configuration.label.accessibilityElement(children: .combine)
            }
                .toggleStyle(.switch)
                .disabled(!isEnabled)
            #endif
        }
    }

    private func switchTrack(isOn: Bool) -> some View {
        let width: CGFloat = isCompact ? 28 : 36
        let height: CGFloat = isCompact ? 16 : 20
        let inset: CGFloat = 2
        let knobHeight = height - inset * 2
        let travel = width - knobHeight - inset * 2
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(isOn ? BlitzUI.accent : BlitzUI.strongFill)
            Capsule()
                .strokeBorder(isOn ? .clear : outline, lineWidth: 1)
            Capsule()
                .fill(Color.white)
                .frame(width: knobHeight, height: knobHeight)
                .shadow(color: BlitzUI.deepShadow, radius: 1.5, y: 1)
                .offset(x: inset + (isOn ? travel : 0))
        }
        .frame(width: width, height: height)
        .fixedSize()
        .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.2), value: isOn)
    }

    private func checkbox(isOn: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(isOn ? BlitzUI.accent : BlitzUI.controlFill)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isOn ? .clear : outline, lineWidth: 1)
            }
            .overlay {
                Image(systemName: "checkmark")
                    .font(BlitzType.glyph(10))
                    .foregroundStyle(BlitzUI.onAccent)
                    .opacity(isOn ? 1 : 0)
            }
            .frame(width: 18, height: 18)
            .fixedSize()
    }

    private var outline: Color {
        contrast == .increased ? BlitzUI.secondaryText : (isEnabled && isHovering ? BlitzUI.tertiaryText : BlitzUI.strongStroke)
    }
}

extension ToggleStyle where Self == BlitzToggleStyle {
    public static var blitzSwitch: BlitzToggleStyle { .init(presentation: .switchRow) }
    public static var blitzSwitchOnly: BlitzToggleStyle { .init(presentation: .switchOnly) }
    public static var blitzCompactSwitch: BlitzToggleStyle { .init(presentation: .switchOnly, isCompact: true) }
    public static var blitzCheckbox: BlitzToggleStyle { .init(presentation: .checkbox) }
}
