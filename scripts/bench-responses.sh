#!/usr/bin/env bash
#
# Measures the SSR response sizes of the production module for CI benchmark
# tracking (the `Response Size Metrics` job of .github/workflows/benchmark.yml).
#
# Starts a real nginx with the production module (the `hello` and `tasks`
# apps, hydration on, as nix/nginx-with-isonim.nix serves them) in a private
# temporary prefix on a free port, waits until it answers, runs
# `collect-metrics.sh --responses` against it and stops it again.  The JSON
# array (github-action-benchmark's custom format) goes to stdout, every
# diagnostic to stderr.
#
# The module is the one named by NGX_ISONIM_MODULE, or a release build
# (scripts/build-module.sh release ...).  Needs nginx and curl on PATH: the
# dev shell provides both, and `nix run .#bench-responses` runs this script
# with the Nix-built module and the matching nginx.
#
# Exits non-zero, printing nothing on stdout, when nginx does not start or
# when any response could not be measured: a benchmark that measured nothing
# must not report success.  (The job used to start the server with
# `test-e2e --start-only`, a flag test_e2e.sh never had, and published `[ ]`.)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="$(mktemp -d)"

# shellcheck disable=SC2329
cleanup() {
  if [[ -f "${WORK_DIR}/nginx.pid" ]]; then
    kill "$(cat "${WORK_DIR}/nginx.pid")" 2>/dev/null || true
  fi
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

die() {
  echo "bench-responses: $*" >&2
  exit 1
}

port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

MODULE="${NGX_ISONIM_MODULE:-}"
if [[ -z "${MODULE}" ]]; then
  MODULE="${WORK_DIR}/ngx_http_isonim_module.so"
  echo "bench-responses: building the release module..." >&2
  if ! bash "${SCRIPT_DIR}/build-module.sh" release "${MODULE}" >"${WORK_DIR}/build.log" 2>&1; then
    tail -40 "${WORK_DIR}/build.log" >&2
    die "module build failed"
  fi
fi
[[ -f "${MODULE}" ]] || die "module not found: ${MODULE}"
# nginx resolves a relative load_module path against its prefix (WORK_DIR),
# not against the caller's directory.
MODULE="$(cd "$(dirname "${MODULE}")" && pwd)/$(basename "${MODULE}")"

# Writes the server configuration for port $1.  The locations mirror
# nix/nginx-with-isonim.nix, so the sizes are those of the production setup.
write_conf() {
  mkdir -p "${WORK_DIR}"/{logs,client_body,proxy,fastcgi,uwsgi,scgi}
  cat >"${WORK_DIR}/nginx.conf" <<EOF
load_module ${MODULE};

worker_processes 1;
error_log ${WORK_DIR}/error.log;
pid ${WORK_DIR}/nginx.pid;

events {
  worker_connections 64;
}

http {
  access_log off;
  client_body_temp_path ${WORK_DIR}/client_body;
  proxy_temp_path ${WORK_DIR}/proxy;
  fastcgi_temp_path ${WORK_DIR}/fastcgi;
  uwsgi_temp_path ${WORK_DIR}/uwsgi;
  scgi_temp_path ${WORK_DIR}/scgi;

  server {
    listen 127.0.0.1:$1;
    location / {
      isonim_ssr on;
      isonim_ssr_app hello;
      isonim_ssr_hydration on;
    }
    location /tasks {
      isonim_ssr on;
      isonim_ssr_app tasks;
      isonim_ssr_hydration on;
    }
  }
}
EOF
}

# A fixed port would collide with other jobs on a shared runner.  The connect
# probe only skips ports that are obviously taken; nginx's own bind() decides,
# and a start that fails with EADDRINUSE is retried on another port.
PORT=0
for attempt in $(seq 1 10); do
  for _ in $(seq 1 50); do
    candidate=$((20000 + RANDOM % 30000))
    if ! port_open "${candidate}"; then
      PORT=${candidate}
      break
    fi
  done
  write_conf "${PORT}"
  rm -f "${WORK_DIR}/error.log"
  if nginx -c "${WORK_DIR}/nginx.conf" -p "${WORK_DIR}" -e "${WORK_DIR}/error.log" \
    </dev/null >"${WORK_DIR}/start.log" 2>&1; then
    break
  fi
  if [[ "${attempt}" -lt 10 ]] &&
    grep -qF "Address already in use" "${WORK_DIR}/start.log" "${WORK_DIR}/error.log" 2>/dev/null; then
    echo "bench-responses: port ${PORT} is in use; retrying on another" >&2
    continue
  fi
  cat "${WORK_DIR}/start.log" "${WORK_DIR}/error.log" >&2 2>/dev/null || true
  die "nginx did not start"
done

# nginx daemonizes after binding, but the worker may not be accepting yet:
# wait until /hello answers rather than until the port opens.
BASE_URL="http://127.0.0.1:${PORT}"
ready=false
for _ in $(seq 1 200); do
  if curl -sf -o /dev/null "${BASE_URL}/hello"; then
    ready=true
    break
  fi
  sleep 0.05
done
if [[ "${ready}" != true ]]; then
  cat "${WORK_DIR}/error.log" >&2 2>/dev/null || true
  die "nginx on port ${PORT} did not answer /hello"
fi

echo "bench-responses: nginx pid $(cat "${WORK_DIR}/nginx.pid") answering on port ${PORT}" >&2
NGX_ISONIM_URL="${BASE_URL}" bash "${SCRIPT_DIR}/collect-metrics.sh" --responses
