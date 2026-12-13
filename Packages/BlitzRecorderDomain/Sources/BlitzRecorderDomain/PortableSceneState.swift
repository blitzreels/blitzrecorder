import Foundation

/// Visual layer role in a composited BlitzRecorder scene.
public enum PortableLayerKind: String, Codable, Equatable, Hashable, Sendable {
    case screen
    case camera
    case secondCamera
}

/// How source video fills its assigned scene slot.
public enum PortableContentMode: String, Codable, Equatable, Sendable {
    case fit
    case fill
}

/// Platform-agnostic canvas backdrop descriptor shared across Metal (macOS) and wgpu (Windows/Linux).
public enum PortableBackgroundStyle: String, Codable, Equatable, Sendable {
    case black
    case darkSlate
    case emeraldMesh
    case midnight
    case obsidian
}

public struct StudioRenderSettings: Codable, Equatable, Sendable {
    public var exportFps: Int
    public var exportHeight: Int
    public var zoomScale: Double
    public var autoZoom: Bool
    public var camExposure: Double
    public var camContrast: Double
    public var camSaturation: Double
    public var camWarmth: Double
}

public struct PortableSceneSnapshot: Codable, Equatable, Sendable {
    public var canvasWidth: Int
    public var canvasHeight: Int
    public var layerOrder: [PortableLayerKind]
    public var screenEnabled: Bool
    public var cameraEnabled: Bool
    public var secondCameraEnabled: Bool
    public var screenFrame: NormalizedRect
    public var cameraFrame: NormalizedRect
    public var secondCameraFrame: NormalizedRect?
    public var cameraShape: PortableCameraShape
    public var screenContentMode: PortableContentMode
    public var cameraContentMode: PortableContentMode
    public var screenCropAmount: DomainPoint
    public var screenCropPosition: DomainPoint
    public var cameraCropAmount: DomainPoint
    public var cameraCropPosition: DomainPoint
    public var secondCameraCropAmount: DomainPoint?
    public var secondCameraCropPosition: DomainPoint?
    public var backgroundStyle: PortableBackgroundStyle
    public var backgroundAnimated: Bool
    public var canvasPadding: Double
    public var screenCornerRadius: Double
    public var screenShadowEnabled: Bool
    public var cameraCornerRadius: Double
    public var cameraShadowEnabled: Bool
    public var screenOpacity: Double
    public var cameraOpacity: Double
    public var secondCameraOpacity: Double
    public var renderSettings: StudioRenderSettings?

    public init(
        canvasWidth: Int = PortableSceneLayout.defaultCanvasWidth,
        canvasHeight: Int = PortableSceneLayout.defaultCanvasHeight,
        layerOrder: [PortableLayerKind] = [.screen, .camera],
        screenEnabled: Bool = true,
        cameraEnabled: Bool = true,
        secondCameraEnabled: Bool = false,
        screenFrame: NormalizedRect = .full,
        cameraFrame: NormalizedRect = .cameraPip,
        secondCameraFrame: NormalizedRect? = nil,
        cameraShape: PortableCameraShape = .rectangle,
        screenContentMode: PortableContentMode = .fit,
        cameraContentMode: PortableContentMode = .fill,
        screenCropAmount: DomainPoint = .zero,
        screenCropPosition: DomainPoint = .zero,
        cameraCropAmount: DomainPoint = .zero,
        cameraCropPosition: DomainPoint = .zero,
        secondCameraCropAmount: DomainPoint? = nil,
        secondCameraCropPosition: DomainPoint? = nil,
        backgroundStyle: PortableBackgroundStyle = .emeraldMesh,
        backgroundAnimated: Bool = true,
        canvasPadding: Double = 0.04,
        screenCornerRadius: Double = 18,
        screenShadowEnabled: Bool = true,
        cameraCornerRadius: Double = 22,
        cameraShadowEnabled: Bool = true,
        screenOpacity: Double = 1.0,
        cameraOpacity: Double = 1.0,
        secondCameraOpacity: Double = 1.0
    ) {
        self.canvasWidth = max(2, canvasWidth)
        self.canvasHeight = max(2, canvasHeight)
        self.layerOrder = layerOrder
        self.screenEnabled = screenEnabled
        self.cameraEnabled = cameraEnabled
        self.secondCameraEnabled = secondCameraEnabled
        self.screenFrame = screenFrame
        self.cameraFrame = cameraFrame
        self.secondCameraFrame = secondCameraFrame
        self.cameraShape = cameraShape
        self.screenContentMode = screenContentMode
        self.cameraContentMode = cameraContentMode
        self.screenCropAmount = screenCropAmount
        self.screenCropPosition = screenCropPosition
        self.cameraCropAmount = cameraCropAmount
        self.cameraCropPosition = cameraCropPosition
        self.secondCameraCropAmount = secondCameraCropAmount
        self.secondCameraCropPosition = secondCameraCropPosition
        self.backgroundStyle = backgroundStyle
        self.backgroundAnimated = backgroundAnimated
        self.canvasPadding = min(0.25, max(0, canvasPadding))
        self.screenCornerRadius = max(0, screenCornerRadius)
        self.screenShadowEnabled = screenShadowEnabled
        self.cameraCornerRadius = max(0, cameraCornerRadius)
        self.cameraShadowEnabled = cameraShadowEnabled
        self.screenOpacity = min(1, max(0, screenOpacity))
        self.cameraOpacity = min(1, max(0, cameraOpacity))
        self.secondCameraOpacity = min(1, max(0, secondCameraOpacity))
    }

    /// Standard presets matching BlitzRecorder Studio.
    public static let screenWithCameraPip = PortableSceneSnapshot()

    public static let sideBySide = PortableSceneSnapshot(
        screenFrame: NormalizedRect(x: 0.0, y: 0.0, width: 0.66, height: 1.0),
        cameraFrame: NormalizedRect(x: 0.68, y: 0.0, width: 0.32, height: 1.0),
        cameraShape: .rectangle,
        canvasPadding: 0.035
    )

    public static let verticalShorts = PortableSceneSnapshot(
        canvasWidth: 1080,
        canvasHeight: 1920,
        screenFrame: NormalizedRect(x: 0.0, y: 0.0, width: 1.0, height: 0.52),
        cameraFrame: NormalizedRect(x: 0.0, y: 0.54, width: 1.0, height: 0.46),
        cameraShape: .rectangle,
        canvasPadding: 0.03
    )

    public static let cameraOnly = PortableSceneSnapshot(
        layerOrder: [.camera],
        screenEnabled: false,
        cameraEnabled: true,
        cameraFrame: .full,
        cameraShape: .rectangle,
        canvasPadding: 0.0,
        cameraCornerRadius: 0,
        cameraShadowEnabled: false
    )

    public init(portableLayout layout: PortableSceneLayout) {
        self.init(
            canvasWidth: layout.canvasWidth,
            canvasHeight: layout.canvasHeight,
            layerOrder: layout.camera != nil ? [.screen, .camera] : [.screen],
            screenEnabled: true,
            cameraEnabled: layout.camera != nil,
            screenFrame: layout.screen,
            cameraFrame: layout.camera ?? .cameraPip,
            cameraShape: layout.cameraShape
        )
    }

    public var portableLayout: PortableSceneLayout {
        PortableSceneLayout(
            canvasWidth: canvasWidth,
            canvasHeight: canvasHeight,
            screen: screenFrame,
            camera: cameraEnabled ? cameraFrame : nil,
            cameraShape: cameraShape
        )
    }

    public func interpolated(to other: PortableSceneSnapshot, progress: Double) -> PortableSceneSnapshot {
        let t = min(1, max(0, progress))
        let eased = t * t * (3 - 2 * t)
        var result = t < 0.5 ? self : other
        result.screenFrame = DomainRect(screenFrame).interpolated(to: DomainRect(other.screenFrame), progress: eased).normalizedRect
        result.cameraFrame = DomainRect(cameraFrame).interpolated(to: DomainRect(other.cameraFrame), progress: eased).normalizedRect
        result.canvasPadding = canvasPadding + (other.canvasPadding - canvasPadding) * eased
        result.screenCornerRadius = screenCornerRadius + (other.screenCornerRadius - screenCornerRadius) * eased
        result.cameraCornerRadius = cameraCornerRadius + (other.cameraCornerRadius - cameraCornerRadius) * eased
        result.screenOpacity = screenOpacity + (other.screenOpacity - screenOpacity) * eased
        result.cameraOpacity = cameraOpacity + (other.cameraOpacity - cameraOpacity) * eased
        result.screenCropAmount = screenCropAmount.interpolated(to: other.screenCropAmount, progress: eased)
        result.screenCropPosition = screenCropPosition.interpolated(to: other.screenCropPosition, progress: eased)
        result.cameraCropAmount = cameraCropAmount.interpolated(to: other.cameraCropAmount, progress: eased)
        result.cameraCropPosition = cameraCropPosition.interpolated(to: other.cameraCropPosition, progress: eased)
        return result
    }
}

/// Resolved draw command for one layer in a GPU compositor (Metal or wgpu).
public struct PortableRenderLayer: Codable, Equatable, Sendable {
    public var kind: PortableLayerKind
    public var normalizedTarget: DomainRect
    public var pixelTarget: DomainRect
    public var sourceUV: DomainRect
    public var cornerRadiusPixels: Double
    public var isCircular: Bool
    public var shadowEnabled: Bool
    public var opacity: Double

    public init(
        kind: PortableLayerKind,
        normalizedTarget: DomainRect,
        pixelTarget: DomainRect,
        sourceUV: DomainRect,
        cornerRadiusPixels: Double,
        isCircular: Bool,
        shadowEnabled: Bool,
        opacity: Double
    ) {
        self.kind = kind
        self.normalizedTarget = normalizedTarget
        self.pixelTarget = pixelTarget
        self.sourceUV = sourceUV
        self.cornerRadiusPixels = cornerRadiusPixels
        self.isCircular = isCircular
        self.shadowEnabled = shadowEnabled
        self.opacity = opacity
    }
}

/// Deterministic render scene produced by `PortableSceneResolver` for cross-platform GPU compositors.
public struct PortableRenderScene: Codable, Equatable, Sendable {
    public var canvasWidth: Int
    public var canvasHeight: Int
    public var origin: DomainCanvasOrigin
    public var backgroundStyle: PortableBackgroundStyle
    public var backgroundAnimated: Bool
    public var layers: [PortableRenderLayer]

    public init(
        canvasWidth: Int,
        canvasHeight: Int,
        origin: DomainCanvasOrigin,
        backgroundStyle: PortableBackgroundStyle,
        backgroundAnimated: Bool,
        layers: [PortableRenderLayer]
    ) {
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.origin = origin
        self.backgroundStyle = backgroundStyle
        self.backgroundAnimated = backgroundAnimated
        self.layers = layers
    }
}

/// Resolves a `PortableSceneSnapshot` into exact normalized & pixel layer placements for any GPU backend.
public enum PortableSceneResolver: Sendable {
    public static func resolve(
        scene: PortableSceneSnapshot,
        sourceAspects: [PortableLayerKind: Double] = [:],
        origin: DomainCanvasOrigin = .upperLeft
    ) -> PortableRenderScene {
        let canvasSize = DomainSize(width: Double(scene.canvasWidth), height: Double(scene.canvasHeight))
        let padX = scene.canvasPadding
        let padY = scene.canvasPadding
        let usable = DomainRect(x: padX, y: padY, width: max(0.01, 1.0 - padX * 2), height: max(0.01, 1.0 - padY * 2))

        var ordered = scene.layerOrder
        if scene.secondCameraEnabled, scene.secondCameraFrame != nil, !ordered.contains(.secondCamera) {
            if let camIdx = ordered.firstIndex(of: .camera) {
                ordered.insert(.secondCamera, at: camIdx + 1)
            } else {
                ordered.append(.secondCamera)
            }
        }

        var resolvedLayers: [PortableRenderLayer] = []

        for kind in ordered {
            guard isLayerActive(kind, in: scene) else { continue }
            let opacity = layerOpacity(kind, in: scene)
            guard opacity > 0.001 else { continue }

            let raw = rawNormalizedFrame(kind, in: scene)
            let isFloatingCamera = kind == .camera && !raw.isAlmostFullCanvas && scene.screenEnabled

            // Screen and tiled layouts respect canvas padding; floating PiP stays inside padded bounds.
            let paddedRect = DomainRect(
                x: usable.x + raw.x * usable.width,
                y: usable.y + raw.y * usable.height,
                width: raw.width * usable.width,
                height: raw.height * usable.height
            )

            var pixelTarget = paddedRect.resolved(in: canvasSize, origin: origin)
            let contentMode: PortableContentMode = (kind == .screen) ? scene.screenContentMode : scene.cameraContentMode
            let sourceAspect = sourceAspects[kind] ?? pixelTarget.aspectRatio
            let isCircular = (kind == .camera) && scene.cameraShape == .circle

            if isCircular {
                let side = min(pixelTarget.width, pixelTarget.height)
                pixelTarget = DomainRect(
                    x: pixelTarget.midX - side * 0.5,
                    y: pixelTarget.midY - side * 0.5,
                    width: side,
                    height: side
                )
            } else if contentMode == .fit, sourceAspect > 0 {
                pixelTarget = pixelTarget.aspectFitted(sourceAspectRatio: sourceAspect)
            }

            let cropAmount: DomainPoint
            let cropPosition: DomainPoint
            switch kind {
            case .screen:
                (cropAmount, cropPosition) = (scene.screenCropAmount, scene.screenCropPosition)
            case .camera:
                (cropAmount, cropPosition) = (scene.cameraCropAmount, scene.cameraCropPosition)
            case .secondCamera:
                cropAmount = scene.secondCameraCropAmount ?? scene.cameraCropAmount
                cropPosition = scene.secondCameraCropPosition ?? scene.cameraCropPosition
            }
            let sourceUV = DomainRect.sourceUVRect(
                sourceAspectRatio: sourceAspect,
                targetAspectRatio: pixelTarget.aspectRatio,
                fill: contentMode == .fill || isCircular,
                cropAmount: cropAmount,
                cropPosition: cropPosition
            )

            let normalizedTarget = DomainRect(
                x: pixelTarget.x / canvasSize.width,
                y: (origin == .upperLeft
                    ? pixelTarget.y
                    : canvasSize.height - pixelTarget.maxY) / canvasSize.height,
                width: pixelTarget.width / canvasSize.width,
                height: pixelTarget.height / canvasSize.height
            )

            let baseRadius: Double = (kind == .screen) ? scene.screenCornerRadius : scene.cameraCornerRadius
            let cornerRadius: Double
            if isCircular {
                cornerRadius = min(pixelTarget.width, pixelTarget.height) * 0.5
            } else if normalizedTarget.isAlmostFullCanvas && !isFloatingCamera {
                cornerRadius = 0
            } else {
                cornerRadius = min(baseRadius, min(pixelTarget.width, pixelTarget.height) * 0.5)
            }

            let shadowEnabled = (kind == .screen) ? scene.screenShadowEnabled : scene.cameraShadowEnabled

            resolvedLayers.append(PortableRenderLayer(
                kind: kind,
                normalizedTarget: normalizedTarget,
                pixelTarget: pixelTarget,
                sourceUV: sourceUV,
                cornerRadiusPixels: cornerRadius,
                isCircular: isCircular,
                shadowEnabled: shadowEnabled,
                opacity: opacity
            ))
        }

        return PortableRenderScene(
            canvasWidth: scene.canvasWidth,
            canvasHeight: scene.canvasHeight,
            origin: origin,
            backgroundStyle: scene.backgroundStyle,
            backgroundAnimated: scene.backgroundAnimated,
            layers: resolvedLayers
        )
    }

    private static func isLayerActive(_ kind: PortableLayerKind, in scene: PortableSceneSnapshot) -> Bool {
        switch kind {
        case .screen: return scene.screenEnabled
        case .camera: return scene.cameraEnabled
        case .secondCamera: return scene.secondCameraEnabled && scene.secondCameraFrame != nil
        }
    }

    private static func layerOpacity(_ kind: PortableLayerKind, in scene: PortableSceneSnapshot) -> Double {
        switch kind {
        case .screen: return scene.screenOpacity
        case .camera: return scene.cameraOpacity
        case .secondCamera: return scene.secondCameraOpacity
        }
    }

    private static func rawNormalizedFrame(_ kind: PortableLayerKind, in scene: PortableSceneSnapshot) -> DomainRect {
        switch kind {
        case .screen: return DomainRect(scene.screenFrame)
        case .camera: return DomainRect(scene.cameraFrame)
        case .secondCamera: return DomainRect(scene.secondCameraFrame ?? .cameraPip)
        }
    }
}
