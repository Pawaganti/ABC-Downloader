import AppKit
import WebKit

@main struct WebHLSTest {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let trial = WebHLSTrial()
        Task { @MainActor in
            do {
                try await trial.run()
                exit(0)
            } catch {
                print("FAIL", error.localizedDescription)
                exit(1)
            }
        }
        app.run()
    }
}

@MainActor final class WebHLSTrial: NSObject, WKNavigationDelegate {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    let profile = WKWebsiteDataStore.nonPersistent()
    let source = URL(string: CommandLine.arguments[1])!
    let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    var loaded: CheckedContinuation<Void, Error>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loaded?.resume(throwing: error)
        loaded = nil
    }

    func run() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = profile
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        defer {
            WebFileTransfer.sessionView = nil
            view.navigationDelegate = nil
            view.stopLoading()
        }
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            view.load(URLRequest(url: source))
        }
        WebFileTransfer.sessionView = view
        guard view.url == source,
              let href = try await view.evaluateJavaScript("document.getElementById('stream').href") as? String,
              let master = URL(string: href), master.host == "127.0.0.1", master.port != source.port
        else { throw Failure("The local signed-in page did not expose the test playlist") }
        print("PASS isolated WebKit session and cross-origin media link")

        StreamTransfer.ffmpegPath = CommandLine.arguments[3]
        let session = WebStream.fetcher(source: source, profile: profile)
        let options = try await StreamTransfer.variants(url: master, headers: [:], webFetch: session)
        guard options.map(\.height) == [180, 90] else { throw Failure("Unexpected quality options: \(options.map(\.title))") }
        print("PASS session-only variants", options.map(\.title))

        let product: URL = try await withCheckedThrowingContinuation { continuation in
            let engine = StreamTransfer(url: master, staging: output, variantID: nil, connections: 3,
                                        headers: [:], limit: { 0 }, progress: { _,_,_,_ in },
                                        completion: { continuation.resume(with: $0) })
            engine.webFetch = session
            engine.start()
        }
        guard view.url == source, view.navigationDelegate === self, product.pathExtension == "mp4",
              product.deletingLastPathComponent().standardizedFileURL.path == output.standardizedFileURL.path
        else { throw Failure("Expected an MP4 and unchanged sign-in page") }
        print("PASS automatic quality and MP4 remux preserved source page")
    }
}
