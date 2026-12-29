# 白条助手 (BaitiaoHelper)

作者：GitHub [@jiuyi155](https://github.com/jiuyi155)

独立 App，用来隐藏 / 恢复 iPhone 底部小白条（Home Indicator），
或者把小白条换成一根玉米棒（玉米条模式）。
不放进 SnowHelper，单独一个应用、单独一个 bundle id
（`com.jiuyi155.baitiaohelper`），可以和 SnowHelper 共存。

## 支持机型

目前仅验证：iPhone 13（iPhone14,5）+ iOS 27.0（24A435）。
底层 KRW 引擎带有其他机型的 profile，但隐藏小白条链路未在其他机型实测，暂不宣称支持。

## 界面

深空渐变 + 光晕背景、毛玻璃卡片里的手机预览（小白条会随真实状态淡出/淡入）、渐变主按钮，底部有可点开的作者署名「GitHub @jiuyi155」。

## 原理

小白条不是各个 App 自己画的，而是 SpringBoard 里的
`SBHomeGrabberView`（里面包着 `MTLumaDodgePillView`）。
所以本 App 复用 SnowHelper 的 Terminus KRW + RemoteCall 引擎进
SpringBoard，遍历它的 windows / subviews，用运行时类查找
（`objc_getClass`，不写死 userland 偏移）找到所有
`SBHomeGrabberView`，`setHidden:` + layer opacity 隐藏。

玉米条模式（action 2）：grabber 本身保持可见，App 把透明底的
`cornbar.png`（720×113）经 Documents + sandbox read extension 送进
SpringBoard（和雪花同一条传输链路），在每个 `SBHomeGrabberView`
上居中贴一个带 tag `0xC04B` 的 `UIImageView` 盖住原 pill，宽度按
grabber bounds 缩放（150–210pt）。点「隐藏」或「恢复」会先移除
这个带 tag 的玉米视图，再执行隐藏/恢复，所以三种状态可以任意切换。

状态存在 SpringBoard 进程里，所以锁屏 / 解锁不用重新套用；
只有 respring 或重启之后需要再点一次。

内核偏移沿用 SnowHelper 已在 24A435 kernelcache 里二进制验证过的
那组，运行时加 slide，不需要在手机上逐个实测。

## 构建

GitHub Actions 云构建（`.github/workflows/build.yml`），产物是
未签名的 `BaitiaoHelper.ipa`（artifact 名 `BaitiaoHelper-ipa`），
用 ESign / 全能签签名安装即可。

二进制资源（`.hwx` 模板、图标）在仓库里以 base64 文本存放
（`*.b64`），CI 构建前解码还原。

iPhone14,5 / 24A435 的真 kernelcache 以 base64 分片
（`resources/kernelcache.b64chunk.*`）存放在仓库里，CI 构建前
拼回并校验 SHA-256 后直接打进 IPA，装好直接用，不需要联网
下载，也不需要手动换文件。
