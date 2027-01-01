# lineage.jq — CKB v0.4 normative lineage: what changed since the previous artifact of the same repo, so each run compounds on the last.
# Input: the new artifact. $prior: the previous artifact (any version). Output: the `lineage` object.
# An entity is changed when its content (ignoring provenance, cost and x- fields) or its confidence differs; line moves are not changes.
# Producers apply it only to a prior of the same repo (repo.key) with a commit_sha, and compare only the collections both runs produce
# (a lite run after a full one must not report the collections lite never extracts as removed).
# Use: jq -L schema/v0.4 --slurpfile p old/ckb.json 'include "lineage"; ckb_apply_lineage($p[0])' new.json
def ckb_lin_content: del(.provenance, .confidence, .cost) | with_entries(select(.key | startswith("x-") | not));
def ckb_lin_index: [(.entities // {}) | to_entries[] | .value[] | {key: .id, value: .}] | from_entries;
def ckb_lineage($prior):
  ckb_lin_index as $n | ($prior | ckb_lin_index) as $o | ($n | keys) as $nk | ($o | keys) as $ok
  | {prior_commit: $prior.repo.commit_sha, added: ($nk - $ok), removed: ($ok - $nk),
     changed: [$nk[] | select($o[.] != null) | select((($n[.] | ckb_lin_content) != ($o[.] | ckb_lin_content)) or ($n[.].confidence != $o[.].confidence))]};
def ckb_apply_lineage($prior): del(.lineage) | .lineage = ckb_lineage($prior);
