// [首启 4 页引导 | 2026-12-28] 备份恢复共用流程（从 webdav_settings_screen.dart
// 抽出，设置页「备份与恢复」与首启引导第 2 页「恢复」共用，避免两套实现漂移）：
// - 本地恢复互斥全链（含 lastSeenRemoteBackupMtime 推进）；
// - 密码重试循环（本地/网络恢复共用，含错误码判定与提示文案）；
// - 远端已处理基准推进；恢复成功/失败提示文案映射。
//
// UI 部分（进度框/密码框/提示）由调用方以回调注入：设置页走自身
// `_runWithProgress`（不可取消），首启引导走可取消进度框。
import '../constants/pref_keys.dart';
import '../l10n/app_strings.dart';
import '../models/backup_inspect_info.dart';
import '../models/restore_summary.dart';
import '../utils/error_message.dart';
import 'book_api.dart';
import 'local_backup_service.dart';
import 'settings_service.dart';
import 'webdav_restore_service.dart';

/// 网络恢复密码连续错误的最大尝试次数
///
/// 网络恢复每次错误都要重新执行一次恢复链（复用已下载包），为避免无限
/// 重试设为 3 次；本地恢复沿用批17b 的无限重试（不传 maxInvalidAttempts）。
const int kMaxRemotePasswordAttempts = 3;

/// 密码恢复单次尝试结果（本地/网络恢复共用密码循环）
///
/// 与异常区分：任务抛出的异常由 [error] 承载并按密码错误码判定；本类型
/// 只表达「互斥拒绝」与「业务失败」两种正常返回。
class PasswordRestoreAttempt {
  const PasswordRestoreAttempt.success([this.summary])
    : busy = false,
      error = null;

  const PasswordRestoreAttempt.busy()
    : busy = true,
      error = null,
      summary = null;

  const PasswordRestoreAttempt.failed(this.error)
    : busy = false,
      summary = null;

  /// 备份/恢复互斥拒绝（本次未执行，调用方提示稍候）
  final bool busy;

  /// 业务失败异常（null = 成功）
  final Object? error;

  /// 恢复统计（成功时携带，用于「部分配置未恢复」提示）
  final RestoreSummary? summary;
}

/// 是否命中备份密码错误码前缀
///
/// 后端以 `LegadoError::Internal` 返回，Display 形如
/// `Internal error: BACKUP_PASSWORD_INVALID: ...`，按「包含」识别。
bool backupErrorHasPrefix(Object error, String prefix) =>
    rawErrorMessage(error).contains(prefix);

/// 是否为「备份密码错误」
bool isBackupPasswordInvalid(Object error) =>
    backupErrorHasPrefix(error, kBackupPasswordInvalidCode);

/// 是否为「备份需要密码」
bool isBackupPasswordRequired(Object error) =>
    backupErrorHasPrefix(error, kBackupPasswordRequiredCode);

/// 恢复成功提示：区分「完全恢复」与「部分服务器配置未恢复」
String restoreOutcomeMessage(RestoreSummary? summary) {
  final skipped = summary?.skippedServerConfigs ?? 0;
  return skipped > 0
      ? AppStrings.restorePartialSkippedServerConfigs(skipped)
      : AppStrings.restoreSuccess;
}

/// 恢复失败提示（加密内容损坏单独文案，其余走统一错误映射）
String restoreFailureMessage(Object error) {
  if (backupErrorHasPrefix(error, kBackupEncryptedContentCorruptCode)) {
    return AppStrings.webdavBackupCorrupted;
  }
  return AppStrings.restoreFailedWithReason(errorMessage(error));
}

/// 远端备份恢复成功后推进 `lastSeenRemoteBackupMtime`（只前进不调低）
///
/// seen 是「已处理过的最新远端时间」基准，调低会导致启动检查重复提示
/// 同一份（或更旧的）远端备份。
Future<void> markRemoteBackupSeen({
  required SettingsService settings,
  required int lastModifiedMillis,
}) async {
  final existingSeen = await settings.getIntPref(
    PrefKeys.lastSeenRemoteBackupMtime,
    defaultValue: 0,
  );
  final nextSeen = lastModifiedMillis > existingSeen
      ? lastModifiedMillis
      : existingSeen;
  await settings.setIntPref(PrefKeys.lastSeenRemoteBackupMtime, nextSeen);
}

/// 执行本地备份恢复全链（互斥 + 偏好回填 + 业务表恢复 + 刷新 + seen 更新）
///
/// 批40 回修 P2-2：整条恢复链跑在 `LocalBackupService.runExclusiveRestore`
/// 内（与手动/自动备份共用互斥）；返回 null = 已有备份/恢复执行中，本次未
/// 执行（调用方提示稍候，不得提示成功）。
///
/// 恢复成功后记录 `lastSeenRemoteBackupMtime=now`（不改 `lastBackup`，避免
/// 推迟自动备份周期），避免下次启动又提示恢复更旧的远端备份。
Future<RestoreSummary?> performLocalBackupRestore({
  required BookApi api,
  required SettingsService settings,
  required String backupPath,
  String? password,
  bool? isZipContainer,
  Future<void> Function()? refresh,
}) async {
  return LocalBackupService.instance.runExclusiveRestore(() async {
    final summary = await WebDavRestoreService(
      api: api,
      settings: settings,
    ).restoreBackupFile(
      backupPath,
      password: password,
      isZipContainer: isZipContainer,
      refresh: refresh,
    );
    final existingSeen = await settings.getIntPref(
      PrefKeys.lastSeenRemoteBackupMtime,
      defaultValue: 0,
    );
    final nowMillis = DateTime.now().millisecondsSinceEpoch;
    if (nowMillis > existingSeen) {
      await settings.setIntPref(
        PrefKeys.lastSeenRemoteBackupMtime,
        nowMillis,
      );
    }
    return summary;
  });
}

/// 备份密码重试循环（本地/网络恢复共用）
///
/// 每轮：弹密码框 → 关闭后经 [runAttempt]（调用方负责进度 UI/取消）执行
/// 一次尝试 → 判定：
/// - 成功：经 [showOutcome] 提示并结束；
/// - 互斥拒绝（busy）：提示稍候并结束；
/// - `BACKUP_PASSWORD_INVALID` 且未达 [maxInvalidAttempts]：重开密码框
///   并内联提示「密码错误或备份已损坏，请重试」，保留上次输入便于修改；
/// - `BACKUP_PASSWORD_INVALID` 达到 [maxInvalidAttempts]：中止并提示；
///   [maxInvalidAttempts] 为 null 时不设上限（本地恢复保持原行为）；
/// - `BACKUP_PASSWORD_REQUIRED`（防御，如探测后文件被替换）：重开密码框；
/// - 其他：经 [showFailure] 提示并结束。
///
/// 用户取消密码框即中止：不调用 [runAttempt]（零写入）。`runAttempt`
/// 返回 null 表示未执行（互斥拒绝/取消/页面销毁），循环直接结束。
Future<void> runPasswordRestoreLoop({
  required BackupInspectInfo inspect,
  required Future<String?> Function(
    BackupInspectInfo inspect,
    String initialPassword,
    String? errorText,
  ) showPasswordDialog,
  required Future<PasswordRestoreAttempt?> Function(String password) runAttempt,
  required bool Function() isActive,
  required void Function(String message) showSnack,
  required void Function(RestoreSummary? summary) showOutcome,
  required void Function(Object error) showFailure,
  int? maxInvalidAttempts,
}) async {
  var lastPassword = '';
  String? inlineError;
  var invalidAttempts = 0;
  while (isActive()) {
    final password = await showPasswordDialog(inspect, lastPassword, inlineError);
    // 取消：中止恢复（此前未发生任何写入）
    if (password == null || !isActive()) return;
    lastPassword = password;
    inlineError = null;

    final outcome = await runAttempt(password);
    if (!isActive() || outcome == null) return;
    if (outcome.busy) {
      // 备份/恢复互斥拒绝（批40 回修 P2-2）：中止循环（不重开密码框）
      showSnack(AppStrings.webdavBusyHint);
      return;
    }
    final failure = outcome.error;
    if (failure == null) {
      showOutcome(outcome.summary);
      return;
    }
    if (isBackupPasswordInvalid(failure)) {
      invalidAttempts++;
      if (maxInvalidAttempts != null &&
          invalidAttempts >= maxInvalidAttempts) {
        showSnack(AppStrings.webdavTooManyPasswordAttempts);
        return;
      }
      // 密码错误：进度框已关闭，重开密码框并保留输入
      inlineError = AppStrings.webdavWrongPassword;
      continue;
    }
    if (isBackupPasswordRequired(failure)) {
      continue;
    }
    showFailure(failure);
    return;
  }
}
