# 🖥️ Dell OMSA互換 Zabbix監視

フォーク元: https://github.com/ronivay/zabbix-dell-omsa

このリポジトリには、Dellサーバーのハードウェア情報をZabbixで監視する為のスクリプト、Zabbix Agent設定、Zabbixテンプレートが含まれています。<br>
既存の`omsa.*`キーとの互換性を維持しつつ、OMSAが使える環境ではOMSAを最優先で使用します。<br>
OMSAが無い環境やOMSAで取得できない項目は、`dmidecode`、`ipmitool -I open`、`perccli`、iSM In-band SNMP Get、Redfish、`racadm`等で取得を試みます。

更新日: 2026年12月18日(金)

---

## 📚 目次

- [🧭 現在の方針](#policy)
- [✅ テスト済みバージョン](#tested-version)
- [🔄 OMSA 11.0 / 11.1互換について](#omsa-version-compat)
- [🧩 OMSAとは](#what-is-omsa)
- [📊 Zabbixとは](#what-is-zabbix)
- [📦 本リポジトリについて](#about-repository)
- [🔁 取得優先順位](#backend-priority)
- [🧱 取得元ごとの役割](#backend-role)
- [🔎 自動検出される項目](#discovery)
- [🚨 監視される主な項目とトリガー](#items-and-triggers)
- [🔐 iDRACライセンスについて](#idrac-license)
- [🏷️ 状態値の扱い](#status-values)
- [🔢 数値アイテムの取得不可時の値](#numeric-fallback)
- [🛠️ インストール方法](#install)
- [🔑 sudoers.d設定](#sudoers)
- [📥 必要パッケージ](#packages)
- [💽 perccliについて](#perccli)
- [🌐 Redfishについて](#redfish)
- [📡 iSM In-band SNMP Get](#ism-snmp)
- [🧪 手動確認](#manual-check)
- [🧾 主な手動取得例](#manual-examples)
- [⚙️ 主な環境変数](#environment-variables)
- [🗄️ IPMI・BMCキャッシュについて](#ipmi-cache)
- [🔒 スクリプト内の安全対策と残る制約](#security)
- [📝 v2.0.4の主な変更](#changes-204)
- [⚠️ 注意点](#notes)
- [💡 Tips](#tips)

---

<a id="policy"></a>

## 🧭 現在の方針

既存のOMSA監視環境は、これまで通りOMSAを使って監視します。<br>
新規構築サーバーやUbuntu 26.04以降等、OMSAの導入や動作が難しい環境では、OMSAに依存しない監視もできるようにしています。<br>
基本方針は以下です。

1. OMSAで取得できる場合は、OMSAの値を最優先します。
2. OMSAが未導入、失敗、非対応、対象項目が空の場合のみ別手段へフォールバックします。
3. OMSAが`Critical`、`Failed`、`Degraded`等の異常値を返した場合は、その値を採用します。
4. 取得できない項目は`Unknown`または`Unsupported`として扱います。
5. Zabbix側の既存テンプレートや`omsa.*`キーはできるだけ維持します。

<a id="tested-version"></a>

## ✅ テスト済みバージョン

現時点で確認している主なバージョンです。

| 種別 | バージョン |
|---|---|
| スクリプト | 2.0.4 |
| OMSA | 9.4系 / 11.0.0.0 / 11.1.0.0 |
| Zabbix | 7.0.31 / 7.0.32 |
| perccli | 007.1020.0000.0000 |

### v2.0.4の実機検証範囲

| 機種 | OS | 確認済みの範囲 |
|---|---|---|
| PowerEdge R260 | Ubuntu 26.04.1 | iSM-SNMP・Redfishによる主要な監視項目、Zabbix Agent 7.0.32経由での取得、ディスクDiscovery及び共通タグによる絞り込み |
| PowerEdge R540 | Ubuntu 24.04.5 | 既存OMSAとのDiscovery及び個別監視値の比較、iSM接続状態、本番Agent経由でのモデル・ヘルス・iSM取得 |
| PowerEdge R530 | Ubuntu 26.04.1 | 既存OMSAとのDiscovery及び個別監視値の比較、iSM接続状態、本番Agent経由でのモデル・ヘルス・iSM取得 |
| PowerEdge R720xd | CentOS 7 | 既存OMSAとのDiscovery及び個別監視値の比較、iSM非対応時の判定、本番Agent経由でのモデル・ヘルス・iSM取得 |
| Dell EMC NX3240 | - | モデル・システムヘルス・iSM接続状態、OMSAが報告する片系AC入力喪失時のヘルス判定 |
| PowerEdge R630 | CentOS 7 | 既存スクリプトと更新後のZabbixテンプレート及び共通タグの互換性 |
| PowerEdge R730 / R740xd2 / T320 / T620 / T630 | CentOS 7 / Ubuntu (機種・環境による) | 既存監視スクリプトとは分離した環境でのモデル・システムヘルス・iSM接続状態の取得 |

検証範囲は機種によって異なります。全機種で全アイテムやiSM-SNMPによる取得を検証済みという意味ではありません。<br>
R260以外のOMSA搭載機種では既存監視との互換性を重視し、iSMが非対応・未導入の場合は `Unsupported` を返します。<br>
上記は個別に確認できた範囲です。運用環境への展開後は各ホストの最新データと異常通知を確認してください。

<a id="omsa-version-compat"></a>

## 🔄 OMSA 11.0 / 11.1互換について

v2.0.3で導入したOMSA 11.0.0.0/11.1.0.0互換処理はv2.0.4でも維持しており、両方を同一コードで扱えるよう、`omreport`の解析方法を共通化しています。

従来は一部で`awk '{print $3}'`等の固定列を参照していましたが、OMSAのバージョンやコマンドによって空白位置や単位表記が変わると誤取得する可能性があります。
現在は可能な限り`項目名 : 値`を基準に取得します。

特に以下を改修しています。

- ファンRPM: `2380 RPM` / `2380RPM`の両方から`2380`だけを返す
- 温度: `24.0 C` / `24.0C`の両方から数値だけを返す
- 消費電力: `539 W` / `539W`の両方から数値だけを返す
- ファン、温度、PSU、RAM、電力監視のIndex解析を固定列依存から変更
- 物理ディスク、仮想ディスクのOMSA出力解析を項目名ベースへ変更
- OMSA物理ディスクID（`0:1:0`等）のコロンを保持し、正しい単一LLDレコードと`pdstatus`の引数へ渡す
- BMC/iDRAC情報は新しい`remoteaccess`と従来の`bmc`を利用可能な範囲で併用
- iDRACのIPv4アドレス/サブネット/ゲートウェイが両コマンドで取得できない場合は、`omreport system summary`の`Remote Access Controller Information`節に限って補完（OS側NIC情報は採用しない）

この設計はOMSAバージョン番号で処理を分岐する方式ではありません。
その為、11.0.0.0/11.1.0.0だけでなく、同系統の出力形式を持つ小改訂でも壊れにくい構成を目指しています。

### 物理ディスクの状態がUnknown、Discoveryに重複IDが出る場合

OMSAの物理ディスクIDは`0:1:0`などのコロン区切りです。過去の`omsa.sh`では、`ExtractOmreportFields "ID"`の処理でこのIDが`0`・`1`・`0`に分割される問題がありました。この状態では、正しい物理ディスク情報を問い合わせられず`Unknown`になる可能性があります。

修正後は、ディスク8台なら`{#PDISK}`が`0:1:0`〜`0:1:7`の8件となり、`omsa.pdstatus[0:1:0,0,status]`が`Online`、故障予測が`No`を返す想定です。実機によってエンクロージャ番号やスロット番号は異なります。従来のperccli形式`32:0`なども引き続き維持します。

```shell
cd /home/zabbix/github/zabbix-dell-omsa
bash tests/omsa-pdisk-id-compat-test.sh
/home/zabbix/.sh/omsa.sh pddiscovery
/home/zabbix/.sh/omsa.sh pdstatus '0:1:0' 0 status
/home/zabbix/.sh/omsa.sh --source pdstatus '0:1:0' 0 status
zabbix_agentd -t 'omsa.pdstatus[0:1:0,0,status]'
```

Zabbixの物理ディスクDiscovery間隔はテンプレート上では30分です。修正前の不正なディスクIDから作成されたアイテムは、新しいDiscoveryで見失われても即時削除されず、テンプレートの`lifetime`設定（30日）に従い残る場合があります。既存の監視履歴を残す場合は、テンプレートを解除してデータを削除せず、まず新しい8件が取得できるか確認してください。

なお、OMSAが`Status : Non-Critical`、`State : Online`を同時に返すことがあります（Dell非認定ディスク等）。本テンプレートの「物理ディスクのステータス」は`State`を監視するため、`Online`であることとその他の警告がないことは同義ではありません。

### iDRAC IPv4アドレスがUnsupportedになる場合

OMSA 11.1.0.0を導入した一部のPowerEdge環境では、`omreport chassis remoteaccess`および`omreport chassis bmc`にIPv4アドレスが含まれない一方、`omreport system summary`の`Remote Access Controller Information`節に正しい管理IPが表示される場合があります。

`omsa.sh`は従来の`remoteaccess`/`bmc`出力を優先し、IPv4アドレス・サブネット・ゲートウェイが取得できなかった項目のみ`system summary`を参照します。複数アイテムからの連続取得に備えて、この節だけをユーザー単位で既定240秒キャッシュします。IPv4アドレスのない`system summary`ではOS側NICのIPを代用しません。

```shell
omreport system summary
/home/zabbix/.sh/omsa.sh bmc ipv4
/home/zabbix/.sh/omsa.sh --source bmc ipv4
zabbix_agentd -t 'omsa.bmc[ipv4]'
bash tests/omsa-bmc-ipv4-compat-test.sh
```

### 11.0.0.0から11.1.0.0へ更新後にファンが0rpmになる場合

まずスクリプト単体で確認します。

```shell
/home/zabbix/.sh/omsa.sh fandiscovery
/home/zabbix/.sh/omsa.sh fanstatus 0 rpm
/home/zabbix/.sh/omsa.sh fanstatus 0 status
```

OMSA生出力も確認します。

```shell
omreport chassis fans
omreport chassis fans index=0
```

`fanstatus 0 rpm`が実際のRPM数値を返せば、Zabbix Agent側からも確認します。

```shell
zabbix_agentd -t 'omsa.fanstatus[0,rpm]'
```

Agent 2の場合は環境に応じて`zabbix_agent2 -t`を使用してください。

<a id="what-is-omsa"></a>

## 🧩 OMSAとは

Dell OpenManage Server Administrator (OMSA) は、Dellサーバーの物理コンポーネントの状態取得や設定を行えるツールです。

https://www.dell.com/support/article/yu/en/yudhs1/sln312492/openmanage-server-administrator-omsa?lang=en

<a id="what-is-zabbix"></a>

## 📊 Zabbixとは

Zabbixはオープンソースの監視ソリューションです。

https://www.zabbix.com/

<a id="about-repository"></a>

## 📦 本リポジトリについて

このリポジトリ内のスクリプトとテンプレートは、Dellサーバーの主要なハードウェア情報を監視することを目的としています。<br>
OMSA、iDRAC、Redfish、perccli等が提供する全ての細かい情報を網羅するものではありません。

<a id="backend-priority"></a>

## 🔁 取得優先順位

スクリプトは、原則として以下の順番で情報取得を試みます。

1. OMSA `omreport`
2. iSM-SNMP (専用設定を有効にした場合、対応項目のみ)
3. ローカルコマンド
	- `dmidecode`
	- `ipmitool -I open`
	- `perccli`
4. Redfish
5. `racadm`

ただし、これは全項目に共通する固定順序ではありません。実際は項目ごとに取得元を切り替え、温度などではRedfishとiSM-SNMPを組み合わせます。<br>
OMSAで取得できた値は、基本的にそのまま採用します。<br>
OMSAで取得できなかった項目だけ、OMSA以外の方法で取得を試みます。

<a id="backend-role"></a>

## 🧱 取得元ごとの役割

| 取得元 | 主な用途 |
|---|---|
| OMSA | 既存OMSA監視環境での最優先取得元 |
| iSM-SNMP | 明示設定時の全体ヘルス、ファン、RAM、物理/仮想ディスク、温度、PERCコントローラー手動診断 |
| dmidecode | モデル、サービスタグ、BIOSバージョン |
| ipmitool -I open | BMC/iDRAC基本情報、温度、ファン、PSU系センサー |
| perccli | PERC、RAID、物理ディスク、仮想ディスク、BBU/CV |
| Redfish | 全体ヘルス、iDRAC FW・管理ネットワーク情報、温度、ファン、ログ、iDRAC9/10ライセンス補助 |
| racadm | iDRACライセンス等の補助取得 |

<a id="discovery"></a>

## 🔎 自動検出される項目 (Discovery)

- 仮想ディスクとそのコントローラー
- 物理ディスクとそのコントローラー
- ファン
- 電源ユニット PSU
- 温度センサー
- RAMモジュール
- CMOSバッテリー
- BBU/CV

<a id="items-and-triggers"></a>

## 🚨 監視される主な項目とトリガー

- 物理ディスクの状態・故障予測
	- 状態が `Online`、`Ready`、`Unknown` に該当しない場合に重度の障害判定
	- 故障予測は別トリガーで判定 (`No` に該当しない場合)
- 仮想ディスクのRAID種類、サイズ、ステータス
	- `Trigger: virtual disk status is not ok`
- ファンの状態、RPM
	- `Trigger: fan status not ok`
- PSUの状態
	- `Trigger: PSU status not ok`
- 温度センサーの値
- RAMモジュールの状態
	- `Trigger: RAM status not ok`
- サーバーモデル
- サーバーのサービスタグ
- BIOSバージョン
- iDRACバージョン
- iDRAC IPv4アドレス
- iDRACライセンス
- サーバー全体のヘルスステータス (5分間隔で取得)
- iSMの稼働・iDRAC接続状態 (5分間隔で取得、明示的な異常状態が直近2回連続した場合に警告)

<a id="idrac-license"></a>

## 🔐 iDRACライセンスについて

iDRACライセンスは、取得できる環境と取得できない環境があります。
取得優先順位は以下です。

1. OMSA
2. iDRAC9/10 Redfish Dell OEM `DellLicenses` (旧API `DellLicenseCollection` にも対応)
3. `racadm license view`
4. `Unsupported`

OMSAで`Baseboard Management Controller`等の値が取得できた場合は、OMSAの値としてそのまま出力します。<br>
OMSAで取得できなかった後に、Redfishや`racadm`等の非OMSA取得元で`BMC`や`Baseboard`系の値しか判断できない場合は、ライセンス種別ではない為`Unsupported`を返します。<br>
iDRAC8以下では、Redfishでライセンス種別を取得できない前提です。

PowerEdge R260のiDRAC9では、`/redfish/v1/Managers/iDRAC.Embedded.1/Oem/Dell/DellLicenses` のメンバーからライセンス名を取得します。<br>
`LicenseDescription` の文字列・配列の両形式に対応し、iDRACのライセンス説明を採用します。<br>
標準LicenseServiceの`Name`が識別子のみの場合はライセンス種別として採用しません。<br>
無効・期限切れと明示されたライセンスや無関係なライセンスは除外し、複数の種別が混在して判断できない場合や不完全な応答はRedfish取得不可として扱います。<br>
`python3` は新しいJSON解析に使用する任意依存であり、未導入時には従来の旧API解析を使用します。

### OMSA未導入環境のiDRACネットワーク情報

OMSAの従来のBMC取得及びsystem summary補完を優先します。<br>
取得できない場合、Redfishの管理ポート `/redfish/v1/Managers/iDRAC.Embedded.1/EthernetInterfaces/NIC.1` からIPv4アドレス・取得方式・サブネット・ゲートウェイ・MACアドレスを取得します。<br>
OS-to-iDRAC USB NICのリンクローカルIPv4や接続先URLのIPは管理IPとして代用しません。<br>
管理ポートのIPv4が複数あり一意に判断できない場合は取得不可とします。<br>
管理ポートAPIが利用できない旧環境のMAC取得は従来のService Root補完を維持します。<br>
`IPMILan.1.Enable` 等の管理設定は`Attributes` から取得し、設定のない項目はUnsupportedのままとします。<br>
`python3` がなければ新しい取得処理は使用しません。iDRAC及びホストOSの設定は変更しません。

```shell
/home/zabbix/.sh/omsa.sh bmc ipv4
/home/zabbix/.sh/omsa.sh bmc device_type
/home/zabbix/.sh/omsa.sh --source bmc device_type
bash tests/omsa-redfish-bmc-compat-test.sh
```

<a id="status-values"></a>

## 🏷️ 状態値の扱い

状態値は、可能な範囲で以下のように正規化します。

- `OK`
- `Warning`
- `Critical`
- `Unknown`
- `Unsupported`
- `Timeout`
- `AuthFailed`

`Unsupported`は、非対応や未導入を示す値です。<br>
トリガーの扱いは項目ごとに異なります。iSM接続状態では `Unsupported` を障害判定の対象外とします。<br>
`Unknown`、`Timeout`、`AuthFailed`は、環境や項目によって監視上の注意対象にするか検討してください。<br>
物理ディスクの状態では取得不明による誤検知を防ぐため `Unknown` を故障判定の対象外としますが、正常を保証する値ではありません。故障予測トリガーは独立して維持します。<br>
iSM接続状態では `Unknown` も明示的な異常状態として扱い、直近2回連続した場合のみ警告します。

<a id="numeric-fallback"></a>

## 🔢 数値アイテムの取得不可時の値

Zabbixの数値型アイテムに文字列を返すと型エラーになります。<br>
その為、取得不可時は以下のように返します。

| 項目 | 返却値 |
|---|---:|
| 温度 | `-273` |
| ファンRPM | `0` |

温度の取得不可時の値は、環境変数`TEMP_UNSUPPORTED_VALUE`で変更できます。

```shell
TEMP_UNSUPPORTED_VALUE=-999 /home/zabbix/.sh/omsa.sh tempstatus Inlet Temp
```

<a id="install"></a>

## 🛠️ インストール方法

以下はrootで操作する前提です。**Gitとzabbix所有ファイルの操作は`runuser -u zabbix --`を付けて実行**します。先にZabbix Agentと`zabbix`ユーザーを準備してください。

> [!WARNING]
> 既存環境との互換性維持のため、以下の配置手順及びsudoers設定は変更していません。<br>
> zabbixが変更できるスクリプトをroot権限で実行できる構成には権限昇格のリスクが残ります。<br>
> スクリプト内の安全対策はこの問題を解消するものではありません。<br>
> rootのみが更新できる実行ファイル・設定の配置への移行については、既存監視への影響を確認した上で別途検討してください。

### 1. リポジトリをクローン

```shell
install -d -o zabbix -g zabbix -m 0755 /home/zabbix/github
cd /home/zabbix/github
runuser -u zabbix -- git clone https://github.com/Osamix2000/zabbix-dell-omsa.git
```

既存のクローンを更新する場合は、まずローカル変更を確認します。

```shell
runuser -u zabbix -- git -C /home/zabbix/github/zabbix-dell-omsa status --short
runuser -u zabbix -- git -C /home/zabbix/github/zabbix-dell-omsa pull --ff-only
```

履歴が分岐した場合は`pull --ff-only`が失敗します。**未コミット変更を確認せずに`git reset --hard`しないでください。** Zabbix ServerへのXMLインポートのため、作業PCへ別途ダウンロードしても構いません。

### 2. クローンしたフォルダへ移動

```shell
cd /home/zabbix/github/zabbix-dell-omsa
```

### 3. スクリプトとZabbix Agent設定を配置

初回の新規導入でもエラーにならないよう、既存ファイルまたはシンボリックリンクがある場合だけバックアップします。

```shell
install -d -o zabbix -g zabbix -m 0755 /home/zabbix/.sh
BACKUP_DATE="$(date +%Y%m%d%H%M%S)"

if [ -e /home/zabbix/.sh/omsa.sh ] || [ -L /home/zabbix/.sh/omsa.sh ]; then
    cp -a /home/zabbix/.sh/omsa.sh "/home/zabbix/.sh/omsa.sh.bak."$BACKUP_DATE
fi

if [ -e /etc/zabbix/zabbix_agentd.d/omsa.conf ] || [ -L /etc/zabbix/zabbix_agentd.d/omsa.conf ]; then
    cp -a /etc/zabbix/zabbix_agentd.d/omsa.conf "/etc/zabbix/zabbix_agentd.d/omsa.conf.bak."$BACKUP_DATE
fi
```

最初から`ln -sfn`を使用します。次は**Zabbix Agent 1の設定例**です。

```shell
runuser -u zabbix -- ln -sfn /home/zabbix/github/zabbix-dell-omsa/omsa.sh /home/zabbix/.sh/omsa.sh
ln -sfn /home/zabbix/github/zabbix-dell-omsa/omsa.conf /etc/zabbix/zabbix_agentd.d/omsa.conf
```

`-s`はシンボリックリンクを作成、`-f`は既存のファイル・リンクを置き換え、`-n`はディレクトリを指すリンクを辿らない指定です。**通常ファイルも置き換わるため、バックアップを確認してください。** 宛先が実際のディレクトリであれば作業を止め、構成を確認してください。

Zabbix Agent 2では`/etc/zabbix/zabbix_agent2.d`など、実際に設定ファイルで`Include`されるディレクトリに配置してください。ディレクトリが存在しないときは、まずAgentの設定を確認してください。

### 4. 権限と配置を確認

clone時点で`zabbix`ユーザー所有なので、ホーム全体への所有者変更は不要です。

```shell
runuser -u zabbix -- chmod 700 /home/zabbix/github/zabbix-dell-omsa/omsa.sh
ls -l /home/zabbix/.sh/omsa.sh /etc/zabbix/zabbix_agentd.d/omsa.conf
runuser -u zabbix -- test -x /home/zabbix/.sh/omsa.sh
```

既存のroot所有リポジトリを修正する必要がある場合だけ、対象を限定して`chown -R zabbix:zabbix /home/zabbix/github/zabbix-dell-omsa`を使用してください。`/home/zabbix`全体の`chown -R`は避けます。

### 5. Zabbixユーザーの実行権限を追加

Zabbix Agentから`omsa.sh`をroot権限で実行するため、sudoersを設定します。`/etc/sudoers`本体ではなく、`/etc/sudoers.d/zabbix-omsa`に分離します。詳細は[🔑 sudoers.d設定](#sudoers)を参照してください。

### 6. Zabbix AgentのTimeoutを確認

`ipmitool`や`perccli`などは取得に時間がかかる場合があるため、Agent側の`Timeout`は環境を見ながら`12`秒程度を目安にしてください。

Agent 1なら`/etc/zabbix/zabbix_agentd.conf`、Agent 2なら`/etc/zabbix/zabbix_agent2.conf`を確認します。

```text
Timeout=12
```

### 7. Zabbix Agentを再起動

設定を変更した場合、使用中のAgentのみを再起動します。監視が一時的に途切れる可能性があります。

```shell
# Zabbix Agent 1の場合
systemctl restart zabbix-agent

# Zabbix Agent 2の場合（Agent 1と両方実行しない）
# systemctl restart zabbix-agent2
```

### 8. テンプレートをインポート

`dell-omsa-template-ja.xml`をZabbix Serverへインポートし、対象ホストに適用します。その後、`zabbix_agentd -t 'omsa.model'`などで情報取得を確認してください。

### 9. 最新データ・障害の絞り込み

本テンプレートの通常アイテム、アイテムプロトタイプ、トリガー及びトリガープロトタイプには、共通タグ `template: dell-omsa` を設定しています。<br>
Zabbixの「最新データ」及び「障害」の画面で、タグ名を `template`、条件を「等しい」、値を `dell-omsa` とすると、本テンプレート由来の監視項目や障害に絞り込めます。

従来の `Application: OMSA: ...` タグは維持している為、ファン・物理ディスク・仮想ディスク・温度・RAM等の分類も引き続き利用できます。<br>
既存テンプレートの更新後、LLDで生成されたアイテムやトリガーにもタグが反映されているか確認してください。未反映の場合は、設定キャッシュの反映後に該当するディスカバリルールを実行するか、次回の実行を待ちます。<br>
絞り込みの為に既存テンプレートのリンク解除・クリアや既存アイテムの削除は行わないでください。

<a id="sudoers"></a>

## 🔑 sudoers.d設定

Zabbix Agentは通常`zabbix`ユーザーで動作する為、Dellハードウェア情報を取得する`omsa.sh`はsudo経由でroot権限実行します。<br>
設定は`/etc/sudoers`本体ではなく、`/etc/sudoers.d/zabbix-omsa`へ分離することを推奨します。<br>
これにより、Git管理やOSごとの差分管理がしやすくなります。

### sudoers.dの読み込み確認

RedHat系では、以下のように表示されることがあります。

```shell
grep -n 'includedir' /etc/sudoers
```

```text
## Read drop-in files from /etc/sudoers.d (the # here does not mean a comment)
#includedir /etc/sudoers.d
```

この`#includedir`の`#`はコメントではありません。<br>
その為、`#`は消さずにそのままでOKです。

Ubuntu系では、以下のような形式が多いです。

```text
@includedir /etc/sudoers.d
```

これもそのままでOKです。

### 従来sudo環境向け

CentOS7、AlmaLinux 9、Ubuntu 24.04等、従来sudoを使う環境では、同梱の`sudoers.d/zabbix-omsa`を使用します。<br>
この設定では、`omsa.sh`に該当するsudo成功ログとPAM sessionログを抑制します。

配置例です。

```shell
install -o root -g root -m 440 sudoers.d/zabbix-omsa /etc/sudoers.d/zabbix-omsa
```

文法確認を行います。

```shell
visudo -cf /etc/sudoers.d/zabbix-omsa
```

```shell
visudo -c
```

### sudo-rs環境向け

Ubuntu 26.04やその他環境でsudo-rsを使う環境では、従来sudo向けの以下の設定が使えません。

```text
Defaults!ZABBIX_OMSA syslog_goodpri=none
Defaults!ZABBIX_OMSA !pam_session
```

sudo-rs環境では、同梱の`sudoers.d/zabbix-omsa.sudo-rs`を`/etc/sudoers.d/zabbix-omsa`として配置してください。<br>
sudo-rs向け設定は実行許可のみを行い、sudoログ抑制は行いません。

配置例です。

```shell
install -o root -g root -m 440 sudoers.d/zabbix-omsa.sudo-rs /etc/sudoers.d/zabbix-omsa
```

文法確認を行います。

```shell
visudo -cf /etc/sudoers.d/zabbix-omsa
```

```shell
visudo -c
```

### 動作確認

zabbixユーザーからsudo実行できるか確認します。

```shell
runuser -u zabbix -- sudo -n /home/zabbix/.sh/omsa.sh model
```

引数付きも確認します。

```shell
runuser -u zabbix -- sudo -n /home/zabbix/.sh/omsa.sh bmc ipv4
```

ログ確認です。

```shell
journalctl -n 100 --no-pager | grep -E 'sudo|omsa|pam_unix'
```

従来sudo向け設定では、`omsa.sh`実行時のsudo成功ログとPAM sessionログが出なくなる想定です。<br>
sudo-rs向け設定では、実行許可のみの為、sudoログはjournalに残ります。

### 既存sudoers設定から移行する場合

既に`/etc/sudoers`本体に以下のような行がある場合は、先に`/etc/sudoers.d/zabbix-omsa`を作成して動作確認してから削除またはコメントアウトしてください。

```text
zabbix  ALL=(ALL)  NOPASSWD: /home/zabbix/.sh/omsa.sh
```

安全な作業順です。

1. `/etc/sudoers.d`のincludeを確認する。
2. `/etc/sudoers.d/zabbix-omsa`を配置する。
3. `visudo -cf /etc/sudoers.d/zabbix-omsa`で確認する。
4. `visudo -c`で全体確認する。
5. `zabbix`ユーザーで`omsa.sh`実行確認を行う。
6. 問題なければ`/etc/sudoers`本体の既存zabbix行を削除またはコメントアウトする。
7. 再度`visudo -c`で確認する。

<a id="packages"></a>

## 📥 必要パッケージ

OMSAのみで監視する場合は、OMSAが正常に動いていれば最低限の監視は可能です。<br>
OMSAなし環境、またはOMSAで取得できない項目を補助取得する場合は、以下を導入します。

### スクリプトからインストールする場合

```shell
/home/zabbix/.sh/omsa.sh --install-packages
```

このオプションはOSを判定し、必要パッケージのインストールとIPMI関連サービスの有効化を行います。<br>
`perccli`はDell配布ファイルから導入する必要がある為、自動インストール対象には含めていません。

### CentOS7系

```shell
yum -y install dmidecode ipmitool OpenIPMI curl
systemctl enable --now ipmi
modprobe ipmi_msghandler
modprobe ipmi_devintf
modprobe ipmi_si
```

### AlmaLinux/RHEL/Rocky 8以降等dnf系Red Hat系

```shell
dnf -y install dmidecode ipmitool OpenIPMI curl
systemctl enable --now ipmi
modprobe ipmi_msghandler
modprobe ipmi_devintf
modprobe ipmi_si
```

### Ubuntu/Debian系

```shell
apt update
apt -y install dmidecode ipmitool openipmi curl
systemctl enable --now openipmi
modprobe ipmi_msghandler
modprobe ipmi_devintf
modprobe ipmi_si
```

<a id="perccli"></a>

## 💽 perccliについて

`perccli`は標準リポジトリではなく、Dell配布のdeb/RPM/tar.gzから導入します。<br>
Dell PERC環境では、RAID、物理ディスク、仮想ディスク、BBU/CV監視の主な取得元になります。<br>
代表的な確認コマンドです。

```shell
/opt/MegaRAID/perccli/perccli64 show
```

```shell
/opt/MegaRAID/perccli/perccli64 /c0/vall show
```

```shell
/opt/MegaRAID/perccli/perccli64 /c0/eall/sall show
```

スクリプトは主に以下のパスを自動検出します。

```text
/opt/MegaRAID/perccli/perccli64
/opt/MegaRAID/perccli/perccli
/opt/MegaRAID/storcli/storcli64
/opt/MegaRAID/storcli/storcli
```

<a id="redfish"></a>

## 🌐 Redfishについて

Redfishは必須ではありません。<br>
使える環境だけ補助的に利用します。<br>
Redfishを使う場合は、以下の設定ファイルを作成します。

```text
/home/zabbix/.config/dell-redfish.conf
```

### Redfish設定ファイルをスクリプトから作成

```shell
/home/zabbix/.sh/omsa.sh --create-redfish-conf
```

作成される内容の例です。

```text
# REDFISH_BASE="https://169.254.0.1"
# 上記の接続先はこのスクリプトが読み込みます。
# curl自体はURLをコマンド引数から受け取ります。
insecure
silent
show-error
connect-timeout = 12
max-time = 12
user = "zabbix-redfish:example-password"
```

Redfish接続先は、設定ファイル内の`# REDFISH_BASE="..."`に保存されます。<br>
環境変数`REDFISH_BASE`を指定した場合は、環境変数側が優先されます。

### Redfish設定ファイルを手動作成する場合

```shell
install -o zabbix -g zabbix -m 700 -d /home/zabbix/.config
```

```shell
vim /home/zabbix/.config/dell-redfish.conf
```

```text
# REDFISH_BASE="https://169.254.0.1"
insecure
silent
show-error
connect-timeout = 12
max-time = 12
user = "zabbix-redfish:example-password"
```

```shell
chown zabbix:zabbix /home/zabbix/.config/dell-redfish.conf
chmod 600 /home/zabbix/.config/dell-redfish.conf
```

### Redfish設定の安全性と互換性

監視に使用するcurl設定は、通常のファイルに限定し、最大16KiBまで読み取ります。<br>
標準の設定例に含まれる項目に加え、次のオプションのみを受け付けます。<br>

- `user`、`basic`、`digest`、`anyauth`
- `insecure`、`cacert`、`capath`
- `silent`、`show-error`、`fail`
- `connect-timeout`、`max-time`、`noproxy`

その他のオプション及び不正な書式は、実行せずにRedfish取得失敗として扱います。<br>
コメント、空行、CRLF及び標準の引用符付き認証情報を受け付けます。<br>
認証情報をコマンドラインやログへ出さず、検証済みのcurl設定のみを標準入力から渡します。<br>
HTTP(S)のGETに限定し、curlの暗黙の設定ファイル読み込み、URL展開、HTTPエラーの成功扱いを抑止します。<br>
既存の`insecure`指定やHTTPの利用可否は変更していません。<br>
独自のcurlオプションを使用する環境では、更新前にオプション名を確認してください。<br>

`--create-redfish-conf`は監視用のsudo実行から拒否されます。<br>
rootによる直接作成時、既定のzabbixホーム内の認証設定はzabbixユーザーとして一時ファイルを作成し、0600で置換します。<br>
既存の認証ファイルを本更新で自動移動・上書きすることはありません。<br>

<a id="ism-snmp"></a>

## 📡 iSM In-band SNMP Get

v2.0.4から、iDRAC Service Module (iSM) を経由してホストOSのNet-SNMPからDell固有OIDを取得する方式に対応しています。<br>
PowerEdge R260など、OMSAの導入が難しい環境でも、対応するハードウェア情報を既存のZabbix監視キーで取得できます。

| 監視対象 | iSM-SNMPによる取得内容 |
|---|---|
| システム | 全体ヘルス |
| ファン | Discovery、状態、RPM |
| RAM | Discovery、状態 |
| 物理ディスク | Discovery、状態、故障予測 |
| 仮想ディスク | Discovery、状態、RAID種類、容量 |
| 温度 | Discovery、温度 (Redfishによる補完あり) |
| PERCコントローラー | 手動診断による名称・Rollup・Componentヘルス |

OMSAで取得できる場合はOMSAを最優先とします。iSM-SNMPは専用設定を有効にした場合のみ使用し、未設定の既存サーバーの取得経路は変更しません。<br>
iSM-SNMPでは取得できない項目や異なる構成については、項目ごとに従来の取得元を試します。PSU・消費電力・バッテリーは機種が提供する情報及び既存の取得元に依存し、R260の検証構成では未取得となる項目があります。<br>
iSM自体の接続状態を確認する [iSMのZabbix監視](#ism-zabbix-monitoring) は、SNMPによるハードウェア情報の取得とは独立しています。

### 利用条件

- iSMのIn-band SNMP Get及びOS-to-iDRACの接続が正常であること。
- Net-SNMPのクライアントコマンド (`snmpget`、`snmpwalk`) と `timeout` が利用できること。
- SNMPデーモンはlocalhostの読み取り専用アクセスに限定し、iSMが設定したプロキシでDell固有OIDが取得できること。
- クライアント用設定は専用ディレクトリに置き、rootで管理すること。

既に動作するIn-band SNMP Get環境でのみ有効化してください。
スクリプトがSNMPデーモンやiDRAC側の設定を書き換えることはありません。

```shell
install -d -o root -g root -m 700 /etc/zabbix/dell-ism-snmp
umask 077
vim /etc/zabbix/dell-ism-snmp/snmp.conf
chown root:root /etc/zabbix/dell-ism-snmp/snmp.conf
chmod 600 /etc/zabbix/dell-ism-snmp/snmp.conf
```

`snmp.conf` には、ホストOSのlocalhost向け読み取り専用コミュニティを次の形式で設定します (例示の文字列は実際のコミュニティに置き換えてください)。

```text
defCommunity YOUR_LOCAL_READ_ONLY_COMMUNITY
```

実際の認証情報をGitに追加したりコマンドライン引数に指定したりしないでください。
ディレクトリの権限は700、設定ファイルの権限は600又は400、いずれもroot所有とします。
設定が無い場合や権限が不適切な場合はこの取得元を使用しません。
接続先は `udp:127.0.0.1:161` のみであり、iDRACへの直接アクセスやSNMPの外部公開は行いません。

### 確認

```shell
/home/zabbix/.sh/omsa.sh --test-ism-snmp
/home/zabbix/.sh/omsa.sh --source status
/home/zabbix/.sh/omsa.sh fandiscovery
/home/zabbix/.sh/omsa.sh --source fandiscovery
/home/zabbix/.sh/omsa.sh ramdiscovery
/home/zabbix/.sh/omsa.sh --source ramdiscovery
bash tests/omsa-ism-snmp-test.sh
```

`--source` で `iSM-SNMP` が返れば、iSM-SNMPから取得しています。
`--test-ism-snmp` はSNMP経由で全体ヘルスの値が取得できたかを表示し、iSM自身の接続状態を確認する `--test-ism` とは別の診断です。
RAMはSNMPの行番号ではなくスロット名に基づく `ism-ram:DIMM.Socket.A1` 等のIDを利用します。
R260のファン名は既存IPMIの `Fan1A` 等と互換性を保ちます。
正常な0rpmと取得失敗を内部で区別し、既存の返却形式を維持します。
2026年12月17日にR260で全体ヘルス、ファン7件のDiscovery、代表ファンの状態・RPM、RAM2件のDiscovery・状態が正常に取得できることを確認しました。
同実機でPERC H355、物理ディスク2件の状態・故障予測及び仮想ディスク1件 (RAID-1) の状態・RAID種類・容量を取得できました。電源断・再投入後もiSM・snmpdの自動起動、localhost限定待受、プロキシ1件、設定権限及びDiscoveryが維持されることを確認しました。<br>
Zabbix Agent 7.0.32経由で17項目の取得を確認し、更新後のZabbixテンプレートでは物理・仮想ディスク、ファン、RAM、温度等の取得と共通タグによる絞り込みも確認しました。未提供の項目は空Discovery又は `Unsupported` を維持します。

### iSM-SNMPによるストレージ監視

物理ディスクの名称とFQDDをIndexで結合し、例えば `0:1:0` を物理ディスクIDとして使用します。
仮想ディスクはユーザーが設定できる名称ではなくFQDDからIDを取り出します。
コントローラーは `ism-ctrl:RAID.Slot.2-1` 等の専用IDで識別するため、異なるコントローラーで同じディスクIDが存在しても混同しません。
SNMPの行Indexは恒久的なIDとして使用しません。
対応付けできない構成・不完全な一覧はSNMPのDiscoveryとして採用せず、既存の取得経路を試します。
対応対象はRAID FQDDを持つ、検証した形式のディスクです。非RAID、NVMe独自構成等のFQDD形式は未検証です。

既存OMSA/perccli用の数値コントローラーIDの取得処理は維持します。
iSM-SNMPによって新規発見されたIDは専用の取得元で取得し、SNMPが失敗した場合に別の数値コントローラーIDを推測して問い合わせることはありません。
既存perccli環境でiSM-SNMPを新たに有効化した場合はDiscoveryのIDが変わる可能性があるため、履歴への影響を事前に確認してください。

物理ディスクの状態及び故障予測、仮想ディスクの状態及びコンポーネントヘルスは別のOIDの値として扱います。
物理ディスクの補助的な操作状態を取得できる場合はリビルド・消去・コピーを識別します。
仮想ディスクで状態又はヘルスのいずれかが異常の場合、もう一方の正常値で上書きしません。
容量はMIBのMB報告値から既存の `SIZE_BASE` 設定に従い換算するため、バイト単位の厳密な実容量とは異なる場合があります。
コントローラー名・Rollup・Component状態を確認する手動診断も利用できます (既存のZabbixテンプレートにコントローラー専用アイテムを追加するものではありません)。

```shell
/home/zabbix/.sh/omsa.sh --test-ism-storage
/home/zabbix/.sh/omsa.sh pddiscovery
/home/zabbix/.sh/omsa.sh pdstatus 0:1:0 ism-ctrl:RAID.Slot.2-1 status
/home/zabbix/.sh/omsa.sh pdstatus 0:1:0 ism-ctrl:RAID.Slot.2-1 pfailure
/home/zabbix/.sh/omsa.sh vddiscovery
/home/zabbix/.sh/omsa.sh vdstatus 0 ism-ctrl:RAID.Slot.2-1 status
/home/zabbix/.sh/omsa.sh vdstatus 0 ism-ctrl:RAID.Slot.2-1 raid
/home/zabbix/.sh/omsa.sh vdstatus 0 ism-ctrl:RAID.Slot.2-1 size
bash tests/omsa-ism-storage-test.sh
```

上記のIDはR260で検証した構成の例です。実際のDiscovery結果に含まれるIDを使用してください。
大規模なディスク構成での連続ポーリング性能は今後検証します。

### iSM-SNMPによる温度監視とRedfishによるDIMM温度補完

- OMSAで取得できる温度は従来どおりOMSAを優先します。
- iSM-SNMPを明示設定したホストでは、従来のRedfish `redfish-temp:N` IDを温度Discoveryに残します。Redfishのセンサー名とSNMPのセンサー名が一意に一致する場合、その温度はiSM-SNMPを優先します。
- SNMPだけで取得できるセンサーには `ism-temp:<センサー名>` のIDを使用します。異なるセンサーの行Indexを推測して取得しません。
- SNMPの温度報告値 (0.1℃単位) を℃に換算します。0℃や負の値を欠損扱いしません。
- R260で確認した専用Redfish Sensor `Temperature.DIMM_MAX` を取得できる場合、`Max DIMM Temperature` を追加します。同名のセンサーが既にDiscoveryに含まれる場合は追加しません。
- DIMM温度の補完のみPython 3 (標準ライブラリ) が必要です。未導入の場合はこの追加項目を使用せず、従来の監視を継続します。

```shell
/home/zabbix/.sh/omsa.sh tempdiscovery
/home/zabbix/.sh/omsa.sh --source tempdiscovery
/home/zabbix/.sh/omsa.sh tempstatus redfish-temp:0
/home/zabbix/.sh/omsa.sh --source tempstatus redfish-temp:0
/home/zabbix/.sh/omsa.sh tempstatus redfish-sensor:Temperature.DIMM_MAX
/home/zabbix/.sh/omsa.sh --source tempstatus redfish-sensor:Temperature.DIMM_MAX
```

両取得元を組み合わせたDiscoveryでは `--source` は `iSM-SNMP+Redfish` を返します。個別値の取得元は `iSM-SNMP` 又は `Redfish` 等で返します。
取得不可時は従来の数値 `-273` (既定値) を返し、`--source` は `none` とします。
Redfishの旧温度一覧が一時的に取得できない場合、SNMP専用IDのDiscoveryに切り替わる可能性があります。Redfish復旧後に従来IDへ戻るため、LLDのアイテム履歴と残存期間を確認してください。
現在の検証対象は実機に存在するセンサー名と形式であり、別機種での同名センサー・異なるRedfish構成の動作は追加検証が必要です。

### IPMIのPSU誤検出対策

OMSAが取得できない場合は `ipmitool -I open sdr type "Power Supply"` による種別確認を行います。
名前に `PS` や `Power` が含まれるだけのチップセット・システムボード・消費電力等のセンサーはPSUとして扱いません。
無効なセンサーは発見対象外とし、同名の複数センサーは個別に識別できないため採用しません。
R260の実機ではSNMP/RedfishのPSU専用情報が無く、IPMIのPSUセンサーもDisabledと確認できたため、PSU Discoveryは空が期待されます。
既存のOMSA PSU取得処理は変更していません。

複数のPSUを搭載していて一方のみAC給電している構成でも、監視値はOMSAの報告に従います。<br>
例えば片側PSUが `Critical` / `AC Lost`、もう片側が `OK` の場合は、システムヘルスを `Failure`、各PSUの状態を `Critical` / `OK` として保持します。<br>
意図した片系給電かどうかをスクリプトが推測して正常値に置換することはありません。片系給電が運用上許容されている場合の通知方針は、対象ホストの運用要件に合わせて判断してください。<br>
IPMIのみで実際にPSU情報を提供する別機種での実機確認及び連続取得性能の検証は今後行います。

```shell
/home/zabbix/.sh/omsa.sh psudiscovery
/home/zabbix/.sh/omsa.sh --source psudiscovery
bash tests/omsa-ism-thermal-psu-test.sh
```

温度・PSU関連の回帰テストにはPython 3が必要です。

R260実機では、CPU温度・吸気温度・DIMM最大温度の3件が発見され、個別値の取得とPSUの空Discoveryも正常に動作しました。<br>

### 消費電力・バッテリーの未提供項目

R260の検証構成では、RedfishのPowerControl及びPowerSuppliesが空であり、iDRAC直接SNMPとiSM-SNMPでも現在の消費電力・バッテリーの有効な読み取り値を確認できませんでした。<br>
IPMIのPower Supply、Current、BatteryセンサーもDisabledでした。<br>
SNMP上の電力履歴の0を現在の消費電力とみなしたり、Disabledのセンサーを正常な電源・バッテリーとして扱ったりしません。<br>

| 項目 | 当該R260での期待値 | 取得元 |
|---|---|---|
| `psudiscovery` | 空のDiscovery | `none` |
| `pwrdiscovery` | 空のDiscovery | `none` |
| `battdiscovery` | 空のDiscovery | `none` |
| `cmos` | `Unsupported` | `none` |
| `battstatus 0 health` (既存テンプレートの固定アイテム) | `Unsupported` | `none` |

これは当該実機の取得可否を示す結果であり、部品そのものが存在しないことや、他のR260・他機種でも監視できないことを示すものではありません。<br>
Redfish電力監視では、従来の簡易JSON解析による `redfish-pwr:N` の採番を維持しつつ、`PowerConsumedWatts` がnull、非数値、負数又は明示的に無効な状態の場合はDiscoveryから除外します。<br>
実測値として返った0 Wは有効です。<br>
既存Numericアイテムとの互換性のため、`pwrstatus` の取得不可時の従来値0は維持しており、必要に応じて `--source pwrstatus <index>` の `none` と区別してください。<br>
OMSAの電力・バッテリー監視及び既存perccliのバッテリー取得処理は今回変更していません。<br>

```shell
/home/zabbix/.sh/omsa.sh pwrdiscovery
/home/zabbix/.sh/omsa.sh battdiscovery
/home/zabbix/.sh/omsa.sh battstatus 0 health
/home/zabbix/.sh/omsa.sh cmos
bash tests/omsa-power-battery-compat-test.sh
```

Redfish電力の項目定義: [DMTF Redfish Schema Guide (Power)](https://redfish.dmtf.org/schemas/DSP2046_2019.1.html)

<a id="manual-check"></a>

## 🧪 手動確認

導入後は、まず手動で状態確認してください。

```shell
/home/zabbix/.sh/omsa.sh --help
```

```shell
/home/zabbix/.sh/omsa.sh --backend-status
```

```shell
/home/zabbix/.sh/omsa.sh --test-omsa
```

iDRAC Service Module (iSM) が導入されている場合は、OMSAとは別にiSM自身の稼働・iDRACへの接続状態を確認できます。

```shell
/home/zabbix/.sh/omsa.sh --test-ism
/home/zabbix/.sh/omsa.sh ismstatus
/home/zabbix/.sh/omsa.sh --source ismstatus
zabbix_agentd -t 'omsa.ismstatus'
```

この項目は `/opt/dell/srvadmin/iSM/bin/dcismcfg --getismstatus` の出力を解析します。
返却値は `OK` (稼働・iDRAC接続済み)、`NotRunning`、`Limited`、`Disconnected`、`Timeout`、`Unsupported`、`Unknown` のいずれかです。
コマンドの終了コードが異常の場合は、正常メッセージが含まれていても `OK` にしません。
既存のシステムヘルスや取得優先順位とは独立しています。

<a id="ism-zabbix-monitoring"></a>

### iSMのZabbix監視

`dell-omsa-template-ja.xml` に `omsa.ismstatus` の文字列アイテムを追加しました。<br>
5分間隔で取得し、直近2回連続で異常状態が返された場合のみ警告します。

| 返却値 | 判定 |
| --- | --- |
| `OK` | 正常 (iSMが稼働・iDRAC接続済み) |
| `Unsupported` | 対象外 (iSM未導入等)。障害扱いしない |
| `NotRunning` | iSMサービス停止 |
| `Limited` | 制限動作 |
| `Disconnected` | iDRACとの通信不可 |
| `Timeout` | iSMコマンドのタイムアウト |
| `Unknown` | iSMコマンドの出力や状態を判定できない |

`NotRunning`、`Limited`、`Disconnected`、`Timeout`、`Unknown` のみを異常として判定します。<br>
異なる異常状態が続いた場合も2回連続の異常に該当し、次に `OK` または `Unsupported` が得られれば自動復旧します。<br>
iSMを使用していないOMSA搭載サーバーでは、`Unsupported` が通常の文字列として取得され、iSMのトリガーは障害になりません。<br>
データ未取得そのものに対するiSM専用のnodataトリガーは追加していません。<br>
併せて、システムヘルス (`omsa.status`) の取得間隔を24時間から5分へ短縮しました。既存の監視キー・UUID・Discoveryは維持します。物理ディスク状態のトリガーでは誤検知防止として `Unknown` を除外していますが、その他の既存トリガー条件は維持します。

既存のテンプレートへ再インポートすると、そのテンプレートをリンクしているすべてのホストに変更が反映されます。<br>
事前に現在のテンプレートをエクスポートして保存し、各ホストのスクリプトとUserParameterが `omsa.ismstatus` に対応していることを確認してください。<br>
現行のAgent設定にそのキーがない場合は、先に設定を更新し、稼働中のAgentへ反映してください。旧Agent設定のままではキー自体が監視不可になる可能性があります。<br>
テンプレートのインポートでは既存のテンプレートを更新し、既存アイテムの削除やテンプレートのリンク解除・クリアは行わないでください。<br>
対象ホストに同じキーの独自アイテムを追加済みの場合は、既存アイテムとの競合にも注意してください。
SNMPによるハードウェア取得は[📡 iSM In-band SNMP Get](#ism-snmp)を参照してください。

回帰テスト:

```shell
bash tests/omsa-ism-status-test.sh
bash tests/omsa-template-compat-test.sh
```

```shell
/home/zabbix/.sh/omsa.sh --test-local
```

```shell
/home/zabbix/.sh/omsa.sh --test-ipmi
```

```shell
/home/zabbix/.sh/omsa.sh --test-perccli
```

```shell
/home/zabbix/.sh/omsa.sh --test-redfish
```

取得元を確認したい場合です。

```shell
/home/zabbix/.sh/omsa.sh --source model
```

デバッグ出力を出したい場合です。

```shell
/home/zabbix/.sh/omsa.sh --debug model
```

<a id="manual-examples"></a>

## 🧾 主な手動取得例

```shell
/home/zabbix/.sh/omsa.sh model
```

```shell
/home/zabbix/.sh/omsa.sh stag
```

```shell
/home/zabbix/.sh/omsa.sh bios
```

```shell
/home/zabbix/.sh/omsa.sh idrac
```

```shell
/home/zabbix/.sh/omsa.sh status
```

```shell
/home/zabbix/.sh/omsa.sh bmc ipv4
```

```shell
/home/zabbix/.sh/omsa.sh bmc device_type
```

```shell
/home/zabbix/.sh/omsa.sh tempdiscovery
```

```shell
/home/zabbix/.sh/omsa.sh fandiscovery
```

```shell
/home/zabbix/.sh/omsa.sh vddiscovery
```

```shell
/home/zabbix/.sh/omsa.sh pddiscovery
```

<a id="environment-variables"></a>

## ⚙️ 主な環境変数

| 変数 | 既定値 | 用途 |
|---|---:|---|
| `OMSABIN` | 自動判定 | OMSA用`omreport`の明示パス（指定時は最優先） |
| `COMMAND_TIMEOUT` | `12` | 共通の内部タイムアウト秒数 |
| `OMSA_TIMEOUT` | `12` | OMSAコマンドの内部タイムアウト秒数 |
| `OMSA_BMC_SUMMARY_CACHE` | `/run/dell_hw_monitor/omsa_summary.cache` (root実行時) | iDRAC管理IPv4情報の一時キャッシュ |
| `OMSA_BMC_CACHE_TTL` | `240` | BMC・iDRAC情報キャッシュの有効秒数 |
| `IPMI_TIMEOUT` | `12` | ipmitoolの内部タイムアウト秒数 |
| `PERCCLI_TIMEOUT` | `12` | perccliの内部タイムアウト秒数 |
| `IPMI_CACHE_TTL` | `240` | IPMI sensor結果キャッシュの有効秒数 |
| `TEMP_UNSUPPORTED_VALUE` | `-273` | 温度取得不可時の返却値 |
| `SIZE_BASE` | `1024` | 仮想ディスクサイズ換算基準 |
| `REDFISH_BASE` | `https://169.254.0.1` | Redfish接続先 |
| `REDFISH_CONFIG` | `/home/zabbix/.config/dell-redfish.conf` | Redfish用curl設定ファイル |

<a id="ipmi-cache"></a>

## 🗄️ IPMI・BMCキャッシュについて

`ipmitool -I open sensor`及びOMSAのBMC/iDRAC情報は連続取得時の負荷軽減のためキャッシュします。<br>
既定の保持時間は240秒です。<br>
実行UIDごとに以下の専用ディレクトリをスクリプトが必要時のみ自動作成します。<br>

| 実行ユーザー | キャッシュディレクトリ |
|---|---|
| root (Zabbixからsudoで実行する場合を含む) | `/run/dell_hw_monitor/` |
| root以外 | `/tmp/dell_hw_monitor_<UID>/` |

ディレクトリは実行UID所有・0700、キャッシュファイルは0600で生成します。<br>
既定のキャッシュ名は`ipmi_sensor.cache`、`omsa_bmc.cache`、`omsa_summary.cache`です。<br>
予測可能な一時ファイル名を使用せず、`mktemp`で生成したファイルを同じディレクトリ内で原子的に置換します。<br>
シンボリックリンク、複数ハードリンク、所有権や権限が不適切なキャッシュを採用しません。<br>
安全なディレクトリを用意できない場合はキャッシュを使わず直接取得します。<br>
従来の`/tmp`直下のキャッシュは自動削除・移行せず、新しい取得時に専用キャッシュを生成します。<br>
環境変数でキャッシュパスを明示指定する場合も、実行UID所有・0700の安全な親ディレクトリが必要です。<br>
同じroot UIDで実行する手動取得とZabbix取得はキャッシュを共有します。<br>

<a id="security"></a>

## 🔒 スクリプト内の安全対策と残る制約

- `zabbix`ユーザーがsudo経由で`--install-packages`及び`--create-redfish-conf`を呼び出した場合、管理操作を拒否します。
- 一時ファイル・キャッシュとRedfish設定処理を防御的に変更しました。
- この安全対策では既存のZabbix Agent設定、監視キー、XMLテンプレート、sudoers設定及び設置場所を変更していません。

実行スクリプトやその親ディレクトリがzabbixに書き換え可能な場合、スクリプト内の対策は回避され得ます。<br>
また、Redfish認証設定の配置を変更していないため、認証情報の保護や接続先の信頼境界に関する根本的な対策は別途必要です。<br>
これらの変更は多層防御の一部であり、root管理下の安全な実行経路を代替するものではありません。<br>

```shell
bash tests/omsa-security-compat-test.sh
```

<a id="changes-204"></a>

## 📝 v2.0.4での主な変更

- PowerEdge R260等のOMSA未導入環境で、iSM In-band SNMP Getによるシステムヘルス、ファン、RAM、物理・仮想ディスク及び温度の取得に対応しました。
- iSM接続状態の監視を追加しました。5分間隔の取得で直近2回連続して異常となった場合に警告し、未導入等の `Unsupported` は対象外とします。
- RedfishによるiDRAC管理ネットワーク・ライセンス取得を改善し、対応する構成でDIMM最大温度を補完できるようにしました。
- 無効・曖昧なPSUセンサーや未提供の消費電力・バッテリー情報を正常値として補完しないようにしました。従来の数値アイテムとの互換性は維持します。
- システムヘルスの取得間隔を24時間から5分へ短縮し、既存の `Application` タグを維持したまま共通タグ `template: dell-omsa` を追加しました。
- 物理ディスク状態の `Unknown` を故障判定対象から除外し、取得不明時の誤検知を防止します。故障予測や他の既存ハードウェアトリガーは維持します。
- 監視実行時の管理操作制限、キャッシュ及びRedfish認証設定の安全性を改善しました。root管理下への実行経路の移行は別途必要です。
- 旧世代のOMSA搭載機種を含む実機検証を行い、回帰テスト12種類・612件を確認しました。

既存の監視キー・UUID・Discovery及び配置方法との互換性を維持しています。監視スクリプトとUserParameterを更新してから、Zabbixの標準テンプレートを再インポートしてください。<br>
変更点の詳細及び過去のバージョン履歴は [CHANGELOG.md](CHANGELOG.md) を参照してください。

<a id="notes"></a>

## ⚠️ 注意点

- まず検証サーバーで手動実行してください。
- 既存OMSAサーバーではOMSAが第1優先です。
- OMSAが異常値を返した場合は、その値を採用します。
- Redfishは取れる環境だけ補助的に使います。
- iDRAC8以下ではRedfishでライセンス取得できない前提です。
- iDRAC9/10ではDell OEMの`DellLicenses`を優先し、旧APIの`DellLicenseCollection`にも対応します。
- iDRAC10はBasic認証だけを前提にしない方針ですが、現時点では実機未検証です。
- `Unsupported`は非対応や未導入を表す値です。トリガーの扱いは項目ごとに異なり、iSM接続状態では障害判定の対象外とします。
- `Unknown`や`Timeout`は監視上の注意対象にするか検討してください。
- `perccli`の物理ディスクIDは`32:0`のような`EID:Slt`形式になる場合があります。
- OMSAの物理ディスクID`0:1:0`とは表記が異なる為、取得元を切り替える場合はZabbix上で別アイテムとして再検出される可能性があります。

<a id="tips"></a>

## 💡 Tips

`omsa.sh`はOMSA実行ファイルを以下の順で自動選択します。

1. 環境変数`OMSABIN`の明示指定（最優先）
2. 実行可能な`/usr/local/sbin/omreport`（Ubuntu 26.04などのOMSA互換ライブラリ用ラッパー）
3. 従来の`/opt/dell/srvadmin/bin/omreport`（ラッパーが無い場合）

互換ラッパーがない従来のCentOS 7などでは、これまでのDell純正パスを利用します。`OMSABIN`を明示設定すれば選択を上書きできます。

```shell
OMSABIN=/usr/local/sbin/omreport /home/zabbix/.sh/omsa.sh --backend-status
```

`/usr/local/sbin/omreport`が存在しても実行不能なら従来パスへフォールバックします。ラッパーが実行可能でも、その実行に失敗した場合は自動で別パスへ切り替わらず、既存のOMSA失敗時フォールバック処理が働きます。
