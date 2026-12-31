// Shared by the content script, popup and background worker. No remote code.
(() => {
  'use strict';
  const prefs = {
    quick: true, mode: 'off', overlay: true, downloads: false, domains: '', extensions: '', patterns: ''
  };
  const types = {
    hls: 'm3u8 m3u',
    video: 'mp4 webm mkv mov m4v mpeg mpg avi 3gp ogv flv wmv',
    audio: 'mp3 m4a m4b aac flac wav aiff aif ogg oga opus wma alac',
    image: 'png jpg jpeg webp gif avif tif tiff heic heif bmp svg ico psd dng raw',
    doc: 'pdf docx doc xlsx xls pptx ppt pages numbers key csv txt md rtf epub mobi odt odp ods',
    archive: 'zip rar 7z gz tgz tbz tbz2 tar xz bz2 zst cab lz lz4',
    file: 'dmg pkg iso exe msi apk ipa deb rpm bin torrent ass vtt srt ttf otf woff woff2'
  };
  const names = {hls:'HLS',video:'视频',audio:'音频',image:'图片',doc:'文档',archive:'压缩包',file:'其他',page:'网页'};
  const extMap = new Map(Object.entries(types).flatMap(([kind, values]) => values.split(' ').map(x=>[x,kind])));
  const media = kind => ['hls','video','audio'].includes(kind);
  function clean(s) {
    if (typeof s !== 'string' || s.length > 16384) return '';
    try {
      const u = new URL(s);
      if (!/^https?:$/.test(u.protocol) || u.username || u.password || !u.hostname) return '';
      u.hash = '';
      return u.href;
    } catch { return ''; }
  }
  function basename(s) {
    const name = new URL(s).pathname.split('/').at(-1);
    try { return decodeURIComponent(name); } catch { return name; }
  }
  const ext = s => (s.match(/\.([a-z0-9]{1,12})$/i)?.[1] || '').toLowerCase();
  // Only a display name can accompany selected media. Never forward a page
  // URL as a title, or interpret a title as a path or a file extension.
  function cleanTitle(text) {
    if (typeof text!=='string') return '';
    let title=text.slice(0,2048).normalize('NFC')
      .replace(/[\p{Cc}\p{Cf}\p{Cs}\s]+/gu,' ').trim();
    if (!title || /(?:[a-z]+:\/\/|[?&][\w.-]+=)/i.test(title)) return '';
    // Keep the complete work title, including the category and site name.
    // The app normalizes colons exactly as it does for its built-in browser.
    title=title.replace(/\s+[\\/]+|[\\/]+\s+/g,' ').replace(/[\\/]+/g,'_').replace(/\s+/g,' ').replace(/^[. ]+|[. ]+$/g,'');
    while (media(extMap.get(ext(title)))) title=title.slice(0,title.lastIndexOf('.')).trimEnd();
    if (/^(?:新片场视频|媒体)(?:\s*\d{8})?(?:\s*\[[^\]]+\])?(?:\s*\(\d+\))?$|^(?:正在加载|加载中|请稍候|访问验证|安全检查|验证码|登录|安全验证|loading|just a moment)[.。…\s]*(?:[-_|]\s*新片场)?$/i.test(title)) return '';
    if (!/[\p{L}\p{N}]/u.test(title) || /^(?:新片场|安全验证|登录|captcha|untitled|a?\d{7,}|(?:index|master|playlist|chunklist|videoplayback|video|audio|stream|download|file|media|play|main)(?:[_-]?\d+p?)?)$/i.test(title)) return '';
    if (/(?:^|[-_.])(?:[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}|[a-f\d]{16,})(?:$|[-_.]| \(\d+\)$)/i.test(title) ||
        /^(?=[a-z\d_-]{24,}$)(?=(?:\D*\d){5})[a-z\d_-]+$/i.test(title)) return '';
    // Keep complete Unicode scalars within the native bridge's UTF-8 limit.
    let name='', bytes=0;
    for (const scalar of title) {
      const n=scalar.codePointAt(0);
      bytes+=n<128?1:n<2048?2:n<65536?3:4;
      if (bytes>512) break;
      name+=scalar;
    }
    return name.trimEnd();
  }
  function namedMedia(item,page,sourceTitle) {
    if (!quickMedia(item)) return item;
    const original=cleanTitle(item.name);
    const readable=original && original!==new URL(item.url).hostname;
    const title=cleanTitle(sourceTitle) || cleanTitle(item.title) ||
      (readable && item.name!==basename(item.url) && original);
    return title ? {...item,title} : item;
  }
  function resolution(item) {
    if (item.resolution) return item.resolution;
    const match=new URL(item.url).pathname.match(/(?:^|[\/_.-])(2160|1440|1080|720|540|480|360|240)p?(?=[\/_.-]|$)/i);
    return match ? match[1]+'p' : '';
  }
  const fragments = new Set(['ts','m4s','m4f','cmfa','cmfv']);
  function resource(s, {mime='',hint='',name='',size=0} = {}) {
    const url = clean(s);
    if (!url) return null;
    const file = basename(url), suffix = ext(file), type = mime.toLowerCase().split(';')[0].trim();
    let kind = '';
    if (type.includes('mpegurl') || suffix === 'm3u8') kind = 'hls';
    // Individual fragments aren't complete videos, even when found in the DOM.
    else if (type === 'video/mp2t' || fragments.has(suffix)) {
      if (hint!=='file') return null;
      kind = 'file';
    } else if (type.startsWith('video/')) kind = 'video';
    else if (type.startsWith('audio/')) kind = 'audio';
    else if (type.startsWith('image/')) kind = 'image';
    else if (type === 'application/pdf') kind = 'doc';
    else kind = extMap.get(suffix) || extMap.get(ext(name)) || hint;
    if (!Object.hasOwn(names,kind)) return null;
    return {url,kind,name:(name || file || new URL(url).hostname).replace(/[\u0000-\u001F\u202A-\u202E\u2066-\u2069]/g,'').slice(0,220),
      size:Number.isFinite(size) && size > 0 ? size : 0};
  }
  const tokens = s => s.split(/[，,;；\s]+/).map(x=>x.trim().toLowerCase()).filter(Boolean).slice(0,100);
  // Only '*' is a wildcard. Query delimiters and other characters remain literal.
  function matches(text, pattern) {
    let i=0, j=0, star=-1, next=0;
    while (i < text.length) {
      if (pattern[j] === '*') { star=j++; next=i; }
      else if (pattern[j] === text[i]) { i++; j++; }
      else if (star >= 0) { j=star+1; i=++next; }
      else return false;
    }
    while (pattern[j] === '*') j++;
    return j === pattern.length;
  }
  function exclusions(options, page='') {
    const domains = tokens(options.domains).map(s=>s.replace(/^https?:\/\//,'').split('/')[0]);
    const patterns = options.patterns.toLowerCase().split(/\r?\n/).map(x=>x.trim().slice(0,256)).filter(Boolean).slice(0,60);
    const extensions = new Set(tokens(options.extensions).map(x=>x.replace(/^\*?\./,'')));
    const excluded = s => {
      if (!s) return false;
      const host = new URL(s).hostname;
      return domains.some(d=>matches(host,d) || (d.startsWith('*.') && d.slice(2)===host)) ||
        patterns.some(p=>matches(s.toLowerCase(),p));
    };
    const pageBlocked = excluded(clean(page));
    return item => !item || pageBlocked || excluded(item.url) ||
      extensions.has(ext(basename(item.url))) || extensions.has(ext(item.name || ''));
  }
  function merge(a,b) {
    const combined = new Map();
    for (const item of [...a,...b]) {
      if (!item?.url) continue;
      const old = combined.get(item.url);
      if (!old) { combined.set(item.url, item); continue; }
      const stronger = old.kind==='hls' || (old.kind !== 'page' && item.kind !== 'hls' && !media(item.kind)) ? old : item;
      const merged={...stronger,size:Math.max(old.size,item.size)};
      for (const field of ['player','resolution','seconds','title']) {
        if (item[field] || old[field]) merged[field]=item[field] || old[field];
      }
      combined.set(item.url,merged);
    }
    return [...combined.values()];
  }
  function uri(items, page) {
    const list = [...new Set(items.map(x=>clean(x.url)))];
    if (!list.length || list.includes('')) throw Error('仅支持不含账号密码的 HTTP 或 HTTPS 链接');
    if (list.length > 100) throw Error('一次最多发送 100 条，可分批发送或复制链接');
    const anonymous = items.filter(x=>x.kind==='hls' && !/\.m3u8$/i.test(new URL(x.url).pathname));
    if (list.length>1 && anonymous.length) throw Error('无 m3u8 后缀的流媒体请单独发送，以保留 HLS 标记');
    const parts = list.map(s=>'url='+encodeURIComponent(s));
    const from = clean(page);
    if (from) parts.push('referrer='+encodeURIComponent(new URL(from).origin+'/'));
    if (list.length===1 && items[0].kind==='hls') parts.push('hls=1');
    if (list.length===1 && ['pageMedia','workCapture'].includes(items[0].kind)) parts.push('page=1');
    const shared=cleanTitle(items[0].title);
    const title=shared && items.every(item=>quickMedia(item) && cleanTitle(item.title)===shared) && shared;
    if (title) parts.push('title='+encodeURIComponent(title));
    const result = 'tidefetch://add?'+parts.join('&');
    if (result.length > 96*1024) throw Error('链接过长，请分批发送或复制链接');
    return result;
  }
  // Chrome exposes elements with an id as named window properties. A
  // <main id="browser"> is not Firefox's WebExtensions API.
  const api = globalThis.browser?.runtime && globalThis.browser?.storage
    ? globalThis.browser : globalThis.chrome;
  const host = 'net.tidefetch.bridge';
  async function native(action, uri) {
    try {
      return await api.runtime.sendNativeMessage(host, uri ? {action,uri} : {action}) || {ok:false};
    } catch { return {ok:false, unavailable:true}; }
  }
  function quickMedia(item) {
    if (!item || !media(item.kind) || !clean(item.url)) return false;
    const suffix=ext(basename(item.url));
    if (fragments.has(suffix) || ['html','htm','js','sh','app','command','plist'].includes(suffix)) return false;
    return !extMap.has(suffix) || media(extMap.get(suffix));
  }
  // An active player's URL beats unrelated requests. For a MediaSource blob
  // only use a unique candidate from its own frame, never a random segment.
  function primary(player, items) {
    if (!player) return null;
    if (player.direct) {
      const direct=player.direct;
      const observed=items.find(x=>x.url===direct.url);
      const item=observed?.kind==='hls' ? observed : direct;
      return quickMedia(item) ? item : null;
    }
    if (!player.blob) return null;
    const candidates=items.filter(x=>quickMedia(x) && (x.kind==='hls' || x.kind===player.kind));
    return candidates.length===1 ? candidates[0] : null;
  }
  // Keep this in sync with the app's strict work-page route. Share parameters
  // are never needed to identify a work and may contain private values.
  function workURL(page) {
    if (!clean(page)) return '';
    const u=new URL(page);
    return u.origin==='https://www.xinpianchang.com' && /^\/a[0-9]+\/?$/.test(u.pathname)
      ? u.origin+u.pathname.replace(/\/$/,'') : '';
  }
  function videoItem(item) {
    return quickMedia(item) && ['video','hls'].includes(item.kind) && !workURL(item.url);
  }
  // Only called with explicit=true from extension UI actions, never on page
  // loads, media playback, or automatic interception. The public URL scheme
  // stays confirmation-only. "quick" exists only on the native channel.
  async function deliver(items, page, explicit) {
    const target=uri(items,page);
    const capture=items.length===1 && items[0].kind==='workCapture' &&
      !!workURL(page) && items[0].url===workURL(page);
    if (explicit && items.length===1 && (quickMedia(items[0]) || capture)) {
      const kind=items[0].kind;
      const request=kind==='hls' || capture ? target : target+'&media='+kind;
      const result=await native('quick',request);
      // A rejected title must never trigger a second, anonymous download.
      if (!result.ok && result.error==='一键下载参数无效' && request.includes('&title=')) {
        return native('add',target);
      }
      if (result.ok) return {...result,quick:true};
      // Only retry when an older bridge explicitly rejected the new action.
      // A connection failure may have happened after the app accepted it.
      if (result.error!=='请求格式错误' && !(capture && result.error==='一键下载参数无效')) return result;
    }
    return native('add',target);
  }
  globalThis.TF = {api, prefs, media, clean, basename, ext, resource, names, matches, exclusions, merge, uri,
    native, quickMedia, primary, workURL, videoItem, deliver, cleanTitle, namedMedia, resolution};
})();
