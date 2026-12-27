import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show ExternalLibrary;
import 'bridge_http.dart';
import 'package:path_provider/path_provider.dart';

import '../bridge/rust_lib.dart' as bridge;
import '../constants/pref_keys.dart';
import '../l10n/app_strings.dart';
import '../models/models.dart';
import '../theme/md3_colors.dart';
import '../utils/source_json_patch.dart';
import 'book_api.dart';
import 'cover_decode_loader.dart';
import 'local_book_store.dart';
import 'platform_bridge_service.dart';
import 'privacy_api_json.dart';
import 'settings_service.dart';

part 'rust_api_decode.part.dart';
part 'rust_api_sources.part.dart';
part 'rust_api_search_rss.part.dart';
part 'rust_api_reader_data.part.dart';
part 'rust_api_discovery_cache.part.dart';
part 'rust_api_media_format.part.dart';
part 'rust_api_sync_tools.part.dart';
part 'rust_api_content_ext.part.dart';

// ↑ 分域 part 文件（体检 §三.16 超长文件拆分）：RustApi 按域拆为 mixin 组合，
// 各 mixin 方法原样搬移、合集实现 BookApi，零行为变更。

/// Rust FFI 统一访问层
///
/// 所有数据库操作通过 flutter_rust_bridge 生成的桥接函数调用 Rust 侧。
/// 尚未在 Rust FFI 中暴露的方法使用 Dart 侧 fallback 实现。
class RustApi
    with
        RustApiDecode,
        RustApiSources,
        RustApiSearchRss,
        RustApiReaderData,
        RustApiDiscoveryCache,
        RustApiMediaFormat,
        RustApiSyncTools,
        RustApiContentExt
    implements BookApi {
  RustApi();

  bool _initialized = false;

  /// 初始化 Rust 运行时和数据库连接
  @override
  Future<void> initialize() async {
    if (_initialized) return;

    final lib = _resolveFfiLibrary();
    await bridge.RustLib.init(externalLibrary: lib);
    await bridge.init();

    final dbPath = await _defaultDbPath();
    await bridge.dbOpen(path: dbPath);

    // [iOS 视角F C1] 预热 LocalBookStore.resolveSync 的 Documents 基目录缓存
    // （复用 path_provider 已缓存的应用 Documents 目录，供本地书「相对可迁移
    // 标识」的 Dart 读侧消费点同步解析；失败不阻断初始化）。
    try {
      LocalBookStore.warmWith(await getApplicationDocumentsDirectory());
    } catch (_) {
      // 基目录暂不可得时 resolveSync 优雅降级（原样返回），不阻断启动
    }

    // [UI-fix v2.0.2 | 2026-08-06] TTS 缓存目录初始化接线 — QoderCN
    await _initTtsCacheDir();

    // [P2-15 剩项②③] JS 磁盘缓存目录初始化接线：cache.* 落应用私有缓存
    // 目录（Android Context.getCacheDir() 等价），替代系统 temp 回落目录
    await _initJsCacheDir();

    // [P4-2a | 2026-09-29] 图片磁盘缓存目录初始化接线（契约 §1.6.1/§2.46）：
    // 漫画图片缓存落应用私有缓存目录下的 image_cache 子目录，
    // 替代 Rust 侧系统 temp 回落目录
    await _initImageCacheDir();

    // [B1 | 2026-10-04] 音频章节文件缓存目录初始化接线（契约 §2.47，
    // 与 set_image_cache_dir 同型）：audio_cache_* 查询/清理落应用私有
    // 缓存目录下的 audio_cache 子目录，替代 Rust 侧系统 temp 回落目录
    await _initAudioCacheDir();

    // [步骤 5 第二轮 C | 2026-12-27] 「用阅读打开」导入副本目录初始化接线
    // （契约 §2.2 setImportCopyDir / §1.6.1）：VIEW intent 导入副本落
    // 应用支持目录下 external_import 子目录，注入后 Rust 删除源文件时
    // 该目录计入可信根；未注入无回落（行为与历史一致）
    await _initImportCopyDir();

    // 注入真实设备 ID（书山聚合等源登录登记设备 + 正文 X-Device-Id 校验；
    // 对齐原版 AppConst.androidId = Settings.Secure.ANDROID_ID）
    await _injectDeviceId();

    // [UI_MD3_ALIGNMENT_PLAN.md Batch 0 R1/R2] 注入当前调色板主题色 +
    // 主题模式，JS 书源 getThemeConfig()/getThemeMode() 即可感知界面实际主题
    await _injectThemeConfig();

    // [LAYOUT_MOTION_AUDIT R 批 R4] 注入阅读配置默认值快照，
    // JS 书源 getReadBookConfig() 优先返回注入值（赋值前变更经 refreshReadBookConfig 补推）
    await _injectReadBookConfig();

    _initialized = true;
  }

  /// 刷新阅读配置注入（阅读设置变更时调用，R 批 R4）
  ///
  /// 与 [_injectReadBookConfig] 同形，供阅读器设置面板在字号/背景变更后补推。
  Future<void> refreshReadBookConfig() => _injectReadBookConfig();

  /// 读取系统 ANDROID_ID 并注入 Rust（书山正文解密依赖设备匹配）
  Future<void> _injectDeviceId() async {
    // [iOS 轨 P2] iOS 用 identifierForVendor（ANDROID_ID 通道仅 Android 注册）
    if (Platform.isIOS) {
      try {
        final ios = await DeviceInfoPlugin().iosInfo;
        final idfv = ios.identifierForVendor;
        if (idfv != null && idfv.isNotEmpty) {
          await bridge.setDeviceId(deviceId: idfv);
          debugPrint('[RustApi] 设备 ID 注入完成（iOS IDFV）：$idfv');
        }
      } catch (e) {
        debugPrint('[RustApi] 设备 ID 注入失败（iOS）：$e');
      }
      return;
    }
    try {
      const channel = MethodChannel('legado/device_id');
      final androidId = await channel.invokeMethod<String>('getAndroidId');
      if (androidId != null && androidId.isNotEmpty) {
        await bridge.setDeviceId(deviceId: androidId);
        debugPrint('[RustApi] 设备 ID 注入完成：$androidId');
      }
    } catch (e) {
      debugPrint('[RustApi] 设备 ID 注入失败：$e');
    }
  }

  /// 注入当前调色板主题色 + 主题模式（UI_MD3_ALIGNMENT_PLAN.md Batch 0 R1/R2）
  ///
  /// 主题配置取当前 paletteId 的亮色 role（primary/secondary/surface/
  /// surfaceContainer），主题模式按 Kotlin "0/1/2"（跟随系统/亮/暗）注入；
  /// 失败仅记日志，不阻断初始化（Rust 侧回退 wh 默认值）。
  Future<void> _injectThemeConfig() async {
    try {
      final settings = SettingsService();
      final palette = Md3Palettes.byId(await settings.getPaletteId());
      final roles = palette.light;
      String hex(int argb) =>
          '#${argb.toRadixString(16).padLeft(8, '0').toUpperCase()}';
      final themeJson = jsonEncode({
        'themeName': palette.label,
        'isNightTheme': false,
        'primaryColor': hex(roles.primary),
        'accentColor': hex(roles.secondary),
        'backgroundColor': hex(roles.surface),
        'bottomBackground': hex(roles.surfaceContainer),
        'statusBarColor': hex(roles.primary),
        'navigationBarColor': hex(roles.surface),
      });
      await bridge.setThemeConfig(themeJson: themeJson);
      final mode = await settings.getThemeMode();
      final modeValue = switch (mode) {
        ThemeMode.light => '1',
        ThemeMode.dark => '2',
        ThemeMode.system => '0',
      };
      await bridge.setThemeMode(mode: modeValue);
      debugPrint('[RustApi] 主题注入完成（palette=${palette.id} mode=$modeValue）');
    } catch (e) {
      debugPrint('[RustApi] 主题注入失败，Rust 侧回退 wh 默认值：$e');
    }
  }

  /// 注入阅读配置快照（LAYOUT_MOTION_AUDIT R 批 R4）
  ///
  /// 合成 `get_read_book_config` 同形 JSON（字号/行距/背景索引→bgStr/textColor），
  /// 失败仅记日志，不阻断初始化（Rust 侧回退硬编码默认）。
  Future<void> _injectReadBookConfig() async {
    try {
      final settings = SettingsService();
      // [批33b | 字号越界收口] 注入前再 clamp 一次（边界防线）：
      // 即使 prefs 被外部写入越界值（旧版本/第三方备份），Rust 侧收到的
      // textSize 也恒在 5–50，避免注入越界字号导致排版异常。
      final fontSize = (await settings.getFontSize()).clamp(
        SettingsService.minFontSize,
        SettingsService.maxFontSize,
      );
      final bgIndex = await settings.getBgColorIndex();
      const bgStrs = ['#FFFFFF', '#CCEBCC', '#D4A574', '#E8E0C8', '#1A1A1A'];
      final bgStr = (bgIndex >= 0 && bgIndex < bgStrs.length)
          ? bgStrs[bgIndex]
          : '#FFFFFF';
      final isDark = bgIndex == 4;
      String hex(Color c) =>
          '#${c.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';
      final readJson = jsonEncode({
        'name': '默认',
        'bgStr': bgStr,
        'bgType': bgIndex,
        'textColor': isDark ? '#CCCCCC' : '#333333',
        'textSize': fontSize.round(),
        'lineSpacingExtra': 8,
        'paragraphSpacing': 4,
        'paddingTop': 16,
        'paddingBottom': 16,
        'paddingLeft': 16,
        'paddingRight': 16,
        'headerPaddingTop': 8,
        'footerPaddingBottom': 8,
        'letterSpacing': 0.0,
        'textBold': 0,
        'font': '',
        'darkStatusIcon': !isDark,
        'tipHeaderLeft': 'title',
        'tipHeaderMiddle': '',
        'tipHeaderRight': 'battery',
        'tipFooterLeft': 'chapterTitle',
        'tipFooterMiddle': '',
        'tipFooterRight': 'page',
        'tipColor': '#99999900',
        '_bgColorHex': hex(
          isDark ? const Color(0xFF1A1A1A) : const Color(0xFFFFFFFF),
        ),
      });
      await bridge.setReadBookConfig(readJson: readJson);
      debugPrint('[RustApi] 阅读配置注入完成（bgIndex=$bgIndex）');
    } catch (e) {
      debugPrint('[RustApi] 阅读配置注入失败，Rust 侧回退硬编码默认：$e');
    }
  }

  /// 设置 TTS 音频缓存目录（应用初始化时调用）— QoderCN
  ///
  /// Rust 默认落系统临时目录（Android 可能不可写），改指向应用支持目录
  /// 下的 tts_cache 子目录；取不到路径时保留默认并仅记日志，不阻断初始化。
  Future<void> _initTtsCacheDir() async {
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}tts_cache');
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final ok = await bridge.ttsSetCacheDir(path: dir.path);
      debugPrint('[RustApi] ttsSetCacheDir -> ${dir.path}（ok=$ok）');
    } catch (e) {
      debugPrint('[RustApi] ttsSetCacheDir 初始化失败，保留 Rust 默认目录：$e');
    }
  }

  /// 设置 JS 磁盘缓存目录（应用初始化时调用）— P2-15 剩项
  ///
  /// Rust 侧 `cache_store` 未注入时回落 `<temp_dir>/legado-js-cache`
  /// （系统 temp 目录，可能被系统清理，磁盘缓存随清理丢失）。这里指向
  /// 应用私有缓存目录（Android `Context.getCacheDir()` 等价，Dart
  /// `getApplicationCacheDirectory()`）下的 js_cache 子目录，使 JS
  /// `cache.put/get/putFile/getFile` 磁盘层落应用私有存储；取不到路径时
  /// 保留 Rust 默认并仅记日志，不阻断初始化。
  Future<void> _initJsCacheDir() async {
    try {
      final base = await getApplicationCacheDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}js_cache');
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      await bridge.setCacheDir(dir: dir.path);
      debugPrint('[RustApi] setCacheDir -> ${dir.path}');
    } catch (e) {
      debugPrint('[RustApi] setCacheDir 初始化失败，保留 Rust 默认目录：$e');
    }
  }

  /// 设置图片磁盘缓存目录（应用初始化时调用）— P4-2a（契约 §1.6.1/§2.46）
  ///
  /// Rust 侧 `image_cache` 未注入时回落 `<temp_dir>/legado-image-cache`
  /// （系统 temp 目录，可能被系统清理，图片缓存随清理丢失）。这里指向
  /// 应用私有缓存目录（Android `Context.getCacheDir()` 等价，Dart
  /// `getApplicationCacheDirectory()`）下的 image_cache 子目录，使漫画
  /// 图片磁盘缓存（对齐原版 `BookHelp.saveImage`/`getImage`）落应用私有
  /// 存储；取不到路径时保留 Rust 默认并仅记日志，不阻断初始化。
  Future<void> _initImageCacheDir() async {
    try {
      final base = await getApplicationCacheDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}image_cache');
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      await bridge.setImageCacheDir(dir: dir.path);
      debugPrint('[RustApi] setImageCacheDir -> ${dir.path}');
    } catch (e) {
      debugPrint('[RustApi] setImageCacheDir 初始化失败，保留 Rust 默认目录：$e');
    }
  }

  /// 设置音频章节文件缓存目录（应用初始化时调用）— B1（契约 §2.47，
  /// 与 [_initImageCacheDir] 同型）
  ///
  /// Rust 侧 `audio_cache` 未注入时回落 `<temp_dir>/legado-audio-cache`
  /// （系统 temp 目录，可能被系统清理，音频缓存随清理丢失）。这里指向
  /// 应用私有缓存目录（Android `Context.getCacheDir()` 等价，Dart
  /// `getApplicationCacheDirectory()`）下的 audio_cache 子目录，使
  /// `audio_cache_query`/`audio_cache_list`/`audio_cache_clear_*`（对齐
  /// 原版 `AudioCacheManager`）查询/清理落应用私有存储；取不到路径时
  /// 保留 Rust 默认并仅记日志，不阻断初始化。
  Future<void> _initAudioCacheDir() async {
    try {
      final base = await getApplicationCacheDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}audio_cache');
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      await bridge.setAudioCacheDir(dir: dir.path);
      debugPrint('[RustApi] setAudioCacheDir -> ${dir.path}');
    } catch (e) {
      debugPrint('[RustApi] setAudioCacheDir 初始化失败，保留 Rust 默认目录：$e');
    }
  }

  /// 设置「用阅读打开」导入副本目录（应用初始化时调用）— 步骤 5 第二轮 C
  ///（契约 §2.2 `setImportCopyDir` / §1.6.1，与 [_initImageCacheDir] 同型，
  /// 但基目录是**应用支持目录**而非缓存目录）
  ///
  /// Android 侧 `MainActivity.handleCopyContentUri` 处理 VIEW intent 时把
  /// 导入副本落 `File(baseDir, "external_import")`（baseDir = filesDir 持久
  /// / cacheDir 临时）；Dart `getApplicationSupportDirectory()` == 原生
  /// filesDir，故注入支持目录下 `external_import` 子目录。Rust 侧
  /// `deleteBooks` `deleteOriginal=true` 的源文件可信根集合计入该目录
  /// （其余校验不变）；**未注入时无回落默认值**，根集合与历史一致。
  /// 取不到路径/注入失败仅记日志，不阻断初始化。
  Future<void> _initImportCopyDir() async {
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}external_import');
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      await setImportCopyDir(dir.path);
      debugPrint('[RustApi] setImportCopyDir -> ${dir.path}');
    } catch (e) {
      debugPrint('[RustApi] setImportCopyDir 初始化失败（删除源文件不含导入副本目录）：$e');
    }
  }

  /// 解析 FFI 动态库，支持多路径搜索
  ///
  /// flutter_rust_bridge 生成代码中的 ioDirectory 路径可能不正确（workspace 结构），
  /// 因此这里主动搜索 DLL 并传入 RustLib.init()。
  ExternalLibrary? _resolveFfiLibrary() {
    // Android 由系统加载 liblegado_ffi.so，无需指定路径
    if (Platform.isAndroid) return null;

    // [iOS 轨 P1] 静态链接：Rust staticlib（-force_load 进 Runner 可执行文件），
    // 符号经 process() 查找。FRB 默认 loader 只尝试 dylib/framework，不适用。
    if (Platform.isIOS) {
      return ExternalLibrary.process(iKnowHowToUseIt: true);
    }

    final String libName;
    if (Platform.isWindows) {
      libName = 'legado_ffi.dll';
    } else if (Platform.isMacOS) {
      libName = 'liblegado_ffi.dylib';
    } else {
      libName = 'liblegado_ffi.so';
    }

    final sep = Platform.pathSeparator;
    final searchPaths = <String>[];

    // 策略 1：exe 所在目录
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      searchPaths.add('$exeDir$sep$libName');
      // 从 exe 目录向上 5 级到 flutter_legado/，再找 rust/target
      final projectFromExe = File(
        Platform.resolvedExecutable,
      ).parent.parent.parent.parent.parent.path;
      // debug 优先（匹配 flutter run 默认 debug 模式）
      searchPaths.add(
        '$projectFromExe$sep..${sep}rust${sep}target${sep}debug$sep$libName',
      );
      searchPaths.add(
        '$projectFromExe$sep..${sep}rust${sep}target${sep}release$sep$libName',
      );
    } catch (_) {}

    // 策略 2：当前工作目录（flutter run 时通常为 flutter_legado/）
    try {
      final cwd = Directory.current.path;
      searchPaths.add(
        '$cwd$sep..${sep}rust${sep}target${sep}debug$sep$libName',
      );
      searchPaths.add(
        '$cwd$sep..${sep}rust${sep}target${sep}release$sep$libName',
      );
      // 也检查 cwd 本身是否就是项目根目录
      searchPaths.add('$cwd${sep}rust${sep}target${sep}debug$sep$libName');
      searchPaths.add('$cwd${sep}rust${sep}target${sep}release$sep$libName');
    } catch (_) {}

    for (final path in searchPaths) {
      try {
        if (File(path).existsSync()) {
          return ExternalLibrary.open(path);
        }
      } catch (_) {
        // DLL 存在但加载失败（缺少依赖等），继续尝试下一个
        continue;
      }
    }

    // 找不到时返回 null，让 flutter_rust_bridge 使用默认加载逻辑
    return null;
  }

  /// 获取默认数据库路径
  Future<String> _defaultDbPath() async {
    if (Platform.isAndroid || Platform.isIOS) {
      final dir = await getApplicationDocumentsDirectory();
      return '${dir.path}${Platform.pathSeparator}legado.db';
    }
    return '${Directory.current.path}${Platform.pathSeparator}legado.db';
  }

  /// 获取 Rust 引擎版本号
  @override
  Future<String> getVersion() => bridge.version();
}
