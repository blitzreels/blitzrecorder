#if DEBUG
import AppKit
import CoreGraphics
import Foundation

/// Debug-build check of "Fit window to this layout": picks a window of an app as the screen source, applies an
/// arrangement, runs the fit and reports where the window landed against the slot the scene gives it.
@MainActor
extension MCPDebugCameraService {
    struct WindowFitRequest {
        let appName: String
        let arrangement: String
        let screenHeight: CGFloat?
        let manualFit: Bool
        let delaySeconds: Double
        /// Resize the window to this size and skip the fit; nil fits it to the scene.
        let windowSize: CGSize?
    }

    struct WindowFitReport: Codable {
        let binding: String
        let arrangement: String
        let selectedScenePreset: String?
        let screenFrame: [Double]
        let cameraFrame: [Double]
        let visibleSources: [String]
        let slot: [Double]
        let expectedWindowFrame: [Double]
        let windowBefore: [Double]?
        let windowAfter: [Double]?
        let slotAspect: Double
        let windowAspect: Double?
        let fitsSlot: Bool
        let messages: [String]
    }

    func windowFit(_ request: WindowFitRequest) async throws -> WindowFitReport {
        if request.delaySeconds > 0, let size = request.windowSize {
            let later = WindowFitRequest(
                appName: request.appName, arrangement: "keep", screenHeight: nil,
                manualFit: false, delaySeconds: 0, windowSize: size
            )
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(request.delaySeconds))
                _ = try? await self?.windowFit(later)
            }
            return try await windowFit(.init(
                appName: request.appName, arrangement: "keep", screenHeight: nil,
                manualFit: false, delaySeconds: 0, windowSize: nil
            ))
        }
        guard let coordinator else { throw Failure.unavailable }
        let current = coordinator.settings.screenSourceBinding
        let binding: ScreenSourceBinding
        if request.appName.isEmpty, let current {
            binding = current
        } else {
            guard let window = Self.firstWindow(appNameContains: request.appName) else {
                throw Failure.timedOut("finding an on-screen window of \(request.appName)")
            }
            binding = ScreenSourceBinding(
                kind: .window, displayID: nil, bundleIdentifier: window.bundleIdentifier,
                applicationName: window.appName, processID: window.processID,
                windowID: window.windowID, windowTitle: window.title
            )
        }
        let before = binding.windowID.flatMap(Self.windowBounds)
        let messageStart = messageLog.last
        coordinator.resetWindowFitLoopGuard()
        if current != binding {
            coordinator.setScreenSource(binding, autoFitWindowZoom: 1)
            try await Task.sleep(for: .seconds(2))
        }
        if let size = request.windowSize, let pid = binding.processID {
            let screen = try ShortsWindowArranger.targetScreen(displayID: binding.displayID)
            let window = try ShortsWindowArranger.primaryAccessibilityWindow(ownerPID: pid_t(pid), on: screen)
            let origin = ShortsWindowArranger.frame(of: window)?.origin ?? .zero
            _ = try ShortsWindowArranger.set(window: window, frame: CGRect(origin: origin, size: size))
            try await Task.sleep(for: .seconds(1))
        } else {
            try applyArrangement(.init(name: request.arrangement, screenHeight: request.screenHeight))
            try await Task.sleep(for: .seconds(2))
        }
        if request.manualFit {
            guard let viewModel else { throw Failure.unavailable }
            viewModel.syncSettings()
            viewModel.fitCurrentScreenWindowToSlot()
            try await Task.sleep(for: .seconds(2))
        }
        let settings = coordinator.settings
        let slot = SceneSlotGeometry.targetWindowSlot(in: settings.sceneLayout, enabledSources: settings.visibleSources)
        let visibleFrame = Self.visibleFrame(containing: before) ?? NSScreen.main?.visibleFrame ?? .zero
        let expected = SceneSlotGeometry.physicalFrame(
            for: slot, in: visibleFrame, captureLayout: settings.layout, zoom: settings.screenWindowZoom
        )
        let after = binding.windowID.flatMap(Self.windowBounds)
        let slotAspect = slot.width * settings.layout.aspectRatio / max(slot.height, 0.0001)
        let windowAspect = after.map { $0.width / max($0.height, 1) }
        return WindowFitReport(
            binding: binding.displayName,
            arrangement: request.arrangement,
            selectedScenePreset: settings.selectedScenePreset?.rawValue,
            screenFrame: Self.numbers(settings.sceneLayout.screenFrame),
            cameraFrame: Self.numbers(settings.sceneLayout.cameraFrame),
            visibleSources: settings.visibleSources.map(\.rawValue).sorted(),
            slot: Self.numbers(slot),
            expectedWindowFrame: Self.numbers(expected),
            windowBefore: before.map(Self.numbers),
            windowAfter: after.map(Self.numbers),
            slotAspect: Double(slotAspect),
            windowAspect: windowAspect.map(Double.init),
            fitsSlot: after.map { window in
                abs(window.width - expected.width) / max(expected.width, 1) < 0.03
                    && abs(window.height - expected.height) / max(expected.height, 1) < 0.03
            } ?? false,
            messages: Array(messageLog.drop { messageStart != nil && $0 != messageStart }.dropFirst(messageStart == nil ? 0 : 1))
        )
    }

    private struct ArrangementChoice {
        let name: String
        let screenHeight: CGFloat?
    }

    private func applyArrangement(_ choice: ArrangementChoice) throws {
        guard let coordinator else { throw Failure.unavailable }
        if let viewModel, let arrangement = [
            "stacked": SceneCameraArrangement.split, "floating": .floating, "popout": .popOut,
        ][choice.name] {
            viewModel.syncSettings()
            viewModel.setCameraArrangement(arrangement)
            return
        }
        switch choice.name {
        case "stacked":
            coordinator.setScreenSplit(.init(
                screenHeight: choice.screenHeight ?? coordinator.settings.sceneLayout.screenSplitHeight
                    ?? SceneLayout.defaultScreenSplitHeight,
                cameraOnTop: false, popoutHeadroom: nil
            ))
        case "floating":
            coordinator.setCameraInset(
                alignment: .bottomRight, shape: .landscape,
                size: SceneLayout.defaultCameraInsetSize(for: coordinator.settings.layout)
            )
        case "popout":
            coordinator.setScreenSplit(.init(
                screenHeight: choice.screenHeight ?? SceneLayout.defaultScreenSplitHeight,
                cameraOnTop: false, popoutHeadroom: coordinator.settings.sceneLayout.cameraPopoutHeadroom
            ))
        case "keep":
            return
        default:
            throw Failure.timedOut("arrangement must be stacked, floating, popout or keep")
        }
    }

    private struct FoundWindow {
        let windowID: UInt32
        let processID: Int32
        let appName: String
        let bundleIdentifier: String?
        let title: String?
    }

    private static func firstWindow(appNameContains name: String) -> FoundWindow? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for info in list {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  owner.localizedCaseInsensitiveContains(name),
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = info[kCGWindowNumber as String] as? UInt32,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32 else { continue }
            let bounds = (info[kCGWindowBounds as String] as? [String: Any])
                .flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? .zero
            guard bounds.width > 200, bounds.height > 150 else { continue }
            return FoundWindow(
                windowID: id, processID: pid, appName: owner,
                bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                title: info[kCGWindowName as String] as? String
            )
        }
        return nil
    }

    private static func windowBounds(_ id: UInt32) -> CGRect? {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]] ?? []
        return list.first
            .flatMap { $0[kCGWindowBounds as String] as? [String: Any] }
            .flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
    }

    private static func visibleFrame(containing bounds: CGRect?) -> CGRect? {
        guard let bounds, let primary = NSScreen.screens.first else { return nil }
        let point = CGPoint(x: bounds.midX, y: primary.frame.maxY - bounds.midY)
        return NSScreen.screens.first { $0.frame.contains(point) }?.visibleFrame
    }

    private static func numbers(_ rect: CGRect) -> [Double] {
        [rect.minX, rect.minY, rect.width, rect.height].map { (Double($0) * 1000).rounded() / 1000 }
    }
}
#endif
