import AppKit
import SwiftUI

// A single, private pipe pair. Only the trusted native UI can request a download.
// URLs never appear in command-line arguments, global notifications or temporary files.
private struct Episode: Decodable, Identifiable {
    let id: Int
    let label, title: String
    let invalid: Bool
}
private struct Event: Decodable {
    let event: String
    let id, title, state, text, detail, collection, folder: String?
    let entries: [Episode]?
    let options: [String]?
    let subs, cover, dm, hdr: Bool?
    let count: Int?
}
private final class MediaDesk: ObservableObject {
    @Published var input = ""
    @Published var rows = [Event]()
    @Published var list: Event?
    @Published var selection = Set<Int>()
    @Published var height = 0
    @Published var message = ""
    @Published var busy = false
    @Published var folder = ""
    @Published var subs = true
    @Published var cover = false
    @Published var login = "none"
    @Published var authText = ""
    @Published var expanded = false
    weak var store: Store?
    @Published var dm = false
    @Published var hdr = false
    private var restarting = false
    private var toolOpen = false
    private var worker: Process?
    private var writer: FileHandle?
    private let outputQueue = DispatchQueue(label: "net.tidefetch.inline.write")
    private var batch = Set<String>()
    private var remaining = 0
    private var executable: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ABCParser.app/Contents/MacOS/ABCParser")
    }

    func send(_ op: String, _ fields: [String:Any] = [:]) {
        do {
            if worker == nil { try launch() }
            var msg = fields
            msg["op"] = op
            var data = try JSONSerialization.data(withJSONObject: msg)
            data.append(10)
            guard let writer, data.count <= 200000 else { throw AppError("链接过长，请分批解析。") }
            let packet = data
            outputQueue.async { try? writer.write(contentsOf: packet) }
        } catch {
            busy = false
            message = error.localizedDescription
        }
    }

    private func launch() throws {
        let p = Process()
        let input = Pipe(), output = Pipe()
        p.executableURL = executable
        p.arguments = ["--inline"]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        let reader = output.fileHandleForReading
        try p.run()
        worker = p
        writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            let decoder = JSONDecoder()
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                buffer.append(data)
                while let cut = buffer.firstIndex(of: 10) {
                    let line = buffer[..<cut]
                    if line.starts(with: "ABC1 ".utf8), let item = try? decoder.decode(Event.self, from: Data(line.dropFirst(5))) {
                        DispatchQueue.main.async { [weak self] in self?.event(item) }
                    }
                    buffer.removeSubrange(...cut)
                }
                if buffer.count > 20_000_000 { buffer.removeAll() }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.worker === p else { return }
                self.toolOpen = false
                self.worker = nil
                self.writer = nil
                self.busy = false
                self.remaining = 0
                self.batch.removeAll()
                self.rows = []
                self.list = nil
                self.login = "none"
                self.authText = ""
                if self.restarting {
                    self.restarting = false
                    self.send("state")
                } else {
                    self.store?.toast("解析服务未连接，请在这里重试。")
                    self.message = "解析服务未连接，请重试。"
                }
            }
        }
    }

    func event(_ value: Event) {
        switch value.event {
        case "ready":
            folder = value.folder ?? folder
            subs = value.subs ?? subs
            cover = value.cover ?? cover
            dm = value.dm ?? dm
            hdr = value.hdr ?? hdr
            syncAccount(value.state)
        case "account":
            syncAccount(value.state)
        case "forgot":
            store?.refreshParser()
            store?.toast(value.text ?? "已移除 \(value.count ?? 0) 条解析记录，文件保留在原处。")
        case "restart":
            restarting = true
        case "draft", "shortcut":
            store?.openParser(draft: value.text ?? "", parse: value.event == "shortcut")
        case "focus": store?.focusWindow?()
        case "tool":
            busy = false
            toolOpen = true
        case "return":
            toolOpen = false
            store?.refreshParser()
            store?.focusWindow?()
        case "auth":
            login = value.state ?? "none"
            authText = value.text ?? ""
            expanded = true
        case "error":
            busy = false
            message = value.text ?? "未能完成解析"
        case "row":
            busy = false
            guard let id = value.id else { return }
            if value.state == "loading" && remaining > 0 { batch.insert(id) }
            if value.state != "loading", batch.remove(id) != nil {
                remaining = max(0, remaining - 1)
                message = remaining == 0 ? "选集已处理，下载进度见下方" : "还有 \(remaining) 集待解析"
            }
            if let i = rows.firstIndex(where: { $0.id == id }) { rows[i] = value }
            else { rows.append(value) }
            if value.state == "error" { expanded = true }
        case "list":
            busy = false
            list = value
            selection = []
            expanded = true
        case "batch":
            remaining = value.count ?? 0
            busy = false
            message = remaining > 0 ? "正在按原始集号加入下载" : "所选视频已加入任务"
        default: break
        }
    }
    var pending: Bool { remaining > 0 }
    var shown: [Event] { rows.filter { $0.state != "added" || $0.collection != nil } }
    func parse() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !pending, !busy else { return }
        reset()
        busy = true
        expanded = true
        send("parse", ["text":text])
    }
    func reset() {
        rows.removeAll()
        list = nil
        selection = []
        message = ""
    }
    func downloadBatch() {
        guard let id = list?.id, !selection.isEmpty, !pending else { return }
        busy = true
        send("batch",["id":id, "indices":selection.sorted(), "quality":height])
        list = nil
        selection.removeAll()
    }
    func tool(_ page: String) {
        send("tool", ["page":page, "text": page == "files" ? input : ""])
    }
    func focusInput() {
        if toolOpen { send("dismiss") }
        if folder.isEmpty { send("state") }
    }
    private func syncAccount(_ state: String?) {
        guard let state, login != "busy", login != "open", state != login else { return }
        login = state
        authText = ""
    }
    func account(_ interactive: Bool) {
        login = "busy"
        authText = interactive ? "正在打开登录页…" : "正在检查已保存的登录…"
        expanded = true
        send("login", ["interactive":interactive])
    }
}

private struct ResultLine: View {
    @ObservedObject var desk: MediaDesk
    let item: Event
    @State private var quality = 0
    var body: some View {
        HStack(spacing: 9) {
            if item.state == "loading" { ProgressView().controlSize(.small) }
            else {
                Image(systemName: item.state == "error" ? "exclamationmark.circle" : item.state == "list" ? "list.number" : "film")
                    .foregroundStyle(item.state == "error" ? Color.orange : Color.accentColor)
            }
            VStack(alignment: .leading,spacing: 2) {
                Text(item.title ?? "").lineLimit(1).help(item.title ?? "")
                if let d = item.detail { Text(d).lineLimit(2).font(.caption).foregroundStyle(.secondary).help(d) }
            }
            Spacer()
            if let id = item.id {
                if let name = item.collection {
                    Button(name) { desk.busy = true; desk.send("list", ["id":id]) }
                        .disabled(desk.busy || desk.pending)
                }
                if let options = item.options, !options.isEmpty {
                    Picker("清晰度",selection:$quality) {
                        ForEach(options.indices, id: \.self) { i in Text(options[i]).tag(i) }
                    }.labelsHidden().frame(width:145)
                    Button("下载") { desk.send("download", ["id":id, "option":quality]) }
                        .buttonStyle(.borderedProminent)
                }
                if item.state == "error" {
                    Button("重试") { desk.send("retry",["id":id]) }.disabled(desk.pending)
                }
            }
        }.padding(.vertical,5)
    }
}

private struct EpisodeList: View {
    @ObservedObject var desk: MediaDesk
    let list: Event
    @State private var query = ""
    var body: some View {
        let entries = list.entries ?? []
        let displayed = query.isEmpty ? entries : entries.filter { ($0.label + " " + $0.title).localizedCaseInsensitiveContains(query) }
        let available = Set(displayed.filter { !$0.invalid }.map(\.id))
        let all = !available.isEmpty && available.isSubset(of:desk.selection)
        VStack(spacing:7) {
            HStack {
                Button { desk.list = nil } label: { Image(systemName: "chevron.left") }.help("返回解析结果")
                Label(list.title ?? "合集",systemImage:"folder").fontWeight(.medium).lineLimit(1)
                    .help(desk.folder + "/" + (list.title ?? "合集"))
                Text("\(entries.count) 集").foregroundStyle(.secondary)
                Spacer()
                TextField("筛选集数或标题",text:$query).textFieldStyle(.roundedBorder).frame(width:132)
                Button(all ? "取消全选" : "全选") {
                    if all { desk.selection.subtract(available) } else { desk.selection.formUnion(available) }
                }.disabled(available.isEmpty)
            }
            ScrollView {
                LazyVStack(alignment:.leading, spacing:1) {
                    ForEach(displayed) { e in
                        Toggle(isOn:Binding(get: {desk.selection.contains(e.id)},set:{ selected in
                            if selected { desk.selection.insert(e.id) } else { desk.selection.remove(e.id) }
                        })) {
                            HStack {
                                Text(e.label).fontWeight(.medium).monospacedDigit().foregroundStyle(Color.accentColor)
                                Text(e.title).lineLimit(1).help(e.title)
                                Spacer()
                                if e.invalid { Text("不可用").font(.caption) }
                            }.contentShape(Rectangle())
                        }.toggleStyle(.checkbox).disabled(e.invalid).padding(.vertical,3)
                    }
                }.padding(.horizontal,3)
            }.frame(height:140)
            HStack {
                Text("按原集号保存到同名合集文件夹").foregroundStyle(.secondary).font(.caption)
                Spacer()
                Picker("画质",selection:$desk.height) {
                    Text("最高画质").tag(0)
                    ForEach([2160,1440,1080,720,480],id:\.self) { h in Text("≤ \(String(h))p").tag(h) }
                }.fixedSize()
                Button("下载所选 \(desk.selection.count) 集") { desk.downloadBatch() }
                    .buttonStyle(.borderedProminent).disabled(desk.selection.isEmpty || desk.pending)
            }
        }
    }
}

struct InlinePanel: View {
    @EnvironmentObject var store: Store
    @StateObject private var desk = MediaDesk()
    @FocusState private var focus: Bool
    private var youtubeStatus: String {
        switch desk.login {
        case "ok": return "已登录"
        case "saved": return "待确认"
        case "checking", "busy": return "检查中"
        case "bad": return "已失效"
        default: return "未登录"
        }
    }
    private var accountButton: some View {
        HStack(spacing: 0) {
            Button { desk.tool("network") } label: {
                HStack(spacing: 7) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 21))
                        .foregroundStyle(Color.accentColor)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: desk.login == "bad" ? "exclamationmark.circle.fill" :
                                desk.login == "ok" ? "checkmark.circle.fill" : "key.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(desk.login == "bad" ? Color.red :
                                    desk.login == "ok" ? Color.green : Color.accentColor)
                                .padding(1).background(.background, in: Circle()).offset(x: 3, y: 2)
                        }
                    Text("账号登录").font(.system(size: 13, weight: .semibold))
                    if desk.login == "bad" {
                        Text("YouTube 已失效").font(.caption.weight(.medium)).foregroundStyle(.red)
                    }
                }.padding(.horizontal, 10).frame(height: 33)
            }
            .buttonStyle(FeedbackButton())
            .accessibilityLabel("账号登录").accessibilityValue("YouTube " + youtubeStatus)
            .help("管理网站和网盘账号 · YouTube " + youtubeStatus)
            Divider().frame(height: 17)
            Menu {
                Text("YouTube · " + youtubeStatus)
                Button("检查 YouTube 登录状态") { desk.account(false) }
                Button(desk.login == "bad" ? "重新登录 YouTube…" : "登录或切换 YouTube 账号…") { desk.account(true) }
                Divider()
                Button("管理网站和网盘账号…") { desk.tool("network") }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 32).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("YouTube 登录选项").help("YouTube 登录选项")
        }
        .fixedSize()
        .disabled(desk.login == "busy")
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor.opacity(0.26)).allowsHitTesting(false))
    }
    var body: some View {
        VStack(spacing:10) {
            HStack(spacing:9) {
                HStack(spacing:8) {
                    Image(systemName:"link").foregroundStyle(.secondary)
                    TextField("粘贴视频、播放列表、网盘或磁力链接", text:$desk.input)
                        .textFieldStyle(.plain).focused($focus).onSubmit { desk.parse() }
                    if !desk.input.isEmpty {
                        Button { desk.input = ""; if !desk.pending { desk.reset() } } label: {
                            Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).help("清空链接")
                    }
                    Button("粘贴") { desk.input = NSPasteboard.general.string(forType:.string) ?? ""; focus = true }
                        .buttonStyle(FeedbackButton(link:true))
                }.padding(.horizontal,10).frame(height:33)
                    .background(Color.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:9))
                    .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(focus ? Color.accentColor : .clear,lineWidth:1.5))
                Button(desk.busy ? "解析中…" : "解析") { desk.parse() }.buttonStyle(Primary())
                    .disabled(desk.input.isEmpty || desk.busy || desk.pending)
                if desk.login == "open" {
                    Button("完成登录") { desk.login="busy"; desk.send("finish") }.buttonStyle(.borderedProminent)
                } else {
                    accountButton
                }
                Tool(icon:desk.expanded ? "chevron.up" : "chevron.down",label:desk.expanded ? "收起解析" : "显示解析选项") {
                    desk.expanded.toggle()
                    if desk.expanded && desk.folder.isEmpty { desk.send("state") }
                }
            }
            if desk.expanded {
                HStack(spacing:13) {
                    Button {
                        if let path = chooseFolder(desk.folder.isEmpty ? store.prefs.folder : desk.folder) {
                            desk.send("folder",["path":path])
                        }
                    } label: {
                        Label(desk.folder.isEmpty ? "保存位置" : (desk.folder as NSString).abbreviatingWithTildeInPath,
                              systemImage:"folder").lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(FeedbackButton(link:true)).help(desk.folder)
                    Spacer()
                    Toggle("字幕", isOn:Binding(get:{desk.subs},set:{ desk.send("option",["key":"save_subs","enable":$0]) }))
                    Toggle("封面", isOn:Binding(get:{desk.cover},set:{ desk.send("option",["key":"save_cover","enable":$0]) }))
                    Toggle("弹幕", isOn:Binding(get:{desk.dm},set:{ desk.send("option",["key":"save_danmaku","enable":$0]) }))
                    Toggle("HDR", isOn:Binding(get:{desk.hdr},set:{ desk.send("option",["key":"show_hdr","enable":$0]) }))
                    Menu {
                        Button("当前链接的高级选项…") { desk.tool("files") }.disabled(desk.input.isEmpty)
                        Button("导入链接文件…") { desk.tool("import") }
                        Button("打开种子文件…") { desk.tool("torrent") }
                        Button("识别二维码…") { desk.tool("qr") }
                        Button("Telegram 对话…") { desk.tool("telegram") }
                        Button("网页媒体检测…") { desk.tool("sniff") }
                        Divider()
                        Button("记录与分区…") { desk.tool("history") }
                        Button("任务控制…") { desk.tool("tasks") }
                        Button("下载选项…") { desk.tool("download") }
                        Button("运行日志…") { desk.tool("log") }
                    } label: { Label("工具",systemImage:"ellipsis.circle") }.fixedSize()

                }.font(.system(size:12))
                if !desk.authText.isEmpty {
                    HStack {
                        Text(desk.authText).foregroundStyle(.secondary).font(.caption)
                        Spacer()
                        if desk.login == "bad" { Button("重新登录") { desk.account(true) } }
                        Button { desk.authText="" } label: { Image(systemName:"xmark") }.buttonStyle(.plain)
                    }
                }
                if !desk.message.isEmpty || desk.busy {
                    HStack {
                        if desk.busy { ProgressView().controlSize(.small) }
                        Text(desk.busy ? "正在读取媒体信息…" : desk.message).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                if let list = desk.list {
                    EpisodeList(desk:desk,list:list).id(list.id)
                } else if !desk.shown.isEmpty {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(desk.shown,id:\.id) { item in ResultLine(desk:desk,item:item) }
                        }
                    }.frame(height:min(145,CGFloat(desk.shown.count)*52))
                }
            }
        }.padding(.horizontal,24).padding(.bottom,12)
        .onAppear { desk.store = store }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("TFInline"))) { note in
            if let ids = note.userInfo?["forget"] as? [String] { desk.send("forget",["ids":ids]); return }
            if note.userInfo?["tools"] as? Bool == true { desk.tool("tasks"); return }
            desk.expanded = true
            focus = true
            if let draft = note.userInfo?["draft"] as? String, !draft.isEmpty { desk.input = draft }
            if note.userInfo?["parse"] as? Bool == true { desk.parse() }
            else { desk.focusInput() }
        }
    }
}
