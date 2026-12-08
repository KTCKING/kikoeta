/// 把播放器状态同步到 iOS 锁屏，并把锁屏遥控转发回播放器。
///
/// 设计要点：**不要**每秒调用 update()。系统会依据
/// elapsedPlaybackTime + playbackRate 自行推进锁屏进度条；
/// 这里只在「曲目/封面/时长/播放状态/倍速变化」或「位置发生跳变(seek)」时推送。
///
/// 接入见 README「S2 集成」。
import 'dart:async';

import 'package:kikoeta_ios_audio/kikoeta_ios_audio.dart';

import 'platform_caps.dart';

// 让调用方只依赖这一个文件就够了
export 'package:kikoeta_ios_audio/kikoeta_ios_audio.dart'
    show
        AudioSessionEvent,
        NextTrackCommand,
        NowPlayingCommand,
        NowPlayingSnapshot,
        PauseCommand,
        PlayCommand,
        PreviousTrackCommand,
        SeekCommand,
        SkipCommand,
        TogglePlayPauseCommand;

class IosNowPlayingSync {
  IosNowPlayingSync._();

  static final IosNowPlayingSync instance = IosNowPlayingSync._();

  bool _enabled = false;
  NowPlayingSnapshot? _last;
  DateTime? _lastSentAt;
  StreamSubscription<NowPlayingCommand>? _commandSub;
  StreamSubscription<AudioSessionEvent>? _sessionSub;

  /// 位置漂移容忍度：超出这个阈值才认为是 seek。
  static const Duration _driftTolerance = Duration(seconds: 2);

  bool get isEnabled => _enabled;

  // 由调用方注入的回调
  void Function()? onInterruptionBegan;
  void Function(bool resume)? onInterruptionEnded;
  void Function()? onHeadphonesUnplugged;

  /// 启动：配置音频会话并接管遥控。
  ///
  /// [mixWithOthers] 对应设置里的「忽略音频焦点 / 与其他应用混音」。
  Future<void> start({
    bool mixWithOthers = false,
    void Function()? onPlay,
    void Function()? onPause,
    void Function()? onToggle,
    void Function()? onNext,
    void Function()? onPrevious,
    void Function(Duration position)? onSeek,
    void Function(Duration delta)? onSkip,
  }) async {
    if (!PlatformCaps.isIOS || _enabled) return;

    final ok = await IosAudioSession.configure(
      mixWithOthers: mixWithOthers,
      duckOthers: !mixWithOthers,
    );
    if (!ok) return;

    await IosNowPlaying.isAvailable();
    _enabled = true;

    _commandSub = IosNowPlaying.commands.listen((command) {
      switch (command) {
        case PlayCommand():
          onPlay?.call();
        case PauseCommand():
          onPause?.call();
        case TogglePlayPauseCommand():
          onToggle?.call();
        case NextTrackCommand():
          onNext?.call();
        case PreviousTrackCommand():
          onPrevious?.call();
        case SeekCommand(:final position):
          onSeek?.call(position);
        case SkipCommand(:final delta):
          onSkip?.call(delta);
      }
    });

    _sessionSub = IosAudioSession.events.listen(_handleSessionEvent);
  }

  void _handleSessionEvent(AudioSessionEvent event) {
    if (event.interruptionBegan) {
      onInterruptionBegan?.call();
      return;
    }
    if (event.isInterruption) {
      onInterruptionEnded?.call(event.shouldResume);
      return;
    }
    if (event.isRouteChange && event.pausedByUnplug) {
      onHeadphonesUnplugged?.call();
    }
  }

  /// 运行中切换「忽略音频焦点 / 与其他应用混音」。
  ///
  /// iOS 上对应 AVAudioSession 的 `.mixWithOthers`：开启后不打断其他应用，
  /// 与自己应用的播放互不影响。
  Future<void> setMixWithOthers(bool value) async {
    if (!PlatformCaps.isIOS) return;
    await IosAudioSession.configure(
      mixWithOthers: value,
      duckOthers: !value,
    );
  }

  /// 推送一帧状态。高频调用是安全的（内部会节流），但建议仍在播放状态变化处调用。
  void push(NowPlayingSnapshot snapshot) {
    if (!_enabled) return;

    final last = _last;
    final now = DateTime.now();

    var shouldSend = last == null ||
        last.title != snapshot.title ||
        last.artist != snapshot.artist ||
        last.album != snapshot.album ||
        last.artwork != snapshot.artwork ||
        last.duration != snapshot.duration ||
        last.isPlaying != snapshot.isPlaying ||
        last.rate != snapshot.rate ||
        last.queueIndex != snapshot.queueIndex;

    if (!shouldSend && last != null) {
      final elapsed = now.difference(_lastSentAt ?? now);
      final predicted = last.isPlaying
          ? last.position + elapsed * last.rate
          : last.position;
      final drift = snapshot.position - predicted;
      if (drift.abs() > _driftTolerance) {
        shouldSend = true; // 判定为 seek
      }
    }

    if (!shouldSend) return;

    _last = snapshot;
    _lastSentAt = now;
    unawaited(IosNowPlaying.update(snapshot));
  }

  /// 清空锁屏条目（停止播放 / 退出到登录页时调用）。
  ///
  /// 与 [stop] 的区别：这里只清 UI，遥控监听与音频会话保持有效，
  /// 因此可以安全地在高频状态回调里调用。
  Future<void> clearNowPlaying() async {
    if (!_enabled || _last == null) return;
    _last = null;
    _lastSentAt = null;
    await IosNowPlaying.clear();
  }

  /// 停止同步并清理锁屏信息。
  Future<void> stop() async {
    if (!_enabled) return;
    _enabled = false;
    _last = null;
    _lastSentAt = null;
    await _commandSub?.cancel();
    _commandSub = null;
    await _sessionSub?.cancel();
    _sessionSub = null;
    await IosNowPlaying.clear();
  }

  /// 仅更新播放/暂停状态（切歌外的常见变更，开销最小）。
  void pushPlaybackState({required bool isPlaying}) {
    final last = _last;
    if (last == null) return;
    push(NowPlayingSnapshot(
      title: last.title,
      artist: last.artist,
      album: last.album,
      artwork: last.artwork,
      duration: last.duration,
      position: last.position,
      isPlaying: isPlaying,
      rate: last.rate,
      queueIndex: last.queueIndex,
      queueCount: last.queueCount,
    ));
  }
}
