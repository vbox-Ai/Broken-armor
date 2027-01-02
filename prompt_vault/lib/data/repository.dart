import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/util/diff.dart';
import 'catalog.dart';
import 'models.dart';
import 'news_feed.dart';
import 'seed.dart';

/// 内存语料库：收藏 / 置顶 / 搜索 / 标签过滤 / 版本 diff。
/// 全部同步、零 IO、零网络（离线优先，§5.2）。
class PromptRepository extends ChangeNotifier {
  PromptRepository({
    List<PromptEntry>? entries,
    List<PromptProvider>? providers,
    List<NewsItem>? news,
    List<NewsChannel>? channels,
    SharedPreferences? prefs,
  })  : _entries = List<PromptEntry>.of(entries ?? seedEntries),
        providers = List<PromptProvider>.unmodifiable(providers ?? seedProviders),
        _news = List<NewsItem>.of(news ?? seedNews),
        channels = List<NewsChannel>.of(channels ?? seedNewsChannels),
        _prefs = prefs {
    _restoreReadChannels();
  }

  List<PromptEntry> _entries;
  List<NewsItem> _news;

  final List<PromptProvider> providers;
  List<NewsChannel> channels;

  /// 已经点开过的频道：`refreshNews()` 重算未读时保留这些频道的「已读」状态。
  ///
  /// v1.9：落盘到 [prefsReadChannels]。以前这份集合只在内存里，重启 App 后
  /// `applyNews()` 重新按条目数算未读，已清掉的未读又全回来了。
  final Set<String> _readChannels = <String>{};

  /// 已读频道的落盘键（`SharedPreferences.getStringList`）。
  static const String prefsReadChannels = 'prompt_vault.news.readChannels';

  /// 可空：测试里构造 `PromptRepository()` 时不传 prefs，已读状态退化成纯内存。
  final SharedPreferences? _prefs;

  void _restoreReadChannels() {
    final List<String>? saved = _prefs?.getStringList(prefsReadChannels);
    if (saved == null) return;
    for (final String id in saved) {
      if (id.isNotEmpty && id != 'all') _readChannels.add(id);
    }
  }

  void _persistReadChannels() {
    final SharedPreferences? prefs = _prefs;
    if (prefs == null) return;
    final List<String> ids = _readChannels.toList()..sort();
    unawaited(prefs.setStringList(prefsReadChannels, ids));
  }

  /// 首屏统计（写死真源，M2 由 manifest 生成）。
  /// v1.5：统计口径改为「真实条目数」，不再用 `seed.dart` 里写死的 184 / 32。
  /// 之前 statCard 显示 184 而列表只有 16 条，chip 计数又取自写死的 count，三处全不一致。
  int get totalEntries => _entries.length;
  int get totalProviders => providersLive.where((PromptProvider p) => p.count > 0).length;
  String get corpusSize => _corpusSize ?? kCorpusSize;
  String get lastSync => _lastSync ?? '2026-01-12 06:12';

  /// 最近一次成功同步的时间（来自清单 `generatedAt`）；未同步过时走 seed 常量。
  String? _lastSync;

  /// 语料体量（来自清单 `size`）。
  String? _corpusSize;

  /// 提供方胶囊的实时计数：按 `_entries` 里真实出现的 provider 名聚合。
  ///
  /// 排序：条目数降序，同数保持 `providers` 原序（Dart 的 sort 不稳定，用下标兜底）。
  /// 语料里出现但提供方目录未登记的名字追加到末尾，保证它也能被选中过滤。
  List<PromptProvider> get providersLive {
    final counts = <String, int>{};
    for (final e in _entries) {
      counts[e.provider] = (counts[e.provider] ?? 0) + 1;
    }
    final out = <PromptProvider>[];
    for (final p in providers) {
      out.add(PromptProvider(
        id: p.id,
        name: p.name,
        count: counts.remove(p.name) ?? 0,
        colorKey: p.colorKey,
      ));
    }
    final extra = counts.keys.toList()..sort();
    for (final name in extra) {
      out.add(PromptProvider(
        id: _slugOf(name),
        name: name,
        count: counts[name]!,
        colorKey: 'mint',
      ));
    }
    final order = <String, int>{
      for (var i = 0; i < out.length; i++) out[i].id: i,
    };
    out.sort((PromptProvider a, PromptProvider b) {
      final int c = b.count.compareTo(a.count);
      return c != 0 ? c : order[a.id]!.compareTo(order[b.id]!);
    });
    return List<PromptProvider>.unmodifiable(out);
  }

  List<PromptEntry> get entries => List<PromptEntry>.unmodifiable(_entries);

  // ── 语料同步（需求 #7）──────────────────────────────────────────────────

  /// 重载语料。默认读打包进 App 的资源清单（离线可用）。
  ///
  /// [remote] 为 true 时先拉仓库里的最新 manifest（`CatalogLoader.loadRemote`）——
  /// 本地没有 / 有变化的条目会从 CDN 取正文补进来，这样往仓库上传新提示词后，
  /// 点「同步」或下次启动就能自动看到，不必重新发版；远程失败再回落本地清单。
  /// 返回 `false` 表示两条路都没拿到可用快照 —— 此时内存里的语料**原样保留**。
  Future<bool> refreshCatalog({AssetBundle? bundle, bool remote = false}) async {
    CatalogSnapshot? snapshot;
    if (remote) {
      snapshot = await CatalogLoader.loadRemote(
        existing: _entries,
        bundle: bundle ?? rootBundle,
      );
    }
    snapshot ??= await CatalogLoader.load(bundle ?? rootBundle);
    if (snapshot == null || snapshot.entries.isEmpty) return false;
    // 防回退：CDN（jsDelivr）缓存可能给出比当前更旧的清单 —— generatedAt 更早，
    // 或同一分钟但条目更少。旧快照不许覆盖已有语料，否则新导入的条目 / 新分类会凭空消失、
    // 已打开的详情页按 slug 也查不到（页面只剩「出错了 <slug>」）。
    if (_isOlderSnapshot(snapshot)) return false;
    applyCatalog(snapshot);
    return true;
  }

  /// [snapshot] 是否比当前语料旧：`generatedAt` 更早，或同一时间但条目更少。
  bool _isOlderSnapshot(CatalogSnapshot snapshot) {
    final String cur = _lastSync ?? '';
    final String next = snapshot.generatedAt;
    if (cur.isEmpty || next.isEmpty) return false;
    final int cmp = next.compareTo(cur);
    if (cmp != 0) return cmp < 0;
    return snapshot.entries.length < _entries.length;
  }

  /// 用清单快照整体替换语料，收藏 / 置顶按 slug 迁移过去。
  void applyCatalog(CatalogSnapshot snapshot) {
    final marks = <String, (bool, bool)>{
      for (final PromptEntry e in _entries) e.slug: (e.starred, e.pinned),
    };
    _entries = snapshot.entries.map((PromptEntry e) {
      final mark = marks[e.slug];
      return mark == null ? e : e.copyWith(starred: mark.$1, pinned: mark.$2);
    }).toList();
    if (snapshot.generatedAt.isNotEmpty) _lastSync = snapshot.generatedAt;
    if (snapshot.size.isNotEmpty) _corpusSize = snapshot.size;
    notifyListeners();
  }

  List<PromptEntry> get pinnedEntries =>
      _entries.where((PromptEntry e) => e.pinned).toList(growable: false);

  List<PromptEntry> get starredEntries =>
      _entries.where((PromptEntry e) => e.starred).toList(growable: false);

  List<PromptEntry> get recentEntries {
    final list = List<PromptEntry>.of(_entries)
      ..sort((PromptEntry a, PromptEntry b) => b.updatedAt.compareTo(a.updatedAt));
    return list.take(6).toList(growable: false);
  }

  /// 首页「最近更新」最多展示的条数。
  static const int freshLimit = 12;

  /// 首页「最近更新」：按 `pushedAt`（清单记录的实际入库 / 变更时间，精确到分钟）
  /// 倒序取最近 [freshLimit] 条 —— 往仓库推一批提示词（人工整理稿 / 上游更新）后，
  /// 它们带的是最新时间戳，自然排在最前；稍早推送的一批（比如刚导入的「仓库导入」）
  /// 也仍在列表前列，不会被同一天的上游旧件挤掉。同一分钟内入库的保持语料原序。
  ///
  /// 旧清单没有 `pushedAt` 的条目退回到 `updatedAt`（日期）比较；
  /// 全库只有一个时间戳（没分过批次）或没有任何时间 → 返回空表，首页那一栏不渲染。
  List<PromptEntry> get freshEntries {
    if (_entries.isEmpty) return const <PromptEntry>[];
    String stampOf(PromptEntry e) {
      if (e.pushedAt.isNotEmpty) return e.pushedAt;
      if (e.updatedAt.isEmpty) return '';
      return '${e.updatedAt} 00:00';
    }

    final List<PromptEntry> stamped = <PromptEntry>[];
    final Set<String> distinct = <String>{};
    for (final PromptEntry e in _entries) {
      final String stamp = stampOf(e);
      if (stamp.isEmpty) continue;
      stamped.add(e);
      distinct.add(stamp);
    }
    // 全库同属一批（或没有任何时间）→ 没有可比对的旧条目，也就算不上「更新」。
    if (distinct.length < 2) return const <PromptEntry>[];
    final List<int> order = List<int>.generate(stamped.length, (int i) => i);
    order.sort((int a, int b) {
      final int c = stampOf(stamped[b]).compareTo(stampOf(stamped[a]));
      return c != 0 ? c : a.compareTo(b);
    });
    return <PromptEntry>[
      for (final int i in order.take(freshLimit)) stamped[i],
    ];
  }

  PromptEntry? bySlug(String slug) {
    for (final e in _entries) {
      if (e.slug == slug) return e;
    }
    return null;
  }

  /// 全部标签（按出现次数降序）。
  List<String> get allTags {
    final counts = <String, int>{};
    for (final e in _entries) {
      for (final t in e.tags) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    final tags = counts.keys.toList()
      ..sort((String a, String b) {
        final c = counts[b]!.compareTo(counts[a]!);
        return c != 0 ? c : a.compareTo(b);
      });
    return tags;
  }

  void toggleStar(String slug) {
    final i = _entries.indexWhere((PromptEntry e) => e.slug == slug);
    if (i < 0) return;
    final e = _entries[i];
    _entries[i] = e.copyWith(starred: !e.starred);
    notifyListeners();
  }

  void togglePin(String slug) {
    final i = _entries.indexWhere((PromptEntry e) => e.slug == slug);
    if (i < 0) return;
    final e = _entries[i];
    _entries[i] = e.copyWith(pinned: !e.pinned);
    notifyListeners();
  }

  List<PromptEntry> filterByTag(String? tag) {
    if (tag == null || tag.isEmpty) return entries;
    return _entries
        .where((PromptEntry e) => e.tags.contains(tag))
        .toList(growable: false);
  }

  /// 收藏页：置顶优先，其次按更新时间倒序；tag 可叠加过滤。
  List<PromptEntry> favorites({bool pinnedOnly = false, String? tag}) {
    final list = _entries.where((PromptEntry e) => e.starred).where((PromptEntry e) {
      if (pinnedOnly && !e.pinned) return false;
      if (tag != null && tag.isNotEmpty && !e.tags.contains(tag)) return false;
      return true;
    }).toList();
    list.sort((PromptEntry a, PromptEntry b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return list;
  }

  // ── 新闻 ────────────────────────────────────────────────────────────────

  List<NewsItem> get news => List<NewsItem>.unmodifiable(_news);

  List<NewsItem> newsByChannel(String id) {
    if (id == 'all') {
      final list = List<NewsItem>.of(_news);
      list.sort((NewsItem a, NewsItem b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return 0;
      });
      return list;
    }
    return _news.where((NewsItem n) => n.channel == id).toList(growable: false);
  }

  int get totalUnread =>
      channels.fold<int>(0, (int sum, NewsChannel c) => sum + c.unread);

  /// 动态快照的生成时间（`feed.json` 的 `generatedAt`）；没同步过时为空串。
  String get newsUpdatedAt => _newsUpdatedAt ?? '';

  String? _newsUpdatedAt;

  /// 重载动态三源：先拉 GitHub 上的最新 feed，再回落 `assets/news/feed.json`。
  ///
  /// 传 [bundle] 表示调用方指定了本地源（测试注入），此时不再走网络，
  /// 保持结果确定。返回 `false` 表示两条路都没拿到可用快照 —— 此时内存里的
  /// 条目**原样保留**，不让页面从「有内容」退化成空白。
  Future<bool> refreshNews({AssetBundle? bundle}) async {
    NewsFeedSnapshot? snapshot;
    if (bundle == null) {
      // feed 由 CI 每三小时重写，远程优先意味着装了旧包也能看到新动态。
      snapshot = await NewsFeedLoader.loadRemote();
    }
    snapshot ??= await NewsFeedLoader.load(bundle ?? rootBundle);
    if (snapshot == null || snapshot.items.isEmpty) return false;
    applyNews(snapshot);
    return true;
  }

  /// 用快照整体替换新闻与频道表：未读数按真实条目数重算，
  /// 已经点开过的频道（`_readChannels`）保持 0。
  void applyNews(NewsFeedSnapshot snapshot) {
    _news = List<NewsItem>.of(snapshot.items);
    final Map<String, int> counts = <String, int>{};
    for (final NewsItem n in _news) {
      counts[n.channel] = (counts[n.channel] ?? 0) + 1;
    }
    channels = snapshot.channels
        .map((NewsChannel c) => NewsChannel(
              id: c.id,
              name: c.name,
              // `all` 是聚合视图，未读恒 0（`totalUnread` 走各频道加总）。
              unread: c.id == 'all' || _readChannels.contains(c.id)
                  ? 0
                  : (counts[c.id] ?? 0),
            ))
        .toList();
    if (snapshot.generatedAt.isNotEmpty) _newsUpdatedAt = snapshot.generatedAt;
    notifyListeners();
  }

  void markChannelRead(String id) {
    if (id == 'all') return;
    if (_readChannels.add(id)) _persistReadChannels();
    final i = channels.indexWhere((NewsChannel c) => c.id == id);
    if (i < 0 || channels[i].unread == 0) return;
    final next = List<NewsChannel>.of(channels)
      ..[i] = NewsChannel(
        id: channels[i].id,
        name: channels[i].name,
        unread: 0,
      );
    channels = next;
    notifyListeners();
  }

  // ── 搜索 ────────────────────────────────────────────────────────────────

  /// 内存搜索：标题权重 6 / 标签 3 / 摘要 2 / 正文 1。空查询返回最近更新。
  List<SearchHit> search(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      return recentEntries
          .map((PromptEntry e) => SearchHit(
                entry: e,
                titleRanges: const <TextRange>[],
                summaryRanges: const <TextRange>[],
                score: 0,
              ))
          .toList(growable: false);
    }

    final hits = <SearchHit>[];
    for (final e in _entries) {
      var score = 0.0;
      final titleRanges = _ranges(e.title, q);
      final summaryRanges = _ranges(e.summary, q);

      if (titleRanges.isNotEmpty) score += 6 * titleRanges.length;
      if (e.title.toLowerCase().startsWith(q)) score += 8;
      if (summaryRanges.isNotEmpty) score += 2 * summaryRanges.length;
      for (final t in e.tags) {
        if (t.toLowerCase().contains(q)) score += 3;
      }
      if (e.provider.toLowerCase().contains(q)) score += 2;
      final bodyHits = _ranges(e.body, q).length;
      if (bodyHits > 0) score += 1 + bodyHits * 0.2;

      if (score > 0) {
        hits.add(SearchHit(
          entry: e,
          titleRanges: titleRanges,
          summaryRanges: summaryRanges,
          score: score,
        ));
      }
    }
    hits.sort((SearchHit a, SearchHit b) => b.score.compareTo(a.score));
    return hits;
  }

  /// 搜索建议（标签 / 提供方前缀）。
  List<String> suggestions(String query, {int limit = 4}) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const <String>[];
    final out = <String>[];
    for (final t in allTags) {
      if (t.toLowerCase().contains(q) && out.length < limit) out.add(t);
    }
    for (final p in providers) {
      if (p.name.toLowerCase().contains(q) && out.length < limit) out.add(p.name);
    }
    return out;
  }

  /// 版本对比（旧 → 新）。
  DiffResult diffFor(String slug, int fromIndex, int toIndex) {
    final e = bySlug(slug);
    if (e == null || e.versions.length < 2) {
      return const DiffResult(lines: <DiffLine>[], stat: DiffStat(0, 0), hunks: 0);
    }
    final v = e.versions;
    final from = v[fromIndex.clamp(0, v.length - 1)];
    final to = v[toIndex.clamp(0, v.length - 1)];
    return diffLines(from.body, to.body);
  }

  /// 变量替换：`{{name}}` → 值；`{{currentDateTime}}` 无值时用当前时间。
  String renderBody(PromptEntry entry, Map<String, String> values) {
    var out = entry.body;
    for (final v in entry.vars) {
      final raw = values[v.name] ?? v.initial;
      final value = raw.isEmpty && v.name == 'currentDateTime' ? _now() : raw;
      out = out.replaceAll('{{${v.name}}}', value.isEmpty ? '{{${v.name}}}' : value);
    }
    return out;
  }

  static String _now() {
    final n = DateTime.now();
    String two(int x) => x.toString().padLeft(2, '0');
    return '${n.year}-${two(n.month)}-${two(n.day)} ${two(n.hour)}:${two(n.minute)}';
  }

  static List<TextRange> _ranges(String text, String q) {
    if (q.isEmpty) return const <TextRange>[];
    final lower = text.toLowerCase();
    final out = <TextRange>[];
    var from = 0;
    while (true) {
      final i = lower.indexOf(q, from);
      if (i < 0) break;
      out.add(TextRange(start: i, end: i + q.length));
      from = i + q.length;
      if (out.length > 20) break;
    }
    return out;
  }
}

/// 把任意提供方名压成稳定 id（小写、非字母数字折叠成 `-`）；空名兜底 `other`。
String _slugOf(String name) {
  final s = name
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return s.isEmpty ? 'other' : s;
}

/// 作用域：`RepoScope.of(context)` 拿仓库，页面据此重建。
class RepoScope extends InheritedNotifier<PromptRepository> {
  const RepoScope({
    super.key,
    required PromptRepository repo,
    required super.child,
  }) : super(notifier: repo);

  static PromptRepository of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<RepoScope>();
    assert(scope != null, 'RepoScope 未挂载');
    return scope!.notifier!;
  }

  static PromptRepository read(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<RepoScope>();
    assert(scope != null, 'RepoScope 未挂载');
    return scope!.notifier!;
  }
}
