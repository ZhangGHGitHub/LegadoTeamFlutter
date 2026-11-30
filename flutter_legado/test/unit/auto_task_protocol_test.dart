// R52：自动任务协议组包单测（camelCase 任务类型 → Rust TaskAction PascalCase）
//
// 背景：Dart 侧任务类型是 camelCase（`refreshToc` 等），Rust
// `legado_core::auto_task::TaskAction` 的 serde 外部标签是 PascalCase；此前
// 直接把任务类型当 action 传给 FFI，实机报
// `Parser error: unknown variant 'refreshToc', expected 'RefreshToc'…`。
//
// 覆盖：
// 1. [taskActionName] 四个内置类型映射 + 大小写/空白容错 + 未知类型兜底；
// 2. [buildAutoTaskProtocol] 产出的 JSON 字面量与 Rust serde 形态一致
//    （Rust 侧对照单测：`legado-core/src/auto_task.rs`
//    `test_protocol_accepts_dart_built_protocol_json`）；
// 3. 书籍更新任务（`({...})` 包裹动作）与三种脚本形态的参数提取；
// 4. 自定义 JS（`Custom(String)` 的对象标签形态）与 `@js:` / `<js>` 规范化；
// 5. 无法执行的兜底：不伪造 `noop`，返回 unsupported 由调用方提示。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/utils/auto_task_protocol.dart';

/// 书籍更新任务真实 script 样例（对齐 Rust `build_book_update_task`）
const _bookUpdateScript =
    '({"type":"refreshToc","bookUrl":"http://book/1","bookName":"测试书",'
    '"bookAuthor":"作者A","generatedBy":"bookUpdate","respectCanUpdate":true,'
    '"notify":{"enable":true,"minCount":1},"cache":{"enable":false}})';

Map<String, dynamic> _decoded(AutoTaskProtocolResult result) {
  expect(result.isSuccess, isTrue, reason: '应组包成功');
  return jsonDecode(result.protocolJson!) as Map<String, dynamic>;
}

void main() {
  group('taskActionName', () {
    test('四个内置类型映射为 Rust TaskAction 标签（PascalCase）', () {
      expect(taskActionName('refreshToc'), equals('RefreshToc'));
      expect(taskActionName('cacheChapters'), equals('CacheChapters'));
      expect(taskActionName('updateSources'), equals('UpdateSources'));
      expect(taskActionName('backup'), equals('Backup'));
    });

    test('已落库的 PascalCase 与首尾空白同样可识别', () {
      expect(taskActionName(' RefreshToc '), equals('RefreshToc'));
      expect(taskActionName('BACKUP'), equals('Backup'));
      expect(taskActionName('CacheChapters'), equals('CacheChapters'));
    });

    test('未知 / 空类型返回 null（不做猜测）', () {
      expect(taskActionName(''), isNull);
      expect(taskActionName('   '), isNull);
      expect(taskActionName('noop'), isNull);
      expect(taskActionName('myCustomTask'), isNull);
    });
  });

  group('buildAutoTaskProtocol 内置类型', () {
    test('四个内置类型产出与 Rust serde 外部标签一致的字面量', () {
      // 字面量与 Rust 单测 test_protocol_accepts_dart_built_protocol_json 同源
      const expected = {
        'refreshToc': '{"action":"RefreshToc","params":{}}',
        'cacheChapters': '{"action":"CacheChapters","params":{}}',
        'updateSources': '{"action":"UpdateSources","params":{}}',
        'backup': '{"action":"Backup","params":{}}',
      };
      expected.forEach((taskType, json) {
        final result = buildAutoTaskProtocol(taskType: taskType);
        expect(result.protocolJson, equals(json), reason: taskType);
      });
    });

    test('任务 ID 不再混入协议载荷（taskId 由 FFI 独立入参）', () {
      final result = buildAutoTaskProtocol(taskType: 'backup');
      expect(
        _decoded(result).containsKey('taskId'),
        isFalse,
        reason: 'TaskProtocol 只有 action/params 两个字段',
      );
    });
  });

  group('buildAutoTaskProtocol 脚本动作解析', () {
    test('书籍更新任务：comment 为空，动作与 bookUrl 取自脚本', () {
      final result = buildAutoTaskProtocol(
        taskType: '',
        script: _bookUpdateScript,
      );
      expect(_decoded(result), {
        'action': 'RefreshToc',
        'params': {'bookUrl': 'http://book/1'},
      });
    });

    test('裸 JSON 动作对象（原版协议形态）', () {
      final result = buildAutoTaskProtocol(
        taskType: '',
        script: '{"type":"updateSources"}',
      );
      expect(_decoded(result), {'action': 'UpdateSources', 'params': {}});
    });

    test('调用形态 refreshToc({...}) 提取 bookUrl', () {
      final result = buildAutoTaskProtocol(
        taskType: 'refreshToc',
        script: 'refreshToc({"bookUrl":"http://a.com/1"})',
      );
      expect(_decoded(result), {
        'action': 'RefreshToc',
        'params': {'bookUrl': 'http://a.com/1'},
      });
    });

    test('cacheChapters({...}) 提取 bookUrl', () {
      final result = buildAutoTaskProtocol(
        taskType: 'cacheChapters',
        script: 'cacheChapters({"bookUrl":"http://a.com/2"})',
      );
      expect(_decoded(result), {
        'action': 'CacheChapters',
        'params': {'bookUrl': 'http://a.com/2'},
      });
    });

    test('脚本内动作优先于任务类型字段', () {
      final result = buildAutoTaskProtocol(
        taskType: 'backup',
        script: '({"type":"refreshToc","bookUrl":"http://a.com/3"})',
      );
      expect(_decoded(result), {
        'action': 'RefreshToc',
        'params': {'bookUrl': 'http://a.com/3'},
      });
    });

    test('已是完整 TaskProtocol 的脚本原样透传', () {
      const protocol =
          '{"action":"RefreshToc","params":{"bookUrl":"http://a.com/4"}}';
      final result = buildAutoTaskProtocol(taskType: '', script: protocol);
      expect(result.protocolJson, equals(protocol));
    });
  });

  group('buildAutoTaskProtocol 自定义 JS', () {
    test('未知类型 + 非空脚本 → Custom 对象标签形态', () {
      final result = buildAutoTaskProtocol(
        taskType: 'myTask',
        script: '1 + 1',
      );
      expect(result.protocolJson, equals('{"action":{"Custom":"1 + 1"},"params":{}}'));
      expect(_decoded(result)['action'], equals({'Custom': '1 + 1'}));
    });

    test('@js: 前缀被剥离后再作为 Custom 载荷', () {
      final result = buildAutoTaskProtocol(
        taskType: 'myTask',
        script: '@js: print("hi")',
      );
      expect(_decoded(result)['action'], equals({'Custom': 'print("hi")'}));
    });

    test('<js></js> 包裹被剥离后再作为 Custom 载荷', () {
      final result = buildAutoTaskProtocol(
        taskType: 'myTask',
        script: '<js> 1 + 1 </js>',
      );
      expect(_decoded(result)['action'], equals({'Custom': '1 + 1'}));
    });

    test('普通 JS 对象（无 type）仍按自定义 JS 处理', () {
      final result = buildAutoTaskProtocol(
        taskType: '',
        script: '({"foo":1})',
      );
      expect(_decoded(result)['action'], equals({'Custom': '({"foo":1})'}));
    });

    test('旧数据把 JS 写在 taskType（toJson 占位同值）时仍按 Custom 执行', () {
      // `_defaultScript` 的 default 分支返回 taskType 本身，因此历史任务可能出现
      // taskType 与 script 同为 JS 文本的情况；执行载荷取 script。
      final result = buildAutoTaskProtocol(
        taskType: 'print(1)',
        script: 'print(1)',
      );
      expect(_decoded(result)['action'], equals({'Custom': 'print(1)'}));
    });
  });

  group('buildAutoTaskProtocol 不可执行兜底', () {
    test('空类型 + 空脚本 → unsupported（不伪造 noop）', () {
      final result = buildAutoTaskProtocol(taskType: '');
      expect(result.isSuccess, isFalse);
      expect(result.unsupportedType, equals(''));
    });

    test('空类型 + noop() 占位脚本 → unsupported', () {
      final result = buildAutoTaskProtocol(taskType: '', script: 'noop()');
      expect(result.isSuccess, isFalse);
      expect(result.unsupportedType, equals(''));
    });

    test('未知类型且无脚本 → unsupported 携带原类型', () {
      final result = buildAutoTaskProtocol(taskType: 'myCustomTask');
      expect(result.isSuccess, isFalse);
      expect(result.unsupportedType, equals('myCustomTask'));
    });

    test('脚本声明 notify（Rust 侧无真实通知通道）→ unsupported(notify)', () {
      final result = buildAutoTaskProtocol(
        taskType: '',
        script: '{"type":"notify","content":"任务完成"}',
      );
      expect(result.isSuccess, isFalse);
      expect(result.unsupportedType, equals('notify'));
    });
  });

  group('normalizeAutoTaskScript', () {
    test('与 Rust normalize_script 同语义', () {
      expect(normalizeAutoTaskScript('  @js: var x=1; '), equals('var x=1;'));
      expect(normalizeAutoTaskScript('<js> var y=2; </js>'), equals('var y=2;'));
      expect(normalizeAutoTaskScript('  plain  '), equals('plain'));
      expect(normalizeAutoTaskScript(''), isEmpty);
    });
  });
}
