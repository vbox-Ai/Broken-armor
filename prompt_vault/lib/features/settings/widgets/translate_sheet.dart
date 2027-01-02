import 'package:material_ui/material_ui.dart';

import '../../../core/motion/haptics.dart';
import '../../../core/motion/spring.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/theme/typography.dart';
import '../../../core/translate/translator.dart';
import '../../../core/util/design_scale.dart';
import '../../../glass/glass_chip.dart';
import '../../../glass/sheet_scaffold.dart';

/// 打开「翻译语言」弹层：选中即生效，弹层保持打开。
///
/// [onChanged] 给设置页刷新行尾读数用（弹层自己订阅 controller 重建）。
Future<void> showTranslateSheet(
  BuildContext context, {
  VoidCallback? onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    // 键盘弹出时把整张弹层顶上去：不然底部「翻译通道 / 百度翻译 API」的输入框会被输入法挡住。
    builder: (BuildContext ctx) => AnimatedPadding(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: TranslateSheet(onChanged: onChanged),
    ),
  );
}

/// 翻译目标语言选择（v1.8）。
class TranslateSheet extends StatelessWidget {
  const TranslateSheet({super.key, this.onChanged});

  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final TranslationController tc = TranslationController.instance;

    return DraggableScrollableSheet(
      initialChildSize: 0.70,
      minChildSize: 0.50,
      maxChildSize: 0.92,
      expand: false,
      builder: (BuildContext ctx, ScrollController scroll) {
        return SheetScaffold(
          title: '翻译语言',
          subtitle: '详情页右上角翻译键使用的目标语言',
          controller: scroll,
          footer: Row(
            children: <Widget>[
              Icon(Icons.translate_rounded, size: 16 * s, color: t.mint),
              SizedBox(width: 8 * s),
              Expanded(
                child: Text(
                  '选中即生效；译文按段缓存，同一篇再打开不再走网络。',
                  style: AppType.note(s, t.dim),
                ),
              ),
            ],
          ),
          child: AnimatedBuilder(
            animation: tc,
            builder: (BuildContext ctx2, Widget? _) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (final TranslateLang lang in kTranslateLangs)
                    _TranslateRow(
                      lang: lang,
                      selected: tc.langCode == lang.code,
                      onTap: () async {
                        Haptics.instance.select();
                        await tc.select(lang);
                        onChanged?.call();
                      },
                    ),
                  SizedBox(height: 18 * s),
                  _RelayRow(scale: s, onChanged: onChanged),
                  SizedBox(height: 22 * s),
                  _BaiduRow(scale: s, onChanged: onChanged),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

/// 单行：首字方块 + 自称 / 英文名 + 选中对勾（与语言弹层同构）。
class _TranslateRow extends StatelessWidget {
  const _TranslateRow({
    required this.lang,
    required this.selected,
    required this.onTap,
  });

  final TranslateLang lang;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final String initial =
        lang.autonym.isEmpty ? '?' : lang.autonym.characters.first;

    return Padding(
      padding: EdgeInsetsDirectional.only(top: 10 * s),
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: Dur.capsule,
          curve: Curves2.tab,
          height: 72 * s,
          padding: EdgeInsetsDirectional.symmetric(horizontal: 16 * s),
          decoration: BoxDecoration(
            color: selected
                ? t.mint.withValues(alpha: t.isDark ? 0.10 : 0.08)
                : t.glassTint,
            borderRadius: BorderRadius.circular(R.tile * s),
            border: Border.all(
              color: selected
                  ? t.mint.withValues(alpha: 0.55)
                  : t.line.withValues(alpha: 0.45),
            ),
          ),
          child: Row(
            children: <Widget>[
              LeadTile(
                text: initial,
                size: 46 * s,
                color: selected ? t.mint : t.dim,
              ),
              SizedBox(width: 14 * s),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      lang.autonym,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.cardTitle(s, selected ? t.ink : t.inkSoft)
                          .copyWith(fontSize: 21 * s),
                    ),
                    SizedBox(height: 2 * s),
                    Text(
                      lang.english,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.note(s, t.dim2),
                    ),
                  ],
                ),
              ),
              SizedBox(width: 10 * s),
              CheckDot(selected: selected, size: 24 * s),
            ],
          ),
        ),
      ),
    );
  }
}


/// 高级项：Google 中转前缀（自建反代）。
///
/// 国内直连 `translate.googleapis.com` 常年不通时，App 会自己回落到 MyMemory
/// （免费额度有限、长文慢）。这里留一个口子：填一个形如
/// `https://你的worker.example/?url=` 的反代前缀，Google 请求改走它，
/// 译文质量与速度立刻回到直连水平。留空 = 直连。
class _RelayRow extends StatefulWidget {
  const _RelayRow({required this.scale, this.onChanged});

  final double scale;
  final VoidCallback? onChanged;

  @override
  State<_RelayRow> createState() => _RelayRowState();
}

class _RelayRowState extends State<_RelayRow> {
  late final TextEditingController _ctl =
      TextEditingController(text: TranslationController.instance.proxy);
  bool _saved = false;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    Haptics.instance.select();
    await TranslationController.instance.setProxy(_ctl.text);
    if (!mounted) return;
    setState(() => _saved = true);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = widget.scale;
    final TranslationController tc = TranslationController.instance;
    final String state = tc.proxy.isEmpty
        ? (tc.googleDown ? 'Google 不可达，正在用 MyMemory 回落' : '直连 Google')
        : '经中转请求 Google';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.hub_rounded, size: 16 * s, color: t.mint),
            SizedBox(width: 8 * s),
            Text('翻译通道', style: AppType.cardTitle(s, t.inkSoft)),
            const Spacer(),
            Text(state, style: AppType.note(s, t.dim2)),
          ],
        ),
        SizedBox(height: 10 * s),
        TextField(
          controller: _ctl,
          onSubmitted: (_) => _save(),
          style: AppType.note(s, t.ink),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'https://你的反代.example/?url=',
            hintStyle: AppType.note(s, t.dim2),
            filled: true,
            fillColor: t.glassTint,
            contentPadding: EdgeInsetsDirectional.symmetric(
              horizontal: 14 * s,
              vertical: 14 * s,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(R.tile * s),
              borderSide: BorderSide(color: t.line.withValues(alpha: 0.45)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(R.tile * s),
              borderSide: BorderSide(color: t.line.withValues(alpha: 0.45)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(R.tile * s),
              borderSide: BorderSide(color: t.mint.withValues(alpha: 0.6)),
            ),
          ),
        ),
        SizedBox(height: 8 * s),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _saved ? '已保存，下一段译文起生效' : '留空即直连；连不上时自动回落 MyMemory',
                style: AppType.note(s, _saved ? t.mint : t.dim2),
              ),
            ),
            GestureDetector(
              onTap: _save,
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding: EdgeInsetsDirectional.symmetric(
                  horizontal: 16 * s,
                  vertical: 10 * s,
                ),
                decoration: BoxDecoration(
                  color: t.mint.withValues(alpha: t.isDark ? 0.18 : 0.14),
                  borderRadius: BorderRadius.circular(R.pill * s),
                ),
                child: Text('保存', style: AppType.note(s, t.mint)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}


/// 百度翻译开放平台（可选）：用户自填 APP ID 与密钥，保存后翻译优先走百度。
class _BaiduRow extends StatefulWidget {
  const _BaiduRow({required this.scale, this.onChanged});

  final double scale;
  final VoidCallback? onChanged;

  @override
  State<_BaiduRow> createState() => _BaiduRowState();
}

class _BaiduRowState extends State<_BaiduRow> {
  late final TextEditingController _id =
      TextEditingController(text: TranslationController.instance.baiduAppId);
  late final TextEditingController _key =
      TextEditingController(text: TranslationController.instance.baiduKey);
  bool _saved = false;

  @override
  void dispose() {
    _id.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    Haptics.instance.select();
    await TranslationController.instance.setBaidu(_id.text, _key.text);
    if (!mounted) return;
    setState(() => _saved = true);
    widget.onChanged?.call();
  }

  InputDecoration _decoration(AppTokens t, double s, String hint) {
    return InputDecoration(
      isDense: true,
      hintText: hint,
      hintStyle: AppType.note(s, t.dim2),
      filled: true,
      fillColor: t.glassTint,
      contentPadding: EdgeInsetsDirectional.symmetric(
        horizontal: 14 * s,
        vertical: 14 * s,
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(R.tile * s),
        borderSide: BorderSide(color: t.line.withValues(alpha: 0.45)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(R.tile * s),
        borderSide: BorderSide(color: t.line.withValues(alpha: 0.45)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(R.tile * s),
        borderSide: BorderSide(color: t.mint.withValues(alpha: 0.6)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = widget.scale;
    final bool ready = TranslationController.instance.baiduReady;
    final String hint = _saved
        ? (ready ? '已保存，下一段译文起优先走百度' : '已保存（两项都填才会启用百度）')
        : '填好两项后点保存即生效；只存在本机';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.translate_rounded, size: 16 * s, color: t.mint),
            SizedBox(width: 8 * s),
            Text('百度翻译 API（可选）', style: AppType.cardTitle(s, t.inkSoft)),
            const Spacer(),
            Text(
              ready ? '已配置 · 优先走百度' : '未配置',
              style: AppType.note(s, ready ? t.mint : t.dim2),
            ),
          ],
        ),
        SizedBox(height: 6 * s),
        Text(
          '在百度翻译开放平台（通用文本翻译）拿到的 APP ID 与密钥；留空则继续用 Google / MyMemory。',
          style: AppType.note(s, t.dim2),
        ),
        SizedBox(height: 10 * s),
        TextField(
          controller: _id,
          style: AppType.note(s, t.ink),
          scrollPadding: const EdgeInsets.only(bottom: 140),
          textInputAction: TextInputAction.next,
          decoration: _decoration(t, s, 'APP ID'),
        ),
        SizedBox(height: 10 * s),
        TextField(
          controller: _key,
          style: AppType.note(s, t.ink),
          scrollPadding: const EdgeInsets.only(bottom: 140),
          onSubmitted: (_) => _save(),
          decoration: _decoration(t, s, '密钥'),
        ),
        SizedBox(height: 8 * s),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                hint,
                style: AppType.note(s, _saved ? t.mint : t.dim2),
              ),
            ),
            GestureDetector(
              onTap: _save,
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding: EdgeInsetsDirectional.symmetric(
                  horizontal: 16 * s,
                  vertical: 10 * s,
                ),
                decoration: BoxDecoration(
                  color: t.mint.withValues(alpha: t.isDark ? 0.18 : 0.14),
                  borderRadius: BorderRadius.circular(R.pill * s),
                ),
                child: Text('保存', style: AppType.note(s, t.mint)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
