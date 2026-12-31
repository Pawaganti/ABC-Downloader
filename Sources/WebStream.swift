import Foundation
import WebKit

/// WebKit owns login state for manifests and segments just as it does for
/// direct files. Only local bytes are passed to the remuxer.
enum WebStream {
    static func fetcher(source: URL, profile: WKWebsiteDataStore? = nil) -> WebStreamFetch {
        return { url, range, destination, report in
            let fm = FileManager.default
            let parent = destination?.deletingLastPathComponent() ?? fm.temporaryDirectory
            let dir = parent.appendingPathComponent("part-" + UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: dir) }
            let (file, resolved) = try await fetchPart(url, source, profile, range, dir, destination == nil, report)
            try Task.checkCancellation()
            let size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            if let destination {
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                try fm.moveItem(at: file, to: destination)
                return (resolved, Data(), size)
            }
            return (resolved, try Data(contentsOf: file), size)
        }
    }

    private static func fetchPart(
        _ url: URL, _ source: URL, _ profile: WKWebsiteDataStore?, _ range: String?,
        _ dir: URL, _ playlist: Bool, _ report: @escaping (Int64, Int64) -> Void
    ) async throws -> (URL, URL) {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let operation = await PartRequest()
            do {
                return try await withTaskCancellationHandler {
                    try await operation.take(url, source, profile, range, dir, playlist, report)
                } onCancel: {
                    Task { @MainActor in operation.cancel() }
                }
            } catch {
                try Task.checkCancellation()
                guard attempt < 3 && WebFileTransfer.retryable(error) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(500_000_000) << attempt)
                attempt += 1
            }
        }
    }
}

@MainActor private final class PartRequest {
    private var pending: WebFileTransfer?
    private var cancelled = false
    func cancel() {
        cancelled = true
        pending?.cancel()
    }
    func take(
        _ url: URL, _ source: URL, _ store: WKWebsiteDataStore?, _ range: String?, _ directory: URL,
        _ playlist: Bool, _ report: @escaping (Int64, Int64) -> Void
    ) async throws -> (URL, URL) {
        try Task.checkCancellation()
        if cancelled { throw CancellationError() }
        return try await withCheckedThrowingContinuation { continuation in
            let task = WebFileTransfer(
                url: url, staging: directory, referer: source,
                progress: { bytes, total, _, _ in report(bytes, total) },
                completion: { result in
                    let finalURL = self.pending?.responseURL ?? url
                    self.pending = nil
                    continuation.resume(with: result.map { ($0, finalURL) })
                })
            task.websiteDataStore = store
            task.resource = playlist ? .playlist : .segment
            task.byteRange = range
            pending = task
            task.start()
        }
    }
}
