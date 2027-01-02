import 'package:material_ui/material_ui.dart';

import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/update/update_models.dart';
import '../../core/util/design_scale.dart';

/// 启动检测到仓库有新版本时，从顶部滑下来的小悬浮窗（不挡操作、不锁界面）。
///
/// 「稍后更新」= 只关掉这个浮窗；「马上更新」= 切到设置页，那里「检查更新」行有红色高亮提示。
class UpdateFloatCard extends StatelessWidget {
  const UpdateFloatCard({
    super.key,
    required this.info,
    required this.onLater,
    required this.onNow,
  });

  final UpdateInfo info;
  final VoidCallback onLater;
  final VoidCallback onNow;

  @override
  Widget build(BuildContext context) {
    final AppTokens t = context.tokens;
    final double s = context.s;
    final String size = info.sizeText.isEmpty ? '' : ' · 安装包 ${info.sizeText}';

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
      builder: (BuildContext context, double v, Widget? child) {
        return Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, -18 * (1 - v)),
            child: child,
          ),
        );
      },
      child: Container(
        padding: EdgeInsetsDirectional.fromSTEB(14 * s, 12 * s, 14 * s, 12 * s),
        decoration: BoxDecoration(
          color: t.bgSoft.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(20 * s),
          border: Border.all(color: t.rose.withValues(alpha: 0.55)),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 26,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 38 * s,
                  height: 38 * s,
                  decoration: BoxDecoration(
                    color: t.rose.withValues(alpha: t.isDark ? 0.18 : 0.12),
                    borderRadius: BorderRadius.circular(12 * s),
                    border: Border.all(color: t.rose.withValues(alpha: 0.45)),
                  ),
                  child: Icon(Icons.system_update_rounded, size: 20 * s, color: t.rose),
                ),
                SizedBox(width: 11 * s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '发现新版本 ${info.label}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.cardTitle(s, t.ink),
                      ),
                      SizedBox(height: 2 * s),
                      Text(
                        '仓库已发布 $size，点「马上更新」去设置里检查更新',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.note(s, t.dim).copyWith(fontSize: 12 * kTypeBoost * s),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: 10 * s),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                _MiniPill(
                  label: '稍后更新',
                  foreground: t.dim,
                  border: t.line,
                  fill: null,
                  onTap: onLater,
                ),
                SizedBox(width: 8 * s),
                _MiniPill(
                  label: '马上更新',
                  foreground: t.isDark ? t.bg : Colors.white,
                  border: Colors.transparent,
                  fill: t.mint,
                  onTap: onNow,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniPill extends StatelessWidget {
  const _MiniPill({
    required this.label,
    required this.foreground,
    required this.border,
    required this.fill,
    required this.onTap,
  });

  final String label;
  final Color foreground;
  final Color border;
  final Color? fill;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double s = context.s;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: EdgeInsetsDirectional.symmetric(horizontal: 16 * s, vertical: 8 * s),
        decoration: BoxDecoration(
          color: fill ?? Colors.transparent,
          borderRadius: BorderRadius.circular(20 * s),
          border: Border.all(color: border.withValues(alpha: 0.7)),
        ),
        child: Text(
          label,
          style: AppType.note(s, foreground).copyWith(fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}
