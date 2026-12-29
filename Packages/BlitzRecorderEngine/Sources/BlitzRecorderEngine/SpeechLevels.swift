import Foundation

/// Loudness of a recording in equal steps, and what counts as a voice in it.
public struct SpeechLevels: Equatable, Sendable {
    public struct Setup: Sendable {
        public let start: Double
        public let step: Double
        public let decibels: [Double]

        public init(start: Double, step: Double, decibels: [Double]) {
            self.start = start
            self.step = step
            self.decibels = decibels
        }
    }

    public struct Span: Equatable, Sendable {
        public var start: Double
        public var end: Double

        public init(start: Double, end: Double) {
            self.start = start
            self.end = end
        }

        public var duration: Double { end - start }
    }

    /// How loud the person usually talks in this recording.
    public let voice: Double
    /// Stretches of sound with a voice in them, split wherever it goes quiet.
    public let bursts: [Span]
    private let start: Double
    private let step: Double
    private let decibels: [Double]

    /// Further below the voice than this, a sound is a breath, a click or the room.
    private static let voiceReach = 20.0
    private static let burstReach = 25.0
    /// Shorter gaps happen inside words.
    private static let gapInsideWord = 0.12
    /// Less voice than this is no word.
    private static let shortestVoice = 0.1
    private static let snapReach = 0.12

    public init?(_ setup: Setup) {
        let sorted = setup.decibels.filter(\.isFinite).sorted()
        guard setup.step > 0, setup.start.isFinite, !sorted.isEmpty else { return nil }
        let loudest = sorted[Int(Double(sorted.count - 1) * 0.97)]
        let talking = Array(sorted.drop { $0 < loudest - 35 })
        voice = talking[Int(Double(talking.count - 1) * 0.7)]
        start = setup.start
        step = setup.step
        decibels = setup.decibels
        bursts = Self.bursts(.init(setup: setup, voice: voice))
    }

    private struct BurstRequest {
        let setup: Setup
        let voice: Double
    }

    private struct Run {
        let first: Int
        var last: Int
        var loud: Int
    }

    private static func bursts(_ request: BurstRequest) -> [Span] {
        let setup = request.setup
        let gap = Int((gapInsideWord / setup.step).rounded())
        var runs: [Run] = []
        for (index, level) in setup.decibels.enumerated() where level > request.voice - burstReach {
            let loud = level > request.voice - voiceReach ? 1 : 0
            if let last = runs.last, index - last.last <= gap {
                runs[runs.count - 1].last = index
                runs[runs.count - 1].loud += loud
            } else {
                runs.append(.init(first: index, last: index, loud: loud))
            }
        }
        return runs.compactMap { run in
            guard Double(run.loud) * setup.step >= shortestVoice - 0.001 else { return nil }
            return .init(start: setup.start + Double(run.first) * setup.step,
                         end: setup.start + Double(run.last + 1) * setup.step)
        }
    }

    private func indices(_ span: Span) -> Range<Int> {
        guard span.start.isFinite, span.end.isFinite else { return 0..<0 }
        let last = Double(decibels.count)
        let lower = Int(min(last, max(0, ((span.start - start) / step).rounded())))
        let upper = Int(min(last, max(0, ((span.end - start) / step).rounded())))
        return lower..<max(lower, upper)
    }

    /// Seconds of voice in a stretch. A breath, a click or the clipped end of a word has almost none.
    public func voiceDuration(_ span: Span) -> Double {
        var loud = 0
        for index in indices(span) where decibels[index] > voice - Self.voiceReach { loud += 1 }
        return Double(loud) * step
    }

    public func hasVoice(_ span: Span) -> Bool {
        voiceDuration(span) >= Self.shortestVoice - 0.001
    }

    /// The quietest moment next to a time, so a cut between two words clips neither.
    public func quietest(near time: Double) -> Double {
        let around = indices(.init(start: time - Self.snapReach, end: time + Self.snapReach))
        let here = indices(.init(start: time, end: time + step)).lowerBound
        guard around.contains(here), let quietest = around.min(by: { decibels[$0] < decibels[$1] }),
              decibels[quietest] < decibels[here] - 6 else { return time }
        return start + (Double(quietest) + 0.5) * step
    }
}
