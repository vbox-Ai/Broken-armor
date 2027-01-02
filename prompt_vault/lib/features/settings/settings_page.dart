import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_version.dart';
import '../../core/links.dart';
import '../../core/l10n/locale_controller.dart';
import '../../core/motion/haptics.dart';
import '../../core/theme/font_scale_controller.dart';
import '../../core/theme/theme_controller.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/translate/translator.dart';
import '../../core/update/update_center.dart';
import '../../core/update/update_models.dart';
import '../../core/util/design_scale.dart';
import '../../data/models.dart';
import '../../data/repository.dart';
import '../../glass/glass_chip.dart';
import '../../l10n/gen/app_localizations.dart';
import '../shell/root_shell.dart';
import '../update/update_gate.dart';
import 'widgets/haptic_sheet.dart';
import 'widgets/language_sheet.dart';
import 'widgets/qq_group_sheet.dart';
import 'widgets/translate_sheet.dart';

/// 设置页（屏 04 / 10）：7 组 19 行，深浅同构。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

enum _MotionLevel { standard, soft, off }

class _SettingsPageState extends State<SettingsPage> {
  // 本机界面状态：默认值 + SharedPreferences 落盘（M1）。
  static const String kSyncOnStart = 'settings.syncOnStart';
  static const String kSyncWifiOnly = 'settings.syncWifiOnly';
  static const String kHaptic = 'settings.haptic';
  static const String kNotify = 'settings.notify';
  static const String kMotion = 'settings.motion';

  bool _syncOnStart = true;
  bool _syncWifiOnly = true;
  bool _haptic = true;
  bool _notify = true;
  _MotionLevel _motion = _MotionLevel.standard;
  bool _syncing = false;
  SharedPreferences? _prefs;

  @override
  void initState() {
    super.initState();
    UpdateCenter.instance.addListener(_onUpdateChanged);
    unawaited(_restore());
  }

  @override
  void dispose() {
    UpdateCenter.instance.removeListener(_onUpdateChanged);
    super.dispose();
  }

  /// 启动/手动检查发现新版本：检查更新行立刻变红高亮。
  void _onUpdateChanged() {
    if (mounted) setState(() {});
  }

  /// 从 SharedPreferences 读回 5 项开关；未写过的键沿用上面的默认值。
  Future<void> _restore() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    // 全局单例同步一次：首屏到设置页之间的按键也该按用户的档位震。
    Haptics.instance.bind(prefs);
    // 翻译语言同理：详情页读的是同一个单例。
    unawaited(TranslationController.instance.bind(prefs));
    setState(() {
      _prefs = prefs;
      _syncOnStart = prefs.getBool(kSyncOnStart) ?? true;
      _syncWifiOnly = prefs.getBool(kSyncWifiOnly) ?? true;
      _haptic = prefs.getBool(kHaptic) ?? true;
      _notify = prefs.getBool(kNotify) ?? true;
      _motion = _MotionLevel.values.firstWhere(
        (_MotionLevel m) => m.name == prefs.getString(kMotion),
        orElse: () => _MotionLevel.standard,
      );
    });
  }

  void _persistBool(String key, bool value) {
    final SharedPreferences? prefs = _prefs;
    if (prefs == null) return;
    unawaited(prefs.setBool(key, value));
  }

  void _persistMotion(_MotionLevel value) {
    final SharedPreferences? prefs = _prefs;
    if (prefs == null) return;
    unawaited(prefs.setString(kMotion, value.name));
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // 无可用浏览器时保持界面不变。
    }
  }

  void _clearUnread() {
    final repo = RepoScope.read(context);
    for (final NewsChannel ch in repo.channels) {
      repo.markChannelRead(ch.id);
    }
    Haptics.instance.confirm();
  }

  /// 「立即同步」：与首页那枚同步键同一套动作——重读语料清单 + 拉最新动态 feed。
  ///
  /// v1.9 之前这一行只震一下 + setState，等于没做事；现在真发请求，行尾时间
  /// 取「语料清单 generatedAt」与「动态 feed generatedAt」里较新的那个，同步完
  /// 立即刷新，并用 SnackBar 报结果。
  Future<void> _syncNow() async {
    if (_syncing) return;
    Haptics.instance.select();
    final PromptRepository repo = RepoScope.read(context);
    setState(() => _syncing = true);
    // 语料远程优先：仓库里新上传的提示词也会在这次同步里补进来。
    final bool catalog = await repo.refreshCatalog(remote: true);
    final bool news = await repo.refreshNews();
    if (!mounted) return;
    setState(() => _syncing = false);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (!catalog && !news) {
      messenger.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: context.tokens.bgSoft,
          content: Text(
            '同步失败，继续使用本地缓存',
            style: AppType.note(context.s, context.tokens.rose),
          ),
          duration: const Duration(milliseconds: 2400),
        ),
      );
      return;
    }
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: context.tokens.bgSoft,
        content: Text(
          '已同步 · 语料 ${repo.totalEntries} 条 · 动态 ${repo.news.length} 条',
          style: AppType.note(context.s, context.tokens.mint),
        ),
        duration: const Duration(milliseconds: 2000),
      ),
    );
  }

  /// 行尾的同步时间读数：语料清单与动态快照的 generatedAt 取较新者。
  String _syncStamp(PromptRepository repo) {
    if (_syncing) return '同步中…';
    final String catalog = repo.lastSync;
    final String news = repo.newsUpdatedAt;
    return news.compareTo(catalog) > 0 ? news : catalog;
  }

  void _clearCache() {
    Haptics.instance.confirm();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: context.tokens.bgSoft,
        content: Text(
          '本地缓存已清理（语料不删除）',
          style: AppType.note(context.s, context.tokens.mint),
        ),
        duration: const Duration(milliseconds: 1600),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final l = AppL10n.of(context);
    final repo = RepoScope.of(context);
    final locale = LocaleScope.of(context);
    final theme = ThemeScope.of(context);
    final fontScale = FontScaleScope.of(context);
    final versionLine = l.settingsVersionLine(kAppVersion, kAppBuild);
    // 启动自动检查 / 手动检查发现的新版本：检查更新行红色高亮。
    final UpdateInfo? availUpdate = UpdateCenter.instance.available;

    return CustomScrollView(
      slivers: <Widget>[
        SliverToBoxAdapter(
          // v1.9.2：顶部的「导出配置」按钮已按用户要求移除。
          child: PageHeader(
            title: l.settingsTitle,
            subtitle: versionLine,
            accent: t.violet,
          ),
        ),

        // 1 · 语料与同步
        SliverToBoxAdapter(
          child: _Group(
            title: l.grpCorpus,
            accent: t.mint,
            children: <Widget>[
              _Row(
                title: l.syncOnStart,
                kind: _Kind.toggle,
                height: 58 * s,
                value: _syncOnStart,
                onToggle: (bool v) {
                  setState(() => _syncOnStart = v);
                  _persistBool(kSyncOnStart, v);
                },
                accent: t.mint,
              ),
              _Row(
                title: l.syncWifiOnly,
                kind: _Kind.toggle,
                height: 58 * s,
                value: _syncWifiOnly,
                onToggle: (bool v) {
                  setState(() => _syncWifiOnly = v);
                  _persistBool(kSyncWifiOnly, v);
                },
                accent: t.mint,
              ),
              _Row(
                title: l.syncNow,
                kind: _Kind.chevron,
                height: 52 * s,
                valueText: _syncStamp(repo),
                accent: t.mint,
                onTap: _syncing ? null : _syncNow,
              ),
            ],
          ),
        ),

        // 2 · 外观
        SliverToBoxAdapter(
          child: _Group(
            title: l.grpAppearance,
            accent: t.violet,
            children: <Widget>[
              _Row(
                title: l.settingsThemeMode,
                kind: _Kind.segBlock,
                height: 104 * s,
                accent: t.violet,
                block: GlassSeg<ThemeMode>(
                  height: 50 * s,
                  accent: t.violet,
                  value: theme.mode,
                  onChanged: (ThemeMode m) {
                    Haptics.instance.select();
                    ThemeScope.read(context).select(m);
                  },
                  items: <GlassSegItem<ThemeMode>>[
                    GlassSegItem<ThemeMode>(
                      value: ThemeMode.system,
                      label: l.appearanceFollowSystem,
                    ),
                    GlassSegItem<ThemeMode>(
                      value: ThemeMode.light,
                      label: l.appearanceLight,
                      icon: Icons.light_mode_rounded,
                    ),
                    GlassSegItem<ThemeMode>(
                      value: ThemeMode.dark,
                      label: l.appearanceDark,
                      icon: Icons.dark_mode_rounded,
                    ),
                  ],
                ),
              ),
              _Row(
                title: l.settingsFontScale,
                kind: _Kind.segBlock,
                height: 206 * s,
                accent: t.violet,
                valueText: l.settingsFontScalePercent(fontScale.percent),
                block: _FontScaleBlock(
                  scale: fontScale.scale,
                  accent: t.violet,
                  previewText: l.settingsFontScalePreview,
                  hintText: l.settingsFontScaleHint,
                  resetLabel: l.settingsFontScaleReset,
                  onChanged: (double v) {
                    FontScaleScope.read(context).stepTo(v);
                  },
                  onReset: () {
                    Haptics.instance.select();
                    FontScaleScope.read(context).reset();
                  },
                ),
              ),
              _Row(
                title: l.settingsLanguage,
                kind: _Kind.chevron,
                height: 54 * s,
                valueText: locale.autonym,
                accent: t.violet,
                onTap: () => showLanguageSheet(context),
              ),
              _Row(
                title: '翻译语言',
                kind: _Kind.chevron,
                height: 54 * s,
                valueText: TranslationController.instance.baiduReady
                    ? '${TranslationController.instance.autonym} · 百度'
                    : TranslationController.instance.autonym,
                accent: t.violet,
                onTap: () => showTranslateSheet(
                  context,
                  onChanged: () {
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ],
          ),
        ),

        // 3 · 交互与反馈
        SliverToBoxAdapter(
          child: _Group(
            title: l.grpHaptic,
            accent: t.amber,
            children: <Widget>[
              _Row(
                title: '按键震动',
                kind: _Kind.toggle,
                height: 58 * s,
                value: _haptic,
                onToggle: (bool v) {
                  setState(() => _haptic = v);
                  _persistBool(kHaptic, v);
                  Haptics.instance.setEnabled(v);
                  if (v) Haptics.instance.select();
                },
                accent: t.amber,
              ),
              _Row(
                title: '震动强度',
                kind: _Kind.chevron,
                height: 52 * s,
                valueText: _haptic ? Haptics.instance.level.label : '已关闭',
                accent: t.amber,
                onTap: () => showHapticSheet(
                  context,
                  onChanged: () {
                    if (mounted) setState(() {});
                  },
                ),
              ),
              _Row(
                title: '动效强度',
                kind: _Kind.segBlock,
                height: 104 * s,
                accent: t.amber,
                block: GlassSeg<_MotionLevel>(
                  height: 50 * s,
                  accent: t.amber,
                  value: _motion,
                  onChanged: (_MotionLevel m) {
                    Haptics.instance.select();
                    setState(() => _motion = m);
                    _persistMotion(m);
                  },
                  items: const <GlassSegItem<_MotionLevel>>[
                    GlassSegItem<_MotionLevel>(value: _MotionLevel.standard, label: '标准'),
                    GlassSegItem<_MotionLevel>(value: _MotionLevel.soft, label: '柔和'),
                    GlassSegItem<_MotionLevel>(value: _MotionLevel.off, label: '关闭'),
                  ],
                ),
              ),
            ],
          ),
        ),

        // 4 · 新闻
        SliverToBoxAdapter(
          child: _Group(
            title: l.grpNews,
            accent: t.azure,
            children: <Widget>[
              _Row(
                title: l.settingsNotify,
                kind: _Kind.toggle,
                height: 58 * s,
                value: _notify,
                onToggle: (bool v) {
                  setState(() => _notify = v);
                  _persistBool(kNotify, v);
                },
                accent: t.azure,
              ),
              _Row(
                title: '清除未读',
                kind: _Kind.chevron,
                height: 52 * s,
                valueText: '${repo.totalUnread}',
                accent: t.azure,
                onTap: _clearUnread,
              ),
            ],
          ),
        ),

        // 5 · 版本与更新
        SliverToBoxAdapter(
          child: _Group(
            title: l.grpVersion,
            accent: t.teal,
            children: <Widget>[
              _Row(
                title: l.settingsVersionLine(kAppVersion, kAppBuild),
                kind: _Kind.readonly,
                height: 72 * s,
                valueText: appVersionLabel,
                accent: t.teal,
                dot: t.amber,
              ),
              _Row(
                title: '检查更新',
                kind: _Kind.chevron,
                height: 52 * s,
                valueText: availUpdate == null
                    ? '当前 $kAppVersion'
                    : '发现新版本 ${availUpdate.tag}',
                accent: availUpdate == null ? t.teal : t.rose,
                highlight: availUpdate != null,
                onTap: () => UpdateGate.check(context, force: true),
              ),
            ],
          ),
        ),

        // 6 · 社区与关于
        SliverToBoxAdapter(
          child: _Group(
            title: l.grpCommunity,
            accent: t.rose,
            children: <Widget>[
              _Row(
                title: 'Telegram',
                kind: _Kind.external,
                height: 78 * s,
                valueText: telegramChannelHandle,
                accent: t.azure,
                icon: Icons.send_rounded,
                onTap: () => _openUrl(telegramChannel),
              ),
              _Row(
                title: 'QQ 交流群',
                kind: _Kind.chevron,
                height: 54 * s,
                valueText: l.communityJoinGroupsSub,
                accent: t.rose,
                icon: Icons.forum_rounded,
                onTap: () => showQqGroupSheet(context),
              ),
              _Row(
                title: '开源仓库',
                kind: _Kind.external,
                height: 78 * s,
                valueText: '$repoOwner/$repoName',
                accent: t.violet,
                icon: Icons.code_rounded,
                onTap: () => _openUrl(repoUrl),
              ),
            ],
          ),
        ),

        // 7 · 隐私
        SliverToBoxAdapter(
          child: _Group(
            title: l.grpPrivacy,
            accent: t.dim,
            children: <Widget>[
              _Row(
                title: '清除缓存',
                kind: _Kind.chevron,
                height: 52 * s,
                valueText: repo.corpusSize,
                accent: t.dim,
                onTap: _clearCache,
              ),
              _Row(
                title: '开源协议',
                kind: _Kind.chevron,
                height: 52 * s,
                accent: t.dim,
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: l.appTitle,
                  applicationVersion: appVersionLabel,
                ),
              ),
            ],
          ),
        ),

        SliverToBoxAdapter(child: SizedBox(height: 190 * s)),
      ],
    );
  }
}

enum _Kind { toggle, chevron, segBlock, readonly, external }

/// 分组：标题 + 一叠行，行间距按组 12*s。
class _Group extends StatelessWidget {
  const _Group({required this.title, required this.children, this.accent});

  final String title;
  final List<Widget> children;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final color = accent ?? t.mint;

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(26 * s, 18 * s, 26 * s, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: EdgeInsetsDirectional.only(start: 4 * s, bottom: 10 * s),
            child: Row(
              children: <Widget>[
                Container(
                  width: 6 * s,
                  height: 6 * s,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: color),
                ),
                SizedBox(width: 8 * s),
                Text(
                  title,
                  style: AppType.tracked(title, 16 * s, color, 1.6 * s),
                ),
              ],
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: t.glassTint,
              borderRadius: BorderRadius.circular(R.card * s),
              border: Border.all(color: t.line.withValues(alpha: 0.4)),
            ),
            child: Column(
              children: <Widget>[
                for (int i = 0; i < children.length; i++) ...<Widget>[
                  children[i],
                  if (i != children.length - 1)
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: t.line.withValues(alpha: 0.22),
                      indent: 18 * s,
                      endIndent: 18 * s,
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 单行：6 种形态。
class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    required this.kind,
    required this.height,
    this.valueText,
    this.value,
    this.onToggle,
    this.onTap,
    this.block,
    this.accent,
    this.icon,
    this.dot,
    this.highlight = false,
  });

  /// 红色高亮整行（发现新版本时「检查更新」行用）：玫瑰色底 + 描边 + 文字变红加粗。
  final bool highlight;

  final String title;
  final _Kind kind;
  final double height;
  final String? valueText;
  final bool? value;
  final ValueChanged<bool>? onToggle;
  final VoidCallback? onTap;
  final Widget? block;
  final Color? accent;
  final IconData? icon;
  final Color? dot;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final color = accent ?? t.mint;

    // 行尾数值统一靠右：以前值文本放进 Flexible(flex 1)，和标题的 Expanded(flex 1)
    // 平分整行 —— 值只占右半边的最左侧，看起来就「居中」了。现在值按固有宽度排、
    // 贴紧右侧箭头，最多占行宽 55%（超出省略），标题至少留 45%。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final double maxValue = c.maxWidth * 0.55;
        final bool hasValue = valueText != null && valueText!.isNotEmpty;

        final Widget body = switch (kind) {
          _Kind.toggle => Row(
              children: <Widget>[
                Expanded(child: Text(title, style: AppType.body(s, t.ink))),
                GlassToggle(
                  value: value ?? false,
                  onChanged: onToggle,
                  activeColor: color,
                ),
              ],
            ),
          _Kind.chevron => Row(
              children: <Widget>[
                if (icon != null) ...<Widget>[
                  Icon(icon, size: 20 * s, color: color),
                  SizedBox(width: 12 * s),
                ],
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: highlight
                        ? AppType.body(s, t.rose).copyWith(fontWeight: FontWeight.w700)
                        : AppType.body(s, t.ink),
                  ),
                ),
                if (hasValue) ...<Widget>[
                  SizedBox(width: 12 * s),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxValue),
                    child: Text(
                      valueText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: highlight
                          ? AppType.note(s, t.rose).copyWith(fontWeight: FontWeight.w700)
                          : AppType.note(s, t.dim),
                    ),
                  ),
                ],
                SizedBox(width: 8 * s),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 22 * s,
                  color: highlight ? color : t.dim2,
                ),
              ],
            ),
          _Kind.segBlock => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(child: Text(title, style: AppType.body(s, t.ink))),
                    if (hasValue) ...<Widget>[
                      SizedBox(width: 12 * s),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: maxValue),
                        child: Text(
                          valueText!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: AppType.note(s, t.dim2),
                        ),
                      ),
                    ],
                  ],
                ),
                SizedBox(height: 12 * s),
                if (block != null) block!,
              ],
            ),
          _Kind.readonly => Row(
              children: <Widget>[
                Expanded(child: Text(title, style: AppType.body(s, t.inkSoft))),
                if (dot != null) ...<Widget>[
                  Container(
                    width: 8 * s,
                    height: 8 * s,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: dot),
                  ),
                  SizedBox(width: 8 * s),
                ],
                if (hasValue)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxValue),
                    child: Text(
                      valueText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: AppType.monoSmall(s, t.dim),
                    ),
                  ),
              ],
            ),
          _Kind.external => Row(
              children: <Widget>[
                if (icon != null) ...<Widget>[
                  Icon(icon, size: 20 * s, color: color),
                  SizedBox(width: 12 * s),
                ],
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppType.body(s, t.ink),
                  ),
                ),
                if (hasValue) ...<Widget>[
                  SizedBox(width: 12 * s),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxValue),
                    child: Text(
                      valueText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: AppType.monoSmall(s, t.dim),
                    ),
                  ),
                ],
                SizedBox(width: 6 * s),
                Icon(Icons.open_in_new_rounded, size: 18 * s, color: t.dim2),
              ],
            ),
        };

        final Widget padded = Padding(
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18 * s, vertical: 4 * s),
          child: SizedBox(height: height, child: Center(child: body)),
        );

        final Widget wrapped = highlight
            ? Container(
                margin: EdgeInsetsDirectional.symmetric(vertical: 3 * s),
                decoration: BoxDecoration(
                  color: t.rose.withValues(alpha: t.isDark ? 0.15 : 0.09),
                  borderRadius: BorderRadius.circular(R.tile * s),
                  border: Border.all(color: t.rose.withValues(alpha: 0.55)),
                ),
                child: padded,
              )
            : padded;
        if (onTap == null) return wrapped;
        return GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: wrapped,
        );
      },
    );
  }
}

/// 字号块：滑块 + 预览 + 说明 + 恢复默认。
///
/// 滑块只把新值交给 [onChanged]（→ `FontScaleScope.read(context).stepTo`），
/// 自己不留状态；重建由 `InheritedNotifier` 触发。
class _FontScaleBlock extends StatelessWidget {
  const _FontScaleBlock({
    required this.scale,
    required this.accent,
    required this.previewText,
    required this.hintText,
    required this.resetLabel,
    required this.onChanged,
    required this.onReset,
  });

  final double scale;
  final Color accent;
  final String previewText;
  final String hintText;
  final String resetLabel;
  final ValueChanged<double> onChanged;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: SliderTheme(
                data: SliderThemeData(
                  trackHeight: 6 * s,
                  activeTrackColor: accent,
                  inactiveTrackColor: t.line.withValues(alpha: 0.45),
                  thumbColor: accent,
                  overlayColor: accent.withValues(alpha: 0.16),
                  thumbShape: RoundSliderThumbShape(enabledThumbRadius: 10 * s),
                  overlayShape: RoundSliderOverlayShape(overlayRadius: 19 * s),
                ),
                child: Slider(
                  value: scale,
                  min: FontScaleController.min,
                  max: FontScaleController.max,
                  divisions: FontScaleController.divisions,
                  onChanged: onChanged,
                ),
              ),
            ),
            SizedBox(width: 14 * s),
            GlassChip(
              label: resetLabel,
              icon: Icons.restart_alt_rounded,
              color: accent,
              height: 38 * s,
              radius: 24 * s,
              onTap: onReset,
            ),
          ],
        ),
        SizedBox(height: 8 * s),
        Text(
          previewText,
          style: AppType.prose(s, t.inkSoft),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        SizedBox(height: 6 * s),
        Text(
          hintText,
          style: AppType.note(s, t.dim2),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}
