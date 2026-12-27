import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../widgets/legado_app_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../bridge/ffi.dart' show BridgeError;
import '../l10n/app_strings.dart';
import '../models/bookshelf_settings.dart';
import '../models/main_tab.dart';
import '../models/models.dart';
import '../providers/bookshelf/bookshelf_notifier.dart';
import '../providers/bookshelf_settings/bookshelf_settings_notifier.dart';
import '../providers/cover_settings/cover_settings_notifier.dart'
    show coverSettingsListenable;
import '../providers/providers.dart';
import '../providers/privacy/privacy_notifier.dart';
import '../providers/reader/reader_notifier.dart';
import '../providers/ui_settings/ui_settings_notifier.dart'
    show TopBarButtonStyle, uiSettingsListenable;
import '../routes.dart';
import '../services/book_api.dart' show BookApi;
import '../services/cover_aspect_ratio.dart';
import '../services/local_book_store.dart';
import '../utils/app_route_observer.dart';
import '../utils/book_open_utils.dart';
import '../utils/book_progress_utils.dart';
import '../utils/book_source_match.dart';
import '../utils/bookshelf_sort.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/batch_progress_dialog.dart';
import '../widgets/book_display_tags_row.dart';
import '../widgets/book_grid_item.dart';
import '../widgets/book_list_item.dart';
import '../widgets/bookshelf/bookshelf_config_sheet.dart';
import '../widgets/bookshelf/bookshelf_folder_card.dart';
import '../widgets/bookshelf/group_manage_sheet.dart';
import '../widgets/bookshelf/group_select_sheet.dart';
import '../widgets/custom_refresh_indicator.dart';
import '../widgets/empty_state.dart';
import '../widgets/error_view.dart';
import '../widgets/export_file_sheet.dart';
import '../widgets/md3_fast_scroller.dart';
import '../widgets/navigation/main_detail_pane_scope.dart';
import '../widgets/privacy/private_locked_page.dart';
import '../widgets/privacy/privacy_unlock_dialog.dart';
import '../widgets/skeleton.dart'; // [LAYOUT_PLAN P4] 首屏 Skeleton 接线
import '../utils/error_message.dart';

/// 书架页面（Riverpod ConsumerStatefulWidget）
///
/// 状态由 [BookshelfNotifier] 管理，Widget 层仅负责渲染与交互。
/// Notifier 在 build() 时自动加载数据，无需 initState。
/// [骨架对齐 2.0.260 | 台账 1-3] 布局骨架（对齐参考 03/03b 截图）：
/// 可折叠大标题「书架」→ 常驻分组 tab 行（无分组数据时回落单一「全部」
/// tab）→ 3 列大封面网格（卡片=封面+居中书名，[parity fix 2.0.264] 列数
/// 2→3 修正）。搜索入口收敛为顶栏
/// 🔍 图标；页内全宽搜索条与统计/最近阅读行已按红线清理移除。
class BookshelfScreen extends ConsumerStatefulWidget {
  /// 回滚顶部信号（主页双击底栏书架项时自增，对标原版 gotoTop）
  final ValueNotifier<int>? scrollTopSignal;

  /// 文件夹模式返回控制器（设置批6a-2）
  ///
  /// 主页（[HomeScreen]）传入后，系统返回键由主页统一分发：组内返回先
  /// 回组根并消费本次返回，根级返回继续走既有「切回书架 / 双击退出」。
  /// 测试或独立宿主不传时，书架页内用 [PopScope] 自行消费。
  final BookshelfFolderBackController? folderBackController;

  const BookshelfScreen({
    super.key,
    this.scrollTopSignal,
    this.folderBackController,
  });

  @override
  ConsumerState<BookshelfScreen> createState() => _BookshelfScreenState();
}

/// 文件夹模式两段式返回控制器（设置批6a-2）
///
/// 主页持有并传给书架页；[handleBack] 返回 true 表示本次返回已被消费
/// （组内 → 组根）。根级返回返回 false，交给主页既有返回逻辑。
class BookshelfFolderBackController {
  bool Function()? _handler;

  /// 书架页挂载时注册返回处理（只允许一个书架实例）
  void attach(bool Function() handler) {
    _handler = handler;
  }

  /// 书架页卸载时移除处理（避免持有已销毁 State）
  void detach(bool Function() handler) {
    // 实例方法 tear-off 在不同取值处相等但不 identical；必须用 ==
    if (_handler == handler) _handler = null;
  }

  /// 尝试消费一次返回（true = 已从组内回到组根）
  bool handleBack() => _handler?.call() ?? false;
}

// [骨架对齐 2.0.260 | 台账 1-3] 分组数变化时 _ensureTabController 会重建
// TabController（生命周期内多个 ticker），故用 TickerProviderStateMixin
// 而非 SingleTickerProviderStateMixin（后者对第二个 ticker 抛断言）
class _BookshelfScreenState extends ConsumerState<BookshelfScreen>
    with TickerProviderStateMixin, RouteAware {
  TabController? _tabController;
  int _tabControllerLen = 0;
  final ScrollController _scrollController = ScrollController();

  /// [批9c 回修 P0-1] dispose 阶段不能读 ref；提前捕获用于撤销分组授权
  PrivacyNotifier? _privacyNotifier;

  /// 页面 TickerMode 上一帧状态（主页 PageView 用它表达当前页可见性）
  bool? _tickerEnabled;

  /// 已订阅的路由（didChangeDependencies 可能多次调用，避免重复退订）
  ModalRoute<void>? _subscribedRoute;

  /// 最近一帧选中的分组 ID（dispose 时 ref 不可用，用它撤销授权）
  int? _lastGroupId;

  /// 文件夹根目录滚动位置（与组内容分开，返回根目录时保留浏览位置）
  final ScrollController _folderScrollController = ScrollController();

  /// 文件夹模式是否停留在根目录（仅 groupStyle=2 生效）
  bool _inFolderRoot = true;

  /// 记录上一次分组样式，切换样式时把文件夹状态复位到根目录
  int? _lastGroupStyle;

  /// [设置批6a-1] 更新全部时的待更新数量（`showWaitUpCount` 顶栏角标）
  final ValueNotifier<int> _waitUpCount = ValueNotifier<int>(0);

  /// 书架内搜索过滤输入控制器（[BookshelfState.isFilterMode] 时挂载）
  final TextEditingController _filterController = TextEditingController();
  final FocusNode _filterFocusNode = FocusNode();

  /// 书架内容实际宽度（多栏/窄 pane 小于窗口宽；配置面板列数提示用）
  double? _lastViewportWidth;

  /// [P2-5] 正在打开中的书（按 bookUrl 去重）
  ///
  /// `_openBook` 在 push 前有「书源列表查询 + 漫画开关镜像刷新」两段
  /// await；弱网/书源多时用户双击会在第一段 await 期间再次进入并压入
  /// 第二个阅读器。这里只拦截**同一本**书的并发打开（不同书仍可各自
  /// 打开），且由 `finally` 覆盖所有退出路径（异常、context 卸载等）
  /// 复位，避免守卫泄漏导致该书此后无法打开。
  final Set<String> _openingBookUrls = <String>{};

  @override
  void initState() {
    super.initState();
    // [批9c 回修 P0-1] 提前取 Notifier（dispose 时不能再读 ref）
    _privacyNotifier = ref.read(privacyNotifierProvider.notifier);
    widget.scrollTopSignal?.addListener(_onScrollTopSignal);
    // [设置批6a-2] 主页统一分发返回键：组内 → 组根
    widget.folderBackController?.attach(_handleFolderBack);
    // [批39] 封面比例设置/新解析比例 → 网格行高重算
    uiSettingsListenable.addListener(_onCoverLayoutChanged);
    coverAspectRatioRevision.addListener(_onCoverLayoutChanged);
    // [批6a-2] 全局封面阴影开关 → 文件夹组卡片阴影重绘
    coverSettingsListenable.addListener(_onCoverLayoutChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // P0-1：路由被压在书架上（详情/阅读器/搜索等）视为「离开书架」，
    // EveryTime 下撤销当前分组授权，返回后需重新验证。
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _subscribedRoute)) {
      if (_subscribedRoute != null) {
        opaquePageRouteObserver.unsubscribe(this);
      }
      _subscribedRoute = route;
      opaquePageRouteObserver.subscribe(this, route);
    }
    // P0-1：主页 PageView 用 TickerMode 表达页签可见性；切走当前书架页
    // 时同样视为离开（不会触发路由回调，也不会 dispose）。
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (_tickerEnabled == true && !tickerEnabled) {
      _revokeGroupDeferred(_lastGroupId);
    }
    _tickerEnabled = tickerEnabled;
  }

  @override
  void didPushNext() {
    // 有页面压栈到书架之上：撤销当前分组授权（EveryTime 下离开即失效）
    _revokeGroupDeferred(_lastGroupId);
  }

  /// 撤销当前选中分组的授权（用户主动离开分组场景）
  void _revokeSelectedGroupDeferred() {
    if (!mounted) return;
    _revokeGroupDeferred(
      ref.read(bookshelfNotifierProvider).selectedGroup?.groupId,
    );
  }

  /// 延迟撤销指定分组授权（避免在 build/didChangeDependencies 同步改 provider）
  void _revokeGroupDeferred(int? groupId) {
    final notifier = _privacyNotifier;
    if (notifier == null || groupId == null || groupId <= 0) return;
    Future.microtask(() {
      try {
        notifier.revokeGroup(groupId);
      } catch (e) {
        debugPrint('[书架] 撤销分组私密授权失败（忽略）：$e');
      }
    });
  }

  @override
  void dispose() {
    widget.folderBackController?.detach(_handleFolderBack);
    // P0-1：书架销毁同样撤销当前分组授权
    _revokeGroupDeferred(_lastGroupId);
    if (_subscribedRoute != null) {
      opaquePageRouteObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    uiSettingsListenable.removeListener(_onCoverLayoutChanged);
    coverAspectRatioRevision.removeListener(_onCoverLayoutChanged);
    coverSettingsListenable.removeListener(_onCoverLayoutChanged);
    widget.scrollTopSignal?.removeListener(_onScrollTopSignal);
    _scrollController.dispose();
    _folderScrollController.dispose();
    _waitUpCount.dispose();
    _filterController.dispose();
    _filterFocusNode.dispose();
    _tabController?.removeListener(_onTabControllerChanged);
    _tabController?.dispose();
    super.dispose();
  }

  /// [书架多选对齐参考版 2026-12-27] 编辑态返回语义（对齐参考版
  /// `BackHandler(enabled = isEditMode)`，BookshelfScreen.kt 502-507）：
  /// 有选中的书时先清除选中（保持编辑态），没有选中才退出编辑态。
  /// 返回 true = 已消费本次返回。
  bool _handleBatchBack() {
    if (!mounted) return false;
    final state = ref.read(bookshelfNotifierProvider);
    if (!state.isBatchMode) return false;
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    if (state.selectedUrls.isNotEmpty) {
      notifier.clearSelection();
    } else {
      notifier.toggleBatchMode();
    }
    return true;
  }

  /// 文件夹模式系统返回：组内先回组根（返回 true = 已消费本次返回）
  ///
  /// [书架多选对齐参考版 2026-12-27] 编辑态返回语义最优先（参考版
  /// BackHandler enabled=isEditMode：有选中先清选中、无选中退出编辑态），
  /// 再回组根；根目录返回 false，交给主页既有逻辑（切回书架 / 双击退出）。
  bool _handleFolderBack() {
    if (!mounted) return false;
    // 编辑态优先于过滤态/文件夹导航（两者与编辑态互斥或让位）
    if (_handleBatchBack()) return true;
    final state = ref.read(bookshelfNotifierProvider);
    // 过滤态优先退出过滤（默认「顶部标签/隐藏标签」样式也必须生效，
    // 因此放在 bookGroupStyle 判定之前）
    if (state.isFilterMode) {
      _exitShelfFilter(ref);
      return true;
    }
    final settings = ref.read(bookshelfSettingsProvider);
    if (settings.bookGroupStyle != 2) return false;
    if (_inFolderRoot) return false;
    _exitFolderToRoot();
    return true;
  }

  /// 从组内容返回文件夹根目录（过滤态下退化为「退出过滤」）
  void _exitFolderToRoot() {
    if (!mounted) return;
    if (ref.read(bookshelfNotifierProvider).isFilterMode) {
      _exitShelfFilter(ref);
      return;
    }
    if (_inFolderRoot) return;
    final state = ref.read(bookshelfNotifierProvider);
    if (state.isBatchMode) {
      ref.read(bookshelfNotifierProvider.notifier).toggleBatchMode();
    }
    // P0 复审：返回组根即离开分组，撤销 EveryTime 分组授权；
    // 根卡片据此重新显示锁定态，重进需再次验证。
    _revokeSelectedGroupDeferred();
    setState(() => _inFolderRoot = true);
  }

  /// 点按文件夹卡片进入组内容（同时持久化选中分组）
  Future<void> _enterFolderGroup(BookGroup group) async {
    final state = ref.read(bookshelfNotifierProvider);
    final index = state.groups.indexWhere((g) => g.groupId == group.groupId);
    if (index < 0) {
      // [审查 P2-2] 分组加载失败时 groups 为空，展示层仍合成「全部」；
      // 此时直接进入组内容（booksInGroup(null) = 全部书籍）。
      if (state.groups.isEmpty && group.groupId == BookGroupId.all) {
        _enterFolderContent();
      }
      return;
    }
    if (state.isBatchMode) {
      ref.read(bookshelfNotifierProvider.notifier).toggleBatchMode();
    }
    await ref.read(bookshelfNotifierProvider.notifier).selectGroup(index);
    if (!mounted) return;
    _enterFolderContent();
  }

  /// 从文件夹根目录进入组内容（不改变选中分组）
  void _enterFolderContent() {
    if (!mounted) return;
    final state = ref.read(bookshelfNotifierProvider);
    if (state.isBatchMode) {
      ref.read(bookshelfNotifierProvider.notifier).toggleBatchMode();
    }
    // P0 复审：从根重进（含 select_mode 路径）不允许复用旧分组授权，
    // 先撤销再进入，锁定页/验证闸门据此重新出现。
    _revokeSelectedGroupDeferred();
    setState(() => _inFolderRoot = false);
    // 进入分组时从内容顶部开始（组内滚动位置不跨组串用）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
    });
  }

  /// 分组样式切换（含进入/离开文件夹模式）→ 文件夹状态复位根目录
  void _syncFolderStateForStyle(BookshelfSettings settings) {
    final style = settings.bookGroupStyle;
    if (_lastGroupStyle == style) return;
    _lastGroupStyle = style;
    if (_inFolderRoot) return;
    // 不能在 build 期间 setState：帧后复位（样式已变化时本帧按非文件夹
    // 路径渲染，下一帧回到根目录，不会闪回组内容）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_inFolderRoot) {
        // 样式切换导致返回组根：同样撤销分组授权
        _revokeSelectedGroupDeferred();
        setState(() => _inFolderRoot = true);
      }
    });
  }

  /// 封面比例设置变化 / 新比例解析 → 重算网格行高
  void _onCoverLayoutChanged() {
    if (mounted) setState(() {});
  }

  /// 双击底栏书架项 → 列表回滚顶部（对标 BaseBookshelfFragment.gotoTop）
  void _onScrollTopSignal() {
    // 文件夹根目录使用独立滚动控制器（组内容返回根目录时位置保留）
    final controller =
        _inFolderRoot && ref.read(bookshelfSettingsProvider).bookGroupStyle == 2
        ? _folderScrollController
        : _scrollController;
    if (!controller.hasClients) return;
    controller.animateTo(
      0,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  /// 按分组数量维护 TabController（分组数变化时重建）。
  /// 不在 build 期间同步 index（会被 TabBar 内部状态覆盖），
  /// 改由 [_onTabControllerChanged] 在帧后回调中对齐。
  TabController _ensureTabController(int length) {
    if (_tabController == null || _tabControllerLen != length) {
      _tabController?.removeListener(_onTabControllerChanged);
      _tabController?.dispose();
      _tabController = TabController(length: length, vsync: this);
      _tabController!.addListener(_onTabControllerChanged);
      _tabControllerLen = length;
    }
    return _tabController!;
  }

  /// TabController 变化 → 持久化选中分组（对标原版 onTabSelected）
  ///
  /// [设置批6a-1] Tab 列表可能因「隐藏空分组」而短于 `state.groups`，
  /// 此处把可见索引映射回数据源索引再持久化。
  void _onTabControllerChanged() {
    final controller = _tabController;
    if (controller == null || controller.indexIsChanging) return;
    final state = ref.read(bookshelfNotifierProvider);
    final settings = ref.read(bookshelfSettingsProvider);
    final visible = state.visibleGroups(hideEmpty: settings.hideEmptyGroups);
    if (controller.index < 0 || controller.index >= visible.length) return;
    final group = visible[controller.index];
    final allIndex = state.groups.indexWhere((g) => g.groupId == group.groupId);
    if (allIndex >= 0 && allIndex != state.selectedGroupIndex) {
      ref.read(bookshelfNotifierProvider.notifier).selectGroup(allIndex);
      // [书架多选对齐参考版 2026-12-27] 参考版 LaunchedEffect(currentPage)
      // → clearSelection：切换分组即清空选中（选中集不跨分组残留，摘要
      // 「已选N本」与当前组可见列表保持一致）
      ref.read(bookshelfNotifierProvider.notifier).clearSelection();
    }
  }

  /// 状态选中分组 → 帧后同步到 TabController（避免 build 期间改动）
  void _syncTabControllerIndex(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final controller = _tabController;
      if (!mounted || controller == null) return;
      if (controller.index != index && index < controller.length) {
        controller.animateTo(index);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(bookshelfNotifierProvider);
    final settings = ref.watch(bookshelfSettingsProvider);
    // P0-1：缓存当前分组 ID 供页面离开/dispose 撤销授权
    _lastGroupId = state.selectedGroup?.groupId;
    // [骨架对齐 2.0.260 | 台账 1-3] 主内容/空态：大标题 + 分组 tab 行以
    // sliver 形式并入下方 CustomScrollView（对齐参考 03/03b 截图：空态
    // 同样保留「书架」大标题 + 分组 tab 行）；加载/错误态保留标准
    // LegadoAppBar。
    final plainAppBar =
        (state.isLoading && state.books.isEmpty) ||
        (state.error != null && state.books.isEmpty);
    // [GLOBALCOMP B4] 页壳统一：AppScaffold（行为等价直通 Scaffold）
    final scaffold = AppScaffold(
      topBar: plainAppBar ? _buildAppBar(context, ref) : null,
      body: LayoutBuilder(
        builder: (context, constraints) {
          // 记录书架栏实际宽度（配置面板列数提示与入口夹取同口径）
          _lastViewportWidth = constraints.maxWidth;
          return _buildBody(context, ref);
        },
      ),
    );
    // [设置批6a-2] 独立宿主（无主页控制器）时由书架页自行消费返回：
    // 组内 PopScope → 先回组根；根级 canPop=false 维持既有行为。
    // 主页宿主由 HomeScreen 的 PopScope 统一分发（避免同路由多个 PopScope
    // 同时收到回调导致「回组根 + 退出」双动作）。
    // 非文件夹模式不注册 PopScope，避免独立宿主回归原有返回语义。
    // [书架多选对齐参考版 2026-12-27] 编辑态下独立宿主（无主页控制器）
    // 自行消费返回：有选中先清选中、无选中退出编辑态（参考版
    // BackHandler enabled=isEditMode）。宿主模式由 HomeScreen 统一分发到
    // [_handleFolderBack]（同一语义），不重复注册 PopScope，避免一次返回
    // 被消费两次（清选中后又立即退出编辑态）。
    if (widget.folderBackController == null && state.isBatchMode) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleBatchBack();
        },
        child: scaffold,
      );
    }
    if (widget.folderBackController != null || settings.bookGroupStyle != 2) {
      return scaffold;
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleFolderBack();
      },
      child: scaffold,
    );
  }

  PreferredSizeWidget _buildAppBar(BuildContext context, WidgetRef ref) {
    final state = ref.watch(bookshelfNotifierProvider);
    return LegadoAppBar(
      // [书架多选对齐参考版 2026-12-27] 编辑态退出钮=顶栏左侧导航位
      // （参考版 BookshelfTopBar navigationIcon：AppIcons.Close +
      // cancel_select「取消选择」）
      leading: state.isBatchMode
          ? _buildBatchExitButton(context, ref)
          : null,
      // [骨架对齐 2.0.260 | 台账 1-3] 分组 tab 行常驻于 sliver 头部
      // （含空态）；标准栏（加载/错误态）仅显示「书架」大标题
      title: Text(AppStrings.bookshelf),
      // [UI-fix 2.0.258] 选择模式下加载态/错误态顶栏同样切换为批量动作集
      actions: state.isBatchMode
          ? _buildBatchAppBarActions(context, ref)
          : _buildAppBarActions(context, ref),
      // [parity C3 B5] 与头部 sliver 同锁：书架顶栏裸图标（参考 03/03b）
      actionsStyle: TopBarButtonStyle.plain,
    );
  }

  /// [书架多选对齐参考版 2026-12-27] 选择模式顶栏动作集（对齐参考版
  /// `BookshelfScreen.kt` 610-681 行：顺序/图标/内容说明逐项对齐）：
  /// 搜索（参考版编辑态保留搜索钮）→ 全选(SelectAll/select_all) →
  /// 反选(Refresh/revert_selection) → 下载(Download/action_download) →
  /// 移入分组(Bookmarks/move_to_group) → 私密(Lock，仅已设密码时，
  /// private_mark_book/private_unmark_book) → 删除选中(Delete/delete_selected)。
  /// 退出编辑态为顶栏左侧导航钮（[_buildBatchExitButton]，参考版
  /// navigationIcon：AppIcons.Close + cancel_select「取消选择」）。
  /// 参考版下载/移入分组/删除在选中为空时点击无动作——钮常显，handler 内
  /// 兜底返回。tooltip 会暴露为 Android 无障碍 content-desc，保证
  /// uiautomator dump 可检索到 全选/反选/下载/移入分组/删除选中/取消选择。
  List<Widget> _buildBatchAppBarActions(BuildContext context, WidgetRef ref) {
    final state = ref.watch(bookshelfNotifierProvider);
    final privacy = ref.watch(privacyNotifierProvider);
    // [批9c] 对齐参考版 `BookshelfScreen.kt:646-669`：仅已设密码时显示锁图标；
    // 选中集合“没有任何私密书” → 本次设为私密，否则取消私密。
    final selectedBooks = state.books.where(
      (b) => state.selectedUrls.contains(b.bookUrl),
    );
    final targetPrivate = selectedBooks.every(
      (b) => !state.isBookPrivateContent(b),
    );
    return [
      _buildSearchActionButton(context, ref),
      IconButton(
        icon: const Icon(Icons.select_all),
        tooltip: AppStrings.selectAll,
        onPressed: () =>
            ref.read(bookshelfNotifierProvider.notifier).selectAll(),
      ),
      IconButton(
        icon: const Icon(Icons.refresh),
        tooltip: AppStrings.invertSelection,
        onPressed: () =>
            ref.read(bookshelfNotifierProvider.notifier).invertSelection(),
      ),
      IconButton(
        icon: const Icon(Icons.download),
        tooltip: AppStrings.actionDownload,
        onPressed: () => _confirmBatchDownload(context, ref),
      ),
      IconButton(
        icon: const Icon(Icons.bookmarks),
        tooltip: AppStrings.moveToGroupAction,
        onPressed: () => _showMoveGroupPicker(context, ref),
      ),
      if (privacy.hasPassword)
        IconButton(
          key: const ValueKey('bookshelf-batch-private'),
          icon: const Icon(Icons.lock),
          tooltip: targetPrivate
              ? AppStrings.markPrivateBook
              : AppStrings.unmarkPrivateBook,
          onPressed: () => _toggleSelectedPrivate(context, ref),
        ),
      IconButton(
        icon: const Icon(Icons.delete),
        tooltip: AppStrings.deleteSelectedTitle,
        onPressed: () => _confirmDeleteSelected(context, ref),
      ),
    ];
  }

  /// [书架多选对齐参考版 2026-12-27] 编辑态退出钮（顶栏左侧导航位）：
  /// 参考版 `BookshelfTopBar` navigationIcon = AppIcons.Close
  /// （= Icons.Default.Clear）+ contentDescription cancel_select「取消选择」
  Widget _buildBatchExitButton(BuildContext context, WidgetRef ref) {
    return IconButton(
      key: const ValueKey('bookshelf_batch_exit'),
      icon: const Icon(Icons.clear),
      tooltip: AppStrings.cancelSelect,
      onPressed: () =>
          ref.read(bookshelfNotifierProvider.notifier).toggleBatchMode(),
    );
  }

  /// [批9c] 批量设置选中书籍的私密标记（对齐参考版 SetBooksPrivate）
  ///
  /// 目标值 = 选中集合里没有任何私密书（混合选择时统一设为私密）。
  /// 成功 toast 用选中数（对齐参考版 `private_marked_books` 文案），失败
  /// 提示可读原因，不假装成功。
  Future<void> _toggleSelectedPrivate(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final state = ref.read(bookshelfNotifierProvider);
    final urls = state.selectedUrls.toList();
    if (urls.isEmpty) return;
    final targetPrivate = state.books
        .where((b) => state.selectedUrls.contains(b.bookUrl))
        .every((b) => !state.isBookPrivateContent(b));
    final messenger = ScaffoldMessenger.of(context);
    try {
      // [批9c 回修 P2-4] toast 用 Rust 实际更新行数，不用请求 URL 数
      final updated = await ref
          .read(bookshelfNotifierProvider.notifier)
          .setBooksPrivate(urls, targetPrivate);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(AppStrings.privateUpdated(updated))),
        );
    } catch (e) {
      // [书架多选对齐参考版] 失败文案对齐参考版 private_mark_failed
      // 「设置私密标记失败：%1$s」
      final reason = e is BridgeError ? e.message : '$e';
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(AppStrings.privateMarkFailed(reason))),
        );
    }
  }

  /// [批9c] 请求解锁私密分组（锁定页「验证并查看」）
  Future<void> _unlockGroup(
    BuildContext context,
    WidgetRef ref,
    BookGroup group,
  ) async {
    await showPrivacyUnlockDialog(
      context,
      ref,
      groupId: group.groupId,
      title: AppStrings.verifyToViewGroupNamed(group.groupName),
    );
  }

  /// [批9d] 生物快捷解锁私密分组（锁定页「使用生物识别」）
  ///
  /// 取消/失败留在锁定页并提示；成功后状态更新由 Provider 驱动重建。
  Future<void> _unlockGroupWithBiometric(
    BuildContext context,
    WidgetRef ref,
    BookGroup group,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final outcome = await ref
        .read(privacyNotifierProvider.notifier)
        .unlockWithBiometric(groupId: group.groupId);
    if (!context.mounted || outcome.isSuccess) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(outcome.userMessage)));
  }

  /// [UI-fix 2.0.258 → 书架多选对齐参考版 2026-12-27] 选择模式删除确认
  /// （对齐参考版 `DeleteBooksConfirmDialog`，BookshelfScreen.kt 1540-1573：
  /// title=delete_selected「删除选中」、text=bookshelf_selected_count「已选%d本」、
  /// 选中集合含本地/WebDAV 书时才显示「删除源文件」勾选（每次打开重置为
  /// 不勾选）、确认=delete「删除」/取消=cancel「取消」）。
  ///
  /// 提示对齐参考版：删除成功**无提示**（参考版 deleteBooks onSuccess 仅把
  /// 已删 URL 移出选中集、保持编辑态）；失败提示 delete_failed「删除失败
  /// \n原因」。
  ///
  /// 我方特有风险提示（参考版无对应，因其无此限制）：Rust 侧只删除应用
  /// 目录内的源文件，越界/不可访问的文件会被跳过并随 `DeleteBooksResult.
  /// warnings` 返回——删除成功但 warnings 非空时仍须用 SnackBar 展示，
  /// 让用户知道哪些文件没有被删除。
  Future<void> _confirmDeleteSelected(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final state = ref.read(bookshelfNotifierProvider);
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    // [审查 P1 误删防护] 只统计「当前可见 ∩ 已选」；隐藏项不删除并明确告知
    final visibleSelected = notifier.visibleSelectedUrls;
    final count = visibleSelected.length;
    if (count == 0) return;
    final hiddenCount = state.selectedUrls.length - count;
    // 仅当选中集合里存在本地书才提供「删除源文件」（对齐参考版 hasLocalBook）
    // [批35b P3-3] 用与 Rust `is_local_storage_book` 完全同构的判定：弹窗
    // 出现「删除源文件」的条件必须与 Rust 真正会尝试删文件的条件一致
    //（Rust 为真源，见 BookType.isLocalStorageBook）。
    final hasLocalBook = state.books.any(
      (b) =>
          visibleSelected.contains(b.bookUrl) && BookType.isLocalStorageBook(b),
    );
    var deleteOriginal = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(AppStrings.deleteSelectedTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                hiddenCount > 0
                    ? AppStrings.selectedCountWithHidden(count, hiddenCount)
                    : AppStrings.selectedCount(count),
              ),
              if (hasLocalBook)
                InkWell(
                  onTap: () =>
                      setDialogState(() => deleteOriginal = !deleteOriginal),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      children: [
                        Checkbox(
                          value: deleteOriginal,
                          onChanged: (v) =>
                              setDialogState(() => deleteOriginal = v ?? false),
                        ),
                        Text(AppStrings.deleteSourceFile),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(AppStrings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(AppStrings.delete),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      // [书架多选对齐参考版] 成功后无提示（参考版 deleteBooks onSuccess
      // 静默）；notifier 内保持编辑态并把已处理 URL 移出选中集。
      final result = await ref
          .read(bookshelfNotifierProvider.notifier)
          .deleteSelectedBooks(deleteOriginal: deleteOriginal);
      // 源文件删除被跳过/失败的警告必须让用户看到（我方限制：Rust 只删
      // 应用目录内的文件，越界文件跳过）；参考版无此提示因无此限制。
      if (result.warnings.isNotEmpty) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(result.warnings.join('\n'))));
      }
    } catch (e) {
      if (!context.mounted) return;
      // 失败提示对齐参考版 delete_failed「删除失败\n原因」；
      // BridgeError 未覆写 toString，必须取 message（否则提示 Instance of ...）
      final reason = e is BridgeError ? e.message : '$e';
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(AppStrings.batchDeleteFailed(reason))),
        );
    }
  }

  /// [书架多选对齐参考版 2026-12-27] 批量下载确认（对齐参考版
  /// `BookshelfScreen.kt` BatchDownloadConfirmDialog 1526-1538：
  /// title=`draw`「提醒」、text=`sure_cache_book`「是否确认开始缓存？」、
  /// 确认=android ok「确定」/取消=android cancel「取消」，确认后
  /// `downloadBooks(selectedBookUrls)`）。
  ///
  /// 结果提示对齐参考版 downloadBooks 1077-1094：N>0 →
  /// 「已加入缓存队列: N 本」，N=0 →「暂无任务」（no_download）。
  /// 下载后不退出选择模式、不清空选中（对齐参考版）。
  Future<void> _confirmBatchDownload(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    // 参考版：选中为空点击无动作
    if (notifier.visibleSelectedUrls.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppStrings.batchDownloadConfirmTitle),
        content: Text(AppStrings.batchDownloadConfirmText),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AppStrings.confirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final started = await notifier.downloadSelectedBooks();
    if (!mounted) return;
    _showSnack(
      started > 0
          ? AppStrings.batchDownloadQueued(started)
          : AppStrings.batchDownloadNoTask,
    );
  }

  /// [书架多选对齐参考版 2026-12-27] 移入分组（顶栏 Bookmarks 钮 →
  /// GroupSelectSheet 面板 `widgets/bookshelf/group_select_sheet.dart`：
  /// 位掩码多选分组 + 面板内新建/编辑分组，对齐参考版
  /// `BookInfoSheets.kt` GroupSelectSheet 109 起 + 调用点 1471-1481）。
  ///
  /// 确认后逐本 `setBookGroup(url, 掩码)`（替换语义，对齐参考版
  /// replaceGroup），成功**清空选中但保持选择模式且无提示**（对齐参考版
  /// onConfirm → MoveBooksToGroup + clearSelection；moveBooksToGroup 仅
  /// onError 提示「更新分组失败\n原因」）。
  Future<void> _showMoveGroupPicker(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    // 参考版：选中为空点击无动作
    if (notifier.visibleSelectedUrls.isEmpty) return;
    final mask = await showGroupSelectSheet(context, ref);
    if (mask == null || !mounted) return;
    try {
      await notifier.moveSelectedToGroup(mask);
    } catch (e) {
      if (!mounted) return;
      _showSnack(AppStrings.moveGroupFailed(errorMessage(e)));
    }
  }

  /// 分组 TabBar（对标原版 BookshelfFragment1：可滚动 TabLayout）
  ///
  /// [骨架对齐 2.0.260 | 台账 1-3] tab 行常驻：数据未就绪（groups 为空，
  /// 如加载失败）时回落单一「全部」tab（对标参考空态截图 03）；
  /// 选中态与切换经 [BookshelfNotifier.selectGroup] 持久化并真正过滤列表
  /// （[BookshelfStateGrouping.currentGroupBooks]）。
  ///
  /// [设置批6a-1] 可见分组 = `hideEmptyGroups` 过滤后的列表（「全部」
  /// 始终保留）；`shouldShowExpandButton` 在行尾追加组菜单按钮，切换时
  /// 映射回完整分组索引持久化。
  Widget _buildGroupTabBar(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
  ) {
    final groups = state.visibleGroups(hideEmpty: settings.hideEmptyGroups);
    final controller = _ensureTabController(groups.length);
    final selectedIndex = _visibleGroupIndex(state, groups);
    _syncTabControllerIndex(selectedIndex);
    final colorScheme = Theme.of(context).colorScheme;
    // [LAYOUT_MOTION_AUDIT L3] Tab 文案走 labelLargeEmphasized（M3 labelLarge + Medium 强调）
    final labelStyle = Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w500);
    // [parity C3 B1] 分组 tab 单组左对齐：根因——SliverAppBar.large 的 bottom 槽
    // 以「松约束」下发，M3 可滚动 TabBar 在松约束下收缩为内容宽度并被父级
    // 居中（单组「全部」时整行偏右，多组时首 tab 同样不贴左）。包一层
    // SizedBox(width: double.infinity) 把 TabBar 撑满 bottom 槽宽度后，
    // isScrollable + TabAlignment.start 才能真正把首 tab 钉在左缘。
    final tabBar = TabBar(
      controller: controller,
      isScrollable: true, // 原版 tabMode = MODE_SCROLLABLE
      tabAlignment: TabAlignment.start,
      // [parity fix 2.0.264 补修 | 台账 1-3] tab 行左缘 20dp：参考 03b 首
      // tab 墨迹 x≈59px@3x≈20dp（复审量测），此前 edgePadding 0 钉屏左缘
      // （实测 x≈2px）贴死；可滚动 TabBar 下 padding 仅作用于首尾两 tab
      // 边缘，故只加 left 不影响尾 tab
      padding: const EdgeInsets.only(left: 20),
      // [LAYOUT_MOTION_AUDIT L3] minTabWidth 0（Flutter 侧等价 labelPadding 置零）
      labelPadding: EdgeInsets.zero,
      // [LAYOUT_MOTION_AUDIT L3] 无分割线
      dividerColor: Colors.transparent,
      // [LAYOUT_MOTION_AUDIT L3] 无分割线
      dividerHeight: 0,
      // [LAYOUT_MOTION_AUDIT L3] 选中走 primary
      labelColor: colorScheme.primary,
      // [LAYOUT_MOTION_AUDIT L3] 未选中走 onSurfaceVariant
      unselectedLabelColor: colorScheme.onSurfaceVariant,
      // [LAYOUT_MOTION_AUDIT L3] labelLargeEmphasized
      labelStyle: labelStyle,
      // [LAYOUT_MOTION_AUDIT L3] labelLargeEmphasized
      unselectedLabelStyle: labelStyle,
      // [MD3 Batch 2] 前景走全局 tabBarTheme（onSurface/onSurfaceVariant +
      // primary 指示器），与 M3 AppBar surface 背景配对，不再硬编码白色
      // [骨架对齐 2.0.260] 选中 tab = primary 字色 + 短下划线（对齐参考 03b）
      tabs: groups.map((g) => Tab(text: g.groupName)).toList(),
    );
    final showMoreGroups = settings.shouldShowExpandButton && groups.length > 1;
    return SizedBox(
      width: double.infinity,
      child: Row(
        children: [
          Expanded(child: tabBar),
          if (showMoreGroups)
            IconButton(
              key: const ValueKey('bookshelf_group_menu_button'),
              icon: const Icon(Symbols.format_list_bulleted_rounded),
              tooltip: AppStrings.bookGroupMenu,
              onPressed: () => _showGroupMenu(context, ref, groups),
            ),
        ],
      ),
    );
  }

  /// 当前选中分组在可见列表中的索引（不可见时回退 0 = 全部）
  int _visibleGroupIndex(BookshelfState state, List<BookGroup> groups) {
    final selectedId = state.selectedGroup?.groupId;
    if (selectedId == null) return 0;
    final index = groups.indexWhere((g) => g.groupId == selectedId);
    return index < 0 ? 0 : index;
  }

  /// 分组选择菜单（style 1 顶部组菜单 / `shouldShowExpandButton` 行尾按钮
  /// / 文件夹组内容组菜单）
  ///
  /// [allowManage] 为 true 时在底部追加「管理分组」入口（设置批6a-2）。
  /// [enterContent] 为 true 时（文件夹根目录）选中分组后直接进入组内容。
  Future<void> _showGroupMenu(
    BuildContext context,
    WidgetRef ref,
    List<BookGroup> groups, {
    bool allowManage = false,
    bool enterContent = false,
  }) async {
    const manageAction = '__bookshelf_manage_groups__';
    final state = ref.read(bookshelfNotifierProvider);
    final settings = ref.read(bookshelfSettingsProvider);
    final privacy = ref.read(privacyNotifierProvider);
    // [审查 P3] 组菜单书籍数只在文件夹模式展示（style 0/1 菜单保持原样）
    final showCounts = settings.showBookCount && settings.bookGroupStyle == 2;
    final selectedId = state.selectedGroup?.groupId;
    final picked = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                AppStrings.selectGroup,
                style: Theme.of(sheetContext).textTheme.titleMedium,
              ),
            ),
            for (final group in groups)
              ListTile(
                key: ValueKey('bookshelf_group_menu_${group.groupId}'),
                title: Text(group.groupName),
                subtitle:
                    showCounts &&
                        !state.isGroupContentLocked(group.groupId, privacy)
                    ? Text(AppStrings.bookCount(state.bookCountOf(group)))
                    : null,
                trailing: group.groupId == selectedId
                    ? Icon(
                        Icons.check,
                        color: Theme.of(sheetContext).colorScheme.primary,
                      )
                    : null,
                onTap: () => Navigator.pop(sheetContext, group),
              ),
            if (allowManage) ...[
              const Divider(height: 1),
              ListTile(
                key: const ValueKey('bookshelf_group_manage_action'),
                leading: const Icon(Icons.settings_outlined),
                title: Text(AppStrings.manageGroups),
                onTap: () => Navigator.pop(sheetContext, manageAction),
              ),
            ],
          ],
        ),
      ),
    );
    if (picked == null) return;
    if (picked == manageAction) {
      if (!context.mounted) return;
      // [分组管理面板化 | 20261227] 对齐参考版：分组管理为底部弹出面板
      // （GroupManageSheet overlay，BookshelfScreen.kt:1429-1432），
      // 不再整页路由。
      showGroupManageSheet(context);
      return;
    }
    final group = picked as BookGroup;
    final index = state.groups.indexWhere((g) => g.groupId == group.groupId);
    if (index < 0) {
      // [审查 P2-2] groups 加载失败时展示层合成「全部」：菜单选择同样
      // 允许直接进入组内容（其书籍即全部书籍）。
      if (state.groups.isEmpty &&
          group.groupId == BookGroupId.all &&
          enterContent) {
        _enterFolderContent();
      }
      return;
    }
    await ref.read(bookshelfNotifierProvider.notifier).selectGroup(index);
    if (enterContent && mounted) {
      _enterFolderContent();
    }
  }

  /// 顶栏搜索按钮主动作（对齐参考版 `onSearchClick`）：
  /// 「搜索直达」开 → 全局搜索页；关 → 切换书架内过滤。
  void _onSearchButton(
    BuildContext context,
    WidgetRef ref, {
    required bool directToSearch,
  }) {
    if (directToSearch) {
      _openGlobalSearch(context);
    } else {
      _toggleShelfFilter(ref);
    }
  }

  /// 顶栏搜索按钮长按动作：与主动作相反（对齐参考版 `onSearchLongClick`）
  void _onSearchButtonLongPress(
    BuildContext context,
    WidgetRef ref, {
    required bool directToSearch,
  }) {
    if (directToSearch) {
      _toggleShelfFilter(ref);
    } else {
      _openGlobalSearch(context);
    }
  }

  /// 切换书架内过滤模式（参考版 `toggleBookshelfFilter`：进入/退出同一入口）
  void _toggleShelfFilter(WidgetRef ref) {
    if (ref.read(bookshelfNotifierProvider).isFilterMode) {
      _exitShelfFilter(ref);
    } else {
      _enterShelfFilter(ref);
    }
  }

  /// 进入书架内过滤（输入即筛当前分组）
  void _enterShelfFilter(WidgetRef ref) {
    final state = ref.read(bookshelfNotifierProvider);
    if (state.isFilterMode) {
      _filterFocusNode.requestFocus();
      return;
    }
    ref.read(bookshelfNotifierProvider.notifier).setFilterMode(true);
    _filterController.text = state.filterQuery;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _filterFocusNode.requestFocus();
    });
  }

  /// 退出书架内过滤并清空关键词
  void _exitShelfFilter(WidgetRef ref) {
    _filterController.clear();
    ref.read(bookshelfNotifierProvider.notifier).setFilterMode(false);
  }

  /// 打开全局搜索页；过滤关键词非空时作为初始搜索词带入
  /// （对齐参考版 `onNavigateToSearch(uiState.searchKey.trim())`）
  void _openGlobalSearch(BuildContext context) {
    Navigator.pushNamed(
      context,
      AppRoutes.search,
      arguments: ref.read(bookshelfNotifierProvider).filterQuery.trim(),
    );
  }

  /// 书架内过滤输入条（过滤模式激活时挂在头部下方）
  Widget _buildShelfFilterBar(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
  ) {
    final theme = Theme.of(context);
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: TextField(
        key: const ValueKey('bookshelf_filter_field'),
        controller: _filterController,
        focusNode: _filterFocusNode,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          hintText: AppStrings.searchShelfHint,
          prefixIcon: const Icon(Symbols.search_rounded, size: 20),
          suffixIcon: IconButton(
            key: const ValueKey('bookshelf_filter_clear'),
            tooltip: state.filterQuery.isEmpty
                ? AppStrings.exitSearch
                : AppStrings.clear,
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: () {
              if (state.filterQuery.isEmpty) {
                _exitShelfFilter(ref);
              } else {
                _filterController.clear();
                notifier.setFilterQuery('');
              }
            },
          ),
          filled: true,
          fillColor: theme.colorScheme.surfaceContainerHigh,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
        onChanged: notifier.setFilterQuery,
      ),
    );
  }

  /// [书架多选对齐参考版 2026-12-27] 搜索钮共用部件（正常态/编辑态顶栏都用）
  Widget _buildSearchActionButton(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(bookshelfSettingsProvider);
    final directToSearch = settings.bookshelfSearchActionDirectToSearch;
    // [搜索直达] 对齐参考版双语义：点击/长按按设置分流「全局搜索」与
    // 「书架内过滤」。长按由外层 GestureDetector 承接，Tooltip 设 manual
    // 避免其默认长按触发抢占手势（仍保留语义标签供无障碍/自动化读取）。
    return Tooltip(
      message: directToSearch
          ? AppStrings.search
          : AppStrings.searchInBookshelf,
      triggerMode: TooltipTriggerMode.manual,
      child: GestureDetector(
        onLongPress: () => _onSearchButtonLongPress(
          context,
          ref,
          directToSearch: directToSearch,
        ),
        child: IconButton(
          key: const ValueKey('bookshelf_search_button'),
          icon: const Icon(Symbols.search_rounded),
          onPressed: () =>
              _onSearchButton(context, ref, directToSearch: directToSearch),
        ),
      ),
    );
  }

  List<Widget> _buildAppBarActions(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(bookshelfSettingsProvider);
    return [
      // [设置批6a-1] 更新全部进行中的待更新数量（参考版 showWaitUpCount）
      if (settings.showWaitUpCount)
        ValueListenableBuilder<int>(
          valueListenable: _waitUpCount,
          builder: (context, count, _) {
            if (count <= 0) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Center(
                child: Text(
                  AppStrings.pendingUpdate(count),
                  key: const ValueKey('bookshelf_wait_up_count'),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
            );
          },
        ),
      // [UI-fix v2.0.175] 恢复搜索图标（原版 main_bookshelf.xml actionbar
      // 自带搜索项，红线对齐；Dynamic 搜索行双入口并存——用户报障找不到搜索）
      // [书架多选对齐参考版] 编辑态同样保留搜索钮（参考版 BookshelfTopBar
      // actions 恒含搜索，批量动作追加其后），抽为共用部件。
      _buildSearchActionButton(context, ref),
      // 原版 main_bookshelf.xml 无常驻视图切换按钮，网格/列表切换在溢出菜单「布局设置」
      // [parity C3 B2] 触发钮为裸 ⋮ 图标（对齐参考 03b 顶栏 ⋮ 位置，无圆底）；
      // 菜单本体由自绘「图标+分体圆角卡」页面承接（_showCardMenu），
      // 替换原 PopupMenuButton 下拉形态（台账 1-4①：参考每项带图标+分体圆角卡）
      IconButton(
        icon: const Icon(Symbols.more_vert_rounded),
        tooltip: AppStrings.moreActions,
        onPressed: () => _showCardMenu(context, ref),
      ),
    ];
  }

  // ===== [parity C3 B2] 自绘「图标+圆角卡」溢出菜单 =====
  //
  // [P2-31] 形态对齐参考版（RoundDropdownMenu 非 Miuix 分支：M3
  // DropdownMenu shape=medium / shadowElevation 4 / surfaceContainerLow）——
  // 由「全屏不透明白底 + 右侧竖板」改为「浮层」：
  // · 背景书架内容保持可见（route opaque=false）；
  // · 半透明 scrim（_kMenuScrimColor，alpha≈0.25）压暗整屏，点按关闭；
  // · 右侧一枚圆角 16 + 阴影浮卡（surfaceContainerLow）承载菜单项，
  //   高度受限可滚动；卡内 24dp 图标（onSurface）距左 15dp + 14sp 标签。
  // 首屏 11 项顺序/文案/功能项不动（台账 1-4），图标逐项对齐参考版
  // （见 _cardMenuItems [P2-31] 注），我方特有项保留（双基准原则）。

  List<_CardMenuItem> _cardMenuItems(WidgetRef ref) {
    final state = ref.read(bookshelfNotifierProvider);
    return [
      // [UI-parity 2.0.257] 首屏 11 项对齐参考版书架溢出菜单顺序
      // （远程书籍/添加本地/更新目录/布局设置/分组管理/添加网址/
      // 选择模式/书架管理/导出书单/导入书单/日志），使「导出书单/导入
      // 书单/日志」首屏可见（此前 14 项+4 分割线把三项挤到滚动区外，
      // 台账 1-4② 误判为功能缺失）
      // [parity C3 B3] 文案对齐参考版：「添加远程书籍」→「远程书籍」、
      // 「书架布局」→「布局设置」
      // [P2-31] 图标逐项对齐参考版 BookshelfScreen 溢出菜单
      // （Wifi/Save/Refresh/GridView/ViewCarousel/Link/Edit/Bookmarks/
      // UploadFile/CloudDownload/History → 映射 material_symbols rounded）
      _CardMenuItem('remote', AppStrings.remoteBooks, Symbols.wifi_rounded),
      _CardMenuItem('import', AppStrings.addLocalBook, Symbols.save_rounded),
      _CardMenuItem(
        'update_all',
        AppStrings.updateAll,
        Symbols.refresh_rounded,
      ),
      _CardMenuItem('layout', AppStrings.layoutSettings, Symbols.grid_view_rounded),
      _CardMenuItem('groups', AppStrings.groupManagement, Symbols.view_carousel_rounded),
      _CardMenuItem('add_url', AppStrings.addUrl, Symbols.link_rounded),
      _CardMenuItem('select_mode', AppStrings.selectionMode, Symbols.edit_rounded),
      _CardMenuItem(
        'manage',
        AppStrings.manageBookshelf,
        Symbols.bookmarks_rounded,
      ),
      _CardMenuItem(
        'export_list',
        AppStrings.exportBookList,
        Symbols.upload_file_rounded,
      ),
      _CardMenuItem(
        'import_list',
        AppStrings.importBookList,
        Symbols.cloud_download_rounded,
      ),
      _CardMenuItem('log', AppStrings.log, Symbols.history_rounded),
      // 我方特有项（双基准原则保留不删）：离线缓存（对应原版
      // menu_download 缓存/导出）+ 分组展示模式 + 书源管理
      _CardMenuItem('offline_cache', AppStrings.offlineCache, Symbols.wifi_off_rounded),
      // 分组模式三项：图标列用单选钮勾选态（对标原 _buildGroupModeItem 语义）
      _CardMenuItem(
        'group_none',
        AppStrings.groupByNoneLabel,
        _radioIcon(state.groupMode == GroupMode.none),
      ),
      _CardMenuItem(
        'group_source',
        AppStrings.groupBySourceLabel,
        _radioIcon(state.groupMode == GroupMode.bySource),
      ),
      _CardMenuItem(
        'group_group',
        AppStrings.groupByGroupLabel,
        _radioIcon(state.groupMode == GroupMode.byGroup),
      ),
      _CardMenuItem(
        'sources',
        AppStrings.sourceManagement,
        Symbols.database_rounded,
      ),
    ];
  }

  /// 打开自绘卡菜单页（全屏 route）；返回被点选 action 后统一分发
  Future<void> _showCardMenu(BuildContext context, WidgetRef ref) async {
    final action = await Navigator.push<String>(
      context,
      _CardMenuRoute(_buildCardMenuPage(context, ref)),
    );
    if (action == null || !context.mounted) return;
    _handleMenuAction(context, ref, action);
  }

  /// [P2-31] 菜单页：参考版浮层形态——
  /// 背景书架内容保持可见（route opaque=false），半透明 scrim 压暗整屏，
  /// 右侧一枚圆角阴影浮卡承载菜单项（对标参考 RoundDropdownMenu 非 Miuix
  /// 分支：M3 DropdownMenu shape=medium / shadowElevation 4 /
  /// surfaceContainerLow），点 scrim 关闭。11 项功能行为不变。
  Widget _buildCardMenuPage(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final items = _cardMenuItems(ref);
    final cardColor = colorScheme.surfaceContainerLow; // 浮卡（近白）
    final onSurface = colorScheme.onSurface;

    Widget buildCard(int index, _CardMenuItem item) {
      // 浮卡内条目：透明行（浮卡统一底色），段间以加宽间距分隔
      final isSectionBreak = _isSectionBreak(items, index);
      return Padding(
        padding: EdgeInsets.only(
          top: index == 0 ? 8 : (isSectionBreak ? 16 : 4),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => Navigator.pop(context, item.action),
          child: SizedBox(
            height: 48,
            child: Row(
              children: [
                // 图标列：距卡左 15dp、宽 24dp（量测 15..33dp）
                Padding(
                  padding: const EdgeInsets.only(left: 15),
                  child: Icon(item.icon, size: 24, color: onSurface),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    item.label,
                    style: TextStyle(
                      fontSize: 14,
                      color: onSurface,
                      fontWeight: FontWeight.w400,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Stack(
      children: [
        // [P2-31] 半透明 scrim：压暗后方书架（内容仍可见），点按关闭
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.pop(context),
            child: ColoredBox(
              // [P2-31] 稳定键值（widget 测试以同名字面量断言 scrim 存在；
              // 不导出命名常量，保证修复前测试亦可编译 → 干净红→绿）
              key: const ValueKey<String>('bookshelf_menu_scrim'),
              color: _kMenuScrimColor,
            ),
          ),
        ),
        // [P2-31] 右侧浮卡：圆角 16 + 阴影（对标参考 surfaceContainerLow
        // 卡 + shadowElevation 4），高度受限可滚动
        LayoutBuilder(
          builder: (context, constraints) {
            final maxCardHeight = constraints.maxHeight * 0.7;
            return Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 16),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxCardHeight),
                  // Material 提供浮卡底色 + 圆角 + 落影（elevation 4 对标
                  // 参考 shadowElevation 4），并为卡内 InkWell 提供 Material
                  // 祖先（ink 涟漪画布）
                  child: Material(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(16),
                    elevation: 4,
                    child: SizedBox(
                      width: 232,
                      child: ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 8,
                        ),
                        itemCount: items.length,
                        itemBuilder: (_, i) => buildCard(i, items[i]),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  /// 分组模式项的单选钮图标（checked=当前选中模式）
  static IconData _radioIcon(bool checked) => checked
      ? Symbols.radio_button_checked_rounded
      : Symbols.radio_button_unchecked_rounded;

  /// 原分割线位置（首屏 11 项后 / 分组模式三项后）→ 卡间 16dp 加宽
  /// （卡片分体形态下以间距替代 PopupMenuDivider）
  static bool _isSectionBreak(List<_CardMenuItem> items, int index) =>
      index == 12 || index == 16;

  Widget _buildBody(BuildContext context, WidgetRef ref) {
    final state = ref.watch(bookshelfNotifierProvider);
    final settings = ref.watch(bookshelfSettingsProvider);
    final privacy = ref.watch(privacyNotifierProvider);
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final isGridMode = settings.layoutModeFor(isLandscape: isLandscape) == 1;
    // [审查 P1-2] 手动排序依赖 SliverReorderableList；网格模式无重排入口，
    // 显式临时切换为列表并展示提示，避免「能选手动排序但无法拖动」。
    final manualGridFallback =
        settings.bookshelfSort == BookshelfSortMode.manual && isGridMode;
    final effectiveGridMode = isGridMode && !manualGridFallback;
    _syncFolderStateForStyle(settings);

    if (state.isLoading && state.books.isEmpty) {
      // [LAYOUT_PLAN P4] 首屏 Skeleton 接线：按当前布局模式渲染网格/列表骨架
      if (effectiveGridMode) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final metrics = _gridMetrics(
              context,
              settings: settings,
              books: state.books,
              viewportWidth: constraints.maxWidth,
              hasTagRow: false,
            );
            return GridView.builder(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: metrics.columns,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: metrics.aspectRatio,
              ),
              itemCount: math.max(6, metrics.columns * 2),
              itemBuilder: (_, _) => GridSkeletonItem(
                // 紧凑/仅封面样式不渲染底部书名骨架，避免窄 cell 溢出
                showText: settings.bookshelfGridLayout == 0,
              ),
            );
          },
        );
      }
      return ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: 8,
        itemBuilder: (_, _) => const ListSkeletonItem(),
      );
    }

    if (state.error != null && state.books.isEmpty) {
      return ErrorView(
        message: state.error!,
        onRetry: () => ref.read(bookshelfNotifierProvider.notifier).refresh(),
      );
    }

    // [设置批6a-2] 文件夹根目录：分组卡片（独立于组内容布局）
    // [搜索直达] 过滤态下退回平铺书列表（根目录分组卡片无法承载逐书过滤）
    if (settings.bookGroupStyle == 2 && _inFolderRoot && !state.isFilterMode) {
      return LayoutBuilder(
        builder: (layoutContext, layoutConstraints) => _buildFolderRoot(
          context,
          ref,
          state,
          settings,
          layoutConstraints.maxWidth,
        ),
      );
    }

    // 可见分组（隐藏空分组；「全部」始终保留）
    final visibleGroups = state.visibleGroups(
      hideEmpty: settings.hideEmptyGroups,
    );
    final selectedVisibleIndex = _visibleGroupIndex(state, visibleGroups);
    final effectiveGroup = visibleGroups[selectedVisibleIndex];
    // 选中组被「隐藏空分组」隐藏时，帧后回写「全部」保持数据源一致
    if (effectiveGroup.groupId != state.selectedGroup?.groupId &&
        _pendingVisibleGroupId != effectiveGroup.groupId) {
      _pendingVisibleGroupId = effectiveGroup.groupId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = ref.read(bookshelfNotifierProvider);
        final index = current.groups.indexWhere(
          (g) => g.groupId == effectiveGroup.groupId,
        );
        if (index >= 0) {
          ref.read(bookshelfNotifierProvider.notifier).selectGroup(index);
        }
        _pendingVisibleGroupId = null;
      });
    }
    final shelfBooks = state.filterBooks(
      sortBookshelfBooks(
        state.booksInGroup(effectiveGroup),
        sort: settings.bookshelfSort,
        sortOrder: settings.bookshelfSortOrder,
      ),
      // 过滤态先剔除私密未授权书：能搜到书名本身就是泄露
      exclude: (book) => state.isBookContentLocked(book, privacy),
    );
    // [批9c] 私密分组内容区整页锁定：组名与 Tab 保持可见，只替换内容
    // （对齐参考版 PrivateGroupLockedPage）；解锁后派生条件自动翻回。
    final groupLocked = state.isGroupContentLocked(
      effectiveGroup.groupId,
      privacy,
    );
    final isEmpty = shelfBooks.isEmpty && !state.isLoading && !groupLocked;
    // [审查 P3] 空态三分：真空白 / 无匹配 / 匹配项均为私密未授权
    final groupBooks = state.booksInGroup(effectiveGroup);
    final filterMatched = state.isFiltering
        ? groupBooks.where(state.matchesFilterQuery).toList()
        : const <Book>[];
    final filterMatchedLocked = filterMatched
        .where((book) => state.isBookContentLocked(book, privacy))
        .length;
    final emptyPrivacyOnly =
        state.isFiltering &&
        filterMatched.isNotEmpty &&
        filterMatchedLocked == filterMatched.length;
    final emptyNoMatch =
        state.isFiltering && filterMatched.isEmpty && groupBooks.isNotEmpty;
    final emptyTitle = emptyPrivacyOnly
        ? AppStrings.privateContentMasked
        : emptyNoMatch
        ? AppStrings.noMatchingBooks
        : AppStrings.emptyBookshelf;
    final emptyIcon = emptyPrivacyOnly
        ? Symbols.lock_rounded
        : emptyNoMatch
        ? Symbols.search_off_rounded
        : Symbols.library_books_rounded;
    // 文件夹组内容：顶部返回组根 + 组标题（无 TabBar）
    final folderGroup = settings.bookGroupStyle == 2 ? effectiveGroup : null;

    if (isEmpty) {
      // [骨架对齐 2.0.260 | 台账 1-3] 空态对齐参考 03 截图：大标题「书架」
      // + 分组 tab 行常驻，正文区居中颜文字彩蛋（kaomoji 模式为 2026-08-29
      // 用户授权彩蛋，点击换颜文字）
      return CustomScrollView(
        slivers: [
          _buildHeaderSliver(
            context,
            ref,
            state,
            settings,
            folderGroup: folderGroup,
          ),
          // [设置批6a-1] 分组样式 1 隐藏 TabBar：空分组/空书架也保留顶部
          // 组标题与组菜单，避免无法切换分组
          if (settings.bookGroupStyle == 1)
            _buildGroupStyleHeader(
              context,
              ref,
              settings,
              visibleGroups,
              effectiveGroup,
            ),
          // 过滤态空结果：输入条必须保留，否则用户无法修改/清除关键词
          if (state.isFilterMode)
            SliverToBoxAdapter(
              child: _buildShelfFilterBar(context, ref, state),
            ),
          SliverFillRemaining(
            hasScrollBody: false,
            child: state.isBatchMode
                // [UI-fix 2.0.258] 选择模式 + 空书架（对齐参考版 05 截图：
                // 空态上方仍呈现「已选0本 · 共0本」胶囊）
                ? Column(
                    children: [
                      _buildBatchSummaryCard(context, ref),
                      Expanded(
                        child: EmptyState(
                          icon: Symbols.library_books_rounded,
                          title: AppStrings.emptyBookshelf,
                          kaomoji: true,
                        ),
                      ),
                    ],
                  )
                // [骨架对齐 2.0.260 | 台账 1-3] 溢出防护：剩余区高度不足
                // （展开 LargeTitle≈152 + tab 行 56 后，矮视口仅剩 ~90px）时
                // 颜文字列（自然高 ~106px）会 RenderFlex overflow。经
                // FittedBox(scaleDown) 包裹 UnconstrainedBox(仅宽度受限)：
                // 内容按自然高度布局后整体等比缩放居中，正常视口比例 1.0
                // （像素不变），矮视口优雅降级不溢出
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: UnconstrainedBox(
                      constrainedAxis: Axis.horizontal,
                      child: EmptyState(
                        icon: emptyIcon,
                        title: emptyTitle,
                        kaomoji: !emptyPrivacyOnly && !emptyNoMatch,
                      ),
                    ),
                  ),
          ),
        ],
      );
    }

    return CustomRefreshIndicator(
      onRefresh: () => ref.read(bookshelfNotifierProvider.notifier).refresh(),
      // [设置批6a-1] LayoutBuilder 取视口实际宽度：网格/多列列表按
      // 列数与封面宽动态计算 cell aspect
      child: LayoutBuilder(
        builder: (layoutContext, layoutConstraints) {
          final viewportWidth = layoutConstraints.maxWidth;
          final slivers = <Widget>[
            // [骨架对齐 2.0.260 | 台账 1-3] 头部 = 可折叠大标题「书架」 +
            // 分组 tab 行（bottom）；style 1 改为顶部组标题 + 组菜单；
            // style 2 组内容显示返回钮 + 组名 + 组菜单。
            _buildHeaderSliver(
              context,
              ref,
              state,
              settings,
              folderGroup: folderGroup,
            ),
            if (settings.bookGroupStyle == 1)
              _buildGroupStyleHeader(
                context,
                ref,
                settings,
                visibleGroups,
                effectiveGroup,
              ),
            // 书架内过滤输入条（私密分组锁定态不显示，避免过滤空结果误导）
            if (state.isFilterMode && !groupLocked)
              SliverToBoxAdapter(
                child: _buildShelfFilterBar(context, ref, state),
              ),
            // [批9c] 私密分组：只锁内容区，头部/Tab/相邻分组仍可交互；
            // 批量摘要与底部工具条一并隐藏（避免通过“已选 N 本 / 共 M 本”
            // 或批量操作泄露组内规模）。
            if (groupLocked)
              SliverFillRemaining(
                hasScrollBody: false,
                child: PrivateLockedPage(
                  title: AppStrings.privateGroup,
                  description: privacyLockedDescription(
                    privacy,
                    fallback: AppStrings.verifyToViewGroup,
                  ),
                  actionText: privacyLockedActionText(
                    privacy,
                    fallback: AppStrings.verifyAndView,
                  ),
                  onAction: () => _unlockGroup(context, ref, effectiveGroup),
                  onBiometric: privacy.biometricUsable
                      ? () => _unlockGroupWithBiometric(
                          context,
                          ref,
                          effectiveGroup,
                        )
                      : null,
                ),
              )
            else ...[
              // [书架多选对齐参考版 2026-12-27] 批量摘要卡对齐参考版
              // BookshelfEditStickySummary：吸顶卡（滚过标题带后 pinned
              // 钉在列表顶部），内容=关闭钮 +「已选N本 · 共M本」。
              // 参考版编辑态无底部工具条——全部动作在顶栏（见
              // _buildBatchAppBarActions），底栏已移除。
              if (state.isBatchMode)
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _BatchSummaryHeaderDelegate(
                    height: 56,
                    child: _buildBatchSummaryCard(context, ref),
                  ),
                ),
              if (manualGridFallback)
                SliverToBoxAdapter(child: _buildManualSortListNotice(context)),
              // 分组模式：渲染分组头 + 分组内容
              if (state.groupMode != GroupMode.none)
                ..._buildGroupedSlivers(
                  context,
                  ref,
                  state,
                  settings,
                  shelfBooks,
                  viewportWidth,
                )
              else if (effectiveGridMode)
                _buildGridSliver(
                  context,
                  ref,
                  state,
                  settings,
                  shelfBooks,
                  viewportWidth,
                )
              else if (settings.bookshelfSort == BookshelfSortMode.manual &&
                  !state.isFilterMode)
                // [审查 P2] 过滤态禁用拖拽：过滤子集只含部分书籍，按子集
                // 写 order=0..k-1 会与未显示书排序冲突；退回普通列表。
                _buildReorderableSliver(
                  context,
                  ref,
                  state,
                  settings,
                  shelfBooks,
                )
              else
                _buildListSliver(
                  context,
                  ref,
                  state,
                  settings,
                  shelfBooks,
                  viewportWidth,
                ),
            ],
          ];
          final scrollView = CustomScrollView(
            controller: _scrollController,
            slivers: slivers,
          );
          // [设置批6a-1] 快速滚动条（复用 Md3FastScroller，默认关）
          if (!settings.showBookshelfFastScroller) return scrollView;
          return Md3FastScroller(
            controller: _scrollController,
            child: scrollView,
          );
        },
      ),
    );
  }

  /// 上次「选中组被隐藏」的帧后回写目标（避免每帧重复调度）
  int? _pendingVisibleGroupId;

  /// [骨架对齐 2.0.260 | 台账 1-3] 头部 sliver：可折叠 LargeTitle「书架」
  /// + 常驻分组 tab 行（bottom，style 0）。空态/内容态共用。
  ///
  /// [设置批6a-1] 分组样式 1 隐藏 TabBar（顶部组标题 + 组菜单替代），
  /// 展开高度同步减去 TabBar 56dp。
  /// [设置批6a-2] 文件夹根目录无 TabBar；组内容顶部显示返回钮 + 组名 +
  /// 书籍数 + 组菜单（切换/管理）。
  Widget _buildHeaderSliver(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings, {
    BookGroup? folderGroup,
  }) {
    final showTabs = settings.bookGroupStyle == 0;
    final visibleGroups = state.visibleGroups(
      hideEmpty: settings.hideEmptyGroups,
    );
    final Widget title;
    if (folderGroup == null) {
      title = Text(AppStrings.bookshelf);
    } else {
      final privacy = ref.watch(privacyNotifierProvider);
      final groupBooks = state.booksInGroup(folderGroup);
      // [审查 P3] 过滤态标题计数用过滤后可见数量（与列表/删除口径一致）
      final count = state.isFilterMode
          ? state
                .filterBooks(
                  groupBooks,
                  exclude: (book) => state.isBookContentLocked(book, privacy),
                )
                .length
          : groupBooks.length;
      // [批9c] 私密分组锁定态不展示书籍数（规模也是信息）
      final groupLocked = state.isGroupContentLocked(
        folderGroup.groupId,
        privacy,
      );
      title = Row(
        children: [
          Flexible(
            child: Text(
              folderGroup.groupName,
              key: const ValueKey('bookshelf_folder_group_title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (settings.showBookCount && !groupLocked) ...[
            const SizedBox(width: 8),
            Text(
              AppStrings.bookCount(count),
              key: const ValueKey('bookshelf_folder_group_count'),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      );
    }
    return LegadoTabRootHeaderSliver(
      large: true,
      // [骨架对齐 2.0.260 | 台账 1-3] 大标题 28sp：参考 03b 截图量测字高
      // 79px（480dpi 下 ≈28sp，与首页 2.0.259 大标题先例一致）
      largeTitleFontSize: 28,
      // [骨架对齐 2.0.260 | 台账 1-3] 展开态 164dp = 顶行 64 + 标题区 44 +
      // TabBar 56（对齐参考 03b 量测 188dp - 状态栏 24）；无 TabBar 时
      // 收敛为 108dp（64 + 44），保持同一标题带节距。
      expandedHeight: showTabs ? 164 : 108,
      title: title,
      // [书架多选对齐参考版 2026-12-27] 编辑态 leading 位=「取消选择」退出钮
      // （参考版 BookshelfTopBar navigationIcon 语义，优先于文件夹返回钮）；
      // 非编辑态维持文件夹模式返回组根。
      // [设置批6a-2] 组内容顶部返回组根（桌面/iOS 普通返回入口）
      // [审查 P3] 过滤态下该箭头实际先退出过滤：图标/提示/行为一并明确
      leading: state.isBatchMode
          ? _buildBatchExitButton(context, ref)
          : folderGroup == null
          ? null
          : IconButton(
              key: const ValueKey('bookshelf_folder_back'),
              icon: Icon(
                state.isFilterMode
                    ? Symbols.search_off_rounded
                    : Icons.arrow_back_rounded,
              ),
              tooltip: state.isFilterMode
                  ? AppStrings.exitSearch
                  : AppStrings.backToGroups,
              onPressed: state.isFilterMode
                  ? () => _exitShelfFilter(ref)
                  : _exitFolderToRoot,
            ),
      // [UI-fix 2.0.258] 选择模式顶栏切换为批量动作集（全选/反选/删除/取消）
      actions: state.isBatchMode
          ? _buildBatchAppBarActions(context, ref)
          : [
              if (folderGroup != null)
                IconButton(
                  key: const ValueKey('bookshelf_folder_group_menu'),
                  icon: const Icon(Symbols.format_list_bulleted_rounded),
                  tooltip: AppStrings.bookGroupMenu,
                  onPressed: () => _showGroupMenu(
                    context,
                    ref,
                    visibleGroups,
                    allowManage: true,
                  ),
                ),
              ..._buildAppBarActions(context, ref),
            ],
      // 分组 tab 行（TabBar 默认高 kToolbarHeight，Tab 高度 40dp）
      bottom: showTabs
          ? PreferredSize(
              preferredSize: const Size.fromHeight(kToolbarHeight),
              child: _buildGroupTabBar(context, ref, state, settings),
            )
          : null,
      // [parity C3 B5] 书架顶栏钮按参考锁裸图标（03/03b 顶栏 🔍/⋮ 无
      // 圆底；选择模式 05 批量钮同为裸图标），不随全局 topBarButtonStyle
      // 档位（全局档位仍作用于搜索等圆底屏）
      actionsStyle: TopBarButtonStyle.plain,
    );
  }

  // ===== [设置批6a-2] 文件夹根目录 =====

  /// 文件夹根目录：头部（无 TabBar）+ 分组卡片（网格/列表按横竖布局）
  Widget _buildFolderRoot(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    double viewportWidth,
  ) {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final groups = state.visibleGroups(hideEmpty: settings.hideEmptyGroups);
    final isGrid = settings.folderLayoutModeFor(isLandscape: isLandscape) == 1;
    final listStyle = settings.bookshelfGroupListStyle;

    final slivers = <Widget>[
      _buildHeaderSliver(context, ref, state, settings),
      if (isGrid)
        _buildFolderGridSliver(
          context,
          ref,
          state,
          settings,
          groups,
          viewportWidth,
        )
      else if (listStyle == 2)
        _buildFolderHorizontalSliver(
          context,
          ref,
          state,
          settings,
          groups,
          viewportWidth,
        )
      else
        _buildFolderListSliver(
          context,
          ref,
          state,
          settings,
          groups,
          viewportWidth,
        ),
      const SliverToBoxAdapter(child: SizedBox(height: 8)),
    ];
    final scrollView = CustomScrollView(
      controller: _folderScrollController,
      slivers: slivers,
    );
    final withFastScroller = settings.showBookshelfFastScroller
        ? Md3FastScroller(
            controller: _folderScrollController,
            child: scrollView,
          )
        : scrollView;
    return CustomRefreshIndicator(
      onRefresh: () => ref.read(bookshelfNotifierProvider.notifier).refresh(),
      child: withFastScroller,
    );
  }

  /// 组卡片预览书籍：固定按最近阅读倒序取前 N 本
  ///
  /// [审查 P2-4] 预览顺序不跟随书架排序（否则「最近阅读」文案在按书名
  /// 排序时失真）；与参考版 groupPreviews 的最近阅读口径一致。
  /// 懒计算：仅在卡片实际构建时排序，避免根目录一次性排序全部组。
  List<Book> _folderPreviewBooks(
    BookshelfState state,
    BookGroup group,
    int limit,
  ) => sortBookshelfBooks(
    state.booksInGroup(group),
    sort: BookshelfSortMode.readTime,
    sortOrder: BookshelfSortOrder.descending,
  ).take(limit).toList();

  /// 文件夹根网格（列数 1–15，封面 2×2 拼图 + 组名）
  Widget _buildFolderGridSliver(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    List<BookGroup> groups,
    double viewportWidth,
  ) {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final columns = settings
        .folderGridColumnsFor(isLandscape: isLandscape)
        .clamp(1, 15);
    const padding = 8.0;
    const spacing = 8.0;
    final availableWidth = math.max(0.0, viewportWidth - padding * 2);
    final cellWidth = math.max(
      1.0,
      (availableWidth - spacing * (columns - 1)) / columns,
    );
    final coverWidth = math.min(
      settings.bookshelfGridCoverWidth.toDouble(),
      cellWidth,
    );
    final coverHeight = coverWidth * 7 / 5;
    // [审查 P3] 网格样式 2（仅封面）不渲染组名标题区
    final titleHeight = settings.bookshelfGridLayout == 2
        ? 0.0
        : BookGridItem.titleAreaHeightFor(
            context,
            maxLines: settings.bookshelfTitleMaxLines,
            smallFont: settings.bookshelfTitleSmallFont,
          );
    final cardHeight = coverHeight + titleHeight;
    final aspectRatio = cellWidth / math.max(1.0, cardHeight);
    final privacy = ref.watch(privacyNotifierProvider);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: aspectRatio,
        ),
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          final locked = state.isGroupContentLocked(group.groupId, privacy);
          return Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: coverWidth,
              height: cardHeight,
              child: FolderGroupGridCard(
                group: group,
                locked: locked,
                // [批9c] 私密分组在文件夹根不露出预览封面与书籍数
                previews: locked
                    ? const <Book>[]
                    : _folderPreviewBooks(state, group, 4),
                bookCount: state.bookCountOf(group),
                settings: settings,
                coverWidth: coverWidth,
                coverShadow:
                    settings.bookshelfCoverShadow ||
                    coverSettingsListenable.value.showShadow,
                onTap: () => _enterFolderGroup(group),
                onLongPress: () => _showGroupMenu(
                  context,
                  ref,
                  groups,
                  allowManage: true,
                  enterContent: true,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 文件夹根列表样式 0 分组 / 1 紧凑列表（列数 1–5）
  Widget _buildFolderListSliver(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    List<BookGroup> groups,
    double viewportWidth,
  ) {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final columns = settings
        .folderListColumnsFor(isLandscape: isLandscape)
        .clamp(1, 5);
    final coverShadow =
        settings.bookshelfCoverShadow ||
        coverSettingsListenable.value.showShadow;
    final privacy = ref.watch(privacyNotifierProvider);
    if (columns <= 1) {
      return SliverList.builder(
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          final locked = state.isGroupContentLocked(group.groupId, privacy);
          return FolderGroupListCard(
            group: group,
            locked: locked,
            previews: locked
                ? const <Book>[]
                : _folderPreviewBooks(state, group, 4),
            bookCount: state.bookCountOf(group),
            settings: settings,
            coverShadow: coverShadow,
            onTap: () => _enterFolderGroup(group),
            onLongPress: () => _showGroupMenu(
              context,
              ref,
              groups,
              allowManage: true,
              enterContent: true,
            ),
          );
        },
      );
    }
    const padding = 8.0;
    const spacing = 8.0;
    final availableWidth = math.max(0.0, viewportWidth - padding * 2);
    final cellWidth = math.max(
      1.0,
      (availableWidth - spacing * (columns - 1)) / columns,
    );
    // [设备验收 P2] 极窄列（4–5 列/格宽 <100dp）Row 无法容纳组名：改竖向
    // 紧凑卡（封面在上、组名/计数在下），并按竖向高度重算格高。
    final vertical = columns >= 4 || cellWidth < 100;
    final coverWidth = vertical
        ? math.min(
            settings.bookshelfListCoverWidth.toDouble(),
            math.max(1.0, cellWidth - 4),
          )
        : math.min(
            settings.bookshelfListCoverWidth.toDouble(),
            cellWidth * 0.42,
          );
    final coverHeight = coverWidth * 7 / 5;
    final scaler = MediaQuery.textScalerOf(context);
    final double cardHeight;
    if (vertical) {
      final nameHeight = scaler.scale(13) * 1.25;
      final countHeight = settings.showBookCount
          ? scaler.scale(11) * 1.25 + 1
          : 0.0;
      // 上下 4×2 内边距 + 封面/文字间距 3 + 计数上间距 1 + 余量 4
      cardHeight = 8 + 3 + 4 + coverHeight + nameHeight + countHeight;
    } else {
      final titleHeight = scaler.scale(16) * 1.25 + 4;
      final countHeight = settings.showBookCount
          ? scaler.scale(12) * 1.25 + 2
          : 0.0;
      final contentHeight = titleHeight + countHeight + 12;
      cardHeight = math.max(coverHeight + 12, contentHeight);
    }
    final aspectRatio = cellWidth / math.max(1.0, cardHeight);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: aspectRatio,
        ),
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          final locked = state.isGroupContentLocked(group.groupId, privacy);
          return FolderGroupListCard(
            group: group,
            locked: locked,
            previews: locked
                ? const <Book>[]
                : _folderPreviewBooks(state, group, 4),
            bookCount: state.bookCountOf(group),
            settings: settings,
            maxCoverWidth: coverWidth,
            dense: true,
            vertical: vertical,
            coverShadow: coverShadow,
            onTap: () => _enterFolderGroup(group),
            onLongPress: () => _showGroupMenu(
              context,
              ref,
              groups,
              allowManage: true,
              enterContent: true,
            ),
          );
        },
      ),
    );
  }

  /// 文件夹根列表样式 2：横排封面（列数 1–5，封面数量 1–10）
  Widget _buildFolderHorizontalSliver(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    List<BookGroup> groups,
    double viewportWidth,
  ) {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final columns = settings
        .folderListColumnsFor(isLandscape: isLandscape)
        .clamp(1, 5);
    const padding = 8.0;
    const spacing = 8.0;
    final availableWidth = math.max(0.0, viewportWidth - padding * 2);
    final cellWidth = math.max(
      1.0,
      (availableWidth - spacing * (columns - 1)) / columns,
    );
    // [审查 P2] 3 列以上/窄格（<150dp）隐藏箭头；书籍数在卡片内无条件
    // Flexible 省略，保证 280–320dp 宽 2 列也不横向溢出。
    final dense = columns > 2 || cellWidth < 150;
    final coverCount = settings.bookshelfGroupCoverCount.clamp(1, 10);
    final privacy = ref.watch(privacyNotifierProvider);
    Widget buildCard(BookGroup group) {
      final locked = state.isGroupContentLocked(group.groupId, privacy);
      return FolderGroupHorizontalCard(
        group: group,
        locked: locked,
        previews: locked
            ? const <Book>[]
            : _folderPreviewBooks(state, group, coverCount),
        bookCount: state.bookCountOf(group),
        settings: settings,
        dense: dense,
        onTap: () => _enterFolderGroup(group),
        onLongPress: () => _showGroupMenu(
          context,
          ref,
          groups,
          allowManage: true,
          enterContent: true,
        ),
        onBookTap: (book) => _onBookTap(context, ref, state, book),
      );
    }

    if (columns <= 1) {
      return SliverList.builder(
        itemCount: groups.length,
        itemBuilder: (context, index) => buildCard(groups[index]),
      );
    }
    final slotSpacing = 4.0;
    final innerWidth = math.max(1.0, cellWidth - 8);
    final slotWidth = math.max(
      1.0,
      (innerWidth - slotSpacing * (coverCount - 1)) / coverCount,
    );
    final slotHeight = slotWidth * 7 / 5;
    final scaler = MediaQuery.textScalerOf(context);
    // [审查 P1-1] 按实际文本行高（1.4）估算 header，并给卡片高度留余量；
    // 旧 1.25 + 无余量在 400dp/2 列即少算 2.3px。
    final headerHeight = scaler.scale(15) * 1.4 + 8;
    final cardHeight = 16 + headerHeight + slotHeight + 6;
    final aspectRatio = cellWidth / math.max(1.0, cardHeight);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: aspectRatio,
        ),
        itemCount: groups.length,
        itemBuilder: (context, index) => buildCard(groups[index]),
      ),
    );
  }

  /// 手动排序 + 网格布局：显式提示已临时切换为列表（审查 P1-2）
  Widget _buildManualSortListNotice(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('bookshelf_manual_sort_notice'),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: cs.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.drag_indicator_rounded,
            size: 20,
            color: cs.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              AppStrings.sortNeedsListLayout,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: cs.onSecondaryContainer),
            ),
          ),
          TextButton(
            onPressed: () => showBookshelfConfigSheet(
              context,
              viewportWidth: _lastViewportWidth,
            ),
            child: Text(AppStrings.layoutSettings),
          ),
        ],
      ),
    );
  }

  /// 分组样式 1：顶部组标题 + 组菜单（可横向 chip/下拉；此处用组菜单）
  Widget _buildGroupStyleHeader(
    BuildContext context,
    WidgetRef ref,
    BookshelfSettings settings,
    List<BookGroup> visibleGroups,
    BookGroup current,
  ) {
    final theme = Theme.of(context);
    final count = visibleGroups.length;
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
        child: Row(
          children: [
            Expanded(
              child: Text(
                current.groupName,
                key: const ValueKey('bookshelf_group_style_title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (count > 1)
              IconButton(
                key: const ValueKey('bookshelf_group_style_menu'),
                icon: const Icon(Symbols.format_list_bulleted_rounded),
                tooltip: AppStrings.bookGroupMenu,
                onPressed: () => _showGroupMenu(context, ref, visibleGroups),
              ),
          ],
        ),
      ),
    );
  }

  /// 网格布局度量（列数 / 单格宽高比 / 封面宽 / 单格高）
  ///
  /// [设置批6a-1] 对齐参考版 `BookshelfScreen.kt:1372-1400`：
  /// - 列数按横竖屏各一套（默认竖屏 3 / 横屏 7）；
  /// - 内容左右边距 8、列间距 8（参考 `adaptiveContentPaddingBookshelf`
  ///   与 `Arrangement.spacedBy(8.dp)`）；
  /// - 封面宽取 `min(bookshelfGridCoverWidth, cellWidth)`（默认 120），
  ///   宽屏下封面固定宽居中，窄屏下铺满列宽；
  /// - 单格高 = 封面高（按当前封面比例）+ 书名区 + 标签行。
  ({int columns, double aspectRatio, double coverWidth, double cellHeight})
  _gridMetrics(
    BuildContext context, {
    required BookshelfSettings settings,
    required List<Book> books,
    required double viewportWidth,
    required bool hasTagRow,
  }) {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final columns = math.max(
      1,
      settings.gridColumnsFor(isLandscape: isLandscape),
    );
    const padding = 8.0;
    const spacing = 8.0;
    final availableWidth = math.max(0.0, viewportWidth - padding * 2);
    final cellWidth = math.max(
      1.0,
      (availableWidth - spacing * (columns - 1)) / columns,
    );
    final coverWidth = math.min(
      settings.bookshelfGridCoverWidth.toDouble(),
      cellWidth,
    );
    final coverRatio = _shelfCoverRatio(books);
    final coverHeight = coverWidth / (coverRatio <= 0 ? (5 / 7) : coverRatio);
    final titleHeight = settings.bookshelfGridLayout == 0
        ? BookGridItem.titleAreaHeightFor(
            context,
            maxLines: settings.bookshelfTitleMaxLines,
            smallFont: settings.bookshelfTitleSmallFont,
          )
        : 0.0;
    final tagHeight = hasTagRow
        ? BookDisplayTagsRow.heightFor(
            context,
            compact: true,
            minHeight: BookGridItem.tagRowHeight,
          )
        : 0.0;
    final cellHeight = coverHeight + titleHeight + tagHeight;
    return (
      columns: columns,
      aspectRatio: cellWidth / math.max(1.0, cellHeight),
      coverWidth: coverWidth,
      cellHeight: cellHeight,
    );
  }

  Widget _buildGridSliver(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    List<Book> books,
    double viewportWidth,
  ) {
    // [设置批6a-1] 标签行按「当前网格内是否有任一本书带标签」预留高度：
    // 无标签时不改变既有 cell 比例（封面 5:7 不被挤压）
    final hasTagRow =
        settings.bookshelfShowTag &&
        settings.bookshelfGridLayout != 2 &&
        books.any(
          (b) => state
              .displayTagsOf(b, showTag: settings.bookshelfShowTag)
              .isNotEmpty,
        );
    final metrics = _gridMetrics(
      context,
      settings: settings,
      books: books,
      viewportWidth: viewportWidth,
      hasTagRow: hasTagRow,
    );
    return SliverPadding(
      // 参考版内容边距 8 + 列间距 8（BookshelfScreen.kt:1400-1410）
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: metrics.columns,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: metrics.aspectRatio,
        ),
        itemCount: books.length,
        itemBuilder: (context, index) {
          final book = books[index];
          return Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: metrics.coverWidth,
              height: metrics.cellHeight,
              child: _buildGridItem(
                context,
                ref,
                state,
                settings,
                book,
                state.displayTagsOf(book, showTag: settings.bookshelfShowTag),
                hasTagRow,
              ),
            ),
          );
        },
      ),
    );
  }

  /// 书架网格封面宽高比（批39：限制比例开 = 固定 5:7；关 = 首个已解析
  /// 原图比例）
  ///
  /// [批39 审查回修] 骨架与正式网格共用本方法，避免两处各写一份口径
  /// 漂移（骨架首屏 → 内容行高跳变）。
  double _shelfCoverRatio(Iterable<Book> books) {
    if (uiSettingsListenable.value.restrictCoverRatio) return 5 / 7;
    return CoverAspectRatio.representativeRatio(
      books.map((b) => b.customCoverUrl ?? b.coverUrl),
    );
  }

  /// 拖拽排序列表（仅「手动排序」模式调用；其它模式走普通 SliverList）
  Widget _buildReorderableSliver(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    List<Book> shelfBooks,
  ) {
    final descending =
        settings.bookshelfSortOrder == BookshelfSortOrder.descending;
    return SliverReorderableList(
      itemCount: shelfBooks.length,
      // `onReorderItem` 的 newIndex 已按移除项调整，直接作为最终插入索引
      onReorderItem: (oldIndex, newIndex) async {
        final reordered = List<Book>.from(shelfBooks);
        final book = reordered.removeAt(oldIndex);
        reordered.insert(newIndex, book);
        await ref
            .read(bookshelfNotifierProvider.notifier)
            .saveBookOrder(reordered, descending: descending);
      },
      itemBuilder: (context, index) {
        final book = shelfBooks[index];
        // [UI_SYNC_REFACTOR T3] 批量模式点击 = 切换选中
        final batch = ref.watch(
          bookshelfNotifierProvider.select((s) => s.isBatchMode),
        );
        final Widget child;
        if (batch) {
          final selected = ref.watch(
            bookshelfNotifierProvider.select(
              (s) => s.selectedUrls.contains(book.bookUrl),
            ),
          );
          child = _buildBatchListItem(
            context,
            ref,
            state,
            settings,
            book,
            selected,
          );
        } else {
          child = BookListItem(
            book: book,
            settings: settings,
            tags: state.displayTagsOf(book, showTag: settings.bookshelfShowTag),
            typeLabel: _bookTypeLabel(settings, book),
            locked: _isBookLocked(ref, state, book),
            onTap: () => _onBookTap(context, ref, state, book),
            // [审查 P1-2] 手动排序时长按用于拖拽，不再打开书籍信息；
            // 信息入口仍可通过点击封面进入详情页后长按/菜单访问。
            onLongPress: null,
          );
        }
        // SDK 要求调用方为每个 item 包 ReorderableDelayedDragStartListener
        // 并提供 key；否则拖拽手势永远不会触发 onReorderItem。
        return ReorderableDelayedDragStartListener(
          key: ValueKey(book.bookUrl),
          index: index,
          enabled: !batch,
          child: child,
        );
      },
    );
  }

  Widget _buildGridItem(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    Book book,
    List<String> tags,
    bool reserveTagRow,
  ) {
    // [UI_SYNC_REFACTOR T3] 批量模式点击 = 切换选中
    final batch = ref.watch(
      bookshelfNotifierProvider.select((s) => s.isBatchMode),
    );
    if (batch) {
      return _buildBatchGridItem(
        context,
        ref,
        state,
        settings,
        book,
        tags,
        reserveTagRow,
      );
    }
    // 稳定 ValueKey（bookUrl）避免数据变化时整网格重建；RepaintBoundary 隔离重绘区域
    final locked = _isBookLocked(ref, state, book);
    final item = BookGridItem(
      key: ValueKey(book.bookUrl),
      title: book.name,
      author: book.author,
      coverUrl: book.customCoverUrl ?? book.coverUrl,
      sourceOrigin: book.origin,
      tags: tags,
      reserveTagRow: reserveTagRow,
      gridStyle: settings.bookshelfGridLayout,
      titleSmallFont: settings.bookshelfTitleSmallFont,
      titleCenter: settings.bookshelfTitleCenter,
      titleMaxLines: settings.bookshelfTitleMaxLines,
      coverShadow: settings.bookshelfCoverShadow,
      unreadNum: settings.showUnread ? unreadChapterNum(book) : 0,
      showNewBadge:
          settings.showUnread &&
          settings.showUnreadNew &&
          book.lastCheckCount > 0,
      typeLabel: _bookTypeLabel(settings, book),
      cardColor: settings.cardColorFor(
        isDark: Theme.of(context).brightness == Brightness.dark,
      ),
      // Hero 封面过渡（书架↔详情，key=book url）
      // [LAYOUT_MOTION_AUDIT M1] tag 统一 book-cover:（HapeLee 同义键）
      heroTag: 'book-cover:${book.bookUrl}',
      locked: locked,
      onTap: () => _onBookTap(context, ref, state, book),
      // 封面长按：打开书籍信息页（对齐安卓原版；未读/进度可达入口）
      onCoverLongPress: () => _openBookInfo(context, book),
      // 书名区长按：与封面一致直达书籍信息（对齐原版 U1）
      onInfoLongPress: () => _openBookInfo(context, book),
    );
    return RepaintBoundary(child: item);
  }

  /// 书籍类型标签（仅 `showTip` 开启；取值顺序对齐参考 BookItem.kt:655）
  String? _bookTypeLabel(BookshelfSettings settings, Book book) {
    if (!settings.showTip) return null;
    if ((book.bookType & BookType.audio) != 0) return AppStrings.bookTypeAudio;
    if ((book.bookType & BookType.image) != 0) return AppStrings.bookTypeManga;
    if ((book.bookType & BookType.webFile) != 0) return AppStrings.bookTypeFile;
    if (BookType.isLocalBook(book)) return AppStrings.bookTypeLocal;
    return AppStrings.bookTypeNovel;
  }

  /// 列表展示（1 列走自然高度 SliverList；2–5 列走 SliverGrid）
  Widget _buildListSliver(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    List<Book> books,
    double viewportWidth,
  ) {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final configuredColumns = math.max(
      1,
      settings.listColumnsFor(isLandscape: isLandscape),
    );
    // [审查 P1-1] 入口按最小可读 cell 宽（150dp）夹取实际列数：
    // 360/400dp 屏配置 3–5 列会收敛为 2 列，避免未读角标/摘要行横向溢出。
    final columns = math.min(
      configuredColumns,
      BookshelfSettings.maxReadableListColumns(viewportWidth),
    );
    if (columns <= 1) {
      return SliverList.builder(
        itemCount: books.length,
        itemBuilder: (context, index) {
          final book = books[index];
          final batch = ref.watch(
            bookshelfNotifierProvider.select((s) => s.isBatchMode),
          );
          if (batch) {
            final selected = ref.watch(
              bookshelfNotifierProvider.select(
                (s) => s.selectedUrls.contains(book.bookUrl),
              ),
            );
            return _buildBatchListItem(
              context,
              ref,
              state,
              settings,
              book,
              selected,
            );
          }
          return BookListItem(
            key: ValueKey(book.bookUrl),
            book: book,
            settings: settings,
            tags: state.displayTagsOf(book, showTag: settings.bookshelfShowTag),
            typeLabel: _bookTypeLabel(settings, book),
            locked: _isBookLocked(ref, state, book),
            onTap: () => _onBookTap(context, ref, state, book),
            onLongPress: () => _openBookInfo(context, book),
          );
        },
      );
    }
    return _buildMultiColumnListSliver(
      context,
      ref,
      state,
      settings,
      books,
      viewportWidth,
      columns,
    );
  }

  /// 多列列表（设置批6a-1：列表列数 1–5，SliverGrid 承载列表行）
  ///
  /// Flutter `SliverGrid` 需要固定 childAspectRatio，故按当前设置估算
  /// 「封面高 / 标题行 / 简介行」的最大行高；多列时封面宽度按列宽 45%
  /// 限制（参考版 Row 布局在窄列下等价表现）并限制简介最多 3 行，
  /// 避免固定格高裁切。
  Widget _buildMultiColumnListSliver(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    List<Book> books,
    double viewportWidth,
    int columns,
  ) {
    const padding = 8.0;
    const spacing = 8.0;
    final availableWidth = math.max(0.0, viewportWidth - padding * 2);
    final cellWidth = math.max(
      1.0,
      (availableWidth - spacing * (columns - 1)) / columns,
    );
    final coverWidth = math.min(
      settings.bookshelfListCoverWidth.toDouble(),
      cellWidth * 0.42,
    );
    final coverHeight = BookListItem.coverHeightFor(coverWidth);
    final scaler = MediaQuery.textScalerOf(context);
    final compact = settings.bookshelfLayoutCompact;
    final showMore = settings.showBookIntro && !compact;
    final hasTags =
        !compact &&
        settings.showBookIntro &&
        settings.bookshelfShowTag &&
        books.any(
          (b) => state
              .displayTagsOf(b, showTag: settings.bookshelfShowTag)
              .isNotEmpty,
        );
    final introLines = settings.bookshelfIntroMaxLines == 0
        ? 3
        : math.min(settings.bookshelfIntroMaxLines, 3);
    final titleHeight =
        scaler.scale(16) * 1.25 * settings.bookshelfTitleMaxLines + 4;
    final authorHeight = math.max(17.0, scaler.scale(13) * 1.3);
    final descHeight =
        (!compact && books.any((b) => (b.durChapterTitle ?? '').isNotEmpty))
        ? authorHeight
        : 0.0;
    final tagsHeight = hasTags
        ? BookDisplayTagsRow.heightFor(context, minHeight: 20)
        : 0.0;
    final introHeight = showMore && settings.bookshelfShowIntro
        ? scaler.scale(12) * 1.35 * introLines + 4
        : 0.0;
    final latestHeight =
        showMore &&
            settings.bookshelfShowLatestChapter &&
            books.any((b) => (b.latestChapterTitle ?? '').isNotEmpty)
        ? authorHeight
        : 0.0;
    final progressHeight = books.any((b) => bookReadProgress(b) != null)
        ? 6.0
        : 0.0;
    // 内容列高 + 行上下 12×2 内边距 + 0.5 分隔线 + 文字行高安全余量
    // （固定格高无法按真实排版回流；实测 1.3 倍字号下 Text 行距比估算
    // 多约 11dp，按 textScaler 补 14dp 余量，1.6 倍字号同样不裁切）
    final contentHeight =
        titleHeight +
        authorHeight +
        descHeight +
        tagsHeight +
        introHeight +
        latestHeight +
        progressHeight +
        24 +
        0.5 +
        scaler.scale(14);
    final cellHeight = math.max(coverHeight + 24 + 0.5, contentHeight);
    final aspectRatio = cellWidth / math.max(1.0, cellHeight);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: aspectRatio,
        ),
        itemCount: books.length,
        itemBuilder: (context, index) {
          final book = books[index];
          final batch = ref.watch(
            bookshelfNotifierProvider.select((s) => s.isBatchMode),
          );
          if (batch) {
            final selected = ref.watch(
              bookshelfNotifierProvider.select(
                (s) => s.selectedUrls.contains(book.bookUrl),
              ),
            );
            return _buildBatchListItem(
              context,
              ref,
              state,
              settings,
              book,
              selected,
              maxCoverWidth: coverWidth,
            );
          }
          return BookListItem(
            key: ValueKey(book.bookUrl),
            book: book,
            settings: settings,
            tags: state.displayTagsOf(book, showTag: settings.bookshelfShowTag),
            typeLabel: _bookTypeLabel(settings, book),
            maxCoverWidth: coverWidth,
            introMaxLinesOverride: introLines,
            locked: _isBookLocked(ref, state, book),
            onTap: () => _onBookTap(context, ref, state, book),
            onLongPress: () => _openBookInfo(context, book),
          );
        },
      ),
    );
  }

  // ===== 操作 =====

  /// [批9c] 书籍此刻是否处于脱敏态
  bool _isBookLocked(WidgetRef ref, BookshelfState state, Book book) =>
      state.isBookContentLocked(book, ref.watch(privacyNotifierProvider));

  /// [批9c] 点击书籍：锁定态先请求解锁，成功后再走既有 openBook 分流；
  /// 取消则停在原地（长按入口仍直达详情页，由详情页自己的锁定态兜底）。
  Future<void> _onBookTap(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    Book book,
  ) async {
    if (!_isBookLocked(ref, state, book)) {
      await _openBook(context, ref, book);
      return;
    }
    final unlocked = await showPrivacyUnlockDialog(
      context,
      ref,
      bookUrl: book.bookUrl,
      title: AppStrings.verifyAndOpen,
    );
    if (!unlocked || !context.mounted) return;
    await _openBook(context, ref, book);
  }

  /// 对标原版 startActivityForBook：未读进书详页 + 立即自动开读（A4 对齐 B）；
  /// 已读按 BookType 分流到 video / audio / reader-comic / reader
  /// （勿固定文本阅读器）。— Reasonix + UI
  ///
  /// [P2-5] 重入保护：开书流程在 push 前有异步等待（见
  /// [_openingBookUrls]），同一本书的重复点击在此直接忽略。
  Future<void> _openBook(BuildContext context, WidgetRef ref, Book book) async {
    final key = book.bookUrl;
    if (!_openingBookUrls.add(key)) return;
    try {
      await _openBookImpl(context, ref, book);
    } finally {
      _openingBookUrls.remove(key);
    }
  }

  Future<void> _openBookImpl(
    BuildContext context,
    WidgetRef ref,
    Book book,
  ) async {
    if (book.durChapterIndex <= 0 && book.durChapterPos <= 0) {
      // [A4 对齐 B | 2026-09-21 裁决] 未读书单击 = 详情页 + 立即自动开读
      // （等价重构版 BookInfoPage(openReaderImmediately: true)）：详情页
      // 目录就绪即自动开读（未读书取首章）；目录不可用则停留详情页，仍可
      // 经「阅读」FAB 手动开读。长按入口走 _openBookInfo（同为右栏详情，
      // 只是不自动开读）。
      // [设置批2b-2c] 列表-详情：宽屏进右栏（左书架保持），窄屏/off root
      // 全屏；左列表选择替换旧右栏栈（replace）。await 至弹回书架（先关
      // 阅读器再关详情页）后单本定向刷新：未读链路返回时同步新进度。
      await pushMainDetailNamed(
        context,
        AppRoutes.bookInfo,
        arguments: BookInfoArgs(book: book, openReaderImmediately: true),
        replace: true,
        source: MainTab.bookshelf,
      );
      if (!context.mounted) return;
      await _refreshBookOnReturn(context, ref, book);
      return;
    }
    var typeBits = BookOpenUtils.typeBitsOf(book);
    // 书源媒体类型 / 视频启发式优先于抽图提升 — Reasonix + UI
    if (BookOpenUtils.isOnlineBook(book)) {
      try {
        final api = ref.read(bookApiProvider);
        final sources = await api.getBookSources();
        // 去掉尾斜杠，避免 `https://ukuzy.com/` 与 origin 失配 — Reasonix + UI
        String norm(String u) => u.trim().replaceAll(RegExp(r'/+$'), '');
        final o = norm(book.origin);
        for (final s in sources) {
          if (norm(s.bookSourceUrl) == o || s.bookSourceUrl == book.origin) {
            typeBits = BookOpenUtils.resolveTypeBits(typeBits, s);
            break;
          }
        }
      } catch (e) {
        // P3-7：书源查询失败不再静默——沿用书籍已有类型位打开，并轻提示
        debugPrint('[Bookshelf] 开书书源匹配失败，按已有类型位继续：$e');
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text(AppStrings.sourceInfoLoadFailed)),
          );
        }
      }
    }
    if (!context.mounted) return;
    final bookToOpen = typeBits != 0 ? book.copyWith(bookType: typeBits) : book;
    // 批9a 项4：分流前刷新漫画浏览开关镜像（showMangaUi=false 时在线
    // 图片书回落文本阅读器）
    await BookOpenUtils.refreshShowMangaUi();
    if (!context.mounted) return;
    final route = BookOpenUtils.routeForTypeBits(
      typeBits,
      isLocalBook: BookType.isLocalBook(book),
    );
    // [设置批2b-2c 复核] 左列表选择已读书 A→B：阅读器是 standalone root
    // 页，先把旧右栏详情清空（关闭阅读器后回到空右栏）；await 期间切 Tab
    // 则放弃本次打开。
    if (!isMainDetailSourceCurrent(context, MainTab.bookshelf)) return;
    clearMainDetailPane(context);
    // 阅读器/漫画/音频/视频属 standalone，固定 root 全屏（书架本身在 root
    // PageView 内，此写法与原行为等价，仅显式化）。
    final rootNavigator = Navigator.of(context, rootNavigator: true);
    if (BookOpenUtils.needsReaderNotifier(route)) {
      ref.read(readerNotifierProvider.notifier).openBook(bookToOpen);
      await rootNavigator.pushNamed(route);
    } else {
      await rootNavigator.pushNamed(
        route,
        arguments: BookOpenUtils.argumentsForRoute(route, bookToOpen),
      );
    }
    // [队列⑫ P3 | 2026-09-22] 弹回书架后单本定向刷新（进度同步）
    if (!context.mounted) return;
    await _refreshBookOnReturn(context, ref, book);
  }

  /// [队列⑫ P3 | 2026-09-22] 从阅读器/详情页返回书架：单本定向刷新
  ///
  /// 上方 `await Navigator.pushNamed` 在该路由被弹回（回到书架）时才返回，
  /// 此刻重拉该书最新进度写回内存（BookshelfNotifier.refreshBook），
  /// 「刚读完的书」进度行/进度条随返回同步。不做整页重建、不新增 UI；
  /// 书若在阅读期间被移除，notifier 内部回退全量 refresh 保持一致。
  Future<void> _refreshBookOnReturn(
    BuildContext context,
    WidgetRef ref,
    Book book,
  ) async {
    if (!context.mounted) return;
    await ref
        .read(bookshelfNotifierProvider.notifier)
        .refreshBook(book.bookUrl);
  }

  /// 长按封面/书名直接打开书籍信息页（对齐安卓原版行为）
  ///
  /// [设置批2b-2c] 与单击同一列表-详情入口：宽屏进右栏（替换旧栈），
  /// 窄屏 root 全屏。
  void _openBookInfo(BuildContext context, Book book) {
    pushMainDetailNamed(
      context,
      AppRoutes.bookInfo,
      arguments: book,
      replace: true,
      source: MainTab.bookshelf,
    );
  }

  /// 选择本地书籍文件并导入书架
  Future<void> _addLocalBook(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    final errorColor = Theme.of(context).colorScheme.error;

    // [iOS 视角F C2] file_picker 8.x 的 iOS 端对 FileType.custom 逐个把扩展名
    // 解析为 UTI（UTTypeCreatePreferredIdentifierForTag）：解析不到（mobi/umd
    // 未在 iOS 注册）的扩展名被静默跳过（仅 [Skipping type] 日志）→ 选择器
    // 实际只剩 epub/txt/pdf 可选，而 Rust 内核支持 MOBI 解析——收窄扩展名
    // 列表会让 iOS 丢失 Android 已有的 mobi 导入能力。故 iOS 回落
    // FileType.any（全部文件可选，不可导入的格式由下方失败 SnackBar 显式
    // 报告）；Android 保持 custom 列表过滤（列表内容见下方注释）。
    // 注意：file_picker 8.3.7 Dart 侧在 type != custom 且 allowedExtensions
    // 非空时抛 ArgumentError，any 分支不得传列表。
    //
    // [cbz P1-1 | 2026-10-03] Android 白名单与导入页 import_screen.dart 的
    // _supportedFormats **同序同集合**（epub/txt/mobi/azw3/azw/pdf/umd/cbz，
    // 两处需同步维护，互指注释）：
    // · cbz 为「整本导入」格式（Rust 按 LOCAL|image 图片漫画包处理，
    //   不解压），缺失则该格式在 Android file_picker（FileType.custom）
    //   经 MimeTypeMap 过滤后被 DocumentsUI 置灰、无法选择（P1-1 回归，
    //   真机验证：本机 MimeTypeMap 将 .cbz 映射为 application/x-cbz）；
    // · zip/rar/7z 为压缩包格式，走导入页解压导入链路（_archiveFormats），
    //   不属于整本导入白名单。
    final result = Platform.isIOS
        ? await FilePicker.platform.pickFiles(
            type: FileType.any,
            allowMultiple: true,
          )
        : await FilePicker.platform.pickFiles(
            type: FileType.custom,
            allowedExtensions: const [
              'epub',
              'txt',
              'mobi',
              'azw3',
              'azw',
              'pdf',
              'umd',
              'cbz',
            ],
            allowMultiple: true,
          );
    if (result == null || result.files.isEmpty) return;

    var successCount = 0;
    final failures = <String>[];
    // 失败原因显式化（体检 §三.13）：rust 侧对不支持的 MOBI 变体返回明确文案
    // （如「不支持 LZMA 压缩格式」「该 MOBI 文件已加密」），须透传给用户；
    // 详情最多展示 3 条，避免 SnackBar 溢出
    final failureDetails = <String>[];
    for (final file in result.files) {
      final path = file.path;
      if (path == null) {
        failures.add(file.name);
        continue;
      }
      // [iOS 视角F C1] iOS file_picker Import 模式把文件「移动」到 tmp；
      // 此处拷入持久 Documents/books/ 并改存「相对 Documents 可迁移标识」，
      // 避免 tmp 清理 / 重签名（容器 UUID 变化）后本地书失效（读侧以当前
      // 容器路径重建）。非 iOS 平台保持原绝对路径不变（兼容存量）。
      String toImport = path;
      if (Platform.isIOS) {
        try {
          toImport = await LocalBookStore.store(path);
        } catch (e) {
          failures.add(file.name);
          if (failureDetails.length < 3) {
            failureDetails.add(
              AppStrings.localBookPersistFailed(file.name, errorMessage(e)),
            );
          }
          continue;
        }
      }
      try {
        await notifier.importLocalBook(toImport);
        successCount++;
      } catch (e) {
        failures.add(file.name);
        if (failureDetails.length < 3) {
          final msg = e is BridgeError ? e.message : '$e';
          failureDetails.add('${file.name}：$msg');
        }
      }
    }

    // 刷新书架，确保与后端数据一致
    await notifier.refresh();

    final messages = <String>[];
    if (successCount > 0) messages.add(AppStrings.importedBooks(successCount));
    if (failures.isNotEmpty) {
      final detail = failureDetails.join('；');
      final more = failures.length > failureDetails.length
          ? AppStrings.failureCountSuffix(failures.length)
          : '';
      messages.add(AppStrings.importFailed(detail, more));
    }
    // [iOS 视角F C2] UI 提示：any 选择器下选到不可导入的扩展名时，
    // 显式说明「显示全部文件、仅电子书格式可导入」，避免静默困惑
    if (Platform.isIOS) {
      // 与上方 Android 白名单及 import_screen.dart::_supportedFormats
      // 同集合（azw3/azw 为 KF8 MOBI、cbz 为整本导入漫画包，均可导入）
      const importable = {
        'epub',
        'txt',
        'mobi',
        'azw3',
        'azw',
        'pdf',
        'umd',
        'cbz',
      };
      final pickedExts = result.files
          .map((f) => f.name.split('.').last.toLowerCase())
          .where((e) => e.isNotEmpty)
          .toSet();
      if (pickedExts.difference(importable).isNotEmpty) {
        messages.add(AppStrings.localFilePickerHint);
      }
    }
    if (messages.isEmpty) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(messages.join('；')),
        backgroundColor: successCount == 0 ? errorColor : null,
      ),
    );
  }

  // ===== 分组展示 =====

  /// 构建分组 slivers：每组一个头部 + 网格/列表
  ///
  /// [设置批6a-1] 入参为当前分组按设置排序后的书籍；组内再各自排序
  /// （分组模式与排序正交），网格/列表与主列表共用同一套布局设置。
  List<Widget> _buildGroupedSlivers(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    List<Book> books,
    double viewportWidth,
  ) {
    final groups = state.groupedBooksOf(books);
    // 手动排序在分组展示下无重排入口，统一走列表（网格模式主列表已提示）
    final isGridMode =
        settings.bookshelfSort != BookshelfSortMode.manual &&
        settings.layoutModeFor(
              isLandscape:
                  MediaQuery.orientationOf(context) == Orientation.landscape,
            ) ==
            1;
    final slivers = <Widget>[];
    for (final entry in groups.entries) {
      // 入参 books 已按设置排序；分组保持插入顺序，组内无需重复排序
      // （审查 P2：删除每组重复 pinyin 排序）。
      final sorted = entry.value;
      // 分组头
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 16,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  entry.key,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 8),
                Text(
                  '${sorted.length}',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      // 分组内容
      if (isGridMode) {
        slivers.add(
          _buildGridSliver(
            context,
            ref,
            state,
            settings,
            sorted,
            viewportWidth,
          ),
        );
      } else {
        slivers.add(
          _buildListSliver(
            context,
            ref,
            state,
            settings,
            sorted,
            viewportWidth,
          ),
        );
      }
    }
    return slivers;
  }

  void _handleMenuAction(BuildContext context, WidgetRef ref, String action) {
    switch (action) {
      case 'update_all':
        // [UI-fix v2.0.2 | 2026-08-06] 更新目录接通真实 refreshToc FFI（对标原版 updateBook 逐本刷新） — Qoder
        _updateAllBooks();
      case 'import':
        // 原版添加本地：直接选择本地书籍文件导入
        _addLocalBook(context, ref);
      case 'remote':
        Navigator.pushNamed(context, AppRoutes.remoteBooks);
      case 'add_url':
        // [UI-fix v2.0.2 | 2026-08-06] 添加网址接通 WebBook 入库链路（对标原版 addBookByUrl） — Qoder
        _showAddByUrlDialog();
      case 'select_mode':
        // [审查 P2-1] 文件夹根目录没有书籍勾选语义：先进入组内容再开启
        // 选择模式，避免「全选/删除」作用于隐形的 currentGroupBooks。
        final settings = ref.read(bookshelfSettingsProvider);
        if (settings.bookGroupStyle == 2 && _inFolderRoot) {
          _enterFolderContent();
        }
        ref.read(bookshelfNotifierProvider.notifier).toggleBatchMode();
        break;
      case 'manage':
        // 进入书架管理页（对标原版 BookshelfManageActivity）
        Navigator.pushNamed(context, AppRoutes.bookshelfManage);
      case 'offline_cache':
        // [UI-fix v2.0.17 | 2026-08-11] 离线缓存页（对齐原版书架菜单
        // menu_download → CacheActivity：书籍列表/缓存进度/下载控制/单本导出）
        // — Reasonix
        Navigator.pushNamed(context, AppRoutes.offlineCache);
      case 'groups':
        // [分组管理面板化 | 20261227] 打开底部面板（原整页路由已删除）
        showGroupManageSheet(context);
      case 'layout':
        // [设置批6a-1] 布局设置升级为完整配置 Sheet（分组/排序/布局/
        // 角标/其他五段，对齐参考版 BookshelfConfigSheet）
        showBookshelfConfigSheet(context, viewportWidth: _lastViewportWidth);
      case 'group_none':
        ref
            .read(bookshelfNotifierProvider.notifier)
            .setGroupMode(GroupMode.none);
      case 'group_source':
        ref
            .read(bookshelfNotifierProvider.notifier)
            .setGroupMode(GroupMode.bySource);
      case 'group_group':
        ref
            .read(bookshelfNotifierProvider.notifier)
            .setGroupMode(GroupMode.byGroup);
      case 'export_list':
        // [UI-fix v2.0.2 | 2026-08-06] 导出书单对齐 Kotlin exportBookshelf（JSON 数组文件） — Qoder
        _exportBookshelf();
      case 'import_list':
        // [UI-fix v2.0.2 | 2026-08-06] 导入书单对齐 Kotlin importBookshelf（url/json/文件） — Qoder
        _showImportBookshelfDialog();
      case 'log':
        // [UI-fix v2.0.1 | 2026-08-06] 日志菜单接通 AppLogScreen（对标原版 menu_log → AppLogDialog） — Qoder
        Navigator.pushNamed(context, AppRoutes.appLog);
      case 'sources':
        Navigator.pushNamed(context, AppRoutes.sources);
    }
  }

  /// 导出书单（批16e：接入统一导出目标 Sheet）
  ///
  /// 对齐原版 `BaseBookshelfFragment.kt:223-229`（menu_export_bookshelf →
  /// `exportBookshelf` → HandleFileContract.EXPORT）：内容为 JSON 数组
  /// `[{name,author,intro}]`（2 空格缩进，intro 取显示简介），文件名
  /// `bookshelf.json`、`application/json`。
  ///
  /// [批16e 回修 | P3-3] 简介回退对齐 Kotlin `Book.getDisplayIntro()`：
  /// `customIntro.isNullOrEmpty()` 时回退 `intro`，空串不再覆盖原始简介。
  Future<void> _exportBookshelf() async {
    final books = ref.read(bookshelfNotifierProvider).books;
    if (books.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppStrings.emptyBookshelfNoExport)));
      return;
    }
    final data = books
        .map(
          (b) => {
            'name': b.name,
            'author': b.author,
            'intro': _displayIntro(b),
          },
        )
        .toList();
    final json = const JsonEncoder.withIndent('  ').convert(data);
    final result = await showExportFileSheet(
      context,
      content: json,
      fileName: 'bookshelf.json',
      subject: AppStrings.exportBookList,
    );
    if (!mounted || result == null) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(result.message)));
  }

  /// 显示简介（对齐 Kotlin `Book.getDisplayIntro()`）：
  /// `customIntro` 为 null 或空串时回退 `intro`。
  String _displayIntro(Book book) {
    final custom = book.customIntro;
    if (custom == null || custom.isEmpty) return book.intro ?? '';
    return custom;
  }

  // ===== [UI-fix v2.0.2 | 2026-08-06] 更新目录 / 添加网址 / 导入书单 — Qoder =====

  /// 更新全部书籍目录（对标 Kotlin updateAllBooks：仅刷新允许更新的非本地书）
  Future<void> _updateAllBooks() async {
    final api = ref.read(bookApiProvider);
    final settings = ref.read(bookshelfSettingsProvider);
    final books = sortBookshelfBooks(
      ref.read(bookshelfNotifierProvider).books,
      sort: settings.bookshelfSort,
      sortOrder: settings.bookshelfSortOrder,
    );
    var targets = books.where(BookType.canUpdateToc).toList();
    if (targets.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppStrings.noBooksToUpdate)));
      return;
    }
    // [设置批6a-1] 更新数量限制（0 = 不限制；超出部分截断并提示）
    final totalTargets = targets.length;
    final limit = settings.bookshelfRefreshingLimit;
    final truncated = limit > 0 && targets.length > limit;
    if (truncated) {
      targets = targets.take(limit).toList();
    }
    final progress = ValueNotifier<String>(AppStrings.preparing);
    if (mounted) _waitUpCount.value = targets.length;
    // [2.0.521 增量审查意见 1] 经控制柄展示：用户返回键关闭对话框后，
    // updateProgress 不再写 notifier（它随对话框退场释放），任务收尾也
    // 不再 pop（会误关当前页面）。时序契约详见 BatchProgressDialogController。
    final progressDialog = BatchProgressDialogController.show(
      context,
      progress: progress,
    );
    var ok = 0;
    for (var i = 0; i < targets.length; i++) {
      final book = targets[i];
      progressDialog.updateProgress(
        AppStrings.updatingProgress(i + 1, targets.length, book.name),
      );
      // 含当前这本在内的待更新数量（对齐参考版队列计数口径）
      if (mounted) _waitUpCount.value = targets.length - i;
      try {
        await api.refreshToc(book.bookUrl, book.origin);
        ok++;
      } catch (e) {
        debugPrint('更新目录失败《${book.name}》: $e');
      }
      if (!mounted) break;
    }
    if (mounted) _waitUpCount.value = 0;
    if (!mounted) return;
    // [2.0.521 增量审查意见 2] 对话框已被用户关闭（返回键）时不再 pop——
    // pop 会误关当前页面；完成提示照常展示
    if (!progressDialog.dismissed) Navigator.pop(context);
    ref.read(bookshelfNotifierProvider.notifier).refresh();
    final skipped = totalTargets - targets.length;
    final limitNote = truncated
        ? AppStrings.tocUpdateLimit(limit, skipped)
        : '';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          AppStrings.tocUpdateDone(ok, targets.length, limitNote),
        ),
      ),
    );
  }

  /// 添加网址对话框（对标 Kotlin showAddBookByUrlAlert，扩展书名字段作裸书兑底）
  ///
  /// [2.0.521 实机验收 3.7 附带修复] 对话框提取为自持 StatefulWidget
  /// （[_AddByUrlDialog]，照 auto_task_screen `_BookUpdateTaskDialog` /
  /// source_screen `_TextPromptDialog` 模式）：controller 在 State 内创建、
  /// dispose 中随子树卸载统一释放，确认回传值而非 controller。旧写法在
  /// Navigator.pop 后立即 dispose，退场动画期间 TextField 仍挂载，子树
  /// 重建触发「TextEditingController was used after being disposed」断言并
  /// 引发元素树异常（实机 debug 构建 '_dependents.isEmpty' 崩溃，验收报告
  /// 3.7 附带发现；同款崩溃 Task #54 已在 auto_task_screen 按此模式修复）。
  Future<void> _showAddByUrlDialog() async {
    final confirmed = await showDialog<_AddByUrlDialogResult>(
      context: context,
      builder: (_) => const _AddByUrlDialog(),
    );
    if (confirmed == null || confirmed.urls.isEmpty || !mounted) return;
    await _addBooksByUrl(confirmed.urls, confirmed.fallbackName);
  }

  /// 按 URL 逐本添加（对标 Kotlin BookshelfViewModel.addBookByUrl：
  /// bookUrlPattern 正则/域名匹配书源 → webbookInfo 取详情入库）
  Future<void> _addBooksByUrl(List<String> urls, String fallbackName) async {
    final api = ref.read(bookApiProvider);
    final messenger = ScaffoldMessenger.of(context);
    final existingUrls = ref
        .read(bookshelfNotifierProvider)
        .books
        .map((b) => b.bookUrl)
        .toSet();
    List<BookSource> sources;
    try {
      sources = await api.getEnabledBookSources();
    } catch (_) {
      sources = const [];
    }
    var ok = 0;
    var skip = 0;
    var fail = 0;
    // [2.0.521 实机验收 3.7 修复] 失败原因显式化：同名同作者冲突等场景
    // Rust 侧返回明确文案，必须透传给用户，不得只报失败数静默吞掉；
    // 详情最多展示 3 条，避免 SnackBar 溢出（与本地导入同模式）
    final failureDetails = <String>[];
    for (final url in urls) {
      if (existingUrls.contains(url)) {
        skip++;
        continue;
      }
      try {
        final source = await _matchSource(api, sources, url);
        Book? book;
        if (source != null) {
          final json = await api.webbookInfo(jsonEncode(source.toJson()), url);
          book = Book.fromJson(jsonDecode(json) as Map<String, dynamic>);
        }
        // 无匹配书源时按输入书名创建裸 WebBook 入库（任务要求；
        // Kotlin 原版此处报「没有匹配的书源」，Flutter 侧放宽为兑底入库）
        book ??= Book(
          bookUrl: url,
          name: fallbackName.isNotEmpty ? fallbackName : url,
          originName: AppStrings.webBook,
        );
        await api.addBook(book);
        existingUrls.add(url);
        ok++;
      } catch (e) {
        fail++;
        debugPrint('添加网址失败 $url: $e');
        if (failureDetails.length < 3) {
          failureDetails.add('$url：${errorMessage(e)}');
        }
      }
    }
    if (!mounted) return;
    ref.read(bookshelfNotifierProvider.notifier).refresh();
    final summary = AppStrings.addUrlDone(ok, skip, fail);
    // [独立审查意见 3] 失败超过明细上限时补「等 N 本」说明（与同文件本地
    // 导入同做法）：用户须知道仍有未展示的失败，不能只看到前 3 条
    final more = fail > failureDetails.length
        ? AppStrings.failureCountSuffix(fail)
        : '';
    final reasonLine = failureDetails.isEmpty
        ? ''
        : '\n${AppStrings.addUrlFailReasons('${failureDetails.join('；')}$more')}';
    messenger.showSnackBar(
      SnackBar(content: Text('$summary$reasonLine')),
    );
  }

  /// URL 匹配书源（对标 Kotlin addBookByUrl：先 bookUrlPattern 正则，
  /// 后按主域名兑底）
  ///
  /// [C7] 书源正则判定下沉 Rust `matches_book_url_pattern`（契约 §2.17）：
  /// 此前本方法用 Dart `RegExp` 的 `hasMatch`（部分匹配）实现，
  /// 与 Rust 侧的「锚定后全匹配」语义不同——`(https?://)?(www.)?m.qibuge.com`
  /// 会把搜索页 `m.qibuge.com/s.php?q=x` 误判为详情页；且 Dart `RegExp`
  /// 与 Rust `regex` 在 lookaround / `\p{...}` / 命名组上不等价。现统一走
  /// FFI，Dart 侧不再编译书源 pattern。
  ///
  /// [C4] 实现已抽到 `utils/book_source_match.dart`（与 RSS WebView
  /// `java.addBook` 共用同一套三段匹配顺序），本方法只做委托。
  Future<BookSource?> _matchSource(
    BookApi api,
    List<BookSource> sources,
    String url,
  ) => matchBookSourceForUrl(api, sources, url);

  /// 导入书单对话框（对标 Kotlin importBookshelfAlert：
  /// url/json 输入框 + 选择 txt/json 文件）
  ///
  /// [2.0.521 实机验收附带修复] 对话框提取为自持 StatefulWidget
  /// （[_ImportBookshelfDialog]，照 [_AddByUrlDialog] 模式）：controller 在
  /// State 内创建、dispose 中随子树卸载统一释放，避免 pop 后立即 dispose 在
  /// 退场动画期间被重建的输入框访问已释放控制器（框架断言红屏）。
  /// 外观、提示文字与返回值语义不变（确认回传 trim 后输入，取消回传 null）。
  Future<void> _showImportBookshelfDialog() async {
    final input = await showDialog<String>(
      context: context,
      builder: (_) => const _ImportBookshelfDialog(),
    );
    if (input == null || input.isEmpty || !mounted) return;
    await _importBookshelf(input);
  }

  /// 导入书单（对标 Kotlin importBookshelf：url → httpGet 拉取，
  /// JSON 数组 → 逐本搜索入库；已在架跳过）
  Future<void> _importBookshelf(String input) async {
    final api = ref.read(bookApiProvider);
    final messenger = ScaffoldMessenger.of(context);
    var content = input;
    if (content.startsWith('http://') || content.startsWith('https://')) {
      try {
        content = (await api.httpGet(content)).trim();
      } catch (e) {
        if (mounted) {
          messenger.showSnackBar(
            SnackBar(
              content: Text(AppStrings.fetchBookListFailed(errorMessage(e))),
            ),
          );
        }
        return;
      }
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(content);
    } catch (_) {
      decoded = null;
    }
    if (decoded is! List) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(AppStrings.invalidBookListFormat)),
        );
      }
      return;
    }
    final shelf = ref.read(bookshelfNotifierProvider).books;
    final existing = shelf.map((b) => '${b.name}|${b.author}').toSet();
    List<String> enabledUrls;
    try {
      enabledUrls = (await api.getEnabledBookSources())
          .map((s) => s.bookSourceUrl)
          .toList();
    } catch (_) {
      enabledUrls = const [];
    }
    var ok = 0;
    var skip = 0;
    var fail = 0;
    // [独立审查意见 5] 失败原因显式化：与「添加网址」同做法（明细最多 3 条
    // +「等 N 本」后缀），Rust 侧同名同作者冲突等明确文案必须透传给用户，
    // 不得只报失败数静默吞掉
    final failureDetails = <String>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final name = (item['name'] ?? '').toString().trim();
      final author = (item['author'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      if (existing.contains('$name|$author')) {
        skip++;
        continue;
      }
      try {
        // 对标 Kotlin WebBook.preciseSearchAwait（FFI preciseSearch）
        final hit = await api.preciseSearch(
          name,
          author,
          sourceUrls: enabledUrls.isEmpty ? null : enabledUrls,
        );
        final best = SearchResult.fromSearchBook(hit).book;
        await api.addBook(best);
        existing.add('$name|$author');
        ok++;
      } catch (e) {
        fail++;
        debugPrint('导入书单条目失败《$name》: $e');
        if (failureDetails.length < 3) {
          failureDetails.add('《$name》：${errorMessage(e)}');
        }
      }
    }
    if (!mounted) return;
    ref.read(bookshelfNotifierProvider.notifier).refresh();
    final summary = AppStrings.importBookListDone(ok, skip, fail);
    // [独立审查意见 5] 与「添加网址」同口径：失败超过明细上限补「等 N 本」
    final more = fail > failureDetails.length
        ? AppStrings.failureCountSuffix(fail)
        : '';
    final reasonLine = failureDetails.isEmpty
        ? ''
        : '\n${AppStrings.addUrlFailReasons('${failureDetails.join('；')}$more')}';
    messenger.showSnackBar(
      SnackBar(content: Text('$summary$reasonLine')),
    );
  }

  /// [UI_SYNC_REFACTOR T3] 批量模式网格瓦片（选中高亮 + 勾选角标）
  Widget _buildBatchGridItem(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    Book book,
    List<String> tags,
    bool reserveTagRow,
  ) {
    final selected = ref.watch(
      bookshelfNotifierProvider.select(
        (s) => s.selectedUrls.contains(book.bookUrl),
      ),
    );
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () => ref
          .read(bookshelfNotifierProvider.notifier)
          .toggleSelect(book.bookUrl),
      child: Container(
        decoration: selected
            ? BoxDecoration(
                color: cs.secondaryContainer.withValues(alpha: 0.3),
                // [设置批6a-1] 与封面 4dp 圆角同口径
                borderRadius: BorderRadius.circular(
                  BookGridItem.coverCornerRadius,
                ),
              )
            : null,
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.zero,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  BookGridItem.coverCornerRadius,
                ),
                child: BookGridItem(
                  key: ValueKey(book.bookUrl),
                  title: book.name,
                  author: book.author,
                  coverUrl: book.customCoverUrl ?? book.coverUrl,
                  unreadNum: settings.showUnread ? unreadChapterNum(book) : 0,
                  showNewBadge:
                      settings.showUnread &&
                      settings.showUnreadNew &&
                      book.lastCheckCount > 0,
                  typeLabel: _bookTypeLabel(settings, book),
                  // 选中态由外层 secondaryContainer 承载，卡片自绘色需让位，
                  // 否则会遮盖批量选中高亮。
                  cardColor: selected
                      ? 0
                      : settings.cardColorFor(
                          isDark:
                              Theme.of(context).brightness == Brightness.dark,
                        ),
                  sourceOrigin: book.origin,
                  tags: tags,
                  reserveTagRow: reserveTagRow,
                  gridStyle: settings.bookshelfGridLayout,
                  titleSmallFont: settings.bookshelfTitleSmallFont,
                  titleCenter: settings.bookshelfTitleCenter,
                  titleMaxLines: settings.bookshelfTitleMaxLines,
                  coverShadow: settings.bookshelfCoverShadow,
                  locked: state.isBookContentLocked(
                    book,
                    ref.watch(privacyNotifierProvider),
                  ),
                ),
              ),
            ),
            if (selected)
              Positioned(
                right: 4,
                top: 4,
                child: Icon(
                  Symbols.check_circle_rounded,
                  size: 22,
                  color: cs.primary,
                  fill: 1,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// [UI-fix 2.0.258] 选择模式列表行（勾选态）：选中高亮 + 尾部对勾，
  /// 点按切换选中；文案对齐参考版「已选N本 · 共M本」胶囊口径
  ///
  /// [UI-fix 2.0.258 修正] 根因：`SliverReorderableList` 的惰性 `itemBuilder`
  /// 要求返回的每个 item 必须携带 `Key`（reorderable_list.dart 断言
  /// `child.key != null`，否则该 item 构建期抛异常、整行不渲染）。正常态
  /// 分支返回 `BookListItem(key: ValueKey(bookUrl))` 天然满足；而批量态此前
  /// 返回无 key 的 `Material`，导致选择模式下书卡列表整块空白（台账 1-5 P0
  /// 复审缺陷）。现给外层 `Material` 补上稳定 `ValueKey(bookUrl)` 修复。
  Widget _buildBatchListItem(
    BuildContext context,
    WidgetRef ref,
    BookshelfState state,
    BookshelfSettings settings,
    Book book,
    bool selected, {
    double? maxCoverWidth,
  }) {
    final cs = Theme.of(context).colorScheme;
    // 选中态高亮由外层 Material 承载；卡片色需让位，避免遮盖选择态
    final itemSettings = selected
        ? settings.copyWith(bookshelfCardColor: 0, bookshelfCardColorDark: 0)
        : settings;
    final item = BookListItem(
      key: ValueKey(book.bookUrl),
      book: book,
      settings: itemSettings,
      tags: state.displayTagsOf(book, showTag: settings.bookshelfShowTag),
      typeLabel: _bookTypeLabel(settings, book),
      maxCoverWidth: maxCoverWidth,
      introMaxLinesOverride: maxCoverWidth == null ? null : 3,
      locked: state.isBookContentLocked(
        book,
        ref.watch(privacyNotifierProvider),
      ),
      onTap: () => ref
          .read(bookshelfNotifierProvider.notifier)
          .toggleSelect(book.bookUrl),
    );
    // [审查 P1-1] 多列批量：勾选图标叠放在**封面右上角**，不再占用 Row
    // 尾部 22+16dp；位置按实际封面宽计算（BookListItem 窄列 padding 4/8，
    // 封面起点 x=4、y=8，图标 22dp 内缩 4dp）。
    if (maxCoverWidth != null) {
      final coverWidth = math.min(
        settings.bookshelfListCoverWidth.toDouble(),
        maxCoverWidth,
      );
      final left = math.max(0.0, coverWidth - 22);
      return Material(
        key: ValueKey(book.bookUrl),
        color: selected
            ? cs.secondaryContainer.withValues(alpha: 0.3)
            : Colors.transparent,
        child: Stack(
          children: [
            item,
            Positioned(
              left: left,
              top: 12,
              // 图标只做展示，点击穿透到 BookListItem 的 InkWell 切换选中
              child: IgnorePointer(
                child: Container(
                  key: ValueKey('bookshelf-batch-check-${book.bookUrl}'),
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: cs.surface.withValues(alpha: 0.85),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 18,
                    color: selected ? cs.primary : cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Material(
      key: ValueKey(book.bookUrl),
      color: selected
          ? cs.secondaryContainer.withValues(alpha: 0.3)
          : Colors.transparent,
      child: Row(
        children: [
          Expanded(child: item),
          GestureDetector(
            key: ValueKey('bookshelf-batch-check-${book.bookUrl}'),
            behavior: HitTestBehavior.opaque,
            onTap: () => ref
                .read(bookshelfNotifierProvider.notifier)
                .toggleSelect(book.bookUrl),
            child: Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 22,
                color: selected ? cs.primary : cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// [书架多选对齐参考版 2026-12-27] 选择模式摘要卡（对齐参考版
  /// `BookshelfEditStickySummary`，BookshelfScreen.kt 1189-1258：圆角卡
  /// surfaceContainer + 关闭钮（AppIcons.Close=Icons.clear，
  /// contentDescription close「关闭」，点击退出编辑态）+「已选N本」+
  /// 「 · 共M本」）。计数口径对齐参考版：已选=全部选中数、共=当前分组书数。
  ///
  /// 差异登记：参考版在 bookGroupStyle != 0 时还显示当前组名 chip（点击弹
  /// 组菜单）；我方文件夹样式（style 1/2）已有组标题+组菜单入口，未重复
  /// 渲染 chip。吸顶由外层 SliverPersistentHeader(pinned) 承担。
  ///
  /// [UI-fix 2.0.258] 根因修复历史：本卡不得构建为 Positioned 子树挂在
  /// 非 Stack 父级下（布局期抛异常致选择模式整屏空白），保持 Center 布局。
  Widget _buildBatchSummaryCard(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    final state = ref.watch(bookshelfNotifierProvider);
    // 参考版口径：selectedBookUrls.size（全部选中）/ currentGroupBookCount
    final selectedCount = state.selectedUrls.length;
    final totalCount = notifier.visibleGroupBooks().length;
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
        child: Material(
          color: cs.surfaceContainer,
          borderRadius: BorderRadius.circular(32),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.clear, size: 20),
                  tooltip: AppStrings.closeAction,
                  onPressed: () => ref
                      .read(bookshelfNotifierProvider.notifier)
                      .toggleBatchMode(),
                ),
                Flexible(
                  child: Text(
                    '${AppStrings.selectedCount(selectedCount)} · '
                    '${AppStrings.bookshelfTotalCount(totalCount)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showSnack(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }
}

/// [书架多选对齐参考版 2026-12-27] 批量摘要吸顶容器：固定高度
/// （pinned + float），承载 [_BookshelfScreenState._buildBatchSummaryCard]，
/// 对齐参考版 BookshelfEditStickySummary 的悬浮摘要行为。
class _BatchSummaryHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _BatchSummaryHeaderDelegate({
    required this.height,
    required this.child,
  });

  final double height;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => child;

  @override
  bool shouldRebuild(_BatchSummaryHeaderDelegate oldDelegate) => true;
}

/// [parity C3 B2] 自绘卡菜单条目（action + 文案 + 图标）
class _CardMenuItem {
  final String action;
  final String label;
  final IconData icon;

  const _CardMenuItem(this.action, this.label, this.icon);
}

/// [P2-31] 菜单页路由：整页淡入（浮层形态）。
/// [P2-31] opaque=false —— 背景书架内容保持可见（对标参考
/// RoundDropdownMenu 浮层，而非全屏不透明覆盖）；scrim + 浮卡见
/// _buildCardMenuPage。
class _CardMenuRoute extends PageRouteBuilder<String> {
  _CardMenuRoute(Widget page)
    : super(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, _, _) => page,
      );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return FadeTransition(opacity: animation, child: child);
  }
}

/// [P2-31] 菜单 scrim 色（半透明压暗，书架内容仍透出）。
/// 半透明（alpha 0x40 ≈ 0.25）保证后方书架内容透出可见（浮层形态，
/// 而非修复前的全屏不透明白底）。
const Color _kMenuScrimColor = Color(0x40000000);

/// 「添加网址」对话框确认回传值（回传值而非 controller）
/// [2.0.521 实机验收 3.7 附带修复]
class _AddByUrlDialogResult {
  /// 按换行/逗号/分号切分后的地址列表（已过滤空项）
  final List<String> urls;

  /// 兜底书名（为空时由调用方回落 URL 本身）
  final String fallbackName;

  const _AddByUrlDialogResult({required this.urls, required this.fallbackName});
}

/// 「添加网址」对话框（自持 StatefulWidget，照 source_screen
/// `_TextPromptDialog` / auto_task_screen `_BookUpdateTaskDialog` 模式）：
/// controller 在 State 内创建、dispose 中随子树卸载统一释放，避免
/// Navigator.pop 后立即 dispose 在退场动画期间触发框架断言
/// （详见 [_BookshelfScreenState._showAddByUrlDialog] 注释）。
class _AddByUrlDialog extends StatefulWidget {
  const _AddByUrlDialog();

  @override
  State<_AddByUrlDialog> createState() => _AddByUrlDialogState();
}

class _AddByUrlDialogState extends State<_AddByUrlDialog> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();

  @override
  void dispose() {
    _urlController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  void _onConfirm() {
    final urls = _urlController.text
        .split(RegExp(r'[\n,;]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    Navigator.pop(
      context,
      _AddByUrlDialogResult(
        urls: urls,
        fallbackName: _nameController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(AppStrings.addUrlTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _urlController,
              maxLines: 3,
              decoration: InputDecoration(
                hintText: AppStrings.addUrlHint,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameController,
              decoration: InputDecoration(hintText: AppStrings.addUrlNameHint),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppStrings.cancel),
        ),
        FilledButton(
          onPressed: _onConfirm,
          child: Text(AppStrings.confirm),
        ),
      ],
    );
  }
}

/// 「导入书单」对话框（自持 StatefulWidget，照 [_AddByUrlDialog] 模式）：
/// controller 在 State 内创建、dispose 中随子树卸载统一释放，避免
/// Navigator.pop 后立即 dispose 在退场动画期间触发框架断言
/// （详见 [_BookshelfScreenState._showImportBookshelfDialog] 注释）。
/// 确认回传 trim 后的输入内容，取消回传 null。
class _ImportBookshelfDialog extends StatefulWidget {
  const _ImportBookshelfDialog();

  @override
  State<_ImportBookshelfDialog> createState() =>
      _ImportBookshelfDialogState();
}

class _ImportBookshelfDialogState extends State<_ImportBookshelfDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['txt', 'json'],
    );
    final path = picked == null || picked.files.isEmpty
        ? null
        : picked.files.first.path;
    if (path != null) {
      try {
        final content = await File(path).readAsString();
        // [2.0.521 增量审查意见 3] 读文件期间对话框可能已被用户关闭：
        // 不得向已卸载释放的 controller 写值（框架断言）
        if (!mounted) return;
        _controller.text = content;
      } catch (e) {
        debugPrint('读取书单文件失败: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(AppStrings.importBookList),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _controller,
            maxLines: 4,
            decoration: InputDecoration(
              hintText: AppStrings.importBookListHint,
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _pickFile,
              child: Text(AppStrings.selectFile),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppStrings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(AppStrings.importLabel),
        ),
      ],
    );
  }
}
