import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:prompt_vault/app.dart';
import 'package:prompt_vault/core/l10n/locale_controller.dart';
import 'package:prompt_vault/core/theme/app_theme.dart';
import 'package:prompt_vault/core/theme/font_scale_controller.dart';
import 'package:prompt_vault/core/theme/theme_controller.dart';
import 'package:prompt_vault/core/theme/tokens.dart';
import 'package:prompt_vault/data/repository.dart';
import 'package:prompt_vault/features/legal/terms_gate.dart';
import 'package:prompt_vault/features/shell/root_shell.dart';

Widget _app(SharedPreferences prefs) => App(
      prefs: prefs,
      localeController: LocaleController(prefs.getString(LocaleController.prefsKey)),
      themeController: ThemeController(prefs),
      fontScaleController:
          FontScaleController(prefs.getDouble(FontScaleController.prefsKey)),
      repository: PromptRepository(),
      splash: false,
    );

Widget _gateHarness({
  required SharedPreferences prefs,
  required VoidCallback onAccepted,
  VoidCallback? onReject,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.dark(),
    home: TermsGate(prefs: prefs, onAccepted: onAccepted, onReject: onReject),
  );
}

/// 找到 label 所在按钮（最近的带渐变装饰的 Container）的渐变色。
Color? _buttonColor(WidgetTester tester, String label) {
  final Iterable<Element> ancestors =
      find.ancestor(of: find.text(label), matching: find.byType(Container)).evaluate();
  for (final Element e in ancestors) {
    final Widget w = e.widget;
    if (w is Container) {
      final Decoration? d = w.decoration;
      if (d is BoxDecoration) {
        final Gradient? g = d.gradient;
        if (g is LinearGradient) return g.colors.first;
      }
    }
  }
  return null;
}

void main() {
  testWidgets('首次安装启动：弹出使用规范，点「同意」后进入并落盘版本号', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(_app(prefs));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('使用规范与免责声明'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);
    expect(find.text('同意'), findsOneWidget);
    expect(find.textContaining('本软件是提示词的本地整理与检索工具'), findsOneWidget);
    expect(find.textContaining('点击「拒绝」将退出且无法使用'), findsOneWidget);
    expect(prefs.getInt(kTermsPrefsKey), isNull);

    await tester.tap(find.text('同意'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('使用规范与免责声明'), findsNothing);
    expect(prefs.getInt(kTermsPrefsKey), kTermsVersion);
    expect(find.byType(RootShell), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已同意（或升级后规范版本未变）：启动不再弹规范', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{
      kTermsPrefsKey: kTermsVersion,
    });
    final SharedPreferences prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(_app(prefs));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('使用规范与免责声明'), findsNothing);
    expect(find.byType(RootShell), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('规范升版（旧版本号 < 当前）：重新弹出征询', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{
      kTermsPrefsKey: kTermsVersion - 1,
    });
    final SharedPreferences prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(_app(prefs));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('使用规范与免责声明'), findsOneWidget);
    expect(prefs.getInt(kTermsPrefsKey), kTermsVersion - 1);
  });

  testWidgets('拒绝按钮红色高亮、同意按钮绿色高亮；拒绝不落盘并触发退出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    bool accepted = false;
    bool rejected = false;

    await tester.pumpWidget(_gateHarness(
      prefs: prefs,
      onAccepted: () => accepted = true,
      onReject: () => rejected = true,
    ));
    await tester.pump();

    expect(_buttonColor(tester, '拒绝'), AppTokens.dark.rose);
    expect(_buttonColor(tester, '同意'), AppTokens.dark.mint);

    await tester.tap(find.text('拒绝'));
    await tester.pump();
    expect(rejected, isTrue);
    expect(accepted, isFalse);
    expect(prefs.getInt(kTermsPrefsKey), isNull);
    expect(find.text('使用规范与免责声明'), findsOneWidget);

    await tester.tap(find.text('同意'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(accepted, isTrue);
    expect(prefs.getInt(kTermsPrefsKey), kTermsVersion);
    expect(tester.takeException(), isNull);
  });
}
