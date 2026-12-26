import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../models/models.dart';
import '../utils/txt_toc_rule.dart';
import '../bridge/ffi.dart' show BridgeError;
import 'book_api.dart';

part 'mock_book_api_store.part.dart';
part 'mock_book_api_sources.part.dart';
part 'mock_book_api_search_rss.part.dart';
part 'mock_book_api_reader_data.part.dart';
part 'mock_book_api_discovery_cache.part.dart';
part 'mock_book_api_media_format.part.dart';
part 'mock_book_api_sync_tools.part.dart';
part 'mock_book_api_content_ext.part.dart';

// ↑ 分域 part 文件（体检 §三.16 超长文件拆分）：MockBookApi 按域拆为 mixin 组合，
// 各 mixin 方法原样搬移、合集实现 BookApi，零行为变更。

/// Mock 书籍 API 实现
///
/// 纯 Dart 实现，无需 Rust DLL，供 UI 轨开发使用。
/// 所有数据存储在内存中，会话内可读写。
/// 用法：`flutter run -d windows --dart-define=USE_MOCK=true`
///
/// ─── Mock 数据来源说明（REFACTORING_PLAN §6.4）───
///
/// 书源（BookSource）样本取自原 Android 端内置默认数据：
///   app/src/main/assets/defaultData/bookSources.json
///   （消消乐听书源，bookSourceType=1 音频源，含完整 ruleSearch/ruleExplore/ruleToc）
///
/// RSS 源（RssSource）样本取自原 Android 端内置默认数据：
///   app/src/main/assets/defaultData/rssSources.json
///   （使用说明 / 小说拾遗 / Meow云 / 烏雲净化，均为 legado 官方内置源）
///
/// HTTP TTS 引擎样本取自原 Android 端内置默认数据：
///   app/src/main/assets/defaultData/httpTTS.json
///   （百度 TTS / 阿里云语音，含真实 url 模板与 contentType）
///
/// 书架书籍（Book）消费合成脱敏样例资产
///   assets/mock_data/bookshelf_sample.json（USE_MOCK 数据源）：
///   结构严格对齐 flutter_legado/lib/src/models/book.dart 与
///   docs/API_CONTRACT.md §2.2（键名/类型与原版书架导出一致），
///   内容已全部替换为虚构数据（书名/作者/URL 均为示例值，http(s) 主机名
///   仅 example.com，不指向任何真实站点）；
///   来源与脱敏口径见 assets/mock_data/README.md。
///
/// ─── 已知语义偏差清单（批5 Mock 语义收敛后仍保留；UI 测试不得依赖）───
///
/// 1. `getChapterContent` 在线书分支：Mock 直接返回净化正文，不返回 Rust
///    `{"chapter_url","base_url","title","need_fetch":true}` JSON 元数据
///    （Mock 无书源抓取链；`getChapterContentFull` 口径与 Rust 一致）；
///    `fetchChapterContent` 仍返回固定网络正文占位串。
/// 2. `getChaptersWithMeta` 本地懒解析：TXT 真实文件支持显式目录规则 /
///    内置默认正则 / 长度分章，但不执行规则 replacement 的 JS 替换片段；
///    无真实文件（或非 TXT 本地格式）时生成确定性目录（≤10 章）而非抛
///    「无法打开文件」错误；目录缓存命中 `usedCustomRule` 恒 false（对齐 Rust）。
/// 3. `getChapterContent*` 净化范围：仅对启用且 `scopeContent` 的替换规则做
///    字面量 / 正则替换（`@js:` 不执行），不模拟去重复标题、简繁转换、
///    重新分段与内容缓存表（`getCachedChapter` 仍为旧占位实现）。
/// 4. `updateBook`：Dart `Book` 模型无法区分 `disableReadRecord`「缺键」与
///    显式 `false`——入参 false 且库内 true 时保留库内 true（显式关闭需走
///    `setReadRecordDisabled`）；`readConfig` 仍为类型化整列覆盖（未建模键
///    不可见，单键写走 `updateReadConfigField`）。
/// 5. 备份/恢复：`backup(password:)` 不实现字段级 AES 加密（仍写明文 JSON）；
///    `restore` 不支持原版 zip 备份（抛 `UnsupportedError`）；`backupInspect`
///    对 zip 容器无法解包探测加密条目（恒 `passwordRequired=false`，除非
///    显式注入 `mockBackupInspect`）；`restore` 仅回放 JSON 中 books /
///    bookSources / rssSources / replaceRules / bookGroups / bookmarks /
///    readRecords 段，且 `mockRestoreSummary` 显式注入时覆盖返回摘要。
/// 6. 搜索：`searchBooks` / `searchMultiStream` 仅按启用书源与 `sourceUrls`
///    过滤生成确定性假结果（无网络失败 / 超时 / 错误源分支）；
///    `searchMultiStream` 分页夹具仅第 1/2 页有结果，第 3 页起空页以验证
///    `has_more=false`（Rust 为「本页任一已推送批次非空」累积值）。
/// 7. `importBooks`：按 `bookUrl` upsert 并保留已存在书的 4 个阅读进度列，
///    不模拟 Rust 二级唯一索引 `(name, author)` 冲突时的 bookUrl 重映射。
class MockBookApi
    with
        MockBookApiStore,
        MockBookApiSources,
        MockBookApiSearchRss,
        MockBookApiReaderData,
        MockBookApiDiscoveryCache,
        MockBookApiMediaFormat,
        MockBookApiSyncTools,
        MockBookApiContentExt
    implements BookApi {
  MockBookApi() {
    _initMockData();
  }

  // ========== 初始化/版本 ==========

  @override
  Future<void> initialize() async {
    // Mock 模式无需初始化；确保书架样例资产已加载
    // （MockBookApi 构造器保持同步，资产读取为异步，经守卫惰性完成）
    await _ensureBooksLoaded();
  }

  @override
  Future<String> getVersion() async => 'mock-1.0.0';
}
