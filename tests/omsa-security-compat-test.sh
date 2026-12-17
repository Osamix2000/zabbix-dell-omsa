#!/bin/bash
# 一時ファイル・管理者操作・Redfish設定の防御と従来の取得動作を検証する。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source <(sed '/^function HandleArgs /,$d' "${SCRIPT_DIR}/omsa.sh")
TEST_DIR="$(mktemp -d /tmp/omsa-security.XXXXXXXX)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
ORIGINAL_UID="$SCRIPT_UID"

function AssertEq {
	local LABEL="$1" EXPECTED="$2" ACTUAL="$3"
	if [ "$EXPECTED" != "$ACTUAL" ]; then
		printf 'NG: %s\n' "$LABEL" >&2
		exit 1
	fi
	printf 'OK: %s\n' "$LABEL"
}
function AssertFail {
	local LABEL="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		printf 'NG: %s\n' "$LABEL" >&2
		exit 1
	fi
	printf 'OK: %s\n' "$LABEL"
}

CACHE_DIR="$TEST_DIR/cache"
IPMI_SENSOR_CACHE="$CACHE_DIR/ipmi.cache"
IPMI_SENSOR_CACHE_LOCK="$CACHE_DIR/ipmi.lock"
OMSA_BMC_CACHE="$CACHE_DIR/bmc.cache"
OMSA_BMC_CACHE_LOCK="$CACHE_DIR/bmc.lock"
OMSA_BMC_SUMMARY_CACHE="$CACHE_DIR/summary.cache"
SENSOR_MOCK='sensor fixture'
IPMIRun() {
	[ "$*" = sensor ] || return 1
	[ "$SENSOR_MOCK" != failed ] || return 1
	printf '%s\n' "$SENSOR_MOCK"
}
OMSA_MOCK=normal
OMSARun() {
	[ "$OMSA_MOCK" = normal ] || return 1
	case "$*" in
		"chassis remoteaccess") printf '%s\n' 'Remote Access Controller' ;;
		"chassis bmc") printf '%s\n' 'IPMI Version : 2.0' ;;
		"system summary") printf '%s\n' 'Remote Access Controller Information' 'IP Address : 192.0.2.1' '------------' 'Network Data' ;;
		*) return 1 ;;
	esac
}

AssertEq 'initial IPMI read' 'sensor fixture' "$(IPMISensorOutput)"
AssertEq 'private cache directory' "$SCRIPT_UID:700" "$(stat -c '%u:%a' "$CACHE_DIR")"
AssertEq 'private cache file' "$SCRIPT_UID:600:1" "$(stat -c '%u:%a:%h' "$IPMI_SENSOR_CACHE")"
SENSOR_MOCK='new result'
AssertEq 'cache hit preserved' 'sensor fixture' "$(IPMISensorOutput)"
touch -d '10 minutes ago' "$IPMI_SENSOR_CACHE"
AssertEq 'refresh expired cache' 'new result' "$(IPMISensorOutput)"
SENSOR_MOCK=failed
touch -d '10 minutes ago' "$IPMI_SENSOR_CACHE"
AssertEq 'trusted stale cache on read failure' 'new result' "$(IPMISensorOutput)"
rm -- "$IPMI_SENSOR_CACHE"
printf '%s\n' 'unchanged' > "$TEST_DIR/target"
chmod 600 "$TEST_DIR/target"
ln -s "$TEST_DIR/target" "$IPMI_SENSOR_CACHE"
SENSOR_MOCK='direct result'
AssertFail 'reject symbolic-link cache read' CacheFileSafe "$IPMI_SENSOR_CACHE"
AssertFail 'reject symbolic-link cache write' CacheStore "$IPMI_SENSOR_CACHE" 'replacement'
AssertEq 'untrusted cache bypassed' 'direct result' "$(IPMISensorOutput)"
AssertEq 'symbolic-link target unmodified' unchanged "$(cat "$TEST_DIR/target")"
rm -- "$IPMI_SENSOR_CACHE"
ln "$TEST_DIR/target" "$IPMI_SENSOR_CACHE"
AssertFail 'reject hard-link cache' CacheFileSafe "$IPMI_SENSOR_CACHE"
AssertFail 'reject hard-link cache write' CacheStore "$IPMI_SENSOR_CACHE" 'replacement'
rm -- "$IPMI_SENSOR_CACHE"
printf '%s\n' 'untrusted mode' > "$IPMI_SENSOR_CACHE"
chmod 644 "$IPMI_SENSOR_CACHE"
AssertFail 'reject broad cache file mode' CacheFileSafe "$IPMI_SENSOR_CACHE"
rm -- "$IPMI_SENSOR_CACHE"
touch "$IPMI_SENSOR_CACHE"
chmod 600 "$IPMI_SENSOR_CACHE"
CacheStore "$IPMI_SENSOR_CACHE" 'recovered empty file'
AssertEq 'empty trusted cache may be refreshed' 'recovered empty file' "$(cat "$IPMI_SENSOR_CACHE")"
rm -- "$IPMI_SENSOR_CACHE"
mkdir -m 777 "$TEST_DIR/unsafe"
AssertFail 'reject broad parent mode' CacheParentSafe "$TEST_DIR/unsafe/item"
ln -s "$CACHE_DIR" "$TEST_DIR/link"
AssertFail 'reject symlink parent' CacheParentSafe "$TEST_DIR/link/item"
IPMI_SENSOR_CACHE="$TEST_DIR/unsafe/item"
AssertEq 'unsafe directory bypass has live data' 'direct result' "$(IPMISensorOutput)"
AssertEq 'unsafe directory remains empty' '' "$(ls -A "$TEST_DIR/unsafe")"
IPMI_SENSOR_CACHE="$CACHE_DIR/ipmi.cache"
AssertEq 'BMC output combined' $'Remote Access Controller\nIPMI Version : 2.0' "$(OMSABmcOutput)"
AssertEq 'BMC cache private' 600 "$(stat -c '%a' "$OMSA_BMC_CACHE")"
AssertEq 'summary scoped and cached' $'Remote Access Controller Information\nIP Address : 192.0.2.1' "$(OMSABmcSummaryOutput)"
AssertEq 'summary cache private' 600 "$(stat -c '%a' "$OMSA_BMC_SUMMARY_CACHE")"
OMSA_MOCK=failed
AssertEq 'BMC cache hit' $'Remote Access Controller\nIPMI Version : 2.0' "$(OMSABmcOutput)"
AssertEq 'summary cache hit' $'Remote Access Controller Information\nIP Address : 192.0.2.1' "$(OMSABmcSummaryOutput)"

# 実際のパッケージインストールや認証情報作成を行わず、関数レベルの管理操作を確認。
SCRIPT_UID=0
SUDO_USER=zabbix
SUDO_UID=12345
AssertFail 'zabbix administrative operation denied' AdminOperationAllowed
AssertFail 'zabbix install denied' InstallPackages
REDFISH_CONFIG="$TEST_DIR/denied.conf"
AssertFail 'zabbix config creation denied' CreateRedfishConfig
AssertEq 'denied config absent' no "$(if [ -e "$REDFISH_CONFIG" ]; then echo yes; else echo no; fi)"
unset SUDO_USER SUDO_UID
AssertEq 'direct administrator allowed' 0 "$(AdminOperationAllowed; echo $?)"
SCRIPT_UID="$ORIGINAL_UID"

# 標準設定と、空白・コロン・引用符・バックスラッシュを含む架空の認証情報を確認。
REDFISH_CONFIG="$TEST_DIR/redfish.conf"
REDFISH_BASE_ENV=""
REDFISH_BASE=https://169.254.0.1
cat > "$REDFISH_CONFIG" <<'CONF'
# REDFISH_BASE="https://192.0.2.10"
# comment
insecure
silent
show-error
connect-timeout = 5
max-time = 12
user = "test-user:fake :pass\\word\"quote"
noproxy = "*"
--cacert "/etc/ssl/certs/example-ca.pem"
capath = "/etc/ssl/certs"
CONF
chmod 600 "$REDFISH_CONFIG"
GOOD_CONF="$(cat "$REDFISH_CONFIG")"
FILTERED="$(FilterRedfishConfig < "$REDFISH_CONFIG")"
AssertEq 'trusted CA option preserved' 'cacert = "/etc/ssl/certs/example-ca.pem"' "$(printf '%s\n' "$FILTERED" | grep '^cacert = ')"
AssertEq 'standard config keeps credential unchanged' 'user = "test-user:fake :pass\\word\"quote"' "$(printf '%s\n' "$FILTERED" | grep '^user = ')"

# curlを模擬。通信は行わず、渡されたオプションと設定データのみ確認する。
function RunWithTimeout {
	printf '%s\n' "$@" > "$TEST_DIR/curl.args"
	cat > "$TEST_DIR/curl.stdin"
	printf '%s\n' '{"fixture":true}'
}
AssertEq 'Redfish valid config' '{"fixture":true}' "$(RedfishGet /redfish/v1/)"
AssertEq 'curlrc disabled first' -q "$(sed -n '2p' "$TEST_DIR/curl.args")"
AssertEq 'config only by stdin' "$FILTERED" "$(cat "$TEST_DIR/curl.stdin")"
AssertEq 'configured HTTPS destination' 'https://192.0.2.10/redfish/v1/' "$(tail -1 "$TEST_DIR/curl.args")"
AssertEq 'credential not on command line' 0 "$(grep -c 'fake' "$TEST_DIR/curl.args" || true)"
AssertEq 'GET enforced' GET "$(grep -A1 '^--request$' "$TEST_DIR/curl.args" | tail -1)"
AssertEq 'HTTP(S) only' '=http,https' "$(grep -A1 '^--proto$' "$TEST_DIR/curl.args" | tail -1)"
REDFISH_BASE_ENV=http://198.51.100.1
REDFISH_BASE="$REDFISH_BASE_ENV"
AssertEq 'explicit base environment' '{"fixture":true}' "$(RedfishGet /redfish/v1/)"
AssertEq 'explicit HTTP base retained' 'http://198.51.100.1/redfish/v1/' "$(tail -1 "$TEST_DIR/curl.args")"
REDFISH_BASE_ENV=""
for OPTION in 'output = "/tmp/unwanted"' 'config = "/tmp/other.conf"' 'url = "https://example.invalid"' 'header = "Example: value"' 'request = POST' 'data = x' 'next' 'user = "x" extra' 'max-time = invalid'; do
	printf '%s\n%s\n' "$GOOD_CONF" "$OPTION" > "$REDFISH_CONFIG"
	rm -f "$TEST_DIR/curl.args"
	AssertFail "reject unsafe config option ${OPTION%% *}" RedfishGet /redfish/v1/
	AssertEq 'curl not called' no "$(if [ -e "$TEST_DIR/curl.args" ]; then echo yes; else echo no; fi)"
done
printf '%s\n' "$GOOD_CONF" > "$REDFISH_CONFIG"
REDFISH_BASE_ENV='file:///tmp/'
REDFISH_BASE="$REDFISH_BASE_ENV"
AssertFail 'reject non-HTTP(S) scheme' RedfishGet /redfish/v1/
REDFISH_BASE_ENV=""
AssertFail 'reject non-Redfish URI' RedfishGet /other/
printf '%s\nuser = "x\ry"\n' "$GOOD_CONF" > "$REDFISH_CONFIG"
AssertFail 'embedded control character rejected' RedfishGet /redfish/v1/
printf '%s\n' "$GOOD_CONF" | sed 's/$/\r/' > "$REDFISH_CONFIG"
AssertEq 'CRLF config supported' '{"fixture":true}' "$(RedfishGet /redfish/v1/)"
printf '%17000s' x > "$REDFISH_CONFIG"
AssertFail 'oversized config rejected' ReadRedfishConfig
rm "$REDFISH_CONFIG"
ln -s "$TEST_DIR/target" "$REDFISH_CONFIG"
AssertFail 'symlink config rejected' RedfishAvailable

# 生成時に旧ファイルへの直接書き込みをせず、0600で置換する。
REDFISH_CONFIG="$TEST_DIR/new.conf"
printf '\nexample-user\nexample-password\n' | CreateRedfishConfig >/dev/null 2>&1
AssertEq 'created config private' 600 "$(stat -c '%a' "$REDFISH_CONFIG")"
AssertEq 'created config is readable by filter' 0 "$(FilterRedfishConfig < "$REDFISH_CONFIG" >/dev/null; echo $?)"
REDFISH_CONFIG="$TEST_DIR/new-link.conf"
ln -s "$TEST_DIR/target" "$REDFISH_CONFIG"
printf 'y\n\nexample-user\nexample-password\n' | CreateRedfishConfig >/dev/null 2>&1
AssertEq 'config creation does not modify link target' unchanged "$(cat "$TEST_DIR/target")"
AssertEq 'configuration link replaced by regular file' no "$(if [ -L "$REDFISH_CONFIG" ]; then echo yes; else echo no; fi)"
printf '\nSecurity compatibility test: OK\n\n'
