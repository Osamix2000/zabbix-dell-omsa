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

# 本番運用でのディスク状態取得不明時の誤検知防止を維持する。
pd_trigger = next((node for node in template.iter("trigger_prototype") if node.findtext("uuid") == "9f5aad22e6554cda94b59af375bc133c"), None)
check("existing physical disk status trigger preserved", pd_trigger is not None and pd_trigger.findtext("priority") == "HIGH")
pd_match = re.fullmatch(r'find\(/Template OMSA/omsa\.pdstatus\[\{#PDISK\},\{#CONTROLLER\},status\],#1,"iregexp","([^"]+)"\)=0', pd_trigger.findtext("expression", ""))
check("physical disk status trigger uses expected last-value expression", pd_match is not None)
check("physical disk Unknown exclusion preserved", pd_match.group(1) == "Unknown|Online|Ready")
pd_regex = re.compile(pd_match.group(1), re.IGNORECASE)
for state in ("Online", "Ready", "Unknown", "unknown"):
	check(f"physical disk {state} does not trigger failure", bool(pd_regex.search(state)))
for state in ("Failed", "Offline", "Predictive Failure"):
	check(f"physical disk {state} remains a failure in the model", not pd_regex.search(state))

# Existing discovery identities / monitored keys are not renamed by the new item.
expected_discovery_keys = {
	"omsa.battdiscovery", "omsa.fandiscovery", "omsa.pddiscovery",
	"omsa.psudiscovery", "omsa.pwrdiscovery", "omsa.ramdiscovery",
	"omsa.tempdiscovery", "omsa.vddiscovery",
}
discovery_keys = {item.findtext("key") for item in template.findall("./discovery_rules/discovery_rule")}
check("existing discovery rules preserved", discovery_keys == expected_discovery_keys)
# The filter must match both static and LLD-generated monitoring entities.
common_tag = ("template", "dell-omsa")
def tags(node):
	return [(tag.findtext("tag"), tag.findtext("value")) for tag in node.findall("tags/tag")]

for kind in ("item", "item_prototype", "trigger", "trigger_prototype"):
	nodes = list(template.iter(kind))
	check(f"{kind} exists", bool(nodes))
	for node in nodes:
		label = node.findtext("key") or node.findtext("name")
		check(f"{kind} {label}: exactly one dedicated filter tag", tags(node).count(common_tag) == 1)
		if kind in ("item", "item_prototype"):
			check(f"{kind} {label}: legacy Application classification preserved", any(name == "Application" and value.startswith("OMSA: ") for name, value in tags(node)))
check("template-level Application tag preserved", tags(template) == [("Application", "OMSA")])

print(f"Zabbix template compatibility test: OK ({checks} assertions)")
PY
echo
