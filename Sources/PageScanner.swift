import CoreFoundation
import Darwin
import Foundation

/// A deliberately passive page scanner. No WebView, script execution, account
/// state, subresource loads or third-party parsing service is involved.
enum PageScanner {
    private static let maxPages = 40
    private static let maxPageBytes = 2 * 1024 * 1024
    private static let maxTotalBytes = 32 * 1024 * 1024
    private static let maxResults = 10_000
    private static let documents: Set<String> = ["", "html", "htm", "xhtml", "shtml", "php", "jsp", "asp", "aspx"]
    private static let media: Set<String> = [
        "m3u8", "mpd", "mp4", "mov", "mkv", "avi", "m4v", "webm", "flv", "ts", "mp3", "ogg", "m4a", "aac", "flac",
        "wav",
        "jpg", "jpeg", "png", "webp", "gif", "avif", "svg", "pdf", "zip", "dmg", "rar", "7z", "gz", "tar", "pkg",
    ]

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    static func scan(
        url: URL, depth: Int, extensions: String,
        progress: @escaping (Int, Int) -> Void
    ) async throws -> [URL] {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: Navigation(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await collect(url: url, depth: depth, extensions: extensions, progress: progress) { page in
            try await load(page, using: session)
        }
    }

    /// Injectable at the document boundary for tests with entirely offline HTML.
    static func collect(
        url: URL, depth: Int, extensions: String, progress: @escaping (Int, Int) -> Void,
        load: (URL) async throws -> (URL, String)
    ) async throws -> [URL] {
        guard let root = target(url.absoluteString, relativeTo: url) else {
            throw Problem("请输入公开的 HTTP 或 HTTPS 网页地址。")
        }
        let filters = Set(
            extensions.lowercased().split { $0.isWhitespace || ",，、;；".contains($0) }
                .map { String($0.drop(while: { $0 == "." || $0 == "*" })) }.filter { !$0.isEmpty })
        let levels = min(3, max(0, depth))
        var pending = [(root, 0)]
        var queued = Set([root])
        var seen = Set<URL>()
        var found = [URL]()
        var index = 0
        var pages = 0
        var totalBytes = 0
        while index < pending.count && totalBytes < maxTotalBytes && found.count < maxResults {
            try Task.checkCancellation()
            let (url, level) = pending[index]
            index += 1
            let contents: (URL, String)
            do { contents = try await load(url) } catch {
                try Task.checkCancellation()
                if index == 1 { throw error }
                continue  // An inaccessible child does not discard earlier results.
            }
            try Task.checkCancellation()
            let (resolved, html) = contents
            guard sameOrigin(root, resolved), acceptable(resolved) else {
                if index == 1 { throw Problem("页面重定向到了其他站点，请直接输入目标页面的地址。") }
                continue
            }
            queued.insert(resolved)
            totalBytes += html.utf8.count
            var parsed = Parser(html: html, requested: filters)
            try parsed.read()
            let base = parsed.base.flatMap { target($0, relativeTo: resolved) } ?? resolved
            for (i, entry) in parsed.links.enumerated() {
                if i.isMultiple(of: 128) { try Task.checkCancellation() }
                guard let link = target(entry.text, relativeTo: base), link != resolved else { continue }
                let ext = link.pathExtension.lowercased()
                if entry.follow && !parsed.noFollow && level < levels && pending.count < maxPages
                    && documents.contains(ext) && sameOrigin(link, root) && queued.insert(link).inserted
                {
                    pending.append((link, level + 1))
                }
                if (filters.isEmpty || filters.contains(ext)) && seen.insert(link).inserted {
                    found.append(link)
                    if found.count >= maxResults { break }
                }
            }
            pages += 1
            progress(pages, found.count)
        }
        try Task.checkCancellation()
        return found
    }

    private static func target(_ text: String, relativeTo base: URL) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 16384, value.first != "#",
            !value.contains("\\"), value.rangeOfCharacter(from: .controlCharacters) == nil,
            let url = URL(string: value, relativeTo: base)?.absoluteURL, acceptable(url),
            var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        else { return nil }
        components.fragment = nil
        return components.url
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ u: URL) -> Int { u.port ?? (u.scheme?.lowercased() == "https" ? 443 : 80) }
        return a.scheme?.lowercased() == b.scheme?.lowercased()
            && a.host?.lowercased() == b.host?.lowercased() && port(a) == port(b)
    }

    private static func host(_ url: URL) -> String {
        (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    private static func acceptable(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
            url.user == nil, url.password == nil
        else { return false }
        let name = host(url)
        guard !name.isEmpty, !name.contains("%"), !name.hasSuffix(".") else { return false }
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_aton(name, &v4) == 1 { return external(v4) }
        if inet_pton(AF_INET6, name, &v6) == 1 { return external(v6) }
        return name.contains(".") && !name.contains(":")
            && ![".localhost", ".local", ".internal", ".lan", ".home.arpa", ".onion"].contains { name.hasSuffix($0) }
    }

    private static func external(_ address: in_addr) -> Bool {
        let ip = UInt32(bigEndian: address.s_addr)
        switch ip >> 24 {
        case 0, 10, 127, 224...255: return false
        default: break
        }
        switch ip >> 16 {
        case 0xa9fe, 0xc0a8, 0xac10...0xac1f, 0x6440...0x647f, 0xc612, 0xc613: return false
        default: break
        }
        return ![0xc00000, 0xc00002, 0xc05863, 0xc63364, 0xcb0071].contains(ip >> 8)
    }

    private static func external(_ address: in6_addr) -> Bool {
        withUnsafeBytes(of: address) { octets in
            guard octets[0] & 0xe0 == 0x20 else { return false }
            if octets[0] == 0x20 && octets[1] == 0x02 { return false }
            if octets[0] == 0x20 && octets[1] == 0x01 {
                if octets[2] == 0 && octets[3] == 0 { return false }
                if octets[2] == 0x0d && octets[3] == 0xb8 { return false }
            }
            return true
        }
    }

    /// Login and proxy challenges are never answered with stored credentials.
    private final class Navigation: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let origin = task.originalRequest?.url, let next = newRequest.url,
                acceptable(next), sameOrigin(origin, next)
            else { return completionHandler(nil) }
            completionHandler(newRequest)
        }
    }

    /// Preflight each page's host. Treat mixed public/private answers as private.
    /// A deadline and cancellation release the caller even if DNS stalls.
    private final class Lookup: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: Bool?
        private var waiting: CheckedContinuation<Bool, Never>?

        private func finish(_ value: Bool) {
            lock.lock()
            guard answer == nil else {
                lock.unlock()
                return
            }
            answer = value
            let waiter = waiting
            waiting = nil
            lock.unlock()
            waiter?.resume(returning: value)
        }

        func check(_ host: String) async -> Bool {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    lock.lock()
                    if let value = answer {
                        lock.unlock()
                        continuation.resume(returning: value)
                        return
                    }
                    waiting = continuation
                    lock.unlock()
                    let queue = DispatchQueue.global(qos: .utility)
                    queue.asyncAfter(deadline: .now() + 6) { self.finish(false) }
                    queue.async {
                        var records: UnsafeMutablePointer<addrinfo>?
                        var hints = addrinfo()
                        hints.ai_socktype = SOCK_STREAM
                        guard getaddrinfo(host, nil, &hints, &records) == 0, let first = records else {
                            self.finish(false)
                            return
                        }
                        defer { freeaddrinfo(first) }
                        var cursor = records
                        while let record = cursor?.pointee {
                            guard let raw = record.ai_addr else { return self.finish(false) }
                            let ip = UnsafeRawPointer(raw)
                            if record.ai_family == AF_INET {
                                guard external(ip.load(as: sockaddr_in.self).sin_addr) else {
                                    return self.finish(false)
                                }
                            } else if record.ai_family == AF_INET6 {
                                guard external(ip.load(as: sockaddr_in6.self).sin6_addr) else {
                                    return self.finish(false)
                                }
                            } else {
                                return self.finish(false)
                            }
                            cursor = record.ai_next
                        }
                        self.finish(true)
                    }
                }
            } onCancel: {
                self.finish(false)
            }
        }
    }

    private static func load(_ page: URL, using session: URLSession) async throws -> (URL, String) {
        guard await Lookup().check(host(page)) else {
            try Task.checkCancellation()
            throw Problem("无法解析公开网页地址，或该地址属于本地网络。")
        }
        var request = URLRequest(url: page)
        request.setValue("text/html, application/xhtml+xml, text/plain;q=0.5", forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, let final = response.url, sameOrigin(page, final) else {
            throw Problem("无法读取网页。")
        }
        guard (200..<300).contains(http.statusCode) else {
            if (300..<400).contains(http.statusCode) { throw Problem("网页跳转到了其他站点，请直接输入目标页地址。") }
            throw Problem("网页无法访问，HTTP \(http.statusCode)。")
        }
        guard ["text/html", "application/xhtml+xml", "text/plain", ""].contains(response.mimeType?.lowercased() ?? "")
        else {
            throw Problem("这里需要输入网页地址。文件直链可直接新建下载。")
        }
        let oversized = Problem("网页超过 2 MB，请选择内容较少的页面。")
        guard response.expectedContentLength <= maxPageBytes else { throw oversized }
        let bytes = try await withTaskCancellationHandler {
            var result = Data()
            for try await byte in stream {
                if result.count.isMultiple(of: 4096) { try Task.checkCancellation() }
                if result.count >= maxPageBytes { throw oversized }
                result.append(byte)
            }
            return result
        } onCancel: {
            stream.task.cancel()
        }
        if let name = response.textEncodingName {
            let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if encoding != kCFStringEncodingInvalidId,
                let text = String(
                    data: bytes,
                    encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
            {
                return (final, text)
            }
        }
        return (final, String(decoding: bytes, as: UTF8.self))
    }

    /// Lightweight HTML lexical scan. Does not invoke a DOM, resolve external
    /// entities, load stylesheets or execute scripts. Only URL-shaped strings
    /// are collected from script and prose text.
    private struct Parser {
        let bytes: [UInt8]
        let requested: Set<String>
        var base: String?
        var noFollow = false
        var links: [(text: String, follow: Bool)] = []
        var cursor = 0

        init(html: String, requested: Set<String>) {
            self.bytes = Array(html.utf8)
            self.requested = requested
        }

        private func string(_ start: Int, _ end: Int) -> String {
            String(decoding: bytes[start..<end], as: UTF8.self)
        }

        private func decode(_ value: String) -> String {
            guard value.contains("&"), let decoded = CFXMLCreateStringByUnescapingEntities(nil, value as CFString, nil)
            else { return value }
            return decoded as String
        }

        private mutating func add(_ text: String, follow: Bool = false) {
            guard !text.isEmpty, text.utf8.count <= 16384, links.count < 25_000 else { return }
            links.append((decode(text), follow))
        }

        private mutating func plain(_ value: String) throws {
            guard value.contains(".") else { return }
            let prepared = value.replacingOccurrences(of: "\\/", with: "/")
                .replacingOccurrences(of: "\\u002F", with: "/")
                .replacingOccurrences(of: "\\u002f", with: "/")
                .replacingOccurrences(of: "\\u0026", with: "&")
            let stops = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'\u{60}()[]{}"))
            let tokens = prepared.unicodeScalars.split(whereSeparator: { stops.contains($0) })
            for (index, part) in tokens.enumerated() {
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                guard part.count <= 16384, part.contains(".") else { continue }
                let candidate = String(part).trimmingCharacters(in: CharacterSet(charactersIn: ",;:，。；"))
                let path = candidate.prefix(while: { $0 != "?" && $0 != "#" })
                guard let dot = path.lastIndex(of: ".") else { continue }
                let ext = String(path[path.index(after: dot)...]).lowercased()
                if media.contains(ext) || requested.contains(ext) { add(candidate) }
            }
        }

        private mutating func apply(_ tag: String, _ attrs: [String: String]) {
            if tag == "base" {
                if base == nil, let href = attrs["href"] { base = decode(href) }
                return
            }
            let follow =
                (tag == "a" || tag == "area") && attrs["download"] == nil
                && !(attrs["rel"] ?? "").lowercased().contains("nofollow")
            for key in [
                "href", "src", "data-src", "data-href", "data-url", "data-original", "data-lazy-src",
                "data-video-src", "data-file", "poster", "data-m3u8", "data-stream", "xlink:href",
            ] {
                if let value = attrs[key] { add(value, follow: key == "href" && follow) }
            }
            if tag == "object", let value = attrs["data"] { add(value) }
            for key in ["srcset", "data-srcset", "imagesrcset"] {
                guard let value = attrs[key] else { continue }
                var remaining = value[...]
                while !remaining.isEmpty {
                    remaining = remaining.drop(while: { $0.isWhitespace || $0 == "," })
                    let token = remaining.prefix(while: { !$0.isWhitespace })
                    guard !token.isEmpty else { break }
                    remaining = remaining[token.endIndex...]
                    if !token.lowercased().hasPrefix("data:") {
                        let url = token.last == "," ? token.dropLast() : token
                        if url.contains("?") {
                            add(String(url))
                        } else {
                            for part in url.split(separator: ",") { add(String(part)) }
                        }
                    }
                    if token.last != "," { remaining = remaining.drop(while: { $0 != "," }) }
                }
            }
            if tag == "meta", let value = attrs["content"] {
                let key = (attrs["property"] ?? attrs["name"] ?? attrs["itemprop"] ?? "").lowercased()
                let items = [
                    "og:image", "og:audio", "og:video", "og:url", "twitter:image", "twitter:player",
                    "contenturl", "thumbnailurl", "embedurl", "image", "url",
                ]
                if items.contains(where: {
                    key == $0 || key == $0 + ":url" || key == $0 + ":secure_url" || key == $0 + ":stream"
                }) {
                    add(value)
                }
                if key == "robots" && value.lowercased().contains("nofollow") { noFollow = true }
            }
        }

        private mutating func spaces() {
            while cursor < bytes.count && bytes[cursor] <= 32 { cursor += 1 }
        }

        mutating func read() throws {
            var raw: String?
            while cursor < bytes.count && links.count < 25_000 {
                try Task.checkCancellation()
                let start = cursor
                while cursor < bytes.count && bytes[cursor] != 60 { cursor += 1 }
                if cursor > start { try plain(string(start, cursor)) }
                guard cursor < bytes.count else { break }
                cursor += 1  // <
                if let tag = raw {
                    let marker = "/" + tag
                    if cursor + marker.utf8.count <= bytes.count,
                        string(cursor, cursor + marker.utf8.count).lowercased() == marker
                    {
                        raw = nil
                    } else {
                        continue
                    }
                }
                if bytes[cursor...].starts(with: [33, 45, 45]) {
                    cursor += 3
                    while cursor < bytes.count && !bytes[cursor...].starts(with: [45, 45, 62]) { cursor += 1 }
                    cursor = min(bytes.count, cursor + 3)
                    continue
                }
                if cursor >= bytes.count { break }
                if bytes[cursor] == 47 || bytes[cursor] == 33 || bytes[cursor] == 63 {
                    while cursor < bytes.count && bytes[cursor] != 62 { cursor += 1 }
                    cursor = min(bytes.count, cursor + 1)
                    continue
                }
                guard (65...90).contains(bytes[cursor]) || (97...122).contains(bytes[cursor]) else { continue }
                let tagStart = cursor
                while cursor < bytes.count && bytes[cursor] > 32 && bytes[cursor] != 62 && bytes[cursor] != 47 {
                    cursor += 1
                }
                let tag = string(tagStart, cursor).lowercased()
                var attrs = [String: String]()
                while cursor < bytes.count {
                    spaces()
                    if cursor >= bytes.count { break }
                    if bytes[cursor] == 62 {
                        cursor += 1
                        break
                    }
                    if bytes[cursor] == 60 { break }
                    let nameStart = cursor
                    while cursor < bytes.count && bytes[cursor] > 32 && ![60, 61, 62, 47].contains(bytes[cursor]) {
                        cursor += 1
                    }
                    guard cursor > nameStart else {
                        cursor += 1
                        continue
                    }
                    let name = string(nameStart, cursor).lowercased()
                    spaces()
                    var value = ""
                    if cursor < bytes.count && bytes[cursor] == 61 {
                        cursor += 1
                        spaces()
                        if cursor >= bytes.count { break }
                        let quote = bytes[cursor]
                        if quote == 34 || quote == 39 {
                            cursor += 1
                            let begin = cursor
                            while cursor < bytes.count && bytes[cursor] != quote { cursor += 1 }
                            value = string(begin, cursor)
                            cursor = min(bytes.count, cursor + 1)
                        } else {
                            let begin = cursor
                            while cursor < bytes.count && bytes[cursor] > 32 && bytes[cursor] != 62 { cursor += 1 }
                            value = string(begin, cursor)
                        }
                    }
                    if attrs.count < 128, attrs[name] == nil { attrs[name] = value }
                }
                apply(tag, attrs)
                if tag == "script" || tag == "style" { raw = tag }
            }
        }
    }
}
