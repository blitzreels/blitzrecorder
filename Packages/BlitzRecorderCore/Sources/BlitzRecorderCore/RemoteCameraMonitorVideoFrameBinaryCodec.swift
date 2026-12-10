import Foundation

/// Compact zero-base64 binary codec for live H.264 monitor preview frames.
/// Eliminates the +33% base64 wire overhead and JSON encode/decode CPU churn 30×/sec on iPhone and Mac.
public enum RemoteCameraMonitorVideoFrameBinaryCodec {
    private static let version: UInt8 = 1
    private static let flagKeyFrame: UInt8 = 1 << 0
    private static let flagHasDuration: UInt8 = 1 << 1
    private static let flagHasSPS: UInt8 = 1 << 2
    private static let flagHasPPS: UInt8 = 1 << 3

    public static func encode(_ frame: RemoteCameraMonitorVideoFrame) -> Data {
        var flags: UInt8 = 0
        if frame.isKeyFrame { flags |= flagKeyFrame }
        if frame.frameDurationSeconds != nil { flags |= flagHasDuration }
        if let sps = frame.h264SPS, !sps.isEmpty { flags |= flagHasSPS }
        if let pps = frame.h264PPS, !pps.isEmpty { flags |= flagHasPPS }

        let extraBytes = 32 + (frame.h264SPS?.count ?? 0) + (frame.h264PPS?.count ?? 0)
        var out = Data(capacity: extraBytes + frame.data.count)
        out.append(version)
        out.append(flags)
        appendBigEndian(UInt16(clamping: frame.width), to: &out)
        appendBigEndian(UInt16(clamping: frame.height), to: &out)
        appendBigEndian(UInt64(bitPattern: frame.sequenceNumber), to: &out)
        appendBigEndian(frame.presentationTimeSeconds.bitPattern, to: &out)
        if let duration = frame.frameDurationSeconds {
            appendBigEndian(duration.bitPattern, to: &out)
        }
        if let sps = frame.h264SPS, !sps.isEmpty {
            appendBigEndian(UInt16(clamping: sps.count), to: &out)
            out.append(sps)
        }
        if let pps = frame.h264PPS, !pps.isEmpty {
            appendBigEndian(UInt16(clamping: pps.count), to: &out)
            out.append(pps)
        }
        out.append(frame.data)
        return out
    }

    public static func decode(_ payload: Data) -> RemoteCameraMonitorVideoFrame? {
        var cursor = payload.startIndex
        guard let ver = readUInt8(payload, cursor: &cursor), ver == version,
              let flags = readUInt8(payload, cursor: &cursor),
              let width = readUInt16(payload, cursor: &cursor),
              let height = readUInt16(payload, cursor: &cursor),
              let seqBits = readUInt64(payload, cursor: &cursor),
              let ptsBits = readUInt64(payload, cursor: &cursor) else {
            return nil
        }

        var duration: Double?
        if (flags & flagHasDuration) != 0 {
            guard let durBits = readUInt64(payload, cursor: &cursor) else { return nil }
            duration = Double(bitPattern: durBits)
        }

        var sps: Data?
        if (flags & flagHasSPS) != 0 {
            guard let len = readUInt16(payload, cursor: &cursor),
                  let slice = readBytes(payload, count: Int(len), cursor: &cursor) else { return nil }
            sps = slice
        }

        var pps: Data?
        if (flags & flagHasPPS) != 0 {
            guard let len = readUInt16(payload, cursor: &cursor),
                  let slice = readBytes(payload, count: Int(len), cursor: &cursor) else { return nil }
            pps = slice
        }

        guard cursor < payload.endIndex else { return nil }
        let videoData = Data(payload[cursor..<payload.endIndex])
        return RemoteCameraMonitorVideoFrame(
            codec: .h264,
            data: videoData,
            width: Int(width),
            height: Int(height),
            presentationTimeSeconds: Double(bitPattern: ptsBits),
            frameDurationSeconds: duration,
            isKeyFrame: (flags & flagKeyFrame) != 0,
            sequenceNumber: Int64(bitPattern: seqBits),
            h264SPS: sps,
            h264PPS: pps
        )
    }

    private static func appendBigEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    private static func readUInt8(_ data: Data, cursor: inout Data.Index) -> UInt8? {
        guard cursor < data.endIndex else { return nil }
        let value = data[cursor]
        cursor = data.index(after: cursor)
        return value
    }

    private static func readUInt16(_ data: Data, cursor: inout Data.Index) -> UInt16? {
        guard let end = data.index(cursor, offsetBy: 2, limitedBy: data.endIndex) else { return nil }
        var value: UInt16 = 0
        _ = withUnsafeMutableBytes(of: &value) { data.copyBytes(to: $0, from: cursor..<end) }
        cursor = end
        return UInt16(bigEndian: value)
    }

    private static func readUInt64(_ data: Data, cursor: inout Data.Index) -> UInt64? {
        guard let end = data.index(cursor, offsetBy: 8, limitedBy: data.endIndex) else { return nil }
        var value: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &value) { data.copyBytes(to: $0, from: cursor..<end) }
        cursor = end
        return UInt64(bigEndian: value)
    }

    private static func readBytes(_ data: Data, count: Int, cursor: inout Data.Index) -> Data? {
        guard count >= 0, let end = data.index(cursor, offsetBy: count, limitedBy: data.endIndex) else { return nil }
        let slice = Data(data[cursor..<end])
        cursor = end
        return slice
    }
}
