import AVFoundation
import CoreImage
import XCTest
@testable import BlitzRecorderApp

final class ChromePrivacyTests: XCTestCase {
    func testChromeSelectionAndOptInPreference() throws {
        let suite = "ChromePrivacy." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = RecordingSettingsStore.load(defaults: defaults)
        XCTAssertFalse(settings.chromePrivacy.enabled)
        var binding = ScreenSourceBinding.display(id: "1")
        binding.bundleIdentifier = "com.google.Chrome"
        XCTAssertFalse(binding.isChromeWindow)
        binding.kind = .window
        XCTAssertTrue(binding.isChromeWindow)
        binding.kind = .application
        XCTAssertTrue(binding.isChromeWindow)
        binding.bundleIdentifier = "com.google.Chrome.helper"
        XCTAssertFalse(binding.isChromeWindow)
        settings.chromePrivacy = .init(enabled: true, bookmarks: true, extraHeight: 24)
        RecordingSettingsStore.save(settings, defaults: defaults)
        XCTAssertEqual(RecordingSettingsStore.load(defaults: defaults).chromePrivacy, settings.chromePrivacy)
    }

    func testChromeMaskFollowsResizingCroppingAndSourceSwitches() throws {
        var track = ChromePrivacy()
        track.record(.init(time: 0, height: 1000, crop: ChromePrivacy.fullFrame))
        track.record(.init(time: 1, height: 1000, crop: ChromePrivacy.fullFrame))
        track.record(.init(time: 2, height: 500, crop: ChromePrivacy.fullFrame))
        track.record(.init(time: 3, height: 1000, crop: .init(x: 0, y: 0.05, width: 1, height: 0.5)))
        track.record(.init(time: 4, height: 1000, crop: .init(x: 0, y: 0.20, width: 1, height: 0.8)))
        track.record(.init(time: 5, height: 0, crop: ChromePrivacy.fullFrame))
        XCTAssertEqual(track.samples.count, 5)
        XCTAssertTrue(track.masks(at: 1).isEmpty)
        track.options.enabled = true
        XCTAssertEqual(try XCTUnwrap(track.masks(at: 1).last).frame.maxY, 0.078, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(track.masks(at: 2).last).frame.maxY, 0.156, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(track.masks(at: 3.2).last).frame.height, 0.056, accuracy: 0.001)
        XCTAssertTrue(track.masks(at: 4.2).isEmpty)
        XCTAssertEqual(try XCTUnwrap(track.masks(at: 1.94).last).frame.maxY, 0.156, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(track.masks(at: 3.1).last).frame.maxY, 0.156, accuracy: 0.001)
        XCTAssertTrue(track.masks(at: 6).isEmpty)
        track.options.bookmarks = true
        XCTAssertEqual(try XCTUnwrap(track.masks(at: 2.5).last).frame.maxY, 0.224, accuracy: 0.001)
        XCTAssertEqual(track.masks(at: 1).last?.id, track.masks(at: 3).last?.id)
    }

    func testToolbarLeavesNavigationAndPageClear() throws {
        var track = ChromePrivacy(options: .init(enabled: true))
        track.record(.init(time: 0, height: 1000, crop: ChromePrivacy.fullFrame, width: 1200))
        let rows = track.masks(at: 0)
        XCTAssertEqual(rows.map(\.browserPart), [.tabs, .address])
        XCTAssertEqual(try XCTUnwrap(rows.first).frame.minX, 76 / 1200, accuracy: 0.001)
        let address = try XCTUnwrap(rows.last).frame
        XCTAssertFalse(address.contains(CGPoint(x: 0.06, y: 0.06)))
        XCTAssertTrue(address.contains(CGPoint(x: 0.14, y: 0.06)))
        XCTAssertFalse(address.contains(CGPoint(x: 0.99, y: 0.06)))
        XCTAssertFalse(address.contains(CGPoint(x: 0.5, y: 0.085)))
        let crop = CGRect(x: 0.15, y: 0.05, width: 0.5, height: 0.5)
        track.record(.init(time: 1, height: 1000, crop: crop, width: 1200))
        let cropped = track.masks(at: 1.5)
        XCTAssertEqual(cropped.map(\.browserPart), [.address])
        XCTAssertEqual(cropped.first?.frame.origin, .zero)
        XCTAssertEqual(cropped.first?.frame.width, 1)
    }

    func testFrostObscuresTextStrokesWithoutBleedingOntoThePage() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 1000)
        let page = CIImage(color: .white).cropped(to: bounds)
        let toolbar = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 920, width: 1200, height: 80))
        let stroke = CIImage(color: .white).cropped(to: CGRect(x: 200, y: 920, width: 2, height: 80))
        let input = stroke.composited(over: toolbar.composited(over: page))
        var track = ChromePrivacy(options: .init(enabled: true))
        track.record(.init(time: 0, height: bounds.height, crop: ChromePrivacy.fullFrame, width: bounds.width))
        let output = PrivacyMaskRenderer.render(.init(image: input, masks: track.masks(at: 0), source: .screen,
                                                     time: 0, bake: { $0 }))
        let context = CIContext()
        func brightness(_ point: CGPoint) -> UInt8 {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(output, toBitmap: &bytes, rowBytes: 4,
                           bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            return bytes[0]
        }
        XCTAssertLessThan(brightness(CGPoint(x: 200, y: 980)), 128)
        XCTAssertLessThan(brightness(CGPoint(x: 200, y: 940)), 128)
        XCTAssertEqual(brightness(CGPoint(x: 20, y: 940)), 0)
        XCTAssertEqual(brightness(CGPoint(x: 200, y: 919)), 255)
        XCTAssertLessThan(brightness(CGPoint(x: 300, y: 925)), 50)
    }

    @MainActor
    func testFinalizedTrackSurvivesReopeningAndUndoWithoutChangingOriginalMedia() async throws {
        let fixture = try SyntheticRecording()
        try await fixture.writeVideo(.init(url: fixture.take.screenURL, frames: 40))
        let original = try Data(contentsOf: fixture.take.screenURL)
        var take = fixture.take
        var track = ChromePrivacy(options: .init(enabled: true))
        track.record(.init(time: 0, height: 900, crop: ChromePrivacy.fullFrame))
        track.record(.init(time: 0.8, height: 0, crop: ChromePrivacy.fullFrame))
        take.chromePrivacy = track
        _ = await TakeFinalizer().finalize(take: take, settings: fixture.settings,
            captureSummary: .init(completions: [.screen: .wrote(take.screenURL)],
                                  timelineTrimOffset: CMTime(seconds: 0.25, preferredTimescale: 600)),
            sceneEvents: [.init(time: 0, scene: .init(settings: fixture.settings))])
        let store = TakeFileStore()
        let project = try store.loadRecordingProject(at: take.projectURL)
        XCTAssertEqual(project.edits.chromePrivacy, track)
        XCTAssertEqual(project.edits.screenMasks(at: 0.5).first?.style, .blur)
        XCTAssertTrue(project.edits.privacyMasks.isEmpty)
        XCTAssertFalse(BlitzReelsProjectPackageBuilder.canSendOriginalLayers(project, settings: fixture.settings))
        let suite = "ChromePrivacy." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = RecorderViewModel(coordinator: RecorderCoordinator(
            accessController: AccessController(defaults: defaults), defaults: defaults), previewStage: PreviewStageView())
        defer { vm.prepareForWindowClose() }
        vm.settings = fixture.settings
        vm.openProject(try XCTUnwrap(store.loadProjectHistory(settings: fixture.settings).entries.first))
        var edits = project.edits
        edits.chromePrivacy?.options.enabled = false
        XCTAssertTrue(vm.applyTimelineEdits(.init(edits: edits, actionName: "Change Chrome Privacy")))
        XCTAssertTrue(try store.loadRecordingProject(at: take.projectURL).edits.screenMasks(at: 0.5).isEmpty)
        vm.undoEditor()
        XCTAssertEqual(vm.lastExportedProject?.edits.chromePrivacy, track)
        vm.redoEditor()
        XCTAssertEqual(vm.lastExportedProject?.edits.chromePrivacy, edits.chromePrivacy)
        XCTAssertEqual(try Data(contentsOf: fixture.take.screenURL), original)
    }

    func testAllInspectorSectionsStayReachableAndExportIsSeparate() {
        let tools = EditorInspectorTab.tools
        XCTAssertEqual(tools.map(\.toolName), ["Layout", "Motion", "Text", "Cleanup", "Audio", "Privacy"])
        XCTAssertEqual(Set(tools.flatMap(\.sections) + [.cameras]), Set(EditorInspectorTab.allCases))
        for tab in EditorInspectorTab.allCases {
            XCTAssertTrue(tab.tool.sections.contains(tab))
        }
        XCTAssertEqual(EditorExportDestination.allCases, [.file, .link, .blitzReels])
    }
}
