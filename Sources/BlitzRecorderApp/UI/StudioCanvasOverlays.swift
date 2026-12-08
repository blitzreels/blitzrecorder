import SwiftUI

struct CropToolbarOverlay: View {
    @Bindable var vm: RecorderViewModel

    var body: some View {
        GeometryReader { proxy in
            if let frame = vm.canvas.cropToolbarFrame,
               vm.canvas.isScreenCropModeEnabled || vm.canvas.isCameraCropModeEnabled {
                CropFloatingToolbar(configuration: cropToolbarConfiguration)
                    .fixedSize()
                    .position(
                        x: frame.midX,
                        y: proxy.size.height - frame.midY
                    )
            }
        }
    }

    private var cropToolbarConfiguration: CropFloatingToolbarConfiguration {
        CropFloatingToolbarConfiguration(
            onDone: {
                if vm.canvas.isCameraCropModeEnabled {
                    vm.applyCameraCropMode()
                } else {
                    vm.applyScreenCropMode()
                }
            },
            onReset: {
                if vm.canvas.isCameraCropModeEnabled {
                    vm.resetCameraCrop(vm.canvas.cameraCropModeLayer)
                } else {
                    vm.resetScreenCropMode()
                }
            },
            onCancel: {
                if vm.canvas.isCameraCropModeEnabled {
                    vm.cancelCameraCropMode()
                } else {
                    vm.cancelScreenCropMode()
                }
            }
        )
    }
}

/// The missing screen drawn where it will sit: a dashed frame in the screen layer's slot that says what is missing
/// and fixes it, so the problem shows in the scene rather than as a button floating over black.
struct ScreenPickPromptOverlay: View {
    @Bindable var vm: RecorderViewModel

    var body: some View {
        GeometryReader { proxy in
            if let frame = vm.canvas.screenLayerFrame, frame.width > 1, frame.height > 1 {
                ScreenPickPlaceholder(vm: vm, size: frame.size)
                    .position(x: frame.midX, y: proxy.size.height - frame.midY)
            } else {
                ScreenPickPrompt(vm: vm)
                    .fixedSize()
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
        }
    }
}

private struct ScreenPickPlaceholder: View {
    @Bindable var vm: RecorderViewModel
    let size: CGSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
        VStack(spacing: 10) {
            if size.height > 120 {
                Image(systemName: "macwindow")
                    .font(BlitzType.symbol(22))
                    .foregroundStyle(BlitzUI.warning)
                    .accessibilityHidden(true)
                Text("No screen chosen")
                    .font(BlitzType.headline)
                    .foregroundStyle(BlitzUI.primaryText)
            }
            ScreenPickPrompt(vm: vm)
                .fixedSize()
        }
        .frame(width: max(0, size.width - 8), height: max(0, size.height - 8))
        .background(BlitzUI.quietFill.opacity(0.5), in: shape)
        .overlay {
            shape.strokeBorder(BlitzUI.warning.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("No screen chosen")
    }
}

private struct ScreenPickPrompt: View {
    @Bindable var vm: RecorderViewModel

    var body: some View {
        Button {
            vm.pickScreen()
        } label: {
            Label(vm.screenPickActionTitle, systemImage: "macwindow")
        }
        .blitzButton(.emphasized)
        .controlSize(.large)
        .shadow(color: BlitzUI.elevationShadow, radius: 12, y: 4)
        .help("Choose an app window and fit it to the current scene")
    }
}

struct CropFloatingToolbarConfiguration {
    let onDone: () -> Void
    let onReset: () -> Void
    let onCancel: () -> Void
}

struct CropFloatingToolbar: View {
    let configuration: CropFloatingToolbarConfiguration

    var body: some View {
        HStack(spacing: 8) {
            Button(action: configuration.onCancel) {
                Image(systemName: "xmark")
            }
            .blitzButton(.secondary)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Cancel")
            .help("Cancel (Esc)")

            Button(action: configuration.onReset) {
                Label("Reset", systemImage: "arrow.counterclockwise")
            }
            .blitzButton(.secondary)
            .help("Show the whole source again")

            Button(action: configuration.onDone) {
                Label("Done", systemImage: "checkmark")
            }
            .blitzButton(.accent)
            .keyboardShortcut(.defaultAction)
            .help("Keep this framing (Return)")
        }
        .padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: BlitzUI.cardRadius))
        .shadow(color: BlitzUI.elevationShadow, radius: 12, y: 4)
    }
}
