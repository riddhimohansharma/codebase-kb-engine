#!/usr/bin/env bash
# cost.sh — add git facts (churn_90d, authors_90d, last_changed, has_tests) to each feature's cost in <kb_dir>/ckb.json.
# Usage: cost.sh <repo_root> <kb_dir>
# A feature's paths are the module_id of the components realizing it, plus components providing its realizing interfaces.
# The window is the 90 days ending at repo.commit_sha's committer date, so the same commit gives the same bytes.
# Read-only git commands; only ckb.json is replaced (temp file, then mv). Exit: 0 · 1 commit not found · 2 usage.
# bash 3.2+, jq 1.6+.
set -euo pipefail
die(){ echo "cost: $*" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || die "jq is required"
[ $# -eq 2 ] || die "usage: cost.sh <repo_root> <kb_dir>"
ROOT="$1"; F="$2/ckb.json"
[ -d "$ROOT" ] || die "no such repo: $ROOT"
{ [ -f "$F" ] && [ ! -L "$F" ]; } || die "no regular ckb.json in $2"
g(){ git -C "$ROOT" --no-optional-locks -c core.quotePath=false "$@"; }
sha="$(jq -r '.repo.commit_sha // empty' "$F")"
[[ "$sha" =~ ^[0-9a-f]{7,64}$ ]] || die "ckb.json has no repo.commit_sha"
end="$(g log -1 --no-show-signature --format=%ct "$sha" -- 2>/dev/null)" || { echo "cost: commit $sha not in $ROOT" >&2; exit 1; }
since=$((end - 90 * 86400))

tmp="$(mktemp "$F.XXXXXX")"; trap 'rm -f "$tmp" "$tmp.facts"' EXIT
cp -p "$F" "$tmp"   # keep the file mode across the replace
: > "$tmp.facts"

# one line per feature: id, then its module paths (tab separated)
plan="$(jq -r '
  (.relations // []) as $r
  | ([.entities.components[]? | {key: .id, value: .module_id}] | from_entries) as $mod
  | .entities.features[]? | .id as $f
  | [$r[] | select(.kind == "realizes" and .to == $f) | .from] as $by
  | [$by[], ($r[] | select(.kind == "provides" and (.to as $t | $by | index($t))) | .from)]
  | [.[] | $mod[.] // empty | select(. != "")] | unique
  | [$f] + . | @tsv' "$F")"

while IFS=$'\t' read -r -a row; do
  [ "${#row[@]}" -gt 0 ] || continue
  id="${row[0]}"; paths=(); specs=()
  if [ "${#row[@]}" -gt 1 ]; then
    for p in "${row[@]:1}"; do paths+=("$p"); specs+=(":(top,literal)$p"); done
    [[ " ${paths[*]} " == *" . "* ]] && { paths=(.); specs=(":(top)"); }
  fi
  if [ "${#paths[@]}" -eq 0 ]; then
    jq -cn --arg id "$id" '{id: $id, facts: {}}' >> "$tmp.facts"; continue
  fi
  log="$(g log --no-show-signature --format='%ct%x09%ae' "$sha" -- "${specs[@]}")"
  last="$(g log -1 --no-show-signature --format=%cs "$sha" -- "${specs[@]}")"
  tree="$(g ls-tree -r --full-tree --name-only "$sha" -- "${paths[@]}")"
  # large histories go through stdin, not argv
  { printf '%s' "$log" | jq -R -s .; printf '%s' "$tree" | jq -R -s .; } \
    | jq -cs --arg id "$id" --arg last "$last" --argjson since "$since" '
      .[0] as $log | .[1] as $tree
      | [$log | split("\n")[] | select(. != "") | split("\t") | select((.[0] | tonumber) >= $since)] as $c
      | {id: $id, facts: ({churn_90d: ($c | length), authors_90d: ([$c[] | .[1] // ""] | unique | length),
          has_tests: any($tree | split("\n")[]; test("(^|/)(test|tests|spec|__tests__)/|_test\\.[^/]*$|\\.test\\.[^/]*$"))}
          + (if $last == "" then {} else {last_changed: $last} end))}' >> "$tmp.facts"
done <<< "$plan"

jq --slurpfile facts "$tmp.facts" '
  ([$facts[] | {key: .id, value: .facts}] | from_entries) as $by
  | if .entities.features then
      .entities.features |= map(
        ((.cost // {}) | del(.churn_90d, .authors_90d, .last_changed, .has_tests)) as $base
        | ($base + ($by[.id] // {})) as $cost
        | if $cost == {} then del(.cost) else .cost = $cost end)
    else . end' "$F" > "$tmp"
mv "$tmp" "$F"
