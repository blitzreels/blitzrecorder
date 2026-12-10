import BlitzRecorderCore
import SwiftUI

/// Lets the user type or paste talking points in Studio and display them right below the iPhone lens.
struct IPhoneTeleprompterSection: View {
    @Bindable var vm: RecorderViewModel

    private var hasText: Bool {
        !vm.remoteCameraTeleprompterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isConnected: Bool {
        vm.selectedRemoteCameraConnectionState == .connected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Show on iPhone", isOn: Binding(
                get: { vm.isRemoteCameraTeleprompterEnabled },
                set: { vm.setRemoteCameraTeleprompterEnabled($0) }
            ))
            .toggleStyle(.blitzSwitch)
            .help("Display your talking points right below the iPhone camera lens")

            if vm.isRemoteCameraTeleprompterEnabled {
                TextField(
                    "Bullet points or script shown below the iPhone lens…",
                    text: Binding(
                        get: { vm.remoteCameraTeleprompterText },
                        set: { vm.setRemoteCameraTeleprompterText($0) }
                    ),
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(BlitzType.body)
                .foregroundStyle(BlitzUI.primaryText)
                .lineLimit(3...8)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
                        .fill(BlitzUI.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
                        .strokeBorder(BlitzUI.separator, lineWidth: 1)
                )

                HStack(spacing: 8) {
                    BlitzSegmentedPicker(configuration: .init(
                        title: "Text size",
                        options: RemoteCameraTeleprompterSize.allCases,
                        selection: Binding(
                            get: { vm.remoteCameraTeleprompterSize },
                            set: { vm.setRemoteCameraTeleprompterSize($0) }
                        ),
                        label: { $0.displayName }
                    ))
                    .controlSize(.small)

                    if hasText {
                        Button("Clear") {
                            vm.clearRemoteCameraTeleprompterText()
                        }
                        .blitzButton(.quiet)
                        .controlSize(.small)
                        .help("Clear teleprompter text")
                    }
                }
            }

            Text(helperCopy)
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var helperCopy: String {
        if !vm.isRemoteCameraTeleprompterEnabled {
            return hasText
                ? "Saved notes ready — turn on to show below the iPhone lens."
                : "Turn on to show your notes at eye level on the iPhone screen."
        }
        if !hasText {
            return "Type or paste bullet points above to display them below the iPhone lens."
        }
        return isConnected
            ? "Shown below the iPhone lens. Edits update live, even while recording."
            : "Saved. Shows automatically when your iPhone connects."
    }
}
