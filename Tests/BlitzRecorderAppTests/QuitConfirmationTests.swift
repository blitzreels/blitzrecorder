import AppKit
import XCTest
@testable import BlitzRecorderApp

@MainActor
final class QuitConfirmationTests: XCTestCase {
    func testIdleQuitHasNoPrompt() {
        XCTAssertNil(QuitConfirmation(.init(state: .idle)))
    }

    func testActiveAndPausedTakesDefaultToStayingOpen() throws {
        for state in [RecordingState.starting, .recording, .paused, .finishing] {
            let prompt = try XCTUnwrap(QuitConfirmation(.init(state: state)))
            let alert = prompt.makeAlert()
            alert.layout()
            XCTAssertEqual(alert.buttons.count, 2)
            XCTAssertTrue(alert.window.defaultButtonCell === alert.buttons[0].cell)
            XCTAssertEqual(alert.buttons[0].keyEquivalent, "\r")
            XCTAssertTrue(alert.buttons[1].keyEquivalent.isEmpty)
            XCTAssertEqual(alert.buttons[1].hasDestructiveAction, state.endsOnQuit)
            if state == .finishing {
                XCTAssertEqual(alert.buttons.map(\.title), ["Keep Saving", "Quit After Saving"])
                XCTAssertTrue(prompt.detail.contains("finish saving"))
            } else {
                XCTAssertEqual(alert.buttons.map(\.title), ["Keep Recording", "Stop and Quit"])
            }
        }
    }

    func testExportPromptClearsWhenExportEnds() throws {
        var context = QuitConfirmation.Context(state: .idle)
        context.work.insert(.export)
        let alert = try XCTUnwrap(QuitConfirmation(context)).makeAlert()
        alert.layout()
        XCTAssertEqual(alert.buttons.map(\.title), ["Keep Exporting", "Stop and Quit"])
        XCTAssertTrue(alert.window.defaultButtonCell === alert.buttons[0].cell)
        XCTAssertTrue(alert.buttons[1].hasDestructiveAction)
        XCTAssertTrue(alert.buttons[1].keyEquivalent.isEmpty)
        context.work.remove(.export)
        XCTAssertNil(QuitConfirmation(context))
    }

    func testConcurrentWorkHasOnePromptWithEachConsequenceOnce() throws {
        var context = QuitConfirmation.Context(state: .paused)
        context.work.formUnion([.live, .export, .sharing, .export])
        let prompt = try XCTUnwrap(QuitConfirmation(context))
        XCTAssertEqual(prompt.stayTitle, "Keep Recording")
        for activity in ["recording", "export", "Live output", "sharing"] {
            XCTAssertEqual(prompt.detail.components(separatedBy: activity).count, 2)
        }
    }

    func testWindowWorkIncludesBetweenFileGapsAndIgnoresPreviewAndOldResults() throws {
        let suite = "QuitConfirmation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        defer { vm.prepareForWindowClose() }
        func work() -> Set<QuitConfirmation.Work> {
            var context = QuitConfirmation.Context(state: .idle)
            context.include(vm)
            return context.work
        }
        vm.exports.lastExportSucceededURL = URL(fileURLWithPath: "/tmp/example.mov")
        XCTAssertTrue(vm.isLivePreviewEnabled)
        XCTAssertTrue(work().isEmpty)
        vm.session.countdownRemaining = 2
        XCTAssertEqual(work(), [.countdown])
        vm.session.countdownRemaining = nil
        vm.exports.isExportingVariants = true
        XCTAssertEqual(work(), [.export])
        vm.exports.isExportingVariants = false
        vm.libraryActions.folderExportStatus = "Exporting 2 of 3"
        XCTAssertEqual(work(), [.export])
        vm.libraryActions.folderExportStatus = nil
        vm.libraryActions.videoImportTask = Task {}
        XCTAssertEqual(work(), [.importing])
        vm.libraryActions.videoImportTask = nil
        vm.isLiveOutputOn = true
        XCTAssertEqual(work(), [.live])
        vm.isLiveOutputOn = false
        XCTAssertTrue(work().isEmpty)
    }
}
