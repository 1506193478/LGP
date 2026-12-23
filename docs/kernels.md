# 播放内核集成说明（MPV / AVPlayer / MDK / KSPlayer）

四内核面板与设置里 MDK/KSPlayer 明确标注「待接通」，点选不假装切换。
本文写清每个内核的集成方式、许可证、体积与当前卡点。

## 已真接通

| 内核 | 集成方式 | 许可证 | 体积影响 |
|---|---|---|---|
| MPV | media_kit / libmpv（与 LU 同 git 版本，`pubspec.yaml` 锁定 ref） | media_kit MIT；libmpv 本体 LGPL-2.1+（动态链接分发） | 原生库数十 MB 级，包体积大头 |
| AVPlayer | 原生 platform view（`ios/Runner/AppDelegate.swift`） | 系统框架 | 零 |

内核参数（缓冲时长/磁盘缓存/渲染器/播放日志）已真应用：
MPV 走 `PlayerConfiguration.bufferSize/logLevel` + libmpv 属性
（`cache-secs`、`cache-on-disk`、`cache-dir`，磁盘超限打开前清理；
渲染器 CPU = 关硬件加速渲染；日志进设置 → 播放 → 内核设置 → 播放日志）。
AVPlayer 应用缓冲时长（`preferredForwardBufferDuration`），
磁盘缓存/渲染器由系统托管，无对应开关。

## MDK（libmdk / fvp）— 未接通，卡点

- 集成方式：Flutter 插件 `fvp`（基于 libmdk，FFmpeg 软解低开销），
  或直接集成 libmdk 的 iOS framework + platform channel。
- 许可证：libmdk 本体 MIT 风格授权（以其仓库 LICENSE 为准，
  集成时复核）；内含 FFmpeg 组件需按其构建配置核对 LGPL 义务。
- 体积：libmdk iOS framework 约十余 MB 级（以实际下载为准）。
- **卡点（2026-12-24 核实）**：
  1. 本机离线 pub 缓存无 `fvp`、无 libmdk 原生库，`flutter pub get --offline`
     无法解析；集成需要联网拉取插件与原生 framework。
  2. 本机 VM 无 Xcode，新增原生库后无法本地编译验证，
     只能等 GitHub Actions 出包后真机验证，盲接风险高
     （与现有 MPV/AVPlayer 兜底链的冲突也无法预检）。
- 接通步骤（联网环境）：`pubspec.yaml` 加 `fvp` → `engines.dart`
  新增 `MdkEngine` 实现 `PlayerEngine` 接口（open/play/pause/seek/
  rate/volume/音轨/字幕/buildView）→ `PlayerEngineId.mdk.isWired`
  改 true → CI 出包真机验证 MKV/多音轨/内封字幕与兜底切换。

## KSPlayer — 未接通，卡点

- 集成方式：Swift 库 KSPlayer（FFmpeg 内核，MKV/多音轨/内封字幕，
  硬/软解可切换），经 CocoaPods/SPM 集成 + platform view/channel
  桥接到 `PlayerEngine` 接口。
- 许可证：**LGPL-3.0**。分发时需履行 LGPL 义务：保留版权与许可证文本、
  允许用户替换/重新链接该库（动态链接 framework 形式通常可满足），
  静态链接进 App 二进制则需提供可重新链接的目标文件——
  上架/分发前必须由 Clara 确认接受该许可证方式，或改用动态 framework。
- 体积：KSPlayer + FFmpeg 静态库十余至数十 MB 级（以实际构建为准），
  与 MPV 并存时包体积显著增加，需评估是否值得双 FFmpeg 内核。
- **卡点（2026-12-24 核实）**：
  1. 离线环境无 KSPlayer 源码/Pod，无法集成；
  2. VM 无 Xcode，Swift 桥接代码无法编译验证；
  3. LGPL-3.0 分发方式待 Clara 拍板（见上）。
- 接通步骤：确认许可证方式 → Podfile 加 KSPlayer（或 SPM）→
  `AppDelegate.swift` 新增 KSPlayer platform view（仿 AVPlayer 的
  channel 协议）→ `engines.dart` 新增 `KsPlayerEngine` →
  `isWired` 改 true → CI + 真机验证。

## 结论

当前 MPV（格式最广）+ AVPlayer（HDR/杜比视界）已覆盖主要场景，
黑屏/失败自动兜底在两内核间切换。MDK/KSPlayer 的价值主要是
低开销软解与 MKV 内封字幕的另一条实现路径；等联网集成环境与
许可证确认后按上表步骤接通，面板标注在此之前保持「待接通」。
