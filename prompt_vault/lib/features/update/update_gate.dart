import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/app_version.dart';
import '../../core/update/update_center.dart';
import '../../core/update/update_models.dart';
import '../../core/update/update_prefs.dart';
import '../../core/update/update_service.dart';
import '../legal/terms_gate.dart' show kTermsPrefsKey, kTermsVersion;
import 'update_sheet.dart';

/// 启动与设置页共用的更新入口（v1.9.8）：
/// 查 GitHub release latest → 比版本 → 记到 [UpdateCenter]。
///
/// * 启动时（`_RootShellState.initState` 的 post-frame 回调，`force=false`）**每次冷启动都查**，
///   不再有 24h 节流：有新版本只更新 [UpdateCenter]，由 RootShell 弹顶部小悬浮窗
///   （稍后更新 = 关浮窗；马上更新 = 切到设置页，检查更新行红色高亮）；
/// * 设置页点「检查更新」（`force=true`）：直接弹完整的更新弹层（测速 / 下载 / 安装）。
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
      final UpdateCenter center = UpdateCenter.instance;
      center.checking = true;
      final UpdateInfo? info = await UpdateService().fetchLatest();
      center.checking = false;
      unawaited(prefs.setInt(UpdatePrefs.lastCheck, DateTime.now().millisecondsSinceEpoch));

      if (info == null) {
        if (force && context.mounted) _notice(context, '检查更新失败，请稍后再试');
        return;
      }
      if (!info.isNewerThan(kAppVersion, kAppBuild)) {
        center.clear();
        if (force && context.mounted) _notice(context, '已是最新版本 $appVersionLabel');
        return;
      }
      center.setAvailable(info);
      if (!force) return; // 启动检查：交给 RootShell 的顶部小悬浮窗
      if (!context.mounted) return;
      await showUpdateSheet(context, info, prefs: prefs);
    } catch (_) {
      // 无网络、插件缺失、测试环境：静默
      UpdateCenter.instance.checking = false;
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
