import Foundation

struct RenderedItem: Identifiable, Hashable {
    let url: URL
    let kind: String
    let label: String
    var resolution: String?
    var id: String { url.absoluteString }
}

/// A read-only snapshot for WKContentWorld.defaultClient. No navigation,
/// injected listeners, player changes, page scripts or extra network requests.
/// The URL is opaque download data. Only the label is intended for display.
enum RenderedMedia {
    private static let formats = [
        "hls": "m3u8",
        "dash": "mpd",
        "video": "mp4 m4v mov mkv webm ogv avi mpeg mpg flv wmv 3gp",
        "audio": "mp3 m4a wav flac aac ogg oga opus weba aiff",
        "file": "pdf zip 7z rar dmg pkg tar gz tgz bz2 xz zst iso doc docx xls xlsx ppt pptx csv epub pages key numbers",
    ]
    private static let byExtension: [String: String] = {
        var table = [String: String]()
        for (kind, values) in formats {
            for ext in values.split(separator: " ") { table[String(ext)] = kind }
        }
        return table
    }()
    private static let unwanted = #"(^|[./_-])(ads?|adserver|adservice|adsystem|adsdk|videoads?|vast|vpaid|googleads|doubleclick|googlesyndication|(pre|mid|post)[_-]?roll|captcha|recaptcha|hcaptcha|telemetry|analytics|tracking|tracker|beacon|pixel|drm|fairplay|widevine|playready|clearkey|license|licence)([./_-]|$)"#
    private static let piece = #"[.](ts|m4s|cmfv|cmfa|m4t|vtt|srt)([;/]|$)"#
    private static let hlsMIME = #"^(application|audio|video)/(vnd[.]apple[.]mpegurl|(x-)?(mpegurl|m3u8))$"#
    private static let fragment = #"(^|[._/-])(init|seg|segment|frag|fragment|chunk|piece|part|moof|slice)[._-]?[0-9]*([._-][0-9]+)*\.[a-z0-9]+$"#
    private static let fileTypes = (try? JSONSerialization.data(withJSONObject: byExtension))
        .map { String(decoding: $0, as: UTF8.self) } ?? "{}"

    /// The result is {items, hasVideo, blobOnly, protectedMedia}. blobOnly
    /// describes visible video sources, independently of any HLS resources.
    static let script: String = #"""
    (() => {
      "use strict";
      const types = \#(fileTypes);
      const unwanted = new RegExp("\#(unwanted)", "i");
      const piece = new RegExp("\#(piece)", "i");
      const playlistMIME = new RegExp("\#(hlsMIME)", "i");
      const fragment = new RegExp(String.raw`\#(fragment)`, "i");
      const entries = [], docs = [], visited = new Set(), seen = new Map(), players = [];
      let hasVideo = false, sawBlob = false, direct = false, protectedMedia = false, size = 0;
      function each(node, selector, max, action) {
        const nodes = node.querySelectorAll(selector);
        for (let i = 0; i < Math.min(nodes.length, max); i++) {
          try { action(nodes[i]); } catch (_) { /* a frame can disappear during navigation */ }
        }
      }
      function shown(node, win, video = false) {
        if (node.hidden || node.closest('[hidden],[inert],[aria-hidden="true"]')) return false;
        if (typeof node.checkVisibility === "function" &&
            !node.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) return false;
        const style = win.getComputedStyle(node), rect = node.getBoundingClientRect();
        if (style.display === "none" || style.visibility === "hidden" ||
            style.visibility === "collapse" || Number(style.opacity) === 0) return false;
        return rect.width >= (video ? 96 : 2) && rect.height >= (video ? 54 : 2);
      }
      function internal(host) {
        const h = host.toLowerCase().replace(/^\[|\]$/g, "");
        if (!h || h.endsWith(".") || h.includes("%")) return true;
        if (h.includes(":")) return !/^[23][a-f0-9]{3}:/.test(h) || /^(?:2002:|2001:(?:db8:|0:|:))/.test(h);
        if (!h.includes(".") || /\.(?:localhost|local|localdomain|internal|lan|home\.arpa|onion)$/.test(h)) return true;
        if (!/^\d+\.\d+\.\d+\.\d+$/.test(h)) return false;
        const [a,b,c] = h.split(".").map(Number);
        return [0,10,127].includes(a) || a >= 224 || (a===100 && b>=64 && b<=127) ||
          (a===169 && b===254) || (a===172 && b>=16 && b<=31) ||
          (a===192 && (b===168 || (b===0 && [0,2].includes(c)) || (b===88 && c===99))) ||
          (a===198 && (b===18 || b===19 || (b===51 && c===100))) || (a===203 && b===0 && c===113);
      }
      function format(value) {
        const mime = typeof value === "string" ? value.split(";")[0].trim().toLowerCase() : "";
        return playlistMIME.test(mime) ? "hls" : mime === "application/dash+xml" ? "dash" : "";
      }
      // Only a declaration attached to the offered source is a role hint.
      // File names, resource sizes and playback order never prove this.
      function declaredRole(el) {
        const value = (el.getAttribute("data-hls-playlist-type") || el.getAttribute("data-playlist-type") || "")
          .trim().toLowerCase();
        if (value === "master" || value === "multivariant") return "master";
        if (value === "variant" || value === "child") return "variant";
        return value === "media" ? "media" : "";
      }
      function offer(raw, doc, source, hint = "", active = false, explicit = false, role = "") {
        if (!raw || typeof raw !== "string" || raw.length > 16384 || !raw.trim() ||
            raw.trim().startsWith("#") || /[\x00-\x1f\\]/.test(raw)) return false;
        try {
          const u = new URL(raw, doc.baseURI);
          if (!/^https?:$/.test(u.protocol) || u.username || u.password || internal(u.hostname)) return false;
          const path = decodeURIComponent(u.pathname).toLowerCase();
          if (unwanted.test(u.hostname + path) || piece.test(path)) return false;
          const match = /\.([^/.]+)$/.exec(path);
          let kind = match && Object.prototype.hasOwnProperty.call(types, match[1]) ? types[match[1]] : "";
          const player = source === "player" || source === "source";
          if (!kind && !match && (player || hint === "hls" || hint === "dash")) kind = hint;
          if (!kind && !match && source === "link" && explicit) kind = "file";
          if (!kind || (kind === "file" && source !== "link") ||
              (kind !== "hls" && kind !== "dash" && fragment.test(path))) return false;
          if (source === "performance" && kind === "audio" && match && match[1] === "aac") return false;
          u.hash = "";
          if (!match && u.href === doc.URL.split("#")[0]) return false;
          const url = u.href;
          if (seen.has(url)) {
            const previous = seen.get(url);
            if (source === "player" && (active || previous.source !== "player")) {
              previous.source = source; previous.active = active;
              if (previous.kind !== "hls" && previous.kind !== "dash") previous.kind = kind;
            }
            // A <source type> may carry the only format information for a
            // currently playing, extensionless playlist.
            if (!match && (kind === "hls" || kind === "dash")) previous.kind = kind;
            if (role && previous.kind === "hls") {
              previous.playlistType = previous.playlistType && previous.playlistType !== role ? "unknown" : role;
            }
            return true;
          }
          if (entries.length >= 400 || size + url.length > 384 * 1024) return false;
          const row = { url, kind, source, active, explicit, playlistType: kind === "hls" ? role : "" };
          entries.push(row); seen.set(url, row); size += url.length;
          return true;
        } catch (_) { return false; }
      }
      function frames(win, doc, depth) {
        if (!doc || visited.has(doc) || docs.length >= 12 || depth > 3) return;
        visited.add(doc); docs.push([win, doc]);
        if (depth === 3) return;
        each(doc, "iframe,frame", 32, f => {
          if (!shown(f, win, true)) return;
          const src = f.getAttribute("src");
          if (src && new URL(src, doc.baseURI).origin !== location.origin) return;
          const child = f.contentDocument;
          if (!child || child.location.origin !== location.origin || !child.defaultView) return;
          frames(child.defaultView, child, depth + 1);
        });
      }
      frames(window, document, 0);
      for (const [win, doc] of docs) {
        each(doc, "video,audio", 80, el => {
          const video = el.localName === "video";
          if (!shown(el, win, video)) return;
          if (video) hasVideo = true;
          if (el.mediaKeys) { protectedMedia = true; return; }
          const kind = video ? "video" : "audio", active = !el.paused && !el.ended;
          const rect = el.getBoundingClientRect();
          const large = video && rect.width >= 240 && rect.height >= 135;
          const eligible = large && !el.closest('[data-ad],.vjs-ad-playing,.advertisement,[aria-label="广告"]');
          function media(value, source, hint, current, role = "") {
            if (!value) return;
            if (video && /^blob:/i.test(value)) sawBlob = true;
            if (!offer(value, doc, source, hint, current, false, role)) return;
            if (video) direct = true;
            const url = new URL(value, doc.baseURI);
            url.hash = "";
            const row = seen.get(url.href);
            row.videoSource = row.videoSource || eligible;
            if (eligible && value === el.currentSrc && el.videoWidth > 0 && el.videoHeight > 0) {
              row.width = el.videoWidth;
              row.height = el.videoHeight;
            }
            return row;
          }
          const row = media(el.currentSrc, "player", kind, active);
          // A one-shot request is stricter than the manual list. Track
          // actual video elements, even when their current src is unusable.
          // Never guess from the first link, audio track or poster.
          if (large && win === window) {
            const usable = eligible && el.currentSrc && !el.error;
            players.push({active, row: usable ? row : null, blob: usable && /^blob:/i.test(el.currentSrc)});
          }
          media(el.getAttribute("src"), el.currentSrc ? "source" : "player", format(el.getAttribute("type")) || kind,
                !el.currentSrc && active, declaredRole(el));
          each(el, "source[src]", 48, src => {
            media(src.getAttribute("src"), "source", format(src.getAttribute("type")) || kind, false, declaredRole(src));
          });
        });
      }
      if (protectedMedia) return { items: [], hasVideo, blobOnly: false, protectedMedia: true };
      for (const [win, doc] of docs) {
        each(doc, "meta[content]", 256, tag => {
          const key = (tag.getAttribute("property") || tag.getAttribute("name") ||
                       tag.getAttribute("itemprop") || "").trim().toLowerCase();
          if (/^(?:og:(?:audio|video)(?::(?:url|secure_url))?|twitter:player:stream|contenturl)$/.test(key))
            offer(tag.getAttribute("content"), doc, "meta", format(tag.getAttribute("type")), false, false, declaredRole(tag));
        });
        try {
          const all = win.performance.getEntriesByType("resource");
          // Keep early manifests visible after prolonged playback, even if
          // later entries consist of hundreds of individual media segments.
          const recent = all.slice(-1200).reverse();
          if (all.length > 1200) recent.push(...all.slice(0, Math.min(128, all.length - 1200)));
          const rest = [];
          for (const entry of recent) {
            try {
              const initiator = (entry.initiatorType || "").toLowerCase();
              if (!["fetch","xmlhttprequest","video","audio","link","other",""].includes(initiator)) continue;
              if (typeof entry.name !== "string" || entry.name.length > 16384) continue;
              const path = entry.name.split(/[?#]/, 1)[0];
              if (piece.test(path)) continue;
              if (/\.(m3u8|mpd)$/i.test(path)) {
                offer(entry.name, doc, "performance");
                continue;
              }
              // Read only the MIME, if exposed on the page's own timing
              // entry. Never fetch a response or inspect network headers.
              if (!/\.[^/.]+$/.test(path)) {
                const hint = format(entry.contentType) || format(entry.mimeType);
                if (hint) offer(entry.name, doc, "performance", hint);
                continue;
              }
              if (!(entry.encodedBodySize > 0 && entry.encodedBodySize < 2048)) rest.push(entry.name);
            } catch (_) { /* A single unavailable entry must not hide other playlists. */ }
          }
          for (const name of rest) offer(name, doc, "performance");
        } catch (_) { /* Resource Timing can be unavailable */ }
      }
      for (const [win, doc] of docs) {
        each(doc, "a[href]", 2000, a => {
          if (shown(a, win)) offer(a.getAttribute("href"), doc, "link", format(a.getAttribute("type")), false,
                                   a.hasAttribute("download"), declaredRole(a));
        });
      }
      const playing = players.filter(x => x.active);
      const choice = playing.length === 1 ? playing[0] : players.length === 1 ? players[0] : null;
      if (choice && choice.row && choice.row.source === "player") choice.row.primary = true;
      if (players.length === 1 && choice && choice.blob && choice.active) {
        const lists = entries.filter(x => x.source === "performance" && x.kind === "hls");
        if (lists.length === 1) lists[0].primary = true;
      }
      return { items: entries, hasVideo, blobOnly: hasVideo && sawBlob && !direct, protectedMedia: false };
    })()
    """#

    private static let names = [
        "hls": "M3U8 播放列表", "video": "视频", "audio": "音频", "file": "文件", "dash": "DASH 清单",
    ]
    private static let labels = [
        "player": "播放器", "source": "备选媒体", "meta": "网页信息", "link": "下载链接", "performance": "已加载资源",
    ]
    private static let unwantedPattern = try? NSRegularExpression(pattern: unwanted, options: .caseInsensitive)
    private static let fragmentPattern = try? NSRegularExpression(pattern: fragment, options: .caseInsensitive)
    private static let piecePattern = try? NSRegularExpression(pattern: piece, options: .caseInsensitive)
    private static let mimePattern = try? NSRegularExpression(pattern: hlsMIME, options: .caseInsensitive)
    private static let namedRoot = try? NSRegularExpression(
        pattern: #"(^|[._-])(master|multivariant)([._-]playlist)?([.]m3u8)?$"#, options: .caseInsensitive)

    /// Parsing is local and synchronous. Reject local names and IP literals
    /// without DNS lookups. No query values are decoded, logged or displayed.
    private static func publicHTTP(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil,
            let raw = url.host, !raw.isEmpty
        else { return false }
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.contains("%"), !host.hasSuffix(".") else { return false }
        var v4 = in_addr(), v6 = in6_addr()
        if inet_aton(host, &v4) == 1 {
            let ip = UInt32(bigEndian: v4.s_addr)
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
        if inet_pton(AF_INET6, host, &v6) == 1 {
            return withUnsafeBytes(of: v6) { bytes in
                guard bytes[0] & 0xe0 == 0x20 else { return false }
                if bytes[0] == 0x20 && bytes[1] == 0x02 { return false }
                if bytes[0] == 0x20 && bytes[1] == 0x01 {
                    if bytes[2] == 0 && bytes[3] == 0 { return false }
                    if bytes[2] == 0x0d && bytes[3] == 0xb8 { return false }
                }
                return true
            }
        }
        return host.contains(".") && !host.contains(":")
            && ![".localhost", ".local", ".localdomain", ".internal", ".lan", ".home.arpa", ".onion"]
                .contains(where: { host.hasSuffix($0) })
    }

    private static func matches(_ regex: NSRegularExpression?, _ text: String) -> Bool {
        regex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    // Limit automatic work-page downloads to the actual current video or a
    // unique observed HLS playlist for the active blob player. Ordinary manual
    // capture continues to show all sources via parse(_:page:).
    static func workMedia(_ raw: Any, page: URL) -> (items: [RenderedItem], primary: RenderedItem?) {
        guard let snapshot = raw as? [String: Any], let rows = snapshot["items"] as? [[String: Any]],
            snapshot["protectedMedia"] as? Bool != true
        else { return ([], nil) }
        let media = rows.prefix(400).filter { row in
            guard let source = row["source"] as? String, row["videoSource"] as? Bool != false else { return false }
            return ["player", "source", "performance"].contains(source)
        }
        let items = parse(["items": media], page: page).filter {
            ($0.kind == "video" || $0.kind == "hls") && $0.url.scheme == "https"
        }
        let chosen = media.filter { $0["primary"] as? Bool == true }
        guard chosen.count == 1, let row = chosen.first, let value = row["url"] as? String,
            let match = items.first(where: { $0.id == value }),
            row["source"] as? String == "player" || (row["source"] as? String == "performance" && match.kind == "hls")
        else { return (items, nil) }
        return (items, match)
    }

    static func parse(_ raw: Any, page: URL) -> [RenderedItem] {
        guard publicHTTP(page), let snapshot = raw as? [String: Any],
            snapshot["protectedMedia"] as? Bool != true, let rows = snapshot["items"] as? [[String: Any]]
        else { return [] }
        var ranked = [String: (rank: Int, order: Int, item: RenderedItem)]()
        for (index, row) in rows.prefix(400).enumerated() {
            guard let value = row["url"] as? String, value.utf8.count <= 16384,
                !value.isEmpty, !value.hasPrefix("#"), !value.contains("\\"),
                value.rangeOfCharacter(from: .controlCharacters) == nil,
                let source = row["source"] as? String, let origin = labels[source],
                let resolved = URL(string: value, relativeTo: page)?.absoluteURL,
                let url = URL(string: String(resolved.absoluteString.prefix(while: { $0 != "#" }))),
                publicHTTP(url)
            else { continue }
            let path = url.path(percentEncoded: false)
            guard !matches(unwantedPattern, (url.host ?? "") + path), !matches(piecePattern, path) else { continue }
            let ext = (path as NSString).pathExtension.lowercased()
            let player = source == "player" || source == "source"
            var kind = byExtension[ext]
            if ext.isEmpty {
                guard url.absoluteString != String(page.absoluteString.prefix(while: { $0 != "#" })) else { continue }
                let mime = [row["mimeType"], row["contentType"]].compactMap { $0 as? String }
                    .map { String($0.prefix(while: { $0 != ";" })).trimmingCharacters(in: .whitespacesAndNewlines) }
                let hint = row["kind"] as? String ?? ""
                if mime.contains(where: { matches(mimePattern, $0) }) {
                    kind = "hls"
                } else if hint == "hls" || hint == "dash" || (player && ["video", "audio"].contains(hint)) {
                    kind = hint
                } else if source == "link", row["explicit"] as? Bool == true { kind = "file" }
            }
            guard let kind, let description = names[kind], kind != "file" || source == "link" else { continue }
            if kind != "hls" && kind != "dash" && matches(fragmentPattern, path) { continue }
            if source == "performance" && ext == "aac" { continue }
            let active = source == "player" && row["active"] as? Bool == true
            let role = kind == "hls" ? (row["playlistType"] as? String ?? "").lowercased() : ""
            let master = role == "master" || role == "multivariant"
            let variant = role == "variant" || role == "child"
            // A conventional filename is useful for ordering only. Without a
            // declared role it says nothing definite about alternate tracks.
            let rank: Int
            if master { rank = 0 }
            else if kind == "hls" && role.isEmpty && matches(namedRoot, url.lastPathComponent) { rank = 1 }
            else if active && (kind == "video" || kind == "hls") { rank = 2 }
            else if kind == "hls" { rank = variant ? 4 : 3 }
            else if active { rank = 5 }
            else if source == "player" { rank = 6 }
            else if source == "source" { rank = 7 }
            else { rank = kind == "file" ? 10 : kind == "dash" ? 9 : 8 }
            let title = master ? "M3U8 主清单（页面标注）" : variant ? "M3U8 子清单（页面标注）" : description
            var item = RenderedItem(url: url, kind: kind, label: (active ? "正在播放" : origin) + " · " + title)
            if source == "player", let width = row["width"] as? Int, let height = row["height"] as? Int,
                (1...32768).contains(width), (1...32768).contains(height) {
                item.resolution = "\(width) × \(height)"
            }
            if let previous = ranked[item.id], previous.rank <= rank { continue }
            ranked[item.id] = (rank, index, item)
        }
        return ranked.values.sorted {
            $0.rank == $1.rank ? $0.order < $1.order : $0.rank < $1.rank
        }.map(\.item)
    }
}
