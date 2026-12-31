import AppKit
// Headless receiving app for the system's native URL delivery. Its library and
// destination are next to the temporary test bundle, never the user's library.
final class TestReceiver: NSObject, NSApplicationDelegate {
    let root = Bundle.main.bundleURL.deletingLastPathComponent()
    let expected = Bundle.main.object(forInfoDictionaryKey: "FixtureRequests") as! Int
    lazy var store = Store(root: root.appendingPathComponent("Library"))
    var pending = [URL]()
    var ready = false
    var activations = 0
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { if ready { store.receive(url) } else { pending.append(url) } }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        var p = Preferences()
        p.folder = root.appendingPathComponent("Downloads").path
        p.ffmpeg = root.appendingPathComponent("ffmpeg").path
        store.focusWindow = { [weak self] in self?.activations += 1 }
        store.apply(p)
        store.start()
        ready = true
        for url in pending { store.receive(url) }
        pending = []
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [self] _ in
            if store.panel != nil || store.jobs.contains(where: { $0.phase == .failed }) {
                finish("unexpected confirmation or failure " + store.jobs.map(\.message).joined())
            }
            if store.jobs.count == expected && store.jobs.allSatisfy({ $0.phase == .done }) {
                finish(activations == expected ? "ok" : "activation count mismatch")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [self] in finish("timeout") }
    }
    func finish(_ value: String) {
        store.stop()
        try! value.write(to: root.appendingPathComponent("outcome"), atomically: true, encoding: .utf8)
        exit(value == "ok" ? 0 : 1)
    }
}
let app = NSApplication.shared
let receiver = TestReceiver()
app.setActivationPolicy(.prohibited)
app.delegate = receiver
app.run()
