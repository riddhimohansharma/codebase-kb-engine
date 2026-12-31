#!/usr/bin/env bash
# lite.test.sh — scripts/intent.sh, scripts/cost.sh, scripts/product.sh over a temp git repo and a v0.4 ckb.json.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/xdg" HOME="$T"
# the spec repo is a test-only fallback until spec/v0.4 is vendored
MAIN="$(dirname "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || echo "$ROOT/.git")")"
export CKB_SPEC_DIR="${CKB_SPEC_DIR:-$MAIN/../codebase-kb-spec/schema/v0.4}"
unset CLAUDE_PLUGIN_ROOT
pass=0; fail=0
ok(){ if eval "$2"; then pass=$((pass + 1)); echo "PASS $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi; }
I="$ROOT/scripts/intent.sh"; C="$ROOT/scripts/cost.sh"; P="$ROOT/scripts/product.sh"; FX="$ROOT/tests/fixtures/lite"

# ================= intent =================
mkdir -p "$T/r" "$T/none" "$T/d/docs" "$T/bad" "$T/rt"
cp "$FX/INTENT.md" "$T/r/INTENT.md"; cp "$FX/INTENT.md" "$T/d/docs/INTENT.md"
J="$("$I" "$T/r")"
j(){ printf '%s' "$J" | jq -e "$1" >/dev/null; }
ok "intent: no file prints {}"             '[ "$("$I" "$T/none")" = "{}" ]'
ok "intent: portfolio"                     'j ".portfolio == {product:\"orders\",product_name:\"Orders\",business_unit:\"commerce\"}"'
ok "intent: capabilities with statement"   'j "[.capabilities[].id] == [\"capability:checkout\",\"capability:fulfilment\"] and .capabilities[0].statement == \"Turn a cart into a paid order.\""'
ok "intent: feature fields and provenance" 'j ".features[0] | .name == \"Place Order\" and .status == \"keep\" and .value == \"Primary revenue path\" and .capability == \"capability:checkout\" and .provenance == [{path:\"INTENT.md\",line:8}]"'
ok "intent: absent status and value omitted" 'j ".features[2] | has(\"status\") or has(\"value\") | not"'
ok "intent: docs/INTENT.md fallback"       '"$I" "$T/d" | jq -e ".features[0].provenance[0].path == \"docs/INTENT.md\"" >/dev/null'
ok "intent: lint passes a good file"       '"$I" "$T/r" --lint >/dev/null'
lint_fails(){ printf '%b' "$1" > "$T/bad/INTENT.md"; local e; if e="$("$I" "$T/bad" --lint 2>&1 >/dev/null)"; then return 1; fi; printf '%s' "$e" | grep -qF -- "$2"; }
ok "lint: bad key"                         'lint_fails "## a: A\n- [Bad_Key] x\n" "bad feature key"'
ok "lint: bad status"                      'lint_fails "## a: A\n- [f] x | status: maybe\n" "bad status"'
ok "lint: duplicate key"                   'lint_fails "## a: A\n- [f] x\n- [f] y\n" "duplicate feature key"'
ok "lint: bullet before capability"        'lint_fails "- [f] x\n" "bullet before any capability"'
"$I" --propose "$FX/ckb.json" > "$T/rt/INTENT.md"
ok "propose: output lints"                 '"$I" "$T/rt" --lint >/dev/null'
ok "propose: round-trips the artifact"     '[ "$("$I" "$T/rt" | jq -cS "[.portfolio, [.features[] | [.key,.capability,.statement,.status,.value]]]")" = "$(jq -cS "[.portfolio, [.entities.features | sort_by(.capability,.key)[] | [.key,.capability,.statement,.status,.value]]]" "$FX/ckb.json")" ]'
cp "$FX/ckb.json" "$T/rt/ckb.json"; "$I" --propose "$T/rt" >/dev/null
ok "propose: kb dir writes intent.proposed.md" 'cmp -s "$T/rt/intent.proposed.md" "$T/rt/INTENT.md"'

# ================= cost =================
R="$T/repo"; mkdir -p "$R/src/orders/__tests__" "$T/kb"; git -C "$R" init -q -b main
ci(){ git -C "$R" add -A && GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" git -C "$R" -c user.email="$2" -c user.name=t commit -qm c; }
echo 1 > "$R/src/orders/index.ts"; ci 2026-01-10T12:00:00Z old@t
echo 2 > "$R/src/orders/index.ts"; ci 2026-09-01T12:00:00Z a@t
echo t > "$R/src/orders/__tests__/x.ts"; ci 2026-09-20T12:00:00Z b@t
echo r > "$R/README.md"; ci 2026-09-28T12:00:00Z c@t
jq --arg s "$(git -C "$R" rev-parse HEAD)" '.repo.commit_sha = $s' "$FX/ckb.json" > "$T/kb/ckb.json"
"$C" "$R" "$T/kb"; cp "$T/kb/ckb.json" "$T/first.json"; "$C" "$R" "$T/kb"
k(){ jq -e ".entities.features[] | select(.key == \"$1\") | $2" "$T/kb/ckb.json" >/dev/null; }
ok "cost: 90 day churn and authors"        'k place-order ".cost.churn_90d == 2 and .cost.authors_90d == 2"'
ok "cost: last_changed and tests"          'k place-order ".cost.last_changed == \"2026-09-20\" and .cost.has_tests == true"'
ok "cost: other cost fields kept"          'k place-order ".cost.components == 1"'
ok "cost: no paths omits git facts"        'k refunds ".cost | has(\"churn_90d\") or has(\"has_tests\") or has(\"last_changed\") | not"'
ok "cost: deterministic"                   'cmp -s "$T/first.json" "$T/kb/ckb.json"'
ok "cost: no temp files left"              '[ "$(ls -A "$T/kb")" = ckb.json ]'
ok "cost: repo untouched"                  '[ -z "$(git -C "$R" status --porcelain)" ]'

# ================= product =================
mkdir -p "$T/p"; cp "$FX/ckb.json" "$T/p/ckb.json"; "$P" "$T/p" >/dev/null; cp "$T/p/PRODUCT.md" "$T/first.md"; "$P" "$T/p" >/dev/null
md(){ grep -qF -- "$1" "$T/p/PRODUCT.md"; }
ok "product: title and BU"                 'md "# Orders" && md "BU \`commerce\`"'
ok "product: capability table row"         'md "| Place order \`ckb:feature:place-order\` | keep | Primary revenue path | 1 | 1 | 1 | 14 | yes | - |"'
ok "product: added feature and no tests"   'md "| 5 | no | added |"'
ok "product: rule with citation"           'md "Orders above 10000 USD are held for manual review. (src/orders/rules.ts:40)"'
ok "product: gaps"                         'md "## Gaps" && md "feature order-tracking has no tests"'
ok "product: changes since prior"          'md "## Changed since 76543210fedc" && md "removed: \`ckb:feature:gift-wrap\`"'
ok "product: deterministic"                'cmp -s "$T/first.md" "$T/p/PRODUCT.md"'
jq '.entities.features = [range(80) as $i | .entities.features[0] | .key = "f\($i)" | .id = "feature:f\($i)"]' "$FX/ckb.json" > "$T/p/ckb.json"; "$P" "$T/p" >/dev/null
ok "product: at most 600 words"            '[ "$(wc -w < "$T/p/PRODUCT.md")" -le 600 ] && md "lines omitted"'

echo "lite: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
