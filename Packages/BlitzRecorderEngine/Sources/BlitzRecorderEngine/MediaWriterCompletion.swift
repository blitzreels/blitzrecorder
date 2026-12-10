import Foundation

public struct MediaWriterCompletion: Equatable, Sendable {
    public let url: URL?
    public let wroteMedia: Bool

    public init(url: URL?, wroteMedia: Bool) {
        self.url = url
        self.wroteMedia = wroteMedia
    }

    public static func wrote(_ url: URL? = nil) -> MediaWriterCompletion {
        MediaWriterCompletion(url: url, wroteMedia: true)
    }

    public static func empty(_ url: URL? = nil) -> MediaWriterCompletion {
        MediaWriterCompletion(url: url, wroteMedia: false)
    }
}

public final class MediaWriterFinalization {
    private var result: Result<MediaWriterCompletion, Error>?
    private var waiters: [CheckedContinuation<MediaWriterCompletion, Error>] = []

    public init() {}

    public func begin(_ continuation: CheckedContinuation<MediaWriterCompletion, Error>) -> Bool {
        if let result {
            continuation.resume(with: result)
            return false
        }
        waiters.append(continuation)
        return waiters.count == 1
    }

    public func complete(_ result: Result<MediaWriterCompletion, Error>) {
        self.result = result
        let pending = waiters
        waiters.removeAll()
        for continuation in pending { continuation.resume(with: result) }
    }
}
