#!/bin/bash
# iSM 6.2.0.0の実機出力と既知の状態を模擬し、誤った正常判定を防ぐ。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source <(sed '/^function HandleArgs /,$d' "${SCRIPT_DIR}/omsa.sh")

AVAILABLE=1
MOCK_OUTPUT=""
MOCK_RC=0

function ISMAvailable {
	[ "$AVAILABLE" = "1" ]
}

function ISMRun {
	printf '%s\n' "$MOCK_OUTPUT"
	return "$MOCK_RC"
}

function AssertEq {
	local LABEL="$1" EXPECTED="$2" ACTUAL="$3"
	if [ "$EXPECTED" != "$ACTUAL" ]; then
		printf 'NG: %s expected=%s actual=%s\n' "$LABEL" "$EXPECTED" "$ACTUAL" >&2
		exit 1
	fi
	printf 'OK: %s => %s\n' "$LABEL" "$ACTUAL"
}

MOCK_OUTPUT="The iDRAC Service Module (iSM) service is running and connected to iDRAC."
AssertEq "connected" "OK" "$(ISMConnectionStatus)"
AssertEq "test command output" "iSM: OK" "$(TestISM)"
SOURCE_ONLY=1
AssertEq "connected source" "iSM" "$(ISMConnectionStatus)"
SOURCE_ONLY=0

MOCK_OUTPUT=$'\r\nThe iDRAC Service Module (iSM) service is running and connected to iDRAC.\r\n'
AssertEq "CRLF and blank lines" "OK" "$(ISMConnectionStatus)"
MOCK_RC=1
AssertEq "success text with error exit" "Unknown" "$(ISMConnectionStatus)"
MOCK_RC=124
AssertEq "timeout with partial success output" "Timeout" "$(ISMConnectionStatus)"

MOCK_RC=0
MOCK_OUTPUT="The iDRAC Service Module (iSM) service is not running."
AssertEq "not running" "NotRunning" "$(ISMConnectionStatus)"
MOCK_RC=1
AssertEq "not running with error exit" "NotRunning" "$(ISMConnectionStatus)"
MOCK_OUTPUT="Unable to run the command because iSM service is not started. Start iSM and retry the operation."
AssertEq "not started" "NotRunning" "$(ISMConnectionStatus)"
MOCK_OUTPUT="The iDRAC Service Module is running with Limited Functionality Mode hence some features are unavailable."
AssertEq "limited mode" "Limited" "$(ISMConnectionStatus)"
MOCK_OUTPUT="Unable to communicate with iDRAC. Please try again later."
AssertEq "disconnected" "Disconnected" "$(ISMConnectionStatus)"
MOCK_OUTPUT="Unable to process the request because iSM service is not ready."
AssertEq "not ready" "Unknown" "$(ISMConnectionStatus)"
MOCK_OUTPUT=""
AssertEq "empty output" "Unknown" "$(ISMConnectionStatus)"
MOCK_RC=0
MOCK_OUTPUT="Unexpected output"
AssertEq "unknown format" "Unknown" "$(ISMConnectionStatus)"
MOCK_OUTPUT=$'The iDRAC Service Module (iSM) service is running and connected to iDRAC.\nError'
AssertEq "conflicting output" "Unknown" "$(ISMConnectionStatus)"

AVAILABLE=0
AssertEq "not installed" "Unsupported" "$(ISMConnectionStatus)"
SOURCE_ONLY=1
AssertEq "unavailable source" "none" "$(ISMConnectionStatus)"

echo "iSM connection status compatibility test: OK"
echo
