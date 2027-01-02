import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show ByteData, CachingAssetBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:prompt_vault/data/catalog.dart';
import 'package:prompt_vault/data/models.dart';
import 'package:prompt_vault/data/repository.dart';
import 'package:prompt_vault/data/seed.dart';

/// 内存资源包：把 `assets/corpus/...` 的读盘换成查表，测试不碰真实 bundle。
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

String _manifest(List<Map<String, Object?>> entries) => jsonEncode(<String, Object>{
      'schema': 1,
      'generatedAt': '2026-02-14 06:30',
      'entryCount': entries.length,
      'size': '1.4 MB',
      'entries': entries,
    });

Map<String, Object?> _item(String slug, {String file = ''}) => <String, Object?>{
      'slug': slug,
      'title': 'Claude3.5 Sonnet · 2024-07-12',
      'summary': '系统提示词正文摘要',
      'provider': 'Anthropic',
      'tags': <String>['系统提示词'],
      'sha256': 'a' * 64,
      'updatedAt': '2026-11-10',
      'language': 'en',
      'file': file.isEmpty ? '$slug.md' : file,
    };

void main() {
  test('清单读到条目与正文', () async {
    final bundle = _MemBundle(<String, String>{
      CatalogLoader.manifestPath: _manifest(<Map<String, Object?>>[
        _item('20240712-claude3-5-sonnet'),
        _item('20240304-claude3'),
      ]),
      'assets/corpus/20240712-claude3-5-sonnet.md': 'SYS PROMPT A\n',
      'assets/corpus/20240304-claude3.md': 'SYS PROMPT B\n',
    });

    final CatalogSnapshot? snap = await CatalogLoader.load(bundle);
    expect(snap, isNotNull);
    expect(snap!.entries, hasLength(2));
    expect(snap.generatedAt, '2026-02-14 06:30');
    expect(snap.size, '1.4 MB');
    expect(snap.entries.first.provider, 'Anthropic');
    expect(snap.entries.first.tags, <String>['系统提示词']);
    expect(snap.entries.first.body, 'SYS PROMPT A\n');
  });

  test('抓取条目的正文与摘要都被洗净', () async {
    const String dirtyBody = 'GPT URL: https://chat.openai.com/g/g-abc123\n'
        '\n'
        'GPT logo: <img src="https://files.oaiusercontent.com/f?sig=1" width="100px" />\n'
        'GPT Title: Personality Quiz Creator\n'
        'GPT Description: Designs quizzes - By Dana Reid\n'
        'GPT instructions:\n'
        '```markdown\n'
        'Ask for a topic, then write five questions.\n'
        '```\n'
        'GPT Kb Files List:\n'
        '- Quizmaster.pdf\n';

    final Map<String, Object?> item = <String, Object?>{
      'slug': 'quiz-creator',
      'title': 'Personality Quiz Creator',
      'summary': 'GPT URL: https://chat.openai.com/g/g-abc123 GPT logo: <img src="x" width="100px" />',
      'provider': 'OpenAI',
      'tags': <String>['老师'],
      'sha256': 'a' * 64,
      'updatedAt': '2026-11-10',
      'language': 'en',
      'file': 'quiz-creator.md',
    };
    final bundle = _MemBundle(<String, String>{
      CatalogLoader.manifestPath: _manifest(<Map<String, Object?>>[item]),
      'assets/corpus/quiz-creator.md': dirtyBody,
    });

    final CatalogSnapshot? snap = await CatalogLoader.load(bundle);
    expect(snap, isNotNull);
    final PromptEntry e = snap!.entries.single;
    expect(e.title, 'Personality Quiz Creator');
    expect(e.summary, 'Designs quizzes');
    expect(e.body, 'Ask for a topic, then write five questions.');
    expect(e.body.contains('GPT instructions'), isFalse);
    expect(e.body.contains('<img'), isFalse);
  });

  test('正文缺失只跳过那一条', () async {
    final bundle = _MemBundle(<String, String>{
      CatalogLoader.manifestPath: _manifest(<Map<String, Object?>>[
        _item('ok-one'),
        _item('missing-file'),
      ]),
      'assets/corpus/ok-one.md': 'BODY',
    });

    final CatalogSnapshot? snap = await CatalogLoader.load(bundle);
    expect(snap, isNotNull);
    expect(snap!.entries, hasLength(1));
    expect(snap.entries.single.slug, 'ok-one');
  });

  test('分批并发读保持条目顺序（跨批边界）', () async {
    // 200 条：跨过 3 个整批边界（64 / 128 / 192），验证合并回写没串位。
    const int total = 200;
    final items = <Map<String, Object?>>[
      for (int i = 0; i < total; i++) _item('slug-$i'),
    ];
    final files = <String, String>{
      CatalogLoader.manifestPath: _manifest(items),
    };
    for (int i = 0; i < total; i++) {
      // 第 64 与第 65 条跨批相邻，第 7 条故意缺正文，验证跳过不打乱其余顺序。
      if (i == 7) continue;
      files['assets/corpus/slug-$i.md'] = 'BODY-$i';
    }

    final CatalogSnapshot? snap = await CatalogLoader.load(_MemBundle(files));
    expect(snap, isNotNull);
    expect(snap!.entries, hasLength(total - 1));
    expect(snap.entries[6].slug, 'slug-6');
    expect(snap.entries[6].body, 'BODY-6');
    expect(snap.entries[7].slug, 'slug-8'); // 缺正文那条被跳过
    expect(snap.entries[7].body, 'BODY-8');
    final int boundary = snap.entries.indexWhere(
      (PromptEntry e) => e.slug == 'slug-64',
    );
    expect(snap.entries[boundary - 1].slug, 'slug-63');
    expect(snap.entries[boundary].body, 'BODY-64');
    expect(snap.entries.last.slug, 'slug-199');
    expect(snap.entries.last.body, 'BODY-199');
  });

  test('清单缺失 / 结构不对返回 null', () async {
    expect(await CatalogLoader.load(_MemBundle(<String, String>{})), isNull);

    final broken = _MemBundle(<String, String>{
      CatalogLoader.manifestPath: '{"schema":1,"entries":"nope"}',
    });
    expect(await CatalogLoader.load(broken), isNull);
  });

  test('refreshCatalog 换上真语料并保留收藏与置顶', () async {
    final PromptRepository repo = PromptRepository();
    final PromptEntry before = repo.entries.first;
    repo.toggleStar(before.slug);
    repo.togglePin(before.slug);
    final bool wantStar = !before.starred;
    final bool wantPin = !before.pinned;

    final bundle = _MemBundle(<String, String>{
      CatalogLoader.manifestPath: _manifest(<Map<String, Object?>>[
        _item(before.slug),
        _item('20240712-claude3-5-sonnet'),
      ]),
      'assets/corpus/${before.slug}.md': 'NEW BODY\n',
      'assets/corpus/20240712-claude3-5-sonnet.md': 'OTHER\n',
    });

    expect(await repo.refreshCatalog(bundle: bundle), isTrue);
    expect(repo.totalEntries, 2);
    expect(repo.lastSync, '2026-02-14 06:30');
    expect(repo.corpusSize, '1.4 MB');

    final PromptEntry carried = repo.entries.firstWhere(
      (PromptEntry e) => e.slug == before.slug,
    );
    expect(carried.starred, wantStar);
    expect(carried.pinned, wantPin);
    expect(carried.body, 'NEW BODY\n');
  });

  test('同步失败时保留 seed 快照不动', () async {
    final PromptRepository repo = PromptRepository();
    final int seeded = repo.totalEntries;
    expect(seeded, seedEntries.length);

    expect(await repo.refreshCatalog(bundle: _MemBundle(<String, String>{})), isFalse);
    expect(repo.totalEntries, seeded);
    expect(repo.corpusSize, kCorpusSize);
  });

  test('pickNewestManifest 挑 generatedAt 最新的一份（旧 CDN 缓存排前面也不选它）', () {
    const String stale =
        '{"generatedAt":"2027-01-02 15:46","entries":[{"slug":"old"},{"slug":"old2"}]}';
    const String fresh =
        '{"generatedAt":"2027-01-02 18:14","entries":[{"slug":"a"},{"slug":"b"}]}';
    const String sameNewer =
        '{"generatedAt":"2027-01-02 18:14","entries":[{"slug":"a"},{"slug":"b"},{"slug":"c"}]}';
    expect(CatalogLoader.pickNewestManifest(<String>[stale, fresh]), fresh);
    expect(CatalogLoader.pickNewestManifest(<String>['', stale, fresh]), fresh);
    expect(CatalogLoader.pickNewestManifest(<String>[fresh, stale]), fresh);
    expect(CatalogLoader.pickNewestManifest(<String>[sameNewer, fresh]), sameNewer);
    expect(CatalogLoader.pickNewestManifest(<String>['not json', '']), '');
  });

  test('refreshCatalog 不拿更旧的快照回退语料（防 CDN 旧缓存把新分类盖没）', () async {
    final PromptRepository repo = PromptRepository();
    final _MemBundle newer = _MemBundle(<String, String>{
      CatalogLoader.manifestPath: jsonEncode(<String, Object>{
        'schema': 1,
        'generatedAt': '2027-01-02 18:14',
        'entryCount': 2,
        'size': '24.7 MB',
        'entries': <Map<String, Object?>>[_item('kept-a'), _item('kept-b')],
      }),
      'assets/corpus/kept-a.md': 'A\n',
      'assets/corpus/kept-b.md': 'B\n',
    });
    expect(await repo.refreshCatalog(bundle: newer), isTrue);
    expect(repo.totalEntries, 2);

    // 旧 CDN 缓存：generatedAt 更早、条目更少
    final _MemBundle older = _MemBundle(<String, String>{
      CatalogLoader.manifestPath: jsonEncode(<String, Object>{
        'schema': 1,
        'generatedAt': '2027-01-02 15:46',
        'entryCount': 1,
        'size': '22.3 MB',
        'entries': <Map<String, Object?>>[_item('stale-only')],
      }),
      'assets/corpus/stale-only.md': 'OLD\n',
    });
    expect(await repo.refreshCatalog(bundle: older), isFalse);
    expect(repo.totalEntries, 2);
    expect(repo.bySlug('kept-a'), isNotNull);
    expect(repo.bySlug('stale-only'), isNull);
    expect(repo.lastSync, '2027-01-02 18:14');

    // 同一分钟但条目更少：同样拒绝
    final _MemBundle fewer = _MemBundle(<String, String>{
      CatalogLoader.manifestPath: jsonEncode(<String, Object>{
        'schema': 1,
        'generatedAt': '2027-01-02 18:14',
        'entryCount': 1,
        'size': '24.7 MB',
        'entries': <Map<String, Object?>>[_item('kept-a')],
      }),
      'assets/corpus/kept-a.md': 'A\n',
    });
    expect(await repo.refreshCatalog(bundle: fewer), isFalse);
    expect(repo.totalEntries, 2);
  });
}
