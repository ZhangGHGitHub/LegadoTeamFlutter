// [2.0.521 实机验收附带修复] 阅读器划线高亮「样式/笔记」面板生命周期行为保障
//
// 背景：_openHighlightDialog 旧写法在 showModalBottomSheet 返回后立即 dispose
// 颜色选择 ValueNotifier，且备注输入控制器从未释放——底部面板退场动画期间
// 子树仍挂载，窗口内重建即访问已释放对象（框架断言）并造成控制器泄漏
// （全库扫描补充发现，与添加网址/导入书单/高亮重命名对话框同源）。修复：
// 面板提取为自持 StatefulWidget（_HighlightStyleSheet），noteCtrl/selectedColor
// 在 State 内创建、dispose 中随子树卸载统一释放。
//
// 用例定位（如实说明）：本用例按实机时间线逐帧推进（同
// bookshelf_add_url_repro_test 口径），验证修复后行为的正确性——选色/备注/
// 保存语义不变、退场动画时间线内不出现框架断言。旧写法的失效窗口是否被
// 本用例推进节奏踩中取决于键盘收展等重建时机，故不声称本用例在修复前会
// 失败；其价值在于防止日后回归。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/screens/reader_config_panel.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';
import 'package:flutter_legado/src/widgets/reader/text_selection_panel.dart';

ReaderAdvancedConfig _config() {
  final config = SelectionMenuConfig.defaults();
  return ReaderAdvancedConfig()
    ..textSelectMenuConfig = config.encode()
    ..expandTextMenu = false
    ..showSelectMenuIcon = true;
}

ProviderContainer _container(ReaderState readerState, MockBookApi api) {
  final container = ProviderContainer(
    overrides: [
      bookApiProvider.overrideWithValue(api),
      readerNotifierProvider.overrideWith(
        () => _FixedReaderNotifier(readerState),
      ),
    ],
  );
  container.read(readerAdvConfigProvider.notifier).apply(_config());
  addTearDown(container.dispose);
  return container;
}

/// 固定阅读状态（高亮保存需要书籍/章节上下文；同 text_selection_menu_test）
class _FixedReaderNotifier extends ReaderNotifier {
  _FixedReaderNotifier(this._state);

  final ReaderState _state;

  @override
  ReaderState build() => _state;
}

final _testReaderState = ReaderState(
  currentBook: Book(
    bookUrl: 'https://src.com/book/1',
    name: '测试书',
    author: '作者A',
    origin: 'https://src.com',
  ),
  chapters: [
    BookChapter(
      url: 'u0',
      title: '第一章',
      index: 0,
      bookUrl: 'https://src.com/book/1',
    ),
  ],
  currentChapterIndex: 0,
  chapterContent: '选中文本',
);

Widget _panel(
  ProviderContainer container, {
  String text = '选中文本',
  int chapterPos = 0,
  int? chapterIndex,
  String? chapterTitle,
}) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(
    home: Scaffold(
      body: TextSelectionPanel(
        text: text,
        chapterPos: chapterPos,
        chapterIndex: chapterIndex,
        chapterTitle: chapterTitle,
      ),
    ),
  ),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('高亮面板：选色+备注保存语义不变，退场动画时间线无框架断言', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = MockBookApi();
    await tester.pumpWidget(
      _panel(
        _container(_testReaderState, api),
        chapterIndex: 5,
        chapterTitle: '第五章',
      ),
    );
    await tester.pump();

    // 展开高亮配色行 → 点第 2 个色块打开「样式/笔记」面板
    await tester.tap(find.byKey(const ValueKey('selection-panel-highlight')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byKey(const ValueKey('highlight-color-1')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      ),
      findsOneWidget,
      reason: '样式/笔记面板应已打开',
    );

    // 备注输入（真实操作：聚焦输入 → 保存；退场动画期间键盘收展驱动
    // viewInsets 重建，是旧代码「立即 dispose」的最大风险窗口）
    await tester.enterText(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      ),
      '我的备注',
    );
    await tester.pump();
    await tester.tap(find.text(AppStrings.saveHighlight));

    // 实机时间线逐帧推进：底部面板退场动画（~250ms）+ 保存流程叠加
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();

    // 保存语义与修复前一致：颜色=第 2 个高亮色、备注透传、章节快照正确
    final raw = await api.highlightListByBook(
      bookUrl: 'https://src.com/book/1',
    );
    final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    expect(list, hasLength(1));
    expect(list.single['note'], '我的备注');
    expect(list.single['chapterIndex'], 5);
    expect(list.single['chapterName'], '第五章');
    final expectedColor =
        '#${kHighlightColors[1].toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';
    expect(
      (jsonDecode(list.single['style'] as String)
          as Map<String, dynamic>)['color'],
      expectedColor,
    );

    // 面板已关闭：备注输入框不再在树上
    expect(find.byType(TextField), findsNothing);

    // 排空 SnackBar（「高亮与备注已添加」提示）定时器
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}