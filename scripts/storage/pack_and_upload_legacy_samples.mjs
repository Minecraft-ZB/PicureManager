#!/usr/bin/env node
/**
 * Read-only lossless Packfile builder & high-speed parallel uploader for legacy car-mod sample originals.
 *
 * Architecture (Option A - Packfile Shards):
 * - Reads source originals strictly READ-ONLY (never modifies, moves, or deletes any source file).
 * - Concatenates raw original bytes (ZERO re-encoding, ZERO compression) into ~500 MB `.pack` shards,
 *   verifying every file's SHA-256 while packing, with active searchable samples placed in Pack 000..003 first.
 * - Uploads packs concurrently via SSH to Singapore GCP (or relays via Guangzhou if configured),
 *   verifies full-pack SHA-256 on receipt, moves directly to `gdrive:qubaobao-samples/packs/` with
 *   `--drive-chunk-size 64M`, and atomically publishes an incremental live `samples_pack_index.json`
 *   after EVERY completed pack so lossless hydration goes live progressively!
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
    packDir: 'output/stage2_build/packs',
    sshHost: 'gcp',
    remotePacksDir: 'gdrive:qubaobao-samples/packs',
    gcpIndexPath: '/opt/apps/picturemanager/cold_bridge/samples_pack_index.json',
    packMb: 500,
    concurrency: 3,
    buildOnly: false,
    uploadOnly: false,
    maxPacks: 0, // 0 = all
    cleanLocalPacks: false,
  };
  for (let i = 2; i < argv.length; i++) {
    const k = argv[i];
    const v = argv[i + 1];
    if (k === '--source-root' && v) { args.sourceRoot = v; i++; }
    else if (k === '--catalog-assets' && v) { args.catalogAssets = v; i++; }
    else if (k === '--search-catalog' && v) { args.searchCatalog = v; i++; }
    else if (k === '--pack-dir' && v) { args.packDir = v; i++; }
    else if (k === '--ssh-host' && v) { args.sshHost = v; i++; }
    else if (k === '--remote-packs-dir' && v) { args.remotePacksDir = v; i++; }
    else if (k === '--gcp-index-path' && v) { args.gcpIndexPath = v; i++; }
    else if (k === '--pack-mb' && v) { args.packMb = Math.max(10, Number(v) || 500); i++; }
    else if (k === '--concurrency' && v) { args.concurrency = Math.max(1, Math.min(6, Number(v) || 3)); i++; }
    else if (k === '--max-packs' && v) { args.maxPacks = Math.max(0, Number(v) || 0); i++; }
    else if (k === '--build-only') { args.buildOnly = true; }
    else if (k === '--upload-only') { args.uploadOnly = true; }
    else if (k === '--clean-local-packs') { args.cleanLocalPacks = true; }
  }
  return args;
}

function buildPacks(args) {
  const fullIndexPath = path.join(args.packDir, 'samples_pack_index.full.json');
  fs.mkdirSync(args.packDir, { recursive: true });

  // Fast reuse check: if full manifest already exists and every pack file matches recorded size, skip rebuild!
  if (fs.existsSync(fullIndexPath)) {
    try {
      const existing = JSON.parse(fs.readFileSync(fullIndexPath, 'utf8'));
      const packs = Array.isArray(existing.packs) ? existing.packs : [];
      const allPresent = packs.length > 0 && packs.every((p) => {
        const fp = path.join(args.packDir, p.name);
        return fs.existsSync(fp) && fs.statSync(fp).size === p.size;
      });
      if (allPresent) {
        console.log(
          `[pack-builder] Reusing existing verified packs: ${packs.length} packs, ${existing.total_items} items (${(existing.total_bytes / (1024 * 1024 * 1024)).toFixed(2)} GiB)`
        );
        return existing;
      }
    } catch {}
  }

  if (!args.sourceRoot || !fs.existsSync(args.sourceRoot)) {
    throw new Error(`Source root not found: ${args.sourceRoot}`);
  }

  const rawCatalog = JSON.parse(fs.readFileSync(args.catalogAssets, 'utf8'));
  const allAssets = Array.isArray(rawCatalog) ? rawCatalog : (rawCatalog.assets || rawCatalog.items || []);
  const samples = allAssets.filter((x) => (x.visibility_scope || x.scope) === 'sample');

  const activeIdSet = new Set();
  if (fs.existsSync(args.searchCatalog)) {
    try {
      const sc = JSON.parse(fs.readFileSync(args.searchCatalog, 'utf8'));
      for (const it of sc.items || []) {
        if (it.scope === 'sample' && it.id) activeIdSet.add(String(it.id).toLowerCase());
      }
    } catch {}
  }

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
      priority: isActive ? 0 : (s.pool === 'classified' ? 1 : 2),
    });
  }

  const ordered = [...bySha.values()].sort((a, b) => a.priority - b.priority || a.sha.localeCompare(b.sha));
  const maxPackBytes = args.packMb * 1024 * 1024;
  console.log(`[pack-builder] Packing ${ordered.length} unique originals into ~${args.packMb} MB lossless shards...`);

  // Clean any stale partial pack files before writing fresh deterministic set
  for (const name of fs.readdirSync(args.packDir)) {
    if (name.endsWith('.pack') || name.endsWith('.pack.tmp')) {
      fs.unlinkSync(path.join(args.packDir, name));
    }
  }

  const t0 = Date.now();
  const packs = [];
  const entries = {};
  let missingCount = 0;
  let mismatchCount = 0;
  let totalItems = 0;
  let totalBytes = 0;

  let packIdx = 0;
  let curName = '';
  let curTmp = '';
  let curFd = -1;
  let curHash = null;
  let curOffset = 0;
  let curCount = 0;

  const openNextPack = () => {
    curName = `samples_pack_${String(packIdx).padStart(3, '0')}.pack`;
    curTmp = path.join(args.packDir, `${curName}.tmp`);
    curFd = fs.openSync(curTmp, 'w');
    curHash = crypto.createHash('sha256');
    curOffset = 0;
    curCount = 0;
  };

  const closeCurPack = () => {
    if (curFd < 0) return;
    fs.closeSync(curFd);
    curFd = -1;
    const finalPath = path.join(args.packDir, curName);
    fs.renameSync(curTmp, finalPath);
    const packSha = curHash.digest('hex');
    packs.push({
      name: curName,
      size: curOffset,
      sha256: packSha,
      count: curCount,
    });
    console.log(
      `[pack-builder] Built ${curName}: ${curCount} files, ${(curOffset / (1024 * 1024)).toFixed(1)} MB, sha256=${packSha.slice(0, 12)}`
    );
    packIdx++;
  };

  openNextPack();

  for (const item of ordered) {
    const fullPath = path.join(args.sourceRoot, item.rel);
    if (!fs.existsSync(fullPath)) {
      missingCount++;
      continue;
    }
    const buf = fs.readFileSync(fullPath);
    const gotSha = crypto.createHash('sha256').update(buf).digest('hex');
    if (gotSha !== item.sha) {
      mismatchCount++;
      continue;
    }

    if (curCount > 0 && curOffset + buf.length > maxPackBytes) {
      closeCurPack();
      openNextPack();
    }

    const offset = curOffset;
    fs.writeSync(curFd, buf, 0, buf.length);
    curHash.update(buf);
    curOffset += buf.length;
    curCount++;
    totalItems++;
    totalBytes += buf.length;
    entries[item.sha] = [curName, offset, buf.length, item.ext];
  }

  if (curCount > 0) {
    closeCurPack();
  } else if (curFd >= 0) {
    fs.closeSync(curFd);
    if (fs.existsSync(curTmp)) fs.unlinkSync(curTmp);
  }

  const manifest = {
    version: 1,
    generated_at: new Date().toISOString(),
    pack_mb: args.packMb,
    total_items: totalItems,
    total_bytes: totalBytes,
    missing_count: missingCount,
    mismatch_count: mismatchCount,
    packs,
    entries,
  };
  const tmpIdx = `${fullIndexPath}.tmp`;
  fs.writeFileSync(tmpIdx, JSON.stringify(manifest), 'utf8');
  fs.renameSync(tmpIdx, fullIndexPath);

  const sec = ((Date.now() - t0) / 1000).toFixed(1);
  console.log(
    `[pack-builder] DONE in ${sec}s: ${packs.length} packs, ${totalItems} files (${(totalBytes / (1024 * 1024 * 1024)).toFixed(2)} GiB), missing=${missingCount}, mismatch=${mismatchCount}`
  );
  return manifest;
}

function queryRemotePacks(sshHost, remotePacksDir) {
  try {
    const out = execFileSync(
      'ssh',
      [
        sshHost,
        `rclone lsjson --files-only --bind 0.0.0.0 --drive-pacer-min-sleep 100ms ${remotePacksDir} 2>/dev/null || echo '[]'`,
      ],
      { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024, timeout: 120_000 }
    );
    const arr = JSON.parse(out.trim() || '[]');
    const map = new Map();
    for (const f of arr) {
      if (f && f.Name && Number(f.Size) > 0) map.set(String(f.Name), Number(f.Size));
    }
    return map;
  } catch (err) {
    console.warn(`[pack-upload] Remote pack scan warning: ${err.message}`);
    return new Map();
  }
}

function uploadOnePackViaSsh(args, packInfo) {
  return new Promise((resolve, reject) => {
    const localPath = path.join(args.packDir, packInfo.name);
    const remoteTmp = `/tmp/pm_packs_stage/${packInfo.name}.part`;
    const remoteTarget = `${args.remotePacksDir.replace(/\/$/, '')}/${packInfo.name}`;

    // Single SSH pipe: receive pack -> verify SHA-256 on GCP -> rclone moveto Drive (64M chunks) -> cleanup!
    const remoteCmd = [
      'set -euo pipefail',
      'mkdir -p /tmp/pm_packs_stage',
      `trap 'rm -f "${remoteTmp}"' ERR`,
      `cat > "${remoteTmp}"`,
      `GOT_SHA=$(sha256sum "${remoteTmp}" | awk '{print $1}')`,
      `if [ "$GOT_SHA" != "${packInfo.sha256}" ]; then rm -f "${remoteTmp}"; echo "SHA_MISMATCH expected=${packInfo.sha256} got=$GOT_SHA" >&2; exit 42; fi`,
      `rclone moveto "${remoteTmp}" "${remoteTarget}" --bind 0.0.0.0 --drive-chunk-size 64M --drive-pacer-min-sleep 50ms --retries 5 --low-level-retries 10`,
      `echo "UPLOAD_OK ${packInfo.name} ${packInfo.size}"`,
    ].join('; ');

    const child = spawn(
      'ssh',
      ['-o', 'ServerAliveInterval=20', '-o', 'ServerAliveCountMax=6', '-o', 'Compression=no', args.sshHost, remoteCmd],
      { stdio: ['pipe', 'pipe', 'pipe'] }
    );

    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (d) => { stdout += d.toString('utf8'); });
    child.stderr.on('data', (d) => { stderr += d.toString('utf8'); });
    child.on('error', reject);
    child.on('close', (code) => {
      if (code === 0) resolve({ stdout: stdout.trim(), stderr: stderr.trim() });
      else reject(new Error(`pack ${packInfo.name} exit=${code}: ${(stderr || stdout).slice(0, 400)}`));
    });

    const rs = fs.createReadStream(localPath, { highWaterMark: 1024 * 1024 });
    let sent = 0;
    let nextReport = 100 * 1024 * 1024;
    const t0 = Date.now();
    rs.on('data', (chunk) => {
      sent += chunk.length;
      if (sent >= nextReport || sent === packInfo.size) {
        const mb = (sent / (1024 * 1024)).toFixed(0);
        const totMb = (packInfo.size / (1024 * 1024)).toFixed(0);
        const spd = (sent / (1024 * 1024) / Math.max(1, (Date.now() - t0) / 1000)).toFixed(2);
        console.log(`[pack-upload] ${packInfo.name}: piped ${mb}/${totMb} MB (${spd} MB/s)`);
        nextReport += 100 * 1024 * 1024;
      }
    });
    rs.on('error', (err) => {
      try { child.kill(); } catch {}
      reject(err);
    });
    rs.pipe(child.stdin);
  });
}

function publishActiveIndex(args, fullManifest, uploadedPackNames) {
  const activeSet = new Set(uploadedPackNames);
  const activePacks = fullManifest.packs.filter((p) => activeSet.has(p.name));
  const activeEntries = {};
  let activeBytes = 0;
  for (const [sha, rec] of Object.entries(fullManifest.entries)) {
    if (activeSet.has(rec[0])) {
      activeEntries[sha] = rec;
      activeBytes += Number(rec[2] || 0);
    }
  }
  const activePayload = {
    version: 1,
    updated_at: new Date().toISOString(),
    total_items: Object.keys(activeEntries).length,
    total_bytes: activeBytes,
    total_packs_available: activePacks.length,
    total_packs_planned: fullManifest.packs.length,
    packs: activePacks,
    entries: activeEntries,
  };

  const localActivePath = path.join(args.packDir, 'samples_pack_index.active.json');
  fs.writeFileSync(`${localActivePath}.tmp`, JSON.stringify(activePayload), 'utf8');
  fs.renameSync(`${localActivePath}.tmp`, localActivePath);

  // Atomically deploy live index onto GCP cold_bridge AND mirror to Google Drive packs/
  const gcpTmp = `${args.gcpIndexPath}.tmp`;
  const remoteIdxTarget = `${args.remotePacksDir.replace(/\/$/, '')}/samples_pack_index.json`;
  const cmd = [
    'set -euo pipefail',
    `cat > "${gcpTmp}"`,
    `mv "${gcpTmp}" "${args.gcpIndexPath}"`,
    `rclone copyto "${args.gcpIndexPath}" "${remoteIdxTarget}" --bind 0.0.0.0 --drive-pacer-min-sleep 100ms --retries 5`,
  ].join('; ');

  execFileSync('ssh', [args.sshHost, cmd], {
    input: fs.readFileSync(localActivePath),
    timeout: 120_000,
  });

  console.log(
    `[pack-upload] Live index published -> ${activePayload.total_items}/${fullManifest.total_items} lossless originals active (${activePacks.length}/${fullManifest.packs.length} packs)`
  );
}

async function uploadPacks(args, fullManifest) {
  const remoteMap = queryRemotePacks(args.sshHost, args.remotePacksDir);
  const donePacks = new Set();
  for (const p of fullManifest.packs) {
    if (remoteMap.get(p.name) === p.size) {
      donePacks.add(p.name);
    }
  }
  console.log(
    `[pack-upload] Remote already verified ${donePacks.size}/${fullManifest.packs.length} packs; concurrency=${args.concurrency}`
  );

  let pending = fullManifest.packs.filter((p) => !donePacks.has(p.name));
  if (args.maxPacks > 0) pending = pending.slice(0, args.maxPacks);

  if (pending.length === 0) {
    publishActiveIndex(args, fullManifest, [...donePacks]);
    console.log('[pack-upload] All legacy sample packs are already uploaded & indexed!');
    return;
  }

  let cursor = 0;
  let publishLock = Promise.resolve();
  const tStart = Date.now();
  let uploadedBytes = 0;

  async function worker(workerId) {
    while (true) {
      const idx = cursor++;
      if (idx >= pending.length) break;
      const packInfo = pending[idx];
      const t0 = Date.now();
      let ok = false;
      let lastErr = null;
      for (let attempt = 1; attempt <= 4; attempt++) {
        try {
          console.log(
            `[pack-upload][w${workerId}] Starting ${packInfo.name} (${(packInfo.size / (1024 * 1024)).toFixed(1)} MB, ${packInfo.count} imgs, attempt ${attempt})...`
          );
          await uploadOnePackViaSsh(args, packInfo);
          ok = true;
          break;
        } catch (err) {
          lastErr = err;
          console.warn(`[pack-upload][w${workerId}] ${packInfo.name} attempt ${attempt} failed: ${err.message}`);
          await new Promise((r) => setTimeout(r, attempt * 15_000));
        }
      }
      if (!ok) throw lastErr;

      donePacks.add(packInfo.name);
      uploadedBytes += packInfo.size;
      const sec = ((Date.now() - t0) / 1000).toFixed(1);
      const avgMbps = (uploadedBytes / (1024 * 1024) / Math.max(1, (Date.now() - tStart) / 1000)).toFixed(2);
      console.log(
        `[pack-upload][w${workerId}] DONE ${packInfo.name} in ${sec}s | packs=${donePacks.size}/${fullManifest.packs.length} | agg_speed=${avgMbps} MB/s`
      );

      // Serialize index publishing so concurrent workers never race on gcpIndexPath
      publishLock = publishLock.then(() => publishActiveIndex(args, fullManifest, [...donePacks]));
      await publishLock;

      if (args.cleanLocalPacks) {
        try {
          fs.unlinkSync(path.join(args.packDir, packInfo.name));
        } catch {}
      }
    }
  }

  const workers = [];
  const n = Math.min(args.concurrency, pending.length);
  for (let i = 1; i <= n; i++) workers.push(worker(i));
  await Promise.all(workers);

  const totalSec = ((Date.now() - tStart) / 1000).toFixed(1);
  console.log(`[pack-upload] ALL SELECTED PACKS COMPLETE in ${totalSec}s (${donePacks.size}/${fullManifest.packs.length} total)`);
}

async function main() {
  const args = parseArgs(process.argv);
  let manifest;
  if (args.uploadOnly) {
    const fullIndexPath = path.join(args.packDir, 'samples_pack_index.full.json');
    if (!fs.existsSync(fullIndexPath)) throw new Error(`Full manifest not found: ${fullIndexPath}`);
    manifest = JSON.parse(fs.readFileSync(fullIndexPath, 'utf8'));
  } else {
    manifest = buildPacks(args);
  }

  if (args.buildOnly) return;
  await uploadPacks(args, manifest);
}

main().catch((err) => {
  console.error('[pack-upload] FATAL:', err.message);
  process.exit(1);
});
