# 对话框控制器过早释放问题审计清单

- 审计日期：2026-12-27
- 审计范围：`flutter_legado/lib/`（排除 `*.g.dart` / `*.freezed.dart`）
- 审计性质：只读调研，未修改任何源码、未提交、未运行构建或测试
- 问题模式：调用方创建 `TextEditingController` / `FocusNode` / `ScrollController` / `ValueNotifier` 等传入 `showDialog` / `showModalBottomSheet` 弹出的对话框，在 `await` 返回后立即（或经 `addPostFrameCallback` / `Future.delayed` 延后一帧）调用 `dispose()`。对话框关闭存在退场动画，期间子树仍挂载，若发生重建或写入会访问已释放对象——调试版崩溃（组件树损坏 / "used after being disposed" 断言），正式版预计不崩溃但写法不正确。
- 正确做法：对话框提取为自持有状态组件，控制器在 `State` 内创建、`State.dispose()` 中释放，只回传值。

## 一、结论摘要

1. 全库共扫描到 **292 处弹窗调用点**（仅 `showDialog` 与 `showModalBottomSheet` 两种；lib/ 中无 `showCupertinoDialog` / `showGeneralDialog` / `showBottomSheet` / `showCupertinoModalPopup` / `showModalBarrier` 使用）。
2. **存在问题（弹窗返回后立即释放）：3 处**，分布在 3 个文件：
   - `flutter_legado/lib/src/widgets/reader/text_selection_panel.dart`（划线高亮底部面板，`selectedColor` ValueNotifier）
   - `flutter_legado/lib/src/screens/bookshelf_manage_screen.dart`（切换书源进度对话框，`progress` ValueNotifier）
   - `flutter_legado/lib/src/screens/bookshelf_screen.dart`（更新全部书籍进度对话框，`progress` ValueNotifier）
3. 另发现 **19 处控制器泄漏**（控制器创建后从不释放）。泄漏不属于本次"过早释放崩溃"模式（不会崩溃），但同属对话框控制器生命周期管理错误，单独列表备注，建议随后续批次修复。
4. 其余弹窗均无问题：对话框内容组件自持控制器（约 30 处，含三处已修复位置）、控制器为屏幕/组件字段随组件生命周期释放（2 处）、或对话框无任何输入组件（约 20 组确认框/菜单/选择器）。
5. 触发崩溃可能性最高的是 `text_selection_panel.dart:796`（与项目内三处已修复的实机崩溃同款模式），建议优先修复。

## 二、存在问题位置总表（3 处）

| # | 文件 | 函数 | 关键行号 | 分类 | 触发崩溃可能性 | 简要说明 |
|---|------|------|----------|------|----------------|----------|
| 1 | `flutter_legado/lib/src/widgets/reader/text_selection_panel.dart` | `_openHighlightDialog`（718-799） | 创建 719-720；弹窗 721-794；释放 **796** | 存在问题（弹窗返回后立即释放） | **中低**（调试版可触发；见 2.1） | `showModalBottomSheet` 返回后立刻 `selectedColor.dispose()`；另 `noteCtrl`（719）从不释放属泄漏 |
| 2 | `flutter_legado/lib/src/screens/bookshelf_manage_screen.dart` | `_switchSelectedSource`（180-294） | 创建 254；弹窗 255-276（不 await）；释放 **288**（另 284 为 !mounted 分支） | 存在问题（pop 后立即释放） | **低**（见 2.2） | 进度对话框 `Navigator.pop(context)`（287）后立刻 `progress.dispose()`，退场动画期间对话框仍挂载 |
| 3 | `flutter_legado/lib/src/screens/bookshelf_screen.dart` | `_updateAllBooks`（3072-3155） | 创建 3094；弹窗 3096-3117（不 await）；释放 **3142**（另 3138 为 !mounted 分支） | 存在问题（pop 后立即释放） | **低**（见 2.3） | 与 #2 同款进度对话框模式 |

### 2.1 text_selection_panel.dart `_openHighlightDialog`（718-799）——建议优先修复

```dart
final noteCtrl = TextEditingController();          // 719（从不释放 → 泄漏，次要问题）
final selectedColor = ValueNotifier<Color>(color); // 720
final ok = await showModalBottomSheet<bool>(       // 721-794
  builder: (ctx) {
    final bottom = MediaQuery.viewInsetsOf(ctx).bottom;   // 726 键盘开合触发重建
    ... ValueListenableBuilder<Color>(valueListenable: selectedColor, ...) // 739-740
    ... onTap: () => selectedColor.value = c,             // 747 写入 → 退场期触发 debug 断言
    ... TextField(controller: noteCtrl, maxLines: 3, ...)  // 769-775 无 autofocus
  });
final chosen = selectedColor.value;  // 795
selectedColor.dispose();             // 796 ← 过早释放
... await _saveHighlight(chosen, note: noteCtrl.text.trim()); // 798
```

触发可能性评估（依据见第八节 SDK 断言核实）：

- 输入框无 autofocus，打开时不自动弹键盘；但用户若输入过备注，点"确定"关闭时键盘收起，`viewInsets` 变化会在退场动画期间重建 sheet 的 builder（726 行读取 `viewInsetsOf` 构成依赖）。当前 SDK 3.44.8 下重建路径只**读** `.value`（getter 无断言）与 `removeListener`（明确允许），不会崩溃。
- 退场期间（约 250ms）若点击色块（747 行写 `selectedColor.value` → setter → `notifyListeners` 有 `debugAssertNotDisposed` 断言），调试版会报 "A ValueNotifier was used after being disposed" 红屏；正式版为静默 no-op。此窗口需要用户在退场动画内点击，概率低但真实存在。
- 该模式与项目内三处已修复的实机崩溃（auto_task_screen Task #54 注释 117-120/956-960；bookshelf_screen 3157-3166 注释记载 2.0.521 验收 3.7 崩溃；webdav_settings_screen 266-267 注释）同款，历史上在含 autofocus 输入框的对话框上实际崩溃过。
- 附带问题：`noteCtrl`（719）创建后从不释放，属泄漏。

修复建议：将 sheet 内容提取为自持 StatefulWidget（参考同库 `_BookUpdateTaskDialog`、webdav `_TextInputDialog` 模板），控制器在 State 内创建并随 `State.dispose()` 释放，仅回传 `(color, note)` 值。

### 2.2 bookshelf_manage_screen.dart `_switchSelectedSource`（180-294）

- 254：`final progress = ValueNotifier<int>(0);`
- 255-276：`showDialog<void>(barrierDismissible: false, ...)` 弹出进度对话框（**不 await**），258-259 用 `ValueListenableBuilder` 监听 `progress`。
- 279-281：`onProgress` 回调写 `progress.value`。
- 283-285：`if (!mounted) { progress.dispose(); return; }`（屏幕已销毁分支）。
- 287：`Navigator.pop(context);` 关闭进度对话框；**288：`progress.dispose();`** ← pop 返回后立即释放，退场动画期间对话框仍挂载。
- 同函数 199（选择书源）、228（确认）两个对话框无控制器，无问题。

触发可能性评估：**低**。对话框无输入框（无键盘 / viewInsets 因素）；对 `progress.value` 的写入全部发生在 `await switchSelectedSource(...)` 循环内、pop 之前，pop 后无写入源；spinner 动画属渲染层，不触发 widget 重建；退场期 `ValueListenableBuilder` 卸载时的 `removeListener` 在 3.44.8 明确允许。残余风险：284 行 !mounted 分支在屏幕销毁时对话框可能仍完整挂载，此时 dispose 略激进（边缘情形）。

### 2.3 bookshelf_screen.dart `_updateAllBooks`（3072-3155）

与 2.2 完全同款的进度对话框模式：

- 3094：`final progress = ValueNotifier<int>(0);`
- 3096-3117：不 await 的进度对话框（3099-3100 `ValueListenableBuilder`）。
- 3121：更新循环内写 `progress.value`。
- 3137-3139：`if (!mounted) { progress.dispose(); return; }`。
- 3141：`Navigator.pop(context);`；**3142：`progress.dispose();`** ← 过早释放。

触发可能性评估：**低**（理由同 2.2）。

## 三、控制器泄漏位置（19 处；分类"无过早释放问题"，备注泄漏）

以下位置的对话框控制器创建后**从未调用 dispose**（全文件或全函数核查确认）。不会触发本次审计的崩溃模式（对象一直活着），但每次打开对话框泄漏一个控制器及其监听，属生命周期管理错误，建议后续按自持模式批量改造。

| # | 文件 | 函数（行号范围） | 泄漏控制器（创建行） | 备注 |
|---|------|------------------|----------------------|------|
| 1 | `flutter_legado/lib/src/screens/auto_task_screen.dart` | `_showAddTaskDialog`（382-476） | nameController（383）、cronController（385） | 文件内 dispose 仅 993-996（属 `_BookUpdateTaskDialog` State） |
| 2 | 同上 | `_showEditTaskDialog`（553-646） | （554）、（556） | 同上 |
| 3 | 同上 | `_showImportOnlineDialog`（677-712） | ctrl（678） | 同上 |
| 4 | `flutter_legado/lib/src/screens/audio_screen.dart` | `_showAudioCacheRange`（1362-1455） | startCtrl（1381）、endCtrl（1382） | 文件内 dispose 225-244 属屏幕 State |
| 5 | `flutter_legado/lib/src/screens/book_group_screen.dart` | `_showEditDialog`（101-229） | nameController（106，autofocus 126）、coverController（107） | 全文件零 dispose |
| 6 | `flutter_legado/lib/src/screens/custom_theme_screen.dart` | `_saveTheme`（346-390） | controller（347，autofocus 354） | 全文件零 dispose |
| 7 | `flutter_legado/lib/src/screens/dict_screen.dart` | `_showRuleEditor`（397-461） | nameCtrl（398）、urlCtrl（399-400） | 函数尾部 449-461 无 dispose；文件内 dispose 42-45 属屏幕字段 `_searchController` |
| 8 | `flutter_legado/lib/src/screens/other_settings_screen.dart` | `_editJsSourceApiToken`（889-928） | ctrl（890） | — |
| 9 | 同上 | `_showNumberInputDialog`（1143-1179） | controller（1149，autofocus 1156） | — |
| 10 | 同上 | `_showTextInputDialog`（1182-1213） | controller（1189，autofocus 1196） | — |
| 11 | `flutter_legado/lib/src/screens/rss_articles_screen.dart` | `_showSetVariableDialog`（1425-1491） | ctrl（1438，autofocus: false 1448） | 文件内 dispose 1565-1567 属 `_RssSearchDialog` State（自持，无问题） |
| 12 | `flutter_legado/lib/src/screens/txt_toc_rules_screen.dart` | `_showRuleForm`（262-348） | nameCtrl（264）、ruleCtrl（265）、replacementCtrl（266-267）、exampleCtrl（268） | 文件内 dispose 56-58 属屏幕 `_fsController` |
| 13 | 同上 | `_showTestDialog`（350-432） | textCtrl（351） | 同上 |
| 14 | `flutter_legado/lib/src/widgets/reader/reader_action_helpers.dart` | `showReaderEditContentDialog`（113-152） | ctrl（119） | 全文件零 dispose |
| 15 | `flutter_legado/lib/src/widgets/reader/reader_charset_dialog.dart` | `showReaderCharsetDialog`（36-96） | ctrl（39） | 全文件零 dispose |
| 16 | `flutter_legado/lib/src/widgets/reader/reader_download_dialog.dart` | `showReaderOfflineCacheDialog`（28-112） | startCtrl（40-41）、endCtrl（42） | 全文件零 dispose |
| 17 | `flutter_legado/lib/src/widgets/reader/reader_top_bar.dart` | `_showSimulatedReadingDialog`（340-416） | startCtrl（345-346）、dailyCtrl（347） | 文件内 dispose 115-117 属屏幕 `_menuController`（非本次对象） |
| 18 | `flutter_legado/lib/src/widgets/reader/reader_config_panel_builders.part.dart` | `_showNumberDialog`（972-1006） | controller（978，autofocus 988） | 函数局部变量，part 文件内零 dispose |
| 19 | `flutter_legado/lib/src/screens/theme_config_screen.dart` | `_showNumberInputDialog`（2715-2751） | controller（2721，autofocus 2728） | 文件内 dispose 3360-3362 属其他 State 的 `_controller` 字段，与本局部变量无关 |

## 四、无问题——对话框组件自持控制器（已逐一核对源码）

以下对话框内容为独立 StatefulWidget，控制器在 State 内创建、`State.dispose()` 释放，调用方只接收返回值。含输入框者均安全：

| 文件 | 对话框组件 | 证据（行号） |
|------|-----------|--------------|
| `flutter_legado/lib/src/screens/auto_task_screen.dart` | `_BookUpdateTaskDialog` | 类 961-1050，调用点 127；Task #54 修复注释 117-120、956-960（参考实现） |
| `flutter_legado/lib/src/screens/bookshelf_screen.dart` | `_AddByUrlDialog` | 类 3732-3800（dispose 3744-3748），调用点 3168；**已修复位置**（见第七节） |
| 同上 | `_ImportBookshelfDialog` | 类 3807-3876，调用点 3270；**已修复位置** |
| `flutter_legado/lib/src/screens/highlight_rules_screen.dart` | `_RenameGroupDialog` | 类 1006-1053，调用点 826；**已修复位置**（旧代码为 addPostFrameCallback 延后释放变体） |
| 同上 | `_HighlightGroupManageDialog` / `_HighlightRuleEditSheet` | 类 779 / 1055-1205，调用点 285 / 332 |
| `flutter_legado/lib/src/screens/webdav_settings_screen.dart` | `_TextInputDialog` / `_AutoBackupDialog` / `RestoreIgnoreDialog` / `BackupContentDialog` | 调用点 270 / 336 / 1251、1266 / 1311；266-267 与 1962-1963 注释明确记载本审计模式及自持理由 |
| `flutter_legado/lib/src/widgets/character_manage_dialog.dart` | `CharacterManageDialog` | 类 35；控制器字段 287-291，initState 创建 299-302 起，dispose 308-315；由 edit_book_info_screen.dart:182 调用 |
| `flutter_legado/lib/src/widgets/classic_login_dialog.dart` | `ClassicLoginDialog` | `_controllers` 字段 85，dispose 113-119 统一释放 |
| `flutter_legado/lib/src/screens/source_screen_widgets.part.dart` | `_TextPromptDialog` | 类 37；由 source_screen_actions 调用点 291 / 313 / 408 使用 |
| `flutter_legado/lib/src/screens/rss_source_manage_screen.dart` | `_TextPromptDialog` | 类 1356 |
| `flutter_legado/lib/src/widgets/custom_group_dialog.dart` | `CustomGroupDialog` | 带模式注释；由 association_import_dialog.dart:198 调用 |
| `flutter_legado/lib/src/widgets/login_v2_dialog.dart` | `LoginV2Dialog` | 34-62 |
| `flutter_legado/lib/src/screens/verification_code_listener.dart` | `_VerificationCodeDialog` | 类 105，调用点 73，带注释 |
| `flutter_legado/lib/src/screens/privacy_settings_screen.dart` | `PrivacyPasswordDialog` / `PrivacyClearPasswordDialog` | 606 / 782 |
| `flutter_legado/lib/src/screens/privacy_unlock_dialog.dart` | `_PrivacyUnlockDialog` | 调用点 64 |
| `flutter_legado/lib/src/screens/remote_book_screen.dart` | `_ServerEditDialog` | 类 488 起；注释明确解释"showDialog 返回先于退场动画、调用方立即 dispose 会崩溃"问题 |
| `flutter_legado/lib/src/controllers/explore_page_control.dart` | `_ExploreJumpPageDialog` | 类 120 起 |
| `flutter_legado/lib/src/widgets/marking_sheet.dart` | `MarkingSheet` | 类 97-127，调用点 73 |
| `flutter_legado/lib/src/screens/rss_articles_screen.dart` | `_RssSearchDialog` | 类 1551-1568（dispose 1565-1567） |
| `flutter_legado/lib/src/widgets/video_settings_dialog.dart` | `_VideoEpisodePanel` / `_VideoSpeedPanel` | 类 295 / 312 |
| `flutter_legado/lib/src/widgets/source_share_passphrase_dialog.dart` | `SourceSharePassphraseDialog` | 调用点 30 |
| `flutter_legado/lib/src/widgets/rule_sub_screen.dart` | 规则编辑 sheet | 565-583 自建 sheet 组件 |

另有约 15 个 sheet/dialog 组件文件（curl_analyze_url_sheet、direct_link_upload_settings_sheet、page_key_config_sheet、dict_dialog、read_aloud_timer_sheet、explore_kind_select_sheet、explore_source_select_sheet、search_filter_panel、text_processing_sheet、reader_padding_config_sheet、reader_top_bar_config_sheet、search_screen_scope_sheet `_SearchScopeSheet`（42-61）等）：扫描确认其弹窗语句范围内**不存在调用方持有的控制器引用**（内容为独立组件或无输入），无本审计问题。此组依据为扫描证据（scan4/scan5 零命中）加抽查，未逐一通读。

## 五、无问题——控制器为屏幕/组件字段，随组件生命周期释放

| 位置 | 说明 |
|------|------|
| `flutter_legado/lib/src/screens/bookmark_screen.dart` `_showSearchDialog`（208-245） | 使用屏幕字段 `_searchController`（29 创建，屏幕 State dispose 41-44 释放；autofocus 217）。字段存活期长于对话框，无过早释放问题 |
| `flutter_legado/lib/src/widgets/dynamic_search_app_bar.dart`（66 `controller: widget.searchController`） | 组件字段，由 explore/rss 顶栏的屏幕字段传入，同上安全 |

## 六、无问题——对话框无输入组件（确认框/菜单/选择器，无控制器引用）

以下弹窗经核对不含 TextField/输入组件、不引用任何外部控制器（扫描 + 抽查确认）：

- `auto_task_screen.dart`：921（选项菜单）、481
- `bookshelf_manage_screen.dart`：81、136、199、228
- `bookmark_screen.dart`：166；`code_edit_screen.dart`：117；`file_manage_screen.dart`：173；`source_login_screen.dart`：124
- `cover_rule_config_screen.dart`：165；`highlight_rules_screen.dart`：240、304、865
- `rss_articles_screen.dart`：1511（`_clearArticles` 确认框）；`rss_screen.dart`：70、131（`_ReadRecordDialog` 纯列表）
- `theme_config_screen.dart`：2764（`_showFontScalePicker` 仅 Slider）；`privacy_unlock_dialog.dart`：40；`direct_link_screen.dart`：172
- `bottom_bar_skin_assign_screen.dart`：159（调色板选择，无文本输入）；`reader_top_bar.dart`：186（切换书源菜单）；`reader_config_panel_builders.part.dart`：1082

## 七、排除说明

### 7.1 已修复的三处（工作区未提交改动，不计入问题）

1. `bookshelf_screen.dart` "添加网址"对话框：旧代码过早释放，现已重构为 `_AddByUrlDialog` 自持（3732-3800），3157-3166 注释记载 2.0.521 实机验收 3.7 崩溃。
2. `bookshelf_screen.dart` "导入书单"对话框：同上，现 `_ImportBookshelfDialog` 自持（3807-3876）。
3. `highlight_rules_screen.dart` 分组改名对话框：git diff 显示旧代码为 `addPostFrameCallback((_) => ctrl.dispose())` 延后一帧变体，现已重构为 `_RenameGroupDialog` 自持（1006-1053）。

### 7.2 非对话框的 dispose（扫描命中但排除）

- `reader_comic_screen.dart` 824 / 835：`addPostFrameCallback` 延后释放 PageController——页面级控制器切换（非对话框），带注释说明，属正常用法。
- `bookshelf_screen.dart` 363：`_tabController?.dispose()`——屏幕级 TabController 重建。
- `video_screen.dart` 643 / 1096：播放器控制器；`page_turn_controller.dart` 406：AnimationController；`stream_audio_player.dart` 179；以及 image/painter/buffer 类 dispose——均与对话框无关。

### 7.3 变体排查结果

- `Future.delayed` + dispose：0 命中。
- `whenComplete` / `.then` + dispose：0 命中。
- `addPostFrameCallback` + dispose 且对象为对话框控制器：仅上述已修复的 highlight_rules 旧代码一处（现已被自持模式取代）。
- builder 内创建控制器后在弹窗语句外释放：0 命中。
- Cupertino 系弹窗（showCupertinoDialog 等）：lib/ 中无使用。

## 八、Flutter SDK 断言行为核实（触发可能性评估依据）

环境：Flutter 3.44.8 stable（`D:\Flutter\SDK\flutter`；pubspec 约束 `>=3.44.0`）。源码核实 `packages/flutter/lib/src/foundation/change_notifier.dart`：

- `removeListener`（339-344）：注释明确**允许**在已 disposed 实例上调用（退场期 ValueListenableBuilder 卸载安全）。
- `notifyListeners`（413-414）、`addListener`（272-273）、`dispose`（376-377）：有 `debugAssertNotDisposed` 断言。
- `ValueNotifier.value` getter 为 `T get value => _value;` **无断言**；setter 经 `notifyListeners` **有断言**。
- `TextEditingController extends ValueNotifier<TextEditingValue>`（`editable_text.dart:221`），同理。

推论（对当前 SDK）：退场动画期间**只读**访问（`.value` / `.text` getter、`removeListener`）不会崩溃；**写入**（`.value=` / `.text=` / `addListener`）在调试版触发断言（红屏/报错），正式版因监听列表已清空为静默 no-op。项目内多处女注释记载的实机 debug 崩溃（Task #54、2.0.521 验收 3.7 等）与该写入路径及历史 SDK 行为一致，是本审计判定"存在问题"的实证基础。

## 九、扫描方法（供复核）

扫描脚本与中间结果位于 `D:\OH-WorkSpace\LegadoTeam\legado\tmp_dialog_audit\`（Python 脚本以文件形式编写，经 `python -X utf8` 运行——Git Bash 下 grep 检索中文不可靠）：

1. `scan_dialogs.py` → `scan_out.json`：邻近窗口粗扫（弹窗调用前 150 行内的控制器创建 / 后 80 行内的 dispose），68 候选，噪声大，仅作起点。
2. `scan2.py` → `scan2_out.json`：函数作用域精确扫描——先清洗字符串/注释（保留结构），再大括号配对定位函数体与弹窗语句范围，报告范围内创建点与 dispose 点，16 命中。已知缺陷：`find_block_end` 不处理签名参数列表中的 `{}`（如 `{required X}`），dict_screen `_showRuleEditor` 因此漏报，由第 3 步兜底。
3. `scan3.py` / `scan3b.py` → `scan3_out.json` / `scan3b_out.json`：**完整性关键步**——"过早释放"必然表现为"非生命周期 `dispose()` 方法内的 dispose 调用"，故全量枚举 lib/ 中所有此类调用（40 条）并逐条人工核查，其中对话框相关仅 3 条（即第二节 3 处问题）；其余为屏幕/播放器/页面级控制器或误报。
4. `scan4.py` → `scan4_out.json`：对全部 292 个弹窗调用点，提取语句范围内 `controller:` / `focusNode:` / `valueListenable:` / `scrollController:` 等引用的标识符，映射到全文件创建位置，凡创建在语句范围外（调用方持有）即列出，23 命中——构成权威候选清单，全部打开源码核实。
5. `scan5.py`：宽松标识符扫描交叉验证（不依赖 `key:` 前缀），29 命中；较 scan4 新增 6 条经核实均为误报（回调参数名、`url` / `name` / `v` 等泛标识符被宽松模式误匹配）。
6. 补充核查：点号形式控制器引用（`controller: obj.x`）全库 grep——仅命中全局 store（`CoverAlbumStore.instance.revision`）、对话框内部 State map（classic_login_dialog）与组件字段（dynamic_search_app_bar），均已归类；`builder:` 内创建控制器后外释的变体扫描 0 命中。

所有"存在问题"与"泄漏"结论均实际打开源码逐行核对（函数全文 + 全文件 dispose grep 双重确认），非仅凭扫描结果。

## 十、修复优先级建议

| 优先级 | 位置 | 理由 |
|--------|------|------|
| P0 | `text_selection_panel.dart:796`（`selectedColor.dispose()`，连带 719 `noteCtrl` 泄漏） | 经典过早释放模式，与三处已修复实机崩溃同款；含输入框与可点击色块，退场期存在真实写入路径；调试版可复现崩溃 |
| P1 | `bookshelf_manage_screen.dart:288`、`bookshelf_screen.dart:3142`（两处进度 `progress.dispose()`） | 同款模式但对话框无输入、退场期无写入源，风险低；修复简单（进度组件自持 ValueNotifier，或 pop 后随退场完成释放） |
| P2 | 第三节 19 处泄漏 | 不崩溃、属内存/监听泄漏；建议按自持模式模板（`_BookUpdateTaskDialog`、webdav `_TextInputDialog`）批量改造；其中含 autofocus 输入框的 6 处（book_group_screen:106、custom_theme_screen:347、other_settings_screen:1149/1189、reader_config_panel_builders.part.dart:978、theme_config_screen:2721）在改造为"await 后释放"写法时须格外小心，避免引入新的过早释放 |

---

只读调研子代理 ｜ 2026-12-27