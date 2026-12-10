import BlitzRecorderCore
import SwiftUI

struct RemoteCameraOrientationControl: View {
    @Bindable var vm: RecorderViewModel
    var usesPanelBackground = false

    private enum Mode: CaseIterable, Hashable {
        case automatic
        case portrait
        case landscape

        var title: String {
            switch self {
            case .automatic: return "Auto"
            case .portrait: return "Portrait"
            case .landscape: return "Landscape"
            }
        }
    }

    private var rotationDegrees: Int {
        RemoteCameraSettings.normalizedRotationDegrees(vm.selectedRemoteCameraRotationDegrees)
    }

    private var supportedRotationDegrees: [Int] {
        let supported = vm.selectedRemoteCameraSupportedRotationDegrees
        let canonical = [0, 90, 180, 270].filter { supported.contains($0) }
        return canonical.isEmpty ? [0, 90, 180, 270] : canonical
    }

    private var isEnabled: Bool {
        vm.isRemoteCameraSelected && vm.state == .idle && supportedRotationDegrees.count > 1
    }

    private var usesAutomaticRotation: Bool {
        vm.selectedRemoteCameraUsesAutomaticRotation
    }

    private var isPortraitRotation: Bool {
        RemoteCameraSettingsResolver.isPortraitRotation(rotationDegrees)
    }

    private var activeMode: Mode {
        if usesAutomaticRotation { return .automatic }
        return isPortraitRotation ? .portrait : .landscape
    }

    private var orientationLabel: String {
        if usesAutomaticRotation {
            return isPortraitRotation ? "Auto · Portrait" : "Auto · Landscape"
        }
        let shape = isPortraitRotation ? "Portrait" : "Landscape"
        return "\(shape) · \(rotationDegrees)°"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: isPortraitRotation ? "rectangle.portrait" : "rectangle")
                    .font(BlitzType.glyph(11))
                    .foregroundStyle(isEnabled ? BlitzUI.supportingText : BlitzUI.tertiaryText)
                    .frame(width: 18, height: 18)
                Text("Orientation")
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(isEnabled ? BlitzUI.supportingText : BlitzUI.secondaryText)
                Spacer(minLength: 0)
                Text(orientationLabel)
                    .font(BlitzType.footnote)
                    .foregroundStyle(isEnabled ? BlitzUI.secondaryText : BlitzUI.tertiaryText)
            }

            HStack(spacing: 6) {
                BlitzSegmentedPicker(configuration: .init(
                    title: "Orientation",
                    options: Mode.allCases,
                    selection: Binding(
                        get: { activeMode },
                        set: { applyMode($0) }
                    ),
                    label: { $0.title }
                ))
                .controlSize(.small)

                Button(action: flip) {
                    Image(systemName: "arrow.up.and.down")
                }
                .blitzButton(.secondary)
                .controlSize(.small)
                .accessibilityLabel("Flip 180 degrees")
                .help("Flip the iPhone picture 180° if mounted upside down")
            }
        }
        .padding(usesPanelBackground ? 10 : 0)
        .background(usesPanelBackground ? BlitzUI.controlFill : Color.clear, in: .rect(cornerRadius: BlitzUI.cardRadius))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.6)
    }

    private func applyMode(_ mode: Mode) {
        switch mode {
        case .automatic:
            vm.setRemoteCameraAutomaticRotation(true)
        case .portrait:
            let target = isPortraitRotation ? rotationDegrees : preferredAngle(from: [180, 0])
            vm.setRemoteCameraRotationDegrees(target)
        case .landscape:
            let target = !isPortraitRotation ? rotationDegrees : preferredAngle(from: [90, 270])
            vm.setRemoteCameraRotationDegrees(target)
        }
    }

    private func preferredAngle(from candidates: [Int]) -> Int {
        candidates.first(where: { supportedRotationDegrees.contains($0) })
            ?? supportedRotationDegrees.first
            ?? candidates[0]
    }

    private func flip() {
        let flipped = RemoteCameraSettings.normalizedRotationDegrees(rotationDegrees + 180)
        if supportedRotationDegrees.contains(flipped) {
            vm.setRemoteCameraRotationDegrees(flipped)
        } else if let fallback = supportedRotationDegrees.first(where: { $0 != rotationDegrees }) {
            vm.setRemoteCameraRotationDegrees(fallback)
        }
    }
}
