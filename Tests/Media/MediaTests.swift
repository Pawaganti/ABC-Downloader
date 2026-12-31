import Foundation

/// End-to-end engine exercise. The Python driver serves a generated public
/// HTML page and its tiny synthetic media files on the loopback interface.
@main struct MediaTests {
    static var server: URL { URL(string: CommandLine.arguments[1])! }
    static var root: URL { URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true) }
    static var tools: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOOL_DIR"]!, isDirectory: true) }
    static var ffmpeg: String { tools.appendingPathComponent("ffmpeg").path }
    static var ytdlp: String { tools.appendingPathComponent("yt-dlp").path }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func page() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            var metadata = false
            var reports = 0
            let engine = PageTransfer(
                binary: ytdlp, ffmpeg: ffmpeg, url: server.appendingPathComponent("watch.html"),
                staging: root.appendingPathComponent("Page"), variantID: "1080", connections: 4,
                headers: ["User-Agent": "TideFetch / local integration"], limit: { 0 },
                progress: { bytes, total, name, _ in
                    if let name, name.contains("潮汐") { metadata = true }
                    if bytes > 0 && total > 0 { reports += 1 }
                },
                completion: { result in
                    if case .success = result, !metadata || reports < 2 {
                        continuation.resume(throwing: Failure("Missing page title or progress. Title=\(metadata), reports=\(reports)"))
                    } else { continuation.resume(with: result) }
                })
            engine.proxy = ""
            engine.start()
        }
    }

    static func hls(_ path: String = "master.m3u8", _ folder: String = "Stream") async throws -> URL {
        let url = server.appendingPathComponent(path)
        let choices = try await StreamTransfer.variants(url: url, headers: [:])
        if path == "master.m3u8" || path == "separate.m3u8" {
            guard choices.count == 1, choices.first?.height == 180 else { throw Failure("Missing 180p HLS variant") }
        }
        return try await withCheckedThrowingContinuation { continuation in
            var progressSeen = false
            var merges = 0
            let engine = StreamTransfer(
                url: url, staging: root.appendingPathComponent(folder), variantID: choices.first?.id,
                connections: 3, headers: [:], limit: { 0 },
                progress: { bytes, total, _, fractions in
                    if bytes > 0 && total >= bytes && fractions.count >= 2 { progressSeen = true }
                },
                completion: { result in
                    if merges != 1 {
                        continuation.resume(throwing: Failure("Expected one merge callback, got \(merges)"))
                    } else if case .success = result, !progressSeen {
                        continuation.resume(throwing: Failure("Missing HLS progress"))
                    } else { continuation.resume(with: result) }
                })
            engine.onMerging = { merges += 1 }
            engine.start()
        }
    }

    static func reject(_ path: String, _ folder: String, _ reason: String, cacheCount: Int = 3) async throws {
        do {
            let unexpected = try await hls(path, folder)
            throw Failure("Invalid transfer published as \(unexpected.lastPathComponent)")
        } catch {
            guard error.localizedDescription.contains(reason) else { throw error }
        }
        let fm = FileManager.default, staging = root.appendingPathComponent(folder)
        let out = try fm.contentsOfDirectory(atPath: staging.path)
        let cached = try fm.contentsOfDirectory(atPath: staging.appendingPathComponent("hls-v1").path)
        guard out == ["hls-v1"], cached.count == cacheCount, !cached.contains("join") else {
            throw Failure("Unexpected output or damaged segment cache \(out), \(cached.count)")
        }
        print("PASS rejected", folder, "and kept", cached.count, "valid segments")
    }

    static func main() async {
        do {
            StreamTransfer.configureSession = { config in config.connectionProxyDictionary = [:] }
            StreamTransfer.ffmpegPath = ffmpeg
            let html = try await page()
            guard html.pathExtension == "mp4", html.deletingLastPathComponent().lastPathComponent == "Page"
            else { throw Failure("Unexpected page output: \(html.lastPathComponent)") }
            print("PASS real yt-dlp extracted local HTML video, title and progress → \(html.lastPathComponent)")
            let transport = try await hls()
            guard transport.pathExtension == "mp4", transport.deletingLastPathComponent().lastPathComponent == "Stream"
            else { throw Failure("Remux unexpectedly fell back to \(transport.pathExtension)") }
            print("PASS real FFmpeg remuxed HLS TS segments to MP4 → \(transport.lastPathComponent)")
            let fragments = try await hls("fragment.mp4.m3u8", "Fragmented")
            let separate = try await hls("separate.m3u8", "Separate")
            guard fragments.lastPathComponent == "fragment.mp4", separate.lastPathComponent == "separate.mp4"
            else { throw Failure("Incorrect MP4 file naming") }
            print("PASS real FFmpeg remuxed fMP4 and separate HLS audio + video")
            try await reject("false-media.m3u8", "FalseMedia", "网页", cacheCount: 2)
            StreamTransfer.ffmpegPath = "/usr/bin/false"
            try await reject("retry.m3u8", "Retry", "FFmpeg")
            StreamTransfer.ffmpegPath = "/usr/bin/true"
            try await reject("retry.m3u8", "Retry", "播放检查")
            StreamTransfer.ffmpegPath = ffmpeg
            let resumed = try await hls("retry.m3u8", "Retry")
            guard resumed.lastPathComponent == "retry.mp4" else { throw Failure("Re-mux after failure") }
            print("PASS successful remux from retained segments")
        } catch {
            FileHandle.standardError.write(Data(("Engine test failed: " + error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
