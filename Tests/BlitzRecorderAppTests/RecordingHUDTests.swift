import SwiftUI
import XCTest
@testable import BlitzRecorderApp

@MainActor
final class RecordingHUDTests: XCTestCase {
    func testFreeDropPositionSurvivesResizingAndNearEdgePlacement() {
        for screen in [CGRect(x: 0, y: 0, width: 1440, height: 900),
                       CGRect(x: -1920, y: 300, width: 1920, height: 1080)] {
            for offset in [CGPoint(x: 2, y: 4), CGPoint(x: 500, y: 400), CGPoint(x: 620, y: 850)] {
                let origin = CGPoint(x: screen.minX + offset.x, y: screen.minY + offset.y)
                let panel = CGRect(origin: origin, size: CGSize(width: 220, height: 40))
                let position = RecordingHUDAnchor.normalizedTopLeft(.init(panelFrame: panel, visibleFrame: screen))
                XCTAssertEqual(RecordingHUDAnchor.freeOrigin(.init(
                    topLeft: position, size: panel.size, visibleFrame: screen, margin: 0)), origin)
            }
            let position = RecordingHUDAnchor.normalizedTopLeft(.init(
                panelFrame: CGRect(x: screen.minX + 500, y: screen.minY + 400, width: 340, height: 300),
                visibleFrame: screen))
            XCTAssertEqual(RecordingHUDAnchor.freeOrigin(.init(
                topLeft: position, size: CGSize(width: 220, height: 40), visibleFrame: screen, margin: 0)),
                CGPoint(x: screen.minX + 500, y: screen.minY + 660))
        }
    }

    func testSettingsAspectNeverOverridesLiveFrames() {
        let stage = PreviewStageView()
        stage.applyLiveFrameAspectRatio(1.8156)
        stage.applySettingsAspectRatio(2.0833)
        XCTAssertEqual(stage.screenSourceAspectRatio, 1.8156, accuracy: 0.0001)
    }

    func testRendersEveryState() throws {
        let suiteName = "BlitzRecorder.RecordingHUDTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        vm.state = .recording
        vm.settings.enabledSources = [.screen, .microphone]
        vm.settings.screenSourceBinding = ScreenSourceBinding(kind: .window, displayID: nil, bundleIdentifier: "com.google.Chrome",
            applicationName: "Google Chrome", processID: 1, windowID: 1, windowTitle: "LinkedIn")
        for index in 0..<32 { vm.micLevels.append(Float(abs(sin(Double(index) / 2))) * 0.9) }
        let notion = ScreenSourceBinding(kind: .window, displayID: nil, bundleIdentifier: "com.openai.codex",
            applicationName: "ChatGPT", processID: nil, windowID: 2, windowTitle: "Plan")
        let states: [(String, RecordingControlsMode, ScreenSourceBinding?, RecordingHUDAnchor)] = [
            ("large", .large, nil, .topCenter), ("call", .large, nil, .topCenter), ("call-notes", .large, nil, .topCenter),
            ("discreet", .discreet, nil, .topCenter), ("call-discreet", .discreet, nil, .topCenter),
            ("prompt", .discreet, notion, .topCenter), ("hidden-prompt", .hidden, notion, .topCenter),
            ("bottom", .large, nil, .bottomRight), ("missing", .discreet, nil, .topCenter)
        ]
        let controls = RecordingControls(defaults: defaults)
        let shownKey = "liveNotes.shownInRecordingControls"
        let savedShown = UserDefaults.standard.object(forKey: shownKey)
        defer { UserDefaults.standard.set(savedShown, forKey: shownKey) }
        for (name, mode, suggestion, anchor) in states {
            let model = RecordingHUDModel()
            model.anchor = anchor
            controls.mode = mode
            let isCall = name.hasPrefix("call")
            vm.transcriptionController.isLiveNotesEnabled = isCall
            vm.settings.includesRecorderUI = isCall
            vm.session.elapsedSeconds = isCall ? 3_723 : 74
            vm.screenSource.suggestedScreenSource = suggestion
            vm.screenSource.unavailableScreenSource = name == "missing" ? vm.settings.screenSourceBinding : nil
            let liveNotes = LiveCallSession.preview()
            liveNotes.isShownInRecordingControls = name == "call-notes"
            let view = RecordingHUDView(vm: vm, model: model, controls: controls, liveNotes: liveNotes,
                                        actions: .init(resize: { _ in }, dragChanged: {}, dragEnded: {}))
                .padding(24)
                .background(Color(red: 0.86, green: 0.88, blue: 0.92))
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: .darkAqua)
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            if mode == .large || suggestion != nil || name == "missing" {
                XCTAssertEqual(host.fittingSize.width, 424, "HUD width changed in the \(name) state")
            }
            guard let directory = ProcessInfo.processInfo.environment["BLITZRECORDER_SILENCE_UI_PROOF"] else { continue }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("hud-\(name).png"))
        }
        UserDefaults.standard.removeObject(forKey: "recordingHUD.anchor")
    }
}
