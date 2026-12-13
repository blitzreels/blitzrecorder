import AppKit
import XCTest
@testable import BlitzRecorderApp

final class CanvasLookTests: XCTestCase {
    @MainActor
    func testRecorderAppliesLookInOneSceneChangeAndRestoresIt() throws {
        let suite = "CanvasLookTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = RecorderStudioConfiguration(defaults: defaults)
        var changes = 0
        studio.updateRecordingScene = { _ in changes += 1 }
        for (index, look) in CanvasLook.allCases.enumerated() {
            studio.applyCanvasLook(look)
            XCTAssertEqual(changes, index + 1)
            let restored = RecorderStudioConfiguration(defaults: defaults)
            XCTAssertTrue(look.matches(RecordingScene(settings: restored.settings)))
        }
    }

    func testLooksRoundTripWithoutMovingOrCroppingSources() throws {
        for layout in [CaptureLayout.horizontal, .vertical, .square] {
            var settings = RecordingSettings()
            settings.layout = layout
            settings.sceneLayout = .cameraInsetLayout(for: layout)
            settings.canvasBackgroundAnimated = true
            let original = RecordingScene(settings: settings)
            for look in CanvasLook.allCases {
                var draft = original
                look.apply(to: &draft)
                var edited = original
                EditorCanvasAppearance.copy(draft, into: &edited)
                XCTAssertEqual(edited, draft)
                let snapshot = RecordingProject.SceneSnapshot(edited)
                let reopened = try XCTUnwrap(RecordingScene(snapshot: snapshot))
                XCTAssertTrue(look.matches(reopened))
                XCTAssertFalse(reopened.canvasBackgroundAnimated)
                XCTAssertEqual(reopened.sceneLayout, original.sceneLayout)
                XCTAssertEqual(reopened.screenCropAmount, original.screenCropAmount)
                XCTAssertEqual(reopened.enabledSources, original.enabledSources)
            }
        }
    }

    func testScreenShadowAndCornersFollowFittedAndZoomedContent() {
        let card = CGRect(x: 100, y: 50, width: 800, height: 600)
        var video = VideoRenderPlacement(kind: .screen, targetRect: card, contentMode: .aspectFit)
        let fitted = video.sourceFrame(sourceAspectRatio: 2)
        XCTAssertEqual(video.visibleBounds(of: fitted), CGRect(x: 100, y: 150, width: 800, height: 400))
        video.sourceCropAmount = CGPoint(x: 0.5, y: 0.5)
        let zoomed = video.sourceFrame(sourceAspectRatio: 2)
        XCTAssertEqual(video.visibleBounds(of: zoomed), card)
        video.contentMode = .aspectFill
        XCTAssertEqual(video.visibleBounds(of: fitted), card)
    }

    func testFoldsHaveDistinctArtworkAtEveryAspect() throws {
        for size in [CGSize(width: 160, height: 90), CGSize(width: 90, height: 160), CGSize(width: 120, height: 120)] {
            var images = Set<Data>()
            for style in CanvasBackgroundStyle.folds {
                XCTAssertFalse(style.supportsBackgroundAnimation)
                XCTAssertEqual(CanvasBackgroundStyle(rawValue: style.rawValue), style)
                let image = try XCTUnwrap(style.appearance.renderCGImage(pixelWidth: Int(size.width), pixelHeight: Int(size.height)))
                let pixels = try XCTUnwrap(image.dataProvider?.data) as Data
                XCTAssertTrue(images.insert(pixels).inserted)
                XCTAssertGreaterThan(Set(pixels).count, 80)
            }
        }
    }
}
