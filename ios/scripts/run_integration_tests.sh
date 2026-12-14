#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$IOS_DIR/.." && pwd)"

if ! command -v node >/dev/null 2>&1; then
  echo "error: node is required to launch the isolated local picture-api test server." >&2
  exit 1
fi
if ! command -v swift >/dev/null 2>&1; then
  echo "error: swift toolchain is required to run PictureManagerCore integration tests." >&2
  exit 1
fi

TMP_ROOT="$(mktemp -d /tmp/pm-ios-it-XXXXXX)"
SERVER_PID=""

cleanup() {
  local exit_code=$?
  if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP_ROOT"
  exit "$exit_code"
}
trap cleanup EXIT INT TERM

mkdir -p \
  "$TMP_ROOT/users" \
  "$TMP_ROOT/samples/thumbs" \
  "$TMP_ROOT/samples/previews" \
  "$TMP_ROOT/private/thumbs" \
  "$TMP_ROOT/private/previews" \
  "$TMP_ROOT/apk" \
  "$TMP_ROOT/catalog"

# Pick an ephemeral free localhost TCP port and generate random test credentials
PORT="$(node -e "
  const net = require('node:net');
  const s = net.createServer();
  s.listen(0, '127.0.0.1', () => {
    const p = s.address().port;
    s.close(() => console.log(p));
  });
")"
OWNER_TOKEN="$(node -e "console.log('it-owner-' + require('node:crypto').randomBytes(16).toString('hex'))")"
STAFF_TOKEN="$(node -e "console.log('it-staff-' + require('node:crypto').randomBytes(16).toString('hex'))")"

LEGACY_SAMPLE_ID="a1b2c3d4e5f60001"
LEGACY_PRIVATE_ID="f6e5d4c3b2a10002"

# Seed synthetic legacy sample & private assets + search catalog inside /tmp only
node -e "
  const fs = require('node:fs');
  const path = require('node:path');
  const root = process.argv[1];
  const sampleId = process.argv[2];
  const privateId = process.argv[3];

  const sampleJpg = Buffer.concat([
    Buffer.from([0xff, 0xd8, 0xff, 0xe0]),
    Buffer.from('IOS_IT_SYNTHETIC_SAMPLE_JPEG_PAYLOAD_1234567890'),
    Buffer.from([0xff, 0xd9]),
  ]);
  const privateJpg = Buffer.concat([
    Buffer.from([0xff, 0xd8, 0xff, 0xe0]),
    Buffer.from('IOS_IT_SYNTHETIC_PRIVATE_JPEG_PAYLOAD_ABCDEFGHIJ'),
    Buffer.from([0xff, 0xd9]),
  ]);

  fs.writeFileSync(path.join(root, 'samples', 'thumbs', sampleId + '.jpg'), sampleJpg);
  fs.writeFileSync(path.join(root, 'samples', 'previews', sampleId + '.jpg'), sampleJpg);
  fs.writeFileSync(path.join(root, 'private', 'thumbs', privateId + '.jpg'), privateJpg);
  fs.writeFileSync(path.join(root, 'private', 'previews', privateId + '.jpg'), privateJpg);

  const catalog = {
    generated_at: new Date().toISOString(),
    items: [
      {
        id: sampleId,
        scope: 'sample',
        pool: 'sample_main',
        folder: '奔驰大G',
        ext: 'jpg',
        mime: 'image/jpeg',
        media_kind: 'image',
        brand: '奔驰',
        model: 'G级',
        summary: '奔驰G级暗夜前杠集成测试样图',
        w: 1600,
        h: 1200,
        size_bytes: sampleJpg.length,
      },
      {
        id: privateId,
        scope: 'private_family',
        pool: 'private_family',
        folder: '家庭留档',
        ext: 'jpg',
        mime: 'image/jpeg',
        media_kind: 'image',
        summary: '私密集成测试样图',
        w: 1200,
        h: 900,
        size_bytes: privateJpg.length,
      },
    ],
  };
  fs.writeFileSync(path.join(root, 'catalog', 'search_catalog.json'), JSON.stringify(catalog, null, 2));
" "$TMP_ROOT" "$LEGACY_SAMPLE_ID" "$LEGACY_PRIVATE_ID"

BASE_URL="http://127.0.0.1:$PORT"
echo "==> Starting isolated local picture-api server on $BASE_URL (workspace: $TMP_ROOT)"

PORT="$PORT" \
USERS_ROOT="$TMP_ROOT/users" \
SAMPLES_ROOT="$TMP_ROOT/samples" \
PRIVATE_ROOT="$TMP_ROOT/private" \
APK_ROOT="$TMP_ROOT/apk" \
CATALOG_PATH="$TMP_ROOT/catalog/search_catalog.json" \
PM_API_TOKEN="$OWNER_TOKEN" \
PM_STAFF_TOKEN="$STAFF_TOKEN" \
PM_PUBLIC_IMAGE_BASE_URL="$BASE_URL" \
PM_CN_IMAGE_BASE_URL="$BASE_URL" \
PM_DISK_RESERVE_BYTES="0" \
PM_SINGLE_UPLOAD_MAX_BYTES="33554432" \
node "$REPO_ROOT/services/picture-api/server.mjs" >"$TMP_ROOT/server.log" 2>&1 &
SERVER_PID=$!

# Wait for /health readiness
READY=0
for _ in $(seq 1 40); do
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "error: picture-api server exited unexpectedly." >&2
    cat "$TMP_ROOT/server.log" >&2
    exit 1
  fi
  if curl --noproxy '127.0.0.1,localhost' -fsS "$BASE_URL/health" >/dev/null 2>&1; then
    READY=1
    break
  fi
  sleep 0.25
done

if [[ "$READY" -ne 1 ]]; then
  echo "error: timed out waiting for $BASE_URL/health" >&2
  cat "$TMP_ROOT/server.log" >&2
  exit 1
fi

echo "==> Running RealBackendIntegrationTests against $BASE_URL"
NO_PROXY="127.0.0.1,localhost" \
no_proxy="127.0.0.1,localhost" \
PM_TEST_BASE_URL="$BASE_URL" \
PM_TEST_OWNER_TOKEN="$OWNER_TOKEN" \
PM_TEST_STAFF_TOKEN="$STAFF_TOKEN" \
PM_TEST_SAMPLE_ITEM_ID="$LEGACY_SAMPLE_ID" \
PM_TEST_PRIVATE_ITEM_ID="$LEGACY_PRIVATE_ID" \
swift test --package-path "$IOS_DIR/Packages/PictureManagerCore" --filter RealBackendIntegrationTests

echo "==> RealBackendIntegrationTests PASSED"
