#!/usr/bin/env bash
# The response-size benchmark measures a real server, and refuses to report
# success when it measured nothing.
#
# The `Response Size Metrics` job once started its server with
# `test-e2e --start-only`, a flag tests/e2e/test_e2e.sh never parsed: the
# smoke suite ran on its own port and exited, nothing answered on 8088, and
# `collect-metrics.sh --responses` printed `[ ]` and exited 0, so the job
# published an empty benchmark.
#
# Asserted, against a real nginx with the real production module (no mocks):
#   1. scripts/bench-responses.sh (what `nix run .#bench-responses` and the
#      job run) exits 0 and prints a JSON array with both /hello and /tasks
#      metrics, each a positive byte count, and leaves no nginx running.
#   2. collect-metrics.sh --responses against a port nobody listens on exits
#      non-zero and prints nothing on stdout (no `[ ]` to publish).
#   3. collect-metrics.sh --module with no module to measure does the same.
#
# Uses the module named by NGX_ISONIM_MODULE, or lets bench-responses.sh build
# the release module.  Needs nginx, curl and jq on PATH (the dev shell provides all three).
#
#   bash tests/test_bench_responses.sh
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# --- 1. The benchmark measures a running server --------------------------
if ! bash "$REPO/scripts/bench-responses.sh" >"$SCRATCH/out.json" 2>"$SCRATCH/err.log"; then
  cat "$SCRATCH/err.log" >&2
  fail "bench-responses.sh exited non-zero"
fi
# Exactly the two metrics, each a positive whole number of bytes.
jq -e '
  type == "array"
  and ([.[].name] | sort) == ["ngx-isonim-response-hello", "ngx-isonim-response-tasks"]
  and all(.[]; .unit == "bytes" and (.value | type) == "number"
                and .value > 0 and .value == (.value | floor))
' "$SCRATCH/out.json" >/dev/null ||
  fail "bench-responses.sh printed no valid metrics: $(cat "$SCRATCH/out.json")"
echo "PASS: bench-responses.sh measured /hello and /tasks"

# The server it started is stopped again: bench-responses.sh names its master
# pid on stderr, and that process no longer exists once the script returns.
pid=$(sed -nE 's/^bench-responses: nginx pid ([0-9]+) answering on port [0-9]+$/\1/p' "$SCRATCH/err.log")
[[ -n "$pid" ]] || fail "bench-responses.sh did not name the nginx it started: $(cat "$SCRATCH/err.log")"
for _ in $(seq 1 100); do
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.05
done
! kill -0 "$pid" 2>/dev/null || fail "nginx (pid $pid) still runs after bench-responses.sh returned"
echo "PASS: bench-responses.sh stopped the nginx it started"

# --- 2. Nothing answering is a failure, not `[ ]` -------------------------
if NGX_ISONIM_URL="http://127.0.0.1:1" bash "$REPO/scripts/collect-metrics.sh" --responses \
  >"$SCRATCH/none.json" 2>"$SCRATCH/none.log"; then
  fail "collect-metrics.sh --responses exited 0 with no server: $(cat "$SCRATCH/none.json")"
fi
[[ ! -s "$SCRATCH/none.json" ]] || fail "collect-metrics.sh --responses printed output with no server: $(cat "$SCRATCH/none.json")"
grep -qF "/hello" "$SCRATCH/none.log" || fail "collect-metrics.sh --responses did not name /hello"
echo "PASS: collect-metrics.sh --responses refuses an unreachable server"

# --- 3. No module is a failure, not `[ ]` ---------------------------------
# (NGX_ISONIM_MODULE is cleared: collect-metrics.sh measures it when set, and
# `just test-bench-responses` sets it.)
if (cd "$SCRATCH" && NGX_ISONIM_MODULE="" bash "$REPO/scripts/collect-metrics.sh" --module \
  >"$SCRATCH/nomod.json" 2>"$SCRATCH/nomod.log"); then
  fail "collect-metrics.sh --module exited 0 with no module: $(cat "$SCRATCH/nomod.json")"
fi
[[ ! -s "$SCRATCH/nomod.json" ]] || fail "collect-metrics.sh --module printed output with no module"
echo "PASS: collect-metrics.sh --module refuses a missing module"
