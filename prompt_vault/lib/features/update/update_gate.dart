import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/app_version.dart';
import '../../core/update/update_models.dart';
import '../../core/update/update_prefs.dart';
import '../../core/update/update_service.dart';
import '../legal/terms_gate.dart' show kTermsPrefsKey, kTermsVersion;
import 'update_sheet.dart';

/// 启动与设置页共用的更新入口（需求 #11）：
/// 24h 节流 → 查 latest → 比版本 → 弹层。
///
/// 启动时由 `_RootShellState.initState` 的 post-frame 回调触发；设置页
/// 「检查更新」用 `force: true` 无视节流与跳过记录。
abstract final class UpdateGate {
  /// `main()` 里置 true 后启动才会联网。
  ///
  /// widget 测试直接 `pumpWidget` 构造 RootShell 时保持 false，否则
  /// `HttpClient` 的真连接会让 `pumpAndSettle` 卡超时。
  static bool armed = false;

  /// 查一次版本并按需弹层。任何异常都吞掉，绝不打扰启动与点按。
  static Future<void> check(BuildContext context, {bool force = false}) async {
    if (!force && !armed) return;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      // 还没同意使用规范（被规范弹窗挡着）：先不查更新，别在它底下偷偷弹更新弹层。
      if (!force && (prefs.getInt(kTermsPrefsKey) ?? 0) < kTermsVersion) return;
      final int now = DateTime.now().millisecondsSinceEpoch;
      if (!force) {
        final int last = prefs.getInt(UpdatePrefs.lastCheck) ?? 0;
        if (now - last < UpdatePrefs.interval.inMilliseconds) return;
      }

      final UpdateInfo? info = await UpdateService().fetchLatest();
      unawaited(prefs.setInt(UpdatePrefs.lastCheck, now));

      if (info == null) {
        if (force && context.mounted) _notice(context, '检查更新失败，请稍后再试');
        return;
      }
      if (!info.isNewerThan(kAppVersion, kAppBuild)) {
        if (force && context.mounted) _notice(context, '已是最新版本 $appVersionLabel');
        return;
      }
      if (!force && prefs.getString(UpdatePrefs.skippedTag) == info.tag) return;
      if (!context.mounted) return;
      await showUpdateSheet(context, info, prefs: prefs);
    } catch (_) {
      // 无网络、插件缺失、测试环境：静默
    }
  }

  static void _notice(BuildContext context, String text) {
    try {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(text),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (_) {
      // 没有 ScaffoldMessenger 时什么都不做
    }
  }
}
