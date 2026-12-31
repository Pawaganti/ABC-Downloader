import Foundation
import UniformTypeIdentifiers
import WebKit

/// A direct file stays inside WebKit's session. No credential extraction,
/// browser cookie export, third-party profiles or external downloader.
final class WebFileTransfer: NSObject {
    private struct Fault: LocalizedError {
        let errorDescription: String?
        let transient: Bool
        init(_ message: String, transient: Bool = false) {
            errorDescription = message
            self.transient = transient
        }
    }

    static func retryable(_ error: Error) -> Bool {
        if let failure = error as? Fault { return failure.transient }
        return (error as NSError).domain == NSURLErrorDomain
            && [
                NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost,
                NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet,
            ].contains((error as NSError).code)
    }
    enum Resource { case file, playlist, segment }
    enum ResponseKind: LocalizedError {
        case playlist
        var errorDescription: String? { "链接返回了 M3U8 播放列表。" }
    }
    var resource = Resource.file
    var byteRange: String?
    private(set) var responseURL: URL?
    private let playlistLimit: Int64 = 12 * 1024 * 1024
    private let url: URL
    private let staging: URL
    private let referer: URL?
    private let progress: (Int64, Int64, String?, [Double]) -> Void
    private let completion: (Result<URL, Error>) -> Void
    private var web: WKWebView?
    private var transfer: WKDownload?
    private var ownsView = false
    private var converting = false
    private var timer: Timer?
    private var name: String?
    private var expected: Int64 = 0
    private var previous: Int64 = 0
    private var lastChange = Date()
    private var began = false
    private var finished = false
    private var cancelling = false
    private let scratch: URL
    // An isolated fixture can supply a store. Normal downloads use the same
    // persistent app store as the visible browser.
    var websiteDataStore: WKWebsiteDataStore?
    @MainActor static weak var sessionView: WKWebView?

    init(
        url: URL, staging: URL, referer: URL?,
        progress: @escaping (Int64, Int64, String?, [Double]) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        self.url = url
        self.staging = staging
        self.referer = referer
        self.progress = progress
        self.completion = completion
        scratch = staging.appendingPathComponent(UUID().uuidString + ".webpart")
    }

    func start() { DispatchQueue.main.async { self.begin() } }
    func cancel() { DispatchQueue.main.async { self.stop(URLError(.cancelled)) } }

    private func allowed(_ target: URL, from: URL?) -> Bool {
        guard let scheme = target.scheme?.lowercased(), ["http", "https"].contains(scheme),
            !(target.host ?? "").isEmpty, target.user == nil, target.password == nil
        else { return false }
        return from?.scheme?.lowercased() != "https" || scheme == "https"
    }

    /// Pass the actual origin of the referring page, never its URL path,
    /// query, fragment or credentials. Do not send a referrer on downgrade.
    static func request(for link: URL, from source: URL?) -> URLRequest {
        var request = URLRequest(url: link)
        if let source, let scheme = source.scheme?.lowercased(), ["https", "http"].contains(scheme),
            source.user == nil, source.password == nil, let host = source.host, !host.isEmpty,
            !(scheme == "https" && link.scheme?.lowercased() != "https"),
            var c = URLComponents(url: source, resolvingAgainstBaseURL: false)
        {
            c.path = "/"
            c.query = nil
            c.fragment = nil
            if (scheme == "https" && c.port == 443) || (scheme == "http" && c.port == 80) { c.port = nil }
            if let origin = c.string { request.setValue(origin, forHTTPHeaderField: "Referer") }
        }
        return request
    }

    @MainActor private func begin() {
        guard !began, !finished else { return }
        began = true
        guard allowed(url, from: referer) else {
            finish(.failure(Fault("请选择有效的网页文件链接，HTTPS 页面须使用安全链接。")))
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            finish(.failure(Fault("无法创建下载缓存目录。")))
            return
        }
        lastChange = Date()
        let ticker = Timer(
            timeInterval: 0.2, target: self, selector: #selector(update(_:)), userInfo: nil, repeats: true)
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
        let store = websiteDataStore ?? .default()
        let source = referer ?? url
        var request = Self.request(for: url, from: referer)
        if let byteRange {
            request.setValue(byteRange, forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        if let view = Self.sessionView, let page = view.url,
            view.configuration.websiteDataStore === store, page.scheme?.lowercased() == source.scheme?.lowercased(),
            page.host?.lowercased() == source.host?.lowercased(), page.port == source.port
        {
            // The visible page supplies WebKit's first-party context. Never
            // replace its delegates, cause navigation, or stop its loading.
            web = view
            view.startDownload(using: request) { [weak self] download in
                guard let self else {
                    download.cancel(nil)
                    return
                }
                self.attach(download)
            }
        } else {
            // A blank WKWebView has no first-party context for startDownload.
            // Let WebKit navigate only to the direct file and turn its HTTP
            // response into a download before any document is committed.
            let config = WKWebViewConfiguration()
            config.websiteDataStore = store
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let view = WKWebView(frame: .zero, configuration: config)
            web = view
            ownsView = true
            view.navigationDelegate = self
            view.load(request)
        }
    }

    @MainActor private func attach(_ download: WKDownload) {
        guard !finished, !cancelling else {
            download.cancel(nil)
            return
        }
        transfer = download
        download.delegate = self
    }

    @MainActor @objc private func update(_ timer: Timer) {
        guard !finished, !cancelling else { return }
        let count = max(0, transfer?.progress.completedUnitCount ?? 0)
        if resource == .playlist && count > playlistLimit {
            stop(Fault("播放列表过大，已停止下载。"))
            return
        }
        if count != previous {
            previous = count
            lastChange = Date()
            let total = expected > 0 ? expected : max(0, transfer?.progress.totalUnitCount ?? 0)
            progress(count, total, name, total > 0 ? [min(1, Double(count) / Double(total))] : [])
        } else if Date().timeIntervalSince(lastChange) > 180 {
            stop(Fault("网页下载长时间无响应，请检查网络并重新登录后重试。"))
        }
    }

    @MainActor private func stop(_ error: Error) {
        guard !finished, !cancelling else { return }
        cancelling = true
        guard let transfer else {
            finish(.failure(error))
            return
        }
        transfer.delegate = nil
        transfer.cancel { [weak self] _ in self?.finish(.failure(error)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.finish(.failure(error)) }
    }

    @MainActor private func finish(_ result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        transfer?.delegate = nil
        transfer = nil
        if ownsView {
            web?.navigationDelegate = nil
            web?.stopLoading()
        }
        web = nil
        if case .failure = result { try? FileManager.default.removeItem(at: scratch) }
        completion(result)
    }

    private func fileName(_ suggested: String, mime: String) -> String {
        let stripped = CharacterSet.controlCharacters.union(
            CharacterSet(charactersIn: "/:\\\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
        var text = suggested.components(separatedBy: stripped).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if text.isEmpty { text = "网页文件" }
        var ext = (text as NSString).pathExtension
        if !ext.isEmpty { text = (text as NSString).deletingPathExtension }
        if ext.isEmpty || ["php", "jsp", "aspx", "ashx"].contains(ext.lowercased()) {
            ext = UTType(mimeType: mime)?.preferredFilenameExtension ?? "bin"
        }
        if ext.utf8.count > 25 { ext = "bin" }
        var leaf = ""
        for char in text {
            if leaf.utf8.count + String(char).utf8.count > 175 { break }
            leaf.append(char)
        }
        return (leaf.isEmpty ? "网页文件" : leaf) + "." + ext
    }

    private func check(_ response: URLResponse, suggested: String) throws -> String {
        guard let http = response as? HTTPURLResponse, let target = http.url, allowed(target, from: url)
        else { throw Fault("网页未返回可下载的文件。") }
        responseURL = target
        if let byteRange, (200...299).contains(http.statusCode) {
            let range = http.value(forHTTPHeaderField: "Content-Range")?.lowercased() ?? ""
            guard http.statusCode == 206, range.hasPrefix(byteRange.replacingOccurrences(of: "=", with: " ") + "/")
            else { throw Fault("服务器没有正确返回指定的分片范围。") }
        } else if http.statusCode != 200 {
            switch http.statusCode {
            case 401: throw Fault("HTTP 401 · 需要网站认证，请在来源网页确认登录。")
            case 403: throw Fault("HTTP 403 · 文件服务器拒绝下载。请重新采集链接并确认下载权限。")
            case 404, 410: throw Fault("HTTP \(http.statusCode) · 文件不存在或链接已失效，请从来源网页重新采集。")
            case 429: throw Fault("HTTP 429 · 请求过于频繁，请稍后重试。")
            default: break
            }
            throw Fault(
                "网页文件请求失败（HTTP \(http.statusCode)）。", transient: [408, 500, 502, 503, 504].contains(http.statusCode))
        }
        let mime = (http.mimeType ?? "").lowercased()
        let file = fileName(suggested, mime: mime)
        let ext = (file as NSString).pathExtension.lowercased()
        if mime.contains("dash+xml") || ext == "mpd" {
            throw Fault("此链接返回 DASH 清单，无法作为视频文件保存。")
        }
        if resource != .playlist && (mime.contains("mpegurl") || ["m3u8", "m3u"].contains(ext)) {
            if resource == .file { throw ResponseKind.playlist }
            throw Fault("分片链接返回了播放列表。")
        }
        if mime.contains("html") || mime.contains("javascript") || mime.contains("ecmascript")
            || mime.contains("json") || ["htm", "html", "xhtml", "js", "mjs"].contains(ext)
        {
            throw Fault("网站返回了网页或登录提示，请重新登录并选择文件直链。")
        }
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
        expected = encoding == "identity" ? max(0, http.expectedContentLength) : 0
        if resource == .playlist && expected > playlistLimit { throw Fault("播放列表超过 12 MB。") }
        return resource == .file ? file : "piece"
    }

    private func verifyAndMove(_ filename: String) throws -> (URL, Int64) {
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: scratch.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
            let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0, expected == 0 || expected == size
        else { throw Fault("下载内容为空或不完整，请重新获取文件链接。", transient: true) }
        let input = try FileHandle(forReadingFrom: scratch)
        defer { try? input.close() }
        let head = String(decoding: try input.read(upToCount: 4096) ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
            .lowercased()
        if resource == .playlist {
            guard size <= playlistLimit && head.hasPrefix("#extm3u") else { throw Fault("网站没有返回有效的 M3U8 清单。") }
        } else if resource == .file && head.hasPrefix("#extm3u") {
            throw ResponseKind.playlist
        }
        let invalid = [
            "<!doctype html", "<html", "<script", "<form", "<head", "<body", "window.location", "document.location",
            "location.href", "location.replace(", "<mpd ",
        ]
        if invalid.contains(where: head.hasPrefix) || (head.hasPrefix("<") && head.contains("<html"))
            || (resource == .segment && head.hasPrefix("#extm3u"))
        {
            throw Fault("网站返回了页面或播放列表，请确认登录状态并重新选择文件直链。")
        }
        let final = staging.appendingPathComponent(filename)
        try fm.moveItem(at: scratch, to: final)
        return (final, size)
    }
}

extension WebFileTransfer: WKDownloadDelegate {
    func download(
        _ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, decisionHandler: @escaping @MainActor (WKDownload.RedirectPolicy) -> Void
    ) {
        guard !finished, !cancelling, let target = request.url, allowed(target, from: response.url) else {
            decisionHandler(.cancel)
            if !cancelling { finish(.failure(Fault("文件链接重定向到了不安全的地址。"))) }
            return
        }
        decisionHandler(.allow)
    }

    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler: @escaping @MainActor (URL?) -> Void
    ) {
        guard !finished, !cancelling else {
            completionHandler(nil)
            return
        }
        do {
            name = try check(response, suggested: suggestedFilename)
            lastChange = Date()
            progress(0, expected, name, [0])
            completionHandler(scratch)
        } catch {
            completionHandler(nil)
            finish(.failure(error))
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard !finished, !cancelling, let name else { return }
        do {
            let (final, size) = try verifyAndMove(name)
            progress(size, size, name, [1])
            finish(.success(final))
        } catch let issue as Fault { finish(.failure(issue)) } catch {
            finish(.failure(Fault("保存网页文件失败，请检查磁盘空间和目录权限。")))
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard !finished, !cancelling else { return }
        finish(.failure(Fault("网页下载失败（\((error as NSError).code)），请检查链接与网络。", transient: Self.retryable(error))))
    }
}

extension WebFileTransfer: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard !finished, !cancelling, let target = action.request.url, allowed(target, from: url) else {
            decisionHandler(.cancel)
            if !cancelling { finish(.failure(Fault("文件重定向到了不支持的链接。"))) }
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        guard !finished, !cancelling, response.isForMainFrame else {
            decisionHandler(.cancel)
            return
        }
        converting = true
        decisionHandler(.download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        attach(download)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !finished, !cancelling, !converting else { return }
        finish(.failure(Fault("无法获取网页文件（\((error as NSError).code)），请检查网络或重新采集。", transient: Self.retryable(error))))
    }
}
