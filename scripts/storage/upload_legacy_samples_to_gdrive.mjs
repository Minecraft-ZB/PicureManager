#!/usr/bin/env node
/**
 * Read-only, resumable, SHA-256 verified uploader for legacy car-mod sample originals
 * (local source root -> Singapore GCP staging -> 20 TiB Google Drive gdrive:qubaobao-samples/<p2>/<sha256>.<ext>).
 *
 * Safety invariants:
 * - Source root is accessed STRICTLY READ-ONLY (never modified, moved, or deleted).
 * - Prioritizes active searchable samples first so users get 100% lossless originals immediately.
 * - Verifies local SHA-256 before packing each batch into a standard POSIX ustar stream piped to ssh gcp.
 * - Runs `rclone move --bind 0.0.0.0` on gcp after every batch so gcp /tmp stays empty.
 * - Idempotent & resumable: queries existing remote files on startup and checkpoints every batch.
 */
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync, spawn } from 'node:child_process';

function parseArgs(argv) {
  const args = {
    sourceRoot: process.env.PM_LEGACY_SOURCE_ROOT || '',
    catalogAssets: 'output/stage2_build/catalog_assets.json',
    searchCatalog: 'output/stage2_build/search_catalog.json',
    stateFile: 'output/stage2_build/legacy_samples_gdrive_state.json',
    sshHost: 'gcp',
    remote: 'gdrive:qubaobao-samples',
    batchFiles: 120,
    batchMb: 80,
    maxBatches: 0, // 0 = unlimited until 100% done
    skipRemoteScan: false,
  };
  for (let i = 2; i < argv.length; i++) {
    const k = argv[i];
    const v = argv[i + 1];
    if (k === '--source-root' && v) { args.sourceRoot = v; i++; }
    else if (k === '--catalog-assets' && v) { args.catalogAssets = v; i++; }
    else if (k === '--search-catalog' && v) { args.searchCatalog = v; i++; }
    else if (k === '--state-file' && v) { args.stateFile = v; i++; }
    else if (k === '--ssh-host' && v) { args.sshHost = v; i++; }
    else if (k === '--remote' && v) { args.remote = v; i++; }
    else if (k === '--batch-files' && v) { args.batchFiles = Math.max(1, Number(v) || 120); i++; }
    else if (k === '--batch-mb' && v) { args.batchMb = Math.max(5, Number(v) || 80); i++; }
    else if (k === '--max-batches' && v) { args.maxBatches = Math.max(0, Number(v) || 0); i++; }
    else if (k === '--skip-remote-scan') { args.skipRemoteScan = true; }
  }
  return args;
}

function makeTarHeader(relName, size) {
  const hdr = Buffer.alloc(512, 0);
  const nameBuf = Buffer.from(relName, 'utf8');
  if (nameBuf.length > 100) throw new Error(`Tar entry name too long: ${relName}`);
  nameBuf.copy(hdr, 0);
  hdr.write('0000644\0', 100, 'ascii');
  hdr.write('0000000\0', 108, 'ascii');
  hdr.write('0000000\0', 116, 'ascii');
  hdr.write(size.toString(8).padStart(11, '0') + '\0', 124, 'ascii');
  hdr.write(Math.floor(Date.now() / 1000).toString(8).padStart(11, '0') + '\0', 136, 'ascii');
  hdr.fill(0x20, 148, 156); // checksum placeholder spaces
  hdr.write('0', 156, 'ascii'); // regular file
  hdr.write('ustar\0', 257, 'ascii');
  hdr.write('00', 263, 'ascii');
  let sum = 0;
  for (let i = 0; i < 512; i++) sum += hdr[i];
  hdr.write(sum.toString(8).padStart(6, '0') + '\0 ', 148, 'ascii');
  return hdr;
}

function fetchRemoteKeys(sshHost, remote) {
  try {
    const out = execFileSync(
      'ssh',
      [sshHost, `rclone lsf -R --files-only --bind 0.0.0.0 --drive-pacer-min-sleep 200ms ${remote} 2>/dev/null || true`],
      { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 180_000 }
    );
    const set = new Set();
    for (const line of out.split(/\r?\n/)) {
      const k = line.trim().toLowerCase();
      if (k) set.add(k);
    }
    return set;
  } catch (err) {
    console.warn(`[upload-legacy] Remote scan warning: ${err.message}`);
    return new Set();
  }
}

function pipeBatchToGcp(sshHost, entries, remote) {
  return new Promise((resolve, reject) => {
    const stageDir = '/tmp/pm_samples_stage';
    const remoteCmd = [
      `rm -rf ${stageDir}`,
      `mkdir -p ${stageDir}`,
      `tar -xf - -C ${stageDir}`,
      `rclone move ${stageDir} ${remote} --bind 0.0.0.0 --drive-pacer-min-sleep 100ms --transfers 8 --checkers 16 --fast-list --no-traverse --delete-empty-src-dirs --retries 5`,
      `rm -rf ${stageDir}`,
    ].join(' && ');

    const child = spawn('ssh', [sshHost, remoteCmd], { stdio: ['pipe', 'pipe', 'pipe'] });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (d) => { stdout += d.toString('utf8'); });
    child.stderr.on('data', (d) => { stderr += d.toString('utf8'); });
    child.on('error', reject);
    child.on('close', (code) => {
      if (code === 0) resolve({ stdout, stderr });
      else reject(new Error(`ssh/rclone exit ${code}: ${stderr.slice(0, 400) || stdout.slice(0, 400)}`));
    });

    (async () => {
      try {
        const zeroPad = Buffer.alloc(512, 0);
        for (const e of entries) {
          const hdr = makeTarHeader(e.key, e.buf.length);
          if (!child.stdin.write(hdr)) await new Promise((r) => child.stdin.once('drain', r));
          if (!child.stdin.write(e.buf)) await new Promise((r) => child.stdin.once('drain', r));
          const rem = e.buf.length % 512;
          if (rem !== 0) {
            const pad = zeroPad.subarray(0, 512 - rem);
            if (!child.stdin.write(pad)) await new Promise((r) => child.stdin.once('drain', r));
          }
        }
        // Two 512-byte zero blocks terminate tar archive
        child.stdin.write(Buffer.alloc(1024, 0));
        child.stdin.end();
      } catch (err) {
        try { child.kill(); } catch {}
        reject(err);
      }
    })();
  });
}

function loadState(stateFile) {
  try {
    if (fs.existsSync(stateFile)) {
      const d = JSON.parse(fs.readFileSync(stateFile, 'utf8'));
      return {
        uploaded: new Set(Array.isArray(d.uploaded_keys) ? d.uploaded_keys : []),
        missing: new Set(Array.isArray(d.missing_keys) ? d.missing_keys : []),
      };
    }
  } catch {}
  return { uploaded: new Set(), missing: new Set() };
}

function saveState(stateFile, state, meta) {
  fs.mkdirSync(path.dirname(stateFile), { recursive: true });
  const payload = {
    updated_at: new Date().toISOString(),
    ...meta,
    uploaded_count: state.uploaded.size,
    missing_count: state.missing.size,
    uploaded_keys: [...state.uploaded],
    missing_keys: [...state.missing],
  };
  const tmp = `${stateFile}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(payload, null, 2), 'utf8');
  fs.renameSync(tmp, stateFile);
}

async function main() {
  const args = parseArgs(process.argv);
  if (!fs.existsSync(args.sourceRoot)) {
    throw new Error(`Source root not found: ${args.sourceRoot}`);
  }
  const rawCatalog = JSON.parse(fs.readFileSync(args.catalogAssets, 'utf8'));
  const allAssets = Array.isArray(rawCatalog) ? rawCatalog : (rawCatalog.assets || rawCatalog.items || []);
  const samples = allAssets.filter((x) => (x.visibility_scope || x.scope) === 'sample');

  // Identify currently active searchable sample IDs so we upload them FIRST!
  const activeIdSet = new Set();
  if (fs.existsSync(args.searchCatalog)) {
    try {
      const sc = JSON.parse(fs.readFileSync(args.searchCatalog, 'utf8'));
      for (const it of sc.items || []) {
        if (it.scope === 'sample' && it.id) activeIdSet.add(String(it.id).toLowerCase());
      }
    } catch {}
  }

  // Deduplicate by sha256 and sort active samples first, then classified pool, then weixin
  const bySha = new Map();
  for (const s of samples) {
    const sha = String(s.sha256 || '').trim().toLowerCase();
    if (!/^[0-9a-f]{64}$/.test(sha)) continue;
    if (bySha.has(sha)) continue;
    const rel = String(s.source_rel_path || '').trim();
    const ext = (path.extname(rel).replace(/^\./, '').toLowerCase() || 'jpg').replace(/[^a-z0-9]/g, '') || 'jpg';
    const aid = String(s.asset_id || sha.slice(0, 16)).toLowerCase();
    const isActive = activeIdSet.has(aid);
    bySha.set(sha, {
      sha,
      aid,
      rel,
      ext,
      key: `${sha.slice(0, 2)}/${sha}.${ext}`,
      size: Number(s.orig_size_bytes || 0),
      priority: isActive ? 0 : (s.pool === 'classified' ? 1 : 2),
    });
  }

  const ordered = [...bySha.values()].sort((a, b) => a.priority - b.priority || a.key.localeCompare(b.key));
  const state = loadState(args.stateFile);

  if (!args.skipRemoteScan) {
    console.log(`[upload-legacy] Scanning existing files in ${args.remote}...`);
    const remoteKeys = fetchRemoteKeys(args.sshHost, args.remote);
    for (const k of remoteKeys) state.uploaded.add(k);
    console.log(`[upload-legacy] Remote already has ${remoteKeys.size} file(s); local+remote total done=${state.uploaded.size}/${ordered.length}`);
  }

  const pending = ordered.filter((x) => !state.uploaded.has(x.key));
  const totalPendingBytes = pending.reduce((acc, x) => acc + x.size, 0);
  console.log(
    `[upload-legacy] Pending=${pending.length}/${ordered.length} files (${(totalPendingBytes / (1024 * 1024 * 1024)).toFixed(2)} GiB), batchFiles=${args.batchFiles}, batchMb=${args.batchMb}, maxBatches=${args.maxBatches || 'ALL'}`
  );

  if (pending.length === 0) {
    saveState(args.stateFile, state, { total_samples: ordered.length, pending_count: 0, status: 'completed' });
    console.log('[upload-legacy] All legacy sample originals are already archived on Google Drive!');
    return;
  }

  const maxBatchBytes = args.batchMb * 1024 * 1024;
  let idx = 0;
  let batchNum = 0;
  let sessionFiles = 0;
  let sessionBytes = 0;
  const sessionStart = Date.now();

  while (idx < pending.length) {
    if (args.maxBatches > 0 && batchNum >= args.maxBatches) break;
    const batch = [];
    let batchBytes = 0;

    while (idx < pending.length && batch.length < args.batchFiles) {
      const item = pending[idx++];
      const fullPath = path.join(args.sourceRoot, item.rel);
      if (!fs.existsSync(fullPath)) {
        state.missing.add(item.key);
        continue;
      }
      const buf = fs.readFileSync(fullPath);
      const gotSha = crypto.createHash('sha256').update(buf).digest('hex');
      if (gotSha !== item.sha) {
        console.warn(`[upload-legacy] SHA mismatch skip ${item.rel}: expected=${item.sha.slice(0, 12)} got=${gotSha.slice(0, 12)}`);
        state.missing.add(item.key);
        continue;
      }
      batch.push({ ...item, buf });
      batchBytes += buf.length;
      if (batchBytes >= maxBatchBytes) break;
    }

    if (batch.length === 0) continue;
    batchNum++;
    const t0 = Date.now();
    let uploadedOk = false;
    let lastErr = null;
    for (let attempt = 1; attempt <= 5; attempt++) {
      try {
        await pipeBatchToGcp(args.sshHost, batch, args.remote);
        uploadedOk = true;
        break;
      } catch (err) {
        lastErr = err;
        console.warn(`[upload-legacy] Batch #${batchNum} attempt ${attempt}/5 failed: ${err.message}; retrying in ${attempt * 10}s...`);
        await new Promise((r) => setTimeout(r, attempt * 10_000));
      }
    }
    if (!uploadedOk) throw lastErr;
    const sec = ((Date.now() - t0) / 1000).toFixed(1);

    for (const e of batch) state.uploaded.add(e.key);
    sessionFiles += batch.length;
    sessionBytes += batchBytes;
    const elapsedSec = Math.max(1, (Date.now() - sessionStart) / 1000);
    const mbps = (sessionBytes / (1024 * 1024) / elapsedSec).toFixed(2);
    const remCount = ordered.length - state.uploaded.size;

    saveState(args.stateFile, state, {
      total_samples: ordered.length,
      pending_count: remCount,
      status: remCount === 0 ? 'completed' : 'running',
      last_batch_mb: Number((batchBytes / (1024 * 1024)).toFixed(2)),
      avg_mb_per_sec: Number(mbps),
    });

    console.log(
      `[upload-legacy] Batch #${batchNum} OK: +${batch.length} files (${(batchBytes / (1024 * 1024)).toFixed(1)} MB) in ${sec}s | total=${state.uploaded.size}/${ordered.length} (${((state.uploaded.size / ordered.length) * 100).toFixed(1)}%) | avg=${mbps} MB/s`
    );
  }
}

main().catch((err) => {
  console.error('[upload-legacy] FATAL:', err.message);
  process.exit(1);
});
