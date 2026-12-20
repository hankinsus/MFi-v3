<div align="center">
  <img src="docs/icon.png" alt="Reloc Icon" width="96" height="96" />
  <h1>Reloc</h1>
  <p><strong>On-device virtual accessory GPS for iPhone and iPad</strong></p>
  <p>
    Reloc 1.0.8 (build 28) · Swift and Objective-C · English, Simplified Chinese, Traditional Chinese, Japanese, Korean, Arabic
  </p>
  <p>
    <a href="./README.md">中文</a> · <strong>English</strong> · <a href="./README_ja.md">日本語</a> · <a href="./README_ar.md">العربية</a>
  </p>
  <p>
    <a href="#system-compatibility"><img src="https://img.shields.io/badge/Platform-iOS%20%7C%20iPadOS%2016.0%2B-0A84FF?style=flat-square" height="20" /></a>
    <a href="#building-from-source"><img src="https://img.shields.io/badge/Stack-Swift%20%7C%20ObjC-F05138?style=flat-square" height="20" /></a>
    <a href="#disclaimer--license"><img src="https://img.shields.io/badge/License-AGPL--3.0-red?style=flat-square" height="20" /></a>
  </p>
</div>

---

## Overview

**Reloc 1.0.8 (build 28)** is an accessory-level location app for iPhone and iPad. It uses the system `CoreAccessories` framework to create a local virtual accessory and iAP2 endpoint, completes MFi-v3 authentication with credentials you import, and streams NMEA-0183 (`$GPGGA` / `$GPRMC`) so iOS can treat the coordinates as an external GPS accessory.

This document describes the **v1.0.8** source at commit `b0820aec718ca35395d4f125b8dac4dc451429f8` (`CFBundleShortVersionString = 1.0.8`, `CFBundleVersion = 25`). Bundle ID is `dev.reloc.ios`. Minimum OS is iOS / iPadOS 16.0.

The `Reloc-1.0.8.ipa` on the release page is actually **build 28** (4,145,042 bytes, SHA-256 `2378757069e54c0787a8d9703595e469155044ec27f72690e91be14a29cbdc58`); `CFBundleVersion` in this public source tree remains 25. SideStore / AltStore source: `https://raw.githubusercontent.com/hankinsus/MFi-v3/main/source.json` (includes 1.0.9 R69, 1.0.9 R48 and 1.0.8).

Runtime location injection does not need a physical accessory, a pairing file, or a computer. SideStore installation is a separate step and does use the device VPN slot (see [Install with SideStore](#install-with-sidestore)).

---

## Security: credentials stay with the user

Public Reloc builds contain **no** MFi certificate or private key.

- The repository keeps `Reloc/Resources/MFi/` empty except for `.gitkeep`.
- `.gitignore` excludes `*.p7b`, `*.pk8`, `*.pem`, `*.p12`, `*.pfx`, `*.mobileprovision`, and related key files.
- The GitHub Actions workflow `.github/workflows/unsigned-ipa.yml` refuses to build if those filenames are present, and it fails the job if the packaged IPA contains them.
- After SideStore install, import your own certificate and private key in Reloc **Settings → Accessory Credentials**. Imported material is stored in this device’s Keychain (`WhenUnlockedThisDeviceOnly`) and is not exported by the app.

Never commit, attach, or bundle `.p7b`, `.pk8`, `.pem`, `.p12`, or `.mobileprovision` files with the source or the IPA.

---

## What 1.0.8 actually includes

The Map tab in this build is a **fixed pin**. Route drawing, joystick free-roam, and multi-point GPX route import are not offered in the 1.0.8 interface. `reloc://route` returns without starting a track.

| Area | Behavior in 1.0.8 (build 28) |
| :--- | :--- |
| **Tabs** | Floating bar: **Map**, **Logs**, **Settings** |
| **Map pin** | Tap the map, search a place, paste a map link or `lat, lon`, or enter WGS-84 / GCJ-02 coordinates. Terrain elevation is fetched when altitude is left blank. Distance from the real GPS fix is shown; targets beyond 15 km use the long-distance refresh path. |
| **Map controls** | Right-side buttons: **Location Services**, **Saved Places**, **Map Source**, and a compass that follows the real fix while idle or the virtual pin while a session is running. |
| **Session buttons** | **Start Location**, **Update to Here** (after picking a new pin during a session), **Restore Location**. |
| **Maps** | Default Apple Maps (`MapKit`) with Mainland China GCJ-02 ↔ WGS-84 correction. Optional API-key-free **Global Street (Esri)**, **OpenStreetMap**, and **Global Satellite**. |
| **Credentials** | Settings import of a PKCS#7 / X.509 certificate and an unencrypted P-256 private key. Public IPAs ship with none. |
| **Refresh guide** | Picture-in-Picture countdown while you toggle system Location Services. Auto countdown starts at 3 s within 15 km and 6 s beyond 15 km, then steps through 3 / 6 / 10 / 15 / 18 s. Restore uses a 3 s countdown. Settings can force 7, 15, or 30 s. |
| **Wi-Fi Mode** | **Auto**, **On**, or **Off**. Auto uses the **飞行定位服务** Shortcut (Airplane Mode, then Location Services) only when the phone is currently on Wi-Fi and the target is more than 15 km away. |
| **Background** | Native Core Location background mode. Keep-alive does not play silent audio. Set Location permission to **Always** for lock-screen sessions. |
| **Micro-jitter** | Optional ±0.6 m stationary jitter after Core Location confirms the accessory lock. Default is on. |
| **Places** | Saved places with groups, search, and full editing. Recents keep up to 30 entries. JSON backup export / merge import. |
| **GPX** | A GPX file with **one** point can set the map pin. Multi-point route files are rejected. |
| **Logs** | **Logs** tab shows protocol events and a one-shot Core Location report (`Read once`). **Record protocol logs** in Settings turns recording on or off. |
| **Languages** | Follow System, English, 简体中文, 繁體中文, 日本語, 한국어, العربية (RTL). |

---

## System compatibility

| Device / OS | Status | Notes |
| :--- | :---: | :--- |
| iPhone · iOS 16.0+ | Supported | Non-jailbroken devices |
| iPad · iPadOS 16.0+ | Supported | Wi-Fi and cellular iPads |

The virtual accessory channel needs a valid MFi-v3 certificate and matching P-256 private key. Import them after install.

---

## Install with SideStore

Use an **unsigned** Reloc 1.0.8 IPA built from this source (local package or the `Reloc-unsigned-ipa` Actions artifact). Sign and install it with SideStore. You can also download `Reloc-1.0.8.ipa` (build 28) from the [v1.0.8 release](https://github.com/hankinsus/MFi-v3/releases/tag/v1.0.8), or add the source `https://raw.githubusercontent.com/hankinsus/MFi-v3/main/source.json` in SideStore.

1. Turn **Shadowrocket off**. Shadowrocket occupies the iOS VPN slot that SideStore needs.
2. Turn **LocalDevVPN on** and leave it connected.
3. Open SideStore and install or refresh Reloc.
4. Open Reloc. The Map tab shows **Import Accessory Credentials** until a usable certificate and key are present.
5. After Reloc is installed, LocalDevVPN is only required again when SideStore refreshes or reinstalls the app. Reloc’s own location session does not use LocalDevVPN.

If SideStore reports a damaged IPA or a Bundle ID mismatch, copy the IPA again with a desktop browser or Files and confirm the archive is complete before importing it.

---

## Import credentials

1. Open **Settings**.
2. Under **Accessory Credentials**, tap **Choose Certificate** and pick your `.p7b` (also accepted: `.p7c`, `.cer`, `.crt`, `.der`, PEM).
3. Tap **Choose Private Key** and pick the matching unencrypted `.pk8` (also accepted: unencrypted PKCS#8 or SEC1 PEM / `.key`).
4. Reloc checks that the key is P-256 and matches the leaf certificate, then stores both in the Keychain.
5. **Remove Imported Credentials** deletes the Keychain copy.

Each file must be 16 KB or smaller. Encrypted private keys are rejected. Certificate and key must be imported as a matching pair.

Until import succeeds, **Start Location** and Shortcuts fail with a prompt to open Settings.

---

## Usage

1. Allow Location access. For background use, set Reloc to **Always** and keep **Precise Location** on.
2. Add the helper Shortcuts once from Settings: **定位服务** and **飞行定位服务**. The names must stay exactly those Chinese titles.
3. On **Map**, pick a point, search, paste an Amap / Apple Maps / Google Maps link or `latitude, longitude`, or enter coordinates manually.
4. Tap **Start Location**. Reloc authenticates the virtual accessory and streams NMEA.
5. Follow the PiP guide: turn system **Location Services** off, wait for the countdown, then turn it back on. Nearby targets use the **定位服务** Shortcut. Distant targets may use **飞行定位服务** according to **Wi-Fi Mode**.
6. Confirm the card shows **Accessory GPS Active** (`isProducedByAccessory = true`) before switching apps. The **Logs** tab can read one system report with **Read once**.
7. Tap **Restore Location** to stop and return to the device GPS. Restore always opens **定位服务**, never the airplane Shortcut.

Handshake and ACK logs only mean packets reached the virtual accessory. Trust the Map status and the Logs accessory flag.

### Long distance (more than 15 km)

iOS `CLNmeaScreener` compares accessory NMEA with nearby Wi-Fi and cell data. Beyond about 15 km, leave Wi-Fi fully off in **Settings → Wi-Fi** (Control Center only disconnects the current network). Airplane Mode plus Wi-Fi off in Settings is the most stable indoor setup. Optional proxy rules can reject only `gs-loc.apple.com` and `gs-loc-cn.apple.com` if you need to stay online.

---

## Anti-snapback proxy rules

When a proxy is used, reject only the two location-verification hosts. Do not wildcard-block `ls.apple.com`, or Apple Maps tiles, search, and routing stop working.

In Reloc: **Settings → Anti-Snapback Proxy Rules**. Formats include Surge, Shadowrocket, Loon, and Clash / Quantumult X.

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

Turn Shadowrocket **off** while SideStore is installing or refreshing. Turn it back on later only if you actually use those `gs-loc` rules, and only when LocalDevVPN is not needed.

---

## Shortcuts and URL schemes

App Shortcuts registered by 1.0.8:

| Shortcut | What it does |
| :--- | :--- |
| **Start Virtual Location** | Pick a saved place and start a pin session. Until the fix locks, Reloc shows the refresh guide and opens Location Services. |
| **Start Shared Place** | Start from an Amap, Apple Maps, or Google Maps link, or from pasted coordinates. |
| **Stop Virtual Location** | Same as **Restore Location** in the app. |

**Start Location at Coordinates** is an App Intent (latitude, longitude, optional altitude, optional GCJ-02 flag). Search Reloc in the Shortcuts app to add it. Settings also lists it.

Helper Shortcuts (install from Settings; names must stay unchanged):

| Name | Role |
| :--- | :--- |
| **定位服务** | Opens Privacy & Security → Location Services. Used for nearby starts, the Map Location Services button, and every restore. |
| **飞行定位服务** | Turns Airplane Mode on, then opens Location Services. Used for starts more than 15 km away when Wi-Fi Mode requests it. |

URL schemes:

- `reloc://start?lat=...&lon=...&alt=...&name=...&gcj02=0|1&refresh=0|1`
- `reloc://favorite?id=...&name=...&refresh=0|1`
- `reloc://stop?refresh=0|1`
- `reloc://refresh`

`reloc://route` is present as a URL host, and 1.0.8 does not start a saved route from it.

Settings can also copy `prefs:root=Privacy&path=LOCATION` for a custom Open URL action.

---

## Settings map

**Location Options:** NMEA interval 1.0–10.0 s (default 2.0 s), session duration, Mainland China GCJ-02 offset, Micro-Jitter, Wi-Fi Mode, Record protocol logs, Dynamic Island Indicator, PiP Refresh Countdown, Anti-Snapback Proxy Rules, Background Mode.

**Shortcuts:** start / coordinates / stop summaries, add **飞行定位服务**, add **定位服务**, open Apple Shortcuts, copy the Location Services deep link.

**Map & Appearance:** language, appearance, map source, Apple Maps style.

**Accessory Credentials:** choose certificate, choose private key, remove imported credentials.

**Backup & Migration:** export / import a JSON backup of saved places (the archive format can also carry stored routes). Import merges without wiping existing places.

---

## Building from source

### Requirements

- macOS with Xcode
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) if you regenerate the project

Leave `Reloc/Resources/MFi/` empty. Import credentials on the device after install.

The committed Xcode project is `Reloc.xcodeproj`. Version in `project.yml` and `Reloc/Info.plist` is 1.0.8 (25).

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

Package an unsigned IPA:

```bash
rm -rf build/Payload && mkdir -p build/Payload
ditto build/DerivedData/Build/Products/Release-iphoneos/Reloc.app build/Payload/Reloc.app
(cd build && zip -qr Reloc.ipa Payload)
```

### GitHub Actions: unsigned IPA

Workflow file: [`.github/workflows/unsigned-ipa.yml`](.github/workflows/unsigned-ipa.yml)

- Triggers: `workflow_dispatch`, and pushes to `main` or `cursor/**`
- Runner: `macos-15`, Xcode 16.4
- Refuses credential filenames in the checkout
- Runs `Tests/LongJumpLogicTests.swift` and `Tests/MapLinkParserTests.swift`
- Builds Release for `iphoneos` with signing disabled
- Packages `Payload/Reloc.app` as `Reloc.ipa`
- Fails if the IPA contains `.p7b`, `.pk8`, `.pem`, `.p12`, or `.pfx`
- Uploads artifact `Reloc-unsigned-ipa` (90-day retention)

The workflow signs nothing and includes no MFi keys. Install the artifact with SideStore as described above, then import credentials in Settings.

---

## FAQ

<details>
<summary><strong>1. The system location did not change after Start Location.</strong></summary>

NMEA can reach `locationd` before iOS adopts the accessory source. Follow the PiP guide, turn Location Services off until the countdown ends, then turn it back on. Confirm **Accessory GPS Active** on the Map card or `isProducedByAccessory = true` on the Logs tab.
</details>

<details>
<summary><strong>2. Handshake / ACK succeeded, but the map did not move.</strong></summary>

Those logs only prove the virtual accessory channel accepted packets. Use the Map status and the Logs **Read once** report.
</details>

<details>
<summary><strong>3. Apple Maps shows Amap branding in Mainland China.</strong></summary>

Native `MapKit` uses Amap tiles there. Switch Map Source to Global Street, OpenStreetMap, or Global Satellite for WGS-84 tiles.
</details>

<details>
<summary><strong>4. A pin more than 15 km away snaps back.</strong></summary>

Turn Wi-Fi fully off in Settings → Wi-Fi. For a stronger lock, use Airplane Mode and confirm Wi-Fi is still off in Settings. Stay indoors away from windows if the phone’s own GNSS is fighting the accessory fix. Then run the Location Services refresh and wait out the full countdown.
</details>

<details>
<summary><strong>5. Why is the countdown not always 7 seconds?</strong></summary>

Auto mode starts at 3 s within 15 km and 6 s beyond 15 km, then lengthens on later attempts up to 18 s. Restore uses 3 s. Settings can lock the timer at 7, 15, or 30 s. Distant caches often need longer than the first Auto step.
</details>

<details>
<summary><strong>6. Background sessions still stop after a while.</strong></summary>

The virtual accessory lives in the Reloc process. Jetsam, Low Power Mode, and Location permission other than Always can end it. Keep Precise Location on, avoid memory-heavy foreground apps, and reopen Reloc to resume an interrupted session from the Map banner.
</details>

<details>
<summary><strong>7. Start Location asks me to import credentials.</strong></summary>

Public 1.0.8 builds ship with an empty MFi folder. Import your `.p7b` and `.pk8` in Settings after SideStore install.
</details>

<details>
<summary><strong>8. SideStore cannot install while Shadowrocket is connected.</strong></summary>

Turn Shadowrocket off, turn LocalDevVPN on, then install or refresh Reloc in SideStore. Both apps need the VPN slot; they cannot share it during install.
</details>

<details>
<summary><strong>9. The Location Services button opens Shortcuts instead of the Location Services page.</strong></summary>

iOS does not let Reloc flip the Location Services switch. Add the **定位服务** Shortcut from Settings (the name must stay `定位服务`). After that, the Map button and refresh guide can run it. Reloc cannot toggle Location Services by itself.
</details>

<details>
<summary><strong>10. How do I hide the blue location indicator?</strong></summary>

Set Location permission to **Always**, then turn off **Dynamic Island Indicator** in Reloc Settings. While Using permission keeps the indicator visible.
</details>

<details>
<summary><strong>11. There is no Background App Refresh switch.</strong></summary>

Reloc uses background location mode (`UIBackgroundModes`: `location`, plus `audio` for the PiP guide). Keep Location permission on Always.
</details>

<details>
<summary><strong>12. A multi-point GPX file does nothing useful.</strong></summary>

1.0.8 accepts a one-point GPX as a map pin. Route GPX files are rejected with a message that route files are no longer imported.
</details>

<details>
<summary><strong>13. Is iOS 15 supported?</strong></summary>

The deployment target is iOS / iPadOS 16.0.
</details>

<details>
<summary><strong>14. Why was an issue closed without a fix?</strong></summary>

Reloc is for accessory-protocol research, development, and ordinary testing. Check-in, attendance, and policy-bypass requests are closed. Bug reports should include device model, iOS version, and protocol logs.
</details>

---

## Disclaimer and license

This project is for accessory location protocol research, application debugging, and automated testing. You are responsible for local law and the terms of any app you use with it.

Licensed under **GNU Affero General Public License v3.0 (`AGPL-3.0-only`)**. See [LICENSE](./LICENSE). Modified versions that are distributed or offered as a network service must publish corresponding source under AGPL-3.0.
