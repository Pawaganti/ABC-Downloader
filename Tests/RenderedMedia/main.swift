import Foundation

let page = URL(string: "https://player.example.invalid/works/view")!
if CommandLine.arguments.contains("--script") {
    print(RenderedMedia.script)
    exit(0)
}
func row(_ text: String, _ source: String = "performance", _ type: String = "video",
         active: Bool = false, explicit: Bool = false) -> [String: Any] {
    ["url": text, "source": source, "kind": type, "active": active, "explicit": explicit]
}
func check(_ condition: @autoclosure () -> Bool, _ description: String) {
    if !condition() { print("FAIL", description); exit(1) }
}
if CommandLine.arguments.contains("--snapshot") {
    let raw = try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())
    let items = RenderedMedia.parse(raw, page: page)
    check(items.map(\.kind) == ["hls","video","hls","audio","video","audio","dash","file"], "DOM order")
    check(items[1].label.contains("正在播放"), "active player")
    check(items[2].url.path == "/from-source", "MIME on extensionless source")
    check(items[0].url.query == "sig=A%2Fb+c&expires=1", "query string kept")
    check(items[0].label.contains("M3U8") && !items[0].label.contains("主清单"), "filename is not proof of master")
    check(items.allSatisfy { !$0.label.contains("sig") && !$0.label.contains("?") }, "private label")
    print("Offline DOM and Swift bridge passed")
    exit(0)
}
if CommandLine.arguments.contains("--playlists") {
    let raw = try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())
    let items = RenderedMedia.parse(raw, page: page)
    check(items.map(\.url.lastPathComponent) == [
        "declared", "master.M3U8", "playing.mp4", "live", "stream", "child.m3u8"
    ], "declarations and resource timing")
    check(items[0].label.contains("主清单（页面标注）"), "explicit role")
    check(items[1].label.contains("M3U8") && !items[1].label.contains("主清单"), "unknown role")
    check(items[2].label == "正在播放 · 视频", "active video priority")
    check(items[5].label.contains("子清单（页面标注）"), "explicit child")
    check(items[3].url.query == "p=A%2F%2B+%3D&n=2", "signed route untouched")
    check(items.filter { $0.kind == "hls" }.allSatisfy { $0.label.contains("M3U8") }, "recognizable M3U8")
    print("Playlist ranking and labels passed")
    exit(0)
}
let blocked = [
    "blob:https://player.example.invalid/abc.mp4", "file:///etc/file.mp4", "javascript:alert(1)",
    "https://example.invalid/captcha/index.js", "https://user:pw@cdn.example.invalid/clip.mp4",
    "https://[::1]/clip.mp4", "http://[::ffff:7f00:1]/file.mp4", "http://localhost/bad.mp4",
    "http://127.0.0.1/a.mp4", "http://10.0.0.2/a.mp4", "http://169.254.1.2/a.mp4",
    "http://2130706433/a.mp4", "https://192.168.1.2/a.mp4", "https://host.local/a.mp4",
    "http://host.internal/a.mp4", "https://localhost.localdomain/a.mp4",
    "https://ads.example.invalid/clip.mp4", "https://telemetry.example.invalid/data.mp4",
    "/captcha/ad.mp4", "/watch/part-201.mp4", "/session/init.mp4", "/drm/m.m3u8", "/clip.ts",
    "/clip.m4s", "/track.aac", "/image.jpg", "data:video/mp4,video.mp4", "/chunk023.mp4", "/api?ext=mp4",
    "/pre-roll/master.m3u8", "/adsdk/playlist.m3u8", "/vast/main.m3u8",
]
let rejected = RenderedMedia.parse(["items": blocked.map { row($0) }], page: page)
check(rejected.isEmpty, "irrelevant resources")
let allowed = [
    row("../movie.mp4?sig=x%2By+A#0"), row("/pack.zip", "link"), row("/film.m3u8"),
    row("https://player.example.invalid/movie.mp4?sig=x%2By+A", "player", "video", active:true),
    row("https://cdn.example.invalid/film.mpd"), row("/music.ogg", "meta"), row("/file", "link", "file", explicit:true),
    row("https://cdn.example.invalid/stream", "source", "hls"),
]
let items = RenderedMedia.parse(["items":allowed], page:page)
check(items.map(\.kind) == ["video","hls","hls","audio","dash","file","file"], "ranking and deduplication")
check(items.first?.url.absoluteString == "https://player.example.invalid/movie.mp4?sig=x%2By+A", "relative URL")
check(items[0].label == "正在播放 · 视频", "label order")
check(RenderedMedia.parse(["items":allowed, "protectedMedia":true], page:page).isEmpty, "protected player")
check(RenderedMedia.parse(["items":allowed], page:URL(string:"http://localhost/a")!).isEmpty, "internal page")
check(RenderedMedia.parse(NSNull(), page:page).isEmpty, "invalid data")
let native = [
    ["url": "/no-extension?expires=123", "source": "performance", "mimeType": " Audio/X-MpegURL; charset=UTF-8"],
    ["url": "/my-stream", "source": "performance", "contentType": "application/vnd.apple.mpegURL"],
    ["url": "/misleading.m4s", "source": "performance", "mimeType": "application/x-mpegURL"],
    ["url": "/piece.TS?a=1", "source": "player", "kind": "hls"],
    ["url": "/part.m4s/", "source": "source", "kind": "hls"],
    ["url": "/unknown", "source": "performance", "contentType": "application/octet-stream"],
    ["url": "/720p.m3u8", "source": "performance", "playlistType": "media"],
]
let lists = RenderedMedia.parse(["items":native],page:page)
check(lists.map(\.url.path) == ["/no-extension","/my-stream","/720p.m3u8"], "MIME and segment guard")
check(lists.allSatisfy { $0.kind == "hls" && !$0.label.contains("子清单") }, "a media list can stand alone")
print("Swift media parser checks passed")

let clip = "https://cdn.example.invalid/movie.mp4?sig=a%2Bb"
var video = row(clip, "player")
video["primary"] = true
video["width"] = 1920
video["height"] = 1080
var nonVideo = row("/audio.mp4", "player")
nonVideo["videoSource"] = false
let workRows = [row("/poster.mov", "link"), row("/metadata.mp4", "meta"), row("/extra.mp3", "player"), nonVideo, video]
let work = RenderedMedia.workMedia(["items": workRows], page: page)
check(work.items.map(\.id) == [clip] && work.primary?.id == clip, "only selected visible video is eligible")
check(work.primary?.resolution == "1920 × 1080", "resolution matches video metadata")
check(RenderedMedia.workMedia(["items": workRows, "protectedMedia": true], page: page).items.isEmpty, "protected work")
check(RenderedMedia.workMedia(["items": workRows + [video]], page: page).primary == nil, "ambiguous selection")
for source in ["link", "meta", "source", "performance"] {
    var other = video
    other["source"] = source
    check(RenderedMedia.workMedia(["items": [other]], page: page).primary == nil, "not a primary movie: " + source)
}
let list = ["url": "https://cdn.example.invalid/main.m3u8", "source": "performance", "primary": true] as [String: Any]
check(RenderedMedia.workMedia(["items": [list]], page: page).primary?.kind == "hls", "sole blob HLS")
print("Work video checks passed")
