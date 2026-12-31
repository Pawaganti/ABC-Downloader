import Foundation
import WebKit

/// Messages in this isolated world contain only fixed state names. Never retain
/// frame URLs, form values, request headers, network responses or cookie data.
@MainActor final class CaptureSignals: NSObject, WKScriptMessageHandler {
    weak var session: CaptureSession?
    static let name = "tideSignInState"
    static let player = "tidePlayerChanged"

    func install(in controller: WKUserContentController) {
        controller.add(self, contentWorld: .defaultClient, name: Self.name)
        controller.add(self, contentWorld: .defaultClient, name: Self.player)
        controller.addUserScript(
            WKUserScript(
                source: PlayerEvents.script, injectionTime: .atDocumentStart,
                forMainFrameOnly: true, in: .defaultClient))
        controller.addUserScript(
            WKUserScript(
                source: SiteSignIn.script, injectionTime: .atDocumentEnd,
                forMainFrameOnly: false, in: .defaultClient))
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard let session, let view = message.webView, view === session.web, !session.clearing,
            let page = view.url, CaptureSession.allowed(page), let value = message.body as? String,
            value.utf8.count <= 24
        else { return }
        let frame = message.frameInfo
        if message.name == Self.player {
            if frame.isMainFrame && value == "media" { session.playerChanged() }
            return
        }
        guard message.name == Self.name, SiteSignIn.isWork(page) else { return }
        let origin = frame.securityOrigin
        guard origin.protocol == "https", [0, 443].contains(origin.port) else { return }
        if frame.isMainFrame {
            guard origin.host == SiteSignIn.site,
                ["member", "guest", "dialog", "unknown"].contains(value)
            else { return }
            session.pageStateChanged(value)
        } else {
            guard origin.host == SiteSignIn.passport,
                let url = frame.request.url, SiteSignIn.isLogin(url),
                ["pending", "stalled", "recover", "end"].contains(value)
            else { return }
            session.loginFrameChanged(value, frame: frame)
        }
    }
}

enum SiteSignIn {
    static let site = "www.xinpianchang.com"
    static let passport = "passport.xinpianchang.com"
    private static func secure(_ u: URL, _ host: String) -> Bool {
        u.scheme == "https" && u.host == host && (u.port == nil || u.port == 443)
            && u.user == nil && u.password == nil
    }
    static func isWork(_ url: URL) -> Bool {
        secure(url, site) && url.path.range(of: #"^/a[0-9]+/?$"#, options: .regularExpression) != nil
    }
    static func isLogin(_ url: URL) -> Bool {
        secure(url, passport) && ["/iframe/xpcLogin", "/iframe/xpcLogin/"].contains(url.path)
    }

    // Run only on the site's work page or its own login frame. The parent
    // never inspects a cross-origin document. Each frame reports its own UI.
    static let script = #"""
        (() => {
          const main = window === window.top;
          const work = () => location.origin === "https://www.xinpianchang.com" && /^\/a[0-9]+\/?$/.test(location.pathname);
          const login = u => u.origin === "https://passport.xinpianchang.com" && /^\/iframe\/xpcLogin\/?$/.test(u.pathname);
          if (main ? !work() : !login(location)) return;
          if (globalThis.__tideSignIn) return;
          const send = s => window.webkit.messageHandlers.tideSignInState.postMessage(s);
          const visible = el => el && el.getClientRects().length && !el.closest('[hidden],[aria-hidden=true]') &&
              (!el.checkVisibility || el.checkVisibility({checkOpacity:true, checkVisibilityCSS:true}));
          let last = "";
          const emit = s => { if (s !== last) { last = s; send(s); } };
          if (main) {
            const modal = () => {
              if (!work()) return false;
              for (const frame of document.querySelectorAll("iframe[src]")) {
                try { if (login(new URL(frame.src)) && visible(frame)) return true; } catch {}
              }
              return false;
            };
            const inspect = () => {
              if (document.hidden || !work()) return;
              if (modal()) { emit("dialog"); return; }
              let guest = false;
              for (const b of document.querySelectorAll('button,[role="button"]')) {
                const title = b.textContent.trim();
                if (title === "退出登录") { emit("member"); return; }
                if (title === "登录" && visible(b)) guest = true;
              }
              emit(guest ? "guest" : "unknown");
            };
            globalThis.__tideSignIn = () => !document.hidden && modal() &&
                !document.activeElement?.matches('input, textarea, [contenteditable=true]');
            let timer = 0;
            const schedule = () => { if (!timer) timer = setTimeout(() => { timer = 0; inspect(); }, 450); };
            new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
            document.addEventListener("visibilitychange", schedule);
            document.addEventListener("load", event => {
              if (event.target instanceof HTMLIFrameElement) schedule();
            }, true);
            window.addEventListener("pageshow", schedule);
            inspect();
            return;
          }
          // Never infer a successful login from time alone. Only an unchanged,
          // visible "正在登录" after scanning is eligible for one page refresh.
          let start = 0, lastTick = 0, hold = false;
          const pending = () => {
            if (document.hidden || !login(location) || hold ||
                document.activeElement?.matches('input,textarea,[contenteditable=true]')) return false;
            const el = document.evaluate('//*[text()[normalize-space(.)="正在登录"]]', document,
                null, XPathResult.FIRST_ORDERED_NODE_TYPE, null).singleNodeValue;
            return !!visible(el);
          };
          globalThis.__tideSignIn = pending;
          function reset() {
            if (start) emit("end");
            start = lastTick = 0;
          }
          function check() {
            if (!pending()) { reset(); return; }
            const now = performance.now();
            if (!start || now - lastTick > 2800) { reset(); start = now; }
            lastTick = now;
            emit(now-start >= 18000 ? "recover" : now-start >= 12000 ? "stalled" : "pending");
          }
          // User activity in the dialog takes precedence over recovery.
          const interact = () => { if (start || pending()) { hold = true; reset(); } };
          document.addEventListener("input", () => { hold = true; reset(); }, true);
          document.addEventListener("pointerdown", interact, true);
          document.addEventListener("keydown", interact, true);
          document.addEventListener("visibilitychange", reset);
          window.addEventListener("pagehide", reset);
          setInterval(check, 850);
          check();
        })()
        """#
    static let verify = "globalThis.__tideSignIn?.() === true"
}
