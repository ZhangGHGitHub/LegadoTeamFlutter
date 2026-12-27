import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';

/// [书架多选对齐参考版 | 2026-12-27] 顶栏「下载」真实行为回归测试
/// （对齐参考版 BookshelfScreen.kt 624-634 BatchDownloadConfirmDialog +
/// BookshelfViewModel.downloadBooks 1077-1094 + BatchCacheDownloadUseCase）：
/// - 确认框：标题「提醒」（draw）、内容「是否确认开始缓存？」
///   （sure_cache_book）；
/// - 确认后对「可见 ∩ 已选」逐本入队：跳过本地书与音频书，
///   start=durChapterIndex、end=totalChapterNum-1；
/// - 成功提示「已加入缓存队列: N 本」（参考版硬编码文案）、N=0 →
///   「暂无任务」（no_download）；不退出选择模式、不清空选中。
///
/// [测试隔离] 与 bookshelf_batch_mode_test.dart 同因（MockBookApi 经
/// rootBundle 惰性加载样例资产，fake-async 域内仅首个用例可靠完成），
/// 本文件只保留一个用例。
void main() {
  testWidgets('批量下载：确认框 → 逐本入队（跳本地/音频）并提示入队数',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _CapturingMockBookApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(home: BookshelfScreen()),
      ),
    );
    final context = tester.element(find.byType(BookshelfScreen));
    final container = ProviderScope.containerOf(context);
    addTearDown(container.dispose);
    // Notifier build() 的微任务 + 异步加载：连续 pump 落定
    await tester.pump();
    await tester.pump();
    await tester.pump();

    final notifier = container.read(bookshelfNotifierProvider.notifier);
    // 进入选择模式并全选（样例 10 本：01/02/03/05/08/09/10 可入队，
    // 04 音频书跳过，06/07 本地书跳过 → 预期 7 本入队）
    notifier.toggleBatchMode();
    await tester.pumpAndSettle();
    notifier.selectAll();
    await tester.pumpAndSettle();
    expect(
      find.text('已选10本 · 共10本'),
      findsOneWidget,
      reason: '全选后摘要卡计数',
    );

    // 顶栏「下载」（参考版图标 Icons.Default.Download，tooltip=下载）→
    // 确认框（提醒 / 是否确认开始缓存？）
    final downloadButton = find.byIcon(Icons.download);
    await tester.tap(downloadButton);
    await tester.pumpAndSettle();
    expect(find.text('提醒'), findsOneWidget, reason: '确认框标题=参考版 draw');
    expect(find.text('是否确认开始缓存？'), findsOneWidget,
        reason: '确认框内容=参考版 sure_cache_book');

    // 取消分支不产生任何入队调用
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(api.cacheCalls, isEmpty, reason: '取消后不应发起缓存');

    // 再次打开并确认
    await tester.tap(downloadButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    // 逐本入队：7 本可缓存书，start=durChapterIndex、end=totalChapterNum-1
    expect(api.cacheCalls.length, 7, reason: '本地书(06/07)与音频书(04)应被跳过');
    expect(api.cacheCalls, contains(('mock://book/1', 4, 99)),
        reason: '01：dur=4、total=100 → (4, 99)');
    expect(api.cacheCalls, contains(('mock://book/2', 9, 9)),
        reason: '02：dur=9、total=10 → (9, 9)');
    expect(
      api.cacheCalls.where((c) => c.$1.startsWith('file:///')),
      isEmpty,
      reason: '本地书不得入队',
    );
    expect(
      api.cacheCalls.map((c) => c.$1).contains('mock://book/4'),
      isFalse,
      reason: '音频书应被跳过（skipAudioBooks=true）',
    );

    // 成功提示（参考版 downloadBooks 硬编码文案「已加入缓存队列: N 本」）
    expect(find.text('已加入缓存队列: 7 本'), findsOneWidget);
    // 下载后不退出选择模式、不清空选中（对齐参考版 downloadBooks）
    expect(find.text('已选10本 · 共10本'), findsOneWidget);
    expect(find.byTooltip('取消选择'), findsOneWidget,
        reason: '编辑态顶栏退出钮仍在（未退出选择模式）');
  });
}

/// 捕获 cacheDownloadStart 入参的 Mock 子类（其余行为沿用 MockBookApi）
class _CapturingMockBookApi extends MockBookApi {
  final List<(String, int, int)> cacheCalls = [];

  @override
  Future<int> cacheDownloadStart(
    String bookUrl,
    int startChapter,
    int endChapter,
  ) async {
    cacheCalls.add((bookUrl, startChapter, endChapter));
    return super.cacheDownloadStart(bookUrl, startChapter, endChapter);
  }
}