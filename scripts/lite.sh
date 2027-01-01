#!/usr/bin/env bash
# lite.sh — deterministic half of /kb-lite (and /kb --lite): folds the orchestrator's many one-script turns into two calls,
# so the model spends its turns only on scouting, the claim audit and the report.
# Usage:
#   lite.sh prep [--force] [--fresh] [--no-agent-context] [<repo-url> [branch]] [focus...]
#       resolve (clone in URL mode) -> telemetry notice -> CLAUDE.md seed (local) -> freshness -> checkpoint begin -> inventory
#       -> incremental change list + carry-forward (when a prior ckb.json exists) -> ONE compact KEY=VALUE block.
#   lite.sh finish <repo_root> <kb_dir> [--started-at ISO] [--audit S/T] [--scouts N] [--retries N]
#                  [--fix <id>=inferred | --fix <id>=line:<N>]... [--mode url --url U --branch B --job-dir D]
#       claim-audit fixes -> checkpoint marks -> finalize (lite) -> violations on failure -> intent proposal -> top gaps
#       -> URL-mode clone destroy (always, whatever the status). --fix applies an auditor verdict to the fragment entity with
#       that local id: `inferred` downgrades an unsupported claim, `line:N` moves a wrong-line citation (first provenance entry).
# Calls only this plugin's scripts, read-only git and jq. Writes only <marked KB dir>/ckb.draft.d/.changed, .priority and (--fix) the fragments
# (plugin scripts are pre-approved by the guard, so every written path is checked: marked dir, no symlinks, fixed names).
# Exit: 0 ok (prep also when STOP=yes) · 1 finish did not reach STATUS=complete · 2 usage · other: the failing script's exit.
# bash 3.2+, jq 1.6+.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd -P)"
S="$HERE"
die(){ code="$1"; shift; printf '%s\n' "$@" >&2; exit "$code"; }
command -v jq >/dev/null 2>&1 || die 2 "lite: jq is required"
EX=(':(exclude).ckb' ':(exclude)CLAUDE.md' ':(exclude)AGENTS.md')
kv(){ printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }   # value of KEY among space-separated KEY=VALUE words
kvl(){ printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -1; }                  # value of a whole KEY=VALUE line (paths may hold spaces)
pass(){ printf '%s\n' "$1" | grep -E "^($2)=" || true; }                   # passthrough of selected lines
safe_draft(){ # $1 kb dir -> ckb.draft.d path, refusing anything but a real dir inside a marked KB dir
  local kb="$1" dd="$1/ckb.draft.d"
  [ -d "$kb" ] && [ ! -L "$kb" ] && [ -f "$kb/.ckb-output" ] || die 2 "lite: not a marked KB dir (REFUSED): $kb"
  [ -d "$dd" ] && [ ! -L "$dd" ] || die 2 "lite: missing or symlinked $dd (REFUSED)"
  printf '%s\n' "$dd"
}
# URL-mode clone: script-global so an EXIT trap fired from inside prep/finish still sees it; destroyed at most once
JOB=""; JOB_DESTROYED=0
destroy_job(){
  [ -n "$JOB" ] && [ "$JOB_DESTROYED" = 0 ] || return 0
  JOB_DESTROYED=1
  "$S/clone.sh" destroy "$JOB" 2>&1 | grep -E '^DESTROYED=' || echo "DESTROYED=failed (remove $JOB by hand)"
  return 0
}
write_list(){ # $1 target file (fixed name inside ckb.draft.d), stdin lines
  [ ! -L "$1" ] || die 2 "lite: refusing to write through a symlink: $1"
  cat > "$1.tmp.$$" && mv -f "$1.tmp.$$" "$1"
}

prep(){
  local force=0 fresh=0 noctx=0 url="" branch="" focus="" mode=local
  while [ $# -gt 0 ]; do
    case "$1" in --force) force=1 ;; --fresh) fresh=1 ;; --no-agent-context) noctx=1 ;; --lite) ;; *) break ;; esac; shift
  done
  if [ $# -gt 0 ] && printf '%s' "$1" | grep -qE '^(https?|ssh|git)://|^[A-Za-z0-9._-]+@[A-Za-z0-9.-]+:'; then
    mode=url; url="$1"; shift
    if [ $# -gt 0 ]; then case "$1" in *" "*) ;; *) branch="$1"; shift ;; esac; fi
  fi
  focus="$*"
  local started clone="" name="" repo_url="" out rc root kb hint
  started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  fail(){ # $1 script label, $2 exit code, $3 message; destroys the clone in URL mode
    printf 'ERROR=%s exited %s\n%s\n' "$1" "$2" "$3"
    destroy_job
    exit "$2"
  }
  # ---- 1. target + KB dir ----
  if [ "$mode" = url ]; then
    if [ -n "$branch" ]; then out="$("$S/clone.sh" clone "$url" "$branch" 2>&1)" && rc=0 || rc=$?
    else out="$("$S/clone.sh" clone "$url" 2>&1)" && rc=0 || rc=$?; fi
    [ "$rc" = 0 ] || fail clone.sh "$rc" "$out"
    JOB="$(kvl JOB_DIR "$out")"; clone="$(kvl CLONE_DIR "$out")"; name="$(kvl NAME "$out")"
    trap destroy_job EXIT   # any exit before the final block (set -e included) destroys the clone; disarmed once it is printed
    branch="$(kvl BRANCH "$out")"; repo_url="$(kvl REPO_URL "$out")"
    out="$("$S/resolve-kb.sh" "$clone" --url-mode --name "$name" 2>&1)" && rc=0 || rc=$?
  else
    out="$("$S/resolve-kb.sh" . 2>&1)" && rc=0 || rc=$?
  fi
  [ "$rc" = 0 ] || fail resolve-kb.sh "$rc" "$out"
  root="$(kvl REPO_ROOT "$out")"; kb="$(kvl KB_DIR "$out")"; hint="$(kvl ADD_DIR_HINT "$out")"
  local passthru; passthru="$(pass "$out" 'MIGRATED|ADOPTED')"
  # ---- 2. telemetry notice, 2b. first-run CLAUDE.md seed (local only) ----
  passthru="$passthru
$("$S/telemetry.sh" notice 2>/dev/null | grep -E '^TELEMETRY_NOTICE=' || true)"
  if [ "$mode" = local ] && [ "$noctx" = 0 ]; then
    out="$("$S/agent-context.sh" "$root" --seed 2>&1)" && rc=0 || rc=$?
    if [ "$rc" = 0 ]; then passthru="$passthru
$(pass "$out" 'SEED|SEED_PATH|NEXT')"
    else passthru="$passthru
SEED=skipped:error($(printf '%s' "$out" | tail -1 | tr -d '\n' | cut -c1-160))"; fi
  fi
  # ---- 3. freshness ----
  local fr fstate analysed dirty=no
  if [ "$mode" = url ]; then
    fr="$("$S/freshness.sh" --profile lite --shallow "$clone" 2>&1)" && rc=0 || rc=$?
    if [ "$(kv FRESHNESS "$fr")" = unknown ] && printf '%s' "$fr" | grep -q 'REASON=need-commit'; then
      analysed="$(kv ANALYSED "$fr")"
      if "$S/clone.sh" fetch-commit "$JOB" "$analysed" >/dev/null 2>&1; then
        fr="$("$S/freshness.sh" --profile lite --shallow "$clone" 2>&1)" && rc=0 || rc=$?
      fi
    fi
  else
    fr="$("$S/freshness.sh" --profile lite "$root" 2>&1)" && rc=0 || rc=$?
  fi
  [ "$rc" = 2 ] && fail freshness.sh "$rc" "$fr"
  fr="$(printf '%s\n' "$fr" | grep -E '^FRESHNESS=' | head -1)"
  fstate="$(kv FRESHNESS "$fr")"; analysed="$(kv ANALYSED "$fr")"
  # same excludes as freshness.sh's dirty check, so OS junk files alone never count as uncommitted work
  if [ "$mode" = local ] && [ -n "$(git -C "$root" status --porcelain -- . "${EX[@]}" ':(exclude,glob)**/.DS_Store' ':(exclude,glob)**/Thumbs.db' ':(exclude,glob)**/desktop.ini' 2>/dev/null | head -1)" ]; then dirty=yes; fi
  # a dirty tree is never STOP: the incremental path below covers uncommitted and untracked files
  if [ "$fstate" = fresh ] && [ "$force" = 0 ] && [ "$dirty" = no ]; then
    printf 'MODE=%s\nREPO_ROOT=%s\nKB_DIR=%s\n' "$mode" "$root" "$kb"
    [ "$mode" = url ] && printf 'REPO_URL=%s\nBRANCH=%s\n' "$repo_url" "$branch"
    printf '%s\nSTOP=yes\n' "$fr"
    printf '%s\n' "$passthru" | grep -v '^$' || true
    destroy_job
    exit 0
  fi
  # self-improvement: read the previous run's feedback before the permission probe overwrites manifest.json
  local focus_prev="[]" improve="[]"
  if [ -f "$kb/manifest.json" ]; then
    focus_prev="$(jq -c '.feedback.next_run_focus // [] | map(if type == "string" then . else (.path // empty) end) | map(select(type == "string"))' "$kb/manifest.json" 2>/dev/null || echo '[]')"
    improve="$(jq -c '.feedback.improve_candidates // [] | .[0:5]' "$kb/manifest.json" 2>/dev/null || echo '[]')"
  fi
  # ---- 4a. checkpoint ----
  local cpargs=(begin "$kb" "$root" --profile lite)
  [ "$fresh" = 1 ] && cpargs+=(--force)
  [ -n "$focus" ] && cpargs+=(--focus "$focus")
  out="$("$S/checkpoint.sh" "${cpargs[@]}" 2>&1)" && rc=0 || rc=$?
  [ "$rc" = 0 ] || fail checkpoint.sh "$rc" "$out"
  local resume; resume="$(printf '%s\n' "$out" | grep -E '^RESUME=' | head -1 | sed -E 's/ KEY=[0-9a-f]+//')"
  local dd; dd="$(safe_draft "$kb")"
  # ---- 5. inventory (skipped when this run's checkpoint already has it) ----
  local st inv_done
  st="$("$S/checkpoint.sh" status "$kb" 2>&1)" || fail checkpoint.sh 2 "$st"
  inv_done="$(printf '%s\n' "$st" | head -1 | jq -r '.inventory // false' 2>/dev/null || echo false)"
  if [ "$inv_done" != true ]; then
    out="$("$S/inventory.sh" "$root" --max-scopes 2 --out "$dd/.inventory.json" 2>&1)" && rc=0 || rc=$?
    [ "$rc" = 0 ] || fail inventory.sh "$rc" "$out"
    st="$("$S/checkpoint.sh" status "$kb" 2>&1)" || fail checkpoint.sh 2 "$st"
  fi
  local stj inv="$dd/.inventory.json" scopes_full digest
  stj="$(printf '%s\n' "$st" | head -1)"
  scopes_full="$(jq -c --arg mode scopes --arg scope "" --argjson maxscopes 7 -f "$S/inventory-digest.jq" "$inv")"
  digest="$("$S/kbq.sh" inventory "$kb")"
  # ---- incremental: changed files, carry-forward, touched scopes only ----
  local incremental=no carry="" changed_json="null" mech=true touched_json="null"
  if [ "$mode" = local ] && [ "$force" = 0 ] && [ "$fresh" = 0 ] && [ -f "$kb/ckb.json" ] \
     && { [ "$fstate" = stale ] || { [ "$fstate" = fresh ] && [ "$dirty" = yes ]; }; } && [ -n "$analysed" ] && [ "$analysed" != none ] && git -C "$root" cat-file -e "$analysed^{commit}" 2>/dev/null; then
    # kb.md step 3's diff, widened to the working tree and untracked files: scouts read the working tree, so dirty files count too
    { git -C "$root" diff --name-only "$analysed" -- . "${EX[@]}"; git -C "$root" ls-files -o --exclude-standard -- . "${EX[@]}"; } \
      | awk 'length' | sort -u | write_list "$dd/.changed"
    if [ -x "$S/carry.sh" ]; then
      out="$("$S/carry.sh" "$kb" "$dd/.changed" 2>&1)" && rc=0 || rc=$?
      if [ "$rc" = 0 ]; then
        incremental=yes; carry="$(printf '%s\n' "$out" | grep -E '^[A-Z_]+=' | head -5)"
        changed_json="$(jq -Rn '[inputs | select(length > 0)]' < "$dd/.changed")"
        # a changed file belongs to its deepest area (same rule as inventory-digest.jq area_of); a scope is touched when it owns one
        touched_json="$(jq -c --argjson ch "$changed_json" --argjson sc "$scopes_full" '
          .areas as $A
          | def area_of($p): ([$A[] | select(.path != "." and (.path as $q | $p | startswith($q + "/")))] | max_by(.path | length)) // ([$A[] | select(.path == ".")] | first);
          [$ch[] | area_of(.) | .area? // empty] | unique as $hit
          | [$sc[] | select([.areas[] as $a | $hit | index($a)] | any(. != null)) | .scope]' "$inv")"
        mech="$(jq -r --argjson ch "$changed_json" '
          ([("manifests","lockfiles","iac","ci","api_specs","migrations","config") as $b | ((.buckets[$b] // []) - (.sniffed[$b] // []))[]]) as $m
          | any($ch[]; . as $f | $m | index($f) != null)' "$inv")"
        # carry dropped every entity citing a changed file; one the touched scopes (or the inventory scout) cannot re-extract
        # would be lost, so a cited, still-present changed file outside them falls back to scouting every scope
        local prior="$kb/ckb.json" cited="" f uncovered=0
        [ -f "$dd/.prior.json" ] && prior="$dd/.prior.json"
        cited="$(jq -r --argjson ch "$changed_json" '
          ([.. | objects | .provenance? | arrays | .[] | objects | .path? | strings | sub("^(\\./)+"; "")] | map({key: ., value: true}) | from_entries) as $c
          | $ch[] | sub("^(\\./)+"; "") | select($c[.] == true)' "$prior" 2>/dev/null || true)"
        if [ -n "$cited" ]; then
          uncovered="$(printf '%s\n' "$cited" | while IFS= read -r f; do if [ -n "$f" ] && [ -e "$root/$f" ]; then printf '%s\n' "$f"; fi; done \
            | jq -Rn --argjson sc "$scopes_full" --argjson touched "$touched_json" --slurpfile inv "$inv" '
                $inv[0] as $I | $I.areas as $A
                # strict owner: "." holds root-level files only (what its scout reads), so a deeper file under no area has none
                | def owner($p): ([$A[] | select(.path != "." and (.path as $q | $p | startswith($q + "/")))] | max_by(.path | length))
                    // (if ($p | contains("/")) then null else ([$A[] | select(.path == ".")] | first) end);
                ([("manifests","lockfiles","iac","ci","api_specs","migrations","config") as $b | ((($I.buckets[$b] // []) - ($I.sniffed[$b] // [])))[]]) as $m
                | ([$sc[] | select(.scope as $s | $touched | index($s) != null) | .areas[]]) as $owned
                | [inputs | select(length > 0) | select(. as $f | $m | index($f) == null)
                   | (owner(.) | .area? // null) as $a | select($a == null or ($owned | index($a)) == null)] | length' || echo unknown)"   # unsure -> scout all
        fi
        if [ "${uncovered:-0}" != 0 ]; then
          touched_json="null"; mech=true
          carry="$carry
INCREMENTAL_FALLBACK=$uncovered cited changed file(s) outside any scope; scouting every scope"
        fi
      else
        carry="CARRY=failed($(printf '%s' "$out" | tail -1 | tr -d '\n' | cut -c1-160)); scouting every scope"
      fi
    else
      carry="CARRY=unavailable; scouting every scope"
    fi
  fi
  # priority list for the scouts: changed files first, then last run's feedback.next_run_focus
  { [ -f "$dd/.changed" ] && cat "$dd/.changed"; printf '%s' "$focus_prev" | jq -r '.[]'; } 2>/dev/null \
    | awk 'length && !seen[$0]++' | write_list "$dd/.priority"
  local npri; npri="$(awk 'END{print NR}' "$dd/.priority")"
  # ---- pending scouts with their agent and model ----
  local ckm; ckm="$(printenv CKB_MODEL 2>/dev/null || true)"
  local scouts
  scouts="$(jq -c --argjson st "$stj" --argjson dg "$digest" --argjson touched "$touched_json" --argjson mech "$mech" --arg ckm "$ckm" -n '
    ($st.scopes.pending // []) as $p
    | ($dg.scopes // [] | map({key: .scope, value: .model_hint}) | from_entries) as $hint
    | [$p[] | . as $n | select(if $touched == null then true elif $n == "inventory" then $mech else ($touched | index($n)) != null end)
       | if . == "inventory" then {name: ., agent: "scout-inventory", model: (if $ckm == "opus" then "opus" else "haiku" end)}
         else {name: ., agent: "scout-lite", model: (if $ckm == "opus" then "opus" else ($hint[.] // "sonnet") end)} end]')"
  # PENDING as the orchestrator must act on it: no doc entries in lite, untouched scopes are carried forward
  local pend_out
  pend_out="$(jq -r --argjson s "$scouts" --argjson st "$stj" -n '[($s[] | "scout:" + .name), (if $st.audit == null then "audit" else empty end)] | if length == 0 then "none" else join(",") end')"
  # ---- ONE compact block ----
  printf 'MODE=%s\nREPO_ROOT=%s\nKB_DIR=%s\nADD_DIR_HINT=%s\n' "$mode" "$root" "$kb" "$hint"
  [ "$mode" = url ] && printf 'JOB_DIR=%s\nCLONE_DIR=%s\nREPO_URL=%s\nBRANCH=%s\n' "$JOB" "$clone" "$repo_url" "$branch"
  printf '%s\n' "${fr:-FRESHNESS=none}"
  [ "$dirty" = yes ] && echo "DIRTY=yes (the KB will describe uncommitted work)"
  printf '%s\nINCREMENTAL=%s\n' "$resume" "$incremental"
  [ -n "$carry" ] && printf '%s\n' "$carry"
  printf 'PENDING=%s\nSCOPES=%s\nPRIORITY_FILE=%s\nPRIORITY_COUNT=%s\n' "$pend_out" "$scouts" "$dd/.priority" "$npri"
  [ "$improve" != "[]" ] && printf 'IMPROVE_CANDIDATES=%s\n' "$improve"
  [ -n "$focus" ] && printf 'FOCUS=%s\n' "$focus"
  printf 'INVENTORY=%s\nCKB_MODEL=%s\nSTARTED_AT=%s\n' "$(printf '%s' "$digest" | jq -c '{files: .files_total, languages: [.languages[]? | .name // .][0:3]}')" "${ckm:-default}" "$started"
  printf '%s\n' "$passthru" | grep -v '^$' || true
  trap - EXIT   # success: the clone must survive for the scouts; finish destroys it
}

finish(){
  local usage="usage: lite.sh finish <repo_root> <kb_dir> [--started-at ISO] [--audit S/T] [--scouts N] [--retries N] [--fix <id>=inferred|line:N]... [--mode url --url U --branch B --job-dir D]"
  [ $# -ge 2 ] || die 2 "$usage"
  local root="$1" kb="$2"; shift 2
  local started="" audit="" scouts="" retries="" mode=local url="" branch="" fixes="[]" f err=""
  while [ $# -gt 0 ]; do   # collect every argument first, so a usage error in URL mode still destroys the clone
    if [ $# -lt 2 ]; then err="$1 needs a value"; break; fi
    case "$1" in
      --started-at) started="$2" ;; --audit) audit="$2" ;; --scouts) scouts="$2" ;; --retries) retries="$2" ;;
      --mode) mode="$2" ;; --url) url="$2" ;; --branch) branch="$2" ;; --job-dir) JOB="$2" ;;
      --fix) if printf '%s' "$2" | grep -qE '^[^=[:space:]]+=(inferred|line:[1-9][0-9]*)$'; then
               fixes="$(printf '%s' "$fixes" | jq -c --arg id "${2%=*}" --arg v "${2##*=}" '. + [{id: $id, v: $v}]')"
             else err="--fix must be <id>=inferred or <id>=line:<N>: $2"; fi ;;
      *) err="unknown option: $1" ;;
    esac; shift 2
  done
  local out rc status attempt
  cleanup(){ destroy_job; }
  trap destroy_job EXIT   # every exit, set -e included (e.g. safe_draft refusing inside $(...)), destroys a given clone once
  case "$mode" in local|url) ;; *) err="--mode must be local or url" ;; esac
  [ "$mode" = url ] && [ -z "$JOB" ] && err="--mode url needs --job-dir (the clone is always destroyed)"
  [ -z "$audit" ] || printf '%s' "$audit" | grep -qE '^[0-9]+/[0-9]+$' || err="--audit must be <supported>/<audited>"
  [ -d "$root" ] && [ -d "$kb" ] && [ -f "$kb/.ckb-output" ] && [ ! -L "$kb" ] || err="${err:-not a repo root and marked KB dir (REFUSED): $root $kb}"
  if [ -n "$err" ]; then cleanup; die 2 "lite: $err" "$usage"; fi
  if [ "$fixes" != "[]" ] && [ -d "$kb/ckb.draft.d" ]; then   # auditor verdicts -> fragments (one jq pass per fragment)
    local dd n=0; dd="$(safe_draft "$kb")"
    for f in "$dd"/*.json; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      jq -e --argjson fx "$fixes" '[(.entities // {})[][]? | .id? | tostring] | any(. as $i | $fx | map(.id) | index($i) != null)' "$f" >/dev/null 2>&1 || continue
      jq --argjson fx "$fixes" '
        ($fx | map({key: .id, value: .v}) | from_entries) as $m
        | .entities |= with_entries(.value |= map(if (type == "object") and ($m[(.id // "") | tostring] != null) then
              ($m[.id | tostring]) as $v
              | (if $v == "inferred" then .confidence = "inferred"
                 else .provenance |= (if (type == "array") and length > 0 then .[0].line = ($v | ltrimstr("line:") | tonumber) else . end) end)
            else . end))' "$f" > "$f.tmp.$$" && mv -f "$f.tmp.$$" "$f" && n=$((n + 1))
    done
    echo "FIXED=$(printf '%s' "$fixes" | jq length) ids in $n fragment(s)"
  fi
  if [ -n "$audit" ]; then
    out="$("$S/checkpoint.sh" mark "$kb" audit "$audit" 2>&1)" || { printf 'ERROR=checkpoint.sh\n%s\n' "$out"; cleanup; exit 2; }
  else # resumed run whose audit was already recorded
    audit="$("$S/checkpoint.sh" status "$kb" 2>/dev/null | head -1 | jq -r '.audit // empty' 2>/dev/null || true)"
  fi
  out="$("$S/checkpoint.sh" mark "$kb" finalize 2>&1)" || { printf 'ERROR=checkpoint.sh\n%s\n' "$out"; cleanup; exit 2; }
  attempt="$(printf '%s' "$out" | sed -n 's/.*attempts=\([0-9]*\).*/\1/p')"
  local fa=("$root" "$kb" --profile lite --writers 0 --attempt "${attempt:-1}")
  [ -n "$started" ] && fa+=(--started-at "$started"); [ -n "$audit" ] && fa+=(--audit "$audit")
  [ -n "$scouts" ] && fa+=(--scouts "$scouts"); [ -n "$retries" ] && fa+=(--retries "$retries")
  [ -f "$kb/ckb.draft.d/.inventory.json" ] && fa+=(--inventory "$kb/ckb.draft.d/.inventory.json")
  [ "$mode" = url ] && fa+=(--mode url --url "$url" --branch "$branch")
  out="$("$S/finalize.sh" "${fa[@]}" 2>&1)" && rc=0 || rc=$?
  status="$(printf '%s\n' "$out" | sed -n 's/^STATUS=\([a-z]*\).*/\1/p' | tail -1)"
  printf '%s\n' "$out" | grep -E '^STATUS=' | tail -1 || printf 'STATUS=error (finalize exited %s)\n%s\n' "$rc" "$(printf '%s\n' "$out" | tail -5)"
  pass "$out" 'TELEMETRY_NOTICE|COMMIT_HINT'
  if [ "$status" != complete ]; then
    echo "VIOLATIONS:"
    "$S/kbq.sh" status "$kb" 2>&1 | head -25 || true
  else
    "$S/intent.sh" --propose "$kb" 2>&1 | grep -E '^INTENT_PROPOSED=' || echo "INTENT_PROPOSED=failed"
    [ -f "$kb/PRODUCT.md" ] && echo "PRODUCT=$kb/PRODUCT.md"
    local gaps; gaps="$("$S/kbq.sh" view "$kb" product 2>/dev/null | jq -r '[.gaps // [] | .[] | select(type == "string")][0:5][] | "  gap: " + .' 2>/dev/null || true)"
    if [ -n "$gaps" ]; then echo "TOP_GAPS:"; printf '%s\n' "$gaps"; else echo "TOP_GAPS=none"; fi
  fi
  [ "$mode" = url ] && cleanup
  [ "$status" = complete ] || exit 1
}

case "${1:-}" in
  prep) shift; prep "$@" ;;
  finish) shift; finish "$@" ;;
  *) die 2 "usage: lite.sh prep [--force] [--fresh] [--no-agent-context] [<repo-url> [branch]] [focus...] | lite.sh finish <repo_root> <kb_dir> [opts]" ;;
esac
