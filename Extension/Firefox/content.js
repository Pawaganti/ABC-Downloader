(() => {
  'use strict';
  const {api, prefs, resource, media, exclusions, uri, merge, clean, primary, cleanTitle, namedMedia} = TF;
  let options={...prefs}, blocked=exclusions(options,location.href);
  const configure = async () => {
    options=await api.storage.local.get(prefs);
    blocked=exclusions(options,location.href);
    if (!options.overlay) hide();
  };
  configure().catch(()=>{});
  api.storage.onChanged.addListener((_,area)=>{if(area==='local') configure().catch(()=>{});});

  function pageTitle() {
    const heading=cleanTitle(document.querySelector('h1')?.textContent);
    const full=cleanTitle(document.title), og=cleanTitle(document.querySelector('meta[property="og:title"]')?.content);
    if (TF.workURL(location.href) && heading) return [full,og].find(t=>t.includes(heading)) || heading;
    return full || heading || og;
  }
  function metadata(el) {
    const info={};
    if (el.videoWidth && el.videoHeight) info.resolution=el.videoWidth+'×'+el.videoHeight;
    if (Number.isFinite(el.duration) && el.duration>0) info.seconds=Math.round(el.duration);
    return info;
  }

  function source(el) {
    const candidate=el.currentSrc || (el.getAttribute('src')?.trim() && el.src);
    const hint=el.localName==='audio' ? 'audio' : 'video';
    // Don't fall back from a blob to hidden or unused <source> alternatives.
    if (candidate) return resource(candidate,{hint});
    for (const child of el.querySelectorAll('source[src]')) {
      if (!child.getAttribute('src')?.trim()) continue;
      const item=resource(child.src,{mime:child.type,hint});
      if (item) return item;
    }
    return null;
  }
  function fromLink(a,includePages=false) {
    if (a.getAttribute('href')?.trim().startsWith('#')) return null;
    return resource(a.href,{name:a.getAttribute('download') || '',
      hint:a.hasAttribute('download') ? 'file' : (includePages ? 'page' : '')});
  }
  function scan() {
    const items=[];
    for (const node of document.querySelectorAll('video,audio')) {
      const current=source(node);
      if (current) Object.assign(current,metadata(node));
      items.push(current);
      for (const s of node.querySelectorAll('source[src]')) {
        if (s.getAttribute('src')?.trim()) items.push(resource(s.src,{mime:s.type,hint:node.localName}));
      }
    }
    const sources=merge([],items);
    for (const source of sources) source.player=true;
    for (const link of document.querySelectorAll('a[href],area[href]')) {
      if (items.length >= 1800) break;
      items.push(fromLink(link,true));
    }
    for (const img of document.images) {
      if (items.length >= 2400) break;
      if (img.naturalWidth > 0 && img.naturalWidth <= 3) continue;
      items.push(resource(img.currentSrc || img.src,{hint:'image'}));
    }
    return merge(items,sources).slice(0,1200);
  }

  function describe(el) {
    return {kind:el.localName, direct:source(el), blob:(el.currentSrc || el.src || '').startsWith('blob:'),...metadata(el)};
  }
  const initialPage=location.href;
  const currentSince=()=>location.href===initialPage ? performance.timeOrigin : null;
  // The current player is a ranking hint, never an implicit download.
  function playing() {
    if (exclusions(options,location.href)({url:location.href})) return null;
    const visible=[...document.querySelectorAll('video')].filter(el=>{
      if (!el.currentSrc || el.readyState<1) return false;
      const r=el.getBoundingClientRect(), style=getComputedStyle(el);
      return r.width>=155 && r.height>=80 && r.bottom>0 && r.top<innerHeight &&
        r.right>0 && r.left<innerWidth && style.visibility==='visible' && Number(style.opacity)>0;
    });
    const active=visible.filter(el=>!el.paused && !el.ended && el.readyState>=2);
    const candidates=active.length ? active : visible;
    if (candidates.length!==1) return null;
    const origin=clean(location.href) && location.origin;
    return origin ? {...describe(candidates[0]),origin} : null;
  }
  let box, shadow, player, hovering=false, dismissed=new WeakSet();
  function hide() {
    box?.remove();
    box=shadow=player=null;
    hovering=false;
  }
  function host(el=null) {
    hide();
    player=el;
    box=document.createElement('div');
    box.style.cssText='all:initial!important;position:fixed!important;z-index:2147483647!important;display:block!important;pointer-events:auto!important;max-width:calc(100vw - 20px)!important;';
    shadow=box.attachShadow({mode:'closed'});
    const style=document.createElement('style');
    style.textContent=':host{color-scheme:light}section{display:flex;align-items:center;gap:2px;padding:3px;border-radius:11px;background:#092238f5;box-shadow:0 3px 17px #00132232;max-width:350px;font:13px/1.6 -apple-system,BlinkMacSystemFont,sans-serif;color:white}button,a{display:block;min-width:26px;padding:5px 8px;white-space:nowrap;text-align:left;overflow:hidden;text-overflow:ellipsis;font:inherit;color:inherit;box-sizing:border-box;border-radius:8px;background:none;text-decoration:none;cursor:pointer;border:none}button:hover,a:hover{background:#087F76}strong{padding:4px 9px;font-weight:550}span{display:grid;min-width:0;max-height:215px;overflow-y:auto}';
    const area=document.createElement('section');
    shadow.append(style,area);
    box.addEventListener('pointerenter',()=>{hovering=true;});
    box.addEventListener('pointerleave',()=>{hovering=false;});
    document.documentElement.append(box);
    position();
    return area;
  }
  function position() {
    if (!box) return;
    const r=player?.getBoundingClientRect();
    if (r && (!player.isConnected || r.bottom<30 || r.right<90 || r.top>innerHeight-30)) {hide();return;}
    const left=r?Math.min(innerWidth-12,r.right-10):innerWidth-20;
    box.style.setProperty('right',Math.max(8,innerWidth-left)+'px','important');
    box.style.setProperty('top',Math.max(8,r?r.top+10:20)+'px','important');
  }
  function button(text, action) {
    const b=document.createElement('button');
    b.type='button'; b.textContent=text;
    b.addEventListener('click',e=>{
      if (!e.isTrusted) return;
      e.preventDefault();
      e.stopPropagation();
      action(b);
    });
    return b;
  }
  function close(area) {
    const b=button('×',()=>{if(player) dismissed.add(player);hide();});
    b.title='关闭本次提示';
    area.append(b);
  }
  function fallback(item, warning='') {
    const area=host();
    if (warning) {
      const text=document.createElement('strong');
      text.textContent=warning.slice(0,90);
      area.append(text);
    } else {
      const link=document.createElement('a');
      link.href=uri([item],location.href);
      link.textContent='↘ 打开ABC下载';
      link.addEventListener('click',e=>{if (!e.isTrusted) e.preventDefault();});
      area.append(link,button('复制链接',async b=>{
        try { await navigator.clipboard.writeText(item.url); b.textContent='已复制'; }
        catch { b.textContent='请在扩展中复制'; }
      }));
    }
    close(area);
  }
  async function send(item,explicit=false) {
    if (!item || blocked(item)) return;
    if (explicit) item=namedMedia(item,location.href,pageTitle());
    hide();
    try {
      const result=await api.runtime.sendMessage({action:explicit?'pick':'send',url:item.url,kind:item.kind,title:item.title});
      if (result?.ok) return;
      if (result?.error) return fallback(item,result.error);
    } catch {}
    // A visible link gives the browser a fresh user gesture for custom protocols.
    fallback(item);
  }
  api.runtime.onMessage.addListener((msg,sender,reply)=>{
    if (sender.id!==api.runtime.id) return;
    if (msg.action==='title') reply({page:clean(location.href),title:pageTitle()});
    if (msg.action==='scan') reply({
      items:scan(),player:playing(),heading:cleanTitle(document.querySelector('h1')?.textContent),page:clean(location.href),title:pageTitle(),
      // Don't auto-select requests left behind by the prior work in a SPA.
      since:currentSince()
    });
    if (msg.action==='context') {
      fallback(msg.item,msg.blocked?'已按排除规则跳过':'');
      reply(true);
    }
  });
  let bypass=false;
  const key=e=>{if(e.isTrusted && (e.key==='Delete'||e.key==='Backspace')) bypass=e.type==='keydown';};
  addEventListener('keydown',key,true);
  addEventListener('keyup',key,true);
  addEventListener('blur',()=>{bypass=false;});
  addEventListener('click',e=>{
    if (!e.isTrusted || e.defaultPrevented || e.button!==0 || e.composedPath().includes(box)) return;
    const a=e.composedPath().find(el=>['a','area'].includes(el.localName) && el.href);
    if (!a) return;
    if (bypass || e.altKey || e.metaKey || e.shiftKey || e.ctrlKey) {
      if (options.downloads && clean(a.href)) api.runtime.sendMessage({action:'bypass',url:a.href}).catch(()=>{});
      return;
    }
    if (options.mode==='off') return;
    const item=fromLink(a);
    if (!item || blocked(item) || (!media(item.kind) && options.mode!=='all')) return;
    e.preventDefault();
    e.stopImmediatePropagation();
    send(item);
  },true);

  async function choose(el) {
    if (!el.isConnected || player!==el) return;
    const current=describe(el);
    if (current.direct && blocked(current.direct)) return fallback(null,'已按排除规则跳过');
    let choices=[];
    try { choices=(await api.runtime.sendMessage({action:'list'})).filter(x=>!blocked(x)); } catch {}
    const item=primary(current,choices);
    if (item) return send(item,true);
    if (current.direct && media(current.direct.kind)) return send(current.direct);
    if (!choices.length) return fallback(null,'请先播放媒体，再点扩展查看');
    const area=host();
    const list=document.createElement('span');
    const title=pageTitle();
    for (const [i,raw] of choices.reverse().slice(0,12).entries()) {
      const item=namedMedia(raw,location.href,title);
      const b=button([TF.names[item.kind]+' '+(i+1),TF.resolution(item),item.title || item.name].filter(Boolean).join(' · '),()=>send(item,true));
      b.title=new URL(item.url).hostname;
      list.append(b);
    }
    area.append(list);
    close(area);
  }
  // Hover detection does not change the page player's DOM or playback events.
  let waiting=false;
  addEventListener('pointermove',e=>{
    if (waiting || !options.overlay || hovering || (box && !player) || !e.isTrusted) return;
    waiting=true;
    const x=e.clientX, y=e.clientY;
    requestAnimationFrame(()=>{
      waiting=false;
      if (hovering || (box && !player) || !options.overlay) return;
      let el=document.elementsFromPoint(x,y).find(v=>v.localName==='video' || v.localName==='audio');
      // Players commonly put a controls overlay above a pointer-events:none video.
      if (!el && player) {
        const r=player.getBoundingClientRect();
        if (x>=r.left && x<=r.right && y>=r.top && y<=r.bottom) el=player;
      }
      if (el===player && el) return position();
      if (!el || dismissed.has(el) || !api.runtime.id) { if (player) hide(); return; }
      const r=el.getBoundingClientRect(), item=source(el);
      if (r.width<155 || r.height<36 || blocked(item || resource(location.href,{hint:'file'}))) {
        if (player) hide();return;
      }
      const area=host(el);
      area.append(button('↓  ABC下载',()=>choose(el)));
      close(area);
    });
  },{capture:true,passive:true});
  addEventListener('scroll',()=>{if(player) position();},{capture:true,passive:true});
  addEventListener('resize',position,{passive:true});
  document.addEventListener('pointerleave',()=>{if(player)hide();});
})();
