#!/usr/bin/env bash
#
# Verify Zoom bot join for same-account dev (SDK app owner hosts the meeting).
#
# Prerequisites:
#   - Stack up (make up / docker compose), vexa-bot:dev built, .env has bot + Zoom SDK vars.
#   - Start a Zoom meeting as the SAME Zoom user tied to your Meeting SDK app.
#   - API key for a Vexa user (dashboard or admin-created token).
#
# Usage:
#   export VEXA_API_KEY='your-api-key'
#   ./testing/verify_zoom_same_account_join.sh 81165570042
#   ./testing/verify_zoom_same_account_join.sh 81165570042 'your-passcode'
#
# Optional env:
#   ZOOM_MEETING_URL   — if set, sent as meeting_url (wins over passcode-only URL build).
#                       Put export and the script on separate lines; a glued line like
#                       export ZOOM_MEETING_URL='...pwd=.1'./this_script.sh corrupts pwd=.
#   VERIFY_TIMEOUT_SEC — default 360 (waiting-room admit often exceeds 3 minutes)
#   VERIFY_POLL_SEC    — default 3
#   BOT_NAME             — default VexaVerifyBot
#   API_GATEWAY_HOST_PORT — default from .env or 8056
#   VERIFY_RECORDING_ENABLED — default true (POST /bots recording_enabled; false skips WAV upload)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

API_KEY="${VEXA_API_KEY:-${VERIFY_API_KEY:-}}"
if [[ -z "$API_KEY" ]]; then
  echo "ERROR: Set VEXA_API_KEY (or VERIFY_API_KEY) to a valid user API token." >&2
  exit 1
fi

NATIVE_ID="${1:-}"
if [[ -z "$NATIVE_ID" ]]; then
  echo "Usage: $0 <zoom_meeting_number_9_11_digits> [passcode]" >&2
  exit 1
fi

PASSCODE="${2:-${ZOOM_PASSCODE:-}}"
PASSCODE="${PASSCODE#"${PASSCODE%%[![:space:]]*}"}"
PASSCODE="${PASSCODE%"${PASSCODE##*[![:space:]]}"}"

VERIFY_TIMEOUT_SEC="${VERIFY_TIMEOUT_SEC:-360}"
VERIFY_POLL_SEC="${VERIFY_POLL_SEC:-3}"
BOT_NAME="${BOT_NAME:-VexaVerifyBot}"

VERIFY_RECORDING_ENABLED="${VERIFY_RECORDING_ENABLED:-true}"
_verify_rec_lc="$(printf '%s' "$VERIFY_RECORDING_ENABLED" | tr '[:upper:]' '[:lower:]')"
if [[ "$_verify_rec_lc" == "false" || "$_verify_rec_lc" == "0" || "$_verify_rec_lc" == "no" ]]; then
  _REC_JSON="false"
else
  _REC_JSON="true"
fi
unset _verify_rec_lc

if [[ -n "${ZOOM_MEETING_URL:-}" ]]; then
  ZOOM_MEETING_URL="${ZOOM_MEETING_URL#"${ZOOM_MEETING_URL%%[![:space:]]*}"}"
  ZOOM_MEETING_URL="${ZOOM_MEETING_URL%"${ZOOM_MEETING_URL##*[![:space:]]}"}"
  # Broken shell line: ...pwd=xxx.1./path/to/script.sh — Zoom pwd must not contain ./
  if [[ "$ZOOM_MEETING_URL" =~ [\?\&]pwd=([^&]+) ]]; then
    _raw_pwd="${BASH_REMATCH[1]}"
    if [[ "$_raw_pwd" == *"./"* ]]; then
      _clean_pwd="${_raw_pwd%%./}"
      ZOOM_MEETING_URL="${ZOOM_MEETING_URL//$_raw_pwd/$_clean_pwd}"
      echo "WARN: Fixed ZOOM_MEETING_URL (trimmed junk after pwd=). Use a newline after export, then run this script." >&2
    fi
  fi
  unset _raw_pwd _clean_pwd 2>/dev/null || true
fi

API_GATEWAY_HOST_PORT=""
if [[ -f .env ]]; then
  API_GATEWAY_HOST_PORT=$(grep -E '^[[:space:]]*API_GATEWAY_HOST_PORT=' .env | head -1 | cut -d= -f2- | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//')
fi
API_GATEWAY_HOST_PORT="${API_GATEWAY_HOST_PORT:-8056}"
BASE_URL="http://localhost:${API_GATEWAY_HOST_PORT}"

if ! command -v curl &>/dev/null; then
  echo "ERROR: curl is required." >&2
  exit 1
fi
if ! command -v jq &>/dev/null; then
  echo "ERROR: jq is required." >&2
  exit 1
fi

if [[ ! "$NATIVE_ID" =~ ^[0-9]{9,11}$ ]]; then
  echo "ERROR: Zoom meeting number must be 9-11 digits (got: $NATIVE_ID)" >&2
  exit 1
fi

echo "Base URL: $BASE_URL"
echo "Meeting:  zoom / $NATIVE_ID"
echo "Timeout:  ${VERIFY_TIMEOUT_SEC}s (poll every ${VERIFY_POLL_SEC}s)"
echo "Recording: POST recording_enabled=$_REC_JSON (set VERIFY_RECORDING_ENABLED=false to skip)"
echo ""

# Build POST body
if [[ -n "${ZOOM_MEETING_URL:-}" ]]; then
  BODY=$(jq -n \
    --arg id "$NATIVE_ID" \
    --arg bn "$BOT_NAME" \
    --arg url "$ZOOM_MEETING_URL" \
    --argjson recording_enabled "$_REC_JSON" \
    '{platform:"zoom", native_meeting_id:$id, bot_name:$bn, meeting_url:$url, transcribe_enabled:true, recording_enabled:$recording_enabled}')
else
  if [[ -n "$PASSCODE" ]]; then
    BODY=$(jq -n \
      --arg id "$NATIVE_ID" \
      --arg bn "$BOT_NAME" \
      --arg pc "$PASSCODE" \
      --argjson recording_enabled "$_REC_JSON" \
      '{platform:"zoom", native_meeting_id:$id, bot_name:$bn, passcode:$pc, transcribe_enabled:true, recording_enabled:$recording_enabled}')
  else
    BODY=$(jq -n \
      --arg id "$NATIVE_ID" \
      --arg bn "$BOT_NAME" \
      --argjson recording_enabled "$_REC_JSON" \
      '{platform:"zoom", native_meeting_id:$id, bot_name:$bn, transcribe_enabled:true, recording_enabled:$recording_enabled}')
  fi
fi

TMP="$(mktemp)"
HTTP=$(curl -s -o "$TMP" -w "%{http_code}" -X POST \
  -H "Content-Type: application/json" \
  -H "X-API-Key: $API_KEY" \
  -d "$BODY" \
  "$BASE_URL/bots")

if [[ "$HTTP" -lt 200 || "$HTTP" -ge 300 ]]; then
  echo "ERROR: POST /bots failed HTTP $HTTP" >&2
  cat "$TMP" >&2
  if [[ "$HTTP" == "409" ]]; then
    echo "" >&2
    echo "Hint: A non-terminal meeting already exists for this Zoom id. Stop it first, e.g.:" >&2
    echo "  curl -s -X DELETE -H \"X-API-Key: \$VEXA_API_KEY\" \"$BASE_URL/bots/zoom/$NATIVE_ID\"" >&2
  fi
  rm -f "$TMP"
  exit 1
fi

MEETING_DB_ID=$(jq -r '.id // empty' "$TMP")
if [[ -z "$MEETING_DB_ID" || "$MEETING_DB_ID" == "null" ]]; then
  echo "ERROR: POST /bots response missing id" >&2
  cat "$TMP" >&2
  rm -f "$TMP"
  exit 1
fi

echo "Requested bot; meeting record id=$MEETING_DB_ID"
echo "In Zoom: admit the bot from the waiting room if prompted."
echo ""

rm -f "$TMP"

deadline=$((SECONDS + VERIFY_TIMEOUT_SEC))
last_status=""
verify_loop_start=$SECONDS
last_wait_hint_at=$verify_loop_start

while (( SECONDS < deadline )); do
  LIST_TMP="$(mktemp)"
  H=$(curl -s -o "$LIST_TMP" -w "%{http_code}" -H "X-API-Key: $API_KEY" "$BASE_URL/meetings")
  if [[ "$H" != "200" ]]; then
    echo "WARN: GET /meetings HTTP $H (retrying...)" >&2
    rm -f "$LIST_TMP"
    sleep "$VERIFY_POLL_SEC"
    continue
  fi

  row=$(jq -c --argjson mid "$MEETING_DB_ID" '.meetings[] | select(.id == $mid)' "$LIST_TMP" | head -1)
  rm -f "$LIST_TMP"

  if [[ -z "$row" ]]; then
    echo "WARN: meeting id $MEETING_DB_ID not in /meetings yet (retrying...)" >&2
    sleep "$VERIFY_POLL_SEC"
    continue
  fi

  st=$(echo "$row" | jq -r '.status')
  if [[ "$st" != "$last_status" ]]; then
    echo "  status: $st"
    last_status="$st"
  fi

  if [[ "$st" == "joining" || "$st" == "awaiting_admission" ]]; then
    if (( SECONDS - last_wait_hint_at >= 60 )); then
      echo "  note: still $st — as host in Zoom, admit \"$BOT_NAME\" from the waiting room (Participants), or turn off waiting room for this test." >&2
      last_wait_hint_at=$SECONDS
    fi
  fi

  if [[ "$st" == "active" ]]; then
    echo ""
    echo "PASS: Bot reached status active (same-account join path is working for this run)."
    if [[ "$_REC_JSON" == "true" ]]; then
      echo "With local STORAGE_BACKEND, WAVs appear under vexa-test/data/recordings/recordings/<user_id>/... after upload."
    fi
    echo "Stop the bot when done: curl -X DELETE -H \"X-API-Key: ...\" $BASE_URL/bots/zoom/$NATIVE_ID"
    exit 0
  fi

  if [[ "$st" == "failed" ]]; then
    echo ""
    echo "FAIL: Meeting ended in failed." >&2
    echo "$row" | jq '.' >&2
    url=$(echo "$row" | jq -r '.constructed_meeting_url // empty')
    if [[ -n "$url" ]] && [[ "$url" != *"pwd="* ]] && [[ -z "${ZOOM_MEETING_URL:-}" ]] && [[ -z "$PASSCODE" ]]; then
      echo "" >&2
      echo "Hint: join URL has no passcode (no pwd=). If the meeting requires one, run:" >&2
      echo "  $0 $NATIVE_ID 'your-passcode'" >&2
      echo "or set ZOOM_MEETING_URL to the full invite link (with pwd=)." >&2
    fi
    msg=$(echo "$row" | jq -r '.data.error_details // empty' 2>/dev/null || true)
    if echo "$msg" | grep -q 'code 63'; then
      echo "" >&2
      echo "Zoom SDK code 63 usually means Zoom blocked the join (often 'external' meeting vs your SDK app," >&2
      echo "or missing/invalid OBF for that host). Confirm the host Zoom account OWNS the Meeting SDK app" >&2
      echo "that supplies ZOOM_CLIENT_ID/SECRET, and see docs/zoom-app-setup.md." >&2
    fi
    exit 1
  fi

  sleep "$VERIFY_POLL_SEC"
done

echo ""
echo "TIMEOUT: No active status within ${VERIFY_TIMEOUT_SEC}s (last seen: ${last_status:-unknown})." >&2
echo "Common causes: waiting room (admit the bot), wrong meeting passcode, or Zoom still connecting." >&2
echo "Try VERIFY_TIMEOUT_SEC=600, or check bot logs: docker ps -q --filter ancestor=vexa-bot:dev | xargs docker logs --tail 80" >&2
echo "Stop a stuck bot: curl -s -X DELETE -H \"X-API-Key: \$VEXA_API_KEY\" \"$BASE_URL/bots/zoom/$NATIVE_ID\"" >&2
exit 2
