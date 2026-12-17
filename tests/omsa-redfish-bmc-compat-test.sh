#!/bin/bash
# Redfish BMC及びライセンス取得の互換性を、実機の識別情報を含まない応答で検証する。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source <(sed '/^function HandleArgs /,$d' "${SCRIPT_DIR}/omsa.sh")

FAILED=0
assert_eq() {
	local LABEL="$1" EXPECTED="$2" ACTUAL="$3"
	if [ "$EXPECTED" = "$ACTUAL" ]; then
		printf 'OK: %s => %s\n' "$LABEL" "$ACTUAL"
	else
		printf 'NG: %s expected=%s actual=%s\n' "$LABEL" "$EXPECTED" "$ACTUAL" >&2
		FAILED=1
	fi
}

MANAGER=/redfish/v1/Managers/iDRAC.Embedded.1
OEM="$MANAGER/Oem/Dell/DellLicenses"
LEGACY_URI=/redfish/v1/Dell/Managers/iDRAC.Embedded.1/DellLicenseCollection
NIC='{"Id":"NIC.1","InterfaceEnabled":true,"MACAddress":"02:00:00:00:00:01","IPv4Addresses":[{"Address":"192.0.2.50","AddressOrigin":"Static","Gateway":"198.51.100.1","SubnetMask":"255.255.255.0"}],"Status":{"Health":"OK","State":"Enabled"}}'
ATTR='{"Attributes":{"IPMILan.1.Enable":"Disabled"}}'
LICENSE='{"Name":"DellLicense","LicenseDescription":["iDRAC9 16G Enterprise License"],"LicenseType":"Perpetual"}'
COLLECTION="{\"Members@odata.count\":1,\"Members\":[{\"@odata.id\":\"$OEM/license-a\"}]}"
FIXTURE_NIC="$NIC"
FIXTURE_ATTR="$ATTR"
FIXTURE_COLLECTION="$COLLECTION"
FIXTURE_LICENSE="$LICENSE"
FIXTURE_LICENSE_B='{"LicenseDescription":["Unrelated Enterprise License"]}'
FIXTURE_LEGACY=""
FIXTURE_BMC=""
FIXTURE_SUMMARY=""
FIXTURE_RACADM=""
FIXTURE_IPMI="IPMI Version : 2.0"
OMSABmcOutput() { printf '%s\n' "$FIXTURE_BMC"; }
OMSABmcSummaryOutput() { printf '%s\n' "$FIXTURE_SUMMARY"; }
RacadmLicense() { printf '%s\n' "$FIXTURE_RACADM"; }
IPMIRun() { printf '%s\n' "$FIXTURE_IPMI"; }
RedfishGet() {
	case "$1" in
		"$MANAGER/EthernetInterfaces/NIC.1") [ -n "$FIXTURE_NIC" ] && printf '%s\n' "$FIXTURE_NIC" ;;
		"$MANAGER/Attributes") printf '%s\n' "$FIXTURE_ATTR" ;;
		"$OEM") [ -n "$FIXTURE_COLLECTION" ] && printf '%s\n' "$FIXTURE_COLLECTION" ;;
		"$OEM/license-a"|"$LEGACY_URI/license-a") [ -n "$FIXTURE_LICENSE" ] && printf '%s\n' "$FIXTURE_LICENSE" ;;
		"$OEM/license-b") printf '%s\n' "$FIXTURE_LICENSE_B" ;;
		"$LEGACY_URI") [ -n "$FIXTURE_LEGACY" ] && printf '%s\n' "$FIXTURE_LEGACY" ;;
		/redfish/v1/) printf '%s\n' '{"ManagerMACAddress":"02:00:00:00:00:02"}' ;;
		*) return 1 ;;
	esac
}

assert_eq "R260 management IPv4" "192.0.2.50" "$(BmcInfo ipv4)"
assert_eq "R260 subnet" "255.255.255.0" "$(BmcInfo ipv4_subnet)"
assert_eq "gateway configuration preserved" "198.51.100.1" "$(BmcInfo ipv4_gateway)"
assert_eq "R260 origin" "Static" "$(BmcInfo ipv4_source)"
assert_eq "R260 management MAC" "02:00:00:00:00:01" "$(BmcInfo mac)"
assert_eq "IPMI disabled" "Disabled" "$(BmcInfo ipmi_over_lan)"
assert_eq "IPMI version legacy" "2.0" "$(BmcInfo ipmi_version)"
assert_eq "missing SOL" "Unsupported" "$(BmcInfo sol_enabled)"
assert_eq "missing session count" "Unsupported" "$(BmcInfo sessions_active)"
assert_eq "R260 OEM array license" "iDRAC9 16G Enterprise License" "$(BmcInfo device_type)"
SOURCE_ONLY=1
for KEY in ipv4 ipv4_subnet ipv4_gateway ipv4_source mac ipmi_over_lan device_type; do
	assert_eq "$KEY source" "Redfish" "$(BmcInfo "$KEY")"
done
assert_eq "missing SOL source" "none" "$(BmcInfo sol_enabled)"
SOURCE_ONLY=0

FIXTURE_NIC="${NIC/Static/DHCP}"
assert_eq "DHCP origin" "DHCP" "$(BmcInfo ipv4_source)"
FIXTURE_NIC="${NIC/198.51.100.1/0.0.0.0}"
assert_eq "no gateway configuration" "0.0.0.0" "$(BmcInfo ipv4_gateway)"
FIXTURE_NIC="${NIC/192.0.2.50/169.254.0.1}"
assert_eq "USB/link-local rejected" "Unsupported" "$(BmcInfo ipv4)"
FIXTURE_NIC="${NIC/NIC.1/USB.1}"
assert_eq "wrong interface IPv4" "Unsupported" "$(BmcInfo ipv4)"
assert_eq "wrong interface MAC not replaced by root" "Unknown" "$(BmcInfo mac)"
FIXTURE_NIC="${NIC/true/false}"
assert_eq "disabled IPv4" "Unsupported" "$(BmcInfo ipv4)"
assert_eq "disabled MAC" "Unknown" "$(BmcInfo mac)"
FIXTURE_NIC="${NIC/255.255.255.0/255.0.255.0}"
assert_eq "non-contiguous subnet" "Unsupported" "$(BmcInfo ipv4_subnet)"
FIXTURE_NIC="${NIC/02:00:00:00:00:01/01:00:00:00:00:01}"
assert_eq "multicast MAC" "Unknown" "$(BmcInfo mac)"
FIXTURE_NIC='{"Id":"NIC.1","InterfaceEnabled":true,"IPv4Addresses":[{"Address":"192.0.2.1"},{"Address":"192.0.2.2"}]}'
assert_eq "ambiguous IPv4" "Unsupported" "$(BmcInfo ipv4)"
FIXTURE_NIC='invalid json'
assert_eq "invalid NIC JSON" "Unsupported" "$(BmcInfo ipv4)"
FIXTURE_NIC=""
assert_eq "old firmware MAC fallback" "02:00:00:00:00:02" "$(BmcInfo mac)"
FIXTURE_NIC="$NIC"
FIXTURE_ATTR='{"Attributes":{"IPMILan.1.Enable":"Enabled","SOL.1.Enable":"Enabled"}}'
assert_eq "IPMI enabled" "Enabled" "$(BmcInfo ipmi_over_lan)"
assert_eq "SOL explicitly enabled" "Enabled" "$(BmcInfo sol_enabled)"
FIXTURE_ATTR='{"Attributes":{"SerialOverLAN.1.Enable":"Enabled","SOL.1.Enable":"Disabled"}}'
assert_eq "conflicting SOL" "Unsupported" "$(BmcInfo sol_enabled)"
FIXTURE_ATTR='{"Attributes":{"IPMILan.1.Enable":false}}'
assert_eq "unrecognized IPMI type" "Unsupported" "$(BmcInfo ipmi_over_lan)"

FIXTURE_LICENSE='{"LicenseDescription":"iDRAC9 Enterprise License"}'
assert_eq "string description" "iDRAC9 Enterprise License" "$(BmcInfo device_type)"
FIXTURE_LICENSE='{"LicenseDescription":"Dell iDRAC9 Enterprise License for 14G"}'
assert_eq "older description wording" "Dell iDRAC9 Enterprise License for 14G" "$(BmcInfo device_type)"
FIXTURE_LICENSE='{"Name":"FD00000000000000","LicenseType":"Production"}'
assert_eq "opaque standard license name" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_LICENSE='{"LicenseDescription":["iDRAC9 16G Enterprise License"],"LicenseStatus":"Expired"}'
assert_eq "expired license ignored" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_LICENSE='{"LicenseDescription":["iDRAC9 16G Enterprise License"],"Status":{"State":"Disabled"}}'
assert_eq "disabled license ignored" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_LICENSE='{"LicenseDescription":["Unrelated Enterprise License"]}'
assert_eq "non-iDRAC license ignored" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_LICENSE='{"LicenseDescription":["iDRAC9 Enterprise License","iDRAC9 Express License"]}'
assert_eq "ambiguous description" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_LICENSE="$LICENSE"
FIXTURE_COLLECTION="{\"Members\":[{\"@odata.id\":\"$OEM/license-a\"},{\"@odata.id\":\"$OEM/license-b\"}]}"
assert_eq "ignore unrelated member" "iDRAC9 16G Enterprise License" "$(BmcInfo device_type)"
FIXTURE_LICENSE_B='not json'
assert_eq "malformed member cannot be skipped" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_LICENSE_B='{"LicenseDescription":"iDRAC9 Express License"}'
assert_eq "ambiguous editions" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_COLLECTION="{\"Members\":[{\"@odata.id\":\"$OEM/license-a\"},{\"@odata.id\":\"$OEM/license-b\"}]}"
FIXTURE_LICENSE='{"LicenseDescription":["iDRAC9 Enterprise License","iDRAC9 Express License"]}'
assert_eq "ambiguous member cannot be skipped" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_LICENSE="$LICENSE"
FIXTURE_COLLECTION="{\"Members\":[{\"@odata.id\":\"$OEM/..\"}]}"
assert_eq "path traversal rejected" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_COLLECTION='{"Members":[{"@odata.id":"https://example.invalid/redfish/v1/Managers/foreign"}]}'
assert_eq "foreign URL rejected" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_COLLECTION="{\"Members@odata.count\":2,\"Members\":[{\"@odata.id\":\"$OEM/license-a\"}]}"
assert_eq "partial collection rejected" "Unsupported" "$(BmcInfo device_type)"
FIXTURE_COLLECTION=""
FIXTURE_LEGACY="{\"Members\":[{\"@odata.id\":\"$LEGACY_URI/license-a\"}]}"
FIXTURE_LICENSE='{"LicenseDescription":"iDRAC9 Enterprise"}'
assert_eq "legacy collection" "iDRAC9 Enterprise" "$(BmcInfo device_type)"
FIXTURE_LEGACY="{\"Members\":[{\"@odata.id\":\"$OEM/license-a\"}]}"
assert_eq "legacy alias to OEM member" "iDRAC9 Enterprise" "$(BmcInfo device_type)"
FIXTURE_LEGACY='{"LicenseDescription":"Enterprise"}'
assert_eq "direct legacy license" "Enterprise" "$(BmcInfo device_type)"
FIXTURE_LEGACY=""
FIXTURE_RACADM="iDRAC8 Enterprise"
assert_eq "racadm fallback" "iDRAC8 Enterprise" "$(BmcInfo device_type)"
FIXTURE_COLLECTION="$COLLECTION"
FIXTURE_LICENSE="$LICENSE"
FIXTURE_BMC=$'Device Type : iDRAC8 Enterprise\nMAC Address : 02-00-00-00-00-03\nIPv4 Address\nIP Address : 203.0.113.50\nIP Subnet : 255.255.255.0\nIP Gateway : 203.0.113.1'
assert_eq "OMSA license priority" "iDRAC8 Enterprise" "$(BmcInfo device_type)"
assert_eq "OMSA MAC priority" "02-00-00-00-00-03" "$(BmcInfo mac)"
assert_eq "OMSA IPv4 priority" "203.0.113.50" "$(BmcInfo ipv4)"
SOURCE_ONLY=1
assert_eq "OMSA source priority" "OMSA" "$(BmcInfo device_type)"
SOURCE_ONLY=0
FIXTURE_BMC=""
FIXTURE_LEGACY='{"LicenseDescription":"iDRAC9 Enterprise"}'
IsCommand() { [ "$1" != python3 ] && command -v "$1" >/dev/null 2>&1; }
assert_eq "no python old license" "iDRAC9 Enterprise" "$(BmcInfo device_type)"
assert_eq "no python MAC fallback" "02:00:00:00:00:02" "$(BmcInfo mac)"
assert_eq "no python new IPv4 unavailable" "Unsupported" "$(BmcInfo ipv4)"

if [ "$FAILED" -ne 0 ]; then
	echo "Redfish BMC compatibility test: NG" >&2
	exit 1
fi
echo "Redfish BMC compatibility test: OK"
