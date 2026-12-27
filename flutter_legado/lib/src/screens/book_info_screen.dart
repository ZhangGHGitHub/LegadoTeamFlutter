import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:share_plus/share_plus.dart';

import '../bridge/ffi.dart' show BridgeError;
import '../l10n/app_strings.dart';
import '../models/cover_settings.dart';
import '../models/models.dart';
import '../providers/auto_task/auto_task_notifier.dart';
import '../providers/book_info/characters_provider.dart';
import '../providers/book_info/related_books_provider.dart';
import '../providers/bookshelf/bookshelf_notifier.dart';
import '../providers/cover_settings/cover_settings_notifier.dart';
import '../providers/privacy/privacy_content_notifier.dart';
import '../providers/privacy/privacy_notifier.dart';
import '../providers/privacy/privacy_state.dart';
import '../providers/providers.dart';
import '../providers/reader/reader_notifier.dart';
import '../providers/sync/sync_notifier.dart';
import '../providers/tag_rules/highlight_tag_rules_notifier.dart';
import '../providers/tag_rules/tag_rules_state.dart';
import '../routes.dart';
import '../providers/ui_settings/ui_settings_notifier.dart';
import '../widgets/legado_app_bar.dart';
import '../widgets/top_bar_button.dart';
import '../services/cover_palette_service.dart';
import '../services/book_api.dart';
import '../services/cache_service.dart';
import '../services/local_book_store.dart'; // [iOS 视角F C1] 本地书相对标识解析
import '../services/network_status_service.dart';
import '../services/platform_bridge_service.dart';
import '../services/privacy_content_service.dart';
import '../services/privacy_record_alias_store.dart';
import '../services/settings_service.dart';
import '../services/webdav_book_upload_service.dart';
import '../utils/book_info_utils.dart';
import '../utils/book_open_utils.dart';
import '../utils/cover_local_path.dart';
import '../utils/meaningful_text_guard.dart'; // [U4 | 台账 0917] 详情页渲染层模板残留守卫
// [08 元信息区对齐 | 台账 0922 修订] book_progress_utils 导入已随「目录：已读 X%」
// 行移除而不再使用（工具本身保留：book_list_item 仍用，单测保留）
import '../utils/source_login_entry.dart';
import '../utils/source_login_prompt.dart';
import '../utils/txt_toc_rule.dart' show isLocalTxtBook;
import 'archive_import_dialog.dart'; // [批3 P1-3 余项] webFile 压缩包下载后解压导入
import '../widgets/book_cover.dart';
import '../widgets/custom_refresh_indicator.dart'; // [LAYOUT_PLAN P4 收尾] 详情下拉 M3 化
import '../widgets/error_view.dart';
import '../widgets/navigation/main_detail_pane_scope.dart';
import '../widgets/pill_divider.dart'; // [GLOBALCOMP B5] 弹窗菜单分隔统一
import '../widgets/privacy/private_locked_page.dart';
import '../widgets/privacy/privacy_unlock_dialog.dart';
import '../widgets/skeleton.dart'; // [LAYOUT_PLAN P4] 首屏 Skeleton 接线
import '../widgets/list_footer.dart';
import '../utils/error_message.dart';
part 'book_info_screen_load.part.dart';
part 'book_info_screen_builders.part.dart';
part 'book_info_screen_dialogs.part.dart';

// ↑ 分域 part 文件（体检 §三.16 超长文件拆分）：非生命周期方法按域拆入 extension，
// 零行为变更（同 library 私有成员可访问）。

/// 书籍详情页面
class BookInfoScreen extends ConsumerStatefulWidget {
  /// 书籍对象（路由参数规范化：优先使用 Book 对象）
  final Book? book;

  /// 书籍 URL（向后兼容，当未传入 Book 对象时使用）
  final String bookUrl;

  /// [A4 对齐 B | 2026-09-21 裁决] 进入后目录就绪即自动打开阅读器
  ///（等价重构版 `BookInfoPage(openReaderImmediately: true)`：书架未读书
  ///单击入口）；目录不可用则停留在详情页，仍可经「阅读」FAB 手动开读。
  /// 默认 false，既有入口（长按封面/书名、阅读记录、搜索等）行为不变。
  final bool openReaderImmediately;

  /// [Hero 冲突修复 | 20261227] 来源卡片登记的封面 Hero tag（可空，见
  /// [BookInfoArgs.sharedCoverTag]）：封面 Hero 优先用本值，缺省回落
  /// `book-cover:<bookUrl>`。null = 既有入口（书架/搜索等默认 tag 来源）
  /// 行为不变。
  final String? sharedCoverTag;

  const BookInfoScreen({
    super.key,
    this.book,
    this.bookUrl = '',
    this.openReaderImmediately = false,
    this.sharedCoverTag,
  });

  /// 获取有效的 bookUrl：优先从 Book 对象取值
  String get effectiveBookUrl => book?.bookUrl ?? bookUrl;

  @override
  ConsumerState<BookInfoScreen> createState() => _BookInfoScreenState();
}

class _BookInfoScreenState extends ConsumerState<BookInfoScreen> {
  final ScrollController _scrollController = ScrollController();

  /// [UI_SYNC_REFACTOR B4] 顶栏折叠进度（对齐参考仓 collapsedFraction：
  /// 封面区滚动归一化，驱动透明→玻璃色插值）
  final ValueNotifier<double> _topCollapse = ValueNotifier<double>(0);

  /// [UI_SYNC_REFACTOR B4] 封面取色 seed（null=未取/关闭开关）
  Color? _coverSeed;

  /// [设置批6b-1 审查] 「仅 WiFi」网络门控三态：null=探测中（按不可用
  /// 处理，避免蜂窝首帧闪网络背景）/ true=可用 / false=蜂窝阻塞。
  bool? _wifiAllowed;
  int _wifiGateGen = 0;
  Timer? _wifiRetryTimer;

  /// 封面取色代次（防止旧 URL/旧设置的回调覆盖新结果）
  int _coverSeedGen = 0;
  bool _isLoading = false;

  /// 整页首屏：仅在连 Book 壳都没有时显示（对齐原版先 post bookData）
  bool _pageLoading = true;

  /// 目录联网补全中（信息区已可交互）
  bool _tocLoading = false;

  /// 顶栏网络加载（对标原版 refreshProgressBar.isAutoLoading）
  bool _networkLoading = false;
  String? _loadError;
  // 当前书籍（供 AppBar 溢出菜单读取勾选态）
  Book? _loadedBook;
  List<BookChapter> _chapters = const [];
  // 当前书源（供溢出菜单条件项：设置变量/允许更新/登录/创建更新任务判定）
  BookSource? _bookSource;
  // 书架状态（对标原版 tv_shelf 加入书架/移出书架切换）
  bool _inBookshelf = false;
  // [A4 对齐 B | 2026-09-21 裁决；2026-09-22 review 硬化] 自动开读机会
  // 是否已消费：首轮全量加载完成时无条件置位（机会只属于首入——目录非空
  // 才真正自动开读，目录为空则停留详情页）；此后 _reload / 桥接刷新 /
  // 菜单刷新不再触发（对标重构版 BookInfoPage._autoStartScheduled）。
  // postFrame 回调内另有 ModalRoute 栈顶校验，防用户抢先导航后二次压栈。
  bool _autoStartScheduled = false;
  // [UI-FIX v2.0.3 | 2026-08-08] 删除提醒开关（对齐原版 LocalConfig.deleteBookAlert，本地持久化） — Qoder
  // 书源按 origin 缓存，避免每次详情页全量扫描书源列表
  static final Map<String, BookSource?> _sourceByOriginCache = {};
  SettingsService get _settingsService => ref.read(settingsProvider);
  bool _deleteBookAlert = true;

  /// [批3 P1-3 余项] webFile 书下载导入进行中的条目 URL（null=空闲；
  /// 对齐原版 waitDialog「下载中」互斥）
  String? _webFileImportingUrl;
  // [批9c] 详情页私密态：进入时是否私密（离页撤销用）、当前单本标记、
  // 自动验证是否已弹过一次
  bool _privateByEntry = false;
  bool _privateAutoUnlockRequested = false;
  bool _bookPrivate = false;
  // [批9c] 私密事实是否已判定完成：未完成前不渲染详情正文，避免首帧
  // 先露出真实书名/封面再切锁定（参考版同样先判定再发布书籍）。
  bool _privacyResolved = false;

  /// [批3 | 审核 P0-2] 详情页标签高亮求值结果（契约 §2.57）。
  /// null = 无启用规则 / 求值失败优雅降级（chip 行照旧渲染全部标签）。
  TagHighlightEvaluation? _tagEvaluation;

  /// [批9c] dispose 阶段不能再用 ref（已随 widget 释放）；提前捕获
  /// Notifier 用于离页撤销 EveryTime 授权。
  PrivacyNotifier? _privacyNotifier;

  @override
  void initState() {
    super.initState();
    // [批9c] 提前取 Notifier（dispose 时不能再读 ref）
    _privacyNotifier = ref.read(privacyNotifierProvider.notifier);
    // 发现/搜索带入的 Book 立刻上屏（对齐原版 bookData.postValue 先于网络）
    _loadedBook = widget.book;
    _pageLoading = widget.book == null && widget.effectiveBookUrl.isEmpty;
    _loadData();
    _loadDeleteBookAlert();
    PlatformBridgeService.refreshSignal.addListener(_onBridgeRefresh);
    // [UI_SYNC_REFACTOR B4] 封面区滚动 → 顶栏折叠进度（对齐参考仓
    // exitUntilCollapsed 的 collapsedFraction，120px 归一区间）
    _scrollController.addListener(() {
      final offset = _scrollController.hasClients
          ? _scrollController.offset
          : 0.0;
      final fraction = (offset / 120).clamp(0.0, 1.0);
      if ((fraction - _topCollapse.value).abs() > 0.01) {
        _topCollapse.value = fraction;
      }
    });
    // [设置批6b-1 审查] 仅 WiFi + 封面设置变化时重查网络与取色；
    // 首次探测在下方 _refreshWifiGate 内完成（不再单独取色，避免重复）
    coverSettingsListenable.addListener(_onCoverSettingsChanged);
    unawaited(_refreshWifiGate());
  }

  @override
  void dispose() {
    // [批9c] EveryTime 频率下离开详情页即撤销授权（下次进入重新验证）；
    // 非 EveryTime 为 no-op。dispose 阶段不能同步改 provider 状态
    // （会触发仍在卸载中的 listener 标记脏元素），延后到微任务。
    final privacyNotifier = _privacyNotifier;
    final url = _loadedBook?.bookUrl ?? widget.effectiveBookUrl;
    if (privacyNotifier != null) {
      Future.microtask(() {
        try {
          privacyNotifier.revokeBook(url);
        } catch (e) {
          debugPrint('详情页撤销私密授权失败（忽略）：$e');
        }
      });
    }
    coverSettingsListenable.removeListener(_onCoverSettingsChanged);
    _wifiRetryTimer?.cancel();
    _wifiRetryTimer = null;
    PlatformBridgeService.refreshSignal.removeListener(_onBridgeRefresh);
    _scrollController.dispose();
    _topCollapse.dispose();
    super.dispose();
  }

  /// 封面设置变化：只重查网络门控（取色由门控结果统一驱动，避免重复）
  void _onCoverSettingsChanged() {
    unawaited(_refreshWifiGate());
    if (mounted) setState(() {});
  }

  /// 探测「仅 WiFi」门控（关闭时恒允许；开启时查询平台通道）
  ///
  /// 三态：探测中 null → 背景按 surface；蜂窝 false → 纯 surface + 5s
  /// 重试（恢复 WiFi 自动加载）；WiFi true → 加载背景并取色。
  Future<void> _refreshWifiGate() async {
    final cover = coverSettingsListenable.value;
    final gen = ++_wifiGateGen;
    final book = _loadedBook;
    // 本地封面不访问网络：无需查询 WiFi（设备回归 P2-1）
    final coverUrl = book?.customCoverUrl ?? book?.coverUrl;
    final isLocalCover = isLocalCoverUrl(coverUrl);
    if (!cover.loadOnlyOnWifi || isLocalCover) {
      _wifiRetryTimer?.cancel();
      _wifiRetryTimer = null;
      if (!mounted || gen != _wifiGateGen) return;
      if (_wifiAllowed != true) setState(() => _wifiAllowed = true);
      if (book != null) unawaited(_extractCoverSeed(book));
      return;
    }
    final wifi = await NetworkStatusService.instance.isWifi();
    if (!mounted || gen != _wifiGateGen) return;
    if (!wifi) {
      _wifiRetryTimer?.cancel();
      _wifiRetryTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted) return;
        unawaited(_refreshWifiGate());
      });
      if (_wifiAllowed != false) setState(() => _wifiAllowed = false);
      if (_coverSeed != null) setState(() => _coverSeed = null);
      return;
    }
    _wifiRetryTimer?.cancel();
    _wifiRetryTimer = null;
    if (_wifiAllowed != true) setState(() => _wifiAllowed = true);
    if (book != null) unawaited(_extractCoverSeed(book));
  }

  /// [UI_SYNC_REFACTOR B4] 封面取色（跟随封面换肤开关开启时生效）
  ///
  /// [设置批6b-1 审查 P1-2] 总是默认封面时不取色；仅 WiFi 开启且当前
  /// 为蜂窝网络时跳过取色（背景已退纯 surface）。
  Future<void> _extractCoverSeed(Book book) async {
    final gen = ++_coverSeedGen;
    final ui = uiSettingsListenable.value;
    final cover = coverSettingsListenable.value;
    if (!ui.bookInfoFollowCoverColor || cover.useDefaultCover) {
      if (mounted && _coverSeed != null) {
        setState(() => _coverSeed = null);
      }
      return;
    }
    final coverUrl = book.customCoverUrl ?? book.coverUrl;
    if (coverUrl == null || coverUrl.isEmpty) {
      if (mounted && _coverSeed != null) {
        setState(() => _coverSeed = null);
      }
      return;
    }
    if (cover.loadOnlyOnWifi && !isLocalCoverUrl(coverUrl)) {
      final wifi = await NetworkStatusService.instance.isWifi();
      if (!mounted || gen != _coverSeedGen) return;
      if (!wifi) {
        if (_coverSeed != null) setState(() => _coverSeed = null);
        return;
      }
    }
    final seed = await CoverPaletteService.extractSeed(coverUrl);
    if (!mounted || gen != _coverSeedGen) return;
    setState(() => _coverSeed = seed);
  }

  /// [批3 | 审核 P0-2] 加载详情页标签高亮求值结果（契约 §2.57）
  ///
  /// 输入标签 = `_buildKindLabels(book)`（customTag 自定义标签在前 +
  /// kind 分类 + 本地书文件大小，与 chip 行同源；对齐参考版
  /// `getDisplayTagList()`，契约 §2.57 差异登记③已对齐）。经
  /// [HighlightTagRulesNotifier.evaluate] 求值（JSON 解析下沉 notifier 层）。
  ///
  /// **优雅降级**：求值失败 / 无启用规则 → `_tagEvaluation = null`，
  /// chip 行照旧渲染全部标签，不阻断详情页（契约 §2.57 渲染接入）。
  Future<void> _loadTagHighlight(Book book) async {
    try {
      final labels = _buildKindLabels(book);
      if (labels.isEmpty) {
        if (mounted && _tagEvaluation != null) {
          setState(() => _tagEvaluation = null);
        }
        return;
      }
      final eval = await ref
          .read(highlightTagRulesNotifierProvider.notifier)
          .evaluate(labels);
      if (!mounted) return;
      setState(() => _tagEvaluation = eval);
    } catch (_) {
      // 兜底降级（evaluate 内部已捕获，此处防 _buildKindLabels 等同步异常）
      if (mounted && _tagEvaluation != null) {
        setState(() => _tagEvaluation = null);
      }
    }
  }

  /// [PARITY C1 D3] 右下绿色「阅读」胶囊 FAB（对齐参考 08 量化：
  /// 约 101×55dp 绿底 (175,242,196) / 深绿字 (11,81,48)，右 18dp / 底 17dp；
  /// 标签固定「阅读」（原「继续阅读」文案移除，参考即固定「阅读」）；
  /// 阅读跳转链路 _openReader 行为不变，续读位置仍取 durChapterIndex，
  /// 加书架/移出书架入口保留在操作区第一卡）
  /// [批3 P1-3 余项] webFile 书对齐原版 tvRead：先弹「下载并导入文件」
  /// 选择，导入成功后 readBook。
  Widget _buildReadFab() {
    final book = _loadedBook;
    if (book == null) return const SizedBox.shrink();
    return FloatingActionButton.extended(
      backgroundColor: const Color(0xFFAFF2C4),
      foregroundColor: const Color(0xFF0B5130),
      icon: const Icon(Symbols.menu_book_rounded),
      label: Text(AppStrings.readAction),
      onPressed: () => BookOpenUtils.isWebFileBook(book)
          ? _showWebFilePicker(openReaderAfter: true)
          : _openReader(context, book, book.durChapterIndex),
    );
  }

  /// [UI_SYNC_REFACTOR B4] 顶栏 actions（原 appBar actions 原样迁移，
  /// 由折叠 SliverAppBar 经 TopBarActionStyler 统一注入样式）
  List<Widget> _buildTopBarActions() {
    // [批9c] 私密标记菜单项：未设置密码时置灰并提示（安全兜底，避免锁死）
    final privacy = ref.watch(privacyNotifierProvider);
    return [
      // 编辑：仅在架书籍显示（对标原版 editMenuItem.isVisible = inBookshelf）
      if (_inBookshelf)
        IconButton(
          icon: const Icon(Symbols.edit_rounded),
          tooltip: AppStrings.bookInfoEditTooltip,
          onPressed: () async {
            try {
              final book = _loadedBook;
              if (book == null) return;
              if (!mounted) return;
              // [fix Task#24 | 2026-08-08] 去掉 <bool> 泛型，避免 routes 表
              // MaterialPageRoute<dynamic> 运行时强转崩溃 — Qoder
              final saved = await Navigator.pushNamed(
                context,
                AppRoutes.editBookInfo,
                arguments: book,
              );
              // 编辑保存成功后重新加载书籍信息
              if (saved == true && mounted) {
                _reload();
              }
            } catch (e) {
              // [审计修复 §4.1] 不再静默吞异常，向用户提示 — Qoder
              debugPrint('编辑书籍信息失败: $e');
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(AppStrings.bookInfoUnavailable)),
                );
              }
            }
          },
        ),
      IconButton(
        icon: const Icon(Symbols.ios_share_rounded),
        tooltip: AppStrings.shareAction,
        onPressed: () async {
          try {
            final book = _loadedBook;
            if (book == null) return;
            // 对齐原版 menu_share_it：bookUrl#bookJson + SourceCallBack
            // — Cursor UI
            final shareStr = '${book.bookUrl}#${jsonEncode(book.toJson())}';
            final api = ref.read(bookApiProvider);
            final r = await api.sourceCallBackBtn(
              event: 'clickShareBook',
              bookUrl: book.bookUrl,
              bookType: book.bookType,
              result: shareStr,
            );
            final invoked = r['invoked'] == true;
            final jsTrue = r['jsTrue'] == true;
            if (!invoked || !jsTrue) {
              await Share.share(shareStr);
            }
          } catch (e) {
            // [审计修复 §4.1] 不再静默吞异常，向用户提示 — Qoder
            debugPrint('分享书籍失败: $e');
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(AppStrings.bookInfoUnavailable)),
              );
            }
          }
        },
      ),
      if (_bookSource?.customButton == true)
        IconButton(
          icon: const Icon(Symbols.extension_rounded),
          tooltip: AppStrings.customAction,
          onPressed: _onCustomButton,
        ),
      // 安卓原版三点菜单；P2-2 自定义按钮已接通 callBackBtn 中途 UI 桥
      PopupMenuButton<String>(
        tooltip: AppStrings.moreActions,
        onSelected: _handleMenu,
        itemBuilder: (_) {
          final book = _loadedBook;
          final source = _bookSource;
          final hasSource = source != null;
          final isLocal = book != null && !_isOnlineBook(book);
          final isLocalTxt = book != null && _isLocalTxt(book);
          final hasLogin = (source?.loginUrl ?? '').isNotEmpty;
          final canUpd = book?.canUpdate ?? true;
          final cs = Theme.of(context).colorScheme;
          // [U1 | 台账 0917] 勾选项尾部化：CheckboxListTile 式右侧 ✓
          //（对齐参考 08 勾选项尾样式；原 CheckedPopupMenuItem 为 leading ✓）
          PopupMenuItem<String> checkedItem(
            String value,
            String label,
            bool checked,
          ) {
            return PopupMenuItem<String>(
              value: value,
              child: Row(
                children: [
                  Expanded(child: Text(label)),
                  if (checked)
                    Icon(Symbols.check_rounded, size: 18, color: cs.primary),
                ],
              ),
            );
          }

          return [
            // ── 前段：对齐参考 08 菜单项序（U1 | 台账 0917）──
            // 编辑（顶栏编辑图标仅架上书显示；菜单项全量可用——能力已存在，
            // 非功能新增；_handleMenu 'edit' 逻辑同顶栏图标）
            PopupMenuItem(value: 'edit', child: Text(AppStrings.edit)),
            PopupMenuItem(
              value: 'refresh',
              child: Text(AppStrings.refreshAction),
            ),
            PopupMenuItem(
              value: 'readRecord',
              child: Text(AppStrings.readRecordLabel),
            ),
            // [批35] 书籍级阅读记录开关（对齐参考版
            // `BookInfoMenuAction.ToggleReadRecordDisabled`：仅架上书显示，
            // 勾选态 = 当前已独立关闭阅读记录）
            if (_inBookshelf && book != null)
              checkedItem(
                'readRecordDisabled',
                AppStrings.bookDisableReadRecord,
                book.disableReadRecord,
              ),
            // 设置源变量（Task #63 冻结 / #64-65 实现，§5.11-3 已接通）/
            // 设置书籍变量（[Task #39 §5.11-4] 已接通变量对话框 + updateBook）
            if (hasSource)
              PopupMenuItem(
                value: 'sourceVariable',
                child: Text(AppStrings.sourceSetVariable),
              ),
            if (hasSource)
              PopupMenuItem(
                value: 'bookVariable',
                child: Text(AppStrings.setBookVariable),
              ),
            PopupMenuItem(
              value: 'copyBookUrl',
              child: Text(AppStrings.copyBookUrl),
            ),
            PopupMenuItem(
              value: 'copyTocUrl',
              child: Text(AppStrings.copyTocUrl),
            ),
            PopupMenuItem(value: 'top', child: Text(AppStrings.pinToTop)),
            // 允许更新（书源存在；勾选态尾部 ✓）
            if (hasSource)
              checkedItem(
                'canUpdate',
                AppStrings.allowUpdate,
                book?.canUpdate ?? true,
              ),
            // [UI-fix v2.0.3] 删除提醒接通本地持久化（对齐原版
            // LocalConfig.deleteBookAlert；勾选态尾部 ✓）
            checkedItem(
              'deleteAlert',
              AppStrings.deleteAlert,
              _deleteBookAlert,
            ),
            PopupMenuItem(
              value: 'clearCache',
              child: Text(AppStrings.clearCacheTitle),
            ),
            // ── 分隔线后：本端独有项（双基准 + 红线：功能不删除）──
            // [GLOBALCOMP B5] 自造 disabled PopupMenuItem+Divider 换统一
            // PillMenuDivider（对齐 B1 批 8 处弹窗菜单分隔形态）
            const PillMenuDivider<String>(),
            if (source?.customButton == true)
              PopupMenuItem(
                value: 'customBtn',
                child: Text(AppStrings.customAction),
              ),
            if (isLocal)
              PopupMenuItem(
                value: 'upload',
                child: Text(AppStrings.uploadToRemote),
              ),
            // 创建书籍更新任务（在架 + 书源 + 非本地 + 允许更新；
            // [Task #39 §5.11-2] 已接通 AutoTaskScreen 编辑/创建流程）
            if (_inBookshelf && hasSource && !isLocal && canUpd)
              PopupMenuItem(
                value: 'updateTask',
                child: Text(AppStrings.createBookUpdateTask),
              ),
            // 登录（书源支持登录时）
            if (hasLogin)
              PopupMenuItem(
                value: 'login',
                child: Text(AppStrings.loginAction),
              ),
            // [B1 形态对齐]「分组」由操作宫格收纳进 ⋮ 菜单（复用 _showChangeGroup）
            PopupMenuItem(
              value: 'group',
              child: Text(AppStrings.groupSettings),
            ),
            // 拆分长章节（仅本地 txt；勾选态尾部 ✓；
            // isLocalTxt 已隐含 book != null，Dart 3 提升生效）
            if (isLocalTxt)
              checkedItem(
                'splitLongChapter',
                AppStrings.splitLongChapter,
                book.readConfig?.splitLongChapter ?? true,
              ),
            PopupMenuItem(
              value: 'cacheDownloads',
              child: Text(AppStrings.cacheDownloadQueue),
            ),
            PopupMenuItem(value: 'log', child: Text(AppStrings.logLabel)),
            // [批9c] 标记/取消私密（对齐参考版 BookInfoMenuAction.TogglePrivate）
            PopupMenuItem<String>(
              value: 'togglePrivate',
              enabled: privacy.hasPassword,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _bookPrivate
                          ? AppStrings.unmarkPrivate
                          : AppStrings.markAsPrivate,
                    ),
                  ),
                  if (!privacy.hasPassword)
                    Text(
                      AppStrings.setPasswordFirst,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ];
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    // 对标原版 activity_book_info.xml：封面背景 + 渐变遮罩 + 折叠 TitleBar
    // [UI_SYNC_REFACTOR B4] 封面取色换肤：ColorScheme 400ms 渐变
    //（对齐参考仓 rememberBookInfoColorTheme tween(400, FastOutSlowIn)；
    // bookInfoFollowCoverColor 开关关闭或未取到 seed 时保持原配色）
    //
    // [批9c] 私密且未授权：整页锁定（3 条占位条，不渲染书名/作者/来源/
    // 标签/简介/操作区，FAB 隐藏）；解锁后 provider 变化自动重建为正常页。
    final privacy = ref.watch(privacyNotifierProvider);
    final privacyContent = ref.watch(privacyContentProvider);
    final currentBook = _loadedBook;
    final privacyPending = !_privacyResolved;
    final privateLocked =
        currentBook != null &&
        _privateByEntry &&
        privacyContent.loaded &&
        privacy.isBookLocked(currentBook, isPrivate: true);
    final baseTheme = Theme.of(context);
    final seed = _coverSeed;
    final followCover = uiSettingsListenable.value.bookInfoFollowCoverColor;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: followCover && seed != null ? 1 : 0),
      duration: const Duration(milliseconds: 400),
      curve: Curves.fastOutSlowIn,
      builder: (context, t, child) {
        var scheme = baseTheme.colorScheme;
        if (seed != null && t > 0) {
          final target = ColorScheme.fromSeed(
            seedColor: seed,
            brightness: baseTheme.colorScheme.brightness,
          );
          scheme = ColorScheme.lerp(scheme, target, t);
        }
        return Theme(
          data: baseTheme.copyWith(colorScheme: scheme),
          child: child!,
        );
      },
      child: Scaffold(
        // [UI_SYNC_REFACTOR B4] appBar → 折叠 SliverAppBar（入 body 首位
        // sliver，collapsedFraction 驱动透明→surfaceContainer 插值）
        // [批9c] 未验证时不提供“直接开始阅读”入口，避免绕过验证
        floatingActionButton:
            _pageLoading ||
                privacyPending ||
                _loadedBook == null ||
                privateLocked
            ? null
            : _buildReadFab(),
        // [PARITY C1 D3] FAB 定位对齐参考 08 量化：右下角（slot 默认边距
        // 16dp ≈ 参考右 18dp / 底 17dp，误差 <2dp 在容差内）
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
        body: _pageLoading || privacyPending
            // [LAYOUT_PLAN P4] 首屏 Skeleton 接线：详情骨架替代整页 LoadingIndicator
            // （shimmer 1200ms 已在 skeleton.dart 实现）
            ? ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: 4,
                itemBuilder: (_, _) => const ListSkeletonItem(),
              )
            : _loadError != null && _loadedBook == null
            ? ErrorView(message: _loadError!, onRetry: _reload)
            : _loadedBook == null
            ? ErrorView(message: AppStrings.bookNotExist)
            : privateLocked
            // [批9c] 锁定页不组合任何真实详情内容
            ? _buildPrivateLockedPage(context, privacy)
            // [设置批6b-1 审查 P1-2] 封面设置变化（总是默认封面/
            // 仅 WiFi/描边阴影）即时刷新详情背景与封面
            : ValueListenableBuilder<CoverSettings>(
                valueListenable: coverSettingsListenable,
                builder: (context, _, _) =>
                    _buildPage(context, _loadedBook!, _chapters),
              ),
        // [B1 形态对齐 | full-stack-engineer + UI] 底部固定双按钮栏已移除：
        // 阅读入口改右下浮动胶囊（floatingActionButton 在位），
        // 加书架/移出书架入口保留在四宫格第一格，功能不丢失
      ),
    );
  }
}
