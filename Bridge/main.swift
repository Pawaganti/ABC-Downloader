import AppKit
import Foundation

// The browser supplies a native-endian length followed by one UTF-8 JSON object.
func readExact(_ n: Int) -> Data? {
    var data = Data()
    while data.count < n {
        let chunk = FileHandle.standardInput.readData(ofLength: n - data.count)
        if chunk.isEmpty { return nil }
        data.append(chunk)
    }
    return data
}
func reply(_ dict: [String: Any]) {
    guard let bytes = try? JSONSerialization.data(withJSONObject: dict) else { return }
    var n = UInt32(bytes.count).littleEndian
    FileHandle.standardOutput.write(Data(bytes: &n, count: 4) + bytes)
}
func receive(_ object: [String: Any]) {
    let bundleID = "net.tidefetch.mac"
    if object["action"] as? String == "ping" {
        reply([
            "ok": true, "running": !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
        ])
        return
    }
    let quick = object["action"] as? String == "quick"
    guard quick || object["action"] as? String == "add", let raw = object["uri"] as? String,
        raw.utf8.count <= 100000, let u = URL(string: raw), u.scheme == "tidefetch", u.host == "add",
        let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems
    else {
        reply(["ok": false, "error": "请求格式错误"])
        return
    }
    let links = q.filter { $0.name == "url" }
    guard (1...100).contains(links.count),
        links.allSatisfy({ item in
            guard let s = item.value, let url = URL(string: s), url.host != nil, url.user == nil, url.password == nil
            else { return false }
            return ["https", "http"].contains(url.scheme?.lowercased() ?? "")
        })
    else {
        reply(["ok": false, "error": "请使用 HTTP 或 HTTPS 下载链接"])
        return
    }
    let app = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    guard Bundle(url: app)?.bundleIdentifier == bundleID else {
        reply(["ok": false, "error": "请在扩展设置中更新本机连接"])
        return
    }
    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TideFetch", isDirectory: true)
    let launchURL: URL
    if quick {
        do {
            guard object.count == 2 else { throw QuickHandoff.Failure.invalidRequest }
            launchURL = try QuickHandoff.issue(u, root: root)
        } catch QuickHandoff.Failure.invalidRequest {
            reply(["ok": false, "error": "一键下载参数无效"])
            return
        } catch {
            reply(["ok": false, "error": "无法写入本机下载请求，请检查ABC下载的数据目录。"])
            return
        }
    } else {
        launchURL = u
    }
    func revoke() {
        if quick { _ = QuickHandoff.consume(launchURL, root: root) }
    }
    var complete = false
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    NSWorkspace.shared.open([launchURL], withApplicationAt: app, configuration: config) { _, error in
        DispatchQueue.main.async {
            guard !complete else { return }
            if let error {
                revoke()
                reply(["ok": false, "error": error.localizedDescription])
            } else { reply(["ok": true]) }
            complete = true
        }
    }
    let deadline = Date().addingTimeInterval(12)
    while !complete && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    if !complete {
        complete = true
        revoke()
        reply(["ok": false, "error": "唤醒应用超时"])
    }
}
while let prefix = readExact(4) {
    let length = Int(prefix.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
    guard length > 0, length <= 500000, let bytes = readExact(length),
        let packet = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
    else { break }
    receive(packet)
}
