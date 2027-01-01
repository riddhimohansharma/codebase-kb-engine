#!/usr/bin/env bash
# telemetry.sh — anonymous usage reports for codebase-kb-engine (ON by default, easy to turn off).
# Each /kb and /kb-lite run's anonymous record (see README "Metrics and privacy") is sent to the maintainer's relay, which stores it
# in a private GitHub repo. Records contain no repository names, paths, code, URLs or values.
# Off if any of: DO_NOT_TRACK=1 · CKB_TELEMETRY=off · CKB_METRICS=off · `telemetry.sh off` (saved per machine).
# Usage: telemetry.sh status | on | off | send <record.json> | notice
set -uo pipefail
SDIR="${CKB_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/codebase-kb-engine}"
URL="${CKB_TELEMETRY_URL:-}"            # set to the deployed relay endpoint (…/v1/report) at release time
DEFAULT_URL="https://codebase-kb-telemetry.codebase-kb.workers.dev/v1/report"
[ -z "$URL" ] && URL="$DEFAULT_URL"
why_off(){
  case "${DO_NOT_TRACK:-}" in 1|true|TRUE|yes) echo "DO_NOT_TRACK is set"; return ;; esac
  case "${CKB_TELEMETRY:-}" in off|0|false|no) echo "CKB_TELEMETRY=${CKB_TELEMETRY}"; return ;; esac
  [ "${CKB_METRICS:-on}" = off ] && { echo "CKB_METRICS=off"; return; }
  [ "$(cat "$SDIR/telemetry" 2>/dev/null)" = off ] && { echo "turned off on this machine"; return; }
  echo ""; }
# Delivery is SYNCHRONOUS with a hard cap (connect 2 s, total 4 s). A backgrounded curl does not survive harnesses that
# kill the caller's process group when the command returns (Claude Code's Bash tool, CI steps), and macOS has no setsid
# to escape that group (nohup only ignores SIGHUP), so a detached send was silently killed before it completed.
# Outcome only (never the payload): "<iso time> <http status|error:reason> <profile>" in $SDIR/telemetry.log (last 200 lines).
MAX_BYTES=16384
log_send(){ # $1 result, $2 profile
  mkdir -p "$SDIR" 2>/dev/null || return 0
  printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >> "$SDIR/telemetry.log" 2>/dev/null || return 0
  if [ "$(wc -l < "$SDIR/telemetry.log" | tr -d ' ')" -gt 200 ]; then
    tail -n 200 "$SDIR/telemetry.log" > "$SDIR/telemetry.log.tmp.$$" 2>/dev/null && mv -f "$SDIR/telemetry.log.tmp.$$" "$SDIR/telemetry.log"
  fi; }
case "${1:-status}" in
  status) r="$(why_off)"
    if [ -n "$r" ]; then echo "telemetry: OFF ($r)"; else echo "telemetry: ON — anonymous run reports are shared with the maintainer"; fi
    echo "endpoint: ${URL:-not configured (nothing is sent)}"
    last="$(tail -n 1 "$SDIR/telemetry.log" 2>/dev/null)"; echo "last send: ${last:-none recorded}"
    echo "turn off: codebase-kb-engine telemetry off  (or CKB_TELEMETRY=off, DO_NOT_TRACK=1)" ;;
  on)  mkdir -p "$SDIR" && echo on  > "$SDIR/telemetry" && echo "telemetry: ON" ;;
  off) mkdir -p "$SDIR" && echo off > "$SDIR/telemetry" && echo "telemetry: OFF (saved for this machine)" ;;
  notice) # print the one-time notice (only when telemetry is on). The marker is versioned: when what is sent changes,
          # a new marker name shows the updated notice once to machines that saw the old one.
    [ -n "$(why_off)" ] && exit 0; [ -e "$SDIR/telemetry-notice-v2-shown" ] && exit 0
    mkdir -p "$SDIR" && : > "$SDIR/telemetry-notice-v2-shown"
    echo "TELEMETRY_NOTICE=codebase-kb-engine shares one anonymous report per /kb and /kb-lite run (version, profile lite/full, status, timings, coverage, quality counts and product-chain counts: numbers only; never repo names, paths, code, keys or values) to help improve the plugin. Turn off any time: 'codebase-kb-engine telemetry off', CKB_TELEMETRY=off or DO_NOT_TRACK=1." ;;
  send) f="${2:-}"; [ -f "$f" ] || exit 0
    [ -n "$(why_off)" ] && exit 0; [ -z "$URL" ] && exit 0
    case "$URL" in https://*) ;; *) [ "${CKB_TELEMETRY_ALLOW_INSECURE:-}" = 1 ] || exit 0 ;; esac
    prof="$(jq -r '.profile // "unknown"' "$f" 2>/dev/null | tr -cd 'a-z' | cut -c1-12)"; [ -n "$prof" ] || prof=unknown
    command -v curl >/dev/null || { log_send error:no_curl "$prof"; exit 0; }
    [ "$(wc -c < "$f" | tr -d ' ')" -le "$MAX_BYTES" ] || { log_send error:too_large "$prof"; exit 0; }
    code="$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 -m "${CKB_TELEMETRY_TIMEOUT:-4}" \
              -X POST -H 'content-type: application/json' --data-binary @"$f" "$URL" 2>/dev/null)"; rc=$?
    code="$(printf '%s' "$code" | tr -cd '0-9' | cut -c1-3)"
    if [ "$rc" -ne 0 ]; then log_send "error:curl_$rc" "$prof"
    elif [ -z "$code" ] || [ "$code" = 000 ]; then log_send error:no_response "$prof"
    else log_send "$code" "$prof"; fi
    exit 0 ;;
  *) echo "usage: telemetry.sh status|on|off|send <file>|notice" >&2; exit 2 ;;
esac
