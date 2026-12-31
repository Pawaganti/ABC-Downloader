import Foundation

// A public URL scheme alone can never authorize an immediate download.
// Only the native bridge deposits the request in this private, short-lived inbox.
enum QuickHandoff {
    enum Failure: Error { case invalidRequest, unavailable }
    private static let lifetime: TimeInterval = 90
    private static let limit = 100_000

    private static func web(_ text: String, origin: Bool = false) -> Bool {
        guard text.utf8.count < 32768, !text.contains("\\"),
            text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
            let url = URL(string: text), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), !(parts.host ?? "").isEmpty,
            parts.user == nil, parts.password == nil, parts.fragment == nil,
            (1...65535).contains(parts.port ?? 1)
        else { return false }
        return !origin || (parts.query == nil && ["", "/"].contains(parts.percentEncodedPath))
    }

    static func workPage(_ url: URL) -> URL? {
        guard url.scheme == "https", url.host == "www.xinpianchang.com",
            url.user == nil, url.password == nil, (url.port ?? 443) == 443,
            url.path(percentEncoded: true).range(of: #"^/a[0-9]+/?$"#, options: .regularExpression) != nil
        else { return nil }
        return URL(string: "https://www.xinpianchang.com/" + url.lastPathComponent)
    }

    private static func valid(_ uri: URL) -> Bool {
        guard uri.absoluteString.hasPrefix("tidefetch://add?"), uri.absoluteString.utf8.count <= limit,
            uri.fragment == nil, let items = URLComponents(url: uri, resolvingAgainstBaseURL: false)?.queryItems,
            (2...4).contains(items.count)
        else { return false }
        var fields = [String: String]()
        for item in items {
            guard ["url", "referrer", "hls", "media", "page", "title"].contains(item.name), let value = item.value,
                fields[item.name] == nil else { return false }
            fields[item.name] = value
        }
        guard let target = fields["url"], web(target) else { return false }
        if let referrer = fields["referrer"], !web(referrer, origin: true) { return false }
        if let title = fields["title"] {
            let invalid = CharacterSet.controlCharacters.union(.newlines)
                .union(CharacterSet(charactersIn: "/\\\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
            guard fields["page"] == nil, title.utf8.count <= 512, title.rangeOfCharacter(from: invalid) == nil,
                !title.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "."))).isEmpty
            else { return false }
        }
        if let page = fields["page"] {
            // A page handoff may only request the visible picker for a
            // canonical work. It never grants permission to start a download.
            guard page == "1", fields["referrer"] == "https://www.xinpianchang.com/",
                let url = URL(string: target) else { return false }
            return workPage(url)?.absoluteString == target
        }
        switch (fields["hls"], fields["media"]) {
        case ("1", nil), (nil, "video"), (nil, "audio"): return true
        default: return false
        }
    }

    private static func inbox(_ root: URL, create: Bool) throws -> URL {
        let dir = root.appendingPathComponent("QuickHandoff", isDirectory: true)
        let fm = FileManager.default
        for location in [root, dir] {
            if create && !fm.fileExists(atPath: location.path) {
                try fm.createDirectory(
                    at: location, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            let attrs = try fm.attributesOfItem(atPath: location.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory,
                attrs[.ownerAccountID] as? UInt32 == geteuid(), let mode = attrs[.posixPermissions] as? Int,
                mode & (location == dir ? 0o077 : 0o022) == 0
            else { throw Failure.unavailable }
        }
        return dir
    }

    private static func fresh(_ date: Date) -> Bool {
        (-1...lifetime).contains(Date().timeIntervalSince(date))
    }

    static func issue(_ uri: URL, root: URL) throws -> URL {
        guard valid(uri) else { throw Failure.invalidRequest }
        let dir = try inbox(root, create: true)
        // Clear abandoned tickets on the next use, e.g. after a crash at launch.
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        for entry in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) {
            guard UUID(uuidString: entry.lastPathComponent) != nil,
                let info = try? entry.resourceValues(forKeys: keys), info.isRegularFile == true,
                let date = info.contentModificationDate, !fresh(date) else { continue }
            unlink(entry.path)
        }
        let id = UUID().uuidString
        let path = dir.appendingPathComponent(id).path
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: Data(uri.absoluteString.utf8))
            try file.close()
        } catch {
            unlink(path)
            throw error
        }
        return URL(string: "tidefetch://quick/" + id)!
    }

    static func consume(_ ticket: URL, root: URL) -> URL? {
        guard let id = UUID(uuidString: ticket.lastPathComponent),
            ticket.absoluteString == "tidefetch://quick/" + id.uuidString,
            let dir = try? inbox(root, create: false) else { return nil }
        let path = dir.appendingPathComponent(id.uuidString).path
        // Claim the entry before opening it. Concurrent readers must never
        // share an already-open file, even on a filesystem that coalesces unlink.
        let claim = dir.appendingPathComponent(UUID().uuidString).path
        guard renamex_np(path, claim, UInt32(RENAME_EXCL)) == 0 else { return nil }
        defer { unlink(claim) }
        let fd = open(claim, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
            info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size <= limit,
            fresh(Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))),
            let bytes = try? file.read(upToCount: limit), bytes.count == info.st_size,
            let text = String(data: bytes, encoding: .utf8), let uri = URL(string: text), valid(uri)
        else { return nil }
        return uri
    }
}
