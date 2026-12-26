// 批3（审核 P0-2 整改）：MockBookApi 标签规则真语义单测（契约 §2.57/§2.58）
//
// 验证 Mock 行为贴近 Rust/参考版真实语义——**不可假成功**：
// - highlightTagRule*：自增 id、(order,id) 升序、id>0 upsert、删除幂等、
//   求值（禁用过滤 / 首命中 break / 非法正则跳过 / 空白 title→null /
//   无命中组不输出 / regular 兜底 / 非法 tagsJson 抛错）；
// - tagGroupRule*：CRUD + 全量/单书归组（命中加组、手动组位保留、幂等、
//   书不存在 false）。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';

void main() {
  // addBook/sync 触发 _ensureBooksLoaded（rootBundle 资产加载），需绑定初始化
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MockBookApi 高亮标签规则（契约 §2.57）', () {
    late MockBookApi api;

    setUp(() {
      api = MockBookApi();
    });

    test('save 返回自增 id；list 按 (order, id) 升序', () async {
      final id1 = await api.highlightTagRuleSave(
        ruleJson: jsonEncode({
          'title': 'B',
          'pattern': 'b',
          'enabled': true,
          'order': 2,
        }),
      );
      final id2 = await api.highlightTagRuleSave(
        ruleJson: jsonEncode({
          'title': 'A',
          'pattern': 'a',
          'enabled': true,
          'order': 1,
        }),
      );
      expect(id1, greaterThan(0));
      expect(id2, greaterThan(id1), reason: '自增主键递增');

      final list = jsonDecode(await api.highlightTagRuleList()) as List;
      expect(list.length, 2);
      // order 升序：A(order=1) 在 B(order=2) 前
      expect(list[0]['title'], 'A');
      expect(list[1]['title'], 'B');
    });

    test('save 同 order 按 id 升序', () async {
      await api.highlightTagRuleSave(
        ruleJson: jsonEncode({'title': '甲', 'pattern': 'x', 'order': 0}),
      );
      await api.highlightTagRuleSave(
        ruleJson: jsonEncode({'title': '乙', 'pattern': 'y', 'order': 0}),
      );
      final list = jsonDecode(await api.highlightTagRuleList()) as List;
      expect(list[0]['title'], '甲', reason: '同 order 按 id 升序');
      expect(list[1]['title'], '乙');
    });

    test('save id>0 upsert 覆盖（非假成功：字段真实落库）', () async {
      final id = await api.highlightTagRuleSave(
        ruleJson: jsonEncode({'title': 'X', 'pattern': 'x', 'order': 0}),
      );
      await api.highlightTagRuleSave(
        ruleJson: jsonEncode({
          'id': id,
          'title': 'X2',
          'pattern': 'y',
          'enabled': false,
          'order': 5,
        }),
      );
      final list = jsonDecode(await api.highlightTagRuleList()) as List;
      expect(list.length, 1, reason: 'upsert 不应新增行');
      expect(list[0]['title'], 'X2');
      expect(list[0]['enabled'], false);
      expect(list[0]['order'], 5);
    });

    test('缺省字段归一化（enabled=true、order=0、title/pattern 空串）', () async {
      final id = await api.highlightTagRuleSave(
        ruleJson: jsonEncode({'pattern': 'p'}),
      );
      final list = jsonDecode(await api.highlightTagRuleList()) as List;
      final rule = list.firstWhere((r) => r['id'] == id) as Map;
      expect(rule['enabled'], true);
      expect(rule['order'], 0);
      expect(rule['title'], '');
    });

    test('delete 首次 true、重复 false', () async {
      final id = await api.highlightTagRuleSave(
        ruleJson: jsonEncode({'title': 'D', 'pattern': 'd'}),
      );
      expect(await api.highlightTagRuleDelete(id: id), true);
      expect(await api.highlightTagRuleDelete(id: id), false);
    });

    test('evaluate：禁用过滤 / 首命中 break / 非法正则跳过 / 空白 title→null', () async {
      // 非法正则（跳过，不报错）
      await api.highlightTagRuleSave(
        ruleJson: jsonEncode({
          'title': 'bad',
          'pattern': '(',
          'enabled': true,
          'order': 0,
        }),
      );
      // 早规则（order=1）命中 a、b（首命中即 break，不再看后续规则）
      await api.highlightTagRuleSave(
        ruleJson: jsonEncode({
          'title': 'early',
          'pattern': 'a|b',
          'enabled': true,
          'order': 1,
        }),
      );
      // 晚规则（order=9）命中 c，title 空白 → null
      await api.highlightTagRuleSave(
        ruleJson: jsonEncode({
          'title': '   ',
          'pattern': 'c',
          'enabled': true,
          'order': 9,
        }),
      );
      // 禁用规则（order=2）命中 d——不参与求值
      await api.highlightTagRuleSave(
        ruleJson: jsonEncode({
          'title': 'off',
          'pattern': 'd',
          'enabled': false,
          'order': 2,
        }),
      );

      final eval =
          jsonDecode(
                await api.highlightTagRuleEvaluate(
                  tagsJson: jsonEncode(['a', 'b', 'c', 'd', 'e']),
                ),
              )
              as Map<String, dynamic>;
      final highlighted = eval['highlighted'] as List;
      final regular = eval['regular'] as List;

      // a、b → early 组（首命中 break）；c → order=9 组（title 空白→null）；
      // d 禁用规则不命中 → regular；e 无命中 → regular
      expect(highlighted.length, 2);
      expect(highlighted[0]['title'], 'early');
      expect(highlighted[0]['labels'], ['a', 'b']);
      expect(highlighted[1]['title'], null, reason: '空白 title → null');
      expect(highlighted[1]['labels'], ['c']);
      expect(regular, ['d', 'e']);
    });

    test('evaluate：无命中规则不输出该组', () async {
      await api.highlightTagRuleSave(
        ruleJson: jsonEncode({'title': 'G', 'pattern': 'zzz', 'order': 0}),
      );
      final eval =
          jsonDecode(
                await api.highlightTagRuleEvaluate(
                  tagsJson: jsonEncode(['a', 'b']),
                ),
              )
              as Map<String, dynamic>;
      expect(eval['highlighted'], isEmpty, reason: '无命中的组不输出');
      expect(eval['regular'], ['a', 'b']);
    });

    test('evaluate：无启用规则 → 全部入 regular', () async {
      final eval =
          jsonDecode(
                await api.highlightTagRuleEvaluate(
                  tagsJson: jsonEncode(['x', 'y']),
                ),
              )
              as Map<String, dynamic>;
      expect(eval['highlighted'], isEmpty);
      expect(eval['regular'], ['x', 'y']);
    });

    test('evaluate：非法 tagsJson 抛错（不可假成功）', () async {
      await expectLater(
        api.highlightTagRuleEvaluate(tagsJson: '{invalid'),
        throwsA(anything),
        reason: '非法 JSON 应抛错',
      );
      await expectLater(
        api.highlightTagRuleEvaluate(tagsJson: jsonEncode({'a': 1})),
        throwsA(anything),
        reason: '非数组应抛错',
      );
    });
  });

  group('MockBookApi 标签分组规则（契约 §2.58）', () {
    late MockBookApi api;

    setUp(() {
      api = MockBookApi();
    });

    test('save/list/delete 语义', () async {
      final id = await api.tagGroupRuleSave(
        ruleJson: jsonEncode({'pattern': 'p', 'groupName': 'G', 'order': 0}),
      );
      expect(id, greaterThan(0));
      final list = jsonDecode(await api.tagGroupRuleList()) as List;
      expect(list.length, 1);
      expect(list[0]['groupName'], 'G');
      expect(list[0]['pattern'], 'p');
      expect(await api.tagGroupRuleDelete(id: id), true);
      expect(await api.tagGroupRuleDelete(id: id), false);
    });

    test('sync：命中加组（新组 2^n）、手动组位保留、幂等', () async {
      // 受控书（唯一 bookUrl/标签，种子书标签不含「测试」字样 → changed 精确可断言）
      await api.addBook(
        const Book(
          bookUrl: 'test://sync1',
          name: 'S1',
          kind: '测试甲类',
          group: 0,
        ),
      );
      await api.addBook(
        const Book(
          bookUrl: 'test://sync2',
          name: 'S2',
          kind: '其他',
          customTag: '测试乙签',
          group: 2, // 手动组位（= 种子组「收藏」）
        ),
      );
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '测试甲',
          'groupName': '测试组甲',
          'order': 0,
        }),
      );
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '测试乙',
          'groupName': '测试组乙',
          'order': 1,
        }),
      );

      final changed = await api.tagGroupRuleSync();
      expect(changed, 2, reason: '仅两本受控书命中（种子书不匹配规则）');

      // 自动建的组存在于分组列表；取其真实位掩码断言（不硬编码 2^n 具体值）
      final groups = await api.getBookGroups();
      final bitA =
          groups.firstWhere((g) => g.groupName == '测试组甲').groupId;
      final bitB =
          groups.firstWhere((g) => g.groupName == '测试组乙').groupId;
      expect(bitA & (bitA - 1), 0, reason: '新组 ID 应为 2^n 位掩码');
      expect(bitB & (bitB - 1), 0);

      // sync1：kind 命中 → 叠入新组位（原无组）
      final b1 = await api.getBook('test://sync1');
      expect(b1!.group, bitA);

      // sync2：customTag 命中 → 手动位保留 + 叠入新组位（只加组不摘组）
      final b2 = await api.getBook('test://sync2');
      expect(b2!.group & 2, 2, reason: '手动分组位必须保留');
      expect(b2.group & bitB, bitB, reason: '应叠入新组位');
      expect(b2.group, 2 | bitB);

      // 幂等：二次 sync 无变化
      expect(await api.tagGroupRuleSync(), 0);
    });

    test('sync：同名组复用不重建', () async {
      await api.addBook(
        const Book(
          bookUrl: 'test://reuse1',
          name: 'R1',
          kind: '复用甲',
          group: 0,
        ),
      );
      await api.addBook(
        const Book(
          bookUrl: 'test://reuse2',
          name: 'R2',
          kind: '复用乙',
          group: 0,
        ),
      );
      // 两规则同 groupName → 复用同一组
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '复用甲',
          'groupName': '共享组',
          'order': 0,
        }),
      );
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '复用乙',
          'groupName': '共享组',
          'order': 1,
        }),
      );
      await api.tagGroupRuleSync();
      final groups =
          (await api.getBookGroups()).where((g) => g.groupName == '共享组');
      expect(groups.length, 1, reason: '同名组应复用不重建');
    });

    test('sync：非法正则跳过（不建组）', () async {
      await api.addBook(
        const Book(bookUrl: 'test://bad', name: 'B', kind: 'k', group: 0),
      );
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({'pattern': '(', 'groupName': '坏组', 'order': 0}),
      );
      expect(await api.tagGroupRuleSync(), 0, reason: '全非法规则 → 无变化');
      final groups = await api.getBookGroups();
      expect(groups.any((g) => g.groupName == '坏组'), false);
    });

    test('applyToBook：单书归组、二次无变化、书不存在 false', () async {
      await api.addBook(
        const Book(
          bookUrl: 'test://single',
          name: 'X',
          kind: '唯一标签',
          group: 0,
        ),
      );
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '唯一',
          'groupName': '单书组',
          'order': 0,
        }),
      );
      expect(await api.tagGroupRuleApplyToBook(bookUrl: 'test://single'), true);
      final b = await api.getBook('test://single');
      expect(b!.group, isNot(0));
      // 已归组再应用 → 无变化
      expect(
        await api.tagGroupRuleApplyToBook(bookUrl: 'test://single'),
        false,
      );
      // 书不存在 → false
      expect(
        await api.tagGroupRuleApplyToBook(bookUrl: 'test://nonexistent'),
        false,
      );
    });

    test('save 非法 JSON 抛错（不可假成功）', () async {
      await expectLater(
        api.tagGroupRuleSave(ruleJson: '{invalid'),
        throwsA(anything),
      );
    });
  });
}