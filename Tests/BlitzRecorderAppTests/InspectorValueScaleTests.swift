import XCTest
@testable import BlitzRecorderApp

final class InspectorValueScaleTests: XCTestCase {
    func testTypedValuesUseDisplayUnitsAndSnapToTheSlider() throws {
        let spacing = InspectorValueScale.percent
        XCTAssertEqual(try XCTUnwrap(spacing.resolve(.init(text: " 6,5 ", range: 0...0.12, step: 0.005))), 0.065, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(spacing.resolve(.init(text: "6.31", range: 0...0.12, step: 0.005))), 0.065, accuracy: 1e-8)
        XCTAssertEqual(InspectorValueScale.cropZoom.resolve(.init(text: "200", range: 0...0.75, step: 0.001)), 0.5)
        XCTAssertEqual(InspectorValueScale.toolbarSize.resolve(.init(text: "75", range: -48...96, step: 2)), -20)
        XCTAssertEqual(InspectorValueScale.number.resolve(.init(text: "−24", range: -60...0, step: 1)), -24)
    }

    func testInvalidInputCannotOverwriteAnEdit() {
        for text in ["", "NaN", "inf", "2..2", "1,3.2", "-1", "12.5"] {
            XCTAssertNil(InspectorValueScale.percent.resolve(.init(text: text, range: 0...0.12, step: 0.005)))
        }
        XCTAssertNil(InspectorValueScale.cropZoom.resolve(.init(text: "0", range: 0...0.75, step: 0.001)))
        XCTAssertNil(InspectorValueScale.readOnly.resolve(.init(text: "2", range: 0...100, step: 1)))
    }
}
