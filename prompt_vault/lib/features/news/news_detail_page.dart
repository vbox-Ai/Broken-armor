import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/translate/translator.dart';
import '../../core/util/design_scale.dart';
import '../../data/models.dart';
import '../../data/repository.dart';
import '../../glass/async_shell.dart';
import '../../glass/glass_card.dart';
import '../../glass/glass_chip.dart';
import '../../glass/sheet_scaffold.dart';
import '../../l10n/gen/app_localizations.dart';
import 'widgets/news_body.dart';
import 'widgets/news_card.dart';

/// 单条动态详情页：标题 + 摘要 + 标签 + 正文（正文内裸链接可直接点开）。
///
/// 独立路由页（`/newsitem/<id>`），不挂在 [RootShell] 里，所以自建 Scaffold。
///
/// v1.9.2：加「翻译正文」——头部右侧一枚翻译键，与提示词详情页同一套
/// [TranslationController]（同一目标语言、同一套失败/部分成功提示，失败提示 10s 自动消失）。
class NewsDetailPage extends StatefulWidget {
  const NewsDetailPage({super.key, required this.id});

  final String id;

  @override
  State<NewsDetailPage> createState() => _NewsDetailPageState();
}

class _NewsDetailPageState extends State<NewsDetailPage> {
  bool _translating = false;
  String? _translated;
  String _translatedLang = '';
  Timer? _toastTimer;

  @override
  void dispose() {
    _toastTimer?.cancel();
    super.dispose();
  }

  /// 顶部翻译键：第一次点翻成设置里的目标语言，再点回到原文。
  Future<void> _toggleTranslate(String source) async {
    if (_translating) return;
    final TranslationController tc = TranslationController.instance;
    if (_translated != null && _translatedLang == tc.langCode) {
      setState(() {
        _translated = null;
        _translatedLang = '';
      });
      return;
    }
    setState(() => _translating = true);
    try {
      final String dst = await tc.translate(source);
      if (!mounted) return;
      final TranslateReport report = tc.lastReport;
      setState(() {
        _translated = dst;
        _translatedLang = tc.langCode;
        _translating = false;
      });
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
        retry: () => _toggleTranslate(source),
      );
    } catch (exc) {
      if (!mounted) return;
      setState(() => _translating = false);
      _toast(
        '翻译失败：$exc。已保留原文，可点重试',
        retry: () => _toggleTranslate(source),
      );
    }
  }

  /// 统一的浮动提示；[retry] 非空时挂「重试」动作，提示 10 秒后自动消失。
  ///
  /// Flutter 的 SnackBar 带 `action` 时不会自己超时（duration 被忽略）→ 自己起 Timer
  /// 拿 controller 到点 close()，跟提示词详情页同一套。
  void _toast(String message, {VoidCallback? retry}) {
    if (!mounted) return;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    _toastTimer?.cancel();
    final int seconds = retry == null ? 3 : 10;
    final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> ctrl =
        messenger.showSnackBar(
      SnackBar(
        content: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: seconds),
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
    _toastTimer = Timer(Duration(seconds: seconds), () {
      ctrl.close();
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final l = AppL10n.of(context);
    final repo = RepoScope.of(context);

    // 不用 firstWhere + orElse：缺 id 时这里要返回「已不存在」态，而不是兜底造一条。
    NewsItem? found;
    for (final NewsItem n in repo.news) {
      if (n.id == widget.id) {
        found = n;
        break;
      }
    }

    if (found == null) {
      return Scaffold(
        backgroundColor: t.bg,
        appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
        body: AppErrorView(
          title: l.newsDetailNotFound,
          message: widget.id,
          retryLabel: l.commonRetry,
          onRetry: () => Navigator.of(context).maybePop(),
        ),
      );
    }

    final NewsItem item = found;
    final double topInset = MediaQuery.paddingOf(context).top;
    final double bottomInset = MediaQuery.paddingOf(context).bottom;
    final Color accent = switch (item.channel) {
      'telegram' => t.azure,
      'github' => t.violet,
      'hn' => t.amber,
      'reddit' => t.rose,
      _ => t.mint,
    };
    final IconData icon = switch (item.channel) {
      'telegram' => Icons.send_rounded,
      'github' => Icons.commit_rounded,
      'hn' => Icons.forum_rounded,
      'reddit' => Icons.chat_bubble_rounded,
      _ => Icons.article_rounded,
    };
    // 老数据没有 body：退回摘要，页脚照常显示外链状态。
    final String body = item.body.isEmpty ? item.summary : item.body;
    final bool translatedOn = _translated != null;

    return Scaffold(
      backgroundColor: t.bg,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          AuroraBackdrop(
            seed: 23,
            child: CustomScrollView(
              slivers: <Widget>[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      40 * s,
                      topInset + 36 * s,
                      40 * s,
                      0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            GlassBadge(icon: icon, color: accent, size: 40 * s),
                            SizedBox(width: 12 * s),
                            Text(
                              _channelName(repo.channels, item.channel),
                              style: AppType.tag(s, accent),
                            ),
                            SizedBox(width: 10 * s),
                            Text(item.timeAgo, style: AppType.note(s, t.dim2)),
                            if (item.pinned) ...<Widget>[
                              SizedBox(width: 8 * s),
                              Icon(
                                Icons.push_pin_rounded,
                                size: 14 * s,
                                color: accent,
                              ),
                            ],
                            const Spacer(),
                            // 翻译正文：点一下出译文，再点回原文。
                            if (_translating)
                              SizedBox(
                                width: 42 * s,
                                height: 42 * s,
                                child: Center(
                                  child: SizedBox(
                                    width: 18 * s,
                                    height: 18 * s,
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
                                size: 42 * s,
                                color: translatedOn ? t.mint : null,
                                onTap: () => _toggleTranslate(body),
                              ),
                          ],
                        ),
                        SizedBox(height: 18 * s),
                        Text(item.title, style: AppType.h2(s, t.ink)),
                        if (!translatedOn) ...<Widget>[
                          SizedBox(height: 12 * s),
                          Text(item.summary, style: AppType.body(s, t.dim)),
                        ],
                        if (item.tags.isNotEmpty) ...<Widget>[
                          SizedBox(height: 14 * s),
                          Wrap(
                            spacing: 8 * s,
                            runSpacing: 8 * s,
                            children: <Widget>[
                              for (final String tag in item.tags)
                                _Tag(text: tag, color: accent),
                            ],
                          ),
                        ],
                        SizedBox(height: 22 * s),
                        Container(
                          height: 1,
                          color: t.line.withValues(alpha: 0.6),
                        ),
                        SizedBox(height: 20 * s),
                        // 译文态渲染译文正文；原文态渲染原文。
                        NewsBody(body: translatedOn ? _translated! : body),
                      ],
                    ),
                  ),
                ),
                // 正文之后的页脚：正文短时把外链按钮沉到屏幕底部，
                // 正文长于视口时 Spacer 收成 0，按钮紧跟正文 26*s。
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      40 * s,
                      26 * s,
                      40 * s,
                      bottomInset + 28 * s,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const Spacer(),
                        if (item.url.isEmpty)
                          Text(l.newsDetailNoLink, style: AppType.note(s, t.dim2))
                        else
                          GlassPillButton(
                            label: l.newsDetailOpen,
                            icon: Icons.open_in_new_rounded,
                            color: accent,
                            height: 48 * s,
                            onTap: () => openNewsUrl(item.url),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 频道 id → 展示名；频道表里没有就退回 id 本身。
String _channelName(List<NewsChannel> channels, String id) {
  for (final NewsChannel c in channels) {
    if (c.id == id) return c.name;
  }
  return id;
}

class _Tag extends StatelessWidget {
  const _Tag({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final double s = context.s;
    return Container(
      padding: EdgeInsetsDirectional.symmetric(horizontal: 10 * s, vertical: 4 * s),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(R.tile * s),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Text(text, style: AppType.note(s, color)),
    );
  }
}
