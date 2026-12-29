import SwiftUI

struct RecorderSceneStrip: View {
    enum Density {
        case labeled
        case pictures

        var showsTitle: Bool { self == .labeled }
    }

    static let tileHeight: CGFloat = 76
    static let padding: CGFloat = 5
    static let tileRadius = BlitzUI.surfaceRadius
    static let radius = tileRadius + padding
    static let height = tileHeight + padding * 2
    private static let thumbnailRadius = tileRadius - 6

    @Bindable var vm: RecorderViewModel
    let density: Density
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .padding(Self.padding)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: vm.selectedSceneID)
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
            let height: CGFloat = showsTitle ? 46 : 56
            return CGSize(width: min(height * scene.layout.aspectRatio, showsTitle ? 82 : 72), height: height)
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
            VStack(spacing: 5) {
                BlitzSceneLayoutThumbnail(
                    layout: scene.layout,
                    sceneLayout: vm.sceneLayout(scene),
                    visibleSources: vm.sceneSources(scene),
                    cornerRadius: Self.thumbnailRadius,
                    preview: BlitzScenePreview(
                        screen: vm.scenePictures.screen,
                        camera: scene.snapshot.cameraFeeds.camera == vm.settings.cameraFeeds.camera
                            ? vm.scenePictures.camera : nil,
                        background: scene.id == vm.selectedSceneID
                            ? vm.settings.canvasBackgroundStyle : scene.snapshot.canvasBackgroundStyle,
                        offSources: offSources(scene)
                    )
                )
                .frame(width: thumbnailSize.width, height: thumbnailSize.height)
                .overlay {
                    if scene.snapshot.isLaunchScene {
                        LaunchMark()
                            .accessibilityHidden(true)
                    } else if scene.snapshot.selectedScenePreset == .pause, !hasFinishedPauseCard(scene) {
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
                            .font(BlitzType.label)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
            .foregroundStyle(isSelected ? BlitzUI.accent : BlitzUI.secondaryText)
            .padding(.horizontal, density.showsTitle ? 8 : 6)
            .frame(minWidth: density.showsTitle ? 92 : Self.tileHeight, minHeight: Self.tileHeight, maxHeight: Self.tileHeight)
            .background {
                if isSelected {
                    BlitzSelectedBackground(cornerRadius: Self.tileRadius)
                        .matchedGeometryEffect(id: "selected", in: selection)
                }
            }
            .contentShape(.rect(cornerRadius: Self.tileRadius))
        }
        .buttonStyle(BlitzSelectionButtonStyle(isSelected: isSelected, variant: .key(cornerRadius: Self.tileRadius)))
        .disabled(!vm.canSwitchScene && !isSelected)
        .accessibilityLabel("Scene \(tile.index + 1), \(vm.sceneLabel(scene))\(showsLiveDot ? ", live" : "")"
                            + details(scene).map { ", \($0)" }.joined())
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
        [offSourcesDetail(scene), missingSourceDetail(scene), hiddenLayersDetail(scene)].compactMap { $0 }
    }

    private func offSources(_ scene: RecordingSceneDefinition) -> Set<CaptureSource> {
        vm.sceneSources(scene).subtracting(vm.settings.enabledSources)
    }

    private func offSourcesDetail(_ scene: RecordingSceneDefinition) -> String? {
        let off = offSources(scene)
        guard !off.isEmpty else { return nil }
        let names = [CaptureSource.screen, .camera].filter(off.contains).map(\.rawValue)
        return "\(names.joined(separator: " and ")) \(names.count == 1 ? "is" : "are") off"
    }

    /// Artwork that already carries its own message needs no pause mark over it.
    private func hasFinishedPauseCard(_ scene: RecordingSceneDefinition) -> Bool {
        let artwork = scene.id == vm.selectedSceneID ? vm.settings.sceneArtwork : scene.snapshot.sceneArtwork
        return artwork?.includesPauseTitle == true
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
