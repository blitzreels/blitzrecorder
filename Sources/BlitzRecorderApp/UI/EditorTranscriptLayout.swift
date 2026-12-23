import SwiftUI

struct EditorTranscriptLayout: Equatable {
    struct Request {
        let items: [EditorTranscriptItem]
        let projection: EditorTimelineProjection
    }

    struct Item: Equatable {
        let source: EditorTranscriptItem
        let start: Double
        let end: Double
    }

    struct Run: Identifiable, Equatable {
        let item: Item
        let x: CGFloat
        let width: CGFloat
        var id: Int { item.source.id }
    }

    struct Viewport {
        let viewport: EditorTimelineViewport
        let pixelsPerSecond: CGFloat
    }

    let items: [Item]

    init(_ request: Request) {
        items = request.items.compactMap { item in
            let start = request.projection.displayTime(item.range.start)
            let end = request.projection.displayTime(item.range.end)
            return ((end - start) * 600).rounded() >= 1 ? Item(source: item, start: start, end: end) : nil
        }
    }

    func item(at time: Double) -> Item? {
        guard time.isFinite else { return nil }
        var lower = 0
        var upper = items.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if items[middle].start <= time { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0, items[lower - 1].end > time else { return nil }
        return items[lower - 1]
    }

    func runs(_ request: Viewport) -> [Run] {
        guard request.pixelsPerSecond.isFinite, request.pixelsPerSecond > 0,
            request.viewport.width > 0 else { return [] }
        var runs: [Run] = []
        var previousID: Int?
        for pixel in 0..<Int(ceil(request.viewport.width)) {
            let x = request.viewport.lowerBound + CGFloat(pixel) + 0.5
            guard let item = item(at: Double(x / request.pixelsPerSecond)) else {
                previousID = nil
                continue
            }
            guard item.source.id != previousID else { continue }
            previousID = item.source.id
            let start = max(request.viewport.lowerBound, CGFloat(item.start) * request.pixelsPerSecond)
            let end = min(request.viewport.upperBound, CGFloat(item.end) * request.pixelsPerSecond)
            runs.append(.init(item: item, x: start - request.viewport.lowerBound, width: max(1, end - start)))
        }
        return runs
    }

    struct DisplayRun: Identifiable, Equatable {
        let items: [Item]
        let x: CGFloat
        let width: CGFloat
        let characterCount: Int
        var id: Int { items[0].source.id }
        var kind: EditorTranscriptItem.Kind { items[0].source.kind }
        var text: String {
            if kind == .nonDialogue { return items[0].source.text }
            return items.map(\.source.text).joined(separator: " ")
        }
    }

    func coalescedRuns(_ request: Viewport, readableWidth: CGFloat = 24) -> [DisplayRun] {
        let raw = runs(request)
        guard let first = raw.first else { return [] }
        var result: [DisplayRun] = []
        var items = [first.item]
        var x = first.x
        var width = first.width
        var characterCount = first.item.source.text.count
        var kind = first.item.source.kind
        for run in raw.dropFirst() {
            let gap = run.x - (x + width)
            let unreadablySmall = width < readableWidth || run.width < readableWidth
            if run.item.source.kind == kind, unreadablySmall, gap <= 6 {
                items.append(run.item)
                width = run.x + run.width - x
                if kind != .nonDialogue { characterCount += 1 + run.item.source.text.count }
            } else {
                result.append(DisplayRun(items: items, x: x, width: width, characterCount: characterCount))
                items = [run.item]
                x = run.x
                width = run.width
                characterCount = run.item.source.text.count
                kind = run.item.source.kind
            }
        }
        result.append(DisplayRun(items: items, x: x, width: width, characterCount: characterCount))
        return result
    }
}

struct EditorTimelineRangeClick {
    let range: EditorTimeRange
    let modifiers: NSEvent.ModifierFlags
}
