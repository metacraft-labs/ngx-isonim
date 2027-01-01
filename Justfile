# `{{rq}}` / `{{rqj}}` (runquota.just) in front of a heavy command make it take
# a lease from the host's RunQuota budget first, so several checkouts, agent
# sessions or CI jobs on one host share one budget. Where RunQuota is not
# installed both are empty and the recipes run the commands as before.
# `just test-runquota-bridge` checks that every heavy command takes one, but for
# the exceptions that tests/runquota-bridge.conf gives a reason for.
import 'runquota.just'

# ngx-isonim build and test targets

# --- Build ---

# Compile the nginx module .so (release) into build/
build:
    {{rq}} bash scripts/build-module.sh release build/ngx_http_isonim_module.so

# Compile the nginx module .so in debug mode (Nim checks, stack traces, -O0 -g)
build-debug:
    {{rq}} bash scripts/build-module.sh debug build/debug/ngx_http_isonim_module.so

# Compile the module with the apps the end-to-end tests drive
build-e2e:
    {{rq}} bash scripts/build-module.sh release build/e2e/release/ngx_http_isonim_module.so -d:ngxIsonimTestApps

# Build via Nix (produces result/lib/ngx_http_isonim_module.so)
build-nix:
    {{rq}} nix build .#module --override-input nim-faststreams path:../nim-faststreams --override-input isonim path:../isonim --override-input nim-everywhere path:../nim-everywhere

# Build the module from the locked inputs, as CI's benchmark job does
nix-build-module:
    {{rq}} nix build .#module

# Build nginx-with-isonim wrapper
build-nginx:
    {{rq}} nix build .#nginx-with-isonim --override-input nim-faststreams path:../nim-faststreams --override-input isonim path:../isonim --override-input nim-everywhere path:../nim-everywhere -o result-nginx

# Build baseline module
build-baseline:
    {{rq}} nix build .#nginx-baseline -o result-baseline

# --- Tests ---

# The request, response, request context and server-function modules are
# IsoNim's (isonim/server); the mock-mode tests compile against the sibling.
isonim_path := "--path:../isonim/src"

# Run unit tests (mock mode, no real nginx needed)
test:
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_adapter.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_handler.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_config.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_streaming_handler.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_request.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_response.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_nginx_headers.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_rpc.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_shm_table.nim
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_boundary.nim
    {{rq}} nim c -r tests/test_nimcache_is_worktree_local.nim
    # The module is built from the declared Nim path roots or not at all.
    bash tests/test_build_module_refuses_absent_paths.sh
    # The public-hygiene check refuses each shape it names, and only those.
    bash tests/test_check_public_hygiene.sh
    # The IsoNim code uses no retired resource, suspense or transition API and
    # keeps no hand-written async state (generation counters, pending flags,
    # phase enums) that the framework's async primitive replaces.
    {{rq}} nim c -r --hints:off -o:build/tests/test_no_legacy_isonim_apis tests/test_no_legacy_isonim_apis.nim

# Run E2E integration tests (mock mode)
test-e2e-integration:
    {{rq}} nim c -r -d:isNginxTest {{isonim_path}} tests/test_e2e_integration.nim

# Run IsoNim SSR tests (requires ../isonim)
test-isonim:
    {{rq}} nim c -r -d:isServer -d:asyncBackend=none --path:../isonim/src --path:../nim-everywhere/src --path:../nim-faststreams --path:../nim-stew tests/test_isonim_e2e.nim

# Run the end-to-end tests: real nginx with the real module, driven by curl.
# One release build with the e2e apps serves all but the debug-build test,
# which builds its own debug module.
test-e2e: build-e2e
    #!/usr/bin/env bash
    set -euo pipefail
    export NGX_ISONIM_E2E_MODULE="$PWD/build/e2e/release/ngx_http_isonim_module.so"
    {{rq}} bash tests/e2e/test_e2e.sh
    for t in test_request_context test_csp_nonce test_max_buffer_size test_rpc test_event_loop_timer test_async_streaming test_long_stream test_shm_zone test_worker_start test_single_process test_reload_inflight test_stream_loading_browser; do
      {{rq}} nim c -r --hints:off -o:build/e2e/$t tests/e2e/$t.nim
    done
    {{rq}} nim c -r --hints:off -o:build/e2e/t_boundary_channel tests/integration/t_boundary_channel.nim
    {{rq}} nim c -r --hints:off -o:build/e2e/t_boundary_reload tests/integration/t_boundary_reload.nim
    {{rq}} bash tests/e2e/test_streaming_debug.sh
    {{rq}} bash tests/e2e/test_rpc_asan.sh
    {{rq}} bash tests/e2e/test_shm_asan.sh
    {{rq}} bash tests/e2e/test_boundary_asan.sh
    just test-bench-responses

# The response-size benchmark against a real nginx with the release module,
# and its refusal to report an empty result (part of test-e2e)
test-bench-responses: build
    NGX_ISONIM_MODULE="$PWD/build/ngx_http_isonim_module.so" bash tests/test_bench_responses.sh

# The isonim_rpc, shared-memory zone and Boundary channel end-to-end tests
# against modules built with AddressSanitizer (and UBSan for the zones and
# the channels; part of test-e2e)
test-e2e-asan:
    {{rq}} bash tests/e2e/test_rpc_asan.sh
    {{rq}} bash tests/e2e/test_shm_asan.sh
    {{rq}} bash tests/e2e/test_boundary_asan.sh

# The streaming async app end-to-end tests alone (with their mutants;
# part of test-e2e)
test-e2e-streaming: build-e2e
    #!/usr/bin/env bash
    set -euo pipefail
    export NGX_ISONIM_E2E_MODULE="$PWD/build/e2e/release/ngx_http_isonim_module.so"
    {{rq}} nim c -r --hints:off -o:build/e2e/test_async_streaming tests/e2e/test_async_streaming.nim

# A loading boundary streamed after the shell and hydrated in Chromium
# (Playwright's library), with its negative controls and its mutant; part of
# test-e2e.  The browser comes from the flake's e2e-browser output, or from
# NGX_ISONIM_E2E_BROWSER when that names a built one.
test-e2e-stream-loading: build-e2e
    #!/usr/bin/env bash
    set -euo pipefail
    export NGX_ISONIM_E2E_MODULE="$PWD/build/e2e/release/ngx_http_isonim_module.so"
    {{rq}} nim c -r --hints:off -o:build/e2e/test_stream_loading_browser tests/e2e/test_stream_loading_browser.nim

# The long-lived streamed responses alone (bounded memory, the per-buffer
# limit, unsentBytes; with their mutants; part of test-e2e)
test-e2e-long-stream: build-e2e
    #!/usr/bin/env bash
    set -euo pipefail
    export NGX_ISONIM_E2E_MODULE="$PWD/build/e2e/release/ngx_http_isonim_module.so"
    {{rq}} nim c -r --hints:off -o:build/e2e/test_long_stream tests/e2e/test_long_stream.nim

# The shared-memory zone end-to-end tests alone (with their mutants)
test-e2e-shm: build-e2e
    #!/usr/bin/env bash
    set -euo pipefail
    export NGX_ISONIM_E2E_MODULE="$PWD/build/e2e/release/ngx_http_isonim_module.so"
    {{rq}} nim c -r --hints:off -o:build/e2e/test_shm_zone tests/e2e/test_shm_zone.nim

# The Interior-opened Boundary channel tests alone (with their mutants;
# part of test-e2e).  Their negative control needs an nginx without HTTP/2:
# NGX_ISONIM_NGINX_NO_HTTP2 names one, otherwise the test builds the flake's
# nginx-no-http2.
test-boundary: build-e2e
    #!/usr/bin/env bash
    set -euo pipefail
    export NGX_ISONIM_E2E_MODULE="$PWD/build/e2e/release/ngx_http_isonim_module.so"
    {{rq}} nim c -r --hints:off -o:build/e2e/t_boundary_channel tests/integration/t_boundary_channel.nim

# The workload-certificate renewal of the Boundary listener alone (with its
# mutants; part of test-e2e): a renewed certificate reaches new
# channels through a reload, and no channel outlives the certificate it was
# opened on.
test-boundary-reload: build-e2e
    #!/usr/bin/env bash
    set -euo pipefail
    export NGX_ISONIM_E2E_MODULE="$PWD/build/e2e/release/ngx_http_isonim_module.so"
    {{rq}} nim c -r --hints:off -o:build/e2e/t_boundary_reload tests/integration/t_boundary_reload.nim

# CI: `just test-e2e`, its full output also in test-logs/test-e2e.log
# (.github/workflows/e2e.yml uploads that directory).
ci-test-e2e:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    just test-e2e 2>&1 | tee test-logs/test-e2e.log

# Run all tests
test-all: test test-e2e-integration test-isonim test-e2e

# --- Server management ---

# Start baseline nginx (pure C, port 8089)
start-baseline: build-baseline
    @mkdir -p /tmp/ngx-baseline-test
    @pkill -f "nginx.*8089" 2>/dev/null || true
    @sleep 0.5
    ./result-baseline/bin/nginx-baseline 2>/dev/null
    @echo "Baseline running on http://127.0.0.1:8089/"

# Start isonim nginx (port 8088)
start-isonim: build-nginx
    @mkdir -p /tmp/ngx-isonim-test/{client_body,proxy,fastcgi,uwsgi,scgi,logs}
    @pkill -f "nginx.*8088" 2>/dev/null || true
    @sleep 0.5
    @rm -f /tmp/ngx-isonim-test/nginx.pid
    ./result-nginx/bin/nginx-isonim 2>/dev/null
    @echo "IsoNim running on http://127.0.0.1:8088/"

# Start both servers
start-all: start-baseline start-isonim

# Stop all nginx
stop:
    @pkill -f "nginx.*808[89]" 2>/dev/null || true
    @echo "Stopped."

# --- Profiling & Benchmarks ---

# Profile SSR pipeline phases (no nginx, pure Nim measurement)
profile-ssr:
    @mkdir -p benchmarks/results
    {{rq}} nim c -d:release -d:danger --opt:speed -d:isServer -d:asyncBackend=none \
      --path:../isonim/src --path:../nim-everywhere/src --path:../nim-faststreams --path:../nim-stew \
      -o:benchmarks/ssr_profile \
      benchmarks/ssr_profile.nim
    benchmarks/ssr_profile

# Run wrk against running servers (start them first with just start-all)
bench-nginx DURATION="10s" CONNECTIONS="10":
    bash benchmarks/run-wrk.sh {{DURATION}} {{CONNECTIONS}}

# Full benchmark: build, start, profile, wrk, stop
bench-all:
    @echo "=== Building ==="
    just build-baseline
    just build-nginx
    @echo ""
    @echo "=== SSR Pipeline Profile ==="
    just profile-ssr
    @echo ""
    @echo "=== Starting servers ==="
    just start-all
    @sleep 2
    @echo ""
    @echo "=== wrk Benchmark (10s, 10 connections) ==="
    just bench-nginx 10s 10
    @echo ""
    just stop

# Quick benchmark (5s, good for iteration)
bench-quick:
    just start-all
    @sleep 2
    just bench-nginx 5s 10
    just stop

# --- Cleanup ---

# Remove nimcache and build artifacts
clean:
    rm -rf nimcache build benchmarks/ssr_profile
    rm -f tests/test_adapter tests/test_handler tests/test_config
    rm -f tests/test_streaming_handler tests/test_e2e_integration
    rm -f tests/test_isonim_e2e tests/test_request tests/test_response
    rm -f tests/test_nginx_headers tests/test_nimcache_is_worktree_local
    rm -f tests/test_shm_table tests/test_boundary
    rm -rf tests/nimcache benchmarks/nimcache

# Entering the dev shell from another git repository must write nothing there,
# and entering it here keeps Reprobuild's managed hooks in their slots (needs
# `repro` on PATH). Runs `nix develop`, so it is not part of the in-shell test
# recipes.
test-dev-shell:
    bash tests/test_dev_shell_writes_nothing_elsewhere.sh
    bash tests/test_dev_shell_keeps_repro_hooks.sh

# Also a pre-commit hook; the script's header lists the rules. Arguments pass
# through: `just check-public-hygiene --commits origin/agents..HEAD`.
# No private references in the published tree (scripts/check-public-hygiene.sh)
check-public-hygiene *ARGS:
    scripts/check-public-hygiene.sh {{ARGS}}

# Every heavy command above takes a RunQuota lease (the exceptions are in
# tests/runquota-bridge.conf), and the check fails when a prefix is removed
# (tests/test_runquota_bridge.sh; needs `runquota` and `runquotad` on PATH).
test-runquota-bridge:
    bash tests/test_runquota_bridge.sh --require
    bash tests/test_runquota_bridge.sh --require --mutate-drop-bridge
