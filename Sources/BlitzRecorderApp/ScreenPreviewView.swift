import AppKit
import CoreImage
import AVFoundation
import QuartzCore

final class ScreenPreviewView: NSView {
    private let imageLayer = CALayer()
    private let toolbarLayers = ChromePrivacy.Part.allCases.map { _ in CALayer() }
    private var toolbar = ChromePrivacy()
    private var chromeSource: ScreenSourceBinding?
    private var chromeCrop = ChromePrivacy.fullFrame
    private var checkedHeightAt = 0.0

    func configureChromePrivacy(_ settings: RecordingSettings) {
        chromeSource = settings.chromePrivacy.enabled && settings.screenSourceBinding?.isChromeWindow == true
            ? settings.screenSourceBinding : nil
        chromeCrop = settings.screenCrop ?? ChromePrivacy.fullFrame
        toolbar = ChromePrivacy(options: settings.chromePrivacy)
        updateToolbar()
    }

    private func updateToolbar() {
        checkedHeightAt = CACurrentMediaTime()
        let previous = toolbar.samples.last
        let size = chromeSource?.chromeWindowSize
        toolbar.record(.init(time: 0, height: chromeSource == nil ? 0 : size?.height ?? 480,
                             crop: chromeCrop, width: size?.width))
        if previous != toolbar.samples.last { syncLayerFrames() }
    }
    private var sampleBufferLayer: AVSampleBufferDisplayLayer?
    private let unavailableOverlay = PreviewUnavailableOverlay(kind: .screen)
    private var pendingStill: (@MainActor (CGImage?) -> Void)?
    private var isPaused = false
    /// Every screen picture this view receives, for BlitzRecorder Camera.
    var onLivePicture: ((CIImage) -> Void)?
    var displaysLocalFrames = true

    /// Frames are arriving, so a still can come from the next one instead of a new screen capture.
    var showsLiveFrames: Bool { sampleBufferLayer != nil && !isPaused }

    var hasPreviewContent: Bool { sampleBufferLayer != nil || imageLayer.contents != nil }
    var messageFrameForTesting: CGRect { unavailableOverlay.convert(unavailableOverlay.messageFrameForTesting, to: self) }
    var messageBackgroundFrameForTesting: CGRect { unavailableOverlay.frame }
    var isUnavailableOverlayHiddenForTesting: Bool { unavailableOverlay.isHidden }

    init() {
        super.init(frame: .zero)
        installPreviewBaseLayers(.init(imageLayer: imageLayer, overlay: unavailableOverlay, masksToBounds: false))
        for row in toolbarLayers {
            row.masksToBounds = true
            row.zPosition = 1
            row.isHidden = true
            layer?.addSublayer(row)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        syncLayerFrames()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncLayerFrames()
    }

    override func setBoundsSize(_ newSize: NSSize) {
        super.setBoundsSize(newSize)
        syncLayerFrames()
    }

    private func syncLayerFrames() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        sampleBufferLayer?.frame = bounds
        let masks = toolbar.masks(at: 0)
        for (index, row) in toolbarLayers.enumerated() {
            row.isHidden = index >= masks.count
            guard !row.isHidden, let part = masks[index].browserPart else { continue }
            let frame = masks[index].frame
            row.frame = CGRect(x: frame.minX * bounds.width, y: (1 - frame.maxY) * bounds.height,
                               width: frame.width * bounds.width, height: frame.height * bounds.height)
            ChromeToolbarRendering.configure(.init(layer: row, part: part))
        }
        CATransaction.commit()
    }

    /// The next frame as a small picture. Requests waiting together all get that frame: the scene strip and the
    /// inspector ask for pictures at the same moments.
    func requestStillFrame(_ handler: @escaping @MainActor (CGImage?) -> Void) {
        if let waiting = pendingStill {
            pendingStill = { image in
                waiting(image)
                handler(image)
            }
        } else {
            pendingStill = handler
        }
    }

    func setImage(_ image: CGImage) {
        sampleBufferLayer?.removeFromSuperlayer()
        sampleBufferLayer = nil
        hideUnavailableOverlay()
        imageLayer.contents = image
    }

    func enqueuePreviewSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        if chromeSource != nil, CACurrentMediaTime() - checkedHeightAt > 0.1 { updateToolbar() }
        if let onLivePicture, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            onLivePicture(protectedImage(buffer))
        }
        imageLayer.contents = nil
        if sampleBufferLayer == nil {
            let layer = AVSampleBufferDisplayLayer.previewDisplayLayer(backgroundColor: NSColor.clear.cgColor)
            sampleBufferLayer = layer
            self.layer?.insertSublayer(layer, at: 0)
            syncLayerFrames()
        }
        if displaysLocalFrames { sampleBufferLayer?.enqueuePreviewFrame(sampleBuffer) }
        isPaused = false
        hideUnavailableOverlay()
        deliverStill(sampleBuffer)
    }

    private func protectedImage(_ buffer: CVPixelBuffer) -> CIImage {
        let image = CIImage(cvPixelBuffer: buffer)
        let masks = toolbar.masks(at: 0)
        guard !masks.isEmpty else { return image }
        return PrivacyMaskRenderer.render(.init(image: image, masks: masks, source: .screen, time: 0, bake: { $0 }))
    }

    private func deliverStill(_ sampleBuffer: CMSampleBuffer) {
        guard let handler = pendingStill, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        pendingStill = nil
        StillImageRenderer.renderOffMain(.init(
            still: .init(image: protectedImage(pixels), maxSize: CGSize(width: 480, height: 300)),
            completion: handler
        ))
    }

    func setMessage(_ message: String) {
        sampleBufferLayer?.removeFromSuperlayer()
        sampleBufferLayer = nil
        imageLayer.contents = nil
        unavailableOverlay.apply(message: message)
    }

    /// Keeps the last frame on screen, dimmed, while idle previews pause in the background.
    func showPaused() {
        isPaused = true
        unavailableOverlay.apply(message: "Paused")
    }

    private func hideUnavailableOverlay() {
        unavailableOverlay.apply(message: "")
    }
}

