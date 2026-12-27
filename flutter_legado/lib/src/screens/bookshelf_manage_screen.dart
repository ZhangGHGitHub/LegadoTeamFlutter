import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/legado_app_bar.dart';
import '../widgets/md3_fast_scroller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../constants/pref_keys.dart';
import '../l10n/app_strings.dart';
import '../models/models.dart';
import '../providers/bookshelf/bookshelf_notifier.dart';
import '../providers/bookshelf_manage/bookshelf_manage_notifier.dart';
import '../providers/providers.dart';
import '../routes.dart';
import '../services/privacy_record_alias_store.dart';
import '../utils/error_message.dart';
import '../widgets/batch_progress_dialog.dart';
import '../widgets/bookshelf/group_manage_sheet.dart';
import '../widgets/bookshelf/group_select_sheet.dart';
import '../widgets/empty_state.dart';
import '../widgets/error_view.dart';
import '../widgets/export_file_sheet.dart';
import '../widgets/loading_indicator.dart';

/// 管理页行显示内容比较键：bookUrl + 书名 + 作者 + 封面（双字段）+
/// 来源名 + 分组位掩码（record 结构相等即内容一致）
typedef _RowContentKey = (
  String,
  String,
  String,
  String?,
  String?,
  String,
  int
);

/// 书架管理页面
///
/// 对标安卓原版 BookshelfManageActivity：书籍多选，支持批量删除、
/// 移动到分组、置顶（REFACTORING_REMAINING_PLAN §4.3 P2-2 ③）。
class BookshelfManageScreen extends ConsumerStatefulWidget {
  const BookshelfManageScreen({super.key});

  @override
  ConsumerState<BookshelfManageScreen> createState() =>
      _BookshelfManageScreenState();
}

class _BookshelfManageScreenState extends ConsumerState<BookshelfManageScreen> {
  // [UI_SYNC_REFACTOR R3] 快速滚动条控制器
  final ScrollController _fsController = ScrollController();
  /// 顶栏搜索框（对标原版 activity_arrange_book.xml 的 view_search）
  final _searchCtrl = TextEditingController();
  String _filter = '';

  /// 点击书名打开书籍信息（对齐 openBookInfoByClickTitle）
  bool _openInfoByTitle = false;

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() {
      setState(() => _filter = _searchCtrl.text.trim().toLowerCase());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(bookshelfManageNotifierProvider.notifier).load();
      _loadOpenInfoPref();
    });
  }

  Future<void> _loadOpenInfoPref() async {
    final v = await ref
        .read(settingsProvider)
        .getBoolPref(PrefKeys.openBookInfoByClickTitle, defaultValue: false);
    if (mounted) setState(() => _openInfoByTitle = v);
  }

  @override
  void dispose() {
    _fsController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  BookshelfManageNotifier get _notifier =>
      ref.read(bookshelfManageNotifierProvider.notifier);

  /// [幽灵书修复 | 20261227] 书架内容变更后同步刷新书架通知器
  ///
  /// 书架页（[BookshelfNotifier]）与本管理页（[BookshelfManageNotifier]）
  /// 各持一份独立数据：管理页做删除/移动分组/置顶/批量换源等改变书架
  /// 内容的操作后只重拉自己的列表，书架侧不知情 → 返回书架页仍渲染旧
  /// 列表（已删书成「幽灵书籍」，验收 523 报告九-1）。这里沿用分组管理页
  /// （group_manage_sheet.dart 面板）变更后调用
  /// `bookshelfNotifierProvider.notifier.refresh()` 的既有做法。
  Future<void> _refreshBookshelfNotifier() async {
    if (!mounted) return;
    await ref.read(bookshelfNotifierProvider.notifier).refresh();
  }

  /// [审查修复 | 20261227] 书架书籍列表变化回调（验收 2.0.528 §8.3 监听）
  ///
  /// 两层防护：
  /// 1. 防重复读取——管理页自身操作（单本/批量删除、移动分组、置顶、批量
  ///    换源）先重拉自己的列表、再调 _refreshBookshelfNotifier 同步书架侧；
  ///    书架侧重拉必然产生新 List 实例、再次触发本监听。若书架与管理列表的
  ///    逐行显示内容键已一致，说明管理页已同步，跳过重读。
  /// 2. 保留勾选——真实变化（书架导入新书/删除书/改名/换封面等）时重读，
  ///    但保留仍在书架上的书的勾选，只把已不在书架上的书移出勾选集合
  ///    （load() 会重置 selectedUrls，需先捕获旧集合、重读后过滤写回）。
  Future<void> _onBookshelfBooksChanged(List<Book> bookshelfBooks) async {
    final manageState = ref.read(bookshelfManageNotifierProvider);
    if (_sameDisplayedContent(manageState.books, bookshelfBooks)) return;
    final selected = manageState.selectedUrls;
    await _notifier.load();
    if (!mounted || selected.isEmpty) return;
    final alive = ref
        .read(bookshelfManageNotifierProvider)
        .books
        .map((b) => b.bookUrl)
        .toSet();
    final kept = selected.where(alive.contains).toSet();
    if (kept.isEmpty) return;
    // load() 已清空 selectedUrls：把剪枝后的勾选集合写回
    final notifier = _notifier;
    notifier.deselectAll();
    for (final url in kept) {
      notifier.toggleSelect(url);
    }
  }

  /// 两份书籍列表的管理页行显示内容是否一致（与顺序无关）
  ///
  /// [审查修复二轮 | 20261227] 比较口径从 bookUrl 集合扩大到管理页行
  /// （_buildItem）实际显示的字段：书名、作者、封面、来源名、分组位掩码
  /// （另含 bookUrl 作身份键）——书架侧只改元数据不改地址（改名、改作者、
  /// 换封面等）同样触发重读。顺序不纳入比较：管理页行不显示依赖排序的
  /// 状态，保持集合口径才能严格保证「不改变显示内容的操作不引起重复
  /// 读取」。置顶状态/最近阅读时间/阅读进度不在管理页行显示，未纳入。
  bool _sameDisplayedContent(List<Book> a, List<Book> b) {
    if (a.length != b.length) return false;
    final keysA = a.map(_rowContentKey).toSet();
    final keysB = b.map(_rowContentKey).toSet();
    return keysA.length == keysB.length && keysA.containsAll(keysB);
  }

  /// 单本书的行显示内容比较键（_buildItem 显示字段 + bookUrl 身份键；
  /// 封面含 coverUrl 与 customCoverUrl 双字段，展示口径为 custom 优先）
  static _RowContentKey _rowContentKey(Book book) => (
        book.bookUrl,
        book.name,
        book.author,
        book.coverUrl,
        book.customCoverUrl,
        book.originName,
        book.group,
      );

  Future<void> _confirmDelete(BookshelfManageState state) async {
    final count = state.selectedUrls.length;
    // [LAYOUT_PLAN P3] 状态色走 tonal
    final cs = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppStrings.deleteBooksTitle),
        content: Text(AppStrings.confirmDeleteSelectedBooks(count)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: cs.errorContainer,
              foregroundColor: cs.onErrorContainer,
            ),
            child: Text(AppStrings.delete),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _notifier.removeSelected();
      // [幽灵书修复 | 20261227] 书架内容已变化：同步刷新书架侧
      await _refreshBookshelfNotifier();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppStrings.deleteCompleted),
            duration: const Duration(seconds: 1),
          ),
        );
      }
    }
  }

  /// [智能伴生分组 D3 | 2026-12-27]「移动到分组」改用与书架多选**同一个**
  /// 分组选择面板（`widgets/bookshelf/group_select_sheet.dart`），替换原
  /// 单选 SimpleDialog（旧实现未过滤分组列表，会把伴生分组 -20..-24 也列
  /// 出来，选中即把负数编号写进 books.group）。
  ///
  /// 面板行为与书架多选一致：`groupId > 0` 过滤（伴生分组/合成组不入列，
  /// 对齐参考版 BookshelfManageScreen.kt:216 `userGroups = groupList.filter
  /// { it.groupId > 0 }`）+ 位掩码多选 + 面板内新建/编辑分组；确认后逐本
  /// `setBookGroup(url, 掩码)`（替换语义），选中清空由 notifier `load()`
  /// 承担（对齐参考版 onConfirm → MoveBooksToGroup + clearSelection，
  /// BookshelfManageScreen.kt:974-993）；成功无提示、失败经 `state.error`
  /// 整页错误视图提示（与本页删除/置顶等既有动作同口径）。
  Future<void> _showGroupPicker(BookshelfManageState state) async {
    // 对齐参考版/书架多选：选中为空点击无动作
    if (state.selectedUrls.isEmpty) return;
    final mask = await showGroupSelectSheet(context, ref);
    if (mask == null || !mounted) return;
    await _notifier.moveSelectedToGroup(mask);
    // [幽灵书修复 | 20261227] 分组归属已变化：同步刷新书架侧
    await _refreshBookshelfNotifier();
  }

  Future<void> _pinSelected() async {
    await _notifier.pinSelected();
    // [幽灵书修复 | 20261227] 排序已变化：同步刷新书架侧
    await _refreshBookshelfNotifier();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppStrings.pinned),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  // ===== [UI-fix v2.0.2 | 2026-08-06] 批量换源 — Qoder =====

  /// 批量换源流程（对标 Kotlin BookshelfManageViewModel.changeSource）：
  /// 选目标书源 → 确认 → 进度对话框 → 复用单本 switchSource FFI
  Future<void> _switchSelectedSource(BookshelfManageState state) async {
    List<BookSource> sources;
    try {
      sources = await ref.read(bookApiProvider).getEnabledBookSources();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.loadSourcesFailed(errorMessage(e)))),
        );
      }
      return;
    }
    if (!mounted) return;
    if (sources.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.noAvailableSource)),
      );
      return;
    }
    final target = await showDialog<BookSource>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(AppStrings.selectTargetSource),
        children: [
          for (final s in sources)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, s),
              child: Text(
                s.bookSourceName.isEmpty ? s.bookSourceUrl : s.bookSourceName,
              ),
            ),
        ],
      ),
    );
    if (target == null || !mounted) return;
    // 预估可换源书籍数（跳过本地书与已是目标源的书，对齐 Kotlin 过滤）
    final candidates = state.books
        .where((b) => state.selectedUrls.contains(b.bookUrl))
        .where((b) =>
            !BookType.isLocalBook(b) &&
            b.origin != target.bookSourceUrl)
        .toList();
    if (candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.noSourceForSelectedBooks)),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppStrings.batchChangeSource),
        content: Text(
          AppStrings.confirmSwitchSource(
            candidates.length,
            target.bookSourceName.isEmpty
                ? target.bookSourceUrl
                : target.bookSourceName,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AppStrings.changeSource),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // 进度对话框（对标原版 i/N 进度提示）
    // [2.0.521 增量审查意见 1] 经控制柄展示：用户返回键关闭对话框后，
    // onProgress 不再写 notifier（它随对话框退场释放），任务收尾也不再
    // pop（会误关当前页面）。时序契约详见 BatchProgressDialogController。
    final progress = ValueNotifier<String>(AppStrings.preparing);
    final progressDialog = BatchProgressDialogController.show(
      context,
      progress: progress,
    );
    final (success, total) = await _notifier.switchSelectedSource(
      target.bookSourceUrl,
      onProgress: (done, total, name) {
        progressDialog.updateProgress(
          AppStrings.changeSourceProgress(done, total, name),
        );
      },
    );
    // [幽灵书修复 | 20261227] 换源改变了书籍元数据：同步刷新书架侧
    // （helper 内部带 mounted 守卫：任务期间页面被弹掉时跳过）
    await _refreshBookshelfNotifier();
    if (!mounted) return;
    // [2.0.521 增量审查意见 2] 对话框已被用户关闭（返回键）时不再 pop——
    // pop 会误关当前页面；完成提示照常展示
    if (!progressDialog.dismissed) Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppStrings.batchChangeSourceDone(success, total)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(bookshelfManageNotifierProvider);
    // [验收 2.0.528 §8.3 修复 | 20261227] 管理页与书架页各持一份书籍数据
    // 副本：管理页仅在 initState 拉取一次。若管理页停留在导航栈期间书架侧
    // 发生数据变化（「用阅读打开」DeepLink 导入新书并跳转详情页、书架侧删除
    // /移动等），管理页不会感知，返回后仍渲染陈旧副本、缺失新书（书架「全部」
    // tab 正常显示两本而管理页缺一本）。监听书架书籍列表变化并重新拉取，
    // 保证管理列表与 Rust 数据源一致。
    // [审查修复 | 20261227] 回调不再无条件重读：逐行显示内容键已一致时
    // 跳过（管理页自身操作已同步重读，避免重复读取），真实变化（含改名、
    // 换封面等元数据变化）时重读并保留仍在书架上的书的勾选
    // （见 _onBookshelfBooksChanged）。
    ref.listen(
      bookshelfNotifierProvider.select((s) => s.books),
      (_, next) => _onBookshelfBooksChanged(next),
    );
    final selectedCount = state.selectedUrls.length;
    // [GLOBALCOMP B4] 页壳统一：AppScaffold（行为等价直通 Scaffold）
    return AppScaffold(
      topBar: LegadoAppBar(
        // 原版 TitleBar 内嵌 view_search：搜索框与菜单图标同行，无标题文字
        title: SizedBox(
          height: 36,
          child: TextField(
            controller: _searchCtrl,
            style: TextStyle(color: theme.colorScheme.onPrimary),
            decoration: InputDecoration(
              hintText: AppStrings.searchBookNameHint,
              hintStyle: TextStyle(
                color: theme.colorScheme.onPrimary.withValues(alpha: 0.7),
              ),
              filled: true,
              fillColor: theme.colorScheme.onPrimary.withValues(alpha: 0.15),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
              prefixIcon: Icon(Symbols.search_rounded,
                  size: 20,
                  color: theme.colorScheme.onPrimary.withValues(alpha: 0.7)),
              suffixIcon: _filter.isNotEmpty
                  ? IconButton(
                      icon: Icon(Symbols.close_rounded,
                          size: 18,
                          color: theme.colorScheme.onPrimary
                              .withValues(alpha: 0.7)),
                      onPressed: () => _searchCtrl.clear(),
                    )
                  : null,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(35),
                borderSide: BorderSide.none,
              ),
              // [B3] 搜索胶囊：参考版实测「无描边无底线、聚焦零变化」。
              // 显式声明 enabled/focused，防止主题新的底部指示线渗入。
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(35),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(35),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        actions: [
          // 原版溢出菜单 bookshelf_manage.xml
          PopupMenuButton<String>(
            onSelected: _handleMenu,
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'group_manage',
                child: Text(AppStrings.groupManagement),
              ),
              PopupMenuItem(
                value: 'export_all',
                child: Text(AppStrings.exportAllUsedSources),
              ),
              PopupMenuItem(
                value: 'open_by_title',
                child: Row(
                  children: [
                    if (_openInfoByTitle) ...[
                      Icon(Symbols.check_rounded,
                          size: 16,
                          color: Theme.of(context).colorScheme.primary),
                      const SizedBox(width: 6),
                    ],
                    Text(AppStrings.tapTitleForBookInfo),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      bottomBar: selectedCount > 0
          ? _buildActionBar(theme, state)
          : null,
      body: _buildBody(theme, state),
    );
  }

  /// 溢出菜单处理（对标原版 BookshelfManageActivity.onOptionsItemSelected）
  Future<void> _handleMenu(String value) async {
    switch (value) {
      case 'group_manage':
        // [分组管理面板化 | 20261227] 打开底部面板（原整页路由已删除）
        await showGroupManageSheet(context);
        break;
      case 'export_all':
        await _exportAllUsedBookSources();
        break;
      case 'open_by_title':
        final next = !_openInfoByTitle;
        setState(() => _openInfoByTitle = next);
        await ref
            .read(settingsProvider)
            .setBoolPref(PrefKeys.openBookInfoByClickTitle, next);
        break;
    }
  }

  /// 导出书架上所有在用书源 JSON（批16e：接入统一导出目标 Sheet）
  ///
  /// 对齐原版 `BookshelfManageActivity.kt:297-306`
  /// （menu_export_all_use_book_source → saveAllUseBookSourceToFile →
  /// HandleFileContract.EXPORT），文件名 `bookSource.json`、
  /// `application/json`。
  Future<void> _exportAllUsedBookSources() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final api = ref.read(bookApiProvider);
      final books = await api.getBooks();
      final origins = books
          .map((b) => b.origin)
          .where((o) => o.isNotEmpty)
          .toSet();
      if (origins.isEmpty) {
        // [批16e 回修 | P3-4] 早返回补 mounted 检查：await 后页面可能已卸载
        if (!mounted) return;
        messenger.showSnackBar(
          SnackBar(content: Text(AppStrings.noSourceInShelf)),
        );
        return;
      }
      final sources = await api.getBookSources();
      final used = sources
          .where((s) => origins.contains(s.bookSourceUrl))
          .map((s) => s.toJson())
          .toList();
      if (used.isEmpty) {
        // 同上：await 后页面可能已卸载
        if (!mounted) return;
        messenger.showSnackBar(
          SnackBar(content: Text(AppStrings.sourceNotFound)),
        );
        return;
      }
      final json = const JsonEncoder.withIndent('  ').convert(used);
      if (!mounted) return;
      final result = await showExportFileSheet(
        context,
        content: json,
        fileName: 'bookSource.json',
        subject: AppStrings.exportAllUsedSources,
      );
      if (!mounted || result == null) return;
      messenger.showSnackBar(SnackBar(content: Text(result.message)));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(AppStrings.exportSourcesFailed(errorMessage(e)))),
      );
    }
  }

  Widget _buildBody(ThemeData theme, BookshelfManageState state) {
    if (state.isLoading || state.isBusy) {
      return const LoadingIndicator();
    }
    if (state.error != null) {
      return ErrorView(
        message: state.error!,
        onRetry: () => _notifier.load(),
      );
    }
    if (state.books.isEmpty) {
      return EmptyState(
        icon: Symbols.library_books_rounded,
        title: AppStrings.bookshelfEmpty,
        subtitle: AppStrings.addBooksFirst,
      );
    }
    // 顶栏搜索框：UI 层按书名过滤（对标原版 searchView 实时筛选）
    final books = _filter.isEmpty
        ? state.books
        : state.books
            .where((b) => b.name.toLowerCase().contains(_filter))
            .toList();
    if (books.isEmpty) {
      return EmptyState(
        icon: Symbols.search_off_rounded,
        title: AppStrings.noMatchingBooksShelf,
        subtitle: AppStrings.tryOtherKeywords,
      );
    }
    // [UI_SYNC_REFACTOR R3] 管理列表快速滚动条
    return Md3FastScroller(
      controller: _fsController,
      child: ListView.builder(
      controller: _fsController,
      // [LAYOUT_PLAN P3] 页面水平边距16dp
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      itemCount: books.length,
      itemBuilder: (context, index) => _buildItem(theme, state, books[index]),
      ),
    );
  }

  /// 列表项（对标原版 item_arrange_book.xml：checkbox + 书名 15sp +
  /// 作者/来源/分组 12sp + 删除按钮，无封面缩略图）
  Widget _buildItem(
    ThemeData theme,
    BookshelfManageState state,
    Book book,
  ) {
    final selected = state.selectedUrls.contains(book.bookUrl);
    final cs = theme.colorScheme;
    // [LAYOUT_PLAN P3] 列表行字级走 M3 Type Scale
    final infoStyle = theme.textTheme.bodySmall?.copyWith(
      color: cs.onSurfaceVariant,
    );
    // [UI-fix 2026-08-13] 勾选「点击书名打开书籍信息」时，信息列点击进详情、
    // 仅 Checkbox 负责多选；避免外层 InkWell 抢走书名点击 — Auto
    // [LAYOUT_PLAN P3] 组内行 vertical12/horizontal8 + M3 Type Scale + 状态色走 tonal
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      child: Row(
        children: [
          Checkbox(
            value: selected,
            onChanged: (_) => _notifier.toggleSelect(book.bookUrl),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: InkWell(
              onTap: _openInfoByTitle
                  ? () => Navigator.pushNamed(
                        context,
                        AppRoutes.bookInfo,
                        arguments: book,
                      )
                  : () => _notifier.toggleSelect(book.bookUrl),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    book.name.isEmpty ? AppStrings.unnamedBook : book.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    // [LAYOUT_PLAN P3] 列表行字级走 M3 Type Scale
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: _openInfoByTitle ? cs.primary : cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    book.author.isEmpty ? AppStrings.unknownAuthor : book.author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: infoStyle,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    AppStrings.originLabel(
                      book.originName.isEmpty
                          ? AppStrings.bookTypeLocal
                          : book.originName,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: infoStyle,
                  ),
                  Text(
                    AppStrings.groupNamesLabel(_groupNames(book)),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: infoStyle,
                  ),
                ],
              ),
            ),
          ),
          // 删除按钮（对标原版 tv_delete）
          IconButton(
            icon: const Icon(Symbols.delete_rounded, size: 20),
            tooltip: AppStrings.delete,
            visualDensity: VisualDensity.compact,
            onPressed: () => _confirmDeleteSingle(book),
          ),
        ],
      ),
    );
  }

  /// 分组显示名（2^n 位掩码 / 旧时间戳 exact 混合语义）
  String _groupNames(Book book) {
    if (book.group == 0) return AppStrings.ungrouped;
    final groups = ref.watch(bookshelfNotifierProvider).groups;
    final names = bookGroupNames(book, groups);
    return names.isEmpty ? AppStrings.ungrouped : names.join('，');
  }

  /// 单本删除（对标原版 item 内 tv_delete）
  ///
  /// [验收 2.0.528 | 20261227] 对齐原版 BookshelfManageActivity 单本删除：
  /// 确认框对本地书提供「删除源文件」勾选框（默认值读
  /// `PrefKeys.deleteBookOriginal`，确认删除时写回、下次打开回显），复用
  /// 批量删除 API `BookApi.deleteBooks`（传单本）执行删除，结果/警告消息
  /// 遵循批量删除消息模式。
  Future<void> _confirmDeleteSingle(Book book) async {
    // [LAYOUT_PLAN P3] 状态色走 tonal
    final cs = Theme.of(context).colorScheme;
    // 是否本地/WebDAV 存储书：仅此类书有「源文件」可删。口径与 Rust
    // `is_local_storage_book`（源文件删除准入）一致——两端必须同口径，
    // 否则弹窗与实际行为错位（见 BookType.isLocalStorageBook 注释）。
    final hasLocalFile = BookType.isLocalStorageBook(book);
    // 勾选框默认值：读持久设置（默认 false），回显上次删除时的选择；
    // 仅本地书有意义（网络书无源文件可删，不显示勾选框）。
    final settings = ref.read(settingsProvider);
    var deleteOriginal = hasLocalFile
        ? await settings.getBoolPref(
            PrefKeys.deleteBookOriginal,
            defaultValue: false,
          )
        : false;
    // getBoolPref 的 await 是异步间隙：弹框取 context 前补 mounted 守卫
    // （use_build_context_synchronously），避免页面 dispose 后仍取 context
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(AppStrings.deleteBooksTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(AppStrings.confirmDeleteBookNamed(book.name)),
              if (hasLocalFile) ...[
                const SizedBox(height: 8),
                // 「删除源文件」勾选框（对标原版删除确认框 cbDeleteOriginal，
                // 仅本地书显示）
                InkWell(
                  onTap: () =>
                      setDialogState(() => deleteOriginal = !deleteOriginal),
                  child: Row(
                    children: [
                      Checkbox(
                        value: deleteOriginal,
                        onChanged: (v) =>
                            setDialogState(() => deleteOriginal = v ?? false),
                      ),
                      const SizedBox(width: 8),
                      Text(AppStrings.deleteSourceFile),
                    ],
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(AppStrings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: FilledButton.styleFrom(
                backgroundColor: cs.errorContainer,
                foregroundColor: cs.onErrorContainer,
              ),
              child: Text(AppStrings.delete),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    // 写回勾选框值（对标原版 LocalConfig.deleteBookOriginal 持久化）：仅
    // 显示「删除源文件」勾选框（本地书）时才有意义
    if (hasLocalFile) {
      await settings.setBoolPref(PrefKeys.deleteBookOriginal, deleteOriginal);
    }
    try {
      // 复用批量删除 API（传单本）：源文件删除逻辑与失败/跳过
      // （missing/warnings）结果语义与批量删除一致
      final result = await ref
          .read(bookApiProvider)
          .deleteBooks([book.bookUrl], deleteOriginal: deleteOriginal);
      // [审查 P2-4] 删除入口同步清理该书改名别名（旧书名不留在偏好/备份）
      await const PrivacyRecordAliasStore().removeByBookUrl(book.bookUrl);
      await _notifier.load();
      // [幽灵书修复 | 20261227] 单本删除同样改变书架内容：同步刷新书架侧
      await _refreshBookshelfNotifier();
      if (!mounted) return;
      // 结果消息遵循批量删除模式：展示实际删除数，注明「已不在书架」数量
      // 与源文件删除失败警告
      final deletedText = result.missing > 0
          ? AppStrings.deletedBooksWithMissing(result.deleted, result.missing)
          : AppStrings.deletedBooks(result.deleted);
      final message = result.warnings.isEmpty
          ? deletedText
          : AppStrings.partialSourceDeleteFailed(
              deletedText,
              // [审查修复 | 20261227] 与书架页删除警告 SnackBar 一致
              // （bookshelf_screen.dart：多条警告按换行分隔，非分号）
              result.warnings.join('\n'),
            );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.deleteFailedShelf(errorMessage(e)))),
        );
      }
    }
  }

  /// 底部多选操作条（对标原版 SelectActionBar：全选 + 已选数 + 批量操作）
  ///
  /// [溢出修复 | 20261227] 360dp 屏上原布局总宽 ≈355 > 可用 328
  /// （Checkbox 48 + 「已选 N 本」≈51 + 4×TextButton 64 = 256），
  /// debug 实机反复报「A RenderFlex overflowed by 27 pixels on the
  /// right」。现按系统字体缩放分两档，任何缩放下都不会溢出：
  /// - 常规档（缩放 < 1.3）：4 个按钮压缩为 minimumSize 48×40 + 水平
  ///   padding 8（4×48 = 192）；已选数文本 Expanded + 省略——占满剩余
  ///   空间并把按钮推到右缘，空间不足时截断计数文本而不是挤出按钮。
  ///   此档非弹性子项（Checkbox + 4 按钮）总宽最大 ≈48 + 4×52 ≈257
  ///   < 328，Row 不会溢出；按钮文字完整可读。
  /// - 大字体档（缩放 ≥ 1.3）：按钮文字随缩放变宽，继续固定布局会溢出，
  ///   而弹性收缩会把按钮文字截成省略号难以辨认，故改为横向滚动——
  ///   Row 按内容 intrinsic 宽（无弹性子项，无界宽约束下合法），超出
  ///   可用宽时可左右滑动，所有文字完整可读。
  /// 复现测试见 test/widget/bookshelf_manage_action_bar_overflow_test.dart
  /// （默认 / 1.3 倍 / 2.0 倍三档均断言无溢出）。
  Widget _buildActionBar(ThemeData theme, BookshelfManageState state) {
    final colorScheme = theme.colorScheme;
    final allSelected =
        state.books.isNotEmpty && state.selectedUrls.length == state.books.length;
    // 4 个按钮共用压缩样式：minimumSize 48×40（M3 默认 64×40 是溢出
    // 主因）+ 水平 padding 8；两字按钮文本宽由 minimumSize 主导。
    final compactButtonStyle = TextButton.styleFrom(
      minimumSize: const Size(48, 40),
      padding: const EdgeInsets.symmetric(horizontal: 8),
    );
    // 删除按钮 = 共用压缩样式叠加错误前景色（尺寸只在一处声明）。
    final deleteButtonStyle = compactButtonStyle.merge(
      TextButton.styleFrom(foregroundColor: colorScheme.error),
    );
    // 单行省略：宽度受限时截断本元素而不是把相邻元素挤出屏幕。
    Widget ellipsisLabel(String text) =>
        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    // 全选复选框 + 已选数（对标 cbSelectedAll + tv_selected）
    final checkbox = Checkbox(
      value: allSelected,
      onChanged: (_) =>
          allSelected ? _notifier.deselectAll() : _notifier.selectAll(),
    );
    final countText = Text(
      AppStrings.selectedCountManage(state.selectedUrls.length),
      // [LAYOUT_PLAN P3] 列表行字级走 M3 Type Scale
      style: theme.textTheme.bodySmall,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final buttons = <Widget>[
      TextButton(
        style: deleteButtonStyle,
        onPressed: () => _confirmDelete(state),
        child: ellipsisLabel(AppStrings.delete),
      ),
      TextButton(
        style: compactButtonStyle,
        onPressed: () => _showGroupPicker(state),
        child: ellipsisLabel(AppStrings.groupName),
      ),
      TextButton(
        style: compactButtonStyle,
        onPressed: _pinSelected,
        child: ellipsisLabel(AppStrings.pinToTop),
      ),
      // [UI-fix v2.0.2 | 2026-08-06] 批量换源入口（对标原版 changeSource） — Qoder
      TextButton(
        style: compactButtonStyle,
        onPressed: () => _switchSelectedSource(state),
        child: ellipsisLabel(AppStrings.changeSource),
      ),
    ];
    // [LAYOUT_PLAN P3] SelectionBottomBar：页面水平边距16dp
    const padding = EdgeInsets.fromLTRB(16, 6, 16, 6);
    // 系统字体缩放倍率（线性缩放下 scale(12)/12 即倍率本身）。
    final textScale = MediaQuery.textScalerOf(context).scale(12.0) / 12.0;
    if (textScale >= 1.3) {
      // 大字体档：横向滚动。Row mainAxisSize.min 且不含弹性子项
      // （无界宽约束下 flex 子项非法），内容宽 = 各项 intrinsic 之和，
      // 超出可用宽时可滑动，不会溢出。
      return SafeArea(
        child: Padding(
          padding: padding,
          child: SingleChildScrollView(
            // 测试护栏：大字体档横向滚动分支的识别 key
            // （bookshelf_manage_action_bar_overflow_test 断言分档生效）
            key: const ValueKey('manage-action-bar-scroll'),
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                checkbox,
                countText,
                const SizedBox(width: 12),
                ...buttons,
              ],
            ),
          ),
        ),
      );
    }
    return SafeArea(
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            checkbox,
            // Expanded 已选数：占满剩余空间（文本左对齐、按钮贴右缘），
            // 空间不足时省略截断。
            Expanded(child: countText),
            ...buttons,
          ],
        ),
      ),
    );
  }
}
