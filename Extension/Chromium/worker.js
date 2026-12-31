// Chromium runs this as a classic service worker. Firefox preloads core.js.
if (typeof importScripts === 'function') importScripts('core.js');

(() => {
  'use strict';
  const {api, prefs, clean, resource, exclusions, native, media, merge, uri, deliver} = TF;
  const session = api.storage.session;
  const http = {urls:['http://*/*','https://*/*']};
  const key = id => 'tab:'+id;
  const cache = new Map();
  const serial = (id, f) => {
    const task = (cache.get(id) || Promise.resolve()).then(f).catch(()=>{});
    cache.set(id,task);
    task.finally(()=>{ if(cache.get(id)===task) cache.delete(id); });
    return task;
  };
  const records = async id => (await session.get(key(id)))[key(id)] || [];
  const sameFrame = (items,frameId=0)=>items.filter(x=>(x.frameId??0)===frameId);
  // Read the source document only for an explicit selection. A context-menu
  // click may target a frame whose title is just the player vendor's name.
  async function sourceTitle(tab,page) {
    const title=(!tab.url || clean(tab.url)===clean(page)) ? TF.cleanTitle(tab.title) : '';
    if (title && !TF.workURL(page)) return title;
    try {
      const result=await api.tabs.sendMessage(tab.id,{action:'title'},{frameId:0});
      if (result?.page===clean(page) && result.title) return result.title;
    } catch {}
    return title;
  }
  // Bind the new results page to the tab the user clicked in. The opaque
  // key in its URL contains no browsing history or signed media links.
  async function results(tab, automatic) {
    if (!Number.isInteger(tab?.id) || tab.id<0) return;
    const nonce=crypto.randomUUID(), key='launch:'+nonce;
    const canonical=!tab.incognito && TF.workURL(tab.url);
    const launch={source:tab.id, at:Date.now(), work:automatic && canonical || ''};
    if (canonical) launch.workTitle={work:canonical,title:TF.cleanTitle(tab.title)};
    await session.set({[key]:launch});
    try {
      await api.tabs.create({active:true,windowId:tab.windowId,openerTabId:tab.id,
        url:api.runtime.getURL('popup.html')+'?scan='+nonce});
    } catch {await session.remove(key);}
  }
  api.action.onClicked.addListener(tab=>results(tab,true));
  // Playback and network callbacks never submit downloads.
  async function badge(tabId,count) {
    await api.action.setBadgeText({tabId,text:count?String(count):''});
  }
  function reset(tabId, closed=false) {
    if (tabId < 0) return;
    serial(tabId,async()=>{
      await session.remove(key(tabId));
      if (!closed) await badge(tabId,0);
    });
  }
  api.tabs.onRemoved.addListener(id=>{
    reset(id,true);
    return session.remove('viewer:'+id);
  });
  api.webRequest.onHeadersReceived.addListener(d=>{
    if (d.tabId < 0 || d.method !== 'GET' || d.statusCode<200 || d.statusCode>=300) return;
    const header = k => d.responseHeaders?.find(h=>h.name.toLowerCase()===k)?.value || '';
    const mime=header('content-type');
    // Attachment links can report a main_frame request without replacing the
    // document. Keep that tab's captures until an actual page is served.
    if (d.type==='main_frame' && d.statusCode!==204 && !/^attachment\b/i.test(header('content-disposition')) &&
        /^(text\/|application\/(xhtml|xml|pdf))/i.test(mime)) reset(d.tabId);
    if (/^(text\/html|application\/(json|javascript))/i.test(mime)) return;
    const size = Number(header('content-range').split('/').at(-1) || header('content-length'));
    const item = resource(d.url,{mime,size});
    if (!item || !media(item.kind)) return;
    item.frameId=d.frameId??0;
    item.seenAt=d.timeStamp || Date.now();
    serial(d.tabId,async()=>{
      const settings = await api.storage.local.get(prefs);
      if (exclusions(settings,d.documentUrl || d.initiator)(item)) return;
      const previous = await records(d.tabId);
      if (previous.some(x=>x.url===item.url && x.frameId===item.frameId && x.size>=item.size && x.kind===item.kind)) return;
      // Bounded, ephemeral storage only. Never record headers, cookies or credentials.
      const items = merge(previous,[item]).slice(-80);
      while (JSON.stringify(items).length>160*1024) items.shift();
      await session.set({[key(d.tabId)]:items});
      await api.action.setBadgeBackgroundColor({tabId:d.tabId,color:'#087F76'});
      await badge(d.tabId,items.length);
    });
  },{...http,types:['main_frame','sub_frame','media','xmlhttprequest','other']},['responseHeaders']);

  const menus = api.contextMenus || api.menus;
  api.runtime.onInstalled.addListener(async()=>{
    await menus.removeAll();
    menus.create({id:'tf-send',title:'使用ABC下载',contexts:['link','image','video','audio'],targetUrlPatterns:http.urls});
    menus.create({id:'tf-list',title:'查看媒体列表和设置',contexts:['action']});
  });
  menus.onClicked.addListener(async(info,tab)=>{
    if (info.menuItemId==='tf-list' && tab?.id!=null) {
      return results(tab,false);
    }
    if (info.menuItemId!=='tf-send' || !tab?.id) return;
    const hint=media(info.mediaType) ? info.mediaType : 'file';
    const raw = resource(hint==='file' ? info.linkUrl || info.srcUrl : info.srcUrl,{hint});
    let item = raw && (sameFrame(await records(tab.id),info.frameId).find(x=>x.url===raw.url) || raw);
    if (!item) return;
    const page=info.pageUrl || tab.url;
    const settings=await api.storage.local.get(prefs);
    const blocked=exclusions(settings,page)(item);
    if (!blocked) {
      if (media(item.kind)) item=TF.namedMedia(item,page,await sourceTitle(tab,page));
      try { if ((await deliver([item],page,settings.quick)).ok) return; } catch {}
    }
    // Explicit second click for the OS protocol when the native host isn't installed.
    try {
      await api.tabs.sendMessage(tab.id,{action:'context',item,blocked}, {frameId:info.frameId || 0});
    } catch {
      if (blocked) return;
      const nonce = crypto.randomUUID();
      await session.set({['one:'+nonce]:{item,page:clean(page)?new URL(page).origin:''}});
      await api.tabs.create({url:api.runtime.getURL('popup.html')+'#'+nonce});
    }
  });

  const skipped = new Map();
  const expiration = () => { for(const [k,t] of skipped) if (t<Date.now()) skipped.delete(k); };
  api.runtime.onMessage.addListener((msg,sender,reply)=>{
    if (sender.id !== api.runtime.id || !sender.tab) return;
    if (msg.action==='bypass') {
      expiration();
      if (clean(msg.url)) skipped.set(clean(msg.url), Date.now()+20000);
      return;
    }
    if (msg.action==='list') {
      records(sender.tab.id).then(items=>reply(sameFrame(items,sender.frameId))).catch(()=>reply([]));
      return true;
    }
    if (msg.action==='send' || msg.action==='pick') {
      let item = resource(msg.url,{hint:media(msg.kind)?msg.kind:'file'});
      if (!item) { reply({ok:false,error:'无效链接'}); return; }
      (async()=>{
        const settings=await api.storage.local.get(prefs);
        if (exclusions(settings,sender.tab.url)(item) || exclusions(settings,sender.url)(item)) {
          return {ok:false,error:'已按排除规则跳过'};
        }
        if (msg.kind==='hls' && media(item.kind)) item.kind='hls';
        if (media(item.kind)) {
          const top=sender.tab.url;
          const topTitle=(!sender.frameId && TF.workURL(top) && TF.cleanTitle(msg.title)) ||
            TF.cleanTitle(sender.tab.title) || (sender.frameId && await sourceTitle(sender.tab,top));
          item=TF.namedMedia({...item,title:msg.title},top,topTitle);
        }
        return deliver([item],sender.tab.url || sender.url,msg.action==='pick' && settings.quick);
      })().then(reply).catch(e=>reply({ok:false,error:e.message}));
      return true;
    }
  });

  // Browser-level handoff is opt-in. Pause only after the bridge answers.
  // The native dialog can be dismissed, so never silently cancel the original.
  const pending = id => 'held:'+id;
  async function handoff(d) {
    if (d.byExtensionId || d.incognito || d.state !== 'in_progress' || d.paused ||
        (d.danger && !['safe','accepted','allowlistedByPolicy'].includes(d.danger))) return;
    const settings = await api.storage.local.get(prefs);
    if (!settings.downloads) return;
    const item = resource(d.finalUrl || d.url, {hint:'file',name:d.filename?.split('/').at(-1),mime:d.mime});
    if (!item || exclusions(settings,d.referrer)(item) || exclusions(settings)(resource(d.url,{hint:'file'}))) return;
    expiration();
    if (skipped.has(clean(d.url)) || skipped.has(item.url)) return;
    if (!(await native('ping')).ok) return;
    let paused=false;
    try {
      const [current] = await api.downloads.search({id:d.id});
      if (!current || current.state!=='in_progress' || current.paused) return;
      const message=uri([item],d.referrer);
      await api.downloads.pause(d.id);
      paused=true;
      await session.set({[pending(d.id)]:{id:d.id,name:item.name}});
      if ((await native('add',message)).ok) return;
    } catch {}
    // App declined or disappeared. Leave the browser transfer in progress.
    if (paused) {
      try { await api.downloads.resume(d.id); await session.remove(pending(d.id)); } catch {}
    }
  }
  function registerDownloads() {
    const downloads = api.downloads;
    if (!downloads?.onCreated || downloads.onCreated.hasListener(handoff)) return;
    downloads.onCreated.addListener(handoff);
    downloads.onChanged.addListener(d=>{
      if (d.paused?.current===false || (d.state && d.state.current!=='in_progress')) session.remove(pending(d.id));
    });
    downloads.onErased.addListener(id=>{session.remove(pending(id));});
  }
  registerDownloads();
  api.permissions.onAdded.addListener(added=>{
    if (added.permissions?.includes('downloads')) {
      registerDownloads();
      // Some browsers dismiss the popup while granting this optional permission.
      api.storage.local.set({downloads:true});
    }
  });
  api.permissions.onRemoved.addListener(removed=>{
    if (removed.permissions?.includes('downloads')) api.storage.local.set({downloads:false});
  });
})();
