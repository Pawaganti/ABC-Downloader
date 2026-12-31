"use strict";
const vm = require("node:vm");
const assert = require("node:assert/strict");
const script = new vm.Script(require("node:fs").readFileSync(0, "utf8"));
class HTMLMediaElement {}
class HTMLVideoElement extends HTMLMediaElement {}
class HTMLAudioElement extends HTMLMediaElement {}
const video = Object.freeze(new HTMLVideoElement());
const audio = Object.freeze(new HTMLAudioElement());

function simulate(frame = false) {
  const signals = [], timers = new Map();
  let now = 0, number = 0;
  function target() {
    const listeners = new Map();
    return {
      listeners,
      addEventListener(name, callback, options) {
        assert.equal(options.capture, true);
        assert.equal(options.passive, true);
        if (!listeners.has(name)) listeners.set(name, []);
        listeners.get(name).push(callback);
      },
      send(name, target) {
        for (const f of listeners.get(name) || []) f(Object.freeze({type:name,target}));
      }
    };
  }
  const document = target();
  document.hidden = false;
  const window = Object.assign(target(), {
    document, HTMLMediaElement,
    performance: {now: () => now},
    setTimeout(callback, delay) {
      assert(delay > 0 && delay <= 6000);
      assert.equal(timers.size,0,"no parallel refresh timers");
      timers.set(++number,{callback,at:now+delay});
      return number;
    },
    clearTimeout(handle) { timers.delete(handle); },
    webkit: {messageHandlers: {tidePlayerChanged: {postMessage(...parameters) {
      assert.deepEqual(parameters,["media"]);
      signals.push(now);
    }}}}
  });
  window.window = window;
  window.top = frame ? {} : window;
  const context = vm.createContext(window);
  script.runInContext(context);
  script.runInContext(context); // duplicate injection must be a no-op
  function advance(ms) {
    const end = now + ms;
    while (timers.size) {
      const [id, timer] = timers.entries().next().value;
      if (timer.at > end) break;
      timers.delete(id);
      now = timer.at;
      timer.callback();
    }
    now = end;
  }
  return {document,window,advance,signals,timers,context};
}

const child = simulate(true);
assert.equal(child.window.listeners.size + child.document.listeners.size,0);
const t = simulate();
for (const events of [t.document.listeners,t.window.listeners]) {
  for (const callbacks of events.values()) assert.equal(callbacks.length,1);
}
for (const name of ["loadstart","loadedmetadata","loadeddata","canplay","playing","emptied","durationchange"]) {
  const sample = simulate();
  sample.document.send(name, video);
  sample.advance(500);
  assert.deepEqual(sample.signals,[240],name);
}
t.document.send("loadstart", {});
t.document.send("playing", {});
t.document.send("timeupdate",video);
t.document.send("progress",video);
t.window.send("focus",{}); // a text field is not a window
t.advance(1000);
assert.deepEqual(t.signals,[]);
t.window.send("pageshow");
t.advance(120);
t.document.send("loadedmetadata",video);
t.document.send("playing",video);
t.advance(119);
assert.deepEqual(t.signals,[]);
t.advance(1);
assert.deepEqual(t.signals,[1240]);
t.document.send("durationchange",video);
t.advance(400);
t.document.send("emptied",video);
t.document.send("loadedmetadata",video);
t.advance(1000);
assert.deepEqual(t.signals,[1240,2640]);
for (let i = 0; i < 600; i++) {
  t.document.send("durationchange",video);
  t.advance(10);
}
assert.deepEqual(t.signals,[1240,2640,8640]);
t.document.send("playing",audio);
t.window.send("pagehide");
t.document.send("playing",video);
t.advance(5000);
assert.equal(t.signals.length,3);
t.window.send("pageshow");
t.advance(300);
assert.equal(t.signals.length,4);
t.document.send("playing",audio);
t.document.hidden = true;
t.document.send("visibilitychange");
t.advance(2000);
assert.equal(t.signals.length,4);
t.document.hidden = false;
t.document.send("visibilitychange");
t.advance(300);
assert.equal(t.signals.length,5);
t.advance(3000);
vm.runInContext('window.send("focus",window)', t.context);
t.advance(300);
assert.equal(t.signals.length,6);
for (const name of ["popstate","hashchange"]) {
  const before = t.signals.length;
  t.window.send(name);
  t.advance(1500);
  assert.equal(t.signals.length,before + 1);
}
delete t.window.webkit.messageHandlers.tidePlayerChanged;
t.document.send("playing",audio);
t.advance(2000);
assert.equal(t.timers.size,0);
console.log("PlayerEvents passed: passive listeners, signal privacy, coalescing, throttling, lifecycle and teardown.");
