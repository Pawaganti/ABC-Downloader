(() => {
  'use strict';
  const {api,prefs,clean,names,media,merge,uri,exclusions,native,deliver,quickMedia,videoItem,workURL,primary} = TF;
  const $ = id=>document.getElementById(id);
  let options={...prefs}, view='media', page='', tabId=-1, dom=[], network=[], items=[], shown=[], skipped=0;
  let connection=null, scanned=false, messageTimer, searchTimer;
  let snapshot=null, work='', tabURL='', title='', videos=[], autoChecked=false;
  const selected=new Set();
  const launchKey=new URL(location.href).searchParams.get('scan');
  if (launchKey) document.body.classList.add('analysis');
  let workTitle=null, bound=null, openingWork='', expired=false;
  // Only a fresh toolbar action can open a native work selector. Reloads
  // of the results tab retain the source, but never repeat that action.
  async function bindSource() {
    const viewer=await api.tabs.getCurrent();
    if (!viewer || !/^[a-f0-9-]{36}$/.test(launchKey)) return false;
    const key='launch:'+launchKey, saved='viewer:'+viewer.id;
    const launch=(await api.storage.session.get(key))[key];
    if (launch) {
      await api.storage.session.remove(key);
      if (Date.now()-launch.at>30000 || launch.source===viewer.id ||
          (viewer.openerTabId!=null && viewer.openerTabId!==launch.source)) return false;
      bound=launch.source;
      openingWork=launch.work;
      workTitle=launch.workTitle;
      await api.storage.session.set({[saved]:{source:bound,key,workTitle}});
    } else {
      const binding=(await api.storage.session.get(saved))[saved];
      if (binding?.key!==key) return false;
      bound=binding.source;
      workTitle=binding.workTitle;
    }
    return Number.isInteger(bound);
  }
  function sourceLost() {
    expired=true;autoChecked=true;
    tabId=-1;page=work=title='';dom=[];network=[];snapshot=null;selected.clear();
    populate();
    $('emptyTitle').textContent='原网页已关闭或切换';
    $('emptyBody').textContent='请在想下载的网页上重新点ABC下载图标。';
    $('backToSource').hidden=$('switchLinks').hidden=true;
    $('rescan').disabled=true;
    $('sourceTitle').textContent='网页解析';
  }
  async function sourceTab() {
    if (launchKey) return bound===null?null:api.tabs.get(bound);
    return (await api.tabs.query({active:true,currentWindow:true}))[0];
  }

  function notify(text) {
    clearTimeout(messageTimer);
    $('notice').textContent=text;
    $('notice').hidden=false;
    messageTimer=setTimeout(()=>{$('notice').hidden=true;},3400);
  }
  async function check() {
    connection=await native('ping');
    const ok=!!connection.ok;
    $('bridge').classList.toggle('ok',ok);
    $('bridge').querySelector('span').textContent=ok ? (connection.running?'已连接':'可唤醒') : '协议模式';
    $('connection').textContent= ok ?
      (connection.running ? '本机连接正常，ABC下载正在运行。' : '本机连接正常。发送链接时将打开ABC下载。') :
      '请在ABC下载左下角点拼图，选择「准备浏览器扩展」。详细步骤见上方「安装说明」。';
    return ok;
  }
  async function copy(data) {
    try {
      await navigator.clipboard.writeText(data.map(x=>x.url).join('\n'));
      notify('已复制 '+data.length+' 条链接');
    } catch {notify('浏览器未允许复制，请确认扩展窗口处于前台');}
  }
  let sending=false;
  async function open(event,data) {
    if (!event.isTrusted || sending || !data.length) return;
    sending=true;
    try {
      if (expired || (!location.hash && !await sameTab())) {sourceLost();return;}
      if (work && data.some(x=>quickMedia(x) && !TF.cleanTitle(x.title))) {
        // Retry once on selection if the site was still hydrating on first scan.
        const source=await sourceTab();
        let info;
        try {info=await api.tabs.sendMessage(tabId,{action:'title'},{frameId:0});} catch {}
        if (source?.url!==tabURL || (info?.page && info.page!==page) || !await sameTab()) {sourceLost();return;}
        const fresh=TF.cleanTitle(info?.title) || TF.cleanTitle(source.title);
        data=data.map(item=>TF.namedMedia(item,page,fresh));
        if (data.some(x=>quickMedia(x) && !TF.cleanTitle(x.title))) {
          notify('尚未读到作品名，请等原网页加载完成后重新检测，或点「应用内解析」。');
          return;
        }
      }
      let target;
      try {target=uri(data,page);} catch(e) {notify(e.message);return;}
      if (!connection || connection.ok) {
        const result=await deliver(data,page,options.quick);
        if (result.ok) {notify(result.quick?'已发给ABC下载':'已发送，请在ABC下载中确认');return;}
        check();
        if (result.error) {notify(result.error);return;}
      }
      if (target.length>8000) {notify('协议链接过长，请分批发送、复制或更新本机连接');return;}
      notify('请允许打开ABC下载。如无响应，可复制链接');
      location.assign(target);
    } catch {notify('发送失败，请刷新后再试');}
    finally {sending=false;}
  }
  const selection=()=>shown.filter(x=>selected.has(x.url));
  function update() {
    const current=selection(), count=current.length;
    $('all').checked=count>0 && count===shown.length;
    $('all').indeterminate=count>0 && count<shown.length;
    $('summary').textContent=(count?'已选 '+count+' / '+shown.length:'已找到 '+shown.length+' 条'+(view==='media'?'媒体':'链接'))+(skipped?' · 已跳过 '+skipped:'');
    $('copy').disabled=$('send').disabled=!count;
    const quick=options.quick && count===1 && quickMedia(current[0]);
    $('send').querySelector('span').textContent=quick?'一键下载':count?'发送到ABC下载（'+count+'）':'发送到ABC下载';
  }
  function size(bytes) {
    const units=['B','KB','MB','GB','TB'];
    const i=Math.min(4,Math.floor(Math.log(Math.max(bytes,1))/Math.log(1024)));
    return +(bytes/(1024**i)).toFixed(1)+' '+units[i];
  }
  const inMedia=x=>work ? videos.includes(x) : media(x.kind);
  function render() {
    const query=$('query').value.trim().toLowerCase();
    const filter=$('filter').value;
    const resources=items.filter(i=>view==='links'||inMedia(i));
    shown=resources.filter(i=>(!filter || filter===i.kind || (filter==='files'&&i.kind!=='page')) &&
      (!query || (i.url+' '+i.name+' '+(i.title || '')).toLowerCase().includes(query)));
    $('tools').hidden=!resources.length;
    $('selectBar').hidden=$('list').hidden=!shown.length;
    $('empty').hidden=$('switchLinks').hidden=!!shown.length;
    if (!shown.length) {
      if (resources.length) {
        $('emptyTitle').textContent='没有匹配项';
        $('emptyBody').textContent='试试其他关键词或文件类型。';
        $('switchLinks').textContent='清除筛选';
      } else {
        $('emptyTitle').textContent=skipped?'已跳过 '+skipped+' 项':view==='media'?'尚未发现媒体':'尚未发现链接';
        $('emptyBody').textContent=skipped?'你可以在扩展设置中查看排除规则。':!scanned?'请打开普通网页并刷新。浏览器内部页面不允许扩展扫描。':
          view==='media'?'点「返回原网页」播放几秒，切回此页会自动更新。':'网页加载完成后再试一次。';
        $('switchLinks').textContent=view==='media'?'查看全部链接':'重新扫描';
      }
    }
    const fragment=document.createDocumentFragment();
    const counts=new Map(),ordinals=new Map();
    for (const {title} of shown) if (title) counts.set(title,(counts.get(title)||0)+1);
    for (const item of shown) {
      const row=$('row').content.firstElementChild.cloneNode(true);
      const box=row.querySelector('input');
      box.checked=selected.has(item.url);
      box.onchange=()=>{if(box.checked)selected.add(item.url);else selected.delete(item.url);update();};
      const url=new URL(item.url);
      const name=item.title || item.name;
      row.querySelector('strong').textContent=name;
      const details=row.querySelector('.details');
      details.title=url.host+url.pathname;
      details.onclick=e=>open(e,[item]);
      box.setAttribute('aria-label','选择 '+name);
      row.querySelector('b').textContent=item.kind==='hls'?'M3U8 → MP4':names[item.kind];
      const length=item.seconds ? Math.floor(item.seconds/60)+':'+String(item.seconds%60).padStart(2,'0') : '';
      const ordinal=(ordinals.get(name)||0)+1;
      ordinals.set(name,ordinal);
      row.querySelector('small').textContent=[
        counts.get(name)>1?'来源 '+ordinal:'',item.player?'网页播放器':'',TF.resolution(item),length,
        item.size && item.kind!=='hls'?size(item.size):'',url.host
      ].filter(Boolean).join('  ·  ');
      row.querySelector('.copyOne').onclick=()=>copy([item]);
      const download=row.querySelector('.sendOne');
      download.onclick=e=>open(e,[item]);
      if (options.quick && quickMedia(item)) {
        download.title='一键下载';
        download.setAttribute('aria-label','一键下载 '+name);
        details.setAttribute('aria-label','下载 '+name);
      } else {
        download.querySelector('span').textContent='发送';
        details.setAttribute('aria-label','发送 '+name);
      }
      fragment.append(row);
    }
    const scroll=$('list').scrollTop;
    $('list').replaceChildren(fragment);
    $('list').scrollTop=scroll;
    update();
  }
  function populate(keepFilter=false) {
    const recent=network.filter(x=>!Number.isFinite(snapshot?.since) || x.seenAt>=snapshot.since);
    const blocked=exclusions(options,page), combined=merge(recent,dom);
    $('pageMedia').disabled=!page || blocked({url:page}) || !!(work && blocked({url:work})) || !!location.hash;
    items=combined.filter(x=>!blocked(x));
    skipped=combined.length-items.length;
    // Reward a current or paused player without ever starting a download.
    const featured=primary(snapshot?.player,recent.filter(x=>!x.frameId));
    items=items.map(x=>{
      const item=TF.namedMedia(x,page,title);
      if (item.url!==featured?.url) return item;
      return {...item,player:true,resolution:item.resolution || snapshot.player.resolution,
        seconds:item.seconds || snapshot.player.seconds};
    });
    const rank=x=>videoItem(x)?(x.url===featured?.url?0:1):2;
    items.sort((a,b)=>rank(a)-rank(b));
    videos=items.filter(x=>videoItem(x) && x.url!==page &&
      (x.player || x.url===featured?.url || recent.some(y=>y.url===x.url)));
    const n=items.filter(inMedia).length;
    $('pageMedia').textContent=work?'应用内解析':'解析网页';
    $('pageMedia').title=work?'在ABC下载中显示新片场的可选视频':'用 yt-dlp 尝试解析其他视频';
    $('media').querySelector('b').textContent=n;
    $('links').querySelector('b').textContent=items.length;
    for (const k of ['media','links']) $(k).setAttribute('aria-pressed',String(k===view));
    const last=keepFilter?$('filter').value:'';
    const counts=items.filter(i=>view==='links'||inMedia(i)).reduce((a,x)=>{a[x.kind]=(a[x.kind]||0)+1;return a;},{});
    const list=[new Option('全部类型','')];
    if (view==='links' && counts.page && counts.page<items.length) list.push(new Option('仅文件','files'));
    for (const [kind,name] of Object.entries(names)) if (counts[kind]) list.push(new Option(name+' · '+counts[kind],kind));
    $('filter').replaceChildren(...list);
    if(list.some(o=>o.value===last)) $('filter').value=last;
    render();
  }

  async function pending() {
    const el=$('pauses');
    el.replaceChildren(); el.hidden=true;
    if (!api.downloads || !(await api.permissions.contains({permissions:['downloads']}))) return;
    const records=await api.storage.session.get(null);
    for(const [key,task] of Object.entries(records)) {
      if(!key.startsWith('held:')) continue;
      const [current]=await api.downloads.search({id:task.id});
      if (!current?.paused || current.state!=='in_progress') {await api.storage.session.remove(key);continue;}
      const row=document.createElement('div'), text=document.createElement('span');
      text.textContent='浏览器暂停中 · '+task.name;
      text.title=task.name; row.append(text);
      for(const [k,title] of [['resume','继续原下载'],['cancel','取消原下载']]) {
        const button=document.createElement('button');
        button.textContent=title;
        button.onclick=async()=>{
          if(k==='cancel' && !confirm('仅取消浏览器中的原下载任务？请先确认ABC下载已收到该任务。')) return;
          try {
            const [latest]=await api.downloads.search({id:task.id});
            if (latest?.paused && latest.state==='in_progress') await api.downloads[k](task.id);
            await api.storage.session.remove(key);
          } catch { notify('请在浏览器下载列表中处理原任务'); }
          pending();
        };
        row.append(button);
      }
      el.append(row); el.hidden=false;
    }
  }

  async function sameTab() {
    try {
      const tab=await sourceTab();
      return !expired && tab?.id===tabId && tab.url===tabURL;
    } catch {return false;}
  }
  async function showWorkResults(connected) {
    if (autoChecked || !work || work!==openingWork || location.hash || videos.length ||
        !$('preferences').hidden || $('pageMedia').disabled || !options.quick) return;
    if (!await connected || !await sameTab() || autoChecked || videos.length || sending ||
        !$('preferences').hidden || view!=='media' || document.visibilityState==='hidden') return;
    autoChecked=true;
    const blocked=exclusions(options,page);
    if (blocked({url:work}) || (snapshot?.player?.direct && blocked(snapshot.player.direct))) return;
    $('emptyTitle').textContent='正在应用内解析…';
    $('emptyBody').textContent='稍后请在ABC下载里选择想下载的视频。';
    // page=1 asks only for a results screen in the app. Never send any
    // media, never fall back to an automatic add or custom protocol.
    const result=await native('quick',uri([{url:work,kind:'workCapture'}],page));
    if (!videos.length) {
      $('emptyTitle').textContent=result.ok?'请在ABC下载中选择视频':'尚未发现视频';
      $('emptyBody').textContent=result.ok?'已打开作品页，选择视频后才会下载。':'请播放几秒，再点右上角刷新，或选择「应用内解析」。';
      if (!$('empty').hidden) return;
      notify($('emptyTitle').textContent);
    }
  }
  async function scan(initial=false) {
    if (expired) return;
    $('rescan').disabled=true;
    $('summary').textContent='正在解析…';
    const connected=check();
    pending().catch(()=>{});
    try {
      const nonce=location.hash.slice(1);
      if (nonce) {
        const key='one:'+nonce, one=(await api.storage.session.get(key))[key];
        if (one) {
          dom=[one.item]; page=one.page; scanned=true;
          selected.add(one.item.url);
          await api.storage.session.remove(key);
        }
      } else {
        const tab=await sourceTab().catch(()=>null);
        if (!tab || expired || (launchKey && tabId>=0 && tab.url!==tabURL)) {sourceLost();return;}
        page=clean(tab.url);tabId=tab.id;tabURL=tab.url;work=workURL(page);
        if(tab.incognito) autoChecked=true;
        const key='tab:'+tabId;
        network=(await api.storage.session.get(key))[key]||[];
        try {snapshot=await api.tabs.sendMessage(tabId,{action:'scan'},{frameId:0});}
        catch {snapshot=null;}
        if ((snapshot?.page && snapshot.page!==page) || !await sameTab()) {
          sourceLost();return;
        }
        if (workTitle?.work && workTitle.work!==work) {sourceLost();return;}
        const live=TF.cleanTitle(snapshot?.title), heading=TF.cleanTitle(snapshot?.heading);
        const choices=[TF.cleanTitle(tab.title),live,work && TF.cleanTitle(workTitle?.title)];
        title=(work && heading && (choices.find(t=>t && t.includes(heading)) || heading)) ||
          choices.find(Boolean) || '';
        if (work && title && !tab.incognito && launchKey && workTitle?.title!==title) {
          workTitle={work,title};
          const viewer=await api.tabs.getCurrent();
          if (viewer) await api.storage.session.set({['viewer:'+viewer.id]:{source:bound,key:'launch:'+launchKey,workTitle}});
        }
        if (launchKey) {
          $('sourceTitle').textContent=title || (page?new URL(page).host:'网页解析');
          $('backToSource').hidden=false;
          document.title='网页解析 · '+$('sourceTitle').textContent;
        }
        dom=snapshot?.items||[];
        scanned=!!snapshot;
      }
      $('site').textContent=page?new URL(page).host:'ABC';
      populate(true);
      if (initial) await showWorkResults(connected);
    } catch { notify('请重新打开当前网页，再试一次'); }
    finally { $('rescan').disabled=expired; }
  }
  function settings(show) {
    $('settings').setAttribute('aria-pressed',String(show));
    $('browser').hidden=show;
    $('preferences').hidden=!show;
    if(show) {autoChecked=true;check();} else {if(expired) sourceLost();else populate(true);pending().catch(()=>{});}
  }
  async function change(id,value) {
    options[id]=value;
    await api.storage.local.set({[id]:value});
  }
  async function start() {
    options=await api.storage.local.get(prefs);
    for(const id of Object.keys(prefs)) {
      const field=$(id);
      if(typeof prefs[id]==='boolean') field.checked=options[id];
      else field.value=options[id];
      if(id!=='downloads') field.oninput=()=>change(id,field.type==='checkbox'?field.checked:field.value);
    }
    $('downloads').onchange=async e=>{
      const field=e.target;
      if (!field.checked) {await change('downloads',false);return;}
      if (!connection?.ok) {field.checked=false;notify('请先在ABC下载里点「准备浏览器扩展」');return;}
      let granted=false;
      try {granted=await api.permissions.request({permissions:['downloads']});} catch {}
      field.checked=granted;
      await change('downloads',granted);
      if (!granted) notify('未获得下载权限，保留浏览器原有下载方式');
    };
    $('bridge').onclick=()=>settings(true);
    $('settings').onclick=()=>settings($('preferences').hidden);
    $('done').onclick=()=>settings(false);
    $('rescan').onclick=()=>{settings(false);scan();};
    $('copy').onclick=()=>copy(selection());
    $('send').onclick=e=>open(e,selection());
    $('pageMedia').onclick=e=>open(e,[work?{url:work,kind:'workCapture'}:{url:page,kind:'pageMedia'}]);
    $('query').oninput=()=>{clearTimeout(searchTimer);searchTimer=setTimeout(render,95);};
    $('filter').onchange=render;
    $('all').onchange=()=>{
      for(const item of shown) {
        if($('all').checked)selected.add(item.url);else selected.delete(item.url);
      }
      render();
    };
    for(const k of ['media','links']) $(k).onclick=()=>{
      view=k;selected.clear();$('query').value='';$('list').scrollTop=0;populate();
    };
    $('switchLinks').onclick=()=>{
      if(!$('tools').hidden) { $('filter').value='';$('query').value='';render(); }
      else if(view==='media') $('links').click();
      else scan();
    };
    api.storage.onChanged.addListener((changes,area)=>{
      if(area!=='session' || expired) return;
      const change=changes['tab:'+tabId];
      if(change) {network=change.newValue||[];populate(true);}
      if(Object.keys(changes).some(k=>k.startsWith('held:'))) pending().catch(()=>{});
    });
    if (launchKey) {
      if (!await bindSource()) {sourceLost();return;}
      $('backToSource').onclick=async()=>{
        if (!await sameTab()) {sourceLost();return;}
        try {await api.tabs.update(bound,{active:true});} catch {sourceLost();}
      };
      api.tabs.onRemoved.addListener(id=>{if(id===bound) sourceLost();});
      document.addEventListener('visibilitychange',()=>{
        if (!document.hidden && !$('rescan').disabled && $('preferences').hidden) scan();
      });
    }
    await scan(true);
  }
  start().catch(()=>notify('未能初始化扩展，请重新加载'));
})();
