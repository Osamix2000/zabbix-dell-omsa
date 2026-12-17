#!/bin/bash
# Zabbix 7.0テンプレートのXML及びiSM未導入時の障害判定を検証する。
# Zabbixサーバーを停止・変更せず、実際のXMLのトリガー式を抽出して模擬履歴を評価する。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

python3 - "$SCRIPT_DIR" <<'PY'
import itertools
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

root_dir = Path(sys.argv[1])
root = ET.parse(root_dir / "dell-omsa-template-ja.xml").getroot()
checks = 0

def check(label, condition):
	global checks
	if not condition:
		raise AssertionError(label)
	checks += 1
	print("OK: " + label)

check("Zabbix export version", root.tag == "zabbix_export" and root.findtext("version") == "7.0")
templates = root.findall("./templates/template")
check("existing template identity", len(templates) == 1 and templates[0].findtext("uuid") == "d9636ebd505f4ae89bcbd78c5bd16a7a")
template = templates[0]
check("existing internal and visible names", template.findtext("template") == "Template OMSA" and template.findtext("name") == "Template Dell OMSA")
uuids = [node.text for node in root.iter("uuid")]
check("all UUIDs valid", all(re.fullmatch(r"[0-9a-f]{32}", value or "") for value in uuids))
check("no duplicate UUIDs", len(uuids) == len(set(uuids)))
items = template.findall("./items/item")
keys = [item.findtext("key") for item in items]
check("no duplicate item keys", len(keys) == len(set(keys)))
by_key = {item.findtext("key"): item for item in items}
status = by_key["omsa.status"]
ism = by_key["omsa.ismstatus"]
check("system health UUID unchanged", status.findtext("uuid") == "c4b37e6b4a0a4a88b022ffd2fd438889")
check("system health interval", status.findtext("delay") == "5m")
check("system health value type and retention unchanged", status.findtext("value_type") == "TEXT" and status.findtext("history") == "90d" and status.findtext("trends") == "0")
check("iSM enabled agent item", ism.findtext("type", "ZABBIX_PASSIVE") == "ZABBIX_PASSIVE" and ism.findtext("status", "ENABLED") == "ENABLED")
check("iSM interval", ism.findtext("delay") == "5m")
check("iSM string item without trends", ism.findtext("value_type") == "CHAR" and ism.findtext("trends") == "0")
check("iSM history retention", ism.findtext("history") == "90d")
check("iSM no input-discarding preprocessing", ism.find("preprocessing") is None)
conf = (root_dir / "omsa.conf").read_text()
check("iSM UserParameter exists", len(re.findall(r"^UserParameter=omsa\.ismstatus,.*\bomsa\.sh\s+ismstatus\s*$", conf, re.M)) == 1)
triggers = ism.findall("./triggers/trigger")
check("one iSM trigger", len(triggers) == 1)
trigger = triggers[0]
check("iSM trigger warning", trigger.findtext("priority") == "WARNING")
check("iSM normal expression recovery", trigger.findtext("recovery_mode", "EXPRESSION") == "EXPRESSION")
expression = trigger.findtext("expression", "")
match = re.fullmatch(r'count\(/Template OMSA/omsa\.ismstatus,#([0-9]+),"regexp","([^"]+)"\)=([0-9]+)', expression)
check("iSM trigger uses count of explicit regex and no nodata condition", match is not None)
window, pattern, threshold = match.groups()
window, threshold = int(window), int(threshold)
check("iSM trigger requires two consecutive bad values", window == threshold == 2)
regex = re.compile(pattern)

def problem(history):
	return sum(bool(regex.search(value)) for value in history[-window:]) == threshold

bad = ("NotRunning", "Limited", "Disconnected", "Timeout", "Unknown")
good = ("OK", "Unsupported")
states = (*good, *bad)
check("no data does not become an iSM problem in the model", not problem([]))
for state in states:
	check("single sample " + state, not problem([state]))
for first, second in itertools.product(states, repeat=2):
	expected = first in bad and second in bad
	check(f"history {first} -> {second}", problem([first, second]) == expected)
for state in good:
	check(f"recovery after two failures to {state}", not problem(["NotRunning", "Disconnected", state]))
check("no longer an issue after a later transient failure", not problem(["Unknown", "Unknown", "OK", "Timeout"]))
for state in ("", "NotRunningSomething", "notrunning", "UnknownStatus", "Unsupported", "OK"):
	check(f"unlisted token {state!r} is not an alarm", not problem([state, state]))

# Existing discovery identities / monitored keys are not renamed by the new item.
expected_discovery_keys = {
	"omsa.battdiscovery", "omsa.fandiscovery", "omsa.pddiscovery",
	"omsa.psudiscovery", "omsa.pwrdiscovery", "omsa.ramdiscovery",
	"omsa.tempdiscovery", "omsa.vddiscovery",
}
discovery_keys = {item.findtext("key") for item in template.findall("./discovery_rules/discovery_rule")}
check("existing discovery rules preserved", discovery_keys == expected_discovery_keys)
# 既存の障害判定も単発異常では発報せず、2件連続時のみ発報する。
# XMLの実際の条件式を使い、正常値・異常値・復旧・初回未取得を検証する。
legacy_triggers = {
	"omsa.fanstatus[{#FAN},status]": ("0c6af199c90d41af9ab940963e5ce15f", "WARNING", "YES", "^Ok$", ("OK", "Ok", "ok"), ("Warning", "Not OK", "Unknown")),
	"omsa.pdstatus[{#PDISK},{#CONTROLLER},pfailure]": ("619bc42d3cd54193b81846128368bad4", "AVERAGE", "YES", "^No$", ("No", "NO", "no"), ("Yes", "Unknown", "Not available")),
	"omsa.pdstatus[{#PDISK},{#CONTROLLER},status]": ("9f5aad22e6554cda94b59af375bc133c", "HIGH", "YES", "^(Online|Ready)$", ("Online", "Ready", "ONLINE"), ("Offline", "Rebuild", "Not Ready")),
	"omsa.psustatus[{#PSU}]": ("1643d9f260f742549c001c3da6dad645", "WARNING", "YES", "^Ok$", ("OK", "Ok", "ok"), ("Critical", "Not OK", "Unknown")),
	"omsa.ramstatus[{#RAM}]": ("1ec5f4030ce5488fab45d1fcddccd2d7", "AVERAGE", None, "^Ok$", ("OK", "Ok", "ok"), ("Critical", "Not OK", "Unsupported")),
	"omsa.vdstatus[{#VDISK},{#CONTROLLER},status]": ("83e20028bcf04acdbafa557d81efc21c", "AVERAGE", "YES", "^Ok$", ("OK", "Ok", "ok"), ("Warning", "Critical", "Not OK")),
}
prototypes = {item.findtext("key"): item for item in template.findall("./discovery_rules/discovery_rule/item_prototypes/item_prototype")}
for key, (uuid, priority, manual_close, expected_pattern, normal, abnormal) in legacy_triggers.items():
	item = prototypes[key]
	check(key + " interval 5m", item.findtext("delay") == "5m")
	check(key + " value type TEXT", item.findtext("value_type") == "TEXT")
	ts = item.findall("./trigger_prototypes/trigger_prototype")
	check(key + " preserves trigger identity and settings", len(ts) == 1 and ts[0].findtext("uuid") == uuid and ts[0].findtext("priority") == priority and ts[0].findtext("manual_close") == manual_close)
	trigger = ts[0]
	check(key + " recovery by expression", trigger.findtext("recovery_mode", "EXPRESSION") == "EXPRESSION")
	expr = trigger.findtext("expression", "")
	item_ref = re.escape("/Template OMSA/" + key)
	match = re.fullmatch(r'count\(' + item_ref + r',#([0-9]+)\)=([0-9]+) and count\(' + item_ref + r',#([0-9]+),"iregexp","([^"]+)"\)=([0-9]+)', expr)
	check(key + " two-history trigger expression", match is not None)
	period, needed, second_period, pattern, matched_count = match.groups()
	period, needed, second_period, matched_count = map(int, (period, needed, second_period, matched_count))
	check(key + " explicit exact normal match", period == needed == second_period == 2 and matched_count == 0 and pattern == expected_pattern)
	match_normal = re.compile(pattern, re.I)

	def hardware_problem(history):
		window = history[-period:]
		return len(window) == needed and sum(bool(match_normal.search(v)) for v in history[-second_period:]) == matched_count

	check(key + " empty history is not a problem in the model", not hardware_problem([]))
	for value in (*normal, *abnormal):
		check(key + " single sample " + value, not hardware_problem([value]))
	for first, second in itertools.product((*normal, *abnormal), repeat=2):
		expected = first in abnormal and second in abnormal
		check(f"{key} history {first} -> {second}", hardware_problem([first, second]) == expected)
	for value in normal:
		check(f"{key} recovery after two failures to {value}", not hardware_problem([*abnormal[:2], value]))
	check(key + " isolated abnormal separated by normal", not hardware_problem([abnormal[0], normal[0], abnormal[1]]))

print(f"Zabbix template compatibility test: OK ({checks} assertions)")
PY
echo
