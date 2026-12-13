import AppKit
import AVFoundation
import QuartzCore
import SwiftUI

struct EditorDisplayLinkRequest {
    let isAttachedToWindow: Bool
    let isPlaying: Bool
}

enum EditorDisplayLinkPolicy {
    static func shouldRun(_ request: EditorDisplayLinkRequest) -> Bool {
        request.isAttachedToWindow && request.isPlaying
    }
}

private struct EditorSourceCropCanvasFrameRequest {
    let scene: RecordingScene
    let aspectRatios: [SceneLayerKind: CGFloat]
}

@MainActor
struct EditorCompositedPlayer: NSViewRepresentable {
    let controller: EditorPlaybackController
    let renderSize: CGSize
    let previewSceneRevision: Int
    let cropDraft: EditorSourceCropDraft?

    func makeNSView(context: Context) -> EditorCompositedPlayerView {
        let view = EditorCompositedPlayerView()
        view.controller = controller
        view.cropDraft = cropDraft
        view.configure(renderSize: renderSize)
        return view
    }

    func updateNSView(_ nsView: EditorCompositedPlayerView, context: Context) {
        nsView.controller = controller
        nsView.previewSceneRevision = previewSceneRevision
        nsView.cropDraft = cropDraft
        nsView.configure(renderSize: renderSize)
        nsView.refresh()
        nsView.synchronizeDisplayLink()
    }

    static func dismantleNSView(_ nsView: EditorCompositedPlayerView, coordinator: ()) {
        nsView.teardown()
    }
}

@MainActor
final class EditorCompositedPlayerView: NSView {
    private let canvasLayer = CALayer()
    private let backgroundLayer = CALayer()
    private let clickLayer = CALayer()
    private let cursorLayer = CALayer()

    private final class SourceLayers {
        let clip = CALayer()
        let shadowHost = CALayer()
        private(set) var playerLayer = AVPlayerLayer()
        private let pictureMask = CALayer()
        /// Where the picture is drawn in `clip`; the player layer is larger when the picture fills part of its frame.
        private(set) var contentFrame = CGRect.zero

        /// A player layer handed another player can stay black, as a multicam tile does when it switches cameras,
        /// so a new player gets a new layer in the same place.
        func show(_ player: AVPlayer, actions: [String: CAAction]) {
            guard playerLayer.player !== player else { return }
            let fresh = AVPlayerLayer(player: player)
            fresh.actions = actions
            fresh.videoGravity = playerLayer.videoGravity
            fresh.frame = playerLayer.frame
            fresh.mask = playerLayer.mask
            playerLayer.mask = nil
            playerLayer.player = nil
            clip.replaceSublayer(playerLayer, with: fresh)
            playerLayer = fresh
        }

        struct Placement {
            let contentFrame: CGRect
            let recordedContentRect: CGRect?
            let actions: [String: CAAction]
        }

        func place(_ placement: Placement) {
            contentFrame = placement.contentFrame
            let fullFrame = ScreenContentRegion.fullFrame(.init(
                contentFrame: placement.contentFrame,
                normalizedRect: placement.recordedContentRect
            ))
            playerLayer.frame = fullFrame
            guard placement.recordedContentRect != nil else {
                playerLayer.mask = nil
                return
            }
            pictureMask.actions = placement.actions
            pictureMask.backgroundColor = CGColor(gray: 0, alpha: 1)
            pictureMask.frame = placement.contentFrame.offsetBy(dx: -fullFrame.minX, dy: -fullFrame.minY)
            playerLayer.mask = pictureMask
        }
    }

    private struct RenderState: Equatable {
        let scene: RecordingScene
        let canvasFrame: CGRect
        let renderSize: CGSize
        let backingScaleFactor: CGFloat
        let aspectRatios: [SceneLayerKind: CGFloat]
        let hiddenKinds: Set<SceneLayerKind>
        let croppingKind: SceneLayerKind?
        let screenPlayer: ObjectIdentifier?
        let cameraPlayer: ObjectIdentifier?
    }

    private var privacyLayers: [UUID: CALayer] = [:]
    private struct PrivacyLayerLook: Equatable {
        let frame: CGRect
        let style: PrivacyMask.Style
        let blurRadius: CGFloat
    }
    private var privacyLayerLooks: [UUID: PrivacyLayerLook] = [:]
    private var textLayers: [UUID: CALayer] = [:]
    private let captionLayer = CALayer()
    private var renderedCaptionRequest: CaptionRenderRequest?
    private var renderedTextRequests: [UUID: TimelineOverlayImageRequest] = [:]
    private struct TextRenderState: Equatable {
        let overlays: [TextOverlay]
        let opacities: [Float]
        let canvasSize: CGSize
        let renderSize: CGSize
    }
    private var renderedTextState: TextRenderState?
    private var sourceLayers: [SceneLayerKind: SourceLayers] = [:]
    private var renderedState: RenderState?
    private var renderSize: CGSize = .zero
    private struct BackgroundKey: Equatable {
        let style: CanvasBackgroundStyle
        let width: Int
        let height: Int
    }
    private var backgroundOverlays: [(key: BackgroundKey, layer: CALayer)] = []
    private var renderedBackgroundKey: BackgroundKey?
    private var requestedBackgroundKey: BackgroundKey?
    private static let backgroundRenderQueue = DispatchQueue(label: "blitzrecorder.editor-background", qos: .userInitiated)
    var previewSceneRevision = 0
    var cropDraft: EditorSourceCropDraft?

    weak var controller: EditorPlaybackController?
    private var displayLink: CADisplayLink?

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        canvasLayer.isGeometryFlipped = true
        canvasLayer.masksToBounds = false
        canvasLayer.actions = disabledActions
        backgroundLayer.actions = disabledActions
        backgroundLayer.contentsGravity = .resize
        backgroundLayer.masksToBounds = true
        canvasLayer.addSublayer(backgroundLayer)
        layer?.addSublayer(canvasLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var disabledActions: [String: any CAAction] {
        ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "path": NSNull()]
    }

    func configure(renderSize: CGSize) {
        guard self.renderSize != renderSize else { return }
        self.renderSize = renderSize
        needsLayout = true
    }

    func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func synchronizeDisplayLink() {
        let shouldRun = EditorDisplayLinkPolicy.shouldRun(EditorDisplayLinkRequest(
            isAttachedToWindow: window != nil,
            isPlaying: controller?.isPlaying == true
        ))
        if shouldRun {
            startDisplayLink()
        } else {
            stopDisplayLink()
        }
    }

    @objc private func tick() {
        refresh()
        synchronizeDisplayLink()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        synchronizeDisplayLink()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        renderedState = nil
        refresh()
    }

    private func aspectFitCanvasFrame() -> CGRect {
        guard renderSize.width > 0, renderSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / renderSize.width, bounds.height / renderSize.height)
        let size = CGSize(width: renderSize.width * scale, height: renderSize.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private struct CaptionRefresh {
        let time: Double
        let canvasSize: CGSize
    }

    private func refreshCaptions(_ request: CaptionRefresh) {
        guard let controller else { return }
        let renderRequest = controller.captionTimeline.cue(at: request.time).map {
            CaptionRenderRequest(.init(cue: $0, track: controller.edits.captions, canvasSize: renderSize))
        }
        performWithoutUIAnimation {
            guard let renderRequest else {
                captionLayer.isHidden = true
                renderedCaptionRequest = nil
                return
            }
            if captionLayer.superlayer == nil {
                captionLayer.actions = disabledActions
                captionLayer.zPosition = 110
                canvasLayer.addSublayer(captionLayer)
            }
            guard let sprite = CaptionRenderer.sprite(renderRequest) else {
                captionLayer.isHidden = true
                return
            }
            captionLayer.isHidden = false
            if renderedCaptionRequest != renderRequest {
                captionLayer.contents = sprite.image
                renderedCaptionRequest = renderRequest
            }
            captionLayer.frame = sprite.frame.applying(.init(
                scaleX: request.canvasSize.width / renderSize.width,
                y: request.canvasSize.height / renderSize.height))
        }
    }

    func refresh() {
        guard let controller, controller.isReady, renderSize.width > 0, renderSize.height > 0 else { return }
        controller.updateCameraPopoutPreview(isCropping: cropDraft?.kind == .camera)
        let time = controller.displayTime()
        defer { refreshPrivacyMasks(time: time) }
        guard let playbackScene = controller.scene(at: time) else { return }
        let scene = cropDraft?.scene ?? playbackScene
        let aspectRatios = controller.sourceAspectRatios(for: scene)
        let canvasFrame = cameraCropCanvasFrame(.init(
            scene: scene,
            aspectRatios: aspectRatios
        ))
        guard canvasFrame.width > 0 else { return }
        let hidden = controller.hiddenKinds
        let state = RenderState(
            scene: scene,
            canvasFrame: canvasFrame,
            renderSize: renderSize,
            backingScaleFactor: window?.backingScaleFactor ?? 2,
            aspectRatios: aspectRatios,
            hiddenKinds: hidden,
            croppingKind: cropDraft?.kind,
            screenPlayer: controller.videoPlayer(for: .screen, scene: scene).map(ObjectIdentifier.init),
            cameraPlayer: controller.videoPlayer(for: .camera, scene: scene).map(ObjectIdentifier.init)
        )
        refreshCaptions(.init(time: time, canvasSize: canvasFrame.size))
        let visibleOverlays = controller.edits.textOverlays.filter { $0.isVisible(at: time) }
        let textState = TextRenderState(overlays: visibleOverlays,
            opacities: visibleOverlays.map { Float($0.opacity(at: time)) },
            canvasSize: canvasFrame.size, renderSize: renderSize)
        if renderedTextState != textState {
            performWithoutUIAnimation {
                let visibleIDs = Set(visibleOverlays.map(\.id))
                for id in Array(textLayers.keys) where !visibleIDs.contains(id) {
                    textLayers.removeValue(forKey: id)?.removeFromSuperlayer()
                    renderedTextRequests.removeValue(forKey: id)
                }
                for (index, overlay) in visibleOverlays.enumerated() {
                    let textLayer = textLayers[overlay.id] ?? CALayer()
                    if textLayers[overlay.id] == nil {
                        textLayer.actions = disabledActions
                        textLayer.zPosition = 100
                        textLayers[overlay.id] = textLayer
                        canvasLayer.addSublayer(textLayer)
                    }
                    let request = TimelineOverlayImageRequest(overlay: overlay, size: renderSize)
                    guard let sprite = TimelineOverlayRenderer.sprite(request) else {
                        textLayer.contents = nil
                        renderedTextRequests.removeValue(forKey: overlay.id)
                        continue
                    }
                    textLayer.frame = sprite.frame.applying(.init(
                        scaleX: canvasFrame.width / renderSize.width, y: canvasFrame.height / renderSize.height))
                    if renderedTextRequests[overlay.id] != request {
                        textLayer.contents = sprite.image
                        renderedTextRequests[overlay.id] = request
                    }
                    textLayer.opacity = textState.opacities[index]
                }
                renderedTextState = textState
            }
        }
        defer {
            if let layers = sourceLayers[.screen],
               let sample = controller.cursorTrack.sample(.init(time: time, style: controller.edits.cursorStyle, timeMap: controller.timeMap)) {
                let request = CursorPresentationRenderer.Request(
                    sample: sample, style: controller.edits.cursorStyle,
                    sourceFrame: CGRect(origin: .zero, size: layers.contentFrame.size))
                let pointer = CursorPresentationRenderer.sprite(request)
                let click = CursorPresentationRenderer.clickSprite(request)
                performWithoutUIAnimation {
                    cursorLayer.isHidden = pointer == nil
                    if let pointer {
                        cursorLayer.contents = pointer.image
                        cursorLayer.frame = pointer.lowerLeftFrame(in: layers.contentFrame)
                    }
                    clickLayer.isHidden = click == nil
                    if let click {
                        clickLayer.contents = click.image
                        clickLayer.frame = click.lowerLeftFrame(in: layers.contentFrame)
                    }
                }
            } else if !cursorLayer.isHidden || !clickLayer.isHidden {
                performWithoutUIAnimation {
                    cursorLayer.isHidden = true
                    clickLayer.isHidden = true
                }
            }
        }
        guard renderedState != state else { return }
        let scale = canvasFrame.width / renderSize.width
        let geometry = SceneRenderGeometry(
            canvas: CGRect(origin: .zero, size: renderSize),
            scene: scene,
            origin: .upperLeft
        )
        let activeOrder = geometry.activeLayerOrder.filter { !hidden.contains($0) }

        performWithoutUIAnimation {
            canvasLayer.frame = canvasFrame
            canvasLayer.bounds = CGRect(origin: .zero, size: canvasFrame.size)
            updateBackground(scene: scene, canvasSize: canvasFrame.size)

            for kind in SceneLayerKind.allCases {
                guard let player = controller.videoPlayer(for: kind, scene: scene) else {
                    sourceLayers[kind]?.shadowHost.isHidden = true
                    continue
                }
                let layers = sourceLayers[kind] ?? makeSourceLayers(for: kind, player: player)
                layers.show(player, actions: disabledActions)
                guard let zIndex = activeOrder.firstIndex(of: kind) else {
                    layers.shadowHost.isHidden = true
                    continue
                }
                layers.shadowHost.isHidden = false
                layers.shadowHost.zPosition = CGFloat(zIndex + 1)
                layers.shadowHost.opacity = Float(scene.sourceOpacity(for: kind.source))
                layoutSource(
                    kind: kind,
                    layers: layers,
                    geometry: geometry,
                    aspectRatios: aspectRatios,
                    scale: scale,
                    scene: scene,
                    isCropEditing: kind == cropDraft?.kind
                )
            }
        }
        renderedState = state
    }

    private func refreshPrivacyMasks(time: Double) {
        guard let controller else { return }
        var masks = controller.edits.screenMasks(at: time)
        if let draft = controller.privacyMaskPreview {
            masks.removeAll { $0.id == draft.id }
            masks.append(draft)
        }
        masks = masks.filter { $0.isVisible(at: time) }
        let ids = Set(masks.map(\.id))
        performWithoutUIAnimation {
            for id in Array(privacyLayers.keys) where !ids.contains(id) {
                privacyLayers.removeValue(forKey: id)?.removeFromSuperlayer()
                privacyLayerLooks.removeValue(forKey: id)
            }
            for mask in masks {
                guard let source = sourceLayers[mask.source] else { continue }
                let layer = privacyLayers[mask.id] ?? CALayer()
                if layer.superlayer !== source.clip {
                    layer.removeFromSuperlayer()
                    layer.actions = disabledActions
                    layer.zPosition = 200
                    layer.masksToBounds = true
                    source.clip.addSublayer(layer)
                    privacyLayers[mask.id] = layer
                }
                let frame = source.contentFrame
                let look = PrivacyLayerLook(
                    frame: CGRect(x: frame.minX + mask.frame.minX * frame.width,
                                  y: frame.minY + (1 - mask.frame.maxY) * frame.height,
                                  width: mask.frame.width * frame.width, height: mask.frame.height * frame.height),
                    style: mask.style,
                    blurRadius: max(12, frame.width * 0.025)
                )
                let previous = privacyLayerLooks[mask.id]
                guard previous != look else { continue }
                privacyLayerLooks[mask.id] = look
                layer.frame = look.frame
                if let part = mask.browserPart {
                    ChromeToolbarRendering.configure(.init(layer: layer, part: part))
                    continue
                }
                guard previous?.style != look.style || previous?.blurRadius != look.blurRadius else { continue }
                if mask.style == .cover {
                    layer.backgroundFilters = nil
                    layer.backgroundColor = NSColor.black.cgColor
                } else {
                    let filter = CIFilter(name: "CIGaussianBlur")
                    filter?.setValue(look.blurRadius, forKey: kCIInputRadiusKey)
                    layer.backgroundFilters = filter.map { [$0] }
                    layer.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor
                }
            }
        }
    }

    private func cameraCropCanvasFrame(_ request: EditorSourceCropCanvasFrameRequest) -> CGRect {
        guard let cropDraft,
              let sourceAspectRatio = request.aspectRatios[cropDraft.kind],
              let presentation = EditorSourceCropPresentation.make(.init(
                kind: cropDraft.kind,
                containerSize: bounds.size,
                renderSize: renderSize,
                scene: request.scene,
                sourceAspectRatio: sourceAspectRatio
              )) else {
            return aspectFitCanvasFrame()
        }
        return presentation.canvasFrame
    }

    private func makeSourceLayers(for kind: SceneLayerKind, player: AVPlayer) -> SourceLayers {
        let layers = SourceLayers()
        layers.shadowHost.actions = disabledActions
        layers.shadowHost.masksToBounds = false
        layers.clip.actions = disabledActions
        layers.clip.isGeometryFlipped = true
        layers.clip.masksToBounds = true
        layers.playerLayer.actions = disabledActions
        layers.playerLayer.videoGravity = .resize
        layers.playerLayer.player = player
        layers.clip.addSublayer(layers.playerLayer)
        if kind == .screen {
            clickLayer.zPosition = 201
            cursorLayer.zPosition = 202
            clickLayer.actions = disabledActions
            layers.clip.addSublayer(clickLayer)
            cursorLayer.actions = disabledActions
            cursorLayer.contentsGravity = .resize
            layers.clip.addSublayer(cursorLayer)
        }
        layers.shadowHost.addSublayer(layers.clip)
        canvasLayer.addSublayer(layers.shadowHost)
        sourceLayers[kind] = layers
        return layers
    }

    private func layoutSource(
        kind: SceneLayerKind,
        layers: SourceLayers,
        geometry: SceneRenderGeometry,
        aspectRatios: [SceneLayerKind: CGFloat],
        scale: CGFloat,
        scene: RecordingScene,
        isCropEditing: Bool
    ) {
        let targetRect = geometry.targetRect(for: kind)
        let aspect = aspectRatios[kind] ?? (targetRect.height > 0 ? targetRect.width / targetRect.height : 1)
        let recordedContentRect = kind == .screen ? scene.screenSourceGeometry.recordedContentRect : nil
        if isCropEditing {
            let sourceFrame = geometry.cropSourceFrame(for: kind, sourceAspectRatio: aspect)
            let displayedFrame = CGRect(
                x: sourceFrame.minX * scale,
                y: sourceFrame.minY * scale,
                width: sourceFrame.width * scale,
                height: sourceFrame.height * scale
            )
            layers.shadowHost.frame = displayedFrame
            layers.shadowHost.shadowOpacity = 0
            layers.clip.frame = CGRect(origin: .zero, size: displayedFrame.size)
            layers.clip.cornerRadius = 0
            layers.place(.init(
                contentFrame: layers.clip.bounds,
                recordedContentRect: recordedContentRect,
                actions: disabledActions
            ))
            return
        }
        let sourceFrame = geometry.sourceFrame(
            for: kind,
            sourceAspectRatio: aspect,
            sourceCropAmount: scene.sourceCropAmount(for: kind),
            // `clip` is flipped back to y-up so video draws upright, so the picture is placed y-up too,
            // like the recording compositor and the pop-out mask; the top-left geometry would flip it again.
            sourceCropPosition: geometry.origin.cropPosition(scene.sourceCropPosition(for: kind))
        )
        let radius = geometry.sourceCornerRadius(for: kind) * scale

        let visible = geometry.videoPlacement(for: kind).visibleBounds(of: sourceFrame)
        let clipFrame = CGRect(
            x: visible.minX * scale,
            y: (targetRect.minY + (targetRect.maxY - visible.maxY)) * scale,
            width: visible.width * scale,
            height: visible.height * scale
        )
        layers.shadowHost.frame = clipFrame
        layers.clip.frame = CGRect(origin: .zero, size: clipFrame.size)
        let popsOut = kind == .camera && scene.sceneLayout.cameraMask == .popout
        layers.clip.cornerRadius = popsOut ? 0 : radius
        layers.place(.init(
            contentFrame: CGRect(
                x: (sourceFrame.minX - visible.minX) * scale,
                y: (sourceFrame.minY - visible.minY) * scale,
                width: sourceFrame.width * scale,
                height: sourceFrame.height * scale
            ),
            recordedContentRect: recordedContentRect,
            actions: disabledActions
        ))

        let shadowEnabled = kind == .screen ? scene.screenShadowEnabled : scene.cameraShadowEnabled
        if shadowEnabled {
            layers.shadowHost.shadowColor = CGColor(gray: 0, alpha: 1)
            layers.shadowHost.shadowRadius = 18 * scale
            layers.shadowHost.shadowOffset = CGSize(width: 0, height: 8 * scale)
            layers.shadowHost.shadowOpacity = 0.38
            var shadowRect = CGRect(origin: .zero, size: clipFrame.size)
            if popsOut {
                let headroom = scene.sceneLayout.cameraPopoutHeadroom
                shadowRect.origin.y = shadowRect.height * headroom
                shadowRect.size.height *= 1 - headroom
            }
            layers.shadowHost.shadowPath = CGPath(
                roundedRect: shadowRect,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
        } else {
            layers.shadowHost.shadowOpacity = 0
        }
    }

    private func updateBackground(scene: RecordingScene, canvasSize: CGSize) {
        backgroundLayer.frame = CGRect(origin: .zero, size: canvasSize)
        let appearance = scene.canvasBackgroundStyle.appearance
        backgroundLayer.backgroundColor = appearance.solidCGColor
        let scaleFactor = window?.backingScaleFactor ?? 2
        let width = Int((canvasSize.width * scaleFactor).rounded(.up))
        let height = Int((canvasSize.height * scaleFactor).rounded(.up))
        guard width > 0, height > 0 else { return }
        let key = BackgroundKey(style: scene.canvasBackgroundStyle, width: width, height: height)
        while backgroundOverlays.count > scene.backgroundOverlays.count {
            let last = backgroundOverlays.removeLast()
            if last.key == key {
                backgroundLayer.contents = last.layer.contents
                renderedBackgroundKey = key
            }
            last.layer.removeFromSuperlayer()
        }
        for (index, overlay) in scene.backgroundOverlays.enumerated() {
            let overlayKey = BackgroundKey(style: overlay.style, width: width, height: height)
            if index == backgroundOverlays.count || backgroundOverlays[index].key != overlayKey {
                while backgroundOverlays.count > index {
                    backgroundOverlays.removeLast().layer.removeFromSuperlayer()
                }
                let layer = CALayer()
                layer.actions = disabledActions
                layer.backgroundColor = overlay.style.appearance.solidCGColor
                layer.contents = overlay.style.appearance.renderCGImage(pixelWidth: width, pixelHeight: height)
                canvasLayer.insertSublayer(layer, above: backgroundOverlays.last?.layer ?? backgroundLayer)
                backgroundOverlays.append((overlayKey, layer))
            }
            let layer = backgroundOverlays[index].layer
            layer.frame = backgroundLayer.frame
            layer.opacity = Float(overlay.opacity)
        }
        guard renderedBackgroundKey != key else {
            // Back at the size already drawn: a render for another size still running must not land.
            requestedBackgroundKey = nil
            return
        }
        guard requestedBackgroundKey != key else { return }
        guard let rendered = renderedBackgroundKey, rendered.style == key.style else {
            backgroundLayer.contents = appearance.renderCGImage(pixelWidth: width, pixelHeight: height)
            renderedBackgroundKey = key
            requestedBackgroundKey = nil
            return
        }
        // Only the size changed: the current picture stretches until the new one is drawn off the main thread,
        // and a live resize draws once, when it ends.
        guard !inLiveResize else { return }
        requestedBackgroundKey = key
        Self.backgroundRenderQueue.async { [weak self] in
            let image = appearance.renderCGImage(pixelWidth: width, pixelHeight: height)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.requestedBackgroundKey == key else { return }
                    performWithoutUIAnimation { self.backgroundLayer.contents = image }
                    self.renderedBackgroundKey = key
                    self.requestedBackgroundKey = nil
                }
            }
        }
    }

    func teardown() {
        stopDisplayLink()
        renderedState = nil
        for textLayer in textLayers.values { textLayer.removeFromSuperlayer() }
        textLayers.removeAll()
        renderedTextRequests.removeAll()
        renderedTextState = nil
        clickLayer.contents = nil
        cursorLayer.contents = nil
        for layers in sourceLayers.values {
            layers.playerLayer.player = nil
        }
    }
}
