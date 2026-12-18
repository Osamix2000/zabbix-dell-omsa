#!/bin/bash
# 実機取得形式でiSM In-band SNMP Getの解析と既存取得元との互換性を確認する。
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

ROOT="$ISMSNMP_ROOT"
FIXTURE_FAN="$ROOT.4.700.12.1"
FIXTURE_RAM="$ROOT.4.1100.50.1"
GLOBAL="$ROOT.2.1.0"
MODE="normal"
HEALTH=3
FAN_HEALTH=4

# 本番の呼び出し境界を確認する。ネットワークへは送信しない。
ORIGINAL_CONFIG_DIR="$ISMSNMP_CONFIG_DIR"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
ISMSNMP_CONFIG_DIR="$TEST_DIR"
AssertFail "missing authentication configuration" ISMSNMPAvailable
printf 'defCommunity test-only-not-a-secret\n' > "$TEST_DIR/snmp.conf"
chmod 644 "$TEST_DIR/snmp.conf"
AssertFail "insecure file permission rejected" ISMSNMPAvailable
chmod 600 "$TEST_DIR/snmp.conf"
chmod 755 "$TEST_DIR"
AssertFail "insecure directory permission rejected" ISMSNMPAvailable
ISMSNMP_CONFIG_DIR="$ORIGINAL_CONFIG_DIR"

ISMSNMPAvailable() { return 0; }
RunWithTimeoutValue() {
	printf '%s|%s|%s\n' "$LC_ALL" "$SNMPCONFPATH" "$*"
}
AssertEq "localhost-only bounded request and no credential argument" \
	"C|$ISMSNMP_CONFIG_DIR|5 snmpget -m  -v2c -On -Oe -t 2 -r 0 udp:127.0.0.1:161 $GLOBAL" \
	"$(ISMSNMPRun snmpget "$GLOBAL")"
AssertFail "non-Dell OID rejected" ISMSNMPRun snmpget .1.3.6.1.2.1.1.3.0
AssertFail "write command rejected" ISMSNMPRun snmpset "$GLOBAL"

ISMSNMPAvailable() { [ "$MODE" != "unavailable" ]; }
ISMSNMPRun() {
	local CMD="$1" OID="$2"
	case "$MODE" in
		unavailable) return 1 ;;
		timeout) printf '%s = INTEGER: 3\n' "$OID"; return 124 ;;
		missing) printf '%s = No Such Object available on this agent at this OID\n' "$OID"; return 0 ;;
		wrong-oid) printf '%s.999 = INTEGER: 3\n' "$OID"; return 0 ;;
		multi-line) printf '%s = INTEGER: 3\n%s = INTEGER: 5\n' "$OID" "$OID"; return 0 ;;
	esac
	case "$CMD:$OID" in
		"snmpget:$GLOBAL")
			printf '%s = INTEGER: %s\n' "$OID" "$HEALTH"
			;;
		"snmpwalk:$FIXTURE_FAN.8")
			printf '%s.1.2 = STRING: "System Board Fan1B"\n' "$OID"
			printf '%s.1.7 = STRING: "System Board Fan6"\n' "$OID"
			if [ "$MODE" = "duplicate" ]; then
				printf '%s.1.8 = STRING: "Fan1B"\n' "$OID"
			elif [ "$MODE" = "duplicate-index" ]; then
				printf '%s.1.2 = STRING: "Fan2"\n' "$OID"
			elif [ "$MODE" = "malformed" ]; then
				printf '%s.1.8 = STRING: "Fan Bad"junk\n' "$OID"
			fi
			;;
		"snmpget:$FIXTURE_FAN.6.1.2") printf '%s = INTEGER: 5400\n' "$OID" ;;
		"snmpget:$FIXTURE_FAN.6.1.7") printf '%s = INTEGER: 0\n' "$OID" ;;
		"snmpget:$FIXTURE_FAN.5.1.2") printf '%s = INTEGER: %s\n' "$OID" "$FAN_HEALTH" ;;
		"snmpget:$FIXTURE_FAN.5.1.7") printf '%s = INTEGER: 5\n' "$OID" ;;
		"snmpwalk:$FIXTURE_RAM.8")
			printf '%s.1.1 = STRING: "DIMM.Socket.A2"\n' "$OID"
			printf '%s.1.2 = STRING: "DIMM.Socket.A1"\n' "$OID"
			;;
		"snmpget:$FIXTURE_RAM.5.1.1") printf '%s = INTEGER: 3\n' "$OID" ;;
		"snmpget:$FIXTURE_RAM.5.1.2") printf '%s = INTEGER: 6\n' "$OID" ;;
		*) return 1 ;;
	esac
}

OMSA_MODE="unavailable"
OMSA_CHASSIS=$'SEVERITY : COMPONENT\nCritical : Memory'
OMSA_PSU=""
OMSARun() {
	[ "$OMSA_MODE" = "online" ] || return 1
	case "$*" in
		chassis) printf '%s\n' "$OMSA_CHASSIS" ;;
		"chassis pwrsupplies") printf '%s\n' "$OMSA_PSU" ;;
		"chassis memory") printf 'Index : 0\nStatus : Critical\n' ;;
		"chassis memory index=0") printf 'Status : Critical\n' ;;
		"chassis fans") printf 'Index : 0\n' ;;
		"chassis fans index=0") printf 'Status : Critical\nReading : 0 RPM\n' ;;
		*) return 1 ;;
	esac
}
RedfishSystemHealth() { echo OK; }
FanDiscoveryIPMI() { echo '{"data":[{"{#FAN}":"Fan1B"}]}'; }
FanStatusIPMI() { case "$2" in rpm) echo 9999 ;; status) echo OK ;; esac; }
PerccliRun() { return 1; }

AssertEq "global OK" "OK" "$(SystemStatus)"
AssertEq "diagnostic" "iSM-SNMP: OK (Health: OK)" "$(TestISMSNMP)"
for HEALTH in 1 2; do
	AssertEq "global unknown $HEALTH not masked by Redfish OK" "Unknown" "$(SystemStatus)"
done
HEALTH=4
AssertEq "global warning not masked" "Warning" "$(SystemStatus)"
for HEALTH in 5 6; do
	AssertEq "global critical $HEALTH not masked" "Critical" "$(SystemStatus)"
done
HEALTH=99
AssertFail "unknown enum not parsed as OK" SystemStatusISMSNMP
HEALTH=3
SOURCE_ONLY=1
AssertEq "global source" "iSM-SNMP" "$(SystemStatus)"
SOURCE_ONLY=0

DISCOVERY="$(FanDiscovery)"
AssertEq "fan names maintain legacy IDs" 2 "$(printf '%s\n' "$DISCOVERY" | grep -Ec '"\{#FAN\}": "Fan(1B|6)"')"
AssertEq "fan RPM uses full row index" "5400" "$(FanStatus Fan1B rpm)"
AssertEq "fan zero RPM is real data" "0" "$(FanStatus Fan6 rpm)"
AssertEq "fan warning" "Warning" "$(FanStatus Fan1B status)"
AssertEq "fan critical not masked" "Critical" "$(FanStatus Fan6 status)"
FAN_HEALTH=7
AssertEq "fan lower threshold warning" "Warning" "$(FanStatus Fan1B status)"
for FAN_HEALTH in 8 9 10; do
	AssertEq "fan lower threshold/failed $FAN_HEALTH not masked" "Critical" "$(FanStatus Fan1B status)"
done
FAN_HEALTH=4
AssertFail "unmatched fan" FanStatusISMSNMP Fan1A rpm
SOURCE_ONLY=1
AssertEq "fan discovery source" "iSM-SNMP" "$(FanDiscovery)"
AssertEq "fan status source" "iSM-SNMP" "$(FanStatus Fan1B status)"
SOURCE_ONLY=0

DISCOVERY="$(RAMDiscovery)"
AssertEq "RAM stable slot names" 2 "$(printf '%s\n' "$DISCOVERY" | grep -Ec '"\{#RAM\}": "ism-ram:DIMM.Socket.A[12]"')"
AssertEq "RAM A1 mapped by name rather than index" "Critical" "$(RAMStatus ism-ram:DIMM.Socket.A1)"
AssertEq "RAM A2 mapped by name" "OK" "$(RAMStatus ism-ram:DIMM.Socket.A2)"
AssertEq "unknown RAM slot" "Unknown" "$(RAMStatus ism-ram:DIMM.Socket.A3)"
SOURCE_ONLY=1
AssertEq "RAM source format" "iSM-SNMP" "$(RAMDiscovery)"
AssertEq "RAM status source" "iSM-SNMP" "$(RAMStatus ism-ram:DIMM.Socket.A1)"
SOURCE_ONLY=0

for MODE in timeout missing wrong-oid multi-line; do
	AssertFail "$MODE rejects scalar" SystemStatusISMSNMP
	AssertEq "$MODE falls back to Redfish" "OK" "$(SystemStatus)"
done
for MODE in duplicate duplicate-index malformed; do
	AssertFail "$MODE rejects fan inventory" FanDiscoveryISMSNMP
done
MODE="unavailable"
SOURCE_ONLY=1
AssertEq "not configured fan fallback" "ipmitool" "$(FanDiscovery)"
AssertEq "not configured RAM source" "none" "$(RAMDiscovery)"
AssertEq "not configured system source" "Redfish" "$(SystemStatus)"
SOURCE_ONLY=0
AssertEq "not configured RAM empty discovery" '{"data":[]}' "$(RAMDiscovery)"
AssertEq "not configured legacy RAM status" "Unsupported" "$(RAMStatus 0)"
AssertEq "not configured diagnostic" "iSM-SNMP: Unsupported" "$(TestISMSNMP)"

MODE="normal"
OMSA_MODE="online"
AssertEq "OMSA global failure wins over SNMP OK" "Failure" "$(SystemStatus)"
AssertEq "OMSA fan failure wins" "Critical" "$(FanStatus 0 status)"
AssertEq "OMSA RAM failure wins" "Critical" "$(RAMStatus 0)"
SOURCE_ONLY=1
AssertEq "OMSA fan discovery priority" "OMSA" "$(FanDiscovery)"
AssertEq "OMSA RAM source fixed" "OMSA" "$(RAMDiscovery)"
SOURCE_ONLY=0

# 実機で確認したAC入力喪失の出力形式を模擬する。意図的な片系運用でも
# OMSAが報告する異常を別取得元のOKやもう片方のPSUのOKで隠さない。
OMSA_CHASSIS='Health

Main System Chassis

SEVERITY : COMPONENT
Ok       : Fans
Ok       : Intrusion
Ok       : Memory
Critical : Power Supplies
Ok       : Power Management
Ok       : Processors
Ok       : Temperatures
Ok       : Voltages
Ok       : Hardware Log'
OMSA_PSU='Power Supplies Information

Main System Chassis Power Supplies: Critical

Individual Power Supply Elements

Index                    : 0
Status                   : Critical
Location                 : PS1 Status
Type                     : AC
Online Status            : Presence Detected
                         : AC Lost
Power Monitoring Capable : Yes

Index                    : 1
Status                   : Ok
Location                 : PS2 Status
Type                     : AC
Online Status            : Presence Detected
Power Monitoring Capable : Yes'
AssertEq "OMSA AC lost chassis health remains Failure" "Failure" "$(SystemStatus)"
AssertEq "OMSA AC lost PSU remains Critical" "Critical" "$(PsuStatus 0)"
AssertEq "OMSA other PSU remains OK" "OK" "$(PsuStatus 1)"
DISCOVERY="$(PsuDiscovery)"
AssertEq "both installed PSU IDs preserved" $'0\n1' "$(printf '%s\n' "$DISCOVERY" | sed -n 's/.*"{#PSU}": "\([^"]*\)".*/\1/p')"
SOURCE_ONLY=1
AssertEq "OMSA AC lost chassis source" "OMSA" "$(SystemStatus)"
AssertEq "OMSA AC lost PSU source" "OMSA" "$(PsuStatus 0)"
AssertEq "OMSA PSU discovery source" "OMSA" "$(PsuDiscovery)"
SOURCE_ONLY=0

# 両系とも正常になった場合の復旧も確認する。
OMSA_CHASSIS="${OMSA_CHASSIS/Critical : Power Supplies/Ok       : Power Supplies}"
OMSA_PSU="${OMSA_PSU/Main System Chassis Power Supplies: Critical/Main System Chassis Power Supplies: Ok}"
OMSA_PSU="${OMSA_PSU/Status                   : Critical/Status                   : Ok}"
OMSA_PSU="${OMSA_PSU/$'\n                         : AC Lost'/}"
AssertEq "OMSA AC restored chassis health" "OK" "$(SystemStatus)"
AssertEq "OMSA AC restored PSU health" "OK" "$(PsuStatus 0)"
AssertEq "OMSA other PSU health after restore" "OK" "$(PsuStatus 1)"

echo "iSM In-band SNMP Get compatibility test: OK"
echo
