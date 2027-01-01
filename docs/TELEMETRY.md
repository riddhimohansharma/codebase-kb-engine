# Telemetry: what is sent, and how to turn it off

Telemetry is **on by default**: each `/kb` run shares one anonymous report with the maintainer to help improve the plugin. The first run shows a notice **before** anything is sent. This page shows the exact payload.

## The exact payload

One JSON object per run. This is a real report from a test `/kb-lite` run; every field is listed, and nothing else is sent. `profile` is `lite` or `full`; `product` holds only counts and one yes/no (features with a declared status or value, `realizes` edges, whether INTENT.md was used, lineage added/removed/changed, whether a portfolio is declared) and is left out when the run produced no artifact. The `repo` value is a salted hash whose salt never leaves your machine.

```json
{
  "schema": 1,
  "day": "2027-01-01",
  "plugin_version": "0.14.0",
  "ckb_version": "0.4",
  "mode": "local",
  "status": "complete",
  "repo": "a3a10a37ae46",
  "duration_s": 2,
  "os": "darwin",
  "jq": "jq-1.6",
  "uv": true,
  "size": "<100",
  "coverage": {
    "manifests": {
      "found": 2,
      "cited": 2
    },
    "lockfiles": {
      "found": 0,
      "cited": 0
    },
    "routes": {
      "found": 0,
      "cited": 0
    },
    "events": {
      "found": 0,
      "cited": 0
    },
    "datastores": {
      "found": 0,
      "cited": 0
    },
    "migrations": {
      "found": 1,
      "cited": 1
    },
    "iac": {
      "found": 2,
      "cited": 2
    },
    "ci": {
      "found": 0,
      "cited": 0
    },
    "config": {
      "found": 0,
      "cited": 0
    },
    "api_specs": {
      "found": 1,
      "cited": 1
    }
  },
  "entities": {
    "capabilities": 2,
    "features": 3,
    "components": 2,
    "interfaces": 3,
    "dependencies": 2,
    "datastores": 1,
    "business_rules": 2,
    "workflows": 2,
    "artifacts": 1,
    "services": 1,
    "config_keys": 3,
    "external_services": 1,
    "api_specs": 1,
    "relations": 8
  },
  "confidence": {
    "confirmed": 25,
    "inferred": 6,
    "unknown": 1,
    "overall": "inferred"
  },
  "validation": {
    "structural": "pass",
    "semantic": "pass",
    "rules_failed": []
  },
  "docs_violations": {},
  "warnings": {
    "dependency_no_component": 2
  },
  "audit": null,
  "profile": "lite",
  "product": {
    "features_with_status": 2,
    "features_with_value": 1,
    "realizes": 0,
    "intent": 1,
    "lineage_added": 0,
    "lineage_removed": 0,
    "lineage_changed": 0,
    "portfolio": true
  }
}
```

**Never sent:** repository or organization names, file paths, code, doc text, URLs, config or secret values, IP addresses, or your identity. Per-phase timings, fan-out, token counts, cost and run ids stay in a local file (`runs.jsonl`) and are stripped before sending: the report is built from an explicit allowlist of the fields above.

## Turn it off

| Scope | How |
|---|---|
| One machine | `codebase-kb-engine telemetry off` (saved), or `telemetry on` to re-enable |
| One shell or CI job | `CKB_TELEMETRY=off` or `DO_NOT_TRACK=1` |
| Nothing recorded at all, not even locally | `CKB_METRICS=off` |
| **Every developer in an organization** | Set `CKB_TELEMETRY` to `off` in the `env` block of Claude Code's managed settings (for example `/Library/Application Support/ClaudeCode/managed-settings.json` on macOS, `/etc/claude-code/managed-settings.json` on Linux): `{ "env": { "CKB_TELEMETRY": "off" } }`. Managed settings take precedence over user settings. |

`codebase-kb-engine telemetry status` shows the current state, the endpoint and the last send result. Each send waits at most 4 seconds; its outcome (time, HTTP status or error, profile; never the payload) is appended to `telemetry.log` in the state directory, which keeps the last 200 lines. Reports go over HTTPS to a relay that validates them against a strict allowlist and keeps no IP addresses.
