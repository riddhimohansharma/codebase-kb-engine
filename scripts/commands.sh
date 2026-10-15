#!/usr/bin/env bash
# commands.sh — derive the repo's build/test/lint/format/run commands from its manifests, deterministically (no model).
# Usage: commands.sh <repo_root> [inventory.json]
# Prints ONE JSON draft fragment: {"entities": {"commands": [...]}} with CKB v0.3 command entities. Each command cites the manifest
# line that declares it (e.g. the "test" key in package.json, the rspec gem in Gemfile, the test: target in a Makefile), so it is
# `confirmed`; a command implied only by an ecosystem's convention (go test, cargo test) cites line 1 and is `inferred`.
# Manifests under tests/, fixtures/, examples/ and testdata/ are not the repo's own and are skipped. Read-only. bash 3.2+, jq 1.6+.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd -P)"
die(){ echo "commands: $*" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || die "jq is required"
root="${1:-}"; [ -n "$root" ] && [ -d "$root" ] || die "usage: commands.sh <repo_root> [inventory.json]"
root="$(cd "$root" && pwd -P)"
if [ -n "${2:-}" ]; then inv="$(cat "$2")" || die "cannot read $2"; else inv="$("$HERE/inventory.sh" "$root")" || die "inventory failed"; fi
manifests="$(printf '%s' "$inv" | jq -r '.buckets.manifests[]? | select(test("(^|/)(tests?|testdata|fixtures?|examples?)(/|$)") | not)')"

out=""
# add <kind> <command> <manifest path> <line> <confidence> [cwd]
add(){ local cwd="${6:-$(dirname "$3")}"
  out="$out$(jq -nc --arg k "$1" --arg c "$2" --arg m "$3" --argjson l "${4:-1}" --arg conf "$5" --arg cwd "$cwd" \
    '{id: ("cmd-" + $k + "-" + ($cwd | gsub("[^A-Za-z0-9]+"; "-")) + "-" + ($c | gsub("[^A-Za-z0-9]+"; "-"))), name: ($k + ": " + $c),
      kind: $k, command: $c, cwd: $cwd, manifest_path: $m, confidence: $conf, provenance: [{path: $m, line: $l}]}')
"; }
line_of(){ local n; n="$(grep -nE "$2" "$root/$1" 2>/dev/null | head -1 | cut -d: -f1)"; printf '%s' "${n:-}"; }   # <file> <ere>
pm_for(){ # nearest lockfile walking up to the repo root (a workspace member uses the root's package manager)
  local d="$1"
  while :; do
    if [ -f "$root/$d/pnpm-lock.yaml" ]; then echo pnpm; return; elif [ -f "$root/$d/yarn.lock" ]; then echo yarn; return
    elif [ -f "$root/$d/bun.lockb" ] || [ -f "$root/$d/bun.lock" ]; then echo bun; return; elif [ -f "$root/$d/package-lock.json" ]; then echo npm; return; fi
    [ "$d" = . ] && break; d="$(dirname "$d")"
  done; echo npm; }
pomdirs="$(printf '%s\n' "$manifests" | grep -E '(^|/)pom\.xml$' | sed -E 's#/?pom\.xml$##; s#^$#.#')"
kind_of_script(){ case "$1" in test|test:unit|test:ci) echo test ;; build) echo build ;; lint|lint:*) echo lint ;; format|fmt|prettier) echo format ;;
  start|dev|serve) echo run ;; migrate|db:migrate) echo migrate ;; deploy) echo deploy ;; typecheck|check) echo lint ;; *) echo "" ;; esac; }

while IFS= read -r p; do
  [ -n "$p" ] || continue
  d="$(dirname "$p")"; b="$(basename "$p")"
  case "$b" in
    package.json)
      pm="$(pm_for "$d")"
      for key in $(jq -r '.scripts // {} | keys[]' "$root/$p" 2>/dev/null); do
        k="$(kind_of_script "$key")"; [ -n "$k" ] || continue
        v="$(jq -r --arg k "$key" '.scripts[$k]' "$root/$p")"; case "$v" in *"no test specified"*|"") continue ;; esac
        if [ "$key" = test ] && [ "$pm" = npm ]; then c="npm test"; else c="$pm run $key"; fi
        n="$(line_of "$p" "\"$(printf '%s' "$key" | sed 's/[]\.[*^$]/\\&/g')\"[[:space:]]*:")"
        add "$k" "$c" "$p" "${n:-1}" "$([ -n "$n" ] && echo confirmed || echo inferred)"
      done ;;
    pyproject.toml)
      n="$(line_of "$p" 'pytest')"
      if [ -n "$n" ]; then r=""; [ -f "$root/$d/uv.lock" ] && r="uv run "; [ -f "$root/$d/poetry.lock" ] && r="poetry run "; add test "${r}pytest" "$p" "$n" confirmed; fi
      n="$(line_of "$p" '^\[tool\.ruff')"; if [ -n "$n" ]; then r=""; [ -f "$root/$d/uv.lock" ] && r="uv run "; add lint "${r}ruff check" "$p" "$n" confirmed; fi ;;
    go.mod) add test "go test ./..." "$p" 1 inferred; add build "go build ./..." "$p" 1 inferred ;;
    Cargo.toml) add test "cargo test" "$p" 1 inferred; add build "cargo build" "$p" 1 inferred ;;
    pom.xml)
      top=1; anc="$d"
      while [ "$anc" != "." ] && [ "$anc" != "/" ]; do anc="$(dirname "$anc")"; printf '%s\n' "$pomdirs" | grep -qxF "$anc" && top=0; done
      if [ "$top" = 1 ]; then w="mvn"; { [ -f "$root/$d/mvnw" ] || [ -f "$root/mvnw" ]; } && w="./mvnw"; add test "$w test" "$p" 1 inferred; add build "$w package" "$p" 1 inferred; fi ;;
    build.gradle|build.gradle.kts)
      w="gradle"; { [ -f "$root/$d/gradlew" ] || [ -f "$root/gradlew" ]; } && w="./gradlew"
      # only the root build of a multi-project gradle repo
      case "$d" in .) add test "$w test" "$p" 1 inferred; add build "$w build" "$p" 1 inferred ;; *) [ -f "$root/settings.gradle" ] || [ -f "$root/settings.gradle.kts" ] || { add test "$w test" "$p" 1 inferred; add build "$w build" "$p" 1 inferred; } ;; esac ;;
    Gemfile)
      n="$(line_of "$p" "gem[[:space:]]+['\"]rspec(-rails)?['\"]")"; [ -n "$n" ] && add test "bundle exec rspec" "$p" "$n" confirmed
      if [ -z "$n" ]; then n="$(line_of "$p" "gem[[:space:]]+['\"]rails['\"]")"; [ -n "$n" ] && [ -d "$root/$d/test" ] && add test "bin/rails test" "$p" "$n" inferred; fi
      n="$(line_of "$p" "gem[[:space:]]+['\"]rubocop")"; [ -n "$n" ] && add lint "bundle exec rubocop" "$p" "$n" confirmed ;;
    composer.json)
      n="$(line_of "$p" '"test"[[:space:]]*:')"; if [ -n "$n" ]; then add test "composer test" "$p" "$n" confirmed
      else n="$(line_of "$p" 'phpunit/phpunit')"; [ -n "$n" ] && add test "vendor/bin/phpunit" "$p" "$n" confirmed; fi ;;
    *.sln) add test "dotnet test" "$p" 1 inferred; add build "dotnet build" "$p" 1 inferred ;;
    mix.exs) add test "mix test" "$p" 1 inferred ;;
  esac
done <<EOF
$manifests
EOF
# Makefile targets (repo root and workspace members' own Makefiles are both fine; only the conventional names)
for mk in $(cd "$root" && git ls-files -co --exclude-standard 2>/dev/null | grep -E '(^|/)(GNU)?[Mm]akefile$' | grep -vE '(^|/)(tests?|testdata|fixtures?|examples?|vendor|node_modules)/'); do
  for t in test build lint fmt format; do
    n="$(line_of "$mk" "^$t:")"; [ -n "$n" ] || continue
    case "$t" in fmt|format) k=format ;; *) k="$t" ;; esac
    d="$(dirname "$mk")"; if [ "$d" = . ]; then c="make $t"; else c="make -C $d $t"; fi
    add "$k" "$c" "$mk" "$n" confirmed "."
  done
done
printf '%s' "$out" | jq -s -c 'unique_by([.kind, .cwd, .command]) | sort_by([.kind, .cwd, .command]) | {entities: {commands: .}}'
