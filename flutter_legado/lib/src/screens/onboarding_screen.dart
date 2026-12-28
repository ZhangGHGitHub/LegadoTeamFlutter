// [首启 4 页引导 | 2026-12-28] 首次启动引导页（对齐参考版 OnboardingScreen.kt）
//
// 四页顺序：隐私 → 备份与恢复（WebDAV + 本地密码）→ 书籍文件夹 → 主题样式。
// 公共骨架：顶部 logo + 页标题 + 摘要 + 线性进度条（page / pageCount），
// 中部卡片承载当前页内容，右下角带箭头的推进按钮（阅读并同意 / 下一步 / 完成）。
// 返回语义：page > 0 回上一页；page 0 按系统返回键退出应用（不进入主界面）。
// 完成：末页点「完成」进入主界面（pushReplacementNamed home）。
//
// 与参考版决策对齐（用户已裁决）：
// - 隐私页仅「阅读并同意」一个前进按钮，无「不同意」按钮；不新增无消费者的
//   privacyPolicyOk 标志；
// - WebDAV 页为简化版（仅保存 + 测试连接失败提示，不提供「恢复」按钮）；
// - 本地密码输入即时保存到 PrefKeys.localPassword；
// - 主题页复用我方现有主题库（Md3Palettes + 动态取色）与深浅模式选项。
import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:material_symbols_icons/symbols.dart';

import '../constants/pref_keys.dart';
import '../l10n/app_strings.dart';
import '../models/backup_inspect_info.dart';
import '../models/restore_summary.dart';
import '../providers/backup_restore_refresh.dart';
import '../providers/providers.dart';
import '../providers/theme/theme_notifier.dart';
import '../providers/ui_settings/ui_settings_notifier.dart';
import '../routes.dart';
import '../services/backup_restore_flow.dart';
import '../services/settings_service.dart';
import '../services/webdav_backup_candidates.dart';
import '../services/webdav_backup_service.dart';
import '../services/webdav_probe.dart';
import '../services/webdav_restore_service.dart';
import '../services/webdav_server_service.dart';
import '../utils/error_message.dart';
import '../widgets/app_progress_indicator.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/backup_password_dialog.dart';
import '../widgets/help/help_markdown_builders.dart';
import '../widgets/help/help_markdown_styles.dart';
import '../widgets/remote_backup_list_sheet.dart';
import '../widgets/theme_selectors.dart';

/// 模态进度执行结果（首启引导可取消进度框）
class _BusyResult<T> {
  const _BusyResult.notRun()
    : ran = false,
      canceled = false,
      value = null,
      error = null;

  const _BusyResult.task(this.value, this.error)
    : ran = true,
      canceled = false;

  const _BusyResult.canceled()
    : ran = true,
      canceled = true,
      value = null,
      error = null;

  /// 是否实际执行（false = 已有操作进行中/页面已销毁）
  final bool ran;

  /// 是否被用户取消（底层不可中断调用完成后丢弃结果）
  final bool canceled;

  /// 任务返回值
  final T? value;

  /// 任务异常
  final Object? error;
}

/// 首启引导进度框的取消控制
///
/// 下载/探测阶段允许取消（取消后立即关闭进度框并丢弃结果）；进入恢复写库
/// 阶段前调用 [lockCancel] 后，取消按钮隐藏、点击遮罩与系统返回键都不能
/// 关闭进度框——底层恢复不可中断，结果必须按正常成功/失败流程处理（提示
/// 结果，成功时记录这份远端备份已处理）。
class _BusyProgressControl {
  _BusyProgressControl({required this.cancelable})
    : _locked = ValueNotifier<bool>(!cancelable);

  /// 本次进度框是否允许取消（恢复阶段从开始即禁止取消）
  final bool cancelable;

  final ValueNotifier<bool> _locked;
  bool _canceled = false;
  bool _disposed = false;

  /// 进度框是否已锁定（不可取消）
  bool get locked => _locked.value;

  /// 是否已被用户取消
  bool get isCanceled => _canceled;

  /// 锁定状态监听（供进度框重建取消按钮显隐）
  ValueNotifier<bool> get lockedListenable => _locked;

  /// 锁定进度框：隐藏取消按钮，遮罩与系统返回键均不再关闭
  void lockCancel() {
    if (!cancelable || _canceled || _disposed) return;
    _locked.value = true;
  }

  /// 标记为已取消（由进度框关闭路径调用）
  void markCanceled() {
    _canceled = true;
  }

  void dispose() {
    _disposed = true;
    _locked.dispose();
  }
}

/// 首次启动 4 页引导界面
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key, this.assetLoader});

  /// 资产文本加载器（缺省经 [rootBundle] 读取；测试可注入失败实现）
  final Future<String> Function(String path)? assetLoader;

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  static const int _pageCount = 4;
  static const String _privacyAsset = 'assets/privacyPolicy.md';
  static const String _disclaimerAsset = 'assets/disclaimer.md';

  SettingsService get _settings => ref.read(settingsProvider);

  int _page = 0;

  String _privacyPolicy = '';
  String _disclaimer = '';

  final TextEditingController _webDavUrlCtrl = TextEditingController();
  final TextEditingController _webDavAccountCtrl = TextEditingController();
  final TextEditingController _webDavPasswordCtrl = TextEditingController();
  final TextEditingController _localPasswordCtrl = TextEditingController();

  String _bookFolderUri = '';
  bool _webDavBusy = false;
  bool _busy = false;
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    _loadAssets();
    _loadInitialSettings();
  }

  @override
  void dispose() {
    _webDavUrlCtrl.dispose();
    _webDavAccountCtrl.dispose();
    _webDavPasswordCtrl.dispose();
    _localPasswordCtrl.dispose();
    super.dispose();
  }

  /// 读取隐私政策与免责声明资产；失败回落空串（对齐参考版 OnboardingViewModel）
  Future<void> _loadAssets() async {
    final loader =
        widget.assetLoader ?? (String path) => rootBundle.loadString(path);
    final privacy = await _readAsset(loader, _privacyAsset);
    final disclaimer = await _readAsset(loader, _disclaimerAsset);
    if (!mounted) return;
    setState(() {
      _privacyPolicy = privacy;
      _disclaimer = disclaimer;
    });
  }

  Future<String> _readAsset(
    Future<String> Function(String path) loader,
    String path,
  ) async {
    try {
      return await loader(path);
    } catch (_) {
      return '';
    }
  }

  /// 载入各页初始配置（WebDAV 现有配置、本地密码、书籍保存目录）
  Future<void> _loadInitialSettings() async {
    final localPassword = await _settings.getStringPref(PrefKeys.localPassword);
    final bookFolder = await _settings.getStringPref(
      PrefKeys.defaultBookTreeUri,
    );
    var webDav = const WebDavSyncServerConfig();
    try {
      webDav = await WebDavServerService(
        api: ref.read(bookApiProvider),
      ).loadSyncServer();
    } catch (e) {
      debugPrint('OnboardingScreen 读取 WebDAV 配置失败: $e');
    }
    if (!mounted) return;
    // 仅在用户尚未输入时回填，避免异步加载覆盖已输入内容
    if (_webDavUrlCtrl.text.isEmpty) _webDavUrlCtrl.text = webDav.url;
    if (_webDavAccountCtrl.text.isEmpty) {
      _webDavAccountCtrl.text = webDav.username;
    }
    if (_webDavPasswordCtrl.text.isEmpty) {
      _webDavPasswordCtrl.text = webDav.password;
    }
    if (_localPasswordCtrl.text.isEmpty) {
      _localPasswordCtrl.text = localPassword;
    }
    setState(() => _bookFolderUri = bookFolder);
  }

  /// 返回处理：非首页回上一页；首页退出应用（不进入主界面）
  Future<void> _handleBack() async {
    if (_page > 0) {
      setState(() => _page -= 1);
      return;
    }
    await SystemNavigator.pop();
  }

  /// 右下角推进按钮：首页「阅读并同意」、中间页「下一步」、末页「完成」
  Future<void> _nextPage() async {
    if (_page < _pageCount - 1) {
      setState(() => _page += 1);
      return;
    }
    await _finish();
  }

  /// 末页完成：确保首启标志为已显示，并进入主界面
  Future<void> _finish() async {
    if (_finishing) return;
    _finishing = true;
    await _settings.clearFirstOpen();
    if (!mounted) return;
    await Navigator.of(context).pushReplacementNamed(AppRoutes.home);
  }

  String get _pageTitle => switch (_page) {
    0 => AppStrings.onboardingTitleWelcome,
    1 => AppStrings.onboardingTitleBackup,
    2 => AppStrings.onboardingTitleBookFolder,
    _ => AppStrings.onboardingTitleTheme,
  };

  String get _pageSummary => switch (_page) {
    0 => AppStrings.onboardingSummaryWelcome,
    1 => AppStrings.onboardingSummaryBackup,
    2 => AppStrings.onboardingSummaryBookFolder,
    _ => AppStrings.onboardingSummaryTheme,
  };

  String get _nextButtonText => switch (_page) {
    0 => AppStrings.onboardingNextAgree,
    _ when _page == _pageCount - 1 => AppStrings.onboardingNextDone,
    _ => AppStrings.onboardingNextStep,
  };

  /// 本地密码输入即时落盘（对齐参考版 UpdateAppAccessPassword）
  Future<void> _onLocalPasswordChanged(String value) async {
    if (value.isEmpty) {
      await _settings.removePref(PrefKeys.localPassword);
    } else {
      await _settings.setStringPref(PrefKeys.localPassword, value);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// 保存 WebDAV 配置到 DB 默认服务器行（返回规范化后的配置）
  Future<WebDavSyncServerConfig> _saveWebDavConfig() {
    return WebDavServerService(
      api: ref.read(bookApiProvider),
      settings: _settings,
    ).saveSyncServer(
      url: _webDavUrlCtrl.text,
      username: _webDavAccountCtrl.text,
      password: _webDavPasswordCtrl.text,
    );
  }

  /// 保存 WebDAV 配置并测试连接；失败时提示（对齐参考版 SaveAndTestWebDav）
  Future<void> _saveAndTestWebDav() async {
    if (_webDavBusy || _busy) return;
    setState(() => _webDavBusy = true);
    try {
      final saved = await _saveWebDavConfig();
      String? failure;
      if (saved.url.isEmpty) {
        failure = AppStrings.webdavFillServerFirst;
      } else if (!saved.url.startsWith('http://') &&
          !saved.url.startsWith('https://')) {
        failure = AppStrings.webdavServerSchemeHint;
      } else {
        final result = await probeWebDavConnection(
          url: saved.url,
          username: saved.username,
          password: saved.password,
        );
        if (!result.ok) failure = _describeProbeFailure(result);
      }
      if (!mounted) return;
      if (failure != null) {
        _showSnack(AppStrings.onboardingWebDavTestError(failure));
      }
    } catch (e) {
      if (!mounted) return;
      debugPrint('OnboardingScreen 保存/测试 WebDAV 异常: $e');
      _showSnack(AppStrings.onboardingWebDavTestError(errorMessage(e)));
    } finally {
      if (mounted) setState(() => _webDavBusy = false);
    }
  }

  String _describeProbeFailure(WebDavProbeResult result) {
    if (result.timedOut) return AppStrings.webdavConnectTimeout;
    final code = result.statusCode;
    if (code == 401 || code == 403) return AppStrings.webdavAuthFailed;
    if (code != null) return AppStrings.webdavProbeFailedHttp(code);
    return AppStrings.webdavProbeFailed(result.errorSummary ?? '');
  }

  /// 模态进度框（首启引导；下载/探测阶段可取消，恢复阶段锁定不可取消）
  ///
  /// 允许取消时：点击「取消」/遮罩/返回键立即关闭进度框并解锁 UI；底层不可
  /// 中断的 Future 仍会继续到完成，完成后结果被丢弃。`cancelable=false` 或
  /// 任务中调用 [control.lockCancel] 后：取消按钮隐藏、点击遮罩与系统返回键
  /// 都不再关闭进度框，完成后按正常成功/失败流程返回结果。`ran=false`
  /// 表示已有操作进行中或页面已销毁，本次未执行。
  Future<_BusyResult<T>> _runProgress<T>(
    String label,
    Future<T> Function(_BusyProgressControl control) task, {
    bool cancelable = true,
  }) async {
    if (!mounted || _busy) return const _BusyResult.notRun();
    setState(() => _busy = true);
    final navigator = Navigator.of(context, rootNavigator: true);
    final control = _BusyProgressControl(cancelable: cancelable);
    var dialogClosed = false;
    void markCanceled() {
      if (!control.cancelable || control.isCanceled) return;
      control.markCanceled();
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }

    void closeDialog() {
      if (dialogClosed) return;
      dialogClosed = true;
      navigator.pop();
    }

    final dialogFuture = showDialog<void>(
      context: context,
      builder: (ctx) => ValueListenableBuilder<bool>(
        valueListenable: control.lockedListenable,
        builder: (ctx, locked, _) => PopScope(
          // 锁定后标记为不可弹出：遮罩点击（maybePop）与系统返回键都被拦截
          canPop: !locked,
          child: AlertDialog(
            // [LAYOUT_PLAN P3] Dialog 容器 surfaceContainer 圆角 28dp
            backgroundColor: Theme.of(ctx).colorScheme.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(28),
            ),
            content: Row(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 16),
                Expanded(child: Text(label)),
              ],
            ),
            actions: locked
                ? const <Widget>[]
                : [
                    TextButton(
                      key: const ValueKey('onboardingBusyCancelButton'),
                      onPressed: () {
                        if (!control.cancelable || control.isCanceled) return;
                        if (!dialogClosed) {
                          dialogClosed = true;
                          Navigator.of(ctx).pop();
                        }
                        markCanceled();
                      },
                      child: Text(AppStrings.cancel),
                    ),
                  ],
          ),
        ),
      ),
    );
    unawaited(
      dialogFuture.then((_) {
        // 点击遮罩/返回键关闭（非本方法代码关闭）同样视为取消
        if (!dialogClosed) {
          dialogClosed = true;
          markCanceled();
        }
      }),
    );

    T? value;
    Object? error;
    try {
      value = await task(control);
    } catch (e) {
      error = e;
    }
    if (control.isCanceled) {
      control.dispose();
      return const _BusyResult.canceled();
    }
    if (mounted) {
      closeDialog();
      setState(() => _busy = false);
    } else {
      dialogClosed = true;
      _busy = false;
    }
    control.dispose();
    return _BusyResult.task(value, error);
  }

  /// 恢复过程中的错误对话框：说明出错并提供「从本地备份恢复」入口
  /// （确认后打开本地文件选择器，对齐参考版 RestoreErrorDialog）
  Future<void> _showRestoreErrorDialog(String reason) async {
    if (!mounted) return;
    final startLocal = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surfaceContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        title: Text(AppStrings.restore),
        content: Text(AppStrings.onboardingRestoreErrorDialog(reason)),
        actions: [
          FilledButton(
            key: const ValueKey('onboardingRestoreErrorConfirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(AppStrings.confirm),
          ),
        ],
      ),
    );
    if (startLocal != true || !mounted) return;
    await _restoreFromLocalFile();
  }

  /// 从本地备份恢复：选择备份文件后进入恢复链（对齐设置页本地恢复）
  Future<void> _restoreFromLocalFile() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: AppStrings.webdavPickLocalBackup,
      type: FileType.custom,
      allowedExtensions: ['json', 'zip'],
    );
    final backupPath = result?.files.single.path;
    if (backupPath == null || !mounted) return;
    await _restoreLocalBackup(backupPath);
  }

  /// 本地备份恢复全链（探测密码 → 可选密码重试循环 → 进度框恢复）
  Future<void> _restoreLocalBackup(String backupPath) async {
    if (!mounted || _busy) return;
    final isZip = WebDavRestoreService.isZipBackupFile(backupPath);
    if (isZip) {
      final ignore = await _settings.getRestoreIgnoreConfig();
      if (!mounted) return;
      if (ignore.values.any((enabled) => enabled)) {
        _showSnack(AppStrings.webdavZipBypassUnsupported);
      }
    }

    final inspectRun = await _runProgress<BackupInspectInfo>(
      AppStrings.webdavCheckingBackup,
      (_) => ref.read(bookApiProvider).backupInspect(backupPath),
    );
    if (!mounted || !inspectRun.ran || inspectRun.canceled) return;
    if (inspectRun.error != null) {
      _showSnack(
        AppStrings.webdavInspectFailed(errorMessage(inspectRun.error!)),
      );
      return;
    }
    final inspect = inspectRun.value;
    if (inspect?.passwordRequired ?? false) {
      await _promptLocalRestoreWithPassword(backupPath, inspect!, isZip);
      return;
    }

    // 恢复写库阶段不可取消：底层恢复不可中断，锁定进度框按正常结果流程处理
    final restoreRun = await _runProgress<RestoreSummary?>(
      AppStrings.webdavRestoring,
      (_) => _performLocalRestore(backupPath, isZipContainer: isZip),
      cancelable: false,
    );
    if (!mounted || !restoreRun.ran || restoreRun.canceled) return;
    final error = restoreRun.error;
    if (error == null) {
      final summary = restoreRun.value;
      if (summary == null) {
        _showSnack(AppStrings.webdavBusyHint);
        return;
      }
      _showSnack(restoreOutcomeMessage(summary));
      return;
    }
    if (isZip && isBackupPasswordRequired(error)) {
      await _promptLocalRestoreWithPassword(
        backupPath,
        inspect ??
            const BackupInspectInfo(
              format: BackupFormat.zip,
              passwordRequired: true,
              passwordProtectedFiles: [],
            ),
        true,
      );
      return;
    }
    _showSnack(AppStrings.onboardingLocalRestoreError(errorMessage(error)));
  }

  /// 本地恢复密码重试循环（复用设置页同一密码状态机与密码框）
  Future<void> _promptLocalRestoreWithPassword(
    String backupPath,
    BackupInspectInfo inspect,
    bool isZip,
  ) {
    return runPasswordRestoreLoop(
      inspect: inspect,
      isActive: () => mounted,
      showPasswordDialog: (inspect, initialPassword, errorText) =>
          showBackupPasswordDialog(
            context: context,
            inspect: inspect,
            initialPassword: initialPassword,
            errorText: errorText,
          ),
      runAttempt: (password) async {
        // 恢复写库阶段不可取消：锁定进度框按正常结果流程处理
        final run = await _runProgress<RestoreSummary?>(
          AppStrings.webdavRestoring,
          (_) => _performLocalRestore(
            backupPath,
            password: password,
            isZipContainer: isZip,
          ),
          cancelable: false,
        );
        if (!mounted || !run.ran || run.canceled) return null;
        if (run.error != null) return PasswordRestoreAttempt.failed(run.error!);
        final summary = run.value;
        if (summary == null) return const PasswordRestoreAttempt.busy();
        return PasswordRestoreAttempt.success(summary);
      },
      showSnack: _showSnack,
      showOutcome: (summary) => _showSnack(restoreOutcomeMessage(summary)),
      showFailure: (error) => _showSnack(
        AppStrings.onboardingLocalRestoreError(errorMessage(error)),
      ),
    );
  }

  Future<RestoreSummary?> _performLocalRestore(
    String backupPath, {
    String? password,
    bool? isZipContainer,
  }) {
    return performLocalBackupRestore(
      api: ref.read(bookApiProvider),
      settings: _settings,
      backupPath: backupPath,
      password: password,
      isZipContainer: isZipContainer,
      refresh: _refreshAfterRestore,
    );
  }

  /// 恢复成功后刷新全局状态（对齐设置页 _reloadPrefsAfterRestore）
  Future<void> _refreshAfterRestore() async {
    if (!mounted) return;
    await reloadAppStateAfterBackupRestore(ref);
  }

  static const String _jianGuoYunUrlPrefix =
      'https://dav.jianguoyun.com/dav/';

  /// 获取远端备份列表（对齐参考版 fetchBackups：保存配置 → 列目录 → 选文件）
  Future<void> _fetchBackups() async {
    if (_busy || _webDavBusy) return;
    var savedUrl = '';
    final run = await _runProgress<List<RemoteBackupCandidate>>(
      AppStrings.onboardingLoading,
      (control) async {
        final saved = await _saveWebDavConfig();
        savedUrl = saved.url;
        if (control.isCanceled) return const <RemoteBackupCandidate>[];
        if (saved.url.isEmpty) {
          throw StateError(AppStrings.webdavFillServerFirst);
        }
        return WebDavBackupService(
          api: ref.read(bookApiProvider),
          settings: _settings,
        ).listRemoteBackups();
      },
    );
    if (!mounted || !run.ran || run.canceled) return;
    final error = run.error;
    if (error != null) {
      await _showRestoreErrorDialog(errorMessage(error));
      return;
    }
    final candidates = run.value ?? const <RemoteBackupCandidate>[];
    // 坚果云限制列目录数量：超过 700 条时提示（对齐参考版）
    if (savedUrl.toLowerCase().startsWith(_jianGuoYunUrlPrefix) &&
        candidates.length > 700) {
      _showSnack(AppStrings.onboardingJianguoyunLimit);
    }
    if (candidates.isEmpty) {
      await _showRestoreErrorDialog(AppStrings.webdavNoRemoteBackup);
      return;
    }
    final picked = await showRemoteBackupListSheet(
      context: context,
      candidates: candidates,
    );
    if (picked == null || !mounted) return;
    await _restoreRemoteBackup(picked);
  }

  /// 下载并恢复选中的远端备份（复用设置页 WebDavRestoreService 流程）
  Future<void> _restoreRemoteBackup(RemoteBackupCandidate candidate) async {
    if (!mounted || _busy) return;
    final service = WebDavRestoreService(
      api: ref.read(bookApiProvider),
      settings: _settings,
    );
    WebDavPreparedRemoteBackup? prepared;
    WebDavRestoreRunResult? remoteResult;
    final progress = await _runProgress<WebDavRestoreRunResult?>(
      AppStrings.webdavRestoring,
      (control) async {
        // 下载与探测阶段仍可取消
        final handle = await service.prepareRemoteBackup(
          remoteName: candidate.name,
        );
        prepared = handle;
        if (handle == null || control.isCanceled) return null;
        // 需要密码：保留句柄给密码循环，避免每次重试重新下载整包
        if (handle.passwordRequired) return null;
        // 恢复写库阶段开始：底层恢复不可中断，锁定进度框不再允许取消
        control.lockCancel();
        final run = await service.restorePreparedBackup(
          handle,
          refresh: _refreshAfterRestore,
        );
        remoteResult = run;
        return run;
      },
    );
    final handle = prepared;
    if (!mounted || !progress.ran) {
      if (handle != null) await service.disposePreparedBackup(handle);
      return;
    }
    if (progress.canceled) {
      if (handle != null) await service.disposePreparedBackup(handle);
      return;
    }
    final thrown = progress.error;
    if (thrown != null) {
      if (handle != null) await service.disposePreparedBackup(handle);
      if (mounted) {
        _showSnack(
          AppStrings.onboardingWebDavRestoreError(errorMessage(thrown)),
        );
      }
      return;
    }
    if (handle == null) {
      _showSnack(AppStrings.webdavBusyHint);
      return;
    }
    try {
      final run = remoteResult;
      if (run != null) {
        await _applyRemoteRestoreResult(run, candidate);
        return;
      }
      final inspect = handle.inspect;
      if (inspect == null) {
        _showSnack(AppStrings.webdavEncryptedRemoteUnsupported);
        return;
      }
      await _promptRemoteRestoreWithPassword(
        service,
        handle,
        candidate,
        inspect,
      );
    } finally {
      await service.disposePreparedBackup(handle);
    }
  }

  /// 远端恢复密码重试循环（网络恢复最多 3 次错误，对齐设置页）
  Future<void> _promptRemoteRestoreWithPassword(
    WebDavRestoreService service,
    WebDavPreparedRemoteBackup prepared,
    RemoteBackupCandidate candidate,
    BackupInspectInfo inspect,
  ) {
    return runPasswordRestoreLoop(
      inspect: inspect,
      maxInvalidAttempts: kMaxRemotePasswordAttempts,
      isActive: () => mounted,
      showPasswordDialog: (inspect, initialPassword, errorText) =>
          showBackupPasswordDialog(
            context: context,
            inspect: inspect,
            initialPassword: initialPassword,
            errorText: errorText,
          ),
      runAttempt: (password) async {
        // 恢复写库阶段不可取消：锁定进度框按正常结果流程处理
        final run = await _runProgress<WebDavRestoreRunResult>(
          AppStrings.webdavRestoring,
          (_) => service.restorePreparedBackup(
            prepared,
            password: password,
            refresh: _refreshAfterRestore,
          ),
          cancelable: false,
        );
        if (!mounted || !run.ran || run.canceled) return null;
        if (run.error != null) return PasswordRestoreAttempt.failed(run.error!);
        final restored = run.value;
        if (restored == null) return const PasswordRestoreAttempt.busy();
        switch (restored.status) {
          case WebDavRestoreStatus.success:
            await markRemoteBackupSeen(
              settings: _settings,
              lastModifiedMillis: candidate.lastModifiedMillis,
            );
            return PasswordRestoreAttempt.success(restored.summary);
          case WebDavRestoreStatus.busy:
            return const PasswordRestoreAttempt.busy();
          case WebDavRestoreStatus.passwordRequired:
            return PasswordRestoreAttempt.failed(
              restored.error ?? StateError(AppStrings.webdavStillNeedsPassword),
            );
          case WebDavRestoreStatus.failed:
            return PasswordRestoreAttempt.failed(
              restored.error ?? StateError(AppStrings.restoreFailed),
            );
        }
      },
      showSnack: _showSnack,
      showOutcome: (summary) => _showSnack(restoreOutcomeMessage(summary)),
      showFailure: (error) => _showSnack(
        AppStrings.onboardingWebDavRestoreError(errorMessage(error)),
      ),
    );
  }

  Future<void> _applyRemoteRestoreResult(
    WebDavRestoreRunResult run,
    RemoteBackupCandidate candidate,
  ) async {
    switch (run.status) {
      case WebDavRestoreStatus.success:
        await markRemoteBackupSeen(
          settings: _settings,
          lastModifiedMillis: candidate.lastModifiedMillis,
        );
        if (!mounted) return;
        _showSnack(restoreOutcomeMessage(run.summary));
      case WebDavRestoreStatus.busy:
        _showSnack(AppStrings.webdavBusyHint);
      case WebDavRestoreStatus.failed:
        final error = run.error;
        _showSnack(
          error == null
              ? AppStrings.restoreFailed
              : AppStrings.onboardingWebDavRestoreError(errorMessage(error)),
        );
      case WebDavRestoreStatus.passwordRequired:
        _showSnack(AppStrings.webdavStillNeedsPassword);
    }
  }

  /// 选择本地书籍保存目录并写入 defaultBookTreeUri
  Future<void> _pickBookFolder() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: AppStrings.selectBookFolder,
    );
    if (dir == null || !mounted) return;
    setState(() => _bookFolderUri = dir);
    await _settings.setStringPref(PrefKeys.defaultBookTreeUri, dir);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleBack();
      },
      child: AppScaffold(
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  children: [
                    // logo（参考版为 ic_launcher_foreground；我方复用应用书图标）
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: SizedBox(
                        height: 96,
                        width: 128,
                        child: Center(
                          child: Icon(
                            Symbols.menu_book_rounded,
                            size: 72,
                            color: cs.primary,
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SizedBox(
                        width: double.infinity,
                        child: Text(
                          _pageTitle,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 12),
                      child: SizedBox(
                        width: double.infinity,
                        child: Text(
                          _pageSummary,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                    ),
                    AppLinearProgressIndicator(
                      key: const ValueKey('onboardingProgressBar'),
                      progress: _page / _pageCount,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    layoutBuilder: (currentChild, previousChildren) => Stack(
                      alignment: Alignment.topCenter,
                      children: [
                        ...previousChildren,
                        ?currentChild,
                      ],
                    ),
                    child: KeyedSubtree(
                      key: ValueKey(_page),
                      child: SizedBox(
                        width: double.infinity,
                        child: Card(child: _buildCurrentPage(theme)),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonal(
                    key: const ValueKey('onboardingNextButton'),
                    onPressed: _nextPage,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_nextButtonText),
                        const SizedBox(width: 8),
                        const Icon(Symbols.arrow_forward_rounded, size: 20),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCurrentPage(ThemeData theme) => switch (_page) {
    0 => _buildPrivacyPage(theme),
    1 => _buildWebDavPage(theme),
    2 => _buildBookFolderPage(theme),
    _ => _buildThemePage(),
  };

  /// 第 1 页：隐私政策 + 免责声明（Markdown 渲染，可滚动）
  Widget _buildPrivacyPage(ThemeData theme) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              AppStrings.privacyPolicy,
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.secondary,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: MarkdownBody(
              key: const ValueKey('onboardingPrivacyMarkdown'),
              data: _privacyPolicy,
              styleSheet: helpMarkdownStyleSheet(theme),
              builders: helpMarkdownBuilders(theme),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              AppStrings.disclaimer,
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.secondary,
              ),
            ),
          ),
          MarkdownBody(
            key: const ValueKey('onboardingDisclaimerMarkdown'),
            data: _disclaimer,
            styleSheet: helpMarkdownStyleSheet(theme),
            builders: helpMarkdownBuilders(theme),
          ),
        ],
      ),
    );
  }

  /// 第 2 页：WebDAV 配置（恢复 + 保存并测试连接）与本地密码
  Widget _buildWebDavPage(ThemeData theme) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('onboardingWebDavUrlField'),
            controller: _webDavUrlCtrl,
            decoration: InputDecoration(
              labelText: AppStrings.onboardingWebDavUrlLabel,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('onboardingWebDavAccountField'),
            controller: _webDavAccountCtrl,
            decoration: InputDecoration(
              labelText: AppStrings.onboardingWebDavAccountLabel,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('onboardingWebDavPasswordField'),
            controller: _webDavPasswordCtrl,
            decoration: InputDecoration(
              labelText: AppStrings.onboardingWebDavPasswordLabel,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonal(
                  key: const ValueKey('onboardingRestoreButton'),
                  onPressed: (_busy || _webDavBusy) ? null : _fetchBackups,
                  child: Text(AppStrings.restore),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.tonal(
                  key: const ValueKey('onboardingSaveWebDavButton'),
                  onPressed: (_busy || _webDavBusy)
                      ? null
                      : _saveAndTestWebDav,
                  child: Text(AppStrings.save),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            AppStrings.onboardingLocalPasswordSummary,
            style: theme.textTheme.labelSmall,
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('onboardingLocalPasswordField'),
            controller: _localPasswordCtrl,
            decoration: InputDecoration(
              labelText: AppStrings.setLocalPasswordLabel,
            ),
            onChanged: _onLocalPasswordChanged,
          ),
        ],
      ),
    );
  }

  /// 第 3 页：书籍文件夹
  Widget _buildBookFolderPage(ThemeData theme) {
    final cs = theme.colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            AppStrings.welcomeBookFolderTip,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              AppStrings.selectBookFolder,
              style: theme.textTheme.titleMedium,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _bookFolderUri.isEmpty
                  ? AppStrings.welcomeBookFolderNotSelected
                  : _bookFolderUri,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: FilledButton.tonal(
              key: const ValueKey('onboardingSelectFolderButton'),
              onPressed: _pickBookFolder,
              child: Text(AppStrings.chooseFolderLabel),
            ),
          ),
        ],
      ),
    );
  }

  /// 第 4 页：主题样式（复用深浅模式选择器与现有主题库）
  Widget _buildThemePage() {
    final themeState = ref.watch(themeNotifierProvider);
    final ui = ref.watch(uiSettingsProvider);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ThemeModeSelector(
            selected: themeState.themeMode,
            onChanged: (mode) =>
                ref.read(themeNotifierProvider.notifier).setThemeMode(mode),
            padding: EdgeInsets.zero,
          ),
          const SizedBox(height: 16),
          BuiltinPaletteGrid(
            selectedId: themeState.paletteId,
            dynamicSelected: ui.wallpaperColorFollow,
            onDynamicSelected: () {
              ref
                  .read(uiSettingsProvider.notifier)
                  .setWallpaperColorFollow(true);
            },
            onSelected: (id) async {
              if (ref.read(uiSettingsProvider).wallpaperColorFollow) {
                await ref
                    .read(uiSettingsProvider.notifier)
                    .setWallpaperColorFollow(false);
              }
              await ref.read(themeNotifierProvider.notifier).setPaletteId(id);
            },
          ),
        ],
      ),
    );
  }
}
