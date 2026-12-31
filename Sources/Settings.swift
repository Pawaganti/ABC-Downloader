import AppKit
import SwiftUI
import UserNotifications

struct ActionEditor: View {
    @Binding var actions: Actions
    var body: some View {
        Section("文件整理") {
            Toggle("将日期加到文件名前", isOn: $actions.datePrefix)
            Toggle("将来源域名加到文件名前", isOn: $actions.domainPrefix)
            Toggle("存放到当天的日期文件夹", isOn: $actions.dateFolder)
            TextField("访达标签", text: $actions.tags, prompt: Text("用逗号分隔"))
            Toggle("将完整来源链接写入访达备注", isOn: $actions.comment)
            Toggle("记录文件名、时间和域名到本地日志", isOn: $actions.log)
            Toggle("下载完成后在访达中显示", isOn: $actions.reveal)
        }
        Section("高级操作") {
            Toggle("从 DMG 复制已通过系统验证的单个应用到「应用程序」", isOn: $actions.install)
            Text("仅用于可信来源。跳过重名或正在运行的应用，保留系统隔离属性。").font(.caption).foregroundStyle(.secondary)
            Picker("本地脚本", selection: $actions.scriptType) {
                ForEach(["Shell", "JavaScript", "AppleScript"], id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Text(actions.scriptPath.isEmpty ? "未选择" : actions.scriptPath).lineLimit(1).truncationMode(.middle).help(
                    actions.scriptPath)
                Spacer()
                if !actions.scriptPath.isEmpty { Button("移除") { actions.scriptPath = "" } }
                Button("选择脚本…") { if let f = pickFile() { actions.scriptPath = f } }
            }
            Text("请在「安全」中开启脚本。脚本会依次收到文件路径和原始链接两个参数。JavaScript 使用 macOS 自动化脚本。").font(.caption).foregroundStyle(
                .secondary)
        }
    }
}
struct RuleEditor: View {
    @Binding var r: Rule
    var body: some View {
        Form {
            Section("分类") {
                Toggle("启用此分类", isOn: $r.enabled)
                TextField("名称", text: $r.name)
                Picker("图标", selection: $r.symbol) {
                    ForEach(
                        [
                            "folder", "play.rectangle", "music.note", "photo", "doc.text", "archivebox", "shippingbox",
                            "camera", "paintbrush", "book", "waveform", "film", "externaldrive", "star",
                        ], id: \.self
                    ) { s in Image(systemName: s).tag(s) }
                }
                HStack {
                    TextField("保存路径", text: $r.path, prompt: Text("留空使用默认下载目录"))
                    Button("选择…") { if let v = chooseFolder(r.path.isEmpty ? defaultFolder : r.path) { r.path = v } }
                }
                Text("路径可含 %DATE_YYYYMMDD% 和 %SOURCE_DOMAIN%").font(.caption).foregroundStyle(.secondary)
            }
            Section("匹配规则") {
                TextField("扩展名", text: $r.exts, prompt: Text("mp4 mov mkv"))
                TextField("文件名", text: $r.names, prompt: Text("report-*.pdf"))
                TextField("MIME 类型", text: $r.mime, prompt: Text("video/*"))
                TextField("域名", text: $r.domains, prompt: Text("example.com *.example.org"))
                Text("每项可用空格或逗号分隔。先匹配扩展名，再依次匹配文件名、MIME 和域名。同一类型按列表顺序匹配。").font(.caption).foregroundStyle(.secondary)
            }
            ActionEditor(actions: $r.actions)
        }.formStyle(.grouped)
    }
}
struct RuleDialog: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var store: Store
    @State var rule: Rule
    var body: some View {
        VStack(spacing: 0) {
            DialogTitle(icon: "folder.badge.gearshape", text: "分类与自动化").padding([.horizontal, .top], 20)
            RuleEditor(r: $rule)
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    if let i = store.prefs.rules.firstIndex(where: { $0.id == rule.id }) {
                        store.prefs.rules[i] = rule
                    } else {
                        store.prefs.rules.append(rule)
                    }
                    store.persist()
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(
                    rule.name.isEmpty
                        || (!rule.path.isEmpty && !(rule.path as NSString).expandingTildeInPath.hasPrefix("/")))
            }.padding(15)
        }.frame(width: 560, height: 570)
    }
}
struct OptionsView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var store: Store
    @State var tab: String
    @State var prefs: Preferences
    @State private var status = ""
    @State private var password = ""
    @State private var installed = Bridge.installed
    @State private var editing: Rule?
    let tabs = ["通用", "连接", "分类", "自动化", "扩展", "安全", "关于"]
    let icons = ["gearshape", "network", "folder", "bolt", "puzzlepiece.extension", "lock.shield", "info.circle"]
    var general: some View {
        Form {
            Section("下载") {
                Destination(path: prefs.folder) { prefs.folder = $0 }
                Stepper("最多同时下载 \(prefs.simultaneous) 个文件", value: $prefs.simultaneous, in: 1...10)
                Toggle("新建任务时展开连接数与队列选项", isOn: $prefs.confirm)
                Toggle("记住上次手动选择的保存位置", isOn: $prefs.remember)
                Toggle("启动时继续上次未结束的下载", isOn: $prefs.resumeOnOpen)
                Toggle("下载期间阻止 Mac 自动睡眠", isOn: $prefs.preventSleep)
                Toggle("全局快捷键 ⌃⌥D 解析剪贴板中的链接", isOn: Binding(
                    get: { prefs.globalShortcut ?? true }, set: { prefs.globalShortcut = $0 }
                )).help("ABC下载运行时，按 Control + Option + D 打开解析结果。只在按键时读取链接。")
            }
            Section("窗口和通知") {
                Picker("外观", selection: $prefs.theme) {
                    ForEach(["跟随系统", "浅色", "深色"], id: \.self) { Text($0).tag($0) }
                }
                Toggle("在菜单栏显示快捷控制", isOn: $prefs.menu)
                Toggle("在程序坞图标显示下载数量", isOn: $prefs.dockBadge)
                Toggle("接收浏览器链接时激活主窗口", isOn: $prefs.activate)
                Toggle("下载成功或失败时发送通知", isOn: $prefs.notify)
                Toggle("播放提示音", isOn: $prefs.sound)
            }
        }.formStyle(.grouped)
    }
    var connection: some View {
        Form {
            Section("传输") {
                Stepper("每个文件默认 \(prefs.segments) 路连接", value: $prefs.segments, in: 1...32)
                TextField("总限速（KB/s）", value: $prefs.rate, format: .number.grouping(.never))
                Text("0 表示不限速。在支持 Range 的服务器上启用分段，实际连接数取决于文件大小和服务器响应。").font(.caption).foregroundStyle(.secondary)
                TextField("User-Agent", text: $prefs.userAgent, prompt: Text("仅适用于手动添加的链接"))
            }
            Section("代理") {
                Picker("类型", selection: $prefs.proxy) {
                    ForEach(["系统", "HTTP / HTTPS", "SOCKS5"], id: \.self) { Text($0).tag($0) }
                }
                if prefs.proxy != "系统" {
                    TextField("服务器", text: $prefs.proxyHost, prompt: Text("主机名或 IP"))
                    TextField("端口", value: $prefs.proxyPort, format: .number.grouping(.never))
                }
                Text("新的连接设置用于下一次传输。需身份认证的代理请使用系统网络设置。").font(.caption).foregroundStyle(.secondary)
            }
            Section("浏览器例外") {
                Text("在浏览器扩展弹窗里按站点、后缀或网址设置排除规则。按住 Delete 再点链接可临时使用浏览器下载。").font(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
    var classification: some View {
        Form {
            Section {
                Toggle("自动匹配文件分类", isOn: $prefs.organize)
                Text("上方分类优先匹配。编辑分类可指定保存文件夹、匹配规则和独立的下载后操作。").font(.caption).foregroundStyle(.secondary)
            }
            Section("匹配顺序") {
                ForEach(Array(prefs.rules.enumerated()), id: \.element.id) { i, r in
                    HStack {
                        Glyph(name: r.symbol).foregroundStyle(Color.ocean)
                        Text(r.name).lineLimit(1)
                        Spacer()
                        if !r.enabled { Text("未启用").foregroundStyle(.secondary) }
                        Tool(icon: "chevron.up", label: "上移", disabled: i == 0) { prefs.rules.swapAt(i, i - 1) }
                        Tool(icon: "chevron.down", label: "下移", disabled: i + 1 >= prefs.rules.count) {
                            prefs.rules.swapAt(i, i + 1)
                        }
                        Button("编辑") { editing = r }
                        Tool(icon: "minus.circle", label: "删除分类") {
                            if confirmAction("移除分类？", "文件和下载记录都会保留。", action: "移除") {
                                prefs.rules.removeAll { $0.id == r.id }
                            }
                        }
                    }
                }
                Button("添加分类…") { editing = Rule() }
            }
        }.formStyle(.grouped)
    }
    func tool(_ key: String, _ path: Binding<String>) -> some View {
        HStack {
            Text(key).fontWeight(.medium)
            Text(
                (prefs.executable(key)?.hasPrefix(Bundle.main.bundlePath + "/") == true)
                    ? (key == "yt-dlp" ? "内置 2026.12.12" : "内置 9.1") : (prefs.executable(key) ?? "未配置")
            ).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Spacer()
            if !path.wrappedValue.isEmpty { Button("移除") { path.wrappedValue = "" } }
            Button("选择…") {
                if let v = pickFile() {
                    if fm.isExecutableFile(atPath: v) { path.wrappedValue = v } else { status = "请选择可执行的工具文件" }
                }
            }
        }
    }
    @State private var preparingBrowsers = false
    @State private var firefox = false
    @State private var preparedItem: URL?
    @State private var browserFolderName = "ABC下载-浏览器扩展"
    @State private var downloadsBlocked = false

    private func deniedDownloads(_ error: Error) -> Bool {
        var problem: NSError? = error as NSError
        var denied = false
        var inDownloads = false
        for _ in 0..<4 {
            guard let issue = problem else { break }
            if issue.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(issue.code)
                || issue.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(issue.code) {
                denied = true
            }
            for field in [NSFilePathErrorKey, NSURLErrorKey, "NSDestinationFilePath"] {
                let value = issue.userInfo[field]
                if let path = (value as? URL)?.path ?? (value as? String),
                   path == defaultFolder || path.hasPrefix(defaultFolder + "/") {
                    inDownloads = true
                }
            }
            problem = issue.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return denied && inDownloads
    }

    private func prepareBrowsers() {
        guard !preparingBrowsers else { return }
        preparingBrowsers = true
        downloadsBlocked = false
        let useFirefox = firefox
        status = "正在准备浏览器扩展…"
        Task { @MainActor in
            defer { preparingBrowsers = false }
            do {
                let folder = try await Task.detached(priority: .userInitiated) {
                    try Bridge.prepareBrowsers()
                }.value
                installed = Bridge.installed
                browserFolderName = folder.deletingLastPathComponent().lastPathComponent
                let item = useFirefox
                    ? folder.deletingLastPathComponent().appendingPathComponent("Firefox/manifest.json")
                    : folder
                guard fm.fileExists(atPath: item.path) else {
                    throw AppError("找不到扩展文件，请尝试下方的「手动导出所有扩展」。")
                }
                preparedItem = item
                copyText(item.path)
                NSWorkspace.shared.activateFileViewerSelecting([item])
                status = "已复制路径，并在访达中选中 \(item.lastPathComponent)。请继续第 2、3 步。"
            } catch {
                preparedItem = nil
                downloadsBlocked = deniedDownloads(error)
                status = downloadsBlocked ? "ABC下载无法访问「下载」文件夹。" : error.localizedDescription
            }
        }
    }
    private func setupStep<Content: View>(_ number: Int, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Text(String(number)).font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(Color.ocean).frame(width: 25, height: 25)
                .background(Color.ocean.opacity(0.12), in: Circle())
                .accessibilityLabel("第 \(number) 步")
            VStack(alignment: .leading, spacing: 6, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var extensionGuide: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(Color.ocean)
                Text("安装说明").font(.title3.bold())
                Spacer()
                Text("无需注册账号").font(.callout).foregroundStyle(.secondary)
            }
            Picker("浏览器", selection: $firefox) {
                Text("Chrome、Edge、Brave、Arc 等").tag(false)
                Text("Firefox（临时）").tag(true)
            }.labelsHidden().pickerStyle(.segmented).disabled(preparingBrowsers)
                .onChange(of: firefox) { _, _ in
                    preparedItem = nil
                    status = ""
                }
            setupStep(1) {
                HStack(spacing: 12) {
                    Button("准备浏览器扩展") { prepareBrowsers() }.buttonStyle(Primary())
                    if preparingBrowsers {
                        ProgressView().controlSize(.small)
                    } else if let item = preparedItem {
                        Button("复制路径") {
                            copyText(item.path)
                            status = "已复制 \(item.lastPathComponent) 的路径。"
                        }.buttonStyle(FeedbackButton(link: true))
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([item])
                        }.buttonStyle(FeedbackButton(link: true))
                    }
                }.disabled(preparingBrowsers)
                Text("自动准备本机连接、复制路径，并在访达中选中要加载的\(firefox ? "文件" : "文件夹")。")
                    .foregroundStyle(.secondary)
                if downloadsBlocked {
                    Text("前往「系统设置 → 隐私与安全性 → 文件与文件夹 → ABC下载」，允许访问「下载」文件夹后重试。也可展开下方「连接管理与手动导出」，手动导出扩展并更新本机连接。")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
            Divider()
            setupStep(2) {
                if firefox {
                    Text("打开 Firefox 的调试页").fontWeight(.semibold)
                    Text("在地址栏输入 about:debugging 并回车。点「此 Firefox」，再点「临时载入附加组件」。")
                        .textSelection(.enabled)
                } else {
                    Text("打开浏览器的扩展管理页").fontWeight(.semibold)
                    Text("点浏览器的拼图图标 → 管理扩展程序。开启「开发者模式」，点「加载已解压的扩展程序」或「加载解压缩的扩展」。")
                }
            }
            Divider()
            setupStep(3) {
                Text(firefox ? "选择 manifest.json 文件" : "选择整个 Chromium 文件夹").fontWeight(.semibold)
                Label(firefox
                      ? "下载 → \(browserFolderName) → Firefox → manifest.json"
                      : "下载 → \(browserFolderName) → Chromium",
                      systemImage: "folder").font(.callout).foregroundStyle(Color.ocean)
                Text("也可在选择窗口按 ⇧⌘G，再按 ⌘V 粘贴路径，回车后确认选择。")
                Text(firefox ? "重启 Firefox 后，请重新执行第 2、3 步。" : "请保留扩展文件夹。更新后确认扩展卡片显示 1.3.0，再刷新作品页。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Label("刷新视频网页，播放后点浏览器工具栏的ABC下载图标，选中想要的视频即可下载。", systemImage: "play.rectangle")
                .font(.callout).foregroundStyle(Color.ocean).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.ocean.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 5)
    }
    var integration: some View {
        Form {
            Section { extensionGuide }
            Section {
                DisclosureGroup("连接管理与手动导出") {
                    Text("安装新浏览器或移动ABC下载后，请更新本机连接。断开连接后，浏览器将无法直接启动下载。")
                    HStack {
                        Button("更新本机连接") { register(true) }
                        if !installed.isEmpty { Button("断开本机连接") { register(false) } }
                        Button("复制 Chrome 扩展页地址") {
                            copyText("chrome://extensions")
                            status = "已复制扩展页地址。如需复制文件夹路径，请回到第 1 步。"
                        }
                    }
                    Text("其他兼容的 Chromium 浏览器请选择导出的 Chromium 文件夹。扩展会检测网页媒体，不会传递登录 Cookie。")
                    Button("手动导出所有扩展…") {
                        if let folder = chooseFolder(defaultFolder) {
                            let dest = URL(fileURLWithPath: folder).appendingPathComponent("ABC下载-浏览器扩展")
                            do {
                                try fm.copyItem(at: Bridge.folder, to: dest)
                                NSWorkspace.shared.open(dest)
                            } catch { status = error.localizedDescription }
                        }
                    }
                }.disabled(preparingBrowsers)
            }
            Section("内置媒体工具") {
                tool("yt-dlp", $prefs.yt)
                tool("ffmpeg", $prefs.ffmpeg)
                Text("已随应用内置 yt-dlp、FFmpeg 和 FFprobe，可直接使用。也可以指定其他可信版本。").font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
    func register(_ enable: Bool) {
        do {
            try Bridge.update(enable)
            installed = Bridge.installed
            if !enable { preparedItem = nil }
            status = enable ? "本机连接已更新，请刷新视频网页。" : "本机连接已断开。"
        } catch { status = error.localizedDescription }
    }
    var security: some View {
        Form {
            Section("下载安全") {
                Toggle("允许运行手动选择的本地脚本", isOn: $prefs.scripts)
                Text("脚本将以当前用户身份运行，可读取文件与原始链接。下载内容保留 macOS 隔离标记，HTTPS 证书始终由系统验证。").font(.caption).foregroundStyle(
                    .secondary)
            }
            Section("HTTPS 基本认证") {
                TextField("精确域名", text: $prefs.authHost, prompt: Text("files.example.com"))
                TextField("用户名", text: $prefs.authUser)
                SecureField("密码", text: $password, prompt: Text("留空不更改"))
                Text("仅用于指定主机 443 端口的文件直链。密码存放于本机钥匙串。").font(.caption).foregroundStyle(.secondary)
                Button("移除已保存的认证") {
                    let p = store.prefs
                    do {
                        try Vault.write(p.authUser + "@" + p.authHost.lowercased(), value: nil)
                        prefs.authUser = ""
                        prefs.authHost = ""
                        store.prefs.authUser = ""
                        store.prefs.authHost = ""
                        password = ""
                        store.persist()
                        status = "已移除认证"
                    } catch { status = error.localizedDescription }
                }.disabled(store.prefs.authUser.isEmpty)
            }
            Section("本机数据") {
                Text("下载队列会保存完整链接，可能包含临时访问参数。请妥善保管本机数据文件夹。").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("打开数据文件夹") { NSWorkspace.shared.open(store.root) }
                    Button("清理遗留分段…") { cleanOrphans() }
                }
            }
        }.formStyle(.grouped)
    }
    func cleanOrphans() {
        do {
            let ids = Set(store.jobs.map { $0.id.uuidString }).union(store.pendingRemove.map(\.uuidString))
            let list = try fm.contentsOfDirectory(at: store.staging, includingPropertiesForKeys: nil).filter {
                UUID(uuidString: $0.lastPathComponent) != nil && !ids.contains($0.lastPathComponent)
            }
            if list.isEmpty {
                status = "没有需要清理的遗留分段。"
                return
            }
            if confirmAction("清理 \(list.count) 份遗留分段？", "仅将不属于现有队列的临时分段移到废纸篓。", action: "清理") {
                for file in list { try fm.trashItem(at: file, resultingItemURL: nil) }
                status = "已移到废纸篓"
            }
        } catch { status = error.localizedDescription }
    }
    func save() {
        if prefs.rate < 0 || prefs.rate > 10_000_000 {
            tab = "连接"
            status = "限速应在 0 至 10000000 KB/s 之间。"
            return
        }
        if prefs.proxy != "系统", prefs.proxyConfig == nil {
            tab = "连接"
            status = "请填写有效的代理主机和端口。"
            return
        }
        if !password.isEmpty {
            guard !prefs.authUser.isEmpty, !prefs.authHost.isEmpty,
                validWeb("https://" + prefs.authHost)?.host?.lowercased() == prefs.authHost.lowercased()
            else {
                status = "请检查域名和用户名。"
                return
            }
            do { try Vault.write(prefs.authUser + "@" + prefs.authHost.lowercased(), value: password) } catch {
                status = error.localizedDescription
                return
            }
        }
        if prefs.notify && !store.prefs.notify {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { allowed, _ in
                if !allowed { DispatchQueue.main.async { store.toast("系统未允许通知，可在系统设置中开启。") } }
            }
        }
        if case .category(let id) = store.filter, !prefs.rules.contains(where: { $0.id == id && $0.enabled }) {
            store.filter = .all
        }
        store.apply(prefs)
        dismiss()
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 7) {
                    Text("设置").font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 9)
                        .padding(.bottom, 15)
                    ForEach(tabs.indices, id: \.self) { n in
                        Button {
                            tab = tabs[n]
                            status = ""
                        } label: {
                            HStack(spacing: 10) {
                                Glyph(name: icons[n])
                                Text(tabs[n])
                                Spacer()
                            }.padding(.horizontal, 11).frame(height: 33).background(
                                tab == tabs[n] ? Color.ocean.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .foregroundStyle(tab == tabs[n] ? Color.ocean : Color.primary).contentShape(Rectangle())
                        }.buttonStyle(FeedbackButton())
                    }
                    Spacer()
                }.padding(15).frame(width: 143).background(Color.side)
                Divider()
                Group {
                    switch tab {
                    case "通用": general
                    case "扩展": integration
                    case "连接": connection
                    case "安全": security
                    case "分类": classification
                    case "自动化": Form { ActionEditor(actions: $prefs.actions) }.formStyle(.grouped)
                    default:
                        VStack(spacing: 12) {
                            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
                            Text("ABC下载").font(.title.bold())
                            Text("版本 1.5.2  ·  macOS 14+").foregroundStyle(.secondary)
                            UpdatePanel()
                            Text("支持 HTTP、HTTPS 和 HLS · 链接解析组件 2.8.1").font(.callout)
                            Text("解析组件基于 MoyerZhang-Claude/link-downloader · GPL-3.0").font(.caption).foregroundStyle(.secondary)
                            Button("第三方工具许可与源代码") {
                                NSWorkspace.shared.open(Bundle.main.resourceURL!.appendingPathComponent("Licenses"))
                            }
                            Text("请仅下载有权保存的内容。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 18).frame(height: 55)
        }.frame(width: 685, height: 566)
            .sheet(item: $editing) { item in
                RuleDraft(rule: item) { new in
                    if let i = prefs.rules.firstIndex(where: { $0.id == new.id }) {
                        prefs.rules[i] = new
                    } else {
                        prefs.rules.append(new)
                    }
                }
            }
    }
}
struct RuleDraft: View {
    @Environment(\.dismiss) var dismiss
    @State var rule: Rule
    let submit: (Rule) -> Void
    var body: some View {
        VStack {
            RuleEditor(r: $rule)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    submit(rule)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(
                    rule.name.isEmpty
                        || (!rule.path.isEmpty && !(rule.path as NSString).expandingTildeInPath.hasPrefix("/")))
            }.padding(15)
        }.frame(width: 520, height: 515)
    }
}
