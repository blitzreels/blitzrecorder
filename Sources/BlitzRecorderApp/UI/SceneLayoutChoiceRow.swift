import AppKit
import SwiftUI

/// Layout choices drawn with the live screen, camera and background, like the background swatches.
struct SceneLayoutChoiceRow<Value: Hashable>: View {
    struct Configuration {
        let title: String
        let options: [Value]
        let selection: Value
        let label: (Value) -> String
        let help: (Value) -> String
        let sceneLayout: (Value) -> SceneLayout
        let layout: CaptureLayout
        let preview: BlitzScenePreview
        let select: (Value) -> Void
    }

    let configuration: Configuration

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BlitzUI.sectionLabel(configuration.title)
            HStack(alignment: .top, spacing: 6) {
                ForEach(configuration.options, id: \.self) { option in
                    SceneLayoutChoiceCard(configuration: .init(
                        title: configuration.label(option),
                        help: configuration.help(option),
                        layout: configuration.layout,
                        sceneLayout: configuration.sceneLayout(option),
                        preview: configuration.preview,
                        isSelected: option == configuration.selection,
                        action: { configuration.select(option) }
                    ))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(configuration.title)
    }
}

private struct SceneLayoutChoiceCard: View {
    struct Configuration {
        let title: String
        let help: String
        let layout: CaptureLayout
        let sceneLayout: SceneLayout
        let preview: BlitzScenePreview
        let isSelected: Bool
        let action: () -> Void
    }

    let configuration: Configuration
    @State private var isHovering = false

    private static let radius: CGFloat = 9

    var body: some View {
        Button(action: configuration.action) {
            VStack(spacing: 5) {
                BlitzSceneLayoutThumbnail(
                    layout: configuration.layout,
                    sceneLayout: configuration.sceneLayout,
                    visibleSources: [.screen, .camera],
                    preview: configuration.preview
                )
                .aspectRatio(configuration.layout.aspectRatio, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 118)
                .opacity(configuration.isSelected ? 1 : 0.7)
                .padding(3)
                .overlay {
                    RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                        .strokeBorder(ringColor, lineWidth: configuration.isSelected ? 2.5 : 2)
                }
                Text(configuration.title)
                    .font(BlitzType.footnote)
                    .foregroundStyle(configuration.isSelected ? BlitzUI.accent : BlitzUI.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect(cornerRadius: Self.radius, style: .continuous))
        }
        .buttonStyle(BlitzPressButtonStyle())
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .accessibilityLabel(configuration.title)
        .accessibilityAddTraits(configuration.isSelected ? [.isSelected] : [])
        .help(configuration.help)
    }

    private var ringColor: Color {
        if configuration.isSelected { return BlitzUI.accent }
        return isHovering ? BlitzUI.tertiaryText : .clear
    }
}

struct ScenePicturesModifier: ViewModifier {
    @Bindable var vm: RecorderViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Refresh: Equatable {
        let binding: ScreenSourceBinding?
        let cameraID: String?
        let feeds: CameraFeeds
        let crop: CGRect?
        let privacy: ChromePrivacy.Options
        let screen: Bool
        let camera: Bool
        let isRecording: Bool
        let reduceMotion: Bool
    }

    private var refresh: Refresh {
        let recording = vm.state == .recording
        let active = vm.isStudioOnScreen && !vm.showsFirstRunOnboarding
            && (recording || (vm.state == .idle && vm.isLivePreviewEnabled))
        return Refresh(
            binding: vm.settings.screenSourceBinding,
            cameraID: vm.settings.selectedCameraID,
            feeds: vm.settings.cameraFeeds,
            crop: vm.settings.screenCrop,
            privacy: vm.settings.chromePrivacy,
            screen: active && vm.settings.enabledSources.contains(.screen) && vm.hasActiveScreenPickerSelection,
            camera: active && vm.settings.enabledSources.contains(.camera),
            isRecording: recording,
            reduceMotion: reduceMotion
        )
    }

    func body(content: Content) -> some View {
        let request = refresh
        content.task(id: request) {
            guard !Task.isCancelled else { return }
            let pictures = vm.scenePictures
            pictures.reset()
            guard request.screen || request.camera else { return }
            while !Task.isCancelled {
                if vm.previewStage.window?.occlusionState.contains(.visible) == true, NSApp.isActive {
                    if request.camera {
                        pictures.cameraFrame.update(using: vm.requestCameraStill)
                    }
                    let preview = vm.previewStage.screenPreview
                    if request.screen, preview.showsLiveFrames {
                        pictures.screenFrame.update(using: preview.requestStillFrame)
                    }
                }
                let interval = request.reduceMotion ? 5000 : request.isRecording ? 1000 : 400
                try? await Task.sleep(for: .milliseconds(interval))
            }
        }
        .onDisappear { vm.scenePictures.reset() }
    }
}

@MainActor
final class ScenePictures {
    let screenFrame = Frame()
    let cameraFrame = Frame()
    var screen: CGImage? { screenFrame.image }
    var camera: CGImage? { cameraFrame.image }

    func reset() {
        screenFrame.clear()
        cameraFrame.clear()
    }

    @MainActor
    @Observable
    final class Frame {
        private(set) var image: CGImage?
        @ObservationIgnored private var pending = false
        @ObservationIgnored private var generation = 0

        func clear() {
            generation += 1
            image = nil
        }

        func update(using request: (@escaping @MainActor (CGImage?) -> Void) -> Void) {
            guard !pending else { return }
            pending = true
            request { [weak self, generation] image in
                guard let self else { return }
                self.pending = false
                guard generation == self.generation else { return }
                self.image = image
            }
        }
    }
}
