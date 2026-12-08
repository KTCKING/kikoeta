import Flutter
import MediaPlayer
import UIKit

/// 锁屏 / 控制中心 / AirPods / 车机 的媒体信息与遥控，替代 Android 端的 Jetpack Media3。
///
/// 关键点：
/// 1. 只发"变更"而不是高频发位置。锁屏进度由系统按
///    elapsedPlaybackTime + playbackRate 自行推进，Dart 侧每秒刷一次反而是负优化。
/// 2. 封面走 NSCache，避免每次切歌重复解码。
/// 3. 遥控命令统一通过 EventChannel 回传，由 Dart 侧调用现有的播放器控制逻辑。
final class KikoetaNowPlaying: NSObject, FlutterStreamHandler {
  static let shared = KikoetaNowPlaying()

  private var sink: FlutterEventSink?
  private var pendingInfo: [String: Any] = [:]
  private var currentArtwork: MPMediaItemArtwork?
  private var artworkKey: String?
  private var lastState: MPNowPlayingPlaybackState = .stopped
  private var commandsInstalled = false

  private let artworkCache = NSCache<NSString, MPMediaItemArtwork>()

  // NSObject 已有 init()，子类重写必须显式 override
  override init() {
    super.init()
    artworkCache.countLimit = 16
  }

  // MARK: - FlutterStreamHandler

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    installCommandsIfNeeded()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  // MARK: - 对外接口

  func update(_ args: [String: Any]) {
    var info: [String: Any] = [:]

    info[MPMediaItemPropertyTitle] = (args["title"] as? String) ?? ""
    if let artist = args["artist"] as? String, !artist.isEmpty {
      info[MPMediaItemPropertyArtist] = artist
    }
    if let album = args["album"] as? String, !album.isEmpty {
      info[MPMediaItemPropertyAlbumTitle] = album
    }

    let duration = args["duration"] as? Double ?? 0
    if duration > 0 {
      info[MPMediaItemPropertyPlaybackDuration] = duration
    }

    let position = args["position"] as? Double ?? 0
    let rate = args["rate"] as? Double ?? 1.0
    let isPlaying = args["isPlaying"] as? Bool ?? false

    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
    info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
    info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = rate
    info[MPNowPlayingInfoPropertyIsLiveStream] = duration <= 0

    if let index = args["queueIndex"] as? Int {
      info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
    }
    if let count = args["queueCount"] as? Int {
      info[MPNowPlayingInfoPropertyPlaybackQueueCount] = count
    }

    pendingInfo = info
    lastState = isPlaying ? .playing : .paused

    applyArtwork(args["artwork"] as? String)
    publish()
  }

  func clear() {
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    if #available(iOS 13.0, *) {
      MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
    pendingInfo = [:]
    currentArtwork = nil
    artworkKey = nil
    lastState = .stopped
  }

  // MARK: - 内部

  private func publish() {
    var info = pendingInfo
    if let art = currentArtwork {
      info[MPMediaItemPropertyArtwork] = art
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    if #available(iOS 13.0, *) {
      MPNowPlayingInfoCenter.default().playbackState = lastState
    }
  }

  private func applyArtwork(_ key: String?) {
    guard let key = key, !key.isEmpty else {
      artworkKey = nil
      currentArtwork = nil
      return
    }

    if let cached = artworkCache.object(forKey: key as NSString) {
      artworkKey = key
      currentArtwork = cached
      return
    }

    // 换封面：先清空旧图，避免上一首的封面残留
    artworkKey = key
    currentArtwork = nil
    loadArtwork(key: key)
  }

  private func loadArtwork(key: String) {
    let finish: (UIImage?) -> Void = { [weak self] image in
      guard let self = self, self.artworkKey == key, let image = image else { return }
      let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
      self.artworkCache.setObject(artwork, forKey: key as NSString)
      self.currentArtwork = artwork
      self.publish()
    }

    if key.lowercased().hasPrefix("http://") || key.lowercased().hasPrefix("https://") {
      guard let url = URL(string: key) else { return }
      URLSession.shared.dataTask(with: url) { data, _, _ in
        let image = data.flatMap { UIImage(data: $0) }
        DispatchQueue.main.async { finish(image) }
      }.resume()
    } else {
      let path = key.hasPrefix("file://") ? (URL(string: key)?.path ?? key) : key
      let image = UIImage(contentsOfFile: path)
      // 本地文件是同步读，直接回调即可
      finish(image)
    }
  }

  private func installCommandsIfNeeded() {
    guard !commandsInstalled else { return }
    commandsInstalled = true

    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      self?.emit(["type": "play"])
      return .success
    }

    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { [weak self] _ in
      self?.emit(["type": "pause"])
      return .success
    }

    center.togglePlayPauseCommand.isEnabled = true
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.emit(["type": "toggle"])
      return .success
    }

    center.nextTrackCommand.isEnabled = true
    center.nextTrackCommand.addTarget { [weak self] _ in
      self?.emit(["type": "next"])
      return .success
    }

    center.previousTrackCommand.isEnabled = true
    center.previousTrackCommand.addTarget { [weak self] _ in
      self?.emit(["type": "previous"])
      return .success
    }

    center.changePlaybackPositionCommand.isEnabled = true
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      self?.emit(["type": "seek", "position": e.positionTime])
      return .success
    }

    // 15 秒快进/快退，对应客户端的自定义步长（默认值，Dart 侧可再按设置覆盖）
    center.skipForwardCommand.isEnabled = true
    center.skipForwardCommand.preferredIntervals = [NSNumber(value: 15)]
    center.skipForwardCommand.addTarget { [weak self] event in
      let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
      self?.emit(["type": "skip", "delta": interval])
      return .success
    }

    center.skipBackwardCommand.isEnabled = true
    center.skipBackwardCommand.preferredIntervals = [NSNumber(value: 15)]
    center.skipBackwardCommand.addTarget { [weak self] event in
      let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
      self?.emit(["type": "skip", "delta": -interval])
      return .success
    }
  }

  private func emit(_ payload: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.sink?(payload)
    }
  }
}
