import XCTest
@testable import BlitzRecorderApp

final class BlitzReelsDeliveryTests: XCTestCase {
    private let destination = BlitzReelsReceiptDestination(organizationID: "one", userID: "u", origin: "local")

    func testSendingAMasterMakesAnMP4WithoutChangingLocalExportQuality() {
        var request = EditorExportRecipe.Request(
            preset: .custom, sourceResolution: .p1080, sourceFramesPerSecond: 60,
            customResolution: .p1080, customFramesPerSecond: 60, customVideoQuality: .proRes,
            layout: .horizontal, layoutCount: 1, audioBitrate: 192_000, duration: 10, targetFileSize: nil)
        let local = EditorExportRecipe.make(request)
        XCTAssertTrue(local.profile.videoQuality.requiresQuickTime)
        request.destination = .blitzReels
        let sent = EditorExportRecipe.make(request)
        XCTAssertFalse(sent.profile.videoQuality.requiresQuickTime)
        XCTAssertEqual(sent.profile.resolution, local.profile.resolution)
        XCTAssertEqual(sent.profile.framesPerSecond, local.profile.framesPerSecond)
        request.destination = .file
        XCTAssertEqual(EditorExportRecipe.make(request).profile, local.profile)
    }

    func testModeAndLookPersistAcrossProjectsWithoutCrossingAccounts() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = BlitzReelsDeliveryPreferences(defaults: defaults, destination: destination)
        XCTAssertEqual(preferences.mode, .project)
        preferences.mode = .video
        preferences.look = .houseStyle
        let restored = BlitzReelsDeliveryPreferences(defaults: defaults, destination: destination)
        XCTAssertEqual(restored.mode, .video)
        XCTAssertEqual(restored.look, .houseStyle)
        for other in [BlitzReelsReceiptDestination(organizationID: "one", userID: "v", origin: "local"),
                      BlitzReelsReceiptDestination(organizationID: "one", userID: "u", origin: "other")] {
            let separate = BlitzReelsDeliveryPreferences(defaults: defaults, destination: other)
            XCTAssertEqual(separate.mode, .project)
            XCTAssertEqual(separate.look, .asEdited)
        }
    }

    func testCompletionMatchesOnlyTheChosenLookRevisionAndWorkspace() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BlitzReelsReceipts.Store(takeDirectoryPath: directory.path)
        for look in BlitzReelsHandoffStyleChoice.allCases {
            try store.save(.init(fingerprint: look.rawValue, organizationID: "one", userID: "u", origin: "local",
                storageKey: "k", idempotencyKey: "recorder-layers-id-r12-abcd", fileName: "clip",
                uploaded: true, projectID: look.rawValue, projectURL: "https://example.test/clip",
                lookID: look.autoLookID, editRevision: look == .asEdited ? nil : 12))
        }
        let history = try store.read()
        let other = BlitzReelsReceiptDestination(organizationID: "two", userID: "u", origin: "local")
        for look in BlitzReelsHandoffStyleChoice.allCases {
            XCTAssertEqual(history.completedProject(.init(destination: destination, revision: 12,
                lookID: look.autoLookID))?.projectID, look.rawValue)
            XCTAssertNil(history.completedProject(.init(destination: destination, revision: 1, lookID: look.autoLookID)))
            XCTAssertNil(history.completedProject(.init(destination: other, revision: 12, lookID: look.autoLookID)))
        }
    }

    func testPrivacyAndMissingTracksFallBackToVideoWithoutOfferingOldExports() throws {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        settings.outputDirectory = directory
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let old = directory.appendingPathComponent("old.mov")
        let current = directory.appendingPathComponent("current.mp4")
        for url in [take.screenURL, old, current] { try Data([1]).write(to: url) }
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: take.projectURL)) as? [String: Any])
        document["editRevision"] = 1
        document["sources"] = [["role": "screen", "path": take.screenURL.path, "exists": true]]
        document["exports"] = [old, current].enumerated().map { index, url in
            ["id": UUID().uuidString, "createdAt": ISO8601DateFormatter().string(from: Date()),
             "path": url.path, "format": "mp4", "resolution": "1080p", "framesPerSecond": 30,
             "quality": "high", "editRevision": index] as [String: Any]
        }
        try JSONSerialization.data(withJSONObject: document).write(to: take.projectURL)
        var project = try store.loadRecordingProject(at: take.projectURL)
        func plan() -> BlitzReelsDeliveryPlan { .init(.init(project: project, settings: settings)) }
        XCTAssertEqual(plan().resolve(.project), .project)
        XCTAssertEqual(plan().current, current)
        XCTAssertEqual(plan().files, [old])
        project.editRevision += 1
        XCTAssertNil(plan().current)
        var edits = TimelineEdits.empty
        edits.chromePrivacy = .init(options: .init(enabled: true))
        project.timelineEdits = .init(edits)
        XCTAssertTrue(plan().protected)
        XCTAssertEqual(plan().resolve(.project), .video)
        XCTAssertTrue(plan().files.isEmpty)
        edits.chromePrivacy = nil
        edits.privacyMasks = [.init(id: UUID(), source: .screen, frame: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.2),
                                    start: 0, end: 3, style: .cover)]
        project.timelineEdits = .init(edits)
        XCTAssertTrue(plan().tracks.isEmpty)
        XCTAssertTrue(plan().files.isEmpty)
        project.timelineEdits = .init(.empty)
        try FileManager.default.removeItem(at: take.screenURL)
        XCTAssertEqual(plan().resolve(.project), .video)
    }

    func testProgressStepsReflectActualWorkAndDoNotRestartBetweenLayers() {
        typealias Steps = BlitzReelsActivity.Steps
        let render = Steps(phase: .exporting, includesExport: true, hasUploadedLayers: false)
        XCTAssertEqual(render.labels[render.current], "Export")
        let file = Steps(phase: .preparing, includesExport: false, hasUploadedLayers: false)
        XCTAssertEqual(file.labels[file.current], "Prepare")
        let afterRender = Steps(phase: .preparing, includesExport: true, hasUploadedLayers: false)
        XCTAssertEqual(afterRender.labels[afterRender.current], "Upload")
        let upload = Steps(phase: .uploading, includesExport: false, hasUploadedLayers: false)
        XCTAssertEqual(upload.labels[upload.current], "Upload")
        let nextLayer = Steps(phase: .preparing, includesExport: false, hasUploadedLayers: true)
        XCTAssertEqual(nextLayer.current, upload.current)
        let save = Steps(phase: .saving, includesExport: false, hasUploadedLayers: true)
        XCTAssertEqual(save.labels[save.current], "Save")
    }

    #if DEBUG
    @MainActor
    func testExportStaysWithItsWorkspaceAndCanBeCancelledBeforeAnyUpload() async throws {
        let account = BlitzReelsAccount(
            user: .init(id: "test", email: "studio@example.test", display_name: nil, avatar_url: nil),
            workspaces: ["one", "two"].map { .init(id: $0, name: $0, plan: nil, role: nil, icon_url: nil) },
            default_workspace_id: "one")
        let controller = BlitzReelsHandoffController(connection: .init(preview: account))
        var settings = RecordingSettings()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        settings.outputDirectory = directory
        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        let project = try store.loadRecordingProject(at: take.projectURL)
        let state = EditorExportState()
        controller.exportAndSend(.init(project: project, state: state) {
            try await Task.sleep(for: .seconds(5))
            XCTFail("Cancelled export should not start an upload")
            throw CancellationError()
        })
        state.exportProgress = 0.38
        XCTAssertEqual(controller.fraction, 0.38)
        let activity = controller.transferStatus(try XCTUnwrap(controller.transfer))
        XCTAssertEqual(activity.fraction, 0.38)
        XCTAssertEqual(activity.steps?.labels.first, "Export")
        XCTAssertEqual(activity.steps?.current, 0)
        XCTAssertEqual(controller.transfer?.projectID, project.id)
        controller.selectWorkspace("two")
        XCTAssertEqual(controller.connection.selectedWorkspaceID, "one")
        controller.dismissTransfer()
        XCTAssertTrue(controller.isWorking)
        controller.cancel()
        for _ in 0..<100 where controller.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.phase, .cancelled)
        XCTAssertNil(controller.transfer)
        XCTAssertNil(controller.createURL)
    }
    #endif
}
