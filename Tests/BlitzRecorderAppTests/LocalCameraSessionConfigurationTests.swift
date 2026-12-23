@testable import BlitzRecorderApp
import AVFoundation
import CoreMedia
import XCTest

final class LocalCameraSessionConfigurationTests: XCTestCase {
    func testVirtualOutputCannotFeedTheRecorder() throws {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .video, position: .unspecified
        ).devices
        let outputs = devices.filter { $0.modelID.hasPrefix("BlitzRecorder Camera") }
        guard !outputs.isEmpty else { throw XCTSkip("Virtual output is not published") }
        for output in outputs {
            XCTAssertFalse(CaptureDeviceCatalog.localCameraOptions().contains { $0.id == output.uniqueID })
            var settings = RecordingSettings()
            settings.selectedCameraID = output.uniqueID
            XCTAssertNil(LocalCameraSessionConfiguration.selectedCamera(settings: settings, fallbackToDefault: false))
            XCTAssertNotEqual(LocalCameraSessionConfiguration.selectedCamera(settings: settings)?.uniqueID, output.uniqueID)
        }
    }

    func testOnlyRecorderOutputsAreExcluded() {
        for name in ["BlitzRecorder Camera", "BlitzRecorder Camera (16:9)", "BlitzRecorder Camera (9:16)"] {
            XCTAssertTrue(CaptureDeviceCatalog.isRecorderOutput(("camera", name, "Renamed")))
            XCTAssertTrue(CaptureDeviceCatalog.isRecorderOutput(("camera", "Unknown", name)))
        }
        XCTAssertTrue(CaptureDeviceCatalog.isRecorderOutput(("mic", "", "BlitzRecorder Microphone")))
        XCTAssertTrue(CaptureDeviceCatalog.isRecorderOutput((VirtualMicrophoneOutput.uid, "", "Renamed")))
        XCTAssertFalse(CaptureDeviceCatalog.isRecorderOutput(("camera", "OBS Camera Extension", "OBS Virtual Camera")))
        XCTAssertFalse(CaptureDeviceCatalog.isRecorderOutput(("mic", "USB", "USB Microphone")))
    }

    func testStoredVirtualMicIsNotRestoredAsInput() throws {
        let suite = "VirtualInputs.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = RecordingSettings()
        settings.selectedMicrophoneID = VirtualMicrophoneOutput.uid
        settings.selectedMicrophoneName = "BlitzRecorder Microphone"
        settings.extraMicrophoneIDs = ["USB", VirtualMicrophoneOutput.uid]
        RecordingSettingsStore.save(settings, defaults: defaults)
        let restored = RecordingSettingsStore.load(defaults: defaults)
        XCTAssertNil(restored.selectedMicrophoneID)
        XCTAssertNil(restored.selectedMicrophoneName)
        XCTAssertEqual(restored.extraMicrophoneIDs, ["USB"])
    }

    func testSamePhoneHasDistinctProviderLabels() {
        let local = SourceOption(id: "apple", name: "iPhone (Continuity)", cameraKind: .continuity)
        XCTAssertEqual(CameraOptionName.local(local), "Continuity · iPhone")
        XCTAssertEqual(CameraOptionName.companion("iPhone"), "BlitzRecorder · iPhone")
    }

    func testAutomaticCameraUsesMacOSDefaultCamera() throws {
        guard let systemDefault = AVCaptureDevice.default(for: .video) else {
            throw XCTSkip("No macOS default camera is available.")
        }

        let selected = LocalCameraSessionConfiguration.selectedCamera(
            settings: RecordingSettings()
        )

        if !CaptureDeviceCatalog.isCameraInput(systemDefault) {
            XCTAssertNotEqual(selected?.uniqueID, systemDefault.uniqueID)
        } else {
            XCTAssertEqual(selected?.uniqueID, systemDefault.uniqueID)
        }
    }

    func testFormatSortKeyPrefers30FpsOver60FpsWhenRecordingBelow60Fps() {
        for targetFPS in [24, 30] {
            let key30 = LocalCameraSessionConfiguration.cameraFormatSortKey(
                width: 1920, height: 1080, maxFrameRate: 30, targetFPS: targetFPS
            )
            let key60 = LocalCameraSessionConfiguration.cameraFormatSortKey(
                width: 1920, height: 1080, maxFrameRate: 60, targetFPS: targetFPS
            )
            XCTAssertLessThan(key30, key60, "Expected 30 fps format to beat 60 fps format for \(targetFPS) fps take")
        }
    }

    func testFormatSortKeyPrefers60FpsWhenRecordingAt60Fps() {
        let key30 = LocalCameraSessionConfiguration.cameraFormatSortKey(
            width: 1920, height: 1080, maxFrameRate: 30, targetFPS: 60
        )
        let key60 = LocalCameraSessionConfiguration.cameraFormatSortKey(
            width: 1920, height: 1080, maxFrameRate: 60, targetFPS: 60
        )
        XCTAssertLessThan(key60, key30)
    }

    func testContinuityFrameDurationCapAppliesOnlyBelow60FpsAndLiftsAt60Fps() {
        let fps60 = CMTime(value: 1, timescale: 60)
        let fps30 = CMTime(value: 1, timescale: 30)
        let fps24 = CMTime(value: 1, timescale: 24)

        XCTAssertTrue(LocalCameraSessionConfiguration.continuityFrameDurationNeedsUpdate(
            currentMin: fps60, targetDuration: fps30, fps: 30
        ))
        XCTAssertFalse(LocalCameraSessionConfiguration.continuityFrameDurationNeedsUpdate(
            currentMin: fps30, targetDuration: fps30, fps: 30
        ))
        XCTAssertTrue(LocalCameraSessionConfiguration.continuityFrameDurationNeedsUpdate(
            currentMin: fps30, targetDuration: fps24, fps: 24
        ))
        XCTAssertFalse(LocalCameraSessionConfiguration.continuityFrameDurationNeedsUpdate(
            currentMin: fps60, targetDuration: fps60, fps: 60
        ))
        XCTAssertFalse(LocalCameraSessionConfiguration.continuityFrameDurationNeedsUpdate(
            currentMin: .invalid, targetDuration: fps60, fps: 60
        ))
        XCTAssertTrue(LocalCameraSessionConfiguration.continuityFrameDurationNeedsUpdate(
            currentMin: fps30, targetDuration: fps60, fps: 60
        ))
    }

    func testFrameHealthMonitorFlagsDroppedFramesAndStallsOnContinuityCamera() {
        var healthy = LocalCameraFrameHealthMonitor()
        let context = LocalCameraFrameHealthMonitor.Context(
            cameraName: "iPhone Camera",
            isContinuityCamera: true,
            expectedFPS: 30
        )
        for index in 0..<120 {
            let issue = healthy.recordFrame(at: Double(index) / 30.0, context: context)
            XCTAssertNil(issue)
        }

        var choppy = LocalCameraFrameHealthMonitor()
        var detected: LocalCameraFrameHealthIssue?
        var t = 0.0
        for cycle in 0..<5 {
            for _ in 0..<10 {
                t += 1.0 / 60.0
                if let issue = choppy.recordFrame(at: t, context: context) {
                    detected = issue
                }
            }
            t += 0.55
            if let issue = choppy.recordFrame(at: t, context: context), cycle >= 2 {
                detected = issue
            }
        }
        XCTAssertNotNil(detected)
        XCTAssertTrue(detected?.isContinuityCamera == true)
        XCTAssertTrue(detected?.recordingWarning.contains("BlitzRecorder Camera") == true)
    }
}
