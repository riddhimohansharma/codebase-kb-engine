# migrate-from-0.3.jq — turns a valid CKB v0.3 artifact into a valid v0.4 artifact. v0.4 is additive over v0.3, so migration only
# stamps the version. Lock files: set ckb_lock_version and each entry's ckb_version to "0.4".
# Use: jq -f schema/v0.4/migrate-from-0.3.jq ckb.json
if .ckb_version != "0.3" then error("input is not a v0.3 artifact") else .ckb_version = "0.4" end
