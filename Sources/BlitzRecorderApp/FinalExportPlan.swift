import CoreGraphics
import CoreMedia

enum FinalExportEngine: Equatable {
    case assetExportSession
    case optimizedWriter
}

struct FinalExportSourceInput: Equatable {
    let kind: SceneLayerKind
    /// The file role: `camera` and `camera-2` both fill the camera layer.
    let feed: String
    let duration: CMTime
    let timelineOffset: CMTime
    let sourceStartOffset: CMTime

    init(
        kind: SceneLayerKind,
        feed: String? = nil,
        duration: CMTime,
        timelineOffset: CMTime,
        sourceStartOffset: CMTime = .zero
    ) {
        self.kind = kind
        self.feed = feed ?? kind.defaultFeed
        self.duration = duration
        self.timelineOffset = timelineOffset
        self.sourceStartOffset = sourceStartOffset
    }

    var activeTakeStart: CMTime {
        CMTimeCompare(timelineOffset, .zero) > 0 ? timelineOffset : .zero
    }

    var sourceTimeAtActiveStart: CMTime {
        let offsetSourceStart = CMTimeCompare(timelineOffset, .zero) < 0
            ? CMTimeMultiplyByFloat64(timelineOffset, multiplier: -1)
            : .zero
        return CMTimeAdd(offsetSourceStart, sourceStartOffset)
    }

    var activeTakeEnd: CMTime {
        CMTimeAdd(activeTakeStart, CMTimeSubtract(duration, sourceTimeAtActiveStart))
    }
}

struct FinalExportSourceInsertion: Equatable {
    let kind: SceneLayerKind
    let feed: String
    let sourceStart: CMTime
    let compositionStart: CMTime
    let duration: CMTime
    let sourceDuration: CMTime

    init(
        kind: SceneLayerKind,
        feed: String? = nil,
        sourceStart: CMTime,
        compositionStart: CMTime,
        duration: CMTime,
        sourceDuration: CMTime? = nil
    ) {
        self.kind = kind
        self.feed = feed ?? kind.defaultFeed
        self.sourceStart = sourceStart
        self.compositionStart = compositionStart
        self.duration = duration
        self.sourceDuration = sourceDuration ?? duration
    }

    static func == (lhs: FinalExportSourceInsertion, rhs: FinalExportSourceInsertion) -> Bool {
        lhs.kind == rhs.kind
            && lhs.feed == rhs.feed
            && CMTimeCompare(lhs.sourceStart, rhs.sourceStart) == 0
            && CMTimeCompare(lhs.compositionStart, rhs.compositionStart) == 0
            && CMTimeCompare(lhs.duration, rhs.duration) == 0
            && CMTimeCompare(lhs.sourceDuration, rhs.sourceDuration) == 0
    }

    var timeRange: CMTimeRange {
        CMTimeRange(start: compositionStart, duration: duration)
    }

    func isActive(at time: CMTime) -> Bool {
        CMTimeCompare(time, compositionStart) >= 0
            && CMTimeCompare(time, CMTimeRangeGetEnd(timeRange)) < 0
    }
}

struct FinalExportRenderSegment: Equatable {
    let timeRange: CMTimeRange
    let scene: RecordingScene
    let activeLayerOrder: [SceneLayerKind]

    static func == (lhs: FinalExportRenderSegment, rhs: FinalExportRenderSegment) -> Bool {
        CMTimeRangeEqual(lhs.timeRange, rhs.timeRange)
            && lhs.scene == rhs.scene
            && lhs.activeLayerOrder == rhs.activeLayerOrder
    }
}

struct FinalExportPlan: Equatable {
    let duration: CMTime
    let renderSize: CGSize
    let engine: FinalExportEngine
    let sourceInsertions: [FinalExportSourceInsertion]
    let renderSegments: [FinalExportRenderSegment]
    let timeMap: TimelineTimeMap

    init(
        duration: CMTime,
        renderSize: CGSize,
        engine: FinalExportEngine,
        sourceInsertions: [FinalExportSourceInsertion],
        renderSegments: [FinalExportRenderSegment],
        timeMap: TimelineTimeMap? = nil
    ) {
        self.duration = duration
        self.renderSize = renderSize
        self.engine = engine
        self.sourceInsertions = sourceInsertions
        self.renderSegments = renderSegments
        self.timeMap = timeMap ?? .identity(takeDuration: duration)
    }

    static func == (lhs: FinalExportPlan, rhs: FinalExportPlan) -> Bool {
        CMTimeCompare(lhs.duration, rhs.duration) == 0
            && lhs.renderSize == rhs.renderSize
            && lhs.engine == rhs.engine
            && lhs.sourceInsertions == rhs.sourceInsertions
            && lhs.renderSegments == rhs.renderSegments
            && lhs.timeMap == rhs.timeMap
    }

    var takeDuration: CMTime {
        timeMap.takeDuration.cmTime
    }

    func insertion(for kind: SceneLayerKind) -> FinalExportSourceInsertion? {
        sourceInsertions.first { $0.kind == kind }
    }

    func insertions(for kind: SceneLayerKind) -> [FinalExportSourceInsertion] {
        sourceInsertions.filter { $0.kind == kind }
    }

    /// One composition track's ranges. A feed can fill two layers (camera-2 as Camera 1 in one scene and as the
    /// second camera in another), and each layer has its own track, so match the layer too: inserting both
    /// layers' ranges into one track would double its length past the video's instructions.
    func insertions(_ request: (kind: SceneLayerKind, feed: String)) -> [FinalExportSourceInsertion] {
        sourceInsertions.filter { $0.kind == request.kind && $0.feed == request.feed }
    }
}

enum FinalExportPlanning {
    struct TimelineTrimRequest {
        let sources: [FinalExportSourceInput]
        let offset: CMTime
    }

    struct PlanRequest {
        let settings: RecordingSettings
        let sceneEvents: [RecordingSceneEvent]
        let sources: [FinalExportSourceInput]
        let cuts: [TimelineCut]
        var playbackRate: Double = 1.0
    }

    static func applyingTimelineTrim(_ request: TimelineTrimRequest) -> [FinalExportSourceInput] {
        guard request.offset.isValid,
              request.offset.seconds.isFinite,
              CMTimeCompare(request.offset, .zero) > 0 else {
            return request.sources
        }
        let offset = CMTimeConvertScale(
            request.offset,
            timescale: 600,
            method: .roundHalfAwayFromZero
        )
        return request.sources.map { source in
            FinalExportSourceInput(
                kind: source.kind,
                feed: source.feed,
                duration: source.duration,
                timelineOffset: CMTimeSubtract(source.timelineOffset, offset),
                sourceStartOffset: source.sourceStartOffset
            )
        }
    }

    static func plan(
        settings: RecordingSettings,
        sceneEvents: [RecordingSceneEvent],
        sources: [FinalExportSourceInput],
        cuts: [TimelineCut] = [],
        playbackRate: Double = 1.0
    ) throws -> FinalExportPlan {
        try plan(PlanRequest(
            settings: settings,
            sceneEvents: sceneEvents,
            sources: sources,
            cuts: cuts,
            playbackRate: playbackRate
        ))
    }

    static func plan(_ request: PlanRequest) throws -> FinalExportPlan {
        let settings = request.settings
        let sceneEvents = request.sceneEvents
        guard !request.sources.isEmpty else {
            throw RecorderError.exportUnavailable
        }

        let durationSources = visibleTimelineSources(request.sources, settings: settings, sceneEvents: sceneEvents)
        guard !durationSources.isEmpty else {
            throw RecorderError.exportUnavailable
        }

        let primarySources = durationSources.filter { $0.kind != .secondCamera && $0.feed == $0.kind.defaultFeed }
        let lengthSources = primarySources.isEmpty ? durationSources : primarySources
        let takeDuration = lengthSources
            .map { CMTimeAdd($0.timelineOffset, $0.duration) }
            .reduce(CMTimeAdd(lengthSources[0].timelineOffset, lengthSources[0].duration)) { CMTimeMinimum($0, $1) }
        let timeMap = TimelineTimeMap(
            takeDuration: takeDuration,
            cuts: request.cuts,
            playbackRate: request.playbackRate
        )
        let duration = timeMap.outputDuration.cmTime
        let dimensions = ScreenCaptureGeometry.outputDimensions(for: settings)
        let renderSize = CGSize(width: dimensions.width, height: dimensions.height)
        let insertions = durationSources.flatMap { source in
            Self.sourceInsertions(for: source, timeMap: timeMap)
        }

        return FinalExportPlan(
            duration: duration,
            renderSize: renderSize,
            engine: engine(settings: settings, sceneEvents: sceneEvents),
            sourceInsertions: insertions,
            renderSegments: renderSegments(RenderSegmentRequest(
                settings: settings,
                sceneEvents: sceneEvents,
                timeMap: timeMap,
                renderSize: renderSize,
                sources: durationSources,
                sourceInsertions: insertions,
                transitionSampleInterval: transitionSampleInterval(for: settings)
            )),
            timeMap: timeMap
        )
    }

    static func sourceInsertion(
        for source: FinalExportSourceInput,
        compositionDuration: CMTime
    ) -> FinalExportSourceInsertion {
        let offset = source.timelineOffset
        let offsetSourceStart = CMTimeCompare(offset, .zero) < 0 ? CMTimeMultiplyByFloat64(offset, multiplier: -1) : .zero
        let sourceStart = CMTimeAdd(offsetSourceStart, source.sourceStartOffset)
        let compositionStart = CMTimeCompare(offset, .zero) > 0 ? offset : .zero
        let remainingCompositionDuration = CMTimeSubtract(compositionDuration, compositionStart)
        let remainingSourceDuration = CMTimeSubtract(source.duration, sourceStart)
        let duration = CMTimeMinimum(remainingCompositionDuration, remainingSourceDuration)
        return FinalExportSourceInsertion(
            kind: source.kind,
            feed: source.feed,
            sourceStart: sourceStart,
            compositionStart: compositionStart,
            duration: duration
        )
    }

    static func sourceInsertions(
        for source: FinalExportSourceInput,
        timeMap: TimelineTimeMap
    ) -> [FinalExportSourceInsertion] {
        timeMap.mediaInsertions(TimelineMediaInsertionRequest(
            activeTakeStart: source.activeTakeStart,
            sourceTimeAtActiveStart: source.sourceTimeAtActiveStart,
            sourceEnd: source.duration
        )).compactMap { insertion in
            guard insertion.duration > .zero else { return nil }
            return FinalExportSourceInsertion(
                kind: source.kind,
                feed: source.feed,
                sourceStart: insertion.sourceStart.cmTime,
                compositionStart: insertion.compositionStart.cmTime,
                duration: insertion.duration.cmTime,
                sourceDuration: insertion.sourceDuration.cmTime
            )
        }
    }

    private static func visibleTimelineSources(
        _ sources: [FinalExportSourceInput],
        settings: RecordingSettings,
        sceneEvents: [RecordingSceneEvent]
    ) -> [FinalExportSourceInput] {
        var visibleSources = RecordingScene(settings: settings).enabledSources
        for event in sceneEvents {
            visibleSources.formUnion(event.scene.enabledSources)
        }
        return sources.filter { visibleSources.contains($0.kind.source) }
    }

    private struct RenderSegmentRequest {
        let settings: RecordingSettings
        let sceneEvents: [RecordingSceneEvent]
        let timeMap: TimelineTimeMap
        let renderSize: CGSize
        let sources: [FinalExportSourceInput]
        let sourceInsertions: [FinalExportSourceInsertion]
        let transitionSampleInterval: TimeInterval
    }

    private static func renderSegments(_ request: RenderSegmentRequest) -> [FinalExportRenderSegment] {
        let fallbackScene = RecordingScene(settings: request.settings)
        let timeMap = request.timeMap
        var insertionsByFeed: [String: [FinalExportSourceInsertion]] = [:]
        for insertion in request.sourceInsertions {
            insertionsByFeed[insertion.feed, default: []].append(insertion)
        }
        let sourceTakeRanges = request.sources.map { source in
            CMTimeRange(start: source.activeTakeStart, end: CMTimeMinimum(source.activeTakeEnd, timeMap.takeDuration.cmTime))
        }
        let takeBoundaries = RecordingSceneTimeline.takeBoundaries(RecordingSceneTimeline.BoundaryRequest(
            sceneEvents: request.sceneEvents,
            duration: timeMap.takeDuration.cmTime,
            sourceTimeRanges: sourceTakeRanges,
            transitionSampleInterval: request.transitionSampleInterval
        ))
        var outputBoundaries = takeBoundaries.map { timeMap.outputTime(forTake: $0) }
        for range in timeMap.keptRanges {
            outputBoundaries.append(timeMap.outputTime(forTake: range.takeStart).cmTime)
            outputBoundaries.append(timeMap.outputTime(forTake: range.takeEnd).cmTime)
        }
        outputBoundaries.append(.zero)
        outputBoundaries.append(timeMap.outputDuration.cmTime)
        let uniqueBoundaries = RecordingSceneTimeline.sortedUniqueBoundaries(
            outputBoundaries,
            duration: timeMap.outputDuration.cmTime
        )

        let sortedSceneEvents = request.sceneEvents
            .filter { $0.time.isFinite }
            .sorted { $0.time < $1.time }
        var scenes: [RecordingScene] = []
        var ranges: [CMTimeRange] = []
        if uniqueBoundaries.count >= 2 {
            scenes.reserveCapacity(uniqueBoundaries.count - 1)
            ranges.reserveCapacity(uniqueBoundaries.count - 1)
            for index in 0..<(uniqueBoundaries.count - 1) {
                let start = uniqueBoundaries[index]
                let end = uniqueBoundaries[index + 1]
                guard CMTimeCompare(end, start) > 0 else { continue }
                let takeTime = timeMap.takeTime(forOutput: start)
                scenes.append(RecordingSceneTimeline.scene(
                    at: takeTime.seconds,
                    sortedSceneEvents: sortedSceneEvents,
                    fallbackScene: fallbackScene
                ))
                ranges.append(CMTimeRange(start: start, duration: CMTimeSubtract(end, start)))
            }
        }
        if ranges.isEmpty {
            scenes = [fallbackScene]
            ranges = [CMTimeRange(start: .zero, duration: timeMap.outputDuration.cmTime)]
        }

        let rawSegments = ranges.indices.map { index in
            let endScene = scenes.indices.contains(index + 1) ? scenes[index + 1] : scenes[index]
            let activeLayerOrder = activeLayerOrder(
                startScene: scenes[index],
                endScene: endScene,
                insertionsByFeed: insertionsByFeed,
                timeRange: ranges[index],
                renderSize: request.renderSize
            )
            return FinalExportRenderSegment(
                timeRange: ranges[index],
                scene: scenes[index],
                activeLayerOrder: activeLayerOrder
            )
        }
        return coalescedRenderSegments(rawSegments)
    }

    private static func coalescedRenderSegments(
        _ segments: [FinalExportRenderSegment]
    ) -> [FinalExportRenderSegment] {
        guard var current = segments.first else { return [] }
        var merged: [FinalExportRenderSegment] = []
        merged.reserveCapacity(segments.count)
        for segment in segments.dropFirst() {
            let currentEnd = CMTimeRangeGetEnd(current.timeRange)
            if segment.scene == current.scene,
               segment.activeLayerOrder == current.activeLayerOrder,
               CMTimeCompare(currentEnd, segment.timeRange.start) == 0 {
                let newEnd = CMTimeRangeGetEnd(segment.timeRange)
                current = FinalExportRenderSegment(
                    timeRange: CMTimeRange(
                        start: current.timeRange.start,
                        duration: CMTimeSubtract(newEnd, current.timeRange.start)
                    ),
                    scene: current.scene,
                    activeLayerOrder: current.activeLayerOrder
                )
            } else {
                merged.append(current)
                current = segment
            }
        }
        merged.append(current)
        return merged
    }

    private static func activeLayerOrder(
        startScene: RecordingScene,
        endScene: RecordingScene,
        insertionsByFeed: [String: [FinalExportSourceInsertion]],
        timeRange: CMTimeRange,
        renderSize: CGSize
    ) -> [SceneLayerKind] {
        let availableFeeds = Set(insertionsByFeed.keys)
        let canvas = CGRect(origin: .zero, size: renderSize)
        let startGeometry = SceneRenderGeometry(canvas: canvas, scene: startScene, origin: .upperLeft)
        let endGeometry = SceneRenderGeometry(canvas: canvas, scene: endScene, origin: .upperLeft)

        var orderedKinds = endGeometry.activeLayerOrder
        for kind in startGeometry.activeLayerOrder where !orderedKinds.contains(kind) {
            orderedKinds.append(kind)
        }
        return orderedKinds.filter { kind in
            guard let insertions = insertionsByFeed[startScene.feed(for: kind, available: availableFeeds)] else {
                return false
            }
            return hasActiveInsertion(in: insertions, during: timeRange)
        }
    }

    private static func hasActiveInsertion(
        in sortedInsertions: [FinalExportSourceInsertion],
        during timeRange: CMTimeRange
    ) -> Bool {
        guard !sortedInsertions.isEmpty else { return false }
        let rangeEnd = CMTimeRangeGetEnd(timeRange)
        var lower = 0
        var upper = sortedInsertions.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if CMTimeCompare(CMTimeRangeGetEnd(sortedInsertions[middle].timeRange), timeRange.start) <= 0 {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        guard lower < sortedInsertions.count else { return false }
        let candidate = sortedInsertions[lower]
        return CMTimeCompare(candidate.compositionStart, rangeEnd) < 0 && sourceIsActive(candidate, during: timeRange)
    }

    private static func sourceIsActive(
        _ insertion: FinalExportSourceInsertion,
        during timeRange: CMTimeRange
    ) -> Bool {
        let intersection = CMTimeRangeGetIntersection(insertion.timeRange, otherRange: timeRange)
        return intersection.isValid && CMTimeCompare(intersection.duration, .zero) > 0
    }

    private static func engine(
        settings: RecordingSettings,
        sceneEvents: [RecordingSceneEvent]
    ) -> FinalExportEngine {
        .optimizedWriter
    }

    static func transitionSampleInterval(for settings: RecordingSettings) -> TimeInterval {
        1.0 / Double(max(15, min(240, settings.framesPerSecond)))
    }
}
