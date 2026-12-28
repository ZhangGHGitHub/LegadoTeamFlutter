import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/onboarding_screen.dart';
import 'package:flutter_legado/src/services/book_api.dart';
import 'package:flutter_legado/src/services/local_backup_service.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';
import 'package:flutter_legado/src/services/settings_service.dart';
import 'package:flutter_legado/src/services/webdav_server_service.dart';

import '../mocks/mocks.dart';

/// 恒失败的 HTTP 客户端（探测必然落到失败分支，无需真实网络）
class _OfflineHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    throw const SocketException('mock offline');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _OfflineHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _OfflineHttpClient();
}

/// 固定状态码的 HTTP 请求头桩（保存并测试连接成功分支用）
class _StubHttpHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void forEach(void Function(String name, List<String> values) action) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// 固定状态码的空响应桩（保存并测试连接成功分支用）
class _StubHttpResponse extends Stream<List<int>> implements HttpClientResponse {
  _StubHttpResponse(this.statusCode);

  @override
  final int statusCode;

  @override
  String get reasonPhrase => 'OK';

  final HttpHeaders _headers = _StubHttpHeaders();

  @override
  HttpHeaders get headers => _headers;

  @override
  int get contentLength => 0;

  @override
  bool get persistentConnection => false;

  @override
  bool get isRedirect => false;

  @override
  List<RedirectInfo> get redirects => const [];

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => const Stream<List<int>>.empty().listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// 固定状态码的请求桩（保存并测试连接成功分支用）
class _StubHttpRequest implements HttpClientRequest {
  _StubHttpRequest(this._statusCode);

  final int _statusCode;
  final HttpHeaders _headers = _StubHttpHeaders();

  @override
  HttpHeaders get headers => _headers;

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  int contentLength = -1;

  @override
  bool persistentConnection = true;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await stream.drain<void>();
  }

  @override
  Future<HttpClientResponse> close() async => _StubHttpResponse(_statusCode);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// 固定状态码的 HTTP 客户端桩，并记录 openUrl 调用次数
class _StubHttpClient implements HttpClient {
  _StubHttpClient(this.statusCode);

  final int statusCode;
  int openUrlCalls = 0;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    openUrlCalls++;
    return _StubHttpRequest(statusCode);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// 注入固定状态码 HttpClient 的 HttpOverrides 桩
class _StubHttpOverrides extends HttpOverrides {
  _StubHttpOverrides(this.client);

  final _StubHttpClient client;

  @override
  HttpClient createHttpClient(SecurityContext? context) => client;
}

/// 记录 getDirectoryPath / pickFiles 调用的 FilePicker 桩
class _RecordingFilePicker extends FilePicker {
  String? directoryResult;
  int directoryCalls = 0;
  FilePickerResult? filePickResult;
  int pickCalls = 0;
  FileType? lastFileType;
  List<String>? lastAllowedExtensions;

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async {
    directoryCalls++;
    return directoryResult;
  }

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    pickCalls++;
    lastFileType = type;
    lastAllowedExtensions = allowedExtensions;
    return filePickResult;
  }
}

/// 注入 FilePicker 平台桩并登记恢复（同既有测试的桩模式）
void _useFakeFilePicker(FilePicker fake) {
  FilePicker? original;
  var initialized = false;
  try {
    original = FilePicker.platform;
    initialized = true;
  } catch (_) {
    // 宿主未初始化时回退 FilePickerIO
  }
  FilePicker.platform = fake;
  addTearDown(
    () => FilePicker.platform = initialized ? original! : FilePickerIO(),
  );
}

void main() {
  setUpAll(registerFallbacks);

  setUp(() {
    AppStrings.setLocale('zh');
    LocalBackupService.resetForTest();
  });

  tearDown(LocalBackupService.resetForTest);

  Future<void> pumpOnboarding(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
    BookApi? api,
    Future<String> Function(String path)? assetLoader,
  }) async {
    SharedPreferences.setMockInitialValues({'app_locale': 'zh', ...prefs});
    final bookApi = api ?? MockBookApi();
    final container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(bookApi)],
    );
    addTearDown(container.dispose);
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // 缺省注入空资产桩：真实 rootBundle 读取在 FakeAsync 下会挂起并污染
    // 跨用例缓存；隐私内容用例显式传真实 loader。
    final loader = assetLoader ?? (String _) async => '';
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          initialRoute: AppRoutes.onboarding,
          routes: {
            '/': (_) =>
                const Scaffold(body: Center(child: Text('home-marker'))),
            AppRoutes.onboarding: (_) => OnboardingScreen(assetLoader: loader),
          },
        ),
      ),
    );
    await tester.pump();
    // 真实资产读取（rootBundle）与文件/通道异步需放行真实事件循环
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapNext(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('onboardingNextButton')));
    await tester.pumpAndSettle();
  }

  double? progressOf(WidgetTester tester) => tester
      .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
      .value;

  /// 推进真实事件循环直到目标出现（进度框/文件 IO 场景不能用 pumpAndSettle）
  Future<void> pumpUntilFound(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 400; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
  }

  Future<void> settleRealAsync(WidgetTester tester, {int cycles = 20}) async {
    for (var i = 0; i < cycles; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
    }
  }

  Set<String> tempArtifacts(String prefix) {
    String nameOf(FileSystemEntity entity) {
      final segments = entity.uri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .toList();
      return segments.isEmpty ? '' : segments.last;
    }

    return Directory.systemTemp
        .listSync()
        .map(nameOf)
        .where((name) => name.startsWith(prefix))
        .toSet();
  }

  Future<void> waitForTempCleaned(
    WidgetTester tester,
    Set<String> before,
  ) async {
    for (var i = 0; i < 400; i++) {
      if (tempArtifacts('legado_webdav_restore_').difference(before).isEmpty) {
        return;
      }
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
    }
    fail('远端恢复临时目录未清理');
  }

  /// 恢复流程测试用 FakeServersRustApi 默认桩（设置页恢复测试同款）
  FakeServersRustApi newRestoreApi() {
    final api = FakeServersRustApi();
    when(() => api.getConfig(any())).thenAnswer((_) async => null);
    when(() => api.getBooks()).thenAnswer((_) async => <Book>[]);
    when(
      () => api.getBookSources(),
    ).thenAnswer((_) async => <BookSource>[]);
    when(() => api.setConfig(any(), any())).thenAnswer((_) async {});
    when(
      () => api.restore(any(), password: any(named: 'password')),
    ).thenAnswer((_) async => RestoreSummary.empty);
    when(() => api.backupInspect(any())).thenAnswer(
      (_) async => const BackupInspectInfo(
        format: BackupFormat.json,
        passwordRequired: false,
        passwordProtectedFiles: [],
      ),
    );
    return api;
  }

  const webDavPrefs = <String, Object>{
    'sync_webdav_url': 'https://dav.example.com/',
    'sync_webdav_username': 'u',
    'sync_webdav_password': 'p',
  };

  Finder dialogButton(String label) =>
      find.descendant(of: find.byType(AlertDialog), matching: find.text(label));

  testWidgets('四页顺序与进度条：隐私→WebDAV→文件夹→主题，进度逐页递增', (tester) async {
    await pumpOnboarding(tester);

    expect(find.text(AppStrings.onboardingTitleWelcome), findsOneWidget);
    expect(find.text(AppStrings.onboardingSummaryWelcome), findsOneWidget);
    expect(find.text(AppStrings.onboardingNextAgree), findsOneWidget);
    expect(progressOf(tester), 0.0);

    await tapNext(tester);
    expect(find.text(AppStrings.onboardingTitleBackup), findsOneWidget);
    expect(find.text(AppStrings.onboardingSummaryBackup), findsOneWidget);
    expect(find.text(AppStrings.onboardingNextStep), findsOneWidget);
    expect(progressOf(tester), 0.25);

    await tapNext(tester);
    expect(find.text(AppStrings.onboardingTitleBookFolder), findsOneWidget);
    expect(find.text(AppStrings.onboardingSummaryBookFolder), findsOneWidget);
    expect(find.text(AppStrings.onboardingNextStep), findsOneWidget);
    expect(progressOf(tester), 0.5);

    await tapNext(tester);
    expect(find.text(AppStrings.onboardingTitleTheme), findsOneWidget);
    expect(find.text(AppStrings.onboardingSummaryTheme), findsOneWidget);
    expect(find.text(AppStrings.onboardingNextDone), findsOneWidget);
    expect(progressOf(tester), 0.75);
  });

  testWidgets('第 1 页隐私页渲染本地隐私政策与免责声明 Markdown', (tester) async {
    await pumpOnboarding(
      tester,
      assetLoader: (path) => rootBundle.loadString(path),
    );

    expect(find.text(AppStrings.privacyPolicy), findsOneWidget);
    expect(find.text(AppStrings.disclaimer), findsOneWidget);
    final bodies = tester
        .widgetList<MarkdownBody>(find.byType(MarkdownBody))
        .toList();
    expect(bodies.length, 2);
    expect(bodies[0].data, contains('本应用没有服务端'));
    expect(bodies[1].data, contains('免责声明'));
  });

  testWidgets('隐私资产加载失败回落空串且不崩溃', (tester) async {
    await pumpOnboarding(
      tester,
      assetLoader: (_) async => throw Exception('missing asset'),
    );

    expect(tester.takeException(), isNull);
    expect(find.text(AppStrings.privacyPolicy), findsOneWidget);
    expect(find.text(AppStrings.disclaimer), findsOneWidget);
    final bodies = tester
        .widgetList<MarkdownBody>(find.byType(MarkdownBody))
        .toList();
    expect(bodies.length, 2);
    expect(bodies.every((b) => b.data.isEmpty), isTrue);
  });

  testWidgets('逐页前进至末页点完成进入主界面', (tester) async {
    await pumpOnboarding(tester);

    await tapNext(tester);
    await tapNext(tester);
    await tapNext(tester);
    expect(find.text(AppStrings.onboardingTitleTheme), findsOneWidget);

    await tapNext(tester);
    expect(find.text('home-marker'), findsOneWidget);
    expect(find.text(AppStrings.onboardingTitleTheme), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PrefKeys.firstOpen), isFalse);
  });

  testWidgets('第 1 页按系统返回键退出应用，其余页返回上一页', (tester) async {
    final platformCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          platformCalls.add(call);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await pumpOnboarding(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      platformCalls.where((c) => c.method == 'SystemNavigator.pop'),
      hasLength(1),
      reason: '第 1 页按返回键退出应用',
    );
    expect(find.text(AppStrings.onboardingTitleWelcome), findsOneWidget);

    await tapNext(tester);
    expect(find.text(AppStrings.onboardingTitleBackup), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.onboardingTitleWelcome), findsOneWidget);
    expect(
      platformCalls.where((c) => c.method == 'SystemNavigator.pop'),
      hasLength(1),
      reason: '非首页返回不应退出应用',
    );

    await tapNext(tester);
    await tapNext(tester);
    expect(find.text(AppStrings.onboardingTitleBookFolder), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.onboardingTitleBackup), findsOneWidget);
  });

  testWidgets('第 2 页保存 WebDAV 配置并测试连接失败时提示', (tester) async {
    HttpOverrides.global = _OfflineHttpOverrides();
    addTearDown(() => HttpOverrides.global = null);
    final api = MockBookApi();
    await pumpOnboarding(
      tester,
      api: api,
      prefs: {
        'sync_webdav_url': 'https://dav.example.com/',
        'sync_webdav_username': 'old-user',
        'sync_webdav_password': 'old-pass',
        PrefKeys.localPassword: 'old-pwd',
      },
    );
    await tapNext(tester);

    final urlField = tester.widget<TextField>(
      find.byKey(const ValueKey('onboardingWebDavUrlField')),
    );
    final accountField = tester.widget<TextField>(
      find.byKey(const ValueKey('onboardingWebDavAccountField')),
    );
    final passwordField = tester.widget<TextField>(
      find.byKey(const ValueKey('onboardingWebDavPasswordField')),
    );
    final localPasswordField = tester.widget<TextField>(
      find.byKey(const ValueKey('onboardingLocalPasswordField')),
    );
    expect(urlField.controller!.text, 'https://dav.example.com/');
    expect(accountField.controller!.text, 'old-user');
    expect(passwordField.controller!.text, 'old-pass');
    expect(localPasswordField.controller!.text, 'old-pwd');

    await tester.enterText(
      find.byKey(const ValueKey('onboardingWebDavAccountField')),
      'new-user',
    );
    await tester.enterText(
      find.byKey(const ValueKey('onboardingWebDavPasswordField')),
      'new-pass',
    );
    await tester.tap(find.byKey(const ValueKey('onboardingSaveWebDavButton')));
    await tester.pumpAndSettle();

    expect(find.textContaining('WebDavError'), findsOneWidget);
    final saved = await WebDavServerService(api: api).loadSyncServer();
    expect(saved.url, 'https://dav.example.com/');
    expect(saved.username, 'new-user');
    expect(saved.password, 'new-pass');
  });

  testWidgets('第 2 页保存 WebDAV 配置并测试连接成功：配置已保存且不弹错误提示', (tester) async {
    // 参考版 SaveAndTestWebDav 仅在失败时 toast（test() 返回结果不提示），
    // 成功分支无成功文案；本用例钉住「真实发起探测 + 配置落库 + 不误报失败」。
    final stubClient = _StubHttpClient(207);
    HttpOverrides.global = _StubHttpOverrides(stubClient);
    addTearDown(() => HttpOverrides.global = null);
    final api = MockBookApi();
    await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
    await tapNext(tester);

    await tester.enterText(
      find.byKey(const ValueKey('onboardingWebDavAccountField')),
      'new-user',
    );
    await tester.enterText(
      find.byKey(const ValueKey('onboardingWebDavPasswordField')),
      'new-pass',
    );
    await tester.tap(find.byKey(const ValueKey('onboardingSaveWebDavButton')));
    // 探测经 package:http → dart:io 真实异步链，需放行真实事件循环
    await settleRealAsync(tester);
    await tester.pumpAndSettle();

    expect(stubClient.openUrlCalls, 1, reason: '已真实发起 PROPFIND 探测');
    expect(
      find.textContaining('WebDavError'),
      findsNothing,
      reason: '连接成功不应弹出失败提示',
    );
    final saved = await WebDavServerService(api: api).loadSyncServer();
    expect(saved.url, 'https://dav.example.com/');
    expect(saved.username, 'new-user');
    expect(saved.password, 'new-pass');
    final saveButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('onboardingSaveWebDavButton')),
    );
    expect(saveButton.onPressed, isNotNull, reason: '测试结束后按钮恢复可用');
  });

  testWidgets('第 2 页本地密码输入即时保存到设置项', (tester) async {
    await pumpOnboarding(tester);
    await tapNext(tester);

    await tester.enterText(
      find.byKey(const ValueKey('onboardingLocalPasswordField')),
      'abc123',
    );
    await tester.pump();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PrefKeys.localPassword), 'abc123');
  });

  testWidgets('第 3 页选择文件夹后写入 defaultBookTreeUri', (tester) async {
    final fake = _RecordingFilePicker();
    _useFakeFilePicker(fake);
    await pumpOnboarding(tester);
    await tapNext(tester);
    await tapNext(tester);

    expect(find.text(AppStrings.welcomeBookFolderNotSelected), findsOneWidget);
    fake.directoryResult = '/storage/books';
    await tester.tap(find.byKey(const ValueKey('onboardingSelectFolderButton')));
    await tester.pumpAndSettle();

    expect(fake.directoryCalls, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PrefKeys.defaultBookTreeUri), '/storage/books');
    expect(find.text('/storage/books'), findsOneWidget);
  });

  testWidgets('第 4 页选择主题样式后写入设置', (tester) async {
    await pumpOnboarding(tester);
    await tapNext(tester);
    await tapNext(tester);
    await tapNext(tester);

    await tester.tap(find.text(AppStrings.themeDark));
    await tester.pumpAndSettle();
    final service = SettingsService();
    expect(await service.getThemeMode(), ThemeMode.dark);

    await tester.ensureVisible(find.text('黑白'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('黑白'));
    await tester.pumpAndSettle();
    expect(await service.getPaletteId(), 'wh');
  });

  group('第 2 页恢复流程', () {
    testWidgets('获取远端列表失败弹出错误对话框，确认后进入本地恢复文件选择', (tester) async {
      final api = newRestoreApi();
      when(() => api.webdavListDir(any(), '')).thenThrow(Exception('网络错误'));
      final picker = _RecordingFilePicker();
      _useFakeFilePicker(picker);
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await tester.pumpAndSettle();

      expect(find.textContaining('WebDavError'), findsOneWidget);
      expect(find.textContaining('网络错误'), findsOneWidget);
      expect(find.textContaining('将从本地备份恢复'), findsOneWidget);
      expect(find.text(AppStrings.restore), findsWidgets);

      await tester.tap(
        find.byKey(const ValueKey('onboardingRestoreErrorConfirm')),
      );
      await tester.pumpAndSettle();
      expect(picker.pickCalls, 1, reason: '确认后进入从本地备份恢复的文件选择');
      expect(picker.lastFileType, FileType.custom);
      expect(picker.lastAllowedExtensions, ['json', 'zip']);
    });

    testWidgets('远端备份列表为空给出提示对话框', (tester) async {
      final api = newRestoreApi();
      when(() => api.webdavListDir(any(), '')).thenAnswer((_) async => '[]');
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await tester.pumpAndSettle();

      expect(find.textContaining('WebDavError'), findsOneWidget);
      expect(
        find.textContaining(AppStrings.webdavNoRemoteBackup),
        findsOneWidget,
      );
    });

    testWidgets('选择远端备份后调用恢复并提示成功，停留在第 2 页', (tester) async {
      final api = newRestoreApi();
      const backupName = 'backup_20261228_120000_000.json';
      when(() => api.webdavListDir(any(), '')).thenAnswer(
        (_) async => jsonEncode([
          {
            'name': backupName,
            'last_modified': '',
            'is_dir': false,
          },
        ]),
      );
      when(() => api.webdavDownloadFile(any(), any(), any())).thenAnswer((
        invocation,
      ) async {
        final localPath = invocation.positionalArguments[2] as String;
        await File(localPath).writeAsString('{}');
      });
      final beforeTemp = tempArtifacts('legado_webdav_restore_');
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await pumpUntilFound(tester, find.text(AppStrings.selectRemoteBackup));
      await tester.pumpAndSettle();

      await tester.tap(find.text(backupName));
      await pumpUntilFound(tester, find.text(AppStrings.restoreSuccess));
      expect(find.text(AppStrings.restoreSuccess), findsOneWidget);
      verify(
        () => api.webdavDownloadFile(any(), backupName, any()),
      ).called(1);
      verify(() => api.restore(any(), password: null)).called(1);
      expect(
        find.text(AppStrings.onboardingTitleBackup),
        findsOneWidget,
        reason: '恢复完成后停留在引导第 2 页',
      );
      await waitForTempCleaned(tester, beforeTemp);
    });

    testWidgets('恢复期间显示可取消进度框，取消后丢弃结果不调用恢复', (tester) async {
      final api = newRestoreApi();
      const backupName = 'backup_20261228_120000_000.json';
      when(() => api.webdavListDir(any(), '')).thenAnswer(
        (_) async => jsonEncode([
          {
            'name': backupName,
            'last_modified': '',
            'is_dir': false,
          },
        ]),
      );
      final downloadGate = Completer<void>();
      when(() => api.webdavDownloadFile(any(), any(), any())).thenAnswer((
        invocation,
      ) async {
        await downloadGate.future;
        final localPath = invocation.positionalArguments[2] as String;
        await File(localPath).writeAsString('{}');
      });
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await pumpUntilFound(tester, find.text(AppStrings.selectRemoteBackup));
      await tester.pumpAndSettle();

      await tester.tap(find.text(backupName));
      await pumpUntilFound(tester, find.text(AppStrings.webdavRestoring));
      expect(
        find.byKey(const ValueKey('onboardingBusyCancelButton')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('onboardingBusyCancelButton')));
      await tester.pumpAndSettle();
      expect(find.text(AppStrings.webdavRestoring), findsNothing);
      expect(
        find.byKey(const ValueKey('onboardingBusyCancelButton')),
        findsNothing,
      );

      downloadGate.complete();
      await settleRealAsync(tester);
      verifyNever(
        () => api.restore(any(), password: any(named: 'password')),
      );
      expect(find.text(AppStrings.restoreSuccess), findsNothing);
    });

    testWidgets('恢复阶段开始后不可取消：取消按钮消失、遮罩与返回键不关闭，完成后提示成功并记录已处理', (
      tester,
    ) async {
      final api = newRestoreApi();
      const backupName = 'backup_20261228_120000_000.json';
      when(() => api.webdavListDir(any(), '')).thenAnswer(
        (_) async => jsonEncode([
          {
            'name': backupName,
            'last_modified': '',
            'is_dir': false,
          },
        ]),
      );
      when(() => api.webdavDownloadFile(any(), any(), any())).thenAnswer((
        invocation,
      ) async {
        final localPath = invocation.positionalArguments[2] as String;
        await File(localPath).writeAsString('{}');
      });
      final restoreGate = Completer<void>();
      final restoreStarted = Completer<void>();
      when(
        () => api.restore(any(), password: any(named: 'password')),
      ).thenAnswer((_) async {
        if (!restoreStarted.isCompleted) restoreStarted.complete();
        await restoreGate.future;
        return RestoreSummary.empty;
      });
      final beforeTemp = tempArtifacts('legado_webdav_restore_');
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await pumpUntilFound(tester, find.text(AppStrings.selectRemoteBackup));
      await tester.pumpAndSettle();
      await tester.tap(find.text(backupName));

      // 等待恢复阶段真正开始（api.restore 已被调用）
      for (var i = 0; i < 400 && !restoreStarted.isCompleted; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
      }
      expect(restoreStarted.isCompleted, isTrue, reason: '恢复阶段应已开始');
      await tester.pump();

      expect(find.text(AppStrings.webdavRestoring), findsOneWidget);
      expect(
        find.byKey(const ValueKey('onboardingBusyCancelButton')),
        findsNothing,
        reason: '恢复阶段已锁定，不再显示取消按钮',
      );

      // 点击遮罩不应关闭进度框
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      expect(
        find.text(AppStrings.webdavRestoring),
        findsOneWidget,
        reason: '恢复阶段点击遮罩不得关闭进度框',
      );

      // 系统返回键不应关闭进度框
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(
        find.text(AppStrings.webdavRestoring),
        findsOneWidget,
        reason: '恢复阶段系统返回键不得关闭进度框',
      );

      restoreGate.complete();
      await pumpUntilFound(tester, find.text(AppStrings.restoreSuccess));
      // 放行进度框退场动画后再断言已关闭
      await tester.pumpAndSettle();
      expect(find.text(AppStrings.restoreSuccess), findsOneWidget);
      expect(find.text(AppStrings.webdavRestoring), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      final expectedSeen = DateTime(
        2026,
        12,
        28,
        12,
        0,
        0,
      ).millisecondsSinceEpoch;
      expect(
        prefs.getInt(PrefKeys.lastSeenRemoteBackupMtime),
        greaterThanOrEqualTo(expectedSeen),
        reason: '恢复成功后应记录这份远端备份已处理',
      );
      expect(
        find.text(AppStrings.onboardingTitleBackup),
        findsOneWidget,
        reason: '恢复完成后停留在引导第 2 页',
      );
      await waitForTempCleaned(tester, beforeTemp);
    });

    testWidgets('远端恢复遇到需要密码的备份：输错后重输正确密码恢复成功', (tester) async {
      final api = newRestoreApi();
      const backupName = 'backup_20261228_120000_000.json';
      when(() => api.webdavListDir(any(), '')).thenAnswer(
        (_) async => jsonEncode([
          {
            'name': backupName,
            'last_modified': '',
            'is_dir': false,
          },
        ]),
      );
      when(() => api.webdavDownloadFile(any(), any(), any())).thenAnswer((
        invocation,
      ) async {
        final localPath = invocation.positionalArguments[2] as String;
        await File(localPath).writeAsString('{}');
      });
      when(() => api.backupInspect(any())).thenAnswer(
        (_) async => const BackupInspectInfo(
          format: BackupFormat.json,
          passwordRequired: true,
          passwordProtectedFiles: ['servers.json'],
        ),
      );
      when(() => api.restore(any(), password: 'wrong')).thenAnswer(
        (_) async => throw Exception(
          'FFI error: Internal error: BACKUP_PASSWORD_INVALID: 备份密码错误',
        ),
      );
      when(
        () => api.restore(any(), password: 'right'),
      ).thenAnswer((_) async => RestoreSummary.empty);

      final beforeTemp = tempArtifacts('legado_webdav_restore_');
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await pumpUntilFound(tester, find.text(AppStrings.selectRemoteBackup));
      await tester.pumpAndSettle();
      await tester.tap(find.text(backupName));

      await pumpUntilFound(
        tester,
        find.text(AppStrings.webdavBackupPasswordHint),
      );
      expect(find.textContaining('服务器配置'), findsOneWidget);

      Finder passwordField() => find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );

      await tester.enterText(passwordField(), 'wrong');
      await tester.tap(dialogButton(AppStrings.confirm));
      await pumpUntilFound(tester, find.text(AppStrings.webdavWrongPassword));
      expect(find.text(AppStrings.webdavWrongPassword), findsOneWidget);
      expect(
        tester.widget<TextField>(passwordField()).controller!.text,
        'wrong',
        reason: '重试密码框保留上次输入便于修改',
      );

      await tester.enterText(passwordField(), 'right');
      await tester.tap(dialogButton(AppStrings.confirm));
      await pumpUntilFound(tester, find.text(AppStrings.restoreSuccess));
      expect(find.text(AppStrings.restoreSuccess), findsOneWidget);
      expect(find.text(AppStrings.webdavBackupPasswordHint), findsNothing);
      verify(() => api.restore(any(), password: 'wrong')).called(1);
      verify(() => api.restore(any(), password: 'right')).called(1);
      await waitForTempCleaned(tester, beforeTemp);
    });

    testWidgets('远端恢复密码连续输错达到上限（3 次）：中止恢复并提示，不再重开密码框', (
      tester,
    ) async {
      final api = newRestoreApi();
      const backupName = 'backup_20261228_120000_000.json';
      when(() => api.webdavListDir(any(), '')).thenAnswer(
        (_) async => jsonEncode([
          {
            'name': backupName,
            'last_modified': '',
            'is_dir': false,
          },
        ]),
      );
      when(() => api.webdavDownloadFile(any(), any(), any())).thenAnswer((
        invocation,
      ) async {
        final localPath = invocation.positionalArguments[2] as String;
        await File(localPath).writeAsString('{}');
      });
      when(() => api.backupInspect(any())).thenAnswer(
        (_) async => const BackupInspectInfo(
          format: BackupFormat.json,
          passwordRequired: true,
          passwordProtectedFiles: ['servers.json'],
        ),
      );
      when(
        () => api.restore(any(), password: any(named: 'password')),
      ).thenAnswer(
        (_) async => throw Exception(
          'FFI error: Internal error: BACKUP_PASSWORD_INVALID: 备份密码错误',
        ),
      );

      final beforeTemp = tempArtifacts('legado_webdav_restore_');
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await pumpUntilFound(tester, find.text(AppStrings.selectRemoteBackup));
      await tester.pumpAndSettle();
      await tester.tap(find.text(backupName));

      Finder passwordField() => find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );

      await pumpUntilFound(
        tester,
        find.text(AppStrings.webdavBackupPasswordHint),
      );
      for (var i = 0; i < 3; i++) {
        await tester.enterText(passwordField(), 'wrong$i');
        await tester.tap(dialogButton(AppStrings.confirm));
        if (i < 2) {
          await pumpUntilFound(
            tester,
            find.text(AppStrings.webdavWrongPassword),
          );
          expect(find.text(AppStrings.webdavWrongPassword), findsOneWidget);
        } else {
          await pumpUntilFound(
            tester,
            find.text(AppStrings.webdavTooManyPasswordAttempts),
          );
        }
      }

      expect(
        find.text(AppStrings.webdavTooManyPasswordAttempts),
        findsOneWidget,
      );
      expect(find.text(AppStrings.webdavBackupPasswordHint), findsNothing);
      expect(find.text(AppStrings.restoreSuccess), findsNothing);
      verify(
        () => api.restore(any(), password: any(named: 'password')),
      ).called(3);
      await waitForTempCleaned(tester, beforeTemp);
    });

    testWidgets('从本地备份恢复入口：选择文件后执行恢复并提示成功', (tester) async {
      final api = newRestoreApi();
      when(() => api.webdavListDir(any(), '')).thenThrow(Exception('网络错误'));
      when(() => api.backupInspect(any())).thenAnswer(
        (_) async => const BackupInspectInfo(
          format: BackupFormat.zip,
          passwordRequired: false,
          passwordProtectedFiles: [],
        ),
      );
      final picker = _RecordingFilePicker();
      _useFakeFilePicker(picker);
      const localPath = '/tmp/legado_backup_local.zip';
      picker.filePickResult = FilePickerResult([
        PlatformFile(
          name: 'legado_backup_local.zip',
          size: 0,
          path: localPath,
        ),
      ]);
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await tester.pumpAndSettle();
      expect(find.textContaining('WebDavError'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('onboardingRestoreErrorConfirm')),
      );
      await pumpUntilFound(tester, find.text(AppStrings.restoreSuccess));
      expect(find.text(AppStrings.restoreSuccess), findsOneWidget);
      expect(picker.pickCalls, 1);
      expect(picker.lastAllowedExtensions, ['json', 'zip']);
      verify(() => api.restore(localPath, password: null)).called(1);
      expect(find.text(AppStrings.onboardingTitleBackup), findsOneWidget);
    });

    testWidgets('本地恢复需要密码时弹出备份密码框，取消后不调用 restore', (tester) async {
      final api = newRestoreApi();
      when(() => api.webdavListDir(any(), '')).thenThrow(Exception('网络错误'));
      when(() => api.backupInspect(any())).thenAnswer(
        (_) async => const BackupInspectInfo(
          format: BackupFormat.zip,
          passwordRequired: true,
          passwordProtectedFiles: ['servers.json'],
        ),
      );
      final picker = _RecordingFilePicker();
      _useFakeFilePicker(picker);
      picker.filePickResult = FilePickerResult([
        PlatformFile(
          name: 'legado_backup_encrypted.zip',
          size: 0,
          path: '/tmp/legado_backup_encrypted.zip',
        ),
      ]);
      await pumpOnboarding(tester, api: api, prefs: webDavPrefs);
      await tapNext(tester);
      await tester.tap(find.byKey(const ValueKey('onboardingRestoreButton')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('onboardingRestoreErrorConfirm')),
      );
      await pumpUntilFound(
        tester,
        find.text(AppStrings.webdavBackupPasswordHint),
      );
      expect(find.textContaining('服务器配置'), findsOneWidget);

      await tester.tap(dialogButton(AppStrings.cancel));
      await tester.pumpAndSettle();
      verifyNever(
        () => api.restore(any(), password: any(named: 'password')),
      );
      expect(find.text(AppStrings.onboardingTitleBackup), findsOneWidget);
    });
  });
}
