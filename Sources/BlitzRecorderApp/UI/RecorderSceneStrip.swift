import SwiftUI

struct RecorderSceneStrip: View {
    enum Density {
        case labeled
        case pictures

        var showsTitle: Bool { self == .labeled }
    }

    static let wellPadding: CGFloat = 3
    static let tileHeight: CGFloat = 72

    @Bindable var vm: RecorderViewModel
    let density: Density

    private var isLive: Bool { vm.state == .recording || vm.state == .paused }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            sceneTiles
                .fixedSize(horizontal: true, vertical: false)

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    sceneTiles
                }
                .scrollIndicators(.never)
                .frame(height: Self.tileHeight)
                .onAppear {
                    if let sceneID = vm.selectedSceneID { proxy.scrollTo(sceneID, anchor: .center) }
                }
                .onChange(of: vm.selectedSceneID) { _, sceneID in
                    if let sceneID { proxy.scrollTo(sceneID, anchor: .center) }
                }
            }
        }
        .padding(Self.wellPadding)
        .background(BlitzUI.insetWell, in: .rect(cornerRadius: BlitzControlMetrics.dockRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scenes")
    }

    private var sceneTiles: some View {
        HStack(spacing: 2) {
            ForEach(Array(vm.currentScenes.enumerated()), id: \.element.id) { index, scene in
                tile(.init(scene: scene, index: index))
                    .id(scene.id)
            }
        }
    }

    private struct Tile {
        let scene: RecordingSceneDefinition
        let index: Int

        var shortcutDigit: Character? {
            index < 9 ? Character("\(index + 1)") : nil
        }

        func thumbnailSize(showsTitle: Bool) -> CGSize {
            let height: CGFloat = showsTitle ? 44 : 52
            return CGSize(width: min(height * scene.layout.aspectRatio, showsTitle ? 80 : 68), height: height)
        }
    }

    private func tile(_ tile: Tile) -> some View {
        let scene = tile.scene
        let isSelected = vm.selectedSceneID == scene.id
        let showsLiveDot = isSelected && isLive
        let thumbnailSize = tile.thumbnailSize(showsTitle: density.showsTitle)
        return Button {
            vm.selectScene(scene.id)
        } label: {
            VStack(spacing: 3) {
                BlitzSceneLayoutThumbnail(
                    layout: scene.layout,
                    sceneLayout: vm.sceneLayout(scene),
                    visibleSources: vm.sceneVisibleSources(scene),
                    preview: BlitzScenePreview(
                        screen: vm.scenePictures.screen,
                        camera: scene.snapshot.cameraFeeds.camera == vm.settings.cameraFeeds.camera
                            ? vm.scenePictures.camera : nil,
                        background: scene.id == vm.selectedSceneID
                            ? vm.settings.canvasBackgroundStyle : scene.snapshot.canvasBackgroundStyle
                    )
                )
                .frame(width: thumbnailSize.width, height: thumbnailSize.height)
                .overlay {
                    if scene.snapshot.isLaunchScene {
                        LaunchMark()
                            .accessibilityHidden(true)
                    } else if scene.snapshot.selectedScenePreset == .pause {
                        Image(systemName: "pause.fill")
                            .font(BlitzType.symbol(9))
                            .foregroundStyle(BlitzUI.secondaryText)
                            .accessibilityHidden(true)
                    }
                }
                .opacity(isSelected ? 1 : 0.8)
                .overlay(alignment: .bottomTrailing) {
                    if let status = status(scene) {
                        Image(systemName: status.symbol)
                            .font(BlitzType.symbol(9))
                            .foregroundStyle(status.color)
                            .padding(2)
                            .background(BlitzUI.insetWell, in: .circle)
                            .offset(x: 5, y: 4)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if showsLiveDot && !density.showsTitle {
                        BlitzStatusDot(tone: .recording, diameter: 6)
                            .offset(x: 3, y: -3)
                            .accessibilityHidden(true)
                    }
                }

                if density.showsTitle {
                    HStack(spacing: 4) {
                        if showsLiveDot {
                            BlitzStatusDot(tone: .recording, diameter: 5)
                                .accessibilityHidden(true)
                        }
                        Text(vm.sceneLabel(scene))
                            .font(BlitzType.control(11))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
            .padding(.horizontal, density.showsTitle ? 9 : 6)
            .frame(minWidth: Self.tileHeight, minHeight: Self.tileHeight, maxHeight: Self.tileHeight)
        }
        .buttonStyle(BlitzSelectionButtonStyle(isSelected: isSelected, variant: .tile))
        .disabled(!vm.canSwitchScene && !isSelected)
        .accessibilityLabel("Scene \(tile.index + 1), \(vm.sceneLabel(scene))\(showsLiveDot ? ", live" : "")"
                            + (status(scene).map { ", \($0.detail)" } ?? ""))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .keyboardShortcut(tile.shortcutDigit.map { KeyboardShortcut(KeyEquivalent($0), modifiers: .command) })
        .help(helpText(tile))
        .contextMenu {
            if LaunchEvent.active != nil {
                if scene.snapshot.isLaunchScene {
                    Button("Remove Product Hunt Scene") { vm.setLaunchSceneListed(false) }
                        .disabled(!vm.canSwitchScene)
                } else if scene.snapshot.selectedScenePreset == .webcamFullscreen,
                          !vm.currentScenes.contains(where: { $0.snapshot.isLaunchScene }) {
                    Button("Restore Product Hunt Scene") { vm.setLaunchSceneListed(true) }
                        .disabled(!vm.canSwitchScene)
                }
            }
            Button("Edit Layout") {
                if !isSelected { vm.selectScene(scene.id) }
                vm.selectLayoutInspector()
                vm.showsStudioInspector = true
            }
            .disabled(!isSelected && !vm.canSwitchScene)
            Button("Reset Scene") {
                vm.selectScene(scene.id)
                vm.resetSceneLayout()
            }
            .disabled(!vm.canEditScene)
        }
    }

    private func helpText(_ tile: Tile) -> String {
        let shortcut = tile.shortcutDigit.map { " (⌘\(String($0)), or ⌃⌥\(String($0)) from any app while Live or recording)" } ?? ""
        let label = vm.sceneLabel(tile.scene)
        let remembers = "Move the camera anytime, even while recording. This scene remembers where you put it."
        let problems = details(tile.scene).map { "\($0). " }.joined()
        if !vm.canSwitchScene {
            return "\(problems)Scenes are locked while the take saves."
        }
        if tile.scene.snapshot.selectedScenePreset == .pause {
            return "Show the Be right back message\(shortcut). Edit it in the inspector."
        }
        if isLive {
            return "\(problems)Cut to \(label)\(shortcut). \(remembers)"
        }
        return "\(problems)Start on \(label)\(shortcut). \(remembers)"
    }

    private struct TileStatus {
        let symbol: String
        let color: Color
        let detail: String
    }

    /// What a scene's tile has to say about itself: a source it shows that is not ready, else a layer hidden in it.
    private func status(_ scene: RecordingSceneDefinition) -> TileStatus? {
        if let missing = missingSourceDetail(scene) {
            return TileStatus(symbol: "exclamationmark.triangle.fill", color: BlitzUI.warning, detail: missing)
        }
        if let hidden = hiddenLayersDetail(scene) {
            return TileStatus(symbol: "eye.slash", color: BlitzUI.secondaryText, detail: hidden)
        }
        return nil
    }

    private func details(_ scene: RecordingSceneDefinition) -> [String] {
        [missingSourceDetail(scene), hiddenLayersDetail(scene)].compactMap { $0 }
    }

    /// The same problems the status capsule lists, for the sources this scene shows. A device still starting is
    /// not a problem.
    private func missingSourceDetail(_ scene: RecordingSceneDefinition) -> String? {
        let shown = vm.sceneVisibleSources(scene)
        return [CaptureSource.screen, .camera]
            .filter(shown.contains)
            .compactMap { vm.sourceReadinessNotice($0) }
            .first { !$0.isWaiting }?
            .title
    }

    private func hiddenLayersDetail(_ scene: RecordingSceneDefinition) -> String? {
        let byDesign = scene.snapshot.selectedScenePreset.map(SceneLibrary.presetHiddenVideoSources) ?? []
        let hiddenInScene = scene.id == vm.selectedSceneID ? vm.settings.hiddenSources : scene.snapshot.hiddenVideoSources
        let hidden = Set<CaptureSource>([.screen, .camera])
            .intersection(vm.settings.enabledSources)
            .intersection(hiddenInScene)
            .subtracting(byDesign)
        guard !hidden.isEmpty else { return nil }
        let names = [CaptureSource.screen, .camera].filter(hidden.contains).map(\.rawValue).joined(separator: " and ")
        return "\(names) hidden in this scene"
    }
}
