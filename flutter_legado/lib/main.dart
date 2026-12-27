import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'src/constants/pref_keys.dart';
import 'src/l10n/app_strings.dart';
import 'src/providers/providers.dart';
import 'src/routes.dart';
import 'src/services/book_api.dart';
import 'src/services/crash_log_service.dart';
import 'src/services/mock_book_api.dart';
import 'src/services/replace_default_sync.dart';
import 'src/services/rust_api.dart';
import 'src/services/server_service.dart';
import 'src/services/settings_service.dart';
import 'src/services/web_service_auto_start.dart';
import 'src/utils/book_open_utils.dart';
import 'src/utils/image_paint_utils.dart';

void main() {
  runZonedGuarded(() async {
    final totalSw = Stopwatch()..start();

    WidgetsFlutterBinding.ensureInitialized();

    // 1. 崩溃日志服务（最先初始化，确保后续异常可被捕获）
    var sw = Stopwatch()..start();
    await CrashLogService.instance.init();
    debugPrint('[启动] CrashLogService 初始化耗时：${sw.elapsedMilliseconds}ms');

    // 2. 注册全局错误捕获
    FlutterError.onError = (details) {
      CrashLogService.instance.logError(details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      CrashLogService.instance.logError(error, stack);
      return true;
    };

    // 3. 读取上次崩溃日志
    final lastCrash = await CrashLogService.instance.getLastCrashLog();

    // 4. 并行初始化：SharedPreferences 与 Rust FFI 无依赖，可并行
    // SharedPreferences 预热供 SettingsService；RustApi.initialize 装载引擎单例
    //（bookApiProvider 随后取同一 FFI 句柄）。
    sw = Stopwatch()..start();
    const useMock = bool.fromEnvironment('USE_MOCK', defaultValue: false);
    late final BookApi startupApi;
    try {
      if (useMock) {
        startupApi = MockBookApi();
      } else {
        startupApi = RustApi();
      }
      await Future.wait([
        SharedPreferences.getInstance(),
        startupApi.initialize(),
      ]);
    } catch (e, stack) {
      CrashLogService.instance.logError(e, stack);
      debugPrint('[Legado] 初始化失败：$e');
      runApp(_FfiErrorApp(error: e.toString()));
      return;
    }
    debugPrint('[启动] 并行初始化（prefs+FFI）耗时：${sw.elapsedMilliseconds}ms');

    // 5. 远程书库服务器：legacy prefs（remote_servers）→ servers 表一次性迁移
    //（批18a）。失败只记崩溃日志，不阻断启动；标记已置时直接跳过。
    sw = Stopwatch()..start();
    try {
      await ServerService(api: startupApi).migrateLegacyPrefs();
      debugPrint('[启动] 远程书库服务器迁移耗时：${sw.elapsedMilliseconds}ms');
    } catch (e, stack) {
      CrashLogService.instance.logError(e, stack);
      debugPrint('[启动] 远程书库服务器迁移失败（不阻断启动）：$e');
    }

    // 5b. 全局偏好镜像与设备级启动设置（批9a，失败不阻断启动）：
    // - 语言：冷启动读 app_locale 初始化 AppStrings（system→跟随系统 locale，
    //   与 other_settings_screen 同一 startupLocaleOf 口径）；运行中切换仍即时
    //   setLocale（现行为），AppStrings 无变更通知机制，重启生效语义与原版
    //   attachBaseContext 一致。
    // - 抗锯齿/图片绘制缓存镜像：翻页 painter 与漫画绘制处的同步快照。
    // - 全局解码缓存上限：bitmapCacheSize（1..1024 MB，越界回落 50，
    //   对齐原版 ImageProvider.kt 的钳制）应用到 imageCache.maximumSizeBytes。
    sw = Stopwatch()..start();
    try {
      final locale = await SettingsService().getLocale();
      // P3-1：启动映射抽为 AppStrings.startupLocaleOf（system→跟随系统 locale，
      // 脏值→zh，en/zh 直通），与单测共用同一口径
      AppStrings.setLocale(AppStrings.startupLocaleOf(locale));
      await ImagePaintPrefs.refresh();
      ImagePaintPrefs.applyImageCacheLimit();
      // 批9a 项4：漫画浏览开书分流镜像启动初始化
      await BookOpenUtils.refreshShowMangaUi();
      debugPrint('[启动] 语言/图片绘制偏好初始化耗时：${sw.elapsedMilliseconds}ms');
    } catch (e, stack) {
      CrashLogService.instance.logError(e, stack);
      debugPrint('[启动] 语言/图片绘制偏好初始化失败（不阻断启动）：$e');
    }

    // 5c. 自动清除过期搜索结果（批9b-1，对齐原版 App.onCreate）：
    // autoClearExpired 开关（默认 true）开启时，删除 searchBooks 中
    // time < now - 1 天的记录。不阻塞首帧（unawaited）、失败静默
    // （debugPrint，不阻断启动）；开关关闭不调用；USE_MOCK 模式跳过
    // （Mock 无 searchBooks 表）。
    unawaited(clearExpiredSearchBooksOnStartup(startupApi, useMock: useMock));

    // 5d. 全局 UserAgent 同步到 Rust 网络层（批9b-4，对齐原版
    // AppConfig.userAgent 启动初始化）：SharedPreferences 为 UI 真源，
    // caches config:userAgent 为 Rust 运行期镜像；值相同不写库，空值写
    // 空串清除旧值（回落内置默认）；USE_MOCK 跳过，失败静默不阻断启动。
    sw = Stopwatch()..start();
    await syncUserAgentOnStartup(startupApi, useMock: useMock);
    debugPrint('[启动] UserAgent 同步耗时：${sw.elapsedMilliseconds}ms');

    // 5e. 线程数同步到 Rust（批9b-2）：搜索/批量下载在每次入口读 caches
    // config:threadCount（缺省 16；搜索有效上限 32、下载夹逼 1..=8）。
    // SharedPreferences 为 UI 真源，值相同不写库；USE_MOCK 跳过；失败静默。
    sw = Stopwatch()..start();
    await syncThreadCountOnStartup(startupApi, useMock: useMock);
    debugPrint('[启动] 线程数同步耗时：${sw.elapsedMilliseconds}ms');

    // 5f. 替换净化总开关同步到 Rust（批7a 闭环）：该开关此前只写 prefs，
    // Rust 阅读链读 caches config:replaceEnableDefault 恒缺省 true；启动时
    // 把存量 prefs 值幂等补写（老用户已设 false 时写 "false"），默认 true
    // 且 Rust 缺省时不产生写入；USE_MOCK 跳过；失败静默不阻断启动。
    sw = Stopwatch()..start();
    await syncReplaceEnableDefaultOnStartup(startupApi, useMock: useMock);
    debugPrint('[启动] 替换净化默认开关同步耗时：${sw.elapsedMilliseconds}ms');

    // 5g. Web 服务自启（D5，对齐参考版 `MainActivity.onCreate` 「智能自启」，
    // MainActivity.kt:391-397）：「其他设置 → 启动应用时打开Web服务」开关
    // （PrefKeys.webServiceAutoStart，默认关）开启时，冷启动自动启动 Web 服务
    // ——复用与「我的」页手动开关完全相同的无头启动序列（通知权限/前台服务/
    // 唤醒锁/iOS 保活/webService 镜像写入，见 web_service_auto_start.dart）。
    // 仅冷启动触发；后台恢复（onResume 对账）不自启。fire-and-forget（同 5c
    // 口径）：不 await、不延迟首帧，也避免通知权限框挂起阻塞 runApp；
    // USE_MOCK（模拟实现模式）跳过；任何失败静默只记日志，不影响应用正常启动。
    unawaited(autoStartWebServiceOnStartup(startupApi, useMock: useMock));

    // 6. 冷启动始终经闪屏路由（对齐 WelcomeActivity；时长 0 则立即进主页）
    const initialRoute = AppRoutes.welcome;

    debugPrint('[启动] 总启动耗时：${totalSw.elapsedMilliseconds}ms');
    
    // 7. 启动应用（传入崩溃日志）
    // ProviderScope 为 Riverpod 全局作用域：全部状态管理已迁移至 Riverpod Notifier
    // （主题/书架/书源/RSS/阅读统计/同步/书签/替换规则/定时任务/阅读器/搜索/发现等）
    // bookApiProvider 复用启动期实例：Mock 模式下保证内存态一致（迁移结果可见），
    // 真实模式复用同一已初始化句柄。
    runApp(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(startupApi)],
        child: LegadoApp(initialRoute: initialRoute, lastCrashLog: lastCrash),
      ),
    );
  }, (error, stack) {
    // Zone 级异常兜底：记录到崩溃日志
    CrashLogService.instance.logError(error, stack);
  });
}

/// 批9b-1：按「自动清除过期搜索」开关清理过期搜索结果
///
/// 对齐原版 `App.onCreate`（`legado-upstream/.../App.kt:114-117`）：
/// `autoClearExpired` 默认 true，清理阈值 = 当前时间 - 1 天
/// （`clearTime = now - TimeUnit.DAYS.toMillis(1)`），SQL 为
/// `delete from searchBooks where time < :time`（严格小于）。
/// 任何失败（开关读取/FFI 调用）静默降级（debugPrint），不阻断启动。
/// [useMock] 为 true（USE_MOCK 测试模式）时直接跳过，避免测试触碰 DB。
Future<void> clearExpiredSearchBooksOnStartup(
  BookApi api, {
  required bool useMock,
}) async {
  try {
    if (useMock) {
      return;
    }
    // 对齐原版 AppConfig.autoClearExpired 默认 true
    final enabled = await SettingsService()
        .getBoolPref(PrefKeys.autoClearExpired, defaultValue: true);
    if (!enabled) {
      return;
    }
    // 原版 clearTime = now - 1 天（TimeUnit.DAYS.toMillis(1) = 86400000ms）
    const oneDayMs = 86400000;
    final before =
        DateTime.now().millisecondsSinceEpoch - oneDayMs;
    final deleted = await api.clearExpiredSearchBooks(before);
    debugPrint('[启动] 自动清除过期搜索：删除 $deleted 条（阈值 -1 天）');
  } catch (e) {
    // 静默失败：清理属附带维护，失败不影响任何用户可见流程。
    // CrashLogService.init() 已在启动第 1 步完成，此处补一条 AppLog 内存
    // 记录便于诊断；刻意不用 logError——不写 crash_log、不置崩溃标记，
    // 避免把非致命维护失败误报为「上次运行崩溃」。
    CrashLogService.instance.put(
      '[启动] 自动清除过期搜索失败（不阻断启动）：$e',
      error: e,
    );
  }
}

/// 批9b-4：启动时把全局 UserAgent 从 SharedPreferences 同步到 Rust 网络层
///
/// 对齐原版 `AppConfig.userAgent = getPrefUserAgent()`（启动初始化）：
/// - SharedPreferences（`PrefKeys.userAgent`）是 UI 真源，留空表示使用默认；
/// - Rust caches `config:userAgent` 是网络层运行期镜像（`configSet` 落库并
///   即时更新 `legado-net` 进程级默认 UA）；
/// - 值相同不写库（避免每次启动无谓 DB 写）；偏好为空且 Rust 有旧值时写
///   空串清除（回落内置默认）；
/// - [useMock] 为 true 时跳过（Mock 无 DB）；任何失败静默记录、不阻断启动。
Future<void> syncUserAgentOnStartup(
  BookApi api, {
  required bool useMock,
}) async {
  try {
    if (useMock) {
      return;
    }
    final pref =
        (await SharedPreferences.getInstance()).getString(PrefKeys.userAgent) ??
            '';
    final normalizedPref = pref.trim();
    final rustValue = ((await api.getConfig(PrefKeys.userAgent)) ?? '').trim();
    if (normalizedPref == rustValue) {
      return;
    }
    await api.setConfig(PrefKeys.userAgent, normalizedPref);
    debugPrint(
      '[启动] UserAgent 已同步到 Rust：${normalizedPref.isEmpty ? '默认' : normalizedPref}',
    );
  } catch (e) {
    // 静默失败：同步属启动附带维护，失败不影响用户可见流程；
    // 与 clearExpiredSearchBooksOnStartup 同口径，仅记 AppLog 内存。
    CrashLogService.instance.put(
      '[启动] UserAgent 同步失败（不阻断启动）：$e',
      error: e,
    );
  }
}

/// 批9b-2：启动时把「更新和搜索线程数」从 SharedPreferences 同步到 Rust
///
/// Rust 在每次搜索/批量下载入口读 caches `config:threadCount`（缺省 16；
/// 搜索有效上限 32、批量下载夹逼 1..=8，见 API_CONTRACT 批9b-2）。
/// - SharedPreferences（`PrefKeys.threadCount`）为 UI 真源，已存值原样保留；
///   存量 >256 仅夹逼（显示/同步均为 256），未设置时默认 16；
/// - Rust caches 为运行期镜像，值相同不写库；
/// - [useMock] 为 true 时跳过（Mock 无 DB）；任何失败静默记录、不阻断启动。
Future<void> syncThreadCountOnStartup(
  BookApi api, {
  required bool useMock,
}) async {
  try {
    if (useMock) {
      return;
    }
    final pref = (await SettingsService()
            .getIntPref(PrefKeys.threadCount, defaultValue: 16))
        .clamp(1, 256);
    final rustRaw = ((await api.getConfig(PrefKeys.threadCount)) ?? '').trim();
    if (int.tryParse(rustRaw) == pref) {
      return;
    }
    await api.setConfig(PrefKeys.threadCount, '$pref');
    debugPrint('[启动] 线程数已同步到 Rust：$pref');
  } catch (e) {
    // 静默失败：同步属启动附带维护，失败不影响用户可见流程；
    // 仅记 AppLog 内存，不写 crash_log（同 UserAgent 同步口径）。
    CrashLogService.instance.put(
      '[启动] 线程数同步失败（不阻断启动）：$e',
      error: e,
    );
  }
}

/// FFI 初始化失败时显示的错误页面
class _FfiErrorApp extends StatelessWidget {
  final String error;

  const _FfiErrorApp({required this.error});

  String get _fixHint {
    final lower = error.toLowerCase();
    final isHashMismatch = lower.contains('content hash') ||
        lower.contains('out-of-sync') ||
        lower.contains('rustcontenthash');

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      if (isHashMismatch) {
        return AppStrings.ffiFixHintAndroidHashMismatch;
      }
      return AppStrings.ffiFixHintAndroidBuild;
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      return AppStrings.ffiFixHintWindows;
    }

    return AppStrings.ffiFixHintGeneric;
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(),
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 64, color: Colors.red),
                const SizedBox(height: 24),
                Text(
                  AppStrings.ffiInitFailedTitle,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  error,
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                  textAlign: TextAlign.center,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 24),
                Text(
                  _fixHint,
                  style: const TextStyle(fontSize: 14, color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
