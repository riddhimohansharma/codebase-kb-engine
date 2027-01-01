#!/usr/bin/env bash
# normalize-v4.test.sh — regression cases for the v0.4 product chain in normalize.jq (lite review findings F1..F20).
# Every output is checked against spec/v0.4/semantic.jq, and against the JSON Schema when `uvx check-jsonschema` is available.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
pass=0; fail=0
ok(){ if eval "$2"; then pass=$((pass + 1)); echo "PASS $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
SHA=0123456789abcdef0123456789abcdef01234567
REPO="{\"url\":\"https://github.com/a/b\",\"branch\":\"main\",\"commit_sha\":\"$SHA\",\"generated_at\":\"2026-10-15T00:00:00Z\"}"
cat > "$T/lines.json" <<'EOF'
{"app.ts":50,"src/pay.ts":100,"src/db.ts":40,"src/package.json":20,"package.json":20,"docs/rules.md":20,".clinerules/flow.md":10,"README.md":10}
EOF
# norm <draft-file> [extra jq args...]  -> full {artifact, idmap, warnings}
norm(){ local d="$1"; shift; jq -c --argjson repo "$REPO" --argjson generator '{"name":"x","version":"1"}' --argjson roots '[]' \
          --slurpfile linesf "$T/lines.json" -L "$ROOT/spec/v0.4" -f "$ROOT/scripts/normalize.jq" "$@" "$d"; }
HAVE_SCHEMA=0; command -v uvx >/dev/null 2>&1 && uvx --quiet check-jsonschema --version >/dev/null 2>&1 && HAVE_SCHEMA=1
valid(){ jq .artifact "$1" > "$T/a.json"
  [ "$(jq -L "$ROOT/spec/v0.4" -f "$ROOT/spec/v0.4/semantic.jq" "$T/a.json" | jq length)" = 0 ] || { jq -L "$ROOT/spec/v0.4" -f "$ROOT/spec/v0.4/semantic.jq" "$T/a.json" >&2; return 1; }
  [ "$HAVE_SCHEMA" = 0 ] || uvx --quiet check-jsonschema --schemafile "$ROOT/spec/v0.4/ckb.schema.json" "$T/a.json" >/dev/null; }
q(){ jq -e "$2" "$1" >/dev/null; }   # q <output-file> <jq predicate>
P(){ printf '{"path":"%s","line":%s}' "$1" "$2"; }
LONG="$(printf 'x%.0s' $(seq 1 400))"
KEY90="$(printf 'k%.0s' $(seq 1 90))"

cat > "$T/draft.json" <<EOF
{"entities":{
 "components":[{"id":"c-root","name":"root","module_id":".","kind":"service","confidence":"confirmed","provenance":[$(P app.ts 1)]},
               {"id":"c-pay","name":"pay","module_id":"src","kind":"service","confidence":"confirmed","provenance":[$(P src/pay.ts 1)]}],
 "interfaces":[{"id":"i-pay","name":"pay","kind":"http","role":"provides","service_key":"s","http":{"method":"POST","path":"/pay"},"confidence":"confirmed","provenance":[$(P src/pay.ts 10)]},
               {"id":"i-refund","name":"refund","kind":"http","role":"provides","service_key":"s","http":{"method":"POST","path":"/refund"},"confidence":"confirmed","provenance":[$(P app.ts 12)]}],
 "datastores":[{"id":"d-orders","name":"orders","engine":"postgres","table":"orders","access":"readwrite","confidence":"confirmed","provenance":[$(P src/db.ts 5)]},
               {"id":"d-refunds","name":"refunds","engine":"postgres","table":"refunds","access":"readwrite","confidence":"confirmed","provenance":[$(P src/db.ts 9)]}],
 "dependencies":[{"id":"dep-stripe","name":"stripe","purl":"pkg:npm/stripe","manifest_path":"src/package.json","scope":"runtime","source":"registry","confidence":"confirmed","provenance":[$(P src/package.json 3)]}],
 "business_rules":[{"id":"br-limit","name":"Pay limit","statement":"Payments above 10k are held.","confidence":"confirmed","provenance":[$(P src/pay.ts 20)]},
                   {"id":"br-doc","name":"Doc only rule","statement":"Said in docs.","confidence":"confirmed","provenance":[$(P docs/rules.md 3)]},
                   {"id":"br-mixed","name":"Mixed rule","statement":"Docs and code.","confidence":"confirmed","provenance":[$(P docs/rules.md 4),$(P src/pay.ts 21)]},
                   {"id":"business_rule:carried-rule","name":"A renamed rule","statement":"Carried.","confidence":"inferred","provenance":[$(P src/pay.ts 30)]}],
 "workflows":[{"id":"wf-doc","name":"Agent rule flow","steps":[{"order":1,"description":"x"}],"confidence":"confirmed","provenance":[$(P .clinerules/flow.md 2)]}],
 "capabilities":[{"id":"api.cap-checkout","key":"checkout","name":"Checkout","source":"inferred","provenance":[$(P app.ts 1)]},
                 {"id":"api.cap-pay","key":"Payments.V2","name":"Payments","source":"inferred","provenance":[$(P app.ts 2)]},
                 {"id":"api.cap-long","key":"$KEY90","name":"Long","statement":"$LONG","source":"inferred","provenance":[$(P app.ts 3)]},
                 {"id":"api.cap-badline","key":"ghost","name":"Ghost","source":"inferred","provenance":[$(P app.ts 9999)]}],
 "features":[{"id":"api.feat-pay","key":"pay","name":"Pay","capability":"api.cap-checkout","statement":"$LONG","source":"inferred","provenance":[{"path":"src/pay.ts","line":5,"end_line":9}]},
             {"id":"api.feat-refund","key":"refund","name":"Refund","capability":"checkout","source":"inferred","provenance":[$(P app.ts 12)]},
             {"id":"feature:ship","key":"ship","name":"Ship","capability":"capability:payments.v2","source":"inferred","provenance":[$(P app.ts 13)]},
             {"id":"api.feat-x","key":"x","name":"X","capability":"api.nope","source":"inferred","provenance":[$(P app.ts 14)]},
             {"id":"api.feat-badline","key":"badline","name":"Bad line","capability":"checkout","source":"inferred","provenance":[$(P app.ts 9999)]},
             {"id":"feature:old-intent","key":"old-intent","name":"Carried intent","capability":"capability:checkout","source":"intent","status":"keep","provenance":[$(P README.md 1)]}]},
 "relations":[
  {"from":"c-pay","to":"d-orders","kind":"writes","confidence":"confirmed","provenance":[$(P src/db.ts 5)]},
  {"from":"i-refund","to":"d-refunds","kind":"writes","confidence":"confirmed","provenance":[$(P src/db.ts 9)]},
  {"from":"component:src","to":"business_rule:carried-rule","kind":"enforces","confidence":"inferred","provenance":[$(P src/pay.ts 30)]},
  {"from":"c-pay","to":"api.feat-pay","kind":"realizes","confidence":"confirmed","provenance":[$(P src/pay.ts 1)]},
  {"from":"c-pay","to":"api.feat-pay","kind":"realizes","confidence":"inferred","provenance":[$(P src/pay.ts 2)]},
  {"from":"i-refund","to":"refund","kind":"realizes","confidence":"inferred","provenance":[$(P app.ts 12)]},
  {"from":"br-limit","to":"feature:ship","kind":"realizes","confidence":"inferred","provenance":[{"path":"src/pay.ts","line":20,"end_line":22}]},
  {"from":"wf-doc","to":"api.feat-pay","kind":"realizes","confidence":"inferred","provenance":[]},
  {"from":"business_rule:carried-rule","to":"api.feat-refund","kind":"realizes","confidence":"inferred","provenance":[$(P src/pay.ts 9999)]},
  {"from":"c-root","to":"api.nope-feature","kind":"realizes","confidence":"inferred","provenance":[$(P app.ts 1)]},
  {"from":"d-orders","to":"api.feat-pay","kind":"realizes","confidence":"inferred","provenance":[$(P src/db.ts 5)]},
  {"from":"api.feat-pay","to":"api.cap-checkout","kind":"part_of","confidence":"inferred","provenance":[$(P app.ts 1)]}]}
EOF
VAL210="$(printf 'v%.0s' $(seq 1 210))"
INT="{\"portfolio\":{\"product\":\"Shop.App\",\"product_name\":\"Shop\",\"business_unit\":\"Com merce\"},
 \"capabilities\":[{\"key\":\"checkout\",\"name\":\"Checkout\",\"provenance\":[$(P INTENT.md 3)]}],
 \"features\":[{\"key\":\"pay\",\"capability\":\"capability:checkout\",\"status\":\"IMPROVE\",\"value\":\"$VAL210\",\"provenance\":[$(P INTENT.md 4)]},
              {\"key\":\"gift\",\"capability\":\"capability:nope\",\"provenance\":[$(P INTENT.md 5)]},
              {\"key\":\"maybe\",\"capability\":\"checkout\",\"status\":\"maybe\",\"provenance\":[$(P INTENT.md 6)]}]}"
norm "$T/draft.json" --argjson intent "$INT" --arg profile lite --slurpfile priorf /dev/null > "$T/o.json" || { echo "FAIL normalize errored"; exit 1; }
A=.artifact; F(){ echo ".artifact.entities.features[] | select(.key == \"$1\")"; }
ok "output is valid v0.4 (semantic rules$([ "$HAVE_SCHEMA" = 1 ] && echo ' + JSON Schema'))" 'valid "$T/o.json"'
ok "deterministic" '[ "$(norm "$T/draft.json" --argjson intent "$INT" --arg profile lite --slurpfile priorf /dev/null)" = "$(cat "$T/o.json")" ]'
# F1: feature.capability and realizes.to resolve through a local id, a bare key or a final id
ok "F1 feature.capability via a draft local id"     'q "$T/o.json" "$(F pay) | .capability == \"capability:checkout\""'
ok "F1 feature.capability via a bare key"           'q "$T/o.json" "$(F refund) | .capability == \"capability:checkout\""'
ok "F1 feature.capability via a final id"           'q "$T/o.json" "$(F ship) | .capability == \"capability:payments.v2\""'
ok "F1 realizes.to via local id, bare key and final id" 'q "$T/o.json" "[$A.relations[] | select(.kind == \"realizes\") | .from + \">\" + .to] | (index([\"component:src>feature:pay\"]) != null) and (index([\"interface:http:provides:s:POST:/refund>feature:refund\"]) != null) and (index([\"business_rule:pay-limit>feature:ship\"]) != null)"'
ok "F1 unresolvable capability: dropped with a specific warning" 'q "$T/o.json" "([$A.entities.features[].key] | index([\"x\"]) == null) and any(.warnings[]; startswith(\"dropped feature without an existing capability: x (capability '"'"'api.nope'"'"'\"))"'
ok "F1 unresolvable realizes target: a specific warning"        'q "$T/o.json" "any(.warnings[]; startswith(\"dropped realizes edge: feature '"'"'api.nope-feature'"'"' does not resolve\"))"'
ok "F1 a datastore cannot realize: a specific warning"          'q "$T/o.json" "any(.warnings[]; startswith(\"dropped realizes edge: a datastore cannot realize\"))"'
# F2: realizes/part_of never reach the generic relation warnings
ok "F2 no generic unresolved/unknown-kind warning for realizes or part_of" 'q "$T/o.json" "[.warnings[] | select(startswith(\"dropped relation with unresolved endpoint\") or startswith(\"dropped relation with unknown kind\"))] == []"'
ok "F2 part_of is derived from feature.capability, never copied from the draft" 'q "$T/o.json" "([$A.relations[] | select(.kind == \"part_of\")] | length) == ($A.entities.features | length)"'
# F6: a rule or workflow cited only from docs / agent rules is not confirmed
ok "F6 doc-only business rule downgraded to inferred"  'q "$T/o.json" "$A.entities.business_rules[] | select(.name == \"Doc only rule\") | .confidence == \"inferred\""'
ok "F6 agent-rule-only workflow downgraded to inferred" 'q "$T/o.json" "$A.entities.workflows[] | select(.name == \"Agent rule flow\") | .confidence == \"inferred\""'
ok "F6 a rule with one source citation stays confirmed" 'q "$T/o.json" "$A.entities.business_rules[] | select(.name == \"Mixed rule\") | .confidence == \"confirmed\""'
ok "F6 each downgrade is warned"                        'q "$T/o.json" "[.warnings[] | select(startswith(\"downgraded to inferred (cited only from docs\"))] | length == 2"'
# F10: realizes always carries provenance; none (or none verifiable) -> unknown
ok "F10 realizes without provenance: confidence unknown, provenance []" 'q "$T/o.json" "$A.relations[] | select(.kind == \"realizes\" and (.from | startswith(\"workflow:\"))) | .confidence == \"unknown\" and .provenance == []"'
ok "F10 every realizes has a provenance array"          'q "$T/o.json" "all($A.relations[] | select(.kind == \"realizes\"); (.provenance | type) == \"array\")"'
# F19: v4 provenance is bounded by the file length and keeps end_line
ok "F19 a realizes citing a line past EOF is unknown"   'q "$T/o.json" "$A.relations[] | select(.kind == \"realizes\" and .from == \"business_rule:carried-rule\") | .confidence == \"unknown\" and .provenance == []"'
ok "F19 capability/feature citing a line past EOF is dropped (warned)" 'q "$T/o.json" "([$A.entities.capabilities[].key, $A.entities.features[].key] | index([\"ghost\"]) == null and index([\"badline\"]) == null) and any(.warnings[]; . == \"dropped inferred feature without verifiable provenance: badline\") and any(.warnings[]; . == \"dropped inferred capability without verifiable provenance: ghost\")"'
ok "F19 end_line is kept (feature and realizes)"        'q "$T/o.json" "($A.relations[] | select(.kind == \"realizes\" and .to == \"feature:ship\") | .provenance[0].end_line == 22)"'
# F14: keys keep dots; portfolio keys use the same slug; dropped intent features are warned
ok "F14 capability key keeps dots"                      'q "$T/o.json" "any($A.entities.capabilities[]; .id == \"capability:payments.v2\")"'
ok "F14 portfolio product/business_unit keep dots"      'q "$T/o.json" "$A.portfolio == {product: \"shop.app\", product_name: \"Shop\", business_unit: \"com-merce\"}"'
ok "F14 an INTENT.md feature with no capability is dropped and warned" 'q "$T/o.json" "([$A.entities.features[].key] | index([\"gift\"]) == null) and any(.warnings[]; startswith(\"dropped INTENT.md feature without an existing capability: gift\"))"'
# F15: length caps and enum hygiene
ok "F15 key clipped to 80"                              'q "$T/o.json" "any($A.entities.capabilities[]; (.key | length) == 80)"'
ok "F15 statement clipped to 300"                       'q "$T/o.json" "all($A.entities.capabilities[], $A.entities.features[]; (.statement // \"\" | length) <= 300) and ($(F pay) | .statement | length) == 300"'
ok "F15 intent value clipped to 200, status lowercased" 'q "$T/o.json" "$(F pay) | (.value | length) == 200 and .status == \"improve\" and .source == \"intent\""'
ok "F15 invalid intent status dropped and warned"       'q "$T/o.json" "($(F maybe) | has(\"status\") | not) and any(.warnings[]; contains(\"status '"'"'maybe'"'"' is not keep|improve|cut\"))"'
# F18: duplicate realizes merge (best confidence, union of provenance)
ok "F18 duplicate realizes merged into one edge"        'q "$T/o.json" "[$A.relations[] | select(.kind == \"realizes\" and .from == \"component:src\" and .to == \"feature:pay\")] | length == 1 and .[0].confidence == \"confirmed\" and (.[0].provenance | length) == 2"'
# F20: cost counts per the schema text
ok "F20 interfaces include those the realizing component provides" 'q "$T/o.json" "$(F pay) | .cost.components == 1 and .cost.interfaces == 1"'
ok "F20 datastores/deps reached from realizing components"         'q "$T/o.json" "$(F pay) | .cost.datastores == 1 and .cost.dependencies == 1 and .cost.workflows == 1"'
ok "F20 datastores reached from a realizing interface"             'q "$T/o.json" "$(F refund) | .cost.interfaces == 1 and .cost.datastores == 1 and .cost.components == 0"'
# carry-forward contract: final ids as local ids; intent-sourced draft entities are not resurrected
ok "carry: a final business_rule id used as local id is kept"      'q "$T/o.json" "any($A.entities.business_rules[]; .id == \"business_rule:carried-rule\") and any($A.relations[]; .kind == \"enforces\" and .from == \"component:src\" and .to == \"business_rule:carried-rule\")"'
INV='{"entities":{"invariants":[{"id":"invariant:trap:old-name","name":"Renamed trap","kind":"trap","statement":"x","confidence":"inferred","provenance":[{"path":"app.ts","line":1}]},{"id":"invariant:constraint:wrong-kind","name":"Kind moved","kind":"trap","statement":"y","confidence":"inferred","provenance":[{"path":"app.ts","line":2}]}]},"relations":[]}'
printf '%s' "$INV" > "$T/inv.json"; norm "$T/inv.json" --slurpfile priorf /dev/null > "$T/inv.out.json"
ok "carry: a final invariant id is kept only when its kind matches" 'q "$T/inv.out.json" "[.artifact.entities.invariants[].id] | sort == [\"invariant:trap:kind-moved\", \"invariant:trap:old-name\"]" && valid "$T/inv.out.json"'
ok "carry: an intent-sourced draft feature is ignored (INTENT.md is re-read)" 'q "$T/o.json" "[$A.entities.features[].key] | index([\"old-intent\"]) == null"'
ok "legacy --argjson lines/prior still accepted"        '[ "$(jq -c --argjson repo "$REPO" --argjson generator "{\"name\":\"x\",\"version\":\"1\"}" --argjson roots "[]" --argjson lines "$(cat "$T/lines.json")" --argjson intent "$INT" --argjson prior null --arg profile lite -L "$ROOT/spec/v0.4" -f "$ROOT/scripts/normalize.jq" "$T/draft.json")" = "$(cat "$T/o.json")" ]'

# F11 / F13: lineage
prior(){ printf '%s' "$1" > "$T/prior.json"; norm "$T/draft.json" --argjson intent "$INT" --arg profile lite --slurpfile priorf "$T/prior.json" > "$T/l.json"; }
prior '{"repo":{"url":"https://github.com/a/b","commit_sha":"HEAD"},"generator":{"profile":"lite"},"entities":{"features":[{"id":"feature:gone"}]}}'
ok "F11 prior without a real commit sha: no lineage, warned" 'q "$T/l.json" "($A | has(\"lineage\") | not) and any(.warnings[]; startswith(\"lineage skipped: the prior artifact has no valid repo.commit_sha\"))" && valid "$T/l.json"'
prior '{"repo":{"url":"https://github.com/other/repo","commit_sha":"abc1234"},"generator":{"profile":"lite"},"entities":{"features":[{"id":"feature:gone"}]}}'
ok "F11 prior from another repo: no lineage, warned"    'q "$T/l.json" "($A | has(\"lineage\") | not) and any(.warnings[]; startswith(\"lineage skipped: the prior artifact is from another repo (github.com/other/repo)\"))"'
S64="$(printf 'a%.0s' $(seq 1 64))"
prior "{\"repo\":{\"url\":\"https://github.com/a/b\",\"key\":\"github.com/a/b\",\"commit_sha\":\"$S64\"},\"generator\":{\"profile\":\"lite\"},\"entities\":{\"features\":[{\"id\":\"feature:gone\"}]}}"
ok "F11 same repo with a SHA-256 commit: lineage, valid" 'q "$T/l.json" "$A.lineage.prior_commit == \"$S64\" and $A.lineage.removed == [\"feature:gone\"]" && valid "$T/l.json"'
prior '{"repo":{"url":"https://github.com/a/b","commit_sha":"abc1234"},"generator":{"profile":"full","name":"x"},"entities":{"commands":[{"id":"command:test:npm-test"}],"invariants":[{"id":"invariant:trap:x"}],"external_services":[{"id":"external:api.stripe.com"}],"features":[{"id":"feature:gone"}]}}'
ok "F13 full prior vs lite run: only collections both produce are diffed" 'q "$T/l.json" "$A.lineage.removed == [\"feature:gone\"] and any(.warnings[]; startswith(\"lineage compares only the collections both profiles produce (prior full, now lite)\"))" && valid "$T/l.json"'
prior '{"repo":{"url":"https://github.com/a/b","commit_sha":"abc1234"},"entities":{"commands":[{"id":"command:test:npm-test"}]}}'
norm "$T/draft.json" --argjson intent "$INT" --arg profile full --slurpfile priorf "$T/prior.json" > "$T/l.json"
ok "F13 same profile (full, default): every collection is diffed" 'q "$T/l.json" "$A.lineage.removed == [\"command:test:npm-test\"] and ([.warnings[] | select(startswith(\"lineage compares only\"))] == [])"'
echo "normalize-v4 tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
