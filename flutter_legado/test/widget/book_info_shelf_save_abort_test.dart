// [2.0.521 增量审查意见 2] 书籍详情页「未在架」在线书：加入书架（落库）
// 失败后不得继续打开目录页/阅读器
//
// 背景：详情页对未在架的书打开目录/阅读器前，先 addBook 以 notShelf 位
// 临时落库（阅读器的 DB 依赖、目录刷新、进度/高亮保存都以此为前提）。旧
// 流程落库失败后仅提示（更早版本甚至完全静默）仍照常继续打开——书没有
// 入库，后续目录刷新、阅读进度与高亮保存都会连环失败，而用户看不到原因。
// 现在：失败时提示「加入书架失败，本书未加入书架，已取消打开：<原因>」并
// 中止打开目录页/阅读器；同名冲突时沿用 Rust 侧冲突说明原文透传（既有
// 冲突文案，Internal error 前缀由 friendlyErrorMessage 剥离）。
//
// 用例定位：验证修复后行为——失败不打开目录页/阅读器且提示可见、技术前缀
// 不透传；成功时流程完全不受影响（目录页/阅读器照常打开、ReaderNotifier
// 照常装载）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/bridge/ffi.dart';
import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/book_info_screen.dart';

import '../mocks/mocks.dart';

/// Rust 侧同名同作者冲突消息（真实运行时形态：thiserror 前缀原样进入
/// BridgeError.message，展示前由 friendlyErrorMessage 剥离）
const _runtimeConflictMessage =
    'Internal error: 书架上已存在同名同作者的书《测试书》（作者：作者A），'
    '本次添加未生效，原有书籍及其章节未受影响。';

/// 测试书：在线书（有 origin）、未在架（bookType 无 shelf 位）、未入库
/// （getBook → null，落库判定走 addBook 路径）
const _book = Book(
  bookUrl: 'https://src.com/book/1',
  name: '测试书',
  author: '作者A',
  origin: 'https://src.com',
  bookType: BookType.text,
);

/// 路由日志观察者：断言目录页/阅读器是否被打开
class _RouteLogObserver extends NavigatorObserver {
  final List<String> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route.settings.name ?? '');
    super.didPush(route, previousRoute);
  }
}

/// 记录 openBook 调用的 ReaderNotifier 假实现（隔离真实阅读器状态加载，
/// 同 book_open_utils_orchestration_test 口径）
class _RecordingReaderNotifier extends ReaderNotifier {
  Book? openedBook;

  @override
  ReaderState build() => const ReaderState();

  @override
  Future<void> openBook(Book book) async {
    openedBook = book;
  }
}

void main() {
  setUpAll(registerFallbacks);

  late MockRustApi api;
  late ProviderContainer container;
  late _RouteLogObserver observer;
  late _RecordingReaderNotifier reader;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = MockRustApi();
    observer = _RouteLogObserver();
    reader = _RecordingReaderNotifier();
    container = ProviderContainer(overrides: [
      bookApiProvider.overrideWithValue(api),
      readerNotifierProvider.overrideWith(() => reader),
    ]);
    addTearDown(container.dispose);

    // 未入库：详情页以路由带入的书壳上屏；阅读前落库判定（getBook → null）
    // 走 addBook 路径。章节非空避开「未入库在线书联网补全目录」分支，
    // 同时满足 _openTocScreen 的目录非空前提
    when(() => api.getBook(any())).thenAnswer((_) async => null);
    when(() => api.getChapters(any())).thenAnswer(
      (_) async => [
        BookChapter(
          bookUrl: _book.bookUrl,
          url: 'c0',
          title: '第一章',
          index: 0,
        ),
      ],
    );
    when(() => api.getBookSources()).thenAnswer((_) async => const []);
    when(() => api.sourceCallBackBtn(
          event: any(named: 'event'),
          bookUrl: any(named: 'bookUrl'),
          result: any(named: 'result'),
          bookType: any(named: 'bookType'),
        )).thenAnswer(
      (_) async => {
        'invoked': false,
        'jsTrue': false,
        'actions': <dynamic>[],
      },
    );
  });

  /// 详情页宿主：任意命名路由统一渲染 stub 页（避免未注册路由报错）
  Future<void> pumpDetail(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorObservers: [observer],
          onGenerateRoute: (settings) => MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => Scaffold(body: Text('stub:${settings.name}')),
          ),
          home: BookInfoScreen(book: _book),
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
  }

  Future<void> tapTocCard(WidgetTester tester) async {
    final tocCard = find.text(AppStrings.viewChapters);
    await tester.ensureVisible(tocCard);
    await tester.tap(tocCard);
    await tester.pump();
    await tester.pumpAndSettle();
  }

  Future<void> tapReadFab(WidgetTester tester) async {
    final readFab = find.descendant(
      of: find.byType(FloatingActionButton),
      matching: find.text(AppStrings.readAction),
    );
    await tester.tap(readFab);
    await tester.pump();
    await tester.pumpAndSettle();
  }

  testWidgets('目录：加入书架失败——提示可见且不打开目录页', (tester) async {
    when(() => api.addBook(any())).thenThrow(
      BridgeError(message: _runtimeConflictMessage),
    );
    await pumpDetail(tester);

    await tapTocCard(tester);

    verify(() => api.addBook(any())).called(1);
    // 提示明确「未加入书架、已取消打开」+ 冲突原因原文透传；技术前缀不透传
    expect(find.textContaining('本书未加入书架'), findsOneWidget);
    expect(find.textContaining('已取消打开'), findsOneWidget);
    expect(find.textContaining('书架上已存在同名同作者的书'), findsOneWidget);
    expect(find.textContaining('Internal error'), findsNothing);
    // 目录页未打开
    expect(observer.pushed, isNot(contains(AppRoutes.toc)));

    // 排空 SnackBar 展示定时器
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('目录：加入书架成功——目录页照常打开（流程不受影响）', (tester) async {
    when(() => api.addBook(any())).thenAnswer((_) async => _book);
    await pumpDetail(tester);

    await tapTocCard(tester);

    verify(() => api.addBook(any())).called(1);
    expect(observer.pushed, contains(AppRoutes.toc));
    // 无失败提示
    expect(find.textContaining('本书未加入书架'), findsNothing);
  });

  testWidgets('阅读器：阅读前落库失败——提示可见且不打开阅读器', (tester) async {
    when(() => api.addBook(any())).thenThrow(
      BridgeError(message: _runtimeConflictMessage),
    );
    await pumpDetail(tester);

    await tapReadFab(tester);

    verify(() => api.addBook(any())).called(1);
    expect(find.textContaining('本书未加入书架'), findsOneWidget);
    expect(find.textContaining('已取消打开'), findsOneWidget);
    expect(find.textContaining('书架上已存在同名同作者的书'), findsOneWidget);
    expect(find.textContaining('Internal error'), findsNothing);
    // 阅读器未打开、ReaderNotifier 未装载
    expect(observer.pushed, isNot(contains(AppRoutes.reader)));
    expect(reader.openedBook, isNull);

    // 排空 SnackBar 展示定时器
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('阅读器：阅读前落库成功——阅读器照常打开（流程不受影响）',
      (tester) async {
    when(() => api.addBook(any())).thenAnswer((_) async => _book);
    await pumpDetail(tester);

    await tapReadFab(tester);

    verify(() => api.addBook(any())).called(1);
    expect(observer.pushed, contains(AppRoutes.reader));
    expect(reader.openedBook, isNotNull);
    expect(find.textContaining('本书未加入书架'), findsNothing);
  });
}