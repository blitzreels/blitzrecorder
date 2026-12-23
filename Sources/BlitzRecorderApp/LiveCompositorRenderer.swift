import CoreGraphics
import CoreImage
import CoreVideo
import Metal

struct LiveCompositorImageFrame {
    let image: CIImage

    init(image: CIImage) {
        self.image = image
    }

    init(pixelBuffer: CVPixelBuffer) {
        image = CIImage(cvPixelBuffer: pixelBuffer)
    }
}

struct LiveCompositorImageRenderRequest {
    let screenFrame: LiveCompositorImageFrame?
    let cameraFrame: LiveCompositorImageFrame?
    /// Only two-camera layouts have one; the live recorder never does.
    var secondCameraFrame: LiveCompositorImageFrame? = nil
    let scene: RecordingScene
    let settings: RecordingSettings
    let backgroundPhase: Double?
    let outputBuffer: CVPixelBuffer
    var overlays: [CIImage] = []
}

final class LiveCompositorRenderer: @unchecked Sendable {
    private static let backgroundFramesPerLoop = 96

    private let ciContext: CIContext
    private let cameraPopoutRenderer: CameraPopoutRenderer
    private typealias BackgroundFrame = (style: CanvasBackgroundStyle, size: CGSize, frameIndex: Int, image: CIImage)
    private var videoLoop: CanvasVideoLoop?
    private var cachedBackground: BackgroundFrame?
    private var previousBackground: BackgroundFrame?

    private struct ShadowKey: Equatable {
        let target: CGRect
        let cornerRadius: CGFloat
    }

    /// Shadows drawn once into a buffer and reused while their source stays put. A shadow is baked when the same
    /// geometry comes twice in a row, so a camera being dragged keeps drawing it live instead of baking every frame.
    private var bakedShadows: [(key: ShadowKey, image: CIImage)] = []
    private var lastShadowKeys: [ShadowKey] = []
    private var currentShadowKeys: [ShadowKey] = []
    private let shadowPictures = IOSurfacePictureRenderer()
    private let privacyPictures = IOSurfacePictureRenderer()

    init(popoutMasks: CameraPopoutMaskCache) {
        cameraPopoutRenderer = CameraPopoutRenderer(masks: popoutMasks)
        if let metalDevice = MTLCreateSystemDefaultDevice() {
            ciContext = CIContext(mtlDevice: metalDevice, options: [.cacheIntermediates: false])
        } else {
            ciContext = CIContext(options: [.cacheIntermediates: false])
        }
    }

    func render(
        screenBuffer: CVPixelBuffer?,
        cameraBuffer: CVPixelBuffer?,
        scene: RecordingScene,
        settings: RecordingSettings,
        backgroundPhase: Double? = nil,
        to outputBuffer: CVPixelBuffer
    ) -> Bool {
        render(LiveCompositorImageRenderRequest(
            screenFrame: screenBuffer.map(LiveCompositorImageFrame.init),
            cameraFrame: cameraBuffer.map(LiveCompositorImageFrame.init),
            scene: scene,
            settings: settings,
            backgroundPhase: backgroundPhase,
            outputBuffer: outputBuffer
        ))
    }

    func render(_ request: LiveCompositorImageRenderRequest) -> Bool {
        guard request.screenFrame != nil || request.cameraFrame != nil || request.secondCameraFrame != nil
                || request.scene.pauseMessage != nil || (request.settings.launchOverlay.visible && !request.overlays.isEmpty) else {
            return false
        }

        let dimensions = ScreenCaptureGeometry.outputDimensions(for: request.settings)
        let canvasRect = CGRect(x: 0, y: 0, width: dimensions.width, height: dimensions.height)
        let geometry = SceneRenderGeometry(canvas: canvasRect, scene: request.scene, origin: .lowerLeft)
        var image = backgroundImage(
            style: request.scene.canvasBackgroundStyle,
            animationPhase: request.scene.canvasBackgroundAnimated
                && request.scene.canvasBackgroundStyle.supportsBackgroundAnimation
                ? request.backgroundPhase
                : nil,
            in: canvasRect
        )

        for overlay in request.scene.backgroundOverlays {
            let frame = backgroundImage(style: overlay.style,
                animationPhase: overlay.animated && overlay.style.supportsBackgroundAnimation ? request.backgroundPhase : nil,
                in: canvasRect)
            image = frame.settingOpacity(overlay.opacity).composited(over: image)
        }

        for placement in geometry.activePlacements {
            let opacity = request.scene.sourceOpacity(for: placement.kind.source)
            guard opacity > 0.001 else { continue }
            switch placement.kind {
            case .screen:
                guard let screenFrame = request.screenFrame else { continue }
                if request.scene.screenShadowEnabled {
                    let video = placement.videoPlacement
                    let bounds = video.visibleBounds(of: video.sourceFrame(
                        sourceAspectRatio: sourceAspectRatio(for: screenFrame.image)))
                    if !bounds.contains(canvasRect) {
                        image = cachedShadow(.init(target: bounds, cornerRadius: placement.cornerRadius))
                            .settingOpacity(opacity)
                            .composited(over: image)
                    }
                }
                image = screenImage(.init(image: screenFrame.image, placement: placement))
                .settingOpacity(opacity)
                .composited(over: image)
            case .camera:
                guard let cameraFrame = request.cameraFrame else { continue }
                let popsOut = request.scene.sceneLayout.cameraMask == .popout
                let popoutStyle = CameraPopoutStyle(.init(
                    placement: placement, headroom: request.scene.sceneLayout.cameraPopoutHeadroom
                ))
                let visibleCameraRect = geometry.visibleSourceRect(
                    for: .camera,
                    sourceAspectRatio: sourceAspectRatio(for: cameraFrame.image)
                )
                if request.scene.cameraShadowEnabled,
                   cameraIsTopRenderedLayer(in: request.scene),
                   !geometry.isVisibleSourceFullCanvas(
                       for: .camera,
                       sourceAspectRatio: sourceAspectRatio(for: cameraFrame.image)
                   ) {
                    image = cachedShadow(.init(
                        target: popsOut ? popoutStyle.panel(in: visibleCameraRect) : visibleCameraRect,
                        cornerRadius: placement.cornerRadius
                    ))
                    .settingOpacity(opacity)
                    .composited(over: image)
                }
                image = fill(
                    popsOut ? cameraPopoutRenderer.image(.init(
                        image: cameraFrame.image, style: popoutStyle
                    )) : cameraFrame.image,
                    into: placement.targetRect,
                    sourceCrop: { placement.videoPlacement.sourceCropRectangle(sourceExtent: $0) },
                    contentMode: placement.videoPlacement.contentMode,
                    cornerRadius: popsOut ? 0 : placement.cornerRadius
                )
                .settingOpacity(opacity)
                .composited(over: image)
            case .secondCamera:
                guard let secondCameraFrame = request.secondCameraFrame else { continue }
                image = fill(
                    secondCameraFrame.image,
                    into: placement.targetRect,
                    sourceCrop: { placement.videoPlacement.sourceCropRectangle(sourceExtent: $0) },
                    contentMode: placement.videoPlacement.contentMode,
                    cornerRadius: placement.cornerRadius
                )
                .settingOpacity(opacity)
                .composited(over: image)
            }
        }

        lastShadowKeys = currentShadowKeys
        currentShadowKeys = []
        if let message = request.scene.pauseMessage,
           let card = PauseCard.image(.init(message: message, canvasSize: canvasRect.size)) {
            image = card.composited(over: image)
        }
        for overlay in request.overlays { image = overlay.composited(over: image) }
        ciContext.render(
            image,
            to: request.outputBuffer,
            bounds: canvasRect,
            colorSpace: VideoColorSpace.rec709
        )
        return true
    }

    func reset() {
        cachedBackground = nil
        previousBackground = nil
        bakedShadows = []
        lastShadowKeys = []
        currentShadowKeys = []
    }

    private func sourceAspectRatio(for image: CIImage) -> CGFloat {
        let width = image.extent.width
        let height = image.extent.height
        guard width > 0, height > 0 else { return SceneLayout.cameraAspectRatio }
        return width / height
    }

    private func backgroundImage(style: CanvasBackgroundStyle, animationPhase: Double?, in canvasRect: CGRect) -> CIImage {
        if let url = style.loopVideoURL, let phase = animationPhase {
            let loop = videoLoop ?? CanvasVideoLoop()
            videoLoop = loop
            if let frame = loop.image(.init(url: url, phase: phase, canvas: canvasRect)) { return frame }
        } else {
            videoLoop = nil
        }
        let frameIndex: Int
        if let phase = animationPhase {
            let wrapped = (phase.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
            frameIndex = min(Self.backgroundFramesPerLoop - 1, Int(wrapped * Double(Self.backgroundFramesPerLoop)))
        } else {
            frameIndex = -1
        }

        if let cachedBackground,
           cachedBackground.style == style,
           cachedBackground.size == canvasRect.size,
           cachedBackground.frameIndex == frameIndex {
            return cachedBackground.image
        }

        if let previous = previousBackground, previous.style == style,
           previous.size == canvasRect.size, previous.frameIndex == frameIndex {
            swap(&cachedBackground, &previousBackground)
            return previous.image
        }

        let image: CIImage
        if frameIndex < 0 {
            image = style.appearance.ciImage(in: canvasRect)
        } else {
            image = Self.animatedBackgroundImage(
                style: style,
                frameIndex: frameIndex,
                framesPerLoop: Self.backgroundFramesPerLoop,
                canvasRect: canvasRect
            )
        }
        previousBackground = cachedBackground
        cachedBackground = (style, canvasRect.size, frameIndex, image)
        return image
    }

    private static func animatedBackgroundImage(
        style: CanvasBackgroundStyle,
        frameIndex: Int,
        framesPerLoop: Int,
        canvasRect: CGRect
    ) -> CIImage {
        let cap: CGFloat = 1280
        let longEdge = max(canvasRect.width, canvasRect.height)
        let scale = longEdge > cap ? cap / longEdge : 1
        let width = max(1, Int((canvasRect.width * scale).rounded(.up)))
        let height = max(1, Int((canvasRect.height * scale).rounded(.up)))
        let phase = Double(frameIndex) / Double(framesPerLoop)
        guard let cgImage = style.appearance.renderCGImage(pixelWidth: width, pixelHeight: height, animationPhase: phase) else {
            return CIImage(color: CIColor(cgColor: style.appearance.solidCGColor)).cropped(to: canvasRect)
        }
        return CIImage(cgImage: cgImage)
            .transformed(by: CGAffineTransform(scaleX: canvasRect.width / CGFloat(width), y: canvasRect.height / CGFloat(height)))
            .transformed(by: CGAffineTransform(translationX: canvasRect.minX, y: canvasRect.minY))
            .cropped(to: canvasRect)
    }

    private func fill(
        _ image: CIImage,
        into target: CGRect,
        sourceCrop: ((CGRect) -> CGRect),
        contentMode: VideoRenderContentMode,
        cornerRadius: CGFloat = 0
    ) -> CIImage {
        let source = image.extent
        guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else {
            return image
        }
        let sourceImage = contentMode == .aspectFill ? image.cropped(to: sourceCrop(source)) : image
        return fill(sourceImage, into: target, contentMode: contentMode, cornerRadius: cornerRadius)
    }

    private struct ScreenImageRequest {
        let image: CIImage
        let placement: SceneRenderLayerPlacement
    }

    private func screenImage(_ request: ScreenImageRequest) -> CIImage {
        let placement = request.placement
        let video = placement.videoPlacement
        guard video.contentMode == .aspectFit,
              max(video.sourceCropAmount.x, video.sourceCropAmount.y) > 0 else {
            return fill(request.image, into: placement.targetRect,
                sourceCrop: { video.sourceCropRectangle(sourceExtent: $0) },
                contentMode: video.contentMode, cornerRadius: placement.cornerRadius)
        }
        let source = request.image.extent
        guard source.width > 0, source.height > 0 else { return request.image }
        let frame = video.sourceFrame(sourceAspectRatio: source.width / source.height)
        return request.image
            .transformed(by: CGAffineTransform(translationX: -source.minX, y: -source.minY))
            .transformed(by: CGAffineTransform(scaleX: frame.width / source.width, y: frame.height / source.height))
            .transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
            .cropped(to: placement.targetRect)
            .rounded(to: video.visibleBounds(of: frame), radius: placement.cornerRadius)
    }

    private func fill(_ image: CIImage, into target: CGRect, cornerRadius: CGFloat = 0) -> CIImage {
        fill(image, into: target, contentMode: .aspectFill, cornerRadius: cornerRadius)
    }

    private func fill(
        _ image: CIImage,
        into target: CGRect,
        contentMode: VideoRenderContentMode,
        cornerRadius: CGFloat = 0
    ) -> CIImage {
        let source = image.extent
        guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else {
            return image
        }
        let scale: CGFloat
        switch contentMode {
        case .aspectFit:
            scale = min(target.width / source.width, target.height / source.height)
        case .aspectFill:
            scale = max(target.width / source.width, target.height / source.height)
        }
        let scaledWidth = source.width * scale
        let scaledHeight = source.height * scale
        let x = target.midX - scaledWidth / 2
        let y = target.midY - scaledHeight / 2
        let visible = contentMode == .aspectFit ? CGRect(x: x, y: y, width: scaledWidth, height: scaledHeight) : target
        return image
            .transformed(by: CGAffineTransform(translationX: -source.minX, y: -source.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: x, y: y))
            .cropped(to: target)
            .rounded(to: visible, radius: cornerRadius)
    }

    private func cachedShadow(_ key: ShadowKey) -> CIImage {
        currentShadowKeys.append(key)
        if let baked = bakedShadows.first(where: { $0.key == key }) { return baked.image }
        let live = shadow(for: key.target, cornerRadius: key.cornerRadius)
        guard lastShadowKeys.contains(key), let baked = bake(.init(image: live, pictures: shadowPictures)) else {
            return live
        }
        bakedShadows = Array((bakedShadows + [(key, baked)]).suffix(4))
        return baked
    }

    /// Draws a blurred privacy patch on its own. Its graph is then the same every frame, so Core Image prepares it
    /// once; inside the frame's graph it was prepared again whenever anything else moved (the cursor, a caption,
    /// a zoom), which took 15 to 40 ms of CPU a frame and made exports with a blur several times slower.
    func bakedPrivacyPatch(_ patch: CIImage) -> CIImage {
        if ProcessInfo.processInfo.environment["TMP_NO_BAKE"] != nil { return patch }
        return bake(.init(image: patch, pictures: privacyPictures)) ?? patch
    }

    private struct BakeRequest {
        let image: CIImage
        let pictures: IOSurfacePictureRenderer
    }

    /// Renders an image once into an IOSurface-backed buffer; compositing it afterwards reads that memory directly.
    private func bake(_ request: BakeRequest) -> CIImage? {
        let extent = request.image.extent.integral
        guard let buffer = request.pictures.render(.init(image: request.image, context: ciContext)) else { return nil }
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
    }

    private func shadow(for target: CGRect, cornerRadius: CGFloat) -> CIImage {
        guard target.width > 0,
              target.height > 0,
              let filter = CIFilter(name: "CIRoundedRectangleGenerator") else {
            return CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: target)
        }
        let spread = max(24, min(target.width, target.height) * 0.2)
        let shadowRect = target.insetBy(dx: -spread, dy: -spread)
        filter.setValue(CIVector(cgRect: target), forKey: "inputExtent")
        filter.setValue(max(0, cornerRadius), forKey: "inputRadius")
        filter.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 0.38), forKey: "inputColor")
        let blurredShadow = (filter.outputImage ?? CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: target))
            .cropped(to: shadowRect)
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 18])
            .transformed(by: CGAffineTransform(translationX: 0, y: -8))
            .cropped(to: shadowRect)
        return shadowOutsideSource(
            blurredShadow,
            target: target,
            shadowRect: shadowRect,
            cornerRadius: cornerRadius
        )
    }

    private func shadowOutsideSource(
        _ shadow: CIImage,
        target: CGRect,
        shadowRect: CGRect,
        cornerRadius: CGFloat
    ) -> CIImage {
        guard let clipFilter = CIFilter(name: "CIRoundedRectangleGenerator") else {
            return shadow
        }
        clipFilter.setValue(CIVector(cgRect: target), forKey: "inputExtent")
        clipFilter.setValue(max(0, cornerRadius), forKey: "inputRadius")
        clipFilter.setValue(CIColor(red: 1, green: 1, blue: 1, alpha: 1), forKey: "inputColor")

        let outsideMask = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1)).cropped(to: shadowRect)
        let insideMask = (clipFilter.outputImage ?? CIImage(color: .clear)).cropped(to: shadowRect)
        let mask = outsideMask
            .applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: insideMask])
            .cropped(to: shadowRect)
        let transparent = CIImage(color: .clear).cropped(to: shadowRect)
        return shadow.applyingFilter(
            "CIBlendWithAlphaMask",
            parameters: [
                kCIInputBackgroundImageKey: transparent,
                kCIInputMaskImageKey: mask
            ]
        )
        .cropped(to: shadowRect)
    }

    private func cameraIsTopRenderedLayer(in scene: RecordingScene) -> Bool {
        scene.sceneLayout.layerOrder.last(where: { layer in
            switch layer {
            case .screen:
                return scene.renderedSources.contains(.screen)
            case .camera:
                return scene.renderedSources.contains(.camera)
            case .secondCamera:
                return false
            }
        }) == .camera
    }

}

private extension CIImage {
    func settingOpacity(_ opacity: CGFloat) -> CIImage {
        let opacity = min(1, max(0, opacity))
        guard opacity < 0.999 else { return self }
        return applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)
            ]
        )
    }
}

extension CIImage {
    func rounded(to rect: CGRect, radius: CGFloat) -> CIImage {
        guard radius > 0,
              let filter = CIFilter(name: "CIRoundedRectangleGenerator") else {
            return self
        }
        filter.setValue(CIVector(cgRect: rect), forKey: "inputExtent")
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(CIColor.white, forKey: "inputColor")
        guard let mask = filter.outputImage?.cropped(to: rect) else {
            return self
        }
        return applyingFilter(
            "CIBlendWithAlphaMask",
            parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: mask
            ]
        )
        .cropped(to: rect)
    }
}
