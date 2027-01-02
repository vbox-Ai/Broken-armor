import 'package:material_ui/material_ui.dart';

import '../../core/motion/spring.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/util/design_scale.dart';
import '../../data/models.dart';
import '../../data/repository.dart';
import '../../l10n/gen/app_localizations.dart';
import 'widgets/entry_tile.dart';
import 'widgets/home_header.dart';
import 'widgets/provider_chip_row.dart';
import 'widgets/stat_card.dart';

/// 首页（屏 01 / 09）：页头 → 统计卡 → 提供方胶囊 → 最近更新 → 全部条目。
/// 结构在深浅两套令牌下完全一致，只换颜色（§14.1）。
///
/// v1.7：页头 + 统计卡 + 胶囊固定在上方，条目区换成 [PageView]，
/// 第 0 页是「全部」，之后每页对应一个提供方；左右滑与点胶囊双向同步。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String? _providerId;
  bool _syncing = false;

  PageController? _pages;
  int _pagesFor = -1;

  Future<void> _sync() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    // 真同步：#7 的两个定时任务把语料 / 动态写进 assets，
    // 这里把两份清单各重读一遍。任一成功就算成功。
    final repo = RepoScope.read(context);
    // 远程优先：仓库里新上传的提示词也会在这次同步里补进来。
    final bool catalog = await repo.refreshCatalog(remote: true);
    final bool news = await repo.refreshNews();
    if (!mounted) return;
    setState(() => _syncing = false);
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (!catalog && !news) {
      messenger.showSnackBar(
        const SnackBar(content: Text('同步失败，继续使用本地缓存')),
      );
      return;
    }
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(milliseconds: 1600),
        content: Text(
          '已同步 · 语料 ${repo.totalEntries} 条 · 动态 ${repo.news.length} 条',
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pages?.dispose();
    super.dispose();
  }

  /// 页数固定的情况下保持同一个 controller；语料刷新导致页数变化时重建。
  PageController _controllerFor(int count) {
    if (_pages == null || _pagesFor != count) {
      _pages?.dispose();
      _pagesFor = count;
      _pages = PageController(initialPage: 0);
    }
    return _pages!;
  }

  int _indexOf(List<PromptProvider> live, String? id) {
    if (id == null) return 0;
    final int i = live.indexWhere((PromptProvider p) => p.id == id);
    return i < 0 ? 0 : i + 1;
  }

  void _selectProvider(List<PromptProvider> live, String? id) {
    setState(() => _providerId = id);
    final PageController? c = _pages;
    if (c == null || !c.hasClients) return;
    final int target = _indexOf(live, id).clamp(0, live.length);
    final int current = (c.page ?? 0).round();
    if (current == target) return;
    c.animateToPage(target, duration: Dur.tab, curve: Curves2.tab);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final repo = RepoScope.of(context);

    // 胶囊计数与列表过滤同源：都用 providersLive（按真实条目聚合），
    // 这样「chip 上的数字 == 点它之后两个 Section 加起来的条数」。
    // 这里再滤一次 count > 0：ProviderChipRow 内部也会滤，但它滤完的列表
    // 拿不到外面，页序必须与 chip 序完全同源，否则点第 3 个 chip 会翻到第 4 页。
    final live = <PromptProvider>[
      for (final PromptProvider p in repo.providersLive)
        if (p.count > 0) p,
    ];
    final PageController pages = _controllerFor(live.length + 1);

    return Column(
      children: <Widget>[
        HomeHeader(syncing: _syncing, onSync: _sync),
        StatCard(
          entries: repo.totalEntries,
          providers: repo.totalProviders,
          size: repo.corpusSize,
          lastSync: repo.lastSync,
          syncing: _syncing,
        ),
        SizedBox(height: 26 * s),
        ProviderChipRow(
          providers: live,
          total: repo.totalEntries,
          selected: _providerId,
          onSelect: (String? id) => _selectProvider(live, id),
        ),
        SizedBox(height: 4 * s),
        Expanded(
          child: PageView.builder(
            controller: pages,
            itemCount: live.length + 1,
            onPageChanged: (int i) {
              final String? next = i == 0 ? null : live[i - 1].id;
              if (next != _providerId) setState(() => _providerId = next);
            },
            itemBuilder: (BuildContext context, int i) {
              final String? id = i == 0 ? null : live[i - 1].id;
              return _HomeListView(providerId: id);
            },
          ),
        ),
      ],
    );
  }
}

/// 单页条目列表：最近更新 + 全部条目，按提供方过滤。
class _HomeListView extends StatelessWidget {
  const _HomeListView({required this.providerId});

  final String? providerId;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final l = AppL10n.of(context);
    final repo = RepoScope.of(context);

    String? selectedName;
    if (providerId != null) {
      for (final PromptProvider p in repo.providersLive) {
        if (p.id == providerId) {
          selectedName = p.name;
          break;
        }
      }
    }

    // 最近更新：语料里确实存在更新批次时才出现（v1.8）。
    final fresh = <PromptEntry>[
      for (final e in repo.freshEntries)
        if (selectedName == null || e.provider == selectedName) e,
    ];
    final all = <PromptEntry>[
      for (final e in repo.entries)
        if (selectedName == null || e.provider == selectedName) e,
    ];

    return ListView(
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      padding: EdgeInsetsDirectional.only(top: 22 * s, bottom: 190 * s),
      children: <Widget>[
        if (fresh.isNotEmpty) ...<Widget>[
          SectionHeader(title: l.homeSectionRecent, trailing: '${fresh.length}'),
          SizedBox(height: 14 * s),
          // 口径统一：Header 上的数字就是这里实际渲染的条数。
          for (int i = 0; i < fresh.length; i++)
            StaggerIn(
              index: i,
              child: EntryTile(entry: fresh[i], index: i),
            ),
          SizedBox(height: 30 * s),
        ],
        SectionHeader(title: l.homeSectionAll, trailing: '${all.length}'),
        SizedBox(height: 14 * s),
        for (int i = 0; i < all.length; i++)
          StaggerIn(
            index: i,
            child: EntryTile(entry: all[i], index: i),
          ),
        Padding(
          padding: EdgeInsetsDirectional.only(top: 12 * s),
          child: Text(
            repo.corpusSize,
            textAlign: TextAlign.center,
            style: AppType.note(s, t.dim2),
          ),
        ),
      ],
    );
  }
}
