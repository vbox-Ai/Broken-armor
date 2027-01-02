import 'package:material_ui/material_ui.dart';

/// 数据模型（字段对齐开发文档 §5.1 manifest）。
@immutable
class PromptProvider {
  const PromptProvider({
    required this.id,
    required this.name,
    required this.count,
    required this.colorKey,
  });

  final String id;
  final String name;
  final int count;

  /// mint / violet / amber / azure / rose / teal
  final String colorKey;
}

@immutable
class PromptVar {
  const PromptVar({
    required this.name,
    required this.label,
    this.hint = '',
    this.initial = '',
  });

  final String name;
  final String label;
  final String hint;
  final String initial;
}

@immutable
class EntryVersion {
  const EntryVersion({
    required this.label,
    required this.date,
    required this.hash8,
    required this.added,
    required this.removed,
    required this.body,
  });

  final String label;
  final String date;
  final String hash8;
  final int added;
  final int removed;

  /// 该版正文（用于 diff）
  final String body;
}

@immutable
class PromptEntry {
  const PromptEntry({
    required this.slug,
    required this.title,
    required this.summary,
    required this.provider,
    required this.tags,
    required this.sha256,
    required this.updatedAt,
    required this.body,
    this.pushedAt = '',
    this.starred = false,
    this.pinned = false,
    this.language = 'zh',
    this.vars = const <PromptVar>[],
    this.versions = const <EntryVersion>[],
    this.sourceUrl = '',
  });

  final String slug;
  final String title;
  final String summary;
  final String provider;
  final List<String> tags;
  final String sha256;
  final String updatedAt;

  /// 实际推送到仓库（入库 / 内容变更）的时间，`yyyy-MM-dd HH:mm`；清单未带时为空串。
  /// 首页「最近更新」按它分批，避免同一天里既有旧的上游件又有新推的稿子分不清先后。
  final String pushedAt;
  final String body;
  final bool starred;
  final bool pinned;
  final String language;
  final List<PromptVar> vars;
  final List<EntryVersion> versions;
  final String sourceUrl;

  bool get hasVars => vars.isNotEmpty;

  PromptEntry copyWith({bool? starred, bool? pinned}) => PromptEntry(
        slug: slug,
        title: title,
        summary: summary,
        provider: provider,
        tags: tags,
        sha256: sha256,
        updatedAt: updatedAt,
        pushedAt: pushedAt,
        body: body,
        starred: starred ?? this.starred,
        pinned: pinned ?? this.pinned,
        language: language,
        vars: vars,
        versions: versions,
        sourceUrl: sourceUrl,
      );
}

@immutable
class NewsChannel {
  const NewsChannel({required this.id, required this.name, this.unread = 0});

  final String id;
  final String name;
  final int unread;
}

@immutable
class NewsItem {
  const NewsItem({
    required this.id,
    required this.channel,
    required this.title,
    required this.summary,
    this.url = '',
    this.body = '',
    this.score,
    this.comments,
    this.tags = const <String>[],
    this.pinned = false,
    this.unread = true,
    this.timeAgo = '',
  });

  final String id;
  final String channel;
  final String title;
  final String summary;
  final String url;
  /// 详情页正文（`#` 标题 / `-` 列表 / ``` 代码块 / 裸 URL 可点）。
  final String body;
  final int? score;
  final int? comments;
  final List<String> tags;
  final bool pinned;
  final bool unread;
  final String timeAgo;
}

/// 搜索命中：带高亮区间（字符索引，§14.1 屏 05）。
@immutable
class SearchHit {
  const SearchHit({
    required this.entry,
    required this.titleRanges,
    required this.summaryRanges,
    required this.score,
  });

  final PromptEntry entry;
  final List<TextRange> titleRanges;
  final List<TextRange> summaryRanges;
  final double score;
}
