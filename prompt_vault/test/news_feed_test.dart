import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show ByteData, CachingAssetBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:prompt_vault/data/models.dart';
import 'package:prompt_vault/data/news_feed.dart';
import 'package:prompt_vault/data/repository.dart';

/// 内存资源包：把 `assets/news/feed.json` 的读盘换成查表。
class _MemBundle extends CachingAssetBundle {
  _MemBundle(this.files);

  final Map<String, String> files;

  @override
  Future<ByteData> load(String key) async {
    final String? value = files[key];
    if (value == null) throw Exception('missing asset $key');
    return ByteData.sublistView(Uint8List.fromList(utf8.encode(value)));
  }
}

Map<String, Object?> _entry(
  String id,
  String channel, {
  String title = '',
  bool pinned = false,
  int? score,
  int? comments,
  List<String> tags = const <String>[],
}) =>
    <String, Object?>{
      'id': id,
      'channel': channel,
      'title': title.isEmpty ? '标题 $id' : title,
      'summary': '摘要 $id',
      'url': 'https://example.test/$id',
      'body': '# 正文 $id\n- 第一行',
      'score': score,
      'comments': comments,
      'tags': tags,
      'pinned': pinned,
      'publishedAt': '2026-12-20 23:09',
      'timeAgo': '3 小时前',
    };

String _feed({
  String generatedAt = '2026-12-20 23:30',
  Object? channels,
  required List<Map<String, Object?>> items,
}) =>
    jsonEncode(<String, Object?>{
      'schema': 1,
      'generatedAt': generatedAt,
      'sources': <String, Object?>{
        'github': 'vbox-Ai/Broken-armor',
        'telegram': 'Aivbox',
        'hn': <String>['prompt', 'LLM'],
      },
      if (channels != null) 'channels': channels,
      'items': items,
    });

const List<Map<String, Object?>> _fourChannels = <Map<String, Object?>>[
  <String, Object?>{'id': 'all', 'name': '全部'},
  <String, Object?>{'id': 'telegram', 'name': 'Telegram'},
  <String, Object?>{'id': 'github', 'name': 'GitHub'},
  <String, Object?>{'id': 'hn', 'name': 'Hacker News'},
];

void main() {
  group('NewsFeedLoader', () {
    test('读到频道表与条目，字段逐个映射', () async {
      final bundle = _MemBundle(<String, String>{
        NewsFeedLoader.feedPath: _feed(
          channels: _fourChannels,
          items: <Map<String, Object?>>[
            _entry(
              'gh-v1',
              'github',
              title: 'Prompt Vault v1.3.0+52',
              pinned: true,
              tags: <String>['Release', 'GitHub'],
            ),
            _entry('hn-1', 'hn', score: 910, comments: 609),
            _entry('tg-Aivbox-6', 'telegram'),
          ],
        ),
      });

      final NewsFeedSnapshot? snap = await NewsFeedLoader.load(bundle);
      expect(snap, isNotNull);
      expect(snap!.generatedAt, '2026-12-20 23:30');
      expect(snap.channels, hasLength(4));
      expect(snap.channels.first.id, 'all');
      expect(snap.channels[3].name, 'Hacker News');
      expect(snap.items, hasLength(3));

      final NewsItem gh = snap.items.first;
      expect(gh.id, 'gh-v1');
      expect(gh.channel, 'github');
      expect(gh.title, 'Prompt Vault v1.3.0+52');
      expect(gh.url, 'https://example.test/gh-v1');
      expect(gh.body, contains('第一行'));
      expect(gh.tags, <String>['Release', 'GitHub']);
      expect(gh.pinned, isTrue);
      expect(gh.timeAgo, '3 小时前');

      final NewsItem hn = snap.items[1];
      expect(hn.score, 910);
      expect(hn.comments, 609);
      expect(hn.pinned, isFalse);

      // 空 score / comments 落成 null，UI 据此隐藏数字徽标。
      expect(snap.items[2].score, isNull);
      expect(snap.items[2].comments, isNull);
    });

    test('坏 JSON 返回 null（调用方保留 seed）', () async {
      final bundle = _MemBundle(<String, String>{
        NewsFeedLoader.feedPath: '{不是 json',
      });
      expect(await NewsFeedLoader.load(bundle), isNull);
    });

    test('资源缺失返回 null', () async {
      expect(await NewsFeedLoader.load(_MemBundle(<String, String>{})), isNull);
    });

    test('items 为空返回 null，不当成清空信号', () async {
      final bundle = _MemBundle(<String, String>{
        NewsFeedLoader.feedPath: _feed(
          channels: _fourChannels,
          items: <Map<String, Object?>>[],
        ),
      });
      expect(await NewsFeedLoader.load(bundle), isNull);
    });

    test('缺 channels 时按条目派生频道表并补 all', () async {
      final bundle = _MemBundle(<String, String>{
        NewsFeedLoader.feedPath: _feed(
          items: <Map<String, Object?>>[
            _entry('gh-v1', 'github'),
            _entry('hn-1', 'hn'),
            _entry('hn-2', 'hn'),
          ],
        ),
      });

      final NewsFeedSnapshot? snap = await NewsFeedLoader.load(bundle);
      expect(snap, isNotNull);
      expect(
        snap!.channels.map((NewsChannel c) => c.id).toList(),
        <String>['all', 'github', 'hn'],
      );
    });

    test('缺 id/channel/title 的条目被丢弃，坏条目不影响好条目', () async {
      final bundle = _MemBundle(<String, String>{
        NewsFeedLoader.feedPath: _feed(
          channels: _fourChannels,
          items: <Map<String, Object?>>[
            <String, Object?>{'channel': 'github', 'title': '无 id'},
            <String, Object?>{'id': 'x', 'title': '无 channel'},
            _entry('hn-1', 'hn'),
          ],
        ),
      });

      final NewsFeedSnapshot? snap = await NewsFeedLoader.load(bundle);
      expect(snap, isNotNull);
      expect(snap!.items, hasLength(1));
      expect(snap.items.single.id, 'hn-1');
    });

    test('仓库里的真实 feed.json 能被解析（脚本产物与解析器不脱节）', () async {
      final File file = File(NewsFeedLoader.feedPath);
      if (!file.existsSync()) {
        markTestSkipped('assets/news/feed.json 还没生成（tools/sync_news.py）');
        return;
      }

      final NewsFeedSnapshot? snap = await NewsFeedLoader.load(
        _MemBundle(<String, String>{
          NewsFeedLoader.feedPath: file.readAsStringSync(),
        }),
      );
      expect(snap, isNotNull, reason: '真实快照必须能过解析器');
      expect(snap!.items, isNotEmpty);
      expect(snap.generatedAt, isNotEmpty);
      expect(snap.channels.first.id, 'all');
      // 脚本登记的频道必须覆盖条目里出现的每个 channel，否则顶栏会漏源。
      final Set<String> ids =
          snap.channels.map((NewsChannel c) => c.id).toSet();
      for (final NewsItem item in snap.items) {
        expect(ids, contains(item.channel));
      }
    });
  });

  group('PromptRepository.applyNews', () {
    test('未读数按真实条目数算，all 恒 0', () async {
      final repo = PromptRepository();
      final NewsFeedSnapshot snap = (await NewsFeedLoader.load(_MemBundle(
        <String, String>{
          NewsFeedLoader.feedPath: _feed(
            channels: _fourChannels,
            items: <Map<String, Object?>>[
              _entry('gh-v1', 'github'),
              _entry('hn-1', 'hn'),
              _entry('hn-2', 'hn'),
              _entry('tg-6', 'telegram'),
            ],
          ),
        },
      )))!;

      repo.applyNews(snap);

      expect(repo.news, hasLength(4));
      expect(repo.channels.map((NewsChannel c) => c.id).toList(),
          <String>['all', 'telegram', 'github', 'hn']);
      expect(repo.channels.first.unread, 0);
      expect(
        repo.channels.firstWhere((NewsChannel c) => c.id == 'hn').unread,
        2,
      );
      expect(repo.totalUnread, 4);
      expect(repo.newsUpdatedAt, '2026-12-20 23:30');
      // 频道内顺序：seed 的 pinned 优先逻辑不再介入，feed 已是排好的顺序。
      expect(repo.newsByChannel('hn').map((NewsItem n) => n.id).toList(),
          <String>['hn-1', 'hn-2']);
      expect(repo.newsByChannel('all'), hasLength(4));
    });

    test('标记已读过的频道在下一轮刷新里保持 0', () async {
      final repo = PromptRepository();
      final NewsFeedSnapshot first = (await NewsFeedLoader.load(_MemBundle(
        <String, String>{
          NewsFeedLoader.feedPath: _feed(
            channels: _fourChannels,
            items: <Map<String, Object?>>[
              _entry('gh-v1', 'github'),
              _entry('gh-v2', 'github'),
            ],
          ),
        },
      )))!;
      repo.applyNews(first);
      expect(
        repo.channels.firstWhere((NewsChannel c) => c.id == 'github').unread,
        2,
      );

      repo.markChannelRead('github');
      expect(repo.totalUnread, 0);

      // 第二轮快照多一条新条目，但 github 已被用户点开过 —— 不再累计未读。
      final NewsFeedSnapshot second = (await NewsFeedLoader.load(_MemBundle(
        <String, String>{
          NewsFeedLoader.feedPath: _feed(
            generatedAt: '2026-12-21 02:43',
            channels: _fourChannels,
            items: <Map<String, Object?>>[
              _entry('gh-v3', 'github'),
              _entry('gh-v4', 'github'),
              _entry('gh-v5', 'github'),
            ],
          ),
        },
      )))!;
      repo.applyNews(second);

      expect(
        repo.channels.firstWhere((NewsChannel c) => c.id == 'github').unread,
        0,
      );
      expect(repo.totalUnread, 0);
      expect(repo.newsUpdatedAt, '2026-12-21 02:43');
    });

    test('refreshNews：快照可用即整体替换，不可用则保留内存条目', () async {
      final repo = PromptRepository();
      final int seeded = repo.news.length;

      final bool missing = await repo.refreshNews(
        bundle: _MemBundle(<String, String>{}),
      );
      expect(missing, isFalse);
      expect(repo.news, hasLength(seeded), reason: '缺失不该清空演示条目');
      expect(repo.newsUpdatedAt, isEmpty);

      final bool ok = await repo.refreshNews(
        bundle: _MemBundle(<String, String>{
          NewsFeedLoader.feedPath: _feed(
            channels: _fourChannels,
            items: <Map<String, Object?>>[
              _entry('hn-1', 'hn', score: 12),
            ],
          ),
        }),
      );
      expect(ok, isTrue);
      expect(repo.news, hasLength(1));
      expect(repo.news.single.id, 'hn-1');
    });
  });

  group('NewsFeedLoader.loadRemote', () {
    Future<HttpServer> serve(int status, String body) async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest request) {
        request.response
          ..statusCode = status
          ..headers.contentType = ContentType.json
          ..write(body);
        request.response.close();
      });
      return server;
    }

    test('远端返回可用 feed 时直接解析成快照', () async {
      final String body = _feed(
        generatedAt: '2027-01-02 03:43',
        channels: _fourChannels,
        items: <Map<String, Object?>>[
          _entry('gh-1', 'github', score: 21),
          _entry('hn-1', 'hn', comments: 7),
        ],
      );
      final HttpServer server = await serve(200, body);
      try {
        final NewsFeedSnapshot? snap = await NewsFeedLoader.loadRemote(
          urls: <String>['http://127.0.0.1:${server.port}/feed.json'],
        );
        expect(snap, isNotNull);
        expect(snap!.generatedAt, '2027-01-02 03:43');
        expect(snap.items.map((NewsItem i) => i.id), <String>['gh-1', 'hn-1']);
        expect(snap.channels.first.id, 'all');
      } finally {
        await server.close(force: true);
      }
    });

    test('前一条 404 / 非 JSON 时落到下一条', () async {
      final HttpServer broken = await serve(200, '{不是 json');
      final HttpServer good = await serve(
        200,
        _feed(
          channels: _fourChannels,
          items: <Map<String, Object?>>[_entry('hn-2', 'hn')],
        ),
      );
      try {
        final NewsFeedSnapshot? snap = await NewsFeedLoader.loadRemote(
          urls: <String>[
            'http://127.0.0.1:${broken.port}/feed.json',
            'http://127.0.0.1:${good.port}/feed.json',
          ],
        );
        expect(snap, isNotNull);
        expect(snap!.items.single.id, 'hn-2');
      } finally {
        await broken.close(force: true);
        await good.close(force: true);
      }
    });

    test('全部失败返回 null，由调用方回落 asset', () async {
      final HttpServer down = await serve(503, 'unavailable');
      try {
        final NewsFeedSnapshot? snap = await NewsFeedLoader.loadRemote(
          urls: <String>['http://127.0.0.1:${down.port}/feed.json'],
        );
        expect(snap, isNull);
      } finally {
        await down.close(force: true);
      }
    });

    test('默认地址表：只保留上游 vbox-Ai 的 jsDelivr / raw / ghproxy 三条', () {
      // v1.9.1：同步与发版全部回到上游 vbox-Ai/Broken-armor，不再引用 hf805864818 fork。
      expect(kNewsFeedUrls, hasLength(3));
      expect(kNewsFeedUrls[0], startsWith('https://cdn.jsdelivr.net/gh/vbox-Ai/'));
      expect(kNewsFeedUrls[1], startsWith('https://raw.githubusercontent.com/vbox-Ai/'));
      expect(kNewsFeedUrls[2], startsWith('https://ghproxy.net/'));
      for (final String url in kNewsFeedUrls) {
        expect(url.contains('hf805864818'), isFalse);
        expect(url, endsWith(NewsFeedLoader.feedPath));
      }
    });
  });
}
