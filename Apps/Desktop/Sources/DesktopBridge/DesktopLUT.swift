import CColorCodec
import Foundation

struct DesktopLUT: Codable, Hashable {
    let name: String
    let dimension: Int
    let compressedRGB: Data
    let lookID: String?
    var strength: Double

    struct Request {
        let name: String
        let text: String
        let lookID: String?
    }

    private struct Compression {
        let input: Data
        let capacity: Int
        let encode: Bool
    }

    private static let builtins = NSCache<NSString, CachedLUT>()
    private final class CachedLUT {
        let value: DesktopLUT
        init(_ value: DesktopLUT) { self.value = value }
    }

    static let resources = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        .deletingLastPathComponent().appendingPathComponent("ColorLooks", isDirectory: true)

    private static func codec(_ request: Compression) throws -> Data {
        #if os(Windows)
        let binary = "lzfse.dll"
        #else
        let binary = "liblzfse.so"
        #endif
        var output = Data(count: request.capacity)
        let count = resources.appendingPathComponent(binary).path.withCString { library in
            request.input.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    br_color_transfer(.init(library: library, encode: request.encode ? 1 : 0,
                        input: source.bindMemory(to: UInt8.self).baseAddress, inputSize: source.count,
                        output: destination.bindMemory(to: UInt8.self).baseAddress, outputSize: destination.count))
                }
            }
        }
        guard count > 0 else { throw DesktopError.invalid("Could not read the camera look. Reinstall BlitzRecorder or choose another look.") }
        output.count = count
        return output
    }

    static func lookup(_ id: String) throws -> Self {
        if let item = builtins.object(forKey: id as NSString) { return item.value }
        guard id.utf8.count <= 64, !id.isEmpty,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }),
              let text = try? String(contentsOf: resources.appendingPathComponent(id + ".cube"), encoding: .utf8) else {
            throw DesktopError.invalid("This camera look is unavailable. Choose a different look.")
        }
        let lut = try read(.init(name: id, text: text, lookID: id))
        builtins.setObject(CachedLUT(lut), forKey: id as NSString)
        return lut
    }

    static func read(_ request: Request) throws -> Self {
        let error = DesktopError.invalid("Choose a 3D .cube file with 2 to 129 samples per channel.")
        guard request.text.utf8.count <= 96 * 1024 * 1024 else { throw error }
        var dimension = 0
        var low = SIMD3<Float>.zero
        var high = SIMD3<Float>(repeating: 1)
        var points = [SIMD3<Float>]()
        func triple(_ parts: ArraySlice<Substring>) throws -> SIMD3<Float> {
            guard parts.count == 3, let first = Float(parts[parts.startIndex]), let second = Float(parts[parts.startIndex+1]),
                  let third = Float(parts[parts.startIndex+2]), first.isFinite, second.isFinite, third.isFinite else { throw error }
            return SIMD3(first, second, third)
        }
        var failed: Error?
        request.text.enumerateLines { raw, stop in
            do {
                let line = raw.prefix { $0 != "#" }
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard let first = parts.first else { return }
                switch first {
                case "TITLE": break
                case "LUT_1D_SIZE": throw DesktopError.invalid("This is a 1D LUT. Choose a 3D .cube file.")
                case "LUT_3D_SIZE":
                    guard dimension == 0, parts.count == 2, let count = Int(parts[1]), (2...129).contains(count) else { throw error }
                    dimension = count
                    points.reserveCapacity(count * count * count)
                case "DOMAIN_MIN": low = try triple(parts.dropFirst())
                case "DOMAIN_MAX": high = try triple(parts.dropFirst())
                default:
                    guard points.count < dimension * dimension * dimension, high.x > low.x, high.y > low.y, high.z > low.z else { throw error }
                    let color = (try triple(parts[...]) - low) / (high - low)
                    points.append(color.clamped(lowerBound: .zero, upperBound: .init(repeating: 1)))
                }
            } catch {
                failed = error
                stop = true
            }
        }
        if let failed { throw failed }
        guard dimension > 1, points.count == dimension * dimension * dimension else { throw error }
        let stored = min(dimension, 33)
        let cube = ColorCube(dimension: dimension, entries: points)
        var values = [Float]()
        values.reserveCapacity(stored * stored * stored * 3)
        for index in 0..<(stored * stored * stored) {
            let color = stored == dimension ? points[index] : cube.sample(ColorCube.coordinate(index))
            values.append(color.x)
            values.append(color.y)
            values.append(color.z)
        }
        let input = values.withUnsafeBufferPointer { Data(buffer: $0) }
        let encoded = try codec(.init(input: input, capacity: input.count + 1024, encode: true))
        return DesktopLUT(name: String(request.name.prefix(160)), dimension: stored, compressedRGB: encoded,
                          lookID: request.lookID, strength: 1)
    }

    func decoded() throws -> ColorCube {
        let error = DesktopError.invalid("This camera LUT is incomplete. Choose a new LUT or remove the look.")
        guard (2...33).contains(dimension), (0...1).contains(strength), !compressedRGB.isEmpty,
              compressedRGB.count <= 33 * 33 * 33 * 12 + 1024 else { throw error }
        let count = dimension * dimension * dimension * 12
        let raw = try Self.codec(.init(input: compressedRGB, capacity: count + 1, encode: false))
        guard raw.count == count else { throw error }
        let values = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard values.allSatisfy({ $0.isFinite && abs($0) <= 16 }) else { throw error }
        let entries = stride(from: 0, to: values.count, by: 3).map { SIMD3(values[$0], values[$0+1], values[$0+2]) }
        return ColorCube(dimension: dimension, entries: entries)
    }
}

struct ColorCube {
    let dimension: Int
    let entries: [SIMD3<Float>]

    static func coordinate(_ index: Int) -> SIMD3<Float> {
        SIMD3(Float(index % 33), Float(index / 33 % 33), Float(index / 1089)) / 32
    }

    func sample(_ input: SIMD3<Float>) -> SIMD3<Float> {
        let pos = input.clamped(lowerBound: .zero, upperBound: .init(repeating: 1)) * Float(dimension - 1)
        let x = min(Int(pos.x), dimension - 2)
        let y = min(Int(pos.y), dimension - 2)
        let z = min(Int(pos.z), dimension - 2)
        let weight = pos - SIMD3(Float(x), Float(y), Float(z))
        let index = x + dimension * (y + dimension * z)
        func row(_ n: Int) -> SIMD3<Float> {
            let a = entries[n]
            return a + (entries[n+1] - a) * weight.x
        }
        func slice(_ n: Int) -> SIMD3<Float> {
            let a = row(n)
            return a + (row(n+dimension) - a) * weight.y
        }
        let a = slice(index)
        return a + (slice(index + dimension * dimension) - a) * weight.z
    }
}
