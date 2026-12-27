#!/usr/bin/env bash
#
# This repository is public. Its files and commit messages must make sense to
# any reader, so they must not point into places that reader cannot see: an
# organisation's private repositories, internal plans, or the machine a change
# was written on. This script refuses the generic forms such references take.
# It carries no list of private names: it recognises shapes, and an allow-list
# of the public repositories this tree may name.
#
# A file's name is published with its contents, so the text rules below apply
# to both.
#
# Rules:
#
#   planning-id   an internal planning identifier: a milestone (capital
#                 letters, `-M`, a number, maybe a letter) or a requirement
#                 (capital letters, `-AREQ`, a number), wherever it stands
#                 between characters that are not letters or digits (`_`
#                 included: one joined to a word by `_`, on either side, is
#                 refused);
#   pm-repo       a project-management repository (`<name>-pm`), also when
#                 joined to a word by `_`, on either side;
#   specs-repo    a specification repository (`<name>-specs`), also when
#                 joined to a word by `_`, on either side;
#   issue-file    a dated issue file of a planning repository
#                 (`issues/<yyyy>-<mm>-<dd>-<title>`);
#   plan-file     a milestones plan (`<name>.milestones.org`);
#   home-path     an absolute path inside someone's home directory;
#   org-repo      a repository of the metacraft-labs organisation that is not
#                 on the allow-list below (add one only after checking that it
#                 is public). In a commit message, the branch that GitHub's
#                 merge subject names ("Merge pull request #N from
#                 metacraft-labs/<branch>") is not a repository: this rule
#                 skips it, and the other rules still read it;
#   missing-doc   a Markdown file named in the tree that the tree does not
#                 carry: a citation of a document the reader cannot open (cite
#                 a public document by its URL instead);
#   outside-link  a relative Markdown link that leaves the repository.
#
# The last two apply to the tree only, not to commit messages.
#
# What it cannot catch, by design: a private name written bare (a repository's
# name without `metacraft-labs/`, a lower-case branch name). Recognising those
# needs the private names, which a public script must not carry; a check run
# from the private side covers them.
#
# Usage:
#   scripts/check-public-hygiene.sh [ROOT]          the tracked files, and the
#                                                   new ones git does not ignore
#   scripts/check-public-hygiene.sh --message-file FILE
#                                                   one commit message
#   scripts/check-public-hygiene.sh --commits RANGE the messages of the commits
#                                                   in RANGE (`origin/agents..HEAD`)
#
# It prints how many files or messages it read and fails when that is zero, so
# a wrong ROOT or an empty RANGE cannot pass as clean. The pre-commit hook in
# .pre-commit-config.yaml runs the first form. That form reads untracked files
# too, as they may be committed next: a scratch file that trips a rule fails
# every commit until it is moved out of the tree or ignored.
#
# tests/test_check_public_hygiene.sh plants each rule's shapes and checks what
# the script reports.

set -euo pipefail

# Public repositories of the organisation that this tree may name.
public_repos=(
  ngx-isonim
  isonim
  nim-everywhere
  nim-faststreams
  devops-modules
  metacraft-github-actions
  reprobuild
)

# These three are matched in a copy of the text where `_` is a space: `\b`
# then bounds the identifier or name by what is not a letter or a digit (`_`
# being a word character, `\b` alone would let one joined to a word by `_`
# through).
planning_id='\b[A-Z][A-Z0-9]{1,9}-(M[0-9]+[a-z]?|AREQ[0-9]+)\b'
pm_repo='\b[a-z][a-z0-9-]*-pm\b'
specs_repo='\b[a-z][a-z0-9-]*-specs\b'
issue_file='issues/[0-9]{4}-[0-9]{2}-[0-9]{2}-'
plan_file='[A-Za-z0-9_.-]*[A-Za-z0-9_-]\.milestones\.org\b'
home_path='(/home|/Users)/[A-Za-z0-9._-]+/'
# A name may contain dots, but a sentence's full stop is not part of it.
org_repo='metacraft-labs/[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*'
# A Markdown file named anywhere in a line, with the URL it is part of, if any.
doc_name='([A-Za-z][A-Za-z0-9+.-]*://)?[A-Za-z0-9_./-]*[A-Za-z0-9_-]\.md\b'

problems=0
report() {
  echo "check-public-hygiene: $*" >&2
  problems=$((problems + 1))
}

is_public_repo() {
  local name="${1%.git}" repo
  for repo in "${public_repos[@]}"; do
    [[ "$name" == "$repo" ]] && return 0
  done
  return 1
}

# check_text LABEL FILE [org|no-org|message]: the text rules, on one file's
# contents. The org-repo rule applies unless the third argument is `no-org`;
# with `message` it skips the branch of a GitHub merge subject on the first
# line.
check_text() {
  local label="$1" file="$2" org="${3:-org}" rule pattern line match
  for rule in planning-id pm-repo specs-repo issue-file plan-file home-path; do
    case "$rule" in
      planning-id) pattern="$planning_id" ;;
      pm-repo) pattern="$pm_repo" ;;
      specs-repo) pattern="$specs_repo" ;;
      issue-file) pattern="$issue_file" ;;
      plan-file) pattern="$plan_file" ;;
      home-path) pattern="$home_path" ;;
    esac
    while IFS= read -r line; do
      report "$label: $rule: $line"
    done < <(
      case "$rule" in
        planning-id | pm-repo | specs-repo) tr '_' ' ' <"$file" ;;
        *) cat "$file" ;;
      esac | grep -EnoI -- "$pattern" || true
    )
  done
  if [[ "$org" != no-org ]]; then
    while IFS= read -r line; do
      match="${line#*:}"
      if ! is_public_repo "${match#metacraft-labs/}"; then
        report "$label: org-repo: $line (not on the allow-list of public repositories)"
      fi
    done < <(
      if [[ "$org" == message ]]; then
        # GitHub's subject for a merged pull request names the head branch
        # by its owner: `metacraft-labs/` there is no repository's name.
        sed -E '1s%^(Merge pull request #[0-9]+ from )metacraft-labs/%\1%' "$file"
      else
        cat "$file"
      fi | grep -EnoI -- "$org_repo" || true
    )
  fi
}

# stays_inside PATH: PATH, relative to the root (the current directory),
# never climbs above it. Lexical, the way a reader's browser resolves a
# relative link: a sibling checkout next to this one exists on the author's
# machine, not the reader's.
stays_inside() {
  local -a parts
  local part depth=0
  [[ "$1" != /* ]] || return 1
  IFS=/ read -r -a parts <<<"$1"
  for part in ${parts[@]+"${parts[@]}"}; do
    case "$part" in
      "" | .) ;;
      ..)
        depth=$((depth - 1))
        ((depth >= 0)) || return 1
        ;;
      *) depth=$((depth + 1)) ;;
    esac
  done
}

# Every Markdown file a file names must be one this tree carries, found from
# the root or from the naming file's directory. URLs are left to the reader.
check_docs() {
  local file="$1" line name path
  while IFS= read -r line; do
    name="${line#*:}"
    case "$name" in
      *://*) continue ;;
    esac
    for path in "$name" "$(dirname "$file")/$name"; do
      if [[ -e "$path" ]] && stays_inside "$path"; then
        continue 2
      fi
    done
    report "$file: missing-doc: $line (not in this repository; cite a public URL)"
  done < <(grep -EnoI -- "$doc_name" "$file" || true)
}

# Relative links in a Markdown file must resolve inside the root.
check_links() {
  local file="$1" target
  while IFS= read -r target; do
    target="${target#](}"
    target="${target%)}"
    target="${target%%#*}"
    target="${target%% *}"
    case "$target" in
      "" | /* | *://* | mailto:*) continue ;;
    esac
    if ! stays_inside "$(dirname "$file")/$target"; then
      report "$file: outside-link: $target"
    fi
  done < <(grep -Eo -- '\]\([^)]+\)' "$file" || true)
}

case "${1:-}" in
  --message-file)
    message="${2:?--message-file needs a file}"
    if [[ ! -s "$message" ]]; then
      report "the commit message $message is empty"
    else
      # Lines starting with '#' are git's comments, not part of the message.
      scratch="$(mktemp)"
      trap 'rm -f "$scratch"' EXIT
      grep -v '^#' "$message" >"$scratch" || true
      check_text "commit message" "$scratch" message
      echo "check-public-hygiene: read 1 commit message"
    fi
    ;;
  --commits)
    range="${2:?--commits needs a revision range}"
    scratch="$(mktemp)"
    trap 'rm -f "$scratch"' EXIT
    count=0
    while IFS= read -r commit; do
      count=$((count + 1))
      git log -1 --format=%B "$commit" >"$scratch"
      check_text "commit ${commit:0:12}" "$scratch" message
    done < <(git rev-list "$range")
    if ((count == 0)); then
      report "no commits in $range"
    fi
    echo "check-public-hygiene: read $count commit messages"
    ;;
  -*)
    echo "usage: $0 [ROOT] | --message-file FILE | --commits RANGE" >&2
    exit 2
    ;;
  *)
    root="$(realpath "${1:-$(git rev-parse --show-toplevel)}")"
    cd "$root"
    # Each name goes through a file of its own: check_text reads its input
    # once per rule, which a pipe would allow only once.
    name="$(mktemp)"
    trap 'rm -f "$name"' EXIT
    count=0
    while IFS= read -r -d '' file; do
      [[ -f "$file" ]] || continue
      count=$((count + 1))
      printf '%s\n' "$file" >"$name"
      check_text "$file (file name)" "$name" no-org
      case "$file" in
        # The locks are written by tools from the dependency graph, and
        # repro.lock records each pinned repository's visibility itself;
        # keeping them to the allow-list would make every re-pin depend on
        # a hand-kept list. The other rules still apply to them.
        flake.lock | repro.lock) check_text "$file" "$file" no-org ;;
        *) check_text "$file" "$file" ;;
      esac
      check_docs "$file"
      case "$file" in
        *.md) check_links "$file" ;;
      esac
    done < <(git ls-files -z --cached --others --exclude-standard)
    if ((count == 0)); then
      report "found no files under $root"
    fi
    echo "check-public-hygiene: read $count files"
    ;;
esac

if ((problems > 0)); then
  echo "check-public-hygiene: $problems problem(s)" >&2
  exit 1
fi
