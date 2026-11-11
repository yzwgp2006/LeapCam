const QUEUE_STORAGE_KEY = 'sportcamera.prototype.sendQueue.v1';
const demoToday = new Date();
demoToday.setHours(0, 0, 0, 0);

// 本地演示缩略图沿用原型的 Unsplash 素材，避免打开 Demo 时依赖远程图片加载。
// football: https://images.unsplash.com/photo-1574629810360-7efbbe195018
// match: https://images.unsplash.com/photo-1526232761682-d26e03ac148e
// preview.mp4 由上述两张示例图制作：24 秒、640×360、24 fps、H.264，无音轨。
// 卡片共用短片，演示标记使用真实秒数，不映射或伪造播放进度。
const videos = [
  {
    id: 'video-001',
    dayOffset: 1,
    capturedAt: '18:32',
    image: 'assets/football.jpg',
    imageAlt: '草地上的足球与球员脚部，示例缩略图',
    status: 'ready',
    markers: [{ time: 3, type: 'mark' }, { time: 12, type: 'mark' }, { time: 20, type: 'mark' }]
  },
  {
    id: 'video-002',
    dayOffset: 1,
    capturedAt: '18:49',
    image: 'assets/match.jpg',
    imageAlt: '教练与小球员在足球场上，示例缩略图',
    status: 'ready',
    markers: [{ time: 6, type: 'mark' }, { time: 18, type: 'mark' }]
  },
  {
    id: 'video-003',
    dayOffset: 0,
    capturedAt: '19:04',
    image: 'assets/match.jpg',
    imageAlt: '教练与小球员在足球场上，示例缩略图',
    status: 'ready',
    markers: [{ time: 8, type: 'mark' }, { time: 17, type: 'mark' }]
  },
  {
    id: 'video-004',
    dayOffset: 0,
    capturedAt: '19:17',
    image: 'assets/football.jpg',
    imageAlt: '草地上的足球与球员脚部，示例缩略图',
    status: 'ready',
    markers: []
  },
  {
    id: 'video-005',
    dayOffset: 0,
    capturedAt: '19:26',
    image: 'assets/football.jpg',
    imageAlt: '草地上的足球与球员脚部，示例缩略图',
    status: 'ready',
    markers: [{ time: 3, type: 'mark' }, { time: 12, type: 'mark' }, { time: 20, type: 'mark' }]
  },
  {
    id: 'video-006',
    dayOffset: 0,
    capturedAt: '19:34',
    image: 'assets/match.jpg',
    imageAlt: '教练与小球员在足球场上，示例缩略图',
    status: 'ready',
    markers: [{ time: 12, type: 'mark' }]
  },
  {
    id: 'video-007',
    dayOffset: 3,
    capturedAt: '18:18',
    image: 'assets/football.jpg',
    imageAlt: '草地上的足球与球员脚部，示例缩略图',
    status: 'ready',
    markers: []
  },
  {
    id: 'video-008',
    dayOffset: 0,
    capturedAt: '19:41',
    image: 'assets/match.jpg',
    imageAlt: '教练与小球员在足球场上，示例缩略图',
    status: 'recovering',
    markers: [{ time: 9, type: 'mark' }]
  }
].map((video) => {
  const capturedDate = new Date(demoToday);
  capturedDate.setDate(capturedDate.getDate() - video.dayOffset);
  const [hours, minutes] = video.capturedAt.split(':').map(Number);
  capturedDate.setHours(hours, minutes);
  const date = localDateKey(capturedDate);
  return {
    ...video,
    duration: '00:24',
    sizeBytes: 241970,
    previewURL: 'assets/preview.mp4',
    date,
    createdAt: capturedDate.toISOString(),
    label: recordingTitle(capturedDate),
    fileName: `录像_${date.replaceAll('-', '')}_${video.capturedAt.replace(':', '')}.mov`
  };
});

const state = {
  selectedIds: new Set(),
  trusted: true,
  browserPhase: 'stopped',
  browserTimer: null,
  stoppedInBackground: false,
  activeQueue: null,
  detailVideoId: null,
  previewRequest: null,
  previewObjectURL: null,
  lastFocusedElement: null
};

const elements = {
  videoList: document.getElementById('video-list'),
  librarySummary: document.getElementById('library-summary'),
  selectedCount: document.getElementById('selected-count'),
  selectedSize: document.getElementById('selected-size'),
  openTransferButton: document.getElementById('open-transfer-button'),
  transferButtonMeta: document.getElementById('transfer-button-meta'),
  trustedDeviceCard: document.getElementById('trusted-device-card'),
  trustedDeviceDetail: document.getElementById('trusted-device-detail'),
  revokeTrustButton: document.getElementById('revoke-trust-button'),
  studioTrustToken: document.getElementById('studio-trust-token'),
  browserHero: document.querySelector('.service-hero'),
  browserState: document.getElementById('browser-state'),
  browserStateTitle: document.getElementById('browser-state-title'),
  browserStateCopy: document.getElementById('browser-state-copy'),
  copyAddressButton: document.getElementById('copy-address-button'),
  startBrowserButton: document.getElementById('start-browser-button'),
  stopBrowserButton: document.getElementById('stop-browser-button'),
  browserClient: document.getElementById('browser-client'),
  queueHero: document.querySelector('.queue-hero'),
  queueStatusToken: document.getElementById('queue-status-token'),
  queueStatusTitle: document.getElementById('queue-status-title'),
  queueStatusCopy: document.getElementById('queue-status-copy'),
  cancelQueueButton: document.getElementById('cancel-queue-button'),
  detailPlayer: document.getElementById('detail-player'),
  toastStack: document.getElementById('toast-stack')
};

// 使用本地日期分组，避免 UTC 跨日造成拍摄日期错位。
function localDateKey(date) {
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
}

function captureDateLabel(date) {
  if (date === localDateKey(demoToday)) return '今天';
  const yesterday = new Date(demoToday);
  yesterday.setDate(yesterday.getDate() - 1);
  if (date === localDateKey(yesterday)) return '昨天';
  return `${Number(date.slice(5, 7))}月${Number(date.slice(8, 10))}日`;
}

// 卡片以日期分组，详情和发送清单使用同一个完整拍摄时间标题。
function recordingTitle(date) {
  return `${date.getFullYear()}年${date.getMonth() + 1}月${date.getDate()}日 ${date.toTimeString().slice(0, 8)}`;
}

// 将字节数格式化为现场可快速识别的容量文本。
function formatBytes(bytes) {
  if (!bytes) return '0 B';
  const gigabyte = 1024 ** 3;
  if (bytes >= gigabyte) return `${(bytes / gigabyte).toFixed(2)} GB`;
  if (bytes < 1024 ** 2) return `${Math.round(bytes / 1024)} KB`;
  return `${Math.round(bytes / 1024 ** 2)} MB`;
}

// 将秒数格式化为视频时间码。
function formatMarkerTime(seconds) {
  const minutes = Math.floor(seconds / 60);
  const remainder = String(seconds % 60).padStart(2, '0');
  return `${String(minutes).padStart(2, '0')}:${remainder}`;
}

// 将视频时长文本转换为秒数，用于标记轴定位。
function durationToSeconds(duration) {
  const [minutes, seconds] = duration.split(':').map(Number);
  return minutes * 60 + seconds;
}

// 所有视频统一按拍摄时间倒序展示，不改变原始数据顺序。
function getSortedVideos() {
  return [...videos].sort((left, right) => right.createdAt.localeCompare(left.createdAt));
}

// 获取当前已选且能够传输的视频，恢复中素材会被二次过滤。
function getSelectedTransferableVideos() {
  return getSortedVideos().filter((video) => state.selectedIds.has(video.id) && video.status === 'ready');
}

// 创建单个视频卡片，详情入口与选择控件保持独立。
function createVideoCard(video) {
  const card = document.createElement('article');
  const isSelected = state.selectedIds.has(video.id);
  const isRecovering = video.status === 'recovering';
  card.className = `video-card${isSelected ? ' selected' : ''}${isRecovering ? ' recovering' : ''}`;
  card.dataset.videoId = video.id;

  const openButton = document.createElement('button');
  openButton.className = 'video-open';
  openButton.type = 'button';
  openButton.dataset.openVideo = video.id;
  openButton.setAttribute('aria-label', `查看${video.label}详情`);
  openButton.innerHTML = `
    <div class="thumb">
      <img src="${video.image}" alt="${video.imageAlt}" loading="lazy" />
      <time class="duration-badge">${video.duration}</time>
      ${isRecovering ? '<span class="recover-overlay">恢复中</span>' : ''}
    </div>
    <div class="card-copy">
      <strong>${video.capturedAt}:00</strong>
      <div class="card-meta">
        <span>${formatBytes(video.sizeBytes)}</span>
        ${video.markers.length ? `<span class="marker-flag">◆ ${video.markers.length} 标记</span>` : ''}
      </div>
    </div>`;

  const selection = document.createElement('label');
  selection.className = 'video-select';
  selection.innerHTML = `<input type="checkbox" data-select-video="${video.id}" aria-label="选择${video.label}" ${isSelected ? 'checked' : ''} ${isRecovering ? 'disabled' : ''} /><span aria-hidden="true"></span>`;
  card.append(openButton, selection);
  return card;
}

// 按日期分组重绘完整媒体库及视频总数。
function renderVideos() {
  const sortedVideos = getSortedVideos();
  elements.videoList.replaceChildren();
  let currentDate;
  let grid;
  sortedVideos.forEach((video) => {
    if (video.date !== currentDate) {
      currentDate = video.date;
      const group = document.createElement('section');
      group.className = 'date-group';
      const heading = document.createElement('h2');
      heading.className = 'date-heading';
      const label = document.createElement('span');
      label.textContent = captureDateLabel(video.date);
      const date = document.createElement('small');
      date.textContent = video.date.replaceAll('-', '.');
      heading.append(label, date);
      grid = document.createElement('div');
      grid.className = 'video-grid';
      group.append(heading, grid);
      elements.videoList.appendChild(group);
    }
    grid.appendChild(createVideoCard(video));
  });
  if (!sortedVideos.length) {
    const empty = document.createElement('div');
    empty.className = 'empty-library';
    empty.textContent = '还没有视频，拍摄完成后会显示在这里。';
    elements.videoList.appendChild(empty);
  }
  const recoveringCount = sortedVideos.filter((video) => video.status === 'recovering').length;
  const summaryParts = [`${sortedVideos.length} 段视频`];
  if (recoveringCount) summaryParts.push(`${recoveringCount} 段恢复中`);
  elements.librarySummary.textContent = summaryParts.join(' · ');
}

// 同步选择数量、总大小和底部主操作状态。
function updateSelectionUI() {
  const selected = getSelectedTransferableVideos();
  const totalBytes = selected.reduce((sum, video) => sum + video.sizeBytes, 0);
  elements.selectedCount.textContent = String(selected.length);
  elements.selectedSize.textContent = formatBytes(totalBytes);
  const pending = hasPendingQueue();
  elements.openTransferButton.disabled = !pending && selected.length === 0;
  const actionTitle = pending ? '查看发送状态' : '传到电脑';
  document.getElementById('transfer-button-title').textContent = actionTitle;
  elements.openTransferButton.setAttribute('aria-label', actionTitle);
  elements.transferButtonMeta.textContent = pending ? '当前发送结束后，可创建下一次发送' : selected.length ? `${selected.length} 段 · ${formatBytes(totalBytes)}` : '请先选择视频';
  document.getElementById('browser-file-count').textContent = String(selected.length);
  document.getElementById('browser-selection-summary').textContent = `本次可访问 ${selected.length} 段 · ${formatBytes(totalBytes)}`;
  document.getElementById('selection-hint').textContent = selected.length
    ? '发送副本，原片继续保留在手机' : '点开查看详情，勾选后传到电脑';
  document.getElementById('clear-selection-button').disabled = selected.length === 0;
  const selectAll = document.getElementById('select-all-button');
  const transferable = videos.filter((video) => video.status === 'ready');
  selectAll.disabled = transferable.every((video) => state.selectedIds.has(video.id));
}

// 显示短时状态反馈，避免操作结果只依赖视觉变化。
function showToast(message, tone = '') {
  const toast = document.createElement('div');
  toast.className = `toast ${tone}`.trim();
  toast.textContent = message;
  elements.toastStack.appendChild(toast);
  while (elements.toastStack.children.length > 2) elements.toastStack.firstElementChild.remove();
  window.setTimeout(() => toast.remove(), 2800);
}

// 打开指定底部弹层并将焦点移入弹层。
function openSheet(id) {
  if (id !== 'detail-sheet') releasePreview();
  if (!document.activeElement?.closest('.sheet-layer')) state.lastFocusedElement = document.activeElement;
  document.querySelectorAll('.sheet-layer').forEach((sheet) => { sheet.hidden = true; });
  document.querySelectorAll('.screen').forEach((screen) => { screen.inert = true; });
  const sheet = document.getElementById(id);
  sheet.hidden = false;
  window.requestAnimationFrame(() => {
    if (sheet.hidden) return;
    sheet.querySelector('button:not(.sheet-backdrop), a, input')?.focus();
  });
}

// 关闭指定弹层并恢复触发控件焦点。
function closeSheet(id, restoreFocus = true) {
  document.getElementById(id).hidden = true;
  if (id === 'detail-sheet') releasePreview();
  document.querySelectorAll('.screen').forEach((screen) => { screen.inert = false; });
  if (restoreFocus && state.lastFocusedElement instanceof HTMLElement) state.lastFocusedElement.focus();
}

// 切换全屏状态页，保留媒体库与队列内部状态。
function showScreen(name) {
  elements.detailPlayer.pause();
  document.querySelectorAll('.screen').forEach((screen) => {
    const active = screen.id === `screen-${name}`;
    screen.hidden = !active;
    screen.classList.toggle('active', active);
  });
  document.querySelector(`#screen-${name}`)?.scrollTo?.(0, 0);
}

// 打开视频详情，加载短片并生成可跳转的标记按钮。
function openVideoDetail(videoId) {
  const video = videos.find((item) => item.id === videoId);
  if (!video) return;
  releasePreview();
  state.detailVideoId = videoId;
  const player = elements.detailPlayer;
  player.poster = video.image;
  player.hidden = video.status !== 'ready';
  document.getElementById('detail-unavailable').hidden = video.status === 'ready';
  document.getElementById('preview-note').hidden = video.status !== 'ready';
  document.getElementById('preview-note').textContent = '所有卡片共用这段 24 秒示例图片短片，用于体验播放和标记跳转。';
  document.getElementById('detail-label').textContent = video.label;
  document.getElementById('detail-filename').textContent = video.fileName;
  document.getElementById('detail-size').textContent = formatBytes(video.sizeBytes);
  document.querySelector('.detail-metadata').open = false;

  const selectionState = document.getElementById('detail-selection-state');
  const isSelected = state.selectedIds.has(video.id);
  selectionState.textContent = isSelected ? '已选择' : video.status === 'recovering' ? '恢复中' : '未选择';
  selectionState.classList.toggle('selected', isSelected);

  const selectButton = document.getElementById('detail-select-button');
  selectButton.disabled = video.status !== 'ready';
  selectButton.textContent = video.status === 'recovering' ? '恢复完成后可选择' : isSelected ? '取消选择此视频' : '选择此视频';
  document.getElementById('detail-note').textContent = video.status === 'recovering'
    ? '视频正在恢复，完成后才可选择和传输。'
    : '查看详情不会改变选择状态。';
  document.getElementById('detail-marker-count').textContent = `${video.markers.length} 个标记`;
  const list = document.getElementById('detail-marker-list');
  list.replaceChildren();
  video.markers.forEach((marker) => {
    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'marker-chip';
    chip.dataset.markerTime = String(marker.time);
    chip.disabled = true;
    chip.textContent = `▶ ${formatMarkerTime(marker.time)}`;
    chip.setAttribute('aria-label', `跳转到 ${formatMarkerTime(marker.time)} 的标记并播放`);
    list.appendChild(chip);
  });
  if (!video.markers.length) {
    const empty = document.createElement('span');
    empty.className = 'marker-empty';
    empty.textContent = '此视频没有人工标记';
    list.appendChild(empty);
  }
  openSheet('detail-sheet');
  if (video.status === 'ready') loadPreview(video);
}

// 原型静态服务不支持 Range；完整读取小型演示片，使播放器可以按真实秒数定位。
async function loadPreview(video) {
  const request = new AbortController();
  state.previewRequest = request;
  try {
    const response = await fetch(video.previewURL, { signal: request.signal });
    if (!response.ok) throw new Error('演示片读取失败');
    const blob = await response.blob();
    if (request.signal.aborted) return;
    state.previewObjectURL = URL.createObjectURL(blob);
    elements.detailPlayer.src = state.previewObjectURL;
    elements.detailPlayer.load();
  } catch (error) {
    if (request.signal.aborted) return;
    document.getElementById('preview-note').textContent = '演示短片加载失败，请重新打开视频详情。';
  } finally {
    if (state.previewRequest === request) state.previewRequest = null;
  }
}

// 关闭或切换详情时释放媒体与请求，避免后台继续播放或旧请求覆盖新视频。
function releasePreview() {
  state.previewRequest?.abort();
  state.previewRequest = null;
  elements.detailPlayer.pause();
  elements.detailPlayer.removeAttribute('src');
  elements.detailPlayer.load();
  if (state.previewObjectURL) URL.revokeObjectURL(state.previewObjectURL);
  state.previewObjectURL = null;
}

// 标记直接定位到演示短片的真实秒数；媒体未就绪或恢复中时不能跳转。
function playFromMarker(seconds) {
  const video = videos.find((item) => item.id === state.detailVideoId);
  const player = elements.detailPlayer;
  if (video?.status !== 'ready' || player.readyState < 1 || !Number.isFinite(player.duration)) return;
  if (!Number.isFinite(seconds) || seconds < 0 || seconds >= player.duration) return;
  player.currentTime = seconds;
  player.play().catch(() => {
    if (!document.getElementById('detail-sheet').hidden && state.detailVideoId === video.id) showToast('已定位标记，请点击播放器继续播放', 'warning');
  });
}

function bindPlaybackEvents() {
  elements.detailPlayer.addEventListener('loadedmetadata', () => {
    const video = videos.find((item) => item.id === state.detailVideoId);
    document.querySelectorAll('[data-marker-time]').forEach((button) => {
      button.disabled = video?.status !== 'ready' || !Number.isFinite(elements.detailPlayer.duration) || Number(button.dataset.markerTime) >= elements.detailPlayer.duration;
    });
  });
  elements.detailPlayer.addEventListener('error', () => {
    if (elements.detailPlayer.hidden || document.getElementById('detail-sheet').hidden) return;
    document.getElementById('preview-note').textContent = '演示短片加载失败，请重新打开视频详情。';
    document.querySelectorAll('[data-marker-time]').forEach((button) => { button.disabled = true; });
  });
  document.getElementById('detail-marker-list').addEventListener('click', (event) => {
    const button = event.target.closest('[data-marker-time]');
    if (button && !button.disabled) playFromMarker(Number(button.dataset.markerTime));
  });
}

// 同步可信电脑状态，已信任设备直接确认发送，首次连接明确授权范围。
function updateTrustedUI() {
  elements.trustedDeviceCard.classList.toggle('is-revoked', !state.trusted);
  elements.trustedDeviceDetail.textContent = state.trusted ? '已信任 · 可访问完整媒体库' : '信任已撤销 · 当前不可访问';
  elements.revokeTrustButton.textContent = state.trusted ? '撤销' : '已撤销';
  elements.revokeTrustButton.disabled = !state.trusted;
  elements.studioTrustToken.textContent = state.trusted ? '已信任' : '需授权';
  elements.studioTrustToken.classList.toggle('revoked', !state.trusted);
  document.getElementById('open-trusted-button').classList.toggle('revoked', !state.trusted);
  document.getElementById('studio-pairing-note').hidden = state.trusted;
  document.getElementById('studio-access-note').textContent = state.trusted
    ? '开启传输服务时，这台已信任电脑可访问完整媒体库，范围不限于下面的发送清单。'
    : '允许并记住后，开启传输服务时，这台电脑可访问完整媒体库，范围不限于下面的发送清单。';
  document.getElementById('studio-send-label').textContent = state.trusted ? '发送到 Mac Studio' : '允许并记住，再发送';
}

// 打开 Studio 发送确认并同步本次文件汇总与现有电脑访问权限。
function openStudioConfirmation() {
  if (resumePendingQueue()) return;
  const selected = getSelectedTransferableVideos();
  const totalBytes = selected.reduce((sum, video) => sum + video.sizeBytes, 0);
  document.getElementById('studio-file-count').textContent = `${selected.length} 段`;
  document.getElementById('studio-total-size').textContent = formatBytes(totalBytes);
  document.getElementById('studio-send-summary').textContent = `本次 ${selected.length} 段 · ${formatBytes(totalBytes)}`;
  updateTrustedUI();
  closeSheet('transfer-sheet', false);
  openSheet('studio-sheet');
}

// 按约定协议创建只包含当前可传输选择的 Studio 队列。
function createSendQueue() {
  const selected = getSelectedTransferableVideos();
  return {
    version: 1,
    queueId: `queue-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`,
    device: { id: 'crimey', name: 'Crimey' },
    createdAt: new Date().toISOString(),
    status: 'ready',
    videos: selected.map((video) => ({
      id: video.id,
      fileName: video.fileName,
      duration: durationToSeconds(video.duration),
      sizeBytes: video.sizeBytes,
      label: video.label,
      createdAt: video.createdAt,
      markers: video.markers.map((marker) => ({ time: marker.time, type: marker.type }))
    }))
  };
}

// 验证读取到的数据是否是当前原型可识别的队列。
function isValidQueue(queue) {
  return Boolean(
    queue
    && queue.version === 1
    && queue.queueId
    && ['ready', 'receiving', 'completed', 'cancelled'].includes(queue.status)
    && queue.device?.id === 'crimey'
    && Array.isArray(queue.videos)
    && queue.videos.every((video) => video.id && video.fileName && Number.isFinite(video.duration))
  );
}

// 将队列摘要、文件列表和跨端状态绘制到状态页。
function renderQueue(queue) {
  if (!isValidQueue(queue)) return;
  const statusCopy = {
    ready: ['等待接收', '等待 Mac 确认', '在 Mac Demo 的手机收件箱中确认接收，即可演示传输。'],
    receiving: ['接收中', 'Mac 正在接收视频', '传输状态由 Mac Demo 同步，真实使用时请保持跃影相机在前台。'],
    completed: ['已完成', '这组视频已发送', '演示传输已完成。正式传输会保留手机里的原视频。'],
    cancelled: ['已取消', '已取消这次发送', '可以回到媒体库重新选择视频。']
  };
  const status = statusCopy[queue.status];
  elements.queueHero.className = `queue-hero ${queue.status}`;
  elements.queueStatusToken.textContent = status[0];
  elements.queueStatusTitle.textContent = status[1];
  elements.queueStatusCopy.textContent = status[2];

  const totalBytes = queue.videos.reduce((sum, video) => sum + Number(video.sizeBytes || 0), 0);
  document.getElementById('queue-file-count').textContent = String(queue.videos.length);
  document.getElementById('queue-total-size').textContent = formatBytes(totalBytes);
  document.getElementById('queue-id-label').textContent = `${queue.videos.length} 段视频`;
  document.getElementById('queue-device-access').textContent = `来自 ${queue.device.name}`;

  const list = document.getElementById('queue-file-list');
  list.replaceChildren(...queue.videos.map((video, index) => {
    const row = document.createElement('div');
    row.className = 'queue-file-row';
    const number = document.createElement('span');
    number.className = 'queue-index';
    number.textContent = String(index + 1).padStart(2, '0');
    const copy = document.createElement('div');
    const name = document.createElement('strong');
    name.textContent = video.label;
    const detail = document.createElement('small');
    detail.textContent = `${formatMarkerTime(video.duration)}${video.markers.length ? ` · ${video.markers.length} 个标记` : ''}`;
    copy.append(name, detail);
    const size = document.createElement('b');
    size.textContent = formatBytes(video.sizeBytes);
    row.append(number, copy, size);
    return row;
  }));

  const queueFinished = queue.status === 'completed' || queue.status === 'cancelled';
  elements.cancelQueueButton.hidden = queueFinished;
  document.getElementById('queue-warning').hidden = queueFinished;
  document.getElementById('queue-mac-link').hidden = queueFinished;
  document.getElementById('queue-done-button').hidden = !queueFinished;
  document.getElementById('resume-queue-button').hidden = queue.status === 'cancelled';
  document.getElementById('resume-queue-title').textContent = status[1];
  document.getElementById('resume-queue-summary').textContent = `${queue.videos.length} 段视频 · ${formatBytes(totalBytes)} · 查看状态`;
  updateSelectionUI();
}

function hasPendingQueue(queue = state.activeQueue) {
  return Boolean(queue && ['ready', 'receiving'].includes(queue.status));
}

// 每次发送前读取共享状态，避免另一页面创建或更新任务后仍覆盖它。
function syncStoredQueue() {
  const queue = JSON.parse(localStorage.getItem(QUEUE_STORAGE_KEY) || 'null');
  if (queue !== null && !isValidQueue(queue)) throw new Error('无法识别当前发送状态');
  state.activeQueue = queue;
  if (queue) renderQueue(queue);
  else {
    document.getElementById('resume-queue-button').hidden = true;
    updateSelectionUI();
  }
  return queue;
}

// 返回 true 表示已有任务或状态不可读，本次操作必须停止，不能写入新队列。
function resumePendingQueue() {
  try {
    const queue = syncStoredQueue();
    if (!hasPendingQueue(queue)) return false;
    document.querySelectorAll('.sheet-layer:not([hidden])').forEach((sheet) => closeSheet(sheet.id, false));
    showScreen('queue');
    showToast('请先完成或取消当前发送');
  } catch (error) {
    showToast('无法读取发送状态，请刷新后再试', 'warning');
  }
  return true;
}

// 写入 localStorage 后立即进入待发送队列状态页。
function sendToStudio() {
  if (resumePendingQueue()) return;
  const selected = getSelectedTransferableVideos();
  if (!selected.length) {
    showToast('没有可传输的视频', 'warning');
    return;
  }
  const queue = createSendQueue();
  try {
    localStorage.setItem(QUEUE_STORAGE_KEY, JSON.stringify(queue));
  } catch (error) {
    showToast('无法创建队列，请检查浏览器存储权限', 'danger');
    return;
  }
  state.trusted = true;
  updateTrustedUI();
  state.activeQueue = queue;
  renderQueue(queue);
  closeSheet('studio-sheet', false);
  showScreen('queue');
  showToast(`已创建 ${queue.videos.length} 段视频的待发送队列`);
}

// 取消当前队列，并只把协议中的 status 更新为 cancelled。
function cancelQueue() {
  const queueId = state.activeQueue?.queueId;
  let cancelledQueue;
  try {
    const current = syncStoredQueue();
    if (current?.queueId !== queueId || !hasPendingQueue(current)) return;
    cancelledQueue = { ...current, status: 'cancelled' };
    localStorage.setItem(QUEUE_STORAGE_KEY, JSON.stringify(cancelledQueue));
  } catch (error) {
    showToast('无法更新队列状态', 'danger');
    return;
  }
  state.activeQueue = cancelledQueue;
  renderQueue(cancelledQueue);
  showToast('已取消这次发送');
}

// 将浏览器服务状态转换为对应的连接界面。
function renderBrowserPhase() {
  const phase = state.browserPhase;
  elements.browserHero.className = `service-hero ${phase}`;
  if (phase === 'starting') {
    elements.browserState.innerHTML = '<i></i>正在模拟启动';
    elements.browserStateTitle.textContent = '正在建立本地连接';
    elements.browserStateCopy.textContent = '正在检查 Wi-Fi 和可访问文件，请保持此页面打开。';
  } else if (phase === 'running') {
    elements.browserState.innerHTML = '<i></i>服务运行中';
    elements.browserStateTitle.textContent = '等待电脑浏览器连接';
    elements.browserStateCopy.textContent = '当前展示模拟连接状态，下方地址不提供真实视频下载。';
  } else {
    elements.browserState.innerHTML = `<i></i>${phase === 'stopped-after-run' ? '服务已停止' : '服务未启动'}`;
    elements.browserStateTitle.textContent = phase === 'stopped-after-run' ? '电脑已无法访问本机' : '让电脑直接访问本机';
    elements.browserStateCopy.textContent = '电脑和 iPhone 需连接同一 Wi-Fi。传输时保持跃影相机在前台。';
  }
  const isRunning = phase === 'running';
  const isStarting = phase === 'starting';
  elements.copyAddressButton.disabled = !isRunning;
  elements.browserClient.hidden = !isRunning;
  elements.startBrowserButton.hidden = isRunning || isStarting;
  elements.stopBrowserButton.hidden = !isRunning && !isStarting;
}

// 模拟启动电脑浏览器访问服务及连接反馈。
function startBrowserService() {
  if (state.browserPhase === 'running' || state.browserPhase === 'starting') return;
  window.clearTimeout(state.browserTimer);
  state.browserPhase = 'starting';
  renderBrowserPhase();
  showToast('正在启动本地传输服务', 'warning');
  state.browserTimer = window.setTimeout(() => {
    state.browserPhase = 'running';
    renderBrowserPhase();
    showToast('传输服务已启动，请保持 App 在前台');
  }, 1250);
}

// 停止浏览器服务并清理尚未完成的启动计时。
function stopBrowserService(showFeedback = true) {
  window.clearTimeout(state.browserTimer);
  const wasActive = state.browserPhase === 'running' || state.browserPhase === 'starting';
  state.browserPhase = 'stopped-after-run';
  renderBrowserPhase();
  if (showFeedback && wasActive) showToast('浏览器传输服务已停止', 'danger');
}

// 复制模拟访问地址并提供明确成功反馈。
async function copyBrowserAddress() {
  if (state.browserPhase !== 'running') return;
  const address = document.getElementById('browser-address').textContent;
  try {
    await navigator.clipboard.writeText(address);
  } catch (error) {
    showToast('复制失败，请手动选择地址复制', 'warning');
    return;
  }
  showToast('演示地址已复制，不提供真实下载');
  elements.copyAddressButton.textContent = '已复制';
  window.setTimeout(() => { elements.copyAddressButton.textContent = '复制地址'; }, 1800);
}

// 从 localStorage 恢复仍需展示的 Studio 队列。
function restoreQueue() {
  try {
    syncStoredQueue();
  } catch (error) {
    showToast('无法读取已有发送状态，请刷新后再试', 'warning');
  }
}

// 处理卡片详情、单选和批量选择操作。
function bindLibraryEvents() {
  elements.videoList.addEventListener('click', (event) => {
    const detailButton = event.target.closest('[data-open-video]');
    if (detailButton) openVideoDetail(detailButton.dataset.openVideo);
  });
  elements.videoList.addEventListener('change', (event) => {
    const checkbox = event.target.closest('[data-select-video]');
    if (!checkbox) return;
    if (checkbox.checked) state.selectedIds.add(checkbox.dataset.selectVideo);
    else state.selectedIds.delete(checkbox.dataset.selectVideo);
    renderVideos();
    updateSelectionUI();
  });
  document.getElementById('select-all-button').addEventListener('click', () => {
    videos.filter((video) => video.status === 'ready').forEach((video) => state.selectedIds.add(video.id));
    renderVideos();
    updateSelectionUI();
    showToast('已选中全部可传输视频');
  });
  document.getElementById('clear-selection-button').addEventListener('click', () => {
    state.selectedIds.clear();
    renderVideos();
    updateSelectionUI();
    showToast('已清空选择');
  });
  document.getElementById('detail-select-button').addEventListener('click', () => {
    const video = videos.find((item) => item.id === state.detailVideoId);
    if (!video || video.status !== 'ready') return;
    if (state.selectedIds.has(video.id)) state.selectedIds.delete(video.id);
    else state.selectedIds.add(video.id);
    renderVideos();
    updateSelectionUI();
    closeSheet('detail-sheet');
    document.querySelector(`[data-open-video="${video.id}"]`)?.focus();
  });
}

// 绑定所有弹层、传输模式和可信电脑操作。
function bindTransferEvents() {
  elements.openTransferButton.addEventListener('click', () => {
    if (resumePendingQueue()) return;
    const selected = getSelectedTransferableVideos();
    const bytes = selected.reduce((sum, video) => sum + video.sizeBytes, 0);
    document.getElementById('sheet-selected-summary').textContent = `${selected.length} 段 / ${formatBytes(bytes)}`;
    openSheet('transfer-sheet');
  });
  document.querySelectorAll('[data-close-sheet]').forEach((button) => button.addEventListener('click', () => closeSheet(button.dataset.closeSheet)));
  document.getElementById('choose-studio-button').addEventListener('click', openStudioConfirmation);
  document.getElementById('studio-sheet-back').addEventListener('click', () => {
    closeSheet('studio-sheet', false);
    openSheet('transfer-sheet');
  });
  document.getElementById('choose-browser-button').addEventListener('click', () => {
    closeSheet('transfer-sheet', false);
    showScreen('browser');
    renderBrowserPhase();
  });
  document.getElementById('send-to-studio-button').addEventListener('click', sendToStudio);
  document.getElementById('open-trusted-button').addEventListener('click', () => openSheet('trusted-sheet'));
  elements.revokeTrustButton.addEventListener('click', () => {
    if (!state.trusted) return;
    state.trusted = false;
    updateTrustedUI();
    showToast('已撤销对 Mac Studio 的信任', 'danger');
  });
  elements.cancelQueueButton.addEventListener('click', cancelQueue);
  document.getElementById('resume-queue-button').addEventListener('click', () => {
    try {
      if (syncStoredQueue()) showScreen('queue');
    } catch (error) {
      showToast('无法读取发送状态，请刷新后再试', 'warning');
    }
  });
}

// 绑定浏览器服务、返回动作和后台中断反馈。
function bindStatusEvents() {
  document.addEventListener('keydown', (event) => {
    const sheet = document.querySelector('.sheet-layer:not([hidden])');
    if (!sheet) return;
    if (event.key === 'Escape') closeSheet(sheet.id);
    if (event.key !== 'Tab') return;
    const controls = [...sheet.querySelectorAll('button:not(.sheet-backdrop):not(:disabled), a[href], input:not(:disabled), summary, video[controls]')].filter((control) => control.getClientRects().length);
    const first = controls[0];
    const last = controls[controls.length - 1];
    if (event.shiftKey && document.activeElement === first) {
      event.preventDefault();
      last?.focus();
    } else if (!event.shiftKey && document.activeElement === last) {
      event.preventDefault();
      first?.focus();
    }
  });
  elements.startBrowserButton.addEventListener('click', startBrowserService);
  elements.stopBrowserButton.addEventListener('click', () => stopBrowserService(true));
  elements.copyAddressButton.addEventListener('click', copyBrowserAddress);
  document.querySelectorAll('[data-back="library"]').forEach((button) => button.addEventListener('click', () => {
    if (!document.getElementById('screen-browser').hidden && ['running', 'starting'].includes(state.browserPhase)) stopBrowserService(true);
    showScreen('library');
  }));
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) elements.detailPlayer.pause();
    if (document.hidden && ['running', 'starting'].includes(state.browserPhase)) {
      stopBrowserService(false);
      state.stoppedInBackground = true;
    } else if (!document.hidden && state.stoppedInBackground) {
      state.stoppedInBackground = false;
      showToast('App 曾进入后台，浏览器服务已停止', 'warning');
    }
  });
}

// 监听 Mac 原型对队列状态的跨页面更新并同步 iPhone 界面。
function bindQueueStorageSync() {
  window.addEventListener('storage', (event) => {
    if (event.key !== QUEUE_STORAGE_KEY) return;
    try {
      const previous = state.activeQueue;
      const updatedQueue = syncStoredQueue();
      if (updatedQueue?.queueId === previous?.queueId && updatedQueue?.status !== previous?.status) {
        if (updatedQueue.status === 'receiving') showToast('Mac Studio 已开始接收视频');
        if (updatedQueue.status === 'completed') showToast('Mac Studio 已完成全部接收');
      }
    } catch (error) {
      showToast('收到无法识别的队列状态', 'warning');
    }
  });
}

// 初始化原型数据、状态和全部交互。
function initializePrototype() {
  renderVideos();
  updateSelectionUI();
  updateTrustedUI();
  renderBrowserPhase();
  bindLibraryEvents();
  bindPlaybackEvents();
  bindTransferEvents();
  bindStatusEvents();
  bindQueueStorageSync();
  restoreQueue();
}

initializePrototype();
