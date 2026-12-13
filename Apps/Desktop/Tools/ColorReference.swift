import CoreImage
import Foundation

@main
enum ColorReference {
    private static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    private static let desktop = root.appendingPathComponent("Apps/Desktop")
    private static let resources = root.appendingPathComponent("Resources/ColorLooks")
    private static let output = desktop.appendingPathComponent("Color")
    private static let looks = desktop.appendingPathComponent("ui/looks")
    private static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private static let rec = VideoColorSpace.rec709
    private static let context = CIContext(options: [.workingColorSpace: linear, .cacheIntermediates: false])

    private struct Samples {
        let pixels: [SIMD4<Float>]
        let space: CGColorSpace?

        var image: CIImage {
            CIImage(bitmapData: pixels.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: pixels.count * 16,
                    size: CGSize(width: pixels.count, height: 1), format: .RGBAf, colorSpace: space)
        }
    }

    private struct Pass {
        let image: CIImage
        let space: CGColorSpace
        let width: Int
        let height: Int
    }

    private static func render(_ request: Pass) -> [SIMD4<Float>] {
        var values = [SIMD4<Float>](repeating: .zero, count: request.width * request.height)
        values.withUnsafeMutableBytes { pixels in
            context.render(request.image, toBitmap: pixels.baseAddress!, rowBytes: request.width * 16,
                           bounds: CGRect(x: 0, y: 0, width: request.width, height: request.height),
                           format: .RGBAf, colorSpace: request.space)
        }
        return values
    }

    private static func saveCalibration() throws {
        var data = [Float]()
        let ramp: [SIMD4<Float>] = (0...4096).map { let x = Float($0) / 4096; return SIMD4(x, x, x, 1) }
        for (input, result) in [(rec, linear), (linear, rec)] {
            let source = Samples(pixels: ramp, space: input).image
            let values = render(.init(image: source, space: result, width: ramp.count, height: 1))
            precondition(values.last!.x > 0.99 && values.first!.x < 0.001)
            data.append(contentsOf: values.map(\.x))
        }
        let bases: [SIMD4<Float>] = [SIMD4(1,0,0,1),SIMD4(0,1,0,1),SIMD4(0,0,1,1)]
        let source = Samples(pixels: bases, space: linear).image
        for tint in -20...20 {
            for warmth in -20...20 {
                var grade = CameraColorGrade.neutral
                grade.warmth = Double(warmth) / 20
                grade.tint = Double(tint) / 20
                let pixels = render(.init(image: grade.applied(to: source), space: linear, width: 3, height: 1))
                for pixel in pixels { data.append(contentsOf: [pixel.x, pixel.y, pixel.z]) }
            }
        }
        try data.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: output.appendingPathComponent("calibration.bin"))
    }

    private static func saveProfiles() throws {
        var pixels: [SIMD4<Float>] = []
        for b in 0...32 {
            for g in 0...32 {
                for r in 0...32 { pixels.append(SIMD4(Float(r)/32, Float(g)/32, Float(b)/32, 1)) }
            }
        }
        let width = 33 * 33
        let source = CIImage(bitmapData: pixels.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: width * 16,
                             size: CGSize(width: width, height: 33), format: .RGBAf, colorSpace: nil)
        for profile in CameraSourceLook.allCases where profile.isLog {
            let result = CameraLogConversion.convert(.init(rawCodes: source, look: profile))
            let colors = render(.init(image: result, space: rec, width: width, height: 33))
            let cube = colors.flatMap { [$0.x, $0.y, $0.z] }.map { UInt16((65535 * min(1, max(0, $0))).rounded()) }
            precondition(cube.max()! > 48000)
            try cube.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: output.appendingPathComponent(profile.rawValue + ".bin"))
        }
    }

    private static func samples(_ grade: CameraColorGrade) -> [[Int]] {
        let codes: [SIMD4<Float>] = [
            SIMD4(6, 6, 6, 32), SIMD4(22, 16, 11, 32), SIMD4(12, 14, 23, 32),
            SIMD4(8, 24, 16, 32), SIMD4(25, 26, 28, 32), SIMD4(17, 15, 13, 32)
        ]
        let source = Samples(pixels: codes.map { $0 / 32 }, space: grade.sourceLook.isLog ? nil : rec).image
        let image = grade.applied(to: source)
        let pixels = render(.init(image: image, space: rec, width: codes.count, height: 1))
        return zip(codes, pixels).map { code, pixel in
            let index = Int(code.x) + 33 * Int(code.y) + 1089 * Int(code.z)
            return [index] + [pixel.x, pixel.y, pixel.z].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        }
    }

    static func main() throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: looks, withIntermediateDirectories: true)
        try saveCalibration()
        try saveProfiles()
        let input = CIImage(contentsOf: resources.appendingPathComponent("sample-face.jpg"))!
        var items: [[String:Any]] = []
        var reference: [String: [[Int]]] = [:]
        for profile in CameraSourceLook.allCases {
            var grade = CameraColorGrade.neutral
            grade.sourceLook = profile
            reference[profile.rawValue] = samples(grade)
        }
        var adjusted = CameraColorGrade.neutral
        adjusted.exposure = 0.5
        adjusted.saturation = 0.35
        adjusted.contrast = -0.25
        adjusted.warmth = 0.35
        adjusted.tint = -0.4
        reference["adjusted"] = samples(adjusted)
        for look in [nil] + CameraColorLook.all.map(Optional.some) {
            var grade = CameraColorGrade.neutral
            if let look {
                var lut = try CubeLUTFile.load(url: resources.appendingPathComponent(look.id + ".cube"))
                lut.strength = look.strength
                grade.lut = lut
                reference[look.id] = samples(grade)
                items.append(["id": look.id, "label": look.title, "group": look.group.rawValue,
                              "strength": look.strength, "tip": look.tip])
            }
            let image = grade.applied(to: input)
            try context.writeJPEGRepresentation(of: image, to: looks.appendingPathComponent((look?.id ?? "original") + ".jpg"),
                                                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        let strengths = Dictionary(uniqueKeysWithValues: CameraColorLook.all.map { ($0.id, $0.strength) })
        let checks: [String: Any] = ["samples": reference, "strengths": strengths]
        try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]).write(
            to: desktop.appendingPathComponent("Tests/camera-colors.json")
        )
        let catalog: [String:Any] = ["looks": items, "profiles": CameraSourceLook.allCases.map { ["id": $0.rawValue, "label": $0.title] }]
        let data = try JSONSerialization.data(withJSONObject: catalog, options: [.sortedKeys, .prettyPrinted])
        try ("const cameraColors = " + String(decoding: data, as: UTF8.self) + ";\n").write(
            to: desktop.appendingPathComponent("ui/color-library.js"), atomically: true, encoding: .utf8
        )
    }
}
