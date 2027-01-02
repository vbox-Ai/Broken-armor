import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/motion/haptics.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/update/update_center.dart';
import '../../core/update/update_models.dart';
import '../../core/util/design_scale.dart';
import '../../data/repository.dart';
import '../../glass/sheet_scaffold.dart';
import '../favorites/favorites_page.dart';
import '../home/home_page.dart';
import '../news/news_page.dart';
import '../search/search_overlay.dart';
import '../settings/settings_page.dart';
import '../update/update_float.dart';
import '../update/update_gate.dart';
import 'shell_bar.dart';

/// 4 tab 外壳：IndexedStack 保滚动位置，底栏与搜索浮层叠在最上层（§14.1）。
class RootShell extends StatefulWidget {
  const RootShell({super.key, this.initialIndex = 0});

  final int initialIndex;

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> with SingleTickerProviderStateMixin {
  late int _index = widget.initialIndex.clamp(0, 3);
  bool _searchOpen = false;

  /// 本次启动里用户已点过「稍后更新」/ 已切到设置页：收起顶部浮窗（下次冷启动有新版还会再弹）。
  bool _updateBannerDismissed = false;

  void _onUpdateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    UpdateCenter.instance.addListener(_onUpdateChanged);
    // 首帧之后再查更新（每次冷启动都查）：有新版本 → UpdateCenter 更新 → 顶部小悬浮窗。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(UpdateGate.check(context));
    });
  }

  @override
  void dispose() {
    UpdateCenter.instance.removeListener(_onUpdateChanged);
    super.dispose();
  }

  void _select(int i) {
    if (i == _index) return;
    setState(() {
      _index = i;
      // 到了设置页：检查更新行本身有红色高亮，浮窗让位。
      if (i == 3) _updateBannerDismissed = true;
    });
  }

  void _openSearch() => setState(() => _searchOpen = true);
  void _closeSearch() => setState(() => _searchOpen = false);

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final double s = context.s;
    final UpdateInfo? update = UpdateCenter.instance.available;

    // 让 4 个页面都能读到仓库（RepoScope 在 app 层已挂，这里只取用统计）。
    final PromptRepository repo = RepoScope.of(context);

    return Scaffold(
      backgroundColor: t.bg,
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          AuroraBackdrop(
            seed: 7 + _index * 3,
            child: IndexedStack(
              index: _index,
              children: const <Widget>[
                HomePage(),
                NewsPage(),
                FavoritesPage(),
                SettingsPage(),
              ],
            ),
          ),
          // 底栏下方渐隐，避免内容与浮条硬碰。
          const PositionedDirectional(
            start: 0,
            end: 0,
            bottom: 0,
            child: IgnorePointer(child: BottomFade(height: 170)),
          ),
          PositionedDirectional(
            start: 0,
            end: 0,
            bottom: 0,
            child: ShellBar(
              index: _index,
              onSelect: _select,
              onSearch: _openSearch,
              hidden: _searchOpen,
              // 红点跟着未读走：动态页/设置页把未读清完，这里立刻熄掉。
              showUnreadDot: repo.totalUnread > 0,
            ),
          ),
          // 启动检测到仓库有新版本：顶部滑下小悬浮窗（不挡操作），
          // 「稍后更新」关掉，「马上更新」切到设置页（检查更新行红色高亮）。
          if (update != null && !_updateBannerDismissed && _index != 3 && !_searchOpen)
            PositionedDirectional(
              top: MediaQuery.paddingOf(context).top + 10 * s,
              start: 18 * s,
              end: 18 * s,
              child: UpdateFloatCard(
                info: update,
                onLater: () {
                  Haptics.instance.tap();
                  setState(() => _updateBannerDismissed = true);
                },
                onNow: () {
                  Haptics.instance.confirm();
                  setState(() {
                    _index = 3;
                    _updateBannerDismissed = true;
                  });
                },
              ),
            ),
          if (_searchOpen) SearchOverlay(onClose: _closeSearch),
        ],
      ),
    );
  }
}

/// 页面通用页头（02/03/04 复用）：标题 + 副行 + 右侧动作。
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.accent,
  });

  final String title;
  final String subtitle;
  final Widget? trailing;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final topInset = MediaQuery.paddingOf(context).top;

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        40 * s,
        topInset + 16 * s,
        40 * s,
        8 * s,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: AppType.h1(s, t.ink)),
                SizedBox(height: 8 * s),
                Row(
                  children: <Widget>[
                    if (accent != null) ...<Widget>[
                      Container(
                        width: 8 * s,
                        height: 8 * s,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: accent),
                      ),
                      SizedBox(width: 8 * s),
                    ],
                    Flexible(
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.sub(s, t.dim),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (trailing != null) ...<Widget>[
            SizedBox(width: 16 * s),
            trailing!,
          ],
        ],
      ),
    );
  }
}
