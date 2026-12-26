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
import '../widgets/empty_state.dart';
import '../widgets/error_view.dart';
import '../widgets/export_file_sheet.dart';
import '../widgets/loading_indicator.dart';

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
  /// （book_group_screen.dart）变更后调用
  /// `bookshelfNotifierProvider.notifier.refresh()` 的既有做法。
  Future<void> _refreshBookshelfNotifier() async {
    if (!mounted) return;
    await ref.read(bookshelfNotifierProvider.notifier).refresh();
  }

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

  Future<void> _showGroupPicker(BookshelfManageState state) async {
    List<BookGroup> groups;
    try {
      groups = await ref.read(bookApiProvider).getBookGroups();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.loadGroupsFailed(errorMessage(e)))),
        );
      }
      return;
    }
    if (!mounted || groups.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.noAvailableGroup)),
        );
      }
      return;
    }
    if (!mounted) return;
    final groupId = await showDialog<int>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(AppStrings.moveToGroup),
        children: [
          for (final g in groups)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, g.groupId),
              child: Text(
                g.groupName.isEmpty ? AppStrings.unnamedGroup : g.groupName,
              ),
            ),
        ],
      ),
    );
    if (groupId != null && mounted) {
      await _notifier.moveSelectedToGroup(groupId);
      // [幽灵书修复 | 20261227] 分组归属已变化：同步刷新书架侧
      await _refreshBookshelfNotifier();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppStrings.movedToGroup),
            duration: const Duration(seconds: 1),
          ),
        );
      }
    }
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
        Navigator.pushNamed(context, AppRoutes.bookGroups);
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
  Future<void> _confirmDeleteSingle(Book book) async {
    // [LAYOUT_PLAN P3] 状态色走 tonal
    final cs = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppStrings.deleteBooksTitle),
        content: Text(AppStrings.confirmDeleteBookNamed(book.name)),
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
    if (confirmed != true || !mounted) return;
    try {
      await ref.read(bookApiProvider).deleteBook(book.bookUrl);
      // [审查 P2-4] 删除入口同步清理该书改名别名（旧书名不留在偏好/备份）
      await const PrivacyRecordAliasStore().removeByBookUrl(book.bookUrl);
      await _notifier.load();
      // [幽灵书修复 | 20261227] 单本删除同样改变书架内容：同步刷新书架侧
      await _refreshBookshelfNotifier();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.deleteFailedShelf(errorMessage(e)))),
        );
      }
    }
  }

  /// 底部多选操作条（对标原版 SelectActionBar：全选 + 已选数 + 批量操作）
  Widget _buildActionBar(ThemeData theme, BookshelfManageState state) {
    final colorScheme = theme.colorScheme;
    final allSelected =
        state.books.isNotEmpty && state.selectedUrls.length == state.books.length;
    return SafeArea(
      // [LAYOUT_PLAN P3] SelectionBottomBar：页面水平边距16dp + 字级走 M3 Type Scale
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        child: Row(
          children: [
            // 全选复选框 + 已选数（对标 cbSelectedAll + tv_selected）
            Checkbox(
              value: allSelected,
              onChanged: (_) =>
                  allSelected ? _notifier.deselectAll() : _notifier.selectAll(),
            ),
            Text(
              AppStrings.selectedCountManage(state.selectedUrls.length),
              // [LAYOUT_PLAN P3] 列表行字级走 M3 Type Scale
              style: theme.textTheme.bodySmall,
            ),
            const Spacer(),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: colorScheme.error),
              onPressed: () => _confirmDelete(state),
              child: Text(AppStrings.delete),
            ),
            TextButton(
              onPressed: () => _showGroupPicker(state),
              child: Text(AppStrings.groupName),
            ),
            TextButton(
              onPressed: _pinSelected,
              child: Text(AppStrings.pinToTop),
            ),
            // [UI-fix v2.0.2 | 2026-08-06] 批量换源入口（对标原版 changeSource） — Qoder
            TextButton(
              onPressed: () => _switchSelectedSource(state),
              child: Text(AppStrings.changeSource),
            ),
          ],
        ),
      ),
    );
  }
}
