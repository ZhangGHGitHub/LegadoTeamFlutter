import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../bridge/ffi.dart';
import '../../l10n/app_strings.dart';
import '../../models/models.dart';
import '../../services/book_api.dart' show DeleteBooksResult;
import '../../services/privacy_content_service.dart';
import '../../services/privacy_record_alias_store.dart';
import '../../services/settings_service.dart';
import '../../services/webdav_book_upload_service.dart';
import '../privacy/privacy_content_notifier.dart';
import '../privacy/privacy_notifier.dart';
import '../providers.dart';
import 'bookshelf_state.dart';

export 'bookshelf_state.dart';

/// 书架 Riverpod Notifier
///
/// 职责严格限定（对齐 UI_RESTRUCTURE_PLAN.md §3.2 铁律）：
/// - 调用 BookApi → 接收纯数据 → 更新 immutable State
/// - 管理 UI 状态（loading/error/data 三态）
/// - 管理展示层变换（网格/列表切换、分组模式）
/// - 禁止包含业务计算（排序/过滤/规则解析由 Rust 完成）
///
/// [批9c] 私密标记（单本 / 分组）由 [privacyContentProvider] 统一加载，
/// 本 Notifier 只把快照同步进状态供派生过滤与计数使用。
class BookshelfNotifier extends Notifier<BookshelfState> {
  final SettingsService _settings = SettingsService();

  @override
  BookshelfState build() {
    // 私密标记刷新（批量设私密 / 分组开关）后同步到书架派生过滤
    ref.listen<PrivacyContentSnapshot>(privacyContentProvider, (_, next) {
      _applyPrivacySnapshot(next);
    });
    // 延迟到 build() 返回后执行（state 初始化完成后才能访问）
    Future.microtask(() {
      _loadSettings();
      _loadBooks();
      _loadGroups();
    });
    return const BookshelfState();
  }

  /// 私密标记快照 → 书架状态（保持不可变替换）
  void _applyPrivacySnapshot(PrivacyContentSnapshot snapshot) {
    state = state.copyWith(
      privateBookUrls: snapshot.privateBookUrls,
      privateGroupIds: snapshot.privateGroupIds,
      privacyLoaded: snapshot.loaded,
    );
  }

  /// 加载持久化的书架偏好设置（标签内容三键）
  // [红线清理 2.0.260 | 台账 1-3] 统计行/最近阅读行移除后，偏好仅剩布局
  // [批35] 标签内容三键：键名对齐参考版标签内容对话框
  // [设置批6a-1] 布局/显示标签总开关等迁至 BookshelfSettingsNotifier；
  // 本通知器只保留不属于参考版 BookshelfSettings 的我方标签内容扩展。
  Future<void> _loadSettings() async {
    final results = await Future.wait<Object>([
      _settings.getBookshelfShowCustomTags(),
      _settings.getBookshelfShowSourceTags(),
      _settings.getBookshelfShowWordCount(),
    ]);
    state = state.copyWith(
      showCustomTags: results[0] as bool,
      showSourceTags: results[1] as bool,
      showWordCount: results[2] as bool,
    );
  }

  /// 调用 Rust API 获取书籍列表
  ///
  /// Notifier 不做任何数据处理，Rust 负责排序/过滤
  ///
  /// [批9c] 先等私密标记就绪再发布书籍：避免首帧把私密书按公开卡片渲染
  /// 一次再切锁定（闪露）。标记加载失败按空快照继续（fail-open）。
  Future<void> _loadBooks() async {
    state = state.copyWith(isLoading: true, error: null);
    PrivacyContentSnapshot privacy = PrivacyContentSnapshot.empty;
    try {
      privacy = await ref.read(privacyContentProvider.notifier).ensureLoaded();
    } catch (e) {
      debugPrint('[书架] 私密标记加载失败（按无标记继续）：$e');
    }
    try {
      final api = ref.read(bookApiProvider);
      final books = await api.getBooks();
      state = state.copyWith(
        books: books,
        isLoading: false,
        privateBookUrls: privacy.privateBookUrls,
        privateGroupIds: privacy.privateGroupIds,
        privacyLoaded: privacy.loaded,
      );
      // [P4-2b V4] 书籍就绪后重推视频聚合分组（对齐原版 IdVideo 动态显隐）
      _applyVideoGroup();
    } catch (e) {
      state = state.copyWith(error: _mapError(e), isLoading: false);
    }
  }

  /// 刷新书架
  ///
  /// [批9c] 先刷新私密标记，保证批量设私密/分组开关后列表与计数立即一致。
  Future<void> refresh() async {
    await ref.read(privacyContentProvider.notifier).refresh();
    await Future.wait([_loadBooks(), _loadGroups()]);
  }

  /// [队列⑫ P3 | 2026-09-22] 从阅读器/详情页返回书架后的单本定向刷新
  ///
  /// 书架页常驻（_KeepAlivePage），开书返回时无刷新钩子——内存态 Book 进度
  /// 滞留（刚读完的书仍显示旧进度/无进度行）。本方法仅重新拉取**受影响
  /// 的那本书**的最新进度写回内存（getBook 单本读取），不做全量
  /// 列表/分组重拉、不触发 isLoading 骨架、不改渲染逻辑。
  ///
  /// 若该书已不在数据源（如阅读期间从详情页移除出书架），回退全量
  /// [refresh] 保持列表一致。
  Future<void> refreshBook(String bookUrl) async {
    try {
      final api = ref.read(bookApiProvider);
      final book = await api.getBook(bookUrl);
      if (book == null) {
        await refresh();
        return;
      }
      state = state.copyWith(
        books: [
          for (final b in state.books)
            if (b.bookUrl == bookUrl) book else b,
        ],
      );
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
    }
  }

  /// 加载书籍分组（对标原版 BookshelfFragment1.initBookGroupData）
  Future<void> _loadGroups() async {
    try {
      final api = ref.read(bookApiProvider);
      final groups = await api.getBookGroups();
      final visible = groups.where((g) => g.show).toList()
        ..sort((a, b) => a.order.compareTo(b.order));
      // 对标原版 upGroup：始终保证「全部」组存在；
      // 无自定义分组时仅单一「全部」组（此时 UI 不显示 TabBar）
      // 合成组 order=-10 对齐原版种子（AppDatabase.kt:206-208），确保早于
      // 视频组（order=-5，AppDatabase.kt:241-244）与自定义组（order≥0）
      final allGroup = BookGroup(
        groupId: BookGroupId.all,
        groupName: AppStrings.allBooks,
        order: -10,
      );
      final hasAll = visible.any((g) => g.groupId == BookGroupId.all);
      // [智能伴生分组 D3 | 2026-12-27] 合成「全部」也参与 order 排序：
      // 伴生分组 order=-30..-26 早于「全部」（-10），显示时排在「全部」
      // 之前（对齐参考版 BookshelfViewModel.groupsFlow = flowShow()
      // ORDER BY "order" ASC，参考版种子：在读 -30 < 全部 -10）。
      // 无伴生组行时排序结果与原「全部置顶」写法一致（其余组 order≥-5）。
      final list = (hasAll ? visible : [allGroup, ...visible])
        ..sort((a, b) => a.order.compareTo(b.order));
      final lastIndex = await _settings.getBookshelfTabPosition();
      final nextIndex = lastIndex.clamp(0, list.length - 1);
      // P0-1：刷新后选中组变化（组被删除/重排）也要撤销旧组授权
      _revokeGroupIfChanged(state.selectedGroup, list[nextIndex]);
      state = state.copyWith(groups: list, selectedGroupIndex: nextIndex);
      // [P4-2b V4] 分组就绪后重推视频聚合分组（books 可能已先于 groups 加载）
      _applyVideoGroup();
    } catch (e) {
      // 分组加载失败不阻断书架展示
      state = state.copyWith(error: _mapError(e));
    }
  }

  /// [P4-2b V4] 重推视频聚合分组（对齐原版 IdVideo 动态显隐语义）
  ///
  /// 原版依据：
  /// - `BookGroup.kt:39` `IdVideo = -6`；`AppDatabase.kt:241-244` 种子「视频」组
  ///   （order=-5, show=1）
  /// - `BookGroupDao.kt:36` show 查询：视频组仅当存在视频书时出现在分组列表
  ///   （`groupId = -6 and exists (select 1 from books where type & video > 0)`）
  ///
  /// 我方 `book_groups` 表无视频组行（Rust 侧无种子，DB 中 -6 行仅可能来自
  /// 未来种子迁移），故在数据层合成：有视频书（`bookType & BookType.video`）
  /// 且 groups 尚无 -6 组 → 补「视频」组；无视频书但存在 -6 组 → 移除（空组
  /// 不展示，对齐原版）。幂等：状态与条件一致时不写 state。
  ///
  /// 组内书籍过滤由 `currentGroupBooks` 既有 [BookGroupId.video] 分支承担
  /// （bookshelf_state.dart，`type & video != 0`，对齐原版 isVideo 判定）。
  void _applyVideoGroup() {
    final groups = state.groups;
    final hasVideoBook = state.books.any(
      (b) => (b.bookType & BookType.video) != 0,
    );
    final hasVideoGroup = groups.any((g) => g.groupId == BookGroupId.video);
    if (hasVideoBook == hasVideoGroup) return;

    // 组列表变化后按 groupId 保持当前选中 Tab 不动（防插入/移除导致索引
    // 错位跳组）；当前组已不在新列表时回退「全部」组
    final previousGroupId = state.selectedGroup?.groupId ?? BookGroupId.all;
    final List<BookGroup> next;
    if (hasVideoBook) {
      // 合成组对齐原版种子：order=-5、show=1（AppDatabase.kt:241-244）
      next = [
        ...groups,
        BookGroup(
          groupId: BookGroupId.video,
          groupName: AppStrings.sourceTypeVideo,
          order: -5,
        ),
      ]..sort((a, b) => a.order.compareTo(b.order));
    } else {
      // 当前体系 DB 无 -6 行，列表中 -6 组必为合成组（见方法注释）
      next = groups.where((g) => g.groupId != BookGroupId.video).toList();
    }
    var index = next.indexWhere((g) => g.groupId == previousGroupId);
    if (index < 0) {
      index = next.indexWhere((g) => g.groupId == BookGroupId.all);
      if (index < 0) index = 0;
    }
    // P0-1：视频组合成/移除导致选中组被动变化时同样撤销旧组授权
    _revokeGroupIfChanged(state.selectedGroup, next[index]);
    state = state.copyWith(groups: next, selectedGroupIndex: index);
  }

  /// 切换分组 Tab（对标原版 onTabSelected → AppConfig.saveTabPosition）
  ///
  /// [批9c 回修 P0-1] EveryTime 频率下离开分组即撤销该分组授权，下次进入
  /// 重新验证（对齐参考版 `changeGroup` 的 revoke 语义）。
  Future<void> selectGroup(int index) async {
    if (index < 0 || index >= state.groups.length) return;
    _revokeGroupIfChanged(state.selectedGroup, state.groups[index]);
    state = state.copyWith(selectedGroupIndex: index);
    await _settings.setBookshelfTabPosition(index);
  }

  /// 选中组变化时撤销旧分组的 EveryTime 授权（groupId 相同不动）
  void _revokeGroupIfChanged(BookGroup? previous, BookGroup? next) {
    if (previous == null || next == null) return;
    if (previous.groupId == next.groupId) return;
    ref.read(privacyNotifierProvider.notifier).revokeGroup(previous.groupId);
  }

  /// 添加书籍到书架
  ///
  /// [F1-hunt F3 | 2026-09-24] 返回值携带结果：true = 写库成功且 UI 列表
  /// 已同步；false = 写库失败（error 已写入 state.error）。修复前异常被
  /// 吞掉后正常返回，调用方无法区分成功/失败，详情页无条件提示「已加入
  /// 书架」（假成功；书架非空时 state.error 又不渲染 → 完全静默）
  Future<bool> addBook(Book book) async {
    try {
      final api = ref.read(bookApiProvider);
      // [步骤 5 第二轮 | 契约 §2.2/§2.58] Rust 写入前按标签分组规则并入
      // group 并返回落库实例——书架列表消费返回值而非入参旧对象，避免
      // 书架分组标签显示未归组的陈旧 group。
      final saved = await api.addBook(book);
      state = state.copyWith(books: [...state.books, saved]);
      // [P4-2b V4] 新加入的视频书触发视频聚合分组出现
      _applyVideoGroup();
      return true;
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
      return false;
    }
  }

  /// 导入本地书籍到书架（EPUB/TXT/MOBI/PDF/UMD）
  ///
  /// 成功后将返回的书籍加入列表；
  /// 失败时异常向上抛出，由 UI 层负责提示。
  ///
  /// [批40] 导入成功后按「导入后自动上传本地书」开关异步补传 WebDAV
  /// （对齐原版 `LocalBook.autoUploadToWebDav`）：不 await、不阻断导入，
  /// 失败仅日志（服务内部兜底）。
  Future<Book> importLocalBook(String filePath) async {
    final api = ref.read(bookApiProvider);
    final book = await api.importLocalBook(filePath);
    state = state.copyWith(
      books: [...state.books.where((b) => b.bookUrl != book.bookUrl), book],
    );
    unawaited(_autoUploadImportedBook(book));
    return book;
  }

  /// 导入后自动上传书籍文件到 WebDAV（批40）
  ///
  /// 开关/配置判定与失败兜底都在 [WebDavBookUploadService] 内；此处仅
  /// 注入当前 BookApi，异常一律吞掉（不得影响导入结果）。
  Future<void> _autoUploadImportedBook(Book book) async {
    try {
      await WebDavBookUploadService(
        api: ref.read(bookApiProvider),
        settings: _settings,
      ).autoUploadAfterImport(book);
    } catch (e) {
      // 服务内部已捕获；此处为最后一道防线（如 ref 已销毁）
      debugPrint('[BookshelfNotifier] 导入后自动上传异常: $e');
    }
  }

  /// 删除书籍：调用 Rust API 后同步本地 UI 状态
  ///
  /// 注意：where 过滤是「UI 状态同步」而非「业务逻辑」
  /// [F1-hunt F3 | 2026-09-24] 同 addBook：返回写库结果，失败时 UI 列表
  /// 不变、error 置位，调用方据此提示失败（不再无条件「已移出书架」）
  Future<bool> removeBook(String bookUrl) async {
    try {
      final api = ref.read(bookApiProvider);
      await api.deleteBook(bookUrl);
      // [审查 P2-4] 书籍已删除：同步清理改名别名，避免旧书名明文残留
      // 在 SharedPreferences / 备份中，也避免已删书条目永久占位。
      await const PrivacyRecordAliasStore().removeByBookUrl(bookUrl);
      state = state.copyWith(
        books: state.books.where((b) => b.bookUrl != bookUrl).toList(),
      );
      // [P4-2b V4] 删尽视频书后视频聚合分组消失（对齐原版 show 查询动态隐藏）
      _applyVideoGroup();
      return true;
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
      return false;
    }
  }

  /// 批量设置书籍私密标记（选择模式顶栏锁图标）
  ///
  /// 返回 Rust 实际更新行数；成功后刷新私密标记与书籍列表（`isPrivate`
  /// 字段、公开书架过滤、分组计数同步），失败异常向上抛由 UI 提示。
  Future<int> setBooksPrivate(List<String> bookUrls, bool isPrivate) async {
    if (bookUrls.isEmpty) return 0;
    final api = ref.read(bookApiProvider);
    final updated = await api.setBooksPrivate(bookUrls, isPrivate);
    await ref.read(privacyContentProvider.notifier).refresh();
    await _loadBooks();
    return updated;
  }

  // ===== 展示层状态切换（不涉及数据内容变更） =====

  /// [批35] 标签内容三项（对齐参考版 `BookshelfTagContentDialog` 确认语义：
  /// 一次性写回三项并持久化）
  Future<void> setTagContent({
    required bool showCustomTags,
    required bool showSourceTags,
    required bool showWordCount,
  }) async {
    state = state.copyWith(
      showCustomTags: showCustomTags,
      showSourceTags: showSourceTags,
      showWordCount: showWordCount,
    );
    await Future.wait([
      _settings.setBookshelfShowCustomTags(showCustomTags),
      _settings.setBookshelfShowSourceTags(showSourceTags),
      _settings.setBookshelfShowWordCount(showWordCount),
    ]);
  }

  /// 设置分组模式
  // [UI_SYNC_REFACTOR T3] 批量选择（对齐参考 SelectionBottomBar 态）
  void toggleBatchMode() {
    state = state.copyWith(isBatchMode: !state.isBatchMode, selectedUrls: {});
  }

  void toggleSelect(String bookUrl) {
    final urls = {...state.selectedUrls};
    urls.contains(bookUrl) ? urls.remove(bookUrl) : urls.add(bookUrl);
    state = state.copyWith(selectedUrls: urls);
  }

  /// 与书架 UI 完全一致的当前分组可见书籍
  ///
  /// [审查 P1 误删防护] UI 过滤态用 `isBookContentLocked` 把私密未授权书
  /// 剔出可见列表；批量选择/删除必须复用同一 exclude 口径，否则全选会把
  /// 屏上不可见的私密书纳入选中，删除即误删。
  List<Book> visibleGroupBooks() {
    final privacy = ref.read(privacyNotifierProvider);
    return state.filterBooks(
      state.currentGroupBooks,
      exclude: (book) => state.isBookContentLocked(book, privacy),
    );
  }

  /// 当前可见且已选中的 URL（批量删除只允许作用于该集合）
  Set<String> get visibleSelectedUrls {
    return {
      for (final book in visibleGroupBooks())
        if (state.selectedUrls.contains(book.bookUrl)) book.bookUrl,
    };
  }

  void selectAll() {
    state = state.copyWith(
      selectedUrls: {for (final b in visibleGroupBooks()) b.bookUrl},
    );
  }

  void invertSelection() {
    final all = {for (final b in visibleGroupBooks()) b.bookUrl};
    state = state.copyWith(selectedUrls: all.difference(state.selectedUrls));
  }

  void clearSelection() {
    state = state.copyWith(selectedUrls: {});
  }

  /// 批量删除已勾选书籍（选择模式顶栏「删除」动作）
  ///
  /// [UI-fix 2.0.258] 原逐本 `deleteBook` 方案收敛为单次批量调用。
  /// [批35] 改走 `BookApi.deleteBooks(urls, deleteOriginal)`：`deleteOriginal`
  /// 为真时由 Rust 仅对本地/WebDAV 书删除原文件；文件失败不阻断记录删除。
  /// [批35b P3-5 → 书架多选对齐参考版 2026-12-27] 返回 [DeleteBooksResult]
  /// （Rust 给出的实际删除数/已不存在数/源文件删除警告）。UI 删除成功后
  /// **不再提示删除数量**（对齐参考版 onSuccess 静默）；仅当 warnings
  /// 非空（源文件被跳过/删除失败）时由调用方用 SnackBar 展示。
  ///
  /// 成功后先同步 UI 列表再重拉数据源保证与 Rust 一致；**保持选择模式**，
  /// 只把已处理的 URL（已删除或已不存在）移出选中集合（对齐参考版
  /// `BookshelfViewModel.deleteBooks`：已删书不能继续留在选中集，否则
  /// 下一次批量操作会带上幽灵 url）。记录删除失败置 `state.error` 后向上
  /// 抛出，由调用方提示（不静默假装成功）。
  ///
  /// [CI 修复 2026-12-27] 删除完成后选中集合只保留「仍然看得见并且仍然
  /// 在书架上」的已选书：除移出已删除的书外，还移出当前不可见的已选书
  /// （可见口径与 [visibleGroupBooks] 一致——过滤态下屏外的私密未授权书
  /// 等）。否则会出现「已选 N 本」计数大于 0、用户却看不到任何选中书的
  /// 不一致状态（bookshelf_filter_test「过滤态全选排除私密未授权书」守护）。
  ///
  /// [审查 P1 误删防护] 只删除「当前可见 ∩ 已选」：过滤态下屏上不可见的
  /// 选中项（私密未授权书/其他分组残留）一律不进入删除请求。
  Future<DeleteBooksResult> deleteSelectedBooks({
    bool deleteOriginal = false,
  }) async {
    final urls = visibleSelectedUrls.toList();
    if (urls.isEmpty) {
      return const DeleteBooksResult(deleted: 0, missing: 0);
    }
    try {
      final api = ref.read(bookApiProvider);
      final result = await api.deleteBooks(
        urls,
        deleteOriginal: deleteOriginal,
      );
      // [审查 P2-4] 批量删书后按 bookUrl 清理改名别名（单次读写偏好）。
      await const PrivacyRecordAliasStore().removeByBookUrls(urls);
      state = state.copyWith(
        books: state.books.where((b) => !urls.contains(b.bookUrl)).toList(),
        selectedUrls: state.selectedUrls
            .where((u) => !urls.contains(u))
            .toSet(),
      );
      await _loadBooks();
      // [CI 修复 2026-12-27] 重拉后按最新可见性收敛选中集合：只保留
      // 「仍然看得见并且仍然在书架上」的已选书——除已删除的书外，当前
      // 不可见的已选书（过滤态屏外的私密未授权书等）一并移出，避免
      // 「已选 N 本」大于 0 却看不到任何选中书的不一致状态。
      final visibleUrls = {
        for (final b in visibleGroupBooks()) b.bookUrl,
      };
      state = state.copyWith(
        selectedUrls: state.selectedUrls
            .where((u) => visibleUrls.contains(u))
            .toSet(),
      );
      return result;
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
      rethrow;
    }
  }

  /// 批量下载已勾选书籍的缓存（顶栏「下载」，对齐参考版
  /// `BookshelfViewModel.downloadBooks` + `BatchCacheDownloadUseCase`）
  ///
  /// 语义与参考版逐条对齐：
  /// - 只处理「当前可见 ∩ 已选」（与删除/计数同口径，[visibleSelectedUrls]）；
  /// - 跳过本地书（参考版 isLocal → null）与音频书（skipAudioBooks=true）；
  /// - downloadAllChapters=false 口径：start=`durChapterIndex`、
  ///   end=`totalChapterNum - 1`；章节数未知或 end<start 跳过；
  /// - 单本失败不阻断整批（逐本容错，参考版逐本 start）；
  /// - 返回成功入队本数（>0 → 「已加入缓存队列」，=0 → 「暂无任务」由 UI 提示）。
  ///
  /// 不退出选择模式、不清空选中（对齐参考版：下载后编辑态与选中集合保持）。
  Future<int> downloadSelectedBooks() async {
    final selected = visibleSelectedUrls;
    if (selected.isEmpty) return 0;
    final targets = visibleGroupBooks().where(
      (b) =>
          selected.contains(b.bookUrl) &&
          !BookType.isLocalBook(b) &&
          (b.bookType & BookType.audio) == 0,
    );
    final api = ref.read(bookApiProvider);
    var started = 0;
    for (final book in targets) {
      final total = book.totalChapterNum;
      if (total <= 0) continue;
      final start = book.durChapterIndex;
      final end = total - 1;
      if (end < start) continue;
      try {
        await api.cacheDownloadStart(book.bookUrl, start, end);
        started++;
      } catch (_) {
        // 单本失败不阻断批次（对齐参考版逐本容错语义）
      }
    }
    return started;
  }

  /// 将已勾选书籍移动到指定分组（顶栏「移入分组」，对齐参考版
  /// `BookshelfViewModel.moveBooksToGroup` → `replaceGroup` 替换语义）
  ///
  /// - 只处理「当前可见 ∩ 已选」（[visibleSelectedUrls]）；
  /// - [groupMask] 为分组位掩码（GroupSelectSheet 多选叠加结果，恒为
  ///   正数 2^n 组合位；伴生分组 -20..-24 已被面板过滤、不会出现在此），
  ///   逐本 `BookApi.setBookGroup(url, groupMask)`（与管理页同一写入口，
  ///   Rust 侧替换语义：直接写入传入值）；
  /// - 成功后重拉书籍列表并**清空选中但保持选择模式**（对齐参考版
  ///   onConfirm → MoveBooksToGroup + clearSelection，不退出编辑态）；
  /// - 失败也先重拉一次书籍列表再置 `state.error` 向上抛出（审查修复
  ///   2026-12-27：出错前逐本写入可能已部分落库，不重拉会让 UI 列表与
  ///   数据库不一致直到下一次刷新；选中集合保留，便于用户修正后重试）。
  Future<void> moveSelectedToGroup(int groupMask) async {
    final urls = visibleSelectedUrls.toList();
    if (urls.isEmpty) return;
    final api = ref.read(bookApiProvider);
    try {
      for (final url in urls) {
        await api.setBookGroup(url, groupMask);
      }
      await _loadBooks();
      state = state.copyWith(selectedUrls: const <String>{});
    } catch (e) {
      // 部分书可能已写入：重拉列表同步已落库的分组（_loadBooks 内部
      // 容错，不会二次抛出）；随后置错误并向上抛出，由 UI 提示。
      await _loadBooks();
      state = state.copyWith(error: _mapError(e));
      rethrow;
    }
  }

  void setGroupMode(GroupMode mode) {
    state = state.copyWith(groupMode: mode);
  }

  /// 进入/退出书架内搜索过滤（对齐参考版 `setSearchMode`）
  ///
  /// 退出时清空关键词；模式切换一律清空批量选择（过滤态下「已选 N 本」
  /// 与可见结果不一致会误导用户，且删除只允许作用于可见交集）。
  void setFilterMode(bool active) {
    state = state.copyWith(
      isFilterMode: active,
      filterQuery: active ? state.filterQuery : '',
      isBatchMode: active ? false : state.isBatchMode,
      selectedUrls: const <String>{},
    );
  }

  /// 更新书架内过滤关键词（输入即筛，对齐参考版 `setSearchKey`）
  ///
  /// [审查 P1 误删防护] 关键词变化后可见集合变化，旧选中可能已不可见：
  /// 立即清空 selectedUrls，避免批量摘要/删除沿用旧结果。
  void setFilterQuery(String query) {
    if (state.filterQuery == query) return;
    state = state.copyWith(filterQuery: query, selectedUrls: const <String>{});
  }

  /// 清除错误状态
  void clearError() {
    state = state.copyWith(error: null);
  }

  /// 保存拖拽后的手动排序（仅「手动排序」模式可触发）
  ///
  /// [设置批6a-1] 对齐参考版 `saveBookOrder`：升序按视觉顺序写
  /// `order = index`，降序写 `order = n - index`（刷新后仍保持同一
  /// 视觉顺序）。入参为**当前排序后的可见列表**，避免用原始
  /// `state.books` 顺序覆盖用户拖动结果。
  Future<void> saveBookOrder(
    List<Book> reordered, {
    bool descending = false,
  }) async {
    if (reordered.isEmpty) return;
    final total = reordered.length;
    final byUrl = <String, Book>{
      for (var i = 0; i < reordered.length; i++)
        reordered[i].bookUrl: reordered[i].copyWith(
          order: descending ? total - i : i,
        ),
    };
    state = state.copyWith(
      books: [for (final book in state.books) byUrl[book.bookUrl] ?? book],
    );
    try {
      await ref.read(bookApiProvider).reorderBooks([
        for (final entry in byUrl.entries)
          {'bookUrl': entry.key, 'order': entry.value.order},
      ]);
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
      await _loadBooks();
    }
  }

  // ===== 内部工具 =====

  /// 统一错误映射
  String _mapError(Object e) {
    if (e is BridgeError) return e.message;
    return e.toString();
  }
}

/// 书架 Notifier 全局 Provider
///
/// 使用方式：
/// ```dart
/// final state = ref.watch(bookshelfNotifierProvider);
/// ref.read(bookshelfNotifierProvider.notifier).refresh();
/// ```
final bookshelfNotifierProvider =
    NotifierProvider<BookshelfNotifier, BookshelfState>(BookshelfNotifier.new);
