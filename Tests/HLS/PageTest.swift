import Foundation

@main struct PageTest {
    static func perform(_ path: String) async throws -> URL {
        let tool = CommandLine.arguments[1]
        let folder = URL(fileURLWithPath:CommandLine.arguments[2]).appendingPathComponent(path)
        let base = URL(string:"https://video.example/")!
        return try await withCheckedThrowingContinuation { completion in
            var job: PageTransfer?
            var gotProgress = false
            job = PageTransfer(binary:tool,ffmpeg:nil,url:base.appendingPathComponent(path),staging:folder,
                               variantID:"1080",connections:7,
                               headers:["Cookie":"secret","Authorization":"secret","User-Agent":"Mac"],
                               limit:{1234567},progress:{ bytes,total,name,parts in
                if bytes==5 && total==10 && parts.first == 0.5 {
                    gotProgress=true
                    if path == "wait" { job?.cancel() }
                }
            }, completion:{ result in
                if case .success = result { precondition(gotProgress) }
                job=nil
                completion.resume(with:result)
            })
            job?.start()
        }
    }

    static func main() async throws {
        for path in ["absolute","relative"] {
            let file = try await perform(path)
            let bytes = try Data(contentsOf:file)
            precondition(bytes == Data("1234567890".utf8) && file.lastPathComponent.contains("城市") && file.deletingLastPathComponent().lastPathComponent == path)
            print("PASS yt-dlp file",path)
        }
        for path in ["error","outside","link","unsafe","wait"] {
            do { _ = try await perform(path); fatalError("unexpected success") }
            catch {
                if path=="wait" { precondition((error as? URLError)?.code == .cancelled) }
                print("PASS yt-dlp rejection",path,error.localizedDescription)
            }
        }
    }
}
