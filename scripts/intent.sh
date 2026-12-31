#!/usr/bin/env bash
# intent.sh — parse INTENT.md (declared product intent) into CKB v0.4 capabilities and features.
# Usage: intent.sh <repo_root> [--lint]     JSON {portfolio, capabilities, features} on stdout; {} when there is no file
#        intent.sh --propose <ckb.json>     proposed INTENT.md from the artifact's capabilities and features
#        intent.sh --propose <kb_dir>       the same from <kb_dir>/ckb.json, written to <kb_dir>/intent.proposed.md
# Reads INTENT.md, else docs/INTENT.md. Writes nothing else. Exit: 0 · 1 lint failure · 2 usage.
# bash 3.2+, jq 1.6+.
set -euo pipefail
die(){ echo "intent: $*" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || die "jq is required"

if [ "${1:-}" = --propose ]; then
  [ $# -eq 2 ] || die "usage: intent.sh --propose <ckb.json|kb_dir>"
  if [ -d "$2" ]; then
    out="$2/intent.proposed.md"
    [ -f "$2/ckb.json" ] || die "no ckb.json in $2"
    [ ! -L "$out" ] || die "refusing to write through a symlink: $out"
    tmp="$(mktemp "$out.XXXXXX")"; trap 'rm -f "$tmp"' EXIT
    "$0" --propose "$2/ckb.json" > "$tmp"
    chmod 644 "$tmp"; mv "$tmp" "$out"
    echo "INTENT_PROPOSED=$out"
    exit 0
  fi
  [ -f "$2" ] || die "no such file: $2"
  jq -r '
    def one: tostring | gsub("[\r\n]+"; " ") | sub("^[\\s#-]+"; "");
    (.entities.capabilities // [] | sort_by(.key)) as $cs
    | (.entities.features // [] | sort_by(.key)) as $fs
    | def bullet: "- [\(.key)] \(.statement // .name // .key | one)"
        + (if .status then " | status: \(.status)" else "" end)
        + (if .value then " | value: \(.value | one)" else "" end);
    (.portfolio // {}) as $p
    | ($p.product // (.repo.key // .repo.url // "product" | split("/") | last | ascii_downcase | gsub("[^a-z0-9.-]+"; "-"))) as $key
    | ["product: \($key)", "product_name: \($p.product_name // $key | one)"]
      + (if $p.business_unit then ["business_unit: \($p.business_unit)"] else [] end)
      + [$cs[] as $c
          | "", "## \($c.key): \($c.name // $c.key | one)",
            (if $c.statement then ($c.statement | one) else empty end),
            ($fs[] | select(.capability == $c.id) | bullet)]
      + ([$fs[] | select(.capability as $x | all($cs[]; .id != $x)) | bullet]
          | if length > 0 then ["", "## unassigned: Unassigned"] + . else [] end)
    | .[]' "$2"
  exit 0
fi

ROOT=""; LINT=0
for a in "$@"; do
  case "$a" in --lint) LINT=1 ;; -*) die "unknown option: $a" ;; *) ROOT="$a" ;; esac
done
[ -n "$ROOT" ] && [ -d "$ROOT" ] || die "usage: intent.sh <repo_root> [--lint]"
rel=""
for c in INTENT.md docs/INTENT.md; do
  if [ -f "$ROOT/$c" ]; then rel="$c"; break; fi
done
[ -n "$rel" ] || { echo '{}'; exit 0; }
# A symlink could point the parser at a file outside the repo.
{ [ ! -L "$ROOT/$rel" ] && [ ! -L "$ROOT/docs" ]; } || die "$rel: symlinks are not read"

parsed="$(jq -R -s --arg path "$rel" '
  def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
  def goodkey: test("^[a-z0-9][a-z0-9.-]*$");
  def title: split("-") | map(select(length > 0) | (.[0:1] | ascii_upcase) + .[1:]) | join(" ");
  def err($n; $m): .errors += ["\($path):\($n): \($m)"];
  reduce (split("\n") | to_entries[]) as $l
    ({portfolio: {}, capabilities: [], features: [], errors: [], cap: null, open: false, seen: false};
     ($l.key + 1) as $n | ($l.value | trim) as $t
     | if $t == "" or ($t | startswith("<!--")) then .
       elif ($t | test("^##(\\s|$)")) then
         .seen = true
         | ([$t | capture("^##\\s+(?<key>[^:]+):\\s*(?<name>.*)$")] | first) as $h
         | if $h == null then err($n; "heading is not \"## <key>: <Name>\"") | .cap = null | .open = false
           elif ($h.key | goodkey | not) then err($n; "bad capability key \"\($h.key)\"") | .cap = null | .open = false
           elif any(.capabilities[]; .key == $h.key) then err($n; "duplicate capability key \"\($h.key)\"") | .cap = "capability:\($h.key)" | .open = false
           else .cap = "capability:\($h.key)" | .open = true
             | .capabilities += [{id: "capability:\($h.key)", key: $h.key, name: (if $h.name == "" then ($h.key | title) else $h.name end),
                 source: "intent", confidence: "confirmed", provenance: [{path: $path, line: $n}]}]
           end
       elif ($t | test("^[-*]\\s")) then
         .open = false
         | ([$t | capture("^[-*]\\s+\\[(?<key>[^\\]]*)\\]\\s*(?<rest>.*)$")] | first) as $b
         | if .cap == null then err($n; "bullet before any capability")
           elif $b == null then err($n; "bullet is not \"- [feature-key] statement\"")
           elif ($b.key | goodkey | not) then err($n; "bad feature key \"\($b.key)\"")
           elif any(.features[]; .key == $b.key) then err($n; "duplicate feature key \"\($b.key)\"")
           else
             ([$b.rest | splits("\\s*\\|\\s*(?=(status|value):)")]) as $parts
             | ([$parts[1:][] | capture("^(?<k>status|value):\\s*(?<v>.*)$") | select(.v != "") | {key: .k, value: .v}] | from_entries) as $kv
             | (if $kv.status != null and ($kv.status | IN("keep", "improve", "cut") | not)
                then err($n; "bad status \"\($kv.status)\" (keep|improve|cut)") else . end)
             | .cap as $cap
             | .features += [{id: "feature:\($b.key)", key: $b.key, name: ($b.key | title), capability: $cap, statement: ($parts[0] // "" | trim)}
                 + (if ($kv.status // "" | IN("keep", "improve", "cut")) then {status: $kv.status} else {} end)
                 + (if $kv.value then {value: $kv.value} else {} end)
                 + {source: "intent", confidence: "confirmed", provenance: [{path: $path, line: $n}]}]
           end
       elif (.seen | not) then
         ([$t | capture("^(?<k>product|product_name|business_unit):\\s*(?<v>.+)$")] | first) as $h
         | if $h == null then .
           elif $h.k != "product_name" and ($h.v | goodkey | not) then err($n; "bad \($h.k) key \"\($h.v)\"")
           else .portfolio[$h.k] = $h.v end
       elif .open then .capabilities[-1].statement = $t | .open = false
       else . end)
  | del(.cap, .open, .seen)' "$ROOT/$rel")"

if [ "$LINT" = 1 ]; then
  errors="$(printf '%s' "$parsed" | jq -r '.errors[]')"
  [ -z "$errors" ] || { printf '%s\n' "$errors" >&2; exit 1; }
fi
printf '%s' "$parsed" | jq 'del(.errors)'
