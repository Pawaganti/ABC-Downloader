import AppKit
import SwiftUI
import WebKit

/// A browser owned by this application. Its profile is managed entirely by
/// WebKit. A user can authenticate with the website without sharing a browser
/// profile, typing credentials into a native form, or exporting cookies.
@MainActor
final class CaptureSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    fileprivate weak var work: WorkPlayer?
    @Published var urlText = ""
    @Published var origin = ""
    @Published var loading = false
    @Published var reading = false
    @Published var back = false
    @Published var forward = false
    @Published var notice = ""
    @Published var items = [RenderedItem]()
    @Published var panelOpen = true
    @Published var currentURL: URL?
    @Published var scanningNote = "在左侧网页登录并播放视频，应用会自动检测媒体。"
    @Published var clearing = false
    @Published private(set) var signInState = "unknown"
    @Published private(set) var refreshSoon = false
    private var allowRecovery = true
    private var pendingPlayerCheck = false
    private var renderedAddress = ""
    private var loadingObservation: NSKeyValueObservation?
    private let signals = CaptureSignals()
    private var popups = [ObjectIdentifier: (NSWindow, WKWebView)]()
    private var urlObservation: NSKeyValueObservation?
    private var epoch = 0
    private var opened = false
    private var busyDetect = false
    var pageTitle: String { web.title ?? "" }
    init(profile: WKWebsiteDataStore? = nil) {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = profile ?? .default()
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.defaultWebpagePreferences.allowsContentJavaScript = true
        c.mediaTypesRequiringUserActionForPlayback = .all
        signals.install(in: c.userContentController)
        web = WKWebView(frame: .zero, configuration: c)
        super.init()
        signals.session = self
        web.navigationDelegate = self
        loadingObservation = web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.opened, !self.clearing else { return }
                self.loading = self.web.isLoading
            }
        }
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        urlObservation = web.observe(\.url, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.syncLocation() }
        }
    }
    static func allowed(_ u: URL) -> Bool {
        guard validWeb(u.absoluteString) != nil else { return false }
        return u.scheme?.lowercased() == "https"
            || (u.scheme?.lowercased() == "http"
                && ["localhost", "127.0.0.1", "::1"].contains(u.host ?? ""))
    }
    var canLoad: Bool { validWeb(urlText).map(Self.allowed) ?? false }
    private func syncLocation() {
        guard let u = web.url, Self.allowed(u) else { return }
        if currentURL != u {
            if currentURL != nil && currentURL?.path != u.path { allowRecovery = true }
            let keepStatus = currentURL.map(SiteSignIn.isWork) == true && SiteSignIn.isWork(u)
            if !keepStatus { resetPageState() }
            epoch += 1
            items = []
            reading = false
            busyDetect = false
            if let c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
                var display = c
                // Do not copy query parameters from authentication redirects into the address bar.
                display.query = nil
                display.fragment = nil
                renderedAddress = display.url?.absoluteString ?? u.host ?? ""
                urlText = renderedAddress
            }
            currentURL = u
            origin = (u.host ?? "") + (u.port.map { ":" + String($0) } ?? "")
        }
        back = web.canGoBack
        forward = web.canGoForward
    }
    private func resetPageState() {
        signInState = "unknown"
        refreshSoon = false
        pendingPlayerCheck = false
    }
    func playerChanged() {
        guard opened, !clearing, let u = web.url, Self.allowed(u) else { return }
        if currentURL != u { syncLocation() }
        if busyDetect {
            pendingPlayerCheck = true
            return
        }
        detect(auto: true)
    }
    func pageStateChanged(_ status: String) {
        guard let u = web.url, SiteSignIn.isWork(u), opened, !clearing else { return }
        if currentURL != u { syncLocation() }
        let previous = signInState
        signInState = status
        if status != "dialog" { refreshSoon = false }
        if status == "member" || (previous == "dialog" && status != "dialog") { playerChanged() }
    }
    func keepWaiting() {
        allowRecovery = false
        refreshSoon = false
    }
    func refreshWork() {
        guard let u = web.url, u == currentURL, SiteSignIn.isWork(u), !clearing, opened else { return }
        keepWaiting()
        web.reloadFromOrigin()
    }
    private var canRecover: Bool {
        guard let page = web.url, currentURL == page, SiteSignIn.isWork(page) else { return false }
        return opened && !clearing && allowRecovery && signInState == "dialog"
            && web.window?.isKeyWindow == true && web.window?.attachedSheet == nil
            && urlText == renderedAddress && popups.isEmpty
    }
    func loginFrameChanged(_ event: String, frame: WKFrameInfo) {
        if event == "end" || event == "pending" {
            refreshSoon = false
            return
        }
        if event == "stalled" {
            refreshSoon = canRecover
            return
        }
        guard event == "recover", refreshSoon else { return }
        guard canRecover else {
            refreshSoon = false
            return
        }
        let key = epoch
        // Verify both documents again. A dismissed, navigated, hidden or
        // replaced login frame cannot reload a different work in this window.
        web.evaluateJavaScript(SiteSignIn.verify, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.epoch == key else { return }
            guard (try? result.get() as? Bool) == true, self.canRecover, self.refreshSoon else {
                self.refreshSoon = false
                return
            }
            self.web.evaluateJavaScript(SiteSignIn.verify, in: frame, in: .defaultClient) {
                [weak self] check in
                guard let self, self.epoch == key else { return }
                defer { self.refreshSoon = false }
                if (try? check.get() as? Bool) == true, self.canRecover, self.refreshSoon {
                    self.refreshWork()
                }
            }
        }
    }
    func visitAddressBar() {
        // The visible address omits callback query strings. Reopening the
        // untouched page must still preserve its original navigation.
        if opened, currentURL != nil, urlText == renderedAddress, web.url == currentURL {
            web.reload()
        } else {
            go(urlText)
        }
    }
    func go(_ address: String) {
        guard !clearing else { return }
        guard let u = validWeb(address), Self.allowed(u) else {
            notice = "登录采集请使用完整的 HTTPS 地址。普通 HTTP 网页可以使用「静态链接」。"
            return
        }
        notice = ""
        urlText = address
        allowRecovery = true
        opened = true
        web.load(URLRequest(url: u))
    }
    func reload() {
        guard opened else { return }
        if loading {
            web.stopLoading()
            loading = false
        } else {
            web.reload()
        }
    }
    func stop() {
        opened = false
        signals.session = nil
        loadingObservation?.invalidate()
        resetPageState()
        epoch += 1
        for (_, pair) in popups {
            pair.1.stopLoading()
            pair.0.close()
        }
        popups.removeAll()
        web.stopLoading()
        web.pauseAllMediaPlayback()
        if WebFileTransfer.sessionView === web { WebFileTransfer.sessionView = nil }
        web.navigationDelegate = nil
        web.uiDelegate = nil
        urlObservation?.invalidate()
    }
    func clearSession() {
        guard !clearing else { return }
        clearing = true
        resetPageState()
        loading = false
        epoch += 1
        reading = false
        busyDetect = false

        for (_, pair) in popups {
            pair.1.stopLoading()
            pair.0.close()
        }
        popups.removeAll()
        web.stopLoading()
        web.pauseAllMediaPlayback()
        web.loadHTMLString("<!doctype html><title></title>", baseURL: nil)
        opened = false
        currentURL = nil
        renderedAddress = ""
        urlText = ""
        origin = ""
        items = []
        back = false
        forward = false
        let profile = web.configuration.websiteDataStore
        profile.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast
        ) {
            [weak self] in
            self?.notice = "已清除ABC下载内的网站登录状态和缓存。"
            self?.clearing = false
        }
    }
    func webView(
        _ v: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let u = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        if action.targetFrame?.isMainFrame == false {
            decisionHandler(
                ["https", "about", "blob", "data"].contains(u.scheme ?? "") || Self.allowed(u)
                    ? .allow : .cancel)
            return
        }
        if u.absoluteString == "about:blank" {
            decisionHandler(.allow)
            return
        }
        guard Self.allowed(u) else {
            if v === web { notice = "此链接无法在登录采集窗口打开，请使用网站提供的 HTTPS 登录方式。" }
            decisionHandler(.cancel)
            return
        }
        if action.shouldPerformDownload && v === web {
            decisionHandler(.cancel)
            offerDownload(u)
            return
        }
        decisionHandler(.allow)
    }
    func webView(
        _ v: WKWebView, decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if response.isForMainFrame, let u = response.response.url,
            let http = response.response as? HTTPURLResponse,
            !response.canShowMIMEType
                || http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix(
                    "attachment") == true
        {
            decisionHandler(.cancel)
            if v === web, (200...299).contains(http.statusCode), Self.allowed(u) { offerDownload(u) }
            return
        }
        decisionHandler(.allow)
    }
    func offerDownload(_ u: URL) {
        guard work == nil else { return }
        let ext = u.pathExtension.lowercased()
        guard !["html", "js", "php", "ts", "m4s", "mpd"].contains(ext) else { return }
        let candidate = RenderedItem(url: u, kind: ext == "m3u8" ? "hls" : "file", label: "网站提供的下载")
        items.removeAll { $0.id == candidate.id }
        items.insert(candidate, at: 0)
        panelOpen = true
        notice = "请确认右侧的网站下载链接。"
        loading = false
    }
    func webView(_ v: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard v === web, !clearing else { return }
        notice = ""
        loading = true
        resetPageState()
        epoch += 1
        items = []
        reading = false
        busyDetect = false

        scanningNote = "页面加载后播放视频，即可自动检测。"
    }
    func webView(_ v: WKWebView, didCommit navigation: WKNavigation!) {
        if v === web {
            if work == nil { WebFileTransfer.sessionView = web }
            syncLocation()
        } else if let host = v.url?.host {
            popups[ObjectIdentifier(v)]?.0.title = "网站弹窗 · " + host
        }
    }
    func webView(_ v: WKWebView, didFinish navigation: WKNavigation!) {
        guard v === web else { return }
        loading = false
        guard !clearing, opened else { return }
        syncLocation()
        if currentURL != nil { playerChanged() }
    }
    func webView(
        _ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError error: Error
    ) {
        failed(v, error)
    }
    func webView(_ v: WKWebView, didFail n: WKNavigation!, withError error: Error) {
        failed(v, error)
    }
    private func failed(_ v: WKWebView, _ error: Error) {
        let failure = error as NSError
        if (failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled)
            || (failure.domain == "WebKitErrorDomain" && failure.code == 102)
        {
            return
        }
        if v === web {
            loading = false
            notice = "页面载入失败 · " + error.localizedDescription
            work?.fail(notice)
        } else if popups[ObjectIdentifier(v)] != nil {
            notice = "网站弹窗载入失败（错误 " + String(failure.code) + "）。请关闭弹窗后从原网页重试。"
        }
    }
    func webViewWebContentProcessDidTerminate(_ v: WKWebView) {
        if v === web {
            loading = false
            epoch += 1
            resetPageState()
            reading = false
            busyDetect = false
            items = []
            notice = "网页进程已退出，可点击刷新重新载入。"
            work?.fail("作品页已停止响应，请重试。")
        } else {
            notice = "网站弹窗已停止响应，请关闭弹窗后从原网页重试。"
        }
    }
    func webView(
        _ v: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard action.targetFrame == nil, popups.count < 4 else { return nil }
        if let u = action.request.url, u.absoluteString != "about:blank", !Self.allowed(u) {
            return nil
        }
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.uiDelegate = self
        child.navigationDelegate = self
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 650),
            styleMask: [.titled, .resizable, .closable],
            backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "网站弹窗"
        w.contentView = child
        w.delegate = self
        popups[ObjectIdentifier(child)] = (w, child)
        w.center()
        w.makeKeyAndOrderFront(nil)
        return child
    }
    func webViewDidClose(_ v: WKWebView) { popups[ObjectIdentifier(v)]?.0.close() }
    func webView(
        _ v: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        guard let w = v.window else {
            completionHandler()
            return
        }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = String(message.prefix(800))
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: w) { _ in completionHandler() }
    }
    func webView(
        _ v: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let w = v.window else {
            completionHandler(false)
            return
        }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = String(message.prefix(800))
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: w) { response in
            completionHandler(response == .alertFirstButtonReturn)
        }
    }
    func detect(auto: Bool = false) {
        guard let page = web.url, Self.allowed(page), !clearing, !busyDetect else { return }
        if !auto { panelOpen = true }
        busyDetect = true
        reading = !auto
        let key = epoch
        web.evaluateJavaScript(RenderedMedia.script, in: nil, in: .defaultClient) {
            [weak self] result in
            guard let self, self.epoch == key else { return }
            self.busyDetect = false
            self.reading = false
            defer {
                if self.pendingPlayerCheck {
                    self.pendingPlayerCheck = false
                    self.playerChanged()
                }
            }
            switch result {
            case .failure:
                if !auto { self.scanningNote = "页面还未就绪。请等网站加载完毕后再检测。" }
            case .success(let raw):
                let metadata = raw as? [String: Any]
                if let work = self.work {
                    work.detect(raw, page: page, session: self)
                    return
                }
                let found = RenderedMedia.parse(raw, page: page)
                let pinned = self.items.filter { $0.label == "网站提供的下载" }
                let next = pinned + found.filter { item in !pinned.contains(where: { $0.id == item.id }) }
                if self.items != next { self.items = next }
                if self.items.isEmpty {
                    if metadata?["protectedMedia"] as? Bool == true {
                        self.scanningNote = "此播放器使用受保护媒体，请使用网站提供的下载入口。"
                    } else if metadata?["blobOnly"] as? Bool == true {
                        self.scanningNote = "播放器使用了临时媒体对象，暂未发现可用直链。可以使用网站提供的下载入口。"
                    } else if metadata?["hasVideo"] as? Bool == true {
                        self.scanningNote = "已识别到播放器。请播放几秒后再检测，或使用网站提供的下载入口。"
                    } else {
                        self.scanningNote = auto ? "在网页内完成登录或验证，再播放视频并检测。" : "当前页没有检测到媒体。请完成网站验证并播放视频，再点检测。"
                    }
                }
            }
        }
    }
    func request(for item: RenderedItem) -> Request {
        var from = currentURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        from?.query = nil
        from?.fragment = nil
        let stream = item.kind == "hls"
        let isMedia = stream || item.kind == "video" || item.kind == "audio"
            || MediaName.extensions.contains(item.url.pathExtension.lowercased())
        return Request(
            text: item.url.absoluteString, source: from?.url, title: isMedia ? pageTitle : "", hls: stream, websiteSession: true)
    }
}
extension CaptureSession: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow,
            let key = popups.first(where: { $0.value.0 === w })?.key
        else {
            return
        }
        if let (_, child) = popups.removeValue(forKey: key) {
            child.stopLoading()
            child.uiDelegate = nil
            child.navigationDelegate = nil
        }
    }
}

private struct EmbeddedSite: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct CaptureScreen: View {
    @ObservedObject var session: CaptureSession
    @EnvironmentObject var store: Store
    @State private var staticLinks = false
    @State private var cleaning = false
    @FocusState private var editing: Bool
    @State private var zoom = 0.85
    @State private var confirmation: Request?
    private func visit() {
        editing = false
        session.visitAddressBar()
    }
    private var toolbar: some View {
        HStack(spacing: 5) {
            Tool(icon: "chevron.left", label: "后退", disabled: !session.back) { session.web.goBack() }
            Tool(icon: "chevron.right", label: "前进", disabled: !session.forward) {
                session.web.goForward()
            }
            Tool(
                icon: session.loading ? "xmark" : "arrow.clockwise",
                label: session.loading ? "停止载入" : "刷新网页",
                disabled: session.currentURL == nil && !session.loading
            ) { session.reload() }
            HStack(spacing: 7) {
                Image(systemName: "globe").foregroundStyle(.secondary)
                TextField("输入 HTTPS 网页地址，在网站内登录", text: $session.urlText).textFieldStyle(.plain).onSubmit {
                    visit()
                }
                .focused($editing)
                if !session.urlText.isEmpty {
                    Button {
                        session.urlText = ""
                        editing = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(FeedbackButton()).help("清空地址")
                }
            }.padding(.horizontal, 10).frame(height: 33).background(
                Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
            Button("打开网页") { visit() }.buttonStyle(Primary()).disabled(
                session.clearing || session.urlText.isEmpty
            )
            .opacity(session.urlText.isEmpty ? 0.5 : 1)
            Divider().frame(height: 22).padding(.horizontal, 6)
            if session.work == nil {
                Button {
                    staticLinks = true
                } label: {
                    Label("静态链接", systemImage: "list.bullet")
                }.buttonStyle(FeedbackButton()).padding(.horizontal, 5)
            }
            if session.work?.choose != true {
                Tool(icon: "sidebar.right", label: session.panelOpen ? "收起媒体列表" : "显示媒体列表") {
                    session.panelOpen.toggle()
                }
            }
            Menu {
                Button("放大网页") {
                    zoom = min(1.5, zoom + 0.1)
                    session.web.pageZoom = zoom
                }
                Button("缩小网页") {
                    zoom = max(0.5, zoom - 0.1)
                    session.web.pageZoom = zoom
                }
                Button("实际大小") {
                    zoom = 1
                    session.web.pageZoom = zoom
                }
                if session.work == nil {
                    Divider()
                    Button("清除网站登录和缓存…") { cleaning = true }
                }
            } label: {
                Glyph(name: "ellipsis.circle", size: 16)
            }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().padding(.trailing, 5)
        }.padding(.horizontal, 12).frame(height: 58)
    }
    private func add(_ item: RenderedItem) {
        if let work = session.work {
            work.pick(item, session: session)
            return
        }
        WebFileTransfer.sessionView = session.web
        confirmation = session.request(for: item)
    }
    private func workResult(_ item: RenderedItem) -> some View {
        let playlist = item.kind == "hls"
        let name = item.url.lastPathComponent
        return Button {
            add(item)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "play.rectangle").foregroundStyle(Color.ocean)
                    Text(item.label).fontWeight(.semibold).lineLimit(2)
                    Spacer(minLength: 0)
                }
                if !name.isEmpty && !item.url.pathExtension.isEmpty {
                    Text(safeName(name)).lineLimit(1).truncationMode(.middle)
                }
                HStack(spacing: 6) {
                    if let resolution = item.resolution {
                        Text(resolution).monospacedDigit().fixedSize()
                    }
                    Text(item.url.host ?? "").lineLimit(1).truncationMode(.middle)
                }.font(.caption).foregroundStyle(.secondary)
                Label(playlist ? "下载并合并 MP4" : "下载", systemImage: "arrow.down.to.line")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 33)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 9))
            }.padding(13).background(Color.canvas, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(FeedbackButton())
    }
    private func result(_ item: RenderedItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(
                    systemName: item.kind == "audio"
                        ? "waveform" : item.kind == "file" ? "doc" : "play.rectangle"
                )
                .foregroundStyle(Color.ocean)
                Text(item.label).fontWeight(.semibold).lineLimit(2)
                Spacer()
            }
            Text(item.url.host ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .truncationMode(.middle)
            Text(
                item.kind == "hls"
                    ? "M3U8 → MP4"
                    : item.url.pathExtension.isEmpty
                        ? "网站资源" : String(item.url.pathExtension.prefix(12)).uppercased()
            ).font(
                .caption
            ).foregroundStyle(.secondary).lineLimit(1)
            if item.kind == "dash" {
                Text("不支持在此下载 DASH 清单。").font(.caption).foregroundStyle(.secondary)
            } else {
                Button(item.kind == "hls" ? "下载并合并 MP4…" : "添加下载…") { add(item) }
                    .buttonStyle(FeedbackButton(link: true)).foregroundStyle(Color.ocean)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(13).background(
            Color.canvas, in: RoundedRectangle(cornerRadius: 10))
    }
    private var drawer: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(session.work == nil ? "网页媒体" : "选择视频").font(.system(size: 16, weight: .semibold))
                Spacer()
                if session.reading {
                    ProgressView().controlSize(.small)
                } else {
                    Text(String(session.items.count)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if session.work != nil {
                if !session.pageTitle.isEmpty {
                    Text(safeName(String(session.pageTitle.prefix(80)))).lineLimit(2).help(session.pageTitle)
                }
                Button {
                    session.detect()
                } label: {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }.buttonStyle(FeedbackButton(link: true)).disabled(session.currentURL == nil || session.reading)
            } else {
                Button {
                    session.detect()
                } label: {
                    Label("检测媒体", systemImage: "waveform.viewfinder").frame(maxWidth: .infinity)
                }
                .buttonStyle(Primary()).disabled(session.currentURL == nil || session.reading).opacity(
                    session.currentURL == nil ? 0.5 : 1)
            }
            if session.items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        session.work == nil && session.signInState == "member" && !session.scanningNote.contains("受保护")
                            && !session.scanningNote.contains("临时媒体")
                            ? "已登录。请开始播放视频，若列表仍为空，点「检测媒体」。" : session.scanningNote
                    ).font(.callout).foregroundStyle(.secondary).lineSpacing(4)
                        .fixedSize(
                            horizontal: false, vertical: true)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 9) {
                        ForEach(session.items) { item in
                            if session.work != nil { workResult(item) } else { result(item) }
                        }
                    }
                }
            }
            Divider()
            if session.signInState == "member" {
                Label("新片场已登录", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ocean)
                Text("播放或切换画质后会自动检测。请只保存获授权的内容。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Label("独立网站登录", systemImage: "person.crop.circle").font(.system(size: 12, weight: .medium))
                Text("本应用单独保存登录状态，与 Chrome 分开。请只保存获授权的内容。").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(
                        horizontal: false, vertical: true)
            }
        }.padding(16).frame(width: session.work == nil ? 251 : 290).background(Color.side)
    }
    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let work = session.work {
                HStack(spacing: 10) {
                    Image(systemName: "play.rectangle").foregroundStyle(Color.ocean)
                    Text(work.choose
                        ? "请在左侧播放作品，在右侧点击想要的视频即可下载。切换画质后列表会更新。"
                        : "正在采集本次下载的作品。请按需登录并播放，识别到主视频后将自动下载，也可在右侧选择。")
                        .font(.callout).lineLimit(2)
                    Spacer()
                    if let url = session.currentURL, !work.matches(url) {
                        Button("返回作品页") { session.go(work.page.absoluteString) }
                    }
                    Button("取消采集") { work.cancel() }
                }.padding(.horizontal, 16).padding(.vertical, 8).background(Color.ocean.opacity(0.08))
            }
            if session.signInState == "dialog" {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle").foregroundStyle(Color.ocean)
                    Text(session.refreshSoon ? "登录框仍在等待响应，几秒后将刷新一次作品页。" : "在新片场窗口完成登录。若扫码确认后一直转圈，可刷新作品页。")
                        .font(.callout).lineLimit(2)
                    Spacer()
                    if session.refreshSoon {
                        Button("继续等待") { session.keepWaiting() }.buttonStyle(FeedbackButton())
                    }
                    Button("刷新作品页") { session.refreshWork() }.buttonStyle(FeedbackButton(link: true))
                }.padding(.horizontal, 16).padding(.vertical, 9).background(Color.ocean.opacity(0.08))
            }
            if !session.notice.isEmpty {
                HStack {
                    Image(systemName: "info.circle")
                    Text(session.notice).lineLimit(2)
                    Spacer()
                    Tool(icon: "xmark", label: "关闭提示") { session.notice = "" }
                }.foregroundStyle(.secondary).padding(.horizontal, 15).padding(.vertical, 2).background(
                    Color.orange.opacity(0.1))
            }
            HStack(spacing: 0) {
                ZStack {
                    EmbeddedSite(web: session.web)
                    if session.currentURL == nil && !session.loading {
                        VStack(spacing: 11) {
                            Image(systemName: "globe").font(.system(size: 50, weight: .light)).foregroundStyle(.secondary)
                            Text("登录网站后采集视频").font(.system(size: 20, weight: .semibold))
                            Text("在地址栏粘贴作品链接，打开网页后使用网站自己的登录入口。")
                                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                            Button {
                                if let s = NSPasteboard.general.string(forType: .string), let u = validWeb(s) {
                                    session.urlText = u.absoluteString
                                    visit()
                                } else {
                                    session.notice = "剪贴板里没有完整的网页地址。"
                                    editing = true
                                }
                            } label: {
                                Label("粘贴并打开", systemImage: "doc.on.clipboard")
                            }.buttonStyle(Primary()).padding(.top, 7)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.canvas)
                    }
                }
                if session.panelOpen {
                    Divider()
                    drawer
                }
            }
            Divider()
            HStack(spacing: 8) {
                if session.loading { ProgressView().controlSize(.small) }
                if !session.origin.isEmpty {
                    Image(systemName: session.currentURL?.scheme == "https" ? "lock" : "globe")
                    Text(session.origin).fontWeight(.medium).lineLimit(1)
                } else {
                    Text("登录采集")
                }
                Spacer()
                Text(session.signInState == "member" ? "已登录 · 播放时自动检测媒体" : "在网页内登录或验证，播放时自动检测媒体").lineLimit(
                    1
                ).foregroundStyle(.secondary)
                Text("\(Int((zoom*100).rounded()))%").monospacedDigit().padding(.leading, 7)
            }.frame(height: 32).font(.caption).padding(.horizontal, 15)
        }.background(Color.canvas).tint(Color.ocean)
            .onAppear {
                session.web.pageZoom = zoom
                if session.currentURL == nil { editing = true }
            }
            .onChange(of: session.urlText) { _, _ in
                if session.currentURL == nil && !session.loading { editing = true }
            }
            .sheet(isPresented: $staticLinks) {
                ScanView(
                    start: session.urlText,
                    openSite: { address in
                        staticLinks = false
                        session.urlText = address
                        visit()
                    }
                ).environmentObject(store).tint(Color.ocean)
            }
            .sheet(item: $confirmation) { r in
                AddView(request: r).environmentObject(store).tint(Color.ocean)
            }
            .alert("清除所有采集网页的登录和缓存？", isPresented: $cleaning) {
                Button("取消", role: .cancel) {}
                Button("清除", role: .destructive) { session.clearSession() }
            } message: {
                Text("会退出ABC下载中所有网站的登录，保留下载记录和其他浏览器的数据。")
            }
    }
}

/// Both manual capture and extension requests use the existing native window.
/// A superseded player's delayed completion must never dismiss its replacement.
@MainActor final class BrowserPage {
    private weak var store: Store?
    private var session: CaptureSession?
    private var token: UUID?
    func show(address: String, store: Store, work: WorkPlayer? = nil) {
        if let s = session, token != nil, work == nil, s.work == nil {
            if !address.isEmpty, validWeb(address) != s.currentURL { s.go(address) }
            return
        }
        store.closeBrowser?()
        let s = CaptureSession()
        s.work = work
        s.urlText = address.isEmpty
            ? (validWeb(NSPasteboard.general.string(forType: .string) ?? "")?.absoluteString ?? "")
            : address
        self.store = store
        session = s
        let id = UUID()
        token = id
        store.closeBrowser = { [weak self] in
            guard let self, self.token == id else { return }
            self.close()
        }
        store.browserPane = AnyView(BrowserContent(session: s).id(id))
        if !address.isEmpty { s.go(address) }
    }
    fileprivate func refreshPlayer() { session?.playerChanged() }
    fileprivate func close() {
        guard token != nil, let s = session else { return }
        token = nil
        session = nil
        store?.closeBrowser = nil
        store?.browserPane = nil
        s.stop()
        s.work?.cancel()
    }
}
private struct BrowserContent: View {
    @EnvironmentObject var store: Store
    let session: CaptureSession
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { store.closeBrowser?() } label: {
                    Label("返回下载",systemImage:"chevron.left")
                }.buttonStyle(FeedbackButton(link:true)).keyboardShortcut("[",modifiers:.command)
                Divider().frame(height:15).padding(.horizontal,6)
                Text(session.work == nil ? "网页采集" : "选择视频").font(.headline)
                Spacer()
                let running = store.library.filter { $0.phase == .running }.count
                if running > 0 { Text("\(running) 项下载中").foregroundStyle(.secondary).font(.caption) }
            }.padding(.leading,92).padding(.trailing,20).frame(height:46).background(.bar)
            Divider()
            CaptureScreen(session:session)
        }.background(Color.canvas).ignoresSafeArea()
    }
}

/// A visible, bounded resolver for a single explicitly requested work. It
/// never takes over the user's normal capture window or imports browser data.
@MainActor final class WorkPlayer {
    private let controller = BrowserPage()
    fileprivate let page: URL
    fileprivate let choose: Bool
    private var completion: ((Result<Request, Error>) -> Void)?
    private var timer: Timer?
    private var candidate: (URL, Date)?
    private var deadline = Date().addingTimeInterval(180)

    private init(page: URL, choose: Bool, completion: @escaping (Result<Request, Error>) -> Void) {
        self.page = page
        self.choose = choose
        self.completion = completion
    }

    static func resolve(_ url: URL, store: Store, choose: Bool = false,
                        completion: @escaping (Result<Request, Error>) -> Void) -> () -> Void {
        guard SiteSignIn.isWork(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            DispatchQueue.main.async { completion(.failure(AppError("新片场作品链接无效。"))) }
            return {}
        }
        parts.query = nil
        parts.fragment = nil
        parts.path = "/" + url.lastPathComponent
        let work = WorkPlayer(page: parts.url ?? url, choose: choose, completion: completion)
        work.controller.show(address: url.absoluteString, store: store, work: work)
        // PlayerEvents handles normal playback. This timer also catches delayed
        // script-created players that do not emit a load event until a click.
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak work] timer in
            MainActor.assumeIsolated {
                guard let work else { timer.invalidate(); return }
                if Date() >= work.deadline {
                    work.fail(work.choose ? "等待选择视频超时，请重新打开作品页并选择视频。" : "等待作品播放超时，请重试并在采集窗口内登录或播放。")
                } else {
                    work.controller.refreshPlayer()
                }
            }
        }
        work.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        return { work.cancel() }
    }

    fileprivate func matches(_ url: URL) -> Bool {
        SiteSignIn.isWork(url) && url.lastPathComponent == page.lastPathComponent
    }
    fileprivate func detect(_ raw: Any, page: URL, session: CaptureSession) {
        guard matches(page), session.web.url == page, session.currentURL == page, session.signInState != "dialog" else {
            candidate = nil
            session.items = []
            session.scanningNote = "请在原作品页登录并播放。"
            return
        }
        if (raw as? [String: Any])?["protectedMedia"] as? Bool == true {
            fail("此播放器使用受保护媒体，无法采集。")
            return
        }
        let result = RenderedMedia.workMedia(raw, page: page)
        if session.items != result.items { session.items = result.items }
        // A visible choice is waiting on the user, not a stalled page. Keep
        // polling for quality changes without expiring an open results list.
        if choose && !result.items.isEmpty { deadline = Date().addingTimeInterval(180) }
        guard !choose, let primary = result.primary else {
            candidate = nil
            session.scanningNote = choose ? "请播放作品。视频和播放列表会自动出现在这里。" : "请播放主视频，若出现多个来源，请在这里选择。"
            return
        }
        // A second snapshot avoids acting on a transient source during player setup.
        if let previous = candidate, previous.0 == primary.url {
            if Date().timeIntervalSince(previous.1) >= 0.45 { pick(primary, session: session) }
        } else {
            candidate = (primary.url, Date())
        }
    }
    fileprivate func pick(_ item: RenderedItem, session: CaptureSession) {
        guard let url = session.web.url, url == session.currentURL, matches(url),
            session.signInState != "dialog", session.items.contains(item)
        else { return }
        var request = session.request(for: item)
        request.source = page
        finish(.success(request))
    }
    fileprivate func fail(_ message: String) { finish(.failure(AppError(message))) }
    fileprivate func cancel() { finish(.failure(URLError(.cancelled))) }
    private func finish(_ result: Result<Request, Error>) {
        guard let done = completion else { return }
        completion = nil
        timer?.invalidate()
        timer = nil
        DispatchQueue.main.async { [controller] in
            controller.close()
            done(result)
        }
    }
}
