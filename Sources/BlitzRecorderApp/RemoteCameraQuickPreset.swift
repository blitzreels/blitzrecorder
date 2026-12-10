import BlitzRecorderCore
import Foundation

/// One-tap recording quality presets for the iPhone companion camera, mapped to the active lens's capabilities
/// and the Mac recording's frame rate.
enum RemoteCameraQualityPreset: String, CaseIterable, Hashable {
    case light
    case standard
    case log
    case proRes

    var title: String {
        switch self {
        case .light: return "Light"
        case .standard: return "Standard"
        case .log: return "Log"
        case .proRes: return "ProRes"
        }
    }

    var detail: String {
        switch self {
        case .light: return "1080p HEVC — smallest files, fastest transfer"
        case .standard: return "4K HEVC — crisp everyday quality"
        case .log: return "4K 10-bit HEVC Log — best for Color Looks"
        case .proRes: return "4K ProRes 422 — studio master (large files)"
        }
    }

    /// All presets supported by at least one lens on this iPhone, so the segmented bar keeps stable
    /// button positions when switching lenses (unsupported presets on the active lens are disabled).
    static func devicePresets(for capabilities: RemoteCameraCapabilities) -> [Self] {
        guard !capabilities.lensCapabilities.isEmpty else {
            return availablePresets(for: capabilities)
        }
        var union = Set<Self>()
        for lens in capabilities.supportedLenses {
            for preset in availablePresets(for: capabilities.capabilities(for: lens)) {
                union.insert(preset)
            }
        }
        return allCases.filter { union.contains($0) }
    }

    static func availablePresets(for capabilities: RemoteCameraCapabilities) -> [Self] {
        var result: [Self] = []
        let formats = capabilities.supportedFormats
        let has1080 = formats.contains { min($0.width, $0.height) <= 1080 }
        let has4K = formats.contains { min($0.width, $0.height) >= 2160 }
        if has1080 && has4K {
            result.append(.light)
        }
        result.append(.standard)
        let hasLog = formats.contains { $0.colorModes.contains(.appleLog) || $0.colorModes.contains(.appleLog2) }
        if hasLog {
            result.append(.log)
        }
        if capabilities.supportedCaptureProfiles.contains(where: { $0.id == .proRes422 && $0.isAvailable }) {
            result.append(.proRes)
        }
        return result
    }

    static func current(
        for settings: RemoteCameraSettings,
        capabilities: RemoteCameraCapabilities
    ) -> Self {
        if settings.captureProfileID == .proRes422 {
            return .proRes
        }
        if settings.colorMode != .standard {
            return .log
        }
        if let id = settings.formatID,
           let format = capabilities.supportedFormats.first(where: { $0.id == id }),
           min(format.width, format.height) <= 1080,
           capabilities.supportedFormats.contains(where: { min($0.width, $0.height) >= 2160 }) {
            return .light
        }
        return .standard
    }

    func resolvedTarget(
        capabilities: RemoteCameraCapabilities,
        preferredFrameRate: Int
    ) -> (formatID: String?, frameRate: Int, profileID: RemoteCameraCaptureProfileID, colorMode: RemoteCameraColorMode) {
        let formats = capabilities.supportedFormats
        let preferred4K = Self.preferred4KFormat(in: formats)
        let preferred1080 = Self.preferred1080Format(in: formats)

        switch self {
        case .light:
            let format = preferred1080
            let fps = bestFrameRate(in: format, preferred: preferredFrameRate, colorMode: .standard)
            return (format?.id, fps, .highEfficiency, .standard)
        case .standard:
            let format = preferred4K
            let fps = bestFrameRate(in: format, preferred: preferredFrameRate, colorMode: .standard)
            return (format?.id, fps, .highEfficiency, .standard)
        case .log:
            let logColor: RemoteCameraColorMode = formats.contains { $0.colorModes.contains(.appleLog2) }
                ? .appleLog2
                : .appleLog
            let logFormats = formats.filter { $0.colorModes.contains(logColor) }
            let format = Self.preferred4KFormat(in: logFormats) ?? preferred4K
            let fps = bestFrameRate(in: format, preferred: preferredFrameRate, colorMode: logColor)
            return (format?.id, fps, .highEfficiency, logColor)
        case .proRes:
            let proResProfile = capabilities.supportedCaptureProfiles.first { $0.id == .proRes422 }
            let proResIDs = Set(proResProfile?.supportedFormatIDs ?? [])
            let proResFormats = proResIDs.isEmpty ? formats : formats.filter { proResIDs.contains($0.id) }
            let format = Self.preferred4KFormat(in: proResFormats) ?? preferred4K
            let fps = bestFrameRate(in: format, preferred: preferredFrameRate, colorMode: .standard)
            return (format?.id, fps, .proRes422, .standard)
        }
    }

    /// Prefers standard 16:9 UHD 4K (`3840×2160`) over taller 4:3 open-gate formats (`4032×3024`),
    /// keeping the same sharpness while cutting file size and USB transfer time by ~30–45%.
    private static func preferred4KFormat(in formats: [RemoteCameraFormat]) -> RemoteCameraFormat? {
        formats.first {
            (min($0.width, $0.height) == 2160 && max($0.width, $0.height) == 3840)
        }
        ?? formats.first { min($0.width, $0.height) == 2160 }
        ?? formats.first { min($0.width, $0.height) >= 2160 }
        ?? formats.first
    }

    private static func preferred1080Format(in formats: [RemoteCameraFormat]) -> RemoteCameraFormat? {
        formats.first { min($0.width, $0.height) == 1080 && max($0.width, $0.height) == 1920 }
        ?? formats.first { min($0.width, $0.height) == 1080 }
        ?? formats.first { min($0.width, $0.height) <= 1080 }
        ?? formats.first
    }

    private func bestFrameRate(
        in format: RemoteCameraFormat?,
        preferred: Int,
        colorMode: RemoteCameraColorMode
    ) -> Int {
        guard let format else { return preferred }
        let rates = (colorMode != .standard ? format.colorModeFrameRates[colorMode] : nil) ?? format.frameRates
        if rates.contains(preferred) { return preferred }
        if rates.contains(30) { return 30 }
        return rates.first ?? preferred
    }
}

/// Estimates remaining recording time from the iPhone's reported free storage and active capture settings.
struct RemoteCameraStorageEstimate: Equatable {
    let freeBytes: Int64
    let estimatedMinutes: Int
    let isLow: Bool

    var freeSpaceLabel: String {
        ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
    }

    var remainingTimeLabel: String {
        if estimatedMinutes < 1 {
            return "< 1 min"
        }
        if estimatedMinutes < 60 {
            return "~\(estimatedMinutes) min"
        }
        let hours = estimatedMinutes / 60
        let mins = estimatedMinutes % 60
        return mins >= 10 ? "~\(hours)h \(mins)m" : "~\(hours)h"
    }

    var summary: String {
        "\(freeSpaceLabel) free (\(remainingTimeLabel))"
    }

    static func estimate(
        freeBytes: Int64?,
        settings: RemoteCameraSettings,
        capabilities: RemoteCameraCapabilities?
    ) -> Self? {
        guard let freeBytes, freeBytes >= 0 else { return nil }
        let bytesPerSecond = estimatedBytesPerSecond(settings: settings, capabilities: capabilities)
        // Reserve ~1 GB safety buffer so iOS never hits zero free space.
        let usableBytes = max(0, freeBytes - 1_000_000_000)
        let seconds = bytesPerSecond > 0 ? Double(usableBytes) / bytesPerSecond : 0
        let minutes = Int((seconds / 60.0).rounded(.down))
        let isLow = minutes < 15 || freeBytes < 2_000_000_000
        return Self(freeBytes: freeBytes, estimatedMinutes: minutes, isLow: isLow)
    }

    private static func estimatedBytesPerSecond(
        settings: RemoteCameraSettings,
        capabilities: RemoteCameraCapabilities?
    ) -> Double {
        let format = settings.formatID.flatMap { id in
            capabilities?.supportedFormats.first { $0.id == id }
        }
        let is4K = format.map { min($0.width, $0.height) >= 2160 } ?? true
        let fpsScale = max(0.8, Double(max(24, settings.frameRate)) / 30.0)

        if settings.captureProfileID == .proRes422 {
            // Apple ProRes 422 HQ/Standard on iPhone: ~70 MB/s at 4K 30, ~25 MB/s at 1080p 30.
            let base = is4K ? 70_000_000.0 : 25_000_000.0
            return base * fpsScale
        }
        if settings.colorMode != .standard {
            // 10-bit HEVC Apple Log: ~3.5 MB/s at 4K 30, ~1.5 MB/s at 1080p 30.
            let base = is4K ? 3_500_000.0 : 1_500_000.0
            return base * fpsScale
        }
        // Standard HEVC: ~2.2 MB/s at 4K 30, ~0.9 MB/s at 1080p 30.
        let base = is4K ? 2_200_000.0 : 900_000.0
        return base * fpsScale
    }
}

extension RemoteCameraLens {
    var compactLabel: String {
        switch self {
        case .ultraWide: return "0.5×"
        case .wide: return "1×"
        case .telephoto: return "3×"
        case .frontWide: return "Front"
        }
    }
}

/// Formats the iPhone's reported battery level for compact status bars.
struct RemoteCameraBatteryStatus: Equatable {
    let percent: Int
    let isLow: Bool

    var label: String { "\(percent)%" }

    var symbolName: String {
        switch percent {
        case 88...: return "battery.100"
        case 63..<88: return "battery.75"
        case 38..<63: return "battery.50"
        case 15..<38: return "battery.25"
        default: return "battery.0"
        }
    }

    init?(level: Double?) {
        guard let level, level.isFinite, level >= 0 else { return nil }
        let clamped = min(1, max(0, level))
        let rounded = Int((clamped * 100).rounded())
        self.percent = rounded
        self.isLow = rounded < 20
    }
}
