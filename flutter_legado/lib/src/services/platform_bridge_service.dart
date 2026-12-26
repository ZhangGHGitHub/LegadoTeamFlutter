import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    show ProviderContainer, ProviderScope;
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../bridge/ffi/ffi.dart' show webviewSubmitResultWithMeta;
import '../l10n/app_strings.dart';
import '../models/models.dart';
import '../providers/privacy/privacy_content_notifier.dart';
import '../providers/privacy/privacy_notifier.dart';
import '../providers/ui_settings/ui_settings_notifier.dart';
import '../routes.dart';
import '../utils/private_book_access.dart';
import '../utils/video_play_utils.dart';
import '../utils/webview_support.dart';
import '../widgets/open_url_confirm_dialog.dart';
import 'deep_link_service.dart';
import 'platform_channel.dart';
import 'source_browser_block.dart';
import 'video_float_window.dart';

/// webView 类载荷执行结果：结果串 + WebView 侧域 cookie 回流（项 B/B1）
///
/// [cookiesJson] 为 JSON 对象：域键或 http(s) URL → `k1=v1; k2=v2`
/// cookie 串；空串表示无回流（Rust 侧按旧 `submitWebviewResult`
/// 语义唤醒等待方，不做 cookie 持久化）。
///
/// 批2a（加法式）：[finalUrl] / [isRedirect] 携带重定向/导航后的最终 URL
/// 与重定向标记（对齐上游 `StrResponse.url` / `priorResponse.isRedirect`），
/// 供 URL 选项 `webView=true` 请求链作重定向后基准 URL；缺省空串 / false
/// = 无元信息（旧语义，Rust 侧回退请求 URL）。
class WebViewEvalOutcome {
  const WebViewEvalOutcome(
    this.result,
    this.cookiesJson, {
    this.finalUrl = '',
    this.isRedirect = false,
  });

  /// 真实执行结果串（或 `[ERROR] ...` / 空串）
  final String result;

  /// 域 cookie 回流 JSON（`{"<url>": "k=v; k2=v2"}`），空串 = 无
  final String cookiesJson;

  /// 重定向/导航后的最终 URL（空串 = 未回传；批2a 加法式）
  final String finalUrl;

  /// 是否发生重定向/页面跳转（批2a 加法式，对齐上游
  /// `priorResponse.isRedirect`）
  final bool isRedirect;

  /// 是否携带元信息（finalUrl 非空或 isRedirect 为真）；true 时回传走
  /// FFI `webviewSubmitResultWithMeta`（契约 §2.3 纯 FFI 登记行）
  bool get hasMeta => finalUrl.isNotEmpty || isRedirect;
}

/// Rust 平台桥接载荷拦截执行服务（Task #114 批次2 跨轨管线③） — QoderCN
///
/// Rust 侧 `legado-js/src/host_api/platform.rs` 对 7 个平台交互 API 返回
/// 结构化 JSON 桥接载荷（无头运行时无法执行真实 WebView / Intent）：
///
/// | JS API | action | 语义 |
/// |---|---|---|
/// | webView | `webView` | 加载页面执行 JS，返回执行结果 |
/// | webViewGetSource | `webViewGetSource` | 嗅探匹配 sourceRegex 的资源 URL |
/// | webViewGetOverrideUrl | `webViewGetOverrideUrl` | 拦截匹配正则的跳转 URL |
/// | showBrowser | `openBrowser` | 应用内浏览器打开 |
/// | startBrowser | `startBrowser` | 外部浏览器打开 |
/// | openUrl | `openUrl` | 打开 URL（内置/外部） |
/// | openVideoPlayer | `openVideoPlayer` | 拉起视频播放器 |
///
/// # 拦截通道与回传机制
///
/// Rust 侧这些 API 将载荷作为 JS 调用返回值**同步返回**（无独立事件流、
/// 无等待回传通道，与验证码通道 Task #90 的挂起模式不同）。载荷因此随
/// FFI 解析类调用（webbook*/explore/reader/login/jsEval 等）的结果字符串
/// 抵达 Flutter 侧。本服务提供两个入口：
///
/// 1. [interceptResult]：FFI 结果管线拦截点。结果整体恰为桥接载荷时：
///    - 结果类 action（webView/webViewGetSource/webViewGetOverrideUrl）：
///      用真实 WebView 执行并以**真实结果替换载荷原样回传**，保持 Kotlin
///      `BackstageWebView` 同步取数语义（书源规则中此类调用通常即终端表达式）；
///    - 动作类 action（openBrowser/startBrowser/openUrl/openVideoPlayer）：
///      异步拉起 UI 动作，结果返回空串（Kotlin 对应 API 无有效返回值）。
/// 2. [dispatchPayload]：供任意持有载荷 Map 的调用方直接分发执行。
///
/// # 平台降级
///
/// webview_flutter 现依赖栈仅覆盖 Android / iOS / macOS（pubspec.lock 无
/// Windows/Linux 实现），结果类 action 在桌面端返回 `[ERROR] ...`（沿用
/// Rust 验证码通道的错误串约定）；动作类 action 的内置浏览器在桌面端由
/// BrowserScreen 自身降级为 url_launcher 方案。
class PlatformBridgeService {
  PlatformBridgeService._();

  /// 全局单例（服务层无依赖注入，对齐 CrashLogService 模式）
  static final PlatformBridgeService instance = PlatformBridgeService._();

  /// 全局 Navigator Key：服务层无 BuildContext，经此分发页面跳转 / SnackBar。
  ///
  /// 由 MaterialApp.navigatorKey 装配（见 app.dart）。
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>(debugLabel: 'platformBridge');

  /// Rust 侧 7 个桥接 action 的合法取值（openBrowser 对应 JS API showBrowser）
  /// 另含 SourceLoginJsExtensions 中途 UI（callBackBtn 会话回放）
  static const Set<String> supportedActions = {
    'webView',
    'webViewGetSource',
    'webViewGetOverrideUrl',
    'openBrowser',
    'startBrowser',
    'openUrl',
    'openVideoPlayer',
    'refreshBookInfo',
    'refreshBookToc',
    'refreshContent',
    'copyText',
    'clearTtsCache',
  };

  /// 中途 UI 刷新总线：详情/目录/正文页订阅后重载
  static final ValueNotifier<String?> refreshSignal = ValueNotifier<String?>(null);

  /// 页面加载 / 嗅探总超时（对齐 Kotlin BackstageWebView withTimeout 60s）
  static const Duration _webViewTimeout = Duration(seconds: 60);

  /// B2 eval 重试阶梯（对齐 Kotlin RETRY_LADDER_MS，可配置常量）：
  /// [200,400,600,800,1000]ms 循环
  static const List<int> _webViewRetryLadderMs = [200, 400, 600, 800, 1000];

  /// B2 最大重试次数（对齐 Kotlin MAX_EVAL_RETRIES：30 次，累计阶梯
  /// ≤18s，总预算受 [_webViewTimeout]=60s 约束）
  static const int _webViewMaxEvalRetries = 30;

  /// B2 挑战签名（对齐 Kotlin CHALLENGE_SIGNATURES，可配置常量）：
  /// WAF 挑战页标志（AcWScV2 校验 / setCookie 写入 / 验证中提示），
  /// eval 结果命中即按阶梯重试
  static const List<String> _webViewChallengeSignatures = [
    'acw_sc__v2',
    'setCookie',
    '正在验证',
  ];

  /// 当前平台是否具备真实 WebView 能力（统一判定见 [isWebViewPlatformSupported]）
  bool get _webViewSupported => isWebViewPlatformSupported;

  NavigatorState? get _navigator => navigatorKey.currentState;

  // ========== 拦截入口 ==========

  /// 判定字符串是否整体为一个平台桥接载荷
  ///
  /// 仅当 trim 后可解析为 JSON 对象且 `action` 属于 [supportedActions] 时成立；
  /// 嵌入在更大结果中的载荷不触发（结构化结果无法安全回填）。
  bool isPlatformBridgePayload(String? raw) => parsePayload(raw) != null;

  /// 解析桥接载荷；非载荷返回 null
  Map<String, dynamic>? parsePayload(String? raw) {
    final text = raw?.trim() ?? '';
    if (text.isEmpty || !text.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic> &&
          supportedActions.contains(decoded['action'])) {
        return decoded;
      }
    } catch (_) {
      // 非 JSON：正常解析结果，忽略
    }
    return null;
  }

  /// FFI 结果管线拦截点：载荷则执行并回传真实结果，否则原样返回
  ///
  /// 供 [RustApi] 解析类方法包装返回值使用；内部异常全捕获，
  /// 任何失败均不抛出、退化为返回原文（保证既有链路不因桥接中断）。
  Future<String> interceptResult(String raw) async {
    final payload = parsePayload(raw);
    if (payload == null) return raw;
    try {
      return await dispatchPayload(payload);
    } catch (e, stack) {
      debugPrint('[PlatformBridge] 执行载荷失败：$e\n$stack');
      return raw;
    }
  }

  /// 分发执行一个桥接载荷，返回应回传给 Rust 调用链的结果字符串
  ///
  /// - 结果类 action：真实 WebView 执行结果（或 `[ERROR] ...`）
  /// - 动作类 action：空串（fire-and-forget，UI 动作已异步拉起）
  Future<String> dispatchPayload(Map<String, dynamic> payload) async {
    final action = (payload['action'] ?? '').toString();
    debugPrint('[PlatformBridge] 拦截动作：$action');
    switch (action) {
      case 'webView':
      case 'webViewGetSource':
      case 'webViewGetOverrideUrl':
        return _runWebViewAction(action, payload);
      case 'openBrowser':
        _showBrowser(
          url: (payload['url'] ?? '').toString(),
          html: (payload['html'] ?? '').toString(),
        );
        return '';
      case 'startBrowser':
        _startBrowser(
          url: (payload['url'] ?? '').toString(),
          title: (payload['title'] ?? '').toString(),
          html: (payload['html'] ?? '').toString(),
        );
        return '';
      case 'openUrl':
        _openUrl(
          url: (payload['url'] ?? '').toString(),
          mimeType: (payload['mimeType'] ?? '').toString(),
        );
        return '';
      case 'openVideoPlayer':
        await _openVideoPlayer(
          url: (payload['url'] ?? '').toString(),
          title: (payload['title'] ?? '').toString(),
          isFloat: payload['isFloat'] == true,
          // [P2-7] Rust 侧在书籍流程内附带 bookUrl（flow scope）；缺省时
          // 由 [_openVideoPlayer] 退化到页面上下文/会话解锁判定
          bookUrl: (payload['bookUrl'] ?? '').toString(),
        );
        return '';
      case 'refreshBookInfo':
        refreshSignal.value = 'bookInfo';
        // 触发监听：同一值时 ValueNotifier 不通知，强制抖动
        refreshSignal.value = null;
        refreshSignal.value = 'bookInfo';
        return '';
      case 'refreshBookToc':
        refreshSignal.value = 'bookToc';
        refreshSignal.value = null;
        refreshSignal.value = 'bookToc';
        return '';
      case 'refreshContent':
        refreshSignal.value = 'content';
        refreshSignal.value = null;
        refreshSignal.value = 'content';
        return '';
      case 'copyText':
        final text = (payload['text'] ?? '').toString();
        if (text.isNotEmpty) {
          await Clipboard.setData(ClipboardData(text: text));
          _showSnackBar(AppStrings.copiedLabel);
        }
        return '';
      case 'clearTtsCache':
        // TTS 缓存目录由 RustApi 初始化；此处仅提示（对齐 toast 成功）
        _showSnackBar(AppStrings.ttsCacheCleared);
        return '';
      case 'toast':
        // java.toast 可见提示（对齐原版 appCtx.toastOnUi；登录表单
        // 「正在登录/登录成功/请先填写账号密码」等消息）— DeepSeek Harness + UI
        _showSnackBar((payload['message'] ?? '').toString());
        return '';
      case 'longToast':
        // java.longToast 长停留提示（对齐原版 longToastOnUi）
        _showSnackBar(
          (payload['message'] ?? '').toString(),
          duration: const Duration(seconds: 5),
        );
        return '';
      default:
        return '';
    }
  }

  /// 回放 callBackBtn 中途 UI 动作队列
  Future<void> dispatchActions(Iterable<dynamic> actions) async {
    for (final raw in actions) {
      if (raw is! Map) continue;
      final payload = Map<String, dynamic>.from(raw);
      try {
        await dispatchPayload(payload);
      } catch (e, stack) {
        debugPrint('[PlatformBridge] 回放动作失败：$e\n$stack');
      }
    }
  }

  /// 分发执行 webView 类载荷，返回结果串 + 域 cookie 回流（项 B/B1）
  ///
  /// 供 WebViewBridgeListener 调 FFI `webviewSubmitResultWithCookies`
  /// 回传使用；动作类 action 的 cookie 回流恒为空串（语义同
  /// [dispatchPayload] 的返回值）。
  Future<WebViewEvalOutcome> dispatchPayloadWithCookies(
    Map<String, dynamic> payload,
  ) async {
    final action = (payload['action'] ?? '').toString();
    switch (action) {
      case 'webView':
      case 'webViewGetSource':
      case 'webViewGetOverrideUrl':
        return _runWebViewOutcome(action, payload);
      default:
        return WebViewEvalOutcome(await dispatchPayload(payload), '');
    }
  }

  // ========== 结果类 action：真实 WebView 执行（对齐 Kotlin BackstageWebView） ==========

  /// 执行 webView / webViewGetSource / webViewGetOverrideUrl（返回结果串）
  Future<String> _runWebViewAction(
    String action,
    Map<String, dynamic> payload,
  ) async =>
      (await _runWebViewOutcome(action, payload)).result;

  /// 执行 webView 类 action，返回结果串 + WebView 侧域 cookie 回流（项 B/B1）
  ///
  /// - Android 原生 backstageEval：Kotlin 侧返回 cookie 回流信封
  ///   （`CookieManager` 按 finalUrl 读取，见 [WebViewBridge.buildEnvelope]）；
  /// - Flutter 回退路径：`document.cookie` 尽力读取（非 HttpOnly 子集），
  ///   仅 webView 主路径回传，嗅探类 action 回传空串（B1 偏差，Android
  ///   真机走原生路径为主）。
  Future<WebViewEvalOutcome> _runWebViewOutcome(
    String action,
    Map<String, dynamic> payload,
  ) async {
    if (!_webViewSupported) {
      // 桌面无 WebView：返回错误串（对齐 Rust 验证码通道 [ERROR] 约定），
      // 由规则链路按失败处理（Kotlin 此路径会抛异常使规则失败）
      return WebViewEvalOutcome(
        '[ERROR] WebView 能力在当前平台不可用（仅 Android/iOS/macOS）',
        '',
      );
    }
    final url = (payload['url'] ?? '').toString();
    final html = (payload['html'] ?? '').toString();
    final js = (payload['js'] ?? '').toString();
    // 批2a（加法式）：逐请求请求头（Rust 侧已剔除 proxy 伪头、未并入属域
    // JS cookie）；Android 原生路径透传 Kotlin（loadUrl(url, headers) +
    // userAgentString），Flutter 回退路径经 loadRequest(uri, headers:)
    final headers = _headersOf(payload);
    if (url.isEmpty && html.isEmpty) return const WebViewEvalOutcome('', '');

    // Android：走原生 BackstageWebView（真实 cacheMode + java/source 注入
    // + cookie 回流信封）
    //
    // [2026-12-27 修复] 超时预算关系（原生上限 15s 的取值理由，与
    // WebViewBridge.kt companion 注释同步）：
    // - Rust 侧等待预算：搜索路径 25s（SEARCH_WEBVIEW_WAIT_TIMEOUT，单源
    //   30s）；详情/目录/正文 60s（DEFAULT_WEBVIEW_TIMEOUT）；规则级
    //   Mode.WebJs 10s（RULE_WEBVIEW_TIMEOUT）；
    // - Kotlin 原生上限 BACKSTAGE_TIMEOUT_MS=15s（加载完成轮询兜底 14s
    //   上限）→ 原生失败时本回退最迟约 15s 启动；
    // - 回退全程约 3–8s（WebView 创建 + 页面重载 + 延时等待 + eval），
    //   搜索预算 25s 仍余约 10s，回退取到的内容能在等待窗口内交回
    //   submitWebviewResultWithCookies 被使用；旧原生上限 60s ≥ 搜索
    //   预算 25s，回退永远来不及启动（孤儿重载，
    //   docs/DEBUG_20261227_SEARCH_FAILS.md §4.6 次因）。
    if (Platform.isAndroid) {
      final nativeStartMs = DateTime.now().millisecondsSinceEpoch;
      try {
        final outcome = await _nativeBackstageEval(action, payload);
        // [2026-12-27 修复] 可观测性：原生路径返回（已用时间/结果长度，
        // 不记内容；与 Kotlin 侧 WebViewBridge tag 日志相互印证）
        debugPrint(
          '[PlatformBridge] 原生 backstageEval 返回 action=$action '
          'elapsed=${DateTime.now().millisecondsSinceEpoch - nativeStartMs}ms '
          'len=${outcome.result.length}',
        );
        return outcome;
      } catch (e) {
        debugPrint(
          '[PlatformBridge] 原生 backstageEval 失败，回退 Flutter WebView：$e '
          '(elapsed=${DateTime.now().millisecondsSinceEpoch - nativeStartMs}ms)',
        );
      }
    }

    try {
      switch (action) {
        case 'webView':
          return await _webViewEval(
            url: url,
            html: html,
            js: js,
            delayMs: _delayOf(payload),
            isRule: payload['isRule'] == true,
            resultJson: (payload['result'] ?? '').toString(),
            cacheFirst: payload['cacheFirst'] == true,
            // B4：Rust 预取的属域 cookie 经 setCookie 等价预写
            cookie: (payload['cookie'] ?? '').toString(),
            // 批2a：逐请求请求头（loadRequest headers 透传）
            headers: headers,
          );
        case 'webViewGetSource':
          return WebViewEvalOutcome(
            await _webViewSniffSource(
              url: url,
              html: html,
              js: js,
              sourceRegex: (payload['sourceRegex'] ?? '').toString(),
              delayMs: _delayOf(payload),
              cacheFirst: payload['cacheFirst'] == true,
              // B4：嗅探首请求同样携带 Rust 预取的属域 cookie（对齐
              // Kotlin 原生路径 load 前逐对预写，动作无关）
              cookie: (payload['cookie'] ?? '').toString(),
              // 批2a：嗅探加载同样透传逐请求请求头
              headers: headers,
            ),
            '',
          );
        case 'webViewGetOverrideUrl':
          return WebViewEvalOutcome(
            await _webViewSniffOverrideUrl(
              url: url,
              html: html,
              js: js,
              overrideUrlRegex: (payload['overrideUrlRegex'] ?? '').toString(),
              delayMs: _delayOf(payload),
              cacheFirst: payload['cacheFirst'] == true,
              // B4：同 webViewGetSource——加载前预写属域 cookie
              cookie: (payload['cookie'] ?? '').toString(),
              // 批2a：嗅探加载同样透传逐请求请求头
              headers: headers,
            ),
            '',
          );
      }
    } catch (e) {
      debugPrint('[PlatformBridge] $action 执行失败：$e');
      return WebViewEvalOutcome('[ERROR] $action 执行失败：$e', '');
    }
    return const WebViewEvalOutcome('', '');
  }

  /// Android 原生 Backstage：LOAD_CACHE_ELSE_NETWORK + JavascriptInterface
  ///
  /// B1（加法式）：Kotlin 侧返回 cookie 回流信封（有 cookie 时）或纯结果
  /// 串（无 cookie / 旧版 Kotlin），由 [_parseBackstageEnvelope] 统一解析。
  Future<WebViewEvalOutcome> _nativeBackstageEval(
    String action,
    Map<String, dynamic> payload,
  ) async {
    final raw = await PlatformChannel.webview.invokeMethod<dynamic>(
      'backstageEval',
      <String, dynamic>{
        'action': action,
        'url': (payload['url'] ?? '').toString(),
        'html': (payload['html'] ?? '').toString(),
        'javaScript': (payload['js'] ?? '').toString(),
        'sourceRegex': (payload['sourceRegex'] ?? '').toString(),
        'overrideUrlRegex': (payload['overrideUrlRegex'] ?? '').toString(),
        'cacheFirst': payload['cacheFirst'] == true,
        'isRule': payload['isRule'] == true,
        'result': (payload['result'] ?? '').toString(),
        'delayTime': _delayOf(payload),
        'sourceKey': (payload['sourceKey'] ?? payload['tag'] ?? '').toString(),
        // B4（设计文档 §3 项 B）：Rust 按请求 URL 域预取的属域 cookie
        // 透传 Kotlin，load 前 CookieManager.setCookie 逐对预写
        'cookie': (payload['cookie'] ?? '').toString(),
        // 批2a（加法式）：逐请求请求头 JSON 对象串透传 Kotlin——
        // loadUrl(url, headerMap) + headerMap[UA] 设 userAgentString
        // （对齐参考版 BackstageWebView.kt:124-128/142）；空串 = 无
        'headers': (payload['headers'] ?? '').toString(),
      },
    );
    final (result, cookiesJson, finalUrl, isRedirect) =
        _parseBackstageEnvelope(raw);
    return WebViewEvalOutcome(
      result,
      cookiesJson,
      finalUrl: finalUrl,
      isRedirect: isRedirect,
    );
  }

  /// 解析 backstageEval 通道返回值（项 B/B1 加法式信封；批2a 增元信息键）
  ///
  /// 新版 Kotlin：信封 `{"result": string, "cookies": {url: "k=v; ..."},
  /// "final_url": string, "is_redirect": bool}`（cookies 为空且无元信息时
  /// Kotlin 侧直接回纯结果串；`final_url` / `is_redirect` 为批2a 加法式键，
  /// 旧版 Kotlin 缺键按空串 + false 处理）；旧版 Kotlin：纯结果串或
  /// 仅 `{"result","cookies"}` 信封。返回 (result, cookiesJson, finalUrl,
  /// isRedirect)；非信封值一律按纯结果处理、其余三项缺省（旧版语义保留）。
  ///
  /// 信封判定要求 `result` 值为 String（Kotlin 侧约定）：结果本身恰为
  /// 带 `result` 键的 JSON 对象串（旧版纯串形态）时不误判为信封。
  (String, String, String, bool) _parseBackstageEnvelope(Object? raw) {
    final text = _normalizeJsResult(raw);
    final trimmed = text.trim();
    if (!trimmed.startsWith('{')) return (text, '', '', false);
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic> && decoded['result'] is String) {
        final cookies = decoded['cookies'];
        final cookiesJson =
            cookies is Map && cookies.isNotEmpty ? jsonEncode(cookies) : '';
        final finalUrl = (decoded['final_url'] ?? '').toString();
        final isRedirect = decoded['is_redirect'] == true;
        return (
          decoded['result'] as String,
          cookiesJson,
          finalUrl,
          isRedirect,
        );
      }
    } catch (_) {
      // 非合法信封（如结果本身恰是对象 JSON 串但结构不符）→ 按纯结果
    }
    return (text, '', '', false);
  }

  /// delayTime 解析（毫秒；Kotlin 无 js 时默认 900ms 等待渲染）
  int _delayOf(Map<String, dynamic> payload) {
    final raw = payload['delayTime'];
    final ms = raw is int ? raw : int.tryParse('$raw') ?? 0;
    return ms < 0 ? 0 : ms;
  }

  /// 批2a（加法式）：解析载荷 `headers`（逐请求请求头 JSON 对象串）为 Map
  ///
  /// 空串 / 非法 JSON / 非对象 → 空 Map（旧载荷无此键，天然缺省）。
  /// 值一律 `toString()` 归一（Rust 侧序列化为字符串对象，防御性兜底）。
  Map<String, String> _headersOf(Map<String, dynamic> payload) {
    final raw = (payload['headers'] ?? '').toString();
    if (raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, String>{
          for (final entry in decoded.entries) '${entry.key}': '${entry.value}',
        };
      }
    } catch (_) {
      // 非法 JSON：按无附加头处理（不阻断执行）
    }
    return const {};
  }

  /// 批2a（加法式）：带元信息的执行结果回传（final_url / is_redirect）
  ///
  /// 契约 §2.3 `webviewSubmitResultWithMeta` 为纯 FFI 登记行（未封装进
  /// BookApi/MockBookApi），此处经 FRB wrapper 直调；cookie 持久化语义
  /// 同 `submitWebviewResultWithCookies`（先持久化后唤醒）。仅在
  /// [WebViewEvalOutcome.hasMeta] 为真时调用；无元信息路径仍走 BookApi
  /// `submitWebviewResultWithCookies`（保持既有抽象层不变）。
  static Future<bool> submitWebViewOutcomeWithMeta(
    String key,
    WebViewEvalOutcome outcome,
  ) {
    return webviewSubmitResultWithMeta(
      key: key,
      result: outcome.result,
      cookiesJson: outcome.cookiesJson,
      metaJson: jsonEncode(<String, Object>{
        'final_url': outcome.finalUrl,
        'is_redirect': outcome.isRedirect,
      }),
    );
  }

  /// 构建基础控制器（启用 JS，对齐 Kotlin javaScriptEnabled = true）
  WebViewController _newController() => WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted);

  /// 加载 html（优先）或 url；两者语义对齐 Kotlin loadDataWithBaseURL / loadUrl
  ///
  /// 批2a（加法式）：[headers] 为逐请求请求头（含 UA），经
  /// `loadRequest(uri, headers:)` 透传（对齐契约「Dart 回退
  /// `loadRequest(uri, headers:)`」）；html 模式无网络请求，天然不适用。
  void _load(WebViewController controller, {
    required String url,
    required String html,
    Map<String, String> headers = const {},
  }) {
    if (html.isNotEmpty) {
      final base = Uri.tryParse(url);
      controller.loadHtmlString(
        html,
        baseUrl: base != null && base.hasScheme ? url : null,
      );
    } else {
      final uri = Uri.tryParse(url);
      if (uri != null) {
        // 空 Map 与缺省语义一致（webview_flutter 4.14.1 headers 非空缺省
        // const {}），直接透传
        controller.loadRequest(uri, headers: headers);
      }
    }
  }

  /// webView：加载页面 → 延时 → 执行 JS（缺省取 outerHTML）→ 返回结果
  /// + 域 cookie 回流（B1：回退路径经 `document.cookie` 尽力读取，
  /// 仅非 HttpOnly 子集，Rust 侧按 ETLD+1 归一域键；B2：结果空/
  /// 命中挑战签名时按阶梯重试，对齐 Kotlin RETRY_LADDER_MS /
  /// CHALLENGE_SIGNATURES，总预算 ≤ [_webViewTimeout]=60s）
  ///
  /// [isRule] 对齐 Kotlin BackstageWebView.isRule：注入 `window.result`。
  /// [cacheFirst]：非 Android 回退路径无原生 cacheMode，仅日志（Android 走原生）。
  /// [cookie] B4：Rust 按请求 URL 域预取的属域 cookie（"k1=v1; k2=v2"），
  /// load 前经 WebViewCookieManager.setCookie 逐对写入原生 cookie jar，
  /// 首请求即携带会话态（等价 Kotlin CookieManager 预写）。
  /// [headers] 批2a：逐请求请求头（含 UA），url 加载经 loadRequest headers
  /// 透传；返回值携带最终 URL/重定向元信息（[WebViewEvalOutcome.hasMeta]）。
  Future<WebViewEvalOutcome> _webViewEval({
    required String url,
    required String html,
    required String js,
    required int delayMs,
    bool isRule = false,
    String resultJson = '',
    bool cacheFirst = false,
    String cookie = '',
    Map<String, String> headers = const {},
  }) async {
    if (cacheFirst) {
      debugPrint(
        '[PlatformBridge] cacheFirst=true（非 Android 回退路径无 cacheMode）',
      );
    }
    // [2026-12-27 修复] 回退已用时间锚点（完成日志用，与原生侧日志相互印证）
    final fallbackStartMs = DateTime.now().millisecondsSinceEpoch;
    final controller = _newController();
    // B4：load 前预写属域 cookie（同 _webViewSniffSource /
    // _webViewSniffOverrideUrl；cookie 与 url 同生同灭，html-only 无
    // url 时 Rust 侧恒空，天然跳过）
    await _injectDomainCookies(url: url, cookie: cookie);
    // [iOS 视角F A1] 主框架加载失败（ATS 拦截/DNS/连接/主文档 4xx-5xx）：
    // 上屏提示 + 返回显式 [ERROR]，不再在坏页面上跑 JS 把空/错误页当成功结果
    // 静默回传（用户此前只看到「正文空」）。
    // 批2a：url 加载经 loadRequest headers 透传逐请求请求头（含 UA）
    final loadFailure = await _loadAndWaitFinished(
      controller,
      url: url,
      html: html,
      headers: headers,
    );
    if (loadFailure != null) {
      debugPrint('[PlatformBridge] webView 加载失败：$loadFailure'
          '（url=$url html=${html.isNotEmpty ? '<html>' : '<空>'}）');
      _showSnackBar(AppStrings.pageLoadFailedWithReason(loadFailure));
      return WebViewEvalOutcome('[ERROR] WebView 加载失败：$loadFailure', '');
    }
    if (isRule && resultJson.isNotEmpty) {
      // resultJson 已是 Rust serde_json 字面量（对齐 GSON.toJson → window.result）
      await controller.runJavaScript('window.result = $resultJson;');
    }
    // B2：eval 重试总预算锚点（对齐 Kotlin opStartMs 的「操作开始」
    // 口径：加载 + 等待 + 重试总耗时 ≤ _webViewTimeout=60s，加载阶段
    // 另受 _loadAndWaitFinished 的 60s 超时约束）
    final opStartMs = DateTime.now().millisecondsSinceEpoch;
    // 对齐 Kotlin：无 js 时默认等待 900ms 渲染；有 js 时等待 100ms + delayTime
    final waitMs = js.isEmpty ? (delayMs > 0 ? delayMs : 900) : 100 + delayMs;
    await Future<void>.delayed(Duration(milliseconds: waitMs));
    final script =
        js.isNotEmpty ? js : 'document.documentElement.outerHTML';
    // B2：重试阶梯（对齐 Kotlin RETRY_LADDER_MS / MAX_EVAL_RETRIES /
    // CHALLENGE_SIGNATURES）：结果空（页面未就绪）或命中挑战签名
    // （WAF 挑战页标志）时按阶梯延时重试，至多 _webViewMaxEvalRetries
    // 次，间隔以剩余预算截断；最终接受点（最后一次 eval 后）再读
    // cookie，时点与 Kotlin buildEnvelope 一致且严格更新
    String result;
    for (var attempt = 0; ; attempt++) {
      result = _normalizeJsResult(
        await controller.runJavaScriptReturningResult(script),
      );
      if (!_needsWebViewRetry(result) || attempt >= _webViewMaxEvalRetries) {
        break;
      }
      final remainingMs =
          _webViewTimeout.inMilliseconds -
          (DateTime.now().millisecondsSinceEpoch - opStartMs);
      if (remainingMs <= 0) break;
      final nextDelayMs = _webViewRetryLadderMs[
              attempt % _webViewRetryLadderMs.length]
          .clamp(0, remainingMs);
      await Future<void>.delayed(Duration(milliseconds: nextDelayMs));
    }
    // B1：回退路径 cookie 尽力读取（无原生 CookieManager；document.cookie
    // 不含 HttpOnly，以当前页 URL 为键，Rust 侧归一域键后落库）
    String cookiesJson = '';
    final pageUrl = await controller.currentUrl();
    if (pageUrl != null && pageUrl.isNotEmpty) {
      try {
        final cookieStr = _normalizeJsResult(
          await controller.runJavaScriptReturningResult('document.cookie'),
        );
        if (cookieStr.isNotEmpty) {
          cookiesJson = jsonEncode(<String, String>{pageUrl: cookieStr});
        }
      } catch (e) {
        debugPrint('[PlatformBridge] document.cookie 读取失败（不影响结果）：$e');
      }
    }
    // [2026-12-27 修复] 可观测性：回退路径脚本已执行并取到结果
    //（长度/已用时间，不记内容）——与 Kotlin 侧「JS 执行返回结果」日志对应
    debugPrint(
      '[PlatformBridge] 回退 WebView JS 执行完成 len=${result.length} '
      'elapsed=${DateTime.now().millisecondsSinceEpoch - fallbackStartMs}ms',
    );
    // 批2a（加法式）：回退路径元信息——当前页 URL 即重定向/导航后的最终
    // URL（对齐 Kotlin 原生路径 wv.url 口径）；与请求 URL 不同即视为发生
    // 跳转（回退路径无 shouldOverrideUrlLoading 的 isRedirect 信号，尽力
    // 对齐；Android 真机走原生路径，元信息以 Kotlin 信封为准）
    return WebViewEvalOutcome(
      result,
      cookiesJson,
      finalUrl: pageUrl ?? '',
      isRedirect: pageUrl != null && pageUrl.isNotEmpty && pageUrl != url,
    );
  }

  /// B2 重试判定（对齐 Kotlin needsRetryResult）：结果空（页面未就绪/
  /// 外框空）或命中挑战签名（WAF 挑战页标志）
  bool _needsWebViewRetry(String text) {
    if (text.isEmpty) return true;
    for (final sig in _webViewChallengeSignatures) {
      if (text.contains(sig)) return true;
    }
    return false;
  }

  /// B4（设计文档 §3 项 B）：Rust 按请求 URL 域预取的属域 cookie
  /// （`cookies_for_url` 口径 "k1=v1; k2=v2"，无则空串）load 前逐对写入
  /// webview_flutter 原生 cookie jar——`WebViewCookieManager.setCookie`
  /// 底层即 Android `CookieManager` / iOS 全局 cookie 存储，与 Kotlin
  /// 原生路径 `CookieManager.getInstance().setCookie(url, pair)` 同一
  /// 进程级 cookie jar，首请求即携带 JS 侧会话态（对齐上游
  /// CookieManager 预写语义）。
  ///
  /// 域键取 URL host（CookieManager 首参传域或 URL 等效，Kotlin 侧
  /// 直接传 url）；cookie / url 任一为空跳过（html-only 无 url 时
  /// Rust 侧恒空，天然 no-op）；无 `=` 的坏段静默跳过（对齐
  /// CookieManager.setCookie 对畸形 cookie 串的忽略行为）。
  Future<void> _injectDomainCookies({
    required String url,
    required String cookie,
  }) async {
    if (cookie.isEmpty || url.isEmpty) return;
    final domain = Uri.tryParse(url)?.host ?? '';
    if (domain.isEmpty) return;
    final manager = WebViewCookieManager();
    for (final part in cookie.split(';')) {
      final pair = part.trim();
      if (pair.isEmpty) continue;
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      final name = pair.substring(0, eq).trim();
      final value = pair.substring(eq + 1);
      if (name.isEmpty) continue;
      await manager.setCookie(
        WebViewCookie(name: name, value: value, domain: domain),
      );
    }
  }

  /// webViewGetSource：嗅探匹配 sourceRegex 的资源 URL（尽力对齐 Kotlin
  /// SnifferWebClient.onLoadResource：Flutter 无资源加载回调，改为页面
  /// 完成后经 JS 收集 performance 资源条目与 DOM 引用 URL 后按正则匹配；
  /// 若提供 js 先执行以触发动态资源加载）
  Future<String> _webViewSniffSource({
    required String url,
    required String html,
    required String js,
    required String sourceRegex,
    required int delayMs,
    bool cacheFirst = false,
    String cookie = '',
    Map<String, String> headers = const {},
  }) async {
    if (sourceRegex.isEmpty) return '';
    if (cacheFirst) {
      debugPrint('[PlatformBridge] webViewGetSource cacheFirst（非 Android 回退）');
    }
    final regex = RegExp(sourceRegex);
    final controller = _newController();
    // B4：load 前预写属域 cookie（对齐 Kotlin 原生路径，动作无关）
    await _injectDomainCookies(url: url, cookie: cookie);
    final loadFailure = await _loadAndWaitFinished(
      controller,
      url: url,
      html: html,
      headers: headers,
    );
    if (loadFailure != null) {
      // [iOS 视角F A1] 嗅探是尽力而为语义（保留返回 ''=未找到），但主框架
      // 没加载起来时直接短路并留可诊断日志，避免静默「正文空且查无原因」。
      debugPrint('[PlatformBridge] webViewGetSource 加载失败，嗅探短路：'
          '$loadFailure（url=$url）');
      return '';
    }
    if (js.isNotEmpty) {
      // 触发型 JS（如点击播放按钮），fire-and-forget 后等待资源出现
      await controller.runJavaScript(js);
    }
    await Future<void>.delayed(
      Duration(milliseconds: delayMs > 0 ? delayMs : 900),
    );
    // 页面 URL 本身命中优先返回
    final currentUrl = await controller.currentUrl();
    if (currentUrl != null && regex.hasMatch(currentUrl)) return currentUrl;
    final collected = await controller.runJavaScriptReturningResult('''
(function(){
  var urls = [];
  try {
    performance.getEntriesByType('resource').forEach(function(r){ urls.push(r.name); });
  } catch (e) {}
  try {
    document.querySelectorAll('a[href],link[href],img[src],script[src],source[src],iframe[src],video[src],audio[src],embed[src],object[data]')
      .forEach(function(el){
        var u = el.src || el.href || el.data;
        if (u) urls.push(u);
      });
  } catch (e) {}
  return JSON.stringify(urls);
})()
''');
    final urls = _decodeUrlList(collected);
    for (final candidate in urls) {
      if (regex.hasMatch(candidate)) return candidate;
    }
    debugPrint(
      '[PlatformBridge] webViewGetSource：sourceRegex($sourceRegex) 未匹配到资源',
    );
    return '';
  }

  /// webViewGetOverrideUrl：拦截匹配 overrideUrlRegex 的跳转 URL
  /// （对齐 Kotlin SnifferWebClient.shouldOverrideUrlLoading）
  ///
  /// [UI-fix v2.0.2 | 2026-08-06] 合并为单个 NavigationDelegate：
  /// 旧实现在 js 非空时二次调用 _loadAndWaitFinished 重设委托，
  /// 覆盖了 onNavigationRequest 捕获委托并二次加载，导致 JS 分支
  /// 嗅探必超时；现拦截捕获与加载完成等待共用同一委托，
  /// 不重设、不二次 _load。 — QoderCN
  Future<String> _webViewSniffOverrideUrl({
    required String url,
    required String html,
    required String js,
    required String overrideUrlRegex,
    required int delayMs,
    bool cacheFirst = false,
    String cookie = '',
    Map<String, String> headers = const {},
  }) async {
    if (overrideUrlRegex.isEmpty) return '';
    if (cacheFirst) {
      debugPrint(
        '[PlatformBridge] webViewGetOverrideUrl cacheFirst（非 Android 回退）',
      );
    }
    final regex = RegExp(overrideUrlRegex);
    final capture = Completer<String>();

    // 初始 URL 即命中：直接返回（对齐 Kotlin loadUrl 前的嗅探路径）
    if (url.isNotEmpty && regex.hasMatch(url)) return url;

    final controller = _newController();
    final finished = Completer<void>();
    // [iOS 视角F A1] 记录主框架加载失败原因（ATS 拦截/DNS/连接等），
    // 超时时并入错误串，让「等待跳转超时」可归因而非静默。
    String? loadFailure;
    String? startedUrl;
    void completeFinished() {
      if (!finished.isCompleted) finished.complete();
    }

    // 单一委托：跳转拦截（capture）与加载终态等待共用，避免相互覆盖
    controller.setNavigationDelegate(NavigationDelegate(
      onNavigationRequest: (request) {
        if (!capture.isCompleted && regex.hasMatch(request.url)) {
          capture.complete(request.url);
          return NavigationDecision.prevent;
        }
        return NavigationDecision.navigate;
      },
      onPageStarted: (u) => startedUrl = u,
      onPageFinished: (_) => completeFinished(),
      onWebResourceError: (e) {
        if (e.isForMainFrame ?? false) {
          loadFailure =
              '资源错误：${e.description}${e.url != null ? '（${e.url}）' : ''}';
        }
        completeFinished();
      },
      onHttpError: (e) {
        final status = e.response?.statusCode;
        if (status != null && status >= 400 && loadFailure == null) {
          // 主框架判定同 [_loadAndWaitFinished]：iOS request 为 null
          //（主框架专属流）直接计；Android 对子资源也触发，按当前页面
          // URL 匹配，避免图片 404 等误记为加载失败。
          final requestUri = e.request?.uri;
          if (requestUri == null ||
              (startedUrl != null && requestUri.toString() == startedUrl)) {
            final target = e.response?.uri ?? requestUri;
            loadFailure =
                'HTTP $status${target != null ? '（$target）' : ''}';
          }
        }
        completeFinished();
      },
    ));
    // B4：load 前预写属域 cookie（初始 URL 即命中的早退路径无 WebView，
    // 无需预写；此处为实际加载路径）
    await _injectDomainCookies(url: url, cookie: cookie);
    _load(controller, url: url, html: html, headers: headers);
    if (js.isNotEmpty) {
      // 触发型 JS：首次加载到达终态后执行以诱发目标跳转（无二次加载）
      unawaited(finished.future
          .timeout(_webViewTimeout, onTimeout: () {})
          .then((_) =>
              Future<void>.delayed(Duration(milliseconds: 100 + delayMs)))
          .then((_) => controller.runJavaScript(js))
          .catchError((Object _) {}));
    }
    try {
      return await capture.future.timeout(_webViewTimeout);
    } on TimeoutException {
      final reason = loadFailure;
      debugPrint(
        '[PlatformBridge] webViewGetOverrideUrl：等待跳转超时'
        '（overrideUrlRegex=$overrideUrlRegex'
        '${reason != null ? '；加载失败：$reason' : ''}）',
      );
      return '[ERROR] webViewGetOverrideUrl 等待跳转超时'
          '${reason != null ? '（加载失败：$reason）' : ''}';
    }
  }

  /// 加载并等待 onPageFinished（超时/资源错误均按「已到达终态」放行，
  /// 交由后续 JS 阶段兜底，对齐 Kotlin 失败路径由 callback 报错的语义）。
  ///
  /// [iOS 视角F A1] 返回主框架加载失败原因（null=成功）。WKWebView 对明文
  /// http 被 ATS 拦截 / DNS / 连接失败 / 主文档 4xx-5xx 会以「主框架资源
  /// 错误」形式回调，过去此处一律静默放行，失败被下游吞成 `''`/`[ERROR]`，
  /// 用户只看到「正文空/规则失败」。现将主框架失败原因回传，调用方据此
  /// 上屏提示或留可诊断日志，不再静默。子资源错误 / 超时仍按既有「到达终态」
  /// 语义放行（嗅探类动作需尽力而为）。
  Future<String?> _loadAndWaitFinished(
    WebViewController controller, {
    required String url,
    required String html,
    Map<String, String> headers = const {},
  }) {
    final finished = Completer<String?>();
    String? failure;
    String? startedUrl;

    void completeOnce(String? reason) {
      if (reason != null && failure == null) failure = reason;
      if (!finished.isCompleted) finished.complete(failure);
    }

    controller.setNavigationDelegate(NavigationDelegate(
      onPageStarted: (u) => startedUrl = u,
      onPageFinished: (_) => completeOnce(null),
      onWebResourceError: (e) {
        // 仅主框架失败才记为「页面没加载起来」；子资源错误不阻断。
        if (e.isForMainFrame ?? false) {
          completeOnce('资源错误：${e.description}'
              '${e.url != null ? '（${e.url}）' : ''}');
        } else {
          completeOnce(null);
        }
      },
      onHttpError: (e) {
        final status = e.response?.statusCode;
        if (status == null || status < 400) {
          // 2xx 子资源或无状态码：不视为主框架失败
          return;
        }
        // [iOS 视角F A1] 主框架判定：公开类型 WebResourceRequest 只有
        // uri（无 isForMainFrame）。iOS WKWebView 的 onHttpError 源自主框架
        // 导航回调（decidePolicyForNavigationResponse，request 为 null，
        // 子资源不触发）→ 直接计为主框架失败；Android onReceivedHttpError
        // 对子资源（图片 404 等）也会触发 → 按当前加载页面 URL
        //（onPageStarted，含跳转后）匹配，避免子资源 4xx 误判为页面失败。
        final requestUri = e.request?.uri;
        if (requestUri == null ||
            (startedUrl != null && requestUri.toString() == startedUrl)) {
          final target = e.response?.uri ?? requestUri;
          completeOnce('HTTP $status'
              '${target != null ? '（$target）' : ''}');
        }
      },
    ));
    _load(controller, url: url, html: html, headers: headers);
    return finished.future.timeout(
      _webViewTimeout,
      onTimeout: () => failure ?? '加载超时（${_webViewTimeout.inSeconds}s）',
    );
  }

  /// 解析嗅探 JS 返回的 URL 列表（runJavaScriptReturningResult 返回 JSON 串）
  List<String> _decodeUrlList(Object? raw) {
    final text = _normalizeJsResult(raw);
    if (text.isEmpty) return const [];
    try {
      final decoded = jsonDecode(text);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).where((e) => e.isNotEmpty)
            .toList();
      }
    } catch (_) {/* 非法 JSON 忽略 */}
    return const [];
  }

  /// 归一化 JS 返回值（对齐 Kotlin StringEscapeUtils.unescapeJson + 去首尾引号）
  String _normalizeJsResult(Object? result) {
    if (result == null) return '';
    if (result is String) {
      var s = result;
      if (s.isEmpty || s == 'null') return '';
      if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
        try {
          final decoded = jsonDecode(s);
          if (decoded is String) return decoded;
        } catch (_) {
          s = s.substring(1, s.length - 1);
        }
      }
      return s;
    }
    return result.toString();
  }

  // ========== 动作类 action：UI 分发（fire-and-forget） ==========

  /// 「拦截书源打开浏览器」分派决策覆写（测试性，同
  /// [saveViaDownloadsOverride] 范式）：null = 读全局设置镜像
  /// （`uiSettingsListenable.blockSourceBrowser`，随 `PrefKeys.blockSourceBrowser`
  /// 启动加载，默认关）。
  bool? blockSourceBrowserOverride;

  /// 当前是否拦截书源打开浏览器（批39，对齐参考版
  /// `OtherSettings.blockSourceBrowser` + `SourceVerificationHelp` 提示文案）
  ///
  /// 同步读取 [uiSettingsListenable]（UiSettingsNotifier 启动加载并镜像），
  /// 避免在桥接动作里做异步偏好读取（偏好 IO 失败不得阻塞浏览器动作）。
  bool get _isSourceBrowserBlocked =>
      blockSourceBrowserOverride ?? sourceBrowserBlocked;

  /// 拦截提示（对齐参考版 block_source_browser_error）
  ///
  /// [批39 审查回修] 文案统一取自 [kSourceBrowserBlockedMessage]（中性化
  /// 「浏览器」，openBrowser/startBrowser/openUrl 与 RSS 宿主桥共用）。
  void _notifySourceBrowserBlocked(String url) {
    debugPrint('[PlatformBridge] $kSourceBrowserBlockedMessage：$url');
    _showSnackBar(kSourceBrowserBlockedMessage);
  }

  /// 站内深链（`legado:`/`yuedu:` 关联导入）分流
  ///
  /// [批39 审查回修] openBrowser/startBrowser 与 openUrl 同口径：这类
  /// URL 既不交给浏览器（外开/内置都打不开自定义协议），也不受「拦截
  /// 书源打开浏览器」影响，直接走导入链路。返回 true 表示已分流。
  bool _handleImportDeepLinkIfAny(String url) {
    if (!isSourceBrowserBlockedExempt(url)) return false;
    // 忽略未 await：深链导航为 fire-and-forget UI 动作
    // ignore: unawaited_futures
    DeepLinkService.instance.handleUrl(url);
    return true;
  }

  /// showBrowser → 应用内浏览器（对齐 Kotlin 应用内 WebView 对话框语义）
  ///
  /// 开启「拦截书源打开浏览器」时直接拦截并提示。
  void _showBrowser({required String url, required String html}) {
    if (_handleImportDeepLinkIfAny(url)) return;
    if (_isSourceBrowserBlocked) {
      _notifySourceBrowserBlocked(url);
      return;
    }
    final navigator = _navigator;
    if (navigator == null) {
      debugPrint('[PlatformBridge] openBrowser：Navigator 未装配，忽略 url=$url');
      return;
    }
    navigator.pushNamed(AppRoutes.browser, arguments: <String, String>{
      'url': url,
      'html': html,
    });
  }

  /// startBrowser → 外部浏览器；携带 html 时外部浏览器无法承载，改走应用内。
  /// 流媒体 URL（m3u8/mp4 等）跳过外开：视频源正文常 `java.startBrowser(baseUrl)`，
  /// 重构进 VideoScreen 播放，避免与外开抢播。— Reasonix + Bridge
  void _startBrowser({
    required String url,
    required String title,
    required String html,
  }) {
    if (_handleImportDeepLinkIfAny(url)) return;
    if (_isSourceBrowserBlocked) {
      _notifySourceBrowserBlocked(url);
      return;
    }
    if (html.isNotEmpty || url.isEmpty) {
      _showBrowser(url: url, html: html);
      return;
    }
    final lower = url.toLowerCase();
    if (RegExp(r'\.(m3u8|mp4|flv|mkv|webm)(\?|#|$)').hasMatch(lower) ||
        lower.contains('m3u8') ||
        lower.contains('ffzy-plays') ||
        lower.contains('ffzy-play')) {
      debugPrint('[PlatformBridge] startBrowser 跳过流媒体外开：$url');
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null) {
      _showSnackBar(AppStrings.invalidLinkWith(url));
      return;
    }
    launchUrl(uri, mode: LaunchMode.externalApplication).then((ok) {
      if (!ok) {
        // 外部浏览器拉起失败：降级应用内浏览器
        _showBrowser(url: url, html: '');
      }
    }).catchError((Object e) {
      debugPrint('[PlatformBridge] startBrowser 外部打开失败：$e');
      _showBrowser(url: url, html: '');
    });
    if (title.isNotEmpty) {
      debugPrint('[PlatformBridge] startBrowser：$title');
    }
  }

  /// openUrl → 一律先弹外跳确认（P2-15，对齐原版 JsExtensions.openUrl
  /// 一律经 OpenUrlConfirmActivity）；legado:// / yuedu:// 关联导入不经
  /// 确认（原版 openUrl 对此协议同样直进 OnLineImportActivity 不弹窗）。
  /// 确认后分流：http(s) 进应用内浏览器；其他协议交系统 launchUrl。
  ///
  /// 来源标注：原版弹窗带 source.getTag()（书源名）；Rust openUrl 桥载荷
  /// 仅 url/mimeType（legado-js/src/host_api/platform.rs:240），无 sourceName
  /// 字段——本批登记缺口，待载荷扩展后回填。
  void _openUrl({required String url, required String mimeType}) {
    if (url.isEmpty) return;
    // `legado:/yuedu:` 关联导入属站内链路（导入确认页），不受浏览器拦截
    // 影响（对齐原版直进 OnLineImportActivity 语义）
    if (_handleImportDeepLinkIfAny(url)) return;
    // [批39] 开启「拦截书源打开浏览器」后，书源 openUrl 一律拦截并提示
    if (_isSourceBrowserBlocked) {
      _notifySourceBrowserBlocked(url);
      return;
    }
    final navigator = _navigator;
    if (navigator == null) {
      debugPrint('[PlatformBridge] openUrl：Navigator 未装配，忽略 url=$url');
      return;
    }
    // 忽略未 await：确认对话框为 fire-and-forget UI 动作
    // ignore: unawaited_futures
    _confirmAndOpenUrl(url, mimeType);
  }

  /// P2-15：确认后按协议分流打开（http(s) 内置浏览器 / 其他系统处理）
  Future<void> _confirmAndOpenUrl(String url, String mimeType) async {
    final navigator = _navigator;
    if (navigator == null) return;
    final ok = await showOpenUrlConfirmDialog(navigator.context, url: url);
    if (!ok) return;
    if (url.startsWith('http://') || url.startsWith('https://')) {
      _showBrowser(url: url, html: '');
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null) {
      _showSnackBar(AppStrings.invalidLinkWith(url));
      return;
    }
    launchUrl(uri).then((ok) {
      if (!ok) _showSnackBar(AppStrings.cannotOpenUrlWith(url));
    }).catchError((Object e) {
      debugPrint('[PlatformBridge] openUrl 失败：$e');
      _showSnackBar(AppStrings.cannotOpenUrlWith(url));
    });
    if (mimeType.isNotEmpty) {
      debugPrint('[PlatformBridge] openUrl mimeType=$mimeType（平台 Intent 降级为通用打开）');
    }
  }

  /// 悬浮窗平台门控覆写（测试性，同 [saveViaDownloadsOverride] 范式）：
  /// 默认 `!kIsWeb && Platform.isAndroid`。widget 测试宿主（Windows）无法
  /// 伪造 Platform 静态属性，经此覆写强制走 float 分支，测试后须置回 null。
  bool? videoFloatPlatformOverride;

  /// 当前平台是否具备原生视频悬浮窗（统一门控，见 [videoFloatPlatformOverride]）
  bool get videoFloatPlatformSupported =>
      videoFloatPlatformOverride ?? (!kIsWeb && Platform.isAndroid);

  /// [P2-7] 当前视频页正在播放的书籍（由 `VideoScreen` 挂载时登记）
  ///
  /// 书源 JS 载荷缺 `bookUrl` 时的身份回退：源脚本可在已打开的视频页内
  /// 再次调用 `openVideoPlayer`（自动连播/换集直链），此时页面上下文就是
  /// 当前书，必须据此做私密判定，否则无身份即放行。
  String currentVideoBookUrl = '';

  /// [P2-7] 书源 JS `openVideoPlayer` 私密闸门（静默判定，不弹框）
  ///
  /// 修复前两条分支都绕过私密判定：`isFloat=true` 直接
  /// `VideoFloatWindowBridge.show`（绕过 `VideoFloatWindowCoordinator` 的
  /// `canEnterWindowForBook`）；`isFloat=false` push `/video` 只带
  /// `Map<String,String>`，路由层 `PrivateBookGate(bookUrl: '')` 因无书身份
  /// 直接放行。书源 JS 持有当前书上下文，可对私密书无验证拉起播放。
  ///
  /// 判定顺序（全部静默，本服务无 BuildContext 可用）：
  /// 1. 书身份：载荷 `bookUrl`（Rust 书籍流程 flow scope，权威）>
  ///    [currentVideoBookUrl]（当前视频页）；
  /// 2. 有书身份 → `isBookAllowedWithoutPrompt`（与浮窗创建点 / 路由闸门
  ///    同一判定链，已覆盖非私密 / 总开关 / 会话解锁 / EveryTime 目标授权）；
  /// 3. 无书身份 → 仅当书架存在私密内容时要求会话级解锁（退化方案 B：
  ///    无身份无法判定来源，但也不给私密内容留后门；无任何私密内容时
  ///    不误锁普通直链播放）。
  ///
  /// 判定链任何异常一律 fail-open（与 `ensurePrivateAccess` 同口径）。
  Future<bool> _allowOpenVideoPlayer(String payloadBookUrl) async {
    final context = navigatorKey.currentContext;
    if (context == null) return true;
    final ProviderContainer container;
    try {
      container = ProviderScope.containerOf(context, listen: false);
    } catch (e) {
      // 无 Riverpod 作用域（极端降级）：无法判定，按 fail-open 放行
      debugPrint('[PlatformBridge] openVideoPlayer：无 ProviderScope，跳过私密判定');
      return true;
    }
    try {
      await container.read(privacyNotifierProvider.notifier).ensureLoaded();
      final content =
          await container.read(privacyContentProvider.notifier).ensureLoaded();
      final privacy = container.read(privacyNotifierProvider);
      if (!privacy.enabled || !privacy.verifyOnOpenBook) return true;
      if (!content.loaded) return true;
      final payloadUrl = payloadBookUrl.trim();
      final identity =
          payloadUrl.isNotEmpty ? payloadUrl : currentVideoBookUrl.trim();
      if (identity.isEmpty) {
        final hasPrivateContent = content.privateBookUrls.isNotEmpty ||
            content.privateGroupIds.isNotEmpty;
        if (!hasPrivateContent) return true;
        return privacy.contentSessionUnlocked;
      }
      // 快照未命中说明该书不在书架（不可能带私密标记）：用最小身份对象
      // 走同一判定链，私密标记/分组位仍由快照负责。
      final book = content.booksByUrl[identity] ?? Book(bookUrl: identity);
      return isBookAllowedWithoutPrompt(book, privacy, content);
    } catch (e) {
      debugPrint('[PlatformBridge] openVideoPlayer 私密判定失败（放行）：$e');
      return true;
    }
  }

  /// openVideoPlayer → 内置视频播放页（video_player 已接通）
  ///
  /// [V-B3] isFloat=true 对齐原版 SourceHelp.openVideoPlayer(isFloat=true)
  /// （SourceHelp.kt:188-206）：直链经 `resolveVideoPlayTarget` 解析
  /// header/复合 URL 后直接拉起原生悬浮窗，不进播放页；
  /// 启动失败按原因提示并停留（权限缺失 → 引导系统设置页；FGS 后台启动
  /// 受限 → 引导回应用内重试；不静默降级）。
  /// 非 Android / MPD 文本 / 无法解析时回退全屏播放页。
  ///
  /// [P2-7] 两条分支动作前统一过 [_allowOpenVideoPlayer] 静默私密判定；
  /// 未授权直接拒绝并提示，不创建浮窗、不压栈播放页。
  Future<void> _openVideoPlayer({
    required String url,
    required String title,
    required bool isFloat,
    String bookUrl = '',
  }) async {
    if (url.isEmpty) return;
    final navigator = _navigator;
    if (navigator == null) {
      debugPrint('[PlatformBridge] openVideoPlayer：Navigator 未装配，忽略');
      return;
    }
    if (!await _allowOpenVideoPlayer(bookUrl)) {
      _showSnackBar(AppStrings.videoPrivateVerifyBeforePlay);
      return;
    }
    if (isFloat && videoFloatPlatformSupported) {
      final target = resolveVideoPlayTarget(content: url, chapterUrl: url);
      if (!target.isMpd && target.url.isNotEmpty) {
        final displayTitle = title.isNotEmpty ? title : AppStrings.videoPlayTitle;
        final ok =
            await VideoFloatWindowBridge.instance.show(VideoFloatWindowState(
          url: target.url,
          title: displayTitle,
          headers: target.headers,
          directUrl: url,
          playing: true,
        ));
        if (ok) return;
        // [W2/W4] 失败按原因分流：权限缺失 → 引导授权；FGS 后台启动受限 →
        // 引导回应用内重试；其他 → 中性失败提示（不再一律误报权限问题）
        final reason = VideoFloatWindowBridge.instance.lastShowError;
        if (reason == 'no_overlay_permission') {
          await VideoFloatWindowBridge.instance.requestOverlayPermission();
          _showSnackBar(AppStrings.videoOverlayPermissionHint);
        } else if (reason == 'background_start_rejected') {
          // 原版此类失败仅日志记录、无用户文案，此处用中性描述
          _showSnackBar(AppStrings.videoReturnToAppHint);
        } else {
          _showSnackBar(AppStrings.videoFloatStartFailed);
        }
        return;
      }
    }
    navigator.pushNamed(AppRoutes.video, arguments: <String, String>{
      'videoUrl': url,
      'title': title.isNotEmpty ? title : AppStrings.videoPlayTitle,
    });
  }

  /// 全局 SnackBar（经 navigatorKey 上下文）
  void _showSnackBar(String message, {Duration duration = const Duration(seconds: 4)}) {
    final context = navigatorKey.currentContext;
    if (context == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: duration),
    );
  }

  // ========== [D2] MediaStore 下载存储通道 ==========

  /// [D2] 「是否经 MediaStore 通道保存图片」的分派决策覆写（测试性）。
  ///
  /// 默认 `Platform.isAndroid`；widget 测试宿主（Windows）无法伪造
  /// Platform 静态属性，经此覆写强制 Android 分支（true）或
  /// 非 Android 分支（false），测试后须置回 null。
  bool? saveViaDownloadsOverride;

  /// [D2] 保存图片是否走 MediaStore 直写通道（Android Download/legado/）
  bool get useMediaStoreDownloads =>
      saveViaDownloadsOverride ?? Platform.isAndroid;

  /// [D2] 经 MediaStore 通道保存图片到系统 Download/legado/ 目录
  ///
  /// 根因：file_picker 8.3.7 的 saveFile 走 SAF，MuMu 的
  /// DownloadStorageProvider 拒写（SecurityException: requires
  /// MANAGE_DOCUMENTS）而插件仅 catch IOException → 未捕获异常抛到
  /// 主线程 FATAL（docs/materials_1301/evidence/m4b_fatal_stack_d2.txt）。
  ///
  /// 成功返回相对路径（如 `Download/legado/manga-x.png`）；非 Android
  /// （分派不走通道）、通道未注册或原生端写入失败时返回 null，
  /// 调用方回退应用文档目录兜底。
  ///
  /// [P1-2] [bytes] 固定 [Uint8List]（= StandardMessageCodec 的 byte[]
  /// 快速通道，Java 侧为 byte[]）；Kotlin 端兼容历史 `List<Int>` 形态，
  /// 详见 StorageBridge.parseBytesArgument。
  Future<String?> saveImageToDownloads(String fileName, Uint8List bytes) async {
    if (!useMediaStoreDownloads) return null;
    return PlatformChannel.saveImageToDownloads(fileName: fileName, bytes: bytes);
  }

  // ========== [M5/批4b] 阅读器按键（音量/自定义/硬编码） ==========

  /// [M5] 「是否支持音量键捕获」的分派决策覆写（测试性，同
  /// [saveViaDownloadsOverride] 范式）：默认 `Platform.isAndroid`。
  bool? volumeKeyCaptureOverride;

  /// [M5] 音量键捕获是否可用（Android 壳通道；非 Android 恒 false）
  bool get volumeKeyCaptureSupported =>
      volumeKeyCaptureOverride ?? Platform.isAndroid;

  /// [M5] 低级捕获开关（直接调用原生；页面应使用
  /// [acquireVolumeKeyCapture] / [releaseVolumeKeyCapture] 租约 API，
  /// 避免文本/漫画阅读器叠栈时互相覆盖）
  Future<void> setVolumeKeyCapture(bool enabled) async {
    if (!volumeKeyCaptureSupported) return;
    await PlatformChannel.setVolumeKeyCapture(enabled);
  }

  // ===== [设备验收 P1] 音量键捕获租约（文本/漫画阅读器共存） =====
  //
  // 同一通道被文本阅读器与漫画阅读器共用；页面压栈/弹栈顺序不保证
  // （Flutter RouteObserver 的 didPushNext 与上层 initState/dispose 的
  // 先后不固定）。用 owner 租约统一仲裁：
  // - 最后 acquire 的 owner 为活动捕获方，事件只派发给它；
  // - 活动 owner 释放后回退到剩余最近 owner，捕获保持 true 不抖动；
  // - 全部释放才 clear handler + setVolumeKeyCapture(false)。
  // 这样文本→漫画→返回文本时，漫画的 capture(true) 不会被下层文本的
  // didPushNext 关掉，漫画 dispose 的 false 也不会关掉已恢复的文本。

  /// 活动 owner 的优先级表（插入顺序即租约顺序；取最后一项）
  final Map<Object, Future<void> Function(String, bool)> _volumeKeyOwners =
      <Object, Future<void> Function(String, bool)>{};

  Object? _activeVolumeKeyOwner;
  bool _volumeKeyCaptureEnabled = false;
  bool _volumeKeyDispatchRegistered = false;

  /// [批4b] page 键租约（与 volume 共用 owner 仲裁，负载不同）
  final Map<Object, _PageKeyLease> _pageKeyOwners = <Object, _PageKeyLease>{};
  Object? _activePageKeyOwner;

  /// 录制态（UI 打开 PageKeyConfigSheet 时 true；ReaderScreen 监听）
  final ValueNotifier<bool> keyRecording = ValueNotifier<bool>(false);

  /// 原生 recordKey 流（广播）
  final StreamController<int> _pageKeyRecordController =
      StreamController<int>.broadcast(sync: true);

  Stream<int> get pageKeyRecordStream => _pageKeyRecordController.stream;

  /// [批4b] 测试钩子：模拟原生 recordKey 事件
  @visibleForTesting
  void debugEmitPageKeyRecord(int keyCode) {
    _pageKeyRecordController.add(keyCode);
  }

  bool get pageKeyCaptureSupported => volumeKeyCaptureSupported;

  /// 兼容旧 [registerVolumeKeyHandler] 的保留 owner
  static final Object _legacyVolumeKeyOwner = Object();

  /// 获取音量键捕获租约（Android 壳通道；非 Android no-op）
  ///
  /// 同一 owner 重复 acquire 只更新回调，不重复 enable。
  Future<void> acquireVolumeKeyCapture(
    Object owner,
    Future<void> Function(String direction, bool longPress) onVolumeKey,
  ) async {
    if (!volumeKeyCaptureSupported) return;
    _volumeKeyOwners[owner] = onVolumeKey;
    _activeVolumeKeyOwner = owner;
    _ensureReaderKeyDispatch();
    if (!_volumeKeyCaptureEnabled) {
      _volumeKeyCaptureEnabled = true;
      await PlatformChannel.setVolumeKeyCapture(true);
    }
  }

  /// 释放音量键捕获租约
  ///
  /// 非活动 owner 释放不影响当前捕获；活动 owner 释放后回退到剩余
  /// owner（保持 true），全部释放才关闭原生捕获。
  Future<void> releaseVolumeKeyCapture(Object owner) async {
    if (!volumeKeyCaptureSupported) return;
    final wasActive = identical(_activeVolumeKeyOwner, owner);
    final hadOwner = _volumeKeyOwners.remove(owner) != null;
    if (!wasActive || !hadOwner) return;
    final remaining = _volumeKeyOwners.keys.toList(growable: false);
    if (remaining.isEmpty) {
      _activeVolumeKeyOwner = null;
      await _releaseReaderCaptureIfIdle();
      return;
    }
    _activeVolumeKeyOwner = remaining.last;
  }

  void _ensureReaderKeyDispatch() {
    if (_volumeKeyDispatchRegistered) return;
    _volumeKeyDispatchRegistered = true;
    PlatformChannel.setVolumeKeyHandler(_dispatchReaderKeyEvent);
  }

  /// 全部租约释放后关闭原生 capture / 清理 handler
  Future<void> _releaseReaderCaptureIfIdle() async {
    if (_volumeKeyOwners.isNotEmpty || _pageKeyOwners.isNotEmpty) return;
    keyRecording.value = false;
    _volumeKeyDispatchRegistered = false;
    PlatformChannel.clearVolumeKeyHandler();
    if (_volumeKeyCaptureEnabled) {
      _volumeKeyCaptureEnabled = false;
      await PlatformChannel.setVolumeKeyCapture(false);
    }
    await PlatformChannel.setKeyRecording(false);
  }

  /// [批4b] 获取 page 键捕获租约（Android 壳；非 Android no-op）
  Future<void> acquirePageKeyCapture(
    Object owner, {
    required String prevKeys,
    required String nextKeys,
    required bool volumeEnabled,
    required bool hardcodedEnabled,
    required FutureOr<void> Function(PageKeyEvent event) onEvent,
  }) async {
    if (!pageKeyCaptureSupported) return;
    final lease = _PageKeyLease(
      onEvent: onEvent,
      prevKeys: prevKeys,
      nextKeys: nextKeys,
      volumeEnabled: volumeEnabled,
      hardcodedEnabled: hardcodedEnabled,
    );
    _pageKeyOwners[owner] = lease;
    _activePageKeyOwner = owner;
    _ensureReaderKeyDispatch();
    await PlatformChannel.setPageKeyConfig(
      prevKeys: lease.prevKeys,
      nextKeys: lease.nextKeys,
      volumeEnabled: lease.volumeEnabled,
      hardcodedEnabled: lease.hardcodedEnabled,
    );
    if (!_volumeKeyCaptureEnabled) {
      _volumeKeyCaptureEnabled = true;
      await PlatformChannel.setVolumeKeyCapture(true);
    }
  }

  /// [批4b] 释放 page 键租约；活动 owner 变化时下发新配置
  Future<void> releasePageKeyCapture(Object owner) async {
    if (!pageKeyCaptureSupported) return;
    final wasActive = identical(_activePageKeyOwner, owner);
    final removed = _pageKeyOwners.remove(owner);
    if (removed == null) return;
    if (!wasActive) return;
    final remaining = _pageKeyOwners.keys.toList(growable: false);
    if (remaining.isEmpty) {
      _activePageKeyOwner = null;
      keyRecording.value = false;
      await PlatformChannel.setKeyRecording(false);
      // 若仍有 volume 租约（漫画压栈），capture 不会关闭；先复位 native
      // custom/volumeEnabled，避免文本阅读器残留污染漫画音量键。
      await PlatformChannel.resetPageKeyConfig();
      await _releaseReaderCaptureIfIdle();
      return;
    }
    _activePageKeyOwner = remaining.last;
    final lease = _pageKeyOwners[_activePageKeyOwner]!;
    await PlatformChannel.setPageKeyConfig(
      prevKeys: lease.prevKeys,
      nextKeys: lease.nextKeys,
      volumeEnabled: lease.volumeEnabled,
      hardcodedEnabled: lease.hardcodedEnabled,
    );
  }

  /// [批4b] 录制态（PageKeyConfigSheet 打开/关闭）
  ///
  /// P1-1：录制可能发生在阅读器未挂载时（独立设置页），因此录制开启
  /// 必须自给自足：注册统一分发 + 若无租约则临时开启原生 capture。
  /// 关闭时先下发 false，再在无任何租约时释放 capture；阅读器/漫画
  /// 租约存在时 `_releaseReaderCaptureIfIdle` 会早退，不影响它们。
  Future<void> setKeyRecording(bool enabled) async {
    keyRecording.value = enabled;
    if (!pageKeyCaptureSupported) return;
    if (enabled) {
      _ensureReaderKeyDispatch();
      if (!_volumeKeyCaptureEnabled) {
        _volumeKeyCaptureEnabled = true;
        await PlatformChannel.setVolumeKeyCapture(true);
      }
      await PlatformChannel.setKeyRecording(true);
      return;
    }
    await PlatformChannel.setKeyRecording(false);
    await _releaseReaderCaptureIfIdle();
  }

  /// 单一通道分发：按当前活动 owner 取回调（事件动态跟随栈顶）
  Future<dynamic> _dispatchReaderKeyEvent(MethodCall call) async {
    switch (call.method) {
      case 'volumeKey':
        final parsed = _parseVolumeKeyArguments(call.arguments);
        if (parsed == null) return null;
        final handled = await _dispatchToVolumeOwner(parsed.$1, parsed.$2);
        if (!handled) {
          // 旧 volume 协议与 page 租约混装：转交 page owner（source=volume）
          final pageOwner = _activePageKeyOwner;
          final pageHandler = pageOwner == null
              ? null
              : _pageKeyOwners[pageOwner]?.onEvent;
          if (pageHandler != null) {
            await pageHandler(
              PageKeyEvent(
                direction: parsed.$1,
                longPress: parsed.$2,
                source: 'volume',
              ),
            );
          }
        }
        return null;
      case 'pageKey':
        final event = _parsePageKeyArguments(call.arguments);
        if (event == null) return null;
        final pageOwner = _activePageKeyOwner;
        final pageHandler = pageOwner == null
            ? null
            : _pageKeyOwners[pageOwner]?.onEvent;
        if (pageHandler != null) {
          await pageHandler(event);
        } else if (event.source == 'volume') {
          await _dispatchToVolumeOwner(event.direction, event.longPress);
        }
        return null;
      case 'recordKey':
        final args = call.arguments;
        if (args is Map && args['keyCode'] is int) {
          _pageKeyRecordController.add(args['keyCode'] as int);
        }
        return null;
      default:
        return null;
    }
  }

  Future<bool> _dispatchToVolumeOwner(String direction, bool longPress) async {
    final owner = _activeVolumeKeyOwner;
    final handler = owner == null ? null : _volumeKeyOwners[owner];
    if (handler == null) return false;
    await handler(direction, longPress);
    return true;
  }

  PageKeyEvent? _parsePageKeyArguments(Object? arguments) {
    if (arguments is! Map) return null;
    final direction = arguments['direction'];
    final longPress = arguments['longPress'];
    final source = arguments['source'];
    if (direction is! String || longPress is! bool || source is! String) {
      return null;
    }
    if (direction != 'up' && direction != 'down') return null;
    if (source != 'custom' && source != 'volume' && source != 'hardcoded') {
      return null;
    }
    return PageKeyEvent(
      direction: direction,
      longPress: longPress,
      source: source,
    );
  }

  /// 解析原生音量键事件参数（旧 String / 新 Map / 畸形 → null）
  (String, bool)? _parseVolumeKeyArguments(Object? arguments) {
    switch (arguments) {
      // 旧协议（M5 起）：仅方向字符串，等价短按
      case final String raw when raw == 'up' || raw == 'down':
        return (raw, false);
      // 新协议（批1b-2a）：方向 + 长按 repeat 标记
      case {'direction': final String raw, 'longPress': final bool lp}
          when raw == 'up' || raw == 'down':
        return (raw, lp);
      // 缺 longPress 的 Map（跨端防御）：按短按兜底；若 longPress
      // 存在但类型非法（如字符串/数字），按畸形事件忽略而不是降级为
      // 短按——否则长按 repeat 会绕过 keyPageOnLongPress 的忽略语义
      case {'direction': final String raw}
          when (raw == 'up' || raw == 'down') &&
              !arguments.containsKey('longPress'):
        return (raw, false);
      default:
        return null;
    }
  }

  /// [M5] 注册音量键事件回调（兼容入口，内部使用保留 owner 租约）
  ///
  /// 新代码请用 [acquireVolumeKeyCapture]（支持多页面栈仲裁）。
  void registerVolumeKeyHandler(
    Future<void> Function(String direction, bool longPress) onVolumeKey,
  ) {
    if (!volumeKeyCaptureSupported) return;
    unawaited(acquireVolumeKeyCapture(_legacyVolumeKeyOwner, onVolumeKey));
  }

  /// [M5] 注销音量键事件回调（兼容入口，释放保留 owner 租约）
  void unregisterVolumeKeyHandler() {
    if (!volumeKeyCaptureSupported) return;
    unawaited(releaseVolumeKeyCapture(_legacyVolumeKeyOwner));
  }

  // ========== [批1b-1] keepLight 保持亮屏（Android 平台通道） ==========

  /// [批1b-1] 「是否支持保持亮屏通道」的分派决策覆写（测试性，同
  /// [volumeKeyCaptureOverride] 范式）：默认 `Platform.isAndroid`。
  ///
  /// 参考版无 iOS 基准（ReadBookController.keepScreenOn 仅 Android window
  /// 语义），iOS / 桌面恒 no-op 并留痕，不引入 wakelock 包。
  bool? keepScreenOnOverride;

  /// 最近一次下发的保持亮屏指令（测试观测点；生产无消费方）
  bool? lastKeepScreenOn;

  /// [批1b-1] 保持亮屏是否可用（Android 壳通道；iOS/桌面 no-op）
  bool get keepScreenOnSupported => keepScreenOnOverride ?? Platform.isAndroid;

  /// [批1b-1] 设置阅读页保持屏幕常亮（阅读器进入/退出/设置变更时调用）
  ///
  /// Kotlin 侧对 Activity window 增删 `FLAG_KEEP_SCREEN_ON`（对齐参考版
  /// ReadBookController.keepScreenOn 语义：退出阅读器即恢复系统策略，
  /// 不用 PARTIAL_WAKE_LOCK）。iOS/桌面无基准恒 no-op（灰字登记，
  /// 参考 `docs/SETTINGS_READ_PAGE_PLAN_20261031.md` §七.2）。
  Future<void> setKeepScreenOn(bool enabled) async {
    lastKeepScreenOn = enabled;
    if (!keepScreenOnSupported) {
      debugPrint('[PlatformBridge] setKeepScreenOn($enabled)：'
          '当前平台无保持亮屏通道基准（仅 Android），no-op');
      return;
    }
    await PlatformChannel.setKeepScreenOn(enabled);
  }
}


/// [批4b] 原生翻页键事件
class PageKeyEvent {
  const PageKeyEvent({
    required this.direction,
    required this.longPress,
    required this.source,
  });

  final String direction;
  final bool longPress;

  /// custom / volume / hardcoded
  final String source;
}

class _PageKeyLease {
  const _PageKeyLease({
    required this.onEvent,
    required this.prevKeys,
    required this.nextKeys,
    required this.volumeEnabled,
    required this.hardcodedEnabled,
  });

  final FutureOr<void> Function(PageKeyEvent event) onEvent;
  final String prevKeys;
  final String nextKeys;
  final bool volumeEnabled;
  final bool hardcodedEnabled;
}
