import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'core/l10n/locale_controller.dart';
import 'core/motion/haptics.dart';
import 'core/theme/font_scale_controller.dart';
import 'core/theme/theme_controller.dart';
import 'core/translate/translator.dart';
import 'data/repository.dart';
import 'features/update/update_gate.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final SharedPreferences prefs = await SharedPreferences.getInstance();
  final String? storedLocale = prefs.getString(LocaleController.prefsKey);
  final double? storedFontScale = prefs.getDouble(FontScaleController.prefsKey);

  // 触感反馈是全局单例：启动前接上落盘，首屏第一次按键就按用户的档位震。
  Haptics.instance.bind(prefs);
  // 翻译语言同理：详情页翻译键要用同一份落盘（语言 + 译文缓存）。
  await TranslationController.instance.bind(prefs);

  // 启动更新检查上膛（需求 #11）：首帧后 RootShell 会静默查一次。
  UpdateGate.armed = true;

  // 语料：首帧就用真实清单（assets/corpus/manifest.json + 逐条 md 正文）。
  // 读不到（旧包、资源被裁）时保持 seed 快照，不阻塞首屏。
  // 传 prefs：动态页「已读频道」要落盘，重启后不再把清掉的未读又点亮。
  final PromptRepository repository = PromptRepository(prefs: prefs);
  await repository.refreshCatalog();

  // 动态三源：先吃随包的那份 assets/news/feed.json，首帧立刻有内容；
  // 远程那份（CI 每三小时重写）放到首帧之后再补，不拖慢冷启动。
  await repository.refreshNews(bundle: rootBundle);
  // 「启动时同步」开关：关掉就不在启动时拉远程 feed，只用包内快照。
  // 键名与 settings_page.dart 的 kSyncOnStart 一致。
  if (prefs.getBool('settings.syncOnStart') ?? true) {
    unawaited(repository.refreshNews());
    // 远程刷新语料：仓库里新上传的提示词（manifest 里多出来的条目）会自动补进来。
    // 与 feed 一样放到首帧之后静默进行，不阻塞冷启动。
    unawaited(repository.refreshCatalog(remote: true));
  }

  runApp(
    App(
      prefs: prefs,
      localeController: LocaleController(storedLocale),
      themeController: ThemeController(prefs),
      fontScaleController: FontScaleController(storedFontScale),
      repository: repository,
    ),
  );
}
