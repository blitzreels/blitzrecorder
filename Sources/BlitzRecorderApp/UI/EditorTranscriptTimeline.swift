import SwiftUI

struct EditorTranscriptItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case word
        case phrase
        case nonDialogue
    }

    let id: Int
    let range: EditorTimeRange
    let text: String
    let kind: Kind
}

enum EditorTranscriptTimeline {
    struct Request {
        let transcript: RecordingTranscript
        let windows: [SilenceWindow]
        let threshold: Double
        let duration: Double
        var paddingBefore: Double = 0.15
        var paddingAfter: Double = 0.15
        var minimumSilence: Double = 0.12
    }

    static func items(_ request: Request) -> [EditorTranscriptItem] {
        guard request.duration.isFinite, request.duration > 0 else { return [] }
        let transcript = request.transcript
        var items: [EditorTranscriptItem] = []
        if let words = transcript.words, !words.isEmpty {
            for word in words {
                append((range: .init(start: word.startTime, end: word.endTime), text: word.text, kind: .word))
            }
        } else {
            for segment in transcript.segments {
                append((range: .init(start: segment.startTime, end: segment.endTime), text: segment.text, kind: .phrase))
            }
        }
        let spoken = items.map(\.range)
        let speechSource = spoken + (transcript.speechRanges ?? []).map {
            EditorTimeRange(start: $0.startTime, end: $0.endTime)
        }
        let speech = merged(speechSource).map {
            EditorTimeRange(start: max(0, $0.start - request.paddingBefore), end: min(request.duration, $0.end + request.paddingAfter))
        }
        let sounds = mergedLoudWindows(request.windows, threshold: request.threshold, duration: request.duration)
        var speechIndex = 0
        for sound in sounds {
            var cursor = sound.start
            while speechIndex < speech.count && speech[speechIndex].end <= cursor { speechIndex += 1 }
            for voice in speech.dropFirst(speechIndex) {
                if voice.start >= sound.end { break }
                if voice.start - cursor >= request.minimumSilence {
                    append((range: .init(start: cursor, end: min(sound.end, voice.start)),
                            text: "Silence", kind: .nonDialogue))
                }
                cursor = max(cursor, voice.end)
                if cursor >= sound.end { break }
            }
            if sound.end - cursor >= request.minimumSilence {
                append((range: .init(start: cursor, end: sound.end), text: "Silence", kind: .nonDialogue))
            }
        }
        return items.sorted { $0.range.start < $1.range.start }

        func append(_ item: (range: EditorTimeRange, text: String, kind: EditorTranscriptItem.Kind)) {
            let (range, text, kind) = item
            guard let bounded = EditorTimeRange.resolve(.init(
                anchor: range.start, head: range.end, duration: request.duration
            )), bounded.duration > 0, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            items.append(.init(id: items.count, range: bounded, text: text, kind: kind))
        }
    }

    struct RemainingSilence {
        let cuts: [TimelineCut]
        let projection: EditorTimelineProjection
    }

    struct ClassificationRequest {
        let items: [EditorTranscriptItem]
        let cuts: [TimelineCut]
    }

    static func classifiedItems(_ request: ClassificationRequest) -> [EditorTranscriptItem] {
        let ranges = merged(request.cuts.filter { $0.kind == .silence && $0.isEnabled }.map {
            EditorTimeRange(start: $0.start, end: $0.end)
        })
        var result: [EditorTranscriptItem] = []
        var index = 0
        for item in request.items {
            guard item.kind == .nonDialogue else {
                result.append(.init(id: result.count, range: item.range, text: item.text, kind: item.kind))
                continue
            }
            while index < ranges.count, ranges[index].end <= item.range.start { index += 1 }
            for range in ranges.dropFirst(index) {
                guard range.start < item.range.end else { break }
                let overlap = EditorTimeRange(start: max(range.start, item.range.start), end: min(range.end, item.range.end))
                if ((overlap.end - overlap.start) * 600).rounded() >= 1 {
                    result.append(.init(id: result.count, range: overlap, text: item.text, kind: item.kind))
                }
            }
        }
        return result
    }

    static func remainingSilence(_ request: RemainingSilence) -> [TimelineCut] {
        request.cuts.filter {
            ((request.projection.displayTime($0.end) - request.projection.displayTime($0.start)) * 600).rounded() >= 1
        }
    }

    /// Linear-time merge for the 20 ms silence window grid (up to ~180k windows per hour), avoiding a full sort
    /// when windows are already ordered by start time.
    private static func mergedLoudWindows(
        _ windows: [SilenceWindow], threshold: Double, duration: Double
    ) -> [EditorTimeRange] {
        var result: [EditorTimeRange] = []
        var lastStart = -Double.infinity
        var needsSort = false
        for window in windows where window.decibels > threshold && window.start.isFinite && window.end.isFinite {
            let start = max(0, window.start - 0.06)
            let end = min(duration, window.end + 0.06)
            guard end > start else { continue }
            if start < lastStart { needsSort = true }
            lastStart = start
            if !needsSort, let last = result.last, start <= last.end {
                result[result.count - 1] = .init(start: last.start, end: max(last.end, end))
            } else {
                result.append(.init(start: start, end: end))
            }
        }
        return needsSort ? merged(result) : result
    }

    static func merged(_ ranges: [EditorTimeRange]) -> [EditorTimeRange] {
        var result: [EditorTimeRange] = []
        for range in ranges.filter({ $0.start.isFinite && $0.end.isFinite && $0.end > $0.start })
            .sorted(by: { $0.start < $1.start }) {
            if let last = result.last, range.start <= last.end {
                result[result.count - 1] = .init(start: last.start, end: max(last.end, range.end))
            } else {
                result.append(range)
            }
        }
        return result
    }
}

struct EditorTranscriptStrip: View {
    struct Configuration {
        let layout: EditorTranscriptLayout
        let viewport: EditorTimelineViewport
        let pixelsPerSecond: CGFloat
        let width: CGFloat
        let height: CGFloat
        let selections: [EditorTimeRange]
        let onSelect: (EditorTimelineRangeClick) -> Void
    }

    let configuration: Configuration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hoveredRange: EditorTimeRange?

    var body: some View {
        let runs = configuration.layout.coalescedRuns(.init(
            viewport: configuration.viewport, pixelsPerSecond: configuration.pixelsPerSecond))
        let selectedRanges = SilenceSegmentSelection.coalesced(configuration.selections)
        Canvas { context, size in
            for run in runs {
                let selected = isSelected(run, in: selectedRanges)
                let hovered = hoveredRange.map { range in run.items.contains { $0.source.range == range } } ?? false
                let isSilence = run.kind == .nonDialogue
                let tint = isSilence ? BlitzUI.recordRed : BlitzUI.accent
                let inset: CGFloat = run.width >= 8 ? 0.5 : 0
                let rect = CGRect(
                    x: run.x + inset, y: 8, width: max(1, run.width - inset * 2), height: size.height - 16)
                let path = Path(roundedRect: rect, cornerRadius: run.width >= 8 ? 3 : 0)
                context.fill(path, with: .color(tint.opacity(
                    isSilence ? (selected || hovered ? 0.32 : 0.18) : (selected || hovered ? 0.22 : 0.09))))
                if selected || hovered {
                    context.stroke(path, with: .color(isSilence || hovered ? tint : BlitzUI.secondaryText),
                                   lineWidth: hovered ? 2 : 1)
                }
                guard run.width >= 28 else { continue }
                guard run.kind == .nonDialogue || CGFloat(run.characterCount) * 4 <= rect.width - 8 else { continue }
                let label = context.resolve(Text(run.text).font(BlitzType.captionEmphasis)
                    .foregroundStyle(selected && !isSilence ? BlitzUI.primaryText : tint))
                if label.measure(in: CGSize(width: .infinity, height: rect.height)).width <= rect.width - 8 {
                    var clipped = context
                    clipped.clip(to: path)
                    clipped.draw(label, at: CGPoint(x: rect.minX + 6, y: rect.midY), anchor: .leading)
                }
            }
        }
        .frame(width: configuration.viewport.width, height: configuration.height)
        .offset(x: configuration.viewport.lowerBound)
        .frame(width: configuration.width, height: configuration.height, alignment: .leading)
        .background(BlitzUI.cardFill)
        .contentShape(.rect)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                guard isEnabled, configuration.pixelsPerSecond > 0 else { return }
                let range = configuration.layout.item(at: Double(location.x / configuration.pixelsPerSecond))?.source.range
                if range != hoveredRange { hoveredRange = range }
            case .ended:
                hoveredRange = nil
            }
        }
        .onDisappear { hoveredRange = nil }
        .gesture(SpatialTapGesture().onEnded { event in
            if let item = configuration.layout.item(at: Double(event.location.x / configuration.pixelsPerSecond)) {
                configuration.onSelect(.init(range: item.source.range, modifiers: NSEvent.modifierFlags))
            }
        })
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(runs.filter { $0.width >= 28 }) { run in
                    accessibleWord(run)
                }
            }
            .frame(width: configuration.width, height: configuration.height, alignment: .leading)
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transcript")
        .accessibilityValue("\(configuration.selections.count) items selected")
        .help("Click to select. Shift-click selects every item between two clicks. ⌘-click toggles an item. Zoom in to read words.")
    }

    private func isSelected(_ run: EditorTranscriptLayout.DisplayRun, in selectedRanges: [EditorTimeRange]) -> Bool {
        guard !selectedRanges.isEmpty else { return false }
        let start = run.items[0].source.range.start
        let end = run.items[run.items.count - 1].source.range.end
        var lower = 0
        var upper = selectedRanges.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if selectedRanges[middle].end <= start { lower = middle + 1 } else { upper = middle }
        }
        return lower < selectedRanges.count && selectedRanges[lower].start < end
    }

    private func accessibleWord(_ run: EditorTranscriptLayout.DisplayRun) -> some View {
        Button {
            configuration.onSelect(.init(
                range: .init(start: run.items[0].source.range.start,
                    end: run.items[run.items.count - 1].source.range.end),
                modifiers: NSEvent.modifierFlags
            ))
        } label: {
            Color.clear
        }
        .frame(width: run.width, height: configuration.height)
        .contentShape(.rect)
        .buttonStyle(BlitzPressButtonStyle())
        .offset(x: configuration.viewport.lowerBound + run.x)
        .fixedSize()
        .accessibilityLabel(run.text)
        .accessibilityValue("\(SilenceTime.label(run.items[0].start)) to \(SilenceTime.label(run.items[run.items.count - 1].end))")
        .accessibilityAction(named: "Extend selection") {
            configuration.onSelect(.init(
                range: .init(start: run.items[0].source.range.start,
                    end: run.items[run.items.count - 1].source.range.end),
                modifiers: .shift
            ))
        }
        .accessibilityAction(named: "Toggle selection") {
            configuration.onSelect(.init(
                range: .init(start: run.items[0].source.range.start,
                    end: run.items[run.items.count - 1].source.range.end),
                modifiers: .command
            ))
        }
    }
}
