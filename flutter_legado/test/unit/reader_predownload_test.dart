// 批9a 项8：预下载（preDownloadNum）轻量预取测试
//
// 语义钉住（对齐参考版 ReadBook.preDownload / CacheBook 失败计数）：
// - 翻章成功后向后预取 [cur+1, cur+N] 窗口（getChapterContentFull 落盘
//   链路见 rust/legado-ffi/src/api/reader.rs fetch_chapter_content_inner
//   → save_chapter_cache → CacheBookRepository.insert）；
// - 0 = 关闭（不发起预取调用）；
// - 本地书不预取；
// - 失败静默（不影响当前章状态），单章连续失败 3 次后本会话不再重试
//   （对齐原版 CacheBook.kt:290 计数 / ReadBook.kt:1889 >= 3 门）；
// - 换书清空去重/失败表并作废旧队列（P1-1：Notifier 全局单例，残留表
//   会静默跳过新书同索引章；P2-2：代际 token）；
// - 串行泵：同刻至多 1 个在途预取请求（P2-2，对齐原版 Semaphore(2)
//   限流意图）；
// - 批量路径（2026-12-27，对齐原版 ReadBook.preDownloadBatch，
//   ReadBook.kt:1909-1937）：候选章 ≥2 先调 preDownloadContentBatch
//   （契约 §2.9），done 入去重表 / missing 走单章泵回退 / cancelled
//   丢弃整个结果 / 接口异常降级单章路径；候选章 <2 不发起批量；
//   不支持批量书源（supported=false）行为与接入前一致。
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/services/book_api.dart'
    show PreDownloadBatchOutcome;

import '../mocks/mocks.dart';

void main() {
  late MockRustApi mockApi;
  late ProviderContainer container;

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(const ReadRecord());
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockApi = MockRustApi();
    container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(mockApi)],
    );
    addTearDown(container.dispose);
  });

  Future<void> pumpInit() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  /// 等预取串行泵排空（每章：出队 + Full 调用 microtask 链）
  Future<void> pumpPredownload({int rounds = 8}) async {
    for (var i = 0; i < rounds; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  ReaderNotifier readNotifier() =>
      container.read(readerNotifierProvider.notifier);

  final onlineBook = Book(
    bookUrl: 'https://book.com/1',
    name: '在线书',
    origin: 'https://source.com',
    bookType: BookType.text,
    durChapterIndex: 0,
  );

  final bookB = Book(
    bookUrl: 'https://book.com/2',
    name: 'B书',
    origin: 'https://source.com',
    bookType: BookType.text,
    durChapterIndex: 0,
  );

  void stubOpenBook({int chapterCount = 6}) {
    when(() => mockApi.getChapters(any())).thenAnswer(
      (_) async => List.generate(
        chapterCount,
        (i) => BookChapter(title: '第${i + 1}章', index: i),
      ),
    );
    when(
      () => mockApi.getChapterContentFull(any(), any()),
    ).thenAnswer((_) async => '正文');
    when(
      () => mockApi.updateReadingProgress(
        bookUrl: any(named: 'bookUrl'),
        chapterIndex: any(named: 'chapterIndex'),
        chapterPos: any(named: 'chapterPos'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => mockApi.putReadRecord(any(), bookUrl: any(named: 'bookUrl')),
    ).thenAnswer((_) async => true);
    // 批量预下载（契约 §2.9）：夹具书源未配置批量规则 → supported=false
    //（与不支持批量书源的真实行为一致——预下载路径与接入批量前一致，
    // 候选章全部走单章泵）
    when(
      () => mockApi.preDownloadContentBatch(
        bookUrl: any(named: 'bookUrl'),
        chapterIndexes: any(named: 'chapterIndexes'),
      ),
    ).thenAnswer(
      (_) async => (
        supported: false,
        done: const <int>[],
        missing: const <int>[],
        cancelled: false,
      ),
    );
    when(
      () => mockApi.cancelPreDownloadContentBatch(any()),
    ).thenAnswer((_) async => false);
  }

  group('preDownloadNum 预下载', () {
    test('默认 10：翻章成功后预取后续章节（窗口内调用 Full 链路）', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      // 翻到下一章（索引 1）→ 预取 [2, 3]
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter();
      await pumpPredownload();

      verify(() => mockApi.getChapterContentFull(any(), 2)).called(1);
      verify(() => mockApi.getChapterContentFull(any(), 3)).called(1);
      // 窗口外（cur+3=4）不预取
      verifyNever(() => mockApi.getChapterContentFull(any(), 4));
    });

    test('0 = 关闭：不发起任何预取调用', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 0});
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      // 清空 openBook 期间的当前章调用记录，仅统计预取
      clearInteractions(mockApi);
      await readNotifier().nextChapter();
      await pumpPredownload();

      // nextChapter 自身取当前章 1 次；预取窗口调用应为 0
      verifyNever(() => mockApi.getChapterContentFull(any(), 2));
      verifyNever(() => mockApi.getChapterContentFull(any(), 3));
    });

    test('本地书不预取（参考版 book?.isLocal == true 直接 return）', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 3});
      const localBook = Book(
        bookUrl: 'file:///books/本地.txt',
        name: '本地书',
        origin: 'loc_book',
        bookType: BookType.local | BookType.text,
        durChapterIndex: 0,
      );
      await readNotifier().openBook(localBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      clearInteractions(mockApi);
      await readNotifier().nextChapter();
      await pumpPredownload();

      verifyNever(() => mockApi.getChapterContentFull(any(), 2));
      verifyNever(() => mockApi.getChapterContentFull(any(), 3));
    });

    test('预取失败静默：不影响当前章正文与错误状态', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      // 预取目标章抛异常
      when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((
        inv,
      ) async {
        final index = inv.positionalArguments[1] as int;
        if (index >= 2) throw StateError('网络失败');
        return '当前章正文';
      });
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter();
      await pumpPredownload();

      expect(readNotifier().state.error, isNull, reason: '预取失败必须静默（异常路径吞掉）');
      expect(readNotifier().state.chapterContent, '当前章正文');
    });

    test('不重复：同章同会话恰好预取 1 次（equals(1)）', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 4});
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter(); // cur=1 → 预取 [2..5]
      await pumpPredownload();
      // 立即再翻一章（cur=2 → 预取 [3..6∩5]）；章 3/4 已在上批记录
      await readNotifier().nextChapter();
      await pumpPredownload();

      // P2-4：精确 1 次——成功章去重语义（同会话内同章只抓一次）
      verify(() => mockApi.getChapterContentFull(any(), 3)).called(1);
      verify(() => mockApi.getChapterContentFull(any(), 4)).called(1);
      // 章 5 仅在第一批窗口内（cur=2 窗口 [3..5]∩去重 → 不重抓）
      verify(() => mockApi.getChapterContentFull(any(), 5)).called(1);
      // 窗口外（章 6 是当前章自身加载，不属于预取断言范围）
      verifyNever(() => mockApi.getChapterContentFull(any(), 7));
    });

    test('P1-1 换书清空去重表：A 书预取后换 B 书，B 书同索引章仍会预取（红→绿）', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      // A 书：打开（预取当前章 0 的窗口 [1,2]）→ 翻章 → 预取索引 2/3
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter(); // cur=1 → 预取 [2,3]
      await pumpPredownload();
      verify(
        () => mockApi.getChapterContentFull('https://book.com/1', 2),
      ).called(1);

      // 换 B 书（同源章节布局：索引 2/3 与 A 书重叠）——不 clear 记录，
      // 用 bookUrl 精确区分两书的调用
      stubOpenBook(chapterCount: 6);
      await readNotifier().openBook(bookB);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter(); // cur=1 → 预取 [2,3]
      await pumpPredownload();

      // 修复前：A 书的 _preDownloadedBatch[2] 残留 → B 书章 2 被静默跳过
      //（B 书 called(0) 红）；修复后：换书清表 → B 书章 2/3 照常预取
      verify(
        () => mockApi.getChapterContentFull('https://book.com/2', 2),
      ).called(1);
      verify(
        () => mockApi.getChapterContentFull('https://book.com/2', 3),
      ).called(1);
    });

    test('P2-2 换书作废排队任务：慢请求在途时换书，旧书未出队章节不再发起', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 5});
      // 章 2 慢请求（可控 Completer）：占住串行泵，章 3..5 排队
      final slow2 = Completer<String>();
      final completers = <int, Completer<String>>{};
      when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((
        inv,
      ) async {
        final index = inv.positionalArguments[1] as int;
        if (index == 2) {
          completers[index] = Completer<String>();
          return completers[index]!.future;
        }
        return '第$index章';
      });
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter(); // cur=1 → 窗口 [2..5] 入队
      // 只泵一次：章 2 出队在途，章 3..5 还在队列
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // 换书：代际自增 + 队列清空；随后放行章 2 的慢请求
      stubOpenBook(chapterCount: 6);
      await readNotifier().openBook(bookB);
      slow2.complete('A书第2章迟到结果');
      await pumpPredownload(rounds: 12);

      // 旧书章 3/4/5 未出队 → 换书后不再发起（P2-2 代际取消）
      verifyNever(() => mockApi.getChapterContentFull('https://book.com/1', 3));
      verifyNever(() => mockApi.getChapterContentFull('https://book.com/1', 4));
      verifyNever(() => mockApi.getChapterContentFull('https://book.com/1', 5));
      // 在途章 2 结果已放行且只此一次（结果只进 Rust 落盘链路，不写 state）
      verify(
        () => mockApi.getChapterContentFull('https://book.com/1', 2),
      ).called(1);
      expect(
        readNotifier().state.chapterContent,
        isNot('A书第2章迟到结果'),
        reason: '预取在途结果不得写入阅读器 state',
      );
    });

    test('P2-1 失败重试：单章连续失败 3 次内重试，达 3 次后本会话跳过', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 1});
      var failChapter2 = true;
      // 手动计数（mocktail verify 会消费匹配记录，跨阶段累积计数不可用）
      var chapter2Calls = 0;
      when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((
        inv,
      ) async {
        final index = inv.positionalArguments[1] as int;
        if (index == 2) {
          chapter2Calls++;
          if (failChapter2) throw StateError('网络失败');
        }
        return '第$index章';
      });
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      // 章 2 第 1 次尝试（openBook cur=0 窗口 [1] 不会碰章 2，翻章后
      // cur=1 窗口 [2]）：失败计数=1
      await readNotifier().nextChapter();
      await pumpPredownload();
      expect(chapter2Calls, 1);

      // 往返翻章两次，每轮 cur=1 都重建窗口 [2]：失败章不在成功表，
      // 未达 3 次门 → 重试（失败计数 2、3）
      await readNotifier().prevChapter(); // cur=0
      await pumpPredownload();
      await readNotifier().nextChapter(); // cur=1 → 章 2 重试，失败计数=2
      await pumpPredownload();
      await readNotifier().prevChapter(); // cur=0
      await pumpPredownload();
      await readNotifier().nextChapter(); // cur=1 → 章 2 重试，失败计数=3
      await pumpPredownload();
      expect(chapter2Calls, 3, reason: '失败恰 3 次后不再发起（原版 >=3 门）');

      // 即使网络恢复（failChapter2=false），同会话也不再重试章 2
      failChapter2 = false;
      await readNotifier().prevChapter(); // cur=0
      await pumpPredownload();
      await readNotifier().nextChapter(); // cur=1 → 门内跳过
      await pumpPredownload();
      expect(chapter2Calls, 3, reason: '达 3 次门后网络恢复也不再重试');
    });

    test('P2-2 串行泵：同刻至多 1 个在途预取请求', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 3});
      var inFlight = 0;
      var maxInFlight = 0;
      final gate = Completer<void>();
      when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((
        inv,
      ) async {
        final index = inv.positionalArguments[1] as int;
        if (index < 2) return '当前章'; // 当前章加载（0/1）不走预取泵
        inFlight++;
        maxInFlight = inFlight > maxInFlight ? inFlight : maxInFlight;
        await gate.future;
        inFlight--;
        return '第$index章';
      });
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      gate.complete();
      await readNotifier().nextChapter(); // cur=1 → 窗口 [2,3,4]
      await pumpPredownload(rounds: 12);

      expect(maxInFlight, 1, reason: '串行泵同刻至多 1 个在途预取');
      verify(() => mockApi.getChapterContentFull(any(), 2)).called(1);
      verify(() => mockApi.getChapterContentFull(any(), 3)).called(1);
      verify(() => mockApi.getChapterContentFull(any(), 4)).called(1);
    });

    test('P3 在途成功判代际：旧书慢请求放行于换书后，不污染新书成功表', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      // A 书章 2 慢请求（可控 Completer）：占住串行泵
      final slow2 = Completer<String>();
      when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((
        inv,
      ) async {
        final index = inv.positionalArguments[1] as int;
        if (index == 2) return slow2.future;
        return '第$index章';
      });
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter(); // cur=1 → A 书窗口 [2,3]
      // 章 2 出队在途（gate 未放行，章 3 排队）
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // 换 B 书（代际自增、成功表清空）→ 放行 A 书章 2 慢请求
      stubOpenBook(chapterCount: 6);
      await readNotifier().openBook(bookB);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      slow2.complete('A书第2章迟到结果');
      await readNotifier().nextChapter(); // cur=1 → B 书窗口 [2,3]
      await pumpPredownload(rounds: 12);

      // 修复前：旧书章 2 成功结果判代际前写入成功表——但换书已清表，
      // 真正风险是迟到结果在 B 书窗口入队检查**之后**落表 → B 书章 2
      // 被误去重跳过；修复后守卫 gen 相等才写表，B 书章 2/3 照常预取
      verify(
        () => mockApi.getChapterContentFull('https://book.com/2', 2),
      ).called(1);
      verify(
        () => mockApi.getChapterContentFull('https://book.com/2', 3),
      ).called(1);
      // A 书章 3 在换书前已在队列，代际过期不发起
      verifyNever(() => mockApi.getChapterContentFull('https://book.com/1', 3));
    });

    test('P3 在途集 settle 后移除：在途期间同章不重复入队，失败后可重排', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 1});
      var chapter2Calls = 0;
      final gate2 = Completer<String>();
      when(() => mockApi.getChapterContentFull(any(), any())).thenAnswer((
        inv,
      ) async {
        final index = inv.positionalArguments[1] as int;
        if (index == 2) {
          chapter2Calls++;
          // 首次调用挂起（可控 settle）；settle 后的再次调用直接成功
          if (!gate2.isCompleted) return gate2.future;
          return '第2章';
        }
        return '第$index章';
      });
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter(); // cur=1 → 章 2 在途（gate 挂起）
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // 在途期间快速 prev/next 往返重建窗口 [2]：章 2 在在途集内，
      // 不得重复入队（修复前出队即移 → 第二请求同章，调用数涨到 2）
      await readNotifier().prevChapter(); // cur=0
      await pumpPredownload();
      await readNotifier().nextChapter(); // cur=1 → 窗口 [2]
      await pumpPredownload();
      expect(chapter2Calls, 1, reason: '在途章 settle 前不得重复发起（在途集对称性）');

      // settle：以错误放行首个在途请求（失败 settle）→ 在途集移除 +
      // 失败计数=1；再往返一轮，失败 <3 次可重新排队（本次网络恢复成功）
      gate2.completeError(StateError('网络失败'));
      await pumpPredownload(rounds: 12);
      await readNotifier().prevChapter(); // cur=0
      await pumpPredownload();
      await readNotifier().nextChapter(); // cur=1 → 章 2 重试
      await pumpPredownload(rounds: 12);
      expect(chapter2Calls, 2, reason: 'settle（失败）后在途集移除，<3 次可重新排队');
      // 重试成功，不抛错
      expect(readNotifier().state.error, isNull);
    });
  });

  // ─── 批量预下载（2026-12-27，契约 §2.9 preDownloadContentBatch；
  //     对齐原版 ReadBook.preDownloadBatch，ReadBook.kt:1909-1937） ───
  group('批量预下载 preDownloadContentBatch', () {
    test('不支持批量源：批量接口被调用且候选章全部走单章泵（路径不变）', () async {
      stubOpenBook(chapterCount: 6); // 默认 stub = supported=false
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      await readNotifier().openBook(onlineBook); // 窗口 [1,2]
      await pumpInit();
      await pumpPredownload();

      verify(
        () => mockApi.preDownloadContentBatch(
          bookUrl: 'https://book.com/1',
          chapterIndexes: [1, 2],
        ),
      ).called(1);
      // supported=false → 候选章全部单章回退（与接入批量前一致）
      verify(() => mockApi.getChapterContentFull(any(), 1)).called(1);
      verify(() => mockApi.getChapterContentFull(any(), 2)).called(1);
      expect(readNotifier().state.error, isNull);
    });

    test('批量支持源：done 章不再单章抓取、missing 章走单章泵回退', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      final requests = <List<int>>[];
      when(
        () => mockApi.preDownloadContentBatch(
          bookUrl: any(named: 'bookUrl'),
          chapterIndexes: any(named: 'chapterIndexes'),
        ),
      ).thenAnswer((inv) async {
        requests.add(
          List<int>.from(inv.namedArguments[#chapterIndexes]! as List<int>),
        );
        // 批量已保存章 1（done）；章 2 脚本未保存（missing → 单章回退）
        return (
          supported: true,
          done: <int>[1],
          missing: <int>[2],
          cancelled: false,
        );
      });
      await readNotifier().openBook(onlineBook); // 窗口 [1,2]
      await pumpInit();
      await pumpPredownload();

      expect(requests, [
        [1, 2],
      ], reason: '窗口候选应一次性传入批量接口');
      verifyNever(() => mockApi.getChapterContentFull(any(), 1));
      verify(() => mockApi.getChapterContentFull(any(), 2)).called(1);
      expect(readNotifier().state.error, isNull);
    });

    test('候选章不足 2 不发起批量（对齐原版 pending.size < 2 return）', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 1});
      await readNotifier().openBook(onlineBook); // 窗口 [1] 单章
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter(); // cur=1 → 窗口 [2] 单章
      await pumpPredownload();

      verifyNever(
        () => mockApi.preDownloadContentBatch(
          bookUrl: any(named: 'bookUrl'),
          chapterIndexes: any(named: 'chapterIndexes'),
        ),
      );
      verify(() => mockApi.getChapterContentFull(any(), 2)).called(1);
    });

    test('cancelled=true 丢弃整个结果：不打去重表、下一窗口同章仍为候选', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      final requests = <List<int>>[];
      when(
        () => mockApi.preDownloadContentBatch(
          bookUrl: any(named: 'bookUrl'),
          chapterIndexes: any(named: 'chapterIndexes'),
        ),
      ).thenAnswer((inv) async {
        requests.add(
          List<int>.from(inv.namedArguments[#chapterIndexes]! as List<int>),
        );
        // 被取消任务不做兜底（对齐原版被取消协程语义）：done/missing 均忽略
        return (
          supported: true,
          done: <int>[1, 2],
          missing: <int>[],
          cancelled: true,
        );
      });
      await readNotifier().openBook(onlineBook); // 窗口 [1,2] → 丢弃
      await pumpInit();
      when(() => mockApi.getBook(any())).thenAnswer((_) async => null);
      await readNotifier().nextChapter(); // cur=1 → 窗口 [2,3]
      await pumpPredownload();

      // 若 cancelled 结果被误标 done，章 2 不会成为第二窗口候选 → 只有一次
      // 批量调用；丢弃语义下第二次候选含章 2 → [[1,2],[2,3]]
      expect(requests, [
        [1, 2],
        [2, 3],
      ]);
      // 丢弃 = 不兜底：预取章不走单章泵
      verifyNever(() => mockApi.getChapterContentFull(any(), 2));
      verifyNever(() => mockApi.getChapterContentFull(any(), 3));
    });

    test('批量接口异常降级单章路径（行为与不支持批量一致，错误静默）', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      when(
        () => mockApi.preDownloadContentBatch(
          bookUrl: any(named: 'bookUrl'),
          chapterIndexes: any(named: 'chapterIndexes'),
        ),
      ).thenAnswer((_) async => throw StateError('桥接失败'));
      await readNotifier().openBook(onlineBook); // 窗口 [1,2]
      await pumpInit();
      await pumpPredownload();

      expect(readNotifier().state.error, isNull, reason: '批量异常必须静默');
      verify(() => mockApi.getChapterContentFull(any(), 1)).called(1);
      verify(() => mockApi.getChapterContentFull(any(), 2)).called(1);
    });

    test('换书取消旧书在途批量任务，旧书迟到结果按代际丢弃', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      // A 书窗口 [1,2] 批量在途（gate 挂起）；B 书窗口共用同一 gate
      final gate = Completer<PreDownloadBatchOutcome>();
      when(
        () => mockApi.preDownloadContentBatch(
          bookUrl: any(named: 'bookUrl'),
          chapterIndexes: any(named: 'chapterIndexes'),
        ),
      ).thenAnswer((_) => gate.future);
      await readNotifier().openBook(onlineBook);
      await pumpInit();

      // 换 B 书（isBookChange）→ 取消旧书在途批量任务
      //（对齐原版 releaseAndCancel → cancelPreDownloadTask）。
      // 不重复 stubOpenBook：getChapters 等 stub 仍有效，且避免其重置
      // gate stub（B 书窗口 [1,2] 同样挂起于 gate，验证迟到结果分流）
      await readNotifier().openBook(bookB);
      await pumpPredownload();
      verify(
        () => mockApi.cancelPreDownloadContentBatch('https://book.com/1'),
      ).called(1);
      verify(
        () => mockApi.preDownloadContentBatch(
          bookUrl: 'https://book.com/1',
          chapterIndexes: [1, 2],
        ),
      ).called(1);

      // 放行 gate：done=[1]/missing=[2]——A 书结果迟到（代际已过期）必须
      // 丢弃；B 书结果按当前代际生效
      gate.complete((
        supported: true,
        done: <int>[1],
        missing: <int>[2],
        cancelled: false,
      ));
      await pumpPredownload(rounds: 12);
      verifyNever(() => mockApi.getChapterContentFull('https://book.com/1', 2));
      verify(
        () => mockApi.getChapterContentFull('https://book.com/2', 2),
      ).called(1);
    });

    test('退出阅读器取消当前书在途批量任务（ReaderScreen.dispose 钩子）', () async {
      stubOpenBook(chapterCount: 6);
      SharedPreferences.setMockInitialValues({PrefKeys.preDownloadNum: 2});
      await readNotifier().openBook(onlineBook);
      await pumpInit();
      readNotifier().cancelPreDownloadBatch();
      await pumpPredownload();
      verify(
        () => mockApi.cancelPreDownloadContentBatch('https://book.com/1'),
      ).called(1);
    });
  });
}
