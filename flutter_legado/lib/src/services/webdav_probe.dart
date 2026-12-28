import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// WebDAV 连通性探测结果
///
/// 供 WebDAV 设置页「测试配置」与首启引导「保存」共用（逻辑抽自
/// `WebDavSettingsScreen._testWebDavConnection`）。
class WebDavProbeResult {
  /// 探测成功（HTTP 200/207）
  const WebDavProbeResult.success()
      : ok = true,
        statusCode = null,
        timedOut = false,
        errorSummary = null;

  /// 探测失败且收到非 2xx 响应（含 401/403 认证失败）
  const WebDavProbeResult.httpFailure(int this.statusCode)
      : ok = false,
        timedOut = false,
        errorSummary = null;

  /// 探测超时（5 秒内未响应）
  const WebDavProbeResult.timeout()
      : ok = false,
        statusCode = null,
        timedOut = true,
        errorSummary = null;

  /// 探测异常（网络异常/URI 非法等），[errorSummary] 为限长摘要
  const WebDavProbeResult.exception(String this.errorSummary)
      : ok = false,
        statusCode = null,
        timedOut = false;

  /// 是否成功
  final bool ok;

  /// HTTP 状态码（仅 [WebDavProbeResult.httpFailure] 非空）
  final int? statusCode;

  /// 是否超时
  final bool timedOut;

  /// 异常摘要（仅 [WebDavProbeResult.exception] 非空）
  final String? errorSummary;
}

/// 对给定 WebDAV 配置发起一次连通性探测（PROPFIND Depth: 0 + Basic Auth）
///
/// 判定：200/207 → 成功；401/403 → 认证失败（仍为 [WebDavProbeResult.httpFailure]）；
/// 其他非 2xx/异常/超时 → 失败。5 秒超时；账号与密码均为空时不带 Authorization
/// 头，避免误触发 401。
Future<WebDavProbeResult> probeWebDavConnection({
  required String url,
  required String username,
  required String password,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final client = http.Client();
  try {
    final request = http.Request('PROPFIND', Uri.parse(url));
    if (username.isNotEmpty || password.isNotEmpty) {
      request.headers['Authorization'] =
          'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    }
    request.headers['Depth'] = '0';
    final streamed = await client.send(request).timeout(timeout);
    final response = await http.Response.fromStream(streamed);
    final code = response.statusCode;
    if (code == 200 || code == 207) return const WebDavProbeResult.success();
    return WebDavProbeResult.httpFailure(code);
  } on TimeoutException {
    return const WebDavProbeResult.timeout();
  } catch (e) {
    return WebDavProbeResult.exception(_summarizeProbeError(e));
  } finally {
    client.close();
  }
}

/// 探测失败原因摘要（限 40 字符，防 SnackBar 溢出）
String _summarizeProbeError(Object e) {
  final raw = e.toString().split('\n').first;
  return raw.length > 40 ? '${raw.substring(0, 40)}…' : raw;
}
