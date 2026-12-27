// book_info_screen.dart 的分域 part 文件（体检 §三.16 超长文件拆分，方法原样搬移）。
// extension _BookInfoBuilders 承载：build 之后的各构建方法与菜单/交互处理。
// 同 library 内可访问 State 私有字段；生命周期（initState/dispose/build）留在主类。
part of 'book_info_screen.dart';

// ConsumerState.ref 为 protected 成员，extension 分区无法继承其访问域；
// 本文件所有方法均运行于 State 自身（this），受保护访问语义安全。
// ignore_for_file: invalid_use_of_protected_member

/// [R42 阶段 1] 相关书条目封面高度（5:7，宽 96 → 高 134.4，取整 134）
const double _relatedBookCoverHeight = 134;

/// [R42 阶段 2A] 角色卡宽度（对齐参考版 `CharacterEntryCard` 160dp）
const double _characterCardWidth = 160;

/// [R42 阶段 2A] 角色卡头像直径（对齐参考版 36dp 圆形）
const double _characterAvatarSize = 36;

/// [R42 阶段 2A | 2026-11-23] 角色卡单卡（契约 §2.56）
///
/// 形态逐项对齐参考版 `BookInfoScreen.kt:2241-2321` `CharacterEntryCard`：
/// - `GlassCard(width = 160dp)`，此处用 `surfaceContainerLow` 卡面 + 12dp 圆角
///   （参考版 GlassCard 圆角随主题；我方详情页卡片圆角口径为 12–15dp）；
/// - 第 1 行：36dp 圆形头像（2A 不填 `avatarUri`，恒走占位图标）+ 右侧
///   姓名（单行省略）/ 角色中文（空角色不渲染该行）；
/// - 第 2 行：tags 用 `" | "` 拼接（空则不渲染该行）；
/// - **`summary` / `personality` 不渲染**（参考版卡片同样不渲染）。
class _CharacterEntryCard extends StatelessWidget {
  const _CharacterEntryCard({required this.character});

  final BookCharacter character;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ts = Theme.of(context).textTheme;
    final roleLabel = character.roleLabel;
    final tagsText = character.tagsText;
    return SizedBox(
      width: _characterCardWidth,
      child: Material(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  // 2A 明确不做头像选择/裁剪：avatarUri 只建模不填，恒占位
                  Container(
                    width: _characterAvatarSize,
                    height: _characterAvatarSize,
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Symbols.person_rounded,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          character.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ts.labelLarge?.copyWith(
                            fontSize: 14,
                            color: cs.onSurface,
                          ),
                        ),
                        if (roleLabel.isNotEmpty)
                          Text(
                            roleLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ts.labelSmall?.copyWith(
                              fontSize: 11,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (tagsText.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  tagsText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ts.labelSmall?.copyWith(
                    fontSize: 11,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// [R42 阶段 1 | 2026-11-21] 相关书条目：封面 + 书名 + 作者（宽 96）
///
/// 形态对齐参考版 `BannerModule`（`CoilBookCover` width=96dp + 12dp 间距），
/// 文案层级与书架卡片一致（书名 12sp / 作者 11sp，均单行省略）。
///
/// **刻意不带 Hero**：参考版用「按索引唯一」的 sharedCoverKey 做共享元素
/// 过渡；本仓 Hero 标签约定为 `book-cover:<bookUrl>`，而同一本书可能同时
/// 出现在两个模块（或多条模块结果重复），同路由重复 Hero tag 会直接抛
/// 断言崩溃。相关书是次要推荐位，放弃封面飞行换稳定渲染。
class _RelatedBookTile extends StatelessWidget {
  const _RelatedBookTile({required this.book, required this.onTap});

  final Book book;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ts = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      width: 96,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            BookCover(
              coverUrl: book.coverUrl,
              bookName: book.name,
              bookAuthor: book.author,
              width: 96,
              height: _relatedBookCoverHeight,
              borderRadius: 12,
              sourceOrigin: book.origin,
            ),
            const SizedBox(height: 8),
            Text(
              book.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ts.bodySmall?.copyWith(
                fontSize: 12,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              book.author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ts.labelSmall?.copyWith(
                fontSize: 11,
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [08 元信息区对齐 | 台账 0922 修订] chips 行单项数据（分组/kind/字数）
class _MetaChipSpec {
  const _MetaChipSpec({required this.text, this.onTap, this.onLongPress});
  final String text;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
}

/// [08 元信息区对齐 | 台账 0922 修订] chips 行单项（参考 TextCard 观感）：
/// surfaceContainer 底 + onSurfaceVariant 字、圆角 8dp、内边距 横8/纵4、
/// 14sp w500（参考 labelLargeEmphasized=labelLarge+Medium）；
/// 可选点击/长按手势（kind chip 承载原标签行的搜索/JS 回调入口）
class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.spec});
  final _MetaChipSpec spec;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ts = Theme.of(context).textTheme;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        spec.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ts.labelLarge?.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
    if (spec.onTap == null && spec.onLongPress == null) return chip;
    return GestureDetector(
      onTap: spec.onTap,
      onLongPress: spec.onLongPress,
      behavior: HitTestBehavior.opaque,
      child: chip,
    );
  }
}

extension _BookInfoBuilders on _BookInfoScreenState {
  /// [批9c] 私密且未授权：整页锁定
  ///
  /// 不渲染封面/书名/作者/来源/标签/简介/操作区；只保留返回钮 + 3 条占位条
  /// + 验证入口（对齐参考版 BookInfoLockedContent 的脱敏口径）。
  Widget _buildPrivateLockedPage(BuildContext context, PrivacyState privacy) {
    final cs = Theme.of(context).colorScheme;
    return CustomScrollView(
      key: const ValueKey('bookInfoPrivateLocked'),
      slivers: [
        SliverAppBar(
          pinned: true,
          automaticallyImplyLeading: false,
          backgroundColor: cs.surface,
          elevation: 0,
          scrolledUnderElevation: 0,
          surfaceTintColor: Colors.transparent,
          leading: LegadoAppBar.shouldShowBack(context)
              ? IconButton(
                  icon: const Icon(Symbols.arrow_back_rounded),
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () => Navigator.maybePop(context),
                )
              : null,
          // 锁定态顶栏不显示任何书名
          title: const SizedBox.shrink(),
        ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: PrivateLockedPage(
            title: AppStrings.privateBookTitle,
            description: privacyLockedDescription(
              privacy,
              fallback: AppStrings.verifyToViewBookInfo,
            ),
            actionText: privacyLockedActionText(
              privacy,
              fallback: AppStrings.verifyAndView,
            ),
            header: const PrivateLockedPlaceholderBars(),
            onAction: _requestPrivateUnlock,
            onBiometric: privacy.biometricUsable
                ? _requestPrivateUnlockWithBiometric
                : null,
          ),
        ),
      ],
    );
  }

  /// [批9c] 请求解锁当前私密详情（「验证并查看」/自动弹一次）
  Future<void> _requestPrivateUnlock() async {
    final book = _loadedBook;
    if (book == null) return;
    await showPrivacyUnlockDialog(
      context,
      ref,
      bookUrl: book.bookUrl,
      title: AppStrings.verifyToView,
    );
  }

  /// [批9d] 生物快捷解锁当前私密详情（锁定页「使用生物识别」）
  Future<void> _requestPrivateUnlockWithBiometric() async {
    final book = _loadedBook;
    if (book == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final outcome = await ref
        .read(privacyNotifierProvider.notifier)
        .unlockWithBiometric(bookUrl: book.bookUrl);
    if (!mounted || outcome.isSuccess) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(outcome.userMessage)));
  }

  /// 页面主体：封面背景三档（off/off_for_default/on）+ seed 渐变 —— 内容叠层
  /// [UI_SYNC_REFACTOR B4] 对齐参考仓 BookInfoBackdrop：
  /// - on=480dp 顶部封面 + blur24 + seedOverlay(lerp(secondaryContainer,seed,0.42) α0.34)；
  /// - off=显示封面不模糊 + seed 叠加；off_for_default=全部隐藏（纯 surface）；
  /// - [G1 | 台账 0917 批六] 垂直渐变 stops 0/0.2/0.35/0.48/1：35% 起→48%
  ///   surface 渐隐至全覆盖，其下为纯 surface 底色区（明暗双态经 cs.surface 槽位）；
  ///   切换 Crossfade 800ms。
  Widget _buildPage(
    BuildContext context,
    Book book,
    List<BookChapter> chapters,
  ) {
    final cs = Theme.of(context).colorScheme;
    // [设置批6b-1 审查 P1-2] 背景封面统一受封面设置约束：
    // - useDefaultCover：按默认封面处理（走默认背景档，不加载网络封面）；
    // - 仅 WiFi + 蜂窝：背景退纯 surface、跳过封面取色；
    // - 网络封面加载成功后才叠加 seed。
    final coverSettings = coverSettingsListenable.value;
    final coverUrl = book.customCoverUrl ?? book.coverUrl;
    final hasCoverUrl = coverUrl != null && coverUrl.isNotEmpty;
    // [设备回归 P2-1] 本地换封面：详情背景同样走 Image.file；仅网络封面
    // 才受仅 WiFi 门控约束，本地文件不被网络状态拦截。
    final localPath = localCoverFilePath(coverUrl);
    final hasLocalCover = localPath != null && File(localPath).existsSync();
    final hasNetworkCover = hasCoverUrl && localPath == null;
    final hasCover =
        (hasNetworkCover || hasLocalCover) && !coverSettings.useDefaultCover;
    final isDefaultCover = !hasCover;
    final wifiBlocked =
        hasNetworkCover && coverSettings.loadOnlyOnWifi && _wifiAllowed != true;
    final showCoverBackdrop = hasCover && !wifiBlocked;
    final showNetworkBackdrop = hasNetworkCover && !wifiBlocked;
    final ui = uiSettingsListenable.value;
    final mode = isDefaultCover
        ? ui.bookInfoDefaultCoverBackground
        : ui.bookInfoNetworkCoverBackground;
    // [UI-fix v2.0.166] 虚化源降采样：σ24 下 1/3 屏宽与全尺寸视觉无差，
    // 解码+滤波开销降一个量级（进详情转场掉帧根因之一）
    final blurWidth = (MediaQuery.sizeOf(context).width / 3).round().clamp(
      120,
      480,
    );
    final seed = showCoverBackdrop ? _coverSeed : null;
    final seedOverlay = seed == null
        ? cs.secondaryContainer
        : Color.lerp(cs.secondaryContainer, seed, 0.42)!;
    // [UI_SYNC_REFACTOR R1] enableBlur 关闭时 on 档退化为不模糊显示（对齐参考仓全局开关语义）
    final useBlur = mode == 'on' && showCoverBackdrop && ui.enableBlur;
    final showBackdrop =
        !wifiBlocked && !(mode == 'off_for_default' && isDefaultCover);

    final Widget? coverBackdropImage = !showCoverBackdrop
        ? null
        : showNetworkBackdrop
        ? CachedNetworkImage(
            imageUrl: coverUrl,
            fit: BoxFit.cover,
            memCacheWidth: blurWidth,
          )
        : Image.file(
            File(localPath!),
            fit: BoxFit.cover,
            cacheWidth: blurWidth,
          );

    final Widget backdrop = !showBackdrop
        ? ColoredBox(
            key: const ValueKey('bookInfoBackdropSurface'),
            color: cs.surface,
          )
        : Stack(
            children: [
              if (showCoverBackdrop)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 480,
                  child: RepaintBoundary(
                    child: useBlur
                        ? ImageFiltered(
                            imageFilter: ImageFilter.blur(
                              sigmaX: 24,
                              sigmaY: 24,
                            ),
                            child: coverBackdropImage!,
                          )
                        : coverBackdropImage!,
                  ),
                )
              else
                ColoredBox(color: cs.surfaceContainerHighest),
              if (showCoverBackdrop)
                Positioned.fill(
                  child: ColoredBox(color: seedOverlay.withValues(alpha: 0.34)),
                ),
            ],
          );

    // [G1 | 台账 0917 批六] hero 底部渐隐：≤35% 封面完整（仅 seed 10-18% 微染），
    // 35%→48% surface 由 α0 渐隐至全覆盖（亮态融入亮 surface / 暗态融入暗
    // surface，均走 cs.surface 槽位，明暗双态天然生效），48% 以下为纯 surface
    // 底色区——信息 chips/四按钮/在读·最新/标签/简介不再透封面，对齐 ref 08
    // 「模糊封面仅占顶部约 45%（y≈870/1920 完全消失）」
    final gradient = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.2, 0.35, 0.48, 1.0],
          colors: [
            cs.surface.withValues(alpha: 0),
            seedOverlay.withValues(alpha: 0.10),
            seedOverlay.withValues(alpha: 0.18),
            cs.surface,
            cs.surface,
          ],
        ),
      ),
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        // 背景层：封面/档位/seed 变化时 Crossfade 800（对齐参考仓 tween(800)）
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 800),
          child: KeyedSubtree(
            key: ValueKey('$coverUrl|$mode|${seed?.toARGB32()}'),
            child: backdrop,
          ),
        ),
        Positioned.fill(child: gradient),
        SafeArea(
          top: false,
          // [LAYOUT_PLAN P4 收尾] 下拉 M3 化：裸 RefreshIndicator → CustomRefreshIndicator
          child: CustomRefreshIndicator(
            onRefresh: () async => _reload(),
            child: _buildBody(context, book, chapters),
          ),
        ),
        // 顶栏加载条（对标原版 refreshProgressBar.isAutoLoading）
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: TopNetworkLoadingBar(
            isLoading: _networkLoading || _tocLoading,
          ),
        ),
      ],
    );
  }

  /// P2-2 自定义按钮：SourceCallBack.callBackBtn + 中途 UI 回放
  Future<void> _onCustomButton() async {
    final book = _loadedBook;
    if (book == null) return;
    final api = ref.read(bookApiProvider);
    try {
      final r = await api.sourceCallBackBtn(
        event: 'clickCustomButton',
        bookUrl: book.bookUrl,
        bookType: book.bookType,
      );
      final actions = r['actions'];
      if (actions is List) {
        await PlatformBridgeService.instance.dispatchActions(actions);
      }
      final invoked = r['invoked'] == true;
      final jsTrue = r['jsTrue'] == true;
      if (!invoked || !jsTrue) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(
            SnackBar(content: Text(AppStrings.callbackNotHandled)),
          );
        }
      }
    } catch (e) {
      debugPrint('自定义按钮失败: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
          SnackBar(
            content: Text(AppStrings.customButtonFailedWith(errorMessage(e))),
          ),
        );
      }
    }
  }

  /// 溢出菜单处理（对标原版 BookInfoActivity.onOptionsItemSelected）
  Future<void> _handleMenu(String value) async {
    final api = ref.read(bookApiProvider);
    final book = _loadedBook;
    switch (value) {
      case 'customBtn':
        await _onCustomButton();
        break;
      case 'edit':
        // [U1 | 台账 0917] 菜单「编辑」项接通（逻辑同顶栏编辑图标：
        // 编辑保存成功 reload；顶栏图标保持仅架上书显示）
        {
          final b = book;
          if (b == null) break;
          try {
            final saved = await Navigator.pushNamed(
              context,
              AppRoutes.editBookInfo,
              arguments: b,
            );
            if (saved == true && mounted) {
              _reload();
            }
          } catch (e) {
            debugPrint('编辑书籍信息失败: $e');
            if (mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(
                SnackBar(content: Text(AppStrings.bookInfoUnavailable)),
              );
            }
          }
        }
        break;
      case 'readRecord':
        // [U1 | 台账 0917] 菜单「阅读记录」项（与详情页四图标卡同入口）
        if (!context.mounted) break;
        await Navigator.pushNamed(context, AppRoutes.readRecord);
        break;
      case 'readRecordDisabled':
        // [批35] 书籍级阅读记录开关（对齐参考版
        // `BookInfoViewModel.toggleReadRecordDisabled`）：单列 UPDATE，
        // 返回更新后的整书；失败提示，不假装成功。
        if (book == null) return;
        try {
          final updated = await api.setReadRecordDisabled(
            book.bookUrl,
            !book.disableReadRecord,
          );
          if (!mounted) return;
          setState(() => _loadedBook = updated);
          _snack(
            updated.disableReadRecord
                ? AppStrings.bookReadRecordDisabled
                : AppStrings.bookReadRecordRestored,
          );
        } catch (e) {
          // BridgeError 未覆写 toString，须取 message 才能给出可读原因
          if (mounted) {
            _snack(
              AppStrings.operationFailedWith(
                e is BridgeError ? e.message : '$e',
              ),
            );
          }
        }
        break;
      case 'refresh':
        // 对齐原版：刷新即含目录更新（在线书走 refreshToc，本地书仅重加载）
        if (book != null && _isOnlineBook(book)) {
          await _refreshToc();
        } else {
          _reload();
        }
        break;
      case 'copyBookUrl':
        if (book != null) {
          await ref
              .read(bookApiProvider)
              .sourceCallBackBtn(
                event: 'clickCopyBookUrl',
                bookUrl: book.bookUrl,
                bookType: book.bookType,
                result: book.bookUrl,
              );
          await Clipboard.setData(ClipboardData(text: book.bookUrl));
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(AppStrings.bookUrlCopied)));
          }
        }
        break;
      case 'copyTocUrl':
        if (book != null) {
          await ref
              .read(bookApiProvider)
              .sourceCallBackBtn(
                event: 'clickCopyTocUrl',
                bookUrl: book.bookUrl,
                bookType: book.bookType,
                result: book.tocUrl,
              );
          await Clipboard.setData(ClipboardData(text: book.tocUrl));
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(AppStrings.tocUrlCopied)));
          }
        }
        break;
      case 'canUpdate':
        if (book == null) return;
        // 对齐原版 menu_can_update：内存切换，在架时 saveBook；关闭时清除 updateError
        // — Cursor UI
        final toggledCanUpdate = applyBookInfoCanUpdateToggle(
          book,
          inBookshelf: _inBookshelf,
        );
        setState(() => _loadedBook = toggledCanUpdate);
        if (_inBookshelf) {
          await api.updateBook(toggledCanUpdate);
          if (mounted) _reload();
        }
        break;
      case 'splitLongChapter':
        if (book == null) return;
        // splitLongChapter 存于 ReadConfig；对齐原版 toggle 后 loadBookInfo 重载目录
        // — Cursor UI
        final cfg = book.readConfig ?? const ReadConfig();
        final toggledSplit = book.copyWith(
          readConfig: cfg.copyWith(splitLongChapter: !cfg.splitLongChapter),
        );
        if (_inBookshelf) {
          await api.updateBook(toggledSplit);
        } else {
          setState(() => _loadedBook = toggledSplit);
        }
        if (mounted) {
          if (!_inBookshelf) {
            _snack(AppStrings.splitLongChapterTakesEffectAfterShelf);
          } else {
            _reload();
          }
        }
        break;
      case 'log':
        // [UI-fix v2.0.1 | 2026-08-06] 日志菜单接通 AppLogScreen（对标原版 menu_log → AppLogDialog） — Qoder
        Navigator.pushNamed(context, AppRoutes.appLog);
        break;
      case 'togglePrivate':
        // [批9c] 标记/取消单本私密（对齐参考版 BookInfoViewModel.toggleBookPrivate）
        //
        // 当前态一律以**最新 getBook** 为准（widget.book 可能是发现/搜索
        // 带入的陈旧瘦壳，直接取反会把已私密的书写回 false）。
        final b = _loadedBook;
        if (b == null) break;
        if (!ref.read(privacyNotifierProvider).hasPassword) {
          _snack(AppStrings.setPasswordInPrivacyFirst);
          break;
        }
        try {
          final latest = await api.getBook(b.bookUrl) ?? b;
          final target = !latest.isPrivate;
          await api.setBooksPrivate([b.bookUrl], target);
          // 私密标记 → 书架过滤/卡片锁定同步
          await ref.read(privacyContentProvider.notifier).refresh();
          // 最新记录可能为空（未入库/并发删除）：用本地目标态兜底合并，
          // 避免菜单文案与锁态读陈旧 isPrivate 快照而分叉。
          final refreshed = await api.getBook(b.bookUrl) ?? latest;
          if (!mounted) break;
          setState(() {
            _loadedBook = refreshed.copyWith(isPrivate: target);
            _bookPrivate = target;
            // 标记私密后当前页立即按「未授权」锁定（若 verifyOnOpenBook
            // 开启且本页无授权）；取消私密立即恢复详情。这里只同步
            // _privateByEntry，不触发自动验证弹窗——标记动作本身不再弹；
            // 同时消费本页自动验证机会，避免后续 reload 再弹一次。
            _privateByEntry = target;
            if (target) _privateAutoUnlockRequested = true;
          });
          await ref.read(bookshelfNotifierProvider.notifier).refresh();
          if (mounted) {
            _snack(target ? AppStrings.markedPrivate : AppStrings.unmarkedPrivate);
          }
        } catch (e) {
          if (mounted) {
            _snack(
              AppStrings.operationFailedWith(
                e is BridgeError ? e.message : '$e',
              ),
            );
          }
        }
        break;
      case 'login':
        // [UI-fix v2.0.2 | 2026-08-06] 登录接通书源登录链路（V2 动态协议/旧版凭据页） — Qoder
        await _loginSource();
        break;
      case 'top':
        // [UI-fix v2.0.2 | 2026-08-06] 置顶接通 topBook FFI（对标原版 topBook） — Qoder
        await _topBook();
        break;
      case 'clearCache':
        // [UI-fix v2.0.2 | 2026-08-06] 清缓存接通 clearCache FFI — Qoder
        await _clearCache();
        break;
      case 'cacheDownloads':
        // [UI-fix v2.0.16 | 2026-08-10] 缓存下载队列页（对齐原版 CacheActivity）— Reasonix
        if (!context.mounted) break;
        await Navigator.pushNamed(context, AppRoutes.cacheDownloads);
        break;
      case 'deleteAlert':
        // [UI-fix v2.0.3 | 2026-08-08] 删除提醒开关持久化（对齐原版
        // LocalConfig.deleteBookAlert：删除/移出书籍时是否弹确认框） — Qoder
        final next = !_deleteBookAlert;
        await _settingsService.setDeleteBookAlert(next);
        if (mounted) setState(() => _deleteBookAlert = next);
        break;
      case 'bookVariable':
        // [UI-fix v2.0.3 | 2026-08-09] 设置书籍变量接通保存链路（Task #39
        // §5.11-4，对齐原版 BookInfoActivity.setBookVariable + setVariable
        // 的 bookUrl 分支：putCustomVariable + saveBook） — Qoder
        await _setBookVariable();
        break;
      case 'sourceVariable':
        // [Task #63 冻结 / #64-65 实现 | 2026-08-10] 设置源变量接通（台账 §5.11-3，对齐原版
        // BookInfoActivity.setSourceVariable + setVariable 的 source 分支：
        // bookSource.setVariable 后保存） — Qoder
        await _setSourceVariable();
        break;
      case 'updateTask':
        // [UI-fix v2.0.3 | 2026-08-09] 创建书籍更新任务接通（Task #39
        // §5.11-2，对齐原版 BookInfoActivity.openBookUpdateTask：
        // findBookUpdateTask 已存在→编辑，否则 buildBookUpdateTask 新建） — Qoder
        await _openBookUpdateTask();
        break;
      case 'upload':
        // [Task #52 | 2026-08-10] §5.11-1：上传至远程接通（对齐原版
        // BookInfoActivity.menu_upload → RemoteBookWebDav.upload：
        // WebDav PUT 本地书籍文件 → book.origin = webDavTag+putUrl → update） — Qoder
        await _uploadToRemote();
        break;
      case 'group':
        // [B1 形态对齐 | full-stack-engineer + UI]「分组」由操作宫格收纳进
        // 顶栏 ⋮ 菜单，复用既有 _showChangeGroup（行为不变）
        await _showChangeGroup();
        break;
      default:
        _todo(value);
        break;
    }
  }

  /// 未移植功能提示（占位项，待后续版本对齐原版）
  void _todo(String value) {
    final feature = value;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(
      SnackBar(content: Text(AppStrings.featureSupportedLater(feature))),
    );
  }

  /// 设置源变量（Task #63 冻结 / #64-65 实现，台账 §5.11-3，对齐原版 BookInfoActivity
  /// setSourceVariable + setVariable 的 source 分支）
  ///
  /// 原版语义：
  /// - 书源不存在时 toast「书源不存在」直接返回（菜单层已按 hasSource 隐藏，
  ///   此处为二次防护，对齐原版 setSourceVariable 的 source==null 分支）
  /// - 说明文案对齐 getDisplayVariableComment：书源 variableComment
  ///   非空优先展示，否则用默认文案
  /// - 输入框预填当前书源 variable；确认后 setSourceVariable（空串=清除）
  ///   单列 UPDATE 写库，成功后 Toast + 刷新本地书源状态
  Future<void> _setSourceVariable() async {
    final api = ref.read(bookApiProvider);
    final source = _bookSource;
    if (source == null) {
      _snack(AppStrings.sourceNotExist);
      return;
    }
    // 说明文案（对齐原版 getDisplayVariableComment：书源注释优先）
    final srcComment = (source.variableComment ?? '').trim();
    final comment = srcComment.isNotEmpty
        ? srcComment
        : AppStrings.sourceVariableHint;
    // 输入框预填当前书源 variable（对齐原版 source.getVariable 初值；
    // 评审 C1 后 variable 为非空串，无需 ?? 兼容）
    // [Task #70 D1 修复 | 2026-08-10] 重构为自持 StatefulWidget 对话框
    //（_TextPromptDialog 范式）：原实现 controller 在外部作用域创建 +
    // pop 后立即 dispose，退场动画期间触发 _dependents.isEmpty 断言 +
    // OverlayEntry Duplicate GlobalKey 红屏；现 controller 生命周期
    // 绑定对话框子树，确定按钮先取值再 pop 回传 — Qoder
    final input = await showDialog<String>(
      context: context,
      builder: (ctx) => _VariableDialog(
        title: AppStrings.sourceSetVariable,
        comment: comment,
        initialText: source.variable,
      ),
    );
    // 取消（pop 无值）不保存；确定恒保存，空串=清除（对齐原版 setVariable）
    if (input == null || !mounted) return;
    try {
      // 单列 UPDATE 语义（契约 §2.3）：仅改 variable 列，空串=清除；
      // 规避 updateBookSource 全行更新覆盖其它字段的风险
      await api.setSourceVariable(source.bookSourceUrl, input);
      if (!mounted) return;
      // 刷新本地书源状态（重载页面数据，书源查询自然带出新 variable；
      // 评审 C1：variable 非空串语义，空串即已清除，不再传 null）
      setState(() {
        _bookSource = source.copyWith(variable: input);
      });
      _reload();
      _snack(
        input.isEmpty ? AppStrings.sourceVariableCleared : AppStrings.sourceVariableSaved,
      );
    } catch (e) {
      debugPrint('设置源变量失败: $e');
      if (mounted) {
        _snack(AppStrings.sourceSetVariableFailed(_errMsg(e)));
      }
    }
  }

  /// 上传至远程（Task #52 §5.11-1，对齐原版 RemoteBookWebDav.upload）
  ///
  /// 原版语义（BookInfoActivity.menu_upload → upLoadBook）：
  /// - 仅本地书可见（isLocal = localTag 或 webDavTag，菜单已限定）
  /// - 已有远程地址时先确认（sure_upload），否则直接上传
  /// - WebDav PUT 本地书籍文件到远程 books 目录（rootBookUrl + originName）
  /// - 成功后 book.origin = `webDav::<完整远程 URL>`（默认服务器无
  ///   serverID 后缀，对齐原版 CustomUrl 序列化），并刷新 lastCheckTime
  Future<void> _uploadToRemote() async {
    final api = ref.read(bookApiProvider);
    final book = _loadedBook;
    if (book == null) return;
    // 防御：仅本地书支持上传（在线书无本地文件，按原版语义不支持）
    if (_isOnlineBook(book)) {
      _snack(AppStrings.uploadToRemoteLocalOnly);
      return;
    }
    // 前置：读取已保存的 WebDAV 配置（复用 SyncNotifier 既有配置链路）
    final syncNotifier = ref.read(syncNotifierProvider.notifier);
    await syncNotifier.loadConfig();
    if (!mounted) return;
    final sync = ref.read(syncNotifierProvider);
    if (!sync.isConfigured) {
      // 未配置 → 提示并引导跳转 WebDAV 设置（对齐原版「未配置webDav」异常提示）
      await _showWebDavNotConfiguredDialog();
      return;
    }
    // 已有远程地址 → 确认是否覆盖（对齐原版 sure_upload 对话框）
    if (BookType.isWebDavOrigin(book.origin)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(AppStrings.noticeTitle),
          content: Text(AppStrings.webdavUrlExistsConfirm),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(AppStrings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(AppStrings.confirm),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    // [批40] 远端路径/文件名与「导入后自动上传」共用同一实现
    // （`WebDavBookUploadService`：books/<originName> + origin 回写）
    final uploader = WebDavBookUploadService(api: api);
    final target = await uploader.resolveTarget();
    if (!mounted) return;
    if (target == null) {
      await _showWebDavNotConfiguredDialog();
      return;
    }
    _snack(AppStrings.uploadingToRemote);
    // [Task #55 F9 | 2026-08-10] 上传与 origin 回写分两阶段（批40 收敛到
    // 服务层）：回写失败时提示「上传成功但保存记录失败」而非误报「上传失败」
    try {
      await uploader.uploadBook(book: book, target: target);
    } on WebDavBookUploadException catch (e) {
      debugPrint('上传至远程失败(${e.stage}): ${e.cause}');
      if (!mounted) return;
      _snack(
        e.stage == WebDavBookUploadStage.upload
            ? AppStrings.uploadFailedWith(_errMsg(e.cause))
            : AppStrings.uploadSavedRecordFailed,
      );
      return;
    }
    if (!mounted) return;
    _reload();
    _snack(AppStrings.uploadToRemoteSuccess);
  }

  /// WebDAV 未配置引导对话框（确认后跳转 WebDAV 设置页）
  Future<void> _showWebDavNotConfiguredDialog() async {
    final goSettings = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.webdavNotConfiguredTitle),
        content: Text(AppStrings.webdavNotConfiguredDesc),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppStrings.goToSettings),
          ),
        ],
      ),
    );
    // 异步对话框返回后先检查 mounted，再跳转
    if (goSettings == true && mounted) {
      Navigator.pushNamed(context, AppRoutes.webdavSettings);
    }
  }

  /// SnackBar 轻提示（统一入口）
  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// 设置书籍变量（对齐原版 setBookVariable + setVariable 的 bookUrl 分支）
  ///
  /// 弹输入对话框（含说明文案，对齐原版 VariableDialog 的 comment 展示：
  /// 书源 variableComment 非空优先，否则用默认提示），确认后把变量
  /// 写入 Book 并经 update_book 保存。
  ///
  /// [fix Task#45 | 2026-08-09] 对齐原版 BaseBook.putCustomVariable /
  /// getCustomVariable 语义（M4）：variable 为 JSON Map 串，自定义变量
  /// 挂 "custom" 键；输入框初值取 map['custom']，保存时回写该键
  /// （空输入移除键）后 jsonEncode 整体写回。另补原版 inBookshelf
  /// 守卫（M5）：非在架时不 saveBook，避免 upsert 进 books 表 — Qoder
  ///
  /// 防坑：update_book 为全行 UPDATE，保存前必须基于从库中读回的完整
  /// Book 对象（含 readConfig 等字段）仅修改 variable 后回写，
  /// 禁止用页面缓存的不完整对象覆盖。
  Future<void> _setBookVariable() async {
    final api = ref.read(bookApiProvider);
    final book = _loadedBook;
    final source = _bookSource;
    if (book == null || source == null) {
      _snack(AppStrings.sourceNotExist);
      return;
    }
    // 说明文案（对齐原版 getDisplayVariableComment：书源注释优先）
    final srcComment = (source.variableComment ?? '').trim();
    final comment = srcComment.isNotEmpty
        ? srcComment
        : AppStrings.bookVariableHint;
    // 输入框初值：解析 variable JSON Map 取 custom 键（解析失败视为空 Map）
    final customInit = _parseVariableMap(book.variable)['custom'];
    // [Task #70 D1 修复 | 2026-08-10] 同 _setSourceVariable：重构为自持
    // StatefulWidget 对话框，消除外部 controller 提前 dispose 隐患 — Qoder
    final input = await showDialog<String>(
      context: context,
      builder: (ctx) => _VariableDialog(
        title: AppStrings.setBookVariable,
        comment: comment,
        initialText: customInit?.toString() ?? '',
      ),
    );
    if (input == null || !mounted) return;
    // 原版 inBookshelf 守卫：仅在架时 saveBook，否则无条件 updateBook
    // 会把非在架书 upsert 进 books 表（M5）
    if (!_inBookshelf) {
      _snack(AppStrings.addToShelfFirst);
      return;
    }
    try {
      // 从库中读回完整 Book（含 readConfig 等）仅改 variable 后回写
      final full = await api.getBook(book.bookUrl) ?? book;
      // putCustomVariable 语义：其余键原样保留，仅回写 custom 键
      final varMap = _parseVariableMap(full.variable);
      if (input.isEmpty) {
        varMap.remove('custom');
      } else {
        varMap['custom'] = input;
      }
      await api.updateBook(full.copyWith(variable: jsonEncode(varMap)));
      if (!mounted) return;
      _reload();
      _snack(AppStrings.bookVariableSaved);
    } catch (e) {
      debugPrint('保存书籍变量失败: $e');
      if (mounted) _snack(AppStrings.bookVariableSaveFailed);
    }
  }

  /// 解析 variable 为可变 Map（非法/空串视为空 Map，
  /// 对齐原版 getVariableMap 解析失败回落空表的容错）
  Map<String, dynamic> _parseVariableMap(String? variable) {
    final raw = (variable ?? '').trim();
    if (raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // 解析失败视为空 Map
    }
    return <String, dynamic>{};
  }

  /// 创建书籍更新任务（对齐原版 openBookUpdateTask）
  ///
  /// 先经 findBookUpdateTask 查该书是否已有更新任务：
  /// - 已存在 → 携 editTaskId 跳转 AutoTaskScreen 定位并进入该任务编辑；
  /// - 不存在 → 用 buildBookUpdateTask 构建默认任务（任务名对齐原版
  ///   auto_task_book_update_name：更新 %s），携 newTask 进入创建流程。
  Future<void> _openBookUpdateTask() async {
    final book = _loadedBook;
    if (book == null) return;
    final notifier = ref.read(autoTaskNotifierProvider.notifier);
    // findBookUpdateTask 基于 notifier 内任务列表匹配，先静默加载确保最新
    await notifier.loadTasks(silent: true);
    if (!mounted) return;
    final existing = await notifier.findBookUpdateTask(
      bookUrl: book.bookUrl,
      bookName: book.name,
      bookAuthor: book.author,
    );
    if (!mounted) return;
    if (existing != null) {
      final id = existing['id']?.toString() ?? '';
      await Navigator.pushNamed(
        context,
        AppRoutes.autoTasks,
        arguments: <String, dynamic>{'editTaskId': id},
      );
      return;
    }
    final built = await notifier.buildBookUpdateTask(
      bookUrl: book.bookUrl,
      bookName: book.name,
      bookAuthor: book.author,
      // [fix Task#45 | 2026-08-09] 文案对齐原版 auto_task_book_update_name
      // （「更新 %s」含空格）— Qoder
      name: AppStrings.updateTaskName(book.name),
    );
    if (!mounted) return;
    if (built == null) {
      _snack(AppStrings.createTaskFailed);
      return;
    }
    await Navigator.pushNamed(
      context,
      AppRoutes.autoTasks,
      arguments: <String, dynamic>{'newTask': built},
    );
  }

  Widget _buildBody(
    BuildContext context,
    Book book,
    List<BookChapter> chapters,
  ) {
    final cs = Theme.of(context).colorScheme;
    // [08 元信息区元素集对齐 | 台账 0922 修订] 版块顺序对齐参考 08：
    // ① chips 行（分组 chip 条件显示 + kind chips + 字数，TextCard 观感）→
    // ②四按钮卡 → ③在读/最新/共N章三行块 → ④简介（面板内）。
    // 参考 08 无独立「目录：」行、「分组：」行、「🏷️ 标签行」——三行均已
    // 移除/收编：分组信息入 ① chips 行（仅当书有非空分组；无分组不显示
    // 「未分组」，参考 groupNames 非空才渲染分组 chip）；目录入口保留于
    // ②「查看目录」卡；kind 信息即 ① chips 行逐项（原 🏷️ 行承载的逐 tag
    // 点击搜索/长按 JS 回调迁至 chip 手势，功能不丢）。章数不入 chips，
    // 由 ③「共 N 章」行承载（参考同源：章数只出现在共 N 章行）。
    final kinds = _buildKindLabels(book);
    // [批3 | 审核 P0-2] 标签高亮求值结果（契约 §2.57）：highlighted 非空时
    // chip 行只渲染 regular 标签、高亮组另成一行（对齐参考版
    // BookInfoScreen.kt:1343-1356 两条独立 if 链）；降级为 null 时
    // chipKinds = kinds（照旧渲染全部标签，既有行为不变）。
    final tagEval = _tagEvaluation;
    final hasHighlight = tagEval != null && tagEval.highlighted.isNotEmpty;
    final chipKinds = hasHighlight ? tagEval.regular : kinds;
    // [UI-fix v2.0.6 | 2026-08-08] 移除详情页内嵌「搜索章节」框与完整章节列表，
    // 对齐原版 activity_book_info（详情页不含目录列表，目录由 tv_toc_view 跳转
    // 独立 TocActivity 查看）。详情页仅保留封面卡 + 信息面板（含目录行显示当前
    // 章节名 + 查看目录按钮）。封面虚化背景层（见 _buildPage）仅透过顶部透明的
    // _buildHeader 封面区显现；信息面板起铺不透明 cs.surface 盖住虚化，底部用
    // SliverFillRemaining 续铺纯色，避免短内容时下方透出虚化封面。 — Qoder
    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        // [UI_SYNC_REFACTOR B4] 折叠顶栏（对标参考仓 BookInfoTransparentTopAppBar
        // 双态：顶部全透明 / 下滑 surfaceContainer 玻璃色；collapsedFraction 由
        // 滚动监听驱动，actions 经 TopBarActionStyler 统一注入样式）
        ValueListenableBuilder<double>(
          valueListenable: _topCollapse,
          builder: (context, t, _) {
            final topStyle = uiSettingsListenable.value.topBarButtonStyle;
            final topMerge = uiSettingsListenable.value.mergeTopBarActions;
            final barColor = Color.lerp(
              Colors.transparent,
              cs.surfaceContainer,
              t,
            );
            final fg = Color.lerp(cs.onPrimary, cs.onSurface, t);
            // [PARITY C1 D10] 三钮裸图标：参考 08 顶栏铅笔/分享/⋮ 为 hero 图上
            // 的裸图标（无圆形容器底，深色描边）；我方原为 tonal 圆钮
            // （surfaceContainerHigh 底）。→ 动作区强制 plain（复用书架页
            // actionsStyle: plain 机制，仅本详情页），并单独注入 onSurface
            // 前景：顶栏透明期 foregroundColor=onPrimary（近白）在浅色 hero
            // 上不可见，参考为深色图标。leading 返回钮仍走 glass 圆底（参考同）。
            final actionsFg = cs.onSurface;
            return SliverAppBar(
              pinned: true,
              automaticallyImplyLeading: false,
              backgroundColor: barColor,
              elevation: 0,
              scrolledUnderElevation: 0,
              surfaceTintColor: Colors.transparent,
              foregroundColor: fg,
              iconTheme: IconThemeData(color: fg),
              actionsIconTheme: IconThemeData(color: actionsFg),
              leading: LegadoAppBar.shouldShowBack(context)
                  ? TopBarActionStyler.styleActions(
                      context,
                      [
                        IconButton(
                          icon: const Icon(Symbols.arrow_back_rounded),
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).backButtonTooltip,
                          onPressed: () => Navigator.maybePop(context),
                        ),
                      ],
                      style: t < 0.5 ? TopBarButtonStyle.glass : topStyle,
                      merge: false,
                    ).first
                  : null,
              // 折叠后展示书名（对齐参考仓 TransparentTopAppBar title=书名）
              title: t > 0.5
                  ? Text(
                      book.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : null,
              // [PARITY C1 D10] 动作三钮固定 plain（参考=裸图标）；merge 仍随
              // 用户设置（与书架页 plain 机制一致）
              actions: TopBarActionStyler.styleActions(
                context,
                _buildTopBarActions(),
                style: TopBarButtonStyle.plain,
                merge: topMerge,
              ),
            );
          },
        ),
        // 头部两栏（封面左置 110×160 + 信息右置；[U10-U12] 版块顺序重排后
        // 头部仅保留两栏，标签行/在读最新块/聚合行按参考序独立成 sliver）
        SliverToBoxAdapter(child: _buildHeader(context, book, chapters)),
        // [批3 | 审核 P0-2] 高亮标签行（契约 §2.57）：highlighted 非空时
        // 在 chips 行上方额外渲染「每组标题小字 + 命中标签」行（对齐参考版
        // HighlightTagRow.kt）；降级/无规则不渲染。
        if (hasHighlight)
          SliverToBoxAdapter(
            child: _buildHighlightTagRow(context, tagEval.highlighted),
          ),
        // [08 元信息区对齐 | 台账 0922 修订] ① chips 行：分组 chip（条件）+
        // kind chips + 字数 chip（对标参考 BookInfoHeader LazyRow/TextCard；
        // 整行无数据不渲染；章数项已去除——由 ③「共 N 章」行承载）
        // [批3] 有高亮时 kind chips 只渲染 regular 标签（chipKinds）。
        SliverToBoxAdapter(child: _buildKindChipRow(context, book, chipKinds)),
        // ② 操作宫格（B1：四宫格：已在书架/查看目录/书源/阅读记录；
        // 「分组」收进 ⋮ 菜单）[PARITY C1 D2] 卡片行紧随 ① 信息行
        SliverToBoxAdapter(child: _buildActionCards(context, book)),
        // [U10 | 台账 0917 批三] ③ 在读/最新/共N章 三行块（原置于四按钮
        // 之前，参考 08 排在四按钮之后；U9 在读/最新行 + D4 共N章单行，
        // 缺数据行不渲染，共N章行恒渲染）
        SliverToBoxAdapter(
          child: Column(
            // 原头部 Column 为 start 对齐，此处保持逐行自带左距 13dp
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ..._buildReadLatestLines(context, book, chapters),
              Padding(
                padding: const EdgeInsets.fromLTRB(13, 12, 16, 0),
                child: _buildChapterStatLine(context, book, chapters),
              ),
            ],
          ),
        ),
        // [UI_SYNC_REFACTOR S3] Characters/RelatedBooks 区块骨架（已授权；
        // 数据链需后端调研——见 UI_ONE_TO_ONE_CLONE_PLAN_20260905.md §〇，
        // 无数据时整段隐藏=缺省降级）
        ..._buildCharactersSection(context, book),
        ..._buildRelatedBooksSection(context, book),
        // ④ 简介面板（[08 元信息区对齐 | 台账 0922 修订] 原 ④ 标签行 /
        // ⑥ 分组行 / 目录行已移除或收编入 ① chips 行，面板内仅余简介；
        // 书名/作者/来源两栏区在 _buildHeader）
        SliverToBoxAdapter(child: _buildSummaryPanel(context, book)),
        // [批3 P1-3 余项] webFile 书「下载并导入文件」列表（目录区位置；
        // 对齐原版 showWebFileDownloadAlert 列表形态，非 webFile 书不渲染）
        ..._buildWebFileSection(context, book),
        // 底部续铺纯色：内容不足一屏时填满剩余视口，避免透出封面虚化层
        SliverFillRemaining(
          hasScrollBody: false,
          child: Container(color: cs.surface),
        ),
        // [LAYOUT_MOTION_AUDIT L3] 底部避让 88dp（FAB）+ 120dp：内容尾部留白防遮挡
        const SliverToBoxAdapter(child: SizedBox(height: 88 + 120)),
      ],
    );
  }

  /// 顶部头部区（B1 形态对齐：参考版「封面左置 + 信息右置」两栏）
  /// - 左：110×160 圆角 3 封面卡（点击换封面 / 长按预览大图行为不变）
  /// - 右：信息列（书名 titleLarge 加粗 / 作者 / 来源=书源名，交互行为不变）
  /// - [U10-U12 | 台账 0917 批三] 标签行/在读最新块/聚合行不再置于头部，
  ///   按参考 08 版块序独立成 sliver（_buildBody 中 ①③④ 位）
  /// — full-stack-engineer + UI
  Widget _buildHeader(
    BuildContext context,
    Book book,
    List<BookChapter> chapters,
  ) {
    final topPadding = MediaQuery.paddingOf(context).top + kToolbarHeight + 8;
    final cs = Theme.of(context).colorScheme;
    final ts = Theme.of(context).textTheme;
    // [U6 | 台账 0917 批二] 双（深+浅）柔阴影：去掉信息列浅底卡后，书名/作者/
    // 书源直排于 hero（参考 08 无卡底），此阴影保证任意（亮/暗）封面 hero 下
    // 深色文字对比可读（深色阴影压亮底、浅色光晕托暗底）
    // [F1 | 台账 0917 08 批] 强化为「深色文字 + 白色柔光」保底组合（历史）
    // [G3 | 台账 0917 批六] 改「深色为主」：三行文字保持完全不透明 onSurface
    // （亮态 hero 上即纯黑书名，对齐 ref 08 PIL 实测墨 L≤17）；深阴影升为
    // 主保障 α0.60/blur6/offset(0,1.5) 压亮底；白色柔光降权至 α0.25/blur12
    // 仅作暗 hero / 暗色主题保险，避免强白晕冲淡深色高对比观感
    final heroTextShadows = const [
      Shadow(color: Color(0x99000000), blurRadius: 6, offset: Offset(0, 1.5)),
      Shadow(color: Color(0x40FFFFFF), blurRadius: 12),
    ];
    // [U10 | 台账 0917 批三] 版块重排后头部以两栏收尾，底距 12→4：
    // 与 ① 聚合行 top 8 合成 12dp 间隙（原 12dp 底距随移出的版块移除）
    return Padding(
      padding: EdgeInsets.only(top: topPadding, bottom: 4),
      child: Column(
        // [PARITY C1 D6] 信息流左对齐（参考 08：各信息行随封面左缘起排）；
        // Column 默认 center 会使收缩行居中 → start。
        // [U10-U12] 标签行/在读最新块/聚合行已移出头部（见 _buildBody 版块序）
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 两栏：封面左置 + 右侧信息列
          // [U2 | 台账 0917] 封面回缩至原版 XML 尺寸 110×160dp（ref 08 PIL
          // 实测 337×469px≈112×156dp，圆角 2-3dp）；左距 13dp、与右侧
          // 信息列间隙 17dp（PIL 实测 39-40px/52px），信息列垂直居中
          // （参考版书名顶距封面顶 44.7dp≈160dp 封面内居中，对齐参考位置）
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // [设置批6b-1] 封面阴影/描边跟随「封面设置」：移除此前
                // 硬编码的 elevation 8 与 1px 描边，改由 BookCover 按
                // `showShadow` 绘制 4dp 阴影、按 `showStroke` 绘制文字描边
                //（参考版 CoilBookCover 无固定封面边框）。
                GestureDetector(
                  // 对齐原版 ivCover 点击换封面 / 长按预览大图 — Cursor UI
                  onTap: () => _openChangeCover(book),
                  onLongPress: () => _previewCover(book),
                  // [LAYOUT_PLAN P4] 外层 Hero 接管过渡，flightShuttle 走全局
                  // coverFlightShuttleBuilder（内层 heroTag 置空防嵌套），
                  // tag 统一 book-cover:
                  // [Hero 冲突修复 | 20261227] 双护栏（2.0.529 验收七-1 同型
                  // 崩溃的机制性预防）：
                  // 1. tag 优先取来源卡片登记的 sharedCoverTag（发现页用
                  //    book-cover:explore: 命名空间，与书架/搜索隔离），缺省
                  //    回落 book-cover:<bookUrl>，既有入口行为不变；
                  // 2. 详情页驻留列表-详情右栏（nested Navigator）时不挂
                  //    Hero：左列表卡与右栏详情同属 home 路由子树，同 tag
                  //    必触发同路由重复断言（heroes.dart:289；右栏隐藏期间
                  //    栈保留、元素仍参与 root 过渡扫描）；且右栏形态下列
                  //    表与详情并排展示，封面过渡本就无意义。
                  child: Builder(
                    builder: (heroContext) {
                      final cover = BookCover(
                        coverUrl: book.customCoverUrl ?? book.coverUrl,
                        bookName: book.name,
                        bookAuthor: book.author,
                        // [U2 | 台账 0917] 110×160dp 圆角 3（原版
                        // activity_book_info.xml iv_cover 精确值 + ref PIL
                        // 实测 112×156dp；2.0.276 的 120×260 偏大，回缩）
                        width: 110,
                        height: 160,
                        borderRadius: 3,
                        sourceOrigin: book.origin,
                        // [批39] 跟随「限制封面比例」：关闭时按原图比例
                        // 自适应高度（参考版 BookInfoScreen 同口径）
                        adaptAspectRatio: true,
                        adaptiveMinHeight: 110,
                        adaptiveMaxHeight: 250,
                      );
                      final paneScope =
                          MainDetailPaneScope.maybeOf(heroContext);
                      final inDetailPane = paneScope != null &&
                          paneScope.controller.navigatorKey?.currentState ==
                              Navigator.of(heroContext);
                      if (inDetailPane) return cover;
                      return Hero(
                        tag: widget.sharedCoverTag ??
                            'book-cover:${book.bookUrl}',
                        flightShuttleBuilder: coverFlightShuttleBuilder,
                        child: cover,
                      );
                    },
                  ),
                ),
                const SizedBox(width: 17),
                Expanded(
                  child: Container(
                    // [U6 | 台账 0917 批二] 去掉淡色护底卡：信息列（书名/作者/
                    // 书源）透明直排于 hero（对齐参考 08，其标题块无卡底，PIL
                    // 实测标题区背景=hero 透传 117-176 渐变，非浅底卡）。对比度
                    // 改由文字双（深+浅）柔阴影 heroTextShadows 保证，任意封面
                    // （亮/暗）hero 下均可读
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 书名（对齐原版 tvName 点击/长按 → SearchActivity）
                        GestureDetector(
                          onTap: () =>
                              _openSearch(book.name, event: 'clickBookName'),
                          onLongPress: () => _sourceCallBackSearch(
                            'longClickBookName',
                            book.name,
                          ),
                          child: Text(
                            book.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            // [U3 | 台账 0917] 大字深色：ref 08 PIL 实测
                            // 墨高 65px≈22sp（任务估 28sp 为缩略预览误估，
                            // 以 PIL 量化为准）；主题 titleLarge=18sp 偏小，
                            // 此处显式定 22sp w700 onSurface 高对比
                            // [F2 | 台账 0917 08 批] 复测 ref 08 书名墨高
                            // 70px≈23.3sp → 24sp（22sp 偏小一档）
                            style: ts.titleLarge?.copyWith(
                              fontSize: 24,
                              height: 1.35,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                              shadows: heroTextShadows,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        // 作者（点击 → 搜索作者；长按 → JS 回调，行为不变）
                        GestureDetector(
                          onTap: () =>
                              _openSearch(book.author, event: 'clickAuthor'),
                          onLongPress: () => _sourceCallBackSearch(
                            'longClickAuthor',
                            book.author,
                          ),
                          behavior: HitTestBehavior.opaque,
                          child: Text(
                            book.author.isNotEmpty
                                ? book.author
                                : AppStrings.unknownAuthor,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            // [U3 | 台账 0917] 中等可读灰（ref PIL 实测
                            // 14-16sp）；[U6] 去护底卡后对比度由
                            // heroTextShadows 双柔阴影保证
                            // [F1 | 台账 0917 08 批] 过淡灰 onSurfaceVariant
                            // （wcag 2.08-3.36 <4.5）改完全不透明 onSurface +
                            // 强化白柔光阴影，任意 hero 下可读
                            style: ts.bodyMedium?.copyWith(
                              color: cs.onSurface,
                              shadows: heroTextShadows,
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        // 来源=书源名（点击 → 编辑书源；「换源」小按钮，行为不变）
                        Row(
                          children: [
                            // [F1 | 台账 0917 08 批] 图标随文字改 onSurface 高对比
                            Icon(
                              Symbols.language_rounded,
                              size: 14,
                              color: cs.onSurface,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: GestureDetector(
                                onTap: _isOnlineBook(book)
                                    ? () => _openSourceEdit(book)
                                    : null,
                                behavior: HitTestBehavior.opaque,
                                child: Text(
                                  AppStrings.originLabel(
                                    book.originName.isNotEmpty
                                        ? book.originName
                                        : book.origin,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  // [F1 | 台账 0917 08 批] onSurfaceVariant
                                  // → onSurface 高对比 + 白柔光阴影；
                                  // [F2] ref 08 来源行墨高 32px≈10.7sp → 11sp
                                  // （原 14sp 偏大一档）
                                  style: ts.bodyMedium?.copyWith(
                                    fontSize: 11,
                                    color: cs.onSurface,
                                    shadows: heroTextShadows,
                                  ),
                                ),
                              ),
                            ),
                            _smallAction(
                              context,
                              AppStrings.changeSource,
                              () => _showChangeSourceDialog(book),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// [PARITY C1 D4][P2-21] 章节信息单行：「共 N 章 | 未读 / 已读 N 章 /
  /// 已读完」（对齐参考 08 BookInfoSummary 行；替代原两态绿字版式）。
  /// 章数取 book.totalChapterNum 优先、回落实际章节数；
  /// 状态三态（与参考 Kotlin when 分支同源，durChapterIndex 为 0 基）：
  /// - 未读：durChapterIndex == 0 且 durChapterPos == 0（与书架页未读判据
  ///   bookshelf_screen.dart 同源）
  /// - 已读完：durChapterIndex + 1 == 章数 且 章数 > 0（参考版 Kotlin
  ///   内字面量「已读完」）
  /// - 已读 N 章：N = durChapterIndex + 1（0 基 +1，参考 read_chapter_index）
  /// 排版对齐参考 Row(spacedBy(8.dp))：章数 primary + w700（PIL 取样
  /// 共字首形墨量 0.185 > 已字 0.160，与参考 Bold 判定一致），分隔「|」
  /// 与状态词 secondary（原绿色字面量 0xFF4CAF50 与实机取样
  /// (181,204,186) 不符，改主题角色色，随激活调色板渲染——与参考版同源
  /// 行为）。
  Widget _buildChapterStatLine(
    BuildContext context,
    Book book,
    List<BookChapter> chapters,
  ) {
    final cs = Theme.of(context).colorScheme;
    final ts = Theme.of(context).textTheme;
    final chapterTotal = book.totalChapterNum > 0
        ? book.totalChapterNum
        : chapters.length;
    if (chapterTotal <= 0) {
      return Text(
        AppStrings.noChapters,
        style: ts.bodyLarge?.copyWith(color: cs.onSurfaceVariant),
      );
    }
    final dci = book.durChapterIndex;
    final String readState;
    if (dci == 0 && book.durChapterPos == 0) {
      readState = AppStrings.unread;
    } else if (dci + 1 == chapterTotal && chapterTotal > 0) {
      readState = AppStrings.finishedReading;
    } else {
      readState = AppStrings.readChapters(dci + 1);
    }
    // [H4 | 台账 0917 反馈批七] ref 08 共N章行墨高 35px/字宽 33px≈
    // 12sp → 13sp 偏大，显式定 12sp
    final base = ts.bodyLarge?.copyWith(fontSize: 12);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          AppStrings.totalChapters(chapterTotal),
          style: base?.copyWith(color: cs.primary, fontWeight: FontWeight.w700),
        ),
        const SizedBox(width: 8),
        Text('|', style: base?.copyWith(color: cs.secondary)),
        const SizedBox(width: 8),
        Text(readState, style: base?.copyWith(color: cs.secondary)),
      ],
    );
  }

  /// [08 元信息区对齐 | 台账 0922 修订] chips 行（对标参考 08
  /// BookInfoHeader 的 LazyRow/TextCard chips 行）：
  /// - 分组 chip：仅当书有非空分组时渲染（参考 groupNames 非空才渲染；
  ///   无分组不显示、不显「未分组」——参考 dump 全书无分组即无该 chip）；
  ///   分组名取值复用原 `_groupText` 掩码过滤逻辑（bookshelfNotifier 分组
  ///   ∩ book.group 位掩码），多组以 ',' 连排单 chip（参考 joinToString(",")）
  /// - kind chips：每个分类标签独立一 chip（参考 kindLabels itemsIndexed，
  ///   逐 chip 与参考一致；原「评分/类型/完结态」特殊解析取消——参考对
  ///   kind 原样逐项渲染，如「9.9分」「已完结」亦为普通 chip）；
  ///   逐 chip 保留原 🏷️ 标签行手势（点击→按 kind 搜索、长按→JS 回调，
  ///   功能迁自移除的标签行，功能不丢；参考 chip 无手势，此为保留既有
  ///   入口的等价实现）
  /// - 字数 chip：Rust 预格式化 wordCount（「142.20万字」形态，参考
  ///   upKind 将 wordCount 并入 kind 列表成 chip），isMeaningfulText 守卫
  /// - 章数 chip：去除（参考章数只出现在「共 N 章」行，由 ③ 三行块承载，
  ///   chips 不再重复）
  /// chip 形态（参考 TextCard 默认量值）：surfaceContainer 底 +
  /// onSurfaceVariant 字、圆角 8dp、内边距 横8/纵4、chip 间距 8dp、
  /// 行左右 13dp（与封面左缘对齐）、超宽横向滚动（参考 LazyRow）
  Widget _buildKindChipRow(
    BuildContext context,
    Book book,
    List<String> kinds,
  ) {
    final groupNames = _groupNamesFor(book);
    final chips = <_MetaChipSpec>[
      if (groupNames.isNotEmpty) _MetaChipSpec(text: groupNames.join(',')),
      for (final kind in kinds)
        _MetaChipSpec(
          text: kind,
          onTap: () => _openSearch(
            kind,
            sourceUrl: book.origin,
            event: 'clickBookLabel',
          ),
          onLongPress: () => _sourceCallBackLabel('longClickBookLabel', kind),
        ),
      if (isMeaningfulText(book.wordCount))
        _MetaChipSpec(text: book.wordCount!.trim()),
    ];
    if (chips.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(13, 8, 13, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final chip in chips)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _MetaChip(spec: chip),
              ),
          ],
        ),
      ),
    );
  }

  /// [批3 | 审核 P0-2] 高亮标签行（契约 §2.57；对齐参考版
  /// `ui/widget/components/card/HighlightTagRow.kt`）
  ///
  /// 每组：标题小字（onSurfaceVariant，title 为 null/空白时不渲染）+ 命中
  /// 标签 ` · ` 连接（primary 主色、单行省略）；多组间细竖分隔（对齐参考
  /// VerticalDivider）。调用方已按 `highlighted.isNotEmpty` 守卫，此处直接
  /// 渲染。横向可滚动防窄屏溢出。
  Widget _buildHighlightTagRow(
    BuildContext context,
    List<HighlightedTagGroup> groups,
  ) {
    final cs = Theme.of(context).colorScheme;
    final ts = Theme.of(context).textTheme;
    Widget groupItem(HighlightedTagGroup g) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (g.title != null && g.title!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              g.title!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ts.labelSmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        Text(
          g.labels.join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ts.titleMedium?.copyWith(
            color: cs.primary,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < groups.length; i++) ...[
              if (i > 0)
                Container(
                  width: 0.5,
                  height: 24,
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  color: cs.outlineVariant,
                ),
              groupItem(groups[i]),
            ],
          ],
        ),
      ),
    );
  }

  /// 分组名（2^n 位掩码 / 旧时间戳 exact 混合语义）——原 `_groupText`
  /// 的取值逻辑抽出复用；空列表 = 无分组（chips 行不渲染分组 chip）
  List<String> _groupNamesFor(Book book) {
    final groups = ref.read(bookshelfNotifierProvider).groups;
    return bookGroupNames(book, groups);
  }

  /// [U9 | 台账 0917 批二][P2-21] 在读/最新两行（对齐参考 08
  /// 「在读 · 引子 穿越」「最新 · 第二百三十六章…」，置于「共 N 章」行
  /// 上方；缺数据不渲染该行）：
  /// - 在读行 = 标题取值优先级（对齐原版/参考 resolveBookInfoTocTitle
  ///   口径）：① 存储值 book.durChapterTitle（Rust 侧
  ///   update_reading_progress 写入）→ ② 目录回落 chapters[durChapterIndex]
  ///   （durChapterIndex 为 0 基：reader_notifier.dart 直接
  ///   chapters[chapterIndex]；原实现按 1 基取 durIdx-1，偏一章）→
  ///   ③ 皆缺（存储值空 + 目录未加载/越界）不渲染该行（D4 缺数据
  ///   不渲染，不显示脏索引）；形态「在读 · {标题}」，无「第N章」前缀
  /// - 最新行 = info 的 latestChapterTitle；[E5 | 台账 0917 反馈批四]
  ///   部分书源该字段返回完结状态词（如「已完结」而非章节标题），此时
  ///   回落目录末章真实标题（与在读行同源 chapters 列表，totalChapterNum
  ///   优先、回落实际章节数）；数据缺（字段为空）不渲染该行（D4 单行
  ///   口径，不造占位），状态词且目录无标题数据时保持原值（不丢行）；
  ///   形态「最新 · {标题}」（参考 dump 中「（全书完）」为站点标题自带，
  ///   非代码追加，故不再追加后缀）
  List<Widget> _buildReadLatestLines(
    BuildContext context,
    Book book,
    List<BookChapter> chapters,
  ) {
    final cs = Theme.of(context).colorScheme;
    final ts = Theme.of(context).textTheme;
    // [F1 | 台账 0917 08 批] 在读/最新行 onSurfaceVariant（wcag 2.79-2.92）
    // 改 onSurface 高对比；[H2/H3 | 台账 0917 反馈批七] ref 08 量化：
    // 在读行墨高 46px/字宽 45px≈16sp 且字框 fill 0.30-0.52 为粗体 →
    // 16sp w700；最新行墨高 40px/字宽 38px≈13sp 常规字重 → 13sp
    Widget line(String text, {double fontSize = 13, FontWeight? weight}) =>
        Padding(
          // [08 左缘对齐 | 台账 0922 遗留闭环 2026-09-26] 参考
          // BookInfoSummary start=16dp（ref x=48），我方 13dp（x=39）差 3dp
          padding: const EdgeInsets.only(left: 16, top: 6),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ts.bodyMedium?.copyWith(
              fontSize: fontSize,
              fontWeight: weight,
              color: cs.onSurface,
            ),
          ),
        );
    final lines = <Widget>[];
    // 在读行（[P2-21] 标题取值 ① 存储值 → ② 目录回落 → ③ 不渲染；
    // durChapterIndex 为 0 基，原版 resolveBookInfoTocTitle 同口径
    // chapters.getOrNull(currentIndex)）
    final durIdx = book.durChapterIndex;
    final storedTitle = (book.durChapterTitle ?? '').trim();
    String? readTitle = isMeaningfulText(storedTitle) ? storedTitle : null;
    if (readTitle == null && durIdx >= 0 && durIdx < chapters.length) {
      final tocTitle = chapters[durIdx].title.trim();
      if (isMeaningfulText(tocTitle)) {
        readTitle = tocTitle;
      }
    }
    if (readTitle != null) {
      // [H2 | 台账 0917 反馈批七] 在读行 16sp w700（ref 墨高 46px 粗体）；
      // [P2-21] 形态对齐参考 toc_s「在读 · %s」：标题原文直出，无「第N章」
      // 前缀（原「在读·第N章」前缀 + 1 基取 chapters[durIdx-1] 双错）
      lines.add(
        line(
          AppStrings.readingWithTitle(readTitle),
          fontSize: 16,
          weight: FontWeight.w700,
        ),
      );
    }
    // 最新行（info：latestChapterTitle）
    // [E5 | 台账 0917 反馈批四] 部分书源的 latestChapterTitle 字段返回的是完结
    // 状态词（如「已完结」而非章节标题，参考版实测「最新·第51章 已完结」缺
    // 章节名），此时回落目录末章真实标题（与在读行同源 chapters 列表）；
    // 数据缺（字段为空）保持现状不渲染（D4 单行口径，不造占位），
    // 状态词且目录无标题数据时保持原值（不丢行）。
    // [P2-21] 形态对齐参考 lasted_show「最新 · %s」：去「第N章」前缀与
    // 代码追加的「（全书完）」后缀（参考 dump 中该后缀为站点标题自带，
    // 回落目录末章时同样不加后缀）
    final latestStatusRe = RegExp(r'^(已完结|完本|已完本|连载中|暂停更新|停更|断更)$');
    final latestRaw = (book.latestChapterTitle ?? '').trim();
    var latestTitle = latestRaw;
    // [批3 P1-3 余项] webFile 书对齐原版 loadWebFile onSuccess：
    // latestChapterTitle 固定「已下载」（文件列表就绪即展示）
    if (BookOpenUtils.isWebFileBook(book) &&
        BookOpenUtils.buildWebFileList(book).isNotEmpty) {
      latestTitle = AppStrings.downloadedLabel;
    } else if (latestStatusRe.hasMatch(latestTitle)) {
      final tocTotal = book.totalChapterNum > 0
          ? book.totalChapterNum
          : chapters.length;
      final tocIdx = tocTotal > 0 ? tocTotal - 1 : chapters.length - 1;
      if (tocIdx >= 0 && tocIdx < chapters.length) {
        final tocTitle = chapters[tocIdx].title.trim();
        if (isMeaningfulText(tocTitle)) {
          latestTitle = tocTitle;
        }
      }
    }
    if (isMeaningfulText(latestTitle)) {
      // [H3 | 台账 0917 反馈批七] 最新行 13sp 常规字重（ref 墨高 40px）
      lines.add(line(AppStrings.latestWithTitle(latestTitle), fontSize: 13));
    }
    return lines;
  }

  /// 操作区四图标卡一行（[PARITY C1 D2]，对齐参考 08）
  /// - 四卡：已在书架/加书架（切换，_toggleShelf）/ 查看目录 / 书源（换源）/
  ///   阅读记录（全部现有能力，行为不变）
  /// - 「设置分组」不占卡位，并入次级入口：顶栏 ⋮ 溢出菜单
  ///   （_handleMenu 'group' → _showChangeGroup），功能不丢失
  /// [H1 | 台账 0917 反馈批七] 四按钮横向拓宽（近卡片横排）：ref 08 量化
  /// 单卡 229px≈76dp 宽 × 207px≈69dp 高、圆角 44.75px≈15dp、卡间距
  /// 24-25px≈8dp、左右页边距 39px≈13dp、横向跨度 989px≈329.7dp →
  /// Row + 4×Expanded 等分（卡宽 (360-26-30)/4=76dp，间距 10dp，边距
  /// 13dp）；图标 20dp + 间距 10dp + 标签 11sp（图标/标签字号随卡宽
  /// 比例微调，标签保持可读，与 ref 字宽 33px/墨高 34px≈11sp 一致）
  /// [批3 P1-3 余项] webFile 书对齐原版：llToc.gone（查看目录卡隐藏）、
  /// 加书架 → showWebFileDownloadAlert 同形选择。
  Widget _buildActionCards(BuildContext context, Book book) {
    final cs = Theme.of(context).colorScheme;
    final isWebFile = BookOpenUtils.isWebFileBook(book);
    Widget card(IconData icon, String label, VoidCallback onTap) {
      // [H1] 宽由 Expanded 等分（≈76dp）；高 69dp 固定（ref 207px≈69dp）
      return SizedBox(
        height: 69,
        child: Material(
          color: cs.surfaceContainerLow,
          // [H1 | 台账 0917 反馈批七] 卡宽 76dp 圆角 15dp（ref 实测
          // 44.75px≈15dp，R/w=0.196；原 52dp 卡 10dp 圆角随卡宽放大）
          borderRadius: BorderRadius.circular(15),
          child: InkWell(
            borderRadius: BorderRadius.circular(15),
            onTap: onTap,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 20, color: cs.primary),
                const SizedBox(height: 10),
                Text(
                  label,
                  // [F1 | 台账 0917 08 批] 四按钮标签在面板区（非 hero）：
                  // onSurfaceVariant（wcag 2.79）改 onSurface 高对比；
                  // [H1] 卡宽拓宽后标签 11sp 保持可读（ref 33px≈11sp）
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontSize: 11,
                    color: cs.onSurface,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      );
    }

    // [H1 | 台账 0917 反馈批七] 等分布局：左右页边距 13dp（ref 左
    // 39px≈13dp）、卡间距 10dp（ref 24-25px≈8-8.3dp，等分布局取 10
    // 使卡宽 (360-26-30)/4=76dp 对齐 ref 229px≈76dp，横向跨度 1002px
    // 对齐 ref 989px，偏差 +1.3%）
    return Padding(
      padding: const EdgeInsets.fromLTRB(13, 12, 13, 0),
      child: Row(
        children: [
          Expanded(
            child: card(
              _inBookshelf
                  ? Symbols.playlist_remove_rounded
                  : Symbols.playlist_add_rounded,
              _inBookshelf
                  ? AppStrings.inBookshelfLabel
                  : AppStrings.addToShelfShort,
              // webFile 书对齐原版 tv_shelf：先弹文件选择再导入
              () => isWebFile && !_inBookshelf
                  ? _showWebFilePicker()
                  : _toggleShelf(book),
            ),
          ),
          const SizedBox(width: 10),
          // webFile 书无目录（原版 llToc.gone）
          if (!isWebFile) ...[
            Expanded(
              child: card(
                Symbols.format_list_bulleted_rounded,
                AppStrings.viewChapters,
                _openTocScreen,
              ),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: card(
              Symbols.swap_horiz_rounded,
              AppStrings.bookSourceLabel,
              () => _showChangeSourceDialog(book),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: card(
              Symbols.history_rounded,
              AppStrings.readRecordLabel,
              () => Navigator.pushNamed(context, AppRoutes.readRecord),
            ),
          ),
        ],
      ),
    );
  }

  /// [R42 阶段 2A | 2026-11-23] 角色卡区块（契约 §2.56）
  ///
  /// 数据源：本地表 `book_character_profiles`（用户手动建档）→ Rust
  /// `getBookCharacters` → provider 解析为 [BookCharacter] 列表（JSON 解析
  /// 全在 provider，UI 层不含业务逻辑）。
  ///
  /// 形态对齐参考版 `BookInfoScreen.kt:2171-2239` `BookInfoCharacters`：
  /// 标题（我方用 `AppStrings.charactersLabel` = 「角色」，用户裁决 D1=B；
  /// 参考版此处文案是「知识」但内容为人物卡，属其自身语义错位）+ 横向卡片
  /// 列表；卡片 160dp 宽、36dp 圆形头像（2A 不做头像，恒占位图标）、角色
  /// 中文映射、tags `" | "` 拼接，**`summary`/`personality` 卡片上不渲染**
  /// （实测参考版也没渲染）。
  ///
  /// **空数据 / 加载中 / 加载失败一律 `const []`**——保持既有「无数据隐藏」
  /// 缺省语义（加载中也隐藏，避免区块先出现再消失的跳动）。
  List<Widget> _buildCharactersSection(BuildContext context, Book book) {
    // 本地书无书源规则（与相关书同口径短路；Rust 侧同样返回空）
    if (!_isOnlineBook(book)) return const [];
    final characters =
        ref.watch(bookCharactersProvider(book.bookUrl)).valueOrNull ??
        const <BookCharacter>[];
    if (characters.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: Column(
          key: const ValueKey('bookInfoCharacters'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                AppStrings.charactersLabel,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            _buildCharacterCards(context, characters),
          ],
        ),
      ),
    ];
  }

  /// 角色卡横向列表（160dp 卡宽，高度随系统字体缩放）
  Widget _buildCharacterCards(
    BuildContext context,
    List<BookCharacter> characters,
  ) {
    final textScaler = MediaQuery.textScalerOf(context);
    // 列表高度 = 顶部 padding 8 + 卡内 padding 10×2 + 首行（头像 36 与姓名/
    // 角色两行取大）+ 行距 4 + 标签行 + 6dp 余量（不同字体行高差异）；
    // 下限 96dp 兜底（无标签时卡片仍不塌），随系统字体缩放增高避免溢出。
    final twoLineHeight =
        textScaler.scale(14) * 1.4 + textScaler.scale(11) * 1.4;
    final headerHeight = twoLineHeight > _characterAvatarSize
        ? twoLineHeight
        : _characterAvatarSize;
    final computedHeight =
        8 + 10 + headerHeight + 4 + textScaler.scale(11) * 1.4 + 10 + 6;
    final rowHeight = computedHeight > 96 ? computedHeight : 96.0;
    return SizedBox(
      height: rowHeight,
      // 横向长列表按需渲染（懒加载），避免角色多时一次性建树
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        itemCount: characters.length,
        itemBuilder: (context, index) => Padding(
          padding: EdgeInsets.only(
            right: index == characters.length - 1 ? 0 : 12,
          ),
          child: _CharacterEntryCard(character: characters[index]),
        ),
      ),
    );
  }

  /// [R42 阶段 1 | 2026-11-21] 相关书区块（契约 §2.55）
  ///
  /// 数据源：书源规则 `ruleBookInfo.relatedBooks` → Rust `getRelatedBooks`
  /// → provider 解析为 [RelatedBooksModule] 列表（JSON 解析全在 provider，
  /// UI 层不含业务逻辑）。
  ///
  /// 形态对齐参考版 `BookInfoScreen.kt` `state.relatedBooks.forEach`：每个
  /// module 独立一段（标题 + 横向书列表），模块间不共用固定标签。
  /// **无模块 / 加载中 / 加载失败一律 `const []`**——保持既有「无数据隐藏」
  /// 缺省语义（加载中也隐藏，避免区块先出现再消失的跳动）。
  List<Widget> _buildRelatedBooksSection(BuildContext context, Book book) {
    // 本地书无书源规则，不触发 FFI 请求（Rust 侧同样返回空）
    if (!_isOnlineBook(book)) return const [];
    final modules =
        ref.watch(relatedBooksProvider(book.bookUrl)).valueOrNull ??
        const <RelatedBooksModule>[];
    if (modules.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: Column(
          key: const ValueKey('bookInfoRelatedBooks'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final module in modules)
              _buildRelatedBooksModule(context, module),
          ],
        ),
      ),
    ];
  }

  /// 单个相关书模块：标题行（空标题不渲染）+ 横向书列表
  ///
  /// 列表高度按「封面高 + 书名/作者两行」并用 [MediaQuery.textScalerOf]
  /// 换算，随系统字体缩放增高，避免大字号下 RenderFlex 溢出。
  Widget _buildRelatedBooksModule(
    BuildContext context,
    RelatedBooksModule module,
  ) {
    final ts = Theme.of(context).textTheme;
    final textScaler = MediaQuery.textScalerOf(context);
    // 封面 96×134（5:7，同参考版 BannerModule width=96dp），下方书名 12sp、
    // 作者 11sp（与书架/搜索结果层级一致）
    final rowHeight =
        _relatedBookCoverHeight +
        8 +
        textScaler.scale(12) * 1.3 +
        textScaler.scale(11) * 1.3 +
        6;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (module.title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(
                module.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ts.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          SizedBox(
            height: rowHeight,
            // 横向长列表按需渲染（懒加载），避免模块书量大时一次性建树
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: module.books.length,
              itemBuilder: (context, index) {
                final related = module.books[index];
                return Padding(
                  padding: EdgeInsets.only(
                    right: index == module.books.length - 1 ? 0 : 12,
                  ),
                  child: _RelatedBookTile(
                    book: related,
                    onTap: () => _openRelatedBook(related),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 相关书点击：进入该书详情页
  ///
  /// 复用列表-详情入口 [pushMainDetailNamed]（宽屏右栏追加、窄屏 root 全屏），
  /// 与书架/发现/搜索点击书籍同一跳转语义；相关书是详情页内下钻，故
  /// `replace: false`（不清右栏既有栈）。
  void _openRelatedBook(Book related) {
    pushMainDetailNamed(context, AppRoutes.bookInfo, arguments: related);
  }

  /// 信息面板（[08 元信息区对齐 | 台账 0922 修订] 对标参考 08
  /// BookInfoSummary：面板内仅「简介」（参考 08 面板无标签行、无独立
  /// 分组行/目录行——标签信息已收编进 chips 行、分组信息入 chips 行
  /// 条件 chip、目录入口保留于四按钮「查看目录」卡）；
  /// 书名/作者/来源两栏区在 _buildHeader，B1 形态对齐）
  Widget _buildSummaryPanel(BuildContext context, Book book) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        // iOS sheet 风格大圆角顶部
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      // [LAYOUT_MOTION_AUDIT L3] 内容边距 18→16（全局水平边距统一 16dp）
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // [08 元信息区对齐 | 台账 0922 修订] ④ 简介（对标参考 BookInfoSummary
          // 简介段；原「🏷️ 标签行 / 分组：行 / 目录：行」已按参考 08 元素集
          // 移除/收编——见 _buildKindChipRow 注释与台账 0922 修订节）
          _buildIntro(context, book),
        ],
      ),
    );
  }

  /// 小按钮（对标原版 AccentBgTextView；iOS 风格胶囊小按钮）
  Widget _smallAction(BuildContext context, String text, VoidCallback onTap) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        margin: const EdgeInsets.only(left: 8),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: cs.primary,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(text, style: TextStyle(fontSize: 13, color: cs.onPrimary)),
      ),
    );
  }

  /// 标签行输入（自定义标签 + 分类标签；本地书追加文件大小）— Cursor UI
  ///
  /// [UI 四项对齐｜第二项] 对齐参考版 `Book.getDisplayTagList()`
  /// （BookExtensions.kt:143-150）：customTag 在前（`splitNotBlank(",", "\n")`
  /// + distinct），kind 在后去重；chips 行与标签高亮求值输入同源
  /// （`_buildBody` / `_loadTagHighlight` 均经此函数）。
  /// [UI 四项对齐｜审查轮二第二、三项] 自定义标签只去空白（customTag 是
  /// 用户自填自由文本，不做模板残留拒收）；分类分隔补换行（参考版
  /// `splitNotBlank(",", "\n")` 同口径），模板残留拒收兜底保留。
  /// 本地书文件大小仍追加在末尾（既有行为）。
  List<String> _buildKindLabels(Book book) {
    final labels = <String>[];
    // 自定义标签在前（参考版 getCustomTagList：逗号/换行拆分、trim、去空白、去重）
    for (final tag in _splitCustomTags(book.customTag)) {
      if (!labels.contains(tag)) labels.add(tag);
    }
    // 分类（参考版 getSourceTagList：逗号 + 换行双分隔符拆分）
    final kinds = (book.kind ?? '')
        .split(RegExp(r'[,\n]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        // [U4 | 台账 0917] 未渲染模板残留（{{$.xxx}}）/ NaN 脏数据视为
        // 无数据不渲染（Rust 解析层 normalize_js_rule_result 已同源拒收，
        // 此处为渲染层兜底：第三方书源 JS 字符串拼接产物可绕过清洗到达 UI；
        // [UI 四项对齐｜审查轮二第三项] 该过滤保留）
        .where(isMeaningfulText)
        .toList();
    for (final kind in kinds) {
      if (!labels.contains(kind)) labels.add(kind);
    }
    if (!_isOnlineBook(book)) {
      try {
        // [iOS 视角F C1] bookUrl 可能是「相对 Documents 可迁移标识」（books/x.epub），
        // 需解析为当前容器真实路径后再取文件大小；绝对/Web 原样透传。
        final file = File(LocalBookStore.resolveSync(book.bookUrl));
        if (file.existsSync()) {
          final size = file.lengthSync();
          if (size > 0) {
            labels.add(_formatFileSize(size));
          }
        }
      } catch (_) {}
    }
    return labels;
  }

  /// 拆分自定义标签文本（对齐参考版 `splitNotBlank(",", "\n")` 与书架
  /// `book_display_tags.dart` 同名语义：逗号/换行分隔、逐项 trim、丢空白项）
  ///
  /// [UI 四项对齐｜审查轮二第二项] 只去空白内容：customTag 是用户在详情页
  /// 自填的自由文本，参考版仅做 trim + 去空，不做 isMeaningfulText 的
  /// 模板残留/占位串拒收（该守卫面向书源解析产物，误伤用户自标签）。
  List<String> _splitCustomTags(String? text) {
    if (text == null || text.isEmpty) return const <String>[];
    return text
        .split(RegExp(r'[,\n]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  /// 跳转搜索（对齐原版 SearchActivity.start；JS 回调接管时不执行默认搜索）
  Future<void> _openSearch(
    String query, {
    String? sourceUrl,
    String event = 'clickBookName',
  }) async {
    final q = query.trim();
    if (q.isEmpty) return;
    final book = _loadedBook;
    final handled = await _sourceCallBackSearch(event, q);
    if (handled || !mounted) return;
    final args = <String, dynamic>{'query': q};
    if (sourceUrl != null && sourceUrl.isNotEmpty) {
      args['sourceUrl'] = sourceUrl;
    } else if (book != null && _isOnlineBook(book)) {
      args['sourceUrl'] = book.origin;
    }
    // [设置批2b-2c] 搜索属 standalone：详情页在列表-详情右栏时也走 root
    // 全屏（窄屏时 root 与当前栈一致，行为不变）。
    await Navigator.of(
      context,
      rootNavigator: true,
    ).pushNamed(AppRoutes.search, arguments: args);
  }

  /// 返回 true 表示 JS 回调已接管，不应再执行默认动作
  Future<bool> _sourceCallBackSearch(String event, String result) async {
    final book = _loadedBook;
    if (book == null || result.trim().isEmpty) return false;
    try {
      final r = await ref
          .read(bookApiProvider)
          .sourceCallBackBtn(
            event: event,
            bookUrl: book.bookUrl,
            bookType: book.bookType,
            result: result,
          );
      final actions = r['actions'];
      if (actions is List && mounted) {
        await PlatformBridgeService.instance.dispatchActions(actions);
      }
      return r['invoked'] == true && r['jsTrue'] == true;
    } catch (e) {
      debugPrint('SourceCallBack $event 失败: $e');
      return false;
    }
  }

  Future<void> _sourceCallBackLabel(String event, String kind) async {
    await _sourceCallBackSearch(event, kind);
  }

  /// 编辑书源（对齐原版 tvOrigin → BookSourceEditActivity）
  Future<void> _openSourceEdit(Book book) async {
    if (!_isOnlineBook(book)) return;
    final api = ref.read(bookApiProvider);
    BookSource? source = _bookSource;
    if (source == null || source.bookSourceUrl != book.origin) {
      source = await _findSourceByOrigin(api, book.origin);
    }
    if (source == null) {
      _snack(AppStrings.sourceNotExist);
      return;
    }
    if (!mounted) return;
    // [2b-2c 复核 P1] 源编辑属 standalone：详情页可能位于列表-详情右栏，
    // 固定 root 全屏。
    await Navigator.of(
      context,
      rootNavigator: true,
    ).pushNamed(AppRoutes.sourceEdit, arguments: source);
    if (mounted) _reload();
  }

  /// 更换封面（对齐原版 ivCover → ChangeCoverDialog.coverChangeTo）
  Future<void> _openChangeCover(Book book) async {
    final result = await Navigator.pushNamed(
      context,
      AppRoutes.changeCover,
      arguments: book,
    );
    if (result is! String || result.isEmpty || !mounted) return;
    final updated = book.copyWith(customCoverUrl: result);
    setState(() => _loadedBook = updated);
    if (_inBookshelf) {
      // [审查意见 2 | 20261227] 只在保存成功时重读：原实现保存后无条件
      // 重读，保存失败时界面上的新封面被悄悄改回旧值且无任何提示 → 现
      // 失败时不重读、明确提示用户（界面保留新封面预览，库中仍为旧值）。
      var saved = false;
      try {
        await ref.read(bookApiProvider).updateBook(updated);
        saved = true;
        // [同步修复 | 20261227] 封面已更新：同步刷新书架侧（沿用书架
        // 管理页的既有做法），否则书架上仍显示旧封面。
        await ref.read(bookshelfNotifierProvider.notifier).refresh();
      } catch (e) {
        debugPrint('保存封面失败: $e');
        if (mounted) _snack(AppStrings.coverSaveFailed(_errMsg(e)));
      }
      if (!saved) return;
      // [步骤 5 第二轮 | 契约 §2.2/§2.58] updateBook 在 Rust 侧可能已按
      // 标签分组规则自动并入分组，_loadedBook 仍是写入前旧对象 → 从 DB
      // 重读同步，分组 chip 按库显示；重读失败不阻断（下次重载生效）。
      try {
        final fresh =
            await ref.read(bookApiProvider).getBook(updated.bookUrl);
        if (mounted && fresh != null) setState(() => _loadedBook = fresh);
      } catch (e) {
        debugPrint('封面保存后重读书籍失败（分组 chip 暂显旧值）: $e');
      }
    }
  }

  /// 封面长按预览（对齐原版 PhotoDialog）
  Future<void> _previewCover(Book book) async {
    final url = book.customCoverUrl ?? book.coverUrl;
    if (url == null || url.isEmpty) return;
    if (!mounted) return;
    final localPath = localCoverFilePath(url);
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: InteractiveViewer(
          child: localPath != null
              ? Image.file(File(localPath), fit: BoxFit.contain)
              : CachedNetworkImage(imageUrl: url, fit: BoxFit.contain),
        ),
      ),
    );
  }

  Widget _buildIntro(BuildContext context, Book book) {
    final raw = book.customIntro ?? book.intro;
    if (raw == null || raw.isEmpty) return const SizedBox.shrink();
    // [UI-fix v2.0.7 | 2026-08-08] 展示层清洗：剥离书源 intro 自带的「简介：」前缀
    // （原版直接显示正文无前缀），清洗后为空则不渲染简介区 — Qoder
    final intro = _cleanIntro(raw);
    if (intro.isEmpty) return const SizedBox.shrink();
    return _ExpandableText(text: intro);
  }

  /// 清洗简介正文：剥离开头的「简介：」「简介 :」等前缀
  /// （兼容全/半角冒号及前后空白，仅剥离一次；对齐原版无前缀直接显示正文）
  /// [UI-fix v2.0.7 | 2026-08-08] — Qoder
  String _cleanIntro(String raw) {
    return raw.replaceFirst(
      RegExp(r'^[\s\u3000]*简介[\s\u3000]*[：:][\s\u3000]*'),
      '',
    );
  }

  // [B1 形态对齐 | full-stack-engineer + UI] 底部固定双按钮栏（加书架/阅读）已移除：
  // 阅读入口改右下浮动胶囊（_buildReadFab）；加书架/移出书架入口保留在四宫格第一格
  //（_buildActionCards），功能不丢失（原版 fl_action 双钮为参考版已替换形态）。

  /// 更新目录（对标原版 refreshToc；从底部按钮迁入溢出菜单）
  Future<void> _refreshToc() async {
    final book = _loadedBook;
    if (book == null || _isLoading) return;
    setState(() => _isLoading = true);
    try {
      final api = ref.read(bookApiProvider);
      final List<BookChapter> chapters;
      if (!_inBookshelf) {
        // 未入库：仅内存拉目录，不落库（对齐原版 loadChapter !inBookshelf）
        chapters = await _fetchWebChaptersOnline(api, book);
      } else {
        chapters = await api.refreshToc(book.bookUrl, book.origin);
      }
      if (!mounted) return;
      setState(() => _chapters = chapters);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(
        SnackBar(content: Text(AppStrings.tocUpdated(chapters.length))),
      );
      if (_inBookshelf) {
        _reload();
      }
    } catch (e) {
      if (!mounted) return;
      BookSource? source;
      try {
        final sources = await ref.read(bookApiProvider).getBookSources();
        for (final s in sources) {
          if (s.bookSourceUrl == book.origin) {
            source = s;
            break;
          }
        }
      } catch (_) {}
      if (!mounted) return;
      if (isSourceLoginRequiredError(e)) {
        await promptSourceLoginIfNeeded(context, error: e, source: source);
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
          SnackBar(content: Text(AppStrings.updateFailedWith(errorMessage(e)))),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// 打开独立目录页（对齐原版 tv_toc_view → TocActivityResult），
  /// 未在架时先 saveBook（对齐原版点击目录会保存 book）— Cursor UI
  Future<void> _openTocScreen() async {
    final book = _loadedBook;
    if (book == null) return;
    if (_chapters.isEmpty) {
      _snack(AppStrings.tocEmpty);
      return;
    }
    if (!_inBookshelf) {
      try {
        final api = ref.read(bookApiProvider);
        await api.addBook(
          book.copyWith(bookType: book.bookType | BookType.notShelf),
        );
      } catch (e) {
        debugPrint('打开目录前保存书籍失败: $e');
        // [2.0.521 增量审查意见 2] 落库失败即中止：书未入库，继续打开
        // 目录页会让后续目录刷新/配置持久化连环失败且用户看不到原因。
        // 提示明确「未加入书架、已取消打开」；同名冲突时沿用 Rust 侧
        // 冲突说明透传（审查意见 4 的可见性要求保留）。
        if (mounted) {
          _snack(AppStrings.addToShelfFailedOpenCancelledWith(errorMessage(e)));
        }
        return;
      }
    }
    if (!mounted) return;
    final result = await Navigator.pushNamed(
      context,
      AppRoutes.toc,
      arguments: book,
    );
    if (!mounted) return;
    // [批31b P1-1] 目录页可直接持久化书籍配置（目录显示反转/倒序目录/
    // 使用替换规则）；返回后重读 DB，避免详情页继续持有旧快照，后续
    // 「阅读/编辑保存」以整书写回把已落库配置还原。
    Book current = book;
    try {
      final fresh = await ref.read(bookApiProvider).getBook(book.bookUrl);
      if (!mounted) return;
      if (fresh != null) {
        current = fresh;
        setState(() => _loadedBook = fresh);
      }
    } catch (e) {
      debugPrint('目录返回刷新书籍失败: $e');
    }
    if (result is int) {
      await _openReader(context, current, result);
    }
  }

  /// 加入书架 / 移出书架（对标原版 tv_shelf 切换逻辑）
  Future<void> _toggleShelf(Book book) async {
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    if (_inBookshelf) {
      // [UI-fix v2.0.3 | 2026-08-08] 移出书架按「删除提醒」开关弹确认框
      // （对齐原版 deleteBook + LocalConfig.deleteBookAlert） — Qoder
      if (_deleteBookAlert) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(AppStrings.removeFromShelfTitle),
            content: Text(AppStrings.confirmRemoveFromShelf(book.name)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(AppStrings.cancel),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(AppStrings.confirm),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
      }
      // [F1-hunt F3 | 2026-09-24] 按 notifier 返回结果分支：DB 写失败时
      // 不翻 _inBookshelf、不弹成功提示，改弹失败提示（项目规则：用户
      // 可见的失败必须有提示；修复前无论成败都提示「已移出书架」）
      final ok = await notifier.removeBook(book.bookUrl);
      if (!mounted) return;
      if (!ok) {
        final err = ref.read(bookshelfNotifierProvider).error;
        _snack(
          err != null
              ? AppStrings.removeFromShelfFailedWith(errorMessage(err))
              : AppStrings.removeFromShelfFailedNoReason,
        );
        return;
      }
      setState(() => _inBookshelf = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(
        SnackBar(content: Text(AppStrings.removedFromShelf(book.name))),
      );
    } else {
      // 清除 notShelf 位转正：之前阅读时可能已以 notShelf 临时落库，
      // addBook 走原地 UPDATE 安全 upsert（不会级联删章节），同时清掉标记进书架。
      // [F1-hunt F3 | 2026-09-24] 按结果分支：写库失败不得提示「已加入
      // 书架」、不得翻 _inBookshelf（假成功根因），改弹失败提示
      final ok = await notifier.addBook(
        book.copyWith(bookType: book.bookType & ~BookType.notShelf),
      );
      if (!mounted) return;
      if (!ok) {
        final err = ref.read(bookshelfNotifierProvider).error;
        _snack(
          err != null
              ? AppStrings.addToShelfFailedWith(errorMessage(err))
              : AppStrings.addToShelfFailedNoReason,
        );
        return;
      }
      setState(() => _inBookshelf = true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppStrings.addedToShelf(book.name))));
      // [步骤 5 第二轮 | 契约 §2.2/§2.58] addBook 在 Rust 侧可能已按标签
      // 分组规则自动并入分组，而 _loadedBook 仍是落库前旧对象（缺规则
      // 组位）→ 从 DB 重读同步，分组 chip 按库显示；重读失败不阻断
      //（书架列表已由 notifier 用 addBook 返回值同步）。
      try {
        final fresh = await ref.read(bookApiProvider).getBook(book.bookUrl);
        if (mounted && fresh != null) setState(() => _loadedBook = fresh);
      } catch (e) {
        debugPrint('加书架后重读书籍失败（分组 chip 暂显旧值）: $e');
      }
    }
  }

  /// 换组（对标原版 tv_change_group → BookGroupDialog，单选菜单实现）
  Future<void> _showChangeGroup() async {
    final book = _loadedBook;
    if (book == null) return;
    final groups = ref
        .read(bookshelfNotifierProvider)
        .groups
        .where((g) => g.groupId > 0)
        .toList();
    if (!mounted) return;
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(AppStrings.selectGroup),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 0),
            child: Text(AppStrings.ungrouped),
          ),
          for (final g in groups)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, g.groupId),
              child: Text(g.groupName),
            ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    final updated = book.copyWith(group: selected);
    // 对齐原版 upGroup：在架 saveBook；未在架且 groupId>0 则 addToBookshelf — Cursor UI
    if (_inBookshelf) {
      // [2026-12-27 分组受保护列收敛] 换组改走专门接口 setBookGroup（单列
      // 写，契约 §2.2）：updateBook 整书回写已不再写 group 列，陈旧内存
      // 对象不得把用户手动分组回退。本地快照由下方 _reload 从库重读。
      // [审查意见 | 2026-12-27] setBookGroup 已收敛为 fail-closed（书籍
      // 不存在即抛错）：书若刚在别处被删除，写库会失败——沿用本方法
      // 「未在书架」分支的做法弹失败提示，且不刷新本地状态（书架刷新
      // 与下方 _reload 一并跳过），不再静默。
      try {
        await ref.read(bookApiProvider).setBookGroup(book.bookUrl, selected);
      } catch (e) {
        if (mounted) {
          _snack(AppStrings.moveGroupFailed(_errMsg(e)));
        }
        return;
      }
      // [同步修复 | 20261227] 分组成员已变化：同步刷新书架侧（沿用书架
      // 管理/分组管理页的既有做法），否则书架分组 tab 的成员不更新。
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    } else if (selected > 0) {
      // [F1-hunt F3 | 2026-09-24] 同 _toggleShelf：写库失败不得把本地
      // 状态翻成在架（假成功），改弹失败提示
      final ok = await ref
          .read(bookshelfNotifierProvider.notifier)
          .addBook(
            updated.copyWith(bookType: updated.bookType & ~BookType.notShelf),
          );
      if (!mounted) return;
      if (ok) {
        setState(() => _inBookshelf = true);
      } else {
        final err = ref.read(bookshelfNotifierProvider).error;
        _snack(
          err != null
              ? AppStrings.addToShelfFailedWith(errorMessage(err))
              : AppStrings.addToShelfFailedNoReason,
        );
      }
    } else if (mounted) {
      setState(() => _loadedBook = updated);
    }
    if (mounted) _reload();
  }

  // ===== [UI-fix v2.0.2 | 2026-08-06] 登录 / 置顶 / 清缓存 — Qoder =====

  /// 书源登录（对标 Kotlin BookInfoActivity menu_login）：
  /// 统一入口 showSourceLogin（V2 动态对话框 / 旧版手动凭据页）
  /// — 2026-08-14 发现页修复 R2 提取公共入口
  Future<void> _loginSource() async {
    final book = _loadedBook;
    if (book == null) return;
    if (BookType.isLocalOrigin(book.origin)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(
        SnackBar(content: Text(AppStrings.localBookNoSourceLogin)),
      );
      return;
    }
    final api = ref.read(bookApiProvider);
    BookSource? source;
    try {
      final sources = await api.getBookSources();
      for (final s in sources) {
        if (s.bookSourceUrl == book.origin) {
          source = s;
          break;
        }
      }
    } catch (e) {
      debugPrint('获取书源失败: $e');
    }
    if (!mounted) return;
    if (source == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(
        SnackBar(content: Text(AppStrings.sourceForBookNotFound)),
      );
      return;
    }
    final ok = await showSourceLogin(context, ref, source);
    if (ok && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppStrings.loginSuccess)));
    }
  }

  /// 置顶（对标 Kotlin BookInfoViewModel.topBook；原版仅置顶无取消）
  Future<void> _topBook() async {
    final book = _loadedBook;
    if (book == null) return;
    try {
      await ref.read(bookApiProvider).topBook(book.bookUrl);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(AppStrings.pinned)));
      }
      // [同步修复 | 20261227] 置顶改变了书架排序：同步刷新书架通知器
      // （沿用书架管理页置顶后的既有做法），否则书架顺序不更新。
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
          SnackBar(content: Text(AppStrings.pinFailedWith(errorMessage(e)))),
        );
      }
    }
  }

  /// 清除缓存（对标 Kotlin BookInfoViewModel.clearCache；原版无确认框）
  Future<void> _clearCache() async {
    final book = _loadedBook;
    if (book == null) return;
    try {
      final api = ref.read(bookApiProvider);
      await api.sourceCallBackBtn(
        event: 'clickClearCache',
        bookUrl: book.bookUrl,
        bookType: book.bookType,
      );
      final deleted = await api.clearBookCache(book.bookUrl);
      await CacheService.clearSameTitleRemovedFlags();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
          SnackBar(content: Text(AppStrings.chapterCacheCleared(deleted))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
          SnackBar(content: Text(AppStrings.clearCacheFailedWith(errorMessage(e)))),
        );
      }
    }
  }

  // ===== 操作 =====

  Future<void> _openReader(
    BuildContext context,
    Book book,
    int chapterIndex,
  ) async {
    // [UI-fix v2.0.3 | 2026-08-06] 对齐原版 readBook：未入库在线书阅读前先落库 — Qoder
    // 带正确 origin 落库，使阅读器 DB 依赖成立（get_chapter_content_full 按
    // book.origin 找书源取正文），规避「章节不存在 / 未配置书源」；已入库则幂等跳过。
    final api = ref.read(bookApiProvider);
    // [UI-fix v2.0.12 | 2026-08-10] 解析书籍类型位（对齐原版 BookType 位标记）：
    // 搜索输出不带 type（bookType=0）或旧库只有 notShelf 位时，按书源类型
    // （bookSourceType：1=音频/2=图片/3=文件/4=视频）映射补全，保证分流与
    // 落库类型正确（修复图片/音频/视频源「打不开」——类型位丢失致分流落回
    // 文本阅读器）— Reasonix
    // 分流逻辑抽至 BookOpenUtils，与书架 startActivityForBook 对齐 — Reasonix + UI
    const typeMask = BookOpenUtils.typeMask;
    var typeBits = BookOpenUtils.typeBitsOf(book);
    BookSource? matchedSource;
    if (_isOnlineBook(book)) {
      matchedSource = await _findSourceByOrigin(api, book.origin);
      // 书源媒体类型 / 视频启发式优先于抽图提升（非凡 type=0 MacCMS 等）
      // — Reasonix + UI
      typeBits = BookOpenUtils.resolveTypeBits(typeBits, matchedSource);
    }
    // [批9c 回修 P2-1] 文本阅读器先过私密闸门，且必须在任何落库/目录刷新
    // 之前：取消后不得留下「正文已加载/进度已落库」的副作用。
    await BookOpenUtils.refreshShowMangaUi();
    var route = BookOpenUtils.routeForTypeBits(
      typeBits,
      isLocalBook: BookType.isLocalBook(book),
    );
    var textGatePassed = false;
    if (BookOpenUtils.needsReaderNotifier(route)) {
      // mounted 已由 ensurePrivateAccess 内部复检
      final allowed = await BookOpenUtils.ensurePrivateAccess(
        // ignore: use_build_context_synchronously
        context,
        ref,
        book,
      );
      if (!allowed) return;
      textGatePassed = true;
    }
    if (!context.mounted) return;
    try {
      if (_isOnlineBook(book)) {
        final existing = await api.getBook(book.bookUrl);
        if (existing == null) {
          // 以正确类型位 + notShelf 位标记临时落库：阅读器 DB 依赖成立
          // （按 origin 取正文），但不进书架列表；用户显式「加入书架」时再
          // 清标记转正（见 _toggleShelf）。
          try {
            await api.addBook(
              book.copyWith(bookType: typeBits | BookType.notShelf),
            );
          } catch (e) {
            // [2.0.521 增量审查意见 2] 落库失败即中止打开阅读器：书未
            // 入库，阅读器 DB 依赖不成立，继续打开只会让章节/进度/高亮
            // 保存连环失败且用户看不到原因。提示明确「未加入书架、已
            // 取消打开」；同名冲突时沿用 Rust 侧冲突说明透传（审查意见
            // 4 的可见性要求保留）。内层单独捕获：只针对落库这一步，
            // 目录刷新等其他步骤的失败仍走外层 catch，避免错误归类。
            debugPrint('阅读前落库失败: $e');
            if (mounted) {
              _snack(AppStrings.addToShelfFailedOpenCancelledWith(errorMessage(e)));
            }
            return;
          }
        } else if (typeBits != 0 &&
            (existing.bookType & typeMask) != typeBits) {
          // 缺类型位，或文本→图片提升（必应漫画）→ 回填媒体位
          await api.updateBook(
            existing.copyWith(
              bookType: (existing.bookType & ~typeMask) | typeBits,
            ),
          );
        }
        // 漫画/视频等非文本阅读器只收 bookUrl，不会走 ReaderNotifier 的
        // 空目录自愈；详情页「未入库」路径又不落库章节 → 必须在开读前
        // 把目录写入 DB，否则进 comic/video 仍是「暂无章节」。
        // 对齐原版 readBook 前确保目录可用。— Reasonix + UI
        // 批9a 项4：分流前刷新漫画浏览开关镜像（showMangaUi=false 时在线
        // 图片书回落文本阅读器，同样需目录就绪）
        await BookOpenUtils.refreshShowMangaUi();
        if (!BookOpenUtils.needsReaderNotifier(
          BookOpenUtils.routeForTypeBits(
            typeBits,
            isLocalBook: BookType.isLocalBook(book),
          ),
        )) {
          final existingChapters = await api.getChapters(book.bookUrl);
          if (existingChapters.isEmpty && book.origin.isNotEmpty) {
            await api.refreshToc(book.bookUrl, book.origin);
          }
        }
      }
    } catch (e) {
      debugPrint('阅读前落库失败: $e');
    }
    if (!context.mounted) return;
    final container = ProviderScope.containerOf(context);
    final bookToRead = chapterIndex != book.durChapterIndex
        ? book.copyWith(durChapterIndex: chapterIndex, bookType: typeBits)
        : book.copyWith(bookType: typeBits);
    // 按类型分流（对齐原版 BookInfoActivity.startReadActivity）— Reasonix + UI
    // 批9a 项4：镜像已在上方阅读前落库分支刷新（本函数 _isOnlineBook 时）；
    // 本地书/离线再进时镜像可能过期，这里兜底再刷一次（幂等）
    await BookOpenUtils.refreshShowMangaUi();
    route = BookOpenUtils.routeForTypeBits(
      typeBits,
      isLocalBook: BookType.isLocalBook(book),
    );
    // 镜像二次刷新后可能从漫画回落文本：补一次闸门（初始已过则不重复弹）
    if (BookOpenUtils.needsReaderNotifier(route) && !textGatePassed) {
      final allowed = await BookOpenUtils.ensurePrivateAccess(
        // ignore: use_build_context_synchronously
        context,
        ref,
        book,
      );
      if (!allowed) return;
      textGatePassed = true;
    }
    if (!context.mounted) return;
    debugPrint(
      '[BookOpen] name=${book.name} origin=${book.origin} '
      'typeBits=$typeBits route=$route '
      'srcType=${matchedSource?.bookSourceType} '
      'videoLike=${BookOpenUtils.looksLikeVideoSource(matchedSource)}',
    );
    // [设置批2b-2c] 阅读器/漫画/音频/视频属 standalone：详情页可能位于
    // 列表-详情右栏，阅读必须固定 root 全屏（窄屏时 root 与当前栈一致，
    // 行为不变）。
    if (!context.mounted) return;
    final rootNavigator = Navigator.of(context, rootNavigator: true);
    if (BookOpenUtils.needsReaderNotifier(route)) {
      container.read(readerNotifierProvider.notifier).openBook(bookToRead);
      // [UI-fix v2.0.11 | 2026-08-10] 阅读返回后重新加载详情数据 — Reasonix
      if (!context.mounted) return;
      await rootNavigator.pushNamed(route);
    } else {
      if (!context.mounted) return;
      await rootNavigator.pushNamed(
        route,
        arguments: BookOpenUtils.argumentsForRoute(route, bookToRead),
      );
    }
    if (mounted) {
      _reload();
    }
  }

  /// 打开换源页面，换源成功后用新的 bookUrl 重新加载详情页
  Future<void> _showChangeSourceDialog(Book book) async {
    // [fix Task#24 | 2026-08-08] routes 表统一生成 MaterialPageRoute<dynamic>，
    // pushNamed<String> 会触发运行时强转崩溃
    // （'MaterialPageRoute<dynamic>' is not a subtype of 'Route<String?>?'），
    // 表现为点「换源」无任何反应。改用无类型 pushNamed + is 判定（与 _openTocScreen 一致）— Qoder
    final result = await Navigator.pushNamed(
      context,
      AppRoutes.changeSource,
      arguments: book,
    );
    if (!mounted) return;
    final newBookUrl = result is String ? result : null;
    // 换源成功后 bookUrl 会变化，需要用新 URL 替换当前详情页
    if (newBookUrl != null && newBookUrl.isNotEmpty) {
      // [同步修复 | 20261227] 换源改变了书籍 bookUrl/元数据：同步刷新
      // 书架通知器（沿用书架管理页批量换源后的既有做法），否则书架上
      // 仍是旧书名/来源/封面。
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
      if (!mounted) return;
      Navigator.pushReplacementNamed(
        context,
        AppRoutes.bookInfo,
        arguments: book.copyWith(bookUrl: newBookUrl),
      );
    }
  }

  // ===== [批3 P1-3 余项] webFile 书下载导入（对齐原版 loadWebFile /
  // showWebFileDownloadAlert / importOrDownloadWebFile 语义） =====

  /// 「下载并导入文件」选择弹窗（原版 alert items 同形：标题 + 文件名列表）。
  /// [openReaderAfter] 对齐原版 tvRead 回调（导入成功后 readBook）。
  Future<void> _showWebFilePicker({bool openReaderAfter = false}) async {
    final book = _loadedBook;
    if (book == null) return;
    final files = BookOpenUtils.buildWebFileList(book);
    if (files.isEmpty) {
      _snack('Unexpected webFileData');
      return;
    }
    if (!mounted) return;
    final picked =
        await showDialog<
          ({String url, String name, bool isSupported, bool isArchive})
        >(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: Text(AppStrings.downloadAndImportFile),
            children: [
              for (final f in files)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, f),
                  child: Row(
                    children: [
                      Icon(
                        f.isArchive
                            ? Symbols.folder_zip_rounded
                            : Symbols.insert_drive_file_rounded,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          f.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
    if (picked == null || !mounted) return;
    await _downloadAndImportWebFile(picked, openReader: openReaderAfter);
  }

  /// 下载并导入（原版 importOrDownloadWebFile）：
  /// - 书籍文件（isSupported）→ 下载 → importLocalBook → 详情页切换为
  ///   本地书（原版 changeToLocalBook）→ [openReader] 时 readBook；
  /// - 压缩包（isArchive）→ 下载 → 既有 ArchiveImportDialog 解压选择导入
  ///   （对齐原版 getArchiveFilesName → importArchiveBook 链）；
  /// - 其余类型 → 页面列表已按支持格式过滤入口，此处兜底提示不支持
  ///   （原版「仅下载后打开」依赖 openFileUri 通道，本轨无对应物，登记缺口）。
  Future<void> _downloadAndImportWebFile(
    ({String url, String name, bool isSupported, bool isArchive}) entry, {
    bool openReader = false,
  }) async {
    if (_webFileImportingUrl != null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _webFileImportingUrl = entry.url);
    try {
      final headers = BookOpenUtils.parseSourceHeaderMap(
        _bookSource?.header ?? '',
      );
      final path = await BookOpenUtils.downloadWebFile(
        entry.url,
        headers: headers,
        fileName: entry.name,
      );
      if (!mounted) return;
      if (entry.isArchive) {
        setState(() => _webFileImportingUrl = null);
        // 经 FFI 确认压缩包形态（对齐 import_screen 既有守卫）
        var isArchive = true;
        try {
          isArchive = await ref
              .read(bookApiProvider)
              .archiveIsArchive(filePath: path);
        } catch (_) {}
        if (!mounted) return;
        if (!isArchive) {
          _snack(AppStrings.invalidArchiveFormat);
          return;
        }
        await showDialog<void>(
          context: context,
          builder: (_) => ArchiveImportDialog(archivePath: path),
        );
        return;
      }
      if (!entry.isSupported) {
        setState(() => _webFileImportingUrl = null);
        _snack(AppStrings.fileTypeUnsupported(entry.name));
        return;
      }
      final local = await ref
          .read(bookshelfNotifierProvider.notifier)
          .importLocalBook(path);
      if (!mounted) return;
      setState(() {
        _webFileImportingUrl = null;
        // changeToLocalBook 语义：详情页切换为导入后的本地书
        _loadedBook = local;
        _inBookshelf = true;
        _chapters = const [];
      });
      messenger.showSnackBar(
        SnackBar(content: Text(AppStrings.importedToShelf(local.name))),
      );
      if (openReader) {
        await _openReader(context, local, 0);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _webFileImportingUrl = null);
      }
      messenger.showSnackBar(SnackBar(content: Text('ImportWebFileError\n${errorMessage(e)}')));
    }
  }

  /// webFile 书「文件下载列表」区（批2登记口径：展示在详情页目录区位置；
  /// 列表形态对齐原版 showWebFileDownloadAlert items）。无文件不渲染。
  List<Widget> _buildWebFileSection(BuildContext context, Book book) {
    if (!BookOpenUtils.isWebFileBook(book)) return const [];
    final files = BookOpenUtils.buildWebFileList(book);
    if (files.isEmpty) return const [];
    final cs = Theme.of(context).colorScheme;
    final importing = _webFileImportingUrl;
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(
            AppStrings.downloadAndImportFile,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          child: Column(
            children: [
              for (final f in files)
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: importing == null
                      ? () => _downloadAndImportWebFile(f)
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          f.isArchive
                              ? Symbols.folder_zip_rounded
                              : Symbols.insert_drive_file_rounded,
                          size: 20,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            f.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (importing == f.url)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Icon(
                            Symbols.download_rounded,
                            size: 20,
                            color: cs.onSurfaceVariant,
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }
}
