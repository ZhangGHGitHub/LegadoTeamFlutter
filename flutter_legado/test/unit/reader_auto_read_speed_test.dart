// 自动翻页速度（autoReadSpeed）存储与迁移测试
//
// 对齐参考版/原版：速度键 `autoReadSpeed`（整数秒，默认 10，范围 1~120）；
// 旧键 `reader_adv_auto_interval`（double 秒）在读取时一次性迁移；
// 旧的开关/方向键 `reader_adv_auto_page_turn` / `reader_adv_auto_forward`
// 不再读取，也不再写入。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/screens/reader_config_panel.dart';
import 'package:flutter_legado/src/services/restore_ignore_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('autoReadSpeed 读取/保存', () {
    test('无键时默认 10 秒', () async {
      SharedPreferences.setMockInitialValues({});
      final cfg = await ReaderAdvancedConfig.load();
      expect(cfg.autoReadSpeed, 10);
    });

    test('新键值按 1~120 夹取', () async {
      SharedPreferences.setMockInitialValues({'autoReadSpeed': 25});
      expect((await ReaderAdvancedConfig.load()).autoReadSpeed, 25);

      SharedPreferences.setMockInitialValues({'autoReadSpeed': 0});
      expect((await ReaderAdvancedConfig.load()).autoReadSpeed, 1);

      SharedPreferences.setMockInitialValues({'autoReadSpeed': 200});
      expect((await ReaderAdvancedConfig.load()).autoReadSpeed, 120);
    });

    test('save 写 autoReadSpeed（夹取 1~120），不再写旧三键', () async {
      SharedPreferences.setMockInitialValues({});
      final cfg = ReaderAdvancedConfig()..autoReadSpeed = 33;
      await cfg.save();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('autoReadSpeed'), 33);
      expect(prefs.get('reader_adv_auto_page_turn'), isNull);
      expect(prefs.get('reader_adv_auto_interval'), isNull);
      expect(prefs.get('reader_adv_auto_forward'), isNull);

      cfg.autoReadSpeed = 999;
      await cfg.save();
      expect(prefs.getInt('autoReadSpeed'), 120);
      expect((await ReaderAdvancedConfig.load()).autoReadSpeed, 120);
    });

    test('copy 保留 autoReadSpeed', () {
      final cfg = ReaderAdvancedConfig()..autoReadSpeed = 42;
      expect(cfg.copy().autoReadSpeed, 42);
    });
  });

  group('旧键迁移到 autoReadSpeed', () {
    test('新键缺失 + 旧键 reader_adv_auto_interval 有值 → 迁移写入新键', () async {
      SharedPreferences.setMockInitialValues({
        'reader_adv_auto_interval': 25.0,
      });
      final cfg = await ReaderAdvancedConfig.load();
      expect(cfg.autoReadSpeed, 25);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('autoReadSpeed'), 25);
    });

    test('迁移值限制在 1~120', () async {
      SharedPreferences.setMockInitialValues({
        'reader_adv_auto_interval': 300.0,
      });
      expect((await ReaderAdvancedConfig.load()).autoReadSpeed, 120);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('autoReadSpeed'), 120);

      SharedPreferences.setMockInitialValues({'reader_adv_auto_interval': 0.0});
      expect((await ReaderAdvancedConfig.load()).autoReadSpeed, 1);
      final prefs2 = await SharedPreferences.getInstance();
      expect(prefs2.getInt('autoReadSpeed'), 1);
    });

    test('新键已存在时以新键为准，不被旧键覆盖', () async {
      SharedPreferences.setMockInitialValues({
        'autoReadSpeed': 40,
        'reader_adv_auto_interval': 15.0,
      });
      final cfg = await ReaderAdvancedConfig.load();
      expect(cfg.autoReadSpeed, 40);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('autoReadSpeed'), 40);
    });
  });

  group('备份忽略键', () {
    test('readPrefKeys 已包含 autoReadSpeed', () {
      expect(RestoreIgnorePrefs.readPrefKeys, contains('autoReadSpeed'));
    });
  });
}
