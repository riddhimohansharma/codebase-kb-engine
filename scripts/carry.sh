#!/usr/bin/env bash
# carry.sh — lite carry-forward: write the fragment <kb_dir>/ckb.draft.d/_prior.json from the prior artifact, keeping only
# what no changed file can have invalidated, so scouts re-scan just the changed files.
# Usage: carry.sh <kb_dir> <changed-files-file>     (file = newline-separated repo-relative paths; empty file = nothing changed)
# Source: <kb_dir>/ckb.draft.d/.prior.json (checkpoint.sh's per-run snapshot), else <kb_dir>/ckb.json. No prior -> CARRIED=0, no file.
# Keeps: every entity (capabilities and features included) with at least one provenance entry and none of whose provenance
# paths is changed (no provenance = nothing to re-verify it against, so it is re-scouted); relations whose from and to are both
# kept and whose own provenance (possibly none) is not changed. FINAL ids are kept as local ids; cost, risk and lineage are dropped.
# Prints CARRIED=<n entities> RELATIONS=<n>. Exit: 0 · 1 unreadable prior · 2 usage/REFUSED. bash 3.2+, jq 1.6+. Deterministic.
set -euo pipefail
die(){ code="$1"; shift; echo "carry: $*" >&2; exit "$code"; }
command -v jq >/dev/null 2>&1 || die 2 "jq is required"
[ $# -eq 2 ] || die 2 "usage: carry.sh <kb_dir> <changed-files-file>"
kb="$1"; changed="$2"
[ -d "$kb" ] && [ ! -L "$kb" ] && [ -f "$kb/.ckb-output" ] || die 2 "not a marked KB dir (REFUSED): $kb"
[ -f "$changed" ] || die 2 "changed-files file not found: $changed"
kb="$(cd "$kb" && pwd -P)"; dd="$kb/ckb.draft.d"; out="$dd/_prior.json"
[ ! -L "$dd" ] && [ ! -L "$out" ] && [ ! -L "$dd/.prior.json" ] && [ ! -L "$kb/ckb.json" ] || die 2 "symlink in carry paths (REFUSED)"
src=""
if [ -f "$dd/.prior.json" ]; then src="$dd/.prior.json"; elif [ -f "$kb/ckb.json" ]; then src="$kb/ckb.json"; fi
if [ -z "$src" ]; then rm -f "$out"; echo "CARRIED=0 RELATIONS=0 SOURCE=none"; exit 0; fi
jq -e 'type == "object" and ((.entities // {}) | type == "object")' "$src" >/dev/null 2>&1 || die 1 "prior artifact is not a valid CKB object: $src"
mkdir -p "$dd"
tmp="$(mktemp "$dd/.carry.XXXXXX")"; trap 'rm -f "$tmp"' EXIT
# changed paths: strip CR and leading ./, drop blanks
jq -R 'sub("\r$"; "") | sub("^(\\./)+"; "") | select(length > 0)' "$changed" | jq -s 'map({key: ., value: true}) | from_entries' > "$tmp.ch"
trap 'rm -f "$tmp" "$tmp.ch"' EXIT
jq -S --slurpfile ch "$tmp.ch" '
  $ch[0] as $c
  | def untouched: all((.provenance // [])[]; ((.path // "") | sub("^(\\./)+"; "")) as $p | $c[$p] | not);
  def cited: ((.provenance // []) | type == "array" and length > 0);
  ((.entities // {}) | map_values([.[]? | select(type == "object" and (.id | type) == "string") | select(cited and untouched) | del(.cost, .risk)])
    | with_entries(select(.value | length > 0))) as $ents
  | ([$ents[][] | .id] | map({key: ., value: true}) | from_entries) as $kept
  | {entities: $ents,
     relations: [(.relations // [])[] | select(type == "object") | select($kept[.from // ""] and $kept[.to // ""]) | select(untouched)]}' "$src" > "$tmp"
chmod 644 "$tmp"; mv -f "$tmp" "$out"
printf 'CARRIED=%s RELATIONS=%s SOURCE=%s\n' "$(jq '[.entities[][]] | length' "$out")" "$(jq '.relations | length' "$out")" "$(basename "$src")"
