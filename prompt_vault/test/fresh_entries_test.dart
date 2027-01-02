import 'package:flutter_test/flutter_test.dart';
import 'package:prompt_vault/data/models.dart';
import 'package:prompt_vault/data/repository.dart';

PromptEntry _entry(String slug, {String updatedAt = '2027-01-02', String pushedAt = ''}) {
  return PromptEntry(
    slug: slug,
    title: slug,
    summary: '',
    provider: '仓库导入',
    tags: const <String>['系统提示词'],
    sha256: slug,
    updatedAt: updatedAt,
    pushedAt: pushedAt,
    body: 'body of $slug',
  );
}

void main() {
  group('首页最近更新（按 pushedAt 分批）', () {
    test('后推的排在最近更新最前，稍早一批也留在列表里', () {
      final PromptRepository repo = PromptRepository(entries: <PromptEntry>[
        _entry('old-1', pushedAt: '2027-01-02 00:00'),
        _entry('old-2', pushedAt: '2027-01-02 00:00'),
        _entry('new-1', pushedAt: '2027-01-02 18:11'),
        _entry('new-2', pushedAt: '2027-01-02 18:11'),
        _entry('hot-1', pushedAt: '2027-01-02 18:14'),
      ]);
      expect(
        repo.freshEntries.map((PromptEntry e) => e.slug).toList(),
        <String>['hot-1', 'new-1', 'new-2', 'old-1', 'old-2'],
      );
    });

    test('一批超过 12 条只取前 12 条；全库同一批返回空', () {
      final List<PromptEntry> many = <PromptEntry>[
        _entry('base', pushedAt: '2026-01-01 00:00'),
        for (int i = 0; i < 20; i++) _entry('n$i', pushedAt: '2027-01-02 18:11'),
      ];
      final List<PromptEntry> fresh = PromptRepository(entries: many).freshEntries;
      expect(fresh.length, 12);
      expect(fresh.first.slug, 'n0');
      expect(fresh.last.slug, 'n11');
      expect(
        PromptRepository(entries: <PromptEntry>[
          _entry('a', pushedAt: '2027-01-02 18:11'),
          _entry('b', pushedAt: '2027-01-02 18:11'),
        ]).freshEntries,
        isEmpty,
      );
    });

    test('没有 pushedAt 的旧清单退回 updatedAt 比较', () {
      final PromptRepository repo = PromptRepository(entries: <PromptEntry>[
        _entry('a', updatedAt: '2027-01-01'),
        _entry('b', updatedAt: '2027-01-02'),
      ]);
      expect(repo.freshEntries.first.slug, 'b');
      expect(repo.freshEntries.length, 2);
    });

    test('仓库导入的条目归在同一个 provider 分类', () {
      final PromptRepository repo = PromptRepository(entries: <PromptEntry>[
        _entry('a'),
        _entry('b'),
      ]);
      expect(repo.providersLive.firstWhere((PromptProvider p) => p.name == '仓库导入').count, 2);
    });
  });
}
