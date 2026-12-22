import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import {
  createReadStream,
  createWriteStream,
  existsSync,
  mkdirSync,
  readdirSync,
  renameSync,
  statSync,
  unlinkSync,
} from 'node:fs';
import { createServer } from 'node:http';
import { basename, join, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { renderNotFoundPage, renderPublishedPage } from './viewer.mjs';

const PORT = Number.parseInt(process.env.PORT ?? '8787', 10);
const HOST = process.env.HOST ?? '127.0.0.1';
const DATA_DIR = resolve(process.env.DATA_DIR ?? '/data/ketion-media');
const MEDIA_DIR = join(DATA_DIR, 'media');
const TMP_DIR = join(DATA_DIR, 'tmp');
const DB_PATH = join(DATA_DIR, 'ketion_publish.db');
const DEFAULT_LIMIT_GB = Number.parseFloat(process.env.MEDIA_LIMIT_GB ?? '90');
const MEDIA_LIMIT_BYTES = Number.parseInt(
  process.env.MEDIA_LIMIT_BYTES ??
    String(Math.floor(DEFAULT_LIMIT_GB * 1024 * 1024 * 1024)),
  10,
);
const PUBLIC_BASE_URL = (
  process.env.PUBLIC_BASE_URL ?? 'https://ketion-pages.duckdns.org'
).replace(/\/+$/, '');
const PUBLISH_API_KEY = process.env.PUBLISH_API_KEY ?? '';
const GOOGLE_DRIVE_API_KEY = process.env.GOOGLE_DRIVE_API_KEY ?? '';
const MAX_JSON_BYTES = 16 * 1024 * 1024; // 16 MB max snapshot JSON
const ORPHAN_GRACE_MS = Number.parseInt(
  process.env.ORPHAN_GRACE_MS ?? String(60 * 60 * 1000),
  10,
); // 1 hour grace window for in-flight uploads
const SWEEP_INTERVAL_MS = Number.parseInt(
  process.env.SWEEP_INTERVAL_MS ?? String(60 * 60 * 1000),
  10,
);

const SLUG_RE = /^[A-Za-z0-9_-]{32,128}$/;
const MEDIA_ID_RE = /^[A-Za-z0-9_-]{16,128}$/;
const DRIVE_ID_RE = /^[A-Za-z0-9_-]{10,128}$/;
const SHA256_RE = /^[a-f0-9]{64}$/i;

mkdirSync(MEDIA_DIR, { recursive: true });
mkdirSync(TMP_DIR, { recursive: true });

const db = new DatabaseSync(DB_PATH);
db.exec(`
  PRAGMA auto_vacuum = INCREMENTAL;
  PRAGMA journal_mode = WAL;
  PRAGMA foreign_keys = ON;
  PRAGMA busy_timeout = 5000;

  CREATE TABLE IF NOT EXISTS published_pages (
    slug TEXT PRIMARY KEY,
    page_id TEXT UNIQUE NOT NULL,
    title TEXT NOT NULL DEFAULT '',
    icon TEXT,
    snapshot_json TEXT NOT NULL,
    accent_color TEXT NOT NULL DEFAULT 'blue',
    font_size TEXT NOT NULL DEFAULT 'medium',
    editor_appearance TEXT NOT NULL DEFAULT 'comfortable',
    theme_mode TEXT NOT NULL DEFAULT 'System',
    published_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  );

  CREATE TABLE IF NOT EXISTS media_files (
    id TEXT PRIMARY KEY,
    sha256 TEXT,
    mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
    file_name TEXT NOT NULL DEFAULT 'file',
    size_bytes INTEGER NOT NULL DEFAULT 0,
    storage_type TEXT NOT NULL CHECK (storage_type IN ('local', 'gdrive')),
    local_path TEXT,
    drive_file_id TEXT,
    created_at INTEGER NOT NULL
  );

  CREATE INDEX IF NOT EXISTS idx_media_sha256 ON media_files(sha256);
  CREATE INDEX IF NOT EXISTS idx_media_drive_id ON media_files(drive_file_id);

  CREATE TABLE IF NOT EXISTS page_media (
    slug TEXT NOT NULL,
    media_id TEXT NOT NULL,
    PRIMARY KEY (slug, media_id),
    FOREIGN KEY (slug) REFERENCES published_pages(slug) ON DELETE CASCADE,
    FOREIGN KEY (media_id) REFERENCES media_files(id) ON DELETE CASCADE
  );
`);

function generateToken(bytes = 32) {
  return randomBytes(bytes).toString('base64url');
}

function setSecurityHeaders(res, { isHtml = false } = {}) {
  res.setHeader('X-Robots-Tag', 'noindex, nofollow, noarchive');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Referrer-Policy', 'no-referrer');
  if (isHtml) {
    res.setHeader(
      'Content-Security-Policy',
      [
        "default-src 'self'",
        "img-src 'self' https: data: blob:",
        "media-src 'self' https: blob:",
        "style-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net",
        "script-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net",
        "font-src 'self' https://cdn.jsdelivr.net data:",
        'frame-src https://drive.google.com https://docs.google.com',
        "connect-src 'self'",
        "object-src 'none'",
        "base-uri 'self'",
        "frame-ancestors 'none'",
      ].join('; '),
    );
  }
}

function sendJson(res, status, payload) {
  const body = JSON.stringify(payload);
  setSecurityHeaders(res);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

function sendHtml(res, status, html) {
  setSecurityHeaders(res, { isHtml: true });
  res.writeHead(status, {
    'Content-Type': 'text/html; charset=utf-8',
    'Content-Length': Buffer.byteLength(html),
    'Cache-Control': 'private, max-age=30',
  });
  res.end(html);
}

function sendError(res, status, message) {
  sendJson(res, status, { error: message });
}

function isAuthorized(req) {
  if (!PUBLISH_API_KEY) return false;
  const authHeader = req.headers.authorization ?? '';
  if (!authHeader.startsWith('Bearer ')) return false;
  const provided = authHeader.slice(7).trim();
  const a = Buffer.from(provided);
  const b = Buffer.from(PUBLISH_API_KEY);
  if (a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}

function requireAuth(req, res) {
  if (!PUBLISH_API_KEY) {
    sendError(res, 503, 'Server PUBLISH_API_KEY is not configured');
    return false;
  }
  if (!isAuthorized(req)) {
    sendError(res, 401, 'Unauthorized');
    return false;
  }
  return true;
}

async function readJsonBody(req, maxBytes = MAX_JSON_BYTES) {
  const chunks = [];
  let total = 0;
  for await (const chunk of req) {
    total += chunk.length;
    if (total > maxBytes) {
      const err = new Error('Payload too large');
      err.statusCode = 413;
      throw err;
    }
    chunks.push(chunk);
  }
  const raw = Buffer.concat(chunks).toString('utf-8');
  if (!raw.trim()) return {};
  return JSON.parse(raw);
}

function sanitizeFileName(name) {
  const base = basename(String(name ?? 'file')).replace(/[\r\n\0"\\]/g, '_');
  const trimmed = base.trim();
  return trimmed.length > 0 ? trimmed.slice(0, 180) : 'file';
}

function sanitizeMimeType(mime) {
  const raw = String(mime ?? '').split(';')[0].trim().toLowerCase();
  if (/^[a-z0-9!#$&^_.+-]+\/[a-z0-9!#$&^_.+-]+$/.test(raw)) {
    return raw;
  }
  return 'application/octet-stream';
}

function getQuotaSnapshot() {
  const usage = db
    .prepare(
      `SELECT COALESCE(SUM(size_bytes), 0) AS used_bytes, COUNT(*) AS file_count
       FROM media_files WHERE storage_type = 'local'`,
    )
    .get();
  const pageCountRow = db
    .prepare('SELECT COUNT(*) AS page_count FROM published_pages')
    .get();
  const usedBytes = Number(usage?.used_bytes ?? 0);
  const fileCount = Number(usage?.file_count ?? 0);
  const pageCount = Number(pageCountRow?.page_count ?? 0);
  const percentUsed =
    MEDIA_LIMIT_BYTES > 0 ? (usedBytes / MEDIA_LIMIT_BYTES) * 100 : 100;
  return {
    usedBytes,
    limitBytes: MEDIA_LIMIT_BYTES,
    percentUsed: Math.min(100, Number(percentUsed.toFixed(2))),
    fileCount,
    pageCount,
    driveProxyConfigured: Boolean(GOOGLE_DRIVE_API_KEY),
  };
}

function cleanupOrphanMedia({ maxAgeMs = ORPHAN_GRACE_MS, immediateIds = [] } = {}) {
  const cutoff = Date.now() - Math.max(0, maxAgeMs);
  const immediateSet = new Set(immediateIds.filter((id) => MEDIA_ID_RE.test(id)));

  const orphans = db
    .prepare(
      `SELECT m.id, m.storage_type, m.local_path, m.drive_file_id, m.created_at
       FROM media_files m
       LEFT JOIN page_media pm ON pm.media_id = m.id
       WHERE pm.media_id IS NULL`,
    )
    .all();

  const removedDriveFileIds = [];
  const deleteStmt = db.prepare('DELETE FROM media_files WHERE id = ?');
  let deletedCount = 0;

  for (const row of orphans) {
    // Only delete unreferenced media immediately if it was just detached from
    // an updated/unpublished page; otherwise respect the grace window so
    // concurrent in-flight uploads from another note/device are never deleted.
    if (!immediateSet.has(row.id) && Number(row.created_at ?? 0) > cutoff) {
      continue;
    }
    if (row.storage_type === 'local' && row.local_path) {
      const targetPath = join(MEDIA_DIR, basename(row.local_path));
      try {
        if (existsSync(targetPath)) unlinkSync(targetPath);
      } catch (err) {
        console.error('Failed to delete orphan media file:', targetPath, err);
      }
    } else if (row.storage_type === 'gdrive' && row.drive_file_id) {
      removedDriveFileIds.push(row.drive_file_id);
    }
    deleteStmt.run(row.id);
    deletedCount += 1;
  }

  if (deletedCount > 0) {
    try {
      db.exec('PRAGMA incremental_vacuum(64);');
    } catch {}
  }

  return removedDriveFileIds;
}

function cleanupStaleTempFiles(maxAgeMs = ORPHAN_GRACE_MS) {
  const cutoff = Date.now() - Math.max(0, maxAgeMs);
  let removed = 0;
  try {
    for (const entry of readdirSync(TMP_DIR)) {
      const fullPath = join(TMP_DIR, entry);
      try {
        const stat = statSync(fullPath);
        if (stat.isFile() && stat.mtimeMs <= cutoff) {
          unlinkSync(fullPath);
          removed += 1;
        }
      } catch {}
    }
  } catch (err) {
    console.error('Failed to sweep stale temp files:', err);
  }
  return removed;
}

function cleanupUntrackedMediaFiles(maxAgeMs = ORPHAN_GRACE_MS) {
  const cutoff = Date.now() - Math.max(0, maxAgeMs);
  const tracked = new Set(
    db
      .prepare(
        `SELECT local_path FROM media_files
         WHERE storage_type = 'local' AND local_path IS NOT NULL`,
      )
      .all()
      .map((r) => basename(r.local_path)),
  );
  let removed = 0;
  try {
    for (const entry of readdirSync(MEDIA_DIR)) {
      if (tracked.has(entry)) continue;
      const fullPath = join(MEDIA_DIR, entry);
      try {
        const stat = statSync(fullPath);
        if (stat.isFile() && stat.mtimeMs <= cutoff) {
          unlinkSync(fullPath);
          removed += 1;
        }
      } catch {}
    }
  } catch (err) {
    console.error('Failed to sweep untracked media files:', err);
  }
  return removed;
}

function runMaintenanceSweep(options = {}) {
  const maxAgeMs = options.maxAgeMs ?? ORPHAN_GRACE_MS;
  const removedDriveFileIds = cleanupOrphanMedia({ maxAgeMs });
  const removedTempFiles = cleanupStaleTempFiles(maxAgeMs);
  const removedUntrackedFiles = cleanupUntrackedMediaFiles(maxAgeMs);
  return { removedDriveFileIds, removedTempFiles, removedUntrackedFiles };
}

function parseSingleRange(rangeHeader, totalSize) {
  if (!rangeHeader || !rangeHeader.startsWith('bytes=')) return null;
  const spec = rangeHeader.slice(6).split(',')[0].trim();
  const [startStr, endStr] = spec.split('-');
  if (startStr === undefined || endStr === undefined) return null;

  let start;
  let end;
  if (startStr === '' && endStr !== '') {
    const suffix = Number.parseInt(endStr, 10);
    if (Number.isNaN(suffix) || suffix <= 0) return null;
    start = Math.max(0, totalSize - suffix);
    end = totalSize - 1;
  } else {
    start = Number.parseInt(startStr, 10);
    end = endStr === '' ? totalSize - 1 : Number.parseInt(endStr, 10);
    if (
      Number.isNaN(start) ||
      Number.isNaN(end) ||
      start < 0 ||
      end < start ||
      start >= totalSize
    ) {
      return null;
    }
    end = Math.min(end, totalSize - 1);
  }
  return { start, end };
}

function streamLocalFile(req, res, filePath, row) {
  if (!existsSync(filePath)) {
    return sendError(res, 404, 'Media file missing on server');
  }
  const stat = statSync(filePath);
  const totalSize = stat.size;
  const mimeType = sanitizeMimeType(row.mime_type);
  const fileName = sanitizeFileName(row.file_name);
  const inlineSafe =
    mimeType.startsWith('image/') ||
    mimeType.startsWith('video/') ||
    mimeType.startsWith('audio/') ||
    mimeType === 'application/pdf';
  const disposition = inlineSafe ? 'inline' : 'attachment';

  setSecurityHeaders(res);
  res.setHeader('Content-Type', mimeType);
  res.setHeader(
    'Content-Disposition',
    `${disposition}; filename="${fileName.replace(/"/g, '')}"`,
  );
  res.setHeader('Accept-Ranges', 'bytes');
  res.setHeader('Cache-Control', 'private, max-age=3600');

  if (req.method === 'HEAD') {
    res.setHeader('Content-Length', totalSize);
    res.writeHead(200);
    res.end();
    return;
  }

  const rangeHeader = req.headers.range;
  if (rangeHeader) {
    const parsed = parseSingleRange(rangeHeader, totalSize);
    if (!parsed) {
      res.writeHead(416, { 'Content-Range': `bytes */${totalSize}` });
      res.end();
      return;
    }
    const { start, end } = parsed;
    res.writeHead(206, {
      'Content-Range': `bytes ${start}-${end}/${totalSize}`,
      'Content-Length': end - start + 1,
    });
    const stream = createReadStream(filePath, { start, end });
    stream.on('error', () => res.destroy());
    req.on('close', () => stream.destroy());
    stream.pipe(res);
    return;
  }

  res.writeHead(200, { 'Content-Length': totalSize });
  const stream = createReadStream(filePath);
  stream.on('error', () => res.destroy());
  req.on('close', () => stream.destroy());
  stream.pipe(res);
}

async function proxyGoogleDriveFile(req, res, row) {
  if (!row.drive_file_id || !DRIVE_ID_RE.test(row.drive_file_id)) {
    return sendError(res, 404, 'Invalid Drive file reference');
  }
  if (!GOOGLE_DRIVE_API_KEY) {
    return sendJson(res, 502, {
      error: 'GOOGLE_DRIVE_API_KEY is not configured on the publish server',
      driveFileId: row.drive_file_id,
    });
  }

  const upstreamUrl = new URL(
    `https://www.googleapis.com/drive/v3/files/${encodeURIComponent(row.drive_file_id)}`,
  );
  upstreamUrl.searchParams.set('alt', 'media');
  upstreamUrl.searchParams.set('key', GOOGLE_DRIVE_API_KEY);

  const headers = {};
  if (req.headers.range) {
    headers.Range = req.headers.range;
  }

  const abortController = new AbortController();
  req.on('close', () => abortController.abort());

  let upstream;
  try {
    upstream = await fetch(upstreamUrl, {
      method: req.method === 'HEAD' ? 'HEAD' : 'GET',
      headers,
      signal: abortController.signal,
    });
  } catch (err) {
    if (abortController.signal.aborted) return;
    console.error('Drive proxy fetch failed:', err);
    return sendError(res, 502, 'Failed to reach Google Drive');
  }

  if (!upstream.ok) {
    const status = upstream.status === 404 ? 404 : upstream.status;
    return sendJson(res, status, {
      error:
        status === 403
          ? 'Google Drive denied or rate-limited this file'
          : 'Failed to stream file from Google Drive',
      driveFileId: row.drive_file_id,
    });
  }

  const mimeType = sanitizeMimeType(
    row.mime_type || upstream.headers.get('content-type'),
  );
  const fileName = sanitizeFileName(row.file_name);
  const inlineSafe =
    mimeType.startsWith('image/') ||
    mimeType.startsWith('video/') ||
    mimeType.startsWith('audio/') ||
    mimeType === 'application/pdf';

  setSecurityHeaders(res);
  res.setHeader('Content-Type', mimeType);
  res.setHeader(
    'Content-Disposition',
    `${inlineSafe ? 'inline' : 'attachment'}; filename="${fileName.replace(/"/g, '')}"`,
  );
  res.setHeader('Accept-Ranges', 'bytes');
  res.setHeader('Cache-Control', 'private, max-age=300');

  for (const h of ['content-length', 'content-range']) {
    const v = upstream.headers.get(h);
    if (v) res.setHeader(h, v);
  }

  res.writeHead(upstream.status);
  if (req.method === 'HEAD' || !upstream.body) {
    res.end();
    return;
  }

  try {
    await pipeline(Readable.fromWeb(upstream.body), res);
  } catch (err) {
    if (!abortController.signal.aborted) {
      res.destroy();
    }
  }
}

function getBaseUrl(req) {
  if (PUBLIC_BASE_URL) return PUBLIC_BASE_URL;
  const proto = req.headers['x-forwarded-proto'] ?? 'https';
  const host = req.headers.host ?? `${HOST}:${PORT}`;
  return `${proto}://${host}`;
}

function extractMediaIds(snapshot) {
  const ids = new Set();
  if (snapshot?.coverMediaId && MEDIA_ID_RE.test(snapshot.coverMediaId)) {
    ids.add(snapshot.coverMediaId);
  }
  const blocks = Array.isArray(snapshot?.blocks) ? snapshot.blocks : [];
  for (const b of blocks) {
    if (b?.mediaId && MEDIA_ID_RE.test(b.mediaId)) {
      ids.add(b.mediaId);
    }
  }
  return [...ids];
}

function buildServerSnapshot(row, baseUrl) {
  const parsed = JSON.parse(row.snapshot_json);
  const mediaRows = db
    .prepare(
      `SELECT m.id, m.mime_type, m.file_name, m.size_bytes, m.storage_type, m.drive_file_id
       FROM media_files m
       INNER JOIN page_media pm ON pm.media_id = m.id
       WHERE pm.slug = ?`,
    )
    .all(row.slug);

  const mediaMap = {};
  for (const m of mediaRows) {
    mediaMap[m.id] = {
      id: m.id,
      mimeType: m.mime_type,
      fileName: m.file_name,
      sizeBytes: m.size_bytes,
      storageType: m.storage_type,
      driveFileId: m.drive_file_id ?? null,
      url: `${baseUrl}/api/media/${encodeURIComponent(row.slug)}/${encodeURIComponent(m.id)}`,
      previewUrl:
        m.storage_type === 'gdrive' && m.drive_file_id
          ? `https://drive.google.com/file/d/${encodeURIComponent(m.drive_file_id)}/preview`
          : null,
    };
  }

  return {
    slug: row.slug,
    title: row.title,
    icon: row.icon,
    accentColor: row.accent_color,
    fontSize: row.font_size,
    editorAppearance: row.editor_appearance,
    themeMode: row.theme_mode,
    publishedAt: row.published_at,
    updatedAt: row.updated_at,
    coverMediaId: parsed.coverMediaId ?? null,
    coverOffset:
      typeof parsed.coverOffset === 'number'
        ? Math.min(1, Math.max(0, parsed.coverOffset))
        : 0.5,
    coverUrl: parsed.coverUrl ?? null,
    blocks: Array.isArray(parsed.blocks) ? parsed.blocks : [],
    media: mediaMap,
  };
}

async function handleRequest(req, res) {
  const url = new URL(req.url ?? '/', `http://${req.headers.host ?? 'localhost'}`);
  const pathname = url.pathname;
  const method = req.method ?? 'GET';

  if (pathname === '/robots.txt' && method === 'GET') {
    setSecurityHeaders(res);
    res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('User-agent: *\nDisallow: /\n');
    return;
  }

  if (pathname === '/healthz' && (method === 'GET' || method === 'HEAD')) {
    return sendJson(res, 200, { ok: true });
  }

  if (pathname === '/api/quota' && method === 'GET') {
    if (!requireAuth(req, res)) return;
    return sendJson(res, 200, getQuotaSnapshot());
  }

  if (pathname === '/api/media/check' && method === 'POST') {
    if (!requireAuth(req, res)) return;
    const body = await readJsonBody(req, 1024 * 1024);
    const checksums = Array.isArray(body?.checksums)
      ? body.checksums
          .map((c) => String(c ?? '').toLowerCase())
          .filter((c) => SHA256_RE.test(c))
      : [];
    const found = {};
    const lookupStmt = db.prepare(
      `SELECT id, storage_type, size_bytes, drive_file_id, mime_type, file_name
       FROM media_files WHERE sha256 = ? ORDER BY created_at DESC LIMIT 1`,
    );
    for (const sum of checksums) {
      const row = lookupStmt.get(sum);
      if (row) {
        if (row.storage_type === 'local') {
          const p = join(MEDIA_DIR, basename(row.local_path ?? row.id));
          if (!existsSync(p)) continue;
        }
        found[sum] = {
          mediaId: row.id,
          storageType: row.storage_type,
          sizeBytes: row.size_bytes,
          driveFileId: row.drive_file_id ?? null,
          mimeType: row.mime_type,
          fileName: row.file_name,
        };
      }
    }
    return sendJson(res, 200, { found });
  }

  if (pathname === '/api/media/upload' && method === 'PUT') {
    if (!requireAuth(req, res)) return;

    const rawSha = String(req.headers['x-sha256'] ?? '').toLowerCase();
    const sha256 = SHA256_RE.test(rawSha) ? rawSha : null;
    const mimeType = sanitizeMimeType(req.headers['content-type']);
    const fileName = sanitizeFileName(
      decodeURIComponent(String(req.headers['x-file-name'] ?? 'file')),
    );
    const contentLength = Number.parseInt(
      String(req.headers['content-length'] ?? '0'),
      10,
    );

    const quota = getQuotaSnapshot();
    if (contentLength > 0 && quota.usedBytes + contentLength > MEDIA_LIMIT_BYTES) {
      return sendJson(res, 507, {
        error: 'Oracle media storage limit reached',
        ...quota,
      });
    }

    if (sha256) {
      const existing = db
        .prepare(
          `SELECT id, storage_type, size_bytes, local_path FROM media_files
           WHERE sha256 = ? AND storage_type = 'local' LIMIT 1`,
        )
        .get(sha256);
      if (
        existing &&
        existsSync(join(MEDIA_DIR, basename(existing.local_path ?? existing.id)))
      ) {
        req.resume();
        return sendJson(res, 200, {
          mediaId: existing.id,
          storageType: 'local',
          sizeBytes: existing.size_bytes,
          deduplicated: true,
        });
      }
    }

    const mediaId = generateToken(24);
    const tmpPath = join(TMP_DIR, `${mediaId}.part`);
    const finalPath = join(MEDIA_DIR, mediaId);
    const hash = createHash('sha256');
    let bytesWritten = 0;

    let writeStream;
    try {
      writeStream = createWriteStream(tmpPath);
      await new Promise((resolveStream, rejectStream) => {
        writeStream.on('error', rejectStream);
        req.on('error', rejectStream);
        req.on('aborted', () =>
          rejectStream(new Error('Upload aborted by client')),
        );
        req.on('data', (chunk) => {
          bytesWritten += chunk.length;
          if (quota.usedBytes + bytesWritten > MEDIA_LIMIT_BYTES) {
            req.destroy(Object.assign(new Error('Storage limit exceeded'), { statusCode: 507 }));
            return;
          }
          hash.update(chunk);
        });
        req.pipe(writeStream);
        writeStream.on('finish', resolveStream);
      });

      const computedSha = sha256 ?? hash.digest('hex');
      renameSync(tmpPath, finalPath);

      db.prepare(
        `INSERT INTO media_files (id, sha256, mime_type, file_name, size_bytes, storage_type, local_path, drive_file_id, created_at)
         VALUES (?, ?, ?, ?, ?, 'local', ?, NULL, ?)`,
      ).run(mediaId, computedSha, mimeType, fileName, bytesWritten, mediaId, Date.now());

      return sendJson(res, 201, {
        mediaId,
        storageType: 'local',
        sizeBytes: bytesWritten,
        sha256: computedSha,
      });
    } catch (err) {
      try {
        writeStream?.destroy();
      } catch {}
      try {
        if (existsSync(tmpPath)) unlinkSync(tmpPath);
      } catch {}
      const status = err?.statusCode === 507 ? 507 : 500;
      return sendError(res, status, err?.message ?? 'Upload failed');
    }
  }

  if (pathname === '/api/media/gdrive' && method === 'POST') {
    if (!requireAuth(req, res)) return;
    const body = await readJsonBody(req, 256 * 1024);
    const driveFileId = String(body?.driveFileId ?? '').trim();
    if (!DRIVE_ID_RE.test(driveFileId)) {
      return sendError(res, 400, 'Invalid driveFileId');
    }
    const rawSha = String(body?.sha256 ?? '').toLowerCase();
    const sha256 = SHA256_RE.test(rawSha) ? rawSha : null;
    const mimeType = sanitizeMimeType(body?.mimeType);
    const fileName = sanitizeFileName(body?.fileName ?? 'file');
    const sizeBytes = Math.max(0, Number.parseInt(String(body?.sizeBytes ?? '0'), 10) || 0);

    const existing = db
      .prepare(
        `SELECT id, size_bytes FROM media_files
         WHERE drive_file_id = ? AND storage_type = 'gdrive' LIMIT 1`,
      )
      .get(driveFileId);
    if (existing) {
      return sendJson(res, 200, {
        mediaId: existing.id,
        storageType: 'gdrive',
        driveFileId,
        sizeBytes: existing.size_bytes,
      });
    }

    const mediaId = generateToken(24);
    db.prepare(
      `INSERT INTO media_files (id, sha256, mime_type, file_name, size_bytes, storage_type, local_path, drive_file_id, created_at)
       VALUES (?, ?, ?, ?, ?, 'gdrive', NULL, ?, ?)`,
    ).run(mediaId, sha256, mimeType, fileName, sizeBytes, driveFileId, Date.now());

    return sendJson(res, 201, {
      mediaId,
      storageType: 'gdrive',
      driveFileId,
      sizeBytes,
    });
  }

  if (pathname === '/api/publish' && method === 'POST') {
    if (!requireAuth(req, res)) return;
    const body = await readJsonBody(req);
    const pageId = String(body?.pageId ?? '').trim();
    if (!pageId || pageId.length > 128) {
      return sendError(res, 400, 'Invalid pageId');
    }

    const title = String(body?.title ?? '').slice(0, 500);
    const icon =
      body?.icon === null || body?.icon === undefined || body.icon === ''
        ? null
        : String(body.icon).slice(0, 32);
    const accentColor = String(body?.accentColor ?? 'blue').slice(0, 32);
    const fontSize = String(body?.fontSize ?? 'medium').slice(0, 32);
    const editorAppearance = String(body?.editorAppearance ?? 'comfortable').slice(0, 32);
    const themeMode = String(body?.themeMode ?? 'System').slice(0, 16);

    const existing = db
      .prepare('SELECT slug, published_at FROM published_pages WHERE page_id = ?')
      .get(pageId);

    const requestedSlug =
      body?.slug && SLUG_RE.test(String(body.slug)) ? String(body.slug) : null;
    const slug = existing?.slug ?? requestedSlug ?? generateToken(32);
    const now = Date.now();
    const publishedAt = existing?.published_at ?? now;

    const snapshotPayload = {
      coverMediaId:
        body?.coverMediaId && MEDIA_ID_RE.test(String(body.coverMediaId))
          ? String(body.coverMediaId)
          : null,
      coverOffset:
        typeof body?.coverOffset === 'number'
          ? Math.min(1, Math.max(0, body.coverOffset))
          : 0.5,
      coverUrl:
        typeof body?.coverUrl === 'string' &&
        (body.coverUrl.startsWith('https://') || body.coverUrl.startsWith('http://'))
          ? body.coverUrl
          : null,
      blocks: Array.isArray(body?.blocks) ? body.blocks : [],
    };
    const snapshotJson = JSON.stringify(snapshotPayload);

    const referencedIds = extractMediaIds(snapshotPayload);
    const checkMediaStmt = db.prepare('SELECT id FROM media_files WHERE id = ?');
    const validMediaIds = referencedIds.filter((id) => Boolean(checkMediaStmt.get(id)));

    let previousMediaIds = [];
    db.exec('BEGIN IMMEDIATE');
    try {
      previousMediaIds = db
        .prepare('SELECT media_id FROM page_media WHERE slug = ?')
        .all(slug)
        .map((r) => r.media_id);

      if (existing) {
        db.prepare(
          `UPDATE published_pages
           SET title = ?, icon = ?, snapshot_json = ?, accent_color = ?, font_size = ?,
               editor_appearance = ?, theme_mode = ?, updated_at = ?
           WHERE slug = ?`,
        ).run(
          title,
          icon,
          snapshotJson,
          accentColor,
          fontSize,
          editorAppearance,
          themeMode,
          now,
          slug,
        );
      } else {
        db.prepare(
          `INSERT INTO published_pages
           (slug, page_id, title, icon, snapshot_json, accent_color, font_size, editor_appearance, theme_mode, published_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ).run(
          slug,
          pageId,
          title,
          icon,
          snapshotJson,
          accentColor,
          fontSize,
          editorAppearance,
          themeMode,
          publishedAt,
          now,
        );
      }

      db.prepare('DELETE FROM page_media WHERE slug = ?').run(slug);
      const insertLink = db.prepare(
        'INSERT OR IGNORE INTO page_media (slug, media_id) VALUES (?, ?)',
      );
      for (const mediaId of validMediaIds) {
        insertLink.run(slug, mediaId);
      }
      db.exec('COMMIT');
    } catch (err) {
      db.exec('ROLLBACK');
      throw err;
    }

    const removedDriveFileIds = cleanupOrphanMedia({
      immediateIds: previousMediaIds,
    });
    const baseUrl = getBaseUrl(req);
    return sendJson(res, existing ? 200 : 201, {
      slug,
      url: `${baseUrl}/p/${slug}`,
      publishedAt,
      updatedAt: now,
      removedDriveFileIds,
    });
  }

  const deleteMatch = pathname.match(/^\/api\/publish\/([^/]+)$/);
  if (deleteMatch && method === 'DELETE') {
    if (!requireAuth(req, res)) return;
    const slug = decodeURIComponent(deleteMatch[1]);
    if (!SLUG_RE.test(slug)) {
      return sendError(res, 404, 'Published page not found');
    }
    const existing = db
      .prepare('SELECT slug FROM published_pages WHERE slug = ?')
      .get(slug);
    if (!existing) {
      return sendError(res, 404, 'Published page not found');
    }
    const previousMediaIds = db
      .prepare('SELECT media_id FROM page_media WHERE slug = ?')
      .all(slug)
      .map((r) => r.media_id);
    db.prepare('DELETE FROM published_pages WHERE slug = ?').run(slug);
    const removedDriveFileIds = cleanupOrphanMedia({
      immediateIds: previousMediaIds,
    });
    return sendJson(res, 200, { ok: true, removedDriveFileIds });
  }

  const apiPageMatch = pathname.match(/^\/api\/p\/([^/]+)$/);
  if (apiPageMatch && method === 'GET') {
    const slug = decodeURIComponent(apiPageMatch[1]);
    if (!SLUG_RE.test(slug)) {
      return sendError(res, 404, 'Published page not found');
    }
    const row = db
      .prepare('SELECT * FROM published_pages WHERE slug = ?')
      .get(slug);
    if (!row) {
      return sendError(res, 404, 'Published page not found');
    }
    return sendJson(res, 200, buildServerSnapshot(row, getBaseUrl(req)));
  }

  const mediaMatch = pathname.match(/^\/api\/media\/([^/]+)\/([^/]+)$/);
  if (mediaMatch && (method === 'GET' || method === 'HEAD')) {
    const slug = decodeURIComponent(mediaMatch[1]);
    const mediaId = decodeURIComponent(mediaMatch[2]);
    if (!SLUG_RE.test(slug) || !MEDIA_ID_RE.test(mediaId)) {
      return sendError(res, 404, 'Media not found');
    }
    const row = db
      .prepare(
        `SELECT m.*
         FROM media_files m
         INNER JOIN page_media pm ON pm.media_id = m.id
         WHERE pm.slug = ? AND m.id = ?`,
      )
      .get(slug, mediaId);
    if (!row) {
      return sendError(res, 404, 'Media not found');
    }
    if (row.storage_type === 'gdrive') {
      await proxyGoogleDriveFile(req, res, row);
      return;
    }
    const localPath = join(MEDIA_DIR, basename(row.local_path ?? row.id));
    streamLocalFile(req, res, localPath, row);
    return;
  }

  const viewMatch = pathname.match(/^\/p\/([^/]+)\/?$/);
  if (viewMatch && method === 'GET') {
    const slug = decodeURIComponent(viewMatch[1]);
    if (!SLUG_RE.test(slug)) {
      return sendHtml(res, 404, renderNotFoundPage());
    }
    const row = db
      .prepare('SELECT * FROM published_pages WHERE slug = ?')
      .get(slug);
    if (!row) {
      return sendHtml(res, 404, renderNotFoundPage());
    }
    const snapshot = buildServerSnapshot(row, getBaseUrl(req));
    return sendHtml(res, 200, renderPublishedPage(snapshot));
  }

  // Nothing else is exposed — strict 404.
  if (method === 'GET' && !pathname.startsWith('/api/')) {
    return sendHtml(res, 404, renderNotFoundPage());
  }
  return sendError(res, 404, 'Not found');
}

const server = createServer((req, res) => {
  handleRequest(req, res).catch((err) => {
    console.error('Unhandled error:', err);
    if (!res.headersSent) {
      const status = err?.statusCode === 413 ? 413 : 500;
      sendError(res, status, status === 413 ? 'Payload too large' : 'Internal server error');
    } else {
      res.destroy();
    }
  });
});

// Allow long-running multi-GB uploads without dropping the connection prematurely.
server.requestTimeout = 0;
server.headersTimeout = 60_000;

runMaintenanceSweep();
if (SWEEP_INTERVAL_MS > 0) {
  setInterval(() => {
    try {
      runMaintenanceSweep();
    } catch (err) {
      console.error('Maintenance sweep failed:', err);
    }
  }, SWEEP_INTERVAL_MS).unref();
}

server.listen(PORT, HOST, () => {
  console.log(
    `Ketion Publish Server listening on http://${HOST}:${PORT} (data: ${DATA_DIR}, limit: ${(MEDIA_LIMIT_BYTES / 1024 ** 3).toFixed(1)} GB)`,
  );
});

export { server, db, runMaintenanceSweep, cleanupOrphanMedia };
