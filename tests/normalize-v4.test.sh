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
ok "F19 a realizes citing a line past EOF is clamped to the file (kept inferred)" 'q "$T/o.json" "$A.relations[] | select(.kind == \"realizes\" and .from == \"business_rule:carried-rule\") | .confidence == \"inferred\" and .provenance == [{path: \"src/pay.ts\", line: 100}]"'
ok "F19 capability/feature citing a line past EOF is clamped, not dropped" 'q "$T/o.json" "(any($A.entities.capabilities[]; .key == \"ghost\" and .provenance == [{path: \"app.ts\", line: 50}])) and ($(F badline) | .provenance == [{path: \"app.ts\", line: 50}]) and ([.warnings[] | select(test(\"verifiable provenance: (ghost|badline)\$\"))] == [])"'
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
# Lenient product-chain provenance (live /kb-lite regression: 6 features -> 1). Scouts give capability/feature/realizes
# lines as strings, ranges, 0, past EOF or not at all: the line is coerced and clamped, never a reason to drop. Unsafe or
# unknown paths are still dropped, and the other collections stay strict.
cat > "$T/lp.json" <<'EOF'
{"entities":{
 "components":[{"id":"c","name":"c","module_id":"src","kind":"service","confidence":"confirmed","provenance":[{"path":"src/pay.ts","line":1}]}],
 "business_rules":[{"id":"br-str","name":"Str line rule","statement":"s","confidence":"confirmed","provenance":[{"path":"src/pay.ts","line":"12"}]}],
 "capabilities":[{"id":"cap-a","key":"accounts","name":"Accounts","provenance":[{"path":"src/pay.ts"}]},
                 {"id":"cap-lock","key":"account-lockout","name":"Lockout","provenance":[{"path":"src/pay.ts","line":"12"}]},
                 {"id":"cap-unsafe","key":"unsafe","name":"Unsafe","provenance":[{"path":"/etc/passwd","line":1},{"path":"../x.ts","line":1},{"path":".ckb/ckb.json","line":1},{"path":"nope.ts","line":1}]}],
 "features":[{"id":"f-miss","key":"missing-line","name":"M","capability":"cap-a","provenance":[{"path":"src/pay.ts"}]},
             {"id":"f-str","key":"refresh-profile-cache","name":"R","capability":"cap-lock","provenance":[{"path":"src/pay.ts","line":"12"}]},
             {"id":"f-range","key":"range","name":"Rg","capability":"cap-a","provenance":[{"path":"src/pay.ts","line":"10-20"}]},
             {"id":"f-zero","key":"zero","name":"Z","capability":"cap-a","provenance":[{"path":"src/pay.ts","line":0}]},
             {"id":"f-eof","key":"eof","name":"E","capability":"cap-a","provenance":[{"path":"src/db.ts","line":41,"end_line":45},{"path":"src/db.ts","line":500,"end_line":600}]},
             {"id":"f-junk","key":"junk","name":"J","capability":"cap-a","provenance":[{"path":"src/pay.ts","line":"abc","end_line":"x"},{"path":"src/pay.ts","line":7.9,"end_line":3}]}]},
 "relations":[{"from":"c","to":"f-str","kind":"realizes","confidence":"inferred","provenance":[{"path":"src/pay.ts","line":"5"}]},
              {"from":"c","to":"f-range","kind":"realizes","confidence":"inferred","provenance":[{"path":"src/pay.ts"}]}]}
EOF
norm "$T/lp.json" --arg profile lite --slurpfile priorf /dev/null > "$T/lp.out.json" || echo "FAIL lenient normalize errored"
LF(){ echo ".artifact.entities.features[] | select(.key == \"$1\") | .provenance"; }
ok "lenient: output valid"                                  'valid "$T/lp.out.json"'
ok "lenient: all 6 features and 2 safe capabilities kept"    'q "$T/lp.out.json" "([$A.entities.features[].key] | sort) == [\"eof\",\"junk\",\"missing-line\",\"range\",\"refresh-profile-cache\",\"zero\"] and ([$A.entities.capabilities[].key] | sort) == [\"account-lockout\",\"accounts\"]"'
ok "lenient: missing line -> 1"                             'q "$T/lp.out.json" "$(LF missing-line) == [{path: \"src/pay.ts\", line: 1}]"'
ok "lenient: string line \"12\" -> 12 (capability and feature)" 'q "$T/lp.out.json" "($(LF refresh-profile-cache)) == [{path: \"src/pay.ts\", line: 12}] and any($A.entities.capabilities[]; .key == \"account-lockout\" and .provenance == [{path: \"src/pay.ts\", line: 12}])"'
ok "lenient: range string \"10-20\" -> 10"                  'q "$T/lp.out.json" "$(LF range) == [{path: \"src/pay.ts\", line: 10}]"'
ok "lenient: line 0 -> 1"                                   'q "$T/lp.out.json" "$(LF zero) == [{path: \"src/pay.ts\", line: 1}]"'
ok "lenient: past EOF clamped; end_line bounded (nl+1)"     'q "$T/lp.out.json" "$(LF eof) == [{path: \"src/db.ts\", line: 40, end_line: 41}, {path: \"src/db.ts\", line: 41, end_line: 41}]"'
ok "lenient: unparseable line -> 1, float floored, end_line < line dropped" 'q "$T/lp.out.json" "$(LF junk) == [{path: \"src/pay.ts\", line: 1}, {path: \"src/pay.ts\", line: 7}]"'
ok "lenient: absolute, .., .ckb and unknown paths still dropped (warned)" 'q "$T/lp.out.json" "([$A.entities.capabilities[].key] | index([\"unsafe\"]) == null) and any(.warnings[]; . == \"dropped inferred capability without verifiable provenance: unsafe\")"'
ok "lenient: realizes with string line / path-only kept inferred" 'q "$T/lp.out.json" "[$A.relations[] | select(.kind == \"realizes\") | {to, confidence, provenance}] == [{to: \"feature:range\", confidence: \"inferred\", provenance: [{path: \"src/pay.ts\", line: 1}]}, {to: \"feature:refresh-profile-cache\", confidence: \"inferred\", provenance: [{path: \"src/pay.ts\", line: 5}]}]"'
ok "lenient: no realizes-edge or provenance drop warnings"   'q "$T/lp.out.json" "[.warnings[] | select(test(\"dropped realizes|downgraded to unknown \\\\(no verifiable provenance\\\\): realizes|(feature|capability) without verifiable provenance: (?!unsafe)\"))] == []"'
ok "lenient: other collections stay strict (string line -> unknown)" 'q "$T/lp.out.json" "$A.entities.business_rules[0] | .confidence == \"unknown\" and .provenance == []"'
ok "lenient: deterministic"                                  '[ "$(norm "$T/lp.json" --arg profile lite --slurpfile priorf /dev/null)" = "$(cat "$T/lp.out.json")" ]'

# path-only provenance through finalize (lite; src/cache.ts is cited by nothing else): finalize must give the file a line count, or the claim is dropped;
# coverage then counts the file as cited (coverage reads the normalized artifact, not the draft)
unset KB_DIR CKB_METRICS DO_NOT_TRACK; export CKB_STATE_DIR="$T/state" CKB_TELEMETRY=off
FR="$T/fr"; mkdir -p "$FR/src/main/resources"; git -C "$FR" init -q -b main
seq 1 30 > "$FR/src/pay.ts"; seq 1 9 > "$FR/src/cache.ts"; seq 1 5 > "$FR/src/main/resources/application.properties"; printf '{"name":"x"}\n' > "$FR/package.json"
git -C "$FR" -c user.email=t@t -c user.name=t add -A && git -C "$FR" -c user.email=t@t -c user.name=t commit -qm init
FKB="$(cd "$T" && "$ROOT/scripts/resolve-kb.sh" "$FR" | sed -n 's/^KB_DIR=//p')"
cat > "$FKB/ckb.draft.json" <<'EOF'
{"entities":{
 "components":[{"id":"c","name":"c","module_id":".","kind":"service","confidence":"confirmed","provenance":[{"path":"src/pay.ts","line":1}]}],
 "dependencies":[{"id":"d","name":"x","purl":"pkg:npm/x","manifest_path":"package.json","scope":"runtime","source":"registry","confidence":"confirmed","provenance":[{"path":"package.json","line":1}]}],
 "capabilities":[{"id":"cap","key":"profiles","name":"Profiles","provenance":[{"path":"src/cache.ts"}]}],
 "features":[{"id":"f1","key":"refresh-profile-cache","name":"Refresh","capability":"cap","provenance":[{"path":"src/cache.ts"}]},
             {"id":"f2","key":"configurable-ttl","name":"TTL","capability":"cap","provenance":[{"path":"src/main/resources/application.properties","line":"3"}]}]},
 "relations":[{"from":"c","to":"f1","kind":"realizes","confidence":"inferred","provenance":[{"path":"src/cache.ts"}]}]}
EOF
"$ROOT/scripts/finalize.sh" "$FR" "$FKB" --profile lite --writers 0 > "$T/fout" 2>&1
FA="$FKB/ckb.json"; [ -f "$FA" ] || FA="$FKB/ckb.json.rejected"
ok "finalize: path-only capability/feature/realizes survive (lite)" 'jq -e "([.entities.features[].key] | sort) == [\"configurable-ttl\",\"refresh-profile-cache\"] and (.entities.capabilities | length) == 1 and any(.relations[]; .kind == \"realizes\" and .to == \"feature:refresh-profile-cache\" and .provenance == [{path: \"src/cache.ts\", line: 1}])" "$FA" >/dev/null'
ok "finalize: no provenance drop warnings in the manifest"  'jq -e "[.warnings[]? | select(test(\"verifiable provenance|dropped realizes\"))] == []" "$FKB/manifest.json" >/dev/null'
ok "finalize: artifact passes validation"                   'jq -e ".validation.structural != \"fail\" and .validation.semantic == \"pass\"" "$FKB/manifest.json" >/dev/null && { [ "$HAVE_SCHEMA" = 0 ] || uvx --quiet check-jsonschema --schemafile "$ROOT/spec/v0.4/ckb.schema.json" "$FA" >/dev/null; }'
ok "finalize: coverage counts a string-line feature citation of application.properties" 'jq -e ".coverage.buckets.config.uncited | index(\"src/main/resources/application.properties\") == null" "$FA" >/dev/null && jq -e ".coverage.buckets.config.cited >= 1" "$FA" >/dev/null'
# string-form provenance from a scout ("path:line", "path:a-b", bare path) is parsed, not dropped
cat > "$T/sp.json" <<EOF
{"entities":{"components":[{"id":"c","name":"root","module_id":".","kind":"service","confidence":"confirmed","provenance":"app.ts:1"}],
 "dependencies":[{"id":"inventory:dep:docker:openjdk","name":"openjdk","purl":"pkg:docker/library/openjdk","manifest_path":"package.json","scope":"build","source":"registry","confidence":"confirmed","provenance":"package.json:1"},
                 {"id":"d2","name":"stripe","purl":"pkg:npm/stripe","manifest_path":"src/package.json","scope":"runtime","source":"registry","confidence":"confirmed","provenance":["src/package.json:3-4"]}]},"relations":[]}
EOF
norm "$T/sp.json" --arg profile lite --slurpfile priorf /dev/null > "$T/sp.out.json" || echo "FAIL string-provenance normalize errored"
ok "string provenance path:line is kept (docker dependency)"   'q "$T/sp.out.json" "[.artifact.entities.dependencies[] | select(.manifest_path == \"package.json\") | .provenance[] | select(.path == \"package.json\" and .line == 1)] | length == 1"'
ok "string provenance path:a-b inside an array is kept"        'q "$T/sp.out.json" "[.artifact.entities.dependencies[] | select(.manifest_path == \"src/package.json\") | .provenance[] | select(.line == 3 and .end_line == 4)] | length == 1"'
ok "string provenance keeps component confirmed"               'q "$T/sp.out.json" "[.artifact.entities.components[] | select(.confidence == \"confirmed\")] | length == 1"'
ok "string-provenance artifact is valid"                       'valid "$T/sp.out.json"'
# end to end: a dependency cited only by string provenance (campaignservice DockerfileTest) is kept and its manifest counts as cited
FR2="$T/fr2"; mkdir -p "$FR2/src"; git -C "$FR2" init -q -b main
seq 1 9 > "$FR2/src/app.ts"; printf 'FROM amazoncorretto:21\n' > "$FR2/Dockerfile"; printf 'FROM openjdk:8-jdk-alpine\n' > "$FR2/DockerfileTest"
git -C "$FR2" -c user.email=t@t -c user.name=t add -A && git -C "$FR2" -c user.email=t@t -c user.name=t commit -qm init
FKB2="$(cd "$T" && "$ROOT/scripts/resolve-kb.sh" "$FR2" | sed -n 's/^KB_DIR=//p')"
cat > "$FKB2/ckb.draft.json" <<'EOF'
{"entities":{
 "components":[{"id":"c","name":"c","module_id":".","kind":"service","confidence":"confirmed","provenance":[{"path":"src/app.ts","line":1}]}],
 "dependencies":[{"id":"inventory:dep:docker:corretto","name":"amazoncorretto","purl":"pkg:docker/amazoncorretto","manifest_path":"Dockerfile","scope":"build","source":"registry","provenance":"Dockerfile:1"},
                 {"id":"inventory:dep:docker:openjdk","name":"openjdk","purl":"pkg:docker/library/openjdk","manifest_path":"DockerfileTest","scope":"build","source":"registry","provenance":"DockerfileTest:1"}]},
 "relations":[]}
EOF
"$ROOT/scripts/finalize.sh" "$FR2" "$FKB2" --profile lite --writers 0 > "$T/fout2" 2>&1
FA2="$FKB2/ckb.json"; [ -f "$FA2" ] || FA2="$FKB2/ckb.json.rejected"
ok "finalize: string-provenance docker dependencies kept"     'jq -e "[.entities.dependencies[].manifest_path] | sort == [\"Dockerfile\",\"DockerfileTest\"]" "$FA2" >/dev/null'
ok "finalize: DockerfileTest not reported uncited"            '! grep -q "manifest not cited by any dependency: DockerfileTest" "$FKB2/manifest.json"'
# fragments: a scout that writes collections at the top level (not under .entities) must not lose them (campaignservice: 22 deps lost)
rm -f "$FKB2/ckb.json" "$FKB2/ckb.json.rejected"; mkdir -p "$FKB2/ckb.draft.d"
cat > "$FKB2/ckb.draft.d/src.json" <<'EOF'
{"entities":{"components":[{"id":"c","name":"c","module_id":".","kind":"service","confidence":"confirmed","provenance":[{"path":"src/app.ts","line":1}]}]}}
EOF
cat > "$FKB2/ckb.draft.d/inventory.json" <<'EOF'
{"scope":"inventory","area":"inventory","unscanned":[],
 "dependencies":[{"id":"inventory:dep:docker:corretto","name":"amazoncorretto","purl":"pkg:docker/amazoncorretto","manifest_path":"Dockerfile","scope":"build","source":"registry","provenance":"Dockerfile:1"},
                 {"id":"inventory:dep:docker:openjdk","name":"openjdk","purl":"pkg:docker/library/openjdk","manifest_path":"DockerfileTest","scope":"build","source":"registry","provenance":"DockerfileTest:1"}]}
EOF
"$ROOT/scripts/finalize.sh" "$FR2" "$FKB2" --profile lite --writers 0 > "$T/fout3" 2>&1
FA3="$FKB2/ckb.json"; [ -f "$FA3" ] || FA3="$FKB2/ckb.json.rejected"
ok "finalize: top-level fragment collections are merged (not lost)" 'jq -e "[.entities.dependencies[].manifest_path] | sort == [\"Dockerfile\",\"DockerfileTest\"]" "$FA3" >/dev/null'
echo "normalize-v4 tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
