import AppKit
import SwiftUI

/// Timeline times, in display seconds, that a dragged item's edges stick to.
struct EditorTimelineSnapTargets: Equatable {
    static let distance: CGFloat = 8

    let times: [Double]

    init(_ times: [Double]) {
        var unique: [Double] = []
        for time in times.filter(\.isFinite).sorted() where unique.last.map({ time - $0 > 1e-6 }) ?? true {
            unique.append(time)
        }
        self.times = unique
    }

    struct Query {
        let time: Double
        let tolerance: Double
    }

    func nearest(_ query: Query) -> Double? {
        guard query.time.isFinite, query.tolerance > 0, !times.isEmpty else { return nil }
        var lower = 0
        var upper = times.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if times[middle] < query.time { lower = middle + 1 } else { upper = middle }
        }
        let closest = [lower - 1, lower].filter(times.indices.contains).map { times[$0] }
            .min { abs($0 - query.time) < abs($1 - query.time) }
        guard let closest, abs(closest - query.time) <= query.tolerance else { return nil }
        return closest
    }
}

/// A range dragged across the timeline. Both ends stick to nearby clip edges, cuts, sentences and the playhead,
/// so a range that stops a few pixels short of a clip edge takes the whole gap instead of leaving a sliver clip.
enum EditorTimelineRangeDrag {
    struct Request {
        let anchorX: CGFloat
        let headX: CGFloat
        let pixelsPerSecond: CGFloat
        let projection: EditorTimelineProjection
        /// Nil while ⌘ is held, which places both ends freely.
        let targets: EditorTimelineSnapTargets?
    }

    struct Result: Equatable {
        let range: EditorTimeRange
        /// Where the moving end stuck, in display seconds.
        let snappedTime: Double?
    }

    static func resolve(_ request: Request) -> Result? {
        guard request.pixelsPerSecond.isFinite, request.pixelsPerSecond > 0,
            request.anchorX.isFinite, request.headX.isFinite, request.projection.duration > 0 else { return nil }
        let limit = request.projection.duration
        let freeAnchor = min(limit, max(0, Double(request.anchorX / request.pixelsPerSecond)))
        let freeHead = min(limit, max(0, Double(request.headX / request.pixelsPerSecond)))
        let tolerance = Double(EditorTimelineSnapTargets.distance / request.pixelsPerSecond)
        let anchor = request.targets?.nearest(.init(time: freeAnchor, tolerance: tolerance)) ?? freeAnchor
        var snappedHead = request.targets?.nearest(.init(time: freeHead, tolerance: tolerance))
        if snappedHead == anchor { snappedHead = nil }
        let head = snappedHead ?? freeHead
        guard let range = request.projection.takeRange(.init(start: anchor, end: head)) else { return nil }
        return .init(range: range, snappedTime: snappedHead)
    }
}

extension EditorTimelineView {
    /// Cuts and clip edges, scenes, chapters, transcript sentences, the playhead and both ends.
    private var fixedSnapTimes: [Double] {
        var times = [0, projection.duration, projection.displayTime(playback.currentTime)]
        for clip in clipLayout.clips {
            times += [clip.start, clip.end]
        }
        times += sceneEvents.map { projection.displayTime($0.time) }
        for chapter in timelineChapters {
            times.append(projection.displayTime(chapter.time))
            if let end = chapter.endTime { times.append(projection.displayTime(end)) }
        }
        for segment in transcript?.segments ?? [] {
            times += [projection.displayTime(segment.startTime), projection.displayTime(segment.endTime)]
        }
        return times
    }

    private func placedSnapTimes(_ isIncluded: (EditorPlacedItem) -> Bool) -> [Double] {
        placedTracks.flatMap(\.items).filter { $0.canChangeTiming && isIncluded($0) }.flatMap {
            [projection.displayTime($0.timing.start), projection.displayTime($0.timing.end)]
        }
    }

    /// What a dragged item's edges stick to: everything on the timeline but the item itself.
    func snapTargets(excluding id: EditorPlacedItem.ID) -> EditorTimelineSnapTargets {
        .init(fixedSnapTimes + placedSnapTimes { $0.id != id })
    }

    /// What the ends of a dragged range stick to.
    var rangeSnapTargets: EditorTimelineSnapTargets {
        .init(fixedSnapTimes + placedSnapTimes { _ in true })
    }

    /// The targets are worked out once per drag: a long take has thousands of cuts and sentences.
    func dragRange(_ value: DragGesture.Value, pixelsPerSecond: CGFloat) {
        guard !clipTrim.isActive, !isPlacedTrack(at: value.startLocation.y) else { return }
        if rangeDragSnap?.start != value.startLocation {
            rangeDragSnap = .init(start: value.startLocation, targets: rangeSnapTargets)
        }
        guard let result = EditorTimelineRangeDrag.resolve(.init(
            anchorX: value.startLocation.x, headX: value.location.x, pixelsPerSecond: pixelsPerSecond,
            projection: projection,
            targets: NSEvent.modifierFlags.contains(.command) ? nil : rangeDragSnap?.targets
        )) else { return }
        if snapGuideTime != result.snappedTime { snapGuideTime = result.snappedTime }
        if selection != .range(result.range) { selection = .range(result.range) }
    }

    func endRangeDrag() {
        rangeDragSnap = nil
        snapGuideTime = nil
    }
}

struct EditorTimelineRangeDragSnap {
    let start: CGPoint
    let targets: EditorTimelineSnapTargets
}
