import Foundation
let root = fm.temporaryDirectory.appendingPathComponent("TideFetch-Setup-" + UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
let source = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Extension")
let folder = try Bridge.exportBrowsers(source: source, to: root)
let second = try Bridge.exportBrowsers(source: source, to: root)
precondition(folder == second && folder.lastPathComponent == "Chromium")
for browser in ["Chromium", "Firefox"] {
    let bundle = folder.deletingLastPathComponent().appendingPathComponent(browser)
    for file in ["manifest.json","help.html","core.js","popup.html","help.css"] {
        precondition(fm.fileExists(atPath: bundle.appendingPathComponent(file).path))
    }
}
let local = folder.appendingPathComponent("core.js")
try Data("do-not-modify".utf8).write(to: local)
let alternative = try Bridge.exportBrowsers(source: source, to: root)
let unchanged = try String(contentsOf: local, encoding: .utf8)
precondition(folder != alternative && unchanged == "do-not-modify")
print("PASS visible Chromium + Firefox export, offline instructions, idempotence and edited files preserved")
precondition(!missingSaveAccess(root.path))
try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
precondition(missingSaveAccess(root.path))
try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
precondition(!missingSaveAccess(root.appendingPathComponent("not-yet-created").path))
print("PASS writable/denied/missing folders distinguished")
let old = root.appendingPathComponent(UUID().uuidString + ".mp4")
try Data("not-reencoded".utf8).write(to: old)
var job = Job(url:URL(string:"https://example.test/film.mp4")!,name:old.lastPathComponent,directory:root.path,phase:.done,file:old)
try job.renameCompletedFile(to: "小城丨午后时光-dir-广告片:餐饮食品视频-新片场 [4K]")
precondition(job.name == "小城丨午后时光-dir-广告片_餐饮食品视频-新片场 [4K].mp4")
let reloaded = try JSONDecoder().decode(Job.self,from: JSONEncoder().encode(job))
precondition(reloaded.resolvedFile?.lastPathComponent == job.name)
let collision = root.appendingPathComponent("已有.mp4")
try Data("existing".utf8).write(to: collision)
do { try job.renameCompletedFile(to: "已有");fatalError() } catch {}
let content = try String(contentsOf:job.resolvedFile!,encoding:.utf8)
let other = try String(contentsOf:collision,encoding:.utf8)
precondition(content=="not-reencoded" && other=="existing")
print("PASS same-folder rename, disk/queue/bookmark agree, no overwrite")

let sample = URL(string: "https://cdn.example.org/8ff40625-b520-5a22-bac5-4675eaef0225.mp4")!
let workPage = URL(string:"https://www.xinpianchang.com/a10000001")!
let fullTitle = "示例集团2025年大事记-宣传片:企业形象视频-新片场"
let expectedStem = "示例集团2025年大事记-宣传片_企业形象视频-新片场"
let web = Request(text: sample.absoluteString, source: workPage, title: fullTitle, websiteSession: true)
let ext = Request(text: sample.absoluteString, source: URL(string: "https://www.xinpianchang.com/"), title: fullTitle, external: true)
precondition(MediaName.stem("广告片:地产/金融视频-新片场.MP4.mp4") == "广告片_地产_金融视频-新片场")
precondition(MediaName.finalName(expectedStem + " [4K]",resolution:"1080p",ext:"mp4") == expectedStem + " [1080p].mp4")
precondition(MediaName.stem("https://secret.example/?token=secret")==nil)
precondition(MediaName.stem(sample.deletingPathExtension().lastPathComponent)==nil)
precondition(web.mediaName(for: sample, type: .hls)?.filename == expectedStem + ".mp4")
precondition(web.mediaName(for: sample, type: .page)==nil)
if let videoPath = ProcessInfo.processInfo.environment["SAMPLE_1080"] {
    let probe = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Vendor/ffprobe").path
    for (idx,req) in [web, ext].enumerated() {
        let title = req.mediaName(for: sample, type:.direct)!
        let file = root.appendingPathComponent(UUID().uuidString + ".mp4")
        try fm.copyItem(at: URL(fileURLWithPath:videoPath), to:file)
        var test = Job(url:sample, source:req.source, name:title.filename, customName:true, directory:root.path, websiteSession:req.websiteSession, browserMedia:req.external, browserTitle:title.base)
        let out = Organizer.namedMedia(test,file:file,probe:probe)
        precondition(out.name == expectedStem + " [1080p].mp4")
        test.browserTitle = nil
        test.name = "自定义.mp4"
        precondition(Organizer.namedMedia(test,file:file,probe:probe).name == "自定义.mp4")
        let saved = try Organizer.place(file,job:out,actions:[],base:root,scripts:false).0
        precondition(saved.lastPathComponent == expectedStem + " [1080p]" + (idx == 0 ? "" : " (1)") + ".mp4")
        print("PASS",req.external ? "extension" : "WebKit",saved.lastPathComponent)
    }
}
