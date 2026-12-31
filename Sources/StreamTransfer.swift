import AVFoundation
import CryptoKit
import Foundation

// Optional per-task transport. The playlist parser never sees browser credentials.
typealias WebStreamFetch = (URL, String?, URL?, @escaping (Int64, Int64) -> Void) async throws
    -> (url: URL, data: Data, bytes: Int64)

struct StreamVariant: Identifiable, Hashable {
    let id: String
    let title: String
    let bandwidth: Int
    let height: Int
}

// HLS capture is a snapshot. The original URLs stay in memory; cache filenames
// are digests of the media sequence, URL, byte range and segment duration.
final class StreamTransfer: @unchecked Sendable {
    private static let configLock = NSLock()
    private static var sessionHook: ((URLSessionConfiguration) -> Void)?
    private static var toolPath: String?
    static var configureSession: ((URLSessionConfiguration) -> Void)? {
        get { configLock.withLock { sessionHook } }
        set { configLock.withLock { sessionHook = newValue } }
    }
    static var ffmpegPath: String? {
        get { configLock.withLock { toolPath } }
        set { configLock.withLock { toolPath = newValue } }
    }

    private let url: URL
    private let staging: URL
    private let variantID: String?
    private let connections: Int
    private let headers: [String: String]
    private let limit: () -> Int64
    private let progress: (Int64, Int64, String?, [Double]) -> Void
    private let completion: (Result<URL, Error>) -> Void
    /// Set before start(). Called on the transfer task, after all segments arrive.
    var onMerging: (() -> Void)?
    private let lock = NSLock()
    var webFetch: WebStreamFetch?
    private var started = false
    private var cancelled = false
    private var work: Task<Void, Never>?

    init(
        url: URL, staging: URL, variantID: String?, connections: Int, headers: [String: String],
        limit: @escaping () -> Int64, progress: @escaping (Int64, Int64, String?, [Double]) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        self.url = url
        self.staging = staging
        self.variantID = variantID
        self.connections = max(1, min(32, connections))
        self.headers = headers
        self.limit = limit
        self.progress = progress
        self.completion = completion
    }

    static func variants(url: URL, headers: [String: String], webFetch: WebStreamFetch? = nil) async throws -> [StreamVariant] {
        let loader = HLSLoader(origin: url, headers: headers, connections: 2, limit: { 0 })
        loader.webFetch = webFetch
        defer { loader.close() }
        let playlist = try await loader.playlist(url)
        if playlist.options.isEmpty { _ = try playlist.media() }
        return playlist.options.map(\.info)
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        work = Task.detached(priority: .utility) { [self] in
            let result: Result<URL, Error>
            do { result = .success(try await run()) } catch { result = .failure(error) }
            finish(result)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let previous = work
        let beforeStart = !started
        started = true
        lock.unlock()
        previous?.cancel()
        if beforeStart { completion(.failure(URLError(.cancelled))) }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let aborted = cancelled
        work = nil
        lock.unlock()
        completion(aborted ? .failure(URLError(.cancelled)) : result)
    }

    private func run() async throws -> URL {
        let fm = FileManager.default
        let cache = staging.appendingPathComponent("hls-v1", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let loader = HLSLoader(origin: url, headers: headers, connections: connections, limit: limit)
        loader.webFetch = webFetch
        defer { loader.close() }
        var list = try await loader.playlist(url)
        var selection = variantID
        var audioURL: URL?
        var audioVariables = [String: String]()
        var bandwidth = 0
        var declaredVideo = false
        var visited = Set<URL>()
        while let best = list.options.first {
            guard visited.count < 5, visited.insert(list.base).inserted else { throw HLSProblem("播放列表出现循环引用。") }
            let selected = selection.flatMap { id in list.options.first(where: { $0.info.id == id }) }
            if selection != nil && selected == nil { throw HLSProblem("选定的清晰度已失效，请重新解析链接。") }
            let option = selected ?? best
            bandwidth = option.info.bandwidth
            declaredVideo = declaredVideo || option.info.height > 0
            if let alternate = option.audio {
                audioURL = alternate
                audioVariables = list.variables
            }
            selection = nil
            list = try await loader.playlist(option.url, importing: list.variables)
        }

        var tracks = [try list.media()]
        if let audioURL, audioURL != list.base {
            let audio = try await loader.playlist(audioURL, importing: audioVariables)
            tracks.append(try audio.media())
        }
        let baseName = Self.fileStem(url)
        let configuredTool = Self.ffmpegPath
        let tool = configuredTool.flatMap { path in
            path.hasPrefix("/") && fm.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        let firstType = tracks[0].suggestedType
        let expectsVideo = tracks.count == 2 || declaredVideo
        let desiredType = (tracks.count == 2 || (firstType == "ts" && tool != nil)) ? "mp4" : firstType
        var pieces = [HLSPiece]()
        var indices = [String: Int]()
        var files = [[URL]]()
        for track in tracks {
            var paths = [URL]()
            for part in track.parts {
                let key = part.digest
                if indices[key] == nil {
                    indices[key] = pieces.count
                    pieces.append(part)
                }
                paths.append(cache.appendingPathComponent(key))
            }
            files.append(paths)
        }

        let meter = HLSMeter(
            count: pieces.count, name: baseName + "." + desiredType,
            estimate: tracks[0].duration * Double(bandwidth) / 8, callback: progress)
        var missing = [(Int, HLSPiece, URL)]()
        for (i, part) in pieces.enumerated() {
            try Task.checkCancellation()
            let file = cache.appendingPathComponent(part.digest)
            let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
            if size > 0 && (part.range == nil || part.range?.length == size) {
                meter.update(i, bytes: size, length: size, done: true)
            } else {
                if size > 0 { try fm.removeItem(at: file) }
                missing.append((i, part, file))
            }
        }

        // Keep a bounded number of tasks alive, even for very long playlists.
        try await withThrowingTaskGroup(of: Void.self) { group in
            var active = 0
            for (i, part, file) in missing {
                try Task.checkCancellation()
                if active >= connections {
                    try await group.next()
                    active -= 1
                }
                group.addTask {
                    let temp = file.appendingPathExtension("partial")
                    defer { try? fm.removeItem(at: temp) }
                    let result = try await loader.fetch(part.url, range: part.range, to: temp) { bytes, length in
                        meter.update(i, bytes: bytes, length: length)
                    }
                    try Task.checkCancellation()
                    try fm.moveItem(at: temp, to: file)
                    meter.update(i, bytes: result.bytes, length: result.bytes, done: true)
                }
                active += 1
            }
            try await group.waitForAll()
        }
        try Task.checkCancellation()
        onMerging?()
        try Task.checkCancellation()
        let build = cache.appendingPathComponent("join", isDirectory: true)
        if fm.fileExists(atPath: build.path) { try fm.removeItem(at: build) }
        try fm.createDirectory(at: build, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: build) }
        var sources = [URL]()
        for (index, paths) in files.enumerated() {
            let ext = try Self.container(paths[0], hint: tracks[index].suggestedType)
            let track = build.appendingPathComponent("track-\(index).\(ext)")
            try Self.join(paths, to: track)
            sources.append(track)
        }
        let output = build.appendingPathComponent("merged.mp4")
        let product: URL
        let suffix: String
        // Fragmented MP4 must go through the muxer too. Concatenating ftyp +
        // moof/mdat boxes alone leaves a stream, often without a seek index.
        let movie = expectsVideo || ["ts","mp4","m4v","m4a"].contains(sources[0].pathExtension)
        if let tool, movie {
            try await Self.remux(tool: tool, inputs: sources, output: output)
            let video = try await Self.validateMP4(output, tracks: tracks, expectsVideo: expectsVideo)
            product = output
            suffix = video ? "mp4" : "m4a"
        } else if configuredTool != nil && tool == nil && movie {
            throw HLSProblem("指定的 FFmpeg 不可用。分片已保留，请重新选择工具后重试。")
        } else if sources.count == 2 {
            do {
                try await Self.mux(video: sources[0], audio: sources[1], to: output)
                _ = try await Self.validateMP4(output, tracks: tracks, expectsVideo: true)
                product = output
                suffix = "mp4"
            } catch {
                try Task.checkCancellation()
                throw HLSProblem("音视频已分段保存，系统无法合并此格式。请配置 FFmpeg 后重试。")
            }
        } else {
            // Explicit no-tool mode preserves the original container and suffix.
            product = sources[0]
            suffix = product.pathExtension
        }
        try Task.checkCancellation()
        let final = staging.appendingPathComponent(baseName + "." + suffix)
        if fm.fileExists(atPath: final.path) { try fm.removeItem(at: final) }
        try fm.moveItem(at: product, to: final)
        meter.finish(name: final.lastPathComponent)
        return final
    }

    private static func fileStem(_ url: URL) -> String {
        var value = url.deletingPathExtension().lastPathComponent
        if value.isEmpty || value == "/"
            || ["master", "index", "playlist", "manifest", "chunklist", "stream", "video", "main"].contains(
                value.lowercased())
        {
            let parent = url.deletingLastPathComponent().lastPathComponent
            value = parent.isEmpty || parent == "/" ? url.host ?? "视频" : parent
        }
        if ["mp4","m4v","ts","m3u8","m4s","m4a","aac","mp3"].contains((value as NSString).pathExtension.lowercased()) {
            value = (value as NSString).deletingPathExtension
        }
        let forbidden = CharacterSet.controlCharacters.union(
            CharacterSet(charactersIn: "/:\\\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
        let cleaned = value.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var name = ""
        for letter in cleaned {
            if name.utf8.count + String(letter).utf8.count > 180 { break }
            name.append(letter)
        }
        return name.isEmpty ? "视频" : name
    }

    private static func container(_ url: URL, hint: String) throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let head = try input.read(upToCount: 1024) ?? Data()
        if head.count >= 8 && ["ftyp", "moov", "styp", "moof"].contains(String(decoding: head[4..<8], as: UTF8.self)) {
            return hint == "m4a" ? "m4a" : "mp4"
        }
        if head.count >= 189 && head[0] == 0x47 && head[188] == 0x47 { return "ts" }
        if head.count >= 2 && head[0] == 0xff && head[1] & 0xf6 == 0xf0 { return "aac" }
        return hint
    }

    private static func join(_ pieces: [URL], to file: URL) throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw HLSProblem("无法写入合并文件。") }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        for (index, piece) in pieces.enumerated() {
            try Task.checkCancellation()
            let handle = try FileHandle(forReadingFrom: piece)
            defer { try? handle.close() }
            var first = true
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                if first {
                    first = false
                    if isErrorPage(data) {
                        // Don't let an expired URL's 200 OK login page poison every
                        // retry. Keep the remaining segments intact for resume.
                        try? FileManager.default.removeItem(at: piece)
                        throw HLSProblem("第 \(index + 1) 个分片返回了网页或错误信息。已保留其他分片，请检查链接有效期或登录状态后重试。")
                    }
                }
                try output.write(contentsOf: data)
            }
            if first { throw HLSProblem("第 \(index + 1) 个分片为空，请重试。") }
        }
        try output.synchronize()
    }

    private static func isErrorPage(_ bytes: Data) -> Bool {
        // Some CDNs return HTML with a video MIME type and status 200. Check
        // *each* part before FFmpeg has a chance to skip it as stream noise.
        var prefix = bytes.prefix(8192)
        if prefix.starts(with: [0xef, 0xbb, 0xbf]) { prefix = prefix.dropFirst(3) }
        if prefix.starts(with: [0xff, 0xfe]) || prefix.starts(with: [0xfe, 0xff]) { prefix = prefix.dropFirst(2) }
        prefix = prefix.drop { $0 <= 32 }
        guard let c = prefix.first, c == 60 || c == 123 || c == 35 else { return false }
        let text = String(decoding: prefix.prefix(64).filter { $0 != 0 }, as: UTF8.self).lowercased()
        return ["<!doctype", "<html", "<body", "<head", "<title", "<meta", "<script", "<!--", "<?xml",
                "<error", "<form", "<div", "{\"", "#extm3u"].contains(where: text.hasPrefix)
    }

    private static func mux(video: URL, audio: URL, to output: URL) async throws {
        let mix = AVMutableComposition()
        for (type, source) in [(AVMediaType.video, video), (AVMediaType.audio, audio)] {
            let asset = AVURLAsset(url: source)
            guard let input = try await asset.loadTracks(withMediaType: type).first,
                let track = mix.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw HLSProblem("无法读取音视频轨道。") }
            let range = try await input.load(.timeRange)
            try track.insertTimeRange(range, of: input, at: .zero)
            if type == .video { track.preferredTransform = try await input.load(.preferredTransform) }
        }
        guard let export = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough) else {
            throw HLSProblem("无法创建视频导出任务。")
        }
        if #available(macOS 15.0, *) {
            try await export.export(to: output, as: .mp4)
        } else {
            export.outputURL = output
            export.outputFileType = .mp4
            await export.export()
            if export.status != .completed { throw export.error ?? HLSProblem("合并失败。") }
        }
    }

    // Only local, known-format inputs. No shell and no remote URLs are passed
    // to the optional, explicitly configured executable.
    private static func remux(tool: URL, inputs: [URL], output: URL) async throws {
        let child = Process()
        child.executableURL = tool
        var args = ["-nostdin", "-hide_banner", "-loglevel", "error", "-n", "-xerror",
                    "-abort_on", "empty_output+empty_output_stream"]
        for file in inputs {
            let format = ["ts": "mpegts", "mp4": "mov", "m4a": "mov", "m4v": "mov", "aac": "aac", "mp3": "mp3",
                          "ac3": "ac3", "ec3": "eac3"][file.pathExtension]
            guard let format else { throw HLSProblem("暂不支持这种分片格式，原分片已保留。") }
            args += ["-protocol_whitelist", "file", "-fflags", "+genpts", "-f", format, "-i", file.path]
        }
        args += inputs.count == 2 ? ["-map", "0:v:0", "-map", "1:a:0"] : ["-map", "0:v:0?", "-map", "0:a:0?"]
        child.arguments = args + ["-map_metadata", "-1", "-c", "copy", "-movflags", "+faststart", "-f", "mp4", output.path]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        do { try child.run() }
        catch { throw HLSProblem("无法启动 FFmpeg，分片已保留。请检查工具路径或执行权限。") }
        do {
            while child.isRunning { try await Task.sleep(nanoseconds: 100_000_000) }
        } catch {
            if child.isRunning { child.terminate() }
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            child.waitUntilExit()
            throw error
        }
        guard child.terminationReason == .exit, child.terminationStatus == 0 else {
            throw HLSProblem("FFmpeg 封装 MP4 失败（代码 \(child.terminationStatus)）。分片已保留，请检查源视频和磁盘空间后重试。")
        }
    }

    // Verify the muxer's output rather than trusting the extension or exit code.
    // Decode just the first sample of each stream, not the whole movie.
    private static func validateMP4(_ url: URL, tracks: [HLSMedia], expectsVideo: Bool) async throws -> Bool {
        let invalid = HLSProblem("MP4 文件未通过播放检查，分片已保留。请检查媒体格式或重新解析链接。")
        do {
            try Task.checkCancellation()
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let head = try file.read(upToCount: 16) ?? Data()
            guard head.count == 16, head[4..<8].elementsEqual("ftyp".utf8) else { throw invalid }
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0, try await asset.load(.isPlayable) else { throw invalid }
            let video = try await asset.loadTracks(withMediaType: .video).first
            let audio = try await asset.loadTracks(withMediaType: .audio).first
            guard video != nil || audio != nil, !expectsVideo || video != nil, tracks.count == 1 || audio != nil else {
                throw HLSProblem("合并后的 MP4 缺少所需的音频或视频轨道，分片已保留。")
            }
            for track in [video, audio].compactMap({ $0 }) {
                try Task.checkCancellation()
                let picture = track.mediaType == .video
                let expected = picture ? tracks[0].duration : tracks.last!.duration
                let actual = try await track.load(.timeRange).duration.seconds
                guard actual.isFinite, actual > 0, actual + max(0.5, expected * 0.08) >= expected else {
                    throw HLSProblem("合并后的\(picture ? "视频" : "音频")时长明显不足。已保留分片，请检查播放列表。")
                }
                let reader = try AVAssetReader(asset: asset)
                let settings: [String: Any] = picture
                    ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    : [AVFormatIDKey: kAudioFormatLinearPCM]
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else { throw invalid }
                reader.add(output)
                guard reader.startReading() else { throw invalid }
                defer { reader.cancelReading() }
                guard let sample = output.copyNextSampleBuffer(), sample.isValid, sample.numSamples > 0,
                      !picture || sample.imageBuffer != nil else { throw invalid }
            }
            return video != nil
        } catch {
            try Task.checkCancellation()
            throw (error as? HLSProblem) ?? invalid
        }
    }
}

private struct HLSProblem: LocalizedError {
    let errorDescription: String?
    let retry: Bool
    init(_ text: String, retry: Bool = false) {
        errorDescription = text
        self.retry = retry
    }
}

private struct HLSRange {
    let start: Int64
    let length: Int64
    var end: Int64 { start + (length - 1) }
    var request: String { "bytes=\(start)-\(end)" }

    init(_ value: String, previous: HLSRange?) throws {
        let fields = value.split(separator: "@", omittingEmptySubsequences: false)
        let offset: Int64?
        if fields.count == 2 {
            offset = Int64(fields[1])
        } else if fields.count == 1, let previous, previous.end < Int64.max {
            offset = previous.end + 1
        } else {
            offset = nil
        }
        guard let start = offset, start >= 0, let size = Int64(fields[0]), size > 0, size - 1 <= Int64.max - start
        else { throw HLSProblem("无效的 HLS 分片字节范围。") }
        self.start = start
        length = size
    }
}

private struct HLSPiece {
    let url: URL
    let range: HLSRange?
    let digest: String

    init(url: URL, range: HLSRange?, key: String) {
        self.url = url
        self.range = range
        let input = url.absoluteString + "\n" + (range?.request ?? "") + "\n" + key
        digest = Data(SHA256.hash(data: Data(input.utf8))).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
    }
}

private struct HLSMedia {
    let parts: [HLSPiece]
    let duration: Double
    let suggestedType: String
}

private struct HLSPlaylist {
    struct Option {
        let info: StreamVariant
        let url: URL
        let audio: URL?
    }

    let base: URL
    let lines: [String]
    let options: [Option]
    let variables: [String: String]

    private static func attrs(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        var fields = line[line.index(after: colon)...]
        var output = [String: String]()
        while let equal = fields.firstIndex(of: "=") {
            let key = fields[..<equal].trimmingCharacters(in: .whitespaces).uppercased()
            fields = fields[fields.index(after: equal)...]
            if fields.first == "\"" {
                fields = fields.dropFirst()
                guard let end = fields.firstIndex(of: "\"") else { break }
                output[key] = String(fields[..<end])
                fields = fields[fields.index(after: end)...]
                guard let sep = fields.firstIndex(of: ",") else { break }
                fields = fields[fields.index(after: sep)...]
            } else {
                let end = fields.firstIndex(of: ",") ?? fields.endIndex
                output[key] = fields[..<end].trimmingCharacters(in: .whitespaces)
                if end == fields.endIndex { break }
                fields = fields[fields.index(after: end)...]
            }
        }
        return output
    }

    static func check(_ url: URL) throws {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil, url.user == nil,
            url.password == nil
        else { throw HLSProblem("播放列表仅支持 HTTP 或 HTTPS 链接。") }
    }

    private static func resolve(_ fragment: String, base: URL) throws -> URL {
        guard let url = URL(string: fragment, relativeTo: base)?.absoluteURL else { throw HLSProblem("无法识别分片地址。") }
        try check(url)
        return url
    }

    // Expand once, at the declaration's scope. A variant inherits only names
    // explicitly imported from its parent. Bound expansion on remote input.
    private static func expand(_ rows: inout [String], base: URL, parent: [String: String]) throws -> [String: String] {
        let query = URLComponents(url: base, resolvingAgainstBaseURL: true)?.queryItems ?? []
        let invalid = HLSProblem("播放列表变量缺失或无效，请从主播放列表重新解析。")
        var vars = [String: String]()
        var total = 0
        for index in rows.indices {
            let line = rows[index]
            if line.hasPrefix("#EXT-X-DEFINE:") {
                let a = attrs(line)
                let keys = ["NAME", "IMPORT", "QUERYPARAM"].compactMap { a[$0] }
                guard keys.count == 1, let key = keys.first, vars[key] == nil,
                    key.range(of: #"^[a-zA-Z0-9_-]{1,512}$"#, options: .regularExpression) != nil,
                    vars.count < 1024
                else { throw invalid }
                let value: String?
                if a["NAME"] != nil {
                    value = a["VALUE"]
                } else if a["IMPORT"] != nil {
                    value = parent[key]
                } else {
                    value = query.first(where: { $0.name == key })?.value
                }
                guard let value, value.utf8.count <= 32_768, !value.contains("\""),
                    !value.contains(where: \.isNewline)
                else { throw invalid }
                vars[key] = value
                continue
            }
            guard !line.hasPrefix("#") || line.hasPrefix("#EXT-X-") else { continue }
            guard line.contains("{$") else { continue }
            var input = line[...]
            var output = ""
            while let open = input.range(of: "{$") {
                output += input[..<open.lowerBound]
                input = input[open.upperBound...]
                guard let end = input.firstIndex(of: "}"), let value = vars[String(input[..<end])] else {
                    throw invalid
                }
                output += value
                input = input[input.index(after: end)...]
                if output.utf8.count > 65_536 { throw invalid }
            }
            output += input
            total += output.utf8.count
            guard total <= 24 * 1024 * 1024 else { throw HLSProblem("展开后的播放列表过大。") }
            rows[index] = output
        }
        return vars
    }

    init(data: Data, base: URL, importing parent: [String: String]) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw HLSProblem("播放列表编码错误。") }
        let clean = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        var rows = clean.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter {
            !$0.isEmpty
        }
        guard rows.first == "#EXTM3U" else { throw HLSProblem("未找到有效的 HLS 播放列表，请检查链接是否过期。") }
        self.base = base
        variables =
            clean.contains("#EXT-X-DEFINE:") || clean.contains("{$")
            ? try Self.expand(&rows, base: base, parent: parent) : [:]
        lines = rows
        var groups = [String: [[String: String]]]()
        for row in rows {
            if row.hasPrefix("#EXT-X-KEY:") || row.hasPrefix("#EXT-X-SESSION-KEY:") {
                if Self.attrs(row)["METHOD"] != "NONE" { throw HLSProblem("此媒体已加密，仅支持未加密的 HLS 流。") }
            }
            if row.hasPrefix("#EXT-X-MEDIA:") {
                let a = Self.attrs(row)
                if a["TYPE"] == "AUDIO", let id = a["GROUP-ID"] {
                    if a["DEFAULT"] == "YES" {
                        groups[id, default: []].insert(a, at: 0)
                    } else {
                        groups[id, default: []].append(a)
                    }
                }
            }
        }
        var streams = [Option]()
        var next: [String: String]?
        var index = 0
        for row in rows {
            if row.hasPrefix("#EXT-X-STREAM-INF:") {
                next = Self.attrs(row)
                continue
            }
            guard !row.hasPrefix("#"), let a = next else { continue }
            next = nil
            let url = try Self.resolve(row, base: base)
            let bandwidth = max(0, Int(a["AVERAGE-BANDWIDTH"] ?? a["BANDWIDTH"] ?? "") ?? 0)
            let height = max(0, Int(a["RESOLUTION"]?.lowercased().split(separator: "x").last ?? "") ?? 0)
            let audios = a["AUDIO"].flatMap { groups[$0] } ?? [[:]]
            for (audioIndex, audio) in audios.enumerated() {
                let audioURL = try audio["URI"].map { try Self.resolve($0, base: base) }
                var tags = [String]()
                if height > 0 {
                    let fps = Double(a["FRAME-RATE"] ?? "") ?? 0
                    let suffix = fps >= 48 && fps < 1000 ? String(Int(fps.rounded())) : ""
                    tags.append("\(height)p" + suffix)
                    if let codecs = a["CODECS"]?.lowercased() {
                        if codecs.contains("hvc1") || codecs.contains("hev1") {
                            tags.append("HEVC")
                        } else if codecs.contains("av01") {
                            tags.append("AV1")
                        } else if codecs.contains("vp09") {
                            tags.append("VP9")
                        }
                    }
                }
                if bandwidth > 0 {
                    tags.append(
                        bandwidth >= 1_000_000
                            ? String(format: "%.1f Mbps", Double(bandwidth) / 1_000_000) : "\(bandwidth/1000) kbps")
                }
                if let lang = audio["NAME"] ?? audio["LANGUAGE"] { tags.append(lang) }
                if tags.isEmpty { tags.append("线路 \(index+1)") }
                let id = "\(index)-\(height)-\(bandwidth)-\(audioIndex)"
                let info = StreamVariant(
                    id: id, title: tags.joined(separator: " · "), bandwidth: bandwidth, height: height)
                streams.append(Option(info: info, url: url, audio: audioURL))
                guard streams.count <= 1024 else { throw HLSProblem("清晰度选项过多，无法解析。") }
            }
            index += 1
        }
        options = streams.sorted {
            if $0.info.height != $1.info.height { return $0.info.height > $1.info.height }
            return $0.info.bandwidth > $1.info.bandwidth
        }
    }

    func media() throws -> HLSMedia {
        var parts = [HLSPiece]()
        var nextRange: String?
        var previous: HLSPiece?
        var sequence: UInt64 = 0
        var duration = 0.0
        var length: Double?
        var initialized = false
        var ext: String?
        var marker = ""
        for row in lines {
            if row.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                sequence = UInt64(row.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? 0
            } else if row.hasPrefix("#EXT-X-PROGRAM-DATE-TIME:") {
                marker = row
            } else if row.hasPrefix("#EXT-X-BYTERANGE:") {
                nextRange = String(row.dropFirst("#EXT-X-BYTERANGE:".count))
            } else if row.hasPrefix("#EXTINF:") {
                let value = row.dropFirst(8).prefix(while: { $0 != "," }).trimmingCharacters(in: .whitespaces)
                guard let number = Double(value), number.isFinite, number >= 0, number < 864_000 else {
                    throw HLSProblem("无效的 HLS 分片时间。")
                }
                length = number
            } else if row.hasPrefix("#EXT-X-MAP:") {
                let a = Self.attrs(row)
                guard let uri = a["URI"] else { throw HLSProblem("缺少初始片段。") }
                let url = try Self.resolve(uri, base: base)
                let range = try a["BYTERANGE"].map { try HLSRange($0, previous: nil) }
                let piece = HLSPiece(url: url, range: range, key: "init")
                if !initialized {
                    parts.append(piece)
                    initialized = true
                } else if piece.digest != parts.first?.digest {
                    throw HLSProblem("暂不支持中途更换初始化片段的播放列表。")
                }
            } else if row == "#EXT-X-GAP" {
                throw HLSProblem("播放列表含不可用的分片，请稍后重新解析。")
            } else if !row.hasPrefix("#") {
                guard let seconds = length else { throw HLSProblem("缺少分片时长，请确认链接为 HLS 媒体列表。") }
                let url = try Self.resolve(row, base: base)
                let range = try nextRange.map {
                    try HLSRange($0, previous: previous?.url == url ? previous?.range : nil)
                }
                let part = HLSPiece(url: url, range: range, key: "\(sequence):\(seconds):\(marker)")
                if ext == nil { ext = url.pathExtension.lowercased() }
                guard parts.count < 150_000 else { throw HLSProblem("播放列表的分片数量过多。") }
                parts.append(part)
                duration += seconds
                sequence &+= 1
                length = nil
                previous = part
                nextRange = nil
            }
        }
        guard let ext, !parts.isEmpty else { throw HLSProblem("未找到可下载的完整分片。") }
        let type =
            ["m4a", "aac", "mp3", "ac3", "ec3"].contains(ext)
            ? ext : (initialized || ["mp4", "m4s", "m4v", "cmfv", "cmfa"].contains(ext) ? "mp4" : "ts")
        return HLSMedia(parts: parts, duration: duration, suggestedType: type)
    }
}

private final class HLSMeter: @unchecked Sendable {
    private let lock = NSLock()
    private let callback: (Int64, Int64, String?, [Double]) -> Void
    private let name: String
    private var counts: [Int64]
    private var fractions: [Double]
    private var buckets: [Double]
    private let scale: Double
    private let estimate: Double
    private var completed = 0.0
    private var received: Int64 = 0
    private var last: TimeInterval = -1

    init(count: Int, name: String, estimate: Double, callback: @escaping (Int64, Int64, String?, [Double]) -> Void) {
        self.callback = callback
        self.name = name
        self.estimate = estimate
        counts = Array(repeating: 0, count: count)
        fractions = Array(repeating: 0, count: count)
        let n = min(72, count)
        buckets = Array(repeating: 0, count: n)
        scale = Double(count) / Double(n)
    }
    func update(_ index: Int, bytes: Int64, length: Int64, done: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        received += bytes - counts[index]
        counts[index] = bytes
        let fraction = done ? 1.0 : (length > 0 ? min(0.995, Double(bytes) / Double(length)) : 0)
        let delta = fraction - fractions[index]
        completed += delta
        fractions[index] = fraction
        let bucket = index * buckets.count / counts.count
        let width = ceil(Double(bucket + 1) * scale) - ceil(Double(bucket) * scale)
        buckets[bucket] = min(1, max(0, buckets[bucket] + delta / max(1, width)))
        let now = ProcessInfo.processInfo.systemUptime
        guard now - last >= 0.12 else { return }
        last = now
        let expected = completed > 0.01 ? Double(received) * Double(counts.count) / max(0.01, completed) : estimate
        let total = expected > 0 ? max(received + 1, Int64(min(Double(Int64.max / 2), expected))) : 0
        callback(received, total, name, buckets)
    }
    func finish(name: String) {
        callback(received, received, name, Array(repeating: 1, count: buckets.count))
    }
}

// One serial delegate for a transfer, with concurrent HTTP requests. Media
// bytes are written as they arrive. Only the small UTF-8 manifests use RAM.
private final class HLSLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Reply {
        var url: URL
        var data = Data()
        var bytes: Int64 = 0
    }

    private final class Ticket: @unchecked Sendable {
        let task: URLSessionDataTask
        let range: HLSRange?
        let destination: URL?
        let report: (Int64, Int64) -> Void
        var handle: FileHandle?
        var expected: Int64 = -1
        var failure: Error?
        var reply: Reply
        var completion: CheckedContinuation<Reply, Error>?
        private let mutex = NSLock()
        private var stopped = false
        var cancelled: Bool { mutex.withLock { stopped } }
        init(
            _ task: URLSessionDataTask, url: URL, range: HLSRange?, destination: URL?,
            report: @escaping (Int64, Int64) -> Void
        ) {
            self.task = task
            self.range = range
            self.destination = destination
            self.report = report
            reply = Reply(url: url)
        }
        func cancel() {
            mutex.withLock { stopped = true }
            task.cancel()
        }
    }

    private let headers: [String: String]
    private let origin: URL
    private let limit: () -> Int64
    private let lock = NSLock()
    var webFetch: WebStreamFetch?
    private var flights = [Int: Ticket]()
    private var session: URLSession!
    private let playlistLimit: Int64 = 12 * 1024 * 1024
    private var credit = 0.0
    private var budgetTime: TimeInterval = 0

    init(origin: URL, headers: [String: String], connections: Int, limit: @escaping () -> Int64) {
        self.headers = headers
        self.origin = origin
        self.limit = limit
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 12 * 3600
        config.httpMaximumConnectionsPerHost = connections
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        StreamTransfer.configureSession?(config)
        let queue = OperationQueue()
        queue.name = "TideFetch.HLS"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }
    func close() { session.invalidateAndCancel() }

    func playlist(_ url: URL, importing parent: [String: String] = [:]) async throws -> HLSPlaylist {
        let reply = try await fetch(url, range: nil, to: nil, report: { _, _ in })
        return try HLSPlaylist(data: reply.data, base: reply.url, importing: parent)
    }

    private func sameOrigin(_ url: URL) -> Bool {
        url.host?.lowercased() == origin.host?.lowercased() && url.scheme == origin.scheme && url.port == origin.port
    }
    private func request(_ url: URL, range: HLSRange?) -> URLRequest {
        var request = URLRequest(url: url)
        for (key, value) in headers {
            let lower = key.lowercased()
            if ["range", "host", "content-length", "transfer-encoding", "connection", "accept-encoding"].contains(lower)
            {
                continue
            }
            guard sameOrigin(url) || ["user-agent", "accept", "accept-language", "origin", "referer"].contains(lower)
            else { continue }
            if key.contains(where: \.isNewline) || value.contains(where: \.isNewline) { continue }
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range { request.setValue(range.request, forHTTPHeaderField: "Range") }
        return request
    }

    func fetch(_ url: URL, range: HLSRange?, to file: URL?, report: @escaping (Int64, Int64) -> Void) async throws
        -> Reply
    {
        try HLSPlaylist.check(url)
        if let webFetch {
            try Task.checkCancellation()
            let result = try await webFetch(url, range?.request, file, report)
            try Task.checkCancellation()
            guard result.bytes > 0, range == nil || result.bytes == range?.length else {
                throw HLSProblem("网页分片不完整，请重试。")
            }
            return Reply(url: result.url, data: result.data, bytes: result.bytes)
        }
        for attempt in 0...3 {
            try Task.checkCancellation()
            let task = session.dataTask(with: request(url, range: range))
            let ticket = Ticket(task, url: url, range: range, destination: file, report: report)
            do {
                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        ticket.completion = continuation
                        lock.withLock { flights[task.taskIdentifier] = ticket }
                        // If cancellation completed before registration, don't
                        // rely on URLSession to send another delegate callback.
                        if ticket.cancelled {
                            let removed = lock.withLock { flights.removeValue(forKey: task.taskIdentifier) }
                            removed?.completion?.resume(throwing: URLError(.cancelled))
                        } else {
                            task.resume()
                        }
                    }
                } onCancel: {
                    ticket.cancel()
                }
            } catch {
                try Task.checkCancellation()
                let retryable: Bool
                if let problem = error as? HLSProblem {
                    retryable = problem.retry
                } else if let network = error as? URLError {
                    retryable = [
                        .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                        .notConnectedToInternet, .badServerResponse,
                    ].contains(network.code)
                } else {
                    retryable = false
                }
                if !retryable || attempt >= 3 {
                    if let network = error as? URLError {
                        throw HLSProblem("HLS 网络请求失败（\(network.errorCode)），请检查网络后重试。")
                    }
                    throw error
                }
                try await Task.sleep(nanoseconds: UInt64(350_000_000) << attempt)
            }
        }
        throw HLSProblem("分片下载失败。")
    }

    private func lookup(_ task: URLSessionTask) -> Ticket? { lock.withLock { flights[task.taskIdentifier] } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest proposed: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let ticket = lookup(task), let url = proposed.url, (try? HLSPlaylist.check(url)) != nil,
            !(response.url?.scheme == "https" && url.scheme == "http")
        else {
            completionHandler(nil)
            return
        }
        completionHandler(request(url, range: ticket.range))
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let ticket = lookup(dataTask), let http = response as? HTTPURLResponse,
            let url = response.url, !ticket.cancelled
        else {
            completionHandler(.cancel)
            return
        }
        do {
            guard (200...299).contains(http.statusCode) else {
                throw HLSProblem(
                    "HLS 请求返回 HTTP \(http.statusCode)，请检查链接或访问权限。",
                    retry: [408, 425, 429, 500, 502, 503, 504].contains(http.statusCode))
            }
            if let range = ticket.range {
                let value = http.value(forHTTPHeaderField: "Content-Range")?.lowercased() ?? ""
                guard http.statusCode == 206, value.hasPrefix("bytes \(range.start)-\(range.end)/")
                else { throw HLSProblem("服务器没有正确返回指定的媒体字节范围。") }
                ticket.expected = range.length
            } else {
                guard http.statusCode != 206 else { throw HLSProblem("服务器只返回了部分媒体内容。") }
                let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
                ticket.expected = encoding == "identity" ? http.expectedContentLength : -1
            }
            if let file = ticket.destination {
                let mime = http.mimeType?.lowercased() ?? ""
                guard
                    !["text/html", "application/json", "application/vnd.apple.mpegurl", "application/x-mpegurl"]
                        .contains(mime)
                else { throw HLSProblem("分片链接未返回媒体数据，可能已过期。") }
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                guard FileManager.default.createFile(atPath: file.path, contents: nil)
                else { throw HLSProblem("无法创建分片缓存，请检查磁盘空间。") }
                ticket.handle = try FileHandle(forWritingTo: file)
            } else if ticket.expected > playlistLimit {
                throw HLSProblem("播放列表过大，请确认输入的是 m3u8 地址。")
            }
            ticket.reply.url = url
            completionHandler(.allow)
        } catch {
            ticket.failure = error
            completionHandler(.cancel)
        }
    }

    private func regulate(_ count: Int, ticket: Ticket) {
        var pending = Double(count)
        var suspended = [URLSessionDataTask]()
        defer { for task in suspended where task.state == .suspended { task.resume() } }
        while pending > 0 && !ticket.cancelled {
            let rate = Double(limit())
            let now = ProcessInfo.processInfo.systemUptime
            guard rate > 0 else {
                credit = 0
                budgetTime = now
                return
            }
            credit = min(rate * 0.1, credit + rate * max(0, now - budgetTime))
            budgetTime = now
            let take = min(credit, pending)
            pending -= take
            credit -= take
            if pending <= 0 { return }
            if suspended.isEmpty {
                suspended = lock.withLock { flights.values.map(\.task).filter { $0.state == .running } }
                for task in suspended { task.suspend() }
            }
            Thread.sleep(forTimeInterval: min(0.05, pending / rate))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let ticket = lookup(dataTask), ticket.failure == nil, !ticket.cancelled else { return }
        do {
            if let handle = ticket.handle {
                regulate(data.count, ticket: ticket)
                guard !ticket.cancelled else { return }
                try handle.write(contentsOf: data)
            } else {
                guard ticket.reply.bytes + Int64(data.count) <= playlistLimit else { throw HLSProblem("HLS 播放列表过大。") }
                ticket.reply.data.append(data)
            }
            ticket.reply.bytes += Int64(data.count)
            ticket.report(ticket.reply.bytes, ticket.expected)
        } catch {
            ticket.failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let ticket = lock.withLock({ flights.removeValue(forKey: task.taskIdentifier) }),
            let continuation = ticket.completion
        else { return }
        do {
            try ticket.handle?.close()
            if ticket.cancelled { throw URLError(.cancelled) }
            if let issue = ticket.failure ?? error { throw issue }
            if ticket.reply.bytes <= 0 || (ticket.expected >= 0 && ticket.reply.bytes != ticket.expected) {
                throw HLSProblem("媒体内容不完整，重试后仍无法下载。", retry: true)
            }
            continuation.resume(returning: ticket.reply)
        } catch {
            continuation.resume(throwing: error)
        }
    }
}
