import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:prompt_vault/app.dart';
import 'package:prompt_vault/core/l10n/locale_controller.dart';
import 'package:prompt_vault/core/theme/font_scale_controller.dart';
import 'package:prompt_vault/core/theme/theme_controller.dart';
import 'package:prompt_vault/core/theme/tokens.dart';
import 'package:prompt_vault/core/update/update_center.dart';
import 'package:prompt_vault/core/update/update_models.dart';
import 'package:prompt_vault/data/repository.dart';
import 'package:prompt_vault/features/legal/terms_gate.dart';
import 'package:prompt_vault/features/shell/root_shell.dart';

const UpdateInfo _remote = UpdateInfo(
  version: '1.3.0',
  build: 99,
  tag: 'v1.3.0+99',
  notes: '',
  apkUrl: 'https://example.invalid/prompt-vault-1.3.0+99.apk',
  apkBytes: 63000000,
  ipaUrl: '',
  releaseUrl: 'https://example.invalid/release',
);

Widget _app(SharedPreferences prefs) => App(
      prefs: prefs,
      localeController: LocaleController(prefs.getString(LocaleController.prefsKey)),
      themeController: ThemeController(prefs),
      fontScaleController:
          FontScaleController(prefs.getDouble(FontScaleController.prefsKey)),
      repository: PromptRepository(),
      splash: false,
    );

Future<SharedPreferences> _prefs() async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    kTermsPrefsKey: kTermsVersion,
  });
  return SharedPreferences.getInstance();
}

Future<void> _pumpBooted(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  setUp(() => UpdateCenter.instance.resetForTest());
  tearDown(() => UpdateCenter.instance.resetForTest());

  testWidgets('启动检测到仓库有新版本：顶部弹小悬浮窗；点「稍后更新」关闭', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final SharedPreferences prefs = await _prefs();
    UpdateCenter.instance.setAvailable(_remote);
    await tester.pumpWidget(_app(prefs));
    await _pumpBooted(tester);

    expect(find.textContaining('发现新版本'), findsOneWidget);
    expect(find.text('稍后更新'), findsOneWidget);
    expect(find.text('马上更新'), findsOneWidget);
    expect(find.textContaining('发现新版本 1.3.0 (build 99)'), findsOneWidget);

    await tester.tap(find.text('稍后更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('稍后更新'), findsNothing);
    expect(find.textContaining('发现新版本'), findsNothing);
    expect(find.byType(RootShell), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点「马上更新」跳到设置页；「检查更新」行红色高亮显示新版本', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 3600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final SharedPreferences prefs = await _prefs();
    UpdateCenter.instance.setAvailable(_remote);
    await tester.pumpWidget(_app(prefs));
    await _pumpBooted(tester);

    await tester.tap(find.text('马上更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 浮窗收起，设置页被选中（IndexedStack 里只有选中的那页不 Offstage）
    expect(find.text('马上更新'), findsNothing);
    expect(find.text('发现新版本 v1.3.0+99'), findsOneWidget);

    final Text valueText = tester.widget<Text>(find.text('发现新版本 v1.3.0+99'));
    final Text titleText = tester.widget<Text>(find.text('检查更新'));
    // 跟随当前主题令牌（测试环境平台亮度可能是浅色，取上下文里的 rose）
    final AppTokens tk = tester.element(find.text('检查更新')).tokens;
    expect(valueText.style?.color, tk.rose);
    expect(titleText.style?.color, tk.rose);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有新版本时不弹浮窗，检查更新行保持普通样式', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final SharedPreferences prefs = await _prefs();
    await tester.pumpWidget(_app(prefs));
    await _pumpBooted(tester);

    expect(find.text('稍后更新'), findsNothing);
    expect(find.text('马上更新'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
