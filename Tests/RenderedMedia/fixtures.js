"use strict";
const vm = require("node:vm"), assert = require("node:assert/strict");
const source = require("node:fs").readFileSync(0, "utf8");
function node(localName, attrs = {}, extra = {}) {
  return Object.freeze({
    localName,
    closest() {return null},
    getAttribute(k) { return attrs[k] || null },
    hasAttribute(k) { return Object.hasOwn(attrs,k) },
    getBoundingClientRect() {return {width:640,height:360}},
    querySelectorAll() {return []}, ...extra
  });
}
function video(src, extra = {}) { return node("video", {}, {currentSrc:src,paused:false,ended:false,...extra}) }
function fixture(tags, resources = []) {
  const win = {
    getComputedStyle() {return {display:"block",visibility:"visible",opacity:"1"}},
    performance:{getEntriesByType(k) {assert.equal(k,"resource");return resources}}
  };
  const doc = Object.freeze({
    baseURI:"https://player.example.invalid/works/", URL:"https://player.example.invalid/works/view",
    defaultView:win, location:{origin:"https://player.example.invalid"},
    querySelectorAll(key) {return tags[key] || []}
  });
  return {window:win, document:doc, location:doc.location, URL};
}
function run(input) {
  return vm.runInNewContext(source, input, {timeout:1000});
}
const blob = video("blob:https://player.example.invalid/id");
const empty = run(fixture({"video,audio":[blob]}));
assert.equal(empty.hasVideo,true);
assert.equal(empty.blobOnly,true);
assert.equal(empty.items.length,0);
const hidden = run(fixture({"video,audio":[video("/adclip.mp4",{getBoundingClientRect(){return {width:1,height:1}}})],
    "a[href]":[node("a",{href:"/secret.zip"},{hidden:true})]}));
assert.equal(hidden.items.length,0);
const protectedPlayer = run(fixture({"video,audio":[video("/movie.mp4",{mediaKeys:{}})]},
  [{name:"https://player.example.invalid/list.m3u8",initiatorType:"fetch"}]));
assert.equal(protectedPlayer.protectedMedia,true);
assert.equal(protectedPlayer.items.length,0);
const streams = [{name:"https://cdn.example.invalid/master.m3u8?sig=A%2Fb+c&expires=1",initiatorType:"fetch",encodedBodySize:123}];
const onlyHLS = run(fixture({"video,audio":[blob]},streams));
assert.equal(onlyHLS.blobOnly,true);
assert.equal(onlyHLS.items.length,1);
const primary = snap=>Array.from(snap.items.filter(x=>x.primary),x=>x.url);
assert.deepEqual(primary(onlyHLS),[streams[0].name]);
assert.deepEqual(primary(run(fixture({"video,audio":[blob]},[...streams,{name:"/second.m3u8",initiatorType:"fetch"}]))),[]);
const paused = video("/movie.mp4",{paused:true});
const playing = video("/real.mp4");
const sized = run(fixture({"video,audio":[video("/full.mp4",{videoWidth:1920,videoHeight:1080})]}));
assert.deepEqual([sized.items[0].width, sized.items[0].height],[1920,1080]);
const nonVideo = run(fixture({"video,audio":[
  node("audio",{}, {currentSrc:"/audio-track.mp4",paused:false}),
  video("/promo.mp4",{closest(selector){return selector.includes("data-ad") ? {} : null;}})
]}));
assert.ok(nonVideo.items.every(x=>x.videoSource === false));
assert.deepEqual(primary(nonVideo),[]);
assert.deepEqual(primary(run(fixture({"video,audio":[paused]},streams))),["https://player.example.invalid/movie.mp4"]);
assert.deepEqual(primary(run(fixture({"video,audio":[paused,playing]},streams))),["https://player.example.invalid/real.mp4"]);
assert.deepEqual(primary(run(fixture({"video,audio":[paused,paused]},streams))),[]);
assert.deepEqual(primary(run(fixture({"video,audio":[playing,blob]},streams))),[]);
assert.deepEqual(primary(run(fixture({"video,audio":[video("/ads/start.mp4")]},streams))),[]);
assert.deepEqual(primary(run(fixture({"video,audio":[video("/thumb.mp4",{getBoundingClientRect(){return {width:140,height:100}}})]},streams))),[]);
assert.deepEqual(primary(run(fixture({"a[href]":[node("a",{href:"/random.mp4"})]},streams))),[]);
assert.deepEqual(primary(protectedPlayer),[]);
const typedBlob = run(fixture({"video,audio":[blob]},[
  {name:"/origin/stream",mimeType:"audio/x-mpegURL; charset=UTF-8"},
  {name:"/other",get contentType() {throw new Error("unavailable")}}
]));
assert.equal(typedBlob.blobOnly,true);
assert.equal(typedBlob.items.length,1);
assert.equal(typedBlob.items[0].kind,"hls");
const longSession = run(fixture({"video,audio":[blob]},[
  ...streams,
  ...Array.from({length:1600}, (_,i) => ({
    name:"/movie/part"+i+(i%2?".ts":".m4s")+"?v=1",initiatorType:"fetch",mimeType:"application/x-mpegURL"
  }))
]));
assert.equal(longSession.blobOnly,true);
assert.equal(longSession.items.length,1);
assert.equal(longSession.items[0].url,streams[0].name);
let probed = false;
const external = node("iframe",{src:"https://third.example.invalid/other"});
const externalFrame = new Proxy(external,{get(obj,key){
  if(key==="contentDocument"){probed=true; throw new Error("unexpected external frame read")}
  return obj[key];
}});
assert.equal(run(fixture({"iframe,frame":[externalFrame]})).items.length,0);
assert.equal(probed,false);
const currentHLS = run(fixture({"video,audio":[video("/stream?id=1",{
  querySelectorAll() {return [node("source",{src:"/stream?id=1",type:"application/x-mpegURL"})]}
})]}));
assert.equal(currentHLS.items.length,1);
assert.equal(currentHLS.items[0].kind,"hls");
assert.equal(currentHLS.items[0].active,true);
assert.equal(currentHLS.items[0].primary,true);
const embedded = fixture({"video,audio":[node("audio",{}, {currentSrc:"/song.m4a",paused:true})]});
const deniedFrame = node("iframe", {}, {contentDocument:null});
const input = fixture({
  "iframe,frame":[node("iframe",{}, {contentDocument:embedded.document}), deniedFrame],
  "video,audio":[video("/playing.mp4",{
    querySelectorAll(name) {
      return name === "source[src]" ? [node("source",{type:"application/vnd.apple.mpegurl",src:"/from-source"})] : [];
    }
  }), blob],
  "meta[content]":[node("meta",{property:"og:video",content:"/trailer.webm"}),
    node("meta",{name:"twitter:player:stream",content:"/audio.mp3"}),node("meta",{name:"anything",content:"/ignore.mov"})],
  "a[href]":[node("a",{href:"/pack.zip"}),node("a",{href:"/captcha/index.js"}),node("a",{href:"data:video/mp4,abc"})]
},[...streams,...["/manifest.mpd","/init.mp4","/segment-1.mp4","/fragment12.m4s","/part1.ts",
         "/adserver/movie.mp4","/captcha/index.js","/beacon/stats.mp4","http://localhost/secret.mp4",
         "http://127.0.0.1/media.m3u8","/foo?format=mp4","/playing.mp4"].map(name=>({name,initiatorType:"fetch"}))]);
const snapshot = run(input);
assert.equal(snapshot.hasVideo,true);
assert.equal(snapshot.blobOnly,false);
assert.equal(snapshot.items.length,8);
const playlists = run(fixture({
  "video,audio":[video("/playing.mp4"),blob],
  "a[href]":[node("a",{href:"/declared",type:"application/x-mpegurl","data-hls-playlist-type":"master"}),
             node("a",{href:"/child.m3u8","data-playlist-type":"variant"})]
},[
  {name:"/vod/master.M3U8?s=1%2F2#fragment",initiatorType:"fetch",encodedBodySize:400},
  {name:"/stream",initiatorType:"xmlhttprequest",mimeType:"application/x-MpegURL",encodedBodySize:90},
  {name:"/live?p=A%2F%2B+%3D&n=2",initiatorType:"fetch",contentType:"application/vnd.apple.mpegurl; charset=UTF-8"},
  {name:"/clip.m4s?q=1",initiatorType:"video",mimeType:"application/x-mpegURL"},
  {name:"/clip.ts",initiatorType:"fetch",mimeType:"application/x-mpegURL"},
  {name:"/adservice/playlist.m3u8",initiatorType:"fetch"},
  {name:"/challenge?url=test.m3u8",initiatorType:"fetch"},
  {name:"/telemetry/master.m3u8",initiatorType:"fetch"},
]));
assert.equal(playlists.items.length,6);
process.stdout.write(JSON.stringify(process.argv.includes("--playlists") ? playlists : snapshot));
