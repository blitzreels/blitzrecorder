import AVFoundation
import CoreImage
import os

@MainActor
final class CameraGradePreview {
    struct PopoutTimeline: Equatable {
        let segments: [FinalExportRenderSegment]
        let renderSize: CGSize
        let isCropping: Bool
    }

    private struct PopoutSegment: Equatable {
        let range: CMTimeRange
        let style: CameraPopoutStyle
    }

    struct PlayerEntry {
        let role: String
        let player: AVPlayer
    }

    struct AttachRequest {
        let players: [PlayerEntry]
        let grades: [String: CameraColorGrade]
    }

    private final class GradeBox: @unchecked Sendable {
        private struct State {
            var grade = CameraColorGrade.neutral
            var popouts: [PopoutSegment] = []
            var isInMotion = false
        }

        private let state = OSAllocatedUnfairLock(uncheckedState: State())

        var grade: CameraColorGrade {
            get { state.withLockUnchecked { $0.grade } }
            set { state.withLockUnchecked { $0.grade = newValue } }
        }

        var popouts: [PopoutSegment] {
            get { state.withLockUnchecked { $0.popouts } }
            set { state.withLockUnchecked { $0.popouts = newValue } }
        }

        var isInMotion: Bool {
            get { state.withLockUnchecked { $0.isInMotion } }
            set { state.withLockUnchecked { $0.isInMotion = newValue } }
        }

        var needsComposition: Bool {
            state.withLockUnchecked { !$0.grade.isNeutral || !$0.popouts.isEmpty }
        }
    }

    private final class Entry {
        let role: String
        let player: AVPlayer
        let box = GradeBox()
        var installTask: Task<Void, Never>?
        var isRedrawing = false
        var needsAnotherRedraw = false
        var redrawsForward = false

        init(_ source: PlayerEntry) {
            role = source.role
            player = source.player
        }
    }

    private var entries: [Entry] = []
    private var popoutTimeline: PopoutTimeline?
    private var isGrading = false
    private var isInMotion = false

    func setGrading(_ grading: Bool) {
        guard isGrading != grading else { return }
        isGrading = grading
        entries.forEach(refresh)
    }

    /// Playback and scrubbing cut the person with the fast mask. The frame they stop on is cut again with the
    /// fine one, which is the cut the export makes.
    func setInMotion(_ inMotion: Bool) {
        guard isInMotion != inMotion else { return }
        isInMotion = inMotion
        for entry in entries {
            entry.box.isInMotion = inMotion
            guard !inMotion, !entry.box.popouts.isEmpty, entry.player.currentItem?.videoComposition != nil else {
                continue
            }
            redraw(entry)
        }
    }

    func attach(_ request: AttachRequest) {
        entries.forEach { $0.installTask?.cancel() }
        entries = request.players.map(Entry.init)
        entries.forEach { $0.box.isInMotion = isInMotion }
        popoutTimeline = nil
        update(request.grades)
        entries.forEach(refresh)
    }

    func update(_ grades: [String: CameraColorGrade]) {
        for entry in entries {
            let grade = grades[entry.role] ?? .neutral
            guard grade != entry.box.grade else { continue }
            entry.box.grade = grade
            refresh(entry)
        }
    }

    func updatePopouts(_ timeline: PopoutTimeline) {
        guard popoutTimeline != timeline else { return }
        popoutTimeline = timeline
        for entry in entries {
            let segments: [PopoutSegment] = timeline.isCropping ? [] : timeline.segments.compactMap { segment in
                let scene = segment.scene
                guard scene.sceneLayout.cameraMask == .popout,
                      scene.cameraFeeds.camera == entry.role,
                      segment.activeLayerOrder.contains(.camera) else { return nil }
                let geometry = SceneRenderGeometry(canvas: CGRect(origin: .zero, size: timeline.renderSize),
                                                   scene: scene, origin: .lowerLeft)
                guard let placement = geometry.activePlacements.first(where: { $0.kind == .camera }) else { return nil }
                return PopoutSegment(range: segment.timeRange, style: CameraPopoutStyle(.init(
                    placement: placement, headroom: scene.sceneLayout.cameraPopoutHeadroom
                )))
            }
            guard segments != entry.box.popouts else { continue }
            entry.box.popouts = segments
            refresh(entry)
        }
    }

    private func refresh(_ entry: Entry) {
        guard let item = entry.player.currentItem else { return }
        if !needsComposition(entry) {
            entry.installTask?.cancel()
            entry.installTask = nil
            guard item.videoComposition != nil else { return }
            item.videoComposition = nil
            redraw(entry)
        } else if item.videoComposition == nil {
            install(.init(entry: entry, item: item))
        } else {
            redraw(entry)
        }
    }

    private func needsComposition(_ entry: Entry) -> Bool {
        isGrading || entry.box.needsComposition
    }

    private struct InstallRequest {
        let entry: Entry
        let item: AVPlayerItem
    }

    private func install(_ request: InstallRequest) {
        let entry = request.entry
        let item = request.item
        guard entry.installTask == nil else { return }
        let box = entry.box
        let liveRenderer = CameraPopoutRenderer(masks: CameraPopoutMaskCache(detail: .live))
        let stillRenderer = CameraPopoutRenderer(masks: CameraPopoutMaskCache(detail: .still))
        let asset = item.asset
        entry.installTask = Task { [weak self, weak entry, weak item] in
            let composition = try? await AVVideoComposition.videoComposition(
                with: asset,
                applyingCIFiltersWithHandler: { request in
                    let grade = box.grade
                    let source = request.sourceImage
                    var image = grade.applied(to: grade.cameraInput(from: source))
                    if let segment = Self.popoutSegment(at: request.compositionTime, in: box.popouts) {
                        let renderer = box.isInMotion ? liveRenderer : stillRenderer
                        image = renderer.image(.init(image: image, style: segment.style))
                    }
                    request.finish(with: image, context: nil)
                }
            )
            guard !Task.isCancelled, let entry, let item, let composition else { return }
            entry.installTask = nil
            guard let self, self.needsComposition(entry) else { return }
            item.videoComposition = composition
            self.redraw(entry)
        }
    }

    func redrawLoadedFrames() {
        entries.forEach(redraw)
    }

    private func redraw(_ entry: Entry) {
        guard entry.player.rate == 0 else { return }
        guard !entry.isRedrawing else {
            entry.needsAnotherRedraw = true
            return
        }
        entry.isRedrawing = true
        entry.redrawsForward.toggle()
        let nudge = CMTime(value: entry.redrawsForward ? 1 : -1, timescale: 6_000)
        let target = CMTimeMaximum(.zero, CMTimeAdd(entry.player.currentTime(), nudge))
        entry.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak entry] _ in
            Task { @MainActor in
                guard let self, let entry else { return }
                entry.isRedrawing = false
                guard entry.needsAnotherRedraw else { return }
                entry.needsAnotherRedraw = false
                self.redraw(entry)
            }
        }
    }

    nonisolated private static func popoutSegment(
        at time: CMTime,
        in segments: [PopoutSegment]
    ) -> PopoutSegment? {
        guard !segments.isEmpty else { return nil }
        var lower = 0
        var upper = segments.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if CMTimeCompare(CMTimeRangeGetEnd(segments[middle].range), time) <= 0 {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        guard lower < segments.count, CMTimeRangeContainsTime(segments[lower].range, time: time) else { return nil }
        return segments[lower]
    }
}
