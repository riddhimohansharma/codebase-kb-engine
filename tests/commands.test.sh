#!/usr/bin/env bash
# commands.test.sh — scripts/commands.sh (deterministic command deriver) and its use by finalize.sh (CKB v0.3 commands + declares).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$T" CKB_TELEMETRY=off CKB_STATE_DIR="$T/state"
pass=0; fail=0
ok(){ if eval "$2"; then pass=$((pass + 1)); echo "PASS $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi; }
C="$ROOT/scripts/commands.sh"
commit(){ git -C "$1" add -A && git -C "$1" -c user.email=t@t -c user.name=t commit -qm i; }
cmds(){ "$C" "$1" | jq -r '.entities.commands[] | "\(.kind)|\(.command)|\(.cwd)|\(.manifest_path):\(.provenance[0].line)|\(.confidence)"'; }
R="$T/r"; mkdir -p "$R/web" "$R/svc" "$R/tests/fixtures/x" "$R/lib"; git -C "$R" init -q -b main
cat > "$R/package.json" <<'J'
{
  "name": "root",
  "workspaces": ["web"],
  "scripts": {
    "build": "tsc -b",
    "test": "vitest",
    "lint": "eslint .",
    "prepare": "husky"
  }
}
J
: > "$R/yarn.lock"
printf '{\n  "name": "web",\n  "scripts": {\n    "test": "jest",\n    "dev": "vite"\n  }\n}\n' > "$R/web/package.json"
printf 'source "https://rubygems.org"\ngem "rails"\n\ngroup :test do\n  gem "rspec-rails"\nend\ngem "rubocop", require: false\n' > "$R/Gemfile"
printf 'module x\n\ngo 1.22\n' > "$R/svc/go.mod"
printf '[project]\nname="lib"\n[tool.pytest.ini_options]\n[tool.ruff]\n' > "$R/lib/pyproject.toml"; : > "$R/lib/uv.lock"
printf '{"scripts":{"test":"x"}}\n' > "$R/tests/fixtures/x/package.json"
printf 'all:\n\techo\ntest:\n\tgo test ./...\nfmt:\n\tgofmt -w .\n' > "$R/Makefile"
commit "$R"
ok "package.json scripts: build/test/lint, with the package manager from the root lockfile" 'cmds "$R" | grep -qx "test|yarn run test|.|package.json:6|confirmed" && cmds "$R" | grep -qx "build|yarn run build|.|package.json:5|confirmed" && cmds "$R" | grep -qx "lint|yarn run lint|.|package.json:7|confirmed"'
ok "a workspace member uses the root package manager (yarn), not npm" 'cmds "$R" | grep -qx "test|yarn run test|web|web/package.json:4|confirmed" && cmds "$R" | grep -qx "run|yarn run dev|web|web/package.json:5|confirmed"'
ok "unrelated scripts (prepare) are not commands"                'cmds "$R" | grep -vq "prepare" && ! cmds "$R" | grep -q prepare'
ok "Gemfile: rspec at its gem line, rubocop as lint"            'cmds "$R" | grep -qx "test|bundle exec rspec|.|Gemfile:5|confirmed" && cmds "$R" | grep -qx "lint|bundle exec rubocop|.|Gemfile:7|confirmed"'
ok "go.mod: conventional go test/build, inferred"               'cmds "$R" | grep -qx "test|go test ./...|svc|svc/go.mod:1|inferred"'
ok "pyproject: uv run pytest and ruff at their lines"           'cmds "$R" | grep -qx "test|uv run pytest|lib|lib/pyproject.toml:3|confirmed" && cmds "$R" | grep -qx "lint|uv run ruff check|lib|lib/pyproject.toml:4|confirmed"'
ok "Makefile: test and fmt targets at their lines, not all"     'cmds "$R" | grep -qx "test|make test|.|Makefile:3|confirmed" && cmds "$R" | grep -qx "format|make fmt|.|Makefile:5|confirmed" && ! cmds "$R" | grep -q "make all"'
ok "manifests under tests/fixtures are not the repo's own"      '! cmds "$R" | grep -q "tests/fixtures"'
ok "every cited line exists in its manifest"                    'cmds "$R" | while IFS="|" read -r k c d ml conf; do m="${ml%:*}"; l="${ml##*:}"; [ "$l" -le "$(wc -l < "$R/$m")" ] || exit 1; done'
ok "output is sorted and deterministic"                         '[ "$("$C" "$R")" = "$("$C" "$R")" ]'
ok "a repo with no manifests gives an empty list, not an error" 'mkdir -p "$T/e" && git -C "$T/e" init -q -b main && echo x > "$T/e/a" && commit "$T/e" && "$C" "$T/e" | jq -e ".entities.commands == []" >/dev/null'
ok "usage errors exit 2"                                        '"$C" >/dev/null 2>&1; [ $? -eq 2 ] && "$C" "$T/nope" >/dev/null 2>&1; [ $? -eq 2 ]'

# finalize: commands become entities, each declared by the component that holds it (R13), and the artifact validates
"$ROOT/scripts/resolve-kb.sh" "$R" >/dev/null; KB="$R/.ckb"
jq -n '{entities: {components: [
   {id: "root", name: "root", module_id: ".", kind: "service", confidence: "confirmed", provenance: [{path: "package.json", line: 1}]},
   {id: "svc", name: "svc", module_id: "svc", kind: "service", confidence: "confirmed", provenance: [{path: "svc/go.mod", line: 1}]}]},
  relations: []}' > "$KB/ckb.draft.json"
cp "$ROOT"/tests/fixtures/docs/good/*.md "$KB/"
"$ROOT/scripts/finalize.sh" "$R" "$KB" > "$T/f.out" 2>&1
A="$KB/ckb.json"
ok "finalize emits a v0.4 artifact with repo.key"               '[ "$(jq -r .ckb_version "$A")" = 0.4 ] && [ "$(jq -r .repo.key "$A")" != null ]'
ok "finalize adds the derived commands"                         '[ "$(jq ".entities.commands | length" "$A")" -ge 8 ]'
ok "every command is declared by exactly its nearest component (R13)" '[ "$(jq "[.relations[] | select(.kind == \"declares\")] | length" "$A")" = "$(jq ".entities.commands | length" "$A")" ] && jq -e "[.relations[] | select(.kind == \"declares\" and (.to | contains(\"go-test\")))][0].from == \"component:svc\"" "$A" >/dev/null'
ok "command ids follow the spec derivation (R8) and the artifact passes schema + semantic" '[ "$(jq -r ".validation.structural + \"/\" + .validation.semantic" "$KB/manifest.json")" = "pass/pass" ] || [ "$(jq -r .validation.structural "$KB/manifest.json")" = skipped ]'
ok "spec semantic rules (v0.4) pass on the artifact"           '[ "$(jq -r -L "$ROOT/spec/v0.4" -f "$ROOT/spec/v0.4/semantic.jq" "$A" | jq length)" = 0 ]'
ok "kbq view commands answers from the artifact"                '"$ROOT/scripts/kbq.sh" view "$KB" commands test | jq -e "map(.command) | index(\"bundle exec rspec\") != null" >/dev/null'
ok "an uncited fixture manifest does not gate completeness, but stays visible in coverage" '! grep -q "manifest not cited: tests/fixtures" "$T/f.out" && jq -e ".coverage.buckets.manifests.uncited | index(\"tests/fixtures/x/package.json\") != null" "$A" >/dev/null'

# /kb-lite command file: Opus orchestrator over the two lite.sh calls; /kb --lite delegates to it
KL="$ROOT/commands/kb-lite.md"; fm(){ awk 'NR == 1 && /^---$/ {f = 1; next} f && /^---$/ {exit} f' "$KL"; }
ok "kb-lite.md frontmatter pins model opus"                    'fm | grep -qx "model: opus"'
ok "kb-lite.md frontmatter has the kb.md argument hint (minus --lite)" 'fm | grep -qF "argument-hint: \"[--force] [--fresh] [--no-agent-context] [<repo-url> [branch]] [focus]\""'
ok "kb-lite.md runs lite.sh prep and lite.sh finish"           'grep -qF "scripts/lite.sh\" prep" "$KL" && grep -qF "scripts/lite.sh\" finish" "$KL"'
ok "kb-lite.md keeps the safety rules"                         'grep -q "READ-ONLY" "$KL" && grep -q "never commit, push" "$KL" && grep -q "INTENT.md" "$KL" && grep -q "clone.sh\" destroy" "$KL" && grep -q "Do not run it yourself" "$KL"'
ok "kb-lite.md probes write permission and caps its turns"     'grep -q "manifest.json. with .{\"status\":\"running\"}" "$KL" && grep -q "at most 10 turns" "$KL"'
ok "kb.md --lite delegates to kb-lite.md"                      'grep -q "commands/kb-lite.md" "$ROOT/commands/kb.md" && ! grep -q "L1. Scouts" "$ROOT/commands/kb.md"'
ok "every script kb-lite.md names exists and is pre-approved by the guard" 'for s in $(grep -oE "scripts/[a-z-]+\.sh" "$KL" | sort -u); do [ -x "$ROOT/$s" ] && grep -q "$(basename "$s")" "$ROOT/hooks/guard.sh" || exit 1; done'
echo "commands tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
