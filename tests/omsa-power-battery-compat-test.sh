#!/bin/bash
# 消費電力の無効値とR260の未提供項目、従来のOMSA互換性を検証する。
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source <(sed '/^function HandleArgs /,$d' "${SCRIPT_DIR}/omsa.sh")

function AssertEq {
	local LABEL="$1" EXPECTED="$2" ACTUAL="$3"
	if [ "$EXPECTED" != "$ACTUAL" ]; then
		printf 'NG: %s expected=%s actual=%s\n' "$LABEL" "$EXPECTED" "$ACTUAL" >&2
		exit 1
	fi
	printf 'OK: %s\n' "$LABEL"
}
function AssertFail {
	local LABEL="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		printf 'NG: %s should fail\n' "$LABEL" >&2
		exit 1
	fi
	printf 'OK: %s\n' "$LABEL"
}

OMSA_MODE=none
RF_RC=0
RF_FIXTURE='{"Name":"Power","PowerControl":[],"PowerSupplies":[]}'
function RedfishPowerOutput {
	printf '%s\n' "$RF_FIXTURE"
	return "$RF_RC"
}
function PerccliControllers { return 1; }
function OMSARun {
	[ "$OMSA_MODE" = legacy ] || return 1
	case "$*" in
		"chassis pwrmonitoring")
			printf '%s\n' 'Power Consumption Information' 'Index : 1' 'Status : Ok' 'Probe Name : System Board Pwr Consumption' 'Reading : 539W'
			;;
		"chassis batteries")
			printf '%s\n' 'Batteries' 'Health : Warning' 'Individual Battery Elements' 'Index : 0' 'Probe Name : System Board CMOS Battery' 'Status : Critical' 'Reading : Failed'
			;;
		*) return 1 ;;
	esac
}

# R260: PowerControl/PowerSuppliesが空。iSMの履歴値や無効IPMIセンサーを代用しない。
AssertEq 'R260 power discovery' '{"data":[]}' "$(PowerDiscovery)"
AssertEq 'R260 battery discovery' '{"data":[]}' "$(BatteriesDiscovery)"
AssertEq 'R260 CMOS status' 'Unsupported' "$(CmosBatteryStatus)"
AssertEq 'R260 template battery health' 'Unsupported' "$(BatteriesStatus 0 health)"
SOURCE_ONLY=1
AssertEq 'R260 power source' 'none' "$(PowerDiscovery)"
AssertEq 'R260 battery source' 'none' "$(BatteriesDiscovery)"
AssertEq 'R260 CMOS source' 'none' "$(CmosBatteryStatus)"
AssertEq 'R260 template battery health source' 'none' "$(BatteriesStatus 0 health)"
SOURCE_ONLY=0

# 以前から認識している候補の番号を詰めない。0 WとWarning/Critical状態の値は有効。
RF_FIXTURE='{"PowerControl":[{"Name":"Unknown reading","PowerConsumedWatts":null},{"Name":"Real zero","PowerConsumedWatts":0,"Status":{"State":"Enabled"}},{"Name":"Disabled","PowerConsumedWatts":42,"Status":{"State":"Disabled"}},{"Name":"Real draw","PowerConsumedWatts":125.5,"Status":{"State":"Enabled","Health":"Critical"}}]}'
DISCOVERY="$(PowerDiscovery)"
AssertEq 'only two valid readings' 2 "$(printf '%s\n' "$DISCOVERY" | grep -c '"{#PWRINDEX}"')"
AssertEq 'null does not shift ID' 'redfish-pwr:1 redfish-pwr:3' "$(printf '%s\n' "$DISCOVERY" | sed -nE 's/.*"\{#PWRINDEX\}": "([^"]*)".*/\1/p' | paste -sd ' ' -)"
AssertEq 'zero W' 0 "$(PowerStatus redfish-pwr:1)"
AssertEq 'decimal W' 125.5 "$(PowerStatus redfish-pwr:3)"
AssertEq 'legacy name lookup' 125.5 "$(PowerStatus 'Real draw')"
AssertFail 'null value no reading' PowerStatusRedfish redfish-pwr:0
AssertFail 'disabled value no reading' PowerStatusRedfish redfish-pwr:2
SOURCE_ONLY=1
AssertEq 'zero W source is Redfish' Redfish "$(PowerStatus redfish-pwr:1)"
AssertEq 'null sentinel source none' none "$(PowerStatus redfish-pwr:0)"
AssertEq 'valid discovery source' Redfish "$(PowerDiscovery)"
SOURCE_ONLY=0

for VALUE in null true false '"100"' -10 12x 12.3.4 1e999 012; do
	RF_FIXTURE="{\"PowerControl\":[{\"Name\":\"Invalid\",\"PowerConsumedWatts\":$VALUE}]}"
	AssertEq "reject discovery $VALUE" '{"data":[]}' "$(PowerDiscovery)"
	AssertFail "reject reading $VALUE" PowerStatusRedfish redfish-pwr:0
done
for STATE in Disabled Absent UnavailableOffline; do
	RF_FIXTURE="{\"PowerControl\":[{\"Name\":\"Unavailable\",\"PowerConsumedWatts\":100,\"Status\":{\"Health\":\"OK\",\"State\":\"$STATE\"}}]}"
	AssertEq "reject discovery $STATE" '{"data":[]}' "$(PowerDiscovery)"
	AssertFail "reject reading $STATE" PowerStatusRedfish redfish-pwr:0
done

RF_FIXTURE='{"PowerControl":[{"Name":"Scientific reading","PowerConsumedWatts":1.25e+2}]}'
AssertEq 'scientific numeric reading' '1.25e+2' "$(PowerStatus redfish-pwr:0)"
AssertEq 'scientific discovery' 1 "$(PowerDiscovery | grep -c 'redfish-pwr:0')"
RF_FIXTURE='{"PowerControl":[{"Name":"System Power","PowerConsumedWatts":110}]}'

AssertEq 'legacy discovery ID' 1 "$(PowerDiscovery | grep -c 'redfish-pwr:0')"
AssertEq 'legacy actual reading' 110 "$(PowerStatus redfish-pwr:0)"
RF_RC=124
AssertEq 'timeout discovery' '{"data":[]}' "$(PowerDiscovery)"
AssertFail 'timeout reading' PowerStatusRedfish redfish-pwr:0
RF_RC=0

OMSA_MODE=legacy
AssertEq 'OMSA discovery preserved' 1 "$(PowerDiscovery | grep -c '"{#PWRINDEX}": "1"')"
AssertEq 'OMSA power preserved' 539 "$(PowerStatus 1)"
AssertEq 'OMSA battery discovery preserved' 1 "$(BatteriesDiscovery | grep -c '"{#BATTINDEX}": "0"')"
AssertEq 'OMSA battery health Warning' Warning "$(BatteriesStatus 0 health)"
AssertEq 'OMSA battery Critical' Critical "$(BatteriesStatus 0 status)"
AssertEq 'OMSA CMOS actual failure' Failed "$(CmosBatteryStatus)"
SOURCE_ONLY=1
AssertEq 'OMSA power priority' OMSA "$(PowerDiscovery)"
AssertEq 'OMSA battery priority' OMSA "$(BatteriesDiscovery)"
AssertEq 'OMSA CMOS source' OMSA "$(CmosBatteryStatus)"

printf '\nPower and battery compatibility test: OK\n\n'
