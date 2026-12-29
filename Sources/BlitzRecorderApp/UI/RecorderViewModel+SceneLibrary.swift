import Foundation

extension RecorderViewModel {
    func editLaunchOverlay(_ edit: LaunchCardView.Edit) {
        guard canSwitchScene, LaunchEvent.active != nil else { return }
        coordinator.studio.settings.launchOverlay = edit.overlay
        settings.launchOverlay = edit.overlay
        previewStage.launchCard.overlay = edit.overlay
        if edit.commit { coordinator.studio.saveCurrentSceneSnapshotIfNeeded() }
    }

    func toggleLaunchOverlay() {
        var next = settings.launchOverlay
        next.visible.toggle()
        editLaunchOverlay(.init(overlay: next, commit: true))
    }

    func setLaunchSceneListed(_ listed: Bool) {
        guard let event = LaunchEvent.active, canSwitchScene else { return }
        UserDefaults.standard.set(!listed, forKey: event.listingKey)
        coordinator.studio.refreshCameraAngleScenes()
        sceneLibraryRevision += 1
        syncSettingsAfterSceneChange()
    }

    func setLayout(_ layout: CaptureLayout) {
        cancelScreenSplitPreview()
        cancelSideSplitPreview()
        coordinator.setLayout(layout)
        sceneLibraryRevision += 1
        syncSettingsAfterSceneChange()
    }

    func selectScene(_ id: UUID) {
        cancelScreenSplitPreview()
        cancelSideSplitPreview()
        coordinator.selectScene(id: id)
        sceneLibraryRevision += 1
        syncSettingsAfterSceneChange()
    }

    func selectSceneAcrossLayouts(_ id: UUID) {
        cancelScreenSplitPreview()
        cancelSideSplitPreview()
        if let target = coordinator.layout(ofSceneID: id), target != settings.layout {
            coordinator.setLayout(target)
        }
        coordinator.selectScene(id: id)
        sceneLibraryRevision += 1
        syncSettingsAfterSceneChange()
    }

    var canSwitchScene: Bool {
        coordinator.allowsSceneChanges
    }

    var currentScenes: [RecordingSceneDefinition] {
        _ = sceneLibraryRevision
        return coordinator.scenesForCurrentLayout()
    }

    var allScenes: [RecordingSceneDefinition] {
        _ = sceneLibraryRevision
        let current = coordinator.scenesForCurrentLayout()
        let others = CaptureLayout.allCases
            .filter { $0 != settings.layout }
            .flatMap { coordinator.scenes(for: $0) }
        return current + others
    }

    var selectedSceneID: UUID? {
        _ = sceneLibraryRevision
        return coordinator.selectedSceneIDForCurrentLayout()
    }

    var selectedScenePreset: ScenePreset? {
        currentScenes.first { $0.id == selectedSceneID }?.snapshot.selectedScenePreset
    }

    var selectedSceneName: String {
        guard let scene = currentScenes.first(where: { $0.id == selectedSceneID }) else { return "Scene" }
        return sceneLabel(scene)
    }

    func sceneLayout(_ scene: RecordingSceneDefinition) -> SceneLayout {
        scene.id == selectedSceneID ? settings.sceneLayout : scene.snapshot.sceneLayout
    }

    /// What the scene is made of, whether or not those sources are on right now.
    func sceneSources(_ scene: RecordingSceneDefinition) -> Set<CaptureSource> {
        let hidden = scene.id == selectedSceneID ? settings.hiddenSources : scene.snapshot.hiddenVideoSources
        return Set([.screen, .camera]).subtracting(hidden)
    }

    func sceneVisibleSources(_ scene: RecordingSceneDefinition) -> Set<CaptureSource> {
        sceneSources(scene).intersection(settings.enabledSources)
    }

    /// Names the scene by what it is made of, so turning a source off never renames it.
    /// Names the camera by number once a second camera exists: "Screen + Camera 2".
    func sceneLabel(_ scene: RecordingSceneDefinition) -> String {
        if scene.snapshot.isLaunchScene { return scene.name }
        if scene.snapshot.selectedScenePreset == .pause { return ScenePreset.pause.rawValue }
        let name = sceneLayout(scene).arrangementName(visibleSources: sceneSources(scene))
        guard !settings.extraCameraAngleIDs.isEmpty,
              sceneLayout(scene).secondCameraFrame == nil,
              let number = CameraFeeds.angleNumber(role: scene.snapshot.cameraFeeds.camera) else { return name }
        return name.replacingOccurrences(of: "Camera", with: "Camera \(number)")
    }

}
