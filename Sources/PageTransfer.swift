import Darwin
import Foundation

/// Adapter for the bundled or manually selected yt-dlp. Runs the selected executable
/// without a shell. All intermediate and final downloads stay under staging.
final class PageTransfer: @unchecked Sendable {
    private let binary: String
    private let ffmpeg: String?
    private let url: URL
    private let staging: URL
    private let height: Int?
    private let connections: Int
    private let headers: [String: String]
    private let limit: () -> Int64
    private let progress: (Int64, Int64, String?, [Double]) -> Void
    private let completion: (Result<URL, Error>) -> Void
    private let lock = NSLock()
    private var started = false
    private var cancelled = false
    private var process: Process?
    private var stopped: Bool { lock.withLock { cancelled } }
    var proxy: String?

    private struct Fault: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    init(
        binary: String, ffmpeg: String?, url: URL, staging: URL, variantID: String?, connections: Int,
        headers: [String: String], limit: @escaping () -> Int64,
        progress: @escaping (Int64, Int64, String?, [Double]) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        self.binary = binary
        self.ffmpeg = ffmpeg
        self.url = url
        self.staging = staging
        height = variantID.flatMap { Int($0) }.flatMap { (1...16384).contains($0) ? $0 : nil }
        self.connections = min(32, max(1, connections))
        self.headers = headers
        self.limit = limit
        self.progress = progress
        self.completion = completion
    }

    func start() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [self] in
            let result = Result { try run() }
            let aborted = lock.withLock {
                process = nil
                return cancelled
            }
            completion(aborted ? .failure(URLError(.cancelled)) : result)
        }
    }
    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let early = !started
        started = true
        let child = process
        lock.unlock()
        if early { completion(.failure(URLError(.cancelled))) }
        if let child {
            Self.signal(child, SIGINT)
            for (delay, signal) in [(1.0, SIGTERM), (3.0, SIGKILL)] {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { Self.signal(child, signal) }
            }
        }
    }

    private static func signal(_ child: Process, _ signal: Int32) {
        guard child.isRunning else { return }
        let pid = child.processIdentifier
        guard pid > 1 else { return }
        // When the child leads its own group this also stops its media muxer.
        Darwin.kill(getpgid(pid) == pid ? -pid : pid, signal)
    }

    private func arguments() -> [String] {
        var args = [
            "--ignore-config", "--no-plugin-dirs", "--no-cookies", "--no-cookies-from-browser", "--no-cache-dir",
            "--no-playlist", "--playlist-end", "1", "--no-simulate", "--no-color", "--no-warnings",
            "--continue", "--part", "--no-overwrites", "--abort-on-unavailable-fragments",
            "--socket-timeout", "30", "--retries", "3", "--fragment-retries", "3",
            "--concurrent-fragments", String(connections), "--newline", "--progress", "--progress-delta", "0.2",
            "--progress-template",
            "download:TIDE_BYTES:%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.status)s",
            "--print", "before_dl:TIDE_TITLE:%(title)j",
            "--print", "after_move:TIDE_FINAL:%(filepath)j",
            "--output", "capture.%(ext)s",
        ]
        let cap = height.map { "[height<=?\($0)]" } ?? ""
        if let ffmpeg, ffmpeg.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: ffmpeg) {
            args += [
                "--ffmpeg-location", ffmpeg, "--format", "bv*\(cap)+ba/b\(cap)", "--merge-output-format", "mp4/mkv",
            ]
        } else {
            args += ["--format", "b\(cap)"]
        }
        let rate = limit()
        if rate > 0 { args += ["--limit-rate", String(rate)] }
        if let proxy, !proxy.isEmpty { args += ["--proxy", proxy] }
        // Never send saved HTTP credentials or cookies to a third-party tool.
        for (key, value) in headers where ["user-agent", "referer"].contains(key.lowercased()) {
            guard !value.contains(where: \.isNewline), !value.hasPrefix("-") else { continue }
            args += [key.lowercased() == "referer" ? "--referer" : "--user-agent", value]
        }
        return args + ["--", url.absoluteString]
    }

    private func cleanTitle(_ title: String) -> String {
        let forbidden = CharacterSet.controlCharacters.union(
            CharacterSet(charactersIn: "/:\\\u{202e}\u{202d}\u{2066}\u{2067}\u{2068}\u{2069}"))
        var name = ""
        for char in title.components(separatedBy: forbidden).joined(separator: "_") {
            if name.utf8.count + String(char).utf8.count > 175 { break }
            name.append(char)
        }
        name = name.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return name.isEmpty ? "网页视频" : name
    }

    private func run() throws -> URL {
        let fm = FileManager.default
        guard binary.hasPrefix("/"), fm.isExecutableFile(atPath: binary),
            (try? URL(fileURLWithPath: binary).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        else { throw Fault("无法运行 yt-dlp，请检查工具路径和执行权限。") }
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil, url.user == nil,
            url.password == nil
        else { throw Fault("请使用有效的 HTTP 或 HTTPS 网页链接。") }
        let folder = staging.appendingPathComponent("page-media", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let directory = folder.resolvingSymlinksInPath().standardizedFileURL
        guard directory.deletingLastPathComponent().path == staging.resolvingSymlinksInPath().standardizedFileURL.path,
            directory.lastPathComponent == "page-media"
        else { throw Fault("网页下载临时目录无效。") }

        let child = Process()
        child.currentDirectoryURL = directory
        child.executableURL = URL(fileURLWithPath: binary)
        child.arguments = arguments()
        child.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "LANG": "en_US.UTF-8", "PYTHONIOENCODING": "utf-8", "PYTHONUNBUFFERED": "1",
            "TMPDIR": directory.path,
        ]
        child.standardInput = FileHandle.nullDevice
        let output = Pipe()
        child.standardOutput = output
        child.standardError = output
        let stream = output.fileHandleForReading
        defer { try? stream.close() }
        guard !stopped else { throw URLError(.cancelled) }
        do { try child.run() } catch { throw Fault("无法启动 yt-dlp，请在设置中检查路径。") }
        lock.withLock { process = child }
        if stopped { Self.signal(child, SIGKILL) }
        try? output.fileHandleForWriting.close()

        var title = cleanTitle(url.host ?? "网页视频")
        var filename: String?
        var message = "网页提取失败，请检查链接是否公开、yt-dlp 是否为最新版。"
        var previous: Int64 = 0
        var transferred: Int64 = 0
        var ended = false
        func parse(_ line: String) {
            guard !stopped else { return }
            func text(_ key: String) -> String? {
                guard line.hasPrefix(key) else { return nil }
                return try? JSONDecoder().decode(String.self, from: Data(line.dropFirst(key.count).utf8))
            }
            if let value = text("TIDE_TITLE:") {
                title = cleanTitle(value)
                progress(0, 0, title, [])
            } else if let value = text("TIDE_FINAL:") {
                filename = value
            } else if line.hasPrefix("TIDE_BYTES:") {
                let parts = line.dropFirst("TIDE_BYTES:".count).split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count >= 3, let bytes = Int64(parts[0]), bytes >= 0, bytes <= Int64.max / 8 else { return }
                let value = Int64(parts[1]) ?? Int64(parts[2]) ?? 0
                let total = max(0, min(value, Int64.max / 8))
                if ended && parts.last != "finished" {
                    transferred = min(Int64.max / 2, transferred + previous)
                    ended = false
                }
                if parts.last == "finished" { ended = true }
                previous = bytes
                let share = total > 0 ? min(1, Double(bytes) / Double(total)) : 0
                progress(transferred + bytes, total > 0 ? transferred + max(total, bytes) : 0, title, [share])
            } else if line.lowercased().contains("error:") {
                let error = line.lowercased()
                if error.contains("unsupported url") {
                    message = "yt-dlp 暂不支持该网页，可尝试通过浏览器扩展检测媒体直链。"
                } else if error.contains("requested format") {
                    message = "没有符合条件的视频格式，请改选清晰度或配置 FFmpeg。"
                } else if error.contains("no such option") {
                    message = "yt-dlp 版本过旧，请更新后重试。"
                } else if error.contains("drm") || error.contains("login") || error.contains("sign in") {
                    message = "该内容有访问限制，请使用公开且获授权的媒体链接。"
                } else if error.contains("ffmpeg") {
                    message = "此媒体需要 FFmpeg，请在设置中选择有效的 FFmpeg 文件。"
                }
            }
        }

        do {
            var pending = Data()
            var block = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = Darwin.read(stream.fileDescriptor, &block, block.count)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw Fault("读取进度失败。")
                }
                pending.append(contentsOf: block.prefix(count))
                while let index = pending.firstIndex(of: 10) {
                    parse(
                        String(decoding: pending[..<index], as: UTF8.self).trimmingCharacters(
                            in: .whitespacesAndNewlines))
                    pending.removeSubrange(...index)
                }
                if pending.count > 128 * 1024 { pending.removeAll(keepingCapacity: true) }
            }
            if !pending.isEmpty { parse(String(decoding: pending, as: UTF8.self)) }
        } catch {
            Self.signal(child, SIGKILL)
            throw Fault("无法读取 yt-dlp 的下载进度。")
        }
        child.waitUntilExit()
        guard !stopped else { throw URLError(.cancelled) }
        guard child.terminationStatus == 0, let filename else { throw Fault(message) }
        let file = URL(fileURLWithPath: filename, relativeTo: directory).standardizedFileURL
        let ext = file.pathExtension.lowercased()
        let allowed = [
            "mp4", "webm", "mkv", "m4v", "ts", "m2ts", "mov", "avi", "flv", "mpg", "mpeg", "wmv", "3gp", "ogv", "m4a",
            "aac", "opus", "ogg", "mp3", "wav", "flac",
        ]
        guard allowed.contains(ext), file.lastPathComponent.lowercased() == "capture." + ext,
            file.deletingLastPathComponent().path == directory.path,
            file.resolvingSymlinksInPath().path == file.path,
            let attrs = try? fm.attributesOfItem(atPath: file.path),
            attrs[.type] as? FileAttributeType == .typeRegular,
            let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0
        else { throw Fault("yt-dlp 没有生成有效的媒体文件。") }
        let final = staging.appendingPathComponent(title + "." + ext)
        if fm.fileExists(atPath: final.path) { try fm.removeItem(at: final) }
        try fm.moveItem(at: file, to: final)
        progress(size, size, final.lastPathComponent, [1])
        return final
    }
}
