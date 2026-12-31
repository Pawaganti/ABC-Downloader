import AppKit
import Darwin
import Foundation
import Security

enum Bridge {
    static let host = "net.tidefetch.bridge"
    static let paths = [
        "Google/Chrome", "Microsoft Edge", "BraveSoftware/Brave-Browser", "Arc/User Data", "Chromium", "Vivaldi",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX", "Mozilla", "Tabbit", "Tabbit Browser", "TabbitBrowser", "comet",
        "Google/Chrome Beta", "Google/Chrome Dev", "Google/Chrome Canary", "Microsoft Edge Beta",
        "Microsoft Edge Dev", "Microsoft Edge Canary", "BraveSoftware/Brave-Browser-Beta",
        "BraveSoftware/Brave-Browser-Nightly", "Vivaldi Snapshot",
    ]
    static var executable: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TideBridge").path }
    static var base: URL { fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first! }
    static var folder: URL { Bundle.main.resourceURL!.appendingPathComponent("Extension") }
    static func registration(_ path: String) -> URL {
        base.appendingPathComponent(path + "/NativeMessagingHosts/" + host + ".json")
    }
    static var installed: [String] {
        paths.filter { path in
            guard let data = try? Data(contentsOf: registration(path)),
                let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return false }
            return message["path"] as? String == executable
        }
    }
    static let chrome = "Google/Chrome"

    // Use a visible location outside the app and the mounted installer.
    // Leave any unrelated or edited folder intact, even on an upgrade.
    static func exportBrowsers(source: URL, to parent: URL) throws -> URL {
        let name = "ABC下载-浏览器扩展"
        let data = try Data(contentsOf: source.appendingPathComponent("Chromium/manifest.json"))
        let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let version = manifest?["version"] as? String,
              version.range(of: #"^[0-9]+([.][0-9]+){1,3}$"#, options: .regularExpression) != nil
        else { throw AppError("无法读取扩展版本，请检查应用是否完整。") }
        for leaf in [name, name + " " + version] {
            let location = parent.appendingPathComponent(leaf, isDirectory: true)
            if !fm.fileExists(atPath: location.path) {
                let scratch = parent.appendingPathComponent(".tidefetch-" + UUID().uuidString)
                try fm.copyItem(at: source, to: scratch)
                defer { try? fm.removeItem(at: scratch) }
                try fm.moveItem(at: scratch, to: location)
            }
            // Browser-created metadata is permitted alongside the shipped files.
            guard (try? location.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else { continue }
            let exact = try ["Chromium", "Firefox"].allSatisfy { kind in
                let dist = source.appendingPathComponent(kind)
                let dest = location.appendingPathComponent(kind)
                guard (try? dest.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else { return false }
                return try fm.contentsOfDirectory(at: dist, includingPropertiesForKeys: nil).allSatisfy { item in
                    let target = dest.appendingPathComponent(item.lastPathComponent)
                    return (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                        && fm.contentsEqual(atPath: item.path, andPath: target.path)
                }
            }
            if exact { return location.appendingPathComponent("Chromium", isDirectory: true) }
        }
        throw AppError("下载文件夹中已有不同版本的扩展，请先将旧文件夹移到其他位置，或选择手动导出。")
    }

    static func prepareBrowsers() throws -> URL {
        let url = Bundle.main.bundleURL
        guard (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly != true,
              !url.path.contains("/AppTranslocation/") else {
            throw AppError("请先将ABC下载拖到「应用程序」，退出后从「应用程序」重新打开。")
        }
        let chromium = try exportBrowsers(source: folder, to: URL(fileURLWithPath: defaultFolder, isDirectory: true))
        try update(true)
        return chromium
    }

    // A name change or a drag from the DMG must not disconnect a previously
    // paired browser. Never enroll new browsers or change their allow lists.
    static func reconnectAfterInstall() {
        let app = Bundle.main.bundleURL
        let parent = app.deletingLastPathComponent().standardizedFileURL.path
        guard app.lastPathComponent == "ABC下载.app",
            ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path].contains(parent),
            fm.isExecutableFile(atPath: executable) else { return }
        for path in paths {
            let url = registration(path)
            guard let data = try? Data(contentsOf: url),
                var record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                record["name"] as? String == host, record["type"] as? String == "stdio",
                let old = record["path"] as? String, old != executable,
                ["潮汐下载", "ABC下载"].contains(where: { old.hasSuffix("/" + $0 + ".app/Contents/Helpers/TideBridge") })
            else { continue }
            record["path"] = executable
            record["description"] = "ABC下载"
            try? JSONSerialization.data(withJSONObject: record, options: .prettyPrinted).write(to: url, options: .atomic)
        }
    }
    static func update(_ enable: Bool, chromeOnly: Bool = false) throws {
        for path in paths where !chromeOnly || path == chrome {
            let url = registration(path)
            if !enable {
                if installed.contains(path) { try fm.removeItem(at: url) }
                continue
            }
            let hasBrowser = fm.fileExists(atPath: base.appendingPathComponent(path).path)
                || (path == "Mozilla" && fm.fileExists(atPath: base.appendingPathComponent("Firefox").path))
            guard hasBrowser || (chromeOnly && path == chrome) else { continue }
            var dict: [String: Any] = ["name": host, "description": "ABC下载", "path": executable, "type": "stdio"]
            if path == "Mozilla" {
                dict["allowed_extensions"] = ["tidefetch@tidefetch.net"]
            } else {
                dict["allowed_origins"] = ["chrome-extension://plheakogekclkamfandhfhnfdbkbcmdh/"]
            }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: dict, options: .prettyPrinted).write(to: url, options: .atomic)
        }
    }
}
enum Vault {
    static func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "net.tidefetch.mac.download",
            kSecAttrAccount as String: key,
        ]
    }
    static func read(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ key: String, value: String?) throws {
        let q = query(key)
        guard let value else {
            let rc = SecItemDelete(q as CFDictionary)
            if rc != errSecSuccess && rc != errSecItemNotFound { throw AppError("无法移除钥匙串项目") }
            return
        }
        let attrs = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(q.merging(attrs) { _, b in b } as CFDictionary, nil) }
        if status != errSecSuccess { throw AppError("无法写入钥匙串（\(status)）") }
    }
}
func addHeaders(url: URL, source: URL?, preferences p: Preferences, auth: Bool) -> [String: String] {
    var h = [String: String]()
    if let source, var c = URLComponents(url: source, resolvingAgainstBaseURL: false) {
        c.query = nil
        c.fragment = nil
        c.path = "/"
        if let origin = c.string, !(source.scheme == "https" && url.scheme != "https") { h["Referer"] = origin }
    } else if !p.userAgent.isEmpty && p.userAgent.rangeOfCharacter(from: .newlines) == nil {
        h["User-Agent"] = p.userAgent
    }
    if auth, url.scheme == "https", url.host?.lowercased() == p.authHost.lowercased(), (url.port ?? 443) == 443,
        !p.authUser.isEmpty,
        let value = Vault.read(p.authUser + "@" + p.authHost.lowercased())
    {
        h["Authorization"] = "Basic " + Data((p.authUser + ":" + value).utf8).base64EncodedString()
    }
    return h
}
// Test only the configured destination. An offline volume or a folder
// which has not yet been created is not an authorization failure.
func needsFolderPermission(_ path: String) -> Bool {
    guard (path as NSString).isAbsolutePath else { return false }
    if access(path, W_OK | X_OK) != 0 { return errno == EACCES || errno == EPERM }
    return false
}
// A TCC restriction can be invisible to access(2). Check the configured
// local folder once at startup, without enumerating or reading any files.
func missingSaveAccess(_ path: String) -> Bool {
    if needsFolderPermission(path) { return true }
    guard (path as NSString).isAbsolutePath, !path.hasPrefix("/Volumes/"),
          !path.hasPrefix("/Network/"), fm.fileExists(atPath: path) else { return false }
    let file = URL(fileURLWithPath: path).appendingPathComponent(".TideFetch-" + UUID().uuidString)
    let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return errno == EACCES || errno == EPERM }
    unlink(file.path)
    close(fd)
    return false
}
func checkFolder(_ path: String) -> String? {
    guard (path as NSString).isAbsolutePath else { return "请选择完整的保存路径" }
    if needsFolderPermission(path) { return "保存位置缺少写入权限，请重新选择文件夹，或在系统设置的「文件与文件夹」中允许访问。" }
    let u = URL(fileURLWithPath: path).standardizedFileURL
    let pieces = u.pathComponents
    if pieces.count > 2 && pieces[1] == "Volumes" && !fm.fileExists(atPath: "/Volumes/" + pieces[2]) {
        return "保存位置所在的磁盘未连接"
    }
    var parent = u
    while !fm.fileExists(atPath: parent.path) && parent.path != "/" { parent.deleteLastPathComponent() }
    var dir: ObjCBool = false
    guard fm.fileExists(atPath: parent.path, isDirectory: &dir), dir.boolValue, fm.isWritableFile(atPath: parent.path)
    else { return "无法写入保存位置，请选择其他文件夹" }
    return nil
}
func chooseFolder(_ path: String) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.directoryURL = URL(fileURLWithPath: path)
    panel.prompt = "选择文件夹"
    return panel.runModal() == .OK ? panel.url?.path : nil
}
func pickFile() -> String? {
    let p = NSOpenPanel()
    p.canChooseDirectories = false
    p.canChooseFiles = true
    p.allowsMultipleSelection = false
    return p.runModal() == .OK ? p.url?.path : nil
}
func copyText(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}
func confirmAction(_ title: String, _ info: String, action: String = "继续") -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = info
    alert.addButton(withTitle: action)
    alert.addButton(withTitle: "取消")
    alert.alertStyle = .warning
    alert.buttons.last?.keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertFirstButtonReturn
}
func command(_ executable: String, _ args: [String], env: [String: String] = [:], timeout: Double = 60) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    try p.run()
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak p] in
        if let p, p.isRunning { p.terminate() }
    }
    p.waitUntilExit()
    if p.terminationStatus != 0 {
        throw AppError("\(URL(fileURLWithPath:executable).lastPathComponent) 返回 \(p.terminationStatus)")
    }
}
enum Organizer {
    // Metadata is advisory. Never let a corrupt file stall the delivery
    // queue, and never interpret a playlist as a new network request.
    private static func mediaInfo(_ file: URL, probe: String?) -> (String?, String?) {
        guard file.isFileURL, let probe else { return (nil, nil) }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: probe)
        p.arguments = [
            "-v", "error", "-protocol_whitelist", "file", "-format_whitelist", "mov,matroska,webm,mp3,ogg,flac",
            "-probesize", "1048576", "-analyzeduration", "1000000", "-select_streams", "V:0",
            "-show_entries", "format_tags=title:stream=width,height", "-of", "json", file.path,
        ]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (nil, nil) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [weak p] in
            if let p, p.isRunning { p.terminate() }
        }
        let data = pipe.fileHandleForReading.readData(ofLength: 32_768)
        try? pipe.fileHandleForReading.close()
        if data.count == 32_768 && p.isRunning { p.terminate() }
        p.waitUntilExit()
        guard p.terminationStatus == 0, let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return (nil, nil) }
        let tags = (info["format"] as? [String: Any])?["tags"] as? [String: String]
        let title = tags?["title"].flatMap(MediaName.stem)
        guard let track = (info["streams"] as? [[String: Any]])?.first,
            let w = track["width"] as? Int, let h = track["height"] as? Int, w > 0, h > 0
        else { return (title, nil) }
        let size: String
        switch (max(w, h), min(w, h)) {
        case (3840, 2160), (4096, 2160): size = "4K"
        case (1920, 1080): size = "1080p"
        case (1280, 720): size = "720p"
        default: size = "\(w)×\(h)"
        }
        return (title, size)
    }
    static func namedMedia(_ job: Job, file: URL, probe: String?) -> Job {
        guard job.browserTitle != nil || (!job.customName && (job.browserMedia == true || job.websiteSession == true))
        else { return job }
        let ext = (job.name as NSString).pathExtension.lowercased()
        guard MediaName.extensions.contains(ext) else { return job }
        let xpc = MediaName.isWorkMedia(job.url, source: job.source)
        let original = (job.name as NSString).deletingPathExtension
        let opaque = MediaName.opaque(original)
        guard job.browserTitle != nil || xpc || opaque else { return job }
        let (tag, resolution) = mediaInfo(file, probe: probe)
        var stem = job.browserTitle.flatMap(MediaName.stem) ?? (opaque ? tag : MediaName.stem(original))
        if stem == nil && opaque && !xpc {
            stem = "媒体 " + dateString(job.created)
        }
        guard let base = stem else { return job }
        var result = job
        result.name = MediaName.finalName(base, resolution: resolution, ext: ext)
        return result
    }
    static func mark(_ url: URL, _ key: String, _ data: Data) throws {
        let rc = data.withUnsafeBytes { bytes in setxattr(url.path, key, bytes.baseAddress, bytes.count, 0, 0) }
        if rc != 0 { throw AppError("文件系统不支持写入 \(key)") }
    }
    static func place(_ input: URL, job: Job, actions: [Actions], base: URL, scripts: Bool) throws -> (URL, String) {
        let date = dateString()
        let host = safeName(job.host)
        var dir = URL(fileURLWithPath: job.directory, isDirectory: true)
        if actions.contains(where: { $0.dateFolder }) { dir.appendPathComponent(date) }
        if let issue = checkFolder(dir.path) { throw AppError(issue) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var name = job.name
        if actions.contains(where: { $0.domainPrefix }) { name = host + "_" + name }
        if actions.contains(where: { $0.datePrefix }) { name = date + "_" + name }
        name = safeName(name)
        let ns = name as NSString
        let ext = ns.pathExtension.isEmpty ? "" : "." + ns.pathExtension
        var output = dir.appendingPathComponent(name)
        let stamp = String(Int(Date().timeIntervalSince1970), radix: 16)
        let quarantine = Data("0081;\(stamp);ABCDownload;\(job.id.uuidString)".utf8)
        try mark(input, "com.apple.quarantine", quarantine)
        var n = 0
        while true {
            do {
                try fm.moveItem(at: input, to: output)
                break
            } catch {
                guard fm.fileExists(atPath: output.path), n < 10000 else { throw error }
                n += 1
                output = dir.appendingPathComponent(ns.deletingPathExtension + " (\(n))" + ext)
            }
        }
        var warnings = [String]()
        func attempt(_ block: () throws -> Void) {
            do { try block() } catch { warnings.append(error.localizedDescription) }
        }
        let tags = actions.flatMap {
            $0.tags.components(separatedBy: CharacterSet(charactersIn: ",，")).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
        }.filter { !$0.isEmpty }
        if !tags.isEmpty {
            attempt {
                try (output as NSURL).setResourceValue(Array(Set(tags)), forKey: .tagNamesKey)
            }
        }
        if actions.contains(where: { $0.comment }) {
            attempt {
                let data = try PropertyListSerialization.data(
                    fromPropertyList: job.url.absoluteString, format: .binary, options: 0)
                try mark(output, "com.apple.metadata:kMDItemFinderComment", data)
            }
        }
        if actions.contains(where: { $0.log }) {
            attempt {
                let data = try JSONSerialization.data(withJSONObject: [
                    "date": ISO8601DateFormatter().string(from: .now), "file": output.path, "host": host,
                ])
                let log = base.appendingPathComponent("downloads.jsonl")
                if !fm.fileExists(atPath: log.path) { fm.createFile(atPath: log.path, contents: nil) }
                let handle = try FileHandle(forWritingTo: log)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data + Data([10]))
            }
        }
        return (output, warnings.joined(separator: " · "))
    }
    static func runActions(file: URL, job: Job, actions: [Actions], scripts: Bool) throws {
        let pairs = [
            "FILE_PATH": file.path, "FILE_NAME": file.lastPathComponent,
            "FILE_DIR": file.deletingLastPathComponent().path, "SOURCE_URL": job.url.absoluteString,
            "SOURCE_DOMAIN": job.host, "DATE_YYYYMMDD": dateString(),
        ]
        for action in actions where scripts && !action.scriptPath.isEmpty {
            let script = action.scriptPath
            guard script.hasPrefix("/"), fm.isReadableFile(atPath: script) else { throw AppError("找不到所选脚本") }
            let args = [script, file.path, job.url.absoluteString]
            switch action.scriptType {
            case "AppleScript": try command("/usr/bin/osascript", args, env: pairs, timeout: 3600)
            case "JavaScript":
                try command("/usr/bin/osascript", ["-l", "JavaScript"] + args, env: pairs, timeout: 3600)
            default: try command("/bin/zsh", ["-f"] + args, env: pairs, timeout: 3600)
            }
        }
        if file.pathExtension.lowercased() == "dmg", actions.contains(where: { $0.install }) {
            try installDMG(file)
        }
    }
    static func installDMG(_ file: URL) throws {
        let mount = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: mount, withIntermediateDirectories: false)
        defer { _ = rmdir(mount.path) }
        try command(
            "/usr/bin/hdiutil",
            ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, file.path])
        defer { try? command("/usr/bin/hdiutil", ["detach", mount.path]) }
        let apps = try fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter {
                $0.pathExtension.lowercased() == "app"
                    && $0.resolvingSymlinksInPath().deletingLastPathComponent().path
                        == mount.resolvingSymlinksInPath().path
            }
        guard apps.count == 1, let app = apps.first, let id = Bundle(url: app)?.bundleIdentifier else {
            throw AppError("镜像内需要恰好一个应用，请手动安装")
        }
        try command("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])
        let dest = URL(fileURLWithPath: "/Applications").appendingPathComponent(app.lastPathComponent)
        guard !fm.fileExists(atPath: dest.path),
            NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
        else { throw AppError("已有同名应用或应用正在运行，已跳过安装") }
        try fm.copyItem(at: app, to: dest)
    }
}
