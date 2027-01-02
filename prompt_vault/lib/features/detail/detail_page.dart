import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/export/prompt_zip.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/translate/translator.dart';
import '../../core/util/design_scale.dart';
import '../../data/models.dart';
import '../../data/repository.dart';
import '../../glass/async_shell.dart';
import '../../glass/glass_chip.dart';
import '../../glass/sheet_scaffold.dart';
import '../../l10n/gen/app_localizations.dart';
import 'sheets/vars_sheet.dart';
import 'widgets/body_markdown.dart';
import 'widgets/bottom_actions.dart';
import 'widgets/meta_bar.dart';
import 'widgets/provenance_row.dart';

/// 详情页（屏 06）：无底栏 push；顶栏 + 元信息 + 正文 + 来源 + 底部操作条。
class DetailPage extends StatefulWidget {
  const DetailPage({super.key, required this.slug});

  final String slug;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  final ScrollController _ctl = ScrollController();
  Map<String, String> _values = const <String, String>{};
  bool _copied = false;
  bool _translating = false;
  String? _translated;
  String _translatedLang = '';
  bool _exporting = false;
  Timer? _toastTimer;

  @override
  void dispose() {
    _toastTimer?.cancel();
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _fillVars(PromptEntry entry) async {
    final res = await showVarsSheet(context, entry, initial: _values);
    if (res == null || !mounted) return;
    setState(() {
      _values = res;
      // 变量换过，正文跟着变，旧译文作废。
      _translated = null;
      _translatedLang = '';
    });
  }

  /// 顶部翻译键：第一次点翻成「设置里选的目标语言」，再点回到原文。
  Future<void> _toggleTranslate(PromptEntry entry) async {
    if (_translating) return;
    final TranslationController tc = TranslationController.instance;
    if (_translated != null && _translatedLang == tc.langCode) {
      setState(() {
        _translated = null;
        _translatedLang = '';
      });
      return;
    }
    final repo = RepoScope.read(context);
    setState(() => _translating = true);
    try {
      final String dst = await tc.translate(repo.renderBody(entry, _values));
      if (!mounted) return;
      final TranslateReport report = tc.lastReport;
      setState(() {
        _translated = dst;
        _translatedLang = tc.langCode;
        _translating = false;
      });
      // 部分段落被两条通道同时拒绝时，正文照常显示译文，但要说清楚哪几段没翻。
      if (report.partial) {
        _toast(
          '已翻译：${report.units - report.degraded}/${report.units} 段成功，'
          '${report.degraded} 段通道繁忙保留原文（${report.reason}）',
        );
      }
    } on TranslationException catch (exc) {
      if (!mounted) return;
      setState(() => _translating = false);
      _toast(
        '翻译失败：${exc.message}。已保留原文，可点重试',
        retry: () => _toggleTranslate(entry),
      );
    } catch (exc) {
      if (!mounted) return;
      setState(() => _translating = false);
      _toast(
        '翻译失败：$exc。已保留原文，可点重试',
        retry: () => _toggleTranslate(entry),
      );
    }
  }

  /// 统一的浮动提示；[retry] 非空时挂一个「重试」动作。
  ///
  /// v1.9.3：Flutter 的 SnackBar 只要带了 `action` 就**不会**自己超时（`duration` 被忽略），
  /// 之前「翻译失败：…可点重试」一直挂着不消失就是这个原因。现在拿到 controller 后自己
  /// 起一个 Timer，到点直接 `close()` —— 带重试的失败提示 10 秒自动消失，普通提示 3 秒。
  void _toast(String message, {VoidCallback? retry}) {
    if (!mounted) return;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    _toastTimer?.cancel();
    final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> ctrl =
        messenger.showSnackBar(
      SnackBar(
        content: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: retry == null ? 3 : 10),
        action: retry == null
            ? null
            : SnackBarAction(
                label: '重试',
                onPressed: () {
                  _toastTimer?.cancel();
                  retry();
                },
              ),
      ),
    );
    _toastTimer = Timer(Duration(seconds: retry == null ? 3 : 10), () {
      ctrl.close();
    });
  }

  Future<void> _copy(PromptEntry entry) async {
    final repo = RepoScope.read(context);
    await copyWithFeedback(
      context,
      text: repo.renderBody(entry, _values),
      onState: (bool v) {
        if (mounted) setState(() => _copied = v);
      },
    );
  }

  Future<void> _primary(PromptEntry entry) async {
    if (entry.hasVars) {
      await _fillVars(entry);
      if (!mounted) return;
    }
    await _copy(entry);
  }

  /// 下载键：把这条提示词的完整内容（含已填变量）打成 zip，调系统「保存到文件夹」。
  Future<void> _export(PromptEntry entry) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    final repo = RepoScope.read(context);
    final bool ok = await exportEntryZip(entry, repo.renderBody(entry, _values));
    if (!mounted) return;
    setState(() => _exporting = false);
    _toast(ok ? '已导出 ZIP 到所选文件夹' : '未导出（已取消，或系统不支持保存对话框）');
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final l = AppL10n.of(context);
    final repo = RepoScope.of(context);
    final entry = repo.bySlug(widget.slug);
    final double topInset = MediaQuery.paddingOf(context).top;
    final double bottomInset = MediaQuery.paddingOf(context).bottom;

    if (entry == null) {
      return Scaffold(
        backgroundColor: t.bg,
        appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
        body: AppErrorView(
          title: l.stateErrorTitle,
          message: '未找到这条提示词（${widget.slug}），语料可能刚被刷新。返回上一页重新进入即可。',
          retryLabel: l.commonRetry,
          onRetry: () => Navigator.of(context).maybePop(),
        ),
      );
    }

    return Scaffold(
      backgroundColor: t.bg,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          AuroraBackdrop(
            seed: 11,
            child: CustomScrollView(
              controller: _ctl,
              slivers: <Widget>[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      40 * s,
                      topInset + 78 * s,
                      40 * s,
                      0,
                    ),
                    child: Text(
                      entry.title,
                      style: AppType.h2(s, t.ink),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      40 * s,
                      12 * s,
                      40 * s,
                      0,
                    ),
                    child: Text(
                      entry.summary,
                      style: AppType.sub(s, t.dim),
                    ),
                  ),
                ),
                SliverToBoxAdapter(child: MetaBar(entry: entry)),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      40 * s,
                      20 * s,
                      40 * s,
                      0,
                    ),
                    child: BodyMarkdown(
                      entry: entry,
                      values: _values,
                      bodyOverride: _translated,
                      onVarTap: (String name) => _fillVars(entry),
                    ),
                  ),
                ),
                // 正文之后的来源卡：正文短时沉到底部操作条上方，
                // 正文长于视口时 Spacer 收成 0，来源卡紧跟正文 22*s。
                // 尾部留出 BottomActions 的高度（18*s 外边距 + 72*s 条高 + 18*s 呼吸）。
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      const Spacer(),
                      ProvenanceRow(entry: entry),
                      SizedBox(height: bottomInset + 108 * s),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // 顶部固定栏：收藏 / 翻译（复制在底部主键，返回交左侧边缘右滑手势）
          PositionedDirectional(
            top: 0,
            start: 0,
            end: 0,
            child: _TopBar(
              starred: entry.starred,
              copied: _copied,
              copiedLabel: l.commonCopied,
              translating: _translating,
              translated: _translated != null,
              onStar: () => repo.toggleStar(entry.slug),
              onTranslate: () => _toggleTranslate(entry),
            ),
          ),
          PositionedDirectional(
            start: 0,
            end: 0,
            bottom: 0,
            child: BottomActions(
              starred: entry.starred,
              downloading: _exporting,
              primaryLabel: entry.hasVars ? l.varsSheetTitle : l.detailCopy,
              onStar: () => repo.toggleStar(entry.slug),
              onDownload: () => _export(entry),
              onPrimary: () => _primary(entry),
            ),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.starred,
    required this.copied,
    required this.copiedLabel,
    required this.translating,
    required this.translated,
    required this.onStar,
    required this.onTranslate,
  });

  final bool starred;
  final bool copied;
  final String copiedLabel;
  final bool translating;
  final bool translated;
  final VoidCallback onStar;
  final VoidCallback onTranslate;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final topInset = MediaQuery.paddingOf(context).top;

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(24 * s, topInset + 10 * s, 24 * s, 0),
      child: Row(
        children: <Widget>[
          const Spacer(),
          CopiedPill(show: copied, label: copiedLabel),
          SizedBox(width: 10 * s),
          GlassIconButton(
            icon: starred ? Icons.star_rounded : Icons.star_border_rounded,
            size: 48 * s,
            color: starred ? t.amber : null,
            onTap: onStar,
          ),
          SizedBox(width: 10 * s),
          if (translating)
            SizedBox(
              width: 48 * s,
              height: 48 * s,
              child: Center(
                child: SizedBox(
                  width: 20 * s,
                  height: 20 * s,
                  child: CircularProgressIndicator(
                    strokeWidth: 2 * s,
                    color: t.mint,
                  ),
                ),
              ),
            )
          else
            GlassIconButton(
              icon: Icons.translate_rounded,
              size: 48 * s,
              color: translated ? t.mint : null,
              onTap: onTranslate,
            ),
        ],
      ),
    );
  }
}
