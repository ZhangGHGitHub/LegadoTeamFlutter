// [背景图片/背景透明度 | 2026-12-27] 阅读主题背景图落盘/解析/清理 — 全栈工程师
//
// 语义基准（参考版 legado-with-MD3）：
// - 参考版把背景图复制到 `externalFiles/bg/<baseName>_<millis>.<ext>`
//   （`ReadStyleRepository.saveBackgroundImage`），主题配置存绝对路径；
//   删除主题/替换图片时按「无引用即删」回收（`clearBgAndCache`）。
// - 我方 iOS 容器 UUID 会随重签名/重装变化，绝对路径不可迁移（与
//   `ThemeBackgroundImageStore` 同类问题）。故落盘按参考版「复制到应用
//   自有目录 + 内容哈希命名」，但主题 JSON 存**相对应用 Support 目录的
//   可迁移标识**（`reader_backgrounds/<md5>.<ext>`，正斜杠）；读取侧用
//   当前容器 Support 目录运行时拼接。绝对路径（参考版/旧备份携带）原样
//   透传，文件缺失时由调用方按「无图」回落纯色。
// - 与容器背景 store 分目录（`reader_backgrounds` vs `theme_backgrounds`）：
//   设置页 `ThemeBackgroundImageStore.cleanupOrphansSync` 只扫容器槽位，
//   反之本 store 只扫自有目录，互不误删。
// - 去重：同一张图重复选择命中同一哈希文件名，不重复写盘；原子写
//   （tmp+rename）、32MB 上限、引擎试解码校验与容器 store 同口径。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:path_provider/path_provider.dart';

import '../l10n/app_strings.dart';

/// 阅读主题背景图落盘/解析/清理
class ReaderBackgroundImageStore {
  ReaderBackgroundImageStore._();

  /// 相对应用 Support 目录的根子目录（独立于容器背景 `theme_backgrounds`）
  static const String subDir = 'reader_backgrounds';

  /// 单张图大小上限（32MB）：与容器背景图同口径
  static const int maxBytes = 32 * 1024 * 1024;

  /// 中断残留 `.tmp-*` 的最短保留时长：只清理超过该时长的临时文件，
  /// 避免与「正在写入的新图」竞争（与容器背景 store 同口径）。
  static const Duration tmpOrphanMinAge = Duration(minutes: 10);

  /// 允许的图片扩展名（小写、无点）；其余回落到 jpg
  static const Set<String> _imageExts = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
  };

  /// 自有正式文件名：`<32位小写md5>.<ext>`
  static final RegExp _ownedFileNamePattern = RegExp(
    r'^[0-9a-f]{32}\.(?:jpe?g|png|webp|gif|bmp)$',
  );

  /// 自有原子写临时文件名：`.<32位小写md5>.<ext>.tmp-<micros>`
  static final RegExp _tmpFileNamePattern = RegExp(
    r'^\.[0-9a-f]{32}\..+\.tmp-\d+$',
  );

  /// 测试 seam：应用 Support 目录获取（默认 path_provider）。
  /// 测试可覆盖为返回临时目录，避免触碰真实沙盒。
  static Future<Directory> Function() supportDir =
      getApplicationSupportDirectory;

  /// 缓存的 Support 绝对路径（[storeBytes]/[ensureWarm] 填充），供同步
  /// [resolveSync] 使用（阅读页 build 无 async 上下文）。
  static String? _supportPath;

  /// [背景图片] 最近写入图片的保护时长：孤儿清理跳过「刚写入、尚未被
  /// 主题引用」的自有图（防「保存图片 → 写入主题」窗口内被并发清理误删）
  @visibleForTesting
  static Duration recentWriteProtection = const Duration(minutes: 10);

  /// 最近写入/触碰的图片标识（`reader_backgrounds/<md5>.<ext>`）→ 保护
  /// 截止时间
  static final Map<String, DateTime> _recentWrites = <String, DateTime>{};

  /// 记录一次图片写入（保护至 [recentWriteProtection] 之后），顺带清理
  /// 过期项防无界增长
  static void _rememberWrite(String id, DateTime at) {
    final ttl = recentWriteProtection;
    if (ttl <= Duration.zero) return;
    _recentWrites.removeWhere((_, until) => !until.isAfter(at));
    _recentWrites[id] = at.add(ttl);
  }

  /// 标识是否仍在最近写入保护期内（过期即移除）
  static bool _isRecentlyWritten(String id, DateTime now) {
    final until = _recentWrites[id];
    if (until == null) return false;
    if (until.isAfter(now)) return true;
    _recentWrites.remove(id);
    return false;
  }

  /// 预热 [resolveSync] 的基目录缓存。
  static void warmWith(Directory dir) {
    _supportPath = dir.absolute.path;
  }

  /// 基目录缓存是否已就绪（[resolveSync] 可解析相对标识）
  static bool get isWarm => _supportPath != null;

  /// 测试隔离：清除基目录缓存与最近写入保护（生产不调用）
  @visibleForTesting
  static void resetWarmCache() {
    _supportPath = null;
    _recentWrites.clear();
  }

  /// 启动/首个消费者：确保基目录缓存可用；失败不抛出（解析侧优雅降级）。
  static Future<void> ensureWarm() async {
    if (_supportPath != null) return;
    try {
      warmWith(await supportDir());
    } catch (_) {
      // 基目录不可得：resolveSync 原样返回相对标识 → isUsableSync=false，
      // 阅读背景按「无图」回落纯色，不阻断页面渲染。
    }
  }

  /// 把 [bytes]（选图器/主题包导入链路）落盘到 `Support/reader_backgrounds/`，
  /// 返回相对可迁移标识（`reader_backgrounds/<md5>.<ext>`，正斜杠）。
  ///
  /// - 存前校验：空文件/超 [maxBytes]/引擎不可解码 → 抛 [FormatException]，
  ///   调用方提示并保留旧图。
  /// - 去重：目标文件名（内容哈希）已存在 → 不重复写盘。
  /// - 原子写：先落 `.tmp-<micros>` 再 rename，异常不留下半成品正式文件。
  /// - [originalName] 仅用于推断扩展名与错误提示（内容哈希才是文件名）。
  static Future<String> storeBytes(
    Uint8List bytes, {
    required String originalName,
  }) async =>
      (await storeBytesTracked(bytes, originalName: originalName)).id;

  /// 同 [storeBytes]，额外返回 [created]（目标文件是否由本次调用创建）。
  ///
  /// 调用方（选图/主题包导入）在后续保存主题失败或页面已关闭时据此回收
  /// 本次新建的图片；[created] 为 false（同内容文件已存在）时不回收，
  /// 避免误删其它主题正在引用的图片。
  ///
  /// 写入/触碰的标识登记进最近写入保护表：孤儿清理在保护期内不删除
  /// 尚未被主题引用的新图（防「保存图 → 写主题」窗口内被并发清理）。
  static Future<({String id, bool created})> storeBytesTracked(
    Uint8List bytes, {
    required String originalName,
  }) async {
    if (kIsWeb) {
      throw UnsupportedError(AppStrings.readerBackgroundWebUnsupported);
    }
    if (bytes.isEmpty) throw FormatException(AppStrings.imageContentEmpty);
    if (bytes.length > maxBytes) {
      throw FormatException(
        AppStrings.imageTooLarge(maxBytes ~/ (1024 * 1024)),
      );
    }
    await _validateDecodableBytes(bytes, originalName);

    final support = await supportDir();
    final supportPath = support.absolute.path;
    _supportPath = supportPath;

    final sep = Platform.pathSeparator;
    final dir = '$supportPath$sep$subDir';
    final digest = md5.convert(bytes).toString();
    final ext = _extensionOf(originalName);
    final fileName = '$digest.$ext';
    final id = '$subDir/$fileName';

    await Directory(dir).create(recursive: true);
    final target = File('$dir$sep$fileName');
    if (target.existsSync()) {
      _rememberWrite(id, DateTime.now());
      return (id: id, created: false);
    }

    final tmp = File(
      '$dir$sep.$fileName.tmp-${DateTime.now().microsecondsSinceEpoch}',
    );
    var created = true;
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      if (target.existsSync()) {
        // 并发写入同一内容：对方已落正式文件，丢弃本次临时文件
        await _safeDelete(tmp);
        created = false;
      } else {
        await tmp.rename(target.path);
      }
    } on FileSystemException {
      await _safeDelete(tmp);
      // rename 竞态：对方刚好同时落盘 → 视为成功
      if (!target.existsSync()) rethrow;
      created = false;
    }
    _rememberWrite(id, DateTime.now());
    return (id: id, created: created);
  }

  /// 同步：把主题存储值解析为真实文件路径。
  ///
  /// - 空串 → 空串（无图）。
  /// - 绝对路径（`/...`、Windows 盘符、参考版/旧备份携带的路径）→ 原样返回，
  ///   由 [isUsableSync] 检查存在性。
  /// - 相对可迁移标识 → 拼到当前 Support 目录；基目录未预热时原样返回，
  ///   调用方按「文件不存在」优雅降级。
  static String resolveSync(String stored) {
    if (stored.isEmpty) return '';
    if (stored.startsWith('/')) return stored;
    if (File(stored).isAbsolute) return stored;
    final root = _supportPath;
    if (root == null) return stored;
    return '$root${Platform.pathSeparator}'
        '${stored.replaceAll('/', Platform.pathSeparator)}';
  }

  /// 同步：存储值对应的图片当前是否可用（存在且非空文件）。
  ///
  /// 缺失返回 false → 阅读背景回落主题纯色（不抛异常）。
  /// 含 `..` 段的路径一律视为不可用（主题文件内容可能被篡改，防路径穿越）。
  static bool isUsableSync(String stored) {
    if (stored.isEmpty) return false;
    final resolved = resolveSync(stored);
    if (resolved.isEmpty) return false;
    if (_hasParentSegment(resolved)) return false;
    try {
      final file = File(resolved);
      return file.existsSync() && file.lengthSync() > 0;
    } catch (_) {
      return false;
    }
  }

  /// 同步：存储值是否为本应用自有图片目录内的可迁移标识且实体可用
  /// （`reader_backgrounds/<md5>.<ext>` 形态；用于导出打包白名单）。
  ///
  /// 导入的旧主题/旧备份可能携带参考版绝对路径（显示侧经 [isUsableSync]
  /// 仍可用），但导出打包只带走自有目录内的图片，避免主题指向任意本地
  /// 文件时被带入导出包。
  static bool isOwnedUsableSync(String stored) {
    if (stored.isEmpty || kIsWeb) return false;
    final normalized = stored.replaceAll('\\', '/').trim();
    final prefix = '$subDir/';
    if (!normalized.startsWith(prefix)) return false;
    final name = normalized.substring(prefix.length);
    if (!_ownedFileNamePattern.hasMatch(name)) return false;
    return isUsableSync(normalized);
  }

  /// 删除自有背景图文件；只处理 Support 根目录内的路径。
  ///
  /// - 相对标识 → 当前 Support 目录拼接后删除。
  /// - 绝对路径 → 仅当其位于当前 Support 目录内才删除，外部/参考版设备
  ///   路径不动。
  /// - 文件不存在 / 删除失败静默（清理是尽力而为）。
  static Future<bool> deleteOwned(String stored) async {
    if (stored.isEmpty || kIsWeb) return false;
    await ensureWarm();
    final root = _supportPath;
    if (root == null) return false;
    final resolved = resolveSync(stored);
    if (resolved.isEmpty) return false;
    // 防路径穿越：含 `..` 段一律不删。
    if (_hasParentSegment(resolved)) return false;
    final owned = resolved.startsWith(
      '$root${Platform.pathSeparator}$subDir${Platform.pathSeparator}',
    );
    if (!owned) return false;
    try {
      final file = File(resolved);
      // 先同步判存在：缺失是常见回落路径，避免无谓的异步 IO 往返
      if (!file.existsSync()) {
        _recentWrites.remove('$subDir/${_baseName(resolved)}');
        return false;
      }
      await file.delete();
      _recentWrites.remove('$subDir/${_baseName(resolved)}');
      return true;
    } catch (_) {
      // 清理失败不影响主流程
      return false;
    }
  }

  /// 低成本孤儿清理（主题库变更可能使图片引用失效后调用）：删除自有目录中
  /// 未被引用的图片与**超过 [tmpOrphanMinAge] 的**中断残留临时文件；非自有
  /// 命名不动。
  ///
  /// [keep] 为当前仍被引用的主题存储值（相对标识或绝对路径均可）。
  /// 返回删除数量。基目录未预热/目录不存在时返回 0（不触发平台通道）。
  static int cleanupOrphansSync({required Iterable<String> keep}) {
    if (kIsWeb) return 0;
    final root = _supportPath;
    if (root == null) return 0;
    final sep = Platform.pathSeparator;
    final now = DateTime.now();
    final keepPaths = <String>{};
    for (final stored in keep) {
      final resolved = resolveSync(stored);
      if (resolved.isEmpty || _hasParentSegment(resolved)) continue;
      final path = File(resolved).absolute.path;
      keepPaths.add(path);
      // 已被主题引用的图片：结束最近写入保护（之后不再被引用即可回收）
      _recentWrites.remove('$subDir/${_baseName(path)}');
    }
    final dir = Directory('$root$sep$subDir');
    if (!dir.existsSync()) return 0;
    var removed = 0;
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final path = entity.absolute.path;
      if (keepPaths.contains(path)) continue;
      final name = _baseName(path);
      final isTmp = _tmpFileNamePattern.hasMatch(name);
      if (!isTmp && !_ownedFileNamePattern.hasMatch(name)) continue;
      // [背景图片] 最近写入的自有图保护：刚 storeBytes、尚未写入主题引用的
      // 新图不得被并发清理误删（保护期见 [recentWriteProtection]）
      if (!isTmp && _isRecentlyWritten('$subDir/$name', now)) continue;
      if (isTmp) {
        // 只清超过保留时长的 tmp：刚写入/并发中的临时文件不动
        try {
          final modified = entity.statSync().modified;
          if (now.difference(modified) < tmpOrphanMinAge) continue;
        } catch (_) {
          continue;
        }
      }
      try {
        entity.deleteSync();
        removed++;
      } catch (_) {
        // 正被读取/权限异常：跳过，下次再清
      }
    }
    return removed;
  }

  /// 引擎试解码：显式 `ImageDescriptor.encoded` 接管所有权（成功即释放
  /// buffer），再 `getNextFrame()` 解一帧——只解析头部但帧数据截断的图片
  /// 也会在此失败。HEIC 等不支持格式同样抛 [FormatException]。
  /// （与容器背景 store 同实现口径）
  static Future<void> _validateDecodableBytes(
    Uint8List bytes,
    String originalName,
  ) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      // descriptor 已接管解码数据；立即释放 buffer，置空避免 finally 双释放
      buffer.dispose();
      buffer = null;
      codec = await descriptor.instantiateCodec(
        targetWidth: 1,
        targetHeight: 1,
      );
      // 真正解一帧：截断 PNG/损坏数据在此暴露（只建 codec 不够）
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } catch (_) {
      throw FormatException(
        AppStrings.imageUndecodable(_baseName(originalName)),
      );
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      // 仅失败且仍由本方法持有的 buffer（成功路径已提前释放）
      buffer?.dispose();
    }
  }

  /// 源文件扩展名（小写）；未知/无扩展名回落 jpg
  static String _extensionOf(String path) {
    final name = _baseName(path);
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return 'jpg';
    final ext = name.substring(dot + 1).toLowerCase();
    return _imageExts.contains(ext) ? ext : 'jpg';
  }

  static String _baseName(String path) {
    // 同时兼容 Windows `\` 与相对标识的 `/`（后者在未预热时原样返回）
    final normalized = path.replaceAll('\\', '/');
    final parts = normalized.split('/');
    return parts.isEmpty ? path : parts.last;
  }

  /// 路径是否含 `..` 段（统一按 / 与 \ 切分，跨平台判定）
  static bool _hasParentSegment(String path) {
    final normalized = path.replaceAll('\\', '/');
    return normalized.split('/').contains('..');
  }

  static Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 清理失败不影响主流程
    }
  }
}