#!/usr/bin/env bash
# scripts/build-module.sh builds the module from the Nim path roots it is
# given (NGX_ISONIM_PATHS, or the workspace siblings) or not at all.
#
# Nim does not fail on a --path that does not exist: it resolves the import
# from the user's nimble store instead. For faststreams that store holds the
# upstream package, which has no `nginx` async backend, so a workspace
# without the nim-faststreams sibling failed deep in the compile
# ("Unrecognized network backend: nginx"), and a store holding a compatible
# copy would have built the module from code no lock names. The script now
# refuses an absent root before compiling and passes --noNimblePath.
#
# Asserted:
#   - an absent root (first or second position) is refused with exit 2, the
#     message names it, and Nim is never started;
#   - positive control: with every root present the check lets the build go
#     on, and the compile is started with --noNimblePath and every root on
#     --path.
#
# MOCK, justified: `nim` is a recording stand-in placed first on PATH. What
# is under test is the script's argument and refusal logic, which runs
# before the compile; a real compile would take a minute, need the nginx
# headers of the dev shell, and could not show that Nim was *not* started.
# The real compile is covered by every end-to-end test (`just test-e2e`).
#
#   bash tests/test_build_module_refuses_absent_paths.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT}/scripts/build-module.sh"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "${SCRATCH}"' EXIT

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

# Stand-in headers: one header, so the include-path scan has a directory.
mkdir -p "${SCRATCH}/headers/include/nginx/core"
: >"${SCRATCH}/headers/include/nginx/core/ngx_config.h"

# The recording `nim`: writes its arguments, one per line, and fails, so
# the script stops right after starting it.
mkdir -p "${SCRATCH}/bin"
cat >"${SCRATCH}/bin/nim" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" >"${SCRATCH}/nim-args"
exit 1
EOF
chmod +x "${SCRATCH}/bin/nim"

for d in faststreams stew isonim-src everywhere-src; do
  mkdir -p "${SCRATCH}/roots/${d}"
done
R="${SCRATCH}/roots"
ABSENT="${SCRATCH}/no-such-root"

# Runs the script with the given NGX_ISONIM_PATHS; sets `rc` and `err`.
run_build() {
  : >"${SCRATCH}/stderr"
  set +e
  PATH="${SCRATCH}/bin:${PATH}" \
    NGX_DEV_HEADERS="${SCRATCH}/headers" \
    NGX_ISONIM_NIMCACHE="${SCRATCH}/nimcache" \
    NGX_ISONIM_PATHS="$1" \
    bash "${SCRIPT}" release "${SCRATCH}/out/m.so" >/dev/null 2>"${SCRATCH}/stderr"
  rc=$?
  set -e
  err="$(cat "${SCRATCH}/stderr")"
}

check_refused() {
  local label="$1" paths="$2"
  [ -e "${SCRATCH}/nim-args" ] && mv "${SCRATCH}/nim-args" "${SCRATCH}/nim-args.old"
  run_build "${paths}"
  if [ "${rc}" -eq 2 ]; then pass "${label}: exit 2"; else fail "${label}: exit ${rc}, expected 2"; fi
  if grep -qF "'${ABSENT}' does not exist" <<<"${err}"; then
    pass "${label}: the message names the absent root"
  else
    fail "${label}: the message does not name the absent root: ${err}"
  fi
  if [ -e "${SCRATCH}/nim-args" ]; then
    fail "${label}: nim was started"
  else
    pass "${label}: nim was not started"
  fi
}

check_refused "absent faststreams root" \
  "${ABSENT}:${R}/stew:${R}/isonim-src:${R}/everywhere-src"
check_refused "absent stew root" \
  "${R}/faststreams:${ABSENT}:${R}/isonim-src:${R}/everywhere-src"

# Positive control: every root present.
[ -e "${SCRATCH}/nim-args" ] && mv "${SCRATCH}/nim-args" "${SCRATCH}/nim-args.old"
run_build "${R}/faststreams:${R}/stew:${R}/isonim-src:${R}/everywhere-src"
if [ -e "${SCRATCH}/nim-args" ]; then
  pass "all roots present: the compile is started"
  if grep -qxF -- "--noNimblePath" "${SCRATCH}/nim-args"; then
    pass "all roots present: the compile has --noNimblePath"
  else
    fail "all roots present: the compile has no --noNimblePath"
  fi
  for d in faststreams stew isonim-src everywhere-src; do
    if grep -qxF -- "--path:${R}/${d}" "${SCRATCH}/nim-args"; then
      pass "all roots present: --path:${d}"
    else
      fail "all roots present: no --path for ${d}"
    fi
  done
else
  fail "all roots present: the compile was not started (exit ${rc}): ${err}"
fi

if [ "${failures}" -ne 0 ]; then
  echo "${failures} check(s) failed"
  exit 1
fi
echo "all checks passed"
