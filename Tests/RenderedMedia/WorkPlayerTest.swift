import AppKit
import WebKit
import SwiftUI

@main struct WorkPlayerTest {
    @MainActor static weak var session: CaptureSession?
    @MainActor static var select: ((RenderedItem) -> Void)?

    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let origin = CommandLine.arguments[1]
        let store = Store(root: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("Library"))
        // Mount the exact native host; a detached WKWebView has a zero-sized player.
        let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1100,height:719),
                              styleMask:[.titled, .closable], backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: MainWindow().environmentObject(store))
        content.sizingOptions = []
        window.contentView = content
        window.contentView?.layoutSubtreeIfNeeded()
        let browser = BrowserPage()
        browser.show(address:"",store:store)
        try await Task.sleep(nanoseconds:180_000_000)
        window.contentView?.layoutSubtreeIfNeeded()
        precondition(store.browserPane != nil && session?.web.window === window)
        store.openParser()
        precondition(store.browserPane == nil)
        print("PASS web capture and link input use a single native window")
        for key in ["direct", "delayed", "ambiguous", "navigated", "choose", "chooseSecond", "chooseHLS"] {
            let work = URL(string: origin + "/a1234?" + key)!
            var received = [Result<Request, Error>]()
            let choose = key.hasPrefix("choose")
            let cancel = WorkPlayer.resolve(work, store: store, choose: choose) { received.append($0) }
            window.contentView?.layoutSubtreeIfNeeded()
            precondition(store.browserPane != nil)
            let automatic = key == "direct" || key == "delayed"
            let hls = key == "chooseHLS"
            let name = key == "chooseSecond" ? "other.mp4" : hls ? "list.m3u8" : "movie.mp4"
            for _ in 0..<(automatic ? 110 : 48) {
                if !received.isEmpty { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            if choose {
                guard received.isEmpty, let session, let select,
                    session.items.count == (key == "choose" ? 1 : 2),
                    let item = session.items.first(where: { $0.url.lastPathComponent == name })
                else { print("FAIL manual list", key, received.count, session?.items.count ?? -1); exit(5) }
                select(item)
                try await Task.sleep(nanoseconds: 125_000_000)
            }
            cancel()
            cancel()
            try await Task.sleep(nanoseconds: 125_000_000)
            guard received.count == 1, let result = received.first else { print("FAIL completion count",key); exit(1) }
            switch result {
            case .success(let request):
                guard automatic || choose,
                      request.source?.absoluteString == origin + "/a1234",
                      request.text == origin + "/" + name + "?sig=a%2Bb%3Dc",
                      request.websiteSession, request.hls == hls, request.mediaName(for: URL(string: request.text)!, type: hls ? .hls : .direct)?.filename == "作品测试.mp4"
                else { print("FAIL", key, request.text, request.title); exit(2) }
            case .failure(let error):
                guard !automatic && !choose && (error as? URLError)?.code == .cancelled
                else { print("FAIL", key, error.localizedDescription); exit(3) }
            }
            precondition(store.browserPane == nil && store.closeBrowser == nil)
            guard store.jobs.isEmpty else { print("FAIL extra queue entry"); exit(4) }
            print("PASS work player", key)
        }
    }
}
