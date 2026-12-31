import AppKit
import WebKit

@main struct SignInTest {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let portal = CaptureSession(profile: .nonPersistent())
        let base = CommandLine.arguments[1]
        let work = base + "/work?item=721&from=album%2Fday&mode="
        func wait(_ step: String, _ ready: () -> Bool) async {
            for _ in 0..<120 {
                if ready() { print("PASS", step); return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            print("FAIL", step, portal.pageTitle, portal.notice)
            exit(1)
        }
        func check(_ value: Bool, _ label: String) {
            if !value { print("FAIL",label); exit(1) }
            print("PASS", label)
        }
        for mode in ["stuck", "normal"] {
            let original = work + mode
            portal.go(original)
            await wait("isolated sign-in iframe ready: " + mode) {
                !portal.loading && !portal.web.isLoading && portal.pageTitle == "待确认"
            }
            let scripts = "document.querySelector('iframe').contentWindow.postMessage('confirm', location.origin)"
            do { _ = try await portal.web.evaluateJavaScript(scripts) }
            catch { print("FAIL fixture confirmation",error); exit(1) }
            if mode == "stuck" {
                await wait("site confirmed inside iframe but overlay remains") { portal.pageTitle == "正在登录" }
                let dialog = try? await portal.web.evaluateJavaScript("document.querySelector('[role=dialog]')?.innerText")
                check((dialog as? String)?.contains("正在登录") == true, "pending dialog rendered")
                portal.reload()
                await wait("same page reload sees the session") { portal.pageTitle == "作品已登录" && !portal.loading }
            } else {
                await wait("normal postMessage callback closes overlay") { portal.pageTitle == "正常回调已登录" }
            }
            check(portal.currentURL?.absoluteString == original && portal.web.url?.absoluteString == original,
                  "retained full work URL with encoded query")
            let closed = try? await portal.web.evaluateJavaScript("!document.querySelector('[role=dialog], iframe')")
            check(closed as? Bool == true, "login dialog and iframe removed")
            portal.clearSession()
            await wait("ephemeral profile cleared") { !portal.clearing && portal.currentURL == nil }
        }
        portal.stop()
        check(portal.web.navigationDelegate == nil && portal.web.uiDelegate == nil && WebFileTransfer.sessionView == nil,
              "test WebKit delegates released")
    }
}
