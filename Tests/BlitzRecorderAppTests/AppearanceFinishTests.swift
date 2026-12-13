import XCTest
@testable import BlitzRecorderApp

final class AppearanceFinishTests: XCTestCase {
    func testSilverPresetPersistsWithoutChangingMode() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let theme = BlitzThemeStore(defaults: defaults)
        theme.mode = .system
        theme.tint = .warm
        theme.useSatinSilver()

        let restored = BlitzThemeStore(defaults: defaults)
        XCTAssertTrue(restored.usesSatinSilver)
        XCTAssertEqual(restored.mode, .system)
        XCTAssertEqual(restored.accent, .graphite)
        XCTAssertEqual(restored.tint, .neutral)
        XCTAssertEqual(restored.finish, .satin)

        restored.finish = .matte
        XCTAssertFalse(restored.usesSatinSilver)
        XCTAssertEqual(BlitzThemeStore(defaults: defaults).finish, .matte)
        XCTAssertEqual(restored.accent, .graphite)
    }

    func testExistingAccentsKeepTheirFinishUntilChanged() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("violet", forKey: "appearance.accentTheme")
        let theme = BlitzThemeStore(defaults: defaults)
        XCTAssertEqual(theme.accent, .violet)
        XCTAssertEqual(theme.finish, .glow)
        defaults.set("unknown", forKey: "appearance.finish")
        XCTAssertEqual(BlitzThemeStore(defaults: defaults).finish, .glow)
    }
}
