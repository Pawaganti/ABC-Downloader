import Foundation
import UniformTypeIdentifiers

let fm = FileManager.default
let defaultFolder = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first!.path
func validWeb(_ s: String) -> URL? {
    let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty, s.utf8.count < 32768, let u = URL(string: s),
        ["http", "https"].contains(u.scheme?.lowercased() ?? ""), !(u.host ?? "").isEmpty,
        u.user == nil, u.password == nil, !s.contains("\n")
    else { return nil }
    return u
}
func lines(_ s: String) -> [String] {
    s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}
func uniqueLinks(_ s: String) -> [URL] {
    var seen = Set<String>()
    return lines(s).compactMap(validWeb).filter { seen.insert($0.absoluteString).inserted }
}
func safeName(_ s: String) -> String {
    var name = s.components(
        separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(
            CharacterSet(charactersIn: "\u{202e}\u{202d}\u{2067}\u{2066}"))
    ).joined(separator: "_")
        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    if name.utf8.count > 225 {
        let ext = String((name as NSString).pathExtension.prefix(12))
        name = String((name as NSString).deletingPathExtension.prefix(190))
        while name.utf8.count > 166 { name.removeLast() }
        if !ext.isEmpty { name += "." + ext }
    }
    return name.isEmpty ? "下载文件" : name
}
func splitRules(_ s: String) -> [String] {
    s.lowercased().split(whereSeparator: { $0.isWhitespace || ",;，；".contains($0) }).map(String.init)
}
func matches(_ mask: String, _ text: String) -> Bool {
    let pieces = mask.components(separatedBy: "*").map { NSRegularExpression.escapedPattern(for: $0) }
    return text.range(of: "^" + pieces.joined(separator: ".*") + "$", options: [.regularExpression, .caseInsensitive])
        != nil
}
func dateString(_ date: Date = .now) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd"
    return f.string(from: date)
}
func displaySize(_ b: Int64) -> String {
    if b < 1024 { return "\(b) B" }
    let kb = Double(b) / 1024
    if kb < 1024 { return String(format: "%.0f KB", kb) }
    if kb < 1_048_576 { return String(format: "%.1f MB", kb / 1024) }
    return String(format: "%.2f GB", kb / 1_048_576)
}
struct AppError: LocalizedError {
    var errorDescription: String?
    init(_ s: String) { errorDescription = s }
}
enum Phase: String, Codable, CaseIterable {
    case waiting = "排队中"
    case running = "下载中"
    case paused = "已暂停"
    case planned = "定时"
    case done = "已完成"
    case failed = "失败"
    case finishing = "整理中"
    var active: Bool { self == .waiting || self == .running || self == .paused || self == .finishing }
}
enum SourceType: String, Codable, CaseIterable {
    case direct = "文件直链"
    case hls = "HLS 流媒体"
    case page = "视频网页"
}
enum AfterQueue: String, Codable, CaseIterable {
    case nothing = "无操作"
    case quit = "退出应用"
    case sleep = "让 Mac 睡眠"
    case power = "关闭 Mac"
}
struct Schedule: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "定时下载"
    var date = Date().addingTimeInterval(3600)
    var after = AfterQueue.nothing
    var status = "pending"
    var display: String {
        switch status {
        case "missed": return "错过时间"
        case "started": return "已启动"
        case "finished": return "已结束"
        case "skipped": return "已跳过"
        default: return "待启动"
        }
    }
}
struct Actions: Codable, Hashable {
    var reveal = false, log = false, dateFolder = false, datePrefix = false, domainPrefix = false, comment = false,
        install = false
    var tags = "", scriptPath = "", scriptType = "Shell"
}
struct Rule: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "新分类"
    var symbol = "folder"
    var exts = "", domains = "", names = "", mime = "", path = ""
    var enabled = true
    var actions = Actions()
    static var presets: [Rule] {
        [
            Rule(
                name: "视频", symbol: "play.rectangle", exts: "mp4 mov avi ts m4v webm mkv flv m3u8 mpeg mpg",
                mime: "video/*"),
            Rule(name: "音乐", symbol: "music.note", exts: "mp3 m4a aac wav flac ogg opus aiff", mime: "audio/*"),
            Rule(
                name: "图片", symbol: "photo", exts: "png gif jpg jpeg svg bmp webp tiff heic avif psd cr2 raw",
                mime: "image/*"),
            Rule(
                name: "文档", symbol: "doc.text", exts: "pdf doc docx xls xlsx ppt pptx txt md csv epub pages key rtf",
                mime: "application/pdf"),
            Rule(name: "压缩包", symbol: "archivebox", exts: "zip rar 7z tar gz bz2 tgz xz zst", mime: "application/zip"),
            Rule(name: "安装包", symbol: "shippingbox", exts: "dmg pkg iso app"),
        ]
    }
    func score(_ file: String, host: String, type: String) -> Int {
        guard enabled else { return 0 }
        let ext = (file as NSString).pathExtension.lowercased()
        if !ext.isEmpty,
            splitRules(exts).contains(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: "*.")) == ext })
        {
            return 4
        }
        if splitRules(names).contains(where: { matches($0, file) }) { return 3 }
        if !type.isEmpty, splitRules(mime).contains(where: { matches($0, type) }) { return 2 }
        if splitRules(domains).contains(where: { matches($0, host) || host.hasSuffix("." + $0) }) { return 1 }
        return 0
    }
    func destination(_ fallback: String, host: String) -> String {
        let template = path.isEmpty ? fallback : path
        return
            (template.replacingOccurrences(of: "%SOURCE_DOMAIN%", with: safeName(host)).replacingOccurrences(
                of: "%DATE_YYYYMMDD%", with: dateString()) as NSString).expandingTildeInPath
    }
}
struct Preferences: Codable {
    var folder = defaultFolder
    var segments = 6, simultaneous = 3, rate = 0
    var globalShortcut: Bool?
    var menu = true, dockBadge = true, preventSleep = true, notify = false, sound = false, remember = false
    var organize = true, scripts = false, confirm = true, resumeOnOpen = true, activate = true
    var theme = "跟随系统", userAgent = "", proxy = "系统", proxyHost = "", proxyPort = 8080
    var yt = "", ffmpeg = "", authHost = "", authUser = ""
    var rules = Rule.presets
    var actions = Actions()
    func match(_ file: String, host: String, type: String = "") -> Rule? {
        guard organize else { return nil }
        var best: Rule?
        var score = 0
        for rule in rules {
            let current = rule.score(file, host: host.lowercased(), type: type)
            if current > score {
                best = rule
                score = current
            }
        }
        return best
    }
    var proxyConfig: [String: Any]? {
        guard proxy != "系统", !proxyHost.isEmpty, (1...65535).contains(proxyPort) else { return nil }
        if proxy == "SOCKS5" { return ["SOCKSEnable": 1, "SOCKSProxy": proxyHost, "SOCKSPort": proxyPort] }
        return [
            "HTTPEnable": 1, "HTTPProxy": proxyHost, "HTTPPort": proxyPort, "HTTPSEnable": 1, "HTTPSProxy": proxyHost,
            "HTTPSPort": proxyPort,
        ]
    }
    func executable(_ name: String) -> String? {
        let custom = name == "yt-dlp" ? yt : name == "ffmpeg" ? ffmpeg : ""
        return [
            custom, Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + name).path,
            "/opt/homebrew/bin/" + name, "/usr/local/bin/" + name,
        ].first { $0.hasPrefix("/") && fm.isExecutableFile(atPath: $0) }
    }
}
struct MediaName {
    let base: String
    let filename: String
    static let extensions: Set<String> = [
        "mp4", "webm", "mkv", "mov", "m4v", "mpeg", "mpg", "avi", "3gp", "ogv", "flv", "wmv",
        "mp3", "m4a", "m4b", "aac", "flac", "wav", "aiff", "aif", "ogg", "oga", "opus", "wma", "alac",
    ]

    static func isWorkMedia(_ url: URL, source: URL?) -> Bool {
        let host = (url.host ?? "").lowercased()
        let ref = (source?.host ?? "").lowercased()
        return ref == "xinpianchang.com" || ref.hasSuffix(".xinpianchang.com")
            || host == "xpccdn.com" || host.hasSuffix(".xpccdn.com")
    }

    static func requiresTitle(_ url: URL, source: URL?, type: SourceType) -> Bool {
        guard type != .page, isWorkMedia(url, source: source) else { return false }
        let suffix = url.pathExtension.lowercased()
        return type == .hls || extensions.contains(suffix) || suffix.isEmpty
    }

    static func opaque(_ base: String) -> Bool {
        base.range(of: #"(?i)^(?:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|[0-9a-f]{16,}|(?:新片场视频|媒体)(?:\s*\d{8})?(?:\s*\[[^\]]+\])?|a\d{7,}|index|master|playlist|videoplayback|stream|video|chunklist|download|media|main|(?:正在加载|加载中|请稍候|访问验证|安全检查|验证码|登录|安全验证|loading|just a moment)[.。…\s]*(?:[-_|]\s*新片场)?)(?: \(\d+\))?$"#,
                   options: .regularExpression) != nil
    }

    // A page title is only a stem. Only the downloader supplies a file type.
    static func stem(_ title: String) -> String? {
        var base = String(title.prefix(512)).precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: #"[\p{Cc}\p{Cf}\s]+"#, with: " ", options: .regularExpression)
        guard !base.contains("://"), base.range(of: #"[?&][\w.-]+="#, options: .regularExpression) == nil else { return nil }
        base = base.replacingOccurrences(of: #"\s+[\\/]+|[\\/]+\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[\\/]+"#, with: "_", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        base = base.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        while extensions.contains((base as NSString).pathExtension.lowercased())
            || ["m3u8", "m3u"].contains((base as NSString).pathExtension.lowercased()) {
            base = (base as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        }
        guard !base.isEmpty, !opaque(base), !["新片场", "登录", "安全验证", "captcha", "untitled"].contains(base.lowercased())
        else { return nil }
        // Reserve space for the dimension label, extension and duplicate counter.
        while base.utf8.count > 186 { base.removeLast() }
        return base.isEmpty ? nil : safeName(base)
    }

    init?(_ title: String, url: URL, hls: Bool) {
        guard let stem = Self.stem(title) else { return nil }
        base = stem
        let ext = hls ? "mp4" : url.pathExtension.lowercased()
        filename = Self.extensions.contains(ext) ? stem + "." + ext : stem
    }

    static func finalName(_ base: String, resolution: String?, ext: String) -> String {
        guard let resolution else { return safeName(base + "." + ext) }
        // Replace a previous quality suffix rather than stacking two labels.
        let cleaned = base.replacingOccurrences(
            of: #"(?i)\s*\[(?:\d{2,5}p|\d{1,2}K|\d{1,5}[×x]\d{1,5})\]$"#,
            with: "", options: .regularExpression)
        return safeName((cleaned.isEmpty ? base : cleaned + " [\(resolution)]") + "." + ext)
    }
}

struct Job: Codable, Identifiable, Hashable {
    var id = UUID()
    var url: URL
    var source: URL?
    var name: String
    var customName = false
    var type: SourceType = .direct
    var quality: String?
    var category: UUID?
    var autoCategory = true
    var directory: String
    var manualDirectory = false
    var connections = 6
    var phase = Phase.waiting
    var schedule: UUID?
    var created = Date()
    var finished: Date?
    var bytes: Int64 = 0, total: Int64 = 0
    var parts: [Double] = []
    var mime = "", message = ""
    var file: URL?
    var bookmark: Data?
    var websiteSession: Bool?
    // Media-only validation for browser requests. Older queues omit this marker.
    var browserMedia: Bool?
    var browserTitle: String?
    var parserOrigin: String?
    var parserPlatform: String?
    var sourceName: String {
        if let name = parserPlatform, !name.isEmpty { return name }
        if let name = parserOrigin { return name }
        let host = (source?.host ?? url.host ?? "").lowercased()
        for (domain, label) in [("youtube.com","YouTube"),("youtu.be","YouTube"),("googlevideo.com","YouTube"),
                                ("xinpianchang.com","新片场"),("xpccdn.com","新片场"),("bilibili.com","B站"),
                                ("douyin.com","抖音"),("b23.tv","B站"),("x.com","X"),("twitter.com","X")] {
            if host == domain || host.hasSuffix("." + domain) { return label }
        }
        return host.isEmpty ? "其他" : String(host.hasPrefix("www.") ? host.dropFirst(4) : host[...])
    }
    var canForget: Bool { phase == .done || phase == .failed }
    var parserLocked: Bool?
    var autoDetect: Bool?
    var stagedName: String?
    var stagedLength: Int64?
    static func suggestedName(_ url: URL) -> String {
        let leaf = url.lastPathComponent
        return safeName(leaf.isEmpty || leaf == "/" ? url.host ?? "下载文件" : leaf)
    }
    // A server can supply a Content-Disposition unrelated to the media.
    // Never give a one-click download an executable or document suffix.
    func browserFilename(staged: URL? = nil) -> String? {
        let extensions = MediaName.extensions
        let type = mime.lowercased()
        let binary = ["", "application/octet-stream", "binary/octet-stream", "application/ogg", "application/mp4"]
        guard type.hasPrefix("video/") || type.hasPrefix("audio/") || binary.contains(type) else { return nil }
        if let title = browserTitle {
            let suffixes = [url.pathExtension.lowercased(), UTType(mimeType: type)?.preferredFilenameExtension,
                            websiteSession == true ? staged?.pathExtension.lowercased() : nil]
            guard let suffix = suffixes.compactMap({ $0 }).first(where: extensions.contains) else { return nil }
            return safeName(title + "." + suffix)
        }
        let suggested = (name as NSString).pathExtension.lowercased()
        if extensions.contains(suggested) { return safeName(name) }
        if extensions.contains(url.pathExtension.lowercased()) { return Self.suggestedName(url) }
        let ext = UTType(mimeType: type)?.preferredFilenameExtension ?? ""
        guard extensions.contains(ext) else { return nil }
        return safeName((name as NSString).deletingPathExtension + "." + ext)
    }
    static func usesMediaRanges(url: URL, source: URL?) -> Bool {
        guard let source, source.host != nil, source.user == nil, source.password == nil,
            source.scheme == url.scheme,
            url.scheme == "https" || (url.scheme == "http" && source.host == "127.0.0.1" && url.host == "127.0.0.1"),
            source.host?.lowercased() != url.host?.lowercased() || source.port != url.port
        else { return false }
        return ["mp4", "m4v", "mov", "webm", "m4a", "mp3", "aac", "ogg", "wav", "flac", "mkv"].contains(
            url.pathExtension.lowercased())
    }
    var host: String { parserOrigin ?? url.host ?? "" }
    // Keep the actual extension and directory fixed, including when Finder
    // resolved a previously moved file through its bookmark.
    mutating func renameCompletedFile(to stem: String) throws {
        guard phase == .done, let original = resolvedFile,
              (try original.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true
        else { throw AppError("找不到已完成的文件。") }
        var base = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = original.pathExtension
        guard !suffix.isEmpty, MediaName.extensions.contains(suffix.lowercased()) else {
            throw AppError("只能在此重命名音视频文件。")
        }
        if base.lowercased().hasSuffix("." + suffix.lowercased()) { base = (base as NSString).deletingPathExtension }
        guard !base.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))).isEmpty
        else { throw AppError("请输入文件名。") }
        let newName = safeName(base + "." + suffix)
        guard newName != original.lastPathComponent else { return }
        let target = original.deletingLastPathComponent().appendingPathComponent(newName)
        guard !fm.fileExists(atPath: target.path) else { throw AppError("已有同名文件，请换个名称。") }
        try fm.moveItem(at: original, to: target)
        file = target
        name = target.lastPathComponent
        bookmark = try? target.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        customName = true
        browserTitle = nil
    }
    var ratio: Double { phase == .done ? 1 : total > 0 ? min(1, max(0, Double(bytes) / Double(total))) : 0 }
    var resolvedFile: URL? {
        if let bookmark {
            var stale = false
            if let u = try? URL(
                resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                bookmarkDataIsStale: &stale), fm.fileExists(atPath: u.path)
            {
                return u
            }
            return nil
        }
        if let file, fm.fileExists(atPath: file.path) { return file }
        return nil
    }
}
struct Request: Identifiable {
    var id = UUID()
    var text = ""
    var source: URL?
    var title = ""
    var hls = false
    var plan: UUID?
    var media = false
    var external = false
    var websiteSession = false
    // Both the WebKit picker and the extension provide a title, never a path.
    func mediaName(for url: URL, type: SourceType) -> MediaName? {
        guard !media, type != .page, !title.isEmpty else { return nil }
        return MediaName(title, url: url, hls: type == .hls)
    }
    static func parse(_ u: URL) -> Request? {
        guard u.scheme == "tidefetch", u.host == "add", u.absoluteString.utf8.count <= 100000,
            let items = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        let urls = items.filter { $0.name == "url" }.compactMap { $0.value.flatMap(validWeb) }
        guard !urls.isEmpty, urls.count <= 100 else { return nil }
        func value(_ key: String) -> String { items.first { $0.name == key }?.value ?? "" }
        return Request(
            text: urls.map(\.absoluteString).joined(separator: "\n"), source: validWeb(value("referrer")),
            title: String(value("title").prefix(200)), hls: value("hls") == "1", media: value("page") == "1",
            external: true)
    }
}
enum Panel: Identifiable {
    case add(Request)
    case options(String)
    case scan(String)
    case schedule(Schedule)
    case category(Rule)
    var id: String {
        switch self {
        case .add(let r): return r.id.uuidString
        case .options(let s): return "options" + s
        case .scan: return "scan"
        case .schedule(let s): return s.id.uuidString
        case .category(let r): return r.id.uuidString
        }
    }
}
enum Filter: Hashable {
    case all, current, complete, failed, planned
    case category(UUID)
    case site(String)
    func includes(_ job: Job) -> Bool {
        switch self {
        case .all: return true
        case .current: return job.phase.active
        case .complete: return job.phase == .done
        case .failed: return job.phase == .failed
        case .planned: return job.phase == .planned
        case .category(let id): return job.category == id
        case .site(let name): return job.sourceName == name
        }
    }
    func title(_ prefs: Preferences) -> String {
        switch self {
        case .all: return "全部下载"
        case .current: return "进行中"
        case .complete: return "已完成"
        case .failed: return "下载失败"
        case .planned: return "定时队列"
        case .site(let name): return name
        case .category(let id): return prefs.rules.first { $0.id == id }?.name ?? "分类"
        }
    }
}
