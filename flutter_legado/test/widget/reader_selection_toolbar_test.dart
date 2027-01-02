import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/widgets/reader/reader_text_content.dart';
import 'package:flutter_legado/src/widgets/reader/text_selection_panel.dart';
import 'package:flutter_legado/src/widgets/paragraph_layout_engine.dart';

/// 正文长按浮窗（用户裁决 A：对齐参考版浮窗）行为验证：
/// SelectionArea 包裹段落 → 长按出词选 → 自定义浮窗工具条出现
void main() {
  testWidgets('长按正文出现浮窗工具条（复制/分享/浏览器/朗读/书签/更多）',
      (tester) async {
    // [批1a] ReaderSelectionToolbar.show 读取共享 readerAdvConfigProvider
    //（selectVibrator 选词振动接线），外壳需 ProviderScope — 全栈工程师
    SharedPreferences.setMockInitialValues({});
    final pageInfo = PageInfo(
      paragraphs: [
        ParagraphInfo(
          lines: [
            LineInfo(
              words: ['长按测试段落第一行'],
              width: 120,
              height: 24,
              startIndex: 0,
              endIndex: 9,
            ),
          ],
          totalHeight: 24,
          startIndex: 0,
          endIndex: 9,
          chapterParagraphIndex: 1,
          isParagraphEnd: true,
        ),
      ],
      totalHeight: 24,
    );

    // 复现真实手势环境：阅读器 onTapUp 点触区 + PageView 包裹
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: GestureDetector(
              onTapUp: (_) {},
              child: PageView(
                children: [
                  SingleChildScrollView(
                    child: ReaderTextContent(
                      pageInfo: pageInfo,
                      fontSize: 16,
                      lineHeight: 1.5,
                      paragraphSpacing: 8,
                      textColor: Colors.white,
                      selectText: true,
                    ),
                  ),
                  const Scaffold(body: Center(child: Text('第2页'))),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 长按正文文本
    await tester.longPress(find.text('长按测试段落第一行'));
    await tester.pumpAndSettle();

    // 浮窗工具条出现（对齐参考版 QuickMenuView：项间无分隔线、右侧单按钮）
    expect(find.byType(ReaderSelectionToolbar), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('分享'), findsOneWidget);
    // [批②-3] 旧「更多(…)」文案按钮已移除：右侧改为 ⋮ / 齿轮单按钮
    expect(find.text('更多'), findsNothing);
    expect(
      find.byKey(const ValueKey('selection-menu-right')),
      findsOneWidget,
      reason: '右侧为单个按钮（无折叠项时为齿轮）',
    );
  });
}
