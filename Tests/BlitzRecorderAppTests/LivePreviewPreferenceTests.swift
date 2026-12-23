import Foundation
import XCTest
@testable import BlitzRecorderApp

final class LivePreviewPreferenceTests: XCTestCase {
    func testPreviewStartsEnabledAndOffChoicePersists() {
        let suiteName = "LivePreviewPreferenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let preference = LivePreviewPreference(defaults: defaults)
        XCTAssertTrue(preference.isEnabled)

        preference.setEnabled(false)
        XCTAssertFalse(LivePreviewPreference(defaults: defaults).isEnabled)

        preference.setEnabled(true)
        XCTAssertTrue(LivePreviewPreference(defaults: defaults).isEnabled)
    }
}

extension LivePreviewPreferenceTests {
    @MainActor
    func testPreviewDuringRecordingAndPauseLeavesCaptureAlone() throws {
        let suite = "PreviewToggle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let stage = PreviewStageView()
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: stage)
        vm.studioMode = .record
        vm.canGoLive = true
        var idleChanges = [Bool]()
        var outputChanges = [Bool]()
        vm.onLivePreviewChanged = { idleChanges.append($0) }
        vm.onLiveOutputToggled = { outputChanges.append($0) }
        let originalScene = vm.selectedSceneID
        let originalSources = vm.settings.enabledSources
        vm.setLivePreviewEnabled(false)
        XCTAssertEqual(idleChanges, [false])
        vm.state = .recording
        XCTAssertFalse(vm.showsLocalPreview)
        for live in [false, true] {
            vm.setLiveOutputOn(live)
            for state in [RecordingState.recording, .paused] {
                vm.state = state
                for enabled in [true, false] {
                    vm.setLivePreviewEnabled(enabled)
                    XCTAssertEqual(vm.showsLocalPreview, enabled)
                    XCTAssertEqual(stage.cameraPreview.displaysLocalFrames, enabled)
                    XCTAssertEqual(stage.secondCameraPreview.displaysLocalFrames, enabled)
                    XCTAssertEqual(stage.screenPreview.displaysLocalFrames, enabled)
                    XCTAssertEqual(vm.remoteCameraPreviewSurface.displaysLocalFrames, enabled)
                    XCTAssertEqual(coordinator.livePreviewPreference.isEnabled, enabled)
                    XCTAssertEqual(vm.state, state)
                    XCTAssertEqual(vm.isLiveOutputOn, live)
                    XCTAssertEqual(vm.selectedSceneID, originalScene)
                    XCTAssertEqual(vm.settings.enabledSources, originalSources)
                }
            }
        }
        vm.state = .idle
        vm.setLivePreviewEnabled(true)
        vm.setLivePreviewEnabled(false)
        XCTAssertEqual(idleChanges, [false])
        XCTAssertEqual(outputChanges, [true])
        vm.setLiveOutputOn(false)
        vm.setLivePreviewEnabled(true)
        XCTAssertEqual(idleChanges, [false, true])
        XCTAssertEqual(outputChanges, [true, false])
    }

    @MainActor
    func testHiddenScreenAndCameraStillDeliverVirtualCameraFrames() throws {
        let fixture = try SyntheticRecording()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let stage = PreviewStageView()
        var screens = 0
        var cameras = 0
        var secondCameras = 0
        stage.screenPreview.onLivePicture = { _ in screens += 1 }
        stage.cameraPreview.onLivePicture = { _ in cameras += 1 }
        stage.secondCameraPreview.onLivePicture = { _ in secondCameras += 1 }
        for (frame, visible) in [true, false, true].enumerated() {
            stage.screenPreview.displaysLocalFrames = visible
            stage.cameraPreview.displaysLocalFrames = visible
            stage.secondCameraPreview.displaysLocalFrames = visible
            let sample = try fixture.videoSample(at: frame)
            stage.screenPreview.enqueuePreviewSampleBuffer(sample)
            stage.cameraPreview.enqueuePreviewSampleBuffer(sample, width: 640, height: 360)
            stage.secondCameraPreview.setPreviewPicture(fixture.pixels)
            XCTAssertEqual(screens, frame + 1)
            XCTAssertEqual(cameras, frame + 1)
            XCTAssertEqual(secondCameras, frame + 1)
        }
    }
}
