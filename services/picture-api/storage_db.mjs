import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';

const SAFE_SHA_RE = /^[0-9a-f]{64}$/;

function safeJsonParse(raw, fallback) {
  if (!raw) return fallback;
  try {
    return JSON.parse(raw);
  } catch {
    return fallback;
  }
}

/**
 * SQLite WAL metadata & Content-Addressed Storage (CAS) engine built on Node 22+ `node:sqlite`.
 * Zero external npm dependencies; supports:
 * - Global SHA-256 blob deduplication (`blobs`) + hot/cold Google Drive lifecycle
 * - Fast single-row transactional item storage (`library_items`) replacing full-file `catalog.json` rewrites
 * - Resumable 12 GB chunked upload sessions (`upload_sessions`)
 * - Phase 2/3 schema columns ready from day 1 (`user_tags`, `blocked_tags`, `starred`, `send_count`, `dhash`, `quick_tags`)
 */
export class StorageDb {
  constructor(usersRoot) {
    this.usersRoot = path.resolve(usersRoot);
    this.blobsDir = path.join(this.usersRoot, 'blobs');
    this.hotThumbsDir = path.join(this.usersRoot, 'hot_thumbs');
    this.hotPreviewsDir = path.join(this.usersRoot, 'hot_previews');
    this.chunksDir = path.join(this.usersRoot, 'chunks');
    this.dbPath = path.join(this.usersRoot, 'metadata.sqlite');

    fs.mkdirSync(this.usersRoot, { recursive: true });
    fs.mkdirSync(this.blobsDir, { recursive: true });
    fs.mkdirSync(this.hotThumbsDir, { recursive: true });
    fs.mkdirSync(this.hotPreviewsDir, { recursive: true });
    fs.mkdirSync(this.chunksDir, { recursive: true });

    this.db = new DatabaseSync(this.dbPath);
    this.initSchema();
  }

  initSchema() {
    this.db.exec(`
      PRAGMA journal_mode = WAL;
      PRAGMA synchronous = NORMAL;
      PRAGMA foreign_keys = ON;
      PRAGMA busy_timeout = 5000;

      CREATE TABLE IF NOT EXISTS blobs (
        sha256 TEXT PRIMARY KEY,
        ext TEXT NOT NULL,
        mime TEXT NOT NULL,
        media_kind TEXT NOT NULL,
        size_bytes INTEGER NOT NULL,
        dhash TEXT NOT NULL DEFAULT '',
        hot_present INTEGER NOT NULL DEFAULT 1,
        hot_path TEXT NOT NULL DEFAULT '',
        cold_status TEXT NOT NULL DEFAULT 'pending',
        cold_key TEXT NOT NULL DEFAULT '',
        cold_verified_at TEXT NOT NULL DEFAULT '',
        cold_worker TEXT NOT NULL DEFAULT '',
        cold_claimed_at TEXT NOT NULL DEFAULT '',
        cold_attempts INTEGER NOT NULL DEFAULT 0,
        cold_error TEXT NOT NULL DEFAULT '',
        last_accessed_at INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL DEFAULT ''
      );
      CREATE INDEX IF NOT EXISTS idx_blobs_cold ON blobs(cold_status, hot_present);
      CREATE INDEX IF NOT EXISTS idx_blobs_lru ON blobs(hot_present, cold_status, last_accessed_at);

      CREATE TABLE IF NOT EXISTS library_items (
        library_id TEXT NOT NULL,
        id TEXT NOT NULL,
        sha256 TEXT NOT NULL DEFAULT '',
        scope TEXT NOT NULL DEFAULT 'sample',
        pool TEXT NOT NULL DEFAULT 'user_upload',
        folder TEXT NOT NULL DEFAULT '未分类',
        orig_name TEXT NOT NULL DEFAULT '',
        ext TEXT NOT NULL DEFAULT 'jpg',
        mime TEXT NOT NULL DEFAULT 'image/jpeg',
        media_kind TEXT NOT NULL DEFAULT 'image',
        size_bytes INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        w INTEGER NOT NULL DEFAULT 0,
        h INTEGER NOT NULL DEFAULT 0,
        cap TEXT NOT NULL DEFAULT '',
        taken_at_ms INTEGER NOT NULL DEFAULT 0,
        uploaded_at_ms INTEGER NOT NULL DEFAULT 0,
        uploaded_at TEXT NOT NULL DEFAULT '',
        uploaded_by TEXT NOT NULL DEFAULT '',
        cat TEXT NOT NULL DEFAULT '',
        brand TEXT NOT NULL DEFAULT '',
        model TEXT NOT NULL DEFAULT '',
        year TEXT NOT NULL DEFAULT '',
        kit TEXT NOT NULL DEFAULT '',
        parts_json TEXT NOT NULL DEFAULT '[]',
        color TEXT NOT NULL DEFAULT '',
        standalone INTEGER NOT NULL DEFAULT 0,
        summary TEXT NOT NULL DEFAULT '',
        ocr_text TEXT NOT NULL DEFAULT '',
        aliases_json TEXT NOT NULL DEFAULT '[]',
        user_tags_json TEXT NOT NULL DEFAULT '[]',
        blocked_tags_json TEXT NOT NULL DEFAULT '[]',
        dhash TEXT NOT NULL DEFAULT '',
        conf REAL NOT NULL DEFAULT 0,
        has_thumb INTEGER NOT NULL DEFAULT 0,
        has_preview INTEGER NOT NULL DEFAULT 0,
        starred INTEGER NOT NULL DEFAULT 0,
        send_count INTEGER NOT NULL DEFAULT 0,
        last_sent_at_ms INTEGER NOT NULL DEFAULT 0,
        tag_status TEXT NOT NULL DEFAULT 'done',
        tag_attempts INTEGER NOT NULL DEFAULT 0,
        tag_claimed_at TEXT NOT NULL DEFAULT '',
        tag_worker TEXT NOT NULL DEFAULT '',
        tag_model TEXT NOT NULL DEFAULT '',
        tag_error TEXT NOT NULL DEFAULT '',
        tagged_at TEXT NOT NULL DEFAULT '',
        extra_json TEXT NOT NULL DEFAULT '{}',
        PRIMARY KEY (library_id, id)
      );
      CREATE INDEX IF NOT EXISTS idx_items_lib_time ON library_items(library_id, uploaded_at_ms DESC);
      CREATE INDEX IF NOT EXISTS idx_items_sha ON library_items(sha256);
      CREATE INDEX IF NOT EXISTS idx_items_tag ON library_items(tag_status, library_id);

      CREATE TABLE IF NOT EXISTS upload_sessions (
        session_id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        target_lib_ids_json TEXT NOT NULL,
        orig_name TEXT NOT NULL,
        folder TEXT NOT NULL,
        ext TEXT NOT NULL,
        mime TEXT NOT NULL,
        media_kind TEXT NOT NULL,
        total_bytes INTEGER NOT NULL,
        chunk_size INTEGER NOT NULL,
        total_chunks INTEGER NOT NULL,
        expected_sha256 TEXT NOT NULL DEFAULT '',
        width INTEGER NOT NULL DEFAULT 0,
        height INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        taken_at_ms INTEGER NOT NULL DEFAULT 0,
        dhash TEXT NOT NULL DEFAULT '',
        received_chunks_json TEXT NOT NULL DEFAULT '[]',
        temp_file_path TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'uploading',
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_upload_resume ON upload_sessions(user_id, expected_sha256, total_bytes, status);

      CREATE TABLE IF NOT EXISTS legacy_item_prefs (
        library_id TEXT NOT NULL,
        item_id TEXT NOT NULL,
        starred INTEGER NOT NULL DEFAULT 0,
        send_count INTEGER NOT NULL DEFAULT 0,
        last_sent_at_ms INTEGER NOT NULL DEFAULT 0,
        user_tags_json TEXT NOT NULL DEFAULT '[]',
        blocked_tags_json TEXT NOT NULL DEFAULT '[]',
        summary_override TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL DEFAULT '',
        PRIMARY KEY (library_id, item_id)
      );

      CREATE TABLE IF NOT EXISTS quick_tags (
        user_id TEXT NOT NULL,
        tag TEXT NOT NULL,
        group_name TEXT NOT NULL DEFAULT '',
        pinned INTEGER NOT NULL DEFAULT 0,
        use_count INTEGER NOT NULL DEFAULT 1,
        last_used_at_ms INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL DEFAULT '',
        PRIMARY KEY (user_id, tag)
      );

      CREATE TABLE IF NOT EXISTS meta_kv (
        k TEXT PRIMARY KEY,
        v TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS public_shares (
        code TEXT PRIMARY KEY,
        owner_user_id TEXT NOT NULL,
        library_id TEXT NOT NULL,
        item_id TEXT NOT NULL,
        variant TEXT NOT NULL DEFAULT 'preview',
        ext TEXT NOT NULL DEFAULT 'jpg',
        mime TEXT NOT NULL DEFAULT 'image/jpeg',
        is_private_item INTEGER NOT NULL DEFAULT 0,
        title TEXT NOT NULL DEFAULT '',
        expires_at INTEGER NOT NULL DEFAULT 0,
        hit_count INTEGER NOT NULL DEFAULT 0,
        last_hit_at INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL DEFAULT 0,
        revoked_at INTEGER NOT NULL DEFAULT 0
      );
      CREATE INDEX IF NOT EXISTS idx_public_shares_owner ON public_shares(owner_user_id, revoked_at, created_at DESC);
      CREATE INDEX IF NOT EXISTS idx_public_shares_item ON public_shares(library_id, item_id, variant, revoked_at);
    `);

    // Ensure V3 Stage 2 / Stage 3 columns exist on pre-existing SQLite databases
    const qtCols = new Set(this.db.prepare('PRAGMA table_info(quick_tags)').all().map((c) => c.name));
    if (!qtCols.has('group_name')) {
      this.db.exec("ALTER TABLE quick_tags ADD COLUMN group_name TEXT NOT NULL DEFAULT ''");
    }
    if (!qtCols.has('updated_at')) {
      this.db.exec("ALTER TABLE quick_tags ADD COLUMN updated_at TEXT NOT NULL DEFAULT ''");
    }
    const upCols = new Set(this.db.prepare('PRAGMA table_info(upload_sessions)').all().map((c) => c.name));
    if (!upCols.has('dhash')) {
      this.db.exec("ALTER TABLE upload_sessions ADD COLUMN dhash TEXT NOT NULL DEFAULT ''");
    }
  }

  close() {
    try {
      this.db.close();
    } catch {}
  }

  // ==================== CAS Physical Paths ====================

  getBlobFilePath(sha256, ext) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    const cleanExt = String(ext || 'bin').replace(/[^a-z0-9]/gi, '').toLowerCase() || 'bin';
    if (!SAFE_SHA_RE.test(cleanSha)) return null;
    return path.join(this.blobsDir, cleanSha.slice(0, 2), `${cleanSha}.${cleanExt}`);
  }

  getHotThumbPath(sha256) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return null;
    return path.join(this.hotThumbsDir, cleanSha.slice(0, 2), `${cleanSha}.jpg`);
  }

  getHotPreviewPath(sha256) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return null;
    return path.join(this.hotPreviewsDir, cleanSha.slice(0, 2), `${cleanSha}.jpg`);
  }

  // ==================== Blobs (CAS + Hot/Cold Lifecycle) ====================

  getBlob(sha256) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return null;
    return this.db.prepare('SELECT * FROM blobs WHERE sha256 = ?').get(cleanSha) || null;
  }

  upsertBlob({
    sha256,
    ext,
    mime,
    media_kind,
    size_bytes,
    dhash = '',
    hot_present = 1,
    hot_path = '',
    cold_status = 'pending',
    cold_key = '',
    nowMs = Date.now(),
  }) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return null;
    const existing = this.getBlob(cleanSha);
    const nowIso = new Date(nowMs).toISOString();
    if (existing) {
      // Preserve verified archived status if already on Google Drive; revive hot_present if re-uploaded locally!
      const nextHot = hot_present ? 1 : existing.hot_present;
      const nextHotPath = hot_path || existing.hot_path;
      const nextCold = existing.cold_status === 'archived'
        ? 'archived'
        : existing.cold_status === 'delete_pending'
          ? (existing.cold_key ? 'archived' : 'pending')
          : existing.cold_status;
      this.db.prepare(`
        UPDATE blobs
        SET hot_present = ?, hot_path = ?, cold_status = ?, last_accessed_at = ?,
            dhash = CASE WHEN ? != '' THEN ? ELSE dhash END
        WHERE sha256 = ?
      `).run(nextHot, nextHotPath, nextCold, nowMs, dhash, dhash, cleanSha);
      return this.getBlob(cleanSha);
    }

    this.db.prepare(`
      INSERT INTO blobs (
        sha256, ext, mime, media_kind, size_bytes, dhash,
        hot_present, hot_path, cold_status, cold_key, last_accessed_at, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `).run(
      cleanSha,
      ext,
      mime,
      media_kind,
      Number(size_bytes || 0),
      dhash || '',
      hot_present ? 1 : 0,
      hot_path || '',
      cold_status || 'pending',
      cold_key || '',
      nowMs,
      nowIso
    );
    return this.getBlob(cleanSha);
  }

  touchBlobAccess(sha256, nowMs = Date.now()) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return;
    this.db.prepare('UPDATE blobs SET last_accessed_at = ? WHERE sha256 = ?').run(nowMs, cleanSha);
  }

  markBlobHotState(sha256, hotPresent, hotPath = '', nowMs = Date.now()) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return;
    this.db.prepare(
      'UPDATE blobs SET hot_present = ?, hot_path = ?, last_accessed_at = ? WHERE sha256 = ?'
    ).run(hotPresent ? 1 : 0, hotPresent ? hotPath : '', nowMs, cleanSha);
  }

  countActiveLibraryRefsForSha(sha256) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return 0;
    const row = this.db.prepare('SELECT COUNT(*) AS cnt FROM library_items WHERE sha256 = ?').get(cleanSha);
    return Number(row?.cnt || 0);
  }

  markBlobDeletePendingOrRemove(sha256) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return { removedLocal: false, coldPending: false };
    const blob = this.getBlob(cleanSha);
    if (!blob) return { removedLocal: false, coldPending: false };

    let removedLocal = false;
    const localFile = blob.hot_path || this.getBlobFilePath(cleanSha, blob.ext);
    if (localFile && fs.existsSync(localFile)) {
      try {
        fs.unlinkSync(localFile);
        removedLocal = true;
      } catch {}
    }
    const ht = this.getHotThumbPath(cleanSha);
    if (ht && fs.existsSync(ht)) {
      try { fs.unlinkSync(ht); } catch {}
    }
    const hp = this.getHotPreviewPath(cleanSha);
    if (hp && fs.existsSync(hp)) {
      try { fs.unlinkSync(hp); } catch {}
    }

    if (blob.cold_status === 'archived' && blob.cold_key) {
      this.db.prepare(
        "UPDATE blobs SET hot_present = 0, hot_path = '', cold_status = 'delete_pending' WHERE sha256 = ?"
      ).run(cleanSha);
      return { removedLocal, coldPending: true };
    }
    this.db.prepare('DELETE FROM blobs WHERE sha256 = ?').run(cleanSha);
    return { removedLocal, coldPending: false };
  }

  getHotCacheStats() {
    const row = this.db.prepare(`
      SELECT
        COUNT(*) AS total_blobs,
        COALESCE(SUM(CASE WHEN hot_present = 1 THEN size_bytes ELSE 0 END), 0) AS hot_bytes,
        COALESCE(SUM(CASE WHEN hot_present = 1 THEN 1 ELSE 0 END), 0) AS hot_count,
        COALESCE(SUM(CASE WHEN cold_status = 'archived' THEN 1 ELSE 0 END), 0) AS archived_count,
        COALESCE(SUM(CASE WHEN cold_status IN ('pending', 'archiving') THEN 1 ELSE 0 END), 0) AS pending_archive_count,
        COALESCE(SUM(CASE WHEN hot_present = 0 AND cold_status = 'archived' THEN 1 ELSE 0 END), 0) AS cold_only_count,
        COALESCE(SUM(CASE WHEN cold_status = 'archived' THEN size_bytes ELSE 0 END), 0) AS archived_bytes,
        COALESCE(SUM(CASE WHEN cold_status = 'delete_pending' THEN 1 ELSE 0 END), 0) AS delete_pending_count
      FROM blobs
    `).get();
    return {
      total_blobs: Number(row?.total_blobs || 0),
      hot_bytes: Number(row?.hot_bytes || 0),
      hot_count: Number(row?.hot_count || 0),
      archived_count: Number(row?.archived_count || 0),
      archived_bytes: Number(row?.archived_bytes || 0),
      pending_archive_count: Number(row?.pending_archive_count || 0),
      cold_only_count: Number(row?.cold_only_count || 0),
      delete_pending_count: Number(row?.delete_pending_count || 0),
    };
  }

  claimBlobsForColdArchive(limit = 8, workerId = 'sg-gdrive', leaseMs = 20 * 60 * 1000, nowMs = Date.now()) {
    const maxItems = Math.max(1, Math.min(32, Number(limit) || 8));
    const nowIso = new Date(nowMs).toISOString();
    const rows = this.db.prepare(`
      SELECT * FROM blobs
      WHERE hot_present = 1
        AND cold_status IN ('pending', 'archiving', 'failed')
        AND cold_attempts < 5
      ORDER BY size_bytes DESC, created_at ASC
      LIMIT ?
    `).all(maxItems * 3);

    const picked = [];
    for (const r of rows) {
      if (picked.length >= maxItems) break;
      if (r.cold_status === 'archiving') {
        const claimedMs = Date.parse(r.cold_claimed_at || '') || 0;
        if (nowMs - claimedMs < leaseMs) continue;
      }
      const p = r.hot_path || this.getBlobFilePath(r.sha256, r.ext);
      if (!p || !fs.existsSync(p)) continue;
      picked.push(r);
    }

    const upd = this.db.prepare(`
      UPDATE blobs
      SET cold_status = 'archiving', cold_worker = ?, cold_claimed_at = ?, cold_attempts = cold_attempts + 1
      WHERE sha256 = ?
    `);
    for (const r of picked) {
      upd.run(String(workerId || 'sg-gdrive').slice(0, 64), nowIso, r.sha256);
    }
    return picked.map((r) => ({
      sha256: r.sha256,
      ext: r.ext,
      mime: r.mime,
      media_kind: r.media_kind,
      size_bytes: Number(r.size_bytes || 0),
      cold_key: `${r.sha256.slice(0, 2)}/${r.sha256}.${r.ext}`,
      download_url: `/api/cold/blob/${r.sha256}`,
    }));
  }

  ackColdArchive({ sha256, status = 'archived', cold_key = '', verified_sha256 = '', error = '', nowIso = new Date().toISOString() }) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    const blob = this.getBlob(cleanSha);
    if (!blob) return { ok: false, error: 'Blob not found' };

    if (status === 'archived') {
      const vSha = String(verified_sha256 || '').trim().toLowerCase();
      if (vSha !== cleanSha) {
        return { ok: false, error: 'verified_sha256 mismatch; refusing to mark archived' };
      }
      const key = String(cold_key || `${cleanSha.slice(0, 2)}/${cleanSha}.${blob.ext}`).trim();
      this.db.prepare(`
        UPDATE blobs
        SET cold_status = 'archived', cold_key = ?, cold_verified_at = ?, cold_error = ''
        WHERE sha256 = ?
      `).run(key, nowIso, cleanSha);
      return { ok: true, cold_status: 'archived', cold_key: key };
    }

    const nextStatus = Number(blob.cold_attempts || 1) >= 5 ? 'failed' : 'pending';
    this.db.prepare(`
      UPDATE blobs
      SET cold_status = ?, cold_claimed_at = '', cold_error = ?
      WHERE sha256 = ?
    `).run(nextStatus, String(error || 'archive failed').slice(0, 240), cleanSha);
    return { ok: true, cold_status: nextStatus };
  }

  /**
   * Selects hot blobs eligible for LRU eviction from Guangzhou SSD.
   * Safety invariant: ONLY blobs with `hot_present = 1 AND cold_status = 'archived'` can EVER be evicted!
   * Priority keeps starred items, recently uploaded (< protectRecentMs), and recently sent items warm
   * unless `emergency = true` (disk pressure override, still strictly archived-only).
   */
  listEvictableBlobs({ protectRecentMs = 7 * 24 * 60 * 60 * 1000, emergency = false, nowMs = Date.now() } = {}) {
    const cutoff = nowMs - protectRecentMs;
    const rows = this.db.prepare(`
      SELECT
        b.*,
        COALESCE(MAX(li.starred), 0) AS any_starred,
        COALESCE(MAX(li.uploaded_at_ms), 0) AS newest_upload_ms,
        COALESCE(MAX(li.last_sent_at_ms), 0) AS newest_sent_ms,
        COALESCE(SUM(li.send_count), 0) AS total_sends
      FROM blobs b
      LEFT JOIN library_items li ON li.sha256 = b.sha256
      WHERE b.hot_present = 1 AND b.cold_status = 'archived'
      GROUP BY b.sha256
      ORDER BY
        any_starred ASC,
        (CASE WHEN b.size_bytes > 536870912 THEN 0 ELSE 1 END) ASC,
        total_sends ASC,
        b.last_accessed_at ASC
    `).all();

    if (emergency) return rows;
    return rows.filter((r) => {
      if (Number(r.any_starred) > 0) return false;
      // Giant videos (> 512 MiB) are always eligible for cold-offload right after verified archive
      if (Number(r.size_bytes) > 512 * 1024 * 1024) return true;
      if (Number(r.newest_upload_ms) >= cutoff) return false;
      if (Number(r.newest_sent_ms) >= cutoff) return false;
      return true;
    });
  }

  listBlobsPendingColdDelete(limit = 50) {
    return this.db.prepare(`
      SELECT sha256, cold_key, ext, size_bytes
      FROM blobs
      WHERE cold_status = 'delete_pending' AND cold_key != ''
      LIMIT ?
    `).all(Math.max(1, Math.min(200, Number(limit) || 50)));
  }

  ackColdDelete(sha256) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return false;
    const info = this.db.prepare("DELETE FROM blobs WHERE sha256 = ? AND cold_status = 'delete_pending'").run(cleanSha);
    return Number(info.changes || 0) > 0;
  }

  // ==================== Library Items (Replaces catalog.json) ====================

  _rowFromDb(r) {
    if (!r) return null;
    const extra = safeJsonParse(r.extra_json, {});
    return {
      ...extra,
      id: r.id,
      sha256: r.sha256 || '',
      scope: r.scope || 'sample',
      pool: r.pool || 'user_upload',
      folder: r.folder || '未分类',
      orig_name: r.orig_name || '',
      ext: r.ext || 'jpg',
      mime: r.mime || 'image/jpeg',
      media_kind: r.media_kind || 'image',
      size_bytes: Number(r.size_bytes || 0),
      duration_ms: Number(r.duration_ms || 0),
      w: Number(r.w || 0),
      h: Number(r.h || 0),
      cap: r.cap || '',
      taken_at_ms: Number(r.taken_at_ms || 0),
      uploaded_at_ms: Number(r.uploaded_at_ms || 0),
      uploaded_at: r.uploaded_at || '',
      uploaded_by: r.uploaded_by || '',
      cat: r.cat || '',
      brand: r.brand || '',
      model: r.model || '',
      year: r.year || '',
      kit: r.kit || '',
      parts: safeJsonParse(r.parts_json, []),
      color: r.color || '',
      standalone: Boolean(r.standalone),
      summary: r.summary || '',
      ocr_text: r.ocr_text || '',
      aliases: safeJsonParse(r.aliases_json, []),
      user_tags: safeJsonParse(r.user_tags_json, []),
      blocked_tags: safeJsonParse(r.blocked_tags_json, []),
      dhash: r.dhash || '',
      conf: Number(r.conf || 0),
      has_thumb: Boolean(r.has_thumb),
      has_preview: Boolean(r.has_preview),
      starred: Boolean(r.starred),
      send_count: Number(r.send_count || 0),
      last_sent_at_ms: Number(r.last_sent_at_ms || 0),
      tag_status: r.tag_status || 'done',
      tag_attempts: Number(r.tag_attempts || 0),
      tag_claimed_at: r.tag_claimed_at || '',
      tag_worker: r.tag_worker || '',
      tag_model: r.tag_model || '',
      tag_error: r.tag_error || '',
      tagged_at: r.tagged_at || '',
    };
  }

  listLibraryItems(libId) {
    const rows = this.db.prepare(`
      SELECT * FROM library_items
      WHERE library_id = ?
      ORDER BY uploaded_at_ms DESC, rowid DESC
    `).all(libId);
    return rows.map((r) => this._rowFromDb(r));
  }

  getLibraryItem(libId, itemId) {
    const row = this.db.prepare(
      'SELECT * FROM library_items WHERE library_id = ? AND LOWER(id) = LOWER(?)'
    ).get(libId, String(itemId || '').trim());
    return this._rowFromDb(row);
  }

  findNearDuplicateLibraryItem(libId, { origName = '', takenAtMs = 0, dhash = '', sizeBytes = 0, mediaKind = 'image' } = {}) {
    const cleanName = String(origName || '').trim();
    if (!cleanName || mediaKind === 'video') return null;
    const rows = this.db.prepare(
      'SELECT * FROM library_items WHERE library_id = ? AND LOWER(orig_name) = LOWER(?)'
    ).all(libId, cleanName);
    if (!rows || rows.length === 0) return null;

    const normHash = (h) => {
      const s = String(h || '').trim().toLowerCase();
      return /^[0-9a-f]{16}$/.test(s) ? s : '';
    };
    const pop4 = [0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4];
    const hamming = (a, b) => {
      let d = 0;
      for (let i = 0; i < 16; i++) {
        d += pop4[(parseInt(a[i], 16) ^ parseInt(b[i], 16)) & 0xf];
      }
      return d;
    };

    const inHash = normHash(dhash);
    const inTaken = Number(takenAtMs || 0);
    const inSize = Number(sizeBytes || 0);

    for (const raw of rows) {
      const r = this._rowFromDb(raw);
      if (!r || r.media_kind === 'video') continue;
      const rTaken = Number(r.taken_at_ms || 0);
      const timeClose = inTaken <= 946684800000 || rTaken <= 946684800000 || Math.abs(inTaken - rTaken) <= 5000;
      if (!timeClose) continue;
      const rHash = normHash(r.dhash);
      if (inHash && rHash && hamming(inHash, rHash) <= 4) {
        return r;
      }
      if (inSize > 0 && Number(r.size_bytes || 0) === inSize && inTaken > 946684800000 && rTaken > 946684800000) {
        return r;
      }
    }
    return null;
  }

  findLibraryItemByShaOrId(libId, sha256, itemId) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    const cleanId = String(itemId || '').trim().toLowerCase();
    if (cleanSha) {
      const bySha = this.db.prepare(
        'SELECT * FROM library_items WHERE library_id = ? AND LOWER(sha256) = ?'
      ).get(libId, cleanSha);
      if (bySha) return this._rowFromDb(bySha);
    }
    if (cleanId) {
      const byId = this.db.prepare(
        'SELECT * FROM library_items WHERE library_id = ? AND LOWER(id) = ?'
      ).get(libId, cleanId);
      if (byId) return this._rowFromDb(byId);
    }
    return null;
  }

  upsertLibraryItem(libId, row) {
    const uploadedAt = row.uploaded_at || new Date().toISOString();
    const uploadedAtMs = Number(row.uploaded_at_ms || Date.parse(uploadedAt) || Date.now());
    const takenAtMs = Number(row.taken_at_ms || (row.cap ? Date.parse(row.cap) || 0 : 0) || uploadedAtMs);

    const knownKeys = new Set([
      'id', 'sha256', 'scope', 'pool', 'folder', 'orig_name', 'ext', 'mime', 'media_kind',
      'size_bytes', 'duration_ms', 'w', 'h', 'cap', 'taken_at_ms', 'uploaded_at_ms', 'uploaded_at',
      'uploaded_by', 'cat', 'brand', 'model', 'year', 'kit', 'parts', 'color', 'standalone',
      'summary', 'ocr_text', 'aliases', 'user_tags', 'blocked_tags', 'dhash', 'conf',
      'has_thumb', 'has_preview', 'starred', 'send_count', 'last_sent_at_ms',
      'tag_status', 'tag_attempts', 'tag_claimed_at', 'tag_worker', 'tag_model', 'tag_error', 'tagged_at',
      '_idx', '_autoTags', 'owner_id', 'library_id', 'library_name', 'media_origin',
    ]);
    const extra = {};
    for (const [k, v] of Object.entries(row)) {
      if (!knownKeys.has(k) && v !== undefined) extra[k] = v;
    }

    this.db.prepare(`
      INSERT INTO library_items (
        library_id, id, sha256, scope, pool, folder, orig_name, ext, mime, media_kind,
        size_bytes, duration_ms, w, h, cap, taken_at_ms, uploaded_at_ms, uploaded_at, uploaded_by,
        cat, brand, model, year, kit, parts_json, color, standalone, summary, ocr_text,
        aliases_json, user_tags_json, blocked_tags_json, dhash, conf,
        has_thumb, has_preview, starred, send_count, last_sent_at_ms,
        tag_status, tag_attempts, tag_claimed_at, tag_worker, tag_model, tag_error, tagged_at, extra_json
      ) VALUES (
        ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?, ?, ?, ?
      )
      ON CONFLICT(library_id, id) DO UPDATE SET
        sha256 = excluded.sha256,
        scope = excluded.scope,
        pool = excluded.pool,
        folder = excluded.folder,
        orig_name = excluded.orig_name,
        ext = excluded.ext,
        mime = excluded.mime,
        media_kind = excluded.media_kind,
        size_bytes = excluded.size_bytes,
        duration_ms = excluded.duration_ms,
        w = excluded.w,
        h = excluded.h,
        cap = excluded.cap,
        taken_at_ms = excluded.taken_at_ms,
        uploaded_at_ms = excluded.uploaded_at_ms,
        uploaded_at = excluded.uploaded_at,
        uploaded_by = excluded.uploaded_by,
        cat = excluded.cat,
        brand = excluded.brand,
        model = excluded.model,
        year = excluded.year,
        kit = excluded.kit,
        parts_json = excluded.parts_json,
        color = excluded.color,
        standalone = excluded.standalone,
        summary = excluded.summary,
        ocr_text = excluded.ocr_text,
        aliases_json = excluded.aliases_json,
        user_tags_json = excluded.user_tags_json,
        blocked_tags_json = excluded.blocked_tags_json,
        dhash = excluded.dhash,
        conf = excluded.conf,
        has_thumb = excluded.has_thumb,
        has_preview = excluded.has_preview,
        starred = excluded.starred,
        send_count = excluded.send_count,
        last_sent_at_ms = excluded.last_sent_at_ms,
        tag_status = excluded.tag_status,
        tag_attempts = excluded.tag_attempts,
        tag_claimed_at = excluded.tag_claimed_at,
        tag_worker = excluded.tag_worker,
        tag_model = excluded.tag_model,
        tag_error = excluded.tag_error,
        tagged_at = excluded.tagged_at,
        extra_json = excluded.extra_json
    `).run(
      libId,
      String(row.id),
      String(row.sha256 || '').toLowerCase(),
      String(row.scope || 'sample'),
      String(row.pool || 'user_upload'),
      String(row.folder || '未分类'),
      String(row.orig_name || ''),
      String(row.ext || 'jpg'),
      String(row.mime || 'image/jpeg'),
      String(row.media_kind || 'image'),
      Number(row.size_bytes || 0),
      Number(row.duration_ms || 0),
      Number(row.w || 0),
      Number(row.h || 0),
      String(row.cap || ''),
      takenAtMs,
      uploadedAtMs,
      uploadedAt,
      String(row.uploaded_by || ''),
      String(row.cat || ''),
      String(row.brand || ''),
      String(row.model || ''),
      String(row.year || ''),
      String(row.kit || ''),
      JSON.stringify(Array.isArray(row.parts) ? row.parts : []),
      String(row.color || ''),
      row.standalone ? 1 : 0,
      String(row.summary || ''),
      String(row.ocr_text || ''),
      JSON.stringify(Array.isArray(row.aliases) ? row.aliases : []),
      JSON.stringify(Array.isArray(row.user_tags) ? row.user_tags : []),
      JSON.stringify(Array.isArray(row.blocked_tags) ? row.blocked_tags : []),
      this._normalizeDhash(row.dhash),
      Number(row.conf || 0),
      row.has_thumb ? 1 : 0,
      row.has_preview ? 1 : 0,
      row.starred ? 1 : 0,
      Number(row.send_count || 0),
      Number(row.last_sent_at_ms || 0),
      String(row.tag_status || 'done'),
      Number(row.tag_attempts || 0),
      String(row.tag_claimed_at || ''),
      String(row.tag_worker || ''),
      String(row.tag_model || ''),
      String(row.tag_error || ''),
      String(row.tagged_at || ''),
      JSON.stringify(extra)
    );
    return this.getLibraryItem(libId, row.id);
  }

  deleteLibraryItem(libId, itemId) {
    const existing = this.getLibraryItem(libId, itemId);
    if (!existing) return null;
    this.db.prepare('DELETE FROM library_items WHERE library_id = ? AND LOWER(id) = LOWER(?)').run(libId, String(itemId));
    return existing;
  }

  deleteAllLibraryItems(libId) {
    const existing = this.listLibraryItems(libId);
    this.db.prepare('DELETE FROM library_items WHERE library_id = ?').run(libId);
    return existing;
  }

  markItemMediaFlag(libId, itemId, { hasThumb, hasPreview } = {}) {
    const cur = this.getLibraryItem(libId, itemId);
    if (!cur) return false;
    const nextThumb = hasThumb !== undefined ? (hasThumb ? 1 : 0) : (cur.has_thumb ? 1 : 0);
    const nextPreview = hasPreview !== undefined ? (hasPreview ? 1 : 0) : (cur.has_preview ? 1 : 0);
    this.db.prepare(
      'UPDATE library_items SET has_thumb = ?, has_preview = ? WHERE library_id = ? AND LOWER(id) = LOWER(?)'
    ).run(nextThumb, nextPreview, libId, String(itemId));
    return true;
  }

  // ==================== Tagging Queue Queries (Videos Strictly Manual!) ====================

  getTaggingStats(libsMap, leaseMs = 10 * 60 * 1000, nowMs = Date.now()) {
    let pending = 0;
    let processing = 0;
    let done = 0;
    let failed = 0;
    let disabled = 0;
    let manual = 0;
    let recentTaggedAt = '';

    const rows = this.db.prepare(
      'SELECT library_id, media_kind, tag_status, tag_claimed_at, tag_attempts, tagged_at FROM library_items'
    ).all();

    for (const r of rows) {
      const lib = libsMap[r.library_id];
      const aiOn = lib ? (lib.ai_auto_classify !== false && lib.tag_profile !== 'manual_only') : true;
      const st = String(r.tag_status || 'done');
      if (st === 'done') {
        done++;
        if (r.tagged_at && r.tagged_at > recentTaggedAt) recentTaggedAt = r.tagged_at;
      } else if (st === 'manual' || r.media_kind === 'video') {
        manual++;
      } else if (st === 'failed') {
        failed++;
      } else if (st === 'disabled' || !aiOn) {
        disabled++;
      } else if (st === 'processing') {
        const claimedMs = Date.parse(r.tag_claimed_at || '') || 0;
        if (nowMs - claimedMs >= leaseMs && Number(r.tag_attempts || 0) < 3) {
          pending++;
        } else {
          processing++;
        }
      } else {
        pending++;
      }
    }
    return { pending, processing, done, failed, disabled, manual, recent_tagged_at: recentTaggedAt };
  }

  claimPendingTaggingItems(libsMap, limit = 10, workerId = 'worker', leaseMs = 10 * 60 * 1000, nowMs = Date.now()) {
    const maxItems = Math.max(1, Math.min(30, Number(limit) || 10));
    const nowIso = new Date(nowMs).toISOString();

    const rows = this.db.prepare(`
      SELECT * FROM library_items
      WHERE media_kind != 'video'
        AND tag_status IN ('pending', 'processing')
        AND tag_attempts < 3
      ORDER BY uploaded_at_ms ASC, rowid ASC
    `).all();

    const picked = [];
    for (const r of rows) {
      if (picked.length >= maxItems) break;
      const lib = libsMap[r.library_id];
      if (!lib || lib.ai_auto_classify === false || lib.tag_profile === 'manual_only') continue;
      if (r.tag_status === 'processing') {
        const claimedMs = Date.parse(r.tag_claimed_at || '') || 0;
        if (nowMs - claimedMs < leaseMs) continue;
      }
      picked.push({ row: r, lib });
    }

    const upd = this.db.prepare(`
      UPDATE library_items
      SET tag_status = 'processing', tag_claimed_at = ?, tag_worker = ?, tag_attempts = tag_attempts + 1
      WHERE library_id = ? AND id = ?
    `);
    const touchedLibs = new Set();
    for (const p of picked) {
      upd.run(nowIso, String(workerId || 'worker').slice(0, 64), p.row.library_id, p.row.id);
      touchedLibs.add(p.row.library_id);
    }
    return {
      touchedLibs: [...touchedLibs],
      claimed: picked.map(({ row: r, lib }) => ({
        library_id: r.library_id,
        library_name: lib.name,
        owner_id: lib.owner_id,
        tag_profile: lib.tag_profile || (lib.kind === 'legacy_sample' ? 'car_mod' : 'universal'),
        scope: r.scope || (lib.kind === 'legacy_private' ? 'private_family' : 'sample'),
        id: r.id,
        ext: r.ext || 'jpg',
        mime: r.mime || 'image/jpeg',
        media_kind: r.media_kind || 'image',
        folder: r.folder || '',
        orig_name: r.orig_name || '',
        size_bytes: Number(r.size_bytes || 0),
        duration_ms: Number(r.duration_ms || 0),
        has_thumb: Boolean(r.has_thumb),
        has_preview: Boolean(r.has_preview),
        uploaded_at: r.uploaded_at || '',
        media_url: `/api/tagging/media/${r.library_id}/${r.id}?variant=auto`,
        thumb_url: `/api/tagging/media/${r.library_id}/${r.id}?variant=thumb`,
        original_url: `/api/tagging/media/${r.library_id}/${r.id}?variant=original`,
      })),
    };
  }

  // ==================== 12 GB Chunked Resumable Upload Sessions ====================

  createUploadSession({
    userId,
    targetLibIds,
    origName,
    folder,
    ext,
    mime,
    mediaKind,
    totalBytes,
    chunkSize,
    totalChunks,
    expectedSha256 = '',
    width = 0,
    height = 0,
    durationMs = 0,
    takenAtMs = 0,
    dhash = '',
    nowMs = Date.now(),
  }) {
    const sessionId = `up_${crypto.randomBytes(10).toString('hex')}`;
    const tempFilePath = path.join(this.chunksDir, `${sessionId}.part`);
    // Create empty file so random-offset chunk writes (`flags: 'r+'`) work reliably
    fs.closeSync(fs.openSync(tempFilePath, 'w'));

    this.db.prepare(`
      INSERT INTO upload_sessions (
        session_id, user_id, target_lib_ids_json, orig_name, folder, ext, mime, media_kind,
        total_bytes, chunk_size, total_chunks, expected_sha256, width, height, duration_ms, taken_at_ms, dhash,
        received_chunks_json, temp_file_path, status, created_at_ms, updated_at_ms
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '[]', ?, 'uploading', ?, ?)
    `).run(
      sessionId,
      userId,
      JSON.stringify(targetLibIds),
      origName,
      folder,
      ext,
      mime,
      mediaKind,
      Number(totalBytes),
      Number(chunkSize),
      Number(totalChunks),
      String(expectedSha256 || '').toLowerCase(),
      Number(width || 0),
      Number(height || 0),
      Number(durationMs || 0),
      Number(takenAtMs || 0),
      this._normalizeDhash(dhash),
      tempFilePath,
      nowMs,
      nowMs
    );
    return this.getUploadSession(sessionId);
  }

  _hydrateSession(r) {
    if (!r) return null;
    return {
      ...r,
      target_lib_ids: safeJsonParse(r.target_lib_ids_json, []),
      received_chunks: safeJsonParse(r.received_chunks_json, []),
      total_bytes: Number(r.total_bytes || 0),
      chunk_size: Number(r.chunk_size || 0),
      total_chunks: Number(r.total_chunks || 0),
      width: Number(r.width || 0),
      height: Number(r.height || 0),
      duration_ms: Number(r.duration_ms || 0),
      taken_at_ms: Number(r.taken_at_ms || 0),
    };
  }

  getUploadSession(sessionId) {
    const row = this.db.prepare('SELECT * FROM upload_sessions WHERE session_id = ?').get(String(sessionId || ''));
    return this._hydrateSession(row);
  }

  findResumableUploadSession(userId, expectedSha256, totalBytes) {
    const cleanSha = String(expectedSha256 || '').trim().toLowerCase();
    if (!SAFE_SHA_RE.test(cleanSha)) return null;
    const row = this.db.prepare(`
      SELECT * FROM upload_sessions
      WHERE user_id = ? AND expected_sha256 = ? AND total_bytes = ? AND status = 'uploading'
      ORDER BY updated_at_ms DESC LIMIT 1
    `).get(userId, cleanSha, Number(totalBytes));
    const s = this._hydrateSession(row);
    if (s && !fs.existsSync(s.temp_file_path)) {
      this.abortUploadSession(s.session_id);
      return null;
    }
    return s;
  }

  markChunkReceived(sessionId, chunkIndex, nowMs = Date.now()) {
    const s = this.getUploadSession(sessionId);
    if (!s || s.status !== 'uploading') return null;
    const set = new Set(s.received_chunks);
    set.add(Number(chunkIndex));
    const arr = [...set].sort((a, b) => a - b);
    this.db.prepare(
      'UPDATE upload_sessions SET received_chunks_json = ?, updated_at_ms = ? WHERE session_id = ?'
    ).run(JSON.stringify(arr), nowMs, sessionId);
    return { ...s, received_chunks: arr };
  }

  completeUploadSession(sessionId, nowMs = Date.now()) {
    this.db.prepare(
      "UPDATE upload_sessions SET status = 'completed', updated_at_ms = ? WHERE session_id = ?"
    ).run(nowMs, sessionId);
  }

  abortUploadSession(sessionId) {
    const s = this.getUploadSession(sessionId);
    if (s?.temp_file_path && fs.existsSync(s.temp_file_path)) {
      try { fs.unlinkSync(s.temp_file_path); } catch {}
    }
    this.db.prepare('DELETE FROM upload_sessions WHERE session_id = ?').run(String(sessionId || ''));
  }

  purgeStaleUploadSessions(maxAgeMs = 24 * 60 * 60 * 1000, nowMs = Date.now()) {
    const cutoff = nowMs - maxAgeMs;
    const stale = this.db.prepare(
      "SELECT session_id, temp_file_path FROM upload_sessions WHERE status = 'uploading' AND updated_at_ms < ?"
    ).all(cutoff);
    for (const s of stale) {
      if (s.temp_file_path && fs.existsSync(s.temp_file_path)) {
        try { fs.unlinkSync(s.temp_file_path); } catch {}
      }
      this.db.prepare('DELETE FROM upload_sessions WHERE session_id = ?').run(s.session_id);
    }
    return stale.length;
  }

  // ==================== Manual Tags, Blocked Tags, Legacy Prefs & Quick Tags (V3 Stage 2 T2/T6) ====================

  _normalizeDhash(raw) {
    const s = String(raw || '').trim().toLowerCase();
    return /^[0-9a-f]{16}$/.test(s) ? s : '';
  }

  _normalizeTagArray(arr, maxCount = 60, maxLen = 40) {
    if (!Array.isArray(arr)) return [];
    const seen = new Set();
    const out = [];
    for (const raw of arr) {
      const s = String(raw || '').trim().slice(0, maxLen);
      if (!s) continue;
      const key = s.toLowerCase();
      if (seen.has(key)) continue;
      seen.add(key);
      out.push(s);
      if (out.length >= maxCount) break;
    }
    return out;
  }

  _mergeTagList(existing = [], { replace, add, remove } = {}) {
    if (Array.isArray(replace)) {
      return this._normalizeTagArray(replace);
    }
    const rmSet = new Set(
      (Array.isArray(remove) ? remove : [])
        .map((x) => String(x || '').trim().toLowerCase())
        .filter(Boolean)
    );
    const kept = (Array.isArray(existing) ? existing : []).filter(
      (x) => !rmSet.has(String(x || '').trim().toLowerCase())
    );
    const merged = [...kept, ...(Array.isArray(add) ? add : [])];
    return this._normalizeTagArray(merged);
  }

  runInTransaction(fn) {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const res = fn();
      this.db.exec('COMMIT');
      return res;
    } catch (err) {
      try { this.db.exec('ROLLBACK'); } catch {}
      throw err;
    }
  }

  updateItemTags(libId, itemId, patch = {}) {
    const cur = this.getLibraryItem(libId, itemId);
    if (!cur) return null;
    const nextUserTags = this._mergeTagList(cur.user_tags, {
      replace: patch.user_tags,
      add: patch.add_user_tags,
      remove: patch.remove_user_tags,
    });
    const nextBlockedTags = this._mergeTagList(cur.blocked_tags, {
      replace: patch.blocked_tags,
      add: patch.add_blocked_tags,
      remove: patch.remove_blocked_tags,
    });
    const nextSummary = patch.summary !== undefined
      ? String(patch.summary || '').trim().slice(0, 180)
      : cur.summary;

    this.db.prepare(`
      UPDATE library_items
      SET user_tags_json = ?, blocked_tags_json = ?, summary = ?
      WHERE library_id = ? AND LOWER(id) = LOWER(?)
    `).run(
      JSON.stringify(nextUserTags),
      JSON.stringify(nextBlockedTags),
      nextSummary,
      libId,
      String(itemId || '').trim()
    );
    return this.getLibraryItem(libId, itemId);
  }

  batchUpdateItemTags(entries = [], patch = {}) {
    return this.runInTransaction(() => {
      const results = [];
      for (const entry of entries) {
        const libId = String(entry?.library_id || '').trim();
        const itemId = String(entry?.id || entry?.item_id || '').trim().toLowerCase();
        if (!libId || !itemId) {
          results.push({ ok: false, library_id: libId, id: itemId, error: 'Invalid item' });
          continue;
        }
        const existing = this.getLibraryItem(libId, itemId);
        if (existing) {
          const updated = this.updateItemTags(libId, itemId, patch);
          results.push({ ok: true, is_legacy: false, library_id: libId, id: itemId, item: updated });
        } else if (entry.is_legacy) {
          const prefs = this.upsertLegacyItemPrefs(libId, itemId, patch);
          results.push({ ok: true, is_legacy: true, library_id: libId, id: itemId, prefs });
        } else {
          results.push({ ok: false, library_id: libId, id: itemId, error: 'Item not found' });
        }
      }
      return results;
    });
  }

  _hydrateLegacyPrefs(r) {
    if (!r) return null;
    return {
      library_id: r.library_id,
      item_id: r.item_id,
      starred: Boolean(r.starred),
      send_count: Number(r.send_count || 0),
      last_sent_at_ms: Number(r.last_sent_at_ms || 0),
      user_tags: safeJsonParse(r.user_tags_json, []),
      blocked_tags: safeJsonParse(r.blocked_tags_json, []),
      summary_override: r.summary_override || '',
      updated_at: r.updated_at || '',
    };
  }

  getLegacyItemPrefs(libId, itemId) {
    const row = this.db.prepare(
      'SELECT * FROM legacy_item_prefs WHERE library_id = ? AND LOWER(item_id) = LOWER(?)'
    ).get(String(libId || '').trim(), String(itemId || '').trim());
    return this._hydrateLegacyPrefs(row);
  }

  upsertLegacyItemPrefs(libId, itemId, patch = {}) {
    const cleanLib = String(libId || '').trim();
    const cleanId = String(itemId || '').trim().toLowerCase();
    const cur = this.getLegacyItemPrefs(cleanLib, cleanId) || {
      starred: false,
      send_count: 0,
      last_sent_at_ms: 0,
      user_tags: [],
      blocked_tags: [],
      summary_override: '',
    };
    const nextUserTags = this._mergeTagList(cur.user_tags, {
      replace: patch.user_tags,
      add: patch.add_user_tags,
      remove: patch.remove_user_tags,
    });
    const nextBlockedTags = this._mergeTagList(cur.blocked_tags, {
      replace: patch.blocked_tags,
      add: patch.add_blocked_tags,
      remove: patch.remove_blocked_tags,
    });
    const nextSummary = patch.summary !== undefined
      ? String(patch.summary || '').trim().slice(0, 180)
      : patch.summary_override !== undefined
        ? String(patch.summary_override || '').trim().slice(0, 180)
        : cur.summary_override;
    const nextStarred = patch.starred !== undefined ? (patch.starred ? 1 : 0) : (cur.starred ? 1 : 0);
    const nextSendCount = patch.send_count !== undefined ? Number(patch.send_count || 0) : Number(cur.send_count || 0);
    const nextLastSent = patch.last_sent_at_ms !== undefined ? Number(patch.last_sent_at_ms || 0) : Number(cur.last_sent_at_ms || 0);
    const nowIso = new Date().toISOString();

    this.db.prepare(`
      INSERT INTO legacy_item_prefs (
        library_id, item_id, starred, send_count, last_sent_at_ms,
        user_tags_json, blocked_tags_json, summary_override, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(library_id, item_id) DO UPDATE SET
        starred = excluded.starred,
        send_count = excluded.send_count,
        last_sent_at_ms = excluded.last_sent_at_ms,
        user_tags_json = excluded.user_tags_json,
        blocked_tags_json = excluded.blocked_tags_json,
        summary_override = excluded.summary_override,
        updated_at = excluded.updated_at
    `).run(
      cleanLib,
      cleanId,
      nextStarred,
      nextSendCount,
      nextLastSent,
      JSON.stringify(nextUserTags),
      JSON.stringify(nextBlockedTags),
      nextSummary,
      nowIso
    );
    return this.getLegacyItemPrefs(cleanLib, cleanId);
  }

  getAllLegacyItemPrefsMap(libId = '') {
    const cleanLib = String(libId || '').trim();
    const rows = cleanLib
      ? this.db.prepare('SELECT * FROM legacy_item_prefs WHERE library_id = ?').all(cleanLib)
      : this.db.prepare('SELECT * FROM legacy_item_prefs').all();
    const map = new Map();
    for (const r of rows) {
      const h = this._hydrateLegacyPrefs(r);
      const key = cleanLib ? h.item_id.toLowerCase() : `${h.library_id}|${h.item_id.toLowerCase()}`;
      map.set(key, h);
    }
    return map;
  }

  // ==================== Stage 3: Star, Send Frequency Stats & Reset (S4/S5) ====================

  setItemStarred(libId, itemId, starred, isLegacy = false) {
    const cleanLib = String(libId || '').trim();
    const cleanId = String(itemId || '').trim().toLowerCase();
    const flag = starred ? 1 : 0;
    const existing = this.getLibraryItem(cleanLib, cleanId);
    if (existing) {
      this.db.prepare(
        'UPDATE library_items SET starred = ? WHERE library_id = ? AND LOWER(id) = LOWER(?)'
      ).run(flag, cleanLib, cleanId);
      return {
        ok: true,
        is_legacy: false,
        starred: Boolean(flag),
        item: this.getLibraryItem(cleanLib, cleanId),
      };
    }
    if (isLegacy) {
      const prefs = this.upsertLegacyItemPrefs(cleanLib, cleanId, { starred: Boolean(flag) });
      return {
        ok: true,
        is_legacy: true,
        starred: Boolean(prefs.starred),
        prefs,
      };
    }
    return null;
  }

  recordItemsSent(entries = [], nowMs = Date.now()) {
    const ts = Number(nowMs) > 0 ? Number(nowMs) : Date.now();
    return this.runInTransaction(() => {
      const results = [];
      const updLibItem = this.db.prepare(`
        UPDATE library_items
        SET send_count = send_count + 1, last_sent_at_ms = ?
        WHERE library_id = ? AND LOWER(id) = LOWER(?)
      `);
      const touchBlob = this.db.prepare(`
        UPDATE blobs SET last_accessed_at = ? WHERE sha256 = ?
      `);
      for (const entry of entries) {
        const cleanLib = String(entry?.library_id || '').trim();
        const cleanId = String(entry?.id || entry?.item_id || '').trim().toLowerCase();
        if (!cleanLib || !cleanId) {
          results.push({ ok: false, library_id: cleanLib, id: cleanId, error: 'Invalid item' });
          continue;
        }
        const existing = this.getLibraryItem(cleanLib, cleanId);
        if (existing) {
          updLibItem.run(ts, cleanLib, cleanId);
          if (existing.sha256) {
            touchBlob.run(ts, existing.sha256);
          }
          results.push({
            ok: true,
            is_legacy: false,
            library_id: cleanLib,
            id: cleanId,
            send_count: Number(existing.send_count || 0) + 1,
            last_sent_at_ms: ts,
          });
        } else if (entry.is_legacy) {
          const cur = this.getLegacyItemPrefs(cleanLib, cleanId);
          const nextCount = Number(cur?.send_count || 0) + 1;
          const prefs = this.upsertLegacyItemPrefs(cleanLib, cleanId, {
            send_count: nextCount,
            last_sent_at_ms: ts,
          });
          results.push({
            ok: true,
            is_legacy: true,
            library_id: cleanLib,
            id: cleanId,
            send_count: Number(prefs.send_count || nextCount),
            last_sent_at_ms: Number(prefs.last_sent_at_ms || ts),
          });
        } else {
          results.push({ ok: false, library_id: cleanLib, id: cleanId, error: 'Item not found' });
        }
      }
      return results;
    });
  }

  resetSendStats({ libraryIds = [], libraryId = '', itemId = '', isLegacy = false, includeLegacyLibs = [] } = {}) {
    return this.runInTransaction(() => {
      let resetCount = 0;
      const touchedLibs = new Set();
      const touchedLegacy = [];
      const nowIso = new Date().toISOString();

      const cleanLib = String(libraryId || '').trim();
      const cleanId = String(itemId || '').trim().toLowerCase();

      if (cleanLib && cleanId) {
        const existing = this.getLibraryItem(cleanLib, cleanId);
        if (existing) {
          const info = this.db.prepare(
            'UPDATE library_items SET send_count = 0, last_sent_at_ms = 0 WHERE library_id = ? AND LOWER(id) = LOWER(?)'
          ).run(cleanLib, cleanId);
          resetCount += Number(info.changes || 0);
          touchedLibs.add(cleanLib);
        } else if (isLegacy) {
          const cur = this.getLegacyItemPrefs(cleanLib, cleanId);
          if (cur && (cur.send_count > 0 || cur.last_sent_at_ms > 0)) {
            const info = this.db.prepare(
              'UPDATE legacy_item_prefs SET send_count = 0, last_sent_at_ms = 0, updated_at = ? WHERE library_id = ? AND LOWER(item_id) = LOWER(?)'
            ).run(nowIso, cleanLib, cleanId);
            resetCount += Number(info.changes || 0);
            touchedLegacy.push({ library_id: cleanLib, id: cleanId });
          }
        }
        return { reset_count: resetCount, touched_libs: [...touchedLibs], touched_legacy: touchedLegacy };
      }

      const targetLibs = cleanLib ? [cleanLib] : [...new Set(libraryIds.filter(Boolean))];
      const updLibAll = this.db.prepare(
        'UPDATE library_items SET send_count = 0, last_sent_at_ms = 0 WHERE library_id = ? AND (send_count > 0 OR last_sent_at_ms > 0)'
      );
      for (const lid of targetLibs) {
        const info = updLibAll.run(lid);
        const ch = Number(info.changes || 0);
        if (ch > 0) {
          resetCount += ch;
          touchedLibs.add(lid);
        }
      }

      const legacyTargets = cleanLib
        ? (includeLegacyLibs.includes(cleanLib) ? [cleanLib] : [])
        : [...new Set(includeLegacyLibs.filter(Boolean))];
      const selLegacy = this.db.prepare(
        'SELECT library_id, item_id FROM legacy_item_prefs WHERE library_id = ? AND (send_count > 0 OR last_sent_at_ms > 0)'
      );
      const updLegacy = this.db.prepare(
        'UPDATE legacy_item_prefs SET send_count = 0, last_sent_at_ms = 0, updated_at = ? WHERE library_id = ? AND (send_count > 0 OR last_sent_at_ms > 0)'
      );
      for (const lid of legacyTargets) {
        const rows = selLegacy.all(lid);
        if (rows.length > 0) {
          const info = updLegacy.run(nowIso, lid);
          resetCount += Number(info.changes || 0);
          for (const r of rows) {
            touchedLegacy.push({ library_id: r.library_id, id: r.item_id });
          }
        }
      }

      return { reset_count: resetCount, touched_libs: [...touchedLibs], touched_legacy: touchedLegacy };
    });
  }

  listQuickTags(userId) {
    const rows = this.db.prepare(`
      SELECT user_id, tag, group_name, pinned, use_count, last_used_at_ms, updated_at
      FROM quick_tags
      WHERE user_id = ?
      ORDER BY use_count DESC, updated_at DESC, last_used_at_ms DESC, tag ASC
    `).all(String(userId || '').trim());
    return rows.map((r) => ({
      tag: r.tag,
      group_name: r.group_name || '',
      pinned: Boolean(r.pinned),
      use_count: Number(r.use_count || 0),
      last_used_at_ms: Number(r.last_used_at_ms || 0),
      updated_at: r.updated_at || '',
    }));
  }

  upsertQuickTag(userId, tag, groupName = '') {
    const cleanUser = String(userId || '').trim();
    const cleanTag = String(tag || '').trim().slice(0, 40);
    const cleanGroup = String(groupName || '').trim().slice(0, 32);
    if (!cleanUser || !cleanTag) return null;
    const nowMs = Date.now();
    const nowIso = new Date(nowMs).toISOString();
    this.db.prepare(`
      INSERT INTO quick_tags (user_id, tag, group_name, pinned, use_count, last_used_at_ms, updated_at)
      VALUES (?, ?, ?, 0, 1, ?, ?)
      ON CONFLICT(user_id, tag) DO UPDATE SET
        group_name = CASE WHEN excluded.group_name != '' THEN excluded.group_name ELSE quick_tags.group_name END,
        last_used_at_ms = excluded.last_used_at_ms,
        updated_at = excluded.updated_at
    `).run(cleanUser, cleanTag, cleanGroup, nowMs, nowIso);
    const row = this.db.prepare(
      'SELECT user_id, tag, group_name, pinned, use_count, last_used_at_ms, updated_at FROM quick_tags WHERE user_id = ? AND tag = ?'
    ).get(cleanUser, cleanTag);
    return row
      ? {
          tag: row.tag,
          group_name: row.group_name || '',
          pinned: Boolean(row.pinned),
          use_count: Number(row.use_count || 0),
          last_used_at_ms: Number(row.last_used_at_ms || 0),
          updated_at: row.updated_at || '',
        }
      : null;
  }

  deleteQuickTag(userId, tag) {
    const cleanUser = String(userId || '').trim();
    const cleanTag = String(tag || '').trim();
    if (!cleanUser || !cleanTag) return false;
    const info = this.db.prepare('DELETE FROM quick_tags WHERE user_id = ? AND tag = ?').run(cleanUser, cleanTag);
    return Number(info.changes || 0) > 0;
  }

  bumpQuickTagsUsage(userId, tags = []) {
    const cleanUser = String(userId || '').trim();
    if (!cleanUser || !Array.isArray(tags) || tags.length === 0) return 0;
    const nowMs = Date.now();
    const nowIso = new Date(nowMs).toISOString();
    const stmt = this.db.prepare(`
      UPDATE quick_tags
      SET use_count = use_count + 1, last_used_at_ms = ?, updated_at = ?
      WHERE user_id = ? AND tag = ?
    `);
    let bumped = 0;
    const seen = new Set();
    for (const raw of tags) {
      const t = String(raw || '').trim();
      if (!t || seen.has(t)) continue;
      seen.add(t);
      const info = stmt.run(nowMs, nowIso, cleanUser, t);
      bumped += Number(info.changes || 0);
    }
    return bumped;
  }

  createOnlineSnapshot(destPath) {
    const resolved = path.resolve(String(destPath || ''));
    if (!resolved) throw new Error('Invalid snapshot destination path');
    fs.mkdirSync(path.dirname(resolved), { recursive: true });
    try {
      if (fs.existsSync(resolved)) fs.unlinkSync(resolved);
    } catch {}
    // Flush WAL frames and atomically write a self-contained single-file SQLite snapshot
    try {
      this.db.exec('PRAGMA wal_checkpoint(PASSIVE);');
    } catch {}
    const escaped = resolved.replace(/'/g, "''");
    this.db.exec(`VACUUM INTO '${escaped}';`);
    return resolved;
  }

  checkCleanupEligible(libIds, sha256s, { requireColdArchived = true, includeManual = false } = {}) {
    const cleanLibs = [...new Set((Array.isArray(libIds) ? libIds : []).map((x) => String(x || '').trim()).filter(Boolean))];
    const cleanShas = [...new Set(
      (Array.isArray(sha256s) ? sha256s : [])
        .map((x) => String(x || '').trim().toLowerCase())
        .filter((s) => SAFE_SHA_RE.test(s))
    )].slice(0, 500);

    if (cleanLibs.length === 0 || cleanShas.length === 0) {
      return { eligible: [], pending: cleanShas.map((sha256) => ({ sha256, reason: 'not_uploaded' })) };
    }

    const libPlaceholders = cleanLibs.map(() => '?').join(',');
    const stmt = this.db.prepare(`
      SELECT
        li.library_id, li.id, li.sha256, li.tag_status, li.media_kind, li.summary, li.size_bytes,
        b.hot_present, b.cold_status, b.size_bytes AS blob_size_bytes
      FROM library_items li
      LEFT JOIN blobs b ON b.sha256 = LOWER(li.sha256)
      WHERE li.library_id IN (${libPlaceholders}) AND LOWER(li.sha256) = ?
    `);

    const eligible = [];
    const pending = [];

    for (const sha of cleanShas) {
      const rows = stmt.all(...cleanLibs, sha);
      if (!rows || rows.length === 0) {
        pending.push({ sha256: sha, reason: 'not_uploaded' });
        continue;
      }

      // Pick the best active row (prefer done tag_status + archived blob)
      let matched = null;
      let bestPendingReason = 'tagging_pending';
      for (const r of rows) {
        const tagStatus = String(r.tag_status || 'pending').toLowerCase();
        const blobSize = Number(r.blob_size_bytes || r.size_bytes || 0);
        const hotPresent = r.hot_present === null || r.hot_present === undefined ? true : Boolean(r.hot_present);
        const coldStatus = String(r.cold_status || 'hot_only').toLowerCase();

        if (blobSize <= 0 || (!hotPresent && coldStatus !== 'archived')) {
          bestPendingReason = 'storage_unverified';
          continue;
        }
        const tagOk =
          tagStatus === 'done' ||
          (includeManual && (tagStatus === 'manual' || tagStatus === 'disabled'));
        if (!tagOk) {
          bestPendingReason =
            tagStatus === 'manual' || tagStatus === 'disabled' ? 'manual_tag_excluded' : 'tagging_pending';
          continue;
        }
        if (requireColdArchived && coldStatus !== 'archived') {
          bestPendingReason = 'awaiting_cloud_archive';
          continue;
        }
        matched = {
          sha256: sha,
          library_id: r.library_id,
          item_id: r.id,
          tag_status: tagStatus,
          cold_status: coldStatus,
          media_kind: r.media_kind || 'image',
          summary: r.summary || '',
        };
        break;
      }

      if (matched) {
        eligible.push(matched);
      } else {
        pending.push({ sha256: sha, reason: bestPendingReason });
      }
    }

    return { eligible, pending };
  }

  // ==================== Public Image Host Shares (图床外链) ====================

  _generateShareCode(len = 12) {
    const alphabet = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
    const bytes = crypto.randomBytes(len);
    let out = '';
    for (let i = 0; i < len; i++) {
      out += alphabet[bytes[i] % alphabet.length];
    }
    return out;
  }

  _formatShareRow(row) {
    if (!row) return null;
    return {
      code: row.code,
      owner_user_id: row.owner_user_id,
      library_id: row.library_id,
      item_id: row.item_id,
      variant: row.variant === 'original' ? 'original' : 'preview',
      ext: row.ext || 'jpg',
      mime: row.mime || 'image/jpeg',
      is_private_item: Boolean(row.is_private_item),
      title: row.title || '',
      expires_at: Number(row.expires_at || 0),
      hit_count: Number(row.hit_count || 0),
      last_hit_at: Number(row.last_hit_at || 0),
      created_at: Number(row.created_at || 0),
      revoked_at: Number(row.revoked_at || 0),
    };
  }

  createOrUpdatePublicShare({
    ownerUserId,
    libraryId,
    itemId,
    variant = 'preview',
    ext = 'jpg',
    mime = 'image/jpeg',
    isPrivateItem = false,
    title = '',
    expiresAt = 0,
  }) {
    const cleanVariant = variant === 'original' ? 'original' : 'preview';
    const cleanExt = String(ext || 'jpg').replace(/[^a-z0-9]/gi, '').toLowerCase() || 'jpg';
    const cleanMime = String(mime || 'image/jpeg').trim() || 'image/jpeg';
    const cleanTitle = String(title || '').trim().slice(0, 120);
    const cleanExpires = Math.max(0, Number(expiresAt || 0));
    const now = Date.now();

    const existing = this.db.prepare(`
      SELECT * FROM public_shares
      WHERE owner_user_id = ? AND library_id = ? AND item_id = ? AND variant = ? AND revoked_at = 0
      ORDER BY created_at DESC
      LIMIT 1
    `).get(ownerUserId, libraryId, itemId, cleanVariant);

    if (existing && (Number(existing.expires_at || 0) === 0 || Number(existing.expires_at || 0) > now)) {
      this.db.prepare(`
        UPDATE public_shares
        SET ext = ?, mime = ?, is_private_item = ?, title = ?, expires_at = ?
        WHERE code = ?
      `).run(cleanExt, cleanMime, isPrivateItem ? 1 : 0, cleanTitle, cleanExpires, existing.code);
      const updated = this.db.prepare('SELECT * FROM public_shares WHERE code = ?').get(existing.code);
      return { share: this._formatShareRow(updated), reused: true };
    }

    // Mark stale expired rows revoked before inserting a fresh link
    if (existing && Number(existing.expires_at || 0) > 0 && Number(existing.expires_at || 0) <= now) {
      this.db.prepare('UPDATE public_shares SET revoked_at = ? WHERE code = ?').run(now, existing.code);
    }

    const insertStmt = this.db.prepare(`
      INSERT INTO public_shares (
        code, owner_user_id, library_id, item_id, variant, ext, mime,
        is_private_item, title, expires_at, hit_count, last_hit_at, created_at, revoked_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?, 0)
    `);

    for (let attempt = 0; attempt < 6; attempt++) {
      const code = this._generateShareCode(12);
      try {
        insertStmt.run(
          code,
          ownerUserId,
          libraryId,
          itemId,
          cleanVariant,
          cleanExt,
          cleanMime,
          isPrivateItem ? 1 : 0,
          cleanTitle,
          cleanExpires,
          now
        );
        const created = this.db.prepare('SELECT * FROM public_shares WHERE code = ?').get(code);
        return { share: this._formatShareRow(created), reused: false };
      } catch (err) {
        if (attempt === 5) throw err;
      }
    }
    throw new Error('Failed to generate unique share code');
  }

  getPublicShareByCode(code) {
    const clean = String(code || '').trim();
    if (!/^[a-zA-Z0-9]{10,20}$/.test(clean)) return null;
    const row = this.db.prepare('SELECT * FROM public_shares WHERE code = ?').get(clean);
    return this._formatShareRow(row);
  }

  listPublicSharesByOwner(ownerUserId, { limit = 200, includeExpired = false } = {}) {
    const lim = Math.min(500, Math.max(1, Number(limit || 200)));
    const now = Date.now();
    const rows = includeExpired
      ? this.db.prepare(`
          SELECT * FROM public_shares
          WHERE owner_user_id = ? AND revoked_at = 0
          ORDER BY created_at DESC
          LIMIT ?
        `).all(ownerUserId, lim)
      : this.db.prepare(`
          SELECT * FROM public_shares
          WHERE owner_user_id = ? AND revoked_at = 0 AND (expires_at = 0 OR expires_at > ?)
          ORDER BY created_at DESC
          LIMIT ?
        `).all(ownerUserId, now, lim);
    return rows.map((r) => this._formatShareRow(r));
  }

  recordPublicShareHit(code) {
    const clean = String(code || '').trim();
    if (!clean) return;
    this.db.prepare(`
      UPDATE public_shares
      SET hit_count = hit_count + 1, last_hit_at = ?
      WHERE code = ? AND revoked_at = 0
    `).run(Date.now(), clean);
  }

  revokePublicShare(code, ownerUserId, isOwner = false) {
    const clean = String(code || '').trim();
    const row = this.db.prepare('SELECT * FROM public_shares WHERE code = ?').get(clean);
    if (!row) return { ok: false, status: 404, error: '外链不存在' };
    if (!isOwner && row.owner_user_id !== ownerUserId) {
      return { ok: false, status: 403, error: '无权撤销他人的图床外链' };
    }
    if (Number(row.revoked_at || 0) > 0) {
      return { ok: true, code: clean, already_revoked: true };
    }
    this.db.prepare('UPDATE public_shares SET revoked_at = ? WHERE code = ?').run(Date.now(), clean);
    return { ok: true, code: clean, already_revoked: false };
  }

  revokePublicSharesForItem(libraryId, itemId) {
    const res = this.db.prepare(`
      UPDATE public_shares
      SET revoked_at = ?
      WHERE library_id = ? AND item_id = ? AND revoked_at = 0
    `).run(Date.now(), String(libraryId || ''), String(itemId || ''));
    return Number(res.changes || 0);
  }

  exportSnapshot() {
    return {
      exported_at: new Date().toISOString(),
      schema_version: 3,
      blobs: this.db.prepare('SELECT * FROM blobs').all(),
      library_items: this.db.prepare('SELECT * FROM library_items').all().map((r) => ({
        library_id: r.library_id,
        ...this._rowFromDb(r),
      })),
      legacy_item_prefs: this.db.prepare('SELECT * FROM legacy_item_prefs').all(),
      quick_tags: this.db.prepare('SELECT * FROM quick_tags').all(),
      public_shares: this.db.prepare('SELECT * FROM public_shares').all(),
    };
  }
}
