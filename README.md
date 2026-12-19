<div align="center">
  <img src="docs/icon.png" alt="Reloc Icon" width="96" height="96" />
  <h1>Reloc</h1>
  <p><strong>面向 iPhone 与 iPad 的本机虚拟外设定位模拟工具</strong></p>
  <p>
    基于 Swift 与 Objective-C 构建 · 支持简体中文、繁體中文、英文、日文、韩文与阿拉伯文 · 通过本机虚拟外设实现外设级定位注入
  </p>
  <p>
    <strong>中文</strong> · <a href="./README_en.md">English</a> · <a href="./README_ja.md">日本語</a> · <a href="./README_ar.md">العربية</a>
  </p>
  <p>
    <a href="#系统兼容性"><img src="https://img.shields.io/badge/Platform-iOS%20%7C%20iPadOS%2016.0%2B-0A84FF?style=flat-square" height="20" /></a>
    <a href="#main-上的源码版本"><img src="https://img.shields.io/badge/main-1.0.7%20(8)-0A84FF?style=flat-square" height="20" /></a>
    <a href="#从源码构建"><img src="https://img.shields.io/badge/Stack-Swift%20%7C%20ObjC-F05138?style=flat-square" height="20" /></a>
    <a href="#免责声明与许可证"><img src="https://img.shields.io/badge/License-AGPL--3.0-red?style=flat-square" height="20" /></a>
  </p>
</div>

---

## 简介

**Reloc** 是一款运行在 iPhone 与 iPad 本机的外设级定位模拟应用。应用通过系统 `CoreAccessories` 在本机创建虚拟外设连接与 iAP2 端点，完成 iAP2 链路同步、MFi-v3 鉴权及 NMEA-0183（`$GPGGA` / `$GPRMC`）报文流式下发，使系统以标准外设 GPS 身份接收实时坐标。

**无需实体外设、无需电脑、无需设备配对文件、无需代理回环或 VPN，也无需依赖 Wi-Fi**，蜂窝网络下同样可单机完成定位注入。

`main` 上的公开源码**不包含** MFi 证书或私钥。使用 SideStore（或其他侧载签名工具）安装后，请在 Reloc 的 **「设置」** 中导入你自己的凭据。

> **项目状态**：Reloc 的核心功能开发已基本完结，后续仅视情况进行必要的缺陷修复或系统兼容性维护。

---

## `main` 上的源码版本

本文档描述本仓库的 **`main` 分支**。版本号直接读取自 `main` 源码：

| 字段 | `main` 上的值 |
| :--- | :--- |
| 显示名称 | `Reloc` |
| Bundle ID | `dev.reloc.ios` |
| `CFBundleShortVersionString` | **`1.0.7`**（`Reloc/Info.plist` 与 `project.yml`） |
| `CFBundleVersion` | **`8`** |
| 最低系统 | iOS / iPadOS **16.0** |
| 底部 Tab | **定位** / **设置** / **实测与日志** |
| 定位模式 | **定格** / **轨迹** / **摇杆** |
| GitHub Actions 工作流 | `main` 上**没有**。请在本机用 XcodeGen 与 `xcodebuild` 构建。 |

GitHub Release 页面上的 **v1.0.8** 标签指向比当前 `main` 更新的提交，**不是**现在的 `main` 顶端。本文档只描述 `main`。仅存在于后续未合并分支上的功能不写入本文档。

---

## 核心功能

| 模块 | 能力说明 |
| :--- | :--- |
| **配件认证凭据** | 公开构建的 `Reloc/Resources/MFi/` 仅保留 `.gitkeep`。安装后在 **「设置 → 配件认证凭据」** 导入 PKCS#7 / X.509 证书与未加密的 P-256 私钥。导入内容保存在本机钥匙串（`WhenUnlockedThisDeviceOnly`），并优先于私有重编译时随包附带的凭据。 |
| **定格定位** | 地图点击选点、视野内实时搜索联想（Apple `MKLocalSearch` + OpenStreetMap Nominatim 兜底）、手动输入 WGS-84 / GCJ-02 坐标与海拔、自动查询地形海拔、反地理编码、选点距真实位置测距与 >15 km 预警、运行中热更新目标位置。 |
| **轨迹模拟** | **贴路规划**（多途经点沿路规划、长按拖动微调）、**手绘轨迹**（单指描画，靠近起点自动闭合）与 **GPX 导入/导出**（GPX 1.0/1.1）。支持 **中段起跑**。内置步行/跑步/骑行/驾车预设、实时调速与 **配速（min/km）**、拟真配速波动与转弯减速、可选短暂停顿；支持单次/折返/闭合循环及目标里程 / 目标圈数自动停止。 |
| **虚拟摇杆** | **360° 悬浮虚拟摇杆** 自由漫游，实时推杆转向、4 档快捷速度与连续调速（0.5–25 m/s），以及 **锁定航向自动巡航**。 |
| **多源地图与纠偏** | 默认 **Apple 地图（MapKit）**，内置中国大陆多边形 GCJ-02 ↔ WGS-84 纠偏（港澳台与海外零偏移）。免 API Key 的 WGS-84 瓦片：**全球街道图（Esri） / OpenStreetMap / 全球卫星图**。可选 ±0.6 m 自然微漂移，以及灵动岛 / 状态栏定位提示开关。 |
| **本机直连与防回弹** | 虚拟外设断线后指数退避重连。**一键刷新定位服务**（画中画倒计时：自动 7s/18s，或 7s/15s/30s）。内置 Surge / Shadowrocket / Loon / Clash 防回弹规则（仅屏蔽 `gs-loc`）。目标距真实位置超过约 15 km 时弹出 **远距离瞬移** 操作清单。 |
| **后台保活** | 使用原生定位后台模式（`UIBackgroundModes: location`），不使用静默音频保活。`UIBackgroundModes` 同时声明 `audio`，供画中画刷新指引使用 AVKit。 |
| **快捷指令与自动化** | 四项 App Intent：**开始虚拟定位**、**开始收藏路线**、**指定坐标定位**（WGS-84 / GCJ-02）、**关闭虚拟定位**。快捷指令建议列表目前提供开始虚拟定位、开始收藏路线与关闭虚拟定位。URL Scheme：`reloc://start`、`reloc://route`、`reloc://favorite`、`reloc://stop`、`reloc://refresh`。 |
| **数据与实测** | 收藏支持分组标签、关键词搜索与完整编辑。JSON 整库备份与去重合并导入。六种界面语言加跟随系统，含阿拉伯语 RTL。**实测与日志** 页提供 `CoreLocation` 实测与协议日志。 |

---

## 与其他定位方案的差异

非越狱 iOS 上常见的单机定位工具主要分为三类：**本机虚拟外设（Reloc）**、**MitM 网络定位改写（MitM 版 Wloc）** 与 **开发者定位模拟（RoamControl 等）**。

| 对比维度 | Reloc（本机虚拟外设） | MitM 类 Wloc（网络定位改写） | RoamControl（开发者定位模拟） |
| :--- | :--- | :--- | :--- |
| **底层原理** | 通过 `CoreAccessories` 创建本机虚拟外设与 iAP2 端点，完成 MFi-v3 鉴权后流式注入 NMEA-0183（`$GPGGA` / `$GPRMC`） | 通过代理模块或本地 Packet Tunnel 对 `gs-loc`（`/clls/wloc`）执行 HTTPS 解密（MitM），改写返回的 Wi-Fi / 基站定位坐标 | 通过 `LocalDevVPN` 本地回环与设备配对，调用系统开发者位置模拟服务（与 Xcode `Simulate Location` 同源） |
| **前置环境依赖** | 签名安装后，在设置中**导入你自己的 MFi-v3 凭据**。无需电脑、配对文件、VPN/代理回环或 CA 证书，蜂窝网络可单机运行。 | 需第三方代理工具或内置 Packet Tunnel，且须**安装并完全信任自签 CA 根证书** | 需安装并连接 **`LocalDevVPN`**、完成设备配对（部分系统首次需借助电脑） |
| **VPN 槽位占用** | 外设通道本身**不占用**。15 km 以内无需代理；远距离可选防回弹规则可复用现有代理。 | **占用** | **占用**（需保持 `LocalDevVPN` 隧道） |
| **`CoreLocation` 来源标识** | `isProducedByAccessory = true`<br>`isSimulatedBySoftware = false` | `isProducedByAccessory = false`<br>`isSimulatedBySoftware = false` | `isProducedByAccessory = false`<br>`isSimulatedBySoftware = true` |
| **受信任资产版本 `1014` 影响** | **不受影响**（不做 HTTPS MitM；可选防回弹规则仅 `REJECT`） | **受信任资产版本为 `1014` 时失效** | **不受影响** |
| **主要局限** | 需侧载签名，并自行导入 MFi 凭据；>15 km 受 `CLNmeaScreener` 筛查；后台受 Jetsam 管控 | **受信任资产版本 `1014` 下 MitM 失效**；高版本 iOS 缓存顽固 | 需维护配对状态与 `LocalDevVPN` 隧道；带有 `isSimulatedBySoftware = true` |

---

## 系统兼容性

| 设备 / 系统 | 支持状态 | 说明 |
| :--- | :---: | :--- |
| **iPhone · iOS 16.0+** | 支持 | 部署目标为 iOS 16.0。`TARGETED_DEVICE_FAMILY` 包含 iPhone 与 iPad。 |
| **iPad · iPadOS 16.0+** | 支持 | 支持 Wi-Fi 与蜂窝版 iPad。iPad 方向包含倒置竖屏。 |

本机虚拟外设通道需要有效的 **MFi-v3** 凭据才能通过系统外设鉴权。请在安装后导入。

---

## 使用 SideStore 安装并导入凭据

`main` 上的公开源码**没有** `certificate.p7b`、`identity.pk8`、`.pem`、`.p12` 或 `.mobileprovision`。`Reloc/Resources/MFi/` 仅有 `.gitkeep`。这些凭据与签名文件已被 `.gitignore` 排除，禁止提交到仓库。

1. 按下方 **[从源码构建](#从源码构建)** 自行生成未签名 IPA，或安装你自己产出的构建。
2. 使用 **SideStore**（或其他侧载签名工具）签名并安装。Bundle ID：`dev.reloc.ios`。显示名称：`Reloc`。
3. 打开 Reloc。若尚未导入凭据，**定位** 页会显示 **「请导入配件认证凭据」**。点 **「前往设置」**，或直接打开底部 **「设置」**。第一节即为 **「配件认证凭据」**。
4. 任选一种方式导入证书与匹配的私钥：
   - **选择证书**，再 **选择私钥**
   - **导入 Zip 或 PEM**（zip 内同时包含两个文件，或一份同时含证书和私钥的 PEM）
   - **粘贴 PEM**
5. Reloc 会检查：存在非 CA 的 P-256 叶子证书；私钥为未加密的 P-256（PKCS#8 或 SEC1，含仅保存标量的 67 字节紧凑 PKCS#8）；私钥与证书公钥匹配。加密私钥会被拒绝。
6. 导入成功后，来源显示 **「本机导入」**，并展示主题、序列号与 UTC 有效期。证书和私钥只保存在本机钥匙串中，应用不会导出。
7. 确认凭据可用后再开始定位。快捷指令在 MFi 签名器未就绪时也会拒绝启动。

证书可使用 `.p7b` / `.p7c` / `.cer` / `.crt` / `.der` / PEM。私钥须为未加密的 `.pk8` / `.key` / PEM（`PRIVATE KEY` 或 `EC PRIVATE KEY`）。单个证书或私钥文件不超过 16 KB，zip 不超过 64 KB。

**「移除已导入的凭据」** 会删除钥匙串副本。若某个私有重编译仍附带凭据，会退回使用附带凭据。公开的 `main` 源码不附带凭据，移除后需重新导入才能再次签名。

请自行保管证书和私钥。不要把它们贴到 Issue、Pull Request 或仓库中。

---

## 使用方式

1. 按上文导入 MFi 凭据，并授予 Reloc 定位权限。后台长时运行建议设为 **「始终」**。
2. 打开 **「定位」** 页，选择 **定格**、**轨迹** 或 **摇杆**。
3. 定格模式：点击地图、搜索地点，或手动输入 WGS-84 / GCJ-02 坐标。海拔会自动解析，也可手动修改。点击 **「开始定位」**。
4. 若目标距真实位置超过约 15 km，Reloc 会先显示 **「远距离瞬移」** 清单。按清单操作后再继续。
5. 若系统位置尚未切换，点击 **「一键刷新定位服务（浮窗指引）」**，按浮窗提示关闭系统「定位服务」，等待倒计时结束后再开启。
6. 以首页 **「外设定位已生效」** 或 **「实测与日志」** 页的 `isProducedByAccessory = true` 为准。握手与 ACK 只表示报文已送达虚拟外设通道。
7. 运行中可浏览地图并点 **「更新到此位置」**。结束时点 **「停止并恢复」**；若系统仍缓存旧位置，按提示执行恢复刷新。

> **远距离提示（>15 km）**：15 km 以内可在正常开启 Wi-Fi 与蜂窝网络时运行。超过约 15 km 时，iOS `CLNmeaScreener` 会用附近 Wi-Fi 与基站扫描核对外设 NMEA。请按应用内清单操作：在 **「设置 → 无线局域网」** 彻底关闭 Wi-Fi（控制中心关闭只会断开当前网络），尽量待在室内并远离窗户，刷新定位服务，并可选用下方 **[远距离防回弹代理规则](#远距离防回弹代理规则)**。飞行模式加上设置中关闭 Wi-Fi 最为稳妥。

---

## 远距离瞬移清单

开始定格、轨迹或摇杆，或更新目标点，且目标距真实位置超过约 15 km 时，Reloc 会显示 **「远距离瞬移」**。也可从 >15 km 预警条上的 **「操作清单」** 打开。若实测定位回弹到真实位置附近，会显示 **「定位已回弹」** 并重新发送目标坐标。

清单要求：

1. 在 **「设置 → 无线局域网」** 把 Wi-Fi **彻底关闭**。
2. 最稳做法：打开飞行模式，再确认设置里的 Wi-Fi 仍为关闭。
3. 尽量待在室内、远离窗户，避免手机自身 GNSS 否决远距离外设坐标。
4. 若坐标回弹，使用 Reloc 的定位服务刷新，并在倒计时结束前保持定位服务关闭。
5. 若必须联网，在代理中只拒绝 `gs-loc.apple.com` 与 `gs-loc-cn.apple.com`。

可在关闭 Wi-Fi 后继续，也可选择 **「仍然继续」**。只改 NMEA 报文无法压过正在进行的 Wi-Fi 扫描。

远距离跳变时，Reloc 保持有效定位帧，在离开筛查半径时重建 iAP2 会话，并在目标点按冷启动卫星数 / HDOP 曲线完成捕获。

---

## 远距离防回弹代理规则

当模拟坐标与真实位置相距 **>15 km** 时，iOS `locationd` 会查询 `gs-loc.apple.com` 与 `gs-loc-cn.apple.com`，用附近 Wi-Fi / 基站复核位置，可能导致 `CLNmeaScreener` 拒绝 NMEA、航位推算冻结或回弹。

仅对这些域名执行 `REJECT`，可在保持联网的前提下提升远距离稳定性。可在 **「设置 → 防回弹代理规则」**、>15 km 预警条的规则按钮，或远距离清单中复制或导出模块。`main` 上的应用内导出格式为 Surge、Shadowrocket、Loon 与 Clash。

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

**Quantumult X**（需手动添加；`main` 应用内导出覆盖 Surge / Shadowrocket / Loon / Clash）

```ini
[filter_local]
host, gs-loc.apple.com, reject
host, gs-loc-cn.apple.com, reject
```

只屏蔽 `gs-loc.apple.com` 与 `gs-loc-cn.apple.com`。泛域名拦截 `ls.apple.com` 会导致 Apple 地图底图、地点搜索与沿路规划失效。启用规则后，执行一次「一键刷新定位服务」以清除旧缓存。代理规则仅在代理确实接管 `locationd` 流量时有效。本机 Wi-Fi/基站缓存以及手机自身 GNSS 仍可能造成回弹。

---

## 快捷指令

Reloc 定义了四项 App Intent。开始类指令需要已导入（或私有构建中附带）的 MFi 凭据，以及定位权限。

| 动作名称 | 功能说明 |
| :--- | :--- |
| **开始虚拟定位** | 选择收藏地点 → 启动虚拟外设定位 → 可选显示画中画刷新浮窗并打开定位服务。返回 `prefs:root=Privacy&path=LOCATION`。 |
| **开始收藏路线** | 加载并启动一条已收藏路线，同样可选浮窗与跳转定位服务。 |
| **指定坐标定位** | 传入纬度、经度、可选海拔与地名，以及 GCJ-02 开关。可在快捷指令编辑器中作为 Reloc 动作添加。 |
| **关闭虚拟定位** | 断开虚拟外设 → 可选显示恢复倒计时浮窗并打开定位服务。 |

`RelocAppShortcuts` 目前为 **开始虚拟定位**、**开始收藏路线**、**关闭虚拟定位** 注册了 Siri / 建议短语。在「快捷指令」App 中搜索 Reloc 即可添加。**「设置 → 快捷指令」** 列出全部四项，可打开快捷指令 App，并复制 `prefs:root=Privacy&path=LOCATION`。

URL Scheme（`reloc://`）：

| URL | 作用 |
| :--- | :--- |
| `reloc://start?lat=...&lon=...&alt=...&name=...&gcj02=0\|1&refresh=0\|1` | 按坐标开始定格定位 |
| `reloc://favorite?id=...&name=...&refresh=0\|1` | 开始某个收藏地点 |
| `reloc://route?id=...&name=...&speed=...&refresh=0\|1` | 开始收藏路线 |
| `reloc://stop?refresh=0\|1` | 停止并恢复 |
| `reloc://refresh` | 拉起定位服务刷新指引 |

建议将 Reloc 的定位权限设为 **「始终」**，以便切换应用或锁屏后保持后台稳定。

---

## 从源码构建

### 环境要求

- macOS 与 Xcode 15 或更高版本（`project.yml` 记录 `xcodeVersion: "15.0"`）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

项目为 Swift + Objective-C。`main` **没有** `.github/workflows` 未签名 IPA 任务。

### 1. 凭据不得进入仓库

请勿提交 MFi 凭据或签名文件，包括：

- `.p7b`、`.pk8`、`.pem`、`.p12`、`.pfx`、`.key`、`.cer`、`.crt`、`.der`
- `.mobileprovision`、`.provisionprofile`

`.gitignore` 已排除 `Reloc/Resources/MFi/*`（保留 `.gitkeep`）以及上述扩展名。

公开构建在编译时不需要凭据。用户在 SideStore 安装后再导入。

可选的私有重编译：仅在构建机器上放置 `Reloc/Resources/MFi/certificate.p7b` 与 `Reloc/Resources/MFi/identity.pk8`。钥匙串中的导入凭据仍优先于随包文件。

### 2. 生成工程并构建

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

### 3. 打包未签名 IPA

```bash
rm -rf build/Payload && mkdir -p build/Payload
ditto build/DerivedData/Build/Products/Release-iphoneos/Reloc.app build/Payload/Reloc.app
(cd build && zip -qr Reloc.ipa Payload)
```

确认 IPA 中不含 `certificate.p7b` 或 `identity.pk8`。使用 SideStore 或你自己的签名身份签署 `build/Reloc.ipa`。安装后在设置中导入凭据。

不依赖 UIKit 的逻辑测试可在装有 Swift 的机器上编译：

```bash
swiftc -parse-as-library -o /tmp/mfi-credential-tests \
  Tests/MFiCredentialLogicTests.swift Reloc/Core/Swift/MFiCredentialLogic.swift
/tmp/mfi-credential-tests

swiftc -parse-as-library -o /tmp/long-jump-tests \
  Tests/LongJumpLogicTests.swift Reloc/Core/Swift/LongJumpPlanner.swift
/tmp/long-jump-tests
```

---

## `main` 上的设置页

**「设置」** 页自上而下为：

1. **配件认证凭据** — 导入、查看、粘贴或移除凭据
2. **定位选项** — NMEA 间隔（1.0–10.0 秒，步进 0.5）、会话时长、GCJ-02 纠偏、自然微漂移、灵动岛提示、画中画刷新倒计时（自动 7s/18s，以及 7s、15s、30s）、防回弹代理规则、后台运行提示
3. **快捷指令** — 四项指令、打开快捷指令、复制系统定位页直达链接
4. **地图与外观** — 语言（跟随系统、English、简体中文、繁體中文、日本語、한국어、العربية）、外观、地图数据源、Apple 地图样式
5. **备份** — 导出 / 导入 JSON 备份或 GPX

---

## 常见问题

<details>
<summary><strong>1. 开始定位或停止定位后，系统位置没有立刻切换 / 恢复？</strong></summary>

定位数据进入 `locationd` 后仍可能受到系统筛选与缓存影响。

- **开始后未切换**：点击 **「一键刷新定位服务（浮窗指引）」**，按倒计时关闭系统「定位服务」，再重新开启。
- **停止后仍停留在旧位置**：Reloc 会释放虚拟外设端点。若室内弱信号导致系统仍缓存上次位置，请执行恢复刷新流程。
</details>

<details>
<summary><strong>2. 为什么协议日志显示握手 / ACK 成功，但地图位置没有变化？</strong></summary>

iAP2 握手与 NMEA ACK 只表示数据已发送至本机虚拟外设通道。请结合首页状态和 **「实测与日志」** 页的 `CoreLocation` 实测与 `isProducedByAccessory = true` 判断，必要时刷新定位服务。
</details>

<details>
<summary><strong>3. 为什么默认 Apple 地图在中国大陆会显示「高德地图」？</strong></summary>

受中国大陆测绘合规要求影响，iOS 原生 `MapKit` 在中国大陆会使用高德底图。如需国际 WGS-84 地图，可在地图图层按钮或 **「设置」** 中切换为 **全球街道图 / OpenStreetMap / 全球卫星图**。
</details>

<details>
<summary><strong>4. 为什么轨迹定位不生效、出发后不动或中途回弹？</strong></summary>

1. **尚未在起点完成外设锁定**：Reloc 会在起点高频发送 NMEA，直到 `CoreLocation` 确认 `isProducedByAccessory = true` 且误差 `< 25 m`。若一直提示「等待锁定起点」，请先刷新定位服务。
2. **`CLNmeaScreener` 远距离筛查**：15 km 以内可在开启 Wi-Fi 与蜂窝网络时移动。超过 15 km 时，请按 **[远距离瞬移清单](#远距离瞬移清单)** 操作，并可启用 **[防回弹代理规则](#远距离防回弹代理规则)**。
</details>

<details>
<summary><strong>5. 为什么远距离定位刷新后仍然不生效？</strong></summary>

默认 **7 秒** 倒计时针对近距离切换。自动模式在远距离目标上使用 **18 秒**。也可在设置中改为 15 秒或 30 秒。大跨度切换时，请再次关闭「定位服务」并等待更长时间（15–30 秒，必要时 45–60 秒）后再开启。若附近网络仍干扰，请在 **「设置 → 无线局域网」** 彻底关闭 Wi-Fi，或开启飞行模式。
</details>

<details>
<summary><strong>6. 为什么不能无限期长时间在后台运行？</strong></summary>

虚拟外设通道运行在 App 进程内，受非越狱 iOS 后台机制限制。

1. **Jetsam**：前台使用高内存应用时，系统可能终止 Reloc，外设随即断开。
2. **权限与休眠**：请将定位权限设为 **「始终」** 并开启精确位置。低电量模式可能挂起后台定位。
3. **周期性网络复核**：远距离会话在 Wi-Fi 未彻底关闭、或防回弹规则未生效时可能回弹。

若进程被系统回收，重新打开 Reloc 并点击首页 **「恢复」**。
</details>

<details>
<summary><strong>7. 为什么配置了 <code>gs-loc</code> 规则后，远距离定格仍可能出现 <code>dead_reckoning_screening_block</code>？</strong></summary>

`dead_reckoning_screening_block` 表示 `CLNmeaScreener` 拒绝了外设 NMEA。随后 `locationd` 进入航位推算，垂直精度膨胀，最终回退真实位置。定格与轨迹在超过 15 km 时走同一套筛查。

屏蔽 `gs-loc` 可阻止拉取新的网络瓦片。离线缓存、系统进程绕过代理、以及手机自身 GNSS 仍可能触发筛查。请在 **「设置 → 无线局域网」** 彻底关闭 Wi-Fi。需要最高稳定性时，在室内远离强卫星信号处同时使用飞行模式与设置内关闭 Wi-Fi。
</details>

<details>
<summary><strong>8. SideStore 或其他签名工具提示 IPA 损坏或 Bundle ID 不匹配？</strong></summary>

请从构建该 IPA 的机器重新拷贝文件，确认压缩包可打开且包含 `Payload/Reloc.app`，再导入 SideStore。预期 Bundle ID 为 `dev.reloc.ios`。安装成功后，先在设置中导入 MFi 凭据，再开始定位。
</details>

<details>
<summary><strong>9. 为什么「一键刷新」跳转到设置首页，而不是「定位服务」？</strong></summary>

非越狱 iOS 不允许第三方 App 开关系统「定位服务」总开关。从 iOS 18 起，应用内按钮通常只能打开「设置」，无法直接进入定位服务子页。请使用 Reloc 快捷指令，或从 **「设置 → 快捷指令」** 复制 `prefs:root=Privacy&path=LOCATION`，再在快捷指令 App 中打开该 URL。
</details>

<details>
<summary><strong>10. MFi-v3 凭据从哪里来？为什么没有配对页？蜂窝网络能用吗？</strong></summary>

- **安装后由你自己导入凭据。** 公开的 `main` 构建不附带 `certificate.p7b` 或 `identity.pk8`。SideStore 安装后，打开 **「设置 → 配件认证凭据」**，导入证书与匹配的未加密 P-256 私钥。本仓库不提供、不下载、也不发布这些文件。
- **本机虚拟外设方案不再使用配对或 VPN。** Tab 为 **定位 / 设置 / 实测与日志**。不需要配对文件、电脑、LocalDevVPN 或回环隧道。
- **支持蜂窝网络。** 外设通道在本机运行，4G/5G 下无需 Wi-Fi。远距离会话仍需按上文关闭 Wi-Fi 筛查。
</details>

<details>
<summary><strong>11. 如何隐藏顶部蓝色定位状态栏 / 灵动岛胶囊？为什么没有「后台 App 刷新」开关？</strong></summary>

- 先将定位权限设为 **「始终」**，再在 Reloc **「设置」** 中关闭 **「灵动岛后台提示」**。仅授予「使用 App 期间」时，系统会强制显示该提示。
- Reloc 使用原生后台定位模式（`UIBackgroundModes: location`），不依赖「后台 App 刷新」。
</details>

<details>
<summary><strong>12. 导入 GPX 或 JSON 备份没有反应？</strong></summary>

Reloc 使用 UIKit `UIDocumentPickerViewController` 复制模式，注册 `.gpx` / `.xml` / `.json`，并按扩展名与内容识别格式。应用内选择以及从「文件」或隔空投送分享，都会把文件拷入沙盒。导入新 GPX 前请先停止正在运行的轨迹。凭据文件使用 **「设置 → 配件认证凭据」** 中的独立选择器。
</details>

<details>
<summary><strong>13. 是否支持 iOS 15 或越狱 / 巨魔设备？</strong></summary>

Reloc 最低支持 **iOS / iPadOS 16.0**。
</details>

<details>
<summary><strong>14. 为什么在部分特定 App 中无法使用，或 Issue 被关闭？</strong></summary>

Reloc 仅面向外设定位通信协议研究、应用开发调试与常规测试。打卡、规避风控或其他违反相关规定与目标平台条款的用途不受支持。反馈技术问题时，请附上设备型号、iOS 版本与协议日志。请勿附带 MFi 证书或私钥。
</details>

<details>
<summary><strong>15. 开始定位时提示缺少 MFi 凭据？</strong></summary>

签名器未就绪时，定位页会显示 **「请导入配件认证凭据」**。打开 **「设置」**，导入匹配的证书和私钥，并确认来源为 **「本机导入」**。导入成功前，快捷指令也会因缺少凭据而失败。
</details>

---

## 免责声明与许可证

> **免责声明**：本项目仅用于外设定位通信协议研究、应用开发调试与自动化测试。使用者须遵守所在地区法律法规及目标服务的使用条款。使用者自行导入的 MFi 凭据亦由其本人负责。本仓库不包含这些凭据。

本项目依据 **GNU Affero General Public License v3.0 (`AGPL-3.0-only`)** 开源发布，完整条款请参阅 [LICENSE](./LICENSE)。任何基于本项目的修改版本在分发或通过网络提供交互服务时，均须在相同 AGPL-3.0 协议下公开完整对应源代码。
