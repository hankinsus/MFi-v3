<div align="center">
  <img src="docs/icon.png" alt="Reloc Icon" width="96" height="96" />
  <h1>Reloc</h1>
  <p><strong>iPhone・iPad 向けオンデバイス仮想アクセサリ位置情報シミュレーター</strong></p>
  <p>
    Swift・Objective-C 製 · 6言語対応（日本語・英語・簡体字中国語・繁体字中国語・韓国語・アラビア語） · オンデバイス仮想アクセサリによるアクセサリ級 GPS 注入
  </p>
  <p>
    <a href="./README.md">中文</a> · <a href="./README_en.md">English</a> · <strong>日本語</strong> · <a href="./README_ar.md">العربية</a>
  </p>
  <p>
    <a href="#対応環境"><img src="https://img.shields.io/badge/Platform-iOS%20%7C%20iPadOS%2016.0%2B-0A84FF?style=flat-square" height="20" /></a>
    <a href="#main-のソースバージョン"><img src="https://img.shields.io/badge/main-1.0.7%20(8)-0A84FF?style=flat-square" height="20" /></a>
    <a href="#ソースからビルド"><img src="https://img.shields.io/badge/Stack-Swift%20%7C%20ObjC-F05138?style=flat-square" height="20" /></a>
    <a href="#免責事項とライセンス"><img src="https://img.shields.io/badge/License-AGPL--3.0-red?style=flat-square" height="20" /></a>
  </p>
</div>

---

## 概要

**Reloc** は、iPhone および iPad 本体で動作するアクセサリ級の位置情報シミュレーションアプリです。システムの `CoreAccessories` を通じてデバイス内に仮想アクセサリ接続と iAP2 エンドポイントを構築し、iAP2 リンク同期・MFi-v3 認証・NMEA-0183（`$GPGGA` / `$GPRMC`）ストリーム送信を行い、iOS に標準外部 GPS アクセサリとして座標を渡します。

**物理アクセサリ、PC、ペアリングファイル、ループバックプロキシ／VPN、Wi-Fi は不要**です。モバイルデータ通信でも単体で動作します。

`main` の公開ソースには MFi 証明書も秘密鍵も含まれていません。SideStore（または他のサイドロード署名ツール）でインストールしたあと、Reloc の **「設定」** から自分の認証情報をインポートしてください。

> **プロジェクト状況**：主要機能の開発はほぼ完了しており、以降は必要な不具合修正と互換性メンテナンスに限定します。

---

## `main` のソースバージョン

この文書はリポジトリの **`main` ブランチ** を説明します。バージョンは `main` のソースから直接確認しています。

| 項目 | `main` の値 |
| :--- | :--- |
| 表示名 | `Reloc` |
| Bundle ID | `dev.reloc.ios` |
| `CFBundleShortVersionString` | **`1.0.7`**（`Reloc/Info.plist` および `project.yml`） |
| `CFBundleVersion` | **`8`** |
| 最低 OS | iOS / iPadOS **16.0** |
| 下部タブ | **位置情報** / **設定** / **診断** |
| 位置モード | **固定** / **ルート** / **ジョイスティック** |
| GitHub Actions | `main` には**ありません**。XcodeGen と `xcodebuild` でローカルビルドします。 |

GitHub Release の **v1.0.8** タグは、現在の `main` 先端より後のコミットを指しており、いまの `main` そのものではありません。この文書は `main` のみを対象とします。未マージの後続ブランチにだけある機能は記載しません。

---

## 主な機能

| モジュール | 機能詳細 |
| :--- | :--- |
| **アクセサリ認証情報** | 公開ビルドの `Reloc/Resources/MFi/` には `.gitkeep` だけがあります。インストール後、**「設定 → アクセサリ認証情報」** から PKCS#7 / X.509 証明書と、暗号化されていない P-256 秘密鍵をインポートします。内容は端末のキーチェーン（`WhenUnlockedThisDeviceOnly`）に保存され、私的な再ビルドに同梱された認証情報より優先されます。 |
| **固定位置** | 地図タップ、表示範囲内の検索候補（Apple `MKLocalSearch` + OpenStreetMap Nominatim）、WGS-84 / GCJ-02 座標と標高の手入力、地形標高の自動取得、逆ジオコーディング、実位置との距離表示と 15 km 超の警告、実行中のターゲット更新。 |
| **ルートシミュレーション** | **道路ルート**、**手描きルート**、**GPX インポート／エクスポート**（GPX 1.0/1.1）。途中地点からの開始、歩行／ランニング／自転車／車、ペース（min/km）、自然な速度変動とカーブ減速、任意の短い停止、単発／往復／ループ、目標距離・周回数での自動停止。 |
| **仮想ジョイスティック** | **360° フローティングジョイスティック**。4段階速度と連続調整（0.5–25 m/s）、方位ロック自動クルーズ。 |
| **マルチマップ・座標補正** | デフォルトは **Apple マップ（MapKit）**。中国本土向け GCJ-02 ↔ WGS-84 補正あり。API キー不要の WGS-84 タイル（Esri 世界地図 / OpenStreetMap / 衛星写真）。±0.6 m の微小ゆらぎ、Dynamic Island 表示の切替。 |
| **ローカル直結・戻し防止** | 切断時の指数バックオフ再接続。**位置情報サービスをワンタップ更新**（PiP：自動 7秒/18秒、または 7/15/30秒）。Surge / Shadowrocket / Loon / Clash 向け戻し防止ルール（`gs-loc` のみ遮断）。実位置から約 15 km を超えると **遠距離テレポート** のチェックリストを表示。 |
| **バックグラウンド維持** | ネイティブ位置情報バックグラウンドモード（`UIBackgroundModes: location`）。無音音声による維持は使いません。PiP 案内が AVKit を使うため、`audio` も宣言されています。 |
| **ショートカット** | 4つの App Intent：**仮想位置情報を開始**、**保存済みルートを開始**、**座標を指定して位置を開始**、**仮想位置情報を停止**。ギャラリー提案は開始・ルート開始・停止の3つです。URL スキーム：`reloc://start`、`reloc://route`、`reloc://favorite`、`reloc://stop`、`reloc://refresh`。 |
| **データ・診断** | お気に入りのグループ、検索、編集。JSON 一括バックアップ。6言語＋システム追従（アラビア語 RTL）。**診断** タブの `CoreLocation` 実測とプロトコルログ。 |

---

## 他の位置情報ツールとの違い

| 比較項目 | Reloc（オンデバイス仮想アクセサリ） | MitM 版 Wloc | RoamControl |
| :--- | :--- | :--- | :--- |
| **基本原理** | `CoreAccessories` で仮想アクセサリと iAP2 を作り、MFi-v3 認証後に NMEA-0183 を送る | プロキシまたは Packet Tunnel で `gs-loc` を HTTPS 復号し、Wi-Fi／基地局座標を書き換える | `LocalDevVPN` とペアリングで開発者向け位置シミュレーションを使う |
| **前提環境** | 署名インストール後、**設定で自分の MFi-v3 認証情報をインポート**。PC・ペアリング・VPN・CA 証明書は不要。 | プロキシアプリと、自己署名ルート CA のインストールおよび完全な信頼が必要 | `LocalDevVPN` とデバイスペアリングが必要 |
| **VPN スロット** | アクセサリ通信路自体は占有しない。15 km 以内はプロキシ不要。 | 占有する | 占有する |
| **`CoreLocation` 識別** | `isProducedByAccessory = true`<br>`isSimulatedBySoftware = false` | 通常のネットワーク測位 | `isSimulatedBySoftware = true` |
| **トラストアセット `1014`** | 影響なし | `1014` では動作不可 | 影響なし |
| **主な制約** | サイドロードと、利用者自身による MFi 認証情報のインポートが必要。15 km 超は `CLNmeaScreener` の対象。バックグラウンドは Jetsam の対象。 | `1014` で MitM が無効。新しい iOS ではキャッシュが残りやすい。 | ペアリングとトンネルの維持が必要 |

---

## 対応環境

| デバイス / OS | 対応状況 | 備考 |
| :--- | :---: | :--- |
| **iPhone · iOS 16.0+** | 対応 | デプロイメントターゲットは iOS 16.0。iPhone と iPad を対象にしています。 |
| **iPad · iPadOS 16.0+** | 対応 | Wi-Fi / Cellular モデル。iPad は上下逆の縦向きにも対応。 |

仮想アクセサリ通信路の認証には有効な **MFi-v3** 認証情報が必要です。インストール後にインポートしてください。

---

## SideStore でのインストールと認証情報のインポート

`main` の公開ソースに `certificate.p7b`、`identity.pk8`、`.pem`、`.p12`、`.mobileprovision` はありません。`Reloc/Resources/MFi/` は `.gitkeep` のみです。これらのファイルは `.gitignore` 対象であり、リポジトリへコミットしてはいけません。

1. 下記 **[ソースからビルド](#ソースからビルド)** で未署名 IPA を作るか、自分で用意したビルドを使います。
2. **SideStore**（または他のサイドロード署名ツール）で署名してインストールします。Bundle ID は `dev.reloc.ios`、表示名は `Reloc` です。
3. Reloc を開きます。認証情報がない場合、位置情報タブに **「アクセサリ認証情報をインポート」** が出ます。**「設定を開く」** を押すか、下部の **「設定」** を開きます。先頭セクションが **「アクセサリ認証情報」** です。
4. 次のいずれかで証明書と対応する秘密鍵を入れます。
   - **証明書を選択** のあと **秘密鍵を選択**
   - **Zip または PEM をインポート**
   - **PEM を貼り付け**
5. Reloc は、非 CA の P-256 リーフ証明書があること、秘密鍵が暗号化されていない P-256（PKCS#8 または SEC1。スカラーのみの 67 バイト compact PKCS#8 を含む）であること、鍵が証明書の公開鍵と一致することを確認します。暗号化された秘密鍵は拒否されます。
6. 成功するとソースが **「このデバイスでインポート済み」** になり、サブジェクト、シリアル、UTC 有効期間が表示されます。証明書と鍵はこの端末のキーチェーンに留まり、アプリはエクスポートしません。
7. 認証情報が使える状態になってから位置情報を開始します。署名器が準備できていないとき、ショートカットも開始を拒否します。

証明書は `.p7b` / `.p7c` / `.cer` / `.crt` / `.der` / PEM を受け付けます。秘密鍵は暗号化されていない `.pk8` / `.key` / PEM です。証明書または鍵は各 16 KB 以下、zip は 64 KB 以下です。

**「インポートした認証情報を削除」** はキーチェーン上のコピーを消します。同梱ファイルがある私的ビルドでは、同梱側へ戻ります。公開の `main` には同梱認証情報がないため、削除後は再インポートするまで署名できません。

証明書と秘密鍵は自分で管理してください。Issue、Pull Request、リポジトリに貼らないでください。

---

## 使い方

1. 上記のとおり MFi 認証情報をインポートし、位置情報の許可を与えます。バックグラウンド利用では **「常に」** を推奨します。
2. **「位置情報」** タブで **固定** / **ルート** / **ジョイスティック** を選びます。
3. 固定モードでは地図タップ、検索、または WGS-84 / GCJ-02 の手入力で地点を決め、**「位置情報を開始」** をタップします。
4. 実位置から約 15 km を超える場合、開始前に **「遠距離テレポート」** チェックリストが出ます。手順に従ってから続行します。
5. システムの位置が切り替わらないときは **「位置情報サービスをワンタップ更新（PiPガイド）」** を使い、案内どおり「位置情報サービス」をオフにし、カウントダウン後にオンへ戻します。
6. ホームの有効表示、または **「診断」** タブの `isProducedByAccessory = true` で採用を確認します。ハンドシェイクと ACK は、仮想アクセサリへ届いたことだけを示します。
7. 実行中は地図を動かして **「この位置に更新」** できます。終了時は **「停止して復元」** を使います。

> **遠距離（>15 km）**：15 km 以内は Wi-Fi とモバイル通信をオンにしたまま動作します。約 15 km を超えると、iOS の `CLNmeaScreener` が周辺 Wi-Fi と基地局で NMEA を照合します。**「設定 → Wi-Fi」** で Wi-Fi を完全にオフにし（コントロールセンターだけではスキャンが残ります）、窓から離れた室内に留まり、必要なら位置情報サービスを更新し、下記の戻し防止ルールも使えます。

---

## 遠距離テレポートのチェックリスト

固定・ルート・ジョイスティックの開始、または位置の更新で、ターゲットが実位置から約 15 km を超えると **「遠距離テレポート」** が表示されます。15 km 超の警告バーにあるチェックリストからも開けます。実位置へ引き戻された場合は **引き戻し** の案内が出て、ターゲットを再送します。

1. **「設定 → Wi-Fi」** で Wi-Fi を完全にオフにする。
2. 最も安定させるなら機内モードをオンにし、設定上の Wi-Fi がオフのままか確認する。
3. 窓から離れた室内に留まる。
4. 引き戻されたら位置情報サービスの更新を使い、カウントダウン終了までオフのままにする。
5. オンラインを保つ場合は、プロキシで `gs-loc.apple.com` と `gs-loc-cn.apple.com` だけを拒否する。

Wi-Fi をオフにして続行するか、**それでも続行** を選べます。NMEA の文言を変えても、進行中の Wi-Fi スキャンは上書きできません。

遠距離ジャンプでは、有効な測位フレームを維持し、スクリーニング半径を出るときに iAP2 セッションを張り直し、目的地でコールドスタート相当の衛星数／HDOP ランプを送ります。

---

## 遠距離戻し防止プロキシルール

実位置から **15 km 以上** 離れた座標では、`locationd` が `gs-loc.apple.com` と `gs-loc-cn.apple.com` を照会します。この2ドメインだけを `REJECT` すると、通信を保ったまま遠距離の安定性を上げられます。アプリ内の **「設定 → 遠距離戻し防止プロキシルール」**、警告バー、チェックリストからコピーまたは書き出しできます。`main` の書き出し形式は Surge、Shadowrocket、Loon、Clash です。

**Surge（`.sgmodule`）/ Shadowrocket（`.module`）/ Loon（`.plugin`）**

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

**Quantumult X**（手動追加。`main` のアプリ内書き出しは Surge / Shadowrocket / Loon / Clash）

```ini
[filter_local]
host, gs-loc.apple.com, reject
host, gs-loc-cn.apple.com, reject
```

遮断するのは `gs-loc.apple.com` と `gs-loc-cn.apple.com` だけにしてください。`ls.apple.com` を広く遮断すると Apple マップ、検索、ルート案内が止まります。ルール有効化後、一度ワンタップ更新を実行してください。プロキシが `locationd` の通信を実際に捕捉している場合にだけ効果があります。端末内キャッシュや本体 GNSS による引き戻しは残ります。

---

## ショートカット

開始系 Intent には、インポート済み（または私的ビルドに同梱された）MFi 認証情報と位置情報の許可が必要です。

| アクション名 | 機能説明 |
| :--- | :--- |
| **仮想位置情報を開始** | お気に入りを選んで仮想 GPS を開始。任意で PiP 案内と位置情報サービスへの移動。`prefs:root=Privacy&path=LOCATION` を返します。 |
| **保存済みルートを開始** | 保存済みルートを読み込んで開始。PiP 案内と設定遷移は任意。 |
| **座標を指定して位置を開始** | 緯度・経度、任意の標高と地名、GCJ-02 フラグを渡します。ショートカット編集画面の Reloc アクションとして追加できます。 |
| **仮想位置情報を停止** | 仮想アクセサリを切断し、任意で復元用 PiP と位置情報サービス画面を開きます。 |

`RelocAppShortcuts` は現在、**仮想位置情報を開始**、**保存済みルートを開始**、**仮想位置情報を停止** のフレーズを登録しています。**「設定 → ショートカット」** には4つすべてが並び、ショートカット App を開いたり、位置情報サービスのディープリンクをコピーしたりできます。

| URL | 動作 |
| :--- | :--- |
| `reloc://start?lat=...&lon=...&alt=...&name=...&gcj02=0\|1&refresh=0\|1` | 指定座標で固定位置を開始 |
| `reloc://favorite?id=...&name=...&refresh=0\|1` | 保存済み地点を開始 |
| `reloc://route?id=...&name=...&speed=...&refresh=0\|1` | 保存済みルートを開始 |
| `reloc://stop?refresh=0\|1` | 停止して復元 |
| `reloc://refresh` | 位置情報サービスの更新案内を表示 |

位置情報の許可は **「常に」** を推奨します。

---

## ソースからビルド

### 必要環境

- macOS および Xcode 15 以降（`project.yml` の `xcodeVersion` は `"15.0"`）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

`main` に `.github/workflows` の未署名 IPA ジョブはありません。

### 1. 認証情報をリポジトリに入れない

次を含む MFi 認証情報や署名ファイルをコミットしないでください。

- `.p7b`、`.pk8`、`.pem`、`.p12`、`.pfx`、`.key`、`.cer`、`.crt`、`.der`
- `.mobileprovision`、`.provisionprofile`

`.gitignore` は `Reloc/Resources/MFi/*`（`.gitkeep` を除く）とこれらの拡張子を除外します。

公開ビルドはコンパイル時に認証情報を必要としません。SideStore で入れたあと、利用者がインポートします。

私的な再ビルドでは、ビルドマシン上にだけ `Reloc/Resources/MFi/certificate.p7b` と `identity.pk8` を置けます。キーチェーンのインポートは同梱ファイルより優先されます。

### 2. プロジェクト生成とビルド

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

### 3. 未署名 IPA のパッケージ化

```bash
rm -rf build/Payload && mkdir -p build/Payload
ditto build/DerivedData/Build/Products/Release-iphoneos/Reloc.app build/Payload/Reloc.app
(cd build && zip -qr Reloc.ipa Payload)
```

IPA に `certificate.p7b` や `identity.pk8` が入っていないことを確認し、SideStore または自分の署名で `build/Reloc.ipa` を署名します。インストール後、設定から認証情報をインポートします。

UIKit を必要としないロジックテスト：

```bash
swiftc -parse-as-library -o /tmp/mfi-credential-tests \
  Tests/MFiCredentialLogicTests.swift Reloc/Core/Swift/MFiCredentialLogic.swift
/tmp/mfi-credential-tests

swiftc -parse-as-library -o /tmp/long-jump-tests \
  Tests/LongJumpLogicTests.swift Reloc/Core/Swift/LongJumpPlanner.swift
/tmp/long-jump-tests
```

---

## `main` の設定画面

1. **アクセサリ認証情報**
2. **位置情報オプション** — NMEA 間隔（1.0–10.0 秒、0.5 刻み）、セッション時間、GCJ-02、微小ゆらぎ、Dynamic Island、PiP カウントダウン（自動 7秒/18秒、7/15/30秒）、戻し防止ルール、バックグラウンド案内
3. **ショートカット**
4. **マップと外観** — 言語（システム、English、简体中文、繁體中文、日本語、한국어、العربية）、外観、地図ソース、Apple マップのスタイル
5. **バックアップ** — JSON / GPX の書き出しと読み込み

---

## よくある質問（FAQ）

<details>
<summary><strong>1. 開始または停止しても、システムの位置がすぐに切り替わらない？</strong></summary>

`locationd` のソース選別とキャッシュの影響を受けることがあります。開始後はワンタップ更新を使い、停止後に古い位置が残る場合は復元用の更新手順を実行してください。
</details>

<details>
<summary><strong>2. ハンドシェイク／ACK が成功しているのに地図が変わらない？</strong></summary>

ACK は仮想アクセサリへ届いたことだけを示します。ホーム状態と **「診断」** の `isProducedByAccessory = true` を確認し、必要なら位置情報サービスを更新してください。
</details>

<details>
<summary><strong>3. 中国本土で Apple マップが高徳表示になる？</strong></summary>

中国本土の規制により MapKit が高徳のベースマップを使います。国際 WGS-84 タイルが必要な場合は、世界地図 / OpenStreetMap / 衛星写真へ切り替えてください。
</details>

<details>
<summary><strong>4. ルートが動き出さない、途中で止まる、引き戻される？</strong></summary>

始点ロック待ちのあいだは高速 NMEA を送り、`isProducedByAccessory = true` かつ誤差 `< 25 m` になってから移動します。15 km 超では [遠距離テレポートのチェックリスト](#遠距離テレポートのチェックリスト) に従ってください。
</details>

<details>
<summary><strong>5. 遠距離の位置が更新しても反映されない？</strong></summary>

既定の 7 秒は近距離向けです。自動モードは遠距離で 18 秒を使います。設定で 15 秒または 30 秒にもできます。大きな移動では、位置情報サービスを再度オフにして 15〜30 秒、必要なら 45〜60 秒待ってからオンにしてください。
</details>

<details>
<summary><strong>6. バックグラウンドで無期限に動き続けられない？</strong></summary>

仮想アクセサリはアプリプロセス内で動くため、Jetsam、位置情報権限、低電力モード、定期的なネットワーク再照合の影響を受けます。権限を **「常に」** にし、プロセスが終了したら Reloc を開き直して **「再開」** をタップしてください。
</details>

<details>
<summary><strong>7. <code>gs-loc</code> ルールを入れても <code>dead_reckoning_screening_block</code> が出る？</strong></summary>

これは `CLNmeaScreener` が外部 NMEA を拒否したことの検出です。オフラインキャッシュ、プロキシを迂回するシステムプロセス、本体 GNSS でも起こり得ます。**「設定 → Wi-Fi」** で Wi-Fi を完全にオフにしてください。
</details>

<details>
<summary><strong>8. SideStore などで IPA 破損や Bundle ID 不一致が出る？</strong></summary>

ビルドしたマシンから IPA をコピーし直し、アーカイブが開けて `Payload/Reloc.app` を含むことを確認してから SideStore に入れてください。Bundle ID は `dev.reloc.ios` です。インストール後、位置情報を始める前に設定で MFi 認証情報をインポートします。
</details>

<details>
<summary><strong>9. ワンタップ更新が位置情報サービスではなく設定トップに飛ぶ？</strong></summary>

サードパーティアプリは位置情報サービスのマスタースイッチを操作できません。iOS 18 以降、アプリ内ボタンは設定アプリ本体までしか開けないことがあります。Reloc のショートカットを使うか、**「設定 → ショートカット」** から `prefs:root=Privacy&path=LOCATION` をコピーしてください。
</details>

<details>
<summary><strong>10. MFi-v3 認証情報はどこから入手する？ペアリング画面がないのはなぜ？モバイルデータでも使える？</strong></summary>

- **インストール後に自分でインポートします。** 公開の `main` ビルドに `certificate.p7b` や `identity.pk8` は含まれません。SideStore で入れたあと、**「設定 → アクセサリ認証情報」** から証明書と、対応する暗号化されていない P-256 秘密鍵を入れてください。このリポジトリはそれらのファイルを配布しません。
- タブは **位置情報 / 設定 / 診断** です。ペアリングファイル、PC、LocalDevVPN、ループバックは使いません。
- 4G/5G のモバイルデータだけで動作します。遠距離では上記の Wi-Fi 手順が必要です。
</details>

<details>
<summary><strong>11. Dynamic Island の表示を消す方法は？バックグラウンド更新がないのはなぜ？</strong></summary>

位置情報権限を **「常に」** にしたうえで、Reloc の設定から Dynamic Island 表示をオフにします。Reloc は `UIBackgroundModes: location` を使うため、App のバックグラウンド更新は不要です。
</details>

<details>
<summary><strong>12. GPX や JSON バックアップのインポートが反応しない？</strong></summary>

UIKit のドキュメントピッカー（コピーモード）を使い、`.gpx` / `.xml` / `.json` を登録しています。新しい GPX を読む前に実行中のルートを停止してください。認証情報は設定のアクセサリ認証情報から別ピッカーで選びます。
</details>

<details>
<summary><strong>13. iOS 15 には対応していますか？</strong></summary>

最低要件は **iOS / iPadOS 16.0** です。
</details>

<details>
<summary><strong>14. 特定アプリで使えない、Issue が閉じられた？</strong></summary>

Reloc はアクセサリ位置情報プロトコルの研究、開発デバッグ、通常のテスト向けです。打刻や検知回避など、規約に反する用途は扱いません。不具合報告には端末、iOS バージョン、プロトコルログを添えてください。MFi 証明書や秘密鍵は添付しないでください。
</details>

<details>
<summary><strong>15. 認証情報がないため位置情報を開始できない？</strong></summary>

署名器が準備できていないとき、位置情報タブにインポート案内が出ます。設定で一致する証明書と秘密鍵を入れ、ソースがインポート済みになったことを確認してください。
</details>

---

## 免責事項とライセンス

> **免責事項**：本プロジェクトは、外部アクセサリ位置情報通信プロトコルの研究、アプリ開発のデバッグおよび自動テストのみを目的としています。利用者は法令と対象サービスの利用規約を守るものとし、自らインポートした MFi 認証情報についても責任を負います。本リポジトリにそれらの認証情報は含まれません。

本プロジェクトは **GNU Affero General Public License v3.0 (`AGPL-3.0-only`)** に基づき公開されています。全文は [LICENSE](./LICENSE) を参照してください。
