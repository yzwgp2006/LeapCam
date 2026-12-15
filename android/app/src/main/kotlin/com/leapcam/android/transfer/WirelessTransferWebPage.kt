package com.leapcam.android.transfer

/**
 * 浏览器备用下载模式提供的轻量静速深色网页，直接拉取 /api/v2/session 并逐段无损下载。
 */
object WirelessTransferWebPage {
    val html: String = """
<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>跃影相机 · 局域网原片下载</title>
  <style>
    :root { color-scheme: dark; }
    body {
      margin: 0; padding: 28px 20px;
      background: #060b0f; color: #f2f7f9;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    }
    .wrap { max-width: 820px; margin: 0 auto; }
    h1 { margin: 0 0 6px; font-size: 22px; }
    .sub { color: #8ba1ac; font-size: 13px; margin-bottom: 20px; }
    .card {
      display: flex; align-items: center; justify-content: space-between; gap: 14px;
      padding: 14px 16px; margin-bottom: 10px;
      background: #0e171f; border: 1px solid rgba(214,234,242,0.12); border-radius: 14px;
    }
    .meta { font-size: 12px; color: #8ba1ac; margin-top: 4px; }
    .btn {
      padding: 9px 16px; border-radius: 10px; text-decoration: none;
      background: #4ee0c6; color: #041418; font-weight: 700; font-size: 13px; white-space: nowrap;
    }
    .empty { color: #8ba1ac; padding: 36px; text-align: center; background: #0e171f; border-radius: 14px; }
  </style>
</head>
<body>
  <div class="wrap">
    <h1 id="title">跃影相机 · 局域网原片下载</h1>
    <div class="sub" id="sub">正在读取本次选中的视频列表…</div>
    <div id="list"></div>
  </div>
  <script>
    function fmtSize(n) {
      if (n >= 1024 * 1024 * 1024) return (n / 1024 / 1024 / 1024).toFixed(2) + ' GB';
      return (n / 1024 / 1024).toFixed(1) + ' MB';
    }
    fetch('/api/v2/session', { cache: 'no-store' })
      .then(r => { if (!r.ok) throw new Error('当前未开启浏览器下载模式'); return r.json(); })
      .then(data => {
        document.getElementById('title').textContent = data.deviceName + ' · 局域网原片下载';
        document.getElementById('sub').textContent = '共 ' + data.videos.length + ' 段原片，下载不会删除手机文件';
        const list = document.getElementById('list');
        if (!data.videos.length) { list.innerHTML = '<div class="empty">暂无可下载视频</div>'; return; }
        list.innerHTML = data.videos.map(v =>
          '<div class="card"><div><div><strong>' + v.fileName + '</strong></div>' +
          '<div class="meta">' + v.resolution + ' · ' + v.fps + 'fps · ' + fmtSize(v.fileSize) + '</div></div>' +
          '<a class="btn" href="' + v.downloadPath + '" download>下载原片</a></div>'
        ).join('');
      })
      .catch(err => {
        document.getElementById('sub').textContent = err.message;
        document.getElementById('list').innerHTML = '<div class="empty">请确认手机停留在浏览器下载页面</div>';
      });
  </script>
</body>
</html>
    """.trimIndent()
}
