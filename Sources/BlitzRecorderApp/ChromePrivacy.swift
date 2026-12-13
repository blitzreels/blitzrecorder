import Foundation
import CoreGraphics

extension ScreenSourceBinding {
    var isChromeWindow: Bool {
        guard kind != .display else { return false }
        switch bundleIdentifier?.lowercased() {
        case "com.google.chrome", "com.google.chrome.beta", "com.google.chrome.dev", "com.google.chrome.canary":
            return true
        case nil: return applicationName == "Google Chrome"
        default: return false
        }
    }

    var chromeWindowSize: CGSize? {
        guard isChromeWindow else { return nil }
        let query: CGWindowListOption = windowID == nil ? [.optionOnScreenOnly, .excludeDesktopElements] : .optionIncludingWindow
        guard let windows = CGWindowListCopyWindowInfo(query, windowID ?? kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            if windowID == nil {
                guard let processID, window[kCGWindowOwnerPID as String] as? Int32 == processID,
                      window[kCGWindowLayer as String] as? Int == 0 else { continue }
            }
            guard let rect = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: rect), frame.width > 100, frame.height > 100 else { continue }
            return frame.size
        }
        return nil
    }
}

struct ChromePrivacy: Codable, Equatable, Sendable {
    struct Options: Codable, Equatable, Sendable {
        var enabled = false
        var bookmarks = false
        var extraHeight = 0.0

        var scale: CGFloat { max(0.25, 1 + extraHeight / 80) }
    }

    struct Sample: Codable, Equatable, Sendable {
        let time: Double
        let height: CGFloat
        let crop: CGRect
        var width: CGFloat?
    }

    enum Part: String, Codable, CaseIterable, Sendable {
        case tabs, address, bookmarks

        var layout: (leading: CGFloat, trailing: CGFloat, top: CGFloat, height: CGFloat) {
            switch self {
            case .tabs: (76, 0, 1, 37)
            case .address: (108, 38, 43, 35)
            case .bookmarks: (0, 0, 80, 32)
            }
        }
    }

    var options = Options()
    private(set) var samples: [Sample] = []
    private static let maskIDs = Dictionary(uniqueKeysWithValues: Part.allCases.map { ($0, UUID()) })

    mutating func record(_ sample: Sample) {
        if let last = samples.last {
            guard last.height != sample.height || last.width != sample.width || last.crop != sample.crop else { return }
            if last.time >= sample.time { samples.removeLast() }
        }
        samples.append(sample)
    }

    func masks(at time: Double) -> [PrivacyMask] {
        guard options.enabled else { return [] }
        let windowMargin = 0.15
        var lower = 0
        var upper = samples.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if samples[mid].time <= time - windowMargin { lower = mid + 1 } else { upper = mid }
        }
        var frames: [Part: CGRect] = [:]
        func include(_ sample: Sample) {
            let crop = sample.crop
            guard sample.height > 0, crop.width > 0, crop.height > 0 else { return }
            for part in Part.allCases where part != .bookmarks || options.bookmarks {
                let row = part.layout
                let left = sample.width.map { min(0.25, row.leading / max(1, $0)) } ?? 0
                let right = sample.width.map { min(0.1, row.trailing / max(1, $0)) } ?? 0
                let scale = options.scale / sample.height
                let frame = CGRect(x: (left - crop.minX) / crop.width,
                                   y: (row.top * scale - crop.minY) / crop.height,
                                   width: (1 - left - right) / crop.width,
                                   height: row.height * scale / crop.height).intersection(Self.fullFrame)
                if !frame.isEmpty { frames[part] = (frames[part] ?? .null).union(frame) }
            }
        }
        if samples.isEmpty { include(.init(time: 0, height: 1000, crop: Self.fullFrame)) }
        var index = max(0, lower - 1)
        while index < samples.count && samples[index].time <= time + windowMargin {
            include(samples[index])
            index += 1
        }
        return Part.allCases.compactMap { part in
            guard let frame = frames[part], let id = Self.maskIDs[part] else { return nil }
            return PrivacyMask(id: id, source: .screen, frame: frame, start: 0, end: .greatestFiniteMagnitude,
                               style: .blur, browserPart: part)
        }
    }

    static let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
}

extension TimelineEdits {
    func screenMasks(at time: Double) -> [PrivacyMask] {
        (chromePrivacy?.masks(at: time) ?? []) + privacyMasks
    }
}
