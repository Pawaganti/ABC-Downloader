import Foundation
import AppKit
import WebKit

@main struct CaptureTest {
    @MainActor static func main() async {
        let application=NSApplication.shared
        application.setActivationPolicy(.accessory)
        let portal=CaptureSession(profile:.nonPersistent())
        let container=NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:650),styleMask:.borderless,backing:.buffered,defer:false)
        container.contentView=portal.web
        let fixture="""
        <!doctype html><html><meta http-equiv="Content-Security-Policy" content="default-src 'none';">
        <title>Fixture</title>
        <body><video controls width="640" height="360" preload="none" src="https://media.example.com/small.mp4"></video>
        <a href="https://media.example.com/stream.m3u8">Live stream</a>
        <a href="https://media.example.com/captcha/index.js">Captcha</a></body></html>
        """
        portal.web.loadHTMLString(fixture,baseURL:URL(string:"https://site.example.com/sample")!)
        for _ in 0..<100 {
            if !portal.web.isLoading && portal.currentURL != nil {break}
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        guard portal.currentURL?.host=="site.example.com" else {print("load failed",portal.origin,portal.notice);exit(1)}
        portal.detect()
        for _ in 0..<40 {
            if !portal.reading {break}
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        print("Detected",portal.items.map{$0.kind})
        guard Set(portal.items.map{$0.kind}) == ["video","hls"] else {print(portal.scanningNote);exit(2)}
        guard WebFileTransfer.sessionView===portal.web else {exit(3)}
        portal.stop()
        guard WebFileTransfer.sessionView==nil else{exit(4)}
        print("PASS WKWebView isolated media and signed-in webview selection")
    }
}
