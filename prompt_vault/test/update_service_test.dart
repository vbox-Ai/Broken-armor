import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:prompt_vault/core/update/update_models.dart';
import 'package:prompt_vault/core/update/update_service.dart';

void unawaitedClose(HttpResponse res) {
  res.close().then<void>((_) {}, onError: (Object _) {});
}

void main() {
  group('formatBytes', () {
    test('零与负数返回空串，界面据此隐藏大小', () {
      expect(formatBytes(0), '');
      expect(formatBytes(-1), '');
    });

    test('按 1024 进位并控制小数位', () {
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(12345678), '11.8 MB');
      expect(formatBytes(150 * 1024 * 1024), '150 MB');
    });
  });

  group('plainReleaseNotes', () {
    test('去掉反引号，列表符换成中点', () {
      const String raw = '- 自动构建，产物：`*.apk`（安装包）、`*.aab`（商店包）\n'
          '- `*.ipa` 没有 Apple 证书签名，装真机前先自签：';
      expect(
        plainReleaseNotes(raw),
        '· 自动构建，产物：*.apk（安装包）、*.aab（商店包）\n'
        '· *.ipa 没有 Apple 证书签名，装真机前先自签：',
      );
    });

    test('丢掉围栏代码块与表格行，连续空行压成一行', () {
      const String raw =
          '# 标题\n\n\n```\ncode\n```\n| a | b |\n\n正文 **加粗** 结束';
      expect(plainReleaseNotes(raw), '标题\n\n正文 加粗 结束');
    });

    test('空正文返回空串，界面据此隐藏整块', () {
      expect(plainReleaseNotes('   '), '');
      expect(plainReleaseNotes(''), '');
    });
  });

  group('UpdateInfo.tag 解析', () {
    test('splitTag 剥掉 v 前缀并拆出 build', () {
      expect(UpdateInfo.splitTag('v1.3.1+48'), ('1.3.1', 48));
      expect(UpdateInfo.splitTag('1.4.0'), ('1.4.0', 0));
      expect(UpdateInfo.splitTag('v2.0.0+abc'), ('2.0.0', 0));
    });

    test('compareVersions 按数值比较而非字典序', () {
      expect(UpdateInfo.compareVersions('1.10.2', '1.9.9'), greaterThan(0));
      expect(UpdateInfo.compareVersions('1.3.0', '1.3.0'), 0);
      expect(UpdateInfo.compareVersions('1.3', '1.3.0'), 0);
      expect(UpdateInfo.compareVersions('1.2.9', '1.3.0'), lessThan(0));
    });

    test('fromApi 从 release 响应里取 apk / ipa / 说明 / 大小', () {
      final UpdateInfo? info = UpdateInfo.fromApi(<String, dynamic>{
        'tag_name': 'v1.3.1+48',
        'body': '修复若干问题',
        'html_url': 'https://github.com/vbox-Ai/Broken-armor/releases/tag/v1.3.1',
        'assets': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'app-release.apk',
            'browser_download_url': 'https://example.invalid/app-release.apk',
            'size': 12345678,
          },
          <String, dynamic>{
            'name': 'app-release.ipa',
            'browser_download_url': 'https://example.invalid/app-release.ipa',
            'size': 9000000,
          },
        ],
      });

      expect(info, isNotNull);
      expect(info!.version, '1.3.1');
      expect(info.build, 48);
      expect(info.tag, 'v1.3.1+48');
      expect(info.label, '1.3.1 (build 48)');
      expect(info.apkUrl, 'https://example.invalid/app-release.apk');
      expect(info.apkBytes, 12345678);
      expect(info.sizeText, '11.8 MB');
      expect(info.ipaUrl, 'https://example.invalid/app-release.ipa');
      expect(info.notes, '修复若干问题');
      expect(info.releaseUrl, contains('releases/tag/v1.3.1'));
    });

    test('fromApi 缺 tag_name 返回 null；没挂 apk 时 apkUrl 为空串', () {
      expect(UpdateInfo.fromApi(<String, dynamic>{'body': 'x'}), isNull);
      expect(UpdateInfo.fromApi(<String, dynamic>{'tag_name': ''}), isNull);

      final UpdateInfo? bare = UpdateInfo.fromApi(<String, dynamic>{
        'tag_name': 'v1.4.0+1',
      });
      expect(bare, isNotNull);
      expect(bare!.apkUrl, '');
      expect(bare.apkBytes, 0);
      expect(bare.sizeText, '');
      expect(bare.ipaUrl, '');
      expect(bare.notes, '');
    });

    test('isNewerThan 覆盖版本号、build 与旧版三种关系', () {
      const UpdateInfo remote = UpdateInfo(
        version: '1.3.1',
        build: 48,
        tag: 'v1.3.1+48',
        notes: '',
        apkUrl: '',
        apkBytes: 0,
        ipaUrl: '',
        releaseUrl: '',
      );
      expect(remote.isNewerThan('1.3.0', 46), isTrue); // 版本号更高
      expect(remote.isNewerThan('1.3.1', 47), isTrue); // 版本号相同 build 更高
      expect(remote.isNewerThan('1.3.1', 48), isFalse); // 完全相同
      expect(remote.isNewerThan('1.3.1', 50), isFalse); // build 更旧
      expect(remote.isNewerThan('1.4.0', 1), isFalse); // 远端更旧
    });
  });

  group('线路与测速模型', () {
    test('kRoutes 固定 5 条：直连 + 4 个加速前缀', () {
      expect(kRoutes.length, 5);
      expect(kRoutes.first.$1, 'direct');
      expect(kRoutes.first.$3, '');
      expect(kRoutes.skip(1).every((r) => r.$3.startsWith('https://')), isTrue);
    });

    test('RouteProbe.urlFor 直连原样、代理拼前缀', () {
      const RouteProbe direct = RouteProbe(
        key: 'direct',
        label: '直连',
        prefix: '',
        millis: 120,
        bytes: 65536,
      );
      const RouteProbe proxy = RouteProbe(
        key: 'ghfast',
        label: 'ghfast.top',
        prefix: 'https://ghfast.top/',
        millis: 80,
        bytes: 65536,
      );
      const String raw = 'https://github.com/vbox-Ai/Broken-armor/releases/download/v1.3.1/app.apk';
      expect(direct.urlFor(raw), raw);
      expect(proxy.urlFor(raw), 'https://ghfast.top/$raw');
      expect(direct.ok, isTrue);
      expect(direct.latencyText, '120 ms');
      expect(direct.shortLabel, '直连');
      expect(proxy.shortLabel, 'ghfast.top');
    });

    test('RouteProbe.failed 标记超时且不可用', () {
      const RouteProbe bad = RouteProbe.failed(
        key: 'ghproxy',
        label: 'gh-proxy.com',
        prefix: 'https://gh-proxy.com/',
      );
      expect(bad.ok, isFalse);
      expect(bad.millis, -1);
      expect(bad.bytes, 0);
      expect(bad.latencyText, '超时');
    });
  });

  group('DownloadProgress 快照', () {
    test('进行中：比例、大小行与速率行', () {
      const DownloadProgress p = DownloadProgress(
        received: 3355443,
        total: 12345678,
        rate: 1992294,
        label: 'ghfast.top',
      );
      expect(p.failed, isFalse);
      expect(p.done, isFalse);
      expect(p.value, closeTo(0.272, 0.001));
      expect(p.sizeLine, '3.2 MB / 11.8 MB');
      expect(p.rateLine, '1.9 MB/s');
    });

    test('总量未知时 value 为 null，只显示已收字节', () {
      const DownloadProgress p = DownloadProgress(
        received: 1024,
        total: 0,
        rate: 0,
        label: '直连',
      );
      expect(p.value, isNull);
      expect(p.sizeLine, '1.0 KB');
      expect(p.rateLine, '');
    });

    test('failed 构造：error 非空、比例归零', () {
      const DownloadProgress p = DownloadProgress.failed('连接被重置', label: '直连');
      expect(p.failed, isTrue);
      expect(p.error, '连接被重置');
      expect(p.label, '直连');
      expect(p.value, isNull);
      expect(p.done, isFalse);
      expect(p.filePath, '');
    });
  });

  group('断点续传 download', () {
    const RouteProbe direct = RouteProbe(
      key: 'direct',
      label: '直连',
      prefix: '',
      millis: 10,
      bytes: 64,
    );

    File partFile(String version, int build) => File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}prompt-vault-$version+$build.apk');

    List<int> payload(int size) {
      final List<int> out = List<int>.filled(size, 0);
      out[0] = 0x50; // 'P'
      out[1] = 0x4B; // 'K'
      for (int i = 2; i < size; i++) {
        out[i] = (i * 31 + 7) & 0xFF;
      }
      return out;
    }

    UpdateInfo infoFor(String version, int build, int bytes, String url) => UpdateInfo(
          version: version,
          build: build,
          tag: 'v$version+$build',
          notes: '',
          apkUrl: url,
          apkBytes: bytes,
          ipaUrl: '',
          releaseUrl: '',
        );

    test('已有半包时发 Range、收 206 追加写入并完成', () async {
      final List<int> data = payload(20000);
      const String version = '9.9.1';
      const int build = 91001;
      final File file = partFile(version, build);
      await file.writeAsBytes(data.sublist(0, 7000), flush: true);
      addTearDown(() async {
        if (await file.exists()) await file.delete();
      });

      final List<String?> ranges = <String?>[];
      final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) {
        final String? range = req.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        if (range != null && range.startsWith('bytes=')) {
          final int start = int.parse(range.substring(6).split('-').first);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${data.length - 1}/${data.length}',
          );
          req.response.add(data.sublist(start));
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.add(data);
        }
        unawaitedClose(req.response);
      });

      final UpdateInfo info = infoFor(
        version,
        build,
        data.length,
        'http://${InternetAddress.loopbackIPv4.address}:${server.port}/app.apk',
      );
      final List<DownloadProgress> events =
          await UpdateService(timeout: const Duration(seconds: 5)).download(info, direct).toList();

      expect(ranges.first, 'bytes=7000-');
      expect(events.first.received, 7000, reason: '第一张快照就应带上已续传的字节');
      expect(events.last.done, isTrue);
      expect(events.last.failed, isFalse);
      expect(events.last.received, data.length);
      expect(events.last.filePath, file.path);
      expect(await file.readAsBytes(), data);
    });

    test('线路不认 Range 回 200 时从头重写，不把整包拼在半包后面', () async {
      final List<int> data = payload(12000);
      const String version = '9.9.2';
      const int build = 91002;
      final File file = partFile(version, build);
      await file.writeAsBytes(data.sublist(0, 5000), flush: true);
      addTearDown(() async {
        if (await file.exists()) await file.delete();
      });

      final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) {
        // 故意忽略 Range，回 200 + 整包
        req.response.statusCode = HttpStatus.ok;
        req.response.add(data);
        unawaitedClose(req.response);
      });

      final UpdateInfo info = infoFor(
        version,
        build,
        data.length,
        'http://${InternetAddress.loopbackIPv4.address}:${server.port}/app.apk',
      );
      final List<DownloadProgress> events =
          await UpdateService(timeout: const Duration(seconds: 5)).download(info, direct).toList();

      expect(events.last.done, isTrue);
      expect(events.last.received, data.length);
      expect(await file.length(), data.length);
      expect(await file.readAsBytes(), data);
    });

    test('线路回 HTML 错误页时判失败并清掉垃圾文件', () async {
      final List<int> html = utf8.encode('<html>502 Bad Gateway</html>');
      const String version = '9.9.3';
      const int build = 91003;
      final File file = partFile(version, build);
      addTearDown(() async {
        if (await file.exists()) await file.delete();
      });

      final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) {
        req.response.statusCode = HttpStatus.ok;
        req.response.add(html);
        unawaitedClose(req.response);
      });

      final UpdateInfo info = infoFor(
        version,
        build,
        html.length,
        'http://${InternetAddress.loopbackIPv4.address}:${server.port}/app.apk',
      );
      final List<DownloadProgress> events =
          await UpdateService(timeout: const Duration(seconds: 5)).download(info, direct).toList();

      expect(events.last.failed, isTrue);
      expect(events.last.done, isFalse);
      expect(await file.exists(), isFalse);
    });

    test('连接提前断开：保留已收字节并报失败，partialBytes 能读到半包', () async {
      final List<int> data = payload(30000);
      const String version = '9.9.4';
      const int build = 91004;
      final File file = partFile(version, build);
      addTearDown(() async {
        if (await file.exists()) await file.delete();
      });

      final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        // 走 chunked（不声明 contentLength）：总长由 info.apkBytes 给出；只发前 8000 字节就正常结束
        // ——对客户端来说就是「连接提前断开，包不完整」。
        req.response.statusCode = HttpStatus.ok;
        req.response.add(data.sublist(0, 8000)); // 只发一小段
        await req.response.flush();
        await req.response.close();
      });

      final UpdateInfo info = infoFor(
        version,
        build,
        data.length,
        'http://${InternetAddress.loopbackIPv4.address}:${server.port}/app.apk',
      );
      final UpdateService service = UpdateService(timeout: const Duration(seconds: 5));
      final List<DownloadProgress> events = await service.download(info, direct).toList();

      expect(events.last.failed, isTrue);
      expect(events.last.done, isFalse);
      expect(await file.exists(), isTrue);
      final int len = await file.length();
      expect(len, greaterThan(0));
      expect(len, lessThan(data.length));
      expect(await service.partialBytes(info), len);
    });

    test('本地已是完整包（且是 zip）时直接报完成，不发请求', () async {
      final List<int> data = payload(2048);
      const String version = '9.9.5';
      const int build = 91005;
      final File file = partFile(version, build);
      await file.writeAsBytes(data, flush: true);
      addTearDown(() async {
        if (await file.exists()) await file.delete();
      });
      final UpdateInfo info = infoFor(version, build, data.length, 'http://127.0.0.1:1/never.apk');
      final List<DownloadProgress> events =
          await UpdateService(timeout: const Duration(milliseconds: 400)).download(info, direct).toList();
      expect(events.single.done, isTrue);
      expect(events.single.filePath, file.path);
      expect(events.single.received, data.length);
    });
  });
}
