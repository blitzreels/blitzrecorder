import CoreGraphics
import Foundation

struct RecordingScene: Equatable {
    var enabledSources: Set<CaptureSource>
    var sceneLayout: SceneLayout
    var cameraFeeds: CameraFeeds
    var screenSourceGeometry: ScreenSourceGeometry
    var screenCropAmount: CGPoint
    var screenCropPosition: CGPoint
    var cameraCropAmount: CGPoint
    var cameraCropPosition: CGPoint
    var canvasBackgroundStyle: CanvasBackgroundStyle
    var canvasBackgroundAnimated: Bool
    struct BackgroundOverlay: Equatable {
        let style: CanvasBackgroundStyle
        let animated: Bool
        let opacity: CGFloat
    }

    var backgroundOverlays: [BackgroundOverlay] = []
    var hasAnimatedBackground: Bool {
        (canvasBackgroundAnimated && canvasBackgroundStyle.supportsBackgroundAnimation)
            || backgroundOverlays.contains { $0.animated && $0.style.supportsBackgroundAnimation }
    }

    var canvasPadding: CGFloat
    var screenCornerRadius: CGFloat
    var screenShadowEnabled: Bool
    var screenContentMode: CameraContentMode
    var cameraContentMode: CameraContentMode
    var cameraFramePadding: CGFloat
    var cameraShadowEnabled: Bool
    var cameraCornerRadius: CGFloat
    var sourceOpacities: [CaptureSource: CGFloat]
    var fillsCanvasWhenOnlyVideoSource: Bool
    /// The second camera's own crop in two-camera scenes. Zero shows its whole picture.
    var secondCameraCropAmount: CGPoint = .zero
    var secondCameraCropPosition: CGPoint = .zero
    /// Set only in the "Be right back" scene: the message shown over the background instead of the sources.
    var pauseMessage: String?

    init(settings: RecordingSettings) {
        self.init(
            enabledSources: settings.visibleSources,
            sceneLayout: settings.sceneLayout,
            cameraFeeds: settings.cameraFeeds,
            screenSourceGeometry: ScreenSourceGeometry(settings: settings),
            screenCropAmount: .zero,
            screenCropPosition: .zero,
            cameraCropAmount: settings.cameraCropAmount,
            cameraCropPosition: settings.cameraCropPosition,
            canvasBackgroundStyle: settings.canvasBackgroundStyle,
            canvasBackgroundAnimated: settings.canvasBackgroundAnimated,
            canvasPadding: settings.canvasPadding,
            screenCornerRadius: settings.screenCornerRadius,
            screenShadowEnabled: settings.screenShadowEnabled,
            screenContentMode: settings.screenContentMode,
            cameraContentMode: settings.cameraContentMode,
            cameraFramePadding: 0,
            cameraShadowEnabled: settings.cameraShadowEnabled,
            cameraCornerRadius: settings.cameraCornerRadius,
            fillsCanvasWhenOnlyVideoSource: settings.enabledSources.intersection([.screen, .camera]).count == 1
        )
        secondCameraCropAmount = settings.secondCameraCropAmount
        secondCameraCropPosition = settings.secondCameraCropPosition
        if settings.selectedScenePreset == .pause {
            let text = settings.pauseMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasTitle = settings.sceneArtwork?.includesPauseTitle == true
                && settings.canvasBackgroundStyle.customImageURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
            pauseMessage = hasTitle ? "" : (text.isEmpty ? PauseCard.defaultMessage : settings.pauseMessage)
        } else {
            pauseMessage = nil
        }
    }

    init(
        enabledSources: Set<CaptureSource>,
        sceneLayout: SceneLayout,
        cameraFeeds: CameraFeeds = .main,
        screenSourceGeometry: ScreenSourceGeometry = ScreenSourceGeometry(),
        screenCropAmount: CGPoint = .zero,
        screenCropPosition: CGPoint = .zero,
        cameraCropAmount: CGPoint = .zero,
        cameraCropPosition: CGPoint = .zero,
        canvasBackgroundStyle: CanvasBackgroundStyle = .black,
        canvasBackgroundAnimated: Bool = false,
        canvasPadding: CGFloat = 0,
        screenCornerRadius: CGFloat = 0,
        screenShadowEnabled: Bool = false,
        screenContentMode: CameraContentMode = .fill,
        cameraContentMode: CameraContentMode = .fill,
        cameraFramePadding: CGFloat = 0,
        cameraShadowEnabled: Bool = false,
        cameraCornerRadius: CGFloat = SceneLayoutProjection.defaultCameraCornerRadius,
        sourceOpacities: [CaptureSource: CGFloat] = [:],
        fillsCanvasWhenOnlyVideoSource: Bool = false
    ) {
        self.enabledSources = enabledSources
        self.sceneLayout = sceneLayout
        self.cameraFeeds = cameraFeeds
        self.screenSourceGeometry = screenSourceGeometry
        self.screenCropAmount = screenCropAmount
        self.screenCropPosition = screenCropPosition
        self.cameraCropAmount = cameraCropAmount
        self.cameraCropPosition = cameraCropPosition
        self.canvasBackgroundStyle = canvasBackgroundStyle
        self.canvasBackgroundAnimated = canvasBackgroundAnimated
        self.canvasPadding = canvasPadding
        self.screenCornerRadius = screenCornerRadius
        self.screenShadowEnabled = screenShadowEnabled
        self.screenContentMode = screenContentMode
        self.cameraContentMode = cameraContentMode
        self.cameraFramePadding = 0
        self.cameraShadowEnabled = cameraShadowEnabled
        self.cameraCornerRadius = cameraCornerRadius
        self.sourceOpacities = sourceOpacities
        self.fillsCanvasWhenOnlyVideoSource = fillsCanvasWhenOnlyVideoSource
    }

    func sourceOpacity(for source: CaptureSource) -> CGFloat {
        guard enabledSources.contains(source) else { return 0 }
        return min(1, max(0, sourceOpacities[source] ?? 1))
    }

    var renderedSources: Set<CaptureSource> {
        let visible = enabledSources.filter { sourceOpacity(for: $0) > 0.001 }
        return visible.isEmpty ? enabledSources : Set(visible)
    }
}

enum RecordingSceneTransitionCurve: String, Equatable {
    case linear
    case easeInOut
    case quick
    case glide

    func value(at progress: CGFloat) -> CGFloat {
        let progress = min(1, max(0, progress))
        switch self {
        case .linear:
            return progress
        case .easeInOut:
            return progress * progress * (3 - 2 * progress)
        case .quick:
            return progress * progress * (6 - 8 * progress + 3 * progress * progress)
        case .glide:
            return progress * progress * progress * (10 + progress * (6 * progress - 15))
        }
    }
}

struct RecordingSceneTransition: Equatable {
    var duration: TimeInterval
    var curve: RecordingSceneTransitionCurve

    static let cut = RecordingSceneTransition(duration: 0, curve: .linear)
    static let sceneSwitch = RecordingSceneTransition(duration: 0.35, curve: .easeInOut)

    init(duration: TimeInterval, curve: RecordingSceneTransitionCurve = .easeInOut) {
        self.duration = max(0, duration)
        self.curve = curve
    }

    var isCut: Bool {
        duration <= 0
    }

    func progress(elapsed: TimeInterval) -> CGFloat {
        guard duration > 0 else { return 1 }
        return curve.value(at: CGFloat(elapsed / duration))
    }
}

enum SceneTransitionPreset: String, CaseIterable {
    case cut = "Cut"
    case quick = "Quick"
    case smooth = "Smooth"
    case glide = "Glide"

    var transition: RecordingSceneTransition {
        switch self {
        case .cut: .cut
        case .quick: .init(duration: 0.20, curve: .quick)
        case .smooth: .sceneSwitch
        case .glide: .init(duration: 0.55, curve: .glide)
        }
    }

    static func matching(_ transition: RecordingSceneTransition) -> Self? {
        if transition.isCut { return .cut }
        return allCases.first { $0.transition.curve == transition.curve && $0 != .cut }
    }
}

struct RecordingSceneEvent: Equatable {
    let time: TimeInterval
    let scene: RecordingScene
    let transition: RecordingSceneTransition

    init(
        time: TimeInterval,
        scene: RecordingScene,
        transition: RecordingSceneTransition = .cut
    ) {
        self.time = time
        self.scene = scene
        self.transition = transition
    }
}
