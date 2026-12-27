// [背景图片/背景透明度 | 2026-12-27] 阅读主题包（含背景图片）的导出/分享/
// 导入编解码 — 全栈工程师
//
// 语义基准（参考版 legado-with-MD3 `ReadStyleRepository`）：
// - 导出：`export(config)` 把背景图文件（`backgroundPath` 解析出的实体）
//   与 `config.json` 一起放进 zip，config 内的图片引用改写为**导出目录内
//   的裸文件名**（`addBackgroundFile` → 重写 `bgStr`）；
// - 导入：`import(byteArray)` 解压到缓存目录 → 解析 config →
//   `importBackground`：type!=2 原样/校验颜色；type==2 取裸文件名，包内
//   没有该文件时按原路径回落（渲染侧文件缺失回落纯色）。
//
// 我方差异（登记）：
// - 主题 JSON 结构是我方 `legado.readerTheme` 形态（非参考版 Config），
//   打包结构对齐参考版：zip 根 = `config.json` + 图片文件（裸文件名，
//   内容 md5 命名天然去重）；单份主题 config.json 为单对象、多份为数组
//   （与我方既有 JSON 导出形态一致，`ReaderThemeCodec.decodeAll` 双形态
//   可解析）。
// - 导入侧图片落盘走 `ReaderBackgroundImageStore.storeBytesTracked`
//   （可迁移相对标识），不保留参考版的原始文件名；包内缺失对应图片文件
//   时该模式回落纯色（bgType=0、标识清空），不携带死引用。
//
// 安全口径（2026-12-28 复审强化）：
// - 网页平台不支持导出/导入/分享主题包 zip（解压库在网页上会先把整条
//   数据解压到内存再交给限长输出，限额无法约束内存占用）——与
//   `ReaderBackgroundImageStore` 的 web 口径一致；纯 JSON 主题导入不受
//   影响。入口（[isWebPlatform]）在读取文件之前拦截并给出明确提示，
//   解包/打包函数内部同样抛 `UnsupportedError` 兜底。
// - 压缩文件大小上限 [maxArchiveBytes]（128MB）：导入前（平台文件大小）
//   与解包入口双重校验；**导出编码结果同样不得超过该上限**（超出时仅
//   导出裸名引用、不携带图片实体）。
// - 条目数上限 [maxEntries]、中央目录大小上限 [maxCentralDirectoryBytes]；
// - 逐条读取前检查声明解压大小，并限量流式解压（单条图片 ≤
//   [maxEntryBytes]=32MB、config.json ≤ [maxConfigBytes]=4MB、解压总量
//   ≤ [maxTotalBytes]=maxConfigBytes+2×maxEntryBytes=68MB，超限立即中止
//   解压）；
// - 只读取根目录 `config.json` 与**主题实际引用的**图片条目（其它条目/
//   含目录/`..`/隐藏文件/未引用图片一律跳过，不解压不读入）；逐张
//   「解压 → 立即落盘 → 释放内存」，不同时把所有图片留在内存；
// - 解压校验：压缩方法仅允许 store(0)/deflate(8)（其它按损坏条目处理）；
//   解压后实际大小必须等于条目声明大小（不一致按损坏条目处理）；加密
//   条目按损坏处理；单条读取/解压/校验/落盘出错按缺失跳过（不影响其它
//   条目）；配置缺失/损坏或任一限额超出 →
//   `FormatException(AppStrings.readerThemePackageInvalid)`。
// - 导出只带走应用自有图片目录内（`reader_backgrounds/<md5>.<ext>` 相对
//   标识）的图片实体；参考版/旧备份携带的绝对路径在显示侧仍可用，但
//   导出时不带走（改为裸名引用导出）。
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;

import '../l10n/app_strings.dart';
import '../models/reader_theme.dart';
import 'reader_background_image_store.dart';

/// 主题包解包结果
class ReaderThemeImportPackage {
  const ReaderThemeImportPackage({
    required this.json,
    this.storedImageIds = const <String>[],
  });

  /// 可导入 JSON 文本（单对象/数组形态由 [ReaderThemeCodec.decodeAll] 消费）
  final String json;

  /// 本次解包**新写入磁盘**的图片标识（原先不存在）。
  ///
  /// 导入主题失败时调用方据此回收本次落盘的新图；成功时这些图已随主题
  /// 入库（孤儿清理按引用保留）。
  final List<String> storedImageIds;
}

/// 解压限额超出（内部信号：一律转为「主题包无效」提示）
class _ZipLimitExceeded implements Exception {
  const _ZipLimitExceeded();
}

/// 限长解压输出：写入时立即校验单条/剩余总量，超限抛 [_ZipLimitExceeded]
/// 中止解压（不等待整条解压完成，防 zip 炸弹）
class _BoundedSink extends OutputStream {
  _BoundedSink({required this.maxEntryBytes, required this.remainingTotal})
    : super(byteOrder: ByteOrder.littleEndian);

  final int maxEntryBytes;

  /// 本次条目可用的解压总预算（总上限 − 已用）
  final int remainingTotal;

  final BytesBuilder _bytes = BytesBuilder(copy: true);
  int _length = 0;

  @override
  int get length => _length;

  @override
  void clear() {
    _length = 0;
    _bytes.clear();
  }

  @override
  void flush() {}

  void _reserve(int count) {
    final next = _length + count;
    if (next > maxEntryBytes || next > remainingTotal) {
      throw const _ZipLimitExceeded();
    }
  }

  @override
  void writeByte(int value) {
    _reserve(1);
    _bytes.addByte(value);
    _length++;
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = min(length ?? bytes.length, bytes.length);
    if (count <= 0) return;
    _reserve(count);
    _bytes.add(
      bytes is Uint8List
          ? Uint8List.sublistView(bytes, 0, count)
          : bytes.sublist(0, count),
    );
    _length += count;
  }

  @override
  void writeStream(InputStream stream) {
    while (!stream.isEOS) {
      // archive 4.0.9 的 InputStream.length 是「剩余可读字节」
      final remaining = stream.length;
      if (remaining <= 0) break;
      final take = min(remaining, 8192);
      writeBytes(stream.readBytes(take).toUint8List());
    }
  }

  @override
  Uint8List subset(int start, [int? end]) {
    final all = _bytes.toBytes();
    final stop = end ?? all.length;
    if (start < 0 || start >= stop || stop > all.length) return Uint8List(0);
    return Uint8List.sublistView(all, start, stop);
  }

  @override
  Uint8List getBytes() => _bytes.toBytes();
}

/// 主题包 zip 编解码（导出/分享打包图片、导入恢复图片）
class ReaderThemePackage {
  ReaderThemePackage._();

  /// zip 内主题配置条目名（对齐参考版 `config.json`）
  static const String configEntryName = 'config.json';

  /// 主题包 zip 压缩文件大小上限（128MB）：导入前（屏幕层平台文件大小）
  /// 与解包入口双重校验；**导出编码结果亦不得超过该上限**（见 [buildZip]）
  static const int maxArchiveBytes = 128 * 1024 * 1024;

  /// 单张图片条目解压后大小上限（32MB，与保存图片上限一致）
  static const int maxEntryBytes = ReaderBackgroundImageStore.maxBytes;

  /// `config.json` 解压后大小上限（4MB；单独设置较小上限）
  static const int maxConfigBytes = 4 * 1024 * 1024;

  /// 解压后总字节上限（config + 实际被引用的图片）
  ///
  /// = `maxConfigBytes`（4MB）+ 两张图片上限（2 × `maxEntryBytes` = 64MB）
  /// = 68MB。依据：单张图片上限 32MB（与保存上限一致），单个主题最多
  /// 日/夜两张图；配置文件本身也计入总量，故预算按「配置文件上限 + 两张
  /// 图片上限」给足，避免两张接近 32MB 的合法图片 + 配置文件被误判超限。
  /// 导入逐图「解压 → 落盘 → 释放内存」，内存峰值仅与单张图有关，总量
  /// 上限用于约束落盘写入量并拒绝异常大包；导出侧以同一上限作为图片
  /// 实体累计预算（见 [buildZip]），保证导出包不超过导入允许的大小。
  static const int maxTotalBytes =
      maxConfigBytes + 2 * maxEntryBytes;

  /// 条目数量上限（1 份配置 + 最多 127 张图片，够多主题批量导出）
  static const int maxEntries = 128;

  /// 中央目录字节上限（4MB）
  static const int maxCentralDirectoryBytes = 4 * 1024 * 1024;

  /// 允许作为图片实体的条目扩展名（小写、无点；与
  /// [ReaderBackgroundImageStore] 同口径）
  static const Set<String> _imageExts = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
  };

  /// [测试缝隙] 强制按网页平台处理（生产恒为 false；VM 测试无法改变
  /// `kIsWeb` 常量，用于验证网页平台不支持 zip 导入分支）
  @visibleForTesting
  static bool debugForceWeb = false;

  /// [测试缝隙] 导出图片实体累计预算（默认 [maxTotalBytes]，与导入解压
  /// 总量上限一致；测试可调小以验证超预算时不携带超出图片）
  @visibleForTesting
  static int debugExportImageBudget = maxTotalBytes;

  /// [测试缝隙] 导出压缩包体积上限（默认 [maxArchiveBytes]，与导入上限
  /// 一致；超出时剔除图片实体只导出裸名引用）
  @visibleForTesting
  static int debugExportArchiveLimit = maxArchiveBytes;

  /// [测试缝隙] 覆盖解压总量上限（默认 null = [maxTotalBytes]；测试可调小
  /// 以验证总大小超限分支）
  @visibleForTesting
  static int? debugMaxTotalBytesOverride;

  /// 统一「是否网页平台」判断（`kIsWeb`；测试经 [debugForceWeb] 模拟）。
  ///
  /// 网页平台上主题包的导入/导出/分享均不支持：解压库在网页上会先把整条
  /// 数据解压到内存再交给限长输出，限额无法约束内存占用；文件选择组件
  /// 在网页上未要求返回内容时给出的是数据地址而非文件路径。导入/导出
  /// 入口须在**读取文件之前**检查本判断（纯 JSON 主题导入不受影响）。
  static bool get isWebPlatform => kIsWeb || debugForceWeb;

  /// 文件名是否为主题包 zip（仅按文件名判断，不读取文件内容）：网页平台
  /// 在读取文件之前用它拦截 zip 导入
  static bool isZipFileName(String name) =>
      name.trim().toLowerCase().endsWith('.zip');

  /// 是否需要打包图片（任一主题日/夜引用了背景图）；false = 走既有纯
  /// JSON 导出/分享链路
  static bool needsPackage(Iterable<ReaderTheme> themes) =>
      themes.any((theme) => theme.style.usesAnyBackgroundImage);

  /// 构建主题包 zip：`config.json`（图片字段改写为裸文件名）+ 图片文件。
  ///
  /// - 图片实体只从应用自有图片目录读取（
  ///   [ReaderBackgroundImageStore.isOwnedUsableSync]：形如
  ///   `reader_backgrounds/<md5>.<ext>` 的相对标识且实体可用）；参考版/
  ///   旧备份携带的绝对路径在显示侧仍可用，但导出时不带走文件实体。
  /// - 文件缺失/非自有路径/不可用时不携带实体，仍导出裸文件名引用
  ///   （导入侧按缺失回落纯色）。
  /// - 同内容图片（md5 标识相同）去重为一个条目；裸文件名冲突（不同内容
  ///   同名）自动加 `-N` 后缀。
  /// - 上限与导入一致：单张实体 > [maxEntryBytes] 或累计 >
  ///   [debugExportImageBudget]（默认 [maxTotalBytes]）时不携带超出预算
  ///   的图片；编码结果若仍超 [debugExportArchiveLimit]（默认
  ///   [maxArchiveBytes]）则剔除全部图片实体只导出裸名引用——
  ///   **导出的主题包不会超过导入允许的大小**。
  static Future<Uint8List> buildZip(List<ReaderTheme> themes) async {
    // 网页平台不支持主题包（导出/分享入口已在生成前提示并拦截，此处兜底）
    if (isWebPlatform) {
      throw UnsupportedError(AppStrings.readerThemePackageWebUnsupported);
    }
    await ReaderBackgroundImageStore.ensureWarm();
    final imageBytes = <String, Uint8List>{}; // 裸文件名 → 实体字节
    final usedNames = <String, String>{}; // 裸文件名 → 来源标识（冲突判定）
    var totalBytes = 0;
    final imageBudget = debugExportImageBudget;

    Future<String> entryNameFor(
      String stored,
      String baseName,
    ) async {
      final existing = usedNames[baseName];
      if (existing == null) {
        usedNames[baseName] = stored;
        return baseName;
      }
      if (existing == stored) return baseName;
      // 不同内容同名：加 -N 后缀直到不冲突
      final dot = baseName.lastIndexOf('.');
      final stem = dot > 0 ? baseName.substring(0, dot) : baseName;
      final ext = dot > 0 ? baseName.substring(dot) : '';
      var index = 2;
      String candidate;
      do {
        candidate = '$stem-$index$ext';
        index++;
      } while (usedNames.containsKey(candidate));
      usedNames[candidate] = stored;
      return candidate;
    }

    final rewritten = <ReaderTheme>[];
    for (final theme in themes) {
      var style = theme.style;
      for (final isNight in <bool>[false, true]) {
        final stored = isNight ? style.nightBgImage : style.bgImage;
        final type = isNight ? style.bgTypeNight : style.bgType;
        if (type == 0 || stored.trim().isEmpty) continue;
        final baseName = _baseName(stored);
        final entryName = await entryNameFor(stored, baseName);
        if (!imageBytes.containsKey(entryName)) {
          // 只打包应用自有图片目录内的图片（相对可迁移标识）；绝对路径
          // （参考版/旧备份）显示时仍可用，但导出不带走其文件实体
          if (ReaderBackgroundImageStore.isOwnedUsableSync(stored)) {
            final resolved = ReaderBackgroundImageStore.resolveSync(stored);
            try {
              final file = File(resolved);
              final length = await file.length();
              if (length > 0 &&
                  length <= maxEntryBytes &&
                  totalBytes + length <= imageBudget) {
                final bytes = await file.readAsBytes();
                if (bytes.isNotEmpty) {
                  imageBytes[entryName] = bytes;
                  totalBytes += bytes.length;
                }
              }
            } catch (_) {
              // 读取失败：不携带实体（导入侧缺失回落纯色）
            }
          }
        }
        style = isNight
            ? style.copyWith(nightBgImage: entryName)
            : style.copyWith(bgImage: entryName);
      }
      rewritten.add(theme.copyWith(style: style));
    }

    final configText = rewritten.length == 1
        ? ReaderThemeCodec.encode(rewritten.single)
        : const JsonEncoder.withIndent('  ').convert(<Map<String, dynamic>>[
            for (final theme in rewritten) theme.toJson(),
          ]);
    final configBytes = Uint8List.fromList(utf8.encode(configText));

    final archive = Archive()
      ..add(ArchiveFile(configEntryName, configBytes.length, configBytes));
    for (final entry in imageBytes.entries) {
      final bytes = entry.value;
      if (bytes.isEmpty) continue;
      archive.add(ArchiveFile(entry.key, bytes.length, bytes));
    }
    final encoded = ZipEncoder().encodeBytes(archive);
    if (encoded.length <= debugExportArchiveLimit) return encoded;
    // 兜底：预算内图片 + 配置编码后仍超导出/导入体积上限（68MB 预算下
    // 正常不会发生）——剔除图片实体，仅导出裸名引用（导入侧按缺失回落
    // 纯色），保证导出包不超过导入允许的大小
    final fallback = Archive()
      ..add(ArchiveFile(configEntryName, configBytes.length, configBytes));
    return ZipEncoder().encodeBytes(fallback);
  }

  /// 解析主题包 zip → 导入结果（可导入 JSON + 本次新落盘图片标识）。
  ///
  /// - 网页平台整包导入不支持：抛 `UnsupportedError`（纯 JSON 主题导入
  ///   不受影响，走既有 `ReaderThemeCodec` 链路）；
  /// - 解包前校验压缩大小 [maxArchiveBytes]；超限/损坏/缺 config/主题
  ///   JSON 非法 → 抛 `FormatException`（超限与结构损坏统一为
  ///   [AppStrings.readerThemePackageInvalid]）；
  /// - 只解压主题实际引用的图片（未被引用的条目跳过）；每张图片「解压
  ///   → 立即落盘（可迁移标识）→ 释放内存」；包内缺失/损坏实体 → 该
  ///   模式回落纯色（标识清空、bgType=0）。
  static Future<ReaderThemeImportPackage> decodeZipToImportJson(
    Uint8List zipBytes,
  ) async {
    // 网页平台不支持主题包 zip 导入：archive 在网页上的解压实现会先把
    // 整条数据解压到内存再交给限长输出，限额无法约束内存占用（导入入口
    // 已在读取文件前按 [isWebPlatform] + [isZipFileName] 拦截，此处兜底）
    if (isWebPlatform) {
      throw UnsupportedError(AppStrings.readerThemePackageWebUnsupported);
    }
    final totalLimit = debugMaxTotalBytesOverride ?? maxTotalBytes;
    if (zipBytes.isEmpty || zipBytes.length > maxArchiveBytes) {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    final headers = _parseCentralDirectory(zipBytes);
    ZipFileHeader? configHeader;
    final imageHeaders = <String, ZipFileHeader>{};
    for (final header in headers) {
      final name = header.filename;
      if (!_isSafeEntryName(name)) continue;
      // 目录条目（名字以 / 结尾或 unix 目录属性）跳过
      final externalType = (header.externalFileAttributes >> 16) & 0xf000;
      if (name.endsWith('/') || externalType == 0x4000) continue;
      if (name == configEntryName) {
        configHeader = header;
        continue;
      }
      if (_isAllowedImageName(name)) imageHeaders[name] = header;
    }
    if (configHeader == null) {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    final configLimit = min(maxConfigBytes, totalLimit);
    final Uint8List rawBytes;
    try {
      rawBytes = _readEntry(
        zipBytes,
        configHeader,
        maxEntryBytes: configLimit,
        remainingTotal: configLimit,
      );
    } on _ZipLimitExceeded {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    } catch (_) {
      // 配置条目损坏/截断/加密/不支持的压缩方式/大小不符：整包无效
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    if (rawBytes.isEmpty) {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    final List<ReaderTheme> themes;
    try {
      themes = ReaderThemeCodec.decodeAll(
        utf8.decode(rawBytes, allowMalformed: true),
      );
    } on FormatException {
      rethrow;
    }

    // 只解压主题实际引用的图片；逐张「解压 → 落盘 → 释放内存」
    final referenced = _referencedImageNames(themes);
    var usedTotal = rawBytes.length;
    final storedIds = <String, String>{}; // 裸文件名 → 已落盘标识
    final storedImageIds = <String>[]; // 本次新写入（供导入失败回收）
    for (final entry in imageHeaders.entries) {
      final name = entry.key;
      if (!referenced.contains(name)) continue;
      try {
        final bytes = _readEntry(
          zipBytes,
          entry.value,
          maxEntryBytes: maxEntryBytes,
          remainingTotal: totalLimit - usedTotal,
        );
        usedTotal += bytes.length;
        if (bytes.isEmpty) continue;
        final saved = await ReaderBackgroundImageStore.storeBytesTracked(
          bytes,
          originalName: name,
        );
        if (saved.created) storedImageIds.add(saved.id);
        storedIds[name] = saved.id;
      } on _ZipLimitExceeded {
        // 超出限额（声明或实际解压）→ 整包无效
        throw FormatException(AppStrings.readerThemePackageInvalid);
      } catch (_) {
        // 单条读取/解压/校验/落盘失败（截断/损坏/加密/压缩方式不支持/
        // 大小不符/不可解码）：按缺失处理，不影响其它条目
      }
    }

    final restored = <ReaderTheme>[
      for (final theme in themes) _applyStoredImages(theme, storedIds),
    ];
    return ReaderThemeImportPackage(
      json: jsonEncode(<Map<String, dynamic>>[
        for (final theme in restored) theme.toJson(),
      ]),
      storedImageIds: storedImageIds,
    );
  }

  /// 收集主题实际引用的图片裸文件名（`bgType != 0` 且标识非空；取
  /// basename，与导出侧改写、导入侧回填口径一致）
  static Set<String> _referencedImageNames(Iterable<ReaderTheme> themes) {
    final names = <String>{};
    for (final theme in themes) {
      final style = theme.style;
      if (style.bgType != 0 && style.bgImage.trim().isNotEmpty) {
        names.add(_baseName(style.bgImage.trim()));
      }
      if (style.bgTypeNight != 0 && style.nightBgImage.trim().isNotEmpty) {
        names.add(_baseName(style.nightBgImage.trim()));
      }
    }
    return names;
  }

  /// 解析中央目录：EOCD 预检（条目数/目录大小/偏移越界/分卷/zip64
  /// 不支持）+ 逐条读取目录项（不读条目数据，防 symlink 等提前解压）
  static List<ZipFileHeader> _parseCentralDirectory(Uint8List bytes) {
    final eocd = _findEocdOffset(bytes);
    if (eocd < 0) {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    int u16(int offset) => bytes[offset] | (bytes[offset + 1] << 8);
    int u32(int offset) =>
        bytes[offset] |
        (bytes[offset + 1] << 8) |
        (bytes[offset + 2] << 16) |
        (bytes[offset + 3] << 24);
    final diskNumber = u16(eocd + 4);
    final cdStartDisk = u16(eocd + 6);
    final entries = u16(eocd + 10);
    final cdSize = u32(eocd + 12);
    final cdOffset = u32(eocd + 16);
    // 分卷 / zip64 标记（0xffff / 0xffffffff）：主题包不需要支持，按无效
    if (diskNumber != 0 ||
        cdStartDisk != 0 ||
        entries == 0xffff ||
        cdSize == 0xffffffff ||
        cdOffset == 0xffffffff) {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    if (entries == 0 ||
        entries > maxEntries ||
        cdSize <= 0 ||
        cdSize > maxCentralDirectoryBytes ||
        cdOffset + cdSize > bytes.length) {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    final InputStream dirStream;
    try {
      dirStream = InputMemoryStream(
        bytes,
        offset: cdOffset,
        length: cdSize,
      );
    } catch (_) {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    final headers = <ZipFileHeader>[];
    while (dirStream.length >= 46) {
      try {
        final sig = dirStream.readUint32();
        if (sig != ZipFileHeader.signature) break;
        final header = ZipFileHeader()..read(dirStream);
        headers.add(header);
      } catch (_) {
        throw FormatException(AppStrings.readerThemePackageInvalid);
      }
      if (headers.length > maxEntries) {
        throw FormatException(AppStrings.readerThemePackageInvalid);
      }
    }
    if (headers.isEmpty) {
      throw FormatException(AppStrings.readerThemePackageInvalid);
    }
    return headers;
  }

  /// 从尾部扫描 EOCD（End of Central Directory）签名偏移；未找到返回 -1
  static int _findEocdOffset(Uint8List bytes) {
    if (bytes.length < 22) return -1;
    final tailLength = min(bytes.length, 22 + 0xffff);
    final start = bytes.length - tailLength;
    for (var i = bytes.length - 22; i >= start; i--) {
      if (bytes[i] == 0x50 &&
          bytes[i + 1] == 0x4b &&
          bytes[i + 2] == 0x05 &&
          bytes[i + 3] == 0x06) {
        return i;
      }
    }
    return -1;
  }

  /// 限长读取单个条目（先查声明大小，再限量流式解压 + 解压校验）。
  ///
  /// - 声明解压大小超 [maxEntryBytes] 或超 [remainingTotal] → 抛
  ///   [_ZipLimitExceeded]（整包无效）；
  /// - 压缩方法非 store(0)/deflate(8)、加密、本地头越界、本地与中央目录
  ///   压缩方式不一致、解压结果大小 ≠ 条目声明大小、数据截断损坏 → 抛
  ///   [FormatException]（由调用方按「条目损坏」或「配置损坏」处理）。
  static Uint8List _readEntry(
    Uint8List zipBytes,
    ZipFileHeader header, {
    required int maxEntryBytes,
    required int remainingTotal,
  }) {
    if (header.uncompressedSize < 0 ||
        header.uncompressedSize > maxEntryBytes ||
        header.uncompressedSize > remainingTotal) {
      throw const _ZipLimitExceeded();
    }
    // 只支持不压缩(0) 与 deflate(8)：其它压缩方式（bzip2=12/未知）按损坏
    // 条目处理。archive 会把未知压缩方式当作「不压缩」直接输出原始压缩
    // 字节，必须在解压前拦截。
    final int method = header.compressionMethod;
    if (method != 0 && method != 8) {
      throw const FormatException('unsupported compression method');
    }
    if ((header.generalPurposeBitFlag & 0x1) != 0) {
      throw const FormatException('encrypted entry');
    }
    if (header.localHeaderOffset < 0 ||
        header.localHeaderOffset >= zipBytes.length) {
      throw const FormatException('local header out of range');
    }
    final stream = InputMemoryStream(zipBytes)
      ..setPosition(header.localHeaderOffset);
    final file = ZipFile(header)..read(stream);
    // 本地文件夹头压缩方式须与中央目录一致（防中央声明 deflate、本地换
    // 其它方式绕过检查）
    final expectedType = method == 8
        ? CompressionType.deflate
        : CompressionType.none;
    if (file.compressionMethod != expectedType) {
      throw const FormatException('compression method mismatch');
    }
    final sink = _BoundedSink(
      maxEntryBytes: min(maxEntryBytes, remainingTotal),
      remainingTotal: remainingTotal,
    );
    file.decompress(sink);
    // 解压后实际大小必须等于条目声明大小；不一致按损坏处理
    if (sink.length != header.uncompressedSize) {
      throw const FormatException('uncompressed size mismatch');
    }
    return sink.getBytes();
  }

  /// 条目名安全校验：仅允许根目录裸文件名（禁目录分隔符/`..`/隐藏文件/
  /// NUL/超长名）；不合法条目直接跳过
  static bool _isSafeEntryName(String name) {
    if (name.isEmpty || name.length > 255) return false;
    if (name.startsWith('.')) return false;
    if (name.contains('/') ||
        name.contains('\\') ||
        name.contains('\u0000') ||
        name.contains('..')) {
      return false;
    }
    return true;
  }

  /// 允许作为图片实体的条目名（扩展名白名单，小写比较）
  static bool _isAllowedImageName(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return false;
    final ext = name.substring(dot + 1).toLowerCase();
    return _imageExts.contains(ext);
  }

  /// 单份主题：按已落盘的图片标识回填日/夜引用（无对应落盘结果 → 回落
  /// 纯色，不携带死引用）
  static ReaderTheme _applyStoredImages(
    ReaderTheme theme,
    Map<String, String> storedIds,
  ) {
    var style = theme.style;
    for (final isNight in <bool>[false, true]) {
      final stored = (isNight ? style.nightBgImage : style.bgImage).trim();
      final type = isNight ? style.bgTypeNight : style.bgType;
      if (type == 0 || stored.isEmpty) continue;
      // 导出侧已改写为裸文件名；绝对路径/相对标识（手工构造的包）取 basename
      final id = storedIds[_baseName(stored)];
      if (id == null) {
        style = isNight
            ? style.copyWith(nightBgImage: '', bgTypeNight: 0)
            : style.copyWith(bgImage: '', bgType: 0);
      } else {
        style = isNight
            ? style.copyWith(nightBgImage: id, bgTypeNight: 2)
            : style.copyWith(bgImage: id, bgType: 2);
      }
    }
    return theme.copyWith(style: style);
  }

  static String _baseName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final parts = normalized.split('/');
    return parts.isEmpty ? path : parts.last;
  }
}
