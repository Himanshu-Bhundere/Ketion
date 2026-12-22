import assert from 'node:assert/strict';
import {
  existsSync,
  mkdtempSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

const tempDir = mkdtempSync(join(tmpdir(), 'ketion-publish-test-'));
process.env.DATA_DIR = tempDir;
process.env.PORT = '0';
process.env.HOST = '127.0.0.1';
process.env.PUBLISH_API_KEY = 'test-secret-key-12345';
process.env.MEDIA_LIMIT_BYTES = String(5000);
process.env.PUBLIC_BASE_URL = 'https://ketion-pages.duckdns.org';

const { server, db, runMaintenanceSweep } = await import('./server.mjs');
await new Promise((r) => (server.listening ? r() : server.once('listening', r)));
const { port } = server.address();
const BASE = `http://127.0.0.1:${port}`;
const AUTH = { Authorization: 'Bearer test-secret-key-12345' };

test.after(() => {
  server.close();
  db.close();
  rmSync(tempDir, { recursive: true, force: true });
});

test('healthz, robots.txt, and strict 404 on root and invalid slug', async () => {
  const hz = await fetch(`${BASE}/healthz`);
  assert.equal(hz.status, 200);
  assert.deepEqual(await hz.json(), { ok: true });

  const robots = await fetch(`${BASE}/robots.txt`);
  assert.equal(robots.status, 200);
  assert.match(await robots.text(), /Disallow: \//);

  const root = await fetch(`${BASE}/`);
  assert.equal(root.status, 404);
  assert.match(root.headers.get('x-robots-tag') ?? '', /noindex/);

  const badSlug = await fetch(`${BASE}/p/not-a-valid-slug`);
  assert.equal(badSlug.status, 404);
});

test('auth guard rejects missing or wrong API key', async () => {
  const r1 = await fetch(`${BASE}/api/quota`);
  assert.equal(r1.status, 401);

  const r2 = await fetch(`${BASE}/api/quota`, {
    headers: { Authorization: 'Bearer wrong' },
  });
  assert.equal(r2.status, 401);
});

test('upload, dedup, quota enforcement, range streaming, publish, XSS escape, unpublish cleanup', async () => {
  const payload = Buffer.from('0123456789abcdef'.repeat(4)); // 64 bytes
  const up1 = await fetch(`${BASE}/api/media/upload`, {
    method: 'PUT',
    headers: {
      ...AUTH,
      'Content-Type': 'text/plain',
      'x-file-name': encodeURIComponent('sample.txt'),
      'x-sha256': 'a'.repeat(64),
    },
    body: payload,
  });
  assert.equal(up1.status, 201);
  const { mediaId } = await up1.json();
  assert.ok(mediaId.length >= 16);

  // Deduplicated check
  const up2 = await fetch(`${BASE}/api/media/upload`, {
    method: 'PUT',
    headers: {
      ...AUTH,
      'Content-Type': 'text/plain',
      'x-sha256': 'a'.repeat(64),
    },
    body: payload,
  });
  assert.equal(up2.status, 200);
  const d2 = await up2.json();
  assert.equal(d2.mediaId, mediaId);
  assert.equal(d2.deduplicated, true);

  // Quota check
  const qRes = await fetch(`${BASE}/api/quota`, { headers: AUTH });
  assert.equal(qRes.status, 200);
  const q = await qRes.json();
  assert.equal(q.usedBytes, 64);

  // Exceeding quota returns 507
  const tooBig = await fetch(`${BASE}/api/media/upload`, {
    method: 'PUT',
    headers: {
      ...AUTH,
      'Content-Type': 'application/octet-stream',
      'Content-Length': '6000',
    },
    body: Buffer.alloc(6000),
  });
  assert.equal(tooBig.status, 507);

  // Register Drive fallback media
  const gdRes = await fetch(`${BASE}/api/media/gdrive`, {
    method: 'POST',
    headers: { ...AUTH, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      driveFileId: '1AbCdEfGhIjKlMnOpQrStUvWxYz',
      mimeType: 'video/mp4',
      fileName: 'big.mp4',
      sizeBytes: 2_000_000_000,
    }),
  });
  assert.equal(gdRes.status, 201);
  const gd = await gdRes.json();

  // Publish page with XSS attempt in title & block text
  const pubRes = await fetch(`${BASE}/api/publish`, {
    method: 'POST',
    headers: { ...AUTH, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      pageId: 'page-1',
      title: 'Hello <script>alert(1)</script>',
      icon: '📘',
      accentColor: 'teal',
      fontSize: 'large',
      editorAppearance: 'comfortable',
      themeMode: 'Dark',
      blocks: [
        { type: 'text', headingLevel: 0, spans: [{ text: '</script><img src=x>' }] },
        { type: 'file', mediaId, caption: 'My file' },
        { type: 'video', mediaId: gd.mediaId, caption: 'Big video' },
      ],
    }),
  });
  assert.equal(pubRes.status, 201);
  const pub = await pubRes.json();
  assert.ok(pub.slug.length >= 43);
  assert.equal(pub.url, `https://ketion-pages.duckdns.org/p/${pub.slug}`);

  // View HTML safely escapes script tags & returns 200
  const htmlRes = await fetch(`${BASE}/p/${pub.slug}`);
  assert.equal(htmlRes.status, 200);
  const html = await htmlRes.text();
  assert.ok(!html.includes('<script>alert(1)</script>'));
  assert.ok(html.includes('\\u003c/script\\u003e'));
  assert.ok(html.includes('#009688')); // teal accent

  // Slightly modified slug returns 404
  const tweaked = pub.slug.slice(0, -1) + (pub.slug.endsWith('a') ? 'b' : 'a');
  const tweakRes = await fetch(`${BASE}/p/${tweaked}`);
  assert.equal(tweakRes.status, 404);

  // HTTP Range streaming returns 206 Partial Content
  const rangeRes = await fetch(`${BASE}/api/media/${pub.slug}/${mediaId}`, {
    headers: { Range: 'bytes=0-9' },
  });
  assert.equal(rangeRes.status, 206);
  assert.equal(rangeRes.headers.get('content-range'), 'bytes 0-9/64');
  assert.equal(await rangeRes.text(), '0123456789');

  // Unpublish deletes page + orphan local media + returns removed Drive IDs
  const delRes = await fetch(`${BASE}/api/publish/${pub.slug}`, {
    method: 'DELETE',
    headers: AUTH,
  });
  assert.equal(delRes.status, 200);
  const del = await delRes.json();
  assert.deepEqual(del.removedDriveFileIds, ['1AbCdEfGhIjKlMnOpQrStUvWxYz']);

  assert.equal((await fetch(`${BASE}/p/${pub.slug}`)).status, 404);
  assert.equal((await fetch(`${BASE}/api/media/${pub.slug}/${mediaId}`)).status, 404);

  const qAfter = await (await fetch(`${BASE}/api/quota`, { headers: AUTH })).json();
  assert.equal(qAfter.usedBytes, 0);
  assert.equal(qAfter.pageCount, 0);
});

test('shared media survives partial unpublish, in-flight uploads survive other deletes, and sweep cleans stale orphans/temp files', async () => {
  // Upload shared file used by page-s1 and page-s2
  const sharedBytes = Buffer.from('shared-media-bytes');
  const sharedUp = await fetch(`${BASE}/api/media/upload`, {
    method: 'PUT',
    headers: {
      ...AUTH,
      'Content-Type': 'text/plain',
      'x-file-name': 'shared.txt',
      'x-sha256': 'b'.repeat(64),
    },
    body: sharedBytes,
  });
  assert.equal(sharedUp.status, 201);
  const { mediaId: sharedId } = await sharedUp.json();

  const p1 = await (
    await fetch(`${BASE}/api/publish`, {
      method: 'POST',
      headers: { ...AUTH, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        pageId: 'page-s1',
        title: 'Shared 1',
        blocks: [{ type: 'file', mediaId: sharedId, caption: 'shared' }],
      }),
    })
  ).json();

  const p2 = await (
    await fetch(`${BASE}/api/publish`, {
      method: 'POST',
      headers: { ...AUTH, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        pageId: 'page-s2',
        title: 'Shared 2',
        blocks: [{ type: 'file', mediaId: sharedId, caption: 'shared' }],
      }),
    })
  ).json();

  // Simulate another client uploading media mid-publish (not yet linked to any page)
  const inflightUp = await fetch(`${BASE}/api/media/upload`, {
    method: 'PUT',
    headers: {
      ...AUTH,
      'Content-Type': 'text/plain',
      'x-file-name': 'inflight.txt',
      'x-sha256': 'c'.repeat(64),
    },
    body: Buffer.from('inflight-data'),
  });
  assert.equal(inflightUp.status, 201);
  const { mediaId: inflightId } = await inflightUp.json();

  // Deleting page-s1 must keep BOTH sharedId (used by page-s2) and inflightId (inside grace window)
  const del1 = await fetch(`${BASE}/api/publish/${p1.slug}`, {
    method: 'DELETE',
    headers: AUTH,
  });
  assert.equal(del1.status, 200);
  assert.equal(
    (await fetch(`${BASE}/api/media/${p2.slug}/${sharedId}`)).status,
    200,
  );
  assert.ok(existsSync(join(tempDir, 'media', inflightId)));

  // Deleting page-s2 immediately deletes sharedId while still keeping fresh inflightId
  const del2 = await fetch(`${BASE}/api/publish/${p2.slug}`, {
    method: 'DELETE',
    headers: AUTH,
  });
  assert.equal(del2.status, 200);
  assert.ok(!existsSync(join(tempDir, 'media', sharedId)));
  assert.ok(existsSync(join(tempDir, 'media', inflightId)));

  // Create a stale .part temp file and an untracked ghost file in media/
  const stalePart = join(tempDir, 'tmp', 'abandoned.part');
  const ghostFile = join(tempDir, 'media', 'untracked_ghost_file');
  writeFileSync(stalePart, 'partial');
  writeFileSync(ghostFile, 'ghost');
  const oldDate = new Date(Date.now() - 2 * 60 * 60 * 1000);
  utimesSync(stalePart, oldDate, oldDate);
  utimesSync(ghostFile, oldDate, oldDate);

  // Backdate inflightId row so the sweep treats it as abandoned
  db.prepare('UPDATE media_files SET created_at = ? WHERE id = ?').run(
    oldDate.getTime(),
    inflightId,
  );

  const sweep = runMaintenanceSweep();
  assert.equal(sweep.removedTempFiles, 1);
  assert.equal(sweep.removedUntrackedFiles, 1);
  assert.ok(!existsSync(stalePart));
  assert.ok(!existsSync(ghostFile));
  assert.ok(!existsSync(join(tempDir, 'media', inflightId)));

  const qEnd = await (await fetch(`${BASE}/api/quota`, { headers: AUTH })).json();
  assert.equal(qEnd.usedBytes, 0);
});
