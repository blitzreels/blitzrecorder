import CAngleSync
import Foundation

enum DesktopAngleSync {
    static let onsetRate = 100.0
    private static let minimumOverlapSeconds = 20.0
    private static let checkWindowSeconds = 60.0
    private static let checkSearchSeconds = 1.5
    private static let sidelobeGuardSeconds = 1.0

    struct Onsets: Equatable {
        let values: [Float]
        let speechLevel: Float

        var duration: Double { Double(values.count) / DesktopAngleSync.onsetRate }
    }

    struct Check: Equatable {
        let time: Double
        let offset: Double
    }

    struct Placement: Equatable {
        let offset: Double
        let drift: Double
        let confidence: Double
        let checks: [Check]

        static let driftLimit = 0.0003
        static let frameTolerance = 1.0 / 60.0

        var isConfident: Bool {
            confidence >= 0.8 && abs(drift) <= Self.driftLimit && fitError <= Self.frameTolerance
        }

        var fitError: Double {
            checks.map { abs($0.offset - (offset + drift * $0.time)) }.max() ?? 0
        }
    }

    struct PlaceRequest {
        let reference: Onsets
        let other: Onsets
    }

    static func onsets(loudness: [Float]) -> Onsets {
        let steps = loudness.count
        var values = [Float](repeating: 0, count: steps)
        var previous = log1p((loudness.first ?? 0) * 1_000)
        for step in 0..<steps {
            let level = log1p(loudness[step] * 1_000)
            values[step] = max(0, level - previous)
            previous = level
        }
        if steps > 0 {
            let ceiling = values.sorted()[min(steps - 1, Int(Double(steps) * 0.995))]
            values = values.map { min($0, ceiling) }
        }
        let mean = values.reduce(0, +) / Float(max(1, steps))
        values = values.map { $0 - mean }
        let loud = loudness.sorted().suffix(max(1, steps / 10))
        let speech = loud.reduce(0, +) / Float(max(1, loud.count))
        return Onsets(values: values, speechLevel: 20 * log10(max(speech, 1e-6)))
    }


    static func place(_ request: PlaceRequest) -> Placement? {
        let a = request.reference.values, b = request.other.values
        let minimumOverlap = Int(min(minimumOverlapSeconds * onsetRate, Double(min(a.count, b.count)) * 0.25))
        guard minimumOverlap >= 40, a.count <= 8_640_000, b.count <= 8_640_000 else { return nil }
        var votes = [Float](repeating: 0, count: a.count + b.count + 1)
        let matched = a.withUnsafeBufferPointer { reference in
            b.withUnsafeBufferPointer { other in
                votes.withUnsafeMutableBufferPointer { result in
                    br_angle_votes(BRAngleMatch(reference: reference.baseAddress, referenceCount: Int32(a.count),
                                               other: other.baseAddress, otherCount: Int32(b.count),
                                               votes: result.baseAddress, minimum: Int32(minimumOverlap)))
                }
            }
        }
        guard matched == 1 else { return nil }
        let lags = (-(b.count - minimumOverlap))...(a.count - minimumOverlap)
        let vote = { (lag: Int) -> Float in
            let index = lag + b.count
            return votes.indices.contains(index) ? votes[index] : 0
        }
        var best = (lag: 0, value: -Float.greatestFiniteMagnitude)
        for lag in lags where vote(lag) > best.value { best = (lag, vote(lag)) }
        guard best.value > 0 else { return nil }
        let guardLags = Int(sidelobeGuardSeconds * onsetRate)
        var rival: Float = 0
        for lag in lags where abs(lag - best.lag) > guardLags { rival = max(rival, vote(lag)) }
        let coarse = (Double(best.lag) + parabolicPeak(.init(
            before: vote(best.lag - 1), peak: best.value, after: vote(best.lag + 1)
        ))) / onsetRate
        let checks = checkOffsets(.init(reference: a, other: b, offset: coarse))
        let fit = line(through: checks)
        let ratio = Double(best.value / max(rival, 1e-6))
        guard best.value >= 6 else { return nil }
        return Placement(offset: fit?.offset ?? coarse, drift: fit?.drift ?? 0,
                         confidence: min(1, max(0, (ratio - 1) / 1.25)), checks: checks)
    }

    private struct ParabolaRequest {
        let before: Float
        let peak: Float
        let after: Float
    }

    private static func parabolicPeak(_ request: ParabolaRequest) -> Double {
        let curvature = request.before - 2 * request.peak + request.after
        guard curvature < 0 else { return 0 }
        return Double(max(-0.5, min(0.5, 0.5 * (request.before - request.after) / curvature)))
    }

    private struct CheckRequest {
        let reference: [Float]
        let other: [Float]
        let offset: Double
    }

    private static func checkOffsets(_ request: CheckRequest) -> [Check] {
        let a = request.reference, b = request.other
        let lag = Int((request.offset * onsetRate).rounded())
        let overlapStart = max(0, -lag), overlapEnd = min(b.count, a.count - lag)
        let overlap = overlapEnd - overlapStart
        guard overlap > 0 else { return [] }
        let window = min(Int(checkWindowSeconds * onsetRate), overlap / 3)
        let search = Int(checkSearchSeconds * onsetRate)
        guard window > search else { return [] }
        return [0.1, 0.5, 0.9].compactMap { position in
            let start = overlapStart + Int(Double(overlap - window) * position)
            var best = (lag: lag, value: -Float.greatestFiniteMagnitude)
            var values: [Int: Float] = [:]
            for candidate in (lag - search)...(lag + search) {
                let referenceStart = start + candidate
                guard referenceStart >= 0, referenceStart + window <= a.count else { continue }
                var dot: Float = 0
                a.withUnsafeBufferPointer { ap in
                    b.withUnsafeBufferPointer { bp in
                        dot = br_angle_dot(ap.baseAddress! + referenceStart, bp.baseAddress! + start, Int32(window))
                    }
                }
                values[candidate] = dot
                if dot > best.value { best = (candidate, dot) }
            }
            guard best.value > 0 else { return nil }
            let refined = Double(best.lag) + parabolicPeak(.init(
                before: values[best.lag - 1] ?? best.value, peak: best.value, after: values[best.lag + 1] ?? best.value
            ))
            return Check(time: (Double(start) + Double(window) / 2) / onsetRate, offset: refined / onsetRate)
        }
    }

    private static func line(through checks: [Check]) -> (offset: Double, drift: Double)? {
        guard checks.count >= 2 else { return checks.first.map { ($0.offset, 0) } }
        let meanTime = checks.map(\.time).reduce(0, +) / Double(checks.count)
        let meanOffset = checks.map(\.offset).reduce(0, +) / Double(checks.count)
        let spread = checks.map { ($0.time - meanTime) * ($0.time - meanTime) }.reduce(0, +)
        guard spread > 0 else { return (meanOffset, 0) }
        let drift = checks.map { ($0.time - meanTime) * ($0.offset - meanOffset) }.reduce(0, +) / spread
        return (meanOffset - drift * meanTime, drift)
    }
}
