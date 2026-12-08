/// Kikoeta iOS 音频桥：音频会话（后台播放 / 来电中断 / 耳机拔出）与锁屏遥控。
///
/// 只在 iOS 上有实现；其他平台所有调用都会安静地返回 false / 空流，
/// 因此可以直接在跨平台代码里引用而不需要到处写 Platform.isIOS。
library;

import 'dart:async';

import 'package:flutter/services.dart';

// ---------------------------------------------------------------------------
// 模型
// ---------------------------------------------------------------------------

/// 锁屏展示所需的一帧信息。
class NowPlayingSnapshot {
  const NowPlayingSnapshot({
    required this.title,
    required this.position,
    required this.isPlaying,
    this.artist,
    this.album,
    this.artwork,
    this.duration = Duration.zero,
    this.rate = 1.0,
    this.queueIndex,
    this.queueCount,
  });

  final String title;
  final String? artist;
  final String? album;

  /// 本地文件路径或 http(s) 地址；null 表示无封面。
  final String? artwork;

  final Duration duration;
  final Duration position;
  final bool isPlaying;
  final double rate;

  final int? queueIndex;
  final int? queueCount;

  Map<String, Object?> toMap() => {
        'title': title,
        'artist': artist,
        'album': album,
        'artwork': artwork,
        'duration': duration.inMilliseconds / 1000.0,
        'position': position.inMilliseconds / 1000.0,
        'isPlaying': isPlaying,
        'rate': rate,
        'queueIndex': queueIndex,
        'queueCount': queueCount,
      };
}

/// 来自锁屏 / 控制中心 / 耳机的遥控指令。
sealed class NowPlayingCommand {
  const NowPlayingCommand();
}

class PlayCommand extends NowPlayingCommand {
  const PlayCommand();
}

class PauseCommand extends NowPlayingCommand {
  const PauseCommand();
}

class TogglePlayPauseCommand extends NowPlayingCommand {
  const TogglePlayPauseCommand();
}

class NextTrackCommand extends NowPlayingCommand {
  const NextTrackCommand();
}

class PreviousTrackCommand extends NowPlayingCommand {
  const PreviousTrackCommand();
}

class SeekCommand extends NowPlayingCommand {
  const SeekCommand(this.position);
  final Duration position;
}

class SkipCommand extends NowPlayingCommand {
  const SkipCommand(this.delta);
  final Duration delta;
}

/// 音频会话事件。
class AudioSessionEvent {
  const AudioSessionEvent(this.type, this.raw);

  /// interruption / route_change / media_services_reset
  final String type;
  final Map<Object?, Object?> raw;

  bool get isInterruption => type == 'interruption';
  bool get isRouteChange => type == 'route_change';
  bool get isMediaServicesReset => type == 'media_services_reset';

  /// 中断开始（来电、其他应用抢占）。
  bool get interruptionBegan => isInterruption && raw['began'] == true;

  /// 中断结束，且系统建议恢复播放。
  bool get shouldResume => raw['shouldResume'] == true;

  /// 耳机拔出 / 蓝牙断开 → 需要暂停。
  bool get pausedByUnplug => raw['pausedByUnplug'] == true;

  @override
  String toString() => 'AudioSessionEvent($type, $raw)';
}

// ---------------------------------------------------------------------------
// 通道
// ---------------------------------------------------------------------------

class _IosChannels {
  static const MethodChannel method = MethodChannel('kikoeta/ios_audio');
  static const EventChannel sessionEvents =
      EventChannel('kikoeta/ios_audio/session_events');
  static const EventChannel nowPlayingCommands =
      EventChannel('kikoeta/ios_audio/now_playing_commands');
}

// ---------------------------------------------------------------------------
// 音频会话
// ---------------------------------------------------------------------------

class IosAudioSession {
  IosAudioSession._();

  static StreamController<AudioSessionEvent>? _controller;
  static StreamSubscription<dynamic>? _subscription;

  /// 音频会话事件流（广播，可多处监听）。
  static Stream<AudioSessionEvent> get events {
    final controller = _ensureListener();
    return controller.stream;
  }

  static StreamController<AudioSessionEvent> _ensureListener() {
    final existing = _controller;
    if (existing != null) return existing;

    final controller = StreamController<AudioSessionEvent>.broadcast();
    _controller = controller;
    _subscription = _IosChannels.sessionEvents.receiveBroadcastStream().listen(
      (dynamic event) {
        if (event is Map) {
          controller.add(AudioSessionEvent(
            '${event['type'] ?? ''}',
            Map<Object?, Object?>.from(event),
          ));
        }
      },
      onError: (Object error) {
        // 非 iOS 平台：事件通道不存在，静默丢弃
        if (error is! MissingPluginException) {
          controller.addError(error);
        }
      },
    );
    return controller;
  }

  /// 配置为后台可播放的音频会话。
  ///
  /// [mixWithOthers] 对应 Android 的「忽略音频焦点、与其他应用混音」。
  /// 返回 false 表示当前平台没有该能力（例如 Android / Windows）。
  static Future<bool> configure({
    bool mixWithOthers = false,
    bool duckOthers = false,
  }) async {
    _ensureListener();
    try {
      await _IosChannels.method.invokeMethod<void>('session.configure', {
        'mixWithOthers': mixWithOthers,
        'duckOthers': duckOthers,
      });
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> setActive(bool active) async {
    try {
      await _IosChannels.method
          .invokeMethod<void>('session.setActive', {'active': active});
    } on MissingPluginException {
      // 非 iOS：忽略
    } on PlatformException {
      // 会话切换失败不影响播放，忽略
    }
  }

  /// 释放内部监听（一般不需要调用）。
  static Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    await _controller?.close();
    _controller = null;
  }
}

// ---------------------------------------------------------------------------
// 锁屏信息
// ---------------------------------------------------------------------------

class IosNowPlaying {
  IosNowPlaying._();

  static StreamController<NowPlayingCommand>? _controller;
  static StreamSubscription<dynamic>? _subscription;
  static bool? _available;

  /// 当前平台是否具备锁屏能力。
  static Future<bool> isAvailable() async {
    final cached = _available;
    if (cached != null) return cached;
    _ensureListener();
    try {
      await _IosChannels.method.invokeMethod<bool>('np.ping');
      _available = true;
    } on MissingPluginException {
      _available = false;
    } on PlatformException {
      _available = true;
    }
    return _available!;
  }

  static Stream<NowPlayingCommand> get commands {
    _ensureListener();
    return _controller!.stream;
  }

  /// 建立与原生端的连接；遥控命令只有在有人监听时才会被系统显示。
  static void _ensureListener() {
    if (_controller != null) return;

    final controller = StreamController<NowPlayingCommand>.broadcast();
    _controller = controller;
    _subscription = _IosChannels.nowPlayingCommands
        .receiveBroadcastStream()
        .listen(
      (dynamic event) {
        if (event is! Map) return;
        final type = '${event['type'] ?? ''}';
        switch (type) {
          case 'play':
            controller.add(const PlayCommand());
          case 'pause':
            controller.add(const PauseCommand());
          case 'toggle':
            controller.add(const TogglePlayPauseCommand());
          case 'next':
            controller.add(const NextTrackCommand());
          case 'previous':
            controller.add(const PreviousTrackCommand());
          case 'seek':
            final seconds = (event['position'] as num?)?.toDouble() ?? 0;
            controller.add(SeekCommand(
              Duration(milliseconds: (seconds * 1000).round()),
            ));
          case 'skip':
            final seconds = (event['delta'] as num?)?.toDouble() ?? 0;
            controller.add(SkipCommand(
              Duration(milliseconds: (seconds * 1000).round()),
            ));
          default:
            break;
        }
      },
      onError: (Object error) {
        if (error is! MissingPluginException) {
          controller.addError(error);
        }
      },
    );
  }

  /// 推送一帧锁屏信息。调用方应只在信息实际变化时调用（见 IosNowPlayingSync）。
  static Future<void> update(NowPlayingSnapshot snapshot) async {
    _available ??= true;
    try {
      await _IosChannels.method
          .invokeMethod<void>('np.update', snapshot.toMap());
    } on MissingPluginException {
      _available = false;
    } on PlatformException {
      // 忽略：锁屏信息失败不应影响播放
    }
  }

  static Future<void> clear() async {
    try {
      await _IosChannels.method.invokeMethod<void>('np.clear');
    } on MissingPluginException {
      // 忽略
    } on PlatformException {
      // 忽略
    }
  }

  static Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    await _controller?.close();
    _controller = null;
  }
}
