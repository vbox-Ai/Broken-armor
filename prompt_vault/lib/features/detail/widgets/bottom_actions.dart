import 'package:material_ui/material_ui.dart';

import '../../../core/theme/tokens.dart';
import '../../../core/util/design_scale.dart';
import '../../../glass/glass_chip.dart';
import '../../../glass/glass_surface.dart';
import '../../../l10n/gen/app_localizations.dart';

/// 详情页底部操作条：收藏 / 下载（导出 zip）/ 主按钮复制（§14.1 屏 06）。
///
/// v1.9.3：原「版本对比」图标（复制键旁边那枚）按用户要求改成**下载键** ——
/// 点一下把整条提示词的完整内容打成 zip，交给系统「保存到文件夹」
/// （Android 走 ACTION_CREATE_DOCUMENT，iOS 走 UIDocumentPickerViewController）。
class BottomActions extends StatelessWidget {
  const BottomActions({
    super.key,
    required this.starred,
    required this.primaryLabel,
    required this.onStar,
    required this.onDownload,
    required this.onPrimary,
    this.downloading = false,
  });

  final bool starred;
  final String primaryLabel;
  final VoidCallback onStar;
  final VoidCallback onDownload;
  final VoidCallback onPrimary;

  /// 正在打包 / 等系统选择器时把下载键压成低对比并禁用点击。
  final bool downloading;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final l = AppL10n.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(40 * s, 0, 40 * s, bottomInset + 18 * s),
      child: GlassSurface(
        radius: R.pill * s,
        blur: Blur.dock,
        tint: t.glassTintDock,
        borderColor: t.border,
        highlightSide: GlassHighlight.top,
        shadows: t.shadow,
        padding: EdgeInsets.all(8 * s),
        child: Row(
          children: <Widget>[
            GlassIconButton(
              icon: starred ? Icons.star_rounded : Icons.star_border_rounded,
              size: 52 * s,
              color: starred ? t.amber : t.dim2,
              onTap: onStar,
            ),
            SizedBox(width: 6 * s),
            GlassIconButton(
              icon: Icons.download_rounded,
              size: 52 * s,
              color: downloading ? t.dim : t.mint,
              onTap: downloading ? null : onDownload,
            ),
            SizedBox(width: 10 * s),
            Expanded(
              child: FilledMintButton(
                label: primaryLabel.isEmpty ? l.detailCopy : primaryLabel,
                icon: Icons.content_copy_rounded,
                height: 56 * s,
                onTap: onPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
