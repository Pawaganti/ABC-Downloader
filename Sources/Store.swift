import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

private final class Limits {
    let lock = NSLock()
    private var value: Int64 = 0
    func set(_ n: Int) { lock.withLock { value = Int64(n) } }
    func read() -> Int64 { lock.withLock { value } }
}
private final class FlightControl {
    var cancel: () -> Void = {}
    var last = Date(), previous: Int64 = 0
    var started = false
}
private struct Ledger: Codable, Equatable {
    var jobs: [Job]
    var plans: [Schedule]
}
final class Store: ObservableObject {
    @Published var prefs = Preferences()
    @Published var jobs: [Job] = []
    @Published var plans: [Schedule] = []
    @Published var filter = Filter.all
    @Published var selected = Set<UUID>()
    @Published var query = ""
    @Published var panel: Panel?
    @Published var inspector = false
    @Published var speeds = [UUID: Double]()
    @Published var history = Array(repeating: 0.0, count: 44)
    @Published var banner = ""
    @Published var preview: URL?
    // Only native jobs belong in Queue.json. Project the parser's UI snapshot
    // in memory and route explicit actions to the owning process.
    @Published private(set) var parserJobs = [Job]()
    @Published private(set) var parserSpeeds = [UUID: Double]()
    var library: [Job] {
        guard !parserJobs.isEmpty else { return jobs }
        return (jobs + parserJobs).sorted { $0.created > $1.created }
    }
    private var lastProjection = ""
    private var readingProjection = false
    private struct Mirror: Decodable {
        var id: UUID
        var origin, phase, name, path: String
        var platform: String?
        var count, size: Int64
        var speed, created: Double
        var live: Bool
    }
    func refreshParser() {
        guard !readingProjection else { return }
        let file = root.appendingPathComponent("Parser/library-v1.json")
        let previous = lastProjection
        readingProjection = true
        disk.async {
            defer { DispatchQueue.main.async { self.readingProjection = false } }
            if !fm.fileExists(atPath: file.path) {
                if !previous.isEmpty {
                    DispatchQueue.main.async {
                        self.lastProjection = ""
                        self.parserSpeeds = [:]
                        self.parserJobs = []
                    }
                }
                return
            }
            guard let a = try? fm.attributesOfItem(atPath: file.path),
                a[.type] as? FileAttributeType == .typeRegular, a[.ownerAccountID] as? UInt32 == geteuid(),
                let date = a[.modificationDate] as? Date, let inode = a[.systemFileNumber] as? NSNumber,
                let size = a[.size] as? NSNumber, size.intValue < 16_000_000 else { return }
            let stale = -date.timeIntervalSinceNow > 12
            let revision = "\(inode)-\(date.timeIntervalSince1970)-\(stale)"
            guard revision != previous, let data = try? Data(contentsOf: file),
                let rows = try? JSONDecoder().decode([Mirror].self, from: data) else { return }
            DispatchQueue.main.async {
                self.lastProjection = revision
                var used = Set(self.jobs.map(\.id)), speeds = [UUID: Double]()
                let states: [String: Phase] = ["waiting": .waiting, "running": .running, "paused": .paused,
                    "failed": .failed, "finishing": .finishing, "done": .done]
                let list: [Job] = rows.compactMap { r in
                    guard let phase = states[r.phase], used.insert(r.id).inserted else { return nil }
                    let label = r.origin == "drive" ? "网盘下载" : "解析下载"
                    let path = phase == .done && r.path.hasPrefix("/") ? URL(fileURLWithPath: r.path) : nil
                    let file = path?.lastPathComponent ?? r.name
                    let ext = (file as NSString).pathExtension
                    let rule = self.prefs.match(ext.isEmpty && r.origin == "video" ? file + ".mp4" : file, host: "")
                    var job = Job(id: r.id, url: URL(string: "abcparser://library/" + r.id.uuidString)!,
                        name: r.name, category: rule?.id, directory: path?.deletingLastPathComponent().path ?? "",
                        phase: stale && phase.active ? .paused : phase, created: Date(timeIntervalSince1970: r.created),
                        bytes: max(0, r.count), total: max(0, r.size), file: path)
                    job.parserOrigin = label
                    job.parserPlatform = r.platform == "Bilibili" ? "B站" : r.platform
                    job.parserLocked = stale || r.live || phase == .finishing
                    if phase == .done { job.finished = job.created }
                    else if stale { job.message = "点任务详情刷新状态" }
                    else if r.live { job.message = "请在任务详情管理直播" }
                    else if phase == .running { speeds[r.id] = max(0, min(1e13, r.speed)) }
                    return job
                }
                if self.parserSpeeds != speeds { self.parserSpeeds = speeds }
                if self.parserJobs != list {
                    let removed = Set(self.parserJobs.map(\.id)).subtracting(used)
                    if !removed.isEmpty { self.selected.subtract(removed) }
                    self.parserJobs = list
                }
            }
        }
    }
    private func controlParser(_ ids: Set<UUID>, pause: Bool) {
        let selected = parserJobs.filter { ids.contains($0.id) &&
            (pause ? [.running, .waiting].contains($0.phase) : [.paused, .failed].contains($0.phase)) }
        let keys = selected.filter { $0.parserLocked != true }.map { $0.id.uuidString }
        if keys.count != selected.count { toast("点任务详情刷新状态或管理直播。") }
        guard !keys.isEmpty else { return }
        let folder = root.appendingPathComponent("Parser")
        do {
            for start in stride(from: 0, to: keys.count, by: 500) {
                let chunk = Array(keys[start..<min(keys.count, start + 500)])
                let msg: [String: Any] = ["ids": chunk, "op": pause ? "pause" : "resume"]
                let file = folder.appendingPathComponent("control-\(UUID().uuidString).json")
                try JSONSerialization.data(withJSONObject: msg).write(to: file, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        } catch { toast("操作未送达，请在任务详情中重试。") }
    }
    var totalSpeed: Double { speeds.values.reduce(0, +) + parserSpeeds.values.reduce(0, +) }
    var filtered: [Job] {
        library.filter { j in
            filter.includes(j)
                && (query.isEmpty || j.name.localizedCaseInsensitiveContains(query)
                    || j.sourceName.localizedCaseInsensitiveContains(query)
                    || j.url.absoluteString.localizedCaseInsensitiveContains(query))
        }
    }
    var picked: [Job] { library.filter { selected.contains($0.id) } }
    let root: URL
    var staging: URL { root.appendingPathComponent("Parts") }
    // Accessed only by the serial disk queue after initialization. Retain
    // the last successful write so idle refreshes do not rewrite old history.
    private var savedLedger: Ledger?
    private let disk = DispatchQueue(label: "net.tidefetch.persist", qos: .utility)
    private let delivery = DispatchQueue(label: "net.tidefetch.file", qos: .utility)
    private var keepAwake: NSObjectProtocol?
    private var active = [UUID: FlightControl]()
    private let bandwidth = Limits()
    private var timer: Timer?
    private var count = 0, lastBanner = 0
    private var waiting = [Panel]()
    private var booted = false
    private var production: Bool
    var focusWindow: (() -> Void)?
    var openCapture: ((String) -> Void)?
    // Presented over the existing surface, keeping the inline worker and
    // any in-progress batch attached to the same view hierarchy.
    @Published var browserPane: AnyView?
    var closeBrowser: (() -> Void)?
    typealias WorkResolver = (URL, @escaping (Result<Request, Error>) -> Void) -> () -> Void
    var resolveWork: WorkResolver?
    private var picker: (id: UUID, cancel: () -> Void)?
    var pendingRemove = Set<UUID>()
    var prefsPath: URL { root.appendingPathComponent("Settings.json") }
    var ledgerPath: URL { root.appendingPathComponent("Queue.json") }
    init(root base: URL? = nil) {
        production = base == nil
        root = base ?? Bridge.base.appendingPathComponent("TideFetch")
        try? fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        if fm.fileExists(atPath: prefsPath.path) {
            do {
                let raw = try Data(contentsOf: prefsPath)
                var object = try JSONSerialization.jsonObject(with: raw) as? [String: Any] ?? [:]
                if let list = object["rules"] as? [Any] {
                    let intact = list.filter { item in
                        guard let data = try? JSONSerialization.data(withJSONObject: item, options: .fragmentsAllowed)
                        else { return false }
                        return (try? JSONDecoder().decode(Rule.self, from: data)) != nil
                    }
                    if intact.count != list.count {
                        backup(prefsPath)
                        object["rules"] = intact
                    }
                }
                prefs = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: object))
            } catch { backup(prefsPath) }
        }
        if fm.fileExists(atPath: ledgerPath.path) {
            do {
                let state = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: ledgerPath))
                savedLedger = state
                jobs = state.jobs
                plans = state.plans
            } catch { backup(ledgerPath) }
        }
        for i in jobs.indices {
            if jobs[i].phase == .finishing, jobs[i].finished != nil, jobs[i].file != nil {
                jobs[i].phase = .done
                jobs[i].message = "文件已保存，退出时中断了后续操作。"
            } else if jobs[i].phase == .running || jobs[i].phase == .finishing || jobs[i].phase == .waiting {
                jobs[i].phase = prefs.resumeOnOpen ? .waiting : .paused
            }
        }
        for i in plans.indices where plans[i].status == "pending" && plans[i].date <= Date() {
            plans[i].status = "missed"
            banner = "有错过的定时任务，请在「定时队列」中选择执行或跳过。"
            filter = .planned
        }
    }
    func backup(_ path: URL) {
        do {
            try fm.moveItem(at: path, to: path.appendingPathExtension(UUID().uuidString + ".bak"))
            banner = "部分记录无法读取，已在数据文件夹中保留备份。"
        } catch { banner = "无法备份记录，请检查数据文件夹的写入权限。" }
    }
    func start() {
        guard !booted else { return }
        booted = true
        refreshParser()
        configure()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer = t
        RunLoop.main.add(t, forMode: .common)
        persist()
        pump()
    }
    func configure() {
        let proxy = prefs.proxyConfig
        HTTPTransfer.configureSession = { if let proxy { $0.connectionProxyDictionary = proxy } }
        StreamTransfer.configureSession = HTTPTransfer.configureSession
        StreamTransfer.ffmpegPath = prefs.executable("ffmpeg")
        if production {
            NSApp.appearance =
                prefs.theme == "浅色"
                ? NSAppearance(named: .aqua) : prefs.theme == "深色" ? NSAppearance(named: .darkAqua) : nil
        }
        refresh()
    }
    func apply(_ p: Preferences) {
        prefs = p
        configure()
        persist()
        pump()
    }
    func toast(_ msg: String) {
        banner = msg
        lastBanner += 1
        let tag = lastBanner
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.lastBanner == tag { self?.banner = "" }
        }
    }
    func present(_ next: Panel) {
        if case .scan(let address) = next, let openCapture {
            openCapture(address)
            return
        }
        if panel != nil { waiting.append(next) } else { panel = next }
    }
    func afterDismiss() {
        if !waiting.isEmpty { panel = waiting.removeFirst() }
    }
    func openParser(draft: String = "", parse: Bool = false, onOpen: (() -> Void)? = nil) {
        guard draft.utf8.count <= 100000 else { toast("链接过多，请分批解析。"); return }
        closeBrowser?()
        focusWindow?()
        filter = .all
        query = ""
        onOpen?()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name("TFInline"), object: nil,
                userInfo: ["draft":draft, "parse":parse])
        }
    }
    func parserTools() {
        NotificationCenter.default.post(name: Notification.Name("TFInline"), object: nil, userInfo: ["tools":true])
    }
    func addDialog() {
        focusWindow?()
        let input = NSPasteboard.general.string(forType: .string) ?? ""
        let urls = uniqueLinks(input)
        let text = urls.isEmpty ? "" : urls.prefix(500).map(\.absoluteString).joined(separator: "\n")
        present(.add(Request(text: text)))
    }
    func receive(_ u: URL) {
        // URL handlers are public. A query flag on an ordinary link must never
        // be enough to skip confirmation or to choose the destination.
        let quick = u.host == "quick"
        let incoming = quick ? QuickHandoff.consume(u, root: root) : u
        guard let incoming, let req = Request.parse(incoming) else { return }
        if prefs.activate {
            focusWindow?()
        } else if production {
            NSApp.windows.first(where: { $0.title == "ABC下载" })?.orderFront(nil)
        }
        // The previous extension used add?page=1. Show the same interactive
        // results for it as for the new native picker request. No job exists
        // until the user selects an actual video in the visible window.
        if req.media, let url = validWeb(req.text), let page = QuickHandoff.workPage(url),
            req.source?.absoluteString == "https://www.xinpianchang.com/" {
            showWorkPicker(page)
            return
        }
        if quick, let url = validWeb(req.text), !req.media {
            startBrowserMedia(url, request: req)
            return
        }
        present(.add(req))
    }
    private func showWorkPicker(_ page: URL) {
        guard let resolveWork else { toast("无法打开作品页，请重新打开ABC下载。"); return }
        picker?.cancel()
        let id = UUID()
        let cancel = resolveWork(page) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.picker?.id == id else { return }
                self.picker = nil
                switch result {
                case .success(let media):
                    guard let url = self.checkedMedia(media, from: page) else {
                        self.toast("作品已切换，请重新解析。")
                        return
                    }
                    if self.prefs.activate { self.focusWindow?() }
                    self.startBrowserMedia(url, request: media)
                case .failure(let error):
                    if (error as? URLError)?.code != .cancelled { self.toast(error.localizedDescription) }
                }
            }
        }
        picker = (id, cancel)
    }
    private func checkedMedia(_ media: Request, from page: URL) -> URL? {
        guard media.source.flatMap(QuickHandoff.workPage) == page,
            !media.media, let url = validWeb(media.text), QuickHandoff.workPage(url) == nil else { return nil }
        return url
    }
    private func startBrowserMedia(_ url: URL, request: Request) {
        if let existing = jobs.first(where: {
            $0.url == url && ([.waiting, .running, .finishing].contains($0.phase)
                || ($0.phase == .done && $0.browserMedia == true && Date().timeIntervalSince($0.created) < 3))
        }) {
            filter = .all
            query = ""
            selected = [existing.id]
            toast(existing.phase == .done ? "这个媒体刚刚下载完成" : "这个媒体已在下载队列中")
            return
        }
        let hls = request.hls || url.pathExtension.lowercased() == "m3u8"
        let suggested = request.mediaName(for: url, type: hls ? .hls : .direct)
        if suggested == nil && MediaName.isWorkMedia(url, source: request.source) {
            focusWindow?()
            present(.add(request))
            return
        }
        let name = suggested?.filename ?? Job.suggestedName(url)
        let host = url.host ?? ""
        let rule = prefs.match(name, host: host)
        let directory = rule?.destination(prefs.folder, host: host) ?? prefs.folder
        if checkFolder(directory) != nil {
            // A disconnected volume or invalid folder needs a real user choice.
            present(.add(request))
            return
        }
        let item = Job(
            url: url, source: request.source, name: name, customName: suggested != nil, type: hls ? .hls : .direct,
            category: rule?.id, directory: directory, connections: min(6, max(1, prefs.segments)),
            websiteSession: request.websiteSession, browserMedia: true, browserTitle: suggested?.base, autoDetect: false)
        enqueue([item])
        selected = [item.id]
    }
    func persist() {
        let settings = prefs
        let ledger = Ledger(jobs: jobs, plans: plans)
        let p = prefsPath
        let l = ledgerPath
        disk.async { [self] in
            do {
                if savedLedger != ledger || !fm.fileExists(atPath: l.path) {
                    try JSONEncoder().encode(ledger).write(to: l, options: .atomic)
                    savedLedger = ledger
                }
                try JSONEncoder().encode(settings).write(to: p, options: .atomic)
            } catch { DispatchQueue.main.async { self.toast("无法保存队列或设置，" + error.localizedDescription) } }
        }
    }
    func flush() {
        persist()
        disk.sync {}
    }
    func stop() {
        picker?.cancel()
        picker = nil
        timer?.invalidate()
        timer = nil
        booted = false
        let old = active
        active.removeAll()
        for f in old.values { f.cancel() }
        flush()
        if let keepAwake {
            ProcessInfo.processInfo.endActivity(keepAwake)
            self.keepAwake = nil
        }
    }
    func tick() {
        refreshParser()
        count += 1
        for p in plans where p.status == "pending" && p.date <= Date() { runPlan(p.id) }
        for (id, f) in active where Date().timeIntervalSince(f.last) > 2.2 { if speeds[id] != nil { speeds[id] = nil } }
        if !active.isEmpty || !parserSpeeds.isEmpty || (history.max() ?? 0) > 0 {
            history.removeFirst()
            history.append(totalSpeed)
        }
        if !active.isEmpty && count % 4 == 0 { persist() }
        if count % 10 == 0 {
            pump()
            checkPlans()
        }
    }
    func refresh() {
        bandwidth.set(max(0, min(10_000_000, prefs.rate)) * 1024 / max(1, active.count))
        guard production else { return }
        NSApp.dockTile.badgeLabel = prefs.dockBadge && !active.isEmpty ? String(active.count) : nil
        if !active.isEmpty && prefs.preventSleep && keepAwake == nil {
            keepAwake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "ABC下载正在传输文件")
        }
        if let keepAwake, active.isEmpty || !prefs.preventSleep {
            ProcessInfo.processInfo.endActivity(keepAwake)
            self.keepAwake = nil
        }
    }
    func notify(_ title: String, _ detail: String) {
        guard production else { return }
        if prefs.sound { NSSound(named: "Glass")?.play() }
        guard prefs.notify else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = detail
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        ) { _ in }
    }
    func enqueue(_ batch: [Job]) {
        guard !batch.isEmpty else { return }
        jobs.insert(contentsOf: batch.reversed(), at: 0)
        filter = batch[0].phase == .planned ? .planned : .all
        query = ""
        selected = []
        persist()
        pump()
    }
    func pump() {
        guard booted else { return }
        let slots = max(0, min(10, max(1, prefs.simultaneous)) - active.count)
        let ids = jobs.reversed().filter { $0.phase == .waiting && active[$0.id] == nil }.prefix(slots).map(\.id)
        for id in ids { launch(id) }
        refresh()
    }
    func index(_ id: UUID) -> Int? { jobs.firstIndex { $0.id == id } }
    func folder(_ id: UUID) -> URL { staging.appendingPathComponent(id.uuidString) }
    // Upgrade already queued page jobs in place, retaining the task ID,
    // directory, category and scheduling preferences. Never pass a work URL
    // to the generic extractor or save its sign-in HTML as media.
    private func resolveQueuedWork(_ page: URL, id: UUID, ticket: FlightControl) {
        guard let resolveWork else {
            complete(id, .failure(AppError("无法打开作品页，请重新打开ABC下载。")))
            return
        }
        if let i = index(id) { jobs[i].message = "正在解析作品，请在上方作品页选择视频" }
        ticket.cancel = resolveWork(page) { [weak self, weak ticket] result in
            DispatchQueue.main.async {
                guard let self, let ticket, self.active[id] === ticket else { return }
                guard let row = self.index(id), self.jobs[row].phase == .running else {
                    self.complete(id, .failure(URLError(.cancelled)))
                    return
                }
                switch result {
                case .failure(let error):
                    if (error as? URLError)?.code == .cancelled {
                        self.jobs[row].phase = .paused
                        self.jobs[row].message = "已取消解析，可点继续重新选择"
                    }
                    self.complete(id, .failure(error))
                case .success(let media):
                    guard let url = self.checkedMedia(media, from: page) else {
                        self.complete(id, .failure(AppError("作品已切换，请重新解析。")))
                        return
                    }
                    var job = self.jobs[row]
                    job.source = page
                    job.url = url
                    job.type = media.hls || url.pathExtension.lowercased() == "m3u8" ? .hls : .direct
                    if !job.customName {
                        guard let suggested = media.mediaName(for: url, type: job.type) else {
                            self.complete(id, .failure(AppError("作品名还没加载，请刷新作品页后重试，或从来源网页重新采集。")))
                            return
                        }
                        job.name = suggested.filename
                        job.browserTitle = suggested.base
                        job.customName = true
                    }
                    job.websiteSession = media.websiteSession
                    job.autoDetect = false
                    job.phase = .waiting
                    job.bytes = 0
                    job.total = 0
                    job.mime = ""
                    job.message = ""
                    job.parts = []
                    job.quality = nil
                    self.active[id] = nil
                    self.jobs[row] = job
                    self.persist()
                    self.pump()
                }
            }
        }
    }
    private func launch(_ id: UUID) {
        guard let i = index(id) else { return }
        let j = jobs[i]
        let output = folder(id)
        let ticket = FlightControl()
        active[id] = ticket
        jobs[i].phase = .running
        jobs[i].message = ""
        if let name = j.stagedName, name == safeName(name), let length = j.stagedLength {
            let candidate = output.appendingPathComponent(name)
            if let a = try? fm.attributesOfItem(atPath: candidate.path), a[.type] as? FileAttributeType == .typeRegular,
                (a[.size] as? NSNumber)?.int64Value == length,
                candidate.resolvingSymlinksInPath().deletingLastPathComponent().path
                    == output.resolvingSymlinksInPath().path
            {
                DispatchQueue.main.async { [weak self, weak ticket] in
                    guard let self, let ticket, self.active[id] === ticket else { return }
                    self.complete(id, .success(candidate))
                }
                return
            }
            jobs[i].stagedName = nil
            jobs[i].stagedLength = nil
        }
        if (j.type == .page || j.autoDetect == true), let page = QuickHandoff.workPage(j.url) {
            resolveQueuedWork(page, id: id, ticket: ticket)
            return
        }
        let h = addHeaders(
            url: j.url, source: j.source, preferences: prefs,
            auth: j.type == .direct && j.websiteSession != true && j.browserMedia != true)
        let limit = { [bandwidth] in bandwidth.read() }
        let progress: (Int64, Int64, String?, [Double]) -> Void = { [weak self, weak ticket] b, t, n, s in
            DispatchQueue.main.async {
                guard let self, let ticket, self.active[id] === ticket, let i = self.index(id),
                    self.jobs[i].phase == .running
                else { return }
                var item = self.jobs[i]
                if item.type == .hls && item.message == "正在解析 M3U8 播放列表" {
                    item.message = "正在下载 HLS 分片"
                }
                let elapsed = Date().timeIntervalSince(ticket.last)
                if ticket.started && elapsed >= 0.25 {
                    let now = Double(max(0, b - ticket.previous)) / elapsed
                    self.speeds[id] = 0.4 * (self.speeds[id] ?? now) + 0.6 * now
                    ticket.previous = b
                    ticket.last = Date()
                } else if !ticket.started {
                    ticket.started = true
                    ticket.previous = b
                    ticket.last = Date()
                }
                item.bytes = b
                item.total = t
                item.parts = s
                if !item.customName, let n, !n.isEmpty { item.name = safeName(n) }
                self.jobs[i] = item
            }
        }
        let completed: (Result<URL, Error>) -> Void = { [weak self, weak ticket] result in
            DispatchQueue.main.async {
                guard let self, let ticket, self.active[id] === ticket else { return }
                self.complete(id, result)
            }
        }
        switch j.type {
        case .direct:
            let rangeMedia = j.websiteSession == true && Job.usesMediaRanges(url: j.url, source: j.source)
            let startInWebKit = { [weak ticket] in
                guard let ticket else { return }
                let transfer = WebFileTransfer(
                    url: j.url, staging: output, referer: j.source, progress: progress, completion: completed)
                ticket.cancel = { transfer.cancel() }
                transfer.start()
            }
            if j.websiteSession == true && !rangeMedia {
                startInWebKit()
                return
            }
            // Legacy versions stored 1 for every web job. Use the user's normal
            // segment preference for the player stream, bounded per origin.
            let connections = rangeMedia ? min(6, max(1, prefs.segments)) : j.connections
            if rangeMedia {
                jobs[i].connections = connections
                jobs[i].message = "正在按字节范围下载播放器媒体"
            }
            let engine = HTTPTransfer(
                url: j.url, staging: output, connections: connections, headers: h, limit: limit, progress: progress,
                completion: { [weak self, weak ticket] result in
                    guard rangeMedia, case .failure(let error) = result, error is HTTPTransfer.WebsiteRequired else {
                        completed(result)
                        return
                    }
                    DispatchQueue.main.async {
                        guard let self, let ticket, self.active[id] === ticket else { return }
                        guard let row = self.index(id), self.jobs[row].phase == .running else {
                            completed(.failure(URLError(.cancelled)))
                            return
                        }
                        self.jobs[row].message = "正在使用采集页的网站会话"
                        startInWebKit()
                    }
                })
            engine.capturedMedia = rangeMedia || j.browserMedia == true
            engine.onMetadata = { [weak self, weak ticket] mime in
                DispatchQueue.main.async {
                    if let self, let ticket, self.active[id] === ticket, let i = self.index(id) {
                        self.jobs[i].mime = mime
                    }
                }
            }
            ticket.cancel = { engine.cancel() }
            engine.start()
        case .hls:
            let engine = StreamTransfer(
                url: j.url, staging: output, variantID: j.quality, connections: j.connections, headers: h, limit: limit,
                progress: progress, completion: completed)
            if j.websiteSession == true, let source = j.source {
                engine.webFetch = WebStream.fetcher(source: source)
            }
            jobs[i].message = "正在解析 M3U8 播放列表"
            engine.onMerging = { [weak self, weak ticket] in
                DispatchQueue.main.async {
                    guard let self, let ticket, self.active[id] === ticket, let row = self.index(id),
                        self.jobs[row].phase == .running
                    else { return }
                    self.jobs[row].message = "正在合并分片并检查音视频"
                    self.speeds[id] = 0
                }
            }
            ticket.cancel = { engine.cancel() }
            engine.start()
        case .page:
            guard let tool = prefs.executable("yt-dlp") else {
                completed(.failure(AppError("请在设置中选择 yt-dlp，或使用浏览器扩展检测媒体直链。")))
                return
            }
            let engine = PageTransfer(
                binary: tool, ffmpeg: prefs.executable("ffmpeg"), url: j.url, staging: output, variantID: j.quality,
                connections: j.connections, headers: h, limit: limit, progress: progress, completion: completed)
            if prefs.proxyConfig != nil {
                engine.proxy =
                    (prefs.proxy == "SOCKS5" ? "socks5://" : "http://") + prefs.proxyHost + ":"
                    + String(prefs.proxyPort)
            }
            ticket.cancel = { engine.cancel() }
            engine.start()
        }
    }
    private func complete(_ id: UUID, _ result: Result<URL, Error>) {
        active[id] = nil
        speeds[id] = nil
        defer {
            persist()
            pump()
            checkPlans()
        }
        if pendingRemove.remove(id) != nil {
            clearParts(id)
            return
        }
        guard let i = index(id), jobs[i].phase == .running else { return }
        switch result {
        case .failure(let error):
            let browserPlaylist = jobs[i].browserMedia == true
                && (error as? HTTPTransfer.WebsiteRequired) == .playlist
            let webPlaylist = error is WebFileTransfer.ResponseKind && jobs[i].websiteSession == true
            if jobs[i].type == .direct && (webPlaylist || browserPlaylist) {
                jobs[i].type = .hls
                jobs[i].connections = max(1, min(6, prefs.segments))
                jobs[i].bytes = 0
                jobs[i].total = 0
                jobs[i].parts = []
                jobs[i].phase = .waiting
                jobs[i].message = ""
                return
            }
            if jobs[i].browserMedia == true && error is HTTPTransfer.WebsiteRequired {
                fail(id, AppError("网站没有返回可下载的媒体。请按 ⌘G，在ABC下载内登录后重新播放。"))
            } else {
                fail(id, error)
            }
        case .success(let file):
            var j = jobs[i]
            if j.type == .direct, j.autoDetect != false,
                [
                    "application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl",
                    "application/mpegurl",
                ].contains(j.mime.lowercased()) || j.name.lowercased().hasSuffix(".m3u8")
            {
                j.type = .hls
                j.mime = ""
                j.bytes = 0
                j.total = 0
                j.parts = []
                j.phase = .waiting
                jobs[i] = j
                return
            }
            if j.type == .direct && j.autoDetect == true && !j.customName && j.mime.lowercased() == "text/html"
                && j.url.pathExtension.lowercased() != "html" && j.url.pathExtension.lowercased() != "htm"
                && prefs.executable("yt-dlp") != nil
            {
                j.type = .page
                j.mime = ""
                j.bytes = 0
                j.total = 0
                j.parts = []
                j.phase = .waiting
                jobs[i] = j
                return
            }
            if j.type == .direct && (j.browserMedia == true || j.browserTitle != nil) {
                guard let name = j.browserFilename(staged: file) else {
                    fail(id, AppError("未识别到音视频格式。请按 ⌘G 打开作品页，播放后重新采集。"))
                    return
                }
                j.name = name
            } else if j.type != .direct {
                if let title = j.browserTitle, j.type == .hls {
                    j.name = safeName(title + "." + file.pathExtension)
                } else if !j.customName {
                    j.name = safeName(file.lastPathComponent)
                } else if !file.pathExtension.isEmpty {
                    j.name = (j.name as NSString).deletingPathExtension + "." + file.pathExtension
                }
            }
            let rule =
                j.autoCategory
                ? prefs.match(j.name, host: j.host, type: j.mime) : prefs.rules.first { $0.id == j.category }
            j.category = rule?.id
            if !j.manualDirectory, let rule { j.directory = rule.destination(prefs.folder, host: j.host) }
            j.stagedName = file.lastPathComponent
            j.stagedLength = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            j.phase = .finishing
            j.message = ""
            jobs[i] = j
            var actions = [prefs.actions, rule?.actions].compactMap { $0 }
            if j.browserMedia == true {
                for index in actions.indices {
                    actions[index].install = false
                    actions[index].scriptPath = ""
                }
            }
            let actionsToRun = actions
            let queued = j
            let p = prefs
            let base = root
            delivery.async {
                do {
                    // Inspect only local, completed media on the file queue.
                    // Old extensions can supply a UUID without any page title.
                    let snapshot = Organizer.namedMedia(queued, file: file, probe: p.executable("ffprobe"))
                    let (url, warn) = try Organizer.place(
                        file, job: snapshot, actions: actionsToRun, base: base, scripts: p.scripts)
                    let bytes =
                        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? snapshot.bytes
                    let bookmark = try? url.bookmarkData(
                        options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                    DispatchQueue.main.async {
                        guard let i = self.index(id) else { return }
                        var done = self.jobs[i]
                        done.file = url
                        done.name = url.lastPathComponent
                        done.bytes = bytes
                        done.total = bytes
                        done.bookmark = bookmark
                        done.stagedLength = nil
                        done.stagedName = nil
                        done.finished = Date()
                        done.message = warn
                        done.parts = done.parts.map { _ in 1 }
                        self.jobs[i] = done
                        self.flush()
                        self.clearParts(id)
                        if actionsToRun.contains(where: { $0.reveal }) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        DispatchQueue.global(qos: .utility).async {
                            var msg = warn
                            do {
                                try Organizer.runActions(file: url, job: snapshot, actions: actionsToRun, scripts: p.scripts)
                            } catch { msg = "文件已保存，后续操作失败 · " + error.localizedDescription }
                            let finalMessage = msg
                            DispatchQueue.main.async {
                                guard let i = self.index(id) else { return }
                                self.jobs[i].phase = .done
                                self.jobs[i].message = finalMessage
                                self.notify("下载完成", url.lastPathComponent)
                                self.persist()
                                self.checkPlans()
                            }
                        }
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.fail(id, error)
                        self.persist()
                        self.checkPlans()
                    }
                }
            }
        }
    }
    func fail(_ id: UUID, _ error: Error) {
        guard let i = index(id) else { return }
        jobs[i].phase = .failed
        jobs[i].message = error.localizedDescription
        notify("下载失败", jobs[i].name)
    }
    func pause(_ ids: Set<UUID>) {
        controlParser(ids, pause: true)
        guard jobs.contains(where: { ids.contains($0.id) }) else { return }
        for i in jobs.indices where ids.contains(jobs[i].id) && [.running, .waiting].contains(jobs[i].phase) {
            let id = jobs[i].id
            jobs[i].phase = .paused
            jobs[i].message = ""
            active[id]?.cancel()
            speeds[id] = nil
        }
        persist()
        pump()
    }
    func resume(_ ids: Set<UUID>, restart: Bool = false) {
        if !restart { controlParser(ids, pause: false) }
        guard jobs.contains(where: { ids.contains($0.id) }) else { return }
        for i in jobs.indices where ids.contains(jobs[i].id) && [.paused, .failed, .planned].contains(jobs[i].phase) {
            let id = jobs[i].id
            if restart && active[id] == nil {
                let src = folder(id)
                if fm.fileExists(atPath: src.path) {
                    do { try fm.trashItem(at: src, resultingItemURL: nil) } catch {
                        toast(error.localizedDescription)
                        continue
                    }
                }
                jobs[i].bytes = 0
                jobs[i].total = 0
                jobs[i].parts = []
                jobs[i].stagedName = nil
                jobs[i].stagedLength = nil
            }
            if jobs[i].phase == .planned { jobs[i].schedule = nil }
            jobs[i].phase = .waiting
            jobs[i].message = ""
        }
        persist()
        pump()
    }
    func pauseAll() { pause(Set(library.map(\.id))) }
    func resumeAll() { resume(Set(library.filter { $0.phase == .paused }.map(\.id))) }
    func retryAll() { resume(Set(library.filter { $0.phase == .failed }.map(\.id))) }
    func clearParts(_ id: UUID) {
        let path = folder(id)
        delivery.async { try? fm.removeItem(at: path) }
    }
    // History operations never touch user files or cancel work, even if the state
    // changes between displaying a confirmation and receiving the response.
    func forgetHistory(_ ids: Set<UUID>) {
        let finished = library.filter { ids.contains($0.id) && $0.canForget && active[$0.id] == nil }
        let owned = Set(finished.filter { $0.parserOrigin == nil }.map(\.id))
        if !owned.isEmpty {
            jobs.removeAll { owned.contains($0.id) }
            selected.subtract(owned)
            persist()
        }
        let remote = finished.filter { $0.parserOrigin != nil }.map { $0.id.uuidString }
        if !remote.isEmpty {
            for start in stride(from: 0, to: remote.count, by: 1000) {
                let batch = Array(remote[start..<min(start + 1000, remote.count)])
                NotificationCenter.default.post(name: Notification.Name("TFInline"), object:nil, userInfo:["forget":batch])
            }
        } else {
            toast("已移除 \(owned.count) 条记录，文件保留在原处。")
        }
    }
    func remove(_ ids: Set<UUID>, trash: Bool = false) {
        var allowed = Set<UUID>()
        for job in jobs where ids.contains(job.id) && job.phase != .finishing {
            if trash && job.resolvedFile == nil {
                toast("原始文件已移走或不可用，未删除记录。")
                continue
            }
            if trash, let file = job.resolvedFile {
                do { try fm.trashItem(at: file, resultingItemURL: nil) } catch {
                    toast(error.localizedDescription)
                    continue
                }
            }
            if let f = active[job.id] {
                pendingRemove.insert(job.id)
                f.cancel()
            } else {
                clearParts(job.id)
            }
            allowed.insert(job.id)
        }
        jobs.removeAll { allowed.contains($0.id) }
        selected.subtract(allowed)
        persist()
        pump()
    }
    func savePlan(_ plan: Schedule) {
        plans.removeAll { $0.id == plan.id }
        plans.append(plan)
        persist()
        filter = .planned
    }
    func runPlan(_ id: UUID, skip: Bool = false) {
        guard let i = plans.firstIndex(where: { $0.id == id }) else { return }
        plans[i].status = skip ? "skipped" : "started"
        for n in jobs.indices where jobs[n].schedule == id && jobs[n].phase == .planned {
            jobs[n].phase = skip ? .paused : .waiting
        }
        if !skip { filter = .current }
        persist()
        pump()
        checkPlans()
    }
    func checkPlans() {
        for i in plans.indices where plans[i].status == "started" {
            let p = plans[i]
            let batch = jobs.filter { $0.schedule == p.id }
            guard batch.allSatisfy({ $0.phase == .done || $0.phase == .failed }) else { continue }
            if p.after != .nothing && (!active.isEmpty || jobs.contains(where: { $0.phase == .finishing })) { continue }
            plans[i].status = "finished"
            persist()
            guard production, !batch.isEmpty, batch.allSatisfy({ $0.phase == .done }), p.after != .nothing else {
                continue
            }
            let after = p.after
            DispatchQueue.main.async {
                guard self.active.isEmpty, !self.jobs.contains(where: { $0.phase == .finishing }),
                    confirmAction("定时队列已完成", "确认现在" + after.rawValue + "？", action: after.rawValue)
                else { return }
                if after == .quit {
                    NSApp.terminate(nil)
                    return
                }
                let text =
                    after == .sleep
                    ? "tell application \"System Events\" to sleep" : "tell application \"System Events\" to shut down"
                DispatchQueue.global().async {
                    do { try command("/usr/bin/osascript", ["-e", text]) } catch {
                        DispatchQueue.main.async { self.toast(error.localizedDescription) }
                    }
                }
            }
        }
    }
}
