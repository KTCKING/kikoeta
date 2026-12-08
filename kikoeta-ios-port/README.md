# Kikoeta iOS 移植骨架（A 线 / 自用侧载）

一份可直接叠在 [kikoeta](https://github.com/chenflxs/kikoeta) 上的 iOS 移植骨架。
不改原项目的跨平台代码结构，只补 iOS 缺失的那一层，并给出**无需 Mac**的出包链路。

- 技术路线：A 线 —— 复用 Flutter UI + Rust 核心 + media_kit(libmpv)，只重写原生壳层
- 分发方式：未签名 IPA 侧载（Sideloadly / AltStore / SideStore），不上架
- 已实现的原生能力：后台音频会话、锁屏/控制中心/AirPods/车机遥控、来电中断、耳机拔出暂停

---

## 1. 目录说明

```
kikoeta-ios-port/
├── apply_port.sh                       # 一键移植（幂等，可重复跑）
├── push_and_build.ps1                  # Windows 一键：Fork -> 推 -> 构建 -> 下 IPA
├── package_ipa.sh                      # Runner.app -> 未签名 .ipa
├── .github/workflows/ios-unsigned.yml  # CI 出包（无需 Mac，自动应用补丁）
├── tool/
│   ├── merge_ios_plist.py              # 合并 Info.plist 必需键
│   └── patch_pubspec.py                # 写入插件 path 依赖
├── patches/
│   ├── 0001-s1-ios-platform-guards.patch                  # 平台门控
│   ├── 0002-ios-direct-network-and-folder-access.patch    # 直连播放/下载 + 目录授权
│   └── README.md                       # 每个 hunk 的依据
├── plugins/kikoeta_ios_audio/          # 本地 Flutter 插件（Swift）
│   ├── ios/Classes/KikoetaIosAudioPlugin.swift  # 通道注册
│   ├── ios/Classes/KikoetaAudioSession.swift    # AVAudioSession / 中断 / 路由
│   ├── ios/Classes/KikoetaNowPlaying.swift      # 锁屏信息 + 遥控命令
│   └── lib/kikoeta_ios_audio.dart               # Dart API
├── plugins/kikoeta_ios_files/          # 本地 Flutter 插件（Swift）
│   ├── ios/Classes/KikoetaIosFilesPlugin.swift  # UIDocumentPicker + security scope
│   └── lib/kikoeta_ios_files.dart               # Dart API
└── dart/lib/services/
    ├── platform_caps.dart              # 平台能力开关（一处判断，处处复用）
    └── ios_now_playing_bridge.dart      # 播放器状态 -> 锁屏 的节流同步
```

为什么用"本地插件"而不是直接改 `ios/Runner`：
Swift 文件进了 Runner target 就必须手改 Xcode 工程。
做成 path 依赖的 Flutter 插件后，CocoaPods 会自动把它挂进 `GeneratedPluginRegistrant`，
**Xcode 工程文件一行都不用手改**，CI 上也能全自动。

---

## 2. 路线 A：没有 Mac，全程 CI（推荐）

### 2.1 一条命令版（Windows，PowerShell）

先建一个 Token：<https://github.com/settings/tokens/new>，勾选 **`repo`** 和 **`workflow`**。
`workflow` 这个 scope 必须有，否则推送 `.github/workflows/` 会被 GitHub 拒绝。

```powershell
cd <解压后的 kikoeta-ios-port 目录>
powershell -ExecutionPolicy Bypass -File .\push_and_build.ps1 -Owner 你的GitHub用户名
```

脚本按顺序做：Fork → 克隆 → 写入骨架与工作流 → 提交推送 → 启用 Actions →
触发构建 → 轮询状态 → 下载并解出 `.ipa` 到 `out\`。中途失败会打印具体原因（Token scope、
补丁冲突、构建失败都会指到对应页面）。Token 只在内存里用，克隆完立刻从 `git remote` 抹掉。

> 若脚本因 PowerShell 执行策略被拦，用上面的 `-ExecutionPolicy Bypass` 形式调用即可，
> 不要改全局策略。

### 2.2 手工版（不想给 Token，或想自己看着跑）

1. Fork 一份 kikoeta，把这个目录整个放到仓库根目录，提交。
2. 把 `.github/workflows/ios-unsigned.yml` 复制到仓库的 `.github/workflows/`。
3. 仓库 → Actions → `iOS unsigned IPA` → `Run workflow`。
4. 跑完在 Artifacts 里下载 `kikoeta-ios-unsigned-N/…ipa`。

工作流会自己跑 `apply_port.sh` 并**依次应用 `patches/*.patch`**（已应用过的会被识别并跳过），
所以不需要手动打补丁。上游代码若与补丁上下文冲突，会以 `::error::` 直接失败而不是悄悄出一个缺功能的包。

首次全流程约 25–35 分钟（Rust 交叉编译 + mpv framework 下载占大头）。
公开仓库的 macOS runner 免费；私有仓库按 macOS 10 倍计费，一次约 200–350 分钟额度。

## 3. 路线 B：有 Mac

```bash
git clone https://github.com/<you>/kikoeta.git && cd kikoeta
git checkout -b ios-port

chmod +x kikoeta-ios-port/apply_port.sh
./kikoeta-ios-port/apply_port.sh app

# 依次应用补丁（顺序不能反：0002 基于 0001 的上下文）
for p in kikoeta-ios-port/patches/*.patch; do
  git apply -p1 "$p" || { echo "failed: $p"; break; }
done

cd app
flutter build ios --release --no-codesign
bash ../kikoeta-ios-port/package_ipa.sh \
  build/ios/iphoneos/Runner.app ../out/Kikoeta-unsigned.ipa
```

`apply_port.sh` 做的事：`flutter create --platforms=ios .` → 落插件与 Dart 桥 → 合并 Info.plist →
统一 `IPHONEOS_DEPLOYMENT_TARGET=13.0` → `pod install`。重复执行安全。

它写入 `Info.plist` 的关键键：

| 键 | 作用 |
|---|---|
| `UIBackgroundModes = [audio]` | 后台播放的必要条件 |
| `NSAppTransportSecurity.NSAllowsArbitraryLoads` | 放行 http 自建站与 asmr.one 图片 |
| `NSAllowsLocalNetworking` | 局域网 kikoeru |
| `NSLocalNetworkUsageDescription` | iOS 14+ 访问局域网需声明 |
| `UIFileSharingEnabled` / `LSSupportsOpeningDocumentsInPlace` | 「文件」App 能看到数据目录，方便放歌词 |
| `ITSAppUsesNonExemptEncryption = false` | 省掉出口合规问答 |

---

## 4. S1：平台门控清单

> **已有现成补丁**：`patches/0001-s1-ios-platform-guards.patch`（6 文件，165+/20-）与
> `patches/0002-ios-direct-network-and-folder-access.patch`（8 文件，195+/136-），
> 基于 `main` 分支实测可干净应用，且两者串联应用后与本地改后版本逐字符一致。
> 改了什么、哪 7 项确认无需改动，见 `patches/README.md`。
>
> 顺序：先 `./apply_port.sh app`，再按编号顺序 `git apply -p1 patches/*.patch`。

原项目的平台代码是"目录隔离 + 服务按平台命名"，所以门控很轻。**只有下表这些点需要动**，
统一用 `PlatformCaps` 判断，不要在业务页里散写 `Platform.isWindows`。

| 文件 | iOS 上的问题 | 改法 |
|---|---|---|
| `main.dart` 里托盘/窗口/快捷键初始化 | `tray_manager`、`window_manager` 在 iOS 无实现，调用抛 `MissingPluginException` | `if (PlatformCaps.supportsTray) …` |
| `main.dart` 的 `WindowCaption` / `VirtualWindowFrame` | Windows 自定义标题栏，iOS 上会顶掉安全区 | 仅 `isWindows` 包裹，iOS 用默认 Scaffold |
| `services/windows_tray_service.dart` | 同上 | 只在 Windows 调用，文件本身保留 |
| `services/desktop_lyrics_overlay.dart` | `package:win32` 是纯 FFI 绑定，**能编译**，但一执行就崩 | 调用点加 `supportsDesktopLyrics` |
| `services/desktop_lyrics_shortcut.dart`、`shortcut_service.dart` | 全局快捷键 | 仅 Windows |
| `services/app_paths.dart` | 逻辑是"可执行文件旁的 kikoeta_data/" | iOS 分支改 `getApplicationDocumentsDirectory()` |
| `services/clipboard_watcher.dart` | iOS 16+ 每次读剪贴板弹授权，体验灾难 | `supportsClipboardWatcher == false` 时不启动 |
| `services/update_service.dart` | 自更新是 Windows exe 逻辑 | 仅 Windows |
| `services/sleep_timer.dart` | 到点"退出进程" | iOS 只 `stop()`，不退出 |
| `services/lyrics_folder_import.dart` | Android SAF 目录授权 | iOS 走 `kikoeta_ios_files`（UIDocumentPicker + security scope），见 §5.5 |
| `services/lyrics_library_broadcast_service.dart` | 2377 端口常驻广播，iOS 后台会被挂起 | iOS 关闭，改连远程 `kikoeta-LLS` |
| `services/android_*.dart` | MethodChannel 无宿主 | 调用前判 `isAndroid`，否则 `MissingPluginException` |
| `services/audio_effects.dart`（10 段 EQ / 响度 / 声道） | —— | **不用改**：mpv `af` 滤镜链在 iOS 照样生效，这是 A 线最大的好处 |

> 需要接受的功能缺口：iOS 没有系统级悬浮歌词（`LyricsOverlay.kt` 那套无对应能力）。
> 播放器内的迷你歌词、竖屏歌词页、横屏歌词页都照旧；如需锁屏外可见，
> 后续可加 Live Activity 或 PiP 渲染，但不属于本次范围。

---

## 5. S2：接上锁屏（3 处改动）

**① `main.dart`，在 `MediaKit.ensureInitialized()` 之后：**

```dart
import 'services/ios_now_playing_bridge.dart';

await IosNowPlayingSync.instance.start(
  mixWithOthers: settings.ignoreAudioFocus,   // 对应设置里的"忽略音频焦点"
  onPlay: () => player.play(),
  onPause: () => player.pause(),
  onToggle: () => player.playOrPause(),
  onNext: () => player.skipNext(),
  onPrevious: () => player.skipPrevious(),
  onSeek: (pos) => player.seek(pos),
  onSkip: (delta) => player.seekRelative(delta),
);

IosNowPlayingSync.instance
  ..onInterruptionBegan = () => player.pause()          // 来电
  ..onInterruptionEnded = (resume) { if (resume) player.play(); }
  ..onHeadphonesUnplugged = () => player.pause();        // 拔耳机
```

**② 在 `player_service.dart` 已有的状态广播处（就是更新迷你播放器标题的那一处）追加一次 push：**

```dart
IosNowPlayingSync.instance.push(NowPlayingSnapshot(
  title: currentTrackTitle,
  artist: workTitle,                 // 锁屏第二行显示作品名
  album: null,
  artwork: currentCoverPathOrUrl,     // 本地缓存路径或 http 地址都支持
  duration: player.state.duration,
  position: player.state.position,
  isPlaying: player.state.playing,
  rate: player.state.rate,
  queueIndex: queueIndex,
  queueCount: queue.length,
));
```

`push()` 内部做了节流：只在曲目/封面/时长/播放状态/倍速变化，或位置跳变超过 2 秒（判定为 seek）时才真的下发。
**进度条不要每秒推**，`MPNowPlayingInfoCenter` 会依据 `elapsedTime + rate` 自己走。

**③ 设置页**：把「忽略音频焦点 / 与其他应用混音」开关接到 `configure(mixWithOthers:)`，改完需重新 `start()`。
Android 端 `.mixWithOthers` 的效果与 Android 侧一致（可与其他 App 同时出声）。

---

## 5.5 直连播放 / 下载与目录授权（补丁 0002）

### 为什么必须绕开本地流代理

原项目在桌面端把媒体 URL 换成 `http://127.0.0.1:<port>/stream?url=…`，由 Rust 的
reqwest/rustls 代 mpv 完成 TLS（Windows Schannel 在部分网络下会被重置）。
iOS 上这套会反噬：

- App 退到后台，进程被挂起，`tiny_http` 的 accept 线程一起冻结，正在读的流直接断；
- 即使有 `UIBackgroundModes=audio` 保活，暂停期间也随时可能被回收；
- 多一次本地回环拷贝，seek 延迟和内存都变差。

所以 iOS 改为 **mpv 直连 + `Authorization` 头**：

| 位置 | 改动 |
|---|---|
| `player_service.dart::_networkMedia` | `direct` 条件加上 `Platform.isIOS`，直连时带 `Bearer` 头 |
| `player_service.dart::configureIosDirectNetwork` | 新增：把用户配置的 HTTP 代理下发到 mpv 的 `http-proxy` 属性（未配置时显式清空） |
| `main.dart` | 在 `Platform.isIOS` 分支里调用一次（首次 open 之前） |
| `data.dart` | 代理开关/地址变更后即时重下发 |
| `download_service.dart` + `download_transfer.dart` | 下载同样直连，`downloadToFile` 新增可选 `headers` |

注意两点：

- **用户配置了 HTTP 代理时**，直连之后代理不再经过 Rust 进程，改由 mpv 自己走 CONNECT；
  这是唯一正确的等价物，不要以为"直连"就等于"忽略代理"。
- **ATS 不适用于 mpv 和 dart:io**。它们走自己的 TLS 栈，`NSAllowsArbitraryLoads` 只对
  WebView / NSURLSession 生效；http 自建站能连是 Rust/Dart 的功劳，不是 plist 的。

### 歌词目录：iOS 的 security-scoped 授权

`file_picker` 的 `getDirectoryPath` 在 iOS 上只把 UIDocumentPicker 的 URL 反解成路径，
返回时 security scope 已结束，后续按路径遍历目录会读到 **0 个文件**。
`kikoeta_ios_files` 插件在原生侧 `startAccessingSecurityScopedResource()` 之后
**保持授权不释放**，Dart 导入流程照旧按路径复制文件，结束后调 `releaseLyricsFolder` 收尾。

```dart
// LyricsFolderImport 内部已经接好，业务页无感：
if (usesIosPicker) {
  final picked = await IosFiles.pickFolder(extensions: lyricExtensions);
  ...
}
```

不需要持久化 bookmark：导入是把文件**复制**进应用沙盒的歌词库，不是长期引用外部目录。
只有将来要做"原地监听外部目录变化"才需要存 bookmark。

---

## 6. 侧载与有效期

| 渠道 | 需要 | 有效期 | 说明 |
|---|---|---|---|
| **Sideloadly** | 电脑 + 免费 Apple ID | 7 天 | 最简单，装完拔线；到期重签 |
| **AltStore / SideStore** | 电脑首次安装；SideStore 内置 VPN 可**免电脑续签** | 7 天自动续 | 免费账号每周限 3 个 App、10 个 App ID |
| 付费开发者账号自签（Sideloadly 选 $99 证书） | 证书 + 设备 UDID | 365 天 | 100 台设备，最省心 |
| TrollStore | 特定可提权 iOS 版本 | 永久 | 版本受限，装不上就 `AltStore` |
| TestFlight | — | — | 需 Beta 审核，本项目内容过不了，别试 |
| App Store | — | — | 内容 + mpv 的 GPL 依赖双重不通过，放弃 |

> Bundle ID 默认是 `com.kikoeta.kikoetaApp`。免费账号下若提示标识符被占用，
> 在侧载工具里改成 `com.<你的名字>.kikoeta` 即可，IPA 本身不用重编。

---

## 7. 已知风险（按处理优先级）

1. **mpv 的后台播放是唯一真正的技术不确定项。** media_kit 不代管 `AVAudioSession`，
   已由插件补上 `.playback` + 后台 mode。若锁屏能显示但切后台就停，先查
   `session.configure` 是否在播放器创建前调用；仍不行则退方案 B（iOS 侧换 `just_audio`/AVPlayer，
   EQ 用 `AVAudioUnitEQ` 重做），UI 层无需改动。
2. ~~本地 tiny_http 代理会被后台挂起~~ —— **已由补丁 0002 解决**：iOS 上播放与下载都直连
   mpv / dart:io，不再经过本地代理（见 §5.5）。剩下的是"进程被系统回收后需要重新 open"，
   由播放器已有的断线重连兜底。
3. **CI 首次构建慢**：`pod install` 要下载 mpv xcframework，加上 Rust 交叉编译，25–35 分钟属正常。
4. **ATS 全放开**只适用于自用侧载，别拿这份配置去提审。
5. **`flutter_secure_storage`** 走 Keychain，DLsite Cookie 存取正常，但删除 App 后 Keychain 会留存，
   首启动如需干净状态要手动清。

## 8. 验收清单

- [ ] CI 能出 IPA，Artifacts 里能解出 `Payload/Runner.app`
- [ ] 冷启动进首页，搜索/筛选可用
- [ ] 播放有声，10 段 EQ 拉杆生效（验证 mpv 滤镜链 OK）
- [ ] 播放中切后台 10 分钟不断流（验证直连生效，日志里不应再出现 `127.0.0.1:*\/stream`）
- [ ] 锁屏显示封面/标题/进度，控制中心暂停、下一首、拖动生效
- [ ] 切到后台继续播；锁屏 30 分钟后仍在播
- [ ] 来电结束后按系统建议恢复播放；拔耳机自动暂停
- [ ] 歌词库「从文件夹导入」能弹出系统选择器，选完能识别出歌词文件
- [ ] 通过「文件」App 也能往 Kikoeta 目录丢歌词并识别
