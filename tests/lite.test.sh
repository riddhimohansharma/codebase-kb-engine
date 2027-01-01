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
# F22: comments, BOM, field-name case, "#" lines, length limits
parse(){ printf '%b' "$1" > "$T/bad/INTENT.md"; "$I" "$T/bad" | jq -e "$2" >/dev/null; }
ok "intent: multi-line comment is ignored"   'parse "## a: A\n<!--\n- [ghost] x\n## b: B\n-->\nReal.\n- [f] y <!-- c\n- [g] z\n--> \n" "[.features[].key] == [\"f\"] and (.capabilities | length) == 1 and .capabilities[0].statement == \"Real.\" and .features[0].statement == \"y\" and .features[0].provenance[0].line == 7"'
ok "lint: unterminated comment"              'lint_fails "## a: A\n<!-- open\n- [f] x\n" "unterminated"'
ok "intent: UTF-8 BOM is stripped"           'parse "\0357\0273\0277## a: A\n- [f] x\n" ".features[0].key == \"f\""'
ok "intent: status and value names any case" 'parse "## a: A\n- [f] x | Status: Keep | VALUE: Big Bet\n" ".features[0] | .status == \"keep\" and .value == \"Big Bet\" and .statement == \"x\""'
ok "intent: # line is never a statement"     'parse "## a: A\n### notes\n#tag\nReal.\n" ".capabilities[0].statement == \"Real.\""'
long(){ printf "%${1}s" "" | tr " " a; }
ok "lint: key over 80"                       'lint_fails "## a: A\n- [$(long 81)] x\n" "longer than 80"'
ok "lint: statement over 300"                'lint_fails "## a: A\n- [f] $(long 301)\n" "longer than 300" && lint_fails "## a: A\n$(long 301)\n" "longer than 300"'
ok "lint: value over 200"                    'lint_fails "## a: A\n- [f] x | value: $(long 201)\n" "longer than 200"'
ok "intent: over-long fields are clipped"    'parse "## $(long 90): A\n$(long 400)\n- [$(long 90)] $(long 400) | value: $(long 300)\n" "(.capabilities[0] | (.key|length) == 80 and (.statement|length) == 300) and (.features[0] | (.key|length) == 80 and (.statement|length) == 300 and (.value|length) == 200)"'
# F24: statements that would break the format
jq '.entities.features[0].statement = "- * # pay | status: cut <!-- now"' "$FX/ckb.json" > "$T/bad/ckb.json"
"$I" --propose "$T/bad/ckb.json" > "$T/bad/INTENT.md"
ok "propose: pipes and leading markers escaped" '"$I" "$T/bad" --lint | jq -e ".features[] | select(.key == \"place-order\") | .statement == \"pay / status: cut  now\" and .status == \"keep\"" >/dev/null'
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
# F8: published / exposed interfaces reach their components
ok "cost: publishes maps to the component"  'k order-tracking ".cost.churn_90d == 2"'
jq --arg w "interface:websocket:provides:orders-service:/orders/stream" '.relations |= (map(select(.to != $w or .kind != "publishes")) + [{from:"service:orders-service", to:$w, kind:"exposes"}])' "$T/first.json" > "$T/kb/ckb.json"
"$C" "$R" "$T/kb"
ok "cost: exposes maps through deploys_as"  'k order-tracking ".cost.churn_90d == 2 and .cost.has_tests == true"'
# F21: shallow clone
git clone -q --depth 1 "file://$R" "$T/shallow"; mkdir -p "$T/kbs"; cp "$T/first.json" "$T/kbs/ckb.json"
"$C" "$T/shallow" "$T/kbs" 2> "$T/shallow.err"
ok "cost: shallow clone omits history facts" 'jq -e ".entities.features[] | select(.key == \"place-order\") | .cost | .has_tests == true and (has(\"churn_90d\") or has(\"authors_90d\") or has(\"last_changed\") | not)" "$T/kbs/ckb.json" >/dev/null'
ok "cost: shallow clone warns"               'grep -q "^WARN shallow clone:" "$T/shallow.err"'
# F25: test file conventions
H="$T/ht"; mkdir -p "$H" "$T/kbh"; git -C "$H" init -q -b main
yes="a.spec.ts a.test.js a_test.go test_a.py OrderTest.java OrderTests.cs src/test/java/A.java __tests__/x.ts spec/a.rb Tests/A.cs"
no="a.ts contest.py latest.java src/attest/a.go testing.md"
n=0; for f in $yes $no; do n=$((n + 1)); mkdir -p "$(dirname "$H/m$n/$f")"; echo x > "$H/m$n/$f"; done
git -C "$H" add -A; git -C "$H" -c user.email=t@t -c user.name=t commit -qm c
jq -n --argjson n "$n" --arg s "$(git -C "$H" rev-parse HEAD)" '{repo:{commit_sha:$s}, entities:{components:[range(1;$n+1) | {id:"c\(.)", module_id:"m\(.)"}], features:[range(1;$n+1) | {id:"f\(.)"}]}, relations:[range(1;$n+1) | {kind:"realizes", from:"c\(.)", to:"f\(.)"}]}' > "$T/kbh/ckb.json"
"$C" "$H" "$T/kbh"
ok "cost: has_tests catches common conventions" '[ "$(jq "[.entities.features[].cost.has_tests] | .[0:10] | all" "$T/kbh/ckb.json")" = true ]'
ok "cost: has_tests ignores look-alikes"        '[ "$(jq "[.entities.features[].cost.has_tests] | .[10:] | length == 5 and (any | not)" "$T/kbh/ckb.json")" = true ]'
dirre(){ grep -o 'test("^(tests[^"]*")' "$1" | head -1; }
ok "cost: test directory rule matches inventory.sh" '[ -n "$(dirre "$C")" ] && [ "$(dirre "$C")" = "$(dirre "$ROOT/scripts/inventory.sh")" ]'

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
ok "product: oversized first block keeps heading and rows" 'md "## Checkout" && md "| Place order"'
# F28: whole capability blocks; omitted count has no blank lines
jq '.entities.features = ([range(3) as $i | .entities.features[0] | .key = "a\($i)" | .id = "feature:a\($i)"] + [range(60) as $i | .entities.features[2] | .key = "b\($i)" | .id = "feature:b\($i)"])' "$FX/ckb.json" > "$T/p/ckb.json"; "$P" "$T/p" >/dev/null
ok "product: a capability that does not fit is left out whole" 'md "## Checkout" && ! md "## Fulfilment" && ! md "feature:b0\`"'
omit="$(sed -n "s/^_\([0-9]*\) lines omitted.*/\1/p" "$T/p/PRODUCT.md")"
jq 'del(.entities.features[] | select(.capability == "capability:fulfilment"))' "$T/p/ckb.json" > "$T/p/x"; mv "$T/p/x" "$T/p/ckb.json"
# heading + two table lines + 50 rows (the view caps features at 50); the two blank lines are not counted
ok "product: omitted count excludes blank lines" '[ "$omit" = 53 ]'
# F7: no portfolio
jq "del(.portfolio)" "$FX/ckb.json" > "$T/p/ckb.json"; "$P" "$T/p" >/dev/null
ok "product: undeclared product says how to declare it" 'md "product not declared: add INTENT.md (see .ckb/intent.proposed.md) · commit \`89abcdef0123\`" && ! md "BU \`"'

# F26: product/feature views need v0.4
K="$ROOT/scripts/kbq.sh"; mkdir -p "$T/k3"; jq '.ckb_version = "0.3"' "$FX/ckb.json" > "$T/k3/ckb.json"
ok "kbq: product view refuses v0.3"  '! "$K" view "$T/k3" product >/dev/null 2>"$T/k.err" && grep -q "view product needs a v0.4 ckb.json (re-run /kb)" "$T/k.err"'
ok "kbq: feature view refuses v0.3"  '! "$K" view "$T/k3" feature refunds >/dev/null 2>&1'

echo "lite: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
