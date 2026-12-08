import CoreGraphics

struct SceneRenderGeometry {
    let canvas: CGRect
    let scene: RecordingScene
    let origin: SceneCanvasOrigin

    var activePlacements: [SceneRenderLayerPlacement] {
        placementPolicy.activePlacements
    }

    var activeItems: [ResolvedSceneLayoutItem] {
        placementPolicy.activeItems
    }

    var activeLayerOrder: [SceneLayerKind] {
        activePlacements.map(\.kind)
    }

    func targetRect(for kind: SceneLayerKind) -> CGRect {
        placementPolicy.targetRect(for: kind)
    }

    func visibleSourceRect(for kind: SceneLayerKind, sourceAspectRatio: CGFloat?) -> CGRect {
        guard let sourceAspectRatio, sourceAspectRatio > 0 else {
            return targetRect(for: kind)
        }
        switch kind {
        case .screen:
            guard videoPlacement(for: .screen).contentMode == .aspectFit else {
                return targetRect(for: .screen)
            }
            return sourceFrame(for: .screen, sourceAspectRatio: sourceAspectRatio)
        case .camera:
            guard scene.cameraContentMode == .fit else {
                return targetRect(for: .camera)
            }
            return sourceFrame(
                for: .camera,
                sourceAspectRatio: sourceAspectRatio,
                sourceCropAmount: .zero,
                sourceCropPosition: .zero
            )
        case .secondCamera:
            guard scene.cameraContentMode == .fit else {
                return targetRect(for: .secondCamera)
            }
            return sourceFrame(
                for: .secondCamera,
                sourceAspectRatio: sourceAspectRatio,
                sourceCropAmount: .zero,
                sourceCropPosition: .zero
            )
        }
    }

    func normalizedFrame(for kind: SceneLayerKind) -> CGRect {
        placementPolicy.normalizedFrame(for: kind)
    }

    func videoPlacement(for kind: SceneLayerKind) -> VideoRenderPlacement {
        placementPolicy.videoPlacement(for: kind)
    }

    func sourceCornerRadius(for kind: SceneLayerKind) -> CGFloat {
        placementPolicy.cornerRadius(for: kind)
    }

    var rendersCircularCamera: Bool {
        placementPolicy.rendersCircularCamera
    }

    var cameraFloats: Bool {
        placementPolicy.cameraFloats
    }

    func isFullCanvasFrame(for kind: SceneLayerKind) -> Bool {
        normalizedFrame(for: kind).isAlmostFullCanvasFrame
    }

    func isVisibleSourceFullCanvas(for kind: SceneLayerKind, sourceAspectRatio: CGFloat?) -> Bool {
        visibleSourceRect(for: kind, sourceAspectRatio: sourceAspectRatio)
            .standardized
            .isAlmostEqual(to: canvas.standardized)
    }

    func isFullCanvasWidth(for kind: SceneLayerKind) -> Bool {
        normalizedFrame(for: kind).isAlmostFullCanvasWidth
    }

    func sourceFrame(
        for kind: SceneLayerKind,
        sourceAspectRatio: CGFloat,
        sourceCropAmount: CGPoint? = nil,
        sourceCropPosition: CGPoint? = nil
    ) -> CGRect {
        videoPlacement(
            for: kind,
            sourceCropAmount: sourceCropAmount,
            sourceCropPosition: sourceCropPosition
        )
        .sourceFrame(sourceAspectRatio: sourceAspectRatio)
    }

    func sourceCropRectangle(for kind: SceneLayerKind, sourceExtent: CGRect) -> CGRect {
        videoPlacement(for: kind).sourceCropRectangle(sourceExtent: sourceExtent)
    }

    struct CropRequest {
        let kind: SceneLayerKind
        let sourceAspectRatio: CGFloat
        let sourceCropAmount: CGPoint
        let sourceCropPosition: CGPoint
    }

    func cropSourceFrame(for kind: SceneLayerKind, sourceAspectRatio: CGFloat) -> CGRect {
        sourceFrame(
            for: kind,
            sourceAspectRatio: sourceAspectRatio,
            sourceCropAmount: .zero,
            sourceCropPosition: .zero
        )
    }

    func cropFrame(_ request: CropRequest) -> CGRect {
        SourceCropGeometry.cropRectangle(
            source: cropSourceFrame(for: request.kind, sourceAspectRatio: request.sourceAspectRatio),
            target: targetRect(for: request.kind),
            sourceCropAmount: request.sourceCropAmount,
            sourceCropPosition: origin.cropPosition(request.sourceCropPosition)
        )
    }

    func cameraCropSourceFrame(sourceAspectRatio: CGFloat) -> CGRect {
        cropSourceFrame(for: .camera, sourceAspectRatio: sourceAspectRatio)
    }

    func cameraCropFrame(
        sourceAspectRatio: CGFloat,
        sourceCropAmount: CGPoint,
        sourceCropPosition: CGPoint
    ) -> CGRect {
        cropFrame(.init(kind: .camera, sourceAspectRatio: sourceAspectRatio,
                        sourceCropAmount: sourceCropAmount, sourceCropPosition: sourceCropPosition))
    }

    func baseCameraCropFrame(sourceAspectRatio: CGFloat) -> CGRect {
        cameraCropFrame(
            sourceAspectRatio: sourceAspectRatio,
            sourceCropAmount: .zero,
            sourceCropPosition: .zero
        )
    }

    private func videoPlacement(
        for kind: SceneLayerKind,
        sourceCropAmount: CGPoint?,
        sourceCropPosition: CGPoint?
    ) -> VideoRenderPlacement {
        placementPolicy.videoPlacement(
            for: kind,
            sourceCropAmount: sourceCropAmount,
            sourceCropPosition: sourceCropPosition
        )
    }

    private var placementPolicy: SceneRenderPlacementPolicy {
        SceneRenderPlacementPolicy(canvas: canvas, scene: scene, origin: origin)
    }
}

extension CGRect {
    var isAlmostFullCanvasFrame: Bool {
        abs(minX) <= 0.0001
            && abs(minY) <= 0.0001
            && abs(width - 1) <= 0.0001
            && abs(height - 1) <= 0.0001
    }

    var isAlmostFullCanvasWidth: Bool {
        abs(minX) <= 0.0001 && abs(width - 1) <= 0.0001
    }

    func liesMostlyInside(_ other: CGRect) -> Bool {
        let frame = standardized
        let overlap = frame.intersection(other.standardized)
        let area = frame.width * frame.height
        return !overlap.isNull && area > 0 && overlap.width * overlap.height > area * 0.5
    }
}

private extension CGRect {
    func isAlmostEqual(to other: CGRect) -> Bool {
        abs(minX - other.minX) <= 0.0001
            && abs(minY - other.minY) <= 0.0001
            && abs(width - other.width) <= 0.0001
            && abs(height - other.height) <= 0.0001
    }
}
