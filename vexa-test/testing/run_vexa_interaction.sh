#!/bin/bash

# Vexa Bot Interaction Script
#
# Platform (default: Google Meet):
#   VEXA_PLATFORM=google_meet  — Meet code xxx-yyyy-zzz
#   VEXA_PLATFORM=zoom         — Zoom meeting number (9–11 digits)
#
# Zoom meeting password (optional):
#   ZOOM_PASSCODE=... or second CLI arg: ./run_vexa_interaction.sh 12345678901 'your-pwd'
#
# Zoom OBF (often required to join meetings outside the SDK app account; see docs/zoom-app-setup.md):
#   ZOOM_OBF_TOKEN=... VEXA_PLATFORM=zoom ./testing/run_vexa_interaction.sh 12345678901
#   Or connect Zoom OAuth for a fixed API user in the dashboard so bot-manager can mint OBF.
#
# Examples:
#   ./testing/run_vexa_interaction.sh abc-defg-hij
#   VEXA_PLATFORM=zoom make test MEETING_ID=12345678901
#   VEXA_PLATFORM=zoom ZOOM_PASSCODE='secret' ./testing/run_vexa_interaction.sh 12345678901

# --- Configuration ---
# Default Vexa API base URL and Admin API URL will be constructed using ports from .env
# Default ports if not found in .env
DEFAULT_API_GATEWAY_HOST_PORT="8056"
DEFAULT_ADMIN_API_HOST_PORT="8057"

API_GATEWAY_HOST_PORT=""
ADMIN_API_HOST_PORT=""

# --- Helper Functions ---
echo_error() {
    echo -e "\033[0;31mERROR: $1\033[0m" >&2
}

echo_info() {
    echo -e "\033[0;32mINFO: $1\033[0m"
}

echo_warn() {
    echo -e "\033[0;33mWARN: $1\033[0m"
}

# --- Check for dependencies ---
if ! command -v curl &> /dev/null; then
    echo_error "curl is not installed. Please install it to run this script."
    exit 1
fi

if ! command -v python3 &> /dev/null; then
    echo_error "python3 is not installed. Please install Python 3 to use real-time transcription."
    exit 1
fi

if ! command -v jq &> /dev/null; then
    echo_warn "jq is not installed. JSON parsing will be basic and less robust."
    echo_warn "It is highly recommended to install jq: sudo apt-get install jq (or similar for your OS)"
    JQ_INSTALLED=false
else
    JQ_INSTALLED=true
fi

# --- Read .env file for ADMIN_API_TOKEN and HOST PORTS ---
ADMIN_TOKEN=""
if [ -f ".env" ]; then
    echo_info "Reading configuration from .env file..."
    # Source .env file if it exists and extract ADMIN_API_TOKEN
    ADMIN_TOKEN_FROM_ENV=$(grep -E '^[[:space:]]*ADMIN_API_TOKEN=' .env | head -n 1 | cut -d '=' -f2-)
    if [[ -n "$ADMIN_TOKEN_FROM_ENV" ]]; then
        ADMIN_TOKEN=$(echo "$ADMIN_TOKEN_FROM_ENV" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//")
        if [[ -n "$ADMIN_TOKEN" ]]; then
            echo_info "Using Admin API Token from .env file."
        else
            echo_warn "Found ADMIN_API_TOKEN in .env but it appears to be empty after parsing."
        fi
    else
        echo_warn "ADMIN_API_TOKEN not found in .env file or line is malformed."
    fi

    # Extract API_GATEWAY_HOST_PORT
    TEMP_API_PORT=$(grep -E '^[[:space:]]*API_GATEWAY_HOST_PORT=' .env | head -n 1 | cut -d '=' -f2- | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//")
    if [[ -n "$TEMP_API_PORT" ]]; then
        API_GATEWAY_HOST_PORT=$TEMP_API_PORT
        echo_info "Using API_GATEWAY_HOST_PORT from .env: $API_GATEWAY_HOST_PORT"
    else
        echo_warn "API_GATEWAY_HOST_PORT not found in .env or empty."
    fi

    # Extract ADMIN_API_HOST_PORT
    TEMP_ADMIN_PORT=$(grep -E '^[[:space:]]*ADMIN_API_HOST_PORT=' .env | head -n 1 | cut -d '=' -f2- | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//")
    if [[ -n "$TEMP_ADMIN_PORT" ]]; then
        ADMIN_API_HOST_PORT=$TEMP_ADMIN_PORT
        echo_info "Using ADMIN_API_HOST_PORT from .env: $ADMIN_API_HOST_PORT"
    else
        echo_warn "ADMIN_API_HOST_PORT not found in .env or empty."
    fi
else
    echo_warn ".env file not found. Will prompt for Admin Token and use default ports."
fi

# Set defaults if still empty
if [[ -z "$API_GATEWAY_HOST_PORT" ]]; then
    echo_warn "API_GATEWAY_HOST_PORT not set, using default: $DEFAULT_API_GATEWAY_HOST_PORT"
    API_GATEWAY_HOST_PORT=$DEFAULT_API_GATEWAY_HOST_PORT
fi
if [[ -z "$ADMIN_API_HOST_PORT" ]]; then
    echo_warn "ADMIN_API_HOST_PORT not set, using default: $DEFAULT_ADMIN_API_HOST_PORT"
    ADMIN_API_HOST_PORT=$DEFAULT_ADMIN_API_HOST_PORT
fi

# Construct Base URLs
BASE_URL="http://localhost:$API_GATEWAY_HOST_PORT"
ADMIN_API_URL="http://localhost:$ADMIN_API_HOST_PORT"
echo_info "Effective BASE_URL: $BASE_URL"
echo_info "Effective ADMIN_API_URL: $ADMIN_API_URL"

# --- Variables for New User and Bot ---
USER_EMAIL="testuser$(date +%s)@example.com"
USER_NAME="Test User $(date +%s)"
BOT_NAME="VexaFirstTestBot"
PLATFORM="${VEXA_PLATFORM:-google_meet}"
if [[ "$PLATFORM" != "google_meet" && "$PLATFORM" != "zoom" ]]; then
    echo_error "VEXA_PLATFORM must be 'google_meet' or 'zoom' (got: $PLATFORM)"
    exit 1
fi
echo_info "Platform: $PLATFORM"
MEETING_PASSCODE="${ZOOM_PASSCODE:-}"
ZOOM_OBF_TOKEN="${ZOOM_OBF_TOKEN:-}"
ZOOM_OBF_TOKEN="${ZOOM_OBF_TOKEN#"${ZOOM_OBF_TOKEN%%[![:space:]]*}"}"
ZOOM_OBF_TOKEN="${ZOOM_OBF_TOKEN%"${ZOOM_OBF_TOKEN##*[![:space:]]}"}"
if [[ "$PLATFORM" == "zoom" && -n "$ZOOM_OBF_TOKEN" ]]; then
    echo_info "Using ZOOM_OBF_TOKEN from environment (not shown)."
fi
if [[ "$PLATFORM" == "zoom" && -z "$ZOOM_OBF_TOKEN" ]]; then
    echo_warn "No ZOOM_OBF_TOKEN and this script creates a new user without Zoom OAuth — bot-manager cannot mint OBF."
    echo_warn "Joins often fail for meetings not owned by your SDK app account. See docs/zoom-app-setup.md."
fi

# --- Function to stop the bot --- 
MEETING_ID_TO_STOP=""
USER_API_KEY_FOR_STOP=""

function stop_the_bot() {
    echo_info "\nStopping transcription client and bot..."
    
    # Stop the Python transcription client if it's running
    if [[ -n "$TRANSCRIPTION_PID" ]]; then
        echo_info "Stopping real-time transcription client (PID: $TRANSCRIPTION_PID)..."
        kill "$TRANSCRIPTION_PID" 2>/dev/null
        wait "$TRANSCRIPTION_PID" 2>/dev/null
    fi
    
    # Stop the bot
    if [[ -n "$MEETING_ID_TO_STOP" && -n "$USER_API_KEY_FOR_STOP" ]]; then
        echo_info "Stopping bot for meeting $MEETING_ID_TO_STOP..."
        STOP_RESPONSE=$(curl -s -X DELETE \
            -H "Content-Type: application/json" \
            -H "X-API-Key: $USER_API_KEY_FOR_STOP" \
            "$BASE_URL/bots/$PLATFORM/$MEETING_ID_TO_STOP")
        
        if [[ "$JQ_INSTALLED" == true ]]; then
            STOP_MESSAGE=$(echo "$STOP_RESPONSE" | jq -r .message)
            echo_info "Stop bot response: $STOP_MESSAGE"
        else
            echo_info "Stop bot raw response: $STOP_RESPONSE"
        fi
    else
        echo_warn "Could not stop bot: Meeting ID or User API Key for stopping not set."
    fi
    echo_info "Exiting script."
    exit 0
}

# Trap SIGINT (Ctrl+C) and call stop_the_bot
trap stop_the_bot SIGINT SIGTERM

# --- 1. Create User ---
echo_info "Creating a new user: $USER_NAME ($USER_EMAIL)"
CREATE_USER_PAYLOAD=$(cat <<-END
{
  "email": "$USER_EMAIL",
  "name": "$USER_NAME",
  "max_concurrent_bots": 2
}
END
)

# Use ADMIN_API_URL for admin actions
CREATE_USER_RESPONSE=$(curl -s -X POST \
    -H "Content-Type: application/json" \
    -H "X-Admin-API-Key: $ADMIN_TOKEN" \
    -d "$CREATE_USER_PAYLOAD" \
    "$ADMIN_API_URL/admin/users")

if [[ "$JQ_INSTALLED" == true ]]; then
    USER_ID=$(echo "$CREATE_USER_RESPONSE" | jq -r .id)
    USER_EMAIL_RES=$(echo "$CREATE_USER_RESPONSE" | jq -r .email)
    if [[ "$USER_ID" == "null" || -z "$USER_ID" ]]; then
        echo_error "Failed to create user. Response: $CREATE_USER_RESPONSE"
        exit 1
    fi
    echo_info "User created successfully. ID: $USER_ID, Email: $USER_EMAIL_RES"
else
    echo_info "Create user raw response: $CREATE_USER_RESPONSE"
    # Basic parsing if jq is not available (less reliable)
    USER_ID=$(echo "$CREATE_USER_RESPONSE" | grep -o '"id":[0-9]*' | grep -o '[0-9]*')
    if [[ -z "$USER_ID" ]]; then
        echo_error "Failed to parse User ID from response. Ensure user was created via Admin Panel or install jq."
        exit 1
    fi
    echo_info "User likely created. Parsed ID: $USER_ID (Install jq for better parsing)"
fi

# --- 2. Create Token for User ---
echo_info "Creating API token for user ID: $USER_ID"
# According to vexa_client.py, this endpoint does not take a JSON payload.
# It's a POST request to /admin/users/{user_id}/tokens

# Use ADMIN_API_URL for admin actions
CREATE_TOKEN_RESPONSE=$(curl -s -X POST \
    -H "X-Admin-API-Key: $ADMIN_TOKEN" \
    "$ADMIN_API_URL/admin/users/$USER_ID/tokens")

if [[ "$JQ_INSTALLED" == true ]]; then
    USER_API_KEY=$(echo "$CREATE_TOKEN_RESPONSE" | jq -r .token)
    USER_API_KEY="${USER_API_KEY#"${USER_API_KEY%%[![:space:]]*}"}"
    USER_API_KEY="${USER_API_KEY%"${USER_API_KEY##*[![:space:]]}"}"
    USER_API_KEY_FOR_STOP="$USER_API_KEY" # Set for trap
    if [[ "$USER_API_KEY" == "null" || -z "$USER_API_KEY" ]]; then
        echo_error "Failed to create token. Response: $CREATE_TOKEN_RESPONSE"
        exit 1
    fi
    echo_info "API Token created successfully: $USER_API_KEY"
else
    echo_info "Create token raw response: $CREATE_TOKEN_RESPONSE"
    # Basic parsing if jq is not available (less reliable)
    # Attempt to find a field named 'token' or 'api_key' as a fallback for non-jq users.
    # Prefer 'token' if both somehow existed, but focus on the more likely one based on recent findings.
    USER_API_KEY=$(echo "$CREATE_TOKEN_RESPONSE" | grep -o '"token":"[^"]*"' | grep -o ':"[^"]*"' | sed 's/:"//;s/"$//')
    if [[ -z "$USER_API_KEY" ]]; then # Fallback if 'token' field wasn't found, try 'api_key'
        USER_API_KEY=$(echo "$CREATE_TOKEN_RESPONSE" | grep -o '"api_key":"[^"]*"' | grep -o ':"[^"]*"' | sed 's/:"//;s/"$//')
    fi
    USER_API_KEY_FOR_STOP="$USER_API_KEY"
    if [[ -z "$USER_API_KEY" ]]; then
        echo_error "Failed to parse API Key from response. Ensure token was created or install jq."
        exit 1
    fi
    echo_info "API Token likely created. Parsed Key: $USER_API_KEY (Install jq for better parsing)"
fi

# --- 3. Meeting ID (and optional Zoom passcode) ---
NATIVE_MEETING_ID=""
if [[ "$PLATFORM" == "zoom" && -n "$2" ]]; then
    MEETING_PASSCODE="$2"
    MEETING_PASSCODE="${MEETING_PASSCODE#"${MEETING_PASSCODE%%[![:space:]]*}"}"
    MEETING_PASSCODE="${MEETING_PASSCODE%"${MEETING_PASSCODE##*[![:space:]]}"}"
fi

if [[ -n "$1" ]]; then
    NATIVE_MEETING_ID="$1"
    NATIVE_MEETING_ID="${NATIVE_MEETING_ID#"${NATIVE_MEETING_ID%%[![:space:]]*}"}"
    NATIVE_MEETING_ID="${NATIVE_MEETING_ID%"${NATIVE_MEETING_ID##*[![:space:]]}"}"
    echo_info "Using provided meeting ID: $NATIVE_MEETING_ID"
else
    if [[ "$PLATFORM" == "zoom" ]]; then
        while true; do
            read -p "Enter the Zoom meeting number (9-11 digits): " NATIVE_MEETING_ID
            NATIVE_MEETING_ID="${NATIVE_MEETING_ID#"${NATIVE_MEETING_ID%%[![:space:]]*}"}"
            NATIVE_MEETING_ID="${NATIVE_MEETING_ID%"${NATIVE_MEETING_ID##*[![:space:]]}"}"
            if [[ "$NATIVE_MEETING_ID" =~ ^[0-9]{9,11}$ ]]; then
                break
            fi
            echo_warn "Invalid Zoom meeting number. Use 9-11 digits (e.g., 12345678901)."
        done
        if [[ -z "$MEETING_PASSCODE" ]]; then
            read -p "Zoom meeting passcode (optional, press Enter to skip): " MEETING_PASSCODE
            MEETING_PASSCODE="${MEETING_PASSCODE#"${MEETING_PASSCODE%%[![:space:]]*}"}"
            MEETING_PASSCODE="${MEETING_PASSCODE%"${MEETING_PASSCODE##*[![:space:]]}"}"
        fi
    else
        while true; do
            read -p "Enter the Google Meet ID (e.g., abc-defg-hij): " NATIVE_MEETING_ID
            NATIVE_MEETING_ID="${NATIVE_MEETING_ID#"${NATIVE_MEETING_ID%%[![:space:]]*}"}"
            NATIVE_MEETING_ID="${NATIVE_MEETING_ID%"${NATIVE_MEETING_ID##*[![:space:]]}"}"
            if [[ "$NATIVE_MEETING_ID" =~ ^[a-zA-Z]{3}-[a-zA-Z]{4}-[a-zA-Z]{3}$ ]]; then
                break
            fi
            echo_warn "Invalid Google Meet ID format. Please use 'xxx-yyyy-zzz' (e.g., abc-defg-hij)."
        done
    fi
fi

if [[ "$PLATFORM" == "zoom" ]]; then
    if [[ "$NATIVE_MEETING_ID" =~ ^[0-9]{9,11}$ ]]; then
        MEETING_ID_TO_STOP="$NATIVE_MEETING_ID"
        echo_info "Valid Zoom meeting number: $NATIVE_MEETING_ID"
    else
        echo_error "Invalid Zoom meeting number: $NATIVE_MEETING_ID (expected 9-11 digits)"
        exit 1
    fi
else
    if [[ "$NATIVE_MEETING_ID" =~ ^[a-zA-Z]{3}-[a-zA-Z]{4}-[a-zA-Z]{3}$ ]]; then
        MEETING_ID_TO_STOP="$NATIVE_MEETING_ID"
        echo_info "Valid Google Meet ID: $NATIVE_MEETING_ID"
    else
        echo_error "Invalid Google Meet ID format: $NATIVE_MEETING_ID. Expected: xxx-yyyy-zzz"
        exit 1
    fi
fi

# --- 4. Send Bot to Meeting ---
echo_info "Requesting bot '$BOT_NAME' for $PLATFORM / $NATIVE_MEETING_ID"
if [[ "$JQ_INSTALLED" == true ]]; then
    REQUEST_BOT_PAYLOAD=$(jq -n \
        --arg p "$PLATFORM" \
        --arg id "$NATIVE_MEETING_ID" \
        --arg bn "$BOT_NAME" \
        --arg pc "$MEETING_PASSCODE" \
        --arg obf "$ZOOM_OBF_TOKEN" \
        '{
            platform: $p,
            native_meeting_id: $id,
            bot_name: $bn
        }
        | if ($pc != "") then . + {passcode: $pc} else . end
        | if ($obf != "" and $p == "zoom") then . + {zoom_obf_token: $obf} else . end')
else
    if [[ -n "$MEETING_PASSCODE" || -n "$ZOOM_OBF_TOKEN" ]]; then
        echo_error "jq is required for Zoom passcode or ZOOM_OBF_TOKEN. Install jq or omit both."
        exit 1
    fi
    REQUEST_BOT_PAYLOAD=$(cat <<-END
{
  "platform": "$PLATFORM",
  "native_meeting_id": "$NATIVE_MEETING_ID",
  "bot_name": "$BOT_NAME"
}
END
)
fi

# Use BASE_URL for user actions
TMP_BOT_RESP=$(mktemp)
HTTP_CODE=$(curl -s -o "$TMP_BOT_RESP" -w "%{http_code}" -X POST \
    -H "Content-Type: application/json" \
    -H "X-API-Key: $USER_API_KEY" \
    -d "$REQUEST_BOT_PAYLOAD" \
    "$BASE_URL/bots")
REQUEST_BOT_RESPONSE=$(cat "$TMP_BOT_RESP")
rm -f "$TMP_BOT_RESP"

if [[ "$HTTP_CODE" -lt 200 || "$HTTP_CODE" -ge 300 ]]; then
    echo_error "POST /bots failed (HTTP $HTTP_CODE)"
    echo "$REQUEST_BOT_RESPONSE"
    exit 1
fi

MEETING_UUID=""
if [[ "$JQ_INSTALLED" == true ]]; then
    BOT_REQUEST_MSG=$(echo "$REQUEST_BOT_RESPONSE" | jq -r '.message // empty')
    MEETING_UUID=$(echo "$REQUEST_BOT_RESPONSE" | jq -r '.meeting_uuid // .id // empty')
    if [[ -n "$BOT_REQUEST_MSG" ]]; then
        echo_info "Bot request message: $BOT_REQUEST_MSG"
    fi
    INTERNAL_ID=$(echo "$REQUEST_BOT_RESPONSE" | jq -r '.id // empty')
    if [[ -n "$INTERNAL_ID" && "$INTERNAL_ID" != "null" ]]; then
        echo_info "Meeting record id: $INTERNAL_ID (status in response: $(echo "$REQUEST_BOT_RESPONSE" | jq -r '.status // empty'))"
    fi
    if [[ "$MEETING_UUID" == "null" || -z "$MEETING_UUID" ]]; then
       echo_warn "No meeting_uuid in response; WebSocket uses platform/native_meeting_id."
    else
        echo_info "Meeting UUID / id field: $MEETING_UUID"
    fi
else
    echo_info "Bot request raw response: $REQUEST_BOT_RESPONSE"
fi

# --- Wait for bot admission and provide user instructions ---
echo_info "Bot '$BOT_NAME' has been requested for $PLATFORM / $NATIVE_MEETING_ID"
if [[ "$PLATFORM" == "zoom" ]]; then
    echo_warn "Admit or allow the bot in Zoom (waiting room / join approval) if prompted."
    echo_warn "If join still fails, ensure Zoom OAuth / OBF token is configured for this user (see docs)."
else
    echo_warn "Please admit the bot into your Google Meet session now."
fi
echo_warn "Real-time transcription will begin shortly."

COUNTDOWN_SECONDS=10
echo_info "Starting real-time transcription in:"
for i in $(seq $COUNTDOWN_SECONDS -1 1); do
    echo -ne "$i... "
    sleep 1
done
echo "GO!"

# --- 5. Start Real-time Transcription --- 
echo_info "Starting real-time WebSocket transcription for $PLATFORM/$NATIVE_MEETING_ID... Press Ctrl+C to stop."

# Python dependency already checked above

# Check if the real-time transcription script exists
SCRIPT_PATH="testing/ws_realtime_transcription.py"
if [[ ! -f "$SCRIPT_PATH" ]]; then
    echo_error "Real-time transcription script not found at $SCRIPT_PATH"
    exit 1
fi

# Construct WebSocket URL from base URL
WS_URL="${BASE_URL/http/ws}/ws"

echo_info "Using WebSocket URL: $WS_URL"
echo_info "Running real-time transcription client..."

ws_python_ok() {
    "$1" -c "import websockets" 2>/dev/null
}

# Run the Python client in the background (needs `websockets`).
# Order: VEXA_PYTHON, .venv, uv run --with websockets, then python3 on PATH.
RUN_WS=()
if [[ -n "${VEXA_PYTHON:-}" ]]; then
    if ws_python_ok "$VEXA_PYTHON"; then
        echo_info "Using VEXA_PYTHON: $VEXA_PYTHON"
        RUN_WS=("$VEXA_PYTHON" "$SCRIPT_PATH")
    else
        echo_error "VEXA_PYTHON ($VEXA_PYTHON) cannot import websockets. Install: pip install websockets"
        exit 1
    fi
elif [[ -f ".venv/bin/python" ]] && ws_python_ok ".venv/bin/python"; then
    echo_info "Using .venv/bin/python"
    RUN_WS=(".venv/bin/python" "$SCRIPT_PATH")
elif command -v uv >/dev/null 2>&1; then
    echo_info "Using: uv run --with websockets python (no local .venv required)"
    RUN_WS=(uv run --with websockets python "$SCRIPT_PATH")
elif command -v python3 >/dev/null 2>&1 && ws_python_ok python3; then
    echo_info "Using python3 from PATH"
    RUN_WS=(python3 "$SCRIPT_PATH")
else
    echo_error "No Python with the 'websockets' package found."
    echo_error "Fix one of:"
    echo_error "  python3 -m venv .venv && .venv/bin/pip install websockets"
    echo_error "  pip install --user websockets"
    echo_error "  install uv (https://github.com/astral-sh/uv) — script will use uv run --with websockets"
    echo_error "  or set VEXA_PYTHON to a python that has websockets installed"
    exit 1
fi

"${RUN_WS[@]}" \
    --api-base "$BASE_URL" \
    --ws-url "$WS_URL" \
    --api-key "$USER_API_KEY" \
    --platform "$PLATFORM" \
    --native-id "$NATIVE_MEETING_ID" &

# Store the PID for cleanup
TRANSCRIPTION_PID=$!

echo_info "Real-time transcription client started (PID: $TRANSCRIPTION_PID)"
echo_info "Press Ctrl+C to stop the transcription client and bot."

# Wait for the transcription client to complete or be interrupted
wait $TRANSCRIPTION_PID 