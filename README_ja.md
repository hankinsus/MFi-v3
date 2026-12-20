<div align="center">
  <img src="docs/icon.png" alt="Reloc Icon" width="96" height="96" />
  <h1>Reloc</h1>
  <p><strong>iPhone / iPad 向けオンデバイス仮想アクセサリ GPS</strong></p>
  <p>
    Reloc 1.0.8（build 28）· Swift と Objective-C · 日本語、英語、簡体字中国語、繁体字中国語、韓国語、アラビア語
  </p>
  <p>
    <a href="./README.md">中文</a> · <a href="./README_en.md">English</a> · <strong>日本語</strong> · <a href="./README_ar.md">العربية</a>
  </p>
  <p>
    <a href="#対応環境"><img src="https://img.shields.io/badge/Platform-iOS%20%7C%20iPadOS%2016.0%2B-0A84FF?style=flat-square" height="20" /></a>
    <a href="#ソースからビルド"><img src="https://img.shields.io/badge/Stack-Swift%20%7C%20ObjC-F05138?style=flat-square" height="20" /></a>
    <a href="#免責事項とライセンス"><img src="https://img.shields.io/badge/License-AGPL--3.0-red?style=flat-square" height="20" /></a>
  </p>
</div>

---

## 概要

**Reloc 1.0.8（build 28）** は、iPhone と iPad 向けのアクセサリ級位置情報アプリです。システムの `CoreAccessories` で端末内に仮想アクセサリと iAP2 エンドポイントを作り、利用者が読み込んだ資格情報で MFi-v3 認証を行い、NMEA-0183（`$GPGGA` / `$GPRMC`）を送ることで、iOS に外部 GPS アクセサリとして座標を渡します。

この文書は **v1.0.8** のソース（コミット `b0820aec718ca35395d4f125b8dac4dc451429f8`、`CFBundleShortVersionString = 1.0.8`、`CFBundleVersion = 25`）を説明します。Bundle ID は `dev.reloc.ios`、最低 OS は iOS / iPadOS 16.0 です。

リリースページの `Reloc-1.0.8.ipa` は実際には **build 28** です（4,145,042 バイト、SHA-256 `2378757069e54c0787a8d9703595e469155044ec27f72690e91be14a29cbdc58`）。この公開ソースの `CFBundleVersion` は 25 のままです。SideStore / AltStore ソース：`https://raw.githubusercontent.com/hankinsus/MFi-v3/main/source.json`（1.0.9 R69、1.0.9 R48 と 1.0.8 を含む）。

実行時の位置注入に物理アクセサリ、ペアリングファイル、PC は不要です。SideStore でのインストールは別手順で、端末の VPN スロットを使います。[SideStore でインストール](#sidestore-でインストール) を参照してください。

---

## セキュリティ：資格情報は利用者が保管する

公開ビルドの Reloc には MFi 証明書も秘密鍵も **含まれません**。

- リポジトリの `Reloc/Resources/MFi/` には `.gitkeep` だけがあります。
- `.gitignore` は `*.p7b`、`*.pk8`、`*.pem`、`*.p12`、`*.pfx`、`*.mobileprovision` などを除外します。
- GitHub Actions の `.github/workflows/unsigned-ipa.yml` は、チェックアウトにこれらのファイル名があればビルドを拒否し、IPA に含まれていれば失敗します。
- SideStore で入れたあと、Reloc の **設定 → アクセサリ認証情報** で自分の証明書と秘密鍵を読み込みます。読み込んだデータはこの端末のキーチェーン（`WhenUnlockedThisDeviceOnly`）に保存され、アプリは書き出しません。

`.p7b`、`.pk8`、`.pem`、`.p12`、`.mobileprovision` をリポジトリへコミットしたり、IPA に同梱したりしないでください。

---

## 1.0.8 に実際にある機能

このビルドの「地図」タブは **固定ピン** です。ルート描画、ジョイスティック移動、複数点 GPX ルートの読み込みは 1.0.8 の画面では提供されません。`reloc://route` はトラックを開始せずに戻ります。

| 項目 | 1.0.8（build 28）の動作 |
| :--- | :--- |
| **タブ** | フローティングバー：**地図**、**診断**、**設定** |
| **地図ピン** | 地図タップ、場所検索、地図リンクまたは「緯度, 経度」の貼り付け、WGS-84 / GCJ-02 の手入力。標高を空欄にすると地形標高を取得します。実 GPS との距離を表示し、15 km 超は遠距離更新の経路を使います。 |
| **地図ボタン** | 右側：**位置情報サービス**、**保存した場所**、**地図ソース**、コンパス（待機中は実位置、セッション中は仮想ピン）。 |
| **セッションボタン** | **位置情報を開始**、**この位置に更新**（セッション中に別ピンを選んだとき）、**位置を復元**。 |
| **地図** | 既定は Apple マップ（`MapKit`）。中国本土の GCJ-02 ↔ WGS-84 補正あり。API キー不要の **世界地図（Esri）**、**OpenStreetMap**、**衛星写真** も選べます。 |
| **資格情報** | 設定から PKCS#7 / X.509 証明書と、暗号化されていない P-256 秘密鍵を読み込みます。公開 IPA には含まれません。 |
| **更新ガイド** | システムの位置情報サービスを切り替えるあいだ PiP カウントダウンを表示します。自動は 15 km 以内が 3 秒、15 km 超が 6 秒から始まり、3 / 6 / 10 / 15 / 18 秒と伸びます。復元は 3 秒です。設定で 7 / 15 / 30 秒に固定できます。 |
| **Wi-Fi モード** | **自動** / **オン** / **オフ**。自動では、いま Wi-Fi に接続中で目標が 15 km 超のときだけショートカット **「飞行定位服务」**（機内モードのあと位置情報サービス）を使います。 |
| **バックグラウンド** | ネイティブの Core Location バックグラウンドモードです。維持のために無音音声は再生しません。画面ロック中の利用では位置情報を **常に** にしてください。 |
| **微小ゆらぎ** | Core Location がアクセサリロックを確認したあと、任意で ±0.6 m の静止ゆらぎ。既定はオンです。 |
| **保存した場所** | グループ、検索、編集。履歴は最大 30 件。JSON バックアップの書き出しとマージ読み込み。 |
| **GPX** | **1 点だけ** の GPX は地図ピンにできます。複数点のルートファイルは拒否されます。 |
| **診断** | **診断** タブにプロトコルイベントと、**1回読み取る** によるシステムの位置レポート。設定の **プロトコルログを記録** で記録のオン／オフ。 |
| **言語** | システムに合わせる、English、简体中文、繁體中文、日本語、한국어、العربية（RTL）。 |

---

## 対応環境

| 端末 / OS | 状態 | 備考 |
| :--- | :---: | :--- |
| iPhone · iOS 16.0+ | 対応 | 非脱獄端末 |
| iPad · iPadOS 16.0+ | 対応 | Wi-Fi / セルラー iPad |

仮想アクセサリ通信路には、有効な MFi-v3 証明書と対応する P-256 秘密鍵が必要です。インストール後に読み込んでください。

---

## SideStore でインストール

このソースから作った **未署名** の Reloc 1.0.8 IPA（ローカルパッケージ、または Actions 成果物 `Reloc-unsigned-ipa`）を、SideStore で署名して入れます。 [v1.0.8 リリース](https://github.com/hankinsus/MFi-v3/releases/tag/v1.0.8) から `Reloc-1.0.8.ipa`（build 28）を直接ダウンロードするか、SideStore にソース `https://raw.githubusercontent.com/hankinsus/MFi-v3/main/source.json` を追加することもできます。

1. **Shadowrocket をオフ** にします。Shadowrocket は SideStore が必要とする iOS の VPN スロットを占有します。
2. **LocalDevVPN をオン** にし、接続したままにします。
3. SideStore を開き、Reloc をインストールまたは更新します。
4. Reloc を開きます。使える証明書と鍵が入るまで、地図タブに資格情報の読み込み案内が出ます。
5. Reloc のインストール後、LocalDevVPN が再び必要になるのは SideStore が更新または再インストールするときだけです。Reloc 自身の位置セッションは LocalDevVPN を使いません。

SideStore が IPA の破損や Bundle ID 不一致を出したら、デスクトップブラウザやファイルアプリで完全なアーカイブを取り直してから読み込んでください。

---

## 資格情報の読み込み

1. **設定** を開きます。
2. **アクセサリ認証情報** で **証明書を選択** し、`.p7b` を選びます（`.p7c`、`.cer`、`.crt`、`.der`、PEM も可）。
3. **秘密鍵を選択** し、対応する暗号化なしの `.pk8` を選びます（暗号化なし PKCS#8 または SEC1 の PEM / `.key` も可）。
4. Reloc は鍵が P-256 でリーフ証明書と一致することを確認し、キーチェーンへ保存します。
5. **読み込んだ認証情報を削除** でキーチェーンのコピーを消します。

各ファイルは 16 KB 以下です。暗号化された秘密鍵は拒否されます。証明書と鍵は対で読み込んでください。

読み込みが終わるまで、**位置情報を開始** とショートカットは設定を開くよう案内します。

---

## 使い方

1. 位置情報を許可します。バックグラウンドでは Reloc を **常に** にし、**正確な位置情報** をオンにします。
2. 設定から補助ショートカット **「定位服务」** と **「飞行定位服务」** を一度ずつ追加します。名前はこの中国語タイトルのままにしてください。
3. **地図** で地点を選ぶ、検索する、高徳 / Apple マップ / Google マップのリンクまたは「緯度, 経度」を貼る、または座標を手入力します。
4. **位置情報を開始** をタップします。Reloc が仮想アクセサリを認証し、NMEA を送ります。
5. PiP ガイドに従い、システムの **位置情報サービス** をオフにし、カウントダウン後にオンへ戻します。近距離は **「定位服务」**、遠距離は **Wi-Fi モード** に応じて **「飞行定位服务」** を使うことがあります。
6. カードがアクセサリ GPS 有効（`isProducedByAccessory = true`）になってから他アプリへ切り替えます。**診断** タブの **1回読み取る** でシステムレポートを確認できます。
7. 終了時は **位置を復元** をタップします。復元は常に **「定位服务」** を開き、機内モード用ショートカットは使いません。

ハンドシェイクと ACK のログは、パケットが仮想アクセサリ通信路に届いたことだけを示します。地図の状態と診断のアクセサリフラグで確認してください。

### 遠距離（15 km 超）

iOS の `CLNmeaScreener` は、アクセサリ NMEA を周辺の Wi-Fi と基地局と照合します。約 15 km を超えるときは **設定 → Wi-Fi** で Wi-Fi を完全にオフにしてください（コントロールセンターは現在の接続を切るだけです）。屋内で機内モードを使い、設定上の Wi-Fi がオフのままか確認するのが最も安定します。オンラインのままにする場合、プロキシでは `gs-loc.apple.com` と `gs-loc-cn.apple.com` だけを拒否します。

---

## 遠距離戻し防止プロキシルール

プロキシを使うときは、この 2 つの位置検証ホストだけを拒否します。`ls.apple.com` をワイルドカード遮断すると、Apple マップのタイル、検索、ルートが止まります。

Reloc では **設定 → 遠距離戻し防止プロキシルール** を開きます。形式は Surge、Shadowrocket、Loon、Clash / Quantumult X です。

**Surge / Shadowrocket / Loon**

```ini
#!name=Reloc Anti-Snapback
#!desc=Block Apple Wi-Fi/Cell location verification domains (gs-loc) to stabilize long-distance virtual GPS without breaking Apple Maps.

[Rule]
DOMAIN,gs-loc.apple.com,REJECT
DOMAIN,gs-loc-cn.apple.com,REJECT
```

**Clash / Stash / Mihomo**

```yaml
rules:
  - DOMAIN,gs-loc.apple.com,REJECT
  - DOMAIN,gs-loc-cn.apple.com,REJECT
```

**Quantumult X**

```ini
[filter_local]
host, gs-loc.apple.com, reject
host, gs-loc-cn.apple.com, reject
```

SideStore のインストールまたは更新中は Shadowrocket をオフにしてください。その後、上記の `gs-loc` ルールを実際に使い、かつ LocalDevVPN が不要なときだけオンに戻します。

---

## ショートカットと URL スキーム

1.0.8 が登録する App ショートカット：

| ショートカット | 内容 |
| :--- | :--- |
| **仮想位置情報を開始** | 保存した場所を選び、ピンのセッションを開始します。ロックするまで更新ガイドを出し、位置情報サービスを開きます。 |
| **共有された場所から開始** | 高徳、Apple マップ、Google マップのリンク、または貼り付けた座標から開始します。 |
| **仮想位置情報を停止** | アプリ内の **位置を復元** と同じです。 |

**座標を指定して位置を開始** は App Intent です（緯度、経度、任意の標高、任意の GCJ-02）。ショートカットアプリで Reloc を検索して追加します。設定にも表示されます。

補助ショートカット（設定から追加。名前は変えないでください）：

| 名前 | 役割 |
| :--- | :--- |
| **定位服务** | 「プライバシーとセキュリティ → 位置情報サービス」を開きます。近距離の開始、地図の位置情報サービスボタン、すべての復元で使います。 |
| **飞行定位服务** | 機内モードをオンにしてから位置情報サービスを開きます。15 km 超で Wi-Fi モードが要求するときに使います。 |

URL スキーム：

- `reloc://start?lat=...&lon=...&alt=...&name=...&gcj02=0|1&refresh=0|1`
- `reloc://favorite?id=...&name=...&refresh=0|1`
- `reloc://stop?refresh=0|1`
- `reloc://refresh`

`reloc://route` は URL ホストとして残っていますが、1.0.8 はこれで保存済みルートを開始しません。

設定から `prefs:root=Privacy&path=LOCATION` をコピーし、独自の「URL を開く」アクションにも使えます。

---

## 設定画面

**位置情報オプション：** NMEA 間隔 1.0–10.0 秒（既定 2.0 秒）、セッション時間、中国本土 GCJ-02 補正、微小ゆらぎ、Wi-Fi モード、プロトコルログを記録、Dynamic Island 位置表示、PiP カウントダウン時間、遠距離戻し防止プロキシルール、バックグラウンド動作。

**ショートカット：** 開始 / 座標 / 停止の説明、**飞行定位服务** の追加、**定位服务** の追加、Apple ショートカットを開く、位置情報サービスのディープリンクをコピー。

**地図と外観：** 言語、外観、地図ソース、Apple マップのスタイル。

**アクセサリ認証情報：** 証明書を選択、秘密鍵を選択、読み込んだ認証情報を削除。

**バックアップと移行：** 保存した場所の JSON バックアップの書き出し / 読み込み（アーカイブ形式は保存済みルートも持てます）。読み込みはマージで、既存の場所は消しません。

---

## ソースからビルド

### 必要環境

- macOS と Xcode
- プロジェクトを再生成する場合は [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

`Reloc/Resources/MFi/` は空のままにしてください。インストール後に端末で資格情報を読み込みます。

リポジトリには `Reloc.xcodeproj` が含まれます。`project.yml` と `Reloc/Info.plist` のバージョンは 1.0.8（25）です。

```bash
xcodegen generate

xcodebuild build \
  -project Reloc.xcodeproj \
  -scheme Reloc \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO
```

未署名 IPA の作成：

```bash
rm -rf build/Payload && mkdir -p build/Payload
ditto build/DerivedData/Build/Products/Release-iphoneos/Reloc.app build/Payload/Reloc.app
(cd build && zip -qr Reloc.ipa Payload)
```

### GitHub Actions：未署名 IPA

ワークフロー：[`.github/workflows/unsigned-ipa.yml`](.github/workflows/unsigned-ipa.yml)

- 起動：`workflow_dispatch`、および `main` または `cursor/**` への push
- ランナー：`macos-15`、Xcode 16.4
- チェックアウトに資格情報のファイル名があれば拒否
- `Tests/LongJumpLogicTests.swift` と `Tests/MapLinkParserTests.swift` を実行
- 署名なしで `iphoneos` の Release をビルド
- `Payload/Reloc.app` を `Reloc.ipa` にまとめる
- IPA に `.p7b`、`.pk8`、`.pem`、`.p12`、`.pfx` があれば失敗
- 成果物 `Reloc-unsigned-ipa` をアップロード（90 日保持）

このワークフローは署名せず、MFi 鍵も含めません。成果物を上記の手順で SideStore に入れ、設定で資格情報を読み込んでください。

---

## よくある質問

<details>
<summary><strong>1. 位置情報を開始してもシステムの位置が変わらない</strong></summary>

NMEA が `locationd` に届いても、iOS がまだアクセサリソースを採用していないことがあります。PiP ガイドに従い、カウントダウンが終わるまで位置情報サービスをオフにしてからオンに戻します。地図カードのアクセサリ GPS 有効、または診断の `isProducedByAccessory = true` を確認してください。
</details>

<details>
<summary><strong>2. ハンドシェイク / ACK は成功したのに地図が動かない</strong></summary>

それらのログは仮想アクセサリ通信路がパケットを受けたことだけを示します。地図の状態と、診断の **1回読み取る** を見てください。
</details>

<details>
<summary><strong>3. 中国本土で Apple マップに高徳の表示が出る</strong></summary>

その地域ではネイティブの `MapKit` が高徳タイルを使います。WGS-84 タイルにするには、地図ソースを世界地図、OpenStreetMap、衛星写真へ切り替えてください。
</details>

<details>
<summary><strong>4. 15 km 超のピンが実位置へ戻る</strong></summary>

設定 → Wi-Fi で Wi-Fi を完全にオフにします。より強く固定するなら機内モードを使い、設定上の Wi-Fi がオフのままか確認します。端末自身の GNSS が外せる場合は、窓から離れた屋内にいてください。そのあと位置情報サービスの更新を行い、カウントダウンを最後まで待ちます。
</details>

<details>
<summary><strong>5. カウントダウンがいつも 7 秒ではないのはなぜか</strong></summary>

自動モードは 15 km 以内が 3 秒、15 km 超が 6 秒から始まり、再試行で最大 18 秒まで伸びます。復元は 3 秒です。設定で 7 / 15 / 30 秒に固定できます。遠距離のキャッシュは、最初の自動ステップより長くかかることがよくあります。
</details>

<details>
<summary><strong>6. バックグラウンドのセッションが途中で止まる</strong></summary>

仮想アクセサリは Reloc のプロセス内で動きます。Jetsam、低電力モード、位置情報が「常に」以外だと終了することがあります。正確な位置情報をオンにし、メモリを多く使う前面アプリを避け、中断したら Reloc を開き直して地図の再開バナーから続けてください。
</details>

<details>
<summary><strong>7. 位置情報を開始すると資格情報の読み込みを求められる</strong></summary>

公開の 1.0.8 ビルドは MFi フォルダが空です。SideStore で入れたあと、設定で自分の `.p7b` と `.pk8` を読み込んでください。
</details>

<details>
<summary><strong>8. Shadowrocket 接続中に SideStore で入れられない</strong></summary>

Shadowrocket をオフにし、LocalDevVPN をオンにしてから、SideStore で Reloc をインストールまたは更新します。どちらも VPN スロットが必要で、インストール中は共用できません。
</details>

<details>
<summary><strong>9. 位置情報サービスボタンが位置情報サービスのページではなくショートカットを開く</strong></summary>

iOS は Reloc に位置情報サービスのスイッチ操作を許可しません。設定から **「定位服务」** ショートカットを追加してください（名前は `定位服务` のまま）。そのあと地図ボタンと更新ガイドが実行できます。Reloc 自身は位置情報サービスを切り替えられません。
</details>

<details>
<summary><strong>10. 青い位置情報インジケータを隠すには</strong></summary>

位置情報を **常に** にし、Reloc の設定で Dynamic Island 位置表示をオフにします。「この App の使用中」のあいだはインジケータが残ります。
</details>

<details>
<summary><strong>11. 「App のバックグラウンド更新」がない</strong></summary>

Reloc はバックグラウンド位置情報モードを使います（`UIBackgroundModes` は `location`、PiP ガイド用に `audio`）。位置情報を常にしておけば足ります。
</details>

<details>
<summary><strong>12. 複数点の GPX を入れても意味がない</strong></summary>

1.0.8 は 1 点の GPX を地図ピンとして受け取ります。ルート GPX は、ルートファイルはもう読み込まないというメッセージで拒否されます。
</details>

<details>
<summary><strong>13. iOS 15 に対応しているか</strong></summary>

デプロイ対象は iOS / iPadOS 16.0 です。
</details>

<details>
<summary><strong>14. Issue が修正なしで閉じられた</strong></summary>

Reloc はアクセサリプロトコルの研究、開発、通常のテスト向けです。打刻、出席、規則回避の依頼は閉じます。不具合報告には端末モデル、iOS バージョン、プロトコルログを付けてください。
</details>

---

## 免責事項とライセンス

本プロジェクトは、アクセサリ位置情報プロトコルの研究、アプリのデバッグ、自動テストのためのものです。居住地の法令と、併用するアプリの利用規約は利用者の責任です。

**GNU Affero General Public License v3.0 (`AGPL-3.0-only`)** で公開しています。全文は [LICENSE](./LICENSE) を参照してください。改変版を配布するかネットワークサービスとして提供する場合は、対応するソースを AGPL-3.0 で公開する必要があります。
