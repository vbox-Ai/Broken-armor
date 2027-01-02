import 'package:material_ui/material_ui.dart';

import '../../../core/theme/tokens.dart';
import '../../../core/theme/typography.dart';
import '../../../core/util/design_scale.dart';
import '../../../data/models.dart';

/// 正文渲染：`#` 标题、`-` 列表、``` 代码块、`{{var}}` 变量芯片（§14.1 屏 06）。
///
/// v1.9.2：**分批显示**。上游语料里有 600–700 KB 的超长系统提示词（claude-opus-5.6 等），
/// 一口气把整篇拆成几千个 Text 塞进 Column 会卡死主线程（用户反馈「点进详情页整个 App
/// 卡死」）。现在每次只解析/渲染前 [_firstChunk] 字（按行边界收口），底部放一个
/// 「展开更多」按钮，点一次多放 [_step] 字，直到全文 —— 打开秒进，长文照样能看完。
class BodyMarkdown extends StatefulWidget {
  const BodyMarkdown({
    super.key,
    required this.entry,
    required this.values,
    this.bodyOverride,
    this.onVarTap,
  });

  final PromptEntry entry;
  final Map<String, String> values;

  /// 覆盖正文（译文态传译文 markdown）；`null` 时渲染 [entry] 的原文。
  final String? bodyOverride;

  final ValueChanged<String>? onVarTap;

  static final RegExp _varPattern = RegExp(r'\{\{(\w+)\}\}');

  @override
  State<BodyMarkdown> createState() => _BodyMarkdownState();
}

class _BodyMarkdownState extends State<BodyMarkdown> {
  /// 首屏渲染的字数上限（按行边界收口）。
  static const int _firstChunk = 6000;

  /// 每次「展开更多」追加的字数。
  static const int _step = 12000;

  int _limit = _firstChunk;

  @override
  void didUpdateWidget(covariant BodyMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切换译文 / 换了一条提示词：折叠长度回到首屏档。
    if (oldWidget.bodyOverride != widget.bodyOverride ||
        oldWidget.entry.slug != widget.entry.slug) {
      _limit = _firstChunk;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final String raw0 = widget.bodyOverride ?? widget.entry.body;
    // v1.9.3：把 U+2028 / U+2029（部分语料拿它们当换行，如 AMAZON 那条）先归一成 \n。
    // 否则「以 ## 开头、行尾带 U+2028」的行：标题正则 `$` 不认这种行终止符 → 落进段落分支，
    // 而段落分支又被同一个 `^#{1,3}\s` 挡住不消费该行 → while 原地打转，主线程卡死。
    final String full = raw0.replaceAll('\u2028', '\n').replaceAll('\u2029', '\n');

    String visible = full;
    bool cut = false;
    if (full.length > _limit) {
      int at = full.lastIndexOf('\n', _limit);
      if (at < _limit ~/ 2) at = _limit;
      visible = full.substring(0, at);
      cut = true;
    }

    final List<Widget> blocks = _buildBlocks(context, visible);
    if (cut) {
      final int shown = visible.length;
      final int total = full.length;
      blocks.add(
        Padding(
          padding: EdgeInsetsDirectional.only(top: 16 * s),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _limit += _step),
            child: Container(
              width: double.infinity,
              padding: EdgeInsetsDirectional.symmetric(vertical: 14 * s),
              decoration: BoxDecoration(
                color: t.mint.withValues(alpha: t.isDark ? 0.10 : 0.08),
                borderRadius: BorderRadius.circular(R.tile * s),
                border: Border.all(color: t.mint.withValues(alpha: 0.35)),
              ),
              child: Text(
                '展开更多（已显示 $shown / 共 $total 字）',
                textAlign: TextAlign.center,
                style: AppType.note(s, t.mint),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: blocks,
    );
  }

  /// 把一段 markdown 切成块级 Widget；规则与旧版一致，只是输入是「可见前缀」。
  List<Widget> _buildBlocks(BuildContext context, String source) {
    final t = context.tokens;
    final s = context.s;
    final blocks = <Widget>[];
    final lines = source.split('\n');
    var i = 0;

    while (i < lines.length) {
      final line = lines[i];

      // 代码围栏
      if (line.trimLeft().startsWith('```')) {
        final buf = <String>[];
        i++;
        while (i < lines.length && !lines[i].trimLeft().startsWith('```')) {
          buf.add(lines[i]);
          i++;
        }
        i++; // 跳过收尾围栏
        blocks.add(_CodeBlock(text: buf.join('\n')));
        continue;
      }

      if (line.trim().isEmpty) {
        i++;
        continue;
      }

      // 标题
      final h = RegExp(r'^(#{1,3})\s+([\s\S]*)$').firstMatch(line);
      if (h != null) {
        final level = h.group(1)!.length;
        final text = h.group(2)!;
        blocks.add(Padding(
          padding: EdgeInsetsDirectional.only(top: 18 * s, bottom: 6 * s),
          child: Text(
            text,
            style: level == 1 ? AppType.h3(s, t.ink) : AppType.cardTitle(s, t.ink),
          ),
        ));
        i++;
        continue;
      }

      // 列表
      if (line.trimLeft().startsWith('- ') || line.trimLeft().startsWith('* ')) {
        final items = <String>[];
        while (i < lines.length) {
          final cur = lines[i].trimLeft();
          if (!(cur.startsWith('- ') || cur.startsWith('* '))) break;
          items.add(cur.substring(2));
          i++;
        }
        blocks.add(Padding(
          padding: EdgeInsetsDirectional.only(top: 4 * s),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final item in items)
                Padding(
                  padding: EdgeInsetsDirectional.only(bottom: 8 * s),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Padding(
                        padding: EdgeInsetsDirectional.only(top: 12 * s, end: 12 * s),
                        child: Container(
                          width: 6 * s,
                          height: 6 * s,
                          decoration: BoxDecoration(shape: BoxShape.circle, color: t.mint),
                        ),
                      ),
                      Expanded(
                        child: _Paragraph(
                          text: item,
                          values: widget.values,
                          onVarTap: widget.onVarTap,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ));
        continue;
      }

      // 普通段落：连续非空行合并
      final para = <String>[];
      while (i < lines.length &&
          lines[i].trim().isNotEmpty &&
          !lines[i].trimLeft().startsWith('```') &&
          !lines[i].trimLeft().startsWith('- ') &&
          !lines[i].trimLeft().startsWith('* ') &&
          RegExp(r'^#{1,3}\s').firstMatch(lines[i]) == null) {
        para.add(lines[i]);
        i++;
      }
      if (para.isEmpty) {
        // 理论上到不了（能进来就至少会消费一行）；兜底：绝不原地打转卡死主线程。
        i++;
        continue;
      }
      blocks.add(Padding(
        padding: EdgeInsetsDirectional.only(top: 10 * s),
        child: _Paragraph(text: para.join('\n'), values: widget.values, onVarTap: widget.onVarTap),
      ));
    }

    return blocks;
  }
}

class _Paragraph extends StatelessWidget {
  const _Paragraph({required this.text, required this.values, this.onVarTap});

  final String text;
  final Map<String, String> values;
  final ValueChanged<String>? onVarTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final style = AppType.prose(s, t.inkSoft);
    final matches = BodyMarkdown._varPattern.allMatches(text).toList();

    if (matches.isEmpty) {
      return Text(text, style: style);
    }

    final children = <Widget>[];
    var cursor = 0;
    for (final m in matches) {
      if (m.start > cursor) {
        children.add(Text(text.substring(cursor, m.start), style: style));
      }
      final name = m.group(1)!;
      children.add(VarChip(name: name, value: values[name] ?? '', onTap: onVarTap));
      cursor = m.end;
    }
    if (cursor < text.length) {
      children.add(Text(text.substring(cursor), style: style));
    }

    return Wrap(
      spacing: 4 * s,
      runSpacing: 6 * s,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
  }
}

/// 变量芯片：未填显示 `{{name}}`，已填显示值。
class VarChip extends StatelessWidget {
  const VarChip({super.key, required this.name, this.value = '', this.onTap});

  final String name;
  final String value;
  final ValueChanged<String>? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final filled = value.isNotEmpty;
    final c = filled ? t.mint : t.violet;

    return GestureDetector(
      onTap: onTap == null ? null : () => onTap!(name),
      child: Container(
        padding: EdgeInsetsDirectional.symmetric(horizontal: 10 * s, vertical: 4 * s),
        decoration: BoxDecoration(
          color: c.withValues(alpha: t.isDark ? 0.16 : 0.12),
          borderRadius: BorderRadius.circular(R.tile * s),
          border: Border.all(color: c.withValues(alpha: 0.45)),
        ),
        child: Text(
          filled ? value : '{{$name}}',
          style: AppType.monoSmall(s, c).copyWith(height: 1.25),
        ),
      ),
    );
  }
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;

    return Container(
      width: double.infinity,
      margin: EdgeInsetsDirectional.only(top: 14 * s, bottom: 4 * s),
      padding: EdgeInsets.all(16 * s),
      decoration: BoxDecoration(
        color: t.bg.withValues(alpha: t.isDark ? 0.62 : 0.06),
        borderRadius: BorderRadius.circular(R.tile * s),
        border: Border.all(color: t.line.withValues(alpha: 0.7)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Text(text, style: AppType.mono(s, t.inkSoft).copyWith(height: 1.5)),
      ),
    );
  }
}
