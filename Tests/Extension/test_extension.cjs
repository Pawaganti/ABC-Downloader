// Run with Node >= 18. No browser or external network required.
'use strict';
const assert = require('node:assert/strict');
const {createHash} = require('node:crypto');
const {readFileSync,existsSync} = require('node:fs');
const {resolve} = require('node:path');
const vm = require('node:vm');
const base = resolve(__dirname,'../../Extension');
const read=(file,target='Chromium')=>readFileSync(resolve(base,target,file));
const common=['popup.css','popup.html','help.css','help.html','core.js','popup.js','worker.js','content.js'];
for (const file of common) {
  assert.deepEqual(read(file),read(file,'Firefox'),'Run node firefox.cjs after Chromium edits');
  if (file.endsWith('.js')) new vm.Script(read(file).toString());
}
const chromeManifest=JSON.parse(read('manifest.json'));
assert.match(read('popup.html').toString(),/href="help.html"[^>]*>安装说明/);
for (const step of ['Applications','准备浏览器扩展','ABC下载-浏览器扩展','Chromium','管理扩展程序','开发者模式',
                    '加载已解压的扩展程序','about:debugging','manifest.json','重新加载','固定到工具栏']) {
  assert.ok(read('help.html').toString().includes(step));
}
const ffManifest=JSON.parse(read('manifest.json','Firefox'));
const id=createHash('sha256').update(Buffer.from(chromeManifest.key,'base64')).digest('hex').slice(0,32)
  .split('').map(c=>String.fromCharCode(97+parseInt(c,16))).join('');
assert.equal(id,'plheakogekclkamfandhfhnfdbkbcmdh');
assert.equal(ffManifest.browser_specific_settings.gecko.id,'tidefetch@tidefetch.net');
for(const [folder,manifest] of [['Chromium',chromeManifest],['Firefox',ffManifest]]) {
  assert.equal(manifest.version,'1.3.0');
  assert.equal(manifest.action.default_popup,undefined);
  assert.ok(manifest.permissions.includes('nativeMessaging'));
  assert.ok(!manifest.permissions.includes('downloads'));
  assert.deepEqual(manifest.optional_permissions,['downloads']);
  for(const [scale,file] of Object.entries(manifest.icons)) {
    assert.ok(existsSync(resolve(base,folder,file)));
    assert.equal(read(file,folder).readUInt32BE(16),Number(scale));
  }
}
function event() {
  const callbacks=new Set();
  return {addListener:fn=>callbacks.add(fn),hasListener:fn=>callbacks.has(fn),
    emit:(...args)=>Promise.all([...callbacks].map(fn=>fn(...args)))};
}
globalThis.crypto??=require("node:crypto").webcrypto;
const created=[];
const state={},messages=[],paused=new Set(),toolbar={},menus=[];
let options={}, reject=false, legacy=false, opened=0;
globalThis.chrome={
  runtime:{id,getURL:path=>'chrome-extension://'+id+'/'+path,onMessage:event(),onInstalled:event(),
    sendNativeMessage:async(host,data)=>{
      assert.equal(host,'net.tidefetch.bridge');messages.push(data);
      if(legacy && data.action==='quick')return {ok:false,error:'请求格式错误'};
      return {ok:data.action==='ping' || !reject,running:true};
    }
  },
  tabs:{onRemoved:event(),create:async data=>{created.push(data);return {id:200};}},
  action:{onClicked:event(),setBadgeBackgroundColor:async()=>{},
    setBadgeText:async({tabId,text})=>{(toolbar[tabId]??={}).badge=text;},
    setPopup:async({tabId,popup})=>{(toolbar[tabId]??={}).popup=popup;},
    setTitle:async({tabId,title})=>{(toolbar[tabId]??={}).title=title;},
    openPopup:async()=>{opened++;}},
  webRequest:{onHeadersReceived:event()},
  contextMenus:{onClicked:event(),removeAll:async()=>{menus.length=0;},create:m=>menus.push(m)},
  permissions:{onAdded:event(),onRemoved:event()},
  downloads:{
    onCreated:event(),onChanged:event(),onErased:event(),
    pause:async id=>paused.add(id),resume:async id=>paused.delete(id),
    search:async({id})=>[{id,paused:paused.has(id),state:'in_progress'}]
  },
  storage:{
    local:{get:async defaults=>({...defaults,...options}),set:async changes=>Object.assign(options,changes)},
    session:{get:async k=>({[k]:state[k]}),set:async changes=>Object.assign(state,changes),remove:async k=>delete state[k]}
  }
};
require(resolve(base,'Chromium/core.js'));
const {clean,resource,exclusions,merge,uri,prefs,deliver,quickMedia,primary}=TF;
for(const url of ['javascript:alert(1)','blob:https://sample.test/path','file:///tmp/file','https://bad:pw@x.test/foo','mailto:x@x.test']) {
  assert.equal(clean(url),''); assert.equal(resource(url,{hint:'file'}),null);
}
const page='https://site.test/private?access=should_not_forward';
assert.equal(TF.cleanTitle('示例品牌 品牌 2025大事记-广告片:地产/金融视频-新片场'),'示例品牌 品牌 2025大事记-广告片:地产_金融视频-新片场');
const sampleFilm='小城丨午后时光-dir-广告片:餐饮食品视频-新片场';
const sampleCompany='示例集团2025年大事记-宣传片:企业形象视频-新片场';
const opaque=resource('https://cdn.test/8ff40625-b520-5a22-bac5-4675eaef0225.mp4?token=temporary');
const a=resource('https://cdn.test/lecture.MP4?q=a+b&key=x%20y#t=10');
const b=resource('https://cdn.test/stream',{mime:'application/vnd.apple.mpegURL; charset=UTF-8'});
assert.equal(a.kind,'video');assert.equal(b.kind,'hls');
assert.equal(resource('https://cdn.test/9.ts',{mime:'video/mp2t'}),null);
assert.equal(resource('https://cdn.test/fragment.m4s',{mime:'video/mp4'}),null);
assert.equal(resource('https://cdn.test/fragment.m4s',{hint:'video'}),null);
assert.equal(quickMedia({kind:'video',url:'https://cdn.test/fragment.m4s'}),false);
assert.equal(quickMedia({kind:'audio',url:'https://cdn.test/tool.pkg'}),false);
assert.equal(quickMedia(resource('https://cdn.test/file.zip')),false);
assert.equal(quickMedia(a),true);assert.equal(quickMedia(b),true);
const audio=resource('https://cdn.test/podcast.m4a');
for (const title of [sampleFilm,sampleCompany,'短片 A & B + C: The Cut','2026.12.15 — Collector’s Edition']) {
  assert.equal(TF.cleanTitle(title),title);
  assert.equal(TF.cleanTitle(title+'.MP4'),title);
  const item=TF.namedMedia(opaque,page,title);
  const params=new URL(uri([item],page)).searchParams;
  assert.deepEqual(params.getAll('title'),[title]);
  assert.equal(params.get('url'),opaque.url);
  assert.equal(params.get('referrer'),'https://site.test/');
}
for (const value of [opaque.name, '9F6BF49122942ADD7BE24F7318CB66E3.mov', page, '..', 'master.m3u8','新片场']) {
  assert.equal(TF.cleanTitle(value),'');
}
assert.equal(TF.cleanTitle(' \u0001初 /夏\u202e\\ \n 纪实\u2066.MP4 '),'初 夏 纪实');
assert.ok(Buffer.byteLength(TF.cleanTitle('中🪷'.repeat(200)))<=512);
assert.doesNotThrow(()=>uri([{...a,title:'片段\ud800'}],page));
assert.equal(TF.namedMedia(a,page,sampleCompany).title,sampleCompany);
assert.equal(TF.namedMedia({...a,title:'播放器'},page,sampleCompany).title,sampleCompany);
assert.equal(new URL(uri([a,opaque].map(item=>TF.namedMedia(item,page,sampleCompany)),page)).searchParams.get('title'),sampleCompany);
assert.equal(TF.namedMedia(a,page,'').title,undefined);
assert.equal(TF.namedMedia(resource('https://cdn.test/file.pdf'),page,sampleCompany).title,undefined);
assert.ok(!new URL(uri([{...a,title:sampleCompany},audio],page)).searchParams.has('title'));
assert.ok(!new URL(uri([{url:page,kind:'pageMedia',title:sampleFilm}],page)).searchParams.has('title'));
const blob={kind:'video',blob:true};
assert.equal(primary(blob,[a,audio]),a);
assert.equal(primary(blob,[b,audio]),b);
assert.equal(primary(blob,[a,b]),null);
assert.equal(primary(blob,[audio]),null);
assert.equal(primary({kind:'video'},[b]),null);
assert.equal(primary({kind:'video',direct:a},[b]),a);
assert.equal(primary({kind:'video',direct:{...b,kind:'video'}},[b]),b);
assert.equal(resource('https://cdn.test/photo.avif').kind,'image');
assert.equal(resource('https://cdn.test/manual.pdf').kind,'doc');
assert.equal(resource('https://cdn.test/test.zip').kind,'archive');
assert.equal(resource('https://cdn.test/path',{hint:'page'}).kind,'page');
assert.equal(merge([a],[{...a,size:600}])[0].size,600);
assert.equal(merge([b],[{...b,kind:'page'}])[0].kind,'hls');
const args=new URL(uri([a,a],page)).searchParams;
assert.deepEqual(args.getAll('url'),['https://cdn.test/lecture.MP4?q=a+b&key=x%20y']);
assert.equal(args.get('referrer'),'https://site.test/');
assert.equal(new URL(uri([b],page)).searchParams.get('hls'),'1');
assert.equal(new URL(uri([{url:page,kind:'pageMedia'}],page)).searchParams.get('page'),'1');
assert.throws(()=>uri([a,b],page));
assert.throws(()=>uri(Array.from({length:101},(_,n)=>({...a,url:a.url+'&n='+n})),page));
assert.throws(()=>uri([{url:'file:///x'}],page));
assert.ok(exclusions({...prefs,domains:'*.site.test'},page)(a));
assert.ok(exclusions({...prefs,domains:'cdn.test'},page)(a));
assert.ok(!exclusions({...prefs,domains:'notcdn.test'},page)(a));
assert.ok(exclusions({...prefs,extensions:'pdf, .mp4'},page)(a));
assert.ok(exclusions({...prefs,patterns:'*://cdn.test/*?q=a+b*'},page)(a));
assert.ok(!exclusions({...prefs,patterns:'*://cdn.test/*?q=z*'},page)(a));
require(resolve(base,'Chromium/worker.js'));
const flush=()=>new Promise(r=>setImmediate(r));
const send=(msg,frameId=0)=>new Promise(resolve=>chrome.runtime.onMessage.emit(
  msg,{id,tab:{id:42,url:page},frameId,url:page},resolve));
// Execute the real content-script handlers against a tiny local DOM stand-in.
// No browser, network requests, downloads or system settings are involved.
async function testOverlay() {
  class Element {
    constructor(tag) {
      this.localName=tag;
      this.children=[];
      this.events={};
      this.style={setProperty(){}};
    }
    append(...children){this.children.push(...children);}
    querySelectorAll(){return [];}
    addEventListener(key,fn){this.events[key]=fn;}
    attachShadow(){return this.shadow=new Element('root');}
    remove(){this.removed=true;}
    getBoundingClientRect(){return {top:10,right:650,bottom:370,left:10,width:640,height:360};}
  }
  const video=Object.assign(new Element('video'),{currentSrc:a.url,isConnected:true,readyState:4,videoWidth:1920,videoHeight:1080,duration:243.2});
  const doc=new Element('document'), root=new Element('html'), window=new Element('window');
  window.top=window;
  const sent=[];
  let choices=[];
  Object.assign(doc,{documentElement:root,title:sampleFilm,images:[],querySelectorAll:s=>s.startsWith('video')?[video]:[],
    querySelector:s=>s==='h1'?{textContent:'午后时光'}:{content:'小城广告片'},
    createElement:tag=>new Element(tag),elementsFromPoint:()=>[video]});
  const chrome={
    storage:{onChanged:event(),local:{get:async defaults=>defaults}},
    runtime:{id,getURL:path=>'chrome-extension://'+id+'/'+path,onMessage:event(),sendMessage:async payload=>{
      if(payload.action==='list')return choices;
      sent.push(payload);
      return {ok:true};
    }}
  };
  const work='https://www.xinpianchang.com/a10000001';
  const env=vm.createContext({window,document:doc,location:new URL(work),URL,chrome,performance:{timeOrigin:3},
    innerWidth:800,innerHeight:600,getComputedStyle:()=>({visibility:'visible',opacity:'1'}),
    requestAnimationFrame:fn=>fn(),addEventListener:window.addEventListener.bind(window)});
  for(const filename of ['core.js','content.js'])vm.runInContext(read(filename).toString(),env);
  await flush();
  const hover=()=>{window.events.pointermove({isTrusted:true,clientX:60,clientY:60});
    return root.children.at(-1).shadow.children[1].children[0];};
  const click=async(el,trust=true)=>{
    el.events.click({isTrusted:trust,preventDefault(){},stopPropagation(){}});
    await flush();
  };
  for(const paused of [true,false]) {
    video.paused=paused;
    let result;
    await chrome.runtime.onMessage.emit({action:'scan'},{id},data=>{result=data;});
    assert.equal(result.items[0].player,true);
    assert.equal(result.items[0].resolution,'1920×1080');
    assert.equal(result.items[0].seconds,243);
    assert.equal(result.player.direct.url,a.url);
    assert.equal(result.since,3);
    assert.equal(result.page,work);
    assert.equal(result.title,sampleFilm);
    assert.equal(sent.length,0,'Passive scanning never submits a task');
  }
  const button=hover();
  assert.match(button.textContent,/ABC下载/);
  await click(button,false);
  assert.equal(sent.length,0,'Reject untrusted DOM clicks and passive playback');
  await click(button);
  assert.equal(sent.length,1);assert.equal(sent[0].action,'pick');assert.equal(sent[0].url,a.url);
  assert.equal(sent[0].title,sampleFilm);
  doc.title='';
  let fallback;
  await chrome.runtime.onMessage.emit({action:'title'},{id},data=>{fallback=data.title;});
  assert.equal(fallback,'午后时光');
  doc.querySelector=s=>s==='h1'?null:{content:'小城广告片'};
  await chrome.runtime.onMessage.emit({action:'title'},{id},data=>{fallback=data.title;});
  assert.equal(fallback,'小城广告片');
  doc.title=sampleCompany;
  video.currentSrc='blob:https://site.test/test';
  choices=[b,audio];
  await click(hover());
  assert.equal(sent.length,2);assert.equal(sent.at(-1).kind,'hls');assert.equal(sent.at(-1).url,b.url);
  assert.equal(sent.at(-1).title,sampleCompany);
  choices=[a,b];
  await click(hover());
  assert.equal(sent.length,2,'Multiple video candidates stay in the picker');
  const list=root.children.at(-1).shadow.children[1].children[0];
  await click(list.children[0]);
  assert.equal(sent.length,3);assert.equal(sent.at(-1).action,'pick');
}
(async()=>{
  await testOverlay();
  await testPopup();
  assert.ok(prefs.quick && !prefs.downloads && prefs.mode==='off');
  for(const key of Object.keys(prefs))assert.ok(read('popup.html').toString().includes('id="'+key+'"'));
  await chrome.runtime.onInstalled.emit();
  assert.ok(menus.some(m=>m.id==='tf-list'));
  const event={method:'GET',tabId:42,type:'xmlhttprequest',url:b.url,statusCode:200,
    responseHeaders:[{name:'Content-Type',value:'application/vnd.apple.mpegurl'}]};
  await Promise.all(Array.from({length:3},()=>chrome.webRequest.onHeadersReceived.emit(event)));
  await flush();
  assert.equal(state['tab:42'].length,1);assert.equal(state['tab:42'][0].kind,'hls');
  assert.equal(toolbar[42].badge,'1');
  assert.equal(messages.length,0);
  assert.deepEqual(await send({action:'list'},17),[]);
  assert.equal((await send({action:'list'}))[0].url,b.url);
  await chrome.action.onClicked.emit({id:42,url:page});
  assert.equal(messages.length,0,'Toolbar must show results even when only one item exists');
  await chrome.webRequest.onHeadersReceived.emit({...event,url:a.url,responseHeaders:[]});
  await flush();assert.equal(toolbar[42].badge,'2');
  await chrome.contextMenus.onClicked.emit({menuItemId:'tf-list'},{id:42});
  assert.equal(opened,0);
  assert.equal(created.length,2);
  for (const viewer of created) {
    assert.equal(viewer.openerTabId,42);assert.equal(viewer.active,true);
    assert.ok(!viewer.url.includes('access') && !viewer.url.includes('site.test'));
    const launch=state['launch:'+new URL(viewer.url).searchParams.get('scan')];
    assert.equal(launch.source,42);
  }
  const canonical='https://www.xinpianchang.com/a10000001';
  await chrome.action.onClicked.emit({id:15,url:canonical+'?secret=no'});
  const launchData=()=>state['launch:'+new URL(created.at(-1).url).searchParams.get('scan')];
  assert.equal(launchData().work,canonical);
  await chrome.contextMenus.onClicked.emit({menuItemId:'tf-list'},{id:15,url:canonical});
  assert.equal(launchData().work,'');
  await chrome.action.onClicked.emit({id:15,url:canonical,incognito:true});
  assert.equal(launchData().work,'');
  state['viewer:100']={source:14};
  await chrome.tabs.onRemoved.emit(100);assert.equal(state['viewer:100'],undefined);
  assert.equal(toolbar[42].popup,undefined);
  assert.equal(messages.length,0,'Viewing the list never submits downloads');
  assert.ok((await send({action:'pick',url:b.url,kind:'hls'})).quick);
  assert.deepEqual(messages.pop(),{action:'quick',uri:uri([b],page)});
  await send({action:'pick',url:audio.url,kind:'audio'});
  assert.deepEqual(messages.pop(),{action:'quick',uri:uri([audio],page)+'&media=audio'});
  await send({action:'pick',url:audio.url,kind:'audio',title:sampleCompany+'.m4a'});
  assert.deepEqual(messages.pop(),{action:'quick',uri:uri([{...audio,title:sampleCompany}],page)+'&media=audio'});
  await send({action:'send',url:a.url,kind:a.kind});
  assert.deepEqual(messages.pop(),{action:'add',uri:uri([a],page)},'Generic interception stays confirm-only');
  options={quick:false};
  await send({action:'pick',url:a.url,kind:a.kind});
  assert.equal(messages.pop().action,'add');
  assert.equal(toolbar[42].popup,undefined);
  options={domains:'*.cdn.test'};
  assert.equal((await send({action:'pick',url:a.url,kind:a.kind})).ok,false);
  assert.equal(messages.length,0);
  options={};
  for(const batch of [[a,audio],[resource('https://cdn.test/manual.pdf')],[{url:page,kind:'pageMedia'}]]) {
    await deliver(batch,page,true);
    assert.deepEqual(messages.pop(),{action:'add',uri:uri(batch,page)});
  }
  legacy=true;
  await deliver([a],page,true);
  assert.deepEqual(messages.splice(0).map(m=>m.action),['quick','add']);
  legacy=false;reject=true;
  await deliver([{...a,title:sampleFilm}],page,true);
  assert.deepEqual(messages.splice(0).map(m=>m.action),['quick'],'No duplicate on ambiguous failure');
  reject=false;
  await chrome.webRequest.onHeadersReceived.emit({...event,type:'main_frame',url:a.url,responseHeaders:[{name:'Content-Disposition',value:'attachment'}]});
  await flush();assert.ok(state['tab:42'].length);
  await chrome.tabs.onRemoved.emit(42);await flush();assert.equal(state['tab:42'],undefined);
  await chrome.contextMenus.onClicked.emit({menuItemId:'tf-send',linkUrl:a.url,pageUrl:page},{id:5});
  assert.deepEqual(messages.pop(),{action:'quick',uri:uri([a],page)+'&media=video'});
  await chrome.contextMenus.onClicked.emit({menuItemId:'tf-send',srcUrl:opaque.url,mediaType:'video',pageUrl:canonical},{id:5,title:sampleFilm,url:canonical});
  assert.deepEqual(messages.pop(),{action:'quick',uri:uri([{...opaque,title:sampleFilm}],canonical)+'&media=video'});
  await chrome.contextMenus.onClicked.emit({menuItemId:'tf-send',linkUrl:'https://cdn.test/manual.pdf',pageUrl:page},{id:5});
  assert.equal(messages.pop().action,'add');
  const item={url:a.url,id:33,danger:'safe',state:'in_progress',referrer:page};
  await chrome.downloads.onCreated.emit(item);
  assert.equal(paused.size,0);
  options={downloads:true};
  await chrome.downloads.onCreated.emit(item);
  assert.ok(paused.has(33));assert.equal(state['held:33'].name,a.name);
  assert.equal(messages.at(-1).action,'add');
  assert.equal(messages.at(-1).uri,uri([a],page));
  await chrome.downloads.onChanged.emit({id:33,paused:{current:false}});
  assert.equal(state['held:33'],undefined);
  await chrome.downloads.onCreated.emit({...item,id:34,danger:'uncommon'});
  await chrome.downloads.onCreated.emit({...item,id:35,incognito:true});
  assert.ok(!paused.has(34) && !paused.has(35));
  reject=true;
  await chrome.downloads.onCreated.emit({...item,id:36});
  assert.ok(!paused.has(36));assert.equal(state['held:36'],undefined);
  reject=false;
  await chrome.runtime.onMessage.emit({action:'bypass',url:a.url},{id,tab:{id:12}},()=>{});
  await chrome.downloads.onCreated.emit({...item,id:37});
  assert.ok(!paused.has(37));
  console.log('PASS: manifests, full media titles, URI encoding, classification, exclusions, explicit one-click HLS/audio/video, toolbar, context menu, confirmation fallback, legacy bridge, automatic handoff and bypass.');
})().catch(e=>{console.error(e);process.exitCode=1;});

// Run the actual popup with a minimal DOM. No access to any browser or site.
async function popup({url=page,items=[],player,network=[],opts={},search='',incognito=false,title='原网页',documentTitle='',launchTitle='',heading='',
                      separateTab=false,hidden=false,noHost=false,legacy=false,stale=false,reload=false}={}) {
  class Element {
    constructor(){this.nodes={};this.value='';this.hidden=false;this.classList={toggle(){},add(){}};}
    querySelector(s){return this.nodes[s]??=new Element();}
    append(...nodes){this.children.push(...nodes);}
    replaceChildren(...nodes){this.children=nodes;}
    setAttribute(k,v){this[k]=v;}
    click(){return this.onclick({isTrusted:true});}
  }
  const ui={},get=k=>ui[k]??=new Element();
  get('row').content={firstElementChild:{cloneNode:()=>new Element()}};
  get('preferences').hidden=true;
  const nonce='2590ff35-5238-5f59-afcb-cdb4f960018b',key='launch:'+nonce;
  const viewer={id:333,openerTabId:14,url:'https://extension.test/popup.html?scan='+nonce};
  const tab={id:14,url,incognito,title},sent=[],location=new URL(separateTab?'https://extension.test/popup.html':viewer.url);
  const assigned=[];
  location.assign=u=>assigned.push(u);
  const session={'tab:14':network};
  if(reload)session['viewer:333']={source:14,key};
  else session[key]={source:14,at:Date.now(),workTitle:launchTitle?{work:TF.workURL(url),title:launchTitle}:undefined,work:search?'':TF.workURL(url)};
  const events={},updated=[];
  const source=async id=>{assert.equal(id,14);return tab;};
  const chrome={
    runtime:{sendNativeMessage:async(host,packet)=>{
      assert.equal(host,'net.tidefetch.bridge');
      if(packet.action!=='ping')sent.push(packet);
      if(noHost)throw Error('Missing native host');
      if(legacy && packet.action==='quick' && (legacy!== 'noTitle' || packet.uri.includes('&title=')))return {ok:false,error:'一键下载参数无效'};
      return {ok:true,running:true};
    }},
    tabs:{query:async()=>[tab],getCurrent:async()=>viewer,get:source,onRemoved:event(),
      update:async(id,opts)=>{assert.equal(id,14);assert.equal(opts.active,true);updated.push(id);},
      sendMessage:async(id)=>{assert.equal(id,14);return {items,player,heading,title:documentTitle,page:stale?page:clean(url),since:5};}},
    storage:{onChanged:event(),local:{get:async defaults=>({...defaults,...opts})},
      session:{get:async key=>({[key]:session[key]}),remove:async k=>delete session[k],set:async x=>Object.assign(session,x)}}
  };
  const ctx=vm.createContext({URL,chrome,location,browser:get('browser'),
    document:{body:new Element(),addEventListener:(name,handler)=>{events[name]=handler;},visibilityState:hidden?'hidden':'visible',getElementById:get,
      createDocumentFragment:()=>Object.assign(new Element(),{children:[]})},
    Option:class {constructor(text,value){this.value=value;}},setTimeout:()=>0,clearTimeout(){}});
  for(const filename of ['core.js','popup.js'])vm.runInContext(read(filename).toString(),ctx);
  await flush();
  await flush();
  assert.equal(location.pathname,'/popup.html','Never fall back to a protocol on startup');
  assert.deepEqual(assigned,[]);
  assert.ok(ui.list?.children?.length,'Scan finished');
  assert.ok(separateTab || !session[key]);
  return {ui,tab,sent,assigned,updated,events,close:()=>chrome.tabs.onRemoved.emit(14),rows:ui.list.children[0].children,change:items=>chrome.storage.onChanged.emit({'tab:14':{newValue:items}},'session')};
}
async function testPopup() {
  const canonical='https://www.xinpianchang.com/a10000001', url=canonical+'/?q=private#token';
  const xpc={url,title:sampleFilm,documentTitle:'午后时光'},work={url:canonical,kind:'workCapture'},expected=uri([work],url);
  const active={...a,player:true};
  assert.equal(TF.workURL(url),canonical);
  assert.equal(TF.workURL(canonical),canonical);
  assert.ok(!TF.videoItem(audio) && !TF.videoItem({...a,url:canonical}));
  assert.ok(!TF.videoItem({...a,url:'https://cdn.test/part.ts'}));
  assert.ok(!expected.includes('private'));
  assert.equal(new URL(expected).searchParams.get('referrer'),'https://www.xinpianchang.com/');
  assert.equal(new URL(expected).searchParams.get('page'),'1');
  let p=await popup({...xpc,items:[audio,active],player:{direct:a,kind:'video'}});
  assert.equal(p.sent.length,0,'The selected player must not download on toolbar click');
  assert.equal(p.rows.length,1);
  assert.equal(p.ui.summary.textContent,'已找到 1 条媒体');
  await p.rows[0].querySelector('.details').onclick({isTrusted:false});
  assert.equal(p.sent.length,0);
  await p.rows[0].querySelector('.details').click();
  assert.equal(p.sent.length,1);
  assert.equal(p.sent[0].action,'quick');
  assert.equal(p.sent[0].uri,uri([{...a,title:sampleFilm}],url)+'&media=video');
  p=await popup({...xpc,items:[active],network:[{...b,seenAt:11}],player:{direct:a,kind:'video'}});
  assert.equal(p.rows.length,2);
  assert.equal(p.rows[0].querySelector('strong').textContent,sampleFilm);
  assert.match(p.rows[0].querySelector('small').textContent,/来源 1/);
  assert.match(p.rows[1].querySelector('small').textContent,/来源 2/);
  assert.equal(p.sent.length,0);
  await p.rows[1].querySelector('.sendOne').click();
  assert.equal(p.sent.length,1);
  assert.equal(p.sent[0].uri,uri([{...b,title:sampleFilm}],url));
  assert.equal(p.sent[0].action,'quick');
  p=await popup({...xpc,title:'',documentTitle:sampleCompany,items:[{...opaque,player:true}],noHost:true});
  assert.equal(p.rows[0].querySelector('strong').textContent,sampleCompany);
  await p.rows[0].querySelector('.details').click();
  assert.deepEqual(p.assigned,[uri([{...opaque,title:sampleCompany}],url)]);
  p=await popup({...xpc,launchTitle:sampleCompany,title:'新片场',documentTitle:'加载中...',items:[active]});
  await p.rows[0].querySelector('.sendOne').click();
  assert.equal(new URL(p.sent[0].uri).searchParams.get('title'),sampleCompany);
  p=await popup({...xpc,title:sampleFilm,heading:'示例集团',documentTitle:sampleCompany,items:[active]});
  await p.rows[0].querySelector('.sendOne').click();
  assert.equal(new URL(p.sent[0].uri).searchParams.get('title'),sampleCompany);
  p=await popup({...xpc,title:'新片场视频 20260101 [4K] (3)',documentTitle:'',items:[active]});
  await p.rows[0].querySelector('.sendOne').click();
  assert.equal(p.sent.length,0);
  p=await popup({...xpc,legacy:'noTitle',items:[active]});
  await p.rows[0].querySelector('.sendOne').click();
  assert.deepEqual(p.sent.map(x=>x.action),['quick','add']);
  assert.equal(new URL(p.sent[0].uri).searchParams.get('title'),sampleFilm);
  assert.equal(p.sent[1].uri,uri([{...a,title:sampleFilm}],url));
  p=await popup({...xpc,player:{...blob,resolution:'1920×1080',seconds:243},network:[{...b,seenAt:11}]});
  assert.match(p.rows[0].querySelector('small').textContent,/1920×1080.*4:03/);
  p=await popup({network:[{...b,seenAt:10}]});
  assert.equal(p.sent.length,0);
  assert.equal(p.ui.pageMedia.textContent,'解析网页');
  await p.ui.pageMedia.click();
  assert.equal(p.sent[0].action,'add');
  assert.equal(new URL(p.sent[0].uri).searchParams.get('page'),'1');
  p=await popup({...xpc,network:[{...b,seenAt:2}],items:[a,audio]});
  assert.equal(p.rows.length,0,'A link, a stale stream and an audio file do not identify a work video');
  assert.equal(p.sent.length,1);
  assert.equal(p.sent[0].action,'quick');
  assert.equal(p.sent[0].uri,expected,'Only send a canonical work page for displaying results');
  await p.change([]);
  await p.ui.rescan.click();await flush();
  assert.equal(p.sent.length,1,'A rescan cannot reopen the app');
  for (const input of [{search:'?list'},{incognito:true},{noHost:true},{separateTab:true},{reload:true},{hidden:true},{stale:true},
      {opts:{quick:false}},{opts:{domains:'*.xinpianchang.com'}},
      {url:canonical+'/extra'},{url:canonical+'abc'},{url:'https://www.xinpianchang.com.evil.test/a123'},
      {url:'https://www.xinpianchang.com:7000/a123'},{url:'http://www.xinpianchang.com/a123'},
      {url:'https://www.xinpianchang.com/'},{url:page}]) {
    p=await popup({...xpc,...input});
    assert.equal(p.sent.length,0,JSON.stringify(input));
  }
  p=await popup({...xpc,legacy:true});
  assert.deepEqual(p.sent.map(x=>x.action),['quick'],'No implicit add fallback');
  p=await popup({...xpc,legacy:true,search:'?list'});
  await p.ui.pageMedia.click();
  assert.deepEqual(p.sent.map(x=>x.action),['quick','add'],'Manual fallback for the old app');
  p=await popup({...xpc,items:[active],opts:{quick:false}});
  await p.rows[0].querySelector('.sendOne').click();
  assert.equal(p.sent[0].action,'add');
  p=await popup({...xpc,items:[active]});
  assert.equal(p.ui.sourceTitle.textContent,sampleFilm);
  await p.ui.backToSource.click();assert.deepEqual(p.updated,[14]);
  p.events.visibilitychange();await flush();
  assert.equal(p.sent.length,0);
  await p.close();
  await p.rows[0].querySelector('.details').click();
  assert.equal(p.sent.length,0);
  assert.equal(p.ui.list.hidden,true);
  p=await popup({...xpc,items:[active]});
  p.tab.url=page;
  await p.rows[0].querySelector('.details').click();
  assert.equal(p.sent.length,0,'Do not send a stale result after navigation');
}
