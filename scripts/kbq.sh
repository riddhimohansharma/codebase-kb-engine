#!/usr/bin/env bash
# kbq.sh — read-only queries over a KB dir, so /kb never needs ad-hoc jq/grep on large files (keeps the
# orchestrator's context small and avoids permission prompts). Output is compact; never prints secret values.
# Usage:
#   kbq.sh summary <kb_dir>                 counts per collection across ckb.draft.d/*.json (or ckb.json)
#   kbq.sh names <kb_dir>                   business-rule and workflow names (for 02/03 headings), one per line
#   kbq.sh ids <kb_dir> <collection>        local/final id <TAB> name for one collection
#   kbq.sh claims <kb_dir> [max=15]         audit sample: confirmed claims as JSON [{id, claim, path, line}]
#   kbq.sh anchors <doc.md>                 headings with their anchors and ckb: markers
#   kbq.sh status <kb_dir>                  status, validation, docs violations, coverage, top warnings from manifest.json
#   kbq.sh view <kb_dir> summary|commands [kind]|entity <id>|interfaces [service_key]|impact <path>
#                                           CKB normative views (spec views.jq) over ckb.json: bounded, with path:line citations
#   kbq.sh view <kb_dir> product|feature <key>  product card / one feature in depth (spec v0.4 views.jq)
#   kbq.sh sbom <kb_dir>                    CycloneDX 1.6 SBOM of the repo's direct dependencies (spec cyclonedx.jq)
#   kbq.sh inventory <kb_dir> [scope]       digest of ckb.draft.d/.inventory.json, or ONE scout's slice (an area scope, or `inventory`)
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd -P)"
die(){ echo "kbq: $*" >&2; exit 2; }
src(){ # JSON array of draft fragments, else the artifact
  if ls "$1"/ckb.draft.d/*.json >/dev/null 2>&1; then jq -s '.' "$1"/ckb.draft.d/*.json
  elif [ -f "$1/ckb.draft.json" ]; then jq -s '.' "$1/ckb.draft.json"
  elif [ -f "$1/ckb.json" ]; then jq -s '.' "$1/ckb.json"
  else die "no draft or ckb.json in $1"; fi; }
claims_src(){ # like src, minus carry.sh's _prior.json (already audited); [] when it is the only fragment
  if ls "$1"/ckb.draft.d/*.json >/dev/null 2>&1; then
    set --  "$1"/ckb.draft.d/*.json; n=0
    for f in "$@"; do [ "$(basename "$f")" = _prior.json ] || { set -- "$@" "$f"; n=$((n + 1)); }; done
    shift $(($# - n)); if [ "$n" -gt 0 ]; then jq -s '.' "$@"; else echo '[]'; fi
  else src "$1"; fi; }
cmd="${1:-}"; shift || true
case "$cmd" in
  summary) [ -d "${1:-}" ] || die "usage: kbq.sh summary <kb_dir>"
    src "$1" | jq -r '[.[].entities // {} | to_entries[] | {k: .key, n: (.value | length)}] | group_by(.k) | map("\(.[0].k)=\(map(.n) | add)") | join(" ")' ;;
  names) [ -d "${1:-}" ] || die "usage: kbq.sh names <kb_dir>"
    src "$1" | jq -r '.[] | (.entities.business_rules // [])[] | "rule\t\(.name)"' ; src "$1" | jq -r '.[] | (.entities.workflows // [])[] | "workflow\t\(.name)"' ;;
  ids) [ -d "${1:-}" ] && [ -n "${2:-}" ] || die "usage: kbq.sh ids <kb_dir> <collection>"
    src "$1" | jq -r --arg c "$2" '.[] | (.entities[$c] // [])[] | "\(.id)\t\(.name // "")"' ;;
  claims) [ -d "${1:-}" ] || die "usage: kbq.sh claims <kb_dir> [max]"; max="${2:-15}"
    claims_src "$1" | jq -c --argjson max "$max" '[.[] | .entities // {} |
        ([(.interfaces // [])[] | select(.role == "consumes")] | map(. + {_c: "interfaces", _p: 0})) +
        ([(.business_rules // [])[]] | map(. + {_c: "business_rules", _p: 1})) +
        ([(.datastores // [])[]] | map(. + {_c: "datastores", _p: 2})) | .[]]
      | map(select(.confidence == "confirmed" and ((.provenance // []) | length) > 0))
      | sort_by([._p, .provenance[0].path, .provenance[0].line]) | .[0:$max]
      | map({id, claim: ((.statement // (if .http then "\(.role) \(.http.method) \(.http.normalized_path) host=\(.http.host // "?")" else null end) // (if .table then "\(.access) \(.engine) table \(.table)" else null end) // .name) | tostring),
             path: .provenance[0].path, line: .provenance[0].line})' ;;
  anchors) [ -f "${1:-}" ] || die "usage: kbq.sh anchors <doc.md>"
    grep -nE '^#{2,3} |^<a id=|^`ckb:' "$1" | cut -c1-200 ;;
  status) [ -f "${1:-}/manifest.json" ] || die "usage: kbq.sh status <kb_dir> (no manifest.json)"
    jq -r '"status=\(.status) structural=\(.validation.structural) semantic=\(.validation.semantic)",
           (.validation.messages // [] | .[0:15][] | "  rule: \(.)"),
           ((.validation.docs // {}) | to_entries[] | "  docs: \(.key): \(.value[0:8] | join("; "))"),
           ((.coverage.buckets // {}) | to_entries[] | select(.value.found > 0) | "  coverage: \(.key) \(.value.cited)/\(.value.found)" + (if (.value.uncited | length) > 0 then " uncited: \(.value.uncited[0:10] | join(", "))" else "" end)),
           (.warnings // [] | .[0:15][] | "  warn: \(.)")' "$1/manifest.json" ;;
  inventory) [ -d "${1:-}" ] || die "usage: kbq.sh inventory <kb_dir> [scope]"
    f="$1/ckb.draft.d/.inventory.json"; [ -f "$f" ] || die "no inventory at $f (run: inventory.sh <repo> --out $f)"
    if [ -n "${2:-}" ]; then jq -c --arg mode slice --arg scope "$2" --argjson maxscopes 7 -f "$HERE/inventory-digest.jq" "$f"
    else jq -c --arg mode digest --arg scope "" --argjson maxscopes 7 -f "$HERE/inventory-digest.jq" "$f"; fi ;;
  view) [ -f "${1:-}/ckb.json" ] || die "usage: kbq.sh view <kb_dir> <view> [arg] (no ckb.json)"
    V="$HERE/../spec/v0.3"; V4="$HERE/../spec/v0.4"; art="$1/ckb.json"; arg="${3:-}"
    case "${2:-}" in product|feature) jq -e '.ckb_version == "0.4"' "$art" >/dev/null || die "view $2 needs a v0.4 ckb.json (re-run /kb)" ;; esac
    case "${2:-}" in
      summary)    jq -c -L "$V" 'include "views"; ckb_view_summary' "$art" ;;
      commands)   jq -c -L "$V" --arg a "$arg" 'include "views"; ckb_view_commands($a)' "$art" ;;
      entity)     [ -n "$arg" ] || die "view entity needs an id"; jq -c -L "$V" --arg a "$arg" 'include "views"; ckb_view_entity($a)' "$art" ;;
      interfaces) jq -c -L "$V" --arg a "$arg" 'include "views"; ckb_view_interfaces($a)' "$art" ;;
      impact)     [ -n "$arg" ] || die "view impact needs a repo-relative path"; jq -c -L "$V" --arg a "$arg" 'include "views"; ckb_view_impact($a)' "$art" ;;
      product)    jq -c -L "$V4" 'include "views"; ckb_view_product' "$art" ;;
      feature)    [ -n "$arg" ] || die "view feature needs a key"; jq -c -L "$V4" --arg a "$arg" 'include "views"; ckb_view_feature($a)' "$art" ;;
      *) die "views: summary | commands [kind] | entity <id> | interfaces [service_key] | impact <path> | product | feature <key>" ;;
    esac ;;
  sbom) [ -f "${1:-}/ckb.json" ] || die "usage: kbq.sh sbom <kb_dir> (no ckb.json)"; jq -f "$HERE/../spec/v0.3/cyclonedx.jq" "$1/ckb.json" ;;
  *) die "usage: kbq.sh summary|names|ids|claims|anchors|status|inventory|view|sbom ..." ;;
esac
