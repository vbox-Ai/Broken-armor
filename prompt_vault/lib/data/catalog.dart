import 'dart:convert';
import 'dart:io'
    show HttpClient, HttpClientRequest, HttpClientResponse, HttpStatus;

import 'package:flutter/services.dart' show AssetBundle;

import '../core/util/corpus_clean.dart';
import 'models.dart';

/// 语料清单快照：`assets/corpus/manifest.json` 的元数据 + 每条的正文。
///
/// 清单由 `tools/sync_prompts.py` 定时生成（CI 见 `.github/workflows/sync-corpus.yml`），
/// 正文仍是独立的 `.md` 文件：清单只放元数据，正文一次性并发读入内存
/// （全文检索要求正文常驻内存，见 repository.dart 的检索实现）。
class CatalogSnapshot {
  const CatalogSnapshot({
    required this.generatedAt,
    required this.size,
    required this.entries,
  });

  /// 清单生成时间，形如 `2026-02-14 06:30`（UTC+8）。
  final String generatedAt;

  /// 语料体量的人类可读值，形如 `1.4 MB`。
  final String size;

  final List<PromptEntry> entries;
}

/// 清单读取器。任何异常都收敛成 `null`：调用方回落到 `seed.dart` 快照。
abstract final class CatalogLoader {
  /// 清单路径（`pubspec.yaml` 里已声明整个 `assets/corpus/` 目录）。
  static const String manifestPath = 'assets/corpus/manifest.json';

  static const String _dir = 'assets/corpus';

  /// 每批并发读取的正文条数。
  ///
  /// 上游目录已同步到 1800+ 条 / 9 MB 量级，逐条 `await` 会串起同数量的
  /// asset round-trip，首屏凭空多等半秒以上；分批并发把这部分压到十几批。
  /// 批不宜太大：移动端同时持有过多待解码字节会让内存峰值变难看。
  static const int _batchSize = 64;

  /// 远程语料清单地址：与动态 feed 同一套三路（jsDelivr → raw → ghproxy 反代 raw）。
  ///
  /// v1.9.2 起语料支持「上传到仓库 → App 自动同步」：`refreshCatalog(remote: true)`
  /// 拉的就是这份 manifest，把本地包里没有的条目标出来再去取正文。
  static const List<String> remoteManifestUrls = <String>[
    'https://cdn.jsdelivr.net/gh/vbox-Ai/Broken-armor@main/prompt_vault/assets/corpus/manifest.json',
    'https://raw.githubusercontent.com/vbox-Ai/Broken-armor/main/prompt_vault/assets/corpus/manifest.json',
    'https://ghproxy.net/https://raw.githubusercontent.com/vbox-Ai/Broken-armor/main/prompt_vault/assets/corpus/manifest.json',
  ];

  /// 本地包里没有的条目去哪取正文：`<base><url-encoded file>`，与上表同序。
  static const List<String> remoteFileBases = <String>[
    'https://cdn.jsdelivr.net/gh/vbox-Ai/Broken-armor@main/prompt_vault/assets/corpus/',
    'https://raw.githubusercontent.com/vbox-Ai/Broken-armor/main/prompt_vault/assets/corpus/',
    'https://ghproxy.net/https://raw.githubusercontent.com/vbox-Ai/Broken-armor/main/prompt_vault/assets/corpus/',
  ];

  /// 单次网络请求（连接 + 读完）的上限。
  static const Duration remoteTimeout = Duration(seconds: 8);

  /// 读清单 + 正文（只用打包进 App 的 asset）。
  static Future<CatalogSnapshot?> load(AssetBundle bundle) async {
    try {
      final String raw = await bundle.loadString(manifestPath);
      return await _assemble(
        raw,
        (Map<String, dynamic> item, String file) => _readBody(bundle, file),
      );
    } catch (_) {
      return null;
    }
  }

  /// 远程刷新语料：以仓库里的 `manifest.json` 为准，把「本地没有 / 有变化」的条目补进来。
  ///
  /// 以后往仓库提交新的提示词文件（`corpus/` 或 `assets/corpus/`）→ CI 重写 manifest →
  /// App 里点「立即同步」或下次启动，就能自动看到新条目，不必重新发版。
  ///
  /// * 已在内存里的条目（[existing]，按 slug 匹配且 sha256 一致）直接复用正文，不重读；
  /// * 新增 / 变更条目：先去 CDN 按文件名取正文，取不到再退回打包 asset。
  /// 网络失败 / 清单非法返回 null，调用方保留现有语料（不清空）。
  static Future<CatalogSnapshot?> loadRemote({
    List<PromptEntry> existing = const <PromptEntry>[],
    AssetBundle? bundle,
  }) async {
    try {
      // 三条线路并发拉清单，取 generatedAt 最新的那一份：jsDelivr 缓存较久，
      // 单取「第一个非空」会拿到几小时前的旧清单，把刚导入的条目 / 新分类整个盖掉
      // （表现：分类点进去详情页「出错了 <slug>」，返回后该分类消失）。
      final List<String> raws = await Future.wait<String>(<Future<String>>[
        for (final String url in remoteManifestUrls) _getText(url),
      ]);
      final String raw = pickNewestManifest(raws);
      if (raw.isEmpty) return null;
      final Map<String, PromptEntry> known = <String, PromptEntry>{
        for (final PromptEntry e in existing) e.slug: e,
      };
      return await _assemble(
        raw,
        (Map<String, dynamic> item, String file) async {
          final PromptEntry? hit = known[_str(item['slug'])];
          if (hit != null && hit.sha256 == _str(item['sha256']) && hit.body.isNotEmpty) {
            return hit.body;
          }
          final String remote = await _getTextAny(<String>[
            for (final String base in remoteFileBases)
              '$base${Uri.encodeComponent(file)}',
          ]);
          if (remote.isNotEmpty) return remote;
          if (bundle != null) {
            final String local = await _readBody(bundle, file);
            if (local.isNotEmpty) return local;
          }
          return '';
        },
      );
    } catch (_) {
      return null;
    }
  }

  /// 共用装配：解析 manifest → 逐条取正文（[readOne] 决定来源）→ 清洗成 [PromptEntry]。
  static Future<CatalogSnapshot?> _assemble(
    String raw,
    Future<String> Function(Map<String, dynamic> item, String file) readOne,
  ) async {
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final Object? list = decoded['entries'];
      if (list is! List) return null;

      final items = <Map<String, dynamic>>[];
      final files = <String>[];
      for (final Object? item in list) {
        if (item is! Map<String, dynamic>) continue;
        final String file = _str(item['file']);
        if (file.isEmpty) continue;
        items.add(item);
        files.add(file);
      }
      if (files.isEmpty) return null;

      final List<String> bodies = await _readAll(files, items, readOne);

      final entries = <PromptEntry>[];
      for (int i = 0; i < files.length; i++) {
        final String body = bodies[i];
        if (body.isEmpty) continue; // 正文缺失不算致命：其余条目照收
        final Map<String, dynamic> item = items[i];
        final String file = files[i];
        final String slug = _str(item['slug']);
        // 抓取语料自带一层导出头部，正文与摘要都要先洗一遍。
        final GptHead head = CorpusClean.parse(body);
        final String rawTitle = _str(item['title']);
        final String cleanBody = head.body.isEmpty ? body : head.body;
        entries.add(
          PromptEntry(
            slug: slug.isEmpty ? _stemOf(file) : slug,
            title: head.title.isEmpty ? rawTitle : head.title,
            summary: CorpusClean.summaryOf(_str(item['summary']), head),
            provider: _str(item['provider']),
            tags: _strings(item['tags']),
            sha256: _str(item['sha256']),
            updatedAt: _str(item['updatedAt']),
            pushedAt: _str(item['pushedAt']),
            body: cleanBody,
            language: _str(item['language']).isEmpty ? 'en' : _str(item['language']),
          ),
        );
      }
      if (entries.isEmpty) return null;

      return CatalogSnapshot(
        generatedAt: _str(decoded['generatedAt']),
        size: _str(decoded['size']),
        entries: entries,
      );
    } catch (_) {
      return null;
    }
  }

  /// 按 `_batchSize` 分批并发取正文，返回与 `files` 等长、同序的正文列表。
  static Future<List<String>> _readAll(
    List<String> files,
    List<Map<String, dynamic>> items,
    Future<String> Function(Map<String, dynamic> item, String file) readOne,
  ) async {
    final out = List<String>.filled(files.length, '');
    for (int start = 0; start < files.length; start += _batchSize) {
      int end = start + _batchSize;
      if (end > files.length) end = files.length;
      final List<String> batch = await Future.wait(<Future<String>>[
        for (int i = start; i < end; i++) readOne(items[i], files[i]),
      ]);
      for (int k = 0; k < batch.length; k++) {
        out[start + k] = batch[k];
      }
    }
    return out;
  }

  /// 单条正文；缺失或读失败一律当空串，由调用方跳过该条。
  static Future<String> _readBody(AssetBundle bundle, String file) async {
    try {
      return await bundle.loadString('$_dir/$file');
    } catch (_) {
      return '';
    }
  }

  /// 多份 manifest 里挑 `generatedAt` 最新的一份（同时间取条目更多的）；坏 JSON 跳过。
  static String pickNewestManifest(List<String> raws) {
    String best = '';
    String bestStamp = '';
    int bestCount = -1;
    for (final String raw in raws) {
      if (raw.isEmpty) continue;
      String stamp = '';
      int count = 0;
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) continue;
        final Object? gen = decoded['generatedAt'];
        stamp = gen is String ? gen : '';
        final Object? list = decoded['entries'];
        count = list is List ? list.length : 0;
      } catch (_) {
        continue;
      }
      final int cmp = stamp.compareTo(bestStamp);
      if (best.isEmpty || cmp > 0 || (cmp == 0 && count > bestCount)) {
        best = raw;
        bestStamp = stamp;
        bestCount = count;
      }
    }
    return best;
  }

  /// 依次尝试若干 URL，返回第一个非空响应；全失败返回空串。
  static Future<String> _getTextAny(List<String> urls) async {
    for (final String url in urls) {
      final String text = await _getText(url);
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  /// 单次 GET → 文本；任何异常（超时、非 200、非法响应）都折成空串。
  static Future<String> _getText(String url) async {
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = remoteTimeout;
      final HttpClientRequest request =
          await client.getUrl(Uri.parse(url)).timeout(remoteTimeout);
      request.headers.set('accept', '*/*');
      final HttpClientResponse response =
          await request.close().timeout(remoteTimeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        return '';
      }
      return await response.transform(utf8.decoder).join().timeout(remoteTimeout);
    } catch (_) {
      return '';
    } finally {
      client?.close(force: true);
    }
  }

  static String _str(Object? value) => value is String ? value : '';

  static List<String> _strings(Object? value) {
    if (value is! List) return const <String>[];
    return value.whereType<String>().toList(growable: false);
  }

  static String _stemOf(String file) {
    final int dot = file.lastIndexOf('.');
    return dot <= 0 ? file : file.substring(0, dot);
  }
}
