import Foundation

// All fixture URLs are resolved in memory. No DNS, browser or server needed.
@main struct ScanFixture {
    static func main() async throws {
        let root = URL(string: "https://catalog.example.invalid/about/start.html")!
        let source = #"""
            <!doctype html><html><head>
            <base href="/assets/">
            <META property="og:image" content="../promo.jpg?a=1&amp;b=2">
            <meta name="twitter:player:stream" content="//cdn.example.invalid/watch.mp4">
            <meta property="og:video:width" content="1920">
            </head><body>
            <!-- <a href="ignore.pdf">Hidden</a> -->
            <img src=cover.png srcset='small.jpg 1x, big.jpg 2x'>
            <img data-src='lazy.jpg'>
            <a href="/docs/guide.pdf#chapter1">Guide</a>
            <a href="/docs/guide.pdf#chapter2">Guide</a>
            <video poster="vid.jpg"><source src="../stream.m3u8?x=1&amp;y=2"></video>
            <audio src="tune.mp3"></audio>
            <script>let media = "https:\/\/cdn.example.invalid\/live.m3u8?token=example\u0026t=2"</script>
            <a href="/second">Next</a>
            <a href="/skip" rel=nofollow>Skip</a>
            <a href="https://third.example.invalid/elsewhere">Other</a>
            <a href="ftp://files.example.invalid/test.pdf">FTP</a>
            <a href="javascript:void(0)">JS</a>
            <a href="file:///tmp/local.pdf">File</a>
            <a href="https://user:password@catalog.example.invalid/file.zip">Private</a>
            <a href="https://127.0.0.1/private.pdf">Private</a>
            <a href="https://[::1]/loop.pdf">Private</a>
            <a href="https://192.168.0.1/private.pdf">Private</a>
            <a href="#top">Top</a>
            <p>https://cdn.example.invalid/music/song.flac</p>
            </body></html>
            """#
        var pages = [String]()
        func page(_ request: URL) async throws -> (URL,String) {
            pages.append(request.absoluteString)
            switch request.path {
            case "/about/start.html": return (request, source)
            case "/second": return (request,"<a href='/third'>Third</a><a href='/manual.PDF?x=9'>Manual</a>")
            case "/third": return (request,"<a href='/fourth'>Fourth</a><a href='/deep.pdf'>Deep</a>")
            default: fatalError("Unexpected page \(request)")
            }
        }
        var done = 0
        var found = 0
        let all = try await PageScanner.collect(url: root, depth:0, extensions:"",progress:{done=$0;found=$1},load:page)
        print(all)
        precondition(done == 1 && found == all.count && pages.count == 1)
        let expected = [
            "https://catalog.example.invalid/promo.jpg?a=1&b=2",
            "https://cdn.example.invalid/watch.mp4",
            "https://catalog.example.invalid/assets/cover.png",
            "https://catalog.example.invalid/assets/small.jpg",
            "https://catalog.example.invalid/assets/big.jpg",
            "https://catalog.example.invalid/assets/lazy.jpg",
            "https://catalog.example.invalid/docs/guide.pdf",
            "https://catalog.example.invalid/assets/vid.jpg",
            "https://catalog.example.invalid/stream.m3u8?x=1&y=2",
            "https://catalog.example.invalid/assets/tune.mp3",
            "https://cdn.example.invalid/live.m3u8?token=example&t=2",
            "https://catalog.example.invalid/second",
            "https://catalog.example.invalid/skip",
            "https://third.example.invalid/elsewhere",
            "https://cdn.example.invalid/music/song.flac"
        ]
        if all.map(\.absoluteString) != expected { throw NSError(domain: "Unexpected discovery results",code:1) }
        let filtered = try await PageScanner.collect(url:root,depth:2,extensions:"*.pdf， MP3, .m3u8",progress:{done=$0;found=$1},load:page)
        precondition(done == 3 && found == 6 && filtered.count == 6)
        precondition(filtered.last?.lastPathComponent == "deep.pdf")
        let each = try await PageScanner.collect(url:root,depth:5,extensions:"",progress:{done=$0;found=$1}) { page in
            if page == root { return (page,(1...60).map { "<a href='/\($0)'>link</a>" }.joined()) }
            return (page,"<img src='\(page.path).jpg'>")
        }
        precondition(done == 40 && each.count == 99)
        let task = Task { try await PageScanner.collect(url:root,depth:2,extensions:"",progress:{_,_ in}) { current in
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return (current,source)
        }}
        task.cancel()
        do { _ = try await task.value; fatalError("Cancellation not respected") } catch is CancellationError {}
        do {
            _ = try await PageScanner.collect(url:root,depth:0,extensions:"",progress:{_,_ in}) { _ in
                (URL(string:"https://elsewhere.example.invalid/")!,source)
            }
            fatalError("Cross-origin document accepted")
        } catch {}
        print("Page scanning fixtures passed.")
    }
}
