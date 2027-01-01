#!/usr/bin/env bash
# finalize.sh — build ckb.json + manifest.json from the model-written draft, then validate.
# Usage: finalize.sh <repo_root> <kb_dir> [--profile lite|full (env CKB_PROFILE; lite skips the 8-doc lint/parity)] [--mode local|url] [--url URL] [--branch BRANCH] [--started-at ISO] [--audit S/T]
#        [--inventory FILE] [--attempt N] [--scouts N] [--writers N] [--retries N]
# --inventory reuses the orchestrator's full inventory (the repo is read-only for the run) instead of walking the tree again.
# --attempt/--scouts/--writers/--retries are recorded in manifest.perf and the LOCAL run record only (never sent upstream).
# Reads <kb_dir>/ckb.draft.json; writes <kb_dir>/ckb.json and <kb_dir>/manifest.json; removes the draft on success.
# Exit: 0 complete · 1 invalid/incomplete/unverified (draft kept; a previous valid ckb.json is never overwritten by an invalid one) · 2 usage/precondition.
# Status: complete only when BOTH schema (uvx) and semantic checks pass; schema skipped => unverified.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
DOCS="00-overview.md 01-technical-architecture.md 02-functional-workflows.md 03-business-rules.md 04-system-context-and-gaps.md 05-operations.md 06-security-and-data.md 07-decisions.md"
die(){ code="$1"; shift; printf '%s\n' "$@" >&2; exit "$code"; }
# per-phase wall time (ms) so a slow run is attributable without re-running it; recorded in manifest.perf
now_ms(){ perl -MTime::HiRes=time -e 'printf "%d", time*1000' 2>/dev/null || echo $(( $(date +%s) * 1000 )); }
PH_T0="$(now_ms)"; PH_START="$PH_T0"; PHASES=""
phase(){ local t; t="$(now_ms)"; PHASES="$PHASES$1=$((t - PH_T0)) "; PH_T0="$t"; }
repo="${1:-}"; kb="${2:-}"; shift 2 2>/dev/null || die 2 "usage: finalize.sh <repo_root> <kb_dir> [opts]"
profile="${CKB_PROFILE:-full}"; mode=local; url=""; branch=""; started=""; audit=""; inv_in=""; attempt=1; n_scouts=""; n_writers=""; n_retries=""
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) mode="$2"; shift ;; --url) url="$2"; shift ;; --branch) branch="$2"; shift ;; --started-at) started="$2"; shift ;;
    --profile) profile="$2"; shift ;;
    --audit) audit="$2"; shift ;;   # "<supported>/<total>" from the claim audit
    --inventory) inv_in="$2"; shift ;; --attempt) attempt="$2"; shift ;;
    --scouts) n_scouts="$2"; shift ;; --writers) n_writers="$2"; shift ;; --retries) n_retries="$2"; shift ;;
    *) die 2 "unknown option: $1" ;;
  esac; shift
done
case "$profile" in lite|full) ;; *) die 2 "--profile must be lite or full" ;; esac
[ -d "$repo" ] || die 2 "repo_root not a dir: $repo"
prev_manifest="$(mktemp)"; [ -f "$kb/manifest.json" ] && jq -e '.feedback' "$kb/manifest.json" >/dev/null 2>&1 && cp "$kb/manifest.json" "$prev_manifest" || echo '{}' > "$prev_manifest"
[ -f "$kb/.ckb-output" ] || die 2 "REFUSED: '$kb' is not a CKB output dir (no .ckb-output marker; run resolve-kb.sh first)"
draft="$kb/ckb.draft.json"
# large repos: scouts write one fragment per area/collection into ckb.draft.d/. When fragments exist they are the ONLY
# source (a stale merged ckb.draft.json from a failed run must never override corrected fragments).
if [ -d "$kb/ckb.draft.d" ] && ls "$kb"/ckb.draft.d/*.json >/dev/null 2>&1; then
  for f in "$kb"/ckb.draft.d/*.json; do jq -e . "$f" >/dev/null 2>&1 || die 1 "draft fragment is not valid JSON: $f"; done
  cat "$kb"/ckb.draft.d/*.json | jq -s '
    # a scout that put its collections at the top level instead of under .entities still counts (they were silently lost)
    ["components","interfaces","dependencies","datastores","business_rules","workflows","artifacts","services","config_keys",
     "external_services","api_specs","commands","invariants","capabilities","features"] as $C
    | reduce .[] as $x ({entities: {}, relations: [], repo_profile: {}};
      ((($x.entities // {}) | to_entries) + ($x | to_entries | map(select((.key | IN($C[])) and (.value | type) == "array")))) as $ents
      | .entities = (reduce $ents[] as $kv (.entities; .[$kv.key] = ((.[$kv.key] // []) + ($kv.value // []))))
      | .relations += ($x.relations // [])
      | .repo_profile = (.repo_profile + ($x.repo_profile // {})))' > "$kb/ckb.draft.json.merged" \
    && mv -f "$kb/ckb.draft.json.merged" "$draft"
fi
[ -f "$draft" ] || die 2 "missing draft: $draft (or $kb/ckb.draft.d/*.json)"
jq -e . "$draft" >/dev/null 2>&1 || die 1 "draft is not valid JSON: $draft"
phase merge
# CKB v0.3 commands are derived from the manifests (scripts/commands.sh), never written by the model; a draft that already carries
# commands (an orchestrator fix) is left alone. Failure is non-fatal: the artifact is valid without commands.
if [ "$(jq '(.entities.commands // []) | length' "$draft")" = 0 ] && [ -x "$ROOT/scripts/commands.sh" ]; then
  cmdf="$(mktemp)"; inv_arg=""; [ -n "$inv_in" ] && [ -f "$inv_in" ] && jq -e '(.buckets | type) == "object"' "$inv_in" >/dev/null 2>&1 && inv_arg="$inv_in"
  if "$ROOT/scripts/commands.sh" "$repo" $inv_arg > "$cmdf" 2>/dev/null && jq -e '.entities.commands | length > 0' "$cmdf" >/dev/null 2>&1; then
    jq --slurpfile c "$cmdf" '.entities.commands = $c[0].entities.commands' "$draft" > "$draft.tmp" && mv -f "$draft.tmp" "$draft"
  fi
  rm -f "$cmdf"
fi
phase commands

git -C "$repo" rev-parse HEAD >/dev/null 2>&1 || die 2 "REFUSED: '$repo' is not a git work tree with a commit; CKB requires commit_sha."
sha="$(git -C "$repo" rev-parse HEAD)"
# branch: symbolic ref, else CI-provided ref, else a name for the detached commit, else HEAD (warned)
[ -n "$branch" ] || branch="$(git -C "$repo" symbolic-ref --short -q HEAD || true)"
[ -n "$branch" ] || branch="${GITHUB_HEAD_REF:-${GITHUB_REF_NAME:-${CI_COMMIT_REF_NAME:-}}}"
[ -n "$branch" ] || branch="$(git -C "$repo" describe --tags --exact-match HEAD 2>/dev/null || git -C "$repo" name-rev --name-only --no-undefined HEAD 2>/dev/null | sed -E 's#^remotes/[^/]+/##; s#[~^].*$##' || true)"
extra_warn=""; [ -n "$branch" ] || { branch=HEAD; extra_warn="detached HEAD: repo.branch recorded as HEAD"; }
if [ -z "$url" ]; then url="$(git -C "$repo" remote get-url origin 2>/dev/null || true)"; fi
[ -n "$url" ] || url="file://$(cd "$repo" && pwd -P)"
url="$(printf '%s' "$url" | sed -E 's#^([a-zA-Z][a-zA-Z0-9+.-]*://)[^/@]*@#\1#')"   # never persist userinfo/tokens
# canonical repo identity (CKB v0.3): https://<lowercase-host>/<path>, no .git, no port, no trailing slash; ssh/scp forms -> https
case "$url" in
  file://*) : ;;
  *) url="$(printf '%s' "$url" | sed -E 's#^[A-Za-z0-9._-]+@([^:/]+):#https://\1/#; s#^(ssh|git|git\+ssh|https?)://#https://#; s#^https://([^/@]*@)#https://#; s#^https://([^/:]+):[0-9]+/#https://\1/#; s#\.git/?$##; s#/+$##')"
     host="$(printf '%s' "$url" | sed -E 's#^https://([^/]+).*#\1#' | tr 'A-Z' 'a-z')"; url="https://$host/${url#https://*/}" ;;
esac
dirty=false; [ -n "$(git -C "$repo" status --porcelain -- . ':(exclude).ckb' ':(exclude)CLAUDE.md' ':(exclude)AGENTS.md' ':(exclude,glob)**/.DS_Store' ':(exclude,glob)**/Thumbs.db' ':(exclude,glob)**/desktop.ini' 2>/dev/null | head -1)" ] && dirty=true   # the KB itself never counts
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
gen_ver="$(jq -r .version "$ROOT/.claude-plugin/plugin.json")"
repo_obj="$(jq -nc --arg u "$url" --arg b "$branch" --arg s "$sha" --arg t "$now" '{url:$u, branch:$b, commit_sha:$s, generated_at:$t}')"
gen_obj="$(jq -nc --arg v "$gen_ver" '{name:"codebase-kb-engine", version:$v, product_name:"Codebase Knowledge Base Engine"}')"

# Secret redaction (the KB is committed): any secret-looking VALUE from the repo's env/key/config files that appears
# verbatim in the KB is replaced with [REDACTED] in every KB file. Values are never printed.
redacted=0
redact_values(){ git -C "$repo" ls-files -co --exclude-standard | grep -E '(^|/)\.env[^/]*$|(^|/)[^/]*(secret|credential|newrelic)[^/]*$|\.(pem|key|p12|pfx)$|(^|/)(application|config|settings)[^/]*\.(properties|ya?ml|json|ini|toml)$' \
  | while IFS= read -r f; do [ -f "$repo/$f" ] || continue
      grep -hoE '(pass(word)?|secret|token|key|credential|auth|private|license|dsn|conn)[A-Za-z0-9_.-]*[[:space:]]*[:=][[:space:]]*["'"'"']?[^"'"'"'[:space:],#}]{12,}' "$repo/$f" 2>/dev/null \
        | sed -E "s/^[^:=]*[:=][[:space:]]*[\"']?//"
      case "$f" in *.env*|*.pem|*.key|*.p12|*.pfx) grep -hoE '=[[:space:]]*["'"'"']?[^"'"'"'[:space:]#]{12,}' "$repo/$f" 2>/dev/null | sed -E "s/^=[[:space:]]*[\"']?//" ;; esac
      grep -hoE "['\"][A-Za-z0-9+/_=-]{24,}['\"]" "$repo/$f" 2>/dev/null | tr -d "'\""
    done | sort -u | grep -vE '^(true|false|null|https?://[^/]*/?|[a-z]+(\.[a-z]+)+)$'; }
# Citation verification input: line counts for every cited file that really exists in the repo (tracked or
# untracked-but-not-ignored), outside .ckb/. normalize.jq downgrades any claim whose citations don't resolve.
# Provenance paths count even without a line (the product chain coerces a missing line to 1).
rroot="$(cd "$repo" && pwd -P)"; aroot="$(cd "$repo" && pwd)"
roots="$(jq -nc --arg a "$rroot" --arg b "$aroot" --arg c "${repo%/}" '[$a, $b, $c] | unique')"
tmpd="$(mktemp -d)"; trap 'rm -rf "$tmpd"' EXIT
git -C "$repo" ls-files -co --exclude-standard > "$tmpd/files" 2>/dev/null
jq -r --argjson roots "$roots" '[(.. | objects | select(has("path") and has("line")) | .path), (.. | objects | .provenance? | (if type == "string" then [.] elif type == "array" then . else [] end) | .[]
    | if type == "string" then ((capture("^(?<p>.+?):[0-9]+(-[0-9]+)?$") | .p) // .) elif type == "object" then .path else empty end) | strings] | unique | .[]
  | . as $p | ([$roots[] | select($p | startswith(. + "/"))] | first) as $r | (if $r then $p[($r|length)+1:] else $p end) | sub("^(\\./)+"; "")' "$draft" \
  | grep -v -e '^/' -e '\.\.' -e '^\.ckb$' -e '^\.ckb/' | sort -u > "$tmpd/cited"
grep -Fxf "$tmpd/files" "$tmpd/cited" | while IFS= read -r f; do [ -f "$repo/$f" ] && printf '%s\t%s\n' "$f" "$(wc -l < "$repo/$f" | tr -d ' ')"; done \
  | jq -Rn '[inputs | split("\t") | {key: .[0], value: (.[1] | tonumber)}] | from_entries' > "$tmpd/lines.json"

# v0.4: intent (scripts/intent.sh, optional) wins over inferred by key. Lineage diffs against the per-run snapshot that
# checkpoint.sh begin took of the KB before this run (ckb.draft.d/.prior.json), never against ckb.json itself: a retried
# finalize would otherwise diff against its own earlier attempt. No snapshot -> no lineage.
# prior and lines go in by FILE (--slurpfile): a large artifact as --argjson overflows the argument list (E2BIG).
intent='{}'; if [ -x "$ROOT/scripts/intent.sh" ]; then intent="$("$ROOT/scripts/intent.sh" "$repo" 2>/dev/null)"; printf '%s' "$intent" | jq -e 'type == "object"' >/dev/null 2>&1 || intent='{}'; fi
priorf=/dev/null; snap="$kb/ckb.draft.d/.prior.json"
[ -f "$snap" ] && [ ! -L "$snap" ] && [ ! -L "$kb/ckb.draft.d" ] && jq -e 'type == "object"' "$snap" >/dev/null 2>&1 && priorf="$snap"
out="$(jq -c --argjson repo "$repo_obj" --argjson generator "$gen_obj" --argjson roots "$roots" --slurpfile linesf "$tmpd/lines.json" \
        --argjson intent "$intent" --slurpfile priorf "$priorf" --arg profile "$profile" \
        -L "$ROOT/spec/v0.4" -f "$ROOT/scripts/normalize.jq" "$draft")" \
  || die 1 "normalize failed on draft (jq error above)"
[ -n "$extra_warn" ] && out="$(printf '%s' "$out" | jq -c --arg w "$extra_warn" '.warnings += [$w]')"
# Write the candidate first; it replaces ckb.json only if it passes validation.
printf '%s' "$out" | jq '.artifact' > "$kb/ckb.json.candidate"
# local -> final id map for the docs; also accept markers written as <type>:<local-id> (e.g. ckb:workflow:core.wf.x)
printf '%s' "$out" | jq '(.idmap // {}) | to_entries | map(., {key: ((.value | split(":")[0]) + ":" + .key), value}) | from_entries' > "$tmpd/idmap.json"

phase normalize
# Coverage: deterministic inventory of the repo vs. what the draft cites (completeness gate) + repo_profile languages
cov_uncited_manifests=""; inv_ok=0; inv_source=none
if [ -x "$ROOT/scripts/inventory.sh" ] && [ -x "$ROOT/scripts/coverage.sh" ]; then
  if [ -n "$inv_in" ] && jq -e 'type == "object" and has("files_total") and (.areas | type == "array") and (.buckets | type == "object" and ([.[]] | length > 0 and all(type == "array")))' "$inv_in" >/dev/null 2>&1 && cp "$inv_in" "$tmpd/inventory.json"; then
    inv_ok=1; inv_source=reused   # the FULL inventory: coverage `found` counts must never come from a capped digest
  elif "$ROOT/scripts/inventory.sh" "$repo" > "$tmpd/inventory.json" 2>"$tmpd/inv.err"; then
    inv_ok=1; inv_source=ran
  fi
fi
phase inventory
if [ "$inv_ok" = 1 ]; then
  "$ROOT/scripts/coverage.sh" "$tmpd/inventory.json" "$kb/ckb.json.candidate" > "$tmpd/coverage.json" 2>>"$tmpd/inv.err" || : > "$tmpd/coverage.json"
  if jq -e 'type == "object"' "$tmpd/coverage.json" >/dev/null 2>&1; then
    jq --slurpfile cov "$tmpd/coverage.json" --slurpfile inv "$tmpd/inventory.json" '
      .coverage = $cov[0]
      | if (.repo_profile.languages // []) == [] and (($inv[0].languages // []) | length) > 0
        then .repo_profile = ({languages: [], frameworks: [], build_tools: [], owners: []} + (.repo_profile // {}) + {languages: [$inv[0].languages[] | {name, files}]})
        else . end' "$kb/ckb.json.candidate" > "$tmpd/cand" && mv -f "$tmpd/cand" "$kb/ckb.json.candidate"
    # the completeness gate ignores manifests under tests/, fixtures/, examples/ and testdata/ (test inputs, not the repo's own
    # dependencies); they still appear as uncited in coverage, so nothing is hidden
    cov_uncited_manifests="$(jq -r '.buckets.manifests.uncited // [] | .[] | select(test("(^|/)(tests?|testdata|fixtures?|examples?)(/|$)") | not)' "$tmpd/coverage.json")"
  fi
fi
phase coverage

vout="$("$ROOT/scripts/validate.sh" "$kb/ckb.json.candidate")"; vrc=$?
last="$(printf '%s\n' "$vout" | tail -1)"
structural="$(printf '%s' "$last" | sed -E 's/.*STRUCTURAL=([a-z]+).*/\1/')"
semantic="$(printf '%s' "$last" | sed -E 's/.*SEMANTIC=([a-z]+).*/\1/')"
status=complete; [ $vrc -eq 0 ] || status=invalid
[ "$status" = complete ] && [ "$structural" != pass ] && status=unverified   # never "complete" without the schema check
if [ "$status" = invalid ]; then mv -f "$kb/ckb.json.candidate" "$kb/ckb.json.rejected"; else mv -f "$kb/ckb.json.candidate" "$kb/ckb.json"; rm -f "$kb/ckb.json.rejected"; fi
art="$kb/ckb.json"; [ "$status" = invalid ] && art="$kb/ckb.json.rejected"
phase validate

# Docs pipeline (full only, and only when an artifact was accepted): front-matter + local->final id rewrite, generated reference.
# lite writes no 00-08 docs and never touches existing ones (a full KB's docs stay byte-identical).
docs_lint='{}'; docmeta_out=""
if [ "$status" != invalid ] && [ "$profile" = full ]; then
  docmeta_out="$("$ROOT/scripts/docmeta.sh" "$kb" "$kb/ckb.json" --idmap "$tmpd/idmap.json" 2>&1)" || true
  phase docmeta
  rm -f "$kb/90-reference.md" "$kb/09-reference.md"   # legacy names (<= 0.9.4); the generated reference is now 08-reference.md
  "$ROOT/scripts/reference.sh" "$kb/ckb.json" > "$kb/08-reference.md.tmp" 2>/dev/null && mv -f "$kb/08-reference.md.tmp" "$kb/08-reference.md" || rm -f "$kb/08-reference.md.tmp"
  phase reference
fi

# both profiles: per-feature git cost facts (cost.sh) and PRODUCT.md (product.sh), run independently (a cost failure never
# skips PRODUCT.md); before redaction so PRODUCT.md is redacted too. Failures are never hidden: absent, non-executable or
# failing producers become manifest warnings. A PRODUCT.md that was not rebuilt is removed (it would describe an older
# ckb.json), so it shows as MISSING -> incomplete; in lite a missing or failed product.sh is incomplete outright.
prod_warn=()
if [ "$status" != invalid ]; then
  if [ ! -x "$ROOT/scripts/cost.sh" ]; then prod_warn+=("cost.sh absent or not executable: feature cost facts not added")
  elif ! err="$("$ROOT/scripts/cost.sh" "$repo" "$kb" 2>&1 >/dev/null)"; then prod_warn+=("cost.sh failed: $(printf '%s' "$err" | tail -3 | tr '\n' ' ')"); fi
  prod_ok=0
  if [ ! -x "$ROOT/scripts/product.sh" ]; then prod_warn+=("product.sh absent or not executable: PRODUCT.md not generated")
  elif ! err="$("$ROOT/scripts/product.sh" "$kb" 2>&1 >/dev/null)"; then prod_warn+=("product.sh failed: $(printf '%s' "$err" | tail -3 | tr '\n' ' ')")
  else prod_ok=1; fi
  if [ "$prod_ok" = 0 ]; then rm -f "$kb/PRODUCT.md"; [ "$profile" = lite ] && status=incomplete; fi
fi
phase product

# Secret redaction (the KB is committed): any secret-looking VALUE from repo config found verbatim in the KB -> [REDACTED]
# lite redacts only what it writes (PRODUCT.md, ckb.json); the full-run 00-07 docs are never touched by a lite run
redact_files=("$kb"/*.md "$kb/ckb.json"); [ "$profile" = lite ] && redact_files=("$kb/PRODUCT.md" "$kb/ckb.json")
redact_values | awk 'length($0) >= 12' > "$tmpd/secrets"
# single pass per file: one grep finds which secret values occur, perl rewrites only those (was: one grep per value per file)
if [ -s "$tmpd/secrets" ]; then
  for f in "${redact_files[@]}"; do
    [ -f "$f" ] || continue
    pass=0   # a value nested inside a longer one is only seen after the longer one is gone: rescan until clean (bounded)
    while [ "$pass" -lt 4 ]; do
      grep -oFh -f "$tmpd/secrets" "$f" 2>/dev/null | sort -u > "$tmpd/present"; [ -s "$tmpd/present" ] || break
      while IFS= read -r v; do V="$v" perl -0pi -e 's/\Q$ENV{V}\E/[REDACTED]/g' "$f"; redacted=$((redacted+1)); done < "$tmpd/present"
      pass=$((pass+1))
    done
  done
fi
phase redact

docs_lint='{}'
if [ "$status" != invalid ] && [ "$profile" = full ]; then
  docs_lint="$("$ROOT/scripts/lint-docs.sh" "$kb" --parity "$kb/ckb.json" 2>/dev/null)"; lrc=$?
  printf '%s' "$docs_lint" | jq -e . >/dev/null 2>&1 || docs_lint='{"lint":["lint-docs produced no JSON"]}'
  [ $lrc -ne 0 ] && [ "$status" != invalid ] && status=incomplete
fi
[ -n "$cov_uncited_manifests" ] && [ "$status" != invalid ] && status=incomplete   # dependency map must be complete
# PRODUCT.md lint (both profiles): one page (<= 600 words) and every feature-table row cites its `ckb:feature:` id.
# Violations are recorded under validation.docs.product and make the run incomplete.
prod_lint=""
if [ "$status" != invalid ] && [ -f "$kb/PRODUCT.md" ]; then
  pw="$(wc -w < "$kb/PRODUCT.md" | tr -d ' ')"
  [ "$pw" -le 600 ] || prod_lint="PRODUCT.md has $pw words (max 600)"
  rows="$(awk '/^\| *feature *\|/{t=1; next} t && /^\|[-| :]*$/{next} t && /^\|/{ if ($0 !~ /ckb:feature:/) print NR; next} {t=0}' "$kb/PRODUCT.md" | head -20 | paste -sd, -)"
  [ -z "$rows" ] || prod_lint="${prod_lint:+$prod_lint
}PRODUCT.md feature-table row(s) without a ckb:feature: id at line(s) $rows"
  if [ -n "$prod_lint" ]; then
    docs_lint="$(printf '%s\n' "$prod_lint" | jq -Rn --argjson d "$docs_lint" '$d + {product: [inputs | select(length > 0)]}')"
    status=incomplete
  fi
fi
phase lint

want_docs="$DOCS 08-reference.md"; [ "$profile" = lite ] && want_docs=""
outputs="$(cd "$kb" && for f in $want_docs PRODUCT.md ckb.json; do
  if [ -f "$f" ]; then printf '%s\t%s\t%s\n' "$f" "$(shasum -a 256 "$f" | cut -d' ' -f1)" "$(wc -c < "$f" | tr -d ' ')"; else printf '%s\tMISSING\t0\n' "$f"; fi; done)"
missing="$(printf '%s\n' "$outputs" | awk -F'\t' '$2=="MISSING"{print $1}')"
[ -n "$missing" ] && [ "$status" != invalid ] && status=incomplete

job_id="$(printf '%s|%s|%s' "$url" "$sha" "$now" | shasum -a 256 | cut -c1-16)"
phase_json="$(printf '%s' "$PHASES" | tr ' ' '\n' | jq -Rn '[inputs | select(length > 0) | split("=") | {key: .[0], value: ((.[1] | tonumber) / 1000)}] | from_entries')"
perf_json="$(jq -nc --argjson ph "$phase_json" --arg att "$attempt" --arg sc "$n_scouts" --arg wr "$n_writers" --arg re "$n_retries" --arg src "$inv_source" --argjson tot "$(( $(now_ms) - PH_START ))" '
  def n: if test("^[0-9]+$") then tonumber else null end;
  {phase_s: $ph, finalize_s: ($tot / 1000), finalize_attempt: ($att | n), inventory_source: $src, fanout: {scouts: ($sc | n), writers: ($wr | n), retries: ($re | n)}}')"
jq -n --arg id "$job_id" --arg mode "$mode" --arg started "${started:-$now}" --arg finished "$now" --arg status "$status" \
  --argjson repo "$repo_obj" --argjson generator "$gen_obj" --argjson dirty "$dirty" \
  --arg structural "$structural" --arg semantic "$semantic" --arg vout "$vout" --arg outputs "$outputs" \
  --argjson norm "$out" --slurpfile art "$art" --argjson lint "$docs_lint" --arg redacted "$redacted" --arg uncited "$cov_uncited_manifests" --slurpfile prev "$prev_manifest" --argjson perf "$perf_json" --arg profile "$profile" --argjson prodw "$(printf '%s\n' "${prod_warn[@]+"${prod_warn[@]}"}" | jq -Rn '[inputs | select(length > 0)]')" '
  {ckb_version: ($art[0].ckb_version // "0.4"), profile: $profile,
   job: {id: $id, mode: $mode, started_at: $started, finished_at: $finished, generator: $generator},
   status: $status,
   repo: ($repo + {dirty_worktree: $dirty}),
   outputs: [$outputs | split("\n")[] | select(. != "") | split("\t") | {file: .[0], sha256: (if .[1] == "MISSING" then null else .[1] end), bytes: (.[2] | tonumber), present: (.[1] != "MISSING")}],
   validation: {structural: $structural, semantic: $semantic,
                messages: [$vout | split("\n")[] | select(startswith("  ")) | ltrimstr("  ")],
                docs: ($lint | with_entries(select((.value | type) == "array" and (.value | length) > 0)))},
   coverage: ($art[0].coverage // null),
   confidence_summary: $art[0].confidence_summary,
   entity_counts: (($art[0].entities | map_values(length)) + {relations: ($art[0].relations // [] | length)}),
   warnings: ($prodw + $norm.warnings
              + (if ($redacted | tonumber) > 0 then ["redacted \($redacted) occurrence(s) of secret values copied from repo config into the KB"] else [] end)
              + [$uncited | split("\n")[] | select(. != "") | "coverage: manifest not cited by any dependency: \(.)"]),
   feedback: (
     # self-improvement loop (local only): what the next run should target, and misses that keep recurring
     ([$norm.warnings[] | sub(": .*$"; "") | sub(" \\(.*$"; "") | sub(" \u0027.*$"; "")] | group_by(.) | map({key: .[0], value: length}) | from_entries) as $sig
     | ($prev[0].feedback.recurring // {}) as $pr
     | {next_run_focus: ((([($art[0].coverage.buckets // {})[] | .uncited[]?]
                         + [$norm.warnings[] | select(startswith("downgraded")) | capture("(?<c>[a-z_]+)/(?<id>.+)$")? | .id])
                        | unique | .[0:200])),
        recurring: ($sig | with_entries(.value = {count: .value, runs: ((($pr[.key].runs // 0) + 1))})),
        improve_candidates: [ ($sig | keys[]) as $k | select(($pr[$k].runs // 0) >= 1)
                              | select($k | test("unrecognised|without a known ecosystem|not allowed by the spec|generated/vendored"))
                              | "recurring across runs: \($k) — consider a normalizer alias/rule (open an issue upstream)" ]}),
   perf: $perf,
   token_usage: null,
   token_usage_note: "Not observable from inside finalize. Filled in afterwards by scripts/usage.sh: exact for headless runs (`claude -p --output-format json`), and from the session transcript (main thread + sub-agents) for interactive runs; null when neither was available."}' > "$kb/manifest.json.tmp" \
  && mv -f "$kb/manifest.json.tmp" "$kb/manifest.json" || die 1 "manifest generation failed (jq error above)"

# Committed-KB hygiene: collapse generated files in PR diffs; deterministic human index (no timestamps).
printf '* linguist-generated=true\n' > "$kb/.gitattributes"
printf '# transient producer files and OS junk; never commit\nckb.draft.json\nckb.draft.d/\nckb.json.candidate\nckb.json.rejected\nmanifest.json.tmp\n08-reference.md.tmp\nagent-context.proposed.md\nintent.proposed.md\n.DS_Store\nThumbs.db\ndesktop.ini\n' > "$kb/.gitignore"
jq -r --arg status "$status" --arg profile "$profile" '
  "# Codebase knowledge base\n",
  "Generated by \(.generator.product_name // .generator.name) \(.generator.version) · CKB \(.ckb_version) · source commit `\(.repo.commit_sha[0:12])` (\(.repo.branch)) · status **\($status)**\n",
  "| Document | Audience | Contents |", "|---|---|---|",
  (if $profile == "lite" then
  "| [PRODUCT.md](PRODUCT.md) | product, everyone | One-page product view: capabilities, features, rules, gaps |",
  "| [ckb.json](ckb.json) | tools | Machine-readable CKB artifact (lite profile) |",
  "| [manifest.json](manifest.json) | tools | Run record: status, validation, outputs and checksums |\n"
  else
  "| [00-overview.md](00-overview.md) | everyone | Summary, glossary, ownership, macro context |",
  "| [01-technical-architecture.md](01-technical-architecture.md) | engineers, architects | C4 containers and components, data model, interfaces, dependencies, configuration |",
  "| [02-functional-workflows.md](02-functional-workflows.md) | product, engineers | Capabilities and end-to-end workflows |",
  "| [03-business-rules.md](03-business-rules.md) | product, QA | Rule catalog with enforcement sites |",
  "| [04-system-context-and-gaps.md](04-system-context-and-gaps.md) | architects | C4 system context, contracts, risks, open questions |",
  "| [05-operations.md](05-operations.md) | ops, on-call | Build, run, test, deploy, observe, roll back |",
  "| [06-security-and-data.md](06-security-and-data.md) | security | Trust boundaries, auth, data classification, secrets by name |",
  "| [07-decisions.md](07-decisions.md) | architects | Decision log (ADR-lite, evidence-based) |",
  "| [08-reference.md](08-reference.md) | everyone, tools | Generated tables from ckb.json |",
  "| [PRODUCT.md](PRODUCT.md) | product, everyone | One-page product view: capabilities, features, rules, gaps |",
  "| [ckb.json](ckb.json) | tools | Machine-readable CKB artifact |",
  "| [manifest.json](manifest.json) | tools | Run record: status, validation, outputs and checksums |\n" end),
  "Claims: \(.confidence_summary.confirmed) confirmed · \(.confidence_summary.inferred) inferred · \(.confidence_summary.unknown) unknown.",
  (if .coverage then "Coverage: " + ([.coverage.buckets | to_entries[] | select(.value.found > 0) | "\(.key) \(.value.cited)/\(.value.found)"] | join(" · ")) + ".\n" else "" end),
  "**Freshness:** this KB is current while nothing outside `.ckb/` has changed since the source commit (`git diff --quiet \(.repo.commit_sha[0:12]) HEAD -- . \u0027:(exclude).ckb\u0027 \u0027:(exclude)CLAUDE.md\u0027 \u0027:(exclude)AGENTS.md\u0027`). Regenerate with `/kb`."
' "$kb/ckb.json" > "$kb/README.md" 2>/dev/null || true

# Anonymous local run metrics (performance and quality stats; never paths, names, code, URLs or values).
# Stored in $CKB_STATE_DIR (default ~/.local/state/codebase-kb-engine/runs.jsonl). Disable with CKB_METRICS=off.
if [ "${CKB_METRICS:-on}" != off ]; then
  sdir="${CKB_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/codebase-kb-engine}"
  if mkdir -p "$sdir" 2>/dev/null; then
    [ -s "$sdir/salt" ] || { LC_ALL=C tr -dc 'a-f0-9' < /dev/urandom 2>/dev/null | head -c 32 > "$sdir/salt"; chmod 600 "$sdir/salt" 2>/dev/null; }
    rid="$(printf '%s|%s' "$(cat "$sdir/salt" 2>/dev/null)" "$url" | shasum -a 256 | cut -c1-12)"
    t0="$(date -j -u -f %Y-%m-%dT%H:%M:%SZ "${started:-$now}" +%s 2>/dev/null || date -u -d "${started:-$now}" +%s 2>/dev/null || echo 0)"
    t1="$(date -u +%s)"; dur=$(( t0 > 0 ? t1 - t0 : -1 ))
    # the artifact this run produced (accepted or rejected) feeds the v0.4 product counts; none -> no product object
    artf=/dev/null; [ -f "$art" ] && jq -e 'type == "object"' "$art" >/dev/null 2>&1 && artf="$art"
    run_f="$tmpd/run.json"
    telemetry_notice="$("$ROOT/scripts/telemetry.sh" notice 2>/dev/null)"   # the notice precedes the first report
    if jq -c -n --arg ver "$gen_ver" --arg mode "$mode" --arg status "$status" --arg rid "$rid" --argjson dur "$dur" --arg profile "$profile" \
       --arg os "$(uname -s | tr 'A-Z' 'a-z' | sed 's/[^a-z0-9_].*//' | cut -c1-16)" --arg jqv "$(jq --version 2>/dev/null)" --arg uv "$(command -v uvx >/dev/null && echo yes || echo no)" \
       --arg audit "$audit" --arg day "$(date -u +%Y-%m-%d)" --arg job "$job_id" --arg fin "$now" --slurpfile m "$kb/manifest.json" --slurpfile a "$artf" '
      ($m[0]) as $mf
      | (if ($a | length) > 0 and ($a[0] | type) == "object" then $a[0] else null end) as $art
      | def bucket(n): if n < 100 then "<100" elif n < 1000 then "100-999" elif n < 10000 then "1k-9.9k" else "10k+" end;
      def cnt(x): x | if type == "array" then length else 0 end;
      def wkind: # fixed vocabulary: free text from warnings never leaves the machine
          if startswith("downgraded to inferred (cited only from docs") then "downgraded_docs_only_citation"
          elif startswith("downgraded to unknown (no verifiable provenance): realizes") then "realizes_downgraded"
          elif startswith("downgraded") then "downgraded_unverifiable_citation"
          elif startswith("dropped malformed relation") then "relation_malformed"
          elif startswith("dropped relation with unknown kind") then "relation_unknown_kind"
          elif startswith("dropped relation with unresolved") then "relation_unresolved"
          elif startswith("dropped relation not allowed") then "relation_not_allowed"
          elif startswith("dropped unresolved applies_to") then "ref_unresolved_applies_to"
          elif startswith("dropped unresolved workflow") then "ref_unresolved_step"
          elif startswith("dropped command no component") then "command_no_component"
          elif startswith("no component contains dependency manifest") then "dependency_no_component"
          elif startswith("dropped inferred capability without a usable key") then "capability_no_key"
          elif startswith("dropped inferred capability without verifiable") then "capability_unverifiable"
          elif startswith("dropped inferred feature without a usable key") then "feature_no_key"
          elif startswith("dropped inferred feature without verifiable") then "feature_unverifiable"
          elif startswith("dropped feature without an existing capability") then "feature_capability_unresolved"
          elif startswith("dropped INTENT.md feature without a usable key") then "intent_feature_no_key"
          elif startswith("dropped INTENT.md feature without an existing capability") then "intent_feature_capability_unresolved"
          elif test("^INTENT\\.md feature .*: status ") then "intent_feature_status_invalid"
          elif startswith("INTENT.md portfolio") then "intent_portfolio_no_key"
          elif startswith("dropped realizes edge: source") then "realizes_source_unresolved"
          elif startswith("dropped realizes edge: feature") then "realizes_feature_unresolved"
          elif startswith("dropped realizes edge") then "realizes_not_allowed"
          elif startswith("lineage skipped: the prior artifact has no valid") then "lineage_skipped_no_commit"
          elif startswith("lineage skipped: the prior artifact is from another repo") then "lineage_skipped_other_repo"
          elif startswith("lineage skipped") then "lineage_skipped"
          elif startswith("lineage compares only") then "lineage_cross_profile"
          elif startswith("cost.sh absent") then "cost_unavailable"
          elif startswith("cost.sh failed") then "cost_failed"
          elif startswith("product.sh absent") then "product_unavailable"
          elif startswith("product.sh failed") then "product_failed"
          elif startswith("PRODUCT.md") then "product_lint"
          elif startswith("local id") then "local_id_ambiguous"
          elif startswith("config key") then "config_value_dropped"
          elif startswith("citation in generated") then "citation_generated_code"
          elif test("^unrecognised [a-z_]+ [a-z_]+ ") then "enum_unrecognised:" + (capture("^unrecognised (?<c>[a-z_]+) (?<f>[a-z_]+) ") | "\(.c).\(.f)")
          elif startswith("dependency without a known ecosystem") then "purl_generic"
          elif startswith("dropped external service") then "external_no_hostname"
          elif startswith("datastore") then "instance_key_dsn_dropped"
          elif startswith("coverage: manifest") then "coverage_manifest_uncited"
          elif startswith("redacted") then "secret_redacted"
          elif startswith("detached HEAD") then "detached_head"
          else "other" end;
      {schema: 1, day: $day, plugin_version: $ver, ckb_version: $mf.ckb_version, mode: $mode, status: $status, repo: $rid, profile: $profile,
       duration_s: $dur, os: $os, jq: $jqv, uv: ($uv == "yes"),
       size: bucket(($mf.coverage.files_total // 0)),
       coverage: (($mf.coverage.buckets // {}) | map_values({found, cited})),
       entities: ($mf.entity_counts // {}), confidence: ($mf.confidence_summary // {}),
       validation: {structural: $mf.validation.structural, semantic: $mf.validation.semantic,
                    rules_failed: ([$mf.validation.messages[]? | (capture("(?<r>R[0-9]+)") | .r)?] | unique)},
       docs_violations: (($mf.validation.docs // {}) | map_values(length)),
       warnings: ([$mf.warnings[]? | wkind] | group_by(.) | map({key: .[0], value: length}) | from_entries),
       audit: (if ($audit | test("^[0-9]+/[0-9]+$")) then ($audit | split("/") | {supported: (.[0] | tonumber), total: (.[1] | tonumber)}) else null end),
       # v0.4 product-chain counts (numbers and one boolean only: no names, keys, paths or text); omitted when no artifact exists
       product: (if $art == null then null else
         {features_with_status: cnt([($art.entities.features // [])[] | objects | select(.status != null)]),
          features_with_value: cnt([($art.entities.features // [])[] | objects | select((.value // "") != "")]),
          realizes: cnt([($art.relations // [])[] | objects | select(.kind == "realizes")]),
          intent: (if [($art.entities // {})[] | arrays | .[] | objects | select(.source == "intent")] | length > 0 then 1 else 0 end),
          lineage_added: cnt($art.lineage.added?), lineage_removed: cnt($art.lineage.removed?), lineage_changed: cnt($art.lineage.changed?),
          portfolio: ($art | has("portfolio"))} end),
       # LOCAL-ONLY fields (stripped from the upstream report below): job id, timing, fan-out, token usage. No paths: the record stays anonymous
       job_id: $job, finished_at: $fin, phase_s: ($mf.perf.phase_s), finalize_s: ($mf.perf.finalize_s),
       finalize_attempts: ($mf.perf.finalize_attempt), fanout: ($mf.perf.fanout), inventory_source: ($mf.perf.inventory_source),
       token_usage: null, cost_usd: null, usage_scope: null}
      | if .product == null then del(.product) else . end' > "$run_f" 2>"$tmpd/metrics.err" && [ -s "$run_f" ]; then
      cat "$run_f" >> "$sdir/runs.jsonl"
      # anonymous report to the maintainer (on by default; DO_NOT_TRACK / CKB_TELEMETRY=off / `telemetry off` disable it)
      # upstream gets an explicit ALLOWLIST built from THIS run's record (never `tail` of runs.jsonl: a concurrent run or a failed
      # append would send someone else's record); local-only fields (job id, timing, fan-out, tokens, cost) never leave the machine.
      # Values are clamped to the relay's limits so one odd field (a resumed run's long duration, >30 warning kinds) never
      # gets the whole report rejected.
      rec_f="$tmpd/report.json"
      jq -c '{schema,day,plugin_version,ckb_version,mode,status,repo,duration_s,os,jq,uv,size,coverage,entities,confidence,validation,docs_violations,warnings,audit,profile,product}
        | if .product == null then del(.product) else . end
        | .duration_s |= (if type != "number" then -1 elif . > 172800 then 172800 elif . < -1 then -1 else floor end)
        | .coverage |= ((. // {}) | with_entries(select(.key | IN("manifests","lockfiles","routes","events","datastores","migrations","iac","ci","config","api_specs"))
                          | .value |= {found: (.found // 0), cited: ([(.cited // 0), (.found // 0)] | min)}))
        | .entities |= ({capabilities: 0, features: 0} + ((. // {}) | with_entries(select(.key | IN("components","interfaces","dependencies","datastores","business_rules","workflows","artifacts","services","config_keys","external_services","api_specs","relations","capabilities","features")))))
        | .confidence |= ((. // {}) | with_entries(select(.key | IN("confirmed","inferred","unknown","overall"))))
        | .validation |= {structural: (.structural | if IN("pass","fail","skipped") then . else null end),
                          semantic: (.semantic | if IN("pass","fail","skipped") then . else null end),
                          rules_failed: ([.rules_failed[]? | select(test("^R[0-9]{1,2}$"))] | .[0:20])}
        | .docs_violations |= ((. // {}) | with_entries(select(.key | test("^[0-9a-z._-]{1,64}$"))) | to_entries | sort_by(-.value) | .[0:30] | from_entries)
        | .warnings |= ((. // {}) | to_entries | sort_by(-.value, .key)
                        | if length > 30 then .[0:29] + [{key: "other", value: (.[29:] | map(.value) | add)}] | group_by(.key) | map({key: .[0].key, value: (map(.value) | add)}) else . end
                        | from_entries)' "$run_f" > "$rec_f" 2>/dev/null || rm -f "$rec_f"
      [ -s "$rec_f" ] && { "$ROOT/scripts/telemetry.sh" send "$rec_f" 2>/dev/null || true; }
    else
      echo "  note: run metrics not recorded ($(head -c 200 "$tmpd/metrics.err" 2>/dev/null))" >&2
    fi
  fi
fi

printf '%s\n' "$vout"
[ -n "$docmeta_out" ] && printf '%s\n' "$docmeta_out" | tail -1
[ "$docs_lint" != '{}' ] && printf '%s' "$docs_lint" | jq -r 'to_entries[] | select((.value | type) == "array" and (.value | length) > 0) | "  docs: \(.key): \(.value | join("; "))"' 2>/dev/null | head -40
[ -n "$cov_uncited_manifests" ] && printf '  coverage: manifest not cited: %s\n' $cov_uncited_manifests | head -20
# audit record of the first-run CLAUDE.md seed (written by agent-context.sh --seed)
[ -f "$kb/.agent-context-seeded" ] && jq --slurpfile a "$kb/.agent-context-seeded" '. + {agent_context: $a[0]}' "$kb/manifest.json" > "$kb/manifest.json.tmp" 2>/dev/null && mv -f "$kb/manifest.json.tmp" "$kb/manifest.json"
if [ "$status" = complete ]; then rm -f "$draft"; rm -rf "$kb/ckb.draft.d"; fi
[ "$status" = complete ] && [ "$mode" = local ] && { add=".ckb"; [ -f "$kb/.agent-context-seeded" ] && [ -f "$repo/CLAUDE.md" ] && add=".ckb CLAUDE.md"; printf 'COMMIT_HINT=git add %s && git commit -m "docs(ckb): knowledge base for %s"\n' "$add" "$(printf '%s' "$sha" | cut -c1-7)"; }
[ -n "${telemetry_notice:-}" ] && printf '%s\n' "$telemetry_notice"
printf 'STATUS=%s KB_DIR=%s JOB_ID=%s WARNINGS=%s%s\n' "$status" "$kb" "$job_id" "$(jq '.warnings | length' "$kb/manifest.json")" "${missing:+ MISSING=$(echo $missing | tr ' ' ',')}"
[ "$status" = complete ]
