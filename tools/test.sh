#!/usr/bin/env bash
# test.sh — fast regression: run only the test suites that the changed files touch, in parallel.
# Usage: tools/test.sh [--all] [--base REF] [--jobs N] [--list] [suite...]
#   default   changed = files differing from the base (REF, default origin/main, else main) + uncommitted + untracked
#   suite...  run exactly these (names as in tests/<name>.test.sh)
#   --all     every suite        --list  print the selection and exit        --jobs N  parallel suites (default: CPU count)
# Selection: a changed tests/<name>.test.sh selects itself; any other changed file selects every suite that names its
# basename (or its command name, e.g. kb-lite for commands/kb-lite.md); spec/ selects the spec suites. A changed
# non-doc file that no suite names selects ALL suites (fail-safe). Docs outside commands/ and agents/ select nothing.
# Exit: 0 all selected suites pass (or none selected) · 1 a suite failed · 2 usage. bash 3.2+.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"; cd "$ROOT"
all=0; list=0; base=""; jobs=""; picked=""
while [ $# -gt 0 ]; do
  case "$1" in
    --all) all=1 ;; --list) list=1 ;;
    --base) [ $# -ge 2 ] || { echo "--base needs a ref" >&2; exit 2; }; base="$2"; shift ;;
    --jobs) [ $# -ge 2 ] && [[ "$2" =~ ^[1-9][0-9]*$ ]] || { echo "--jobs needs a positive integer" >&2; exit 2; }; jobs="$2"; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) [ -f "tests/$1.test.sh" ] || { echo "no such suite: $1" >&2; exit 2; }; picked="$picked $1" ;;
  esac; shift
done
[ -n "$jobs" ] || jobs="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"
every="$(for f in tests/*.test.sh; do basename "$f" .test.sh; done)"

select_changed(){
  if [ -z "$base" ]; then
    if git rev-parse -q --verify origin/main >/dev/null; then base=origin/main; else base=main; fi
  fi
  local changed f b n hits sel=""
  changed="$({ git diff --name-only "$base"...HEAD 2>/dev/null || git diff --name-only "$base"; git diff --name-only HEAD; git ls-files -o --exclude-standard; } | awk 'length' | sort -u)"
  [ -n "$changed" ] || return 0
  while IFS= read -r f; do
    case "$f" in
      tests/*.test.sh) sel="$sel $(basename "$f" .test.sh)"; continue ;;
      spec/*) sel="$sel spec-companions derive normalize-v4 finalize"; continue ;;
      tools/test.sh) continue ;;
      commands/*|agents/*) ;;
      *.md|docs/*|LICENSE*|NOTICE*|.gitignore) continue ;;
    esac
    b="$(basename "$f")"; n="${b%.*}"
    hits="$(grep -lF -e "$b" -e "/$n" tests/*.test.sh 2>/dev/null | sed 's#tests/##; s#\.test\.sh$##' | tr '\n' ' ')"
    if [ -z "$hits" ]; then echo "test: no suite names $f; running all suites" >&2; printf '%s\n' "$every"; return 0; fi
    sel="$sel $hits"
  done <<< "$changed"
  printf '%s\n' $sel | awk 'length' | sort -u
}

if [ "$all" = 1 ]; then suites="$every"
elif [ -n "$picked" ]; then suites="$(printf '%s\n' $picked | sort -u)"
else suites="$(select_changed)"; fi
if [ -z "$suites" ]; then echo "test: no suite touched by the changes (base ${base:-n/a})"; exit 0; fi
if [ "$list" = 1 ]; then printf '%s\n' "$suites"; exit 0; fi

logs="$(mktemp -d)"; trap 'rm -rf "$logs"' EXIT
start=$(date +%s); n=0
for s in $suites; do
  while [ "$(jobs -rp | wc -l | tr -d ' ')" -ge "$jobs" ]; do sleep 0.2; done
  ( t0=$(date +%s); rc=0; bash "tests/$s.test.sh" > "$logs/$s.log" 2>&1 || rc=$?; echo "$rc $(( $(date +%s) - t0 ))" > "$logs/$s.rc" ) &
  n=$((n + 1))
done
wait
fail=0
for s in $suites; do
  read -r rc secs < "$logs/$s.rc"
  summary="$(grep -E '[0-9]+ passed' "$logs/$s.log" | tail -1)"
  if [ "$rc" = 0 ]; then printf 'PASS %-18s %4ss  %s\n' "$s" "$secs" "$summary"
  else fail=1; printf 'FAIL %-18s %4ss  %s\n' "$s" "$secs" "${summary:-exit $rc}"; grep -E 'FAIL' "$logs/$s.log" | head -5 | sed 's/^/     /'; fi
done
echo "test: $n suite(s) in $(( $(date +%s) - start ))s (jobs $jobs)"
exit "$fail"
