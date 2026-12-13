import BlitzRecorderCore
import CCompanion
import CProjectLock
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

struct PhoneIdentity {
    let identity: RemoteCameraMacIdentity
    private let seed: [UInt8]
    private static let unavailable = DesktopError.invalid("Could not open this computer’s iPhone pairing identity.")

    init(seed: [UInt8]) throws {
        guard seed.count == 32 else { throw Self.unavailable }
        self.seed = seed
        #if canImport(CryptoKit)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        let publicKey = key.publicKey.rawRepresentation
        let hash = Array(SHA256.hash(data: publicKey))
        #else
        var bytes = [UInt8](repeating: 0, count: 32)
        var hash = [UInt8](repeating: 0, count: 32)
        guard br_phone_signature(seed, &bytes, nil, 0, nil) == 1, br_phone_fingerprint(bytes, &hash) == 1 else {
            throw Self.unavailable
        }
        let publicKey = Data(bytes)
        #endif
        identity = .init(publicKeyData: publicKey,
                         publicKeyFingerprint: hash.map { String(format: "%02x", $0) }.joined())
    }

    func proof(_ challenge: RemoteCameraPairingChallenge) throws -> RemoteCameraPairingProof {
        guard challenge.challengeNonce.count == 32 else {
            throw DesktopError.invalid("The iPhone pairing request is incomplete. Reconnect and try again.")
        }
        let payload = RemoteCameraPairingProofPayload.data(
            protocolVersion: RemoteCameraConstants.protocolVersion, deviceID: challenge.deviceID,
            challengeNonce: challenge.challengeNonce, publicKeyFingerprint: identity.publicKeyFingerprint
        )
        #if canImport(CryptoKit)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        let signature = try key.signature(for: payload)
        #else
        var key = [UInt8](repeating: 0, count: 32)
        var bytes = [UInt8](repeating: 0, count: 64)
        guard br_phone_signature(seed, &key, Array(payload), Int32(payload.count), &bytes) == 1 else {
            throw Self.unavailable
        }
        let signature = Data(bytes)
        #endif
        return .init(challengeNonce: challenge.challengeNonce, signatureData: signature)
    }

    static var folder: URL {
        if let location = ProcessInfo.processInfo.environment["BR_TEST_BACKGROUND_FOLDER"], !location.isEmpty {
            return URL(fileURLWithPath: location, isDirectory: true).deletingLastPathComponent()
                .appendingPathComponent("iPhone", isDirectory: true)
        }
        return SpeechModels.storage.deletingLastPathComponent().appendingPathComponent("iPhone", isDirectory: true)
    }

    static func load(_ folder: URL) throws -> PhoneIdentity {
        let manager = FileManager.default
        #if os(Windows)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        #else
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw unavailable }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #endif
        let lock = folder.appendingPathComponent(".identity.lock").path.withCString(br_project_lock)
        guard lock != 0 else { throw unavailable }
        defer { br_project_unlock(lock) }
        let file = folder.appendingPathComponent("pairing.key")
        if manager.fileExists(atPath: file.path) {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 4096 else {
                throw unavailable
            }
            let stored = Array(try Data(contentsOf: file))
            #if os(Windows)
            var key = [UInt8](repeating: 0, count: 32)
            guard br_phone_unseal(stored, Int32(stored.count), &key) == 1 else { throw unavailable }
            #else
            let key = stored
            #endif
            return try PhoneIdentity(seed: key)
        }
        var generator = SystemRandomNumberGenerator()
        let key = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let identity = try PhoneIdentity(seed: key)
        #if os(Windows)
        var stored = [UInt8](repeating: 0, count: 4096)
        let count = br_phone_seal(key, &stored, Int32(stored.count))
        guard count > 0 else { throw unavailable }
        try Data(stored.prefix(Int(count))).write(to: file, options: .atomic)
        #else
        try Data(key).write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #endif
        return identity
    }
}
