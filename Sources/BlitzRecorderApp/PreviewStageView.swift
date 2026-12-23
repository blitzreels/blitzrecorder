import AppKit
import AVFoundation
import QuartzCore

@MainActor
final class PreviewStageView: NSView {
    struct BackgroundRenderKey: Equatable {
        let style: CanvasBackgroundStyle
        let width: Int
        let height: Int
    }

    let screenPreview = ScreenPreviewView()
    let cameraPreview = CameraPreviewView()
    /// The second camera of two-camera layouts. It shares Camera 1's style and is not edited on the stage.
    let secondCameraPreview = CameraPreviewView()
    let cameraShadowLayer = CALayer()
    let canvasShadowLayer = CALayer()
    private var accentObserver: NSObjectProtocol?
    let screenShadowLayer = CALayer()
    let canvasBackgroundLayer = CALayer()
    var renderedBackgroundKey: BackgroundRenderKey?
    var requestedBackgroundKey: BackgroundRenderKey?
    var cachedRenderGeometry: (request: PreviewStageLayout.RenderRequest, value: SceneRenderGeometry)?
    var cachedCameraCropGeometry: (request: PreviewStageLayout.RenderRequest, aspect: CGFloat, value: LayerCropGeometry)?
    var cachedScreenCropSourceFrame: (request: PreviewStageLayout.RenderRequest, aspect: CGFloat, value: CGRect)?
    var cachedCameraFillFlags: (fullscreen: Bool, fullWidth: Bool, circle: Bool, floating: Bool)?
    var lastLayoutPassKey: PreviewStagePassKeys.LayoutPassKey?
    var lastScreenShapeKey: PreviewStagePassKeys.SourceShapeKey?
    var lastCameraShapeKey: PreviewStagePassKeys.SourceShapeKey?
    var lastScreenMaskKey: PreviewStagePassKeys.CanvasMaskKey?
    var lastCameraMaskKey: PreviewStagePassKeys.CanvasMaskKey?
    var lastSelectionOverlayKey: PreviewStagePassKeys.SelectionOverlayKey?
    var lastOutlineOverlayKey: PreviewStagePassKeys.OutlineOverlayKey?
    var lastLayerOrder: [SceneLayerKind]?

    typealias LayoutPassKey = PreviewStagePassKeys.LayoutPassKey
    typealias SourceShapeKey = PreviewStagePassKeys.SourceShapeKey
    typealias SelectionOverlayKey = PreviewStagePassKeys.SelectionOverlayKey
    typealias OutlineOverlayKey = PreviewStagePassKeys.OutlineOverlayKey
    typealias CanvasMaskKey = PreviewStagePassKeys.CanvasMaskKey

    var backgroundRenderTimer: Timer?
    var backgroundVideoLoop: CanvasVideoLoop?
    var backgroundAnimationTimer: Timer?
    let backgroundAnimationQueue = DispatchQueue(label: "blitzrecorder.preview-background", qos: .userInitiated)
    var backgroundAnimationStart: CFTimeInterval = 0
    var isRenderingAnimatedFrame = false
    /// Off the studio page the stage stays mounted but hidden; its animated background pauses then.
    var isStudioOnScreen = true {
        didSet {
            guard oldValue != isStudioOnScreen else { return }
            if !isStudioOnScreen {
                inspectionOrigin = nil
                dragMode = nil
                discardCursorRects()
            }
            syncPointerTracking()
            window?.invalidateCursorRects(for: self)
            updateBackgroundAnimation()
        }
    }
    private var occlusionObserver: NSObjectProtocol?
    let safeZoneOverlay = SafeZoneOverlayView()
    let launchCard = LaunchCardView()
    let pauseCard = PauseCardView()
    /// The "Be right back" scene's message, or nil in every other scene.
    var pauseMessage: String? {
        didSet {
            guard oldValue != pauseMessage else { return }
            pauseCard.message = pauseMessage
        }
    }
    let selectionOverlay = SceneSelectionOverlayView()
    let outlineOverlay = SourceOutlineView()
    let screenCanvasMask = CAShapeLayer()
    let cameraCanvasMask = CAShapeLayer()
    var canvasFrame = NSRect.zero {
        didSet {
            guard oldValue != canvasFrame else { return }
            onCanvasFrameChanged?(canvasFrame)
        }
    }
    var lastDragCursorKind: DragMode.Kind?
    var isApplyingLocalDragFrame = false
    var dragMode: DragMode? {
        didSet {
            if dragMode == nil {
                lastDragCursorKind = nil
            }
        }
    }
    var sceneID: UUID? {
        didSet {
            guard oldValue != sceneID else { return }
            cancelCanvasInteraction()
        }
    }
    var trackingArea: NSTrackingArea?
    /// The camera the canvas crop edits: Camera 1 (`.camera`) or Camera 2 (`.secondCamera`).
    var cameraCropLayer: SceneLayerKind = .camera
    var cameraCropDraftAmount: CGPoint?
    var cameraCropDraftPosition: CGPoint?
    var screenCropDraft: CGRect?
    let resizeHandleOutset: CGFloat = 14
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var selectedLayer: SceneLayerKind = .camera {
        didSet {
            guard oldValue != selectedLayer else { return }
            updateSelectionOverlay()
            invalidateResizeCursorRects()
        }
    }
    var allowsLayerInteraction: Bool = true {
        didSet {
            guard oldValue != allowsLayerInteraction else { return }
            if !allowsLayerInteraction {
                dragMode = nil
                if isStudioOnScreen { NSCursor.arrow.set() }
            }
            updateSelectionOverlay()
            invalidateResizeCursorRects()
        }
    }
    var allowsCameraCropInteraction: Bool = true {
        didSet {
            guard oldValue != allowsCameraCropInteraction else { return }
            if !allowsCameraCropInteraction {
                dragMode = nil
                isCameraCropEditingEnabled = false
                cameraCropDraftAmount = nil
                cameraCropDraftPosition = nil
                if isStudioOnScreen { NSCursor.arrow.set() }
            }
            updateSelectionOverlay()
            invalidateResizeCursorRects()
        }
    }
    var onLayerFrameChanged: ((SceneLayerKind, CGRect) -> Void)?
    var onSceneLayoutChanged: ((SceneLayout) -> Void)?
    var onSceneLayoutEditingEnded: ((SceneLayout) -> Void)?
    var onLayerResizeEnded: ((SceneLayerKind) -> Void)?
    var inspectionOrigin: CGPoint?
    var onInspectSelection: (() -> Void)?
    var onLayerSelected: ((SceneLayerKind) -> Void)?
    var onBackgroundSelected: (() -> Void)?
    var onCropToolbarFrameChanged: ((CGRect?) -> Void)?
    var onScreenLayerFrameChanged: ((CGRect?) -> Void)?
    var onCanvasFrameChanged: ((CGRect) -> Void)?
    var onCameraCropChanged: ((CameraCropChange) -> Void)?
    var onScreenCropChanged: ((CGRect?) -> Void)?
    var onScreenCropPanRequested: (() -> Void)?
    var renderedCanvasAspectRatio: CGFloat {
        guard canvasFrame.height > 0 else { return 0 }
        return canvasFrame.width / canvasFrame.height
    }
    var cropToolbarFrame: CGRect? {
        didSet {
            guard oldValue != cropToolbarFrame else { return }
            onCropToolbarFrameChanged?(cropToolbarFrame)
        }
    }
    var screenLayerFrame: CGRect? {
        didSet {
            guard oldValue != screenLayerFrame else { return }
            onScreenLayerFrameChanged?(screenLayerFrame)
        }
    }

    var isCameraCropEditingEnabled: Bool = false {
        didSet {
            guard oldValue != isCameraCropEditingEnabled else { return }
            syncPreviewCrop()
            relayoutCanvasImmediately()
        }
    }

    var isScreenCropEditingEnabled: Bool = false {
        didSet {
            guard oldValue != isScreenCropEditingEnabled else { return }
            relayoutCanvasImmediately()
        }
    }

    var captureLayout: CaptureLayout = .vertical {
        didSet {
            guard oldValue != captureLayout else { return }
            cancelCanvasInteraction()
            safeZoneOverlay.captureLayout = captureLayout
            updateSafeZoneOverlayVisibility()
            relayoutCanvasImmediately()
        }
    }

    var screenSourceAspectRatio: CGFloat = SceneLayout.defaultScreenAspectRatio {
        didSet {
            if oldValue != screenSourceAspectRatio {
                layoutLog.notice("preview screen aspect \(oldValue, format: .fixed(precision: 4)) -> \(self.screenSourceAspectRatio, format: .fixed(precision: 4))")
                needsLayout = true
                needsDisplay = true
            }
        }
    }

    private var lastLiveFrameAspectTime: CFTimeInterval = 0
    private var liveFrameAspect = AspectRatioStabilizer()
    static let liveFrameAspectHold: CFTimeInterval = 0.5

    func applyLiveFrameAspectRatio(_ aspectRatio: CGFloat) {
        if CACurrentMediaTime() - lastLiveFrameAspectTime > Self.liveFrameAspectHold { liveFrameAspect.reset() }
        lastLiveFrameAspectTime = CACurrentMediaTime()
        screenSourceAspectRatio = liveFrameAspect.feed(aspectRatio)
    }

    func applySettingsAspectRatio(_ aspectRatio: CGFloat) {
        guard CACurrentMediaTime() - lastLiveFrameAspectTime > Self.liveFrameAspectHold else { return }
        screenSourceAspectRatio = aspectRatio
    }

    var screenFillsSceneFrame = false {
        didSet {
            if oldValue != screenFillsSceneFrame {
                needsLayout = true
                needsDisplay = true
            }
        }
    }

    var screenCrop: CGRect? {
        didSet {
            guard oldValue != screenCrop else { return }
            if !isScreenCropEditingEnabled {
                screenCropDraft = screenCrop
            }
            updateSelectionOverlay()
        }
    }

    var cameraCropAmount: CGPoint = .zero {
        didSet {
            guard oldValue != cameraCropAmount else { return }
            if !isCropEditing(.camera) {
                cameraPreview.sourceCropAmount = cameraCropAmount
            }
            updateSelectionOverlay()
        }
    }

    var cameraCropPosition: CGPoint = .zero {
        didSet {
            guard oldValue != cameraCropPosition else { return }
            if !isCropEditing(.camera) {
                cameraPreview.sourceCropPosition = cameraCropPosition
            }
            updateSelectionOverlay()
        }
    }

    var secondCameraCropAmount: CGPoint = .zero {
        didSet {
            guard oldValue != secondCameraCropAmount else { return }
            syncPreviewCrop()
            updateSelectionOverlay()
        }
    }

    var secondCameraCropPosition: CGPoint = .zero {
        didSet {
            guard oldValue != secondCameraCropPosition else { return }
            syncPreviewCrop()
            updateSelectionOverlay()
        }
    }

    var canvasBackgroundStyle: CanvasBackgroundStyle = .black {
        didSet {
            guard oldValue != canvasBackgroundStyle else { return }
            invalidateCanvasBackgroundRender()
            if oldValue.loopVideoURL != nil || canvasBackgroundStyle.loopVideoURL != nil {
                backgroundAnimationTimer?.invalidate()
                backgroundAnimationTimer = nil
                backgroundVideoLoop = nil
                updateBackgroundAnimation()
            } else {
                refreshCanvasBackground()
            }
        }
    }

    var canvasBackgroundAnimated: Bool = false {
        didSet {
            guard oldValue != canvasBackgroundAnimated else { return }
            invalidateCanvasBackgroundRender()
            updateBackgroundAnimation()
        }
    }

    var isBackgroundLayerSelected: Bool = false {
        didSet {
            guard oldValue != isBackgroundLayerSelected else { return }
            updateCanvasSelectionAffordance()
            updateSelectionOverlay()
        }
    }

    var canvasPadding: CGFloat = 0 {
        didSet {
            guard oldValue != canvasPadding else { return }
            relayoutCanvasImmediately()
        }
    }

    var screenContentMode: CameraContentMode = .fill {
        didSet {
            guard oldValue != screenContentMode else { return }
            relayoutCanvasImmediately()
        }
    }

    var cameraContentMode: CameraContentMode = .fill {
        didSet {
            guard oldValue != cameraContentMode else { return }
            cameraPreview.contentMode = cameraContentMode.renderContentMode
            relayoutCanvasImmediately()
        }
    }

    var cameraFramePadding: CGFloat = 0 {
        didSet {
            guard oldValue != cameraFramePadding else { return }
            relayoutCanvasImmediately()
        }
    }

    var cameraShadowEnabled: Bool = false {
        didSet {
            guard oldValue != cameraShadowEnabled else { return }
            relayoutCanvasImmediately()
        }
    }

    var screenCornerRadius: CGFloat = 0 {
        didSet {
            guard oldValue != screenCornerRadius else { return }
            relayoutCanvasImmediately()
        }
    }

    var screenShadowEnabled: Bool = false {
        didSet {
            guard oldValue != screenShadowEnabled else { return }
            relayoutCanvasImmediately()
        }
    }

    var cameraCornerRadius: CGFloat = SceneLayoutProjection.defaultCameraCornerRadius {
        didSet {
            guard oldValue != cameraCornerRadius else { return }
            relayoutCanvasImmediately()
        }
    }

    var showsRuleOfThirdsOverlay: Bool = false {
        didSet {
            guard oldValue != showsRuleOfThirdsOverlay else { return }
            safeZoneOverlay.showsRuleOfThirdsOverlay = showsRuleOfThirdsOverlay
            updateSafeZoneOverlayVisibility()
            safeZoneOverlay.needsDisplay = true
        }
    }

    var socialSafeZoneOverlay: SocialVideoSafeZone = .none {
        didSet {
            guard oldValue != socialSafeZoneOverlay else { return }
            safeZoneOverlay.socialSafeZoneOverlay = socialSafeZoneOverlay
            updateSafeZoneOverlayVisibility()
            safeZoneOverlay.needsDisplay = true
        }
    }

    var enabledSources: Set<CaptureSource> = [] {
        didSet {
            guard oldValue != enabledSources else { return }
            if let dragMode, !enabledSources.contains(dragMode.layer.source) {
                cancelCanvasInteraction()
            }
            if !enabledSources.contains(selectedLayer.source),
               let firstLayer = SceneLayoutProjection.topLayer(in: sceneLayout, enabledSources: enabledSources) {
                selectedLayer = firstLayer
            }
            needsLayout = true
            invalidateResizeCursorRects()
        }
    }

    var fillsCanvasWhenOnlyVideoSource = false {
        didSet {
            guard oldValue != fillsCanvasWhenOnlyVideoSource else { return }
            relayoutCanvasImmediately()
        }
    }

    var sceneLayout = SceneLayout() {
        didSet {
            guard oldValue != sceneLayout else { return }
            if oldValue.layerOrder != sceneLayout.layerOrder { applyLayerOrder() }
            guard !isApplyingLocalDragFrame else { return }
            relayoutCanvasImmediately()
        }
    }

    static let canvasCornerRadius: CGFloat = 12

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear
        layer?.masksToBounds = true

        canvasBackgroundLayer.backgroundColor = canvasBackgroundStyle.appearance.solidCGColor
        canvasBackgroundLayer.contentsGravity = .resize
        canvasBackgroundLayer.zPosition = -1
        canvasBackgroundLayer.cornerRadius = Self.canvasCornerRadius
        canvasBackgroundLayer.cornerCurve = .continuous
        canvasBackgroundLayer.masksToBounds = true
        canvasBackgroundLayer.borderWidth = 1
        canvasShadowLayer.zPosition = -2
        canvasShadowLayer.shadowColor = NSColor.black.cgColor
        canvasShadowLayer.shadowRadius = 20
        canvasShadowLayer.shadowOffset = CGSize(width: 0, height: -8)
        canvasShadowLayer.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "shadowPath": NSNull()]
        layer?.addSublayer(canvasShadowLayer)
        accentObserver = NotificationCenter.default.addObserver(
            forName: .blitzAccentChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyChromeAppearance()
                self.selectionOverlay.needsDisplay = true
                self.outlineOverlay.needsDisplay = true
                self.safeZoneOverlay.needsDisplay = true
                self.needsDisplay = true
            }
        }
        canvasBackgroundLayer.actions = [
            "frame": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull(),
            "borderColor": NSNull(),
            "borderWidth": NSNull(),
            "cornerRadius": NSNull()
        ]
        layer?.addSublayer(canvasBackgroundLayer)
        cameraShadowLayer.actions = [
            "frame": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "shadowPath": NSNull(),
            "shadowOpacity": NSNull()
        ]
        cameraShadowLayer.shadowColor = NSColor.black.cgColor
        cameraShadowLayer.shadowRadius = 18
        cameraShadowLayer.shadowOffset = CGSize(width: 0, height: -8)
        cameraShadowLayer.shadowOpacity = 0
        layer?.addSublayer(cameraShadowLayer)
        screenShadowLayer.actions = cameraShadowLayer.actions
        screenShadowLayer.shadowColor = NSColor.black.cgColor
        screenShadowLayer.shadowRadius = 28
        screenShadowLayer.shadowOffset = CGSize(width: 0, height: -12)
        screenShadowLayer.shadowOpacity = 0
        layer?.addSublayer(screenShadowLayer)

        screenPreview.translatesAutoresizingMaskIntoConstraints = true
        cameraPreview.translatesAutoresizingMaskIntoConstraints = true
        secondCameraPreview.translatesAutoresizingMaskIntoConstraints = true
        secondCameraPreview.isHidden = true
        safeZoneOverlay.translatesAutoresizingMaskIntoConstraints = true
        selectionOverlay.translatesAutoresizingMaskIntoConstraints = true
        outlineOverlay.translatesAutoresizingMaskIntoConstraints = true
        safeZoneOverlay.wantsLayer = true
        safeZoneOverlay.showsRuleOfThirdsOverlay = showsRuleOfThirdsOverlay
        safeZoneOverlay.captureLayout = captureLayout
        safeZoneOverlay.socialSafeZoneOverlay = socialSafeZoneOverlay
        selectionOverlay.wantsLayer = true
        addSubview(screenPreview)
        addSubview(cameraPreview)
        addSubview(secondCameraPreview)
        pauseCard.translatesAutoresizingMaskIntoConstraints = true
        addSubview(pauseCard)
        addSubview(launchCard)
        addSubview(outlineOverlay)
        addSubview(safeZoneOverlay)
        addSubview(selectionOverlay)

        let noActions: [String: any CAAction] = [
            "path": NSNull(),
            "frame": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull()
        ]
        screenCanvasMask.actions = noActions
        screenCanvasMask.fillColor = NSColor.white.cgColor
        cameraCanvasMask.actions = noActions
        cameraCanvasMask.fillColor = NSColor.white.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyChromeAppearance()
    }

    /// Layer colors are CGColors, which do not follow the appearance on their own.
    func applyChromeAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvasShadowLayer.shadowOpacity = isDark ? 0.4 : 0.12
        CATransaction.commit()
        updateCanvasSelectionAffordance()
    }

    func resolvedCGColor(_ color: NSColor) -> CGColor {
        var resolved = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()

        let key = layoutPassKey()
        if let previous = lastLayoutPassKey, previous != key {
            layoutLog.notice("preview relayout changed=\(LayoutPassKeyDiff.changedFields(.init(previous: previous, next: key)), privacy: .public)")
        }
        if skipsUnchangedLayoutPass(key) { return }
        lastLayoutPassKey = key

        performWithoutUIAnimation {
            canvasFrame = fittedCropEditingCanvas(
                in: bounds.insetBy(dx: resizeHandleOutset + 12, dy: resizeHandleOutset + 12)
            )
            canvasBackgroundLayer.frame = canvasFrame
            canvasShadowLayer.frame = canvasFrame
            canvasShadowLayer.shadowPath = CGPath(
                roundedRect: CGRect(origin: .zero, size: canvasFrame.size),
                cornerWidth: Self.canvasCornerRadius, cornerHeight: Self.canvasCornerRadius, transform: nil
            )
            refreshCanvasBackground()
            applyLayerOrder()
            applySceneFrames()
        }
        if canvasBackgroundAnimated {
            updateBackgroundAnimation()
        }
        invalidateResizeCursorRects()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        refreshCanvasBackground()
        invalidateResizeCursorRects()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyChromeAppearance()
        observeWindowOcclusion()
        updateBackgroundAnimation()
    }

    private func observeWindowOcclusion() {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = window.map { window in
            NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateBackgroundAnimation() }
            }
        }
    }
}
