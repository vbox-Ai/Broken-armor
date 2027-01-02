import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_version.dart';
import 'update_models.dart';

/// 4 个 GitHub 加速前缀 + 直连（需求 #11 指定这一组）。
/// 顺序即界面默认顺序；真正用哪条由测速结果决定。
const List<(String, String, String)> kRoutes = <(String, String, String)>[
  ('direct', '直连', ''),
  ('ghfast', 'ghfast.top', 'https://ghfast.top/'),
  ('ghproxy', 'gh-proxy.com', 'https://gh-proxy.com/'),
  ('ghproxyorg', 'gh-proxy.org', 'https://gh-proxy.org/'),
  ('ghproxynet', 'ghproxy.net', 'https://ghproxy.net/'),
];

/// 更新链路唯一的 IO 入口：查 latest、并发测速、带进度下载。
///
/// 全程 `dart:io` 直连，不引 http/dio，保证零新增依赖。
class UpdateService {
  UpdateService({this.timeout = const Duration(seconds: 6)});

  /// 单次请求（含响应体）的总超时。
  final Duration timeout;

  /// 单条线路测速预算：超过就当超时，界面显示「超时」。
  static const Duration probeTimeout = Duration(milliseconds: 3500);

  /// 测速只读首 64 KB，够判断连通性与首字节延迟。
  static const int probeWindow = 64 * 1024;

  static const String userAgent = 'prompt-vault-updater/1.0';

  HttpClient _open() => HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = userAgent;

  /// 取 latest release；网络、解析任何一步失败都返回 null（调用方静默）。
  Future<UpdateInfo?> fetchLatest() async {
    final HttpClient client = _open();
    try {
      final HttpClientRequest req =
          await client.getUrl(Uri.parse(kUpdateApiUrl)).timeout(timeout);
      req.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set(HttpHeaders.userAgentHeader, userAgent);
      final HttpClientResponse resp = await req.close().timeout(timeout);
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        return null;
      }
      final String body =
          await resp.transform(utf8.decoder).join().timeout(timeout);
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      return UpdateInfo.fromApi(decoded);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 5 路并发测速；成功的按时延升序，失败的沉底（按 key 稳定排序）。
  Future<List<RouteProbe>> probeRoutes(String apkUrl) async {
    if (apkUrl.isEmpty) return const <RouteProbe>[];
    final List<RouteProbe> probes = await Future.wait<RouteProbe>(
      <Future<RouteProbe>>[
        for (final (String key, String label, String prefix) in kRoutes)
          _probe(key: key, label: label, prefix: prefix, apkUrl: apkUrl),
      ],
    );
    probes.sort((RouteProbe a, RouteProbe b) {
      if (a.ok != b.ok) return a.ok ? -1 : 1;
      if (!a.ok) return a.key.compareTo(b.key);
      return a.millis.compareTo(b.millis);
    });
    return probes;
  }

  Future<RouteProbe> _probe({
    required String key,
    required String label,
    required String prefix,
    required String apkUrl,
  }) async {
    final String url = prefix.isEmpty ? apkUrl : '$prefix$apkUrl';
    final HttpClient client = _open();
    final Stopwatch watch = Stopwatch()..start();
    try {
      final HttpClientRequest req =
          await client.getUrl(Uri.parse(url)).timeout(probeTimeout);
      req.headers
        ..set(HttpHeaders.userAgentHeader, userAgent)
        ..set(HttpHeaders.rangeHeader, 'bytes=0-${probeWindow - 1}');
      final HttpClientResponse resp = await req.close().timeout(probeTimeout);
      if (resp.statusCode >= HttpStatus.badRequest) {
        await resp.drain<void>();
        return RouteProbe.failed(key: key, label: label, prefix: prefix);
      }
      final int bytes = await _readHead(resp).timeout(probeTimeout);
      watch.stop();
      if (bytes <= 0) {
        return RouteProbe.failed(key: key, label: label, prefix: prefix);
      }
      return RouteProbe(
        key: key,
        label: label,
        prefix: prefix,
        millis: watch.elapsedMilliseconds,
        bytes: bytes,
      );
    } catch (_) {
      return RouteProbe.failed(key: key, label: label, prefix: prefix);
    } finally {
      // 只测首段，剩余响应不留在连接池里
      client.close(force: true);
    }
  }

  /// 读到 cap 或流结束，返回实际字节数。
  Future<int> _readHead(HttpClientResponse resp) async {
    int got = 0;
    await for (final List<int> chunk in resp) {
      got += chunk.length;
      if (got >= probeWindow) break;
    }
    return got;
  }

  /// 临时目录里同版本安装包已落盘的字节数（供界面显示「继续下载（已 X）」）。
  ///
  /// 文件不存在、空文件、或者已经完整（>= 发布 API 给的大小）都返回 0。
  Future<int> partialBytes(UpdateInfo info) async {
    if (info.apkUrl.isEmpty) return 0;
    try {
      final File file = File(_tempPath(info));
      if (!await file.exists()) return 0;
      final int size = await file.length();
      if (size <= 0) return 0;
      final int expected = info.apkBytes;
      if (expected > 0 && size >= expected) return 0;
      return size;
    } catch (_) {
      return 0;
    }
  }

  /// 边下边报进度，落盘到系统临时目录；成功时最后一张快照带 `filePath`。
  ///
  /// 断点续传：同一版本复用同一个临时文件，若已有部分字节就发 `Range: bytes=<已有>-`：
  /// - 206：追加写入（FileMode.append），总长取 Content-Range 的 total；
  /// - 200：线路不认 Range（代理把 Range 剥了）→ 丢弃已有字节从头写，避免整包拼在半截后面；
  /// - 416：续传位置已失效 → 删掉残缺文件并提示重试；
  /// - 网络中断 / 连接提前关闭：已收到字节留在磁盘上，下次点「继续下载」接着下。
  Stream<DownloadProgress> download(UpdateInfo info, RouteProbe route) async* {
    if (info.apkUrl.isEmpty) {
      yield const DownloadProgress.failed('该版本未提供 Android 安装包');
      return;
    }
    final File file = File(_tempPath(info));
    final int expected = info.apkBytes;
    final String label = route.shortLabel;
    final HttpClient client = _open();
    IOSink? sink;
    int received = 0;
    try {
      int have = 0;
      if (await file.exists()) {
        final int len = await file.length();
        if (len > 0 && expected > 0 && len > expected) {
          // 本地文件比远端还长 → 上次串包了，别续传
          await file.delete();
        } else if (len > 0) {
          have = len;
        }
      }
      if (expected > 0 && have == expected) {
        // 上次已经下完（或更早已经下完）但还没交给安装器：直接报完成
        if (await _hasApkMagic(file)) {
          yield DownloadProgress(
            received: have,
            total: expected,
            rate: 0,
            label: label,
            filePath: file.path,
            done: true,
          );
          return;
        }
        await file.delete();
        have = 0;
      }

      final HttpClientRequest req =
          await client.getUrl(Uri.parse(route.urlFor(info.apkUrl))).timeout(timeout);
      req.headers
        ..set(HttpHeaders.userAgentHeader, userAgent)
        ..set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final HttpClientResponse resp = await req.close().timeout(timeout);

      if (resp.statusCode == HttpStatus.requestedRangeNotSatisfiable && have > 0) {
        await resp.drain<void>();
        await file.delete();
        yield DownloadProgress.failed('续传位置失效，已清除残缺文件，请重新下载', label: label);
        return;
      }
      if (resp.statusCode != HttpStatus.ok && resp.statusCode != HttpStatus.partialContent) {
        await resp.drain<void>();
        yield DownloadProgress.failed('HTTP ${resp.statusCode}', label: label);
        return;
      }

      final bool resume = have > 0 && resp.statusCode == HttpStatus.partialContent;
      int total = expected;
      if (resume) {
        final String range = resp.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        final RegExpMatch? m = RegExp(r'bytes\s+(\d+)-').firstMatch(range);
        if (m != null && int.parse(m.group(1)!) != have) {
          // 服务端给的起点和本地文件长度对不上：不能拼接，删掉重来
          await resp.drain<void>();
          await file.delete();
          yield DownloadProgress.failed('续传偏移不一致，已清除残缺文件，请重新下载', label: label);
          return;
        }
        final int slash = range.lastIndexOf('/');
        if (slash >= 0) {
          final int? len = int.tryParse(range.substring(slash + 1).trim());
          if (len != null && len > 0) total = len;
        }
        if (total <= 0 && resp.contentLength > 0) total = have + resp.contentLength;
      } else if (resp.contentLength > 0) {
        total = resp.contentLength;
      }

      received = resume ? have : 0;
      sink = resume ? file.openWrite(mode: FileMode.append) : file.openWrite();
      if (received > 0) {
        yield DownloadProgress(received: received, total: total, rate: 0, label: label);
      }
      int session = 0;
      int lastEmit = 0;
      final Stopwatch watch = Stopwatch()..start();
      await for (final List<int> chunk in resp) {
        sink.add(chunk);
        received += chunk.length;
        session += chunk.length;
        final int ms = watch.elapsedMilliseconds;
        if (ms - lastEmit >= 140) {
          lastEmit = ms;
          yield DownloadProgress(
            received: received,
            total: total,
            rate: _rate(session, ms),
            label: label,
          );
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (total > 0 && received < total) {
        // 对端提前关连接（EOF 了但包不完整）：留着已收字节，下次续传
        yield DownloadProgress.failed(
          '连接提前断开（已保存 ${formatBytes(received)} / ${formatBytes(total)}，可继续下载）',
          label: label,
        );
        return;
      }
      if (!await _hasApkMagic(file)) {
        // 线路回了一个 200 的 HTML 错误页 / 代理异常页：不是 zip(apk)，清掉免得垃圾被当成半包续传
        await file.delete();
        yield DownloadProgress.failed('线路返回的不是有效安装包（已清除），请切换线路重试', label: label);
        return;
      }
      yield DownloadProgress(
        received: received,
        total: total,
        rate: _rate(session, watch.elapsedMilliseconds),
        label: label,
        filePath: file.path,
        done: true,
      );
    } catch (error) {
      final IOSink? pending = sink;
      sink = null;
      if (pending != null) {
        try {
          await pending.flush();
          await pending.close();
        } catch (_) {
          // 关不掉也无所谓，文件还在，最多丢最后几个缓冲块
        }
      }
      final String tail = received > 0 ? '（已保存 ${formatBytes(received)}，可继续下载）' : '';
      yield DownloadProgress.failed('下载中断：$error$tail', label: label);
    } finally {
      final IOSink? pending = sink;
      if (pending != null) {
        try {
          await pending.close();
        } catch (_) {
          // 取消订阅时流停在半路：已写字节留着，下次续传
        }
      }
      client.close(force: true);
    }
  }

  /// 文件头是不是 ZIP（APK 本质是 zip，魔数 `PK`）：挡住代理返回的 HTML 错误页。
  static Future<bool> _hasApkMagic(File file) async {
    try {
      final RandomAccessFile raf = await file.open(mode: FileMode.read);
      try {
        final List<int> head = await raf.read(2);
        return head.length == 2 && head[0] == 0x50 && head[1] == 0x4B;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  static int _rate(int bytes, int millis) {
    if (millis <= 0) return 0;
    return (bytes * 1000 / millis).round();
  }

  /// 同版本反复下载复用同一路径，避免临时目录堆垃圾。
  static String _tempPath(UpdateInfo info) {
    final String name = 'prompt-vault-${info.version}+${info.build}.apk';
    return '${Directory.systemTemp.path}${Platform.pathSeparator}$name';
  }
}
