import AppKit
import WebKit

@main struct RecoveryTest {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let portal = CaptureSession(profile: .nonPersistent())
        portal.web.frame = NSRect(x: 0, y: 0, width: 900, height: 650)
        let base = CommandLine.arguments[1] + "/a1234?"
        func wait(_ label: String, _ valid: () -> Bool) async {
            for _ in 0..<125 {
                if valid() {
                    print("PASS " + label)
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            print("FAIL", label, portal.signInState, portal.notice, portal.refreshSoon)
            exit(1)
        }
        for mode in ["auto", "cancel", "idle", "normal", "once", "edit"] {
            portal.go(base + mode)
            await wait("loaded " + mode) {
                portal.currentURL?.query == mode && !portal.web.isLoading && portal.signInState == "dialog"
            }
            if mode == "edit" { portal.urlText = "https://example.org/" }
            if ["auto", "cancel", "once"].contains(mode) {
                await wait("warn before recovery " + mode) { portal.refreshSoon }
            }
            if mode == "cancel" { portal.keepWaiting() }
            if ["auto", "normal"].contains(mode) {
                await wait("website reports member " + mode) { portal.signInState == "member" && !portal.refreshSoon }
            } else {
                try? await Task.sleep(nanoseconds: mode == "once" ? 4_500_000_000 : 2_300_000_000)
                guard portal.signInState == "dialog", !portal.refreshSoon else {
                    print("FAIL", mode)
                    exit(2)
                }
            }
            if mode == "auto" {
                await wait("delayed player detected after login without a manual scan") {
                    portal.items.contains { $0.kind == "video" && $0.url.lastPathComponent == "late.mp4" }
                }
            }
            guard portal.currentURL?.absoluteString == base + mode else { exit(3) }
        }
        portal.stop()
    }
}
