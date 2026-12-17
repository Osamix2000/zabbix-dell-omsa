#!/bin/bash
# 実機の温度・無効なPSUセンサーと既存IDの互換性を検証する。
set -euo pipefail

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

TEMP_OID="$ISMSNMP_ROOT.4.700.20.1"
SNMP_MODE="normal"
RF_MODE="normal"
DIMM_MODE="normal"
OMSA_MODE="none"
PSU_MODE="disabled"
CPU_VALUE=420
INLET_VALUE=150
FIXTURE_DIMM_VALUE=22.0

ISMSNMPAvailable() { [ "$SNMP_MODE" != "unconfigured" ]; }
ISMSNMPRun() {
	local CMD="$1" OID="$2"
	case "$SNMP_MODE" in unavailable|unconfigured) return 1 ;; esac
	case "$CMD:$OID" in
		"snmpwalk:$TEMP_OID.8")
			printf '%s.1.1 = STRING: "Inlet Temp"\n' "$OID"
			printf '%s.1.7 = STRING: "CPU1 Temp"\n' "$OID"
			if [ "$SNMP_MODE" = "extra" ]; then
				printf '%s.1.9 = STRING: "Exhaust Temp"\n' "$OID"
			elif [ "$SNMP_MODE" = "duplicate" ]; then
				printf '%s.1.9 = STRING: "CPU1 Temp"\n' "$OID"
			elif [ "$SNMP_MODE" = "timeout" ]; then
				return 124
			fi
			;;
		"snmpget:$TEMP_OID.6.1.7")
			printf '%s = INTEGER: %s\n' "$OID" "$CPU_VALUE"
			;;
		"snmpget:$TEMP_OID.6.1.1")
			printf '%s = INTEGER: %s\n' "$OID" "$INLET_VALUE"
			;;
		"snmpget:$TEMP_OID.6.1.9")
			printf '%s = INTEGER: 300\n' "$OID"
			;;
		*) return 1 ;;
	esac
}

RedfishThermalOutput() {
	case "$RF_MODE" in
		unavailable) return 1 ;;
		duplicate)
			printf '%s\n' '{"Temperatures":[{"Name":"CPU1 Temp","ReadingCelsius":35},{"Name":"CPU1 Temp","ReadingCelsius":36}]}'
			;;
		negative)
			printf '%s\n' '{"Temperatures":[{"Name":"CPU1 Temp","ReadingCelsius":-3.5},{"Name":"Inlet Temp","ReadingCelsius":-2}]}'
			;;
		dimm-present)
			printf '%s\n' '{"Temperatures":[{"Name":"CPU1 Temp","ReadingCelsius":35},{"Name":"Inlet Temp","ReadingCelsius":14},{"Name":"Max DIMM Temperature","ReadingCelsius":21}]}'
			;;
		*) printf '%s\n' '{"Temperatures":[{"Name":"CPU1 Temp","ReadingCelsius":35},{"Name":"Inlet Temp","ReadingCelsius":14}]}' ;;
	esac
}
RedfishGet() {
	[ "$1" = "/redfish/v1/Chassis/System.Embedded.1/Sensors/Temperature.DIMM_MAX" ] || return 1
	case "$DIMM_MODE" in
		unavailable) return 1 ;;
		null) printf '%s\n' '{"Reading":null,"ReadingType":"Temperature","ReadingUnits":"Cel","PhysicalContext":"MemorySubsystem","Status":{"State":"Enabled"}}' ;;
		disabled) printf '%s\n' '{"Reading":22,"ReadingType":"Temperature","ReadingUnits":"Cel","PhysicalContext":"MemorySubsystem","Status":{"State":"Disabled"}}' ;;
		wrong-unit) printf '%s\n' '{"Reading":22,"ReadingType":"Temperature","ReadingUnits":"F","PhysicalContext":"MemorySubsystem","Status":{"State":"Enabled"}}' ;;
		wrong-type) printf '%s\n' '{"Reading":22,"ReadingType":"Voltage","ReadingUnits":"Cel","PhysicalContext":"MemorySubsystem","Status":{"State":"Enabled"}}' ;;
		boolean) printf '%s\n' '{"Reading":true,"ReadingType":"Temperature","ReadingUnits":"Cel","PhysicalContext":"MemorySubsystem","Status":{"State":"Enabled"}}' ;;
		string) printf '%s\n' '{"Reading":"22","ReadingType":"Temperature","ReadingUnits":"Cel","PhysicalContext":"MemorySubsystem","Status":{"State":"Enabled"}}' ;;
		bad) printf '%s\n' '<html>Bad Gateway</html>' ;;
		*) printf '{"Name":"Max DIMM Temperature","Reading":%s,"ReadingType":"Temperature","ReadingUnits":"Cel","PhysicalContext":"MemorySubsystem","Status":{"State":"Enabled","Health":"Warning"}}\n' "$FIXTURE_DIMM_VALUE" ;;
	esac
}

OMSARun() {
	[ "$OMSA_MODE" = "legacy" ] || return 1
	case "$*" in
		"chassis temps"|"chassis temps index=0") printf 'Index : 0\nProbe Name : CPU Temperature\nReading : 99C\n' ;;
		"chassis pwrsupplies") printf 'Index : 0\nStatus : Critical\n' ;;
		*) return 1 ;;
	esac
}
IPMISensorOutput() {
	printf '%s\n' 'Power Optimized | 0 | discrete | ok' 'Chipset Err | 0 | discrete | ok' 'Chipset Info | 0 | discrete | ok' 'Power Connector | 0 | discrete | ok' 'Power On Status | 0 | discrete | ok' 'PS1 PG FAIL | 0 | discrete | ok' 'PS PWROK | 0 | discrete | ok'
}

IPMIRun() {
	[ "$*" = "sdr type Power Supply" ] || return 1
	case "$PSU_MODE" in
		disabled) printf '%s\n' 'Status           | 85h | ns  | 10.1 | Disabled' ;;
		active) printf '%s\n' 'PS1 Status | 85h | ok | 10.1 | Presence detected' 'PS2 Status | 86h | ok | 10.2 | Presence detected, Failure detected' 'PS3 Status | 87h | nc | 10.3 | Presence detected' 'PS4 Status | 88h | cr | 10.4 | Presence detected' 'Status | 89h | ns | 10.5 | Disabled' ;;
		duplicate) printf '%s\n' 'Status | 85h | ok | 10.1 | Presence detected' 'Status | 86h | cr | 10.2 | Failure detected' ;;
		unknown) printf '%s\n' 'PS1 Status | 85h | ns | 10.1 | Presence detected' ;;
		*) return 1 ;;
	esac
}

AssertEq "SNMP reversed index CPU reading" "42.0" "$(TempStatusISMSNMP 'CPU1 Temp')"
AssertEq "SNMP reversed index inlet reading" "15.0" "$(TempStatusISMSNMP 'Inlet Temp')"
INLET_VALUE=-75
AssertEq "negative temperatures" "-7.5" "$(TempStatusISMSNMP 'Inlet Temp')"
INLET_VALUE=0
AssertEq "zero degrees is real" "0.0" "$(TempStatusISMSNMP 'Inlet Temp')"
INLET_VALUE=-2730
AssertFail "reserved temperature rejected" TempStatusISMSNMP 'Inlet Temp'
INLET_VALUE=150
AssertEq "legacy CPU ID routed to SNMP by name" "42.0" "$(TempStatus redfish-temp:0)"
AssertEq "legacy inlet ID routed to SNMP by name" "15.0" "$(TempStatus redfish-temp:1)"
AssertEq "explicit SNMP name ID" "42.0" "$(TempStatus 'ism-temp:CPU1 Temp')"
SOURCE_ONLY=1
AssertEq "actual source for legacy ID" "iSM-SNMP" "$(TempStatus redfish-temp:0)"
AssertEq "combined discovery source" "iSM-SNMP+Redfish" "$(TempDiscovery)"
SOURCE_ONLY=0
DISCOVERY="$(TempDiscovery)"
AssertEq "three distinct temperature sensors" 3 "$(printf '%s\n' "$DISCOVERY" | grep -c '"{#TEMP}"')"
AssertEq "valid temperature discovery JSON" "3" "$(printf '%s\n' "$DISCOVERY" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"]))')"
AssertEq "legacy Redfish ID stays unchanged" 2 "$(printf '%s\n' "$DISCOVERY" | grep -c '"{#TEMPINDEX}": "redfish-temp:')"
AssertEq "DIMM reading" "22" "$(TempStatus redfish-sensor:Temperature.DIMM_MAX)"
SOURCE_ONLY=1
AssertEq "DIMM source" "Redfish" "$(TempStatus redfish-sensor:Temperature.DIMM_MAX)"
SOURCE_ONLY=0
FIXTURE_DIMM_VALUE=-1.5
AssertEq "DIMM negative actual numeric" "-1.5" "$(TempStatus redfish-sensor:Temperature.DIMM_MAX)"
FIXTURE_DIMM_VALUE=0
AssertEq "DIMM zero valid" "0" "$(TempStatus redfish-sensor:Temperature.DIMM_MAX)"
FIXTURE_DIMM_VALUE=22.0
for DIMM_MODE in null disabled wrong-unit wrong-type boolean string bad unavailable; do
	AssertFail "$DIMM_MODE DIMM reading rejected" TempStatusRedfishDIMM
	AssertEq "$DIMM_MODE sentinel" "-273" "$(TempStatus redfish-sensor:Temperature.DIMM_MAX)"
done
DIMM_MODE="normal"
RF_MODE="dimm-present"
AssertEq "DIMM already in legacy thermal list is not duplicated" 3 "$(TempDiscovery | grep -c '"{#TEMP}"')"
RF_MODE="duplicate"
AssertEq "duplicate Redfish name cannot be mapped to one SNMP row" "35" "$(TempStatus redfish-temp:0)"
RF_MODE="normal"
SNMP_MODE="extra"
AssertEq "SNMP-only additional sensor discovered" 1 "$(TempDiscovery | grep -c '"{#TEMPINDEX}": "ism-temp:Exhaust Temp"')"
AssertEq "SNMP-only additional sensor readable" "30.0" "$(TempStatus 'ism-temp:Exhaust Temp')"
SNMP_MODE="duplicate"
AssertFail "duplicate SNMP name rejected" ISMSNMPTempRows
AssertEq "duplicate SNMP falls back to legacy Redfish" "35" "$(TempStatus redfish-temp:0)"
SNMP_MODE="timeout"
AssertFail "partial timeout rejected" ISMSNMPTempRows
SNMP_MODE="unavailable"
AssertEq "SNMP unavailable fallback Redfish" "35" "$(TempStatus redfish-temp:0)"
AssertEq "explicit SNMP ID does not guess another source" "-273" "$(TempStatus 'ism-temp:CPU1 Temp')"
RF_MODE="negative"
AssertEq "legacy Redfish negative reading preserved" "-3.5" "$(TempStatus redfish-temp:0)"
RF_MODE="unavailable"
AssertEq "legacy ID unavailable never guesses unrelated index" "-273" "$(TempStatus redfish-temp:0)"
SNMP_MODE="normal"
AssertEq "SNMP-only host discovery stable names" 2 "$(TempDiscovery | grep -c '"{#TEMPINDEX}": "ism-temp:')"
RF_MODE="normal"
SNMP_MODE="unconfigured"
AssertEq "legacy unconfigured discovery unchanged" 2 "$(TempDiscovery | grep -c '"{#TEMPINDEX}": "redfish-temp:')"
AssertEq "legacy unconfigured temperature source unchanged" "35" "$(TempStatus redfish-temp:0)"

AssertEq "R260 disabled PSU not discovered" '{"data":[]}' "$(PsuDiscovery)"
SOURCE_ONLY=1
AssertEq "R260 PSU source none" "none" "$(PsuDiscovery)"
SOURCE_ONLY=0
AssertEq "legacy unrelated power sensor status not fabricated" "Unknown" "$(PsuStatus 'Power Optimized')"
AssertEq "disabled PSU status is unknown" "Unknown" "$(PsuStatus 'Status')"
PSU_MODE="active"
AssertEq "typed true PSU sensors only" 4 "$(PsuDiscovery | grep -c '"{#PSU}"')"
AssertEq "typed PSU OK" "OK" "$(PsuStatus 'PS1 Status')"
AssertEq "actual failure event not masked by SDR OK" "Critical" "$(PsuStatus 'PS2 Status')"
AssertEq "threshold warning" "Warning" "$(PsuStatus 'PS3 Status')"
AssertEq "threshold critical" "Critical" "$(PsuStatus 'PS4 Status')"
SOURCE_ONLY=1
AssertEq "typed IPMI PSU source" "ipmitool" "$(PsuDiscovery)"
SOURCE_ONLY=0
PSU_MODE="duplicate"
AssertEq "ambiguous SDR names not discovered" '{"data":[]}' "$(PsuDiscovery)"
AssertEq "ambiguous SDR cannot be healthy" "Unknown" "$(PsuStatus 'Status')"
PSU_MODE="unknown"
AssertEq "no reading with presence event is not healthy" "Unknown" "$(PsuStatus 'PS1 Status')"
PSU_MODE="error"
AssertEq "failed typed request not replaced by unrelated names" '{"data":[]}' "$(PsuDiscovery)"
OMSA_MODE="legacy"
SNMP_MODE="normal"
SOURCE_ONLY=1
AssertEq "OMSA temperature discovery priority" "OMSA" "$(TempDiscovery)"
AssertEq "OMSA PSU discovery priority" "OMSA" "$(PsuDiscovery)"
SOURCE_ONLY=0
AssertEq "OMSA high temperature preserved" "99" "$(TempStatus 0)"
AssertEq "OMSA PSU critical preserved" "Critical" "$(PsuStatus 0)"

echo "iSM temperature and IPMI PSU compatibility test: OK"
echo
