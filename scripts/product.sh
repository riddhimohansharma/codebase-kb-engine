#!/usr/bin/env bash
# product.sh — render <kb_dir>/PRODUCT.md, a one-page product view (at most 600 words), from <kb_dir>/ckb.json.
# Usage: product.sh <kb_dir>
# Uses the spec's normative ckb_view_product / ckb_view_feature. No model, no dates: same ckb.json, same bytes.
# Exit: 0 · 2 usage. bash 3.2+, jq 1.6+.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd -P)"
die(){ echo "product: $*" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || die "jq is required"
[ $# -eq 1 ] || die "usage: product.sh <kb_dir>"
F="$1/ckb.json"; OUT="$1/PRODUCT.md"
[ -f "$F" ] || die "no ckb.json in $1"
[ ! -L "$OUT" ] || die "refusing to write through a symlink: $OUT"
SPEC="${CLAUDE_PLUGIN_ROOT:-$HERE/..}/spec/v0.4"
[ -f "$SPEC/views.jq" ] || SPEC="${CKB_SPEC_DIR:-$SPEC}"
[ -f "$SPEC/views.jq" ] || die "spec views not found: $SPEC/views.jq"

tmp="$(mktemp "$OUT.XXXXXX")"; trap 'rm -f "$tmp"' EXIT
jq -r -L "$SPEC" 'include "views";
  def words: [splits("\\s+") | select(length > 0)] | length;
  def one: tostring | gsub("[\r\n]+"; " ") | gsub("\\|"; "/");
  def clip($n): one | [splits("\\s+") | select(length > 0)] | if length > $n then (.[0:$n] | join(" ")) + " …" else join(" ") end;
  # keep whole blocks, in order, while they fit in the word budget; a first block too big on its own keeps its
  # $lead lines plus as many further lines as fit. cut counts omitted non-blank lines.
  def total: [.[] | words] | add // 0;
  def fit($budget; $lead): reduce .[] as $b ({out: [], used: 0, cut: 0, full: false};
      ($b | total) as $w
      | if (.full | not) and .used + $w <= $budget then .out += $b | .used += $w
        else (if (.full | not) and .out == []
              then last(0, (range($lead + 1; ($b | length) + 1) | select(($b[0:.] | total) <= $budget))) else 0 end) as $k
          | .full = true | .out += $b[0:$k] | .used += ($b[0:$k] | total)
          | .cut += ([$b[$k:][] | select(words > 0)] | length)
        end);
  def top($n): if length > $n then .[0:$n] + ["- … \(length - $n) more"] else . end;
  . as $a
  | ckb_view_product as $v
  | [$v.capabilities[]? | select(.id)] as $caps
  | ($v.product) as $p
  | ["# \($p.product_name // $p.product // $p.repo // "Product" | clip(12))", "",
     (if $p.product then "Product `\($p.product)` · BU `\($p.business_unit // "-")`"
      else "product not declared: add INTENT.md (see .ckb/intent.proposed.md)" end)
     + " · commit `\($p.commit_sha // "-")`"] as $head
  | ([$v.gaps[]? | if type == "string" then "- \(clip(16))" else "- … \(.truncated) more" end] | top(10)) as $gaps
  | (if $v.changed then
       [("added", "removed", "changed") as $k | $v.changed[$k][]? | select(type == "string") | "- \($k): `ckb:\(.)`"] | top(10)
     else [] end) as $changed
  | (["", "## Gaps"] + (if ($gaps | length) > 0 then $gaps else ["- none"] end)
     + (if $v.changed then ["", "## Changed since \($v.changed.prior_commit)"]
          + (if ($changed | length) > 0 then $changed else ["- nothing"] end) else [] end)) as $tail
  | (600 - ([($head + $tail)[] | words] | add) - 12) as $budget
  | ([$caps[]
       | ["", "## \(.name | clip(8))", "",
         "| feature | status | value | workflows | rules | components | churn 90d | tests | Δ |",
         "|---|---|---|---|---|---|---|---|---|",
         (.features[]? | select(.id)
          | "| \(.name | clip(8)) `ckb:\(.id)` | \(.status // "-") | \(.value // "-" | clip(8)) | \(.workflows // [] | length) | \(.rules // [] | length) | \(.components // [] | length) | \(.cost.churn_90d // "-") | \(if .cost.has_tests == null then "-" elif .cost.has_tests then "yes" else "no" end) | \(.delta // "-") |")]]
     | fit($budget; 5)) as $tables
  | ([$caps[] | .features[]? | select(.id) | .key as $key
       | ($a | ckb_view_feature($key)) as $f
       | select(($f.rules // []) | length > 0)
       | ["- **\($f.name | clip(8))** `ckb:\($f.id)`",
          ($f.rules[] | "  - \(.statement // .name | clip(20)) (\(.at[0] // "no citation"))")]]
     | if length > 0 then .[0] |= ["", "## Rules"] + . else . end
     | fit($budget - $tables.used; 3)) as $rules
  | ($tables.cut + $rules.cut) as $cut
  | ($head + $tables.out + $rules.out
     + (if $cut > 0 then ["", "_\($cut) lines omitted; see ckb.json._"] else [] end)
     + $tail)[]' "$F" > "$tmp"
chmod 644 "$tmp"
mv "$tmp" "$OUT"
echo "PRODUCT=$OUT"
