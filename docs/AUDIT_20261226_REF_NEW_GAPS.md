# 参考版新增功能差集审查报告（线5）— 2026-12-26

> 审查范围：只读审查。对照参考版 `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`（`HEAD 701943e704`，单快照同步主仓 `main@bba5c64`，同步日 2026-10-28；`app/version.properties` = `3.26.19`；`git log` 仅 2 条，无法按提交历史做时间差）与我方 `D:\OH-WorkSpace\LegadoTeam\legado`（`HEAD bb5713dc34`，版本 `2.0.520+521`），必要时以 `D:\OH-WorkSpace\LegadoTeam\legado-upstream`（上游原版最新，`531f9fbf07`）做双基准交叉核对。
> 口径：本报告所称「新发现缺口」= **参考版有 + 我方无 + 三份主台账（`docs/REMAINING_WORK_INVENTORY_20261120.md`、`docs/UI_SCREEN_DIFF_INVENTORY_20260907.md`、`docs/REFACTORING_ACTIVE_PLAN.md`）及专题台账从未登记**。已登记项（如阅读配音 cast 族、AI 栈整体、角色知识 5 页等）不重复计为新缺口，仅在 §一 摘要列出。
> 方法：参考版源码逐模块枚举 + 我方 `flutter_legado/lib/src` / `rust/*/src` 检索 + 我方 `docs/**/*.md`（排除 `过期文档/`）关键字检索；中文检索用 `python -X utf8` 落盘脚本。
> 纪律：未修改任何代码、未提交、未 push；仅新建本报告文件。

---

## 〇、口径修正与前提核实

1. **`ui/widget/` 不是桌面小组件**：参考版 `ui/widget/` 是 Compose 通用组件库（`components/`、`dynamiclayout/`、`recycler/`、`dialog/` 等 30+ 子目录）。双方仓库均**不存在** Android AppWidget / Glance / RemoteViews 桌面小组件（参考版 `AndroidManifest.xml`、`res/xml/`、全仓 grep `AppWidgetProvider|Glance|RemoteViews` 零命中；我方 `AndroidManifest.xml`/`pubspec.yaml` 亦零命中）。故「桌面小组件」不构成本次缺口。
2. **参考版仓库是单快照**：`git log --oneline` 仅 `701943e`（同步 main@bba5c64）与 `488a375`（上游历史，2026-09-28 作者 HapeLee）。「参考版相对 3.26.19 时期新增/变化」无法按提交历史精确切分，本报告以「参考版 3.26.19 源码中我方尚无且台账未登记的用户可见能力」为差集口径产出。
3. **参考版版本号**：`app/version.properties`：`VERSION_MAJOR=3 / MINOR=26 / PATCH=19`，与设备参考版 APK `io.legato.kazusa 3.26.19` 一致。

---

## 一、参考版近期演进摘要（模块化概览）

### 1.1 已由既有台账登记的大项（不重复计为新缺口）

| 模块 | 参考版规模/证据 | 我方现状 | 台账登记位置 |
|---|---|---|---|
| 朗读配音 cast 族（多角色配音/BGM/音效变声/AI 配音/音频下载/悬浮胶囊/云 TTS 等） | `app/src/main/java/io/legado/app/ui/book/readaloud/` 45 文件、**15,823 行**；`help/readaloud/cast/` 等 | 未实现；`read_aloud_settings_screen.dart:1289` 角色与配乐页签全部置灰 | `docs/UPSTREAM_REFERENCE_SYNC_20261028.md` §三「阅读配音 cast 家族…需单独立项与用户授权」；`docs/CHARACTERS_RESEARCH_20261123.md` §2.2/§2.3 |
| AI 栈整体（8 张 `ai_*` 表、HTTP/SSE、工具调用、模型配置、AI 对话、摘要/改写/翻译） | 约 78 文件 / 16,324 行（`docs/CHARACTERS_RESEARCH_20261123.md` §2.2 引用）；`ui/ai/` 10 文件 **3,266 行**；`ui/config/ai/` **5,966 行** | 仅占位：`flutter_legado/lib/src/screens/ai_chat_screen.dart`（32 行，注释明写「不接任何 LLM/网络能力」）、`settings_placeholder_screen.dart`（AI 设置/翻译设置/实验室占位） | `docs/CHARACTERS_RESEARCH_20261123.md` §2.3/§2.4/§8.4、`docs/SETTINGS_GAP_SCOPE_20261030.md` P-10、`docs/MY_PAGE_ALIGNMENT_PLAN_20261103.md` M1/M4、`docs/REMAINING_WORK_INVENTORY_20261120.md` R42（「AI 摘要改写仍未做」） |
| 角色知识（人物/事件/关系网/世界知识/大纲 + 头像裁切） | `ui/book/knowledge/` 22 文件、**4,568 行** | 仅实现授权的最小集：Characters 手动闭环 + RelatedBooks（`characters_provider.dart`、`related_books_provider.dart`、`character_manage_dialog.dart`、`rust/legado-ffi/src/api/book_character_api.rs`、DB v120） | `docs/CHARACTERS_RESEARCH_20261123.md`（2D 明确排除；2C AI 识别需 8 张 AI 表 12~15 人日）；R42 |
| 阅读器/发现/书架/详情/WebDAV 更新要点（标题字号相对/绝对、翻页淡入、顶栏按钮配置 ≤6、阅读主题列表管理、预下载向前 N 章、高亮规则高级样式、中文断行；发现源内容模式；书架标签三项/批量删除删本地文件/分组批量删；详情页禁用阅读记录/作者其它作品兜底/封面比例；WebDAV 新配置等） | `docs/UPSTREAM_REFERENCE_SYNC_20261028.md` §三逐条列出 | 部分已落地，部分未做 | `docs/UPSTREAM_REFERENCE_SYNC_20261028.md` §三/§四 |
| 首页模块管理（含新建自定义集） | `ui/main/homepage/HomepageModuleManageSheet.kt`、`AddCustomModuleDialog.kt` | 未实施 | `docs/UI_SCREEN_DIFF_INVENTORY_20260907.md`（用户裁决暂不实施） |
| 阅读记录按天时间线/成就卡 | `ui/book/readRecord/ReadRecordOverviewScreen.kt` | 我方为时长+热力图+按书清单（热力图属授权项） | `docs/UI_SCREEN_DIFF_INVENTORY_20260907.md:55`（低优增强） |
| 预见性返回手势/阅读界面共享元素动画/滑动动画/渐变模糊/Miuix 主题引擎 | `ui/theme/ThemeEngine.kt`、`ThemeResolver.kt`、`ui/config/themeConfig/ThemeConfigScreen.kt` | 无 | `docs/REMAINING_WORK_INVENTORY_20261120.md` R55 备注（「本轮不新增（未授权）」）；`docs/R57_REFERENCE_BEHAVIOR_20261225.md` |
| 全局设置/配置页（外观/高级/阅读界面/封面/下载缓存/备份/隐私/实验室/翻译/AI 设置） | `ui/config/**` | 均已建对应页；AI/翻译/实验室为占位壳 | `docs/SETTINGS_GAP_SCOPE_20261030.md`（批1~10） |

### 1.2 本次任务点名模块的核对结论（有无缺口）

| 参考版模块 | 核对结果 |
|---|---|
| `ui/ai/`（`AiReasoningModeButton`、`AiTaskResultSheet`、`chat/` 10 文件 3,266 行） | **已登记（AI 栈整体暂缓）**；但具体子能力未逐项登记，见 §二 G5 |
| `ui/association/`（文件关联、在线导入深链、外链确认、验证码、6 类规则导入对话框、AddToBookshelfDialog） | **我方已覆盖**：`services/deep_link_service.dart`、`utils/legado_deep_link.dart`、`widgets/open_url_confirm_dialog.dart`、验证码 FFI `rust/legado-ffi/src/api/verification_api.rs`、`screens/association_import_dialog.dart`、`screens/archive_import_dialog.dart`；`AndroidManifest.xml` 已声明 `legado://`、`yuedu://` 与 file/content VIEW。未发现功能级新缺口（小差异：参考版有独立 `FileAssociationActivity` 透明中转，我方由 manifest 接收 + deep_link 分流等价承接） |
| `ui/widget/` | **非桌面小组件**（见 §〇-1），为组件库，不构成用户功能缺口 |
| `ui/welcome/`（`WelcomeActivity` → `feature/onboarding/`） | **新缺口 G1**：参考版首启是 4 页引导流程，我方仅有启动闪屏（对齐原版） |
| `ui/qrcode/`（相机扫码 + 图库解码 + 结果回调） | **我方已覆盖**：`screens/qrcode_screen.dart`（mobile_scanner + zxing2 图库解码 + 粘贴板 + 类型识别 + 导入，含 `[PARITY A1]` 注释与 CJK 乱码修复）。无新缺口 |
| 主题引擎 `ui/theme/ThemeEngine.kt`/`ThemeResolver.kt`/`ThemeColorSchemeOverride.kt` 等 22 文件 | 我方 `lib/src/theme/` 已实现内置 12 色板 + 参数化引擎 + 对比度 + AMOLED + 动态取色 + 透明主题 + 主题包 zip 导入导出 + 保存/管理主题 + 背景图虚化 + 图标管理。参考版独有的预测性返回/共享元素/模糊/主题风格(Miuix) 已在 R55/R57 登记（未授权不新增）。**未发现新的未登记缺口** |
| 阅读页新增交互（`ui/book/read/sheet/` 约 35 个 Sheet） | 多数为原版已有或被 `UPSTREAM_REFERENCE_SYNC` 覆盖；**新发现 G6（背景文字样式）**；其余见 §二 G4（换源迁移选项面板，属换源流程） |

---

## 二、新增差集清单（参考版有 + 我方无 + 台账未登记）

> 优先级口径沿用项目：P0 发版正确性/数据；P1 安全/明显体验缺陷；P2 功能对齐缺口；P3 低优/卫生。所有「参考版独有」项按重构红线均须用户裁决后方可实施。

### G1 首启四步引导流程（Onboarding）

- **功能**：首次启动（或未完成引导时）进入 4 页流程：① 隐私协议/免责声明（`Agree & Continue`）→ ② 备份与恢复（WebDAV 地址/账号/密码、应用访问密码、测试连接、拉取备份列表并恢复、从本地备份文件恢复）→ ③ 书籍文件夹（SAF 选择默认本地书目录）→ ④ 主题风格（默认主题/主题模式）。完成后 `NavigateHome`，首页返回键直接 `Finish`。
- **参考版证据**：
  - `app/src/main/java/io/legado/app/feature/onboarding/OnboardingScreen.kt`（388 行）、`OnboardingViewModel.kt`（272 行）、`OnboardingContract.kt`（62 行）、`OnboardingRouteScreen.kt`（60 行）
  - `app/src/main/java/io/legado/app/ui/welcome/WelcomeActivity.kt:11-26`（`OnboardingRouteScreen(onFinish, onNavigateHome)`）
  - `app/src/main/res/values/strings.xml:1867-1887`：`welcome_title` / `onboarding_title_welcome` / `onboarding_title_backup` / `onboarding_title_book_folder` / `onboarding_title_theme` / `onboarding_summary_*` / `onboarding_next_agree|next_step|next_done` / `onboarding_restoring` / `onboarding_webdav_*` / `onboarding_jianguoyun_limit` / `onboarding_local_restore_error`
  - `AndroidManifest.xml:226`（`WelcomeActivity` 为启动入口）
  - 原版对照：`legado-upstream/.../ui/welcome/WelcomeActivity.kt` 仅为「闪屏 + 延时进主页」，**无** onboarding（grep `onboarding` 零命中）
- **我方现状**：`flutter_legado/lib/src/screens/welcome_screen.dart:11-15` 注释明写「启动闪屏（对齐原版 WelcomeActivity + activity_welcome.xml）… 非三页功能介绍轮播（审计 D2 / P2-11）」；`welcome_config_screen.dart` 仅是欢迎页「样式配置」（显示时长/自定义图片/文案），非引导流程；`grep -rliE "onboarding" flutter_legado/lib/src` → **0 文件**。
- **台账登记**：三份主台账无功能条目；仅 `docs/LOADING_ASSETS_UNIFY_SURVEY_20260930.md:115` 在「加载组件统一」里把 `OnboardingScreen.kt:156` 当作 28dp 环引用，**未作为功能缺口登记**。
- **建议优先级**：**P2** ｜ **需用户裁决**（参考版独有流程，按红线须授权；但 Android 原版无此流程，属「参考版新增功能」）。

### G2 书籍备注（`Book.remark`：详情页展示/编辑 + 阅读器书籍信息 + 编辑页 + 换源迁移）

- **功能**：书籍实体新增 `remark`（最长 1000 字）；书籍详情页展示备注并可点开编辑对话框；书籍信息编辑页有「书籍备注」输入项；阅读器「书籍信息」面板显示备注；换源迁移选项包含「备注」。
- **参考版证据**：
  - `app/src/main/java/io/legado/app/data/entities/Book.kt:73`（`var remark: String? = null`）、`:147`（`take(1000)`）
  - `ui/book/info/BookInfoScreen.kt:1598-1606`（展示）、`:2047-2061`（`EditRemark` 对话框）
  - `ui/book/info/BookInfoContract.kt:172`（`EditRemark`）、`:215`（`UpdateRemark`）；`ui/book/info/BookInfoViewModel.kt:447/453/878-881`
  - `ui/book/info/edit/BookInfoEditScreen.kt:287-289`；`ui/book/info/edit/BookInfoEditViewModel.kt:42/107/134`
  - `ui/book/read/sheet/ReaderBookSheet.kt:531-532`；`ui/book/changesource/ChangeSourceMigrationOptionsSheet.kt`（`migrateRemark`）
  - `app/src/main/res/values/strings.xml`：`book_remark`、`edit_remark`（引用于上述文件）
  - 原版对照：`grep -rn "remark" legado-upstream/app/src/main/java` → **0 命中**；原版有另一套「书备忘」`book_memos` 表（`BookMemo.kt`/`BookMemoDao.kt`，我方已按 `UPSTREAM_REFERENCE_SYNC` P0-2 实现 `book_memos`，见 `rust/legado-db/src/schema.rs:50,549-555`、`rust/legado-db/src/repository/book_repository.rs:663-718`）。参考版源码中**无** `book_memos`/`BookMemo`。
- **我方现状**：`flutter_legado/lib/src/models/book.dart`、`rust/legado-core/src/models/book.rs`（`Book` 结构 v170 起）均无 `remark` 字段；`grep -rliE "remark|BookRemark|EditRemark" flutter_legado/lib/src` → **0 文件**；`rust/*/src` → **0 文件**。现有相关能力为原版「书备忘」。
- **台账登记**：`grep "remark|书籍备注|EditRemark"` 于 `docs/` → **0 命中**。
- **建议优先级**：**P2（偏低，可合并到书籍详情/编辑后续批）** ｜ **需用户裁决**（参考版独有字段；且需决定「书籍备注」与原版「书备忘」并存/二选一的口径——属双基准分歧）。

### G3 智能伴生分组（在读 / 未读 / 已读 / 连载已读 / 完本已读）

- **功能**：数据库初始化时写入 5 个内置特殊分组（`IdReading=-20`、`IdUnread=-21`、`IdReadFinished=-22`、`IdReadFinishedUpdate=-23`、`IdReadFinishedComplete=-24`，名称「在读/未读/已读/连载已读/完本已读」）；`BookDao` 按阅读状态自动归类查询（书架列表与计数均支持；判断条件：未读=`durChapterIndex=0 && durChapterPos=0`；在读=`totalChapterNum>0 && 0<durChapterIndex<total-1`；已读=`durChapterIndex>=total-1`；连载已读/完本已读按 `canUpdate` 区分；均受公开书籍过滤约束）；分组管理 sheet 中展示并可选。
- **参考版证据**：
  - `app/src/main/java/io/legado/app/data/entities/BookGroup.kt:40-44`（常量）、`:62-66`（`getManageName` 映射 `is_reading`/`is_unread`/`is_read_finished`/`is_read_finished_update`/`is_read_finished_complete`）
  - `app/src/main/java/io/legado/app/data/AppDatabase.kt:391-420`（种子 SQL，含 `where not exists` 幂等）
  - `app/src/main/java/io/legado/app/data/dao/BookDao.kt:53-57, 75-79, 889-893, 918-922`（`flowUnread/flowReading/flowReadFinished*` 与 `UNION ALL` 计数、Preview）
  - 原版对照：`legado-upstream/.../BookGroup.kt:33-44` 仅有 `IdAll/-1、IdLocal/-2、IdAudio/-3、IdNetNone/-4、IdLocalNone/-5、IdVideo/-6、IdError/-11`，**无** 智能伴生分组。
- **我方现状**：`rust/legado-core/src/models/misc.rs:430-458` 的 `BookGroup` 无这些 ID；`grep -rliE "IdReading|IdUnread|IdReadFinished" flutter_legado/lib/src rust/*/src` → **0 文件**（我方只有原版种子组合成逻辑，见 `bookshelf_notifier.dart:153` 注释）。分组管理/书架过滤中无这些内置状态组。
- **台账登记**：三份主台账无功能条目；仅在参考版截图清单出现过字样：`docs/R43_REMAINING_CAPTURE_PLAN_20261123.md:174`、`docs/DARK_THEME_PARITY_LEDGER_20260920.md:160`（分组管理截图里的「在读/未读/已读/连载已读/完本已读」）。**待主代理核对台账**（属截图取证记录，未见需求/缺口登记）。
- **建议优先级**：**P2** ｜ **需用户裁决**（参考版独有；实现涉及 DB 种子、Rust 查询与 Dart 分组展示）。

### G4 换源迁移选项面板（ChangeSourceMigrationOptions）

- **功能**：换源（含共存场景）确认前弹出选项 sheet，可勾选迁移：阅读进度、分组、封面、分类、备注、作者、阅读配置；以及「删除已下载章节」（共存场景隐藏该项）。确认后按选项执行迁移。
- **参考版证据**：
  - `app/src/main/java/io/legado/app/ui/book/changesource/ChangeSourceMigrationOptionsSheet.kt`（`migrateReadingProgress/migrateGroup/migrateCover/migrateCategory/migrateRemark/migrateAuthor/migrateReadConfig/deleteDownloadedChapters`，`showDeleteDownloaded` 参数）
  - `domain/model/settings/ChangeSourceSettings.kt`、`data/repository/ChangeSourceSettingsRepository.kt`、`domain/usecase/BookMigration.kt`、`ChangeBookSourceUseCase.kt`、`ChangeSourceConfig.kt`
  - 原版对照：`legado-upstream` 无 `ChangeSourceMigration`/`migrateReadingProgress`（grep 零命中）→ 参考版独有。
- **我方现状**：`flutter_legado/lib/src/screens/change_source_screen.dart:89-99` 的「高级选项」仅含 搜索筛选/停止刷新/校验作者/加载字数/加载信息/加载目录/源分组单选/刷新列表（对齐原版 `change_source.xml`）；`grep -rliE "migrateReadingProgress|ChangeSourceMigration|migrateRemark" flutter_legado/lib/src` → **0 文件**；我方换源由 `ChangeSourceNotifier.apply` 走 Rust `switchSourcePrefetch`，无逐项迁移选项。
- **台账登记**：`docs/` 检索 `换源迁移|ChangeSourceMigration|迁移选项` → **0 命中**。
- **建议优先级**：**P2** ｜ **需用户裁决**（参考版独有交互增强；原版换源无此面板）。

### G5 AI 栈具体子能力（整体已登记，逐项未登记）

> 说明：AI 栈整体「暂缓/需单独立项与授权」已在台账（见 §1.1），此处只列**具体用户可见能力项**，供后续 AI 立项输入。**不重复按缺口要求立即实施**。

| 子项 | 参考版证据 | 我方现状 | 台账逐项登记 |
|---|---|---|---|
| AI 设置（供应商档案 / 模型档案 / 任务预设 / 模型列表拉取 / 预设供应商） | `ui/config/ai/AiConfigScreen.kt`、`AiProviderEditScreen.kt`、`AiModelEditScreen.kt`（共 `ui/config/ai/` 5,966 行）；`data/entities/AiProviderProfile.kt`、`AiTaskPreset.kt`；strings 2202-2377 | `settings_placeholder_screen.dart` 占位（明确「暂未支持」） | 整体登记：`SETTINGS_GAP_SCOPE` P-10；`MY_PAGE_ALIGNMENT_PLAN`（设置批10a） |
| 提示词设置（7 类任务：chat/translate/summary/clean/text_factory/analyze_speech 的 system prompt 编辑/重置/恢复默认） | `ui/config/ai/prompt/AiPromptConfigScreen.kt`；strings `ai_prompt_*` 2211-2242 | 无 | 未逐项登记 |
| AI 摘要配置页 | `ui/config/ai/summary/AiSummaryConfigScreen.kt` | 无 | 未逐项登记（R42 提「AI 摘要改写」待排期） |
| AI 对话完整版（会话抽屉+搜索+新建/重命名/删除、流式输出与停止、推理等级 `AiReasoningLevel`、思考卡片/步骤与耗时、消息分支/重新生成、工具调用确认、阅读上下文条、书内检索结果卡） | `ui/ai/chat/AiChatScreen.kt`（1,045 行）、`AiChatViewModel.kt`（807 行）、`AiReasoningCard.kt`、`AiThinkingCard.kt`、`AiThinkingStepsCard.kt`、`AiGeneratedMessageContent.kt`、`AiChatContract.kt`、`AiReasoningModeButton.kt`、`AiTaskResultSheet.kt`（`ui/ai/` 共 3,266 行） | `ai_chat_screen.dart` 仅 32 行占位（明确不接 LLM/网络） | 占位已登记（M1/M4）；完整能力未逐项登记 |
| 阅读器 AI 动作：AI 对话、章节梗概、AI 改写当前章、AI 选句清洗、AI 文本改写/预设 | `ui/book/read/ReadMenuActionDefs.kt:457-481`（`OpenAiChat`/`OpenChapterSummary`/`OpenAiCurrentChapterRewrite`）；`ui/book/read/sheet/ChapterSummarySheet.kt`、`AiTextCleanSheet.kt`、`AiTextRewriteSheet.kt`、`AiRewritePresetConfigSheet.kt` | 阅读菜单仅占位/无真实实现 | `UI_SCREEN_DIFF_INVENTORY_20260907.md:80`（AI 占位按钮，弹层完整形态待 AI 批次） |
| 章节翻译 + 翻译设置页 | `ui/config/translation/TranslationConfigScreen.kt`；`domain/usecase/TranslateChapterUseCase.kt`；`TranslationCache.kt` | `settings_placeholder_screen.dart` 翻译设置占位；无章节翻译 | 整体登记：`SETTINGS_GAP_SCOPE` P-10；设置批10a |
| 书架 AI 自动分组（由 AI 生成分组计划、应用前预览/确认，已排除私密分组） | `ui/main/bookshelf/autoGroup/AiAutoGroupSheet.kt`（734 行）、`data/repository/BookshelfAutoGroupRepository.kt`（176 行）、`domain/usecase/GenerateBookshelfAutoGroupPlanUseCase.kt`、`BookshelfAutoGroupGateway.kt` | 无 | **未登记**（即使按 AI 整体暂缓，也从未点名此功能） |
| AI 识别角色 | `domain/usecase/IdentifyBookCharactersUseCase.kt`；`BookCharacterListScreen.kt:125` TopBar 主操作 | Characters 仅手动闭环 | 已登记：`CHARACTERS_RESEARCH_20261123.md` §2.3/§8.4（2C） |
| 朗读 AI 分析（多角色识别/配音/AI cast/场景配乐/云 TTS/语音分析） | `ui/book/readaloud/casting/`、`ui/book/readaloud/cast/*Recognition*`、`help/readaloud/cast/Ai*`、`CloudTts*` | 无（角色与配乐页签置灰） | 已登记：`UPSTREAM_REFERENCE_SYNC` §三（cast 族）+ `CHARACTERS_RESEARCH` |

- **建议优先级**：**P3（整体另立项裁决，不逐项立即实施）** ｜ **需用户裁决**（AI 能力授权、API Key 归属、隐私与成本；同 `CHARACTERS_RESEARCH` R8）。
- **备注**：「书架 AI 自动分组」是唯一连 AI 整体条目都未点名的子项，建议在台账补一句归入 AI 栈。

### G6 背景文字样式（BgText：阅读主题的背景文字配置）

- **功能**：阅读主题/背景文字样式配置：样式列表（编辑/删除/恢复/导入/导出）、深色状态图标、背景色、背景图/透明度、样式名称；在阅读主题处通过长按条目进入样式面板（参考版 `GlobalThemePage`/`ReadStyleSheet` 的 `onOpenBgTextConfig(index)` 调用链）。
- **参考版证据**：
  - `app/src/main/java/io/legado/app/ui/book/read/sheet/BgTextConfigSheet.kt:59+`（`edit/delete/restore/import/export`、`dark_status_icon`、`bg_color`、`bg_image`、`bg_alpha`、`style_name` 等）
  - 调用链：`ReadBookScreen.kt:684-687`、`ReadStyleDelegate.kt:239-244`、`ReadStyleSheet.kt:45,99`、`ReadBookMenuBar.kt:669/813`、`ReadBookContract.kt:847-848,1344`、`ReadBookViewModel.kt:1492`
  - 原版对照：`legado-upstream/.../ui/book/read/config/BgTextConfigDialog.kt`（存在）；`BaseReadBookActivity.kt`、`ReadStyleDialog.kt`、`ReadBookActivity.kt` 均有引用 → **双基准均有**
- **我方现状**：`flutter_legado/lib/src` 中仅 `screens/reader_theme_screen.dart:15` 注释自认「日夜切换钮/长按进背景文字配置未实现」；其余 `grep -rliE "bgText|backgroundText|bg_text|背景文字"` 仅命中该注释与不相关的 `AccentBgTextView` 注释；`rust/legado-core` 无背景文字模型/配置；无结构/样式/图片读写实现。
- **台账登记**：`docs/` 检索 `背景文字|BgText` → **0 命中**（仅代码注释提及）。
- **建议优先级**：**P2** ｜ **不需要用户裁决**（双基准均有此能力，属对齐缺口；实现为阅读样式层增量，注意不破坏阅读测量/排版同源约束）。

### G7 Web 服务随应用启动自动开启（`webServiceAutoStart`）

- **功能**：其他设置新增开关「Start Web Service When App Opens」（默认 `false`）；应用主界面创建时根据该开关决定是否自动启动 Web 服务（服务停止/关闭时也会把该开关置 `false`，见参考版 `WebService.kt:126`）。
- **参考版证据**：
  - `app/src/main/res/values/strings.xml:2086`（`web_service_auto_start`）
  - `ui/config/otherConfig/OtherConfigScreen.kt:79-80`（`checked = state.webServiceAutoStart`）
  - `ui/config/otherConfig/OtherConfig.kt:15`、`OtherConfigContract.kt:13`、`OtherConfigViewModel.kt:90/348`
  - `data/AppConfig.kt`/`PreferKey.kt:91`/`FeatureSettingsRepositories.kt:517`/`domain/model/settings/OtherSettings.kt:6`
  - `ui/main/MainActivity.kt:393`（`requestWebService = otherSettingsGateway.currentSettings.webServiceAutoStart || …`）；`service/WebService.kt:126`
  - 原版对照：`legado-upstream` grep `webServiceAutoStart` → **0 命中**（仅 `webService`/`webServiceWakeLock`）→ 参考版独有。
- **我方现状**：`flutter_legado/lib/src` grep `webServiceAutoStart|web_service_auto_start` → **0 文件**；`other_settings_screen.dart` 无此项（现有 `webServiceWakeLock` 已实现）；应用启动不依据偏好自动启 Web 服务（仅手动开关）。
- **台账登记**：`docs/` 检索 `webServiceAutoStart|应用启动时.*Web|启动时自动启动` → 仅 `docs/WEB_SERVICE_KEEPALIVE_SURVEY_20261007.md:109` 一句「未找到：原版应用启动时自动拉起 WebService 的代码路径」（该调研只查了原版，未覆盖参考版新增开关）。**待主代理核对台账**（未见作为缺口登记）。
- **建议优先级**：**P3** ｜ **需用户裁决**（参考版独有，但为轻量开关；需确认是否纳入对齐）。

### 2.1 差集清单汇总

| 编号 | 功能 | 参考版证据 | 我方现状 | 双基准来源 | 台账登记 | 建议优先级 | 是否需用户裁决 |
|---|---|---|---|---|---|---|---|
| G1 | 首启四步引导（隐私→WebDAV→书文件夹→主题） | `feature/onboarding/*` 782 行；`WelcomeActivity.kt`；strings 1867-1887 | 仅启动闪屏（对齐原版） | 参考版独有（原版无） | 未作为功能登记（仅组件调研引用） | P2 | 是 |
| G2 | 书籍备注 `Book.remark` | `Book.kt:73`、`BookInfoScreen.kt:1598/2047`、`BookInfoEditScreen.kt:287`、`ReaderBookSheet.kt:531` | 无字段/无 UI（原版有 `book_memos`，我方已实现） | 参考版独有（原版无） | 0 命中 | P2（偏低） | 是（且需定 remark 与书备忘关系） |
| G3 | 智能伴生分组（5 个内置状态组） | `BookGroup.kt:40-44`、`AppDatabase.kt:391-420`、`BookDao.kt:53-57/889-893` | 无 | 参考版独有（原版无） | 仅截图清单出现字样 | P2 | 是 |
| G4 | 换源迁移选项面板 | `ChangeSourceMigrationOptionsSheet.kt` + `BookMigration.kt` | 无（仅原版高级选项） | 参考版独有（原版无） | 0 命中 | P2 | 是 |
| G5 | AI 栈具体子能力（配置/提示词/对话完整版/AI 动作/翻译/书架 AI 分组等） | `ui/ai/*` 3,266 行、`ui/config/ai/*` 5,966 行 | 仅占位壳 | 参考版独有（原版无） | 整体已登记；逐项及「书架 AI 自动分组」未登记 | P3（另立项） | 是 |
| G6 | 背景文字样式（BgText） | `BgTextConfigSheet.kt`；原版 `BgTextConfigDialog.kt` | 仅代码注释自认未实现 | **双基准均有** | 0 命中 | P2 | **否**（对齐项） |
| G7 | Web 服务随应用启动自动开启 | `OtherConfigScreen.kt:79`、`MainActivity.kt:393`、`strings.xml:2086` | 无 | 参考版独有（原版无） | 仅调研一句（未覆盖参考版） | P3 | 是 |

---

## 三、我方疑似未授权偏离项清单（反向核查）

核查方法：逐项比对 `flutter_legado/lib/src/screens/`（约 100 个界面/部件文件）与 `lib/src/services/`、`lib/src/utils/` 对参考版 `ui/**` 与 `legado-upstream` 同名/同语义能力；并检查我方已在文档登记的自述「我方特有/增强」项。

**结论：未发现「除已授权 5 项（LargeTitle 大标题、颜文字空态彩蛋、阅读热力图、AI 摘要改写占位、角色卡 Characters/相关书 RelatedBooks）之外，参考版与原版都不存在」的功能屏/服务。**

已核对并判定为「合规（双基准有 / 已授权 / 已登记）」的代表性项：

| 我方项 | 双基准核对结果 | 判定 |
|---|---|---|
| `screens/read_record_daily_view.dart` + `readRecordDaily`（阅读热力图/每日时长） | 参考版有 `ReadRecordOverviewScreen` 按日时间线，但无热力图；上游无 | 已授权（`UI_SCREEN_DIFF_INVENTORY`、`refactoring` 授权记录） |
| 大标题 / 颜文字空态 | 参考版有 LargeTitle；颜文字池对齐参考版 `EmptyMessage.kt` | 已授权 + 对齐参考版 |
| `characters_provider.dart` / `related_books_provider.dart` / `character_manage_dialog.dart` / `book_character_api.rs` | 参考版有 Characters/RelatedBooks（授权 2026-09-05） | 已授权、已登记（R42、`CHARACTERS_RESEARCH`） |
| `screens/ai_chat_screen.dart` 占位、`settings_placeholder_screen.dart`（AI 设置/翻译/实验室占位） | 参考版有真实对应功能；我方只是占位壳 | 用户 2026-11-04 裁决占位（已登记），**不算新增功能**，但属"可点不可用"壳（见 §四建议） |
| `services/bottom_bar_skin_service.dart`、`bottom_bar_skin_screen.dart` | 原版有 `BottomBarSkinManager.kt`/`BottomBarSkinArchive.kt` | 对齐原版 ✅ |
| `services/auto_check_new_backup_scheduler.dart`、`headset_media_button_service.dart`、`process_text_service.dart`、`launcher_icon_service.dart`、`nav_icon_store.dart`、`cover_palette_service.dart`、`read_aloud_timer_settings.dart`、`auto_task_scheduler.dart`、`screens/change_source_screen.dart` 等 | 参考版/原版均有对应实现（分别检索命中） | 对齐 ✅ |
| 本地 cbz 漫画、源分享口令、字号上限 100、深色纯黑、首页页签等 | 文档记录为用户授权 / 参考版已有 | 合规（已登记） |
| `screens/curl_analyze_url_sheet.dart` | 原版有 `CurlAnalyzeUrlDialog.kt`/`CurlAnalyzeUrlConverter.kt` | 对齐原版 ✅ |

**唯一的双基准分歧提示（非「未授权偏离」，但需裁决）**：
- **书备忘 `book_memos`（原版）vs 书籍备注 `Book.remark`（参考版）**：我方按原版实现了 `book_memos`（`rust/legado-db/src/schema.rs:549`），参考版无 `book_memos` 而有 `Book.remark`；两者语义相近（书籍级备注文本）。当前我方「选了原版实现」并非自创新功能，但构成 G2 的裁决前提。
- 另一处形式分歧：`settings_placeholder_screen.dart` 为对齐参考版入口而添加的「占位壳」在参考版是真实可用页；这是"缺功能"（已登记），不是"多加功能"。

---

## 四、后续重构修改建议与原因（按优先级排序）

> 新增要求章节：逐项给出 ① 建议（对齐实现 / 登记待裁决 / 清理）② 原因（双基准口径依据）③ 是否需用户裁决（新增功能授权）。

| 排序 | 项 | ① 建议 | ② 原因（双基准依据） | ③ 是否需用户裁决 |
|---|---|---|---|---|
| 1 | **G6 背景文字样式（BgText）** | **对齐实现**：在阅读主题/样式层补「背景文字」样式配置（样式增删改、恢复默认、导入导出、深色状态图标、背景色/背景图/透明度/样式名），并接上参考版/原版共同的入口（阅读主题条目长按/样式面板）。实现时保持阅读排版/测量同源约束，避免翻页层回归 | **双基准均有**（原版 `BgTextConfigDialog.kt` + 参考版 `BgTextConfigSheet.kt`）；我方仅 `reader_theme_screen.dart:15` 注释自认未实现，三份台账零登记 → 是对齐缺口而非新增功能，无需走「超出参考版」授权。优先级高于其余新缺口，因为双基准皆要求且无需裁决 | **否**（对齐既有能力） |
| 2 | **G1 首启四步引导（Onboarding）** | **先登记待裁决**：若用户授权，则按参考版 4 页流程实现（隐私协议同意 → WebDAV 配置/备份恢复 → 默认书籍文件夹 → 主题模式 + 完成进主页）；拆分为「隐私同意页」「WebDAV/恢复页」「文件夹页」「主题页」四步，沿用我方既有隐私/备份/文件夹/主题能力，不新造后端存储；同步补冷启动路由与完成态持久化 | 参考版独有（原版 `WelcomeActivity` 仅闪屏、无 onboarding）；我方 `welcome_screen.dart` 注释明确按原版做闪屏、且审计 D2/P2-11 判过“非轮播”→ 属参考版新增功能，按红线须先获授权才能加；不便跳过：参考版把隐私同意、WebDAV 恢复、默认书目录、主题选择集中在首启，用户可见形态差异明显 | **是**（参考版独有流程） |
| 3 | **G2 书籍备注 `Book.remark`** | **先裁决口径，再对齐实现**：选项 A（对齐参考版）：`Book` 增 `remark` 字段（DB 迁移 + Rust/Dart 模型 + 详情展示/编辑对话框 + 书籍编辑页 + 阅读器信息面板 + 换源迁移 + 备份往返）；选项 B：确认用我方已实现的「书备忘 `book_memos`」承接同类需求、不再加 `remark`，并在台账登记「与参考版字段名/入口不同」差异；选项 C：两者并存（成本最高，不推荐） | 参考版有 `Book.remark` 且在详情/编辑/阅读器信息/换源迁移/编辑页 5 处可见；原版无 `remark`、但原版有 `book_memos`（我方已实现）。属**双基准分歧**：不能自行选择（AGENTS.md：双基准实质差异须暂停并请用户裁决）。工作量小（字段+UI 展示编辑）但涉及 DB/契约/备份，建议先裁决 | **是**（双基准分歧 + 参考版独有字段） |
| 4 | **G3 智能伴生分组** | **登记待裁决**：若授权，按参考版加 5 个内置特殊分组（`-20..-24`）+ DB 种子幂等插入 + Rust `BookDao` 等价查询/计数（受公开/私密过滤约束）+ Dart 分组管理/书架过滤接入；若暂不做，在台账明确登记「参考版独有、暂不实施」 | 参考版有（`BookGroup.kt:40-44`、`AppDatabase.kt:391-420`、`BookDao.kt` 多组 flows）；原版只有 `IdAll/IdLocal/IdAudio/IdNetNone/IdLocalNone/IdVideo/IdError`，**无**状态伴生组 → 参考版独有功能。我方仅截图清单出现过这些名称但无功能登记；实现要动 DB 与书架查询，故需先裁决 | **是**（参考版独有） |
| 5 | **G4 换源迁移选项面板** | **登记待裁决**：若授权，在换源确认前加选项 sheet（阅读进度/分组/封面/分类/备注/作者/阅读配置 + 删除已下载章节，共存场景隐藏删除项），并按选项执行/传参到 Rust；若不授权，在台账登记「参考版独有，暂不实施」 | 参考版有 `ChangeSourceMigrationOptionsSheet.kt` + `BookMigration.kt`/`ChangeBookSourceUseCase.kt` 迁移能力；原版无迁移选项（只有默认迁移语义）→ 参考版独有交互增强。我方换源页现仅原版高级开关（`change_source_screen.dart:89-99`），三项台账 0 命中；因涉及换源主链与数据迁移风险，建议先裁决 | **是**（参考版独有交互） |
| 6 | **G7 Web 服务随应用启动自动开启** | **登记待裁决**：若授权，在「其他设置」加 `webServiceAutoStart` 开关（默认 false），启动主界面时按开关决定启停 Web 服务；若不授权，仅登记差异（参考版有、原版无） | 参考版有 `web_service_auto_start`（`OtherConfigScreen.kt:79`、`MainActivity.kt:393`、`WebService.kt:126`）；原版无（grep 0）→ 参考版独有。我方 `other_settings_screen.dart` 无此项，且 `WEB_SERVICE_KEEPALIVE_SURVEY` 只核对过原版（未覆盖参考版新增开关）。属轻量单开关，但仍是参考版独有能力 | **是**（参考版独有） |
| 7 | **G5 AI 栈具体子能力** | **维持「登记待裁决、另立项」**：不逐项开工；建议在台账/ACTIVE_PLAN 把 §二 G5 清单（供应商/模型/任务预设配置、7 类提示词设置、AI 摘要配置、AI 对话完整版（推理/分支/工具确认/阅读上下文/书内结果）、阅读器 AI 动作、章节翻译+翻译设置、书架 AI 自动分组）作为「AI 能力」单一立项的输入；其中「书架 AI 自动分组」此前从未被任何台账点名，应补登记归入 AI 栈 | AI 栈整体已登记为「暂缓/需授权/需 8 张表+外部 LLM」（`CHARACTERS_RESEARCH` §2.3/§8.4 R8、`SETTINGS_GAP_SCOPE` P-10、`MY_PAGE_ALIGNMENT_PLAN` M1/M4、R42）；但子能力与书架 AI 自动分组未逐项登记 → 不构成需立刻实现的新缺口，但应在台账补齐口径，避免后续再次以「新缺口」重复发现 | **是**（AI 能力需授权：API Key/隐私/成本） |
| 8 | **疑似未授权偏离（反向核查）** | **登记待裁决（仅口径）**：未发现需清理的未授权功能屏/服务；建议在 `docs/REMAINING_WORK_INVENTORY` 补一条「双基准分歧登记：书备忘 `book_memos`（原版，我方已实现）vs 书籍备注 `Book.remark`（参考版）」，并把占位壳（AI 聊天/AI 设置/翻译设置/实验室）维持「占位已登记」标注 | 5 项授权清单外未检出参考版/原版都不存在的功能屏；`book_memos` 与原版一致、`Book.remark` 与参考版一致，两者冲突属双基准口径问题而非自创；占位壳源自 2026-11-04 用户裁决（已登记） | **否**（仅口径登记）/ G2 部分 **是** |

**清理项**：无（本次只读核查未发现须删除的未授权偏离代码）。

---

## 五、方法与局限

- 参考版 git 历史不可用（单快照 2 条提交），无法给出「相对 3.26.19 的精确提交级新增」；本报告「新增」取「参考版 3.26.19 源码 vs 我方实现/台账」差集口径。
- 参考版 `ui/widget/` 为组件库，不存在桌面小组件；任务书所述「桌面小组件」前提已修正（§〇-1）。
- 我方台账关键字检索用 `python -X utf8` 对 `docs/**/*.md`（排除过期文档）逐条扫描；关键零命中已复核：`onboarding`（lib 0 文件）、`remark|BookRemark|EditRemark`（lib+rust 0 文件）、`IdReading|IdUnread|IdReadFinished`（lib+rust 0 文件）、`migrateReadingProgress|ChangeSourceMigration|migrateRemark`（lib 0 文件）、`webServiceAutoStart|web_service_auto_start`（lib 0 文件）、`背景文字|BgText`（lib 仅 1 条注释 + 1 条无关注释；docs 0 命中）。
- 「待主代理核对台账」标记只用于 G3 与 G7 两项（截图/调研出现过字样但未见功能条目），其余零命中项已按 0 命中口径给出。
- 本次仅只读审查，未跑构建/测试（按任务只读约束），未修改代码、未 commit、未 push；仅新增本报告文件。

---

线5 参考版差集审查子代理 ｜ 2026-12-26
