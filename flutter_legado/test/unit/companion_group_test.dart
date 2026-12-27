// [智能伴生分组 D3 | 2026-12-27] 伴生分组成员判定 + 书架页签回归
//
// 参考版依据（legado-with-MD3）：
// - `data/entities/BookGroup.kt:30-44`：IdReading=-20 / IdUnread=-21 /
//   IdReadFinished=-22 / IdReadFinishedUpdate=-23 / IdReadFinishedComplete=-24；
// - `data/dao/BookDao.kt` 五条 SQL（flowUnread/flowReading/flowReadFinished/
//   flowReadFinishedUpdate/flowReadFinishedComplete）：
//   未读 = `durChapterIndex=0 AND durChapterPos=0`（**不要求**
//   totalChapterNum>0，调研报告 R4：勿收紧）；
//   在读 = `totalChapterNum>0 AND durChapterIndex>0
//   AND durChapterIndex<totalChapterNum-1`；
//   已读 = `totalChapterNum>0 AND durChapterIndex>=totalChapterNum-1`
//   （恰在最后一章 = 已读，边界含等号）；
//   连载已读/完本已读 = 已读 ± `canUpdate`；
// - `data/AppDatabase.kt` onOpen 种子：order -30..-26、show 0（默认隐藏）；
//   `BookshelfViewModel.groupsFlow = flowShow() ORDER BY "order" ASC` →
//   伴生组（-30..-26）显示时排在「全部」（-10）**之前**。
//
// 本文件钉住：
// 1. `companionGroupMatches` 五组判定逐条对齐参考 SQL（含 totalChapterNum==0、
//    恰在最后一章、单章书等边界）；
// 2. `booksInGroup` 伴生分支：公开视图剔除私密分组书（PUBLIC_BOOK_FILTER 同口径）；
//    `visibleGroups(hideEmpty)` 对伴生组同样生效；
// 3. `_loadGroups` 页签排序：伴生组按 order 排在合成「全部」之前；show=false
//    （种子默认）时不出现。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';

import '../mocks/mocks.dart';

/// 进度字段构造捷径（其余字段走默认）
Book _book(
  String url, {
  int durChapterIndex = 0,
  int durChapterPos = 0,
  int totalChapterNum = 0,
  bool canUpdate = true,
  int group = 0,
}) => Book(
  bookUrl: url,
  name: url,
  durChapterIndex: durChapterIndex,
  durChapterPos: durChapterPos,
  totalChapterNum: totalChapterNum,
  canUpdate: canUpdate,
  group: group,
);

/// 伴生分组行构造捷径（种子默认 show=false，测试按需覆盖）
BookGroup _companionGroup(int groupId, String name, int order, {bool show = false}) =>
    BookGroup(groupId: groupId, groupName: name, order: order, show: show);

void main() {
  setUpAll(registerFallbacks);

  group('companionGroupMatches 成员判定（对齐参考版 BookDao.kt 五条 SQL）', () {
    test('未读：durChapterIndex==0 且 durChapterPos==0，不要求 totalChapterNum>0', () {
      // R4：参考版未读不要求 totalChapterNum>0（目录未取到的新书也属未读）
      expect(
        companionGroupMatches(_book('u', totalChapterNum: 0), BookGroupId.unread),
        isTrue,
        reason: 'totalChapterNum==0 且进度为 0 仍属未读（勿收紧）',
      );
      expect(
        companionGroupMatches(_book('u', totalChapterNum: 10), BookGroupId.unread),
        isTrue,
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterPos: 3, totalChapterNum: 10),
          BookGroupId.unread,
        ),
        isFalse,
        reason: 'durChapterPos>0 = 已开始阅读，不属未读',
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 5, totalChapterNum: 10),
          BookGroupId.unread,
        ),
        isFalse,
      );
    });

    test('在读：totalChapterNum>0 且 0<durChapterIndex<totalChapterNum-1', () {
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 5, totalChapterNum: 10),
          BookGroupId.reading,
        ),
        isTrue,
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 1, totalChapterNum: 10),
          BookGroupId.reading,
        ),
        isTrue,
        reason: 'durChapterIndex>0 即在读（第 1 章）',
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 9, totalChapterNum: 10),
          BookGroupId.reading,
        ),
        isFalse,
        reason: '恰在最后一章（=totalChapterNum-1）属已读，不在读',
      );
      expect(
        companionGroupMatches(_book('u', totalChapterNum: 10), BookGroupId.reading),
        isFalse,
        reason: 'durChapterIndex==0 属未读，不在读',
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 3, totalChapterNum: 0),
          BookGroupId.reading,
        ),
        isFalse,
        reason: 'totalChapterNum==0 不参与在读判定（参考 SQL 同口径）',
      );
    });

    test('已读：totalChapterNum>0 且 durChapterIndex>=totalChapterNum-1（边界含等号）', () {
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 9, totalChapterNum: 10),
          BookGroupId.readFinished,
        ),
        isTrue,
        reason: '恰在最后一章 = 已读',
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 10, totalChapterNum: 10),
          BookGroupId.readFinished,
        ),
        isTrue,
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 8, totalChapterNum: 10),
          BookGroupId.readFinished,
        ),
        isFalse,
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 0, totalChapterNum: 1),
          BookGroupId.readFinished,
        ),
        isTrue,
        reason: '单章书第 0 章即最后一章 = 已读（0 >= 1-1）',
      );
      expect(
        companionGroupMatches(
          _book('u', durChapterIndex: 5, totalChapterNum: 0),
          BookGroupId.readFinished,
        ),
        isFalse,
        reason: 'totalChapterNum==0 不判已读（参考 SQL totalChapterNum>0）',
      );
    });

    test('连载已读 = 已读+canUpdate；完本已读 = 已读+!canUpdate', () {
      final finishedUpdating =
          _book('u', durChapterIndex: 9, totalChapterNum: 10, canUpdate: true);
      final finishedComplete =
          _book('u', durChapterIndex: 9, totalChapterNum: 10, canUpdate: false);
      final reading = _book('u', durChapterIndex: 5, totalChapterNum: 10);

      expect(
        companionGroupMatches(finishedUpdating, BookGroupId.readFinishedUpdate),
        isTrue,
      );
      expect(
        companionGroupMatches(finishedUpdating, BookGroupId.readFinishedComplete),
        isFalse,
      );
      expect(
        companionGroupMatches(finishedComplete, BookGroupId.readFinishedComplete),
        isTrue,
      );
      expect(
        companionGroupMatches(finishedComplete, BookGroupId.readFinishedUpdate),
        isFalse,
      );
      expect(
        companionGroupMatches(reading, BookGroupId.readFinishedUpdate),
        isFalse,
        reason: '未读完不进连载/完本已读（与 canUpdate 无关）',
      );
      expect(
        companionGroupMatches(reading, BookGroupId.readFinishedComplete),
        isFalse,
      );
    });

    test('非伴生分组 ID 一律 false；isCompanionGroupId 只认 -20..-24', () {
      final any = _book('u', durChapterIndex: 0);
      expect(companionGroupMatches(any, BookGroupId.all), isFalse);
      expect(companionGroupMatches(any, BookGroupId.video), isFalse);
      expect(companionGroupMatches(any, 1), isFalse);
      expect(companionGroupMatches(any, 0), isFalse);

      for (final id in [
        BookGroupId.reading,
        BookGroupId.unread,
        BookGroupId.readFinished,
        BookGroupId.readFinishedUpdate,
        BookGroupId.readFinishedComplete,
      ]) {
        expect(isCompanionGroupId(id), isTrue, reason: '$id 应判定为伴生分组');
      }
      for (final id in [BookGroupId.all, BookGroupId.local, BookGroupId.video, -7, 0, 1, 32]) {
        expect(isCompanionGroupId(id), isFalse, reason: '$id 不应判定为伴生分组');
      }
    });
  });

  group('booksInGroup 伴生分支（书架页签数据源）', () {
    // 五书：未读 / 在读 / 连载已读 / 完本已读 / 私密分组书（进度 0 但属私密组 4）
    final books = [
      _book('u-unread'),
      _book('u-reading', durChapterIndex: 5, totalChapterNum: 10),
      _book('u-read-updating', durChapterIndex: 9, totalChapterNum: 10, canUpdate: true),
      _book('u-read-complete', durChapterIndex: 9, totalChapterNum: 10, canUpdate: false),
      _book('u-private', group: 4),
    ];
    // 顺序对齐 _loadGroups 排序后的真实形态：伴生组（-30..-26）在「全部」（-10）前
    final groups = [
      _companionGroup(BookGroupId.reading, '在读', -30),
      _companionGroup(BookGroupId.unread, '未读', -29),
      _companionGroup(BookGroupId.readFinished, '已读', -28),
      _companionGroup(BookGroupId.readFinishedUpdate, '连载已读', -27),
      _companionGroup(BookGroupId.readFinishedComplete, '完本已读', -26),
      const BookGroup(groupId: BookGroupId.all, groupName: '全部', order: -10, show: true),
    ];

    BookshelfState stateWith({Set<int> privateGroupIds = const <int>{}}) =>
        BookshelfState(
          books: books,
          groups: groups,
          privateGroupIds: privateGroupIds,
        );

    List<String> urlsIn(BookshelfState state, int groupId) => state
        .booksInGroup(
          groups.firstWhere((g) => g.groupId == groupId),
        )
        .map((b) => b.bookUrl)
        .toList();

    test('按阅读进度分发五组，公开视图剔除私密分组书', () {
      final state = stateWith(privateGroupIds: {4});
      // u-private 进度 0 本属未读，但属私密分组 4 → 公开视图剔除
      expect(urlsIn(state, BookGroupId.unread), ['u-unread']);
      expect(urlsIn(state, BookGroupId.reading), ['u-reading']);
      expect(urlsIn(state, BookGroupId.readFinished), ['u-read-updating', 'u-read-complete']);
      expect(urlsIn(state, BookGroupId.readFinishedUpdate), ['u-read-updating']);
      expect(urlsIn(state, BookGroupId.readFinishedComplete), ['u-read-complete']);
    });

    test('未设私密分组时私密组书按进度正常入组', () {
      final state = stateWith();
      expect(urlsIn(state, BookGroupId.unread), ['u-unread', 'u-private']);
    });

    test('隐藏空分组设置对伴生组同样生效（「全部」始终保留）', () {
      // 只有「在读」非空（u-reading），其余伴生组为空
      final state = BookshelfState(
        books: [_book('u-reading', durChapterIndex: 5, totalChapterNum: 10)],
        groups: groups,
      );
      final visible = state.visibleGroups(hideEmpty: true);
      expect(visible.map((g) => g.groupId), [
        BookGroupId.reading,
        BookGroupId.all,
      ], reason: '空伴生组隐藏，非空伴生组与「全部」保留');
      // hideEmpty=false 时全量返回
      expect(state.visibleGroups(hideEmpty: false).length, groups.length);
    });
  });

  group('书架 Notifier _loadGroups 页签排序（对齐参考版 flowShow ORDER BY "order"）', () {
    late MockRustApi mockApi;
    late ProviderContainer container;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      mockApi = MockRustApi();
      when(() => mockApi.getBooks()).thenAnswer((_) async => []);
      container = ProviderContainer(
        overrides: [bookApiProvider.overrideWithValue(mockApi)],
      );
      addTearDown(container.dispose);
    });

    /// 等待 build() 中的异步初始化（_loadSettings/_loadBooks/_loadGroups）完成
    Future<void> pumpInit() async {
      container.read(bookshelfNotifierProvider);
      await Future.delayed(Duration.zero);
      await Future.delayed(Duration.zero);
    }

    BookshelfState readState() => container.read(bookshelfNotifierProvider);

    test('伴生组显示（show=true）时按 order 排在「全部」之前', () async {
      when(() => mockApi.getBookGroups()).thenAnswer(
        (_) async => [
          _companionGroup(BookGroupId.reading, '在读', -30, show: true),
          _companionGroup(BookGroupId.unread, '未读', -29, show: true),
          const BookGroup(groupId: 1, groupName: '科幻', order: 0, show: true),
        ],
      );

      await pumpInit();

      expect(
        readState().groups.map((g) => g.groupName).toList(),
        ['在读', '未读', '全部', '科幻'],
        reason: '伴生组 order -30/-29 早于「全部」(-10)：对齐参考版种子排序',
      );
      expect(readState().hasGroupTabs, isTrue);
    });

    test('伴生组默认隐藏（种子 show=false）时书架只有「全部」页签', () async {
      when(() => mockApi.getBookGroups()).thenAnswer(
        (_) async => [
          _companionGroup(BookGroupId.reading, '在读', -30),
          _companionGroup(BookGroupId.unread, '未读', -29),
          _companionGroup(BookGroupId.readFinished, '已读', -28),
          _companionGroup(BookGroupId.readFinishedUpdate, '连载已读', -27),
          _companionGroup(BookGroupId.readFinishedComplete, '完本已读', -26),
        ],
      );

      await pumpInit();

      expect(
        readState().groups.map((g) => g.groupId).toList(),
        [BookGroupId.all],
        reason: '五行 show=0（Rust 种子默认）→ 全部过滤，仅合成「全部」',
      );
      expect(readState().hasGroupTabs, isFalse);
    });

    test('无伴生组行的旧库形态：「全部」仍置顶（排序修正不回归）', () async {
      when(() => mockApi.getBookGroups()).thenAnswer(
        (_) async => [
          const BookGroup(groupId: 1, groupName: '科幻', order: 0, show: true),
          const BookGroup(groupId: 2, groupName: '收藏', order: 1, show: true),
        ],
      );

      await pumpInit();

      expect(
        readState().groups.map((g) => g.groupName).toList(),
        ['全部', '科幻', '收藏'],
        reason: '合成「全部」order=-10 早于自定义组（order≥0），与修正前一致',
      );
    });
  });
}