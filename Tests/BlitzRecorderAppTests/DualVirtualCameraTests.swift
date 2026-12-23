import CoreGraphics
import Foundation
@testable import BlitzRecorderApp
import XCTest

final class DualVirtualCameraTests: XCTestCase {
    func testEmbeddedIdentityReadsBothLandscapeAndVerticalDeviceIDs() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("blitzrecorder-dual-cam-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let appBundleURL = root.appendingPathComponent("Test.app", isDirectory: true)
        let extContents = appBundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions/dev.blitzreels.test.CameraExtension.systemextension/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: extContents, withIntermediateDirectories: true)

        let landscapeID = UUID()
        let verticalID = UUID()
        let plist: [String: Any] = [
            "CFBundleIdentifier": "dev.blitzreels.test.CameraExtension",
            "BlitzRecorderCameraDeviceID": landscapeID.uuidString,
            "BlitzRecorderVerticalCameraDeviceID": verticalID.uuidString
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: extContents.appendingPathComponent("Info.plist"))

        let bundle = try XCTUnwrap(Bundle(url: appBundleURL))
        let identity = try XCTUnwrap(VirtualCameraIdentity.embedded(in: bundle))
        XCTAssertEqual(identity.extensionBundleIdentifier, "dev.blitzreels.test.CameraExtension")
        XCTAssertEqual(identity.deviceID, landscapeID)
        XCTAssertEqual(identity.verticalDeviceID, verticalID)
        XCTAssertTrue(identity.supportsDualOrientation)
    }

    func testEmbeddedIdentityStaysCompatibleWithSingleCameraExtension() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("blitzrecorder-single-cam-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let appBundleURL = root.appendingPathComponent("Test.app", isDirectory: true)
        let extContents = appBundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions/dev.blitzreels.test.CameraExtension.systemextension/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: extContents, withIntermediateDirectories: true)

        let landscapeID = UUID()
        let plist: [String: Any] = [
            "CFBundleIdentifier": "dev.blitzreels.test.CameraExtension",
            "BlitzRecorderCameraDeviceID": landscapeID.uuidString
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: extContents.appendingPathComponent("Info.plist"))

        let bundle = try XCTUnwrap(Bundle(url: appBundleURL))
        let identity = try XCTUnwrap(VirtualCameraIdentity.embedded(in: bundle))
        XCTAssertEqual(identity.deviceID, landscapeID)
        XCTAssertNil(identity.verticalDeviceID)
        XCTAssertFalse(identity.supportsDualOrientation)
    }

    func testResolverMapsVerticalScreenPlusCameraToHorizontalSideBySide() {
        var library = SceneLibrary.defaultLibrary()
        var horizontalScenes = library.scenes(for: .horizontal)
        let wideIndex = horizontalScenes.firstIndex { $0.snapshot.selectedScenePreset == .webcamLeft }!
        horizontalScenes[wideIndex].snapshot.launchOverlay.visible = true
        horizontalScenes[wideIndex].snapshot.launchOverlay.scale = 0.72
        horizontalScenes[wideIndex].snapshot.screenCrop = nil
        library.scenesByLayout[.horizontal] = horizontalScenes

        var active = RecordingSettings()
        active.layout = .vertical
        active.selectedScenePreset = .screenTop50
        active.screenCrop = CGRect(x: 0.2, y: 0, width: 0.6, height: 1)
        var grade = CameraColorGrade()
        grade.exposure = 0.25
        grade.contrast = 1.1
        active.cameraGrade = grade
        active.launchOverlay.visible = true
        active.launchOverlay.scale = 0.85

        let landscape = LiveProgramSceneResolver.settings(.init(
            targetLayout: .horizontal,
            activeSettings: active,
            sceneLibrary: library
        ))
        XCTAssertEqual(landscape.layout, .horizontal)
        XCTAssertEqual(landscape.outputResolution, .p1080)
        XCTAssertEqual(landscape.selectedScenePreset, .webcamLeft)
        XCTAssertEqual(landscape.cameraGrade, grade)
        XCTAssertNil(landscape.screenCrop)
        XCTAssertTrue(landscape.launchOverlay.visible)
        XCTAssertEqual(landscape.launchOverlay.scale, 0.72, accuracy: 0.001)
        XCTAssertEqual(ScreenCaptureGeometry.outputDimensions(for: landscape).width, 1920)
        XCTAssertEqual(ScreenCaptureGeometry.outputDimensions(for: landscape).height, 1080)

        let vertical = LiveProgramSceneResolver.settings(.init(
            targetLayout: .vertical,
            activeSettings: active,
            sceneLibrary: library
        ))
        XCTAssertEqual(vertical.layout, .vertical)
        XCTAssertEqual(vertical.launchOverlay.scale, 0.85, accuracy: 0.001)
        XCTAssertEqual(ScreenCaptureGeometry.outputDimensions(for: vertical).width, 1080)
        XCTAssertEqual(ScreenCaptureGeometry.outputDimensions(for: vertical).height, 1920)
    }

    func testResolverMapsPauseSceneWithPerLayoutArtworkAndSharedMessage() {
        let wideStyle = CanvasBackgroundStyle.allCases[0]
        let verticalStyle = CanvasBackgroundStyle.allCases[1]
        var library = SceneLibrary.defaultLibrary()
        var horizontalScenes = library.scenes(for: .horizontal)
        let pauseIndex = horizontalScenes.firstIndex { $0.snapshot.selectedScenePreset == .pause }!
        horizontalScenes[pauseIndex].snapshot.sceneArtwork = SceneArtwork(
            style: wideStyle,
            includesPauseTitle: true
        )
        library.scenesByLayout[.horizontal] = horizontalScenes

        var active = RecordingSettings()
        active.layout = .vertical
        active.selectedScenePreset = .pause
        active.pauseMessage = "Back in 2 min"
        active.sceneArtwork = SceneArtwork(
            style: verticalStyle,
            includesPauseTitle: false
        )

        let landscape = LiveProgramSceneResolver.settings(.init(
            targetLayout: .horizontal,
            activeSettings: active,
            sceneLibrary: library
        ))
        XCTAssertEqual(landscape.selectedScenePreset, .pause)
        XCTAssertEqual(landscape.sceneArtwork, SceneArtwork(style: wideStyle, includesPauseTitle: true))
        XCTAssertEqual(landscape.pauseMessage, "Back in 2 min")
    }

    func testResolverDistinguishesCameraSceneFromLaunchScene() {
        var library = SceneLibrary.defaultLibrary()
        var horizontalScenes = library.scenes(for: .horizontal)
        let cameraIndex = horizontalScenes.firstIndex { $0.snapshot.selectedScenePreset == .webcamFullscreen }!
        horizontalScenes[cameraIndex].snapshot.launchOverlay.visible = false
        var launchCopy = horizontalScenes[cameraIndex]
        launchCopy.id = UUID()
        launchCopy.name = "Product Hunt"
        launchCopy.snapshot.isLaunchScene = true
        launchCopy.snapshot.launchOverlay.visible = true
        horizontalScenes.append(launchCopy)
        library.scenesByLayout[.horizontal] = horizontalScenes

        var activeLaunch = RecordingSettings()
        activeLaunch.layout = .vertical
        activeLaunch.selectedScenePreset = .webcamFullscreen
        activeLaunch.isLaunchScene = true
        activeLaunch.launchOverlay.visible = true

        let resolvedLaunch = LiveProgramSceneResolver.settings(.init(
            targetLayout: .horizontal,
            activeSettings: activeLaunch,
            sceneLibrary: library
        ))
        XCTAssertTrue(resolvedLaunch.isLaunchScene)
        XCTAssertTrue(resolvedLaunch.launchOverlay.visible)

        var activeCamera = activeLaunch
        activeCamera.isLaunchScene = false
        activeCamera.launchOverlay.visible = false
        let resolvedCamera = LiveProgramSceneResolver.settings(.init(
            targetLayout: .horizontal,
            activeSettings: activeCamera,
            sceneLibrary: library
        ))
        XCTAssertFalse(resolvedCamera.isLaunchScene)
        XCTAssertFalse(resolvedCamera.launchOverlay.visible)
    }

    func testResolverFallsBackCleanlyWithoutSceneLibrary() {
        var active = RecordingSettings()
        active.layout = .horizontal
        active.selectedScenePreset = .webcamLeft
        active.screenCrop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

        let vertical = LiveProgramSceneResolver.settings(.init(
            targetLayout: .vertical,
            activeSettings: active,
            sceneLibrary: nil
        ))
        XCTAssertEqual(vertical.layout, .vertical)
        XCTAssertEqual(vertical.selectedScenePreset, .screenTop50)
        XCTAssertNil(vertical.screenCrop)
    }
}
