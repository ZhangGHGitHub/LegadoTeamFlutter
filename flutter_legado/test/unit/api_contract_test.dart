// P1-3: API 契约自动校验 —— docs/API_CONTRACT.md ↔ 三服务文件交叉核对
//
// 校验项（任一处漂移即 CI 失败）：
// 1. BookApi ⊆ RustApi、BookApi ⊆ MockBookApi（名称级）
// 2. 公共额外方法钉死：RustApi = {toString, refreshReadBookConfig}，MockBookApi = ∅
//    （refreshReadBookConfig 为 R 批 R4 进程注入补推入口，不经 BookApi，见契约 §1.6.1）
// 3. 每个 BookApi 方法都在契约中登记（§2.x 直接行或 §1.7 命名等价对）
// 4. §2.x 每节声明数 == 实际行数
// 5. 附录与 §2.x 按标题双射镜像，合计行 = 附录各行之和
// 6. 文档声明的 BookApi 总数 == book_api.dart 程序化计数
// 7. Rust FFI 导出面（rust/legado-ffi/src/ffi.rs 的 pub fn）与 Dart 生成
//    wrapper（lib/src/bridge/ffi/ffi.dart）双向闭合（审查 P2-2）
//
// 编写：主 Agent ｜ 2026-08-22

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final bNames = _extractMethods(
    _read('lib/src/services/book_api.dart'),
    'BookApi',
  );
  final rNames = _extractMethods(
    _readWithParts('lib/src/services/rust_api.dart'),
    'RustApi',
  );
  final mNames = _extractMethods(
    _readWithParts('lib/src/services/mock_book_api.dart'),
    'MockBookApi',
  );

  final doc = _read('../docs/API_CONTRACT.md');
  final dlines = doc.split('\n');

  bool hasSec17 = false;
  bool hasAppTotal = false;

  // ---------- §1.7 命名等价对：BookApi 名 -> 契约/FFI 登记名 ----------
  final pairs = <String, String>{};
  {
    int secIdx = -1;
    for (int i = 0; i < dlines.length; i++) {
      if (dlines[i].startsWith('### 1.7')) {
        secIdx = i;
        break;
      }
    }
    hasSec17 = secIdx >= 0;
    for (
      int i = secIdx + 1;
      i < dlines.length &&
          !dlines[i].startsWith('### ') &&
          !dlines[i].startsWith('## ');
      i++
    ) {
      String l = dlines[i];
      if (!l.startsWith('|')) continue;
      final cells = _cells(l);
      if (cells.length >= 2 &&
          cells[0].length > 1 &&
          cells[0].codeUnitAt(0) == 96) {
        pairs[_strip(cells[0])] = _contractName(cells[1]);
      }
    }
  }

  // ---------- §2.x 章节：声明数、实际行、行名 ----------
  final sections = <_Sec>[];
  {
    String curId = '';
    String curTitle = '';
    int declared = -1;
    int actual = 0;
    final rowNames = <String>{};

    void flush() {
      if (curId != '') {
        sections.add(
          _Sec(
            curId,
            _normTitle(curTitle),
            declared,
            actual,
            Set<String>.of(rowNames),
          ),
        );
      }
    }

    for (final l in dlines) {
      if (l.startsWith('### 2.')) {
        flush();
        curId = l.substring(4, l.indexOf(' ', 4));
        curTitle = l.substring(l.indexOf(' ', 4) + 1);
        declared = _declaredIn(l);
        actual = 0;
        rowNames.clear();
        continue;
      }
      if (curId != '' && (l.startsWith('### ') || l.startsWith('## '))) {
        flush();
        curId = '';
        continue;
      }
      if (curId != '' && _isRow(l)) {
        actual++;
        rowNames.add(_rowName(l));
      }
    }
    flush();
  }

  // ---------- 附录：行（标题+计数）与合计 ----------
  final appRows = <_AppRow>[];
  int statedTotal = -1;
  {
    int totIdx = -1;
    for (int i = 0; i < dlines.length; i++) {
      if (dlines[i].trimLeft().startsWith('|') && dlines[i].contains('合计')) {
        totIdx = i;
      }
    }
    hasAppTotal = totIdx >= 0;
    if (totIdx >= 0) {
      String tl = dlines[totIdx].replaceAll('*', '');
      statedTotal = _lastNumber(tl);
      int i = totIdx - 1;
      while (i >= 0 && dlines[i].trimLeft().startsWith('|')) {
        final cells = _cells(dlines[i]);
        if (cells.length == 3 && _isNum(cells[0]) && _isNum(cells[2])) {
          appRows.add(_AppRow(_normTitle(cells[1]), int.parse(cells[2])));
        }
        i--;
      }
    }
  }

  final bSet = bNames.toSet();
  final allRowNames = <String>{};
  for (final s in sections) {
    allRowNames.addAll(s.rowNames);
  }
  // 方法章节 = 标题声明了「N 个方法」的 §2.x 节（§2.44 备注节除外）
  final methodSections = sections.where((s) => s.declared >= 0).toList();

  group('API 契约自动校验', () {
    test('契约文档结构前置（§1.7 与附录合计行存在）', () {
      expect(hasSec17, isTrue, reason: 'API_CONTRACT.md 缺少 §1.7 命名等价表');
      expect(hasAppTotal, isTrue, reason: 'API_CONTRACT.md 缺少附录合计行');
    });

    test('§1.7 计数自洽：表 A/表 B 行数 == 导语与表题声明，表 A + 表 B == 合计', () {
      // 定位 §1.7 标题、表 B 标题与章节结束（§2 首个标题）
      int secIdx = -1;
      int tableBIdx = -1;
      int secEnd = dlines.length;
      for (int i = 0; i < dlines.length; i++) {
        final l = dlines[i];
        if (l.startsWith('### 1.7')) {
          secIdx = i;
          continue;
        }
        if (secIdx >= 0 && i > secIdx) {
          if (tableBIdx < 0 && l.contains('**表 B：')) {
            tableBIdx = i;
            continue;
          }
          if (l.startsWith('### ') || l.startsWith('## ')) {
            secEnd = i;
            break;
          }
        }
      }
      expect(secIdx, greaterThanOrEqualTo(0), reason: '缺少 §1.7 标题');
      expect(tableBIdx, greaterThan(secIdx), reason: '缺少 §1.7 表 B 标题行');

      // 实际行数：数据行形如「| `方法名` | …」（表头/分隔行不计）
      int tableARows = 0;
      for (int i = secIdx + 1; i < tableBIdx; i++) {
        if (_isRow(dlines[i])) tableARows++;
      }
      int tableBRows = 0;
      for (int i = tableBIdx + 1; i < secEnd; i++) {
        if (_isRow(dlines[i])) tableBRows++;
      }

      // 导语声明：以下 **N 对** / 另有 **N 对** / 两类合计 **N 对**
      int introA = -1;
      int introB = -1;
      int introTotal = -1;
      for (int i = secIdx + 1; i < tableBIdx; i++) {
        final l = dlines[i];
        if (introA < 0 && l.contains('以下 **')) {
          introA = _firstNumberAfter(l, '以下 **');
        }
        if (introB < 0 && l.contains('另有 **')) {
          introB = _firstNumberAfter(l, '另有 **');
        }
        if (introTotal < 0 && l.contains('两类合计 **')) {
          introTotal = _firstNumberAfter(l, '两类合计 **');
        }
      }
      // 表题声明：取标题行最后一个数字（「批5 → 123 对；… → 139 对」链式终值）
      final titleDeclared = _lastNumber(dlines[tableBIdx].replaceAll('*', ''));

      expect(
        tableARows,
        introA,
        reason: '§1.7 表 A 实际 $tableARows 行 ≠ 导语声明 $introA 对',
      );
      expect(
        tableBRows,
        introB,
        reason: '§1.7 表 B 实际 $tableBRows 行 ≠ 导语声明 $introB 对',
      );
      expect(
        tableBRows,
        titleDeclared,
        reason: '§1.7 表 B 实际 $tableBRows 行 ≠ 表题声明 $titleDeclared 对',
      );
      expect(
        introA + introB,
        introTotal,
        reason: '表 A（$introA）+ 表 B（$introB）≠ 导语合计声明 $introTotal',
      );
      // [批43b] 冻结值 15→16：新增 BookApi 只读别名 getChaptersWithMeta
      // （→ 同一 reader_get_chapters，不新增 FFI/§2.x 行），属契约评审批内变更。
      expect(introA, 16, reason: '表 A 改名等价对数为冻结值 16，变更须走契约评审');
    });

    test('BookApi ⊆ RustApi 且 BookApi ⊆ MockBookApi', () {
      expect(bNames, isNotEmpty, reason: '解析器失效：未提取到任何 BookApi 方法');
      final missingInR = bNames.where((n) => !rNames.contains(n)).toList()
        ..sort();
      expect(
        missingInR,
        isEmpty,
        reason: '以下 BookApi 方法未在 RustApi 实现：$missingInR',
      );
      final missingInM = bNames.where((n) => !mNames.contains(n)).toList()
        ..sort();
      expect(
        missingInM,
        isEmpty,
        reason: '以下 BookApi 方法未在 MockBookApi 实现：$missingInM',
      );
    });

    test(
      '公共额外方法钉死：RustApi={toString, refreshReadBookConfig}，MockBookApi=∅',
      () {
        final rExtra =
            rNames
                .where((n) => !n.startsWith('_') && !bSet.contains(n))
                .toList()
              ..sort();
        expect(rExtra, [
          'refreshReadBookConfig',
          'toString',
        ], reason: 'RustApi 公共额外方法集合漂移（新增/删除了 BookApi 之外的公共方法）：$rExtra');
        final mExtra =
            mNames
                .where((n) => !n.startsWith('_') && !bSet.contains(n))
                .toList()
              ..sort();
        expect(
          mExtra,
          isEmpty,
          reason: 'MockBookApi 出现 BookApi 之外的公共方法：$mExtra',
        );
      },
    );

    test('每个 BookApi 方法都在契约中登记（直接行或 §1.7 等价对）', () {
      final unregistered =
          bNames
              .where((n) => !allRowNames.contains(n) && !pairs.containsKey(n))
              .toList()
            ..sort();
      expect(
        unregistered,
        isEmpty,
        reason:
            '以下 BookApi 方法未在 API_CONTRACT.md §2.x 登记（新接口必须先冻结契约）：$unregistered',
      );
      // §1.7 的契约名侧必须真实存在于 §2.x 行中
      final phantom =
          pairs.values.where((v) => !allRowNames.contains(v)).toList()..sort();
      expect(phantom, isEmpty, reason: '§1.7 引用了不存在的契约登记名：$phantom');
    });

    test('§2.x 每节声明数 == 实际行数', () {
      expect(methodSections.length, greaterThan(30), reason: '章节解析异常（方法章节过少）');
      final bad = methodSections
          .where((s) => s.declared != s.actual)
          .map((s) => '${s.id} 声明 ${s.declared} / 实际 ${s.actual}')
          .toList();
      expect(bad, isEmpty, reason: '章节标题计数与实际行不一致：$bad');
    });

    // [批7b-1 审查 P3-6] §2.52 书签标记：冻结 5 个方法的完整签名（参数名/
    // 类型/返回），防止仅计数通过而签名被悄悄改写。改签名须同步改本测试
    // 并走契约评审。
    test('§2.52 书签标记 5 方法签名冻结（参数名/类型/返回）', () {
      int start = -1;
      for (int i = 0; i < dlines.length; i++) {
        if (dlines[i].startsWith('### 2.52')) {
          start = i;
          break;
        }
      }
      expect(start, greaterThanOrEqualTo(0), reason: '缺少 §2.52 章节');

      final signatures = <String, String>{};
      final returns = <String, String>{};
      for (int i = start + 1; i < dlines.length; i++) {
        final l = dlines[i];
        if (l.startsWith('### ') || l.startsWith('## ')) break;
        if (!_isRow(l)) continue;
        final cells = _cells(l);
        final name = _rowName(l);
        signatures[name] = _strip(cells[0]);
        returns[name] = cells.length > 2 ? _strip(cells[2]) : '';
      }

      const expectedSignatures = <String, String>{
        'getBookMarkingsByBook':
            'getBookMarkingsByBook(String bookName, String bookAuthor)',
        'getBookMarkingsForChapter':
            'getBookMarkingsForChapter(String bookUrl, int? chapterIndex)',
        'saveBookMarking': 'saveBookMarking(BookMarking marking)',
        'deleteBookMarking': 'deleteBookMarking(String id)',
        'setBookMarkingEnabled':
            'setBookMarkingEnabled(String id, bool enabled)',
      };
      const expectedReturns = <String, String>{
        'getBookMarkingsByBook': 'Future<List<BookMarking>>',
        'getBookMarkingsForChapter': 'Future<List<BookMarking>>',
        'saveBookMarking': 'Future<BookMarking>',
        'deleteBookMarking': 'Future<void>',
        'setBookMarkingEnabled': 'Future<void>',
      };

      expect(
        signatures.keys.toList(),
        expectedSignatures.keys.toList(),
        reason: '§2.52 方法集合/顺序漂移',
      );
      for (final entry in expectedSignatures.entries) {
        expect(
          signatures[entry.key],
          entry.value,
          reason: '${entry.key} 签名漂移（参数名/类型）',
        );
      }
      for (final entry in expectedReturns.entries) {
        expect(returns[entry.key], entry.value, reason: '${entry.key} 返回类型漂移');
      }
    });

    // [批9a/批9d] §2.53 隐私与私密标记：冻结 12 个方法的完整签名
    //（参数名/类型/返回），防止仅计数通过而签名被悄悄改写。
    // 改签名须同步改本测试并走契约评审。
    test('§2.53 隐私与私密标记 12 方法签名冻结（参数名/类型/返回）', () {
      int start = -1;
      for (int i = 0; i < dlines.length; i++) {
        if (dlines[i].startsWith('### 2.53')) {
          start = i;
          break;
        }
      }
      expect(start, greaterThanOrEqualTo(0), reason: '缺少 §2.53 章节');

      final signatures = <String, String>{};
      final returns = <String, String>{};
      for (int i = start + 1; i < dlines.length; i++) {
        final l = dlines[i];
        if (l.startsWith('### ') || l.startsWith('## ')) break;
        if (!_isRow(l)) continue;
        final cells = _cells(l);
        final name = _rowName(l);
        signatures[name] = _strip(cells[0]);
        returns[name] = cells.length > 2 ? _strip(cells[2]) : '';
      }

      const expectedSignatures = <String, String>{
        'privacyHasPassword': 'privacyHasPassword()',
        'privacySetPassword':
            'privacySetPassword(String password, {String? oldPassword})',
        'privacyVerifyPassword': 'privacyVerifyPassword(String password)',
        'privacyClearPassword': 'privacyClearPassword()',
        'setBooksPrivate':
            'setBooksPrivate(List<String> bookUrls, bool isPrivate)',
        'getPrivateBookUrls': 'getPrivateBookUrls()',
        'setBookGroupPrivate':
            'setBookGroupPrivate(int groupId, bool isPrivate)',
        'getPrivateGroupIds': 'getPrivateGroupIds()',
        'privacyBiometricStateGet': 'privacyBiometricStateGet()',
        'privacyBiometricSet':
            'privacyBiometricSet(String token, String envelope, String iv)',
        'privacyBiometricVerify': 'privacyBiometricVerify(String token)',
        'privacyBiometricClear': 'privacyBiometricClear()',
      };
      const expectedReturns = <String, String>{
        'privacyHasPassword': 'Future<bool>',
        'privacySetPassword': 'Future<bool>',
        'privacyVerifyPassword': 'Future<bool>',
        'privacyClearPassword': 'Future<void>',
        'setBooksPrivate': 'Future<int>',
        'getPrivateBookUrls': 'Future<List<String>>',
        'setBookGroupPrivate': 'Future<bool>',
        'getPrivateGroupIds': 'Future<List<int>>',
        'privacyBiometricStateGet': 'Future<String>',
        'privacyBiometricSet': 'Future<bool>',
        'privacyBiometricVerify': 'Future<bool>',
        'privacyBiometricClear': 'Future<void>',
      };

      expect(
        signatures.keys.toList(),
        expectedSignatures.keys.toList(),
        reason: '§2.53 方法集合/顺序漂移',
      );
      for (final entry in expectedSignatures.entries) {
        expect(
          signatures[entry.key],
          entry.value,
          reason: '${entry.key} 签名漂移（参数名/类型）',
        );
      }
      for (final entry in expectedReturns.entries) {
        expect(returns[entry.key], entry.value, reason: '${entry.key} 返回类型漂移');
      }
    });

    // [2026-12-26 批1] §2.x 全量签名门禁：契约签名列 ↔ book_api.dart 实际声明。
    //
    // 逐行解析 §2.x 签名列（方法名 + 参数结构：位置必选/位置可选/命名、
    // required、默认值）与返回列，按 §1.7 表 A 解析改名等价对后与
    // book_api.dart 的声明逐一比对；任何参数/返回类型漂移即失败。
    // 非 BookApi 的纯 FFI 行（rssUpdateSource）与共用 §2.9 getChapters 行的
    // BookApi-only 别名（getChaptersWithMeta）分别集中登记在下方允许名单。
    test('§2.x 全量签名冻结：契约签名列 ↔ BookApi 实际声明（参数结构 + 返回）', () {
      final bookSigs = _extractBookApiSignatures(
        _read('lib/src/services/book_api.dart'),
      );
      final sigOnly = bookSigs.keys.toSet().difference(bSet).toList()..sort();
      final methodOnly = bSet.difference(bookSigs.keys.toSet()).toList()..sort();
      expect(
        sigOnly,
        isEmpty,
        reason: 'BookApi 签名解析器多出方法（方法解析器未识别）：$sigOnly',
      );
      expect(
        methodOnly,
        isEmpty,
        reason: 'BookApi 签名解析器漏掉方法：$methodOnly',
      );

      // §1.7 表 A 别名反查：契约登记名 -> BookApi 实际方法名
      // （同名对直接按名匹配；仅改名等价对需要反查）
      final contractToBookApi = <String, String>{};
      pairs.forEach((bookName, contractName) {
        if (bookName != contractName) {
          contractToBookApi[contractName] = bookName;
        }
      });

      final problems = <String>[];
      final checkedBookApiMethods = <String>{};
      final nonBookApiRowsSeen = <String>{};
      int checkedRows = 0;

      String? curSec;
      for (int i = 0; i < dlines.length; i++) {
        final l = dlines[i];
        if (l.startsWith('### 2.')) {
          curSec = l.substring(4, l.indexOf(' ', 4));
          continue;
        }
        if (l.startsWith('### ') || l.startsWith('## ')) {
          curSec = null;
          continue;
        }
        if (curSec == null || !_isRow(l)) continue;

        final cells = _tableCells(l);
        if (cells.length < 3) {
          problems.add('§$curSec L${i + 1}: 表格列数不足（${cells.length}）');
          continue;
        }
        final sigText = _strip(cells[0]);
        final parsed = _parseContractSignature(sigText);
        if (parsed == null) {
          problems.add('§$curSec L${i + 1}: 无法解析签名「$sigText」');
          continue;
        }
        checkedRows++;

        final rowName = parsed.name;
        String? bookName;
        if (bookSigs.containsKey(rowName)) {
          bookName = rowName;
        } else if (contractToBookApi.containsKey(rowName)) {
          bookName = contractToBookApi[rowName];
        }
        if (bookName == null || !bookSigs.containsKey(bookName)) {
          if (_signatureGateNonBookApiRows.contains(rowName)) {
            nonBookApiRowsSeen.add(rowName);
          } else {
            problems.add(
              '§$curSec L${i + 1}: 契约方法「$rowName」无对应 BookApi 方法或 §1.7 别名',
            );
          }
          continue;
        }

        final bookSig = bookSigs[bookName]!;
        final contractRet = _returnTypeOfCell(cells[2]);
        if (contractRet != bookSig.returnType) {
          problems.add(
            '§$curSec L${i + 1} $rowName: 返回类型漂移 '
            '契约「$contractRet」≠ BookApi「${bookSig.returnType}」',
          );
        }
        final contractParams = _canonicalParams(parsed.params);
        final bookParams = _canonicalParams(bookSig.params);
        if (contractParams != bookParams) {
          problems.add(
            '§$curSec L${i + 1} $rowName: 参数签名漂移\n'
            '    契约: $contractParams\n'
            '    BookApi: $bookParams',
          );
        }
        checkedBookApiMethods.add(bookName);
      }

      expect(
        nonBookApiRowsSeen,
        _signatureGateNonBookApiRows,
        reason: '非 BookApi 登记行集合漂移（新增纯 FFI 行须同步本门禁允许名单）',
      );
      final totalMethodRows = methodSections.fold<int>(
        0,
        (sum, s) => sum + s.actual,
      );
      expect(
        checkedRows,
        totalMethodRows,
        reason: '签名门禁仅解析 $checkedRows 行，§2.x 方法行共 $totalMethodRows 行',
      );
      final unchecked =
          bSet
              .where(
                (n) =>
                    !checkedBookApiMethods.contains(n) &&
                    !_signatureGateSharedRowOnlyMethods.contains(n),
              )
              .toList()
            ..sort();
      expect(unchecked, isEmpty, reason: '以下 BookApi 方法未被 §2.x 签名门禁覆盖：$unchecked');
      expect(problems, isEmpty, reason: problems.join('\n'));
    });

    // [2026-12-26 批1] 非 Result 豁免登记闭合：ffi.rs 中不返回
    // `Result<_, BridgeError>` 的导出必须恰好登记在 §1.6（返回值/void 豁免）
    // 与 §1.6.1（void 进程注入）两张表中，防止再漏登记。
    test('§1.6/§1.6.1 非 Result 豁免登记 ↔ ffi.rs 非 Result 导出闭合', () {
      final rustReturns = _extractRustPubFnReturns(
        _read('../rust/legado-ffi/src/ffi.rs'),
      );
      expect(
        rustReturns.length,
        greaterThan(300),
        reason: 'ffi.rs 仅解析出 ${rustReturns.length} 个 pub fn，疑似解析器失效',
      );
      final nonResult =
          rustReturns.entries
              .where((e) => !e.value.startsWith('Result<'))
              .map((e) => e.key)
              .toSet();
      final registered = _exemptionTableNames(dlines);
      final missing = nonResult.difference(registered).toList()..sort();
      final extra = registered.difference(nonResult).toList()..sort();
      expect(
        missing,
        isEmpty,
        reason: 'ffi.rs 中以下非 Result 导出未登记到 §1.6/§1.6.1：$missing',
      );
      expect(
        extra,
        isEmpty,
        reason: '§1.6/§1.6.1 登记的以下导出在 ffi.rs 中不是非 Result 导出：$extra',
      );
    });

    test('附录与 §2.x 按标题双射镜像，合计行 = 各行之和', () {
      final secTitles = methodSections.map((s) => s.title).toList();
      expect(
        secTitles.toSet().length,
        secTitles.length,
        reason: '§2.x 方法章节标题重复',
      );
      final appTitles = appRows.map((r) => r.title).toList();
      expect(appTitles.toSet().length, appTitles.length, reason: '附录行标题重复');
      expect(
        appTitles.toSet(),
        secTitles.toSet(),
        reason: '附录行与 §2.x 方法章节标题不一一对应（新增模块须同步附录）',
      );
      final mismatched = <String>[];
      for (final s in methodSections) {
        int c = -1;
        for (final r in appRows) {
          if (r.title == s.title) {
            c = r.count;
            break;
          }
        }
        if (c != s.actual) {
          mismatched.add('${s.title}: 附录 $c / §2.x 实际 ${s.actual}');
        }
      }
      expect(mismatched, isEmpty, reason: '附录计数与 §2.x 实际行不一致：$mismatched');
      int sum = 0;
      for (final r in appRows) {
        sum += r.count;
      }
      expect(
        statedTotal,
        sum,
        reason: '附录合计行（$statedTotal）≠ 附录各行之和（$sum），请更新合计',
      );
    });

    test('文档声明的 BookApi 总数 == 程序化计数', () {
      int docCount = -1;
      for (final l in dlines) {
        if (l.contains('BookApi 接口当前共')) {
          docCount = _firstNumberAfter(l, '共');
          break;
        }
      }
      // 双解析器交叉校验：结构扫描（_extractMethods）与正则扫描
      // （_regexMethodNames）是两套独立实现，二者必须得到同一方法集合。
      // 这条断言是 P1-2 的防复发闸门——单解析器的盲区（如 record 返回
      // 类型）会让「文档数 == 解析器输出」这类自洽比较永久通过。
      final regexNames = _regexMethodNames(
        _read('lib/src/services/book_api.dart'),
      );
      final structuralOnly = bSet.difference(regexNames).toList()..sort();
      final regexOnly = regexNames.difference(bSet).toList()..sort();
      expect(
        structuralOnly,
        isEmpty,
        reason: '结构解析器多出方法（正则解析器未识别）：$structuralOnly',
      );
      expect(
        regexOnly,
        isEmpty,
        reason:
            '结构解析器漏掉方法（正则解析器已识别，疑似返回类型含括号/'
            '泛型导致丢行）：$regexOnly',
      );
      // 文档声明数必须同时等于两套独立解析结果
      expect(
        docCount,
        regexNames.length,
        reason:
            '文档声明 $docCount ≠ book_api.dart 正则独立计数 '
            '${regexNames.length}，请同步更新文档计数',
      );
      expect(
        docCount,
        bNames.length,
        reason: '文档声明 $docCount ≠ book_api.dart 实际 ${bNames.length}，请同步更新文档计数',
      );
    });

    // [审查 P2-2] 契约门禁的「第三边」：前 6 项只核文档/服务层，content hash
    // 不覆盖 rust/legado-ffi/src/ffi.rs 的导出面——新增 pub fn 但忘记跑
    // frb codegen、或 Rust 侧删函数而未重生成 Dart，都能静默通过 CI。
    // 本项做双向差集：
    //   · Rust 有 / Dart 无 → 失败（除非登记在 _ffiAllowedRustOnly）；
    //   · Dart 有 / Rust 无 → 失败（除非登记在 _ffiAllowedDartOnly，
    //     仅用于纯 Dart 辅助函数）。
    test('第 7 项：Rust FFI 导出面 ↔ Dart wrapper 双向闭合', () {
      final rustFns = _extractRustPubFns(
        _read('../rust/legado-ffi/src/ffi.rs'),
      );
      final dartFns = _extractDartFfiWrappers(
        _read('lib/src/bridge/ffi/ffi.dart'),
      );

      // 解析器自检（不钉死具体数字，避免每次新增导出都要改测试）：
      // 2026-11 人工核对为 328 unique 导出；数量骤降只可能是解析失效。
      expect(
        rustFns.length,
        greaterThan(300),
        reason: 'ffi.rs 仅解析出 ${rustFns.length} 个 pub fn，疑似解析器失效',
      );
      expect(
        dartFns.length,
        greaterThan(300),
        reason: 'ffi/ffi.dart 仅解析出 ${dartFns.length} 个 wrapper，疑似解析器失效',
      );

      final rustByNorm = _indexByIdent(rustFns);
      final dartByNorm = _indexByIdent(dartFns);
      expect(
        rustByNorm.length,
        rustFns.length,
        reason: 'Rust 导出名归一后发生碰撞：${_collisions(rustFns)}',
      );
      expect(
        dartByNorm.length,
        dartFns.length,
        reason: 'Dart wrapper 名归一后发生碰撞：${_collisions(dartFns)}',
      );

      final rustOnly =
          rustByNorm.entries
              .where(
                (e) =>
                    !dartByNorm.containsKey(e.key) &&
                    !_ffiAllowedRustOnly.contains(e.value),
              )
              .map((e) => e.value)
              .toList()
            ..sort();
      final dartOnly =
          dartByNorm.entries
              .where(
                (e) =>
                    !rustByNorm.containsKey(e.key) &&
                    !_ffiAllowedDartOnly.contains(e.value),
              )
              .map((e) => e.value)
              .toList()
            ..sort();

      expect(
        rustOnly,
        isEmpty,
        reason:
            '以下 Rust FFI 导出在 ffi/ffi.dart 无对应 wrapper'
            '（新增 pub fn 后是否漏跑 frb codegen？确属例外请登记到 '
            '_ffiAllowedRustOnly）：$rustOnly',
      );
      expect(
        dartOnly,
        isEmpty,
        reason:
            '以下 Dart wrapper 在 ffi.rs 无对应 pub fn'
            '（Rust 侧删导出后是否漏跑 codegen？纯 Dart 辅助函数请登记到 '
            '_ffiAllowedDartOnly）：$dartOnly',
      );
    });
  });
}

// ---------- 第 7 项校验：允许名单（集中登记，默认必须为空） ----------

/// Rust 有、Dart 无的登记例外。非空时须逐项注释「为什么不是漂移」。
const _ffiAllowedRustOnly = <String>{};

/// Dart 有、Rust 无的登记例外（仅限纯 Dart 辅助函数，逐项注释原因）。
const _ffiAllowedDartOnly = <String>{};

// ---------- 全量签名门禁允许名单（集中登记，默认必须为空） ----------

/// §2.x 中不映射到 BookApi 的纯 FFI 登记行。新增此类行必须显式登记并说明原因。
/// `rssUpdateSource`：§2 导语已明示尚未封装进 BookApi（能力由 `updateRssSource`
/// 接通、方法名不同且未登记 §1.7 表 A）。
/// `webviewSubmitResultWithMeta`：批2a 加法式 WebView 元信息回传（`final_url` +
/// `is_redirect`），纯 FFI 登记行；Dart 侧由 `PlatformBridgeService` 直调 FRB
/// wrapper，不进 BookApi/MockBookApi（避免扩展 Mock 契约面）。
const _signatureGateNonBookApiRows = <String>{
  'rssUpdateSource',
  'webviewSubmitResultWithMeta',
};

/// §2.x 签名门禁不覆盖的 BookApi-only 别名：§1.7 表 A 将
/// `getChaptersWithMeta` 映射到 §2.9 `getChapters` 行（复用同一 FFI），但两者
/// 返回类型不同（`ChapterListMeta` vs `List<BookChapter>`），§2.x 无独立行可冻结；
/// 其方法面由「每个 BookApi 方法都在契约中登记」断言覆盖。
const _signatureGateSharedRowOnlyMethods = <String>{'getChaptersWithMeta'};

class _SigParam {
  _SigParam(this.type, this.name, this.required, this.defaultValue);
  final String type;
  final String name;
  final bool required;
  final String? defaultValue;
}

class _SigParams {
  final List<_SigParam> positionalRequired = <_SigParam>[];
  final List<_SigParam> positionalOptional = <_SigParam>[];
  final List<_SigParam> named = <_SigParam>[];
}

class _BookMethodSig {
  _BookMethodSig(this.name, this.returnType, this.params);
  final String name;
  final String returnType;
  final _SigParams params;
}

class _ParsedContractSig {
  _ParsedContractSig(this.name, this.params);
  final String name;
  final _SigParams params;
}

class _Sec {
  _Sec(this.id, this.title, this.declared, this.actual, this.rowNames);
  final String id;
  final String title;
  final int declared;
  final int actual;
  final Set<String> rowNames;
}

class _AppRow {
  _AppRow(this.title, this.count);
  final String title;
  final int count;
}

// ---------- 解析工具（行扫描，不依赖正则） ----------

String _read(String p) => File(p).readAsStringSync();

/// 读取主文件并拼接其 part 文件内容（体检 §三.16 超长文件拆分后，
/// 类成员方法分布在分域 part 文件中；契约门禁按文本逐行提取，拼接后语义不变）
String _readWithParts(String p) {
  final src = File(p).readAsStringSync();
  final buf = StringBuffer(src);
  final partRe = RegExp("^part '([^']+)';", multiLine: true);
  final baseDir = p.substring(0, p.lastIndexOf('/') + 1);
  for (final m in partRe.allMatches(src)) {
    buf.write('\n');
    buf.write(File('$baseDir${m.group(1)}').readAsStringSync());
  }
  return buf.toString();
}

bool _isIdentChar(int c) {
  return (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c == 95;
}

final List<String> _blockStarts = [
  'final',
  'var',
  'return',
  'if',
  'for',
  'while',
  'switch',
  'case',
  'break',
  'continue',
  'throw',
  'new',
  'import',
  'export',
  'part',
  'class',
  'enum',
  'mixin',
  'const',
  'true',
  'false',
  'null',
  'async',
  'await',
  'try',
  'catch',
  'do',
  'else',
  'required',
  'super',
  'this',
  'operator',
  'late',
  // MockBookApi 批5 起以公开 setter 暴露注入字段（`set mockBackupInspect(...)`），
  // 带空格的 `set `/`get ` 只排除声明关键字，不误伤 `setBookCharset` 等方法名。
  'set ',
  'get ',
];

bool _candidate(String line) {
  if (line.length < 4) return false;
  if (line.codeUnitAt(0) != 32 || line.codeUnitAt(1) != 32) return false;
  if (line.codeUnitAt(2) == 32) return false;
  String rest = line.substring(2);
  for (final w in _blockStarts) {
    if (rest.startsWith(w)) return false;
  }
  int c0 = rest.codeUnitAt(0);
  if (c0 == 64 || c0 == 125 || c0 == 123) return false; // @ } {
  if (rest.startsWith('//') || rest.startsWith('*')) return false;
  return line.contains('(');
}

/// 声明参数列表的左括号位置。
///
/// 不能直接取行内第一个 `(`：返回类型可能自带括号——record 类型
/// `Future<({String kind, String value})> chapterPayAction({` 的第一个
/// `(` 属于类型字面量，取它会得到空方法名并把该方法整体丢弃
/// （2026-11-17 文档一致性核查发现的 P1-2 根因：BookApi 少计 1 个方法）。
/// 这里按 `<`/`>` 深度跳过泛型与 record 类型内部，只返回顶层 `(`。
int _declOpenParen(String line) {
  int angle = 0;
  for (int i = 0; i < line.length; i++) {
    int c = line.codeUnitAt(i);
    if (c == 60) {
      angle++;
      continue;
    }
    if (c == 62) {
      if (angle > 0) angle--;
      continue;
    }
    if (c == 40 && angle == 0) return i;
  }
  return -1;
}

/// 独立计数策略：正则直扫 `  Future<...> name(` / `  Stream<...> name(`。
///
/// 与 [_extractMethods] 的逐字符结构扫描是两套独立实现，用于交叉校验
/// BookApi 方法总数——单一解析器的盲区（如 record 返回类型）不得被
/// 文档计数"自洽"掩盖。
final RegExp _methodDeclRe = RegExp(
  r'^\s{2}(?:Future|Stream)<.+>\s+([A-Za-z_]\w*)\s*\(',
);

Set<String> _regexMethodNames(String src) {
  final names = <String>{};
  for (final line in src.split('\n')) {
    final m = _methodDeclRe.firstMatch(line);
    if (m == null) continue;
    final rest = line.trimLeft();
    if (_blockStarts.any((w) => rest.startsWith(w))) continue;
    names.add(m.group(1)!);
  }
  return names;
}

List<String> _extractMethods(String src, String className) {
  final names = <String>{};
  for (final line in src.split('\n')) {
    if (!_candidate(line)) continue;
    int p = _declOpenParen(line);
    if (p <= 2) continue;
    int e = p - 1;
    while (e > 2 && _isIdentChar(line.codeUnitAt(e))) {
      e--;
    }
    if (e < 3) continue;
    String name = line.substring(e + 1, p);
    if (name.isEmpty || name == className) continue;
    bool hasType = false;
    bool bad = false;
    for (int i = 3; i < e; i++) {
      int c = line.codeUnitAt(i);
      if (c == 61) {
        bad = true;
        break;
      }
      if (_isIdentChar(c) ||
          c == 60 ||
          c == 62 ||
          c == 91 ||
          c == 93 ||
          c == 42) {
        hasType = true;
      }
    }
    if (bad || !hasType) continue;
    names.add(name);
  }
  return names.toList();
}

bool _isRow(String l) {
  return l.length > 2 && l.codeUnitAt(0) == 124 && l.codeUnitAt(2) == 96;
}

/// 契约行首列的方法名：去反引号，截到第一个 '('。
String _rowName(String l) {
  String cell = _strip(_cells(l)[0]);
  int p = cell.indexOf('(');
  if (p >= 0) cell = cell.substring(0, p);
  return cell.trim();
}

/// 表格行拆分：按未转义的 `|` 分列（Markdown 表格内 `\|` 为字面竖线，
/// 如 §2.45 `dictRuleImport` 入参列 `text \| url`）。
List<String> _tableCells(String l) {
  final out = <String>[];
  String cur = '';
  for (int i = 0; i < l.length; i++) {
    final c = l.codeUnitAt(i);
    if (c == 92 && i + 1 < l.length) {
      cur += l.substring(i, i + 2);
      i++;
      continue;
    }
    if (c == 124) {
      final t = cur.trim();
      if (t.isNotEmpty) out.add(t);
      cur = '';
      continue;
    }
    cur += l[i];
  }
  final tail = cur.trim();
  if (tail.isNotEmpty) out.add(tail);
  return out;
}

/// 返回列单元格归一：优先取首个反引号代码段，否则截到全角括注「（」，
/// 再折叠空白（`Future<({String kind, String value})>` 等含括号类型不受影响）。
String _returnTypeOfCell(String cell) {
  final s = cell.trim();
  if (s.startsWith('`')) {
    final end = s.indexOf('`', 1);
    if (end > 1) return _normalizeTypeText(s.substring(1, end));
  }
  final k = s.indexOf('\u{FF08}');
  return _normalizeTypeText(_strip(k >= 0 ? s.substring(0, k) : s));
}

/// 类型/签名文本归一：折叠空白、统一逗号与泛型符号两侧空白。
String _normalizeTypeText(String s) {
  var t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  t = t.replaceAll(RegExp(r'\s*,\s*'), ', ');
  t = t.replaceAll(RegExp(r'\s*<\s*'), '<');
  t = t.replaceAll(RegExp(r'\s*>\s*'), '>');
  t = t.replaceAll(RegExp(r'\s*\?\s*'), '?');
  return t;
}

/// 提取 `book_api.dart` 中全部方法声明的完整签名（返回类型 + 参数结构）。
///
/// 支持跨行声明与含括号的 record 返回类型（如
/// `Future<({String kind, String value})> chapterPayAction({...})`）：
/// 用 [_declOpenParen] 跳过泛型/record 内部括号定位方法参数列表。
Map<String, _BookMethodSig> _extractBookApiSignatures(String src) {
  final out = <String, _BookMethodSig>{};
  final lines = src.split('\n');
  final startRe = RegExp(r'^  (?:Future|Stream)<');
  for (int i = 0; i < lines.length; i++) {
    if (!startRe.hasMatch(lines[i])) continue;
    var decl = lines[i].trim();
    int j = i;
    int close = _topLevelCloseParen(decl);
    while (close < 0 && j + 1 < lines.length) {
      j++;
      decl = '$decl ${lines[j].trim()}';
      close = _topLevelCloseParen(decl);
    }
    if (close < 0) continue;
    i = j;
    final p = _declOpenParen(decl);
    if (p <= 0) continue;
    int e = p - 1;
    while (e >= 0 && decl.codeUnitAt(e) == 32) {
      e--;
    }
    int s = e;
    while (s >= 0 && _isIdentChar(decl.codeUnitAt(s))) {
      s--;
    }
    if (e < s + 1) continue;
    final name = decl.substring(s + 1, e + 1);
    final ret = _normalizeTypeText(decl.substring(0, s + 1));
    final params = _parseParams(decl.substring(p + 1, close));
    out[name] = _BookMethodSig(name, ret, params);
  }
  return out;
}

/// 方法参数列表右括号下标（基于 [_declOpenParen] 定位的左括号配对）。
int _topLevelCloseParen(String decl) {
  final p = _declOpenParen(decl);
  if (p < 0) return -1;
  int depth = 0;
  for (int i = p; i < decl.length; i++) {
    final c = decl.codeUnitAt(i);
    if (c == 40) {
      depth++;
    } else if (c == 41) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 解析契约签名列 `name(params)`；无法解析返回 null。
_ParsedContractSig? _parseContractSignature(String sig) {
  final p = _declOpenParen(sig);
  if (p <= 0) return null;
  int depth = 0;
  int close = -1;
  for (int i = p; i < sig.length; i++) {
    final c = sig.codeUnitAt(i);
    if (c == 40) {
      depth++;
    } else if (c == 41) {
      depth--;
      if (depth == 0) {
        close = i;
        break;
      }
    }
  }
  if (close < 0) return null;
  if (sig.substring(close + 1).trim().isNotEmpty) return null;
  final name = sig.substring(0, p).trim();
  if (name.isEmpty) return null;
  return _ParsedContractSig(name, _parseParams(sig.substring(p + 1, close)));
}

/// 解析 Dart/契约参数列表为结构化分组：位置必选 / 位置可选 / 命名参数。
_SigParams _parseParams(String src) {
  final out = _SigParams();
  final s = src.trim();
  if (s.isEmpty) return out;

  int angle = 0;
  int paren = 0;
  int groupStart = -1;
  int groupOpen = 0;
  for (int i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c == 60) {
      angle++;
    } else if (c == 62) {
      if (angle > 0) angle--;
    } else if (c == 40) {
      paren++;
    } else if (c == 41) {
      if (paren > 0) paren--;
    } else if (angle == 0 && paren == 0 && (c == 123 || c == 91)) {
      groupStart = i;
      groupOpen = c;
      break;
    }
  }

  String base = s;
  String? groupBody;
  if (groupStart >= 0) {
    base = s.substring(0, groupStart).trim();
    if (base.endsWith(',')) {
      base = base.substring(0, base.length - 1).trim();
    }
    final closeCode = groupOpen == 123 ? 125 : 93;
    int depth = 0;
    int end = -1;
    for (int i = groupStart; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c == groupOpen) {
        depth++;
      } else if (c == closeCode) {
        depth--;
        if (depth == 0) {
          end = i;
          break;
        }
      }
    }
    if (end > groupStart) {
      groupBody = s.substring(groupStart + 1, end);
    }
  }

  if (base.isNotEmpty) {
    for (final seg in _splitTopLevel(base, 44)) {
      out.positionalRequired.add(_parseParam(seg));
    }
  }
  if (groupBody != null) {
    for (final seg in _splitTopLevel(groupBody, 44)) {
      final p = _parseParam(seg);
      if (groupOpen == 123) {
        out.named.add(p);
      } else {
        out.positionalOptional.add(p);
      }
    }
  }
  return out;
}

/// 解析单个参数：`required` / 类型 / 名称 / 顶层 `=` 默认值。
_SigParam _parseParam(String seg) {
  var s = seg.trim();
  String? def;
  final eq = _findTopLevelChar(s, 61);
  if (eq >= 0) {
    def = s.substring(eq + 1).trim().replaceAll(RegExp(r'\s+'), ' ');
    s = s.substring(0, eq).trim();
  }
  bool required = false;
  if (s.startsWith('required ')) {
    required = true;
    s = s.substring('required '.length).trim();
  }
  final m = RegExp(
    r'^(.*?)\s*([A-Za-z_][A-Za-z0-9_]*)$',
    dotAll: true,
  ).firstMatch(s);
  if (m == null) {
    return _SigParam(_normalizeTypeText(s), s, required, def);
  }
  return _SigParam(
    _normalizeTypeText(m.group(1)!),
    m.group(2)!,
    required,
    def,
  );
}

/// 顶层分隔符拆分（跳过 `<>` / `()` / `{}` / `[]` 与字符串字面量内部）。
List<String> _splitTopLevel(String s, int sep) {
  final out = <String>[];
  String cur = '';
  int angle = 0;
  int paren = 0;
  int brace = 0;
  int bracket = 0;
  int quote = 0;
  for (int i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (quote != 0) {
      cur += s[i];
      if (c == 92 && i + 1 < s.length) {
        i++;
        cur += s[i];
      } else if (c == quote) {
        quote = 0;
      }
      continue;
    }
    if (c == 39 || c == 34) {
      quote = c;
      cur += s[i];
      continue;
    }
    if (c == 60) {
      angle++;
    } else if (c == 62) {
      if (angle > 0) angle--;
    } else if (c == 40) {
      paren++;
    } else if (c == 41) {
      if (paren > 0) paren--;
    } else if (c == 123) {
      brace++;
    } else if (c == 125) {
      if (brace > 0) brace--;
    } else if (c == 91) {
      bracket++;
    } else if (c == 93) {
      if (bracket > 0) bracket--;
    }
    if (c == sep &&
        angle == 0 &&
        paren == 0 &&
        brace == 0 &&
        bracket == 0) {
      final t = cur.trim();
      if (t.isNotEmpty) out.add(t);
      cur = '';
    } else {
      cur += s[i];
    }
  }
  final tail = cur.trim();
  if (tail.isNotEmpty) out.add(tail);
  return out;
}

/// 查找顶层目标字符下标（跳过括号/泛型/字符串内部）；未找到返回 -1。
int _findTopLevelChar(String s, int target) {
  int angle = 0;
  int paren = 0;
  int brace = 0;
  int bracket = 0;
  int quote = 0;
  for (int i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (quote != 0) {
      if (c == 92) {
        i++;
        continue;
      }
      if (c == quote) quote = 0;
      continue;
    }
    if (c == 39 || c == 34) {
      quote = c;
      continue;
    }
    if (c == 60) {
      angle++;
    } else if (c == 62) {
      if (angle > 0) angle--;
    } else if (c == 40) {
      paren++;
    } else if (c == 41) {
      if (paren > 0) paren--;
    } else if (c == 123) {
      brace++;
    } else if (c == 125) {
      if (brace > 0) brace--;
    } else if (c == 91) {
      bracket++;
    } else if (c == 93) {
      if (bracket > 0) bracket--;
    } else if (c == target &&
        angle == 0 &&
        paren == 0 &&
        brace == 0 &&
        bracket == 0) {
      return i;
    }
  }
  return -1;
}

/// 参数结构规范串（用于契约与 BookApi 的逐参数比对）。
String _canonicalParams(_SigParams p) {
  String one(_SigParam x) {
    final req = x.required ? ' required' : '';
    final def = x.defaultValue == null ? '' : ' = ${x.defaultValue}';
    return '${x.type} ${x.name}$req$def';
  }

  return 'positionalRequired=[${p.positionalRequired.map(one).join(', ')}] '
      'positionalOptional=[${p.positionalOptional.map(one).join(', ')}] '
      'named=[${p.named.map(one).join(', ')}]';
}

/// §1.7 右列契约名：去反引号，截到第一个全角括号「（」。
String _contractName(String cell) {
  String c = _strip(cell);
  int p = c.indexOf('\u{FF08}');
  if (p >= 0) c = c.substring(0, p);
  return _strip(c);
}

/// 标题归一化：截到第一个全角括号「（」并 trim。
String _normTitle(String t) {
  int p = t.indexOf('\u{FF08}');
  if (p >= 0) t = t.substring(0, p);
  return t.trim();
}

/// 章节标题中「N 个方法」的 N；无则 -1。
int _declaredIn(String l) {
  int k = l.indexOf('个方法');
  if (k < 0) return -1;
  int i = k - 1;
  while (i >= 0 && l.codeUnitAt(i) == 32) {
    i--;
  }
  while (i >= 0) {
    int c = l.codeUnitAt(i);
    if (c >= 48 && c <= 57) {
      i--;
    } else {
      break;
    }
  }
  if (i < 0 || i + 1 >= k) return -1;
  return int.parse(l.substring(i + 1, k));
}

List<String> _cells(String l) {
  final parts = l.split('|');
  final out = <String>[];
  for (final p in parts) {
    final t = p.trim();
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

bool _isNum(String s) {
  if (s.isEmpty) return false;
  for (int i = 0; i < s.length; i++) {
    int c = s.codeUnitAt(i);
    if (c < 48 || c > 57) return false;
  }
  return true;
}

/// 去掉两端反引号与空白。
String _strip(String s) {
  while (s.isNotEmpty && (s.codeUnitAt(0) == 96 || s.codeUnitAt(0) == 32)) {
    s = s.substring(1);
  }
  while (s.isNotEmpty &&
      (s.codeUnitAt(s.length - 1) == 96 || s.codeUnitAt(s.length - 1) == 32)) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// 取字符串中最后一个数字串（合计行用，先去掉 *）。
int _lastNumber(String l) {
  int s2 = -1;
  String last = '';
  for (int i = 0; i < l.length; i++) {
    int c = l.codeUnitAt(i);
    if (c >= 48 && c <= 57) {
      if (s2 < 0) s2 = i;
    } else if (s2 >= 0) {
      last = l.substring(s2, i);
      s2 = -1;
    }
  }
  if (s2 >= 0) last = l.substring(s2);
  return last.isEmpty ? -1 : int.parse(last);
}

/// 「BookApi 接口当前共 **N**」中 N：marker 之后第一段数字。
int _firstNumberAfter(String l, String marker) {
  int k = l.indexOf(marker);
  if (k < 0) return -1;
  int i = k + marker.length;
  while (i < l.length && !(l.codeUnitAt(i) >= 48 && l.codeUnitAt(i) <= 57)) {
    i++;
  }
  int s3 = i;
  while (i < l.length && l.codeUnitAt(i) >= 48 && l.codeUnitAt(i) <= 57) {
    i++;
  }
  if (s3 == i) return -1;
  return int.parse(l.substring(s3, i));
}

// ---------- 第 7 项校验：Rust FFI 导出面 ↔ Dart wrapper ----------

/// 提取 Rust 源码中的 `pub fn` / `pub async fn` 函数名。
///
/// 先剥离注释与字符串字面量（避免文档里的「pub fn」与 raw string 误命中），
/// 再按 `pub` + 空白 + `(async )?fn` + 名字匹配：
/// - `pub(crate)` / `pub(super)` / `pub(in path)` 因 `pub` 后不是空白而排除；
/// - 泛型 `<...>` 与 `where` 子句位于函数名之后，不影响名字捕获；
/// - `#[frb]` / `#[allow]` 等属性在声明之前，不影响匹配；
/// - 同名函数可因 `#[cfg(feature)]` 双实现（如 `js_eval`），按名字去重。
Set<String> _extractRustPubFns(String src) {
  final re = RegExp(r'\bpub\s+(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)');
  return re.allMatches(_stripRustNonCode(src)).map((m) => m.group(1)!).toSet();
}

/// 提取 `ffi.rs` 的 `pub fn` 导出名 -> 返回类型（无 `->` 记为 `()`）。
///
/// 返回类型只取到函数体 `{` 之前（泛型/元组括号内部不截断）；注释与字符串
/// 经 [_stripRustNonCode] 剥离，`#[cfg]` 双实现按名去重（首次出现为准）。
Map<String, String> _extractRustPubFnReturns(String src) {
  final code = _stripRustNonCode(src);
  final re = RegExp(
    r'\bpub\s+(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(',
  );
  final out = <String, String>{};
  for (final m in re.allMatches(code)) {
    final name = m.group(1)!;
    int i = m.end - 1;
    int depth = 0;
    int close = -1;
    for (; i < code.length; i++) {
      final c = code.codeUnitAt(i);
      if (c == 40) {
        depth++;
      } else if (c == 41) {
        depth--;
        if (depth == 0) {
          close = i;
          break;
        }
      }
    }
    if (close < 0) continue;
    int k = close + 1;
    while (k < code.length && _isRustSpace(code.codeUnitAt(k))) {
      k++;
    }
    String ret = '()';
    if (k + 1 < code.length &&
        code.codeUnitAt(k) == 45 &&
        code.codeUnitAt(k + 1) == 62) {
      k += 2;
      final start = k;
      int angle = 0;
      int paren = 0;
      while (k < code.length) {
        final c = code.codeUnitAt(k);
        if (c == 60) {
          angle++;
        } else if (c == 62) {
          if (angle > 0) angle--;
        } else if (c == 40) {
          paren++;
        } else if (c == 41) {
          if (paren > 0) paren--;
        } else if (c == 123 && angle == 0 && paren == 0) {
          break;
        }
        k++;
      }
      ret = _normalizeTypeText(code.substring(start, k));
    }
    out.putIfAbsent(name, () => ret);
  }
  return out;
}

bool _isRustSpace(int c) {
  return c == 32 || c == 9 || c == 10 || c == 13;
}

/// 收集 §1.6 与 §1.6.1 两张登记表首列声明的 FFI 函数名（§1.6.1 附加登记表除外）。
Set<String> _exemptionTableNames(List<String> lines) {
  final names = <String>{};
  bool inSec16 = false;
  bool inSec161 = false;
  for (final l in lines) {
    if (l.startsWith('### 1.6 ')) {
      inSec16 = true;
      inSec161 = false;
      continue;
    }
    if (l.startsWith('### 1.6.1')) {
      inSec16 = false;
      inSec161 = true;
      continue;
    }
    if (l.startsWith('### ') || l.startsWith('## ')) {
      inSec16 = false;
      inSec161 = false;
      continue;
    }
    if (inSec161 && l.startsWith('**§1.6.1 附加登记')) {
      inSec161 = false;
      continue;
    }
    if (!inSec16 && !inSec161) continue;
    if (!_isRow(l)) continue;
    final cells = _tableCells(l);
    if (cells.isEmpty) continue;
    final name = _strip(cells[0]);
    if (name.isNotEmpty) names.add(name);
  }
  return names;
}

/// 剥离 Rust 源码中的注释与字符串字面量，保留换行（不改变行结构）。
///
/// 只服务于「pub fn 名字」提取，不做完整词法分析；覆盖行注释、可嵌套块
/// 注释、普通字符串、raw 字符串（`r#"…"#` / `br#"…"#`）。字符字面量
/// （`'x'`）不处理：Rust 的 `'static` 生命周期若按字符字面量成对剥离会
/// 吞掉后续代码，而字符字面量不可能包含函数名。
String _stripRustNonCode(String src) {
  final out = StringBuffer();
  final n = src.length;
  int i = 0;
  while (i < n) {
    final c = src.codeUnitAt(i);
    // 行注释：// ... 直到行尾
    if (c == 47 && i + 1 < n && src.codeUnitAt(i + 1) == 47) {
      while (i < n && src.codeUnitAt(i) != 10) {
        i++;
      }
      continue;
    }
    // 块注释：/* ... */（Rust 支持嵌套）
    if (c == 47 && i + 1 < n && src.codeUnitAt(i + 1) == 42) {
      int depth = 1;
      i += 2;
      while (i < n && depth > 0) {
        if (src.codeUnitAt(i) == 47 &&
            i + 1 < n &&
            src.codeUnitAt(i + 1) == 42) {
          depth++;
          i += 2;
        } else if (src.codeUnitAt(i) == 42 &&
            i + 1 < n &&
            src.codeUnitAt(i + 1) == 47) {
          depth--;
          i += 2;
        } else {
          if (src.codeUnitAt(i) == 10) out.write('\n');
          i++;
        }
      }
      continue;
    }
    // raw 字符串：整体跳过，仅保留换行
    final rawEnd = _rustRawStringEnd(src, i);
    if (rawEnd > i) {
      for (int k = i; k < rawEnd; k++) {
        if (src.codeUnitAt(k) == 10) out.write('\n');
      }
      i = rawEnd;
      continue;
    }
    // 普通字符串 / 字节串：跳过内容（含转义），保留内部换行
    if (c == 34) {
      i++;
      while (i < n) {
        final d = src.codeUnitAt(i);
        if (d == 92) {
          i += 2;
          continue;
        }
        if (d == 34) {
          i++;
          break;
        }
        if (d == 10) out.write('\n');
        i++;
      }
      continue;
    }
    out.writeCharCode(c);
    i++;
  }
  return out.toString();
}

/// 若 `i` 处起始一个 Rust raw 字符串（`r"` / `r#"` / `br"` / `br#"`），
/// 返回其结束后的下标；否则返回 -1。
int _rustRawStringEnd(String src, int i) {
  final n = src.length;
  if (i > 0 && _isIdentChar(src.codeUnitAt(i - 1))) return -1;
  int j = i;
  if (j < n && src.codeUnitAt(j) == 114) {
    j++; // r
  } else if (j + 1 < n &&
      src.codeUnitAt(j) == 98 &&
      src.codeUnitAt(j + 1) == 114) {
    j += 2; // br
  } else {
    return -1;
  }
  int hashes = 0;
  while (j < n && src.codeUnitAt(j) == 35) {
    hashes++;
    j++;
  }
  if (j >= n || src.codeUnitAt(j) != 34) return -1;
  j++;
  while (j < n) {
    if (src.codeUnitAt(j) == 34) {
      bool closed = true;
      for (int k = 0; k < hashes; k++) {
        if (j + 1 + k >= n || src.codeUnitAt(j + 1 + k) != 35) {
          closed = false;
          break;
        }
      }
      if (closed) return j + 1 + hashes;
    }
    j++;
  }
  return n;
}

/// 提取 frb 生成的 Dart wrapper 名（顶层 `Future<T> name(...)` /
/// `Stream<T> name(...)`）。
///
/// 生成文件中的桥接函数都是顶层声明（行首无缩进）；类内方法有缩进，
/// 天然排除。返回类型用贪婪 `.+` 吃到最后一个 `>`，兼容嵌套泛型。
Set<String> _extractDartFfiWrappers(String src) {
  final re = RegExp(r'^(?:Future|Stream)<.+>\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(');
  final names = <String>{};
  for (final line in src.split('\n')) {
    if (!line.startsWith('Future<') && !line.startsWith('Stream<')) continue;
    final m = re.firstMatch(line);
    if (m != null) names.add(m.group(1)!);
  }
  return names;
}

/// FFI 名字归一：Rust snake_case ↔ Dart lowerCamelCase。
///
/// frb 的数字边界规则不完全可逆（`archive_import_7z` → `archiveImport7Z`），
/// 故不实现具体大小写转换，统一「去下划线 + 小写」后比较；归一碰撞由
/// 调用方断言（当前两侧均无碰撞）。
String _normIdent(String s) => s.replaceAll('_', '').toLowerCase();

/// 归一名 -> 原始名（保留首次出现顺序）。
Map<String, String> _indexByIdent(Iterable<String> names) {
  final out = <String, String>{};
  for (final n in names) {
    out.putIfAbsent(_normIdent(n), () => n);
  }
  return out;
}

/// 归一后发生碰撞的原始名清单（用于失败原因提示）。
List<String> _collisions(Iterable<String> names) {
  final groups = <String, List<String>>{};
  for (final n in names) {
    groups.putIfAbsent(_normIdent(n), () => <String>[]).add(n);
  }
  final out = <String>[];
  for (final group in groups.values) {
    if (group.length > 1) out.addAll(group);
  }
  out.sort();
  return out;
}
