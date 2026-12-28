// 阅读页 App 生命周期 → 阅读总时长 / 会话暂停恢复回归测试
// （2026-12-29 设备验证缺陷）
//
// 缺陷：应用从后台回到前台时系统依次发出「隐藏 → 未激活 → 已恢复」，
// 修复前阅读页把 inactive/hidden 也当作「进入后台」（保存进度 + 暂停
// 会话）：回到前台的过渡状态会用暂停时记下的计时起点再结算一次，把后台
// 停留时间计入累计阅读时长（实测前台 24s + 后台 72s + 前台 36s 被记成
// 约 132s，预期 60s）。
//
// 覆盖：
// 1. 按真实状态顺序（inactive → hidden → paused → 后台停留 → hidden →
//    inactive → resumed）驱动阅读页生命周期回调：阅读总时长只含前台时间，
//    会话在后台被暂停、恢复后开始新的一段；
// 2. inactive → resumed（中间没有 paused）：前台阅读时间连续计入、不丢失，
//    会话也没有被重新分段；
// 3. 桌面端最小化再恢复（inactive → hidden → 停留 → inactive → resumed）：
//    最小化时保存进度并暂停会话，停留时间不计入阅读时长，恢复后开始新的
//    一段会话；
// 4. 已暂停后再次触发保存进度（inactive → paused → 停留 → detached）：
//    不把后台停留时间算进阅读总时长。
//
// 通过 tester.binding.handleAppLifecycleStateChanged 改变应用状态，走
// ReaderScreen.didChangeAppLifecycleState 真实回调（非直接调用 Notifier），
// 以覆盖状态顺序本身引发的问题。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/screens/reader_screen.dart';

import '../mocks/mocks.dart';

typedef _Commit = ({
  String bookName,
  String bookAuthor,
  String bookUrl,
  int startTime,
  int endTime,
  int words,
});

const _book = Book(
  bookUrl: 'https://book.com/lifecycle-read-time',
  name: '生命周期时长书',
  author: '作者',
  origin: 'https://source-a.com',
  originName: '源A',
  durChapterIndex: 0,
);

const _chapters = [
  BookChapter(
    url: 'https://book.com/lifecycle-read-time/c1',
    title: '第一章',
    index: 0,
  ),
  BookChapter(
    url: 'https://book.com/lifecycle-read-time/c2',
    title: '第二章',
    index: 1,
  ),
];

void main() {
  late int fakeNowMs;
  late List<ReadRecord> puts;
  late List<_Commit> commits;
  late List<List<int>> progressWrites;

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(const ReadRecord());
  });

  setUp(() {
    // 阅读记录开关默认开启（getEnableReadRecord 缺省 true）
    SharedPreferences.setMockInitialValues({});
    fakeNowMs = 1000000;
    puts = <ReadRecord>[];
    commits = <_Commit>[];
    progressWrites = <List<int>>[];
  });

  MockRustApi stubApi() {
    final api = MockRustApi();
    when(() => api.getChapters(any())).thenAnswer((_) async => _chapters);
    when(
      () => api.getChapterContentFull(any(), any()),
    ).thenAnswer((i) async => '第一章正文');
    when(() => api.getChapterContent(any(), any())).thenAnswer((_) async => '');
    when(() => api.getBookSources()).thenAnswer((_) async => const []);
    when(() => api.getConfig(any())).thenAnswer((_) async => '');
    when(() => api.getBook(any())).thenAnswer((_) async => _book);
    when(
      () => api.getBookmarksByBook(any(), any()),
    ).thenAnswer((_) async => const <Bookmark>[]);
    when(
      () => api.updateReadingProgress(
        bookUrl: any(named: 'bookUrl'),
        chapterIndex: any(named: 'chapterIndex'),
        chapterPos: any(named: 'chapterPos'),
      ),
    ).thenAnswer((invocation) async {
      progressWrites.add([
        invocation.namedArguments[#chapterIndex] as int,
        invocation.namedArguments[#chapterPos] as int,
      ]);
    });
    when(
      () => api.getReadRecords(),
    ).thenAnswer((_) async => const <ReadRecord>[]);
    when(
      () => api.putReadRecord(any(), bookUrl: any(named: 'bookUrl')),
    ).thenAnswer((invocation) async {
      puts.add(invocation.positionalArguments[0] as ReadRecord);
      return true;
    });
    when(
      () => api.readRecordCommitSession(
        any(),
        any(),
        any(),
        any(),
        any(),
        any(),
      ),
    ).thenAnswer((invocation) async {
      final args = invocation.positionalArguments;
      commits.add((
        bookName: args[0] as String,
        bookAuthor: args[1] as String,
        bookUrl: args[2] as String,
        startTime: args[3] as int,
        endTime: args[4] as int,
        words: args[5] as int,
      ));
      return true;
    });
    return api;
  }

  /// 启动 App（按钮 push 真实 ReaderScreen）+ 注入假时钟 + 打开书
  Future<ReaderNotifier> pumpReader(
    WidgetTester tester,
    MockRustApi api,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<Route<dynamic>>(
                      builder: (_) => const ReaderScreen(),
                    ),
                  ),
                  child: const Text('进入阅读'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入阅读'));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    final notifier = container.read(readerNotifierProvider.notifier);
    notifier.debugReadTimeNowMs = () => fakeNowMs;
    notifier.debugSessionNowMs = () => fakeNowMs;
    await notifier.openBook(_book);
    await tester.pumpAndSettle();
    return notifier;
  }

  /// 空帧推进：刷新零时长任务与微任务链（不推进真实计时）
  Future<void> pumpMicrotasks(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.pump();
    }
  }

  /// 按系统口径改变应用生命周期状态（触发阅读页真实回调）
  Future<void> sendLifecycle(
    WidgetTester tester,
    AppLifecycleState state,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(state);
    await pumpMicrotasks(tester);
  }

  testWidgets('真实前后台状态顺序：后台停留不计入阅读总时长，会话暂停后恢复为新一段',
      (tester) async {
    final api = stubApi();
    final notifier = await pumpReader(tester, api);
    final start = fakeNowMs;

    // 前台阅读 24 秒
    fakeNowMs += 24 * 1000;
    notifier.updatePosition(1);
    await pumpMicrotasks(tester);

    // 进入后台：系统依次发出 未激活 → 隐藏 → 已暂停
    await sendLifecycle(tester, AppLifecycleState.inactive);
    await sendLifecycle(tester, AppLifecycleState.hidden);
    await sendLifecycle(tester, AppLifecycleState.paused);

    expect(commits, hasLength(1), reason: '进入后台时按暂停时刻提交前台会话段');
    expect(commits.single.bookName, _book.name);
    expect(commits.single.bookUrl, _book.bookUrl);
    expect(commits.single.startTime, start);
    expect(
      commits.single.endTime,
      start + 24 * 1000,
      reason: '第一段结束于进入后台的时刻',
    );
    expect(puts, hasLength(1));
    expect(
      puts.single.readTime,
      24 * 1000,
      reason: '暂停时只结算前台 24 秒',
    );

    // 后台停留 72 秒：会话保持暂停，不得有任何结算/提交
    fakeNowMs += 72 * 1000;
    await pumpMicrotasks(tester);
    expect(commits, hasLength(1), reason: '后台停留期间不得提交新的会话段');
    expect(puts, hasLength(1), reason: '后台停留期间不得结算阅读时长');

    // 回到前台：系统依次发出 隐藏 → 未激活 → 已恢复
    await sendLifecycle(tester, AppLifecycleState.hidden);
    await sendLifecycle(tester, AppLifecycleState.inactive);
    await sendLifecycle(tester, AppLifecycleState.resumed);
    await pumpMicrotasks(tester);
    expect(
      puts,
      hasLength(1),
      reason: '回到前台的过渡状态（hidden/inactive）不得再次结算累计时长',
    );

    // 回到前台继续阅读 36 秒后保存进度并退出提交
    fakeNowMs += 36 * 1000;
    notifier.updatePosition(2);
    await pumpMicrotasks(tester);
    await notifier.saveProgress();
    await pumpMicrotasks(tester);
    await notifier.commitReadSession();
    await pumpMicrotasks(tester);

    expect(puts, hasLength(2));
    expect(
      puts.last.readTime,
      60 * 1000,
      reason: '阅读总时长只含前台 24 秒 + 36 秒，后台停留 72 秒不得计入',
    );
    expect(commits, hasLength(2), reason: '恢复后开始新的一段会话');
    expect(
      commits.last.startTime,
      start + 24 * 1000 + 72 * 1000,
      reason: '第二段从恢复时刻开始（跳过后台停留）',
    );
    expect(
      commits.last.endTime,
      start + 24 * 1000 + 72 * 1000 + 36 * 1000,
      reason: '第二段只累计回到前台后的 36 秒',
    );
    final total =
        commits.fold<int>(0, (sum, c) => sum + (c.endTime - c.startTime));
    expect(total, 60 * 1000, reason: '两段会话合计等于前台阅读时间');

    // 清理：停止会话并取消自动提交定时器（避免测试结束残留周期定时器）
    await notifier.destroyReadSession();
    await pumpMicrotasks(tester);
  });

  testWidgets('仅 inactive → resumed（无 paused）：前台阅读时间连续计入，会话不重新分段',
      (tester) async {
    final api = stubApi();
    final notifier = await pumpReader(tester, api);
    final start = fakeNowMs;

    // 前台阅读 15 秒
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    await pumpMicrotasks(tester);
    final baselineWrites = progressWrites.length;

    // 仅失去焦点（如拉下通知栏），未真正进入后台
    await sendLifecycle(tester, AppLifecycleState.inactive);
    expect(
      progressWrites.length,
      baselineWrites,
      reason: 'inactive 不得触发保存进度',
    );
    expect(puts, isEmpty, reason: 'inactive 不得结算阅读时长');
    expect(commits, isEmpty, reason: 'inactive 不得暂停会话');

    // 直接回到前台：此前未暂停过，不得重置计时起点或重新分段
    await sendLifecycle(tester, AppLifecycleState.resumed);
    expect(puts, isEmpty, reason: '未暂停过时 resumed 不得触发结算');
    expect(commits, isEmpty, reason: '未暂停过时 resumed 不得开启新会话段');

    // 回到前台继续阅读 5 秒（合计 20 秒）后保存进度并提交会话
    fakeNowMs += 5 * 1000;
    notifier.updatePosition(2);
    await pumpMicrotasks(tester);
    await notifier.saveProgress();
    await pumpMicrotasks(tester);
    await notifier.commitReadSession();
    await pumpMicrotasks(tester);

    expect(puts, hasLength(1));
    expect(
      puts.single.readTime,
      20 * 1000,
      reason: '前台阅读的 15 秒 + 5 秒连续计入，inactive → resumed 不得丢失前 15 秒',
    );
    expect(commits, hasLength(1), reason: '未暂停过，会话保持连续不重新分段');
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 20 * 1000);
  });

  testWidgets('桌面端最小化再恢复（inactive → hidden → 停留 → inactive → resumed）：最小化暂停会话，停留不计入',
      (tester) async {
    final api = stubApi();
    final notifier = await pumpReader(tester, api);
    final start = fakeNowMs;

    // 前台阅读 24 秒
    fakeNowMs += 24 * 1000;
    notifier.updatePosition(1);
    await pumpMicrotasks(tester);
    final baselineWrites = progressWrites.length;

    // 桌面端最小化：inactive → hidden（不发 paused）
    await sendLifecycle(tester, AppLifecycleState.inactive);
    expect(progressWrites.length, baselineWrites, reason: 'inactive 不保存进度');

    await sendLifecycle(tester, AppLifecycleState.hidden);
    expect(
      progressWrites.length,
      baselineWrites + 1,
      reason: '非 paused 之后的 hidden（最小化）应保存进度',
    );
    expect(puts, hasLength(1));
    expect(puts.single.readTime, 24 * 1000, reason: '最小化时结算前台 24 秒');
    expect(commits, hasLength(1), reason: '最小化时暂停会话并提交前台段');
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 24 * 1000);

    // 最小化停留 72 秒：会话保持暂停，不得有任何结算/提交
    fakeNowMs += 72 * 1000;
    await pumpMicrotasks(tester);
    expect(commits, hasLength(1), reason: '最小化停留期间不得提交新的会话段');
    expect(puts, hasLength(1), reason: '最小化停留期间不得结算阅读时长');

    // 恢复窗口：inactive → resumed
    await sendLifecycle(tester, AppLifecycleState.inactive);
    expect(progressWrites.length, baselineWrites + 1, reason: '恢复途中的 inactive 不动作');
    await sendLifecycle(tester, AppLifecycleState.resumed);

    // 恢复后继续阅读 36 秒
    fakeNowMs += 36 * 1000;
    notifier.updatePosition(2);
    await pumpMicrotasks(tester);
    await notifier.saveProgress();
    await pumpMicrotasks(tester);
    await notifier.commitReadSession();
    await pumpMicrotasks(tester);

    expect(puts, hasLength(2));
    expect(
      puts.last.readTime,
      60 * 1000,
      reason: '阅读总时长只含前台 24 秒 + 36 秒，最小化停留 72 秒不得计入',
    );
    expect(commits, hasLength(2), reason: '恢复后开始新的一段会话');
    expect(
      commits.last.startTime,
      start + 24 * 1000 + 72 * 1000,
      reason: '第二段从恢复时刻开始（跳过最小化停留）',
    );
    expect(
      commits.last.endTime,
      start + 24 * 1000 + 72 * 1000 + 36 * 1000,
      reason: '第二段只累计恢复后的 36 秒',
    );
    final total =
        commits.fold<int>(0, (sum, c) => sum + (c.endTime - c.startTime));
    expect(total, 60 * 1000, reason: '两段会话合计等于前台阅读时间');

    // 清理：停止会话并取消自动提交定时器
    await notifier.destroyReadSession();
    await pumpMicrotasks(tester);
  });

  testWidgets('已暂停后再次触发保存进度（inactive → paused → 停留 → detached）：不把后台停留时间算进阅读总时长',
      (tester) async {
    final api = stubApi();
    final notifier = await pumpReader(tester, api);
    final start = fakeNowMs;

    // 前台阅读 24 秒
    fakeNowMs += 24 * 1000;
    notifier.updatePosition(1);
    await pumpMicrotasks(tester);

    // 进入后台：inactive → paused（暂停时结算前台 24 秒并提交会话段）
    await sendLifecycle(tester, AppLifecycleState.inactive);
    await sendLifecycle(tester, AppLifecycleState.paused);
    expect(puts, hasLength(1));
    expect(puts.single.readTime, 24 * 1000, reason: '暂停时只结算前台 24 秒');
    expect(commits, hasLength(1));
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 24 * 1000);

    // 模拟后台停留 72 秒后再收到 detached（已暂停状态下的再次保存进度）
    fakeNowMs += 72 * 1000;
    await pumpMicrotasks(tester);
    await sendLifecycle(tester, AppLifecycleState.detached);

    expect(
      puts,
      hasLength(1),
      reason: '已暂停后再次保存进度不得写入阅读记录（后台停留时间不得计入）',
    );
    expect(
      puts.single.readTime,
      24 * 1000,
      reason: '累计阅读总时长不包含后台停留的 72 秒',
    );
    expect(commits, hasLength(1), reason: '后台停留期间会话保持暂停，不产生新提交');

    // 清理：停止会话并取消自动提交定时器
    await notifier.destroyReadSession();
    await pumpMicrotasks(tester);
  });
}
