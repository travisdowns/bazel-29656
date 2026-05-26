#!/bin/bash
# Reproduces a toolchains_llvm "could not find clang" failure that fires when:
#   1. startup --experimental_remote_repo_contents_cache is enabled in BOTH
#      the warmup build (pass 0) and the failing build (pass 1).
#   2. pass 1 uses a fresh --output_user_root (no on-disk toolchain repo).
#   3. pass 1 has at least one action that misses the action cache and must
#      run locally. We force this with --action_env=FOO=<stamp>.
#
# Not to be confused with bug #29649 (--repository_cache + --output_user_root).
# This reproducer does NOT pass --repository_cache.
set -euo pipefail
cd "$(dirname "$0")" || exit 2

CONTAINER="${CONTAINER:-bazel-rrcc-repro-cache}"
IMAGE="${IMAGE:-buchgr/bazel-remote-cache:v2.6.1}"
PORT="${PORT:-9192}"
STATUS_PORT="${STATUS_PORT:-8180}"
BAZEL="${BAZEL:-bazel}"
SUFFIX="${SUFFIX:-$(date +%s)-$$}"
WORK0="${WORK0:-/tmp/bazel-rrcc-work0-$SUFFIX}"
WORK1="${WORK1:-/tmp/bazel-rrcc-work1-$SUFFIX}"
TARGET="${TARGET:-//:repro}"

teardown() {
  echo "=== teardown ==="
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  rm -rf /tmp/bazel-rrcc-* 2>/dev/null || true
}
[ "${1:-}" = "down" ] && {
  teardown
  exit 0
}
RUN_PASS0=1
[ "${1:-}" = "pass1" ] && RUN_PASS0=0
trap teardown EXIT

echo "=== starting bazel-remote container '$CONTAINER' on 127.0.0.1:$PORT (status :$STATUS_PORT) ==="
docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
docker run -d --name "$CONTAINER" \
  -p "127.0.0.1:$PORT:9092" -p "127.0.0.1:$STATUS_PORT:8080" \
  "$IMAGE" \
  --max_size=10 --zstd_implementation=cgo --enable_endpoint_metrics >/dev/null
for _ in $(seq 1 30); do
  curl -sf -o /dev/null --max-time 1 "http://127.0.0.1:$STATUS_PORT/status" && break
  sleep 1
done
curl -sf -o /dev/null --max-time 2 "http://127.0.0.1:$STATUS_PORT/status" || {
  echo "  ERROR: bazel-remote status endpoint not reachable on :$STATUS_PORT" >&2
  exit 1
}
echo "  cache up"

REMOTE_CACHE="grpc://localhost:$PORT"

PASS0_FLAG="${PASS0_FLAG:-1}"
PASS0_STARTUP=()
[ "$PASS0_FLAG" = "1" ] && PASS0_STARTUP=(--experimental_remote_repo_contents_cache)

RC0=skip
if [ "$RUN_PASS0" = "1" ]; then
  echo
  echo "=== pass 0 (warmup, flag=$PASS0_FLAG, fresh local): expect SUCCESS ==="
  RC0=0
  "$BAZEL" "${PASS0_STARTUP[@]}" --output_user_root="$WORK0" \
    build "$TARGET" --remote_cache="$REMOTE_CACHE" 2>&1 | tail -6 || RC0=$?
  echo "  pass 0 exit: $RC0"
  echo "  remote cache state:"
  curl -s "http://127.0.0.1:$STATUS_PORT/status" | python3 -m json.tool 2>/dev/null | grep -E 'NumFiles|CurrSize' || true
fi

echo
FOO="$(date +%s)-$$"
echo "=== pass 1 (repro, flag ENABLED, fresh local, warm remote, forced miss): expect FAIL ==="
echo "  forcing miss with --action_env=FOO=$FOO"
RC1=0
"$BAZEL" --experimental_remote_repo_contents_cache --output_user_root="$WORK1" \
  build "$TARGET" --remote_cache="$REMOTE_CACHE" --action_env="FOO=$FOO" 2>&1 | tail -20 || RC1=$?
echo "  pass 1 exit: $RC1"

echo
echo "==================== summary ===================="
echo "  pass 0 (flag=$PASS0_FLAG, fresh local, cold remote)             exit: $RC0"
echo "  pass 1 (flag on,    fresh local, warm remote, forced miss) exit: $RC1"
if { [ "$RC0" = "0" ] || [ "$RC0" = "skip" ]; } && [ "$RC1" != "0" ]; then
  echo "  REPRODUCED"
else
  echo "  NOT REPRODUCED"
fi
echo "  cleanup: $0 down"
