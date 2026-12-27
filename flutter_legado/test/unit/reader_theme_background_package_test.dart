// [背景图片/背景透明度 | 2026-12-27] 阅读主题背景模型与主题包 zip 单测 —
// 全栈工程师
//
// 覆盖：
// - 模型：新字段（bgType/nightBgImage/bgTypeNight）默认值与往返保真、
//   旧格式（无新字段的 v2 及更早形态）迁移语义（颜色模式不变、显示
//   不变、原文字段不丢）、toJson 恒写新字段、normalized 收敛、
//   usesImageBackgroundFor / usesAnyBackgroundImage 判定（type!=0 且
//   标识非空）、==/hashCode；
// - 主题包：needsPackage 判定、buildZip（config.json + 图片裸文件名、
//   字段改写、同内容去重、文件缺失仍导出裸名引用）、
//   decodeZipToImportJson（绝对路径引用恢复为可迁移标识、包内缺失回落
//   纯色、损坏/缺 config 抛 FormatException）、导出→导入闭环图片不丢。
//
// 参考版语义基准：ReadStyleRepository.export/import（zip = config.json +
// 裸文件名图片条目；导入缺失实体按原路径回落 → 我方不携带死引用，
// 直接回落纯色）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart' show Brightness;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/services/reader_background_image_store.dart';
import 'package:flutter_legado/src/services/reader_theme_package.dart';

/// 1x1 透明 PNG（真实可解码）
final List<int> _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

/// 内容不同的第二张 PNG（红点，用于区分条目/日夜双图闭环）
final List<int> _pngBytes2 = img.encodePng(
  img.Image(width: 1, height: 1)..setPixelRgba(0, 0, 255, 0, 0, 255),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Future<Directory> Function() originalSupportDir;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('legado_reader_pkg_');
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

  Future<String> storeImage({String name = 'a.png', List<int>? bytes}) =>
      ReaderBackgroundImageStore.storeBytes(
        Uint8List.fromList(bytes ?? _pngBytes),
        originalName: name,
      );

  ReaderTheme themeWithId(String id, ReaderThemeStyle style) =>
      ReaderTheme(id: id, name: '主题$id', style: style);

  ArchiveFile configEntry(ReaderTheme theme) {
    final bytes = utf8.encode(ReaderThemeCodec.encode(theme));
    return ArchiveFile(
      ReaderThemePackage.configEntryName,
      bytes.length,
      bytes,
    );
  }

  Uint8List buildArchive(List<ArchiveFile> files) {
    final archive = Archive();
    for (final f in files) {
      archive.add(f);
    }
    return ZipEncoder().encodeBytes(archive);
  }

  Matcher invalidPackage() => throwsA(
    isA<FormatException>().having(
      (e) => e.message,
      'message',
      AppStrings.readerThemePackageInvalid,
    ),
  );

  group('[背景图片] 模型字段与迁移', () {
    test('默认值：颜色模式、无图、透明度 100', () {
      const style = ReaderThemeStyle();
      expect(style.bgType, 0);
      expect(style.nightBgImage, isEmpty);
      expect(style.bgTypeNight, 0);
      expect(style.bgAlpha, 100);
      expect(style.usesAnyBackgroundImage, isFalse);
    });

    test('toJson 恒写新字段；fromJson 往返保真（含日夜双图）', () {
      const style = ReaderThemeStyle(
        backgroundColor: 0xFFEEEEEE,
        nightBackgroundColor: 0xFF123456,
        bgImage: 'reader_backgrounds/day.png',
        bgType: 2,
        nightBgImage: 'reader_backgrounds/night.png',
        bgTypeNight: 2,
        bgAlpha: 60,
      );
      final theme = themeWithId('t1', style);
      final json = theme.toJson();
      final styleJson = json['style'] as Map<String, dynamic>;
      expect(styleJson['bgType'], 2);
      expect(styleJson['nightBgImage'], 'reader_backgrounds/night.png');
      expect(styleJson['bgTypeNight'], 2);
      expect(styleJson['bgAlpha'], 60);

      final decoded = ReaderThemeCodec.decodeAll(
        ReaderThemeCodec.encode(theme),
      );
      expect(decoded.single, theme);
      expect(
        decoded.single.style.nightBgImage,
        'reader_backgrounds/night.png',
      );
      expect(decoded.single.style.bgAlpha, 60);
    });

    test('旧格式迁移：无新字段的 JSON → 颜色模式默认值，显示不变', () {
      // v2 及更早形态：只有 bgImage（透传占位）与 bgAlpha，无 type/night
      final legacy = <String, dynamic>{
        'type': 'legado.readerTheme',
        'id': 'legacy',
        'name': '旧主题',
        'style': <String, dynamic>{
          'backgroundColor': '#FFDDC090',
          'bgImage': 'bg/old.png',
          'bgAlpha': 80,
        },
      };
      final theme = ReaderThemeCodec.decodeAll(jsonEncode(legacy)).single;
      expect(theme.style.backgroundColor, 0xFFDDC090);
      // bgType 缺省 0 → 颜色模式（bgImage 旧透传占位不再触发图片渲染）
      expect(theme.style.bgType, 0);
      expect(theme.style.nightBgImage, isEmpty);
      expect(theme.style.bgTypeNight, 0);
      expect(theme.style.bgAlpha, 80);
      expect(theme.style.usesImageBackgroundFor(Brightness.light), isFalse);
      expect(theme.style.usesAnyBackgroundImage, isFalse);
      // 迁移不丢字段：再编码仍带 bgImage 原文（备份往返保真）
      expect(
        jsonDecode(ReaderThemeCodec.encode(theme))['style']['bgImage'],
        'bg/old.png',
      );
    });

    test('usesImageBackgroundFor：type!=0 且标识非空才成立（日夜独立）', () {
      const base = ReaderThemeStyle(
        bgImage: 'reader_backgrounds/day.png',
        bgType: 2,
        nightBgImage: 'reader_backgrounds/night.png',
        bgTypeNight: 2,
      );
      expect(base.usesImageBackgroundFor(Brightness.light), isTrue);
      expect(base.usesImageBackgroundFor(Brightness.dark), isTrue);
      // type=0（颜色模式）→ 即使残留标识也不算图片背景
      expect(
        base.copyWith(bgType: 0).usesImageBackgroundFor(Brightness.light),
        isFalse,
      );
      // 标识为空/空白 → 不算
      expect(
        base.copyWith(bgImage: '  ').usesImageBackgroundFor(
          Brightness.light,
        ),
        isFalse,
      );
      // 仅夜间有图
      const nightOnly = ReaderThemeStyle(
        nightBgImage: 'reader_backgrounds/night.png',
        bgTypeNight: 2,
      );
      expect(nightOnly.usesImageBackgroundFor(Brightness.light), isFalse);
      expect(nightOnly.usesImageBackgroundFor(Brightness.dark), isTrue);
      expect(nightOnly.usesAnyBackgroundImage, isTrue);
      // 日夜独立字段
      expect(base.bgImageFor(Brightness.light), 'reader_backgrounds/day.png');
      expect(base.bgImageFor(Brightness.dark), 'reader_backgrounds/night.png');
      expect(base.bgTypeFor(Brightness.light), 2);
      expect(base.bgTypeFor(Brightness.dark), 2);
    });

    test('normalized：标识去空白、bgAlpha 收敛 0–100', () {
      const style = ReaderThemeStyle(
        bgImage: '  reader_backgrounds/a.png  ',
        nightBgImage: ' reader_backgrounds/b.png ',
        bgAlpha: 150,
      );
      final normalized = style.normalized();
      expect(normalized.bgImage, 'reader_backgrounds/a.png');
      expect(normalized.nightBgImage, 'reader_backgrounds/b.png');
      expect(normalized.bgAlpha, 100);
      expect(const ReaderThemeStyle(bgAlpha: -5).normalized().bgAlpha, 0);
    });

    test('==/hashCode 区分新字段', () {
      const a = ReaderThemeStyle(bgImage: 'x.png', bgType: 2);
      final b = a.copyWith(bgType: 0);
      const c = ReaderThemeStyle(bgImage: 'x.png', bgType: 2);
      expect(a, c);
      expect(a.hashCode, c.hashCode);
      expect(a == b, isFalse);
      final d = a.copyWith(nightBgImage: 'y.png');
      expect(a == d, isFalse);
    });
  });

  group('[背景图片] 主题包 zip（导出/分享/导入）', () {
    test('needsPackage：仅图片主题触发打包', () async {
      final colorOnly = themeWithId(
        'c',
        const ReaderThemeStyle(backgroundColor: 0xFFEEEEEE),
      );
      expect(ReaderThemePackage.needsPackage([colorOnly]), isFalse);

      final withImage = themeWithId(
        'i',
        const ReaderThemeStyle(bgImage: 'reader_backgrounds/x.png', bgType: 2),
      );
      expect(ReaderThemePackage.needsPackage([withImage]), isTrue);
      // 多份中任一引用即打包
      expect(ReaderThemePackage.needsPackage([colorOnly, withImage]), isTrue);
      // type=0 的残留标识不触发（颜色模式）
      final stale = themeWithId(
        's',
        const ReaderThemeStyle(bgImage: 'bg/old.png', bgType: 0),
      );
      expect(ReaderThemePackage.needsPackage([stale]), isFalse);
    });

    test('buildZip：config.json + 图片裸文件名条目、字段改写为裸名', () async {
      final dayId = await storeImage(name: 'day.png');
      final theme = themeWithId(
        't1',
        ReaderThemeStyle(
          backgroundColor: 0xFFEEEEEE,
          bgImage: dayId,
          bgType: 2,
          nightBgImage: dayId,
          bgTypeNight: 2,
          bgAlpha: 40,
        ),
      );

      final zipBytes = await ReaderThemePackage.buildZip([theme]);
      final archive = ZipDecoder().decodeBytes(zipBytes);
      final names = archive.map((e) => e.name).toList();
      expect(names, contains(ReaderThemePackage.configEntryName));
      // 同内容日夜共用一张图 → 去重为单条目（裸名 = md5 文件名）
      final baseName = dayId.split('/').last;
      expect(names.where((n) => n == baseName).length, 1);

      final configJson = utf8.decode(
        archive
            .findFile(ReaderThemePackage.configEntryName)!
            .readBytes()!,
      );
      final decoded = ReaderThemeCodec.decodeAll(configJson);
      expect(decoded.single.id, 't1');
      expect(decoded.single.style.bgImage, baseName, reason: '改写为裸文件名');
      expect(decoded.single.style.nightBgImage, baseName);
      expect(decoded.single.style.bgType, 2);
      expect(decoded.single.style.bgTypeNight, 2);
      expect(decoded.single.style.bgAlpha, 40);
    });

    test('buildZip：多份主题 → 数组 config；文件缺失仍导出裸名引用', () async {
      final dayId = await storeImage(name: 'a.png');
      const missingId =
          'reader_backgrounds/0000000000000000000000000000ffff.png';
      const missingId2 =
          'reader_backgrounds/0000000000000000000000000000aaaa.png';
      final t1 = themeWithId(
        't1',
        const ReaderThemeStyle(bgImage: missingId2, bgType: 2),
      );
      final t2 = themeWithId(
        't2',
        ReaderThemeStyle(
          bgImage: dayId,
          bgType: 2,
          nightBgImage: missingId,
          bgTypeNight: 2,
        ),
      );

      final zipBytes = await ReaderThemePackage.buildZip([t1, t2]);
      final archive = ZipDecoder().decodeBytes(zipBytes);
      // 实体存在的图有裸名条目；缺失文件的引用不带实体
      expect(archive.map((e) => e.name), contains(dayId.split('/').last));
      expect(archive.findFile(missingId.split('/').last), isNull);
      final configJson = utf8.decode(
        archive
            .findFile(ReaderThemePackage.configEntryName)!
            .readBytes()!,
      );
      // 多份 → 数组形态（decodeAll 双形态可解析）
      final decoded = ReaderThemeCodec.decodeAll(configJson);
      expect(decoded.length, 2);
      expect(
        decoded[0].style.bgImage,
        missingId2.split('/').last,
        reason: '文件缺失：裸名条目引用保留（导入侧缺失回落纯色）',
      );
      expect(
        decoded[1].style.nightBgImage,
        missingId.split('/').last,
      );
    });

    test('buildZip：不可用图片路径（含 .. 穿越/不可解析）不携带实体（与保存/导入同口径）',
        () async {
      // 位于自有目录之外的文件：主题用带 `..` 的路径指向它
      final outside = File(
        '${temp.path}${Platform.pathSeparator}outside.png',
      )..writeAsBytesSync(_pngBytes);
      final traversal =
          'reader_backgrounds/../${outside.uri.pathSegments.last}';
      final theme = themeWithId(
        't1',
        ReaderThemeStyle(bgImage: traversal, bgType: 2),
      );
      final zipBytes = await ReaderThemePackage.buildZip([theme]);
      final archive = ZipDecoder().decodeBytes(zipBytes);
      // 仅 config.json，不带走外部文件实体
      expect(
        archive.map((e) => e.name).toList(),
        <String>[ReaderThemePackage.configEntryName],
        reason: '不可用图片路径（isUsableSync=false）不得被打包带走',
      );
      final configJson = utf8.decode(
        archive
            .findFile(ReaderThemePackage.configEntryName)!
            .readBytes()!,
      );
      // 裸名引用保留（导入侧缺失回落纯色）
      final decoded = ReaderThemeCodec.decodeAll(configJson);
      expect(decoded.single.style.bgImage, 'outside.png');
    });

    test('decodeZipToImportJson：同内容标识还原（可解析、字节一致）', () async {
      final dayId = await storeImage(name: 'day.png');
      final theme = themeWithId(
        't1',
        ReaderThemeStyle(
          backgroundColor: 0xFFEEEEEE,
          bgImage: dayId,
          bgType: 2,
          bgAlpha: 55,
        ),
      );
      final zipBytes = await ReaderThemePackage.buildZip([theme]);

      final pkg = await ReaderThemePackage.decodeZipToImportJson(zipBytes);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 2);
      expect(
        decoded.style.bgImage,
        matches(RegExp(r'^reader_backgrounds/[0-9a-f]{32}\.png$')),
      );
      expect(
        ReaderBackgroundImageStore.isUsableSync(decoded.style.bgImage),
        isTrue,
      );
      final restored = File(
        ReaderBackgroundImageStore.resolveSync(decoded.style.bgImage),
      );
      expect(restored.readAsBytesSync(), _pngBytes);
      expect(decoded.style.bgAlpha, 55);
    });

    test('导出：绝对路径引用（参考版/旧备份）不带走文件实体，仅保留裸名引用',
        () async {
      // 模拟旧备份：主题是 store 自有目录之外的绝对路径（参考版设备路径）
      final legacyDir = Directory(
        '${temp.path}${Platform.pathSeparator}legacy',
      )..createSync();
      final legacyFile = File(
        '${legacyDir.path}${Platform.pathSeparator}day.png',
      )..writeAsBytesSync(_pngBytes);
      final theme = themeWithId(
        't1',
        ReaderThemeStyle(bgImage: legacyFile.path, bgType: 2, bgAlpha: 30),
      );

      final zipBytes = await ReaderThemePackage.buildZip([theme]);
      final archive = ZipDecoder().decodeBytes(zipBytes);
      expect(
        archive.map((e) => e.name).toList(),
        <String>[ReaderThemePackage.configEntryName],
        reason: '只打包自有图片目录内的图片：绝对路径不带走文件实体',
      );
      // 导入侧缺失实体 → 回落纯色（不携带死引用）
      final pkg = await ReaderThemePackage.decodeZipToImportJson(zipBytes);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 0);
      expect(decoded.style.bgImage, isEmpty);
      expect(decoded.style.bgAlpha, 30);
      expect(pkg.storedImageIds, isEmpty);
    });

    test('导入：裸名图片条目恢复为可迁移标识（字节一致）', () async {
      final zipBytes = buildArchive(<ArchiveFile>[
        configEntry(
          themeWithId(
            't1',
            const ReaderThemeStyle(bgImage: 'day.png', bgType: 2, bgAlpha: 30),
          ),
        ),
        ArchiveFile('day.png', _pngBytes.length, _pngBytes),
      ]);
      final pkg = await ReaderThemePackage.decodeZipToImportJson(zipBytes);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 2);
      expect(
        decoded.style.bgImage,
        matches(RegExp(r'^reader_backgrounds/[0-9a-f]{32}\.png$')),
      );
      expect(
        ReaderBackgroundImageStore.isUsableSync(decoded.style.bgImage),
        isTrue,
      );
      final restored = File(
        ReaderBackgroundImageStore.resolveSync(decoded.style.bgImage),
      );
      expect(restored.readAsBytesSync(), _pngBytes);
      expect(decoded.style.bgAlpha, 30);
      expect(pkg.storedImageIds, <String>[decoded.style.bgImage]);
    });

    test('decodeZipToImportJson：包内缺失实体 → 回落纯色（不带死引用）',
        () async {
      // 手工构造：config 引用裸名但包内无对应文件
      final config = ReaderThemeCodec.encode(
        themeWithId(
          't1',
          const ReaderThemeStyle(
            bgImage: 'ghost.png',
            bgType: 2,
            nightBgImage: 'ghost2.png',
            bgTypeNight: 2,
          ),
        ),
      );
      final configBytes = utf8.encode(config);
      final archive = Archive()
        ..add(
          ArchiveFile(
            ReaderThemePackage.configEntryName,
            configBytes.length,
            configBytes,
          ),
        );
      final zipBytes = ZipEncoder().encodeBytes(archive);

      final pkg = await ReaderThemePackage.decodeZipToImportJson(zipBytes);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgImage, isEmpty);
      expect(decoded.style.bgType, 0);
      expect(decoded.style.nightBgImage, isEmpty);
      expect(decoded.style.bgTypeNight, 0);
    });

    test('decodeZipToImportJson：损坏 zip / 缺 config.json 抛 FormatException',
        () async {
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(
          Uint8List.fromList(utf8.encode('这不是 zip')),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            AppStrings.readerThemePackageInvalid,
          ),
        ),
      );

      final noConfig = ZipEncoder().encodeBytes(
        Archive()..add(ArchiveFile('only.png', _pngBytes.length, _pngBytes)),
      );
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(noConfig),
        throwsA(isA<FormatException>()),
      );
    });

    test('导出→导入闭环：图片不丢（日夜独立实体、字节一致）', () async {
      final dayId = await storeImage(name: 'day.png');
      final nightId = await storeImage(name: 'night.png', bytes: _pngBytes2);
      final theme = themeWithId(
        'loop',
        ReaderThemeStyle(
          backgroundColor: 0xFFEEEEEE,
          nightBackgroundColor: 0xFF123456,
          bgImage: dayId,
          bgType: 2,
          nightBgImage: nightId,
          bgTypeNight: 2,
          bgAlpha: 70,
        ),
      );

      final zipBytes = await ReaderThemePackage.buildZip([theme]);
      final pkg = await ReaderThemePackage.decodeZipToImportJson(zipBytes);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;

      expect(decoded.style.bgType, 2);
      expect(decoded.style.bgTypeNight, 2);
      expect(decoded.style.bgAlpha, 70);
      expect(
        ReaderBackgroundImageStore.isUsableSync(decoded.style.bgImage),
        isTrue,
      );
      expect(
        ReaderBackgroundImageStore.isUsableSync(decoded.style.nightBgImage),
        isTrue,
      );
      // 日夜两张图内容各自还原（不同实体）
      final dayFile = File(
        ReaderBackgroundImageStore.resolveSync(decoded.style.bgImage),
      );
      final nightFile = File(
        ReaderBackgroundImageStore.resolveSync(decoded.style.nightBgImage),
      );
      expect(dayFile.readAsBytesSync(), _pngBytes);
      expect(nightFile.readAsBytesSync(), _pngBytes2);
      expect(decoded.style.bgImage, isNot(decoded.style.nightBgImage));
    });
  });

  group('[背景图片] 主题包导入限额与条目过滤', () {
    test('空文件 / 空 zip → 主题包无效', () async {
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(Uint8List(0)),
        invalidPackage(),
      );
      final emptyZip = ZipEncoder().encodeBytes(Archive());
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(emptyZip),
        invalidPackage(),
      );
    });

    test('声明大小过大的图片条目 → 主题包无效（读取前拦截）', () async {
      final zip = buildArchive(<ArchiveFile>[
        configEntry(
          themeWithId(
            't1',
            const ReaderThemeStyle(bgImage: 'big.png', bgType: 2),
          ),
        ),
        // 中央目录声明解压后 64MB（实际内容很小）：超 32MB 单条上限
        ArchiveFile('big.png', 64 * 1024 * 1024, _pngBytes),
      ]);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(zip),
        invalidPackage(),
      );
    });

    test('config.json 声明过大 → 主题包无效（单独较小上限）', () async {
      final configBytes = utf8.encode(
        '{"id":"x","name":"X","style":{"backgroundColor":"#FFEEEEEE"}}',
      );
      final zip = buildArchive(<ArchiveFile>[
        ArchiveFile(
          ReaderThemePackage.configEntryName,
          ReaderThemePackage.maxConfigBytes + 1,
          configBytes,
        ),
      ]);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(zip),
        invalidPackage(),
      );
    });

    test('条目数量过多 → 主题包无效', () async {
      final files = <ArchiveFile>[
        configEntry(themeWithId('t1', const ReaderThemeStyle())),
        for (var i = 0; i <= ReaderThemePackage.maxEntries; i++)
          ArchiveFile('p$i.png', _pngBytes.length, _pngBytes),
      ];
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(buildArchive(files)),
        invalidPackage(),
      );
    });

    test('带目录/「..」/隐藏名的条目与非图片文件被跳过，合法图片正常恢复',
        () async {
      final theme = themeWithId(
        't1',
        const ReaderThemeStyle(
          bgImage: '../evil.png',
          bgType: 2,
          nightBgImage: 'pic.png',
          bgTypeNight: 2,
        ),
      );
      final zip = buildArchive(<ArchiveFile>[
        configEntry(theme),
        ArchiveFile('../evil.png', _pngBytes.length, _pngBytes),
        ArchiveFile('sub/evil.png', _pngBytes.length, _pngBytes),
        ArchiveFile('.hidden.png', _pngBytes.length, _pngBytes),
        ArchiveFile('notes.txt', 4, utf8.encode('note')),
        // 非图片条目即使声明超大也不读入、不影响整包
        ArchiveFile('huge.txt', 64 * 1024 * 1024, utf8.encode('note')),
        ArchiveFile('pic.png', _pngBytes2.length, _pngBytes2),
      ]);

      final pkg = await ReaderThemePackage.decodeZipToImportJson(zip);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      // 日图引用 '../evil.png'：非法条目名被跳过 → 包内无实体 → 回落纯色
      expect(decoded.style.bgImage, isEmpty);
      expect(decoded.style.bgType, 0);
      // 夜间合法裸名图片正常恢复
      expect(decoded.style.bgTypeNight, 2);
      expect(
        decoded.style.nightBgImage,
        matches(RegExp(r'^reader_backgrounds/[0-9a-f]{32}\.png$')),
      );
      final file = File(
        ReaderBackgroundImageStore.resolveSync(decoded.style.nightBgImage),
      );
      expect(file.readAsBytesSync(), _pngBytes2);
      // 自有目录只落盘这一张合法图（非法/非图片条目未落盘）
      final ownDir = Directory(
        '${temp.path}${Platform.pathSeparator}'
        '${ReaderBackgroundImageStore.subDir}',
      );
      expect(ownDir.listSync().whereType<File>().length, 1);
      expect(pkg.storedImageIds, <String>[decoded.style.nightBgImage]);
    });

    test('被截断/损坏的图片条目按缺失处理，不影响其它条目', () async {
      final theme = themeWithId(
        't1',
        const ReaderThemeStyle(
          bgImage: 'good.png',
          bgType: 2,
          nightBgImage: 'bad.png',
          bgTypeNight: 2,
        ),
      );
      final zip = buildArchive(<ArchiveFile>[
        configEntry(theme),
        ArchiveFile('good.png', _pngBytes.length, _pngBytes),
        ArchiveFile('bad.png', _pngBytes2.length, _pngBytes2),
      ]);
      expect(_corruptEntryData(zip, 'bad.png'), isTrue);

      final pkg = await ReaderThemePackage.decodeZipToImportJson(zip);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      // 好图照常恢复
      expect(decoded.style.bgType, 2);
      expect(
        ReaderBackgroundImageStore.isUsableSync(decoded.style.bgImage),
        isTrue,
      );
      // 坏图按缺失处理 → 该模式回落纯色
      expect(decoded.style.bgTypeNight, 0);
      expect(decoded.style.nightBgImage, isEmpty);
    });

    test('storedImageIds 仅记录本次新写入的图片', () async {
      final dayId = await storeImage(name: 'day.png');
      final nightId = await storeImage(name: 'night.png', bytes: _pngBytes2);
      final existingZip = await ReaderThemePackage.buildZip([
        themeWithId(
          't1',
          ReaderThemeStyle(
            bgImage: dayId,
            bgType: 2,
            nightBgImage: nightId,
            bgTypeNight: 2,
          ),
        ),
      ]);
      final existingPkg = await ReaderThemePackage.decodeZipToImportJson(
        existingZip,
      );
      // 两张图均在盘上 → 复用已有文件，无新增
      expect(existingPkg.storedImageIds, isEmpty);

      // 全新图片：记录为新增；重复解包同一包时不再记为新增
      final freshPng = img.encodePng(
        img.Image(width: 1, height: 1)..setPixelRgba(0, 0, 0, 255, 0, 255),
      );
      final freshZip = buildArchive(<ArchiveFile>[
        configEntry(
          themeWithId(
            't2',
            const ReaderThemeStyle(bgImage: 'fresh.png', bgType: 2),
          ),
        ),
        ArchiveFile('fresh.png', freshPng.length, freshPng),
      ]);
      final first = await ReaderThemePackage.decodeZipToImportJson(freshZip);
      expect(first.storedImageIds, hasLength(1));
      final decoded = ReaderThemeCodec.decodeAll(first.json).single;
      expect(first.storedImageIds.single, decoded.style.bgImage);
      final second = await ReaderThemePackage.decodeZipToImportJson(freshZip);
      expect(second.storedImageIds, isEmpty);
    });
  });

  group('[背景图片] 主题包导入导出复核加固', () {
    test('网页平台：主题包 zip 导入不支持（明确提示），JSON 主题解析不受影响',
        () async {
      final theme = themeWithId(
        't1',
        const ReaderThemeStyle(backgroundColor: 0xFFEEEEEE),
      );
      final zipBytes = buildArchive(<ArchiveFile>[configEntry(theme)]);
      final orig = ReaderThemePackage.debugForceWeb;
      ReaderThemePackage.debugForceWeb = true;
      try {
        await expectLater(
          ReaderThemePackage.decodeZipToImportJson(zipBytes),
          throwsA(
            isA<UnsupportedError>().having(
              (e) => e.message,
              'message',
              AppStrings.readerThemePackageWebUnsupported,
            ),
          ),
        );
        // 纯 JSON 主题导入（ReaderThemeCodec 链路）不受网页限制影响
        final decoded = ReaderThemeCodec.decodeAll(
          ReaderThemeCodec.encode(theme),
        );
        expect(decoded.single.id, 't1');
      } finally {
        ReaderThemePackage.debugForceWeb = orig;
      }
    });

    test('只解压主题实际引用的图片：未被引用条目跳过（即使损坏/超大）', () async {
      final zipBytes = buildArchive(<ArchiveFile>[
        configEntry(
          themeWithId(
            't1',
            const ReaderThemeStyle(bgImage: 'used.png', bgType: 2),
          ),
        ),
        ArchiveFile('used.png', _pngBytes.length, _pngBytes),
        ArchiveFile('unused.png', _pngBytes2.length, _pngBytes2),
        // 未被引用且声明超大的条目也不读入、不影响整包
        ArchiveFile('unused-big.png', 64 * 1024 * 1024, _pngBytes2),
      ]);
      final pkg = await ReaderThemePackage.decodeZipToImportJson(zipBytes);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 2);
      expect(
        ReaderBackgroundImageStore.isUsableSync(decoded.style.bgImage),
        isTrue,
      );
      expect(pkg.storedImageIds, hasLength(1));
      final ownDir = Directory(
        '${temp.path}${Platform.pathSeparator}'
        '${ReaderBackgroundImageStore.subDir}',
      );
      expect(
        ownDir.listSync().whereType<File>().length,
        1,
        reason: '只落盘被引用的那张图片',
      );
      expect(
        File(
          '${ownDir.path}${Platform.pathSeparator}${pkg.storedImageIds.single.split('/').last}',
        ).readAsBytesSync(),
        _pngBytes,
      );
    });

    test('导出图片累计预算：超出预算的图片不携带实体（保留裸名引用）', () async {
      final id1 = await storeImage(name: 'a.png');
      final id2 = await storeImage(name: 'b.png', bytes: _pngBytes2);
      final firstLen = File(
        ReaderBackgroundImageStore.resolveSync(id1),
      ).lengthSync();
      final theme = themeWithId(
        't1',
        ReaderThemeStyle(
          bgImage: id1,
          bgType: 2,
          nightBgImage: id2,
          bgTypeNight: 2,
        ),
      );
      final orig = ReaderThemePackage.debugExportImageBudget;
      // 预算只够第一张图
      ReaderThemePackage.debugExportImageBudget = firstLen;
      try {
        final zipBytes = await ReaderThemePackage.buildZip([theme]);
        final archive = ZipDecoder().decodeBytes(zipBytes);
        final names = archive.map((e) => e.name).toList();
        expect(names, contains(id1.split('/').last));
        expect(
          names,
          isNot(contains(id2.split('/').last)),
          reason: '超出累计预算的图片不携带实体',
        );
        final configJson = utf8.decode(
          archive
              .findFile(ReaderThemePackage.configEntryName)!
              .readBytes()!,
        );
        final decoded = ReaderThemeCodec.decodeAll(configJson).single;
        expect(decoded.style.bgImage, id1.split('/').last);
        expect(
          decoded.style.nightBgImage,
          id2.split('/').last,
          reason: '仍保留裸名引用（导入侧按缺失回落纯色）',
        );
        // 导入该导出包：未携带实体的夜图回落纯色背景（不携带死引用）
        final pkg = await ReaderThemePackage.decodeZipToImportJson(zipBytes);
        final imported = ReaderThemeCodec.decodeAll(pkg.json).single;
        expect(imported.style.bgType, 2);
        expect(
          ReaderBackgroundImageStore.isUsableSync(imported.style.bgImage),
          isTrue,
        );
        expect(imported.style.bgTypeNight, 0);
        expect(imported.style.nightBgImage, isEmpty);
      } finally {
        ReaderThemePackage.debugExportImageBudget = orig;
      }
    });

    test('导出体积兜底：编码结果超出导出/导入上限时剔除图片实体（仅裸名引用）',
        () async {
      final id = await storeImage(name: 'a.png');
      final theme = themeWithId('t1', ReaderThemeStyle(bgImage: id, bgType: 2));
      final orig = ReaderThemePackage.debugExportArchiveLimit;
      ReaderThemePackage.debugExportArchiveLimit = 16;
      try {
        final zipBytes = await ReaderThemePackage.buildZip([theme]);
        final archive = ZipDecoder().decodeBytes(zipBytes);
        expect(
          archive.map((e) => e.name).toList(),
          <String>[ReaderThemePackage.configEntryName],
        );
        final decoded = ReaderThemeCodec.decodeAll(
          utf8.decode(
            archive
                .findFile(ReaderThemePackage.configEntryName)!
                .readBytes()!,
          ),
        ).single;
        expect(decoded.style.bgImage, id.split('/').last);
        // 导入该导出包（未携带任何图片实体）：主题显示为纯色背景
        final pkg = await ReaderThemePackage.decodeZipToImportJson(zipBytes);
        final imported = ReaderThemeCodec.decodeAll(pkg.json).single;
        expect(imported.style.bgType, 0);
        expect(imported.style.bgImage, isEmpty);
        expect(imported.style.bgTypeNight, 0);
        expect(imported.style.nightBgImage, isEmpty);
        expect(pkg.storedImageIds, isEmpty);
      } finally {
        ReaderThemePackage.debugExportArchiveLimit = orig;
      }
    });

    test('导出与导入上限一致：默认导出预算不超导入总量上限，导出包不超导入压缩上限',
        () async {
      expect(
        ReaderThemePackage.maxTotalBytes,
        lessThanOrEqualTo(ReaderThemePackage.maxArchiveBytes),
      );
      expect(
        ReaderThemePackage.maxTotalBytes,
        ReaderThemePackage.maxConfigBytes +
            2 * ReaderThemePackage.maxEntryBytes,
        reason: '总预算 = 配置文件上限 + 两张图片上限（68MB）',
      );
      expect(
        ReaderThemePackage.debugExportImageBudget,
        ReaderThemePackage.maxTotalBytes,
      );
      expect(
        ReaderThemePackage.debugExportArchiveLimit,
        ReaderThemePackage.maxArchiveBytes,
      );
      final id = await storeImage(name: 'a.png');
      final zipBytes = await ReaderThemePackage.buildZip([
        themeWithId('t1', ReaderThemeStyle(bgImage: id, bgType: 2)),
      ]);
      expect(
        zipBytes.length,
        lessThanOrEqualTo(ReaderThemePackage.maxArchiveBytes),
        reason: '导出的主题包不得超过导入允许的压缩包上限',
      );
      expect(
        ReaderThemePackage.decodeZipToImportJson(zipBytes),
        completes,
      );
    });

    test('两张接近上限的合法图片 + 配置文件可正常导入（总预算含配置余量）',
        () async {
      // 两张图片各为「单张上限 - 256 字节」（合法 PNG 尾部补零，仍可解码）
      final imageSize = ReaderThemePackage.maxEntryBytes - 256;
      Uint8List paddedPng(List<int> base, int total) {
        final out = Uint8List(total);
        out.setRange(0, base.length, base);
        return out;
      }

      final dayBytes = paddedPng(_pngBytes, imageSize);
      final nightBytes = paddedPng(_pngBytes2, imageSize);
      final theme = themeWithId(
        't1',
        const ReaderThemeStyle(
          bgImage: 'day.png',
          bgType: 2,
          nightBgImage: 'night.png',
          bgTypeNight: 2,
        ),
      );
      final configBytes = utf8.encode(ReaderThemeCodec.encode(theme));
      expect(configBytes.length, greaterThan(256));
      // 旧上限（64MB，未计入配置）会被该合法主题包超出；新预算
      // （配置上限 + 两张图片上限 = 68MB）可容纳
      expect(
        configBytes.length + imageSize * 2,
        greaterThan(64 * 1024 * 1024),
      );
      expect(
        configBytes.length + imageSize * 2,
        lessThanOrEqualTo(ReaderThemePackage.maxTotalBytes),
      );

      final zip = buildArchive(<ArchiveFile>[
        ArchiveFile(
          ReaderThemePackage.configEntryName,
          configBytes.length,
          configBytes,
        ),
        ArchiveFile('day.png', dayBytes.length, dayBytes),
        ArchiveFile('night.png', nightBytes.length, nightBytes),
      ]);
      final pkg = await ReaderThemePackage.decodeZipToImportJson(zip);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 2);
      expect(decoded.style.bgTypeNight, 2);
      expect(
        ReaderBackgroundImageStore.isUsableSync(decoded.style.bgImage),
        isTrue,
      );
      expect(
        ReaderBackgroundImageStore.isUsableSync(decoded.style.nightBgImage),
        isTrue,
      );
      expect(pkg.storedImageIds, hasLength(2));
    });

    test('中央目录偏移/长度被破坏 → 主题包无效', () async {
      final zipBytes = buildArchive(<ArchiveFile>[
        configEntry(themeWithId('t1', const ReaderThemeStyle())),
      ]);
      final eocd = _findEocd(zipBytes);
      expect(eocd, greaterThanOrEqualTo(0));

      // 偏移被破坏（指向文件尾之外）
      final badOffset = Uint8List.fromList(zipBytes);
      _writeU32(badOffset, eocd + 16, 0x7FFFFFF0);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(badOffset),
        invalidPackage(),
      );

      // 长度被破坏（超过文件剩余长度 + 超目录大小上限）
      final badSize = Uint8List.fromList(zipBytes);
      _writeU32(badSize, eocd + 12, 0x00FFFFFF);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(badSize),
        invalidPackage(),
      );

      // 偏移指向错误位置（读到本地头签名而非中央目录项 → 无有效条目）
      final wrongOffset = Uint8List.fromList(zipBytes);
      _writeU32(wrongOffset, eocd + 16, 0);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(wrongOffset),
        invalidPackage(),
      );
    });

    test('找不到中央目录结尾标记（EOCD）→ 主题包无效', () async {
      final zipBytes = buildArchive(<ArchiveFile>[
        configEntry(themeWithId('t1', const ReaderThemeStyle())),
      ]);
      final noEocd = Uint8List.fromList(
        zipBytes.sublist(0, zipBytes.length - 22),
      );
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(noEocd),
        invalidPackage(),
      );
    });

    test('配置文件名大小写不同（Config.JSON）不被识别 → 主题包无效', () async {
      final configBytes = utf8.encode(
        ReaderThemeCodec.encode(themeWithId('t1', const ReaderThemeStyle())),
      );
      final zipBytes = buildArchive(<ArchiveFile>[
        ArchiveFile('Config.JSON', configBytes.length, configBytes),
      ]);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(zipBytes),
        invalidPackage(),
      );
    });

    test('条目名非 UTF-8：图片条目被跳过（回落纯色），配置条目不被识别 → 无效',
        () async {
      // 图片条目名替换为等长非法 UTF-8 字节
      final imgZip = buildArchive(<ArchiveFile>[
        configEntry(
          themeWithId(
            't1',
            const ReaderThemeStyle(bgImage: 'pic.png', bgType: 2),
          ),
        ),
        ArchiveFile('pic.png', _pngBytes.length, _pngBytes),
      ]);
      final patched = Uint8List.fromList(imgZip);
      final target = utf8.encode('pic.png');
      final bad = <int>[0xFF, 0xFE, 0x2E, 0x70, 0x6E, 0x67, 0x21];
      var patchedCount = 0;
      for (var p = 0; p + target.length <= patched.length; p++) {
        if (_hasAt(patched, p, target)) {
          patched.setRange(p, p + bad.length, bad);
          patchedCount++;
          p += bad.length - 1;
        }
      }
      expect(patchedCount, greaterThanOrEqualTo(1));
      final pkg = await ReaderThemePackage.decodeZipToImportJson(patched);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 0);
      expect(decoded.style.bgImage, isEmpty);
      expect(pkg.storedImageIds, isEmpty);

      // 配置条目名替换为非法 UTF-8 → 找不到配置 → 主题包无效
      final cfgZip = buildArchive(<ArchiveFile>[
        configEntry(themeWithId('t1', const ReaderThemeStyle())),
      ]);
      final cfgPatched = Uint8List.fromList(cfgZip);
      final cfgTarget = utf8.encode(ReaderThemePackage.configEntryName);
      final cfgBad = List<int>.filled(cfgTarget.length, 0xFF);
      var cfgPatchedCount = 0;
      for (var p = 0; p + cfgTarget.length <= cfgPatched.length; p++) {
        if (_hasAt(cfgPatched, p, cfgTarget)) {
          cfgPatched.setRange(p, p + cfgBad.length, cfgBad);
          cfgPatchedCount++;
          p += cfgBad.length - 1;
        }
      }
      expect(cfgPatchedCount, greaterThanOrEqualTo(1));
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(cfgPatched),
        invalidPackage(),
      );
    });

    test('加密条目：图片按损坏跳过（回落纯色）；配置加密 → 主题包无效', () async {
      final zipBytes = buildArchive(<ArchiveFile>[
        configEntry(
          themeWithId(
            't1',
            const ReaderThemeStyle(bgImage: 'pic.png', bgType: 2),
          ),
        ),
        ArchiveFile('pic.png', _pngBytes.length, _pngBytes),
      ]);
      // 图片条目置加密标记（general purpose bit flag bit0）
      final imgEnc = Uint8List.fromList(zipBytes);
      final imgPos = _locateCentral(imgEnc, 'pic.png');
      expect(imgPos, isNotNull);
      _writeU16(imgEnc, imgPos! + 8, 0x1);
      final pkg = await ReaderThemePackage.decodeZipToImportJson(imgEnc);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 0);
      expect(decoded.style.bgImage, isEmpty);
      expect(pkg.storedImageIds, isEmpty);

      // 配置条目加密 → 整包无效
      final cfgEnc = Uint8List.fromList(zipBytes);
      final cfgPos = _locateCentral(cfgEnc, ReaderThemePackage.configEntryName);
      expect(cfgPos, isNotNull);
      _writeU16(cfgEnc, cfgPos! + 8, 0x1);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(cfgEnc),
        invalidPackage(),
      );
    });

    test('不支持的压缩方式：图片按损坏跳过（回落纯色）；配置 → 主题包无效',
        () async {
      final zipBytes = buildArchive(<ArchiveFile>[
        configEntry(
          themeWithId(
            't1',
            const ReaderThemeStyle(bgImage: 'pic.png', bgType: 2),
          ),
        ),
        ArchiveFile('pic.png', _pngBytes.length, _pngBytes),
      ]);
      // 图片条目压缩方式改为 bzip2(12)（不支持）
      final imgBad = Uint8List.fromList(zipBytes);
      final imgPos = _locateCentral(imgBad, 'pic.png');
      expect(imgPos, isNotNull);
      _writeU16(imgBad, imgPos! + 10, 12);
      final pkg = await ReaderThemePackage.decodeZipToImportJson(imgBad);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 0);
      expect(decoded.style.bgImage, isEmpty);
      expect(pkg.storedImageIds, isEmpty);

      // 配置条目压缩方式不支持 → 整包无效
      final cfgBad = Uint8List.fromList(zipBytes);
      final cfgPos = _locateCentral(cfgBad, ReaderThemePackage.configEntryName);
      expect(cfgPos, isNotNull);
      _writeU16(cfgBad, cfgPos! + 10, 12);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(cfgBad),
        invalidPackage(),
      );
    });

    test('解压结果大小与声明大小不一致按损坏处理（图片跳过 / 配置无效）',
        () async {
      // 图片：声明 10 字节、实际 68 字节 → 损坏跳过 → 回落纯色
      final imgZip = buildArchive(<ArchiveFile>[
        configEntry(
          themeWithId(
            't1',
            const ReaderThemeStyle(bgImage: 'pic.png', bgType: 2),
          ),
        ),
        ArchiveFile('pic.png', 10, _pngBytes),
      ]);
      final pkg = await ReaderThemePackage.decodeZipToImportJson(imgZip);
      final decoded = ReaderThemeCodec.decodeAll(pkg.json).single;
      expect(decoded.style.bgType, 0);
      expect(decoded.style.bgImage, isEmpty);
      expect(pkg.storedImageIds, isEmpty);

      // 配置：声明大小不一致 → 整包无效
      final cfgBytes = utf8.encode(
        ReaderThemeCodec.encode(themeWithId('t1', const ReaderThemeStyle())),
      );
      final cfgZip = buildArchive(<ArchiveFile>[
        ArchiveFile(
          ReaderThemePackage.configEntryName,
          cfgBytes.length + 5,
          cfgBytes,
        ),
      ]);
      await expectLater(
        ReaderThemePackage.decodeZipToImportJson(cfgZip),
        invalidPackage(),
      );
    });

    test('解压过程中超过总大小上限 → 主题包无效', () async {
      final cfgBytes = utf8.encode(
        ReaderThemeCodec.encode(
          themeWithId(
            't1',
            const ReaderThemeStyle(bgImage: 'pic.png', bgType: 2),
          ),
        ),
      );
      final orig = ReaderThemePackage.debugMaxTotalBytesOverride;
      // 总额上限 = 配置长度 + 50（不足再容纳 68 字节图片）
      ReaderThemePackage.debugMaxTotalBytesOverride = cfgBytes.length + 50;
      try {
        // (a) 声明大小超剩余总额（68 > 50）→ 读取前拦截
        final zipDeclared = buildArchive(<ArchiveFile>[
          ArchiveFile(
            ReaderThemePackage.configEntryName,
            cfgBytes.length,
            cfgBytes,
          ),
          ArchiveFile('pic.png', _pngBytes.length, _pngBytes),
        ]);
        await expectLater(
          ReaderThemePackage.decodeZipToImportJson(zipDeclared),
          invalidPackage(),
        );

        // (b) 声明较小（20，通过声明检查）但实际解压 68 → 解压过程中超限
        final zipActual = buildArchive(<ArchiveFile>[
          ArchiveFile(
            ReaderThemePackage.configEntryName,
            cfgBytes.length,
            cfgBytes,
          ),
          ArchiveFile('pic.png', 20, _pngBytes),
        ]);
        await expectLater(
          ReaderThemePackage.decodeZipToImportJson(zipActual),
          invalidPackage(),
        );
      } finally {
        ReaderThemePackage.debugMaxTotalBytesOverride = orig;
      }
    });
  });
}

/// 测试辅助：把 zip 内指定条目的压缩数据后半段清零（模拟截断/损坏条目）
bool _corruptEntryData(Uint8List bytes, String name) {
  int u16(int off) => bytes[off] | (bytes[off + 1] << 8);
  int u32(int off) =>
      bytes[off] |
      (bytes[off + 1] << 8) |
      (bytes[off + 2] << 16) |
      (bytes[off + 3] << 24);
  int? localOffset;
  int? compressedSize;
  for (var p = 0; p + 46 <= bytes.length; p++) {
    if (bytes[p] != 0x50 ||
        bytes[p + 1] != 0x4b ||
        bytes[p + 2] != 0x01 ||
        bytes[p + 3] != 0x02) {
      continue;
    }
    final nameLen = u16(p + 28);
    if (p + 46 + nameLen > bytes.length) continue;
    final entryName = utf8.decode(bytes.sublist(p + 46, p + 46 + nameLen));
    if (entryName != name) continue;
    compressedSize = u32(p + 20);
    localOffset = u32(p + 42);
    break;
  }
  if (localOffset == null || compressedSize == null) return false;
  final nameLen = u16(localOffset + 26);
  final extraLen = u16(localOffset + 28);
  final dataStart = localOffset + 30 + nameLen + extraLen;
  if (compressedSize <= 0 || dataStart + compressedSize > bytes.length) {
    return false;
  }
  final tailStart = dataStart + compressedSize ~/ 2;
  for (var i = tailStart; i < dataStart + compressedSize; i++) {
    bytes[i] = 0;
  }
  return true;
}

/// 查找 EOCD 签名偏移（未找到返回 -1）
int _findEocd(Uint8List bytes) {
  for (var i = bytes.length - 22; i >= 0; i--) {
    if (bytes[i] == 0x50 &&
        bytes[i + 1] == 0x4b &&
        bytes[i + 2] == 0x05 &&
        bytes[i + 3] == 0x06) {
      return i;
    }
  }
  return -1;
}

void _writeU16(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >> 8) & 0xFF;
}

void _writeU32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >> 8) & 0xFF;
  bytes[offset + 2] = (value >> 16) & 0xFF;
  bytes[offset + 3] = (value >> 24) & 0xFF;
}

bool _hasAt(List<int> bytes, int offset, List<int> pattern) {
  if (offset < 0 || offset + pattern.length > bytes.length) return false;
  for (var i = 0; i < pattern.length; i++) {
    if (bytes[offset + i] != pattern[i]) return false;
  }
  return true;
}

/// 定位指定条目名的中央目录头偏移（未找到返回 null）
int? _locateCentral(Uint8List bytes, String name) {
  final target = utf8.encode(name);
  for (var p = 0; p + 46 <= bytes.length; p++) {
    if (bytes[p] == 0x50 &&
        bytes[p + 1] == 0x4b &&
        bytes[p + 2] == 0x01 &&
        bytes[p + 3] == 0x02) {
      final nameLen = bytes[p + 28] | (bytes[p + 29] << 8);
      if (nameLen == target.length && _hasAt(bytes, p + 46, target)) {
        return p;
      }
    }
  }
  return null;
}