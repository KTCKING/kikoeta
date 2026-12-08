import Flutter
import UIKit

/// 插件入口：只负责注册通道，具体能力在 KikoetaAudioSession / KikoetaNowPlaying。
///
/// MethodChannel : kikoeta/ios_audio
///   session.configure {mixWithOthers, duckOthers}
///   session.setActive {active}
///   np.ping           -> Bool（能力探测，无副作用）
///   np.update         {title, artist, album, artwork, duration, position, isPlaying, rate, queueIndex, queueCount}
///   np.clear
/// EventChannel  : kikoeta/ios_audio/session_events
///   {type: interruption|route_change|media_services_reset, ...}
/// EventChannel  : kikoeta/ios_audio/now_playing_commands
///   {type: play|pause|toggle|next|previous|seek|skip, position|delta}
public final class KikoetaIosAudioPlugin: NSObject, FlutterPlugin {
  private let session = KikoetaAudioSession.shared
  private let nowPlaying = KikoetaNowPlaying.shared

  public static func register(with registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    let instance = KikoetaIosAudioPlugin()

    let methodChannel = FlutterMethodChannel(name: "kikoeta/ios_audio", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: methodChannel)

    FlutterEventChannel(name: "kikoeta/ios_audio/session_events", binaryMessenger: messenger)
      .setStreamHandler(KikoetaAudioSession.shared)
    FlutterEventChannel(name: "kikoeta/ios_audio/now_playing_commands", binaryMessenger: messenger)
      .setStreamHandler(KikoetaNowPlaying.shared)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "session.configure":
      do {
        try session.configure(
          mixWithOthers: args["mixWithOthers"] as? Bool ?? false,
          duckOthers: args["duckOthers"] as? Bool ?? false
        )
        result(nil)
      } catch {
        result(FlutterError(code: "audio_session_configure",
                            message: "\(error.localizedDescription)",
                            details: nil))
      }

    case "session.setActive":
      do {
        let active = args["active"] as? Bool ?? true
        try session.setActive(active)
        result(nil)
      } catch {
        result(FlutterError(code: "audio_session_activate",
                            message: "\(error.localizedDescription)",
                            details: nil))
      }

    case "np.ping":
      // 能力探测：不做任何副作用（不要用 np.update 探活，否则会推一帧空信息到锁屏）
      result(true)

    case "np.update":
      nowPlaying.update(args)
      result(nil)

    case "np.clear":
      nowPlaying.clear()
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
