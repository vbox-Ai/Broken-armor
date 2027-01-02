import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/l10n/locale_controller.dart';
import 'core/router.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/font_scale_controller.dart';
import 'core/theme/theme_controller.dart';
import 'data/repository.dart';
import 'features/legal/terms_gate.dart';
import 'features/splash/splash_gate.dart';
import 'features/shell/root_shell.dart';
import 'l10n/gen/app_localizations.dart';

/// 应用根：四作用域（Locale / Theme / FontScale / Repo）+ MaterialApp。
class App extends StatefulWidget {
  const App({
    super.key,
    required this.prefs,
    required this.localeController,
    required this.themeController,
    required this.fontScaleController,
    required this.repository,
    this.splash = true,
  });

  /// 启动动效（测试可关掉，免得挡住点击）。
  final bool splash;

  final SharedPreferences prefs;
  final LocaleController localeController;
  final ThemeController themeController;
  final FontScaleController fontScaleController;
  final PromptRepository repository;

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  /// 首次安装（或规范升版）后还没点「同意」：整屏盖使用规范，拒绝即退出。
  late bool _needsTerms;

  /// 启动动效还在播。
  late bool _showSplash;

  @override
  void initState() {
    super.initState();
    _needsTerms =
        (widget.prefs.getInt(kTermsPrefsKey) ?? 0) < kTermsVersion;
    _showSplash = widget.splash;
    widget.localeController.addListener(_persistLocale);
    widget.fontScaleController.addListener(_persistFontScale);
  }

  @override
  void dispose() {
    widget.localeController.removeListener(_persistLocale);
    widget.fontScaleController.removeListener(_persistFontScale);
    super.dispose();
  }

  /// 语言写盘：内存态已先改，写盘失败不回滚（与 LocaleController 约定一致）。
  void _persistLocale() {
    final String tag = widget.localeController.tag;
    unawaited(widget.prefs.setString(LocaleController.prefsKey, tag));
  }

  /// 字号写盘：同上，内存态优先。
  void _persistFontScale() {
    final double scale = widget.fontScaleController.scale;
    unawaited(widget.prefs.setDouble(FontScaleController.prefsKey, scale));
  }

  @override
  Widget build(BuildContext context) {
    return LocaleScope(
      controller: widget.localeController,
      child: ThemeScope(
        controller: widget.themeController,
        child: FontScaleScope(
          controller: widget.fontScaleController,
          child: RepoScope(
            repo: widget.repository,
            child: Builder(
              builder: (BuildContext ctx) {
                final LocaleController locale = LocaleScope.of(ctx);
                final ThemeController theme = ThemeScope.of(ctx);
                return MaterialApp(
                  title: 'Prompt Vault',
                  debugShowCheckedModeBanner: false,
                  theme: AppTheme.light(),
                  darkTheme: AppTheme.dark(),
                  themeMode: theme.mode,
                  // 全站字号：只换 textScaler，不动任何布局参数。
                  builder: (BuildContext bctx, Widget? child) {
                    final FontScaleController fsc = FontScaleScope.of(bctx);
                    final Widget base = child ?? const SizedBox.shrink();
                    // 层序（自下而上）：界面 → 规范（未同意时）→ 启动动效。
                    // 规范盖在 Navigator 之上：点不到底下界面，返回键也退不掉；同意后撤掉并落盘。
                    final List<Widget> layers = <Widget>[
                      base,
                      if (_needsTerms)
                        Positioned.fill(
                          child: PopScope(
                            canPop: false,
                            child: TermsGate(
                              prefs: widget.prefs,
                              onAccepted: () {
                                if (mounted) {
                                  setState(() => _needsTerms = false);
                                }
                              },
                            ),
                          ),
                        ),
                      if (_showSplash)
                        Positioned.fill(
                          // 动效播放期间吃掉所有点按（下面可能是规范弹窗或首页）。
                          child: AbsorbPointer(
                            child: SplashGate(
                              onDone: () {
                                if (mounted) setState(() => _showSplash = false);
                              },
                            ),
                          ),
                        ),
                    ];
                    final Widget content = layers.length == 1
                        ? base
                        : Stack(fit: StackFit.expand, children: layers);
                    return MediaQuery(
                      data: MediaQuery.of(bctx).copyWith(
                        textScaler: TextScaler.linear(fsc.scale),
                      ),
                      child: content,
                    );
                  },
                  locale: locale.locale,
                  supportedLocales: kSupportedLocales,
                  // 不用 AppL10n.localizationsDelegates：生成文件引用
                  // flutter_localizations 的 GlobalMaterialLocalizations，
                  // 与 material_ui / cupertino_ui 的类型不是同一套。
                  localizationsDelegates:
                      const <LocalizationsDelegate<dynamic>>[
                    AppL10n.delegate,
                    GlobalMaterialLocalizations.delegate,
                    GlobalCupertinoLocalizations.delegate,
                    GlobalWidgetsLocalizations.delegate,
                  ],
                  localeListResolutionCallback: (
                    List<Locale>? locales,
                    Iterable<Locale> supported,
                  ) {
                    if (locales == null || locales.isEmpty) {
                      return supported.first;
                    }
                    return resolveLocale(locales.first);
                  },
                  onGenerateRoute: AppRouter.onGenerateRoute,
                  home: const RootShell(),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
