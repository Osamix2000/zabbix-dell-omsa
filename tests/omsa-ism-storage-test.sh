#!/bin/bash
# iSM SNMPのストレージ行と実機IDの対応、状態・容量の変換を検証する。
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

PD_OID="$ISMSNMP_ROOT.5.1.20.130.4.1"
VD_OID="$ISMSNMP_ROOT.5.1.20.140.1.1"
CTRL_OID="$ISMSNMP_ROOT.5.1.20.130.1.1"
CONTROLLER_A="ism-ctrl:RAID.Slot.2-1"
CONTROLLER_B="ism-ctrl:RAID.Integrated.1-1"
MODE="normal"
PD_STATE=3
PD_OP=1
PD_ALERT=0
VD_STATE=2
VD_HEALTH=3
VD_RAID=3
VD_SIZE=915200
CTRL_HEALTH=3
LEGACY="none"

ISMSNMPRun() {
	local CMD="$1" OID="$2"
	[ "$MODE" != "unavailable" ] || return 1
	case "$CMD:$OID" in
		"snmpwalk:$CTRL_OID.78")
			printf '%s.1 = STRING: "RAID.Slot.2-1"\n' "$OID"
			;;
		"snmpget:$CTRL_OID.2.1")
			printf '%s = STRING: "PERC H355 Adapter (PCI Slot 2)"\n' "$OID"
			;;
		"snmpget:$CTRL_OID.37.1") printf '%s = INTEGER: 3\n' "$OID" ;;
		"snmpget:$CTRL_OID.38.1") printf '%s = INTEGER: %s\n' "$OID" "$CTRL_HEALTH" ;;
		"snmpwalk:$PD_OID.2")
			printf '%s.1 = STRING: "Solid State Disk 0:1:1"\n' "$OID"
			printf '%s.2 = STRING: "Solid State Disk 0:1:0"\n' "$OID"
			printf '%s.9 = STRING: "Physical Disk 0:1:0"\n' "$OID"
			;;
		"snmpwalk:$PD_OID.54")
			printf '%s.1 = STRING: "Disk.Bay.1:Enclosure.Internal.0-1:RAID.Slot.2-1"\n' "$OID"
			case "$MODE" in
				missing) ;;
				mismatch) printf '%s.2 = STRING: "Disk.Bay.7:Enclosure.Internal.0-1:RAID.Slot.2-1"\n' "$OID" ;;
				duplicate) printf '%s.2 = STRING: "Disk.Bay.0:Enclosure.Internal.0-1:RAID.Integrated.1-1"\n' "$OID" ;;
				*) printf '%s.2 = STRING: "Disk.Bay.0:Enclosure.Internal.0-1:RAID.Slot.2-1"\n' "$OID" ;;
			esac
			printf '%s.9 = STRING: "Disk.Bay.0:Enclosure.Internal.0-1:RAID.Integrated.1-1"\n' "$OID"
			if [ "$MODE" = "extra" ]; then
				printf '%s.10 = STRING: "Disk.Bay.5:Enclosure.Internal.0-1:RAID.Slot.2-1"\n' "$OID"
			fi
			if [ "$MODE" = "timeout" ]; then return 124; fi
			;;
		"snmpget:$PD_OID.4.1") printf '%s = INTEGER: 7\n' "$OID" ;;
		"snmpget:$PD_OID.4.2") printf '%s = INTEGER: %s\n' "$OID" "$PD_STATE" ;;
		"snmpget:$PD_OID.4.9") printf '%s = INTEGER: 5\n' "$OID" ;;
		"snmpget:$PD_OID.50.2")
			if [ "$MODE" = "operation-missing" ]; then return 1; fi
			printf '%s = INTEGER: %s\n' "$OID" "$PD_OP"
			;;
		"snmpget:$PD_OID.31.1") printf '%s = INTEGER: 1\n' "$OID" ;;
		"snmpget:$PD_OID.31.2") printf '%s = INTEGER: %s\n' "$OID" "$PD_ALERT" ;;
		"snmpget:$PD_OID.31.9") printf '%s = INTEGER: 1\n' "$OID" ;;
		"snmpwalk:$VD_OID.35")
			printf '%s.1 = STRING: "Disk.Virtual.0:RAID.Slot.2-1"\n' "$OID"
			printf '%s.8 = STRING: "Disk.Virtual.0:RAID.Integrated.1-1"\n' "$OID"
			if [ "$MODE" = "duplicate-vd" ]; then
				printf '%s.9 = STRING: "Disk.Virtual.0:RAID.Slot.2-1"\n' "$OID"
			fi
			if [ "$MODE" = "bad-vd" ]; then
				printf '%s.9 = STRING: "Virtual.Name.Without.FQDD"\n' "$OID"
			fi
			;;
		"snmpget:$VD_OID.4.1")
			[ "$MODE" != "vd-state-missing" ] || return 1
			printf '%s = INTEGER: %s\n' "$OID" "$VD_STATE"
			;;
		"snmpget:$VD_OID.20.1")
			[ "$MODE" != "vd-health-missing" ] || return 1
			printf '%s = INTEGER: %s\n' "$OID" "$VD_HEALTH"
			;;
		"snmpget:$VD_OID.13.1") printf '%s = INTEGER: %s\n' "$OID" "$VD_RAID" ;;
		"snmpget:$VD_OID.6.1") printf '%s = INTEGER: %s\n' "$OID" "$VD_SIZE" ;;
		"snmpget:$VD_OID.4.8") printf '%s = INTEGER: 4\n' "$OID" ;;
		"snmpget:$VD_OID.20.8") printf '%s = INTEGER: 3\n' "$OID" ;;
		*) return 1 ;;
	esac
	return 0
}

OMSARun() {
	[ "$LEGACY" = "OMSA" ] || return 1
	case "$*" in
		"storage controller") printf 'ID : 0\n' ;;
		"storage pdisk controller=0") printf 'ID : 0:1:0\n' ;;
		"storage vdisk controller=0") printf 'ID : 0\n' ;;
		"storage pdisk controller=0 pdisk=0:1:0") printf 'State : Failed\nFailure Predicted : Yes\n' ;;
		"storage vdisk controller=0 vdisk=0") printf 'Status : Critical\nLayout : RAID-6\nSize : 1 GB\n' ;;
		*) return 1 ;;
	esac
}
PerccliControllers() { [ "$LEGACY" = "perccli" ] && echo 0; }
PerccliRun() {
	[ "$LEGACY" = "perccli" ] || return 1
	case "$*" in
		"/c0/eall/sall show") printf '32:0 0 Onln\n' ;;
		"/c0/vall show") printf '0/0 RAID1 Optl  RW  Yes  RWBD  -  893.75 GB\n' ;;
		*) return 1 ;;
	esac
}

AssertEq "controller name with parentheses" "PERC H355 Adapter (PCI Slot 2)" "$(ISMSNMPControllerName "$CTRL_OID.2.1")"
AssertEq "controller details" $'iSM-SNMP: Storage\nController: PERC H355 Adapter (PCI Slot 2) (RAID.Slot.2-1)\n  Rollup: OK\n  Component: OK' "$(TestISMSNMPStorage)"
CTRL_HEALTH=5
AssertEq "component critical not masked by rollup OK" "  Component: Critical" "$(TestISMSNMPStorage | grep '^  Component:')"
CTRL_HEALTH=3
AssertEq "physical row index mapping" 2 "$(ISMSNMPStorageIndex physical 0:1:0 "$CONTROLLER_A")"
AssertEq "same disk ID on different controller" 9 "$(ISMSNMPStorageIndex physical 0:1:0 "$CONTROLLER_B")"
AssertEq "virtual row index mapping" 1 "$(ISMSNMPStorageIndex virtual 0 "$CONTROLLER_A")"
AssertEq "same VD ID on different controller" 8 "$(ISMSNMPStorageIndex virtual 0 "$CONTROLLER_B")"
PD="$(PhysicalDisksDiscovery)"
VD="$(VirtualDiskDiscovery)"
AssertEq "three PD entries" 3 "$(printf '%s\n' "$PD" | grep -c '"{#PDISK}"')"
AssertEq "two VD entries" 2 "$(printf '%s\n' "$VD" | grep -c '"{#VDISK}"')"
AssertEq "PD ID kept" 2 "$(printf '%s\n' "$PD" | grep -c '"{#PDISK}": "0:1:0"')"
AssertEq "controller identity kept" 2 "$(printf '%s\n' "$PD" | grep -c '"{#CONTROLLER}": "ism-ctrl:RAID.Slot.2-1"')"
AssertEq "PD slot 0 online" "Online" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" status)"
AssertEq "PD slot 1 failed" "Failed" "$(PhysicalDiskStatus 0:1:1 "$CONTROLLER_A" status)"
AssertEq "PD same bay on different controller offline" "Offline" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_B" status)"
AssertEq "PD slot 0 no predicted failure" "No" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" pfailure)"
AssertEq "PD slot 1 predicted failure" "Yes" "$(PhysicalDiskStatus 0:1:1 "$CONTROLLER_A" pfailure)"
PD_ALERT=2
AssertEq "unknown SMART result is not No" "Unknown" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" pfailure)"
PD_ALERT=0
PD_OP=2
AssertEq "rebuild operation" "Rebuild" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" status)"
PD_OP=3
AssertEq "erase operation" "Erasing" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" status)"
PD_OP=4
AssertEq "copyback operation" "Copyback" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" status)"
PD_STATE=7
AssertEq "failed state not covered by rebuild" "Failed" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" status)"
PD_STATE=3
PD_OP=1
MODE="operation-missing"
AssertEq "base PD state when optional operation not available" "Online" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" status)"
MODE="normal"
AssertEq "unknown PD ID" "Unknown" "$(PhysicalDiskStatus 0:1:9 "$CONTROLLER_A" status)"
AssertEq "unknown controller is not mapped by name" "Unknown" "$(PhysicalDiskStatus 0:1:0 ism-ctrl:RAID.Slot.5-1 status)"
AssertEq "VD healthy" "OK" "$(VirtualDiskStatus 0 "$CONTROLLER_A" status)"
AssertEq "VD degraded even when component healthy" "Warning" "$(VirtualDiskStatus 0 "$CONTROLLER_B" status)"
VD_STATE=3
AssertEq "VD failed not masked by healthy component" "Critical" "$(VirtualDiskStatus 0 "$CONTROLLER_A" status)"
VD_STATE=2
VD_HEALTH=5
AssertEq "VD component failure not masked by healthy state" "Critical" "$(VirtualDiskStatus 0 "$CONTROLLER_A" status)"
VD_HEALTH=3
MODE="vd-state-missing"
AssertEq "missing VD state not falsely OK" "Unknown" "$(VirtualDiskStatus 0 "$CONTROLLER_A" status)"
VD_HEALTH=5
AssertEq "missing VD state with known critical health" "Critical" "$(VirtualDiskStatus 0 "$CONTROLLER_A" status)"
MODE="vd-health-missing"
VD_HEALTH=3
AssertEq "missing VD component health not falsely OK" "Unknown" "$(VirtualDiskStatus 0 "$CONTROLLER_A" status)"
VD_STATE=4
AssertEq "missing VD health with known degraded state" "Warning" "$(VirtualDiskStatus 0 "$CONTROLLER_A" status)"
MODE="normal"
VD_STATE=2
AssertEq "RAID1" "RAID-1" "$(VirtualDiskStatus 0 "$CONTROLLER_A" raid)"
for PAIR in 2:RAID-0 4:RAID-5 5:RAID-6 6:RAID-10 7:RAID-50 8:RAID-60; do
	VD_RAID="${PAIR%%:*}"
	AssertEq "RAID type $VD_RAID" "${PAIR#*:}" "$(VirtualDiskStatus 0 "$CONTROLLER_A" raid)"
done
VD_RAID=99
AssertEq "unknown RAID is not an invented layout" "Unknown" "$(VirtualDiskStatus 0 "$CONTROLLER_A" raid)"
VD_RAID=3
AssertEq "VD MB size in bytes" "959656755200" "$(VirtualDiskStatus 0 "$CONTROLLER_A" size)"
SIZE_BASE=1000
AssertEq "explicit decimal conversion" "915200000000" "$(VirtualDiskStatus 0 "$CONTROLLER_A" size)"
SIZE_BASE=1024
VD_SIZE=0
AssertFail "missing zero disk size is not reported as real size" VirtualDiskStatus 0 "$CONTROLLER_A" size
VD_SIZE=915200

for MODE in missing mismatch duplicate extra timeout; do
	AssertFail "reject incomplete or inconsistent inventory ($MODE)" ISMSNMPStorageDiscovery physical
done
for MODE in duplicate-vd bad-vd; do
	AssertFail "reject inconsistent virtual inventory ($MODE)" ISMSNMPStorageDiscovery virtual
done
MODE="normal"
SOURCE_ONLY=1
AssertEq "PD discovery source" "iSM-SNMP" "$(PhysicalDisksDiscovery)"
AssertEq "VD discovery source" "iSM-SNMP" "$(VirtualDiskDiscovery)"
AssertEq "PD health source" "iSM-SNMP" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" status)"
AssertEq "VD size source" "iSM-SNMP" "$(VirtualDiskStatus 0 "$CONTROLLER_A" size)"
SOURCE_ONLY=0
LEGACY="OMSA"
AssertEq "legacy OMSA PD warning kept" "Failed" "$(PhysicalDiskStatus 0:1:0 0 status)"
AssertEq "legacy OMSA VD warning kept" "Critical" "$(VirtualDiskStatus 0 0 status)"
SOURCE_ONLY=1
AssertEq "OMSA PD discovery priority" "OMSA" "$(PhysicalDisksDiscovery)"
AssertEq "OMSA VD discovery priority" "OMSA" "$(VirtualDiskDiscovery)"
SOURCE_ONLY=0
LEGACY="perccli"
MODE="unavailable"
AssertEq "legacy perccli PD status unchanged" "Online" "$(PhysicalDiskStatus 32:0 0 status)"
AssertEq "legacy perccli VD status unchanged" "OK" "$(VirtualDiskStatus 0/0 0 status)"
SOURCE_ONLY=1
AssertEq "legacy perccli PD discovery fallback" "perccli" "$(PhysicalDisksDiscovery)"
AssertEq "legacy perccli VD discovery fallback" "perccli" "$(VirtualDiskDiscovery)"
AssertEq "SNMP controller cannot alias numeric legacy ID" "none" "$(PhysicalDiskStatus 0:1:0 "$CONTROLLER_A" status)"
SOURCE_ONLY=0
LEGACY="none"
AssertEq "absent backend returns empty PD LLD" '{"data":[]}' "$(PhysicalDisksDiscovery)"
AssertEq "absent backend returns empty VD LLD" '{"data":[]}' "$(VirtualDiskDiscovery)"
echo "iSM SNMP storage compatibility test: OK"
echo
