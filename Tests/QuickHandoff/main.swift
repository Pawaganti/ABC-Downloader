import Foundation

let fm = FileManager.default
let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("TideFetch")
let folder = root.appendingPathComponent("QuickHandoff")
func path(_ ticket: URL) -> URL { folder.appendingPathComponent(ticket.lastPathComponent) }
func mode(_ url: URL) throws -> Int { try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as! Int }
let base = "tidefetch://add?url=https%3A%2F%2Fmedia.example%2Fstream%3Ftoken%3Da%252Fb%252Bc%26v%3D2"
let valid = URL(string: base + "&media=video&referrer=https%3A%2F%2Fplayer.example%3A443%2F")!
let page = URL(string: "tidefetch://add?url=https%3A%2F%2Fwww.xinpianchang.com%2Fa10000001&referrer=https%3A%2F%2Fwww.xinpianchang.com%2F&page=1")!
let titled = URL(string: valid.absoluteString + "&title=%E9%9B%A8%E6%B6%A6%20%26%20%E5%85%88%E5%90%83%E9%A5%AD%2B2.0")!
for uri in [page, valid, titled, URL(string: base + "&hls=1&title=playlist")!, URL(string: base + "&hls=1")!, URL(string: base + "&referrer=http://localhost:8080&media=audio")!] {
    let ticket = try QuickHandoff.issue(uri, root: root)
    guard try mode(folder) == 0o700, try mode(path(ticket)) == 0o600 else { fatalError("permissions") }
    precondition(ticket.absoluteString == "tidefetch://quick/" + ticket.lastPathComponent)
    precondition(QuickHandoff.consume(URL(string: ticket.absoluteString + "?url=http://bad.example/")!, root: root) == nil)
    precondition(QuickHandoff.consume(uri, root: root) == nil)
    precondition(QuickHandoff.consume(ticket, root: root) == uri)
    precondition(!fm.fileExists(atPath: path(ticket).path))
    precondition(QuickHandoff.consume(ticket, root: root) == nil)
}
print("PASS private one-use tickets, URL fidelity, origin-only referrer, HLS and audio")

for uri in [
    page.absoluteString + "&title=bad", base + "&media=video&title=%2E%2E%2Fmovie",
    base + "&media=video&title=x&title=y", base + "&media=audio&title=%E2%80%AE",
    base + "&hls=1&title=%00", base + "&media=video&title=" + String(repeating:"b",count:513),
    page.absoluteString.replacingOccurrences(of: "a10000001", with: "profile"),
    page.absoluteString.replacingOccurrences(of: "www.xinpianchang.com", with: "other.example.org"),
    page.absoluteString.replacingOccurrences(of: "a10000001", with: "a1%3Fprivate%3D1"),
    base, base + "&hls=0", base + "&media=other", base + "&hls=1&media=audio",
    base + "&hls=1&url=http://bad.example/x", base + "&hls=1&hls=1", base + "&media=video&script=1",
    base + "&media=video&page=1", base + "&media=audio&referrer=https://site.example/private",
    base + "&hls=1&referrer=https://site.example/?q=42", base + "&hls=1&referrer=https://user@site.example/",
    "tidefetch://add?url=file:///tmp/a&media=video", "tidefetch://add?url=https://me:pass@site.example/a&hls=1",
    "tidefetch://add?url=blob:https://player.example/a&media=video", "tidefetch://add?url=https:///m&media=video",
    "tidefetch://quick?url=http://foo.example/&media=video"
] {
    do {
        _ = try QuickHandoff.issue(URL(string: uri)!, root: root)
        fatalError("Invalid request accepted")
    } catch QuickHandoff.Failure.invalidRequest {}
}
print("PASS rejected extra switches, duplicate URLs, credentials, private referrer paths and non-HTTP media")

let old = try QuickHandoff.issue(valid, root: root)
let expired = try QuickHandoff.issue(valid, root: root)
for item in [old, expired] {
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-180)], ofItemAtPath: path(item).path)
}
precondition(QuickHandoff.consume(expired, root: root) == nil)
let damaged = try QuickHandoff.issue(valid, root: root)
precondition(!fm.fileExists(atPath: path(old).path))
try Data((base + "&hls=1&path=~/").utf8).write(to: path(damaged))
precondition(QuickHandoff.consume(damaged, root: root) == nil)
let sym = try QuickHandoff.issue(valid, root: root)
let other = try QuickHandoff.issue(valid, root: root)
try fm.removeItem(at: path(sym))
try fm.createSymbolicLink(at: path(sym), withDestinationURL: path(other))
precondition(QuickHandoff.consume(sym, root: root) == nil)
precondition(QuickHandoff.consume(other, root: root) == valid)
print("PASS expired, malformed and symbolic-link tickets rejected, abandoned tickets removed")

for _ in 0..<32 {
    let shared = try QuickHandoff.issue(valid, root: root)
    let lock = NSLock()
    var winners = 0
    DispatchQueue.concurrentPerform(iterations: 32) { _ in
        if QuickHandoff.consume(shared, root: root) == valid { lock.withLock { winners += 1 } }
    }
    precondition(winners == 1)
}
print("PASS concurrent redemption has exactly one winner")
