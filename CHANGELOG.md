# ChangeLog

## 2.0.4 - 2026年12月18日(金)

Dell PowerEdge 60系 (R260) 等のOMSA未導入環境に対応するため、iSM In-band SNMP Get及びRedfishの取得経路を拡張しました。既存のOMSA監視環境との互換性を維持しながら、Zabbixテンプレート及び監視スクリプトを改善しています。

### iSM及びiSM In-band SNMP Getへの対応

- iSMサービス・iDRAC接続状態の取得 (`ismstatus`、`--test-ism`) を追加しました。
- localhost限定のiSM In-band SNMP Get取得元を追加し、システム全体のヘルス、ファン一覧・状態・RPM、RAM一覧・状態、物理ディスク一覧・状態・故障予測、仮想ディスク一覧・状態・RAID種類・容量、温度一覧・温度を取得できるようにしました。専用設定がない環境は従来の取得経路を維持します。
- SNMPの行Indexではなく部品名、スロット、FQDD及び対応関係に基づいて識別し、R260の既存ファンIDやRedfish温度IDとの互換性を維持します。物理・仮想ディスクのIDとコントローラーIDをSNMPの行Indexから分離しました。
- `--test-ism-snmp` と `--test-ism-storage` を追加し、取得元の確認及びPERCコントローラーの名称・Rollup・Componentヘルスの手動診断に対応しました。
- `--source ramdiscovery` が取得元ではなくJSONを返していた不具合を修正しました。
- SNMP応答の解析、タイムアウト、複数・疎なIndex、部分応答、RAID状態値、容量換算、温度の0.1℃単位換算及び異常値の保持を改善しました。OMSA及び既存取得元へのフォールバックを維持します。

### Redfish及びハードウェア情報の取得改善

- 管理ポートNIC.1からiDRACのIPv4、取得方式、サブネット、ゲートウェイ及びMACアドレスを取得できるようにしました。IPMI over LAN等はAttributesの明示設定を使用し、USB NICのIPや不明な設定値を代用しません。
- 新旧Dell OEMライセンスAPI (`DellLicenses` / `DellLicenseCollection`) とLicenseDescriptionの文字列・配列に対応しました。無効なライセンスや不完全・曖昧な応答を除外し、OMSA優先及び従来のracadmによる補完を維持します。
- Redfishの専用センサーからDIMM最大温度を補完できるようにしました。センサーの状態・型・単位・数値を検証し、重複を回避します。
- IPMIのPSU Discoveryを名前の部分一致からPower Supply種別の確認へ変更し、無効・曖昧なセンサーを除外しました。
- Redfishの消費電力がnull、非数値、負数又は明示的に無効な場合はDiscoveryから除外します。実測値として返る0 Wや従来の電力IDは維持します。
- 未提供の電力・バッテリー・CMOS等を正常値として補完せず、空Discoveryや `Unsupported` 等の既存返却形式を維持します。片系PSUのAC入力喪失など、取得元が報告した異常値を正常値へ置き換えません。

### Zabbixテンプレートと通知の改善

- Zabbix 7.0日本語テンプレートに `omsa.ismstatus` の文字列アイテムを追加し、5分間隔で取得します。
- iSMのNotRunning、Limited、Disconnected、Timeout、Unknownが直近2回連続した場合のみ警告するトリガーを追加しました。iSM未導入等の `Unsupported` は障害判定から除外します。判定猶予はiSM監視に限定し、既存のハードウェア監視を遅延させません。
- システムヘルス (`omsa.status`) の取得間隔を24時間から5分へ短縮しました。
- 最新データ及び障害の絞り込み用として、通常アイテム、アイテムプロトタイプ、トリガー、トリガープロトタイプに共通タグ `template: dell-omsa` を追加しました。従来の `Application` タグも維持します。
- 物理ディスク状態が `Unknown` を返す場合の誤検知を防止するため、本番運用で使用していた判定条件 (`Unknown|Online|Ready`) を標準テンプレートへ取り込みました。故障予測及びその他の既存ハードウェアトリガーは維持します。
- 既存アイテムの監視キー、UUID、Discovery、配置方法及びsudoers設定は維持しています。

### 安全性及び運用性の改善

- 監視アカウントからsudo経由で `--install-packages` と `--create-redfish-conf` を実行できないようにしました。
- 専用ディレクトリへのキャッシュ保存、原子的置換、Redfish用curl設定の許可リスト及び認証設定の安全な書き込みなど、スクリプト内の防御的な対策を追加しました。
- 既存の監視ユーザーがスクリプトを変更可能な配置に由来するリスクは残ります。root管理下の実行経路への移行は別途必要です。
- READMEの導入手順、iSM-SNMPの利用条件・取得範囲・未検証事項、既存監視との互換性及びテンプレート更新手順を整理しました。

### テスト・実機検証

- PowerEdge R260 (Ubuntu 26.04.1) でiSM-SNMP・Redfishによる主要な監視値を確認しました。PERC H355、物理ディスク2件、仮想ディスク1件 (RAID-1)、温度3件、ファン・RAM等を確認し、完全な電源断・再投入後もiSM・SNMP設定及び取得が維持されることを検証しました。
- R260のZabbix Agent 7.0.32経由で17項目の取得を確認し、テンプレート更新後も主要な監視データと共通タグによる絞り込みを確認しました。
- PowerEdge R540、R530、R720xdで既存OMSAとのDiscovery及び個別監視値の互換性を比較し、本番Agent経由のモデル・ヘルス・iSM接続状態を確認しました。
- Dell EMC NX3240でモデル・ヘルス・iSM接続状態及び片系PSUのAC入力喪失時の状態判定を確認しました。R630では既存スクリプトと更新後テンプレートの互換性を確認しました。
- 追加のR730、R740xd2、T320、T620、T630等で、既存監視と分離した環境による基本情報・ヘルス・iSM接続状態の取得を確認しました。検証範囲は機種ごとに異なり、全機種・全項目での対応を保証するものではありません。
- SNMP、温度・電力・バッテリー、Redfish BMC、既存OMSA、iSM状態、テンプレート互換性、安全性等のローカル回帰テスト12種類・612件に成功しました。
- スクリプトの表示バージョンを `2.0.4` に更新しました。

## 2.0.3 - 2026年10月19日(月)

2026年7月30日頃に実装したOMSA 11.0/11.1対応の改修と、その後の互換性修正・不具合修正を本バージョンにまとめています。

### OMSA 11.0 / 11.1の互換性向上

- OMSA 11.0.0.0と11.1.0.0の出力差に対応するため、ファン、温度、電力、PSU、RAM、物理ディスク、仮想ディスクの解析を、固定列ではなく可能な限り`項目名 : 値`に基づく方式へ変更しました。
- ファンRPMは`2380 RPM` / `2380RPM`、温度は`24.0 C` / `24.0C`、消費電力は`539 W` / `539W`の両形式から数値を抽出できるようにしました。
- 物理ディスクと仮想ディスクの状態、RAIDレイアウト、サイズ等の解析を改善しました。仮想ディスクサイズは`(xxxxx bytes)`がある場合はその数値を優先し、なければ単位付きサイズから換算します。
- BMC/iDRAC情報の取得では、`omreport chassis remoteaccess`と従来の`omreport chassis bmc`を利用可能な範囲で併用します。
- `--test-omsa`でOMSAバージョンを取得できる場合、結果に表示するようにしました。

### iDRACとOMSA実行パスの改善

- 環境変数`OMSABIN`による明示指定を最優先し、実行可能な`/usr/local/sbin/omreport`互換ラッパーがあれば使用します。存在しない場合は従来の`/opt/dell/srvadmin/bin/omreport`へフォールバックします。
- OMSA 11.1.0.0などで`chassis remoteaccess`と`chassis bmc`からiDRACのIPv4情報を取得できない場合、`omreport system summary`の`Remote Access Controller Information`節からIPv4アドレス、サブネット、ゲートウェイを補完します。
- 管理コントローラー以外のNICのIPアドレスを誤って取得しないよう解析対象を限定し、情報取得時の負荷を抑えるため短時間キャッシュを追加しました。

### 物理ディスク監視の不具合修正

- OMSAの物理ディスクID（例: `0:1:0`）に含まれるコロンが解析処理で失われ、Discoveryが重複したり、物理ディスク状態が`Unknown`になったりする不具合を修正しました。
- `ExtractOmreportField` / `ExtractOmreportFields`が項目名の区切り文字だけを除去し、値の内部にあるコロンを保持するようにしました。
- 従来のperccli形式の物理ディスクID（例: `32:0`）と、既存のZabbix監視キー・テンプレートは維持しています。

### テスト・検証

- OMSA 11.0.0.0および11.1.0.0の実機環境で、OMSA認識、物理ディスクDiscovery、代表的な物理ディスク状態・予測故障取得を確認しました。
- OMSA 11.0.0.0の環境では仮想ディスク・ファンのDiscovery、11.1.0.0の環境ではiDRAC管理IPv4の取得を確認しました。
- ファン・温度・電力・仮想ディスク解析、OMSA実行パス選択、iDRAC IPv4取得、物理ディスクID解析について回帰テストを追加・実施しました。
- ディスクがOMSAの認識対象から外れた場合でも、既存の仮想ディスク冗長性低下の監視とトリガーによる障害通知が動作することを確認しました。
- GitHub管理用の`.gitignore`を追加し、秘密鍵、認証情報、ログ、一時ファイル、配布成果物等をGit管理対象から除外しました。

## 2.0.2 - 2026年6月9日(火)

参照: [GitHub Release v2.0.2](https://github.com/Osamix2000/zabbix-dell-omsa/releases/tag/v2.0.2)

- `sudoers.d/zabbix-omsa`を追加し、`/etc/sudoers`本体を直接変更せずにZabbix用のsudo実行権限を管理できるようにしました。
- 従来sudo環境では、対象スクリプトのsudo成功ログとPAMセッションログを抑制できる設定を追加しました。
- Ubuntu 26.04などのsudo-rs環境向けに`sudoers.d/zabbix-omsa.sudo-rs`を追加しました。sudo-rs向けは実行許可のみを扱い、ログ抑制は行いません。
- sudoers.dの設定方法とsudo-rsの注意事項をREADMEに追加しました。
- `SCRIPT_VERSION`を`2.0.2`に更新しました。監視ロジックは変更していません。

## 2.0.1 - 2026年5月25日(月)

参照: [GitHub Release v2.0.1](https://github.com/Osamix2000/zabbix-dell-omsa/releases/tag/v2.0.1)

- CPU温度と消費電力が適切に取得できなくなっていた不具合を修正しました。

## 2.0.0 - 2026年5月22日(金)

参照: [GitHub Release v2.0.0](https://github.com/Osamix2000/zabbix-dell-omsa/releases/tag/v2.0.0)

- OMSA専用の監視スクリプトから、OMSAを最優先としつつ`dmidecode`、`ipmitool -I open`、`perccli`、Redfish、`racadm`で取得情報を補える構成へ変更しました。
- 既存の`omsa.*`キーおよびZabbixテンプレートとの互換性を維持しました。
- 手動確認オプション、日本語ヘルプ、パッケージ導入支援、Redfish認証設定ファイル作成、IPMI/BMCキャッシュとコマンド実行タイムアウトを追加しました。
- Zabbix数値アイテムの取得不可時の値を整理し、物理ディスク状態の表記・仮想ディスクサイズ換算の扱いを改善しました。

## 1.0.2 - 2026年5月22日(金)

参照: [GitHub Release v1.0.2](https://github.com/Osamix2000/zabbix-dell-omsa/releases/tag/v1.0.2)

- 変更内容の詳細は公開リリースノートに記載されていません。
