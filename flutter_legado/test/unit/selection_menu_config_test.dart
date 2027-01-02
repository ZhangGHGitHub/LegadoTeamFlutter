// [批4c] 选择菜单配置模型测试
//
// 编写：全栈工程师（批4c） ｜ 2026-11-04
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/models/selection_menu_config.dart';
import 'package:flutter_legado/src/screens/reader_config_panel.dart';
import 'package:flutter_legado/src/services/restore_ignore_prefs.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('空配置默认全 14 顺序 state0', () {
    final config = SelectionMenuConfig.decode('');
    expect(config.items, hasLength(14));
    expect(config.items.map((e) => e.id).toList(), SelectionMenuIds.all);
    expect(config.items.every((e) => e.showState == 0), isTrue);
  });

  test('JSON 往返与参考字段（id/enabled/showState）', () {
    final config = SelectionMenuConfig.defaults()
        .moveToState(SelectionMenuIds.copy, 1)
        .moveToState(SelectionMenuIds.share, 2);
    final json = config.encode();
    final first = (jsonDecode(json) as List).first as Map;
    expect(first['id'], SelectionMenuIds.copy);
    expect(first['enabled'], isFalse);
    expect(first['showState'], 1);
    expect(SelectionMenuConfig.decode(json).encode(), json);
  });

  test('enabled 兼容：无 showState 时 false→折叠、true→一级', () {
    final config = SelectionMenuConfig.decode(
      jsonEncode([
        {'id': SelectionMenuIds.copy, 'enabled': false},
        {'id': SelectionMenuIds.share, 'enabled': true},
      ]),
    );
    expect(config.stateOf(SelectionMenuIds.copy), 1);
    expect(config.stateOf(SelectionMenuIds.share), 0);
    // 缺失内置项追加为一级
    expect(config.items, hasLength(14));
    expect(config.stateOf(SelectionMenuIds.mark), 0);
  });

  test('宽松解析：showState/enabled 兼容字符串', () {
    final config = SelectionMenuConfig.decode(
      jsonEncode([
        {'id': SelectionMenuIds.copy, 'showState': '1'},
        {'id': SelectionMenuIds.share, 'showState': '2'},
        {'id': SelectionMenuIds.browser, 'showState': ' 0 '},
        {'id': SelectionMenuIds.aloud, 'enabled': 'false'},
        {'id': SelectionMenuIds.bookmark, 'enabled': '0'},
        {'id': SelectionMenuIds.mark, 'enabled': 'true'},
      ]),
    );
    expect(config.stateOf(SelectionMenuIds.copy), 1);
    expect(config.stateOf(SelectionMenuIds.share), 2);
    expect(config.stateOf(SelectionMenuIds.browser), 0);
    expect(config.stateOf(SelectionMenuIds.aloud), 1);
    expect(config.stateOf(SelectionMenuIds.bookmark), 1);
    expect(config.stateOf(SelectionMenuIds.mark), 0);
  });

  test('非法 JSON/空列表回落默认；未知 id 保留；重复去重', () {
    expect(
      SelectionMenuConfig.decode('bad-json').items.map((e) => e.id).toList(),
      SelectionMenuIds.all,
    );
    expect(
      SelectionMenuConfig.decode('[]').items.map((e) => e.id).toList(),
      SelectionMenuIds.all,
    );

    final config = SelectionMenuConfig.decode(
      jsonEncode([
        {'id': 'menu_unknown', 'showState': 1},
        {'id': SelectionMenuIds.copy, 'showState': 0},
        {'id': SelectionMenuIds.copy, 'showState': 2},
      ]),
    );
    expect(config.itemFor('menu_unknown')?.showState, 1);
    expect(
      config.items.where((e) => e.id == SelectionMenuIds.copy),
      hasLength(1),
    );
    expect(config.stateOf(SelectionMenuIds.copy), 0, reason: '首次出现优先');
  });

  test('state 分区：0 一级 / 1 折叠 / 2 隐藏；未实现 id 不渲染', () {
    final config = SelectionMenuConfig.defaults()
        .moveToState(SelectionMenuIds.copy, 0)
        .moveToState(SelectionMenuIds.share, 1)
        .moveToState(SelectionMenuIds.browser, 2)
        .moveToState(SelectionMenuIds.aiClean, 0)
        .moveToState(SelectionMenuIds.insertBgmBefore, 1);
    final view = config.view;
    expect(view.primary.map((e) => e.id), contains(SelectionMenuIds.copy));
    expect(view.collapsed.map((e) => e.id), contains(SelectionMenuIds.share));
    expect(view.hidden.map((e) => e.id), contains(SelectionMenuIds.browser));
    expect(
      view.active.map((e) => e.id),
      isNot(contains(SelectionMenuIds.browser)),
    );
    expect(
      view.active.map((e) => e.id),
      isNot(contains(SelectionMenuIds.aiClean)),
    );
    expect(
      view.active.map((e) => e.id),
      isNot(contains(SelectionMenuIds.insertBgmBefore)),
    );
  });

  test('组内移动/上下移只作用于已实现项', () {
    final config = SelectionMenuConfig.defaults()
        .moveToState(SelectionMenuIds.copy, 0)
        .moveToState(SelectionMenuIds.share, 0)
        .moveToState(SelectionMenuIds.browser, 0);
    final moved = config.moveWithinGroup(
      SelectionMenuIds.copy,
      SelectionMenuIds.browser,
    );
    final primary = moved.view.primary.map((e) => e.id).toList();
    expect(
      primary.indexOf(SelectionMenuIds.copy),
      greaterThan(primary.indexOf(SelectionMenuIds.share)),
    );

    final down = config.moveBy(SelectionMenuIds.copy, 1);
    expect(down.view.primary.map((e) => e.id).take(2), [
      SelectionMenuIds.share,
      SelectionMenuIds.copy,
    ]);
    // 越界忽略
    expect(config.moveBy(SelectionMenuIds.copy, -1).encode(), config.encode());
  });

  test('ReaderAdvancedConfig 保存 normalize、开关与忽略阅读配置', () async {
    final cfg = await ReaderAdvancedConfig.load();
    cfg.textSelectMenuConfig = jsonEncode([
      {'id': SelectionMenuIds.copy, 'showState': 2},
      {'id': SelectionMenuIds.copy, 'showState': 0},
      {'id': 'menu_unknown'},
    ]);
    cfg.expandTextMenu = true;
    cfg.showSelectMenuIcon = false;
    await cfg.save();

    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(PrefKeys.textSelectMenuConfig)!;
    expect(saved, cfg.textSelectMenuConfig);
    final decoded = SelectionMenuConfig.decode(saved);
    expect(decoded.stateOf(SelectionMenuIds.copy), 2);
    expect(decoded.itemFor('menu_unknown'), isNotNull);

    final loaded = await ReaderAdvancedConfig.load();
    expect(loaded.expandTextMenu, isTrue);
    expect(loaded.showSelectMenuIcon, isFalse);

    // [批②-3 | 审查回修 2027-01-02] 长按菜单三项按参考版真实语义处理：
    // 参考版 `BackupConfig.keyIsNotIgnore` 中 readPrefKeys 是「忽略阅读配置」
    // 勾选时的**过滤名单**（非导出白名单），三键不在任何忽略组内 → 走
    // `else -> true` 分支，任何忽略组合下都随 appPrefs 导出与恢复。
    for (final key in [
      PrefKeys.textSelectMenuConfig,
      PrefKeys.expandTextMenu,
      PrefKeys.showSelectMenuIcon,
    ]) {
      expect(
        RestoreIgnorePrefs.alwaysIgnoreKeys,
        isNot(contains(key)),
        reason: '三键不在任何忽略组，不得整键排除',
      );
      expect(
        RestoreIgnorePrefs.readPrefKeys,
        isNot(contains(key)),
        reason: '三键不进「忽略阅读配置」过滤名单（参考版 readPrefKeys 未收录）',
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(key, const {}),
        isTrue,
        reason: '不勾选任何忽略项时随备份往返',
      );
      for (final ignore in const <Map<String, bool>>[
        {'readConfig': true},
        {'themeConfig': true},
        {'coverConfig': true},
        {'bookshelfLayout': true},
        {'readConfig': true, 'themeConfig': true, 'coverConfig': true},
      ]) {
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, ignore),
          isTrue,
          reason: '任意忽略组合下仍随备份往返（参考版未收录三键）',
        );
      }
    }
  });

  test('长按菜单三项随备份导出与恢复（任意忽略组合）', () async {
    SharedPreferences.setMockInitialValues({
      PrefKeys.textSelectMenuConfig: '[{"id":"menu_copy","showState":2}]',
      PrefKeys.expandTextMenu: true,
      PrefKeys.showSelectMenuIcon: false,
      // 对照用：属于「忽略阅读配置」过滤名单的相邻阅读键
      'autoReadSpeed': 12,
    });
    final exported = await RestoreIgnorePrefs.collectForBackup(const {});
    expect(exported[PrefKeys.textSelectMenuConfig],
        '[{"id":"menu_copy","showState":2}]');
    expect(exported[PrefKeys.expandTextMenu], isTrue);
    expect(exported[PrefKeys.showSelectMenuIcon], isFalse);
    expect(exported['autoReadSpeed'], 12);

    // 勾选「忽略阅读配置」：三键照旧导出，autoReadSpeed 被过滤
    final withIgnore = await RestoreIgnorePrefs.collectForBackup(
      const {'readConfig': true},
    );
    expect(withIgnore.containsKey(PrefKeys.textSelectMenuConfig), isTrue);
    expect(withIgnore.containsKey(PrefKeys.expandTextMenu), isTrue);
    expect(withIgnore.containsKey(PrefKeys.showSelectMenuIcon), isTrue);
    expect(withIgnore.containsKey('autoReadSpeed'), isFalse);

    // 恢复侧同样不被过滤：备份值覆盖本机
    SharedPreferences.setMockInitialValues({
      PrefKeys.expandTextMenu: false,
      PrefKeys.showSelectMenuIcon: true,
    });
    await RestoreIgnorePrefs.applyFromBackup(const {
      PrefKeys.expandTextMenu: true,
      PrefKeys.showSelectMenuIcon: false,
      PrefKeys.textSelectMenuConfig: '[{"id":"menu_copy","showState":2}]',
      'autoReadSpeed': 99,
    }, const {'readConfig': true});
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PrefKeys.expandTextMenu), isTrue);
    expect(prefs.getBool(PrefKeys.showSelectMenuIcon), isFalse);
    expect(
      prefs.getString(PrefKeys.textSelectMenuConfig),
      '[{"id":"menu_copy","showState":2}]',
    );
    expect(prefs.getInt('autoReadSpeed'), isNull, reason: '阅读配置忽略项已过滤');
  });
}
