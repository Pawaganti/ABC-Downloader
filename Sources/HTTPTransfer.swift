import CryptoKit
import Darwin
import Foundation

/// A serial delegate owns the file, checkpoint and transfer graph. Network I/O
/// still runs concurrently. Instances are single-use, including after a pause.
final class HTTPTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let configLock = NSLock()
    private static var sessionSetup: ((URLSessionConfiguration) -> Void)?
    static var configureSession: ((URLSessionConfiguration) -> Void)? {
        get { configLock.withLock { sessionSetup } }
        set { configLock.withLock { sessionSetup = newValue } }
    }
    var onMetadata: ((String) -> Void)?
    /// Progressive media on a different origin can arrive in byte ranges.
    /// A response that requires the website's session stays in WebKit.
    enum WebsiteRequired: Error { case session, playlist }
    var capturedMedia = false

    private struct Slice: Codable {
        let start: Int64
        let end: Int64  // exclusive
        var next: Int64
    }

    private struct Checkpoint: Codable {
        let source: Data
        let length: Int64
        let validator: String
        var slices: [Slice]
    }

    private enum Purpose {
        case probe
        case stream
        case range(Int, Int64, Int64)  // index, start, end (exclusive)
    }

    private final class Flight {
        let task: URLSessionDataTask
        var purpose: Purpose
        var accepted = false
        let attempt: Int
        var redirects = 0

        init(_ task: URLSessionDataTask, _ purpose: Purpose, _ attempt: Int) {
            self.task = task
            self.purpose = purpose
            self.attempt = attempt
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private let url: URL
    private let staging: URL
    private let connections: Int
    private let headers: [String: String]
    private let limit: () -> Int64
    private let progress: (Int64, Int64, String?, [Double]) -> Void
    private let completion: (Result<URL, Error>) -> Void
    private let worker = DispatchQueue(label: "TideFetch.http", qos: .utility)
    private let stopLock = NSLock()
    private var stopFlag = false
    private var stopped: Bool { stopLock.withLock { stopFlag } }
    private var session: URLSession?
    private var finished = false
    private var epoch = 0
    private var flights: [Int: Flight] = [:]
    private var checkpoint: Checkpoint?
    private var activeSlices = Set<Int>()
    private var streamLength: Int64 = -1
    private var received: Int64 = 0
    private var displayName: String?
    private var lastReport: TimeInterval = 0
    private var lastSave: TimeInterval = 0
    private var fd: Int32 = -1
    private var credit: Double = 0
    private var budgetTime: TimeInterval = 0
    private var partial: URL { staging.appendingPathComponent("transfer.part") }
    private var manifest: URL { staging.appendingPathComponent("resume-v1.json") }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(
        url: URL, staging: URL, connections: Int, headers: [String: String],
        limit: @escaping () -> Int64,
        progress: @escaping (Int64, Int64, String?, [Double]) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        self.url = url
        self.staging = staging
        self.connections = min(32, max(1, connections))
        self.headers = headers
        self.limit = limit
        self.progress = progress
        self.completion = completion
    }

    func start() {
        worker.async { self.begin() }
    }

    func cancel() {
        stopLock.withLock { stopFlag = true }
        worker.async { self.finish(.failure(URLError(.cancelled))) }
    }

    private func begin() {
        guard !finished, session == nil else { return }
        if stopped { return finish(.failure(URLError(.cancelled))) }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
            url.user == nil, url.password == nil,
            staging.isFileURL
        else { return finish(.failure(Failure("仅支持 HTTP 和 HTTPS 链接。"))) }
        do {
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            fd = Darwin.open(partial.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw diskError() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                info.st_nlink == 1
            else { throw Failure("临时文件不可用，请更换保存位置。") }
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.urlCredentialStorage = nil
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.httpMaximumConnectionsPerHost = connections
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 7 * 24 * 60 * 60
            Self.configureSession?(config)
            let delegate = OperationQueue()
            delegate.name = "TideFetch.HTTPTransfer"
            delegate.maxConcurrentOperationCount = 1
            delegate.underlyingQueue = worker
            session = URLSession(configuration: config, delegate: self, delegateQueue: delegate)
            enqueue(.probe)
        } catch { finish(.failure(error)) }
    }

    private func diskError() -> Error {
        let code = errno
        switch code {
        case ENOSPC, EDQUOT: return Failure("磁盘可用空间不足，请清理空间后重试。")
        case EACCES, EPERM, EROFS: return Failure("没有写入权限，请检查保存位置。")
        default: return Failure("写入临时文件失败（系统错误 \(code)）。")
        }
    }

    private func setTransferHeaders(_ purpose: Purpose, on request: inout URLRequest) {
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(nil, forHTTPHeaderField: "If-Range")
        request.setValue(nil, forHTTPHeaderField: "Range")
        switch purpose {
        case .probe: request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        case .stream: break
        case .range(_, let start, let end):
            request.setValue("bytes=\(start)-\(end - 1)", forHTTPHeaderField: "Range")
            if let marker = checkpoint?.validator, !marker.isEmpty {
                request.setValue(marker, forHTTPHeaderField: "If-Range")
            }
        }
    }

    private func enqueue(_ purpose: Purpose, attempt: Int = 0) {
        guard !finished, !stopped, let session else { return }
        var request = URLRequest(url: url)
        for (key, value) in headers {
            guard key.range(of: #"^[!#$%&'*+.^_`|~0-9a-zA-Z-]+$"#, options: .regularExpression) != nil,
                key.rangeOfCharacter(from: .controlCharacters) == nil,
                value.rangeOfCharacter(from: .controlCharacters) == nil,
                ![
                    "host", "content-length", "transfer-encoding", "connection", "proxy-authorization",
                    "range", "if-range", "accept-encoding",
                ].contains(key.lowercased())
            else { continue }
            request.setValue(value, forHTTPHeaderField: key)
        }
        setTransferHeaders(purpose, on: &request)
        let task = session.dataTask(with: request)
        flights[task.taskIdentifier] = Flight(task, purpose, attempt)
        task.resume()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let flight = flights[task.taskIdentifier], !stopped, !finished,
            let target = newRequest.url, ["http", "https"].contains(target.scheme?.lowercased() ?? ""),
            target.host != nil, target.user == nil, target.password == nil, flight.redirects < 10
        else { return completionHandler(nil) }
        flight.redirects += 1
        var redirect = newRequest
        let sameOrigin =
            target.host?.lowercased() == response.url?.host?.lowercased()
            && target.scheme?.lowercased() == response.url?.scheme?.lowercased() && target.port == response.url?.port
        if !sameOrigin {
            let safe = Set(["accept", "accept-language", "user-agent"])
            for key in (redirect.allHTTPHeaderFields ?? [:]).keys where !safe.contains(key.lowercased()) {
                redirect.setValue(nil, forHTTPHeaderField: key)
            }
        }
        setTransferHeaders(flight.purpose, on: &redirect)
        completionHandler(redirect)
    }

    private static func validator(_ response: HTTPURLResponse) -> String {
        if let tag = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespaces),
            tag.hasPrefix("\""), tag.hasSuffix("\"")
        {
            return tag
        }
        return response.value(forHTTPHeaderField: "Last-Modified")?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    private static func contentRange(_ response: HTTPURLResponse) -> (start: Int64, end: Int64, length: Int64)? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range")?.lowercased(),
            header.hasPrefix("bytes ")
        else { return nil }
        let parts = header.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let length = Int64(parts[1]), length > 0 else { return nil }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), let last = Int64(bounds[1]),
            start >= 0, last >= start, last < length
        else { return nil }
        return (start, last + 1, length)
    }

    /// Prefer RFC 5987 filenames. A server-provided name never determines a
    /// staging path; callers receive only a single safe filename component.
    private static func filename(_ response: HTTPURLResponse) -> String? {
        let disposition = response.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        var plain: String?
        var extended: String?
        if let regex = try? NSRegularExpression(
            pattern: #"(?i)(?:^|;)\s*(filename\*?)\s*=\s*("(?:[^"\\]|\\.)*"|[^;]*)"#)
        {
            let string = disposition as NSString
            for match in regex.matches(in: disposition, range: NSRange(location: 0, length: string.length)) {
                var value = string.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                    value = String(value.dropFirst().dropLast())
                        .replacingOccurrences(of: "\\\"", with: "\"")
                        .replacingOccurrences(of: "\\\\", with: "\\")
                }
                if string.substring(with: match.range(at: 1)).hasSuffix("*") {
                    let parts = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                    if parts.count == 3 { extended = String(parts[2]).removingPercentEncoding }
                } else {
                    plain = value
                }
            }
        }
        let stripped = CharacterSet.controlCharacters.union(
            CharacterSet(charactersIn: "\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
        for candidate in [extended, plain, response.url?.lastPathComponent, response.suggestedFilename].compactMap({
            $0
        }) {
            guard let leaf = candidate.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
            var result = String(leaf).components(separatedBy: stripped).joined()
                .replacingOccurrences(of: ":", with: "_").trimmingCharacters(in: .whitespacesAndNewlines)
            result = String(result.drop(while: { $0 == "." }))
            if result.isEmpty || result == "Unknown" { continue }
            if result.utf8.count > 240 {
                let ext = (result as NSString).pathExtension
                let suffix = !ext.isEmpty && ext.utf8.count < 32 ? "." + ext : ""
                var short = ""
                for c in result {
                    if short.utf8.count + String(c).utf8.count + suffix.utf8.count > 240 { break }
                    short.append(c)
                }
                result = short + suffix
            }
            if !result.isEmpty { return result }
        }
        return nil
    }

    private func note(_ response: HTTPURLResponse) {
        displayName = Self.filename(response) ?? displayName
        if let type = response.mimeType, !type.isEmpty { onMetadata?(type) }
    }

    private func invalidateFlights() {
        epoch += 1
        let old = flights
        flights.removeAll()
        activeSlices.removeAll()
        for entry in old.values { entry.task.cancel() }
    }

    private func discardCheckpoint() throws {
        checkpoint = nil
        if Darwin.unlink(manifest.path) != 0 && errno != ENOENT { throw diskError() }
        guard ftruncate(fd, 0) == 0 else { throw diskError() }
        received = 0
    }

    private func fallback() {
        invalidateFlights()
        // Keep a usable checkpoint until the server accepts the replacement
        // whole-file request, including when a CDN rejects Range on retry.
        enqueue(.stream)
    }

    private func setupRanges(length: Int64, validator: String) throws {
        let source = Data(SHA256.hash(data: Data(url.absoluteString.utf8)))
        let bytes = lseek(fd, 0, SEEK_END)
        let fileSize = (try? manifest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if !validator.isEmpty, bytes >= 0, bytes <= length, fileSize > 0, fileSize < 65536,
            let data = try? Data(contentsOf: manifest),
            let saved = try? JSONDecoder().decode(Checkpoint.self, from: data),
            saved.source == source, saved.length == length, saved.validator == validator,
            !saved.slices.isEmpty, saved.slices.count <= 32, saved.slices.last?.end == length
        {
            var cursor: Int64 = 0
            var valid = true
            for slice in saved.slices {
                guard slice.start == cursor, slice.end > cursor, slice.end <= length,
                    slice.next >= cursor, slice.next <= slice.end,
                    slice.next == cursor || slice.next <= bytes
                else {
                    valid = false
                    break
                }
                cursor = slice.end
            }
            if valid { checkpoint = saved }
        }
        if checkpoint == nil {
            try discardCheckpoint()
            let count = min(Int64(connections), 1 + (length - 1) / (128 * 1024))
            let size = length / count
            let slices = (0..<count).map { i in
                Slice(start: i * size, end: i == count - 1 ? length : (i + 1) * size, next: i * size)
            }
            checkpoint = Checkpoint(source: source, length: length, validator: validator, slices: slices)
        }
        received = checkpoint?.slices.reduce(Int64(0)) { $0 + ($1.next - $1.start) } ?? 0
        try save()
        report(force: true)
        fillSlots()
    }

    private func fillSlots() {
        guard let record = checkpoint, !finished, !stopped else { return }
        if received == record.length, activeSlices.isEmpty {
            finish(.success(partial))
            return
        }
        for (i, slice) in record.slices.enumerated()
        where activeSlices.count < connections
            && slice.next < slice.end && !activeSlices.contains(i)
        {
            activeSlices.insert(i)
            enqueue(.range(i, slice.next, slice.end))
        }
    }

    private func save() throws {
        guard let record = checkpoint, fd >= 0, !record.validator.isEmpty else { return }
        guard fsync(fd) == 0 else { throw diskError() }
        let data = try JSONEncoder().encode(record)
        try data.write(to: manifest, options: .atomic)
        lastSave = now
    }

    private func report(force: Bool = false) {
        let timestamp = now
        guard force || timestamp - lastReport >= 0.12 else { return }
        lastReport = timestamp
        if let state = checkpoint {
            progress(
                received, state.length, displayName,
                state.slices.map {
                    Double($0.next - $0.start) / Double($0.end - $0.start)
                })
        } else {
            progress(
                received, max(streamLength, 0), displayName,
                [streamLength > 0 ? Double(received) / Double(streamLength) : 0])
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !stopped, !finished, let flight = flights[dataTask.taskIdentifier],
            let http = response as? HTTPURLResponse
        else { return completionHandler(.cancel) }
        let status = http.statusCode
        if capturedMedia {
            let type = http.mimeType?.lowercased() ?? ""
            if type.contains("html") || type.contains("javascript") || type.contains("json")
                || type.contains("mpegurl") || type.contains("dash+xml")
                || status == 401 || status == 403
            {
                completionHandler(.cancel)
                let playlist = (200...299).contains(status) && type.contains("mpegurl")
                return finish(.failure(playlist ? WebsiteRequired.playlist : WebsiteRequired.session))
            }
            if status == 204 || (status == 416 && http.value(forHTTPHeaderField: "Content-Range") == "bytes */0") {
                completionHandler(.cancel)
                return finish(.failure(Failure("播放器没有返回媒体内容，请重新采集。")))
            }
        }
        let encoded =
            !(["identity", ""].contains(http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? ""))
        do {
            if status == 416, http.value(forHTTPHeaderField: "Content-Range")?.lowercased() == "bytes */0",
                case .probe = flight.purpose
            {
                try discardCheckpoint()
                completionHandler(.cancel)
                note(http)
                streamLength = 0
                finish(.success(partial))
                return
            }
            if case .probe = flight.purpose, [400, 403, 405, 416, 501].contains(status) {
                completionHandler(.cancel)
                return fallback()
            }
            if case .range(let i, let start, let end) = flight.purpose,
                [200, 206, 412, 416].contains(status)
            {
                let marker = Self.validator(http)
                guard status == 206, !encoded, let result = Self.contentRange(http),
                    result.start == start, result.end == end, result.length == checkpoint?.length,
                    checkpoint?.slices[i].next == start,
                    marker.isEmpty || checkpoint?.validator == "" || marker == checkpoint?.validator
                else {
                    completionHandler(.cancel)
                    return fallback()
                }
                flight.accepted = true
                return completionHandler(.allow)
            }
            guard [200, 204, 206].contains(status) else {
                completionHandler(.cancel)
                flights.removeValue(forKey: dataTask.taskIdentifier)
                let error = Self.statusError(status)
                if [408, 425, 429, 500, 502, 503, 504].contains(status) {
                    let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0
                    retry(flight, error: error, after: wait)
                } else {
                    finish(.failure(error))
                }
                return
            }
            switch flight.purpose {
            case .probe where status == 206:
                completionHandler(.cancel)
                flights.removeValue(forKey: dataTask.taskIdentifier)
                guard let result = Self.contentRange(http), result.start == 0, !encoded else { return fallback() }
                note(http)
                try setupRanges(length: result.length, validator: Self.validator(http))
            case .probe, .stream:
                if status == 206 {
                    guard let result = Self.contentRange(http), result.start == 0, result.end == result.length else {
                        completionHandler(.cancel)
                        return finish(.failure(Failure("服务器只返回部分文件，请更换下载链接。")))
                    }
                }
                try discardCheckpoint()
                note(http)
                streamLength = status == 204 ? 0 : (encoded ? -1 : http.expectedContentLength)
                flight.purpose = .stream
                flight.accepted = true
                report(force: true)
                completionHandler(.allow)
            case .range:
                completionHandler(.cancel)
                fallback()
            }
        } catch {
            if !flight.accepted, flights[dataTask.taskIdentifier] != nil { completionHandler(.cancel) }
            finish(.failure(error))
        }
    }

    private static func statusError(_ code: Int) -> Error {
        let description: String
        switch code {
        case 401: description = "需要网站认证，请在来源网页确认登录。"
        case 403: description = "服务器拒绝下载，请检查链接有效期与访问权限。"
        case 404, 410: description = "文件不存在或已移除。"
        case 429: description = "请求过于频繁，请稍后重试或减少连接数。"
        case 300...399: description = "重定向失败，请检查下载链接。"
        case 500...599: description = "服务器暂时无法处理请求。"
        default: description = "服务器返回了未预期的状态。"
        }
        return Failure("HTTP \(code) · \(description)")
    }

    private func retry(_ flight: Flight, error: Error, after: Double = 0) {
        guard !stopped, !finished else { return }
        guard flight.attempt < 3 else { return finish(.failure(error)) }
        var purpose = flight.purpose
        if case .range(let i, let start, let end) = purpose, let record = checkpoint {
            var next = record.slices[i].next
            if record.validator.isEmpty || next == end {
                received -= next - start
                checkpoint?.slices[i].next = start
                next = start
            }
            purpose = .range(i, next, end)
        }
        let next = purpose
        let expectedEpoch = epoch
        let delay = max(pow(2.0, Double(flight.attempt)) * 0.6, min(60, after.isFinite ? after : 0))
        worker.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.epoch == expectedEpoch else { return }
            self.enqueue(next, attempt: flight.attempt + 1)
        }
    }

    /// Throttle only this transfer's own serial I/O queue. Suspension bounds
    /// buffered network data. Recheck the setting frequently while throttled.
    private func throttle(_ bytes: Int) {
        var pending = Double(bytes)
        var suspended = [URLSessionDataTask]()
        defer { for task in suspended { task.resume() } }
        while pending > 0, !stopped {
            let rate = Double(limit())
            let t = now
            if rate <= 0 {
                budgetTime = t
                credit = 0
                return
            }
            if budgetTime == 0 { budgetTime = t }
            credit = min(rate * 0.3, credit + rate * max(0, t - budgetTime))
            budgetTime = t
            let used = min(credit, pending)
            credit -= used
            pending -= used
            if pending < 0.5 { return }
            if suspended.isEmpty {
                for flight in flights.values where flight.task.state == .running {
                    flight.task.suspend()
                    suspended.append(flight.task)
                }
            }
            Thread.sleep(forTimeInterval: min(0.05, pending / rate))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished, !stopped, let flight = flights[dataTask.taskIdentifier], flight.accepted, !data.isEmpty else {
            return
        }
        var offset: Int64
        let end: Int64
        switch flight.purpose {
        case .probe: return
        case .stream:
            offset = received
            end = streamLength >= 0 ? streamLength : Int64.max
        case .range(let i, _, let upper):
            guard let slice = checkpoint?.slices[i] else { return }
            offset = slice.next
            end = upper
        }
        guard Int64(data.count) <= end - offset else {
            return finish(.failure(Failure("服务器返回的文件大小不一致，已停止写入。")))
        }
        do {
            try data.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                var cursor = 0
                while cursor < buffer.count, !stopped {
                    let rate = limit()
                    let block = rate > 0 ? max(1, min(128 * 1024, Int(rate / 10))) : buffer.count
                    let count = min(block, buffer.count - cursor)
                    if rate > 0 { throttle(count) }
                    if stopped { return }
                    let n = pwrite(fd, base.advanced(by: cursor), count, offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw diskError() }
                    cursor += n
                    offset += Int64(n)
                    received += Int64(n)
                    if case .range(let i, _, _) = flight.purpose { checkpoint?.slices[i].next = offset }
                    if now - lastSave >= 1.5 { try save() }
                    report()
                }
            }
        } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished, !stopped, let flight = flights.removeValue(forKey: task.taskIdentifier) else { return }
        if let error {
            let code = (error as NSError).code
            if [
                NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet,
                NSURLErrorBadServerResponse, NSURLErrorCannotParseResponse,
            ].contains(code) {
                retry(flight, error: Failure("网络连接中断，多次重试后仍未完成。\(error.localizedDescription)"))
            } else {
                finish(.failure(Failure("连接失败。\(error.localizedDescription)")))
            }
            return
        }
        guard flight.accepted else { return finish(.failure(Failure("未收到有效的 HTTP 响应。"))) }
        let incomplete = Failure("文件传输不完整，请重试。")
        switch flight.purpose {
        case .probe: finish(.failure(incomplete))
        case .stream:
            if streamLength >= 0, received != streamLength { return retry(flight, error: incomplete) }
            streamLength = received
            finish(.success(partial))
        case .range(let i, _, let end):
            guard checkpoint?.slices[i].next == end else { return retry(flight, error: incomplete) }
            activeSlices.remove(i)
            fillSlots()
        }
    }

    private func validateMedia() -> Bool {
        guard received > 0 else { return false }
        var bytes = [UInt8](repeating: 0, count: 1024)
        let n = pread(fd, &bytes, bytes.count, 0)
        guard n > 0 else { return false }
        let first = Data(bytes.prefix(n))
        let text = String(decoding: first, as: UTF8.self).lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
        if ["<", "{", "[", "#extm3u", "access denied", "forbidden"].contains(where: text.hasPrefix) { return false }
        if ["mp4", "mov", "m4v", "m4a"].contains(url.pathExtension.lowercased()) {
            guard n >= 8 else { return false }
            let box = String(decoding: first[4..<8], as: UTF8.self)
            return ["ftyp", "moov", "mdat", "wide", "free", "skip"].contains(box)
        }
        return true
    }

    private func finish(_ result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        invalidateFlights()
        session?.invalidateAndCancel()
        session = nil
        var output = stopped ? Result<URL, Error>.failure(URLError(.cancelled)) : result
        if fd >= 0 {
            switch output {
            case .success:
                if ftruncate(fd, received) != 0 || fsync(fd) != 0 {
                    output = .failure(diskError())
                } else if capturedMedia && !validateMedia() {
                    try? FileManager.default.removeItem(at: manifest)
                    output = .failure(Failure("分段结果未通过媒体格式检查，请从播放器重新采集。"))
                } else {
                    try? FileManager.default.removeItem(at: manifest)
                    report(force: true)
                }
            case .failure:
                try? save()
                if checkpoint != nil || streamLength >= 0 || received > 0 { report(force: true) }
            }
            Darwin.close(fd)
            fd = -1
        }
        completion(output)
    }
}
