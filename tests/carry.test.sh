#!/usr/bin/env bash
# carry.test.sh — scripts/carry.sh: lite carry-forward of the prior artifact into ckb.draft.d/_prior.json.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok(){ if eval "$2"; then pass=$((pass + 1)); echo "PASS $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi; }
C="$ROOT/scripts/carry.sh"; FX="$ROOT/tests/fixtures/lite/ckb.json"
KB="$T/kb"; mkdir -p "$KB"; : > "$KB/.ckb-output"; cp "$FX" "$KB/ckb.json"; O="$KB/ckb.draft.d/_prior.json"
ids(){ jq -r '[.entities[][] | .id] | sort | .[]' "$O"; }
has(){ ids | grep -qxF "$1"; }
rel(){ jq -e --arg f "$1" --arg t "$2" '[.relations[] | select(.from == $f and .to == $t)] | length > 0' "$O" >/dev/null; }

printf './src/orders/stream.ts\r\n\n' > "$T/changed"   # ./ prefix, CRLF and blank lines are tolerated
"$C" "$KB" "$T/changed" > "$T/out" 2>&1; rc=$?
ok "exit 0 and CARRIED=<n> equals the entities written"        '[ $rc -eq 0 ] && grep -q "^CARRIED=$(ids | wc -l | tr -d " ") RELATIONS=[0-9]* SOURCE=ckb.json$" "$T/out"'
ok "entities cited only in unchanged files are kept"          'has component:src/orders && has workflow:place-order && has capability:fulfilment && has feature:place-order'
ok "entities cited in a changed file are dropped"             '! has feature:order-tracking && ! has "interface:websocket:provides:orders-service:/orders/stream"'
ok "relations to a dropped entity are dropped (no dangling)"  '! rel "interface:websocket:provides:orders-service:/orders/stream" feature:order-tracking && ! rel feature:order-tracking capability:fulfilment'
ok "no relation endpoint is missing from the carried entities" 'jq -e "([.entities[][] | .id]) as \$k | all(.relations[]; (.from as \$f | \$k | index(\$f)) and (.to as \$t | \$k | index(\$t)))" "$O" >/dev/null'
ok "relations between kept entities are kept"                 'rel component:src component:src/orders'
ok "final ids are kept as the local ids"                      'jq -e "[.entities[][] | .id] | all(test(\"^[a-z_]+:\"))" "$O" >/dev/null && [ "$(jq -r ".entities.features[] | select(.id == \"feature:place-order\") | .key" "$O")" = place-order ]'
ok "cost, risk and lineage are dropped; only entities + relations" 'jq -e "(keys == [\"entities\",\"relations\"]) and ([.entities[][] | select(has(\"cost\") or has(\"risk\"))] == [])" "$O" >/dev/null'
ok "an entity without provenance is dropped (nothing to re-verify it against)" '! has business_rule:refund-window'
ok "an entity cited only in an unchanged file is kept"       'has component:src/orders && jq -e ".entities.components[] | select(.id == \"component:src/orders\") | .provenance | length > 0" "$O" >/dev/null'
ok "a relation to a dropped provenance-less entity is dropped" '! rel business_rule:refund-window feature:refunds'
cp "$O" "$T/first.json"; "$C" "$KB" "$T/changed" >/dev/null
ok "deterministic: same input, same bytes"                    'cmp -s "$O" "$T/first.json"'

printf 'packages/orders-client/tsconfig.json\n' > "$T/ch2"; "$C" "$KB" "$T/ch2" >/dev/null
ok "a relation cited in a changed file is dropped even when both ends are kept" 'has component:packages/orders-client && has component:src/lib && ! rel component:packages/orders-client component:src/lib'
: > "$T/none"; "$C" "$KB" "$T/none" >/dev/null
ok "nothing changed -> every cited entity carried"            '[ "$(ids | wc -l | tr -d " ")" = "$(jq "[.entities[][] | select((.provenance // []) | length > 0)] | length" "$FX")" ]'
# a relation without provenance survives when both ends are kept
jq '.relations = [{from: "component:src", kind: "contains", to: "component:src/orders"}] | .entities = {components: [.entities.components[] | select(.id == "component:src" or .id == "component:src/orders")]}' "$FX" > "$KB/ckb.draft.d/.prior.json"
"$C" "$KB" "$T/none" >/dev/null
ok "a provenance-less relation between kept entities is kept" 'rel component:src component:src/orders'
rm -f "$KB/ckb.draft.d/.prior.json"
printf 'INTENT.md\n' > "$T/ch3"; "$C" "$KB" "$T/ch3" >/dev/null
ok "capabilities and features follow their provenance too"    '! has capability:checkout && ! has feature:place-order && has capability:fulfilment'

# source: the per-run snapshot wins over ckb.json (ckb.json may already be this run's own finalize attempt)
jq '.entities = {components: [.entities.components[0]]} | .relations = []' "$FX" > "$KB/ckb.draft.d/.prior.json"
"$C" "$KB" "$T/none" > "$T/out" 2>&1
ok "prefers ckb.draft.d/.prior.json over ckb.json"            'grep -q "^CARRIED=1 RELATIONS=0 SOURCE=.prior.json$" "$T/out" && [ "$(ids)" = "$(jq -r ".entities.components[0].id" "$FX")" ]'
rm -f "$KB/ckb.draft.d/.prior.json"

KB2="$T/kb2"; mkdir -p "$KB2"; : > "$KB2/.ckb-output"
"$C" "$KB2" "$T/none" > "$T/out" 2>&1; rc=$?
ok "no prior artifact -> CARRIED=0, exit 0, no fragment"      '[ $rc -eq 0 ] && grep -q "^CARRIED=0 " "$T/out" && [ ! -e "$KB2/ckb.draft.d/_prior.json" ]'
echo 'not json' > "$KB2/ckb.json"; "$C" "$KB2" "$T/none" >/dev/null 2>&1; rc=$?
ok "an unreadable prior is an error (exit 1), no fragment"     '[ $rc -eq 1 ] && [ ! -e "$KB2/ckb.draft.d/_prior.json" ]'

# safety: pre-approved script, so it refuses anything but a marked, non-symlinked KB dir
mkdir -p "$T/un"; cp "$FX" "$T/un/ckb.json"
ok "refuses an unmarked dir (exit 2, nothing written)"        '"$C" "$T/un" "$T/none" >/dev/null 2>&1; [ $? -eq 2 ] && [ ! -e "$T/un/ckb.draft.d" ]'
ln -s "$KB" "$T/link"
ok "refuses a symlinked KB dir"                               '"$C" "$T/link" "$T/none" >/dev/null 2>&1; [ $? -eq 2 ]'
rm -f "$O"; ln -s "$T/elsewhere.json" "$O"
ok "refuses a symlinked _prior.json (no write-through)"       '"$C" "$KB" "$T/none" >/dev/null 2>&1; [ $? -eq 2 ] && [ ! -e "$T/elsewhere.json" ]'
rm -f "$O"
ok "usage errors exit 2"                                      '"$C" >/dev/null 2>&1; [ $? -eq 2 ] && "$C" "$KB" >/dev/null 2>&1; [ $? -eq 2 ] && "$C" "$KB" "$T/missing" >/dev/null 2>&1; [ $? -eq 2 ]'

# kbq claims audits only new fragments: carried _prior.json claims were audited on an earlier run
K="$ROOT/scripts/kbq.sh"; KQ="$T/kq"; mkdir -p "$KQ/ckb.draft.d"
br(){ jq -n --arg id "$1" --arg p "$2" '{id: $id, statement: $id, confidence: "confirmed", provenance: [{path: $p, line: 1}]}'; }
jq -n --argjson a "$(br business_rule:old-a a/x.ts)" --argjson b "$(br business_rule:old-b a/y.ts)" '{entities: {business_rules: [$a, $b]}}' > "$KQ/ckb.draft.d/_prior.json"
jq -n --argjson a "$(br rule:new-1 src/p.ts)" --argjson b "$(br rule:new-2 src/q.ts)" '{entities: {business_rules: [$a, $b]}}' > "$KQ/ckb.draft.d/new.json"
ok "kbq claims skips _prior.json when new fragments exist"     '[ "$("$K" claims "$KQ" 2 | jq -c "map(.id)")" = "[\"rule:new-1\",\"rule:new-2\"]" ]'
ok "kbq summary still counts _prior.json"                      '[ "$("$K" summary "$KQ")" = "business_rules=4" ]'
rm -f "$KQ/ckb.draft.d/new.json"
ok "kbq claims with only _prior.json -> []"                    '[ "$("$K" claims "$KQ")" = "[]" ]'

# checkpoint integration: the carried fragment is the done scope `prior`
R="$T/r"; mkdir -p "$R"; git -C "$R" init -q -b main; echo x > "$R/a.txt"; git -C "$R" add -A; git -C "$R" -c user.email=t@t -c user.name=t commit -qm i
"$ROOT/scripts/resolve-kb.sh" "$R" >/dev/null; cp "$FX" "$R/.ckb/ckb.json"
"$ROOT/scripts/checkpoint.sh" begin "$R/.ckb" "$R" --profile lite >/dev/null; "$C" "$R/.ckb" "$T/changed" >/dev/null
ok "checkpoint status counts the carried fragment as done scope prior" '"$ROOT/scripts/checkpoint.sh" status "$R/.ckb" | sed -n 1p | jq -e "(.scopes.done | index(\"prior\") != null) and .prior == true" >/dev/null'

echo "carry tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
