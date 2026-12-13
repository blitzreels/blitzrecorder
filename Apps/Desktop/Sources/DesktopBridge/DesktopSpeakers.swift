import BlitzRecorderEngine
import Foundation

struct DesktopSpeakers {
    static let model = "wespeaker-resnet34-lm-v1"

    struct Window: Codable {
        let start: Double
        let end: Double
        let embedding: [Float]
    }

    private struct Cluster {
        var sum = Array(repeating: Float.zero, count: 256)
        var center = Array(repeating: Float.zero, count: 256)
        var duration = 0.0

        mutating func add(_ sample: Window) {
            let time = sample.end - sample.start
            let length = sample.embedding.reduce(Float.zero) { $0 + $1 * $1 }.squareRoot()
            let weight = Float(time) / length
            for index in sum.indices { sum[index] += sample.embedding[index] * weight }
            duration += time
            let magnitude = sum.reduce(Float.zero) { $0 + $1 * $1 }.squareRoot()
            if magnitude > 0 { center = sum.map { $0 / magnitude } }
        }

        func score(_ vector: [Float]) -> Float {
            var value: Float = 0
            for index in center.indices { value += vector[index] * center[index] }
            return value
        }
    }

    let source: TranscriptWord.Source
    let duration: Double
    let windows: [Window]

    init(source: TranscriptWord.Source, duration: Double, path: String?) throws {
        self.source = source
        self.duration = duration
        guard let path else { windows = []; return }
        let url = URL(fileURLWithPath: path)
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 128 * 1024 * 1024 else {
            throw DesktopError.invalid("Speaker analysis is too large to open.")
        }
        let data = try JSONDecoder().decode([Window].self, from: Data(contentsOf: url, options: .mappedIfSafe))
        var previous: Double = -1
        for item in data {
            let length = item.embedding.reduce(Float.zero) { $0 + $1 * $1 }
            guard item.start.isFinite, item.start >= 0, item.start >= previous,
                  item.end.isFinite, item.end > item.start, item.end - item.start <= 4,
                  item.embedding.count == 256, (0.95...1.05).contains(length) else {
                throw DesktopError.invalid("Could not read the voice samples.")
            }
            previous = item.start
        }
        windows = data.filter { $0.start < duration }
    }

    func aligning(_ spoken: [TranscriptWord]) -> [TranscriptWord] {
        let turns = zip(windows, windows.dropFirst()).filter { $1.start - $0.end >= 0.45 }
        guard !turns.isEmpty else { return spoken }
        var active = 0
        var result = [TranscriptWord]()
        for word in spoken {
            var start = word.startTime
            var end = word.endTime
            while active < turns.count && turns[active].1.start + 0.02 < start { active += 1 }
            if active < turns.count {
                let (before, after) = turns[active]
                let beginsAfterPause = start >= before.end - 0.04 && start < after.start - 0.1
                    && end >= after.start - 0.04 && end < after.start + 0.65
                if beginsAfterPause {
                    start = after.start
                    end = max(end, start + 0.08)
                } else if start < before.end - 0.08, end > before.end + 0.18, end < after.start + 0.35 {
                    end = before.end
                }
            }
            if let prior = result.last, prior.endTime > start, prior.endTime <= end - 0.02 {
                start = prior.endTime
            }
            result.append(.init(text: word.text, startTime: start, endTime: end,
                                confidence: word.confidence, source: source))
        }
        return result
    }

    private func centers(_ maximum: Int) -> [Cluster] {
        let ordered = windows.sorted { ($0.end - $0.start) > ($1.end - $1.start) }
        var groups = [Cluster]()
        for sample in ordered {
            let scores = groups.map { $0.score(sample.embedding) }
            let best = scores.indices.max { scores[$0] < scores[$1] }
            if let best, groups.count >= 24 || scores[best] >= 0.50 {
                groups[best].add(sample)
            } else {
                var group = Cluster()
                group.add(sample)
                groups.append(group)
            }
        }
        while groups.count > 1 {
            var best = (left: 0, right: 1, score: -Float.infinity)
            for right in 1..<groups.count {
                for left in 0..<right {
                    let score = groups[left].score(groups[right].center)
                    if score > best.score { best = (left, right, score) }
                }
            }
            let threshold: Float = maximum == 2 ? 0.47 : 0.38
            guard groups.count > maximum || best.score >= threshold else { break }
            let removed = groups.remove(at: best.right)
            groups[best.left].add(Window(start: 0, end: removed.duration, embedding: removed.center))
        }
        let supported = groups.filter { $0.duration >= 1.25 }
        return supported.isEmpty || maximum == 2 ? groups : supported
    }

    func intervals(maximum: Int) -> [DiarizedInterval] {
        let prefix = source == .microphone ? "mic-" : "sys-"
        guard !windows.isEmpty else {
            return [.init(speakerID: prefix + "1", startTime: 0, endTime: duration, embedding: [])]
        }
        let groups = centers(maximum)
        var previous = 0
        var lastEnd: Double = -1
        return windows.map { sample in
            var winner = 0
            var best = -Float.infinity
            for index in groups.indices {
                let score = groups[index].score(sample.embedding)
                    + (sample.start - lastEnd < 0.24 && index == previous ? 0.065 : 0)
                if score > best { best = score; winner = index }
            }
            lastEnd = sample.end
            previous = winner
            return .init(speakerID: prefix + String(winner + 1), startTime: sample.start,
                         endTime: min(duration, sample.end), embedding: sample.embedding)
        }
    }
}
