import AppKit
import XCTest
@testable import BlitzRecorderApp

@MainActor
final class PreviewStageViewTests: XCTestCase {
    func testScreenPreviewMessageWidthNeverBecomesNegative() {
        XCTAssertEqual(PreviewUnavailableLayout.maximumLabelWidth(for: 0), 0)
        XCTAssertEqual(PreviewUnavailableLayout.maximumLabelWidth(for: 20), 4)
        XCTAssertEqual(PreviewUnavailableLayout.maximumLabelWidth(for: 100), 68)
    }

    func testUnavailablePresentationClassifiesLoadingAndErrorStates() {
        XCTAssertEqual(PreviewUnavailablePresentation.from(message: ""), .empty)
        XCTAssertEqual(PreviewUnavailablePresentation.from(message: "Starting camera"), .loading)
        XCTAssertEqual(PreviewUnavailablePresentation.from(message: "Restarting screen preview"), .loading)
        XCTAssertEqual(PreviewUnavailablePresentation.from(message: "Waiting for iPhone preview"), .loading)
        XCTAssertEqual(PreviewUnavailablePresentation.from(message: "Camera unavailable"), .unavailable)
        XCTAssertEqual(PreviewUnavailablePresentation.from(message: "Screen preview unavailable"), .unavailable)
    }

    func testCameraUnavailableMessageWrapsInsideNarrowSceneSlot() {
        let preview = CameraPreviewView()
        preview.frame = CGRect(x: 0, y: 0, width: 90, height: 220)

        preview.setMessage("Camera unavailable")
        preview.layoutSubtreeIfNeeded()

        XCTAssertLessThanOrEqual(preview.messageFrameForTesting.width, preview.bounds.width + 0.001)
        XCTAssertGreaterThan(preview.messageFrameForTesting.height, 20)
    }

    func testCameraUnavailableBackgroundFillsSelectedCameraFrame() {
        let preview = CameraPreviewView()
        preview.frame = CGRect(x: 0, y: 0, width: 90, height: 220)

        preview.setMessage("Camera unavailable")
        preview.layoutSubtreeIfNeeded()

        XCTAssertRect(preview.messageBackgroundFrameForTesting, equals: preview.bounds)
    }

    func testScreenUnavailableBackgroundFillsSelectedScreenFrame() {
        let preview = ScreenPreviewView()
        preview.frame = CGRect(x: 0, y: 0, width: 420, height: 240)

        preview.setMessage("Screen preview unavailable")
        preview.layoutSubtreeIfNeeded()

        XCTAssertRect(preview.messageBackgroundFrameForTesting, equals: preview.bounds)
        XCTAssertFalse(preview.hasPreviewContent)
        XCTAssertFalse(preview.isUnavailableOverlayHiddenForTesting)
    }

    func testPreviewOverlayStaysHiddenUntilAMessageIsSet() throws {
        let screen = ScreenPreviewView()
        screen.frame = CGRect(x: 0, y: 0, width: 420, height: 240)
        screen.layoutSubtreeIfNeeded()
        XCTAssertTrue(screen.isUnavailableOverlayHiddenForTesting)
        XCTAssertFalse(screen.hasPreviewContent)

        let image = try makeTestImage(width: 1280, height: 720)
        screen.setImage(image)
        XCTAssertTrue(screen.hasPreviewContent)
        XCTAssertTrue(screen.isUnavailableOverlayHiddenForTesting)

        screen.setMessage("")
        XCTAssertFalse(screen.hasPreviewContent)
        XCTAssertTrue(screen.isUnavailableOverlayHiddenForTesting)

        let camera = CameraPreviewView()
        camera.frame = CGRect(x: 0, y: 0, width: 180, height: 320)
        camera.layoutSubtreeIfNeeded()
        XCTAssertTrue(camera.isUnavailableOverlayHiddenForTesting)
        camera.setPreviewImage(image)
        XCTAssertTrue(camera.isUnavailableOverlayHiddenForTesting)
        XCTAssertTrue(camera.hasPreviewContent)
    }

    func testCameraPreviewImageUsesOverrideSourceAspectRatio() throws {
        let view = CameraPreviewView()
        let image = try makeTestImage(width: 1920, height: 1080)

        view.setPreviewImage(image, sourceAspectRatio: 9.0 / 16.0)

        XCTAssertEqual(view.currentSourceAspectRatio, 9.0 / 16.0, accuracy: 0.0001)
    }

    func testChangingCaptureLayoutImmediatelyUpdatesRenderedCanvasAspectRatio() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.enabledSources = [.screen]

        view.captureLayout = .vertical
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.renderedCanvasAspectRatio, CaptureLayout.vertical.aspectRatio, accuracy: 0.01)

        view.captureLayout = .horizontal
        XCTAssertEqual(view.renderedCanvasAspectRatio, CaptureLayout.horizontal.aspectRatio, accuracy: 0.01)
    }

    func testCropFillUsesFullMediaFrameWhileSelectionMarqueeIsClampedToCanvas() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .camera

        var layout = SceneLayout()
        layout.cameraFrame = CGRect(x: -0.25, y: 0, width: 1.5, height: 1)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        let selectionFrame = try XCTUnwrap(view.renderedSelectionFrameForTesting)
        let canvasFrame = view.renderedCanvasFrameForTesting
        let mediaFrame = view.renderedCameraFrameForTesting

        XCTAssertLessThan(mediaFrame.minX, canvasFrame.minX)
        XCTAssertGreaterThan(mediaFrame.width, canvasFrame.width)

        XCTAssertGreaterThanOrEqual(selectionFrame.minX, canvasFrame.minX - 0.0001)
        XCTAssertLessThanOrEqual(selectionFrame.maxX, canvasFrame.maxX + 0.0001)
        XCTAssertLessThanOrEqual(selectionFrame.width, canvasFrame.width + 0.0001)
        XCTAssertEqual(selectionFrame.height, canvasFrame.height, accuracy: 0.0001)
    }

    func testCropToolbarTracksActiveCropSelection() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.camera]
        view.selectedLayer = .camera
        var layout = SceneLayout()
        layout.cameraFrame = CGRect(x: 0.2, y: 0.1, width: 0.4, height: 0.2)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        view.beginCameraCropEditing(.camera)

        let selectionFrame = try XCTUnwrap(view.renderedSelectionFrameForTesting)
        let toolbarFrame = try XCTUnwrap(view.renderedCropToolbarFrameForTesting)
        XCTAssertEqual(toolbarFrame.midX, selectionFrame.midX, accuracy: 0.5)
        let isAboveSelection = toolbarFrame.minY > selectionFrame.maxY
        let isInsideSelectionTop = toolbarFrame.minY >= selectionFrame.minY && toolbarFrame.maxY <= selectionFrame.maxY
        XCTAssertTrue(isAboveSelection || isInsideSelectionTop)

        view.cancelCameraCropEditing()

        XCTAssertNil(view.renderedCropToolbarFrameForTesting)
    }

    func testFullscreenWebcamFillsPaddedCanvasWhenPaddingIsEnabled() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.canvasPadding = 0.12
        view.sceneLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)
        view.layoutSubtreeIfNeeded()

        let expectedFrame = SceneLayoutProjection.padded(
            view.renderedCanvasFrameForTesting,
            in: view.renderedCanvasFrameForTesting,
            padding: view.canvasPadding
        )
        XCTAssertRect(view.renderedCameraFrameForTesting, equals: expectedFrame)
    }

    func testLayerInteractionLockPreventsDraggingCanvasItems() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.sceneLayout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        view.layoutSubtreeIfNeeded()
        view.selectedLayer = .camera

        let originalLayout = view.sceneLayout
        var changeCount = 0
        view.onSceneLayoutChanged = { _ in
            changeCount += 1
        }
        view.allowsLayerInteraction = false

        let cameraFrame = view.renderedCameraFrameForTesting
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: cameraFrame.midX, y: cameraFrame.midY), in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: cameraFrame.midX + 80, y: cameraFrame.midY + 80), in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: cameraFrame.midX + 80, y: cameraFrame.midY + 80), in: window))

        XCTAssertEqual(changeCount, 0)
        XCTAssertEqual(view.sceneLayout.cameraFrame, originalLayout.cameraFrame)
        XCTAssertNil(view.renderedSelectionFrameForTesting)
    }

    func testSingleVisibleScreenShowsResizeHandles() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen]
        view.selectedLayer = .screen
        view.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .horizontal)
        view.layoutSubtreeIfNeeded()

        XCTAssertNotNil(view.renderedSelectionFrameForTesting)
        XCTAssertTrue(view.renderedSelectionShowsResizeHandlesForTesting)
    }

    func testHiddenStudioReleasesPointerAndRestoresResizeHandlesOnReturn() throws {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen]
        view.selectedLayer = .screen
        view.screenContentMode = .fill
        var layout = SceneLayout()
        layout.screenFrame = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.4)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()
        view.updateTrackingAreas()
        let frame = view.renderedScreenFrameForTesting
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let edge = CGPoint(x: frame.maxX, y: frame.midY)
        var inspections = 0
        view.onInspectSelection = { inspections += 1 }

        for _ in 0..<2 {
            let previous = try XCTUnwrap(view.trackingArea)
            XCTAssertTrue(view.hitTest(center) === view)
            view.mouseDown(with: mouseEvent(.leftMouseDown, at: center, in: window))
            XCTAssertNotNil(view.dragMode)
            view.isStudioOnScreen = false
            view.updateTrackingAreas()
            XCTAssertNil(view.trackingArea)
            XCTAssertFalse(view.trackingAreas.contains { $0 === previous })
            XCTAssertNil(view.hitTest(center))
            XCTAssertNil(view.dragMode)
            view.mouseDown(with: mouseEvent(.leftMouseDown, at: center, in: window))
            view.mouseUp(with: mouseEvent(.leftMouseUp, at: center, in: window))
            XCTAssertEqual(inspections, 0)
            view.isStudioOnScreen = true
            view.updateTrackingAreas()
            XCTAssertEqual(view.trackingAreas.filter { $0.owner === view }.count, 1)
            XCTAssertTrue(view.cursor(at: center) === NSCursor.openHand)
            XCTAssertTrue(view.cursor(at: edge) === NSCursor.resizeLeftRight)
        }
    }

    func testSingleVisibleScreenCanBeMovedAndResized() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen]
        view.selectedLayer = .screen
        view.screenContentMode = .fill
        var layout = SceneLayout()
        layout.screenFrame = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.4)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        let originalFrame = view.sceneLayout.screenFrame
        let screenFrame = view.renderedScreenFrameForTesting
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: screenFrame.midX, y: screenFrame.midY), in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: screenFrame.midX + 80, y: screenFrame.midY + 40), in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: screenFrame.midX + 80, y: screenFrame.midY + 40), in: window))

        XCTAssertNotEqual(view.sceneLayout.screenFrame.origin, originalFrame.origin)
        XCTAssertEqual(view.sceneLayout.screenFrame.size, originalFrame.size)

        let movedFrame = view.renderedScreenFrameForTesting
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: movedFrame.maxX, y: movedFrame.maxY), in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: movedFrame.maxX + 60, y: movedFrame.maxY + 40), in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: movedFrame.maxX + 60, y: movedFrame.maxY + 40), in: window))

        XCTAssertGreaterThan(view.sceneLayout.screenFrame.width, originalFrame.width)
        XCTAssertGreaterThan(view.sceneLayout.screenFrame.height, originalFrame.height)
    }

    func testScreenSelectionOverlayAppearsWhenCameraIsAlsoVisible() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .screen
        view.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .horizontal)
        view.layoutSubtreeIfNeeded()

        XCTAssertNotNil(try XCTUnwrap(view.renderedSelectionFrameForTesting))
        XCTAssertTrue(view.renderedSelectionShowsResizeHandlesForTesting)
    }

    func testCanSelectLayerFrameOutsideCanvas() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .camera

        var layout = SceneLayout()
        layout.screenFrame = CGRect(x: 0, y: 0.88, width: 1, height: 0.3)
        layout.cameraFrame = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.5)
        layout.layerOrder = [.screen, .camera]
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        var selectedLayer: SceneLayerKind?
        view.onLayerSelected = { selectedLayer = $0 }

        let screenFrame = view.renderedScreenFrameForTesting
        let canvasFrame = view.renderedCanvasFrameForTesting
        XCTAssertGreaterThan(screenFrame.maxY, canvasFrame.maxY)

        let point = CGPoint(x: screenFrame.midX, y: screenFrame.maxY - 8)
        XCTAssertFalse(canvasFrame.contains(point))
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: window))

        XCTAssertEqual(selectedLayer, .screen)
        XCTAssertEqual(view.selectedLayer, .screen)
    }

    func testNormalLayerCornerResizePreservesAspectRatio() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .camera
        var layout = SceneLayout()
        layout.cameraFrame = CGRect(x: 0.2, y: 0.2, width: 0.38, height: 0.28)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        let originalFrame = view.sceneLayout.cameraFrame
        let originalAspectRatio = originalFrame.width / originalFrame.height
        let cameraFrame = view.renderedCameraFrameForTesting
        let start = CGPoint(x: cameraFrame.maxX, y: cameraFrame.maxY)
        let end = CGPoint(x: cameraFrame.maxX + 70, y: cameraFrame.maxY + 20)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: window))

        let resizedFrame = view.sceneLayout.cameraFrame
        XCTAssertGreaterThan(resizedFrame.width, originalFrame.width)
        XCTAssertGreaterThan(resizedFrame.height, originalFrame.height)
        XCTAssertEqual(resizedFrame.width / resizedFrame.height, originalAspectRatio, accuracy: 0.0001)
    }

    func testLayerMovePublishesDraftsDuringDragAndCommitsOnceOnMouseUp() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.sceneLayout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        view.layoutSubtreeIfNeeded()
        view.selectedLayer = .camera

        var draftCount = 0
        var committedLayouts: [SceneLayout] = []
        view.onSceneLayoutChanged = { _ in draftCount += 1 }
        view.onSceneLayoutEditingEnded = { committedLayouts.append($0) }

        let cameraFrame = view.renderedCameraFrameForTesting
        let start = CGPoint(x: cameraFrame.midX, y: cameraFrame.midY)
        let first = CGPoint(x: start.x + 20, y: start.y + 10)
        let second = CGPoint(x: start.x + 40, y: start.y + 20)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: first, in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: second, in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: second, in: window))

        XCTAssertEqual(draftCount, 2)
        XCTAssertEqual(committedLayouts, [view.sceneLayout])
    }

    func testSceneSwitchDuringDragDiscardsOldGesture() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.sceneID = UUID()
        view.enabledSources = [.screen, .camera]
        view.sceneLayout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        view.layoutSubtreeIfNeeded()
        view.selectedLayer = .camera
        var commits = 0
        view.onSceneLayoutEditingEnded = { _ in commits += 1 }
        let frame = view.renderedCameraFrameForTesting
        let start = CGPoint(x: frame.midX, y: frame.midY)
        let end = CGPoint(x: start.x + 30, y: start.y + 20)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: window))
        view.sceneID = UUID()
        let newLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)
        view.sceneLayout = newLayout
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: window))
        XCTAssertEqual(view.sceneLayout, newLayout)
        XCTAssertEqual(commits, 0)
    }

    func testRemovingDraggedSourcePreventsCommit() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.enabledSources = [.screen, .camera]
        view.sceneLayout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        view.layoutSubtreeIfNeeded()
        view.selectedLayer = .camera
        var commits = 0
        view.onSceneLayoutEditingEnded = { _ in commits += 1 }
        let frame = view.renderedCameraFrameForTesting
        let start = CGPoint(x: frame.midX, y: frame.midY)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: window))
        view.enabledSources = [.screen]
        let layout = view.sceneLayout
        let end = CGPoint(x: start.x + 30, y: start.y + 20)
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: window))
        XCTAssertEqual(view.sceneLayout, layout)
        XCTAssertEqual(commits, 0)
    }

    func testSceneSwitchDiscardsCropDraft() {
        let view = PreviewStageView()
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        view.sceneID = UUID()
        view.enabledSources = [.camera]
        view.layoutSubtreeIfNeeded()
        var commits = 0
        view.onCameraCropChanged = { _ in commits += 1 }
        view.beginCameraCropEditing(.camera)
        view.updateCameraCropDraft(amount: CGPoint(x: 0.1, y: 0.1))
        view.sceneID = UUID()
        view.commitCameraCropEditing()
        XCTAssertFalse(view.isCameraCropEditingEnabled)
        XCTAssertEqual(commits, 0)
        XCTAssertEqual(view.cameraCropAmount, .zero)
    }

    func testNormalScreenLayerTopEdgeResizeChangesHeightWithoutChangingWidth() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .screen
        var layout = SceneLayout()
        layout.screenFrame = CGRect(x: 0, y: 0.62, width: 1, height: 0.24)
        layout.cameraFrame = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()
        var resizedLayer: SceneLayerKind?
        view.onLayerResizeEnded = { resizedLayer = $0 }

        let originalFrame = view.sceneLayout.screenFrame
        let screenFrame = view.renderedScreenFrameForTesting
        let start = CGPoint(x: screenFrame.midX, y: screenFrame.maxY)
        let end = CGPoint(x: screenFrame.midX, y: screenFrame.maxY + 50)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: window))

        let resizedFrame = view.sceneLayout.screenFrame
        XCTAssertEqual(resizedFrame.width, originalFrame.width, accuracy: 0.0001)
        XCTAssertGreaterThan(resizedFrame.height, originalFrame.height)
        XCTAssertEqual(resizedFrame.minY, originalFrame.minY, accuracy: 0.0001)
        XCTAssertEqual(resizedLayer, .screen)
    }

    func testWindowBackedScreenResizeKeepsOutlineOnActualVideoUntilWindowChanges() {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .screen
        view.screenContentMode = .fit
        var layout = SceneLayout()
        layout.screenFrame = CGRect(x: 0.08, y: 0.58, width: 0.84, height: 0.24)
        layout.cameraFrame = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        let initialFrame = view.renderedScreenFrameForTesting
        let start = CGPoint(x: initialFrame.midX, y: initialFrame.maxY)
        let end = CGPoint(x: start.x, y: start.y + 60)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: window))

        let resizedFrame = view.renderedScreenFrameForTesting
        XCTAssertEqual(resizedFrame.width, initialFrame.width, accuracy: 0.5)
        XCTAssertEqual(resizedFrame.width / resizedFrame.height, view.screenSourceAspectRatio, accuracy: 0.001)
        XCTAssertRect(view.renderedSelectionFrameForTesting ?? .zero, equals: resizedFrame)
        view.screenSourceAspectRatio = 0.75
        view.layoutSubtreeIfNeeded()
        let actual = view.renderedScreenFrameForTesting
        XCTAssertEqual(actual.width / actual.height, 0.75, accuracy: 0.001)
        XCTAssertRect(view.renderedSelectionFrameForTesting ?? .zero, equals: actual)
    }

    func testLayerInteractionLockStillAllowsCameraCropEditing() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.camera]
        view.allowsLayerInteraction = false

        view.beginCameraCropEditing(.camera)

        XCTAssertTrue(view.isCameraCropEditingEnabled)
    }

    func testPaddedScreenShowsRoundedCornersAndShadow() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen]
        view.fillsCanvasWhenOnlyVideoSource = true
        view.canvasPadding = 0.06
        view.screenCornerRadius = 0.025
        view.screenShadowEnabled = true

        view.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(view.renderedScreenCornerRadiusForTesting, 0)
        XCTAssertGreaterThan(view.renderedScreenShadowOpacityForTesting, 0)

        view.canvasPadding = 0
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(view.renderedScreenShadowOpacityForTesting, 0)
    }

    func testCameraShadowUsesUnclippedStageLayer() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.sceneLayout = SceneLayout.presetLayout(.cameraInset, for: .vertical)
        view.cameraShadowEnabled = true

        view.layoutSubtreeIfNeeded()

        XCTAssertTrue(view.renderedCameraContentMasksToBoundsForTesting)
        XCTAssertGreaterThan(view.renderedCameraShadowOpacityForTesting, 0)
    }

    func testCameraCropInteractionLockPreventsCameraCropEditing() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.camera]
        view.allowsCameraCropInteraction = false

        view.beginCameraCropEditing(.camera)

        XCTAssertFalse(view.isCameraCropEditingEnabled)
    }

    func testCameraCropEditingShowsFullSourceAroundFullscreenWebcamCrop() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .camera
        view.sceneLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)
        view.layoutSubtreeIfNeeded()

        view.beginCameraCropEditing(.camera)
        view.layoutSubtreeIfNeeded()

        let sourceFrame = view.renderedCameraFrameForTesting
        let selectionFrame = try XCTUnwrap(view.renderedSelectionFrameForTesting)
        XCTAssertGreaterThanOrEqual(sourceFrame.minX, view.bounds.minX)
        XCTAssertLessThanOrEqual(sourceFrame.maxX, view.bounds.maxX)
        XCTAssertGreaterThan(sourceFrame.width, selectionFrame.width)
        XCTAssertRect(selectionFrame, equals: view.renderedCanvasFrameForTesting)
    }

    func testEndingCameraCropEditingRestoresFullscreenWebcamFrame() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .camera
        view.sceneLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)
        view.layoutSubtreeIfNeeded()

        let normalCameraFrame = view.renderedCameraFrameForTesting
        view.beginCameraCropEditing(.camera)
        view.cancelCameraCropEditing()

        XCTAssertRect(view.renderedCameraFrameForTesting, equals: normalCameraFrame)
    }

    func testCameraCropEditingMovesCropAcrossFullSourceFrame() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .camera
        view.sceneLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)
        view.beginCameraCropEditing(.camera)
        view.layoutSubtreeIfNeeded()

        view.updateCameraCropDraft(position: CGPoint(x: 1, y: 0))

        let sourceFrame = view.renderedCameraFrameForTesting
        let selectionFrame = try XCTUnwrap(view.renderedSelectionFrameForTesting)
        XCTAssertEqual(selectionFrame.maxX, sourceFrame.maxX, accuracy: 0.0001)
        XCTAssertEqual(selectionFrame.height, sourceFrame.height, accuracy: 0.0001)
    }

    func testCameraCropEditingUsesPartialCameraZoneAsCropTarget() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .camera
        var layout = SceneLayout()
        layout.screenFrame = CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        layout.cameraFrame = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        let normalCameraFrame = view.renderedCameraFrameForTesting
        view.beginCameraCropEditing(.camera)
        view.layoutSubtreeIfNeeded()

        let sourceFrame = view.renderedCameraFrameForTesting
        let selectionFrame = try XCTUnwrap(view.renderedSelectionFrameForTesting)
        XCTAssertEqual(selectionFrame.height, view.renderedCanvasFrameForTesting.height * 0.5, accuracy: 0.0001)
        XCTAssertRect(selectionFrame, equals: normalCameraFrame)
        XCTAssertGreaterThan(sourceFrame.width, selectionFrame.width)
    }

    func testCameraCropEditingShowsFullSourceForHorizontalWebcamLeft() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen, .camera]
        view.selectedLayer = .camera
        view.sceneLayout = SceneLayout.presetLayout(.webcamLeft, for: .horizontal)
        view.layoutSubtreeIfNeeded()

        view.beginCameraCropEditing(.camera)
        view.layoutSubtreeIfNeeded()

        let sourceFrame = view.renderedCameraFrameForTesting
        XCTAssertGreaterThanOrEqual(sourceFrame.minX, view.bounds.minX)
        XCTAssertLessThanOrEqual(sourceFrame.maxX, view.bounds.maxX)

        view.updateCameraCropDraft(position: CGPoint(x: -1, y: 0))

        let cropFrame = try XCTUnwrap(view.renderedSelectionFrameForTesting)
        XCTAssertEqual(cropFrame.minX, sourceFrame.minX, accuracy: 0.0001)
    }

    func testFullscreenScreenFitsInsidePaddedCanvasWhenPaddingIsEnabled() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen]
        view.canvasPadding = 0.12
        view.screenContentMode = .fit
        view.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        view.layoutSubtreeIfNeeded()

        let expectedFrame = SceneLayoutProjection.padded(
            view.renderedCanvasFrameForTesting,
            in: view.renderedCanvasFrameForTesting,
            padding: view.canvasPadding
        )
        let fittedHeight = expectedFrame.width / SceneLayout.defaultScreenAspectRatio
        XCTAssertRect(
            view.renderedScreenFrameForTesting,
            equals: CGRect(
                x: expectedFrame.minX,
                y: expectedFrame.midY - fittedHeight / 2,
                width: expectedFrame.width,
                height: fittedHeight
            )
        )
    }

    func testExplicitScreenCropStillFillsPaddedCanvasWhenPaddingIsEnabled() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen]
        view.canvasPadding = 0.12
        view.screenCrop = CGRect(x: 0.34, y: 0, width: 0.32, height: 1)
        view.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        view.layoutSubtreeIfNeeded()

        let expectedFrame = SceneLayoutProjection.padded(
            view.renderedCanvasFrameForTesting,
            in: view.renderedCanvasFrameForTesting,
            padding: view.canvasPadding
        )
        XCTAssertRect(view.renderedScreenFrameForTesting, equals: expectedFrame)
    }

    func testPaddingDoesNotRoundScreenOrFullscreenWebcamPreviewCorners() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.canvasPadding = 0.12
        view.sceneLayout = SceneLayout.presetLayout(.webcamFullscreen, for: .vertical)
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(view.screenPreview.layer?.cornerRadius, 0)
        XCTAssertEqual(view.cameraPreview.layer?.cornerRadius, 0)
        XCTAssertEqual(view.screenPreview.layer?.borderWidth, 0)
        XCTAssertEqual(view.cameraPreview.layer?.borderWidth, 0)
    }

    func testFullWidthStackedSectionsStaySquareWhenPaddingIsDisabled() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.canvasPadding = 0
        view.sceneLayout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(view.screenPreview.layer?.cornerRadius, 0)
        XCTAssertEqual(view.cameraPreview.layer?.cornerRadius, 0)
        XCTAssertEqual(view.screenPreview.layer?.borderWidth, 0)
        XCTAssertEqual(view.cameraPreview.layer?.borderWidth, 0)
    }

    func testCircleCameraInsetPreviewIsRoundWithMatchingShadow() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen, .camera]
        view.cameraShadowEnabled = true
        var layout = SceneLayout.cameraInsetLayout(for: .horizontal, shape: .circle, size: 0.3)
        layout.cameraMask = .circle
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        let frame = view.renderedCameraFrameForTesting
        let radius = try XCTUnwrap(view.cameraPreview.layer?.cornerRadius)
        XCTAssertEqual(frame.width, frame.height, accuracy: 1)
        XCTAssertEqual(radius, min(frame.width, frame.height) / 2, accuracy: 0.0001)
        XCTAssertEqual(view.cameraPreview.layer?.cornerCurve, .circular)

        let shadowPath = try XCTUnwrap(view.cameraShadowLayer.shadowPath)
        let side = min(frame.width, frame.height)
        XCTAssertTrue(shadowPath.contains(CGPoint(x: side / 2, y: side / 2)))
        XCTAssertFalse(shadowPath.contains(CGPoint(x: side * 0.05, y: side * 0.05)))

        layout.cameraMask = .rectangle
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()
        XCTAssertLessThan(view.cameraPreview.layer?.cornerRadius ?? 0, min(frame.width, frame.height) / 2)
    }

    func testCircleCameraPreviewShapeUsesHalfOfShortestSide() {
        let rect = CGRect(x: 0, y: 0, width: 180, height: 120)
        let shape = PreviewStageDrawing.sourceShape(.init(
            isCamera: true,
            rect: rect,
            isFullscreen: false,
            isFullWidth: false,
            isCircle: true,
            isFloating: true,
            screenCornerRadius: 0,
            cameraCornerRadius: SceneLayoutProjection.defaultCameraCornerRadius
        ))
        let maskRadius = PreviewStageDrawing.maskCornerRadius(.init(
            isCamera: true,
            rect: rect,
            isFullscreen: false,
            isFullWidth: false,
            isCircle: true,
            isFloating: true,
            screenCornerRadius: 0,
            cameraCornerRadius: SceneLayoutProjection.defaultCameraCornerRadius
        ))

        XCTAssertEqual(shape.cornerRadius, 60)
        XCTAssertTrue(shape.isCircle)
        XCTAssertEqual(maskRadius, 60)
    }

    func testSingleCameraPreviewMatchesPaddedRenderFrame() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.camera]
        view.canvasPadding = 0.12
        var layout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        layout.cameraFrame = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        view.sceneLayout = layout
        view.layoutSubtreeIfNeeded()

        let canvas = view.renderedCanvasFrameForTesting
        let expectedFrame = SceneRenderGeometry(
            canvas: canvas,
            scene: RecordingScene(
                enabledSources: [.camera],
                sceneLayout: layout,
                canvasPadding: view.canvasPadding
            ),
            origin: .lowerLeft
        ).targetRect(for: .camera)
        XCTAssertRect(view.renderedCameraFrameForTesting, equals: expectedFrame)
        XCTAssertLessThan(expectedFrame.width, canvas.width)
        XCTAssertEqual(view.cameraPreview.layer?.borderWidth, 0)
        view.screenCornerRadius = 0.06
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.cameraPreview.layer?.borderWidth, 1)
    }

    func testSwitchingToFullscreenScreenHidesCameraAndFillsCanvas() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.sceneLayout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        view.layoutSubtreeIfNeeded()

        view.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        view.enabledSources = [.screen]
        view.layoutSubtreeIfNeeded()

        XCTAssertTrue(view.cameraPreview.isHidden)
        XCTAssertFalse(view.screenPreview.isHidden)
        XCTAssertEqual(view.renderedScreenFrameForTesting.minX, view.renderedCanvasFrameForTesting.minX, accuracy: 0.0001)
        XCTAssertEqual(view.renderedScreenFrameForTesting.minY, view.renderedCanvasFrameForTesting.minY, accuracy: 0.0001)
        XCTAssertEqual(view.renderedScreenFrameForTesting.width, view.renderedCanvasFrameForTesting.width, accuracy: 0.0001)
        XCTAssertEqual(view.renderedScreenFrameForTesting.height, view.renderedCanvasFrameForTesting.height, accuracy: 0.0001)
    }

    func testScreenCropEditingFillsPortraitCanvasWithoutLetterboxBars() throws {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen]
        view.screenSourceAspectRatio = 16.0 / 9.0
        view.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        view.layoutSubtreeIfNeeded()

        view.beginScreenCropEditing(crop: nil)

        let canvasFrame = view.renderedCanvasFrameForTesting
        let screenFrame = view.renderedScreenFrameForTesting
        XCTAssertLessThan(screenFrame.minX, canvasFrame.minX)
        XCTAssertGreaterThan(screenFrame.maxX, canvasFrame.maxX)
        XCTAssertEqual(screenFrame.minY, canvasFrame.minY, accuracy: 0.5)
        XCTAssertEqual(screenFrame.maxY, canvasFrame.maxY, accuracy: 0.5)

        XCTAssertRect(try XCTUnwrap(view.renderedSelectionFrameForTesting), equals: canvasFrame)
    }

    func testScreenCropEditingCanResizeSourceInsidePortraitCanvas() throws {
        let view = PreviewStageView()
        let window = hostInWindow(view)
        view.captureLayout = .vertical
        view.enabledSources = [.screen]
        view.screenSourceAspectRatio = 16.0 / 9.0
        view.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .vertical)
        view.layoutSubtreeIfNeeded()

        view.beginScreenCropEditing(crop: nil)

        let initialFrame = try XCTUnwrap(view.renderedSelectionFrameForTesting)
        let start = CGPoint(x: initialFrame.maxX - 4, y: initialFrame.midY)
        let end = CGPoint(x: initialFrame.maxX - 84, y: initialFrame.midY)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: window))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: window))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: window))

        let resizedFrame = try XCTUnwrap(view.renderedSelectionFrameForTesting)
        XCTAssertLessThan(resizedFrame.width, initialFrame.width)
    }

    func testStackedLayoutFitsPaddedScreenInsideCanvasWhenPaddingIsEnabled() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.canvasPadding = 0.12
        view.screenContentMode = .fit
        view.sceneLayout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        view.layoutSubtreeIfNeeded()

        let canvasFrame = view.renderedCanvasFrameForTesting
        let layout = SceneLayout.presetLayout(.stackedHalves, for: .vertical)
        let expectedScreenFrame = SceneLayoutProjection.padded(
            SceneLayoutProjection.denormalized(layout.screenFrame, in: canvasFrame, origin: .lowerLeft),
            in: canvasFrame,
            padding: view.canvasPadding
        )
        let expectedCameraFrame = SceneLayoutProjection.padded(
            SceneLayoutProjection.denormalized(layout.cameraFrame, in: canvasFrame, origin: .lowerLeft),
            in: canvasFrame,
            padding: view.canvasPadding
        )
        XCTAssertRect(
            view.renderedScreenFrameForTesting,
            equals: aspectFit(sourceAspectRatio: SceneLayout.defaultScreenAspectRatio, in: expectedScreenFrame)
        )
        XCTAssertRect(view.renderedCameraFrameForTesting, equals: expectedCameraFrame)
    }

    func testLeftCamScreenFillsPaddedSlotHeight() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen, .camera]
        view.canvasPadding = 0.12
        view.sceneLayout = SceneLayout.presetLayout(.webcamLeft, for: .horizontal)
        view.layoutSubtreeIfNeeded()

        let canvasFrame = view.renderedCanvasFrameForTesting
        let layout = SceneLayout.presetLayout(.webcamLeft, for: .horizontal)
        let expectedScreenFrame = SceneLayoutProjection.padded(
            SceneLayoutProjection.denormalized(layout.screenFrame, in: canvasFrame, origin: .lowerLeft),
            in: canvasFrame,
            padding: view.canvasPadding
        )

        XCTAssertRect(view.renderedScreenFrameForTesting, equals: expectedScreenFrame)
    }

    func testLeftCamTallScreenSourceFitsInsidePaddedSlot() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen, .camera]
        view.canvasPadding = 0.12
        view.screenContentMode = .fit
        view.screenSourceAspectRatio = 9.0 / 19.5
        view.sceneLayout = SceneLayout.presetLayout(.webcamLeft, for: .horizontal)
        view.layoutSubtreeIfNeeded()

        let canvasFrame = view.renderedCanvasFrameForTesting
        let layout = SceneLayout.presetLayout(.webcamLeft, for: .horizontal)
        let expectedScreenFrame = SceneLayoutProjection.padded(
            SceneLayoutProjection.denormalized(layout.screenFrame, in: canvasFrame, origin: .lowerLeft),
            in: canvasFrame,
            padding: view.canvasPadding
        )

        XCTAssertRect(
            view.renderedScreenFrameForTesting,
            equals: aspectFit(sourceAspectRatio: 9.0 / 19.5, in: expectedScreenFrame)
        )
    }

    func testScreenFocusScreenFitsPaddedCanvasWhenPaddingIsEnabled() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .vertical
        view.enabledSources = [.screen, .camera]
        view.canvasPadding = 0.12
        view.screenContentMode = .fit
        view.sceneLayout = SceneLayout.presetLayout(.screenFocus, for: .vertical)
        view.layoutSubtreeIfNeeded()

        let canvasFrame = view.renderedCanvasFrameForTesting
        let layout = SceneLayout.presetLayout(.screenFocus, for: .vertical)
        let expectedScreenFrame = SceneLayoutProjection.padded(
            SceneLayoutProjection.denormalized(layout.screenFrame, in: canvasFrame, origin: .lowerLeft),
            in: canvasFrame,
            padding: view.canvasPadding
        )
        XCTAssertRect(
            view.renderedScreenFrameForTesting,
            equals: aspectFit(sourceAspectRatio: SceneLayout.defaultScreenAspectRatio, in: expectedScreenFrame)
        )
    }

    func testLandscapeScreenFillUsesFullPaddedCanvasHeight() {
        let view = PreviewStageView()
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        view.captureLayout = .horizontal
        view.enabledSources = [.screen]
        view.canvasPadding = 0.1
        view.screenContentMode = .fill
        view.screenSourceAspectRatio = 4.0 / 3.0
        view.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .horizontal)
        view.layoutSubtreeIfNeeded()

        let canvasFrame = view.renderedCanvasFrameForTesting
        let expectedFrame = SceneLayoutProjection.padded(
            canvasFrame,
            in: canvasFrame,
            padding: view.canvasPadding
        )

        XCTAssertRect(view.renderedScreenFrameForTesting, equals: expectedFrame)
    }
}

private func aspectFit(sourceAspectRatio: CGFloat, in rect: CGRect) -> CGRect {
    let targetAspectRatio = rect.width / rect.height
    if targetAspectRatio > sourceAspectRatio {
        let width = rect.height * sourceAspectRatio
        return CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height)
    }
    let height = rect.width / sourceAspectRatio
    return CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
}

private func makeTestImage(width: Int, height: Int) throws -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    let context = try XCTUnwrap(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ))
    context.setFillColor(NSColor.black.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try XCTUnwrap(context.makeImage())
}

private func XCTAssertRect(
    _ actual: CGRect,
    equals expected: CGRect,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertEqual(actual.origin.x, expected.origin.x, accuracy: 0.0001, file: file, line: line)
    XCTAssertEqual(actual.origin.y, expected.origin.y, accuracy: 0.0001, file: file, line: line)
    XCTAssertEqual(actual.size.width, expected.size.width, accuracy: 0.0001, file: file, line: line)
    XCTAssertEqual(actual.size.height, expected.size.height, accuracy: 0.0001, file: file, line: line)
}

@discardableResult
private func hostInWindow(_ view: NSView) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.contentView = view
    view.frame = window.contentView?.bounds ?? window.frame
    return window
}

private func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) -> NSEvent {
    NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 0,
        clickCount: 1,
        pressure: 1
    )!
}
