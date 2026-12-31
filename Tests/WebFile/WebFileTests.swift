import AppKit
import WebKit

@main struct TestMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let trial = BrowserTrial()
        Task { @MainActor in await trial.run() }
        app.run()
    }
}

@MainActor final class BrowserTrial: NSObject, WKNavigationDelegate {
    let root = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
    let origin = URL(string:CommandLine.arguments[1])!
    let mediaOrigin = URL(string:CommandLine.arguments[3])!
    var workPage: URL { URL(string: "session?item=721&from=mock%2Fprivate#fixture-fragment",relativeTo:origin)!.absoluteURL }
    let store = WKWebsiteDataStore.nonPersistent()
    var login: CheckedContinuation<Void,Error>?
    var browser: WKWebView?
    var calls = [String:Int]()
    var rejected = 0

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        login?.resume()
        login = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        login?.resume(throwing:error)
        login = nil
    }

    func signIn() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        browser = view
        try await withCheckedThrowingContinuation { continuation in
            self.login = continuation
            view.load(URLRequest(url: workPage))
        }
    }

    func test(_ path: String, _ label:String, allowed:Bool = false, pause:Bool=false,
              media:Bool=false, status:Int?=nil) async {
        let folder = root.appendingPathComponent(label)
        let base = media ? mediaOrigin : origin
        let target = path.hasPrefix("file:") ? URL(string:path)! : base.appendingPathComponent(path)
        let outcome: Result<URL,Error> = await withCheckedContinuation { continuation in
            var live: WebFileTransfer?
            live = WebFileTransfer(url:target, staging:folder, referer:workPage,
                progress:{n,t,_,_ in
                    if pause && n > 0 && n < t { live?.cancel();live?.cancel() }
                },completion:{ reply in
                    self.calls[label,default:0]+=1
                    live = nil
                    if self.calls[label]==1 {continuation.resume(returning:reply)}
                })
            live?.websiteDataStore = self.store
            live?.start()
            live?.start()
        }
        var ok=false
        var detail=""
        switch outcome {
        case .success(let file):
            let data = try? Data(contentsOf:file)
            ok = allowed && file.pathExtension=="mp4" && data == Data(repeating:45,count:65536)
            detail=file.lastPathComponent
        case .failure(let error):
            ok = !allowed && (!pause || (error as? URLError)?.code == .cancelled)
            detail=error.localizedDescription
            if let status { ok = ok && detail.contains("HTTP \(status)") }
        }
        print(ok ? "PASS" : "FAIL",label,detail)
        if !ok { rejected+=1 }
    }

    func run() async {
        await test("protected","before-login")
        do {try await signIn()} catch { print("Login fixture unavailable",error); exit(1) }
        WebFileTransfer.sessionView = browser
        await test("protected","after-login",allowed:true)
        await test("ordinary","default-cookie",allowed:true)
        await test("redirect","safe-redirect",allowed:true)
        await test("public","public",allowed:true)
        await test("asset.mp4","media-open",allowed:true,media:true)
        for code in [401, 403, 410] {
            await test("status-\(code)", "http\(code)", status:code)
        }
        await test("html","reject-html")
        await test("js","reject-js")
        await test("fake","reject-hidden-login")
        await test("live","reject-playlist")
        let unchanged = browser?.url == workPage && browser?.navigationDelegate === self
        print(unchanged ? "PASS" : "FAIL", "the browser URL and delegate did not change")
        if !unchanged { rejected+=1 }
        WebFileTransfer.sessionView = nil
        browser = nil
        await test("asset.mp4","media-closed",allowed:true,media:true)
        await test("ordinary","reopened-session",allowed:true)
        await test("protected","reopened-strict",allowed:true)
        await test("html","reopened-html")
        await test("file:///tmp/never-load","reject-file")
        await test("slow","cancel",pause:true)
        try? await Task.sleep(nanoseconds:400_000_000)
        let once=calls.values.allSatisfy { $0==1 }
        print(once ? "PASS" : "FAIL","completion delivered once per operation")
        exit(once && rejected==0 ? 0:1)
    }
}
