# 参考版 UI 功能面 vs 我方 Flutter UI 覆盖度审查报告（只读）

- 审查日期：2026-12-26
- 审查线：线1（参考版 UI 屏覆盖度）
- 我方基线：`D:\OH-WorkSpace\LegadoTeam\legado` @ `bb5713dc34`，`flutter_legado/pubspec.yaml` version `2.0.520+521`
- 参考版基线：`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3` @ `main` `701943e704`（当前本地 HEAD；任务书所述 `bba5c64` 为同步记录，实际以本地 HEAD 为准）
- 原版交叉核对：`D:\OH-WorkSpace\LegadoTeam\legado-upstream` @ 当前工作树
- 方法：只读源码遍历（`ui/` 全量 Kotlin 文件清单 + `find`/`grep` 高置信 ASCII 关键词命中 + 中文关键词经 `python -X utf8` 检索），逐模块核对 `flutter_legado/lib/src/**` 与我方 `rust/**`，未修改任何代码、未 commit。所有结论附文件路径/行号可复核。
- 判定口径：双基准（原版或参考版任一侧存在即应有能力）。四类：✅ 已实现 / 🟡 部分实现 / ❌ 缺失 / ⛔ 有意不做或阻塞待裁决（附依据）。
- 计数说明：按「参考模块 / 功能面」细分 69 项（`book`、`config`、`main`、`rss` 按子模块拆行；`animation`/`theme`/`util`/`widget` 为工具/组件/主题库，按等价能力计 ✅）。

---

## 一、模块覆盖度总表

统计（69 项）：**✅ 47 / 🟡 13 / ❌ 3 / ⛔ 6**

| # | 参考模块 / 功能面 | 参考版实现证据（`legado-with-MD3/app/src/main/java/io/legado/app/ui/` 等） | 我方实现证据（`flutter_legado/lib/src/...`） | 判定 | 缺口摘要 |
|---|---|---|---|---|---|
| 1 | about | `about/AboutScreen.kt`、`MiuixAboutScreen.kt`、`CrashReportScreen.kt`、`UpdateDialog.kt` | `screens/about_screen.dart`、`screens/app_log_screen.dart`、`widgets/crash_log_dialog.dart`、`widgets/update_dialog.dart` | ✅ | 崩溃报告以崩溃日志对话框等价覆盖 |
| 2 | ai（AI 对话 + AI 配置 + 阅读器 AI） | `ai/chat/AiChatScreen.kt`、`AiChatMessageParts.kt`、`AiThinkingCard.kt`、`AiGeneratingMessageContent.kt`、`AiReasoningModeButton.kt`、`AiTaskResultSheet.kt`；`config/ai/*`（5 屏） | `screens/ai_chat_screen.dart`（32 行占位）、`screens/settings_placeholder_screen.dart`（`ai` 占位）、`routes.dart`（`/ai_chat`、`/ai_settings`） | ⛔ | 仅入口+占位壳；Rust 无 LLM 能力，用户裁决占位（`docs/SETTINGS_GAP_SCOPE_20261030.md`、`docs/MY_PAGE_ALIGNMENT_PLAN_20261103.md`、设置批10a 2026-11-04、M1 2026-11-03） |
| 3 | animation | `animation/DampedDragAnimation.kt`、`InteractiveHighlight.kt`（共享工具，无屏） | `widgets/`、`widgets/reader/turn/*`、`widgets/md3_animated_text_line.dart` 等 | ✅ | 工具类，无独立屏 |
| 4 | association | `FileAssociationActivity.kt`、`OnLineImportActivity.kt`、`OpenUrlConfirmActivity/Dialog.kt`、`VerificationCodeActivity/Dialog.kt`、`AddToBookshelfDialog.kt`、`Import{DictRule,HttpTts,ReplaceRule,RssSource,Theme,TxtTocRule}Dialog.kt` | `screens/association_import_dialog.dart`、`screens/archive_import_dialog.dart`、`services/deep_link_service.dart`、`widgets/open_url_confirm_dialog.dart`、`widgets/verification_code_listener.dart`、`screens/source_login_screen.dart`、`screens/webview_login_screen.dart`、`providers/association/association_notifier.dart`、`providers/association/association_state.dart:9-23`（ImportType 9 类） | 🟡 | 缺 `AddToBookshelfDialog`（书籍 URL 探测书源并入架；参考由 `OnLineImportActivity.kt:83`、`RssJsExtensions.kt:67` 调用）与文件关联保存目录选择（`defaultBookTreeUri`/`FilePickerSheet`） |
| 5 | book/audio | `book/audio/AudioPlayScreen.kt`、`AudioPlayCoordinator.kt` | `screens/audio_screen.dart`（播放/预下载/批量缓存） | ✅ | `audio_screen.dart:1358` 注明「缓存目录」入口未做（低优） |
| 6 | book/bookmark | `book/bookmark/AllBookmarkScreen.kt` | `screens/bookmark_screen.dart` | ✅ | — |
| 7 | book/cache/manage | `book/cache/manage/BookCacheManageScreen.kt`、`BookCacheListSort.kt`、`ChapterCacheStatus.kt` | `screens/offline_cache_screen.dart`、`screens/cache_download_screen.dart` | 🟡 | 缺缓存列表排序（`BookCacheListSort`）、下载中/等待/失败分组统计头与「未在书架组」未见 |
| 8 | book/changecover | `book/changecover/ChangeCoverViewModel.kt` | `screens/change_cover_screen.dart` | ✅ | — |
| 9 | book/changesource | `book/changesource/ChangeBookSourceComposeViewModel.kt`、`ChangeChapterSourceContract.kt`、`ChangeSourceMigrationOptionsSheet.kt`、`ChangeSourceConfig.kt` | `screens/change_source_screen.dart`（底部弹层，A2 已对齐）、`widgets/reader/change_chapter_source_sheet.dart`、`widgets/reader/change_source_flow.dart` | 🟡 | 缺 `ChangeSourceMigrationOptionsSheet`（迁移阅读进度/分组/封面/分类/备注/作者/阅读设置 + 删除已下载章节；我方 grep `迁移/migrat` 0 命中） |
| 10 | book/conflict | `book/conflict/BookshelfConflictController.kt`；`widget/components/conflict/BookshelfConflictSheet.kt`（调用点：`SearchScreen.kt:795`、`ExploreShowScreen.kt:269`、`BookInfoScreen.kt:610`、`HomeScreen.kt:374`、`ChangeSourceSheet.kt:502`） | 无；我方全库 grep `BookshelfConflict`/`coexist`/`共存`/`migrate` 零命中 | ❌ | 加入书架同名冲突（共存/迁移）全链路缺失 |
| 11 | book/explore | `book/explore/ExploreShowScreen.kt` | `screens/explore_show_screen.dart`、`providers/explore/explore_show_*` | ✅ | — |
| 12 | book/group | `book/group/GroupEditSheet.kt`、`GroupViewModel.kt` | `screens/book_group_screen.dart`、`widgets/group_manage_dialog.dart` | ✅ | 标签分组规则另见 #65 |
| 13 | book/import/local | `book/import/local/ImportBookScreen.kt`、`ImportBook.kt` | `screens/import_screen.dart`、`screens/archive_import_dialog.dart` | ✅ | — |
| 14 | book/import/remote | `book/import/remote/RemoteBookScreen.kt`、`RemoteBookSort.kt`、`ServersViewModel.kt`、`ServerConfigViewModel.kt` | `screens/remote_book_screen.dart`（服务器配置 + WebDAV 浏览导入） | ✅ | — |
| 15 | book/info | `book/info/BookInfoScreen.kt`、`edit/BookInfoEditScreen.kt`、`BookInfoReadRecordSheet.kt`、`ShelfDeleteSheet.kt`、`BookInfoSheets.kt` | `screens/book_info_screen.dart`（+`_builders/_dialogs/_load.part.dart`）、`screens/edit_book_info_screen.dart`（阅读记录开关/移出书架确认见 `book_info_screen_builders.part.dart:533-552,2229-2257`） | ✅ | — |
| 16 | book/knowledge | `book/knowledge/BookCharacterList/Detail/NetworkScreen.kt`、`BookEventList/DetailScreen.kt`、`BookKnowledgeList/DetailScreen.kt`、`CharacterAvatarCropDialog.kt` 等 20+ 文件 | `screens/book_info_screen_builders.part.dart:1738-1773`（详情页角色区块）、`widgets/character_manage_dialog.dart`、`providers/book_info/characters_provider.dart`、`related_books_provider.dart` | 🟡 | `character_manage_dialog.dart` 头注明确「5 个知识/关系页面明确不在本轮范围」：角色列表/详情/关系网、事件列表/详情、知识列表/详情、头像裁切缺失 |
| 17 | book/manage | `book/manage/BookshelfManageScreen.kt` | `screens/bookshelf_manage_screen.dart` | ✅ | — |
| 18 | book/manga | `book/manga/MangaReaderScreen.kt`、`MangaSettingsPanel.kt`、`MangaReaderSheets.kt` 等 | `screens/reader_comic_screen.dart`（+`screens/reader_comic/*`）、`widgets/manga/manga_config_sheet.dart` | ✅ | 核心阅读/配置已具备（本审查未逐像素复核） |
| 19 | book/read | `book/read/ReadBookScreen.kt` 及 46 个 `sheet/*`（含 `ContentEditSheet`、`AutoReadSheet`、`SimulatedReadingSheet`、`BgmSceneSheet`、`Ai*Sheet`、`HighlightRuleConfigSheet`、`ShadowSetSheet`、`UnderlineConfigSheet`、`PhotoSheet` 等） | `screens/reader_screen.dart`、`reader_config_panel*.dart`、`reader_menu_system_panel.dart`、`reader_theme_screen.dart`、`widgets/reader/*`（含 `reader_settings_sheet*`、`click_action_config_sheet`、`page_key_config_sheet`、`text_processing_sheet`、`text_select_menu_config_sheet`、`marking_sheet`、`effective_replaces_sheet`、`change_chapter_source_sheet`、`reader_download_dialog`、`reader_charset_dialog`、`eye_protection_config_sheet` 等） | 🟡 | 缺/未对齐子弹层：AI 类 5 个（阻塞 AI）、`ContentEditSheet`（正文编辑，grep 0）、`AutoReadSheet`（自动朗读，grep 0）、`SimulatedReadingSheet`（模拟阅读）、`BgmSceneSheet`（阻塞朗读域）、描边/阴影/下划线样式独立配置（仅零散命中）、阅读器内 `HighlightRuleConfigSheet/EditSheet`、`PhotoSheet`、`FloatingBarIconConfigSheet` |
| 20 | book/readaloud | `book/readaloud/player/ReadAloudPlayerScreen.kt`、`cache/TtsCacheScreen.kt`、`cast/BgmPoolScreen.kt`、`VoicePoolScreen.kt`、`VoiceEffectScreen.kt`、`MultiRoleRecognitionScreen.kt`、`MultiRoleRuleScreen.kt`、`RegexCastRuleScreen.kt`、`CastCapsuleStyleScreen.kt`、`casting/BookVoiceCastingScreen.kt`、`cloudtts/CloudTtsScreen.kt`、`ReadAloudTimerSheet.kt`/`ReadAloudVoiceSheet.kt` 等 | `screens/audio_screen.dart`、`screens/read_aloud_settings_screen.dart`、`screens/read_aloud_config_screen.dart`、`widgets/read_aloud_bar.dart`、`widgets/read_aloud_timer_sheet.dart` | 🟡 | `read_aloud_settings_screen.dart` 头注：多角色/BGM/AI 场景置灰「暂未支持」；缺多角色识别/规则、正则角色、角色配音、音效、语音池、BGM 池/场景、云 TTS、TTS 缓存管理页 |
| 21 | book/readRecord | `book/readRecord/ReadRecordScreen.kt`、`ReadRecordOverviewScreen.kt`、`component/ReadRecordCharts.kt`、`ReadRecordStats.kt` | `screens/read_record_screen.dart`、`screens/read_record_daily_view.dart`、`widgets/md3_heatmap_calendar.dart` | 🟡 | 缺概览统计图表页（Overviews/Charts） |
| 22 | book/search | `book/search/SearchScreen.kt`、`SearchScope.kt`、`ScopeSelectSheet.kt`、`SearchSourceSection.kt` | `screens/search_screen.dart`（+`_builders/_helpers/_scope_sheet.part.dart`） | ✅ | — |
| 23 | book/searchContent | `book/searchContent/SearchContentScreen.kt` | `screens/search_content_screen.dart` | ✅ | — |
| 24 | book/source/debug | `book/source/debug/BookSourceDebugScreen.kt` | `screens/source_debug_screen.dart` | ✅ | — |
| 25 | book/source/edit | `book/source/edit/BookSourceEditScreen.kt` | `screens/source_edit_screen*.dart` | ✅ | — |
| 26 | book/source/manage | `book/source/manage/BookSourceScreen.kt`、`BookSourceSort.kt`、`CheckSourceBottomSheet.kt` | `screens/source_screen*.dart`（校验在 `source_screen_actions.part.dart:269`） | ✅ | — |
| 27 | book/toc | `book/toc/TocScreen.kt`、`TocHierarchy.kt`（`filterCollapsedToc` 支持多级 `tocLevel` 与卷折叠） | `screens/toc_screen.dart`（卷行 1373-1382、当前章定位；HEAD 无 `tocLevel`/折叠实现，grep 0 命中） | 🟡 | 缺多层级目录与卷折叠（`TocHierarchy`） |
| 28 | book/toc/rule（含 preview） | `book/toc/rule/TxtRuleScreen.kt`、`rule/preview/TxtTocRulePreviewScreen.kt` | `screens/txt_toc_rules_screen.dart`（本地正则预览 434-463）、`widgets/reader/reader_toc_rule_dialog.dart` | ✅ | 预览以页内本地正则预览实现 |
| 29 | browser | `browser/WebViewRouteScreen.kt`、`WebViewModel.kt` | `screens/browser_screen.dart`、`screens/webview_login_screen.dart` | ✅ | — |
| 30 | config/ai | `config/ai/AiConfigScreen.kt`、`AiModelEditScreen.kt`、`AiProviderEditScreen.kt`、`prompt/AiPromptConfigScreen.kt`、`summary/AiSummaryConfigScreen.kt` | `screens/settings_placeholder_screen.dart`（`.ai`） | ⛔ | 与 #2 同源：仅占位入口 |
| 31 | config/backupConfig | `config/backupConfig/BackupConfigScreen.kt`、`BackupRestoreOptionSheets.kt` | `screens/webdav_settings_screen.dart`（头注 107-114：WebDAV/备份恢复/忽略/仅保留最新/自动检查/导入旧版/日志） | ✅ | — |
| 32 | config/bookshelfConfig | `config/bookshelfConfig/BookshelfManageScreenConfig.kt`（配置对象，无独立屏） | `widgets/bookshelf/bookshelf_config_sheet.dart`、`screens/bookshelf_manage_screen.dart` | ✅ | 配置对象由既有书架配置承接 |
| 33 | config/coverConfig | `config/coverConfig/CoverConfigScreen.kt`、`CoverAlbumManageScreen.kt`、`CoverRuleConfigSheet.kt` | `screens/cover_settings_screen.dart`（头注对齐 18 项）、`cover_album_manage_screen.dart`、`cover_album_select_sheet.dart`、`widgets/cover_rule_config_dialog.dart` | ✅ | — |
| 34 | config/customTheme | `config/customTheme/CustomThemeScreen.kt` | `screens/custom_theme_screen.dart`（日/夜自定义主题颜色） | ✅ | — |
| 35 | config/downloadCacheConfig | `config/downloadCacheConfig/DownloadCacheConfigScreen.kt`（封面缓存/漫画缓存/线程数/预下载/预下载上章/位图缓存/保留图片/UA） | 无独立页；`screens/other_settings_screen.dart` 含图片缓存/图片保留/预下载/线程数/UA（头注 1-6、333、419、1124）；grep `封面缓存`/`漫画缓存`/`位图` 0 命中 | 🟡 | 缺独立页与封面缓存/漫画缓存/预下载上章/位图缓存项 |
| 36 | config/importBookConfig | `config/importBookConfig/ImportBookConfig.kt`（配置对象，无独立屏） | `screens/import_screen.dart`、`screens/remote_book_screen.dart` | ✅ | — |
| 37 | config/labConfig | `config/labConfig/LabConfigScreen.kt` | `screens/settings_placeholder_screen.dart`（`.lab`） | ⛔ | 占位，Rust 无对应能力（设置批10a 裁决） |
| 38 | config/otherConfig | `config/otherConfig/OtherConfigScreen.kt`、`DirectLinkUploadBottomSheet.kt` | `screens/other_settings_screen.dart`、`screens/direct_link_upload_settings_sheet.dart` | ✅ | — |
| 39 | config/privateConfig | `config/privateConfig/PrivateConfigScreen.kt`（凭据 + 验证时机 + 通知/后台/Firebase 权限组） | `screens/privacy_settings_screen.dart`（凭据/生物解锁/验证时机/频率/宽限；grep 通知/后台/firebase 0） | 🟡 | 缺通知权限/后台权限/Firebase 开关行 |
| 40 | config/readConfig | `config/readConfig/ReadConfigScreen.kt` | `screens/read_config_screen.dart`（三组：屏幕/页面控制/其他） | ✅ | — |
| 41 | config/readMangaConfig | `config/readMangaConfig/ReadMangaConfig.kt`（配置对象） | `widgets/manga/manga_config_sheet.dart` | ✅ | — |
| 42 | config/themeConfig | `config/themeConfig/ThemeConfigScreen.kt`（主题模式/动态取色/纯黑/字体/自定义色/Compose 引擎/换图标/预测性返回/共享元素） | `screens/theme_config_screen.dart`（启动图标/欢迎页样式/沉浸栏/字体缩放/主题列表/底栏皮肤/壁纸取色/日夜间 12 槽色/背景图/透明导航/保存主题）+ `custom_theme_screen.dart` | 🟡 | 缺 Material You 动态取色（在案待裁决）、预测性返回开关、阅读器共享元素开关、Compose 引擎提示行 |
| 43 | config/themeManage | `config/themeManage/ThemeManageScreen.kt`、`EditThemeSheet.kt` | `screens/theme_config_screen.dart`（主题包保存/已保存列表/zip 导入导出，2119-2245） | ✅ | 仅缺「迁移旧版主题配置」独立入口 |
| 44 | config/translation | `config/translation/TranslationConfigScreen.kt` | `screens/settings_placeholder_screen.dart`（`.translation`） | ⛔ | 占位，Rust 无翻译能力 |
| 45 | dict | `dict/DictActivity.kt`、`DictSheet.kt`、`rule/DictRuleScreen.kt` | `screens/dict_screen.dart`、`screens/dict_rule_screen.dart`、`widgets/dict_dialog.dart` | ✅ | — |
| 46 | file | `file/FileManageActivity.kt` | `screens/file_manage_screen.dart` | ✅ | — |
| 47 | highlightTagRule | `highlightTagRule/HighlightTagRuleScreen.kt`、`HighlightTagRuleEditSheet.kt`；`BookInfoViewModel.kt:1307`（详情页标签按「标题+正则+水平/垂直」高亮）；`MyScreen.kt:187` 入口 | 无功能实现：全库 grep `highlightTag`/`tagRule`/`标签规则` 仅 `services/backup_content_service.dart:49` 与 `rust/legado-ffi/src/api/backup_api.rs` 备份忽略名单命中；`l10n/app_strings.dart:619` 的 `highlightRulesLabel='高亮标签规则'` 实际指向 `screens/highlight_rules_screen.dart`（头注：对标原版 `HighlightRuleActivity` 文本高亮规则） | ❌ | 功能缺失 + 入口文案语义错位（我方「高亮标签规则」实为文本高亮规则） |
| 48 | login | `login/SourceLoginRoute.kt`、`SourceLoginSheets.kt`、`SourceLoginJsExtensions.kt` | `screens/source_login_screen.dart`、`screens/webview_login_screen.dart`、`widgets/login_v2_dialog.dart`、`widgets/classic_login_dialog.dart` | ✅ | — |
| 49 | main/bookshelf | `main/bookshelf/BookshelfScreen.kt`、`BookshelfConfigSheet.kt`、`GroupManageSheet.kt` | `screens/bookshelf_screen.dart`、`widgets/bookshelf/bookshelf_config_sheet.dart`、`widgets/group_manage_dialog.dart` | ✅ | — |
| 50 | main/bookshelf/autoGroup | `main/bookshelf/autoGroup/AiAutoGroupSheet.kt`、`AiAutoGroupViewModel.kt` | 无；grep `autoGroup`/`自动分组`/`aiAuto` 0 命中 | ⛔ | 依赖 AI（Rust 无 LLM 能力），随 AI 能力立项；待裁决 |
| 51 | main/explore | `main/explore/ExploreScreen.kt` | `screens/explore_screen.dart`（+`_c8.part.dart`） | ✅ | — |
| 52 | main/home（壳） | `main/home/HomeScreen.kt`、`main/MainScreen.kt`、`MainNavGraph.kt` 等 | `screens/home_screen.dart`（底栏/多栏/详情右栏） | ✅ | — |
| 53 | main/homepage（首页模块体系） | `main/homepage/HomepageViewModel.kt`、`modules/{Banner,Grid,Ranking,Waterfall,Card,ButtonGroup}Module.kt`、`manage/{AddCustomModuleDialog,BrowseSourcesPage,CustomSetAddModulesPage,SetDetailPage,SetListPage,SourceBrowseDetailPage}.kt` | `screens/home_tab_screen.dart`（固定首页：最近阅读/统计卡/今日目标表盘；头注：首页模块管理为参考版深功能，登记后续批次） | ⛔ | 用户裁决暂不实施（2026-09-11 在案；`docs/过期文档/UI_REMAINING_DEV_SUGGESTIONS_20260909.md` §E、`docs/REFACTORING_ACTIVE_PLAN.md:640`） |
| 54 | main/my | `main/my/MyScreen.kt`、`MyViewModel.kt` | `screens/settings_screen.dart`（「我的页」，头注对齐 `MyScreen.kt`，M1 2026-11-03） | ✅ | — |
| 55 | main/rss | `main/rss/RssScreen.kt`、`RssUiState.kt` | `screens/rss_screen.dart` | ✅ | — |
| 56 | qrcode | `qrcode/QrCodeActivity.kt`、`QrCodeFragment.kt`、`QrCodeResult.kt` | `screens/qrcode_screen.dart`（相机 + 图库解码 + legadoUrl/httpUrl/sourceJson/text 分流） | ✅ | — |
| 57 | replace | `replace/ReplaceRuleScreen.kt`、`edit/ReplaceEditScreen.kt` | `screens/replace_rules_screen.dart`、`replace_rule_edit_screen.dart`、`replace_rule_import_confirm_screen.dart` | ✅ | — |
| 58 | rss/article | `rss/article/RssArticlesCompose.kt`、`RssSortScreen.kt`、`RssSortRouteScreen.kt` | `screens/rss_articles_screen.dart`（分类 Tab/搜索/触底加载）、`rss_article_detail_screen.dart` | 🟡 | 缺 RedirectPolicy 选择（参考 `RssSortScreen.kt:238-245`） |
| 59 | rss/favorites | `rss/favorites/RssFavoritesScreen.kt` | `screens/rss_favorites_screen.dart` | ✅ | — |
| 60 | rss/read | `rss/read/RssReadRouteScreen.kt`、`RssReadWebController.kt` | `screens/rss_screen.dart`（站内 WebView 阅读 277-296）、`screens/browser_screen.dart` | ✅ | RedirectPolicy 同 #58 |
| 61 | rss/source/debug | `rss/source/debug/RssSourceDebugScreen.kt` | `screens/rss_source_debug_screen.dart` | ✅ | — |
| 62 | rss/source/edit | `rss/source/edit/RssSourceEditScreen.kt` | `screens/rss_source_edit_screen.dart` | ✅ | — |
| 63 | rss/source/manage | `rss/source/manage/RssSourceScreen.kt` | `screens/rss_source_manage_screen.dart`、`rss_source_import_confirm_screen.dart` | ✅ | — |
| 64 | rss/subscription | `rss/subscription/RuleSubScreen.kt` | `screens/rule_sub_screen.dart` | ✅ | — |
| 65 | tagGroupRule | `tagGroupRule/TagGroupRuleEditSheet.kt`、`TagGroupRuleViewModel.kt`；`main/bookshelf/GroupManageSheet.kt:261` 嵌入；`Book.kt:450` `applyTagGroupRulesForBook`（按标签正则自动归组） | 无；全库 grep `tagGroup`/`tag_group` 仅 `services/backup_content_service.dart:49` 忽略名单命中，`rust/**` 仅 `backup_api.rs` 忽略常量 | ❌ | 按标签自动归组规则缺失（分组管理内入口 + Rust 应用逻辑 + 表/FFI） |
| 66 | theme（主题引擎） | `theme/*`（配色方案/主题解析/组件，无独立屏） | `flutter_legado/lib/src/theme/*` | ✅ | 框架层等价 |
| 67 | util | `util/DragGestureInspector.kt`、`MiuixUtils.kt`（UI 工具，无独立屏） | `flutter_legado/lib/src/utils/*`、`widgets/*` | ✅ | 工具类，无独立屏 |
| 68 | welcome | `welcome/WelcomeActivity.kt` → `feature/onboarding/OnboardingRouteScreen.kt` + `OnboardingScreen.kt` 四页（PrivacyPage/WebDavPage/BookFolderPage/ThemePage）；`MainActivity.kt:1040-1046` `LocalConfig.isFirstOpenApp` 触发 | `screens/welcome_screen.dart`（启动闪屏，对齐原版 `WelcomeActivity`）+ `welcome_config_screen.dart`；全库 grep `onboarding` 0 命中 | 🟡 | 我方仅闪屏（原版能力）；参考版四页首次启动引导流缺失 |
| 69 | widget（共享 UI 组件库） | `ui/widget/**`（约 200 个 Compose 组件文件：卡片/按钮/弹层/列表/封面/隐私闸门/阅读器菜单等；**非桌面小组件**——参考版全仓/Manifest grep `appwidget`/`widgetprovider` 0 命中） | `flutter_legado/lib/src/widgets/**`（149 文件：`app_scaffold`、`legado_app_bar`、`glass_card_background`、`md3_*`、`reader/*`、`privacy/*`、`bookshelf/*` 等） | ✅ | 组件库等价；未逐组件 1:1 对照（视觉比对另属 1:1 台账范畴） |

---

## 二、缺失与部分实现明细（按用户可见重要性排序；P0/P1/P2 为建议优先级）

### P0（用户可见误导 / 与既有入口语义冲突，建议尽快处理）

1. **highlightTagRule 功能缺失且入口语义错位**（❌，见总表 #47）
   - 事实：参考版「我的 → 规则组 → 标签规则（`highlight_tag_config`）」进入 `HighlightTagRuleScreen`（规则 = 标题 + 正则 + 显示模式水平/垂直），作用于书籍详情页标签高亮（`BookInfoViewModel.kt:1307`）。
   - 我方：`l10n/app_strings.dart:619-620` 文案为「高亮标签规则 / 自动高亮标注规则」，但 `screens/settings_screen.dart:897-899` 路由 `AppRoutes.highlightRules` → `screens/highlight_rules_screen.dart`，该页头注「对标 Android 原版 `HighlightRuleActivity`」，管理的是原版文本高亮规则 `HighlightRule`（pattern/regex/applyToTitle/applyToBody/style/scope），与参考版 `HighlightTagRule` 不是同一实体。用户看到「高亮标签规则」却进入「文本高亮规则」，且详情页标签高亮能力完全缺失。

### P1（参考版主链路 / 高频可见能力缺口）

2. **book/conflict：加入书架同名书冲突「共存/迁移」流程缺失**（❌，见 #10）
   - 参考版 `BookshelfConflictController` + `BookshelfConflictSheet` 被搜索、发现详情、书籍详情、首页、换源 5 处共用；冲突时提供共存/迁移（带 `ChangeSourceMigrationOptions`：迁移阅读进度/分组/封面/分类/备注/作者/阅读设置，或删除已下载章节）。
   - 我方全库无对应实现（grep `BookshelfConflict`/`coexist`/`共存`/`migrate` 0），加书架仅单一路径，重复加同名异源书时无共存/迁移选择，存在阅读进度/分组等丢失或重复条目风险。

3. **book/changesource：换源迁移选项缺失**（🟡，见 #9）
   - 参考版 `ChangeSourceMigrationOptionsSheet.kt` 提供 8 项迁移勾选；我方换源底部弹层（`change_source_screen.dart`）与换章源弹层（`change_chapter_source_sheet.dart`）有搜索/切换，但无迁移选项 sheet。

4. **welcome：首次启动四页引导流缺失**（🟡，见 #68）
   - 参考版首启进入 `WelcomeActivity`（onboarding）：①隐私政策/免责声明确认（`LocalConfig.privacyPolicyOk`）；②WebDAV 备份恢复 + 本地密码；③书籍保存目录选择；④主题样式选择。
   - 我方仅闪屏（`welcome_screen.dart`，含自定义欢迎图/时长，无引导与协议确认）；首启无隐私协议确认页，无法在首启配置备份恢复/书库目录/主题。

5. **tagGroupRule：标签分组规则缺失**（❌，见 #65）
   - 参考版分组管理（`GroupManageSheet.kt:261`）内嵌 `TagGroupRuleEditSheet`，按图书标签正则自动归组（`Book.kt:450` `applyTagGroupRulesForBook`）；我方 `book_group_screen.dart` 仅手动分组管理，全库无规则实现。

6. **book/knowledge：角色/事件/知识体系 5 个页面缺失**（🟡，见 #16）
   - 我方 2A 只做详情页角色卡区块 + 手动建档对话框（`character_manage_dialog.dart` 头注明示 5 个知识/关系页面不在本轮）；参考版有角色列表/详情/关系网、事件列表/详情、知识列表/详情与头像裁切（20+ 文件）。

7. **book/read：阅读器子弹层缺口**（🟡，见 #19）
   - 已有核心阅读/菜单/排版/翻页/点按九宫格/边距/提示/替换/目录规则/书签/眼保/字符集/下载/换章源；缺：`ContentEditSheet`（正文编辑）、`AutoReadSheet`（自动朗读）、`SimulatedReadingSheet`（模拟阅读）、描边/阴影/下划线样式独立配置、阅读器内高亮规则配置、`PhotoSheet`、`FloatingBarIconConfigSheet`；AI 类 5 个 sheet 阻塞于 AI 能力。

8. **book/readaloud：角色配音/配乐/音效体系缺口**（🟡，见 #20）
   - 现有播放器 + 三页签设置（常规/引擎与音色/角色与配乐占位置灰）+ 系统 TTS/HTTP TTS 引擎管理；缺多角色识别与规则、正则角色规则、角色配音、音效、语音池、BGM 池/场景、云 TTS、TTS 缓存管理页、朗读音色 sheet。

### P2（低频/增强项）

9. **association**（🟡，#4）：缺书籍 URL → 探测书源并入架（`AddToBookshelfDialog`，参考 `OnLineImportActivity.kt:83`、`RssJsExtensions.kt:67`）与文件关联保存目录选择（`defaultBookTreeUri`）。
10. **book/cache/manage**（🟡，#7）：缺缓存列表排序（`BookCacheListSort`）、下载状态分组统计头/未在书架组。
11. **book/toc**（🟡，#27）：缺多层级目录与卷折叠（`TocHierarchy.filterCollapsedToc`，`tocLevel`）。
12. **book/readRecord**（🟡，#21）：缺概览统计图表（`ReadRecordOverviewScreen`/`ReadRecordCharts`）。
13. **rss/article**（🟡，#58）：缺 RedirectPolicy 选择（`RssSortScreen.kt:238-245`）。
14. **config/downloadCacheConfig**（🟡，#35）：无独立缓存配置页；缺封面缓存/漫画缓存/预下载上章/位图缓存项（现有图片缓存/保留/预下载/线程数/UA 分散于 `other_settings_screen.dart`）。
15. **config/privateConfig**（🟡，#39）：缺通知权限/后台权限/Firebase 开关行。
16. **config/themeConfig**（🟡，#42）：缺 Material You 动态取色（在案待裁决）、预测性返回、阅读器共享元素、Compose 引擎提示行。

### ⛔ 阻塞/已裁决不实施（不计入 🟡/❌ 明细，列此备查）

- **ai / config/ai / main/bookshelf/autoGroup**（#2/#30/#50）：参考版 AI 对话（含推理模式/思考卡/任务结果）、AI 配置 5 屏、AI 自动分组、阅读器 AI 摘要/改写/清洗/配音——我方仅入口+占位壳；依据：`docs/SETTINGS_GAP_SCOPE_20261030.md`（P-10/批10，Rust 无 LLM 能力）、设置批10a 2026-11-04、M1 2026-11-03 用户裁决。
- **config/labConfig、config/translation**（#37/#44）：仅占位入口（同上依据）。
- **main/homepage 首页模块体系**（#53）：用户裁决暂不实施（2026-09-11 在案，`REFACTORING_ACTIVE_PLAN.md:640` 待解禁）；我方首页为固定布局（`home_tab_screen.dart`）。

---

## 三、重点模块专章结论

- **ai**：参考版 AI 模块完整构成 = ① AI 对话聊天屏（`ai/chat/AiChatScreen`、消息分片 `AiChatMessageParts`、生成中内容、思考卡/思考步骤、推理模式按钮、任务结果 sheet）；② AI 配置 5 屏（AI 设置首页、模型编辑、供应商编辑、提示词配置、摘要配置）；③ 阅读器 AI 相关 sheet（章节梗概 `ChapterSummarySheet`、文本改写 `AiTextRewriteSheet`/预设 `AiRewritePresetConfigSheet`、文本清洗 `AiTextCleanSheet`、AI 配音 `AiCastDialogSheet`/`CastSheetCard`）；④ 书架 AI 自动分组（`AiAutoGroupSheet`）。我方仅 `screens/ai_chat_screen.dart`（32 行空态占位）+ `SettingsPlaceholderScreen.ai()`，无输入框/网络/LLM；Rust 侧无 LLM 能力。
- **association**：导入确认框/压缩包/深链/文件 VIEW/分享文本/剪贴板/打开 URL 确认/验证码/书源登录均已在（见 #4 证据）；缺口为 URL→探测书源入架与文件关联保存目录选择。
- **dict**：查询页 + 规则管理页 + 弹层 ✅；规则管理页菜单具备导入/扫码/在线/导入默认/帮助（`dict_rule_screen.dart` 头注）。
- **file**：目录浏览/面包屑/搜索/长按删除齐备（`file_manage_screen.dart` 头注），根目录为应用沙盒文档目录。
- **qrcode**：相机扫码 + 图库解码（zxing2 隔离解码，含 UTF-8 修复）+ 结果四类分流，齐备（`qrcode_screen.dart`）。
- **welcome**：我方 = 闪屏（对齐原版）；参考版 = 首次启动四页 onboarding（对齐缺失，见 P1-4）。
- **widget（重点澄清）**：参考版 `ui/widget/` 是 **Compose 共享 UI 组件库**，不是桌面小组件（参考版 Manifest 与全仓 `appwidget`/`widgetprovider` grep 0 命中）；我方 `lib/src/widgets/`（149 文件）为等价组件库，判定 ✅。
- **highlightTagRule**：参考版为书籍详情页「标签高亮规则」（标题+正则+水平/垂直显示模式）管理页；我方同名入口实为文本高亮规则（`HighlightRule`），功能与文案双重错位（见 P0-1）。
- **tagGroupRule**：参考版为「标签分组规则」（标签正则 → 自动加入指定分组），入口嵌在分组管理 sheet；我方无实现。
- **book 子功能**：书籍详情/分组/换源/书源/目录/搜索/发现详情/导入/缓存/漫画/听书/角色卡均在；缺口集中在冲突共存迁移、换源迁移选项、标签分组规则、知识页、阅读器/朗读子面板、目录折叠、阅读记录概览图表。
- **main 子页**：首页/书架/发现/订阅/我的（`home_screen.dart` + `home_tab_screen.dart` + `bookshelf_screen.dart` + `explore_screen.dart` + `rss_screen.dart` + `settings_screen.dart`）均在；`main/homepage` 模块体系按用户裁决暂不实施。

---

## 四、与既有台账（`docs/UI_SCREEN_DIFF_INVENTORY_20260907.md`）不一致 / 未登记处

> 台账为 2026-09-07 实测时点记录；以下为本次源码核对发现已变化或当时未覆盖之处（建议主代理按需回写台账或在新台账注明）。

1. **「高亮标注/高亮标签规则」条目**：台账 §一「我的」记「高亮标注条目重复出现两次（bug，待修）」及参考「标签规则」；现 `settings_screen.dart:897-899` 仅单条「高亮标签规则」，且实际指向原版 `HighlightRule` 文本高亮页，并非参考版 `HighlightTagRule`（详见 P0-1）——台账未记录该语义错位。
2. **设置主页入口构成**：台账 §二记参考 8 组、我方 9 入口；现 `settings_home_screen.dart:58-160` 为 14 入口（外观/高级/阅读界面/封面设置/朗读设置/备份与恢复/缓存管理/书源管理/定时任务/隐私/AI 设置/翻译设置/实验室/关于；字体管理已按 N6 裁决移出），台账未同步。
3. **AI / 翻译 / 实验室入口**：台账 §二「设置主页」与 §一「我的」记参考有 AI 对话/AI 设置/翻译设置而「我方缺/随功能批次补位」；现已补占位入口（`routes.dart` 设置批10a 2026-11-04；`ai_chat_screen.dart` M1 2026-11-03），台账未同步「已占位、暂未支持」状态。
4. **书籍详情操作区**：台账 §二记我方「五宫格（移出书架/目录/分组/换源/阅读记录）+ 底部双按钮」；现 `book_info_screen_builders.part.dart:1157,1633,2130` 为四宫格（已在书架/查看目录/书源/阅读记录）+ 右下浮动阅读胶囊，台账未同步。
5. **字典规则信息架构**：台账 §五记参考「规则管理列表优先，我方直达查询功能页，规则管理入口待确认」；现 M1 裁决（2026-11-03）后 `dict_rule_screen.dart` 为默认入口（我的→字典规则），顶栏按钮进查询页 `AppRoutes.dict`，台账未同步。
6. **阅读记录**：台账 §五记我方为「总时长+热力图+按书清单」；现新增「按天视图 + 成就卡」（`read_record_daily_view.dart`，C5 低优增强），台账未同步。
7. **我的页布局**：台账 §一记我方面「顶部书源管理/定时任务/…/主题模式(深色)/…」；现 M1/M2/M3 已改为无标题 Web 服务卡 + 规则组（书源/替换/TXT/字典/高亮标签）+ 服务与工具组（定时任务/运行定时任务/MCP）+ 其他组（AI 聊天/设置/书签/阅读记录/缓存管理/文件管理/关于/退出），并新增「帮助」入口；移除主题模式快捷入口，台账未同步。
8. **台账未登记的参考版能力面**：本次审计新增登记——① 首次启动 onboarding 四页（参考 `WelcomeActivity` 已改为 `feature/onboarding`）；② `HighlightTagRule` 标签高亮规则；③ `TagGroupRule` 标签分组规则；④ `BookshelfConflict` 加入书架冲突共存/迁移 + `ChangeSourceMigrationOptions`；⑤ `book/knowledge` 角色/事件/知识 5 页体系；⑥ `book/readaloud` 多角色/BGM/音效/云 TTS 等；⑦ `rss` RedirectPolicy；⑧ `config/downloadCacheConfig` 专页项。
9. **首页模块管理**：台账 §一/§三记「用户裁决暂不实施」与 §五/20260914 台账一致；本次补充参考侧 R43 深色补采已归档（`docs/R43_REMAINING_CAPTURE_PLAN_20261123.md`、`docs/LEDGER_RECAPTURE_20261225.md` 提及），但功能状态仍为暂不实施。

---

## 五、结论摘要

- 参考版 UI 全量 20 个一级目录/69 个功能面中，我方 **47 项等价/已实现**（含主题引擎、组件库、工具类），核心阅读主链路（书架/发现/订阅/我的/搜索/详情/目录/书源/替换/字典/文件/备份/隐私/阅读设置/听书/漫画）覆盖度高。
- **真正缺口集中在三类**：① 参考版独有且带数据模型的新能力（标签规则 HighlightTagRule、标签分组规则 TagGroupRule、加入书架冲突共存迁移、onboarding 引导、知识 5 页）；② 依赖 AI/翻译/实验能力的模块（已按用户裁决占位/暂缓，Rust 阻塞）；③ 各二级屏的细分子弹层/配置项（阅读器/朗读/缓存/目录/统计/RSS 重定向/主题/隐私权限）。

---

## 六、后续重构修改建议与原因

> 说明：本章仅针对本次审查发现的 **🟡 部分实现（13 项）与 ❌ 缺失（3 项）** 逐项给出建议；⛔ 阻塞项（AI/翻译/实验室/首页模块/自动分组）需先由用户裁决是否立项 Rust 能力，不在下列逐项展开。
> 排序：P0 → P1 → P2。

### P0

#### P0-1　highlightTagRule 语义错位修正 + 标签高亮规则能力补齐（❌）
- **① 修改方向**
  - 立即（Dart 层）：将 `l10n/app_strings.dart:619-620` 的入口文案与副题改回与目标屏一致的「高亮规则 / 自动高亮标注规则」（或「高亮标注规则」），避免把 `HighlightRulesScreen`（原版 `HighlightRule`）误标为参考版「标签规则」；同时罗列 `settings_screen.dart:897-899` 入口定位。
  - 功能补齐：对齐参考版 `highlightTagRule/HighlightTagRuleScreen.kt` + `HighlightTagRuleEditSheet.kt`（列表：标题/模式/开关/排序/批量选择/导入导出、编辑 sheet：标题+正则+显示模式水平/垂直+测试区），并接入 `book_info_screen_builders.part.dart` 标签 chips 按规则高亮（参考 `BookInfoViewModel.kt:1307` 取启用规则）；数据层需新增 `HighlightTagRule` 表/仓库/CRUD/导入导出（参考 `data/entities/HighlightTagRule.kt`、`HighlightTagRuleDao`）。备注：`services/backup_content_service.dart:49` 与 `rust/legado-ffi/src/api/backup_api.rs` 已把 `highlightTagRule` 列入忽略名单，需同步解除。
- **② 原因**：当前用户点「高亮标签规则」进入的是文本高亮规则页，文案与功能不符（用户可见误导）；且参考版书籍详情页的标签高亮能力在我方完全缺失，属双基准应有能力中唯一「名称已占位但能力未落地」的模块。初改文案成本极低即可消除误导，功能补齐后与参考版一致。
- **③ 契约/裁决**：文案修正不触及 FFI；功能补齐需新增 DB 表 + FFI 契约（CRUD/排序/导入导出）并冻结 `docs/API_CONTRACT.md`；因属参考版独有能力，按红线需用户确认纳入排批（建议按双基准口径纳入）。

### P1

#### P1-1　加入书架冲突「共存 / 迁移」流程（❌ book/conflict）
- **① 修改方向**：对齐参考版 `ui/book/conflict/BookshelfConflictController.kt` + `ui/widget/components/conflict/BookshelfConflictSheet.kt`，以及 `ui/book/changesource/ChangeSourceMigrationOptionsSheet.kt`。在 `screens/search_screen*`（加书架动作）、`screens/explore_show_screen.dart`、`screens/book_info_screen*.dart`、`screens/home_tab_screen.dart`、`widgets/reader/change_source_flow.dart` 等入口统一接入「检测到同名/同作者已在书架 → 弹冲突 sheet（查看原书 / 共存 / 迁移 + 迁移选项）」；数据层新增 coexist/migrate 用例（或复用既有 `switchSource` + 字段迁移能力）。
- **② 原因**：参考版 5 个高频入口共用该流程，冲突时可让用户选择保留两本或迁移阅读进度/分组/封面/分类/备注/作者/阅读设置；我方目前无共存/迁移选择，重复加同名异源书时用户会丢失分组/阅读进度等数据语义，属核心链路体验缺口。
- **③ 契约/裁决**：需核对 Rust `legado-book`/`legado-db` 是否已有同书检测与字段迁移能力；若需新增 `coexist/migrate` 接口须更新 `docs/API_CONTRACT.md`。能力本身在参考版存在，属双基准应有能力，建议按 P1 立项并同步契约确认。

#### P1-2　换源/换章源迁移选项 sheet（🟡 book/changesource）
- **① 修改方向**：在 `screens/change_source_screen.dart` 切换确认前与 `widgets/reader/change_chapter_source_sheet.dart` 换源时，复用 P1-1 的 `ChangeSourceMigrationOptionsSheet` 等价组件（迁移阅读进度/分组/封面/分类/备注/作者/阅读设置 + 删除已下载章节），把选项透传至 Rust 切换逻辑（对齐参考 `ChangeBookSourceComposeViewModel` / `ChangeChapterSourceContract` 的 `ChangeSourceMigrationOptions`）。
- **② 原因**：换源是阅读高频动作；无迁移选项时用户换源后分组/封面/阅读进度等可能需要重设或丢失；与 P1-1 共用同一 sheet，一次实现两处受益。
- **③ 契约/裁决**：取决于 P1-1 是否新增迁移参数；若 Rust 现有 `switchSource` 仅迁移部分字段，需扩展 FFI 入参（API_CONTRACT 变更）；双基准应有能力，建议与 P1-1 合并排批。

#### P1-3　首次启动四页引导流（🟡 welcome）
- **① 修改方向**：在 `screens/welcome_screen.dart` 之前/之内新增首次启动判断（对齐参考 `MainActivity.kt:1040-1046` `LocalConfig.isFirstOpenApp`），实现参考 `feature/onboarding/OnboardingScreen.kt` 四页：隐私协议/免责声明（确认后写 `privacyPolicyOk`）、WebDAV 备份恢复 + 本地密码、书籍保存目录选择、主题样式（复用 `theme_config_screen`/`custom_theme_screen` 主题选择逻辑）；可复用既有 `backup`/`webdav_settings_screen` 链与 `theme` notifier。
- **② 原因**：参考版首次启动即呈现隐私协议确认与恢复备份/书库目录/主题初始化入口；我方首启仅闪屏，既缺隐私协议确认（用户可见合规/知情），也让新用户错过一键恢复备份与书库目录设置。
- **③ 契约/裁决**：基本不触及 FFI（依赖既有设置/备份恢复/主题 API）；但参考版 onboarding 为参考版独有改造（原版仅闪屏），按红线属新增功能，需用户裁决是否纳入（建议纳入，优先级 P1）。

#### P1-4　标签分组规则（❌ tagGroupRule）
- **① 修改方向**：在 `screens/book_group_screen.dart` / `widgets/group_manage_dialog.dart` 的书籍分组管理内嵌标签分组规则入口（对齐参考 `main/bookshelf/GroupManageSheet.kt:261` + `tagGroupRule/TagGroupRuleEditSheet.kt` 列表/编辑/导入导出/同步分组）；Rust 侧对齐 `TagGroupRule` 表与 `applyTagGroupRulesForBook`（`Book.kt:450`），在加书/刷新标签时按 `pattern` 正则匹配自动归组。
- **② 原因**：参考版提供「按标签正则自动加入分组」，减少手动分组成本；我方分组管理仅支持手动，属参考版独有但用户可见的自动化能力缺口。
- **③ 契约/裁决**：需新增表/CRUD/应用逻辑，触及 `docs/API_CONTRACT.md`（DB 迁移 + FFI 方法）及备份导入导出；参考版独有 → 需用户裁决。

#### P1-5　book/knowledge：角色列表/详情/关系网/事件/知识 5 页（🟡）
- **① 修改方向**：在已授权的 Characters 2A（详情页角色区块 + `character_manage_dialog.dart`）基础上对齐参考 `book/knowledge/*`：新建角色列表页、角色详情页（编辑/头像来源与裁剪 `CharacterAvatarSourceSheet`/`CharacterAvatarCropDialog`/`CharacterAvatarImage`）、角色关系网（`BookCharacterNetworkScreen`）、事件列表/详情（`BookEventList/DetailScreen`）、知识列表/详情（`BookKnowledgeList/DetailScreen`）；扩展 `providers/book_info/characters_provider.dart` 与 `BookApi` 契约。
- **② 原因**：角色卡/人物知识是已获授权的参考版新增功能域；当前仅详情页横向卡片+管理对话框，用户无法查看完整角色资料、关系网、事件与世界观知识，功能半成品。
- **③ 契约/裁决**：需扩展 `docs/API_CONTRACT.md`（角色列表/详情/关系/事件/知识 CRUD 与头像字段）；属已授权 Characters 域的延续，具体 5 页范围建议向用户确认是否按参考版全量纳入（`docs/CHARACTERS_RESEARCH_20261123.md` 已有立项调研）。

#### P1-6　阅读器细分子弹层补齐（🟡 book/read）
- **① 修改方向**：逐项对照参考 `book/read/sheet/*` 映射到我方 `widgets/reader/*` / `reader_config_panel*` / `reader_menu_system_panel`：
  - 非 AI 项优先：`ContentEditSheet`（正文编辑）、`AutoReadSheet`（自动朗读）、`SimulatedReadingSheet`（模拟阅读）、`ShadowSetSheet`/`UnderlineConfigSheet`/`BgTextConfigSheet`（描边/阴影/下划线样式）、阅读器内 `HighlightRuleConfigSheet`/`HighlightRuleEditSheet`、`PhotoSheet`、`FloatingBarIconConfigSheet`、`ToolButtonConfigSheet`（核对既有顶/底栏配置是否覆盖）。
  - AI 项（`ChapterSummarySheet`/`AiTextRewriteSheet`/`AiTextCleanSheet`/`AiCastDialogSheet`/`AiRewritePresetConfigSheet`）保持占位，待 AI 能力立项。
- **② 原因**：阅读器是最高频界面；参考版把正文编辑、自动朗读、模拟阅读、高亮样式等做成独立可调弹层，用户对排版/自动化细节有直接感知；我方目前这些项不存在或只有零散入口，会造成「参考版能调、我方找不到」的体验差。
- **③ 契约/裁决**：多数为纯 UI/既有配置键扩展（无 FFI 或仅配置读写）；AI 类需裁决/阻塞；模拟阅读/自动朗读若依赖 Rust 侧计时/朗读调度需核对契约。P1 优先做非 AI 项。

#### P1-7　朗读「角色与配乐」体系（🟡 book/readaloud）
- **① 修改方向**：对齐参考 `book/readaloud/` 补齐：多角色识别与规则（`MultiRoleRecognitionScreen`/`MultiRoleRuleScreen`）、正则角色规则（`RegexCastRuleScreen`）、角色配音（`BookVoiceCastingScreen`）、音效（`VoiceEffectScreen`）、语音池/角色池（`VoicePoolScreen`）、BGM 池与场景（`BgmPoolScreen`/`BgmSceneSheet`/`BgmSceneTableSheet`）、云 TTS（`CloudTtsScreen`）、TTS 缓存管理页（`TtsCacheScreen`）、朗读音色选择（`ReadAloudVoiceSheet`）；解除 `read_aloud_settings_screen.dart` 中「角色与配乐」置灰项。
- **② 原因**：参考版朗读具备多角色配音/配乐/音效/云 TTS 等完整听书能力；我方仅系统 TTS + HTTP TTS 基础朗读，且设置项已置灰明示未支持，用户对朗读体验差距明显。
- **③ 契约/裁决**：需要 Rust 侧新增多角色规则/BGM/音效/云 TTS/TTS 缓存等能力与数据表，属跨轨大项，需更新 `API_CONTRACT.md` 并用户裁决立项顺序（建议先做 TTS 缓存管理页与语音池/角色配音最小闭环）。

### P2

#### P2-1　association：URL→书源探测入架 + 文件关联保存目录（🟡）
- **① 修改方向**：在 `services/deep_link_service.dart` 的 httpUrl/书籍 URL 分支补「探测书源并加入书架」流程（对齐参考 `OnLineImportActivity.kt:83` → `AddToBookshelfDialog.kt` 的匹配顺序：URL origin → 启用源 baseUrl → `bookUrlPattern` 正则 → 详情页解析）；在 `archive_import_dialog.dart`/`import_screen.dart` 增加保存目录选择（对齐 `FileAssociationActivity` 的 `defaultBookTreeUri` + `FilePickerSheet`）。
- **② 原因**：分享/外部打开书籍 URL 时可直接入架，减少手动复制到搜索的步骤；外部文件导入可选保存目录更符合用户预期（参考版有、我方无）。
- **③ 契约/裁决**：URL 探测入架依赖 Rust 书源匹配/详情解析能力（核对现有 FFI，可能需补方法）；文件保存目录涉及平台存储通道（Android SAF），无 FFI 风险但需平台适配。参考版独有 → 需裁决是否纳入（P2）。

#### P2-2　缓存管理页排序与分组统计（🟡 book/cache/manage）
- **① 修改方向**：对齐参考 `BookCacheManageScreen.kt` + `BookCacheListSort.kt`：`offline_cache_screen.dart` 增加排序下拉（默认/书名/进度/更新时间）、下载中/等待/暂停/失败统计头、未在书架组；对齐 `cache_download_screen.dart` 状态分组。
- **② 原因**：缓存章节多时用户需要按状态过滤与排序；参考版列表信息密度更高，便于管理批量下载任务。不触及 FFI（现有缓存列表字段足够）。
- **③ 契约/裁决**：无需 FFI 变更，无需裁决（纯 UI 增强，如有排序字段缺失再对接 Rust 列表字段）。

#### P2-3　目录多层级与卷折叠（🟡 book/toc）
- **① 修改方向**：`screens/toc_screen.dart` 对齐参考 `book/toc/TocHierarchy.kt` 的 `filterCollapsedToc`：支持卷标题折叠（`isVolume`）与多层级 `tocLevel` 栈式折叠；需确认 Rust 章节模型是否已返回 `tocLevel`（`BookChapter` 字段核对）。
- **② 原因**：长书/分卷 TXT 的目录很长，参考版可折叠卷/子层级，用户能更快定位；我方仅平铺卷行不可折叠。
- **③ 契约/裁决**：若 Rust 章节数据已含 `tocLevel` 则纯 Dart 实现；若缺字段需扩展 FFI（`docs/API_CONTRACT.md`）。参考版能力，建议 P2 纳入。

#### P2-4　阅读记录概览统计图表（🟡 book/readRecord）
- **① 修改方向**：对齐参考 `ReadRecordOverviewScreen.kt` + `component/ReadRecordCharts.kt`/`ReadRecordStats.kt`，在 `read_record_screen.dart` 增加统计概览入口/图表（时长趋势、书目分布等；保留既有热力图与按天视图）。
- **② 原因**：参考版提供可视化概览，当前我方仅总时长+热力图+按书/按天列表，缺趋势/分布图表，阅读统计观感弱于参考版。
- **③ 契约/裁决**：需确认 Rust 是否已有按书/按时长聚合接口（`readRecordDailyList` 等）；若需新聚合 API 则更新契约。参考能力，P2。

#### P2-5　RSS RedirectPolicy 选择（🟡 rss/article）
- **① 修改方向**：对齐参考 `rss/read/RedirectPolicy.kt` + `RssSortScreen.kt:238-245`，在 `rss_articles_screen.dart` 顶栏/菜单与 `rss_screen.dart` 站内阅读中加入重定向策略三选（全部允许/仅本站/全部拒绝），透传给 RSS 阅读 WebView 处理。
- **② 原因**：RSS 源常含跳转，参考版允许用户限制重定向以提升加载稳定性与安全性；我方站内阅读无该设置。
- **③ 契约/裁决**：纯 UI + WebView 行为（或经 `rss_source` 字段/配置持久化）；无 FFI 阻塞，P2。

#### P2-6　缓存/下载独立配置页（🟡 config/downloadCacheConfig）
- **① 修改方向**：对齐参考 `DownloadCacheConfigScreen.kt`，把 `other_settings_screen.dart` 的线程数/UA/预下载/图片缓存/图片保留与缺失的封面缓存/漫画缓存/预下载上章/位图缓存集中到独立「下载与缓存」页（设置主页已有「缓存管理」入口，可在此页增加「缓存设置」子入口）。
- **② 原因**：参考版设置主页有「下载与缓存」组，字段集中易找；我方分散在「其他设置」，且缺封面缓存/漫画缓存/预下载上章等用户可调项。
- **③ 契约/裁决**：多为配置键读写（部分键如封面缓存上限需 Rust 消费，需核对现有 `config:` 键）；无必须 FFI 变更，P2。

#### P2-7　隐私设置权限行（🟡 config/privateConfig）
- **① 修改方向**：对齐参考 `PrivateConfigScreen.kt:182-205` 的「权限」组（通知权限/后台权限/Firebase 开关），在 `privacy_settings_screen.dart` 增加只读状态行 + 跳转系统设置（平台支持度按 Android/iOS 标注，不支持的平台置灰并注明）。
- **② 原因**：参考版在隐私页集中显示通知/后台权限入口，便于用户排障保活；我方隐私页仅凭据与验证时机。无 FFI 风险。
- **③ 契约/裁决**：不触及 FFI；平台差异需按现有 `platform_bridge_service` 能力评估，P2。

#### P2-8　主题设置补齐项（🟡 config/themeConfig）
- **① 修改方向**：对齐参考 `ThemeConfigScreen.kt`：评估是否补 Material You 动态取色（`miuix_monet`，已在 `docs/REFACTORING_ACTIVE_PLAN.md:640` 登记「待裁决」）、预测性返回开关（Android 14+）、阅读器共享元素过渡开关、Compose 引擎提示行（参考版为重构提示，可省略/标注）；换启动图标我方已有（`theme_config_screen.dart:82-108`）。
- **② 原因**：动态取色/预测性返回是系统级用户体验项；共享元素在参考版可关闭以提升兼容性。均属参考版主题配置细项，用户可见频率中低。
- **③ 契约/裁决**：动态取色需用户裁决（在案待裁决项，且可能依赖 Android 平台 channel）；预测性返回/共享元素取决于平台能力支持，无 FFI 阻塞。P2。

> 备注：`book/read` 中 AI 类 5 个 sheet、`ai`、`config/ai`、`main/bookshelf/autoGroup`、`config/labConfig`、`config/translation`、`main/homepage` 为 ⛔ 项，不在上述逐项建议中；其中 AI/翻译/实验室需先由用户批准 Rust 能力立项（参考 `docs/SETTINGS_GAP_SCOPE_20261030.md` P-10/批10），首页模块管理维持 2026-09-11「暂不实施」裁决（解禁路径见 `docs/过期文档/UI_REMAINING_DEV_SUGGESTIONS_20260909.md` §E）。

---

线1 UI 覆盖度审查子代理 ｜ 2026-12-26
