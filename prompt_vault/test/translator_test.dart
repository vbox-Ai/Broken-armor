import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:prompt_vault/core/translate/translator.dart';
import 'package:prompt_vault/core/translate/md5.dart';

/// 假发送器：POST 走 Google 应答，GET 走 MyMemory 应答，并记录每次请求。
class _Fake {
  final List<String> posts = <String>[];
  final List<String> gets = <String>[];
  bool failGoogle = false;

  /// 送进 Google 的次数（含失败的那几次），用来验熔断有没有生效。
  int googleAttempts = 0;

  Future<String> send(Uri uri, Map<String, String>? form) async {
    if (form != null) {
      googleAttempts++;
      if (failGoogle) throw const TranslationException('google down');
      final String q = form['q']!;
      posts.add(q);
      return jsonEncode(<Object>[
        <Object>[
          <Object>['T:$q', q],
        ],
      ]);
    }
    final String q = uri.queryParameters['q']!;
    gets.add(q);
    return jsonEncode(<String, Object>{
      'responseData': <String, Object>{'translatedText': 'M:$q'},
      'responseStatus': 200,
    });
  }
}

void main() {
  group('parseGoogle', () {
    test('拼接全部分段', () {
      expect(Translator.parseGoogle('[[["你好","hello",null]],null,"en"]'), '你好');
      expect(
        Translator.parseGoogle('[[["你好","hello"],["世界","world"]],null,"en"]'),
        '你好世界',
      );
    });

    test('坏 JSON / 空数组 / 无可用分段都抛 TranslationException', () {
      expect(() => Translator.parseGoogle('not json'), throwsA(isA<TranslationException>()));
      expect(() => Translator.parseGoogle('[]'), throwsA(isA<TranslationException>()));
      expect(() => Translator.parseGoogle('[[]]'), throwsA(isA<TranslationException>()));
      expect(
        () => Translator.parseGoogle('[[[null,null]]]'),
        throwsA(isA<TranslationException>()),
      );
    });
  });

  group('parseMyMemory', () {
    test('取 responseData.translatedText', () {
      expect(
        Translator.parseMyMemory(
          '{"responseData":{"translatedText":"你好"},"responseStatus":200}',
        ),
        '你好',
      );
    });

    test('非 200 状态与配额警告都抛', () {
      expect(
        () => Translator.parseMyMemory(
          '{"responseData":{"translatedText":"x"},"responseStatus":429}',
        ),
        throwsA(isA<TranslationException>()),
      );
      expect(
        () => Translator.parseMyMemory(
          '{"responseData":{"translatedText":"MYMEMORY WARNING: quota"},"responseStatus":200}',
        ),
        throwsA(isA<TranslationException>()),
      );
    });
  });

  group('Translator.markdown', () {
    test('围栏代码块一字不改，也不送去翻译', () async {
      final _Fake fake = _Fake();
      final Translator tr = Translator(send: fake.send);
      const String src = '前言\n```\nvoid main() {}\nfinal x = 1;\n```\n后记';
      final String out = await tr.markdown(src, kTranslateLangs[1]);
      expect(out.contains('```\nvoid main() {}\nfinal x = 1;\n```'), isTrue);
      expect(fake.posts.any((String q) => q.contains('void main')), isFalse);
      expect(fake.posts.any((String q) => q.contains('final x')), isFalse);
      expect(out.contains('T:前言'), isTrue);
      expect(out.contains('T:后记'), isTrue);
    });

    test('标题与列表前缀保留，空行数量不变', () async {
      final _Fake fake = _Fake();
      final Translator tr = Translator(send: fake.send);
      final String out = await tr.markdown(
        '## 标题\n\n- 甲\n- 乙',
        kTranslateLangs[2],
      );
      expect(out.split('\n'), <String>['## T:标题', '', '- T:甲', '- T:乙']);
      expect(out.split('\n').where((String l) => l.isEmpty).length, 1);
    });

    test('无字母的片段原样返回，不打网络', () async {
      final _Fake fake = _Fake();
      final Translator tr = Translator(send: fake.send);
      expect(await tr.markdown('1234 5678', kTranslateLangs[3]), '1234 5678');
      expect(fake.posts, isEmpty);
      expect(fake.gets, isEmpty);
    });
  });

  group('两级回落与缓存', () {
    test('Google 失败自动走 MyMemory', () async {
      final _Fake fake = _Fake()..failGoogle = true;
      final Translator tr = Translator(send: fake.send);
      expect(await tr.markdown('你好', kTranslateLangs[0]), 'M:你好');
      expect(fake.gets, <String>['你好']);
    });

    test('连失两次后熔断，不再每段等超时；满 25 段再探一次并能恢复', () async {
      final _Fake fake = _Fake()..failGoogle = true;
      final Translator tr = Translator(send: fake.send);
      final TranslateLang ja = kTranslateLangs[3];

      // 前两段各探一次 Google，之后就直接走 MyMemory。
      for (int i = 0; i < 3; i++) {
        expect(await tr.markdown('段$i', ja), 'M:段$i');
      }
      expect(fake.googleAttempts, 2);
      expect(fake.gets, <String>['段0', '段1', '段2']);

      // 再翻 23 段：熔断期内一次都不碰 Google（含已跳过的第 3 段共 24 次）。
      for (int i = 3; i < 26; i++) {
        await tr.markdown('段$i', ja);
      }
      expect(fake.googleAttempts, 2);

      // 跳过满 25 段时补探一次；网络通了就自动解除熔断。
      fake.failGoogle = false;
      expect(await tr.markdown('探针', ja), 'T:探针');
      expect(fake.googleAttempts, 3);
      expect(await tr.markdown('恢复后', ja), 'T:恢复后');
      expect(fake.googleAttempts, 4);
    });

    test('同一段翻两次只请求一次', () async {
      final _Fake fake = _Fake();
      final Translator tr = Translator(send: fake.send);
      final TranslateLang ja = kTranslateLangs[3];
      expect(await tr.markdown('缓存命中', ja), 'T:缓存命中');
      expect(await tr.markdown('缓存命中', ja), 'T:缓存命中');
      expect(fake.posts.length, 1);
    });

    test('缓存可落盘再读回', () async {
      final _Fake fake = _Fake();
      final Translator first = Translator(send: fake.send);
      await first.markdown('落盘', kTranslateLangs[4]);
      final String? json = first.cacheJson;
      expect(json, isNotNull);

      final _Fake other = _Fake();
      final Translator second = Translator(send: other.send)..loadCache(json);
      expect(await second.markdown('落盘', kTranslateLangs[4]), 'T:落盘');
      expect(other.posts, isEmpty);

      second.clearCache();
      expect(second.cacheJson, isNull);
    });
  });

  group('v1.9 部分失败与中转', () {
    test('两条通道都挂：保留原文，report 记 degraded 而不是整篇崩', () async {
      Future<String> dead(Uri uri, Map<String, String>? form) async {
        throw const TranslationException('down');
      }

      final Translator tr = Translator(send: dead);
      const String src = '第一段\n\n第二段';
      final String out = await tr.markdown(src, kTranslateLangs[0]);
      expect(out, src);
      expect(tr.lastReport.units, 2);
      expect(tr.lastReport.degraded, 2);
      expect(tr.lastReport.failed, isTrue);
      expect(tr.lastReport.reason, isNotEmpty);
    });

    test('一段成功一段失败：partial，成功的段落照样出译文', () async {
      Future<String> half(Uri uri, Map<String, String>? form) async {
        final String q = form != null
            ? form['q']!
            : (uri.queryParameters['q'] ?? '');
        if (q.contains('炸')) throw const TranslationException('down');
        return form != null
            ? jsonEncode(<Object>[
                <Object>[
                  <Object>['T:$q', q],
                ],
              ])
            : jsonEncode(<String, Object>{
                'responseData': <String, Object>{'translatedText': 'M:$q'},
                'responseStatus': 200,
              });
      }

      final Translator tr = Translator(send: half);
      final String out = await tr.markdown('好段落\n\n炸段落', kTranslateLangs[0]);
      expect(out.contains('T:好段落'), isTrue);
      expect(out.contains('炸段落'), isTrue);
      expect(tr.lastReport.partial, isTrue);
      expect(tr.lastReport.degraded, 1);
      expect(tr.lastReport.channels, contains('Google'));
    });

    test('配了中转前缀：Google 改走 GET，路径里塞被包住的原始 URL', () async {
      final List<Uri> seen = <Uri>[];
      Future<String> relay(Uri uri, Map<String, String>? form) async {
        seen.add(uri);
        return '[[["好","ok",null]],null,"en"]';
      }

      final Translator tr =
          Translator(proxy: 'https://relay.example/go?u=', send: relay);
      expect(tr.proxy, 'https://relay.example/go?u=');
      expect(await tr.markdown('ok', kTranslateLangs[0]), '好');
      expect(seen, hasLength(1));
      final String full = seen.single.toString();
      expect(full, startsWith('https://relay.example/go?u='));
      final String wrapped = Uri.decodeComponent(
        full.substring('https://relay.example/go?u='.length),
      );
      expect(wrapped, contains('translate.googleapis.com'));
      expect(wrapped, contains('tl=zh-CN'));
    });

    test('restore(googleDown: true) 直接跳过 Google，只打回落通道', () async {
      final _Fake fake = _Fake();
      final Translator tr = Translator(send: fake.send)..restore(googleDown: true);
      expect(tr.googleDown, isTrue);
      expect(await tr.markdown('熔断', kTranslateLangs[0]), 'M:熔断');
      expect(fake.googleAttempts, 0);
      expect(fake.gets, <String>['熔断']);
    });
  });

  group('语言表', () {
    test('12 档、首项简体中文、含葡语', () {
      expect(kTranslateLangs.length, 12);
      expect(kTranslateLangs.first.code, 'zh-Hans');
      expect(kTranslateLangs.first.google, 'zh-CN');
      expect(kTranslateLangs.any((TranslateLang l) => l.code == 'pt'), isTrue);
    });

    test('未知语言码回落首项', () {
      expect(translateLangOf('xx').code, 'zh-Hans');
      expect(translateLangOf(null).code, 'zh-Hans');
      expect(translateLangOf('ja').code, 'ja');
    });
  });

  group('TranslationController', () {
    test('select 通知监听者，translate 走注入的发送器', () async {
      final _Fake fake = _Fake();
      final TranslationController ctrl =
          TranslationController.withTranslator(Translator(send: fake.send));
      await ctrl.bind(null);
      int notified = 0;
      ctrl.addListener(() => notified++);

      await ctrl.select(kTranslateLangs[3]);
      expect(ctrl.langCode, 'ja');
      expect(ctrl.autonym, '日本語');
      expect(notified, greaterThan(0));

      expect(await ctrl.translate('控制器'), 'T:控制器');
    });
  });

  group('百度翻译 API', () {
    test('md5Hex 对上标准向量与百度文档示例签名', () {
      expect(md5Hex(''), 'd41d8cd98f00b204e9800998ecf8427e');
      expect(md5Hex('abc'), '900150983cd24fb0d6963f7d28e17f72');
      expect(
        md5Hex('The quick brown fox jumps over the lazy dog'),
        '9e107d9d372bb6826bd81d3542a419d6',
      );
      // 百度开放平台文档示例：appid=2015063000000001 q=apple salt=1435660288 key=12345678
      expect(
        md5Hex('2015063000000001apple143566028812345678'),
        'f89f9594663708c1605f3d736d01d2d4',
      );
    });

    test('parseBaidu 按行拼 dashed 译文；错误码转成可读原因', () {
      expect(
        Translator.parseBaidu(
          '{"from":"en","to":"zh","trans_result":[{"src":"a","dst":"甲"},{"src":"b","dst":"乙"}]}',
        ),
        '甲\n乙',
      );
      try {
        Translator.parseBaidu('{"error_code":"54001","error_msg":"Invalid Sign"}');
        fail('应当抛 TranslationException');
      } on TranslationException catch (e) {
        expect(e.message, contains('54001'));
        expect(e.message, contains('签名错误'));
      }
      expect(() => Translator.parseBaidu('not json'), throwsA(isA<TranslationException>()));
      expect(() => Translator.parseBaidu('{}'), throwsA(isA<TranslationException>()));
    });

    test('填了 APP ID / 密钥后优先走百度，签名与参数正确', () async {
      final List<Map<String, String>> forms = <Map<String, String>>[];
      Future<String> send(Uri uri, Map<String, String>? form) async {
        expect(uri.toString(), contains('fanyi-api.baidu.com'));
        forms.add(form!);
        final String q = form['q']!;
        return jsonEncode(<String, Object>{
          'from': 'auto',
          'to': form['to']!,
          'trans_result': <Object>[
            <String, String>{'src': q, 'dst': 'BAIDU:$q'},
          ],
        });
      }

      final Translator tr = Translator(send: send)
        ..setBaidu('test-appid', 'test-key');
      expect(tr.baiduReady, isTrue);
      final String out = await tr.markdown('hello', kTranslateLangs[0]);
      expect(out, 'BAIDU:hello');
      expect(tr.lastReport.channels, '百度');
      final Map<String, String> form = forms.single;
      expect(form['appid'], 'test-appid');
      expect(form['q'], 'hello');
      expect(form['from'], 'auto');
      expect(form['to'], 'zh');
      expect(form['sign'], md5Hex('test-appid' + form['q']! + form['salt']! + 'test-key'));
    });

    test('百度报错自动回落 Google；未配置不碰百度', () async {
      final List<String> hits = <String>[];
      Future<String> send(Uri uri, Map<String, String>? form) async {
        final bool baidu = uri.toString().contains('fanyi-api.baidu.com');
        hits.add(baidu ? 'baidu' : 'google');
        if (baidu) {
          return '{"error_code":"54001","error_msg":"Invalid Sign"}';
        }
        final String q = form!['q']!;
        return jsonEncode(<Object>[
          <Object>[
            <Object>['T:$q', q],
          ],
        ]);
      }

      final Translator tr = Translator(send: send)..setBaidu('id', 'bad-key');
      expect(await tr.markdown('hello', kTranslateLangs[0]), 'T:hello');
      expect(hits, <String>['baidu', 'google']);
      expect(tr.lastReport.channels, 'Google');
      expect(tr.lastReport.reason, contains('百度'));
      expect(tr.lastReport.reason, contains('54001'));

      hits.clear();
      final Translator plain = Translator(send: send);
      expect(plain.baiduReady, isFalse);
      expect(await plain.markdown('world', kTranslateLangs[0]), 'T:world');
      expect(hits, <String>['google']);
    });
  });
}
