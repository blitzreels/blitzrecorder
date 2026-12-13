import XCTest
@testable import BlitzRecorderApp

final class SceneTransitionTests: XCTestCase {
    func testPresetsRoundTripAndAdvanceWithoutOvershoot() throws {
        for preset in SceneTransitionPreset.allCases {
            let transition = preset.transition
            let data = try JSONEncoder().encode(RecordingProject.TransitionSnapshot(transition))
            let restored = RecordingSceneTransition(snapshot: try JSONDecoder().decode(
                RecordingProject.TransitionSnapshot.self, from: data))
            XCTAssertEqual(restored, transition)
            XCTAssertEqual(SceneTransitionPreset.matching(restored), preset)
            guard !transition.isCut else { continue }
            let samples = (0...100).map { transition.progress(elapsed: Double($0) * transition.duration / 100) }
            XCTAssertEqual(samples.first, 0)
            XCTAssertEqual(samples.last ?? 0, 1, accuracy: 1e-10)
            XCTAssertEqual(samples, samples.sorted())
        }
        XCTAssertGreaterThan(RecordingSceneTransitionCurve.quick.value(at: 0.5), 0.5)
        XCTAssertLessThan(RecordingSceneTransitionCurve.glide.value(at: 0.25),
                          RecordingSceneTransitionCurve.easeInOut.value(at: 0.25))
    }

    func testFadePreservesTheOutgoingCameraAndInterruptedBackground() {
        var scene = RecordingScene(enabledSources: [.screen, .camera], sceneLayout: .defaultLayout(for: .horizontal))
        scene.sceneLayout.layerOrder = [.screen, .camera]
        scene.canvasBackgroundStyle = .tide
        var next = scene
        next.enabledSources = [.screen]
        next.sceneLayout.layerOrder = [.camera, .screen]
        next.canvasBackgroundStyle = .bloom
        let midpoint = scene.interpolated(to: next, progress: 0.5)
        XCTAssertEqual(midpoint.sceneLayout.layerOrder, scene.sceneLayout.layerOrder)
        XCTAssertEqual(midpoint.sourceOpacity(for: .camera), 0.5)
        XCTAssertEqual(midpoint.backgroundOverlays.map(\.style), [.bloom])
        XCTAssertEqual(midpoint.backgroundOverlays.first?.opacity, 0.5)
        var last = next
        last.canvasBackgroundStyle = .iris
        let interrupted = midpoint.interpolated(to: last, progress: 0.25)
        XCTAssertEqual(interrupted.backgroundOverlays.map(\.style), [.bloom, .iris])
        XCTAssertEqual(interrupted.backgroundOverlays.map(\.opacity), [0.5, 0.25])
        XCTAssertEqual(interrupted.sourceOpacity(for: .camera), 0.375)
        XCTAssertTrue(midpoint.interpolated(to: last, progress: 1).backgroundOverlays.isEmpty)
    }

    func testTransitionFitsBetweenPartsAndBeforeEnd() {
        let scene = RecordingScene(settings: RecordingSettings())
        var events = [0.0, 1.0, 1.125].map { RecordingProject.SceneEventSnapshot(.init(time: $0, scene: scene)) }
        for index in events.indices {
            let change = EditorSceneTransitionChange(index: index, preset: .glide, timelineDuration: 1.375)
            XCTAssertEqual(change.apply(to: &events), index > 0)
        }
        XCTAssertEqual(events.map(\.transition.duration), [0, 0.125, 0.25])
        XCTAssertEqual(events.map(\.transition.curve), ["linear", "glide", "glide"])
    }

    @MainActor
    func testTransitionPersistsWithUndoAndIndependentOutputFraming() throws {
        let suite = "SceneTransitionTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        defer { vm.prepareForWindowClose() }
        var settings = RecordingSettings()
        settings.outputDirectory = directory
        settings.layout = .horizontal
        settings.enabledSources = [.screen]
        let store = TakeFileStore()
        let take = try store.createTake(settings: settings)
        try Data().write(to: take.screenURL)
        vm.openProject(try XCTUnwrap(store.loadProjectHistory(settings: settings).entries.first))
        XCTAssertEqual(vm.splitProjectScene(.init(time: 1, duration: 4)), 1)
        let before = try XCTUnwrap(vm.lastExportedProject)
        XCTAssertTrue(vm.applySceneTransition(.init(index: 1, preset: .glide, timelineDuration: 4)))
        var saved = try store.loadRecordingProject(at: take.projectURL)
        XCTAssertEqual(saved.sceneEvents.map(\.scene), before.sceneEvents.map(\.scene))
        XCTAssertEqual(saved.sceneEvents.last?.transition.curve, "glide")
        vm.undoEditor()
        XCTAssertEqual(vm.lastExportedProject?.sceneEvents, before.sceneEvents)
        vm.redoEditor()
        vm.selectOutputLayout(.square)
        XCTAssertTrue(vm.applySceneTransition(.init(index: 1, preset: .quick, timelineDuration: 4)))
        XCTAssertTrue(vm.applyProjectSceneEdit(eventIndex: 1) { $0.canvasPadding = 0.07 })
        saved = try store.loadRecordingProject(at: take.projectURL)
        XCTAssertEqual(saved.sceneEvents.last?.transition.curve, "glide")
        XCTAssertEqual(saved.outputProject.sceneEvents.last?.transition.curve, "quick")
        XCTAssertEqual(saved.sources, before.sources)
    }
}
