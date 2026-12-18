# ChangeLog

## Unreleased

- iSMのサービス・iDRAC接続状態監視 (`ismstatus`、`--test-ism`) を追加しました。
- localhost限定のiSM In-band SNMP Get取得元を追加し、システム全体のヘルス、ファン一覧・状態・RPM、RAM一覧・状態に対応しました。明示設定がない場合は従来の取得元を維持します。
- SNMPのIndexではなく部品名と対応関係に基づきデータを取得します。既存のR260のファンIDを維持し、RAMはスロット名を使用します。
- `--test-ism-snmp` を追加し、`--source ramdiscovery` が取得元ではなくJSONを返していた不具合を修正しました。
- SNMPの応答解析、タイムアウト、異常値の保持、OMSA優先及び既存取得元へのフォールバックの回帰テストを追加しました。実機検証は継続中です。
- PowerEdge R260実機でシステム状態、ファン及びRAMのiSM-SNMPによる取得を確認しました。
- iSM-SNMPで物理ディスクのDiscovery・状態・故障予測、仮想ディスクのDiscovery・状態・RAID種類・容量を取得できるようにしました。物理ディスクの名称・FQDDの対応付け、仮想ディスクのFQDD、コントローラーのFQDDにより行Indexと実IDを分離します。
- `--test-ism-storage` によるPERCコントローラーの名称・Rollup・Componentヘルス確認を追加しました。
- 複数コントローラー、逆順・疎なIndex、部分応答、RAID状態値、故障予測、容量変換、既存OMSA/perccliとの互換性の回帰テストを追加しました。
- R260実機でストレージ監視に成功し、完全な電源断・再投入後もiSM・SNMPの設定及び取得が維持されることを確認しました。
- iSM-SNMPによる温度取得を追加し、既存のRedfish温度IDを維持しながら、同名のセンサーのSNMP値を優先するようにしました。0.1℃単位の変換、負の温度、取得エラーの処理を検証しました。
- RedfishのDIMM最大温度を追加し、センサーの状態・型・単位・有効な数値を確認して取得します。
- IPMIのPSU Discoveryを名称の部分一致から実際のPower Supply種別判定へ変更し、無効及び曖昧なセンサーを除外しました。R260実機で温度3件とPSUの空Discoveryを確認しました。

- Redfishの消費電力がnull、非数値、負数又は明示的に無効の場合はDiscoveryに追加しないようにしました。従来の電力IDと有効な0 W、OMSA優先を維持します。
- R260で消費電力及びバッテリーの空Discovery、CMOSのUnsupportedを確認しました。取得できない値を正常値として補完せず、既存の電力・バッテリー処理との互換性を回帰テストで確認しました。

- PowerEdge R260実機のZabbix Agent 7.0.32経由で17項目の取得を確認しました。非対応の消費電力・バッテリー等は空DiscoveryまたはUnsupportedを維持します。
- スクリプト内の安全対策として、監視アカウントからsudo経由の管理操作を拒否し、専用ディレクトリ・原子的置換によるキャッシュ保護、Redfish用curl設定の許可リスト及び認証設定の安全な書き込みを追加しました。
- 既存の監視キー・テンプレート・sudoers・配置方法は変更していません。スクリプトが監視ユーザーにより変更可能な配置に由来するリスクは残り、根本対策は未実施です。

- OMSA未導入環境でRedfishの管理ポートNIC.1からiDRACのIPv4、取得方式、サブネット、ゲートウェイ、MACを取得できるようにしました。IPMI over LAN等はAttributesの明示設定を取得し、USB NICのIPや不明な設定値は代用しません。
- 新旧Dell OEMライセンスAPIとLicenseDescriptionの文字列・配列に対応しました。無効・無関係なライセンスや不完全・曖昧な応答を除外し、OMSA優先及び従来のracadm補完を維持します。
- Redfish BMC取得とライセンス解析、OMSA互換、python3未導入時の回帰テストを追加しました。既存の監視キーとテンプレートは変更していません。

- R260実機でRedfishによるiDRAC管理ネットワーク情報及びライセンスの取得を確認しました。
- Zabbix 7.0日本語テンプレートのシステムヘルスの監視間隔を24時間から5分に短縮し、iSM接続状態 (`omsa.ismstatus`) を5分間隔で取得する文字列アイテムを追加しました。
- iSMの明示的な異常状態が直近2回連続した場合のみ警告するトリガーを追加しました。iSM未導入時のUnsupportedは障害判定から除外し、既存アイテムのUUID・監視キー・Discovery・その他のトリガーは維持します。
- テンプレートのXML構造、UserParameterとの整合性、iSMの正常・未導入・異常継続・復旧判定に関する回帰テストを追加しました。

- 障害判定の猶予は監視用アプリケーション自体の状態監視を対象とします。既存のハードウェア監視は従来の取得間隔・トリガー条件を維持し、iSMの5分間隔・2回連続異常判定とシステムヘルスの5分間隔取得は維持します。
- 最新データ・障害の絞り込み用に全通常アイテム・アイテムプロトタイプ・トリガー・トリガープロトタイプへ共通タグ `template: dell-omsa` を追加しました。従来の `Application` タグ、監視キー、UUID及びトリガー条件を維持し、回帰テストでタグ付与漏れを検出します。
- Dell EMC NX3240の基本取得及びOMSAが報告するAC入力喪失の検出を実機で確認しました。片側PSUのCriticalとシステムヘルスのFailureを保持し、AC復旧後に正常へ戻ることを模擬応答で確認する回帰テストを追加しました。
- 開発版の機種別実機検証範囲をREADMEに記載し、未検証項目と検証済み項目を区別しました。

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
