/// 平台能力查询：移植期给业务代码提供一处统一开关，避免到处散落 Platform.isXxx。
///
/// 注意：本项目既有代码大量直接使用 `Platform.isAndroid` / `Platform.isWindows`，
/// 本文件不强制替换它们；新代码和 iOS 相关分支优先走这里，便于后续统一。
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

class PlatformCaps {
  PlatformCaps._();

  static bool get isIOS => !kIsWeb && Platform.isIOS;
  static bool get isAndroid => !kIsWeb && Platform.isAndroid;
  static bool get isWindows => !kIsWeb && Platform.isWindows;
  static bool get isMacOS => !kIsWeb && Platform.isMacOS;
  static bool get isLinux => !kIsWeb && Platform.isLinux;
  static bool get isDesktop => isWindows || isMacOS || isLinux;

  // --- 功能开关 -----------------------------------------------------------
  // 判定依据是「这个能力在该平台上是否真实可用」，不是「这个平台是不是 Windows」。

  /// 系统托盘（仅 Windows 实现）。
  static bool get supportsTray => isWindows;

  /// 桌面歌词置顶窗（win32 实现，仅 Windows）。
  static bool get supportsDesktopLyrics => isWindows;

  /// 系统级悬浮歌词：Android 走 WindowManager overlay，iOS 没有该能力。
  static bool get supportsFloatingLyrics => isAndroid;

  /// 锁屏 / 通知栏 / 控制中心媒体控制。
  static bool get supportsSystemMediaControls => isAndroid || isIOS;

  /// 全局快捷键（Windows 桌面歌词开关）。
  static bool get supportsGlobalShortcuts => isWindows;

  /// 剪贴板监听：iOS 16+ 每次读取都会弹授权，必须关闭。
  static bool get supportsClipboardWatcher => !isIOS;

  /// 自更新（下载并替换可执行文件）。
  static bool get supportsSelfUpdate => isWindows;

  /// 本地歌词库端口广播：iOS 退到后台会被挂起，不适合常驻。
  static bool get supportsLyricsBroadcastServer => !isIOS;

  /// 任意目录扫描：iOS 沙盒只能用文档选择器授权单个目录。
  static bool get supportsFolderScan =>
      isDesktop || isAndroid;

  /// 定时关闭到点后退出进程：iOS 不允许退出，只能停播。
  static bool get supportsSleepTimerExit => isDesktop;
}
