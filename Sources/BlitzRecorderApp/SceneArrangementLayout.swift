import CoreGraphics

/// The screen-and-camera arrangements of the Layout panel (Stacked or Side by side, Floating, Pop out) as layouts,
/// so the studio's previews and the editor's changes to a recorded part build the same frames.
enum SceneArrangementLayout {
    struct Context {
        let current: SceneLayout
        let layout: CaptureLayout
        let visibleSources: Set<CaptureSource>
    }

    static func arrangement(_ context: Context) -> SceneCameraArrangement {
        if context.current.cameraMask == .popout { return .popOut }
        if context.current.cameraFloats(visibleSources: context.visibleSources) { return .floating }
        return .split
    }

    static func screenHeight(_ current: SceneLayout) -> CGFloat {
        current.screenSplitHeight ?? SceneSplitPolicy.inferredHeight(from: current) ?? SceneLayout.defaultScreenSplitHeight
    }

    struct Change {
        let context: Context
        let arrangement: SceneCameraArrangement
    }

    static func layout(_ change: Change) -> SceneLayout {
        let context = change.context
        let current = context.current
        if arrangement(context) == change.arrangement { return current }
        let floats = current.cameraFloats(visibleSources: context.visibleSources)
        let alignment = SceneLayout.cameraInsetAlignment(for: current.cameraFrame)
        let insetSize: CGFloat? = floats ? current.cameraInsetSize(in: context.layout) : nil
        switch change.arrangement {
        case .split where context.layout == .vertical:
            return SceneLayout.screenSplitLayout(.init(
                screenHeight: screenHeight(current), cameraOnTop: current.cameraOnTop, popoutHeadroom: nil
            ))
        case .split:
            return SceneLayout.presetLayout(.webcamLeft, for: context.layout)
        case .floating:
            return SceneLayout.cameraInsetLayout(
                for: context.layout,
                alignment: floats ? alignment : (current.cameraOnTop ? .topRight : .bottomRight),
                shape: .landscape,
                size: insetSize
            )
        case .popOut where context.layout == .vertical && !floats:
            return SceneLayout.screenSplitLayout(.init(
                screenHeight: screenHeight(current), cameraOnTop: false, popoutHeadroom: CameraPopoutStyle.defaultHeadroom
            ))
        case .popOut:
            var sceneLayout = SceneLayout.cameraInsetLayout(
                for: context.layout,
                alignment: floats ? alignment.atBottom : .bottomRight,
                shape: .popout,
                size: insetSize
            )
            sceneLayout.cameraMask = .popout
            return sceneLayout
        }
    }

    struct Stack {
        let current: SceneLayout
        let screenHeight: CGFloat
        let cameraOnTop: Bool
    }

    /// A stacked layout with a new screen height or order; a pop-out keeps its head room.
    static func stacked(_ stack: Stack) -> SceneLayout {
        let popsOut = stack.current.cameraMask == .popout
        return SceneLayout.screenSplitLayout(.init(
            screenHeight: stack.screenHeight,
            cameraOnTop: popsOut ? false : stack.cameraOnTop,
            popoutHeadroom: popsOut ? stack.current.cameraPopoutHeadroom : nil
        ))
    }

    struct Headroom {
        let current: SceneLayout
        let headroom: CGFloat
    }

    /// The picture keeps its size; the screen comes down over the box, as the studio's Pop out height does.
    static func withPopoutHeadroom(_ request: Headroom) -> SceneLayout {
        let headroom = CameraPopoutStyle.clampedHeadroom(request.headroom)
        let pictureHeight = request.current.cameraFrame.standardized.height
        guard pictureHeight > 0 else { return request.current }
        let screenHeight = SceneLayout.clampedScreenSplitHeight(1 - pictureHeight * (1 - headroom))
        return SceneLayout.screenSplitLayout(.init(
            screenHeight: screenHeight,
            cameraOnTop: false,
            popoutHeadroom: (pictureHeight - (1 - screenHeight)) / pictureHeight
        ))
    }
}
