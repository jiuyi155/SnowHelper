# SnowHelper ❄

**English** | [简体中文](README.md)

**Replicates the jailbreak tweak Stella's 3D snowfall on the Home Screen / Lock Screen / Dock of a non-jailbroken iPhone.**

Author: [GitHub @jiuyi155](https://github.com/jiuyi155)

> ⚠️ For learning, research and personal-device testing only. Use at your own risk; a spare device and a backup are recommended.

---

## 🎯 Supported device (exactly one combination)

| Item | Requirement |
| --- | --- |
| Device | **iPhone 13 (6.1")**, model identifier `iPhone14,5` |
| SoC | Apple A15 / T8110 |
| OS | **iOS 27.0 (build `24A435`)** |
| Jailbreak | **Not required** (sideload the IPA) |

The app validates `hw.machine` and `kern.osversion` at launch and reports unsupported on any mismatch.

- ❌ Other A15 devices (iPhone 13 mini / Pro / Pro Max, iPhone 14 / 14 Plus, iPhone SE 3, iPad mini 6, etc.)
- ❌ Other iOS versions (27.0.1, 27.2, 27.2.1, etc.)
- ❌ Other SoCs (A14 / A16 / A17 / A18 / M-series)

Why: the kernel R/W and RemoteCall offsets are precisely calibrated for the `iPhone14,5 / 24A435` kernelcache. Other devices/builds require re-calibration against their own kernelcache.

---

## ⚠️ Credits & Disclaimers (must read)

1. **Built on the Terminus kernel exploit**
   - Kernel read/write (ANE HWX parser bug KRW primitive), sandbox extension tokens and the SpringBoard RemoteCall mechanism come from **[Revealer-team/Terminus](https://github.com/Revealer-team/Terminus)** (GPLv3). This project is a modified fork of that exploit (adapted to `iPhone14,5 / 24A435`, plus the SnowHelper UI and snowfall feature).
   - This is **not** a new independent exploit; it relies on Terminus's kernel R/W capability to drive SpringBoard through remote calls.

2. **A port of the jailbreak tweak Stella**
   - The Home Screen / Lock Screen / Dock snowfall is a port/replication of the jailbreak tweak **Stella**:
     - Original: `xyz.cypwn.stella`
     - Chinese customized version: `com.dao.stella` 1.1.5 (author yan, maintained by yan & 刀刀)
   - It uses Stella's original `snowflake.png` texture; the `CAEmitterLayer` / `CAEmitterCell` parameters (lifetime / velocity / spin / scale / alpha, line emitter, width factors) and the home / lock screen / dock layering were reverse-engineered from `Stella.dylib` 1.1.5.
   - This project is not affiliated with the Stella or Terminus authors; all rights to the original tweak and assets belong to their respective authors.

3. **Disclaimer**
   - For study and research only. Do not use for any unlawful purpose.
   - ANE hiccups can freeze the screen and require a force reboot; the author is not responsible for data loss, device issues or any other consequences.

---

## ✨ Features (as close to Stella as possible)

- ❄ **Home Screen snow**: a `CAEmitterLayer` attached to SpringBoard's home-screen window layer, falling downward from the top edge
- 🔒 **Lock Screen snow**: locates the lock screen window layer via `SBLockScreenManager` and attaches an emitter with the same parameters
- ⚓ **Dock snow**: optional extra emitter on the Dock view layer (Stella's `homescreenDockEnabled`)
- 👁 **Home/Lock screen only**: layers live inside SpringBoard's home/lock windows, so they disappear when any app is in the foreground; `userInteractionEnabled = NO` so touches are never blocked and apps are unaffected
- 🎛 **Live-tunable parameters** (hot update, no respring):
  - Color: white / ice blue / cherry pink / gold
  - Density (birthRate)
  - Speed (fall velocity)
  - Wind (horizontal acceleration)
  - Snow behind icons / above icons
  - Dock snow on/off
- 🧹 **Stop snowing**: removes all attached home / lock / dock layers
- 💾 Settings persist via UserDefaults

---

## 📲 Install & Usage

1. Download the latest `SnowHelper-*.ipa` from [Releases](../../releases)
2. Sign and install with a sideloading tool (AltStore / Sideloadly / Xcode etc.). Bundle ID: `com.jiuyi155.snowhelper`
3. Open **SnowHelper**, adjust color / density / speed / wind / switches
4. Tap **"❄ 开始下雪 / 应用"** (Start Snow / Apply)
   - The screen may be unresponsive for ~30-60 s while SpringBoard is being driven remotely — wait patiently
   - Wait until the status shows "❄ 已下雪！"
5. Go back to the Home Screen to see the snow; the Lock Screen also snows; snow disappears when you open any app
6. Change parameters and tap Apply again to **hot-update** (old layers are removed, new ones installed)
7. Tap "停止下雪" (Stop Snow) to remove everything

### Known issues

- Setup makes ~120 remote calls, each requiring one ANE kernel write; an occasional ANE hang freezes the screen. If that happens, **force reboot** (Vol+, Vol-, hold Power ~10 s), wait 1-2 minutes and retry.
- Right after reboot, KRW init may occasionally fail (`zero64 did not reach...`); kill and relaunch the app or wait a bit.
- Supported only on `iPhone14,5 + 24A435`.

---

## 🛠 Building

Requirements: macOS + Xcode (iOS SDK 26.x/27.x), or use GitHub Actions (`.github/workflows/build.yml`).

```bash
# 1. Put your own 24A435 kernelcache (extracted from firmware you legally own)
#    at resources/kernelcache
# 2. Build
xcodebuild -project Terminus.xcodeproj -scheme Terminus -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```

> The source repository does **not** include Apple device firmware (`resources/kernelcache` is ignored). The IPA attached to Releases is a complete package for convenience; when building yourself, supply your own matching kernelcache, otherwise the KASLR cache is unavailable and the tool cannot run.

### Layout

- `src/` — SnowHelper app (dark-neon rounded UI, `main.m`, `info.plist`, icon)
- `demo/app/remotecall.m` — RemoteCall core + snowfall implementation (`rc_run_snow` + embedded original `snowflake.png`)
- `demo/app/demo_run.m` / `bridging_header.h` / `remotecall.h` — entry wrappers
- `sources/krw/` — Terminus kernel R/W engine (GPLv3, from upstream)
- `resources/` — ANE HWX templates (from Terminus upstream)
- `Terminus.xcodeproj` — Xcode project (Bundle ID `com.jiuyi155.snowhelper`)

---

## 📜 License

- Based on **Terminus** (GPLv3) and distributed under **GNU GPL v3**; see `LICENSE.txt`.
- `Stella`, its `snowflake.png` texture, parameters and design belong to their original authors (yan & 刀刀 / the original `xyz.cypwn.stella` author); this project is for compatible replication and study only.
- Apple, iPhone and related marks belong to Apple Inc. This project is not affiliated with Apple.
