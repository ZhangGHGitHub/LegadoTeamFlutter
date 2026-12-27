// book_info_screen.dart 的分域 part 文件（体检 §三.16 超长文件拆分，方法原样搬移）。
// extension _BookInfoLoad 承载：桥接刷新 / 重载 / 数据加载与合并。
// 同 library 内可访问 State 私有字段；生命周期（initState/dispose/build）留在主类。
part of 'book_info_screen.dart';

// ConsumerState.ref 为 protected 成员，extension 分区无法继承其访问域；
// 本文件所有方法均运行于 State 自身（this），受保护访问语义安全。
// ignore_for_file: invalid_use_of_protected_member

extension _BookInfoLoad on _BookInfoScreenState {
  void _onBridgeRefresh() {
    final signal = PlatformBridgeService.refreshSignal.value;
    if (!mounted || signal == null) return;
    if (signal == 'bookInfo' || signal == 'bookToc') {
      _reload();
    }
  }

  /// 重新加载详情（刷新/编辑后）
  void _reload() {
    if (!mounted) return;
    setState(() {
      _pageLoading = _loadedBook == null;
      _loadError = null;
      _tocLoading = false;
    });
    _loadData();
  }

  /// [审查 P2-3] 详情刷新隐式改名时登记旧名别名
  ///
  /// `mergeWebInfo(refresh: true)` 可能按书源 `ruleBookInfo.canReName` 规则
  /// 覆盖 `name/author`（规则已配置即允许覆盖；本地值为空也会补全，见
  /// [fix 20261227] 门控注释）；这类非用户显式改名同样会让
  /// readRecord/bookmarks 的「书名+作者」反查失配。更新前登记「旧书名+
  /// 旧作者 → bookUrl」，返回是否发生改名。
  Future<bool> _recordRenameAlias(Book before, Book after) async {
    if (before.name == after.name && before.author == after.author) {
      return false;
    }
    await const PrivacyRecordAliasStore().register(
      oldName: before.name,
      oldAuthor: before.author,
      bookUrl: before.bookUrl,
    );
    return true;
  }

  /// [审查 P2-3] 改名落库后刷新隐私快照，让记录/书签列表立即按新别名反查
  Future<void> _refreshPrivacyAfterRename() async {
    try {
      await ref.read(privacyContentProvider.notifier).refresh();
    } catch (e) {
      debugPrint('[隐私] 详情改名后刷新隐私快照失败（下次加载生效）：$e');
    }
  }

  /// [fix 20261227] 详情后台刷新/补全回写 DB 后通知书架通知器刷新
  /// （沿用编辑页 `_save` 与书架管理页的既有做法）。否则回写的
  /// 字数/最新章/分类等变更不会反映到书架 UI，书架与 DB 短暂不一致
  /// （重启后才对齐）。通知失败只记日志（不阻断落库主流程）；页面已
  /// 卸载时跳过（ConsumerState 的 ref 卸载后不可用）。
  Future<void> _notifyBookshelfAfterUpdate() async {
    if (!mounted) return;
    try {
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    } catch (e) {
      debugPrint('[BookInfo] 详情回写后刷新书架失败（书架下次刷新生效）：$e');
    }
  }

  /// 加载「删除提醒」开关（对齐原版 LocalConfig.deleteBookAlert）
  Future<void> _loadDeleteBookAlert() async {
    final v = await _settingsService.getDeleteBookAlert();
    if (mounted) setState(() => _deleteBookAlert = v);
  }

  /// [批9c] 私密详情进入后自动弹一次验证
  ///
  /// 只在“进入时私密 + 当前仍未授权”时弹；用户取消后不重复打扰（锁定页
  /// 仍有验证入口）。postFrame 确保 provider 组合与首帧完成后再判定。
  void _schedulePrivateAutoUnlock() {
    if (_privateAutoUnlockRequested) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _privateAutoUnlockRequested) return;
      final book = _loadedBook;
      if (book == null || !_privateByEntry) return;
      final privacy = ref.read(privacyNotifierProvider);
      final content = ref.read(privacyContentProvider);
      if (!content.loaded || !privacy.isBookLocked(book, isPrivate: true)) {
        return;
      }
      _privateAutoUnlockRequested = true;
      unawaited(
        showPrivacyUnlockDialog(
          context,
          ref,
          bookUrl: book.bookUrl,
          title: AppStrings.verifyToView,
        ),
      );
    });
  }

  Future<void> _loadData() async {
    final url = widget.effectiveBookUrl;
    // P3-6：空 bookUrl 且无路由 Book（深链/旧调用方参数缺失）时没有可加载
    // 对象，必须给终端错误态；否则 _pageLoading 永远为 true（整页骨架）。
    if (url.isEmpty && widget.book == null) {
      if (mounted) {
        setState(() {
          _pageLoading = false;
          _privacyResolved = true;
          _loadError = AppStrings.missingBookParams;
        });
      }
      return;
    }
    final sw = Stopwatch()..start();
    final api = ref.read(bookApiProvider);
    try {
      // 优先从数据库取最新记录（换源/刷新后元数据才会更新），传入对象仅兜底
      final dbBook = url.isEmpty ? null : await api.getBook(url);
      // [幽灵书修复 | 20261227] 书已删除但路由仍带旧 Book 对象进详情页
      // （如管理页删除后点按书架残留入口，验收 523 报告九-1）：DB 已无
      // 记录而书架内存态仍列着这本书 → 疑似已删除。不得继续走下方
      // 「回退路由旧对象」渲染删除前数据（旧书名/简介 + 「加书架」按钮
      // 会误导用户把已删书重新插回），提示「书籍不存在」并返回上一页。
      // 两类「未在架」不命中本分支：① 搜索/发现入口的在线书（不在书架
      // 列表，保持既有兜底渲染）；② 经本页「移出书架」移除的书（书架
      // 状态已同步移除，停留详情页显示「加书架」为既有行为）。
      //
      // [误判修复 | 20261227] getBook 返回空也可能另有原因（接口异常
      // 等），不得立即判定已删除（CI main_detail_pane_test 宽屏详情
      // pane 曾被误判关闭）：先刷新书架数据源一次再复核——刷新后书架
      // 已无此书才判定为已删除；仍列着则按修改前方式用路由对象兜底
      // 渲染，不提示、不返回。
      if (dbBook == null && widget.book != null) {
        final stillListedOnShelf = ref
            .read(bookshelfNotifierProvider)
            .books
            .any((b) => b.bookUrl == url);
        if (stillListedOnShelf) {
          await ref.read(bookshelfNotifierProvider.notifier).refresh();
          if (!mounted) return;
          final deleted = !ref
              .read(bookshelfNotifierProvider)
              .books
              .any((b) => b.bookUrl == url);
          if (deleted) {
            // [同步修复 | 20261227] 先置终端错误态（沿用上方
            // missingBookParams 的 ErrorView 做法），再提示并返回：
            // 即使 maybePop 未成功（如本页是栈中唯一页面），页面也不会
            // 继续显示删除前的旧数据。
            setState(() {
              _pageLoading = false;
              _privacyResolved = true;
              _loadError = AppStrings.bookNotExist;
            });
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(AppStrings.bookNotExist)),
            );
            Navigator.maybePop(context);
            return;
          }
          // 刷新后书架仍列着此书：getBook 返回空另有原因，不按已删除
          // 处理，落到下方「回退路由旧对象」继续渲染。
        }
      }
      // [同步修复 | 20261227] 纯 url 深链入口（路由 String 参数兼容分支，
      // 不带 Book 对象）且 DB 无记录：书不存在（已删除/无效链接）。原行为
      // book=null 令 _pageLoading 恒为 true、整页骨架无限加载；现改为
      // 终端错误态「书籍不存在」。带 Book 对象的入口（搜索/发现/书架/
      // 阅读器）不命中本分支，保持既有兜底渲染。
      if (dbBook == null && widget.book == null) {
        if (mounted) {
          setState(() {
            _pageLoading = false;
            _privacyResolved = true;
            _loadError = AppStrings.bookNotExist;
          });
        }
        return;
      }
      // DB 有记录且未打 notShelf 位才视为已入书架（对标原版 inBookshelf；
      // 搜索/发现打开的在线书会以 notShelf 临时落库，不算在书架内）
      final inShelf = BookOpenUtils.resolveInBookshelf(dbBook, widget.book);
      // 未在架时优先用路由带入的发现/搜索元数据，避免 DB 占位壳覆盖
      var book = (!inShelf && widget.book != null)
          ? widget.book!
          : (dbBook ?? widget.book);
      // [fix 2026-08-15] 未在架在线书阅读返回后 reload：dbBook 已含落库时的
      // 完整详情元数据（author/tocUrl/章节数等），而 widget.book 仅是发现列表
      // 带入的瘦壳（author 等字段为空）→ 直接覆盖会显示「未知作者/共 0 章」。
      // 用 dbBook 补全 widget.book 的空字段，保留路由实时字段优先。
      if (!inShelf && book != null && dbBook != null) {
        book = BookOpenUtils.mergeDbBook(book, dbBook);
      }
      var chapters = url.isEmpty ? <BookChapter>[] : await api.getChapters(url);
      // 书源查询一次即复用：既供菜单条件项判定，也供下方联网补全传参
      BookSource? source;
      if (book != null && _isOnlineBook(book)) {
        source = await _findSourceByOrigin(api, book.origin);
      }

      _bookSource = source;
      // [批9c] 私密事实与书籍信息一次取回后再发布：先确定是否私密，
      // 避免先渲染真实书名/封面再切成锁定态（闪烁 + 泄漏）。
      PrivacyContentSnapshot privacyContent = PrivacyContentSnapshot.empty;
      try {
        await ref.read(privacyNotifierProvider.notifier).ensureLoaded();
        privacyContent = await ref
            .read(privacyContentProvider.notifier)
            .ensureLoaded();
      } catch (e) {
        debugPrint('[BookInfo] 私密标记读取失败（按非私密继续）：$e');
      }
      final privateByEntry = book != null && privacyContent.isBookPrivate(book);
      final bookPrivate = dbBook?.isPrivate ?? book?.isPrivate ?? false;
      if (mounted) {
        setState(() {
          _loadedBook = book;
          _chapters = chapters;
          _inBookshelf = inShelf;
          _pageLoading = book == null;
          _loadError = null;
          _privateByEntry = privateByEntry;
          _bookPrivate = bookPrivate;
          _privacyResolved = true;
          // 在线书无本地目录：先上屏信息，再后台补全（对齐原版章节 LiveData 后至）
          _tocLoading = book != null && chapters.isEmpty && _isOnlineBook(book);
        });
      }
      // [批9c] 私密书籍进入详情即自动弹一次验证；取消后停在锁定页，
      // 锁定页仍有验证入口可重试。
      _schedulePrivateAutoUnlock();
      // [UI_SYNC_REFACTOR B4] 封面取色（跟随封面换肤）
      if (book != null) {
        unawaited(_extractCoverSeed(book));
        // [批3 | 审核 P0-2] 标签高亮求值（契约 §2.57；失败优雅降级为无高亮）
        unawaited(_loadTagHighlight(book));
      }
      debugPrint(
        '[BookInfo] 首屏就绪 ${sw.elapsedMilliseconds}ms '
        'name=${book?.name} chapters=${chapters.length} tocLoading=$_tocLoading',
      );

      // [UI-FIX v2.0.3 | 2026-08-06] 未入库在线书进入即联网补全目录/详情/封面 — Qoder
      // 对齐原版 BookInfoViewModel.upBook：tocUrl/详情缺失→loadBookInfo 补
      // cover/intro/tocUrl；DB 无章节→loadChapter 取目录。关键：未入库时「仅展示
      // 不落库」（对齐原版 loadChapter 在 !inBookshelf 时不写 DB）；真正落库延迟到
      // 开始阅读（见 _openReader），且以 notShelf 位标记，书架列表(list_books)过滤，不污染书架。
      if (book != null && chapters.isEmpty && _isOnlineBook(book)) {
        var b = book;
        if (source != null) {
          final sourceJson = jsonEncode(source.toJson());
          if (mounted) {
            setState(() {
              _networkLoading = true;
              _tocLoading = true;
            });
          }

          final hasTocUrl = b.tocUrl.isNotEmpty;
          final needInfo = _needCompleteInfo(b);

          try {
            if (hasTocUrl && !needInfo) {
              // 对齐原版 upBook：已有 tocUrl 且元数据齐全 → 直接 loadChapter
              chapters = await _fetchWebChaptersOnline(
                api,
                b,
                sourceJson: sourceJson,
              );
            } else if (hasTocUrl && needInfo) {
              // 详情与目录并行（tocUrl 已知，目录不必等 info）
              final tParallel = Stopwatch()..start();
              // [P2-8] 取址：当前书源详情页地址（originBookUrl 优先、空回退
              // bookUrl），避免换源后「旧源地址 + 当前书源规则」错页解析
              final infoFuture = api.webbookInfo(
                sourceJson,
                BookOpenUtils.bookFetchUrl(b),
              );
              final tocFuture = api.webbookChapters(
                sourceJson,
                BookOpenUtils.bookFetchUrl(b),
                tocUrl: b.tocUrl,
                bookName: b.name,
              );
              final results = await Future.wait([infoFuture, tocFuture]);
              debugPrint(
                '[BookInfo] 并行 info+toc ${tParallel.elapsedMilliseconds}ms',
              );
              try {
                b = BookOpenUtils.mergeWebInfo(b, results[0]);
              } catch (e) {
                debugPrint('webbookInfo 补全失败: ${_errMsg(e)}');
              }
              chapters = BookOpenUtils.parseWebChapters(results[1], b.bookUrl);
            } else {
              // tocUrl 缺失：先 info 补 tocUrl，再拉目录
              if (needInfo) {
                try {
                  final tInfo = Stopwatch()..start();
                  final infoJson = await api.webbookInfo(
                    sourceJson,
                    BookOpenUtils.bookFetchUrl(b),
                  );
                  debugPrint(
                    '[BookInfo] webbookInfo ${tInfo.elapsedMilliseconds}ms',
                  );
                  b = BookOpenUtils.mergeWebInfo(b, infoJson);
                  if (mounted) setState(() => _loadedBook = b);
                  unawaited(_extractCoverSeed(b));
                } catch (e) {
                  debugPrint('webbookInfo 补全失败，降级用原书籍继续: ${_errMsg(e)}');
                }
              }
              final tToc = Stopwatch()..start();
              if (inShelf) {
                chapters = await api.refreshToc(b.bookUrl, b.origin);
              } else {
                chapters = await _fetchWebChaptersOnline(
                  api,
                  b,
                  sourceJson: sourceJson,
                );
              }
              debugPrint(
                '[BookInfo] toc ${tToc.elapsedMilliseconds}ms '
                'chapters=${chapters.length}',
              );
            }
          } catch (e) {
            debugPrint(
              '取目录失败(bookUrl=${b.bookUrl}, origin=${b.origin}): ${_errMsg(e)}',
            );
          }
          // 目录数回填 totalChapterNum（供「目录：共 N 章」摘要行显示）
          if (chapters.isNotEmpty) {
            b = b.copyWith(totalChapterNum: chapters.length);
          }
          // 已入库书：把补全的元数据写回 DB（对标原版 inBookshelf 时 update）
          if (inShelf) {
            try {
              // [审查 P2-3] 详情刷新可能按书源元数据改写书名/作者（隐式
              // 改名）：更新前登记旧名别名，更新成功后刷新隐私快照。
              final renamed = await _recordRenameAlias(book, b);
              await api.updateBook(b);
              // [步骤 5 第二轮 | 契约 §2.2/§2.58] updateBook（及上方
              // refreshToc）在 Rust 侧可能已按标签分组规则自动并入分组，
              // 内存 b.group 仍是写入前旧快照 → 从 DB 重读并仅同步 group
              // 字段，防止详情页分组 chip 显示旧分组；重读失败不阻断主流程。
              try {
                final fresh = await api.getBook(b.bookUrl);
                if (fresh != null) b = b.copyWith(group: fresh.group);
              } catch (e) {
                debugPrint('详情回写后重读分组失败（分组 chip 暂显旧值）: $e');
              }
              if (renamed) await _refreshPrivacyAfterRename();
              // [fix 20261227] 回写 DB 后通知书架刷新，避免书架 UI 与
              // DB 短暂不一致（沿用编辑页 _save 的既有做法）。
              await _notifyBookshelfAfterUpdate();
            } catch (e) {
              debugPrint('更新书籍元数据失败: $e');
            }
          }
        }
        if (mounted) {
          setState(() {
            _loadedBook = b;
            _chapters = chapters;
            _tocLoading = false;
            _networkLoading = false;
          });
        }
        unawaited(_extractCoverSeed(b));
      } else if (book != null &&
          chapters.isNotEmpty &&
          _isOnlineBook(book) &&
          source != null) {
        // ===== [U7 | 台账 0917 批二] 章节已缓存：进入即后台刷新 bookInfo =====
        // 对齐原版进入刷新语义（upBook/刷新）：更新式合并——刷新非空值覆盖陈旧
        // 字段（kind 评分/分类/完结态、字数、最新章、封面、简介），刷新值为空
        // 时保留原值（不用空覆盖）；不阻塞首屏（DB 缓存已上屏），刷新回写后
        // 聚合行「评分 · 分类 · N章 · 字数 · 完结态」完整渲染（缺项由聚合行省略）；
        // 失败则保留现有字段，不影响已上屏内容。
        // [fix 20261227 | 对齐原版 BookInfo.kt canReName 门控] 书名/作者例外：
        // 仅书源规则 ruleBookInfo.canReName 已配置（只查非空、不求值）或本地
        // 值为空时才用书源解析值覆盖，否则保留本地值——保护用户手动修改的
        // 书名/作者不被后台刷新改回（门控实现在 mergeWebInfo 内，source 传入）。
        var b = book;
        final sourceJson = jsonEncode(source.toJson());
        if (mounted) setState(() => _networkLoading = true);
        try {
          final tInfo = Stopwatch()..start();
          // [P2-8] 根因修复：U7 后台刷新取当前书源详情页地址（originBookUrl
          // 优先、空回退 bookUrl），换源后不再「旧源地址 + 新源规则」错页
          // 解析写坏 tocUrl；守卫（mergeWebInfo refresh 守卫）保留为纵深防御
          final infoJson = await api.webbookInfo(
            sourceJson,
            BookOpenUtils.bookFetchUrl(b),
          );
          debugPrint('[BookInfo] U7 后台 info 刷新 ${tInfo.elapsedMilliseconds}ms');
          b = BookOpenUtils.mergeWebInfo(
            b,
            infoJson,
            refresh: true,
            source: source,
          );
          // 已入库书：刷新字段回写 DB（对标原版 bookDao.replace / inBookshelf
          // update）；未入库仅展示不落库（对齐原版 loadChapter !inBookshelf）
          if (inShelf) {
            try {
              final renamed = await _recordRenameAlias(book, b);
              await api.updateBook(b);
              // [步骤 5 第二轮 | 契约 §2.2/§2.58] updateBook 在 Rust 侧可能
              // 已按标签分组规则自动并入分组，内存 b.group 仍是写入前旧快照
              // → 从 DB 重读并仅同步 group 字段，防止详情页分组 chip 显示
              // 旧分组；重读失败不阻断主流程。
              try {
                final fresh = await api.getBook(b.bookUrl);
                if (fresh != null) b = b.copyWith(group: fresh.group);
              } catch (e) {
                debugPrint('U7 回写后重读分组失败（分组 chip 暂显旧值）: $e');
              }
              if (renamed) await _refreshPrivacyAfterRename();
              // [fix 20261227] 回写 DB 后通知书架刷新，避免书架 UI 与
              // DB 短暂不一致（沿用编辑页 _save 的既有做法）。
              await _notifyBookshelfAfterUpdate();
            } catch (e) {
              debugPrint('U7 刷新落库失败: $e');
            }
          }
        } catch (e) {
          debugPrint('U7 后台 info 刷新失败，保留现有字段: ${_errMsg(e)}');
        }
        if (mounted) {
          setState(() {
            _loadedBook = b;
            _networkLoading = false;
          });
        }
        unawaited(_extractCoverSeed(b));
      } else if (mounted) {
        setState(() {
          _tocLoading = false;
          _networkLoading = false;
        });
      }
      debugPrint('[BookInfo] 全量完成 ${sw.elapsedMilliseconds}ms');
      // [A4 对齐 B | 2026-09-21 裁决] openReaderImmediately（等价重构版
      // BookInfoPage(openReaderImmediately: true)）：首轮全量加载（含目录
      // 补全）完成后自动跳转阅读器——未读书单击直达正文首章；目录不可用
      // 时不自动开读（停留在详情页，仍可经「阅读」FAB 手动开读，对标重构
      // 版 currentChapters.isNotEmpty 守卫）。
      // [review 2026-09-22 硬化] 机会在首轮全量加载完成时无条件消费（置位
      // 提前到目录判定之前）：首轮目录为空也视为机会已用（停留详情页）；
      // 此后 _reload / 桥接刷新 / 菜单刷新拿到目录，不再把用户拽进阅读器
      //（旧实现在「首个目录非空的加载」触发——手点刷新补齐目录即被拽入，
      // 与注释宣称的「仅首入触发」不符）。
      final autoStartNow = widget.openReaderImmediately && !_autoStartScheduled;
      _autoStartScheduled = true;
      if (autoStartNow && _chapters.isNotEmpty && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          // [review 2026-09-22 硬化] 栈顶校验：目录未入库的在线未读书，
          // 详情页「阅读」FAB 早已可用——用户先点 FAB 进阅读器后本路由已
          // 非栈顶，此时再压第二个阅读器，返回会落在上一层阅读器，
          // 表现为「返回无反应」
          if (ModalRoute.of(context)?.isCurrent != true) return;
          // [2b-2c 复核 P3] 列表-详情右栏隐藏期间（窗口缩窄/切 Tab 过渡）
          // 不得自动开读：只有右栏实际可见时才消费自动开读机会。
          final detailScope = MainDetailPaneScope.maybeOf(context);
          if (detailScope != null && !detailScope.controller.isPaneVisible) {
            return;
          }
          final b = _loadedBook;
          if (b == null) return;
          // [批9c 回修 P2-1] 私密且未授权的详情不自动开读：先由锁定页
          // 完成验证，否则会与自动验证弹窗叠加、且前置闸门必然取消。
          if (_privateByEntry) {
            final privacy = ref.read(privacyNotifierProvider);
            final content = ref.read(privacyContentProvider);
            if (content.loaded && privacy.isBookLocked(b, isPrivate: true)) {
              return;
            }
          }
          // 续读位置仍取 durChapterIndex（未读书=0，即首章）；落库/分流
          // 逻辑与「阅读」FAB 完全一致（_openReader）。
          unawaited(_openReader(context, b, b.durChapterIndex));
        });
      }
    } catch (e) {
      debugPrint('[BookInfo] 加载失败: ${_errMsg(e)}');
      if (mounted) {
        setState(() {
          _pageLoading = false;
          _tocLoading = false;
          _loadError = _errMsg(e);
          // 判定失败不再阻塞渲染（按非私密兜底，fail-open）
          _privacyResolved = true;
        });
      }
    }
  }

  /// 提取错误信息：BridgeError 等封装类型带 message 字段，直接 `$e` 只得类型名。
  String _errMsg(Object e) {
    try {
      final m = (e as dynamic).message;
      if (m is String && m.isNotEmpty) return m;
    } catch (_) {}
    return e.toString();
  }

  /// 是否在线书籍（非本地、非 WebDAV）——仅在线书才走网络补全链路
  bool _isOnlineBook(Book book) => BookOpenUtils.isOnlineBook(book);

  /// 本地 TXT（[批43b P3-4] 统一走 `utils/txt_toc_rule.dart::isLocalTxtBook`）
  ///
  /// 拆分长章节菜单仅对本地 TXT 可见（此前误用 isLocal 导致 epub 等也显示）；
  /// 与 Rust `is_local_txt_book` 同构（本地存储 + `.txt/.text`）。
  bool _isLocalTxt(Book book) => isLocalTxtBook(book);

  /// 元数据是否需要联网补全（封面/简介/目录链接任一缺失）
  bool _needCompleteInfo(Book book) =>
      (book.coverUrl == null || book.coverUrl!.isEmpty) ||
      (book.intro == null || book.intro!.isEmpty) ||
      book.tocUrl.isEmpty;

  /// 按 origin（书源 URL）查找对应书源（供 webbookInfo/webbookChapters 传参）
  Future<BookSource?> _findSourceByOrigin(BookApi api, String origin) async {
    final key = origin.trim().replaceAll(RegExp(r'/+$'), '');
    if (_BookInfoScreenState._sourceByOriginCache.containsKey(key)) {
      return _BookInfoScreenState._sourceByOriginCache[key];
    }
    try {
      final sources = await api.getBookSources();
      for (final s in sources) {
        final u = s.bookSourceUrl.trim().replaceAll(RegExp(r'/+$'), '');
        if (u == key || s.bookSourceUrl == origin) {
          _BookInfoScreenState._sourceByOriginCache[key] = s;
          return s;
        }
      }
    } catch (e) {
      debugPrint('获取书源失败: $e');
    }
    _BookInfoScreenState._sourceByOriginCache[key] = null;
    return null;
  }

  // [P2-8 / P2-4] 详情合并（mergeWebInfo）与 DB 补全合并（mergeDbBook）逻辑
  // 已移至 BookOpenUtils（公共静态，可单测）；换源后刷新取址统一走
  // BookOpenUtils.bookFetchUrl（originBookUrl 优先、空回退 bookUrl，trim 语义
  // 对齐 Rust book_page_fetch_url），本 part 文件仅保留调用。

  /// 未入库在线书：仅网络取目录用于展示，不写 DB（对齐原版 loadChapter !inBookshelf）
  Future<List<BookChapter>> _fetchWebChaptersOnline(
    BookApi api,
    Book book, {
    String? sourceJson,
  }) async {
    final encoded =
        sourceJson ??
        jsonEncode((await _findSourceByOrigin(api, book.origin))?.toJson());
    if (encoded.isEmpty || encoded == 'null') return const [];
    // [P2-8] 取址同 webbookInfo：当前书源详情页（originBookUrl 优先）；
    // parseWebChapters 第二参仍传稳定主键 bookUrl（章节记录挂主键下）
    final chJson = await api.webbookChapters(
      encoded,
      BookOpenUtils.bookFetchUrl(book),
      tocUrl: book.tocUrl,
      bookName: book.name,
    );
    return BookOpenUtils.parseWebChapters(chJson, book.bookUrl);
  }
}
