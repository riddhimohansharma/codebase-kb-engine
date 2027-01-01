<p align="center">
  <img src="assets/logo.svg" alt="Codebase KB Engine — Codebase Knowledge Base Engine" width="560">
</p>

# Codebase KB Engine

**Codebase Knowledge Base Engine.** A Claude Code plugin that generates a **verifiable knowledge base inside any repository**, at `<repo>/.ckb/`, ready to commit alongside the code. Generation is read-only: the plugin writes only to `.ckb/`, plus one exception: on a repository's first `/kb` it creates a `CLAUDE.md` seed (create-only, never overwriting; opt out with `/kb --no-agent-context` or `CKB_AGENT_CONTEXT=off`). It never edits source or commits.

Each run produces, in `.ckb/`:

| File | For | Contents |
|---|---|---|
| `00-overview.md` | everyone | Summary, glossary, ownership, macro context |
| `01-technical-architecture.md` | engineers, architects | **C4** containers and components, data model (ERD), interfaces, dependencies, configuration reference, deployment, non-functional posture |
| `02-functional-workflows.md` | product, engineers | Capabilities, actors, end-to-end workflows (sequence diagrams), state machines |
| `03-business-rules.md` | product, QA | Rule catalog (ID, statement, rationale, trigger, outcome, exceptions, enforcement site) and traceability |
| `04-system-context-and-gaps.md` | architects | **C4** system context, contracts exposed and consumed, risks, open questions |
| `05-operations.md` | ops, on-call | Build, run locally, test, deploy and environments, observability, alerts and failure modes, rollback |
| `06-security-and-data.md` | security | Trust boundaries, AuthN/AuthZ, data classification, secrets inventory (names only), findings |
| `07-decisions.md` | architects | Evidence-based decision log (ADR-lite) |
| `08-reference.md` | everyone, tools | Generated tables from `ckb.json`: interfaces, dependencies, artifacts, services, datastores, config, external services, API specs, relations |
| **`ckb.json`** | machines | The same facts in the open **CKB v0.2** format ([spec](https://github.com/riddhimohansharma/codebase-kb-spec)), built for cross-repo graphs |
| `manifest.json` | machines | Job identity, status, coverage, output checksums, validation (schema, rules, doc lint), confidence roll-up |
| `README.md`, `.gitattributes`, `.gitignore` | GitHub | Browsable index; generated-file marking; keeps transient files out of commits |

Every claim cites `path:line` and carries a confidence level: **confirmed** (stated at the cited line), **inferred** (derived from structure), or **unknown** (looked for, not determinable). Nothing inferred is presented as fact.

**Full documentation: [User Manual](docs/USER_MANUAL.md)**, covering commands, output reference, freshness, URL mode, CI, safety, configuration and troubleshooting.

## Install

```text
/plugin marketplace add riddhimohansharma/codebase-kb-engine
/plugin install codebase-kb-engine@codebase-kb-engine
```

From a terminal: `claude plugin marketplace add riddhimohansharma/codebase-kb-engine && claude plugin install codebase-kb-engine@codebase-kb-engine`. Updates arrive when the plugin version changes: `/plugin marketplace update codebase-kb-engine`.

**Requirements:** Claude Code, `git`, `jq` 1.6 or later, and [`uv`](https://docs.astral.sh/uv/) (optional, strongly recommended). Without `uv`, the JSON Schema check in `/kb-validate` is reported as **SKIPPED**, never as passed.

## Value in seconds

Run `/kb-agent-context` for a `CLAUDE.md` proposal in seconds with no model spend. The first full `/kb` in a repository also seeds a `CLAUDE.md` for you automatically (create-only; opt out with `--no-agent-context`) before the long analysis starts, so you get something useful immediately and the knowledge base follows.

## Use

A long run that is interrupted **resumes where it stopped** when you run `/kb` again (same commit and uncommitted changes only; `/kb --fresh` starts over).

```text
/kb                                   # analyse the repo you're in
/kb billing                           # same, weighted toward a subsystem
/kb --lite                            # one-page product card instead of the 8 docs
/kb https://github.com/org/repo       # analyse a remote repo (default branch detected, not assumed)
/kb git@github.com:org/repo.git dev   # a specific branch
/kb-validate                          # check the generated ckb.json against the spec
/kb-agent-context                     # propose a CLAUDE.md / AGENTS.md for this repo (seconds, no model spend)
/kb-unlock                            # leave read-only mode for this session
```

Headless:

```bash
claude -p "/codebase-kb-engine:kb" --output-format json      # .ckb/ is inside the repo: no --add-dir needed
```

The JSON output includes token usage. `manifest.json` records `token_usage: null` because a session can't observe its own usage.

### Where output goes: `.ckb/`, committed with the code

The KB lives at **`<repo-root>/.ckb/`**, the canonical location in the [CKB spec](https://github.com/riddhimohansharma/codebase-kb-spec), so every repo's knowledge base is found the same way:

```bash
/kb                                         # writes .ckb/, prints the commit command
git add ckb && git commit -m "docs(ckb): knowledge base for <sha>"    # you (or CI) commit; the plugin never does
```

- **Freshness.** `ckb.json` records the analysed source commit. The KB is **fresh** while nothing outside `.ckb/` has changed since then, so committing `.ckb/` itself never makes it stale. `/kb` checks this first and **skips regeneration when the KB is fresh**; use `/kb --force` to regenerate anyway. `/kb-validate` reports freshness too.
- **No self-contamination.** Analysis ignores `.ckb/`, and any citation that points into it is dropped (spec rule R7).
- **Uncommitted changes** outside `.ckb/` are allowed but flagged: the manifest records `dirty_worktree: true`. Commit source first for an exact match.
- **URL mode** (`/kb <url>`) analyses a repo you're not working in. Output goes to `$KB_DIR`, or `<name>-ckb/` next to your current work tree, using the same layout. It is never committed, because the clone is deleted.
- An existing, non-empty `.ckb/` without the `.ckb-output` marker is never overwritten, and a symlinked `ckb` is refused.


## Light mode: a one-page product card

`/kb --lite` (or `CKB_PROFILE=lite`) writes a one-page product card instead of the eight documents. It is for a product or tech leader deciding what to keep, improve or cut. It runs behind the same gate and writes only to `.ckb/`.

- **`ckb.json` (CKB v0.4)** and `manifest.json`, so lite repos join the same graph.
- **`PRODUCT.md`**, one page rendered by script from `ckb.json`: capability → feature → workflows, business rules, tech components, measured cost facts (components, interfaces, datastores, dependencies, rules, workflows, 90-day churn and authors, last change, has tests), gaps, and changes since the last run. Cost facts are measurements, not a score or money.

**`INTENT.md`** (repo root or `docs/INTENT.md`) is yours: the engine reads it and never writes it. It overrides inferred capabilities and features with the same key.

```markdown
---
product: checkout
business_unit: payments
---
## payments: Take payments
- [card-checkout] A buyer can pay by card | status: keep | value: main revenue path
```

The format is a `product` / `business_unit` header, one `## capability-key: Name` per capability, and one `- [feature-key] statement | status: keep|improve|cut | value: …` line per feature. `status` and `value` come only from this file and are never invented. What the engine infers goes to the git-ignored `.ckb/intent.proposed.md`; copy what you agree with into `INTENT.md`. Keys join across products, so reuse them.

**Model routing:** one or two light scouts, on Haiku when a repo has fewer than 150 source files and at most one workspace, otherwise Sonnet. A full KB counts as fresh for lite, not the other way round.

**Portfolio map:** [codebase-kb-graph](https://github.com/riddhimohansharma/codebase-kb-graph) is where product cards from many repos are connected per product and business unit (relations, impact, scope, shared capabilities, and ROI only where value and cost are both declared).

**Targets, not measured results:** `tools/bench.sh --compare-profiles` gates lite at no more than 0.2× the cost and 0.5× the wall time of a full run, with route recall within 0.05. No savings are claimed until a benchmark reports them.

## Agent context: a CLAUDE.md proposal in seconds

`/kb-agent-context` classifies the repo (service, monorepo, library, infrastructure or contract) and writes `.ckb/agent-context.proposed.md`: the template for that archetype with only the lines your manifests, lockfiles, routes, migrations, CI and IaC prove (test commands, "this dependency change also updates that lockfile", "never edit a committed migration"). What no script can know is left as `TODO(human)`. It uses no model, takes seconds and is deterministic.

`/kb-agent-context` itself never writes `CLAUDE.md` or `AGENTS.md`, and nothing ever overwrites an existing one. **First run seeds `CLAUDE.md` by default:** the first `/kb` in a repository (no `.ckb/` run yet, no `CLAUDE.md` or `AGENTS.md`) creates `CLAUDE.md` from the proven lines only, create-only, once; review it and commit it with the KB. It is skipped for submodules, gitignored paths, symlinks, repos with too few proven lines, and URL mode, and it is never recreated if you delete it. You review the proposal, fill the TODO lines, check it with `scripts/lint-agent-context.sh` (six sections, at most 400 words, no TODO, no secrets) and copy it yourself: `cp .ckb/agent-context.proposed.md CLAUDE.md`. Templates and finished examples are in [templates/agent-context/](templates/agent-context/) (MIT-0, copy freely).

## Safety model

"Read-only" is enforced by a hook, not merely requested in a prompt.

**Scope.** The gate arms for a session when you run `/kb`, `/kb-validate` or `/kb-agent-context` (also as `/codebase-kb-engine:kb…`), or when any of the plugin's scripts runs. Commands from other plugins with similar names, such as another `/plan`, never arm it. Arming only ever adds restrictions, so the model may trigger it but can't undo it. Only a human-typed `/kb-unlock`, the end of the session, or 24 hours after arming disarms it. With `CKB_ENFORCE=always`, which the wrappers set, it cannot be disarmed until the session ends. **Sessions that never use the plugin are not affected at all.**

**While armed, the gate fails closed:**

| Action | Result |
|---|---|
| Write or Edit inside `<repo>/.ckb/` (exactly that directory, at the work-tree root, carrying the `.ckb-output` marker) | allowed |
| Write or Edit in the URL-mode output dir (outside any work tree, carrying the marker) | allowed |
| Write or Edit anywhere else in the repo, including source, config, `.gitattributes`, a nested `src/.ckb/`, look-alikes such as `.ckb-evil/`, `..` paths, and symlinks out of `.ckb/` | **blocked** |
| Read, Grep, Glob, and read-only shell (`git status`, `git log`, `ls`, `cat`, `find`, `jq`, …) | allowed |
| Redirection to files, `rm`, `mv`, `cp`, `tee`, `sed -i`, installers, builds, any git write (including `git -C … commit` and `git -c …` overrides), `find -delete/-exec`, `sort -o`, `sed w/e`, `awk system()`, code-running env overrides (`GIT_*`, `PAGER`, `LD_PRELOAD`, …), pipe-to-shell | **blocked** |
| The plugin's own scripts, matched by resolved real path (look-alikes are blocked) | allowed |
| Any tool not on the known read-only list, including MCP tools | **blocked** |

**Repo-URL mode contract.** Remote repos are shallow-cloned (`--depth 1`, no tags, hooks disabled, LFS smudge off) into a private sandbox (`$CKB_CLONE_BASE`, default `$TMPDIR/ckb-clones`). The clone's push URL is disabled and the gate also blocks `git push`, so **nothing is ever pushed to origin**. **No source is kept** beyond the short citations in the KB. **The clone is deleted when the job ends**, including after a failure, and the deletion is verified. URLs of the form `scheme://user:password@…` are refused. Don't pass a bare token as userinfo either; use your git credential helper or SSH. Credentials are also stripped from any URL recorded in `ckb.json`.

> Deletion is `rm -rf` followed by an existence check. On SSDs and APFS, overwriting blocks can't guarantee erasure, so the plugin doesn't pretend to. For sensitive code, use full-disk encryption (FileVault).

In headless URL mode, grant the sandbox so the analysis can read it: `CKB_CLONE_BASE=$HOME/.cache/ckb-clones claude -p "/kb <url>" --add-dir $HOME/.cache/ckb-clones --add-dir <kb-dir>`. Both directories must exist before launch.

## The machine artifact (`ckb.json`): graph-ready, polyglot

`ckb.json` conforms to **CKB v0.2**, an open, versioned spec. The schema, the semantic rules and the normative ID derivation (`derive.jq`) are vendored in [`spec/v0.2/`](spec/v0.2/) and pinned in `spec/v0.2/SOURCE`. v0.1 is still vendored, so older artifacts keep validating. The plugin reads nothing outside its own directory.

> CKB 0.x is a **draft**: it may change incompatibly before 1.0. Every artifact declares its `ckb_version`.

**What a consumer can build from many repos' `ckb.json`:**

| Question | Join |
|---|---|
| Which repos depend on package X, and which repo **builds** X? | `dependencies[].purl` ↔ `artifacts[].purl`. Package URLs (purl) cover npm, PyPI, Maven, Go, Cargo, NuGet, RubyGems, Composer, pub, Hex, CocoaPods, SwiftPM, Conan, Hackage, CRAN, Julia, LuaRocks, conda, Docker images, GitHub Actions, Terraform and Helm |
| Who calls this endpoint? | `interfaces` (provides: `service_key` + method + path) ↔ (consumes: `http.host` + method + path) |
| Who publishes or consumes this topic? | `event.transport` + `event.topic` |
| Who reads or writes this table? | `datastore` engine + instance + schema + table |
| What runs where, configured how, calling which SaaS? | `services`, `config_keys` (names only), `external_services`, `api_specs` |

Relations come from a fixed table of allowed `(from, kind, to)` triples (`provides`, `consumes`, `depends_on`, `builds`, `deploys_as`, `reads`, `writes`, `configured_by`, `uses_external`, `specified_by`, …), so every edge has a known meaning.

**The model writes a draft, and `scripts/finalize.sh` makes it trustworthy:**
- **Coverage:** a deterministic inventory of the repo (30+ manifest types, 20+ web frameworks, events, ORMs, migrations, IaC, CI, config, API specs; generated and vendored code excluded) is compared with what the KB cites. **A manifest that no dependency cites keeps the KB `incomplete`.**
- **Stable IDs** come from the spec's `derive.jq`. Re-running on the same commit changes only `generated_at`.
- **Normalization:**
  - Route params from every framework become `{param}`, and multi-method routes split into one entity per method.
  - Outbound hosts are normalized (`USER_SERVICE_URL` → `user-service`, and `.svc.cluster.local` is dropped).
  - Topic ARN and URL forms are reduced to the name.
  - ORM identifiers are unquoted and default schemas dropped.
  - purls are canonicalized per ecosystem.
- **Integrity:**
  - Every citation is checked against the real file and line, and unverifiable claims are downgraded to `unknown`.
  - Disallowed relations, unresolved references and config values are dropped, with warnings.
  - Secret values are redacted.
- **Docs quality:**
  - All 8 docs are linted for required sections, diagrams, confidence tags and size.
  - Rule and workflow names must match between the docs and `ckb.json`.
  - Deterministic front-matter (source commit, confidence, freshness command) and stable anchors keyed to entity IDs are injected for RAG and citation.
- **Validation:** the JSON Schema plus rules R1–R12. Status is `complete` only if all of the above pass; otherwise `incomplete`, `invalid` or `unverified`.

## Other commands

| Command | What it does |
|---|---|
| `/map` | Three-altitude reconnaissance: strategy, architecture, execution |
| `/hunt [theme]` | Finds initiatives and ranks them by Leverage = (Value × Durability × Confidence) / Effort |
| `/plan <initiative>` | A five-step change plan and a unified diff as text. Nothing is applied |

All three are read-only by instruction. They don't arm the gate, because short names like `/plan` collide with other plugins.

## Anonymous usage reports (on by default)

To improve the plugin, every `/kb` and `/kb-lite` run shares **one anonymous report** with the maintainer. It is **on by default**: there is no opt-in step. The first run shows a one-line notice (shown again once when what is sent changes). Per-phase timings, token usage and cost are recorded locally for benchmarking and are never part of that report.

**Sent (exactly these fields):** `schema`, `day`, `plugin_version`, `ckb_version`, `profile` (`lite` or `full`), `mode`, `status`, `duration_s`, `size` (repo-size bucket), `coverage` (found and cited per fixed bucket), `entities` (counts per collection, including `capabilities` and `features`), `confidence` counts, `validation` (pass/fail and failed rule IDs), `docs_violations` (counts per doc), `warnings` (counts per fixed **category ID**), `audit` (claim-audit pass counts), `os`, `jq`, `uv`, and `product` (numbers and one yes/no: `features_with_status`, `features_with_value`, `realizes`, `intent` 0/1, `lineage_added`, `lineage_removed`, `lineage_changed`, `portfolio`). The repo appears only as `repo`, a **salted hash** whose salt never leaves your machine.

**Never sent:** repository or organization names, file paths, code, docs text, URLs, capability or feature names, keys, statements or values, config or secret values, IP addresses, or your identity.

**Check it:** `codebase-kb-engine telemetry status` shows whether it is on, the endpoint and the last send result. Each send waits at most 4 seconds and never fails a run; its outcome (time, HTTP status or error, profile; never the payload) is kept in `telemetry.log` beside the local `runs.jsonl` (last 200 lines).

**Turn it off**, whichever is easiest:
```bash
codebase-kb-engine telemetry off
```
You can also set `CKB_TELEMETRY=off` or `DO_NOT_TRACK=1`; an organization can turn it off for every developer through Claude Code's managed settings. With `CKB_METRICS=off`, nothing is recorded at all. The **exact payload** and every opt-out are in [docs/TELEMETRY.md](docs/TELEMETRY.md).

Reports go over HTTPS to a relay that validates them against a strict allowlist and keeps no IP addresses, then stored privately. The field list is also in the [User Manual](docs/USER_MANUAL.md#10a-metrics-and-privacy). Run `/kb-stats` to see your own stats.

## Local development

```bash
git clone https://github.com/riddhimohansharma/codebase-kb-engine && cd codebase-kb-engine
tests/guard.test.sh       # 125 safety checks (gate, bypass regressions, arming scope, resolver, clone sandbox)
tests/finalize.test.sh    # 83 conformance checks: golden end-to-end KB, polyglot normalization, failure paths, freshness
tests/docs.test.sh        # 98 doc-quality checks: lint rules, parity, front-matter, reference
tests/inventory.test.sh   # 50 recon checks: polyglot inventory, exclusions, workspaces, coverage
tools/bench.sh --dry-run  # maintainer benchmark: pinned polyglot suite, cost, coverage, route accuracy
tools/adoption.sh         # maintainer: daily adoption snapshot from GitHub signals
claude plugin validate .  # manifest checks
tools/sync-spec.sh --check # vendored spec matches codebase-kb-spec (pin in spec/v0.1/SOURCE)
claude --plugin-dir .     # load without installing
```

Optional wrapper (sets `CKB_ENFORCE=always` for the whole session): `bash bootstrap.sh`, then `codebase-kb-engine doctor`, `codebase-kb-engine kb ~/code/app`, or `codebase-kb-engine run ~/code/app`. Output always goes to `~/code/app/.ckb/`; the wrapper's `--kb-dir` applies only to URL mode.

Security issues: see [SECURITY.md](SECURITY.md). Contributing: [CONTRIBUTING.md](CONTRIBUTING.md).

**Known limits:** the gate parses shell text, so it's a strong guard, not a sandbox; for untrusted code, also use Claude Code's sandbox mode. Paths containing spaces in the plugin's install location will fail closed (blocked), not open.

## License

**[PolyForm Shield 1.0.0](LICENSE)** © 2026 Riddhi Mohan Sharma.

- **Free to use** for everyone, including commercial and internal use at your company. You may modify it for your own use, and share it.
- **Not allowed:** using this software to provide a product that **competes** with it or with the author's products built on it .
- **Contributions are not accepted** (see [CONTRIBUTING.md](CONTRIBUTING.md)).
- The vendored spec in `spec/` is Apache-2.0, and `templates/agent-context/` is MIT-0 (copy freely). "CKB" is a trademark; see [NOTICE](NOTICE).
