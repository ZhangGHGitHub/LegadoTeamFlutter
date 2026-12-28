import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';
import 'package:flutter_legado/src/services/restore_ignore_prefs.dart';
import 'package:flutter_legado/src/services/settings_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RestoreIgnorePrefs.keyIsNotIgnore', () {
    test('默认全部可备份', () {
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(PrefKeys.showRss, const {}),
        isTrue,
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore('reader_font_size', const {}),
        isTrue,
      );
    });

    test('alwaysIgnore 永远跳过', () {
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(PrefKeys.launcherIcon, const {}),
        isFalse,
      );
      // 本地密码属于设备级秘密，任何 ignore 组合下都不得进备份
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(PrefKeys.localPassword, const {}),
        isFalse,
      );
      // [设备验收 P2] 本机备份目录绝对路径属设备级，任何 ignore 组合下
      // 都不得写入备份或被备份值覆盖
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore('app_backup_path', const {}),
        isFalse,
      );
    });

    test('勾选 readConfig 跳过阅读键', () {
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          'reader_font_size',
          {'readConfig': true},
        ),
        isFalse,
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          PrefKeys.showRss,
          {'readConfig': true},
        ),
        isTrue,
      );
    });

    test('勾选 themeMode / showRss / threadCount / bookshelfLayout', () {
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          RestoreIgnorePrefs.themeModeStorageKey,
          {'themeMode': true},
        ),
        isFalse,
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          PrefKeys.showRss,
          {'showRss': true},
        ),
        isFalse,
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          PrefKeys.threadCount,
          {'threadCount': true},
        ),
        isFalse,
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          RestoreIgnorePrefs.bookshelfLayoutStorageKey,
          {'bookshelfLayout': true},
        ),
        isFalse,
      );
      // [批35] 书架展示标签四键同受「忽略书架布局」约束
      for (final key in SettingsService.bookshelfTagPrefKeys) {
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, {'bookshelfLayout': true}),
          isFalse,
          reason: '$key 应随「忽略书架布局」一并排除',
        );
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, const {}),
          isTrue,
          reason: '$key 默认应可备份/恢复',
        );
      }
    });

    test('勾选 themeConfig / coverConfig', () {
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          PrefKeys.cPrimary,
          {'themeConfig': true},
        ),
        isFalse,
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          PrefKeys.coverShowName,
          {'coverConfig': true},
        ),
        isFalse,
      );
    });

    // [设置批2a-1] 护眼模式六键归主题配置组（对齐参考版
    // BackupConfig.themePrefKeys:311-316）
    test('护眼模式六键随 themeConfig 忽略组过滤', () {
      const keys = <String>[
        PrefKeys.eyeProtectionEnabled,
        PrefKeys.colorTemperature,
        PrefKeys.eyeProtectionAutoNight,
        PrefKeys.eyeProtectionSchedule,
        PrefKeys.eyeProtectionStartTime,
        PrefKeys.eyeProtectionEndTime,
      ];
      for (final key in keys) {
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, {'themeConfig': true}),
          isFalse,
          reason: '$key 应随「忽略主题配置」一并排除',
        );
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, const {}),
          isTrue,
          reason: '$key 默认应随备份往返',
        );
        // 与阅读配置互不影响（六键属主题组而非阅读组）
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, {'readConfig': true}),
          isTrue,
          reason: '$key 不应被「忽略阅读配置」误伤',
        );
      }
    });
  });

  group('RestoreIgnorePrefs collect/apply', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        PrefKeys.showRss: false,
        PrefKeys.threadCount: 8,
        'reader_font_size': 20.0,
        PrefKeys.launcherIcon: 'icon_a',
        PrefKeys.localPassword: '1234',
      });
    });

    test('collect 按 ignore 过滤并跳过 alwaysIgnore', () async {
      final collected = await RestoreIgnorePrefs.collectForBackup({
        'readConfig': true,
      });
      expect(collected.containsKey(PrefKeys.showRss), isTrue);
      expect(collected[PrefKeys.showRss], isFalse);
      expect(collected[PrefKeys.threadCount], 8);
      expect(collected.containsKey('reader_font_size'), isFalse);
      expect(collected.containsKey(PrefKeys.launcherIcon), isFalse);
      // 本地密码不写入备份 appPrefs（避免明文口令随备份文件外流）
      expect(collected.containsKey(PrefKeys.localPassword), isFalse);
    });

    test('本地密码不被备份值覆盖', () async {
      await RestoreIgnorePrefs.applyFromBackup(
        {PrefKeys.localPassword: 'backup-password'},
        const {},
      );
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(PrefKeys.localPassword),
        '1234',
        reason: '本机既有本地密码必须保持不变',
      );
    });

    /// [批31] 书源管理「显示书籍数量」偏好随 JSON 备份 appPrefs 往返：
    /// 键名对齐原版 `PreferKey.showSourceBookshelfCount`，默认不写入时关；
    /// 备份/恢复走通用 collectForBackup / applyFromBackup（无专用 ignore 项）。
    test('显示书籍数量偏好随备份往返', () async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.showSourceBookshelfCount: true,
      });
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected[PrefKeys.showSourceBookshelfCount], isTrue);

      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, const {});
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PrefKeys.showSourceBookshelfCount),
        isTrue,
        reason: '恢复后偏好应回到备份值',
      );
    });

    /// [批35] 书架展示标签四键随 JSON 备份 appPrefs 往返；
    /// 勾选「忽略书架布局」时不导出、不覆盖本机值。
    test('书架标签四键随备份往返且受 bookshelfLayout 忽略项约束', () async {
      SharedPreferences.setMockInitialValues({
        SettingsService.bookshelfShowTagKey: true,
        SettingsService.bookshelfShowCustomTagsKey: false,
        SettingsService.bookshelfShowSourceTagsKey: false,
        SettingsService.bookshelfShowWordCountKey: true,
      });
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected[SettingsService.bookshelfShowTagKey], isTrue);
      expect(collected[SettingsService.bookshelfShowCustomTagsKey], isFalse);
      expect(collected[SettingsService.bookshelfShowSourceTagsKey], isFalse);
      expect(collected[SettingsService.bookshelfShowWordCountKey], isTrue);

      // 忽略书架布局 → 四键不导出
      final ignored =
          await RestoreIgnorePrefs.collectForBackup({'bookshelfLayout': true});
      for (final key in SettingsService.bookshelfTagPrefKeys) {
        expect(ignored.containsKey(key), isFalse, reason: '$key 应被忽略项排除');
      }

      // 本机值不得被备份覆盖
      SharedPreferences.setMockInitialValues({
        SettingsService.bookshelfShowCustomTagsKey: true,
      });
      await RestoreIgnorePrefs.applyFromBackup(
        collected,
        {'bookshelfLayout': true},
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(SettingsService.bookshelfShowCustomTagsKey), isTrue,
          reason: '忽略时保留本机值');

      // 不忽略 → 备份值生效
      await RestoreIgnorePrefs.applyFromBackup(collected, const {});
      expect(prefs.getBool(SettingsService.bookshelfShowCustomTagsKey), isFalse);
    });

    /// 自动翻页速度键与旧迁移源键（reader_adv_auto_interval）归入阅读配置：
    /// 勾选「忽略阅读配置」时既不导出也不恢复，避免旧备份写入旧键后被迁移
    /// 覆盖本机速度值。
    test('自动翻页速度与旧迁移键受 readConfig 忽略项约束', () async {
      SharedPreferences.setMockInitialValues({
        'autoReadSpeed': 25,
        'reader_adv_auto_interval': 30.0,
      });
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected['autoReadSpeed'], 25);
      expect(collected['reader_adv_auto_interval'], 30.0);

      final ignoredCollect = await RestoreIgnorePrefs.collectForBackup({
        'readConfig': true,
      });
      expect(ignoredCollect.containsKey('autoReadSpeed'), isFalse);
      expect(ignoredCollect.containsKey('reader_adv_auto_interval'), isFalse);

      // 忽略阅读配置 → 两个键都不写入本机
      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, {'readConfig': true});
      final ignored = await SharedPreferences.getInstance();
      expect(ignored.getInt('autoReadSpeed'), isNull);
      expect(ignored.get('reader_adv_auto_interval'), isNull);

      // 不忽略 → 按备份恢复
      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, const {});
      final restored = await SharedPreferences.getInstance();
      expect(restored.getInt('autoReadSpeed'), 25);
      expect(restored.getDouble('reader_adv_auto_interval'), 30.0);

      for (final key in const ['autoReadSpeed', 'reader_adv_auto_interval']) {
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, {'readConfig': true}),
          isFalse,
          reason: '$key 应受 readConfig 忽略项覆盖',
        );
      }
    });

    /// [批33] 正文上下边距联动随 JSON 备份 appPrefs 往返；
    /// 勾选「忽略阅读配置」时按 readPrefKeys 一并过滤。
    test('边距上下联动偏好随备份往返且受 readConfig 忽略项约束', () async {
      SharedPreferences.setMockInitialValues({
        'paddingTopBottomLinked': true,
      });
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected['paddingTopBottomLinked'], isTrue);

      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, const {});
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('paddingTopBottomLinked'), isTrue);

      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          'paddingTopBottomLinked',
          {'readConfig': true},
        ),
        isFalse,
        reason: '阅读配置忽略项应覆盖边距联动偏好',
      );
    });

    /// [批33b] 正文搜索选项（替换/正则/范围）并入 readPrefKeys：
    /// 勾选「忽略阅读配置」时不随备份覆盖本机搜索习惯。
    test('正文搜索选项受 readConfig 忽略项约束并可随备份往返', () async {
      SharedPreferences.setMockInitialValues({
        'search_content_use_replace': true,
        'search_content_use_regex': true,
        'search_content_scope': 'current_and_network',
      });
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected['search_content_use_replace'], isTrue);
      expect(collected['search_content_use_regex'], isTrue);
      expect(collected['search_content_scope'], 'current_and_network');

      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, const {});
      var prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('search_content_use_replace'), isTrue);
      expect(prefs.getString('search_content_scope'), 'current_and_network');

      // 勾选忽略阅读配置 → 三个键都不恢复
      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, {'readConfig': true});
      prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('search_content_use_replace'), isNull);
      expect(prefs.getBool('search_content_use_regex'), isNull);
      expect(prefs.getString('search_content_scope'), isNull);
      for (final key in const [
        'search_content_use_replace',
        'search_content_use_regex',
        'search_content_scope',
      ]) {
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, {'readConfig': true}),
          isFalse,
          reason: '$key 属阅读偏好，应受 readConfig 忽略项覆盖',
        );
      }
    });

    /// [批38] 阅读主题库/当前 id/网格列数随 JSON 备份 appPrefs 往返；
    /// 勾选「忽略阅读配置」时不覆盖本机主题库。
    test('阅读主题偏好随备份往返且受 readConfig 忽略项约束', () async {
      const themesJson = '[{"id":"theme-1","name":"我的主题","style":{}}]';
      SharedPreferences.setMockInitialValues({
        ReaderThemeService.themesKey: themesJson,
        ReaderThemeService.currentIdKey: 'theme-1',
        ReaderThemeService.gridColumnsKey: 5,
      });
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected[ReaderThemeService.themesKey], themesJson);
      expect(collected[ReaderThemeService.currentIdKey], 'theme-1');
      expect(collected[ReaderThemeService.gridColumnsKey], 5);

      // 不忽略 → 备份值恢复
      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, const {});
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(ReaderThemeService.themesKey), themesJson);
      expect(prefs.getString(ReaderThemeService.currentIdKey), 'theme-1');
      expect(prefs.getInt(ReaderThemeService.gridColumnsKey), 5);

      // 忽略阅读配置 → 三个键都不恢复
      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, {'readConfig': true});
      final ignored = await SharedPreferences.getInstance();
      expect(ignored.getString(ReaderThemeService.themesKey), isNull);
      expect(ignored.getString(ReaderThemeService.currentIdKey), isNull);
      expect(ignored.getInt(ReaderThemeService.gridColumnsKey), isNull);
      for (final key in const [
        ReaderThemeService.themesKey,
        ReaderThemeService.currentIdKey,
        ReaderThemeService.gridColumnsKey,
      ]) {
        expect(
          RestoreIgnorePrefs.keyIsNotIgnore(key, {'readConfig': true}),
          isFalse,
          reason: '$key 属阅读偏好，应受 readConfig 忽略项覆盖',
        );
      }
    });

    /// [UI 四项对齐｜审查轮三建议项] 内置主题内容覆盖键（「恢复 → 应用
    /// 预设」产生）随 JSON 备份 appPrefs 往返；勾选「忽略阅读配置」时
    /// 不导出、不覆盖本机内置主题内容（属 readPrefKeys 阅读偏好组）。
    test('内置主题覆盖键随备份往返且受 readConfig 忽略项约束', () async {
      const overridesJson =
          '{"builtin-preset-1":{"id":"builtin-preset-1","name":"预设3",'
          '"style":{"backgroundColor":"#FFC2D8AA"}}}';
      SharedPreferences.setMockInitialValues({
        ReaderThemeService.builtinOverridesKey: overridesJson,
      });

      // 默认（不忽略）→ 收录进备份
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected[ReaderThemeService.builtinOverridesKey], overridesJson);
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          ReaderThemeService.builtinOverridesKey,
          const {},
        ),
        isTrue,
        reason: '默认应可备份/恢复',
      );

      // 勾选「忽略阅读配置」→ 不导出
      final ignoredCollect = await RestoreIgnorePrefs.collectForBackup({
        'readConfig': true,
      });
      expect(
        ignoredCollect.containsKey(ReaderThemeService.builtinOverridesKey),
        isFalse,
        reason: '内置主题覆盖属阅读偏好，应被 readConfig 忽略项排除',
      );

      // 不忽略 → 备份值恢复
      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(collected, const {});
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(ReaderThemeService.builtinOverridesKey),
        overridesJson,
      );

      // 忽略阅读配置 → 不写入、本机值不被覆盖
      SharedPreferences.setMockInitialValues({});
      await RestoreIgnorePrefs.applyFromBackup(
        collected,
        {'readConfig': true},
      );
      final untouched = await SharedPreferences.getInstance();
      expect(
        untouched.getString(ReaderThemeService.builtinOverridesKey),
        isNull,
        reason: '忽略时不得写入本机',
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          ReaderThemeService.builtinOverridesKey,
          {'readConfig': true},
        ),
        isFalse,
        reason: '该键属阅读偏好，应受 readConfig 忽略项覆盖',
      );
    });

    test('apply 尊重 ignore 不覆盖本地项', () async {      await RestoreIgnorePrefs.applyFromBackup(
        {
          PrefKeys.showRss: true,
          PrefKeys.threadCount: 32,
          'reader_font_size': 14.0,
        },
        {
          'showRss': true,
          'readConfig': false,
        },
      );
      final prefs = await SharedPreferences.getInstance();
      // showRss 忽略 → 保持 mock 初始 false
      expect(prefs.getBool(PrefKeys.showRss), isFalse);
      expect(prefs.getInt(PrefKeys.threadCount), 32);
      expect(prefs.getDouble('reader_font_size'), 14.0);
    });
  });

  // ─── 批17c P2-3：其他敏感偏好不得明文进备份 ──────────────────────────
  group('敏感偏好不进备份（P2-3）', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        PrefKeys.localPassword: 'app-lock-secret',
        'sync_webdav_password': 'webdav-secret',
        'remote_servers':
            '[{"id":1,"name":"我的网盘","url":"https://dav.example/",'
                '"username":"alice","password":"dav-secret"}]',
        PrefKeys.showRss: false,
      });
    });

    test('WebDAV 同步密码恒不备份、不被备份值覆盖', () async {
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          'sync_webdav_password',
          const {},
        ),
        isFalse,
        reason: '设备级秘密在任何 ignore 组合下都不得进备份',
      );
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected.containsKey('sync_webdav_password'), isFalse);

      await RestoreIgnorePrefs.applyFromBackup(
        {'sync_webdav_password': 'backup-secret'},
        const {},
      );
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('sync_webdav_password'),
        'webdav-secret',
        reason: '本机 WebDAV 密码必须保持不变',
      );
    });

    test('远程书库服务器不写入新备份（改由 servers 表承载）', () async {
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(
        collected.containsKey('remote_servers'),
        isFalse,
        reason: '批18a 起新备份由 servers 段承载，旧偏好整键不导出',
      );
      expect(
        RestoreIgnorePrefs.backupExcludedKeys,
        contains('remote_servers'),
      );
      expect(
        RestoreIgnorePrefs.alwaysIgnoreKeys,
        isNot(contains('remote_servers')),
        reason: '旧备份仍需可读：不得塞进 alwaysIgnoreKeys',
      );
    });

    test('新备份排除本机备份目录与远程书库迁移标记', () async {
      SharedPreferences.setMockInitialValues({
        'app_backup_path': 'D:/legado-backup',
        'remote_servers_migrated': true,
        'themeMode': 'dark',
      });
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});

      expect(
        collected.containsKey('app_backup_path'),
        isFalse,
        reason: '本机备份目录绝对路径不得随备份外带',
      );
      expect(
        collected.containsKey('remote_servers_migrated'),
        isFalse,
        reason: '迁移标记属设备级一次性状态，新备份不写',
      );
      expect(collected['themeMode'], 'dark', reason: '普通偏好照常备份');
      expect(
        RestoreIgnorePrefs.alwaysIgnoreKeys,
        contains('app_backup_path'),
      );
      expect(
        RestoreIgnorePrefs.backupExcludedKeys,
        contains('remote_servers_migrated'),
      );
      expect(
        RestoreIgnorePrefs.alwaysIgnoreKeys,
        isNot(contains('remote_servers_migrated')),
        reason: '旧备份仍需可读取/应用，不能整键忽略',
      );
    });

    test('恢复不覆盖本机 app_backup_path；旧备份迁移标记仍可应用', () async {
      SharedPreferences.setMockInitialValues({
        'app_backup_path': 'D:/local-backup',
        'remote_servers_migrated': false,
      });

      await RestoreIgnorePrefs.applyFromBackup(
        {
          'app_backup_path': 'E:/remote-backup',
          'remote_servers_migrated': true,
        },
        const {},
      );

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('app_backup_path'),
        'D:/local-backup',
        reason: '设备级备份目录必须保留本机值',
      );
      expect(
        prefs.getBool('remote_servers_migrated'),
        isTrue,
        reason: '旧备份含迁移标记时仍应用于目标设备（仅新备份不写）',
      );
    });

    test('备份 JSON（appPrefs）扫描：不含任何敏感明文', () async {
      final appPrefs = await RestoreIgnorePrefs.collectForBackup(const {});
      final backupJson =
          const JsonEncoder.withIndent('  ').convert({'appPrefs': appPrefs});
      for (final secret in [
        'app-lock-secret',
        'webdav-secret',
        'dav-secret',
      ]) {
        expect(
          backupJson.contains(secret),
          isFalse,
          reason: '备份明文不得包含敏感值: $secret',
        );
      }
      // 键名层面也不得出现（避免「空值占位」诱导后续误接）
      expect(backupJson.contains(PrefKeys.localPassword), isFalse);
      expect(backupJson.contains('sync_webdav_password'), isFalse);
      expect(
        backupJson.contains('remote_servers'),
        isFalse,
        reason: '新备份不导出远程书库旧偏好（服务器由 servers 段承载）',
      );
    });

    test('恢复远程书库：非敏感字段覆盖，本机密码保留', () async {
      // 备份来自另一台手机：同 id 但 url/username 更新，且（旧版/第三方
      // 备份）携带了明文 password
      await RestoreIgnorePrefs.applyFromBackup(
        {
          'remote_servers': jsonEncode([
            {
              'id': 1,
              'name': '我的网盘（新）',
              'url': 'https://dav2.example/',
              'username': 'alice',
              'password': 'backup-leaked-secret',
            },
            {
              'id': 2,
              'name': '新服务器',
              'url': 'https://dav3.example/',
              'username': 'bob',
              'password': 'backup-leaked-secret-2',
            },
          ]),
        },
        const {},
      );
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('remote_servers')!;
      expect(raw, isNot(contains('backup-leaked-secret')));
      final list = (jsonDecode(raw) as List).cast<Map>();
      expect(list, hasLength(2), reason: '备份列表整体替换本机列表');
      expect(list[0]['name'], '我的网盘（新）');
      expect(list[0]['url'], 'https://dav2.example/');
      expect(
        list[0]['password'],
        'dav-secret',
        reason: '同 id 的本机密码必须保留',
      );
      expect(
        list[1].containsKey('password'),
        isFalse,
        reason: '本机无匹配条目的密码置空（不继承备份明文）',
      );
    });

    test('远程书库净化失败形态：不写入备份也不覆盖本机', () async {
      SharedPreferences.setMockInitialValues({
        'remote_servers': 'not-a-json-array',
      });
      final collected = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(collected.containsKey('remote_servers'), isFalse);

      await RestoreIgnorePrefs.applyFromBackup(
        {'remote_servers': 'still-not-json'},
        const {},
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('remote_servers'), 'not-a-json-array');
    });

    // [批17d P3-4] `password` 键名大小写不敏感：本应用恒写小写，但手改 /
    // 第三方产物可能是 Password / PASSWORD——备份侧必须同样剥除，恢复侧
    // 同样不得把它当普通字段写回（仅本应用 schema 的顶层 password）
    test('password 键大小写不敏感剥除（恢复侧合并）', () async {
      final merged = await RestoreIgnorePrefs.mergeRemoteServersFromBackup(
        jsonEncode([
          {
            'id': 1,
            'name': '我的网盘',
            'url': 'https://dav.example/',
            'username': 'alice',
            'Password': 'upper-secret',
            'PASSWORD': 'upper-secret-2',
            'note': '保留',
          },
        ]),
        localPasswordsById: const {},
        localPasswordsByEndpoint: const {},
      );
      expect(merged, isNotNull);
      expect(merged, isNot(contains('upper-secret')), reason: '大写键的口令不得进本机');
      expect(merged!.toLowerCase(), isNot(contains('password')));
      final server = (jsonDecode(merged) as List).first as Map;
      expect(server['id'], 1);
      expect(server['username'], 'alice');
      expect(server['note'], '保留', reason: '仅剥除 password 键，其余字段原样保留');
    });

    test('恢复时密码优先取 servers 表索引（不再依赖旧偏好）', () async {
      // 旧偏好里的密码已过期（批18a 后不再更新）
      SharedPreferences.setMockInitialValues({
        'remote_servers':
            '[{"id":1,"name":"旧","url":"https://old/","username":"u",'
                '"password":"stale-prefs-password"}]',
      });
      final merged = await RestoreIgnorePrefs.mergeRemoteServersFromBackup(
        jsonEncode([
          {
            'id': 1,
            'name': '新',
            'url': 'https://new/',
            'username': 'u2',
            'password': 'backup-leaked-secret',
          },
          {
            'id': 2,
            'name': '按端点匹配',
            'url': 'https://endpoint/',
            'username': 'bob',
          },
        ]),
        localPasswordsById: {1: 'db-password'},
        localPasswordsByEndpoint: {
          'https://endpoint/\u0000bob': 'endpoint-password',
        },
      );

      final list = (jsonDecode(merged!) as List).cast<Map>();
      expect(list[0]['password'], 'db-password',
          reason: '同 id 取 DB 密码，不取过期偏好/备份明文');
      expect(list[1]['password'], 'endpoint-password',
          reason: 'id 不匹配时按 url+username 匹配 DB 密码');
      expect(merged, isNot(contains('backup-leaked-secret')));
      expect(merged, isNot(contains('stale-prefs-password')));
    });

    test('password 键大小写不敏感剥除（恢复侧）', () async {
      // 本机已有同 id 条目（小写 password 为本机密码）
      SharedPreferences.setMockInitialValues({
        'remote_servers': '[{"id":1,"name":"本机网盘","url":"https://dav.example/",'
            '"username":"alice","password":"dav-secret"}]',
      });
      await RestoreIgnorePrefs.applyFromBackup(
        {
          'remote_servers': jsonEncode([
            {
              'id': 1,
              'name': '我的网盘（新）',
              'url': 'https://dav.example/',
              'username': 'alice',
              'Password': 'upper-secret',
            },
            {
              'id': 9,
              'name': '新服务器',
              'url': 'https://dav9.example/',
              'username': 'bob',
              'PASSWORD': 'upper-secret-2',
            },
          ]),
        },
        const {},
      );
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('remote_servers')!;
      expect(raw, isNot(contains('upper-secret')), reason: '备份明文口令不得写回');
      final list = (jsonDecode(raw) as List).cast<Map>();
      expect(list[0]['name'], '我的网盘（新）', reason: '非敏感字段照常覆盖');
      expect(
        list[0]['password'],
        'dav-secret',
        reason: '大写 Password 不影响按 id 取回本机密码',
      );
      expect(
        list[1].keys.map((k) => '$k'.toLowerCase()),
        isNot(contains('password')),
        reason: '本机无匹配条目时不得继承备份明文（含大写键）',
      );
    });
  });
}
