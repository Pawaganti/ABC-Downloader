import Foundation

@main struct StoreTests {
    static let server = URL(string: CommandLine.arguments[1])!
    static let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    static let library = root.appendingPathComponent("Library")
    static let downloads = root.appendingPathComponent("Downloads")
    static var failures = 0

    static func check(_ value: Bool, _ label: String, detail: String = "") {
        print(value ? "PASS" : "FAIL", label, detail)
        if !value { failures += 1 }
    }
    static func spin(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { _ = RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.015))) }
    }
    static func wait(_ store: Store, _ label: String, _ timeout: Double = 8, until predicate: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < end { spin(0.02) }
        let passed = predicate()
        check(
            passed, label,
            detail: passed
                ? ""
                : store.jobs.map { "\($0.name):\($0.phase.rawValue):\($0.bytes):\($0.message)" }.joined(
                    separator: " | "))
    }
    static func job(_ path: String, type: SourceType = .direct) -> Job {
        Job(url: server.appendingPathComponent(path), name: path, type: type, directory: downloads.path, connections: 4)
    }
    static func configured(_ directory: URL) -> Store {
        let store = Store(root: directory)
        var settings = Preferences()
        settings.folder = downloads.path
        settings.yt = root.appendingPathComponent("yt-dlp").path
        settings.segments = 4
        settings.simultaneous = 3
        settings.actions.log = true
        settings.rules = [
            Rule(name: "zip", exts: "zip", path: downloads.appendingPathComponent("Packages").path),
            Rule(name: "pdf", mime: "application/pdf", path: downloads.appendingPathComponent("Docs").path),
            Rule(name: "report", names: "weekly.*", path: downloads.appendingPathComponent("Weekly").path),
            Rule(name: "media", exts: "mp4 webm", path: downloads.appendingPathComponent("Movies").path),
            Rule(name: "host", domains: "127.0.0.1", path: downloads.appendingPathComponent("%SOURCE_DOMAIN%").path),
        ]
        settings.rules[1].actions.dateFolder = true
        settings.rules[1].actions.domainPrefix = true
        store.apply(settings)
        store.start()
        return store
    }
    static func result(_ store: Store, _ sample: Job) -> Job? { store.jobs.first { $0.id == sample.id } }
    static func valid(_ store: Store, _ sample: Job, _ expected: Data) -> Bool {
        guard let done = result(store, sample), done.phase == .done,
            let url = done.resolvedFile, url.path.hasPrefix(downloads.path + "/"),
            let data = try? Data(contentsOf: url), data == expected
        else { return false }
        return done.total == Int64(expected.count) && done.bytes == done.total
    }

    // Reproduce an existing failed "video page" job next to a completed MP4.
    // Only the interactive WebKit lookup is stubbed. All transfers use the local fixture.
    static func testWorkCapture(_ expectedClip: Data) throws {
        let queue = configured(root.appendingPathComponent("Works"))
        defer { queue.stop() }
        let origin = URL(string: "https://www.xinpianchang.com/")!
        for title in ["", "新片场视频 20260101 [4K] (4)", "安全验证", "加载中...", "a10000001"] {
            let link = "https://media.xpccdn.com/12345678-1234-1234-1234-123456789000.mp4"
            let suffix = title.isEmpty ? "" : "&title=" + title.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            let req = URL(string: "tidefetch://add?url=" + link + "&media=video" + suffix)!
            queue.receive(try QuickHandoff.issue(req, root: queue.root))
            guard case .add = queue.panel else { fatalError("unconfirmed title was accepted") }
            check(queue.jobs.isEmpty, "missing or placeholder title cannot create a job")
            queue.panel = nil
        }
        let work = origin.appendingPathComponent("a10000001")
        let second = origin.appendingPathComponent("a10000002")
        let originalFile = downloads.appendingPathComponent("原文件.mp4")
        try expectedClip.write(to: originalFile)
        let existing = Job(url: server.appendingPathComponent("original.mp4"), source: work,
                           name: originalFile.lastPathComponent, directory: downloads.path,
                           phase: .done, bytes: Int64(expectedClip.count), total: Int64(expectedClip.count),
                           file: originalFile)
        let failed = Job(url: work, source: origin, name: work.lastPathComponent, type: .page,
                         directory: downloads.path, phase: .failed, message: "网页提取失败", autoDetect: false)
        queue.enqueue([existing, failed])
        var resolutions = [URL]()
        func media(_ name: String, _ source: URL, hls: Bool = false) -> Request {
            Request(text: server.appendingPathComponent(name).absoluteString, source: source,
                    title: hls ? "分片作品.mp4" : "重试作品.mp4", hls: hls, websiteSession: false)
        }
        queue.resolveWork = { page, done in
            resolutions.append(page)
            let req = page == work ? media("resolved-work.mp4", work) : media("resolved-playlist", second, hls: true)
            DispatchQueue.main.async { done(.success(req)) }
            return {}
        }
        queue.resume([failed.id])
        wait(queue, "retry of failed work finishes on the same row") { result(queue, failed)?.phase == .done }
        let recovered = result(queue, failed)
        check(resolutions == [work] && queue.jobs.count == 2 && queue.panel == nil
              && recovered?.source == work && recovered?.type == .direct && recovered?.name == "重试作品.mp4"
              && valid(queue, failed, expectedClip) && valid(queue, existing, expectedClip)
              && result(queue, existing)?.file == originalFile, "retry uses player title and bytes, keeps old file")

        let publicURI = URL(string: "tidefetch://add?url=https%3A%2F%2Fwww.xinpianchang.com%2Fa10000002"
                            + "&referrer=https%3A%2F%2Fwww.xinpianchang.com%2F&page=1")!
        var selection: ((Result<Request, Error>) -> Void)?
        queue.resolveWork = { page, done in
            selection = done
            return { done(.failure(URLError(.cancelled))) }
        }
        queue.receive(publicURI)
        let previous = selection
        spin(0.05)
        check(queue.panel == nil && queue.jobs.count == 2 && selection != nil && resolutions == [work],
              "legacy extension page request waits for a user selection")
        selection = nil
        let ticket = try QuickHandoff.issue(publicURI, root: queue.root)
        queue.receive(ticket)
        queue.receive(ticket)
        previous?(.success(media("wrong-work.mp4", second)))
        spin(0.1)
        check(queue.jobs.count == 2 && selection != nil, "new picker waits, ignores stale picker callbacks")
        selection?(.success(media("resolved-playlist", second, hls: true)))
        wait(queue, "work ticket routes an extensionless HLS player to the stream engine") {
            queue.jobs.count == 3 && queue.jobs.first?.phase == .done
        }
        let hls = queue.jobs[0]
        check(queue.panel == nil && resolutions == [work] && hls.source == second && hls.type == .hls
              && valid(queue, hls, Data("header.mp4chunk1.m4schunk2.m4s".utf8)), "one ticket, one merged work")

        let wrong = Job(url: origin.appendingPathComponent("a100"), name: "a100", type: .page,
                        directory: downloads.path)
        queue.resolveWork = { _, done in
            DispatchQueue.main.async { done(.success(media("wrong-work.mp4", second))) }
            return {}
        }
        queue.enqueue([wrong])
        wait(queue, "a different work cannot replace this job") { result(queue, wrong)?.phase == .failed }
        let paused = Job(url: origin.appendingPathComponent("a101"), name: "a101", type: .page,
                         directory: downloads.path)
        var pending: ((Result<Request, Error>) -> Void)?
        var cancelled = false
        queue.resolveWork = { _, done in
            pending = done
            return { cancelled = true; done(.failure(URLError(.cancelled))) }
        }
        queue.enqueue([paused])
        wait(queue, "capture currently waiting for the player") { pending != nil }
        queue.pause([paused.id])
        pending?(.success(media("cancelled-work.mp4", paused.url)))
        spin(0.1)
        check(cancelled && result(queue, paused)?.phase == .paused && result(queue, paused)?.url == paused.url,
              "pause cancels player lookup and ignores late results")
    }

    static func testQuickTitles(_ clip: Data) throws {
        let directory = root.appendingPathComponent("QuickTitles")
        let queue = configured(directory)
        let playlist = Data("header.mp4chunk1.m4schunk2.m4s".utf8)
        let basename = "示例集团_年度:2025"
        let title = "示例集团_年度_2025"
        let first = "628b80c2-a19b-53d2-9957-43fbe588354b.mp4"
        let second = "fff75b3d-7378-5240-9845-2c324c86b861.mp4"
        let third = "e13fd4e8-c502-5def-8510-b3b0fda6fbc9"
        // The title is a Unicode stem, not a requested path or file extension.
        func send(_ path: String, _ stem: String, hls: Bool = false) throws {
            var c = URLComponents(string: "tidefetch://add")!
            c.queryItems = [
                URLQueryItem(name: "url", value: server.appendingPathComponent(path).absoluteString),
                URLQueryItem(name: "referrer", value: "https://example.org/"),
                URLQueryItem(name: hls ? "hls" : "media", value: hls ? "1" : "video"),
                URLQueryItem(name: "title", value: stem),
            ]
            let uri = URL(string: c.url!.absoluteString.replacingOccurrences(of: "+", with: "%2B"))!
            let ticket = try QuickHandoff.issue(uri, root: queue.root)
            queue.receive(ticket)
            check(queue.panel == nil && queue.jobs.first?.name.hasPrefix(safeName(stem)) == true,
                  "quick task immediately displays title: " + stem)
        }
        try send(first, basename)
        wait(queue, "first titled CDN transfer complete") { queue.jobs.first?.phase == .done }
        try send(second, basename)
        try send(third, "预告 & 花絮 + 100%")
        try send("title.m3u8", "分片作品 2.0", hls: true)
        try send("title-playlist", "无后缀清单", hls: true)
        try send("title-sniff", "自动识别播放列表 2.0")
        wait(queue, "all titled jobs complete") {
            queue.jobs.count == 6 && queue.jobs.allSatisfy { $0.phase == .done }
        }
        queue.stop()
        let reopened = Store(root: directory)
        func saved(_ path: String, _ name: String, _ type: SourceType, _ bytes: Data) {
            let result = reopened.jobs.first { $0.url.lastPathComponent == path }
            check(result?.name == name && result?.resolvedFile?.lastPathComponent == name
                  && result?.type == type && result.map { valid(reopened, $0, bytes) } == true,
                  "queue and file preserve title after restart: " + name,
                  detail: result?.name == name ? "" : "got " + (result?.name ?? "missing"))
        }
        saved(first, title + ".mp4", .direct, clip)
        saved(second, title + " (1).mp4", .direct, clip)
        saved(third, "预告 & 花絮 + 100%.mp4", .direct, clip)
        saved("title.m3u8", "分片作品 2.0.mp4", .hls, playlist)
        saved("title-playlist", "无后缀清单.mp4", .hls, playlist)
        saved("title-sniff", "自动识别播放列表 2.0.mp4", .hls, playlist)
    }

    static func main() throws {
        let folder = downloads.appendingPathComponent("Packages")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = folder.appendingPathComponent("花束素材.zip")
        let sentinel = Data("user-file".utf8)
        try sentinel.write(to: existing)
        // A completed record from an older version must survive launch, settings and stop verbatim.
        let archive = root.appendingPathComponent("Older")
        try fm.createDirectory(at:archive, withIntermediateDirectories:true)
        let old = Job(url:server.appendingPathComponent("original.mp4"),
                      name:"新片场视频 20260101 [4K] (5).mp4",directory:folder.path,phase:.done,file:existing)
        let object = try JSONSerialization.jsonObject(with:JSONEncoder().encode(old))
        let data = try JSONSerialization.data(withJSONObject:["jobs":[object],"plans":[]], options:[.prettyPrinted])
        let ledger = archive.appendingPathComponent("Queue.json")
        try data.write(to:ledger)
        let legacyStore = configured(archive)
        legacyStore.stop()
        let unchanged = try Data(contentsOf:ledger)
        let unchangedFile = try Data(contentsOf:existing)
        check(unchanged == data && unchangedFile == sentinel && legacyStore.jobs.first?.name == old.name,
              "legacy completed name, queue bytes and file bytes unchanged on launch and stop")
        let store = configured(library)
        let parser = store.root.appendingPathComponent("Parser")
        try fm.createDirectory(at: parser, withIntermediateDirectories: true)
        let view = parser.appendingPathComponent("library-v1.json")
        let pid = UUID()
        let snapshot: [[String: Any]] = [["id":pid.uuidString,"name":"分窗口样片.mp4","origin":"video",
            "phase":"running","path":"","speed":888,"size":1024,"count":30,"live":false,"created":123]]
        try JSONSerialization.data(withJSONObject: snapshot).write(to:view, options:.atomic)
        store.refreshParser()
        wait(store,"load parser UI only") { store.library.count == 1 }
        store.selected = [pid]
        check(store.jobs.isEmpty && store.picked.first?.name == "分窗口样片.mp4" && store.totalSpeed == 888,
              "parser projection appears in library and selection without a native job")
        store.flush()
        let initialLedger = try Data(contentsOf: store.ledgerPath)
        let marker = Date(timeIntervalSince1970: 123456789)
        try fm.setAttributes([.modificationDate:marker],ofItemAtPath:store.ledgerPath.path)
        store.pause([pid])
        store.flush()
        let after = try Data(contentsOf: store.ledgerPath)
        let commands = try fm.contentsOfDirectory(atPath: parser.path).filter { $0.hasPrefix("control-") }
        let attrs = try fm.attributesOfItem(atPath:store.ledgerPath.path)
        check(attrs[.modificationDate] as? Date == marker && commands.count == 1 && initialLedger == after && !String(decoding:after,as:UTF8.self).contains("分窗口"),
              "projected command leaves native ledger unchanged")
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath:view.path)
        store.refreshParser()
        wait(store,"offline parser not shown as running") { store.picked.first?.phase == .paused && store.totalSpeed == 0 }
        try Data("[]".utf8).write(to:view,options:.atomic)
        store.refreshParser()
        wait(store,"parser cleared its display") { store.library.isEmpty }
        store.selected = []
        let a = job("asset1")
        let b = job("asset2")
        let report = job("report")
        let weekly = job("weekly.dat")
        let hls = job("movie.m3u8", type: .hls)
        let page = job("web", type: .page)
        var manual = job("custom")
        manual.manualDirectory = true
        manual.customName = true
        manual.name = "自选名称.bin"
        let auto = job("stream")
        let batch = [a, b, report, weekly, manual, hls, page, auto]
        store.enqueue(batch)
        wait(store, "all mixed downloads complete") { store.jobs.allSatisfy { $0.phase == .done } }
        let checkSentinel = try Data(contentsOf: existing) == sentinel
        let names = Set([result(store, a)?.name, result(store, b)?.name].compactMap { $0 })
        let first = valid(store, a, Data(String(repeating: "package-asset1", count: 2048).utf8))
        let second = valid(store, b, Data(String(repeating: "package-asset2", count: 2048).utf8))
        check(
            first && second && checkSentinel && names == ["花束素材 (1).zip", "花束素材 (2).zip"],
            "three identical filenames preserved", detail: names.sorted().joined(separator: " / "))
        check(
            result(store, a)?.mime == "application/zip" && result(store, a)?.category == store.prefs.rules[0].id
                && result(store, a)?.file?.deletingLastPathComponent().path == folder.path,
            "Content-Disposition + extension route")
        let pdfPath = downloads.appendingPathComponent("Docs/" + dateString() + "/127.0.0.1_summary.dat")
        check(
            valid(store, report, Data("Report".utf8)) && result(store, report)?.file?.path == pdfPath.path,
            "MIME rule, domain prefix, date folder")
        check(
            result(store, weekly)?.file?.deletingLastPathComponent().lastPathComponent == "Weekly", "filename matching")
        check(
            result(store, manual)?.file?.path == downloads.appendingPathComponent("自选名称.bin").path,
            "manual filename and directory")
        check(
            valid(store, hls, Data("header.mp4chunk1.m4schunk2.m4s".utf8))
                && result(store, hls)?.file?.deletingLastPathComponent().lastPathComponent == "Movies",
            "HLS playlist to file and automatic routing")
        check(
            valid(store, auto, Data("header.mp4chunk1.m4schunk2.m4s".utf8)) && result(store, auto)?.type == .hls,
            "extensionless HLS MIME routed to stream engine")
        check(
            valid(store, page, Data("WebVid".utf8)) && result(store, page)?.name == "Sample Movie.webm",
            "mock yt-dlp to file")
        let logs = try String(contentsOf: library.appendingPathComponent("downloads.jsonl"), encoding: .utf8)
        check(logs.split(separator: "\n").count == batch.count, "one completion event per file")
        store.filter = .category(store.prefs.rules[0].id)
        store.query = " (2)"
        check(store.filtered.count == 1, "category and search filters")
        let retry = job("retry")
        store.enqueue([retry])
        wait(store, "failed job surfaces HTTP error") { result(store, retry)?.phase == .failed }
        store.retryAll()
        wait(store, "retry keeps original job ID") { valid(store, retry, Data("retry-ok".utf8)) }
        let large = job("large")
        store.enqueue([large])
        wait(store, "partial transfer started") {
            (result(store, large)?.bytes ?? 0) > 65536 && result(store, large)?.phase == .running
        }
        store.pause([large.id])
        spin(0.25)
        let saved = result(store, large)?.bytes ?? 0
        check(saved > 0 && saved < 4_194_304 && result(store, large)?.phase == .paused, "pause retains partial bytes")
        store.resume([large.id])
        let pattern = Data((0...255).map(UInt8.init))
        var expected = Data()
        for _ in 0..<16384 { expected.append(pattern) }
        wait(store, "resumed data matches byte for byte") { valid(store, large, expected) }
        check(
            result(store, large)?.file?.deletingLastPathComponent().lastPathComponent == "127.0.0.1",
            "host matching and placeholder")
        let plan = Schedule(name: "due", date: Date().addingTimeInterval(0.5))
        var task = job("asset3")
        task.phase = .planned
        task.schedule = plan.id
        store.savePlan(plan)
        store.enqueue([task])
        check(result(store, task)?.phase == .planned, "scheduled transfer initially held")
        wait(store, "scheduled transfer starts and closes queue") {
            result(store, task)?.phase == .done && store.plans.first(where: { $0.id == plan.id })?.status == "finished"
        }
        let previous = store.jobs.compactMap(\.file)
        check(previous.count == batch.count + 3, "every completed record has a file")
        var unfinished = Job(url:URL(string:"https://www.youtube.com/watch?v=fixture")!, name:"未完成", directory:folder.path, phase:.paused)
        unfinished.category = a.category
        store.jobs.append(unfinished)
        store.filter = .site("YouTube")
        check(store.filtered.map(\.id) == [unfinished.id], "source filter scopes native items")
        store.forgetHistory([a.id, unfinished.id])
        check(store.jobs.contains(unfinished) && result(store,a) == nil, "forget does not cancel paused work")
        store.jobs.removeAll { $0.id == unfinished.id }
        store.filter = .all
        store.persist()
        check(previous.allSatisfy { fm.fileExists(atPath: $0.path) }, "remove history preserves files")
        store.stop()

        let reopened = Store(root: library)
        check(
            reopened.jobs.allSatisfy { $0.phase == .done && $0.resolvedFile != nil }
                && reopened.jobs.count == previous.count - 1, "history survives restart")
        reopened.prefs.simultaneous = 1
        reopened.start()
        let firstBig = job("largeA")
        let nextBig = job("largeB")
        // FIFO transfer order must match the order in which links were pasted.
        reopened.enqueue([firstBig, nextBig])
        wait(reopened, "one active and one waiting before quit") {
            (result(reopened, firstBig)?.bytes ?? 0) > 65536 && result(reopened, firstBig)?.phase == .running
                && result(reopened, nextBig)?.phase == .waiting
        }
        reopened.stop()
        spin(0.25)
        let resumed = Store(root: library)
        let resumedJobs = [firstBig, nextBig].compactMap { result(resumed, $0)?.phase }
        check(
            resumedJobs == [.waiting, .waiting], "shutdown cancellation does not overwrite saved state",
            detail: resumedJobs.map(\.rawValue).joined(separator: ","))
        resumed.start()
        wait(resumed, "restart resumes both queued and in-flight jobs", 6) {
            valid(resumed, firstBig, expected) && valid(resumed, nextBig, expected)
        }
        resumed.stop()

        // Simulate a persisted snapshot taken during a post-download action.
        if let i = resumed.jobs.firstIndex(where: { $0.phase == .done }) {
            let placed = resumed.jobs[i]
            resumed.jobs[i].phase = .finishing
            resumed.flush()
            let recovered = Store(root: library)
            check(
                result(recovered, placed)?.phase == .done && result(recovered, placed)?.file == placed.file,
                "placed files do not download twice after interrupted post-actions")
        }
        check(previous.allSatisfy { fm.fileExists(atPath: $0.path) }, "no prior file lost during restarts")
        let restored = Store(root: library)
        restored.start()
        var changed = job("assetXYZ")
        changed.manualDirectory = true
        changed.directory = existing.path
        restored.enqueue([changed])
        wait(restored, "file placement error is surfaced") { result(restored, changed)?.phase == .failed }
        if let i = restored.index(changed.id) {
            restored.jobs[i].directory = downloads.path
            restored.resume([changed.id])
            wait(restored, "relocation reuses staged file") {
                valid(restored, changed, Data(String(repeating: "package-assetXYZ", count: 2048).utf8))
            }
        }
        let missed = Schedule(name: "past", date: Date().addingTimeInterval(-100))
        restored.savePlan(missed)
        var later = job("assetLater")
        later.schedule = missed.id
        later.phase = .planned
        restored.enqueue([later])
        restored.stop()
        let next = Store(root: library)
        check(
            next.plans.first(where: { $0.id == missed.id })?.status == "missed"
                && result(next, later)?.phase == .planned, "missed queue does not silently start")
        next.runPlan(missed.id, skip: true)
        check(result(next, later)?.phase == .paused, "skip pauses missed downloads")
        let bridge = URL(string: "tidefetch://add?url=https%3A%2F%2Fexample.org%2Fa%3Fb%3D%252B%26t%3D1&hls=1")!
        check(
            Request.parse(bridge)?.text == "https://example.org/a?b=%2B&t=1" && Request.parse(bridge)?.hls == true,
            "URL bridge preserves signed parameters")
        let malicious = URL(string: "tidefetch://add?url=file%3A%2F%2F%2Ftmp%2Fdownload")!
        check(Request.parse(malicious) == nil, "browser input must be an HTTP(S) URL")
        let actionsRoot = root.appendingPathComponent("actions")
        try fm.createDirectory(at: actionsRoot, withIntermediateDirectories: true)
        let f = actionsRoot.appendingPathComponent("video '$ test.mp4")
        try Data("mock-mp4".utf8).write(to: f)
        let action = actionsRoot.appendingPathComponent("selected.sh")
        try Data(#"printf "%s" "$FILE_NAME" > "$FILE_DIR/report""#.utf8).write(to: action)
        let instructions = Actions(scriptPath: action.path)
        let reportFile = actionsRoot.appendingPathComponent("report")
        try Organizer.runActions(file: f, job: later, actions: [instructions], scripts: false)
        check(!fm.fileExists(atPath: reportFile.path), "disabled actions never start scripts")
        try Organizer.runActions(file: f, job: later, actions: [instructions], scripts: true)
        let resultText = try String(contentsOf: reportFile, encoding: .utf8)
        check(resultText == f.lastPathComponent, "local script receives data as arguments and environment")
        let brokenRoot = root.appendingPathComponent("recovery")
        let initial = Store(root: brokenRoot)
        initial.flush()
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: initial.prefsPath)) as! [String: Any]
        var rules = obj["rules"] as! [Any]
        rules[0] = ["corrupt": "field"]
        obj["rules"] = rules
        try JSONSerialization.data(withJSONObject: obj).write(to: initial.prefsPath)
        let salvaged = Store(root: brokenRoot)
        check(
            salvaged.prefs.rules.count == initial.prefs.rules.count - 1, "one broken category does not reset the others"
        )
        let backups = try fm.contentsOfDirectory(atPath: brokenRoot.path)
        check(backups.contains { $0.hasSuffix(".bak") }, "backup retained when settings are damaged")
        // This CDN accepts the real page origin and HTTP ranges, not a bare GET.
        // Exercise the production queue's routing with the web-session flag set.
        let mediaQueue = configured(root.appendingPathComponent("MediaQueue"))
        var expectedClip = Data()
        for value in 0...255 { expectedClip.append(Data(repeating: UInt8(value), count: 4096)) }
        var length = UInt32(expectedClip.count).bigEndian
        var header = withUnsafeBytes(of: &length) { Data($0) }
        header.append(Data("ftypisom".utf8))
        expectedClip.replaceSubrange(0..<header.count, with: header)
        for count in [1, 4] {
            var settings = mediaQueue.prefs
            settings.segments = count
            mediaQueue.apply(settings)
            var captured = job("web-capture-\(count).mp4")
            captured.source = URL(string: CommandLine.arguments[3])
            captured.websiteSession = true
            captured.autoDetect = false
            // A saved job may have a stale per-item value. Follow the user's preference.
            captured.connections = count == 1 ? 4 : 1
            mediaQueue.enqueue([captured])
            wait(mediaQueue, "captured cross-origin MP4 completed with \(count) connection(s)") {
                result(mediaQueue, captured)?.phase == .done
            }
            let savedClip = result(mediaQueue, captured)
            check(valid(mediaQueue, captured, expectedClip) && savedClip?.file?.pathExtension == "mp4"
                  && savedClip?.connections == count && savedClip?.type == .direct
                  && savedClip?.file?.deletingLastPathComponent().lastPathComponent == "Movies",
                  "application/octet-stream MP4 stored unmodified in media directory (segments=\(count))")
        }
        mediaQueue.stop()
        let quick = configured(root.appendingPathComponent("Quick"))
        var focused = 0
        quick.focusWindow = { focused += 1 }
        var ref = URLComponents(string: CommandLine.arguments[3])!
        ref.path = "/"
        ref.query = nil
        ref.fragment = nil
        func link(_ path: String, hls: Bool = false) -> URL {
            var c = URLComponents(string: "tidefetch://add")!
            c.queryItems = [
                URLQueryItem(name: "url", value: server.appendingPathComponent(path).absoluteString),
                URLQueryItem(name: "referrer", value: ref.string!),
                URLQueryItem(name: hls ? "hls" : "media", value: hls ? "1" : "video"),
            ]
            return c.url!
        }
        func ticket(_ path: String, hls: Bool = false) throws -> URL {
            try QuickHandoff.issue(link(path, hls: hls), root: quick.root)
        }
        let firstClick = try ticket("one-click.mp4")
        quick.receive(firstClick)
        quick.receive(firstClick)
        quick.receive(try ticket("one-click.mp4"))
        check(quick.panel == nil && focused == 2 && quick.jobs.count == 1 && quick.jobs[0].phase == .running,
              "one click → activate and enqueue once, ignore duplicate and spent ticket")
        quick.receive(try ticket("signed", hls: true))
        quick.receive(try ticket("detected"))
        quick.receive(try ticket("login.mp4"))
        quick.receive(try ticket("no-extension"))
        wait(quick, "quick requests finish without confirmation") {
            quick.jobs.count == 5 && quick.jobs.allSatisfy { [.done, .failed].contains($0.phase) }
        }
        func from(_ path: String) -> Job? { quick.jobs.first { $0.url.lastPathComponent == path } }
        check(quick.panel == nil && from("one-click.mp4").map { valid(quick, $0, expectedClip) } == true,
              "one-click MP4 bytes unchanged")
        for path in ["signed", "detected"] {
            check(from(path)?.type == .hls && from(path)?.phase == .done && from(path)?.file?.pathExtension == "mp4",
                  "extensionless HLS dispatched automatically: " + path)
        }
        check(from("login.mp4")?.phase == .failed && from("login.mp4")?.message.contains("⌘G") == true
                && from("login.mp4")?.file == nil, "login HTML never saved as video")
        check(from("no-extension")?.file?.pathExtension == "mp4", "untrusted filename replaced using media type")
        quick.receive(URL(string: "tidefetch://quick/" + UUID().uuidString)!)
        check(quick.panel == nil && quick.jobs.count == 5, "invented tickets ignored")
        quick.receive(link("ordinary.mp4"))
        check(quick.panel != nil && quick.jobs.count == 5, "public links still require confirmation")
        quick.stop()
        try testWorkCapture(expectedClip)
        try testQuickTitles(expectedClip)
        if failures > 0 {
            print("FAIL \(failures) assertions")
            exit(1)
        }
    }
}
