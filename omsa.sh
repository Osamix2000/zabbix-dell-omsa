#!/bin/bash

# Dellハードウェア監視用スクリプト
# 既存のomsa.*キー互換を維持しつつ、OMSA未導入環境ではローカルコマンド等へフォールバックします。

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_VERSION="2.0.3"
SCRIPT_NAME="$(basename "$0")"
SCRIPT_UID="$(id -u 2>/dev/null || echo unknown)"

# Ubuntu 26.04等の互換環境では、OMSA専用LD_LIBRARY_PATHを付与する
# /usr/local/sbin/omreportラッパーを優先します。
# 明示されたOMSABINは変更せず、ラッパーが無い環境では従来パスへ戻します。
function SelectOMSABin {
	local WRAPPER="${1:-/usr/local/sbin/omreport}"
	local NATIVE="${2:-/opt/dell/srvadmin/bin/omreport}"

	if [ -n "${OMSABIN:-}" ]; then
		printf '%s\n' "$OMSABIN"
	elif [ -x "$WRAPPER" ]; then
		printf '%s\n' "$WRAPPER"
	else
		printf '%s\n' "$NATIVE"
	fi
}

OMSABIN="$(SelectOMSABin)"
REDFISH_BASE_ENV="${REDFISH_BASE:-}"
REDFISH_BASE="${REDFISH_BASE:-https://169.254.0.1}"
REDFISH_CONFIG="${REDFISH_CONFIG:-/home/zabbix/.config/dell-redfish.conf}"
COMMAND_TIMEOUT="${COMMAND_TIMEOUT:-12}"
OMSA_TIMEOUT="${OMSA_TIMEOUT:-12}"
IPMI_TIMEOUT="${IPMI_TIMEOUT:-12}"
# Zabbixから同時に複数アイテムが実行されるとipmitoolが詰まりやすいため、既定では長めにキャッシュします。
IPMI_CACHE_TTL="${IPMI_CACHE_TTL:-240}"
# キャッシュは実行UID専用のディレクトリに置き、共用領域の固定ファイルを使用しない。
if [ "$SCRIPT_UID" = "0" ]; then
	CACHE_DIR="/run/dell_hw_monitor"
else
	CACHE_DIR="/tmp/dell_hw_monitor_${SCRIPT_UID}"
fi
IPMI_SENSOR_CACHE_LOCK="${IPMI_SENSOR_CACHE_LOCK:-${CACHE_DIR}/ipmi_sensor.lock}"
PERCCLI_TIMEOUT="${PERCCLI_TIMEOUT:-12}"
IPMI_SENSOR_CACHE="${IPMI_SENSOR_CACHE:-${CACHE_DIR}/ipmi_sensor.cache}"
# OMSAのBMC/iDRAC情報は初回取得が不安定な場合があるため、短時間キャッシュします。
OMSA_BMC_CACHE_TTL="${OMSA_BMC_CACHE_TTL:-240}"
OMSA_BMC_CACHE="${OMSA_BMC_CACHE:-${CACHE_DIR}/omsa_bmc.cache}"
OMSA_BMC_CACHE_LOCK="${OMSA_BMC_CACHE_LOCK:-${CACHE_DIR}/omsa_bmc.lock}"
# system summaryにのみ存在するiDRAC IPv4関連情報の短時間キャッシュ。
# 全体のsystem summaryではなくRemote Access Controller節のみを保存する。
OMSA_BMC_SUMMARY_CACHE="${OMSA_BMC_SUMMARY_CACHE:-${CACHE_DIR}/omsa_summary.cache}"
# 温度センサーが取得不可の場合に返す値です。ZabbixのNumeric(float)向けに文字列ではなく数値を返します。
TEMP_UNSUPPORTED_VALUE="${TEMP_UNSUPPORTED_VALUE:--273}"
# ZabbixのunitsがBの場合、表示は1024換算になるため、既定では表示合わせで1024換算にします。
# 厳密な10進バイト値を返したい場合は SIZE_BASE=1000 を指定してください。
SIZE_BASE="${SIZE_BASE:-1024}"
PERCCLI_BIN="${PERCCLI_BIN:-}"
# iSM In-band SNMP Getは明示的に設定したホストのlocalhostにのみ問い合わせる。
ISMSNMP_CONFIG_DIR="/etc/zabbix/dell-ism-snmp"
ISMSNMP_ROOT=".1.3.6.1.4.1.674.10892.5"
DEBUG="0"
SOURCE_ONLY="0"
LAST_SOURCE=""
INSTALL_PACKAGES_FORCE="0"

function PrintHelp {
	cat <<HELP
【Dellハードウェア監視用スクリプト v${SCRIPT_VERSION}】

フォーク元:
	https://github.com/ronivay/zabbix-dell-omsa
HELP
	cat <<HELP

使い方:
	${SCRIPT_NAME} <項目> [引数...]
	${SCRIPT_NAME} --help
	${SCRIPT_NAME} --backend-status
	${SCRIPT_NAME} --test-omsa
	${SCRIPT_NAME} --test-ism
	${SCRIPT_NAME} --test-ism-snmp
	${SCRIPT_NAME} --test-ism-storage
	${SCRIPT_NAME} --test-local
	${SCRIPT_NAME} --test-ipmi
	${SCRIPT_NAME} --test-perccli
	${SCRIPT_NAME} --test-redfish
	${SCRIPT_NAME} --install-packages
	${SCRIPT_NAME} --create-redfish-conf
	${SCRIPT_NAME} --debug <項目> [引数...]
	${SCRIPT_NAME} --source <項目> [引数...]

主な項目:
	model                         モデル名を取得
	stag                          サービスタグを取得
	bios                          BIOSバージョンを取得
	idrac                         iDRAC/BMC情報を取得
	ismstatus                     iSMサービスとiDRACの接続状態を取得
	status                        全体状態を取得
	fandiscovery                  ファン一覧を取得
	fanstatus <fan> <status|rpm>  ファン状態/RPMを取得
	tempdiscovery                 温度センサー一覧を取得
	tempstatus <temp>              温度を取得(空白入り名称も自動結合)
	psudiscovery                  電源ユニット系センサー一覧を取得
	psustatus <psu>               電源ユニット系状態を取得
	vddiscovery                   仮想ディスク一覧を取得
	vdstatus <vd> <ctrl> <status|raid|size>
	pddiscovery                   物理ディスク一覧を取得
	pdstatus <pd> <ctrl> <status|pfailure>
	battdiscovery                 バッテリー/BBU一覧を取得
	battstatus <battery> <health|status|reading|probe>
	bmc <項目>                    BMC/iDRAC関連情報を取得

手動作業用オプション:
	--install-packages             現在のOSに合わせて必要パッケージをインストールし、IPMI関連サービスを有効化
	--create-redfish-conf          Redfish用curl設定ファイルを対話形式で作成

取得優先順位:
	1. OMSA
	2. ローカルコマンド(dmidecode, ipmitool -I open, perccli)
	3. Redfish
	4. racadm(現時点では補助扱い)

補足:
	OMSAで正常に取得できる場合はOMSAの値を優先します。
	明示設定済みのiSM経由SNMPは、全体状態・ファン・RAM・物理/仮想ディスク・温度の取得元としてOMSAの次に使用します。
	OMSAが未導入、失敗、非対応、対象項目が空の場合のみ他の方法で取得します。
	OMSAがCritical/Failed/Degraded等の異常値を返した場合は、その値を採用します。
	状態値は可能な範囲でOK/Warning/Critical/Unknown/Unsupportedへ正規化します。
	取得できない項目はUnknownまたはUnsupportedを返します。
	温度の数値アイテムは、取得不可時に既定で-273を返します。
	Redfish認証情報は/home/zabbix/.config/dell-redfish.confを使用します。
	ipmitoolのsensor結果はキャッシュし、Zabbix実行時のタイムアウトと多重実行を抑制します。
	perccliはDell配布ファイルから別途導入する想定です。
	仮想ディスクサイズはZabbixのB単位表示に合わせ、既定で1024換算します。厳密な10進換算にしたい場合はSIZE_BASE=1000を指定してください。

現在のOS向けのインストールコマンド例:
HELP
	PrintInstallCommands 2>/dev/null || cat <<'HELP_FALLBACK'
	OSを判定できませんでした。Ubuntu/Debian系、CentOS7、AlmaLinux/RHEL/Rocky 8以降等で実行してください。
HELP_FALLBACK
	echo
}
function DebugLog {
	[ "$DEBUG" = "1" ] && echo "DEBUG: $*" >&2
}

function SetSource {
	LAST_SOURCE="$1"
}

function PrintValue {
	local SRC="$1"
	shift
	SetSource "$SRC"
	if [ "$SOURCE_ONLY" = "1" ]; then
		echo "$LAST_SOURCE"
	else
		echo "$*"
	fi
}

function PrintNoData {
	local SRC="$1"
	SetSource "$SRC"
	if [ "$SOURCE_ONLY" = "1" ]; then
		echo "$LAST_SOURCE"
	fi
	return 1
}

function IsCommand {
	command -v "$1" >/dev/null 2>&1
}

function RunWithTimeoutValue {
	local TIMEOUT_VALUE="$1"
	shift
	if IsCommand timeout; then
		timeout "$TIMEOUT_VALUE" "$@"
	else
		"$@"
	fi
}

function RunWithTimeout {
	RunWithTimeoutValue "$COMMAND_TIMEOUT" "$@"
}

function Trim {
	sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

function JsonEscape {
	sed 's/\\/\\\\/g;s/"/\\"/g'
}

function EmptyLLD {
	echo '{"data":[]}'
}

function NormalizeHealth {
	case "$1" in
		Ok|OK|ok|Optimal|Opt|Optl|Online|Onln|Ready|Enabled)
			echo "OK"
			;;
		Non-Critical|NonCritical|Warning|Warn|Dgrd|Pdgd|Degraded|Partially*)
			echo "Warning"
			;;
		Critical|Failed|Failure|Offln|Offline|Msng|Missing|UBad|Bad)
			echo "Critical"
			;;
		"")
			echo "Unknown"
			;;
		*)
			echo "$1"
			;;
	esac
}

function NormalizePdState {
	case "$1" in
		Onln|Online)
			echo "Online"
			;;
		UGood)
			echo "Ready"
			;;
		Offln|Offline|Msng|Missing|UBad)
			echo "Failed"
			;;
		rbld|Rbld|Rebuild)
			echo "Rebuild"
			;;
		*)
			echo "${1:-Unknown}"
			;;
	esac
}

function SizeToBytes {
	local VALUE="$1"
	local UNIT="$2"
	local BASE="${SIZE_BASE:-1024}"

	case "$BASE" in
		1000|1024)
			;;
		*)
			BASE="1024"
			;;
	esac

	awk -v V="$VALUE" -v U="$UNIT" -v B="$BASE" 'BEGIN {
		U=toupper(U)
		M=1
		if (U=="KB" || U=="KIB") M=B
		else if (U=="MB" || U=="MIB") M=B*B
		else if (U=="GB" || U=="GIB") M=B*B*B
		else if (U=="TB" || U=="TIB") M=B*B*B*B
		else if (U=="PB" || U=="PIB") M=B*B*B*B*B
		printf "%.0f\n", V*M
	}'
}

function OMSARun {
	[ -x "$OMSABIN" ] || return 127
	RunWithTimeoutValue "$OMSA_TIMEOUT" "$OMSABIN" "$@" 2>&1
}

function OMSAUsable {
	[ -x "$OMSABIN" ] || return 1
	local OUT
	OUT="$(OMSARun chassis info)" || return 1
	[ -n "$OUT" ] || return 1
	echo "$OUT" | grep -q "^Chassis" || return 1
	return 0
}

function OMSAValueOrEmpty {
	local OUT
	OUT="$(OMSARun "$@")" || return 1
	[ -n "$OUT" ] || return 1
	echo "$OUT"
	return 0
}

function FindPerccli {
	if [ -n "$PERCCLI_BIN" ] && [ -x "$PERCCLI_BIN" ]; then
		echo "$PERCCLI_BIN"
		return 0
	fi

	for BIN in \
		/opt/MegaRAID/perccli/perccli64 \
		/opt/MegaRAID/perccli/perccli \
		/opt/MegaRAID/storcli/storcli64 \
		/opt/MegaRAID/storcli/storcli \
		/usr/sbin/perccli64 \
		/usr/sbin/perccli \
		/usr/sbin/storcli64 \
		/usr/sbin/storcli \
		/usr/bin/perccli64 \
		/usr/bin/perccli \
		/usr/bin/storcli64 \
		/usr/bin/storcli
	do
		[ -x "$BIN" ] && echo "$BIN" && return 0
	done

	return 1
}

function PerccliRun {
	local BIN
	BIN="$(FindPerccli)" || return 127
	RunWithTimeoutValue "$PERCCLI_TIMEOUT" "$BIN" "$@" 2>&1
}

function PerccliControllers {
	local OUT
	OUT="$(PerccliRun show)" || return 1
	echo "$OUT" | awk '$1 ~ /^[0-9]+$/ {print $1}'
}

function IPMIRun {
	IsCommand ipmitool || return 127
	RunWithTimeoutValue "$IPMI_TIMEOUT" ipmitool -I open "$@" 2>&1
}

# キャッシュの親ディレクトリは実行UIDが所有する0700の実ディレクトリに限定する。
# 明示指定のキャッシュパスも、他ユーザーが差し替えられる親ディレクトリは拒否する。
function CacheParentSafe {
	local FILE="$1" DIR CURRENT INFO OWNER MODE
	DIR="$(dirname -- "$FILE")" || return 1
	[[ "$DIR" == /* ]] || return 1
	if [ "$DIR" = "$CACHE_DIR" ]; then
		mkdir -m 700 -- "$DIR" 2>/dev/null || true
	fi
	[ -d "$DIR" ] && [ ! -L "$DIR" ] || return 1
	[ "$(stat -c '%u:%a' -- "$DIR" 2>/dev/null)" = "$SCRIPT_UID:700" ] || return 1
	[ "$(readlink -f -- "$DIR" 2>/dev/null)" = "$DIR" ] || return 1
	CURRENT="$(dirname -- "$DIR")"
	while [ "$CURRENT" != "/" ]; do
		INFO="$(stat -c '%u:%a' -- "$CURRENT" 2>/dev/null)" || return 1
		OWNER="${INFO%:*}"
		MODE="${INFO#*:}"
		[[ "$MODE" =~ ^[0-7]{3,4}$ ]] || return 1
		[[ "$OWNER" == 0 || "$OWNER" == "$SCRIPT_UID" ]] || return 1
		# /tmpと/var/tmpのroot所有stickyディレクトリだけは例外とする。
		if [[ "$CURRENT" == "/tmp" || "$CURRENT" == "/var/tmp" ]] && [ "$INFO" = "0:1777" ]; then
			:
		elif (( (8#$MODE & 022) != 0 )); then
			return 1
		fi
		CURRENT="$(dirname -- "$CURRENT")"
	done
	return 0
}

function CacheFileTrusted {
	local FILE="$1" INFO
	[ -f "$FILE" ] && [ ! -L "$FILE" ] || return 1
	INFO="$(stat -c '%u:%a:%h' -- "$FILE" 2>/dev/null)" || return 1
	case "$INFO" in
		"$SCRIPT_UID:600:1"|"$SCRIPT_UID:400:1") return 0 ;;
		*) return 1 ;;
	esac
}

function CacheFileSafe {
	CacheFileTrusted "$1" && [ -s "$1" ]
}

function CacheIsFresh {
	local FILE="$1" TTL="$2" NOW MTIME AGE
	CacheFileSafe "$FILE" || return 1
	[[ "$TTL" =~ ^[0-9]+$ ]] || return 1
	NOW="$(date +%s)"
	MTIME="$(stat -c %Y -- "$FILE" 2>/dev/null)" || return 1
	AGE=$((NOW - MTIME))
	[ "$AGE" -ge 0 ] && [ "$AGE" -le "$TTL" ]
}

# mktempで作成した0600ファイルを同じディレクトリ内で置換する。
function CacheStore {
	local FILE="$1" VALUE="$2" TMPFILE
	CacheParentSafe "$FILE" || return 1
	if [ -e "$FILE" ] || [ -L "$FILE" ]; then
		CacheFileTrusted "$FILE" || return 1
	fi
	TMPFILE="$(mktemp "${FILE}.XXXXXXXX" 2>/dev/null)" || return 1
	if printf '%s\n' "$VALUE" > "$TMPFILE" && mv -fT -- "$TMPFILE" "$FILE" 2>/dev/null; then
		return 0
	fi
	rm -f -- "$TMPFILE"
	return 1
}

function CacheLockSafe {
	local LOCK="$1"
	[ -d "$LOCK" ] && [ ! -L "$LOCK" ] || return 1
	[ "$(stat -c '%u:%a' -- "$LOCK" 2>/dev/null)" = "$SCRIPT_UID:700" ]
}

function RemoveStaleIPMILock {
	local LOCK="$1" LIMIT="${2:-30}" NOW MTIME AGE
	CacheLockSafe "$LOCK" || return 0
	NOW="$(date +%s)"
	MTIME="$(stat -c %Y -- "$LOCK" 2>/dev/null)" || return 0
	AGE=$((NOW - MTIME))
	if [ "$AGE" -gt "$LIMIT" ]; then
		rmdir -- "$LOCK" 2>/dev/null || true
	fi
}

function IPMISensorOutput {
	local OUT WAIT_COUNT
	# 安全なキャッシュ領域を準備できない環境では直接取得を継続する。
	if ! CacheParentSafe "$IPMI_SENSOR_CACHE" || ! CacheParentSafe "$IPMI_SENSOR_CACHE_LOCK"; then
		OUT="$(IPMIRun sensor)" || return 1
		[ -n "$OUT" ] || return 1
		printf '%s\n' "$OUT"
		return
	fi

	# 新しいキャッシュがあれば即返す
	if CacheIsFresh "$IPMI_SENSOR_CACHE" "$IPMI_CACHE_TTL"; then
		cat "$IPMI_SENSOR_CACHE"
		return 0
	fi

	RemoveStaleIPMILock "$IPMI_SENSOR_CACHE_LOCK" 30

	# 複数アイテム同時実行時にipmitoolを多重起動しないように簡易ロックする
	if mkdir -m 700 -- "$IPMI_SENSOR_CACHE_LOCK" 2>/dev/null; then
		if ! OUT="$(IPMIRun sensor)" || [ -z "$OUT" ]; then
			rmdir "$IPMI_SENSOR_CACHE_LOCK" 2>/dev/null || true
			if CacheFileSafe "$IPMI_SENSOR_CACHE"; then
				cat "$IPMI_SENSOR_CACHE"
				return 0
			fi
			return 1
		fi
		CacheStore "$IPMI_SENSOR_CACHE" "$OUT" || true
		rmdir "$IPMI_SENSOR_CACHE_LOCK" 2>/dev/null || true
		printf '%s
' "$OUT"
		return 0
	fi

	# 他プロセスが更新中の場合、少し待ってから新しいキャッシュを使う
	WAIT_COUNT=0
	while [ "$WAIT_COUNT" -lt 10 ]; do
		if CacheIsFresh "$IPMI_SENSOR_CACHE" "$IPMI_CACHE_TTL"; then
			cat "$IPMI_SENSOR_CACHE"
			return 0
		fi
		sleep 0.1
		WAIT_COUNT=$((WAIT_COUNT + 1))
	done

	# キャッシュが無い場合だけ最後に直接取得を試す
	OUT="$(IPMIRun sensor)" || return 1
	[ -n "$OUT" ] || return 1
	CacheStore "$IPMI_SENSOR_CACHE" "$OUT" || true
	printf '%s
' "$OUT"
}
function QueryOMSABmc {
	local OUT OUT_REMOTE OUT_BMC
	OUT_REMOTE="$(OMSARun chassis remoteaccess 2>/dev/null)" || true
	OUT_BMC="$(OMSARun chassis bmc 2>/dev/null)" || true
	OUT="${OUT_REMOTE}"
	[ -n "$OUT_BMC" ] && OUT="${OUT}${OUT:+$'\n'}${OUT_BMC}"
	if [ -z "$OUT" ] && [ -x "$OMSABIN" ]; then
		sleep 1
		OUT_REMOTE="$(OMSARun chassis remoteaccess 2>/dev/null)" || true
		OUT_BMC="$(OMSARun chassis bmc 2>/dev/null)" || true
		OUT="${OUT_REMOTE}"
		[ -n "$OUT_BMC" ] && OUT="${OUT}${OUT:+$'\n'}${OUT_BMC}"
	fi
	[ -n "$OUT" ] || return 1
	printf '%s\n' "$OUT"
}

function OMSABmcOutput {
	local OUT WAIT_COUNT
	if ! CacheParentSafe "$OMSA_BMC_CACHE" || ! CacheParentSafe "$OMSA_BMC_CACHE_LOCK"; then
		QueryOMSABmc
		return
	fi
	# BMC/iDRAC情報はZabbixの複数アイテムから同時に呼ばれやすいためキャッシュする。
	if CacheIsFresh "$OMSA_BMC_CACHE" "$OMSA_BMC_CACHE_TTL"; then
		cat "$OMSA_BMC_CACHE"
		return 0
	fi
	RemoveStaleIPMILock "$OMSA_BMC_CACHE_LOCK" 30
	if mkdir -m 700 -- "$OMSA_BMC_CACHE_LOCK" 2>/dev/null; then
		OUT="$(QueryOMSABmc)" || OUT=""

		if [ -n "$OUT" ]; then
			CacheStore "$OMSA_BMC_CACHE" "$OUT" || true
			rmdir "$OMSA_BMC_CACHE_LOCK" 2>/dev/null || true
			printf '%s
' "$OUT"
			return 0
		fi

		rmdir "$OMSA_BMC_CACHE_LOCK" 2>/dev/null || true
		# 取得に失敗しても古いキャッシュがあれば、初回Unsupported化を避けるため利用する
		if CacheFileSafe "$OMSA_BMC_CACHE"; then
			cat "$OMSA_BMC_CACHE"
			return 0
		fi
		return 1
	fi

	WAIT_COUNT=0
	while [ "$WAIT_COUNT" -lt 20 ]; do
		if CacheIsFresh "$OMSA_BMC_CACHE" "$OMSA_BMC_CACHE_TTL"; then
			cat "$OMSA_BMC_CACHE"
			return 0
		fi
		sleep 0.1
		WAIT_COUNT=$((WAIT_COUNT + 1))
	done

	if CacheFileSafe "$OMSA_BMC_CACHE"; then
		cat "$OMSA_BMC_CACHE"
		return 0
	fi
	return 1
}

function ExtractOmreportField {
	local FIELD="$1"
	awk -v FIELD="$FIELD" '
		$0 ~ "^[[:space:]]*" FIELD "[[:space:]]*:" {
			value=$0
			# $1=""のようなフィールド再構築は値に含まれる":"も消してしまう。
			# 最初の「項目名:」だけを除去して、0:1:0等のID全体を維持する。
			sub(/^[^:]*:[[:space:]]*/, "", value)
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
			print value
			exit
		}
	'
}


# omreportのlist形式はバージョンやコマンドによって空白位置や単位の付け方が変わるため、
# 固定列ではなく「項目名 : 値」を基準に解析します。11.0系/11.1系の両方を同じ処理で扱います。
# 値の中のコロンはDell物理ディスクID (例: 0:1:0) に使うため保持する。
function ExtractOmreportFields {
	local FIELD="$1"
	awk -v FIELD="$FIELD" '
		$0 ~ "^[[:space:]]*" FIELD "[[:space:]]*:" {
			value=$0
			sub(/^[^:]*:[[:space:]]*/, "", value)
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
			print value
		}
	'
}

function ExtractOmreportNumber {
	local FIELD="$1"
	local VALUE
	VALUE="$(ExtractOmreportField "$FIELD")"
	[ -n "$VALUE" ] || return 1
	printf '%s\n' "$VALUE" | grep -Eo -- '-?[0-9]+([.][0-9]+)?' | head -1
}

function ExtractOmreportBlockByIndex {
	local INDEX="$1"
	awk -F':' -v IDX="$INDEX" '
		function trim(s) {
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
			return s
		}
		/^[[:space:]]*Index[[:space:]]*:/ {
			v=$0
			sub(/^[^:]*:/, "", v)
			v=trim(v)
			if (in_block && v != IDX) exit
			in_block=(v == IDX)
		}
		in_block {print}
	'
}

function ExtractBmcIPv4Field {
	local FIELD="$1"
	awk -F':' -v FIELD="$FIELD" '
		/^[[:space:]]*IPv4 Address[[:space:]]*:/ {
			v=$2
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
			if (FIELD == "IP Address" && v ~ /^[0-9.]+$/) { print v; exit }
		}
		/^[[:space:]]*IPv4 Address[[:space:]]*$/ { in_ipv4=1; next }
		in_ipv4 && /^[[:space:]]*IPv6 Address/ { in_ipv4=0 }
		in_ipv4 && $0 ~ "^[[:space:]]*" FIELD "[[:space:]]*:" {
			$1=""
			sub(/^:/, "", $0)
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", $0)
			print $0
			exit
		}
	'
}

# system summaryのRemote Access Controller節だけを取得して短時間キャッシュする。
# 機器の通常のNIC情報をiDRAC管理IPと取り違えないために節を限定する。
function OMSABmcSummaryOutput {
	local OUT SECTION
	local CACHE_OK=0
	if CacheParentSafe "$OMSA_BMC_SUMMARY_CACHE"; then
		CACHE_OK=1
	fi
	if [ "$CACHE_OK" = 1 ] && CacheIsFresh "$OMSA_BMC_SUMMARY_CACHE" "$OMSA_BMC_CACHE_TTL"; then
		cat "$OMSA_BMC_SUMMARY_CACHE"
		return 0
	fi

	OUT="$(OMSARun system summary 2>/dev/null)" || return 1
	SECTION="$(printf '%s\n' "$OUT" | awk '
		/^[[:space:]]*Remote Access Controller Information[[:space:]]*$/ {in_section=1; print; next}
		in_section && /^[[:space:]]*---+[[:space:]]*$/ {exit}
		in_section {print}
	')"
	[ -n "$SECTION" ] || return 1

	if [ "$CACHE_OK" = 1 ]; then
		CacheStore "$OMSA_BMC_SUMMARY_CACHE" "$SECTION" || true
	fi
	printf '%s\n' "$SECTION"
}

# system summary内の管理コントローラー節だけからIPv4アドレス類を抽出する。
# MACやOS側Network Data節には一致させない。
function ExtractSummaryBmcIPv4Field {
	local FIELD="$1"
	awk -v FIELD="$FIELD" '
		/^[[:space:]]*Remote Access Controller Information[[:space:]]*$/ {in_section=1; next}
		in_section && /^[[:space:]]*---+[[:space:]]*$/ {exit}
		in_section && $0 ~ "^[[:space:]]*" FIELD "[[:space:]]*:" {
			v=$0
			sub(/^[^:]*:[[:space:]]*/, "", v)
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
			if (v !~ /^[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+$/) exit
			n=split(v, octet, ".")
			if (n != 4) exit
			for (i=1; i<=4; i++) if (octet[i] > 255) exit
			print v
			exit
		}
	'
}

function NormalizeLicenseValue {
	local VALUE="$*"
	VALUE="$(printf '%s
' "$VALUE" | Trim)"
	case "$VALUE" in
		""|BMC|bmc|Unknown|UNKNOWN|None|none|Unsupported|Baseboard*)
			return 1
			;;
	esac
	if printf '%s
' "$VALUE" | grep -Eiq 'Enterprise|Express|Basic|Datacenter|Data[ -]?Center|iDRAC[0-9].*(Enterprise|Express|Basic)'; then
		printf '%s
' "$VALUE"
		return 0
	fi
	# Device Typeが単なるBMCではなく、ライセンスらしい文字列の場合のみ返す
	return 1
}

function ExtractBmcLicenseOMSA {
	local OUT="$1"
	local VALUE
	VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "License Description")"
	VALUE="$(NormalizeLicenseValue "$VALUE")" && { printf '%s
' "$VALUE"; return 0; }
	VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "License Type")"
	VALUE="$(NormalizeLicenseValue "$VALUE")" && { printf '%s
' "$VALUE"; return 0; }
	VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "License")"
	VALUE="$(NormalizeLicenseValue "$VALUE")" && { printf '%s
' "$VALUE"; return 0; }

	# OMSAで取得できたDevice Typeは既存テンプレート互換のため、そのまま返します。
	# Redfish/racadm等の非OMSA取得でBMC/Baseboard系しか取れない場合は、ライセンス種別ではないためUnsupported扱いにします。
	VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "Device Type" | Trim)"
	[ -n "$VALUE" ] && { printf '%s
' "$VALUE"; return 0; }
	return 1
}

function FindRacadm {
	local BIN
	for BIN in \
		racadm \
		/opt/dell/srvadmin/sbin/racadm \
		/opt/dell/srvadmin/bin/racadm \
		/opt/dell/srvadmin/bin/idracadm7 \
		/opt/dell/srvadmin/sbin/idracadm7
	do
		if command -v "$BIN" >/dev/null 2>&1; then
			command -v "$BIN"
			return 0
		fi
		[ -x "$BIN" ] && echo "$BIN" && return 0
	done
	return 1
}

function RacadmLicense {
	local BIN OUT VALUE
	BIN="$(FindRacadm)" || return 1
	OUT="$(RunWithTimeoutValue "$COMMAND_TIMEOUT" "$BIN" license view 2>/dev/null)" || return 1
	VALUE="$(printf '%s
' "$OUT" | awk -F'=' '/License Description|License Type|License/ {v=$2; gsub(/^[[:space:]]+|[[:space:]]+$/, "", v); print v; exit}')"
	[ -n "$VALUE" ] || VALUE="$(printf '%s
' "$OUT" | awk -F':' '/License Description|License Type|License/ {v=$2; gsub(/^[[:space:]]+|[[:space:]]+$/, "", v); print v; exit}')"
	VALUE="$(NormalizeLicenseValue "$VALUE")" || return 1
	printf '%s
' "$VALUE"
}

function RedfishLicenseLegacy {
	local OUT MEMBER VALUE
	OUT="$(RedfishGet /redfish/v1/Dell/Managers/iDRAC.Embedded.1/DellLicenseCollection 2>/dev/null)" || return 1
	[ -n "$OUT" ] || return 1
	VALUE="$(printf '%s
' "$OUT" | tr -d '\n' | JsonStringValue "LicenseDescription")"
	VALUE="$(NormalizeLicenseValue "$VALUE")" && { printf '%s
' "$VALUE"; return 0; }
	MEMBER="$(printf '%s
' "$OUT" | tr -d '\n' | sed -n 's/.*"@odata.id"[[:space:]]*:[[:space:]]*"\([^"]*DellLicenseCollection[^"]*\)".*/\1/p' | head -1)"
	[ -n "$MEMBER" ] || return 1
	OUT="$(RedfishGet "$MEMBER" 2>/dev/null)" || return 1
	VALUE="$(printf '%s
' "$OUT" | tr -d '\n' | JsonStringValue "LicenseDescription")"
	VALUE="$(NormalizeLicenseValue "$VALUE")" && { printf '%s
' "$VALUE"; return 0; }
	VALUE="$(printf '%s
' "$OUT" | tr -d '\n' | JsonStringValue "LicenseType")"
	VALUE="$(NormalizeLicenseValue "$VALUE")" && { printf '%s
' "$VALUE"; return 0; }
	VALUE="$(printf '%s
' "$OUT" | tr -d '\n' | JsonStringValue "Name")"
	VALUE="$(NormalizeLicenseValue "$VALUE")" && { printf '%s
' "$VALUE"; return 0; }
	return 1
}

# Dell OEMの新旧APIで、JSON配列と従来の文字列の両方を厳密に解析する。
# メンバーのURIはiDRACライセンス用の既知のパスだけを許可し、認証情報を別の接続先に送らない。
function RedfishLicenseMembers {
	local OUT="$1"
	printf '%s\n' "$OUT" | python3 -c '
import json
import re
import sys

try:
	data = json.load(sys.stdin)
	members = data.get("Members")
	if not isinstance(members, list) or not 1 <= len(members) <= 8:
		sys.exit(1)
	# 不完全なページからライセンスを断定しない。
	if data.get("Members@odata.nextLink") or data.get("Members@odata.count", len(members)) != len(members):
		sys.exit(1)
	pattern = re.compile(r"/redfish/v1/(?:Managers/iDRAC\.Embedded\.1/Oem/Dell/DellLicenses|Dell/Managers/iDRAC\.Embedded\.1/DellLicenseCollection)/[A-Za-z0-9_.~-]+")
	uris = []
	for member in members:
		uri = member.get("@odata.id")
		if not isinstance(uri, str) or not pattern.fullmatch(uri) or uri.rsplit("/", 1)[-1] in (".", ".."):
			sys.exit(1)
		uris.append(uri)
	if len(set(uris)) != len(uris):
		sys.exit(1)
	print("\n".join(uris))
except (ValueError, TypeError, AttributeError):
	sys.exit(1)
' 2>/dev/null
}

function RedfishLicenseDescription {
	local OUT="$1" LEGACY="$2"
	printf '%s\n' "$OUT" | python3 -c '
import json
import re
import sys

try:
	data = json.load(sys.stdin)
	status = data.get("Status", {})
	if not isinstance(status, dict):
		sys.exit(2)
	if status.get("State", "Enabled") != "Enabled":
		sys.exit(1)
	state = data.get("LicenseStatus")
	if state is not None and (not isinstance(state, str) or state.lower() not in ("ok", "active", "valid", "installed", "enabled")):
		sys.exit(1)
	def valid(value):
		return (
			isinstance(value, str) and len(value) <= 200
			and not any(ord(c) < 32 or ord(c) == 127 for c in value)
			and not re.search(r"\b(?:expired|revoked|invalid)\b", value, re.I)
			and (
				(re.match(r"^(?:Dell[ -]+)?iDRAC[0-9]*\b", value, re.I) and re.search(r"\b(?:Enterprise|Express|Basic|Datacenter|Data[ -]?Center)\b", value, re.I))
				or (sys.argv[1] == "1" and re.fullmatch(r"Enterprise|Express|Basic|Datacenter|Data[ -]?Center", value, re.I))
			)
		)
	descriptions = data.get("LicenseDescription", [])
	if isinstance(descriptions, str):
		descriptions = [descriptions]
	if not isinstance(descriptions, list):
		sys.exit(2)
	if sys.argv[1] == "1" and not descriptions:
		descriptions = [data.get("LicenseType"), data.get("Name")]
	values = {v for v in descriptions if valid(v)}
	if len(values) > 1:
		sys.exit(2)
	if not values:
		sys.exit(1)
	print(values.pop())
except (ValueError, TypeError, AttributeError):
	sys.exit(2)
' "$LEGACY" 2>/dev/null
}

function RedfishLicense {
	local OUT MEMBERS MEMBER VALUE RESULT="" LEGACY=0 RC
	# python3は任意依存。既存の旧API解析も維持する。
	if ! IsCommand python3; then
		RedfishLicenseLegacy
		return
	fi
	OUT="$(RedfishGet /redfish/v1/Managers/iDRAC.Embedded.1/Oem/Dell/DellLicenses)" || {
		LEGACY=1
		OUT="$(RedfishGet /redfish/v1/Dell/Managers/iDRAC.Embedded.1/DellLicenseCollection)" || return 1
	}
	# 旧APIがライセンス本体を直接返す環境も維持する。
	if [ "$LEGACY" = "1" ]; then
		VALUE="$(RedfishLicenseDescription "$OUT" 1)" && { printf '%s\n' "$VALUE"; return 0; }
	fi
	MEMBERS="$(RedfishLicenseMembers "$OUT")" || return 1
	while IFS= read -r MEMBER; do
		OUT="$(RedfishGet "$MEMBER")" || return 1
		RC=0
		VALUE="$(RedfishLicenseDescription "$OUT" "$LEGACY")" || RC=$?
		[ "$RC" -ne 2 ] || return 1
		[ "$RC" -eq 0 ] || continue
		# 異なる種別が複数ある場合、どれが有効なライセンスか推測しない。
		[ -z "$RESULT" ] || [ "$RESULT" = "$VALUE" ] || return 1
		RESULT="$VALUE"
	done <<< "$MEMBERS"
	[ -n "$RESULT" ] || return 1
	printf '%s\n' "$RESULT"
}

function DmiGet {
	local KEY="$1"
	IsCommand dmidecode || return 127
	RunWithTimeout dmidecode -s "$KEY" 2>/dev/null | head -1 | Trim
}

# 内容の読み取りは上限付き。認証情報は引数やログに出さない。
function ReadRedfishConfig {
	local RAW LC_ALL=C
	[ -f "$REDFISH_CONFIG" ] && [ ! -L "$REDFISH_CONFIG" ] || return 1
	RAW="$(RunWithTimeoutValue 3 head -c 16385 -- "$REDFISH_CONFIG" 2>/dev/null)" || return 1
	[ -n "$RAW" ] && [ "${#RAW}" -le 16384 ] || return 1
	printf '%s\n' "$RAW"
}

function LoadRedfishBaseFromConfig {
	local RAW CONF_BASE
	[ -n "$REDFISH_BASE_ENV" ] && return 0
	if [ "$#" -gt 0 ]; then
		RAW="$1"
	else
		RAW="$(ReadRedfishConfig)" || return 0
	fi
	CONF_BASE="$(printf '%s\n' "$RAW" | sed -n 's/^#[[:space:]]*REDFISH_BASE=["'"'"']\{0,1\}\([^"'"'"'[:space:]]*\).*/\1/p' | head -1)"
	[ -n "$CONF_BASE" ] && REDFISH_BASE="$CONF_BASE"
	return 0
}

# curl設定に任意の命令を渡さない。監視用に許容するオプションのみ再構成する。
# 標準設定 (user/timeout/insecure/silent/show-error) に加え、基本的な認証・除外設定を許容。
function FilterRedfishConfig {
	LC_ALL=C awk '
		function safevalue(v) {
			return v ~ /^"([^"\\]|\\["\\tnrv])*"$/ || v ~ /^[^[:space:]"\\]+$/
		}
		{
			line=$0
			sub(/\r$/, "", line)
			if (line ~ /[\001-\010\013-\037\177]/) exit 1
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
			if (line == "" || line ~ /^#/) next
			sub(/^--/, "", line)
			if (line ~ /^(insecure|silent|show-error|fail|basic|digest|anyauth)$/) {
				print line
				next
			}
			if (!match(line, /^(user|noproxy|cacert|capath|connect-timeout|max-time)([[:space:]]*[:=][[:space:]]*|[[:space:]]+)/)) exit 1
			key=substr(line, 1, RLENGTH)
			sub(/[[:space:]:=].*$/, "", key)
			value=substr(line, RLENGTH+1)
			if (key == "connect-timeout" || key == "max-time") {
				if (value !~ /^[0-9]+([.][0-9]+)?$/) exit 1
			} else if (!safevalue(value)) exit 1
			print key " = " value
		}
	'
}

function RedfishBaseSafe {
	local PATTERN='^https?://[^[:space:]?#@]+$'
	[[ "$1" =~ $PATTERN ]]
}

function RedfishAvailable {
	[ -f "$REDFISH_CONFIG" ] && [ ! -L "$REDFISH_CONFIG" ] || return 1
	IsCommand curl || return 1
	return 0
}

function RedfishGet {
	local URI="$1" RAW CONF
	RedfishAvailable || return 127
	RAW="$(ReadRedfishConfig)" || { DebugLog "Redfish設定ファイルを安全に読み取れません。"; return 1; }
	LoadRedfishBaseFromConfig "$RAW"
	RedfishBaseSafe "$REDFISH_BASE" || { DebugLog "Redfish接続先がHTTP(S)のURLではありません。"; return 1; }
	[[ "$URI" == /redfish/* ]] || return 1
	CONF="$(printf '%s\n' "$RAW" | FilterRedfishConfig)" || { DebugLog "Redfish設定に未対応のオプションまたは不正な書式があります。"; return 1; }
	# 検証済みの設定だけを標準入力から渡す。curlrcの暗黙の読み込み・URL展開は禁止する。
	# curl設定側のタイムアウトが0でも、全体のタイムアウトは維持する。
	printf '%s\n' "$CONF" | RunWithTimeout curl -q --config - --proto '=http,https' --globoff --request GET --fail --url "${REDFISH_BASE%/}$URI" 2>/dev/null
}

function JsonStringValue {
	local KEY="$1"
	sed -n "s/.*\"${KEY}\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -1
}

function JsonNumberValue {
	local KEY="$1"
	sed -n "s/.*\"${KEY}\"[[:space:]]*:[[:space:]]*\([0-9.]*\).*/\1/p" | head -1
}

function RedfishServiceRootValue {
	local KEY="$1"
	local OUT
	OUT="$(RedfishGet /redfish/v1/)" || return 1
	[ -n "$OUT" ] || return 1
	echo "$OUT" | tr -d '\n' | JsonStringValue "$KEY"
}

function RedfishSystemValue {
	local KEY="$1"
	local OUT
	OUT="$(RedfishGet /redfish/v1/Systems/System.Embedded.1)" || return 1
	[ -n "$OUT" ] || return 1
	echo "$OUT" | tr -d '\n' | JsonStringValue "$KEY"
}

function RedfishManagerValue {
	local KEY="$1"
	local OUT
	OUT="$(RedfishGet /redfish/v1/Managers/iDRAC.Embedded.1)" || return 1
	[ -n "$OUT" ] || return 1
	echo "$OUT" | tr -d '\n' | JsonStringValue "$KEY"
}

function RedfishSystemHealth {
	local OUT HEALTH
	OUT="$(RedfishGet /redfish/v1/Systems/System.Embedded.1)" || return 1
	[ -n "$OUT" ] || return 1
	HEALTH="$(echo "$OUT" | tr -d '\n' | sed -n 's/.*"Status"[[:space:]]*:{[^}]*"HealthRollup"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
	[ -n "$HEALTH" ] || HEALTH="$(echo "$OUT" | tr -d '\n' | sed -n 's/.*"Status"[[:space:]]*:{[^}]*"Health"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
	[ -n "$HEALTH" ] || return 1
	NormalizeHealth "$HEALTH"
}

function JsonObjectLines {
	# 簡易JSONパーサーです。
	# Dell Redfishやperccliのような監視用途のJSONから、配列内の各オブジェクトを1行化します。
	tr '\n' ' ' | sed 's/}[[:space:]]*,[[:space:]]*{/}\
{/g'
}

function JsonStringValueFromLine {
	local LINE="$1"
	local KEY="$2"
	printf '%s\n' "$LINE" | JsonStringValue "$KEY"
}

function JsonNumberValueFromLine {
	local LINE="$1"
	local KEY="$2"
	printf '%s\n' "$LINE" | JsonNumberValue "$KEY"
}

function RedfishThermalOutput {
	local OUT
	OUT="$(RedfishGet /redfish/v1/Chassis/System.Embedded.1/Thermal)" || return 1
	[ -n "$OUT" ] || return 1
	printf '%s\n' "$OUT"
}

function RedfishPowerOutput {
	local OUT
	OUT="$(RedfishGet /redfish/v1/Chassis/System.Embedded.1/Power)" || return 1
	[ -n "$OUT" ] || return 1
	printf '%s\n' "$OUT"
}

function SystemModel {
	local OUT VALUE
	OUT="$(OMSAValueOrEmpty chassis info)"
	VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Chassis Model")"
	[ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return

	VALUE="$(DmiGet system-product-name)"
	[ -n "$VALUE" ] && PrintValue "dmidecode" "$VALUE" && return

	VALUE="$(RedfishSystemValue Model)"
	[ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return

	PrintValue "none" "Unknown"
}

function SystemServiceTag {
	local OUT VALUE
	OUT="$(OMSAValueOrEmpty chassis info)"
	VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Chassis Service Tag")"
	[ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return

	VALUE="$(DmiGet system-serial-number)"
	[ -n "$VALUE" ] && PrintValue "dmidecode" "$VALUE" && return

	VALUE="$(RedfishServiceRootValue ServiceTag)"
	[ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return

	VALUE="$(RedfishSystemValue SKU)"
	[ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return

	PrintValue "none" "Unknown"
}

function SystemBiosVersion {
	local OUT VALUE
	OUT="$(OMSAValueOrEmpty chassis bios)"
	VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Version")"
	[ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return

	VALUE="$(DmiGet bios-version)"
	[ -n "$VALUE" ] && PrintValue "dmidecode" "$VALUE" && return

	VALUE="$(RedfishSystemValue BiosVersion)"
	[ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return

	PrintValue "none" "Unknown"
}

function SystemIdracVersion {
	local OUT VALUE
	OUT="$(OMSAValueOrEmpty chassis info)"
	VALUE="$(printf '%s\n' "$OUT" | awk -F':' '
		BEGIN {IGNORECASE=1}
		/^[[:space:]]*iDRAC/ {
			label=$1
			value=$2
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", label)
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
			sub(/[[:space:]]+Version$/, "", label)
			if (value != "") {print label " " value; exit}
		}
	')"
	[ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return

	VALUE="$(RedfishManagerValue FirmwareVersion)"
	[ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return

	OUT="$(IPMIRun mc info)"
	VALUE="$(echo "$OUT" | awk -F':' '/Firmware Revision/ {print $2; exit}' | Trim)"
	[ -n "$VALUE" ] && PrintValue "ipmitool" "$VALUE" && return

	PrintValue "none" "none"
}
# Net-SNMPの認証設定は専用のroot管理ディレクトリに置く。
# 認証情報をコマンドライン・環境変数・ログに出さない。
function ISMSNMPAvailable {
	local DIR="$ISMSNMP_CONFIG_DIR"
	local CONF="$DIR/snmp.conf"
	[ -d "$DIR" ] && [ ! -L "$DIR" ] || return 1
	[ -f "$CONF" ] && [ ! -L "$CONF" ] || return 1
	[ "$(stat -c '%u:%a' "$DIR" 2>/dev/null)" = "0:700" ] || return 1
	case "$(stat -c '%u:%a' "$CONF" 2>/dev/null)" in
		0:600|0:400) ;;
		*) return 1 ;;
	esac
	[ -r "$CONF" ] || return 1
	grep -Eq '^[[:space:]]*defCommunity[[:space:]]+[^[:space:]#]' "$CONF" || return 1
	IsCommand snmpget && IsCommand snmpwalk && IsCommand timeout
}

function ISMSNMPRun {
	local CMD="$1" OID="$2"
	case "$CMD" in
		snmpget|snmpwalk) ;;
		*) return 1 ;;
	esac
	[[ "$OID" =~ ^[.][0-9]+([.][0-9]+)+$ ]] || return 1
	[[ "$OID" == "$ISMSNMP_ROOT".* ]] || return 1
	ISMSNMPAvailable || return 1
	LC_ALL=C SNMPCONFPATH="$ISMSNMP_CONFIG_DIR" \
		RunWithTimeoutValue 5 "$CMD" -m '' -v2c -On -Oe -t 2 -r 0 udp:127.0.0.1:161 "$OID" 2>/dev/null
}

# 正しいOIDと型の値だけを採用する。No Such Objectや部分応答は成功扱いしない。
function ISMSNMPInteger {
	local OID="$1" OUT VALUE
	OUT="$(ISMSNMPRun snmpget "$OID")" || return 1
	[[ "$OUT" == "$OID = INTEGER: "* ]] || return 1
	VALUE="${OUT#"$OID = INTEGER: "}"
	[[ "$VALUE" =~ ^-?[0-9]+$ ]] || return 1
	printf '%s\n' "$VALUE"
}

# 文字列列をOID末尾のIndexと名前の組へ変換する。
# 対象外OIDや不正な型、重複Indexは採用しない。
function ISMSNMPStringRows {
	local OID="$1" OUT LINE REST INDEX VALUE
	local RESULT="" SEEN=" "
	OUT="$(ISMSNMPRun snmpwalk "$OID")" || return 1
	[ -n "$OUT" ] || return 1
	while IFS= read -r LINE; do
		[[ "$LINE" == "$OID".* ]] || return 1
		REST="${LINE#"$OID".}"
		INDEX="${REST%% = *}"
		[[ "$INDEX" =~ ^[0-9]+([.][0-9]+)*$ ]] || return 1
		[[ "$SEEN" != *" $INDEX "* ]] || return 1
		SEEN+="$INDEX "
		[[ "$REST" == "$INDEX = STRING: \""*\" ]] || return 1
		VALUE="${REST#"$INDEX = STRING: \""}"
		VALUE="${VALUE%\"}"
		[[ "$VALUE" =~ ^[[:alnum:]][[:alnum:]_.:\ -]*$ ]] || return 1
		RESULT+="$(printf '%s\t%s' "$INDEX" "$VALUE")"$'\n'
	done <<< "$OUT"
	[ -n "$RESULT" ] || return 1
	printf '%s' "$RESULT"
}

function ISMSNMPHealth {
	case "$1" in
		1|2) echo "Unknown" ;;
		3) echo "OK" ;;
		4) echo "Warning" ;;
		5|6) echo "Critical" ;;
		*) return 1 ;;
	esac
}

# DellStatusProbeは下限側の警告・異常(7～10)も区別する。
function ISMSNMPProbeHealth {
	case "$1" in
		7) echo "Warning" ;;
		8|9|10) echo "Critical" ;;
		*) ISMSNMPHealth "$1" ;;
	esac
}

function SystemStatusISMSNMP {
	local VALUE
	VALUE="$(ISMSNMPInteger "$ISMSNMP_ROOT.2.1.0")" || return 1
	ISMSNMPHealth "$VALUE"
}

function TestISMSNMP {
	local VALUE
	if ! ISMSNMPAvailable; then
		echo "iSM-SNMP: Unsupported"
	elif VALUE="$(SystemStatusISMSNMP)"; then
		printf 'iSM-SNMP: OK (Health: %s)\n' "$VALUE"
	else
		echo "iSM-SNMP: Failed"
	fi
	echo
}

function SystemStatus {
	local OUT VALUE
	OUT="$(OMSAValueOrEmpty chassis)" || OUT=""
	if [ -n "$OUT" ]; then
		if echo "$OUT" | awk -F':' '
			/SEVERITY/ {next}
			/:/ {
				status=$1
				gsub(/^[[:space:]]+|[[:space:]]+$/, "", status)
				if (tolower(status) != "ok") bad=1
			}
			END {exit bad ? 0 : 1}
		'; then
			PrintValue "OMSA" "Failure"
		else
			PrintValue "OMSA" "OK"
		fi
		return
	fi

	VALUE="$(SystemStatusISMSNMP)" && [ -n "$VALUE" ] && PrintValue "iSM-SNMP" "$VALUE" && return

	VALUE="$(RedfishSystemHealth)"
	[ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return

	if PerccliRun show | awk '$NF ~ /Opt/ {ok=1} END{exit ok?0:1}'; then
		PrintValue "perccli" "OK"
		return
	fi

	PrintValue "none" "Unknown"
}

# ストレージIDをSNMPの行番号と分離する。
# コントローラーのFQDDを既存のOMSA/perccli数値IDと混同しない。
function ISMSNMPRAIDController {
	[[ "$1" =~ ^RAID[.][A-Za-z0-9][A-Za-z0-9_.-]*$ ]]
}

function ISMSNMPPhysicalRows {
	local BASE="$ISMSNMP_ROOT.5.1.20.130.4.1"
	local NAMES FQDDS INDEX NAME FQDD CONTROLLER DISK BAY ID KEY ENCLOSURE RESULT=""
	local -A BY_INDEX=() SEEN=() FQDD_SEEN=()
	NAMES="$(ISMSNMPStringRows "$BASE.2")" || return 1
	FQDDS="$(ISMSNMPStringRows "$BASE.54")" || return 1
	while IFS=$'\t' read -r INDEX FQDD; do
		BY_INDEX["$INDEX"]="$FQDD"
	done <<< "$FQDDS"
	while IFS=$'\t' read -r INDEX NAME; do
		FQDD="${BY_INDEX[$INDEX]:-}"
		[ -n "$FQDD" ] || return 1
		unset 'BY_INDEX[$INDEX]'
		CONTROLLER="${FQDD##*:}"
		DISK="${FQDD%%:*}"
		ISMSNMPRAIDController "$CONTROLLER" || return 1
		[[ "$DISK" =~ ^Disk[.](Bay|Direct)[.]([0-9]+)$ ]] || return 1
		BAY="${BASH_REMATCH[2]}"
		if [ "$FQDD" != "$DISK:$CONTROLLER" ]; then
			ENCLOSURE="${FQDD#"$DISK:"}"
			ENCLOSURE="${ENCLOSURE%":$CONTROLLER"}"
			[[ "$ENCLOSURE" =~ ^Enclosure[.][A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
		fi
		[[ "$NAME" =~ [[:space:]]([0-9]+(:[0-9]+){1,2})$ ]] || return 1
		ID="${BASH_REMATCH[1]}"
		[ "${ID##*:}" = "$BAY" ] || return 1
		KEY="$CONTROLLER/$ID"
		[ -z "${SEEN[$KEY]:-}" ] || return 1
		SEEN["$KEY"]=1
		[ -z "${FQDD_SEEN[$FQDD]:-}" ] || return 1
		FQDD_SEEN["$FQDD"]=1
		RESULT+="$(printf '%s\t%s\tism-ctrl:%s' "$INDEX" "$ID" "$CONTROLLER")"$'\n'
	done <<< "$NAMES"
	# 片方の列にしか存在しない行があれば不完全なDiscoveryとみなす。
	[ "${#BY_INDEX[@]}" -eq 0 ] || return 1
	[ -n "$RESULT" ] || return 1
	printf '%s' "$RESULT"
}

function ISMSNMPVirtualRows {
	local BASE="$ISMSNMP_ROOT.5.1.20.140.1.1"
	local ROWS INDEX FQDD CONTROLLER DISK ID KEY RESULT=""
	local -A SEEN=()
	# 仮想ディスクの名称は任意に設定可能なため、FQDDから実IDを取り出す。
	ROWS="$(ISMSNMPStringRows "$BASE.35")" || return 1
	while IFS=$'\t' read -r INDEX FQDD; do
		CONTROLLER="${FQDD##*:}"
		DISK="${FQDD%%:*}"
		ISMSNMPRAIDController "$CONTROLLER" || return 1
		[[ "$DISK" =~ ^Disk[.]Virtual[.]([0-9]+)$ ]] || return 1
		ID="${BASH_REMATCH[1]}"
		# 余分なセグメントがある未知の形式は推測で対応付けない。
		[ "$FQDD" = "$DISK:$CONTROLLER" ] || return 1
		KEY="$CONTROLLER/$ID"
		[ -z "${SEEN[$KEY]:-}" ] || return 1
		SEEN["$KEY"]=1
		RESULT+="$(printf '%s\t%s\tism-ctrl:%s' "$INDEX" "$ID" "$CONTROLLER")"$'\n'
	done <<< "$ROWS"
	[ -n "$RESULT" ] || return 1
	printf '%s' "$RESULT"
}

function ISMSNMPStorageDiscovery {
	local KIND="$1" ROWS INDEX DISK CONTROLLER MACRO RESULT=""
	case "$KIND" in
		physical) ROWS="$(ISMSNMPPhysicalRows)" || return 1; MACRO='{#PDISK}' ;;
		virtual) ROWS="$(ISMSNMPVirtualRows)" || return 1; MACRO='{#VDISK}' ;;
		*) return 1 ;;
	esac
	while IFS=$'\t' read -r INDEX DISK CONTROLLER; do
		RESULT+="$(printf '\n{\n\"%s\": \"%s\",\n\"{#CONTROLLER}\": \"%s\"\n},' "$MACRO" "$DISK" "$CONTROLLER")"
	done <<< "$ROWS"
	[ -n "$RESULT" ] || return 1
	printf '{\n"data":[%s\n]}\n' "${RESULT%,}"
}

function ISMSNMPStorageIndex {
	local KIND="$1" TARGET_DISK="$2" TARGET_CONTROLLER="$3"
	local ROWS INDEX DISK CONTROLLER
	case "$KIND" in
		physical) ROWS="$(ISMSNMPPhysicalRows)" || return 1 ;;
		virtual) ROWS="$(ISMSNMPVirtualRows)" || return 1 ;;
		*) return 1 ;;
	esac
	while IFS=$'\t' read -r INDEX DISK CONTROLLER; do
		if [ "$DISK" = "$TARGET_DISK" ] && [ "$CONTROLLER" = "$TARGET_CONTROLLER" ]; then
			printf '%s\n' "$INDEX"
			return
		fi
	done <<< "$ROWS"
	return 1
}

function ISMSNMPPhysicalState {
	case "$1" in
		1) echo "Unknown" ;;
		2) echo "Ready" ;;
		3) echo "Online" ;;
		4) echo "Foreign" ;;
		5) echo "Offline" ;;
		6) echo "Blocked" ;;
		7) echo "Failed" ;;
		8) echo "Non-RAID" ;;
		9) echo "Removed" ;;
		10) echo "ReadOnly" ;;
		*) return 1 ;;
	esac
}

function PhysicalDiskStatusISMSNMP {
	local BASE="$ISMSNMP_ROOT.5.1.20.130.4.1"
	local INDEX VALUE STATE OPERATION
	INDEX="$(ISMSNMPStorageIndex physical "$1" "$2")" || return 1
	case "$3" in
		status)
			VALUE="$(ISMSNMPInteger "$BASE.4.$INDEX")" || return 1
			STATE="$(ISMSNMPPhysicalState "$VALUE")" || return 1
			# 明示的な異常状態は進行中の操作で上書きしない。
			if [ "$STATE" = "Online" ] || [ "$STATE" = "Ready" ]; then
				# R260等の対応機種は操作状態からリビルド・消去・コピーを識別する。
				OPERATION="$(ISMSNMPInteger "$BASE.50.$INDEX")" || OPERATION=""
				case "$OPERATION" in
					2) STATE="Rebuild" ;;
					3) STATE="Erasing" ;;
					4) STATE="Copyback" ;;
					1|"") ;;
					*) STATE="Unknown" ;;
				esac
			fi
			printf '%s\n' "$STATE"
			;;
		pfailure)
			VALUE="$(ISMSNMPInteger "$BASE.31.$INDEX")" || return 1
			case "$VALUE" in
				0) echo "No" ;;
				1) echo "Yes" ;;
				*) return 1 ;;
			esac
			;;
		*) return 1 ;;
	esac
}

function ISMSNMPVirtualState {
	case "$1" in
		1) echo "Unknown" ;;
		2) echo "OK" ;;
		3) echo "Critical" ;;
		4) echo "Warning" ;;
		*) return 1 ;;
	esac
}

function ISMSNMPVirtualLayout {
	case "$1" in
		2) echo "RAID-0" ;;
		3) echo "RAID-1" ;;
		4) echo "RAID-5" ;;
		5) echo "RAID-6" ;;
		6) echo "RAID-10" ;;
		7) echo "RAID-50" ;;
		8) echo "RAID-60" ;;
		9) echo "Concatenated RAID-1" ;;
		10) echo "Concatenated RAID-5" ;;
		*) return 1 ;;
	esac
}

function VirtualDiskStatusISMSNMP {
	local BASE="$ISMSNMP_ROOT.5.1.20.140.1.1"
	local INDEX VALUE STATE HEALTH
	INDEX="$(ISMSNMPStorageIndex virtual "$1" "$2")" || return 1
	case "$3" in
		status)
			VALUE="$(ISMSNMPInteger "$BASE.4.$INDEX")" || VALUE=""
			STATE="$(ISMSNMPVirtualState "$VALUE")" || STATE="Unknown"
			VALUE="$(ISMSNMPInteger "$BASE.20.$INDEX")" || VALUE=""
			HEALTH="$(ISMSNMPHealth "$VALUE")" || HEALTH="Unknown"
			# 状態・コンポーネントヘルスのどちらかが異常なら正常値で隠さない。
			case "$STATE:$HEALTH" in
				Critical:*|*:Critical) echo "Critical" ;;
				Warning:*|*:Warning) echo "Warning" ;;
				OK:OK) echo "OK" ;;
				*) echo "Unknown" ;;
			esac
			;;
		raid)
			VALUE="$(ISMSNMPInteger "$BASE.13.$INDEX")" || return 1
			ISMSNMPVirtualLayout "$VALUE"
			;;
		size)
			VALUE="$(ISMSNMPInteger "$BASE.6.$INDEX")" || return 1
			[[ "$VALUE" =~ ^[1-9][0-9]*$ ]] || return 1
			SizeToBytes "$VALUE" MB
			;;
		*) return 1 ;;
	esac
}

# PERCのコントローラー情報は手動確認用。既存Zabbixキーは変更しない。
function ISMSNMPControllerName {
	local OID="$1" OUT VALUE
	OUT="$(ISMSNMPRun snmpget "$OID")" || return 1
	[[ "$OUT" == "$OID = STRING: \""*\" ]] || return 1
	VALUE="${OUT#"$OID = STRING: \""}"
	VALUE="${VALUE%\"}"
	local NAME_PATTERN='^[[:alnum:]][[:alnum:]_.:()/ -]*$'
	[[ "$VALUE" =~ $NAME_PATTERN ]] || return 1
	printf '%s\n' "$VALUE"
}

function TestISMSNMPStorage {
	local BASE="$ISMSNMP_ROOT.5.1.20.130.1.1"
	local ROWS INDEX FQDD NAME VALUE COMPONENT ROLLUP FOUND=0
	echo "iSM-SNMP: Storage"
	if ! ROWS="$(ISMSNMPStringRows "$BASE.78")"; then
		echo "Controller: Unavailable"
		echo
		return
	fi
	while IFS=$'\t' read -r INDEX FQDD; do
		ISMSNMPRAIDController "$FQDD" || continue
		FOUND=1
		NAME="$(ISMSNMPControllerName "$BASE.2.$INDEX")" || NAME="Unknown"
		VALUE="$(ISMSNMPInteger "$BASE.37.$INDEX")" || VALUE=""
		ROLLUP="$(ISMSNMPHealth "$VALUE")" || ROLLUP="Unknown"
		VALUE="$(ISMSNMPInteger "$BASE.38.$INDEX")" || VALUE=""
		COMPONENT="$(ISMSNMPHealth "$VALUE")" || COMPONENT="Unknown"
		printf 'Controller: %s (%s)\n' "$NAME" "$FQDD"
		printf '  Rollup: %s\n  Component: %s\n' "$ROLLUP" "$COMPONENT"
	done <<< "$ROWS"
	[ "$FOUND" = 1 ] || echo "Controller: Unsupported"
	echo
}

function PhysicalDisksDiscoveryOMSA {
	local CONTROLLERS CONTROLLER DISKS DISK RESULT="" JSON
	CONTROLLERS="$(OMSARun storage controller | ExtractOmreportFields "ID")" || return 1
	[ -n "$CONTROLLERS" ] || return 1
	for CONTROLLER in $CONTROLLERS; do
		DISKS="$(OMSARun storage pdisk controller="$CONTROLLER" | ExtractOmreportFields "ID")"
		for DISK in $DISKS; do
			RESULT+="$(printf '\n{\n\"{#PDISK}\": \"%s\",\n\"{#CONTROLLER}\": \"%s\"\n},' "$(echo "$DISK" | JsonEscape)" "$(echo "$CONTROLLER" | JsonEscape)")"
		done
	done
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function PhysicalDisksDiscoveryPerccli {
	local CONTROLLER OUT RESULT="" JSON LINE DISK
	for CONTROLLER in $(PerccliControllers); do
		OUT="$(PerccliRun /c"$CONTROLLER"/eall/sall show)" || continue
		while IFS= read -r LINE; do
			DISK="$(echo "$LINE" | awk '$1 ~ /^[0-9]+:[0-9]+$/ {print $1}')"
			[ -n "$DISK" ] || continue
			RESULT+="$(printf '\n{\n\"{#PDISK}\": \"%s\",\n\"{#CONTROLLER}\": \"%s\"\n},' "$(echo "$DISK" | JsonEscape)" "$(echo "$CONTROLLER" | JsonEscape)")"
		done <<< "$OUT"
	done
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function PhysicalDisksDiscovery {
	local OUT
	OUT="$(PhysicalDisksDiscoveryOMSA)" && { [ "$SOURCE_ONLY" = "1" ] && echo "OMSA" || echo "$OUT"; SetSource "OMSA"; return; }
	OUT="$(ISMSNMPStorageDiscovery physical)" && { [ "$SOURCE_ONLY" = "1" ] && echo "iSM-SNMP" || echo "$OUT"; SetSource "iSM-SNMP"; return; }
	OUT="$(PhysicalDisksDiscoveryPerccli)" && { [ "$SOURCE_ONLY" = "1" ] && echo "perccli" || echo "$OUT"; SetSource "perccli"; return; }
	[ "$SOURCE_ONLY" = "1" ] && echo "none" || EmptyLLD
}

function PhysicalDiskStatusOMSA {
	local PDISK="$1"
	local CONTROLLER="$2"
	local ITEM="$3"
	local OUT VALUE
	OUT="$(OMSARun storage pdisk controller="$CONTROLLER" pdisk="$PDISK")" || return 1
	[ -n "$OUT" ] || return 1
	case "$ITEM" in
		status)
			VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "State")"
			;;
		pfailure)
			VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Failure Predicted")"
			;;
	esac
	[ -n "$VALUE" ] || return 1
	echo "$VALUE"
}

function PhysicalDiskStatusPerccli {
	local PDISK="$1"
	local CONTROLLER="$2"
	local ITEM="$3"
	local EID SLOT OUT LINE VALUE SMART PRED
	EID="${PDISK%%:*}"
	SLOT="${PDISK##*:}"
	case "$ITEM" in
		status)
			OUT="$(PerccliRun /c"$CONTROLLER"/eall/sall show)" || return 1
			LINE="$(echo "$OUT" | awk -v D="$PDISK" '$1==D {print; exit}')"
			VALUE="$(echo "$LINE" | awk '{print $3}')"
			[ -n "$VALUE" ] || return 1
			NormalizePdState "$VALUE"
			;;
		pfailure)
			OUT="$(PerccliRun /c"$CONTROLLER"/e"$EID"/s"$SLOT" show all)" || return 1
			PRED="$(echo "$OUT" | awk -F'=' '/Predictive Failure Count/ {gsub(/^ *| *$/, "", $2); print $2; exit}')"
			SMART="$(echo "$OUT" | awk -F'=' '/S.M.A.R.T alert flagged by drive/ {gsub(/^ *| *$/, "", $2); print $2; exit}')"
			if [ "$SMART" = "Yes" ]; then
				echo "Yes"
			elif echo "$PRED" | grep -Eq '^[0-9]+$' && [ "$PRED" -gt 0 ]; then
				echo "Yes"
			else
				echo "No"
			fi
			;;
		*)
			return 1
			;;
	esac
}

function PhysicalDiskStatus {
	local VALUE
	if [[ "$2" == ism-ctrl:* ]]; then
		VALUE="$(PhysicalDiskStatusISMSNMP "$1" "$2" "$3")" && [ -n "$VALUE" ] && PrintValue "iSM-SNMP" "$VALUE" && return
		# iSMのFQDDを別の取得元の数値コントローラーIDに変換しない。
		PrintValue "none" "Unknown"
		return
	fi
	VALUE="$(PhysicalDiskStatusOMSA "$1" "$2" "$3")" && [ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return
	VALUE="$(PhysicalDiskStatusPerccli "$1" "$2" "$3")" && [ -n "$VALUE" ] && PrintValue "perccli" "$VALUE" && return
	PrintValue "none" "Unknown"
}

function VirtualDiskDiscoveryOMSA {
	local CONTROLLERS CONTROLLER VDISKS VDISK RESULT="" JSON
	CONTROLLERS="$(OMSARun storage controller | ExtractOmreportFields "ID")" || return 1
	[ -n "$CONTROLLERS" ] || return 1
	for CONTROLLER in $CONTROLLERS; do
		VDISKS="$(OMSARun storage vdisk controller="$CONTROLLER" | ExtractOmreportFields "ID")"
		for VDISK in $VDISKS; do
			RESULT+="$(printf '\n{\n\"{#VDISK}\": \"%s\",\n\"{#CONTROLLER}\": \"%s\"\n},' "$(echo "$VDISK" | JsonEscape)" "$(echo "$CONTROLLER" | JsonEscape)")"
		done
	done
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function VirtualDiskDiscoveryPerccli {
	local CONTROLLER OUT RESULT="" JSON VDISK
	for CONTROLLER in $(PerccliControllers); do
		OUT="$(PerccliRun /c"$CONTROLLER"/vall show)" || continue
		while IFS= read -r VDISK; do
			[ -n "$VDISK" ] || continue
			RESULT+="$(printf '\n{\n\"{#VDISK}\": \"%s\",\n\"{#CONTROLLER}\": \"%s\"\n},' "$(echo "$VDISK" | JsonEscape)" "$(echo "$CONTROLLER" | JsonEscape)")"
		done <<< "$(echo "$OUT" | awk '$1 ~ /^[0-9]+\/[0-9]+$/ {print $1}')"
	done
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function VirtualDiskDiscovery {
	local OUT
	OUT="$(VirtualDiskDiscoveryOMSA)" && { [ "$SOURCE_ONLY" = "1" ] && echo "OMSA" || echo "$OUT"; SetSource "OMSA"; return; }
	OUT="$(ISMSNMPStorageDiscovery virtual)" && { [ "$SOURCE_ONLY" = "1" ] && echo "iSM-SNMP" || echo "$OUT"; SetSource "iSM-SNMP"; return; }
	OUT="$(VirtualDiskDiscoveryPerccli)" && { [ "$SOURCE_ONLY" = "1" ] && echo "perccli" || echo "$OUT"; SetSource "perccli"; return; }
	[ "$SOURCE_ONLY" = "1" ] && echo "none" || EmptyLLD
}

function VirtualDiskStatusOMSA {
	local VDISK="$1"
	local CONTROLLER="$2"
	local ITEM="$3"
	local OUT VALUE SIZE_VALUE NUMBER UNIT
	OUT="$(OMSARun storage vdisk controller="$CONTROLLER" vdisk="$VDISK")" || return 1
	[ -n "$OUT" ] || return 1
	case "$ITEM" in
		status)
			VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Status")"
			VALUE="$(NormalizeHealth "$VALUE")"
			;;
		raid)
			VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Layout")"
			;;
		size)
			SIZE_VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Size")"
			[ -n "$SIZE_VALUE" ] || return 1
			VALUE="$(printf '%s\n' "$SIZE_VALUE" | awk -F'[()]' 'tolower($2) ~ /bytes/ {v=$2; gsub(/[^0-9]/, "", v); print v; exit}')"
			if [ -z "$VALUE" ]; then
				NUMBER="$(printf '%s\n' "$SIZE_VALUE" | grep -Eo '[0-9][0-9,]*(\.[0-9]+)?' | head -1 | tr -d ',')"
				UNIT="$(printf '%s\n' "$SIZE_VALUE" | grep -Eio '(K|M|G|T|P)(i)?B' | head -1)"
				[ -n "$NUMBER" ] && [ -n "$UNIT" ] || return 1
				VALUE="$(SizeToBytes "$NUMBER" "$UNIT")"
			fi
			;;
		*)
			return 1
			;;
	esac
	[ -n "$VALUE" ] || return 1
	echo "$VALUE"
}

function VirtualDiskStatusPerccli {
	local VDISK="$1"
	local CONTROLLER="$2"
	local ITEM="$3"
	local OUT LINE VALUE UNIT
	OUT="$(PerccliRun /c"$CONTROLLER"/vall show)" || return 1
	LINE="$(echo "$OUT" | awk -v D="$VDISK" '$1==D {print; exit}')"
	[ -n "$LINE" ] || return 1
	case "$ITEM" in
		status)
			NormalizeHealth "$(echo "$LINE" | awk '{print $3}')"
			;;
		raid)
			echo "$LINE" | awk '{print $2}'
			;;
		size)
			VALUE="$(echo "$LINE" | awk '{print $9}')"
			UNIT="$(echo "$LINE" | awk '{print $10}')"
			[ -n "$VALUE" ] && [ -n "$UNIT" ] || return 1
			SizeToBytes "$VALUE" "$UNIT"
			;;
		*)
			return 1
			;;
	esac
}

function VirtualDiskStatus {
	local VALUE
	if [[ "$2" == ism-ctrl:* ]]; then
		VALUE="$(VirtualDiskStatusISMSNMP "$1" "$2" "$3")" && [ -n "$VALUE" ] && PrintValue "iSM-SNMP" "$VALUE" && return
		if [ "$3" = "size" ]; then
			PrintNoData "none"
			return 1
		fi
		PrintValue "none" "Unknown"
		return
	fi
	VALUE="$(VirtualDiskStatusOMSA "$1" "$2" "$3")" && [ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return
	VALUE="$(VirtualDiskStatusPerccli "$1" "$2" "$3")" && [ -n "$VALUE" ] && PrintValue "perccli" "$VALUE" && return
	if [ "$3" = "size" ]; then
		PrintNoData "none"
		return 1
	fi
	PrintValue "none" "Unknown"
}

function FanDiscoveryOMSA {
	local OUT FANS FAN RESULT JSON
	OUT="$(OMSARun chassis fans)" || return 1
	FANS="$(printf '%s\n' "$OUT" | ExtractOmreportFields "Index")"
	[ -n "$FANS" ] || return 1
	for FAN in $FANS; do
		RESULT+="$(printf '\n{\n\"{#FAN}\": \"%s\"\n},' "$(echo "$FAN" | JsonEscape)")"
	done
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function FanDiscoveryIPMI {
	local OUT RESULT JSON NAME
	OUT="$(IPMISensorOutput)" || return 1
	while IFS= read -r NAME; do
		[ -n "$NAME" ] || continue
		RESULT+="$(printf '\n{\n\"{#FAN}\": \"%s\"\n},' "$(echo "$NAME" | JsonEscape)")"
	done <<< "$(echo "$OUT" | awk -F'|' 'tolower($1) ~ /fan/ && tolower($3) ~ /rpm/ {gsub(/^ *| *$/, "", $1); print $1}')"
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

# R260のSNMP名と既存IPMIの短い名称の差を吸収する。
function ISMSNMPFanRows {
	local ROWS INDEX NAME RESULT="" SEEN=$'\n'
	ROWS="$(ISMSNMPStringRows "$ISMSNMP_ROOT.4.700.12.1.8")" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		if [[ "$NAME" =~ ^System\ Board\ (Fan[0-9]+[A-Za-z]?)$ ]]; then
			NAME="${BASH_REMATCH[1]}"
		fi
		[[ "$SEEN" != *$'\n'"$NAME"$'\n'* ]] || return 1
		SEEN+="$NAME"$'\n'
		RESULT+="$(printf '%s\t%s' "$INDEX" "$NAME")"$'\n'
	done <<< "$ROWS"
	[ -n "$RESULT" ] || return 1
	printf '%s' "$RESULT"
}

function FanDiscoveryISMSNMP {
	local ROWS INDEX NAME RESULT=""
	ROWS="$(ISMSNMPFanRows)" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		RESULT+="$(printf '\n{\n\"{#FAN}\": \"%s\"\n},' "$(echo "$NAME" | JsonEscape)")"
	done <<< "$ROWS"
	[ -n "$RESULT" ] || return 1
	printf '{\n"data":[%s\n]}\n' "${RESULT%,}"
}

function FanStatusISMSNMP {
	local FAN="$1" ITEM="$2" ROWS INDEX NAME VALUE
	case "$ITEM" in rpm|status) ;; *) return 1 ;; esac
	ROWS="$(ISMSNMPFanRows)" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		[ "$NAME" = "$FAN" ] || continue
		case "$ITEM" in
			rpm)
				VALUE="$(ISMSNMPInteger "$ISMSNMP_ROOT.4.700.12.1.6.$INDEX")" || return 1
				[[ "$VALUE" =~ ^[0-9]+$ ]] || return 1
				printf '%s\n' "$VALUE"
				;;
			status)
				VALUE="$(ISMSNMPInteger "$ISMSNMP_ROOT.4.700.12.1.5.$INDEX")" || return 1
				ISMSNMPProbeHealth "$VALUE"
				;;
		esac
		return $?
	done <<< "$ROWS"
	return 1
}

function FanDiscovery {
	local OUT
	OUT="$(FanDiscoveryOMSA)" && { [ "$SOURCE_ONLY" = "1" ] && echo "OMSA" || echo "$OUT"; SetSource "OMSA"; return; }
	OUT="$(FanDiscoveryISMSNMP)" && { [ "$SOURCE_ONLY" = "1" ] && echo "iSM-SNMP" || echo "$OUT"; SetSource "iSM-SNMP"; return; }
	OUT="$(FanDiscoveryIPMI)" && { [ "$SOURCE_ONLY" = "1" ] && echo "ipmitool" || echo "$OUT"; SetSource "ipmitool"; return; }
	[ "$SOURCE_ONLY" = "1" ] && echo "none" || EmptyLLD
}

function FanStatusOMSA {
	local FAN="$1"
	local ITEM="$2"
	local OUT VALUE
	OUT="$(OMSARun chassis fans index="$FAN")" || return 1
	[ -n "$OUT" ] || return 1
	case "$ITEM" in
		rpm)
			# OMSA 11.0系の「2380 RPM」と11.1系等の「2380RPM」の両方から数値だけを返します。
			VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportNumber "Reading")"
			;;
		status)
			VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Status")"
			VALUE="$(NormalizeHealth "$VALUE")"
			;;
		*)
			return 1
			;;
	esac
	[ -n "$VALUE" ] || return 1
	echo "$VALUE"
}

function FanStatusIPMI {
	local FAN="$1"
	local ITEM="$2"
	local LINE VALUE
	LINE="$(IPMISensorOutput | awk -F'|' -v F="$FAN" '{name=$1; gsub(/^ *| *$/, "", name); if(name==F){print; exit}}')" || return 1
	[ -n "$LINE" ] || return 1
	case "$ITEM" in
		rpm)
			VALUE="$(echo "$LINE" | awk -F'|' '{gsub(/^ *| *$/, "", $2); print $2}' | grep -Eo '^[0-9.]+')"
			;;
		status)
			VALUE="$(echo "$LINE" | awk -F'|' '{gsub(/^ *| *$/, "", $4); print $4}')"
			VALUE="$(NormalizeHealth "$VALUE")"
			;;
	esac
	[ -n "$VALUE" ] || return 1
	echo "$VALUE"
}

function FanStatus {
	local VALUE
	VALUE="$(FanStatusOMSA "$1" "$2")" && [ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return
	VALUE="$(FanStatusISMSNMP "$1" "$2")" && [ -n "$VALUE" ] && PrintValue "iSM-SNMP" "$VALUE" && return
	VALUE="$(FanStatusIPMI "$1" "$2")" && [ -n "$VALUE" ] && PrintValue "ipmitool" "$VALUE" && return
	case "$2" in
		rpm)
			PrintValue "none" "0"
			;;
		*)
			PrintValue "none" "Unknown"
			;;
	esac
}

function TempDiscoveryOMSA {
	local OUT LINE INDEX="" PROBE="" RESULT="" JSON
	OUT="$(OMSARun chassis temps)" || return 1
	while IFS= read -r LINE; do
		case "$LINE" in
			Index*)
				INDEX="$(printf '%s\n' "$LINE" | ExtractOmreportField "Index")"
				;;
			"Probe Name"*)
				PROBE="$(printf '%s\n' "$LINE" | ExtractOmreportField "Probe Name")"
				if [ -n "$INDEX" ] && [ -n "$PROBE" ]; then
					RESULT+="$(printf '\n{\n\"{#TEMP}\": \"%s\",\n\"{#TEMPINDEX}\": \"%s\"\n},' "$(echo "$PROBE" | JsonEscape)" "$(echo "$INDEX" | JsonEscape)")"
					INDEX=""
					PROBE=""
				fi
				;;
		esac
	done <<< "$OUT"
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function TempDiscoveryIPMI {
	local OUT RESULT="" JSON NAME INDEX DISP
	OUT="$(IPMISensorOutput)" || return 1
	while IFS=$'\t' read -r NAME INDEX DISP; do
		[ -n "$NAME" ] || continue
		[ -n "$DISP" ] || DISP="$NAME"
		RESULT+="$(printf '\n{\n\"{#TEMP}\": \"%s\",\n\"{#TEMPINDEX}\": \"%s\"\n},' "$(echo "$DISP" | JsonEscape)" "$(echo "$INDEX" | JsonEscape)")"
	done <<< "$(echo "$OUT" | awk -F'|' '
		function trim(s) {
			gsub(/^ *| *$/, "", s)
			return s
		}
		function ipmi_temp_display_name(raw) {
			if (raw == "Inlet Temp") return "System Board Inlet Temp"
			if (raw == "Exhaust Temp") return "System Board Exhaust Temp"
			if (raw == "Temp") {
				cpu_temp_count++
				return "CPU" cpu_temp_count " Temp"
			}
			return raw
		}
		BEGIN {n=0}
		tolower($3) ~ /degrees c/ {
			name=trim($1)
			disp=ipmi_temp_display_name(name)
			printf "%s\tipmi:%d\t%s\n", name, n, disp
			n++
		}
	')"
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function TempDiscoveryRedfish {
	local OUT RESULT="" JSON LINE NAME INDEX DISP N
	OUT="$(RedfishThermalOutput)" || return 1
	N=0
	while IFS= read -r LINE; do
		printf '%s\n' "$LINE" | grep -q '"ReadingCelsius"' || continue
		NAME="$(JsonStringValueFromLine "$LINE" "Name" | Trim)"
		[ -n "$NAME" ] || NAME="Redfish Temp $N"
		INDEX="redfish-temp:$N"
		DISP="$NAME"
		RESULT+="$(printf '\n{\n\"{#TEMP}\": \"%s\",\n\"{#TEMPINDEX}\": \"%s\"\n},' "$(echo "$DISP" | JsonEscape)" "$(echo "$INDEX" | JsonEscape)")"
		N=$((N + 1))
	done <<< "$(printf '%s\n' "$OUT" | JsonObjectLines)"
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

# SNMPの行番号ではなく、一意なプローブ名で温度を識別する。
function ISMSNMPTempRows {
	local ROWS INDEX NAME RESULT="" SEEN=$'\n'
	ROWS="$(ISMSNMPStringRows "$ISMSNMP_ROOT.4.700.20.1.8")" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		[[ "$SEEN" != *$'\n'"$NAME"$'\n'* ]] || return 1
		SEEN+="$NAME"$'\n'
		RESULT+="$(printf '%s\t%s' "$INDEX" "$NAME")"$'\n'
	done <<< "$ROWS"
	[ -n "$RESULT" ] || return 1
	printf '%s' "$RESULT"
}

function TempStatusISMSNMP {
	local TARGET="$1" ROWS INDEX NAME VALUE
	ROWS="$(ISMSNMPTempRows)" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		[ "$NAME" = "$TARGET" ] || continue
		VALUE="$(ISMSNMPInteger "$ISMSNMP_ROOT.4.700.20.1.6.$INDEX")" || return 1
		# アナログ温度の単位は0.1℃。異常な予約値・範囲外は採用しない。
		# 0℃・負の温度、警告域の高温も有効値として扱う。
		LC_ALL=C awk -v V="$VALUE" 'BEGIN {
			if (V <= -2730 || V > 10000) exit 1
			printf "%.1f\n", V / 10
		}'
		return $?
	done <<< "$ROWS"
	return 1
}

# 従来のRedfish温度IDの採番をそのまま使う。新しいIndexを推測して当てない。
function RedfishLegacyTempRows {
	local OUT LINE NAME N=0 RESULT=""
	OUT="$(RedfishThermalOutput)" || return 1
	while IFS= read -r LINE; do
		printf '%s\n' "$LINE" | grep -q '"ReadingCelsius"' || continue
		NAME="$(JsonStringValueFromLine "$LINE" "Name" | Trim)"
		[ -n "$NAME" ] || NAME="Redfish Temp $N"
		[[ "$NAME" != *$'\t'* && "$NAME" != *$'\n'* ]] || return 1
		RESULT+="$(printf 'redfish-temp:%s\t%s' "$N" "$NAME")"$'\n'
		N=$((N + 1))
	done <<< "$(printf '%s\n' "$OUT" | JsonObjectLines)"
	[ -n "$RESULT" ] || return 1
	printf '%s' "$RESULT"
}

function RedfishLegacyTempName {
	local TARGET="$1" ROWS INDEX NAME MATCH="" COUNT=0
	ROWS="$(RedfishLegacyTempRows)" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		[ "$INDEX" = "$TARGET" ] && MATCH="$NAME"
	done <<< "$ROWS"
	[ -n "$MATCH" ] || return 1
	# 複数のRedfishセンサーが同名ならSNMPの1件へ割り当てない。
	while IFS=$'\t' read -r INDEX NAME; do
		[ "$NAME" = "$MATCH" ] && COUNT=$((COUNT + 1))
	done <<< "$ROWS"
	[ "$COUNT" -eq 1 ] || return 1
	printf '%s\n' "$MATCH"
}

# 実機で確認した専用Sensorリソース。JSONのネスト、null、型、単位を厳密に判定。
# python3はこの補完項目に限って任意依存とし、既存環境には必須としない。
function TempStatusRedfishDIMM {
	local OUT
	IsCommand python3 || return 1
	OUT="$(RedfishGet /redfish/v1/Chassis/System.Embedded.1/Sensors/Temperature.DIMM_MAX)" || return 1
	[ -n "$OUT" ] || return 1
	printf '%s\n' "$OUT" | python3 -c '
import json
import math
import sys

try:
	data = json.load(sys.stdin)
	if not isinstance(data, dict):
		sys.exit(1)
	status = data.get("Status")
	v = data.get("Reading")
	if (
		data.get("ReadingType") != "Temperature"
		or data.get("ReadingUnits") != "Cel"
		or data.get("PhysicalContext") != "MemorySubsystem"
		or not isinstance(status, dict)
		or status.get("State") != "Enabled"
		or isinstance(v, bool)
		or not isinstance(v, (int, float))
		or not math.isfinite(v)
		or not -273 < v <= 1000
	):
		sys.exit(1)
	print(format(v, ".12g"))
except (ValueError, TypeError, OverflowError):
	sys.exit(1)
' 2>/dev/null
}

# iSM-SNMPを有効化したホストのみ従来のRedfish LLDを補完する。
# 既存redfish-temp:Nを維持し、同名のSNMPセンサーを重複発見しない。
function TempDiscoveryCombined {
	local SNMP_ROWS RF_ROWS INDEX NAME RESULT="" SEEN=$'\n' SRC=""
	local DIMM_NAME="Max DIMM Temperature" DIMM_VALUE
	ISMSNMPAvailable || return 1
	SNMP_ROWS="$(ISMSNMPTempRows)" || SNMP_ROWS=""
	RF_ROWS="$(RedfishLegacyTempRows)" || RF_ROWS=""
	if [ -n "$RF_ROWS" ]; then
		while IFS=$'\t' read -r INDEX NAME; do
			RESULT+="$(printf '\n{\n\"{#TEMP}\": \"%s\",\n\"{#TEMPINDEX}\": \"%s\"\n},' "$(echo "$NAME" | JsonEscape)" "$INDEX")"
			SEEN+="$NAME"$'\n'
		done <<< "$RF_ROWS"
		SRC="Redfish"
	fi
	if [ -n "$SNMP_ROWS" ]; then
		while IFS=$'\t' read -r INDEX NAME; do
			[[ "$SEEN" != *$'\n'"$NAME"$'\n'* ]] || continue
			RESULT+="$(printf '\n{\n\"{#TEMP}\": \"%s\",\n\"{#TEMPINDEX}\": \"ism-temp:%s\"\n},' "$(echo "$NAME" | JsonEscape)" "$(echo "$NAME" | JsonEscape)")"
			SEEN+="$NAME"$'\n'
		done <<< "$SNMP_ROWS"
		[ -n "$SRC" ] && SRC="iSM-SNMP+Redfish" || SRC="iSM-SNMP"
	fi
	# ベースの温度情報がない場合は従来の取得元にフォールバックする。
	[ -n "$RESULT" ] || return 1
	if [[ "$SEEN" != *$'\n'"$DIMM_NAME"$'\n'* ]]; then
		DIMM_VALUE="$(TempStatusRedfishDIMM)" || DIMM_VALUE=""
		if [ -n "$DIMM_VALUE" ]; then
			RESULT+="$(printf '\n{\n\"{#TEMP}\": \"%s\",\n\"{#TEMPINDEX}\": \"redfish-sensor:Temperature.DIMM_MAX\"\n},' "$DIMM_NAME")"
			[ "$SRC" != "iSM-SNMP" ] || SRC="iSM-SNMP+Redfish"
		fi
	fi
	if [ "$SOURCE_ONLY" = "1" ]; then
		PrintValue "$SRC" ""
	else
		SetSource "$SRC"
		printf '{\n"data":[%s\n]}\n' "${RESULT%,}"
	fi
}

function TempDiscovery {
	local OUT
	OUT="$(TempDiscoveryOMSA)" && { [ "$SOURCE_ONLY" = "1" ] && echo "OMSA" || echo "$OUT"; SetSource "OMSA"; return; }
	TempDiscoveryCombined && return
	OUT="$(TempDiscoveryRedfish)" && { [ "$SOURCE_ONLY" = "1" ] && echo "Redfish" || echo "$OUT"; SetSource "Redfish"; return; }
	OUT="$(TempDiscoveryIPMI)" && { [ "$SOURCE_ONLY" = "1" ] && echo "ipmitool" || echo "$OUT"; SetSource "ipmitool"; return; }
	[ "$SOURCE_ONLY" = "1" ] && echo "none" || EmptyLLD
}

function TempStatusOMSA {
	local INDEX="$1"
	local OUT VALUE
	OUT="$(OMSARun chassis temps index="$INDEX")" || return 1
	VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportNumber "Reading")"
	[ -n "$VALUE" ] || return 1
	echo "$VALUE"
}

function TempStatusIPMI {
	local TEMP="$1"
	local VALUE LINE TARGET_INDEX
	if echo "$TEMP" | grep -Eq '^ipmi:[0-9]+$'; then
		TARGET_INDEX="${TEMP#ipmi:}"
		LINE="$(IPMISensorOutput | awk -F'|' -v IDX="$TARGET_INDEX" '
			BEGIN {n=0}
			tolower($3) ~ /degrees c/ {
				val=$2
				gsub(/^ *| *$/, "", val)
				if (n==IDX) {print val; exit}
				n++
			}
		')" || return 1
		VALUE="$(echo "$LINE" | grep -Eo '^-?[0-9.]+')"
	elif echo "$TEMP" | grep -Eq '^[0-9]+$'; then
		TARGET_INDEX="$TEMP"
		LINE="$(IPMISensorOutput | awk -F'|' -v IDX="$TARGET_INDEX" '
			BEGIN {n=0}
			tolower($3) ~ /degrees c/ {
				val=$2
				gsub(/^ *| *$/, "", val)
				if (n==IDX || n+1==IDX) {print val; exit}
				n++
			}
		')" || return 1
		VALUE="$(echo "$LINE" | grep -Eo '^-?[0-9.]+')"
	else
		VALUE="$(IPMISensorOutput | awk -F'|' -v T="$TEMP" '
			function trim(s) {
				gsub(/^ *| *$/, "", s)
				return s
			}
			function ipmi_temp_display_name(raw) {
				if (raw == "Inlet Temp") return "System Board Inlet Temp"
				if (raw == "Exhaust Temp") return "System Board Exhaust Temp"
				if (raw == "Temp") {
					cpu_temp_count++
					return "CPU" cpu_temp_count " Temp"
				}
				return raw
			}
			tolower($3) ~ /degrees c/ {
				raw=trim($1)
				disp=ipmi_temp_display_name(raw)
				legacy=raw
				if (raw == "Temp" && cpu_temp_count > 1) legacy="Temp " cpu_temp_count
				if (raw==T || disp==T || legacy==T) {
					val=trim($2)
					print val
					exit
				}
			}
		' | grep -Eo '^-?[0-9.]+')"
	fi
	[ -n "$VALUE" ] || return 1
	echo "$VALUE"
}

function TempStatusRedfish {
	local TEMP="$1"
	local OUT LINE VALUE TARGET_INDEX
	OUT="$(RedfishThermalOutput)" || return 1
	if echo "$TEMP" | grep -Eq '^redfish-temp:[0-9]+$'; then
		TARGET_INDEX="${TEMP#redfish-temp:}"
		LINE="$(printf '%s\n' "$OUT" | JsonObjectLines | awk -v IDX="$TARGET_INDEX" '
			/"ReadingCelsius"/ {
				if (n==IDX) {print; exit}
				n++
			}
		')"
	else
		LINE="$(printf '%s\n' "$OUT" | JsonObjectLines | awk -v T="$TEMP" '
			/"ReadingCelsius"/ {
				line=$0
				name=line
				gsub(/^.*"Name"[[:space:]]*:[[:space:]]*"/, "", name)
				gsub(/".*$/, "", name)
				if (name==T) {print line; exit}
			}
		')"
	fi
	[ -n "$LINE" ] || return 1
	VALUE="$(printf '%s\n' "$LINE" | sed -nE 's/.*"ReadingCelsius"[[:space:]]*:[[:space:]]*(-?[0-9]+([.][0-9]+)?)[[:space:]]*[,}].*/\1/p')"
	[ -n "$VALUE" ] || return 1
	printf '%s\n' "$VALUE"
}

function TempStatus {
	local TARGET="$1" VALUE NAME=""
	case "$TARGET" in
		redfish-sensor:Temperature.DIMM_MAX)
			VALUE="$(TempStatusRedfishDIMM)" && [ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return
			PrintValue "none" "$TEMP_UNSUPPORTED_VALUE"
			return
			;;
		ism-temp:*)
			NAME="${TARGET#ism-temp:}"
			VALUE="$(TempStatusISMSNMP "$NAME")" && [ -n "$VALUE" ] && PrintValue "iSM-SNMP" "$VALUE" && return
			# SNMP専用IDを別のセンサーへ推測で対応付けない。
			PrintValue "none" "$TEMP_UNSUPPORTED_VALUE"
			return
			;;
		*)
			VALUE="$(TempStatusOMSA "$TARGET")" && [ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return
			if ISMSNMPAvailable; then
				if [[ "$TARGET" =~ ^redfish-temp:[0-9]+$ ]]; then
					NAME="$(RedfishLegacyTempName "$TARGET")" || NAME=""
				elif [[ "$TARGET" != ipmi:* && ! "$TARGET" =~ ^[0-9]+$ ]]; then
					NAME="$TARGET"
				fi
				if [ -n "$NAME" ]; then
					VALUE="$(TempStatusISMSNMP "$NAME")" && [ -n "$VALUE" ] && PrintValue "iSM-SNMP" "$VALUE" && return
				fi
			fi
			;;
	esac
	VALUE="$(TempStatusRedfish "$TARGET")" && [ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return
	VALUE="$(TempStatusIPMI "$TARGET")" && [ -n "$VALUE" ] && PrintValue "ipmitool" "$VALUE" && return
	# ZabbixのNumeric(float)アイテムをunsupportedにしないため、取得不可時は数値を返す
	# 既定は -273 です。未対応/取得不可が一目で分かるようにしています。
	PrintValue "none" "$TEMP_UNSUPPORTED_VALUE"
}

function PsuDiscoveryOMSA {
	local OUT PSUS PSU RESULT="" JSON
	OUT="$(OMSARun chassis pwrsupplies)" || return 1
	PSUS="$(printf '%s\n' "$OUT" | ExtractOmreportFields "Index")"
	[ -n "$PSUS" ] || return 1
	for PSU in $PSUS; do
		RESULT+="$(printf '\n{\n\"{#PSU}\": \"%s\"\n},' "$(echo "$PSU" | JsonEscape)")"
	done
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

# センサー名からPSUを推測せず、IPMI SDRのセンサー種別がPower Supplyの行だけを使う。
# Disabledは非提供扱い。一方で実際の異常・未確定状態は正常扱いにしない。
function IPMIPsuRows {
	local OUT
	OUT="$(LC_ALL=C IPMIRun sdr type "Power Supply")" || return 1
	[ -n "$OUT" ] || return 1
	printf '%s\n' "$OUT" | awk -F'|' '
		function trim(s) {
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
			return s
		}
		NF >= 5 {
			name=trim($1)
			number=tolower(trim($2))
			state=tolower(trim($3))
			detail=tolower(trim($5))
			if (name !~ /^[[:alnum:]][[:alnum:]_.: -]*$/ || number !~ /^[0-9a-f][0-9a-f]h$/) next
			if (detail=="disabled") next
			if (state=="ns" && (detail=="" || detail=="no reading")) next
			if (detail ~ /(failure detected|predictive failure|power supply failure|input lost|input out of range|ac lost|not present|presence not detected|absent)/ || state=="cr" || state=="nr")
				health="Critical"
			else if (state=="nc")
				health="Warning"
			else if (state=="ok")
				health="OK"
			else
				health="Unknown"
			count[name]++
			if (count[name]==1) {
				order[++n]=name
				value[name]=health
			}
		}
		END {
			for (i=1;i<=n;i++)
				if (count[order[i]]==1) {
					printf "%s\t%s\n", order[i], value[order[i]]
					found=1
				}
			if (!found) exit 1
		}
	'
}

function PsuDiscoveryIPMI {
	local ROWS RESULT="" NAME HEALTH
	ROWS="$(IPMIPsuRows)" || return 1
	while IFS=$'\t' read -r NAME HEALTH; do
		[ -n "$NAME" ] || continue
		RESULT+="$(printf '\n{\n\"{#PSU}\": \"%s\"\n},' "$(echo "$NAME" | JsonEscape)")"
	done <<< "$ROWS"
	[ -n "$RESULT" ] || return 1
	printf '{\n"data":[%s\n]}\n' "${RESULT%,}"
}

function PsuDiscovery {
	local OUT
	OUT="$(PsuDiscoveryOMSA)" && { [ "$SOURCE_ONLY" = "1" ] && echo "OMSA" || echo "$OUT"; SetSource "OMSA"; return; }
	OUT="$(PsuDiscoveryIPMI)" && { [ "$SOURCE_ONLY" = "1" ] && echo "ipmitool" || echo "$OUT"; SetSource "ipmitool"; return; }
	[ "$SOURCE_ONLY" = "1" ] && echo "none" || EmptyLLD
}

function PsuStatusOMSA {
	local PSU="$1"
	local OUT BLOCK VALUE
	OUT="$(OMSARun chassis pwrsupplies)" || return 1
	BLOCK="$(printf '%s\n' "$OUT" | ExtractOmreportBlockByIndex "$PSU")"
	[ -n "$BLOCK" ] || return 1
	VALUE="$(printf '%s\n' "$BLOCK" | ExtractOmreportField "Status")"
	[ -n "$VALUE" ] || return 1
	NormalizeHealth "$VALUE"
}

function PsuStatusIPMI {
	local PSU="$1" ROWS NAME HEALTH
	ROWS="$(IPMIPsuRows)" || return 1
	while IFS=$'\t' read -r NAME HEALTH; do
		[ "$NAME" = "$PSU" ] || continue
		printf '%s\n' "$HEALTH"
		return
	done <<< "$ROWS"
	return 1
}

function PsuStatus {
	local VALUE
	VALUE="$(PsuStatusOMSA "$1")" && [ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return
	VALUE="$(PsuStatusIPMI "$1")" && [ -n "$VALUE" ] && PrintValue "ipmitool" "$VALUE" && return
	PrintValue "none" "Unknown"
}

function RAMDiscoveryOMSA {
	local OUT RAMS RAM RESULT="" JSON
	OUT="$(OMSARun chassis memory)" || return 1
	RAMS="$(printf '%s\n' "$OUT" | ExtractOmreportFields "Index" | grep -Eo '[0-9]+')"
	if [ -n "$RAMS" ]; then
		for RAM in $RAMS; do
			RESULT+="$(printf '\n{\n\"{#RAM}\": \"%s\"\n},' "$(echo "$RAM" | JsonEscape)")"
		done
		JSON="$(echo "$RESULT" | sed '$s/,$//')"
		printf '{\n"data":[%s\n]}\n' "$JSON"
		return
	fi
	return 1
}

function ISMSNMPRAMRows {
	local ROWS INDEX NAME RESULT="" SEEN=$'\n'
	ROWS="$(ISMSNMPStringRows "$ISMSNMP_ROOT.4.1100.50.1.8")" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		[[ "$SEEN" != *$'\n'"$NAME"$'\n'* ]] || return 1
		SEEN+="$NAME"$'\n'
		RESULT+="$(printf '%s\t%s' "$INDEX" "$NAME")"$'\n'
	done <<< "$ROWS"
	[ -n "$RESULT" ] || return 1
	printf '%s' "$RESULT"
}

function RAMDiscoveryISMSNMP {
	local ROWS INDEX NAME RESULT=""
	ROWS="$(ISMSNMPRAMRows)" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		RESULT+="$(printf '\n{\n\"{#RAM}\": \"ism-ram:%s\"\n},' "$(echo "$NAME" | JsonEscape)")"
	done <<< "$ROWS"
	[ -n "$RESULT" ] || return 1
	printf '{\n"data":[%s\n]}\n' "${RESULT%,}"
}

function RAMDiscovery {
	local OUT
	OUT="$(RAMDiscoveryOMSA)" && { [ "$SOURCE_ONLY" = "1" ] && echo "OMSA" || echo "$OUT"; SetSource "OMSA"; return; }
	OUT="$(RAMDiscoveryISMSNMP)" && { [ "$SOURCE_ONLY" = "1" ] && echo "iSM-SNMP" || echo "$OUT"; SetSource "iSM-SNMP"; return; }
	[ "$SOURCE_ONLY" = "1" ] && echo "none" || EmptyLLD
}

function RAMStatusISMSNMP {
	local RAM="${1#ism-ram:}" ROWS INDEX NAME VALUE
	ROWS="$(ISMSNMPRAMRows)" || return 1
	while IFS=$'\t' read -r INDEX NAME; do
		[ "$NAME" = "$RAM" ] || continue
		VALUE="$(ISMSNMPInteger "$ISMSNMP_ROOT.4.1100.50.1.5.$INDEX")" || return 1
		ISMSNMPHealth "$VALUE"
		return $?
	done <<< "$ROWS"
	return 1
}

function RAMStatus {
	local RAM="$1"
	local OUT VALUE
	if [[ "$RAM" == ism-ram:* ]]; then
		VALUE="$(RAMStatusISMSNMP "$RAM")" && [ -n "$VALUE" ] && PrintValue "iSM-SNMP" "$VALUE" && return
		PrintValue "none" "Unknown"
		return
	fi
	OUT="$(OMSARun chassis memory index="$RAM")" || OUT=""
	VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Status")"
	[ -n "$VALUE" ] && PrintValue "OMSA" "$(NormalizeHealth "$VALUE")" && return
	PrintValue "none" "Unsupported"
}

function PowerDiscoveryOMSA {
	local OUT LINE INDEX PROBE RESULT JSON
	OUT="$(OMSARun chassis pwrmonitoring 2>/dev/null)" || return 1
	if echo "$OUT" | grep -q "Power Consumption Information is not available"; then
		return 1
	fi
	while IFS= read -r LINE; do
		case "$LINE" in
			Index*)
				INDEX="$(printf '%s\n' "$LINE" | ExtractOmreportField "Index")"
				;;
			"Probe Name"*)
				PROBE="$(printf '%s\n' "$LINE" | ExtractOmreportField "Probe Name")"
				if [ -n "$INDEX" ] && [ -n "$PROBE" ]; then
					RESULT+="$(printf '\n{\n\"{#PWRINDEX}\": \"%s\",\n\"{#PWRNAME}\": \"%s\"\n},' "$(echo "$INDEX" | JsonEscape)" "$(echo "$PROBE" | JsonEscape)")"
					INDEX=""
					PROBE=""
				fi
				;;
		esac
	done <<< "$OUT"
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

# 従来のRedfish電力IDの採番を維持し、実測値のない候補を除外する。
# PowerConsumedWattsはnullになり得るため、キーの存在だけでは判定しない。
function PowerReadingRedfishLine {
	local LINE="$1" VALUE
	if printf '%s\n' "$LINE" | grep -Eq '"Status"[[:space:]]*:[[:space:]]*\{[^}]*"State"[[:space:]]*:[[:space:]]*"(Absent|Disabled|UnavailableOffline)"'; then
		return 1
	fi
	# 数値の後にJSON区切りが必要。null、文字列、負数、不正トークンは除外。
	VALUE="$(printf '%s\n' "$LINE" | sed -nE 's/.*"PowerConsumedWatts"[[:space:]]*:[[:space:]]*((0|[1-9][0-9]*)([.][0-9]+)?([eE][-+]?[0-9]+)?)[[:space:]]*[,}].*/\1/p' | head -1)"
	[ -n "$VALUE" ] || return 1
	# JSON数値の指数形式も許容するが、浮動小数点のオーバーフローは採用しない。
	LC_ALL=C awk -v V="$VALUE" 'BEGIN {
		if (tolower(sprintf("%g", V+0)) ~ /inf|nan/) exit 1
	}' || return 1
	printf '%s\n' "$VALUE"
}

function PowerDiscoveryRedfish {
	local OUT RESULT="" JSON LINE NAME INDEX N=0 VALUE
	OUT="$(RedfishPowerOutput)" || return 1
	while IFS= read -r LINE; do
		printf '%s\n' "$LINE" | grep -q '"PowerConsumedWatts"' || continue
		# 値がない候補も従来のIndexを消費し、後続の監視IDを詰めない。
		INDEX="redfish-pwr:$N"
		NAME="$(JsonStringValueFromLine "$LINE" "Name" | Trim)"
		[ -n "$NAME" ] || NAME="Power Consumption $N"
		N=$((N + 1))
		VALUE="$(PowerReadingRedfishLine "$LINE")" || continue
		RESULT+="$(printf '\n{\n\"{#PWRINDEX}\": \"%s\",\n\"{#PWRNAME}\": \"%s\"\n},' "$(echo "$INDEX" | JsonEscape)" "$(echo "$NAME" | JsonEscape)")"
	done <<< "$(printf '%s\n' "$OUT" | JsonObjectLines)"
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function PowerDiscovery {
	local OUT
	OUT="$(PowerDiscoveryOMSA)" && { [ "$SOURCE_ONLY" = "1" ] && echo "OMSA" || echo "$OUT"; SetSource "OMSA"; return; }
	OUT="$(PowerDiscoveryRedfish)" && { [ "$SOURCE_ONLY" = "1" ] && echo "Redfish" || echo "$OUT"; SetSource "Redfish"; return; }
	[ "$SOURCE_ONLY" = "1" ] && echo "none" || EmptyLLD
}

function PowerStatusOMSA {
	local INDEX="$1"
	local OUT BLOCK VALUE
	OUT="$(OMSARun chassis pwrmonitoring 2>/dev/null)" || return 1
	BLOCK="$(printf '%s\n' "$OUT" | ExtractOmreportBlockByIndex "$INDEX")"
	[ -n "$BLOCK" ] || return 1
	VALUE="$(printf '%s\n' "$BLOCK" | ExtractOmreportNumber "Reading")"
	[ -n "$VALUE" ] || return 1
	printf '%s\n' "$VALUE"
}

function PowerStatusRedfish {
	local INDEX="$1"
	local OUT LINE VALUE TARGET_INDEX
	OUT="$(RedfishPowerOutput)" || return 1
	if echo "$INDEX" | grep -Eq '^redfish-pwr:[0-9]+$'; then
		TARGET_INDEX="${INDEX#redfish-pwr:}"
		LINE="$(printf '%s\n' "$OUT" | JsonObjectLines | awk -v IDX="$TARGET_INDEX" '
			/"PowerConsumedWatts"/ {
				if (n==IDX) {print; exit}
				n++
			}
		')"
	else
		LINE="$(printf '%s\n' "$OUT" | JsonObjectLines | awk -v T="$INDEX" '
			/"PowerConsumedWatts"/ {
				line=$0
				name=line
				gsub(/^.*"Name"[[:space:]]*:[[:space:]]*"/, "", name)
				gsub(/".*$/, "", name)
				if (name==T) {print line; exit}
			}
		')"
	fi
	[ -n "$LINE" ] || return 1
	VALUE="$(PowerReadingRedfishLine "$LINE")" || return 1
	[ -n "$VALUE" ] || return 1
	printf '%s\n' "$VALUE"
}

function PowerStatus {
	local INDEX="$1"
	local VALUE
	VALUE="$(PowerStatusOMSA "$INDEX")" && [ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return
	VALUE="$(PowerStatusRedfish "$INDEX")" && [ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return
	# 消費電力はNumeric型想定のため、取得不可時に文字列を返さないよう0を返します。
	PrintValue "none" "0"
}

# 管理ポートのNIC.1から取得し、OS-to-iDRAC用USB NICや接続先IPを代用しない。
# 管理設定の変更は行わず、既存のOMSA取得が失敗した場合のみ呼び出す。
function BmcInfoRedfish {
	local MODE="$1" OUT
	IsCommand python3 || return 2
	case "$MODE" in
		ipv4|ipv4_source|ipv4_subnet|ipv4_gateway|mac)
			OUT="$(RedfishGet /redfish/v1/Managers/iDRAC.Embedded.1/EthernetInterfaces/NIC.1)" || return 2
			;;
		ipmi_over_lan|sol_enabled)
			OUT="$(RedfishGet /redfish/v1/Managers/iDRAC.Embedded.1/Attributes)" || return 2
			;;
		*) return 1 ;;
	esac
	printf '%s\n' "$OUT" | python3 -c '
import ipaddress
import json
import re
import sys

try:
	data = json.load(sys.stdin)
	mode = sys.argv[1]
	if mode in ("ipmi_over_lan", "sol_enabled"):
		attrs = data.get("Attributes", {})
		keys = ("IPMILan.1.Enable",) if mode == "ipmi_over_lan" else ("SerialOverLAN.1.Enable", "SOL.1.Enable")
		values = [attrs[key] for key in keys if key in attrs]
		if not values or any(v not in ("Enabled", "Disabled") or v != values[0] for v in values):
			sys.exit(1)
		print(values[0])
		sys.exit(0)
	if data.get("Id") != "NIC.1" or data.get("InterfaceEnabled") is not True:
		sys.exit(1)
	status = data.get("Status", {})
	if not isinstance(status, dict) or status.get("State", "Enabled") != "Enabled":
		sys.exit(1)
	if mode == "mac":
		mac = data.get("MACAddress")
		if not isinstance(mac, str) or not re.fullmatch(r"(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}", mac):
			sys.exit(1)
		if int(mac[:2], 16) & 1 or mac == "00:00:00:00:00:00":
			sys.exit(1)
		print(mac.lower())
		sys.exit(0)
	rows = data.get("IPv4Addresses")
	if not isinstance(rows, list):
		sys.exit(1)
	def ipv4(value):
		if not isinstance(value, str):
			raise ValueError()
		return ipaddress.IPv4Address(value)
	valid_rows = []
	for row in rows:
		try:
			addr = ipv4(row.get("Address"))
			if addr.is_unspecified or addr.is_loopback or addr.is_link_local or addr.is_multicast or addr.is_reserved:
				continue
			valid_rows.append(row)
		except (ValueError, AttributeError, TypeError):
			continue
	if len(valid_rows) != 1:
		sys.exit(1)
	row = valid_rows[0]
	if mode == "ipv4":
		value = str(ipv4(row.get("Address")))
	elif mode == "ipv4_source":
		value = row.get("AddressOrigin")
		if value not in ("Static", "DHCP"):
			sys.exit(1)
	elif mode == "ipv4_subnet":
		mask = ipv4(row.get("SubnetMask"))
		if ipaddress.IPv4Network("0.0.0.0/" + str(mask)).netmask != mask:
			sys.exit(1)
		value = str(mask)
	elif mode == "ipv4_gateway":
		# 設定値そのものを監視し、別サブネットのゲートウェイも修正・推測しない。
		gateway = ipv4(row.get("Gateway"))
		if gateway.is_loopback or gateway.is_multicast or gateway.is_reserved:
			sys.exit(1)
		value = str(gateway)
	else:
		sys.exit(1)
	print(value)
except (ValueError, TypeError, AttributeError):
	sys.exit(1)
' "$MODE" 2>/dev/null
}

function BmcInfo {
	local MODE="$1"
	local OUT VALUE FIELD SUMMARY RF_RC
	OUT="$(OMSABmcOutput 2>/dev/null)" || true
	if [ -n "$OUT" ]; then
		case "$MODE" in
			device_type)
				VALUE="$(ExtractBmcLicenseOMSA "$OUT")"
				;;
			ipmi_version)
				VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "IPMI Version")"
				;;
			sessions_possible)
				VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "Number of Possible Active Sessions")"
				;;
			sessions_active)
				VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "Number of Current Active Sessions")"
				;;
			ipmi_over_lan)
				VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "Enable IPMI Over LAN")"
				;;
			sol_enabled)
				VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "SOL Enabled")"
				;;
			mac)
				VALUE="$(printf '%s
' "$OUT" | ExtractOmreportField "MAC Address")"
				;;
			ipv4)
				VALUE="$(printf '%s
' "$OUT" | ExtractBmcIPv4Field "IP Address")"
				;;
			ipv4_source)
				VALUE="$(printf '%s
' "$OUT" | ExtractBmcIPv4Field "IP Address Source")"
				;;
			ipv4_subnet)
				VALUE="$(printf '%s
' "$OUT" | ExtractBmcIPv4Field "IP Subnet")"
				;;
			ipv4_gateway)
				VALUE="$(printf '%s
' "$OUT" | ExtractBmcIPv4Field "IP Gateway")"
				;;
		esac
		[ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return
	fi

	# remoteaccess / bmcがIPv4情報を返さないDell機では、
	# system summaryのRemote Access Controller節を最後のOMSA取得元として利用する。
	case "$MODE" in
		ipv4) FIELD="IP Address" ;;
		ipv4_subnet) FIELD="IP Subnet" ;;
		ipv4_gateway) FIELD="IP Gateway" ;;
		*) FIELD="" ;;
	esac
	if [ -n "$FIELD" ]; then
		SUMMARY="$(OMSABmcSummaryOutput 2>/dev/null)" || true
		if [ -n "$SUMMARY" ]; then
			VALUE="$(printf '%s\n' "$SUMMARY" | ExtractSummaryBmcIPv4Field "$FIELD")"
			[ -n "$VALUE" ] && PrintValue "OMSA" "$VALUE" && return
		fi
	fi

	case "$MODE" in
		device_type)
			VALUE="$(RedfishLicense)"
			[ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return
			VALUE="$(RacadmLicense)"
			[ -n "$VALUE" ] && PrintValue "racadm" "$VALUE" && return
			PrintValue "none" "Unsupported"
			;;
		ipmi_version)
			VALUE="$(IPMIRun mc info | awk -F':' '/IPMI Version/ {print $2; exit}' | Trim)"
			[ -n "$VALUE" ] && PrintValue "ipmitool" "$VALUE" || PrintValue "none" "Unknown"
			;;
		ipv4|ipv4_source|ipv4_subnet|ipv4_gateway|ipmi_over_lan|sol_enabled|mac)
			RF_RC=0
			VALUE="$(BmcInfoRedfish "$MODE")" || RF_RC=$?
			if [ "$RF_RC" -eq 0 ] && [ -n "$VALUE" ]; then
				PrintValue "Redfish" "$VALUE"
				return
			fi
			# 旧APIしか使えない環境のMAC取得は従来通り。NIC.1の無効・不正値は代用しない。
			if [ "$MODE" = "mac" ]; then
				if [ "$RF_RC" -eq 2 ]; then
					VALUE="$(RedfishServiceRootValue ManagerMACAddress)" || VALUE=""
					[ -n "$VALUE" ] && PrintValue "Redfish" "$VALUE" && return
				fi
				PrintValue "none" "Unknown"
			else
				PrintValue "none" "Unsupported"
			fi
			;;
		*)
			PrintValue "none" "Unsupported"
			;;
	esac
}

function BatteriesDiscoveryOMSA {
	local OUT RESULT JSON CUR_INDEX PROBE IN_SECTION LINE
	OUT="$(OMSARun chassis batteries 2>/dev/null)" || return 1
	[ -n "$OUT" ] && echo "$OUT" | grep -q "^Batteries" || return 1
	echo "$OUT" | grep -q "^Individual Battery Elements" || return 1
	IN_SECTION=0
	while IFS= read -r LINE; do
		if echo "$LINE" | grep -q "^Individual Battery Elements"; then
			IN_SECTION=1
			continue
		fi
		[ "$IN_SECTION" -eq 1 ] || continue
		if echo "$LINE" | grep -q "^Index"; then
			CUR_INDEX="$(printf '%s\n' "$LINE" | ExtractOmreportField "Index")"
			continue
		fi
		if echo "$LINE" | grep -q "^Probe Name"; then
			PROBE="$(printf '%s\n' "$LINE" | ExtractOmreportField "Probe Name")"
			RESULT+="$(printf '\n{\n\"{#BATTINDEX}\": \"%s\",\n\"{#BATTPROBE}\": \"%s\"\n},' "$(echo "$CUR_INDEX" | JsonEscape)" "$(echo "$PROBE" | JsonEscape)")"
		fi
	done <<< "$OUT"
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function BatteriesDiscoveryPerccli {
	local CONTROLLER OUT RESULT JSON
	for CONTROLLER in $(PerccliControllers); do
		OUT="$(PerccliRun /c"$CONTROLLER"/bbu show all)" || true
		if echo "$OUT" | grep -q "Status = Success"; then
			RESULT+="$(printf '\n{\n\"{#BATTINDEX}\": \"c%s-bbu\",\n\"{#BATTPROBE}\": \"PERC BBU c%s\"\n},' "$CONTROLLER" "$CONTROLLER")"
			continue
		fi
		OUT="$(PerccliRun /c"$CONTROLLER"/cv show all)" || true
		if echo "$OUT" | grep -q "Status = Success"; then
			RESULT+="$(printf '\n{\n\"{#BATTINDEX}\": \"c%s-cv\",\n\"{#BATTPROBE}\": \"PERC CacheVault c%s\"\n},' "$CONTROLLER" "$CONTROLLER")"
		fi
	done
	[ -n "$RESULT" ] || return 1
	JSON="$(echo "$RESULT" | sed '$s/,$//')"
	printf '{\n"data":[%s\n]}\n' "$JSON"
}

function BatteriesDiscovery {
	local OUT
	OUT="$(BatteriesDiscoveryOMSA)" && { [ "$SOURCE_ONLY" = "1" ] && echo "OMSA" || echo "$OUT"; SetSource "OMSA"; return; }
	OUT="$(BatteriesDiscoveryPerccli)" && { [ "$SOURCE_ONLY" = "1" ] && echo "perccli" || echo "$OUT"; SetSource "perccli"; return; }
	[ "$SOURCE_ONLY" = "1" ] && echo "none" || EmptyLLD
}

function BatteriesStatusOMSA {
	local INDEX="$1"
	local FIELD="$2"
	local OUT VALUE CUR LINE
	OUT="$(OMSARun chassis batteries 2>/dev/null)" || return 1
	[ -n "$OUT" ] && echo "$OUT" | grep -q "^Batteries" || return 1
	if [ "$FIELD" = "health" ]; then
		VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Health")"
		[ -n "$VALUE" ] && echo "$VALUE" && return 0
	fi
	while IFS= read -r LINE; do
		if echo "$LINE" | grep -q "^Index"; then
			CUR="$(printf '%s\n' "$LINE" | ExtractOmreportField "Index")"
			continue
		fi
		[ "$CUR" = "$INDEX" ] || continue
		case "$FIELD" in
			status)
				echo "$LINE" | grep -q "^Status[[:space:]]*:" && printf '%s\n' "$LINE" | ExtractOmreportField "Status" && return 0
				;;
			reading)
				echo "$LINE" | grep -q "^Reading[[:space:]]*:" && printf '%s\n' "$LINE" | ExtractOmreportField "Reading" && return 0
				;;
			probe)
				echo "$LINE" | grep -q "^Probe Name[[:space:]]*:" && printf '%s\n' "$LINE" | ExtractOmreportField "Probe Name" && return 0
				;;
		esac
	done <<< "$OUT"
	return 1
}

function BatteriesStatusPerccli {
	local INDEX="$1"
	local FIELD="$2"
	local CONTROLLER TYPE OUT VALUE
	if echo "$INDEX" | grep -q '^c[0-9][0-9]*-bbu$'; then
		CONTROLLER="${INDEX#c}"
		CONTROLLER="${CONTROLLER%-bbu}"
		TYPE="bbu"
	elif echo "$INDEX" | grep -q '^c[0-9][0-9]*-cv$'; then
		CONTROLLER="${INDEX#c}"
		CONTROLLER="${CONTROLLER%-cv}"
		TYPE="cv"
	elif [ "$INDEX" = "0" ]; then
		CONTROLLER="0"
		TYPE="bbu"
	else
		return 1
	fi
	OUT="$(PerccliRun /c"$CONTROLLER"/"$TYPE" show all)" || return 1
	echo "$OUT" | grep -q "Status = Success" || return 1
	case "$FIELD" in
		health|status)
			VALUE="$(echo "$OUT" | awk -F' ' '/Battery State/ {print $3; exit}')"
			[ -n "$VALUE" ] || VALUE="$(echo "$OUT" | awk -F':' '/Status/ {print $2; exit}' | Trim)"
			NormalizeHealth "$VALUE"
			;;
		reading)
			VALUE="$(echo "$OUT" | awk -F' ' '/Battery State/ {print $3; exit}')"
			[ -n "$VALUE" ] && echo "$VALUE" || echo "Unknown"
			;;
		probe)
			echo "PERC ${TYPE^^} c${CONTROLLER}"
			;;
		*)
			return 1
			;;
	esac
}

function BatteriesStatus {
	local VALUE
	VALUE="$(BatteriesStatusOMSA "$1" "$2")" && [ -n "$VALUE" ] && { case "$2" in health|status) VALUE="$(NormalizeHealth "$VALUE")" ;; esac; PrintValue "OMSA" "$VALUE"; return; }
	VALUE="$(BatteriesStatusPerccli "$1" "$2")" && [ -n "$VALUE" ] && PrintValue "perccli" "$VALUE" && return
	PrintValue "none" "Unsupported"
}

function CmosBatteryStatus {
	local OUT LINE INDEX PROBE READING
	OUT="$(OMSARun chassis batteries 2>/dev/null)" || true
	INDEX=""
	PROBE=""
	while IFS= read -r LINE; do
		case "$LINE" in
			Index*)
				INDEX="$(printf '%s\n' "$LINE" | ExtractOmreportField "Index")"
				PROBE=""
				;;
			"Probe Name"*)
				PROBE="$(printf '%s\n' "$LINE" | ExtractOmreportField "Probe Name")"
				;;
			Reading*)
				if [ -n "$INDEX" ] && [ "$PROBE" = "System Board CMOS Battery" ]; then
					READING="$(printf '%s\n' "$LINE" | ExtractOmreportField "Reading")"
					[ -n "$READING" ] && PrintValue "OMSA" "$READING" && return
				fi
				;;
		esac
	done <<< "$OUT"
	PrintValue "none" "Unsupported"
}

function DetectOSFamily {
	local ID_LIKE_SAFE="" ID_SAFE=""
	if [ -r /etc/os-release ]; then
		. /etc/os-release
		ID_SAFE="${ID:-}"
		ID_LIKE_SAFE="${ID_LIKE:-}"
	fi
	case "$ID_SAFE" in
		ubuntu|debian)
			echo "debian"
			return 0
			;;
		centos|rhel|almalinux|rocky|fedora|ol)
			echo "rhel"
			return 0
			;;
	esac
	case "$ID_LIKE_SAFE" in
		*debian*)
			echo "debian"
			return 0
			;;
		*rhel*|*fedora*)
			echo "rhel"
			return 0
			;;
	esac
	if IsCommand apt; then
		echo "debian"
		return 0
	fi
	if IsCommand dnf || IsCommand yum; then
		echo "rhel"
		return 0
	fi
	return 1
}

function DetectPackageTool {
	local FAMILY ID_SAFE="" VERSION_ID_SAFE="" MAJOR=""
	FAMILY="${1:-$(DetectOSFamily 2>/dev/null)}"
	if [ -r /etc/os-release ]; then
		. /etc/os-release
		ID_SAFE="${ID:-}"
		VERSION_ID_SAFE="${VERSION_ID:-}"
	fi
	case "$FAMILY" in
		debian)
			echo "apt"
			return 0
			;;
		rhel)
			MAJOR="${VERSION_ID_SAFE%%.*}"
			if [ "$ID_SAFE" = "centos" ] && [ "$MAJOR" = "7" ] && IsCommand yum; then
				echo "yum"
				return 0
			fi
			if IsCommand dnf; then
				echo "dnf"
				return 0
			fi
			if IsCommand yum; then
				echo "yum"
				return 0
			fi
			;;
	esac
	return 1
}

function PrintInstallCommands {
	local FAMILY TOOL
	FAMILY="$(DetectOSFamily)" || { echo "	OSを判定できませんでした。Ubuntu/Debian系、CentOS7、AlmaLinux/RHEL/Rocky 8以降等で実行してください。"; return 1; }
	TOOL="$(DetectPackageTool "$FAMILY")" || { echo "	パッケージ管理コマンドを判定できませんでした。"; return 1; }
	case "$TOOL" in
		apt)
			cat <<'EOF'
	apt update
	apt -y install dmidecode ipmitool openipmi curl
	systemctl enable --now openipmi
	modprobe ipmi_msghandler
	modprobe ipmi_devintf
	modprobe ipmi_si
EOF
			;;
		yum)
			cat <<'EOF'
	yum -y install dmidecode ipmitool OpenIPMI curl
	systemctl enable --now ipmi
	modprobe ipmi_msghandler
	modprobe ipmi_devintf
	modprobe ipmi_si
EOF
			;;
		dnf)
			cat <<'EOF'
	dnf -y install dmidecode ipmitool OpenIPMI curl
	systemctl enable --now ipmi
	modprobe ipmi_msghandler
	modprobe ipmi_devintf
	modprobe ipmi_si
EOF
			;;
	esac
}

# 監視アカウントによるsudo経由の管理操作は拒否する。
# sudoersや実行ファイルの所有権を置き換えるものではない。
function AdminOperationAllowed {
	local ZABBIX_UID
	[ "$SCRIPT_UID" = 0 ] || return 0
	if [ "${SUDO_USER:-}" = "zabbix" ]; then
		printf '%s\n\n' 'Zabbix経由の管理操作は許可されていません。rootで直接実行してください。' >&2
		return 1
	fi
	if [ -n "${SUDO_UID:-}" ] && [ "$SUDO_UID" != 0 ]; then
		ZABBIX_UID="$(id -u zabbix 2>/dev/null)" || ZABBIX_UID=""
		if [ -n "$ZABBIX_UID" ] && [ "$SUDO_UID" = "$ZABBIX_UID" ]; then
			printf '%s\n\n' 'Zabbix経由の管理操作は許可されていません。rootで直接実行してください。' >&2
			return 1
		fi
	fi
	return 0
}

function InstallPackages {
	local FAMILY TOOL
	AdminOperationAllowed || return 1
	if [ "${EUID:-$(id -u)}" -ne 0 ]; then
		echo "パッケージをインストールするため、rootユーザーで実行してください。" >&2
		return 1
	fi
	FAMILY="$(DetectOSFamily)" || { echo "OSを判定できませんでした。Ubuntu/Debian系、CentOS7、AlmaLinux/RHEL/Rocky 8以降等で実行してください。" >&2; return 1; }
	TOOL="$(DetectPackageTool "$FAMILY")" || { echo "パッケージ管理コマンドを判定できませんでした。" >&2; return 1; }
	case "$TOOL" in
		apt)
			apt update
			apt -y install dmidecode ipmitool openipmi curl
			systemctl enable --now openipmi || true
			;;
		yum)
			yum -y install dmidecode ipmitool OpenIPMI curl
			systemctl enable --now ipmi || systemctl enable --now openipmi || true
			;;
		dnf)
			dnf -y install dmidecode ipmitool OpenIPMI curl
			systemctl enable --now ipmi || systemctl enable --now openipmi || true
			;;
	esac
	modprobe ipmi_msghandler || true
	modprobe ipmi_devintf || true
	modprobe ipmi_si || true
	echo "必要パッケージのインストール処理が完了しました。perccliはDell配布ファイルから別途導入してください。"
}

function CurlConfigEscape {
	sed 's/\\/\\\\/g;s/"/\\"/g'
}

function CreateRedfishConfig {
	local CONF DEFAULT_BASE INPUT_BASE USERNAME PASSWORD ESC_USER ESC_PASS ANSWER
	AdminOperationAllowed || return 1
	CONF="$REDFISH_CONFIG"
	LoadRedfishBaseFromConfig
	DEFAULT_BASE="$REDFISH_BASE"

	if [ -f "$CONF" ]; then
		printf '既に%sが存在します。\n上書きしますか？ [y/N]: ' "$CONF" >&2
		read -r ANSWER
		case "$ANSWER" in
			y|Y|yes|YES)
				;;
			*)
				echo "作成を中止しました。"
				return 1
				;;
		esac
	fi

	printf 'Redfish接続先 [%s]: ' "$DEFAULT_BASE" >&2
	read -r INPUT_BASE
	[ -n "$INPUT_BASE" ] && REDFISH_BASE="$INPUT_BASE"
	if ! RedfishBaseSafe "$REDFISH_BASE"; then
		printf '%s\n\n' 'Redfish接続先はHTTP(S)のURLを指定してください。' >&2
		return 1
	fi

	printf 'Redfishユーザー名: ' >&2
	read -r USERNAME
	printf 'Redfishパスワード: ' >&2
	read -rs PASSWORD
	printf '
' >&2

	if [ -z "$USERNAME" ] || [ -z "$PASSWORD" ]; then
		echo "ユーザー名またはパスワードが空のため作成を中止しました。" >&2
		return 1
	fi

	ESC_USER="$(printf '%s' "$USERNAME" | CurlConfigEscape)"
	ESC_PASS="$(printf '%s' "$PASSWORD" | CurlConfigEscape)"

	local WRITER
	WRITER='
		set -e
		umask 077
		CONF="$1"
		DIR="$(dirname -- "$CONF")"
		mkdir -p -- "$DIR"
		TMPFILE="$(mktemp "$DIR/.dell-redfish.XXXXXXXX")"
		trap "rm -f -- \"\$TMPFILE\"" EXIT
		cat > "$TMPFILE"
		mv -fT -- "$TMPFILE" "$CONF"
	'
	# rootはzabbixの書き込み可能なホームへ直接ファイルを作成・chownしない。
	# 独自のroot管理パスは、実行ユーザーのまま作成する。
	local -a WRITE_CMD=(bash -c "$WRITER" _ "$CONF")
	if [ "$SCRIPT_UID" = 0 ] && [[ "$CONF" == /home/zabbix/* ]] && id zabbix >/dev/null 2>&1; then
		WRITE_CMD=(runuser -u zabbix -- "${WRITE_CMD[@]}")
	fi
	if ! "${WRITE_CMD[@]}" <<EOF
# REDFISH_BASE="${REDFISH_BASE}"
# 上記の接続先はこのスクリプトが読み込みます。
# curl自体はURLをコマンド引数から受け取ります。
insecure
silent
show-error
connect-timeout = 12
max-time = 12
user = "${ESC_USER}:${ESC_PASS}"
EOF
	then
		printf '%s\n\n' 'Redfish設定ファイルの作成に失敗しました。' >&2
		return 1
	fi
	echo "Redfish設定ファイルを作成しました: $CONF"
	echo "接続先は環境変数REDFISH_BASEで変更できます。"
	echo "現在の想定接続先: $REDFISH_BASE"
}

function GetOMSAVersion {
	local OUT VALUE
	OUT="$(OMSARun about 2>/dev/null)" || true
	VALUE="$(printf '%s\n' "$OUT" | ExtractOmreportField "Version")"
	if [ -n "$VALUE" ]; then
		printf '%s\n' "$VALUE"
		return 0
	fi
	if IsCommand dpkg-query; then
		VALUE="$(dpkg-query -W -f='${Version}\n' srvadmin-all 2>/dev/null | head -1)"
		[ -n "$VALUE" ] && { printf '%s\n' "$VALUE"; return 0; }
	fi
	if IsCommand rpm; then
		VALUE="$(rpm -q --qf '%{VERSION}-%{RELEASE}\n' srvadmin-all 2>/dev/null | head -1)"
		[ -n "$VALUE" ] && { printf '%s\n' "$VALUE"; return 0; }
	fi
	return 1
}

function TestOMSA {
	local VERSION
	if OMSAUsable; then
		VERSION="$(GetOMSAVersion 2>/dev/null || true)"
		if [ -n "$VERSION" ]; then
			echo "OMSA: OK (${VERSION})"
		else
			echo "OMSA: OK"
		fi
	else
		echo "OMSA: Unsupported"
	fi
}

function ISMAvailable {
	[ -x /opt/dell/srvadmin/iSM/bin/dcismcfg ]
}

function ISMRun {
	LC_ALL=C RunWithTimeoutValue "$COMMAND_TIMEOUT" /opt/dell/srvadmin/iSM/bin/dcismcfg --getismstatus 2>&1
}

# iSM自身の接続状態を監視する。ハードウェア全体のヘルスとは別の項目として扱う。
# 既知の出力のみ正常と判定し、コマンドエラーや未知の出力を正常扱いしない。
function ISMConnectionStatus {
	local OUT RC=0 VALUE
	if ! ISMAvailable; then
		PrintValue "none" "Unsupported"
		return
	fi

	OUT="$(ISMRun)" || RC=$?
	if [ "$RC" -eq 124 ]; then
		PrintValue "iSM" "Timeout"
		return
	fi
	OUT="$(printf '%s\n' "$OUT" | tr -d '\r' | Trim | sed '/^$/d')"
	case "$OUT" in
		"The iDRAC Service Module (iSM) service is running and connected to iDRAC.")
			if [ "$RC" -eq 0 ]; then
				VALUE="OK"
			else
				VALUE="Unknown"
			fi
			;;
		"The iDRAC Service Module (iSM) service is not running."|"Unable to run the command because iSM service is not started."*)
			VALUE="NotRunning"
			;;
		"The iDRAC Service Module is running with Limited Functionality Mode"*)
			VALUE="Limited"
			;;
		"Unable to communicate with iDRAC."*)
			VALUE="Disconnected"
			;;
		*)
			VALUE="Unknown"
			;;
	esac
	PrintValue "iSM" "$VALUE"
}

function TestISM {
	printf 'iSM: %s\n' "$(ISMConnectionStatus)"
	echo
}

function TestDmidecode {
	IsCommand dmidecode && echo "dmidecode: OK" || echo "dmidecode: Unsupported"
}

function TestLocal {
	TestDmidecode
	if IPMIRun mc info >/dev/null 2>&1; then
		echo "ipmitool -I open: OK"
	else
		echo "ipmitool -I open: Unsupported"
	fi
	TestPerccli
}

function TestIPMI {
	if IPMIRun mc info >/dev/null 2>&1; then
		echo "ipmitool -I open: OK"
	else
		echo "ipmitool -I open: Unsupported"
	fi
}

function TestPerccli {
	local BIN
	BIN="$(FindPerccli)" || { echo "perccli: Unsupported"; return; }
	if PerccliRun show >/dev/null 2>&1; then
		echo "perccli: OK ($BIN)"
	else
		echo "perccli: Failed ($BIN)"
	fi
}

function TestRedfish {
	if ! RedfishAvailable; then
		echo "Redfish: Unsupported"
		return
	fi
	if RedfishGet /redfish/v1/ >/dev/null 2>&1; then
		echo "Redfish: OK"
	else
		echo "Redfish: Failed"
	fi
}

function BackendStatus {
	TestOMSA
	TestISMSNMP
	TestDmidecode
	TestIPMI
	TestPerccli
	TestRedfish
}

function JoinArgs {
	local OUT=""
	while [ "$#" -gt 0 ]; do
		if [ -z "$OUT" ]; then
			OUT="$1"
		else
			OUT="$OUT $1"
		fi
		shift
	done
	printf '%s' "$OUT"
}

function DispatchFanStatus {
	local COUNT ITEM FAN_PARTS FAN
	COUNT="$#"
	[ "$COUNT" -ge 2 ] || { PrintValue "none" "Unknown"; return; }
	ITEM="${!COUNT}"
	FAN_PARTS=$((COUNT - 1))
	FAN="$(JoinArgs "${@:1:$FAN_PARTS}")"
	FanStatus "$FAN" "$ITEM"
}

function DispatchTempStatus {
	local TEMP
	TEMP="$(JoinArgs "$@")"
	TempStatus "$TEMP"
}

function DispatchPsuStatus {
	local PSU
	PSU="$(JoinArgs "$@")"
	PsuStatus "$PSU"
}

function HandleArgs {
	case "$1" in
		--help|-h)
			PrintHelp
			;;
		--backend-status)
			BackendStatus
			;;
		--test-omsa)
			TestOMSA
			;;
		--test-ism)
			TestISM
			;;
		--test-ism-snmp)
			TestISMSNMP
			;;
		--test-ism-storage)
			TestISMSNMPStorage
			;;
		--test-local)
			TestLocal
			;;
		--test-ipmi)
			TestIPMI
			;;
		--test-perccli)
			TestPerccli
			;;
		--test-redfish)
			TestRedfish
			;;
		--install-packages)
			InstallPackages
			;;
		--create-redfish-conf)
			CreateRedfishConfig
			;;
		--debug)
			DEBUG="1"
			shift
			HandleArgs "$@"
			;;
		--source)
			SOURCE_ONLY="1"
			shift
			HandleArgs "$@"
			;;
		pddiscovery)
			PhysicalDisksDiscovery
			;;
		pdstatus)
			PhysicalDiskStatus "$2" "$3" "$4"
			;;
		vddiscovery)
			VirtualDiskDiscovery
			;;
		vdstatus)
			VirtualDiskStatus "$2" "$3" "$4"
			;;
		fandiscovery)
			FanDiscovery
			;;
		fanstatus)
			shift
			DispatchFanStatus "$@"
			;;
		psudiscovery)
			PsuDiscovery
			;;
		psustatus)
			shift
			DispatchPsuStatus "$@"
			;;
		ramdiscovery)
			RAMDiscovery
			;;
		ramstatus)
			shift
			RAMStatus "$(JoinArgs "$@")"
			;;
		tempdiscovery)
			TempDiscovery
			;;
		tempstatus)
			shift
			DispatchTempStatus "$@"
			;;
		model)
			SystemModel
			;;
		stag)
			SystemServiceTag
			;;
		bios)
			SystemBiosVersion
			;;
		idrac)
			SystemIdracVersion
			;;
		ismstatus)
			ISMConnectionStatus
			;;
		status)
			SystemStatus
			;;
		pwrdiscovery)
			PowerDiscovery
			;;
		pwrstatus)
			PowerStatus "$2"
			;;
		bmc)
			BmcInfo "$2"
			;;
		cmos)
			CmosBatteryStatus
			;;
		battdiscovery)
			BatteriesDiscovery
			;;
		battstatus)
			BatteriesStatus "$2" "$3"
			;;
		*)
			PrintHelp
			exit 1
			;;
	esac
}

HandleArgs "$@"
