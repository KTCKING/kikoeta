/// iOS 目录选择（UIDocumentPicker + security-scoped 访问）。
///
/// 只在 iOS 上调用；其他平台的方法调用会抛 MissingPluginException，
/// 由调用方按平台判断规避。
library;

import 'package:flutter/services.dart';

class IosPickedFolder {
  const IosPickedFolder({
    required this.path,
    required this.fileCount,
    required this.scoped,
  });

  final String path;
  final int fileCount;

  /// 是否成功取得 security-scoped 授权（false 时目录在应用容器内）。
  final bool scoped;
}

class IosFiles {
  IosFiles._();

  static const MethodChannel channel = MethodChannel('kikoeta/ios_files');

  /// 弹出系统文件选择器挑一个目录；用户取消返回 null。
  ///
  /// [extensions] 只用于统计目录内目标文件数量，不限制可选目录。
  static Future<IosPickedFolder?> pickFolder({
    List<String> extensions = const [],
  }) async {
    final map = await channel.invokeMapMethod<String, Object?>(
      'pickLyricsFolder',
      <String, Object?>{'extensions': extensions},
    );
    if (map == null) return null;
    final path = map['path'] as String?;
    if (path == null || path.isEmpty) return null;
    return IosPickedFolder(
      path: path,
      fileCount: (map['fileCount'] as num?)?.toInt() ?? 0,
      scoped: map['scoped'] as bool? ?? false,
    );
  }

  /// 释放上一次选择持有的 security scope。导入流程结束后必须调用，
  /// 否则系统会一直认为应用占用着用户目录。
  static Future<void> release() async {
    try {
      await channel.invokeMethod<void>('releaseLyricsFolder');
    } catch (_) {
      // 释放失败不影响导入结果。
    }
  }
}
