<div align="center">
  <img src="docs/icon.png" alt="Reloc Icon" width="96" height="96" />
  <h1>Reloc</h1>
  <p><strong>On-Device Virtual Accessory GPS Location Simulator for iPhone &amp; iPad</strong></p>
  <p>
    Built with Swift &amp; Objective-C · 6 Languages (English, Simplified/Traditional Chinese, Japanese, Korean, Arabic) · Accessory-Level Location Injection via Native Virtual Accessory
  </p>
  <p>
    <a href="./README.md">中文</a> · <strong>English</strong> · <a href="./README_ja.md">日本語</a> · <a href="./README_ar.md">العربية</a>
  </p>
  <p>
    <a href="#system-compatibility"><img src="https://img.shields.io/badge/Platform-iOS%20%7C%20iPadOS%2016.0%2B-0A84FF?style=flat-square" height="20" /></a>
    <a href="#source-version-on-main"><img src="https://img.shields.io/badge/main-1.0.7%20(8)-0A84FF?style=flat-square" height="20" /></a>
    <a href="#building-from-source"><img src="https://img.shields.io/badge/Stack-Swift%20%7C%20ObjC-F05138?style=flat-square" height="20" /></a>
    <a href="#disclaimer--license"><img src="https://img.shields.io/badge/License-AGPL--3.0-red?style=flat-square" height="20" /></a>
  </p>
</div>

---

## Overview

**Reloc** is a standalone, accessory-level GPS location simulator that runs on iPhone and iPad. Using the system `CoreAccessories` framework, Reloc creates a local virtual accessory connection and iAP2 endpoint on the device, completes iAP2 link synchronization and MFi-v3 authentication, and streams NMEA-0183 (`$GPGGA` / `$GPRMC`) sentences so iOS can accept live coordinates as a standard external GPS accessory.

**No physical accessory, no PC/Mac, no device pairing file, no loopback proxy/VPN, and no Wi-Fi are required.** Location injection works standalone over cellular data.

The public source tree on `main` does **not** include MFi certificates or private keys. After you install a build with SideStore (or another sideload signer), import your own credentials in Reloc **Settings**.

> **Project Status**: Core feature development for Reloc is essentially complete. Later updates are limited to essential bug fixes and system compatibility maintenance as needed.

---

## Source version on `main`

These documents describe the **`main` branch** of this repository. Version strings were read from the source on `main`:

| Field | Value on `main` |
| :--- | :--- |
| Display name | `Reloc` |
| Bundle ID | `dev.reloc.ios` |
| `CFBundleShortVersionString` | **`1.0.7`** (`Reloc/Info.plist` and `project.yml`) |
| `CFBundleVersion` | **`8`** |
| Minimum OS | iOS / iPadOS **16.0** |
| Bottom tabs | **Location** / **Settings** / **Diagnostics** |
| Location modes | **Pin** / **Route** / **Joystick** |
| GitHub Actions workflow | **None** on `main`. Build locally with XcodeGen and `xcodebuild`. |

The GitHub Release titled **v1.0.8** is tagged on a later commit that is **not** the current `main` tip. This README follows `main` only. Features that exist only on later unmerged branches are omitted.

---

## Key Features

| Module | Capabilities |
| :--- | :--- |
| **Accessory credentials** | Public builds ship with an empty `Reloc/Resources/MFi/` folder (`.gitkeep` only). After install, import your own PKCS#7 / X.509 certificate and unencrypted P-256 private key in **Settings → Accessory Credentials**. Imported material is stored in the device Keychain (`WhenUnlockedThisDeviceOnly`) and is preferred over any credentials bundled in a private rebuild. |
| **Fixed Pin Location** | Tap-to-pick on the map, live viewport-scoped search suggestions (Apple `MKLocalSearch` + OpenStreetMap Nominatim fallback), manual WGS-84 / GCJ-02 coordinate and altitude entry, automatic terrain elevation lookup, reverse geocoding, distance-from-real-GPS readout with a >15 km warning, and hot-swap of the target pin during an active session. |
| **Route Simulation** | **Road Routing** (multi-waypoint road snapping with long-press drag), **Freehand Drawing** (single-finger track/park loops with automatic closure near the start), and **GPX Import/Export** (GPX 1.0/1.1). **Mid-Route Start** lets you drag the start progress slider. Walk / Run / Cycle / Drive presets, live speed and **pace (`min/km`)**, realistic pace fluctuation and corner deceleration, optional brief traffic-light/rest stops, Single / Round Trip / Closed Loop, and auto-stop by target distance or lap count. |
| **Virtual Joystick** | **360° floating virtual joystick** free-roam mode with real-time steering, 4 speed presets plus continuous adjustment (0.5–25 m/s), and **heading-locked auto-cruise**. |
| **Multi-Source Maps & Datum** | Default **Apple Maps (`MapKit`)** with Mainland China polygon GCJ-02 ↔ WGS-84 correction (zero shift in HK/MO/TW and overseas). API-key-free WGS-84 tiles: **Esri Global Street / OpenStreetMap / Esri Global Satellite**. Optional ±0.6 m micro-jitter and a toggle for the Dynamic Island / status-bar location indicator. |
| **On-Device Channel & Anti-Snapback** | Exponential-backoff reconnection if the virtual accessory disconnects. **1-Tap Refresh Location Services** with a floating PiP countdown (Auto 7s/18s, or 7s/15s/30s). Built-in anti-snapback proxy rules for Surge / Shadowrocket / Loon / Clash (blocks only `gs-loc`). A **Long-Distance Teleport** checklist appears when the target is more than about 15 km from the real position. |
| **Background Keep-Alive** | Native background location mode (`UIBackgroundModes: location`), with no silent-audio keep-alive. Event-driven loop, monotonic clocks, and automatic recovery from transient disconnects. `UIBackgroundModes` also lists `audio` because the PiP refresh guide uses AVKit. |
| **Shortcuts & Automation** | Four App Intents: **Start Virtual Location**, **Start Saved Route**, **Start Location at Coordinates** (WGS-84 / GCJ-02), and **Stop Virtual Location**. The Shortcuts gallery suggestions currently expose Start Virtual Location, Start Saved Route, and Stop Virtual Location. URL schemes: `reloc://start`, `reloc://route`, `reloc://favorite`, `reloc://stop`, and `reloc://refresh`. |
| **Data & Diagnostics** | Saved places with group tags, keyword search, and full editing. JSON full-library backup with deduplicated merge import. Six UI languages plus Follow System, including Arabic RTL. Live `CoreLocation` telemetry and protocol logs on the **Diagnostics** tab. |

---

## Comparison with Other Location Solutions

Common standalone, non-jailbreak iOS location tools fall into three approaches: **On-Device Virtual Accessory (Reloc)**, **MitM Network-Location Rewriting (MitM-based Wloc)**, and **Developer Location Simulation (RoamControl, etc.)**.

| Dimension | Reloc (Virtual Accessory) | MitM-Based Wloc (Network Rewriting) | RoamControl (Developer Simulation) |
| :--- | :--- | :--- | :--- |
| **Underlying Mechanism** | Creates a local virtual accessory and iAP2 endpoint via `CoreAccessories`, completes MFi-v3 authentication, and streams NMEA-0183 (`$GPGGA` / `$GPRMC`) | Decrypts `gs-loc` (`/clls/wloc`) over HTTPS via a proxy module or local Packet Tunnel (MitM) and rewrites returned Wi-Fi / cell-tower coordinates | Uses a `LocalDevVPN` loopback tunnel and device pairing to invoke iOS's developer location-simulation service (same path as Xcode `Simulate Location`) |
| **Prerequisites** | Signed app install, then **your own MFi-v3 credentials imported in Settings**. No PC/Mac, pairing file, VPN/loopback proxy, or CA certificate. Works standalone over cellular. | Requires a third-party proxy app (Surge / Shadowrocket / Loon / Quantumult X, etc.) or built-in Packet Tunnel, plus **installing and fully trusting a custom root CA certificate** | Requires installing and connecting **`LocalDevVPN`** and completing device pairing (some OS versions require a computer for initial pairing) |
| **VPN Slot Usage** | **None** for the accessory channel itself. Distances within 15 km need no proxy. Optional long-distance anti-snapback rules reuse your existing proxy. | **Occupied** (relies on a proxy app or Packet Tunnel to intercept traffic) | **Occupied** (requires keeping the `LocalDevVPN` tunnel active) |
| **`CoreLocation` Source Flags** | `isProducedByAccessory = true`<br>`isSimulatedBySoftware = false` (standard external GPS accessory) | `isProducedByAccessory = false`<br>`isSimulatedBySoftware = false` (regular network location) | `isProducedByAccessory = false`<br>`isSimulatedBySoftware = true` (explicitly flagged as software-simulated) |
| **Trust Asset Version `1014` Impact** | **Unaffected** (no HTTPS MitM decryption; optional anti-snapback rules only `REJECT` requests) | **Broken on Trust Asset Version `1014`; works on earlier versions** | **Unaffected** (does not rely on `gs-loc` MitM decryption) |
| **Main Limitations** | Requires sideloading/signing and user-imported MFi credentials. Distances >15 km are subject to `CLNmeaScreener`. Background execution is subject to Jetsam. | **MitM fails on Trust Asset Version `1014`**. Persistent `locationd` caches on newer iOS builds often require Airplane Mode or a reboot to clear. | Requires maintaining device pairing state and the `LocalDevVPN` tunnel; carries `isSimulatedBySoftware = true`. |

---

## System Compatibility

| Device / OS | Status | Notes |
| :--- | :---: | :--- |
| **iPhone · iOS 16.0+** | Supported | Deployment target is iOS 16.0. `TARGETED_DEVICE_FAMILY` includes iPhone and iPad. |
| **iPad · iPadOS 16.0+** | Supported | Wi-Fi and Cellular iPad. iPad orientations include portrait upside-down. |

The local virtual accessory channel needs valid **MFi-v3** credentials to pass system accessory authentication. Import them after install.

---

## Install with SideStore and import credentials

Public source on `main` contains **no** `certificate.p7b`, `identity.pk8`, `.pem`, `.p12`, or `.mobileprovision` files. `Reloc/Resources/MFi/` holds only `.gitkeep`. Those credential and signing files are gitignored and must never be committed.

1. Build an unsigned IPA from this source tree (see [Building from Source](#building-from-source)), or install a build you produced yourself.
2. Sign and install the IPA with **SideStore** (or another sideload signer). Bundle ID: `dev.reloc.ios`. Display name: `Reloc`.
3. Open Reloc. If no credentials are present, the Location tab shows **Import Accessory Credentials**. Tap **Open Settings**, or open the **Settings** tab yourself. The first section is **Accessory Credentials**.
4. Import your own certificate and matching private key using any of:
   - **Choose Certificate**, then **Choose Private Key**
   - **Import Zip or PEM** (a zip that contains both files, or a PEM that contains both)
   - **Paste PEM**
5. Reloc checks that the file contains a non-CA P-256 leaf certificate, that the private key is an unencrypted P-256 key in PKCS#8 or SEC1 form (including a compact 67-byte PKCS#8 key that holds only the scalar), and that the key matches the certificate public key. Encrypted private keys are rejected.
6. After a successful import, the source reads **Imported on this device**. Subject, serial, and UTC validity are shown. The certificate and key stay in this device's Keychain and are never exported by the app.
7. Start a location only after credentials are available. Shortcuts also refuse to start when the MFi signer is not ready.

Accepted certificate inputs include `.p7b` / `.p7c` / `.cer` / `.crt` / `.der` / PEM. Accepted key inputs include unencrypted `.pk8` / `.key` / PEM (`PRIVATE KEY` or `EC PRIVATE KEY`). Each certificate or key file must be 16 KB or smaller. A zip bundle must be 64 KB or smaller.

**Remove Imported Credentials** deletes the Keychain copy. A private rebuild that still contains bundled files then falls back to those bundled credentials. The public `main` tree has no bundled credentials, so removing the import leaves the signer unavailable until you import again.

Keep your certificate and private key private. Do not paste them into issues, pull requests, or the repository.

---

## Usage

1. Import MFi credentials as described above, and grant Reloc Location permission. **Always** is recommended for background sessions.
2. Open the **Location** tab. Choose **Pin**, **Route**, or **Joystick**.
3. For a pin: tap the map, search, or enter WGS-84 / GCJ-02 coordinates. Terrain elevation is fetched automatically and can be edited. Tap **Start Location**.
4. If the target is more than about 15 km from the real position, Reloc shows the **Long-Distance Teleport** checklist before starting. Follow it, then continue.
5. If the system location does not switch, tap **1-Tap Refresh Location Services (PiP Guide)** and follow the floating prompt: turn system **Location Services** off, wait for the countdown, then turn it back on.
6. Confirm adoption on the home card (**Accessory GPS Active**) or on **Diagnostics** (`isProducedByAccessory = true`). Handshake and ACK logs only show that packets reached the virtual accessory channel.
7. During a session you can browse the map and tap **Update to Here** to move the pin. Stop with **Stop & Restore**. If iOS still caches the previous position, run the guided restore refresh.

> **Long-Distance Notice (>15 km)**: Pins and routes within 15 km work with normal Wi-Fi and cellular enabled. Beyond about 15 km, iOS `CLNmeaScreener` compares accessory NMEA with nearby Wi-Fi and cell scans. Use the in-app checklist: turn Wi-Fi completely off in **Settings → Wi-Fi** (Control Center only disconnects the current network), stay indoors away from windows, refresh Location Services, and optionally enable the [Anti-Snapback Proxy Rules](#anti-snapback-proxy-rules). Airplane Mode plus Wi-Fi off in Settings is the most reliable setup.

---

## Long-Distance Teleport Checklist

When you start a pin, route, or joystick session, or update the pin, and the target is more than about 15 km from the real position, Reloc presents **Long-Distance Teleport**. The same sheet can be opened from the >15 km warning banner (**Checklist**). If a live fix snaps back to the real position, Reloc shows **Location Snapped Back** and resends the target.

The checklist asks you to:

1. Turn Wi-Fi completely **OFF** in **Settings → Wi-Fi**.
2. For the most reliable result, turn Airplane Mode on, then confirm Wi-Fi is still off under Settings.
3. Stay indoors, away from windows, so the phone's own GNSS does not override a far accessory fix.
4. If the pin snaps back, use Reloc's Location Services refresh and leave services off until the countdown ends.
5. To stay online, reject only `gs-loc.apple.com` and `gs-loc-cn.apple.com` in your proxy.

You can continue after Wi-Fi is off, or choose **Continue Anyway**. Changing NMEA text cannot override a live Wi-Fi scan.

On a long jump, Reloc keeps live samples as valid fixes, re-establishes the iAP2 session when the step leaves the screening radius, and warms up at the destination with a cold-start satellite/HDOP ramp.

---

## Anti-Snapback Proxy Rules

When simulating coordinates **>15 km** away from your real position, iOS `locationd` queries `gs-loc.apple.com` and `gs-loc-cn.apple.com` to cross-check nearby Wi-Fi networks and cell towers. That check can cause `CLNmeaScreener` to reject incoming NMEA, freeze dead reckoning, or snap back.

Rejecting (`REJECT`) only these two domains improves long-distance stability while internet connectivity stays active. Copy or export module files in Reloc under **Settings → Anti-Snapback Proxy Rules**, from the **Proxy Rules** button on the >15 km banner, or from the long-distance checklist. Formats on `main`: Surge, Shadowrocket, Loon, and Clash.

**Surge (`.sgmodule`) / Shadowrocket (`.module`) / Loon (`.plugin`)**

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

**Quantumult X** (add manually; the in-app exporter on `main` covers Surge / Shadowrocket / Loon / Clash)

```ini
[filter_local]
host, gs-loc.apple.com, reject
host, gs-loc-cn.apple.com, reject
```

Block **only** `gs-loc.apple.com` and `gs-loc-cn.apple.com`. A wildcard block of `ls.apple.com` breaks Apple Maps tiles, place search, and road routing. After enabling the rules, run one **1-Tap Refresh Location Services** cycle to flush stale cache. Proxy rules help only when the proxy actually captures `locationd` traffic. On-device Wi-Fi/cell caches and the phone's own GNSS can still cause snapback.

---

## Shortcuts

Reloc defines four App Intents. Each start intent requires imported (or privately bundled) MFi credentials and Location permission.

| Action | Description |
| :--- | :--- |
| **Start Virtual Location** | Pick a saved favorite → start virtual accessory GPS → optionally show the PiP refresh guide and open Location Services. Returns `prefs:root=Privacy&path=LOCATION`. |
| **Start Saved Route** | Load and start a saved route, with the same optional PiP guide and Location Services jump. |
| **Start Location at Coordinates** | Pass latitude, longitude, optional altitude and place name, and a GCJ-02 flag. Available as a Reloc action in the Shortcuts editor. |
| **Stop Virtual Location** | Disconnect the virtual accessory → optionally show the restore PiP countdown and open Location Services. |

The `RelocAppShortcuts` provider currently registers Siri / gallery phrases for **Start Virtual Location**, **Start Saved Route**, and **Stop Virtual Location**. Search Reloc in the Shortcuts app to add actions. **Settings → Shortcuts** lists all four intents, opens the Shortcuts app, and copies `prefs:root=Privacy&path=LOCATION`.

URL schemes (`reloc://`):

| URL | Effect |
| :--- | :--- |
| `reloc://start?lat=...&lon=...&alt=...&name=...&gcj02=0\|1&refresh=0\|1` | Start a pin at the given coordinates |
| `reloc://favorite?id=...&name=...&refresh=0\|1` | Start a saved favorite |
| `reloc://route?id=...&name=...&speed=...&refresh=0\|1` | Start a saved route |
| `reloc://stop?refresh=0\|1` | Stop and restore |
| `reloc://refresh` | Launch the Location Services refresh guide |

Set Reloc's Location permission to **Always** for background stability when switching apps or locking the screen.

---

## Building from Source

### Requirements

- macOS with Xcode 15 or later (`project.yml` records `xcodeVersion: "15.0"`)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

The project is Swift + Objective-C. `main` has **no** `.github/workflows` unsigned-IPA job.

### 1. Credentials stay out of the repository

Do **not** commit MFi credentials or signing files, including:

- `.p7b`, `.pk8`, `.pem`, `.p12`, `.pfx`, `.key`, `.cer`, `.crt`, `.der`
- `.mobileprovision`, `.provisionprofile`

`.gitignore` already excludes `Reloc/Resources/MFi/*` except `.gitkeep`, plus those extensions.

A public build does not need credentials at compile time. Users import them after SideStore install.

Optional private rebuild: place your own files at `Reloc/Resources/MFi/certificate.p7b` and `Reloc/Resources/MFi/identity.pk8` on the build machine only. Imported Keychain credentials still take priority over bundled files.

### 2. Generate Project & Build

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

### 3. Package Unsigned IPA

```bash
rm -rf build/Payload && mkdir -p build/Payload
ditto build/DerivedData/Build/Products/Release-iphoneos/Reloc.app build/Payload/Reloc.app
(cd build && zip -qr Reloc.ipa Payload)
```

Confirm the IPA does not contain `certificate.p7b` or `identity.pk8`. Sign `build/Reloc.ipa` with SideStore or your own signing identity. After install, import credentials in Settings.

Logic tests that do not need UIKit can be compiled on a machine with Swift:

```bash
swiftc -parse-as-library -o /tmp/mfi-credential-tests \
  Tests/MFiCredentialLogicTests.swift Reloc/Core/Swift/MFiCredentialLogic.swift
/tmp/mfi-credential-tests

swiftc -parse-as-library -o /tmp/long-jump-tests \
  Tests/LongJumpLogicTests.swift Reloc/Core/Swift/LongJumpPlanner.swift
/tmp/long-jump-tests
```

---

## Settings on `main`

The **Settings** tab contains, in order:

1. **Accessory Credentials** — import, inspect, paste, or remove credentials
2. **Location Options** — NMEA interval (1.0–10.0 s, step 0.5), session duration, GCJ-02 correction, micro-jitter, Dynamic Island indicator, PiP refresh countdown (Auto 7s/18s, 7s, 15s, 30s), anti-snapback proxy rules, background mode hint
3. **Shortcuts** — the four intents, open Shortcuts, copy the Location Services deep link
4. **Map & Appearance** — language (Follow System, English, 简体中文, 繁體中文, 日本語, 한국어, العربية), appearance, map source, Apple Maps style
5. **Backup** — export / import JSON backup or GPX

---

## FAQ

<details>
<summary><strong>1. Why doesn't the system location switch or restore immediately after starting/stopping?</strong></summary>

Even after NMEA reaches `locationd`, iOS applies source screening and location caching.

- **Not switching after Start**: Tap **1-Tap Refresh Location Services (PiP Guide)**, turn system Location Services OFF for the countdown, then turn it back ON.
- **Stuck at old position after Stop**: Reloc releases the virtual accessory endpoint. If weak indoor signal causes iOS to retain the previous cache, run the guided restore refresh.
</details>

<details>
<summary><strong>2. Protocol logs show successful handshake / ACK, yet the map position hasn't changed?</strong></summary>

iAP2 handshake and NMEA ACK only confirm that sentences were delivered to the local virtual accessory channel. Check the home status card and the live `CoreLocation` readout (`isProducedByAccessory = true`) on the **Diagnostics** tab, and refresh Location Services when needed.
</details>

<details>
<summary><strong>3. Why does default Apple Maps display "Amap (高德地图)" in Mainland China?</strong></summary>

Due to Mainland China mapping regulations, native iOS `MapKit` renders Amap basemaps there. For international WGS-84 tiles, switch to **Global Street (Esri) / OpenStreetMap / Global Satellite** via the map layer button or **Settings**.
</details>

<details>
<summary><strong>4. Why does route simulation not start moving, stall, or snap back mid-route?</strong></summary>

1. **Waiting for initial start lock**: Reloc streams high-rate NMEA at the start point until `CoreLocation` confirms `isProducedByAccessory = true` within `< 25 m`. If it stays on "Waiting for start point lock…", refresh Location Services first.
2. **iOS `CLNmeaScreener` long-distance screening**: within 15 km, movement works with Wi-Fi and cellular enabled. Beyond 15 km, follow the [Long-Distance Teleport Checklist](#long-distance-teleport-checklist) and optionally enable [Anti-Snapback Proxy Rules](#anti-snapback-proxy-rules).
</details>

<details>
<summary><strong>5. Why doesn't a long-distance location take effect even after refreshing?</strong></summary>

The default **7-second** countdown is tuned for nearby switches. Auto mode uses **18 seconds** when the target is distant. You can also set 15 s or 30 s in Settings. On large jumps, turn Location Services OFF again and wait longer (15–30 seconds, or 45–60 seconds if needed) before re-enabling. If local networks still interfere, turn Wi-Fi completely OFF in **Settings → Wi-Fi** or enable Airplane Mode.
</details>

<details>
<summary><strong>6. Why can't Reloc run indefinitely in the background?</strong></summary>

The virtual accessory channel runs inside the app process and is subject to non-jailbroken iOS background limits.

1. **Jetsam**: heavy foreground apps may cause iOS to terminate Reloc; the accessory then disconnects.
2. **Permission and sleep**: keep Location permission on **Always**, with Precise Location enabled. Low Power Mode can suspend background location.
3. **Periodic network re-checks**: long-distance sessions can snap back unless Wi-Fi is fully off or anti-snapback rules are effective.

If iOS reclaims the process, reopen Reloc and tap **Resume** on the home banner.
</details>

<details>
<summary><strong>7. Why does a far-away static fix still log <code>dead_reckoning_screening_block</code> with <code>gs-loc</code> rules enabled?</strong></summary>

`dead_reckoning_screening_block` is Reloc's detector for `CLNmeaScreener` rejecting accessory NMEA. `locationd` then coasts on dead reckoning while vertical accuracy inflates, then falls back to real GPS. Both static pins and routes go through the same >15 km check.

Blocking `gs-loc` stops new network tile fetches. Offline caches, a system daemon bypassing the proxy, and indoor/outdoor GNSS can still trigger screening. Turn Wi-Fi completely OFF in **Settings → Wi-Fi**. For maximum stability, combine Airplane Mode with Wi-Fi OFF in Settings, indoors, away from strong satellite reception.
</details>

<details>
<summary><strong>8. SideStore or another signer reports a corrupted IPA or a Bundle ID mismatch?</strong></summary>

Copy the IPA again from the machine that built it, confirm the archive opens and contains `Payload/Reloc.app`, then import it into SideStore. The expected Bundle ID is `dev.reloc.ios`. After a successful install, import your MFi credentials in Settings before starting a location.
</details>

<details>
<summary><strong>9. Why does "1-Tap Refresh" open the main Settings page instead of Location Services?</strong></summary>

Non-jailbroken iOS does not allow a third-party app to toggle the system Location Services master switch. Starting with iOS 18, in-app buttons often open Settings rather than the Location Services sub-page. Use Reloc's Shortcuts, or copy `prefs:root=Privacy&path=LOCATION` from **Settings → Shortcuts** and open that URL from the Shortcuts app.
</details>

<details>
<summary><strong>10. Where do MFi-v3 credentials come from? Why is there no Pairing tab? Does cellular work?</strong></summary>

- **You import your own credentials after install.** Public `main` builds do not bundle `certificate.p7b` or `identity.pk8`. After SideStore install, open **Settings → Accessory Credentials** and import the certificate and matching unencrypted P-256 private key. Reloc does not ship, download, or publish those files.
- **No pairing or VPN since the on-device virtual accessory architecture.** Tabs are **Location / Settings / Diagnostics**. Pairing files, a computer, LocalDevVPN, and a loopback tunnel are not used.
- **Cellular works.** The accessory channel runs on-device over 4G/5G with no Wi-Fi required. Long-distance sessions still need the Wi-Fi screening checklist above.
</details>

<details>
<summary><strong>11. How do I hide the blue status bar / Dynamic Island location pill? Why is there no Background App Refresh toggle?</strong></summary>

- Set Location permission to **Always**, then turn OFF **Dynamic Island Indicator** in Reloc **Settings**. iOS keeps the indicator when permission is only While Using.
- Reloc uses native background location mode (`UIBackgroundModes: location`). Background App Refresh is not required.
</details>

<details>
<summary><strong>12. Importing GPX or JSON backups does nothing?</strong></summary>

Reloc uses UIKit `UIDocumentPickerViewController` in copy mode, registers `.gpx` / `.xml` / `.json`, and detects format by extension and content. In-app picking and sharing from Files or AirDrop copy the file into the sandbox. Stop an active route before importing a new GPX route. Credential files use a separate picker under **Settings → Accessory Credentials**.
</details>

<details>
<summary><strong>13. Are iOS 15 or jailbroken / TrollStore devices supported?</strong></summary>

Reloc requires **iOS / iPadOS 16.0 or later**.
</details>

<details>
<summary><strong>14. Why doesn't Reloc work in certain third-party apps, or why was my issue closed?</strong></summary>

Reloc is intended for accessory location protocol research, development debugging, and standard testing. Check-in/attendance scenarios, risk-control bypasses, and uses that violate applicable rules or third-party terms are unsupported. When reporting a protocol or app bug, include device model, iOS version, and protocol logs. Never attach MFi certificates or private keys.
</details>

<details>
<summary><strong>15. Start Location fails because MFi credentials are missing?</strong></summary>

The Location tab shows **Import Accessory Credentials** when the signer is not ready. Open **Settings**, import a matching certificate and private key, and confirm the source is **Imported on this device**. Shortcuts throw the same missing-credential error until import succeeds.
</details>

---

## Disclaimer & License

> **Disclaimer**: This project is strictly intended for accessory location protocol research, application debugging, and automated testing. Users are solely responsible for complying with applicable local laws, regulations, and the terms of service of any target applications. Users are also responsible for any MFi credentials they import. This repository does not include those credentials.

Licensed under the **GNU Affero General Public License v3.0 (`AGPL-3.0-only`)**. See [LICENSE](./LICENSE) for full terms. Any modified version distributed or offered as a network service must publish its complete corresponding source code under AGPL-3.0.
