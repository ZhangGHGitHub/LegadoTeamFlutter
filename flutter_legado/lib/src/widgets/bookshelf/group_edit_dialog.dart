import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../l10n/app_strings.dart';
import '../../models/models.dart';
import '../../providers/bookshelf/bookshelf_notifier.dart';
import '../../providers/privacy/privacy_content_notifier.dart';
import '../../providers/privacy/privacy_notifier.dart';
import '../../providers/providers.dart';
import '../../utils/error_message.dart';
import '../confirm_dialog.dart';

/// [书架多选对齐参考版 | 2026-12-27 收尾] 分组新建/编辑对话框（共享部件）
///
/// 原实现位于 `screens/book_group_screen.dart` 的 `_showEditDialog`
/// （分组管理页「新建分组」FAB 与行内编辑钮共用）。为对齐参考版
/// GroupSelectSheet 行内「编辑/新建」打开**同一个**完整分组编辑界面
/// （名称 + 封面 URL + 设为私密分组开关 + 关闭私密的二次确认），
/// 将对话框与落库逻辑原样迁出为本共享函数；分组管理页与书架多选
/// 分组选择面板（group_select_sheet.dart）都调用它，不再各写一份。
///
/// 返回 true = 保存成功（调用方负责刷新自己的分组列表）；
/// false = 用户取消或保存失败（失败时本函数已弹错误 SnackBar）。
Future<bool> showGroupEditDialog({
  required BuildContext context,
  required WidgetRef ref,
  BookGroup? group,
  required List<BookGroup> existingGroups,
}) async {
  // 先等隐私策略/凭据就绪，避免首帧把「设为隐私分组」误置灰
  await ref.read(privacyNotifierProvider.notifier).ensureLoaded();
  if (!context.mounted) return false;
  final isEdit = group != null;
  final nameController = TextEditingController(text: group?.groupName ?? '');
  final coverController = TextEditingController(text: group?.cover ?? '');
  // [批9c] 私密分组开关（对齐参考版 GroupEditSheet）：
  // 新建/普通分组可设；关闭已打开的开关需二次确认。
  // [批9c 回修 P2-3] 未设置隐私密码时置灰并提示，避免无凭据锁死分组。
  final hasPassword = ref.read(privacyNotifierProvider).hasPassword;
  var isPrivate = group?.isPrivate ?? false;
  final canSetPrivate = !isEdit || group.groupId > 0;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: Text(isEdit ? AppStrings.editGroup : AppStrings.newGroup),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                autofocus: true,
                decoration: InputDecoration(labelText: AppStrings.groupNameLabel),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: coverController,
                decoration: InputDecoration(labelText: AppStrings.groupCoverUrlHint),
              ),
              if (canSetPrivate) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const ValueKey('group-private-switch'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(AppStrings.setAsPrivateGroup),
                  subtitle: Text(
                    hasPassword
                        ? AppStrings.groupPrivateHint
                        : AppStrings.setPasswordInPrivacyFirst,
                    key: const ValueKey('group-private-hint'),
                  ),
                  value: isPrivate,
                  onChanged: !hasPassword
                      ? null
                      : (checked) async {
                          if (!checked && group?.isPrivate == true) {
                            final ok = await showConfirmDialog(
                              ctx,
                              title: AppStrings.disablePrivateGroup,
                              content: AppStrings.disablePrivateGroupHint,
                              confirmText: AppStrings.confirm,
                            );
                            if (!ok) return;
                          }
                          setDialogState(() => isPrivate = checked);
                        },
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            key: const ValueKey('group-private-save'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppStrings.save),
          ),
        ],
      ),
    ),
  );

  if (confirmed != true) return false;
  final name = nameController.text.trim();
  if (name.isEmpty) return false;
  if (!context.mounted) return false;

  final api = ref.read(bookApiProvider);
  try {
    if (isEdit) {
      await api.updateBookGroup(
        group.copyWith(
          groupName: name,
          cover: coverController.text.trim().isEmpty
              ? null
              : coverController.text.trim(),
        ),
      );
      // [批9c] updateBookGroup 不带 isPrivate（Rust 保留旧值），
      // 私密位单列落库；返回 false 说明分组行不存在，按失败处理。
      final hit = await api.setBookGroupPrivate(group.groupId, isPrivate);
      if (!hit) throw StateError(AppStrings.bookGroupNotFoundPrivateUnsaved);
    } else {
      final nextOrder = existingGroups.isEmpty
          ? 0
          : existingGroups
                .map((g) => g.order)
                .reduce((a, b) => a > b ? a : b) +
            1;
      final created = await api.addBookGroup(
        BookGroup(
          groupName: name,
          cover: coverController.text.trim().isEmpty
              ? null
              : coverController.text.trim(),
          order: nextOrder,
        ),
      );
      // [批9c] 新建分组固定非私密（Rust 语义），拿到 id 后再落私密位
      if (isPrivate) {
        final hit = await api.setBookGroupPrivate(created.groupId, true);
        if (!hit) {
          throw StateError(AppStrings.bookGroupCreatedPrivateSaveFailed);
        }
      }
    }
    // [批9c] 私密标记变更 → 书架派生过滤/锁定页同步
    await ref.read(privacyContentProvider.notifier).refresh();
    await ref.read(bookshelfNotifierProvider.notifier).refresh();
    return true;
  } catch (e) {
    if (context.mounted) {
      _showErrorSnack(context, AppStrings.saveFailedWith(errorMessage(e)));
    }
    return false;
  }
}

/// 错误 SnackBar（样式对齐 book_group_screen._showError 的 tonal 规范）
void _showErrorSnack(BuildContext context, String msg) {
  // [LAYOUT_PLAN P3] 状态色走 tonal
  final cs = Theme.of(context).colorScheme;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(msg, style: TextStyle(color: cs.onErrorContainer)),
      backgroundColor: cs.errorContainer,
    ),
  );
}