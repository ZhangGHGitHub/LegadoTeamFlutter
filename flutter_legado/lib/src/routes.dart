import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'l10n/app_strings.dart';
import 'models/models.dart';
import 'screens/about_screen.dart';
import 'screens/ai_chat_screen.dart';
import 'screens/app_log_screen.dart';
import 'screens/browser_screen.dart';
import 'screens/dict_rule_screen.dart';
import 'screens/dict_screen.dart';
import 'screens/audio_screen.dart';
import 'screens/auto_task_screen.dart';
import 'screens/book_info_screen.dart';
import 'screens/bookshelf_manage_screen.dart';
import 'screens/cache_download_screen.dart';
import 'screens/offline_cache_screen.dart';
import 'screens/edit_book_info_screen.dart';
import 'screens/bookmark_screen.dart';
import 'screens/change_cover_screen.dart';
import 'screens/change_source_screen.dart';
import 'screens/explore_show_screen.dart';
import 'screens/file_manage_screen.dart';
import 'screens/font_screen.dart';
import 'screens/highlight_rules_screen.dart';
import 'screens/highlight_tag_rules_screen.dart';
import 'screens/other_settings_screen.dart';
import 'screens/home_screen.dart';
import 'screens/import_screen.dart';
// [首启 4 页引导 | 2026-12-28] 首次启动引导页（对齐参考版 OnboardingScreen）
import 'screens/onboarding_screen.dart';
import 'screens/qrcode_screen.dart';
import 'screens/search_content_screen.dart';
import 'screens/read_record_screen.dart';
import 'screens/reader_screen.dart';
import 'screens/reader_comic_screen.dart';
import 'screens/remote_book_screen.dart';
import 'screens/replace_rules_screen.dart';
import 'screens/replace_rule_edit_screen.dart';
import 'screens/rss_favorites_screen.dart';
import 'screens/rss_source_debug_screen.dart';
import 'screens/rss_source_manage_screen.dart';
import 'screens/rss_screen.dart';
import 'screens/rule_sub_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_home_screen.dart';
// [设置批10a | 2026-11-04] AI 设置/翻译设置/实验室占位页（明确暂未支持）
import 'screens/settings_placeholder_screen.dart';
import 'screens/settings_screen.dart';
// [批9c] 文本阅读器私密闸门（深链兜底；openBook 正常路径已先行验证）
import 'widgets/privacy/private_read_gate.dart';
// [A3] 媒体阅读器私密闸门（漫画/听书/视频）
import 'widgets/privacy/private_book_gate.dart';
import 'screens/source_screen.dart';
import 'screens/source_edit_screen.dart';
import 'screens/rss_source_edit_screen.dart';
import 'screens/source_debug_screen.dart';
import 'screens/read_aloud_config_screen.dart';
// [设置批5a-1 | 2026-11-04] 朗读设置页（常规/引擎与音色/角色与配乐三页签）
import 'screens/read_aloud_settings_screen.dart';
// [批1a | 2026-10-31] 独立「阅读设置」页（对齐参考版 ReadConfigScreen）
import 'screens/read_config_screen.dart';
// [设置批6b-1] 封面设置独立页（对齐参考版 CoverConfigScreen）
import 'screens/cover_settings_screen.dart';
// [设置批6b-2] 封面相册管理页（对齐参考版 CoverAlbumManageScreen）
import 'screens/cover_album_manage_screen.dart';
// [设置批9b] 隐私设置页（应用锁与私密内容，对齐参考版 PrivateConfigScreen）
import 'screens/privacy_settings_screen.dart';
import 'screens/theme_config_screen.dart';
import 'screens/bottom_bar_skin_screen.dart';
import 'screens/toc_screen.dart';
import 'screens/txt_toc_rules_screen.dart';
import 'screens/video_screen.dart';
import 'screens/webdav_settings_screen.dart';
import 'screens/welcome_config_screen.dart';
import 'screens/welcome_screen.dart';

/// 书籍信息页路由参数：Book 对象 + 是否进入即自动开读
///
/// [A4 对齐 B | 2026-09-21 裁决] 书架未读书单击 = 详情页 + 立即自动开读
///（等价重构版 `BookInfoPage(openReaderImmediately: true)`）。长按封面/书名
/// 及其余入口仍直接传 [Book]（走既有分支，行为不变）。
class BookInfoArgs {
  /// 书籍对象
  final Book book;

  /// 目录就绪后自动跳转阅读器（默认 false）
  final bool openReaderImmediately;

  /// [Hero 冲突修复 | 20261227] 来源卡片登记的封面 Hero tag（可空）。
  ///
  /// 详情页封面 Hero 优先用本值、缺省回落 `book-cover:<bookUrl>`。来源
  /// 列表各自命名空间化（如发现页 `book-cover:explore:<bookUrl>`）后，
  /// 同一本书可同时存在于书架/发现两个 keep-alive 标签页（同属 home 路由
  /// 子树）而不产生同 tag 重复 Hero；来源卡片把自身 tag 传过来即可保持
  /// 「列表 → 详情」封面过渡动画配对。见 book_info_screen_builders.part.dart
  /// 封面 Hero 处注释。
  final String? sharedCoverTag;

  const BookInfoArgs({
    required this.book,
    this.openReaderImmediately = false,
    this.sharedCoverTag,
  });
}

/// 路由配置
class AppRoutes {
  static const home = '/';
  static const reader = '/reader';
  static const readerComic = '/reader-comic';
  static const search = '/search';
  static const sources = '/sources';
  static const sourceEdit = '/sources/edit';
  static const exploreShow = '/explore_show';
  static const settings = '/settings';
  static const otherSettings = '/other_settings';
  // [UI_SYNC_REFACTOR S6 | 2026-09-08] 设置主页（集中化分组入口）— Qoder
  static const settingsHome = '/settings_home';
  // [设置批10a | 2026-11-04 用户裁决] AI 设置/翻译设置/实验室占位路由：
  // 仅入口 + 页面壳，明确暂未支持；Rust 能力立项后再替换实现。
  // 使用扁平路径（不嵌在 /settings 下）：Navigator 初始路由会逐段生成
  // '/settings' 中间路由（拉起完整设置页），深链时产生无谓页面栈
  static const aiSettings = '/ai_settings';
  static const translationSettings = '/translation_settings';
  static const labSettings = '/lab_settings';
  // [设置批9b] 隐私设置页（应用锁与私密内容；扁平路径同上）
  static const privacy = '/privacy';
  static const cacheDownloads = '/cache_downloads';
  // [UI-fix v2.0.17 | 2026-08-11] 离线缓存页（对齐原版 CacheActivity 书籍列表）— Reasonix
  static const offlineCache = '/offline_cache';
  static const rss = '/rss';
  static const ruleSub = '/rule_sub';
  static const audio = '/audio';
  static const bookInfo = '/book_info';
  static const editBookInfo = '/edit_book_info';
  static const changeSource = '/change_source';
  static const readingStats = '/reading_stats'; // 历史别名，重定向到阅读记录
  static const readRecord = '/read_record';
  static const bookmarks = '/bookmarks';
  static const replaceRules = '/replace_rules';
  // [A3 形态对齐 | full-stack-engineer + UI] 替换规则整页编辑器
  static const replaceRuleEdit = '/replace_rule_edit';
  static const autoTasks = '/auto_tasks';
  static const sourceDebug = '/sources/debug';
  static const rssSourceEdit = '/rss/edit';
  static const readAloudConfig = '/read_aloud_config';
  // [设置批5a-1 | 2026-11-04] 朗读设置（三页签：常规/引擎与音色/角色与配乐）
  static const readAloudSettings = '/read_aloud_settings';
  // [批1a | 2026-10-31] 独立「阅读设置」页（设置主页「阅读界面」入口）
  static const readConfig = '/read_config';
  // [设置批6b-1] 封面设置独立页（设置主页一级入口）
  static const coverSettings = '/cover_settings';

  // [设置批6b-2] 封面相册管理（封面设置「默认封面」选择 Sheet 内的入口）
  static const coverAlbums = '/cover_albums';
  static const themeConfig = '/theme_config';
  static const bottomBarSkin = '/bottom_bar_skin';
  static const importBooks = '/import_books';
  static const remoteBooks = '/remote_books';
  // [分组管理面板化 | 20261227] bookGroups 整页路由已删除：分组管理改为
  // 底部面板 widgets/bookshelf/group_manage_sheet.dart（对齐参考版
  // GroupManageSheet），入口直接调 showGroupManageSheet。
  static const bookshelfManage = '/bookshelf/manage';
  static const searchContent = '/search_content';
  // [UI-fix v2.0.3 | 2026-08-08] 新增独立目录页路由（对齐原版 TocActivity） — Qoder
  static const toc = '/toc';
  static const about = '/about';
  static const appLog = '/app_log';
  // discover 路由已删除（原版不存在的功能）
  // [UI-fix v2.0.2 | 2026-08-06] 结构治理：删除 rssConfig 路由（原版无此页，订阅源管理统一走 rssSourceManage）— Qoder
  static const rssSourceManage = '/rss/manage';
  static const rssFavorites = '/rss/favorites';
  static const rssSourceDebug = '/rss/source_debug';
  static const changeCover = '/change_cover';
  static const txtTocRules = '/txt_toc_rules';
  static const dict = '/dict';
  // [C2 批2 | full-stack-engineer + UI] 字典规则管理页（对齐原版 DictRuleActivity）
  static const dictRule = '/dict_rule';
  // [M1 我的页信息架构 | full-stack-engineer + UI] AI 聊天占位页
  // （用户裁决 2026-11-03：先做入口 + 页面壳，不接 LLM）
  static const aiChat = '/ai_chat';
  static const fonts = '/fonts';
  static const highlightRules = '/highlight_rules';
  // [批3 | 审核 P0-2] 高亮标签规则管理屏（书籍详情页标签按正则分组高亮，
  // 契约 §2.57）；「我的→高亮标签规则」入口指向此处（名实修正）。
  static const highlightTagRules = '/highlight_tag_rules';
  static const fileManage = '/file_manage';
  static const qrcode = '/qrcode';
  static const welcome = '/welcome';
  // [首启 4 页引导 | 2026-12-28] 首次启动引导页（闪屏结束后按首启标志分流）
  static const onboarding = '/onboarding';
  static const welcomeConfig = '/welcome_config';
  static const browser = '/browser';
  static const video = '/video';
  static const webdavSettings = '/webdav_settings';
  // rssArticles 和 rssArticleDetail 通过 Navigator.push 传参，不在此注册

  static Map<String, WidgetBuilder> get routes => {
    home: (_) => const HomeScreen(),
    // [批9c] 深链/直接 push 的兜底：未授权时 gate 用全屏锁定页取代阅读器，
    // 阅读器组件在该分支根本不会组合。
    reader: (_) => const PrivateReadGate(child: ReaderScreen()),
    readerComic: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      final bookUrl = args is String
          ? args
          : (args is Map ? (args['bookUrl'] as String? ?? '') : '');
      // [A3] 漫画阅读器私密闸门：未授权时不组合阅读器（不取目录/不联网）
      return PrivateBookGate(
        bookUrl: bookUrl,
        title: AppStrings.privateComicTitle,
        description: AppStrings.privateComicDesc,
        actionText: AppStrings.verifyAndRead,
        child: ReaderComicScreen(bookUrl: bookUrl),
      );
    },
    search: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      String? initialQuery;
      List<String>? sourceUrls;
      List<String>? initialGroups;
      if (args is String) {
        initialQuery = args;
      } else if (args is Map) {
        if (args['query'] is String) {
          initialQuery = args['query'] as String;
        }
        // 发现页「搜索」入口：预选指定书源（发现页修复 R2）
        if (args['sourceUrl'] is String) {
          sourceUrls = [args['sourceUrl'] as String];
        } else if (args['sourceUrls'] is List) {
          sourceUrls = (args['sourceUrls'] as List)
              .whereType<String>()
              .toList();
        }
        // 路由 groups 参数：预选搜索分组（对齐原版 receiptIntent searchScope）
        if (args['groups'] is List) {
          initialGroups = (args['groups'] as List).whereType<String>().toList();
        }
      }
      return SearchScreen(
        initialQuery: initialQuery,
        initialSourceUrls: sourceUrls,
        initialGroups: initialGroups,
      );
    },
    sources: (_) => const SourceScreen(),
    sourceEdit: (context) {
      // 发现页编辑入口传入完整 BookSource 对象；未传入则新建
      //（此前忽略 arguments → 打开空表单，「编辑页没有书源信息」根因）
      final args = ModalRoute.of(context)?.settings.arguments;
      return SourceEditScreen(source: args is BookSource ? args : null);
    },
    exploreShow: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      final exploreArgs = args is ExploreShowArgs ? args : null;
      return ExploreShowScreen(args: exploreArgs);
    },
    settings: (_) => const SettingsScreen(),
    settingsHome: (_) => const SettingsHomeScreen(),
    // [设置批10a | 2026-11-04] 三个占位页：无输入/网络/开关，仅说明暂未支持
    aiSettings: (_) => const SettingsPlaceholderScreen.ai(),
    translationSettings: (_) => const SettingsPlaceholderScreen.translation(),
    labSettings: (_) => const SettingsPlaceholderScreen.lab(),
    // [设置批9b] 隐私设置页（应用锁与私密内容）
    privacy: (_) => const PrivacySettingsScreen(),
    otherSettings: (_) => const OtherSettingsScreen(),
    cacheDownloads: (_) => const CacheDownloadScreen(),
    offlineCache: (_) => const OfflineCacheScreen(),
    rss: (_) => const RssScreen(),
    ruleSub: (_) => const RuleSubScreen(),
    audio: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      // 路由参数规范化：优先接收 Book 对象
      final Book? book = args is Book ? args : null;
      final String bookUrl;
      final String bookName;
      if (book != null) {
        bookUrl = book.bookUrl;
        bookName = book.name;
      } else if (args is Map<String, String>) {
        bookUrl = args['bookUrl'] ?? '';
        bookName = args['bookName'] ?? '';
      } else {
        bookUrl = '';
        bookName = '';
      }
      // [A3] 听书播放器私密闸门：未授权时不组合播放器（不取章节/不联网）
      return PrivateBookGate(
        bookUrl: bookUrl,
        book: book,
        title: AppStrings.privateAudioTitle,
        description: AppStrings.privateAudioDesc,
        actionText: AppStrings.verifyAndListen,
        child: book != null
            ? AudioScreen(book: book)
            : bookUrl.isEmpty && bookName.isEmpty
            ? const AudioScreen()
            : AudioScreen(bookUrl: bookUrl, bookName: bookName),
      );
    },
    bookInfo: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      // [A4 对齐 B | 2026-09-21 裁决] BookInfoArgs：书架未读书单击
      // = 详情页 + 立即自动开读（openReaderImmediately）
      if (args is BookInfoArgs) {
        return BookInfoScreen(
          book: args.book,
          openReaderImmediately: args.openReaderImmediately,
          // [Hero 冲突修复 | 20261227] 来源卡片封面 Hero tag 透传
          sharedCoverTag: args.sharedCoverTag,
        );
      }
      // 路由参数规范化：优先接收 Book 对象
      if (args is Book) {
        return BookInfoScreen(book: args);
      }
      // 向后兼容：支持 String(bookUrl) 传参
      final bookUrl = args is String ? args : '';
      return BookInfoScreen(bookUrl: bookUrl);
    },
    editBookInfo: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      // 路由参数规范化：接收 Book 对象
      if (args is Book) {
        return EditBookInfoScreen(book: args);
      }
      // 缺少书籍对象时回退到首页，避免崩溃
      return const HomeScreen();
    },
    changeSource: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      // 路由参数规范化：优先接收 Book 对象
      if (args is Book) {
        return ChangeSourceScreen(book: args);
      }
      // 向后兼容：支持 Map<String, String> 传参
      if (args is Map<String, String>) {
        return ChangeSourceScreen(
          bookUrl: args['bookUrl'] ?? '',
          bookName: args['bookName'] ?? '',
          author: args['author'] ?? '',
          currentSourceUrl: args['currentSourceUrl'] ?? '',
        );
      }
      return const ChangeSourceScreen();
    },
    readingStats: (_) => const ReadRecordScreen(),
    readRecord: (_) => const ReadRecordScreen(),
    bookmarks: (_) => const BookmarkScreen(),
    replaceRules: (context) {
      // [UI-fix v2.0.2 | 2026-08-06] 支持 String 路由参数：阅读器长按
      // 选中文本作为新规则 pattern 预填 — Qoder
      final args = ModalRoute.of(context)?.settings.arguments;
      final pattern = args is String ? args : null;
      return ReplaceRulesScreen(initialPattern: pattern);
    },
    replaceRuleEdit: (context) {
      // [A3 形态对齐 | full-stack-engineer + UI] 替换规则整页编辑器：
      // 路由参数 ReplaceRule（编辑既有规则）或 String（新建时
      // pattern 预填，对标原版 startIntent pattern 预填语义）
      final args = ModalRoute.of(context)?.settings.arguments;
      return ReplaceRuleEditScreen(
        rule: args is ReplaceRule ? args : null,
        prefillPattern: args is String ? args : null,
      );
    },
    autoTasks: (context) {
      // [UI-fix v2.0.3 | 2026-08-09] 支持按任务编辑/预建新建路由参数
      //（Task #39 §5.11-2）：Map<String,dynamic>
      // {'editTaskId': String} 或 {'newTask': Map<String,dynamic>}，
      // is Map 运行时兼容判定 — Qoder
      final args = ModalRoute.of(context)?.settings.arguments;
      if (args is Map) {
        final editId = args['editTaskId'];
        final newTask = args['newTask'];
        return AutoTaskScreen(
          initialEditTaskId: editId is String ? editId : null,
          initialNewTask: newTask is Map
              ? Map<String, dynamic>.from(newTask)
              : null,
        );
      }
      return const AutoTaskScreen();
    },
    sourceDebug: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      final sourceUrl = args is String ? args : null;
      return SourceDebugScreen(sourceUrl: sourceUrl);
    },
    rssSourceEdit: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      final source = args is RssSource ? args : null;
      return RssSourceEditScreen(source: source);
    },
    readAloudConfig: (_) => const ReadAloudConfigScreen(),
    // [设置批5a-1] 朗读设置页（常规/引擎与音色/角色与配乐）
    readAloudSettings: (_) => const ReadAloudSettingsScreen(),
    // [批1a | 2026-10-31] 独立「阅读设置」页（三组：屏幕/页面控制/其他）
    readConfig: (_) => const ReadConfigScreen(),
    // [设置批6b-1] 封面设置（默认封面/书名作者/描边阴影/仅 WiFi）
    coverSettings: (_) => const CoverSettingsScreen(),
    // [设置批6b-2] 封面相册管理（新建/重命名/删除/日夜间图片）
    coverAlbums: (_) => const CoverAlbumManageScreen(),
    themeConfig: (_) => const ThemeConfigScreen(),
    bottomBarSkin: (_) => const BottomBarSkinScreen(),
    importBooks: (_) => const ImportScreen(),
    remoteBooks: (_) => const RemoteBookScreen(),
    bookshelfManage: (_) => const BookshelfManageScreen(),
    searchContent: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      // 路由参数规范化：优先接收 Book 对象
      if (args is Book) {
        return SearchContentScreen(book: args);
      }
      // [UI-fix v2.0.2 | 2026-08-06] 支持 Map 传参 {book, query}：
      // 阅读器长按选中文本作为初始查询词 — Qoder
      if (args is Map && args['book'] is Book) {
        final query = args['query'];
        return SearchContentScreen(
          book: args['book'] as Book,
          initialQuery: query is String ? query : null,
        );
      }
      // 向后兼容：支持 Map<String, String> 传参
      if (args is Map<String, String>) {
        return SearchContentScreen(
          bookUrl: args['bookUrl'] ?? '',
          bookName: args['bookName'] ?? '',
        );
      }
      return const SearchContentScreen();
    },
    about: (_) => const AboutScreen(),
    // [UI-fix v2.0.3 | 2026-08-08] 独立目录页（对齐原版 TocActivity）：
    // 优先接收 Book 对象，兼容 Map 传参（is Map 运行时判定规范） — Qoder
    toc: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      if (args is Book) {
        return TocScreen(book: args);
      }
      if (args is Map && args['book'] is Book) {
        return TocScreen(book: args['book'] as Book);
      }
      // 缺少书籍对象时回退到首页，避免崩溃
      return const HomeScreen();
    },
    appLog: (_) => const AppLogScreen(),
    rssSourceManage: (_) => const RssSourceManageScreen(),
    rssFavorites: (_) => const RssFavoritesScreen(),
    rssSourceDebug: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      final sourceUrl = args is String ? args : null;
      return RssSourceDebugScreen(sourceUrl: sourceUrl);
    },
    changeCover: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      // 路由参数规范化：优先接收 Book 对象
      if (args is Book) {
        return ChangeCoverScreen(book: args);
      }
      // 向后兼容：支持 Map<String, String> 传参
      if (args is Map<String, String>) {
        return ChangeCoverScreen(
          bookUrl: args['bookUrl'] ?? '',
          bookName: args['bookName'] ?? '',
          currentCover: args['coverUrl'],
        );
      }
      return const ChangeCoverScreen();
    },
    txtTocRules: (_) => const TxtTocRulesScreen(),
    dict: (_) => const DictScreen(),
    // [C2 批2 | full-stack-engineer + UI] 字典规则管理页
    dictRule: (_) => const DictRuleScreen(),
    // [M1 我的页信息架构 | full-stack-engineer + UI] AI 聊天占位页：
    // 「我的 → 其他」入口默认落点，亦可供深链直接打开（route 名稳定）
    aiChat: (_) => const AiChatScreen(),
    // [C3 标题字体] 标题字体入口经 arguments 传 'title'（默认 'body' 保持
    // 既有调用方兼容）— full-stack-engineer
    fonts: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      return FontScreen(target: args is String ? args : 'body');
    },
    highlightRules: (_) => const HighlightRulesScreen(),
    highlightTagRules: (_) => const HighlightTagRulesScreen(),
    fileManage: (_) => const FileManageScreen(),
    qrcode: (_) => const QrcodeScreen(),
    welcome: (_) => const WelcomeScreen(),
    // [首启 4 页引导 | 2026-12-28] 首次启动引导页
    onboarding: (_) => const OnboardingScreen(),
    welcomeConfig: (_) => const WelcomeConfigScreen(),
    browser: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      // 平台桥接分发携带 url/html/title（Task #114）— QoderCN
      // 路由参数统一 is Map 运行时兼容判定（Map<String,dynamic> 规范）
      if (args is Map) {
        return BrowserScreen(
          initialUrl: args['url']?.toString(),
          initialHtml: args['html']?.toString(),
          title: args['title']?.toString(),
        );
      }
      final url = args is String ? args : null;
      return BrowserScreen(initialUrl: url);
    },
    video: (context) {
      final args = ModalRoute.of(context)?.settings.arguments;
      // [V-B3] 悬浮窗回全屏：原生交回已解析 URL/位置，直接续播
      if (args is VideoScreenArgs) {
        return PrivateBookGate(
          // 直链回全屏（book == null）没有书籍身份：不做私密判定
          bookUrl: args.book?.bookUrl ?? '',
          book: args.book,
          title: AppStrings.privateVideoTitle,
          description: AppStrings.privateVideoDesc,
          actionText: AppStrings.verifyAndPlay,
          child: VideoScreen(
            videoUrl: args.videoUrl,
            title: args.title,
            book: args.book,
            presetUrl: args.presetUrl,
            presetHeaders: args.presetHeaders,
            presetMpdPath: args.presetMpdPath,
            initialResumeMs: args.initialResumeMs,
            initialChapterIndex: args.initialChapterIndex,
            initialSpeed: args.initialSpeed,
            initialPlaying: args.initialPlaying,
          ),
        );
      }
      if (args is Map<String, String>) {
        // 直链播放无书籍身份：无法判定私密，闸门按空 URL 放行
        return PrivateBookGate(
          bookUrl: '',
          title: AppStrings.privateVideoTitle,
          description: AppStrings.privateVideoDesc,
          actionText: AppStrings.verifyAndPlay,
          child: VideoScreen(
            videoUrl: args['videoUrl'] ?? '',
            title: args['title'] ?? AppStrings.videoPlayTitle,
          ),
        );
      }
      // [UI-fix v2.0.12] 视频源书籍：章节列表 + 当前章播放（对齐原版
      // VideoPlayerActivity 接收 bookUrl 语义）— Reasonix
      if (args is Book) {
        return PrivateBookGate(
          bookUrl: args.bookUrl,
          book: args,
          title: AppStrings.privateVideoTitle,
          description: AppStrings.privateVideoDesc,
          actionText: AppStrings.verifyAndPlay,
          child: VideoScreen(videoUrl: '', title: args.name, book: args),
        );
      }
      return const VideoScreen(videoUrl: '');
    },
    webdavSettings: (_) => const WebDavSettingsScreen(),
  };

  // [UI-fix v2.0.167] 转场时长分档（对齐参考仓 NavDisplay：默认 700ms 交叉
  // 淡入淡出 / BookInfo 条件 300ms / ReadBook 600ms）。MaterialPageRoute 硬编码
  // 300ms 不可配，routes: map 写法无法分档——故改走 onGenerateRoute + 子类覆盖。
  /// Android 转场时长分档；非 Android 返回 null（维持平台默认 300ms）。
  @visibleForTesting
  static Duration? tieredTransitionDurationFor(String? name) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    return switch (name) {
      reader || readerComic => const Duration(milliseconds: 600),
      bookInfo => const Duration(milliseconds: 300),
      _ => const Duration(milliseconds: 700),
    };
  }

  static Route<dynamic> generateRoute(RouteSettings settings) {
    // [A2 形态对齐 | full-stack-engineer + UI] 换源页改用「底部弹层」形态
    // （对标原版 ChangeBookSourceDialog BaseDialogFragment + 参考版 kazusa
    // 底部弹层实机截图）：非不透明路由承载——半透明遮罩压住前页、面板自底部
    // 滑入；5 处调用方仍走 pushNamed 并回收新 bookUrl 路由结果，不改。
    if (settings.name == changeSource) {
      return _ChangeSourceSheetRoute(
        builder: routes[changeSource]!,
        settings: settings,
      );
    }
    final builder = routes[settings.name] ?? (_) => const HomeScreen();
    return _TieredRoute<void>(
      builder: builder,
      settings: settings,
      duration: tieredTransitionDurationFor(settings.name),
    );
  }
}

/// [A2 形态对齐 | full-stack-engineer + UI] 换源底部弹层路由：
/// - 非不透明（opaque: false）+ black54 屏障：前页保持可见并被半透明遮罩压暗
///   （Material 3 模态浮层遮罩规范值）
/// - 内容自底部上滑入场（bottom sheet 滑入/滑出，easeOutCubic/easeInCubic）
/// - 关闭语义对齐原版 DialogFragment dismiss：点遮罩 / 下滑面板 / 系统返回键
///   均 pop 本路由；路由结果回传新 bookUrl（调用方 is String 判定不变）
class _ChangeSourceSheetRoute extends PageRouteBuilder<dynamic> {
  _ChangeSourceSheetRoute({
    required WidgetBuilder builder,
    required super.settings,
  }) : super(
         // pageBuilder 为三参 RoutePageBuilder（context, animation, page），
         // 仅取 context 构建页面（转场由 transitionsBuilder 驱动）
         pageBuilder: (context, _, _) => builder(context),
         opaque: false,
         // 遮罩压暗视觉由 barrierColor 承担（M3 模态浮层遮罩规范值）；
         // 页内全屏命中层实现「点遮罩关闭」
         barrierColor: Colors.black54,
         transitionDuration: const Duration(milliseconds: 300),
         reverseTransitionDuration: const Duration(milliseconds: 250),
         // [A2 形态对齐 | full-stack-engineer + UI] 面板自底部上滑入场；
         // 反向（关闭）整块内容下滑出屏 + 屏障淡出——同时承接「下滑松手
         // 关闭」的收尾动画（页面侧拖拽位移保持冻结，与反向滑出视觉叠加）
         transitionsBuilder: (context, animation, secondaryAnimation, child) {
           final curved = CurvedAnimation(
             parent: animation,
             curve: Curves.easeOutCubic,
             reverseCurve: Curves.easeInCubic,
           );
           return SlideTransition(
             position: Tween<Offset>(
               begin: const Offset(0, 1),
               end: Offset.zero,
             ).animate(curved),
             child: child,
           );
         },
       );
}

/// 转场时长可覆盖的 MaterialPageRoute（[UI-fix v2.0.167]，配合主题层
/// 全站 crossfade builder；duration 为 null 时维持平台默认 300ms——
/// iOS/桌面不参与分档，避免改变既有手感）
class _TieredRoute<T> extends MaterialPageRoute<T> {
  _TieredRoute({
    required super.builder,
    required super.settings,
    this.duration,
  });

  final Duration? duration;

  @override
  Duration get transitionDuration => duration ?? super.transitionDuration;
}
