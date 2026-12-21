function escapeHtml(input) {
  return String(input ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function safeJsonForScript(data) {
  return JSON.stringify(data)
    .replace(/</g, '\\u003c')
    .replace(/>/g, '\\u003e')
    .replace(/&/g, '\\u0026')
    .replace(/\u2028/g, '\\u2028')
    .replace(/\u2029/g, '\\u2029');
}

const ACCENT_HEX = {
  blue: '#6200EE',
  purple: '#9C27B0',
  teal: '#009688',
  green: '#4CAF50',
  orange: '#FF9800',
  red: '#F44336',
};

const FONT_SCALE = {
  small: 0.85,
  medium: 1.0,
  large: 1.15,
  extraLarge: 1.3,
};

const CONTENT_MAX_WIDTH = {
  compact: '640px',
  comfortable: '780px',
  wide: '1020px',
  centered: '740px',
};

function extractPlainPreview(blocks) {
  if (!Array.isArray(blocks)) return 'Published with Ketion';
  for (const b of blocks) {
    if (Array.isArray(b?.spans) && b.spans.length > 0) {
      const txt = b.spans
        .map((s) => String(s?.text ?? ''))
        .join('')
        .trim();
      if (txt) return txt.slice(0, 160);
    }
  }
  return 'Published with Ketion';
}

function sharedCss(accentHex, scale, maxWidth) {
  return `
    :root {
      --primary: ${accentHex};
      --secondary: #03DAC6;
      --bg: #F5F5F5;
      --surface: #FFFFFF;
      --surface-alt: #F0F0F4;
      --text: rgba(0, 0, 0, 0.87);
      --text-secondary: rgba(0, 0, 0, 0.54);
      --border: rgba(0, 0, 0, 0.12);
      --code-bg: #F2F3F7;
      --shadow: 0 2px 12px rgba(0, 0, 0, 0.06);
      --scale: ${scale};
      --max-w: ${maxWidth};
    }
    [data-theme="dark"] {
      --bg: #121212;
      --surface: #1E1E1E;
      --surface-alt: #2A2A2E;
      --text: #FFFFFF;
      --text-secondary: rgba(255, 255, 255, 0.7);
      --border: rgba(255, 255, 255, 0.12);
      --code-bg: #26262C;
      --shadow: 0 2px 16px rgba(0, 0, 0, 0.35);
    }
    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      padding: 0;
      background: var(--bg);
      color: var(--text);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
      font-size: calc(15px * var(--scale));
      line-height: 1.65;
      -webkit-font-smoothing: antialiased;
    }
    a {
      color: var(--primary);
      text-decoration: underline;
      text-underline-offset: 2px;
      word-break: break-word;
    }
    a:hover { opacity: 0.85; }
    .topbar {
      position: sticky;
      top: 0;
      z-index: 40;
      height: 52px;
      background: color-mix(in srgb, var(--surface) 90%, transparent);
      backdrop-filter: blur(12px);
      -webkit-backdrop-filter: blur(12px);
      border-bottom: 1px solid var(--border);
      display: flex;
      align-items: center;
      justify-content: space-between;
      padding: 0 16px;
    }
    .topbar-left {
      display: flex;
      align-items: center;
      gap: 8px;
      min-width: 0;
      font-weight: 600;
      font-size: 0.92rem;
    }
    .topbar-title {
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
      max-width: 65vw;
    }
    .icon-btn {
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--text);
      border-radius: 999px;
      height: 34px;
      padding: 0 12px;
      cursor: pointer;
      display: inline-flex;
      align-items: center;
      gap: 6px;
      font-size: 0.82rem;
      font-weight: 500;
    }
    .icon-btn:hover { background: var(--surface-alt); }
    .page-shell {
      max-width: var(--max-w);
      margin: 24px auto 64px;
      background: var(--surface);
      border-radius: 16px;
      box-shadow: var(--shadow);
      overflow: hidden;
    }
    @media (max-width: 640px) {
      .page-shell {
        margin: 0;
        border-radius: 0;
        box-shadow: none;
        min-height: calc(100vh - 52px);
      }
    }
    .cover-wrap {
      width: 100%;
      height: 240px;
      overflow: hidden;
      background: var(--surface-alt);
    }
    @media (max-width: 600px) {
      .cover-wrap { height: 170px; }
    }
    .cover-img {
      width: 100%;
      height: 100%;
      object-fit: cover;
      display: block;
    }
    .content {
      padding: 28px 36px 40px;
    }
    @media (max-width: 600px) {
      .content { padding: 20px 18px 36px; }
    }
    .page-icon {
      font-size: 56px;
      line-height: 1.1;
      margin-bottom: 10px;
      user-select: none;
    }
    .page-title {
      margin: 0 0 22px;
      font-size: calc(36px * var(--scale));
      font-weight: 800;
      letter-spacing: -0.02em;
      line-height: 1.18;
      word-break: break-word;
    }
    .block { margin: 8px 0; }
    .block p { margin: 0; white-space: pre-wrap; word-break: break-word; }
    .block.empty-p { min-height: 0.9em; }
    h1.k-h1 {
      font-size: calc(28px * var(--scale));
      font-weight: 700;
      letter-spacing: -0.015em;
      margin: 22px 0 8px;
      line-height: 1.28;
    }
    h2.k-h2 {
      font-size: calc(22px * var(--scale));
      font-weight: 700;
      margin: 18px 0 6px;
      line-height: 1.32;
    }
    h3.k-h3 {
      font-size: calc(18px * var(--scale));
      font-weight: 600;
      margin: 14px 0 4px;
      line-height: 1.36;
    }
    blockquote.k-quote {
      margin: 10px 0;
      padding: 6px 0 6px 14px;
      border-left: 3px solid var(--primary);
      color: var(--text-secondary);
      font-style: italic;
      white-space: pre-wrap;
    }
    code.inline-code {
      background: var(--code-bg);
      padding: 0.14em 0.4em;
      border-radius: 5px;
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      font-size: 0.88em;
      color: var(--primary);
    }
    .pagelink-pill {
      display: inline-block;
      padding: 1px 8px;
      border-radius: 6px;
      background: color-mix(in srgb, var(--primary) 12%, transparent);
      color: var(--primary);
      font-weight: 500;
      font-size: 0.94em;
    }
    .k-list {
      margin: 4px 0;
      padding-left: 24px;
    }
    .k-list li {
      margin: 4px 0;
      white-space: pre-wrap;
      word-break: break-word;
    }
    .k-checklist {
      list-style: none;
      padding-left: 0;
      margin: 4px 0;
    }
    .k-check-item {
      display: flex;
      align-items: flex-start;
      gap: 10px;
      margin: 6px 0;
    }
    .k-check-box {
      width: 18px;
      height: 18px;
      min-width: 18px;
      margin-top: 3px;
      border-radius: 5px;
      border: 2px solid var(--border);
      display: inline-flex;
      align-items: center;
      justify-content: center;
      font-size: 12px;
      font-weight: 700;
    }
    .k-check-box.checked {
      background: var(--primary);
      border-color: var(--primary);
      color: #fff;
    }
    .k-check-text.checked {
      text-decoration: line-through;
      color: var(--text-secondary);
    }
    details.k-toggle {
      margin: 8px 0;
      border-left: 2px solid var(--border);
      padding-left: 12px;
    }
    details.k-toggle > summary {
      cursor: pointer;
      font-weight: 600;
      list-style: none;
      display: flex;
      align-items: flex-start;
      gap: 6px;
      user-select: none;
    }
    details.k-toggle > summary::-webkit-details-marker { display: none; }
    details.k-toggle > summary::before {
      content: '▸';
      color: var(--text-secondary);
      transition: transform 0.15s ease;
      display: inline-block;
      margin-top: 1px;
    }
    details.k-toggle[open] > summary::before {
      transform: rotate(90deg);
    }
    .k-callout {
      display: flex;
      align-items: flex-start;
      gap: 12px;
      padding: 14px 16px;
      border-radius: 10px;
      margin: 12px 0;
      border: 1px solid var(--border);
      background: var(--surface-alt);
      white-space: pre-wrap;
      word-break: break-word;
    }
    .k-callout-icon { font-size: 1.25em; line-height: 1.3; }
    .k-callout-blue { background: rgba(33,150,243,0.12); border-color: rgba(33,150,243,0.3); }
    .k-callout-green { background: rgba(76,175,80,0.12); border-color: rgba(76,175,80,0.3); }
    .k-callout-yellow { background: rgba(255,193,7,0.14); border-color: rgba(255,193,7,0.35); }
    .k-callout-orange { background: rgba(255,152,0,0.12); border-color: rgba(255,152,0,0.32); }
    .k-callout-red { background: rgba(244,67,54,0.11); border-color: rgba(244,67,54,0.3); }
    .k-callout-purple { background: rgba(156,39,176,0.11); border-color: rgba(156,39,176,0.3); }
    .k-table-wrap {
      overflow-x: auto;
      margin: 14px 0;
      border-radius: 10px;
      border: 1px solid var(--border);
    }
    table.k-table {
      width: 100%;
      border-collapse: collapse;
      font-size: 0.94em;
    }
    table.k-table th, table.k-table td {
      padding: 10px 12px;
      border-bottom: 1px solid var(--border);
      border-right: 1px solid var(--border);
      text-align: left;
      vertical-align: top;
      min-width: 90px;
      white-space: pre-wrap;
    }
    table.k-table th:last-child, table.k-table td:last-child { border-right: none; }
    table.k-table tr:last-child td { border-bottom: none; }
    table.k-table th {
      font-weight: 700;
      background: var(--surface-alt);
    }
    .k-code-card {
      margin: 14px 0;
      border-radius: 10px;
      border: 1px solid var(--border);
      background: var(--code-bg);
      overflow: hidden;
    }
    .k-code-head {
      display: flex;
      justify-content: space-between;
      align-items: center;
      padding: 6px 12px;
      font-size: 0.78rem;
      color: var(--text-secondary);
      border-bottom: 1px solid var(--border);
    }
    .k-code-copy {
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--text);
      border-radius: 6px;
      padding: 3px 9px;
      font-size: 0.75rem;
      cursor: pointer;
    }
    .k-code-card pre {
      margin: 0;
      padding: 14px;
      overflow-x: auto;
      font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
      font-size: 0.88em;
      line-height: 1.55;
    }
    .k-code-card pre.nowrap { white-space: pre; }
    .k-code-card pre.wrap { white-space: pre-wrap; word-break: break-word; }
    hr.k-divider {
      border: none;
      border-top: 1px solid var(--border);
      margin: 22px 0;
    }
    figure.k-figure {
      margin: 16px 0;
      text-align: center;
    }
    figure.k-figure img {
      max-width: 100%;
      height: auto;
      border-radius: 10px;
      cursor: zoom-in;
      border: 1px solid var(--border);
    }
    figure.k-figure figcaption {
      margin-top: 6px;
      font-size: 0.84rem;
      color: var(--text-secondary);
    }
    .k-media-card {
      margin: 14px 0;
      padding: 12px 14px;
      border-radius: 12px;
      border: 1px solid var(--border);
      background: var(--surface-alt);
    }
    .k-media-card video, .k-media-card audio {
      width: 100%;
      border-radius: 8px;
      display: block;
    }
    .k-media-card iframe {
      width: 100%;
      height: 420px;
      border: none;
      border-radius: 8px;
      background: #000;
    }
    .k-file-row {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      flex-wrap: wrap;
    }
    .k-file-meta { min-width: 0; }
    .k-file-name {
      font-weight: 600;
      word-break: break-word;
    }
    .k-file-sub {
      font-size: 0.8rem;
      color: var(--text-secondary);
    }
    .k-btn {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 7px 14px;
      border-radius: 8px;
      background: var(--primary);
      color: #fff !important;
      text-decoration: none;
      font-size: 0.86rem;
      font-weight: 600;
      border: none;
      cursor: pointer;
    }
    .k-btn-outline {
      background: var(--surface);
      color: var(--text) !important;
      border: 1px solid var(--border);
    }
    .k-link-card {
      display: block;
      margin: 12px 0;
      padding: 14px 16px;
      border-radius: 12px;
      border: 1px solid var(--border);
      background: var(--surface);
      text-decoration: none;
      color: var(--text);
      transition: border-color 0.15s ease, transform 0.1s ease;
    }
    .k-link-card:hover {
      border-color: var(--primary);
      transform: translateY(-1px);
    }
    .k-link-title {
      font-weight: 600;
      color: var(--primary);
      margin-bottom: 2px;
    }
    .k-link-desc {
      font-size: 0.86rem;
      color: var(--text-secondary);
      margin-bottom: 4px;
    }
    .k-link-url {
      font-size: 0.78rem;
      color: var(--text-secondary);
      word-break: break-all;
    }
    .k-reminder-pill {
      display: inline-flex;
      align-items: center;
      gap: 8px;
      padding: 8px 12px;
      border-radius: 10px;
      background: color-mix(in srgb, var(--primary) 10%, transparent);
      border: 1px solid color-mix(in srgb, var(--primary) 26%, transparent);
      font-size: 0.9rem;
    }
    .page-footer {
      border-top: 1px solid var(--border);
      margin-top: 32px;
      padding-top: 16px;
      font-size: 0.8rem;
      color: var(--text-secondary);
      display: flex;
      justify-content: space-between;
      flex-wrap: wrap;
      gap: 8px;
    }
    .lightbox {
      position: fixed;
      inset: 0;
      z-index: 100;
      background: rgba(0, 0, 0, 0.88);
      display: none;
      align-items: center;
      justify-content: center;
      padding: 20px;
      cursor: zoom-out;
    }
    .lightbox.open { display: flex; }
    .lightbox img {
      max-width: 96vw;
      max-height: 92vh;
      border-radius: 8px;
    }
    .empty-card {
      max-width: 460px;
      margin: 14vh auto;
      padding: 36px 28px;
      text-align: center;
      background: var(--surface);
      border-radius: 16px;
      box-shadow: var(--shadow);
    }
    .empty-card h1 { margin: 8px 0 10px; font-size: 1.5rem; }
    .empty-card p { margin: 0; color: var(--text-secondary); }
  `;
}

export function renderPublishedPage(snapshot) {
  const accentHex = ACCENT_HEX[snapshot.accentColor] ?? ACCENT_HEX.blue;
  const scale = FONT_SCALE[snapshot.fontSize] ?? 1.0;
  const maxWidth = CONTENT_MAX_WIDTH[snapshot.editorAppearance] ?? '780px';
  const title = snapshot.title?.trim() || 'Untitled';
  const description = extractPlainPreview(snapshot.blocks);
  const initialThemeAttr =
    snapshot.themeMode === 'Dark'
      ? 'dark'
      : snapshot.themeMode === 'Light'
        ? 'light'
        : '';

  const coverObj =
    snapshot.coverMediaId && snapshot.media?.[snapshot.coverMediaId]
      ? snapshot.media[snapshot.coverMediaId]
      : null;
  const ogImage = coverObj?.url ?? snapshot.coverUrl ?? '';

  return `<!DOCTYPE html>
<html lang="en"${initialThemeAttr ? ` data-theme="${initialThemeAttr}"` : ''}>
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="robots" content="noindex, nofollow, noarchive">
  <title>${escapeHtml(snapshot.icon ? `${snapshot.icon} ${title}` : title)} — Ketion</title>
  <meta property="og:title" content="${escapeHtml(title)}">
  <meta property="og:description" content="${escapeHtml(description)}">
  <meta property="og:type" content="article">
  ${ogImage ? `<meta property="og:image" content="${escapeHtml(ogImage)}">` : ''}
  <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css" crossorigin="anonymous">
  <style>${sharedCss(accentHex, scale, maxWidth)}</style>
</head>
<body>
  <header class="topbar">
    <div class="topbar-left">
      ${snapshot.icon ? `<span>${escapeHtml(snapshot.icon)}</span>` : ''}
      <span class="topbar-title">${escapeHtml(title)}</span>
    </div>
    <button id="themeToggle" class="icon-btn" type="button" aria-label="Toggle theme">Theme</button>
  </header>

  <main class="page-shell">
    <div id="coverContainer"></div>
    <article class="content">
      ${snapshot.icon ? `<div class="page-icon">${escapeHtml(snapshot.icon)}</div>` : ''}
      <h1 class="page-title">${escapeHtml(title)}</h1>
      <div id="blocksRoot"></div>
      <footer class="page-footer">
        <span>Published with Ketion</span>
        <span id="updatedStamp"></span>
      </footer>
    </article>
  </main>

  <div id="lightbox" class="lightbox" role="dialog" aria-label="Image preview">
    <img id="lightboxImg" src="" alt="">
  </div>

  <script id="ketion-data" type="application/json">${safeJsonForScript(snapshot)}</script>
  <script src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js" crossorigin="anonymous" defer></script>
  <script src="https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/contrib/auto-render.min.js" crossorigin="anonymous" defer></script>
  <script>
    (function () {
      const data = JSON.parse(document.getElementById('ketion-data').textContent);
      const rootEl = document.documentElement;
      const toggleBtn = document.getElementById('themeToggle');

      function applyTheme(t) {
        rootEl.setAttribute('data-theme', t);
        toggleBtn.textContent = t === 'dark' ? 'Light' : 'Dark';
      }

      const savedTheme = localStorage.getItem('ketion_viewer_theme');
      const prefersDark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
      const fallbackTheme = data.themeMode === 'Dark' ? 'dark' : data.themeMode === 'Light' ? 'light' : (prefersDark ? 'dark' : 'light');
      applyTheme(savedTheme || fallbackTheme);

      toggleBtn.addEventListener('click', function () {
        const next = rootEl.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
        localStorage.setItem('ketion_viewer_theme', next);
        applyTheme(next);
      });

      const updatedEl = document.getElementById('updatedStamp');
      if (data.updatedAt) {
        const d = new Date(data.updatedAt);
        updatedEl.textContent = 'Updated ' + d.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
      }

      function safeUrl(u) {
        if (!u || typeof u !== 'string') return '';
        const t = u.trim();
        if (t.startsWith('https://') || t.startsWith('http://') || t.startsWith('/api/media/') || t.startsWith('mailto:')) return t;
        return '';
      }

      function formatBytes(bytes) {
        const n = Number(bytes) || 0;
        if (n <= 0) return '';
        const units = ['B', 'KB', 'MB', 'GB', 'TB'];
        let i = 0, v = n;
        while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
        return v.toFixed(v >= 100 || i === 0 ? 0 : 1) + ' ' + units[i];
      }

      function renderSpans(container, spans) {
        if (!Array.isArray(spans) || spans.length === 0) return false;
        let hasText = false;
        for (const s of spans) {
          const text = String(s && s.text != null ? s.text : '');
          if (text.length > 0) hasText = true;
          let node = document.createTextNode(text);
          if (s.code) {
            const c = document.createElement('code');
            c.className = 'inline-code';
            c.appendChild(node);
            node = c;
          }
          if (s.bold) { const el = document.createElement('strong'); el.appendChild(node); node = el; }
          if (s.italic) { const el = document.createElement('em'); el.appendChild(node); node = el; }
          if (s.underline) { const el = document.createElement('u'); el.appendChild(node); node = el; }
          if (s.strikethrough) { const el = document.createElement('del'); el.appendChild(node); node = el; }
          if (s.pageLink) {
            const pill = document.createElement('span');
            pill.className = 'pagelink-pill';
            pill.textContent = s.pageLinkTitle || text;
            node = pill;
          } else if (s.link) {
            const href = safeUrl(s.link);
            if (href) {
              const a = document.createElement('a');
              a.href = href;
              a.target = '_blank';
              a.rel = 'noopener noreferrer';
              a.appendChild(node);
              node = a;
            }
          }
          container.appendChild(node);
        }
        return hasText;
      }

      const coverContainer = document.getElementById('coverContainer');
      const coverMedia = data.coverMediaId && data.media ? data.media[data.coverMediaId] : null;
      const coverSrc = safeUrl(coverMedia ? coverMedia.url : data.coverUrl);
      if (coverSrc) {
        const wrap = document.createElement('div');
        wrap.className = 'cover-wrap';
        const img = document.createElement('img');
        img.className = 'cover-img';
        img.src = coverSrc;
        img.alt = 'Cover image';
        const pct = Math.round(((typeof data.coverOffset === 'number' ? data.coverOffset : 0.5) * 100));
        img.style.objectPosition = 'center ' + pct + '%';
        wrap.appendChild(img);
        coverContainer.appendChild(wrap);
      }

      const lightbox = document.getElementById('lightbox');
      const lightboxImg = document.getElementById('lightboxImg');
      lightbox.addEventListener('click', function () {
        lightbox.classList.remove('open');
        lightboxImg.src = '';
      });

      function buildDriveFallbackIframe(parent, previewUrl, label) {
        const safePrev = safeUrl(previewUrl);
        if (!safePrev) return;
        parent.innerHTML = '';
        const info = document.createElement('div');
        info.className = 'k-file-sub';
        info.style.marginBottom = '8px';
        info.textContent = label || 'Playing via Google Drive preview';
        const frame = document.createElement('iframe');
        frame.src = safePrev;
        frame.allow = 'autoplay; fullscreen';
        parent.appendChild(info);
        parent.appendChild(frame);
      }

      const blocksRoot = document.getElementById('blocksRoot');
      const blocks = Array.isArray(data.blocks) ? data.blocks : [];
      const toggleStack = []; // [{ depth, bodyEl }]
      let currentList = null; // { type, depth, el }

      function currentContainer(depth) {
        while (toggleStack.length > 0 && toggleStack[toggleStack.length - 1].depth >= depth) {
          toggleStack.pop();
        }
        return toggleStack.length > 0 ? toggleStack[toggleStack.length - 1].bodyEl : blocksRoot;
      }

      function closeList() {
        currentList = null;
      }

      for (const b of blocks) {
        const depth = Math.max(0, Number(b.depth) || 0);
        const targetParent = currentContainer(depth);
        const indentPx = toggleStack.length > 0
          ? Math.max(0, depth - toggleStack[toggleStack.length - 1].depth - 1) * 20
          : depth * 20;

        if (b.type === 'list') {
          const lt = String(b.listType || 'bullet').toLowerCase();
          if (lt === 'toggle') {
            closeList();
            const details = document.createElement('details');
            details.className = 'k-toggle';
            if (b.isExpanded) details.open = true;
            if (indentPx > 0) details.style.marginLeft = indentPx + 'px';
            const summary = document.createElement('summary');
            const summaryContent = document.createElement('span');
            if (!renderSpans(summaryContent, b.spans)) summaryContent.textContent = 'Toggle';
            summary.appendChild(summaryContent);
            const body = document.createElement('div');
            body.style.marginTop = '6px';
            details.appendChild(summary);
            details.appendChild(body);
            targetParent.appendChild(details);
            toggleStack.push({ depth, bodyEl: body });
            continue;
          }

          if (!currentList || currentList.type !== lt || currentList.depth !== depth || currentList.parent !== targetParent) {
            const listEl = document.createElement(lt === 'numbered' ? 'ol' : 'ul');
            listEl.className = lt === 'checklist' ? 'k-checklist' : 'k-list';
            if (indentPx > 0) listEl.style.marginLeft = indentPx + 'px';
            targetParent.appendChild(listEl);
            currentList = { type: lt, depth, parent: targetParent, el: listEl };
          }

          const li = document.createElement('li');
          if (lt === 'checklist') {
            li.className = 'k-check-item';
            const box = document.createElement('span');
            box.className = 'k-check-box' + (b.checked ? ' checked' : '');
            box.textContent = b.checked ? '✓' : '';
            const txt = document.createElement('span');
            txt.className = 'k-check-text' + (b.checked ? ' checked' : '');
            renderSpans(txt, b.spans);
            li.appendChild(box);
            li.appendChild(txt);
          } else {
            renderSpans(li, b.spans);
          }
          currentList.el.appendChild(li);
          continue;
        }

        closeList();
        const wrap = document.createElement('div');
        wrap.className = 'block';
        if (indentPx > 0) wrap.style.marginLeft = indentPx + 'px';

        if (b.type === 'text') {
          const level = Number(b.headingLevel) || 0;
          if (b.quote) {
            const q = document.createElement('blockquote');
            q.className = 'k-quote';
            renderSpans(q, b.spans);
            wrap.appendChild(q);
          } else if (level >= 1 && level <= 3) {
            const h = document.createElement('h' + level);
            h.className = 'k-h' + level;
            renderSpans(h, b.spans);
            wrap.appendChild(h);
          } else {
            const p = document.createElement('p');
            const has = renderSpans(p, b.spans);
            if (!has) wrap.classList.add('empty-p');
            wrap.appendChild(p);
          }
        } else if (b.type === 'callout') {
          const box = document.createElement('div');
          const c = String(b.color || 'grey').toLowerCase();
          box.className = 'k-callout k-callout-' + c;
          const icon = document.createElement('span');
          icon.className = 'k-callout-icon';
          icon.textContent = b.icon || '💡';
          const textDiv = document.createElement('div');
          renderSpans(textDiv, b.spans);
          box.appendChild(icon);
          box.appendChild(textDiv);
          wrap.appendChild(box);
        } else if (b.type === 'table') {
          const tw = document.createElement('div');
          tw.className = 'k-table-wrap';
          const table = document.createElement('table');
          table.className = 'k-table';
          const rows = Array.isArray(b.rows) ? b.rows : [];
          rows.forEach(function (row, rIdx) {
            const tr = document.createElement('tr');
            const cells = Array.isArray(row) ? row : [];
            cells.forEach(function (cell) {
              const td = document.createElement(rIdx === 0 ? 'th' : 'td');
              if (Array.isArray(cell)) {
                renderSpans(td, cell);
              } else {
                td.textContent = String(cell ?? '');
              }
              tr.appendChild(td);
            });
            table.appendChild(tr);
          });
          tw.appendChild(table);
          wrap.appendChild(tw);
        } else if (b.type === 'code') {
          const card = document.createElement('div');
          card.className = 'k-code-card';
          const head = document.createElement('div');
          head.className = 'k-code-head';
          const lang = document.createElement('span');
          lang.textContent = b.language || 'plaintext';
          const copyBtn = document.createElement('button');
          copyBtn.className = 'k-code-copy';
          copyBtn.type = 'button';
          copyBtn.textContent = 'Copy';
          copyBtn.addEventListener('click', function () {
            navigator.clipboard.writeText(String(b.code || '')).then(function () {
              copyBtn.textContent = 'Copied!';
              setTimeout(function () { copyBtn.textContent = 'Copy'; }, 1500);
            });
          });
          head.appendChild(lang);
          head.appendChild(copyBtn);
          const pre = document.createElement('pre');
          pre.className = b.wrapLines === false ? 'nowrap' : 'wrap';
          const code = document.createElement('code');
          code.textContent = String(b.code || '');
          pre.appendChild(code);
          card.appendChild(head);
          card.appendChild(pre);
          wrap.appendChild(card);
        } else if (b.type === 'divider') {
          const hr = document.createElement('hr');
          hr.className = 'k-divider';
          wrap.appendChild(hr);
        } else if (b.type === 'image') {
          const media = b.mediaId && data.media ? data.media[b.mediaId] : null;
          const src = safeUrl(media ? media.url : b.url);
          if (src) {
            const fig = document.createElement('figure');
            fig.className = 'k-figure';
            const img = document.createElement('img');
            img.src = src;
            img.alt = b.caption || '';
            img.loading = 'lazy';
            img.addEventListener('click', function () {
              lightboxImg.src = src;
              lightboxImg.alt = b.caption || '';
              lightbox.classList.add('open');
            });
            fig.appendChild(img);
            if (b.caption) {
              const cap = document.createElement('figcaption');
              cap.textContent = b.caption;
              fig.appendChild(cap);
            }
            wrap.appendChild(fig);
          }
        } else if (b.type === 'video') {
          const media = b.mediaId && data.media ? data.media[b.mediaId] : null;
          const src = safeUrl(media ? media.url : '');
          if (src) {
            const card = document.createElement('div');
            card.className = 'k-media-card';
            const v = document.createElement('video');
            v.controls = true;
            v.preload = 'metadata';
            v.src = src;
            if (media && media.previewUrl) {
              v.addEventListener('error', function () {
                buildDriveFallbackIframe(card, media.previewUrl, b.caption || media.fileName);
              }, { once: true });
            }
            card.appendChild(v);
            if (b.caption || (media && media.fileName)) {
              const sub = document.createElement('div');
              sub.className = 'k-file-sub';
              sub.style.marginTop = '8px';
              sub.textContent = b.caption || media.fileName;
              card.appendChild(sub);
            }
            wrap.appendChild(card);
          }
        } else if (b.type === 'audio') {
          const media = b.mediaId && data.media ? data.media[b.mediaId] : null;
          const src = safeUrl(media ? media.url : '');
          if (src) {
            const card = document.createElement('div');
            card.className = 'k-media-card';
            if (b.caption || (media && media.fileName)) {
              const titleDiv = document.createElement('div');
              titleDiv.className = 'k-file-name';
              titleDiv.style.marginBottom = '8px';
              titleDiv.textContent = b.caption || media.fileName;
              card.appendChild(titleDiv);
            }
            const a = document.createElement('audio');
            a.controls = true;
            a.preload = 'metadata';
            a.src = src;
            card.appendChild(a);
            wrap.appendChild(card);
          }
        } else if (b.type === 'pdf' || b.type === 'file') {
          const media = b.mediaId && data.media ? data.media[b.mediaId] : null;
          const src = safeUrl(media ? media.url : '');
          if (src) {
            const card = document.createElement('div');
            card.className = 'k-media-card';
            const row = document.createElement('div');
            row.className = 'k-file-row';
            const meta = document.createElement('div');
            meta.className = 'k-file-meta';
            const name = document.createElement('div');
            name.className = 'k-file-name';
            name.textContent = b.caption || (media && media.fileName) || (b.type === 'pdf' ? 'PDF Document' : 'Attachment');
            const sub = document.createElement('div');
            sub.className = 'k-file-sub';
            const parts = [];
            if (b.type === 'pdf') parts.push('PDF');
            if (media && media.sizeBytes) parts.push(formatBytes(media.sizeBytes));
            if (media && media.storageType === 'gdrive') parts.push('Google Drive');
            sub.textContent = parts.join(' • ');
            meta.appendChild(name);
            if (sub.textContent) meta.appendChild(sub);

            const actions = document.createElement('div');
            actions.style.display = 'flex';
            actions.style.gap = '8px';
            if (b.type === 'pdf') {
              const previewBtn = document.createElement('button');
              previewBtn.className = 'k-btn k-btn-outline';
              previewBtn.type = 'button';
              previewBtn.textContent = 'Preview';
              let previewEl = null;
              previewBtn.addEventListener('click', function () {
                if (previewEl) {
                  previewEl.remove();
                  previewEl = null;
                  previewBtn.textContent = 'Preview';
                  return;
                }
                previewEl = document.createElement('iframe');
                previewEl.style.marginTop = '12px';
                previewEl.src = (media && media.previewUrl) ? media.previewUrl : src;
                card.appendChild(previewEl);
                previewBtn.textContent = 'Hide Preview';
              });
              actions.appendChild(previewBtn);
            }
            const dl = document.createElement('a');
            dl.className = 'k-btn';
            dl.href = src;
            dl.target = '_blank';
            dl.rel = 'noopener noreferrer';
            dl.textContent = b.type === 'pdf' ? 'Open' : 'Download';
            actions.appendChild(dl);

            row.appendChild(meta);
            row.appendChild(actions);
            card.appendChild(row);
            wrap.appendChild(card);
          }
        } else if (b.type === 'bookmark' || b.type === 'webLink') {
          const href = safeUrl(b.url);
          if (href) {
            const card = document.createElement('a');
            card.className = 'k-link-card';
            card.href = href;
            card.target = '_blank';
            card.rel = 'noopener noreferrer';
            const t = document.createElement('div');
            t.className = 'k-link-title';
            t.textContent = b.title || b.url;
            card.appendChild(t);
            if (b.description) {
              const d = document.createElement('div');
              d.className = 'k-link-desc';
              d.textContent = b.description;
              card.appendChild(d);
            }
            const u = document.createElement('div');
            u.className = 'k-link-url';
            u.textContent = b.url;
            card.appendChild(u);
            wrap.appendChild(card);
          }
        } else if (b.type === 'reminder') {
          const pill = document.createElement('div');
          pill.className = 'k-reminder-pill';
          pill.textContent = '⏰ ' + (b.title || 'Reminder') + (b.dueAt ? ' — ' + b.dueAt : '');
          wrap.appendChild(pill);
        } else if (b.type === 'pageLink') {
          const pill = document.createElement('span');
          pill.className = 'pagelink-pill';
          pill.textContent = b.title || 'Linked page';
          wrap.appendChild(pill);
        }

        targetParent.appendChild(wrap);
      }

      window.addEventListener('load', function () {
        if (typeof window.renderMathInElement === 'function') {
          try {
            window.renderMathInElement(document.getElementById('blocksRoot'), {
              delimiters: [
                { left: '$$', right: '$$', display: true },
                { left: '$', right: '$', display: false },
                { left: '\\\\(', right: '\\\\)', display: false },
                { left: '\\\\[', right: '\\\\]', display: true }
              ],
              throwOnError: false
            });
          } catch (_) {}
        }
      });
    })();
  </script>
</body>
</html>`;
}

export function renderNotFoundPage() {
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="robots" content="noindex, nofollow, noarchive">
  <title>Page not found — Ketion</title>
  <style>${sharedCss(ACCENT_HEX.blue, 1.0, '780px')}</style>
</head>
<body>
  <main class="empty-card">
    <div style="font-size: 42px;">🔒</div>
    <h1>Page not found</h1>
    <p>This note does not exist, the link is incorrect, or it has been unpublished.</p>
  </main>
  <script>
    if (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) {
      document.documentElement.setAttribute('data-theme', 'dark');
    }
  </script>
</body>
</html>`;
}
