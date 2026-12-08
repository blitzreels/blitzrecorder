import AVFoundation
import Foundation
import BlitzRecorderCore
@testable import BlitzRecorderApp
import XCTest

@MainActor
final class RecorderCoordinatorAccessTests: XCTestCase {
    func testOnlyRecordModeKeepsIdleCaptureResourcesActive() {
        XCTAssertTrue(RecorderViewModel.StudioMode.record.keepsIdleCaptureResourcesActive)
        XCTAssertFalse(RecorderViewModel.StudioMode.projects.keepsIdleCaptureResourcesActive)
        XCTAssertFalse(RecorderViewModel.StudioMode.edit.keepsIdleCaptureResourcesActive)
    }

    func testProjectsIsTheDefaultHomeEvenBeforeFirstRecording() throws {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        var settings = viewModel.settings
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true
        viewModel.settings = settings
        viewModel.refreshRecentProjects()

        XCTAssertTrue(viewModel.canShowProjects)
        XCTAssertEqual(viewModel.studioMode, .projects)
        viewModel.showRecorder()
        viewModel.showProjects()
        guard case .projects = viewModel.studioMode else {
            XCTFail("Expected the empty project library to remain accessible")
            return
        }

        _ = try TakeFileStore().createTake(settings: settings)
        viewModel.refreshRecentProjects()

        XCTAssertTrue(viewModel.canShowProjects)
        viewModel.showProjects()
        guard case .projects = viewModel.studioMode else {
            XCTFail("Expected Projects to unlock after a project is recorded")
            return
        }
    }

    func testScreenCaptureAndSceneAdjustmentsRemainAvailableDuringRecordingAndPause() {
        let defaults = temporaryDefaults()
        let viewModel = RecorderViewModel(
            coordinator: RecorderCoordinator(
                accessController: AccessController(defaults: defaults),
                defaults: defaults
            ),
            previewStage: PreviewStageView()
        )

        viewModel.applyState(.recording)
        XCTAssertTrue(viewModel.canAdjustScreenCapture)
        XCTAssertTrue(viewModel.canEditScene)
        let liveDisplay = ScreenSourceBinding.display(id: "live-display")
        viewModel.setScreenSource(liveDisplay)
        XCTAssertEqual(viewModel.settings.screenSourceBinding, liveDisplay)

        viewModel.applyState(.paused)
        XCTAssertTrue(viewModel.canAdjustScreenCapture)
        XCTAssertTrue(viewModel.canEditScene)

        viewModel.applyState(.finishing)
        XCTAssertFalse(viewModel.canAdjustScreenCapture)
        XCTAssertFalse(viewModel.canEditScene)
    }

    func testRecordingStartIsNotBlockedByLegacyExportCount() {
        let defaults = temporaryDefaults()
        let access = AccessController(defaults: defaults)
        defaults.set(100, forKey: "access.usedFreeExports")

        XCTAssertTrue(access.canRenderExport)
    }

    func testReadinessDetailsOpenPermissionsWhenAccessIsFree() {
        let defaults = temporaryDefaults()
        let access = AccessController(defaults: defaults)
        defaults.set(100, forKey: "access.usedFreeExports")

        let coordinator = RecorderCoordinator(accessController: access, defaults: defaults)
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        var presentedPane: SettingsPane?
        viewModel.onPresentSettings = { presentedPane = $0 }

        viewModel.openReadinessDetails()

        XCTAssertEqual(presentedPane, .permissions)
    }

    func testPickedScreenDoesNotBlockReadinessForSystemAudioPreflight() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen, .systemAudio]
        settings.usesPickedScreenContent = true

        let system = TestRecordingPermissionSystem()
        system.screenCaptureAccess = false
        let blockers = PermissionGate(system: system).blockers(for: settings)

        XCTAssertFalse(blockers.contains { $0.source == .systemAudio })
    }

    func testSystemAudioOnlyDoesNotBlockReadinessForScreenPreflight() {
        var settings = RecordingSettings()
        settings.enabledSources = [.systemAudio]

        let system = TestRecordingPermissionSystem()
        system.screenCaptureAccess = false
        let blockers = PermissionGate(system: system).blockers(for: settings)

        XCTAssertTrue(blockers.isEmpty)
    }

    func testSystemAudioPermissionStatusRequiresScreenCaptureGrant() {
        var settings = RecordingSettings()
        settings.enabledSources = [.systemAudio]
        let system = TestRecordingPermissionSystem()
        system.screenCaptureAccess = false
        let gate = PermissionGate(system: system)

        XCTAssertEqual(gate.status(.init(source: .systemAudio, settings: settings)), "needs Screen Recording access")

        system.screenCaptureAccess = true
        XCTAssertEqual(gate.status(.init(source: .systemAudio, settings: settings)), "allowed")
    }

    func testOnboardingContinuesAfterGrantsBeforeScreenSourceIsPicked() {
        let settings = RecordingSettings()
        let gate = PermissionGate(system: TestRecordingPermissionSystem())
        let readiness = RecordingStartGate.readiness(
            permission: gate.readiness(for: settings),
            settings: settings,
            hasActiveScreenSourceSelection: false,
            remoteBlocker: nil
        )
        let rows = PermissionStatusRows.make(.init(
            settings: settings,
            readiness: readiness,
            hasPersistentScreenCaptureAccess: gate.hasScreenCaptureAccess,
            appName: "BlitzRecorder",
            hasAccessibilityAccess: gate.hasAccessibilityAccess,
            status: { source, _ in gate.status(.init(source: source, settings: settings)) }
        ))

        XCTAssertFalse(readiness.isReady)
        XCTAssertTrue(RecordingAccessCover.canContinue(rows: rows))
    }

    func testScreenSourceSelectionMakesBindingTheSinglePersistentTruth() {
        var settings = RecordingSettings()
        settings.usesPickedScreenContent = true
        settings.selectedDisplayID = "old-display"
        settings.screenCrop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let selection = ScreenSourceSelection()
        let binding = ScreenSourceBinding.display(id: "new-display")

        let updated = selection.selectBinding(
            ScreenSourceSelection.BindingRequest(binding: binding, settings: settings)
        )

        XCTAssertEqual(updated.screenSourceBinding, binding)
        XCTAssertEqual(updated.selectedDisplayID, "new-display")
        XCTAssertFalse(updated.usesPickedScreenContent)
        XCTAssertNil(updated.screenCrop)
        XCTAssertNil(selection.pickedContentFilter)
    }

    func testPermissionGateRequestsScreenAccessOnlyOncePerSession() {
        let system = TestRecordingPermissionSystem()
        system.screenCaptureAccess = false
        let gate = PermissionGate(system: system)

        XCTAssertFalse(gate.requestScreenCaptureAccessIfNeeded())
        XCTAssertFalse(gate.requestScreenCaptureAccessIfNeeded())
        XCTAssertEqual(system.screenCaptureRequestCount, 1)
    }

    func testScreenRequestLeavesSettingsUnderUserControl() async {
        let system = TestRecordingPermissionSystem()
        system.screenCaptureAccess = false
        let gate = PermissionGate(system: system)

        let first = await gate.requestScreenCaptureAccess()
        let second = await gate.requestScreenCaptureAccess()

        XCTAssertEqual(first.status, .needsSettings)
        XCTAssertEqual(second.status, .needsSettings)
        XCTAssertEqual(system.screenCaptureRequestCount, 1)
        XCTAssertTrue(system.openedPanes.isEmpty)
    }

    func testAccessibilityRequestLeavesSettingsUnderUserControl() async {
        let system = TestRecordingPermissionSystem()
        system.accessibilityAccess = false
        let gate = PermissionGate(system: system)

        let first = await gate.requestAccessibilityAccessForWindowControls()
        let second = await gate.requestAccessibilityAccessForWindowControls()

        XCTAssertEqual(first.status, .needsSettings)
        XCTAssertEqual(second.status, .needsSettings)
        XCTAssertEqual(system.accessibilityRequestCount, 1)
        XCTAssertTrue(system.openedPanes.isEmpty)
    }

    func testShutdownStopsPendingPermissionRequest() async throws {
        let system = TestRecordingPermissionSystem()
        system.screenCaptureAccess = false
        let gate = PermissionGate(system: system)
        let request = Task { await gate.requestScreenCaptureAccess() }

        try await Task.sleep(for: .milliseconds(20))
        gate.stopRequestingPermissions()

        let result = await request.value
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertTrue(system.openedPanes.isEmpty)
    }

    func testRecordingSessionOwnsPreparationAndExportTransitions() {
        let session = RecordingSession()
        let outputAccess = OutputDirectoryAccess(
            url: FileManager.default.temporaryDirectory,
            usesSecurityScopedBookmark: false
        )

        XCTAssertTrue(session.beginPreparation(
            RecordingSession.PreparationRequest(outputDirectoryAccess: outputAccess)
        ))
        XCTAssertEqual(session.state, .starting)
        session.failPreparation()
        XCTAssertEqual(session.state, .idle)
        XCTAssertTrue(session.beginExport())
        XCTAssertTrue(session.isExporting)
        XCTAssertEqual(session.state, .idle)
        XCTAssertFalse(session.beginExport())
        session.finishExport()
        XCTAssertFalse(session.isExporting)
        XCTAssertEqual(session.state, .idle)
    }

    func testDisplayAutoIsNotConcreteScreenSelection() {
        XCTAssertFalse(ScreenSourceBinding.display(id: nil).isConcreteSelection)
        XCTAssertTrue(ScreenSourceBinding.display(id: "display-1").isConcreteSelection)
    }

    func testScreenSourceBlockerSummaryDoesNotCallPickerStatePermissionRequired() {
        let blockers = [
            PermissionBlocker(
                source: .screen,
                permission: "Screen source",
                status: "no app or screen picked",
                recovery: "Pick a screen or app to record."
            )
        ]

        XCTAssertEqual(blockers.shortSummary, "Pick a screen or app to record")
        XCTAssertEqual(
            blockers.first?.sentence,
            "Screen blocked by Screen source: no app or screen picked. Pick a screen or app to record."
        )
    }

    func testSelectedScreenSourceBlockerSeparatesSelectionFromPermission() {
        let blocker = PermissionBlocker(
            source: .screen,
            permission: "Screen & System Audio Recording",
            status: "source selected; full-capture access inactive",
            recovery: "Use Pick Screen for picker-based capture."
        )

        XCTAssertEqual(
            blocker.sentence,
            "Screen source selected; full-capture access is inactive. Use Pick Screen for picker-based capture."
        )
    }

    func testSystemAudioBlockerDoesNotBlameScreenSourceSelection() {
        let blocker = PermissionBlocker(
            source: .systemAudio,
            permission: "Screen & System Audio Recording",
            status: "Mac audio capture needs Screen Recording access",
            recovery: "macOS lists this under Screen Recording; enable it there or turn System Audio off."
        )

        XCTAssertEqual(
            blocker.sentence,
            "System Audio needs Screen Recording access. macOS lists this under Screen Recording; enable it there or turn System Audio off."
        )
    }

    func testSystemAudioOnlySummaryNamesMacAudioInsteadOfScreenSelection() {
        let blockers = [
            PermissionBlocker(
                source: .systemAudio,
                permission: "Screen & System Audio Recording",
                status: "Mac audio capture needs Screen Recording access",
                recovery: "macOS lists this under Screen Recording; enable it there or turn System Audio off."
            )
        ]

        XCTAssertEqual(blockers.shortSummary, "Mac audio needs Screen Recording")
    }

    func testScreenOnlySelectedSourceSummaryOffersPickerInsteadOfPermissionOnly() {
        let blockers = [
            PermissionBlocker(
                source: .screen,
                permission: "Screen & System Audio Recording",
                status: "source selected; full-capture access inactive",
                recovery: "Use Pick Screen for picker-based capture."
            )
        ]

        XCTAssertEqual(blockers.shortSummary, "Pick again or enable Screen Recording")
    }

    func testSelectedScreenSourceWithoutPersistentAccessSuggestsPickerWhenSystemAudioOff() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.usesPickedScreenContent = false
        settings.screenSourceBinding = .display(id: "display-1")

        XCTAssertTrue(RecordingStartGate.shouldSuggestScreenPicker(
            readiness: screenCaptureReadiness,
            settings: settings
        ))
    }

    func testSelectedScreenSourceWithoutPersistentAccessStillSuggestsPickerWhenSystemAudioOn() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen, .systemAudio]
        settings.usesPickedScreenContent = false
        settings.screenSourceBinding = .display(id: "display-1")

        XCTAssertTrue(RecordingStartGate.shouldSuggestScreenPicker(
            readiness: screenCaptureReadiness,
            settings: settings
        ))
    }

    func testViewModelAppliesSavedOutputAfterStopWarning() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        let outputURL = temporaryDirectory().appendingPathComponent("final-video.mp4")
        let sourceTakeURL = temporaryDirectory().appendingPathComponent("source-take", isDirectory: true)

        viewModel.applySavedRecordingOutput(
            SavedRecordingOutput(
                url: outputURL,
                sourceDirectory: sourceTakeURL,
                warning: "Some sources stopped with errors: System Audio: Capture stream stopped: display went away"
            )
        )

        XCTAssertEqual(viewModel.lastExportedURL, outputURL)
        XCTAssertEqual(viewModel.lastExportedSourceTakeURL?.path, sourceTakeURL.path)
        XCTAssertEqual(
            viewModel.lastExportWarning,
            "Some sources stopped with errors: System Audio: Capture stream stopped: display went away"
        )
        XCTAssertNil(viewModel.idleStatusMessage)
    }

    func testViewModelKeepsRecorderOpenForSavedOutputWithProject() throws {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true
        let take = try TakeFileStore().createTake(settings: settings)
        let outputURL = take.scratchDirectory.appendingPathComponent("final.mov")

        viewModel.applySavedRecordingOutput(
            SavedRecordingOutput(url: outputURL, sourceDirectory: take.scratchDirectory, warning: nil)
        )

        XCTAssertNotNil(viewModel.lastExportedProject)
        guard case .record = viewModel.studioMode else {
            XCTFail("Expected saved project output to keep Record open")
            return
        }
    }

    func testFinishedProjectCanOpenEditorAndExportBeforeAnyVideoExport() throws {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true
        let take = try TakeFileStore().createTake(settings: settings)
        vm.applyPostRecordingProjectOutput(.init(
            projectURL: take.projectURL,
            sourceDirectory: take.scratchDirectory,
            warning: nil
        ))

        XCTAssertNil(vm.lastExportedURL)
        XCTAssertTrue(vm.canOpenEditor)
        XCTAssertEqual(vm.studioMode, .projects, "A finished take opens in the library")
        XCTAssertEqual(vm.projectLibraryNavigation.selectedProjectIDs, [try XCTUnwrap(vm.lastExportedProject?.id)])
        vm.openEditor()
        XCTAssertEqual(vm.studioMode, .edit)
        XCTAssertFalse(vm.exports.isEditorExportPresented)
        vm.closeEditor()
        vm.openEditorForExport()
        XCTAssertEqual(vm.studioMode, .edit)
        XCTAssertTrue(vm.exports.isEditorExportPresented)
        XCTAssertEqual(vm.lastExportedSourceTakeURL, take.scratchDirectory)
    }

    func testViewModelKeepsEditorOpenAfterProjectExport() throws {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.savesSourceFiles = true
        let take = try TakeFileStore().createTake(settings: settings)
        let outputURL = take.scratchDirectory.appendingPathComponent("editor-export.mov")
        viewModel.studioMode = .edit

        viewModel.applySavedRecordingOutput(
            SavedRecordingOutput(url: outputURL, sourceDirectory: take.scratchDirectory, warning: nil)
        )

        XCTAssertEqual(viewModel.studioMode, .edit)
        XCTAssertEqual(viewModel.exports.lastExportSucceededURL, outputURL)
    }

    func testEditorSceneCorrectionSupportsUndoAndRedo() throws {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        var settings = RecordingSettings()
        settings.outputDirectory = temporaryDirectory()
        settings.enabledSources = [.screen, .camera, .microphone]
        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try Data().write(to: take.screenURL)
        try Data().write(to: take.cameraURL)
        let project = try XCTUnwrap(store.loadProjectHistory(settings: settings).entries.first)
        viewModel.openProject(project)

        XCTAssertTrue(viewModel.applyProjectSceneCorrection(.init(eventIndex: 0, correction: .cameraOnly)))
        XCTAssertTrue(viewModel.canUndoEditor)
        XCTAssertEqual(
            Set(try XCTUnwrap(viewModel.lastExportedProject?.sceneEvents.first).scene.enabledSources),
            ["Camera", "Microphone"]
        )

        viewModel.undoEditor()

        XCTAssertTrue(viewModel.canRedoEditor)
        XCTAssertEqual(
            Set(try XCTUnwrap(viewModel.lastExportedProject?.sceneEvents.first).scene.enabledSources),
            ["Camera", "Microphone", "Screen"]
        )

        viewModel.redoEditor()

        XCTAssertTrue(viewModel.canUndoEditor)
        XCTAssertEqual(
            Set(try XCTUnwrap(viewModel.lastExportedProject?.sceneEvents.first).scene.enabledSources),
            ["Camera", "Microphone"]
        )
    }

    func testViewModelAppliesRecoveryOutputAndClearsSavedOutput() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        let outputURL = temporaryDirectory().appendingPathComponent("final-video.mp4")
        let recoveryURL = temporaryDirectory().appendingPathComponent("source-take", isDirectory: true)

        viewModel.applySavedRecordingOutput(
            SavedRecordingOutput(url: outputURL, sourceDirectory: nil, warning: nil)
        )
        viewModel.applyRecoveryOutput(
            RecordingRecoveryOutput(
                takeDirectory: recoveryURL,
                reason: "Export failed: no video track",
                canRetryExport: true
            )
        )

        XCTAssertNil(viewModel.lastExportedURL)
        XCTAssertNil(viewModel.lastExportedSourceTakeURL)
        XCTAssertNil(viewModel.lastExportWarning)
        XCTAssertEqual(viewModel.lastRecoveryOutput?.takeDirectory.path, recoveryURL.path)
        XCTAssertEqual(viewModel.lastRecoveryOutput?.reason, "Export failed: no video track")
        XCTAssertEqual(viewModel.lastRecoveryOutput?.canRetryExport, true)
    }

    func testAppOnlyCaptureToggleRestoresLastApplicationSource() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        let appBinding = ScreenSourceBinding(
            kind: .application,
            displayID: "display-1",
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            processID: 123,
            windowID: nil,
            windowTitle: nil
        )

        viewModel.setScreenSource(appBinding)
        XCTAssertEqual(viewModel.settings.screenSourceBinding, appBinding)
        XCTAssertTrue(viewModel.canUseAppOnlyCapture)

        viewModel.setAppOnlyCapture(false)
        XCTAssertEqual(viewModel.settings.screenSourceBinding?.kind, .display)
        XCTAssertEqual(viewModel.settings.screenSourceBinding?.displayID, "display-1")

        viewModel.setAppOnlyCapture(true)
        XCTAssertEqual(viewModel.settings.screenSourceBinding, appBinding)
    }

    func testDisablingScreenKeepsSavedBindingInactive() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        let appBinding = ScreenSourceBinding(
            kind: .application,
            displayID: "display-1",
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            processID: 123,
            windowID: nil,
            windowTitle: nil
        )

        viewModel.setScreenSource(appBinding)
        XCTAssertTrue(viewModel.isSourceConfigured(.screen))

        viewModel.toggleSource(.screen)
        XCTAssertFalse(viewModel.isSourceConfigured(.screen))

        XCTAssertEqual(viewModel.settings.screenSourceBinding, appBinding)
        XCTAssertFalse(viewModel.settings.usesPickedScreenContent)
        XCTAssertFalse(coordinator.hasActivePickedScreenContent)
    }

    func testStartingStateClearsPostRecordingStatus() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())

        viewModel.applySavedRecordingOutput(
            SavedRecordingOutput(
                url: temporaryDirectory().appendingPathComponent("final-video.mp4"),
                sourceDirectory: nil,
                warning: "Warning"
            )
        )
        viewModel.applyRecoveryOutput(
            RecordingRecoveryOutput(
                takeDirectory: temporaryDirectory(),
                reason: "Export failed",
                canRetryExport: true
            )
        )

        viewModel.applyState(.starting)

        XCTAssertNil(viewModel.lastExportedURL)
        XCTAssertNil(viewModel.lastExportedSourceTakeURL)
        XCTAssertNil(viewModel.lastExportWarning)
        XCTAssertNil(viewModel.lastRecoveryOutput)
    }

    func testStartingStateTellsUserRecordingHasNotStarted() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())

        viewModel.applyState(.starting)

        XCTAssertEqual(viewModel.sessionProgressTitle, "Getting Ready")
        XCTAssertEqual(
            viewModel.sessionProgressDetail,
            "Not recording yet. Hang on while BlitzRecorder prepares capture."
        )
        XCTAssertEqual(viewModel.session.elapsedSeconds, 0)
    }

    func testScreenFullscreenPresetDoesNotFitTargetWindowAutomatically() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        var messages: [String] = []
        coordinator.onMessage = { messages.append($0) }
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())

        viewModel.setScenePreset(.screenFullscreen)

        XCTAssertTrue(viewModel.settings.enabledSources.contains(.screen))
        XCTAssertTrue(viewModel.settings.enabledSources.contains(.camera))
        XCTAssertTrue(viewModel.settings.hiddenSources.contains(.camera))
        XCTAssertNil(viewModel.settings.screenCrop)
        XCTAssertTrue(messages.isEmpty)
    }

    func testFillingSelectedScreenLayerUsesAvailableSlotWithoutTargetWindow() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.layout = .vertical
        settings.enabledSources = [.screen, .camera]
        settings.sceneLayout.screenFrame = CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        RecordingSettingsStore.save(settings, defaults: defaults)

        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        var messages: [String] = []
        coordinator.onMessage = { messages.append($0) }
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())

        viewModel.selectSource(.screen)
        viewModel.fitSelectedLayer()

        XCTAssertRect(
            viewModel.settings.sceneLayout.screenFrame,
            equals: SceneSlotGeometry.screenSlot(
                in: settings.sceneLayout,
                enabledSources: settings.enabledSources
            )
        )
        XCTAssertTrue(messages.isEmpty)
    }

    func testScreenWindowFitControlsRequireAccessibility() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = ScreenSourceBinding(
            kind: .window,
            displayID: nil,
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            processID: nil,
            windowID: 42,
            windowTitle: "Landing Page"
        )

        XCTAssertFalse(ScreenWindowFit.canShowFitControls(.init(
            settings: settings,
            targetWindowInfo: nil,
            hasAccessibilityAccess: false,
            canAdjustScreenCapture: true
        )))
    }

    func testScreenWindowFitControlsShowForWindowBindingWithAccessibility() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = ScreenSourceBinding(
            kind: .window,
            displayID: nil,
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            processID: nil,
            windowID: 42,
            windowTitle: "Landing Page"
        )

        XCTAssertTrue(ScreenWindowFit.canShowFitControls(.init(
            settings: settings,
            targetWindowInfo: nil,
            hasAccessibilityAccess: true,
            canAdjustScreenCapture: true
        )))
    }

    func testPersistentWindowSupportsScalingWithoutActivePickerSession() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = ScreenSourceBinding(
            kind: .window,
            displayID: nil,
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            processID: nil,
            windowID: 42,
            windowTitle: "Landing Page"
        )

        XCTAssertTrue(ScreenWindowFit.supportsScaling(.init(
            settings: settings,
            hasActivePickerSelection: false,
            activePickedKind: nil
        )))
    }

    func testDisplayDoesNotSupportWindowScaling() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = .display(id: "display-1")

        XCTAssertFalse(ScreenWindowFit.supportsScaling(.init(
            settings: settings,
            hasActivePickerSelection: true,
            activePickedKind: nil
        )))
    }

    func testScreenWindowFitControlsShowForApplicationBindingWithAccessibility() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = ScreenSourceBinding(
            kind: .application,
            displayID: nil,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            processID: nil,
            windowID: nil,
            windowTitle: nil
        )

        XCTAssertTrue(ScreenWindowFit.canShowFitControls(.init(
            settings: settings,
            targetWindowInfo: nil,
            hasAccessibilityAccess: true,
            canAdjustScreenCapture: true
        )))
    }

    func testScreenWindowFitControlsShowForPickedScreenContentWithAccessibility() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.usesPickedScreenContent = true
        settings.screenSourceBinding = ScreenSourceBinding(
            kind: .window,
            displayID: nil,
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            processID: nil,
            windowID: 42,
            windowTitle: "Landing Page"
        )

        XCTAssertTrue(ScreenWindowFit.canShowFitControls(.init(
            settings: settings,
            targetWindowInfo: nil,
            hasAccessibilityAccess: true,
            canAdjustScreenCapture: true
        )))
    }

    func testScreenWindowFitControlsHideForPickedDisplay() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.usesPickedScreenContent = true
        settings.screenSourceBinding = .display(id: "display-1")

        XCTAssertFalse(ScreenWindowFit.canShowFitControls(.init(
            settings: settings,
            targetWindowInfo: nil,
            hasAccessibilityAccess: true,
            canAdjustScreenCapture: true
        )))
    }

    func testScreenWindowFitControlsShowForLegacyPickedContentWithoutBinding() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.usesPickedScreenContent = true
        settings.screenSourceBinding = nil

        XCTAssertTrue(ScreenWindowFit.canShowFitControls(.init(
            settings: settings,
            targetWindowInfo: nil,
            hasAccessibilityAccess: true,
            canAdjustScreenCapture: true
        )))
    }

    func testWindowOnlyDoesNotFallbackToAppCaptureWhenNoWindowSourceExists() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = ScreenSourceBinding(
            kind: .application,
            displayID: nil,
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome",
            processID: nil,
            windowID: nil,
            windowTitle: nil
        )
        RecordingSettingsStore.save(settings, defaults: defaults)
        let viewModel = RecorderViewModel(
            coordinator: RecorderCoordinator(
                accessController: AccessController(defaults: defaults),
                defaults: defaults
            ),
            previewStage: PreviewStageView()
        )
        viewModel.availableScreenSources = [
            ScreenSourceOption(
                binding: .display(id: "display-1"),
                title: "Display 1",
                subtitle: "",
                systemImage: "display",
                icon: nil
            )
        ]

        viewModel.setWindowOnlyCapture()

        XCTAssertEqual(viewModel.settings.screenSourceBinding?.kind, .application)
        XCTAssertEqual(viewModel.settings.screenSourceBinding?.applicationName, "Google Chrome")
        XCTAssertEqual(viewModel.detailMessage, "No window source available for Google Chrome.")
    }

    func testWindowOnlyPrefersFocusedWindowOverOldDisplaySource() throws {
        let displayBinding = ScreenSourceBinding.display(id: "display-1")
        let windowBinding = ScreenSourceBinding(
            kind: .window,
            displayID: "display-1",
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            processID: 123,
            windowID: 42,
            windowTitle: "BlitzRecorder"
        )
        let selection = ScreenSourceCatalog.preferredWindowBinding(
            context: WindowSourceSelectionContext(
                currentSource: displayBinding,
                targetWindow: TargetWindowInfo(
                    processID: 123,
                    appName: "Safari",
                    windowTitle: "BlitzRecorder",
                    frame: CGRect(x: 0, y: 0, width: 1280, height: 720)
                ),
                availableSources: [
                    ScreenSourceOption(
                        binding: displayBinding,
                        title: "Display 1",
                        subtitle: "Everything on this display",
                        systemImage: "display",
                        icon: nil
                    ),
                    ScreenSourceOption(
                        binding: windowBinding,
                        title: "BlitzRecorder",
                        subtitle: "Safari - only this window",
                        systemImage: "app.window",
                        icon: nil
                    )
                ]
            )
        )

        XCTAssertEqual(try XCTUnwrap(selection), windowBinding)
    }

    func testWindowOnlyReplacesOldDisplayWithFocusedWindowSource() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = .display(id: "display-1")
        RecordingSettingsStore.save(settings, defaults: defaults)
        let viewModel = RecorderViewModel(
            coordinator: RecorderCoordinator(
                accessController: AccessController(defaults: defaults),
                defaults: defaults
            ),
            previewStage: PreviewStageView()
        )
        let windowBinding = ScreenSourceBinding(
            kind: .window,
            displayID: "display-1",
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            processID: 123,
            windowID: 42,
            windowTitle: "BlitzRecorder"
        )
        viewModel.screenSource.targetWindowInfo = TargetWindowInfo(
            processID: 123,
            appName: "Safari",
            windowTitle: "BlitzRecorder",
            frame: CGRect(x: 0, y: 0, width: 1280, height: 720)
        )
        viewModel.availableScreenSources = [
            ScreenSourceOption(
                binding: windowBinding,
                title: "BlitzRecorder",
                subtitle: "Safari - only this window",
                systemImage: "app.window",
                icon: nil
            )
        ]

        viewModel.setWindowOnlyCapture()

        XCTAssertEqual(viewModel.settings.screenSourceBinding, windowBinding)
        XCTAssertEqual(viewModel.screenCaptureAreaSelection, .activeWindow)
    }

    func testUiScaleValuePreservesDisplayMode() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = .display(id: "display-1")
        RecordingSettingsStore.save(settings, defaults: defaults)
        let viewModel = RecorderViewModel(
            coordinator: RecorderCoordinator(
                accessController: AccessController(defaults: defaults),
                defaults: defaults
            ),
            previewStage: PreviewStageView()
        )

        viewModel.setTargetWindowZoom(1.25)

        XCTAssertEqual(viewModel.screenCaptureAreaSelection, .fullDisplay)
        XCTAssertEqual(viewModel.screenSource.targetWindowZoom, 1.25)
        XCTAssertEqual(RecordingSettingsStore.load(defaults: defaults).screenWindowZoom, 1.25)
    }

    func testStepUiScalePreservesDisplayMode() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = .display(id: "display-1")
        RecordingSettingsStore.save(settings, defaults: defaults)
        let viewModel = RecorderViewModel(
            coordinator: RecorderCoordinator(
                accessController: AccessController(defaults: defaults),
                defaults: defaults
            ),
            previewStage: PreviewStageView()
        )

        viewModel.zoomTargetWindowFit(by: 0.05)

        XCTAssertEqual(viewModel.screenCaptureAreaSelection, .fullDisplay)
        XCTAssertEqual(viewModel.screenSource.targetWindowZoom, 1.05, accuracy: 0.0001)
    }

    func testResetUiScalePreservesDisplayMode() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = .display(id: "display-1")
        RecordingSettingsStore.save(settings, defaults: defaults)
        let viewModel = RecorderViewModel(
            coordinator: RecorderCoordinator(
                accessController: AccessController(defaults: defaults),
                defaults: defaults
            ),
            previewStage: PreviewStageView()
        )

        viewModel.setTargetWindowZoom(1.25)
        viewModel.resetTargetWindowZoom()

        XCTAssertEqual(viewModel.screenCaptureAreaSelection, .fullDisplay)
        XCTAssertEqual(viewModel.screenSource.targetWindowZoom, 1, accuracy: 0.0001)
    }

    func testAppWindowSelectionPrefersFocusedWindowOverLargerAuxiliaryWindow() {
        let selected = AppWindowSelection.primary(
            from: [
                AppWindowSelectionCandidate(
                    id: 0,
                    frame: CGRect(x: 0, y: 0, width: 500, height: 500),
                    isStandard: true
                ),
                AppWindowSelectionCandidate(
                    id: 1,
                    frame: CGRect(x: 0, y: 0, width: 1200, height: 900),
                    isStandard: true
                )
            ],
            focusedID: 0,
            mainID: 1
        )

        XCTAssertEqual(selected?.id, 0)
    }

    func testAppWindowSelectionFallsBackWhenFocusedWindowIsTooSmall() {
        let selected = AppWindowSelection.primary(
            from: [
                AppWindowSelectionCandidate(
                    id: 0,
                    frame: CGRect(x: 0, y: 0, width: 260, height: 180),
                    isStandard: true
                ),
                AppWindowSelectionCandidate(
                    id: 1,
                    frame: CGRect(x: 0, y: 0, width: 900, height: 700),
                    isStandard: true
                )
            ],
            focusedID: 0,
            mainID: nil
        )

        XCTAssertEqual(selected?.id, 1)
    }

    func testScreenWindowFitControlsHideDisplayWithoutDetectedTargetWindow() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen]
        settings.screenSourceBinding = .display(id: "display-1")

        XCTAssertFalse(ScreenWindowFit.canShowFitControls(.init(
            settings: settings,
            targetWindowInfo: nil,
            hasAccessibilityAccess: true,
            canAdjustScreenCapture: true
        )))
    }

    func testReadableScreenWindowTitleCleansNoisyTitles() {
        XCTAssertEqual(
            RecorderCoordinator.readableScreenWindowTitle("  Project\nSettings\t- BlitzRecorder  "),
            "Project Settings - BlitzRecorder"
        )
        XCTAssertNil(RecorderCoordinator.readableScreenWindowTitle(""))
        XCTAssertNil(RecorderCoordinator.readableScreenWindowTitle("   "))
        XCTAssertNil(RecorderCoordinator.readableScreenWindowTitle("Untitled window"))
    }

    func testReadableScreenApplicationNameDropsBlankAndGenericNames() {
        XCTAssertEqual(
            RecorderCoordinator.readableScreenApplicationName("  Google\nChrome  "),
            "Google Chrome"
        )
        XCTAssertNil(RecorderCoordinator.readableScreenApplicationName(""))
        XCTAssertNil(RecorderCoordinator.readableScreenApplicationName("   "))
        XCTAssertNil(RecorderCoordinator.readableScreenApplicationName("Application"))
    }

    func testIgnoredScreenApplicationFiltersHelpersButKeepsUserApps() {
        XCTAssertTrue(RecorderCoordinator.isIgnoredScreenApplication(
            bundleIdentifier: "com.apple.controlcenter",
            applicationName: "Control Center"
        ))
        XCTAssertTrue(RecorderCoordinator.isIgnoredScreenApplication(
            bundleIdentifier: nil,
            applicationName: "AutoFill (Discord)"
        ))
        XCTAssertTrue(RecorderCoordinator.isIgnoredScreenApplication(
            bundleIdentifier: nil,
            applicationName: ""
        ))
        XCTAssertFalse(RecorderCoordinator.isIgnoredScreenApplication(
            bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome"
        ))
        XCTAssertFalse(RecorderCoordinator.isIgnoredScreenApplication(
            bundleIdentifier: "com.apple.Terminal",
            applicationName: "Terminal"
        ))
        XCTAssertFalse(RecorderCoordinator.isIgnoredScreenApplication(
            bundleIdentifier: "com.hnc.Discord",
            applicationName: "Discord"
        ))
    }

    func testScreenApplicationKeyPrefersBundleThenProcessThenName() {
        XCTAssertEqual(
            RecorderCoordinator.screenApplicationKey(
                bundleIdentifier: "com.google.Chrome",
                processID: 12,
                applicationName: "Google Chrome"
            ),
            "bundle:com.google.Chrome"
        )
        XCTAssertEqual(
            RecorderCoordinator.screenApplicationKey(
                bundleIdentifier: nil,
                processID: 12,
                applicationName: "Google Chrome"
            ),
            "pid:12"
        )
        XCTAssertEqual(
            RecorderCoordinator.screenApplicationKey(
                bundleIdentifier: nil,
                processID: nil,
                applicationName: "Google Chrome"
            ),
            "name:Google Chrome"
        )
    }

    func testIgnoredScreenWindowFiltersSystemChrome() {
        XCTAssertTrue(RecorderCoordinator.isIgnoredScreenWindow(
            bundleIdentifier: "com.apple.controlcenter",
            applicationName: "Control Center",
            title: "Control Center"
        ))
        XCTAssertTrue(RecorderCoordinator.isIgnoredScreenWindow(
            bundleIdentifier: "com.apple.systemuiserver",
            applicationName: "SystemUIServer",
            title: "StatusItem 42"
        ))
        XCTAssertTrue(RecorderCoordinator.isIgnoredScreenWindow(
            bundleIdentifier: nil,
            applicationName: "StatusIndicator",
            title: "StatusIndicator"
        ))
        XCTAssertFalse(RecorderCoordinator.isIgnoredScreenWindow(
            bundleIdentifier: "com.apple.Safari",
            applicationName: "Safari",
            title: "Apple"
        ))
        XCTAssertFalse(RecorderCoordinator.isIgnoredScreenWindow(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            applicationName: "Slack",
            title: "Launch"
        ))
    }

    func testBeginScreenCropEditingClearsPortraitCropForHorizontalLayout() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.layout = .horizontal
        settings.enabledSources = [.screen]
        settings.sceneLayout = SceneLayout.presetLayout(.screenFullscreen, for: .horizontal)
        settings.screenCrop = CGRect(x: 0.34, y: 0, width: 0.32, height: 1)
        RecordingSettingsStore.save(settings, defaults: defaults)

        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )

        coordinator.beginScreenCropEditing()

        XCTAssertNil(coordinator.settings.screenCrop)
    }

    func testInitialInspectorSelectionUsesFrontmostVisibleVideoLayer() {
        var settings = RecordingSettings()
        settings.enabledSources = [.screen, .camera]
        settings.hiddenSources = []
        settings.sceneLayout = SceneLayout.presetLayout(.cameraInset, for: .horizontal)

        XCTAssertEqual(
            RecorderInspectorSelection.initial(settings: settings),
            .source(.camera)
        )
    }

    func testUnavailableCameraRuntimeBlocksOtherwiseReadyRecording() {
        let ready = RecordingReadiness(
            isReady: true,
            title: "Start Recording",
            detail: "Ready",
            blockers: [],
            statusLine: "Camera: authorized"
        )
        var settings = RecordingSettings()
        settings.enabledSources = [.camera]
        settings.hiddenSources = []

        let readiness = LocalCameraRuntimeState.unavailable("Camera is in use")
            .applying(.init(
                readiness: ready,
                settings: settings,
                isRemoteCameraSelected: false
            ))

        XCTAssertFalse(readiness.isReady)
        XCTAssertEqual(readiness.blockers.first?.permission, "Camera availability")
        XCTAssertEqual(readiness.blockers.first?.status, "Camera is in use")
    }

    func testReadyCameraRuntimePreservesRecordingReadiness() {
        let ready = RecordingReadiness(
            isReady: true,
            title: "Start Recording",
            detail: "Ready",
            blockers: [],
            statusLine: "Camera: authorized"
        )
        var settings = RecordingSettings()
        settings.enabledSources = [.camera]
        settings.hiddenSources = []

        let readiness = LocalCameraRuntimeState.ready
            .applying(.init(
                readiness: ready,
                settings: settings,
                isRemoteCameraSelected: false
            ))

        XCTAssertEqual(readiness, ready)
    }

    func testLateCanvasCallbacksCannotEditAnotherScene() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults), defaults: defaults
        )
        let previewStage = PreviewStageView()
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: previewStage)
        XCTAssertTrue(viewModel.canManipulateCanvasItems)
        previewStage.sceneID = UUID()
        let original = coordinator.settings
        var layout = original.sceneLayout
        layout.cameraFrame = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        previewStage.onSceneLayoutChanged?(layout)
        previewStage.onSceneLayoutEditingEnded?(layout)
        previewStage.onCameraCropChanged?(CameraCropChange(layer: .camera, crop: LayerCropControl(
            amount: CGPoint(x: 0.2, y: 0.2), position: CGPoint(x: 0.3, y: 0.3)
        )))
        previewStage.onScreenCropChanged?(CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
        previewStage.onScreenCropPanRequested?()
        XCTAssertEqual(coordinator.settings.sceneLayout, original.sceneLayout)
        XCTAssertEqual(coordinator.settings.cameraCropAmount, original.cameraCropAmount)
        XCTAssertEqual(coordinator.settings.cameraCropPosition, original.cameraCropPosition)
        XCTAssertEqual(coordinator.settings.screenCrop, original.screenCrop)
        XCTAssertFalse(viewModel.canvas.isScreenCropModeEnabled)
    }

    func testPreviewLayerSelectionSelectsMatchingSource() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )
        let previewStage = PreviewStageView()
        let viewModel = RecorderViewModel(coordinator: coordinator, previewStage: previewStage)

        viewModel.selectSource(.screen)
        previewStage.onLayerSelected?(.camera)

        XCTAssertEqual(viewModel.selectedLayer, .camera)
        XCTAssertEqual(viewModel.selectedSource, .camera)
        XCTAssertEqual(previewStage.selectedLayer, .camera)
    }

    func testRecordingStartIsBlockedBeforeStartingWhenSourcesAreNotReady() {
        let defaults = temporaryDefaults()
        let access = AccessController(defaults: defaults)
        let coordinator = RecorderCoordinator(accessController: access, defaults: defaults)
        var messages: [String] = []
        coordinator.onMessage = { messages.append($0) }

        for source in CaptureSource.allCases {
            coordinator.removeSource(source)
        }

        coordinator.start(takeTitle: nil)

        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertEqual(messages, ["Start failed: Select at least one source before recording."])
    }

    func testFreeAccessAllowsAllOutputControls() {
        let defaults = temporaryDefaults()
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        var messages: [String] = []
        coordinator.onMessage = { messages.append($0) }

        coordinator.setOutputResolution(.p2160)
        coordinator.setFramesPerSecond(60)

        XCTAssertEqual(coordinator.settings.outputResolution, .p2160)
        XCTAssertEqual(coordinator.settings.framesPerSecond, 60)
        XCTAssertTrue(messages.isEmpty)
    }

    func testFreeAccessAllowsRemoteCameraSelection() {
        let defaults = temporaryDefaults()
        let access = AccessController(defaults: defaults)
        let coordinator = RecorderCoordinator(accessController: access, defaults: defaults)
        var messages: [String] = []
        coordinator.onMessage = { messages.append($0) }

        coordinator.setCamera(id: RemoteCameraProviderID.make(for: "iphone-15-pro"))

        XCTAssertNotNil(coordinator.settings.selectedCameraID)
        XCTAssertTrue(messages.allSatisfy { !$0.contains("locked") })
    }

    func testFreeAccessPreservesAllPersistedSettingsOnLaunch() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.outputResolution = .p2160
        settings.framesPerSecond = 60
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        RecordingSettingsStore.save(settings, defaults: defaults)

        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )

        XCTAssertEqual(coordinator.settings.outputResolution, .p2160)
        XCTAssertEqual(coordinator.settings.framesPerSecond, 60)
        XCTAssertEqual(coordinator.settings.selectedCameraID, settings.selectedCameraID)

        let restoredSettings = RecordingSettingsStore.load(defaults: defaults)
        XCTAssertEqual(restoredSettings.outputResolution, .p2160)
        XCTAssertEqual(restoredSettings.framesPerSecond, 60)
        XCTAssertEqual(restoredSettings.selectedCameraID, settings.selectedCameraID)
    }

    func testLegacyLicenseDoesNotChangeSavedRecordingSettings() {
        let defaults = temporaryDefaults()
        var settings = RecordingSettings()
        settings.outputResolution = .p2160
        settings.framesPerSecond = 60
        settings.selectedCameraID = RemoteCameraProviderID.make(for: "iphone-15-pro")
        RecordingSettingsStore.save(settings, defaults: defaults)
        defaults.set("BRL1_saved", forKey: "access.blitzRecorderLicenseKey")

        let coordinator = RecorderCoordinator(
            accessController: AccessController(defaults: defaults),
            defaults: defaults
        )

        XCTAssertEqual(coordinator.settings.outputResolution, .p2160)
        XCTAssertEqual(coordinator.settings.framesPerSecond, 60)
        XCTAssertEqual(
            RemoteCameraProviderID.serviceID(from: coordinator.settings.selectedCameraID),
            "iphone-15-pro"
        )
    }

    private func temporaryDefaults() -> UserDefaults {
        let suiteName = "dev.blitzreels.blitzrecorder.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BlitzRecorderTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    private var screenCaptureReadiness: RecordingReadiness {
        RecordingReadiness(
            isReady: false,
            title: "Start Recording",
            detail: "Screen source selected; full-capture access is inactive.",
            blockers: [
                PermissionBlocker(
                    source: .screen,
                    permission: "Screen & System Audio Recording",
                    status: "source selected; full-capture access inactive",
                    recovery: "Use Pick Screen for picker-based capture."
                )
            ],
            statusLine: "Screen: source selected; needs Screen Recording for full capture"
        )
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
}

@MainActor
private final class TestRecordingPermissionSystem: RecordingPermissionSystem {
    var screenCaptureAccess = true
    var accessibilityAccess = true
    var screenCaptureRequestCount = 0
    var accessibilityRequestCount = 0
    var cameraStatus: AVAuthorizationStatus = .authorized
    var microphoneStatus: AVAuthorizationStatus = .authorized
    var openedPanes: [RecordingPermissionSettingsPane] = []

    func hasScreenCaptureAccess() -> Bool {
        screenCaptureAccess
    }

    func requestScreenCaptureAccess() -> Bool {
        screenCaptureRequestCount += 1
        return screenCaptureAccess
    }

    func hasAccessibilityAccess() -> Bool {
        accessibilityAccess
    }

    func requestAccessibilityAccess() -> Bool {
        accessibilityRequestCount += 1
        return accessibilityAccess
    }

    func authorizationStatus(for mediaType: AVMediaType) -> AVAuthorizationStatus {
        mediaType == .video ? cameraStatus : microphoneStatus
    }

    func requestAccess(for mediaType: AVMediaType) async -> Bool {
        authorizationStatus(for: mediaType) == .authorized
    }

    func openSettings(_ pane: RecordingPermissionSettingsPane) {
        openedPanes.append(pane)
    }
}
