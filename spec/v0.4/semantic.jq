# CKB v0.4 semantic rules that JSON Schema cannot express.
# Run with: jq -L schema/v0.4 -f schema/v0.4/semantic.jq ckb.json
# Output: array of violation strings (empty = pass). Each string starts with its rule code (R1..R18).
include "derive";
def coll_prefix: {components:"component", interfaces:"interface", dependencies:"dependency", datastores:"datastore", business_rules:"business_rule", workflows:"workflow", artifacts:"artifact", services:"service", config_keys:"config", external_services:"external", api_specs:"api_spec", commands:"command", invariants:"invariant", capabilities:"capability", features:"feature"};
def ids: [.entities[]?[]?.id];
def claims: [.entities[]?[]?, .relations[]?];
def in_kb: . == ".ckb" or startswith(".ckb/");
. as $a
| (ids) as $ids
| ([$a.entities.interfaces[]? | {key: .id, value: .}] | from_entries) as $ifaces
| [
    # R1: entity ids unique across the artifact
    ($ids | group_by(.) | map(select(length > 1) | "R1 duplicate id: \(.[0])") | .[]),
    # R2: id prefix matches its collection
    (($a.entities // {}) | to_entries[] | .key as $k | .value[] | select((.id | ckb_prefix) != coll_prefix[$k]) | "R2 id \(.id) not prefixed \(coll_prefix[$k]):"),
    # R3: every reference resolves to an entity in this artifact
    ([$a.relations[]? | .from, .to] + [$a.entities.business_rules[]?.applies_to[]?] + [$a.entities.workflows[]?.steps[]?.entity_id // empty]
      | map(select(. as $r | $ids | index($r) | not)) | unique | map("R3 dangling reference: \(.)") | .[]),
    # R4: confidence_summary counts equal actual claim counts (entities + relations)
    (claims as $c | ["confirmed", "inferred", "unknown"][] as $lvl
      | ($c | map(select(.confidence == $lvl)) | length) as $n
      | select($a.confidence_summary[$lvl] != $n)
      | "R4 confidence_summary.\($lvl)=\($a.confidence_summary[$lvl]) but counted \($n)"),
    # R5: workflow step order is 1..n without gaps or duplicates
    ($a.entities.workflows[]? | select(([.steps[].order] | sort) != [range(1; (.steps | length) + 1)]) | "R5 workflow \(.id) step order not 1..n"),
    # R6: end_line >= line
    (claims[] | .provenance[]? | select(.end_line != null and .end_line < .line) | "R6 end_line < line at \(.path)"),
    # R7: nothing cites or describes the KB directory itself (no self-contamination)
    (claims[] | .provenance[]? | select(.path | in_kb) | "R7 provenance cites the KB directory: \(.path)"),
    ($a.entities.components[]? | select(.module_id | in_kb) | "R7 component inside the KB directory: \(.id)"),
    (($a.entities.dependencies[]?, $a.entities.artifacts[]?) | select(.manifest_path | in_kb) | "R7 manifest_path inside the KB directory: \(.id)"),
    ($a.entities.api_specs[]? | select(.path | in_kb) | "R7 api_spec inside the KB directory: \(.id)"),
    # R8: id equals the normative derivation (derive.jq) for every collection except business_rules/workflows
    (($a.entities // {}) | to_entries[] | select(.key != "business_rules" and .key != "workflows" and .key != "invariants") | .key as $k
      | .value[] | ckb_derive_id($k) as $want | select(.id != $want) | "R8 \($k) id \(.id) != derived \($want)"),
    # R10: (from-type, kind, to-type) is an allowed triple; provides/consumes/calls match interface.role;
    #      publishes/subscribes target an event or websocket interface
    ($a.relations[]? | . as $r
      | ckb_relation_rules[$r.kind] as $rule
      | ($r.from | ckb_prefix) as $fp | ($r.to | ckb_prefix) as $tp
      | if $rule == null then "R10 unknown relation kind: \($r.kind)"
        elif (($rule.from | index($fp)) == null) or (($rule.to | index($tp)) == null)
          then "R10 relation (\($fp), \($r.kind), \($tp)) not allowed: \($r.from) -> \($r.to)"
        else ($ifaces[$r.to]) as $t
          | if $t == null then empty
            elif ($r.kind == "provides") and ($t.role != "provides")
              then "R10 provides edge to interface with role \($t.role): \($r.from) -> \($r.to)"
            elif (($r.kind == "consumes") or ($r.kind == "calls")) and ($t.role != "consumes")
              then "R10 \($r.kind) edge to interface with role \($t.role): \($r.from) -> \($r.to)"
            elif (($r.kind == "publishes") or ($r.kind == "subscribes")) and ((["event", "websocket"] | index($t.kind)) == null)
              then "R10 \($r.kind) edge to \($t.kind) interface (needs event or websocket): \($r.from) -> \($r.to)"
            else empty end
        end),
    # R11: relations unique by (from, kind, to)
    (($a.relations // []) | group_by([.from, .kind, .to]) | map(select(length > 1) | "R11 duplicate relation: \(.[0].from) -\(.[0].kind)-> \(.[0].to)") | .[]),
    # R13: every command is declared by at least one component (declares edge)
    (($a.relations // []) | map(select(.kind == "declares") | .to)) as $declared
      | ($a.entities.commands[]? | select(.id as $i | $declared | index($i) | not) | "R13 command not declared by any component: \(.id)"),
    # R14: obligation invariants name what must change (obligates); other kinds must not carry obligates
    ($a.entities.invariants[]? | select(.kind == "obligation" and ((.obligates // []) | length) == 0) | "R14 obligation without obligates: \(.id)"),
    ($a.entities.invariants[]? | select(.kind != "obligation" and has("obligates")) | "R14 obligates on a \(.kind) invariant: \(.id)"),
    # R15: invariant applies_to entries that are entity ids must resolve
    ($a.entities.invariants[]? | .id as $iid | (.applies_to // [])[] | select(test("^(component|interface|dependency|datastore|business_rule|workflow|artifact|service|config|external|api_spec|command|capability|feature):")) | select(. as $r | $ids | index($r) | not) | "R15 invariant \($iid) applies_to unresolved id: \(.)"),
    # R16: repo.key, when present, equals the derived key
    (select($a.repo.key != null and $a.repo.key != ($a.repo | ckb_repo_key)) | "R16 repo.key \($a.repo.key) != derived \($a.repo | ckb_repo_key)"),
    # R7 (v0.3): commands and invariants never cite or touch the KB directory
    ($a.entities.commands[]? | select((.manifest_path | in_kb) or ((.cwd // "x") | in_kb)) | "R7 command inside the KB directory: \(.id)"),
    ($a.entities.invariants[]? | select([.obligates[]? | in_kb] | any) | "R7 invariant obligates the KB directory: \(.id)"),
    # R17 (v0.4): every feature names a capability that exists, has exactly one part_of edge and it points there;
    #             status and value are human decisions, so only an intent feature may carry them
    ([$a.entities.capabilities[]?.id]) as $caps
      | ($a.entities.features[]? | . as $f
         | ([$a.relations[]? | select(.kind == "part_of" and .from == $f.id) | .to]) as $po
         | (select(($caps | index($f.capability)) == null) | "R17 feature \($f.id) capability \($f.capability) does not exist"),
           (select($po != [$f.capability]) | "R17 feature \($f.id) needs exactly one part_of edge to \($f.capability), has \($po)"),
           (select($f.source != "intent" and ($f | has("status") or has("value"))) | "R17 inferred feature \($f.id) carries status or value")),
    # R18 (v0.4): lineage is consistent with this artifact
    (($a.lineage // null) as $l | select($l != null)
      | ($l.added[], $l.changed[] | select(. as $i | $ids | index($i) | not) | "R18 lineage lists \(.) as present but it is not in the artifact"),
        ($l.removed[] | select(. as $i | $ids | index($i)) | "R18 lineage lists \(.) as removed but it is in the artifact"),
        (($l.added + $l.removed + $l.changed) | group_by(.) | map(select(length > 1) | "R18 lineage lists \(.[0]) twice") | .[])),
    # R12: coverage counts are consistent per bucket
    (($a.coverage.buckets // {}) | to_entries[] | .key as $b | .value
      | (select(.cited > .found) | "R12 coverage.\($b): cited=\(.cited) > found=\(.found)"),
        (select((.uncited | length) > .found) | "R12 coverage.\($b): \(.uncited | length) uncited > found=\(.found)"))
  ]
