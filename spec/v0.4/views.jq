# views.jq — CKB v0.4 normative views. Pure functions of one artifact (input = ckb.json); same input => same output on every conforming
# implementation. Each view is BOUNDED and returns compact records with citations ("path:line[-end]") so an agent answers a question in a few
# hundred tokens instead of loading the artifact. Use:  jq -L schema/v0.4 'include "views"; ckb_view_impact("src/orders/routes.ts")' ckb.json
def cite: (.provenance // []) | map("\(.path):\(.line)\(if .end_line then "-\(.end_line)" else "" end)");
def brief: {id, name, confidence} + (if (cite | length) > 0 then {at: (cite | .[0:3])} else {} end);
def glob_match($path): . as $g
  | if $g == $path then true
    elif ($g | endswith("/**")) then ($path | startswith($g | sub("/\\*\\*$"; "/")))
    elif ($g | test("^\\*\\*/")) then ($path | endswith($g | sub("^\\*\\*/"; "")))
    elif ($g | endswith("/*")) then (($path | startswith($g | sub("\\*$"; ""))) and (($path | sub($g | sub("\\*$"; ""); "")) | contains("/") | not))
    else false end;
def ckb_cap: if length > 50 then .[0:50] + [{truncated: (length - 50)}] else . end;

# summary: what this repo is and how to run it, in one small object
def ckb_view_summary:
  {repo: (.repo | {key: (.key // (.url | sub("^https://"; "") | ascii_downcase)), branch, commit_sha: .commit_sha[0:12]}),
   taxonomy: (.repo_profile.taxonomy // {}), languages: ([.repo_profile.languages[]? | .name] | .[0:5]),
   counts: ((.entities // {}) | with_entries(.value |= length)), relations: ((.relations // []) | length),
   commands: ([.entities.commands[]? | {kind, command}] | ckb_cap),
   do_not_edit: ((.repo_profile.generated_globs // []) + (.repo_profile.vendored_globs // []) | unique | ckb_cap)};

def ckb_view_commands($kind): [.entities.commands[]? | select($kind == null or $kind == "" or .kind == $kind) | {id, kind, command, cwd: (.cwd // "."), at: (cite | .[0:1])}] | sort_by(.id) | ckb_cap;

def ckb_view_entity($id): (.relations // []) as $r
  | ([.entities[][]? | select(.id == $id)] | first) as $e
  | if $e == null then null else
    {entity: ($e | del(.provenance) + {at: ($e | cite)}),
     out: ([$r[] | select(.from == $id) | {kind, to, confidence}] | sort_by([.kind, .to]) | ckb_cap),
     in:  ([$r[] | select(.to == $id) | {kind, from, confidence}] | sort_by([.kind, .from]) | ckb_cap)} end;

def ckb_view_interfaces($service_key): [.entities.interfaces[]? | select($service_key == null or $service_key == "" or .service_key == $service_key)
  | {id, role, kind, at: (cite | .[0:1])}] | sort_by(.id) | ckb_cap;

# impact: everything this artifact says touches a path: entities cited at it, components containing it, the relations of those,
# and the invariants (constraints, traps, obligations) that govern it.
def ckb_view_impact($path): . as $a
  | ([$a.entities[][]? | select(any((.provenance // [])[]; .path == $path))] | map(.id)) as $cited
  | ([$a.entities.components[]? | select(.module_id as $m | $m == "." or $path == $m or ($path | startswith($m + "/"))) | .id]) as $comps
  | (($cited + $comps) | unique) as $ids
  | {path: $path,
     components: $comps,
     cited_by: ($cited | ckb_cap),
     relations: ([($a.relations // [])[] | select((.from as $f | $ids | index($f)) or (.to as $t | $ids | index($t))) | {from, kind, to}] | sort_by([.from, .kind, .to]) | ckb_cap),
     invariants: ([$a.entities.invariants[]? | select(any((.applies_to // [])[]; glob_match($path)) or any((.obligates // [])[]; . == $path))
                   | {id, kind, statement, obligates: (.obligates // [])}] | sort_by(.id) | ckb_cap)};

# ---- v0.4: the product chain (capability -> feature -> workflows, rules, components, interfaces) for a product or tech leader ----
def ckb_compact: with_entries(select(.value != null and .value != []));
def ckb_delta($lin; $id): if $lin == null then null elif ($lin.added | index($id)) then "added" elif ($lin.changed | index($id)) then "changed" else null end;
def ckb_realizers($a; $fid): [($a.relations // [])[] | select(.kind == "realizes" and .to == $fid) | .from] | unique;
def ckb_feature_card($a; $f): ckb_realizers($a; $f.id) as $by
  | {id: $f.id, key: $f.key, name: $f.name, statement: $f.statement, status: $f.status, value: $f.value, source: $f.source,
     confidence: $f.confidence, cost: $f.cost, delta: ckb_delta($a.lineage; $f.id),
     workflows: [$by[] | select(startswith("workflow:"))], rules: [$by[] | select(startswith("business_rule:"))],
     components: [$by[] | select(startswith("component:"))], interfaces: [$by[] | select(startswith("interface:"))],
     at: ($f | cite | .[0:1])} | ckb_compact;

# Gaps a leader must see, named rather than papered over.
def ckb_product_gaps: . as $a
  | ($a.relations // []) as $r
  | ([$r[] | select(.kind == "realizes") | .from] | unique) as $realizing
  | ([$r[] | select(.kind == "provides") | {key: .to, value: .from}] | from_entries) as $provider
  | ([$realizing[] | select(startswith("interface:")) | $provider[.] // empty]) as $via
  | ([$r[] | select(.kind == "contains" and (.to as $t | ($realizing + $via) | index($t))) | .from]) as $parents
  | ($a.entities.features // []) as $fs
  | [ (select(($a.entities.capabilities // []) | length == 0) | "no capabilities declared or inferred: add INTENT.md"),
      ($a.entities.capabilities[]? | .id as $c | select(all($fs[]; .capability != $c)) | "capability \(.key) has no feature"),
      ($fs[] | select(ckb_realizers($a; .id) | length == 0) | "feature \(.key) is realized by no workflow, rule or component"),
      ($fs[] | select(.cost.has_tests == false) | "feature \(.key) has no tests"),
      ($fs | map(select(has("status") | not)) | length | select(. > 0) | "\(.) feature(s) have no keep/improve/cut decision"),
      ($a.entities.business_rules[]? | .id as $i | select($realizing | index($i) | not) | "rule \(.id) belongs to no feature"),
      ($a.entities.components[]? | .id as $i | select((($realizing + $via + $parents) | index($i)) | not) | "component \(.module_id) realizes no feature (possible dead weight)")
    ] | ckb_cap;

def ckb_view_product: . as $a
  | ($a.entities.features // []) as $fs
  | {product: (($a.portfolio // {}) + {repo: ($a.repo.key // null), commit_sha: ($a.repo.commit_sha[0:12])}),
     counts: {capabilities: ($a.entities.capabilities // [] | length), features: ($fs | length),
              workflows: ($a.entities.workflows // [] | length), rules: ($a.entities.business_rules // [] | length),
              components: ($a.entities.components // [] | length)},
     capabilities: ([$a.entities.capabilities[]? as $c
       | {id: $c.id, key: $c.key, name: $c.name, statement: $c.statement, source: $c.source, delta: ckb_delta($a.lineage; $c.id),
          features: ([$fs[] | select(.capability == $c.id) | ckb_feature_card($a; .)] | sort_by(.key) | ckb_cap)} | ckb_compact] | sort_by(.key) | ckb_cap),
     gaps: ckb_product_gaps,
     changed: (if $a.lineage == null then null else
       $a.lineage | {prior_commit: .prior_commit[0:12]} + (["added", "removed", "changed"] | map({key: ., value: ($a.lineage[.] | map(select(test("^(capability|feature|business_rule|workflow|component):"))) | ckb_cap)}) | from_entries) end)}
  | ckb_compact;

# One feature in depth: what realizes it, the rules' statements and the workflows' triggers, with citations.
def ckb_view_feature($key): . as $a
  | ([$a.entities.features[]? | select(.key == $key)] | first) as $f
  | if $f == null then null else
    ([$a.entities[][]? | {key: .id, value: .}] | from_entries) as $by_id
    | ckb_feature_card($a; $f) as $card
    | $card + {capability: $f.capability,
        rules: [$card.rules[]? | $by_id[.] | {id, name, statement, at: (cite | .[0:1])}],
        workflows: [$card.workflows[]? | $by_id[.] | {id, name, trigger, steps: (.steps | length), at: (cite | .[0:1])}],
        components: [$card.components[]? | $by_id[.] | {id, module_id, kind, at: (cite | .[0:1])}],
        interfaces: [$card.interfaces[]? | $by_id[.] | brief]} | ckb_compact end;
