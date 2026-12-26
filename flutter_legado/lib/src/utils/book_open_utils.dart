import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/pref_keys.dart';
import '../l10n/app_strings.dart';
import '../models/models.dart';
import '../providers/privacy/privacy_content_notifier.dart';
import '../providers/privacy/privacy_notifier.dart';
import '../providers/providers.dart';
import '../providers/reader/reader_notifier.dart';
import '../routes.dart';
import '../services/platform_bridge_service.dart';
import '../widgets/privacy/privacy_unlock_dialog.dart';

/// 按 BookType 位标记打开阅读器（对齐原版 `startActivityForBook` /
/// `BookInfoActivity.startReadActivity`）。
///
/// 书架已读直开与详情页「开始阅读」共用，避免分流逻辑复制漂移。
/// — Reasonix + UI
class BookOpenUtils {
  BookOpenUtils._();

  /// 文件类书源可整本导入的扩展名（对齐原版 AppPattern.bookFileRegex：
  /// txt/epub/umd/pdf/mobi/azw3/azw）
  static final RegExp _bookFileRegex = RegExp(
    r'\.(txt|epub|umd|pdf|mobi|azw3|azw)$',
    caseSensitive: false,
  );

  /// 压缩包扩展名（对齐原版 AppPattern.archiveFileRegex：zip/rar/7z）
  static final RegExp _archiveFileRegex = RegExp(
    r'\.(zip|rar|7z)$',
    caseSensitive: false,
  );

  /// 媒体/文本类型位掩码（不含 local / notShelf）
  static const int typeMask =
      BookType.video |
      BookType.text |
      BookType.audio |
      BookType.image |
      BookType.webFile;

  /// 书源类型 → 书籍类型位标记（对齐原版 BookSourceExtensions.getBookType：
  /// 文本→text(8)、音频→audio(32)、图片→image(64)、文件→text|webFile(136)、
  /// 视频→video(4)）
  static int typeBitsForSource(int bookSourceType) {
    switch (bookSourceType) {
      case 1:
        return BookType.audio;
      case 2:
        return BookType.image;
      case 3:
        return BookType.text | BookType.webFile;
      case 4:
        return BookType.video;
      default:
        return BookType.text;
    }
  }

  /// 从书籍已有 bookType 提取媒体类型位
  static int typeBitsOf(Book book) => book.bookType & typeMask;

  /// 漫画浏览开关镜像（批9a 项4：showMangaUi 的运行时快照）
  ///
  /// 开书分流在 async 编排与同步路由选择中都会走，painter 式异步直读
  /// SharedPreferences 不合适，故启动（main.dart）与设置页开关回调
  /// （other_settings_screen）各刷新一次，分流处同步读快照。
  /// 默认 true 对齐参考版 MangaSettings.showMangaUi。
  static bool showMangaUi = true;

  /// 刷新漫画浏览开关镜像（读 SharedPreferences，失败保持当前值）
  static Future<void> refreshShowMangaUi() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      showMangaUi = prefs.getBool(PrefKeys.showMangaUi) ?? true;
    } catch (_) {
      // prefs 读取失败保持当前镜像值（默认 true）
    }
  }

  /// 是否以漫画 UI 打开图片书（对齐参考版 BookInfoRouteScreen.kt:147 /
  /// ContextExtensions.kt:78：`!isLocal && isImage && showMangaUi`）
  ///
  /// 关闭开关时本地 cbz 也回落文本阅读器？否——参考版两处消费点均带
  /// `!book.isLocal` 条件：本地漫画包（cbz 等）不受该开关影响恒走漫画 UI，
  /// 仅在线图片书受控（关闭 → 文本阅读器，正文为 <img> 时由文本阅读器
  /// 的 isImageDominantContent 分支兜底出图）。
  static bool shouldOpenMangaUi(int typeBits, {required bool isLocalBook}) =>
      !isLocalBook && (typeBits & BookType.image) != 0 && showMangaUi;

  /// 按类型位选择路由名（video→/video、audio→/audio、image→/reader-comic、
  /// 其余→/reader）
  ///
  /// 批9a 项4：在线图片书在 showMangaUi=false 时回落文本阅读器
  /// /reader（对齐参考版开书分流语义）；**本地图片书（cbz 等）恒走
  /// /reader-comic 不随开关降级**——参考版两处消费点语义不一致
  /// （BookInfoRouteScreen.kt:147 / MainNavGraph.kt:552 带 `!isLocal`，
  /// ContextExtensions.kt:78 不带），取「本地书不受开关影响」侧：既有
  /// cbz 导入链路依赖 comic 阅读器呈现（批 cbz 测试钉住 0x1040 →
  /// /reader-comic），降级路径未实机验证前不硬接。
  /// 调用方须先经 [refreshShowMangaUi] 保证镜像新鲜（openBook 编排与
  /// book_info 阅读入口均已接入）。
  static String routeForTypeBits(int typeBits, {bool isLocalBook = false}) {
    if ((typeBits & BookType.video) != 0) return AppRoutes.video;
    if ((typeBits & BookType.audio) != 0) return AppRoutes.audio;
    if ((typeBits & BookType.image) != 0) {
      if (isLocalBook) return AppRoutes.readerComic;
      if (showMangaUi) return AppRoutes.readerComic;
      return AppRoutes.reader;
    }
    return AppRoutes.reader;
  }

  /// [P2-15 ② | type 回流 2026-09-18] 详情解析 type（WebBookInfo JSON
  /// `type` 键，BookType 位标记）并入书籍 bookType。
  ///
  /// 覆盖语义（对齐上游 analyzeBookInfo：详情解析是书籍模式的权威来源——
  /// JS `book.type=N` 写路径值 > 书源声明值）：
  /// - [fresh] 非零 → 覆盖现有**媒体位**（[typeMask] 内），非媒体标记位
  ///   （local / notShelf / updateError 等）原样保留；
  /// - [fresh] 为 0（含 Rust 侧零值省略不序列化、缺键）→ 保留现有值，
  ///   不用空覆盖。
  ///
  /// 已知风险（与上游一致的取舍）：用户侧若手动改过书籍模式，下次详情
  /// 进入/刷新时 JS `book.type` 写值会再次覆盖（JS 胜出）；本应用当前
  /// 无手动改模式 UI，风险仅对未来功能面。
  static int mergeBookType(int existing, int fresh) {
    final freshBits = fresh & typeMask;
    if (freshBits == 0) return existing;
    return (existing & ~typeMask) | freshBits;
  }

  /// 是否在线书籍（非本地、非 WebDAV）
  static bool isOnlineBook(Book book) =>
      book.origin.isNotEmpty && !BookType.isLocalOrigin(book.origin);

  /// 实为视频源的启发式（MacCMS / 影视频源误标）。
  ///
  /// 设备证据（emulator-5558 导出）：
  /// - 非凡资源网：`bookSourceType=0` + `group=影视频源` + `provide/vod` /
  ///   `vod_play_url` + 正文 `result=baseUrl`（章节 URL 即 m3u8）
  /// - 红牛资源 / U酷资源：`bookSourceType=2`（误标图片）+ `group=影视频源`
  ///   + 正文规则含 `m3u8` 抽取
  ///
  /// 原版靠 `java.startBrowser` 外开；重构必须进 VideoScreen，**绝不**进 comic。
  /// 对 type=0/2 启用启发式；显式 audio/file/video(1/3/4) 不改写。
  /// 不用裸 `startBrowser`（小说源也常见）。— Reasonix + UI
  static bool looksLikeVideoSource(BookSource? source) {
    if (source == null) return false;
    if (source.bookSourceType == BookSourceType.video) return true;
    // 仅纠正文本(0)与误标图片(2)；音频/文件保持声明
    final st = source.bookSourceType;
    if (st != BookSourceType.text && st != BookSourceType.image) {
      return false;
    }

    final group = (source.bookSourceGroup ?? '').toLowerCase();
    final name = source.bookSourceName.toLowerCase();
    final srcUrl = source.bookSourceUrl.toLowerCase();
    final search = (source.searchUrl ?? '').toLowerCase();
    final explore = (source.exploreUrl ?? '').toLowerCase();
    final tocList = (source.ruleToc?.chapterList ?? '').toLowerCase();
    final content = source.ruleContent?.content ?? '';
    final sourceRegex = source.ruleContent?.sourceRegex ?? '';
    final contentLower = content.toLowerCase();
    final regexLower = sourceRegex.toLowerCase();
    final blob =
        '$group\n$name\n$srcUrl\n$search\n$explore\n$tocList\n$contentLower\n$regexLower';

    // MacCMS / 聚合资源站：目录或接口含 vod_play_url / provide/vod
    if (blob.contains('provide/vod') || blob.contains('vod_play_url')) {
      return true;
    }

    final isVideoGroup =
        group.contains('影视') || group.contains('视频源') || group.contains('视频');
    // 源名/域名常见 MacCMS 资源站（红牛/非凡/量子/U酷等）
    final isVideoName =
        (name.contains('资源') &&
            (name.contains('红牛') ||
                name.contains('非凡') ||
                name.contains('量子') ||
                name.contains('乌酷') ||
                name.contains('u酷') ||
                name.contains('最大') ||
                name.contains('影视') ||
                name.contains('视频'))) ||
        srcUrl.contains('hongniu') ||
        srcUrl.contains('ukuzy') ||
        srcUrl.contains('ffzy') ||
        srcUrl.contains('lzizy') ||
        srcUrl.contains('zuidazy');
    final playExt = RegExp(
      r'\.(m3u8|mp4|flv)',
      caseSensitive: false,
    ).hasMatch('$content\n$sourceRegex');
    final hasStreamToken = RegExp(
      r'm3u8|mp4|flv|m3u',
      caseSensitive: false,
    ).hasMatch('$content\n$sourceRegex\n$tocList');
    // 非凡等：正文直接把章节 URL（m3u8）当作播放地址
    final returnsBaseUrl = RegExp(
      r'result\s*=\s*baseUrl',
      caseSensitive: false,
    ).hasMatch(content);
    if ((isVideoGroup || isVideoName) &&
        (playExt || hasStreamToken || returnsBaseUrl)) {
      return true;
    }

    // sourceRegex 明确指向流媒体（伪七猫等，即使 type 误为 0）
    if (RegExp(r'm3u8|mp4|flv', caseSensitive: false).hasMatch(sourceRegex)) {
      return true;
    }
    return false;
  }

  /// 正文规则是否为「抽取 img HTML」（必应漫画等 type=0 看图源）。
  ///
  /// 原版文本阅读器会把 `<img>` 排进 TextChapterLayout；重构版文本排版尚无
  /// 内嵌图，此类源必须走漫画阅读器，否则用户只看到裸 HTML。
  /// — Reasonix + UI
  static bool looksLikeImageHtmlContentRule(String? contentRule) {
    if (contentRule == null) return false;
    final c = contentRule.trim().toLowerCase();
    if (c.isEmpty) return false;
    if (c.contains('@img@html')) return true;
    if (c.contains('cp_img@html')) return true;
    // 短规则 + @html + 图相关选择器（避免误伤长 JS 小说正文规则）
    if (c.length <= 120 &&
        c.contains('@html') &&
        (c.contains('img') ||
            c.contains('lazy-read') ||
            c.contains('.img') ||
            c.contains('#cp_img'))) {
      return true;
    }
    return false;
  }

  /// 书源是否应按漫画 UI 打开（type=0 但 imageStyle=FULL/SINGLE 且抽图规则）
  static bool isImageHtmlContentSource(BookSource? source) {
    if (source == null) return false;
    // 视频源（含 type=0 MacCMS 启发式）绝不以抽图规则升漫画
    if (looksLikeVideoSource(source)) return false;
    final style = (source.ruleContent?.imageStyle ?? '').trim().toUpperCase();
    // TEXT 表示按文字行内小图，仍走文本阅读器
    if (style == 'TEXT') return false;
    if (style.isNotEmpty && style != 'FULL' && style != 'SINGLE') {
      return false;
    }
    return looksLikeImageHtmlContentRule(source.ruleContent?.content);
  }

  /// 文本类型位提升为图片位（保留其它非媒体标记由调用方处理）
  static int promoteImageContentSource(int typeBits, BookSource? source) {
    if (!isImageHtmlContentSource(source)) return typeBits;
    if ((typeBits & (BookType.video | BookType.audio | BookType.image)) != 0) {
      return typeBits;
    }
    return (typeBits & ~BookType.text) | BookType.image;
  }

  /// 统一解析开读类型位（**视频启发式优先于显式 type=2 与抽图提升**）。
  ///
  /// 对齐原版：`book.isVideo` → VideoPlayer，绝不进 ReadManga。
  /// 修复：红牛等 `bookSourceType=2` 误标图片时，旧逻辑直接 `typeBitsForSource(2)`
  /// → comic「暂无图片」；非凡 type=0 进文本刷 m3u8。— Reasonix + UI
  static int resolveTypeBits(int bookTypeBits, BookSource? source) {
    final existing = bookTypeBits & typeMask;

    if (source != null) {
      // 视频启发式优先于显式 image(2)：纠正 MacCMS 误标图片源
      if (looksLikeVideoSource(source)) {
        return BookType.video;
      }
      final srcType = source.bookSourceType;
      // 显式音频/图片/文件/视频：书源声明优先于书籍旧位
      if (srcType >= BookSourceType.audio && srcType <= BookSourceType.video) {
        return typeBitsForSource(srcType);
      }
      final base = existing == 0 ? BookType.text : existing;
      // 已是视频/音频则不再抽图提升
      if ((base & (BookType.video | BookType.audio)) != 0) {
        return base;
      }
      return promoteImageContentSource(base, source);
    }

    return existing;
  }

  /// 路由参数：video/audio 传 [Book]；漫画传 bookUrl；文本阅读器由
  /// ReaderNotifier 持有状态，无 arguments
  static Object? argumentsForRoute(String route, Book book) {
    switch (route) {
      case AppRoutes.video:
      case AppRoutes.audio:
        return book;
      case AppRoutes.readerComic:
        return book.bookUrl;
      default:
        return null;
    }
  }

  /// 文本阅读器打开前的私密闸门
  ///
  /// 返回 true = 允许继续（非私密 / 未启用 / 已授权 / 验证通过）；
  /// false = 用户取消或上下文已失效，调用方必须终止打开。
  ///
  /// [A3] 漫画/音频/视频由路由层 `PrivateBookGate` 覆盖（含深链与
  /// 悬浮窗回全屏），本方法继续只服务文本阅读器（`/reader`）的
  /// 「先验证后装载」路径——文本阅读器的书由 ReaderNotifier 持有，
  /// 路由闸门无法在装载前拦截，故开书编排必须先行验证。
  ///
  /// 先等策略与标记就绪再判定，避免首帧按默认策略放行；加载失败按
  /// 「非私密」处理（fail-open，不误锁全库）。
  static Future<bool> ensurePrivateAccess(
    BuildContext context,
    WidgetRef ref,
    Book book,
  ) async {
    try {
      await ref.read(privacyNotifierProvider.notifier).ensureLoaded();
      final content = await ref
          .read(privacyContentProvider.notifier)
          .ensureLoaded();
      final privacy = ref.read(privacyNotifierProvider);
      if (!content.loaded || !privacy.enabled) return true;
      final facts = content.booksByUrl[book.bookUrl] ?? book;
      if (!content.isBookPrivate(facts)) return true;
      if (!privacy.verifyOnOpenBook) return true;
      if (privacy.isBookTargetGranted(facts)) return true;
      if (!context.mounted) return false;
      // 必须 await：不 await 的话对话框 Future 的异常会绕过下面的 catch，
      // 既变成未处理异步错误，也破坏「判定链异常一律 fail-open」的语义。
      return await showPrivacyUnlockDialog(
        context,
        ref,
        bookUrl: book.bookUrl,
        title: AppStrings.verifyToRead,
      );
    } catch (e) {
      // 判定链异常不得把用户挡在书外（与内容判定 fail-open 同口径）
      debugPrint('[开书] 私密闸门判定失败（放行）：$e');
      return true;
    }
  }

  /// 是否走文本阅读器（需先 openBook 到 ReaderNotifier）
  static bool needsReaderNotifier(String route) => route == AppRoutes.reader;

  /// 统一「开书分流」编排（对齐原版 `startActivityForBook` + 未经阅读记录的
  /// 未读进详情语义），4 屏（阅读记录/离线缓存/欢迎页/首页）共用，避免
  /// 「typeBits 解析 + 路由分发」拷贝漂移。
  ///
  /// 流程：
  /// 1. 未读（`durChapterIndex <= 0 && durChapterPos <= 0`）→ 书籍详情页；
  ///    [unreadOpensBookInfo] 为 false 时跳过该分支（供启动默认开读等
  ///    「直达阅读器」场景保持既有行为）；
  /// 2. 在线书籍（[isOnlineBook]）按 [Book.origin] 在书源列表匹配
  ///    （两侧去尾斜杠归一后比较，兼容存量源 URL 尾斜杠差异），经
  ///    [resolveTypeBits] 得到最终类型位；匹配失败/异常沿用书籍已有位；
  /// 3. [routeForTypeBits] 选路由：文本阅读器先经 `ReaderNotifier.openBook`
  ///    装载再导航（无 arguments，阅读器状态由 Notifier 持有），
  ///    video/audio/reader-comic 携带 [argumentsForRoute] 参数。
  ///
  /// [useGlobalNavigator] 为 true 时经 [PlatformBridgeService.navigatorKey]
  /// 导航（欢迎页启动直达路径无页面 context 可用）；否则使用 [context]
  /// 的 `Navigator` 并在等待后校验 [BuildContext.mounted]。
  /// — 全栈工程师 + UI
  static Future<void> openBook(
    BuildContext context,
    WidgetRef ref,
    Book book, {
    bool useGlobalNavigator = false,
    bool unreadOpensBookInfo = true,
  }) async {
    final navigator = useGlobalNavigator
        ? PlatformBridgeService.navigatorKey.currentState
        : Navigator.of(context);
    if (navigator == null) return;
    if (unreadOpensBookInfo &&
        book.durChapterIndex <= 0 &&
        book.durChapterPos <= 0) {
      await navigator.pushNamed(AppRoutes.bookInfo, arguments: book);
      return;
    }
    var typeBits = typeBitsOf(book);
    if (isOnlineBook(book)) {
      try {
        final sources = await ref.read(bookApiProvider).getBookSources();
        String norm(String u) => u.trim().replaceAll(RegExp(r'/+$'), '');
        final o = norm(book.origin);
        for (final s in sources) {
          if (norm(s.bookSourceUrl) == o || s.bookSourceUrl == book.origin) {
            typeBits = resolveTypeBits(typeBits, s);
            break;
          }
        }
      } catch (e) {
        // 书源匹配失败按书籍已有类型位继续（与各屏原兜底一致）；
        // P3-7：至少留痕，避免"莫名其妙用了错误阅读器"无从排查
        debugPrint('[BookOpenUtils] 书源匹配失败，按已有类型位继续：$e');
      }
    }
    if (!useGlobalNavigator && !context.mounted) return;
    final bookToOpen = typeBits != 0 ? book.copyWith(bookType: typeBits) : book;
    // 批9a 项4：分流前刷新漫画浏览开关镜像（异步上下文内直读一次）
    await refreshShowMangaUi();
    final route = routeForTypeBits(
      typeBits,
      isLocalBook: BookType.isLocalBook(book),
    );
    if (needsReaderNotifier(route)) {
      // [批9c] 文本阅读器先过私密闸门：取消则不装载、不导航（路由层
      // PrivateReadGate 另作深链兜底）。全局导航路径原 context 可能已卸载，
      // 改用 Navigator 自己的 context 承载验证弹窗。
      final gateContext = context.mounted ? context : navigator.context;
      // mounted 已在上方三元判定；弹窗内部还有 context.mounted 复检
      // ignore: use_build_context_synchronously
      final allowed = await ensurePrivateAccess(gateContext, ref, bookToOpen);
      if (!allowed) return;
      ref.read(readerNotifierProvider.notifier).openBook(bookToOpen);
      await navigator.pushNamed(route);
      return;
    }
    await navigator.pushNamed(
      route,
      arguments: argumentsForRoute(route, bookToOpen),
    );
  }

  /// DB 记录是否已入书架（对标原版 inBookshelf = bookDao 有记录且非 notShelf）
  static bool isInBookshelf(Book? dbBook) =>
      dbBook != null && (dbBook.bookType & BookType.notShelf) == 0;

  /// refresh_toc 历史占位行：库内无名无作者，路由带完整元数据
  static bool isRefreshTocPlaceholder(Book dbBook, Book? routeBook) {
    if (routeBook == null) return false;
    return dbBook.name.trim().isEmpty &&
        dbBook.author.trim().isEmpty &&
        routeBook.name.trim().isNotEmpty;
  }

  /// 详情/目录页在架判定（排除 notShelf 与 refresh_toc 误插入占位）
  static bool resolveInBookshelf(Book? dbBook, Book? routeBook) {
    if (dbBook == null) return false;
    if ((dbBook.bookType & BookType.notShelf) != 0) return false;
    if (isRefreshTocPlaceholder(dbBook, routeBook)) return false;
    return true;
  }

  /// [P2-8 | P3-1 对齐 2026-09-18] 「抓取书籍页」地址选择：优先
  /// `originBookUrl`（当前书源下该书的详情页地址，换源事务与 preUpdateJs
  /// 钩子写入；bookUrl 作为稳定主键换源后可能仍是旧源地址），为空时回退
  /// `bookUrl`（未换源书籍与存量库行为不变，向后兼容）。
  ///
  /// 语义与 Rust `Book::book_page_fetch_url()` 完全一致：空值判定按
  /// **trim 后**（纯空白视同空值），返回值取字段原值（不 trim）。
  ///
  /// 详情页联网刷新（webbookInfo / webbookChapters 取址）一律经本方法取址，
  /// 保证换源后刷新用「当前书源详情页」而非「旧源地址」——台账 P2-8 根因
  /// 修复（此前用旧源地址套当前书源规则，字段解析为空/退化值写坏 tocUrl）。
  static String bookFetchUrl(Book book) {
    final origin = book.originBookUrl;
    return origin.trim().isNotEmpty ? origin : book.bookUrl;
  }

  /// [P2-4 | 2026-09-18] DB 记录补全路由带入瘦壳书（author/tocUrl/章节数
  /// 等）：路由非空字段优先保留（最新章标题等实时值），DB 非空字段仅填空。
  /// 本方法为纯函数公共静态（对齐 [mergeWebInfo] 的提取模式，可单测）。
  ///
  /// 唯一例外是 [Book.originBookUrl] —— **DB 优先**：换源事务是该字段的
  /// 唯一权威写者（preUpdateJs 钩子也是经 DB 写入，不写路由对象），路由
  /// 对象可能是未携带该字段或携带旧值的陈旧内存瘦壳；若路由优先会把换源
  /// 事务写入的「当前书源详情页地址」覆盖掉，后续详情刷新取址错误。
  /// 路由值仅作兜底（DB 记录缺该字段且为空时）。
  static Book mergeDbBook(Book routeBook, Book dbBook) {
    return routeBook.copyWith(
      coverUrl: (routeBook.coverUrl?.isNotEmpty ?? false)
          ? routeBook.coverUrl
          : dbBook.coverUrl,
      intro: (routeBook.intro?.isNotEmpty ?? false)
          ? routeBook.intro
          : dbBook.intro,
      tocUrl: routeBook.tocUrl.isNotEmpty ? routeBook.tocUrl : dbBook.tocUrl,
      wordCount: (routeBook.wordCount?.isNotEmpty ?? false)
          ? routeBook.wordCount
          : dbBook.wordCount,
      latestChapterTitle: (routeBook.latestChapterTitle?.isNotEmpty ?? false)
          ? routeBook.latestChapterTitle
          : dbBook.latestChapterTitle,
      kind: (routeBook.kind?.isNotEmpty ?? false)
          ? routeBook.kind
          : dbBook.kind,
      author: routeBook.author.isNotEmpty ? routeBook.author : dbBook.author,
      totalChapterNum: routeBook.totalChapterNum > 0
          ? routeBook.totalChapterNum
          : dbBook.totalChapterNum,
      // [P2-4] originBookUrl 以 DB 为权威（换源事务唯一权威写者），路由值仅兜底
      // [P2-11 §198] 空值判定按 trim 后（纯空白视同空值，与 [bookFetchUrl] 口径
      // 一致），取值仍取原值不 trim：DB 值纯空白时让位路由有效值，非空白仍覆盖
      originBookUrl: dbBook.originBookUrl.trim().isNotEmpty
          ? dbBook.originBookUrl
          : routeBook.originBookUrl,
    );
  }

  /// 合并 webbookInfo 返回的详情到 book（WebBookInfo 为 snake_case，需手动映射，
  /// 不能直接 Book.fromJson 否则 cover_url/toc_url 等丢失）。
  /// - refresh=false（默认）：仅补全当前缺失字段（首屏补全语义）。
  /// - refresh=true（U7 进入刷新）：更新式合并——刷新非空值覆盖现有字段
  ///   （对齐原版 analyzeBookInfo 覆盖语义，刷新 kind 评分/分类/完结态、字数、
  ///   最新章等陈旧值）；刷新值为空时保留现有值（不用空覆盖）。
  ///   **例外：书名/作者受 canReName 门控保护**（见 [source] 参数说明）。
  /// - [换源后刷新守卫 | 2026-09-18 | 台账 P2-8] 根因修复后（进入刷新取址已
  ///   走 [bookFetchUrl]，即当前书源详情页），守卫降级为纵深防御：正常书籍页
  ///   解析必得书名（ruleBookInfo.name）；name 缺失即视为「未解析到书籍页」，
  ///   本次刷新整体跳过——宁可保留旧值，也不用错页结果覆盖。
  ///
  /// [source] 当前书源（refresh=true 时传入）：提供书籍详情规则
  /// `ruleBookInfo.canReName` 供书名/作者覆盖门控判定（对齐原版
  /// `BookInfo.kt` 的 `mCanReName` 语义，见 refresh 分支内注释）。
  /// refresh=false 分支不读该规则（首屏补全本就不覆盖非空本地值）。
  static Book mergeWebInfo(
    Book book,
    String infoJson, {
    bool refresh = false,
    BookSource? source,
  }) {
    final decoded = jsonDecode(infoJson);
    if (decoded is! Map) return book;
    String? pick(String key) {
      final v = decoded[key];
      return (v is String && v.isNotEmpty) ? v : null;
    }

    if (refresh) {
      final freshName = pick('name');
      if (freshName == null) return book;
      // [fix 20261227 | 对齐原版 BookInfo.kt canReName 门控] 书名/作者不再
      // 无条件用书源解析值覆盖（否则用户手动改的书名/作者会被后台刷新
      // 改回）。原版语义（BookInfo.kt L65-79）：
      //   mCanReName = 调用方允许改名 && 书源规则 canReName 已配置；
      //   书名/作者仅当「解析值非空 && (mCanReName || 本地值为空)」才覆盖。
      // 本路径（webbookInfo）在 Rust 侧恒按「调用方允许」处理，故此处只查
      // 书源规则：`ruleBookInfo.canReName` 与原版一致**只查是否配置（非
      // 空白），不求值**——配置了即允许覆盖；未配置时本地已有值保留
      // （保护手动修改），本地为空才补全。source 为 null（书源未找到）按
      // 未配置保守处理。其余字段（封面/简介/字数/最新章/分类/tocUrl 等）
      // 维持原版「解析值非空即覆盖」语义，不受门控影响。
      final ruleCanReName = source?.ruleBookInfo?.canReName;
      final canReName = ruleCanReName != null && ruleCanReName.trim().isNotEmpty;
      final freshCover = pick('cover_url');
      final freshIntro = pick('intro');
      final freshWord = pick('word_count');
      final freshLast = pick('last_chapter');
      final freshKind = pick('kind');
      final freshToc = pick('toc_url');
      final freshAuthor = pick('author');
      // [P2-15 ②] 详情解析 type 回流：非零覆盖媒体位（JS 写值胜出），
      // 零值/缺键保留现有值（对齐上方 refresh 更新式合并的非空覆盖口径）
      final freshType = (decoded['type'] as num?)?.toInt() ?? 0;
      // [批3 P1-3 UI 余项] downloadUrls 更新式合并：WebBookInfo 数组非空
      // 即覆盖（详情解析是文件列表权威来源，对齐原版 loadWebFile 每次重建）；
      // 缺键保留现有值（freezed copyWith 显式传 null 会清空可空字段，
      // 必须回传原值而非 null）
      final freshUrls = _decodeDownloadUrls(decoded);
      return book.copyWith(
        coverUrl: freshCover ?? book.coverUrl,
        intro: freshIntro ?? book.intro,
        tocUrl: freshToc ?? book.tocUrl,
        wordCount: freshWord ?? book.wordCount,
        latestChapterTitle: freshLast ?? book.latestChapterTitle,
        kind: freshKind ?? book.kind,
        name: (canReName || book.name.isEmpty) ? freshName : book.name,
        author: (canReName || book.author.isEmpty)
            ? (freshAuthor ?? book.author)
            : book.author,
        bookType: mergeBookType(book.bookType, freshType),
        downloadUrls: freshUrls != null
            ? jsonEncode(freshUrls)
            : book.downloadUrls,
      );
    }

    final hasCover = book.coverUrl != null && book.coverUrl!.isNotEmpty;
    final hasIntro = book.intro != null && book.intro!.isNotEmpty;
    final hasWord = book.wordCount != null && book.wordCount!.isNotEmpty;
    final hasLast =
        book.latestChapterTitle != null && book.latestChapterTitle!.isNotEmpty;
    final hasKind = book.kind != null && book.kind!.isNotEmpty;
    final tocUrl = pick('toc_url');
    final name = pick('name');
    final author = pick('author');
    // [P2-15 ②] type 非「补全缺失」语义：详情解析是书籍模式权威来源
    // （二合一文本源入架时 bookType=8，详情 JS 写 64 → 必须覆盖切漫画
    // 模式），故非零新值同样覆盖媒体位；零值/缺键保留现有值
    final freshType = (decoded['type'] as num?)?.toInt() ?? 0;
    // [批3 P1-3 UI 余项] downloadUrls 补全缺失（首屏合并语义）；无新值时
    // 回传原值（freezed copyWith 显式传 null 会清空可空字段）
    final freshUrls = _decodeDownloadUrls(decoded);
    return book.copyWith(
      coverUrl: hasCover ? book.coverUrl : pick('cover_url'),
      intro: hasIntro ? book.intro : pick('intro'),
      // [fix 2026-08-15] tocUrl 用详情解析出的权威值优先（七猫发现列表
      // book.tocUrl 默认=bookUrl，详情 qmBookInfo 生成真实 chapter-list URL）
      tocUrl: tocUrl ?? book.tocUrl,
      wordCount: hasWord ? book.wordCount : pick('word_count'),
      latestChapterTitle: hasLast
          ? book.latestChapterTitle
          : pick('last_chapter'),
      kind: hasKind ? book.kind : pick('kind'),
      name: book.name.isNotEmpty ? book.name : (name ?? book.name),
      author: book.author.isNotEmpty ? book.author : (author ?? book.author),
      bookType: mergeBookType(book.bookType, freshType),
      downloadUrls: (book.downloadUrls == null || book.downloadUrls!.isEmpty)
          ? (freshUrls != null ? jsonEncode(freshUrls) : book.downloadUrls)
          : book.downloadUrls,
    );
  }

  /// 解析 webbookChapters 返回的 WebChapter 数组（snake_case）
  static List<BookChapter> parseWebChapters(String json, String bookUrl) {
    final decoded = jsonDecode(json);
    if (decoded is! List) return const [];
    return [
      for (final e in decoded)
        if (e is Map)
          BookChapter(
            index: (e['index'] as num?)?.toInt() ?? 0,
            title: e['title']?.toString() ?? '',
            url: e['url']?.toString() ?? '',
            bookUrl: bookUrl,
            isVolume: e['is_volume'] == true,
            isVip: e['is_vip'] == true,
          ),
    ];
  }

  // ===== [批3 P1-3 UI 余项] 文件类书源（type=3）下载列表 =====

  /// WebBookInfo JSON `downloadUrls`（数组）→ 字符串列表；
  /// 缺键/形态不符/空数组返回 null（不用空覆盖）
  static List<String>? _decodeDownloadUrls(Map<Object?, Object?> decoded) {
    final raw = decoded['downloadUrls'];
    if (raw is! List) return null;
    final urls = [
      for (final e in raw)
        if (e != null) e.toString(),
    ].where((u) => u.trim().isNotEmpty).toList();
    return urls.isEmpty ? null : urls;
  }

  /// 是否文件类书源书（对齐 Kotlin Book.isWebFile: isType(BookType.webFile)）
  static bool isWebFileBook(Book book) =>
      (book.bookType & BookType.webFile) != 0;

  /// 解析 books.downloadUrls（JSON 数组字符串）→ 字符串列表；
  /// 空/坏 JSON 容错返回空列表
  static List<String> parseDownloadUrls(String? json) {
    if (json == null || json.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return const [];
      return [
        for (final e in decoded)
          if (e != null) e.toString(),
      ].where((u) => u.trim().isNotEmpty).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 书源 header 字符串 → 请求头 Map（JSON 对象或 key: value 行；
  /// webFile 下载防盗链用。与 reader_comic_screen._parseHeaderMap 同源
  /// 语义——公共化挂本处，漫画侧私有实现待统一，登记）
  static Map<String, String> parseSourceHeaderMap(String header) {
    final trimmed = header.trim();
    if (trimmed.isEmpty) return const {};
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
        }
      } catch (_) {
        // JSON 解析失败走行解析
      }
    }
    final map = <String, String>{};
    for (final line in trimmed.split('\n')) {
      final idx = line.indexOf(':');
      if (idx > 0) {
        map[line.substring(0, idx).trim()] = line.substring(idx + 1).trim();
      }
    }
    return map;
  }

  /// URL 路径文件名（对齐原版 UrlUtil.getFileName 的路径分支：
  /// 取末段含扩展名者；不做 HEAD 响应头取名——登记缺口）。
  /// 文件名取自 downloadUrls 列表构建，非网络行为。
  /// 注意：`Uri.pathSegments` 已完成百分号解码，直接取原始段即可
  ///（手动 decodeComponent 会把含 `%` 的原样文件名误判为非法编码）。
  static String? fileNameFromUrl(String url) {
    final uri = Uri.tryParse(url);
    final segments = uri?.pathSegments ?? const <String>[];
    for (var i = segments.length - 1; i >= 0; i--) {
      final seg = segments[i];
      if (seg.contains('.') && seg.trim().isNotEmpty) return seg;
    }
    return null;
  }

  /// 文件类书源下载条目（对齐原版 BookInfoViewModel.WebFile(url, name)）
  static ({String url, String name, bool isSupported, bool isArchive})
  buildWebFileEntry(Book book, String url) {
    final urlFileName = fileNameFromUrl(url);
    // 原版 fallback：author 空取书名，否则「书名 作者：作者」
    final fallback = book.author.isEmpty
        ? book.name
        : AppStrings.webFileAuthorFallback(book.name, book.author);
    final name = (urlFileName?.trim().isNotEmpty ?? false)
        ? urlFileName!
        : fallback;
    return (
      url: url,
      name: name,
      isSupported: _bookFileRegex.hasMatch(name),
      isArchive: _archiveFileRegex.hasMatch(name),
    );
  }

  /// 详情页文件下载列表（对齐原版 loadWebFile：book.downloadUrls 逐条
  /// 建 WebFile(url, name)；空列表表示无文件可下载）
  static List<({String url, String name, bool isSupported, bool isArchive})>
  buildWebFileList(Book book) {
    return [
      for (final url in parseDownloadUrls(book.downloadUrls))
        buildWebFileEntry(book, url),
    ];
  }

  /// 下载在线文件到临时目录，返回落盘路径（对齐原版 importOrDownloadWebFile
  /// 的取文件步骤）。
  ///
  /// [headers] 供需防盗链的下载地址透传书源 header（JSON 对象形态）。
  /// 已知缺口（原版 AnalyzeUrl 全量能力，本批不实现）：URL option 的
  /// type/webView/charset 解析、响应头取文件名。下载经既有 http 依赖，
  /// 不新增包、不动 FFI。
  static Future<String> downloadWebFile(
    String url, {
    Map<String, String> headers = const {},
    String? fileName,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      throw ArgumentError(AppStrings.webFileInvalidDownloadUrl(url));
    }
    final tempDir = await getTemporaryDirectory();
    final dir = Directory('${tempDir.path}/webFileImport');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final name = (fileName != null && fileName.trim().isNotEmpty)
        ? fileName.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        : 'web-file-${DateTime.now().millisecondsSinceEpoch}';
    final dest = File('${dir.path}/$name');
    final client = http.Client();
    try {
      final request = http.Request('GET', uri)
        ..followRedirects = true
        ..maxRedirects = 5;
      headers.forEach((k, v) => request.headers[k] = v);
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw StateError(AppStrings.webFileDownloadHttpFailed(response.statusCode));
      }
      final sink = dest.openWrite();
      try {
        await response.stream.pipe(sink);
      } catch (_) {
        await sink.close();
        if (dest.existsSync()) dest.deleteSync();
        rethrow;
      }
    } finally {
      client.close();
    }
    if (!dest.existsSync() || dest.lengthSync() == 0) {
      if (dest.existsSync()) dest.deleteSync();
      throw StateError(AppStrings.webFileDownloadEmpty);
    }
    return dest.path;
  }
}
