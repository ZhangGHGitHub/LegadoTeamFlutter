import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/legado_app_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider, ChangeNotifierProvider;

import '../l10n/app_strings.dart';
import '../models/models.dart';
import '../providers/bookshelf/bookshelf_notifier.dart';
import '../providers/privacy/privacy_content_notifier.dart';
import '../providers/providers.dart';
import '../services/book_api.dart';
import '../services/privacy_record_alias_store.dart';
import '../widgets/app_progress_indicator.dart';
import '../widgets/book_cover.dart';
import '../widgets/character_manage_dialog.dart';
import 'edit_book_info_tag_editor.dart';
import '../utils/book_open_utils.dart';
import '../utils/error_message.dart';

/// 书籍信息编辑页面
///
/// 对齐 Android 原版 BookInfoEditActivity：可编辑书名、作者、封面地址与简介；
/// 自定义标签编辑对齐参考版 `BookInfoEditScreen.kt` 的 KindEditor
/// （见 [BookTagEditor]）。保存时调用 [BookApi.updateBook]，成功后返回
/// `true` 以便上一页刷新。
class EditBookInfoScreen extends ConsumerStatefulWidget {
  /// 待编辑的书籍对象
  final Book book;

  const EditBookInfoScreen({super.key, required this.book});

  @override
  ConsumerState<EditBookInfoScreen> createState() => _EditBookInfoScreenState();
}

class _EditBookInfoScreenState extends ConsumerState<EditBookInfoScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _authorCtrl;
  late final TextEditingController _coverCtrl;
  late final TextEditingController _introCtrl;

  /// 自定义标签编辑结果（初始值解析自 `Book.customTag`，见 [BookTagEditor]；
  /// 对齐参考版 `BookInfoEditViewModel.loadBook` 的 customTag 解析口径：
  /// 按「,」与「\n」分隔、trim、去空、去重，`BookInfoEditViewModel.kt:69`）
  late List<String> _tags;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final book = widget.book;
    _nameCtrl = TextEditingController(text: book.name);
    _authorCtrl = TextEditingController(text: book.author);
    // 封面优先展示自定义封面，其次原始封面
    _coverCtrl = TextEditingController(
      text: book.customCoverUrl ?? book.coverUrl ?? '',
    );
    // 简介优先展示自定义简介，其次原始简介
    _introCtrl = TextEditingController(
      text: book.customIntro ?? book.intro ?? '',
    );
    _tags = _parseCustomTags(book.customTag);
  }

  /// 解析 customTag 为标签列表（对齐参考版 `splitNotBlank(",", "\n").distinct()`）
  static List<String> _parseCustomTags(String? raw) {
    if (raw == null) return const [];
    final result = <String>[];
    for (final part in raw.split(RegExp(r'[,\n]'))) {
      final tag = part.trim();
      if (tag.isNotEmpty && !result.contains(tag)) result.add(tag);
    }
    return result;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _authorCtrl.dispose();
    _coverCtrl.dispose();
    _introCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // [GLOBALCOMP B4] 页壳统一：AppScaffold（行为等价直通 Scaffold）
    return AppScaffold(
      topBar: LegadoAppBar(
        title: Text(AppStrings.bookInfoEditTitle),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                // [STAGE-UI-P43UNIFY2 B3] 裸环换接统一封装（保留 2dp 实参）
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: AppCircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Symbols.check_rounded, size: 18),
            label: Text(AppStrings.save),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          // [LAYOUT_PLAN P1] 页面水平边距统一 16dp（全局标尺）
          padding: const EdgeInsets.all(16),
          children: [
            // [LAYOUT_PLAN P1] 头部信息进 Card 分组（对标 BookInfo Header 卡）
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: _buildHeader(context),
              ),
            ),
            const SizedBox(height: 12),
            // [R42 阶段 2A | 2026-11-23] 角色卡入口（契约 §2.56）
            //
            // 参考版位置：`BookInfoEditScreen.kt:223` 的 `BookKnowledgeEditCard`
            // 「人物」按钮 → 人物列表页。我方 2A 只做手动建档最小闭环，
            // 把「列表 + 新增 + 编辑 + 删除」收敛进 [CharacterManageDialog]，
            // 不新建独立页面（5 个知识/关系页面明确不在本轮范围）。
            //
            // 仅在线书展示：详情页角色区块对本地书短路（与相关书同口径），
            // 本地书建档后无处可见，故此处同样隐藏，避免「录了看不到」。
            //
            // [标签编辑对齐 2026-12-27] 位置从表单卡之后上移到头部卡之后：
            // 参考版本就把知识/人物卡放在封面行正下方、全部文本字段之前
            // （`BookInfoEditScreen.kt:222-229`）；且原底部位置在 360x753
            // 小窗下距视口底仅约 14px，新增标签编辑区会把它挤出屏幕。
            if (BookOpenUtils.isOnlineBook(widget.book)) ...[
              Card(
                child: ListTile(
                  leading: const Icon(Symbols.group_rounded),
                  title: Text(AppStrings.charactersLabel),
                  subtitle: Text(AppStrings.characterManageEntryDesc),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: _saving ? null : _openCharacterManage,
                ),
              ),
              const SizedBox(height: 12),
            ],
            // [LAYOUT_PLAN P1] 表单字段进 Card 分组（卡内 16dp）
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    TextFormField(
                      controller: _nameCtrl,
                      decoration: InputDecoration(
                        labelText: AppStrings.bookNameTip,
                      ),
                      textInputAction: TextInputAction.next,
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? AppStrings.bookNameRequired
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _authorCtrl,
                      decoration: InputDecoration(
                        labelText: AppStrings.author,
                      ),
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _coverCtrl,
                      decoration: InputDecoration(
                        labelText: AppStrings.coverUrlLabel,
                        hintText: AppStrings.coverUrlHint,
                      ),
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                    // 自定义标签编辑（对齐参考版 KindEditor 位置：源分类与
                    // 简介之间，`BookInfoEditScreen.kt:271-284`）。参考版的
                    // 只读「源分类」（kind）我方编辑页原本就不展示，本轮不新增。
                    BookTagEditor(
                      initialTags: _tags,
                      onTagsChanged: (tags) =>
                          setState(() => _tags = tags),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _introCtrl,
                      decoration: InputDecoration(
                        labelText: AppStrings.bookIntroLabel,
                        alignLabelWithHint: true,
                      ),
                      minLines: 4,
                      maxLines: 10,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 打开角色卡管理对话框
  Future<void> _openCharacterManage() async {
    await showDialog<void>(
      context: context,
      builder: (_) => CharacterManageDialog(bookUrl: widget.book.bookUrl),
    );
  }

  /// 顶部封面预览（对齐原版：左侧封面 + 右侧书名/作者）
  Widget _buildHeader(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BookCover(
          coverUrl: _coverCtrl.text.isNotEmpty ? _coverCtrl.text : null,
          // 设置批6b-1：默认封面/加载失败时绘制当前编辑中的书名与作者
          bookName: _nameCtrl.text,
          bookAuthor: _authorCtrl.text,
          width: 90,
          height: 130,
          borderRadius: 8,
          // [LAYOUT_PLAN P4] 补 heroTag（book-cover: + bookUrl，与详情页同 tag）
          heroTag: 'book-cover:${widget.book.bookUrl}',
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppStrings.bookInfoEditTooltip,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.bookInfoEditHint,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 保存书籍信息
  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);

    try {
      final book = widget.book;
      final name = _nameCtrl.text.trim();
      final author = _authorCtrl.text.trim();
      final coverUrl = _coverCtrl.text.trim();
      final intro = _introCtrl.text.trim();

      // 对齐原版逻辑：与原始值相同时置空自定义字段，避免冗余覆盖
      final customCoverUrl =
          (coverUrl.isEmpty || coverUrl == book.coverUrl) ? null : coverUrl;
      final customIntro =
          (intro.isEmpty || intro == book.intro) ? null : intro;
      // 自定义标签：对齐参考版 `book.customTag = kindList.joinToString(",")
      // .ifBlank { null }`（`BookInfoEditViewModel.kt:146`）——始终以「,」
      // join 写入，空列表置 null；kind（源分类）不受影响。
      final customTag = _tags.isEmpty ? null : _tags.join(',');

      final updated = book.copyWith(
        name: name,
        author: author,
        customCoverUrl: customCoverUrl,
        customIntro: customIntro,
        customTag: customTag,
      );

      // [审查 P2-3] 改名/改作者后，readRecord / bookmarks 行仍持旧「书名+
      // 作者」，脱敏反查（按当前 books.name 匹配）会落空并 fail-open 显示
      // 旧书名。先按稳定标识 bookUrl 登记旧名别名，再落库：
      // 注册失败只记日志（不改名阻断），updateBook 失败时别名也无害
      // （旧键仍指向同一本书）。
      final renamed = name != book.name || author != book.author;
      if (renamed) {
        await const PrivacyRecordAliasStore().register(
          oldName: book.name,
          oldAuthor: book.author,
          bookUrl: book.bookUrl,
        );
      }

      final api = ref.read(bookApiProvider);
      await api.updateBook(updated);

      // [同步修复 | 20261227] 书名/作者/封面/简介已改变：同步刷新书架
      // 通知器（沿用书架管理/分组管理页的既有做法）。放在保存单点即覆盖
      // 全部调用方（详情页顶栏编辑图标、详情页菜单「编辑」等），否则
      // 书架上仍显示旧信息。
      await ref.read(bookshelfNotifierProvider.notifier).refresh();

      // 重读隐私快照，让阅读记录/书签列表立即用新别名反查（否则上一轮
      // 快照会缓存到下次启动）。失败不阻断保存。
      if (renamed) {
        try {
          await ref.read(privacyContentProvider.notifier).refresh();
        } catch (e) {
          debugPrint('[隐私] 改名后刷新隐私快照失败（下次加载生效）：$e');
        }
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.bookInfoSaved)),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.bookInfoSaveFailed(errorMessage(e)))),
      );
      setState(() => _saving = false);
    }
  }
}
