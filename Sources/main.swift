import AppKit
import Combine
import SwiftUI
import UserNotifications

final class Application: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    #if CHECK_UI
        let store = Store(root: URL(fileURLWithPath: ProcessInfo.processInfo.environment["TEST_ROOT"]!))
    #else
        let store = Store()
    #endif
    var window: NSWindow!
    @MainActor private lazy var browser = BrowserPage()
    var item: NSStatusItem?
    var obs: AnyCancellable?
    private let shortcut = ParseShortcut()
    private var shortcutObserver: AnyCancellable?
    var pending = [URL]()
    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = MainWindow().environmentObject(store).environment(\.locale, Locale(identifier: "zh-Hans"))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 719),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.title = "ABC下载"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 920, height: 620)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        window.center()
        store.focusWindow = { [weak self] in self?.show() }
        store.resolveWork = { [weak self] page, done in
            guard let self else { done(.failure(URLError(.cancelled))); return {} }
            return WorkPlayer.resolve(page, store: self.store, choose: true, completion: done)
        }
        store.openCapture = { [weak self] address in
            DispatchQueue.main.async {
                guard let self else { return }
                self.show()
                self.browser.show(address: address, store: self.store)
            }
        }
        setMenus()
        #if CHECK_UI
            window.orderFrontRegardless()
            screenshot()
        #else
            window.setFrameAutosaveName("TideFetch Main")
            UNUserNotificationCenter.current().delegate = self
            obs = store.$prefs.map(\.menu).removeDuplicates().sink { [weak self] on in self?.status(on) }
            shortcutObserver = store.$prefs.map { $0.globalShortcut ?? true }.removeDuplicates().sink { [weak self] on in
                guard let self else { return }
                let ok = self.shortcut.set(on) { [weak self] in
                    guard let self else { return }
                    let input = NSPasteboard.general.string(forType: .string) ?? ""
                    let links = ParseShortcut.links(in: input)
                    guard !links.isEmpty else {
                        self.show()
                        self.store.toast("剪贴板里没有可解析的链接。")
                        return
                    }
                    self.store.openParser(draft: links, parse: true)
                }
                if !ok { self.store.toast("全局快捷键 ⌃⌥D 已被占用，仍可在主窗口按 ⌘L。") }
            }
            store.start()
            show()
            for u in pending { store.receive(u) }
            pending = []
            checkSaveAccess()
            DispatchQueue.global(qos: .utility).async { Bridge.reconnectAfterInstall() }
        #endif
    }
    private func checkSaveAccess() {
        let path = store.prefs.folder
        DispatchQueue.global(qos: .userInitiated).async {
            guard missingSaveAccess(path) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.store.prefs.folder == path, self.store.panel == nil,
                      self.window.attachedSheet == nil else { return }
                let alert = NSAlert()
                alert.messageText = "需要保存文件夹的写入权限"
                alert.informativeText = "当前无法写入 \(path)。\n\n你可以重新选择保存文件夹，或前往「系统设置 → 隐私与安全性 → 文件与文件夹」，允许ABC下载访问该位置。"
                alert.addButton(withTitle: "选择保存文件夹…")
                alert.addButton(withTitle: "打开系统设置")
                alert.addButton(withTitle: "稍后")
                alert.beginSheetModal(for: self.window) { response in
                    if response == .alertFirstButtonReturn, let folder = chooseFolder(path) {
                        if let issue = checkFolder(folder) { self.store.toast(issue); return }
                        var prefs = self.store.prefs
                        prefs.folder = folder
                        self.store.apply(prefs)
                        self.store.toast("保存位置已更新")
                    } else if response == .alertSecondButtonReturn,
                        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
                    {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls { if window == nil { pending.append(u) } else { store.receive(u) } }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        shortcut.stop()
        store.closeBrowser?()
        store.stop()
    }
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) { completionHandler([.banner, .list]) }
    @objc func show() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc func parseLinks() { store.openParser() }
    @objc func newDownload() {
        show()
        store.addDialog()
    }
    @objc func prefs() {
        show()
        store.present(.options("通用"))
    }
    @objc func scan() {
        show()
        store.present(.scan(""))
    }
    @objc func schedule() {
        show()
        store.present(.schedule(Schedule()))
    }
    @objc func search() {
        store.closeBrowser?()
        show()
        NotificationCenter.default.post(name: Notification.Name("TFSearch"), object: nil)
    }
    @objc func pause() { store.pauseAll() }
    @objc func resume() { store.resumeAll() }
    @objc func retry() { store.retryAll() }
    @objc func deselect() { store.selected = [] }
    @objc func selectJobs() { store.selected = Set(store.filtered.map(\.id)) }
    @objc func extensions() {
        show()
        store.present(.options("扩展"))
    }
    @objc func history(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID, let job = store.library.first(where: { $0.id == id }) { store.openFile(job) }
    }
    func add(_ m: NSMenu, _ title: String, _ action: Selector, _ key: String = "", responder: Bool = false) {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !responder { it.target = self }
        m.addItem(it)
    }
    func setMenus() {
        let bar = NSMenu()
        func menu(_ name: String) -> NSMenu {
            let sub = NSMenu(title: name)
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            bar.addItem(item)
            item.submenu = sub
            return sub
        }
        let root = menu("ABC下载")
        add(root, "关于ABC下载", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), responder: true)
        root.addItem(.separator())
        add(root, "设置…", #selector(prefs), ",")
        root.addItem(.separator())
        add(root, "隐藏ABC下载", #selector(NSApplication.hide(_:)), "h", responder: true)
        add(root, "退出ABC下载", #selector(NSApplication.terminate(_:)), "q", responder: true)
        let downloads = menu("下载")
        add(downloads, "解析新链接", #selector(parseLinks), "l")
        add(downloads, "新建下载…", #selector(newDownload), "n")
        add(downloads, "网页采集", #selector(scan), "g")
        add(downloads, "新建定时队列…", #selector(schedule), "t")
        downloads.addItem(.separator())
        add(downloads, "全部暂停", #selector(pause))
        add(downloads, "全部继续", #selector(resume))
        add(downloads, "重试失败任务", #selector(retry))
        downloads.addItem(.separator())
        add(downloads, "关闭窗口", #selector(NSWindow.performClose(_:)), "w", responder: true)
        let edit = menu("编辑")
        add(edit, "撤销", Selector(("undo:")), "z", responder: true)
        add(edit, "重做", Selector(("redo:")), "Z", responder: true)
        edit.addItem(.separator())
        add(edit, "剪切", #selector(NSText.cut(_:)), "x", responder: true)
        add(edit, "拷贝", #selector(NSText.copy(_:)), "c", responder: true)
        add(edit, "粘贴", #selector(NSText.paste(_:)), "v", responder: true)
        add(edit, "全选", #selector(NSText.selectAll(_:)), "a", responder: true)
        add(edit, "取消选择", #selector(deselect), "A")
        edit.addItem(.separator())
        add(edit, "搜索下载", #selector(search), "f")
        let windows = menu("窗口")
        add(windows, "显示主窗口", #selector(show), "1")
        add(windows, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m", responder: true)
        NSApp.windowsMenu = windows
        let support = menu("帮助")
        add(support, "安装浏览器扩展…", #selector(extensions))
        NSApp.mainMenu = bar
    }
    func status(_ enable: Bool) {
        if let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
        if !enable { return }
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        it.button?.image = NSImage(systemSymbolName: "arrow.down.to.line.circle", accessibilityDescription: "ABC下载")
        let m = NSMenu()
        m.delegate = self
        it.menu = m
        item = it
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add(menu, "ABC下载  ·  " + displaySize(Int64(store.totalSpeed)) + "/s", #selector(show))
        add(menu, "解析新链接", #selector(parseLinks))
        add(menu, "新建下载…", #selector(newDownload))
        add(menu, "全部暂停", #selector(pause))
        add(menu, "全部继续", #selector(resume))
        add(menu, "重试失败任务", #selector(retry))
        let recent = store.library.filter { $0.phase == .done }.sorted {
            ($0.finished ?? .distantPast) > ($1.finished ?? .distantPast)
        }.prefix(5)
        if !recent.isEmpty {
            menu.addItem(.separator())
            menu.addItem(withTitle: "最近完成", action: nil, keyEquivalent: "")
            for j in recent {
                add(menu, String(j.name.prefix(48)), #selector(history(_:)))
                menu.items.last?.representedObject = j.id
            }
        }
        menu.addItem(.separator())
        add(menu, "设置…", #selector(prefs))
        add(menu, "退出ABC下载", #selector(NSApplication.terminate(_:)), responder: true)
    }
    #if CHECK_UI
        func capture(_ window: NSWindow, _ name: String) {
            guard let v = window.contentView, let bitmap = v.bitmapImageRepForCachingDisplay(in: v.bounds) else {
                return
            }
            v.cacheDisplay(in: v.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(
                to: store.root.appendingPathComponent(name + ".png"))
        }
        func screenshot() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                self.capture(self.window, "main")
                for i in 0..<5 {
                    let url = URL(string: "https://example.org/asset-\(i).mp4")!
                    var j = Job(
                        url: url, name: ["海面与帆船 · 4K.mp4", "项目素材.zip", "海报设计.pdf", "参考音乐.wav", "封面.jpg"][i],
                        directory: "/tmp")
                    j.phase = [.running, .done, .failed, .paused, .waiting][i]
                    j.total = 300_000_000
                    j.bytes = i == 1 ? j.total : 100_000_000
                    j.parts = [0.9, 0.7, 0.2, 0.15, 0.05, 0]
                    if i == 2 { j.message = "HTTP 404" }
                    j.category = self.store.prefs.match(j.name, host: "")?.id
                    self.store.jobs.append(j)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    self.capture(self.window, "rows")
                    self.store.present(.add(Request(text: "https://example.org/landscape.m3u8")))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                        if let s = self.window.attachedSheet { self.capture(s, "add") }
                        exit(0)
                    }
                }
            }
        }
    #endif
}
let application = NSApplication.shared
let delegate = Application()
application.setActivationPolicy(.regular)
application.delegate = delegate
application.run()
