import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static let ocean = Color.accentColor
    static let side = Color(nsColor: .windowBackgroundColor)
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let rule = Color.primary.opacity(0.085)
}
struct Glyph: View {
    let name: String
    var size: CGFloat = 15
    var body: some View {
        Image(systemName: name).font(.system(size: size, weight: .medium)).frame(width: size + 4, height: size + 4)
    }
}
struct Tool: View {
    let icon: String
    let label: String
    var disabled = false
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Glyph(name: icon, size: 15).frame(width: 31, height: 30).background(
                hover && !disabled ? Color.primary.opacity(0.065) : .clear, in: RoundedRectangle(cornerRadius: 7)
            ).contentShape(Rectangle())
        }
        .buttonStyle(FeedbackButton()).disabled(disabled).opacity(disabled ? 0.36 : 1).onHover { hover = $0 }.help(label)
        .accessibilityLabel(label)
    }
}
// Keep keyboard focus visible independently of hover, selection and press.
private struct Interaction: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let pressed: Bool
    var prominent = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let over = enabled && hovered
        content
            .contentShape(Rectangle())
            .overlay {
                shape.fill(prominent ? Color.white.opacity(over && !pressed ? 0.13 : 0)
                                     : Color.accentColor.opacity(enabled && pressed ? 0.22 : over ? 0.10 : 0))
                .allowsHitTesting(false)
            }
            .overlay {
                shape.inset(by: -1).strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor),
                    lineWidth: enabled && focused ? 2 : over ? 0.8 : 0).allowsHitTesting(false)
            }
            .opacity(enabled ? 1 : 0.48)
            .brightness(enabled && pressed && prominent ? -0.13 : 0)
            .scaleEffect(!reduceMotion && enabled && pressed ? 0.975 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: over)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.07), value: pressed)
            .onHover { hovered = $0 }
    }
}
struct FeedbackButton: ButtonStyle {
    var link = false
    func makeBody(configuration: Configuration) -> some View {
        if link {
            configuration.label.foregroundStyle(Color.accentColor).padding(.horizontal, 3)
                .modifier(Interaction(pressed: configuration.isPressed))
        } else {
            configuration.label.modifier(Interaction(pressed: configuration.isPressed))
        }
    }
}
struct Primary: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 14)
            .frame(height: 32)
            .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .modifier(Interaction(pressed: configuration.isPressed, prominent: true))
    }
}
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
struct SpeedPlot: View {
    let data: [Double]
    var body: some View {
        Canvas { context, size in
            let peak = max(1024, data.max() ?? 0)
            var p = Path()
            for (n, v) in data.enumerated() {
                let point = CGPoint(
                    x: CGFloat(n) / CGFloat(max(1, data.count - 1)) * size.width,
                    y: (1 - CGFloat(v / peak)) * (size.height - 4) + 1)
                if n == 0 { p.move(to: point) } else { p.addLine(to: point) }
            }
            context.stroke(p, with: .color(.ocean), lineWidth: 1.5)
            p.addLine(to: CGPoint(x: size.width, y: size.height))
            p.addLine(to: CGPoint(x: 0, y: size.height))
            p.closeSubpath()
            context.fill(
                p,
                with: .linearGradient(
                    Gradient(colors: [.ocean.opacity(0.3), .ocean.opacity(0.02)]), startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}
struct SideItem: View {
    @EnvironmentObject var store: Store
    let filter: Filter
    let icon: String
    var tint: Color = .secondary
    var knownCount: Int? = nil
    @State private var hover = false
    var body: some View {
        let chosen = store.filter == filter
        let count = knownCount ?? store.library.lazy.filter { filter.includes($0) }.count
        Button {
            store.filter = filter
            store.query = ""
            store.selected = []
        } label: {
            HStack(spacing: 10) {
                Glyph(name: icon, size: 14).foregroundStyle(chosen ? Color.ocean : tint)
                Text(filter.title(store.prefs)).fontWeight(chosen ? .semibold : .regular).lineLimit(1)
                Spacer()
                Text(String(count)).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(
                    chosen ? Color.ocean : .secondary.opacity(0.85))
            }.frame(height: 34).padding(.horizontal, 11).contentShape(Rectangle())
                .foregroundStyle(chosen ? Color.ocean : Color.primary)
                .background(
                    chosen ? Color.ocean.opacity(0.115) : hover ? Color.primary.opacity(0.045) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(FeedbackButton()).onHover { hover = $0 }
        .contextMenu {
            if case .category(let id) = filter, let rule = store.prefs.rules.first(where: { $0.id == id }) {
                Button("编辑分类") { store.present(.category(rule)) }
            }
            if filter != .current && filter != .planned {
                Button("清空「\(filter.title(store.prefs))」记录…") {
                    store.askForget(store.library.filter { filter.includes($0) }, in:filter.title(store.prefs))
                }.disabled(count == 0)
            }
        }
    }
}
struct Sidebar: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                Text("ABC下载").font(.system(size: 17, weight: .bold))
            }.padding(.horizontal, 15).padding(.bottom, 21).padding(.top, 44)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    Button {
                        store.openParser()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill").font(.system(size: 17)).foregroundStyle(Color.accentColor)
                            Text("解析新链接").fontWeight(.medium)
                            Spacer()
                            Text("⌘L").font(.caption).foregroundStyle(.secondary)
                        }.padding(.horizontal, 11).frame(height: 35).contentShape(Rectangle())
                    }.buttonStyle(FeedbackButton()).help("解析视频、网盘、磁力链接和 Telegram 分享").padding(.bottom, 10)
                    Text("下载库").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(
                        .leading, 11
                    ).padding(.bottom, 5)
                    SideItem(filter: .all, icon: "tray.full")
                    SideItem(filter: .current, icon: "arrow.down.circle")
                    SideItem(filter: .complete, icon: "checkmark.circle")
                    SideItem(filter: .failed, icon: "exclamationmark.circle")
                    SideItem(filter: .planned, icon: "clock")
                    let groups = Dictionary(grouping:store.library, by: \.sourceName)
                    if !groups.isEmpty {
                        Divider().padding(.vertical, 9).padding(.horizontal, 10)
                        Text("下载来源").font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
                            .padding(.leading,11).padding(.bottom,4)
                        ForEach(groups.keys.sorted(), id: \.self) { name in
                            SideItem(filter:.site(name), icon:"globe", knownCount:groups[name]?.count)
                        }
                    }
                    Divider().padding(.vertical, 9).padding(.horizontal, 10)
                    HStack {
                        Text("文件分类").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            store.present(.category(Rule()))
                        } label: {
                            Glyph(name: "plus", size: 12)
                        }.buttonStyle(FeedbackButton()).help("新建分类")
                    }.padding(.horizontal, 11).padding(.bottom, 4)
                    ForEach(store.prefs.rules.filter { $0.enabled }) { r in
                        SideItem(filter: .category(r.id), icon: r.symbol)
                    }
                }.padding(.horizontal, 12)
            }.scrollIndicators(.hidden)
            VStack(spacing: 9) {
                HStack {
                    Glyph(name: "arrow.down", size: 13).foregroundStyle(Color.ocean)
                    Text(displaySize(Int64(store.totalSpeed)) + "/s").font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                    Spacer()
                    if store.prefs.rate > 0 {
                        Image(systemName: "speedometer").foregroundStyle(Color.ocean).help("已开启限速")
                    }
                }
                SpeedPlot(data: store.history).frame(height: 32)
                HStack {
                    Button {
                        store.present(.options("通用"))
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }.buttonStyle(FeedbackButton())
                    Spacer()
                    Tool(icon: "puzzlepiece.extension", label: "浏览器扩展") { store.present(.options("扩展")) }
                }
            }.padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 14)
        }.frame(width: 224).background(SidebarMaterial().ignoresSafeArea())
    }
}
// A small hand-drawn seascape, scaled to the current appearance.
struct EmptyState: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let search = !store.query.isEmpty
        let start = store.filter == .all && !search
        let plan = store.filter == .planned && !search
        return VStack(spacing: 10) {
            if start {
                Image(systemName: "arrow.down.circle").font(.system(size: 54, weight: .light)).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary).padding(.bottom, 7)
            } else {
                Image(systemName: search ? "magnifyingglass" : plan ? "clock" : "tray").font(
                    .system(size: 38, weight: .light)
                ).foregroundStyle(.secondary).padding(.bottom, 10)
            }
            Text(search ? "没有匹配的任务" : start ? "把下载链接拖到这里" : plan ? "还没有定时任务" : "这里暂时没有任务")
                .font(.system(size: 19, weight: .semibold))
            if search {
                Button("清除搜索") { store.query = "" }.buttonStyle(FeedbackButton(link: true))
            } else if plan {
                Text("新建队列，选择开始时间并添加链接。").foregroundStyle(.secondary)
                Button("新建定时队列") { store.present(.schedule(Schedule())) }.buttonStyle(Primary()).padding(.top, 9)
            } else {
                Text("按 ⌘N 新建下载，或按 ⌘L 解析视频和网盘链接").foregroundStyle(.secondary)
                HStack(spacing: 18) {
                    Button {
                        store.openParser()
                    } label: {
                        Label("解析新链接", systemImage: "link")
                    }.buttonStyle(Primary())
                    Button {
                        store.present(.scan(""))
                    } label: {
                        Label("网页采集", systemImage: "globe")
                    }.buttonStyle(FeedbackButton()).foregroundStyle(Color.ocean)
                }.padding(.top, 13)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 32)
    }
}
struct PartBar: View {
    let job: Job
    var body: some View {
        let parts = job.parts.isEmpty ? [job.ratio] : job.parts
        HStack(spacing: parts.count > 12 ? 1 : 2) {
            ForEach(0..<parts.count, id: \.self) { i in
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.secondary.opacity(0.18))
                        Rectangle().fill(job.phase == .failed ? Color.orange : Color.ocean).frame(
                            width: g.size.width * min(1, max(0, parts[i])))
                    }.clipShape(RoundedRectangle(cornerRadius: 1.6))
                }
            }
        }.frame(height: 5)
    }
}
struct DownloadRow: View {
    @EnvironmentObject var store: Store
    let job: Job
    var icon: String {
        let id = job.category
        return store.prefs.rules.first { $0.id == id }?.symbol ?? "doc"
    }
    var body: some View {
        let phase = job.phase
        let running = phase == .running
        let speed = (store.speeds[job.id] ?? store.parserSpeeds[job.id]) ?? 0
        let tint: Color = phase == .failed ? .orange : phase == .done || running ? .ocean : .secondary
        HStack(spacing: 13) {
            Glyph(name: icon, size: 19).foregroundStyle(tint).frame(width: 36, height: 40).background(
                tint.opacity(0.095), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 6) {
                Text(job.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(job.name)
                Text(job.message.isEmpty ? job.host : job.message).font(.system(size: 11)).foregroundStyle(
                    job.message.isEmpty || running ? Color.secondary : .orange
                ).lineLimit(1).help(job.message)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(
                        phase == .done
                            ? displaySize(job.bytes)
                            : displaySize(job.bytes) + (job.total > 0 ? " / " + displaySize(job.total) : "")
                    )
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    if phase != .done && job.total > 0 { Text("\(Int(job.ratio*100))%") }
                }.font(.system(size: 11)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                if phase != .done { PartBar(job: job) }
            }.frame(width: 155)
            VStack(alignment: .trailing, spacing: 4) {
                Text(phase.rawValue).foregroundStyle(tint)
                if running {
                    Text(displaySize(Int64(speed)) + "/s").monospacedDigit().foregroundStyle(.secondary).font(.caption)
                }
            }.font(.system(size: 12)).frame(width: 78, alignment: .trailing)
            HStack(spacing: 0) {
                if job.parserOrigin != nil && phase != .done && job.parserLocked == true {
                    Tool(icon: "arrow.up.right.square", label: "管理解析任务") { store.parserTools() }
                } else if phase == .done {
                    Tool(icon: "folder", label: "在访达中显示") { store.reveal(job) }
                } else if running || phase == .waiting {
                    Tool(icon: "pause.circle", label: "暂停") { store.pause([job.id]) }
                } else {
                    Tool(
                        icon: phase == .failed ? "arrow.clockwise.circle" : "play.circle",
                        label: phase == .failed ? "重试" : "开始", disabled: phase == .finishing
                    ) { store.resume([job.id]) }
                }
                Menu {
                    RowActions(items: [job])
                } label: {
                    Glyph(name: "ellipsis", size: 14)
                }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().frame(width: 24)
            }.frame(width: 57)
        }.padding(.horizontal, 6).padding(.vertical, 10).contentShape(Rectangle())
    }
}
extension Store {
    func reveal(_ j: Job) {
        if let u = j.resolvedFile {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        } else {
            toast("找不到文件，可能已移走或所在磁盘未连接")
        }
    }
    func openFile(_ j: Job) { if let u = j.resolvedFile { NSWorkspace.shared.open(u) } else { toast("找不到文件，请检查保存位置") } }
    func renameMedia(_ job: Job) {
        guard let original = job.resolvedFile else { toast("找不到文件，请检查保存位置"); return }
        let alert = NSAlert()
        alert.messageText = "重命名文件"
        alert.informativeText = "下载列表和访达会同步更新。文件格式保持为 \(original.pathExtension)。"
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 26))
        input.stringValue = original.deletingPathExtension().lastPathComponent
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn, let row = index(job.id) else { return }
        do {
            try jobs[row].renameCompletedFile(to: input.stringValue)
            flush()
        } catch { toast(error.localizedDescription) }
    }
    func askRemove(_ batch: [Job], trash: Bool = false) {
        guard !batch.isEmpty else { return }
        guard batch.allSatisfy({ $0.parserOrigin == nil }) else {
            toast("所选内容包含解析记录，请在任务详情中管理。")
            return
        }
        if confirmAction(
            trash ? "将所选文件移到废纸篓？" : "移除 \(batch.count) 条下载记录？", trash ? "所选记录也将移除。" : "保留已完成的文件，未完成任务的临时分段将被清除。",
            action: trash ? "移到废纸篓" : "移除")
        {
            remove(Set(batch.map(\.id)), trash: trash)
        }
    }
}
extension Store {
    func askForget(_ rows: [Job], in scope: String? = nil) {
        let saved = rows.filter(\.canForget)
        guard !saved.isEmpty else { toast("没有已完成或失败的记录。"); return }
        let label = scope.map { "清空「\($0)」中的 \(saved.count) 条记录？" }
            ?? (saved.count == 1 ? "移除这条下载记录？" : "移除选中的 \(saved.count) 条记录？")
        let name = saved.count == 1 ? saved[0].name + "\n" : ""
        if confirmAction(label, name + "只移除已完成或失败的记录，保留本地文件。下载中、暂停和定时任务不受影响。", action:"移除记录") {
            forgetHistory(Set(saved.map(\.id)))
        }
    }
}
struct RowActions: View {
    @EnvironmentObject var store: Store
    let items: [Job]
    var body: some View {
        if let j = items.first {
            let ids = Set(items.map(\.id))
            if items.contains(where: { $0.phase == .running || $0.phase == .waiting }) {
                Button("暂停") { store.pause(ids) }
            }
            if items.contains(where: { [.paused, .failed, .planned].contains($0.phase) }) {
                Button("继续或重试") { store.resume(ids) }
            }
            if items.contains(where: { $0.parserOrigin != nil }) {
                if items.count == 1 {
                    Button("显示详细信息") { store.selected = [j.id]; store.inspector = true }
                }
                if items.contains(where: { $0.phase != .done }) {
                    Button("任务控制…") { store.parserTools() }
                }
                if items.count == 1 && j.phase == .done && j.file != nil {
                    Button("在访达中显示") { store.reveal(j) }
                    Button("快速查看") { store.preview = j.resolvedFile }
                }
            } else {
            if items.contains(where: { $0.phase == .failed }) { Button("从头下载") { store.resume(ids, restart: true) } }
            if items.count == 1 {
                if j.phase == .failed || j.phase == .paused {
                    Button("更改保存位置…") {
                        if let dir = chooseFolder(j.directory), let i = store.index(j.id) {
                            store.jobs[i].directory = dir
                            store.jobs[i].manualDirectory = true
                            store.persist()
                        }
                    }
                }
                if j.phase == .done {
                    Button("打开文件") { store.openFile(j) }
                    Button("快速查看") { store.preview = j.resolvedFile }
                    Button("在访达中显示") { store.reveal(j) }
                    if MediaName.extensions.contains((j.name as NSString).pathExtension.lowercased()) {
                        Button("重命名…") { store.renameMedia(j) }
                    }
                }
                Button("重新添加链接…") {
                    store.present(
                        .add(
                            Request(
                                text: j.url.absoluteString, source: j.source, title: j.browserTitle ?? "", hls: j.type == .hls,
                                media: j.type == .page, websiteSession: j.websiteSession == true)))
                }
                if let page = QuickHandoff.workPage(j.url) ?? j.source {
                    Button("从来源网页重新采集…") { store.present(.scan(page.absoluteString)) }
                } else if j.type == .page || j.phase == .failed {
                    Button("在网页采集中登录…") { store.present(.scan(j.url.absoluteString)) }
                }
                Button("显示详细信息") {
                    store.selected = [j.id]
                    store.inspector = true
                }
            }
            Divider()
            Button("复制下载链接") { copyText(items.map { $0.url.absoluteString }.joined(separator: "\n")) }
            if items.contains(where: { !$0.canForget }) {
                Button("取消并移除任务…") { store.askRemove(items) }
            }
            if items.allSatisfy({ $0.phase == .done }) {
                Button("将文件移到废纸篓…", role: .destructive) { store.askRemove(items, trash: true) }
            }
            }
            if items.contains(where: { $0.canForget }) {
                Divider()
                Button(items.count == 1 ? "移除这条记录…" : "移除选中记录…") { store.askForget(items) }
            }
        }
    }
}
struct JobInspector: View {
    @EnvironmentObject var store: Store
    let job: Job
    func line(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(key).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(5).truncationMode(.middle).help(value)
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("任务详情").font(.headline)
                    Spacer()
                    Tool(icon: "xmark", label: "关闭") { store.inspector = false }
                }
                line("文件", job.name)
                PartBar(job: job)
                line("状态", job.phase.rawValue + "   " + displaySize(job.bytes))
                if let v = (store.speeds[job.id] ?? store.parserSpeeds[job.id]), v > 0, job.total > job.bytes {
                    line(
                        "预计剩余",
                        Duration.seconds(Double(job.total - job.bytes) / v).formatted(.time(pattern: .hourMinuteSecond))
                    )
                }
                if let origin = job.parserOrigin {
                    line("来源", job.parserPlatform ?? origin)
                    if job.phase != .done { Button("任务控制…") { store.parserTools() } }
                } else {
                line("传输方式", job.type.rawValue + " · " + String(job.connections) + " 路上限")
                if !job.mime.isEmpty { line("内容类型", job.mime) }
                line("来源地址", job.url.absoluteString)
                Button("复制链接") { copyText(job.url.absoluteString) }.buttonStyle(FeedbackButton(link: true))
                }
                line("保存位置", job.file?.path ?? job.directory)
                line("添加时间", job.created.formatted())
                if let finished = job.finished { line("完成时间", finished.formatted()) }
                if !job.message.isEmpty { line("提示", job.message) }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(width: 229).background(Color.side.opacity(0.6))
    }
}
struct TopBar: View {
    @EnvironmentObject var store: Store
    @FocusState private var focus: Bool
    var body: some View {
        HStack(spacing: 8) {
            Text(store.filter.title(store.prefs)).font(.system(size: 19, weight: .semibold)).lineLimit(1).truncationMode(
                .tail)
            Spacer(minLength: 7)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索文件或域名", text: $store.query).textFieldStyle(.plain).focused($focus)
                if !store.query.isEmpty {
                    Button {
                        store.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(FeedbackButton())
                }
            }.padding(.horizontal, 10).frame(width: 171, height: 32).background(
                Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9)
            )
             .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: focus ? 2 : 0).allowsHitTesting(false))
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("TFSearch"))) { _ in focus = true }
            Divider().frame(height: 20).padding(.horizontal, 5)
            let busy = store.library.contains { $0.phase == .running || $0.phase == .waiting }
            Tool(
                icon: busy ? "pause" : "play", label: busy ? "全部暂停" : "全部继续",
                disabled: !busy && !store.library.contains { $0.phase == .paused }
            ) { if busy { store.pauseAll() } else { store.resumeAll() } }
            Tool(icon: "globe", label: "网页采集") { store.present(.scan("")) }
            Tool(icon: "sidebar.right", label: "任务详情", disabled: store.selected.isEmpty) { store.inspector.toggle() }
            Button {
                store.addDialog()
            } label: {
                Label("新建下载", systemImage: "plus")
            }.buttonStyle(Primary()).padding(.leading, 5)
        }.padding(.horizontal, 20).frame(height: 62).background(.bar)
    }
}
struct PlanList: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("按计划开始").font(.headline)
                Spacer()
                Button("新建队列") { store.present(.schedule(Schedule())) }
            }
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(store.plans.sorted { $0.date < $1.date }) { p in
                        HStack {
                            Glyph(name: "clock", size: 16).foregroundStyle(Color.ocean)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.name).fontWeight(.medium)
                                Text(
                                    p.date.formatted() + "  ·  " + p.display
                                        + "  ·  \(store.library.filter{$0.schedule==p.id}.count) 项"
                                ).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if ["pending", "missed"].contains(p.status) {
                                Button("添加链接") { store.present(.add(Request(plan: p.id))) }
                                Button("现在执行") { store.runPlan(p.id) }
                                Button(p.status == "missed" ? "跳过" : "编辑") {
                                    if p.status == "missed" {
                                        store.runPlan(p.id, skip: true)
                                    } else {
                                        store.present(.schedule(p))
                                    }
                                }
                            }
                            Tool(icon: "trash", label: "移除队列，保留文件") {
                                if confirmAction("移除队列？", "未开始的任务将转为已暂停。", action: "移除") {
                                    if ["pending", "missed"].contains(p.status) { store.runPlan(p.id, skip: true) }
                                    store.plans.removeAll { $0.id == p.id }
                                    store.persist()
                                }
                            }
                        }.padding(10).background(Color.side, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }.frame(height: min(188, CGFloat(store.plans.count) * 67))
        }.padding(.horizontal, 24).padding(.bottom, 15)
    }
}
struct MainWindow: View {
    @EnvironmentObject var store: Store
    @State private var target = false
    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
            Divider()
            VStack(spacing: 0) {
                TopBar()
                InlinePanel()
                if !store.banner.isEmpty {
                    HStack {
                        Image(systemName: "info.circle")
                        Text(store.banner).lineLimit(2)
                        Spacer()
                        Tool(icon: "xmark", label: "关闭提示") { store.banner = "" }
                    }.padding(.horizontal, 15).padding(.vertical, 3).background(Color.ocean.opacity(0.08))
                }
                if store.filter == .planned && !store.plans.isEmpty { PlanList() }
                Divider()
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if store.filtered.isEmpty {
                            if store.filter == .planned && !store.plans.isEmpty {
                                Text("选择一个队列并添加下载链接").foregroundStyle(.secondary).frame(
                                    maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                EmptyState()
                            }
                        } else {
                            HStack(spacing: 13) {
                                Text("文件名").frame(maxWidth: .infinity, alignment: .leading)
                                Text("大小与进度").frame(width: 155, alignment: .leading)
                                Text("状态").frame(width: 78, alignment: .trailing)
                                Text("操作").frame(width: 57, alignment: .center)
                            }.foregroundStyle(.secondary).font(.system(size: 11, weight: .medium)).padding(
                                .horizontal, 25
                            ).frame(height: 34).background(Color.side.opacity(0.4))
                            Divider()
                            List(store.filtered, selection: $store.selected) { item in
                                DownloadRow(job: item).tag(item.id)
                            }.listStyle(.inset).scrollContentBackground(.hidden)
                                .contextMenu(forSelectionType: UUID.self) { ids in
                                    RowActions(items: store.library.filter { ids.contains($0.id) })
                                } primaryAction: { ids in
                                    if let item = store.library.first(where: { ids.contains($0.id) }) {
                                        if item.phase == .done { store.openFile(item) } else { store.inspector = true }
                                    }
                                }
                                .onKeyPress(.space) {
                                    if let item = store.picked.first { store.preview = item.resolvedFile }
                                    return .handled
                                }
                                .onDeleteCommand {
                                    let rows = store.picked
                                    if rows.contains(where: { $0.canForget }) { store.askForget(rows) }
                                    else { store.askRemove(rows) }
                                }
                        }
                    }
                    if store.inspector, let item = store.picked.first {
                        Divider()
                        JobInspector(job: item)
                    }
                }
                Divider()
                HStack(spacing: 13) {
                    Circle().fill(
                        store.library.contains(where: { $0.phase == .running })
                            ? Color.ocean : Color.secondary.opacity(0.5)
                    ).frame(width: 6, height: 6)
                    Text(store.selected.isEmpty ? "共 \(store.filtered.count) 项" : "已选 \(store.selected.count) 项")
                    if !store.library.isEmpty {
                        Text("\(store.library.filter{$0.phase == .running}.count) 项下载中").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.filtered.contains(where: { $0.canForget }) {
                        Button(store.query.isEmpty ? "清空记录…" : "清空搜索结果…") {
                            let scope = store.filter.title(store.prefs) + (store.query.isEmpty ? "" : " · " + store.query)
                            store.askForget(store.filtered, in:scope)
                        }.buttonStyle(FeedbackButton(link:true)).help("只清空当前列表中的已完成或失败记录，保留本地文件")
                    }
                    Button {
                        let path = URL(fileURLWithPath: store.prefs.folder)
                        if !NSWorkspace.shared.open(path) { store.toast("无法打开保存位置，请在设置中重新选择。") }
                    } label: {
                        Label((store.prefs.folder as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(FeedbackButton()).help("打开下载文件夹")
                }.foregroundStyle(.secondary).font(.system(size: 11)).padding(.horizontal, 22).frame(height: 36)
            }.background(Color.canvas)
        }
        .allowsHitTesting(store.browserPane == nil)
        .accessibilityHidden(store.browserPane != nil)
        .disabled(store.browserPane != nil)
        .overlay { if let browser = store.browserPane { browser.environmentObject(store) } }
        .frame(minWidth: 920, minHeight: 620)
        .ignoresSafeArea()
        .tint(Color.ocean)
        .onChange(of: store.filter) { _, _ in store.selected = [] }
        .onChange(of: store.library.count) { _, _ in
            if case .site = store.filter, !store.library.contains(where: store.filter.includes) { store.filter = .all }
        }
        .onChange(of: store.query) { _, _ in store.selected.formIntersection(Set(store.filtered.map(\.id))) }
        .quickLookPreview($store.preview)
        .onDrop(of: [UTType.url, UTType.plainText], isTargeted: $target) { providers in
            for provider in providers {
                if provider.canLoadObject(ofClass: NSURL.self) {
                    _ = provider.loadObject(ofClass: NSURL.self) { obj, _ in
                        if let u = obj as? URL, validWeb(u.absoluteString) != nil {
                            DispatchQueue.main.async { store.present(.add(Request(text: u.absoluteString))) }
                        }
                    }
                } else {
                    _ = provider.loadObject(ofClass: NSString.self) { obj, _ in
                        if let text = obj as? String, !uniqueLinks(text).isEmpty {
                            DispatchQueue.main.async { store.present(.add(Request(text: text))) }
                        }
                    }
                }
            }
            return true
        }
        .overlay {
            if target {
                RoundedRectangle(cornerRadius: 19).strokeBorder(
                    Color.ocean, style: StrokeStyle(lineWidth: 3, dash: [8])
                ).padding(7).allowsHitTesting(false)
            }
        }
        .sheet(item: $store.panel, onDismiss: store.afterDismiss) { panel in
            Group {
                switch panel {
                case .add(let r): AddView(request: r)
                case .options(let tab): OptionsView(tab: tab, prefs: store.prefs)
                case .schedule(let p): PlanView(plan: p)
                case .scan(let string): ScanView(start: string)
                case .category(let r): RuleDialog(rule: r)
                }
            }.environmentObject(store).tint(Color.ocean)
        }
    }
}
