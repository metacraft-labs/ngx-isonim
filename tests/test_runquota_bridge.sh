#!/usr/bin/env bash
#
# test_runquota_bridge.sh -- every heavy command this repository's Justfile
# runs outside the Reprobuild graph takes a RunQuota lease through `{{rq}}`
# (`runquota run`) or `{{rqj}}` (`runquota jobserver`), and two sessions
# running a bridged recipe at once stay inside one shared budget.
#
# WHY IT EXISTS. A recipe that loses its prefix still passes: the command runs
# unbridged and the only difference is that every checkout, agent session or
# CI job on a host then assumes it owns every core. This test notices. What is
# particular to this repository is read from its Justfile and from the optional
# `tests/runquota-bridge.conf` (below).
#
# WHAT IS READ FROM THE JUSTFILE.
#   * the bridged recipes: every recipe with a `{{rq}}` or `{{rqj}}` line of
#     its own, or one that reaches such a line through a `just <recipe>` line.
#     Each is run with `--no-deps`: a dependency is checked as a recipe of its
#     own, and a recipe that runs what its dependency built (a stub builds
#     nothing) is not run for its dependency's lines;
#   * the heavy programs: the first word after each `{{rq}} ` / `{{rqj}} `
#     (`nim`, `cargo`, `nix`, ...). Where that word is `bash` or `sh`, the
#     heavy program is the script it runs, and that script is replaced in the
#     staged checkout instead. A word that is an absolute path (a system
#     program such as `/usr/bin/env`) cannot be stubbed; a recipe that runs
#     one is listed in `skip_recipes` with its reason.
#
# WHAT IS REAL.
#   * the real `just` runs the REAL `Justfile` and `runquota.just`, in two
#     staged copies of the repository's tracked tree;
#   * a REAL `runquotad` on a private socket in a scratch directory, with a
#     one-slot budget, and the REAL `runquota run` / `runquota jobserver`
#     bridge, found by the real probe in `runquota.just`.
#
# WHAT IS MOCKED, AND WHY. The heavy programs are STUB executables placed
# first on PATH (and the heavy scripts are stub copies in the staged tree).
# The real recipes compile, link and run suites; running them twice over to
# measure scheduling would measure the compiler. The property under test is
# which commands the Justfile hands to the bridge and that the bridge bounds
# them, so each stub stands in for "a process that holds one slot for a
# moment" and logs its argv, whether it ran under a lease (RunQuota exports
# RUNQUOTA_RUN_WIDTH to the command it starts) and when it started and ended.
#
# THE CHECKS.
#   0. no line of any recipe starts a compiler, Nix, a package manager or a
#      script without the prefix, unless `unbridged_ok` names it with its
#      reason. This one only reads the Justfile, so it also sees a recipe that
#      lost its only prefix, which the checks below would no longer select.
#      It knows the programs listed in `static_unprefixed`, at the start of a
#      command; not one behind another program (`env`, `timeout`), inside
#      `$(...)` or on a continuation line;
#   1. each bridged recipe, run alone, starts at least as many leased heavy
#      commands as it has bridged lines, and NO heavy command without a lease
#      (a line of a heavy program that lost its prefix fails here). A program
#      that neither a prefixed line nor the list of check 0 names is not known
#      to this test: it runs for real and is not counted. Only a review of the
#      Justfile covers that case;
#   2. the first bridged recipe that ran to completion, run by two sessions
#      at once on the one-slot budget, never has two heavy commands running
#      at the same time, and both sessions ran their heavy commands.
#
# THE FALSIFYING MUTATION is built in: `--mutate-drop-bridge` strips `{{rq}} `
# and `{{rqj}} ` from the staged Justfile. With the flag the test exits 0 only
# when the mutated run failed each way it must: some heavy command ran
# without a lease (check 1), two ran at once in the contended run (check 2, so
# that check is shown able to fail too), and check 0 reported every prefix
# when that one alone was removed.
#
# NEEDS bash 5 (associative arrays, `mapfile`, and `EPOCHREALTIME` for the
# stub's microsecond timestamps; BSD `date` has no `%N`), as the flake dev
# shells provide. An older bash is refused (exit 3).
#
# PER-REPOSITORY SETTINGS, `tests/runquota-bridge.conf` (bash, optional):
#   skip_recipes=(name ...)          bridged recipes not run here, each with
#                                    its reason in a comment beside it
#   declare -A recipe_args=([name]="a b")   arguments for a recipe that
#                                    requires some (default: the word `stub`
#                                    for each required parameter)
#   real_commands=(regex ...)        command lines (`<program> <args>`) a stub
#                                    hands to the real program instead, for a
#                                    query a recipe needs the answer of, such
#                                    as `cargo metadata`; each with its reason
#   quiet_scripts=(path ...)         scripts a recipe runs that are replaced by
#                                    a no-op in the staged checkout (a check
#                                    that builds through another recipe or
#                                    needs a toolchain this test does not
#                                    stage); each with its reason
#   unbridged_ok=(regex ...)         commands (from their first word, without
#                                    variable assignments) that check 0 accepts
#                                    without the prefix; each with its reason
#   unleased_ok=(regex ...)          stub invocations (argv as logged) that
#                                    may run without a lease, e.g. a
#                                    `cargo metadata` the recipe runs to read
#                                    paths; each with its reason
#
# Run: bash tests/test_runquota_bridge.sh [--require] [--mutate-drop-bridge]
#
# Exit codes:
#   0  every check passed (with --mutate-drop-bridge: the mutated run failed,
#      as it must)
#   1  a check failed (with --mutate-drop-bridge: the mutated run PASSED,
#      which means the test cannot tell a bridged Justfile from an unbridged
#      one)
#   3  not run: no `just`, no `runquota` with the `run` verb, no `runquotad`
#      beside it, or no git checkout (with --require this is exit 1); the
#      reason is printed

set -uo pipefail

if [ "${BASH_VERSINFO[0]:-0}" -lt 5 ]; then
  echo "NOT RUN: bash ${BASH_VERSION} is older than 5 (run it in the dev shell)"
  for arg in "$@"; do [ "${arg}" = --require ] && exit 1; done
  exit 3
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
require=0
mutate=0
for arg in "$@"; do
  case "${arg}" in
  --require) require=1 ;;
  --mutate-drop-bridge) mutate=1 ;;
  *)
    echo "unknown argument: ${arg}" >&2
    exit 2
    ;;
  esac
done

not_run() {
  echo "NOT RUN: $*"
  [ "${require}" -eq 1 ] && exit 1
  exit 3
}

command -v just >/dev/null 2>&1 || not_run "no just on PATH"
command -v git >/dev/null 2>&1 || not_run "no git on PATH"
git -C "${repo_root}" rev-parse --git-dir >/dev/null 2>&1 || not_run "${repo_root} is not a git checkout"
rq_cli="$(command -v runquota 2>/dev/null || true)"
[ -n "${RUNQUOTA_BIN_DIR:-}" ] && rq_cli="${RUNQUOTA_BIN_DIR}/runquota"
[ -n "${rq_cli}" ] && [ -x "${rq_cli}" ] || not_run "no runquota on PATH (or in RUNQUOTA_BIN_DIR)"
rq_dir="$(dirname "${rq_cli}")"
rqd="${rq_dir}/runquotad"
[ -x "${rqd}" ] || not_run "no runquotad beside ${rq_cli}"
# A runquota that predates `run` prints its usage and exits 0 for it.
"${rq_cli}" run --adapter list 2>/dev/null | grep -q '^adapters' ||
  not_run "${rq_cli} has no \`run\` verb"

skip_recipes=()
declare -A recipe_args=()
real_commands=()
quiet_scripts=()
unbridged_ok=()
unleased_ok=()
conf="${repo_root}/tests/runquota-bridge.conf"
# shellcheck source=/dev/null
[ -f "${conf}" ] && . "${conf}"

checks=0
failures=0
ok() {
  checks=$((checks + 1))
  printf '  [OK]     %s\n' "$*"
}
bad() {
  checks=$((checks + 1))
  failures=$((failures + 1))
  printf '  [FAILED] %s\n' "$*"
}

work="$(mktemp -d "${TMPDIR:-/tmp}/rq-bridge.XXXXXX")" && [ -n "${work}" ] ||
  { echo "no scratch folder" >&2; exit 1; }
# Canonical (no `//`, no symlink), so the stub can drop its own directory
# from PATH by exact match.
# An empty name must never get past here: `cd ""` stays in the checkout in some
# versions of bash, and cleanup removes this folder.
work="$(cd "${work}" && pwd -P)" && [ -n "${work}" ] || exit 1
daemon_pid=""
contended_pids=()
cleanup() {
  local p
  for p in "${contended_pids[@]}"; do kill "${p}" 2>/dev/null; done
  [ -n "${daemon_pid}" ] && kill "${daemon_pid}" 2>/dev/null && wait "${daemon_pid}" 2>/dev/null
  rm -rf "${work:?}"
}
# A stopped run removes its own scratch folder too: exit through the EXIT
# trap on the usual stop signals.
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

justfile="${repo_root}/Justfile"
[ -f "${justfile}" ] || justfile="${repo_root}/justfile"
[ -f "${justfile}" ] || not_run "no Justfile in ${repo_root}"

# --- the bridged recipes, read from the real Justfile ------------------------
# `<recipe> <number of bridged lines it runs> <required parameters>`.
recipe_counts="$(awk '
  function closure(r,    n, i, k, parts) {
    if (r in seen) return 0
    seen[r] = 1
    n = own[r]
    k = split(calls[r], parts, " ")
    for (i = 1; i <= k; i++) n += closure(parts[i])
    return n
  }
  /^[@A-Za-z0-9_-]+( [^:]*)?:([^=]|$)/ {
    cur = $0
    sub(/^@/, "", cur)
    sub(/[ :].*/, "", cur)
    names[++nnames] = cur
    d = $0
    sub(/^[^:]*:/, "", d)
    gsub(/\([^)]*\)/, "", d)
    deps[cur] = d
    own[cur] = 0
    h = $0
    sub(/:.*/, "", h)
    k = split(h, parts, " ")
    req[cur] = 0
    for (i = 2; i <= k; i++) if (parts[i] !~ /^[*+]/ && parts[i] !~ /=/) req[cur]++
    next
  }
  /^[^ \t]/ { cur = ""; next }
  cur != "" {
    line = $0
    if (line ~ /^[ \t]*#/) next
    own[cur] += gsub(/\{\{ *rqj? *\}\}/, "", line) ? 1 : 0
    t = $0
    sub(/^[ \t]+/, "", t)
    if (t ~ /^@?just( --no-deps)? [A-Za-z0-9_-]+$/) { n = split(t, w, " "); calls[cur] = calls[cur] " " w[n] }
  }
  END {
    for (i = 1; i <= nnames; i++) {
      delete seen
      n = closure(names[i])
      if (n > 0) print names[i], n, req[names[i]]
    }
  }' "${justfile}")"

# The heavy programs and heavy scripts: the word after each bridge prefix.
heavy_words="$(grep -oE '\{\{ *rqj? *\}\} +[^ ;|&)]+( +[^ ;|&)]+)?' "${justfile}" |
  sed -E 's/\{\{ *rqj? *\}\} +//' | sort -u)"
heavy_programs=()
heavy_scripts=()
while read -r w1 w2; do
  [ -z "${w1}" ] && continue
  case "${w1}" in
  bash | sh)
    [ -n "${w2:-}" ] && heavy_scripts+=("${w2}")
    ;;
  /*) ;; # a system program: not stubbable (see the header)
  */*) heavy_scripts+=("${w1}") ;;
  *) heavy_programs+=("${w1}") ;;
  esac
done <<<"${heavy_words}"
mapfile -t heavy_programs < <(printf '%s\n' "${heavy_programs[@]}" | sort -u)

# --- check 0: no heavy command without the prefix, read from a Justfile --------
# static_unprefixed JUSTFILE -> one `<recipe>: <command>` line per finding.
static_unprefixed() {
  local line cur="" cont=0 was part re accepted
  # What may stand before a command: blanks, `@`, `-`, `(`, a shell keyword.
  local lead='^(([-@(]|[[:space:]]|(do|then|else|elif|exec|if|while|!)[[:space:]])+)(.*)$'
  while IFS= read -r line || [ -n "${line}" ]; do
    was="${cont}"
    cont=0
    [[ "${line}" == *\\ ]] && cont=1
    [ "${was}" -eq 1 ] && continue
    if [[ "${line}" =~ ^@?([A-Za-z0-9_-]+)(\ [^:]*)?:([^=]|$) ]]; then
      cur="${BASH_REMATCH[1]}"
      continue
    fi
    [[ "${line}" =~ ^[[:space:]] ]] || cur=""
    [ -n "${cur}" ] || continue
    [[ "${line}" =~ ^[[:space:]]*# ]] && continue
    line="${line//&&/$'\n'}"
    line="${line//;/$'\n'}"
    line="${line//|/$'\n'}"
    while IFS= read -r part; do
      while [[ "${part}" =~ ${lead} ]]; do part="${BASH_REMATCH[4]}"; done
      while [[ "${part}" =~ ^[A-Za-z_][A-Za-z0-9_]*=(\"[^\"]*\"|[^[:space:]]*)[[:space:]]+(.*)$ ]]; do part="${BASH_REMATCH[2]}"; done
      case "${part%%[[:space:]]*}" in
      nim | nimble | nix | cargo | make | ninja | cc | gcc | clang | node | npm | npx | yarn | pnpm | bash | sh) ;;
      scripts/* | ./scripts/* | tests/* | ./tests/*) ;;
      *) continue ;;
      esac
      accepted=0
      for re in "${unbridged_ok[@]}"; do [[ "${part}" =~ ${re} ]] && accepted=1; done
      [ "${accepted}" -eq 1 ] || printf '%s: %s\n' "${cur}" "${part}"
    done <<<"${line}"
  done <"$1"
}

n_recipes="$(printf '%s\n' "${recipe_counts}" | grep -c . || true)"
if [ "${n_recipes}" -eq 0 ]; then
  echo "no recipe in ${justfile} reaches a {{rq}} or {{rqj}} line"
  exit 1
fi

# --- the stub -----------------------------------------------------------------
# Logs `<start-us> <end-us> <leased|unleased> <session> <argv...>` to
# $BRIDGE_LOG and holds for $BRIDGE_HOLD seconds. It never forks (a timed
# `read` on a FIFO it never writes, not `sleep`), so it is one process.
stubs="${work}/stubs"
mkdir -p "${stubs}"
{ printf '#!%s\n' "${BASH}"; cat; } >"${stubs}/.stub" <<'STUB'
# A command line the settings hand to the real program: run that, unlogged.
if [ -n "${BRIDGE_REAL:-}" ] && [ -f "${BRIDGE_REAL}" ]; then
  while IFS= read -r re; do
    if [[ "$(basename "$0") $*" =~ ${re} ]]; then
      self="$(cd "$(dirname "$0")" && pwd)"
      PATH="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -vxF "${self}" | paste -sd: -)" exec "$(basename "$0")" "$@"
    fi
  done <"${BRIDGE_REAL}"
fi
start="${EPOCHREALTIME/[.,]/}"
fifo="$(mktemp -u "${BRIDGE_TMP:-/tmp}/hold.XXXXXX")"
mkfifo "${fifo}"
exec 9<>"${fifo}"
rm -f "${fifo}"
read -r -t "${BRIDGE_HOLD:-0.2}" -u 9 _ || true
lease=unleased
# `runquota run` and `runquota jobserver` both export the granted width.
[ -n "${RUNQUOTA_RUN_WIDTH:-}" ] && lease=leased
printf '%s %s %s %s %s %s\n' "${start}" "${EPOCHREALTIME/[.,]/}" "${lease}" "${BRIDGE_SESSION:-?}" \
  "$(basename "$0")" "$*" >>"${BRIDGE_LOG}"
# A compile names its output (`--out:X`, `-o:X`, `-o X`): leave a no-op
# executable there, so a later line of the recipe that runs the output finds
# one (it is not a heavy program and logs nothing).
prev=""
for a in "$@"; do
  out=""
  case "${a}" in
  --out:* | --out=*) out="${a#--out?}" ;;
  -o:*) out="${a#-o:}" ;;
  esac
  [ "${prev}" = "-o" ] && out="${a}"
  prev="${a}"
  if [ -n "${out}" ] && [ ! -e "${out}" ]; then
    mkdir -p "$(dirname "${out}")"
    printf '#!/bin/sh\nexit 0\n' >"${out}"
    chmod +x "${out}"
  fi
done
exit 0
STUB
chmod +x "${stubs}/.stub"
real="${work}/real-commands.txt"
printf '%s\n' "${real_commands[@]}" | grep . >"${real}" || true
for p in "${heavy_programs[@]}"; do
  cp "${stubs}/.stub" "${stubs}/${p}"
done

# --- staged checkouts ---------------------------------------------------------
# The tracked tree (and the edited, not yet committed one), so `cd <dir>` and
# relative paths in the recipes resolve, committed into a scratch repository
# of its own (no hooks run there); the heavy scripts are stub copies.
stage() {
  local dir="$1" s
  mkdir -p "${dir}"
  (cd "${repo_root}" && git ls-files -z --cached --others --exclude-standard |
    while IFS= read -r -d '' f; do [ -e "${f}" ] && printf '%s\0' "${f}"; done |
    tar --null -T - -cf -) | tar -xf - -C "${dir}"
  # A git checkout of its own, for recipes that list their inputs with git.
  git -C "${dir}" init -q && git -C "${dir}" add -A &&
    git -C "${dir}" -c user.name=bridge -c user.email=bridge@localhost \
      -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm staged
  for s in "${heavy_scripts[@]}"; do
    s="${s#./}"
    mkdir -p "${dir}/$(dirname "${s}")"
    cp "${stubs}/.stub" "${dir}/${s}"
  done
  for s in "${quiet_scripts[@]}"; do
    printf '#!/bin/sh\nexit 0\n' >"${dir}/${s#./}"
    chmod +x "${dir}/${s#./}"
  done
  if [ "${mutate}" -eq 1 ]; then
    local jf="${dir}/$(basename "${justfile}")"
    sed -E 's/\{\{ *rqj? *\}\} *//g' "${jf}" >"${jf}.mutated" && mv "${jf}.mutated" "${jf}"
  fi
}
stage "${work}/co-a"
stage "${work}/co-b"

# --- a private daemon with a one-slot budget ----------------------------------
sock="${work}/d.sock"
export RUNQUOTA_SOCKET="${sock}"
export RUNQUOTA_ENDPOINT_SCOPE=private
# A lease this test itself runs under exports its width and stats key; a stub
# that inherited them would count as leased with the bridge removed.
unset RUNQUOTA_USER_ENDPOINT_DIR RUNQUOTA_ENDPOINT_GROUP RUNQUOTA_ENDPOINT_OWNER_UID \
  RUNQUOTA_EXIT_WITH_PARENT RUNQUOTA_EXIT_WITH_PARENT_PID LISTEN_PID LISTEN_FDS \
  LISTEN_FDNAMES RUNQUOTA_CLASS RUNQUOTA_PARENT_LEASE RUNQUOTA_RUN_WIDTH RUNQUOTA_RUN_STATS_KEY \
  MAKEFLAGS CARGO_MAKEFLAGS RQ RQJ
"${rqd}" --socket "${sock}" --host-config "${work}/host.toml" \
  --host-identity-file "${work}/host-id" --estimate-db "${work}/est.sqlite" \
  --no-write-stats --ambient-sample-interval-millis 0 \
  --memory-pressure-source unavailable --cpu-milli 1000 \
  >"${work}/daemon.log" 2>&1 &
daemon_pid=$!
up=0
for _ in $(seq 1 100); do
  if "${rq_cli}" status >/dev/null 2>&1; then
    up=1
    break
  fi
  sleep 0.1
done
if [ "${up}" -ne 1 ]; then
  echo "the private daemon did not answer on ${sock}:" >&2
  cat "${work}/daemon.log" >&2
  exit 1
fi

echo "=== ${n_recipes} bridged recipes, heavy programs: ${heavy_programs[*]:-none}; scripts: ${heavy_scripts[*]:-none} ==="
echo "    runquota: ${rq_cli}  ($("${rq_cli}" --version 2>&1 | head -1))"
[ "${mutate}" -eq 1 ] && echo "    MUTATION: {{rq}} and {{rqj}} removed from the staged Justfile"
echo

# run_recipe SESSION LOG RECIPE ARGS... -> exit status of `just RECIPE ARGS...`
run_recipe() {
  local session="$1" log="$2"
  shift 2
  (
    cd "${work}/co-${session}" || exit 99
    export PATH="${stubs}:${rq_dir}:${PATH}" BRIDGE_LOG="${log}" \
      BRIDGE_SESSION="${session}" BRIDGE_TMP="${work}" BRIDGE_REAL="${real}"
    just --no-deps "$@" >"${log}.out" 2>&1
  )
}

is_skipped() {
  local r="$1" s
  for s in "${skip_recipes[@]}"; do [ "${s}" = "${r}" ] && return 0; done
  return 1
}
unleased_allowed() {
  local line="$1" re
  for re in "${unleased_ok[@]}"; do [[ "${line}" =~ ${re} ]] && return 0; done
  return 1
}

unprefixed="$(static_unprefixed "${work}/co-a/$(basename "${justfile}")")"
if [ -z "${unprefixed}" ]; then
  ok "every compiler, Nix and script line has the prefix or a reason not to"
else
  while IFS= read -r line; do echo "           no prefix: ${line}"; done <<<"${unprefixed}"
  bad "$(grep -c . <<<"${unprefixed}") command(s) have neither the prefix nor a reason in tests/runquota-bridge.conf"
fi

first_recipe=""
first_args=()
unleased_total=0
while read -r recipe count nreq; do
  [ -z "${recipe}" ] && continue
  if is_skipped "${recipe}"; then
    echo "  [SKIP]   ${recipe} (tests/runquota-bridge.conf)"
    continue
  fi
  if [ -n "${recipe_args[${recipe}]+x}" ]; then
    read -r -a args <<<"${recipe_args[${recipe}]}"
  else
    args=()
    for ((i = 0; i < nreq; i++)); do args+=(stub); done
  fi
  log="${work}/alone-${recipe}.log"
  : >"${log}"
  BRIDGE_HOLD=0.05 run_recipe a "${log}" "${recipe}" "${args[@]}"
  status=$?
  leased="$(grep -c ' leased ' "${log}" || true)"
  unleased=0
  while read -r line; do
    [ -z "${line}" ] && continue
    unleased_allowed "${line}" && continue
    unleased=$((unleased + 1))
    echo "           unleased: ${line#* * * * }"
  done < <(grep ' unleased ' "${log}" || true)
  unleased_total=$((unleased_total + unleased))
  # The contended run takes the first recipe that ran to completion, so it
  # runs under the mutation too (where every recipe fails check 1).
  if [ "${status}" -eq 0 ] && [ -z "${first_recipe}" ]; then
    first_recipe="${recipe}"
    first_args=("${args[@]}")
    first_count="${count}"
  fi
  if [ "${status}" -ne 0 ]; then
    bad "${recipe}: \`just ${recipe}\` exited ${status} (output: $(tail -3 "${log}.out" | tr '\n' ' '))"
  elif [ "${leased}" -lt "${count}" ] || [ "${unleased}" -gt 0 ]; then
    bad "${recipe}: ${leased} leased heavy command(s), ${count} expected; ${unleased} unleased"
  else
    ok "${recipe}: ${leased} leased heavy command(s) (${count} bridged lines), none unleased"
  fi
done <<<"${recipe_counts}"

# --- two sessions at once on the one-slot budget ------------------------------
if [ -n "${first_recipe}" ]; then
  log="${work}/contended.log"
  : >"${log}"
  BRIDGE_HOLD=0.5 run_recipe a "${log}" "${first_recipe}" "${first_args[@]}" &
  pa=$!
  BRIDGE_HOLD=0.5 run_recipe b "${log}" "${first_recipe}" "${first_args[@]}" &
  pb=$!
  contended_pids=("${pa}" "${pb}")
  wait "${pa}"
  sa=$?
  wait "${pb}"
  sb=$?
  # Peak number of stub intervals open at one instant.
  peak="$(awk '{ print $1, 1; print $2, -1 }' "${log}" | sort -n -k1,1 -k2,2n |
    awk '{ c += $2; if (c > m) m = c } END { print m + 0 }')"
  contended_pids=()
  na="$(awk '$4 == "a"' "${log}" | wc -l | tr -d ' ')"
  nb="$(awk '$4 == "b"' "${log}" | wc -l | tr -d ' ')"
  if [ "${sa}" -ne 0 ] || [ "${sb}" -ne 0 ]; then
    bad "contended ${first_recipe}: the sessions exited ${sa} and ${sb}"
  elif [ "${na}" -lt "${first_count}" ] || [ "${nb}" -lt "${first_count}" ]; then
    bad "contended ${first_recipe}: sessions ran ${na} and ${nb} heavy commands, ${first_count} each expected"
  elif [ "${peak}" -gt 1 ]; then
    bad "contended ${first_recipe}: ${peak} heavy commands ran at once on a one-slot budget"
  else
    ok "contended ${first_recipe}: two sessions, at most ${peak} heavy command at once"
  fi
elif [ "${mutate}" -eq 0 ]; then
  bad "no bridged recipe passed alone, so the contended run has nothing to run"
fi

echo
echo "${checks} checks, ${failures} failed"
if [ "${mutate}" -eq 1 ]; then
  # Each prefix removed alone, the rest in place: check 0 must report it.
  singles=0
  missed=0
  before="$(static_unprefixed "${justfile}" | wc -l)"
  while IFS=: read -r nr _; do
    singles=$((singles + 1))
    sed -E "${nr}s/\{\{ *rqj? *\}\} *//" "${justfile}" >"${work}/single.just"
    if [ "$(static_unprefixed "${work}/single.just" | wc -l)" -le "${before}" ]; then
      missed=$((missed + 1))
      echo "  NOT REPORTED when its prefix alone is removed: line ${nr}"
    fi
  done < <(grep -nE '^[[:space:]]+[^#[:space:]].*\{\{ *rqj? *\}\}|^[[:space:]]+\{\{ *rqj? *\}\}' "${justfile}")
  echo "each prefix removed alone: ${singles} tried, ${missed} not reported"
  if [ "${unleased_total}" -gt 0 ] && [ "${peak:-0}" -gt 1 ] && [ "${singles}" -gt 0 ] && [ "${missed}" -eq 0 ]; then
    echo "MUTATION DETECTED: without the bridge ${unleased_total} heavy command(s) ran unleased and ${peak} ran at once"
    exit 0
  fi
  echo "MUTATION NOT DETECTED: without the bridge ${unleased_total} heavy command(s) ran unleased and at most ${peak:-0} at once; ${missed} of ${singles} single prefixes missed"
  exit 1
fi
[ "${failures}" -eq 0 ]
