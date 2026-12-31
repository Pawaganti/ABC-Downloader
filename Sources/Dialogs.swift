import AppKit
import SwiftUI

struct DialogTitle: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 11) {
            Glyph(name: icon, size: 18).foregroundStyle(Color.ocean)
            Text(text).font(.system(size: 18, weight: .semibold))
            Spacer()
        }
    }
}
struct LinkBox: View {
    @Binding var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("下载链接").fontWeight(.medium)
                Spacer()
                Text("每行一个链接").font(.caption).foregroundStyle(.secondary)
                Button("粘贴") { text = NSPasteboard.general.string(forType: .string) ?? "" }.buttonStyle(FeedbackButton(link: true))
            }
            TextEditor(text: $text).font(.system(size: 13)).scrollContentBackground(.hidden).padding(6)
                .background(Color.canvas, in: RoundedRectangle(cornerRadius: 8)).overlay(
                    RoundedRectangle(cornerRadius: 8).stroke(Color.rule)
                )
                .frame(height: 83)
        }
    }
}
struct Destination: View {
    var label = "保存位置"
    var path: String
    var choose: (String) -> Void
    var body: some View {
        HStack(spacing: 10) {
            Text(label)
            Spacer()
            Image(systemName: "folder").foregroundStyle(Color.ocean)
            Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(path)
            Button("选择…") { if let v = chooseFolder(path) { choose(v) } }
        }
    }
}
struct AddView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let request: Request
    @State private var input = ""
    @State private var name = ""
    @State private var path = ""
    @State private var selection = ""
    @State private var method = "自动"
    @State private var quality = ""
    @State private var count = 6
    @State private var manualPath = false
    @State private var now = true
    @State private var busy = false
    @State private var variants = [StreamVariant]()
    @State private var note = ""
    @State private var token = UUID()
    @State private var queue: UUID?
    @State private var detailed = true
    var urls: [URL] { uniqueLinks(input) }
    var link: URL? { urls.first }
    var single: Bool { urls.count == 1 }
    var usesWebSession: Bool {
        request.websiteSession && input == request.text && single
            && (method == "自动" || method == SourceType.direct.rawValue || method == SourceType.hls.rawValue)
    }
    var isWork: Bool { single && link.map { QuickHandoff.workPage($0) != nil && kind($0) == .page } == true }
    var useDesk: Bool {
        queue == nil && now && !request.websiteSession && !urls.isEmpty && urls.allSatisfy { u in
            let host = u.host?.lowercased() ?? ""
            return kind(u) == .page && ["youtube.com","youtu.be","bilibili.com","b23.tv","douyin.com","xiaohongshu.com","xhslink.com","vimeo.com","tiktok.com","instagram.com"].contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }
    var isStream: Bool { single && link.map { kind($0) == .hls } == true }
    func kind(_ u: URL) -> SourceType {
        if let explicit = SourceType(rawValue: method) { return explicit }
        if u.pathExtension.lowercased() == "m3u8"
            || (request.hls && request.text == input && !request.text.contains("\n"))
        {
            return .hls
        }
        if request.media || QuickHandoff.workPage(u) != nil { return .page }
        if request.websiteSession { return .direct }
        let host = u.host?.lowercased() ?? ""
        if u.pathExtension.isEmpty
            && [
                "youtube.com", "youtu.be", "bilibili.com", "b23.tv", "douyin.com", "xiaohongshu.com", "xhslink.com",
                "vimeo.com", "tiktok.com", "instagram.com",
            ].contains(where: { host == $0 || host.hasSuffix("." + $0) })
        {
            return .page
        }
        return .direct
    }
    func suggestion(_ u: URL) -> String {
        Job.suggestedName(u)
    }
    func rule(_ u: URL, _ file: String) -> Rule? {
        if selection == "" { return store.prefs.match(file, host: u.host ?? "") }
        return store.prefs.rules.first { $0.id.uuidString == selection }
    }
    func dir(_ u: URL, _ r: Rule?) -> String {
        if manualPath { return path }
        return r?.destination(store.prefs.folder, host: u.host ?? "") ?? store.prefs.folder
    }
    var current: Rule? {
        guard let u = link else { return nil }
        return rule(u, name.isEmpty ? suggestion(u) : name)
    }
    var directory: String {
        if manualPath { return path }
        if let u = link, single { return dir(u, current) }
        return store.prefs.folder
    }
    var issue: String? {
        if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        if lines(input).contains(where: { validWeb($0) == nil }) { return "请检查地址，每行填写一条 HTTP 或 HTTPS 链接。" }
        if urls.contains(where: { u in
            MediaName.requiresTitle(u, source: request.source, type: kind(u)) &&
                (single ? MediaName.stem(name) == nil :
                    (input != request.text || request.mediaName(for: u, type: kind(u)) == nil))
        }) {
            return single ? "未收到作品名。请填写文件名，或重新加载扩展并刷新作品页后再试。" : "缺少作品名，请在作品页逐个选择视频。"
        }
        if urls.contains(where: { kind($0) == .page }) && store.prefs.executable("yt-dlp") == nil {
            return "内置 yt-dlp 无法使用。请检查应用完整性，或在设置里选择其他版本。"
        }
        if let q = queue, !store.plans.contains(where: { $0.id == q && ["pending", "missed"].contains($0.status) }) {
            return "所选队列已经启动，请改选其他队列。"
        }
        return checkFolder(directory)
    }
    func inspect() {
        guard let u = link, single else { return }
        let key = UUID()
        token = key
        busy = true
        note = ""
        let headers = addHeaders(url: u, source: request.source, preferences: store.prefs, auth: false)
        Task {
            do {
                let fetch = usesWebSession ? request.source.map { WebStream.fetcher(source: $0) } : nil
                let found = try await StreamTransfer.variants(url: u, headers: headers, webFetch: fetch)
                if token == key {
                    variants = found
                    quality = ""
                    note = found.isEmpty ? "单一画质，下载后自动合并视频为 MP4。" : "已识别 \(found.count) 种画质"
                }
            } catch { if token == key { note = error.localizedDescription } }
            if token == key { busy = false }
        }
    }
    func submit() {
        let links = urls
        guard !links.isEmpty, issue == nil else { return }
        if useDesk {
            store.openParser(draft:input, parse:true) { dismiss() }
            return
        }
        var batch = [Job]()
        for u in links {
            let type = kind(u)
            let proposed = input == request.text ? request.mediaName(for: u, type: type) : nil
            let edited = links.count == 1 && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && name != proposed?.filename
            let manualWorkTitle = edited && MediaName.requiresTitle(u, source: request.source, type: type)
            let automatic = manualWorkTitle ? MediaName(name, url: u, hls: type == .hls) : edited ? nil : proposed
            let fn = edited && !manualWorkTitle ? safeName(name) : automatic?.filename ?? suggestion(u)
            let r = rule(u, fn)
            let dest = dir(u, r)
            if let problem = checkFolder(dest) {
                note = problem
                return
            }
            let item = Job(
                url: u, source: request.source, name: fn, customName: edited || automatic != nil, type: type,
                quality: quality.isEmpty ? nil : quality, category: r?.id, autoCategory: selection.isEmpty,
                directory: dest, manualDirectory: manualPath,
                connections: usesWebSession ? (type == .hls ? min(count, 6) : 1) : count,
                phase: queue != nil ? .planned : now ? .waiting : .paused, schedule: queue,
                websiteSession: usesWebSession, browserMedia: automatic != nil, browserTitle: automatic?.base,
                autoDetect: !usesWebSession && method == "自动")
            batch.append(item)
        }
        if store.prefs.remember && manualPath { store.prefs.folder = path }
        store.enqueue(batch)
        dismiss()
    }
    var qualityRow: some View {
        HStack {
            Picker("画质", selection: $quality) {
                Text("自动选择最高画质").tag("")
                if let u = link, kind(u) == .page {
                    ForEach([2160, 1440, 1080, 720, 480, 360], id: \.self) { h in
                        Text("不高于 \(String(h))p").tag(String(h))
                    }
                } else {
                    ForEach(variants) { Text($0.title).tag($0.id) }
                }
            }
            if let u = link, kind(u) == .hls {
                if busy { ProgressView().controlSize(.small) }
                Button("解析画质") { inspect() }.disabled(busy)
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DialogTitle(icon: "arrow.down.circle", text: request.external ? "接收浏览器下载" : "新建下载")
            LinkBox(text: $input)
            if single {
                HStack {
                    Text("文件名")
                    TextField("文件名", text: $name, prompt: Text(link.map(suggestion) ?? "自动获取文件名")).textFieldStyle(
                        .roundedBorder)
                }
            }
            HStack {
                Picker("下载方式", selection: $method) {
                    Text("自动识别").tag("自动")
                    ForEach(SourceType.allCases, id: \.self) { t in Text(t.rawValue).tag(t.rawValue) }
                }
                Picker("分类", selection: $selection) {
                    Text(single && current != nil && selection.isEmpty ? "自动 · " + (current?.name ?? "") : "自动匹配").tag(
                        "")
                    Text("不分类").tag("-")
                    ForEach(store.prefs.rules.filter { $0.enabled }) { r in Text(r.name).tag(r.id.uuidString) }
                }
            }
            if single, let u = link, kind(u) != .direct, !isWork { qualityRow }
            Destination(path: directory) {
                path = $0
                manualPath = true
            }
            if manualPath { Button("恢复分类保存位置") { manualPath = false }.buttonStyle(FeedbackButton(link: true)).font(.caption) }
            if detailed {
                HStack {
                    if usesWebSession, let u = link, !isStream, Job.usesMediaRanges(url: u, source: request.source) {
                        Label("播放器媒体 · 自动合并", systemImage: "rectangle.stack")
                    } else if usesWebSession {
                        Label("使用采集窗口登录状态", systemImage: "person.crop.circle")
                    } else {
                        Stepper("每个文件 \(count) 路连接", value: $count, in: 1...32).fixedSize()
                    }
                    Spacer()
                    Picker("加入队列", selection: $queue) {
                        Text("普通队列").tag(nil as UUID?)
                        ForEach(store.plans.filter { ["pending", "missed"].contains($0.status) }) { p in
                            Text(p.name).tag(Optional(p.id))
                        }
                    }.frame(width: 230)
                }
            }
            if let error = issue {
                Text(error).foregroundStyle(.orange).font(.caption)
            } else if !note.isEmpty {
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            } else if isWork {
                Text("打开作品页自动解析，点选视频即可下载。").font(.caption).foregroundStyle(.secondary)
            } else if isStream {
                Text("自动选择最高画质，可手动解析其他画质。未加密的视频分片会自动合并为 MP4。").font(.caption).foregroundStyle(.secondary)
            } else if usesWebSession, let u = link, Job.usesMediaRanges(url: u, source: request.source) {
                Text("自动识别播放器的分段数据，按顺序写入同一个媒体文件。").font(.caption).foregroundStyle(.secondary)
            } else if usesWebSession {
                Text("使用采集页的网站登录状态下载。暂停后将从头开始。").font(.caption).foregroundStyle(.secondary)
            } else if request.external {
                Text("来自浏览器。请确认下载地址及保存位置。").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                if queue == nil { Toggle("立即开始", isOn: $now) }
                if !request.websiteSession && !request.external && queue == nil {
                    Button("视频与网盘解析…") {
                        store.openParser(draft: input) { dismiss() }
                    }.help("将输入内容带到主页面，按回车开始解析")
                }
                if !detailed { Button("更多选项") { detailed = true }.buttonStyle(FeedbackButton(link: true)) }
                Spacer()
                Button(request.external ? "跳过" : "取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(
                    useDesk ? "解析并选择" : urls.count > 1
                        ? "添加 \(urls.count) 项" : queue != nil || !now ? "加入队列" : isWork ? "解析视频" : isStream ? "下载并合并 MP4" : "开始下载"
                ) { submit() }
                .keyboardShortcut(.defaultAction).disabled(urls.isEmpty || issue != nil)
            }
        }.padding(25).frame(width: 575)
            .onAppear {
                count = store.prefs.segments
                path = store.prefs.folder
                input = request.text
                queue = request.plan
                detailed = store.prefs.confirm
                if request.media { method = SourceType.page.rawValue }
                if request.hls {
                    method = SourceType.hls.rawValue
                } else if request.websiteSession {
                    method = SourceType.direct.rawValue
                }
                if let url = link, single, let proposed = request.mediaName(for: url, type: kind(url)) {
                    name = proposed.filename
                }
            }
            .onChange(of: input) { _, _ in
                token = UUID()
                variants = []
                note = ""
                quality = ""
                busy = false
            }
            .onChange(of: method) { _, _ in
                token = UUID()
                variants = []
                note = ""
                quality = ""
                busy = false
            }
    }
}
struct PlanView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var plan: Schedule
    @State private var links = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            DialogTitle(icon: "clock", text: "定时队列")
            TextField("队列名称", text: $plan.name).textFieldStyle(.roundedBorder)
            DatePicker("开始时间", selection: $plan.date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
            Picker("全部成功后", selection: $plan.after) {
                ForEach(AfterQueue.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if plan.after != .nothing { Text("执行结束操作前会再次询问。").font(.caption).foregroundStyle(.secondary) }
            LinkBox(text: $links)
            Text("关闭窗口后队列会继续运行。退出应用后错过的计划可在下次启动时处理。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("存储队列") {
                    plan.status = "pending"
                    store.savePlan(plan)
                    let items = uniqueLinks(links).map { u -> Job in
                        let n = safeName(u.lastPathComponent)
                        let r = store.prefs.match(n, host: u.host ?? "")
                        return Job(
                            url: u, name: n, type: u.pathExtension.lowercased() == "m3u8" ? .hls : .direct,
                            category: r?.id,
                            directory: r?.destination(store.prefs.folder, host: u.host ?? "") ?? store.prefs.folder,
                            connections: store.prefs.segments, phase: .planned, schedule: plan.id)
                    }
                    store.enqueue(items)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(
                    plan.name.isEmpty || plan.date <= Date() || lines(links).contains(where: { validWeb($0) == nil }))
            }
        }.padding(25).frame(width: 530)
    }
}
struct ScanView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let start: String
    var openSite: ((String) -> Void)? = nil
    @State private var address = ""
    @State private var filter = ""
    @State private var exts = ""
    @State private var info = "最多跟进 40 个同站网页，仅获取公开的静态链接。"
    @State private var depth = 0
    @State private var links = [URL]()
    @State private var selected = Set<URL>()
    @State private var task: Task<Void, Never>?
    var visible: [URL] { links.filter { filter.isEmpty || $0.absoluteString.localizedCaseInsensitiveContains(filter) } }
    func scan() {
        guard let url = validWeb(address) else { return }
        info = "正在采集…"
        selected = []
        links = []
        task = Task {
            do {
                let result = try await PageScanner.scan(url: url, depth: depth, extensions: exts) { p, n in
                    DispatchQueue.main.async { if task != nil { info = "已读取 \(p) 页，发现 \(n) 条链接" } }
                }
                guard !Task.isCancelled else { return }
                if !result.isEmpty
                    && result.allSatisfy({
                        $0.path.lowercased().contains("captcha") && $0.pathExtension.lowercased() == "js"
                    })
                {
                    links = []
                    info = "只找到验证脚本，请打开网页登录后检测媒体。"
                } else {
                    links = result
                    info = "找到 \(result.count) 条链接"
                }
            } catch {
                guard !Task.isCancelled else { return }
                info = error.localizedDescription
            }
            task = nil
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                DialogTitle(icon: "globe", text: "静态链接采集")
                if let openSite {
                    Button("打开网页登录") {
                        dismiss()
                        openSite(address)
                    }.disabled(validWeb(address) == nil)
                }
            }
            HStack {
                TextField("粘贴网页地址", text: $address).textFieldStyle(.roundedBorder).onSubmit {
                    if task == nil { scan() }
                }
                Button(task == nil ? "开始采集" : "停止") {
                    if let task {
                        task.cancel()
                        self.task = nil
                        info = "已停止采集"
                    } else {
                        scan()
                    }
                }.disabled(validWeb(address) == nil && task == nil)
            }
            HStack {
                Picker("跟进深度", selection: $depth) {
                    Text("仅本页").tag(0)
                    ForEach(1...3, id: \.self) { Text("\($0) 层").tag($0) }
                }.frame(width: 160)
                TextField("扩展名，可留空，如 mp4,zip,pdf", text: $exts).textFieldStyle(.roundedBorder)
            }
            HStack {
                Text(info).font(.caption).foregroundStyle(.secondary)
                Spacer()
                TextField("筛选结果", text: $filter).frame(width: 155).textFieldStyle(.roundedBorder)
            }
            List(visible, id: \.self) { url in
                Toggle(
                    isOn: Binding(
                        get: { selected.contains(url) },
                        set: { if $0 { selected.insert(url) } else { selected.remove(url) } })
                ) {
                    Text(url.absoluteString.removingPercentEncoding ?? url.absoluteString).lineLimit(1).truncationMode(
                        .middle
                    ).help(url.absoluteString)
                }
            }.frame(height: 280).overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.rule))
            HStack {
                Button("全选当前") { selected.formUnion(visible) }
                Button("清空选择") { selected = [] }
                Button("复制链接") {
                    copyText(links.filter { selected.contains($0) }.map(\.absoluteString).joined(separator: "\n"))
                }.disabled(selected.isEmpty)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加 \(selected.count) 项") {
                    let req = Request(
                        text: links.filter { selected.contains($0) }.map(\.absoluteString).joined(separator: "\n"),
                        source: validWeb(address))
                    store.focusWindow?()
                    store.present(.add(req))
                    dismiss()
                }.disabled(selected.isEmpty)
            }
        }.padding(24).frame(width: 675).onAppear {
            address =
                start.isEmpty
                ? (validWeb(NSPasteboard.general.string(forType: .string) ?? "")?.absoluteString ?? "") : start
        }.onDisappear { task?.cancel() }
    }
}
