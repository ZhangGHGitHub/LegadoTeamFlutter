import 'dart:async';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/material.dart'
    show Brightness, ThemeMode, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:shared_preferences/shared_preferences.dart';

import '../../bridge/ffi.dart';
import '../../constants/pref_keys.dart';
import '../../l10n/app_strings.dart';
import '../../models/models.dart';
import '../../models/reader_theme.dart';
import '../../services/book_api.dart';
import '../../services/reader_background_image_store.dart';
import '../../services/rust_api.dart';
import '../../services/settings_service.dart';
import '../../utils/error_message.dart';
import '../../widgets/paragraph_layout_engine.dart';
import '../providers.dart';
import '../theme/theme_notifier.dart';
import 'reader_state.dart';
import 'reader_theme_notifier.dart';

export 'reader_state.dart';

/// 阅读器 Riverpod Notifier
///
/// 职责严格限定（对齐 UI_RESTRUCTURE_PLAN.md §3.2 铁律）：
/// - 调用 BookApi 加载章节、保存进度 → 更新 immutable State
/// - 管理 UI 状态（loading/error/data 三态、工具栏显隐）
/// - 管理阅读设置（字号/行距/背景/翻页模式）并持久化
/// - 禁止包含业务计算（文本解析/净化/替换由 Rust 完成）
class ReaderNotifier extends Notifier<ReaderState> {
  final SettingsService _settings = SettingsService();

  /// 跨章节连续分页器（维护全局页索引 ↔ 章节/页映射）
  final CrossChapterPaginator _paginator = CrossChapterPaginator();

  /// 获取分页器（供 UI 层查询全局页信息）
  CrossChapterPaginator get paginator => _paginator;

  /// 本次打开阅读器时累计起点（对标 ReadBook.readStartTime，毫秒）
  int _readStartMs = 0;

  /// 进入阅读器前已累计的阅读时长（毫秒，对标 ReadBook.readRecord.readTime）
  int _baseReadTimeMs = 0;

  /// [复核修复] 原有累计时长基数是否已成功读取完成：打开书籍流程开始时置
  /// false，读取阅读记录成功并赋值后置 true，读取失败保持 false。未完成时
  /// `_upReadTime` 不写入（避免用 0 覆盖历史累计时长）。
  bool _readTimeBaseReady = false;

  /// [复核修复] 当前累计时长基数所属的书籍地址：切换书籍后旧书在途的
  /// 计时计算不得用新书基数写入旧书记录
  String _baseReadTimeBookUrl = '';

  /// [复核修复] 打开书籍流程是否已开始读取基数（或已由补触发开始读取），
  /// 用于 `_upReadTime` 判断是否需要补触发读取
  bool _readTimeBaseLoadStarted = false;

  /// [复核修复] 补触发读取基数的进行中 Future（避免重复发起）
  Future<void>? _readTimeBaseFallbackFuture;

  /// [复核修复] 打开书籍会话初始化流程的 Future（恢复流程开启新会话前等待其完成）
  Future<void>? _readSessionInitFuture;

  /// [复核修复] 累计阅读时长已结算到的时刻（毫秒）：串行化计算据此去重，
  /// 避免并发/连续保存进度对同一段前台时间重复累加
  int _readTimeAccountedUntilMs = 0;

  /// [复核修复] 累计阅读时长计算串行化队列尾部 Future
  Future<void>? _upReadTimeQueue;

  // ─── [T2 项 4] 阅读会话（对齐参考版 ReadBook.startReadSession / initReadTime /
  // upReadTime / commitReadSession / startAutoSaveSession）──────────────
  /// 会话是否活跃
  bool _sessionActive = false;

  /// 会话归属书籍身份（切书判定）
  String _sessionBookName = '';
  String _sessionBookAuthor = '';
  String _sessionBookUrl = '';

  /// 会话起止（毫秒时间戳，对齐 ReadRecordSession.startTime/endTime）
  int _sessionStartMs = 0;
  int _sessionEndMs = 0;

  /// 本次会话累计的真实字数（章节正文 UTF-16 长度，替代参考版的章节序号）
  int _sessionWords = 0;

  /// 本段会话已计字数的章节索引：同章反复翻页/进度更新不重复累计
  final Set<int> _sessionCountedChapters = <int>{};

  /// [DEF-539-01] 已计字章节集合当前归属的书籍身份：暂停恢复后同一本书
  /// 保留该集合（同一章不因切后台而重复计字），换书/重新打开阅读页时清空
  String _countedChaptersBookUrl = '';
  String _countedChaptersBookName = '';
  String _countedChaptersBookAuthor = '';

  /// [DEF-539-01] 上一次阅读活动时刻（毫秒）：暂停恢复时若距此超过 20 分钟，
  /// 视为两次独立阅读，清空已计字章节集合允许重新计字
  int _sessionLastActivityMs = 0;

  /// 自动提交定时器（每 120 秒）
  Timer? _sessionAutoSaveTimer;

  /// 提交串行化：提交在途期间收到的新提交请求
  bool _sessionCommitPending = false;

  /// 提交串行化：提交在途期间收到的停止请求（退出/切书/暂停/销毁）
  bool _sessionStopPending = false;

  /// 提交串行化队列的进行中 Future（并发调用复用同一队列）
  Future<void>? _sessionCommitFuture;

  /// 应用已进入后台暂停：暂停后不再延长会话，等待恢复时新开会话
  bool _sessionPaused = false;

  /// 会话已销毁：销毁后不再启动自动提交定时器
  bool _sessionDestroyed = false;

  /// 阅读页是否挂载：自动提交定时器只在阅读页存在时运行（未挂载阅读页的
  /// 场景如仅打开书籍状态时不启动周期定时器）
  bool _sessionPageAttached = false;

  /// 会话代际号：切书/停止时自增，在途提交返回后据此丢弃过期结果
  int _sessionGeneration = 0;

  /// 生命周期代次号：暂停/销毁时自增，恢复流程在各异步等待后据此放弃恢复
  int _sessionLifecycleGeneration = 0;

  /// 阅读页销毁代次号：仅在阅读页销毁（destroyReadSession / onDispose）时
  /// 自增，暂停不递增。打开书籍流程只据此判断阅读页是否在等待期间被销毁，
  /// 避免「等待期间切到后台（暂停）」中断基数读取
  int _sessionDestroyGeneration = 0;

  /// 待处理的暂停结束时间（pauseReadSession 在第一次异步等待前锁定）
  int? _sessionPendingStopEndMs;

  /// 当前正文章节归属：仅在正文加载成功时与正文同步记录，
  /// 正文不属于当前章节（切章加载中）时只延长结束时间、不统计字数
  int _contentChapterIndex = -1;

  /// 最短会话门槛（10 秒，对齐参考版 ReadBook.MIN_READ_DURATION）
  static const int _minReadSessionMs = 10 * 1000;

  /// 连续阅读会话间隔阈值（20 分钟，对齐参考版
  /// `ReadRecordSession.kt` 的 CONTINUOUS_READ_SESSION_GAP_MILLIS）：暂停恢复后
  /// 距上一次阅读活动超过该间隔视为两次独立阅读，已计字章节集合重新计算
  static const int _continuousReadSessionGapMs = 20 * 60 * 1000;

  /// 测试注入口：会话时钟（默认系统当前毫秒）
  @visibleForTesting
  int Function() debugSessionNowMs = () => DateTime.now().millisecondsSinceEpoch;

  /// 测试注入口：累计阅读时长时钟（默认系统当前毫秒，供 `_upReadTime` 使用）
  @visibleForTesting
  int Function() debugReadTimeNowMs = () => DateTime.now().millisecondsSinceEpoch;

  /// 测试注入口：`_upReadTime` 读取全局「记录阅读时间」开关（默认走
  /// SettingsService），便于测试挂起该异步等待以验证计时起点竞态
  @visibleForTesting
  Future<bool> Function()? debugUpReadTimeEnableReadRecord;

  /// 测试注入口：自动提交间隔（默认 120 秒，对齐参考版 AUTO_SAVE_INTERVAL）
  @visibleForTesting
  Duration debugSessionAutoSaveInterval = const Duration(seconds: 120);

  // [F1-hunt F2 | 2026-09-24] 章节正文加载代际号：_loadChapterContent
  // 每次调用自增并捕获；异步结果返回时代际号已变化（快速连点翻页已
  // 发起更新的加载）则丢弃旧结果——防旧章正文覆盖新章（F2 缺陷）。
  // 不设「在途即跳过」硬重入守卫：连点两次仍应逐次推进章节，
  // 只是被取代的加载结果不得写回状态。
  int _loadSeq = 0;

  // [C1b-hunt | 2026-09-24] openBook 代际号：每次 openBook 自增并捕获；
  // 任一异步结果返回时若已有更新的 openBook 发起（并发开书 A 慢 / B 快），
  // 丢弃旧结果（不写目录/正文/索引、不写 error、不清 isLoading）——防 A
  // 的迟到结果覆盖已打开的 B（C1b 缺陷）。与 _loadSeq 粒度不同、可共存：
  // _openSeq 守「整次 openBook」（书级，并发开书），_loadSeq 守「单次正文
  // 加载」（章级，连点翻页）；openBook 内部触发的 _loadChapterContent 仍
  // 各自受 _loadSeq 守卫，两守卫互不替代。
  int _openSeq = 0;

  // [C5-hunt | 2026-09-24] 刷新正文重入守卫：refreshChapterContent 在途
  // 期间再次调用（UI 双入口：菜单面板 _refreshContentFlow / 顶栏刷新钮）
  // 直接返回原因、不重复清缓存与联网抓取（对齐换源流程
  // ChangeSourceNotifier.isApplying / _applying 的防重入形态，C5 缺陷：
  // N 次点击 = N 次整书清缓存 + N 次强制抓取）
  bool _refreshing = false;

  /// 刷新正文是否进行中（UI 入口据此提前返回，避免堆叠 SnackBar）
  bool get isRefreshing => _refreshing;

  // [SB-HUNT | 2026-09-25] 换源流程重入锁（provider/notifier 级，顶栏与
  // 菜单面板两入口共用——真机缺陷：两入口各自开换源页并各挂一条 10min
  // 「正在更换书源…」条，第二条/残留条）。两阶段使用：
  //   ① 导航阶段：UI 辅助（runChangeSourceFlow）tryBegin 后推换源页，
  //      pop 返回后 endChangeSourceFlow 释放——同步交接给重载阶段，
  //      中间无用户输入窗口；
  //   ② 重载阶段：reloadAfterSourceChange 内部再置位并 try/finally
  //      复位，作为兜底（其他调用方直接调 reload 时同样被挡住）。
  // 在途期间第二次触发被 UI 层静默忽略（进行中条即轻提示）。
  bool _changeSourceFlowActive = false;

  /// 换源流程是否进行中（导航或重载任一阶段）
  bool get isChangeSourceFlowActive => _changeSourceFlowActive;

  /// 尝试进入换源流程：已在途返回 false（调用方据此提前返回）
  bool tryBeginChangeSourceFlow() {
    if (_changeSourceFlowActive) return false;
    _changeSourceFlowActive = true;
    return true;
  }

  /// 结束换源流程（导航阶段结束；重载阶段由 finally 独立复位）
  void endChangeSourceFlow() {
    _changeSourceFlowActive = false;
  }

  /// 是否使用用户自定义背景（prefs `reader_bg_use_custom`）
  ///
  /// 背景 chip 的「自定义」选中态必须看这个显式标志，而不是「背景色不在
  /// 预设色表里」：深色主题的默认阅读背景是纯黑 0xFF000000（不在预设内），
  /// 用颜色反推会把它误标成自定义背景（批38b 审查 P3-2）。
  bool get useCustomBackground => _useCustomBackground;

  bool _useCustomBackground = false;

  /// 命名主题背景通道键（prefs）：置位时阅读背景由当前命名主题的日/夜
  /// 双色按当前日夜模式解析（参考版 `ReadStyleResolver.currentBackground`
  /// 语义——背景恒来自当前样式配置的日/夜字段），不受「用户显式选择
  /// 冻结」规则约束。
  ///
  /// [背景图片/背景透明度] 通道携带的内容 = 背景色 + 背景图片标识 +
  /// 透明度（`bgAlpha`）：当前模式 `bgType != 0` 且图片标识非空且实体
  /// 可用时解析为图片绝对路径（[ReaderBackgroundImageStore]），否则
  /// 纯色回落；透明度只作用于图片层。
  ///
  /// 背景来源优先级：
  /// 1. 主题通道置位且当前主题存在 → 主题日/夜色与日/夜图片
  ///    （随模式切换重解析）；
  /// 2. 用户显式背景（自定义色/预设索引）→ 保留不变（主题通道置位期间
  ///    的手动改色入口会清除本通道，见 [updateBackgroundColor] /
  ///    [updateCustomBackgroundColor]；手动改色同时清空图片——参考版
  ///    「选色即回颜色模式」语义）；
  /// 3. 都未设置 → 主题默认：深色纯黑 0xFF000000 / 亮色白
  ///    （[resolveReaderBackground]，纯黑模式不变）。
  static const String followThemeBgKey = 'reader_bg_follow_theme';

  /// 阅读背景是否跟随命名主题日/夜双色（见 [followThemeBgKey]）
  bool get isFollowingThemeBackground => _followThemeBackground;

  bool _followThemeBackground = false;

  @override
  ReaderState build() {
    // 延迟到 build() 返回后执行（state 初始化完成后才能访问）
    Future.microtask(_loadSettings);
    // 会话自动提交定时器随 Notifier 销毁取消（退出阅读器提交由
    // ReaderScreen.dispose 显式调用 destroyReadSession）
    ref.onDispose(() {
      _sessionAutoSaveTimer?.cancel();
      _sessionAutoSaveTimer = null;
      _sessionPageAttached = false;
      _sessionDestroyed = true;
      _sessionDestroyGeneration++;
    });
    // [M1 深色态默认修复] 主题切换时重新解析阅读背景默认（仅影响
    // 「从未显式设置」路径，尊重用户显式选择；toggleDayNight 经
    // setThemeMode 同路）。监听挂在阅读器 Notifier 上：仅阅读器实际
    // 被使用（provider 已构建）时才随主题重解析，设置页切主题不会
    // 强制构建阅读器状态。
    ref.listen(themeNotifierProvider, (previous, next) {
      if (previous?.themeMode != next.themeMode) {
        // 传入监听值（next.themeMode）而非重读持久化：setThemeMode
        // 先更新内存状态（触发本监听）后异步落盘，此刻读 prefs 是旧值
        unawaited(reapplyBackgroundForCurrentTheme(themeMode: next.themeMode));
      }
    });
    // [日夜双色背景] 主题库变化（首载完成/当前主题切换/删除）时，若主题
    // 背景通道置位则按当前模式重解析背景：主题库异步加载晚于阅读器启动
    // 时，首载完成即补一次解析（当前 id 从空变为有效 id 必触发）。
    ref.listen(readerThemeProvider, (previous, next) {
      if (!_followThemeBackground) return;
      if (previous?.currentId == next.currentId) return;
      unawaited(_applyThemedBackgroundNow());
    });
    return const ReaderState();
  }

  /// 字号下限（批33 裁决：采用参考版口径 5–50，步进 1，默认 20）
  ///
  /// [批33b | 字号越界收口] 数值单一来源改为
  /// [SettingsService.minFontSize]：读取/写入的 clamp 都在设置服务完成，
  /// 此处仅作为 UI 侧（滑条 min/divisions）的语义别名。
  static const double minFontSize = SettingsService.minFontSize;

  /// 字号上限（同参考版口径，见 [minFontSize]）
  static const double maxFontSize = SettingsService.maxFontSize;

  /// 从 SharedPreferences 加载持久化的阅读设置
  Future<void> _loadSettings() async {
    final storedFontSize = await _settings.getFontSize();
    // [批33 | 字号范围裁决 5–50] 读取同样归一：历史版本上限 32 不会越界，
    // 但早期手工写入/第三方备份可能 >50，超出即收敛到边界并回写，
    // 避免每次启动重复归一（与 updateFontSize 共用同一范围常量）— 全栈工程师
    final fontSize = storedFontSize.clamp(minFontSize, maxFontSize);
    if (fontSize != storedFontSize) {
      unawaited(_settings.setFontSize(fontSize));
    }
    final lineHeight = await _settings.getLineHeight();
    // [M1 深色态默认修复] 可空读取：null = 从未设置（与显式选 0 区分）
    final bgIndex = await _settings.getBgColorIndexOrNull();
    final modeName = await _settings.getFlipModeName();
    final legacyIndex = await _settings.getFlipMode();

    // [UI-fix v2.0.4 | 2026-08-08] 恢复自定义背景色（界面 Sheet 长按
    // 背景圆圈自定义配色，对标原版 ReadBookConfig 自定义背景）— Qoder
    final prefs = await SharedPreferences.getInstance();
    // [批38b | P3-2] 自定义背景选中态以显式标志为准（见 useCustomBackground）
    _useCustomBackground = prefs.getBool('reader_bg_use_custom') ?? false;
    // [日夜双色背景] 命名主题背景通道标志（应用命名主题时置位）
    _followThemeBackground = prefs.getBool(followThemeBgKey) ?? false;
    Color? customBgColor;
    if (_useCustomBackground) {
      final custom = prefs.getInt('reader_custom_bg_color');
      if (custom != null) customBgColor = Color(custom);
    }

    // [日夜双色背景] 主题通道置位：等主题库就绪后按当前模式取主题日/夜色
    // 与日/夜背景图片（主题不存在/库为空时回落下方既有解析，行为与现状
    // 一致）
    final themed = await _resolveThemedBackgroundOrNull();

    // [M1 深色态默认修复] 背景默认解析：显式自定义 > 显式预设索引 > 主题默认
    // （深色 → 夜间预设；亮色 → 白色原默认不变；用户显式选择一律保留）
    final backgroundColor =
        themed?.color ??
        resolveReaderBackground(
          themeBrightness: await _effectiveThemeBrightness(),
          storedBgIndex: bgIndex,
          customBgColor: customBgColor,
        );

    state = state.copyWith(
      fontSize: fontSize,
      lineHeight: lineHeight,
      backgroundColor: backgroundColor,
      // [背景图片] 通道未置位/主题无图 → 空串（纯色，与迁移前一致）
      backgroundImage: themed?.image ?? '',
      backgroundAlpha: themed?.alpha ?? 100,
      pageTurnMode: PageTurnMode.fromStorage(modeName, legacyIndex),
    );
  }

  /// [M1 深色态默认修复] 主题切换后重新解析阅读背景
  ///
  /// 仅影响「从未显式设置」路径：用户已显式选择自定义背景或有效预设索引时
  /// 直接返回（尊重用户选择，不随主题变化）；仅在从未显式设置时按当前
  /// 主题重新解析默认（深色 → 夜间预设，亮色 → 白色）。
  ///
  /// [themeMode]：切换后的新主题模式（build() 内 ref.listen 回调传入，
  /// 避免此刻重读尚未落盘的持久化旧值）；省略时从 [SettingsService] 读取。
  /// 由 build() 内 ref.listen(themeNotifierProvider) 在主题切换时调用
  /// （toggleDayNight 经 setThemeMode 同路）。
  Future<void> reapplyBackgroundForCurrentTheme({ThemeMode? themeMode}) async {
    // [日夜双色背景] 主题通道置位：按新模式取主题日/夜色（参考版
    // ReadStyleResolver.currentBackground 语义）；显式冻结规则不适用
    // （主题应用时写入的 chip 链路值只是「上次解析结果」，不是用户手动
    // 选择——手动选择入口会清除主题通道标志）。
    if (_followThemeBackground) {
      await _applyThemedBackgroundNow(themeMode: themeMode);
      return;
    }
    late SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('ReaderNotifier.reapplyBackgroundForCurrentTheme 异常: $e');
      return;
    }
    if (prefs.getBool('reader_bg_use_custom') ?? false) return;
    final storedIndex = await _settings.getBgColorIndexOrNull();
    final hasExplicitIndex =
        storedIndex != null &&
        storedIndex >= 0 &&
        storedIndex < ReaderBackground.presets.length;
    if (hasExplicitIndex) return;
    final resolved = resolveReaderBackground(
      themeBrightness: await _effectiveThemeBrightness(mode: themeMode),
      storedBgIndex: null,
      customBgColor: null,
    );
    if (resolved != state.backgroundColor) {
      state = state.copyWith(backgroundColor: resolved);
    }
  }

  /// [日夜双色背景] 主题通道：按当前日夜模式解析当前命名主题的背景并应用
  ///
  /// 当前主题不存在（主题库未加载完成/当前主题被删除）时保持现状不动，
  /// 等主题库监听（build() 内 readerThemeProvider）或下次应用主题补解析。
  /// 解析结果同步写入既有 chip 链路（预设索引/自定义背景），保证背景
  /// chip 选中态与实际背景一致。
  Future<void> _applyThemedBackgroundNow({ThemeMode? themeMode}) async {
    final theme = ref.read(readerThemeProvider).currentTheme;
    if (theme == null) return;
    final isNight =
        (await _effectiveThemeBrightness(mode: themeMode)) == Brightness.dark;
    _applyResolvedBackground(
      await _resolveStyleBackground(theme.style, isNight: isNight),
    );
  }

  /// [日夜双色背景][背景图片] 解析当前命名主题通道的背景包（背景色 +
  /// 图片 + 透明度；未置位/主题不存在时返回 null，调用方回落既有解析
  /// 链路）
  Future<({Color color, String image, int alpha})?>
  _resolveThemedBackgroundOrNull({ThemeMode? mode}) async {
    if (!_followThemeBackground) return null;
    // 主题库异步加载可能晚于阅读器启动：等待就绪再解析，避免首帧回落
    // 默认色造成日/夜颜色闪烁
    await ref.read(readerThemeProvider.notifier).waitUntilLoaded();
    final theme = ref.read(readerThemeProvider).currentTheme;
    if (theme == null) return null;
    final isNight =
        (await _effectiveThemeBrightness(mode: mode)) == Brightness.dark;
    return _resolveStyleBackground(theme.style, isNight: isNight);
  }

  /// [背景图片/背景透明度] 按日夜模式解析主题样式的背景包（参考版
  /// `ReadStyleResolver.currentBackground` + `backgroundPath` 语义：
  /// `bgType != 0` 且图片标识非空时解析图片实体，文件缺失/不可解码按
  /// 纯色回落；透明度随主题携带，只作用于图片层）
  Future<({Color color, String image, int alpha})> _resolveStyleBackground(
    ReaderThemeStyle style, {
    required bool isNight,
  }) async {
    final brightness = isNight ? Brightness.dark : Brightness.light;
    final stored = brightness == Brightness.dark
        ? style.nightBgImage
        : style.bgImage;
    final image = style.usesImageBackgroundFor(brightness)
        ? await _resolveImageOrNull(stored)
        : '';
    return (
      color: style.backgroundColorFor(brightness),
      image: image,
      // 状态不变量：backgroundAlpha 恒 0–100（样式常量可能越界，
      // normalized/面板入口已钳制，此处兜底）
      alpha: style.bgAlpha.clamp(0, 100),
    );
  }

  /// [背景图片] 图片标识 → 可用绝对路径（空标识/基目录未就绪/文件缺失
  /// → 空串，调用方按纯色回落）
  Future<String> _resolveImageOrNull(String stored) async {
    if (stored.trim().isEmpty) return '';
    await ReaderBackgroundImageStore.ensureWarm();
    final resolved = ReaderBackgroundImageStore.resolveSync(stored);
    return ReaderBackgroundImageStore.isUsableSync(resolved)
        ? resolved
        : '';
  }

  /// [日夜双色背景] 应用已解析的背景包：单次状态更新（色/图/透明度同帧
  /// 生效，无中间态）+ 同步既有 chip 链路（命中预设写索引、否则写自定义；
  /// chip 链路只承载颜色），不触碰主题通道标志 [followThemeBgKey]
  /// （手动改色入口负责清除）。
  void _applyResolvedBackground(
    ({Color color, String image, int alpha}) resolved,
  ) {
    state = state.copyWith(
      backgroundColor: resolved.color,
      backgroundImage: resolved.image,
      backgroundAlpha: resolved.alpha,
    );
    final color = resolved.color;
    final index = ReaderBackground.presets.indexOf(color);
    if (index >= 0) {
      _settings.setBgColorIndex(index);
      _useCustomBackground = false;
      unawaited(
        SharedPreferences.getInstance().then(
          (p) => p.setBool('reader_bg_use_custom', false),
        ),
      );
      _pushReadBookConfig();
    } else {
      _useCustomBackground = true;
      unawaited(
        SharedPreferences.getInstance().then((p) async {
          await p.setInt('reader_custom_bg_color', color.toARGB32());
          await p.setBool('reader_bg_use_custom', true);
        }),
      );
    }
  }

  /// [日夜双色背景] 应用命名主题背景（主题页应用主题/面板改色共用入口）：
  /// 置位主题通道并按当前日夜模式取主题日/夜色应用。
  ///
  /// 对齐参考版：背景恒来自当前样式配置的日/夜字段
  /// （`ReadStyleResolver.withCurrentBackground` / `currentBackground`）。
  Future<void> applyThemeBackground(
    ReaderThemeStyle style, {
    ThemeMode? themeMode,
  }) async {
    _followThemeBackground = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(followThemeBgKey, true);
    } catch (e) {
      debugPrint('ReaderNotifier.applyThemeBackground 落盘异常: $e');
    }
    final isNight =
        (await _effectiveThemeBrightness(mode: themeMode)) == Brightness.dark;
    _applyResolvedBackground(await _resolveStyleBackground(style, isNight: isNight));
  }

  /// [背景透明度] 滑条拖动中的预览：只更新阅读页显示的图片层透明度，
  /// 不落盘、不动主题库（松手后由面板 `_updateThemeAlpha` 保存并应用）。
  /// 仅当状态值实际变化才更新（拖动重复值不触发重建）。
  void previewBackgroundAlpha(int alpha) {
    final clamped = alpha.clamp(0, 100);
    if (state.backgroundAlpha == clamped) return;
    state = state.copyWith(backgroundAlpha: clamped);
  }

  /// [日夜双色背景] 清除主题通道标志（用户手动改色的入口调用：手动选择
  /// 一律保留的既有规则优先于主题通道）
  Future<void> _clearFollowThemeBackground() async {
    if (!_followThemeBackground) return;
    _followThemeBackground = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(followThemeBgKey, false);
    } catch (e) {
      debugPrint('ReaderNotifier._clearFollowThemeBackground 异常: $e');
    }
  }

  /// [M1 深色态默认修复] 解析当前主题的有效亮度
  ///
  /// light/dark 取显式主题模式；system 取平台亮度。无 WidgetsBinding
  /// （如纯单测环境 `WidgetsBinding.instance` 抛 FlutterError）时回退
  /// 亮色，保证解析始终有值。
  /// [mode]：已知的新主题模式（主题切换监听路径直接传入）；
  /// 省略时读持久化值（加载路径）。
  Future<Brightness> _effectiveThemeBrightness({ThemeMode? mode}) async {
    final effectiveMode = mode ?? await _settings.getThemeMode();
    Brightness platform;
    try {
      platform = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    } catch (_) {
      platform = Brightness.light;
    }
    return themeBrightnessFor(effectiveMode, platform);
  }

  /// 打开书籍：加载目录并定位到上次阅读章节
  ///
  /// [C1a-hunt | 2026-09-24] 换书（bookUrl 变化）时同步清空上一本书的
  /// 残留状态（目录/正文/章索引/章内位置/分页器/全局页数）——对齐原版
  /// ReadBook.resetData(book) → clearTextChapter() 并重置 chapterSize。
  /// 修复前打开 B 书目录抓取失败时，A 书目录/正文仍留在 State，
  /// reader_page_view 的「error 非空 && 正文为空」全屏错误页门槛失效，
  /// A 书正文冒充 B 书渲染且无任何错误提示（C1a 缺陷）。同书重开
  /// （ErrorView 重试 / 自动换源重载 openBook(currentBook)）不清空，
  /// 保留既有状态（F1b 重试不丢章节）。
  ///
  /// [C1b-hunt | 2026-09-24] 代际守卫（_openSeq）：每次调用自增并捕获，
  /// 任一 await 之后若已被更新的 openBook 取代（并发开书 A 慢 / B 快）
  /// 则丢弃旧结果（不写目录/正文/索引、不写 error、不清 isLoading）——
  /// 防 A 的迟到结果覆盖已打开的 B（C1b 缺陷）。
  Future<void> openBook(Book book) async {
    final openSeq = ++_openSeq;
    // [C1a-hunt | 2026-09-24] 换书判定：与当前书 bookUrl 不同才清旧书残留
    final isBookChange =
        state.currentBook == null || state.currentBook!.bookUrl != book.bookUrl;
    // [预下载批量] 换书取消旧书在途批量任务需旧书 URL（copyWith 后丢失）
    final previousBookUrl = state.currentBook?.bookUrl;
    state = state.copyWith(
      currentBook: book,
      isLoading: true,
      error: null,
      showControls: false,
    );
    if (isBookChange) {
      // [C1a-hunt | 2026-09-24] 换书即清旧书残留（对齐原版
      // resetData → clearTextChapter）：换书失败时错误页门槛（error 非空
      // && 正文为空）可生效，目录/正文不再残留上一本书
      state = state.copyWith(
        chapters: const <BookChapter>[],
        chapterContent: '',
        currentChapterIndex: 0,
        currentChapterPos: 0,
      );
      // 换书清空正文后正文归属章节一并失效
      _contentChapterIndex = -1;
      _paginator.clear();
      // 全局页数随清空归零（totalPages=0 → globalPageIndex 钳制到 0）
      _syncGlobalPageInfo();
      // [P1-1/P2-2 | 批9a 复审] 换书重置预取状态：清去重表/失败计数
      //（新书同索引章不被旧书记录静默跳过）、代际自增（旧书排队任务
      // 出队时丢弃）。Notifier 全局单例，重开书（isBookChange=true）同样
      // 走此分支完成会话级重置。
      _resetPreDownloadState();
      // [预下载批量] 换书取消旧书在途批量任务（对齐原版
      // releaseAndCancel → cancelPreDownloadTask；fire-and-forget 静默，
      // 旧任务迟到结果由代际 token + cancelled 终态双守卫丢弃）
      if (previousBookUrl != null) {
        _cancelPreDownloadBatchFor(previousBookUrl);
      }
    }
    final initFuture = _beginReadRecordSession(book);
    _readSessionInitFuture = initFuture;
    await initFuture;

    try {
      final api = ref.read(bookApiProvider);
      var chapters = await api.getChapters(book.bookUrl);
      if (openSeq != _openSeq) return; // [C1b-hunt] 已被更新的 openBook 取代，丢弃旧结果
      // 对齐原版：本地无目录的网络书籍（如刚从搜索结果加入书架，
      // 尚未拉取过目录），自动经书源规则从网络获取目录
      if (chapters.isEmpty && book.origin.isNotEmpty) {
        chapters = await api.refreshToc(book.bookUrl, book.origin);
        if (openSeq != _openSeq) return; // [C1b-hunt]
      }
      var chapterIndex = book.durChapterIndex;
      var chapterPos = book.durChapterPos;
      if (chapterIndex >= chapters.length && chapters.isNotEmpty) {
        chapterIndex = 0;
        chapterPos = 0;
      }
      state = state.copyWith(
        chapters: chapters,
        currentChapterIndex: chapterIndex,
        currentChapterPos: chapterPos,
      );
      await _loadChapterContent();
    } catch (e) {
      // [C1b-hunt] 被取代的 openBook 的错误不得覆盖新状态（collection-if
      // 保持 HEAD 基线缩进列，避免 diff 引入纯空白行）
      if (openSeq == _openSeq) state = state.copyWith(error: _mapError(e));
    } finally {
      if (openSeq == _openSeq) state = state.copyWith(isLoading: false);
    }
  }

  /// 进入下一章
  Future<void> nextChapter() async {
    if (!state.hasNextChapter) return;
    await _saveProgress();
    state = state.copyWith(
      currentChapterIndex: state.currentChapterIndex + 1,
      currentChapterPos: 0,
      isLoading: true,
    );
    _syncCurrentBookProgress();
    // [F1-hunt F2 | 2026-09-24] 被更新的加载取代时（快速连点翻页）
    // 加载返回 false：不清 isLoading、不保存进度（防旧章进度覆盖新章）
    final applied = await _loadChapterContent();
    if (!applied) return;
    state = state.copyWith(isLoading: false);
    await _saveProgress();
  }

  /// 进入上一章（[UI_SYNC_REFACTOR T3 修] 默认跳到上一章最后一页：
  /// currentChapterPos=-1 为哨兵值，ReaderPageView 分页完成后跳末页）
  ///
  /// [toLast] 默认 true（保持屏幕翻页等既有调用行为）；菜单里的「上一章」
  /// 按钮传 false，跳到上一章开头（对齐参考版 moveToPrevChapter toLast=false）。
  ///
  /// [F1-hunt F6 | 2026-09-24] -1 哨兵只存在于 state.currentChapterPos
  /// 供视图消费：进度回写（_syncCurrentBookProgress）与持久化
  /// （_saveProgress）前统一归一为 0，-1 不进入 currentBook / DB。
  Future<void> prevChapter({bool toLast = true}) async {
    if (!state.hasPreviousChapter) return;
    await _saveProgress();
    state = state.copyWith(
      currentChapterIndex: state.currentChapterIndex - 1,
      currentChapterPos: toLast ? -1 : 0,
      isLoading: true,
    );
    _syncCurrentBookProgress();
    final applied = await _loadChapterContent();
    if (!applied) return;
    state = state.copyWith(isLoading: false);
    await _saveProgress();
  }

  /// [UI_SYNC_REFACTOR T3 修] 消费 -1 哨兵后重置（防后续重分页再次跳末页）
  ///
  /// [F1-hunt F1 | 2026-09-24] 同步回写进度（prevChapter 回写时哨兵已
  /// 归一为 0，此处通常命中无变化快路径，不产生额外 notify）
  void resetChapterPos() {
    state = state.copyWith(currentChapterPos: 0);
    _syncCurrentBookProgress();
  }

  /// 跳转到指定章节
  ///
  /// [hideControls] 默认 true（保持既有调用行为）；菜单进度条松手跳章时传
  /// false，保持菜单显示（对齐参考版 SeekToChapter 不关闭菜单）。
  Future<void> goToChapter(int index, {bool hideControls = true}) async {
    if (index < 0 || index >= state.chapters.length) return;
    await _saveProgress();
    state = state.copyWith(
      currentChapterIndex: index,
      currentChapterPos: 0,
      isLoading: true,
      showControls: hideControls ? false : state.showControls,
    );
    _syncCurrentBookProgress();
    final applied = await _loadChapterContent();
    if (!applied) return;
    state = state.copyWith(isLoading: false);
    await _saveProgress();
  }

  /// 应用 WebDAV 云端进度（对齐原版 ReadBook.setProgress）
  Future<void> applyBookProgress({
    required int chapterIndex,
    required int chapterPos,
  }) async {
    if (chapterIndex < 0 || chapterIndex >= state.chapters.length) return;
    await _saveProgress();
    state = state.copyWith(
      currentChapterIndex: chapterIndex,
      currentChapterPos: chapterPos.clamp(0, 1 << 30),
      isLoading: true,
      showControls: false,
    );
    _syncCurrentBookProgress();
    final applied = await _loadChapterContent();
    if (!applied) return;
    state = state.copyWith(isLoading: false);
    await _saveProgress();
  }

  // ===== 工具栏交互 =====

  /// 切换工具栏显隐
  void toggleControls() {
    state = state.copyWith(showControls: !state.showControls);
  }

  /// 隐藏工具栏
  void hideControls() {
    if (state.showControls) {
      state = state.copyWith(showControls: false);
    }
  }

  // ===== 阅读设置（更新并持久化） =====

  /// 更新字体大小
  ///
  /// [批33 | 字号范围裁决] 采用参考版口径 5–50（步进 1，默认 20）；
  /// 旧范围 12–32 作废（原版 ReadBookConfig 允许 5sp 起的小字号）。
  void updateFontSize(double size) {
    final clamped = size.clamp(minFontSize, maxFontSize);
    state = state.copyWith(fontSize: clamped);
    _settings.setFontSize(clamped);
    _pushReadBookConfig();
  }

  /// 更新行高
  // [UI-fix v2.0.4 | 2026-08-08] 上限 2.5 → 3.0（界面 Sheet 行距连续
  // 滑条 1.0-3.0，对标原版 dsbLineSize 范围）— Qoder
  void updateLineHeight(double height) {
    final clamped = height.clamp(1.0, 3.0);
    state = state.copyWith(lineHeight: clamped);
    _settings.setLineHeight(clamped);
    _pushReadBookConfig();
  }

  /// 更新背景色（预设）
  ///
  /// [日夜双色背景][背景图片] 手动改色入口：清除命名主题背景通道标志
  /// （用户显式选择一律保留的既有规则优先；主题应用/面板改色走
  /// [applyThemeBackground]，不清除），同时清空已解析的背景图片——
  /// 对齐参考版「选色即回颜色模式」（`onColorSelected` 写 BgStr +
  /// BgType(0)）。
  void updateBackgroundColor(dynamic color) {
    unawaited(_clearFollowThemeBackground());
    state = state.copyWith(backgroundColor: color, backgroundImage: '');
    final index = ReaderBackground.presets.indexOf(color);
    if (index >= 0) {
      _settings.setBgColorIndex(index);
      // [UI-fix v2.0.4 | 2026-08-08] 选中预设时清除自定义背景标志，
      // 下次启动按预设恢复 — Qoder
      // [批38b | P3-2] 内存标志同步清零（背景 chip 选中态立刻跟随）
      _useCustomBackground = false;
      unawaited(
        SharedPreferences.getInstance().then(
          (p) => p.setBool('reader_bg_use_custom', false),
        ),
      );
      _pushReadBookConfig();
    }
  }

  /// 补推阅读配置注入（R 批 R4）：设置变更后同步 Rust 侧 JS 可见快照；
  /// 仅 RustApi 支持，Mock 下为空操作；失败静默（尽力而为）。
  void _pushReadBookConfig() {
    try {
      final api = ref.read(bookApiProvider);
      if (api is RustApi) unawaited(api.refreshReadBookConfig());
    } catch (_) {}
  }

  // [UI-fix v2.0.4 | 2026-08-08] 自定义背景色（界面 Sheet 长按背景圆圈
  // 自定义配色）：即时应用并持久化，启动时经 _loadSettings 恢复 — Qoder
  // [日夜双色背景][背景图片] 手动改色入口：清除命名主题背景通道标志与
  // 已解析背景图（同 updateBackgroundColor，「选色即回颜色模式」）
  Future<void> updateCustomBackgroundColor(Color color) async {
    await _clearFollowThemeBackground();
    state = state.copyWith(backgroundColor: color, backgroundImage: '');
    _useCustomBackground = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('reader_custom_bg_color', color.toARGB32());
    await prefs.setBool('reader_bg_use_custom', true);
  }

  /// 更新翻页模式
  void updatePageTurnMode(PageTurnMode mode) {
    state = state.copyWith(pageTurnMode: mode);
    // 同时写入 name（新版）和 index（旧版兼容）
    _settings.setFlipModeName(mode.name);
    _settings.setFlipMode(mode.index);
  }

  /// 更新当前阅读位置（由 UI 层滚动/翻页时调用）
  void updatePosition(int position) {
    state = state.copyWith(currentChapterPos: position);
    // [F1-hunt F1 | 2026-09-24] 章内位置变化同样回写 currentBook，
    // 下游消费者（设置保存全行 updateBook 等）读到的进度保持鲜活
    _syncCurrentBookProgress();
    // [T2 项 4] 阅读进度更新：延长会话结束时间并累计当前章节字数
    _touchReadSession();
    // [UI-fix v2.0.3 | 2026-08-06] 翻页/滑动后同步全局页索引，
    // 保证点击翻页与滑动手势翻页时全局页码指示器实时更新（此前仅
    // updateChapterPageCount 才刷新，导致章内翻页指示器停滞） — Qoder
    _syncGlobalPageInfo();
  }

  // ===== 跨章节连续分页导航 =====

  /// 更新章节分页信息（由 UI 层分页完成后调用）
  ///
  /// 当某章分页完成时，UI 层调用此方法注册该章的页数，
  /// 分页器据此维护全局页索引映射。
  void updateChapterPageCount(int chapterIndex, int pageCount) {
    _paginator.addChapter(chapterIndex, pageCount);
    _syncGlobalPageInfo();
  }

  /// 同步全局页信息到 State
  void _syncGlobalPageInfo() {
    final total = _paginator.totalPages();
    final globalStart = _paginator.globalIndexForChapterStart(
      state.currentChapterIndex,
    );
    final globalIndex = globalStart >= 0
        ? globalStart + state.currentChapterPos
        : state.globalPageIndex;
    state = state.copyWith(
      totalPages: total,
      globalPageIndex: globalIndex.clamp(0, total > 0 ? total - 1 : 0),
    );
  }

  /// 跳转到全局页索引
  ///
  /// 自动解析对应的章节和章内页，如果章节变化则加载新章节内容。
  Future<void> goToGlobalPage(int globalIndex) async {
    if (!_paginator.isValidGlobalIndex(globalIndex)) return;

    final resolved = _paginator.resolve(globalIndex);
    if (resolved == null) return;

    final targetChapter = resolved.chapterIndex;
    final targetPage = resolved.pageIndex;

    if (targetChapter != state.currentChapterIndex) {
      // 章节变化：加载新章节
      await _saveProgress();
      state = state.copyWith(
        currentChapterIndex: targetChapter,
        currentChapterPos: targetPage,
        globalPageIndex: globalIndex,
        isLoading: true,
      );
      _syncCurrentBookProgress();
      final applied = await _loadChapterContent();
      if (!applied) return;
      state = state.copyWith(isLoading: false);
      await _saveProgress();
    } else {
      // 同章内翻页
      state = state.copyWith(
        currentChapterPos: targetPage,
        globalPageIndex: globalIndex,
      );
      _syncCurrentBookProgress();
    }
  }

  /// 下一页（跨章节无缝）
  Future<void> nextGlobalPage() async {
    final next = state.globalPageIndex + 1;
    if (_paginator.isValidGlobalIndex(next)) {
      await goToGlobalPage(next);
    }
  }

  /// 上一页（跨章节无缝）
  Future<void> prevGlobalPage() async {
    final prev = state.globalPageIndex - 1;
    if (prev >= 0 && _paginator.isValidGlobalIndex(prev)) {
      await goToGlobalPage(prev);
    }
  }

  /// 保存当前阅读进度到后端
  Future<void> saveProgress() => _saveProgress();

  // [UI-fix v2.0.2 | 2026-08-06] 重新加载当前章正文（替换规则开关/重新分段/
  // 图片样式/繁简转换等书籍配置变更后由 UI 层调用，对标原版
  // ReadBook.loadContent(false)） — Qoder
  // [F1-hunt F4 | 2026-09-24] 成功加载会清 error（_loadChapterContent
  // 内代际守卫 + 清错），被取代的加载静默返回，不影响设置变更流程
  Future<void> reloadChapterContent() async {
    await _loadChapterContent();
  }

  /// 设置编码后重载目录与当前章正文（批37b P1-1，对齐 `ReadBook.setCharset`）
  ///
  /// Rust `setBookCharset` 对本地 TXT 已清空章节表（目录 `start/end` 是
  /// 解码后文本的字节偏移，跨编码不可复用）。这里重新拉取目录、按索引
  /// 尽量保持位置，再重载当前章正文。
  ///
  /// 成功返回 null；失败返回原因（UI 据此展示失败，**不得提示成功**）。
  Future<String?> reloadAfterCharsetChange(Book book) async =>
      (await _reloadLocalTocAndContent(
        book,
        failureHint: AppStrings.readerReloadCharsetFailureHint,
      )).error;

  /// 设置 TXT 目录规则后重载目录与当前章正文（批43，对齐 `MenuTocRegex`）
  ///
  /// Rust `setBookTocRule` 已清空本地 TXT 章节表并写入 `books.tocUrl`；
  /// 与换编码同理：重新拉取目录（按新规则解析）、尽量保持当前章索引，
  /// 再重载正文。
  ///
  /// 返回 [TocRuleReloadResult]：[TocRuleReloadResult.error] 非 null 表示
  /// 目录/正文重载失败；[TocRuleReloadResult.usedCustomRule] 来自 Rust
  /// `ChapterListResponse.used_custom_rule`——false 表示规则未命中/不可用，
  /// 已回退默认规则（批43b P2-1，UI 据此提示，不假报「已应用」）。
  Future<TocRuleReloadResult> reloadAfterTocRuleChange(Book book) =>
      _reloadLocalTocAndContent(
        book,
        failureHint: AppStrings.readerReloadTocRuleFailureHint,
      );

  /// 本地书目录/正文重载共用实现（编码 / 目录规则变更）
  Future<TocRuleReloadResult> _reloadLocalTocAndContent(
    Book book, {
    required String failureHint,
  }) async {
    final openSeq = _openSeq;
    state = state.copyWith(currentBook: book, isLoading: true, error: null);
    try {
      final api = ref.read(bookApiProvider);
      final meta = await api.getChaptersWithMeta(book.bookUrl);
      final chapters = meta.chapters;
      // 开书代际已变化（并发切换到别的书）→ 丢弃旧结果
      if (openSeq != _openSeq) {
        return (error: null, usedCustomRule: meta.usedCustomRule);
      }
      if (chapters.isEmpty) {
        state = state.copyWith(
          error: AppStrings.readerTocLoadFailed(failureHint),
        );
        return (error: state.error, usedCustomRule: meta.usedCustomRule);
      }
      final index = state.currentChapterIndex
          .clamp(0, chapters.length - 1)
          .toInt();
      state = state.copyWith(
        chapters: chapters,
        currentChapterIndex: index,
        currentChapterPos: 0,
      );
      await _loadChapterContent();
      // [批43b P1-2] 重载成功后以库内真源刷新 currentBook：
      // `setBookTocRule` 返回的 Book 在重解析前派生字段（totalChapterNum/
      // latestChapterTitle）已重置为 0/NULL，若停留在 State 里，后续整书
      // 回写会把刚回填的 N 打回 0。getBook 失败不覆盖当前快照（不影响阅读）。
      if (openSeq == _openSeq) {
        try {
          final fresh = await api.getBook(book.bookUrl);
          if (fresh != null && openSeq == _openSeq) {
            state = state.copyWith(currentBook: fresh);
          }
        } catch (_) {
          // 刷新 Book 快照失败不阻断阅读；Rust 整书写侧已保护派生字段
        }
      }
      return (error: state.error, usedCustomRule: meta.usedCustomRule);
    } catch (e) {
      final message = _mapError(e);
      state = state.copyWith(error: message);
      return (error: message, usedCustomRule: false);
    } finally {
      if (openSeq == _openSeq) {
        state = state.copyWith(isLoading: false);
      }
    }
  }

  // [UI-fix v2.0.2 | 2026-08-06] 同步已持久化的书对象到 State
  // （readConfig 变更经 BookApi.updateBook 落库后回写 UI 状态） — Qoder
  void updateCurrentBook(Book book) {
    state = state.copyWith(currentBook: book);
  }

  // [P2-9 | 2026-09-24] 强制刷新当前章正文（绕过缓存，重新联网抓取）
  // [STAGE3-C2B | 2026-09-28] 对齐上游原版 refreshContentDur（用户已裁决）：
  // delContent + loadContent = 先失效当前章缓存 → 再联网重抓。
  // 现已具备章级失效 FFI（clearChapterCache ≡ 上游 BookHelp.delContent，
  // 仅删当前章缓存行、不触碰章级开关键），C2 期自创的「先抓取、成功后才
  // 失效」与「成功后 clearBookCache 整书清缓存」一并移除——缓存优先 ×
  // fetch-first 的组合正是「已缓存章刷新不生效且误清整书离线缓存」的
  // 根因（STAGE3-C2B 裁决前形态）。
  //
  // 新语义（对齐上游）：
  // - 刷新必发网络请求（失效当前章缓存后，缓存优先不再拦截）；
  // - 成功：新内容持久化并更新 State（fetch 自动回写缓存行，无需再
  //   整书清缓存）；
  // - 失败（异常/空正文）：当前章缓存行已在「先失效」步骤删除（失败
  //   保留旧缓存的持久层语义按用户裁决对齐上游后不再保留），UI 保留
  //   旧正文并显示失败原因，同书他章缓存原样保留（无整书清理）。
  // [C5-hunt | 2026-09-24] 重入守卫（_refreshing）：在途期间重复调用
  // 直接返回原因，N 次点击不再触发 N 次失效 + N 次强制抓取
  // （对齐换源流程 isApplying/_applying 的防重入形态）。
  //
  // 成功返回 null；失败返回错误原因（保留旧正文，不清空 chapterContent）。
  // 本地书（origin 为空 / loc_book / webDav:: / 存量 dav:）与
  // 无书籍/目录/非法索引时直接返回说明性原因，不触碰 state 数据（对齐
  // 原版：本地书不显示换源/刷新菜单，此守卫兜底面板侧入口）。
  Future<String?> refreshChapterContent() async {
    final book = state.currentBook;
    if (book == null || state.chapters.isEmpty) {
      return AppStrings.readerNoBookOrToc;
    }
    if (book.origin.isEmpty || BookType.isLocalOrigin(book.origin)) {
      return AppStrings.readerLocalBookNoContentRefresh;
    }
    final idx = state.currentChapterIndex;
    if (idx < 0 || idx >= state.chapters.length) {
      return AppStrings.readerInvalidChapterIndex;
    }
    // [C5-hunt] 重入守卫
    if (_refreshing) return AppStrings.readerContentRefreshInProgress;
    _refreshing = true;
    final chapter = state.chapters[idx];
    final api = ref.read(bookApiProvider);
    state = state.copyWith(isLoading: true, error: null);
    try {
      // [STAGE3-C2B] 1) 先失效当前章缓存（≡ 上游 delContent：只删本章
      // 行，同书他章缓存不受影响）
      await api.clearChapterCache(book.bookUrl, idx);
      // 2) 联网抓取（缓存已失效，缓存优先不再拦截，必取站点新内容）
      final content = await api.fetchChapterContent(
        book.bookUrl,
        chapter.url,
        book.origin,
      );
      if (content.trim().isEmpty) {
        // 空正文视为抓取失败：保留旧正文（当前章缓存行已失效，
        // 他章不受影响，无整书清理）
        state = state.copyWith(
          isLoading: false,
          error: AppStrings.readerContentFetchEmpty,
        );
        return AppStrings.readerContentFetchEmpty;
      }
      // 3) 成功：持久化新内容（fetch 已自动回写当前章缓存行）
      state = state.copyWith(chapterContent: content, isLoading: false);
      _contentChapterIndex = idx;
      return null;
    } catch (e) {
      // [STAGE3-C2B] 失败保留旧正文并显示原因；仅当前章缓存行丢失
      // （对齐上游，不做整书清理）
      final msg = _mapError(e);
      state = state.copyWith(isLoading: false, error: msg);
      return msg;
    } finally {
      _refreshing = false; // [C5-hunt]
    }
  }

  // [P2-9 | 2026-09-24] 换书源后重载（换源路由 await 返回、确认发生切换后调用）
  //
  // 顺序（与 openBook 的目录加载/定位语义对齐，勿误重置阅读进度）：
  // 1) getBook 重读书籍记录（Rust 换源事务已更新 origin/originName/
  //    tocUrl/originBookUrl 并清该书缓存）→ updateCurrentBook 同步对象；
  // 2) 重载目录：getChapters 优先本地库，空则 refreshToc 联网取（对齐 openBook）；
  // 3) 章节定位：旧章标题 精确 → 宽松（互含）→ 原索引（范围内）→ 0
  //    （对齐单章换源浮层 _matchChapterIndex 逻辑）；
  // 4) 位置保留：仅当命中章节与旧章同题时保留 currentChapterPos，
  //    否则归 0；随后持久化进度；
  // 5) 强制刷新命中章正文（同 refreshChapterContent 路径）。
  //
  // bookUrl 稳定性：Rust 换源事务保持 bookUrl 为稳定主键不变
  // （P2-8：originBookUrl 写入新源详情页地址）。即使 bookUrl 前后相同，
  // 缓存键（bookUrl+chapterUrl）可能未变，仍必须走强制路径清缓存，
  // 保证旧正文不残留（换源事务已清缓存，此处为防御性双保险）。
  //
  // 成功返回 null；失败返回错误原因（已完成的步骤不回滚：目录已更新则
  // 保留，旧正文保留，error 置位供 UI 反馈）。
  Future<String?> reloadAfterSourceChange(String bookUrl) async {
    final book = state.currentBook;
    if (book == null) return AppStrings.readerNoBook;
    // [SB-HUNT | 2026-09-25] 重入兜底：重载阶段在途（或导航阶段
    // 进行中）时直接返回，不重复 getBook/重载目录/清缓存
    if (_changeSourceFlowActive) return AppStrings.readerSourceChangeInProgress;
    _changeSourceFlowActive = true;
    final oldIndex = state.currentChapterIndex;
    final oldChapter =
        (state.chapters.isNotEmpty &&
            oldIndex >= 0 &&
            oldIndex < state.chapters.length)
        ? state.chapters[oldIndex]
        : null;
    final oldTitle = (oldChapter?.title ?? book.durChapterTitle ?? '').trim();
    final oldPos = state.currentChapterPos;

    final api = ref.read(bookApiProvider);
    state = state.copyWith(isLoading: true, error: null);
    try {
      // 1) 重读书籍记录（换源事务后的新记录）
      final newBook = await api.getBook(bookUrl);
      if (newBook == null) {
        throw StateError(AppStrings.readerReadBookRecordFailed);
      }
      // 2) 同步书籍对象（bookUrl 稳定，源相关字段为新值）
      state = state.copyWith(currentBook: newBook);
      // 3) 重载目录（对齐 openBook：本地库优先，空则联网）
      var chapters = await api.getChapters(bookUrl);
      if (chapters.isEmpty && newBook.origin.isNotEmpty) {
        chapters = await api.refreshToc(bookUrl, newBook.origin);
      }
      if (chapters.isEmpty) {
        throw StateError(AppStrings.readerNewSourceNoToc);
      }
      // 4) 章节定位 + 位置保留
      final target = _matchChapterAfterTocReload(chapters, oldTitle, oldIndex);
      final sameChapter =
          oldChapter != null &&
          chapters[target].title.trim() == oldChapter.title.trim();
      state = state.copyWith(
        chapters: chapters,
        currentChapterIndex: target,
        currentChapterPos: sameChapter ? oldPos : 0,
      );
      // [F1-hunt F1 | 2026-09-24] 换源重载完成章节定位后回写进度，
      // 保证后续 _saveProgress 持久化的是新目录下的命中章/保留位
      _syncCurrentBookProgress();
      // 5) 强制刷新命中章正文（同 Fix A 路径；[STAGE3-C2B] 先失效当前
      //    章缓存行再抓取，bookUrl 不变时仍保证取到新源正文）
      final err = await refreshChapterContent();
      if (err != null) {
        // 正文抓取失败：目录已是新源，保留旧正文，错误显式返回
        state = state.copyWith(isLoading: false, error: err);
        return AppStrings.readerContentRefreshFailed(errorMessage(err));
      }
      // 持久化换源后的新进度（新章节索引/位置）
      await _saveProgress();
      state = state.copyWith(isLoading: false);
      return null;
    } catch (e) {
      final msg = _mapError(e);
      state = state.copyWith(isLoading: false, error: msg);
      return msg;
    } finally {
      // [SB-HUNT | 2026-09-25] 重载阶段锁必复位（含异常/取消路径）
      _changeSourceFlowActive = false;
    }
  }

  /// 换源重载目录后的章节定位（对齐 change_chapter_source_sheet 的
  /// _matchChapterIndex：精确标题 → 宽松互含 → 原索引（范围内）→ 0）
  int _matchChapterAfterTocReload(
    List<BookChapter> toc,
    String oldTitle,
    int oldIndex,
  ) {
    if (toc.isEmpty) return 0;
    final title = oldTitle.trim();
    if (title.isNotEmpty) {
      final exact = toc.indexWhere((c) => c.title.trim() == title);
      if (exact >= 0) return exact;
      final soft = toc.indexWhere(
        (c) =>
            c.title.isNotEmpty &&
            (c.title.contains(title) || title.contains(c.title)),
      );
      if (soft >= 0) return soft;
    }
    if (oldIndex >= 0 && oldIndex < toc.length) return oldIndex;
    return 0;
  }

  // ===== 内部工具 =====

  Future<void> _saveProgress() async {
    final book = state.currentBook;
    if (book == null) return;
    // [复核修复] 在任何异步等待之前锁定本轮累计时长的计时起点与当前时刻，
    // 并传给 `_upReadTime`：若等待期间应用回到前台（恢复流程会重置计时起点），
    // 暂停之前的前台时长仍按锁定值结算，后台时间不会被计入。
    final readStartMs = _readStartMs;
    final readNowMs = debugReadTimeNowMs();
    final readBaseReady = _readTimeBaseReady;
    // [审查修复] 入口处是否已处于暂停状态：必须在任何异步等待之前读取。
    // 暂停事件本身触发的保存进度，入口处尚未标记暂停；而暂停之后再次触发
    // （如 paused 后又收到 detached / paused 重复）入口处已暂停，结算时不得
    // 把后台停留时间计入累计阅读时长。
    final readPaused = _sessionPaused;
    try {
      final api = ref.read(bookApiProvider);
      // [F1-hunt F6 | 2026-09-24] 哨兵归一：prevChapter 的 -1（跳末页
      // 哨兵）只存在于 state.currentChapterPos 供视图消费，落库前归 0，
      // -1 不得持久化（修复前 -1 随 updateReadingProgress 写入
      // durChapterPos，下次 openBook 按非法位置定位）
      final pos = state.currentChapterPos < 0 ? 0 : state.currentChapterPos;
      await api.updateReadingProgress(
        bookUrl: book.bookUrl,
        chapterIndex: state.currentChapterIndex,
        chapterPos: pos,
      );
      await _upReadTime(
        book,
        startMs: readStartMs,
        nowMs: readNowMs,
        baseReady: readBaseReady,
        pausedAtEntry: readPaused,
      );
      // [T2 项 4] 阅读进度落盘同样视为进度更新：延长会话结束时间并累计字数
      _touchReadSession(book: book);
    } catch (_) {
      // 保存失败不阻断阅读流程
    }
  }

  /// [F1-hunt F1 | 2026-09-24] 把当前阅读进度回写到 state.currentBook
  ///
  /// 修复前 currentBook 的 durChapterIndex/durChapterPos/durChapterTitle
  /// 永远停留在 openBook 时的快照，四个下游消费者均从 currentBook 读取
  /// 陈旧进度：ErrorView 重试（openBook(currentBook)）、设置保存
  /// （updateBook(currentBook.copyWith(...))）、自动换源重载
  /// （openBook(updated)）、目录高亮/定位。此处在每处章节/位置迁移点
  /// 把活进度回写 currentBook（仅三个进度字段，其余字段原样保留），
  /// 全行 updateBook 以此活快照写入，顺带中和 P2-8 陈旧快照覆写风险。
  ///
  /// openBook 不是回写点：以调用方传入的 book 为权威快照（既有测试
  /// 断言 openBook 不改写 currentBook）。
  ///
  /// [F1-hunt F6 | 2026-09-24] 哨兵归一：currentChapterPos < 0（-1 =
  /// 「跳上一章末页」哨兵）回写前归 0，-1 只存在于 state.currentChapterPos
  /// 供视图消费，不进入 currentBook / DB。
  void _syncCurrentBookProgress() {
    final book = state.currentBook;
    if (book == null) return;
    final pos = state.currentChapterPos < 0 ? 0 : state.currentChapterPos;
    final title = state.currentChapter?.title ?? book.durChapterTitle;
    if (book.durChapterIndex == state.currentChapterIndex &&
        book.durChapterPos == pos &&
        book.durChapterTitle == title) {
      return; // 无变化不重建（免无谓 notify / 重分页）
    }
    state = state.copyWith(
      currentBook: book.copyWith(
        durChapterIndex: state.currentChapterIndex,
        durChapterPos: pos,
        durChapterTitle: title,
      ),
    );
  }

  /// 进入阅读会话：加载已有时长并重置计时起点（对标 ReadBook.resetData）
  ///
  /// [批27b P1-1 | 2026-10-28] 基数只取该书的「主记录」，**不得把同名书
  /// 所有作者行的 readTime 求和**：Rust 写路径
  /// （`read_record_api.rs::upsert_read_record`）只取一行（author='' 优先，
  /// 其次 lastRead 最大）作 old_read_time，并把新时长写回该行；若基数含
  /// 其他作者行，第二会话起每会话都会把别人的时长重复叠加进主记录，热力图
  /// 与阅读记录页随之膨胀。选取口径见 [_primaryReadRecord]。
  Future<void> _beginReadRecordSession(Book book) async {
    // [复核修复] 打开书籍流程开始时基数尚未读取完成；失败时也保持未完成
    _readTimeBaseReady = false;
    _baseReadTimeBookUrl = '';
    _readTimeBaseLoadStarted = true;
    // [复核修复] 提前返回只依据「阅读页销毁代次」：等待期间切到后台（暂停）
    // 不再放弃流程——仍须完成读取开关与阅读记录、给 `_baseReadTimeMs` 赋值
    // （否则恢复后会用 0 或上一本书的累计时长覆盖本书历史记录）；是否开启
    // 新会话在末尾按暂停状态另行判断。
    final destroyGeneration = _sessionDestroyGeneration;
    // 打开书籍重新加载正文：旧正文归属立即失效，避免重新打开同一本书时
    // 在新正文加载完成前按旧正文计字
    _contentChapterIndex = -1;
    // [T2 项 4] 切换书籍：先提交上一本书的阅读会话（对齐 ReadBook.initReadTime）；
    // 提交串行化：若已有提交在途，等待其连同尾段提交并停止旧会话后再继续
    if (_sessionActive && !_sessionMatchesBook(book)) {
      await _commitReadSessionInternal();
    } else if (_sessionCommitFuture != null) {
      await _sessionCommitFuture;
    }
    if (destroyGeneration != _sessionDestroyGeneration) return;
    // 打开书籍由本流程负责清除「已销毁」标记（_ensureReadSession 不再无条件清除）
    _sessionDestroyed = false;
    _readStartMs = debugReadTimeNowMs();
    _baseReadTimeMs = 0;
    var enable = false;
    try {
      enable = await _settings.getEnableReadRecord();
      if (destroyGeneration != _sessionDestroyGeneration) return;
      if (!enable) {
        // 开关关闭未读取基数：复位「已开始读取」标记，之后开关恢复时
        // 允许后续保存进度重新触发读取
        _readTimeBaseLoadStarted = false;
        _stopReadSession();
        return;
      }
      final records = await ref.read(bookApiProvider).getReadRecords();
      if (destroyGeneration != _sessionDestroyGeneration) return;
      _baseReadTimeMs = _primaryReadRecord(records, book.name)?.readTime ?? 0;
      _baseReadTimeBookUrl = book.bookUrl;
      _readTimeBaseReady = true;
    } catch (_) {
      // 忽略：阅读记录失败不阻断打开书籍；读取失败保持基数未完成（不写入旧记录），
      // 并复位「已开始读取」标记以允许之后的保存进度重试读取
      if (destroyGeneration != _sessionDestroyGeneration) return;
      _readTimeBaseLoadStarted = false;
    }
    if (destroyGeneration != _sessionDestroyGeneration) return;
    if (!enable || book.disableReadRecord) {
      _readTimeBaseLoadStarted = false;
      _stopReadSession();
      return;
    }
    // 等待期间应用已切到后台（暂停）：不在此开启会话；基数已备好，由
    // 恢复流程（resumeReadSession）开启新会话
    if (_sessionPaused) return;
    _ensureReadSession(book);
  }

  /// 是否同一本书的会话（书名/作者/地址三者一致，对齐 ReadRecordSession.matchesBook）
  bool _sessionMatchesBook(Book book) =>
      _sessionBookUrl == book.bookUrl &&
      _sessionBookName == book.name &&
      _sessionBookAuthor == book.author;

  /// 开启新会话并启动 120 秒自动提交定时器（对齐 ReadBook.initReadTime /
  /// startAutoSaveSession）；同书已有活跃会话时沿用（不重置起点）
  ///
  /// [DEF-539-01] 已计字章节集合的保留规则：暂停后回到前台续读
  /// （`preserveCountedChapters = true`）时，只要还是同一本书且距上一次阅读
  /// 活动未超过 20 分钟就保留该集合（同一次阅读中同一章只计一次）；打开
  /// 另一本书、重新打开阅读页，或距上一次阅读活动超过 20 分钟时才清空重新计字。
  void _ensureReadSession(Book book, {bool preserveCountedChapters = false}) {
    // 阅读页已移除/会话已销毁时不得再开启会话（恢复与打开流程已先行确认）
    if (_sessionDestroyed) return;
    if (_sessionActive && _sessionMatchesBook(book)) return;
    _sessionGeneration++;
    _sessionActive = true;
    // 确定开始新会话时才清除暂停标记；「已销毁」由打开书籍流程负责清除
    _sessionPaused = false;
    _sessionBookName = book.name;
    _sessionBookAuthor = book.author;
    _sessionBookUrl = book.bookUrl;
    final now = debugSessionNowMs();
    final sameCountedBook = _countedChaptersBookUrl == book.bookUrl &&
        _countedChaptersBookName == book.name &&
        _countedChaptersBookAuthor == book.author;
    final activityGapExceeded =
        _sessionLastActivityMs > 0 &&
        now - _sessionLastActivityMs > _continuousReadSessionGapMs;
    if (!preserveCountedChapters || !sameCountedBook || activityGapExceeded) {
      _sessionCountedChapters.clear();
    }
    _countedChaptersBookUrl = book.bookUrl;
    _countedChaptersBookName = book.name;
    _countedChaptersBookAuthor = book.author;
    _sessionStartMs = now;
    _sessionEndMs = now;
    _sessionLastActivityMs = now;
    _sessionWords = 0;
    _startSessionAutoSaveTimer();
  }

  /// 启动/重启自动提交定时器（每 120 秒提交一次，不足 10 秒跳过）
  ///
  /// 仅当阅读页已挂载且会话未被销毁时启动；未挂载阅读页（例如仅通过状态
  /// 对象打开书籍）或页面/状态对象已销毁后不得再创建定时器。
  void _startSessionAutoSaveTimer() {
    _sessionAutoSaveTimer?.cancel();
    _sessionAutoSaveTimer = null;
    if (_sessionDestroyed || !_sessionPageAttached) {
      return;
    }
    _sessionAutoSaveTimer = Timer.periodic(debugSessionAutoSaveInterval, (_) {
      unawaited(_autoSaveReadSession());
    });
  }

  /// 停止会话与定时器（不提交）
  ///
  /// [DEF-539-01] 不清空 `_sessionCountedChapters`：暂停提交也会经由这里停止
  /// 会话，已计字章节集合需保留到恢复后的新会话；换书/重新打开阅读页由
  /// `_ensureReadSession`（`preserveCountedChapters = false`）清空，恢复时
  /// 距上次阅读活动超过 20 分钟也在 `_ensureReadSession` 中清空。
  void _stopReadSession() {
    _sessionGeneration++;
    _sessionAutoSaveTimer?.cancel();
    _sessionAutoSaveTimer = null;
    _sessionActive = false;
    _sessionBookName = '';
    _sessionBookAuthor = '';
    _sessionBookUrl = '';
    _sessionStartMs = 0;
    _sessionEndMs = 0;
    _sessionWords = 0;
  }

  /// 阅读进度更新：延长会话结束时间并累计当前章节真实字数
  ///
  /// 对齐参考版 ReadBook.upReadTime（每次进度更新延长 endTime 并记录当前
  /// 章节标识）；我方 `words` 改用章节真实字数（章节正文 UTF-16 长度，与
  /// Rust `word_count_format(content.encode_utf16().count())` 同口径），
  /// 同一会话内同一章节只累计一次，避免同一章反复翻页重复计字。
  ///
  /// 正文归属章节（[_contentChapterIndex]）必须等于当前章节才统计字数：
  /// 切换章节的加载期间旧正文仍停留在 state 中，此时只延长结束时间，
  /// 避免把上一章字数记到新章节名下。
  ///
  /// 每次延长都会读取全局「记录阅读时间」开关：关闭时停止会话，不再写入。
  void _touchReadSession({Book? book, int? nowMs}) {
    if (!_sessionActive) return;
    if (_sessionPaused) return;
    final current = book ?? state.currentBook;
    if (current == null || !_sessionMatchesBook(current)) return;
    // 书级关闭记录：停止当前会话，避免关闭期间的时间在重开后补记
    if (current.disableReadRecord) {
      _stopReadSession();
      return;
    }
    final generation = _sessionGeneration;
    unawaited(_stopSessionIfReadRecordDisabled(generation));
    final now = nowMs ?? debugSessionNowMs();
    if (now > _sessionEndMs) _sessionEndMs = now;
    if (now > _sessionLastActivityMs) _sessionLastActivityMs = now;
    final chapterIndex = state.currentChapterIndex;
    if (_contentChapterIndex != chapterIndex) return;
    if (_sessionCountedChapters.contains(chapterIndex)) return;
    final words = state.chapterContent.length;
    if (words <= 0) return;
    _sessionWords += words;
    _sessionCountedChapters.add(chapterIndex);
  }

  /// 异步读取全局「记录阅读时间」开关：关闭时停止会话（延长会话路径）
  Future<void> _stopSessionIfReadRecordDisabled(int generation) async {
    var enabled = true;
    try {
      enabled = await _settings.getEnableReadRecord();
    } catch (_) {
      // 读取失败按默认开启处理
    }
    if (!enabled && generation == _sessionGeneration && _sessionActive) {
      _stopReadSession();
    }
  }

  /// 阅读页挂载通知（ReaderScreen.initState 调用）：若会话已活跃则启动
  /// 自动提交定时器；与 destroyReadSession 成对，页面移除后不得再启动。
  void attachReadSessionPage() {
    _sessionPageAttached = true;
    if (_sessionActive && !_sessionPaused && !_sessionDestroyed) {
      _startSessionAutoSaveTimer();
    }
  }

  /// 自动提交：阅读满 10 秒才提交，提交成功后立即开启下一段会话
  /// （对齐参考版 ReadBook.commitSessionInternal）
  Future<void> _autoSaveReadSession() =>
      _commitReadSessionInternal(keepSession: true);

  /// 退出阅读器时提交会话（ReaderScreen.dispose 钩子，对齐原版
  /// ReadBookViewModel.onCleared → stopAutoSaveSession + commitReadSession）
  ///
  /// 退出时视为本次阅读结束点：先把会话结束时间延长到当前时刻（与既有
  /// `_upReadTime` 在退出/暂停时按整段经过时间计量口径一致）。
  Future<void> commitReadSession() {
    _touchReadSession();
    return _commitReadSessionInternal();
  }

  /// 销毁阅读会话（阅读页移除时调用）：串行提交剩余尾段后停止会话并取消
  /// 定时器，销毁后不再启动自动提交定时器，保证界面销毁之后无定时器触发。
  Future<void> destroyReadSession() {
    _sessionDestroyed = true;
    _sessionPageAttached = false;
    _sessionLifecycleGeneration++;
    _sessionDestroyGeneration++;
    _sessionAutoSaveTimer?.cancel();
    _sessionAutoSaveTimer = null;
    _touchReadSession();
    // [审查修复] 页面销毁时一并清除「已暂停」标记：避免残留标记影响后续
    // 其他书籍的会话开启（重新打开书籍流程会清除 destroyed 标记）
    _sessionPaused = false;
    return _commitReadSessionInternal();
  }

  /// 应用进入后台/息屏：以暂停时刻为结束时间提交当前会话尾段并停止会话，
  /// 后台停留的时间不计入阅读时长。
  ///
  /// 无论当时有没有活跃会话，都记录「已暂停」并让生命周期代次加一（可重复
  /// 调用）；暂停时刻在第一次异步等待前锁定，避免被之后的异步变化影响。
  Future<void> pauseReadSession() {
    final pauseTime = debugSessionNowMs();
    final alreadyPaused = _sessionPaused;
    // 先在同一同步时序内按暂停时刻延长并统计字数（此时暂停标记尚未置位）
    if (_sessionActive && !alreadyPaused) {
      _touchReadSession(nowMs: pauseTime);
    }
    _sessionPaused = true;
    _sessionLifecycleGeneration++;
    _sessionAutoSaveTimer?.cancel();
    _sessionAutoSaveTimer = null;
    if (!_sessionActive && _sessionCommitFuture == null) {
      return Future<void>.value();
    }
    return _commitReadSessionInternal(
      pauseEndMs: (_sessionActive && !alreadyPaused) ? pauseTime : null,
    );
  }

  /// 应用回到前台：仅当此前确实暂停过时，等待暂停提交完成并停止旧会话后，
  /// 重新开始一段新的会话
  ///
  /// 未暂停过（例如仅收到 inactive 又直接 resumed，应用未真正进入后台；
  /// 或桌面端未触发放置）时会话一直在进行中：直接返回，不重置计时起点、
  /// 不打断当前会话，避免丢失上一次结算以来的前台阅读时长。
  /// 开始处记下生命周期代次，每次异步等待后都检查代次未变且阅读页未被
  /// 销毁；不满足则放弃恢复。确认应用确实回到前台（通过生命周期/销毁/
  /// 同书检查）后先清除「已暂停」标记，再执行书级/全局开关等提前返回判断，
  /// 避免关闭记录的书让标记残留、影响后续打开其他书时的会话开启。
  Future<void> resumeReadSession() async {
    // 未暂停过：会话仍在进行中，什么都不做（不重置计时起点/不分段）
    if (!_sessionPaused) return;
    final lifecycle = _sessionLifecycleGeneration;
    final book = state.currentBook;
    if (book == null || _sessionDestroyed) return;
    // [DEF-539-01 项三] 原有累计阅读时长同样不计后台停留：回到前台时重置
    // `_upReadTime` 的计时起点（切后台时 saveProgress → _upReadTime 已按现有
    // 方式结算到暂停时刻）。参考版 ReadBookViewModel.handleOnResume →
    // ReadBook.startReadSession 重置 readStartTime；Android 原版
    // ReadBookActivity.onResume 重置 ReadBook.readStartTime。
    _readStartMs = debugReadTimeNowMs();
    final pending = _sessionCommitFuture;
    if (pending != null) {
      await pending;
    }
    // [复核修复] 等待打开书籍流程完成（基数读取完成）后再开启新会话；
    // 等待之后仍做原有的生命周期、销毁与同书检查
    final initFuture = _readSessionInitFuture;
    if (initFuture != null) {
      await initFuture;
    }
    if (!_canResumeReadSession(lifecycle, book)) return;
    // [审查修复] 确认已回到前台（未再次暂停/未销毁/仍是同一本书）：先清除
    // 暂停标记再走书级/全局开关的提前返回，避免开关导致标记残留，使之后
    // 打开其他书籍时会话无法开启（要等下一次完整前后台切换才恢复）。
    _sessionPaused = false;
    if (book.disableReadRecord) return;
    if (_sessionActive) return;
    var enable = true;
    try {
      enable = await _settings.getEnableReadRecord();
    } catch (_) {
      // 读取失败按默认开启处理
    }
    if (!_canResumeReadSession(lifecycle, book)) return;
    if (!enable) return;
    if (_sessionActive) return;
    // 暂停恢复续读保留已计字章节集合
    // （同一本书且距上一次阅读活动未超过 20 分钟；超过则在新会话中清空）
    _ensureReadSession(book, preserveCountedChapters: true);
  }

  /// 恢复流程的守卫：生命周期代次未变、未被销毁且仍是同一本书
  bool _canResumeReadSession(int lifecycle, Book book) =>
      lifecycle == _sessionLifecycleGeneration &&
      !_sessionDestroyed &&
      state.currentBook?.bookUrl == book.bookUrl;

  /// 提交当前会话（串行化入口）
  ///
  /// 提交进行中又收到提交或停止请求时不丢弃：记下待处理标志，等待当前提交
  /// 完成后由队列继续提交剩余尾段，然后停止会话并取消定时器。
  Future<void> _commitReadSessionInternal({
    bool keepSession = false,
    int? pauseEndMs,
  }) {
    _sessionCommitPending = true;
    if (!keepSession) {
      _sessionStopPending = true;
      if (pauseEndMs != null) _sessionPendingStopEndMs = pauseEndMs;
    }
    final running = _sessionCommitFuture;
    if (running != null) return running;
    final future = _runSessionCommitLoop();
    _sessionCommitFuture = future;
    return future;
  }

  /// 串行提交队列：循环处理在途期间累积的提交/停止请求
  Future<void> _runSessionCommitLoop() async {
    try {
      while (_sessionCommitPending || _sessionStopPending) {
        final stop = _sessionStopPending;
        final stopEndMs = stop ? _sessionPendingStopEndMs : null;
        _sessionCommitPending = false;
        _sessionStopPending = false;
        _sessionPendingStopEndMs = null;
        await _performSingleCommit(
          keepSession: !stop,
          endTimeOverride: stopEndMs,
        );
      }
    } finally {
      _sessionCommitFuture = null;
    }
  }

  /// 执行一次提交
  ///
  /// - 会话时长不足 10 秒：自动提交保留会话等待累计，停止请求直接丢弃；
  /// - 提交前读取全局「记录阅读时间」开关，关闭时停止会话且不写入；
  /// - 书级关闭记录：停止会话并跳过提交；
  /// - 自动提交成功后不直接清零状态：减去已提交的字数并把新起点设为
  ///   本次结束时刻，保留提交期间新增的字数与结束时间；
  /// - 停止请求在提交返回后停止会话并取消定时器。
  ///
  /// 对齐参考版 `ReadBook.commitSessionInternal`：自动提交不延长 endTime
  /// （endTime 只由阅读进度更新推进），避免用户停留界面无操作时虚增时长。
  Future<void> _performSingleCommit({
    required bool keepSession,
    int? endTimeOverride,
  }) async {
    if (!_sessionActive) {
      _stopReadSession();
      return;
    }
    // 在第一次异步等待（读取全局开关）之前锁定本次提交的全部快照；
    // 暂停提交额外使用 pauseReadSession 锁定的暂停时刻作为结束时间
    final generation = _sessionGeneration;
    final bookName = _sessionBookName;
    final bookAuthor = _sessionBookAuthor;
    final bookUrl = _sessionBookUrl;
    final startTime = _sessionStartMs;
    final endTime = endTimeOverride ?? _sessionEndMs;
    final words = _sessionWords;
    // 提交前读取全局开关：阅读期间关闭后不得再写入
    var enabled = true;
    try {
      enabled = await _settings.getEnableReadRecord();
    } catch (_) {
      // 读取失败按默认开启处理
    }
    if (!enabled) {
      _stopReadSession();
      return;
    }
    final current = state.currentBook;
    if (current != null &&
        _sessionMatchesBook(current) &&
        current.disableReadRecord) {
      _stopReadSession();
      return;
    }
    final duration = endTime - startTime;
    if (duration < _minReadSessionMs) {
      if (!keepSession) _stopReadSession();
      return;
    }

    bool written = false;
    try {
      written = await ref
          .read(bookApiProvider)
          .readRecordCommitSession(
            bookName,
            bookAuthor,
            bookUrl,
            startTime,
            endTime,
            words,
          );
    } catch (_) {
      // 写会话失败不阻断阅读（下次自动提交/退出重试）
      written = false;
    }
    // 提交在途期间会话已被外部停止/替换：丢弃本次结果，不触碰新会话状态
    if (generation != _sessionGeneration) return;
    if (keepSession) {
      if (!written) return;
      // 参考版 commitSessionInternal：保存后立即开启下一段会话；
      // 提交期间可能已有新字数/新结束时间，只减去已提交部分而不清零
      _sessionStartMs = endTime;
      if (_sessionEndMs < endTime) _sessionEndMs = endTime;
      _sessionWords = _sessionWords > words ? _sessionWords - words : 0;
      // 保留 _sessionCountedChapters：同一章跨自动提交分段不重复计字
    } else {
      _stopReadSession();
    }
  }

  /// 选取该书的「主记录」——与 Rust `ReadRecordRepository::primary_record`
  /// 的排序口径**完全一致**：
  ///
  /// `author == ''` 优先（旧式本机记录）→ `lastRead` 最大 → `readTime` 最大。
  ///
  /// 写路径（`putReadRecord`）不传作者，Rust 侧按同一口径选主记录回写；
  /// 两侧口径任何不一致都会导致时长错记/重复累加（批27b P1-1）。
  static ReadRecord? _primaryReadRecord(
    List<ReadRecord> records,
    String bookName,
  ) {
    ReadRecord? primary;
    for (final r in records) {
      if (r.bookName != bookName) continue;
      if (primary == null || _preferPrimary(r, primary)) {
        primary = r;
      }
    }
    return primary;
  }

  /// [candidate] 是否应优先于 [current] 作为主记录（同 Rust ORDER BY 语义）
  static bool _preferPrimary(ReadRecord candidate, ReadRecord current) {
    final candidateBlank = candidate.author.isEmpty;
    final currentBlank = current.author.isEmpty;
    if (candidateBlank != currentBlank) return candidateBlank;
    if (candidate.lastRead != current.lastRead) {
      return candidate.lastRead > current.lastRead;
    }
    return candidate.readTime > current.readTime;
  }

  /// 累计并写入阅读时长（对标 ReadBook.upReadTime）
  ///
  /// [批35] 书籍级开关：`book.disableReadRecord` 为真时**本地短路**（连 FFI
  /// 都不发）；写路径同时传 `bookUrl`，由 Rust 侧再查一次 DB 兜住「详情页
  /// 切换后阅读器仍持旧 Book 副本」的并发窗口（API_CONTRACT §2.12 注②）。
  /// 本轨仅文本阅读器写 readRecord（朗读/听书不写，RSS 记录是独立体系）。
  ///
  /// [批35b P3-1] 关闭期间不得补记：
  /// - 本地短路（全局/书级关闭）时推进 `_readStartMs`，重开后只从重开时刻
  ///   起算，不把关闭期间算进下一次增量；
  /// - Rust 侧跳过（陈旧副本窗口）时 `putReadRecord` 返回 `false`，把本轮已
  ///   累加的 `delta` 从 `_baseReadTimeMs` 回滚，避免下次写入补记关闭时长。
  /// [复核修复] 计时起点与当前时刻由 `_saveProgress` 在任何异步等待前锁定
  /// 并传入；本方法把多次计算串行排队，保证同一时刻只有一次计算在进行；
  /// 基数未读取完成时不写入（只推进计时起点，避免用 0 覆盖历史累计时长），
  /// 若打开书籍流程尚未开始读取基数则补触发读取。
  /// [审查修复] `pausedAtEntry` 为 `_saveProgress` 入口处锁定的会话暂停状态：
  /// 暂停后再次触发保存进度时不得把后台停留时间计入累计阅读时长。
  Future<void> _upReadTime(
    Book book, {
    required int startMs,
    required int nowMs,
    required bool baseReady,
    required bool pausedAtEntry,
  }) {
    final previous = _upReadTimeQueue ?? Future<void>.value();
    final future = () async {
      // [复核修复] 队列连接处兜底：单次计算发生异常不影响后续计算
      try {
        await previous;
      } catch (_) {
        // 上一次计算异常忽略，继续本次
      }
      try {
        await _performUpReadTime(
          book,
          startMs: startMs,
          nowMs: nowMs,
          baseReady: baseReady,
          pausedAtEntry: pausedAtEntry,
        );
      } catch (_) {
        // 本次计算异常忽略，队列后续计算继续
      }
    }();
    _upReadTimeQueue = future;
    return future;
  }

  Future<void> _performUpReadTime(
    Book book, {
    required int startMs,
    required int nowMs,
    required bool baseReady,
    required bool pausedAtEntry,
  }) async {
    try {
      // [复核修复] 本轮记录时刻不晚于已结算时刻：该时段已经结算过（例如两次
      // 保存进度完成顺序与记录时刻顺序相反），直接返回，不重复累加，也不把
      // 已结算时刻往回改。
      if (nowMs <= _readTimeAccountedUntilMs) return;
      // [复核修复] 串行队列保证上一轮已结算；用已结算到的时刻避免同一段
      // 前台时间被连续/并发计算重复累加。若恢复流程已把起点重置到本轮
      // 记录时刻之后（回到前台），仍以入口锁定的起点结算，保留暂停前的
      // 前台时长且不把后台时间计入。
      var effectiveStart = startMs;
      if (_readTimeAccountedUntilMs > effectiveStart &&
          _readTimeAccountedUntilMs <= nowMs) {
        effectiveStart = _readTimeAccountedUntilMs;
      }
      // [审查修复] 入口处已处于暂停状态：暂停时已按暂停时刻结算过累计
      // 时长，暂停后的再次保存进度（如 paused 后又收到 detached / paused
      // 重复）不得把后台停留时间算进累计阅读时长；只推进计时标记丢弃这
      // 一段后台时间。
      if (pausedAtEntry) {
        _advanceReadTimeMarker(startMs: effectiveStart, nowMs: nowMs);
        return;
      }
      final enable = await (debugUpReadTimeEnableReadRecord?.call() ??
          _settings.getEnableReadRecord());
      if (!enable || book.disableReadRecord) {
        // 关闭期间不计时：推进起点，使重开后首轮 delta 从重开时刻起算
        final disabledNow = debugReadTimeNowMs();
        _readStartMs = disabledNow;
        if (disabledNow > _readTimeAccountedUntilMs) {
          _readTimeAccountedUntilMs = disabledNow;
        }
        return;
      }
      if (!baseReady || !_readTimeBaseReady) {
        // [复核修复] 原有累计时长基数尚未读取完成：不写入（避免用 0 覆盖
        // 历史累计），只推进计时起点，本轮时长不记入。
        _advanceReadTimeMarker(startMs: effectiveStart, nowMs: nowMs);
        _triggerReadTimeBaseLoadIfNeeded(book);
        return;
      }
      if (_baseReadTimeBookUrl != book.bookUrl) {
        // [复核修复] 当前基数的归属书籍与本轮要写入的书籍不一致（等待期间
        // 切换了书籍并读完了新书基数）：跳过写入，只用本轮时刻推进计时标记，
        // 避免把新书基数写进旧书的阅读记录。
        _advanceReadTimeMarker(startMs: effectiveStart, nowMs: nowMs);
        return;
      }
      if (effectiveStart <= 0) {
        // 起点尚未初始化：仅在未被恢复流程重置时推进到本轮记录时刻
        _advanceReadTimeMarker(startMs: effectiveStart, nowMs: nowMs);
        return;
      }
      final delta = nowMs - effectiveStart;
      if (delta <= 0) return;
      _baseReadTimeMs += delta;
      _advanceReadTimeMarker(startMs: effectiveStart, nowMs: nowMs);
      final written = await ref
          .read(bookApiProvider)
          .putReadRecord(
            ReadRecord(
              bookName: book.name,
              readTime: _baseReadTimeMs,
              lastRead: nowMs,
            ),
            bookUrl: book.bookUrl,
          );
      if (!written) {
        // Rust 按库内开关跳过：回滚本轮累加（已推进的起点保留）
        final rolledBack = _baseReadTimeMs - delta;
        _baseReadTimeMs = rolledBack < 0 ? 0 : rolledBack;
      }
    } catch (_) {
      // 写记录失败不阻断阅读
    }
  }

  /// 推进原有累计时长的计时标记（`_readStartMs` 与已结算时刻）
  ///
  /// 若等待期间恢复流程已把起点重置到本轮记录时刻之后（回到前台），
  /// 不得用旧值覆盖新起点；已结算时刻始终只前进，供后续计算去重。
  void _advanceReadTimeMarker({required int startMs, required int nowMs}) {
    if (_readStartMs <= nowMs) {
      _readStartMs = nowMs;
    }
    if (nowMs > _readTimeAccountedUntilMs) {
      _readTimeAccountedUntilMs = nowMs;
    }
  }

  /// 打开书籍流程尚未开始读取累计时长基数时补触发读取（例如测试或某些
  /// 入口直接开始阅读）：读取成功后恢复正常写入，失败保持未完成（继续不写入）
  void _triggerReadTimeBaseLoadIfNeeded(Book book) {
    if (_readTimeBaseLoadStarted || _readTimeBaseFallbackFuture != null) {
      return;
    }
    _readTimeBaseLoadStarted = true;
    final bookUrl = book.bookUrl;
    final future = () async {
      try {
        final enable = await _settings.getEnableReadRecord();
        if (!enable) {
          // 开关关闭未读取：允许之后再次尝试
          _readTimeBaseLoadStarted = false;
          return;
        }
        final records = await ref.read(bookApiProvider).getReadRecords();
        if (state.currentBook?.bookUrl != bookUrl) {
          _readTimeBaseLoadStarted = false;
          return;
        }
        _baseReadTimeMs = _primaryReadRecord(records, book.name)?.readTime ?? 0;
        _baseReadTimeBookUrl = book.bookUrl;
        _readTimeBaseReady = true;
      } catch (_) {
        // 读取失败：保持基数未完成，复位标记允许后续保存进度重试
        _readTimeBaseLoadStarted = false;
      } finally {
        _readTimeBaseFallbackFuture = null;
      }
    }();
    _readTimeBaseFallbackFuture = future;
  }

  /// 加载当前章节正文
  ///
  /// 统一调用 getChapterContentFull：本地书籍直接解析返回，在线书籍自动
  /// 从网络抓取并返回净化后的正文，始终返回纯正文字符串（无 JSON 元数据）。
  ///
  /// [F1-hunt F2 | 2026-09-24] 代际守卫（_loadSeq）：快速连点翻页时
  /// 多个加载并发在途，旧加载的结果返回时若已有更新的加载发起，则丢弃
  /// 旧结果（不覆盖新章正文、不写 error），返回 false，由调用方跳过
  /// 「清 isLoading / 保存进度」收尾——防旧章内容覆盖新章（F2 缺陷）。
  /// [F1-hunt F4 | 2026-09-24] 成功加载清 error（粘性错误随下一次成功
  /// 加载解除；失败置 error 并清空正文，视图层仅在正文为空时全屏降级，
  /// 见 ReaderPageView ErrorView 分支）。
  Future<bool> _loadChapterContent() async {
    final book = state.currentBook;
    if (book == null || state.chapters.isEmpty) return true;
    final seq = ++_loadSeq;
    // await 前捕获目标章：连点翻页后旧加载仍按自己捕获的索引取内容，
    // 完成后因代际过期被丢弃，不会误取/误写新章
    final index = state.currentChapterIndex;
    // 开始加载正文（异步等待之前）即置正文归属失效：加载期间旧正文不再
    // 代表当前章节，不得按旧正文计字
    _contentChapterIndex = -1;
    try {
      final api = ref.read(bookApiProvider);
      final content = await api.getChapterContentFull(book.bookUrl, index);
      if (seq != _loadSeq) return false; // 已被更新的加载取代，丢弃旧结果
      state = state.copyWith(chapterContent: content, error: null);
      // 正文加载成功：与正文一起记录其所属章节（切章加载期间旧正文不得
      // 记到新章节名下）
      _contentChapterIndex = index;
      // [T2 项 4] 章节正文加载完成：延长会话并累计本章真实字数
      // （对齐参考版 ReadBook.loadContent 末尾 upReadTime）
      _touchReadSession();
      // [批9a 项8] 翻章成功钩子：按 preDownloadNum 向前轻量预取
      //（对齐参考版 ReadBook.preDownload 的触发时机与窗口语义）
      _preDownloadNextChapters(book, index);
      return true;
    } catch (e) {
      if (seq != _loadSeq) return false; // 被取代加载的错误同样不得覆盖新状态
      state = state.copyWith(error: _mapError(e), chapterContent: '');
      _contentChapterIndex = -1;
      return true;
    }
  }

  // ===== [批9a 项8] 预下载（轻量预取）=====

  /// 预取代际 token（P2-2）：换书/重开书时自增，被取代的预取任务
  /// 出队前检查（未开始的不再发起）；在途 HTTP 由异常路径静默，
  /// 且预取只调 api 落盘、不写 state，迟到结果天然无副作用。
  int _preDownloadGen = 0;

  /// 预取批次号（每次触发递增，用于记录表收敛）
  int _preDownloadSeq = 0;

  /// 已成功预取章节记录（章索引 → 入队批次号，P2-1 修正）：**仅在预取
  /// 成功后写入**（对齐原版 CacheBook.kt:266 downloadedChapters.add 在
  /// onSuccess 时机），同会话同章只抓一次；失败章不入表，由失败计数
  /// 门控重试。换书时清空（P1-1：Notifier 全局单例，残留表会让新书
  /// 同索引章被静默跳过——openBook isBookChange 分支调
  /// [_resetPreDownloadState]）。
  final Map<int, int> _preDownloadedBatch = {};

  /// 已入队/在途章节（P2-1）：防同章重复排队；出队完成后移除
  ///（成功 → 转入成功表，失败 → 仅留失败计数）。
  final Set<int> _preDownloadQueued = {};

  /// 预取失败计数（章索引 → 连续失败次数，P2-1）：对齐原版
  /// CacheBook.kt:290 失败计数 / ReadBook.kt:1889 `>= 3 continue` 的
  /// 「同章失败 3 次后本会话不再重试」语义；成功即移除（成功章仍去重）。
  final Map<int, int> _preDownloadFailCount = {};

  /// 单章预取连续失败上限（对齐原版 downloadFailChapters >= 3 门）
  static const _preDownloadMaxFail = 3;

  /// 是否有预取泵在跑（P2-2 串行队列门）
  bool _preDownloadPumping = false;

  /// 待预取队列（P2-2：串行泵逐章出队，避免连点翻章时整窗并发轰炸；
  /// 原版 preDownloadSemaphore = Semaphore(2) 的串行等价）
  final List<({int gen, String bookUrl, int index})> _preDownloadQueue = [];

  /// 换书/重开书时重置预取状态（P1-1/P2-2，openBook isBookChange 分支调用）
  ///
  /// - 清空成功表/在途集/失败计数：新书章节索引与旧书重叠时不被静默跳过；
  /// - 代际自增：旧书排队中/尚未出队的任务出队时直接丢弃；
  /// - 在途 HTTP 结果只进 Rust 落盘链路、不回写任何 state，无需取消。
  void _resetPreDownloadState() {
    _preDownloadGen++;
    _preDownloadSeq = 0;
    _preDownloadedBatch.clear();
    _preDownloadQueued.clear();
    _preDownloadFailCount.clear();
    _preDownloadQueue.clear();
  }

  /// 翻章成功后按 `preDownloadNum` 预取后续 N 章正文（参考版
  /// `ReadBook.kt:1870 preDownload` 语义的轻量对齐）
  ///
  /// - 窗口 `[index+1, min(index+N, total-1)]`（参考版向后预取窗口；
  ///   参考版另有独立 preDownloadNumPrev 向前窗口，我方偏好仅一枚，
  ///   按 UI 副题「预先下载 N 章正文」实现向后窗口）；
  /// - 本地书不预取（参考版 `book?.isLocal == true` 直接 return；本地
  ///   章节是文件随机读取，无「下载」语义）；
  /// - 0 = 关闭（参考版 `forward <= 0 && backward <= 0` return）；
  /// - 批量路径（对齐参考版 `ReadBook.kt:1909 preDownloadBatch`）：窗口
  ///   内经会话级门控的候选章 ≥2 时先走 [`_preDownloadBatchOrFallback`]
  ///   （书源批量支持判定在 Rust 侧——书源规则为唯一真源；不支持批量
  ///   的书源 `supported=false` → 候选章全部入串行泵，下载行为与接入
  ///   批量前一致）；候选章 <2 不发起批量（对齐参考版 `pending.size < 2
  ///   return`，单章循环兜底）；
  /// - 串行泵（P2-2）：窗口章逐章入队出队，同刻至多 1 个在途请求，
  ///   对齐原版 preDownloadSemaphore(2) 的限流意图；批量未保存章
  ///   （`missing`）同样经串行泵逐章回退；
  /// - 失败重试（P2-1）：单章连续失败 < 3 次时下次翻章窗口仍会重试，
  ///   达 3 次后本会话跳过（原版 downloadFailChapters 语义）；成功章
  ///   移出失败表并保持去重（同章同会话只抓一次）；
  /// - 失败静默（异常路径吞掉，Rust 链路写库失败也仅告警不传播）；
  /// - 不阻塞当前章加载（unawaited，在 await 链外）。
  void _preDownloadNextChapters(Book book, int index) {
    // P3-4：本地书判断前置（读偏好/入队前直接短路，零开销）
    if (BookType.isLocalBook(book)) return;
    // 开销考虑：进页读一次偏好而非每章读；失败按关闭处理（安全侧）
    unawaited(() async {
      int n;
      try {
        n = await _settings.getIntPref(
          PrefKeys.preDownloadNum,
          defaultValue: 10,
        );
      } catch (_) {
        return;
      }
      if (n <= 0) return; // 0 = 关闭（对齐参考版语义）
      final gen = _preDownloadGen;
      final chapters = state.chapters;
      final total = chapters.length;
      if (total == 0) return;
      final batch = ++_preDownloadSeq;
      final maxIndex = (index + n < total - 1) ? index + n : total - 1;
      // 会话级门控收集候选章（对齐原版 preDownload 窗口循环的 continue
      // 条件：去重表 / 在途集 / 失败 ≥3 门；批量与单章路径共用同一候选集）
      final candidates = <int>[];
      for (var i = index + 1; i <= maxIndex; i++) {
        if (gen != _preDownloadGen) return; // 换书/重开书后旧窗口作废
        if (_preDownloadedBatch.containsKey(i) ||
            _preDownloadQueued.contains(i)) {
          continue; // 成功章去重 / 在途或排队章不重复排队
        }
        if ((_preDownloadFailCount[i] ?? 0) >= _preDownloadMaxFail) {
          continue; // P2-1：连续失败 3 次的章节本会话不再重试
        }
        candidates.add(i);
      }
      // 收敛记录表：仅保留近期批次章索引，防长时间阅读无限增长
      if (_preDownloadedBatch.length > maxIndex - index + 64) {
        _preDownloadedBatch.removeWhere((chapter, b) => b < batch - 8);
      }
      if (candidates.isEmpty) return;
      if (candidates.length < 2) {
        // 单章候选：直接串行泵（对齐原版 pending<2 不执行批量、
        // 单章循环兜底）
        _enqueuePreDownloadTasks(gen, book.bookUrl, candidates);
        _pumpPreDownloadQueue();
        return;
      }
      await _preDownloadBatchOrFallback(gen, batch, book.bookUrl, candidates);
    }());
  }

  /// 候选章入串行泵队列（入队前复查代际与门控：批量回退路径的候选集
  /// 收集后可能又有在途任务落定，防同章重复排队）
  void _enqueuePreDownloadTasks(int gen, String bookUrl, List<int> indexes) {
    for (final i in indexes) {
      if (gen != _preDownloadGen) return; // 换书/重开书后旧窗口作废
      if (_preDownloadedBatch.containsKey(i) ||
          _preDownloadQueued.contains(i)) {
        continue;
      }
      if ((_preDownloadFailCount[i] ?? 0) >= _preDownloadMaxFail) {
        continue;
      }
      _preDownloadQueued.add(i);
      _preDownloadQueue.add((gen: gen, bookUrl: bookUrl, index: i));
    }
  }

  /// 批量预下载（对齐原版 `ReadBook.kt:1909 preDownloadBatch`：先批量、
  /// 未完成章退回单章）：调用 Rust 批量抓取（章节缓存直写，执行体复用
  /// §2.43.3 缓存下载批量链路），按终态结果分流：
  ///
  /// - 接口异常（桥接/JSON 失败）→ 候选章全部回退串行泵（降级行为与
  ///   不支持批量书源一致）；
  /// - `cancelled=true` → 丢弃整个结果（被更新触发取代或用户取消，
  ///   对齐原版被取消协程不做兜底；更新触发/换书自行覆盖窗口）；
  /// - `supported=false` → 候选章全部入串行泵（不支持批量书源行为不变）；
  /// - `supported=true` → `done` 章入成功表（会话去重）并清失败计数，
  ///   `missing` 章入串行泵逐章回退（对齐原版「批量下载失败,未完成章节
  ///   退回单章下载」与单章循环兜底）。
  ///
  /// 不阻塞当前章加载（整链在 [`_preDownloadNextChapters`] 的 unawaited
  /// 触发闭包内）。
  Future<void> _preDownloadBatchOrFallback(
    int gen,
    int batch,
    String bookUrl,
    List<int> candidates,
  ) async {
    PreDownloadBatchOutcome result;
    try {
      result = await ref
          .read(bookApiProvider)
          .preDownloadContentBatch(
            bookUrl: bookUrl,
            chapterIndexes: candidates,
          );
    } catch (_) {
      // 静默失败：回退单章路径（下载行为与不支持批量书源一致）
      if (gen != _preDownloadGen) return;
      _enqueuePreDownloadTasks(gen, bookUrl, candidates);
      _pumpPreDownloadQueue();
      return;
    }
    if (gen != _preDownloadGen) return; // 换书/重开书后旧书结果丢弃
    if (result.cancelled) return; // 被更新触发取代/用户取消：丢弃
    if (!result.supported) {
      _enqueuePreDownloadTasks(gen, bookUrl, candidates);
      _pumpPreDownloadQueue();
      return;
    }
    for (final i in result.done) {
      _preDownloadedBatch[i] = batch;
      _preDownloadFailCount.remove(i);
    }
    _enqueuePreDownloadTasks(gen, bookUrl, result.missing);
    _pumpPreDownloadQueue();
  }

  /// 取消指定书在途的批量预下载任务（fire-and-forget，异常静默——取消
  /// 为尽力而为：换书路径迟到结果由代际 token 守卫、批量任务迟到结果
  /// 由 `cancelled` 终态守卫，均无副作用）
  void _cancelPreDownloadBatchFor(String bookUrl) {
    unawaited(() async {
      try {
        await ref.read(bookApiProvider).cancelPreDownloadContentBatch(bookUrl);
      } catch (_) {
        // 静默（Mock 模式/桥接不可用等异常路径不影响主流程）
      }
    }());
  }

  /// 退出阅读器取消钩子（ReaderScreen.dispose 调用）：取消当前书在途
  /// 批量预下载任务（对齐原版 `ReadBook.releaseAndCancel` →
  /// `cancelPreDownloadTask`）。单章预取泵语义不变——在途 HTTP 静默、
  /// 迟到结果不回写 state（既有代际/落盘语义）。
  void cancelPreDownloadBatch() {
    final bookUrl = state.currentBook?.bookUrl;
    if (bookUrl == null) return;
    _cancelPreDownloadBatchFor(bookUrl);
  }

  /// 串行预取泵（P2-2）：逐章出队发起，出队前复查代际与失败门；
  /// settle（成功/失败）后写入对应记录（P2-1：对齐原版
  /// downloadedChapters 在 onSuccess 时机加入，CacheBook.kt:266）。
  void _pumpPreDownloadQueue() {
    if (_preDownloadPumping) return;
    _preDownloadPumping = true;
    unawaited(() async {
      try {
        while (_preDownloadQueue.isNotEmpty) {
          final task = _preDownloadQueue.removeAt(0);
          // 代际过期（换书/重开书）或失败达上限 → 丢弃不发
          if (task.gen != _preDownloadGen) continue;
          if ((_preDownloadFailCount[task.index] ?? 0) >= _preDownloadMaxFail) {
            continue;
          }
          try {
            await ref
                .read(bookApiProvider)
                .getChapterContentFull(task.bookUrl, task.index);
            if (task.gen == _preDownloadGen) {
              // 成功且仍属当前会话：入成功表（同会话去重）+ 清失败计数
              //（P3 补：判代际——换书瞬间旧书慢请求不污染新书成功表，
              // 否则新书同索引章会被误去重跳过）
              _preDownloadedBatch[task.index] = _preDownloadSeq;
              _preDownloadFailCount.remove(task.index);
            }
          } catch (_) {
            // 静默失败；仅在仍属当前会话时计数（旧书任务不污染新书表）
            if (task.gen == _preDownloadGen) {
              _preDownloadFailCount[task.index] =
                  (_preDownloadFailCount[task.index] ?? 0) + 1;
            }
          } finally {
            // P3 补：在途集在 settle（成功/失败）后移除——出队即移会让
            // 在途章被快速 prev/next 往返重复入队（同刻双请求同章）
            if (task.gen == _preDownloadGen) {
              _preDownloadQueued.remove(task.index);
            }
          }
        }
      } finally {
        _preDownloadPumping = false;
      }
    }());
  }

  /// 统一错误映射
  String _mapError(Object e) {
    if (e is BridgeError) return e.message;
    return e.toString();
  }
}

/// 阅读器 Notifier 全局 Provider
///
/// 使用方式：
/// ```dart
/// final state = ref.watch(readerNotifierProvider);
/// ref.read(readerNotifierProvider.notifier).openBook(book);
/// ```
final readerNotifierProvider = NotifierProvider<ReaderNotifier, ReaderState>(
  ReaderNotifier.new,
);
