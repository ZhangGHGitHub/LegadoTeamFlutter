// 阅读主题状态管理（批38｜参考版阅读主题列表管理）
//
// 职责边界（对齐 UI_RESTRUCTURE_PLAN.md §3.2）：
// - 只做「主题列表/当前 id/网格列数」的加载、增删改排序与持久化
// - 不直接改阅读器状态；应用主题（字号/行距/背景/排版落点）由主题页
//   `ReaderThemeScreen` 编排，调用既有 ReaderNotifier / ReaderAdvancedConfig
//
// 编写：全栈工程师（批38） ｜ 2026-10-29
import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../models/reader_theme.dart';
import '../../services/reader_background_image_store.dart';
import '../../services/reader_theme_service.dart';

/// 主题列表状态（不可变）
@immutable
class ReaderThemeState {
  const ReaderThemeState({
    required this.themes,
    this.currentId = '',
    this.gridColumns = ReaderThemeService.defaultGridColumns,
    this.loaded = false,
    this.builtinOverrides = const <String, ReaderTheme>{},
  });

  /// 内置 + 自建（内置恒在最前；内置槽位可被 [builtinOverrides] 原位替换）
  final List<ReaderTheme> themes;

  /// 当前主题 id（空 = 未应用任何命名主题）
  final String currentId;

  /// 网格列数 2..6
  final int gridColumns;

  /// 是否已完成首次本地加载（UI 据此决定要不要显示占位）
  final bool loaded;

  /// 内置主题内容级覆盖（id → 覆盖后的主题；「恢复 → 应用预设」写入，
  /// 见 `ReaderThemeService.builtinOverridesKey`）
  final Map<String, ReaderTheme> builtinOverrides;

  /// 自建主题（管理/排序/删除只作用于这一段）
  List<ReaderTheme> get customThemes => <ReaderTheme>[
    for (final theme in themes)
      if (!theme.builtIn) theme,
  ];

  /// 当前主题（id 不存在时返回 null，例如主题被删除/备份清空）
  ReaderTheme? get currentTheme {
    for (final theme in themes) {
      if (theme.id == currentId) return theme;
    }
    return null;
  }

  /// 当前主题下标（-1 = 无；供「定位当前」使用）
  int get currentIndex {
    for (var i = 0; i < themes.length; i++) {
      if (themes[i].id == currentId) return i;
    }
    return -1;
  }

  ReaderThemeState copyWith({
    List<ReaderTheme>? themes,
    String? currentId,
    int? gridColumns,
    bool? loaded,
    Map<String, ReaderTheme>? builtinOverrides,
  }) {
    return ReaderThemeState(
      themes: themes ?? this.themes,
      currentId: currentId ?? this.currentId,
      gridColumns: gridColumns ?? this.gridColumns,
      loaded: loaded ?? this.loaded,
      builtinOverrides: builtinOverrides ?? this.builtinOverrides,
    );
  }
}

/// 阅读主题 Notifier：启动异步加载 + 修改即时持久化
class ReaderThemeNotifier extends Notifier<ReaderThemeState> {
  final ReaderThemeService _service = ReaderThemeService();

  /// 变更代数：异步加载返回时若用户已改数据，丢弃旧值
  int _generation = 0;

  /// 构建生命周期序号（批38c P2）
  ///
  /// Riverpod 2.x 在 `invalidate` / 依赖变化后**复用同一个 Notifier 实例**
  /// 再次执行 `build()`，且 `ref.onDispose` 在重建前就会触发。因此不能用一次
  /// 性布尔量记录「已销毁」：重建后它仍为 true，新 `_loadLoop` 会立刻返回，
  /// `loaded` 永远停在 false ——设备现象即「备份恢复成功后同一会话打开主题页
  /// 无限转圈、设置入口显示未应用主题」。改为每次 build 递增生命周期序号并
  /// 由异步任务捕获：序号不匹配（已被重建/销毁）即退出，新任务按新序号加载。
  int _lifecycle = 0;

  /// 当前生命周期是否仍存活（区分「已销毁」与「重建后的新序号」）
  bool _alive = false;

  /// 首次加载任务（供变更操作等待）
  ///
  /// 变更前必须等首次加载完成：否则在磁盘主题库尚未读入时改内存状态并
  /// 落盘，会把磁盘上的自建主题整体覆盖掉（首载竞态，批38b 审查 P2-1）。
  Future<void>? _initialLoad;

  @override
  ReaderThemeState build() {
    final lifecycle = ++_lifecycle;
    _alive = true;
    // 重建（invalidate）与最终销毁都会触发：让本生命周期内的异步任务失效
    ref.onDispose(() {
      if (lifecycle != _lifecycle) return;
      _alive = false;
      _lifecycle++;
    });
    _initialLoad = _loadLoop(lifecycle);
    return ReaderThemeState(themes: ReaderThemeService.mergeThemes(const []));
  }

  /// 捕获的 [lifecycle] 是否仍是当前存活生命周期
  bool _isAlive(int lifecycle) => _alive && lifecycle == _lifecycle;

  /// 加载循环：加载期间若被变更打断（[_generation] 变化），丢弃本次结果
  /// 并重新读取，直到成功应用到 state（保证磁盘主题库不会因竞态缺失）。
  ///
  /// [lifecycle] 不匹配时立即退出：provider 已重建/销毁，本次结果作废。
  Future<void> _loadLoop(int lifecycle) async {
    while (_isAlive(lifecycle)) {
      final generation = _generation;
      final custom = await _service.loadCustomThemes();
      final currentId = await _service.loadCurrentId();
      final columns = await _service.loadGridColumns();
      final overrides = await _service.loadBuiltinOverrides();
      if (!_isAlive(lifecycle)) return;
      if (generation != _generation) continue;
      final themes = ReaderThemeService.mergeThemes(
        custom,
        builtinOverrides: overrides,
      );
      state = ReaderThemeState(
        themes: themes,
        // 当前 id 必须真实存在，否则视为未应用（历史/备份脏数据自愈）
        currentId: themes.any((t) => t.id == currentId) ? currentId : '',
        gridColumns: columns,
        loaded: true,
        builtinOverrides: overrides,
      );
      return;
    }
  }

  /// 等待首次加载完成（对外只读入口：跨 Provider 同步点使用，如
  /// `ReaderNotifier` 启动时解析「命名主题背景通道」需要主题库就绪，
  /// 避免首帧拿不到当前主题而回落默认色）
  Future<void> waitUntilLoaded() => _ensureLoaded();

  /// 等待首次加载完成（未完成则等待；加载被丢弃时等待重试后的加载）
  ///
  /// provider 重建/销毁后立即返回，不得再启动加载（否则会空转）。
  Future<void> _ensureLoaded() async {
    final lifecycle = _lifecycle;
    while (_isAlive(lifecycle) && !state.loaded) {
      final pending = _initialLoad ??= _loadLoop(lifecycle);
      await pending;
      if (identical(_initialLoad, pending)) _initialLoad = null;
    }
  }

  /// 名称占用表（内置 + 自建）
  Set<String> get _existingNames => <String>{
    for (final theme in state.themes) theme.name,
  };

  Future<void> _persist() async {
    await _service.saveCustomThemes(state.customThemes);
    await _service.saveCurrentId(state.currentId);
    await _service.saveBuiltinOverrides(state.builtinOverrides);
  }

  /// 自建主题 + 内置（含内容覆盖）合并——state.themes 重建统一入口
  ///
  /// 各变更操作只改自建段/覆盖表，内置槽位恒由 [ReaderThemeService.mergeThemes]
  /// 按当前覆盖还原，避免任何路径把覆盖冲掉。
  List<ReaderTheme> _merged(List<ReaderTheme> customs) =>
      ReaderThemeService.mergeThemes(
        customs,
        builtinOverrides: state.builtinOverrides,
      );

  /// [背景图片] 当前主题库仍引用的背景图存储值（日/夜，去空）
  Iterable<String> get _referencedBackgroundImages => <String>{
    for (final theme in state.themes) ...<String>[
      if (theme.style.bgImage.trim().isNotEmpty) theme.style.bgImage.trim(),
      if (theme.style.nightBgImage.trim().isNotEmpty)
        theme.style.nightBgImage.trim(),
    ],
  };

  /// [背景图片] 主题库变更后回收孤儿图片（尽力而为：基目录不可得/删除失败
  /// 均静默，不阻断主流程）。只扫自有目录 `reader_backgrounds/`，不触碰
  /// 容器背景槽位（[ReaderBackgroundImageStore.cleanupOrphansSync]）。
  Future<void> _cleanupBackgroundImages() async {
    try {
      await ReaderBackgroundImageStore.ensureWarm();
      ReaderBackgroundImageStore.cleanupOrphansSync(
        keep: _referencedBackgroundImages,
      );
    } catch (_) {
      // 清理失败不影响主题库主流程
    }
  }

  /// 应用主题后记录当前 id
  Future<void> markCurrent(String id) async {
    await _ensureLoaded();
    _generation++;
    if (!state.themes.any((theme) => theme.id == id)) return;
    state = state.copyWith(currentId: id);
    await _service.saveCurrentId(id);
  }

  /// 新建主题（名称冲突自动加后缀）
  Future<ReaderTheme> addTheme({
    required String name,
    required ReaderThemeStyle style,
  }) async {
    await _ensureLoaded();
    _generation++;
    final theme = ReaderThemeService.createTheme(
      name: name,
      style: style,
      existingNames: _existingNames,
    );
    state = state.copyWith(
      themes: _merged(<ReaderTheme>[...state.customThemes, theme]),
      loaded: true,
    );
    await _persist();
    return theme;
  }

  /// 重命名（内置主题不可改；名称冲突自动加后缀，与新建/导入一致）
  ///
  /// 返回最终名称（可能带 ` (2)` 后缀），`null` = 重命名失败。
  Future<String?> renameTheme(String id, String name) async {
    await _ensureLoaded();
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final customs = state.customThemes;
    final index = customs.indexWhere((theme) => theme.id == id);
    if (index < 0) return null;
    // 自身原名称不参与冲突判定，否则改名成同名会被加多余后缀
    final otherNames = <String>{
      for (final theme in state.themes)
        if (theme.id != id) theme.name,
    };
    final finalName = uniqueReaderThemeName(trimmed, otherNames);
    _generation++;
    final updated = <ReaderTheme>[
      for (var i = 0; i < customs.length; i++)
        i == index ? customs[i].copyWith(name: finalName) : customs[i],
    ];
    state = state.copyWith(themes: _merged(updated));
    await _persist();
    return finalName;
  }

  /// 更新自建主题样式（背景样式配置面板：日/夜背景色、深色状态栏图标
  /// 等字段可调；整份样式替换，未涉及字段原样保留）
  ///
  /// 内置主题不可改（返回 false，与重命名/删除的钉死规则一致）。
  /// 落盘沿用既有主题库持久化链路（SharedPreferences），无需新外部接口；
  /// 若该主题正被阅读页使用，由页面层负责把背景即时应用上去
  /// （见 `ReaderThemeScreen._applyThemeBackgroundIfCurrent`）。
  Future<bool> updateThemeStyle(String id, ReaderThemeStyle style) async {
    await _ensureLoaded();
    final customs = state.customThemes;
    final index = customs.indexWhere((theme) => theme.id == id);
    if (index < 0) return false;
    // [背景图片] 仅日/夜图片引用变化时回收孤儿（透明度/颜色滑条逐 tick
    // 调用本方法，引用未变时跳过目录扫描）
    final oldStyle = customs[index].style;
    final imageRefsChanged =
        oldStyle.bgImage != style.bgImage ||
        oldStyle.nightBgImage != style.nightBgImage;
    _generation++;
    final updated = <ReaderTheme>[
      for (var i = 0; i < customs.length; i++)
        i == index ? customs[i].copyWith(style: style) : customs[i],
    ];
    state = state.copyWith(themes: _merged(updated));
    await _persist();
    if (imageRefsChanged) unawaited(_cleanupBackgroundImages());
    return true;
  }

  /// 删除自建主题（内置忽略）；删除当前主题时清空当前 id
  Future<int> deleteThemes(Set<String> ids) async {
    await _ensureLoaded();
    final targets = <String>{
      for (final id in ids)
        if (state.customThemes.any((theme) => theme.id == id)) id,
    };
    if (targets.isEmpty) return 0;
    _generation++;
    final remain = <ReaderTheme>[
      for (final theme in state.customThemes)
        if (!targets.contains(theme.id)) theme,
    ];
    final currentRemoved = targets.contains(state.currentId);
    state = state.copyWith(
      themes: _merged(remain),
      currentId: currentRemoved ? '' : state.currentId,
    );
    await _persist();
    // [背景图片] 被删主题独占的图片随之成为孤儿，回收
    unawaited(_cleanupBackgroundImages());
    return targets.length;
  }

  /// 自建主题内上移/下移一位（[delta] 仅 -1/+1；越界忽略）
  Future<bool> moveTheme(String id, int delta) async {
    await _ensureLoaded();
    final customs = state.customThemes;
    final index = customs.indexWhere((theme) => theme.id == id);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= customs.length) return false;
    _generation++;
    final moved = customs.removeAt(index);
    customs.insert(target, moved);
    state = state.copyWith(themes: _merged(customs));
    await _persist();
    return true;
  }

  /// 自建主题内批量置顶/置底（对齐参考版 MoveReadStylesToEdge）
  Future<bool> moveThemesToEdge(Set<String> ids, {required bool toTop}) async {
    await _ensureLoaded();
    final customs = state.customThemes;
    final selected = <ReaderTheme>[
      for (final theme in customs)
        if (ids.contains(theme.id)) theme,
    ];
    if (selected.isEmpty) return false;
    _generation++;
    final remain = <ReaderTheme>[
      for (final theme in customs)
        if (!ids.contains(theme.id)) theme,
    ];
    final ordered = toTop
        ? <ReaderTheme>[...selected, ...remain]
        : <ReaderTheme>[...remain, ...selected];
    state = state.copyWith(themes: _merged(ordered));
    await _persist();
    return true;
  }

  /// 导入 JSON（单份或数组），冲突名称自动加后缀；非法内容抛 [FormatException]
  Future<List<ReaderTheme>> importThemes(String raw) async {
    await _ensureLoaded();
    // 先解析再改状态：解析失败绝不落盘、不动现有列表
    final imported = ReaderThemeService.importThemes(
      raw,
      existingNames: _existingNames,
    );
    _generation++;
    state = state.copyWith(
      themes: _merged(<ReaderTheme>[...state.customThemes, ...imported]),
      loaded: true,
    );
    await _persist();
    // [背景图片] 导入主题可能替换/新增图片引用，回收不再被引用的旧图
    unawaited(_cleanupBackgroundImages());
    return imported;
  }

  /// 把内置预设内容整份应用到主题（背景样式配置面板「恢复」；
  /// 对齐参考版 `applyPreset` 语义）
  ///
  /// 参考版：预设深拷贝 → `replaceConfigAt(styleSelect, copy)` 整份替换
  /// 当前样式条目——名称与全部样式字段随预设，id 与列表位置保留，不删除
  /// 任何主题；无内置门槛（参考版内置槽位同样可被替换）。我方内置主题
  /// 是代码常量（钉死：不可删/改名/排序/改背景色），故内容级覆盖单独落
  /// `builtinOverrides`（持久化键见 `ReaderThemeService.builtinOverridesKey`），
  /// 内置身份与钉死属性不变。
  ///
  /// 返回应用后的主题（`null` = 主题不存在）。
  Future<ReaderTheme?> applyPresetToTheme(String id, ReaderTheme preset) async {
    await _ensureLoaded();
    final matches = state.themes.where((theme) => theme.id == id).toList();
    if (matches.length != 1) return null;
    _generation++;
    var overrides = state.builtinOverrides;
    final customs = state.customThemes;
    if (matches.single.builtIn) {
      overrides = <String, ReaderTheme>{
        ...overrides,
        id: ReaderTheme(
          id: id,
          name: preset.name,
          style: preset.style,
          builtIn: true,
        ),
      };
    } else {
      final index = customs.indexWhere((theme) => theme.id == id);
      if (index < 0) return null;
      customs[index] = ReaderTheme(
        id: id,
        name: preset.name,
        style: preset.style,
      );
    }
    state = state.copyWith(
      themes: ReaderThemeService.mergeThemes(
        customs,
        builtinOverrides: overrides,
      ),
      builtinOverrides: overrides,
      loaded: true,
    );
    await _persist();
    // [背景图片] 预设整份替换样式，日/夜图片引用可能变化，回收孤儿
    unawaited(_cleanupBackgroundImages());
    for (final theme in state.themes) {
      if (theme.id == id) return theme;
    }
    return null;
  }

  /// 恢复默认（Notifier 层）：删除全部自建主题并清除当前主题（内置不可删）
  ///
  /// 页面层「恢复默认」还会随后把阅读样式应用为内置预设1
  /// （见 `ReaderThemeScreen._restoreDefaults`），此方法只负责主题库清理。
  /// 内置主题内容覆盖一并清除（内置回到代码常量原样，与「恢复默认」
  /// 字面语义一致）。
  Future<void> restoreDefaults() async {
    await _ensureLoaded();
    _generation++;
    state = state.copyWith(
      themes: ReaderThemeService.mergeThemes(const []),
      currentId: '',
      loaded: true,
      builtinOverrides: const <String, ReaderTheme>{},
    );
    await _persist();
    // [背景图片] 自建主题全部清空，其独占图片随之回收（内置主题无图）
    unawaited(_cleanupBackgroundImages());
  }

  /// 设置网格列数（2..6，持久化）
  Future<void> setGridColumns(int columns) async {
    await _ensureLoaded();
    _generation++;
    final normalized = ReaderThemeService.normalizeGridColumns(columns);
    state = state.copyWith(gridColumns: normalized);
    await _service.saveGridColumns(normalized);
  }
}

/// 阅读主题 Provider
final readerThemeProvider =
    NotifierProvider<ReaderThemeNotifier, ReaderThemeState>(
      ReaderThemeNotifier.new,
    );
