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
    # a statement must survive the parser: no field separator, comment opener or list/heading marker
    def one: tostring | gsub("[\r\n]+"; " ") | gsub("\\|"; "/") | gsub("<!--"; "") | sub("^[\\s*#-]+"; "");
    (.entities.capabilities // [] | sort_by(.key)) as $cs
    | (.entities.features // [] | sort_by(.key)) as $fs
    | def bullet: "- [\(.key)] \(.statement // .name // .key | one | .[0:300])"
        + (if .status then " | status: \(.status)" else "" end)
        + (if .value then " | value: \(.value | one | .[0:200])" else "" end);
    (.portfolio // {}) as $p
    | ($p.product // (.repo.key // .repo.url // "product" | split("/") | last | ascii_downcase | gsub("[^a-z0-9.-]+"; "-"))) as $key
    | ["product: \($key)", "product_name: \($p.product_name // $key | one)"]
      + (if $p.business_unit then ["business_unit: \($p.business_unit)"] else [] end)
      + [$cs[] as $c
          | "", "## \($c.key): \($c.name // $c.key | one)",
            (if $c.statement then ($c.statement | one | .[0:300]) else empty end),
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
  def limit($n; $what; $len; $max): if $len > $max then err($n; "\($what) longer than \($max) characters") else . end;
  # drop <!-- --> spans, including ones open across lines; split, not index: jq 1.6 index counts bytes
  def decomment($inc):
    split(if $inc then "-->" else "<!--" end) as $p
    | if ($p | length) < 2 then {s: (if $inc then "" else . end), inc: $inc}
      else (if $inc then "-->" else "<!--" end) as $d
        | ($p[1:] | join($d) | decomment($inc | not)) as $r
        | {s: ((if $inc then "" else $p[0] end) + $r.s), inc: $r.inc}
      end;
  reduce (ltrimstr("\uFEFF") | split("\n") | to_entries[]) as $l
    ({portfolio: {}, capabilities: [], features: [], errors: [], cap: null, open: false, seen: false, com: false, comline: 0};
     ($l.key + 1) as $n | .com as $was | ($l.value | decomment($was)) as $d | ($d.s | trim) as $t
     | .com = $d.inc | (if $d.inc and ($was | not) then .comline = $n else . end)
     | if $t == "" then .
       elif ($t | test("^##(\\s|$)")) then
         .seen = true
         | ([$t | capture("^##\\s+(?<key>[^:]+):\\s*(?<name>.*)$")] | first) as $h
         | if $h == null then err($n; "heading is not \"## <key>: <Name>\"") | .cap = null | .open = false
           elif ($h.key | goodkey | not) then err($n; "bad capability key \"\($h.key)\"") | .cap = null | .open = false
           else ($h.key | .[0:80]) as $k
             | limit($n; "capability key"; $h.key | length; 80)
             | if any(.capabilities[]; .key == $k) then err($n; "duplicate capability key \"\($k)\"") | .cap = "capability:\($k)" | .open = false
               else .cap = "capability:\($k)" | .open = true
                 | .capabilities += [{id: "capability:\($k)", key: $k, name: (if $h.name == "" then ($k | title) else $h.name end),
                     source: "intent", confidence: "confirmed", provenance: [{path: $path, line: $n}]}]
               end
           end
       elif ($t | test("^[-*]\\s")) then
         .open = false
         | ([$t | capture("^[-*]\\s+\\[(?<key>[^\\]]*)\\]\\s*(?<rest>.*)$")] | first) as $b
         | if .cap == null then err($n; "bullet before any capability")
           elif $b == null then err($n; "bullet is not \"- [feature-key] statement\"")
           elif ($b.key | goodkey | not) then err($n; "bad feature key \"\($b.key)\"")
           elif any(.features[]; .key == ($b.key | .[0:80])) then err($n; "duplicate feature key \"\($b.key | .[0:80])\"")
           else
             ([$b.rest | splits("\\s*\\|\\s*(?=(status|value):)"; "i")]) as $parts
             | ([$parts[1:][] | capture("^(?<k>status|value):\\s*(?<v>.*)$"; "i") | select(.v != "")
                 | (.k | ascii_downcase) as $k | {key: $k, value: (if $k == "status" then (.v | ascii_downcase) else .v end)}] | from_entries) as $kv
             | ($b.key | .[0:80]) as $key | ($parts[0] // "" | trim) as $st
             | (if $kv.status != null and ($kv.status | IN("keep", "improve", "cut") | not)
                then err($n; "bad status \"\($kv.status)\" (keep|improve|cut)") else . end)
             | limit($n; "feature key"; $b.key | length; 80)
             | limit($n; "statement"; $st | length; 300)
             | limit($n; "value"; $kv.value // "" | length; 200)
             | .cap as $cap
             | .features += [{id: "feature:\($key)", key: $key, name: ($key | title), capability: $cap, statement: ($st | .[0:300])}
                 + (if ($kv.status // "" | IN("keep", "improve", "cut")) then {status: $kv.status} else {} end)
                 + (if $kv.value then {value: ($kv.value | .[0:200])} else {} end)
                 + {source: "intent", confidence: "confirmed", provenance: [{path: $path, line: $n}]}]
           end
       elif (.seen | not) then
         ([$t | capture("^(?<k>product|product_name|business_unit):\\s*(?<v>.+)$")] | first) as $h
         | if $h == null then .
           elif $h.k != "product_name" and ($h.v | goodkey | not) then err($n; "bad \($h.k) key \"\($h.v)\"")
           elif $h.k == "product_name" then .portfolio[$h.k] = $h.v
           else limit($n; "\($h.k) key"; $h.v | length; 80) | .portfolio[$h.k] = ($h.v | .[0:80]) end
       elif .open and ($t | startswith("#") | not) then
         limit($n; "statement"; $t | length; 300) | .capabilities[-1].statement = ($t | .[0:300]) | .open = false
       else . end)
  | (if .com then err(.comline; "unterminated <!-- comment") else . end)
  | del(.cap, .open, .seen, .com, .comline)' "$ROOT/$rel")"

if [ "$LINT" = 1 ]; then
  errors="$(printf '%s' "$parsed" | jq -r '.errors[]')"
  [ -z "$errors" ] || { printf '%s\n' "$errors" >&2; exit 1; }
fi
printf '%s' "$parsed" | jq 'del(.errors)'
