import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

struct BlitzReelsOriginalTrackFile: Equatable, Sendable {
    let role: String
    let url: URL
    let contentType: String

    var isVideo: Bool { contentType == "video/mp4" }
}

struct BlitzReelsAudioTrackInput: Equatable, Sendable {
    let role: String
    let url: URL
    let sourceOffsetSeconds: Double
    let durationSeconds: Double
    let volume: Double
}

struct BlitzReelsHandoffManifest: Encodable, Equatable {
    struct Canvas: Encodable, Equatable {
        let width: Int
        let height: Int
        let fps: Double
        let aspect_ratio: String?
    }

    struct Rect: Encodable, Equatable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    struct ZoomKeyframe: Encodable, Equatable {
        let time_offset_seconds: Double
        let scale: Double
        let focus_x: Double
        let focus_y: Double
        let easing: String
    }

    struct VideoLayer: Encodable, Equatable {
        let role: String
        let media_asset_id: String
        let source_start_seconds: Double
        let source_end_seconds: Double
        let layer_index: Int
        let canvas_rect: Rect
        let source_crop: Rect?
        let fit_mode: String
        let mask_shape: String
        let mask_radius: Double
        let volume: Double?
        let zoom_keyframes: [ZoomKeyframe]?
    }

    struct VideoSegment: Encodable, Equatable {
        let output_start_seconds: Double
        let output_duration_seconds: Double
        let layers: [VideoLayer]
    }

    struct AudioSegment: Encodable, Equatable {
        let role: String
        let media_asset_id: String
        let output_start_seconds: Double
        let output_duration_seconds: Double
        let source_start_seconds: Double
        let source_end_seconds: Double
        let volume: Double
    }

    struct TranscriptWordPayload: Encodable, Equatable {
        let word: String
        let start_seconds: Double
        let end_seconds: Double
        let confidence: Double?
    }

    struct TranscriptSegmentPayload: Encodable, Equatable {
        let start_seconds: Double
        let end_seconds: Double
        let text: String
        let confidence: Double?
        let speaker_label: String?
        let words: [TranscriptWordPayload]?
    }

    struct TranscriptPayload: Encodable, Equatable {
        let source_media_asset_id: String
        let segments: [TranscriptSegmentPayload]
    }

    let organization_id: String
    let title: String
    let source_project_id: String
    let edit_revision: Int
    let framing_preset: String?
    let auto_look_id: String?
    let canvas: Canvas
    let video_segments: [VideoSegment]
    let audio_segments: [AudioSegment]
    let transcript: TranscriptPayload?
}

struct BlitzReelsProjectHandoffResponse: Decodable, Equatable {
    let project_id: String
    let project_url: String
    let video_item_count: Int
    let audio_item_count: Int
    let caption_count: Int
    let zoom_keyframe_count: Int?
}

enum BlitzReelsHandoffFramingPreset: String, Equatable, Sendable {
    /// Preserves the exact BlitzRecorder scene rects, masks, and crops.
    case asEdited = "as_edited"
    /// On 9:16 portrait multi-layer takes, frames the camera into the House Style
    /// bottom avatar card (90, 1110, 900x760, r=18) and docks the screen above it.
    case houseAvatarCard = "house_avatar_card"
}

enum BlitzReelsProjectPackageBuilder {
    struct CompileRequest {
        let organizationID: String
        let project: RecordingProject
        let settings: RecordingSettings
        let exportPlan: FinalExportPlan
        let assetIDsByRole: [String: String]
        let audioTracks: [BlitzReelsAudioTrackInput]
        let transcript: RecordingTranscript?
        let framingPreset: BlitzReelsHandoffFramingPreset
        let autoLookID: String?

        init(
            organizationID: String,
            project: RecordingProject,
            settings: RecordingSettings,
            exportPlan: FinalExportPlan,
            assetIDsByRole: [String: String],
            audioTracks: [BlitzReelsAudioTrackInput],
            transcript: RecordingTranscript?,
            framingPreset: BlitzReelsHandoffFramingPreset = .asEdited,
            autoLookID: String? = nil
        ) {
            self.organizationID = organizationID
            self.project = project
            self.settings = settings
            self.exportPlan = exportPlan
            self.assetIDsByRole = assetIDsByRole
            self.audioTracks = audioTracks
            self.transcript = transcript
            self.framingPreset = framingPreset
            self.autoLookID = autoLookID
        }
    }

    static func aspectRatioString(for size: CGSize) -> String? {
        guard size.width > 0, size.height > 0 else { return nil }
        let ratio = size.width / size.height
        if abs(ratio - (16.0 / 9.0)) < 0.05 { return "16:9" }
        if abs(ratio - (9.0 / 16.0)) < 0.05 { return "9:16" }
        if abs(ratio - 1.0) < 0.05 { return "1:1" }
        if abs(ratio - 0.8) < 0.05 { return "4:5" }
        return nil
    }

    /// Returns the original source files that exist and are readable for a multi-layer BlitzReels handoff.
    static func originalSourceFiles(
        for project: RecordingProject,
        settings: RecordingSettings,
        sceneEvents: [RecordingSceneEvent]
    ) -> [BlitzReelsOriginalTrackFile] {
        guard project.edits.chromePrivacy?.options.enabled != true, project.edits.privacyMasks.isEmpty else { return [] }
        let store = TakeFileStore()
        let take = store.recordingTake(from: project, settings: settings, outputFormat: .mp4)
        let scenes = [RecordingScene(settings: settings)] + sceneEvents.map(\.scene)
        let visibleVideoSources = scenes.reduce(into: Set<CaptureSource>()) { $0.formUnion($1.enabledSources) }

        var files: [BlitzReelsOriginalTrackFile] = []
        var seenPaths = Set<String>()

        func appendIfReadable(role: String, url: URL, contentType: String) {
            let standardized = url.standardizedFileURL.path
            guard FileManager.default.isReadableFile(atPath: standardized),
                  seenPaths.insert("\(role):\(standardized)").inserted else { return }
            files.append(.init(role: role, url: url, contentType: contentType))
        }

        if visibleVideoSources.contains(.screen) {
            appendIfReadable(role: "screen", url: take.screenURL, contentType: "video/mp4")
        }
        if visibleVideoSources.contains(.camera) {
            appendIfReadable(role: "camera", url: take.cameraURL, contentType: "video/mp4")
            let referencedAngleRoles = Set(scenes.map(\.cameraFeeds.camera))
                .union(scenes.filter { $0.sceneLayout.secondCameraFrame != nil }.map(\.cameraFeeds.secondCamera))
            for angleFile in take.cameraAngleFiles where referencedAngleRoles.contains(angleFile.role) {
                appendIfReadable(role: angleFile.role, url: angleFile.url, contentType: "video/mp4")
            }
        }

        if settings.enabledSources.contains(.microphone) && !settings.hiddenSources.contains(.microphone) {
            appendIfReadable(role: "microphone", url: take.audioURL, contentType: "audio/mp4")
        }
        if settings.enabledSources.contains(.systemAudio) && !settings.hiddenSources.contains(.systemAudio) {
            appendIfReadable(role: "systemAudio", url: take.systemAudioURL, contentType: "audio/mp4")
        }
        return files
    }

    static func canSendOriginalLayers(_ project: RecordingProject, settings: RecordingSettings) -> Bool {
        let store = TakeFileStore()
        let resolvedSettings = store.recordingSettings(from: project, baseSettings: settings, outputFormat: .mp4)
        let events = store.sceneEvents(from: project)
        return originalSourceFiles(for: project, settings: resolvedSettings, sceneEvents: events)
            .contains(where: \.isVideo)
    }

    /// Compiles a `FinalExportPlan` (which already resolves cuts, silences, mistakes, scene switches, and source offsets)
    /// into a multi-layer BlitzReels handoff manifest without re-encoding or flattening layers.
    static func compile(_ request: CompileRequest) -> BlitzReelsHandoffManifest {
        let plan = request.exportPlan
        let canvasBounds = CGRect(origin: .zero, size: plan.renderSize)
        let availableFeeds = Set(plan.sourceInsertions.map(\.feed))
        let hasSeparateAudio = !request.audioTracks.isEmpty

        var videoSegments: [BlitzReelsHandoffManifest.VideoSegment] = []

        for renderSegment in plan.renderSegments {
            let segStart = renderSegment.timeRange.start.seconds
            let segEnd = renderSegment.timeRange.end.seconds
            guard segEnd - segStart > 1e-4 else { continue }

            let policy = SceneRenderPlacementPolicy(
                canvas: canvasBounds,
                scene: renderSegment.scene,
                origin: .upperLeft
            )
            // BlitzReels layer_index: 0 is topmost. `activePlacements` is back-to-front, so reverse it.
            let frontToBackPlacements = Array(policy.activePlacements.reversed())

            // Split the render segment at any insertion seam (e.g., silence/retake cuts inside one scene).
            var cutBoundaries = Set<Double>([segStart, segEnd])
            for insertion in plan.sourceInsertions {
                let s0 = insertion.compositionStart.seconds
                let s1 = CMTimeRangeGetEnd(insertion.timeRange).seconds
                if s0 > segStart + 1e-4 && s0 < segEnd - 1e-4 { cutBoundaries.insert(s0) }
                if s1 > segStart + 1e-4 && s1 < segEnd - 1e-4 { cutBoundaries.insert(s1) }
            }
            let sortedBoundaries = cutBoundaries.sorted()

            for boundaryIndex in 0..<(sortedBoundaries.count - 1) {
                let sliceStart = sortedBoundaries[boundaryIndex]
                let sliceEnd = sortedBoundaries[boundaryIndex + 1]
                let sliceDuration = sliceEnd - sliceStart
                guard sliceDuration > 1e-4 else { continue }
                let sliceMid = (sliceStart + sliceEnd) / 2
                let sliceTakeStart: Double
                if let kept = plan.timeMap.keptRanges.first(where: {
                    $0.outputStart.seconds <= sliceMid + 1e-4 && $0.outputEnd.seconds >= sliceMid - 1e-4
                }) {
                    sliceTakeStart = kept.takeStart.seconds + max(0, sliceStart - kept.outputStart.seconds)
                } else {
                    sliceTakeStart = sliceStart
                }
                let sliceTakeEnd = sliceTakeStart + sliceDuration
                let isPortrait = plan.renderSize.height > plan.renderSize.width
                let useHouseDocking = request.framingPreset == .houseAvatarCard && isPortrait
                let hasScreenInSlice = frontToBackPlacements.contains { placement in
                    placement.kind == .screen
                        && request.assetIDsByRole[renderSegment.scene.feed(for: .screen, available: availableFeeds)] != nil
                }

                var layers: [BlitzReelsHandoffManifest.VideoLayer] = []
                for (zIndex, placement) in frontToBackPlacements.enumerated() {
                    let feed = renderSegment.scene.feed(for: placement.kind, available: availableFeeds)
                    guard let assetID = request.assetIDsByRole[feed] else { continue }
                    guard let insertion = plan.sourceInsertions.first(where: { ins in
                        ins.kind == placement.kind
                            && ins.feed == feed
                            && ins.compositionStart.seconds <= sliceMid + 1e-4
                            && CMTimeRangeGetEnd(ins.timeRange).seconds >= sliceMid - 1e-4
                    }) else { continue }

                    let offsetInInsertion = max(0, sliceStart - insertion.compositionStart.seconds)
                    let sourceStart = max(0, insertion.sourceStart.seconds + offsetInInsertion)
                    let sourceEnd = sourceStart + sliceDuration
                    guard sourceEnd > sourceStart + 1e-4 else { continue }

                    let resolvedPlacement = dockedPlacement(
                        for: placement,
                        canvas: plan.renderSize,
                        policy: policy,
                        useHouseDocking: useHouseDocking,
                        hasScreenInSlice: hasScreenInSlice
                    )
                    let crop = normalizedCrop(for: placement.kind, in: renderSegment.scene)
                    let zoomKeyframes: [BlitzReelsHandoffManifest.ZoomKeyframe]? = placement.kind == .screen
                        ? screenZoomKeyframes(
                            track: request.project.edits.zoom,
                            takeStart: sliceTakeStart,
                            takeEnd: sliceTakeEnd
                        )
                        : nil

                    layers.append(.init(
                        role: feed,
                        media_asset_id: assetID,
                        source_start_seconds: rounded(sourceStart),
                        source_end_seconds: rounded(sourceEnd),
                        layer_index: zIndex,
                        canvas_rect: .init(
                            x: rounded(resolvedPlacement.rect.minX),
                            y: rounded(resolvedPlacement.rect.minY),
                            width: rounded(max(1, resolvedPlacement.rect.width)),
                            height: rounded(max(1, resolvedPlacement.rect.height))
                        ),
                        source_crop: crop,
                        fit_mode: resolvedPlacement.fitMode,
                        mask_shape: resolvedPlacement.maskShape,
                        mask_radius: rounded(max(0, resolvedPlacement.cornerRadius)),
                        volume: hasSeparateAudio ? 0 : nil,
                        zoom_keyframes: zoomKeyframes
                    ))
                }

                if !layers.isEmpty {
                    videoSegments.append(.init(
                        output_start_seconds: rounded(sliceStart),
                        output_duration_seconds: rounded(sliceDuration),
                        layers: layers
                    ))
                }
            }
        }

        // Map every kept range of the local edit onto each original audio track.
        let trimOffset = max(0, request.project.timelineTrimOffsetSeconds)
        var audioSegments: [BlitzReelsHandoffManifest.AudioSegment] = []
        for track in request.audioTracks {
            guard let assetID = request.assetIDsByRole[track.role], track.durationSeconds > 0 else { continue }
            for kept in plan.timeMap.keptRanges {
                let takeStart = kept.takeStart.seconds
                let takeEnd = kept.takeEnd.seconds
                let outputStart = kept.outputStart.seconds
                let sourceStart = max(0, takeStart + trimOffset - track.sourceOffsetSeconds)
                let sourceEnd = min(track.durationSeconds, takeEnd + trimOffset - track.sourceOffsetSeconds)
                let duration = sourceEnd - sourceStart
                guard duration > 1e-3 else { continue }
                let clippedLead = max(0, sourceStart - (takeStart + trimOffset - track.sourceOffsetSeconds))
                audioSegments.append(.init(
                    role: track.role,
                    media_asset_id: assetID,
                    output_start_seconds: rounded(outputStart + clippedLead),
                    output_duration_seconds: rounded(duration),
                    source_start_seconds: rounded(sourceStart),
                    source_end_seconds: rounded(sourceEnd),
                    volume: rounded(max(0, min(2, track.volume)))
                ))
            }
        }

        let transcriptPayload = buildTranscriptPayload(
            transcript: request.transcript,
            audioTracks: request.audioTracks,
            assetIDsByRole: request.assetIDsByRole,
            fallbackVideoRole: videoSegments.first?.layers.first?.role,
            trimOffset: trimOffset
        )

        return BlitzReelsHandoffManifest(
            organization_id: request.organizationID,
            title: request.project.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "BlitzRecorder Take"
                : request.project.title,
            source_project_id: request.project.id.uuidString,
            edit_revision: request.project.editRevision,
            framing_preset: request.framingPreset == .asEdited ? nil : request.framingPreset.rawValue,
            auto_look_id: request.autoLookID,
            canvas: .init(
                width: Int(plan.renderSize.width.rounded()),
                height: Int(plan.renderSize.height.rounded()),
                fps: Double(request.settings.framesPerSecond),
                aspect_ratio: aspectRatioString(for: plan.renderSize)
            ),
            video_segments: videoSegments,
            audio_segments: audioSegments,
            transcript: transcriptPayload
        )
    }

    private static func buildTranscriptPayload(
        transcript: RecordingTranscript?,
        audioTracks: [BlitzReelsAudioTrackInput],
        assetIDsByRole: [String: String],
        fallbackVideoRole: String?,
        trimOffset: Double
    ) -> BlitzReelsHandoffManifest.TranscriptPayload? {
        guard let transcript, !transcript.segments.isEmpty else { return nil }
        let micTrack = audioTracks.first { $0.role == "microphone" }
        let sourceRole: String?
        let sourceOffset: Double
        if let micTrack, assetIDsByRole[micTrack.role] != nil {
            sourceRole = micTrack.role
            sourceOffset = micTrack.sourceOffsetSeconds
        } else {
            sourceRole = fallbackVideoRole
            sourceOffset = 0
        }
        guard let sourceRole, let sourceAssetID = assetIDsByRole[sourceRole] else { return nil }

        let allWords = transcript.words ?? []
        let segments: [BlitzReelsHandoffManifest.TranscriptSegmentPayload] = transcript.segments.compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let start = max(0, segment.startTime + trimOffset - sourceOffset)
            let end = max(start + 0.01, segment.endTime + trimOffset - sourceOffset)
            let segmentWords = allWords
                .filter { $0.startTime >= segment.startTime - 0.05 && $0.endTime <= segment.endTime + 0.05 }
                .compactMap { word -> BlitzReelsHandoffManifest.TranscriptWordPayload? in
                    let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return nil }
                    let wStart = max(0, word.startTime + trimOffset - sourceOffset)
                    let wEnd = max(wStart + 0.005, word.endTime + trimOffset - sourceOffset)
                    return .init(
                        word: trimmed,
                        start_seconds: rounded(wStart),
                        end_seconds: rounded(wEnd),
                        confidence: Double(word.confidence)
                    )
                }
            return .init(
                start_seconds: rounded(start),
                end_seconds: rounded(end),
                text: text,
                confidence: Double(segment.confidence),
                speaker_label: transcript.speakerName(for: segment.speakerID),
                words: segmentWords.isEmpty ? nil : segmentWords
            )
        }
        guard !segments.isEmpty else { return nil }
        return .init(source_media_asset_id: sourceAssetID, segments: segments)
    }

    private static func normalizedCrop(
        for kind: SceneLayerKind,
        in scene: RecordingScene
    ) -> BlitzReelsHandoffManifest.Rect? {
        switch kind {
        case .screen:
            guard let crop = scene.screenSourceGeometry.normalizedCrop else { return nil }
            let x = max(0, min(1, crop.minX))
            let y = max(0, min(1, crop.minY))
            let width = max(0.01, min(1 - x, crop.width))
            let height = max(0.01, min(1 - y, crop.height))
            if x <= 0.001 && y <= 0.001 && width >= 0.999 && height >= 0.999 { return nil }
            return .init(x: rounded(x), y: rounded(y), width: rounded(width), height: rounded(height))
        case .camera, .secondCamera:
            let amount = kind == .secondCamera ? scene.secondCameraCropAmount : scene.cameraCropAmount
            let rawPosition = kind == .secondCamera ? scene.secondCameraCropPosition : scene.cameraCropPosition
            let width = max(0.1, min(1, 1 - amount.x))
            let height = max(0.1, min(1, 1 - amount.y))
            if width >= 0.999 && height >= 0.999 { return nil }
            let position = SceneCanvasOrigin.upperLeft.cropPosition(rawPosition)
            let maxOffsetX = (1 - width) / 2
            let maxOffsetY = (1 - height) / 2
            let x = max(0, min(1 - width, maxOffsetX + position.x * maxOffsetX))
            let y = max(0, min(1 - height, maxOffsetY + position.y * maxOffsetY))
            return .init(x: rounded(x), y: rounded(y), width: rounded(width), height: rounded(height))
        }
    }

    private struct ResolvedLayerPlacement {
        let rect: CGRect
        let fitMode: String
        let maskShape: String
        let cornerRadius: Double
    }

    private static func dockedPlacement(
        for placement: SceneRenderLayerPlacement,
        canvas: CGSize,
        policy: SceneRenderPlacementPolicy,
        useHouseDocking: Bool,
        hasScreenInSlice: Bool
    ) -> ResolvedLayerPlacement {
        if useHouseDocking {
            let sx = canvas.width / 1080.0
            let sy = canvas.height / 1920.0
            let radiusScale = min(sx, sy)
            if placement.kind == .camera {
                return .init(
                    rect: CGRect(x: 90 * sx, y: 1110 * sy, width: 900 * sx, height: 760 * sy),
                    fitMode: "cover",
                    maskShape: "rounded",
                    cornerRadius: 18 * radiusScale
                )
            }
            if placement.kind == .screen, hasScreenInSlice {
                return .init(
                    rect: CGRect(x: 60 * sx, y: 180 * sy, width: 960 * sx, height: 640 * sy),
                    fitMode: "contain",
                    maskShape: "rounded",
                    cornerRadius: 14 * radiusScale
                )
            }
        }
        let fitMode = placement.videoPlacement.contentMode == .aspectFit ? "contain" : "cover"
        let isCircle = placement.kind == .camera && policy.rendersCircularCamera
        let maskShape = isCircle ? "circle" : (placement.cornerRadius > 0.5 ? "rounded" : "none")
        return .init(
            rect: placement.targetRect,
            fitMode: fitMode,
            maskShape: maskShape,
            cornerRadius: placement.cornerRadius
        )
    }

    /// Projects BlitzRecorder's active `ScreenZoomTrack` (defined in take time) onto a single output layer slice.
    static func screenZoomKeyframes(
        track: ScreenZoomTrack,
        takeStart: Double,
        takeEnd: Double
    ) -> [BlitzReelsHandoffManifest.ZoomKeyframe]? {
        guard track.isActive, takeEnd > takeStart + 1e-4 else { return nil }
        let duration = takeEnd - takeStart

        func makeKeyframe(offset: Double, sample: ScreenZoomSample, easing: ScreenZoomEasing) -> BlitzReelsHandoffManifest.ZoomKeyframe {
            let scale = ScreenZoomTrack.magnification(forAmount: Double(sample.amount))
            let fx = max(-1.0, min(1.0, Double(sample.position.x)))
            let fy = max(-1.0, min(1.0, Double(sample.position.y)))
            return .init(
                time_offset_seconds: rounded(max(0, min(duration, offset))),
                scale: rounded(scale),
                focus_x: rounded(fx),
                focus_y: rounded(fy),
                easing: easing.rawValue
            )
        }

        let startSample = track.sample(at: takeStart)
        let interior = track.keyframes.filter { $0.time > takeStart + 1e-3 && $0.time < takeEnd - 1e-3 }
        let endSample = track.sample(at: takeEnd)
        let firstEasing = interior.first?.easing
            ?? track.keyframes.first(where: { $0.time >= takeEnd })?.easing
            ?? .easeInOut

        var result: [BlitzReelsHandoffManifest.ZoomKeyframe] = [
            makeKeyframe(offset: 0, sample: startSample, easing: firstEasing)
        ]
        for keyframe in interior {
            result.append(makeKeyframe(
                offset: keyframe.time - takeStart,
                sample: ScreenZoomSample(amount: CGFloat(keyframe.amount), position: keyframe.position),
                easing: keyframe.easing
            ))
        }
        let endEasing = interior.last?.easing ?? firstEasing
        result.append(makeKeyframe(offset: duration, sample: endSample, easing: endEasing))

        guard result.contains(where: { $0.scale > 1.001 }) else { return nil }
        return result
    }

    private static func rounded(_ value: Double) -> Double {
        (value * 10_000).rounded() / 10_000
    }
}
