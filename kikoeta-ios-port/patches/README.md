# iOS 移植补丁说明

两个补丁按编号顺序应用，`0002` 的上下文基于 `0001` 之后的状态：

| 补丁 | 范围 | 规模 |
|---|---|---|
| `0001-s1-ios-platform-guards.patch` | 平台门控（S1） | 6 文件，165 增 / 20 删 |
| `0002-ios-direct-network-and-folder-access.patch` | 直连播放/下载 + 目录授权（S2/S3） | 8 文件，195 增 / 136 删 |

基于 `chenflxs/kikoeta@main`（2026-12-07 抓取）生成。验证方式：`git apply --check` 逐个通过；
两者串联应用到 pristine 后，与本地改后版本**逐字符一致**（仅仓库本身的 CRLF 差异）。

```bash
cd kikoeta            # 仓库根目录，app/ 的上一级
for p in kikoeta-ios-port/patches/*.patch; do
  git apply -p1 "$p" || break
done
cd app && flutter analyze lib   # 建议再跑一次 dart format
```

> CI 工作流已经内置这段循环（幂等：已应用的会被 `git apply -R --check` 识别并跳过）。

---

# 0001 —— 平台门控

## 一、逐项结论（原表 13 项）

| # | 点位 | 结论 | 依据 |
|---|---|---|---|
| 1 | `main.dart` 托盘初始化 | **无需改动** | 已有 `if (!kIsWeb && Platform.isWindows)` |
| 2 | `main.dart` `WindowCaption` / `VirtualWindowFrame` | **无需改动** | `builder` 里已是 `if (Platform.isWindows) _windowsFrame(...) else child` |
| 3 | `windows_tray_service.dart` | **无需改动** | 只有 Windows 分支调用 `init()` |
| 4 | `desktop_lyrics_overlay.dart`（win32 FFI） | **无需改动** | `init()`/`show()` 内已有 `if (!Platform.isWindows) return;`；`hide()` 有 `if (!_visible) return` 早退，iOS 上 `_visible` 恒为 false |
| 5 | `desktop_lyrics_shortcut.dart` | **无需改动** | 纯键码编解码，不触达平台 API |
| 6 | `app_paths.dart` | **已改** | iOS 走 Documents（原来落到 Application Support，用户不可见） |
| 7 | `clipboard_watcher.dart` | **已改（调用点）** | `main.dart` 不再 `start()` |
| 8 | `update_service.dart` | **已改（调用点）** | `main.dart` 不再 `startAutoCheck()` |
| 9 | `sleep_timer.dart` | **无需改动** | `exit(0)` 已限定 `Windows/Linux/macOS`；`_releaseIfEnabled` 里的 `AndroidMedia3.clearSession()` 自带 try/catch |
| 10 | `lyrics_folder_import.dart` | **已改（调用点）** | 见 0002：iOS 改走 UIDocumentPicker |
| 11 | `lyrics_library_broadcast_service.dart` | **已改（启动点 + UI）** | 后台会被挂起，启动条件加 `!Platform.isIOS`，设置项隐藏 |
| 12 | `android_*.dart` 全部 | **无需改动** | `AndroidNetwork.init()` 自带 `!isAndroid` 早退；`AndroidAudio.init()` 只是 `setMethodCallHandler`（无宿主也不报错）；所有 `invokeMethod` 均包 try/catch；`AndroidBattery` 只在 `isAndroid` 分支调用 |
| 13 | `audio_effects.dart`（EQ/响度/声道） | **无需改动** | mpv `af` 滤镜链跨平台一致，这正是选 A 线的理由 |

## 二、额外必须改的 3 处（原表未覆盖）

| 文件 | 改动 | 原因 |
|---|---|---|
| `pages/settings_page.dart` | ① 整块「桌面歌词」设置 `if (!Platform.isIOS)` 隐藏<br>② 歌词库广播开关隐藏<br>③ 「拔出耳机暂停 / 忽略音频焦点」两行从 `isAndroid` 扩到 `isAndroid \|\| isIOS` | iOS 没有悬浮歌词，留着是死开关；后两项在 iOS 上有等价实现（路由变更 / `.mixWithOthers`），应当保留 |
| `pages/player_page.dart` | 桌面歌词按钮 `if (!Platform.isIOS)` 隐藏；`_toggleDesktopLyrics()` 加 `if (Platform.isIOS) return;` 兜底 | 同上 |
| `data.dart` | `setIgnoreAudioFocus()` 追加 `IosNowPlayingSync.instance.setMixWithOthers(v)` | 让开关即时生效，而不是等下次启动 |

## 三、`main.dart` 的 iOS 接线（0001 改动的主体）

新增 `_bindIosNowPlaying()` / `_syncIosNowPlaying()`，并在 `MediaKit.ensureInitialized()`
之后的 Android Media3 分支旁并列调用。要点：

- **AVAudioSession 必须在首次播放前配好**，否则后台会被系统切掉。
- 遥控命令复用既有实现：`play/pause` → `AppPlayer`，`next/previous` → `_mediaNext/_mediaPrev`，
  `toggle` → `_toggleAppPlaybackShortcut`，`seek/skip` → `player.seek`。
- 中断（来电）与耳机拔出走 `IosNowPlayingSync` 的三个回调，耳机拔出受 `appState.earPause` 控制。
- 位置只在漂移 ≥5 秒（判定 seek）时同步，与 Android 侧阈值一致。
- `stop()` 是终态销毁，不能放进高频同步回调：停止播放时只调 `clearNowPlaying()`（清锁屏 UI、
  保留遥控与音频会话），否则切歌后锁屏会彻底失效。

---

# 0002 —— 直连播放/下载 + 目录授权

## 一、播放：为什么 iOS 不能走本地流代理

`proxy.rs` 的 `tiny_http` 是常驻本地端口，App 退后台后进程被挂起，accept 线程一起冻结，
正在读的流直接断。而 iOS 上代理唯一的收益（绕开 Windows Schannel 的 TLS 重置）并不存在。

| 文件 | 改动 |
|---|---|
| `services/player_service.dart` | `_networkMedia` 的 `direct` 条件加 `Platform.isIOS`；新增 `configureIosDirectNetwork()` 把代理下发到 mpv `http-proxy` |
| `main.dart` | iOS 分支内调用一次，必须在首次 open 前 |
| `data.dart` | `setHttpProxyEnabled` / `setHttpProxyUrl` 后即时重下发 |
| `services/download_transfer.dart` | `downloadToFile` 新增可选 `headers` |
| `services/download_service.dart` | iOS 下载直连，`_directHeaders()` 按源站补 `Bearer` |

`_directHeaders()` 与原 Rust 代理里的 `auth_header(origin_of(url))` 等价：
按 `scheme://authority` 从 SQLite 取该站点的 token。DLsite 签名 URL 自带授权，不走这条。

## 二、歌词目录：iOS 的 security-scoped 授权

`file_picker.getDirectoryPath` 在 iOS 上返回的路径，security scope 在返回时就结束了，
按路径遍历会读到 0 个文件（Android 上同理，所以原项目才写了 SAF 镜像那套）。

| 文件 | 改动 |
|---|---|
| `services/lyrics_folder_import.dart` | 新增 `usesIosPicker`；`pickDirectory` / `releaseDirectory` 分流到 `kikoeta_ios_files` |
| `pages/lyrics_library_page.dart` | 删掉 0001 里那条「请用文件 App 投放」的中文硬编码提示与 `dart:io` 导入 |

插件侧 `KikoetaIosFilesPlugin` 在 `startAccessingSecurityScopedResource()` 之后**不释放**，
Dart 导入流程结束后调 `releaseLyricsFolder` 收尾。因为导入是**复制**进沙盒，
不需要持久化 bookmark；将来要做"监听外部目录变化"才需要存 bookmark 数据。

## 三、纯格式改动

`pages/settings_page.dart` 的 238 行变更**全部是缩进**（0001 加 collection-if 时留下的未重排块）。
内容零变化，review 时可直接跳过这个 hunk；跑 `dart format` 结果与之一致。

## 四、已知取舍

1. **iOS 没有系统级悬浮歌词**，这是功能层面唯一对不齐的地方（`LyricsOverlay.kt` 无对应能力）。
   播放器内的迷你/竖屏/横屏歌词页不受影响。
2. **`http-proxy` 依赖 libmpv 版本**：属性不存在时静默回退为"无代理"。若你的网络必须走代理，
   且 iOS 上播放失败，先看 `flutter logs` 里是否有 `property not found`。
3. **`app_en/ja/ru/zh_Hant` 未新增文案**：0002 把 0001 里那条硬编码提示删掉了，
   因此不需要动 `.arb` 与 `app_localizations`。
