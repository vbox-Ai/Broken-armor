import 'dart:io';

import 'package:flutter/services.dart';

/// 把已下载的安装包交给系统分享面板。
///
/// 原生通道 `prompt_vault/share`：
/// - Android：`Intent.ACTION_SEND` + FileProvider content:// + `FLAG_GRANT_READ_URI_PERMISSION`
///   （`MainActivity.kt`），`createChooser` 弹分享面板；
/// - iOS：`UIActivityViewController(activityItems: [URL])`（`AppDelegate.swift`），
///   可 AirDrop / 存到「文件」/ 发给其它 App。
abstract final class PackageShare {
  static const MethodChannel _channel = MethodChannel('prompt_vault/share');

  /// 返回 true 表示系统分享面板已被唤起；false 表示文件不在 / 平台异常 / 无面板。
  static Future<bool> shareFile(
    String path, {
    String mime = 'application/vnd.android.package-archive',
    String title = '分享安装包',
  }) async {
    if (path.isEmpty) return false;
    try {
      if (!await File(path).exists()) return false;
      final bool? ok = await _channel.invokeMethod<bool>(
        'shareFile',
        <String, Object?>{'path': path, 'mime': mime, 'title': title},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
