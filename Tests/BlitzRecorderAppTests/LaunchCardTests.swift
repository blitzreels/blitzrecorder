import CoreImage
import CoreVideo
@testable import BlitzRecorderApp
import XCTest

final class LaunchCardTests: XCTestCase {
    let event = LaunchEvent(deadline: Date().addingTimeInterval(7199),
                            link: URL(string: "https://www.producthunt.com/products/example")!)

    func testDeadlineStopsAtZero() {
        XCTAssertEqual(event.remaining(at: event.deadline.addingTimeInterval(-7199)), "01:59:59")
        XCTAssertEqual(event.remaining(at: event.deadline.addingTimeInterval(-0.2)), "00:00:01")
        XCTAssertEqual(event.remaining(at: event.deadline.addingTimeInterval(500)), "00:00:00")
    }

    @MainActor func testManualVotesPersistAndRedraw() throws {
        defer { UserDefaults.standard.removeObject(forKey: event.countKey) }
        let card = LaunchCard(event)
        card.setCount(35)
        let before = try XCTUnwrap(card.picture(.init(visible: true)))
        card.adjust(1)
        XCTAssertEqual(card.count, 36)
        XCTAssertFalse(before === card.picture(.init(visible: true)))
        card.adjust(-1)
        XCTAssertEqual(LaunchCard(event).count, 35)
        card.setCount(0)
        card.adjust(-1)
        XCTAssertEqual(card.count, 0)
    }

    func testSceneRoundTripKeepsCameraSeparate() throws {
        var settings = RecordingSettings()
        settings.launchOverlay.visible = true
        settings.hiddenSources = [.screen]
        let data = try JSONEncoder().encode(RecordingSceneSnapshot(settings: settings))
        let launch = try JSONDecoder().decode(RecordingSceneSnapshot.self, from: data)
        let camera = SceneLibrary.defaultLibrary().scenes(for: .vertical)[2].snapshot
        let live = launch.applying(to: RecordingSettings())
        XCTAssertTrue(live.launchOverlay.visible)
        XCTAssertFalse(live.visibleSources.contains(.screen))
        XCTAssertFalse(camera.applying(to: live).launchOverlay.visible)
    }

    func testVisibilityAndCodeCanChangeWithoutLosingPosition() throws {
        let card = LaunchCard(event)
        var overlay = LaunchOverlay(visible: true, showsQR: true, scale: 0.8, center: CGPoint(x: 0.48, y: 0.78))
        let full = try XCTUnwrap(card.picture(overlay))
        let position = overlay.center
        overlay.visible = false
        XCTAssertNil(card.picture(overlay))
        overlay.visible = true
        overlay.showsQR = false
        let compact = try XCTUnwrap(card.picture(overlay))
        XCTAssertLessThan(compact.width, full.width)
        XCTAssertEqual(overlay.center, position)
        overlay.showsQR = true
        XCTAssertEqual(card.picture(overlay)?.width, full.width)
    }

    func testDragAndSizeStayInsideOutput() {
        for size in [CGSize(width: 1080, height: 1920), CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1080)] {
            let overlay = LaunchOverlay(visible: true)
            let start = overlay.frame(in: size)
            let moved = overlay.moved(.init(start: start, delta: CGSize(width: 12, height: 100), canvas: size))
            XCTAssertEqual(moved.frame(in: size).origin, CGPoint(x: start.minX + 12, y: start.minY + 100))
            let corner = overlay.moved(.init(start: start, delta: CGSize(width: 5000, height: -5000), canvas: size))
            XCTAssertEqual(corner.frame(in: size).maxX, size.width)
            XCTAssertEqual(corner.frame(in: size).minY, 0)
            var resized = corner
            resized.scale = 1.2
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(resized.frame(in: size)))
            resized.scale = 0.55
            XCTAssertLessThan(resized.frame(in: size).width, start.width)
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(resized.frame(in: size)))
        }
    }

    func testCameraOverlayDoesNotCreateAnotherSceneOrLeakBetweenFormats() throws {
        var library = SceneLibrary.defaultLibrary()
        let scenes = library.scenes(for: .vertical)
        let camera = scenes[2]
        let previous = library.scenes(for: .horizontal)
        let layer = LaunchOverlay(visible: true, showsQR: false, scale: 0.82, center: .init(x: 0.36, y: 0.75))
        var snapshot = camera.snapshot
        snapshot.launchOverlay = layer
        _ = library.selectScene(id: camera.id, layout: .vertical)
        library.updateSelectedScene(layout: .vertical, snapshot: snapshot)
        _ = library.selectScene(id: scenes[0].id, layout: .vertical)
        var saved = try JSONDecoder().decode(SceneLibrary.self, from: JSONEncoder().encode(library))
        saved.canonicalize(cameraAngleCount: 0)
        XCTAssertEqual(saved.scenes(for: .vertical).map(\.id), scenes.map(\.id))
        XCTAssertEqual(saved.scenes(for: .horizontal), previous)
        XCTAssertFalse(try XCTUnwrap(saved.selectedScene(layout: .vertical)).snapshot.launchOverlay.visible)
        let restored = try XCTUnwrap(saved.selectScene(id: camera.id, layout: .vertical))
        XCTAssertEqual(restored.snapshot.launchOverlay, layer)
        XCTAssertFalse(restored.snapshot.isLaunchScene)
    }

    func testExistingLaunchSceneCanRemainHiddenAcrossRestart() throws {
        var old = RecordingSettings()
        old.isLaunchScene = true
        let encoded = try JSONEncoder().encode(RecordingSceneSnapshot(settings: old))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "launchOverlay")
        let data = try JSONSerialization.data(withJSONObject: json)
        var migrated = try JSONDecoder().decode(RecordingSceneSnapshot.self, from: data)
        XCTAssertTrue(migrated.launchOverlay.visible)
        migrated.launchOverlay.visible = false
        let saved = try JSONDecoder().decode(RecordingSceneSnapshot.self, from: JSONEncoder().encode(migrated))
        XCTAssertTrue(saved.isLaunchScene)
        XCTAssertFalse(saved.launchOverlay.visible)
    }

    func testQRSurvivesProgramCompositionInEveryLayout() throws {
        let card = LaunchCard(event)
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                 options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let renderer = LiveCompositorRenderer(popoutMasks: CameraPopoutMaskCache(detail: .live))
        for layout in CaptureLayout.allCases {
            var settings = RecordingSettings()
            settings.layout = layout
            settings.launchOverlay.visible = true
            settings.hiddenSources = [.screen]
            settings.outputResolution = .p1080
            let dimensions = ScreenCaptureGeometry.outputDimensions(for: settings)
            var pixelBuffer: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            XCTAssertEqual(CVPixelBufferCreate(nil, dimensions.width, dimensions.height,
                kCVPixelFormatType_32BGRA, attributes, &pixelBuffer), kCVReturnSuccess)
            let output = try XCTUnwrap(pixelBuffer)
            let camera = CIImage(color: CIColor(red: 0.3, green: 0.3, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720))
            XCTAssertTrue(renderer.render(.init(screenFrame: nil, cameraFrame: .init(image: camera),
                scene: RecordingScene(settings: settings), settings: settings, backgroundPhase: nil,
                outputBuffer: output, overlays: card.overlays(.init(buffer: output, overlay: settings.launchOverlay)))))
            let codes = detector.features(in: CIImage(cvPixelBuffer: output)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
            XCTAssertEqual(codes, [event.link.absoluteString], layout.rawValue)
        }
    }
}
