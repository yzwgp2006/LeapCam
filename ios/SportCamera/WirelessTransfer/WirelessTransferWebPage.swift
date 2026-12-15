import Foundation

enum WirelessTransferWebPage {
    /// 返回完全离线、由手机直接提供的「静速」深色浏览器下载页。
    static let html = #"""
    <!doctype html>
    <html lang="zh-CN">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1">
      <meta name="color-scheme" content="dark">
      <title>LeapCam 浏览器下载</title>
      <style>
        :root{--bg:#070d12;--surface:#0e171f;--line:rgba(214,234,242,.12);--mint:#4ee0c6;--ink:#05201c;--amber:#f5a623;--text:#f2f6f7;--muted:#8399a4}
        *{box-sizing:border-box}body{margin:0;background:radial-gradient(circle at 80% -10%,rgba(28,78,88,.24) 0,transparent 42%),var(--bg);color:var(--text);font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text","PingFang SC",sans-serif;min-height:100vh}
        main{width:min(1060px,calc(100% - 32px));margin:0 auto;padding:48px 0 72px}
        header{display:flex;justify-content:space-between;align-items:flex-end;gap:20px;flex-wrap:wrap;padding-bottom:22px;border-bottom:1px solid var(--line)}
        .eyebrow{color:var(--mint);font-size:11.5px;font-weight:800;letter-spacing:.14em;text-transform:uppercase}.title{font-size:clamp(26px,4.8vw,44px);line-height:1.08;letter-spacing:-.03em;margin:10px 0 0}
        .status{border:1px solid var(--line);background:var(--surface);padding:10px 15px;border-radius:999px;color:var(--muted);font-size:13px;white-space:nowrap}.status b{color:var(--mint)}
        .notice{display:flex;gap:10px;align-items:center;color:var(--muted);font-size:13px;margin:18px 0 26px}.pulse{width:8px;height:8px;border-radius:50%;background:var(--mint);box-shadow:0 0 8px var(--mint)}
        .grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(280px,1fr));gap:16px}.card{overflow:hidden;border:1px solid var(--line);border-radius:16px;background:var(--surface);transition:transform .16s,border-color .16s}.card:hover{transform:translateY(-2px);border-color:rgba(78,224,198,.38)}
        .thumb{aspect-ratio:16/9;width:100%;object-fit:cover;background:#09131a;display:block}.body{padding:16px}.date{font-size:15.5px;font-weight:700}.meta{display:flex;gap:6px;flex-wrap:wrap;margin:10px 0 14px;color:var(--muted);font-size:12px}.tag{background:rgba(255,255,255,.05);padding:4px 8px;border-radius:7px}.tag.amber{background:rgba(245,166,35,.15);color:var(--amber)}
        .download{display:flex;justify-content:space-between;align-items:center;text-decoration:none;color:var(--ink);background:var(--mint);padding:11px 14px;border-radius:11px;font-weight:800;font-size:13.5px}.download:hover{filter:brightness(1.06)}.download small{font-weight:700;opacity:.76}
        .empty{grid-column:1/-1;border:1px dashed var(--line);border-radius:16px;padding:52px 20px;text-align:center;color:var(--muted);font-size:14px}
        footer{margin-top:32px;color:#5a707b;font-size:11.5px}
      </style>
    </head>
    <body>
      <main>
        <header><div><div class="eyebrow">LEAPCAM · 局域网原片直传</div><h1 class="title">本机原片，直接落到电脑</h1></div><div class="status"><b id="count">--</b> 段原片可下载</div></header>
        <div class="notice"><span class="pulse"></span><span>请保持手机停留在无线传输页面；下载不会删除手机原片。</span></div>
        <section id="grid" class="grid"><div class="empty">正在读取手机所选视频…</div></section>
        <footer>LEAPCAM · 仅限同一局域网 · 关闭手机传输页后连接自动失效</footer>
      </main>
      <script>
        const fmtBytes=n=>{const u=['B','KB','MB','GB','TB'];let i=0,v=Number(n);while(v>=1024&&i<u.length-1){v/=1024;i++}return `${v.toFixed(i?1:0)} ${u[i]}`};
        const fmtTime=n=>{n=Math.max(0,Math.round(n));const h=Math.floor(n/3600),m=Math.floor(n%3600/60),s=n%60;return h?`${h}:${String(m).padStart(2,'0')}:${String(s).padStart(2,'0')}`:`${m}:${String(s).padStart(2,'0')}`};
        const esc=s=>String(s).replace(/[&<>'"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;',"'":'&#39;','"':'&quot;'}[c]));
        fetch('/api/v2/session',{cache:'no-store'}).then(r=>{if(!r.ok)throw new Error('session');return r.json()}).then(data=>{
          document.getElementById('count').textContent=data.videos.length;
          const grid=document.getElementById('grid');
          if(!data.videos.length){grid.innerHTML='<div class="empty">本次没有可下载的视频。</div>';return}
          grid.innerHTML=data.videos.map(v=>`<article class="card">${v.thumbnailPath?`<img class="thumb" src="${v.thumbnailPath}" alt="录像缩略图">`:'<div class="thumb"></div>'}<div class="body"><div class="date">${new Date(v.createdAt).toLocaleString('zh-CN',{hour12:false})}</div><div class="meta"><span class="tag">${esc(v.resolution)} · ${v.fps}fps</span><span class="tag">${fmtTime(v.duration)}</span><span class="tag">${fmtBytes(v.fileSize)}</span>${(v.markers&&v.markers.length)?`<span class="tag amber">${v.markers.length} 个标记</span>`:''}</div><a class="download" href="${v.downloadPath}" download="${esc(v.fileName)}"><span>下载原片</span><small>↘ ${fmtBytes(v.fileSize)}</small></a></div></article>`).join('');
        }).catch(()=>{document.getElementById('grid').innerHTML='<div class="empty">无法连接手机。请确认手机仍开启浏览器传输服务并刷新页面。</div>'});
      </script>
    </body>
    </html>
    """#
}
