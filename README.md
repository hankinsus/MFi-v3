<div align="center">
  <img src="docs/icon.png" alt="Reloc Icon" width="96" height="96" />
  <h1>Reloc</h1>
  <p><strong>面向 iPhone 与 iPad 的本机虚拟外设定位</strong></p>
  <p>
    Reloc 1.0.8（build 28）· Swift 与 Objective-C · 简体中文、繁體中文、英文、日文、韩文、阿拉伯文
  </p>
  <p>
    <strong>中文</strong> · <a href="./README_en.md">English</a> · <a href="./README_ja.md">日本語</a> · <a href="./README_ar.md">العربية</a>
  </p>
  <p>
    <a href="#系统兼容性"><img src="https://img.shields.io/badge/Platform-iOS%20%7C%20iPadOS%2016.0%2B-0A84FF?style=flat-square" height="20" /></a>
    <a href="#从源码构建"><img src="https://img.shields.io/badge/Stack-Swift%20%7C%20ObjC-F05138?style=flat-square" height="20" /></a>
    <a href="#免责声明与许可证"><img src="https://img.shields.io/badge/License-AGPL--3.0-red?style=flat-square" height="20" /></a>
  </p>
</div>

---

## 简介

**Reloc 1.0.8（build 28）** 是运行在 iPhone 与 iPad 上的外设级定位应用。它通过系统 `CoreAccessories` 在本机创建虚拟外设与 iAP2 端点，使用你导入的凭据完成 MFi-v3 鉴权，并流式发送 NMEA-0183（`$GPGGA` / `$GPRMC`），让系统以外接 GPS 外设的身份接收坐标。

本文档对应 **v1.0.8** 源码提交 `b0820aec718ca35395d4f125b8dac4dc451429f8`（`CFBundleShortVersionString = 1.0.8`，`CFBundleVersion = 25`）。Bundle ID 为 `dev.reloc.ios`，最低系统为 iOS / iPadOS 16.0。

发布页提供的 `Reloc-1.0.8.ipa` 实际为 **build 28**（4,145,042 字节，SHA-256 `2378757069e54c0787a8d9703595e469155044ec27f72690e91be14a29cbdc58`）；本仓库公开源码的 `CFBundleVersion` 仍为 25。SideStore / AltStore 软件源：`https://raw.githubusercontent.com/hankinsus/MFi-v3/main/source.json`（含 1.0.9 R69、1.0.9 R48 与 1.0.8）。

运行时定位注入不需要实体外设、配对文件或电脑。用 SideStore 安装是另一步，会占用设备的 VPN 槽位，见 [用 SideStore 安装](#用-sidestore-安装)。

---

## 安全规则：凭据由使用者自行保管

公开构建的 Reloc **不包含**任何 MFi 证书或私钥。

- 仓库中的 `Reloc/Resources/MFi/` 仅保留 `.gitkeep`。
- `.gitignore` 排除 `*.p7b`、`*.pk8`、`*.pem`、`*.p12`、`*.pfx`、`*.mobileprovision` 等密钥文件。
- GitHub Actions 工作流 `.github/workflows/unsigned-ipa.yml` 若在检出内容中发现上述文件名会拒绝构建；打包后的 IPA 若含这些文件也会失败。
- 用 SideStore 安装后，在 Reloc **「设置 → 配件认证凭据」** 导入你自己的证书和私钥。导入内容保存在本机钥匙串（`WhenUnlockedThisDeviceOnly`），应用不会导出。

请勿把 `.p7b`、`.pk8`、`.pem`、`.p12`、`.mobileprovision` 提交进仓库，也不要打进 IPA。

---

## 1.0.8 实际包含的能力

本版本「地图」页是 **定点选点**。界面不提供路线绘制、虚拟摇杆漫游，也不再导入多点 GPX 轨迹。`reloc://route` 会直接返回，不会启动轨迹。

| 模块 | 1.0.8（build 28）行为 |
| :--- | :--- |
| **底部页签** | 悬浮栏：**地图**、**实测与日志**、**设置** |
| **地图选点** | 点击地图、搜索地点、粘贴地图链接或「纬度, 经度」、手动输入 WGS-84 / GCJ-02。海拔留空时自动查询地形高程。显示与真实定位的距离；超过 15 km 走远距离刷新流程。 |
| **地图按钮** | 右侧：**定位服务**、**收藏**、**地图数据源**，以及指南针（空闲时跟随真实位置，会话中飞到虚拟选点）。 |
| **会话按钮** | **开始定位**、**更新到此位置**（会话中另选一点后出现）、**恢复定位**。 |
| **地图** | 默认 Apple 地图（`MapKit`），含中国大陆 GCJ-02 ↔ WGS-84 纠偏。可选免 API Key 的 **全球街道图（Esri）**、**OpenStreetMap**、**全球卫星图**。 |
| **凭据** | 在设置中导入 PKCS#7 / X.509 证书与未加密的 P-256 私钥。公开 IPA 不含凭据。 |
| **刷新浮窗** | 开关系统「定位服务」时显示画中画倒计时。自动模式在 15 km 内从 3 秒起、超过 15 km 从 6 秒起，随后按 3 / 6 / 10 / 15 / 18 秒递增。恢复定位固定 3 秒。设置可强制 7 / 15 / 30 秒。 |
| **Wi-Fi 模式** | **自动** / **开** / **关**。自动时，仅当手机当前连着 Wi-Fi 且目标超过 15 km，才运行快捷指令 **「飞行定位服务」**（先开飞行模式，再打开定位服务）。 |
| **后台** | 使用系统原生定位后台模式。保活不播放静默音频。锁屏长时运行请将定位权限设为 **始终**。 |
| **自然微漂移** | 系统确认外设锁定后，可选 ±0.6 m 静止微漂移，默认开启。 |
| **收藏** | 分组、搜索、完整编辑。最近记录最多 30 条。支持 JSON 备份导出与合并导入。 |
| **GPX** | 只含 **一个点** 的 GPX 可设为地图选点。多点轨迹文件会被拒绝。 |
| **日志** | **实测与日志** 页显示协议事件，并用 **读取一次** 查看一条系统定位上报。设置里的 **记录协议日志** 控制是否继续写入。 |
| **语言** | 跟随系统、English、简体中文、繁體中文、日本語、한국어、العربية（RTL）。 |

---

## 系统兼容性

| 设备 / 系统 | 状态 | 说明 |
| :--- | :---: | :--- |
| iPhone · iOS 16.0+ | 支持 | 未越狱设备 |
| iPad · iPadOS 16.0+ | 支持 | Wi-Fi 与蜂窝版 iPad |

虚拟外设通道需要有效的 MFi-v3 证书和匹配的 P-256 私钥，安装后自行导入。

---

## 用 SideStore 安装

使用由本源码构建的 **未签名** Reloc 1.0.8 IPA（本地打包，或 Actions 产物 `Reloc-unsigned-ipa`），再用 SideStore 签名安装。 也可以直接从 [v1.0.8 发布页](https://github.com/hankinsus/MFi-v3/releases/tag/v1.0.8) 下载 `Reloc-1.0.8.ipa`（build 28），或在 SideStore 中添加软件源 `https://raw.githubusercontent.com/hankinsus/MFi-v3/main/source.json`。

1. **关闭 Shadowrocket**。Shadowrocket 会占用 SideStore 所需的 iOS VPN 槽位。
2. **打开 LocalDevVPN** 并保持连接。
3. 打开 SideStore，安装或刷新 Reloc。
4. 打开 Reloc。在导入可用证书和私钥之前，「地图」页会显示 **请导入配件认证凭据**。
5. Reloc 安装完成后，只有 SideStore 再次刷新或重装时才需要 LocalDevVPN。Reloc 自己的定位会话不使用 LocalDevVPN。

若 SideStore 提示 IPA 损坏或 Bundle ID 不匹配，请用电脑浏览器或「文件」重新拷贝完整安装包后再导入。

---

## 导入凭据

1. 打开 **设置**。
2. 在 **配件认证凭据** 中点 **选择证书**，选取 `.p7b`（也可使用 `.p7c`、`.cer`、`.crt`、`.der`、PEM）。
3. 点 **选择私钥**，选取匹配的未加密 `.pk8`（也可使用未加密的 PKCS#8 或 SEC1 PEM / `.key`）。
4. Reloc 会校验证书叶子公钥与 P-256 私钥是否匹配，通过后写入钥匙串。
5. **移除认证凭据** 会删除钥匙串中的副本。

单个文件不超过 16 KB。加密私钥会被拒绝。证书和私钥必须成对导入。

导入成功前，**开始定位** 和快捷指令会提示前往设置。

---

## 使用方式

1. 允许定位。后台使用时将 Reloc 设为 **始终**，并打开 **精确位置**。
2. 在设置中各添加一次辅助快捷指令：**「定位服务」** 与 **「飞行定位服务」**。名称必须保持这两个中文标题。
3. 在 **地图** 页选点、搜索、粘贴高德 / 苹果地图 / 谷歌地图链接或「纬度, 经度」，或手动输入坐标。
4. 点 **开始定位**。Reloc 完成虚拟外设鉴权并发送 NMEA。
5. 按画中画指引关闭系统 **定位服务**，等倒计时结束再打开。近距离目标使用 **「定位服务」**；远距离目标会按 **Wi-Fi 模式** 决定是否使用 **「飞行定位服务」**。
6. 卡片显示 **外设定位已生效**（`isProducedByAccessory = true`）后再切换其他 App。**实测与日志** 页可用 **读取一次** 查看系统上报。
7. 结束时点 **恢复定位**。恢复流程始终打开 **「定位服务」**，不会走飞行快捷指令。

握手与 ACK 日志只说明报文到达了虚拟外设通道。是否生效以地图状态和日志中的外设标志为准。

### 远距离（超过 15 km）

iOS `CLNmeaScreener` 会用附近 Wi-Fi 与基站核对外部 NMEA。超过约 15 km 时，请到 **设置 → 无线局域网** 彻底关闭 Wi-Fi（控制中心关闭只会断开当前网络）。室内同时开启飞行模式并确认设置里 Wi-Fi 仍关闭，通常最稳。若必须联网，代理规则只需拒绝 `gs-loc.apple.com` 与 `gs-loc-cn.apple.com`。

---

## 远距离防回弹代理规则

使用代理时只拒绝这两个定位校验域名。不要泛域名拦截 `ls.apple.com`，否则 Apple 地图底图、搜索与路线会失效。

在 Reloc 中打开 **设置 → 远距离防回弹代理规则**。格式包括 Surge、Shadowrocket、Loon、Clash / Quantumult X。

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

SideStore 安装或刷新期间请关闭 Shadowrocket。之后仅在确实使用上述 `gs-loc` 规则、且当前不需要 LocalDevVPN 时再打开。

---

## 快捷指令与 URL Scheme

1.0.8 注册的 App 快捷指令：

| 快捷指令 | 作用 |
| :--- | :--- |
| **开始虚拟定位** | 选择收藏地点并启动定点会话。尚未锁定时显示刷新指引并打开定位服务。 |
| **从分享的位置开始** | 用高德、苹果地图或谷歌地图链接，或粘贴的坐标开始定位。 |
| **关闭虚拟定位** | 与应用内 **恢复定位** 相同。 |

**指定坐标定位** 是 App Intent（纬度、经度、可选海拔、可选 GCJ-02）。在「快捷指令」中搜索 Reloc 即可添加。设置页也会列出该项。

辅助快捷指令（从设置安装，名称必须保持不变）：

| 名称 | 作用 |
| :--- | :--- |
| **定位服务** | 打开「隐私与安全性 → 定位服务」。用于近距离开始、地图上的定位服务按钮，以及每一次恢复定位。 |
| **飞行定位服务** | 先打开飞行模式，再打开定位服务。目标超过 15 km 且 Wi-Fi 模式要求时使用。 |

URL Scheme：

- `reloc://start?lat=...&lon=...&alt=...&name=...&gcj02=0|1&refresh=0|1`
- `reloc://favorite?id=...&name=...&refresh=0|1`
- `reloc://stop?refresh=0|1`
- `reloc://refresh`

`reloc://route` 仍作为 URL host 存在，1.0.8 不会用它启动已保存路线。

设置中也可复制 `prefs:root=Privacy&path=LOCATION`，配合自定义「打开 URL」动作。

---

## 设置页结构

**定位选项：** 发送间隔 1.0–10.0 秒（默认 2.0 秒）、会话时长、中国大陆 GCJ-02 纠偏、自然微漂移、Wi-Fi 模式、记录协议日志、灵动岛后台提示、刷新浮窗倒计时、远距离防回弹代理规则、后台运行方式。

**快捷指令：** 开始 / 坐标 / 关闭说明，添加「飞行定位服务」、添加「定位服务」、打开 Apple「快捷指令」、复制系统定位页直达链接。

**地图与外观：** 语言、外观、地图数据源、Apple 地图样式。

**配件认证凭据：** 选择证书、选择私钥、移除已导入凭据。

**备份与迁移：** 导出 / 导入收藏地点的 JSON 备份（归档格式也可携带已存储的路线）。导入为合并，不会清空本机已有地点。

---

## 从源码构建

### 环境要求

- macOS 与 Xcode
- 若需重新生成工程：[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

保持 `Reloc/Resources/MFi/` 为空。安装后在设备上导入凭据。

仓库已包含 `Reloc.xcodeproj`。`project.yml` 与 `Reloc/Info.plist` 中的版本为 1.0.8（25）。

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

打包未签名 IPA：

```bash
rm -rf build/Payload && mkdir -p build/Payload
ditto build/DerivedData/Build/Products/Release-iphoneos/Reloc.app build/Payload/Reloc.app
(cd build && zip -qr Reloc.ipa Payload)
```

### GitHub Actions：未签名 IPA

工作流文件：[`.github/workflows/unsigned-ipa.yml`](.github/workflows/unsigned-ipa.yml)

- 触发：`workflow_dispatch`，以及推送到 `main` 或 `cursor/**`
- 运行环境：`macos-15`，Xcode 16.4
- 检出内容若出现凭据文件名则拒绝构建
- 运行 `Tests/LongJumpLogicTests.swift` 与 `Tests/MapLinkParserTests.swift`
- 以关闭签名的方式构建 `iphoneos` Release
- 将 `Payload/Reloc.app` 打包为 `Reloc.ipa`
- IPA 若含 `.p7b`、`.pk8`、`.pem`、`.p12`、`.pfx` 则失败
- 上传产物 `Reloc-unsigned-ipa`（保留 90 天）

该工作流不签名，也不包含任何 MFi 密钥。按上文用 SideStore 安装产物，再在设置中导入凭据。

---

## 常见问题

<details>
<summary><strong>1. 点了开始定位，系统位置没有切换？</strong></summary>

NMEA 到达 `locationd` 后，系统仍可能尚未采用外设源。按画中画指引关闭定位服务，等倒计时结束再打开。以地图卡片 **外设定位已生效** 或日志中的 `isProducedByAccessory = true` 为准。
</details>

<details>
<summary><strong>2. 握手 / ACK 成功，但地图位置没变？</strong></summary>

这些日志只说明虚拟外设通道收到了报文。请看地图状态，以及「实测与日志」里的 **读取一次**。
</details>

<details>
<summary><strong>3. 中国大陆的 Apple 地图显示高德字样？</strong></summary>

该地区原生 `MapKit` 使用高德底图。可在地图数据源中改用全球街道图、OpenStreetMap 或全球卫星图，以使用 WGS-84 瓦片。
</details>

<details>
<summary><strong>4. 超过 15 km 的选点会回弹？</strong></summary>

到「设置 → 无线局域网」彻底关闭 Wi-Fi。需要更稳时打开飞行模式，并确认设置里 Wi-Fi 仍关闭。若手机自身 GNSS 与外设坐标冲突，尽量待在室内并远离窗户。然后执行定位服务刷新，并等完整倒计时结束。
</details>

<details>
<summary><strong>5. 倒计时为什么不总是 7 秒？</strong></summary>

自动模式在 15 km 内从 3 秒起、超过 15 km 从 6 秒起，后续尝试最长到 18 秒。恢复定位为 3 秒。设置可固定为 7 / 15 / 30 秒。远距离缓存常常需要比第一次自动倒计时更久。
</details>

<details>
<summary><strong>6. 后台运行一段时间后中断？</strong></summary>

虚拟外设运行在 Reloc 进程内。Jetsam、低电量模式，以及定位权限不是「始终」，都可能结束会话。保持精确位置开启，减少切换高内存应用；若会话中断，重新打开 Reloc，用地图上的恢复横幅续接。
</details>

<details>
<summary><strong>7. 开始定位提示导入凭据？</strong></summary>

公开的 1.0.8 构建 MFi 目录为空。用 SideStore 安装后，在设置中导入你自己的 `.p7b` 与 `.pk8`。
</details>

<details>
<summary><strong>8. Shadowrocket 开着时 SideStore 装不上？</strong></summary>

关闭 Shadowrocket，打开 LocalDevVPN，再在 SideStore 中安装或刷新 Reloc。两者都需要 VPN 槽位，安装期间无法共用。
</details>

<details>
<summary><strong>9. 定位服务按钮打开的是快捷指令，而不是定位服务页？</strong></summary>

iOS 不允许 Reloc 直接拨动「定位服务」开关。请先在设置中添加 **「定位服务」** 快捷指令（名称必须是「定位服务」）。之后地图按钮和刷新指引才能运行它。Reloc 无法自行开关定位服务。
</details>

<details>
<summary><strong>10. 如何隐藏蓝色定位指示？</strong></summary>

将定位权限设为 **始终**，再在 Reloc 设置中关闭 **灵动岛后台提示**。仅「使用 App 期间」时系统会保持该指示。
</details>

<details>
<summary><strong>11. 系统设置里没有「后台 App 刷新」？</strong></summary>

Reloc 使用后台定位模式（`UIBackgroundModes` 含 `location`，`audio` 供画中画指引使用）。保持定位权限为始终即可。
</details>

<details>
<summary><strong>12. 多点 GPX 导入没有效果？</strong></summary>

1.0.8 只把单点 GPX 用作地图选点。轨迹 GPX 会被拒绝，并提示不再导入轨迹文件。
</details>

<details>
<summary><strong>13. 是否支持 iOS 15？</strong></summary>

部署目标为 iOS / iPadOS 16.0。
</details>

<details>
<summary><strong>14. 为什么 Issue 被直接关闭？</strong></summary>

Reloc 用于外设协议研究、开发调试与常规测试。打卡、考勤与规避规则类请求会关闭。报告缺陷时请附上设备型号、iOS 版本与协议日志。
</details>

---

## 免责声明与许可证

本项目仅用于外设定位通信协议研究、应用开发调试与自动化测试。使用者须遵守所在地区法律法规及所用应用的条款。

本项目依据 **GNU Affero General Public License v3.0 (`AGPL-3.0-only`)** 发布，完整条款见 [LICENSE](./LICENSE)。任何修改版本在分发或通过网络提供服务时，均须以 AGPL-3.0 公开对应源代码。
