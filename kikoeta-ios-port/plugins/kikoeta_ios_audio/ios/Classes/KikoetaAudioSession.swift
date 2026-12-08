import AVFoundation
import Flutter

/// AVAudioSession 封装：对应 Android 端的音频焦点 / 耳机拔出监听。
///
/// 映射关系：
///   Android 忽略音频焦点 + 与其他应用混音  ->  category .playback + .mixWithOthers
///   Android 焦点丢失（来电/其他应用播放）  ->  interruption.began
///   耳机拔出                              ->  route_change(reason=oldDeviceUnavailable)
final class KikoetaAudioSession: NSObject, FlutterStreamHandler {
  static let shared = KikoetaAudioSession()

  private var sink: FlutterEventSink?
  private var observersInstalled = false

  // MARK: - FlutterStreamHandler

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    installObserversIfNeeded()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  // MARK: - 配置

  func configure(mixWithOthers: Bool, duckOthers: Bool) throws {
    let session = AVAudioSession.sharedInstance()

    var options: AVAudioSession.CategoryOptions = []
    if mixWithOthers { options.insert(.mixWithOthers) }
    if duckOthers { options.insert(.duckOthers) }

    // .playback 是唯一能在锁屏 / 后台继续出声的分类，配合 Info.plist 的 UIBackgroundModes=audio
    try session.setCategory(.playback, mode: .default, options: options)

    installObserversIfNeeded()
    try session.setActive(true, options: [])
  }

  func setActive(_ active: Bool) throws {
    let session = AVAudioSession.sharedInstance()
    if active {
      try session.setActive(true, options: [])
    } else {
      try session.setActive(false, options: [.notifyOthersOnDeactivation])
    }
  }

  // MARK: - 通知

  private func installObserversIfNeeded() {
    guard !observersInstalled else { return }
    observersInstalled = true

    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()

    center.addObserver(self,
                       selector: #selector(handleInterruption(_:)),
                       name: AVAudioSession.interruptionNotification,
                       object: session)
    center.addObserver(self,
                       selector: #selector(handleRouteChange(_:)),
                       name: AVAudioSession.routeChangeNotification,
                       object: session)
    center.addObserver(self,
                       selector: #selector(handleMediaServicesReset(_:)),
                       name: AVAudioSession.mediaServicesWereResetNotification,
                       object: session)
  }

  @objc private func handleInterruption(_ note: Notification) {
    guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

    switch type {
    case .began:
      emit(["type": "interruption", "began": true])

    case .ended:
      let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
      let shouldResume = options.contains(.shouldResume)

      emit(["type": "interruption", "began": false, "shouldResume": shouldResume])

      // 系统允许时自动恢复激活；是否继续播放交给 Dart 侧决定
      if shouldResume {
        try? AVAudioSession.sharedInstance().setActive(true, options: [])
      }

    @unknown default:
      break
    }
  }

  @objc private func handleRouteChange(_ note: Notification) {
    guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
          let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }

    var payload: [String: Any] = ["type": "route_change", "reason": "\(reason)"]
    switch reason {
    case .oldDeviceUnavailable:
      payload["pausedByUnplug"] = true
    case .newDeviceAvailable:
      payload["pausedByUnplug"] = false
    default:
      break
    }
    emit(payload)
  }

  @objc private func handleMediaServicesReset(_ note: Notification) {
    // 媒体服务重启后必须重新配置，否则播放会静音
    observersInstalled = false
    emit(["type": "media_services_reset"])
  }

  private func emit(_ payload: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.sink?(payload)
    }
  }
}
