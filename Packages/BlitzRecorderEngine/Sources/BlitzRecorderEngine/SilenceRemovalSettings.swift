import Foundation

public struct SilenceRemovalSettings: Codable, Equatable, Sendable {
    public var intensity: Double
    public var threshold: Double
    public var automaticThreshold: Bool
    public var minimumDuration: Double
    public var paddingBefore: Double
    public var paddingAfter: Double
    public var linkedPadding: Bool
    public var minimumAudio: Double
    public var customized: Bool

    public init(
        intensity: Double,
        threshold: Double,
        automaticThreshold: Bool,
        minimumDuration: Double,
        paddingBefore: Double,
        paddingAfter: Double,
        linkedPadding: Bool,
        minimumAudio: Double,
        customized: Bool
    ) {
        self.intensity = intensity
        self.threshold = threshold
        self.automaticThreshold = automaticThreshold
        self.minimumDuration = minimumDuration
        self.paddingBefore = paddingBefore
        self.paddingAfter = paddingAfter
        self.linkedPadding = linkedPadding
        self.minimumAudio = minimumAudio
        self.customized = customized
    }

    public static let standard = Self(
        intensity: 1,
        threshold: -42,
        automaticThreshold: true,
        minimumDuration: 0.5,
        paddingBefore: 0.3,
        paddingAfter: 0.3,
        linkedPadding: true,
        minimumAudio: defaultMinimumAudio(for: 1),
        customized: false
    )

    public static let thresholdRange: ClosedRange<Double> = -70 ... -5
    public static let minimumDurationRange: ClosedRange<Double> = 0.05 ... 3

    public static func defaultMinimumAudio(for intensity: Double) -> Double {
        switch intensity {
        case 1: 0.1
        case 2: 0.2
        case 3: 0.3
        default: 0
        }
    }

    public var sanitized: Self {
        var value = self
        value.intensity = intensity.isFinite ? min(3, max(0, intensity.rounded())) : 1
        value.threshold = threshold.isFinite
            ? min(Self.thresholdRange.upperBound, max(Self.thresholdRange.lowerBound, threshold)) : -42
        value.minimumDuration = minimumDuration.isFinite
            ? min(Self.minimumDurationRange.upperBound, max(Self.minimumDurationRange.lowerBound, minimumDuration)) : 0.5
        value.paddingBefore = paddingBefore.isFinite ? min(1, max(0, paddingBefore)) : 0.3
        value.paddingAfter = paddingAfter.isFinite ? min(1, max(0, paddingAfter)) : 0.3
        value.minimumAudio = minimumAudio.isFinite ? min(0.5, max(0, minimumAudio)) : 0
        return value
    }
}
