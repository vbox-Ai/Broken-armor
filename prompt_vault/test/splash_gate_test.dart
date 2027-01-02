import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:prompt_vault/app.dart';
import 'package:prompt_vault/core/l10n/locale_controller.dart';
import 'package:prompt_vault/core/theme/font_scale_controller.dart';
import 'package:prompt_vault/core/theme/theme_controller.dart';
import 'package:prompt_vault/data/repository.dart';
import 'package:prompt_vault/features/legal/terms_gate.dart';
import 'package:prompt_vault/features/shell/root_shell.dart';
import 'package:prompt_vault/features/splash/splash_gate.dart';

void main() {
  testWidgets('SplashGate 先画徽标/标题，播完（2s）回调 onDone 一次', (WidgetTester tester) async {
    int done = 0;
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: SplashGate(onDone: () => done++),
      ),
    );
    await tester.pump();
    expect(find.text('Prompt Vault'), findsOneWidget);
    expect(find.text('AI PROMPT · VAULT · OFFLINE'), findsOneWidget);
    expect(done, 0);

    await tester.pump(const Duration(milliseconds: 1200));
    expect(done, 0);

    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    expect(done, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('App 启动先播启动动效，播完自动收起露出主界面', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues(<String, Object>{
      kTermsPrefsKey: kTermsVersion,
    });
    final SharedPreferences prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      App(
        prefs: prefs,
        localeController: LocaleController(prefs.getString(LocaleController.prefsKey)),
        themeController: ThemeController(prefs),
        fontScaleController:
            FontScaleController(prefs.getDouble(FontScaleController.prefsKey)),
        repository: PromptRepository(),
      ),
    );
    await tester.pump();
    expect(find.byType(SplashGate), findsOneWidget);
    expect(find.byType(RootShell), findsOneWidget); // 主界面已在动效下面

    await tester.pump(const Duration(milliseconds: 1400));
    expect(find.byType(SplashGate), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(find.byType(SplashGate), findsNothing);
    expect(find.byType(RootShell), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
