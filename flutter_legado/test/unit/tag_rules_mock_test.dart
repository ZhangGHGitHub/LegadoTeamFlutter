// 批3（审核 P0-2 整改）：MockBookApi 标签规则真语义单测（契约 §2.57/§2.58）
//
// 验证 Mock 行为贴近 Rust/参考版真实语义——**不可假成功**：
// - highlightTagRule*：自增 id、(order,id) 升序、id>0 upsert、删除幂等、
//   求值（禁用过滤 / 首命中 break / 非法正则跳过 / 空白 title→null /
//   无命中组不输出 / regular 兜底 / 非法 tagsJson 抛错）；
// - tagGroupRule*：CRUD + 全量/单书归组（命中加组、手动组位保留、幂等、
//   书不存在 false）；
// - [步骤 5 第二轮 | 2026-12-27] 写入路径自动归组（契约 §2.2/§2.9/§2.58）：
//   updateBook/addBook/refreshToc 自动分组、重复调用幂等、无规则不变化、
//   保存/删除规则后自动对全部书籍应用规则（不级联摘组）。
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

    test('save 自动全量归组：命中加组（新组 2^n）、手动组位保留、sync 幂等',
        () async {
      // 受控书（唯一 bookUrl/标签，种子书标签不含「测试」字样 → 命中精确可断言）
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
      // 此时无规则：两本书 group 不变
      expect((await api.getBook('test://sync1'))!.group, 0);
      expect((await api.getBook('test://sync2'))!.group, 2);

      // [步骤 5 第二轮 | 契约 §2.58] 保存规则即在同一事务内对书架全部书籍
      // 应用规则（无需再手动 sync）
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '测试甲',
          'groupName': '测试组甲',
          'order': 0,
        }),
      );
      // 第一条规则已即时归组：S1（kind 命中）叠入新组位
      final groupsAfterFirst = await api.getBookGroups();
      final bitA =
          groupsAfterFirst.firstWhere((g) => g.groupName == '测试组甲').groupId;
      expect(bitA & (bitA - 1), 0, reason: '新组 ID 应为 2^n 位掩码');
      expect((await api.getBook('test://sync1'))!.group, bitA);
      expect(
        (await api.getBook('test://sync2'))!.group,
        2,
        reason: 'S2 不匹配第一条规则，仅保留手动组位',
      );

      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '测试乙',
          'groupName': '测试组乙',
          'order': 1,
        }),
      );
      final groups = await api.getBookGroups();
      final bitB =
          groups.firstWhere((g) => g.groupName == '测试组乙').groupId;
      expect(bitB & (bitB - 1), 0);

      // S2：customTag 命中 → 手动位保留 + 叠入新组位（只加组不摘组）
      final b2 = await api.getBook('test://sync2');
      expect(b2!.group & 2, 2, reason: '手动分组位必须保留');
      expect(b2.group & bitB, bitB, reason: '应叠入新组位');
      expect(b2.group, 2 | bitB);

      // 幂等：save 已自动归组，手动「应用归组」二次无变化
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

    test('applyToBook：save 已自动归组、手动摘组后可恢复、书不存在 false',
        () async {
      await api.addBook(
        const Book(
          bookUrl: 'test://single',
          name: 'X',
          kind: '唯一标签',
          group: 0,
        ),
      );
      expect(
        (await api.getBook('test://single'))!.group,
        0,
        reason: '无规则时 addBook 不归组',
      );
      // [步骤 5 第二轮] 保存规则即自动对全部书籍归组
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '唯一',
          'groupName': '单书组',
          'order': 0,
        }),
      );
      final b = await api.getBook('test://single');
      expect(b!.group, isNot(0), reason: 'save 已自动归组');
      // 已归组再手动应用 → 无变化
      expect(
        await api.tagGroupRuleApplyToBook(bookUrl: 'test://single'),
        false,
      );
      // 手动摘掉组位后，单书应用入口可恢复（true 路径仍可达）
      await api.setBookGroup('test://single', 0);
      expect(await api.tagGroupRuleApplyToBook(bookUrl: 'test://single'), true);
      expect((await api.getBook('test://single'))!.group, isNot(0));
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

  // ===== [步骤 5 第二轮 | 2026-12-27] 写入路径自动归组（契约 §2.2/§2.9/§2.58）=====
  // updateBook/addBook/refreshToc 写入时按标签分组规则自动归组；
  // tagGroupRuleSave/tagGroupRuleDelete 之后自动对书架全部书籍应用规则。
  group('MockBookApi 写入路径自动归组（步骤 5 第二轮）', () {
    late MockBookApi api;

    setUp(() {
      api = MockBookApi();
    });

    /// 取指定 groupName 的真实组位掩码（不硬编码 2^n 具体值）
    Future<int> bitOf(String groupName) async {
      final groups = await api.getBookGroups();
      return groups.firstWhere((g) => g.groupName == groupName).groupId;
    }

    test('addBook 自动归组：命中标签并入 group，未命中不变', () async {
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '自动甲',
          'groupName': '自动组甲',
          'order': 0,
        }),
      );
      final bit = await bitOf('自动组甲');

      // kind 命中（customTag + kind 双来源之 kind）
      final added = await api.addBook(
        const Book(
          bookUrl: 'test://auto-add1',
          name: 'AA1',
          kind: '自动甲类',
          group: 0,
        ),
      );
      expect(added.group & bit, bit, reason: '返回实例应携带规则组位');
      expect((await api.getBook('test://auto-add1'))!.group & bit, bit);

      // customTag 命中
      final added2 = await api.addBook(
        const Book(
          bookUrl: 'test://auto-add2',
          name: 'AA2',
          customTag: '自动甲签',
          group: 2, // 手动组位保留
        ),
      );
      expect(added2.group, 2 | bit);

      // 未命中：group 不变
      final added3 = await api.addBook(
        const Book(
          bookUrl: 'test://auto-add3',
          name: 'AA3',
          kind: '不相关',
          group: 0,
        ),
      );
      expect(added3.group, 0);
    });

    test('updateBook 自动归组：标签命中并入 group、手动组位保留、重复调用幂等',
        () async {
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '改签命中',
          'groupName': '更新组',
          'order': 0,
        }),
      );
      final bit = await bitOf('更新组');

      // 先落一本不命中的书（addBook 自动归组不触发），手动组位 2
      await api.addBook(
        const Book(
          bookUrl: 'test://auto-upd',
          name: 'U1',
          kind: '原始分类',
          group: 2,
        ),
      );
      expect((await api.getBook('test://auto-upd'))!.group, 2);

      // 编辑标签命中 → updateBook 自动并入规则组位，手动位保留
      final current = (await api.getBook('test://auto-upd'))!;
      await api.updateBook(current.copyWith(customTag: '改签命中'));
      final after = (await api.getBook('test://auto-upd'))!;
      expect(after.group, 2 | bit, reason: '只加组不摘手动分组');

      // 重复调用幂等：二次 updateBook 无变化
      await api.updateBook(after);
      expect((await api.getBook('test://auto-upd'))!.group, 2 | bit);
    });

    test('refreshToc 自动归组：目录写入事务内对本书应用规则、重复刷新幂等',
        () async {
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '刷新命中',
          'groupName': '刷新组',
          'order': 0,
        }),
      );
      final bit = await bitOf('刷新组');

      await api.addBook(
        const Book(
          bookUrl: 'test://auto-toc',
          name: 'T1',
          kind: '刷新命中',
          group: 0,
        ),
      );
      // addBook 已自动归组 → 先手动摘掉组位，模拟「库内未归组」状态，
      // 以验证 refreshToc 自身的应用（Rust 在目录事务内执行）
      await api.setBookGroup('test://auto-toc', 0);
      expect((await api.getBook('test://auto-toc'))!.group, 0);

      await api.refreshToc('test://auto-toc', 'mock://source');
      expect(
        (await api.getBook('test://auto-toc'))!.group & bit,
        bit,
        reason: 'refreshToc 自动归组',
      );

      // 重复刷新幂等
      await api.refreshToc('test://auto-toc', 'mock://source');
      expect((await api.getBook('test://auto-toc'))!.group, bit);

      // 书不存在：no-op 不抛错
      await api.refreshToc('test://auto-toc-none', 'mock://source');
    });

    test('无规则时：addBook/updateBook/refreshToc 均不改变分组', () async {
      final added = await api.addBook(
        const Book(
          bookUrl: 'test://no-rule',
          name: 'NR',
          kind: '无规则类',
          group: 0,
        ),
      );
      expect(added.group, 0);
      await api.updateBook(added.copyWith(name: 'NR2'));
      expect((await api.getBook('test://no-rule'))!.group, 0);
      await api.refreshToc('test://no-rule', 'mock://source');
      expect((await api.getBook('test://no-rule'))!.group, 0);
      // 种子书同样不受影响（无规则）
      final seed = (await api.getBook('mock://book/5'))!;
      expect(seed.group, 1, reason: '种子书科幻组位不变');
    });

    test('deleteRule：自动应用剩余规则、不级联摘组（已建组与归属保留）',
        () async {
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '删甲',
          'groupName': '删组甲',
          'order': 0,
        }),
      );
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '删乙',
          'groupName': '删组乙',
          'order': 1,
        }),
      );
      await api.addBook(
        const Book(
          bookUrl: 'test://del-a',
          name: 'DA',
          kind: '删甲类',
          group: 0,
        ),
      );
      await api.addBook(
        const Book(
          bookUrl: 'test://del-b',
          name: 'DB',
          customTag: '删乙签',
          group: 0,
        ),
      );
      // 两本书 addBook 时已按各自规则自动归组
      final ga = (await api.getBook('test://del-a'))!;
      final gb = (await api.getBook('test://del-b'))!;
      expect(ga.group, isNot(0));
      expect(gb.group, isNot(0));

      // 取「删甲」规则 id 并删除
      final list = jsonDecode(await api.tagGroupRuleList()) as List<dynamic>;
      final ruleA =
          list.firstWhere((r) => (r as Map)['pattern'] == '删甲') as Map;
      final removed = await api.tagGroupRuleDelete(id: ruleA['id'] as int);
      expect(removed, true);

      // 只加组不摘：删除规则不回收已归组位（不级联删除已建组与书籍归属）
      expect(
        (await api.getBook('test://del-a'))!.group,
        ga.group,
        reason: '删除规则后书籍归属保留',
      );
      expect((await api.getBook('test://del-b'))!.group, gb.group);
      final groups = await api.getBookGroups();
      expect(
        groups.any((g) => g.groupName == '删组甲'),
        true,
        reason: '已建组不级联删除',
      );
      // 剩余规则仍自动生效：删除不存在的 id → false 且无副作用
      expect(await api.tagGroupRuleDelete(id: 999999), false);
    });

    test('save 规则后全书架自动归组（非仅当前操作书）+ 新建分组可见', () async {
      // 三本受控书先落库（无规则 → 不归组）
      for (final entry in const [
        ('test://bulk-1', '批量甲一'),
        ('test://bulk-2', '批量甲二'),
        ('test://bulk-3', '批量乙'),
      ]) {
        await api.addBook(
          Book(
            bookUrl: entry.$1,
            name: entry.$2,
            kind: entry.$2,
            group: 0,
          ),
        );
      }
      expect(await api.tagGroupRuleSync(), 0, reason: '无规则 sync 无变化');

      // 保存一条命中两本书的规则 → 无需手动 sync 即全部归组
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '批量甲',
          'groupName': '批量组',
          'order': 0,
        }),
      );
      final bit = await bitOf('批量组');
      expect((await api.getBook('test://bulk-1'))!.group & bit, bit);
      expect((await api.getBook('test://bulk-2'))!.group & bit, bit);
      expect((await api.getBook('test://bulk-3'))!.group, 0);
      // 新建分组出现在分组列表
      final groups = await api.getBookGroups();
      expect(groups.any((g) => g.groupName == '批量组'), true);
      // 手动 sync 幂等
      expect(await api.tagGroupRuleSync(), 0);
    });
  });

  // ===== [2026-12-27 分组受保护列收敛] 分组写入路径（契约 §2.2）=====
  // setBookGroup 为分组变更的唯一写入口（替换语义，书不存在 fail-closed）；
  // updateBook 整书回写不再写 group 列（手动分组不得被陈旧快照回退），
  // 规则归组仍并入（只加不摘）；addBook 分组按传入对象保存。
  group('MockBookApi 分组受保护列收敛（2026-12-27）', () {
    late MockBookApi api;

    setUp(() {
      api = MockBookApi();
    });

    /// 取指定 groupName 的真实组位掩码（不硬编码 2^n 具体值）
    Future<int> bitOf(String groupName) async {
      final groups = await api.getBookGroups();
      return groups.firstWhere((g) => g.groupName == groupName).groupId;
    }

    test('setBookGroup 替换分组：换组后落库分组是新的值', () async {
      await api.addBook(
        const Book(bookUrl: 'test://grp-1', name: 'G1', group: 2),
      );
      // 详情页换组 / 书架管理页「移动到分组」均走 setBookGroup（替换语义）
      await api.setBookGroup('test://grp-1', 4);
      expect((await api.getBook('test://grp-1'))!.group, 4);
      // 「未分组」（0）也是合法替换
      await api.setBookGroup('test://grp-1', 0);
      expect((await api.getBook('test://grp-1'))!.group, 0);
    });

    test('setBookGroup 书不存在抛错（fail-closed，与 Rust 同口径）', () async {
      await expectLater(
        api.setBookGroup('test://grp-none', 4),
        throwsA(isA<StateError>()),
      );
    });

    test('updateBook 陈旧快照不回退手动分组；非保护列照常更新', () async {
      await api.addBook(
        const Book(bookUrl: 'test://grp-2', name: 'G2', group: 2),
      );
      // 用户在别处换组（2 → 4）；阅读器等仍持有旧对象（group=2）
      await api.setBookGroup('test://grp-2', 4);
      final current = (await api.getBook('test://grp-2'))!;
      final staleSnapshot = current.copyWith(group: 2, name: 'G2-改名');
      await api.updateBook(staleSnapshot);
      final stored = (await api.getBook('test://grp-2'))!;
      expect(
        stored.group,
        4,
        reason: '手动分组不得被陈旧快照（阅读器保存设置）回退',
      );
      expect(stored.name, 'G2-改名', reason: '非保护列照常按入参更新');
    });

    test('updateBook 仍并入规则分组：手动组位保留 + 规则组位补回', () async {
      await api.tagGroupRuleSave(
        ruleJson: jsonEncode({
          'pattern': '收敛命中',
          'groupName': '收敛组',
          'order': 0,
        }),
      );
      final bit = await bitOf('收敛组');
      // 命中标签的书：addBook 自动归组后，用户手动换组（替换语义 → 仅剩 8）
      await api.addBook(
        const Book(
          bookUrl: 'test://grp-3',
          name: 'G3',
          customTag: '收敛命中标签',
          group: 0,
        ),
      );
      expect((await api.getBook('test://grp-3'))!.group & bit, bit);
      await api.setBookGroup('test://grp-3', 8);
      // 陈旧对象回写（group 仍是自动归组时的位）：手动组位 8 保留，
      // 规则组位由归组主体补回（只加不摘）
      final stale = (await api.getBook('test://grp-3'))!;
      await api.updateBook(stale.copyWith(group: bit, name: 'G3-改名'));
      expect((await api.getBook('test://grp-3'))!.group, 8 | bit);
    });

    test('addBook 保存传入分组（无规则命中时不归组）', () async {
      await api.addBook(
        const Book(bookUrl: 'test://grp-4', name: 'G4', group: 16),
      );
      expect((await api.getBook('test://grp-4'))!.group, 16);
    });
  });
}
