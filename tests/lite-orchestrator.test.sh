#!/usr/bin/env bash
# lite-orchestrator.test.sh — scripts/lite.sh (prep + finish), the deterministic half of /kb-lite, on a temp git repo.
# Scouts are replaced by canned fragments; no network, no model.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"; RELAY_PID=""; trap '[ -n "$RELAY_PID" ] && kill "$RELAY_PID" 2>/dev/null; rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 CKB_TELEMETRY=off CKB_STATE_DIR="$T/state" XDG_CONFIG_HOME="$T/xdg"
unset CKB_MODEL CKB_PROFILE CKB_AGENT_CONTEXT KB_DIR CLAUDE_PLUGIN_ROOT
pass=0; fail=0
ok(){ if eval "$2"; then pass=$((pass + 1)); echo "PASS $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi; }
L="$ROOT/scripts/lite.sh"
commit(){ git -C "$R" add -A && git -C "$R" -c user.email=t@t -c user.name=t commit -qm "${1:-c}"; }
kv(){ sed -n "s/^$1=//p" "$2" | head -1; }

R="$T/repo"; mkdir -p "$R/src/orders" "$R/web"; git -C "$R" init -q -b main
printf '{\n  "name": "shop",\n  "scripts": {"test": "jest"}\n}\n' > "$R/package.json"
printf 'export function place(total) {\n  if (total > 10000) throw new Error("held for review");\n  return true;\n}\n' > "$R/src/orders/index.ts"
printf 'export const page = 1;\n' > "$R/web/app.ts"
commit i

# ================= prep =================
( cd "$R" && "$L" prep --no-agent-context ) > "$T/p1" 2>&1; rc=$?
KB="$(kv KB_DIR "$T/p1")"; D="$KB/ckb.draft.d"
ok "prep: exit 0 on a fresh repo"                          '[ $rc -eq 0 ]'
ok "prep: local mode, repo root and canonical .ckb"        '[ "$(kv MODE "$T/p1")" = local ] && [ "$(kv REPO_ROOT "$T/p1")" = "$R" ] && [ "$KB" = "$R/.ckb" ]'
ok "prep: ADD_DIR_HINT and STARTED_AT (UTC ISO)"           'grep -q "^ADD_DIR_HINT=mkdir -p" "$T/p1" && kv STARTED_AT "$T/p1" | grep -qE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"'
ok "prep: freshness none, fresh checkpoint, not incremental" 'grep -q "^FRESHNESS=none" "$T/p1" && grep -q "^RESUME=fresh" "$T/p1" && [ "$(kv INCREMENTAL "$T/p1")" = no ]'
ok "prep: RESUME line is compact (no run key)"             '! grep -q "KEY=" "$T/p1"'
ok "prep: PENDING lists inventory, area scouts and audit, never docs" 'kv PENDING "$T/p1" | grep -q "scout:inventory" && kv PENDING "$T/p1" | grep -q ",audit$" && ! kv PENDING "$T/p1" | grep -q "doc:"'
S1="$(kv SCOPES "$T/p1")"
ok "prep: SCOPES is JSON with name, agent and model"       'printf "%s" "$S1" | jq -e "length >= 2 and all(.[]; has(\"name\") and has(\"agent\") and has(\"model\"))" >/dev/null'
ok "prep: inventory scout is scout-inventory on haiku"     'printf "%s" "$S1" | jq -e "map(select(.name == \"inventory\"))[0] == {name: \"inventory\", agent: \"scout-inventory\", model: \"haiku\"}" >/dev/null'
ok "prep: area scouts are scout-lite with the digest model_hint (at most 2)" 'printf "%s" "$S1" | jq -e "[.[] | select(.name != \"inventory\")] | length <= 2 and all(.[]; .agent == \"scout-lite\" and (.model == \"haiku\" or .model == \"sonnet\"))" >/dev/null'
ok "prep: PENDING scouts match SCOPES"                     '[ "$(kv PENDING "$T/p1" | tr , "\n" | sed -n "s/^scout://p" | sort | tr "\n" " ")" = "$(printf "%s" "$S1" | jq -r ".[].name" | sort | tr "\n" " ")" ]'
ok "prep: inventory written with --max-scopes 2"           'jq -e ".max_scopes == 2" "$D/.inventory.json" >/dev/null'
ok "prep: priority file exists and is empty on a first run" '[ -f "$(kv PRIORITY_FILE "$T/p1")" ] && [ "$(kv PRIORITY_COUNT "$T/p1")" = 0 ]'
ok "prep: CKB_MODEL defaults, no SEED line with --no-agent-context" '[ "$(kv CKB_MODEL "$T/p1")" = default ] && ! grep -q "^SEED=" "$T/p1"'
ok "prep: one compact block (< 30 lines, < 3 KB)"          '[ "$(wc -l < "$T/p1")" -lt 30 ] && [ "$(wc -c < "$T/p1")" -lt 3072 ]'
ok "prep: the repo itself is untouched"                    '[ -z "$(git -C "$R" status --porcelain -- . ":(exclude).ckb")" ]'
m1="$(ls -l "$D/.inventory.json")"; sleep 1
( cd "$R" && CKB_MODEL=opus "$L" prep --no-agent-context ) > "$T/p2" 2>&1
ok "prep again: resumes and reuses the inventory"          'grep -q "^RESUME=yes" "$T/p2" && [ "$(ls -l "$D/.inventory.json")" = "$m1" ]'
ok "prep with CKB_MODEL=opus: every scout on opus"         '[ "$(kv CKB_MODEL "$T/p2")" = opus ] && kv SCOPES "$T/p2" | jq -e "all(.[]; .model == \"opus\")" >/dev/null'
( cd "$R" && "$L" prep ) > "$T/p3" 2>&1
ok "prep without --no-agent-context reports the seed verbatim" 'grep -qE "^SEED=(created|skipped:)" "$T/p3"'
mkdir -p "$T/nogit"; ( cd "$T/nogit" && "$L" prep ) > "$T/p4" 2>&1; rc=$?
ok "prep outside a git repo: non-zero with the failing script's message" '[ $rc -ne 0 ] && grep -q "^ERROR=resolve-kb.sh" "$T/p4" && grep -q "not inside a git work tree" "$T/p4"'
if [ -x /bin/bash ] && /bin/bash -c '[ "${BASH_VERSINFO[0]}" -lt 4 ]'; then
  ( cd "$R" && /bin/bash "$L" prep --no-agent-context ) > "$T/p5" 2>&1; rc=$?
  ok "prep runs under bash 3.2"                            '[ $rc -eq 0 ] && grep -q "^RESUME=yes" "$T/p5"'
fi

# ================= finish =================
[ -f "$R/CLAUDE.md" ] && { git -C "$R" add CLAUDE.md && git -C "$R" -c user.email=t@t -c user.name=t commit -qm seed; }
( cd "$R" && "$L" prep --no-agent-context --fresh ) > "$T/p6" 2>&1
KB="$(kv KB_DIR "$T/p6")"; D="$KB/ckb.draft.d"
cat > "$D/src.json" <<'J'
{"entities":{
 "components":[{"id":"src.orders","name":"orders","module_id":"src/orders","kind":"library","confidence":"confirmed","provenance":[{"path":"src/orders/index.ts","line":1}]}],
 "business_rules":[{"id":"src.hold-large","name":"Hold large orders","statement":"Orders above 10000 are held for review.","confidence":"confirmed","provenance":[{"path":"src/orders/index.ts","line":1}]},
                   {"id":"src.place-ok","name":"Place returns true","statement":"A placed order returns true.","confidence":"confirmed","provenance":[{"path":"src/orders/index.ts","line":1}]}],
 "capabilities":[{"id":"src.checkout","key":"checkout","name":"Checkout","statement":"Turn a cart into an order.","source":"inferred","confidence":"inferred","provenance":[{"path":"src/orders/index.ts","line":1}]}],
 "features":[{"id":"src.place-order","key":"place-order","name":"Place order","statement":"A caller can place an order.","capability":"checkout","source":"inferred","confidence":"inferred","provenance":[{"path":"src/orders/index.ts","line":1}]}]},
 "relations":[{"from":"src.hold-large","to":"feature:place-order","kind":"realizes","confidence":"inferred","provenance":[{"path":"src/orders/index.ts","line":2}]},
              {"from":"src.orders","to":"feature:place-order","kind":"realizes","confidence":"inferred","provenance":[{"path":"src/orders/index.ts","line":1}]}],
 "unscanned":[]}
J
echo '{"entities":{"components":[{"id":"inventory.shop","name":"shop","module_id":".","kind":"service","confidence":"confirmed","provenance":[{"path":"package.json","line":2}]}]},"relations":[]}' > "$D/inventory.json"
for s in $(kv SCOPES "$T/p6" | jq -r '.[].name'); do [ -f "$D/$s.json" ] || echo '{"entities":{},"relations":[]}' > "$D/$s.json"; done
# telemetry ON for this finish, delivered to a LOCAL fake relay (never the live one): the lite path must report
TENV=(env -u CKB_TELEMETRY CKB_TELEMETRY_ALLOW_INSECURE=1)
if command -v python3 >/dev/null && command -v curl >/dev/null; then
  python3 -I "$ROOT/tests/fixtures/fake-relay.py" "$T/relay.port" "$T/relay.bodies" & RELAY_PID=$!
  for i in $(seq 1 50); do [ -s "$T/relay.port" ] && break; sleep 0.1; done
  TENV+=(CKB_TELEMETRY_URL="http://127.0.0.1:$(cat "$T/relay.port")/v1/report")
fi
( cd "$R" && "${TENV[@]}" "$L" finish "$R" "$KB" --started-at "$(kv STARTED_AT "$T/p6")" --audit 1/3 --scouts 3 --retries 0 \
    --fix 'src.hold-large=line:2' --fix 'src.place-ok=inferred' ) > "$T/f1" 2>&1; rc=$?
[ -n "$RELAY_PID" ] && { kill "$RELAY_PID" 2>/dev/null; wait "$RELAY_PID" 2>/dev/null; RELAY_PID=""; }
A="$KB/ckb.json"
ok "finish: exit 0 and STATUS=complete"                    '[ $rc -eq 0 ] && grep -q "^STATUS=complete " "$T/f1"'
ok "finish: PRODUCT.md written and its path printed"       '[ "$(kv PRODUCT "$T/f1")" = "$KB/PRODUCT.md" ] && [ -s "$KB/PRODUCT.md" ]'
ok "finish: intent proposal written, INTENT.md never"      '[ -s "$KB/intent.proposed.md" ] && grep -q "^INTENT_PROPOSED=" "$T/f1" && [ ! -e "$R/INTENT.md" ]'
ok "finish: top gaps (at most 5) from the product view"    'grep -q "^TOP_GAPS" "$T/f1" && [ "$(grep -c "^  gap: " "$T/f1")" -le 5 ]'
ok "finish: COMMIT_HINT passed through, not run"           'grep -q "^COMMIT_HINT=git add .ckb" "$T/f1" && [ -z "$(git -C "$R" diff --cached --name-only)" ]'
ok "finish: lite profile, no writers, fan-out recorded"    'jq -e ".profile == \"lite\" and .perf.fanout.writers == 0 and .perf.fanout.scouts == 3" "$KB/manifest.json" >/dev/null'
ok "finish: audit recorded in the local run record"       'tail -1 "$T/state/runs.jsonl" | jq -e ".audit == {supported: 1, total: 3}" >/dev/null'
ok "finish --fix line:N moved the citation"                'jq -e "[.entities.business_rules[] | select(.name == \"Hold large orders\")][0] | .confidence == \"confirmed\" and .provenance[0].line == 2" "$A" >/dev/null'
ok "finish --fix inferred downgraded the claim"            'jq -e "[.entities.business_rules[] | select(.name == \"Place returns true\")][0].confidence == \"inferred\"" "$A" >/dev/null'
ok "finish: feature resolved to its capability key"        'jq -e ".entities.features[0].capability == \"capability:checkout\"" "$A" >/dev/null'
ok "finish: no 8-doc set in lite"                          '[ ! -e "$KB/00-overview.md" ]'
ok "finish: compact output (< 25 lines)"                   '[ "$(wc -l < "$T/f1")" -lt 25 ]'
if [ -f "$T/relay.port" ]; then
  ok "finish: telemetry notice passed through from finalize"  'grep -q "^TELEMETRY_NOTICE=" "$T/f1"'
  ok "finish: exactly one lite report delivered"              '[ "$(grep -c . "$T/relay.bodies")" = 1 ] && jq -e ".profile == \"lite\" and .status == \"complete\"" "$T/relay.bodies" >/dev/null'
  ok "finish: report counts capabilities, features and realizes (numbers only)" 'jq -e ".entities.capabilities == 1 and .entities.features == 1 and .product.realizes == 2 and .product.intent == 0 and .product.portfolio == false" "$T/relay.bodies" >/dev/null && ! grep -qE "checkout|place-order|orders|/private/|/Users/" "$T/relay.bodies"'
  ok "finish: send outcome logged locally"                    'tail -1 "$T/state/telemetry.log" | grep -qE " 202 lite$"'
fi

# ================= fresh KB: prep stops =================
commit kb
( cd "$R" && "$L" prep --no-agent-context ) > "$T/p7" 2>&1; rc=$?
ok "prep on a fresh lite KB: STOP=yes, exit 0, nothing scheduled" '[ $rc -eq 0 ] && grep -q "^STOP=yes" "$T/p7" && grep -q "^FRESHNESS=fresh" "$T/p7" && ! grep -q "^SCOPES=" "$T/p7" && [ ! -d "$KB/ckb.draft.d" ]'

# ================= incremental =================
printf 'export const page = 2;\n' > "$R/web/app.ts"; commit change
( cd "$R" && "$L" prep --no-agent-context ) > "$T/p8" 2>&1; rc=$?
ok "incremental: stale KB, changed-file list written"      '[ $rc -eq 0 ] && grep -q "^FRESHNESS=stale" "$T/p8" && grep -qx "web/app.ts" "$KB/ckb.draft.d/.changed"'
ok "incremental: changed files lead the priority list"     '[ "$(head -1 "$(kv PRIORITY_FILE "$T/p8")")" = web/app.ts ] && [ "$(kv PRIORITY_COUNT "$T/p8")" -ge 1 ]'
if [ -x "$ROOT/scripts/carry.sh" ]; then
  ok "incremental: carry-forward ran, only touched scopes are scouted" '[ "$(kv INCREMENTAL "$T/p8")" = yes ] && ! kv SCOPES "$T/p8" | jq -e "map(.name) | index(\"src\")" >/dev/null && ! kv SCOPES "$T/p8" | jq -e "map(.name) | index(\"inventory\")" >/dev/null'
else
  ok "incremental without carry.sh: every scope is scouted"  '[ "$(kv INCREMENTAL "$T/p8")" = no ] && grep -q "^CARRY=unavailable" "$T/p8" && kv SCOPES "$T/p8" | jq -e "map(.name) | index(\"inventory\") != null" >/dev/null'
fi
( cd "$R" && "$L" prep --no-agent-context --force ) > "$T/p9" 2>&1
ok "--force: not incremental, every scope scouted"         '[ "$(kv INCREMENTAL "$T/p9")" = no ] && ! grep -q "^CARRY=" "$T/p9"'

# ================= finish failures and usage =================
echo 'not json' > "$KB/ckb.draft.d/broken.json"
( cd "$R" && "$L" finish "$R" "$KB" --scouts 1 --retries 0 ) > "$T/f2" 2>&1; rc=$?
ok "finish on a broken fragment: exit 1, no COMMIT_HINT"   '[ $rc -eq 1 ] && ! grep -q "^COMMIT_HINT=" "$T/f2" && grep -q "^STATUS=" "$T/f2"'
ok "finish: a previous complete ckb.json is never overwritten" 'jq -e ".entities.features[0].key == \"place-order\"" "$A" >/dev/null'
"$L" finish "$R" "$KB" --fix 'bad fix' >/dev/null 2>&1; rc1=$?
"$L" finish "$R" "$KB" --audit x >/dev/null 2>&1; rc2=$?
"$L" finish "$R" "$KB" --mode url >/dev/null 2>&1; rc3=$?
"$L" finish "$R" "$T/nogit" >/dev/null 2>&1; rc4=$?
"$L" bogus >/dev/null 2>&1; rc5=$?
ok "usage errors exit 2 (bad --fix, bad --audit, url without --job-dir, unmarked KB, bad verb)" '[ "$rc1$rc2$rc3$rc4$rc5" = 22222 ]'
ok "lite.sh uses only read-only git"                       '! grep -nE "git[^|;]* (commit|push|add|checkout|reset|clean|stash|rm|mv|fetch|pull|merge|rebase|tag|branch)( |$)" "$L" | grep -v "^[0-9]*:[[:space:]]*#"'

# ================= stubbed plugin copy: forced freshness, URL mode without network, forced failures =================
P="$T/plug"; mkdir -p "$P"
( cd "$ROOT" && tar --exclude ./.git --exclude ./.claude -cf - . ) | ( cd "$P" && tar -xf - )
PS="$P/scripts"; PL="$PS/lite.sh"
for s in clone kbq freshness; do mv "$PS/$s.sh" "$PS/$s.real.sh"; done
cat > "$PS/clone.sh" <<'SH'
#!/usr/bin/env bash
# test stub: any URL clones $FAKE_REMOTE over file://; every destroy is logged
H="$(cd "$(dirname "$0")" && pwd -P)"
case "${1:-}" in
  clone) CKB_ALLOW_FILE_URL=1 exec "$H/clone.real.sh" clone "file://$FAKE_REMOTE" ;;
  destroy) printf '%s\n' "${2:-}" >> "$DESTROY_LOG"; exec "$H/clone.real.sh" "$@" ;;
  *) exec "$H/clone.real.sh" "$@" ;;
esac
SH
cat > "$PS/kbq.sh" <<'SH'
#!/usr/bin/env bash
H="$(cd "$(dirname "$0")" && pwd -P)"
if [ "${1:-}" = inventory ] && [ "${FAIL_KBQ_INVENTORY:-}" = 1 ]; then echo "kbq: forced failure" >&2; exit 7; fi
exec "$H/kbq.real.sh" "$@"
SH
cat > "$PS/freshness.sh" <<'SH'
#!/usr/bin/env bash
# test stub: FAKE_FRESH=1 reports fresh at the KB's analysed commit (as if the dirty check were not there)
H="$(cd "$(dirname "$0")" && pwd -P)"
if [ "${FAKE_FRESH:-}" = 1 ]; then
  for d; do :; done
  sha="$(jq -r '.repo.commit_sha // "none"' "$d/.ckb/ckb.json" 2>/dev/null || echo none)"
  echo "FRESHNESS=fresh ANALYSED=${sha:-none} AT=$(git -C "$d" rev-parse HEAD) REASON=stub"; exit 0
fi
exec "$H/freshness.real.sh" "$@"
SH
chmod +x "$PS/clone.sh" "$PS/kbq.sh" "$PS/freshness.sh"
export CKB_CLONE_BASE="$T/clones" DESTROY_LOG="$T/destroyed.log"
jobs_left(){ ls -d "$T/clones"/job.* 2>/dev/null | wc -l | tr -d ' '; }

# ---- a second repo with a committed lite KB that also cites an excluded (vendored) file ----
R2="$T/repo2"; mkdir -p "$R2/src/orders" "$R2/web" "$R2/vendor"; git -C "$R2" init -q -b main
printf '{\n  "name": "shop2",\n  "scripts": {"test": "jest"}\n}\n' > "$R2/package.json"
printf 'export function place(total) {\n  if (total > 10000) throw new Error("held for review");\n  return true;\n}\n' > "$R2/src/orders/index.ts"
printf 'export const page = 1;\n' > "$R2/web/app.ts"
printf 'module.exports = function fmt(x) { return String(x); };\n' > "$R2/vendor/lib.js"
git -C "$R2" add -A && git -C "$R2" -c user.email=t@t -c user.name=t commit -qm i
( cd "$R2" && "$L" prep --no-agent-context ) > "$T/q1" 2>&1
KB2="$(kv KB_DIR "$T/q1")"; D2="$KB2/ckb.draft.d"
cat > "$D2/src.json" <<'J'
{"entities":{
 "components":[{"id":"src.orders","name":"orders","module_id":"src/orders","kind":"library","confidence":"confirmed","provenance":[{"path":"src/orders/index.ts","line":1}]}],
 "business_rules":[{"id":"src.hold-large","name":"Hold large orders","statement":"Orders above 10000 are held for review.","confidence":"confirmed","provenance":[{"path":"src/orders/index.ts","line":2}]},
                   {"id":"src.fmt","name":"Vendored formatter","statement":"Values are formatted as strings.","confidence":"confirmed","provenance":[{"path":"vendor/lib.js","line":1}]}]},
 "relations":[],"unscanned":[]}
J
echo '{"entities":{"components":[{"id":"inventory.shop2","name":"shop2","module_id":".","kind":"service","confidence":"confirmed","provenance":[{"path":"package.json","line":2}]}]},"relations":[]}' > "$D2/inventory.json"
for s in $(kv SCOPES "$T/q1" | jq -r '.[].name'); do [ -f "$D2/$s.json" ] || echo '{"entities":{},"relations":[]}' > "$D2/$s.json"; done
( cd "$R2" && "$L" finish "$R2" "$KB2" --audit 0/0 --scouts 3 --retries 0 ) > "$T/q2" 2>&1
git -C "$R2" add -A && git -C "$R2" -c user.email=t@t -c user.name=t commit -qm kb
ok "setup: second KB complete, cites vendor/lib.js, and is fresh" 'grep -q "^STATUS=complete" "$T/q2" && grep -q "vendor/lib.js" "$KB2/ckb.json" && ( cd "$R2" && "$L" prep --no-agent-context ) | grep -q "^STOP=yes"'

# ---- dirty-only changes: never STOP, take the incremental path ----
printf 'export const page = 2;\n' > "$R2/web/app.ts"
( cd "$R2" && "$L" prep --no-agent-context ) > "$T/q3" 2>&1; rc=$?
ok "dirty-only: no STOP, DIRTY=yes, incremental over the uncommitted file" '[ $rc -eq 0 ] && ! grep -q "^STOP=" "$T/q3" && grep -q "^DIRTY=yes" "$T/q3" && [ "$(kv INCREMENTAL "$T/q3")" = yes ] && grep -qx "web/app.ts" "$KB2/ckb.draft.d/.changed"'
ok "dirty-only: an uncited changed file inside a scope needs no fallback" '! grep -q "^INCREMENTAL_FALLBACK=" "$T/q3" && ! kv SCOPES "$T/q3" | jq -e "map(.name) | index(\"inventory\")" >/dev/null'
( cd "$R2" && FAKE_FRESH=1 "$PL" prep --no-agent-context ) > "$T/q4" 2>&1; rc=$?
ok "fresh but dirty (stubbed freshness): no STOP, INCREMENTAL=yes" '[ $rc -eq 0 ] && grep -q "^FRESHNESS=fresh" "$T/q4" && ! grep -q "^STOP=" "$T/q4" && [ "$(kv INCREMENTAL "$T/q4")" = yes ] && grep -qx "web/app.ts" "$KB2/ckb.draft.d/.changed"'
printf 'export const page = 1;\n' > "$R2/web/app.ts"
( cd "$R2" && FAKE_FRESH=1 "$PL" prep --no-agent-context ) > "$T/q5" 2>&1; rc=$?
ok "fresh and clean (stubbed freshness): STOP=yes" '[ $rc -eq 0 ] && grep -q "^STOP=yes" "$T/q5"'

# ---- a cited changed file outside every scope: carry drops its entity, so every scope is scouted ----
printf 'module.exports = function fmt(x) { return "" + x; };\n' > "$R2/vendor/lib.js"
( cd "$R2" && "$L" prep --no-agent-context ) > "$T/q6" 2>&1; rc=$?
ALL2="$(kv SCOPES "$T/q1" | jq -c 'map(.name) | sort')"
ok "cited changed file outside any scope: INCREMENTAL_FALLBACK, every scope scouted" '[ $rc -eq 0 ] && [ "$(kv INCREMENTAL "$T/q6")" = yes ] && grep -q "^INCREMENTAL_FALLBACK=1 " "$T/q6" && [ "$(kv SCOPES "$T/q6" | jq -c "map(.name) | sort")" = "$ALL2" ]'
ok "cited changed file outside any scope: its entity was not carried"  '! jq -e "[.entities[][] | .id] | index(\"src.fmt\")" "$KB2/ckb.draft.d/_prior.json" >/dev/null'
printf 'module.exports = function fmt(x) { return String(x); };\n' > "$R2/vendor/lib.js"

# ---- URL mode (stubbed clone over file://): the clone is destroyed exactly once on every failing exit ----
R3="$T/remote/shop3"; mkdir -p "$R3/src"; git -C "$R3" init -q -b main
printf '{"name": "shop3"}\n' > "$R3/package.json"; printf 'export const a = 1;\n' > "$R3/src/a.ts"
git -C "$R3" add -A && git -C "$R3" -c user.email=t@t -c user.name=t commit -qm i
export FAKE_REMOTE="$R3"; mkdir -p "$T/urlwork"; U="https://example.invalid/shop3.git"
: > "$DESTROY_LOG"
( cd "$T/urlwork" && FAIL_KBQ_INVENTORY=1 "$PL" prep --no-agent-context "$U" ) > "$T/u1" 2>&1; rc=$?
ok "URL prep failing after the clone (set -e exit): non-zero, clone destroyed exactly once" '[ $rc -ne 0 ] && [ "$(wc -l < "$DESTROY_LOG" | tr -d " ")" = 1 ] && [ "$(grep -c "^DESTROYED=" "$T/u1")" = 1 ] && [ "$(jobs_left)" = 0 ]'
: > "$DESTROY_LOG"
( cd "$T/urlwork" && FAKE_FRESH=1 "$PL" prep --no-agent-context "$U" ) > "$T/u2" 2>&1; rc=$?
ok "URL prep STOP: clone destroyed exactly once"            '[ $rc -eq 0 ] && grep -q "^STOP=yes" "$T/u2" && [ "$(wc -l < "$DESTROY_LOG" | tr -d " ")" = 1 ] && [ "$(grep -c "^DESTROYED=" "$T/u2")" = 1 ] && [ "$(jobs_left)" = 0 ]'
: > "$DESTROY_LOG"
( cd "$T/urlwork" && "$PL" prep --no-agent-context "$U" ) > "$T/u3" 2>&1; rc=$?
J3="$(kv JOB_DIR "$T/u3")"; KB3="$(kv KB_DIR "$T/u3")"
ok "URL prep success: the clone survives for the scouts"    '[ $rc -eq 0 ] && [ -d "$J3" ] && [ -d "$(kv CLONE_DIR "$T/u3")" ] && [ ! -s "$DESTROY_LOG" ] && ! grep -q "^DESTROYED=" "$T/u3"'
mv "$KB3/ckb.draft.d" "$T/draft-real"; ln -s "$T/draft-real" "$KB3/ckb.draft.d"
( cd "$T/urlwork" && "$PL" finish "$(kv CLONE_DIR "$T/u3")" "$KB3" --fix 'x.y=inferred' --mode url --url "$U" --branch main --job-dir "$J3" ) > "$T/u4" 2>&1; rc=$?
ok "URL finish dying in safe_draft: exit 2, clone destroyed exactly once" '[ $rc -eq 2 ] && grep -q "REFUSED" "$T/u4" && [ "$(wc -l < "$DESTROY_LOG" | tr -d " ")" = 1 ] && [ "$(grep -c "^DESTROYED=" "$T/u4")" = 1 ] && [ ! -e "$J3" ]'

echo "lite-orchestrator: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
