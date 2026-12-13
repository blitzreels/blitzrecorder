import XCTest
@testable import BlitzRecorderApp

final class RecordingSetupTests: XCTestCase {
    func testProfileRoundTripKeepsDeviceAndStorageChoicesLocal() throws {
        var original = RecordingSettings()
        original.enabledSources = [.screen, .microphone, .systemAudio]
        original.hiddenSources = [.camera]
        original.selectedDisplayID = "private display"
        original.selectedCameraID = "private camera"
        original.selectedMicrophoneID = "private mic"
        original.screenSourceBinding = .display(id: "private display")
        original.outputDirectory = URL(fileURLWithPath: "/private folder")
        original.outputResolution = .p2160
        original.framesPerSecond = 60
        original.chromePrivacy.enabled = true
        original.canvasPadding = 0.08
        original.microphoneGain = 0.6
        let setup = RecordingSetup(.init(settings: original, sceneID: UUID(), countdown: 5, transcribe: false,
                                         controls: .discreet, destination: .library))
        let encoded = try JSONEncoder().encode(setup)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private"))
        let decoded = try JSONDecoder().decode(RecordingSetup.self, from: encoded)
        XCTAssertEqual(setup, decoded)
        var current = RecordingSettings()
        current.selectedCameraID = "current"
        current.screenCrop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let next = decoded.applying(to: current)
        XCTAssertEqual(next.outputDirectory, current.outputDirectory)
        XCTAssertEqual(next.selectedCameraID, current.selectedCameraID)
        XCTAssertEqual(next.screenCrop, current.screenCrop)
        XCTAssertEqual(next.screenSourceBinding, current.screenSourceBinding)
        XCTAssertEqual(next.outputResolution, .p2160)
        XCTAssertEqual(next.framesPerSecond, 60)
        XCTAssertEqual(next.canvasPadding, 0.08)
        XCTAssertTrue(next.chromePrivacy.enabled)
        XCTAssertEqual(next.enabledSources, original.enabledSources)
        XCTAssertEqual(next.hiddenSources, original.hiddenSources)
        XCTAssertEqual(next.microphoneGain, original.microphoneGain)
    }

    func testEstimateUsesSourceTracksAndQuality() {
        var settings = RecordingSettings()
        settings.enabledSources = []
        XCTAssertEqual(RecordingStorageEstimate(settings: settings).bytesPerMinute, 0)
        settings.enabledSources = [.screen]
        let screen = RecordingStorageEstimate(settings: settings).bytesPerMinute
        XCTAssertEqual(screen, Int64(settings.screenBitrate) * 60 / 8)
        settings.outputResolution = .p2160
        let larger = RecordingStorageEstimate(settings: settings).bytesPerMinute
        XCTAssertGreaterThan(larger, screen)
        settings.enabledSources.insert(.microphone)
        XCTAssertGreaterThan(RecordingStorageEstimate(settings: settings).bytesPerMinute, larger)
    }

    func testSearchTargetsNestedSettings() {
        XCTAssertEqual(SettingsResult.search("bitrate").first?.section, .advanced)
        XCTAssertEqual(SettingsResult.search("chrome").first?.section, .effects)
        XCTAssertEqual(SettingsResult.search("microphone access").first?.pane, .permissions)
        XCTAssertEqual(SettingsResult.search("speech model").first?.pane, .transcription)
        XCTAssertEqual(SettingsResult.search("folder").first?.section, .storage)
        XCTAssertTrue(SettingsResult.search("zzzz").isEmpty)
    }

    func testContinueEditingOnlyWhenExportIsBehindTheEdit() {
        let export = RecordingProject.ExportRecord(id: UUID(), createdAt: Date(), path: "/demo.mov",
            format: "mov", resolution: "4K", framesPerSecond: 60, quality: "high", fileSizeBytes: nil, editRevision: 3)
        let entry = RecordingProjectHistory.Entry(id: UUID(), title: "Demo", projectPath: "/demo",
            takeDirectoryPath: "/take", finalVideoPath: export.path, createdAt: nil, updatedAt: Date(), exports: [export])
        let current = LibraryStage.Status(project: entry, revision: 3, shared: true)
        XCTAssertFalse(current.unfinished)
        XCTAssertTrue(LibraryStage.edited.matches(current))
        XCTAssertTrue(LibraryStage.exported.matches(current))
        XCTAssertTrue(LibraryStage.shared.matches(current))
        XCTAssertFalse(LibraryStage.recorded.matches(current))
        XCTAssertTrue(LibraryStage.Status(project: entry, revision: 4, shared: false).unfinished)
        XCTAssertFalse(LibraryStage.Status(project: entry, revision: nil, shared: false).unfinished)
    }

    @MainActor
    func testRestoringOnlyAppliesWhileIdleAndSurvivesRelaunch() throws {
        let suite = "RecordingSetupTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = RecorderStudioConfiguration(defaults: defaults)
        let id = try XCTUnwrap(studio.selectedSceneIDForCurrentLayout())
        var settings = studio.settings
        settings.outputResolution = .p2160
        settings.chromePrivacy.enabled = true
        settings.canvasPadding = 0.08
        let setup = RecordingSetup(.init(settings: settings, sceneID: id, countdown: 3, transcribe: true,
                                         controls: .large, destination: .editor))
        studio.recordingState = { .recording }
        XCTAssertFalse(studio.restoreProfile(setup))
        XCTAssertFalse(studio.settings.chromePrivacy.enabled)
        studio.recordingState = { .idle }
        XCTAssertTrue(studio.restoreProfile(setup))
        let restored = RecorderStudioConfiguration(defaults: defaults)
        XCTAssertEqual(restored.settings.outputResolution, .p2160)
        XCTAssertTrue(restored.settings.chromePrivacy.enabled)
        XCTAssertEqual(restored.settings.canvasPadding, 0.08)
    }

    @MainActor
    func testLibraryOpensTheRequestedExportDestinationForTheSelectedRecording() throws {
        let suite = "LibraryOutputTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        defer { vm.prepareForWindowClose() }
        vm.hasSeparateEditorWindow = true
        var requests: [EditorWindowRequest] = []
        vm.onOpenEditorWindow = { requests.append($0) }
        let entry = RecordingProjectHistory.Entry(id: UUID(), title: "Test", projectPath: "/test",
            takeDirectoryPath: "/take", finalVideoPath: nil, createdAt: nil, updatedAt: Date(), exports: [])
        vm.shareProject(entry)
        vm.exportProject(entry)
        XCTAssertEqual(requests.map(\.destination), [.link, .file])
        XCTAssertTrue(requests.allSatisfy { $0.presentsExport && $0.project == entry })
    }
}
