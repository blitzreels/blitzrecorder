import SwiftUI

struct LaunchMark: View {
    var body: some View {
        if let image = LaunchCard.shared.platform {
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: 19, height: 19)
        } else {
            Image(systemName: "arrowtriangle.up.circle")
                .font(BlitzType.symbol(17))
        }
    }
}

struct LaunchControls: View {
    @Bindable var vm: RecorderViewModel
    @State private var draft = ""
    @State private var total: Int?
    @FocusState private var editing: Bool

    private var overlay: LaunchOverlay { vm.settings.launchOverlay }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                LaunchMark()
                Toggle("Product Hunt", isOn: Binding(get: { overlay.visible }, set: { value in update { $0.visible = value } }))
                    .toggleStyle(.blitzSwitch)
                    .font(BlitzType.section)
            }
            if overlay.visible {
                voteControls
                Divider()
                Toggle("QR code", isOn: Binding(get: { overlay.showsQR }, set: { value in update { $0.showsQR = value } }))
                    .toggleStyle(.blitzSwitch)
                    .font(BlitzType.label)
                HStack(spacing: 6) {
                    Text("Position").font(BlitzType.label)
                    Spacer()
                    ForEach(Anchor.allCases, id: \.self) { anchor in
                        Button {
                            update { $0.center = CGPoint(x: 0.5, y: anchor.y) }
                        } label: {
                            Image(systemName: anchor.icon)
                        }
                        .blitzButton(.secondary)
                        .controlSize(.small)
                        .accessibilityLabel(anchor.rawValue)
                        .help(anchor.rawValue)
                    }
                    Button("Reset") {
                        update {
                            $0.center = nil
                            $0.scale = 1
                        }
                    }
                    .blitzButton(.quiet)
                    .controlSize(.small)
                    .help("Reset overlay position and size")
                }
                BlitzInspectorSlider(configuration: .init(
                    title: "Size",
                    value: Binding(get: { overlay.scale }, set: { value in
                        var next = overlay
                        next.scale = value
                        vm.editLaunchOverlay(.init(overlay: next, commit: false))
                    }),
                    range: LaunchOverlay.sizeRange,
                    step: 0.01,
                    valueLabel: "\(Int((overlay.scale * 100).rounded()))%",
                    input: .percent,
                    onEditingChanged: { if !$0 { vm.editLaunchOverlay(.init(overlay: overlay, commit: true)) } },
                    onReset: { update { $0.scale = 1 } }
                ))
                Text("Drag the overlay anywhere in the preview.")
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
            }
        }
        .padding(12)
        .background(BlitzUI.cardFill, in: .rect(cornerRadius: BlitzUI.cardRadius))
        .disabled(!vm.canSwitchScene)
        .onAppear { sync() }
        .onChange(of: vm.selectedSceneID) { _, _ in sync() }
        .onReceive(NotificationCenter.default.publisher(for: LaunchCard.countChanged)) { _ in sync() }
    }

    private enum Anchor: String, CaseIterable {
        case top = "Move to top"
        case middle = "Move to center"
        case bottom = "Move to bottom"

        var y: CGFloat {
            switch self {
            case .top: 0.87
            case .middle: 0.5
            case .bottom: 0.13
            }
        }

        var icon: String {
            switch self {
            case .top: "arrow.up.to.line"
            case .middle: "scope"
            case .bottom: "arrow.down.to.line"
            }
        }
    }

    private var voteControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Votes").font(BlitzType.label)
                Spacer(minLength: 0)
                Button("−1") { change(-1) }
                    .blitzButton(.secondary)
                    .disabled((total ?? 0) <= 0)
                TextField("Total", text: $draft)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
                    .font(BlitzType.headline)
                    .frame(width: 64, height: 28)
                    .background(BlitzUI.insetWell, in: .rect(cornerRadius: BlitzUI.controlRadius))
                    .focused($editing)
                    .onSubmit { apply() }
                    .onExitCommand { sync(); editing = false }
                    .accessibilityLabel("Product Hunt upvote count")
                if draft != (total.map(String.init) ?? "") {
                    Button("Set") { apply() }
                        .blitzButton(.accent)
                        .disabled(validCount == nil)
                } else {
                    Button("+1") { change(1) }
                        .blitzButton(.accent)
                        .disabled((total ?? LaunchCard.limit) >= LaunchCard.limit)
                }
            }
            .controlSize(.small)
            Text(LaunchCardView.hasGlobalKeys ? "⌃⌥↑  /  ⌃⌥↓   From any app" : "⌃⌥↑  /  ⌃⌥↓   In BlitzRecorder")
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
        }
    }

    private func update(_ change: (inout LaunchOverlay) -> Void) {
        var next = overlay
        change(&next)
        vm.editLaunchOverlay(.init(overlay: next, commit: true))
    }

    private var validCount: Int? {
        guard let value = Int(draft), (0...LaunchCard.limit).contains(value) else { return nil }
        return value
    }

    private func apply() {
        guard let validCount else { return }
        LaunchCard.shared.setCount(validCount)
        editing = false
        sync()
    }

    private func change(_ delta: Int) {
        LaunchCard.shared.adjust(delta)
        editing = false
        sync()
    }

    private func sync() {
        total = LaunchCard.shared.count
        draft = total.map(String.init) ?? ""
    }
}
