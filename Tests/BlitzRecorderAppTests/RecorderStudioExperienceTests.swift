import CoreGraphics
import XCTest
@testable import BlitzRecorderApp

final class RecorderStudioExperienceTests: XCTestCase {
    @MainActor
    func testScreenPermissionIsSharedUntilRefreshedOrSettingsChange() {
        let cache = RecordingReadinessCache()
        var checks = 0
        let check = {
            checks += 1
            return checks > 1
        }
        XCTAssertFalse(cache.hasScreenAccess(.init(token: 1, check: check)))
        XCTAssertFalse(cache.hasScreenAccess(.init(token: 1, check: check)))
        XCTAssertTrue(cache.hasScreenAccess(.init(token: 2, check: check)))
        cache.clear()
        XCTAssertTrue(cache.hasScreenAccess(.init(token: 2, check: check)))
        XCTAssertEqual(checks, 3)
    }

    @MainActor
    func testOnlyChosenInputsGateTheFirstRecording() {
        let camera = PermissionStatusRow(title: "Camera", symbol: "video", status: "authorized",
                                         isActive: true, isBlocked: false, isOptional: false, source: .camera)
        let screen = PermissionStatusRow(title: "Screen", symbol: "display", status: "denied",
                                         isActive: false, isBlocked: false, isOptional: false, source: .screen)
        let mic = PermissionStatusRow(title: "Microphone", symbol: "mic", status: "denied",
                                      isActive: true, isBlocked: true, isOptional: false, source: .microphone)
        XCTAssertTrue(RecordingAccessCover.canContinue(rows: [camera, screen]))
        XCTAssertFalse(RecordingAccessCover.canContinue(rows: [screen]))
        XCTAssertFalse(RecordingAccessCover.canContinue(rows: [camera, mic]))
    }

    func testHiddenCameraAndMutedMicsHaveDifferentCaptureStates() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen, .camera, .systemAudio]
        settings.hiddenSources = [.camera]
        settings.extraCameraAngleIDs = ["angle"]
        settings.extraMicrophoneIDs = ["mic"]
        let summary = StudioCaptureSummary(.init(requested: settings, active: nil, screenAccess: true))
        XCTAssertEqual(summary.title, "Screen + 2 cameras + Mac audio")
        XCTAssertEqual(summary.detail(for: .camera), "Hidden · saved separately")
        XCTAssertEqual(summary.detail(for: .microphone), "Muted · not recorded")
        XCTAssertNil(summary.detail(for: .screen))
        settings.enabledSources.remove(.camera)
        XCTAssertEqual(StudioCaptureSummary(.init(requested: settings, active: nil, screenAccess: true)).title, "Screen + Mac audio")
        XCTAssertEqual(StudioCaptureSummary(.init(requested: settings, active: nil, screenAccess: true)).detail(for: .camera), "Not recorded")
    }

    func testSummaryUsesEffectiveSourcesAndReflectsActiveTakeAfterPermissionsChange() {
        var settings = RecordingSettings()
        settings.savesSourceFiles = false
        settings.enabledSources = [.screen, .systemAudio]
        let planned = StudioCaptureSummary(.init(requested: settings, active: nil, screenAccess: false))
        XCTAssertEqual(planned.output, "Source tracks saved")
        XCTAssertTrue(planned.skipsMacAudio)
        XCTAssertEqual(planned.title, "Screen")
        settings.hiddenSources = [.screen]
        let active = StudioCaptureSummary(.init(requested: settings, active: planned.settings, screenAccess: true))
        XCTAssertTrue(active.skipsMacAudio)
        XCTAssertEqual(active.detail(for: .screen), "Hidden · saved separately")
        let next = StudioCaptureSummary(.init(requested: settings, active: nil, screenAccess: true))
        XCTAssertEqual(next.title, "Screen + Mac audio")
        XCTAssertFalse(next.skipsMacAudio)
    }

    func testFirstRecordingMatchesAnAvailableSceneForEveryFormat() {
        for layout in CaptureLayout.allCases {
            for choice in FirstRecordingSetup.allCases {
                let preset = choice.preset(for: layout)
                XCTAssertTrue(SceneLibrary.presets(for: layout).contains(preset))
                XCTAssertEqual(preset.requiredVideoSources, choice.video)
                XCTAssertEqual(FirstRecordingSetup.selected(in: choice.video), choice)
            }
        }
        XCTAssertNil(FirstRecordingSetup.selected(in: [.microphone]))
    }

    func testCameraOnlyRemovesScreenAudioAndKeepsMicrophoneOptOut() {
        let camera = FirstRecordingSetup.camera.sources(keepingAudioFrom: [.screen, .systemAudio])
        XCTAssertEqual(camera, [.camera])
        let both = FirstRecordingSetup.both.sources(keepingAudioFrom: camera)
        XCTAssertEqual(both, [.screen, .camera])
        XCTAssertEqual(FirstRecordingSetup.screen.sources(keepingAudioFrom: [.camera, .microphone]), [.screen, .microphone])
    }

    @MainActor
    func testDiscreetIsOnlyTheDefaultAndHideRestoresChosenSize() throws {
        let name = "RecorderStudioExperienceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let controls = RecordingControls(defaults: defaults)
        XCTAssertEqual(controls.mode, .discreet)
        controls.mode = .large
        controls.toggleHidden()
        XCTAssertEqual(controls.mode, .hidden)
        XCTAssertEqual(RecordingControls(defaults: defaults).mode, .hidden)
        controls.toggleHidden()
        XCTAssertEqual(controls.mode, .large)
        XCTAssertEqual(RecordingControls(defaults: defaults).mode, .large)
    }

    @MainActor
    func testPreviewIgnoresLateFrameAndBoundsPendingWork() throws {
        let frame = ScenePictures.Frame()
        var replies: [@MainActor (CGImage?) -> Void] = []
        for _ in 0..<4 { frame.update { replies.append($0) } }
        XCTAssertEqual(replies.count, 1)
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        let image = try XCTUnwrap(context?.makeImage())
        frame.clear()
        try XCTUnwrap(replies.first)(image)
        XCTAssertNil(frame.image)
        frame.update { $0(image) }
        XCTAssertNotNil(frame.image)
    }
}
