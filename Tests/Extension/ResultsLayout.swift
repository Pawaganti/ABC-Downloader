// Standalone offline layout test with stubbed browser APIs and an ephemeral web view.
import AppKit
import WebKit
let base=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Extension/Chromium")
let app=NSApplication.shared
let content=WKUserContentController()
let stub="""
window.allErrors=[];
window.addEventListener('error',e=>allErrors.push([e.message,e.lineno,e.filename]));
window.addEventListener('unhandledrejection',e=>allErrors.push(String(e.reason)));
const launch='a'.repeat(36);
const page='https://www.xinpianchang.com/a10000001';
const testItems=[{name:'343b36af-a991-5972-8229-e36c7218da09.mp4',url:'https://cdn.example.test/343b36af-a991-5972-8229-e36c7218da09.mp4',kind:'video',size:61349804,seconds:243,player:true,resolution:'1920×1080'},
{name:'master.m3u8',url:'https://cdn.example.test/720p/master.m3u8',kind:'hls',size:1208,player:true}];
const store={['launch:'+launch]:{at:Date.now(),source:14,work:''}};
const noop=()=>{},event={addListener:noop};
globalThis.chrome={
tabs:{getCurrent:async()=>({id:202,openerTabId:14}),get:async()=>({url:page,id:14,title:'小城丨午后时光-dir-广告片:餐饮食品视频-新片场'}),onRemoved:event,sendMessage:async()=>({page,items:testItems})},
runtime:{sendNativeMessage:async()=>({ok:true,running:true})},
storage:{onChanged:event,local:{get:async o=>o},session:{get:async k=>({[k]:store[k]}),set:async o=>Object.assign(store,o),remove:async k=>delete store[k]}}
};
"""
content.addUserScript(WKUserScript(source:stub,injectionTime:.atDocumentStart,forMainFrameOnly:true))
let config=WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
config.userContentController=content
let browser=WKWebView(frame:NSRect(x:0,y:0,width:1180,height:730),configuration:config)
browser.loadFileURL(URL(string:"popup.html?scan="+String(repeating:"a",count:36),relativeTo:base.appendingPathComponent("",isDirectory:true))!.absoluteURL,allowingReadAccessTo:base)
var tries=0
func checkGuide(_ attempt:Int = 1) {
 let test="""
 (() => {
   if (!document.querySelector('#firefox')) return false;
   const valid=()=>[...document.querySelectorAll('li')].filter(e=>e.clientHeight>0).length===4 &&
                   document.body.scrollWidth<=innerWidth;
   document.querySelector('#chromium').click();
   const chromeOK=valid() && document.body.innerText.includes('开发者模式') &&
                  !document.body.innerText.includes('about:debugging');
   document.querySelector('#firefox').click();
   return chromeOK && valid() && document.body.innerText.includes('about:debugging') &&
          document.body.innerText.includes('manifest.json') && !document.body.innerText.includes('开发者模式');
 })()
 """
 browser.evaluateJavaScript(test){value,error in
  if value as? Bool == true {
   print("PASS offline installation guide + switching browser steps")
   exit(0)
  } else if attempt<12 {
   DispatchQueue.main.asyncAfter(deadline:.now()+0.2){checkGuide(attempt+1)}
  } else {
   print("FAIL offline installation guide",error as Any)
   exit(1)
  }
 }
}
func inspect(){
 tries+=1
 browser.evaluateJavaScript("document.querySelectorAll('.entry').length===2 && document.body.innerText.includes('1920×1080') && document.body.innerText.includes('M3U8 → MP4') && document.body.innerText.includes('720p') && [...document.querySelectorAll('.entry strong')].every(e=>e.textContent==='小城丨午后时光-dir-广告片:餐饮食品视频-新片场') && !document.body.innerText.includes('afd035e6') && document.body.scrollWidth<=innerWidth") {value,error in
  if value as? Bool == true {
   print("PASS layout + clean work names + media rows + stream metadata")
   let snap=WKSnapshotConfiguration()
   snap.snapshotWidth=960
   browser.takeSnapshot(with:snap) {img,err in
    guard let data=img?.tiffRepresentation,let png=NSBitmapImageRep(data:data)?.representation(using:.png,properties:[:]) else {exit(2)}
    if let path=CommandLine.arguments.dropFirst().first { try! png.write(to:URL(fileURLWithPath:path)) }
    browser.loadFileURL(base.appendingPathComponent("help.html"),allowingReadAccessTo:base)
    DispatchQueue.main.asyncAfter(deadline:.now()+0.3){checkGuide()}
   }
  } else if tries<12 {
   DispatchQueue.main.asyncAfter(deadline:.now()+0.2){inspect()}
  } else {
   browser.evaluateJavaScript("JSON.stringify([allErrors,location.href,typeof TF,typeof chrome,document.body?.innerText,document.body?.className])") {v,e in print(v as Any,e as Any);exit(1)}
  }
 }
}
DispatchQueue.main.asyncAfter(deadline:.now()+0.4){inspect()}
app.run()
