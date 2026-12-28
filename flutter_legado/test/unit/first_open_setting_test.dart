import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/services/restore_ignore_prefs.dart';
import 'package:flutter_legado/src/services/settings_service.dart';

/// [首启 4 页引导] 首启标志设置项单元测试
///
/// 覆盖：默认视为首次启动、读到即写 false（只显示一次）、clearFirstOpen；
/// 备份导出排除（collectForBackup 不含首启键）、恢复旧备份（无该键）不误改。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SettingsService service;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    service = SettingsService();
  });

  group('首启标志 firstOpen', () {
    test('默认视为首次启动，读到即写 false；二次读取为 false', () async {
      expect(await service.getFirstOpen(), isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PrefKeys.firstOpen),
        isFalse,
        reason: '读过即写为已显示，引导只显示一次',
      );
      expect(await service.getFirstOpen(), isFalse);
    });

    test('已为 false 时保持 false', () async {
      SharedPreferences.setMockInitialValues({PrefKeys.firstOpen: false});
      service = SettingsService();
      expect(await service.getFirstOpen(), isFalse);
      expect(
        (await SharedPreferences.getInstance()).getBool(PrefKeys.firstOpen),
        isFalse,
      );
    });

    test('clearFirstOpen 写为已显示', () async {
      await service.clearFirstOpen();
      expect(
        (await SharedPreferences.getInstance()).getBool(PrefKeys.firstOpen),
        isFalse,
      );
      expect(await service.getFirstOpen(), isFalse);
    });
  });

  group('首启标志不随备份往返', () {
    test('backupExcludedKeys 含 firstOpen，collectForBackup 不导出', () async {
      expect(
        RestoreIgnorePrefs.backupExcludedKeys.contains(PrefKeys.firstOpen),
        isTrue,
      );
      SharedPreferences.setMockInitialValues({
        PrefKeys.firstOpen: true,
        'someOtherKey': 'v',
      });
      final backup = await RestoreIgnorePrefs.collectForBackup(const {});
      expect(backup.containsKey(PrefKeys.firstOpen), isFalse);
      expect(backup['someOtherKey'], 'v');
    });

    test('恢复旧备份（无该键）不误改本机首启标志', () async {
      SharedPreferences.setMockInitialValues({PrefKeys.firstOpen: false});
      await RestoreIgnorePrefs.applyFromBackup(
        {'someOtherKey': 'v'},
        const {},
      );
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PrefKeys.firstOpen),
        isFalse,
        reason: '旧备份不含该键，不得改写本机已显示状态',
      );
    });

    test('恢复旧备份（无该键）不会凭空写入首启键', () async {
      await RestoreIgnorePrefs.applyFromBackup(
        {'someOtherKey': 'v'},
        const {},
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(PrefKeys.firstOpen), isFalse);
      expect(
        await service.getFirstOpen(),
        isTrue,
        reason: '新机仍按首次启动处理',
      );
    });
  });
}
