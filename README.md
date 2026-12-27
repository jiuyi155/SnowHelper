# SnowHelper ❄

**简体中文** | [English](README_EN.md)

**在未越狱的 iPhone 主屏 / 锁屏 / Dock 上复刻越狱插件 Stella 的 3D 降雪效果。**

作者：[GitHub @jiuyi155](https://github.com/jiuyi155)

> ⚠️ 本项目仅供学习、研究与个人设备测试使用。使用前请自行评估风险，建议使用备用机，并提前备份数据。

---

## 🎯 适用机型（仅此一个组合）

| 项目 | 要求 |
| --- | --- |
| 机型 | **iPhone 13（6.1 寸）**，型号标识 `iPhone14,5` |
| 处理器 | Apple A15 / T8110 |
| 系统 | **iOS 27.0（build `24A435`）** |
| 越狱 | **不需要**（免越狱，侧载 IPA 即可） |

启动时会校验 `hw.machine` 与 `kern.osversion`，不匹配会直接提示不支持。

- ❌ 其他 A15 机型（iPhone 13 mini / Pro / Pro Max、iPhone 14 / 14 Plus、iPhone SE 3、iPad mini 6 等）不支持
- ❌ 其它 iOS 版本（27.0.1、27.2、27.2.1 等）不支持
- ❌ 其它处理器（A14 / A16 / A17 / A18 / M 系列）不支持

原因：内核读写与 RemoteCall 的偏移是按 `iPhone14,5 / 24A435` 的内核缓存精确适配的；其机型/版本需要针对各自 kernelcache 重新适配。

---

## ⚠️ 声明与致谢（必读）

1. **使用了 Terminus 内核漏洞利用**
   - 内核读写（ANE HWX parser bug 的 KRW 原语）、沙盒扩展令牌与 SpringBoard RemoteCall 机制来自 **[Revealer-team/Terminus](https://github.com/Revealer-team/Terminus)** 内核漏洞利用项目，本项目基于其 GPLv3 源码修改（适配 `iPhone14,5 / 24A435`、加入 SnowHelper UI 与降雪功能）。
   - 本项目不是独立的新漏洞利用；它依赖 Terminus 的越狱级内核 R/W 能力在 SpringBoard 里通过远程调用完成操作。

2. **对越狱插件 Stella 的移植**
   - 桌面/锁屏/Dock 降雪是对越狱插件 **Stella** 的移植与复刻：
     - 原版：`xyz.cypwn.stella`
     - 中文定制版：`com.dao.stella` 1.1.5（作者 yan，维护 yan & 刀刀）
   - 雪花贴图直接使用原版 `snowflake.png`；`CAEmitterLayer` / `CAEmitterCell` 参数（lifetime / velocity / spin / scale / alpha、line 发射器、宽度系数等）与桌面 / 锁屏 / Dock 分层思路均逆向自 `Stella.dylib` 1.1.5。
   - 本项目与 Stella / Terminus 原作者无隶属关系；原插件及素材版权归原作者所有。

3. **免责声明**
   - 本项目仅用于学习交流，请勿用于任何违法用途。
   - 使用本工具可能遇到 ANE 抽风、需要强制重启等情况，作者不对任何数据丢失、设备异常或其它后果负责。

---

## ✨ 功能（尽量复刻 Stella）

- ❄ **桌面降雪**：`CAEmitterLayer` 挂在 SpringBoard 桌面窗口图层，从屏幕顶部向下飘落
- 🔒 **锁屏降雪**：通过 `SBLockScreenManager` 找到锁屏窗口图层并挂同参数雪层
- ⚓ **Dock 栏降雪**：可选在 Dock 视图图层上单独再挂一层雪（对应原版 `homescreenDockEnabled`）
- 👁 **只在桌面 / 锁屏显示**：雪层属于 SpringBoard 的桌面/锁屏窗口，进入其它 App 自动看不到；`userInteractionEnabled = NO`，不拦截任何触摸、不影响 App 使用
- 🎛 **可调参数**（热更新，无需重启）：
  - 颜色：纯白 / 冰蓝 / 樱粉 / 流金
  - 密度（birthRate）
  - 速度（下落速度）
  - 风力（横向加速度）
  - 雪在图标后方 / 图标前方
  - Dock 栏下雪 开/关
- 🧹 **停止下雪**：移除已挂载的桌面 / 锁屏 / Dock 雪层
- 💾 参数自动保存（UserDefaults），下次打开 App 保留

---

## 📲 安装与使用

1. 从 [Releases](../../releases) 下载最新 `SnowHelper-*.ipa`
2. 使用自签工具（爱思助手 / AltStore / Sideloadly / Xcode 等）签名并安装到设备（Bundle ID：`com.jiuyi155.snowhelper`）
3. 打开 **SnowHelper**，按喜好调节颜色、密度、速度、风力和开关
4. 点击 **「❄ 开始下雪 / 应用」**
   - 期间屏幕会短暂无响应约 30~60 秒（远程调用 SpringBoard 布置雪层），请耐心等待
   - 状态变为“❄ 已下雪！”即完成
5. 返回桌面查看降雪；锁屏同样会有雪；进入其它 App 时雪自动不显示
6. 修改参数后再次点击「开始下雪 / 应用」即可**热更新**（会先移除旧雪层再按新参数重建）
7. 点击「停止下雪」可移除全部雪层

### 已知问题

- 每次布置需要上百次远程调用，每次调用都要做一次 ANE 内核写；ANE 偶发卡死会导致屏幕卡住不响应，此时需要**强制重启**（音量+、音量-，长按电源键约 10 秒），开机等待 1~2 分钟后再重试。
- 刚重启后立即运行偶发 KRW 初始化失败（`zero64 did not reach...`），划掉 App 重开或等一会再试即可。
- 只支持 `iPhone14,5 + 24A435`；其它机型/版本暂不适配。

---

## 🛠 构建方法

环境：macOS + Xcode（iOS SDK 26.x/27.x 工具链），或直接使用 GitHub Actions（`.github/workflows/build.yml`）。

```bash
# 1. 准备你自己的 24A435 kernelcache（从你合法持有的设备固件中提取）
#    放到 resources/kernelcache
# 2. 构建
xcodebuild -project Terminus.xcodeproj -scheme Terminus -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```

> 仓库源码**不包含** Apple 设备固件（`resources/kernelcache` 被忽略）。Release 里的 IPA 是为方便测试而打包的完整包；自行构建时请放置你自己的对应版本 kernelcache，否则 KASLR 缓存不可用、无法运行。

### 目录结构

- `src/` — SnowHelper App（暗黑霓虹圆角 UI，`main.m`、`info.plist`、图标）
- `demo/app/remotecall.m` — RemoteCall 核心 + 下雪实现（`rc_run_snow` + 内嵌原版 `snowflake.png`）
- `demo/app/demo_run.m` / `bridging_header.h` / `remotecall.h` — 入口封装
- `sources/krw/` — Terminus 内核读写引擎（GPLv3，来自上游）
- `resources/` — ANE HWX 模板（来自 Terminus 上游）
- `Terminus.xcodeproj` — Xcode 工程（Bundle ID `com.jiuyi155.snowhelper`）

---

## 📜 许可

- 本项目基于 **Terminus**（GPLv3）修改，整体遵循 **GNU GPL v3**，见 `LICENSE.txt`。
- `Stella` 插件及其 `snowflake.png` 贴图、参数与设计版权归原作者（yan & 刀刀 / `xyz.cypwn.stella` 原作者）所有，本项目仅作兼容复刻与学习研究用途。
- Apple、iPhone 等商标归 Apple Inc. 所有；本项目与 Apple 无关。
