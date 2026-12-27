#!/usr/bin/env bash
# scripts/check-public-hygiene.sh refuses the shapes a private reference takes
# in this public tree and in its commit messages. This test plants such shapes
# in scratch messages, a scratch repository's history and a scratch tree, and
# checks what the script reports and how it exits.
#
# Asserted:
#   - a planning identifier is refused wherever it stands between characters
#     that are not letters or digits, `_` included (`test_<id>`, `<id>_case`,
#     in a message, a file's text and a file's name); alone it is refused too
#     (the control);
#   - a project-management or specification repository's name (`<name>-pm`,
#     `<name>-specs`) is refused when joined to a word by `_`, on either side
#     (`<name>-pm_notes`, `_<name>-specs_draft`), in a message, a file's text
#     and a file's name; alone it is refused too (the control). Names that
#     only resemble one (`-pm2_`, `-pmo_`, `_pm_`, `-specsx_`, `-spec_`) pass;
#   - GitHub's merge subject ("Merge pull request #N from
#     metacraft-labs/<branch>") is not taken for a private repository, in a
#     message and in `--commits`; the branch is still read by the other
#     rules (a planning identifier in it is refused), and a private
#     repository elsewhere in the same message, or in a subject that is not
#     a merge subject, is still refused (the controls);
#   - a message with none of the shapes passes.
#
# No mocks: the real script runs on real files and a real git repository in
# a scratch directory.
#
# The planted shapes are assembled at run time, so this file itself carries
# none of them and passes the script's own tree check.
#
#   bash tests/test_check_public_hygiene.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT}/scripts/check-public-hygiene.sh"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "${SCRATCH}"' EXIT

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

m=M
ID="IFP-${m}9"        # a planning identifier
ORG="metacraft""-labs"
PM="x-p""m"           # a project-management repository's name
SPECS="y-spec""s"     # a specification repository's name

# check NAME WANT_RC WANT_RE REFUSE_RE -- ARGS...: runs the script with ARGS,
# from the directory RUN_IN (the current one when unset or empty); the exit code must be WANT_RC, its output must match WANT_RE (when not
# empty) and must not match REFUSE_RE (when not empty).
check() {
  local name="$1" want_rc="$2" want_re="$3" refuse_re="$4" rc=0 err
  shift 5
  err="$(cd "${RUN_IN:-.}" && bash "${SCRIPT}" "$@" 2>&1)" || rc=$?
  if [[ "${rc}" != "${want_rc}" ]]; then
    fail "${name}: exit ${rc}, expected ${want_rc}; output: ${err}"
  elif [[ -n "${want_re}" ]] && ! grep -Eq -- "${want_re}" <<<"${err}"; then
    fail "${name}: no report matching '${want_re}'; output: ${err}"
  elif [[ -n "${refuse_re}" ]] && grep -Eq -- "${refuse_re}" <<<"${err}"; then
    fail "${name}: a report matching '${refuse_re}'; output: ${err}"
  else
    pass "${name}"
  fi
}

message() {
  local file="${SCRATCH}/msg-$1"
  printf '%b\n' "$2" >"${file}"
  echo "${file}"
}

# --- planning identifiers next to `_` -----------------------------------------

check "id alone is refused (control)" 1 "planning-id: 1:${ID}\$" "" -- \
  --message-file "$(message alone "test: cover ${ID} alone")"
check "id after _ is refused" 1 "planning-id: 1:${ID}\$" "" -- \
  --message-file "$(message after "test: cover test_${ID}")"
check "id before _ is refused" 1 "planning-id: 1:${ID}\$" "" -- \
  --message-file "$(message before "test: cover ${ID}_case")"
check "id with a letter suffix before _ is refused" 1 "planning-id: 1:${ID}b\$" "" -- \
  --message-file "$(message suffix "test: cover ${ID}b_case")"
check "a clean message passes" 0 "" "check-public-hygiene: .*:" -- \
  --message-file "$(message clean "fix(boundary): re-arm send_timeout on progress")"

# --- -pm and -specs names next to `_` -----------------------------------------

check "pm name alone is refused (control)" 1 "pm-repo: 1:${PM}\$" "" -- \
  --message-file "$(message pm-alone "docs: see ${PM} notes")"
check "pm name before _ is refused" 1 "pm-repo: 1:${PM}\$" "" -- \
  --message-file "$(message pm-before "docs: see ${PM}_notes")"
check "pm name between _ is refused" 1 "pm-repo: 1:${PM}\$" "" -- \
  --message-file "$(message pm-between "docs: see _${PM}_notes")"
check "pm name after _ is refused" 1 "pm-repo: 1:${PM}\$" "" -- \
  --message-file "$(message pm-after "docs: see notes_${PM}")"
check "specs name alone is refused (control)" 1 "specs-repo: 1:${SPECS}\$" "" -- \
  --message-file "$(message specs-alone "docs: see ${SPECS} draft")"
check "specs name before _ is refused" 1 "specs-repo: 1:${SPECS}\$" "" -- \
  --message-file "$(message specs-before "docs: see ${SPECS}_draft")"
check "specs name between _ is refused" 1 "specs-repo: 1:${SPECS}\$" "" -- \
  --message-file "$(message specs-between "docs: see _${SPECS}_draft")"
check "specs name after _ is refused" 1 "specs-repo: 1:${SPECS}\$" "" -- \
  --message-file "$(message specs-after "docs: see draft_${SPECS}")"
# Near-misses: the name does not end in `-pm` or `-specs` at the `_`.
for near in "${PM}2_notes" "${PM}o_notes" "x_p""m_notes" "${SPECS}x_draft" \
  "y-spec_draft" "p""m_notes" "_-p""m_notes"; do
  check "near-miss ${near} passes" 0 "" "check-public-hygiene: .*:" -- \
    --message-file "$(message "near-${near}" "docs: see ${near}")"
done

# --- GitHub's merge subjects ----------------------------------------------------

check "merge subject passes" 0 "" "org-repo" -- \
  --message-file "$(message merge \
    "Merge pull request #8 from ${ORG}/agents-to-dev-2026-11-09\n\nPromote agents")"
check "id in a merge subject's branch is refused" 1 "planning-id: 1:${ID}\$" "org-repo" -- \
  --message-file "$(message merge-id "Merge pull request #9 from ${ORG}/fix-${ID}")"
check "a repository in a merge's body is refused (control)" 1 \
  "org-repo: 3:${ORG}/secret-thing" "org-repo: 1:" -- \
  --message-file "$(message merge-body \
    "Merge pull request #10 from ${ORG}/topic\n\nSee ${ORG}/secret-thing")"
check "a repository in another subject is refused (control)" 1 \
  "org-repo: 1:${ORG}/secret-thing" "" -- \
  --message-file "$(message other "Merge ${ORG}/secret-thing into agents")"
check "a merge subject on a later line is refused (control)" 1 \
  "org-repo: 2:${ORG}/topic" "" -- \
  --message-file "$(message later \
    "docs: quote a subject\nMerge pull request #11 from ${ORG}/topic")"

# --- --commits and the tree, in a scratch repository ----------------------------

REPO="${SCRATCH}/repo"
git init -q -b agents "${REPO}"
g() {
  git -C "${REPO}" -c maintenance.auto=false -c user.name=test \
    -c user.email=test@example.invalid -c commit.gpgsign=false "$@"
}
echo "hello" >"${REPO}/README.txt"
g add README.txt
g commit -q -m "docs: start"
base="$(g rev-parse HEAD)"
g switch -q -c topic
echo "more" >>"${REPO}/README.txt"
g commit -q -am "docs: more"
g switch -q agents
g merge -q --no-ff topic -m "Merge pull request #8 from ${ORG}/agents-to-dev-2026-11-09"

RUN_IN="${REPO}"   # --commits reads the repository it runs in
check "--commits: a merge subject passes" 0 "read 2 commit messages" "org-repo" -- \
  --commits "${base}..HEAD"
merged="$(g rev-parse HEAD)"
g commit -q --allow-empty -m "test: cover the ${ID}_notes case"
check "--commits: an id before _ is refused" 1 "planning-id: 1:${ID}\$" "org-repo" -- \
  --commits "${merged}..HEAD"

RUN_IN=
check "tree: clean (control)" 0 "" "check-public-hygiene: .*:" -- "${REPO}"
echo "see test_${ID}_notes" >"${REPO}/notes.txt"
check "tree: an id between _ in a file is refused" 1 \
  "notes.txt: planning-id: 1:${ID}\$" "" -- "${REPO}"
mv "${REPO}/notes.txt" "${REPO}/x_${ID}_notes.txt"
check "tree: an id between _ in a file name is refused" 1 \
  "\(file name\): planning-id: 1:${ID}\$" "" -- "${REPO}"
mv "${REPO}/x_${ID}_notes.txt" "${REPO}/draft.txt"
echo "see _${SPECS}_draft" >"${REPO}/draft.txt"
check "tree: a specs name between _ in a file is refused" 1 \
  "draft.txt: specs-repo: 1:${SPECS}\$" "" -- "${REPO}"
mv "${REPO}/draft.txt" "${REPO}/${PM}_notes.txt"
check "tree: a pm name before _ in a file name is refused" 1 \
  "\(file name\): pm-repo: 1:${PM}\$" "" -- "${REPO}"

if ((failures > 0)); then
  echo "${failures} failure(s)"
  exit 1
fi
echo "all passed"
