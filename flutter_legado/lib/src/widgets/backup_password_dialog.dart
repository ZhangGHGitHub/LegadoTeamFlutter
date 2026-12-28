import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../models/backup_inspect_info.dart';

/// 输入备份密码对话框（批17b；首启引导恢复流程复用）
///
/// - 列出受保护文件的中文标签（`servers.json` → 服务器配置、
///   `cookies.json` → 登录信息、`runtimeSourceCache.json` → 书源运行变量）；
/// - 密码默认隐藏，可切换显示；关闭自动更正/联想输入；
/// - 首次不预填（不复用本机 `localPassword`）；重试时回填上次输入便于修改；
/// - controller 随对话框销毁并清空，密码不落盘、不写日志、不进 prefs。
Future<String?> showBackupPasswordDialog({
  required BuildContext context,
  required BackupInspectInfo inspect,
  String initialPassword = '',
  String? errorText,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _BackupPasswordDialog(
      inspect: inspect,
      initialPassword: initialPassword,
      errorText: errorText,
    ),
  );
}

class _BackupPasswordDialog extends StatefulWidget {
  const _BackupPasswordDialog({
    required this.inspect,
    this.initialPassword = '',
    this.errorText,
  });

  final BackupInspectInfo inspect;

  /// 上次尝试输入的密码（仅重试回填；首次为空串）
  final String initialPassword;

  /// 内联错误提示（密码错误重试时显示）
  final String? errorText;

  @override
  State<_BackupPasswordDialog> createState() => _BackupPasswordDialogState();
}

class _BackupPasswordDialogState extends State<_BackupPasswordDialog> {
  late final TextEditingController _controller;
  bool _obscure = true;

  /// 本地校验提示（空/纯空白提交时显示，优先于外部传入的重试提示）
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialPassword);
  }

  @override
  void dispose() {
    // 密码不保留：对话框销毁即清空并释放
    _controller.clear();
    _controller.dispose();
    super.dispose();
  }

  /// 受保护文件 → 中文标签
  static String _labelFor(String file) => switch (file) {
    'servers.json' => AppStrings.webdavServerConfig,
    'cookies.json' => AppStrings.webdavLoginInfo,
    'runtimeSourceCache.json' => AppStrings.webdavSourceVariables,
    // 批44：JSON 备份的字段级加密条目（复用同一标签表）
    'directLinkUploadRule.json' => AppStrings.directLinkUploadRulesLabel,
    _ => file,
  };

  /// 提交校验（P2-2）：空/纯空白不得静默成功
  ///
  /// 后端把空串视作「未提供密码」（空密码密钥）——对仅 servers 加密的包，
  /// 空提交会让 servers 条目 warn 跳过，UI 却提示「恢复成功」，用户静默
  /// 丢失服务器配置。故 `passwordRequired` 为真时必须在对话框内拦截；
  /// **密码原文不 trim**（仅用于判空），含空格的真实密码照原样透传。
  void _submit() {
    final password = _controller.text;
    if (password.trim().isEmpty) {
      setState(() => _validationError = AppStrings.webdavEnterBackupPassword);
      return;
    }
    Navigator.pop(context, password);
  }

  @override
  Widget build(BuildContext context) {
    final files = widget.inspect.passwordProtectedFiles;
    return AlertDialog(
      // [LAYOUT_PLAN P3] Dialog 容器 surfaceContainer 圆角 28dp（全局标尺）
      backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      title: Text(AppStrings.webdavBackupPasswordHint),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppStrings.webdavEncryptedBackupHint),
          if (files.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...files.map((file) => Text('· ${_labelFor(file)}（$file）')),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.visiblePassword,
            textInputAction: TextInputAction.done,
            onChanged: (value) {
              // 用户开始补输：收起本地校验提示（重试提示保留到下一次提交）
              if (_validationError != null && value.trim().isNotEmpty) {
                setState(() => _validationError = null);
              }
            },
            decoration: InputDecoration(
              labelText: AppStrings.webdavBackupPassword,
              errorText: _validationError ?? widget.errorText,
              suffixIcon: IconButton(
                tooltip: _obscure
                    ? AppStrings.webdavShowPassword
                    : AppStrings.webdavHidePassword,
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_rounded
                      : Icons.visibility_rounded,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppStrings.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(AppStrings.confirm)),
      ],
    );
  }
}
