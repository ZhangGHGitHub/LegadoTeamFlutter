// 阅读器阅读会话埋点测试（T2 第一批项 4，契约 §2.12 readRecordCommitSession）
//
// 覆盖：
// 1. 阅读满 10 秒才提交（不足 10 秒丢弃/不写库）；
// 2. 每 120 秒自动提交（虚拟时钟驱动，无真实延时）；
// 3. 切换书籍时提交上一本书的会话；
// 4. 退出阅读（commitReadSession）时提交；
// 5. 会话字数取章节真实字数（章节正文 UTF-16 长度），不是章节序号/格式化字数；
// 6. 审查修复：提交串行化（在途退出/切书/翻页不丢尾段）、销毁、开关检查、
//    加载期字数归属、暂停/恢复。

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';

import '../mocks/mocks.dart';

typedef _Commit = ({
  String bookName,
  String bookAuthor,
  String bookUrl,
  int startTime,
  int endTime,
  int words,
});

void main() {
  late MockRustApi mockApi;
  late ProviderContainer container;
  late List<_Commit> commits;
  late Future<bool> Function(_Commit commit) onCommit;
  late int fakeNowMs;

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(const ReadRecord());
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockApi = MockRustApi();
    commits = <_Commit>[];
    fakeNowMs = 1_000_000;
    onCommit = (commit) async {
      commits.add(commit);
      return true;
    };
    container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(mockApi)],
    );
    addTearDown(container.dispose);

    when(() => mockApi.getReadRecords()).thenAnswer((_) async => const []);
    when(
      () => mockApi.putReadRecord(any(), bookUrl: any(named: 'bookUrl')),
    ).thenAnswer((_) async => true);
    when(
      () => mockApi.updateReadingProgress(
        bookUrl: any(named: 'bookUrl'),
        chapterIndex: any(named: 'chapterIndex'),
        chapterPos: any(named: 'chapterPos'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => mockApi.readRecordCommitSession(
        any(),
        any(),
        any(),
        any(),
        any(),
        any(),
      ),
    ).thenAnswer((invocation) {
      final args = invocation.positionalArguments;
      return onCommit((
        bookName: args[0] as String,
        bookAuthor: args[1] as String,
        bookUrl: args[2] as String,
        startTime: args[3] as int,
        endTime: args[4] as int,
        words: args[5] as int,
      ));
    });
  });

  Future<void> pumpInit() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> flushAsync() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  ReaderNotifier readNotifier() =>
      container.read(readerNotifierProvider.notifier);

  const bookA = Book(
    bookUrl: 'https://book.example/a',
    name: '会话测试书A',
    author: '作者甲',
    origin: 'https://source.example',
    durChapterIndex: 0,
  );

  const bookB = Book(
    bookUrl: 'https://book.example/b',
    name: '会话测试书B',
    author: '作者乙',
    origin: 'https://source.example',
    durChapterIndex: 0,
  );

  /// 目录（wordCount 为格式化字符串，会话应改用正文真实长度）
  const chapters = [
    BookChapter(title: '第一章', index: 0, wordCount: '999字'),
    BookChapter(title: '第二章', index: 1, wordCount: '888字'),
  ];

  void stubOpenBook({Map<int, String>? contents}) {
    when(() => mockApi.getChapters(any())).thenAnswer((_) async => chapters);
    when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((
      invocation,
    ) async {
      final index = invocation.positionalArguments[1] as int;
      return contents?[index] ?? '第一章正文';
    });
  }

  ReaderNotifier newNotifier() {
    final notifier = readNotifier();
    notifier.debugSessionNowMs = () => fakeNowMs;
    return notifier;
  }

  /// 挂起式提交接口：记录调用并按 gate 逐个放行，用于制造「提交进行中」
  List<Completer<bool>> stubHangingCommit() {
    final gates = <Completer<bool>>[];
    onCommit = (commit) {
      commits.add(commit);
      final gate = Completer<bool>();
      gates.add(gate);
      return gate.future;
    };
    return gates;
  }

  /// 驱动 fakeAsync 中的零时长任务与微任务链
  void pumpFake(FakeAsync async) {
    async.flushMicrotasks();
    async.elapse(Duration.zero);
    async.flushMicrotasks();
    async.elapse(Duration.zero);
    async.flushMicrotasks();
  }

  test('阅读满 10 秒才记录：不足 10 秒提交被丢弃', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);

    fakeNowMs += 9999;
    await notifier.commitReadSession();
    expect(commits, isEmpty, reason: '不足 10 秒不得写入会话');

    // 停止后重新打开（新会话）：满 10 秒才提交
    await notifier.openBook(bookA);
    final start = fakeNowMs;
    fakeNowMs += 10 * 1000;
    await notifier.commitReadSession();
    expect(commits, hasLength(1));
    expect(commits.single.bookName, bookA.name);
    expect(commits.single.bookAuthor, bookA.author);
    expect(commits.single.bookUrl, bookA.bookUrl);
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 10 * 1000);
    expect(
      commits.single.words,
      '第一章正文'.length,
      reason: '字数取章节正文真实长度（UTF-16）',
    );
  });

  test('每 120 秒自动提交一次会话（虚拟时钟驱动，无真实延时）', () {
    fakeAsync((async) {
      stubOpenBook();
      final notifier = newNotifier();
      notifier.attachReadSessionPage();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      final start = fakeNowMs;

      // 自动提交时也会先延长结束时间到当前时刻
      fakeNowMs += 11 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);

      // 虚拟时钟推进 120 秒触发一次自动提交
      async.elapse(const Duration(seconds: 120));
      pumpFake(async);
      expect(commits, hasLength(1), reason: '定时器触发一次自动提交');
      expect(commits.single.startTime, start);
      expect(commits.single.endTime, start + 11 * 1000);
      expect(commits.single.words, '第一章正文'.length);

      // 自动提交后新会话从上次结束时刻开始
      fakeNowMs += 5 * 1000;
      notifier.updatePosition(2);
      pumpFake(async);
      unawaited(notifier.commitReadSession());
      pumpFake(async);
      // 5 秒不足 10 秒：不会重复提交，且会话被丢弃
      expect(commits, hasLength(1));
    });
  });

  test('未挂载阅读页时不启动自动提交定时器', () {
    fakeAsync((async) {
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      expect(async.periodicTimerCount, 0, reason: '未挂载阅读页不得创建周期定时器');
      async.elapse(const Duration(seconds: 240));
      pumpFake(async);
      expect(commits, isEmpty, reason: '未挂载阅读页时不应自动提交');
      unawaited(notifier.destroyReadSession());
      pumpFake(async);
      expect(async.periodicTimerCount, 0);
    });
  });

  test('切换书籍时提交上一本书的会话', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    final start = fakeNowMs;
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);

    await notifier.openBook(bookB);
    expect(commits, hasLength(1), reason: '切书应提交上一本书的会话');
    expect(commits.single.bookName, bookA.name);
    expect(commits.single.bookUrl, bookA.bookUrl);
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 15 * 1000);
  });

  test('退出阅读时提交当前会话（仅提交一次）', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    final start = fakeNowMs;
    fakeNowMs += 12 * 1000;

    await notifier.commitReadSession();
    await notifier.commitReadSession();
    expect(commits, hasLength(1), reason: '退出提交后会话清空，重复提交无副作用');
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 12 * 1000);
    expect(commits.single.words, '第一章正文'.length);
  });

  test('会话字数累计章节真实字数（翻章按正文长度累加，同章不重复）', () async {
    stubOpenBook(contents: {0: 'abcd', 1: '123456'});
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    final start = fakeNowMs;

    // 同章内多次进度更新不重复计字
    fakeNowMs += 2000;
    notifier.updatePosition(1);
    notifier.updatePosition(2);
    fakeNowMs += 3000;
    await notifier.nextChapter(); // 第二章正文 6 字
    fakeNowMs += 6000;
    await notifier.commitReadSession();

    expect(commits, hasLength(1));
    expect(commits.single.startTime, start);
    expect(
      commits.single.words,
      4 + 6,
      reason: '字数应为两章正文真实字数之和（非章节序号、非格式化 wordCount）',
    );
    expect(commits.single.endTime - commits.single.startTime, 11 * 1000);
  });

  // ─── 审查修复（2026-12-29）─────────────────────────────────────

  test('提交进行中退出：串行补提交尾段后停止会话并取消定时器', () {
    fakeAsync((async) {
      final gates = stubHangingCommit();
      stubOpenBook();
      final notifier = newNotifier();
      notifier.attachReadSessionPage();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      final start = fakeNowMs;

      fakeNowMs += 11 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      // 自动提交进入在途（挂起）
      async.elapse(const Duration(seconds: 120));
      async.flushMicrotasks();
      expect(commits, hasLength(1));
      expect(gates, hasLength(1));

      // 提交在途期间继续阅读并销毁会话（退出阅读页）
      fakeNowMs += 12 * 1000;
      notifier.updatePosition(2);
      var exitDone = false;
      unawaited(notifier.destroyReadSession().then((_) => exitDone = true));
      pumpFake(async);
      expect(commits, hasLength(1), reason: '退出请求排队等待当前提交完成');

      gates[0].complete(true);
      pumpFake(async);
      expect(commits, hasLength(2), reason: '当前提交完成后应补提交剩余尾段');
      expect(commits[1].startTime, start + 11 * 1000);
      expect(commits[1].endTime, start + 23 * 1000);
      expect(commits[1].words, 0);
      expect(gates, hasLength(2));

      gates[1].complete(true);
      pumpFake(async);
      expect(exitDone, isTrue, reason: '销毁在尾段提交完成后结束');

      // 定时器已取消：继续推进虚拟时钟不再触发提交
      async.elapse(const Duration(seconds: 600));
      pumpFake(async);
      expect(commits, hasLength(2), reason: '销毁后不得再有任何定时提交');
    });
  });

  test('提交进行中切换书籍：等待尾段提交并停止旧会话后再开启新书会话', () {
    fakeAsync((async) {
      final gates = stubHangingCommit();
      stubOpenBook(contents: {0: '第一章正文', 1: '第二章正文'});
      final notifier = newNotifier();
      notifier.attachReadSessionPage();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      final start = fakeNowMs;

      fakeNowMs += 11 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      async.elapse(const Duration(seconds: 120));
      async.flushMicrotasks();
      expect(commits, hasLength(1));

      // 提交在途期间继续阅读并切换到另一本书
      fakeNowMs += 12 * 1000;
      notifier.updatePosition(2);
      unawaited(notifier.openBook(bookB));
      pumpFake(async);
      expect(commits, hasLength(1), reason: '切书请求排队等待当前提交完成');

      gates[0].complete(true);
      pumpFake(async);
      expect(commits, hasLength(2), reason: '应补提交旧书尾段');
      expect(commits[1].bookName, bookA.name);
      expect(commits[1].startTime, start + 11 * 1000);
      expect(commits[1].endTime, start + 23 * 1000);

      gates[1].complete(true);
      pumpFake(async);
      // 旧会话已停止，新书会话在切换完成后开始
      final newBookStart = fakeNowMs;
      fakeNowMs += 11 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      unawaited(notifier.commitReadSession());
      pumpFake(async);
      expect(commits, hasLength(3));
      expect(commits[2].bookName, bookB.name);
      expect(commits[2].startTime, newBookStart);
      expect(commits[2].endTime, newBookStart + 11 * 1000);
      expect(commits[2].words, '第一章正文'.length);
      gates[2].complete(true);
      pumpFake(async);
    });
  });

  test('提交进行中翻页并加载新章节：自动提交减去已提交字数，尾段不丢', () {
    fakeAsync((async) {
      final gates = stubHangingCommit();
      stubOpenBook(contents: {0: 'abcd', 1: '123456'});
      final notifier = newNotifier();
      notifier.attachReadSessionPage();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      final start = fakeNowMs;

      fakeNowMs += 11 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      async.elapse(const Duration(seconds: 120));
      async.flushMicrotasks();
      expect(commits, hasLength(1));
      expect(commits[0].words, 4);

      // 提交在途期间翻页并加载下一章（新增 6 字、结束时间推进）
      fakeNowMs += 1000;
      notifier.updatePosition(2);
      fakeNowMs += 1000;
      unawaited(notifier.nextChapter());
      pumpFake(async);
      expect(commits, hasLength(1), reason: '在途期间不得并发发起新提交');

      gates[0].complete(true);
      pumpFake(async);
      // 自动提交完成后不得清零在途期间新增的字数与结束时间
      fakeNowMs += 12 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      unawaited(notifier.commitReadSession());
      pumpFake(async);
      expect(commits, hasLength(2), reason: '尾段应在当前提交完成后补提交');
      expect(commits[1].startTime, start + 11 * 1000);
      expect(commits[1].endTime, start + 25 * 1000);
      expect(commits[1].words, 6, reason: '只保留未提交的新章节字数');
      gates[1].complete(true);
      pumpFake(async);
      // 收起残留定时器（会话已停止，不应再触发）
      async.elapse(const Duration(seconds: 600));
      pumpFake(async);
      expect(commits, hasLength(2));
    });
  });

  test('阅读中关闭全局开关后退出提交不写入', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);

    SharedPreferences.setMockInitialValues({'enableReadRecord': false});
    await pumpInit();
    fakeNowMs += 15 * 1000;
    await notifier.commitReadSession();
    expect(commits, isEmpty, reason: '提交前读到全局开关关闭时不得写入');
  });

  test('阅读中关闭全局开关后延长会话会停止会话，重新开启也不再补写', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    await pumpInit();

    SharedPreferences.setMockInitialValues({'enableReadRecord': false});
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(2);
    await pumpInit();
    // 重新开启后提交：原会话已因开关关闭被停止，不得写入
    SharedPreferences.setMockInitialValues({});
    await pumpInit();
    fakeNowMs += 15 * 1000;
    await notifier.commitReadSession();
    expect(commits, isEmpty, reason: '开关关闭期间会话已停止，不得补记');
  });

  test('切换章节加载过程中保存进度：字数不记到新章节名下', () async {
    final chapter1Gate = Completer<String>();
    when(() => mockApi.getChapters(any())).thenAnswer((_) async => chapters);
    when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((
      invocation,
    ) {
      final index = invocation.positionalArguments[1] as int;
      return index == 0
          ? Future<String>.value('abcd')
          : chapter1Gate.future;
    });
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    final start = fakeNowMs;
    expect(container.read(readerNotifierProvider).currentChapterIndex, 0);

    fakeNowMs += 2 * 1000;
    final nextFuture = notifier.nextChapter();
    await flushAsync();
    // 已切到第二章序号，但正文仍停留在第一章（加载中）
    expect(container.read(readerNotifierProvider).currentChapterIndex, 1);
    expect(container.read(readerNotifierProvider).chapterContent, 'abcd');

    // 加载过程中保存进度：只延长结束时间，不把第一章字数记到第二章
    fakeNowMs += 5 * 1000;
    await notifier.saveProgress();

    chapter1Gate.complete('123456');
    await nextFuture;
    await flushAsync();

    fakeNowMs += 10 * 1000;
    await notifier.commitReadSession();
    expect(commits, hasLength(1));
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 17 * 1000);
    expect(
      commits.single.words,
      4 + 6,
      reason: '加载期间不记旧正文字数，加载完成后按新章节真实字数累计',
    );
  });

  test('应用暂停时提交当前段、恢复后新开会话，后台时间不计入', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    final start = fakeNowMs;
    fakeNowMs += 20 * 1000;
    notifier.updatePosition(1);

    await notifier.pauseReadSession();
    expect(commits, hasLength(1), reason: '暂停时提交暂停前的会话段');
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 20 * 1000);

    // 后台停留 60 秒：不得计入阅读时长
    fakeNowMs += 60 * 1000;
    await notifier.resumeReadSession();
    final resumeAt = fakeNowMs;
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(2);
    await notifier.commitReadSession();

    expect(commits, hasLength(2));
    expect(commits[1].startTime, resumeAt, reason: '恢复后重新开始新会话');
    expect(commits[1].endTime, resumeAt + 15 * 1000);
    expect(
      commits[1].endTime - commits[1].startTime,
      15 * 1000,
      reason: '后台停留时间不计入阅读时长',
    );
  });

  test('暂停恢复后继续读同一章：两段会话字数之和等于该章字数（不重复计字）', () async {
    stubOpenBook(contents: {0: 'abcdabcd'});
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);

    await notifier.pauseReadSession();
    expect(commits, hasLength(1));
    expect(commits.single.words, 8, reason: '第一段已累计该章字数');

    // 切到后台停留 60 秒（未超过 20 分钟）后回到前台继续读同一章
    fakeNowMs += 60 * 1000;
    await notifier.resumeReadSession();
    final resumeAt = fakeNowMs;
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(2);
    await notifier.commitReadSession();

    expect(commits, hasLength(2));
    expect(commits[1].startTime, resumeAt);
    expect(commits[1].words, 0, reason: '同一章已计过字数，恢复后不重复累计');
    expect(
      commits[0].words + commits[1].words,
      8,
      reason: '两段会话字数之和应等于该章字数（不是两倍）',
    );
  });

  test('暂停超过 20 分钟恢复：第二段会话重新计算同一章字数', () async {
    stubOpenBook(contents: {0: 'abcdabcd'});
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);

    await notifier.pauseReadSession();
    expect(commits, hasLength(1));
    expect(commits.single.words, 8);

    // 切到后台超过 20 分钟：视为两次独立阅读，重新计字
    fakeNowMs += 20 * 60 * 1000 + 1;
    await notifier.resumeReadSession();
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(2);
    await notifier.commitReadSession();

    expect(commits, hasLength(2));
    expect(
      commits[1].words,
      8,
      reason: '距上一次阅读活动超过 20 分钟，恢复后重新计算这一章的字数',
    );
  });

  test('暂停前读第一章、恢复后读第二章：两段会话字数各自正确', () async {
    stubOpenBook(contents: {0: 'abcd', 1: '123456'});
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);

    await notifier.pauseReadSession();
    expect(commits, hasLength(1));
    expect(commits.single.words, 4, reason: '第一段只计第一章字数');

    fakeNowMs += 60 * 1000;
    await notifier.resumeReadSession();
    fakeNowMs += 12 * 1000;
    await notifier.nextChapter();
    await notifier.commitReadSession();

    expect(commits, hasLength(2));
    expect(commits[1].words, 6, reason: '第二段只计恢复后阅读的第二章字数');
  });

  test('回到前台重置原有累计阅读时长计时起点：后台时间不计入 readRecord', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    notifier.debugReadTimeNowMs = () => fakeNowMs;
    await notifier.openBook(bookA);
    final start = fakeNowMs;

    // 前台阅读 20 秒后保存进度（结算到暂停时刻）
    fakeNowMs += 20 * 1000;
    notifier.updatePosition(1);
    await notifier.saveProgress();
    await notifier.pauseReadSession();

    // 后台停留 60 秒
    fakeNowMs += 60 * 1000;
    await notifier.resumeReadSession();

    // 回到前台阅读 10 秒后保存进度
    fakeNowMs += 10 * 1000;
    notifier.updatePosition(2);
    await notifier.saveProgress();

    final puts = verify(
      () => mockApi.putReadRecord(
        captureAny(),
        bookUrl: any(named: 'bookUrl'),
      ),
    ).captured.cast<ReadRecord>();
    expect(puts, hasLength(2));
    expect(
      puts.last.readTime,
      30 * 1000,
      reason: '原有累计阅读时长只含前台 20 秒 + 10 秒，后台 60 秒不得计入',
    );
    expect(start, 1_000_000);
  });

  test('打开书籍等待阅读记录期间暂停并恢复：原有累计时长基数不丢失', () {
    fakeAsync((async) {
      final recordsGate = Completer<List<ReadRecord>>();
      when(() => mockApi.getReadRecords())
          .thenAnswer((_) => recordsGate.future);
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      // 前台阅读 20 秒，此时打开书籍流程仍挂在读取阅读记录
      fakeNowMs += 20 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      unawaited(notifier.pauseReadSession());
      pumpFake(async);

      // 后台停留 60 秒后回到前台
      fakeNowMs += 60 * 1000;
      unawaited(notifier.resumeReadSession());
      pumpFake(async);
      pumpFake(async);

      // 阅读记录返回：本书原有累计阅读时长 100000ms
      recordsGate.complete(const [
        ReadRecord(bookName: '会话测试书A', author: '作者甲', readTime: 100000),
      ]);
      pumpFake(async);
      pumpFake(async);

      // 回到前台继续阅读 15 秒后保存进度
      fakeNowMs += 15 * 1000;
      notifier.updatePosition(2);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      pumpFake(async);

      final puts = verify(
        () => mockApi.putReadRecord(
          captureAny(),
          bookUrl: any(named: 'bookUrl'),
        ),
      ).captured.cast<ReadRecord>();
      expect(puts, hasLength(1));
      expect(
        puts.single.readTime,
        100000 + 15 * 1000,
        reason: '累计时长应为本书原有累计时长加上回到前台后的阅读时长',
      );
    });
  });

  test('暂停时的累计时长计算等待开关期间恢复：前台时长仍计入、后台不计', () {
    fakeAsync((async) {
      final enableGate = Completer<bool>();
      final upReadTimeWaiting = Completer<void>();
      final puts = <ReadRecord>[];
      when(() => mockApi.putReadRecord(
            any(),
            bookUrl: any(named: 'bookUrl'),
          )).thenAnswer((invocation) async {
        puts.add(invocation.positionalArguments[0] as ReadRecord);
        return true;
      });
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      notifier.debugUpReadTimeEnableReadRecord = () {
        if (!upReadTimeWaiting.isCompleted) {
          upReadTimeWaiting.complete();
        }
        return enableGate.future;
      };
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      // 前台阅读 20 秒
      fakeNowMs += 20 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);

      // 切后台：保存进度（_upReadTime 挂在读取开关），随后暂停提交会话
      unawaited(notifier.saveProgress());
      pumpFake(async);
      expect(upReadTimeWaiting.isCompleted, isTrue, reason: '_upReadTime 应已挂在读取开关');
      unawaited(notifier.pauseReadSession());
      pumpFake(async);

      // 后台停留 60 秒后回到前台（恢复流程会重置计时起点）
      fakeNowMs += 60 * 1000;
      unawaited(notifier.resumeReadSession());
      pumpFake(async);
      pumpFake(async);

      // 开关读取完成：暂停时的计算应按暂停时刻结算前后台 20 秒
      enableGate.complete(true);
      pumpFake(async);
      pumpFake(async);

      expect(puts, hasLength(1));
      expect(
        puts.single.readTime,
        20 * 1000,
        reason: '等待期间恢复已重置起点，但暂停时的前台 20 秒仍应计入',
      );

      // 回到前台再阅读 10 秒后保存进度：累计只加 10 秒，不含后台 60 秒
      fakeNowMs += 10 * 1000;
      notifier.updatePosition(2);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      pumpFake(async);

      expect(puts, hasLength(2));
      expect(
        puts.last.readTime,
        30 * 1000,
        reason: '前台 20 秒 + 10 秒均计入，后台 60 秒不计入',
      );
    });
  });

  test('读取阅读记录挂起期间保存进度和暂停：不写入；恢复后按读取到的基数写入', () {
    fakeAsync((async) {
      final recordsGate = Completer<List<ReadRecord>>();
      when(() => mockApi.getReadRecords())
          .thenAnswer((_) => recordsGate.future);
      final puts = <ReadRecord>[];
      when(() => mockApi.putReadRecord(
            any(),
            bookUrl: any(named: 'bookUrl'),
          )).thenAnswer((invocation) async {
        puts.add(invocation.positionalArguments[0] as ReadRecord);
        return true;
      });
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      // 前台阅读 20 秒，打开书籍流程仍挂在读取阅读记录
      fakeNowMs += 20 * 1000;
      notifier.updatePosition(1);
      // 切后台：先保存进度，再暂停（模拟真实生命周期处理）
      unawaited(notifier.saveProgress());
      unawaited(notifier.pauseReadSession());
      pumpFake(async);
      pumpFake(async);
      expect(
        puts,
        isEmpty,
        reason: '累计时长基数未读取完成时不得写入阅读记录（避免用 0 覆盖历史）',
      );

      // 后台停留 60 秒后回到前台；恢复流程等待打开书籍流程完成
      fakeNowMs += 60 * 1000;
      unawaited(notifier.resumeReadSession());
      pumpFake(async);
      pumpFake(async);

      // 阅读记录返回：本书原有累计阅读时长 100000ms
      recordsGate.complete(const [
        ReadRecord(bookName: '会话测试书A', author: '作者甲', readTime: 100000),
      ]);
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      // 恢复会话后继续阅读 15 秒并保存进度
      fakeNowMs += 15 * 1000;
      notifier.updatePosition(2);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      pumpFake(async);

      expect(puts, hasLength(1));
      expect(
        puts.single.readTime,
        100000 + 15 * 1000,
        reason: '恢复后写入值应为原有累计 100000 + 前台阅读 15000',
      );
    });
  });

  test('读取阅读记录失败：保存进度不写入阅读记录', () {
    fakeAsync((async) {
      when(() => mockApi.getReadRecords()).thenAnswer((_) async {
        throw Exception('读取失败');
      });
      final puts = <ReadRecord>[];
      when(() => mockApi.putReadRecord(
            any(),
            bookUrl: any(named: 'bookUrl'),
          )).thenAnswer((invocation) async {
        puts.add(invocation.positionalArguments[0] as ReadRecord);
        return true;
      });
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      pumpFake(async);

      expect(
        puts,
        isEmpty,
        reason: '累计时长基数读取失败时不得写入阅读记录（避免用 0 覆盖历史）',
      );
    });
  });

  test('保存进度等待期间恢复：暂停前的前台时长仍计入、后台不计', () {
    fakeAsync((async) {
      final progressGate = Completer<void>();
      final puts = <ReadRecord>[];
      when(() => mockApi.putReadRecord(
            any(),
            bookUrl: any(named: 'bookUrl'),
          )).thenAnswer((invocation) async {
        puts.add(invocation.positionalArguments[0] as ReadRecord);
        return true;
      });
      stubOpenBook();
      // 挂起保存进度的第一个异步等待（updateReadingProgress）
      when(() => mockApi.updateReadingProgress(
            bookUrl: any(named: 'bookUrl'),
            chapterIndex: any(named: 'chapterIndex'),
            chapterPos: any(named: 'chapterPos'),
          )).thenAnswer((_) => progressGate.future);
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      // 前台阅读 20 秒
      fakeNowMs += 20 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);

      // 切后台：保存进度挂起，随后暂停
      unawaited(notifier.saveProgress());
      pumpFake(async);
      unawaited(notifier.pauseReadSession());
      pumpFake(async);

      // 后台停留 60 秒后回到前台（恢复流程会重置计时起点）
      fakeNowMs += 60 * 1000;
      unawaited(notifier.resumeReadSession());
      pumpFake(async);
      pumpFake(async);

      // 放行保存进度：暂停前的前台 20 秒仍应写入，后台 60 秒不计入
      progressGate.complete();
      pumpFake(async);
      pumpFake(async);

      expect(puts, hasLength(1));
      expect(
        puts.single.readTime,
        20 * 1000,
        reason: '暂停前的前台 20 秒仍应计入，后台 60 秒不得计入',
      );
    });
  });

  test('累计时长计算串行化：开关挂起期间连续保存两次不重复计时', () {
    fakeAsync((async) {
      final enableGate = Completer<bool>();
      final upReadTimeWaiting = Completer<void>();
      final puts = <ReadRecord>[];
      when(() => mockApi.putReadRecord(
            any(),
            bookUrl: any(named: 'bookUrl'),
          )).thenAnswer((invocation) async {
        puts.add(invocation.positionalArguments[0] as ReadRecord);
        return true;
      });
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      notifier.debugUpReadTimeEnableReadRecord = () {
        if (!upReadTimeWaiting.isCompleted) {
          upReadTimeWaiting.complete();
        }
        return enableGate.future;
      };
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      // 前台阅读 20 秒后连续调用两次保存进度
      fakeNowMs += 20 * 1000;
      notifier.updatePosition(1);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      expect(upReadTimeWaiting.isCompleted, isTrue, reason: '_upReadTime 应已挂在读取开关');
      unawaited(notifier.saveProgress());
      pumpFake(async);

      // 放行开关读取：串行计算只累计一次前台 20 秒
      enableGate.complete(true);
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      expect(puts, hasLength(1), reason: '两次保存进度只应写入一次');
      expect(
        puts.single.readTime,
        20 * 1000,
        reason: '连续两次保存进度不得对同一段 20 秒重复累加',
      );
    });
  });

  test('保存进度乱序完成：已结算时段不重复计时', () {
    fakeAsync((async) {
      final progressGates = <Completer<void>>[];
      final puts = <ReadRecord>[];
      when(() => mockApi.putReadRecord(
            any(),
            bookUrl: any(named: 'bookUrl'),
          )).thenAnswer((invocation) async {
        puts.add(invocation.positionalArguments[0] as ReadRecord);
        return true;
      });
      stubOpenBook();
      when(() => mockApi.updateReadingProgress(
            bookUrl: any(named: 'bookUrl'),
            chapterIndex: any(named: 'chapterIndex'),
            chapterPos: any(named: 'chapterPos'),
          )).thenAnswer((_) {
        final gate = Completer<void>();
        progressGates.add(gate);
        return gate.future;
      });
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      // 第一次保存进度（记录较早时刻）
      fakeNowMs += 10 * 1000;
      notifier.updatePosition(1);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      expect(progressGates, hasLength(1));

      // 第二次保存进度（记录较晚时刻）
      fakeNowMs += 10 * 1000;
      notifier.updatePosition(2);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      expect(progressGates, hasLength(2));

      // 后一次先放行并完成计算
      progressGates[1].complete();
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);
      expect(puts, hasLength(1));
      expect(puts.single.readTime, 20 * 1000);

      // 先一次后放行：其记录时刻不晚于已结算时刻，不得重复累加
      progressGates[0].complete();
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);
      expect(puts, hasLength(1), reason: '已结算时段不得重复写入');
      expect(puts.single.readTime, 20 * 1000);
    });
  });

  test('切换书籍后：上一本书在途的计时计算不得使用新书基数写入', () {
    fakeAsync((async) {
      final progressGate = Completer<void>();
      final puts = <ReadRecord>[];
      when(() => mockApi.putReadRecord(
            any(),
            bookUrl: any(named: 'bookUrl'),
          )).thenAnswer((invocation) async {
        puts.add(invocation.positionalArguments[0] as ReadRecord);
        return true;
      });
      when(() => mockApi.getReadRecords()).thenAnswer((_) async => const [
            ReadRecord(bookName: '会话测试书A', author: '作者甲', readTime: 100000),
            ReadRecord(bookName: '会话测试书B', author: '作者乙', readTime: 500000),
          ]);
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);

      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      // 挂起第一本书保存进度的第一个异步等待
      when(() => mockApi.updateReadingProgress(
            bookUrl: any(named: 'bookUrl'),
            chapterIndex: any(named: 'chapterIndex'),
            chapterPos: any(named: 'chapterPos'),
          )).thenAnswer((_) => progressGate.future);
      unawaited(notifier.saveProgress());
      pumpFake(async);

      // 期间打开第二本书并完成其基数读取
      fakeNowMs += 5 * 1000;
      unawaited(notifier.openBook(bookB));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);
      expect(
        container.read(readerNotifierProvider).currentBook?.bookUrl,
        bookB.bookUrl,
      );

      // 放行第一本书的保存进度：不得用第二本书的基数写入第一本书
      progressGate.complete();
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);
      expect(puts, isEmpty, reason: '第一本书的在途计算不得使用第二本书的基数写入');
    });
  });

  test('读取阅读记录失败后：后续保存可重试读取并正常写入累计时长', () {
    fakeAsync((async) {
      var readCalls = 0;
      when(() => mockApi.getReadRecords()).thenAnswer((_) async {
        readCalls++;
        if (readCalls == 1) {
          throw Exception('首次读取失败');
        }
        return const [
          ReadRecord(bookName: '会话测试书A', author: '作者甲', readTime: 100000),
        ];
      });
      final puts = <ReadRecord>[];
      when(() => mockApi.putReadRecord(
            any(),
            bookUrl: any(named: 'bookUrl'),
          )).thenAnswer((invocation) async {
        puts.add(invocation.positionalArguments[0] as ReadRecord);
        return true;
      });
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugReadTimeNowMs = () => fakeNowMs;
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);
      expect(readCalls, 1);

      // 第一次保存进度触发重试读取（成功），本轮因基数就绪快照未完成不写入
      fakeNowMs += 10 * 1000;
      notifier.updatePosition(1);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      pumpFake(async);
      pumpFake(async);
      expect(readCalls, 2);
      expect(puts, isEmpty);

      // 后续保存进度恢复正常写入：100000 + 15 秒
      fakeNowMs += 15 * 1000;
      notifier.updatePosition(2);
      unawaited(notifier.saveProgress());
      pumpFake(async);
      pumpFake(async);
      expect(puts, hasLength(1));
      expect(puts.single.readTime, 100000 + 15 * 1000);
    });
  });

  test('恢复等待读取设置期间再次暂停：不留下会话', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    await notifier.pauseReadSession();
    expect(commits, hasLength(1));

    // 恢复启动后马上再次暂停（此时恢复正在等待读取设置）
    final resumeFuture = notifier.resumeReadSession();
    final pauseFuture = notifier.pauseReadSession();
    await pumpInit();
    await resumeFuture;
    await pauseFuture;

    fakeNowMs += 15 * 1000;
    notifier.updatePosition(2);
    await notifier.commitReadSession();
    expect(commits, hasLength(1), reason: '恢复被后续暂停取消，不得留下会话');
  });

  test('暂停时提交正在进行：恢复后翻页不推迟暂停段结束时间', () {
    fakeAsync((async) {
      final gates = stubHangingCommit();
      stubOpenBook();
      final notifier = newNotifier();
      notifier.attachReadSessionPage();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      final start = fakeNowMs;
      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);

      final pauseTime = fakeNowMs;
      var pauseDone = false;
      unawaited(notifier.pauseReadSession().then((_) => pauseDone = true));
      // 暂停提交仍在等待读取设置时立即恢复并翻页
      unawaited(notifier.resumeReadSession());
      fakeNowMs += 5000;
      notifier.updatePosition(2);
      pumpFake(async);

      expect(commits, hasLength(1));
      expect(commits.single.startTime, start);
      expect(
        commits.single.endTime,
        pauseTime,
        reason: '暂停段结束时间必须在暂停时刻锁定，不得被恢复后的翻页推迟',
      );
      expect(gates, hasLength(1));

      // 暂停提交仍在途时继续翻页：同样不得影响暂停段
      fakeNowMs += 3000;
      notifier.updatePosition(3);
      pumpFake(async);
      expect(commits, hasLength(1));
      expect(commits.single.endTime, pauseTime);

      gates[0].complete(true);
      pumpFake(async);
      expect(pauseDone, isTrue);
      // 恢复流程在暂停提交完成后开启新会话；清理定时器
      unawaited(notifier.destroyReadSession());
      pumpFake(async);
      expect(commits, hasLength(1), reason: '新会话不足 10 秒不写入');
    });
  });

  test('恢复等待期间销毁阅读页：不再开启会话或定时器', () {
    fakeAsync((async) {
      final gates = stubHangingCommit();
      stubOpenBook();
      final notifier = newNotifier();
      notifier.attachReadSessionPage();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);

      // 暂停提交挂起（在途）
      unawaited(notifier.pauseReadSession());
      pumpFake(async);
      expect(commits, hasLength(1));
      expect(gates, hasLength(1));

      // 恢复等待暂停提交完成期间销毁阅读页
      unawaited(notifier.resumeReadSession());
      pumpFake(async);
      unawaited(notifier.destroyReadSession());
      pumpFake(async);

      gates[0].complete(true);
      pumpFake(async);

      // 销毁后推进时间并模拟进度更新/定时器触发：不得再产生会话提交
      fakeNowMs += 20 * 1000;
      notifier.updatePosition(2);
      async.elapse(const Duration(seconds: 120));
      pumpFake(async);
      expect(
        commits,
        hasLength(1),
        reason: '销毁后不得再启动新会话或定时器',
      );
    });
  });

  test('连续暂停（如 inactive 后 hidden）：只提交一次且不推迟结束时间', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    final start = fakeNowMs;
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    final pauseTime = fakeNowMs;

    final firstPause = notifier.pauseReadSession();
    final secondPause = notifier.pauseReadSession(); // hidden 紧接 inactive
    await Future.wait([firstPause, secondPause]);
    expect(commits, hasLength(1), reason: '重复暂停只提交一次');
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, pauseTime);

    fakeNowMs += 30 * 1000;
    notifier.updatePosition(2);
    await notifier.commitReadSession();
    expect(commits, hasLength(1), reason: '暂停后不得继续记账');
  });

  test('同一本书重新打开且正文变化：字数按新正文计算', () async {
    var contentCalls = 0;
    final secondContentGate = Completer<String>();
    when(() => mockApi.getChapters(any())).thenAnswer((_) async => chapters);
    when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((_) {
      contentCalls++;
      return contentCalls == 1
          ? Future<String>.value('旧正文')
          : secondContentGate.future;
    });
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);
    expect(container.read(readerNotifierProvider).chapterContent, '旧正文');
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    await notifier.commitReadSession();
    expect(commits, hasLength(1));
    commits.clear();

    final reopenStart = fakeNowMs;
    final reopenFuture = notifier.openBook(bookA);
    await flushAsync();
    expect(container.read(readerNotifierProvider).currentChapterIndex, 0);
    expect(container.read(readerNotifierProvider).chapterContent, '旧正文');

    // 新正文仍在加载中保存进度：不得按旧正文计字
    fakeNowMs += 5 * 1000;
    await notifier.saveProgress();

    const newContent = '更新后的正文内容';
    secondContentGate.complete(newContent);
    await reopenFuture;
    await flushAsync();

    fakeNowMs += 10 * 1000;
    await notifier.commitReadSession();
    expect(commits, hasLength(1));
    expect(commits.single.startTime, reopenStart);
    expect(
      commits.single.words,
      newContent.length,
      reason: '重新打开同一本书时按新正文真实字数计字，不记旧正文',
    );
  });

  test('打开书籍等待期间销毁：不留下会话，重新打开按新时刻开始并启动定时器', () {
    fakeAsync((async) {
      final recordsGate = Completer<List<ReadRecord>>();
      when(() => mockApi.getReadRecords())
          .thenAnswer((_) => recordsGate.future);
      stubOpenBook();
      final notifier = newNotifier();
      notifier.attachReadSessionPage();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);

      // 开始会话流程正等待 getReadRecords；此时销毁阅读会话
      unawaited(notifier.destroyReadSession());
      pumpFake(async);

      // 让打开流程继续执行（代次已变，应放弃开启会话）
      recordsGate.complete(const []);
      pumpFake(async);
      pumpFake(async);
      expect(async.periodicTimerCount, 0, reason: '销毁后不得留下等待中的定时器');

      // 确认没有活跃会话：进度更新 + 提交不写入
      fakeNowMs += 10 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      unawaited(notifier.commitReadSession());
      pumpFake(async);
      expect(commits, isEmpty, reason: '销毁后不得留下活跃会话');

      // 再次打开同一本书（先打开书籍，再挂载新阅读页）
      when(() => mockApi.getReadRecords()).thenAnswer((_) async => const []);
      fakeNowMs += 30 * 1000;
      final reopenTime = fakeNowMs;
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      pumpFake(async);
      notifier.attachReadSessionPage();
      pumpFake(async);
      expect(
        async.periodicTimerCount,
        1,
        reason: '重新打开后应有自动提交定时器运行',
      );

      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      unawaited(notifier.commitReadSession());
      pumpFake(async);
      expect(commits, hasLength(1));
      expect(
        commits.single.startTime,
        reopenTime,
        reason: '新会话开始时间应为重新打开的时刻',
      );
    });
  });

  test('恢复流程等待上一次提交期间再次暂停：不留下会话', () {
    fakeAsync((async) {
      final gates = stubHangingCommit();
      stubOpenBook();
      final notifier = newNotifier();
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);

      // 暂停提交在途（挂起）
      unawaited(notifier.pauseReadSession());
      pumpFake(async);
      expect(commits, hasLength(1));
      expect(gates, hasLength(1));

      // 恢复等待上一次提交完成期间再次暂停
      unawaited(notifier.resumeReadSession());
      pumpFake(async);
      unawaited(notifier.pauseReadSession());
      pumpFake(async);

      gates[0].complete(true);
      pumpFake(async);
      expect(async.periodicTimerCount, 0);

      fakeNowMs += 15 * 1000;
      notifier.updatePosition(2);
      pumpFake(async);
      unawaited(notifier.commitReadSession());
      pumpFake(async);
      expect(commits, hasLength(1), reason: '第二次暂停取消恢复，不得留下新会话');
    });
  });

  test('恢复会话后自动提交定时器恢复为一个', () {
    fakeAsync((async) {
      stubOpenBook();
      final notifier = newNotifier();
      notifier.attachReadSessionPage();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      expect(async.periodicTimerCount, 1);

      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      unawaited(notifier.pauseReadSession());
      pumpFake(async);
      expect(commits, hasLength(1));
      expect(async.periodicTimerCount, 0, reason: '暂停后定时器应取消');

      fakeNowMs += 60 * 1000;
      unawaited(notifier.resumeReadSession());
      pumpFake(async);
      pumpFake(async);
      expect(commits, hasLength(1));
      expect(
        async.periodicTimerCount,
        1,
        reason: '恢复会话后自动提交定时器数量应为 1',
      );

      unawaited(notifier.destroyReadSession());
      pumpFake(async);
      expect(async.periodicTimerCount, 0);
    });
  });

  test('先打开书籍后挂载阅读页：自动提交定时器能够启动', () {
    fakeAsync((async) {
      stubOpenBook();
      final notifier = newNotifier();
      notifier.debugSessionAutoSaveInterval = const Duration(seconds: 120);
      unawaited(notifier.openBook(bookA));
      pumpFake(async);
      expect(
        async.periodicTimerCount,
        0,
        reason: '未挂载阅读页时不启动自动提交定时器',
      );

      fakeNowMs += 15 * 1000;
      notifier.updatePosition(1);
      pumpFake(async);
      notifier.attachReadSessionPage();
      pumpFake(async);
      expect(
        async.periodicTimerCount,
        1,
        reason: '之后挂载阅读页应启动自动提交定时器',
      );

      async.elapse(const Duration(seconds: 120));
      pumpFake(async);
      expect(commits, hasLength(1), reason: '挂载后定时器应能触发自动提交');

      unawaited(notifier.commitReadSession());
      pumpFake(async);
      expect(async.periodicTimerCount, 0);
    });
  });

  test('书级关闭阅读记录：后台恢复后清除暂停标记，再打开另一本书会话正常开启并提交', () async {
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    final disabledBook = bookA.copyWith(disableReadRecord: true);
    await notifier.openBook(disabledBook);

    // 切到后台再回来（书级关闭阅读记录，恢复时在书级开关判断处提前返回）
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    await notifier.pauseReadSession();
    await notifier.resumeReadSession();

    // 打开另一本正常的书：会话应正常开启并提交
    await notifier.openBook(bookB);
    final start = fakeNowMs;
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    await notifier.commitReadSession();

    expect(commits, hasLength(1), reason: '新书会话应正常开启并提交');
    expect(commits.single.bookName, bookB.name);
    expect(commits.single.bookUrl, bookB.bookUrl);
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 15 * 1000);
  });

  test('全局关闭阅读记录：后台恢复后清除暂停标记，重开开关后打开书会话正常开启并提交',
      () async {
    SharedPreferences.setMockInitialValues({'enableReadRecord': false});
    stubOpenBook();
    await pumpInit();
    final notifier = newNotifier();
    await notifier.openBook(bookA);

    // 切到后台再回来（全局开关关闭，恢复时在全局开关判断处提前返回）
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    await notifier.pauseReadSession();
    await notifier.resumeReadSession();

    // 重新开启全局开关后打开另一本正常的书
    SharedPreferences.setMockInitialValues({'enableReadRecord': true});
    await pumpInit();
    await notifier.openBook(bookB);
    final start = fakeNowMs;
    fakeNowMs += 15 * 1000;
    notifier.updatePosition(1);
    await notifier.commitReadSession();

    expect(commits, hasLength(1), reason: '全局开关重开后的新书会话应正常开启并提交');
    expect(commits.single.bookName, bookB.name);
    expect(commits.single.bookUrl, bookB.bookUrl);
    expect(commits.single.startTime, start);
    expect(commits.single.endTime, start + 15 * 1000);
  });
}
