import 'dart:convert';
import 'dart:io'
    show
        ContentType,
        HttpClient,
        HttpClientRequest,
        HttpClientResponse,
        HttpHeaders,
        HttpStatus;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:shared_preferences/shared_preferences.dart';

import 'md5.dart';

/// 一档翻译目标语言。
///
/// [code] 与 `locale_controller.dart` 的界面语言 tag 对齐（同一套用户认知），
/// [google] / [myMemory] 是两家服务各自的方言：Google 用 `zh-CN`，
/// MyMemory 认 `zh-CN` 但源语言必须给死，不能 `auto`。
class TranslateLang {
  const TranslateLang({
    required this.code,
    required this.autonym,
    required this.english,
    required this.google,
    required this.myMemory,
    required this.baidu,
  });

  /// 稳定标识，落盘用。
  final String code;

  /// 母语写法（列表主标题）。
  final String autonym;

  /// 英文名（列表副标题）。
  final String english;

  /// Google 翻译的 `tl`。
  final String google;

  /// MyMemory 的 `langpair` 目标端。
  final String myMemory;

  /// 百度翻译开放平台的 `to`（zh / cht / en / jp / kor / spa / fra / de / ru / ara / id / pt）。
  final String baidu;
}

/// 12 档目标语言：与设置页界面语言的 11 档同序，末尾多一档葡语。
const List<TranslateLang> kTranslateLangs = <TranslateLang>[
  TranslateLang(
    code: 'zh-Hans',
    autonym: '简体中文',
    english: 'Chinese (Simplified)',
    google: 'zh-CN',
    myMemory: 'zh-CN',
    baidu: 'zh',
  ),
  TranslateLang(
    code: 'zh-Hant',
    autonym: '繁體中文',
    english: 'Chinese (Traditional)',
    google: 'zh-TW',
    myMemory: 'zh-TW',
    baidu: 'cht',
  ),
  TranslateLang(
    code: 'en',
    autonym: 'English',
    english: 'English',
    google: 'en',
    myMemory: 'en',
    baidu: 'en',
  ),
  TranslateLang(
    code: 'ja',
    autonym: '日本語',
    english: 'Japanese',
    google: 'ja',
    myMemory: 'ja',
    baidu: 'jp',
  ),
  TranslateLang(
    code: 'ko',
    autonym: '한국어',
    english: 'Korean',
    google: 'ko',
    myMemory: 'ko',
    baidu: 'kor',
  ),
  TranslateLang(
    code: 'es',
    autonym: 'Español',
    english: 'Spanish',
    google: 'es',
    myMemory: 'es',
    baidu: 'spa',
  ),
  TranslateLang(
    code: 'fr',
    autonym: 'Français',
    english: 'French',
    google: 'fr',
    myMemory: 'fr',
    baidu: 'fra',
  ),
  TranslateLang(
    code: 'de',
    autonym: 'Deutsch',
    english: 'German',
    google: 'de',
    myMemory: 'de',
    baidu: 'de',
  ),
  TranslateLang(
    code: 'ru',
    autonym: 'Русский',
    english: 'Russian',
    google: 'ru',
    myMemory: 'ru',
    baidu: 'ru',
  ),
  TranslateLang(
    code: 'ar',
    autonym: 'العربية',
    english: 'Arabic',
    google: 'ar',
    myMemory: 'ar',
    baidu: 'ara',
  ),
  TranslateLang(
    code: 'id',
    autonym: 'Bahasa Indonesia',
    english: 'Indonesian',
    google: 'id',
    myMemory: 'id',
    baidu: 'id',
  ),
  TranslateLang(
    code: 'pt',
    autonym: 'Português',
    english: 'Portuguese',
    google: 'pt',
    myMemory: 'pt',
    baidu: 'pt',
  ),
];

/// tag → 语言；未知 tag 回落第一档（简体中文）。
TranslateLang translateLangOf(String? code) {
  for (final TranslateLang lang in kTranslateLangs) {
    if (lang.code == code) return lang;
  }
  return kTranslateLangs.first;
}

/// 翻译链路的失败：两家服务都不可用时抛出去，调用方负责回到原文。
class TranslationException implements Exception {
  const TranslationException(this.message);

  final String message;

  @override
  String toString() => 'TranslationException: $message';
}

/// 一次整篇翻译的体检结果。
///
/// 详情页只关心三件事：整篇成不成、有没有段落在摸鱼、失败原因是什么。
/// 以前任何一段失败就整篇抛异常，用户看到「翻译失败，已保留原文」，
/// 其实九成段落早就翻好了——这里把「部分成功」显式化。
class TranslateReport {
  const TranslateReport({
    this.units = 0,
    this.degraded = 0,
    this.channels = '',
    this.reason = '',
  });

  /// 真正送去翻译的最小单元数（不含纯数字/纯符号行）。
  final int units;

  /// 所有通道都失败、原样保留的单元数。
  final int degraded;

  /// 本次实际用上的通道，例如 `Google+MyMemory`。
  final String channels;

  /// 最近一次失败原因（给用户看的那一句）。
  final String reason;

  bool get ok => degraded == 0;

  bool get partial => degraded > 0 && degraded < units;

  bool get failed => units > 0 && degraded == units;
}

/// HTTP 发送器签名：`form == null` 表示 GET，否则 POST urlencoded（测试注入点）。
typedef TranslatorSend = Future<String> Function(
  Uri uri,
  Map<String, String>? form,
);

/// Markdown 正文翻译器。
///
/// 结构保证：
/// * ```` ``` ```` 围栏代码块**原样保留**，一个字都不发出去；
/// * `#` / `-` / `*` / `1.` / `>` 前缀与行首缩进在译文里补回；
/// * 段内换行尽量保住，服务端合并/拆行时退回逐行翻，宁可多几个请求
///   也不让 markdown 结构散架。
///
/// 主路 Google `translate_a/single`（`client=gtx`，免费无 key），
/// 失败回落 MyMemory（单请求 500 字节上限，内部按行切片）。
///
/// v1.9 起多两件事：
/// * **部分失败不再毁掉整篇**：某段两条通道都不通就把这一段原样留下，
///   其余段落照常翻，[lastReport] 记下放弃了几段；
/// * **可选自建中转**：[proxy] 非空时 Google 请求改走
///   `<proxy><urlencoded 原始 Google URL>`，给「本机连不上 Google」留活路。
class Translator {
  Translator({TranslatorSend? send, String proxy = ''})
      : _send = send ?? _post,
        _proxy = proxy;

  final TranslatorSend _send;

  /// 单次请求的连接 + 读取上限。
  static const Duration hopTimeout = Duration(seconds: 6);

  /// 单请求正文字符上限（Google GET 上限约 2k URL，POST 宽松，取保守值）。
  static const int maxChunk = 1200;

  /// MyMemory 的免费额度按字节算，留 80 字节给 query 编码膨胀。
  static const int maxBytes = 420;

  /// 内存缓存上限：一篇长正文约 20–40 段，240 条够放五篇。
  static const int maxCacheEntries = 240;

  static const String _googleEndpoint =
      'https://translate.googleapis.com/translate_a/single';
  static const String _myMemoryEndpoint =
      'https://api.mymemory.translated.net/get';
  static const String _baiduEndpoint =
      'https://fanyi-api.baidu.com/api/trans/vip/translate';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0 Safari/537.36';

  final Map<String, String> _cache = <String, String>{};

  /// Google 中转前缀（用户自建的反代），空串表示直连。
  String _proxy;

  /// 百度翻译开放平台凭据（设置页由用户自己填）；两项都非空才算启用。
  String _baiduAppId = '';
  String _baiduKey = '';

  /// 连续失败的百度请求数：攒到 2 次本轮后续单元就不再打百度（APP ID / 密钥填错时不空转）。
  int _baiduFails = 0;

  bool get baiduReady => _baiduAppId.isNotEmpty && _baiduKey.isNotEmpty;

  String get baiduAppId => _baiduAppId;

  String get baiduKey => _baiduKey;

  /// 设置百度翻译凭据；传空串即停用百度通道。
  void setBaidu(String appId, String key) {
    _baiduAppId = appId.trim();
    _baiduKey = key.trim();
    _baiduFails = 0;
  }

  String get proxy => _proxy;

  set proxy(String value) {
    _proxy = value.trim();
  }

  /// Google 连续失败次数：本机（国内网络）常常整条不可达，
  /// 攒到 2 次就这一段直接走 MyMemory，别每段都等满超时。
  int _googleFails = 0;

  /// 熔断期间跳过的段数：每满 [_probeEvery] 段仍探一次 Google，
  /// 网络换了（挂上梯子、换 Wi-Fi）能自己恢复，不必重启 App。
  int _googleSkipped = 0;

  static const int _probeEvery = 25;

  /// MyMemory 免费接口对连续请求很敏感（429）：相邻两次请求至少间隔 [_myMemoryGapMs]。
  static const int _myMemoryGapMs = 260;

  /// 连续这么多个单元在 MyMemory 都失败（多半是额度 / 限流），本轮剩余单元直接跳过它，
  /// 不再每个都等三轮退避 —— 让整篇尽快落到「保留原文 + 提示」，而不是卡几分钟。
  static const int _myMemoryBreakAt = 4;

  /// 同一篇里同时进行的翻译单元数（输出顺序由结果下标保证，不受并发影响）。
  static const int _maxParallelUnits = 3;

  DateTime _lastMyMemoryAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _myMemoryFails = 0;

  /// 本轮已收到 429（免费额度用尽 / 被限流）：后面的单元直接跳过 MyMemory，别再空转。
  bool _myMemoryBlocked = false;

  /// 上一次整篇翻译的体检结果，详情页点完就直接读这个。
  TranslateReport _report = const TranslateReport();

  TranslateReport get lastReport => _report;

  int _units = 0;
  int _degraded = 0;
  String _reason = '';
  final Set<String> _channels = <String>{};

  /// Google 是否已被判为不可用（供设置页显示、也供下次启动直接走回落）。
  bool get googleDown => _googleFails >= 2;

  /// 上次会话记下的「Google 不可达」：数到 2 就等于已经连失两次，直接熔断。
  void restore({bool googleDown = false}) {
    if (googleDown) _googleFails = 2;
  }

  static final RegExp _fenceRe = RegExp(r'```[\s\S]*?```');
  static final RegExp _prefixRe =
      RegExp(r'^[ \t]*(?:(?:#{1,6}|>|[-*+]|\d+[.)])[ \t]+)*');
  static final RegExp _letterRe = RegExp(
    '[A-Za-z\u00C0-\u024F\u0370-\u04FF\u0590-\u06FF\u0900-\u097F'
    '\u3040-\u30FF\u4E00-\u9FFF\uAC00-\uD7AF]',
  );
  static final RegExp _cjkRe = RegExp('[\u4E00-\u9FFF]');

  /// 缓存导出（给 `shared_preferences` 落盘）；空缓存返回 null。
  String? get cacheJson => _cache.isEmpty ? null : jsonEncode(_cache);

  /// 读回上一次会话的缓存；坏 JSON 静默丢弃。
  void loadCache(String? raw) {
    if (raw == null || raw.isEmpty) return;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final MapEntry<Object?, Object?> e in decoded.entries) {
        final Object? k = e.key;
        final Object? v = e.value;
        if (k is String && v is String) _cache[k] = v;
      }
    } catch (_) {
      _cache.clear();
    }
  }

  void clearCache() => _cache.clear();

  /// 翻译整篇正文（含 markdown）。
  ///
  /// v1.9.2：先整篇切成「围栏原样片段 + 待译单元（段落 / 带前缀单行）」，再用小并发池
  /// （[_maxParallelUnits] = 3）一起翻，最后按原下标拼回 —— 长文不再一个单元一个单元
  /// 串行等，速度约 ×3，同时输出顺序、行数、markdown 前缀与原来完全一致。
  Future<String> markdown(String text, TranslateLang target) async {
    _units = 0;
    _degraded = 0;
    _reason = '';
    _channels.clear();
    _myMemoryFails = 0;
    _myMemoryBlocked = false;
    _baiduFails = 0;
    if (text.trim().isEmpty) {
      _report = const TranslateReport();
      return text;
    }

    // 1) 规划：seq 里是 String（原样片段：围栏代码块、换行、空行）或 _UnitJob（待译）。
    final List<Object> seq = <Object>[];
    int cursor = 0;
    for (final RegExpMatch m in _fenceRe.allMatches(text)) {
      if (m.start > cursor) _planProse(text.substring(cursor, m.start), seq);
      seq.add(m.group(0)!);
      cursor = m.end;
    }
    if (cursor < text.length) _planProse(text.substring(cursor), seq);

    // 2) 并发翻译所有待译单元，结果按 job 下标存回。
    final List<int> jobIndex = <int>[];
    for (int i = 0; i < seq.length; i++) {
      if (seq[i] is _UnitJob) jobIndex.add(i);
    }
    final List<String> results = List<String>.filled(jobIndex.length, '');
    int next = 0;
    Future<void> worker() async {
      while (next < jobIndex.length) {
        final int k = next++;
        final _UnitJob job = seq[jobIndex[k]] as _UnitJob;
        results[k] = await _runJob(job, target);
      }
    }

    final int workers = jobIndex.length <= 1 ? 1 : _maxParallelUnits;
    await Future.wait(<Future<void>>[
      for (int w = 0; w < workers; w++) worker(),
    ]);

    // 3) 按原顺序拼回。
    final StringBuffer out = StringBuffer();
    int k = 0;
    for (final Object s in seq) {
      if (s is _UnitJob) {
        out.write(results[k++]);
      } else {
        out.write(s as String);
      }
    }

    _report = TranslateReport(
      units: _units,
      degraded: _degraded,
      channels: _channels.join('+'),
      reason: _reason,
    );
    return out.toString();
  }

  /// 把一段围栏之外的 markdown 规划成「字面片段 + 待译单元」。
  ///
  /// 与旧版 `_prose` 同一套切分规则：空行 / 带前缀行（`#`、`-`、`1.`、`>` …）各自成段，
  /// 连续的普通行合并成一个段落单元（攒到 [maxChunk] 字切一次）。
  static void _planProse(String block, List<Object> seq) {
    final List<String> lines = block.split('\n');
    final List<String> buf = <String>[];
    bool first = true;

    void emit(Object token) {
      if (!first) seq.add('\n');
      first = false;
      seq.add(token);
    }

    void flush() {
      if (buf.isEmpty) return;
      emit(_UnitJob(src: buf.join('\n'), prefix: null));
      buf.clear();
    }

    for (final String line in lines) {
      if (line.trim().isEmpty) {
        flush();
        emit(line);
        continue;
      }
      final String prefix = _prefixOf(line);
      if (prefix.isNotEmpty) {
        flush();
        emit(_UnitJob(src: line.substring(prefix.length), prefix: prefix));
        continue;
      }
      buf.add(line);
      if (buf.join('\n').length >= maxChunk) flush();
    }
    flush();
  }

  /// 翻一个单元并还原 markdown 结构；服务端把多行合并时退回逐行翻。
  Future<String> _runJob(_UnitJob job, TranslateLang target) async {
    if (job.prefix != null) {
      return job.prefix! + (await _unit(job.src, target)).trim();
    }
    final List<String> lines = job.src.split('\n');
    if (lines.length == 1) {
      // 与旧版 flush 的 buf.length == 1 分支等价：_withPrefix 会 trim 掉回落通道
      // 末尾带的换行（MyMemory 按行切块，每个 piece 都带一个 \n）。
      return _withPrefix(job.src, await _unit(job.src, target));
    }
    final String dst = await _unit(job.src, target);
    final List<String> got = dst.split('\n');
    if (got.length == lines.length) {
      final List<String> fixed = <String>[];
      for (int i = 0; i < lines.length; i++) {
        fixed.add(_withPrefix(lines[i], got[i]));
      }
      return fixed.join('\n');
    }
    // 服务端把行合并了：退回逐行，保住列表与段落边界。
    final List<String> out = <String>[];
    for (final String line in lines) {
      out.add(_withPrefix(line, await _unit(line, target)));
    }
    return out.join('\n');
  }

  /// 翻译一个最小单元（无围栏、无跨行结构），带缓存与两级回落。
  Future<String> _unit(String src, TranslateLang target) async {
    final String text = src.trim();
    if (text.isEmpty || !_letterRe.hasMatch(text)) return src;
    final String key = '${target.code}\u0000$text';
    final String? hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit; // 命中即续命：最近用过的排到队尾
      return hit;
    }
    _units++;
    String? result;
    // 百度翻译（用户自填 APP ID / 密钥）：配置了就先走百度，成功就不再碰 Google / MyMemory。
    if (baiduReady && _baiduFails < 2) {
      try {
        result = await _viaBaidu(text, target);
        _baiduFails = 0;
        _channels.add('百度');
      } catch (exc) {
        _baiduFails++;
        _reason = '百度 ${_brief(exc)}';
      }
    }
    if (result != null) {
      final String doneBaidu = result;
      _cache[key] = doneBaidu;
      while (_cache.length > maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
      return doneBaidu;
    }
    bool tryGoogle = _googleFails < 2;
    if (!tryGoogle) {
      // 熔断中：跳过，但攒够 _probeEvery 段探一次，给恢复留个口子。
      tryGoogle = ++_googleSkipped >= _probeEvery;
      if (tryGoogle) _googleSkipped = 0;
    }
    if (tryGoogle) {
      try {
        result = await _viaGoogle(text, target);
        _googleFails = 0;
        _googleSkipped = 0;
        _channels.add('Google');
      } catch (exc) {
        _googleFails++;
        _reason = 'Google ${_brief(exc)}';
      }
    }
    if (result == null) {
      result = await _viaMyMemorySafe(text, target);
      if (result != null) _channels.add('MyMemory');
    }
    if (result == null) {
      // 两条通道都不通：这一段原样留着，让别人翻好的段落照常显示。
      _degraded++;
      return src;
    }
    final String done = result;
    _cache[key] = done;
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    return done;
  }

  /// 异常 → 一句能塞进 SnackBar 的原因。
  static String _brief(Object exc) {
    final String raw = exc is TranslationException
        ? exc.message
        : exc.toString().replaceFirst(RegExp(r'^[A-Za-z]*Exception:\s*'), '');
    final String flat = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.isEmpty) return '不可达';
    // 429 是 MyMemory 免费接口的「今日额度 / 频率」限制，给一句能看懂的话。
    if (flat.contains('429')) return '限流 429（免费额度用尽，稍后再试）';
    return flat.length <= 40 ? flat : '${flat.substring(0, 39)}…';
  }

  /// 百度通用文本翻译：POST 表单，`sign = md5(appId + q + salt + 密钥)`。
  /// 单次 q 上限 6000 字节，这里按 1800 字符切片留足余量。
  Future<String> _viaBaidu(String text, TranslateLang target) async {
    final StringBuffer sb = StringBuffer();
    for (final String piece in _charChunks(text, 1800)) {
      final String core = piece.trimRight();
      if (core.isEmpty) {
        sb.write(piece);
        continue;
      }
      final String salt =
          '${DateTime.now().microsecondsSinceEpoch % 1000000000}';
      final String sign = md5Hex('$_baiduAppId$core$salt$_baiduKey');
      final String body = await _send(
        Uri.parse(_baiduEndpoint),
        <String, String>{
          'q': core,
          'from': 'auto',
          'to': target.baidu,
          'appid': _baiduAppId,
          'salt': salt,
          'sign': sign,
        },
      );
      sb.write(parseBaidu(body));
      sb.write(piece.substring(core.length));
    }
    return sb.toString();
  }

  /// `{"trans_result":[{"src":"…","dst":"…"},…]}` → 按行拼回译文；
  /// `error_code` 非空即失败，转成带解释的 [TranslationException]。
  static String parseBaidu(String body) {
    final Object? data = _decode(body, '百度译文结构不符');
    if (data is! Map) throw const TranslationException('百度译文结构不符');
    final Object? code = data['error_code'];
    final String codeText = code == null ? '' : '$code';
    if (codeText.isNotEmpty && codeText != '0' && codeText != '52000') {
      final Object? msg = data['error_msg'];
      throw TranslationException(
        baiduErrorText(codeText, msg is String ? msg : ''),
      );
    }
    final Object? list = data['trans_result'];
    if (list is! List || list.isEmpty) {
      throw const TranslationException('百度译文缺失');
    }
    final List<String> lines = <String>[];
    for (final Object? item in list) {
      if (item is Map && item['dst'] is String) {
        lines.add((item['dst'] as String).trim());
      }
    }
    final String out = lines.join('\n').trim();
    if (out.isEmpty) throw const TranslationException('百度译文为空');
    return out;
  }

  /// 百度错误码 → 一句能看懂的话（保留原始 code 方便排查）。
  static String baiduErrorText(String code, String rawMsg) {
    const Map<String, String> known = <String, String>{
      '52001': '请求超时，请重试',
      '52002': '百度系统错误，请重试',
      '52003': '未授权用户（检查 APP ID）',
      '54000': '必填参数为空',
      '54001': '签名错误（检查密钥）',
      '54003': '访问频率受限，请稍后再试',
      '54004': '账户余额不足',
      '54005': '长文本请求频繁，请稍后再试',
      '58000': '客户端 IP 非法（检查百度后台 IP 白名单）',
      '58001': '译文语言方向不支持',
      '58002': '服务当前已关闭',
      '90107': '认证未通过或未生效',
    };
    final String hint =
        known[code] ?? (rawMsg.isNotEmpty ? rawMsg : '未知错误');
    return 'API $code $hint';
  }

  Future<String> _viaGoogle(String text, TranslateLang target) async {
    final StringBuffer sb = StringBuffer();
    for (final String piece in _charChunks(text, maxChunk)) {
      final String core = piece.trimRight();
      if (core.isEmpty) {
        sb.write(piece);
        continue;
      }
      // 直连：POST 表单（长文本不受 URL 长度限制）；走中转：GET 整条被包住的 URL。
      final String body = _proxy.isEmpty
          ? await _send(
              _googleUri(core, target),
              <String, String>{
                'client': 'gtx',
                'sl': 'auto',
                'tl': target.google,
                'dt': 't',
                'q': core,
              },
            )
          : await _send(_googleUri(core, target), null);
      sb.write(parseGoogle(body));
      sb.write(piece.substring(core.length));
    }
    return sb.toString();
  }

  /// 直连 Google；配了 [proxy] 就把原始 URL 整条塞到中转后面。
  Uri _googleUri(String core, TranslateLang target) {
    final Uri direct = Uri.parse(_googleEndpoint).replace(
      queryParameters: <String, String>{
        'client': 'gtx',
        'sl': 'auto',
        'tl': target.google,
        'dt': 't',
        'q': core,
      },
    );
    if (_proxy.isEmpty) return direct;
    return Uri.parse('$_proxy${Uri.encodeComponent(direct.toString())}');
  }

  /// MyMemory 的安全包装：每个单元最多试 [_myMemoryBackoffMs].length + 1 次（退避），
  /// 连续 [_myMemoryBreakAt] 个单元失败就熔断本轮剩余单元（额度用尽 / 持续 429 时不空转）。
  static const List<int> _myMemoryBackoffMs = <int>[250, 700, 1500];

  Future<String?> _viaMyMemorySafe(String text, TranslateLang target) async {
    if (_myMemoryFails >= _myMemoryBreakAt || _myMemoryBlocked) return null;
    Object? last;
    for (int attempt = 0; attempt <= _myMemoryBackoffMs.length; attempt++) {
      try {
        final String out = await _viaMyMemory(text, target);
        _myMemoryFails = 0;
        _myMemoryBlocked = false;
        return out;
      } catch (exc) {
        last = exc;
        // 429 = 免费额度用尽 / 被限流：再等也是白等，本轮剩余单元直接走「保留原文」。
        if (_isRateLimited(exc)) {
          _myMemoryBlocked = true;
          break;
        }
      }
      if (attempt < _myMemoryBackoffMs.length) {
        await Future<void>.delayed(
          Duration(milliseconds: _myMemoryBackoffMs[attempt]),
        );
      }
    }
    _myMemoryFails++;
    _reason = 'MyMemory ${_brief(last ?? '失败')}';
    return null;
  }

  /// 是不是 429（免费接口限流 / 每日额度用尽）。
  static bool _isRateLimited(Object exc) {
    return exc is TranslationException && exc.message.contains('429');
  }

  /// 相邻两次 MyMemory 请求之间留 [_myMemoryGapMs]，避免并发单元瞬间打爆免费接口（429）。
  Future<void> _paceMyMemory() async {
    final int since = DateTime.now().difference(_lastMyMemoryAt).inMilliseconds;
    if (since >= 0 && since < _myMemoryGapMs) {
      await Future<void>.delayed(Duration(milliseconds: _myMemoryGapMs - since));
    }
    _lastMyMemoryAt = DateTime.now();
  }

  Future<String> _viaMyMemory(String text, TranslateLang target) async {
    final String source = _cjkRe.hasMatch(text) ? 'zh-CN' : 'en';
    final StringBuffer sb = StringBuffer();
    for (final String piece in _byteChunks(text, maxBytes)) {
      final String core = piece.trimRight();
      if (core.trim().isEmpty) {
        sb.write(piece);
        continue;
      }
      final Uri uri =
          Uri.parse(_myMemoryEndpoint).replace(queryParameters: <String, String>{
        'q': core,
        'langpair': '$source|${target.myMemory}',
      });
      await _paceMyMemory();
      final String body = await _send(uri, null);
      sb.write(parseMyMemory(body));
      sb.write(piece.substring(core.length));
    }
    return sb.toString();
  }

  /// `[[["译文","原文",…],…],…]` → 拼接所有分段。
  static String parseGoogle(String body) {
    final Object? data = _decode(body, '译文结构不符');
    if (data is! List || data.isEmpty) {
      throw const TranslationException('译文结构不符');
    }
    final Object? segments = data.first;
    if (segments is! List) throw const TranslationException('译文结构不符');
    final StringBuffer out = StringBuffer();
    for (final Object? seg in segments) {
      if (seg is List && seg.isNotEmpty && seg.first is String) {
        out.write(seg.first as String);
      }
    }
    final String text = out.toString().trim();
    if (text.isEmpty) throw const TranslationException('译文为空');
    return text;
  }

  /// `{"responseData":{"translatedText":…},"responseStatus":200}`
  static String parseMyMemory(String body) {
    final Object? data = _decode(body, '回退译文结构不符');
    if (data is! Map) throw const TranslationException('回退译文结构不符');
    final Object? status = data['responseStatus'];
    if (status is num && status != 200) {
      throw TranslationException('回退服务状态 $status');
    }
    final Object? payload = data['responseData'];
    if (payload is! Map) throw const TranslationException('回退译文结构不符');
    final Object? text = payload['translatedText'];
    if (text is! String) throw const TranslationException('回退译文缺失');
    final String out = text.trim();
    if (out.isEmpty) throw const TranslationException('回退译文为空');
    if (out.toUpperCase().contains('MYMEMORY WARNING')) {
      throw const TranslationException('回退额度用尽');
    }
    return out;
  }

  /// JSON 解析失败统一折成 [TranslationException]：调用方只认这一种。
  static Object? _decode(String body, String message) {
    try {
      return jsonDecode(body);
    } on FormatException {
      throw TranslationException(message);
    }
  }

  /// 行首 markdown 前缀（含缩进）。普通行返回空串。
  static String _prefixOf(String line) {
    final RegExpMatch? m = _prefixRe.firstMatch(line);
    return m == null ? '' : m.group(0)!;
  }

  /// 把 [source] 的前缀补到 [translated] 上，服务端已保留时不重复加。
  static String _withPrefix(String source, String translated) {
    final String prefix = _prefixOf(source);
    final String core = translated.trim();
    if (prefix.isEmpty) return core;
    final String marker = prefix.trim();
    if (marker.isEmpty) return prefix + core;
    final String body =
        core.startsWith(marker) ? core.substring(marker.length).trimLeft() : core;
    return prefix + body;
  }

  /// 按字符数切片，切口优先落在换行，其次标点；拼回即原文（含分隔符）。
  static List<String> _charChunks(String text, int limit) {
    if (text.length <= limit) return <String>[text];
    final List<String> out = <String>[];
    int start = 0;
    while (start < text.length) {
      final int end = start + limit;
      if (end >= text.length) {
        out.add(text.substring(start));
        break;
      }
      final int cut = _cutAt(text, start, end);
      out.add(text.substring(start, cut));
      start = cut;
    }
    return out;
  }

  static int _cutAt(String text, int start, int end) {
    final int floor = start + ((end - start) ~/ 2);
    for (int i = end; i > floor; i--) {
      if (text[i - 1] == '\n') return i;
    }
    for (int i = end; i > floor; i--) {
      if ('。！？；.!?;'.contains(text[i - 1])) return i;
    }
    return end;
  }

  /// 按 UTF-8 字节切片（MyMemory 的硬限制），切口优先落在换行。
  static List<String> _byteChunks(String text, int limit) {
    final List<String> out = <String>[];
    final StringBuffer cur = StringBuffer();
    int bytes = 0;

    void flush() {
      if (cur.isEmpty) return;
      out.add(cur.toString());
      cur.clear();
      bytes = 0;
    }

    for (final String line in text.split('\n')) {
      final String piece = '$line\n';
      final int len = utf8.encode(piece).length;
      if (bytes + len <= limit) {
        cur.write(piece);
        bytes += len;
        continue;
      }
      flush();
      if (len <= limit) {
        cur.write(piece);
        bytes = len;
        continue;
      }
      // 单行就超限：按最坏 4 字节/字符硬切。
      final int step = (limit ~/ 4).clamp(1, limit);
      for (int start = 0; start < line.length; start += step) {
        final int end = start + step < line.length ? start + step : line.length;
        cur.write(line.substring(start, end));
        if (end < line.length) flush();
      }
      cur.write('\n');
      bytes = 1;
    }
    flush();
    return out;
  }

  static Future<String> _post(Uri uri, Map<String, String>? form) async {
    final HttpClient client = HttpClient()
      ..connectionTimeout = hopTimeout
      ..userAgent = _userAgent;
    try {
      final HttpClientRequest request = form == null
          ? await client.getUrl(uri).timeout(hopTimeout)
          : await client.postUrl(uri).timeout(hopTimeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (form != null) {
        request.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
          charset: 'utf-8',
        );
        request.add(utf8.encode(Uri(queryParameters: form).query));
      }
      final HttpClientResponse response =
          await request.close().timeout(hopTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw TranslationException('HTTP ${response.statusCode}');
      }
      return await response.transform(utf8.decoder).join().timeout(hopTimeout);
    } finally {
      client.close(force: true);
    }
  }
}

/// 翻译语言选择 + 翻译执行（单例，照 `Haptics` 的写法）。
///
/// 用单例而不是 InheritedWidget：详情页顶栏、变量回填后的重译、
/// 设置页读数三处都要它，挂作用域会逼着每个测试 harness 也挂一层；
/// 没有 prefs 时退化成纯内存（选语言不落盘，翻译照常）。
class TranslationController extends ChangeNotifier {
  TranslationController() : _translator = Translator();

  /// 注入发送器的测试构造：不碰真网。
  TranslationController.withTranslator(Translator translator)
      : _translator = translator;

  static final TranslationController instance = TranslationController();

  static const String prefsLang = 'prompt_vault.translate.lang';
  static const String prefsCache = 'prompt_vault.translate.cache';
  static const String prefsProxy = 'prompt_vault.translate.proxy';
  static const String prefsGoogleDown = 'prompt_vault.translate.googleDown';
  static const String prefsBaiduAppId = 'prompt_vault.translate.baiduAppId';
  static const String prefsBaiduKey = 'prompt_vault.translate.baiduKey';

  final Translator _translator;
  TranslateLang _lang = kTranslateLangs.first;
  SharedPreferences? _prefs;

  TranslateLang get lang => _lang;

  String get langCode => _lang.code;

  String get autonym => _lang.autonym;

  /// 挂载落盘：读回目标语言与译文缓存。`null` 表示不落盘（测试）。
  Future<void> bind(SharedPreferences? prefs) async {
    _prefs = prefs;
    if (prefs == null) return;
    _lang = translateLangOf(prefs.getString(prefsLang));
    _translator.loadCache(prefs.getString(prefsCache));
    // 上次会话里 Google 已被判死：本次启动直接走回落，不再每篇等两次超时。
    _translator.restore(googleDown: prefs.getBool(prefsGoogleDown) ?? false);
    _translator.proxy = prefs.getString(prefsProxy) ?? '';
    _translator.setBaidu(
      prefs.getString(prefsBaiduAppId) ?? '',
      prefs.getString(prefsBaiduKey) ?? '',
    );
    notifyListeners();
  }

  /// 换目标语言：立即生效并落盘，不等下一次翻译。
  Future<void> select(TranslateLang value) async {
    if (value.code == _lang.code) return;
    _lang = value;
    await _prefs?.setString(prefsLang, value.code);
    notifyListeners();
  }

  /// Google 中转前缀（自建反代；空串 = 直连）。
  String get proxy => _translator.proxy;

  Future<void> setProxy(String value) async {
    _translator.proxy = value;
    final String clean = _translator.proxy;
    if (clean.isEmpty) {
      await _prefs?.remove(prefsProxy);
    } else {
      await _prefs?.setString(prefsProxy, clean);
    }
    notifyListeners();
  }

  /// 百度翻译开放平台：APP ID 与密钥（设置页由用户填写，落盘在本机）。
  String get baiduAppId => _translator.baiduAppId;

  String get baiduKey => _translator.baiduKey;

  /// 百度通道是否已配置（两项都非空）。配置后翻译优先走百度。
  bool get baiduReady => _translator.baiduReady;

  /// 保存百度翻译凭据（空串 = 停用）。只存本机，不写进仓库。
  Future<void> setBaidu(String appId, String key) async {
    _translator.setBaidu(appId, key);
    final String id = _translator.baiduAppId;
    final String secret = _translator.baiduKey;
    if (id.isEmpty) {
      await _prefs?.remove(prefsBaiduAppId);
    } else {
      await _prefs?.setString(prefsBaiduAppId, id);
    }
    if (secret.isEmpty) {
      await _prefs?.remove(prefsBaiduKey);
    } else {
      await _prefs?.setString(prefsBaiduKey, secret);
    }
    notifyListeners();
  }

  /// 上一次翻译的体检结果（详情页据此区分「翻好了」「部分没翻」「全挂」）。
  TranslateReport get lastReport => _translator.lastReport;

  /// Google 当前是否被判为不可用（设置页读数用）。
  bool get googleDown => _translator.googleDown;

  /// 翻一篇正文。
  ///
  /// 只有「一段都没翻成」才抛 [TranslationException]；部分段落失败不抛，
  /// 调用方读 [lastReport] 决定要不要提示用户。
  Future<String> translate(String markdown) async {
    final String out = await _translator.markdown(markdown, _lang);
    final String? cache = _translator.cacheJson;
    if (cache != null) await _prefs?.setString(prefsCache, cache);
    final bool down = _translator.googleDown;
    if (down != (_prefs?.getBool(prefsGoogleDown) ?? false)) {
      await _prefs?.setBool(prefsGoogleDown, down);
    }
    final TranslateReport report = _translator.lastReport;
    if (report.failed) {
      throw TranslationException(
        report.reason.isEmpty ? '翻译通道都不可用' : report.reason,
      );
    }
    return out;
  }

  /// 清空译文缓存（设置页「清除缓存」复用）。
  Future<void> clearCache() async {
    _translator.clearCache();
    await _prefs?.remove(prefsCache);
  }
}

/// 一个待译单元：要么是带 markdown 前缀的单行（[prefix] 非空），要么是一段合并后的
/// 普通段落（[prefix] 为空，[src] 可含多行）。
class _UnitJob {
  const _UnitJob({required this.src, required this.prefix});

  final String src;
  final String? prefix;
}
