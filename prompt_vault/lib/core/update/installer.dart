import 'dart:io';

import 'package:flutter/services.dart';

/// 直装结果：区分「已唤起安装器」「缺安装未知应用权限」「文件/原生异常」，
/// 界面据此决定是关弹层、提示去设置页后自动重试，还是退回系统分享。
enum InstallOutcome { ok, needPermission, missing, unsupported, failed }

/// Android 侧把下载好的 apk 交给系统安装器（需求 #11）。
///
/// `MainActivity` 里注册了同名 channel：
/// - `install`：返回字符串码 `ok` / `permission` / `missing` / `error:<原因>`；
///   缺「安装未知应用」权限时顺带跳到系统授权页；
/// - `canInstall`：当前是否已获得该权限（低版本恒 true）；
/// - `settings`：只打开授权页（不发起安装）。
abstract final class ApkInstaller {
  static const MethodChannel _channel = MethodChannel('prompt_vault/install');

  /// 当前平台能否直装。
  static bool get supported {
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  /// 带原因码的直装。旧版原生返回 bool 时也能兼容（true → ok，false → failed）。
  static Future<InstallOutcome> installDetailed(String path) async {
    if (path.isEmpty) return InstallOutcome.missing;
    if (!supported) return InstallOutcome.unsupported;
    try {
      final Object? raw = await _channel.invokeMethod<Object>(
        'install',
        <String, Object?>{'path': path},
      );
      if (raw is bool) return raw ? InstallOutcome.ok : InstallOutcome.failed;
      final String code = raw is String ? raw : '';
      if (code == 'ok') return InstallOutcome.ok;
      if (code == 'permission') return InstallOutcome.needPermission;
      if (code == 'missing') return InstallOutcome.missing;
      return InstallOutcome.failed;
    } on PlatformException catch (e) {
      if (e.code == 'permission') return InstallOutcome.needPermission;
      if (e.code == 'missing') return InstallOutcome.missing;
      return InstallOutcome.failed;
    } catch (_) {
      return InstallOutcome.failed;
    }
  }

  /// 成功唤起安装器返回 true；其它一律 false（需要细节用 [installDetailed]）。
  static Future<bool> install(String path) async {
    return await installDetailed(path) == InstallOutcome.ok;
  }

  /// 当前是否已获得「安装未知应用」权限（Android 8+；低版本恒 true）。
  static Future<bool> canInstall() async {
    if (!supported) return false;
    try {
      final bool? ok = await _channel.invokeMethod<bool>('canInstall');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 只打开系统「安装未知应用」授权页。
  static Future<bool> openInstallSettings() async {
    if (!supported) return false;
    try {
      final bool? ok = await _channel.invokeMethod<bool>('settings');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
