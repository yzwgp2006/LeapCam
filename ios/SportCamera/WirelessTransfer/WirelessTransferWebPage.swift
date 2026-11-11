import Foundation

enum WirelessTransferWebPage {
    /// 返回完全离线、由手机直接提供的桌面下载页面。
    static let html = #"""
    <!doctype html>
    <html lang="zh-CN">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1">
      <meta name="color-scheme" content="dark">
      <title>SportCamera 无线传输</title>
      <style>
        :root{--ink:#07151b;--panel:#0d242b;--line:#27434a;--mint:#5cd9c6;--warm:#ffb45b;--text:#eefbf8;--muted:#9ab4b6}
        *{box-sizing:border-box}body{margin:0;background:radial-gradient(circle at 80% -10%,#174b4d 0,transparent 38%),linear-gradient(145deg,#051116,#091b21 60%,#07151b);color:var(--text);font-family:"Avenir Next","PingFang SC",sans-serif;min-height:100vh}
        body:before{content:"";position:fixed;inset:0;pointer-events:none;opacity:.08;background-image:linear-gradient(rgba(255,255,255,.22) 1px,transparent 1px),linear-gradient(90deg,rgba(255,255,255,.22) 1px,transparent 1px);background-size:32px 32px}
        main{position:relative;width:min(1100px,calc(100% - 32px));margin:0 auto;padding:58px 0 80px}
        header{display:grid;grid-template-columns:1fr auto;align-items:end;gap:24px;padding-bottom:28px;border-bottom:1px solid var(--line)}
        .eyebrow{color:var(--mint);font-size:12px;font-weight:800;letter-spacing:.2em;text-transform:uppercase}.title{font-size:clamp(36px,7vw,76px);line-height:.92;letter-spacing:-.055em;margin:12px 0 0;max-width:760px}.status{border:1px solid var(--line);background:rgba(13,36,43,.72);padding:13px 17px;border-radius:999px;color:var(--muted);white-space:nowrap}.status b{color:var(--mint)}
        .notice{display:flex;gap:12px;align-items:center;color:var(--muted);margin:22px 0 32px}.pulse{width:9px;height:9px;border-radius:50%;background:var(--mint);box-shadow:0 0 0 0 rgba(92,217,198,.55);animation:pulse 1.8s infinite}@keyframes pulse{70%{box-shadow:0 0 0 9px rgba(92,217,198,0)}100%{box-shadow:0 0 0 0 rgba(92,217,198,0)}}
        .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(290px,1fr));gap:16px}.card{position:relative;overflow:hidden;border:1px solid var(--line);border-radius:20px;background:linear-gradient(155deg,rgba(18,50,58,.96),rgba(8,27,33,.96));box-shadow:0 24px 60px rgba(0,0,0,.18);transition:transform .22s,border-color .22s;animation:rise .5s both}.card:hover{transform:translateY(-4px);border-color:#4b777a}@keyframes rise{from{opacity:0;transform:translateY(14px)}to{opacity:1;transform:translateY(0)}}
        .thumb{aspect-ratio:16/9;width:100%;object-fit:cover;background:#061015}.body{padding:18px}.date{font-size:18px;font-weight:800}.meta{display:flex;gap:8px;flex-wrap:wrap;margin:10px 0 18px;color:var(--muted);font-size:13px}.tag{border:1px solid var(--line);padding:5px 8px;border-radius:7px}.download{display:flex;justify-content:space-between;align-items:center;text-decoration:none;color:var(--ink);background:var(--mint);padding:13px 15px;border-radius:12px;font-weight:900;transition:filter .2s}.download:hover{filter:brightness(1.12)}.download small{font-weight:700;opacity:.72}.empty{grid-column:1/-1;border:1px dashed var(--line);border-radius:20px;padding:60px 20px;text-align:center;color:var(--muted)}
        footer{margin-top:36px;color:#6f8d90;font-size:12px;letter-spacing:.04em}@media(max-width:650px){main{padding-top:32px}header{grid-template-columns:1fr}.status{justify-self:start}.title{font-size:46px}}
      </style>
    </head>
    <body>
      <main>
        <header><div><div class="eyebrow">Local transfer / direct copy</div><h1 class="title">镜头里的瞬间，直接落到电脑。</h1></div><div class="status"><b id="count">--</b> 个文件可下载</div></header>
        <div class="notice"><span class="pulse"></span><span>保持手机停留在无线传输页面。下载不会删除手机中的原视频。</span></div>
        <section id="grid" class="grid"><div class="empty">正在读取手机媒体库…</div></section>
        <footer>SPORTCAMERA · SAME WI-FI ONLY · SESSION ENDS WHEN THE PHONE PAGE CLOSES</footer>
      </main>
      <script>
        const fmtBytes=n=>{const u=['B','KB','MB','GB','TB'];let i=0,v=Number(n);while(v>=1024&&i<u.length-1){v/=1024;i++}return `${v.toFixed(i?1:0)} ${u[i]}`};
        const fmtTime=n=>{n=Math.max(0,Math.round(n));const h=Math.floor(n/3600),m=Math.floor(n%3600/60),s=n%60;return h?`${h}:${String(m).padStart(2,'0')}:${String(s).padStart(2,'0')}`:`${m}:${String(s).padStart(2,'0')}`};
        const esc=s=>String(s).replace(/[&<>'"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;',"'":'&#39;','"':'&quot;'}[c]));
        fetch('/api/v1/session',{cache:'no-store'}).then(r=>{if(!r.ok)throw new Error('session');return r.json()}).then(data=>{
          document.getElementById('count').textContent=data.videos.length;
          const grid=document.getElementById('grid');
          if(!data.videos.length){grid.innerHTML='<div class="empty">本次没有可下载的视频。</div>';return}
          grid.innerHTML=data.videos.map((v,i)=>`<article class="card" style="animation-delay:${i*45}ms">${v.thumbnailPath?`<img class="thumb" src="${v.thumbnailPath}" alt="录像缩略图">`:'<div class="thumb"></div>'}<div class="body"><div class="date">${new Date(v.createdAt).toLocaleString('zh-CN',{hour12:false})}</div><div class="meta"><span class="tag">${esc(v.resolution)} · ${v.fps}fps</span><span class="tag">${fmtTime(v.duration)}</span><span class="tag">${fmtBytes(v.fileSize)}</span></div><a class="download" href="${v.downloadPath}" download="${esc(v.fileName)}"><span>下载原视频</span><small>↘ ${fmtBytes(v.fileSize)}</small></a></div></article>`).join('');
        }).catch(()=>{document.getElementById('grid').innerHTML='<div class="empty">无法连接手机。请确认手机仍停留在无线传输页面，并重新刷新。</div>'});
      </script>
    </body>
    </html>
    """#
}
