import Foundation
import XCTest
@testable import DesktopBridge

final class CameraColorTests: XCTestCase {
    private let desktop = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private struct Samples: Decodable {
        let samples: [String: [[Int]]]
        let strengths: [String: Double]
    }

    func testTableMatchesMacColorRenderer() throws {
        let url = desktop.appendingPathComponent("Tests/camera-colors.json")
        let reference = try JSONDecoder().decode(Samples.self, from: Data(contentsOf: url))
        XCTAssertEqual(reference.strengths.count, 15)
        XCTAssertEqual(reference.samples.count, 21)
        for (name, samples) in reference.samples {
            var grade = try DesktopGrade([:])
            if let strength = reference.strengths[name] {
                #if os(macOS)
                let file = desktop.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Resources/ColorLooks/\(name).cube")
                var lut = try DesktopLUT.read(.init(name: name, text: String(contentsOf: file, encoding: .utf8), lookID: name))
                lut.strength = strength
                grade.lut = lut
                #else
                continue
                #endif
            } else if name == "adjusted" {
                grade = try DesktopGrade(["exposure": 0.5, "saturation": 0.35, "contrast": -0.25, "warmth": 0.35, "tint": -0.4])
            } else {
                grade = try DesktopGrade(["sourceLook": name])
            }
            let colors = try grade.colors(desktop.appendingPathComponent("Color"))
            XCTAssertEqual(colors.count, 33 * 33 * 33)
            let texture = DesktopColor.texture(colors)
            XCTAssertEqual(texture.count, 33 * 33 * 33 * 8)
            let volume = texture.withUnsafeBytes { Array($0.bindMemory(to: SIMD4<UInt16>.self)) }
            XCTAssertEqual(samples.count, 6)
            for sample in samples {
                let rgb = volume[sample[0]]
                for channel in 0..<3 {
                    let actual = Double(rgb[channel]) / 257
                    XCTAssertEqual(actual, Double(sample[channel + 1]), accuracy: 3, "\(name) at \(sample[0]) channel \(channel)")
                }
                XCTAssertEqual(rgb.w, .max)
            }
        }
    }

    func testInvalidLooksFailBeforeRendering() throws {
        for fields: Fields in [
            ["exposure": Double.nan], ["warmth": 2.0], ["contrast": -1.5], ["sourceLook": "unknown"],
            ["lut": ["strength": -0.1]], ["lut": ["strength": 1.0, "lookID": "../../photo"]]
        ] {
            XCTAssertThrowsError(try DesktopGrade(fields))
        }
        let malformed = ["", "LUT_1D_SIZE 2", "LUT_3D_SIZE 130", "LUT_3D_SIZE 2\n0 1 1",
                         "LUT_3D_SIZE 2\nLUT_3D_SIZE 3", "LUT_3D_SIZE 2\n" + String(repeating: "1 0 nan\n", count: 8),
                         "LUT_3D_SIZE 2\nDOMAIN_MAX 1 0 1\n" + String(repeating: "0 0 1\n", count: 8)]
        for text in malformed {
            XCTAssertThrowsError(try DesktopLUT.read(.init(name: "Invalid", text: text, lookID: nil)))
        }
        let lut = DesktopLUT(name: "Bad", dimension: 2, compressedRGB: Data([0, 0, 0]), lookID: nil, strength: 1)
        XCTAssertThrowsError(try lut.decoded())
    }

    func testGradeStaysOnPhysicalCamera() throws {
        let grades = try DesktopGrade.settings(["cameraGrades": [
            "Camera": ["exposure": 0.75], "camera-2": ["contrast": -0.25], "camera-3": ["saturation": 0.0],
            "screen": ["warmth": 1.0], "camera-0": ["exposure": 1.0]
        ] as [String: Fields]])
        XCTAssertEqual(Set(grades.keys), ["camera", "camera-2"])
        XCTAssertEqual(grades["camera"]?.exposure, 0.75)
        XCTAssertEqual(grades["camera-2"]?.contrast, -0.25)
    }

    #if os(macOS)
    func testImportedCubeSurvivesMacProjectCompression() throws {
        let text = """
        TITLE "Channel swap"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 2 2 2
        0 0 0
        0 0 2
        0 2 0
        0 2 2
        2 0 0
        2 0 2
        2 2 0
        2 2 2
        """
        let data = try DesktopGrade.importCube(["name": "Swap", "text": text])
        let grade = try DesktopGrade(data)
        let roundTrip = try DesktopGrade(XCTUnwrap(try DesktopBridge.object(grade) as? Fields))
        XCTAssertEqual(grade, roundTrip)
        let cube = try XCTUnwrap(grade.lut).decoded()
        XCTAssertEqual(cube.sample(SIMD3(0.5, 0.75, 0.25)), SIMD3(0.25, 0.75, 0.5))
    }
    #endif
}
