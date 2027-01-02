import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show
        HttpClient,
        HttpClientRequest,
        HttpClientResponse,
        HttpHeaders,
        HttpStatus;

import 'package:flutter/services.dart' show AssetBundle;

import 'models.dart';

/// 远程快照地址，按「国内可达性」排序：
///
/// 1. 上游 `vbox-Ai/Broken-armor` 的 jsDelivr `@main` 镜像：国内可直连，缓存约 12 小时；
/// 2. 上游 raw：最新，但国内常被墙；
/// 3. ghproxy 反代上游 raw：前两条都不通时的最后一条。
///
/// v1.9.1：代码、定时同步、发版全部收回到上游 `vbox-Ai/Broken-armor`（不再用
/// hf805864818 那个 fork），所以地址表只保留上游三条。
/// 三条都是同一份 `prompt_vault/assets/news/feed.json`，谁先响应谁生效，
/// 全部失败时调用方回落打包进 App 的 asset 副本。
const List<String> kNewsFeedUrls = <String>[
  'https://cdn.jsdelivr.net/gh/vbox-Ai/Broken-armor@main/prompt_vault/assets/news/feed.json',
  'https://raw.githubusercontent.com/vbox-Ai/Broken-armor/main/prompt_vault/assets/news/feed.json',
  'https://ghproxy.net/https://raw.githubusercontent.com/vbox-Ai/Broken-armor/main/prompt_vault/assets/news/feed.json',
];

/// 动态快照：`assets/news/feed.json` 的频道表 + 三源条目。
///
/// 这份 JSON 由 `tools/sync_news.py` 定时生成（CI 见
/// `.github/workflows/sync-news.yml`），字段与 [NewsItem] 一一对应，
/// `timeAgo` 在抓取时就按当时时刻算好，App 侧不再做时间运算。
class NewsFeedSnapshot {
  const NewsFeedSnapshot({
    required this.generatedAt,
    required this.channels,
    required this.items,
  });

  /// 抓取时间，形如 `2026-02-14 06:30`（UTC）。
  final String generatedAt;

  /// 频道表（含首项 `all`），顺序即动态页顶栏顺序。
  final List<NewsChannel> channels;

  final List<NewsItem> items;
}

/// 动态快照读取器。任何异常都收敛成 `null`：调用方保留 `seed.dart` 的演示条目。
abstract final class NewsFeedLoader {
  /// 快照路径（`pubspec.yaml` 已声明整个 `assets/news/` 目录）。
  static const String feedPath = 'assets/news/feed.json';

  /// 一次刷新里所有远程地址共享的时间预算，超了就跑下一条。
  static const Duration remoteBudget = Duration(seconds: 8);

  /// 单条地址的连接与读取上限。
  static const Duration hopTimeout = Duration(seconds: 5);

  /// 远程优先：拉 GitHub 上的最新 feed，失败返回 `null`。
  ///
  /// 这是「装了旧包也能看到新动态」的关键——feed 由 CI 每三小时重写一次，
  /// 内容不依赖出包。网络慢或不通时按 [remoteBudget] 截断，不拖累启动。
  static Future<NewsFeedSnapshot?> loadRemote({List<String>? urls}) async {
    final List<String> targets = urls ?? kNewsFeedUrls;
    final Stopwatch clock = Stopwatch()..start();
    for (final String url in targets) {
      final Duration left = remoteBudget - clock.elapsed;
      if (left <= Duration.zero) break;
      final NewsFeedSnapshot? snapshot = await _fetch(url, left);
      if (snapshot != null) return snapshot;
    }
    return null;
  }

  /// 读打包进 App 的 asset 副本；`items` 为空等同没有快照。
  static Future<NewsFeedSnapshot?> load(AssetBundle bundle) async {
    try {
      final String raw = await bundle.loadString(feedPath);
      return parse(raw);
    } catch (_) {
      return null;
    }
  }

  /// 把 feed 文本解析成快照；远程与本地两条路径共用。
  static NewsFeedSnapshot? parse(String raw) {
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;

      final List<NewsItem> items = <NewsItem>[];
      final Object? rawItems = decoded['items'];
      if (rawItems is List) {
        for (final Object? node in rawItems) {
          final NewsItem? item = _item(node);
          if (item != null) items.add(item);
        }
      }
      // 一条都没有等同于没同步过：调用方继续用演示快照，不把页面清空。
      if (items.isEmpty) return null;

      final List<NewsChannel> channels = <NewsChannel>[];
      final Set<String> seen = <String>{};
      final Object? rawChannels = decoded['channels'];
      if (rawChannels is List) {
        for (final Object? node in rawChannels) {
          if (node is! Map<String, dynamic>) continue;
          final String id = _str(node['id']).trim();
          if (id.isEmpty || !seen.add(id)) continue;
          final String name = _str(node['name']).trim();
          channels.add(NewsChannel(id: id, name: name.isEmpty ? id : name));
        }
      }
      // 清单缺频道表时按条目里真实出现的 channel 兜底，保证顶栏可切换。
      if (channels.isEmpty) {
        seen.add('all');
        channels.add(const NewsChannel(id: 'all', name: '全部'));
        for (final NewsItem item in items) {
          if (seen.add(item.channel)) {
            channels.add(NewsChannel(id: item.channel, name: item.channel));
          }
        }
      }
      if (!seen.contains('all')) {
        channels.insert(0, const NewsChannel(id: 'all', name: '全部'));
      }

      return NewsFeedSnapshot(
        generatedAt: _str(decoded['generatedAt']),
        channels: channels,
        items: items,
      );
    } catch (_) {
      return null;
    }
  }

  /// 走一次 HTTP GET；任何异常（含超时、证书、404、非法 JSON）都返回 `null`。
  static Future<NewsFeedSnapshot?> _fetch(String url, Duration budget) async {
    if (budget <= Duration.zero) return null;
    final Duration hop = budget < hopTimeout ? budget : hopTimeout;
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = hop;
      final HttpClientRequest request =
          await client.getUrl(Uri.parse(url)).timeout(hop);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final HttpClientResponse response = await request.close().timeout(hop);
      if (response.statusCode != HttpStatus.ok) return null;
      final String raw =
          await response.transform(utf8.decoder).join().timeout(hop);
      return parse(raw);
    } catch (_) {
      return null;
    } finally {
      client?.close(force: true);
    }
  }

  static NewsItem? _item(Object? node) {
    if (node is! Map<String, dynamic>) return null;
    final String id = _str(node['id']).trim();
    final String channel = _str(node['channel']).trim();
    final String title = _str(node['title']).trim();
    if (id.isEmpty || channel.isEmpty || title.isEmpty) return null;
    return NewsItem(
      id: id,
      channel: channel,
      title: title,
      summary: _str(node['summary']),
      url: _str(node['url']),
      body: _str(node['body']),
      score: _int(node['score']),
      comments: _int(node['comments']),
      tags: _strings(node['tags']),
      pinned: node['pinned'] == true,
      timeAgo: _str(node['timeAgo']),
    );
  }

  static String _str(Object? value) => value is String ? value : '';

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is double) return value.round();
    return null;
  }

  static List<String> _strings(Object? value) {
    if (value is! List) return const <String>[];
    return value.whereType<String>().toList(growable: false);
  }
}
