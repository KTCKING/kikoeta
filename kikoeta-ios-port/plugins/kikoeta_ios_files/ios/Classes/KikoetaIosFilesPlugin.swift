import Flutter
import UIKit
import UniformTypeIdentifiers

/// iOS 侧替代 Android SAF 的目录授权。
///
/// file_picker 的 `getDirectoryPath` 只把 UIDocumentPicker 的 URL 反解成路径，
/// 返回时 security scope 已经结束，后续按路径读目录会拿到 0 个文件。这里在
/// 原生侧 `startAccessingSecurityScopedResource()` 之后**保持授权不释放**，
/// 让 Dart 的导入流程能把文件复制进应用沙盒；导入结束由 Dart 调
/// `releaseLyricsFolder` 收尾。
public class KikoetaIosFilesPlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private static let channelName = "kikoeta/ios_files"

  /// 当前保持授权的目录（同时只保留一个，选新目录时释放旧的）。
  private var activeURL: URL?
  private var pendingResult: FlutterResult?
  private var isPresenting = false

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = KikoetaIosFilesPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pickLyricsFolder":
      let args = call.arguments as? [String: Any]
      let extensions = (args?["extensions"] as? [String]) ?? []
      pickFolder(extensions: extensions, result: result)
    case "releaseLyricsFolder":
      releaseActive()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Picking

  private func pickFolder(extensions: [String], result: @escaping FlutterResult) {
    if isPresenting {
      // 上一次选择器还没结束：直接忽略，避免覆盖 pendingResult 造成悬挂。
      result(nil)
      return
    }
    guard let presenter = topViewController() else {
      result(
        FlutterError(
          code: "no_presenter",
          message: "找不到可用于展示文件选择器的界面",
          details: nil
        )
      )
      return
    }

    pendingResult = result
    isPresenting = true

    let picker: UIDocumentPickerViewController
    if #available(iOS 14.0, *) {
      picker = UIDocumentPickerViewController(
        forOpeningContentTypes: [UTType.folder],
        asCopy: false
      )
    } else {
      picker = UIDocumentPickerViewController(
        documentTypes: ["public.folder"],
        in: .open
      )
    }
    picker.delegate = self
    picker.allowsMultipleSelection = false
    // 选择器本身就是给用户挑目录的，标题留空沿用系统默认。
    presenter.present(picker, animated: true, completion: nil)
  }

  public func documentPicker(
    _ controller: UIDocumentPickerViewController,
    didPickDocumentsAt urls: [URL]
  ) {
    isPresenting = false
    guard let result = pendingResult else { return }
    pendingResult = nil

    guard let url = urls.first else {
      result(nil)
      return
    }

    releaseActive()
    // 授权可能失败（例如目录已在应用容器内），此时仍尝试按路径读取。
    let scoped = url.startAccessingSecurityScopedResource()
    if scoped {
      activeURL = url
    }

    let fileCount = countLyricFiles(in: url)
    result([
      "path": url.path,
      "fileCount": fileCount,
      "scoped": scoped,
    ])
  }

  public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    isPresenting = false
    if let result = pendingResult {
      pendingResult = nil
      result(nil)
    }
  }

  // MARK: - Helpers

  private func releaseActive() {
    if let url = activeURL {
      url.stopAccessingSecurityScopedResource()
      activeURL = nil
    }
  }

  private func countLyricFiles(in url: URL) -> Int {
    let lyricExtensions: Set<String> = ["lrc", "txt", "srt", "vtt", "ass", "ssa"]
    let keys: [URLResourceKey] = [.isRegularFileKey]
    guard
      let enumerator = FileManager.default.enumerator(
        at: url,
        includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles]
      )
    else {
      return 0
    }
    var count = 0
    for case let fileURL as URL in enumerator {
      guard lyricExtensions.contains(fileURL.pathExtension.lowercased()) else {
        continue
      }
      let values = try? fileURL.resourceValues(forKeys: Set(keys))
      if values?.isRegularFile == true {
        count += 1
      }
    }
    return count
  }

  private func topViewController() -> UIViewController? {
    var root: UIViewController?
    if #available(iOS 13.0, *) {
      let scene = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
        ?? UIApplication.shared.connectedScenes
          .compactMap { $0 as? UIWindowScene }
          .first
      root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
        ?? scene?.windows.first?.rootViewController
    }
    while let presented = root?.presentedViewController {
      root = presented
    }
    return root
  }
}
