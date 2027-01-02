import 'dart:convert';
import 'dart:io' show Directory, File, Platform;
import 'dart:typed_data';

import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

import '../../data/models.dart';

/// 提示词导出：把一条提示词的完整内容打成 zip，再交给系统「保存到文件夹」。
///
/// * zip 由本文件的极简打包器生成（STORE 不压缩，纯 Dart，不引第三方包）；
/// * 落盘走原生通道 `prompt_vault/export`：
///   - Android：ACTION_CREATE_DOCUMENT（系统文件选择器，用户自选目录）
///   - iOS：UIDocumentPickerViewController(forExporting:)（「存储到文件」）
///   两边都返回 true = 已保存，false = 取消或失败。
const MethodChannel kExportChannel = MethodChannel('prompt_vault/export');

/// 把一条提示词打成 zip 字节：`<slug>.md`（完整正文）+ `meta.json`（元信息）。
Uint8List buildPromptZip(PromptEntry entry, String body) {
  final String slug = entry.slug.isEmpty ? 'prompt' : entry.slug;
  final Map<String, Object?> meta = <String, Object?>{
    'slug': entry.slug,
    'title': entry.title,
    'provider': entry.provider,
    'tags': entry.tags,
    'language': entry.language,
    'sha256': entry.sha256,
    'updatedAt': entry.updatedAt,
    'sourceUrl': entry.sourceUrl,
  };
  final String metaText = const JsonEncoder.withIndent('  ').convert(meta);
  return buildZip(<String, List<int>>{
    '$slug.md': utf8.encode(body),
    'meta.json': utf8.encode('$metaText\n'),
  });
}

/// 把 [entry] 的完整内容（[body] 是已渲染变量后的正文）打成 zip 并经系统保存。
///
/// 返回 true 表示用户在系统选择器里选好位置并写盘成功；false 表示取消 / 平台不支持 / 写失败。
Future<bool> exportEntryZip(PromptEntry entry, String body) async {
  final String slug = entry.slug.isEmpty ? 'prompt' : entry.slug;
  final String fileName = 'prompt-vault-$slug.zip';
  final Uint8List zip = buildPromptZip(entry, body);
  final File file = File('${Directory.systemTemp.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(zip, flush: true);
  try {
    final bool? ok = await kExportChannel.invokeMethod<bool>('saveFile', <String, Object>{
      'path': file.path,
      'name': fileName,
    });
    return ok ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  } catch (_) {
    return false;
  }
}

// ── 极简 ZIP 打包器（STORE，不压缩）────────────────────────────────────────

/// 把 `{文件名: 字节}` 打成标准 ZIP（无压缩，UTF-8 文件名）。
Uint8List buildZip(Map<String, List<int>> files) {
  final BytesBuilder body = BytesBuilder(copy: false);
  final BytesBuilder central = BytesBuilder(copy: false);
  int offset = 0;
  for (final MapEntry<String, List<int>> e in files.entries) {
    final List<int> name = utf8.encode(e.key);
    final List<int> data = e.value;
    final int crc = crc32(data);
    final int size = data.length;

    // local file header (30 bytes + name)
    final ByteData lh = ByteData(30);
    lh.setUint32(0, 0x04034b50, Endian.little);
    lh.setUint16(4, 20, Endian.little); // version needed
    lh.setUint16(6, 0x0800, Endian.little); // UTF-8 name flag
    lh.setUint16(8, 0, Endian.little); // method 0 = store
    lh.setUint16(10, 0, Endian.little); // time
    lh.setUint16(12, 0x0021, Endian.little); // date (1980-01-01)
    lh.setUint32(14, crc, Endian.little);
    lh.setUint32(18, size, Endian.little);
    lh.setUint32(22, size, Endian.little);
    lh.setUint16(26, name.length, Endian.little);
    lh.setUint16(28, 0, Endian.little);
    body.add(lh.buffer.asUint8List());
    body.add(name);
    body.add(data);

    // central directory header (46 bytes + name)
    final ByteData ch = ByteData(46);
    ch.setUint32(0, 0x02014b50, Endian.little);
    ch.setUint16(4, 20, Endian.little); // version made by
    ch.setUint16(6, 20, Endian.little); // version needed
    ch.setUint16(8, 0x0800, Endian.little);
    ch.setUint16(10, 0, Endian.little);
    ch.setUint16(12, 0, Endian.little);
    ch.setUint16(14, 0x0021, Endian.little);
    ch.setUint32(16, crc, Endian.little);
    ch.setUint32(20, size, Endian.little);
    ch.setUint32(24, size, Endian.little);
    ch.setUint16(28, name.length, Endian.little);
    ch.setUint32(42, offset, Endian.little); // relative offset of local header
    central.add(ch.buffer.asUint8List());
    central.add(name);

    offset += 30 + name.length + size;
  }

  final Uint8List cd = central.toBytes();
  final BytesBuilder total = BytesBuilder(copy: false);
  total.add(body.toBytes());
  total.add(cd);

  // end of central directory (22 bytes)
  final ByteData eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(8, files.length, Endian.little);
  eocd.setUint16(10, files.length, Endian.little);
  eocd.setUint32(12, cd.length, Endian.little);
  eocd.setUint32(16, offset, Endian.little);
  total.add(eocd.buffer.asUint8List());
  return total.toBytes();
}

final Uint32List _crcTable = _makeCrcTable();

Uint32List _makeCrcTable() {
  final Uint32List table = Uint32List(256);
  for (int n = 0; n < 256; n++) {
    int c = n;
    for (int k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
    }
    table[n] = c;
  }
  return table;
}

/// 标准 CRC-32（ZIP 用的 IEEE 802.3 多项式）。
int crc32(List<int> data) {
  int c = 0xFFFFFFFF;
  for (final int b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
