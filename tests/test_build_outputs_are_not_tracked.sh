#!/usr/bin/env bash
# The SSR profile benchmark's outputs are build outputs: ignored, not tracked.
#
# `just profile-ssr` compiles benchmarks/ssr_profile.nim to the binary
# benchmarks/ssr_profile and runs it, and the run writes its timings to
# benchmarks/results/ssr_profile.json. Both used to be committed: every run
# then dirtied the tree, the recorded result went stale as the benchmark
# changed, and the binary, an ELF linked on one machine, carried that
# machine's library search path (its RUNPATH named a directory in the
# builder's home) into this public repository.
#
# Asserted:
#   - neither output is tracked: not the binary, and nothing under
#     benchmarks/results/;
#   - both are ignored: in a scratch repository carrying this checkout's
#     .gitignore files, the files `just profile-ssr` writes are not offered
#     for a commit, while the benchmark's sources still are (the rules do
#     not hide a source);
#   - no tracked file, anywhere in the tree, is an ELF object;
#   - positive controls: the same detectors report a planted ELF and
#     force-added outputs, so an empty answer above is not a detector that
#     cannot see.
#
# It reads the index and the .gitignore files with git only, and writes
# nothing in this checkout.
#
#   bash tests/test_build_outputs_are_not_tracked.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "${SCRATCH}"' EXIT

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

# What `just profile-ssr` writes, and the benchmark sources beside it.
outputs=(benchmarks/ssr_profile benchmarks/results/ssr_profile.json)
sources=(benchmarks/ssr_profile.nim benchmarks/run-wrk.sh)

# The tracked files among the outputs: the binary, or anything under the
# results directory.
tracked_outputs() {
  git -C "$1" ls-files -- benchmarks/ssr_profile benchmarks/results
}

# The tracked files that are ELF objects (they start with 0x7f "ELF"), read
# from the index rather than the working tree.
tracked_elf() {
  LC_ALL=C git -C "$1" grep --cached -a -l -e $'^\x7fELF' || [ $? -eq 1 ]
}

# Each finding on its own line, indented.
indent() { sed 's/^/    /'; }

found="$(tracked_outputs "${ROOT}")"
if [ -z "${found}" ]; then
  pass "the benchmark's outputs are not tracked"
else
  fail "the benchmark's outputs are tracked:"
  indent <<<"${found}"
fi

found="$(tracked_elf "${ROOT}")"
if [ -z "${found}" ]; then
  pass "no tracked file is an ELF object"
else
  fail "tracked ELF objects:"
  indent <<<"${found}"
fi

# A scratch repository with this checkout's ignore rules, after a run of
# `just profile-ssr`: the outputs exist beside the sources. Only the
# .gitignore files are read (not the global excludes file, nor
# .git/info/exclude), so the answer does not depend on the machine.
SIM="${SCRATCH}/checkout"
git -c init.defaultBranch=main init -q "${SIM}"
while IFS= read -r -d '' f; do
  case "${f}" in
    .gitignore | */.gitignore)
      mkdir -p "${SIM}/$(dirname "${f}")"
      cp "${ROOT}/${f}" "${SIM}/${f}"
      ;;
  esac
done < <(git -C "${ROOT}" ls-files -z)
for f in "${outputs[@]}" "${sources[@]}"; do
  mkdir -p "${SIM}/$(dirname "${f}")"
done
printf '\177ELF\002\001\001\000' >"${SIM}/benchmarks/ssr_profile"
printf '{}\n' >"${SIM}/benchmarks/results/ssr_profile.json"
for f in "${sources[@]}"; do : >"${SIM}/${f}"; done

offered="$(git -C "${SIM}" ls-files --others --exclude-per-directory=.gitignore)"
for f in "${outputs[@]}"; do
  if grep -qxF -- "${f}" <<<"${offered}"; then
    fail "${f} is not ignored: a run of \`just profile-ssr\` leaves it for a commit"
  else
    pass "${f} is ignored"
  fi
done
for f in "${sources[@]}"; do
  if grep -qxF -- "${f}" <<<"${offered}"; then
    pass "${f} is not ignored"
  else
    fail "${f} is ignored: the rules hide a source"
  fi
done

# Positive controls: the outputs force-added, as they once were committed.
git -C "${SIM}" add -f -- "${outputs[@]}"
found="$(tracked_outputs "${SIM}")"
for f in "${outputs[@]}"; do
  if grep -qxF -- "${f}" <<<"${found}"; then
    pass "control: a tracked ${f} is reported"
  else
    fail "control: a tracked ${f} is not reported"
  fi
done
if [ "$(tracked_elf "${SIM}")" = benchmarks/ssr_profile ]; then
  pass "control: a tracked ELF object is reported, and only it"
else
  fail "control: the planted ELF object is not reported alone: $(tracked_elf "${SIM}")"
fi

if [ "${failures}" -ne 0 ]; then
  echo "${failures} check(s) failed"
  exit 1
fi
echo "all checks passed"
