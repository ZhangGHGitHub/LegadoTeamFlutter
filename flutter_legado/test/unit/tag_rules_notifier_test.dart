/// 标签规则 Notifier 测试（契约 §2.57/§2.58，批3 审核 P0-2 整改）
///
/// 覆盖：
/// - [HighlightTagRulesNotifier]：load 解析/容错、saveRule、toggleEnabled
///   （order/title 保真）、deleteRule、evaluate 正常解码与**优雅降级**
///   （FFI 异常 / 返回非法 → null，详情页 chip 行照旧）。
/// - [TagGroupRulesNotifier]：load、saveRule、deleteRule、syncAll
///   （真语义计数 + 失败 null/error 区分）、applyToBook。
///
/// 数据层用 MockBookApi 真实现（与 book_marking_notifier_test.dart 同模式）；
/// 故障路径用子类注入 BridgeError（不可假成功）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/bridge/ffi.dart' show BridgeError;
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/tag_rules/highlight_tag_rules_notifier.dart';
import 'package:flutter_legado/src/providers/tag_rules/tag_group_rules_notifier.dart';
import 'package:flutter_legado/src/providers/tag_rules/tag_rules_state.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';

/// evaluate / sync / applyToBook 恒抛 BridgeError（降级路径测试）
class _ThrowingTagApi extends MockBookApi {
  @override
  Future<String> highlightTagRuleEvaluate({required String tagsJson}) =>
      throw const BridgeError(message: 'FFI 故障');

  @override
  Future<int> tagGroupRuleSync() =>
      throw const BridgeError(message: 'FFI 故障');

  @override
  Future<bool> tagGroupRuleApplyToBook({required String bookUrl}) =>
      throw const BridgeError(message: 'FFI 故障');
}

/// highlightTagRuleList 返回含非法条目的 JSON（_decode 容错测试）
class _MessyHighlightApi extends MockBookApi {
  @override
  Future<String> highlightTagRuleList() async =>
      '["bad", 42, null, {"id":1,"title":"合法","pattern":"p"}]';
}

/// tagGroupRuleList 返回含非法条目的 JSON（_decode 容错测试）
class _MessyGroupApi extends MockBookApi {
  @override
  Future<String> tagGroupRuleList() async =>
      '["bad", 42, {"pattern":"p","groupName":"G"}]';
}

void main() {
  // syncAll 用例经 MockBookApi.addBook 触发资产加载，需绑定初始化
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HighlightTagRulesNotifier', () {
    late MockBookApi api;
    late ProviderContainer container;

    setUp(() {
      api = MockBookApi();
      container = ProviderContainer(
        overrides: [bookApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
    });

    HighlightTagRulesNotifier notifier() =>
        container.read(highlightTagRulesNotifierProvider.notifier);
    HighlightTagRulesState state() =>
        container.read(highlightTagRulesNotifierProvider);

    test('load：解析规则列表为类型化模型', () async {
      await api.highlightTagRuleSave(
        ruleJson:
            '{"title":"题材","pattern":"科幻|玄幻","enabled":true,"order":1}',
      );
      await notifier().load();
      expect(state().isLoading, isFalse);
      expect(state().rules.length, 1);
      final rule = state().rules.single;
      expect(rule.title, '题材');
      expect(rule.pattern, '科幻|玄幻');
      expect(rule.enabled, isTrue);
      expect(rule.order, 1);
    });

    test('load：非法条目容错跳过', () async {
      final messy = ProviderContainer(
        overrides: [bookApiProvider.overrideWithValue(_MessyHighlightApi())],
      );
      addTearDown(messy.dispose);
      await messy.read(highlightTagRulesNotifierProvider.notifier).load();
      final rules = messy.read(highlightTagRulesNotifierProvider).rules;
      expect(rules.length, 1, reason: '仅合法 Map 条目入列');
      expect(rules.single.title, '合法');
    });

    test('saveRule：落库并刷新列表', () async {
      await notifier().saveRule(
        const HighlightTagRule(title: '新组', pattern: '新', order: 2),
      );
      expect(state().rules.length, 1);
      expect(state().rules.single.title, '新组');
      expect(state().rules.single.order, 2);
      expect(state().error, isNull);
    });

    test('toggleEnabled：翻转 enabled 且 order/title 保真', () async {
      final id = await api.highlightTagRuleSave(
        ruleJson: '{"title":"保真","pattern":"p","enabled":true,"order":3}',
      );
      await notifier().load();
      final rule = state().rules.singleWhere((r) => r.id == id);
      await notifier().toggleEnabled(rule, false);
      final updated = state().rules.singleWhere((r) => r.id == id);
      expect(updated.enabled, isFalse);
      expect(updated.order, 3, reason: '切换开关不得丢 order');
      expect(updated.title, '保真', reason: '切换开关不得丢 title');
    });

    test('deleteRule：删除后列表刷新为空', () async {
      await notifier()
          .saveRule(const HighlightTagRule(title: 'D', pattern: 'd'));
      expect(state().rules.length, 1);
      await notifier().deleteRule(state().rules.single);
      expect(state().rules, isEmpty);
    });

    test('evaluate：正常解码 highlighted/regular', () async {
      await api.highlightTagRuleSave(
        ruleJson: '{"title":"组A","pattern":"a","order":0}',
      );
      final eval = await notifier().evaluate(['ab', 'c']);
      expect(eval, isNotNull);
      expect(eval!.highlighted.length, 1);
      expect(eval.highlighted.single.title, '组A');
      expect(eval.highlighted.single.labels, ['ab']);
      expect(eval.regular, ['c']);
    });

    test('evaluate：FFI 异常优雅降级 null（不阻断详情页）', () async {
      final failing = ProviderContainer(
        overrides: [bookApiProvider.overrideWithValue(_ThrowingTagApi())],
      );
      addTearDown(failing.dispose);
      final eval = await failing
          .read(highlightTagRulesNotifierProvider.notifier)
          .evaluate(['x']);
      expect(eval, isNull, reason: '异常必须降级为 null 而非抛出');
    });

    test('evaluate：返回非法 JSON / "null" 降级 null', () async {
      // tryDecode 对 'not json' 与 'null' 均返回 null
      final eval1 = await _decodedAs('not json').evaluate(['x']);
      final eval2 = await _decodedAs('null').evaluate(['x']);
      expect(eval1, isNull);
      expect(eval2, isNull);
    });

    test('evaluate：空标签列表 → isEmpty', () async {
      final eval = await notifier().evaluate([]);
      expect(eval, isNotNull);
      expect(eval!.isEmpty, isTrue);
    });
  });

  group('TagGroupRulesNotifier', () {
    late MockBookApi api;
    late ProviderContainer container;

    setUp(() {
      api = MockBookApi();
      container = ProviderContainer(
        overrides: [bookApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
    });

    TagGroupRulesNotifier notifier() =>
        container.read(tagGroupRulesNotifierProvider.notifier);
    TagGroupRulesState state() => container.read(tagGroupRulesNotifierProvider);

    test('load/saveRule/deleteRule 闭环', () async {
      await notifier()
          .saveRule(const TagGroupRule(pattern: '科幻', groupName: '科幻组'));
      expect(state().rules.length, 1);
      expect(state().rules.single.groupName, '科幻组');
      await notifier().deleteRule(state().rules.single);
      expect(state().rules, isEmpty);
    });

    test('load：非法条目容错跳过', () async {
      final messy = ProviderContainer(
        overrides: [bookApiProvider.overrideWithValue(_MessyGroupApi())],
      );
      addTearDown(messy.dispose);
      await messy.read(tagGroupRulesNotifierProvider.notifier).load();
      final rules = messy.read(tagGroupRulesNotifierProvider).rules;
      expect(rules.length, 1);
      expect(rules.single.groupName, 'G');
    });

    test('syncAll：save 已自动归组 + 手动 sync 真语义计数与幂等', () async {
      await api.addBook(
        const Book(
          bookUrl: 'test://n1',
          name: 'N1',
          kind: '甲类标签',
          group: 0,
        ),
      );
      // [步骤 5 第二轮 | 契约 §2.58] 保存规则即自动对全部书籍归组
      await notifier()
          .saveRule(const TagGroupRule(pattern: '甲类', groupName: '甲组'));
      expect(
        (await api.getBook('test://n1'))!.group,
        isNot(0),
        reason: 'save 已自动归组，无需手动 sync',
      );
      // 手动摘掉组位后，「应用归组」入口仍可检出并恢复（true 路径）
      await api.setBookGroup('test://n1', 0);
      expect(await notifier().syncAll(), 1);
      // 幂等：二次无变化
      expect(await notifier().syncAll(), 0);
    });

    test('syncAll：失败返回 null 并置 error（与 0 本区分）', () async {
      final failing = ProviderContainer(
        overrides: [bookApiProvider.overrideWithValue(_ThrowingTagApi())],
      );
      addTearDown(failing.dispose);
      final n = failing
          .read(tagGroupRulesNotifierProvider.notifier);
      expect(await n.syncAll(), isNull);
      expect(failing.read(tagGroupRulesNotifierProvider).error, isNotNull);
    });

    test('applyToBook：save 已自动归组、手动摘组后恢复 true → 二次 false；失败 null',
        () async {
      await api.addBook(
        const Book(
          bookUrl: 'test://n2',
          name: 'N2',
          kind: '乙类',
          group: 0,
        ),
      );
      // [步骤 5 第二轮 | 契约 §2.58] 保存规则即自动对全部书籍归组
      await notifier()
          .saveRule(const TagGroupRule(pattern: '乙类', groupName: '乙组'));
      expect(
        (await api.getBook('test://n2'))!.group,
        isNot(0),
        reason: 'save 已自动归组',
      );
      // 已归组 → 手动单书应用幂等 false
      expect(await notifier().applyToBook('test://n2'), isFalse);
      // 手动摘掉组位后，单书入口可恢复（true 路径）
      await api.setBookGroup('test://n2', 0);
      expect(await notifier().applyToBook('test://n2'), isTrue);
      expect(await notifier().applyToBook('test://n2'), isFalse);

      final failing = ProviderContainer(
        overrides: [bookApiProvider.overrideWithValue(_ThrowingTagApi())],
      );
      addTearDown(failing.dispose);
      expect(
        await failing.read(tagGroupRulesNotifierProvider.notifier)
            .applyToBook('test://n2'),
        isNull,
      );
    });
  });
}

/// 构造一个 highlightTagRuleEvaluate 恒返回 [raw] 的容器 notifier
HighlightTagRulesNotifier _decodedAs(String raw) {
  final api = _RawEvaluateApi(raw);
  final container = ProviderContainer(
    overrides: [bookApiProvider.overrideWithValue(api)],
  );
  addTearDown(container.dispose);
  return container.read(highlightTagRulesNotifierProvider.notifier);
}

class _RawEvaluateApi extends MockBookApi {
  _RawEvaluateApi(this.raw);

  final String raw;

  @override
  Future<String> highlightTagRuleEvaluate({required String tagsJson}) async =>
      raw;
}