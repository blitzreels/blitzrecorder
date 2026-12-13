import Foundation

struct DesktopGrade: Encodable, Hashable {
    let exposure: Double
    let contrast: Double
    let saturation: Double
    let warmth: Double
    let tint: Double
    let sourceLook: String
    var lut: DesktopLUT?

    init(_ fields: Fields) throws {
        exposure = fields["exposure"] as? Double ?? 0
        contrast = fields["contrast"] as? Double ?? 0
        saturation = fields["saturation"] as? Double ?? 0
        warmth = fields["warmth"] as? Double ?? 0
        tint = fields["tint"] as? Double ?? 0
        sourceLook = fields["sourceLook"] as? String ?? "standard"
        guard abs(exposure) <= 2, [contrast, saturation, warmth, tint].allSatisfy({ abs($0) <= 1 }),
              ["standard", "appleLog", "djiDLog", "sonySLog3", "panasonicVLog"].contains(sourceLook) else {
            throw DesktopError.invalid("Unsupported camera profile or adjustment.")
        }
        if let options = fields["lut"] as? Fields {
            guard let strength = options["strength"] as? Double, (0...1).contains(strength) else {
                throw DesktopError.invalid("Choose a look strength between 0 and 100%.")
            }
            if options["compressedRGB"] != nil {
                let value: DesktopLUT = try DesktopBridge.decode(options)
                lut = value
            } else if let id = options["lookID"] as? String {
                lut = try DesktopLUT.lookup(id)
                lut?.strength = strength
            } else {
                throw DesktopError.invalid("The camera look is missing. Import it again.")
            }
        }
    }

    var neutral: Bool {
        sourceLook == "standard" && lut == nil && [exposure, contrast, saturation, warmth, tint].allSatisfy { $0 == 0 }
    }

    static func settings(_ extras: Fields) throws -> [String: Self] {
        guard let raw = extras["cameraGrades"] as? [String: Fields] else { return [:] }
        var values: [String: Self] = [:]
        for (role, data) in raw {
            let key = role == "Camera" ? "camera" : role
            guard CameraFeed.number(key) != nil else { continue }
            let grade = try Self(data)
            if !grade.neutral { values[key] = grade }
        }
        return values
    }

    static func importCube(_ request: Fields) throws -> Fields {
        guard let text = request["text"] as? String, let name = request["name"] as? String, !name.isEmpty else {
            throw DesktopError.invalid("Choose a .cube file.")
        }
        let lut = try DesktopLUT.read(.init(name: name, text: text, lookID: nil))
        return ["lut": try DesktopBridge.object(lut)]
    }

    func colors(_ resources: URL) throws -> [SIMD3<Float>] {
        let calibration = try Data(contentsOf: resources.appendingPathComponent("calibration.bin"))
        let table = calibration.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard table.count == 8194 + 41 * 41 * 9, table.allSatisfy(\.isFinite) else {
            throw DesktopError.invalid("Color calibration is missing. Reinstall BlitzRecorder.")
        }
        let transfer: [UInt16]
        if sourceLook != "standard" {
            let data = try Data(contentsOf: resources.appendingPathComponent(sourceLook + ".bin"))
            transfer = data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
            guard transfer.count == 33 * 33 * 33 * 3 else { throw DesktopError.invalid("The selected color profile is incomplete.") }
        } else {
            transfer = []
        }
        let cube = try lut?.decoded()
        let blend = Float(lut?.strength ?? 0)
        let gain = Float(pow(2.0, exposure))
        let shift = 8194 + ((20 + Int((tint * 20).rounded())) * 41 + 20 + Int((warmth * 20).rounded())) * 9
        func column(_ offset: Int) -> SIMD3<Float> {
            let i = shift + offset * 3
            return SIMD3(table[i], table[i+1], table[i+2]) * gain
        }
        let red = column(0), green = column(1), blue = column(2)
        func map709(_ request: (rgb: SIMD3<Float>, toCode: Bool)) -> SIMD3<Float> {
            let offset = request.toCode ? 4097 : 0
            func lookup(_ value: Float) -> Float {
                let scaled = max(0, min(1, value)) * 4096
                let i = min(Int(scaled), 4095)
                let t = scaled - Float(i)
                return table[i + offset] * (1 - t) + table[i + offset + 1] * t
            }
            return SIMD3(lookup(request.rgb.x), lookup(request.rgb.y), lookup(request.rgb.z))
        }
        func sRGB(_ x: Float) -> Float {
            x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1/2.4) - 0.055
        }
        func linear(_ x: Float) -> Float {
            x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let sat = Float(1 + saturation)
        let slope = Float(1 + contrast * 0.5)
        let half = SIMD3<Float>(repeating: 0.5)
        var output = [SIMD3<Float>]()
        output.reserveCapacity(33 * 33 * 33)
        for index in 0..<(33 * 33 * 33) {
            var code = ColorCube.coordinate(index)
            if !transfer.isEmpty {
                let n = 3 * index
                code = SIMD3(Float(transfer[n]), Float(transfer[n+1]), Float(transfer[n+2])) / 65535
            }
            let input = map709((code, false))
            var pixel = red * input.x + green * input.y + blue * input.z
            if let cube, blend > 0 {
                let looked = map709((cube.sample(map709((pixel, true))), false))
                pixel += (looked - pixel) * blend
            }
            if contrast != 0 || saturation != 0 {
                let rgb = SIMD3(sRGB(pixel.x), sRGB(pixel.y), sRGB(pixel.z))
                let luma = SIMD3<Float>(repeating: rgb.x * 0.2126 + rgb.y * 0.7152 + rgb.z * 0.0722)
                let adjusted = ((rgb - luma) * sat + luma - half) * slope + half
                pixel = SIMD3(linear(adjusted.x), linear(adjusted.y), linear(adjusted.z))
            }
            output.append(map709((pixel, true)))
        }
        return output
    }
}
