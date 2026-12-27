// [背景图片/背景透明度 | 2026-12-27] 阅读背景图存储单测 — 全栈工程师
//
// 覆盖（与容器背景 store 同口径，见 theme_background_image_store_test）：
// storeBytes 内容哈希命名/去重/原子写无 tmp 残留/存前校验（空、超限、
// 不可解码、截断）、扩展名规范化；resolveSync 空串/绝对路径/相对标识/
// 未预热；isUsableSync 缺失回落与 `..` 防穿越；deleteOwned 只删自有；
// cleanupOrphansSync 未引用图/超龄 tmp 清理与新 tmp/非自有名保留。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:flutter_legado/src/services/reader_background_image_store.dart';

/// 1x1 透明 PNG（真实可解码）
final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

/// 32 位十六进制样式文件名（配合自有文件命名规则）
String _hashLike(String ch) => List<String>.filled(32, ch).join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Future<Directory> Function() originalSupportDir;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('legado_reader_bg_');
    originalSupportDir = ReaderBackgroundImageStore.supportDir;
    ReaderBackgroundImageStore.supportDir = () async => temp;
    ReaderBackgroundImageStore.warmWith(temp);
  });

  tearDown(() async {
    ReaderBackgroundImageStore.supportDir = originalSupportDir;
    ReaderBackgroundImageStore.resetWarmCache();
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  Directory ownDir() => Directory(
    '${temp.path}${Platform.pathSeparator}${ReaderBackgroundImageStore.subDir}',
  );

  test('storeBytes 内容哈希落盘并返回可迁移相对标识', () async {
    final stored = await ReaderBackgroundImageStore.storeBytes(
      Uint8List.fromList(_pngBytes),
      originalName: 'picked.PNG',
    );

    expect(
      stored,
      matches(RegExp(r'^reader_backgrounds/[0-9a-f]{32}\.png$')),
    );
    final resolved = ReaderBackgroundImageStore.resolveSync(stored);
    expect(resolved, startsWith(temp.absolute.path));
    expect(File(resolved).readAsBytesSync(), _pngBytes);
    expect(ReaderBackgroundImageStore.isUsableSync(stored), isTrue);
  });

  test('同一内容重复选择去重（同标识、单文件、无 tmp 残留）', () async {
    final bytes = Uint8List.fromList(_pngBytes);
    final first = await ReaderBackgroundImageStore.storeBytes(
      bytes,
      originalName: 'a.png',
    );
    // 同内容同扩展名重复选择 → 命中同一哈希文件名（扩展名参与命名，
    // 不同扩展名视为不同文件，孤儿由清理钩子回收）
    final second = await ReaderBackgroundImageStore.storeBytes(
      bytes,
      originalName: 'b.png',
    );

    expect(second, first);
    expect(ownDir().listSync().whereType<File>().length, 1);
    expect(
      ownDir().listSync().where((e) => e.path.contains('.tmp-')),
      isEmpty,
      reason: '原子写完成/去重后不得留下临时文件',
    );
  });

  test('空字节/超 32MB/非图片/截断 PNG 均拒绝且不落盘', () async {
    await expectLater(
      ReaderBackgroundImageStore.storeBytes(
        Uint8List(0),
        originalName: 'empty.png',
      ),
      throwsA(isA<FormatException>()),
    );

    final tooBig = Uint8List(ReaderBackgroundImageStore.maxBytes + 1);
    await expectLater(
      ReaderBackgroundImageStore.storeBytes(tooBig, originalName: 'big.png'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('32MB'),
        ),
      ),
    );

    await expectLater(
      ReaderBackgroundImageStore.storeBytes(
        Uint8List.fromList(const <int>[1, 2, 3, 4]),
        originalName: 'fake.png',
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('不是可解码的图片'),
        ),
      ),
    );

    // 截断 PNG：64x64 样本截到 IDAT 数据流中段（只解析头部不够）
    final bigPng = img.encodePng(img.Image(width: 64, height: 64));
    await expectLater(
      ReaderBackgroundImageStore.storeBytes(
        Uint8List.fromList(bigPng.sublist(0, 60)),
        originalName: 'truncated.png',
      ),
      throwsA(isA<FormatException>()),
    );

    expect(
      ownDir().existsSync() ? ownDir().listSync() : const <FileSystemEntity>[],
      isEmpty,
      reason: '校验失败不得写正式文件或 tmp',
    );
  });

  test('扩展名规范化：未知/缺失扩展名回落 jpg', () async {
    final blob = await ReaderBackgroundImageStore.storeBytes(
      Uint8List.fromList(_pngBytes),
      originalName: 'blob.unknown',
    );
    expect(blob, endsWith('.jpg'), reason: '内容可解码，仅扩展名回落');
    final noExt = await ReaderBackgroundImageStore.storeBytes(
      Uint8List.fromList(_pngBytes),
      originalName: 'noext',
    );
    expect(noExt, endsWith('.jpg'));
  });

  test('resolveSync：空串/绝对路径/相对标识/未预热', () {
    expect(ReaderBackgroundImageStore.resolveSync(''), isEmpty);
    expect(
      ReaderBackgroundImageStore.resolveSync('/data/local/bg.png'),
      '/data/local/bg.png',
      reason: '绝对路径（参考版/旧备份携带）原样透传',
    );
    final id = 'reader_backgrounds/${_hashLike('a')}.png';
    expect(
      ReaderBackgroundImageStore.resolveSync(id),
      '${temp.absolute.path}${Platform.pathSeparator}'
      'reader_backgrounds${Platform.pathSeparator}${_hashLike('a')}.png',
    );
    // 未预热：相对标识原样返回（调用方按「文件不存在」降级）
    ReaderBackgroundImageStore.resetWarmCache();
    expect(ReaderBackgroundImageStore.isWarm, isFalse);
    expect(ReaderBackgroundImageStore.resolveSync(id), id);
    ReaderBackgroundImageStore.warmWith(temp);
  });

  test('ensureWarm：基目录不可得时静默（解析侧优雅降级）', () async {
    ReaderBackgroundImageStore.resetWarmCache();
    ReaderBackgroundImageStore.supportDir = () async =>
        throw const FileSystemException('no support dir');
    await ReaderBackgroundImageStore.ensureWarm();
    expect(ReaderBackgroundImageStore.isWarm, isFalse);
  });

  test('isUsableSync：缺失回落 false；含 .. 段防穿越', () {
    final missing = 'reader_backgrounds/${_hashLike('b')}.png';
    expect(ReaderBackgroundImageStore.isUsableSync(missing), isFalse);
    expect(ReaderBackgroundImageStore.isUsableSync(''), isFalse);
    expect(ReaderBackgroundImageStore.isUsableSync('/no/such/file.png'), isFalse);
    const traversal = 'reader_backgrounds/../outside.png';
    expect(ReaderBackgroundImageStore.isUsableSync(traversal), isFalse);
  });

  test('deleteOwned 只删自有目录内文件；外部路径不动', () async {
    final stored = await ReaderBackgroundImageStore.storeBytes(
      Uint8List.fromList(_pngBytes),
      originalName: 'owned.png',
    );
    final resolved = ReaderBackgroundImageStore.resolveSync(stored);

    expect(await ReaderBackgroundImageStore.deleteOwned(stored), isTrue);
    expect(File(resolved).existsSync(), isFalse);
    // temp 内、自有目录外的文件 → 不删除
    final outside = File('${temp.path}${Platform.pathSeparator}outside.png')
      ..writeAsBytesSync(_pngBytes);
    expect(
      await ReaderBackgroundImageStore.deleteOwned(outside.path),
      isFalse,
    );
    expect(outside.existsSync(), isTrue);
    // 重复清理/空值/穿越路径安全
    expect(await ReaderBackgroundImageStore.deleteOwned(stored), isFalse);
    expect(await ReaderBackgroundImageStore.deleteOwned(''), isFalse);
    const traversal = 'reader_backgrounds/../outside.png';
    expect(await ReaderBackgroundImageStore.deleteOwned(traversal), isFalse);
    expect(outside.existsSync(), isTrue);
  });

  test('cleanupOrphansSync 清理未引用自有图与超龄 tmp，保留新 tmp/非自有名',
      () async {
    final stored = await ReaderBackgroundImageStore.storeBytes(
      Uint8List.fromList(_pngBytes),
      originalName: 'keep.png',
    );
    // 未引用的自有命名文件 → 应删除
    final orphan = File(
      '${ownDir().path}${Platform.pathSeparator}${_hashLike('a')}.png',
    )..writeAsBytesSync(const <int>[1, 2, 3]);
    // 超龄 tmp → 应清理
    final oldTmp = File(
      '${ownDir().path}${Platform.pathSeparator}.${_hashLike('b')}.png.tmp-123',
    )..writeAsBytesSync(const <int>[1]);
    oldTmp.setLastModifiedSync(
      DateTime.now().subtract(const Duration(hours: 1)),
    );
    // 刚写入的 tmp（可能是一次进行中的原子写）→ 不得删除
    final freshTmp = File(
      '${ownDir().path}${Platform.pathSeparator}.${_hashLike('d')}.png.tmp-456',
    )..writeAsBytesSync(const <int>[1]);
    // 非自有命名 → 不动
    final notOurs = File('${ownDir().path}${Platform.pathSeparator}readme.txt')
      ..writeAsBytesSync(const <int>[1]);

    final removed = ReaderBackgroundImageStore.cleanupOrphansSync(
      keep: [stored],
    );

    expect(removed, 2, reason: '未引用自有图 + 超龄 tmp');
    expect(
      File(ReaderBackgroundImageStore.resolveSync(stored)).existsSync(),
      isTrue,
    );
    expect(orphan.existsSync(), isFalse);
    expect(oldTmp.existsSync(), isFalse);
    expect(freshTmp.existsSync(), isTrue, reason: '新 tmp 可能是进行中的写入');
    expect(notOurs.existsSync(), isTrue);
  });

  test('cleanupOrphansSync：未预热/目录不存在返回 0（不触发平台通道）', () {
    ReaderBackgroundImageStore.resetWarmCache();
    expect(
      ReaderBackgroundImageStore.cleanupOrphansSync(keep: const <String>[]),
      0,
    );
    ReaderBackgroundImageStore.warmWith(temp);
    // 预热但目录尚未创建
    expect(
      ReaderBackgroundImageStore.cleanupOrphansSync(keep: const <String>[]),
      0,
    );
  });

  test('storeBytesTracked：新建返回 created=true，同内容再次返回 false', () async {
    final bytes = Uint8List.fromList(_pngBytes);
    final first = await ReaderBackgroundImageStore.storeBytesTracked(
      bytes,
      originalName: 'a.png',
    );
    expect(first.created, isTrue);
    expect(
      first.id,
      matches(RegExp(r'^reader_backgrounds/[0-9a-f]{32}\.png$')),
    );
    final second = await ReaderBackgroundImageStore.storeBytesTracked(
      bytes,
      originalName: 'a.png',
    );
    expect(second.created, isFalse);
    expect(second.id, first.id);
  });

  test('最近写入保护：刚存入尚未引用的图不被孤儿清理误删；被主题引用后解除保护',
      () async {
    final stored = await ReaderBackgroundImageStore.storeBytes(
      Uint8List.fromList(_pngBytes),
      originalName: 'fresh.png',
    );
    final file = File(ReaderBackgroundImageStore.resolveSync(stored));
    expect(file.existsSync(), isTrue);

    // 尚未被任何主题引用（keep 为空）：最近写入保护期内不删除
    expect(
      ReaderBackgroundImageStore.cleanupOrphansSync(keep: const <String>[]),
      0,
      reason: '刚写入的图片在保护期内不得被并发清理误删',
    );
    expect(file.existsSync(), isTrue);

    // 被主题引用（进入 keep）→ 解除最近写入保护
    ReaderBackgroundImageStore.cleanupOrphansSync(keep: <String>[stored]);
    // 之后不再被引用 → 可正常回收
    expect(
      ReaderBackgroundImageStore.cleanupOrphansSync(keep: const <String>[]),
      1,
    );
    expect(file.existsSync(), isFalse);
  });

  test('最近写入保护：直接写入（非 storeBytes）的孤儿图仍可立即回收', () async {
    final dir = ownDir()..createSync(recursive: true);
    final orphan = File(
      '${dir.path}${Platform.pathSeparator}${_hashLike('e')}.png',
    )..writeAsBytesSync(const <int>[1, 2, 3]);
    expect(
      ReaderBackgroundImageStore.cleanupOrphansSync(keep: const <String>[]),
      1,
    );
    expect(orphan.existsSync(), isFalse);
  });

  test('最近写入保护：保护期关闭（Duration.zero）或 resetWarmCache 后不再保护',
      () async {
    final stored = await ReaderBackgroundImageStore.storeBytes(
      Uint8List.fromList(_pngBytes),
      originalName: 'fresh2.png',
    );
    final file = File(ReaderBackgroundImageStore.resolveSync(stored));
    // resetWarmCache 清空最近写入保护表（模拟保护期已过/重启）
    ReaderBackgroundImageStore.resetWarmCache();
    ReaderBackgroundImageStore.warmWith(temp);
    expect(
      ReaderBackgroundImageStore.cleanupOrphansSync(keep: const <String>[]),
      1,
    );
    expect(file.existsSync(), isFalse);

    // 保护期设为 0：不记录保护，立即回收
    final original = ReaderBackgroundImageStore.recentWriteProtection;
    ReaderBackgroundImageStore.recentWriteProtection = Duration.zero;
    try {
      final stored2 = await ReaderBackgroundImageStore.storeBytes(
        Uint8List.fromList(_pngBytes),
        originalName: 'fresh3.png',
      );
      final file2 = File(ReaderBackgroundImageStore.resolveSync(stored2));
      expect(file2.existsSync(), isTrue);
      expect(
        ReaderBackgroundImageStore.cleanupOrphansSync(keep: const <String>[]),
        1,
      );
      expect(file2.existsSync(), isFalse);
    } finally {
      ReaderBackgroundImageStore.recentWriteProtection = original;
    }
  });

  test('isOwnedUsableSync：仅自有目录内相对标识且实体可用为 true', () async {
    final stored = await ReaderBackgroundImageStore.storeBytes(
      Uint8List.fromList(_pngBytes),
      originalName: 'owned.png',
    );
    expect(ReaderBackgroundImageStore.isOwnedUsableSync(stored), isTrue);

    // 绝对路径（即使指向自有目录内的真实文件）不算自有相对标识
    final abs = ReaderBackgroundImageStore.resolveSync(stored);
    expect(ReaderBackgroundImageStore.isOwnedUsableSync(abs), isFalse);

    // 外部文件 / 穿越路径 / 空串 / 不存在的自有标识
    final outside = File('${temp.path}${Platform.pathSeparator}outside.png')
      ..writeAsBytesSync(_pngBytes);
    expect(ReaderBackgroundImageStore.isOwnedUsableSync(outside.path), isFalse);
    expect(
      ReaderBackgroundImageStore.isOwnedUsableSync(
        'reader_backgrounds/../outside.png',
      ),
      isFalse,
    );
    expect(ReaderBackgroundImageStore.isOwnedUsableSync(''), isFalse);
    expect(
      ReaderBackgroundImageStore.isOwnedUsableSync(
        'reader_backgrounds/${_hashLike('a')}.png',
      ),
      isFalse,
    );
  });
}