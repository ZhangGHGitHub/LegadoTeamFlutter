//! WebBook 书源抓取本体（P5 子批 2a 自 `legado-ffi/src/api/web_book.rs` 下沉）
//!
//! `RealBookSourceFetcher`（LegadoClient + AnalyzeUrl + AnalyzeRule）实现完整的
//! 搜索→详情→目录→正文链路。共享 crate 不持有宿主状态：HTTP 客户端、限流、
//! 登录头、DB 书籍变量、书源 JS setup 全部经 [`crate::deps::FetcherDeps`] 注入；
//! 入口函数为 async（宿主负责 runtime 驱动）。

use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use chardetng::{EncodingDetector, Iso2022JpDetection, Utf8Detection};
use encoding_rs::Encoding;
use legado_core::models::BookSource;
use legado_core::models::{Book, BookChapter};
use legado_core::web_book::{
    BookSourceFetcher, ChapterContentWithMeta, WebBookEngine, WebBookInfo, WebChapter,
    WebSearchResult,
};
use legado_core::{LegadoError, LegadoResult};
use legado_js::host_api::variable_store;
use legado_js::js_source::js_source_book::JsSourceBookOrchestrator;
use legado_js::JsSourceConfig;
use legado_net::{LegadoClient, LegadoRawResponse};
use legado_parser::{compile_regex_safe, set_global_variable_reader, AnalyzeUrl};

use crate::book_type::book_type_of_source;
use crate::deps::FetcherDeps;
use crate::js_adapter::{
    build_search_url_with_setup, build_toc_page_context, construct_analyzer_with_js_lib,
    construct_analyzer_with_source_context, construct_toc_page_analyzer, decode_js_error_url,
    sanitize_js_lib_for_quickjs,
};

/// 四级响应解码：显式 charset → Content-Type 头 → HTML meta → 统计探测
///
/// 前三级对齐原版 OkHttpUtils.ResponseBody.text：`explicit`（UrlOption.charset）
/// 最高优先，随后 `contentType()?.charset()`，再 `EncodingDetect.getHtmlEncode`
/// 的 meta 扫描；第四级对齐其 meta 无果后的 ICU4J `CharsetDetector` 统计探测
/// （探测失败回 UTF-8，见 [`decode_detected_or_lossy`]）。
///
/// `pub`（HTTP P2-19 尾项）：抓取链（[`RealBookSourceFetcher`]）与搜索链
/// （`legado_ffi::api::search`）共用本入口——探测实现仅此一处，避免双份代码。
/// 显式 charset 优先级不回退：头/meta/探测均不可能覆盖 `explicit`。
pub fn decode_web_response(
    bytes: &[u8],
    headers: &HashMap<String, String>,
    explicit: Option<&str>,
) -> String {
    let charset = explicit
        .filter(|s| !s.trim().is_empty())
        .map(str::to_string)
        .or_else(|| charset_from_content_type(headers))
        .or_else(|| charset_from_html_meta(bytes));
    match charset {
        // 前三级：按声明编码解码（未知标签在 decode_response_bytes 内回退 UTF-8）
        Some(charset) => AnalyzeUrl::decode_response_bytes(bytes, Some(&charset)),
        // 第四级：统计探测；探测为 UTF-8 / 无损解码失败 → 既有 lossy UTF-8 兜底
        None => decode_detected_or_lossy(bytes),
    }
}

/// 第四级自动探测解码（chardetng：encoding_rs 同作者的纯 Rust 探测器）
///
/// - TLD hint 传 `None`（对齐上游无域名线索口径）；
/// - `Utf8Detection::Allow`：上游 ICU4J 对合法 UTF-8 会检出 UTF-8；若按浏览器
///   规则 `Deny` 会把无标识的中文 UTF-8 页误判为 windows-1252（乱码回归）；
/// - ISO-2022-JP 按 chardetng 对可执行脚本的 Web 内容指引设 `Deny`；
/// - 含 BOM：BOM 直接决定编码并去 BOM 后解码（对齐上游
///   `Utf8BomUtils.removeUTF8BOM`，顺带支持标准 UTF-16 BOM 嗅探）；
/// - 无 BOM：探测结果非 UTF-8 时走 encoding_rs 无损 API
///   （`decode_without_bom_handling_and_without_replacement`，不注入替换字符）；
///   chardetng 不暴露置信度接口，故不设置信阈值（对齐上游无阈值）——无损解码
///   失败（探测结果与字节不符）即视为探测失败，回 lossy UTF-8；猜测为 UTF-8
///   同样交回 lossy UTF-8，保证既有 UTF-8 页行为逐字不变。
/// - 已知边界（P2-19 尾项审查 P2-2）：猜中 GBK/GB18030 族时无损 API 对混合
///   非法字节几乎总成功（GBK 码位覆盖极广），个别乱码正文会以有损结果进入
///   规则解析——与上游「无置信阈值」口径一致的选择；JSON 等纯 ASCII 响应
///   不受影响（UTF-8 猜测直接走 lossy UTF-8，ASCII 解码逐字一致）。
fn decode_detected_or_lossy(bytes: &[u8]) -> String {
    if let Some((encoding, bom_len)) = Encoding::for_bom(bytes) {
        // BOM 权威：decode_without_bom_handling 为有损替换解码（对齐上游
        // `String(bytes, Charset.forName(BOM 编码))`）
        return encoding
            .decode_without_bom_handling(&bytes[bom_len..])
            .0
            .into_owned();
    }

    let mut detector = EncodingDetector::new(Iso2022JpDetection::Deny);
    let _ = detector.feed(bytes, true);
    let guessed = detector.guess(None, Utf8Detection::Allow);
    if guessed == encoding_rs::UTF_8 {
        return String::from_utf8_lossy(bytes).into_owned();
    }
    match guessed.decode_without_bom_handling_and_without_replacement(bytes) {
        Some(decoded) => decoded.into_owned(),
        None => String::from_utf8_lossy(bytes).into_owned(),
    }
}

fn charset_from_content_type(headers: &HashMap<String, String>) -> Option<String> {
    let value = headers
        .iter()
        .find(|(name, _)| name.eq_ignore_ascii_case("content-type"))
        .map(|(_, value)| value.as_str())?;
    extract_charset_assignment(value)
}

fn extract_charset_assignment(value: &str) -> Option<String> {
    let lower = value.to_ascii_lowercase();
    let start = lower.find("charset")? + 7;
    let tail = &value[start..];
    let equal = tail.find('=')?;
    let value = tail[equal + 1..].trim();
    let value = value.trim_start_matches(['"', '\'']);
    let charset = value.split([';', ' ', '"', '\'']).next().unwrap_or("");
    (!charset.is_empty()).then(|| charset.to_string())
}

fn charset_from_html_meta(bytes: &[u8]) -> Option<String> {
    let head = String::from_utf8_lossy(&bytes[..bytes.len().min(16 * 1024)]);
    let meta_re = regex::Regex::new(r##"(?is)<meta\b[^>]*>"##).ok()?;
    let attr_re = regex::Regex::new(
        r##"(?is)([a-z_:][a-z0-9_:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))"##,
    )
    .ok()?;
    for tag in meta_re.find_iter(&head).map(|m| m.as_str()) {
        let mut attrs: HashMap<String, String> = HashMap::new();
        for caps in attr_re.captures_iter(tag) {
            let name = caps
                .get(1)
                .map(|m| m.as_str().to_ascii_lowercase())
                .unwrap_or_default();
            let value = caps
                .get(2)
                .or_else(|| caps.get(3))
                .or_else(|| caps.get(4))
                .map(|m| m.as_str().to_string())
                .unwrap_or_default();
            attrs.insert(name, value);
        }
        if let Some(charset) = attrs.get("charset").filter(|v| !v.trim().is_empty()) {
            return Some(charset.trim().to_string());
        }
        let is_content_type = attrs
            .get("http-equiv")
            .is_some_and(|v| v.eq_ignore_ascii_case("content-type"));
        if is_content_type {
            if let Some(cs) = attrs
                .get("content")
                .and_then(|v| extract_charset_assignment(v))
            {
                return Some(cs);
            }
        }
    }
    None
}

/// 详情/目录短时 HTML 缓存（对齐原版 Book.infoHtml / Book.tocHtml 进程内复用）
///
/// Flutter 信息页串行 `webbookInfo` → `webbookChapters` 时，原版在 analyzeBookInfo
/// 后把 body 写入 tocHtml，目录阶段不再二次 HTTP。无状态 FFI 无法携带 Book，
/// 故用 URL 键短 TTL 缓存承接同一次进入详情的重复拉页。
const PAGE_BODY_CACHE_TTL: Duration = Duration::from_secs(45);
const PAGE_BODY_CACHE_MAX: usize = 32;

struct PageBodyCache {
    entries: HashMap<String, (Instant, String)>,
}

impl PageBodyCache {
    fn new() -> Self {
        Self {
            entries: HashMap::new(),
        }
    }

    fn get(&mut self, url: &str) -> Option<String> {
        let now = Instant::now();
        self.entries
            .retain(|_, (t, _)| now.duration_since(*t) < PAGE_BODY_CACHE_TTL);
        self.entries.get(url).map(|(_, b)| b.clone())
    }

    fn put(&mut self, url: &str, body: String) {
        let now = Instant::now();
        self.entries
            .retain(|_, (t, _)| now.duration_since(*t) < PAGE_BODY_CACHE_TTL);
        if self.entries.len() >= PAGE_BODY_CACHE_MAX {
            // 简单淘汰：丢掉最旧一条
            if let Some(oldest) = self
                .entries
                .iter()
                .min_by_key(|(_, (t, _))| *t)
                .map(|(k, _)| k.clone())
            {
                self.entries.remove(&oldest);
            }
        }
        self.entries.insert(url.to_string(), (now, body));
    }
}

fn page_body_cache() -> &'static Mutex<PageBodyCache> {
    static CACHE: OnceLock<Mutex<PageBodyCache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(PageBodyCache::new()))
}

fn cache_get_page_body(url: &str) -> Option<String> {
    page_body_cache().lock().ok().and_then(|mut c| c.get(url))
}

fn cache_put_page_body(url: &str, body: &str) {
    if let Ok(mut c) = page_body_cache().lock() {
        c.put(url, body.to_string());
    }
}

// ─── P2-9 ② book 绑定扩面：BookMeta 进程级缓存 ────────────────────────────────
//
/// book 绑定扩面元信息（P2-9 ②）
///
/// 对齐上游 `Book`/`BaseBook` 字段面（Book.kt:122/146-148/206-212、
/// BaseBook.kt:19-31）：无状态 FFI 无法跨调用携带 Book 对象，用 URL 键
/// 进程级缓存承接详情/目录阶段 → 正文阶段的元信息流转：
/// - `webbook_info` 记录详情信息（name/author/tocUrl/lastChapter/variable）
/// - `webbook_chapters` 记录目录（章节 URL → book URL 映射 + lastChapter）
/// - `webbook_content` 按章节 URL 反查 meta，构造带字段的 `book` 绑定
#[derive(Clone, Debug, Default)]
struct BookMeta {
    name: String,
    author: String,
    book_url: String,
    toc_url: String,
    last_chapter: String,
    /// 规则变量 JSON（Map<String,Any> 序列化字符串，如 `{"custom":"x"}`；
    /// 对齐 WebBookInfo.variable / Book.variable，RuleDataInterface.kt:7-34）
    variable: Option<String>,
}

/// book 元信息缓存容量（bookUrl 键；仅**新键**插入溢出时整体清空——降级
/// LRU 为全量淘汰，与 PageBodyCache 的简单淘汰策略一致）
const BOOK_META_CACHE_MAX: usize = 512;
/// (书源 URL, 章节 URL) 复合键 → book URL 映射缓存容量（仅**新键**插入
/// 溢出时整体清空）
const CHAPTER_BOOK_CACHE_MAX: usize = 8192;

fn book_meta_cache() -> &'static Mutex<HashMap<String, BookMeta>> {
    static CACHE: OnceLock<Mutex<HashMap<String, BookMeta>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// (书源 URL, 章节 URL) 复合键 → book URL
///
/// [P2-11 §193] 复合键防串键：两本书（不同书源）章节 URL 相同（聚合源
/// 常见）时，正文阶段按**当前书源**的 sourceUrl 反查，不会绑定到别的书
/// 的 meta（对齐 reader.rs Task #16 `get_by_book_and_chapter_url` 复合键
/// 先例）；命中失败（换书源后旧源无记录等）回退既有空 name 字面量绑定。
fn chapter_book_cache() -> &'static Mutex<HashMap<(String, String), String>> {
    static CACHE: OnceLock<Mutex<HashMap<(String, String), String>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// (书源 URL, 章节 URL) 复合键 → **下一章** URL（目录阶段登记，[B-6] 用）
///
/// nextContentUrl 分页链的「命中下一章 URL 即截断」判定需要 nextChapterUrl
/// （上游 BookContent.kt:76-80 `mNextChapterUrl = nextChapterUrl ?:
/// getChapter(bookUrl, index+1)?.url`）。无状态 FFI 用进程级缓存承接
/// 目录 → 正文的流转（与 [`chapter_book_cache`] 同款模式）：目录抓取/
/// 重写/换源提交后按 (书源, 章节) 登记「下一章 URL」，正文分页阶段按
/// 复合键反查精确截断；未命中回退 URL 形态保守启发式
/// （见 [`pagination_truncation_heuristic`]）。
fn next_chapter_cache() -> &'static Mutex<HashMap<(String, String), String>> {
    static CACHE: OnceLock<Mutex<HashMap<(String, String), String>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// 记录 (书源, 章节) → 下一章 URL 映射（正文分页截断判定用，[B-6]）
///
/// 目录抓取/重写完成后调用（`record_chapter_list_cache`、refresh_toc 事务
/// 提交后、换源事务提交后）。按 index 稳定排序后逐章登记「索引更靠后的
/// 下一个**非卷**且 URL 非空章节」作为下一章；最后一章不登记——与上游
/// BookContent.kt 的 index-0 回绕 fallback 有意不同：截断哨兵不应指回首章，
/// 末页 next 指回首章时由 visited 去重终止而非误截断。
///
/// 容量策略与 [`chapter_book_insert_batch`] 一致：仅**新键**插入溢出容量
/// 上限（CHAPTER_BOOK_CACHE_MAX）时整体清空（best-effort 缓存，未命中
/// 回退 URL 形态启发式判定，不值得 LRU 排序开销）。
pub fn record_next_chapter_map(source_url: &str, chapters: &[WebChapter]) {
    if source_url.trim().is_empty() || chapters.is_empty() {
        return;
    }
    // 目录通常已按 index 有序，仍按 index 稳定排序兜底（卷章/分页乱序源
    // 防御；稳定排序保持同 index 章节的原始相对顺序）
    let mut sorted: Vec<&WebChapter> = chapters.iter().collect();
    sorted.sort_by_key(|c| c.index);
    // 逆序线性扫描：每个章节的「下一非卷章节」= 其后（index 更大方向）
    // 最近一个非卷且 URL 非空章节；空 URL 章节（= 目录页回退/卷章合成
    // URL）不登记——正文分页链的截断哨兵指向它们无意义（对齐上游
    // mNextChapterUrl 为空时不截断的语义）
    let mut next_non_volume: Option<String> = None;
    let mut entries: Vec<((String, String), String)> = Vec::new();
    for c in sorted.iter().rev() {
        if c.url.trim().is_empty() {
            continue;
        }
        if let Some(n) = next_non_volume.clone() {
            entries.push(((source_url.to_string(), c.url.clone()), n));
        }
        if !c.is_volume {
            next_non_volume = Some(c.url.clone());
        }
    }

    let mut map = match next_chapter_cache().lock() {
        Ok(m) => m,
        Err(_) => return,
    };
    let new_count = entries.iter().filter(|(k, _)| !map.contains_key(k)).count();
    if new_count > 0 && map.len() + new_count > CHAPTER_BOOK_CACHE_MAX {
        map.clear();
    }
    for (k, v) in entries {
        map.insert(k, v);
    }
}

/// 按 (书源 URL, 章节 URL) 反查下一章 URL（正文分页截断判定的精确通道）
fn lookup_next_chapter_url(source_url: &str, chapter_url: &str) -> Option<String> {
    next_chapter_cache()
        .lock()
        .ok()?
        .get(&(source_url.to_string(), chapter_url.to_string()))
        .cloned()
}

/// 按字段合并写入：新值非空覆盖，空字段保留旧值（详情/目录两阶段各自
/// 只掌握部分字段，互不冲掉）
///
/// [P2-11 §199] 容量判定：仅**新键**插入且已达容量上限时整体清空；更新
/// 既有键（merge 覆盖字段）不触发清空——修复旧版 `>=` 判定在满表时
/// 任何写入（含既有键更新）都清空的缺陷
fn book_meta_merge_insert(map: &mut HashMap<String, BookMeta>, key: String, patch: BookMeta) {
    let is_new = !map.contains_key(&key);
    if is_new && map.len() >= BOOK_META_CACHE_MAX {
        map.clear();
    }
    let entry = map.entry(key).or_default();
    if !patch.name.is_empty() {
        entry.name = patch.name;
    }
    if !patch.author.is_empty() {
        entry.author = patch.author;
    }
    if !patch.book_url.is_empty() {
        entry.book_url = patch.book_url;
    }
    if !patch.toc_url.is_empty() {
        entry.toc_url = patch.toc_url;
    }
    if !patch.last_chapter.is_empty() {
        entry.last_chapter = patch.last_chapter;
    }
    if patch.variable.is_some() {
        entry.variable = patch.variable;
    }
}

/// webbook_info：详情解析完成后记录 book 元信息（键 = 入参 bookUrl 原样）
///
/// P1-1：variable 优先取 DB `books.variable`（用户书籍变量，Dart 书籍
/// 信息页可编辑、持久化）；DB 无值/为空时回退 `@put`/putVariable 导出值
/// （info.variable，书源规则分析期默认值）。优先级理由：用户显式设置
/// 覆盖书源默认导出。
pub fn record_book_meta_from_info(deps: &FetcherDeps, book_url: &str, info: &WebBookInfo) {
    if book_url.trim().is_empty() {
        return;
    }
    let variable = db_book_variable(deps, book_url).or_else(|| info.variable.clone());
    let meta = BookMeta {
        name: info.name.trim().to_string(),
        author: info.author.trim().to_string(),
        book_url: if info.book_url.trim().is_empty() {
            book_url.to_string()
        } else {
            info.book_url.trim().to_string()
        },
        toc_url: info.toc_url.trim().to_string(),
        last_chapter: info.last_chapter.clone().unwrap_or_default(),
        variable,
    };
    if let Ok(mut map) = book_meta_cache().lock() {
        book_meta_merge_insert(&mut map, book_url.to_string(), meta);
    }
}

/// webbook_chapters：目录解析完成后记录 book 元信息 + (书源, 章节) → book 映射
///
/// `last_chapter` 取最后一个非卷章标题（对齐 Book.lastChapter 语义）；
/// 章节 URL 含空 URL 回退（= 目录页 URL）与卷章合成 URL，全部入映射，
/// 正文阶段按 (sourceUrl, 章节 URL) 复合键原样反查即可命中。
///
/// [P2-11 §193] 映射键为复合键 (书源 URL, 章节 URL)（`source_url` 入参）：
/// 同章节 URL 的不同书源书籍不串键（见 [`chapter_book_cache`] 注释）。
pub fn record_chapter_list_cache(
    deps: &FetcherDeps,
    book_url: &str,
    source_url: &str,
    toc_url: &str,
    name: &str,
    author: &str,
    chapters: &[WebChapter],
) {
    if book_url.trim().is_empty() {
        return;
    }
    let last = chapters
        .iter()
        .rev()
        .find(|c| !c.is_volume)
        .map(|c| c.title.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_default();
    let meta = BookMeta {
        name: name.trim().to_string(),
        author: author.trim().to_string(),
        book_url: book_url.to_string(),
        toc_url: toc_url.trim().to_string(),
        last_chapter: last,
        // P1-1：目录阶段也按 bookUrl 补 DB 用户变量；DB 无值 → None，
        // merge 语义保留详情阶段已记录的 @put 导出值（不冲掉）
        variable: db_book_variable(deps, book_url),
    };
    if let Ok(mut map) = book_meta_cache().lock() {
        book_meta_merge_insert(&mut map, book_url.to_string(), meta);
    }
    if let Ok(mut map) = chapter_book_cache().lock() {
        chapter_book_insert_batch(&mut map, source_url, book_url, chapters);
    }
    // [B-6] 同步登记 (书源, 章节) → 下一章 URL（正文分页「命中下一章即
    // 截断」的精确通道；未命中时正文阶段回退 URL 形态启发式）
    record_next_chapter_map(source_url, chapters);
}

/// [P2-11 §199] (书源, 章节) → book URL 批量写入：仅当**新键**数量使
/// 总量溢出容量上限（当前条数 + 新键数 > 容量）时整体清空再写入；重复
/// 记录同一批 (书源, 章节) 映射（既有键更新）不触发清空。整体清空与
/// BookMeta / PageBodyCache 的简单淘汰策略一致（best-effort 缓存，未命中
/// 回退空 name 字面量绑定，不值得 LRU 排序开销）。
fn chapter_book_insert_batch(
    map: &mut HashMap<(String, String), String>,
    source_url: &str,
    book_url: &str,
    chapters: &[WebChapter],
) {
    let new_count = chapters
        .iter()
        .filter(|c| {
            !c.url.trim().is_empty() && !map.contains_key(&(source_url.to_string(), c.url.clone()))
        })
        .count();
    if new_count > 0 && map.len() + new_count > CHAPTER_BOOK_CACHE_MAX {
        map.clear();
    }
    let src_key = source_url.to_string();
    let book_key = book_url.to_string();
    for ch in chapters {
        if !ch.url.trim().is_empty() {
            map.insert((src_key.clone(), ch.url.clone()), book_key.clone());
        }
    }
}

/// 按 bookUrl 原样查 book 元信息（目录解析前合并详情阶段的 variable 等字段）
fn lookup_book_meta_by_book_url(book_url: &str) -> Option<BookMeta> {
    book_meta_cache().lock().ok()?.get(book_url).cloned()
}

/// webbook_content：按 (书源 URL, 章节 URL) 复合键反查 book 元信息
///
/// (书源 URL, 章节 URL) → book URL（目录阶段映射）→ BookMeta（详情/目录
/// 阶段记录）。未命中（未走详情/目录 FFI 调用、缓存已淘汰、或换书源后
/// 当前书源下无记录）返回 None：正文阶段回退既有空 name 字面量绑定语义，
/// 不破坏既有书源。
///
/// [P2-11 §193] `source_url` 入参（当前书源 sourceUrl）——同章节 URL 的
/// 不同书源书籍不串键；未采用 FFI 面可选 bookUrl 入参方案（(a)），零
/// 契约面（`webbook_content` 签名不变、无 frb 再生成）。
fn lookup_book_meta_for_chapter(source_url: &str, chapter_url: &str) -> Option<BookMeta> {
    let book_url = chapter_book_cache()
        .lock()
        .ok()?
        .get(&(source_url.to_string(), chapter_url.to_string()))
        .cloned()?;
    book_meta_cache().lock().ok()?.get(&book_url).cloned()
}

/// bodyJs 变量 `book`（步骤 5 第二轮；审查修正 2026-12-27）：由调用点显式
/// 传入的「本书书籍元信息」构造 `book` 绑定 JS 表达式
///
/// 上游 evalJS `bindings["book"] = ruleData as? Book`（AnalyzeUrl.kt:405）
/// 仅当 ruleData 是 Book 对象时非 null：详情/目录/正文（WebBook.kt:222/322/448）、
/// 正文分页/副内容（BookContent.kt:86/113/141）、目录分页（BookChapterList.kt:74/104）
/// 均传 ruleData=book；搜索/发现（WebBook.kt:68/142）传 RuleData() → book 为
/// null。
///
/// [审查修正 2026-12-27] 本函数**不再**经进程级流程 scope
/// （`variable_store::current_flow_scope`）反查书籍——全局状态可能滞后于
/// 当前请求（深链直进正文时 scope 残留上一本书的 bookUrl；阅读期间后台
/// 刷新/换源另一本书时 scope 被切换），bodyJs 会拿到别的书的信息。现改为
/// 各请求调用点显式传入本书的书籍元信息：
/// - 书籍详情/目录请求：按本书 bookUrl 经 [`lookup_book_meta_by_book_url`]
///   查找（与缓存写入点 [`record_book_meta_from_info`] /
///   [`record_chapter_list_cache`] 同键；刷新目录链上 = 书籍主键
///   `book_key`，与登记键一致）；
/// - 正文请求：按（书源 URL, 章节 URL）复合键经
///   [`lookup_book_meta_for_chapter`] 查找（JS 编排器正文路径
///   `webbook_content` 同源）；
/// - 搜索/发现请求：传 `None`（上游 ruleData=RuleData() → book null，同口径）；
/// - 无法确认书籍信息属于当前这本书（缓存未命中/淘汰、深链未走详情/目录、
///   已知目录页路径无书籍上下文等）→ `None` → `book` 字段不注入（bodyJs 内
///   不可见，优雅降级），**绝不注入别的书的信息**。
///
/// 绑定表达式复用规则绑定路径的 [`iife_book_expr`]（审查建议 3）：字段面与
/// 可用方法（getVariable/putVariable/putCustomVariable/getCustomVariable/
/// setType/setReverseToc 等）对齐原版 Book 对象（RuleDataInterface.kt:7-34），
/// 而非裸 [`Book`] 序列化；`totalChapterNum` 初值 0（与目录层
/// [`book_binding_expr`] 调用同口径——请求阶段章总数未知）。
fn body_js_book_binding(source: &BookSource, meta: Option<&BookMeta>) -> Option<String> {
    // meta None → 不注入（book 必须为空，不得回退全局 scope 的书或字面量）
    let meta = meta?;
    Some(iife_book_expr(
        meta,
        book_type_of_source(source.book_source_type),
        0,
    ))
}

// ─── P2-9 ③：全局变量 store 桥接与书籍流程生命周期 ─────────────────────────────
//
/// 进程级幂等注册：把 parser 侧 `AnalyzeRule::get` 的全局兜底读取器
/// （`legado_parser::set_global_variable_reader`）指向本进程的
/// `legado_js::host_api::variable_store` 全局变量表。
///
/// P2-9 ③：JS 宿主 `java.put`/`java.get`/`getVariable`/`setVariable`
/// 读写的是**进程级全局**变量表（QuickJS 宿主 API，见
/// `quickjs_impl.rs` `register_variable_apis`），而规则 `@get:{k}`
/// 读的是 analyzer **本地**变量（优先级 localBindings → bookName/title
/// 特例 → variables）。两者此前无桥：「JS 写、规则读」的书源（小米阅读 /
/// 就去看网 / 手机小说）`@get` 恒空——手机小说 `ruleBookInfo.init` 里
/// `java.put("url", …)` 后 `tocUrl: @get:{url}` 取空 → 回退 book_url →
/// 目录页错。
///
/// 设计：legado-parser 不能依赖 legado-js（循环依赖），故桥读取器由本层
/// 注入；`AnalyzeRule::get` 仅在**本地查找全部未命中（或本地值为空）后**
/// 才读全局 store——不改动既有优先级，全局 store 是最低优先级兜底。
fn ensure_global_variable_bridge() {
    // 幂等重注册（非常量 OnceLock）：生产路径每次书籍流程入口调用，
    // 保证测试/其他注册方复位读取器后（`set_global_variable_reader(None)`）
    // 下一个流程入口自动恢复桥——前后对照测试（P2-9 ③）依赖该语义。
    //
    // P1-1/P1-2：读者改 `get_flow_variable`（flow scope 会话层 → 裸键持久层，
    // 见 variable_store 模块文档）：`@get` 兜底先读本流程命名空间
    // （`lgflow::{scope}{key}`），未命中回退裸键（持久层，跨书存活）——
    // 既防跨书会话串读（P1-2），又不把持久键当会话清掉（P1-1）。
    set_global_variable_reader(Some(Arc::new(|key: &str| -> Option<String> {
        variable_store::get_flow_variable(key)
    })));
}

/// 书籍流程入口：设置 flow scope（P2-9 ③ 生命周期，P1-1/P1-2 修复版）
///
/// 底层为 `variable_store::set_flow_scope`（进程级单槽）：
/// - scope 与当前相同 → 无操作（**同一本**书 info → toc → content 链
///   会话变量原样携带——就去看网正文 `java.get("动")` 等快路径依赖此；
///   `webbook_content` 无 bookUrl 入参、不触发本入口，scope 不变）；
/// - scope 变化（换书/换源/换阶段）→ **只清旧 scope 前缀**（上一流程
///   的会话键 `lgflow::{old}*`），再写入新 scope。
///
/// 流程键设计（沿用 P2-9 ③，对齐上游「变量不跨 analyzer 实例」语义）：
/// - `webbook_search` → `search:{bookSourceUrl}`：同书源翻页搜索复用，
///   换书源即清旧前缀；
/// - `webbook_info` / `webbook_chapters` / 刷新目录·换源等 → `book_url`
///   原样（换源用新源详情页 URL）：详情/目录/正文同一本书共享键。
///
/// **P1-1**：持久键（书源搜索期 `source.put` 的 `v_{sourceUrl}_{k}`、
/// `source.setVariable` 的 `sourceVariable_{sourceUrl}`、登录缓存
/// `loginHeader_*`/`userInfo_*`、`cache.*` 裸键——上游对应持久
/// CacheManager，无「换书清空」语义）是裸键、永不命中 scope 前缀 →
/// 换书不再误清（旧实现整表 `clear_variables()` 会连持久键一起清，
/// 导致「搜索期源写 token → 开详情换键 → 整表清 → 详情/目录
/// `source.getVariable()` 读空」）。
///
/// **P1-2**：会话键按流程命名空间隔离后，跨书源 `@get` 串读（语料：
/// `url` 5 写 2 跨读、`bid` 4 写 2 跨读）结构性消除；单槽 scope 的
/// 残余并发风险（两本**不同**书流程真并行时，后启动者清前者的前缀）
/// 见交付报告「残余风险」节。
///
/// 降级残留风险（沿用 P2-9 ③）：未走详情/目录 FFI 直接进正文（深链）时，
/// 正文阶段读到的仍是上一本书的全局变量；命中三源（手机小说正文规则
/// 不用 `@get`、就去看网正文 JS 对 `java.get` 空值有 `''` 兜底分支）
/// 均为优雅降级，不产错页。
///
/// `pub`：宿主（ffi `api::web_book` re-export）与入口收口的兄弟模块
/// （`reader`/`pre_update`/`source_switch`/`search`）在跑 ruleBookInfo
/// 的入口复用同一生命周期。
pub fn begin_book_flow(key: &str) {
    ensure_global_variable_bridge();
    let _ = variable_store::set_flow_scope(key);
}

/// P1-1：按 bookUrl 读用户书籍变量（DB `books.variable`）
///
/// Dart 书籍信息页可编辑的书籍变量持久化在 `books.variable`（reader.rs
/// 规则变量合并有同一读回先例）；进程级 BookMeta 缓存只能承载规则分析期
/// `@put`/putVariable 导出的值，生产上拿不到用户值（`ruleBookInfo.init` 里
/// `book.getVariable(...)` 永远返回空 → 按变量分支的行为不可达）。
///
/// 优先级：DB（用户显式设置、持久）> `@put` 导出（书源规则默认值）——
/// 用户设置应覆盖书源默认。
///
/// [P2-12] 入参为「书籍页取址点」（Dart `BookOpenUtils.bookFetchUrl` /
/// Rust `book_page_fetch_url` 的产物：originBookUrl 优先、空回退 bookUrl）：
/// 未换源书 = bookUrl 原样（`find_by_url` 直接命中）；换源后 = originBookUrl
/// （稳定主键 bookUrl 仍为旧源 URL，`find_by_url` 漏查 → 按
/// `find_by_origin_book_url` 反查补上）。
///
/// DB 未初始化 / 无此书行 / 值为空 → None（优雅降级：FFI 详情/目录链路
/// 在未接库时依旧可用），调用方回退 `@put` 导出值。
fn db_book_variable(deps: &FetcherDeps, book_url: &str) -> Option<String> {
    deps.book_variable_for(book_url)
}

/// P2-9 ②：构造 `book` 绑定 JS 表达式（经 AnalyzeRule 前置注入
/// `globalThis.book = <expr>`）
///
/// - `Some(meta)`：IIFE 对象，字段面对齐上游 Book.kt:122/146-148/206-212
///   （name/author/bookUrl/tocUrl/lastChapter/variable）+ 方法面
///   （getVariable/putVariable/getCustomVariable/putCustomVariable 对齐
///   RuleDataInterface.kt:7-34；`setType` 为本扩展、上游无同名方法；
///   `setReverseToc` 为脚本内标志——P2-11 ① 起落 [`variable_store`]
///   进程级裸键，见下）。
/// - **P2-11 ① `type` 初值真实化**：`book_type` 入参为书源 BookType 位标志
///   （调用点经 `book_type_of_source` 换算：TEXT=8 /
///   AUDIO=32 / IMAGE=64 / VIDEO=4 / FILE=136），与语料 `book.type=8/32/64`
///   切小说/音频/漫画模式的位标志语义一致（对齐上游 `io.legado.app.constant.
///   BookType`）；改造前硬编码 `0`，TEXT 源 `book.type` 恒 0 与 DB
///   `book.book_type`(8) 不一致。JS 侧 `book.type=N` / `book.setType(N)`
///   的覆盖值经 `__lgBookSetType` 桥落 [`variable_store`]，同书后续绑定
///   构造在 [`book_write_overlays`] 读回并优先于入参初值。
/// - `None`：逐字保留既有字面量语义（content 站点 `{"totalChapterNum":N,
///   "name":""}` / toc 站点 `{"name":…}`），不破坏未走详情/目录阶段的源。
fn book_binding_expr(
    meta: Option<&BookMeta>,
    fallback_name: &str,
    total_chapter_num: i32,
    content_site: bool,
    book_type: i32,
) -> String {
    match meta {
        Some(m) => iife_book_expr(m, book_type, total_chapter_num),
        None if content_site => {
            format!("{{\"totalChapterNum\": {total_chapter_num}, \"name\": \"\"}}")
        }
        None => serde_json::json!({ "name": fallback_name }).to_string(),
    }
}

/// P2-11 ①：读当前进程内 JS 写路径状态（[`variable_store`] 裸键持久层，
/// 由 quickjs 引擎 `java.__lgBook*` 宿主桥写入，见
/// `legado_js::host_api::quickjs_impl::register_book_binding_bridges`）：
///
/// 返回 (variable overlay, type 覆盖值, reverseToc 覆盖值)：
/// - variable overlay：`bookVar::{bookUrl}::` 前缀下全部键（JS
///   `book.putVariable` / `putCustomVariable` 写入），值为 IIFE 内存
///   `m[k]` 原样字符串（string 直存、非 string 存其 JSON.stringify 结果，
///   与内存 `b.variable` 语义一致）；
/// - type 覆盖值：`bookType::{bookUrl}`（JS `book.type=N` /
///   `book.setType(N)` 写入；i32 解析失败降级为无覆盖）；
/// - reverseToc 覆盖值：`bookReverseToc::{bookUrl}`（JS
///   `book.setReverseToc(f)` 写入；"true"/"1" → true，其余 → false）。
///
/// **生命周期**：进程级（`GLOBAL_VARIABLES`，进程重启即失——降级项，未做
/// 详情期 DB 持久化；详情期写入经 [`WebBookInfo`] 合并走既有换源 DB 路径
/// 可跨进程，见 `parse_book_info_from_body`）。
///
/// **可见性**（P2-15 修正，此前「同一书籍流程内后续规则/请求能看到前面
/// 阶段的写入」表述不准确——本函数只作用于**绑定构造期**，同阶段同
/// 字面量的规则之间不经本函数）：
/// 1. **跨阶段（本函数职责）**：同 `bookUrl` 的详情 → 目录 → 正文 /
///    二次详情 / 换源各阶段，每次**新构造** `book` 绑定都经本函数读回
///    并合并，后续阶段的绑定初值含前面阶段的写入；
/// 2. **同阶段跨规则**（P2-15，不经本函数）：同阶段规则 B 的绑定字面量
///    是构造时点快照，规则 A 在构造后的写入不经本函数可见——由 IIFE
///    `getVariable` 经 `__lgBookVarGet` 桥回读 store 兜底（见
///    [`BOOK_BINDING_IIFE`] 注释），以及 `java.get`/`@get` 经
///    `get_flow_variable` 链尾 bookVar 兜底（flow scope = 本书 bookUrl
///    时）；
///
/// 跨书以 `bookUrl` 隔离，不串读。**降级说明**：读取
/// 失败（store 异常等）三路全降级为「无 overlay」，绑定按入参初值 +
/// meta.variable 构造，不阻断规则求值。
fn book_write_overlays(book_url: &str) -> (HashMap<String, String>, Option<i32>, Option<bool>) {
    let Ok(keys) = variable_store::list_variable_keys() else {
        return (HashMap::new(), None, None);
    };
    let prefix = variable_store::book_var_key_prefix(book_url);
    let mut vars = HashMap::new();
    for key in &keys {
        let Some(remainder) = key.strip_prefix(&prefix) else {
            continue;
        };
        if remainder.is_empty() {
            continue;
        }
        if let Ok(Some(value)) = variable_store::get_variable(key) {
            vars.insert(remainder.to_string(), value);
        }
    }
    let type_override = variable_store::get_variable(&variable_store::book_type_key(book_url))
        .ok()
        .flatten()
        .and_then(|s| s.trim().parse::<i32>().ok());
    let reverse_override =
        variable_store::get_variable(&variable_store::book_reverse_toc_key(book_url))
            .ok()
            .flatten()
            .map(|s| matches!(s.trim(), "true" | "1"));
    (vars, type_override, reverse_override)
}

/// P2-11 ①：把 JS 写路径的 variable overlay 合并进基础 variable JSON
/// （overlay 值优先）。
///
/// `base` = `@put`/putVariable 导出值（`analyzer.export_variables_json`）
/// 或 meta.variable；`overlay` 见 [`book_write_overlays`]。overlay 值以
/// **JSON 字符串**插入对象（与 IIFE 内存 `m[k]` 恒为 string 的语义一致，
/// 非 string 写入在 IIFE 内已 JSON.stringify 为字符串）。`overlay` 为空
/// → `base` 原样返回（不重建，保留原值含非法 JSON 时的既有行为）；
/// `base` 为 None / 解析失败 / 非对象 → 降级为仅 overlay 对象。
/// 已知降级：`putVariable(k, null)` 只删 overlay 键（无 tombstone），
/// base 的同名键会在后续合并中复现。
fn merge_book_variable_json(
    base: Option<&str>,
    overlay: &HashMap<String, String>,
) -> Option<String> {
    if overlay.is_empty() {
        return base.map(str::to_string);
    }
    let mut object = match base.and_then(|b| serde_json::from_str::<serde_json::Value>(b).ok()) {
        Some(serde_json::Value::Object(map)) => map,
        _ => serde_json::Map::new(),
    };
    for (key, value) in overlay {
        object.insert(key.clone(), serde_json::Value::String(value.clone()));
    }
    serde_json::to_string(&object).ok()
}

/// [P2-15 剩项②] 换源合并点「陈旧 overlay 让位」用的 overlay 键域读取：
/// 返回 `book_url` 的 JS 写路径 variable overlay 全量键（[`book_write_overlays`]
/// 第 1 路）。overlay_key 解析与 [`parse_book_info_from_body`] 的读回点
/// 同构（meta 命中且非空取 meta.book_url，否则入参）——保证读到的键域与
/// 并入 `WebBookInfo.variable` 的 overlay 是同一份。
///
/// 供 `source_switch::yield_stale_overlay_to_db` 判定「哪些键属本进程 JS
/// 写路径残留 overlay」：仅该键域内的键参与让位，候选 ⊕ 详情 `@put` 导出
/// 的新鲜合并产物不受影响（T5 语义不变）。
pub fn book_var_overlay_map(book_url: &str) -> HashMap<String, String> {
    let overlay_key = lookup_book_meta_by_book_url(book_url)
        .map(|m| m.book_url)
        .filter(|u| !u.trim().is_empty())
        .unwrap_or_else(|| book_url.to_string());
    book_write_overlays(&overlay_key).0
}

/// `book` 绑定 IIFE 模板（占位符替换；占位符串在正常书名/变量值中
/// 不可能出现，替换安全）
///
/// P2-11 ①：`type` / `reverseToc` 由硬编码 `0`/`false` 改为占位符初值
/// （构造期经 [`book_write_overlays`] 读 JS 写路径覆盖值，缺省回落
/// `book_type` 入参 / `false`），并用 accessor 捕获局部 `_type`/`_rev`
/// ——语料直接赋值 `book.type = 8` 经 setter 落宿主桥；`putVariable` /
/// 两个 setter 在 `b.bookUrl` 非空时经 `hb` 探测 `java.__lgBook*` 桥
/// 写 [`variable_store`]（java-only 挂载；非 QuickJS 引擎探测为 null →
/// 静默退化仅改本地副本，等价改造前行为，不抛错）。
///
/// 【P2-15】`getVariable` 本地字面量未命中（undefined/null/''——空值语义
/// 与 P3-a 的 `java.get` 统一：本地空串视为未命中）时，经 `hb` 探测
/// `java.__lgBookVarGet` 桥回读 [`variable_store`] 的
/// `bookVar::{b.bookUrl}::{k}` 兜底：同阶段其他规则在本绑定**构造后**
/// 写入的值由此可见（闭合同阶段跨规则读路径；上游对应同书 `Book` 活
/// 对象的 `variable` map）。**边界**：字面量 `b.variable` 本身仍是构造
/// 期快照，不被其他规则的写入反向改写——直接读 `book.variable` 原始
/// JSON 看不到 store 新值，仅 `getVariable`/`java.get`/`@get` 读路径
/// 可见；桥缺失（非 QuickJS 引擎）时 `hb` 探测为 null，回退改造前
/// 纯本地字面量行为（不抛错）。
const BOOK_BINDING_IIFE: &str = r#"(function(){var _type=__TYPE__,_rev=__REVERSE_TOC__,_var=__VARIABLE__;function hb(n){try{if(typeof java!=='undefined'&&java&&typeof java[n]==='function'){return java[n];}}catch(e){}return null;}var b={name:__NAME__,author:__AUTHOR__,bookUrl:__BOOK_URL__,tocUrl:__TOC_URL__,lastChapter:__LAST__,variable:_var,totalChapterNum:__TOTAL__};b.getVariable=function(k){var m=null;try{if(b.variable){m=JSON.parse(b.variable)||{};}}catch(e){m=null;}if(!m){m={};}var v=m[k];if(v===undefined||v===null||v===''){if(b.bookUrl){var f=hb('__lgBookVarGet');if(f){var g=String(f(b.bookUrl,String(k)));if(g){return g;}}}return '';}return String(v);};b.putVariable=function(k,v){var m=null;try{if(b.variable){m=JSON.parse(b.variable)||{};}}catch(e){m=null;}if(m===null){m={};}var del=(v===null||v===undefined);if(del){delete m[k];}else{m[k]=(typeof v==='string')?v:JSON.stringify(v);}b.variable=JSON.stringify(m);if(b.bookUrl){var f=hb(del?'__lgBookVarDel':'__lgBookVarSet');if(f){if(del){f(b.bookUrl,k);}else{f(b.bookUrl,k,m[k]);}}}return true;};b.putCustomVariable=function(v){return b.putVariable('custom',v);};b.getCustomVariable=function(){return b.getVariable('custom');};Object.defineProperty(b,'type',{get:function(){return _type;},set:function(t){_type=t;if(b.bookUrl){var f=hb('__lgBookSetType');if(f){f(b.bookUrl,String(t));}}},configurable:true,enumerable:true});Object.defineProperty(b,'reverseToc',{get:function(){return _rev;},set:function(f){_rev=!!f;if(b.bookUrl){var h=hb('__lgBookSetReverseToc');if(h){h(b.bookUrl,String(_rev));}}},configurable:true,enumerable:true});b.setType=function(t){b.type=t;return true;};b.setReverseToc=function(f){b.reverseToc=f;return true;};return b;})()"#;

fn iife_book_expr(meta: &BookMeta, book_type: i32, total_chapter_num: i32) -> String {
    let json_str = |s: &str| serde_json::to_string(s).unwrap_or_else(|_| "\"\"".to_string());
    // P2-11 ①：读同书写路径 overlay（JS putVariable/type/reverseToc 写入，
    // 进程级 variable_store 裸键，跨流程可见）合并进绑定初值
    let (overlay, type_override, reverse_override) = book_write_overlays(&meta.book_url);
    let variable = merge_book_variable_json(meta.variable.as_deref(), &overlay);
    let variable_json = match &variable {
        Some(v) if !v.trim().is_empty() => {
            serde_json::to_string(v).unwrap_or_else(|_| "null".to_string())
        }
        _ => "null".to_string(),
    };
    let type_init = type_override.unwrap_or(book_type);
    let reverse_init = reverse_override.unwrap_or(false);
    BOOK_BINDING_IIFE
        .replace("__NAME__", &json_str(&meta.name))
        .replace("__AUTHOR__", &json_str(&meta.author))
        .replace("__BOOK_URL__", &json_str(&meta.book_url))
        .replace("__TOC_URL__", &json_str(&meta.toc_url))
        .replace("__LAST__", &json_str(&meta.last_chapter))
        .replace("__VARIABLE__", &variable_json)
        .replace("__TOTAL__", &total_chapter_num.to_string())
        .replace("__TYPE__", &type_init.to_string())
        .replace("__REVERSE_TOC__", &reverse_init.to_string())
}

/// P2-9 ②：详情（ruleBookInfo）阶段 `book` 绑定表达式：meta 命中 → IIFE
/// 扩面（getVariable/putVariable 等依赖，如 聚合书库 `ruleBookInfo.init`
/// 的 `book.getVariable("custom")` 读用户设置的换源变量）；未命中 → 回退
/// 既有 `{"name": fallback_name}` 字面量（原 HEAD 详情阶段无 `book` 绑定，
/// JS `book.*` 引用抛 ReferenceError，init 规则被 `if let Ok` 静默跳过；
/// 字面量令引用本身合法、方法调用同样降级，执行路径与原先一致）。
///
/// P2-11 ①：`book_type` 入参（书源 BookType 位标志，见
/// [`book_binding_expr`]）作 `book.type` 初值，JS 覆盖值经
/// [`book_write_overlays`] 优先。
fn detail_book_binding(book_url: &str, fallback_name: &str, book_type: i32) -> String {
    let meta = lookup_book_meta_by_book_url(book_url);
    book_binding_expr(meta.as_ref(), fallback_name, 0, false, book_type)
}

/// P2-9 ①：把「顶层原始响应内容」以 JSON 字面量注入 JS 全局 `src`，使单参
/// `java.getStringList(rule)` / `java.getString(rule)` / `java.getElements(rule)`
/// 的 content 回退重解析**顶层 content**——对齐上游 `AnalyzeRule.evalJS` 的
/// `bindings["src"] = content`（AnalyzeRule.kt L893+）与单参
/// `getStringList(rule, null)` 的 `mContent ?: this.content`（L215/L319）：
/// 上游规则步循环只更新局部 `result`、从不改 `this.content`，故多步链
/// （CSS 行 + `@js:` 行）的 JS 子步里单参 java.* 仍重解析**原始响应体**
/// （艾格动漫 intro 规则靠它取 `.nav-pills…@text` 线路列表）。
///
/// 机制：解析器 prologue 先注入 `globalThis.src = <子分析器 content>`
/// （链式子步 = 中间产物），随后按 `js_bindings` 逐条注入
/// `globalThis.{name} = {value}`——本绑定排在 `src` 行之后、覆盖之；
/// 绑定随 `js_bindings` 传播到链上子分析器（`eval_js_chain_steps` /
/// `run_js_steps_threaded` 的 `sub.add_js_binding`），子步同样看到原始内容。
/// 非链式执行时两处同值，行为不变。
///
/// 仅用于 content 稳定的顶层分析器（详情 / 目录列表 / 目录分页 / 正文 /
/// 搜索响应体）；**逐章 elem_analyzer 不套用**——其顶层 content 即章节
/// 元素 JSON（prologue `src` 行已与上游等价），逐元素链式子步仍见中间
/// 产物，作为已文档化残差（见交付报告 ④）。
fn bind_orig_src(
    analyzer: legado_parser::AnalyzeRule,
    content: &str,
) -> legado_parser::AnalyzeRule {
    let json = serde_json::to_string(content).unwrap_or_default();
    analyzer.with_js_binding("src", &json)
}

// ─── Real Fetcher（真实网络请求 + 规则解析） ────────────────────────────────────

/// 真实书源数据抓取器
///
/// 字节数组 → 小写 hex 字符串（对齐 Kotlin HexUtil.encodeHexStr）
fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        s.push(HEX[(b >> 4) as usize] as char);
        s.push(HEX[(b & 0xf) as usize] as char);
    }
    s
}

/// 若 URL 是 data: URI（可能带 `,{...}` 请求选项，如书山
/// `data:detailsUrl;base64,<b64>,{"type":"susan"}`），返回其解码内容：
/// - type 非空 → hex 编码字节（书山 init JS 用 java.hexDecodeToString 还原）
/// - 否则 → UTF-8 文本
fn fetch_data_uri_content(url: &str) -> Option<LegadoResult<String>> {
    let parsed = AnalyzeUrl::parse(url, &std::collections::HashMap::new(), 1).ok()?;
    data_uri_content_of(&parsed)
}

/// 已解析 [`AnalyzeUrl`] 的 data: URI 本地解码（`pub`）
///
/// data: URL 一律本地解码、不进 reqwest（reqwest 不支持 data: 协议 →
/// 「builder error for url (data:...)」）。语义同 [`fetch_data_uri_content`]，
/// 供**已持有解析结果**的调用方（发现页 `explore_api`）复用：直接消费
/// `response_type` 等 URL 选项，避免二次 parse 丢失 `,{"type":...}` 的
/// hex 语义（书源 JS 依赖 `java.hexDecodeToString(result)` 还原）。
/// 非 data: URI → `None`；是 data: URI 但解码失败 → `Some(Err(Internal))`。
pub fn data_uri_content_of(parsed: &AnalyzeUrl) -> Option<LegadoResult<String>> {
    if !parsed.is_data_uri() {
        return None;
    }
    Some(match parsed.get_byte_array_if_data_uri() {
        Some(bytes) => Ok(if parsed.response_type().is_some() {
            hex_encode(&bytes)
        } else {
            String::from_utf8_lossy(&bytes).to_string()
        }),
        None => Err(LegadoError::Internal("data: URI 内容解码失败".into())),
    })
}

/// 按书源 `enabledCookieJar` 补写侧门控标记头（批 1，对齐上游 `AnalyzeUrl.setCookie`）
///
/// - `source.enabled_cookie_jar == Some(true)` 时补 `CookieJar: 1`；
///   `Some(false)` / `None` 不补（None 按关，对齐上游
///   `source?.enabledCookieJar == true` 的 null→false 语义）；
/// - **只补不覆盖**：headers 已有同名键（大小写不敏感）时保持原值——
///   规则/登录 header 优先，标记头不得覆盖规则值；
/// - 该头是内部标记：`legado-net` 写侧按「存在即启用」决定响应 `Set-Cookie`
///   是否写回，并在发送前剥离（绝不出网），语义见
///   [`legado_net::COOKIE_JAR_HEADER`]。
/// - 同名键的固有风险与上游一致：书源 header 自带 `CookieJar` 键会被判定
///   为启用（跟随上游同名机制，不另造私有变体）。
pub fn apply_cookie_jar_marker(headers: &mut HashMap<String, String>, source: &BookSource) {
    apply_cookie_jar_marker_by_flag(headers, source.enabled_cookie_jar);
}

/// 按**显式开关值**补写侧门控标记头（`Some(true)` 才补，只补不覆盖）
///
/// 供不持 [`BookSource`] 但持等价源开关的调用点复用（批 2 收尾：封面规则
/// `BookCover.CoverRule.enabledCookieJar`，上游 `AnalyzeUrl(source = config)`
/// 同口径）；语义与 [`apply_cookie_jar_marker`] 完全一致：
/// - 非 `Some(true)`（false / None）不补（None 按关，对齐上游
///   `source?.enabledCookieJar == true` 的 null→false）；
/// - headers 已有同名键（大小写不敏感）时保持原值（只补不覆盖）。
pub fn apply_cookie_jar_marker_by_flag(
    headers: &mut HashMap<String, String>,
    enabled: Option<bool>,
) {
    if enabled != Some(true) {
        return;
    }
    if headers
        .keys()
        .any(|k| k.eq_ignore_ascii_case(legado_net::COOKIE_JAR_HEADER))
    {
        return;
    }
    headers.insert(legado_net::COOKIE_JAR_HEADER.to_string(), "1".to_string());
}

/// 剔除 `proxy` 伪请求头（键名大小写不敏感，单一实现）
///
/// 对齐上游 `AnalyzeUrl`（`AnalyzeUrl.kt:142-146`）：源 header 里的 `proxy`
/// 键是**代理配置**而非 HTTP 头——上游把它提取到独立 `proxy` 字段（随后由
/// `getProxyClient` 使用）并从 headerMap 删除。我方 `AnalyzeUrl` 只删除自己
/// 持有的 header 副本，调用方在发送前合并的**原始源 header** 仍可能重新带回
/// 该键，若不再剔除就会作为普通 HTTP 头发送（既泄漏凭据，也可能被服务端
/// 拒绝）。凡「源 header + AnalyzeUrl header」合并后、发送前必须调用本函数。
pub fn strip_proxy_header(headers: &mut HashMap<String, String>) {
    headers.retain(|key, _| !key.eq_ignore_ascii_case("proxy"));
}

/// 提取本次请求的代理配置并从合并请求头中移除 `proxy` 伪头（批2a）
///
/// 优先级对齐上游 `AnalyzeUrl`：
/// 1. URL 选项 `{"proxy": ...}`（`analyze_url.proxy()`；`apply_option` 覆盖语义）；
/// 2. 书源 `header` 的 `proxy` 键（上游 `AnalyzeUrl.kt:150-155` 从 headerMap
///    提取并移除）。
///
/// 返回值已 trim，空串视为未配置。调用方随后仍应调用 [`strip_proxy_header`]
/// 兜底（防大小写变体/其它路径残留）。
///
/// `pub`（批2C）：搜索路径（`legado_ffi::api::search::search_single_source`）
/// 复用本函数消费 `proxy` 选项，与 web_book 链路同一实现。
pub fn take_proxy_option(
    analyze_url: &AnalyzeUrl,
    headers: &mut HashMap<String, String>,
) -> Option<String> {
    let header_key = headers
        .keys()
        .find(|k| k.eq_ignore_ascii_case("proxy"))
        .cloned();
    let from_header = header_key.and_then(|k| headers.remove(&k));
    analyze_url
        .proxy()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .or_else(|| {
            from_header
                .map(|v| v.trim().to_string())
                .filter(|s| !s.is_empty())
        })
}

/// 构造 WebView 事件 `headers` 字段（JSON 对象字符串，批2a）
///
/// - 仅含显式请求头（源 header + URL 选项 header，`proxy` 伪头已剔除），
///   **不**合并属域 JS cookie（cookie 由 `WebViewRequest.cookie` 经
///   CookieManager 预写，避免与 Cookie 头重复）；
/// - 缺 `User-Agent` 时补进程默认 UA（对齐上游 `BaseSource.getHeaderMap`
///   缺省注入 UA + `BackstageWebView` 以 `headerMap[UA]` 设 userAgentString）。
fn serialize_webview_headers(headers: &HashMap<String, String>) -> String {
    let mut map = headers.clone();
    // 批2C R10 修复：内部 `CookieJar` 标记头（写侧门控，`apply_cookie_jar_marker`
    // 补入）不得经 WebView `loadUrl` 附加头外泄——HTTP 发送侧由 legado-net
    // 剥离，但 WebView 通道无剔除逻辑；搜索路径（头快照在标记头补入之后）
    // 同受本修复保护。
    map.retain(|k, _| !k.eq_ignore_ascii_case(legado_net::COOKIE_JAR_HEADER));
    if !map.keys().any(|k| k.eq_ignore_ascii_case("user-agent")) {
        map.insert("User-Agent".to_string(), legado_net::default_user_agent());
    }
    serde_json::to_string(&map).unwrap_or_default()
}

/// URL 选项 `webView=true` 抓取结果（批2a；`pub` 批2C：搜索路径复用）
#[derive(Debug)]
pub struct WebViewFetchResult {
    pub body: String,
    pub final_url: String,
    pub is_redirect: bool,
}

/// 批2C：WebView 等待取消守卫——Drop 时取消通道内请求并唤醒阻塞等待线程
///
/// `wait_result` 是 Condvar 阻塞等待（经 `spawn_blocking` 承载，任务不可取消）：
/// 调用方 future 被提前 drop（搜索取消 / 单源超时 abort）时，阻塞线程会占满
/// 至等待超时、通道内请求条目（attempts + 旁路 headers）滞留。本守卫持有请求
/// key 克隆，drop 即调 [`legado_core::webview_channel::cancel_webview_request`]
/// （`finish` 移除表项 + 旁路 headers + `notify_all`）→ 阻塞线程立即唤醒返回。
/// 正常完成 / 超时路径上 key 已出表，cancel 为 no-op（`finish` 返回 false）。
struct WebViewCancelGuard(String);

impl Drop for WebViewCancelGuard {
    fn drop(&mut self) {
        legado_core::webview_channel::cancel_webview_request(&self.0);
    }
}

/// URL 选项 `webView=true` 的 WebView 回流通道请求（批2a，方案 B）
///
/// 对齐上游 `AnalyzeUrl.executeStrRequest` 的 `useWebView` 分支：
/// - GET：以解析后 URL 载入 WebView；
/// - POST：先经既有 HTTP 汇聚点（保留 retry/followRedirects/timeout/proxy/
///   dnsIp）发 POST 取响应体，再以 `html=响应体, url=最终 URL` 载入 WebView
///   （对齐 `AnalyzeUrl.kt:462-481`）；
/// - `webJs` → WebView 内执行 JS；`webViewDelayTime` → 等待延时；`source_key`
///   留空（不注入 java/source/cache 接口）；`cookie` 预填属域 JS cookie；
/// - **降级策略（用户裁决 2026-12-26）**：无订阅者（headless/server/桌面）
///   或 WebView 回传 `[ERROR] ...` / 空结果 / 超时 → 返回明确错误，
///   **不静默回退普通 HTTP**；
/// - 阻塞等待经 `spawn_blocking` 包裹（内部 `Condvar` 阻塞）；等待超时由
///   `wait_timeout` 参数化（批2C：web_book 链路传 [`legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT`]
///   60s 语义不变；搜索链路传更小的单源预算余量值）；future 被提前 drop 时
///   经 [`WebViewCancelGuard`] 立即取消通道内请求并唤醒阻塞线程；
/// - 结果已是解码后 Unicode 字符串，调用方不得再
///   `decode_web_response`（防二次解码乱码）。
///
/// `pub`（批2C）：搜索路径（`legado_ffi::api::search::search_single_source`）
/// 复用本函数，与 web_book 链路同一实现。
///
/// P2-1 正文规则脚本穿透形态见 `webview_fetch_with_rules`（`pub(crate)`，仅
/// 本模块 `fetch_page` 使用）——本函数为其无穿透包装（穿透参数均 `None`，
/// 既有签名保持不变）。
pub async fn webview_fetch(
    analyze_url: &AnalyzeUrl,
    webview_headers: &HashMap<String, String>,
    request_headers: Option<HashMap<String, String>>,
    base_client: &LegadoClient,
    proxy: Option<&str>,
    wait_timeout: Duration,
) -> LegadoResult<WebViewFetchResult> {
    webview_fetch_with_rules(
        analyze_url,
        webview_headers,
        request_headers,
        base_client,
        proxy,
        wait_timeout,
        None,
        None,
    )
    .await
}

/// [`webview_fetch`] 的正文规则脚本穿透形态（P2-1 单遍加载语义）
///
/// 在 [`webview_fetch`] 全部语义之上增加两条穿透参数（对齐上游
/// `BackstageWebView(javaScript = webJs ?: jsStr, sourceRegex = sourceRegex)`，
/// `AnalyzeUrl.kt:495-513` + `WebBook.kt:456`）：
/// - `rule_web_js`（正文规则 webJs，即上游 jsStr）仅在 URL 选项 `webJs`
///   缺省时生效——地址设置里的 `webJs` 优先；
/// - `rule_source_regex`（正文规则 sourceRegex）非空 → 嗅探模式
///   （`action=webViewGetSource`，对齐上游 `SnifferWebClient`：命中
///   sourceRegex 的资源 URL 即响应体，javaScript 仅执行副作用、结果丢弃——
///   我方 Android 桥同名 action 语义一致）；两者皆空 → `action=webView`
///   （JS 收集结果，缺省 `document.documentElement.outerHTML`，对齐上游
///   `HtmlWebViewClient.getJs()`）。
///
/// 正文首页经本函数穿透后只需**一次** WebView 加载，不再经
/// `apply_content_web_hooks` 二次加载（调用方见 `get_content_with_meta`）。
// P2-1 穿透参数为加法扩参（既有 `webview_fetch` 签名保持不变）：参数集与
// `fetch_page`/上游 `BackstageWebView` 调用形态对齐，暂不拆结构体
//（同 `fetch_paginated_content` 先例）。仅本模块 `fetch_page` 使用 → `pub(crate)`。
#[allow(clippy::too_many_arguments)]
pub(crate) async fn webview_fetch_with_rules(
    analyze_url: &AnalyzeUrl,
    webview_headers: &HashMap<String, String>,
    request_headers: Option<HashMap<String, String>>,
    base_client: &LegadoClient,
    proxy: Option<&str>,
    wait_timeout: Duration,
    rule_web_js: Option<&str>,
    rule_source_regex: Option<&str>,
) -> LegadoResult<WebViewFetchResult> {
    let url = analyze_url.url().to_string();
    if !legado_core::webview_channel::has_subscribers() {
        return Err(LegadoError::Internal(format!(
            "URL 选项 webView=true 需要 WebView 能力，但当前无 WebView 通道订阅者（桌面/服务端/无头环境不可用；请求 {url}）"
        )));
    }

    let (webview_url, webview_html) = if *analyze_url.method() == legado_parser::RequestMethod::Post
    {
        let response =
            send_http_raw_with_client(base_client, analyze_url, request_headers, proxy).await?;
        if !response.is_success() {
            return Err(LegadoError::Network(format!(
                "HTTP {} for {}",
                response.status, url
            )));
        }
        let final_url = if response.url.is_empty() {
            url.clone()
        } else {
            response.url.clone()
        };
        let body = decode_web_response(&response.body, &response.headers, analyze_url.charset());
        (final_url, body)
    } else {
        (url.clone(), String::new())
    };

    let headers_json = serialize_webview_headers(webview_headers);
    // P2-1（单遍语义）：脚本优先级对齐上游 `BackstageWebView(javaScript =
    // webJs ?: jsStr, sourceRegex = sourceRegex)`（AnalyzeUrl.kt:495-513）——
    // URL 选项 `webJs` 优先，缺省用正文规则 webJs（jsStr）；sourceRegex 非空
    // → 嗅探模式（action=webViewGetSource，命中 URL 即响应体、JS 仅副作用），
    // 否则 JS 收集模式（action=webView，缺省 outerHTML）。
    let eff_js = analyze_url
        .web_js()
        .filter(|s| !s.is_empty())
        .or(rule_web_js.map(str::trim).filter(|s| !s.is_empty()))
        .unwrap_or("");
    let eff_source_regex = rule_source_regex
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("");
    let action = if eff_source_regex.is_empty() {
        "webView"
    } else {
        "webViewGetSource"
    };
    let req = legado_core::webview_channel::WebViewRequest {
        key: String::new(),
        action: action.into(),
        html: webview_html,
        url: webview_url.clone(),
        js: eff_js.to_string(),
        source_regex: eff_source_regex.to_string(),
        override_url_regex: String::new(),
        cache_first: false,
        delay_time: analyze_url.web_view_delay_time() as i64,
        is_rule: false,
        result: String::new(),
        // 留空：参考版 URL 选项路径 isRule=false → 不注入 java/source/cache 接口
        // （我方 Android 以「isRule 或 sourceKey 非空」判定注入，传非空会多注入）
        source_key: String::new(),
        cookie: legado_js::host_api::cookie_store::cookies_for_url(&webview_url),
        created_at_ms: 0,
    };
    // 批2C：发起与等待拆分（原 `request_and_wait_with_meta` 等价语义）——
    // 先入表 + 广播取 handle，再阻塞等待；取消守卫在 future 被 drop 时
    // （搜索取消 / 单源超时 abort）立即取消通道内请求并唤醒阻塞线程。
    let handle =
        legado_core::webview_channel::webview_manager().request_with_headers(req, headers_json);
    let _cancel_guard = WebViewCancelGuard(handle.key().to_string());
    let waited = tokio::task::spawn_blocking(move || handle.wait_result(wait_timeout))
        .await
        .map_err(|e| LegadoError::Internal(format!("WebView 等待任务失败: {e}")))?;
    let outcome = waited.map_err(|e| match e {
        LegadoError::Timeout(_) => {
            LegadoError::Timeout(format!("URL 选项 webView=true 等待 WebView 超时（{url}）"))
        }
        other => LegadoError::Internal(format!("URL 选项 webView=true 执行失败（{url}）：{other}")),
    })?;
    if outcome.result.starts_with("[ERROR]") || outcome.result.trim().is_empty() {
        return Err(LegadoError::Internal(format!(
            "URL 选项 webView=true 执行失败（{url}）：{}",
            if outcome.result.trim().is_empty() {
                "WebView 返回空结果"
            } else {
                outcome.result.as_str()
            }
        )));
    }
    let final_url = if outcome.final_url.trim().is_empty() {
        webview_url
    } else {
        outcome.final_url
    };
    Ok(WebViewFetchResult {
        body: outcome.result,
        final_url,
        is_redirect: outcome.is_redirect,
    })
}

/// 发送普通 HTTP 原始响应（批2a）：消费 `proxy` 与 `dnsIp`
///
/// - `dnsIp` 合法（可解析出至少一个 IP）→ 经 [`crate::request_options::send_raw_with_dns_ip`]
///   构造一次性自定义解析客户端（同时消费 proxy / retry / followRedirects /
///   `$timeout`）；
/// - `dnsIp` 非法/空 → 对齐上游 `inetAddress ?: Dns.SYSTEM` 回落系统 DNS；
/// - 其余情况按 proxy 派生 `LegadoClient::with_proxy` 后走既有 `send_raw`
///   汇聚点（`retry`/`followRedirects`/`$timeout` 语义不变）。
///
/// `pub`（批2C）：搜索路径（`legado_ffi::api::search::search_single_source`）
/// 复用本函数消费 `proxy` / `dnsIp`，与 web_book 链路同一实现。
pub async fn send_http_raw_with_client(
    base_client: &LegadoClient,
    analyze_url: &AnalyzeUrl,
    headers: Option<HashMap<String, String>>,
    proxy: Option<&str>,
) -> LegadoResult<LegadoRawResponse> {
    // 批2C data URI 守卫：`send_raw_with_dns_ip` 无 data: 短路（会把 `data:`
    // 喂给 reqwest 得 builder error）；fetch 路径靠 `fetch_page` 先行 data URI
    // 分支规避，本守卫为搜索等复用路径兜底——直接走 `send_raw`（内部
    // data URI 本地解码短路，保留 hex/type 语义），绝不进网络栈。
    if analyze_url.is_data_uri() {
        return crate::analyze_request::send_raw(base_client, analyze_url, headers).await;
    }
    if let Some(dns_ip) = analyze_url
        .dns_ip()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        // 步骤 5 第二轮：parse_dns_ips 已下沉 legado_net::dns_ip（主流程与
        // 脚本请求路径共用同一实现），此处改从新位置引用
        if !legado_net::parse_dns_ips(dns_ip).is_empty() {
            return crate::request_options::send_raw_with_dns_ip(
                base_client,
                analyze_url,
                headers,
                dns_ip,
                proxy,
            )
            .await;
        }
    }
    let client = match proxy {
        Some(p) => base_client.with_proxy(p)?,
        None => base_client.clone(),
    };
    crate::analyze_request::send_raw(&client, analyze_url, headers).await
}

/// bodyJs 执行上下文（P3-3：对齐上游 `AnalyzeUrl.evalJS` 的共享作用域）
///
/// 上游 evalJS 在 `source?.getShareScope() ?: SharedJsScope.getCryptoScope(…)`
/// 作用域求值（AnalyzeUrl.kt:419-424）——jsLib 定义可见、书源绑定
/// （`source`/`cookie`/java 扩展）注入。我方对应机制（均为脚本引擎既有
/// 接口，经 [`legado_js::executor::QuickJsExecutor`] 注入）：
/// - `js_lib`：书源 jsLib（`with_js_lib`；须经
///   `sanitize_js_lib_for_quickjs` 去 Rhino 特有行，与 loginCheckJs 同口径）；
/// - `setup_script`：书源 JS setup 脚本（`with_setup_script`；提供
///   `source`/`cookie`/`infoMap`/java 扩展/登录预置——由
///   [`FetcherDeps::setup_script_for`] 生成，ffi 宿主注入 explore snapshot
///   与登录缓存）；
/// - `source_tag`：引擎缓存/台账与宿主 API 的书源标识（一般
///   `book_source_url`——与规则/loginCheck 执行器同键，同源同上下文可命中
///   引擎缓存；`java.ajax` 等按 tag 取本源全局请求头）。
///
/// `java`（网络/缓存/cookie 原语）与 `cache` 全局为引擎创建期内置
/// （legado-js `register_all_apis`），不经本上下文注入；`key`/`page`/
/// `baseUrl`/`result`/`cookie`（缺省形态）由 `AnalyzeUrl::eval_body_js`
/// 前导绑定。
///
/// 步骤 5 第二轮新增三个可选变量（对齐上游 evalJS 绑定表 AnalyzeUrl.kt:403-405）：
/// `book`/`speakText`/`speakSpeed` 经 [`prepend_evaljs_var_bindings`] 拼入
/// setup_script 注入（引擎创建期求值、先于 bodyJs 主代码）；`None` 字段不注入。
/// `chapter` 原版 bindings 表也不提供（AnalyzeUrl.kt:395-424），不添加。
#[derive(Clone)]
pub struct BodyJsContext {
    /// 引擎书源 tag（引擎缓存键 `executor:<tag>` 与当前书源绑定）
    pub source_tag: String,
    /// 书源 jsLib（已 sanitize）
    pub js_lib: Option<String>,
    /// 书源 JS setup 脚本（source/cookie/infoMap/java 扩展）
    pub setup_script: Option<String>,
    /// book 绑定 JS 表达式（步骤 5 第二轮）：上游 `bindings["book"] = ruleData
    /// as? Book`（AnalyzeUrl.kt:405）——仅请求携带书籍信息时提供（详情/目录/
    /// 正文及其分页请求 ruleData=book；搜索/发现 ruleData=RuleData() → book
    /// 为 null）。由 [`body_js_book_binding`] 经 [`iife_book_expr`] 构造
    /// （审查建议 3：字段与可用方法 getVariable/putVariable 等对齐原版 Book
    /// 对象，非裸 [`Book`] 序列化）；书籍信息由调用点显式传入、无法确认属
    /// 于当前书时传 `None` 不注入（审查修正 2026-12-27，见
    /// [`body_js_book_binding`]）。`None` 不注入。
    pub book: Option<String>,
    /// 朗读文本（上游 `bindings["speakText"]`，AnalyzeUrl.kt:403）——仅朗读
    /// （HttpTTS）请求提供（HttpReadAloudService.kt:496-501 构造 AnalyzeUrl
    /// 时传 speakText）。`None` 不注入。
    ///
    /// 接线现状（审查建议 6，2026-12-27 登记）：我方朗读请求不经过 bodyJs
    /// 执行链路（HttpReadAloudService 口径的朗读取体未接入本模块 fetch 链），
    /// 目前没有生产代码传入本值；字段保留对齐上游 evalJS 绑定表，后续为朗读
    /// 请求接线 bodyJs 时直接传入即可。
    pub speak_text: Option<String>,
    /// 语速（上游 `bindings["speakSpeed"]`，AnalyzeUrl.kt:404；
    /// HttpReadAloudService.kt:499 传 speechRate，Int 语义）。`None` 不注入。
    ///
    /// 接线现状同 [`BodyJsContext::speak_text`]（审查建议 6）：无生产代码
    /// 传入本值。
    pub speak_speed: Option<i32>,
}

/// 消费 URL 选项 `bodyJs`（批2a）：仅非 webView 分支、响应解码后调用
///
/// 对齐上游 `AnalyzeUrl.kt:523-526`：`webView=true` 时 bodyJs 不执行；同时指定
/// `type`（hex/text/base64）时上游 type 分支提前返回，bodyJs 同样不执行——该
/// 守卫由本函数内部强制（审查修正 2026-12-27），全部调用方自动获得一致行为。
/// 无 quickjs 档沿用规则 JS 降级口径保留原文。
///
/// 无书源上下文形态（P3-3 前的旧口径）：等价
/// [`apply_body_js_option_with`] + `context = None`（引擎 tag `body_js`，
/// 无 jsLib/setup 注入）。
///
/// `pub`（批2C）：搜索路径（`legado_ffi::api::search::search_single_source`）
/// 复用本函数，与 web_book 链路同一实现。
pub fn apply_body_js_option(body: String, analyze_url: &AnalyzeUrl) -> LegadoResult<String> {
    apply_body_js_option_with(body, analyze_url, None)
}

/// [`apply_body_js_option`] 的书源上下文形态（P3-3：变量对齐原版 evalJS）
///
/// `context` 非空时执行器携带书源 jsLib + setup 脚本（`source`/`cookie`/
/// `infoMap`/java 扩展可见），引擎 tag 用 `context.source_tag`；缺省
/// `None` 保持旧口径（tag `body_js`、无注入）。守卫语义（bodyJs 空 /
/// `type` 非空 → 原样返回）两形态一致。
///
/// 步骤 5 第二轮：`context` 的 `book`/`speak_text`/`speak_speed` 非空字段
/// 经 [`prepend_evaljs_var_bindings`] 拼入 setup_script 注入（上游 evalJS
/// 绑定表 AnalyzeUrl.kt:403-405 同口径）。
pub fn apply_body_js_option_with(
    body: String,
    analyze_url: &AnalyzeUrl,
    context: Option<BodyJsContext>,
) -> LegadoResult<String> {
    if analyze_url
        .body_js()
        .map(str::trim)
        .unwrap_or("")
        .is_empty()
    {
        return Ok(body);
    }
    // 审查修正（2026-12-27）：同时指定 `type` 与 `bodyJs` 时不执行 bodyJs。
    // 上游 `AnalyzeUrl.kt:523-526` 中 `type != null` 分支提前返回，不会走到
    // bodyJs 求值；此前本函数只查 bodyJs 是否为空，正文（fetch_simple_cached）
    // /目录分页（fetch_toc_page_optional）/目录并发分页三条路径在 type 并存时
    // 仍会执行 bodyJs，与原版偏差（详情 fetch_page 的 type 分支本就提前返回、
    // 不受影响；搜索路径已先由调用方守卫修复）。守卫收敛到本函数内作单一
    // 真源，全部调用点自动一致。
    if analyze_url.response_type().is_some() {
        return Ok(body);
    }
    #[cfg(feature = "quickjs")]
    {
        let executor = match context {
            Some(ctx) => {
                let setup_script = prepend_evaljs_var_bindings(ctx.setup_script.as_deref(), &ctx);
                legado_js::executor::QuickJsExecutor::new(&ctx.source_tag)
                    .with_js_lib(ctx.js_lib)
                    .with_setup_script(setup_script)
            }
            None => legado_js::executor::QuickJsExecutor::new("body_js"),
        };
        analyze_url.eval_body_js(&body, &executor)
    }
    #[cfg(not(feature = "quickjs"))]
    {
        let _ = context;
        Ok(body)
    }
}

/// 步骤 5 第二轮：把上游 evalJS 变量绑定（book/speakText/speakSpeed）前置拼入
/// setup 脚本
///
/// 上游 `AnalyzeUrl.evalJS`（AnalyzeUrl.kt:395-424）把 `book`（ruleData
/// as? Book，:405）、`speakText`（:403）、`speakSpeed`（:404）放进绑定表，
/// 与 bodyJs 同作用域求值。我方 `AnalyzeUrl::eval_body_js`（legado-parser）
/// 前导只绑定 baseUrl/key/page/cookie 与 result，这三个变量改经执行器
/// setup_script 注入（引擎创建期求值、先于 bodyJs 主代码，与 jsLib/source
/// 同一时机——QuickJsExecutor 求值顺序 prelude → jsLib → setup → 主代码）。
///
/// 仅 `Some` 字段生成绑定语句：`None` 字段不注入（bodyJs 内 `book` 不可见，
/// `typeof book === 'undefined'`），同时避免无书籍/朗读信息的请求（搜索、
/// 字典、RSS 等）改变 setup_script——引擎缓存键含 setup_script 相等匹配
/// （legado-js `engine_cache::Entry::matches`），不注入即保持缓存命中。
///
/// 审查建议 4（2026-12-27）：拼入的 book 表达式 / speakText JSON 串经
/// [`escape_js_line_separators`] 对 U+2028/U+2029 转义（换用其他脚本引擎时
/// 避免语法错误）。
///
/// `#[cfg(feature = "quickjs")]`（审查建议 5）：唯一调用点在
/// [`apply_body_js_option_with`] 的 quickjs 分支内，非 quickjs 构建不编译
/// 本函数（否则产生「函数未使用」dead_code 警告，CI `-D warnings` 失败）。
#[cfg(feature = "quickjs")]
fn prepend_evaljs_var_bindings(setup_script: Option<&str>, ctx: &BodyJsContext) -> Option<String> {
    let mut bindings = String::new();
    if let Some(book) = ctx.book.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        // book 为 JS 表达式（[`iife_book_expr`] 绑定表达式；手工构造形态的
        // JSON 对象串亦兼容），行分隔符字符转义后原样拼接
        bindings.push_str("globalThis.book = ");
        bindings.push_str(&escape_js_line_separators(book));
        bindings.push_str(";\n");
    }
    if let Some(text) = ctx.speak_text.as_deref() {
        // JSON 字符串字面量（引号/反斜杠/换行天然转义）；行分隔符再转义
        bindings.push_str("globalThis.speakText = ");
        bindings.push_str(&escape_js_line_separators(
            &serde_json::to_string(text).unwrap_or_else(|_| "null".to_string()),
        ));
        bindings.push_str(";\n");
    }
    if let Some(speed) = ctx.speak_speed {
        bindings.push_str(&format!("globalThis.speakSpeed = {speed};\n"));
    }
    if bindings.is_empty() {
        return setup_script.map(str::to_string);
    }
    Some(match setup_script {
        Some(s) => format!("{bindings}{s}"),
        None => bindings,
    })
}

/// 审查建议 4（2026-12-27）：U+2028/U+2029 转义为 `\u2028`/`\u2029` 字面序列
///
/// 这两个字符在 JS 源码中是行终止符（ES2019 前行分隔符不算字符串内容），
/// 出现在字符串字面量内会导致「未终止的字符串字面量」语法错误；而
/// `serde_json::to_string` **不转义**它们（JSON 规范允许原始 U+2028 出现在
/// 字符串值中）。`\uXXXX` 转义形态对 JSON 解析器与 JS 引擎语义等价（解析后
/// 还原为原字符），换用不同脚本引擎均安全。
///
/// 适用面：书名/作者/目录章名/朗读文本等**数据**可能携带 U+2028/U+2029；
/// 绑定表达式模板（[`BOOK_BINDING_IIFE`]）本身为纯 ASCII 不含这两个字符，
/// 故对拼接产物整串替换安全（只会命中字符串值内的字符）。
///
/// `#[cfg(feature = "quickjs")]`：仅 [`prepend_evaljs_var_bindings`] 调用
/// （同建议 5 的条件编译口径）。
#[cfg(feature = "quickjs")]
fn escape_js_line_separators(s: &str) -> String {
    if s.contains('\u{2028}') || s.contains('\u{2029}') {
        s.replace('\u{2028}', "\\u2028")
            .replace('\u{2029}', "\\u2029")
    } else {
        s.to_string()
    }
}

/// 判断登录头能否附加到目标请求（目标是否与书源同站）
///
/// 对齐原版 `AnalyzeUrl.isLoginHeaderSite`（legado-upstream #1099）：
/// 登录头（Authorization/Cookie 等认证信息）只发送给与书源**同站**的请求
/// ——封面/正文资源常托管在第三方 CDN，跨域携带认证头会被对方风控拦截。
/// 判定粒度与 Cookie 的域处理一致（按二级域名 = eTLD+1），复用单一真源
/// [`legado_net::cookie_store::cookie_domain_key`]（与 Cookie 域键同规则，
/// 多段公共后缀/IP 字面量语义一致）。
///
/// - `request_url` 为 http(s) 绝对地址时直接判定；
/// - 相对链接按 `base_url`（请求基准：书源/书籍/目录 URL）拼接后判定；
/// - 任一方无法判定域名（非 http(s)、畸形串、缺 base）时保持旧行为 → `true`
///   （对齐原版 `getSubDomainOrNull` 返回 null 时的回落分支）。
pub fn is_login_header_site(source_url: &str, request_url: &str, base_url: Option<&str>) -> bool {
    let Some(source_domain) = legado_net::cookie_store::cookie_domain_key(source_url) else {
        return true;
    };
    let target_url = if starts_with_http(request_url) {
        request_url.trim().to_string()
    } else {
        let Some(base) = base_url.map(str::trim).filter(|b| !b.is_empty()) else {
            return true;
        };
        if !starts_with_http(base) {
            return true;
        }
        AnalyzeUrl::get_absolute_url(base, request_url)
    };
    match legado_net::cookie_store::cookie_domain_key(&target_url) {
        Some(target_domain) => target_domain.eq_ignore_ascii_case(&source_domain),
        None => true,
    }
}

/// 字符串是否以 http 开头（大小写不敏感，对齐原版 `startsWith("http", true)`）
fn starts_with_http(url: &str) -> bool {
    url.trim_start()
        .get(..4)
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http"))
}

/// 书源请求头集合（静态 header 与登录头分离保存，登录头按目标 URL 逐请求门控）
///
/// 原版在 `AnalyzeUrl` 构造期即决定登录头是否合并；我方书源 header 在业务
/// 入口统一解析后跨多个请求复用（目录/正文分页等），故保留两份并在每次
/// 出网请求处经 [`SourceHeaderSet::for_request`] 组装。
#[derive(Debug, Clone, Default)]
pub struct SourceHeaderSet {
    /// 源静态 header（`BookSource.header` + CookieJar 写侧标记）
    pub static_headers: HashMap<String, String>,
    /// 登录头（`loginHeader_<bookSourceUrl>`，仅同站请求附加）
    pub login_headers: HashMap<String, String>,
}

impl SourceHeaderSet {
    /// 按目标请求组装请求头：登录头仅在目标与书源同站时附加
    ///
    /// `base_url` 为相对目标 URL 的解析基准（无法判定域名时保持旧行为）。
    pub fn for_request(
        &self,
        source_url: &str,
        request_url: &str,
        base_url: Option<&str>,
    ) -> Option<HashMap<String, String>> {
        let mut headers = self.static_headers.clone();
        if !self.login_headers.is_empty() && is_login_header_site(source_url, request_url, base_url)
        {
            headers.extend(self.login_headers.clone());
        }
        if headers.is_empty() {
            None
        } else {
            Some(headers)
        }
    }
}

/// 基于 legado-net HTTP 客户端 + legado-parser 规则解析引擎，
/// 实现完整的搜索→详情→目录→正文链路（对标 Kotlin WebBook 对象）。
pub struct RealBookSourceFetcher {
    deps: FetcherDeps,
}

impl RealBookSourceFetcher {
    /// 兼容构造：仅注入 HTTP 客户端（其余注入面为空——行为=旧 server 版
    /// 能力起点：无登录头 / 无 DB 书籍变量 / 无书源 setup 脚本）
    pub fn new(client: LegadoClient) -> Self {
        Self::with_deps(FetcherDeps::with_client(client))
    }

    /// 全量注入构造（宿主侧生产入口）
    pub fn with_deps(deps: FetcherDeps) -> Self {
        Self { deps }
    }

    /// 注入面只读访问（入口层构造引擎/变量链时复用）
    pub fn deps(&self) -> &FetcherDeps {
        &self.deps
    }

    /// 解析书源 header 字段为请求头集合（静态 header 与登录头分离保存）
    ///
    /// 对齐原版 `BaseSource.getHeaderMap`：
    /// 1. 书源静态 `header` 字段（JSON map）；
    /// 2. `source_login_cache::get_login_header`（登录后保存的 loginHeader，
    ///    覆盖同名键，对齐原版 putAll 顺序 loginHeader 在后）——**独立保存**，
    ///    由 [`SourceHeaderSet::for_request`] 按目标请求 URL 门控后合并
    ///    （原版 #1099 `AnalyzeUrl.isLoginHeaderSite`：仅同站请求附加）。
    ///
    /// JS `java.setCookie` 写入的 cookie **不再在本函数注入**（2026-09-23 上游同步，
    /// 用户裁决）：取用改按**请求 URL 属域**（`fetch_page` 层
    /// `cookie_store::cookies_for_url`，cookie 属于域名而非书源，同域 cookie 跨书源
    /// 共享），与 JS `java.ajax` 路径共用同一底层函数与单一真源
    /// `legado_net::cookie_store::cookie_domain_key`。
    ///
    /// 写侧 CookieJar 门控（批 1）：`enabled_cookie_jar == Some(true)` 时经
    /// [`apply_cookie_jar_marker`] 补内部标记头（只补不覆盖），随 headers 流入
    /// `fetch_page` / `fetch_simple_cached` / 目录分页并发分支等全链路请求。
    pub fn parse_source_header_set(&self, source: &BookSource) -> SourceHeaderSet {
        let mut static_headers: HashMap<String, String> = source
            .header
            .as_ref()
            .and_then(|h| serde_json::from_str(h).ok())
            .unwrap_or_default();

        // 写侧 CookieJar 门控标记（批 1）：开启源补内部标记头；发送前由
        // legado-net 剥离，绝不出网。读侧 DB cookie 注入（fetch_page 层）
        // 无条件、与本标记无关。
        apply_cookie_jar_marker(&mut static_headers, source);

        let login_headers = self
            .deps
            .login_header_for(&source.book_source_url)
            .and_then(|json| serde_json::from_str::<HashMap<String, String>>(&json).ok())
            .unwrap_or_default();

        SourceHeaderSet {
            static_headers,
            login_headers,
        }
    }

    /// 解析书源 header 字段为请求头（**无条件**合并登录头，仅测试/兼容保留）
    ///
    /// 等价于「目标 = 书源自身站点」的 [`Self::parse_source_headers_for_url`]：
    /// 仅测试（如上表口径回归）与历史兼容调用保留；**书源抓取链不得新增
    /// 调用点**——生产链路一律使用 [`Self::parse_source_header_set`] +
    /// [`SourceHeaderSet::for_request`]（或 [`Self::parse_source_headers_for_url`]）
    /// 按目标 URL 同站门控登录头（批29b 审查 P3-4）。
    pub fn parse_source_headers(&self, source: &BookSource) -> Option<HashMap<String, String>> {
        self.parse_source_headers_for_url(source, &source.book_source_url, None)
    }

    /// 解析书源 header 字段为请求头（登录头按目标请求 URL 门控）
    ///
    /// 对齐原版 `AnalyzeUrl` 构造期的 `getHeaderMap(hasLoginHeader && isLoginHeaderSite(mUrl))`：
    /// 登录头只在目标与书源同站（eTLD+1 相同）时附加；跨域（CDN 等）不附加，
    /// 无法判定域名时保持旧行为。`base_url` 用于相对请求 URL 的解析基准
    /// （书源/书籍/目录 URL）。
    pub fn parse_source_headers_for_url(
        &self,
        source: &BookSource,
        request_url: &str,
        base_url: Option<&str>,
    ) -> Option<HashMap<String, String>> {
        self.parse_source_header_set(source).for_request(
            &source.book_source_url,
            request_url,
            base_url,
        )
    }

    /// 以 `AnalyzeUrl` 解析结果为目标的 header 解析（base_url 取解析器携带值）
    ///
    /// 请求 URL 用解析后的最终地址；相对路径基准用 [`AnalyzeUrl::base_url`]
    /// （变量 `baseUrl`，搜索链由 `build_search_url_with_setup` 注入书源 URL）。
    fn source_headers_for_analyze_url(
        &self,
        source: &BookSource,
        analyze_url: &AnalyzeUrl,
    ) -> Option<HashMap<String, String>> {
        let base = analyze_url.base_url();
        let base = if base.trim().is_empty() {
            None
        } else {
            Some(base)
        };
        self.parse_source_headers_for_url(source, analyze_url.url(), base)
    }

    /// 根据 AnalyzeUrl 解析结果发起 HTTP 请求，返回响应体文本
    ///
    /// `pub`：宿主侧诊断（ffi 实网 diag 测试）经此包装直发请求；搜索主路径
    /// 用 [`Self::fetch_page`]。书源上下文/正文规则脚本穿透参数传 `None`
    /// （诊断路径无书源与正文规则；需要 P3-3 bodyJs 书源上下文或 P2-1 脚本
    /// 穿透的业务路径直接调 [`Self::fetch_page`]）。
    pub async fn fetch_url(
        &self,
        analyze_url: &AnalyzeUrl,
        source_headers: Option<&HashMap<String, String>>,
    ) -> LegadoResult<String> {
        Ok(self
            .fetch_page(analyze_url, source_headers, None, None, None, None)
            .await?
            .body)
    }

    /// 对齐 Kotlin `AnalyzeUrl.getStrResponseAwait`：正文 + 重定向后最终 URL（`StrResponse.url`）
    ///
    /// `source`：书源上下文（P3-3——仅非 webView 分支 bodyJs 消费：jsLib/setup
    /// 注入使 `source`/`infoMap`/jsLib 函数可见）；`rule_web_js` /
    /// `rule_source_regex`：P2-1 正文规则脚本穿透（仅 webView 分支消费，见
    /// [`webview_fetch_with_rules`]；非 webView 分支上游本就忽略这两条规则，
    /// 不消费）。
    ///
    /// `book_meta`：本书的书籍元信息（审查修正 2026-12-27——bodyJs `book`
    /// 变量专用，经 [`body_js_book_binding`] 构造绑定表达式；由调用点按
    /// 「详情/目录按 bookUrl 查、正文按（书源, 章节）复合键查、搜索/发现
    /// 传空」的口径显式传入，见 [`body_js_context`]。无法确认属于当前书时
    /// 传 `None` → `book` 不注入，绝不注入别的书的信息）。
    async fn fetch_page(
        &self,
        analyze_url: &AnalyzeUrl,
        source_headers: Option<&HashMap<String, String>>,
        source: Option<&BookSource>,
        rule_web_js: Option<&str>,
        rule_source_regex: Option<&str>,
        book_meta: Option<&BookMeta>,
    ) -> LegadoResult<FetchedPage> {
        let url = analyze_url.url();
        if url.is_empty() {
            return Err(LegadoError::Internal("AnalyzeUrl 解析后 URL 为空".into()));
        }

        // 合并请求头：书源全局 header + AnalyzeUrl 解析出的 header
        let mut headers = source_headers.cloned().unwrap_or_default();
        headers.extend(analyze_url.headers().clone());
        // 批2a：提取代理配置（URL 选项 `proxy` 优先、其次源 header 的 `proxy`
        // 键）并剔除 `proxy` 伪头——它不是 HTTP 头（上游 `AnalyzeUrl.kt:142-146`
        // 提取后即从 headerMap 删除），不得随请求外泄代理凭据。
        let proxy = take_proxy_option(analyze_url, &mut headers);
        strip_proxy_header(&mut headers);
        // WebView 路径请求头快照：仅显式请求头（源 header + urlOption header，
        // 已剔除 proxy），不含下方 merge_js_cookies 合并的属域 JS cookie——
        // cookie 走 `WebViewRequest.cookie` 经 CookieManager 预填，避免重复。
        let webview_headers = headers.clone();

        // JS `java.setCookie` 写入的 cookie：按请求 URL 属域取（`cookies_for_url`
        // 内部归一为 `getSubDomain(url)` 等价域名键，单一真源
        // `legado_net::cookie_store::cookie_domain_key`；不相关域名的 cookie
        // 绝不携带，P2-19 不变式保留），并**按键合并**进已有 Cookie 头
        //（已有同名键胜、非冲突键追加；键查找大小写不敏感）——对齐上游
        // `AnalyzeUrl.setCookie` → `CookieManager.mergeCookies` 语义。
        legado_js::host_api::cookie_store::merge_js_cookies(&mut headers, url);

        let headers_opt = if headers.is_empty() {
            None
        } else {
            Some(headers)
        };

        // data: URI 优先：不发起网络请求，直接解码内容（书山 bookUrl =
        // `data:detailsUrl;base64,<base64 JSON>,{"type":"susan"}` 形态）。
        // 对齐原版：data URI 请求返回其 base64 解码字节；type 非空时再 hex 编码
        //（书山 ruleBookInfo.init 用 java.hexDecodeToString(result) 还原 JSON）。
        if analyze_url.is_data_uri() {
            if let Some(bytes) = analyze_url.get_byte_array_if_data_uri() {
                let body = if analyze_url.response_type().is_some() {
                    hex_encode(&bytes)
                } else {
                    String::from_utf8_lossy(&bytes).to_string()
                };
                return Ok(FetchedPage {
                    body,
                    final_url: url.to_string(),
                });
            }
            return Err(LegadoError::Internal("data: URI 内容解码失败".into()));
        }

        // G12: response_type（如 "hex"）→ 原始字节 hex 编码返回（对齐原版
        // AnalyzeUrl.getStrResponse 的 type!=null 分支：HexUtil.encodeHexStr(getByteArrayAwait)）
        if analyze_url.response_type().is_some() {
            // P2-19 批3：urlOption followRedirects / retry 经唯一汇聚点发送。
            // **行为登记（审查 P2-1）**：改前本分支无条件 `get_raw`（hex+POST
            // 书源也发 GET）；上游 `type != null` → `getByteArrayAwait` →
            // `getResponseAwait` 的 `when (method)` 按 method 派发
            //（AnalyzeUrl.kt:443 与 577-597），故 hex+POST 现按 POST 发送
            // ——对齐上游的既有行为变化，非回归；端到端用例见
            // `test_fetch_page_hex_post_dispatches_post`。
            // 批2a：`type != null` 对齐上游 AnalyzeUrl.kt:433-434 **不走 WebView**
            // （本分支位于 webView 分支之前），但 proxy/dnsIp 照常生效。
            let raw = send_http_raw_with_client(
                &self.deps.client,
                analyze_url,
                headers_opt.clone(),
                proxy.as_deref(),
            )
            .await?;
            if !raw.is_success() {
                return Err(LegadoError::Network(format!(
                    "HTTP {} for {}",
                    raw.status, url
                )));
            }
            check_redirect_log(url, &raw.url);
            let final_url = if raw.url.is_empty() {
                url.to_string()
            } else {
                raw.url.clone()
            };
            return Ok(FetchedPage {
                body: hex_encode(&raw.body),
                final_url,
            });
        }

        // 批2a：URL 选项 `webView=true` → 走既有 WebView 回流通道（方案 B）。
        // 结果已是解码后 Unicode 字符串，跳过 decode_web_response（防二次解码
        // 乱码）；失败/不可用返回明确错误，不静默回退普通 HTTP。
        if analyze_url.use_web_view() {
            let fetched = webview_fetch_with_rules(
                analyze_url,
                &webview_headers,
                headers_opt,
                &self.deps.client,
                proxy.as_deref(),
                legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT,
                rule_web_js,
                rule_source_regex,
            )
            .await?;
            // 对齐上游 checkRedirect 日志语义（is_redirect 来自 WebView 元信息）
            if fetched.is_redirect || fetched.final_url != url {
                check_redirect_log(url, &fetched.final_url);
            }
            return Ok(FetchedPage {
                body: fetched.body,
                final_url: fetched.final_url,
            });
        }

        // 原始字节响应：对齐原版 ResponseBody.text()，避免目录/正文 HTML 的
        // meta charset=gbk 在 reqwest UTF-8 默认解码后不可逆乱码（七步阁等）。
        // P2-19 批3：urlOption followRedirects=false / retry 由汇聚点统一消费
        //（不跟随客户端 + 非 2xx/3xx 即时重发）。批2a：proxy / dnsIp 经
        // send_http_raw_with_client 消费。
        let response = send_http_raw_with_client(
            &self.deps.client,
            analyze_url,
            headers_opt,
            proxy.as_deref(),
        )
        .await?;

        if !response.is_success() {
            return Err(LegadoError::Network(format!(
                "HTTP {} for {}",
                response.status, url
            )));
        }
        // 对齐 Kotlin WebBook.checkRedirect（Debug.log 可观测性）
        check_redirect_log(url, &response.url);
        let final_url = if response.url.is_empty() {
            url.to_string()
        } else {
            response.url.clone()
        };

        let body = decode_web_response(&response.body, &response.headers, analyze_url.charset());
        // 批2a：bodyJs 仅非 webView 分支执行（响应解码后替换正文）
        // P3-3：书源上下文可用时注入 jsLib/setup（source/infoMap/jsLib 函数可见）
        // 审查修正（2026-12-27）：book 绑定用调用点显式传入的 book_meta
        let body_js_ctx = self.body_js_context(analyze_url, source, book_meta);
        let body = apply_body_js_option_with(body, analyze_url, body_js_ctx)?;
        Ok(FetchedPage { body, final_url })
    }

    /// 直接 GET 一个 URL（用于章节内容等简单场景）
    ///
    /// `use_page_cache`：详情→目录同页复用时读/写短时缓存（对标 infoHtml/tocHtml）。
    /// `source`：书源上下文（P3-3 bodyJs 变量对齐，透传 [`Self::fetch_simple_cached`]）。
    /// `book_meta`：本书的书籍元信息（bodyJs `book` 变量，透传
    /// [`Self::fetch_simple_cached`]，口径见 [`Self::fetch_page`]）。
    async fn fetch_simple(
        &self,
        url: &str,
        source_headers: Option<&HashMap<String, String>>,
        source: Option<&BookSource>,
        book_meta: Option<&BookMeta>,
    ) -> LegadoResult<String> {
        self.fetch_simple_cached(url, source_headers, false, source, book_meta)
            .await
    }

    /// 分页/副内容请求（正文 `nextContentUrl` 链、`subContent` 二次请求）
    ///
    /// [批39 审查 P2-1] 改前是**裸 URL 直发** `client.get_raw`：不经
    /// `analyze_request::send_raw`，因此
    /// - `$timeout` 不生效（慢速分页页仍被客户端默认 60s 掐断）；
    /// - `,{json}` 请求选项（method/headers/charset/retry/followRedirects）
    ///   被当成 URL 的一部分直接发出 → 分页请求 404/401；
    /// - urlOption charset 不参与解码。
    ///
    /// 现按上游 `BookContent.kt:86,113`（每个分页页新建 `AnalyzeUrl`）语义，
    /// 经 `AnalyzeUrl::parse(url, vars, 0)`（page=0 = 上游 `page = null`，
    /// 不做页码替换）+ `send_raw` 发送，选项随 URL 生效。
    async fn fetch_simple_cached(
        &self,
        url: &str,
        source_headers: Option<&HashMap<String, String>>,
        use_page_cache: bool,
        source: Option<&BookSource>,
        book_meta: Option<&BookMeta>,
    ) -> LegadoResult<String> {
        // data: URI（书山 bookUrl 形态）优先处理、不读缓存（缓存可能是修复前
        // 写入的旧 body，非 hex → hexDecodeToString 失败 → [ERROR]）
        if let Some(result) = fetch_data_uri_content(url) {
            return result;
        }
        if use_page_cache {
            if let Some(cached) = cache_get_page_body(url) {
                eprintln!("[web_book] page body cache hit: {url}");
                return Ok(cached);
            }
        }
        // 分页 URL 可能带「url,{json}」请求选项：必须经 AnalyzeUrl 解析，
        // 直接 GET 会把 ,{json} 拼进请求（上游每页新建 AnalyzeUrl）。
        let analyze_url = AnalyzeUrl::parse(url, &HashMap::new(), 0)
            .map_err(|e| LegadoError::Internal(format!("分页 URL 解析失败: {e}")))?;
        let request_url = analyze_url.url();
        // 与 fetch_page 一致：源 header + urlOption header 合并后按键合并
        // 请求 URL 属域的 JS cookie（改前缺口：本路径漏注入 → 正文 nextUrl
        // 分页 / subContent / 目录 nextTocUrl 分页等请求丢失 JS cookie）
        let mut headers = source_headers.cloned().unwrap_or_default();
        headers.extend(analyze_url.headers().clone());
        // 批2a：提取 proxy 配置（URL 选项优先、其次源 header）并剔除伪头
        let proxy = take_proxy_option(&analyze_url, &mut headers);
        strip_proxy_header(&mut headers);
        let webview_headers = headers.clone();
        legado_js::host_api::cookie_store::merge_js_cookies(&mut headers, request_url);
        let headers_opt = if headers.is_empty() {
            None
        } else {
            Some(headers)
        };
        // 批2a：URL 选项 webView=true → WebView 回流通道（结果已解码，跳过
        // decode_web_response；失败明确报错，不静默回退普通 HTTP）。
        // P2-1：分页/副内容路径无正文规则脚本可穿透（上游 BookContent 分页
        // AnalyzeUrl 仅带 source+ruleData）→ 走无穿透包装 `webview_fetch`。
        let body = if analyze_url.use_web_view() {
            webview_fetch(
                &analyze_url,
                &webview_headers,
                headers_opt,
                &self.deps.client,
                proxy.as_deref(),
                legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT,
            )
            .await?
            .body
        } else {
            // 简单 GET 同样必须保留字节至 charset 检测结束：正文/目录 URL 通常
            // 没有显式 UrlOption.charset，只能依赖响应头或 HTML meta。
            // `send_raw` 统一消费 `$timeout` / `retry` / `followRedirects` /
            // method（POST 分页）与 data: URI 短路；批2a 经
            // send_http_raw_with_client 消费 proxy / dnsIp。
            let response = send_http_raw_with_client(
                &self.deps.client,
                &analyze_url,
                headers_opt,
                proxy.as_deref(),
            )
            .await?;
            if !response.is_success() {
                return Err(LegadoError::Network(format!(
                    "HTTP {} for {}",
                    response.status, request_url
                )));
            }
            check_redirect_log(request_url, &response.url);
            let body =
                decode_web_response(&response.body, &response.headers, analyze_url.charset());
            // 批2a：bodyJs 仅非 webView 分支执行
            // P3-3：分页/副内容页 bodyJs 同样注入书源上下文（对齐上游
            // BookContent 分页 AnalyzeUrl 以 source+ruleData 构建 → evalJS
            // 书源共享作用域可见 source/infoMap/jsLib）
            // 审查修正（2026-12-27）：book 绑定用调用点显式传入的 book_meta
            let body_js_ctx = self.body_js_context(&analyze_url, source, book_meta);
            apply_body_js_option_with(body, &analyze_url, body_js_ctx)?
        };
        if use_page_cache {
            cache_put_page_body(url, &body);
        }
        Ok(body)
    }

    /// 目录（nextTocUrl）分页页抓取：三态返回，对齐上游 body-null 判停语义
    ///
    /// - `Ok(Some(body))`：2xx（经页面缓存 + JS cookie 合并，同
    ///   [`fetch_simple_cached`]）；
    /// - `Ok(None)`：传输成功但 HTTP 非 2xx —— 上游 `res.body?.let` 的
    ///   body-null 语义 = 截断保留前缀并判停，**不是**整刷失败（改前
    ///   `fetch_simple_cached(...)?` 把 4xx/5xx 当硬失败 → 单页 500 丢全目录）；
    /// - `Err`：I/O 级传输错误（超时/DNS/连接失败），对齐上游异常 → 整刷失败。
    ///
    /// [批39 审查 P2-1] 同 [`fetch_simple_cached`]：改前裸 URL 直发，
    /// 慢速目录分页页不吃 `$timeout`、`,{json}` 选项丢失。现按上游
    /// `BookChapterList.kt:74,104`（每个分页页新建 `AnalyzeUrl`）经
    /// `AnalyzeUrl::parse` + `send_raw` 发送。
    async fn fetch_toc_page_optional(
        &self,
        url: &str,
        source_headers: Option<&HashMap<String, String>>,
        source: Option<&BookSource>,
        book_meta: Option<&BookMeta>,
    ) -> LegadoResult<Option<String>> {
        // data: URI（书山 bookUrl 形态）优先处理、不读缓存（同 fetch_simple_cached）
        if let Some(result) = fetch_data_uri_content(url) {
            return result.map(Some);
        }
        if let Some(cached) = cache_get_page_body(url) {
            eprintln!("[web_book] toc page cache hit: {url}");
            return Ok(Some(cached));
        }
        let analyze_url = AnalyzeUrl::parse(url, &HashMap::new(), 0)
            .map_err(|e| LegadoError::Internal(format!("目录分页 URL 解析失败: {e}")))?;
        let request_url = analyze_url.url();
        let mut headers = source_headers.cloned().unwrap_or_default();
        headers.extend(analyze_url.headers().clone());
        // 批2a：提取 proxy 配置并剔除 `proxy` 伪头（目录分页同样不得外泄）
        let proxy = take_proxy_option(&analyze_url, &mut headers);
        strip_proxy_header(&mut headers);
        let webview_headers = headers.clone();
        legado_js::host_api::cookie_store::merge_js_cookies(&mut headers, request_url);
        let headers_opt = if headers.is_empty() {
            None
        } else {
            Some(headers)
        };
        // 批2a：URL 选项 webView=true → WebView 回流通道（失败 Err → 整刷失败，
        // 对齐上游异常语义；不静默回退普通 HTTP）。
        // P2-1：目录分页路径无正文规则脚本可穿透（同 fetch_simple_cached）→
        // 走无穿透包装 `webview_fetch`。
        let body = if analyze_url.use_web_view() {
            webview_fetch(
                &analyze_url,
                &webview_headers,
                headers_opt,
                &self.deps.client,
                proxy.as_deref(),
                legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT,
            )
            .await?
            .body
        } else {
            let response = send_http_raw_with_client(
                &self.deps.client,
                &analyze_url,
                headers_opt,
                proxy.as_deref(),
            )
            .await?;
            if !response.is_success() {
                eprintln!(
                    "[web_book] toc page HTTP {} for {request_url} → 截断判停（对齐上游 body-null 保留前缀）",
                    response.status
                );
                return Ok(None);
            }
            check_redirect_log(request_url, &response.url);
            let body =
                decode_web_response(&response.body, &response.headers, analyze_url.charset());
            // 批2a：bodyJs 仅非 webView 分支执行
            // P3-3：目录分页页 bodyJs 同样注入书源上下文（对齐上游
            // BookChapterList 分页 AnalyzeUrl 以 source+ruleData 构建）
            // 审查修正（2026-12-27）：book 绑定用调用点显式传入的 book_meta
            let body_js_ctx = self.body_js_context(&analyze_url, source, book_meta);
            apply_body_js_option_with(body, &analyze_url, body_js_ctx)?
        };
        cache_put_page_body(url, &body);
        Ok(Some(body))
    }

    /// loginCheckJs 上下文 setup（仅在配置了非空 checkJs 时生成）
    ///
    /// [P2-8] `execute_login_check` 需要书源 setup 绑定，但绝大多数源没有
    /// loginCheckJs；若在每个搜索/详情/目录/正文请求上无条件生成，会平白
    /// 增加宿主 DB 查询（infoMap/登录缓存）。此处按 checkJs 存在性短路。
    fn login_check_setup_script(&self, source: &BookSource) -> Option<String> {
        if source
            .login_check_js
            .as_deref()
            .is_some_and(|js| !js.trim().is_empty())
        {
            self.deps.setup_script_for(source)
        } else {
            None
        }
    }

    /// bodyJs 执行上下文（P3-3：对齐上游 evalJS 的书源共享作用域）
    ///
    /// 仅在「`bodyJs` 已配置 **且** 书源上下文可用」时构造——多数书源没有
    /// URL 选项级 `bodyJs`，逐请求无条件生成 setup/sanitize 会平白增加宿主
    /// DB 查询（同 [`Self::login_check_setup_script`] 的短路理由）。书源上下文
    /// `None`（诊断/最小宿主/测试）或 bodyJs 未配置时返回 `None` →
    /// [`apply_body_js_option_with`] 回落缺省执行器口径（tag `body_js`、无注入）。
    ///
    /// 键口径与规则/loginCheck 执行器一致（`book_source_url` 作引擎缓存 tag +
    /// 宿主 API 书源绑定）；jsLib 经 [`sanitize_js_lib_for_quickjs`] 去 Rhino
    /// 特有行（与 `execute_login_check` / 规则构造器同口径）。
    ///
    /// [审查修正 2026-12-27] `book_meta`：**本书**的书籍元信息，由本方法
    /// 不再读取进程级流程 scope（全局状态可能滞后/被并发书籍流程切换，
    /// 见 [`body_js_book_binding`] 注释），改由各请求调用点显式传入：
    /// - 书籍详情/目录请求（含目录分页）：按本书 bookUrl/主键经
    ///   [`lookup_book_meta_by_book_url`] 查找后传入；
    /// - 正文请求（含分页/副内容）：按（书源 URL, 章节 URL）复合键经
    ///   [`lookup_book_meta_for_chapter`] 查找后传入；
    /// - 搜索/发现请求：传 `None`；
    /// - 无法确认属于当前书（缓存未命中等）：传 `None` → `book` 不注入。
    fn body_js_context(
        &self,
        analyze_url: &AnalyzeUrl,
        source: Option<&BookSource>,
        book_meta: Option<&BookMeta>,
    ) -> Option<BodyJsContext> {
        let source = source?;
        if analyze_url
            .body_js()
            .map(str::trim)
            .unwrap_or("")
            .is_empty()
        {
            return None;
        }
        Some(BodyJsContext {
            source_tag: source.book_source_url.clone(),
            js_lib: source.js_lib.as_deref().map(sanitize_js_lib_for_quickjs),
            setup_script: self.deps.setup_script_for(source),
            // 步骤 5 第二轮：book 变量（上游详情/目录/正文/分页请求
            // ruleData=book；搜索/发现/无法确认书籍信息 → None 不注入）
            book: body_js_book_binding(source, book_meta),
            speak_text: None,
            speak_speed: None,
        })
    }

    /// 执行 loginCheckJs 登录检测（规则路径增强）
    ///
    /// 对齐原版 Kotlin WebBook.kt:74-99 双路径语义（searchBookAwait，
    /// P3-6 A 分叉点2，替代旧谓词字符串判定 + JsFailed 无条件降级放行）：
    /// - 检测结果是**可被后续解析采用的响应对象**（原版 StrResponse：
    ///   code/body/url）——JS 可修改响应（自动登录等场景），调用方以
    ///   返回值解析（原版 `checkRedirect(bookSource, res)` +
    ///   `analyzeBookList(baseUrl = res.url, body = res.body)`）；
    /// - 首检完成值无法解析为响应对象/执行失败（等价原版
    ///   `as StrResponse` ClassCastException）→ 构造 errResponse
    ///   （code 500，body=首次失败原因，对齐 getErrStrResponse 的
    ///   body=stackTraceStr）二次 eval（WebBook.kt:84-99 verbatim）：
    ///   - 二次 code == 500 → 整源失败（`throw throwable` 语义，
    ///     对齐原版 LoginSourceException 文案）；
    ///   - 二次 code != 500 → 放行并**采用二次结果**（WebBook.kt:88
    ///     块值 = 二次返回值 res）；
    ///   - 二次 cast 失败/抛错 → `catch (_: Throwable) { throw
    ///     throwable }` = 重抛原始 throwable = 整源失败；
    /// - 无 loginCheckJs 配置 → 直通原始响应（WebBook.kt:77 else 分支）；
    /// - 非 quickjs 构建：JS 无法执行 → 静默直通原始响应（v7a 无 JS
    ///   降级决策不变，js_executor.rs `execute_login_check_response`
    ///   非 quickjs 变体）。
    ///
    /// 返回值 = 解析应采用的响应（JS 修改值或原始值）；Err 上抛
    /// `LoginRequired` 由搜索链路按源静默吞吐（原版错误吞吐：单源
    /// 失败不中断其他源）。
    ///
    /// [P2-4 批29 审查] 错误分类：只有「checkJs 自身判定未登录」
    ///（首检 cast/JS 失败 + 二次 code 500 或二次仍失败）才返回
    /// `LoginRequired`；**jsLib 加载/求值失败**（checkJs 执行前的前置
    /// 加载阶段）映射 `LegadoError::JsEngine` 并保留根因——否则坏 jsLib
    /// 被误报「书源需要登录，请先登录」，搜索路径按源吞掉后用户只看到
    /// 源消失。二次 eval 仍保留（上游 evalJS 双路径；URL 映射 jsLib 的
    /// 瞬时拉取失败可能重试恢复），仅错误分类按 jsLib 失败优先。
    ///
    /// [P2-8 引擎链审查 2026-11-13] `setup_script` 为书源上下文绑定
    /// （`legado_fetcher::source_setup::book_source_js_setup_script` 生成：
    /// `source`/`cookie`/`cache`/`java`/`baseUrl`）。上游 `analyzeUrl.evalJS`
    /// 会把该绑定与书源 jsLib 一起挂进 checkJs 作用域；旧实现缺失，
    /// loginCheckJs 引用 `source.getVariable()` 或 jsLib 函数即抛错。
    /// 宿主数据（infoMap/登录缓存）由调用方按其既有入口生成后传入。
    pub fn execute_login_check(
        source: &BookSource,
        response_body: &str,
        response_url: &str,
        response_code: u16,
        setup_script: Option<&str>,
    ) -> LegadoResult<legado_js::login_check::LoginCheckResponse> {
        let login_check_js = match &source.login_check_js {
            Some(js) if !js.trim().is_empty() => js,
            // [WebBook.kt:77] checkJs 为空 → 原始响应直通
            _ => {
                return Ok(legado_js::login_check::LoginCheckResponse {
                    code: response_code,
                    body: response_body.to_string(),
                    url: response_url.to_string(),
                })
            }
        };

        // 与规则执行器同构：jsLib 先 sanitize（去 Rhino 特有行），URL 映射
        // 形态由执行器 fresh 路径的 jslib_loader 解析
        let js_lib = source.js_lib.as_deref().map(sanitize_js_lib_for_quickjs);

        // 首检（成功响应）：完成值按 StrResponse 对象解析
        let first = legado_js::login_check::execute_login_check_response_with_context(
            login_check_js,
            response_body,
            response_url,
            response_code,
            &source.book_source_url,
            js_lib.as_deref(),
            setup_script,
        );
        if let Ok(resp) = first {
            return Ok(resp);
        }
        let first_err = first.unwrap_err();
        // [P2-4 批29 审查] 首检失败的 jsLib 归因只算一次：jsLib 坏掉时
        // 二次 errResponse 必然同样失败，最终错误须保留该归因（不得被
        // 二次结果的 500/失败覆盖成 LoginRequired）。
        let first_js_lib_failure = first_err.js_lib_reason().map(str::to_string);

        // [WebBook.kt:84-87] 错误路径：构造 errResponse（code 500，
        // body = 首次失败原因，对齐 getErrStrResponse 的 body=stackTraceStr）
        let err_body = format!("HTTP/1.1 500 Internal Server Error\n\n{}", first_err);
        match legado_js::login_check::execute_login_check_response_with_context(
            login_check_js,
            &err_body,
            response_url,
            500,
            &source.book_source_url,
            js_lib.as_deref(),
            setup_script,
        ) {
            // [WebBook.kt:88-90] 二次 it.code() == 500 → throw throwable
            //（重抛原始 throwable = 整源失败）
            Ok(second) if second.code == 500 => {
                eprintln!(
                    "[web_book] loginCheckJs errResponse 二次 eval 仍 code 500（整源失败）: src={}",
                    source.book_source_url
                );
                // [P2-4] 原始 throwable 是 jsLib 失败 → JS 引擎错误，
                // 不是「未登录」（二次 500 只是把首次失败原因回显）
                if let Some(reason) = first_js_lib_failure {
                    eprintln!(
                        "[web_book] loginCheckJs 前置 jsLib 不可用（归类 JsEngine，非登录问题）: {reason}"
                    );
                    return Err(LegadoError::JsEngine(reason));
                }
                Err(LegadoError::LoginRequired(
                    "书源需要登录，请先在书源菜单中登录后重试".into(),
                ))
            }
            // [WebBook.kt:88] 块值 = 二次返回值 res：放行并采用二次结果
            //（首检的 jsLib 瞬时失败在二次重试中恢复时同样走到这里）
            Ok(second) => Ok(second),
            // [WebBook.kt:91-94] catch (_: Throwable) { throw throwable }
            // = 重抛原始 throwable = 整源失败
            Err(second_err) => {
                eprintln!(
                    "[web_book] loginCheckJs errResponse 二次 eval 失败（整源失败）: {second_err} src={}",
                    source.book_source_url
                );
                // [P2-4] 任一阶段 jsLib 不可用 → JS 引擎错误（优先二次
                // 的最新原因，其次首检原因），不得归因为「未登录」
                if let Some(reason) = second_err.js_lib_reason() {
                    eprintln!(
                        "[web_book] loginCheckJs 前置 jsLib 不可用（归类 JsEngine，非登录问题）: {reason}"
                    );
                    return Err(LegadoError::JsEngine(reason.to_string()));
                }
                if let Some(reason) = first_js_lib_failure {
                    eprintln!(
                        "[web_book] loginCheckJs 前置 jsLib 不可用（归类 JsEngine，非登录问题）: {reason}"
                    );
                    return Err(LegadoError::JsEngine(reason));
                }
                Err(LegadoError::LoginRequired(
                    "书源需要登录，请先在书源菜单中登录后重试".into(),
                ))
            }
        }
    }

    /// 从详情页响应体解析书籍详情（可复用辅助方法）
    ///
    /// 同时服务于：
    /// - 详情路径 `get_book_info`
    /// - 搜索详情页直连 / 空列表回退（B1.1）
    ///
    /// 对标 Kotlin `BookInfo.analyzeBookInfo`：
    /// - **canReName 双条件门控**：仅当规则 `canReName` 非空且入参 `can_re_name` 为 true 时，
    ///   才允许以解析结果覆盖已有书名/作者（`mCanReName = canReName && !infoRule.canReName.isNullOrBlank()`）；
    ///   否则仅在原值为空时填充。
    /// - **coverUrl 绝对化**：基于 `redirect_url` 转绝对 URL。
    /// - **tocUrl**：绝对化，空时回退 `book_url`。
    /// - **kind / wordCount** 字段提取。
    #[allow(clippy::too_many_arguments)] // 字段解析参数集与 Kotlin analyzeBookInfo 对齐，暂不拆结构体
    pub fn parse_book_info_from_body(
        &self,
        source: &BookSource,
        body: String,
        book_url: &str,
        redirect_url: &str,
        can_re_name: bool,
        existing_name: &str,
        existing_author: &str,
    ) -> LegadoResult<WebBookInfo> {
        let info_rule = source.rule_book_info.as_ref();
        // 书山等聚合源 init 规则依赖 jsLib（getServerHost）与书源上下文 setup
        // （java.ajax 需携带 header 规则注入的 X-Novel-Token）；jsLib 须 sanitize
        //（去 Rhino Packages 行），否则 init 失败 → tocUrl 规则 result 缺
        // source/book_url → /catalog 请求「无效书源」。— 书山目录修复
        let js_lib_sanitized = source.js_lib.as_deref().map(sanitize_js_lib_for_quickjs);
        let mut analyzer = construct_analyzer_with_source_context(
            body,
            book_url.to_string(),
            &source.book_source_url,
            js_lib_sanitized.as_deref(),
            self.deps.setup_script_for(source),
        );
        // P2-9 ②：book 绑定扩面（详情阶段）：meta 命中 → IIFE（getVariable/
        // putVariable 等依赖，见 detail_book_binding 注释）；未命中 → 既有
        // `{"name": existing_name}` 字面量（webbook_info 入参为 ""，换源
        // 路径带既有书名），执行路径与原 HEAD 一致
        // P2-11 ①：type 初值 = 书源 BookType 位标志（TEXT=8 等），不再硬编码 0
        analyzer = analyzer.with_js_binding(
            "book",
            &detail_book_binding(
                book_url,
                existing_name,
                book_type_of_source(source.book_source_type),
            ),
        );

        // 详情页 init（对齐原版 BookInfo.analyzeBookInfo：执行 init 规则后
        // setContent(getElement(init)) —— init 结果作为后续字段规则的新 content。
        // 书山聚合 init 把 data:URI 的 hex detail JSON 转成 /details 响应（含
        // source/book_url/title），tocUrl 规则依赖该 result；仅执行不更新
        // content 会导致 tocUrl 产出 {"tab":"novel"} 空 catalog。— 书山目录修复
        if let Some(init_rule) = info_rule.and_then(|r| r.init.as_deref()) {
            let init_rule = init_rule.trim();
            if !init_rule.is_empty() {
                if let Ok(init_result) = analyzer.get_string(init_rule) {
                    if !init_result.is_empty() {
                        // 对象语义注入：tocUrl 等后续规则访问 result.source 等
                        // 字段需要 JSON 对象（对齐原版 getElements(init) Map）
                        analyzer.set_element_content(init_result);
                    }
                }
            }
        }

        // P2-9 ①：src = 最终 content（原始 body 或 init 结果 setContent 后的
        // 新 content）；多步链子步里单参 java.* 重解析该 content（见
        // bind_orig_src 注释，对齐上游 this.content 不被链更新）
        let final_content = analyzer.content().to_string();
        analyzer = bind_orig_src(analyzer, &final_content);

        // B2.1 canReName 双条件门控
        let rule_can_re_name = info_rule
            .and_then(|r| r.can_re_name.as_deref())
            .is_some_and(|v| !v.trim().is_empty());
        let m_can_re_name = can_re_name && rule_can_re_name;

        // 书名：对标 Kotlin `if (it.isNotEmpty() && (mCanReName || book.name.isEmpty()))`
        let parsed_name = info_rule
            .and_then(|r| r.name.as_deref())
            .map(|rule| analyzer.get_string(rule).unwrap_or_default())
            .unwrap_or_default();
        let name = if !parsed_name.is_empty() && (m_can_re_name || existing_name.is_empty()) {
            parsed_name
        } else {
            existing_name.to_string()
        };

        // 作者：与书名同门控
        let parsed_author = info_rule
            .and_then(|r| r.author.as_deref())
            .map(|rule| analyzer.get_string(rule).unwrap_or_default())
            .unwrap_or_default();
        let author = if !parsed_author.is_empty() && (m_can_re_name || existing_author.is_empty()) {
            parsed_author
        } else {
            existing_author.to_string()
        };

        // 分类：kind 原始字符串 + 拆分后的 categories
        let kind_raw = info_rule
            .and_then(|r| r.kind.as_deref())
            .map(|rule| analyzer.get_string(rule).unwrap_or_default())
            .unwrap_or_default();
        let (kind, categories) = if kind_raw.is_empty() {
            (None, Vec::new())
        } else {
            let cats = kind_raw
                .split([',', '，', ' '])
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .collect();
            (Some(kind_raw), cats)
        };

        // B2 字数
        let word_count = info_rule
            .and_then(|r| r.word_count.as_deref())
            .and_then(|rule| optional_field(&analyzer, rule));

        let intro = info_rule
            .and_then(|r| r.intro.as_deref())
            .and_then(|rule| optional_field(&analyzer, rule));

        // 封面：基于 redirect_url 绝对化（对标 Kotlin NetworkUtils.getAbsoluteURL(redirectUrl, it)）
        let cover_url = info_rule
            .and_then(|r| r.cover_url.as_deref())
            .map(|rule| {
                let v = analyzer.get_string(rule).unwrap_or_default();
                if v.is_empty() {
                    None
                } else {
                    Some(AnalyzeUrl::get_absolute_url(redirect_url, &v))
                }
            })
            .unwrap_or(None);

        let last_chapter = info_rule
            .and_then(|r| r.last_chapter.as_deref())
            .and_then(|rule| optional_field(&analyzer, rule));

        // 目录页 URL：绝对化 + 空时回退 book_url（对标 Kotlin `if (book.tocUrl.isEmpty()) book.tocUrl = baseUrl`）
        // P1-3：文件类书源（type=3）**不解析 tocUrl**，改解析 downloadUrls
        // （对标原版 BookInfo.kt:160-176 isWebFile 分支；规则值空 → 抛
        // 「下载链接为空」）。isUrl=true 语义经 get_strings_ex(rule, true)
        // 复用既有工具（相对转绝对 + 去重保序，基准 = redirect_url）
        let is_web_file = source.book_source_type == legado_core::models::book_source_type::FILE;
        let download_urls = if is_web_file {
            let raw_list = info_rule
                .and_then(|r| r.download_urls.as_deref())
                .map(|rule| analyzer.get_strings_ex(rule, true).unwrap_or_default())
                .unwrap_or_default();
            if raw_list.is_empty() {
                return Err(LegadoError::Parser("下载链接为空".into()));
            }
            Some(raw_list)
        } else {
            None
        };
        let toc_url = if is_web_file {
            // 文件类书源无目录页：tocUrl 回退 bookUrl（对齐原版 isWebFile
            // 分支不写 tocUrl → Book.tocUrl 缺省仍为 baseUrl）
            book_url.to_string()
        } else {
            let raw_toc = info_rule
                .and_then(|r| r.toc_url.as_deref())
                .map(|rule| analyzer.get_string(rule).unwrap_or_default())
                .unwrap_or_default();
            if raw_toc.is_empty() {
                book_url.to_string()
            } else {
                AnalyzeUrl::get_absolute_url(book_url, &raw_toc)
            }
        };

        // [P2-15 ②] JS 写路径 overlay 读回（variable + type 覆盖值同键域）：
        // overlay 键 = meta.bookUrl（IIFE 以 meta.bookUrl 为写入键），meta
        // 未命中回退入参 book_url（零成本降级，同 P2-11 ① 既有语义）。
        // 读回点必须晚于全部规则求值（`book.type=N` setter 在求值期经
        // `__lgBookSetType` 桥写入 variable_store），此处构造点满足时序。
        let overlay_key = lookup_book_meta_by_book_url(book_url)
            .map(|m| m.book_url)
            .filter(|u| !u.trim().is_empty())
            .unwrap_or_else(|| book_url.to_string());
        let (overlay, type_override, _) = book_write_overlays(&overlay_key);

        Ok(WebBookInfo {
            name,
            author,
            cover_url,
            intro,
            categories,
            last_chapter,
            book_url: book_url.to_string(),
            toc_url,
            word_count,
            kind,
            // [T3 | AnalyzeRule.putVariable] bookInfo 规则求值期间 @put/JS
            // putVariable 级联导出（与目录解析 web_book.rs 同一手法），随
            // WebBookInfo 返回供换源合并进 book.variable
            // P2-11 ①：再合并本进程内 JS `book.putVariable` 写路径 overlay
            // （variable_store 裸键，IIFE 以 meta.bookUrl 为写入键；meta 未
            // 命中时 IIFE 不存在 → 无 overlay，按入参 book_url 读零成本降级）。
            // 合并后详情期 putVariable 值随既有「换源合并进 book.variable」
            // DB 持久路径存活进程重启（零 Dart 改动）；进程内同书后续流程
            // 不经此值——直接读 variable_store（见 book_write_overlays）
            variable: merge_book_variable_json(
                analyzer.export_variables_json().as_deref(),
                &overlay,
            ),
            // [P2-15 ② | type 回流 2026-09-18] JS `book.type=N` 写路径
            // 覆盖值（`bookType::{overlay_key}` 裸键，IIFE setter 于规则
            // 求值期写入——构造点在本行之前，值已落 store）优先；缺失/
            // 解析失败回落书源 `bookSourceType` 换算（与上方 book 绑定
            // 初值调用点 `book_type_of_source` 同一取值，保持 JS 可见值
            // 与回流值一致）。经 WebBookInfo JSON `type` 键出 FFI →
            // Dart `mergeWebInfo` 合并 `Book.bookType` → 既有 updateBook
            // 链路落库 `books.book_type`（列已存在，无迁移）。
            book_type: type_override
                .unwrap_or_else(|| book_type_of_source(source.book_source_type)),
            // P1-3：文件类书源下载地址（isUrl 语义已在 get_strings_ex 内完成）
            download_urls,
        })
    }

    /// 获取章节列表（可选传入已知 tocUrl / 书名，跳过重复拉详情页）
    ///
    /// 变量表为空（搜索候选预览路径不携变量）；变量链（DB `books.variable`）
    /// 走 trait 方法 [`BookSourceFetcher::get_chapters_with_hints_and_vars`]
    /// （P2-12，2026-09-18 自第二具体 impl 块提升为 trait 方法后，本方法
    /// 恢复为薄委托）。
    pub async fn get_chapters_with_hints(
        &self,
        source: &BookSource,
        book_url: &str,
        known_toc_url: Option<&str>,
        book_name_hint: Option<&str>,
    ) -> LegadoResult<Vec<WebChapter>> {
        self.get_chapters_with_hints_and_vars(
            source,
            book_url,
            known_toc_url,
            book_name_hint,
            &std::collections::HashMap::new(),
        )
        .await
    }
}

impl BookSourceFetcher for RealBookSourceFetcher {
    async fn search(
        &self,
        source: &BookSource,
        query: &str,
        page: i32,
    ) -> LegadoResult<Vec<WebSearchResult>> {
        self.deps.rate_limiter.acquire(source).await;
        let search_url = source.search_url.as_deref().unwrap_or("");
        if search_url.is_empty() {
            return Err(LegadoError::Internal("书源未配置 searchUrl".into()));
        }

        // 队列④ P1-A 复审：删除 jsLib 预校验（与 search.rs 主路径同一处置：
        // 口径过宽会误伤纯 CSS 规则书源；能力缺失/JS 失败在真被使用时经
        // 既有路径给可读文案，error_class 映射不变）

        // 1. 解析搜索 URL 模板（`{{JS表达式}}` / `@js:` 模板经 JS 引擎求值渲染，
        //    纯字面模板走旧版路径；见 js_executor::build_search_url_with_setup）
        //    必须携带 jsLib + 书源上下文 setup：searchUrl 里 `{{source.getKey()}}`
        //    （爱下电子）或 `{{url=source.getKey();...}}`（企鹅小说/笔下文学）
        //    依赖 source 绑定，缺 setup → 模板原样残留 → HTTP 404 误导
        //    （2026-08-17 批量扫描 120 源发现）
        let analyze_url = build_search_url_with_setup(
            search_url,
            query,
            page,
            &source.book_source_url,
            source.js_lib.as_deref(),
            self.deps.setup_script_for(source),
        );
        // 队列④ P2-C：必须用 rule_url() 判断/解码（url() 经 get_absolute_url
        // 拼接后丢失 `legado-js-error://` 前缀，见 analyze_url 单测），
        // 解码错误 URL 还原真实 JS 错误文本，标注为 JsEngine
        // （error_class 仍为 js_error——classify_source_outcome 既有
        // 映射，契约不变；此前误标 Internal → parser_error）
        if analyze_url.rule_url().starts_with("legado-js-error://") {
            let detail = decode_js_error_url(analyze_url.rule_url())
                .map(|m| m.chars().take(160).collect::<String>());
            return Err(LegadoError::JsEngine(match detail {
                Some(d) if !d.is_empty() => format!("searchUrl JS 求值失败: {d}"),
                _ => "searchUrl JS 求值失败（无法解码错误详情）".into(),
            }));
        }

        // 书源 header 按搜索请求最终 URL 门控登录头（原版 #1099：
        // 登录头只发同站请求；@js 重写后的跨域搜索 URL 不附加认证信息）
        let source_headers = self.source_headers_for_analyze_url(source, &analyze_url);

        // 2. 发起 HTTP 请求。baseUrl 必须用重定向后最终 URL
        //    （对齐 Kotlin WebBook.search → BookList.analyzeBookList(baseUrl = res.url)）。
        //    书书小说等会把搜索 302 到书籍页；若仍用请求 URL，bookList 空列表回退
        //    会把 search.php 当成 bookUrl，详情规则也解不出书名 → 搜索 0 条。
        // 审查修正（2026-12-27）：搜索请求 book_meta 传 None——上游
        // WebBook.kt:68 搜索 AnalyzeUrl 传 ruleData=RuleData()（非 Book）→
        // bodyJs `book` 为 null，同口径
        let fetched = self
            .fetch_page(
                &analyze_url,
                source_headers.as_ref(),
                Some(source),
                None,
                None,
                None,
            )
            .await?;
        let body = fetched.body;
        let request_url = analyze_url.url().to_string();
        let base_url = fetched.final_url;

        // 2.5 loginCheckJs 登录检测（规则路径增强）
        Self::execute_login_check(
            source,
            &body,
            &base_url,
            200,
            self.login_check_setup_script(source).as_deref(),
        )?;

        let search_rule = source.rule_search.as_ref();

        // 3. bookUrlPattern 详情页直连（B1.1，对标 Kotlin BookList `baseUrl.matches(bookUrlPattern)`）
        //    若搜索结果页 URL 命中详情页正则，说明返回体本身就是详情页，按单条详情解析。
        let has_pattern = source
            .book_url_pattern
            .as_deref()
            .is_some_and(|p| !p.trim().is_empty());
        if has_pattern
            && matches_book_url_pattern(source.book_url_pattern.as_deref().unwrap_or(""), &base_url)
        {
            let info =
                self.parse_book_info_from_body(source, body, &base_url, &base_url, true, "", "")?;
            return Ok(if info.name.is_empty() {
                vec![]
            } else {
                vec![info_to_search_result(info, &source.book_source_url)]
            });
        }

        // 4. 使用搜索规则解析列表
        let book_list_rule = search_rule
            .and_then(|r| r.book_list.as_deref())
            .unwrap_or("");

        // 书山等聚合源搜索规则依赖书源上下文（jsLib + setup：bookList/bookUrl
        // 的 @js: 块用 source.getKey 等）——对齐原版 BookList 的 AnalyzeRule
        // with source。此前仅 jsLib 无 setup → source 未定义 → 空结果。
        let search_lib = source.js_lib.as_deref().map(sanitize_js_lib_for_quickjs);
        // P2-9 ①：src = 搜索响应体（bookList 顶层分析器；单参 java.* 回退
        // 重解析原始 body，见 bind_orig_src 注释）
        let body_src_json = serde_json::to_string(&body).unwrap_or_default();
        let analyzer = construct_analyzer_with_source_context(
            body.clone(),
            base_url.clone(),
            &source.book_source_url,
            search_lib.as_deref(),
            self.deps.setup_script_for(source),
        )
        .with_js_binding("src", &body_src_json);

        let elements = if book_list_rule.is_empty() {
            vec![analyzer.content().to_string()]
        } else {
            // 队列④ P2-D：仅 JsEngine 类上抛；非 JS 错误维持吞错语义
            // （空列表 → 4.5 节空列表详情回退保持可达）
            book_list_elements_or_default(analyzer.get_elements(book_list_rule))?
        };
        eprintln!(
            "[web_book] search request={request_url} base={base_url} elements={}",
            elements.len()
        );

        // 4.5 列表为空且未配置 bookUrlPattern 时，回退按详情页解析（对标 Kotlin BookList “列表为空,按详情页解析”）
        if elements.is_empty() && !has_pattern {
            let info =
                self.parse_book_info_from_body(source, body, &base_url, &base_url, true, "", "")?;
            return Ok(if info.name.is_empty() {
                vec![]
            } else {
                vec![info_to_search_result(info, &source.book_source_url)]
            });
        }

        // 5. 逐项提取字段（规则提到循环外，避免重复解析）
        let name_rule = search_rule.and_then(|r| r.name.as_deref()).unwrap_or("");
        let author_rule = search_rule.and_then(|r| r.author.as_deref()).unwrap_or("");
        let book_url_rule = search_rule
            .and_then(|r| r.book_url.as_deref())
            .unwrap_or("");
        let cover_url_rule = search_rule
            .and_then(|r| r.cover_url.as_deref())
            .unwrap_or("");
        let intro_rule = search_rule.and_then(|r| r.intro.as_deref()).unwrap_or("");
        let last_chapter_rule = search_rule
            .and_then(|r| r.last_chapter.as_deref())
            .unwrap_or("");
        let kind_rule = search_rule.and_then(|r| r.kind.as_deref()).unwrap_or("");
        let word_count_rule = search_rule
            .and_then(|r| r.word_count.as_deref())
            .unwrap_or("");

        let mut results = Vec::new();
        for elem in elements.iter().take(50) {
            let mut elem_analyzer = construct_analyzer_with_source_context(
                elem.clone(),
                base_url.clone(),
                &source.book_source_url,
                search_lib.as_deref(),
                self.deps.setup_script_for(source),
            );
            // 元素模式：JSON 列表元素按对象注入 result（`.data[*]` 等
            // 规则产出的元素为 JSON 对象，`name: novelName` 裸键访问依赖
            // result 对象语义；缺省字符串注入 → 字段取空 → 搜索 0 结果）
            elem_analyzer.set_element_content(elem.clone());

            let name = eval_rule_string(&elem_analyzer, name_rule).unwrap_or_default();
            if name.is_empty() {
                continue;
            }

            let author = eval_rule_string(&elem_analyzer, author_rule).unwrap_or_default();

            // B1.4 bookUrl 绝对化（对标 Kotlin getString(ruleBookUrl, isUrl=true)），空时回退 baseUrl
            let raw_book_url = eval_rule_string(&elem_analyzer, book_url_rule).unwrap_or_default();
            let book_url = if raw_book_url.is_empty() {
                base_url.clone()
            } else {
                AnalyzeUrl::get_absolute_url(&base_url, &raw_book_url)
            };

            // B1.4 coverUrl 绝对化（对标 Kotlin NetworkUtils.getAbsoluteURL(baseUrl, it)）
            // 空规则由 `eval_rule_string` 统一早退为空串（对齐上游
            // `AnalyzeRule.getString` 空规则返回 ""），此处只需判空。
            let cover_url = {
                let v = eval_rule_string(&elem_analyzer, cover_url_rule).unwrap_or_default();
                if v.is_empty() {
                    None
                } else {
                    Some(AnalyzeUrl::get_absolute_url(&base_url, &v))
                }
            };
            let intro = optional_field(&elem_analyzer, intro_rule);
            let latest_chapter = optional_field(&elem_analyzer, last_chapter_rule);
            // B1.2 kind / wordCount 输出字段
            let kind = optional_field(&elem_analyzer, kind_rule);
            let word_count = optional_field(&elem_analyzer, word_count_rule);

            results.push(WebSearchResult {
                name,
                author,
                book_url,
                cover_url,
                intro,
                latest_chapter,
                source_url: source.book_source_url.clone(),
                kind,
                word_count,
                // 类型位标记（对齐原版 BookType；漫画/听书/视频源分流）— A8
                book_type: book_type_of_source(source.book_source_type),
            });
        }

        // B1.3 LinkedHashSet 去重：按 bookUrl 去重，保留首次出现顺序
        Ok(dedupe_by_book_url(results))
    }

    async fn get_book_info(
        &self,
        source: &BookSource,
        book_url: &str,
    ) -> LegadoResult<WebBookInfo> {
        self.get_book_info_with_existing(source, book_url, true, "", "")
            .await
    }

    /// 带既有书籍上下文的详情获取（换源 T2，2026-09-03）
    ///
    /// `can_re_name` / `existing_name` / `existing_author` 透传给
    /// [`Self::parse_book_info_from_body`] 的 B2.1 双条件重命名门控：
    /// 原版 changeSource 的 getBookInfoAwait 传 canReName=false → 保留既有
    /// 书名/作者，仅 cover/intro/kind/lastChapter/wordCount 等按解析值更新。
    async fn get_book_info_with_existing(
        &self,
        source: &BookSource,
        book_url: &str,
        can_re_name: bool,
        existing_name: &str,
        existing_author: &str,
    ) -> LegadoResult<WebBookInfo> {
        self.get_book_info_with_existing_and_vars(
            source,
            book_url,
            can_re_name,
            existing_name,
            existing_author,
            &std::collections::HashMap::new(),
        )
        .await
    }

    /// 带变量表的详情获取（换源变量链 R1，2026-09-06）
    ///
    /// 对齐原版 getBookInfoAwait：详情请求 AnalyzeUrl 以 `ruleData = book`
    /// 构建（WebBook.kt:225-231），bookUrl 的 `{{key}}` 模板与 `,{json}` 请求
    /// 选项用 book.variable 展开。换源调用方传入候选搜索期变量。
    async fn get_book_info_with_existing_and_vars(
        &self,
        source: &BookSource,
        book_url: &str,
        can_re_name: bool,
        existing_name: &str,
        existing_author: &str,
        variables: &std::collections::HashMap<String, String>,
    ) -> LegadoResult<WebBookInfo> {
        self.deps.rate_limiter.acquire(source).await;

        // 1. 请求书籍详情页
        //    对标原版 Book.infoHtml / tocHtml：无状态 FFI 无法携带 Book，故用 URL 短 TTL 缓存。
        //    bookUrl 可能是「url,{json}」带请求选项的格式（七猫四合一发现列表 qmGetUrl 生成
        //    https://.../reader/detail?... ,{"method":"GET","headers":{...}}）：必须经
        //    AnalyzeUrl 解析出 url/method/headers 再请求，直接 GET 会把 ,{json} 拼进请求
        //    → HTTP 401/404（2026-08-15 用户反馈七猫目录/正文获取不到）
        let t_fetch = std::time::Instant::now();
        let analyze_book = legado_parser::AnalyzeUrl::parse(book_url, variables, 1)
            .map_err(|e| LegadoError::Internal(format!("bookUrl 解析失败: {e}")))?;
        // 书源 header 按详情请求最终 URL 门控登录头（原版 #1099）
        let source_headers = self.source_headers_for_analyze_url(source, &analyze_book);
        // 审查修正（2026-12-27）：bodyJs `book` 绑定按本书 bookUrl 查元信息
        // （与缓存写入点 [`record_book_meta_from_info`] 同键 = FFI 入参
        // bookUrl 原样；换源后 Dart 以 originBookUrl 为取址点传入时，缓存
        // 亦以同一取址点为键记录——查/写同键不漏）。首次入架详情时缓存尚未
        // 记录本书 → 未命中 → None → `book` 不注入（绝不注入别的书的信息；
        // 重进详情/换源重拉详情时命中既有记录）。
        let book_meta = lookup_book_meta_by_book_url(book_url);
        // P3-3：详情请求经 fetch_page 携带书源上下文（bodyJs 可见 source/infoMap/jsLib）
        let body = self
            .fetch_page(
                &analyze_book,
                source_headers.as_ref(),
                Some(source),
                None,
                None,
                book_meta.as_ref(),
            )
            .await?
            .body;
        eprintln!(
            "[web_book] get_book_info fetch {} in {:?}",
            book_url,
            t_fetch.elapsed()
        );

        // 1.5 loginCheckJs 登录检测
        Self::execute_login_check(
            source,
            &body,
            book_url,
            200,
            self.login_check_setup_script(source).as_deref(),
        )?;

        // 2. 使用 bookInfo 规则解析（canReName/existing 由调用方决定：
        //    无状态入口传 true/空 → 解析值直接生效；换源传 false/既有值 → 门控）
        let t_parse = std::time::Instant::now();
        let info = self.parse_book_info_from_body(
            source,
            body,
            book_url,
            book_url,
            can_re_name,
            existing_name,
            existing_author,
        )?;
        eprintln!(
            "[web_book] get_book_info parse in {:?} name={}",
            t_parse.elapsed(),
            info.name
        );
        Ok(info)
    }

    async fn get_chapters(
        &self,
        source: &BookSource,
        book_url: &str,
    ) -> LegadoResult<Vec<WebChapter>> {
        self.get_chapters_with_hints(source, book_url, None, None)
            .await
    }

    /// 带变量表的目录获取（换源变量链 R1，2026-09-06）
    ///
    /// [方案 A 语义修订 2026-09-17] `toc_url` 是**已解析的真实目录页 URL**
    /// （如换源 2a 详情解析出的 toc_url；目录在详情页时可传详情 URL）：
    /// 直接经 AnalyzeUrl 抓取该目录页（保留「url,{json}」请求选项与
    /// `{{key}}` 变量模板展开），并对响应体跑 ruleToc；不再把入参当
    /// book_url 经 bookUrl → init → tocUrl 重推目录地址。
    ///
    /// 旧实现把入参当 book_url 走详情路径：入参为目录页 URL（换源场景）时
    /// 目录体上 ruleBookInfo.init 求值空 → tocUrl 规则重推出空值地址（如
    /// 松鹤 all-chapter?bookId=）→ 服务端 422 → 0 章 → 换源报「新书源
    /// 未解析到任何章节」（换源第二断点，2026-09-17 实测确证）。
    async fn get_chapters_with_vars(
        &self,
        source: &BookSource,
        toc_url: &str,
        variables: &std::collections::HashMap<String, String>,
    ) -> LegadoResult<Vec<WebChapter>> {
        self.get_chapters_from_known_toc_and_vars(source, toc_url, variables)
            .await
    }

    /// 带变量表 + 书名提示的目录获取（换源回归 P2-2，2026-09-17）
    ///
    /// 真实实现：hint 注入 `@js:[{title: book.name, …}]` 类 chapterList
    /// 规则的 `book` 绑定（上游 BookChapterList.kt:196 `AnalyzeRule(book,
    /// bookSource)` 语义）；None 退化为无 hint 行为。
    ///
    /// `book_key`（换源已知目录页路径 book 变量对齐，2026-12-27）：书籍
    /// meta 缓存键（换源流程 = 新源详情页 URL），命中时目录请求与分页请求
    /// 注入 `book`；None/未命中不注入（见 trait 方法文档）。
    async fn get_chapters_with_vars_and_name_hint(
        &self,
        source: &BookSource,
        toc_url: &str,
        variables: &std::collections::HashMap<String, String>,
        book_name_hint: Option<&str>,
        book_key: Option<&str>,
    ) -> LegadoResult<Vec<WebChapter>> {
        self.get_chapters_from_known_toc_and_vars_with_hint(
            source,
            toc_url,
            variables,
            book_name_hint,
            book_key,
        )
        .await
    }

    async fn get_content(&self, source: &BookSource, chapter: &WebChapter) -> LegadoResult<String> {
        Ok(self.get_content_with_meta(source, chapter).await?.content)
    }

    /// 正文获取 + `ruleContent.title` 标题链（P1-2，真实实现）
    ///
    /// 在 [`Self::get_content`] 全流程（限流 → 抓取 → 规则解析 → 分页 →
    /// 副内容 → replaceRegex）之上，按原版 `BookContent.kt:171-196` 追加
    /// 标题规则链：`title` 规则解析成功且非空时经 `AppPattern.imgRegex`
    /// 解构段评图（group2）与标题余量（group1），随
    /// [`ChapterContentWithMeta`] 回传给调用方落库（零 wire 契约变更）。
    async fn get_content_with_meta(
        &self,
        source: &BookSource,
        chapter: &WebChapter,
    ) -> LegadoResult<ChapterContentWithMeta> {
        self.deps.rate_limiter.acquire(source).await;

        // 1. 请求章节页面（章节 URL 可能是「url,{json}」带请求选项的格式，
        //    如七猫 qmGetUrl 生成 https://.../chapter/content?id=...,
        //    {"method":"GET","headers":{...}}：必须经 AnalyzeUrl 解析出
        //    url/method/headers，直接 GET 会把 ,{json} 拼进请求 → 正文失败）
        //    [T4 | AnalyzeUrl.kt:412-413] 变量表取自章节 variable（reader/audio
        //    链路已合并 book 级变量，章节优先）——空表会使 {{token}} 类变量
        //    无法展开，是换源后正文错误的内容链根因（R3）
        let url_vars = chapter_url_variables(chapter.variable.as_deref());
        let analyze_chapter = legado_parser::AnalyzeUrl::parse(&chapter.url, &url_vars, 1)
            .map_err(|e| LegadoError::Internal(format!("章节 URL 解析失败: {e}")))?;
        // 书源 header 按正文请求最终 URL 门控登录头（原版 #1099）
        let source_headers = self.source_headers_for_analyze_url(source, &analyze_chapter);
        // P2-1（单遍加载）：正文规则 webJs/sourceRegex 穿透抓取链——
        // `webView=true` 时由 WebView 通道**一次**加载完成脚本执行/嗅探
        //（对齐上游 WebBook.kt:448 `getStrResponseAwait(jsStr = contentRule.webJs,
        // sourceRegex = contentRule.sourceRegex)` → `BackstageWebView(javaScript =
        // webJs ?: jsStr, sourceRegex = sourceRegex)`）；改前此处先经 fetch_url
        // 加载一次，再经 apply_content_web_hooks 对已取得的内容**二次**加载。
        // `webView=false` 时上游 executeStrRequest 忽略这两条规则（仅 bodyJs），
        // 穿透参数不被消费；我方 DOM 通道 + 无头回退为既有设计，见 1.6。
        let content_rule = source.rule_content.as_ref();
        // P2-9 ②：反查详情/目录阶段记录的 book 元信息 → `book` 绑定扩面
        // （name/author/bookUrl/tocUrl/lastChapter/variable + 方法）；
        // 未命中时回退既有空 name 字面量（行为不变）
        // [P2-11 §193] 按 (书源 URL, 章节 URL) 复合键反查，同章节 URL 的
        // 不同书源书籍不串键
        // 审查修正（2026-12-27）：反查提前到首页抓取之前——bodyJs `book`
        // 绑定（fetch_page 内）与规则解析/分页共用同一份查询结果；正文期
        // 不再读进程级流程 scope（深链直进正文时 scope 残留上一本书、阅读
        // 期间后台刷新/换源切换 scope 都会串书，见 [`body_js_book_binding`]）
        let mut book_meta = lookup_book_meta_for_chapter(&source.book_source_url, &chapter.url);
        // P1-1：缓存 meta 有值但 variable 缺失/为空（记录点未补到、或缓存
        // 早于用户后来设置的变量）→ 按 bookUrl 从 DB 补
        if let Some(m) = book_meta.as_mut() {
            if m.variable.as_deref().is_none_or(|v| v.trim().is_empty()) {
                m.variable = db_book_variable(&self.deps, &m.book_url);
            }
        }
        let mut body = self
            .fetch_page(
                &analyze_chapter,
                source_headers.as_ref(),
                Some(source),
                content_rule.and_then(|r| r.web_js.as_deref()),
                content_rule.and_then(|r| r.source_regex.as_deref()),
                book_meta.as_ref(),
            )
            .await?
            .body;

        // 1.5 loginCheckJs 登录检测
        Self::execute_login_check(
            source,
            &body,
            &chapter.url,
            200,
            self.login_check_setup_script(source).as_deref(),
        )?;

        // 1.6 正文 webJs / sourceRegex（对齐 WebBook.getContent →
        // AnalyzeUrl.getStrResponseAwait(jsStr=webJs, sourceRegex=…)）
        // P2-1：`webView=true` 时脚本已在上方 fetch_page 的单遍 WebView 加载内
        // 执行（穿透参数），**跳过**二次加载钩子——改前此处无条件执行，导致
        // 页面被加载两次（地址设置一次 + 正文规则处理二次加载）。
        if !analyze_chapter.use_web_view() {
            body = apply_content_web_hooks(
                body,
                content_rule,
                &chapter.url,
                &source.book_source_url,
                source.js_lib.as_deref(),
            );
        }

        // 2. 使用正文规则解析首页
        let content_rule_str = content_rule
            .and_then(|r| r.content.as_deref())
            .unwrap_or("");
        let next_url_rule = content_rule
            .and_then(|r| r.next_content_url.as_deref())
            .unwrap_or("");
        // R1/R2 规则（Task #134）：subContent 副内容 + replaceRegex 全文替换
        let sub_content_rule = content_rule
            .and_then(|r| r.sub_content.as_deref())
            .map(str::trim)
            .unwrap_or("");
        let replace_regex_rule = content_rule
            .and_then(|r| r.replace_regex.as_deref())
            .map(str::trim)
            .unwrap_or("");

        // 音频/视频书源获取的是链接，不需要 HTML 格式化
        let is_media = source.book_source_type
            == legado_core::models::book_source::book_source_type::AUDIO
            || source.book_source_type == legado_core::models::book_source::book_source_type::VIDEO;

        // R1（Task #134）：副内容基于首页响应体提取，分页前保留一份首页 body
        // P1-2：ruleContent.title 标题链同样基于首页 body（原版外层 analyzeRule
        // setContent(首页 body) 语义），一并在此保留
        let title_rule = content_rule
            .and_then(|r| r.title.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let first_page_body = if sub_content_rule.is_empty() && title_rule.is_none() {
            None
        } else {
            Some(body.clone())
        };

        // 神漫画等内容 JS 依赖 chapter.index + book.totalChapterNum
        let total_chapters = infer_total_chapter_num(&body, chapter);

        // 书山等聚合源正文依赖书源上下文 setup（header 规则注入 + loginHeader）
        let content_setup = self.deps.setup_script_for(source);
        let (first_content, next_urls) = parse_content_page_with_bindings(
            body,
            content_rule_str,
            next_url_rule,
            &chapter.url,
            Some(source),
            &source.book_source_url,
            is_media,
            source.js_lib.as_deref(),
            content_setup.clone(),
            Some(&chapter.title),
            Some(chapter.index),
            Some(total_chapters),
            chapter.variable.as_deref(),
            book_meta.as_ref(),
        );

        // 3. 缺口① nextContentUrl 分页抓取（审计 2026-08-06，加法式）
        //    每页按自身 URL 门控登录头：nextContentUrl 可指向第三方 CDN，
        //    跨域页不得携带登录头（原版 #1099）
        //
        //    批29b 审查 P2-7：header 集在分页入口解析**一次**（可能落 DB 读
        //    loginHeader），逐页只做纯内存的 `for_request` 门控——与目录并发
        //    分页分支同构；逐页重复 `parse_source_headers_for_url` 会按页数
        //    重复查 DB。
        let content_header_set = self.parse_source_header_set(source);
        let chapter_title = chapter.title.clone();
        let chapter_index = chapter.index;
        let chapter_variable = chapter.variable.clone();
        // 审查修正（2026-12-27）：book_meta 引用在闭包前取一次——`Option<&BookMeta>`
        // 为 Copy，move 闭包捕获其副本而非 move `book_meta` 本身（两个分页/副内容
        // 闭包与后续 capture_media_sub_content / 标题链共用同一引用）
        let book_meta_arg: Option<&BookMeta> = book_meta.as_ref();
        let mut content = fetch_paginated_content(
            first_content,
            next_urls,
            &chapter.url,
            &source.book_source_url,
            content_rule_str,
            next_url_rule,
            is_media,
            source.js_lib.as_deref(),
            content_setup.clone(),
            Some(chapter_title.as_str()),
            Some(chapter_index),
            Some(total_chapters),
            chapter_variable.as_deref(),
            book_meta_arg,
            |url: String| {
                let headers = content_header_set.for_request(
                    &source.book_source_url,
                    &url,
                    Some(&chapter.url),
                );
                async move {
                    // 审查修正（2026-12-27）：正文分页页 bodyJs `book` 绑定
                    // 复用本章已查得的 book_meta（上游 BookContent.kt:86
                    // 分页 AnalyzeUrl 同传 ruleData=book）
                    self.fetch_simple(&url, headers.as_ref(), Some(source), book_meta_arg)
                        .await
                }
            },
        )
        .await;

        // 4. R1 subContent 副内容（Task #134）：分页循环完成后从首页提取副内容。
        //    P1-2 注：first_page_body 现也被标题链复用，但 subContent 为空规则时
        //    不进入本块（空规则无副内容可取，省去无谓的解析器构造）
        if let Some(page_body) = first_page_body
            .clone()
            .filter(|_| !sub_content_rule.is_empty())
        {
            if let Some(sub) = fetch_sub_content(
                page_body,
                sub_content_rule,
                &chapter.url,
                &source.book_source_url,
                source.js_lib.as_deref(),
                |url: String| {
                    // 批29b P2-7：复用入口处解析好的 header 集（逐页仅门控）
                    let headers = content_header_set.for_request(
                        &source.book_source_url,
                        &url,
                        Some(&chapter.url),
                    );
                    async move {
                        // 审查修正（2026-12-27）：副内容请求同正文口径
                        // 传本章 book_meta（上游 BookContent.kt:141）
                        self.fetch_simple(&url, headers.as_ref(), Some(source), book_meta_arg)
                            .await
                    }
                },
            )
            .await
            {
                if is_media {
                    // [V-B1 | 契约 §2.49] 媒体分支从「丢弃 subContent」改为
                    // 「捕获 → 宿主落库」：对齐原版 BookContent.kt L138-155
                    // （音频 putLyric / 视频 putDanmaku），禁止拼进播放链接正文。
                    // bookUrl 取详情/目录阶段 meta 缓存（当前书的取址点）；
                    // 未命中（如 refreshToc 目录链）时传 None + sourceUrl，
                    // sink 侧按 (sourceUrl, chapterUrl) DB 兜底反查后落库。
                    let key = if source.book_source_type
                        == legado_core::models::book_source::book_source_type::VIDEO
                    {
                        "danmaku"
                    } else {
                        "lyric"
                    };
                    self.deps.capture_media_sub_content(
                        book_meta.as_ref().map(|m| m.book_url.as_str()),
                        &source.book_source_url,
                        &chapter.url,
                        key,
                        &sub,
                    );
                } else {
                    merge_sub_content_into_body(&mut content, &sub, is_media);
                }
            }
        }

        // 5. R2 contentRule.replaceRegex 全文替换（Task #134）
        if !replace_regex_rule.is_empty() {
            content = apply_content_replace_regex(
                content,
                replace_regex_rule,
                &chapter.url,
                &source.book_source_url,
                source.js_lib.as_deref(),
            )?;
        }

        // 5.5 P1-2 ruleContent.title 标题链（对标 BookContent.kt:171-196，
        //     位于 replaceRegex 之后、空内容检查之前——与原版顺序一致）
        let (title_override, img_url) = match (first_page_body.as_deref(), title_rule) {
            (Some(page_body), Some(rule)) => apply_content_title_rule(
                page_body,
                rule,
                &chapter.url,
                &source.book_source_url,
                source.js_lib.as_deref(),
                &chapter.title,
                chapter.index,
                total_chapters,
                book_meta.as_ref(),
            ),
            _ => (None, None),
        };

        // 6. 空内容检查（卷章豁免）
        if !chapter.is_volume && content.trim().is_empty() {
            return Err(LegadoError::ContentEmpty(format!(
                "章节 {} 正文为空",
                chapter.title
            )));
        }

        Ok(ChapterContentWithMeta {
            content,
            title_override,
            img_url,
        })
    }

    /// 带变量表的目录获取核心（换源变量链 R1，2026-09-06；trait 提升 P2-12，2026-09-18）
    ///
    /// 真实实现覆盖 [`BookSourceFetcher::get_chapters_with_hints_and_vars`]
    /// （原私有具体方法，2026-09-18 提升为 trait 方法使 `webbook_chapters`
    /// 规则路径与 `refresh_toc` 能经泛型/引擎注入 DB `books.variable`）。
    ///
    /// [目录抓取链 bookUrl 脏值修正 2026-10-05] 本方法语义 = 取址点即主键
    /// （`book_key = book_url`），实际逻辑在
    /// [`Self::get_chapters_with_book_key_and_vars`]；刷新目录链
    /// （ffi `refresh_toc`，取址点 = DB `books.tocUrl` ≠ 主键 `books.bookUrl`）
    /// 经后者显式传入「主键 + 取址点」两个值，不再把取址点回填为 bookUrl。
    async fn get_chapters_with_hints_and_vars(
        &self,
        source: &BookSource,
        book_url: &str,
        known_toc_url: Option<&str>,
        book_name_hint: Option<&str>,
        variables: &std::collections::HashMap<String, String>,
    ) -> LegadoResult<Vec<WebChapter>> {
        self.get_chapters_with_book_key_and_vars(
            source,
            book_url,
            book_url,
            known_toc_url,
            book_name_hint,
            variables,
        )
        .await
    }

    /// 身份/取址点分离的目录获取核心（覆盖 trait 同名方法）
    ///
    /// 对齐原版 getChapterListAwait：目录/详情请求 AnalyzeUrl 以 `ruleData = book`
    /// 构建（WebBook.kt:312-318），tocUrl/bookUrl 的 `{{key}}` 模板与 `,{json}`
    /// 请求选项用 book.variable（换源时=候选 ⊕ 详情导出合并值）展开。
    ///
    /// - `book_url`：本次请求取址点（详情页 URL / 刷新链 DB `books.tocUrl` /
    ///   书籍页取址点），仅用于抓取与 base 解析；
    /// - `book_key`：书籍稳定主键（对齐原版 `book.bookUrl`——`AnalyzeRule` 的
    ///   `book` 绑定、book meta 缓存键、`books.variable` 反查、章节反查登记键），
    ///   刷新目录链上 = DB `books.bookUrl`，与取址点不同。空白时退化为
    ///   `book_url`（历史调用形态：参数即书籍取址点）。
    ///
    /// 禁止把取址点回填为 `book_meta.book_url`——否则刷新链会把 tocUrl 当
    /// “书籍取址点”经 (书源, 章节) 反查泄漏到正文阶段的 `book` 绑定与媒体
    /// 副内容 sink（弹幕/歌词落库键）。
    async fn get_chapters_with_book_key_and_vars(
        &self,
        source: &BookSource,
        book_url: &str,
        book_key: &str,
        known_toc_url: Option<&str>,
        book_name_hint: Option<&str>,
        variables: &std::collections::HashMap<String, String>,
    ) -> LegadoResult<Vec<WebChapter>> {
        // 归一：主键空白 → 退化为取址点（参数即书籍取址点的历史调用形态）
        let book_key = if book_key.trim().is_empty() {
            book_url
        } else {
            book_key.trim()
        };
        self.deps.rate_limiter.acquire(source).await;
        // 书山聚合等聚合源详情/目录 `<js>` 脚本依赖 jsLib 函数（getServerHost 等）
        // 与书源上下文 setup；jsLib 需 sanitize（去 Rhino 特有 Packages 行）后注入，
        // 否则 init 规则失败 → tocUrl 规则 result 缺 source/book_url → /catalog
        // 请求「无效书源」。— 书山目录修复
        let js_lib_sanitized = source.js_lib.as_deref().map(sanitize_js_lib_for_quickjs);
        let t0 = std::time::Instant::now();

        let mut book_name = book_name_hint.unwrap_or("").trim().to_string();

        // 对齐原版 WebBook.getChapterListAwait：直接使用 book.tocUrl 拉目录，
        // 不必每次都先解析详情页（发现/搜索带入 tocUrl 时可省一次 HTTP）。
        // 注意：known_toc_url == book_url（详情页 URL，发现列表 Book 未解析出
        // tocUrl 时的默认值）不算有效目录地址——七猫等书源的 tocUrl 由详情
        // 规则（qmBookInfo）动态生成，直接当目录请求会得到详情响应而非
        // chapter-list → qmToc 无 chapter_lists → 目录空（2026-08-15 用户反馈）。
        //
        // [方案 A 提取 2026-09-17] 两个分支体提取为
        // fetch_known_toc_body / fetch_detail_and_derive_toc_body，共享尾部
        // 提取为 parse_chapters_from_toc_body（同时供 get_chapters_with_vars
        // 的「已知目录页」路径复用）。
        // [B-11] 末位：目录页重定向后最终 URL（首抓页分析器 redirect 基准）
        let (toc_url, toc_body, book_author, toc_final_url) =
            if let Some(raw_toc) = known_toc_url.filter(|u| !u.is_empty() && *u != book_url) {
                self.fetch_known_toc_body(
                    source,
                    book_url,
                    book_key,
                    raw_toc,
                    variables,
                    js_lib_sanitized.as_deref(),
                    &mut book_name,
                    t0,
                )
                .await?
            } else {
                self.fetch_detail_and_derive_toc_body(
                    source,
                    book_url,
                    book_key,
                    variables,
                    js_lib_sanitized.as_deref(),
                    &mut book_name,
                    t0,
                )
                .await?
            };

        // P2-9 ②：合并详情/目录阶段记录的 book 元信息（缓存里的
        // variable/last_chapter 等字段本次未产出时保留；本次非空字段优先）
        // [bookUrl 脏值修正] 查/写均以书籍主键 `book_key` 为准（历史语义：
        // 取址点即主键时二者相同，行为不变）
        let mut book_meta = lookup_book_meta_by_book_url(book_key).unwrap_or_default();
        if !book_name.trim().is_empty() {
            book_meta.name = book_name.trim().to_string();
        }
        if !book_author.trim().is_empty() {
            book_meta.author = book_author.trim().to_string();
        }
        if !book_key.trim().is_empty() {
            book_meta.book_url = book_key.to_string();
        }
        if !toc_url.trim().is_empty() {
            book_meta.toc_url = toc_url.trim().to_string();
        }
        // P1-1：缓存无 book 变量（详情阶段未走过、@put 未导出、或缓存早于
        // 用户后来在书籍信息页设置的变量）→ 按 bookUrl 从 DB 补，使目录
        // 阶段 book 绑定 getVariable 能取到用户书籍变量
        if book_meta
            .variable
            .as_deref()
            .is_none_or(|v| v.trim().is_empty())
        {
            book_meta.variable = db_book_variable(&self.deps, book_key);
        }

        let chapters = self
            .parse_chapters_from_toc_body(
                source,
                &toc_url,
                toc_body,
                &book_name,
                Some(&book_meta),
                js_lib_sanitized.as_deref(),
                t0,
                &toc_final_url,
            )
            .await?;
        // P2-9 ②：记录章节 URL → book 映射 + book 元信息（正文阶段反查用）
        // [P2-11 §193] 复合键 (书源 URL, 章节 URL)，同章节 URL 不同书源不串键
        // [bookUrl 脏值修正] 登记键 = 书籍主键（不得用取址点）
        record_chapter_list_cache(
            &self.deps,
            book_key,
            &source.book_source_url,
            &toc_url,
            &book_name,
            &book_author,
            &chapters,
        );
        Ok(chapters)
    }
}

impl RealBookSourceFetcher {
    /// [方案 A 2026-09-17] 已知目录页路径（带变量表）：入参 `toc_url` 是
    /// **已解析的真实目录页地址**（换源 2a 详情解析出的 toc_url；目录在
    /// 详情页时可传详情 URL）。
    ///
    /// 直接经 `AnalyzeUrl::parse(toc_url, variables, 1)` 抓取该目录页
    /// （目录地址可能带「url,{json}」请求选项与 `{{key}}` 模板，经变量表
    /// 展开，对齐原版 getChapterListAwait），再对响应体跑 ruleToc；不抓
    /// 详情页、不经 init → tocUrl 重推目录地址。
    ///
    /// 注意：`toc_url` 应为已可抓取的目录页地址（通常为绝对地址）；相对
    /// 地址无 base URL 可解析（本路径无 book_url 入参），不支持。
    async fn get_chapters_from_known_toc_and_vars(
        &self,
        source: &BookSource,
        toc_url: &str,
        variables: &std::collections::HashMap<String, String>,
    ) -> LegadoResult<Vec<WebChapter>> {
        // book_key 传 None：本入口无书籍身份入参（无法确认属于当前书）→
        // `book` 不注入（既有守卫口径）
        self.get_chapters_from_known_toc_and_vars_with_hint(source, toc_url, variables, None, None)
            .await
    }

    /// [P2-1/P2-2 2026-09-17] 已知目录页路径（带书名 hint）
    ///
    /// `book_name_hint`：None 维持原行为（`book` 绑定 name 为空）；
    /// Some(name) 注入详情步解析出的书名（上游 BookChapterList.kt:196
    /// `AnalyzeRule(book, bookSource)` 下 `book.name` 可用），供
    /// `@js:[{title: book.name, url: …}]` 类 chapterList 规则读取书名，
    /// 避免直抓目录路径下标题退化。
    ///
    /// P2-1：抓目录体后、解析前执行 loginCheckJs——对齐上游
    /// WebBook.kt:346-352 顺序（get response → login check → parse；
    /// 旧详情路径均有此步，新路径此前缺失，`login_check_js="false"` 的
    /// 需登录源会错误地直接返回目录）。
    ///
    /// `book_key`（换源已知目录页路径 book 变量对齐，2026-12-27）：本书
    /// meta 缓存键（换源流程 = 新源详情页 URL）。非空且缓存命中 → 目录
    /// 请求与目录分页请求（串行/并发）的 bodyJs 及规则解析注入 `book`
    /// （上游 BookChapterList.kt:196/74/104 分页 AnalyzeUrl 同传
    /// ruleData=book）；None/空白/未命中 → 不注入（守卫口径不变）。
    async fn get_chapters_from_known_toc_and_vars_with_hint(
        &self,
        source: &BookSource,
        toc_url: &str,
        variables: &std::collections::HashMap<String, String>,
        book_name_hint: Option<&str>,
        book_key: Option<&str>,
    ) -> LegadoResult<Vec<WebChapter>> {
        self.deps.rate_limiter.acquire(source).await;
        // 书山聚合等聚合源目录规则 `<js>` 脚本依赖 jsLib 函数（getServerHost
        // 等），jsLib 需 sanitize（去 Rhino 特有 Packages 行）后注入。
        let js_lib_sanitized = source.js_lib.as_deref().map(sanitize_js_lib_for_quickjs);
        let t0 = std::time::Instant::now();
        // P2-2：None 时 trim 后为空串（= 原 `String::new()` 行为）
        let book_name = book_name_hint.map(str::trim).unwrap_or("").to_string();
        // 审查修正（2026-12-27，换源已知目录页路径 book 变量对齐）：按
        // book_key 查本书 meta——命中 → 目录请求/分页请求注入 `book`；
        // None/空白/未命中 → 不注入（绝不注入别的书的信息，守卫口径）
        let book_meta = book_key
            .map(str::trim)
            .filter(|k| !k.is_empty())
            .and_then(lookup_book_meta_by_book_url);

        // 目录 URL 可能是「url,{json}」带请求选项的格式（七猫四合一
        // qmGetUrl 生成 https://.../chapter/chapter-list?...,{...}）：必须
        // 经 AnalyzeUrl 解析出 url/method/headers 再请求，直接 GET 会把
        // ,{json} 拼进请求 → 目录接口 404/错误响应 → 「共 0 章」。
        let analyze_toc = legado_parser::AnalyzeUrl::parse(toc_url, variables, 1)
            .map_err(|e| LegadoError::Internal(format!("tocUrl 解析失败: {e}")))?;
        // [B-11] 取响应体 + 重定向后最终 URL（原 fetch_url 丢弃 final_url）
        // 书源 header 按本请求最终 URL 门控登录头（原版 #1099）
        // 审查修正（2026-12-27）：bodyJs `book` 绑定按 book_key 查得的本书
        // meta 传入（上方 book_meta 计算处）——命中注入、None/未命中不注入
        //（下方 parse_chapters_from_toc_body 调用处 book_meta 同口径）
        let source_headers = self.source_headers_for_analyze_url(source, &analyze_toc);
        let page = self
            .fetch_page(
                &analyze_toc,
                source_headers.as_ref(),
                Some(source),
                None,
                None,
                book_meta.as_ref(),
            )
            .await?;
        let toc_final_url = page.final_url;
        let toc_body = page.body;
        // P2-1：loginCheckJs 目录体登录检测（调用形态与详情路径各
        // execute_login_check 调用点一致；P3-6 A：返回
        // LegadoResult<LoginCheckResponse>（JS 修改后或原始响应），
        // `?` 解包后本路径不采用响应值——explore/toc 链本期范围红线，
        // 错误上抛 = 整源失败，对齐原版调用形态）。
        // 无 loginCheckJs 配置时内部直通原始响应，不影响既有源。
        Self::execute_login_check(
            source,
            &toc_body,
            toc_url,
            200,
            self.login_check_setup_script(source).as_deref(),
        )?;
        eprintln!(
            "[web_book] get_chapters_from_known_toc fetched {} in {:?}",
            analyze_toc.url(),
            t0.elapsed()
        );

        // P2-9 ② / 审查修正（2026-12-27，换源已知目录页路径 book 变量对齐）：
        // book_meta 命中（调用方提供 book_key 且缓存查到）→ 目录规则解析与
        // 目录分页请求（串行 fetch_toc_page_optional / 并发 body_js_book_binding）
        // 注入 `book`；None/未命中 → `book` 绑定回退既有 `{"name":…}` 字面量，
        // 且不记录章节→book 映射（正文阶段该路径的 book 绑定走降级面）。
        self.parse_chapters_from_toc_body(
            source,
            toc_url,
            toc_body,
            &book_name,
            book_meta.as_ref(),
            js_lib_sanitized.as_deref(),
            t0,
            &toc_final_url,
        )
        .await
    }

    /// 已知目录路径抓取目录响应体（原 get_chapters_with_hints_and_vars 的
    /// known_toc 分支，逐字迁移；`!= book_url` 守卫保留在调用点）。
    ///
    /// `raw_toc` 可为相对路径（相对 `book_url` 绝对化）。解析后目录地址
    /// 等于 `book_url`（如相对路径形态）时按 bookUrl 请求选项抓取并解析
    /// 书名；否则直接抓目录页（目录地址可能带请求选项，先经 AnalyzeUrl
    /// 解析）。返回（最终目录地址, 目录响应体, 作者, 目录页重定向后最终
    /// URL——[B-11] 经 fetch_page 取 FetchedPage.final_url，供首抓页
    /// redirect 基准贯通）。
    ///
    /// `book_key`：书籍稳定主键（仅供 `book` JS 绑定的 bookUrl 字段；
    /// 抓取与 base 解析仍用取址点 `book_url`）。
    #[allow(clippy::too_many_arguments)] // 逐字迁移原分支参数集，暂不拆结构体
    async fn fetch_known_toc_body(
        &self,
        source: &BookSource,
        book_url: &str,
        book_key: &str,
        raw_toc: &str,
        variables: &std::collections::HashMap<String, String>,
        js_lib_sanitized: Option<&str>,
        book_name: &mut String,
        t0: std::time::Instant,
    ) -> LegadoResult<(String, String, String, String)> {
        let info_rule = source.rule_book_info.as_ref();
        // 审查修正（2026-12-27）：目录阶段请求的 bodyJs `book` 绑定按本书
        // 主键 `book_key` 查元信息——与缓存写入点 [`record_chapter_list_cache`]
        // 登记键一致（webbook_chapters 链上 = FFI 入参 bookUrl 原样；刷新
        // 目录链上 = DB `books.bookUrl`）。未命中（深链直进目录未走详情、
        // 缓存淘汰）→ None → `book` 不注入，绝不读进程级流程 scope（可能
        // 是别的书，见 [`body_js_book_binding`]）。
        let book_meta = lookup_book_meta_by_book_url(book_key);
        let toc_url = if raw_toc.starts_with("http://") || raw_toc.starts_with("https://") {
            raw_toc.to_string()
        } else {
            AnalyzeUrl::get_absolute_url(book_url, raw_toc)
        };
        eprintln!(
            "[web_book] get_chapters use known tocUrl={} skip info in {:?}",
            toc_url,
            t0.elapsed()
        );
        if toc_url == book_url {
            // bookUrl 同样可能带「url,{json}」请求选项（七猫），经 AnalyzeUrl 解析
            let analyze_book = legado_parser::AnalyzeUrl::parse(book_url, variables, 1)
                .map_err(|e| LegadoError::Internal(format!("bookUrl 解析失败: {e}")))?;
            // [B-11] 取响应体 + 重定向后最终 URL（原 fetch_url 丢弃 final_url）
            // 书源 header 按本请求最终 URL 门控登录头（原版 #1099）
            let headers = self.source_headers_for_analyze_url(source, &analyze_book);
            let page = self
                .fetch_page(
                    &analyze_book,
                    headers.as_ref(),
                    Some(source),
                    None,
                    None,
                    book_meta.as_ref(),
                )
                .await?;
            let toc_final_url = page.final_url;
            let info_body = page.body;
            Self::execute_login_check(
                source,
                &info_body,
                book_url,
                200,
                self.login_check_setup_script(source).as_deref(),
            )?;
            // P2-9 ②：书名空或配了 author 规则时建解析器（名字仅在空时补，
            // author 取 ruleBookInfo.author，逐行 trim 取首非空行，同 name 模式）
            let author_rule = info_rule.and_then(|r| r.author.as_deref());
            let mut book_author = String::new();
            if book_name.is_empty() || author_rule.is_some() {
                let info_analyzer = construct_analyzer_with_source_context(
                    info_body.clone(),
                    book_url.to_string(),
                    &source.book_source_url,
                    js_lib_sanitized,
                    self.deps.setup_script_for(source),
                )
                // P2-9 ②：book 绑定扩面（详情阶段，见 detail_book_binding 注释）
                // P2-11 ①：type 初值 = 书源 BookType 位标志（TEXT=8 等）
                .with_js_binding(
                    "book",
                    &detail_book_binding(
                        book_key,
                        book_name.as_str(),
                        book_type_of_source(source.book_source_type),
                    ),
                )
                // P2-9 ①：src = 详情响应体（见 bind_orig_src 注释）
                .with_js_binding(
                    "src",
                    &serde_json::to_string(&info_body).unwrap_or_default(),
                );
                if book_name.is_empty() {
                    *book_name = info_rule
                        .and_then(|r| r.name.as_deref())
                        .map(|rule| info_analyzer.get_string(rule).unwrap_or_default())
                        .unwrap_or_default()
                        .lines()
                        .map(str::trim)
                        .find(|s| !s.is_empty())
                        .unwrap_or("")
                        .to_string();
                }
                if let Some(rule) = author_rule {
                    book_author = info_analyzer
                        .get_string(rule)
                        .unwrap_or_default()
                        .lines()
                        .map(str::trim)
                        .find(|s| !s.is_empty())
                        .unwrap_or("")
                        .to_string();
                }
            }
            Ok((toc_url, info_body, book_author, toc_final_url))
        } else {
            // tocUrl 可能是「url,{json}」带请求选项的格式（七猫四合一
            // qmGetUrl 生成 https://.../chapter/chapter-list?...,
            // {"method":"GET","headers":{...}}）：必须经 AnalyzeUrl 解析出
            // url/method/headers 再请求，直接 GET 会把 ,{json} 拼进请求
            // → 目录接口 404/错误 → 「共 0 章」（2026-08-15 用户反馈）
            let analyze_toc = legado_parser::AnalyzeUrl::parse(&toc_url, variables, 1)
                .map_err(|e| LegadoError::Internal(format!("tocUrl 解析失败: {e}")))?;
            // [B-11] 取响应体 + 重定向后最终 URL（原 fetch_url 丢弃 final_url）
            // 书源 header 按本请求最终 URL 门控登录头（原版 #1099）
            let headers = self.source_headers_for_analyze_url(source, &analyze_toc);
            let page = self
                .fetch_page(
                    &analyze_toc,
                    headers.as_ref(),
                    Some(source),
                    None,
                    None,
                    book_meta.as_ref(),
                )
                .await?;
            // P2-9 ②：纯目录页路径无详情字段，author 空（详情阶段记录可补）
            Ok((toc_url, page.body, String::new(), page.final_url))
        }
    }

    /// 详情页路径抓取目录响应体（原 get_chapters_with_hints_and_vars 的
    /// else 分支，逐字迁移）：抓详情页 → ruleBookInfo.init + tocUrl 规则
    /// 推导目录页地址（tocUrl 规则为空时目录地址=详情页 URL 并复用详情
    /// 响应体）。返回（最终目录地址, 目录响应体, 作者, 目录页重定向后
    /// 最终 URL）。
    ///
    /// [B-11] 末位新增目录页重定向后最终 URL（`FetchedPage.final_url`）：
    /// 目录页经 302 重定向到更深地址时，首抓页分析器的 redirect 基准必须
    /// 是最终 URL（对齐原版 WebBook.kt:357 `redirectUrl = res.url`），
    /// 否则相对章节/nextTocUrl 链接会拼到重定向前地址上 404。
    ///
    /// `book_key`：书籍稳定主键（仅供 `book` JS 绑定的 bookUrl 字段；
    /// 抓取与 base 解析仍用取址点 `book_url`）。
    #[allow(clippy::too_many_arguments)] // 逐字迁移原分支参数集，暂不拆结构体
    async fn fetch_detail_and_derive_toc_body(
        &self,
        source: &BookSource,
        book_url: &str,
        book_key: &str,
        variables: &std::collections::HashMap<String, String>,
        js_lib_sanitized: Option<&str>,
        book_name: &mut String,
        t0: std::time::Instant,
    ) -> LegadoResult<(String, String, String, String)> {
        let info_rule = source.rule_book_info.as_ref();
        // 审查修正（2026-12-27）：详情/目录阶段请求的 bodyJs `book` 绑定按
        // 本书主键 `book_key` 查元信息（键口径与 [`fetch_known_toc_body`]
        // 及缓存写入点一致；未命中 → None → 不注入，不读进程级流程 scope）
        let book_meta = lookup_book_meta_by_book_url(book_key);
        // 1. 先获取详情页以确定 toc_url
        //    （bookUrl 可能带「url,{json}」请求选项，七猫发现列表 qmGetUrl 生成；
        //    经 AnalyzeUrl 解析出 url/method/headers 再请求，直接 GET 会 401/404）
        let analyze_book = legado_parser::AnalyzeUrl::parse(book_url, variables, 1)
            .map_err(|e| LegadoError::Internal(format!("bookUrl 解析失败: {e}")))?;
        // [B-11] 取响应体 + 重定向后最终 URL（原 fetch_url 丢弃 final_url）
        // 书源 header 按本请求最终 URL 门控登录头（原版 #1099）
        let headers = self.source_headers_for_analyze_url(source, &analyze_book);
        let page = self
            .fetch_page(
                &analyze_book,
                headers.as_ref(),
                Some(source),
                None,
                None,
                book_meta.as_ref(),
            )
            .await?;
        let detail_final_url = page.final_url;
        let info_body = page.body;
        eprintln!("[web_book] get_chapters info_body in {:?}", t0.elapsed());

        // 1.5 loginCheckJs 登录检测
        Self::execute_login_check(
            source,
            &info_body,
            book_url,
            200,
            self.login_check_setup_script(source).as_deref(),
        )?;

        let mut info_analyzer = construct_analyzer_with_source_context(
            info_body.clone(),
            book_url.to_string(),
            &source.book_source_url,
            js_lib_sanitized,
            self.deps.setup_script_for(source),
        );
        // P2-9 ②：book 绑定扩面（详情阶段）：init 规则的 `book.getVariable`
        // 等调用依赖（见 detail_book_binding 注释）；meta 未命中时字面量
        // 回退，执行路径与原 HEAD 一致
        // P2-11 ①：type 初值 = 书源 BookType 位标志（TEXT=8 等）
        info_analyzer = info_analyzer.with_js_binding(
            "book",
            &detail_book_binding(
                book_key,
                book_name.as_str(),
                book_type_of_source(source.book_source_type),
            ),
        );

        // 1.6 详情页 init（对齐原版 analyzeBookInfo：init 结果 setContent 后
        // 再解析字段；书山聚合 init 把 data:URI hex detail JSON 转为
        // /details 响应，tocUrl 规则依赖其中的 source/book_url/title）
        if let Some(init_rule) = info_rule.and_then(|r| r.init.as_deref()) {
            let init_rule = init_rule.trim();
            if !init_rule.is_empty() {
                if let Ok(init_result) = info_analyzer.get_string(init_rule) {
                    if !init_result.is_empty() {
                        info_analyzer.set_element_content(init_result);
                    }
                }
            }
        }

        // P2-9 ①：src = 最终 content（body 或 init 结果，见 bind_orig_src 注释）
        let info_content = info_analyzer.content().to_string();
        info_analyzer = bind_orig_src(info_analyzer, &info_content);

        let raw_toc = info_rule
            .and_then(|r| r.toc_url.as_deref())
            .map(|rule| info_analyzer.get_string(rule).unwrap_or_default())
            .unwrap_or_default();

        // 书名（供目录规则 `<js>` 中 `book.name` 使用，对齐原版
        // AnalyzeRule.evalJS 注入 book 绑定；51漫画等目录规则依赖）— Reasonix
        if book_name.is_empty() {
            *book_name = info_rule
                .and_then(|r| r.name.as_deref())
                .map(|rule| info_analyzer.get_string(rule).unwrap_or_default())
                .unwrap_or_default()
                .lines()
                .map(str::trim)
                .find(|s| !s.is_empty())
                .unwrap_or("")
                .to_string();
        }
        // P2-9 ②：author 规则（ruleBookInfo.author），行处理同 name；无规则
        // 时为 ""（不触发 JS 执行）
        let book_author = info_rule
            .and_then(|r| r.author.as_deref())
            .map(|rule| info_analyzer.get_string(rule).unwrap_or_default())
            .unwrap_or_default()
            .lines()
            .map(str::trim)
            .find(|s| !s.is_empty())
            .unwrap_or("")
            .to_string();
        let toc_url = if raw_toc.is_empty() {
            book_url.to_string()
        } else {
            AnalyzeUrl::get_absolute_url(book_url, &raw_toc)
        };

        // 2. B3.1 tocHtml 缓存复用：当 tocUrl == bookUrl 时复用详情页响应体，避免重复请求
        // [B-11] 复用分支的目录页最终 URL = 详情页最终 URL（同一响应）
        let (toc_body, toc_final_url) = if toc_url == book_url {
            (info_body, detail_final_url)
        } else {
            // 同 known-tocUrl 路径：tocUrl 可能带「url,{json}」请求选项（七猫），
            // 经 AnalyzeUrl 解析出 url/method/headers 再请求
            let analyze_toc = legado_parser::AnalyzeUrl::parse(&toc_url, variables, 1)
                .map_err(|e| LegadoError::Internal(format!("tocUrl 解析失败: {e}")))?;
            // [B-11] 取响应体 + 重定向后最终 URL（原 fetch_url 丢弃 final_url）
            // 书源 header 按本请求最终 URL 门控登录头（原版 #1099）
            let headers = self.source_headers_for_analyze_url(source, &analyze_toc);
            let page = self
                .fetch_page(
                    &analyze_toc,
                    headers.as_ref(),
                    Some(source),
                    None,
                    None,
                    book_meta.as_ref(),
                )
                .await?;
            (page.body, page.final_url)
        };
        Ok((toc_url, toc_body, book_author, toc_final_url))
    }

    /// 目录解析共享尾部（原 get_chapters_with_hints_and_vars 两分支之后的
    /// 共享段，2026-09-17 方案 A 提取；同时供已知目录页路径
    /// get_chapters_from_known_toc_and_vars 复用）：对目录页响应体跑
    /// ruleToc（chapterList → 章节循环、nextTocUrl 分页、去重/反转、
    /// formatJs），返回章节列表。
    /// `t0` 为整段流程起点（含抓目录耗时），仅用于 eprintln 计时日志。
    ///
    /// `toc_final_url`：首抓目录页重定向后最终 URL（对齐原版
    /// WebBook.kt:357 `redirectUrl = res.url`）。首抓页解析基准 = 请求
    /// URL（`toc_url`），但章节 URL 绝对化 / 空 URL 回退 / nextTocUrl
    /// 绝对化与去重排除均用 `toc_final_url`（原版 AnalyzeRule.redirectUrl
    /// 语义）；串行后续页保持请求 URL 语义（原版 BookChapterList.kt:83
    /// `analyzeChapterList(book, nextUrl, nextUrl, …)`）。无重定向时
    /// `toc_final_url == toc_url`，行为与既有实现逐字一致。
    #[allow(clippy::too_many_arguments)] // 目录解析共享尾部参数集，暂不拆结构体
    async fn parse_chapters_from_toc_body(
        &self,
        source: &BookSource,
        toc_url: &str,
        toc_body: String,
        book_name: &str,
        book_meta: Option<&BookMeta>,
        js_lib_sanitized: Option<&str>,
        t0: std::time::Instant,
        toc_final_url: &str,
    ) -> LegadoResult<Vec<WebChapter>> {
        // 3. B3.4 反转标记：chapterList 规则以 "-" 前缀表示倒序，"+" 前缀仅为标记（对标 Kotlin BookChapterList）
        let toc_rule = source.rule_toc.as_ref();
        let raw_list_rule = toc_rule
            .and_then(|r| r.chapter_list.as_deref())
            .unwrap_or("");
        let mut reverse = false;
        let mut chapter_list_rule = raw_list_rule;
        if let Some(stripped) = chapter_list_rule.strip_prefix('-') {
            reverse = true;
            chapter_list_rule = stripped;
        }
        if let Some(stripped) = chapter_list_rule.strip_prefix('+') {
            chapter_list_rule = stripped;
        }

        // [性能专项 2026-09-24] 书源上下文 setup 脚本外提：quickjs 档该函数
        // 会把整个 BookSource 序列化为 JSON 注入脚本，循环前计算一次。
        let toc_setup_script = self.deps.setup_script_for(source);
        // [性能专项 2026-09-24 | 登记项] 目录分页每页重复开销收敛：循环不变
        // 部分（source_tag / jsLib / setup 脚本 + 执行器）构建一次共享上下文，
        // 三处构造点（chapterList 层 toc 解析器 / elem_analyzer / 串行逐页
        // 解析器）经 `Arc<dyn JsExecutor>` 复用；改前逐页重复克隆 jsLib +
        // setup 串并新建执行器（底层引擎按 executor:<source_tag> 缓存，
        // 逐页新建仅徒耗克隆/分配）。逐页输入仅剩本页 content/base_url
        // （+ 逐页 src 绑定序列化），抓取/截断/上限/取消语义不变。
        let toc_page_ctx =
            build_toc_page_context(&source.book_source_url, js_lib_sanitized, toc_setup_script);

        let mut analyzer =
            construct_toc_page_analyzer(&toc_page_ctx, toc_body, toc_url.to_string());
        // [B-11] 首抓页重定向贯通（对齐原版 WebBook.kt:357：
        // setBaseUrl(book.tocUrl) + setRedirectUrl(res.url)）：base 保持
        // 请求 URL，redirect 记重定向后最终 URL——后续章节/nextTocUrl
        // 绝对化经 redirect_url 生效。无重定向时 final == 请求 URL，
        // set_redirect_url 为等价重写。
        analyzer.set_redirect_url(toc_final_url);

        // P2-9 ②：meta 命中 → IIFE 扩面绑定；未命中 → 既有 `{"name":…}` 字面量
        // P2-11 ①：type 初值 = 书源 BookType 位标志（TEXT=8 等）
        let book_binding = book_binding_expr(
            book_meta,
            book_name,
            0,
            false,
            book_type_of_source(source.book_source_type),
        );
        analyzer = analyzer.with_js_binding("book", &book_binding);
        // P2-9 ①：src = 目录响应体（本分析器 content 稳定，见 bind_orig_src 注释）
        let toc_content = analyzer.content().to_string();
        analyzer = bind_orig_src(analyzer, &toc_content);

        let t_list = std::time::Instant::now();
        let elements = if chapter_list_rule.is_empty() {
            vec![analyzer.content().to_string()]
        } else {
            // 勿 unwrap_or_default：规则失败（JS/JSONPath）被吞成空列表后，
            // refresh_toc 只能报「未解析到任何章节」，掩盖真实引擎错误
            // （51漫画 `<js>+$[*]` 链拆解回归）。— Reasonix
            analyzer.get_elements(chapter_list_rule)?
        };
        eprintln!(
            "[web_book] get_chapters elements={} in {:?}",
            elements.len(),
            t_list.elapsed()
        );

        // 规则提到循环外（P1-1/P2-3：预提取为规则集，三条拉页路径共用）
        let rules = TocChapterRules::from_toc_rule(toc_rule);
        let word_count_re = word_count_regex();

        // 对齐原版 BookChapterList：单一 AnalyzeRule + setContent(item) 循环，
        // 复用 stringRuleCache / JsExecutor，避免每章新建解析器（数百章时差一个数量级）。
        // [性能专项 2026-09-24 | 登记项] 执行器经共享上下文 toc_page_ctx 复用
        // （不再按构造点重建执行器）
        let mut elem_analyzer = construct_toc_page_analyzer(
            &toc_page_ctx,
            String::new(),
            toc_url.to_string(),
        )
        // [P2-6h] 逐章解析器补 `book` 绑定（对齐原版 BookChapterList.kt:236-245：
        // 每章复用同一带 book 绑定的 analyzeRule）。此前只有 chapterList 层的
        // analyzer 有该绑定，导致 ruleToc.chapterName 里 `@js:book.name` /
        // `{{book.name}}` 取空（民间故事/涨姿势/华语中文/月亮小说/可阅文学 5 源）。
        // P2-9 ②：绑定表达式与 chapterList 层一致（meta 命中 → IIFE 扩面）
        ;
        // [B-11] 逐章解析器同 chapterList 层：redirect 记首抓页最终 URL
        // （串行后续页循环内按页覆写为当页请求 URL，见下方 set_base_url）
        elem_analyzer.set_redirect_url(toc_final_url);
        elem_analyzer = elem_analyzer.with_js_binding("book", &book_binding);

        let t_parse = std::time::Instant::now();
        let mut chapters = Vec::with_capacity(elements.len());
        for (index, elem) in elements.iter().enumerate() {
            // P1-1/P2-3：单章解析统一走 parse_toc_chapter（isVip/isPay/isVolume/
            // tag/wordCount/空URL回退语义与串行/并发路径仅此一份）
            if let Some(ch) = parse_toc_chapter(
                &mut elem_analyzer,
                &rules,
                word_count_re,
                elem,
                index,
                toc_final_url,
            ) {
                chapters.push(ch);
            }
        }
        eprintln!(
            "[web_book] get_chapters parse {} chapters in {:?} (total {:?})",
            chapters.len(),
            t_parse.elapsed(),
            t0.elapsed()
        );

        // B3.5 nextTocUrl 分页（对标 Kotlin BookChapterList）：
        // - 0：无分页
        // - 1：串行跟下一页（每页再取 next）
        // - >1：并发拉取各分页（思路客等 JS 展开全部分页 URL）
        let next_toc_rule = toc_rule
            .and_then(|r| r.next_toc_url.as_deref())
            .unwrap_or("")
            .trim();
        // [裁决 2 | 2026-11-16] 目录分页链不再参与跨调用取消：每次
        // `getChapterList` 调用（对齐上游 WebBook.getChapterList）是独立协程，
        // `ensureActive()` 只检查自身，同书/他书的新刷新都不会中止本链。
        // 分页链只受页数上限（MAX_TOC_PAGES）与 visited 去重约束。
        if !next_toc_rule.is_empty() {
            let t_next = std::time::Instant::now();
            // [B-11] 排除判据 = 首抓页最终 URL（对齐原版
            // BookChapterList `nextUrlList.filter { it != redirectUrl }`）：
            // 重定向场景下请求 URL 与最终 URL 不同，按请求 URL 排除会漏
            // 掉「下一页 == 最终地址」的自环页
            let mut next_urls: Vec<String> = analyzer
                .get_strings_ex(next_toc_rule, true)
                .unwrap_or_default()
                .into_iter()
                .filter(|u| !u.is_empty() && u != toc_final_url)
                .collect();
            // 去重保序
            {
                let mut seen = std::collections::HashSet::new();
                next_urls.retain(|u| seen.insert(u.clone()));
            }
            eprintln!(
                "[web_book] get_chapters nextTocUrl pages={} in {:?}",
                next_urls.len(),
                t_next.elapsed()
            );

            if next_urls.len() == 1 {
                let mut visited: std::collections::HashSet<String> =
                    std::collections::HashSet::new();
                // [B-11] 已访问种子 = 首抓页最终 URL（对齐原版
                // `nextUrlList = arrayListOf(redirectUrl)`）：重定向场景下
                // 若按请求 URL 播种，自环「最终地址」无法被去重拦截
                visited.insert(toc_final_url.to_string());
                // 批29b 审查 P2-7：header 集在分页链入口解析一次（可能落 DB 读
                // loginHeader），逐页只做纯内存 `for_request` 门控——与并发
                // 分页分支同构，避免逐页重复查 DB。
                let serial_header_set = self.parse_source_header_set(source);
                let mut next_url = next_urls.remove(0);
                // 目录总页数上限含首抓页（上游仅靠 visited 去重，新 URL 失控链
                // 会无限抓取）。
                let mut toc_pages_seen: usize = 1;
                while !next_url.is_empty() && visited.insert(next_url.clone()) {
                    // 页数上限：防失控新 URL 链（600 页 × 每页 10s 形态）
                    if toc_pages_seen >= MAX_TOC_PAGES {
                        eprintln!(
                            "[web_book] toc chain hit MAX_TOC_PAGES={MAX_TOC_PAGES}, stopping"
                        );
                        break;
                    }
                    // [性能专项] 三态抓取：2xx → Some(body)；非 2xx → None（截断
                    // 保留前缀，对齐上游 res.body?.let 的 body-null 判停，而非整刷
                    // 失败）；I/O 级错误 → Err（对齐上游异常 → 整刷失败）。
                    // 每页按自身 URL 门控登录头（原版 #1099：nextTocUrl 可指向
                    // 第三方域名，跨域页不得携带认证信息）。
                    let page_headers = serial_header_set.for_request(
                        &source.book_source_url,
                        &next_url,
                        Some(toc_final_url),
                    );
                    // 审查修正（2026-12-27）：目录分页页 bodyJs `book` 绑定
                    // 透传本函数的 book_meta（上游 BookChapterList.kt:83 分页
                    // AnalyzeUrl 同传 ruleData=book）
                    let Some(page_body) = self
                        .fetch_toc_page_optional(
                            &next_url,
                            page_headers.as_ref(),
                            Some(source),
                            book_meta,
                        )
                        .await?
                    else {
                        break;
                    };
                    toc_pages_seen += 1;
                    // P2-9 ①：src = 本页响应体（逐页数据：先序列化再 move 进构造器，
                    // 保留在循环内）
                    // [性能专项 2026-09-24 | 登记项] 解析器上下文改用循环前共享的
                    // toc_page_ctx：逐页不再克隆 jsLib/setup、不再新建执行器
                    let page_src_json = serde_json::to_string(&page_body).unwrap_or_default();
                    let page_analyzer =
                        construct_toc_page_analyzer(&toc_page_ctx, page_body, next_url.clone())
                            .with_js_binding("src", &page_src_json);
                    let page_elements = if chapter_list_rule.is_empty() {
                        vec![page_analyzer.content().to_string()]
                    } else {
                        page_analyzer
                            .get_elements(chapter_list_rule)
                            .unwrap_or_default()
                    };
                    let base = next_url.clone();
                    let start_idx = chapters.len();
                    for (i, elem) in page_elements.iter().enumerate() {
                        // [B-11] 串行后续页保持请求 URL 语义（对齐原版
                        // BookChapterList.kt:83 `analyzeChapterList(book,
                        // nextUrl, nextUrl, …)`：base 与 redirect 同为当页
                        // 请求 URL），覆写首抓页的 final URL 基准
                        elem_analyzer.set_base_url(base.clone());
                        elem_analyzer.set_redirect_url(&base);
                        // P1-1/P2-3：单章解析统一走 parse_toc_chapter
                        if let Some(ch) = parse_toc_chapter(
                            &mut elem_analyzer,
                            &rules,
                            word_count_re,
                            elem,
                            start_idx + i,
                            &base,
                        ) {
                            chapters.push(ch);
                        }
                    }
                    let more = page_analyzer
                        .get_strings_ex(next_toc_rule, true)
                        .unwrap_or_default();
                    next_url = more
                        .into_iter()
                        .find(|u| !u.is_empty() && !visited.contains(u))
                        .unwrap_or_default();
                }
            } else if next_urls.len() > 1 {
                // 并发拉页（对齐 mapAsync(threadCount)）
                // 静态 header 与登录头分离：每页按自身 URL 门控登录头
                // （原版 #1099：nextTocUrl 可指向第三方域名）
                let header_set = self.parse_source_header_set(source);
                let source_url = source.book_source_url.clone();
                let js_lib = source.js_lib.clone();
                let list_rule = chapter_list_rule.to_string();
                // P1-1/P2-3：规则集按值克隆进并发任务（含 isPay），页内重建
                // TocChapterRules 走同一转换函数 parse_toc_chapter
                let name_r = rules.name.to_string();
                let url_r = rules.url.to_string();
                let vip_r = rules.vip.to_string();
                let pay_r = rules.pay.to_string();
                let volume_r = rules.volume.to_string();
                let update_time_r = rules.update_time.to_string();
                let client = self.deps.client.clone();
                // P3-3：并发分页页 bodyJs 书源上下文材料——书源值克隆 + setup
                // 闭包克隆（FetcherDeps.source_context 为 Arc）。setup 在闭包内
                // **逐页仅在 bodyJs 配置时**生成（避免无 bodyJs 的书源按批
                // 无条件宿主 DB 查询，与串行路径 body_js_context 守卫同口径）；
                // tag 用书源 URL，与串行路径/规则引擎键一致。
                let body_js_source = source.clone();
                let body_js_source_context = self.deps.source_context.clone();
                // 审查修正（2026-12-27）：并发分页页 bodyJs `book` 绑定——与
                // 串行路径同口径，用本函数显式传入的 book_meta 构造（不再读
                // 进程级流程 scope，见 [`body_js_book_binding`]）；循环外一次
                // 计算、逐页克隆
                let body_js_book = body_js_book_binding(source, book_meta);

                let futs: Vec<_> = next_urls
                    .into_iter()
                    .map(|page_url| {
                        let source_url = source_url.clone();
                        let js_lib = js_lib.clone();
                        let body_js_book = body_js_book.clone();
                        let list_rule = list_rule.clone();
                        let name_r = name_r.clone();
                        let url_r = url_r.clone();
                        let vip_r = vip_r.clone();
                        let pay_r = pay_r.clone();
                        let volume_r = volume_r.clone();
                        let update_time_r = update_time_r.clone();
                        let client = client.clone();
                        let header_set = header_set.clone();
                        // P3-3：bodyJs 书源上下文材料（逐页守卫生成 setup）
                        let body_js_source = body_js_source.clone();
                        let body_js_source_context = body_js_source_context.clone();
                        // P2-9 ②：并发分页页内解析器同样带 `book` 绑定（对齐串行分页与
                        // chapterList 层；此前并发分支缺失，`@js:book.name` 在该路径取空）
                        let book_binding = book_binding.clone();
                        async move {
                            // [B-11] 抓取 + 重定向后最终 URL（对齐原版并发分支
                            // `analyzeChapterList(book, urlStr, res.url, …)`：
                            // base = 请求 URL，redirect = 最终 URL）。缓存命中
                            // 无响应对象，按请求 URL 为基准
                            let (body, page_final_url) = {
                                if let Some(cached) = cache_get_page_body(&page_url) {
                                    (cached, page_url.clone())
                                } else {
                                    // [批39 审查 P2-1] 并发目录分页同串行：分页 URL 可能带
                                    // 「url,{json}」请求选项（method/headers/charset/`$timeout`/
                                    // retry/followRedirects），必须经 AnalyzeUrl 解析后经
                                    // `send_raw` 发送（对齐上游 `BookChapterList.kt:104`
                                    // 每个分页页新建 AnalyzeUrl）。改前裸 `client.get`：
                                    // `,{json}` 拼进 URL → 404/401，`$timeout` 不生效。
                                    let page_analyze = AnalyzeUrl::parse(
                                        &page_url,
                                        &HashMap::new(),
                                        0,
                                    )
                                    .map_err(|e| {
                                        LegadoError::Internal(format!("目录分页 URL 解析失败: {e}"))
                                    })?;
                                    let page_request_url = page_analyze.url();
                                    // 与 fetch_page / fetch_simple_cached 一致：按键合并
                                    // 请求属域 JS cookie（改前缺口：并发分页请求丢 JS cookie）；
                                    // 登录头按本页 URL 门控（跨域页不附加，原版 #1099）
                                    let mut req_headers = header_set
                                        .for_request(
                                            &source_url,
                                            page_request_url,
                                            Some(toc_final_url),
                                        )
                                        .unwrap_or_default();
                                    req_headers.extend(page_analyze.headers().clone());
                                    // 批2a：提取 proxy 配置（URL 选项优先、其次源
                                    // header）并剔除 `proxy` 伪头（本分支直发 client，
                                    // 绕过 fetch_page/fetch_simple 的剔除点）
                                    let proxy = take_proxy_option(&page_analyze, &mut req_headers);
                                    strip_proxy_header(&mut req_headers);
                                    let webview_headers = req_headers.clone();
                                    legado_js::host_api::cookie_store::merge_js_cookies(
                                        &mut req_headers,
                                        page_request_url,
                                    );
                                    let req_headers = if req_headers.is_empty() {
                                        None
                                    } else {
                                        Some(req_headers)
                                    };
                                    // 批2a：URL 选项 webView=true → WebView 回流通道
                                    // （失败 Err → 整刷失败；结果已解码，跳过
                                    // decode_web_response）
                                    if page_analyze.use_web_view() {
                                        // P2-1：目录并发分页无正文规则脚本可穿透（同串行
                                        // 路径口径）→ 走无穿透包装 `webview_fetch`
                                        let fetched = webview_fetch(
                                            &page_analyze,
                                            &webview_headers,
                                            req_headers,
                                            &client,
                                            proxy.as_deref(),
                                            legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT,
                                        )
                                        .await?;
                                        cache_put_page_body(&page_url, &fetched.body);
                                        (fetched.body, fetched.final_url)
                                    } else {
                                        let response = send_http_raw_with_client(
                                            &client,
                                            &page_analyze,
                                            req_headers,
                                            proxy.as_deref(),
                                        )
                                        .await?;
                                        if !response.is_success() {
                                            return Err(LegadoError::Network(format!(
                                                "HTTP {} for {}",
                                                response.status, page_request_url
                                            )));
                                        }
                                        let decoded = decode_web_response(
                                            &response.body,
                                            &response.headers,
                                            page_analyze.charset(),
                                        );
                                        // 批2a：bodyJs 仅非 webView 分支执行
                                        // P3-3：注入书源上下文（tag=书源 URL、jsLib
                                        // sanitize、setup 逐页生成——与串行路径同口径）
                                        let body_js_ctx = if page_analyze
                                            .body_js()
                                            .map(str::trim)
                                            .unwrap_or("")
                                            .is_empty()
                                        {
                                            None
                                        } else {
                                            Some(BodyJsContext {
                                                source_tag: source_url.clone(),
                                                js_lib: js_lib
                                                    .as_deref()
                                                    .map(sanitize_js_lib_for_quickjs),
                                                setup_script: body_js_source_context
                                                    .as_ref()
                                                    .and_then(|f| f(&body_js_source)),
                                                // 步骤 5 第二轮：book 变量（目录分页与
                                                // 串行路径同口径，上游 ruleData=book）；
                                                // 审查修正（2026-12-27）：显式 book_meta
                                                // 构造（循环外已算好），不读全局 scope
                                                book: body_js_book,
                                                speak_text: None,
                                                speak_speed: None,
                                            })
                                        };
                                        let decoded = apply_body_js_option_with(
                                            decoded,
                                            &page_analyze,
                                            body_js_ctx,
                                        )?;
                                        cache_put_page_body(&page_url, &decoded);
                                        let final_url = if response.url.is_empty() {
                                            page_url.clone()
                                        } else {
                                            response.url.clone()
                                        };
                                        (decoded, final_url)
                                    }
                                }
                            };
                            // P2-9 ①：src = 本页响应体（先序列化再 move 进构造器）
                            let page_src_json = serde_json::to_string(&body).unwrap_or_default();
                            let mut page_analyzer = construct_analyzer_with_js_lib(
                                body,
                                page_url.clone(),
                                &source_url,
                                js_lib.as_deref(),
                            );
                            // [B-11] 页内 nextTocUrl 绝对化基准记重定向后最终 URL
                            page_analyzer.set_redirect_url(&page_final_url);
                            // P2-9 ②：`book` 绑定扩面（meta 命中 → IIFE；未命中 → name 字面量）
                            page_analyzer = page_analyzer
                                .with_js_binding("book", &book_binding)
                                // P2-9 ①：src = 本页响应体（见 bind_orig_src 注释）
                                .with_js_binding("src", &page_src_json);
                            let page_elements = if list_rule.is_empty() {
                                vec![page_analyzer.content().to_string()]
                            } else {
                                page_analyzer.get_elements(&list_rule).unwrap_or_default()
                            };
                            let mut elem = construct_analyzer_with_js_lib(
                                String::new(),
                                page_url.clone(),
                                &source_url,
                                js_lib.as_deref(),
                            );
                            // [B-11] 逐章解析器与页解析器同基准（redirect = 最终 URL）
                            elem.set_redirect_url(&page_final_url);
                            // P2-9 ②：逐章解析器同样带 `book` 绑定（与串行分页一致）
                            elem = elem.with_js_binding("book", &book_binding);
                            // P1-1/P2-3：页内重建规则集 → 与串行路径共用同一转换函数
                            let rules = TocChapterRules {
                                name: &name_r,
                                url: &url_r,
                                vip: &vip_r,
                                pay: &pay_r,
                                volume: &volume_r,
                                update_time: &update_time_r,
                            };
                            let mut page_chs = Vec::with_capacity(page_elements.len());
                            for (i, el) in page_elements.iter().enumerate() {
                                // [B-11] 空 URL 回退 / 绝对化基准 = 当页重定向后最终
                                // URL（对齐原版并发分支 BookChapter.baseUrl =
                                // res.url）；无重定向时 final == 请求 URL
                                if let Some(ch) = parse_toc_chapter(
                                    &mut elem,
                                    &rules,
                                    word_count_re,
                                    el,
                                    i,
                                    &page_final_url,
                                ) {
                                    page_chs.push(ch);
                                }
                            }
                            Ok::<_, LegadoError>(page_chs)
                        }
                    })
                    .collect();
                // [性能专项 2026-09-24] 有界并行：对齐上游 mapAsync(threadCount=32)，
                // 按 TOC_PAGE_CONCURRENCY 滑窗推进（保序）；改前 join_all 无上限 →
                // N 页 = N-1 个并发连接打爆站点/本地回环。任一页失败即整刷失败
                // （对齐上游 res.body!! NPE 语义，不可静默丢章）——改前 eprintln
                // 跳过 = 静默丢章。
                let mut stream =
                    futures::StreamExt::buffered(futures::stream::iter(futs), TOC_PAGE_CONCURRENCY);
                while let Some(page) = futures::StreamExt::next(&mut stream).await {
                    match page {
                        Ok(chs) => chapters.extend(chs),
                        Err(e) => {
                            eprintln!(
                                "[web_book] toc page fetch failed → aborting refresh (no silent loss): {e}"
                            );
                            return Err(e);
                        }
                    }
                }
            }
            eprintln!(
                "[web_book] get_chapters after nextTocUrl total_chapters={} in {:?}",
                chapters.len(),
                t0.elapsed()
            );
        }

        // 重编号
        for (i, ch) in chapters.iter_mut().enumerate() {
            ch.index = i as i32;
        }

        // B3.4 去重 + 反转管线（对标 Kotlin BookChapterList 双反转去重逻辑，去重键为 url）
        let mut chapters = if reverse {
            // "-" 前缀：先去重（保留首次），再反转
            let mut deduped = dedupe_first_by_url(chapters);
            deduped.reverse();
            deduped
        } else {
            // 默认：等价于 Kotlin reverse→去重→reverse，即去重保留最后一次出现、保持原顺序
            dedupe_last_by_url(chapters)
        };

        // B3.5 formatJs 标题格式化（对齐 Kotlin BookChapterList.analyzeChapterList：
        //      对每章以 bindings {index(1-based)/title/chapter/gInt=0} eval(formatJs)，
        //      结果改写 bookChapter.title）
        let format_js = toc_rule
            .and_then(|r| r.format_js.as_deref())
            .unwrap_or("")
            .trim();
        if !format_js.is_empty() && !chapters.is_empty() {
            for (i, ch) in chapters.iter_mut().enumerate() {
                let chapter_json = serde_json::to_string(&*ch).unwrap_or_else(|_| "{}".to_string());
                let title_json =
                    serde_json::to_string(&ch.title).unwrap_or_else(|_| "\"\"".to_string());
                let index_json = serde_json::to_string(&(i as i32 + 1)).unwrap();
                let mut fa = construct_analyzer_with_js_lib(
                    String::new(),
                    toc_url.to_string(),
                    &source.book_source_url,
                    js_lib_sanitized,
                );
                fa.add_js_binding("index", &index_json);
                fa.add_js_binding("title", &title_json);
                fa.add_js_binding("chapter", &chapter_json);
                fa.add_js_binding("gInt", "0");
                let new_title = fa
                    .get_string(&format!("@js:{format_js}"))
                    .unwrap_or_default();
                if !new_title.is_empty() {
                    ch.title = new_title;
                }
            }
        }

        Ok(chapters)
    }
}

/// 推断 book.totalChapterNum（神漫画等内容 JS 依赖）
///
/// 优先从正文 JSON 的 `data.comic_chapter` 对象/数组长度推断；
/// 否则退回 `chapter.index + 1`。
fn infer_total_chapter_num(body: &str, chapter: &WebChapter) -> i32 {
    if let Ok(v) = serde_json::from_str::<serde_json::Value>(body) {
        if let Some(cc) = v.pointer("/data/comic_chapter") {
            if let Some(obj) = cc.as_object() {
                return obj.len() as i32;
            }
            if let Some(arr) = cc.as_array() {
                return arr.len() as i32;
            }
        }
    }
    chapter.index.saturating_add(1)
}

/// 抓取结果：响应体 + 最终 URL（对标 Kotlin `StrResponse.body` / `StrResponse.url`）
#[derive(Debug)]
struct FetchedPage {
    body: String,
    final_url: String,
}

/// 对齐 Kotlin `WebBook.checkRedirect`：请求 URL 与最终 URL 不同时打日志
fn check_redirect_log(request_url: &str, final_url: &str) {
    if final_url.is_empty() || request_url == final_url {
        return;
    }
    // 对齐 Kotlin WebBook.checkRedirect → Debug.log
    eprintln!("[WebBook] ≡检测到重定向");
    eprintln!("[WebBook] ┌重定向后地址");
    eprintln!("[WebBook] └{final_url}");
}

/// 正文抓取后 webJs / sourceRegex 钩子
///
/// 对齐原版 `AnalyzeUrl.getStrResponseAwait(jsStr=webJs, sourceRegex=…)`：
/// - `sourceRegex`：无头嗅探 HTML/正文中匹配的 URL（近似 `SnifferWebClient.onLoadResource`）；
///   Flutter 已订阅时优先 DOM 嗅探（`webViewGetSource`）
/// - `webJs`：优先 DOM 通道（BackstageWebView）；失败回退无头 `@js:`
fn apply_content_web_hooks(
    body: String,
    content_rule: Option<&legado_core::models::rule::ContentRule>,
    page_url: &str,
    source_url: &str,
    js_lib: Option<&str>,
) -> String {
    let source_regex = content_rule
        .and_then(|r| r.source_regex.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let web_js = content_rule
        .and_then(|r| r.web_js.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty());

    if source_regex.is_none() && web_js.is_none() {
        return body;
    }

    // sourceRegex：DOM 嗅探优先，否则无头 URL 扫描
    if let Some(re_str) = source_regex {
        if legado_core::webview_channel::has_subscribers() {
            let req = legado_core::webview_channel::WebViewRequest {
                key: String::new(),
                action: "webViewGetSource".into(),
                html: body.clone(),
                url: page_url.to_string(),
                js: String::new(),
                source_regex: re_str.to_string(),
                override_url_regex: String::new(),
                cache_first: false,
                delay_time: 0,
                is_rule: false,
                result: String::new(),
                // B1 加法式字段：FFI 内容嗅探路径无 JS 执行上下文，
                // source_key 恒空（Kotlin 侧 is_rule=false 且 sourceKey
                // 为空 → 不注入接口，与上游非规则调用语义一致）
                source_key: String::new(),
                // B4（设计文档 §3 项 B）：按请求 URL（正文页 URL）域从
                // JS cookie store 取属域 cookie（`cookies_for_url` 口径：
                // ETLD+1 域键 + 原始串条目合并，raw 胜；无则空串）预填，
                // WebView 嗅探首请求即携带会话态
                cookie: legado_js::host_api::cookie_store::cookies_for_url(page_url),
                created_at_ms: 0,
            };
            if let Ok(hit) = legado_core::webview_channel::request_and_wait(
                req,
                legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT,
            ) {
                if !hit.trim().is_empty() && !hit.starts_with("[ERROR]") {
                    return hit;
                }
            }
        }
        if let Some(hit) = sniff_source_regex_url(&body, re_str) {
            return hit;
        }
    }

    // webJs：DOM 优先（对齐 AnalyzeUrl + BackstageWebView），再无头 QuickJS
    if let Some(js) = web_js {
        if legado_core::webview_channel::has_subscribers() {
            let req = legado_core::webview_channel::WebViewRequest {
                key: String::new(),
                action: "webView".into(),
                html: body.clone(),
                url: page_url.to_string(),
                js: js.to_string(),
                source_regex: String::new(),
                override_url_regex: String::new(),
                cache_first: false,
                delay_time: 0,
                is_rule: false,
                result: String::new(),
                // B1 加法式字段：FFI 内容嗅探路径无 JS 执行上下文，
                // source_key 恒空
                source_key: String::new(),
                // B4（设计文档 §3 项 B）：按请求 URL（正文页 URL）域从
                // JS cookie store 取属域 cookie（`cookies_for_url` 口径）
                // 预填——webJs DOM 通道首请求即携带会话态
                cookie: legado_js::host_api::cookie_store::cookies_for_url(page_url),
                created_at_ms: 0,
            };
            if let Ok(out) = legado_core::webview_channel::request_and_wait(
                req,
                legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT,
            ) {
                if !out.trim().is_empty() && !out.starts_with("[ERROR]") {
                    return out;
                }
            }
        }
        // P2-9 ①：src = 正文响应体（见 bind_orig_src 注释）
        let body_src_json = serde_json::to_string(&body).unwrap_or_default();
        let analyzer =
            construct_analyzer_with_js_lib(body.clone(), page_url.to_string(), source_url, js_lib)
                .with_js_binding("src", &body_src_json);
        match analyzer.get_string(&format!("@js:{js}")) {
            Ok(out) if !out.trim().is_empty() => return out,
            Ok(_) => {}
            Err(e) => eprintln!("[web_book] contentRule.webJs 执行失败（回退原文）: {e}"),
        }
    }

    body
}

/// 从 HTML/文本中嗅探匹配 sourceRegex 的 URL
fn sniff_source_regex_url(body: &str, source_regex: &str) -> Option<String> {
    let re = regex::Regex::new(source_regex).ok()?;
    // 1) 整段 body 即 URL
    let trimmed = body.trim();
    if !trimmed.contains('<') && re.is_match(trimmed) {
        return Some(trimmed.to_string());
    }
    // 2) 引号内 URL / src|href 属性
    let url_re = regex::Regex::new(
        r#"(?i)(?:src|href|url)\s*=\s*["']([^"']+)["']|["'](https?://[^"']+)["']"#,
    )
    .ok()?;
    for cap in url_re.captures_iter(body) {
        let candidate = cap
            .get(1)
            .or_else(|| cap.get(2))
            .map(|m| m.as_str())
            .unwrap_or("");
        if !candidate.is_empty() && re.is_match(candidate) {
            return Some(candidate.to_string());
        }
    }
    // 3) 裸 http(s) 子串
    let bare = regex::Regex::new(r#"https?://[^\s"'<>]+"#).ok()?;
    for m in bare.find_iter(body) {
        let u = m.as_str().trim_end_matches([')', ']', ',', ';']);
        if re.is_match(u) {
            return Some(u.to_string());
        }
    }
    None
}

/// 构建 WebBookEngine（使用真实 HTTP + 规则解析实现）
/// [T4 | RuleDataInterface/AnalyzeRule.putVariable] 变量表合并：`overlay`
/// （章节级）同名键覆盖 `base`（书级），对齐原版 getVariable 的
/// chapter → book 级联优先级。两侧均空/均非 JSON 对象 → None。
pub fn merge_variables_json(base: Option<&str>, overlay: Option<&str>) -> Option<String> {
    let mut map = serde_json::Map::new();
    for src in [base, overlay] {
        if let Some(s) = src.map(str::trim).filter(|v| !v.is_empty()) {
            if let Ok(serde_json::Value::Object(m)) = serde_json::from_str::<serde_json::Value>(s) {
                for (k, v) in m {
                    map.insert(k, v);
                }
            }
        }
    }
    if map.is_empty() {
        None
    } else {
        Some(serde_json::Value::Object(map).to_string())
    }
}

/// [T4 | AnalyzeUrl.kt:412-413] 章节 variable JSON → AnalyzeUrl 变量表
/// （值统一字符串化；非 JSON 对象容忍为空表）。章节 URL 模板/请求选项中的
/// `{{key}}` 取自该表，空表会使翻页 token 类变量无法展开。
pub fn chapter_url_variables(variable: Option<&str>) -> std::collections::HashMap<String, String> {
    let mut map = std::collections::HashMap::new();
    if let Some(s) = variable.map(str::trim).filter(|v| !v.is_empty()) {
        if let Ok(serde_json::Value::Object(m)) = serde_json::from_str::<serde_json::Value>(s) {
            for (k, v) in m {
                let val = match v {
                    serde_json::Value::String(t) => t,
                    other => other.to_string(),
                };
                map.insert(k, val);
            }
        }
    }
    map
}

/// 构建 WebBookEngine（注入式；宿主负责提供 deps 并驱动 runtime）
pub fn build_engine(deps: FetcherDeps) -> WebBookEngine<RealBookSourceFetcher> {
    WebBookEngine::new(RealBookSourceFetcher::with_deps(deps))
}

/// 缺口① nextContentUrl 分页最大页数保护（审计 2026-08-06，加法式）
///
/// Kotlin 原版无显式上限（依赖 nextUrl 重复/空终止），
/// Rust 轨加法式加固以防恶意/异常规则导致死循环。
const MAX_CONTENT_PAGES: usize = 99;

// ─── 目录（nextTocUrl）分页性能专项 2026-09-24 ─────────────────────────────
//
// 换源后重载 ≈10 分钟根因：串行 nextTocUrl 链总耗时 ≈ 页数 × 每页站点延迟
// （回环 mock 实测每页「我方成本」仅 12~19ms，站点延迟占比 ≈100%）。以下
// 常量/状态用于对齐上游语义并消除失控放大：
//
// - MAX_TOC_PAGES：串行目录链总页数上限（含首抓页）。上游仅靠 visited 去重
//   判停，每页 next 都是新 URL 的「失控链」会无限抓取；512 页 × 每页 100 章
//   = 5.1 万章，远超真实目录，截断保护。
// - TOC_PAGE_CONCURRENCY：并行拉页（nextTocUrl 展开 >1 页）并发上限，对齐
//   上游 `AppConfig.threadCount` 默认 32（原 `join_all` 无界）。
//
// 注（裁决 2 | 2026-11-16）：原 `TOC_FETCH_EPOCHS` 跨调用取消机制已移除。
// 上游 `WebBook.getChapterList` 每次调用是独立协程，`ensureActive()` 只检查
// 自身是否被取消，不会被同一本书的另一路刷新或换源取消抢占；因此本链只受
// 上述页数上限与 visited 去重约束，两路并发刷新各自跑完、后写者胜。
const MAX_TOC_PAGES: usize = 512;
const TOC_PAGE_CONCURRENCY: usize = 32;

/// 解析单页正文，返回（净化后正文，下一页 URL 列表）
///
/// 缺口① nextContentUrl 分页（审计 2026-08-06，加法式）：
/// 对标 Kotlin `BookContent.analyzeContent`（私有重载）单页处理：
/// - 正文规则提取 + HtmlFormatter 净化管线（音视频源跳过格式化）
/// - next_url_rule 非空时解析下一页 URL 列表（对标 Kotlin
///   `analyzeRule.getStringList(nextUrlRule, isUrl = true)`），并基于本页 URL 绝对化
///
/// 无 jsLib 版本（测试与旧调用兼容；生产正文解析走
/// [`parse_content_page_with_js_lib`] 注入书源 jsLib）
#[cfg(test)]
fn parse_content_page(
    body: String,
    content_rule_str: &str,
    next_url_rule: &str,
    page_url: &str,
    source_url: &str,
    is_media: bool,
) -> (String, Vec<String>) {
    parse_content_page_with_js_lib(
        body,
        content_rule_str,
        next_url_rule,
        page_url,
        source_url,
        is_media,
        None,
        None,
    )
}

/// [UI-fix 2026-08-10 | Reasonix] 正文解析注入书源 jsLib：漫画/视频/音频源
/// ruleContent 常以 `<js>`/`@js:` 引用 jsLib 定义的函数（Reload/getHosts 等），
/// 此前不注入 → 正文 JS 抛错 → 正文为空（「搜到书但正文图片不显示/无法播放」）。
#[cfg(test)]
#[allow(clippy::too_many_arguments)] // #[cfg(test)] helper：参数集与相邻生产函数 parse_content_page_with_bindings 对齐（该函数已同款 allow），不拆结构体
fn parse_content_page_with_js_lib(
    body: String,
    content_rule_str: &str,
    next_url_rule: &str,
    page_url: &str,
    source_url: &str,
    is_media: bool,
    js_lib: Option<&str>,
    chapter_title: Option<&str>,
) -> (String, Vec<String>) {
    parse_content_page_with_bindings(
        body,
        content_rule_str,
        next_url_rule,
        page_url,
        None,
        source_url,
        is_media,
        js_lib,
        None, // setup_script：测试/旧调用无书源上下文
        chapter_title,
        None,
        None,
        None, // chapter_variable_json：测试/旧调用无章节变量
        None, // book_meta：测试/旧调用无 book 元信息（降级空 name 字面量）
    )
}

/// 正文解析（可注入 chapter.index / book.totalChapterNum）
///
/// 神漫画等内容规则依赖：
/// `index=parseInt(chapter.index); num=parseInt(book.totalChapterNum);`
/// 此前仅注入 title → ReferenceError/NaN → 正文空。— Reasonix
///
/// `source_tag`：JS 引擎的书源作用域标识（一般为 `book_source_url`）。分页
/// 正文（第 2..N 页）没有完整 [`BookSource`]，但脚本里的文件 API
/// （`downloadFile` / `cacheFile` / `getTxtInFolder`）仍须落在**本源**沙箱
/// 子目录——空 tag 会落 `_shared`，导致同一书源首页与后续页行为不一致，
/// 且所有书源的分页 JS 共用 `_shared`（P2-1）。调用方总是传当前书源 URL。
#[allow(clippy::too_many_arguments)] // 分页解析参数集与 Kotlin analyzeContent 对齐，暂不拆结构体
fn parse_content_page_with_bindings(
    body: String,
    content_rule_str: &str,
    next_url_rule: &str,
    page_url: &str,
    source: Option<&BookSource>,
    source_tag: &str,
    is_media: bool,
    js_lib: Option<&str>,
    setup_script: Option<String>,
    chapter_title: Option<&str>,
    chapter_index: Option<i32>,
    book_total_chapter_num: Option<i32>,
    chapter_variable_json: Option<&str>,
    book_meta: Option<&BookMeta>,
) -> (String, Vec<String>) {
    // 书山等聚合源正文规则依赖书源上下文（getSecretKey → source.getLoginHeader、
    // getServerHost/deviceType → jsLib）与 header 规则注入（java.ajax 携带
    // X-Novel-Token/X-Api-Key）；construct_analyzer_with_js_lib 仅有 jsLib 无
    // setup → source 绑定为 URL 字符串 → getSecretKey 取不到 loginHeader →
    // X-Api-Key 空 → 正文密文。— 书山正文修复（2026-08-17）
    let js_lib_sanitized = js_lib.map(sanitize_js_lib_for_quickjs);
    // P2-9 ①：src = 正文响应体（先序列化再 move 进构造器，见 bind_orig_src 注释）
    let body_src_json = serde_json::to_string(&body).unwrap_or_default();
    let mut analyzer = if let Some(src) = source {
        construct_analyzer_with_source_context(
            body,
            page_url.to_string(),
            &src.book_source_url,
            js_lib_sanitized.as_deref(),
            setup_script,
        )
    } else {
        // 无完整 BookSource（分页第 2..N 页 / 测试）：仅 jsLib，但**必须**带
        // 书源 tag——空 tag 会让引擎绑定空作用域，文件 API 落 `_shared`，
        // 跨源可互相窥视且同源首页/后续页落盘目录不一致（P2-1）。
        construct_analyzer_with_js_lib(
            body,
            page_url.to_string(),
            source_tag,
            js_lib_sanitized.as_deref(),
        )
    };
    // 注入原版 evalJS bindings：chapter/title/book（result/src/baseUrl 由
    // AnalyzeRule.execute_js_rule 自动注入）——漫画/视频书源正文 JS 依赖这些变量
    // （如 `chapter.title`、`chapter.index`、`book.totalChapterNum`）。
    let title = chapter_title.unwrap_or("");
    let t_json = serde_json::to_string(title).unwrap_or_else(|_| "\"\"".to_string());
    let idx = chapter_index.unwrap_or(0);
    analyzer = analyzer
        .with_js_binding(
            "chapter",
            &format!("{{\"title\": {t_json}, \"index\": {idx}}}"),
        )
        .with_js_binding("title", &t_json);
    // P2-9 ②：meta 命中时 `book` 绑定扩面为 IIFE 对象（字段 + 方法）；
    // 未命中保留既有空 name 字面量（不破坏未走详情/目录阶段的源）
    // P2-11 ①：type 初值 = 书源 BookType 位标志；无书源上下文（测试/分页
    // 降级）时按 TEXT(8) 兜底（与 book_type_of_source 默认分支一致）
    let total = book_total_chapter_num.unwrap_or(0);
    let book_type = source
        .map(|s| book_type_of_source(s.book_source_type))
        .unwrap_or(crate::book_type::TEXT);
    analyzer = analyzer.with_js_binding(
        "book",
        &book_binding_expr(book_meta, "", total, true, book_type),
    );
    // P2-9 ①：src = 正文响应体（见 bind_orig_src 注释）
    analyzer = analyzer.with_js_binding("src", &body_src_json);
    // 种子章节 @put 变量（对齐 AnalyzeRule.setChapter → getVariable）
    if let Some(vars) = chapter_variable_json {
        analyzer.seed_variables_json(vars);
    }

    let raw_content = if content_rule_str.is_empty() {
        analyzer.content().to_string()
    } else {
        analyzer.get_string(content_rule_str).unwrap_or_default()
    };

    // 正文净化管线（对标 Kotlin BookContent.analyzeContent）
    let content = if is_media {
        // 视频/音频：跳过 HTML 净化（MPD XML 以 `<` 开头，format_keep_img 会剥标签破坏清单）。
        // 轻量接通 VideoPlayerState::normalize_content：空正文对齐 ContentEmptyException；
        // Url vs Mpd 分类仍返回原文 String（保持 FFI 契约），UI 播放前应再调
        // `VideoPlayerState::normalize_content` / `is_mpd_content` 写临时文件；
        // 相对 URL 绝对化由 UI 轨处理（本处不改视频卷/弹幕核心）。
        match legado_core::video_state::VideoPlayerState::normalize_content(&raw_content) {
            None => String::new(),
            Some(legado_core::video_state::VideoContent::Mpd(_))
            | Some(legado_core::video_state::VideoContent::Url(_)) => raw_content,
        }
    } else {
        // HtmlFormatter.formatKeepImg（保留 img 标签 + 按本页 URL 绝对化）
        let cleaned = legado_core::html_formatter::format_keep_img(&raw_content, page_url);
        // unescapeHtml4（实体反转义）
        legado_core::html_formatter::unescape_html4(&cleaned)
    };

    // 解析下一页 URL 规则
    let next_urls = if next_url_rule.is_empty() {
        Vec::new()
    } else {
        analyzer
            .get_strings(next_url_rule)
            .unwrap_or_default()
            .into_iter()
            .map(|u| u.trim().to_string())
            .filter(|u| !u.is_empty())
            .map(|u| AnalyzeUrl::get_absolute_url(page_url, &u))
            .collect()
    };

    (content, next_urls)
}

// ─── [B-6] 正文分页「命中下一章 URL 即截断」（上游 BookContent.kt:76-80）──
//
/// URL 尾段（去掉 query/fragment 后最后一段），如
/// "https://x/chap/8_2.html?q=1" → "8_2.html"
fn url_leaf_segment(url: &str) -> &str {
    let path = url.split(['?', '#']).next().unwrap_or(url);
    path.rsplit('/').next().unwrap_or(path)
}

/// 字符串中第一段连续 ASCII 数字（以字符串返回便于直接比较）
fn first_digit_run(s: &str) -> Option<String> {
    let mut run = String::new();
    for ch in s.chars() {
        if ch.is_ascii_digit() {
            run.push(ch);
        } else if !run.is_empty() {
            break;
        }
    }
    (!run.is_empty()).then_some(run)
}

/// 尾段文件名主干是否纯数字（"8.html" → true，"8_2.html" → false）
fn is_bare_digit_leaf(leaf: &str) -> bool {
    let stem = leaf.rsplit_once('.').map(|(stem, _)| stem).unwrap_or(leaf);
    !stem.is_empty() && stem.bytes().all(|b| b.is_ascii_digit())
}

/// [B-6] 保守 URL 形态启发式：registry（目录登记的下一章 URL）未命中时
/// 兜底判定候选是否「下一章」。只判证据充分的形态，宁漏勿误截：
/// - 章节与候选尾段首段数字相同 → 同章分页（/chap/1.html → /chap/1_2.html）；
/// - 尚无已抓页证据（首个候选）→ 继续；
/// - 末页尾段纯数字（/p/5.html）→ 章号式分页（/p/0.html → /p/1.html），继续；
/// - 仅当「末页为带后缀页（如 8_2.html）+ 章节/候选尾段均纯数字 + 数字
///   不同」判为下一章（/chap/8.html → /chap/8_2.html → /chap/9.html）。
fn pagination_truncation_heuristic(
    chapter_url: &str,
    candidate: &str,
    last_fetched_page: Option<&str>,
) -> bool {
    let c_num = first_digit_run(url_leaf_segment(chapter_url));
    let n_num = first_digit_run(url_leaf_segment(candidate));
    let (Some(c), Some(n)) = (c_num.as_deref(), n_num.as_deref()) else {
        return false;
    };
    if c == n {
        return false;
    }
    let Some(last) = last_fetched_page else {
        return false;
    };
    if is_bare_digit_leaf(url_leaf_segment(last)) {
        return false;
    }
    is_bare_digit_leaf(url_leaf_segment(chapter_url))
        && is_bare_digit_leaf(url_leaf_segment(candidate))
}

/// [B-6] 正文分页截断判定：候选 URL 命中下一章 → 停止串行分页（上游
/// BookContent.kt:76-80 `mNextChapterUrl`，仅串行单 next 分支；多 URL
/// 分支与上游一致不截断）。
///
/// 精确通道优先：目录阶段登记的下一章 URL（[`lookup_next_chapter_url`]）
/// 命中时做**精确相等**判定（登记缺失/已淘汰才回退启发式）。
fn should_stop_at_next_chapter(
    source_url: &str,
    chapter_url: &str,
    candidate: &str,
    last_fetched_page: Option<&str>,
) -> bool {
    if let Some(next_chapter) = lookup_next_chapter_url(source_url, chapter_url) {
        return candidate == next_chapter;
    }
    pagination_truncation_heuristic(chapter_url, candidate, last_fetched_page)
}

/// nextContentUrl 分页循环（抓取后续页并按页拼接）
///
/// 缺口① nextContentUrl 分页（审计 2026-08-06，加法式），对标 Kotlin
/// `BookContent.analyzeContent` 分页循环：
/// - 单个下一页 URL：串行循环直到为空/重复（对标 `while (nextUrl.isNotEmpty()
///   && !nextUrlList.contains(nextUrl))`）
/// - [B-6] 串行分支每页边界判定「命中下一章 URL 即截断」（上游
///   BookContent.kt:76-80；registry 精确通道 + URL 形态保守启发式兜底）
/// - 多个下一页 URL：逐页抓取且不再继续分页（对标原版并发分支
///   `getNextPageUrl = false`，此处降级串行）
/// - 防死循环保护：已访问 URL 去重（含首章 URL）+ 最大页数上限
///
/// `fetch_page` 可注入，便于单测以脚本化响应验证多页拼接（不走真实网络）。
#[allow(clippy::too_many_arguments)] // 分页抓取参数集与正文解析链对齐，暂不拆结构体
async fn fetch_paginated_content<F, Fut>(
    first_content: String,
    next_urls: Vec<String>,
    chapter_url: &str,
    source_url: &str,
    content_rule_str: &str,
    next_url_rule: &str,
    is_media: bool,
    js_lib: Option<&str>,
    setup_script: Option<String>,
    chapter_title: Option<&str>,
    chapter_index: Option<i32>,
    book_total_chapter_num: Option<i32>,
    chapter_variable_json: Option<&str>,
    book_meta: Option<&BookMeta>,
    mut fetch_page: F,
) -> String
where
    F: FnMut(String) -> Fut,
    Fut: std::future::Future<Output = LegadoResult<String>>,
{
    let mut content_list = vec![first_content];

    if !next_url_rule.is_empty() && !next_urls.is_empty() {
        let mut visited = std::collections::HashSet::new();
        visited.insert(chapter_url.to_string());

        if next_urls.len() > 1 {
            // 对标 Kotlin `contentData.second.size > 1` 分支：仅解析正文，不递归分页
            for raw_url in next_urls {
                if content_list.len() >= MAX_CONTENT_PAGES {
                    break;
                }
                if !visited.insert(raw_url.clone()) {
                    continue;
                }
                match fetch_page(raw_url.clone()).await {
                    Ok(next_body) => {
                        let (page_content, _) = parse_content_page_with_bindings(
                            next_body,
                            content_rule_str,
                            "", // getNextPageUrl = false
                            &raw_url,
                            None,
                            source_url,
                            is_media,
                            js_lib,
                            setup_script.clone(),
                            chapter_title,
                            chapter_index,
                            book_total_chapter_num,
                            chapter_variable_json,
                            book_meta,
                        );
                        content_list.push(page_content);
                    }
                    Err(e) => {
                        eprintln!("[web_book] 分页正文抓取失败 {raw_url}: {e}");
                    }
                }
            }
        } else {
            let mut next_url = next_urls.into_iter().next().unwrap_or_default();
            // [B-6] 最近一次成功抓取的页 URL：截断判定的证据（首个候选无
            // 已抓页证据不截断；末页尾段纯数字 = 章号式分页不截断）
            let mut last_fetched_page: Option<String> = None;
            while !next_url.is_empty()
                && visited.insert(next_url.clone())
                && content_list.len() < MAX_CONTENT_PAGES
            {
                // [B-6] 命中下一章 URL 的截断判定（上游 BookContent.kt:76-80
                // mNextChapterUrl）：本章末页的「下一页」链接指向下一章时在此
                // 截断，否则下一章正文会按页混入本章（红态证据：
                // red_pagination_follows_into_next_chapter，沿链最多 99 页）。
                // 精确通道（目录登记 registry）优先，未命中回退保守启发式。
                if should_stop_at_next_chapter(
                    source_url,
                    chapter_url,
                    &next_url,
                    last_fetched_page.as_deref(),
                ) {
                    break;
                }
                let next_body = match fetch_page(next_url.clone()).await {
                    Ok(b) => b,
                    Err(e) => {
                        eprintln!("[web_book] 分页正文抓取失败 {next_url}: {e}");
                        break;
                    }
                };
                let (page_content, following) = parse_content_page_with_bindings(
                    next_body,
                    content_rule_str,
                    next_url_rule,
                    &next_url,
                    None,
                    source_url,
                    is_media,
                    js_lib,
                    setup_script.clone(),
                    chapter_title,
                    chapter_index,
                    book_total_chapter_num,
                    chapter_variable_json,
                    book_meta,
                );
                content_list.push(page_content);
                // [B-6] 记录本页 URL，作为下一页边界的截断判定证据
                last_fetched_page = Some(next_url.clone());
                // 仅在获得单个下一页时继续串行（对标 Kotlin size==1 分支）；
                // 「命中下一章即截断」判定见循环顶部（[B-6]）
                next_url = if following.len() == 1 {
                    following.into_iter().next().unwrap_or_default()
                } else {
                    String::new()
                };
            }
        }
    }

    // 按页拼接（对标 Kotlin `contentList.joinToString("\n")`）
    content_list.join("\n")
}

// ─── R1 subContent 副内容（Task #134） ──────────────────────────────────────

/// R1 副内容提取与二次请求（Task #134）
///
/// 对标 Kotlin `BookContent.kt` L128-165 的 subContent 处理：
/// - 在首页 analyzer 上以 subContent 规则提取原始副内容
///   （对标 `analyzeRule.getString(subContentRule)`）；
/// - 提取结果 trim 后以 http 开头（不区分大小写，对标
///   `it.startsWith("http", true)`）：发起二次 HTTP 请求取响应体作为副内容；
/// - 否则直接以规则提取结果作为副内容。
/// - 对标 Kotlin `runCatching`：任何失败仅记日志，不影响主正文返回。
///
/// 对齐差异说明：提取逻辑对齐原版；是否拼进正文由调用方按 `is_media`
/// 决定（见 [merge_sub_content_into_body]）。另原版 isOnLineTxt 跳过 http
/// 二次请求，此处统一执行二次请求判定。
/// P1-2：`ruleContent.title` 标题规则链（逐条对标 Kotlin BookContent.kt:171-196）
///
/// 首页响应体上求值标题规则；结果非空时经 [`img_regex`]（AppPattern.imgRegex
/// 逐字移植）解构：
/// - 命中 → 段评图 img_url = group2；标题覆盖值 = group1 余量（group1 为空
///   则保留原章节标题，等价于不覆盖 → 返回 None）
/// - 未命中 → 标题覆盖值 = 规则结果原值
///
/// 规则求值失败或结果为空白 → (None, None)（对齐原版 runCatching +
/// isNullOrBlank 守卫：标题链失败不阻断正文返回）
#[allow(clippy::too_many_arguments)]
fn apply_content_title_rule(
    page_body: &str,
    title_rule: &str,
    chapter_url: &str,
    source_url: &str,
    js_lib: Option<&str>,
    chapter_title: &str,
    chapter_index: i32,
    total_chapter_num: i32,
    book_meta: Option<&BookMeta>,
) -> (Option<String>, Option<String>) {
    // P2-9 ①：src = 首页响应体（先序列化再进绑定，与既有注释口径一致）
    let page_src_json = serde_json::to_string(page_body).unwrap_or_default();
    let mut analyzer = construct_analyzer_with_js_lib(
        page_body.to_string(),
        chapter_url.to_string(),
        source_url,
        js_lib,
    );
    // 注入 chapter/title/book 绑定（对齐原版 analyzeRule.setChapter(bookChapter)：
    // 标题规则可引用 chapter.title / chapter.index / book.*；book 绑定走
    // book_binding_expr 同一构造点，meta 命中 → IIFE 扩面）
    let t_json = serde_json::to_string(chapter_title).unwrap_or_default();
    analyzer = analyzer
        .with_js_binding(
            "chapter",
            &format!("{{\"title\": {t_json}, \"index\": {chapter_index}}}"),
        )
        .with_js_binding("title", &t_json)
        .with_js_binding("src", &page_src_json)
        .with_js_binding(
            "book",
            &book_binding_expr(
                book_meta,
                "",
                total_chapter_num,
                true,
                crate::book_type::TEXT,
            ),
        );

    let Ok(parsed) = analyzer.get_string(title_rule) else {
        return (None, None);
    };
    if parsed.trim().is_empty() {
        return (None, None);
    }
    match img_regex().captures(&parsed) {
        Some(c) => {
            let g1 = c.get(1).map(|m| m.as_str()).unwrap_or_default();
            let g2 = c.get(2).map(|m| m.as_str().to_string()).unwrap_or_default();
            // group1 空 → 保留原章节标题（原版 title = bookChapter.title，等价不覆盖）
            let title = if g1.is_empty() {
                None
            } else {
                Some(g1.to_string())
            };
            (title, Some(g2))
        }
        None => (Some(parsed), None),
    }
}

async fn fetch_sub_content<F, Fut>(
    page_body: String,
    sub_rule: &str,
    page_url: &str,
    source_url: &str,
    js_lib: Option<&str>,
    fetch: F,
) -> Option<String>
where
    F: FnOnce(String) -> Fut,
    Fut: std::future::Future<Output = LegadoResult<String>>,
{
    // P2-9 ①：src = 二次请求响应体（先序列化再 move 进构造器）
    let page_src_json = serde_json::to_string(&page_body).unwrap_or_default();
    let analyzer =
        construct_analyzer_with_js_lib(page_body, page_url.to_string(), source_url, js_lib)
            .with_js_binding("src", &page_src_json);
    let raw = match eval_rule_string(&analyzer, sub_rule) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("[web_book] subContent 规则解析失败（已忽略）: {e}");
            return None;
        }
    };
    let raw = raw.trim();
    if raw.is_empty() {
        return None;
    }
    if raw.to_ascii_lowercase().starts_with("http") {
        // 对标 Kotlin AnalyzeUrl(mUrl = it).getStrResponseAwait().body
        match fetch(raw.to_string()).await {
            Ok(body) => Some(body),
            Err(e) => {
                eprintln!("[web_book] subContent 二次请求失败（已忽略）: {e}");
                None
            }
        }
    } else {
        Some(raw.to_string())
    }
}

/// 副内容是否写入正文（对标 BookContent.kt L128-165）
///
/// - 文本：拼进 contentList（此处简化为追加）
/// - 音频/视频：原版 putLyric / putDanmaku，**禁止**拼进播放链接正文
fn merge_sub_content_into_body(content: &mut String, sub: &str, is_media: bool) {
    if is_media || sub.is_empty() {
        return;
    }
    content.push('\n');
    content.push_str(sub);
}

// ─── R2 replaceRegex 全文替换（Task #134） ──────────────────────────────────

/// R2 正文全文替换（Task #134），对标 Kotlin `BookContent.kt` L166-175：
/// 1. replaceRegex 非空时先按换行拆分、逐行 trim 再拼回
///    （对标 `contentStr.split(AppPattern.LFRegex).joinToString("\n") { it.trim() }`）；
/// 2. 以拼接后正文为内容执行替换规则
///    （对标 `analyzeRule.getString(replaceRegex, contentStr)`）。
///
/// 对齐差异说明：原版 isOnLineTxt 书籍替换后每行前缀全角空格缩进
/// （`"　　$it"`），Rust 侧 FFI 无状态签名无书籍类型上下文，未实现该缩进。
fn apply_content_replace_regex(
    content: String,
    replace_regex: &str,
    base_url: &str,
    source_url: &str,
    js_lib: Option<&str>,
) -> LegadoResult<String> {
    let trimmed = content
        .split('\n')
        .map(|line| line.trim())
        .collect::<Vec<_>>()
        .join("\n");
    // P2-9 ①：src = 拼接后正文（先序列化再 move 进构造器）
    let trimmed_src_json = serde_json::to_string(&trimmed).unwrap_or_default();
    let analyzer =
        construct_analyzer_with_js_lib(trimmed, base_url.to_string(), source_url, js_lib)
            .with_js_binding("src", &trimmed_src_json);
    eval_rule_string(&analyzer, replace_regex)
}

/// 拆分 Kotlin SourceRule 的 `##` 替换语法（对标 AnalyzeRule.makeUpRule L819-829）：
/// `rule##replaceRegex##replacement##第四段(仅存在即置 replaceFirst=true)`。
/// 返回（基础规则，可选替换三元组）。
///
/// [B/P1-1 | 台账 0917] `{{…}}` 参数内的 `##` 属于参数内层规则（上游
/// makeUpRule 只在参数回填**之后**才 `split("##")`）：顶层拆分**跳过**落在
/// 已闭合 `{{…}}` 跨度内的 `##` 位置（与解析器 `split_hash_replace` 共用
/// `legado_parser::split_top_level_hash`，两入口一致）——旧的「全部 `##` 都
/// 在跨度内才不拆」全有或全无守卫在混合形态（跨度内 + 跨度外 `##`）下
/// 放弃整个拆分 → 半截垃圾。跨度内 `##` 随基础规则原样交给解析器，由其
/// 模板路径完成参数回填与内层 `##` 替换。
pub fn split_rule_replace_parts(rule: &str) -> (&str, Option<(&str, &str, bool)>) {
    let parts = legado_parser::split_top_level_hash(rule, usize::MAX);
    let base = parts.first().copied().unwrap_or("").trim();
    if parts.len() <= 1 {
        return (base, None);
    }
    let pattern = parts.get(1).copied().unwrap_or("");
    let replacement = parts.get(2).copied().unwrap_or("");
    let replace_first = parts.len() > 3;
    (base, Some((pattern, replacement, replace_first)))
}

/// 执行规则字符串并应用 `##` 替换部分
///
/// 对标 Kotlin `AnalyzeRule.getString` + `SourceRule.replaceRegex` 组合语义：
/// - 空规则：直接返回空串，**不回退当前内容**（对齐 `AnalyzeRule.kt:299-301`
///   的 `if (ruleStr.isNullOrEmpty()) return ""`）；修复前会走下方「基础规则
///   为空 → 当前内容」分支，把元素外层 HTML/整页文本当作字段值（搜索
///   name/author/bookUrl/coverUrl 等同类空规则问题）；
/// - 基础规则为空但整条规则非空：直接以当前内容为替换对象（`##` 纯替换
///   规则场景，如 `##广告##`）；
/// - 基础规则非空：先按规则提取，再对提取结果应用替换；
/// - 替换部分：`apply_regex_replace`（对标 AnalyzeRule.replaceRegex L539-563）。
pub fn eval_rule_string(analyzer: &legado_parser::AnalyzeRule, rule: &str) -> LegadoResult<String> {
    if rule.is_empty() {
        return Ok(String::new());
    }
    let (base_rule, replace) = split_rule_replace_parts(rule);
    let mut result = if base_rule.is_empty() {
        analyzer.content().to_string()
    } else {
        analyzer.get_string(base_rule)?
    };
    if let Some((pattern, replacement, replace_first)) = replace {
        result = apply_regex_replace(&result, pattern, replacement, replace_first);
    }
    Ok(result)
}

/// 正则替换（对标 Kotlin `AnalyzeRule.replaceRegex` L541-565）：
/// - replaceFirst 分支（`##match##replace##第四段`）：仅取首个匹配段文本做替换后返回
///   （对标 L548-555 `matcher.group(0).replaceFirst(regex, replacement)`）；
///   **无匹配时上游 L553-555 返回 `""`**（`else -> ""`）——本入口与解析器
///   `apply_hash_replace`（P1-2 收敛语义，见其注释）及锁定测试
///   `test_apply_regex_replace_replace_first` 三方一致；
/// - 全文替换分支：`result.replace(regex, replacement)`，replacement 支持 `$1` 捕获组引用；
/// - 正则非法/编译失败（含病态 pattern 栈溢出防护 compile_regex_safe）时降级字面量替换
///   （对标 L563 `result.replace(replaceRegex, replacement)`；
///   replaceFirst 分支正则非法时对标 L557 直接返回 replacement）。
pub fn apply_regex_replace(
    text: &str,
    pattern: &str,
    replacement: &str,
    replace_first: bool,
) -> String {
    match compile_regex_safe(pattern) {
        Some(re) => {
            if replace_first {
                match re.find(text) {
                    Some(m) => re
                        .replacen(&text[m.start()..m.end()], 1, replacement)
                        .into_owned(),
                    None => String::new(),
                }
            } else {
                re.replace_all(text, replacement).into_owned()
            }
        }
        None => {
            if replace_first {
                replacement.to_string()
            } else {
                text.replace(pattern, replacement)
            }
        }
    }
}

// ─── 规则路径增强辅助函数（B1-B3） ─────────────────────────────

/// 提取可选字段：规则为空或解析结果为空时返回 None
///
/// 规则经 `eval_rule_string` 执行，支持 Kotlin SourceRule 的 `##` 替换语法。
fn optional_field(analyzer: &legado_parser::AnalyzeRule, rule: &str) -> Option<String> {
    if rule.is_empty() {
        return None;
    }
    let v = eval_rule_string(analyzer, rule).unwrap_or_default();
    if v.is_empty() {
        None
    } else {
        Some(v)
    }
}

/// 判断 URL 是否命中 bookUrlPattern 正则（对标 Kotlin `baseUrl.matches(it.toRegex())`）
///
/// Kotlin `String.matches(regex)` 要求整个字符串匹配正则，等价于将书源正则
/// 锚定为 `^(?:pattern)$`；Rust `Regex::is_match` 是部分匹配（find 语义），
/// 会把 `m.qibuge.com/s.php` 误判为命中 `(https?://)?(www.)?m.qibuge.com`
/// 而错误进入"详情页直连"分支，导致搜索结果页被当详情页解析 → 搜索 0 结果。
/// 修复：锚定后全匹配（与 Kotlin matches 语义一致）。
///
/// [C7 审查 P1-2] **lookaround 回退**：Rust `regex` crate 不支持 lookahead/
/// lookbehind，`compile_regex_safe` 对这类 pattern 必然编译失败 → 修复前
/// 静默返回 false，源**永不匹配**（表现为「未找到匹配书源」）。仓内真实源
/// 「📂书斋阁」的 `bookUrlPattern` 即
/// `https://www\.shuzhaige\.com/(?!e/search/).+/`（见
/// `docs/evidence/batch34b/backup_b34b.json`），而 Kotlin 原版用 JVM
/// `Pattern` 支持 lookaround，行为是**能匹配**。
///
/// 因此：`compile_regex_safe` 失败时回退 `compile_fancy_regex_safe`
/// （fancy-regex 方言，支持 lookaround；`set_book_toc_rule` 的目录规则解析
/// 已在用同一入口），两者都失败才返回 false。
pub fn matches_book_url_pattern(pattern: &str, url: &str) -> bool {
    // [C7] 走 legado_core 的锚定编译入口：长度上限按**原始 pattern** 判定，
    // 锚定包装（`^(?:` + `)$`，+6 字节）不占用户额度——修复前先拼锚再交给
    // `compile_regex_safe`，1019..=1024 字节的合法 pattern 会被误拒。
    if let Some(re) = legado_core::compile_full_match_regex_safe(pattern) {
        return re.is_match(url);
    }
    // [C7] lookaround 等 regex crate 不支持的方言：回退 fancy-regex。
    // fancy 的 `is_match` 返回 Result（运行时回溯/复杂度错误），按「不命中」
    // 处理即可，不影响主流程。
    legado_core::compile_full_match_fancy_regex_safe(pattern)
        .is_some_and(|re| re.is_match(url).unwrap_or(false))
}

/// 将 WebBookInfo 转为 WebSearchResult（详情页直连搜索项，对标 Kotlin `Book.toSearchBook()`）
fn info_to_search_result(info: WebBookInfo, source_url: &str) -> WebSearchResult {
    WebSearchResult {
        name: info.name,
        author: info.author,
        book_url: info.book_url,
        cover_url: info.cover_url,
        intro: info.intro,
        latest_chapter: info.last_chapter,
        book_type: 0, // 详情页直连：类型由书架 Book 决定 — A8
        source_url: source_url.to_string(),
        kind: info.kind,
        word_count: info.word_count,
    }
}

/// 搜索结果按 bookUrl 去重，保留首次出现顺序（对标 Kotlin `LinkedHashSet(bookList)`）
fn dedupe_by_book_url(results: Vec<WebSearchResult>) -> Vec<WebSearchResult> {
    let mut seen = std::collections::HashSet::new();
    results
        .into_iter()
        .filter(|r| seen.insert(r.book_url.clone()))
        .collect()
}

/// 章节去重（保留首次出现），去重键为 url
///
/// 对标 Kotlin `BookChapter.equals/hashCode`（基于 url）+ `LinkedHashSet(chapterList)`。
fn dedupe_first_by_url(chapters: Vec<WebChapter>) -> Vec<WebChapter> {
    let mut seen = std::collections::HashSet::new();
    chapters
        .into_iter()
        .filter(|c| seen.insert(c.url.clone()))
        .collect()
}

/// 章节去重（保留最后一次出现、保持原顺序）
///
/// 等价于 Kotlin 默认路径的 reverse→去重（保留首次）→reverse 双反转逻辑。
fn dedupe_last_by_url(chapters: Vec<WebChapter>) -> Vec<WebChapter> {
    let mut reversed = chapters;
    reversed.reverse();
    let mut deduped = dedupe_first_by_url(reversed);
    deduped.reverse();
    deduped
}

// ─── JS 书源分派辅助 ──────────────────────────────────────────────────────────

/// 将 JS 编排器搜索结果（serde_json::Value）转换为 WebSearchResult 列表
pub fn convert_js_search_results(
    values: Vec<serde_json::Value>,
    source_url: &str,
) -> Vec<WebSearchResult> {
    values
        .into_iter()
        .filter_map(|v| {
            let name = v.get("name")?.as_str()?.to_string();
            let book_url = v.get("bookUrl")?.as_str()?.to_string();
            if name.is_empty() || book_url.is_empty() {
                return None;
            }
            let author = v
                .get("author")
                .and_then(|a| a.as_str())
                .unwrap_or_default()
                .to_string();
            let cover_url = v
                .get("coverUrl")
                .and_then(|c| c.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string());
            let intro = v
                .get("intro")
                .and_then(|i| i.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string());
            let latest_chapter = v
                .get("latestChapter")
                .or_else(|| v.get("lastChapter"))
                .and_then(|l| l.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string());
            let kind = v
                .get("kind")
                .and_then(|k| k.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string());
            let word_count = v
                .get("wordCount")
                .and_then(|w| w.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string());
            Some(WebSearchResult {
                name,
                author,
                book_url,
                cover_url,
                intro,
                latest_chapter,
                source_url: source_url.to_string(),
                kind,
                word_count,
                // JS 书源类型位：脚本可显式返回 type（兼容），缺省 0 — A8
                book_type: v
                    .get("type")
                    .and_then(|t| t.as_i64())
                    .map(|t| t as i32)
                    .unwrap_or(0),
            })
        })
        .collect()
}

/// N5: 章节字数正则（对标原版 `AppPattern.wordCountRegex`：
/// `(?:^|字数[：:、]?\s*|\s+)([0-9万千百\.]{1,6}字)`，取第 1 捕获组）
fn word_count_regex() -> &'static regex::Regex {
    use std::sync::OnceLock;
    static RE: OnceLock<regex::Regex> = OnceLock::new();
    RE.get_or_init(|| {
        regex::Regex::new(r"(?:^|字数[：:、]?|\s+)([0-9万千百.]{1,6}字)").expect("wordCountRegex")
    })
}

/// 标题段评图提取正则（P1-2：逐字移植原版 `AppPattern.imgRegex`）
///
/// 原文（app/.../constant/AppPattern.kt:22）：
/// `val imgRegex = Regex("(.*)((?:data|https?):[\\s\\S]+)$")`
/// - group1 = 标题余量（末个 `data:`/`http(s):` 起点之前的文本；空则保留原章节标题）
/// - group2 = 段评图 URL（自 `data:`/`http(s):` 起至串尾）
/// - `[\s\S]` 等价跨行任意字符，`$` 锚定串尾；左右两栈均按贪婪 + 回溯优先级
///   语义（leftmost-first）求值，group1 取最长可匹配前缀
fn img_regex() -> &'static regex::Regex {
    use std::sync::OnceLock;
    static RE: OnceLock<regex::Regex> = OnceLock::new();
    RE.get_or_init(|| regex::Regex::new(r"(.*)((?:data|https?):[\s\S]+)$").expect("imgRegex"))
}

/// 目录逐章规则集（从 tocRule 预提取，供三条拉页路径共用）
struct TocChapterRules<'a> {
    /// 章名规则（ruleToc.chapterName）
    name: &'a str,
    /// 章址规则（ruleToc.chapterUrl）
    url: &'a str,
    /// VIP 标记规则（ruleToc.isVip）
    vip: &'a str,
    /// 付费标记规则（ruleToc.isPay，P2-1）
    pay: &'a str,
    /// 卷章标记规则（ruleToc.isVolume）
    volume: &'a str,
    /// 更新时间/附加信息规则（ruleToc.updateTime，info 来源）
    update_time: &'a str,
}

impl<'a> TocChapterRules<'a> {
    fn from_toc_rule(toc_rule: Option<&'a legado_core::models::rule::TocRule>) -> Self {
        Self {
            name: toc_rule
                .and_then(|r| r.chapter_name.as_deref())
                .unwrap_or(""),
            url: toc_rule
                .and_then(|r| r.chapter_url.as_deref())
                .unwrap_or(""),
            vip: toc_rule.and_then(|r| r.is_vip.as_deref()).unwrap_or(""),
            pay: toc_rule.and_then(|r| r.is_pay.as_deref()).unwrap_or(""),
            volume: toc_rule.and_then(|r| r.is_volume.as_deref()).unwrap_or(""),
            update_time: toc_rule
                .and_then(|r| r.update_time.as_deref())
                .unwrap_or(""),
        }
    }
}

/// 目录单章解析 → WebChapter 的**唯一**转换函数（P1-1/P2-3 合并串行与并发双实现）
///
/// 首抓页 / 串行后续页 / 并发分页三条路径一律经本函数，字段语义仅此一份
/// （防复发规定 1：同一数据的转换语义只允许一个实现）。逐章块对标 Kotlin
/// `BookChapterList.kt:245-259`：
/// - 章名/章址规则求值；两者皆空跳过该元素；章名空置「无标题」（存量语义）
/// - isVip/isPay/isVolume 三标记规则按 "true"/"1" 判真
/// - info = updateTime 规则值：卷章 tag = info 原文且**不**提取字数（对齐原版
///   isVolume 分支）；普通章 wordCount 正则命中时 wordCount = group1.trim()、
///   tag = info 剥离命中串后的余量（对标 `info.replaceFirst(match.value, "")`），
///   未命中 tag = info（info 恒写入 tag，含空串——对齐原版无条件 `tag = info`）
/// - 空 URL：卷章用 `title + index` 合成唯一标识；普通章回退 base（请求 URL
///   或重定向后最终 URL，由调用方决定）；非空 URL 基于 base 绝对化
///
/// `analyzer` 为调用方共享的逐章解析器（已注入 book 绑定等）；本函数仅负责
/// `setContent(元素) → 规则求值 → WebChapter 构造`，页间基准由调用方先行覆写。
fn parse_toc_chapter(
    analyzer: &mut legado_parser::AnalyzeRule,
    rules: &TocChapterRules<'_>,
    word_count_re: &regex::Regex,
    element: &str,
    index: usize,
    base_url: &str,
) -> Option<WebChapter> {
    analyzer.clear_variables();
    analyzer.set_element_content(element.to_string());

    let mut title = analyzer.get_string(rules.name).unwrap_or_default();
    let raw_url = analyzer.get_string(rules.url).unwrap_or_default();
    // 对齐原版 BookChapterList：空标题仍保留；仅标题与 URL 皆空时跳过
    if title.is_empty() && raw_url.is_empty() {
        return None;
    }
    if title.is_empty() {
        title = "无标题".to_string();
    }

    let flag_is_true = |rule: &str| -> bool {
        if rule.is_empty() {
            false
        } else {
            let v = analyzer.get_string(rule).unwrap_or_default();
            v == "true" || v == "1"
        }
    };
    let is_vip = flag_is_true(rules.vip);
    let is_pay = flag_is_true(rules.pay);
    let is_volume = flag_is_true(rules.volume);

    // info → tag / wordCount（对标 BookChapterList.kt:245-259）
    let info = if rules.update_time.is_empty() {
        String::new()
    } else {
        analyzer.get_string(rules.update_time).unwrap_or_default()
    };
    let (word_count, tag) = if is_volume {
        // 卷章：tag = info 原文，不提取字数（对齐原版 isVolume 分支）
        (None, Some(info))
    } else {
        match word_count_re.captures(&info) {
            Some(c) => {
                let word_count = c.get(1).map(|m| m.as_str().trim().to_string());
                let whole = c.get(0).map(|m| m.as_str()).unwrap_or_default();
                // 对齐 Kotlin `info.replaceFirst(match.value, "")`：剥离首个
                // 字数命中串后的余量写 tag（命中串无正则元字符，字面替换一次
                // 与正则替换等价）
                let tag = if whole.is_empty() {
                    info.clone()
                } else {
                    info.replacen(whole, "", 1)
                };
                (word_count, Some(tag))
            }
            None => (None, Some(info)),
        }
    };

    // 空 URL 回退 + 绝对化（基准 = base_url，由调用方按页语义给定）
    let url = if raw_url.is_empty() {
        if is_volume {
            format!("{title}{index}")
        } else {
            base_url.to_string()
        }
    } else {
        AnalyzeUrl::get_absolute_url(base_url, &raw_url)
    };

    Some(WebChapter {
        index: index as i32,
        title,
        url,
        is_vip,
        is_pay,
        is_volume,
        tag,
        variable: analyzer.export_variables_json(),
        word_count,
    })
}

/// 将 JS 编排器章节列表（serde_json::Value）转换为 WebChapter 列表
fn convert_js_chapters(values: Vec<serde_json::Value>) -> Vec<WebChapter> {
    values
        .into_iter()
        .enumerate()
        .map(|(i, v)| {
            let index = v
                .get("index")
                .and_then(|idx| idx.as_i64())
                .unwrap_or(i as i64) as i32;
            let title = v
                .get("title")
                .and_then(|t| t.as_str())
                .unwrap_or_default()
                .to_string();
            let url = v
                .get("url")
                .and_then(|u| u.as_str())
                .unwrap_or_default()
                .to_string();
            let is_vip = v
                .get("isVip")
                .and_then(|vip| vip.as_bool())
                .unwrap_or(false);
            // P1-1/P2-1：JS 源章节 JSON 补齐 isVolume/isPay/tag 键
            //（对齐 JsSourceMarshaller::JsChapter 字段面，camelCase 键名）
            let is_volume = v.get("isVolume").and_then(|x| x.as_bool()).unwrap_or(false);
            let is_pay = v.get("isPay").and_then(|x| x.as_bool()).unwrap_or(false);
            let tag = v
                .get("tag")
                .and_then(|x| x.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string());
            WebChapter {
                index,
                title,
                url,
                is_vip,
                is_pay,
                is_volume,
                tag,
                variable: v
                    .get("variable")
                    .and_then(|x| x.as_str())
                    .map(|s| s.to_string()),
                // N5: JS 书源章节可携带 wordCount 键
                word_count: v
                    .get("wordCount")
                    .and_then(|x| x.as_str())
                    .filter(|s| !s.is_empty())
                    .map(|s| s.to_string()),
            }
        })
        .collect()
}

/// 搜索结果列表元素提取的吞错包装（自 ffi `api/search.rs` 平移，P5 子批 2a）
///
/// 仅 `JsEngine` 类上抛；非 JS 错误维持吞错语义（空列表 → 空列表详情
/// 回退保持可达）。`pub`：ffi `api/search.rs` 对同名单做 re-export。
pub fn book_list_elements_or_default(
    result: LegadoResult<Vec<String>>,
) -> LegadoResult<Vec<String>> {
    match result {
        Ok(list) => Ok(list),
        Err(LegadoError::JsEngine(msg)) => Err(LegadoError::JsEngine(format!(
            "搜索结果列表解析失败: {msg}"
        ))),
        Err(other) => {
            eprintln!("[bookList] 非 JS 错误维持吞错语义（空列表）: {other}");
            Ok(Vec::new())
        }
    }
}

/// 构建 JS 书源编排器
///
/// 从 BookSource 的 mainJs 字段创建 JsSourceEngine 并包装为编排器。
/// quickjs 启用时使用真实 QuickJS 引擎，否则使用占位引擎。
/// mainJs 为空时返回 None（非 JS 源）。
pub fn build_js_orchestrator(
    source: &BookSource,
) -> LegadoResult<Option<JsSourceBookOrchestrator>> {
    let main_js = match source.main_js.as_deref() {
        Some(js) if !js.trim().is_empty() => js.to_string(),
        _ => return Ok(None),
    };

    let mut config = JsSourceConfig::new(source.book_source_url.clone(), main_js);
    if let Some(lib) = &source.js_lib {
        config = config.with_js_lib(lib.clone());
    }

    #[cfg(feature = "quickjs")]
    let engine = legado_js::JsSourceEngine::new_quickjs(config)?;
    #[cfg(not(feature = "quickjs"))]
    let engine = legado_js::JsSourceEngine::new_stub(config);

    Ok(Some(JsSourceBookOrchestrator::new(engine)))
}

/// 构建批量正文用的放宽预算 JS 书源编排器（[审查 B4]）
///
/// 与 [`build_js_orchestrator`] 的差异：JS 源批量分支专用——批量脚本一次
/// 求值处理整批章节，求值预算按批内章节数放宽（[`batch_eval_timeout`]：
/// 每章 30s、上限 600s，**单次求值**口径）；共享引擎预算固定（默认 5s），
/// 大章数批量直接复用必然超时、整段回退逐章下载。专用引擎走独立缓存键
/// （`legado_js::JsSourceEngine::new_quickjs_batch`），不触碰共享条目——
/// 同时运行的其他任务（单章 getContent/搜索等读写链路）不受影响。
/// 非 quickjs 构建与 [`build_js_orchestrator`] 同用占位引擎。
pub fn build_js_orchestrator_batch(
    source: &BookSource,
    chapter_count: usize,
) -> LegadoResult<Option<JsSourceBookOrchestrator>> {
    let main_js = match source.main_js.as_deref() {
        Some(js) if !js.trim().is_empty() => js.to_string(),
        _ => return Ok(None),
    };

    let mut config = JsSourceConfig::new(source.book_source_url.clone(), main_js);
    if let Some(lib) = &source.js_lib {
        config = config.with_js_lib(lib.clone());
    }

    #[cfg(feature = "quickjs")]
    let engine =
        legado_js::JsSourceEngine::new_quickjs_batch(config, batch_eval_timeout(chapter_count))?;
    #[cfg(not(feature = "quickjs"))]
    let _ = chapter_count;
    #[cfg(not(feature = "quickjs"))]
    let engine = legado_js::JsSourceEngine::new_stub(config);

    Ok(Some(JsSourceBookOrchestrator::new(engine)))
}

/// 批量脚本求值预算（[审查 B4]）：每章 30s、上限 600s 防挂死。
///
/// 口径说明（修正此前「总计不超过 600s」的过宽表述）：预算按**单次脚本
/// 求值**计算——QuickJsEngine 每次 eval 前重置预算，规则含多段 `<js>` 时
/// 每段各享同一预算，并非整批共享一份总时长。两类书源同用本预算：
/// 规则源经独立批量引擎（[`legado_js::executor::create_batch_eval_engine`]，
/// 不进进程级缓存）；JS 源经批量专用引擎
/// （[`legado_js::JsSourceEngine::new_quickjs_batch`]，独立缓存键），共享
/// 引擎默认预算（5s）不动，同时运行的其他任务不受影响。
#[cfg(feature = "quickjs")]
fn batch_eval_timeout(chapter_count: usize) -> std::time::Duration {
    std::time::Duration::from_secs(30)
        .saturating_mul(chapter_count as u32)
        .min(std::time::Duration::from_secs(600))
}

// ─── 公开 API 函数 ─────────────────────────────────────────────────────────────

/// 搜索书籍（async 入口；宿主负责 runtime 驱动）
///
/// `deps` — 宿主注入面
/// `source_json` — BookSource JSON 字符串
/// `query` — 搜索关键词
/// `page` — 页码（从 1 开始）
///
/// 返回 `WebSearchResult` JSON 数组字符串
pub async fn webbook_search(
    deps: FetcherDeps,
    source_json: &str,
    query: &str,
    page: i32,
) -> LegadoResult<String> {
    let source: BookSource = serde_json::from_str(source_json)?;
    // P2-9 ③：搜索流程入口（键 = 书源 URL；换源清全局变量表，防跨书污染）
    begin_book_flow(&format!("search:{}", source.book_source_url));

    // JS 书源分派：spawn_blocking 承载 QuickJS 阻塞执行（宿主 block_on +
    // 本处 spawn_blocking 的双层语义与下沉前一致）
    if let Some(mut orchestrator) = build_js_orchestrator(&source)? {
        let source_clone = source.clone();
        let key = query.to_string();
        let values =
            tokio::task::spawn_blocking(move || orchestrator.search(&source_clone, &key, page))
                .await
                .map_err(|e| LegadoError::Internal(format!("JS 搜索任务异常: {e}")))??;
        let results = convert_js_search_results(values, &source.book_source_url);
        return serde_json::to_string(&results).map_err(LegadoError::Serialization);
    }

    // 规则书源路径（现有逻辑不变）
    let engine = build_engine(deps);
    let results: Vec<WebSearchResult> = engine.search(&source, query, page).await?;
    serde_json::to_string(&results).map_err(LegadoError::Serialization)
}

/// 发现页首个分类书籍（书源检验「发现校验」入口，批42）
///
/// 对齐上游 `WebBook.exploreBookAwait` 的可达子集：
/// 1. 分类 URL 经 [`build_explore_url_with_setup`] 求值（`{{page}}` / `@js:` /
///    `<js>` 模板携带书源 jsLib + setup，JS 失败上抛）；
/// 2. 发起请求（复用抓取链的 header / cookie / 限流 / loginCheckJs 语义）；
/// 3. 列表规则取 `ruleExplore.bookList`，为空回退 `ruleSearch.bookList`
///    （对齐原版 `BookList.analyzeBookList` 的 `isSearch=false` 分支）；
/// 4. 返回首个解析出书名的条目；列表为空且未配置 `bookUrlPattern` 时按详情页
///    解析（对齐原版「列表为空,按详情页解析」）。
///
/// 返回 `Ok(None)` 表示请求成功但未解析出任何书籍（上游判「发现失效」）。
/// JS 书源走 `JsSourceBookOrchestrator::explore`（与 `webbook_search` 同构）。
///
/// 单一实现说明：ffi 旧 `explore_api::explore_fetch_books` 仍保留自有实现
/// （携带 infoMap 交互态与 toast 级错误文案），本函数为 server 检验路径的
/// 可达子集，后续批次收敛到同一入口（`[收敛项 B42-C1]`：与
/// `legado-server/src/legacy/source_check_api.rs` 模块登记 1、
/// `legado-ffi/src/api/explore_api.rs` 的 exploreKinds 实现同编号）。
pub async fn webbook_explore_first_book(
    deps: FetcherDeps,
    source_json: &str,
    category_url: &str,
    page: i32,
) -> LegadoResult<Option<WebSearchResult>> {
    let source: BookSource = serde_json::from_str(source_json)?;
    // 与搜索链同族的流程作用域键（防上一流程残留变量串读）
    begin_book_flow(&format!("explore:{}", source.book_source_url));

    if category_url.trim().is_empty() {
        return Err(LegadoError::Internal("发现分类 URL 为空".into()));
    }

    if let Some(mut orchestrator) = build_js_orchestrator(&source)? {
        let source_clone = source.clone();
        let url = category_url.to_string();
        let values =
            tokio::task::spawn_blocking(move || orchestrator.explore(&source_clone, &url, page))
                .await
                .map_err(|e| LegadoError::Internal(format!("JS 发现任务异常: {e}")))??;
        return Ok(convert_js_search_results(values, &source.book_source_url)
            .into_iter()
            .next());
    }

    let fetcher = RealBookSourceFetcher::with_deps(deps);
    fetcher
        .explore_first_book(&source, category_url, page)
        .await
}

impl RealBookSourceFetcher {
    /// 规则书源发现页首个分类书籍（[`webbook_explore_first_book`] 的规则路径）
    pub async fn explore_first_book(
        &self,
        source: &BookSource,
        category_url: &str,
        page: i32,
    ) -> LegadoResult<Option<WebSearchResult>> {
        self.deps.rate_limiter.acquire(source).await;

        let analyze_url = crate::js_adapter::build_explore_url_with_setup(
            category_url,
            page,
            &source.book_source_url,
            source.js_lib.as_deref(),
            self.deps.setup_script_for(source),
        )
        .map_err(|e| LegadoError::Internal(format!("发现页地址求值失败: {e}")))?;

        // 登录头仅在目标与书源同站时附加（对齐原版 `isLoginHeaderSite`）
        let headers = self.parse_source_header_set(source).for_request(
            &source.book_source_url,
            analyze_url.url(),
            None,
        );
        // 审查修正（2026-12-27）：发现请求 book_meta 传 None——上游
        // WebBook.kt:142 发现 AnalyzeUrl 传 ruleData=RuleData()（非 Book）→
        // bodyJs `book` 为 null，同口径
        let fetched = self
            .fetch_page(
                &analyze_url,
                headers.as_ref(),
                Some(source),
                None,
                None,
                None,
            )
            .await?;
        // loginCheckJs：未登录上抛，交由调用方按「发现请求失败」处理
        let login = Self::execute_login_check(
            source,
            &fetched.body,
            &fetched.final_url,
            200,
            self.login_check_setup_script(source).as_deref(),
        )?;
        let body = login.body;
        let base_url = login.url;

        // 列表规则：explore.bookList 为空回退 search.bookList（原版 BookList）
        let (list_rule, is_explore_rule) = match source
            .rule_explore
            .as_ref()
            .and_then(|r| r.book_list.as_deref())
            .filter(|rule| !rule.trim().is_empty())
        {
            Some(rule) => (rule.to_string(), true),
            None => (
                source
                    .rule_search
                    .as_ref()
                    .and_then(|r| r.book_list.as_deref())
                    .unwrap_or("")
                    .to_string(),
                false,
            ),
        };
        // `-` 反转 / `+` 剥离前缀（对齐原版 BookList.kt:90-96）；检验只取首条，
        // `-` 的反转对首条有影响，故按完整语义处理
        let mut reverse = false;
        let mut list_rule = list_rule;
        if let Some(stripped) = list_rule.strip_prefix('-') {
            reverse = true;
            list_rule = stripped.to_string();
        } else if let Some(stripped) = list_rule.strip_prefix('+') {
            list_rule = stripped.to_string();
        }

        let js_lib_sanitized = source.js_lib.as_deref().map(sanitize_js_lib_for_quickjs);
        let body_src_json = serde_json::to_string(&body).unwrap_or_default();
        let analyzer = construct_analyzer_with_source_context(
            body.clone(),
            base_url.clone(),
            &source.book_source_url,
            js_lib_sanitized.as_deref(),
            self.deps.setup_script_for(source),
        )
        .with_js_binding("src", &body_src_json);

        let mut elements = if list_rule.trim().is_empty() {
            vec![analyzer.content().to_string()]
        } else {
            book_list_elements_or_default(analyzer.get_elements(&list_rule))?
        };
        if reverse {
            elements.reverse();
        }

        // 列表为空且未配置 bookUrlPattern → 按详情页解析（原版 BookList 回退）
        if elements.is_empty() {
            let has_pattern = source
                .book_url_pattern
                .as_deref()
                .is_some_and(|p| !p.trim().is_empty());
            if has_pattern {
                return Ok(None);
            }
            let info =
                self.parse_book_info_from_body(source, body, &base_url, &base_url, true, "", "")?;
            return Ok(if info.name.is_empty() {
                None
            } else {
                Some(info_to_search_result(info, &source.book_source_url))
            });
        }

        let (name_rule, book_url_rule, author_rule, cover_url_rule) = if is_explore_rule {
            let rule = source.rule_explore.as_ref();
            (
                rule.and_then(|r| r.name.as_deref()).unwrap_or(""),
                rule.and_then(|r| r.book_url.as_deref()).unwrap_or(""),
                rule.and_then(|r| r.author.as_deref()).unwrap_or(""),
                rule.and_then(|r| r.cover_url.as_deref()).unwrap_or(""),
            )
        } else {
            let rule = source.rule_search.as_ref();
            (
                rule.and_then(|r| r.name.as_deref()).unwrap_or(""),
                rule.and_then(|r| r.book_url.as_deref()).unwrap_or(""),
                rule.and_then(|r| r.author.as_deref()).unwrap_or(""),
                rule.and_then(|r| r.cover_url.as_deref()).unwrap_or(""),
            )
        };

        for element in elements {
            let mut elem_analyzer = construct_analyzer_with_source_context(
                element.clone(),
                base_url.clone(),
                &source.book_source_url,
                js_lib_sanitized.as_deref(),
                self.deps.setup_script_for(source),
            );
            elem_analyzer.set_element_content(element.clone());

            let name = eval_rule_string(&elem_analyzer, name_rule).unwrap_or_default();
            if name.is_empty() {
                continue;
            }
            let author = eval_rule_string(&elem_analyzer, author_rule).unwrap_or_default();
            let raw_book_url = eval_rule_string(&elem_analyzer, book_url_rule).unwrap_or_default();
            let book_url = if raw_book_url.is_empty() {
                base_url.clone()
            } else {
                AnalyzeUrl::get_absolute_url(&base_url, &raw_book_url)
            };
            let cover_url = {
                let value = eval_rule_string(&elem_analyzer, cover_url_rule).unwrap_or_default();
                if value.is_empty() {
                    None
                } else {
                    Some(AnalyzeUrl::get_absolute_url(&base_url, &value))
                }
            };
            return Ok(Some(WebSearchResult {
                name,
                author,
                book_url,
                cover_url,
                intro: None,
                latest_chapter: None,
                source_url: source.book_source_url.clone(),
                kind: None,
                word_count: None,
                book_type: book_type_of_source(source.book_source_type),
            }));
        }
        Ok(None)
    }
}

/// webbook_info 核心（P2-12 变量链，2026-09-18；生产入口 [`webbook_info`]
/// 构建真实 fetcher 后委托本函数，单测可注入脚本化 fetcher）
///
/// 变量链：详情请求模板（bookUrl 的 `{{key}}` 与 `,{json}` 请求选项）回读
/// DB `books.variable`（`db_book_variable` 两路查找：bookUrl →
/// originBookUrl，兼容换源后 Dart 以 originBookUrl 作为取址点传入）。
/// 优先级：DB 持久化值（用户显式设置，换源时候选 ⊕ 详情导出已合并落库）
/// 覆盖书源 `@put` 默认导出——与换源链 P1-1 理由一致：用户显式值优先。
/// 原 get_book_info 链末端即 `get_book_info_with_existing_and_vars(…, 空表)`，
/// 故仅补变量表，其余语义（can_re_name=true / 空既有名）不变。
///
/// `pub`：宿主包装层（ffi `api::web_book::webbook_info`）与替换/重进详情
/// 回归测试（脚本化 fetcher 注入）共用。
pub async fn webbook_info_with_fetcher<F: BookSourceFetcher>(
    deps: &FetcherDeps,
    source: &BookSource,
    book_url: &str,
    fetcher: &F,
) -> LegadoResult<WebBookInfo> {
    let variables = chapter_url_variables(db_book_variable(deps, book_url).as_deref());
    fetcher
        .get_book_info_with_existing_and_vars(source, book_url, true, "", "", &variables)
        .await
}

/// 获取书籍详情
///
/// `source_json` — BookSource JSON 字符串
/// `book_url` — 书籍详情页 URL
///
/// 返回 `WebBookInfo` JSON 字符串
pub async fn webbook_info(
    deps: FetcherDeps,
    source_json: &str,
    book_url: &str,
) -> LegadoResult<String> {
    let source: BookSource = serde_json::from_str(source_json)?;
    // P2-9 ③：详情流程入口（键 = bookUrl 原样；换书清全局变量表）
    begin_book_flow(book_url);

    // JS 书源分派
    if let Some(mut orchestrator) = build_js_orchestrator(&source)? {
        let source_clone = source.clone();
        let url = book_url.to_string();
        let js_info = tokio::task::spawn_blocking(move || {
            let book = Book {
                book_url: url.clone(),
                origin: source_clone.book_source_url.clone(),
                ..Book::default()
            };
            orchestrator.get_book_info(&source_clone, &book, true)
        })
        .await
        .map_err(|e| LegadoError::Internal(format!("JS 详情任务异常: {e}")))??;
        // 将 MarshalledBookInfo 转换为 WebBookInfo
        let categories = js_info
            .kind
            .as_deref()
            .map(|k| {
                k.split([',', '，', ' '])
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .collect()
            })
            .unwrap_or_default();
        let info = WebBookInfo {
            name: js_info.name,
            author: js_info.author.unwrap_or_default(),
            cover_url: js_info.cover_url,
            intro: js_info.intro,
            categories,
            last_chapter: js_info.latest_chapter_title,
            book_url: book_url.to_string(),
            toc_url: js_info.toc_url.unwrap_or_else(|| book_url.to_string()),
            word_count: js_info.word_count,
            kind: js_info.kind,
            // JS 源 marshalled 详情暂不携带 variable（marshaller 未透出），
            // 换源变量以搜索候选与规则源详情导出为准
            variable: None,
            // [P2-15 ②] JS 源路径：marshaller（legado-js JsBookInfo）不透出
            // type 字段（禁改区，未扩展），JS 用户脚本对 book 对象的
            // `type` 写入经 getBookInfo 返回值 JSON 携带、反序列化时被丢弃。
            // 此处按书源 `bookSourceType` 换算兜底（与规则源无 overlay 时
            // 同一取值），不劣于改造前（恒 0）；JS 源的 bookType 主来源
            // 仍是入架时搜索候选/书源声明值。
            book_type: book_type_of_source(source.book_source_type),
            // P1-3：JS 源详情透传 downloadUrls（JsBookInfo.marshalled 字段已备）
            download_urls: js_info.download_urls,
        };
        // P2-9 ②：记录 book 元信息（目录/正文阶段 `book` 绑定扩面反查用）
        record_book_meta_from_info(&deps, book_url, &info);
        return serde_json::to_string(&info).map_err(LegadoError::Serialization);
    }

    // 规则书源路径（P2-12 变量链见 webbook_info_with_fetcher；
    // 注：JS 书源路径（上方早退分支）marshaller 不透出 variable，维持现状）
    let fetcher = RealBookSourceFetcher::with_deps(deps);
    let info: WebBookInfo =
        webbook_info_with_fetcher(fetcher.deps(), &source, book_url, &fetcher).await?;
    // P2-9 ②：记录 book 元信息（目录/正文阶段 `book` 绑定扩面反查用）
    record_book_meta_from_info(fetcher.deps(), book_url, &info);
    serde_json::to_string(&info).map_err(LegadoError::Serialization)
}

/// 获取章节列表
///
/// `source_json` — BookSource JSON 字符串
/// `book_url` — 书籍详情页 URL
///
/// 返回 `WebChapter` JSON 数组字符串
pub async fn webbook_chapters(
    deps: FetcherDeps,
    source_json: &str,
    book_url: &str,
    toc_url: &str,
    book_name: &str,
) -> LegadoResult<String> {
    let source: BookSource = serde_json::from_str(source_json)?;
    // P2-9 ③：目录流程入口（键 = bookUrl，与详情同键 → 同书变量保留，
    // 换书清空）
    begin_book_flow(book_url);
    let known_toc = toc_url.trim();
    let known_toc_opt = if known_toc.is_empty() {
        None
    } else {
        Some(known_toc)
    };
    let name_hint = book_name.trim();
    let name_hint_opt = if name_hint.is_empty() {
        None
    } else {
        Some(name_hint)
    };

    // JS 书源分派
    if let Some(mut orchestrator) = build_js_orchestrator(&source)? {
        let source_clone = source.clone();
        let url = book_url.to_string();
        let toc = known_toc_opt
            .map(|s| s.to_string())
            .unwrap_or_else(|| url.clone());
        let book_name_owned = name_hint.to_string();
        // P2-9 ②：缓存记录用副本（url / toc / 书名随后被 move 进闭包）
        let url_for_cache = url.clone();
        let toc_for_cache = toc.clone();
        let name_for_cache = book_name_owned.clone();
        let values = tokio::task::spawn_blocking(move || {
            let book = Book {
                book_url: url.clone(),
                toc_url: toc,
                name: book_name_owned,
                origin: source_clone.book_source_url.clone(),
                ..Book::default()
            };
            orchestrator.get_chapter_list(&source_clone, &book)
        })
        .await
        .map_err(|e| LegadoError::Internal(format!("JS 目录任务异常: {e}")))??;
        let chapters = convert_js_chapters(values);
        // P2-9 ②：记录章节 → book 映射 + 元信息（正文阶段反查用）；
        // JS 详情路径不导出 author（传 ""，规则源详情阶段 merge 写入可补）
        // [P2-11 §193] 复合键 (书源 URL, 章节 URL)，同章节 URL 不同书源不串键
        record_chapter_list_cache(
            &deps,
            &url_for_cache,
            &source.book_source_url,
            &toc_for_cache,
            &name_for_cache,
            "",
            &chapters,
        );
        return serde_json::to_string(&chapters).map_err(LegadoError::Serialization);
    }

    // 规则书源路径（P2-12 变量链见 webbook_chapters_with_fetcher）
    let fetcher = RealBookSourceFetcher::with_deps(deps);
    let chapters: Vec<WebChapter> = webbook_chapters_with_fetcher(
        fetcher.deps(),
        &source,
        book_url,
        known_toc_opt,
        name_hint_opt,
        &fetcher,
    )
    .await?;
    serde_json::to_string(&chapters).map_err(LegadoError::Serialization)
}

/// webbook_chapters 核心（P2-12 变量链，2026-09-18；生产入口
/// [`webbook_chapters`] 构建真实 fetcher 后委托本函数，单测可注入脚本化
/// fetcher）
///
/// 变量链：同 webbook_info——目录/详情请求模板经 DB `books.variable`
/// （两路查找 bookUrl → originBookUrl）展开，换源后重进详情拉目录亦带
/// 变量（与换源后语义一致；DB 值 > `@put` 默认导出）。
/// `get_chapters_with_hints` 即本方法空变量表特例，仅补变量表。
///
/// `pub`：宿主包装层（ffi `api::web_book::webbook_chapters`）与替换/重进
/// 详情回归测试（脚本化 fetcher 注入）共用。
pub async fn webbook_chapters_with_fetcher<F: BookSourceFetcher>(
    deps: &FetcherDeps,
    source: &BookSource,
    book_url: &str,
    known_toc_url: Option<&str>,
    book_name_hint: Option<&str>,
    fetcher: &F,
) -> LegadoResult<Vec<WebChapter>> {
    let variables = chapter_url_variables(db_book_variable(deps, book_url).as_deref());
    fetcher
        .get_chapters_with_hints_and_vars(
            source,
            book_url,
            known_toc_url,
            book_name_hint,
            &variables,
        )
        .await
}

/// 获取章节内容
///
/// `source_json` — BookSource JSON 字符串
/// `chapter_json` — WebChapter JSON 字符串
///
/// 返回章节正文文本
pub async fn webbook_content(
    deps: FetcherDeps,
    source_json: &str,
    chapter_json: &str,
) -> LegadoResult<String> {
    let source: BookSource = serde_json::from_str(source_json)?;
    let chapter: WebChapter = serde_json::from_str(chapter_json)?;
    // P2-9 ③：正文无 bookUrl 入参，不触发生命周期清理（同书变量原样带到
    // 正文阶段）；仅确保兜底读取器已注册（深链直进正文时兜底亦生效）
    ensure_global_variable_bridge();

    // JS 书源分派
    if let Some(mut orchestrator) = build_js_orchestrator(&source)? {
        let source_clone = source.clone();
        let web_ch = chapter.clone();
        // P2-9 ②：反查详情/目录阶段记录的 book 元信息 → 填充 Book 模型字段
        // （JS 编排器 get_content 将 Book 整体序列化传给 getContent；缓存
        // 未命中时字段全空 = 既有行为，不破坏既有 JS 源）
        // [P2-11 §193] 按 (书源 URL, 章节 URL) 复合键反查，同章节 URL 的
        // 不同书源书籍不串键
        let mut book_meta = lookup_book_meta_for_chapter(&source.book_source_url, &chapter.url);
        // P1-1：缓存 meta 有值但 variable 缺失/为空 → 按 bookUrl 从 DB 补
        if let Some(m) = book_meta.as_mut() {
            if m.variable.as_deref().is_none_or(|v| v.trim().is_empty()) {
                m.variable = db_book_variable(&deps, &m.book_url);
            }
        }
        let out = tokio::task::spawn_blocking(move || {
            let book_chapter = BookChapter {
                url: web_ch.url,
                title: web_ch.title,
                index: web_ch.index,
                is_vip: web_ch.is_vip,
                ..BookChapter::default()
            };
            let book = Book {
                origin: source_clone.book_source_url.clone(),
                name: book_meta
                    .as_ref()
                    .map(|m| m.name.clone())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_default(),
                author: book_meta
                    .as_ref()
                    .map(|m| m.author.clone())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_default(),
                book_url: book_meta
                    .as_ref()
                    .map(|m| m.book_url.clone())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_default(),
                toc_url: book_meta
                    .as_ref()
                    .map(|m| m.toc_url.clone())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_default(),
                latest_chapter_title: book_meta
                    .as_ref()
                    .filter(|m| !m.last_chapter.trim().is_empty())
                    .map(|m| m.last_chapter.clone()),
                variable: book_meta.and_then(|m| m.variable),
                ..Book::default()
            };
            orchestrator.get_content(&source_clone, &book_chapter, &book, None)
        })
        .await
        .map_err(|e| LegadoError::Internal(format!("JS 正文任务异常: {e}")))??;
        return Ok(out);
    }

    // 规则书源路径
    let engine = build_engine(deps);
    engine.get_content(&source, &chapter).await
}

// ─── 批量正文（对齐原版 getContentBatchAwait / analyzeContentBatch） ────────

/// WebChapter → BookChapter（批量绑定 JSON 用；与单章路径同形态）
fn web_chapter_to_book_chapter(web: &WebChapter) -> BookChapter {
    BookChapter {
        url: web.url.clone(),
        title: web.title.clone(),
        index: web.index,
        is_vip: web.is_vip,
        is_volume: web.is_volume,
        is_pay: web.is_pay,
        tag: web.tag.clone(),
        variable: web.variable.clone(),
        word_count: web.word_count.clone(),
        ..BookChapter::default()
    }
}

/// 批量获取章节正文（对齐原版 `WebBook.getContentBatchAwait`，
/// `WebBook.kt:512-530`；常规源实现 `BookContent.analyzeContentBatch`，
/// `BookContent.kt:283-332`；JS 源实现 `JsSourceBook.getContentBatchAwait`，
/// `JsSourceBook.kt:143-181`）
///
/// 按源类型分派（同上游 `isJsSource` 分支）：
/// - JS 源 → 调用 `getContentBatch(chapters, book)` 函数（chapters/book 为
///   JSON 字符串，与 `getContent` 同参数形态）；
/// - 常规源 → 执行 `ruleContent.contentBatch` 规则（仅 JavaScript；
///   `<js>`/`@js:` 包裹段必须全为 JS，裸 JS 整段求值不解析内部内容），
///   绑定面对齐上游 `AnalyzeRule.evalJS` 批量调用（`AnalyzeRule.kt:895-915`）：
///   `chapters`/`book`/`baseUrl`/`chapter`/`title`/`result`（=chapters）。
///
/// 两类源都经 `java.cacheContent` 保存；本入口把宿主注入的 `save_sink`
/// 包裹书源 `replaceRegex`（先行逐行 trim 拼接 → 替换 → 空判在 sink 侧，
/// 对齐上游 `BatchContentContext.applyContentReplace`/`saveContent` 时序；
/// [审查 B3] 替换基地址 = 章节地址的绝对形式，对齐上游
/// `setBaseUrl(chapter.getAbsoluteURL())`，与单章路径一致）。
///
/// [审查 B4] 求值预算（**单次脚本求值**口径，非整批总时长）：两类源都按
/// 批内章节数放宽（每章 30s、上限 600s，见 [`batch_eval_timeout`]）——
/// 规则源经独立批量引擎（[`legado_js::executor::create_batch_eval_engine`]，
/// 不进进程级缓存）；JS 源经批量专用引擎
/// （[`legado_js::JsSourceEngine::new_quickjs_batch`]，独立缓存键），共享
/// 引擎默认预算（5s）不受影响，同时运行的其他任务不受波及。
///
/// 每批算一次并发检查（对齐上游注释「每批算一次并发,批内书源自己发的
/// 请求由 AnalyzeUrl 各自限流」——批内请求各自经 AnalyzeUrl/java.ajax
/// 限流）。
///
/// 返回书源未保存的章节（保持原批次顺序），调用方据此回退普通单章抓取。
/// 批量执行本身失败直接上抛 Err（调用方整批回退单章、保留已保存进度——
/// 对齐上游 `CacheBook.runBatch` 的 catch 语义「批量下载失败,未完成章节
/// 退回单章下载」）。不支持批量的书源行为与改动前完全一致（本入口根本
/// 不会被调用；误调用返回 Err）。
pub async fn webbook_content_batch(
    deps: FetcherDeps,
    source: &BookSource,
    book: &Book,
    chapters: &[WebChapter],
    save_sink: legado_js::host_api::batch_content::BatchSaveSink,
) -> LegadoResult<Vec<WebChapter>> {
    if chapters.is_empty() {
        return Ok(Vec::new());
    }
    if !source.support_content_batch() {
        return Err(LegadoError::Internal(
            "书源未启用批量正文（contentBatch/maxBatchSize 未配置）".to_string(),
        ));
    }
    // 同单章正文入口：确保全局变量桥已注册（replaceRegex 包裹与批量脚本
    // 的 analyzer 链路依赖「JS 写、规则读」兜底）
    ensure_global_variable_bridge();
    deps.rate_limiter.acquire(source).await;

    // baseUrl：对齐上游 setBaseUrl(tocUrl.ifBlank { bookSourceUrl })
    let base_url = if book.toc_url.trim().is_empty() {
        source.book_source_url.clone()
    } else {
        book.toc_url.clone()
    };

    // 批量章节标识 + JS 绑定 JSON（BookChapter camelCase 序列化，与单章路径同形）
    let book_chapters: Vec<BookChapter> =
        chapters.iter().map(web_chapter_to_book_chapter).collect();
    let batch_chapters: Vec<legado_js::host_api::batch_content::BatchChapter> = book_chapters
        .iter()
        .map(|c| legado_js::host_api::batch_content::BatchChapter {
            index: c.index,
            url: c.url.clone(),
            title: c.title.clone(),
        })
        .collect();

    // save_sink + replaceRegex 包裹（对齐上游 applyContentReplace 时序：
    // 先逐行 trim 拼接 → 替换；空判由 sink 侧返回 false，不计入已保存）
    let effective_sink: legado_js::host_api::batch_content::BatchSaveSink = match source
        .rule_content
        .as_ref()
        .and_then(|r| r.replace_regex.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        Some(rule) => {
            let rule = rule.to_string();
            let source_url = source.book_source_url.clone();
            let js_lib = source.js_lib.clone();
            let base = base_url.clone();
            Arc::new(
                move |chapter: &legado_js::host_api::batch_content::BatchChapter, content: &str| {
                    // [审查 B3] 替换规则基地址 = **章节地址的绝对形式**（对齐
                    // 上游 BatchContentContext.applyContentReplace 的
                    // setBaseUrl(chapter.getAbsoluteURL())），与单章路径（以章节
                    // 地址为基）一致——此前误用书籍级地址（目录/书源 URL），
                    // 依赖基地址的替换规则（如按相对地址发起请求）在批量时
                    // 会得到与单章不同的结果。相对章节地址按书籍级基地址
                    // 绝对化（同 BatchContentContext 候选索引口径）；章节地址
                    // 为空时回退书籍级基地址。
                    let chapter_base = {
                        let trimmed = chapter.url.trim();
                        if trimmed.is_empty() {
                            base.clone()
                        } else {
                            let absolute = AnalyzeUrl::get_absolute_url(&base, trimmed);
                            if absolute.is_empty() {
                                base.clone()
                            } else {
                                absolute
                            }
                        }
                    };
                    let replaced = apply_content_replace_regex(
                        content.to_string(),
                        &rule,
                        &chapter_base,
                        &source_url,
                        js_lib.as_deref(),
                    )?;
                    save_sink(chapter, &replaced)
                },
            )
        }
        None => save_sink,
    };

    let context = Arc::new(
        legado_js::host_api::batch_content::BatchContentContext::new(
            batch_chapters,
            base_url.clone(),
            effective_sink,
        ),
    );

    // 执行（JS 源分支在前，同上游 isJsSource 优先）。
    // [审查 B4] JS 源批量走专用放宽预算引擎（预算随章数放大，单次求值
    // 口径）——不复用共享引擎（默认预算 5s，大章数批量必然超时），且
    // 不影响同时运行的其他任务（独立缓存键）
    let outcome =
        if let Some(mut orchestrator) = build_js_orchestrator_batch(source, book_chapters.len())? {
            let chapters_json = serde_json::to_string(&book_chapters)?;
            let book_json = serde_json::to_string(book)?;
            orchestrator.get_content_batch(&context, &chapters_json, &book_json)
        } else {
            #[cfg(feature = "quickjs")]
            {
                run_content_batch_rule(&deps, source, &context, &book_chapters, book, &base_url)
            }
            #[cfg(not(feature = "quickjs"))]
            {
                let _ = (&deps, &context, &book_chapters, book, base_url);
                Err(LegadoError::JsEngine(
                    "批量正文规则执行需要 QuickJS 引擎，请使用 --features quickjs 构建".to_string(),
                ))
            }
        };
    // 对齐上游 finally { batchContext.close() }：无论成败先关闭，再回缺失
    context.close();
    outcome?;
    Ok(missing_web_chapters(&context, chapters))
}

/// 未保存章节映射回 WebChapter（保持原批次顺序，按 index 匹配）
fn missing_web_chapters(
    context: &legado_js::host_api::batch_content::BatchContentContext,
    chapters: &[WebChapter],
) -> Vec<WebChapter> {
    let missing = context.missing_chapters();
    chapters
        .iter()
        .filter(|c| missing.iter().any(|m| m.index == c.index))
        .cloned()
        .collect()
}

/// 常规源批量规则执行（对齐上游 `BookContent.analyzeContentBatch` 的规则
/// 求值段，`BookContent.kt:303-322`）
///
/// 独立引擎（[`legado_js::executor::create_batch_eval_engine`]）：批量脚本
/// 一次求值处理整批章节，预算随章节数放大（上游 Rhino 无超时，我方沙箱
/// 必须有预算）；不进进程级引擎缓存（预算一次性）。绑定面经 prelude
/// 注入（chapters/book/baseUrl/chapter/title/result），jsLib/setup 级联与
/// 规则执行链路一致。
#[cfg(feature = "quickjs")]
fn run_content_batch_rule(
    deps: &FetcherDeps,
    source: &BookSource,
    context: &Arc<legado_js::host_api::batch_content::BatchContentContext>,
    book_chapters: &[BookChapter],
    book: &Book,
    base_url: &str,
) -> LegadoResult<()> {
    let content_batch = source
        .rule_content
        .as_ref()
        .and_then(|r| r.content_batch.as_deref())
        .map(str::trim)
        .unwrap_or("");
    if content_batch.is_empty() {
        return Err(LegadoError::Internal("书源未配置批量正文规则".to_string()));
    }
    // 拆分为 JavaScript 代码段（对齐 BookContent.kt:308-321 + JS_PATTERN）
    let segments = split_content_batch_js(content_batch)?;

    // 求值预算随批内章节数放大（**单次求值**口径，见 [`batch_eval_timeout`]）：
    // 每章 30s、上限 600s；QuickJsEngine 每次 eval 重置预算，多段规则
    // 每段各享同一预算
    let timeout = batch_eval_timeout(book_chapters.len());
    let engine = legado_js::executor::create_batch_eval_engine(
        &source.book_source_url,
        source.js_lib.as_deref(),
        deps.setup_script_for(source).as_deref(),
        timeout,
    )
    .map_err(LegadoError::JsEngine)?;

    // 绑定面（对齐上游 AnalyzeRule.evalJS 批量调用的 bindings：
    // chapters/book/baseUrl/chapter/title/result=chapters；java/cookie/cache
    // 等宿主 API 引擎创建时已注册；source 上下文由 setup 脚本提供）
    let chapters_json = serde_json::to_string(book_chapters)
        .map_err(|e| LegadoError::Internal(format!("批量章节序列化失败: {e}")))?;
    let book_json = serde_json::to_string(book)
        .map_err(|e| LegadoError::Internal(format!("书籍序列化失败: {e}")))?;
    let base_json = serde_json::to_string(base_url).unwrap_or_else(|_| "\"\"".to_string());
    let prelude = format!(
        "globalThis.chapters = {chapters_json};\
         globalThis.book = {book_json};\
         globalThis.baseUrl = {base_json};\
         globalThis.result = globalThis.chapters;\
         globalThis.chapter = globalThis.chapters[0];\
         globalThis.title = globalThis.chapter.title;"
    );

    let context = Arc::clone(context);
    let source_tag = source.book_source_url.clone();
    legado_js::host_api::current_source::with_current_source_tag(&source_tag, || {
        // 批量上下文 guard：eval 期间 java.cacheContent 经线程局部读取
        // （guard Drop 保证 panic 展开也恢复，模式同 current_source）
        let _guard = legado_js::host_api::batch_content::enter_batch_context(context);
        for code in std::iter::once(prelude.as_str()).chain(segments.iter().map(|s| s.as_str())) {
            legado_js::JsEngine::eval(&engine, code)
                .map_err(|e| LegadoError::JsEngine(format!("批量正文规则执行失败: {e}")))?;
        }
        Ok(())
    })
}

/// 拆分 contentBatch 规则为 JavaScript 代码段（对齐上游
/// `BookContent.kt:308-321` + `AnalyzeRule.splitSourceRule` +
/// `AppPattern.JS_PATTERN`（`<js>([\w\W]*?)</js>|@js:([\w\W]*)`，
/// 大小写不敏感））：
///
/// 纯逻辑函数（quickjs 构建供规则执行使用；非 quickjs 构建仅测试可达，
/// 故按 `cfg(any(quickjs, test))` 门控避免 dead_code）：
///
/// - 规则（trim 后）以 `<js>` 或 `@js:` 开头 → 按 JS_PATTERN 扫描切分；
///   段间/段尾的非 JS 文本一律报错「批量正文规则只能包含 JavaScript」
///   （上游对非 Js 模式段抛同款异常；`@webjs:` 段同属非 JS 文本，被该
///   报错覆盖）；
/// - 裸 JS（不以包裹开头）→ 单段原样求值（内部可含 `"<js>"` 字符串
///   字面量，不解析——对齐上游注释 "Bare JS may itself contain a string
///   such as '<js>'; do not parse its contents"）。
#[cfg(any(feature = "quickjs", test))]
fn split_content_batch_js(script: &str) -> LegadoResult<Vec<String>> {
    let trimmed = script.trim();
    if trimmed.is_empty() {
        return Err(LegadoError::Internal("书源未配置批量正文规则".to_string()));
    }
    // ASCII-only 小写化：索引与原串一一对应（"<js>"/"@js:"/"</js>" 均 ASCII；
    // 非 ASCII 字符不受 to_ascii_lowercase 影响，不会错位）
    let lower = trimmed.to_ascii_lowercase();
    if !(lower.starts_with("<js>") || lower.starts_with("@js:")) {
        // 裸 JS：单段原样
        return Ok(vec![trimmed.to_string()]);
    }
    let mut segments: Vec<String> = Vec::new();
    let mut pos = 0;
    while let Some((start, end, inner_start, inner_end)) = find_next_js_match(&lower, pos) {
        // 段间文本（trim 后非空 → 非 JS 段，上游 splitSourceRule 产
        // Default 模式段 → 抛「批量正文规则只能包含 JavaScript」）
        if !trimmed[pos..start].trim().is_empty() {
            return Err(LegadoError::Internal(
                "批量正文规则只能包含 JavaScript".to_string(),
            ));
        }
        segments.push(trimmed[inner_start..inner_end].to_string());
        pos = end;
    }
    if !trimmed[pos..].trim().is_empty() {
        return Err(LegadoError::Internal(
            "批量正文规则只能包含 JavaScript".to_string(),
        ));
    }
    Ok(segments)
}

/// 在 `lower`（ASCII 小写化副本）中从 `from` 起找下一个 JS_PATTERN 匹配，
/// 返回（匹配起点, 匹配终点, 内码起点, 内码终点）——内码按**原串**切片
/// （大小写敏感内容）。
///
/// 对齐正则 `<js>([\w\W]*?)</js>|@js:([\w\W]*)` 的扫描语义：每个位置先试
/// `<js>...</js>`（非贪婪，找其后最近的 `</js>`），再试 `@js:`（吞到串尾）；
/// `<js>` 无闭合时该位置匹配失败，继续向后扫描。
#[cfg(any(feature = "quickjs", test))]
fn find_next_js_match(lower: &str, from: usize) -> Option<(usize, usize, usize, usize)> {
    let mut scan = from;
    while scan < lower.len() {
        let open_js = lower[scan..].find("<js>").map(|i| scan + i);
        let open_at = lower[scan..].find("@js:").map(|i| scan + i);
        let earliest = match (open_js, open_at) {
            (Some(a), Some(b)) => a.min(b),
            (Some(a), None) => a,
            (None, Some(b)) => b,
            (None, None) => return None,
        };
        if open_js == Some(earliest) {
            // "<js>" 在最早位置：找其后最近的 "</js>"（非贪婪）
            if let Some(close_rel) = lower[earliest + 4..].find("</js>") {
                let inner_start = earliest + 4;
                let inner_end = inner_start + close_rel;
                return Some((earliest, inner_end + 5, inner_start, inner_end));
            }
            // 无闭合：该位置匹配失败，继续向后扫描
            scan = earliest + 1;
            continue;
        }
        // "@js:" 在最早位置：吞到串尾
        return Some((earliest, lower.len(), earliest + 4, lower.len()));
    }
    None
}

// P2-9 ③ / P2-1：全局变量 store / 桥读取器 / flow scope 的进程级状态锁
// 已提升至 crate 级 `#[cfg(test)]` 共享模块 `crate::test_support`
// （GLOBAL_STORE_TEST_LOCK / lock_global_store），供本 crate 所有测试
// 模块共享同一把锁；本模块测试经下方 `use` 引入后以裸名引用。

// ─── 测试（P5 子批 2a：自 legado-ffi api/web_book.rs 随迁的纯逻辑用例）──────
//
// 宿主态依赖用例（DB/网络探针/同步入口包装）保留于 legado-ffi；本模块仅保留
// 注入式（test_deps / test_fetcher，无宿主闭包）可驱动的用例，无 DB、无网络
// 探针下全过。

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_support::{block_on, GLOBAL_STORE_TEST_LOCK};
    use legado_core::models::rule::{ContentRule, SearchRule};
    use legado_parser::AnalyzeRule;

    /// 测试注入面：独立默认 HTTP 客户端（纯离线构造，不触网络探针）+ 宿主
    /// 闭包全 None（book_variable/source_context/login_header 关闭 = 旧 server
    /// 版能力起点）；进程内单例缓存，避免逐用例重建客户端。
    fn test_deps() -> FetcherDeps {
        static DEPS: OnceLock<FetcherDeps> = OnceLock::new();
        DEPS.get_or_init(|| {
            let client = LegadoClient::new(legado_net::LegadoClientConfig::default())
                .expect("test http client");
            FetcherDeps::new(client)
        })
        .clone()
    }

    /// 注入式 fetcher（无宿主态：DB 书籍变量/登录头/书源 setup 全关）
    fn test_fetcher() -> RealBookSourceFetcher {
        RealBookSourceFetcher::with_deps(test_deps())
    }

    /// [P2-19 批3 审查 P2-1] hex（`type != null`）+ POST 端到端：
    /// 改前该分支无条件 `get_raw`（POST 也发 GET）；接线后按 method 派发
    /// （上游 AnalyzeUrl.kt:443 → getByteArrayAwait → getResponseAwait
    /// `when (method)`，hex+POST 真实发 POST）。回环断言：HTTP 方法为 POST、
    /// 响应字节按 hex 编码返回。
    #[test]
    fn test_fetch_page_hex_post_dispatches_post() {
        use std::io::{Read, Write};
        use std::net::TcpListener;
        use std::sync::atomic::{AtomicUsize, Ordering};
        use std::sync::Arc;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        let posts = Arc::new(AtomicUsize::new(0));
        let gets = Arc::new(AtomicUsize::new(0));
        let posts_srv = Arc::clone(&posts);
        let gets_srv = Arc::clone(&gets);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                // 读请求头至 \r\n\r\n
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head);
                let method = head_str.split_whitespace().next().unwrap_or("").to_string();
                // 读 Content-Length 请求体（POST 空 body 为 0），避免客户端写阻塞
                let content_len = head_str
                    .lines()
                    .find_map(|l| {
                        let (k, v) = l.split_once(':')?;
                        if k.eq_ignore_ascii_case("content-length") {
                            v.trim().parse::<usize>().ok()
                        } else {
                            None
                        }
                    })
                    .unwrap_or(0);
                if content_len > 0 {
                    let mut body = vec![0u8; content_len];
                    let _ = stream.read_exact(&mut body);
                }
                if method == "POST" {
                    posts_srv.fetch_add(1, Ordering::SeqCst);
                } else {
                    gets_srv.fetch_add(1, Ordering::SeqCst);
                }
                let payload: [u8; 2] = [0xAB, 0xCD];
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    payload.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.write_all(&payload);
                let _ = stream.flush();
            }
        });

        // 独立客户端：no_proxy 直连回环（test_deps 默认配置可能经系统代理）
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let fetcher = RealBookSourceFetcher::new(client);
        let analyze_url = AnalyzeUrl::parse(
            &format!("http://127.0.0.1:{port}/hex,{{\"method\":\"POST\",\"type\":\"hex\"}}"),
            &std::collections::HashMap::new(),
            1,
        )
        .expect("解析 hex+POST 模板");

        let body = block_on(fetcher.fetch_url(&analyze_url, None)).expect("hex 分支应成功");

        assert_eq!(body, "abcd", "hex 分支应返回响应字节的 hex 编码");
        assert_eq!(
            posts.load(Ordering::SeqCst),
            1,
            "hex+POST 应按 method 以 POST 发送（对齐上游）"
        );
        assert_eq!(
            gets.load(Ordering::SeqCst),
            0,
            "不得再以 GET 发送（改前无条件 get_raw 的旧行为）"
        );
    }

    /// [P2-9 ③] 端到端：全局变量 store → 桥读取器 → `AnalyzeRule::get` 兜底。
    /// 写侧直接用 `variable_store::set_variable`（等价 JS `java.put`，不依赖
    /// QuickJS，故本测试非 cfg(quickjs) 也跑）；读侧走真实 `AnalyzeRule::get`
    /// 的最低优先级兜底分支：本地（localBindings / bookName·title 特例 /
    /// variables）全部未命中才读全局 store。
    #[test]
    fn test_global_variable_bridge_end_to_end() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        variable_store::clear_variables().expect("清全局变量表");
        // 测试卫生：复位 flow scope（读者 = get_flow_variable，残留 scope
        // 会让本测试的裸键读走 scoped-then-bare 路径）
        variable_store::clear_flow_scope().expect("复位 flow scope");
        variable_store::set_variable("p29_e2e_k", "p29_e2e_v").expect("写全局变量");
        ensure_global_variable_bridge();

        let analyzer = AnalyzeRule::new(String::new(), String::new());
        assert_eq!(
            analyzer.get("p29_e2e_k"),
            "p29_e2e_v",
            "本地未命中时 get() 应兜底读全局 store（java.put 写入侧）"
        );

        // 本地非空值优先于全局 store（既有优先级不变，全局仅最低兜底）
        analyzer.put("p29_e2e_k", "local_v");
        assert_eq!(
            analyzer.get("p29_e2e_k"),
            "local_v",
            "本地非空值必须压过全局 store"
        );

        // 生命周期：流程作用域切换清会话前缀（P1-2 语义：只清旧 scope
        // 前缀、持久裸键存活）；此处清整表 + 复位 scope 后兜底读应落空
        variable_store::clear_variables().expect("清全局变量表");
        variable_store::clear_flow_scope().expect("复位 flow scope");
        let analyzer2 = AnalyzeRule::new(String::new(), String::new());
        assert_eq!(
            analyzer2.get("p29_e2e_k"),
            "",
            "清表后全局兜底应未命中（不跨书泄漏）"
        );
    }

    /// [P2-9 ③ / P1-2] 生命周期（flow scope 版）：`begin_book_flow` 切换
    /// 流程作用域——同键重复进入无操作（同书 info → toc → content 链会话
    /// 变量原样携带）；键变化只清**旧** scope 前缀（`lgflow::{旧}
    /// *` 会话键），A 的会话键不得泄漏进 B；持久裸键（`v_*`/
    /// `sourceVariable_*` 等）全程不受影响（P1-1）。
    #[test]
    fn test_begin_book_flow_lifecycle() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        variable_store::clear_variables().expect("清全局变量表");
        variable_store::clear_flow_scope().expect("复位 flow scope");

        // 书 A 流程（键 = bookUrl）：同书 info → toc → content 同键进入不清
        begin_book_flow("http://a.example.com/book/1");
        variable_store::put_flow_variable("a_k", "a_v").expect("写书 A 会话变量");
        begin_book_flow("http://a.example.com/book/1");
        assert_eq!(
            variable_store::get_flow_variable("a_k"),
            Some("a_v".to_string()),
            "同书流程重复进入必须保留会话变量（就去看网正文快路径依赖）"
        );

        // 换书 B → scope 变化 → 只清 A 前缀，A 的会话键不得泄漏进 B
        begin_book_flow("http://b.example.com/book/2");
        assert_eq!(
            variable_store::get_flow_variable("a_k"),
            None,
            "换书必须清旧 scope 会话前缀（防跨书污染）"
        );

        // 搜索流程（键 = search:{书源}）：同键翻页复用不清；换键即清
        begin_book_flow("search:http://www.sjshuku.com");
        variable_store::put_flow_variable("s_k", "s_v").expect("写搜索会话变量");
        begin_book_flow("search:http://www.sjshuku.com");
        assert_eq!(
            variable_store::get_flow_variable("s_k"),
            Some("s_v".to_string()),
            "同搜索流程翻页必须保留会话变量"
        );
        begin_book_flow("search:http://other.example.com");
        assert_eq!(
            variable_store::get_flow_variable("s_k"),
            None,
            "换书源后旧搜索会话键应不可见（前缀已清）"
        );

        // 清理：还原进程级状态，避免影响其他测试
        variable_store::clear_variables().expect("清全局变量表");
        variable_store::clear_flow_scope().expect("复位 flow scope");
    }

    /// P1-1 验收（工单断言）：持久裸键（搜索期 `source.put` 的
    /// `v_{sourceUrl}_{k}` 与 `source.setVariable` 的
    /// `sourceVariable_{sourceUrl}`）经**一次换书** `begin_book_flow`
    /// 后必须仍存；同一换书把上一流程的桥接会话键清掉（新语义）。
    #[test]
    fn test_p11_persistent_bare_keys_survive_book_switch() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        variable_store::clear_variables().expect("清全局变量表");
        variable_store::clear_flow_scope().expect("复位 flow scope");

        // 搜索期源写入的持久键（裸键，上游持久 CacheManager 语义）
        variable_store::set_variable("v_x_k", "tok").expect("写持久键 v_x_k");
        variable_store::set_variable("sourceVariable_x", "s").expect("写持久键 sourceVariable_x");

        // 书 A 详情期桥接会话键
        begin_book_flow("http://a.example.com/book/1");
        variable_store::put_flow_variable("url", "aUrl").expect("写会话键 url");

        // 换书（工单：one book-switch begin_book_flow）
        begin_book_flow("http://b.example.com/book/2");

        // 工单断言：两持久键仍存
        assert_eq!(
            variable_store::get_variable("v_x_k").expect("读 v_x_k"),
            Some("tok".to_string()),
            "P1-1：source.put 持久键换书后必须存活"
        );
        assert_eq!(
            variable_store::get_variable("sourceVariable_x").expect("读 sourceVariable_x"),
            Some("s".to_string()),
            "P1-1：source.setVariable 持久键换书后必须存活"
        );
        // 新语义：书 A 的桥接会话键被换书清掉（scoped 前缀清，裸键无 url）
        assert_eq!(
            variable_store::get_flow_variable("url"),
            None,
            "P1-2：旧流程会话键换书后必须不可见"
        );
        // 兜底读者（FFI 注入的 get_flow_variable）视角同断言
        let reader = |key: &str| variable_store::get_flow_variable(key);
        assert_eq!(reader("v_x_k").as_deref(), Some("tok"));
        assert_eq!(reader("url").as_deref(), None);

        variable_store::clear_variables().expect("清全局变量表");
        variable_store::clear_flow_scope().expect("复位 flow scope");
    }

    /// [P2-9 ③] 真实源离线前后对照（手机小说；夹具 `source_shoujixiaoshuo_sjshuku.json` 为真实书源表该条目逐字提取，P2-4 由未跟踪的 `.tmp/source_1270.json` 入库）。
    ///
    /// 真实规则 + 真实 QuickJS 执行 `init` JS（`java.put("url", 详情+href)` 后 `java.ajax`），`tocUrl: @get:{url}` 读该变量：
    /// - 修复前（桥未注册）：`@get` 本地未命中 → tocUrl 空 → 回退 book_url（目录页错——本次要修的真实偏差）。
    /// - 修复后（桥已注册）：`@get` 兜底读全局 store → tocUrl = JS `java.put` 写入的真实目录页 URL。
    ///
    /// 书籍详情页为固定夹具（不发网络请求）；`init` 内 `java.ajax` 离线失败只影响 init 结果（被 `if let Ok` 吞掉），`java.put` 在 ajax 之前已执行，桥读取不受影响。
    #[test]
    #[cfg(feature = "quickjs")]
    fn test_shoujixiaoshuo_tocurl_bridge_before_after() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        // P2-4：夹具经 include_str! 编译期入库——干净检出必然存在（此前读
        // 未跟踪的 .tmp/source_1270.json，缺失时 eprintln + return 静默通过）
        let source: BookSource = serde_json::from_str(include_str!(
            "../tests/fixtures/source_shoujixiaoshuo_sjshuku.json"
        ))
        .expect("手机小说书源 JSON（夹具逐字提取，见 tests/fixtures）");
        variable_store::clear_variables().expect("清全局变量表");
        // 测试卫生：复位 flow scope（本测试不经 begin_book_flow，桥读者为
        // get_flow_variable；残留 scope 会让裸键读走 scoped-then-bare 路径）
        variable_store::clear_flow_scope().expect("复位 flow scope");

        // 该源必须确属「JS 写变量 + 规则读变量」型，否则对照无意义
        let init_js = source
            .rule_book_info
            .as_ref()
            .and_then(|r| r.init.as_deref())
            .unwrap_or("");
        let toc_rule = source
            .rule_book_info
            .as_ref()
            .and_then(|r| r.toc_url.as_deref())
            .unwrap_or("");
        assert!(
            init_js.contains("java.put"),
            "手机小说 init 规则应以 java.put 写 url 入全局 store"
        );
        assert!(
            toc_rule.trim() == "@get:{url}",
            "手机小说 tocUrl 规则应以 @get 读 url: {toc_rule:?}"
        );

        // 固定书籍详情页夹具：`.downButton` → 目标目录页（不发网络请求）
        const BOOK_URL: &str = "http://www.sjshuku.com/book/8888/";
        const EXPECTED_TOC: &str = "http://www.sjshuku.com/novel/6666/";
        struct P29OfflineFetcher;
        impl BookSourceFetcher for P29OfflineFetcher {
            async fn search(
                &self,
                _source: &BookSource,
                _query: &str,
                _page: i32,
            ) -> LegadoResult<Vec<WebSearchResult>> {
                Err(LegadoError::Internal("mock: search unused".into()))
            }

            async fn get_book_info(
                &self,
                _source: &BookSource,
                _book_url: &str,
            ) -> LegadoResult<WebBookInfo> {
                Err(LegadoError::Internal("mock: get_book_info unused".into()))
            }

            async fn get_chapters(
                &self,
                _source: &BookSource,
                _book_url: &str,
            ) -> LegadoResult<Vec<WebChapter>> {
                Err(LegadoError::Internal("mock: get_chapters unused".into()))
            }

            async fn get_content(
                &self,
                _source: &BookSource,
                _chapter: &WebChapter,
            ) -> LegadoResult<String> {
                Err(LegadoError::Internal("mock: content unused".into()))
            }

            /// 详情页 = 固定夹具 + 真实规则管道（QuickJS init JS + 规则解析）
            async fn get_book_info_with_existing_and_vars(
                &self,
                source: &BookSource,
                book_url: &str,
                _can_re_name: bool,
                _existing_name: &str,
                _existing_author: &str,
                _variables: &std::collections::HashMap<String, String>,
            ) -> LegadoResult<WebBookInfo> {
                let body = "<html><head>\
                            <meta property=\"og:novel:book_name\" content=\"P29测试书\"/>\
                            <meta property=\"og:novel:author\" content=\"P29作者\"/>\
                            </head>\
                            <body><a class=\"downButton\" href=\"/novel/6666/\">开始阅读</a></body>\
                            </html>"
                    .to_string();
                Ok(test_fetcher()
                    .parse_book_info_from_body(source, body, book_url, book_url, true, "", "")
                    .unwrap())
            }
        }
        let fetcher = P29OfflineFetcher;

        // ── 修复前：桥未注册（复现修复前行为）──
        set_global_variable_reader(None);
        variable_store::clear_variables().expect("清全局变量表");
        let before = block_on(webbook_info_with_fetcher(
            &test_deps(),
            &source,
            BOOK_URL,
            &fetcher,
        ))
        .expect("详情解析应成功（修复前阶段）");
        assert_eq!(
            before.toc_url,
            BOOK_URL,
            "修复前：@get 本地未命中（桥未注册）→ tocUrl 空 → 回退 book_url（复现原偏差：目录页错）"
        );

        // ── 修复后：注册桥 → @get 兜底读全局 store ──
        // 本测试不经 begin_book_flow：scope 为 None，桥写/读裸键（直用
        // 引擎路径，与 P2-9 ③ 引入前一致）
        ensure_global_variable_bridge();
        variable_store::clear_variables().expect("清全局变量表");
        let after = block_on(webbook_info_with_fetcher(
            &test_deps(),
            &source,
            BOOK_URL,
            &fetcher,
        ))
        .expect("详情解析应成功（修复后阶段）");
        assert_eq!(
            after.toc_url, EXPECTED_TOC,
            "修复后：@get 应兜底读全局 store（java.put 写入值）→ 正确目录页"
        );

        variable_store::clear_variables().expect("清全局变量表");
        variable_store::clear_flow_scope().expect("复位 flow scope");
    }

    #[test]
    fn test_decode_web_response_gbk_meta_and_header() {
        let mut meta_headers = HashMap::new();
        let (html, _, _) = encoding_rs::GBK
            .encode(r#"<html><head><meta charset="gbk"></head><body>目录章节</body></html>"#);
        assert!(decode_web_response(&html, &meta_headers, None).contains("目录章节"));

        let mut header_headers = HashMap::new();
        header_headers.insert(
            "Content-Type".to_string(),
            "text/html; charset=gbk".to_string(),
        );
        let (plain, _, _) = encoding_rs::GBK.encode("正文内容");
        assert_eq!(
            decode_web_response(&plain, &header_headers, None),
            "正文内容"
        );

        meta_headers.insert(
            "Content-Type".to_string(),
            "text/html; charset=utf-8".to_string(),
        );
        assert_eq!(
            decode_web_response(&plain, &meta_headers, Some("gbk")),
            "正文内容"
        );

        let mut spaced_header = HashMap::new();
        spaced_header.insert(
            "content-type".to_string(),
            "text/html; Charset = GBK".to_string(),
        );
        assert_eq!(
            decode_web_response(&plain, &spaced_header, None),
            "正文内容"
        );

        let (single_quote, _, _) = encoding_rs::GBK
            .encode(r#"<html><head><meta charset='GBK'></head><body>单引号</body></html>"#);
        assert!(decode_web_response(&single_quote, &HashMap::new(), None).contains("单引号"));

        let (http_equiv, _, _) = encoding_rs::GBK.encode(
            r#"<html><head><meta http-equiv="Content-Type" content="text/html; charset = gbk"></head><body>兼容声明</body></html>"#,
        );
        assert!(decode_web_response(&http_equiv, &HashMap::new(), None).contains("兼容声明"));

        let fake = b"<html><body><script>var charset = gbk;</script>plain utf8</body></html>";
        assert_eq!(charset_from_html_meta(fake), None);
    }

    /// [P2-19 尾项] 第四级统计探测：三级全无标识（无显式 / 无 Content-Type
    /// charset / 无 HTML meta）的 GBK 页经 chardetng 救回；UTF-8 无标识页
    /// 无回归；显式 charset 优先级不被探测覆盖。
    #[test]
    fn test_decode_web_response_fourth_level_detection() {
        // b) 无任何标识的 GBK 字节页 → 探测按 GBK 无损解码
        let text =
            "无标识中文页面探测定界：斗破苍穹 天蚕土豆 第一章 陨落的天才，斗气大陆强者如云。";
        let (gbk_bytes, _, _) = encoding_rs::GBK.encode(text);
        assert_eq!(
            decode_web_response(&gbk_bytes, &HashMap::new(), None),
            text,
            "三级全无果时应由第四级探测按 GBK 解码"
        );

        // d) 无标识合法 UTF-8 页：与既有 lossy UTF-8 行为逐字一致
        let utf8_bytes = text.as_bytes();
        assert_eq!(
            decode_web_response(utf8_bytes, &HashMap::new(), None),
            text,
            "合法 UTF-8 页经第四级不得改变既有解码结果"
        );

        // c) 对抗：显式 charset=GBK 但字节实为 UTF-8（头/meta 又声称 utf-8）
        // → 必须按显式声明解码，探测/头/meta 均不得覆盖
        let (gbk_decoded, _, _) = encoding_rs::GBK.decode(utf8_bytes);
        let mut utf8_headers = HashMap::new();
        utf8_headers.insert(
            "Content-Type".to_string(),
            "text/html; charset=utf-8".to_string(),
        );
        let decoded = decode_web_response(utf8_bytes, &utf8_headers, Some("gbk"));
        assert_eq!(
            decoded, gbk_decoded,
            "显式 charset 最高优先，头/meta/探测不得覆盖"
        );
        assert_ne!(decoded, text, "不得被 UTF-8 头或 UTF-8 探测结果覆盖");
    }

    /// [P2-19 尾项] 第四级探测路径的 BOM 处理：BOM 直接决定编码并去除 BOM
    /// （上游 `Utf8BomUtils.removeUTF8BOM`；UTF-16 BOM 为同机制附带支持）。
    #[test]
    fn test_decode_web_response_detection_handles_bom() {
        let text = "带 BOM 的中文正文";
        let mut utf8_bom = vec![0xEF, 0xBB, 0xBF];
        utf8_bom.extend_from_slice(text.as_bytes());
        assert_eq!(
            decode_web_response(&utf8_bom, &HashMap::new(), None),
            text,
            "UTF-8 BOM 页应去 BOM 解码，不得残留 U+FEFF"
        );

        // 注：Encoding Standard 中 UTF-16 系为 decode-only，`UTF_16LE.encode`
        // 输出的编码器是 UTF-8；手工生成 LE 字节对
        let mut utf16_bom = vec![0xFF, 0xFE];
        for unit in text.encode_utf16() {
            utf16_bom.extend_from_slice(&unit.to_le_bytes());
        }
        assert_eq!(
            decode_web_response(&utf16_bom, &HashMap::new(), None),
            text,
            "UTF-16LE BOM 页应按 BOM 指定编码解码"
        );
    }

    /// [P2-19 尾项 e] fetch_page 路径端到端：无任何编码标识的 GBK 正文页
    /// 经第四级探测正确解码（改前 `from_utf8_lossy` → 乱码）。
    #[test]
    fn test_fetch_page_detects_undeclared_gbk() {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let text = "斗破苍穹 天蚕土豆 第一章 陨落的天才：这里是没有任何编码标识的正文页。";
        let (gbk_bytes, _, _) = encoding_rs::GBK.encode(text);
        let gbk_bytes = gbk_bytes.into_owned();

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                // 读请求头至 \r\n\r\n（本用例为 GET，无请求体）
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    gbk_bytes.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.write_all(&gbk_bytes);
                let _ = stream.flush();
            }
        });

        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let fetcher = RealBookSourceFetcher::new(client);
        let analyze_url = AnalyzeUrl::parse(
            &format!("http://127.0.0.1:{port}/plain"),
            &HashMap::new(),
            1,
        )
        .expect("解析普通正文 URL");

        let body = block_on(fetcher.fetch_url(&analyze_url, None)).expect("fetch_url 应成功");

        assert!(
            body.contains("斗破苍穹"),
            "无标识 GBK 正文页应经第四级探测正确解码，实际: {body:?}"
        );
    }

    /// [批39 审查 P2-1] 正文/目录**分页**请求必须消费 `$timeout` 与 `,{json}`
    ///
    /// 改前 `fetch_simple_cached` / `fetch_toc_page_optional` 是裸 URL 直发
    /// `client.get_raw`：`$timeout` 不生效（慢页被客户端默认掐断）、`,{json}`
    /// 被当作 URL 一部分发出（服务端 404/401）。改后经
    /// `AnalyzeUrl::parse(url, vars, 0)` + `send_raw`：
    /// - `$timeout:120000` → 派生 `max(60s, 2×120s) = 240s`（不是默认 60s）；
    /// - 选项从请求路径剥离，method/headers/charset 随 URL 生效。
    ///
    /// 放大差异手法同 `analyze_request` 的 `$timeout` 用例：客户端默认
    /// 200ms + 慢服务器 700ms —— 未覆写必超时，覆写后必成功。
    #[test]
    fn test_pagination_page_honors_timeout_option_and_strips_json_options() {
        use std::io::{Read, Write};
        use std::net::TcpListener;
        use std::sync::{Arc, Mutex};

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        // 记录服务端收到的请求路径（断言 ,{json} 未被发出）
        let paths: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
        let paths_srv = Arc::clone(&paths);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let paths_srv = Arc::clone(&paths_srv);
                std::thread::spawn(move || {
                    let mut head: Vec<u8> = Vec::new();
                    let mut byte = [0u8; 1];
                    while !head.ends_with(b"\r\n\r\n") {
                        match stream.read(&mut byte) {
                            Ok(1) => head.push(byte[0]),
                            _ => return,
                        }
                        if head.len() > 16 * 1024 {
                            return;
                        }
                    }
                    let head_str = String::from_utf8_lossy(&head);
                    let path = head_str
                        .split_whitespace()
                        .nth(1)
                        .unwrap_or("/")
                        .to_string();
                    paths_srv.lock().unwrap().push(path);
                    // 慢响应：700ms > 客户端默认 200ms
                    std::thread::sleep(Duration::from_millis(700));
                    let body = "page-ok";
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(resp.as_bytes());
                    let _ = stream.flush();
                });
            }
        });

        // 客户端默认总超时 200ms（放大「是否消费 $timeout」的差异）
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            read_timeout: Duration::from_millis(200),
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let fetcher = RealBookSourceFetcher::new(client);

        // ① 正文 nextContentUrl 分页（fetch_simple_cached 承载）
        let content_url = format!("http://127.0.0.1:{port}/content-page,{{\"timeout\":120000}}");
        let body = block_on(fetcher.fetch_simple(&content_url, None, None, None))
            .expect("正文分页必须消费 $timeout（派生 240s，不得被默认 60s/200ms 掐断）");
        assert_eq!(body, "page-ok");

        // ② 目录 nextTocUrl 分页（fetch_toc_page_optional 承载）
        let toc_url = format!("http://127.0.0.1:{port}/toc-page,{{\"timeout\":120000}}");
        let toc_body = block_on(fetcher.fetch_toc_page_optional(&toc_url, None, None, None))
            .expect("目录分页必须消费 $timeout")
            .expect("2xx 应返回 Some(body)");
        assert_eq!(toc_body, "page-ok");

        // ③ 未配置 $timeout → 仍按客户端默认超时（默认值未被意外改宽）
        let plain_url = format!("http://127.0.0.1:{port}/plain-page");
        let started = Instant::now();
        let err = block_on(fetcher.fetch_simple(&plain_url, None, None, None))
            .expect_err("未配置 $timeout 应沿用客户端默认总超时");
        assert!(
            matches!(err, LegadoError::Timeout(_)),
            "应为超时错误: {err:?}"
        );
        assert!(
            started.elapsed() < Duration::from_millis(700),
            "应在客户端默认 200ms 附近超时，实测 {:?}",
            started.elapsed()
        );

        // ④ `,{json}` 选项不得出现在实际请求路径中
        let recorded = paths.lock().unwrap().clone();
        assert_eq!(
            recorded,
            vec![
                "/content-page".to_string(),
                "/toc-page".to_string(),
                "/plain-page".to_string()
            ],
            "分页请求路径不得携带 ,{{json}} 选项，实际: {recorded:?}"
        );
    }

    /// 得间小说 {{host}} 全局变量离线回归：jsLib 定义 host，{{host}} 需 JS 求值。
    #[test]
    #[cfg(feature = "quickjs")]
    fn test_dejian_diag() {
        // JS 书源（js_lib）搜索诊断：JS 内 source./java. 绑定读写全局变量表
        // → 持 crate 级 test_support 锁串行防串表
        let _lock = crate::test_support::lock_global_store();
        let source = BookSource {
            book_source_url: "https://wechat.idejian.com##".to_string(),
            book_source_name: "得间小说".to_string(),
            js_lib: Some(
                "type = 'wechat'; host = 'https://' + type + '.idejian.com/api/' + type;"
                    .to_string(),
            ),
            search_url: Some("{{host}}/search/do?keyword={{key}}&page={{page}}".to_string()),
            ..BookSource::default()
        };
        let au = crate::js_adapter::build_search_url_with_setup(
            source.search_url.as_deref().unwrap(),
            "一念",
            1,
            &source.book_source_url,
            source.js_lib.as_deref(),
            None,
        );
        assert_eq!(
            au.url(),
            "https://wechat.idejian.com/api/wechat/search/do?keyword=%E4%B8%80%E5%BF%B5&page=1"
        );
    }

    /// [P2-6h] 逐章解析器须带 `book` 绑定（对齐原版 `BookChapterList.kt:236-245`：
    /// 每章复用同一带 `book` 绑定的 analyzeRule）。此前只有 chapterList 层的
    /// analyzer 有该绑定 → `ruleToc.chapterName` 里的 `book.name` 取空
    /// （民间故事/涨姿势/华语中文/月亮小说/可阅文学 5 源）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_chapter_name_can_use_book_binding() {
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://book.example.com",
            "bookSourceName": "示例源",
            "ruleToc": {
                "chapterList": "$.rows",
                "chapterName": "@js:book.name + '|' + result",
                "chapterUrl": "$.url"
            }
        }))
        .expect("source json");
        let body = r#"{"rows":[{"url":"/c/1","name":"第一章"}]}"#.to_string();
        let fetcher = test_fetcher();
        let chapters = block_on(fetcher.parse_chapters_from_toc_body(
            &source,
            "https://book.example.com/toc",
            body,
            "测试书名",
            None, // book_meta：无元信息 → 既有 `{"name":"测试书名"}` 字面量
            None,
            std::time::Instant::now(),
            "https://book.example.com/toc", // [B-11] 无重定向：最终 URL = 请求 URL
        ))
        .expect("chapters");
        assert_eq!(chapters.len(), 1);
        assert!(
            chapters[0].title.contains("测试书名"),
            "chapterName 应能读到 book.name 绑定，实际标题: {}",
            chapters[0].title
        );
    }

    /// P2-9 ②：book 绑定 None 回退逐字保留既有字面量语义（不破坏未走
    /// 详情/目录阶段的源）
    #[test]
    fn test_book_binding_none_fallback_keeps_literal_semantics() {
        // content 站点：`{"totalChapterNum": N, "name": ""}`（None 分支不用
        // book_type 入参，传 0 占位）
        assert_eq!(
            book_binding_expr(None, "ignored", 42, true, 0),
            r#"{"totalChapterNum": 42, "name": ""}"#
        );
        // toc 站点：`{"name": book_name}`
        assert_eq!(
            book_binding_expr(None, "测试书名", 0, false, 0),
            r#"{"name":"测试书名"}"#
        );
    }

    /// P2-9 ②：详情阶段记录 meta → 目录阶段记录章节映射 + lastChapter
    /// 覆盖 → 正文阶段按章节 URL 反查；merge-on-write 语义验证
    ///（目录阶段 variable=None 不清空详情阶段已写入的 variable）
    #[test]
    fn test_book_meta_cache_record_and_lookup() {
        let book_url = "https://meta-cache-test.example.com/b/9";
        let info = WebBookInfo {
            name: "甲书".into(),
            author: "甲作者".into(),
            cover_url: None,
            intro: None,
            categories: vec!["小说".into()],
            last_chapter: Some("最新章节".into()),
            book_url: book_url.into(),
            toc_url: "https://meta-cache-test.example.com/toc/9".into(),
            word_count: None,
            kind: None,
            variable: Some(r#"{"a":"1"}"#.into()),
            book_type: 0,
            download_urls: None,
        };
        record_book_meta_from_info(&test_deps(), book_url, &info);
        let chapters = vec![
            WebChapter {
                url: "https://meta-cache-test.example.com/c/1".into(),
                title: "第一章".into(),
                index: 0,
                is_vip: false,
                is_volume: false,
                is_pay: false,
                tag: None,
                variable: None,
                word_count: None,
            },
            WebChapter {
                url: "https://meta-cache-test.example.com/c/2".into(),
                title: "第二章".into(),
                index: 1,
                is_vip: false,
                is_volume: false,
                is_pay: false,
                tag: None,
                variable: None,
                word_count: None,
            },
        ];
        let source_url = "https://meta-cache-test.example.com/source/9";
        record_chapter_list_cache(
            &test_deps(),
            book_url,
            source_url,
            "https://meta-cache-test.example.com/toc/9",
            "甲书",
            "甲作者",
            &chapters,
        );
        // [P2-11 §193] 复合键 (书源 URL, 章节 URL) 反查
        let meta =
            lookup_book_meta_for_chapter(source_url, "https://meta-cache-test.example.com/c/2")
                .expect("章节 URL 应能反查到 meta");
        assert_eq!(meta.name, "甲书");
        assert_eq!(meta.author, "甲作者");
        // 目录阶段以最后一个非卷章标题覆盖详情阶段的 lastChapter
        assert_eq!(meta.last_chapter, "第二章");
        // 详情阶段写入的 variable 不被目录阶段（variable=None）清空
        assert_eq!(meta.variable, Some(r#"{"a":"1"}"#.into()));
        // 未注册章节 URL → None（回退既有空 name 字面量绑定）
        assert!(lookup_book_meta_for_chapter(
            source_url,
            "https://meta-cache-test.example.com/unknown"
        )
        .is_none());
    }

    /// P2-11 §193：同章节 URL 的两本书（不同书源）不串键——复合键回归测试。
    ///
    /// 书 A（书源 S-A）与书 B（书源 S-B）共享同一章节 URL：正文阶段按
    /// 各自书源的 sourceUrl 反查，各自命中自己的 meta；换到第三书源
    /// S-C 反查同章节 URL → None（回退空 name 字面量绑定）。
    ///
    /// 进程级静态缓存为并行测试共享 → 本测试全部 URL 以
    /// `cross-bind-test` 命名空间隔离。
    #[test]
    fn test_chapter_book_cache_composite_key_no_cross_binding() {
        let shared_chapter = "https://cross-bind-test.example.com/c/shared";
        let book_a = "https://cross-bind-test.example.com/b/a";
        let book_b = "https://cross-bind-test.example.com/b/b";
        let src_a = "https://cross-bind-test.example.com/source/a";
        let src_b = "https://cross-bind-test.example.com/source/b";
        let src_c = "https://cross-bind-test.example.com/source/c";
        let chapters = vec![WebChapter {
            url: shared_chapter.to_string(),
            title: "共享章".into(),
            index: 0,
            is_vip: false,
            is_volume: false,
            is_pay: false,
            tag: None,
            variable: None,
            word_count: None,
        }];
        record_chapter_list_cache(
            &test_deps(),
            book_a,
            src_a,
            "https://cross-bind-test.example.com/toc/a",
            "A书",
            "A作者",
            &chapters,
        );
        record_chapter_list_cache(
            &test_deps(),
            book_b,
            src_b,
            "https://cross-bind-test.example.com/toc/b",
            "B书",
            "B作者",
            &chapters,
        );

        // 各自书源反查同章节 URL → 各得自己的 meta，互不串键
        let meta_a =
            lookup_book_meta_for_chapter(src_a, shared_chapter).expect("书源 A 应命中自己的 meta");
        assert_eq!(meta_a.name, "A书");
        assert_eq!(meta_a.book_url, book_a);
        let meta_b =
            lookup_book_meta_for_chapter(src_b, shared_chapter).expect("书源 B 应命中自己的 meta");
        assert_eq!(meta_b.name, "B书");
        assert_eq!(meta_b.book_url, book_b);
        // 第三书源（未记录）反查同章节 URL → None（回退空 name 绑定）
        assert!(lookup_book_meta_for_chapter(src_c, shared_chapter).is_none());
    }

    /// [目录抓取链 bookUrl 脏值修正 2026-10-05] 刷新目录链端到端：取址点
    /// （DB `books.tocUrl`，模拟七猫等 tocUrl ≠ bookUrl 的源）与书籍主键
    /// （DB `books.bookUrl`）不同时，目录阶段 meta 缓存与 (书源, 章节) 反查
    /// 登记必须用**主键**——修复前 `get_chapters_with_hints_and_vars` 无条件
    /// 把取址点回填 `book_meta.book_url` 并把章节映射登记到取址点，正文阶段
    /// 反查即得脏值（V-B1 审查登记的弹幕 sink 静默丢弹幕面根因）。
    ///
    /// 对齐原版 WebBook.getChapterListAwait：`book.bookUrl` 恒为主键、
    /// `book.tocUrl` 才是抓取地址（WebBook.kt:310-326）。
    #[test]
    fn test_refresh_chain_uses_book_key_not_fetch_url() {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let body = r#"{"rows":[{"url":"/c/1","name":"第一章"},{"url":"/c/2","name":"第二章"}]}"#;
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.write_all(body.as_bytes());
                let _ = stream.flush();
            }
        });

        // 刷新链取址点 = DB tocUrl（≠ 主键）；书籍主键 = DB bookUrl
        let fetch_url = format!("http://127.0.0.1:{port}/toc-page");
        let book_key = "https://dirty-key-test.example.com/book/1";
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://dirty-key-test.example.com",
            "bookSourceName": "脏值回归源",
            "ruleToc": {
                "chapterList": "$.rows",
                "chapterName": "$.name",
                "chapterUrl": "$.url"
            }
        }))
        .expect("source json");

        let fetcher = test_fetcher();
        let chapters = block_on(fetcher.get_chapters_with_book_key_and_vars(
            &source,
            &fetch_url,
            book_key,
            None,
            None,
            &HashMap::new(),
        ))
        .expect("目录抓取应成功");
        assert_eq!(chapters.len(), 2, "应解析到 2 个章节");

        // 1) meta 缓存在书籍主键下可命中，且 bookUrl 为主键（非取址点）
        let meta = lookup_book_meta_by_book_url(book_key).expect("主键应命中 meta");
        assert_eq!(
            meta.book_url, book_key,
            "meta.book_url 必须是书籍主键，不得被取址点覆盖"
        );
        assert_eq!(meta.toc_url, fetch_url, "meta.toc_url 才是取址点");

        // 2) 取址点键下不得残留“书籍取址点”脏值
        assert!(
            lookup_book_meta_by_book_url(&fetch_url).is_none(),
            "取址点不得作为书籍主键入缓存（修复前此处即脏值 entry）"
        );

        // 3) 正文阶段 (书源, 章节) 反查必须得到主键身份
        let chapter_url = format!("http://127.0.0.1:{port}/c/1");
        let by_chapter = lookup_book_meta_for_chapter(&source.book_source_url, &chapter_url)
            .expect("章节 URL 应能反查到 meta");
        assert_eq!(
            by_chapter.book_url, book_key,
            "章节反查身份必须是书籍主键（弹幕/歌词 sink 落库键）"
        );
    }

    /// P2-11 §199：BookMeta 容量判定——更新既有键**不清空**
    ///（旧版 `>=` 判定在满表时任何写入都整体清空）。
    #[test]
    fn test_book_meta_merge_insert_update_existing_key_no_clear() {
        let mut map: HashMap<String, BookMeta> = HashMap::new();
        // 填满至容量上限（512）
        for i in 0..BOOK_META_CACHE_MAX {
            book_meta_merge_insert(
                &mut map,
                format!("https://trim-test.example.com/meta/{i}"),
                BookMeta {
                    name: format!("书{i}"),
                    ..BookMeta::default()
                },
            );
        }
        assert_eq!(map.len(), BOOK_META_CACHE_MAX);
        // 更新既有键（覆盖 name 字段）→ 不清空，容量不变
        let existing_key = "https://trim-test.example.com/meta/0";
        book_meta_merge_insert(
            &mut map,
            existing_key.to_string(),
            BookMeta {
                name: "改名后".into(),
                ..BookMeta::default()
            },
        );
        assert_eq!(map.len(), BOOK_META_CACHE_MAX, "更新既有键不得清空");
        assert_eq!(map.get(existing_key).unwrap().name, "改名后");
    }

    /// P2-11 §199：BookMeta 容量判定——仅**新键**插入溢出才整体清空
    ///（trim-after-insertion；本实现选整体清空而非 LRU，与 PageBodyCache
    /// 简单淘汰一致——best-effort 缓存未命中有安全回退，不值 LRU 开销）。
    #[test]
    fn test_book_meta_merge_insert_clear_only_on_new_key_overflow() {
        let mut map: HashMap<String, BookMeta> = HashMap::new();
        for i in 0..BOOK_META_CACHE_MAX {
            book_meta_merge_insert(
                &mut map,
                format!("https://trim-test.example.com/meta/{i}"),
                BookMeta::default(),
            );
        }
        // 新键插入且已达上限 → 整体清空后仅含新键
        book_meta_merge_insert(
            &mut map,
            "https://trim-test.example.com/meta/new".to_string(),
            BookMeta {
                name: "新".into(),
                ..BookMeta::default()
            },
        );
        assert_eq!(map.len(), 1, "新键溢出应整体清空后仅留新键");
        assert_eq!(
            map.get("https://trim-test.example.com/meta/new")
                .unwrap()
                .name,
            "新"
        );
    }

    /// P2-11 §199：(书源, 章节) 批量写入容量判定——重复记录同批映射
    /// （既有键）不清空；新键使总量溢出才整体清空。
    #[test]
    fn test_chapter_book_insert_batch_update_no_clear_and_overflow_clear() {
        let src = "https://trim-test.example.com/source/batch";
        let book = "https://trim-test.example.com/b/batch";
        let mk_chapter = |n: usize| WebChapter {
            url: format!("https://trim-test.example.com/c/batch/{n}"),
            title: format!("章{n}"),
            index: n as i32,
            is_vip: false,
            is_volume: false,
            is_pay: false,
            tag: None,
            variable: None,
            word_count: None,
        };
        let batch: Vec<WebChapter> = (0..CHAPTER_BOOK_CACHE_MAX).map(mk_chapter).collect();
        let mut map: HashMap<(String, String), String> = HashMap::new();
        chapter_book_insert_batch(&mut map, src, book, &batch);
        assert_eq!(map.len(), CHAPTER_BOOK_CACHE_MAX);
        // 重复记录同批（全既有键）→ 不清空
        chapter_book_insert_batch(&mut map, src, book, &batch);
        assert_eq!(map.len(), CHAPTER_BOOK_CACHE_MAX, "既有键更新不得清空");
        // +1 新键 → 溢出，整体清空后仅含整批 + 新键（清空后重写全部）
        let mut batch2 = batch.clone();
        batch2.push(WebChapter {
            url: "https://trim-test.example.com/c/batch/new".into(),
            title: "新章".into(),
            index: 999999,
            is_vip: false,
            is_volume: false,
            is_pay: false,
            tag: None,
            variable: None,
            word_count: None,
        });
        chapter_book_insert_batch(&mut map, src, book, &batch2);
        assert_eq!(map.len(), CHAPTER_BOOK_CACHE_MAX + 1);
        assert_eq!(
            map.get(&(
                src.to_string(),
                "https://trim-test.example.com/c/batch/new".to_string()
            ))
            .unwrap(),
            book
        );
    }

    /// P2-9 ②：meta 命中时 IIFE 绑定暴露字段面与方法面——逐方法
    /// `typeof book.X === 'function'` 断言（等价单测）+ getVariable/
    /// putVariable 往返 + getCustomVariable 语义
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_book_binding_iife_exposes_fields_and_methods() {
        // 测试体内直接调 variable_store::remove_variable → 触碰全局表，
        // 持 crate 级 test_support 锁串行防串表
        let _lock = crate::test_support::lock_global_store();
        let meta = BookMeta {
            name: "测试书名".into(),
            author: "测试作者".into(),
            book_url: "https://book.example.com/b/1".into(),
            toc_url: "https://book.example.com/toc/1".into(),
            last_chapter: "第一百章".into(),
            variable: Some(r#"{"custom":"custom-val","n":3}"#.into()),
        };
        let expr = book_binding_expr(Some(&meta), "", 42, true, 8);
        let analyzer = crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>正文</body></html>".to_string(),
            "https://book.example.com/c/1".to_string(),
            "",
            None,
        )
        .with_js_binding("book", &expr);
        let out = analyzer
            .get_string(
                "@js:(function(){var r=[typeof book.getVariable,typeof book.putVariable,typeof book.putCustomVariable,typeof book.getCustomVariable,typeof book.setType,typeof book.setReverseToc,book.name,book.author,book.bookUrl,book.tocUrl,book.lastChapter,String(book.totalChapterNum),book.getVariable('custom'),book.getVariable('missing'),String(book.putVariable('k2','v2')),book.getVariable('k2'),book.getCustomVariable()];return r.join('|');})()",
            )
            .expect("book 绑定 IIFE 方法探测应可执行");
        assert_eq!(
            out,
            "function|function|function|function|function|function|测试书名|测试作者|https://book.example.com/b/1|https://book.example.com/toc/1|第一百章|42|custom-val||true|v2|custom-val"
        );
        // P2-11 ①：新 IIFE 的 putVariable 经 java.__lgBookVarSet 桥写
        // variable_store 裸键（进程级）——测试收尾清残留，防污染并行/后续
        // 测试对该 bookUrl 的绑定构造
        let _ = variable_store::remove_variable(&variable_store::book_var_key(
            "https://book.example.com/b/1",
            "k2",
        ));
    }

    /// P2-11 ① 核心回归：JS 里 `book.putVariable` / `book.type=N` /
    /// `book.setReverseToc` 写入后，**同流程后续 `book` 绑定构造**（模拟
    /// 详情 → 目录/正文 阶段）能读到新值——写入落 variable_store 裸键
    /// 持久层，经 `book_write_overlays` 合并进下一轮 IIFE 初值。
    ///
    /// 覆盖：putVariable(string/非 string/put-then-delete)、type 直接赋值
    /// （语料 `book.type=64` 切漫画模式形态）、setReverseToc、base 变量
    /// （meta.variable）与 overlay 合并共存、覆盖值优先于入参初值。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_p211_book_write_paths_visible_in_same_flow() {
        // book 绑定写路径（book./java. 绑定写全局变量表）→ 持 crate 级
        // test_support 锁串行防串表
        let _lock = crate::test_support::lock_global_store();
        // 专属 bookUrl：并行测试互不串读（overlay 按 bookUrl 前缀过滤）
        let book_url = "https://p211-write-flow-test.example.com/b/flow";
        let meta = BookMeta {
            name: "写流测试书".into(),
            author: "写流作者".into(),
            book_url: book_url.into(),
            toc_url: format!("{book_url}/toc"),
            last_chapter: String::new(),
            variable: Some(r#"{"base":"b1"}"#.into()),
        };

        // ── 阶段 1：详情规则执行（模拟 ruleBookInfo 期 JS 写入）
        let binding1 = book_binding_expr(Some(&meta), "", 5, true, 8);
        crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>详情</body></html>".to_string(),
            book_url.to_string(),
            "",
            None,
        )
        .with_js_binding("book", &binding1)
        .get_string(
            "@js:book.putVariable('k','v');book.putVariable('num',42);book.putVariable('delkey','x');book.putVariable('delkey',null);book.type=64;book.setReverseToc(true);'ok'",
        )
        .expect("阶段 1 写入规则应可执行");

        // 直读存储层确认落点（裸键持久层，进程级）
        assert_eq!(
            variable_store::get_variable(&variable_store::book_var_key(book_url, "k")).ok(),
            Some(Some("v".to_string())),
            "putVariable('k','v') 应落 bookVar 裸键"
        );
        assert_eq!(
            variable_store::get_variable(&variable_store::book_var_key(book_url, "num")).ok(),
            Some(Some("42".to_string())),
            "非 string 值应存其 JSON.stringify 结果（与 IIFE 内存 m[k] 一致）"
        );
        assert_eq!(
            variable_store::get_variable(&variable_store::book_var_key(book_url, "delkey")).ok(),
            Some(None),
            "putVariable(k,null) 应删 overlay 键"
        );
        assert_eq!(
            variable_store::get_variable(&variable_store::book_type_key(book_url)).ok(),
            Some(Some("64".to_string())),
            "book.type=64 应落 bookType 裸键"
        );
        assert_eq!(
            variable_store::get_variable(&variable_store::book_reverse_toc_key(book_url)).ok(),
            Some(Some("true".to_string()))
        );

        // ── 阶段 2：同书后续规则重新构造绑定（模拟目录/正文阶段）
        let binding2 = book_binding_expr(Some(&meta), "", 5, true, 8);
        let out = crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>目录</body></html>".to_string(),
            format!("{book_url}/toc"),
            "",
            None,
        )
        .with_js_binding("book", &binding2)
        .get_string(
            "@js:book.getVariable('k')+'|'+book.getVariable('num')+'|'+book.getVariable('delkey')+'|'+String(book.type)+'|'+String(book.reverseToc)+'|'+book.getVariable('base')",
        )
        .expect("阶段 2 探测规则应可执行");
        // k=v（overlay 合并）、num=42（string 形态）、delkey 已删 → 空、
        // type=64（覆盖入参初值 8）、reverseToc=true、base=b1（meta 保留）
        assert_eq!(out, "v|42||64|true|b1");

        // 收尾清理（进程级全局 store）
        for key in [
            variable_store::book_var_key(book_url, "k"),
            variable_store::book_var_key(book_url, "num"),
            variable_store::book_type_key(book_url),
            variable_store::book_reverse_toc_key(book_url),
        ] {
            let _ = variable_store::remove_variable(&key);
        }
    }

    /// P2-11 ①：`book.type` 初值 = 书源类型（位标志，经
    /// `book_type_of_source` 换算），不再硬编码 0；同书 overlay 覆盖值
    /// 优先于入参初值。语料对照：TEXT 源 8 / AUDIO 源 32 / IMAGE 源 64。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_p211_book_type_initial_value_from_source() {
        // probe 驱动 parse_book_info JS（book.getVariable 读全局表）→ 持
        // crate 级 test_support 锁串行防串表
        let _lock = crate::test_support::lock_global_store();
        fn probe(book_url: &str, book_type_arg: i32) -> String {
            let meta = BookMeta {
                name: "类型初值测试书".into(),
                author: String::new(),
                book_url: book_url.into(),
                toc_url: String::new(),
                last_chapter: String::new(),
                variable: None,
            };
            let binding = book_binding_expr(Some(&meta), "", 1, true, book_type_arg);
            crate::js_adapter::construct_analyzer_with_js_lib(
                "<html><body>x</body></html>".to_string(),
                book_url.to_string(),
                "",
                None,
            )
            .with_js_binding("book", &binding)
            .get_string("@js:String(book.type)")
            .expect("type 探测应可执行")
        }

        // 无 overlay 时初值 = 入参（调用点传 book_type_of_source 结果）
        assert_eq!(
            probe("https://p211-type-init.example.com/b/text", 8),
            "8",
            "TEXT 源初值应为 8（改造前硬编码 0）"
        );
        assert_eq!(
            probe("https://p211-type-init.example.com/b/audio", 32),
            "32",
            "AUDIO 源初值应为 32"
        );
        assert_eq!(
            probe("https://p211-type-init.example.com/b/image", 64),
            "64",
            "IMAGE 源初值应为 64"
        );

        // overlay 覆盖值（JS 前期 `book.type=16` 写入）优先于入参初值
        let override_url = "https://p211-type-init.example.com/b/override";
        variable_store::set_variable(&variable_store::book_type_key(override_url), "16")
            .expect("预置 type 覆盖值");
        assert_eq!(
            probe(override_url, 8),
            "16",
            "同书 overlay 覆盖值应优先于入参初值"
        );
        let _ = variable_store::remove_variable(&variable_store::book_type_key(override_url));
    }

    /// P2-15 ②：JS `book.type=N` 写路径值回流 `WebBookInfo.book_type`
    ///（调用点接线回归用例）：先 `record_book_meta_from_info` 播种 meta（等价
    /// 进程内已走过 webbook_info 的状态；未播种时 book 绑定退化为无 type
    /// accessor 的字面量，探测 `undefined`），再调 `parse_book_info_from_body`
    /// 全链路（init 写 `book.type=64` → `__lgBookSetType` 桥落
    /// `bookType::{url}` overlay → 构造点读回）断言返回值。
    ///
    /// 三层守卫：
    /// - A（IMAGE 源，书源 `bookSourceType=2` → 换算 64）：JS 写 64 →
    ///   返回 book_type/name 反映 64；**调用点若回归硬编码 0，
    ///   `info.book_type` 为 0 本用例失败**
    /// - B（TEXT 源覆盖，`bookSourceType=0` → 换算 8）：JS 写 64 →
    ///   回流值 64（**仅 overlay 写路径可产出 64**，JS 写桥断裂则回落
    ///   书源换算 8 而失败）；name 探测钉住「同解析内跨规则引擎内
    ///   可见性缺口」现状（P2-15 ① 同阶段跨规则不可见 / ④ overlay 黏性，
    ///   已登记未做）：name 规则引擎按构造期初值重放绑定 → 读 "8"，
    ///   若未来实现 getter 桥读/每规则重建绑定，此断言需同步改 "64"
    /// - C（TEXT 源不写）：无 overlay → 回落书源换算 8（非 0，
    ///   防「缺失即 0」回归）
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_p215_type_backflow_from_js_write() {
        // JS 写回流 book 变量 + 测试体 variable_store::remove_variable →
        // 持 crate 级 test_support 锁串行防串表
        let _lock = crate::test_support::lock_global_store();
        let body = "<html><body>raw detail body</body></html>".to_string();
        let seed_meta = |url: &str, name: &str| {
            record_book_meta_from_info(
                &test_deps(),
                url,
                &WebBookInfo {
                    name: name.into(),
                    author: "测试作者".into(),
                    cover_url: None,
                    intro: None,
                    categories: Vec::new(),
                    last_chapter: None,
                    book_url: url.to_string(),
                    toc_url: String::new(),
                    word_count: None,
                    kind: None,
                    variable: None,
                    book_type: 0,
                    download_urls: None,
                },
            );
        };

        // ── A：IMAGE 源（bookSourceType=2 → 换算 64），JS 写 64
        let url_a = "https://p215-type-backflow.example.com/image/1";
        let image_source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://p215-type-backflow.example.com",
            "bookSourceName": "P2-15 type 回流测试源",
            "bookSourceType": 2,
            "ruleBookInfo": {
                "init": "<js>book.type = 64;</js>",
                "name": "@js:String(book.type)"
            }
        }))
        .expect("IMAGE 源 json");
        seed_meta(url_a, "type 回流测试书");
        let info_a = test_fetcher()
            .parse_book_info_from_body(&image_source, body.clone(), url_a, url_a, true, "", "")
            .unwrap();

        assert_eq!(
            info_a.book_type, 64,
            "A：JS book.type=64 写值应回流 WebBookInfo.book_type（调用点回归硬编码 0 则本断言失败）"
        );
        assert_eq!(
            info_a.name, "64",
            "A：name 规则直接探测 book.type（IIFE 绑定 + setter 桥）"
        );

        // ── B：TEXT 源（bookSourceType=0 → 换算 8），JS 写 64：回流值
        // 应为 64（JS 写值胜书源声明，overlay 分支——写桥断裂则回落 8）
        let url_b = "https://p215-type-backflow.example.com/text/1";
        let text_source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://p215-type-backflow.example.com/text",
            "bookSourceName": "P2-15 type 覆盖测试源",
            "bookSourceType": 0,
            "ruleBookInfo": {
                "init": "<js>book.type = 64;</js>",
                "name": "@js:String(book.type)"
            }
        }))
        .expect("TEXT 源 json");
        seed_meta(url_b, "type 覆盖测试书");
        let info_b = test_fetcher()
            .parse_book_info_from_body(&text_source, body.clone(), url_b, url_b, true, "", "")
            .unwrap();

        assert_eq!(
            info_b.book_type, 64,
            "B：JS 写值 64 应覆盖书源换算 8（overlay 分支）"
        );
        assert_eq!(
            info_b.name, "8",
            "B：同解析内跨规则 book.type 读为构造期初值 8（引擎内可见性缺口，\
             P2-15 ① 同阶段跨规则不可见 / ④ overlay 黏性已登记未做；\
             实现 getter 桥读/每规则重建绑定后此断言改 \"64\"）"
        );

        // ── C：TEXT 源不写 type：无 overlay → 回落书源换算 8（非 0）
        let url_c = "https://p215-type-backflow.example.com/text/2";
        let text_source_c: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://p215-type-backflow.example.com/text",
            "bookSourceName": "P2-15 type 回落测试源",
            "bookSourceType": 0,
            "ruleBookInfo": {
                "name": "@js:String(book.type)"
            }
        }))
        .expect("TEXT 源 json");
        seed_meta(url_c, "type 回落测试书");
        let info_c = test_fetcher()
            .parse_book_info_from_body(&text_source_c, body, url_c, url_c, true, "", "")
            .unwrap();

        assert_eq!(
            info_c.book_type, 8,
            "C：无 JS 写 → 回落书源 bookSourceType=0 换算 TEXT(8)，而非 0"
        );
        assert_eq!(info_c.name, "8", "C：name 探测为初值（书源换算 8）");

        // 卫生：清理本用例 type overlay（variable_store 为进程级全局，
        // 防跨用例串扰，同 test_p211_book_type_initial_value_from_source）
        for url in [url_a, url_b, url_c] {
            let _ = variable_store::remove_variable(&variable_store::book_type_key(url));
        }
    }

    /// P2-11 ①：`merge_book_variable_json` 合并语义（两档口径均可跑，
    /// 不依赖 JS 引擎）：overlay 空 → base 原样；base 非法 → 降级仅
    /// overlay；同名键 overlay 优先
    #[test]
    fn test_p211_merge_book_variable_json() {
        // overlay 空 → base 原样（不重建，含 None 透传）
        assert_eq!(
            merge_book_variable_json(Some(r#"{"a":"1"}"#), &HashMap::new()),
            Some(r#"{"a":"1"}"#.to_string())
        );
        assert_eq!(merge_book_variable_json(None, &HashMap::new()), None);
        // base 解析失败 → 降级为仅 overlay 对象
        let mut overlay_only = HashMap::new();
        overlay_only.insert("a".to_string(), "1".to_string());
        assert_eq!(
            merge_book_variable_json(Some("not-json"), &overlay_only),
            Some(r#"{"a":"1"}"#.to_string())
        );
        // 同名键 overlay 优先 + 异名键并集
        let mut overlay = HashMap::new();
        overlay.insert("a".to_string(), "new".to_string());
        overlay.insert("b".to_string(), "2".to_string());
        let merged =
            merge_book_variable_json(Some(r#"{"a":"old","c":"3"}"#), &overlay).expect("合并应成功");
        let value: serde_json::Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(value["a"], "new");
        assert_eq!(value["b"], "2");
        assert_eq!(value["c"], "3");
    }

    // ── P2-15：`java.get`/`@get` ← `bookVar` 打通 + 同阶段跨规则可见性 ──

    /// P2-15 核心回归（就去看网语料形态端到端闭环）：正文规则
    /// `book.putVariable('序','3')` 写入 bookVar 层后，**同流程后续**
    /// 规则（新 analyzer、同绑定表达式——绑定字面量构造于写入之前、不含
    /// `序`，且流程内无会话层/裸键 `序`）`java.get('序')` 与规则
    /// `@get` 读取器均读回 `'3'`。
    ///
    /// 前后对照（测试内以存储层为 oracle 锁定）：
    /// - **修复前**：`get_flow_variable` 链 = 会话层 → 裸键，bookVar 层
    ///   不可见；本夹具中会话键 `lgflow::{bookUrl}序` 与裸键 `序` 均
    ///   不存在（测试显式断言）→ `java.get('序')` 恒空（就去看网正文
    ///   `java.get("序")` 断链、闭环不成立的偏差形态）；
    /// - **修复后**：链尾追加 `bookVar::{scope}::{key}` 兜底 → 读回 `'3'`。
    #[test]
    #[cfg(feature = "quickjs")]
    fn test_p215_bookvar_closed_loop_via_java_get() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        let book_url = "https://p215-loop.example.com/b/loop";
        let meta = BookMeta {
            name: "就去看网形态测试书".into(),
            author: String::new(),
            book_url: book_url.into(),
            toc_url: String::new(),
            last_chapter: String::new(),
            variable: None,
        };
        // 生产入口：flow scope = 本书 bookUrl + 注册全局兜底读者
        begin_book_flow(book_url);

        // 绑定在写入**之前**构造（字面量不含「序」——模拟上一章正文规则
        // 先构造绑定、后写入的时间序）
        let binding = book_binding_expr(Some(&meta), "", 5, true, 8);

        // 规则 A（本章正文 JS）：book.putVariable 写 bookVar 层
        crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>正文</body></html>".to_string(),
            book_url.to_string(),
            "",
            None,
        )
        .with_js_binding("book", &binding)
        .get_string("@js:book.putVariable('序','3');book.putVariable('元','meta-v');'w'")
        .expect("规则 A 写入应可执行");
        assert_eq!(
            variable_store::get_variable(&variable_store::book_var_key(book_url, "序")).ok(),
            Some(Some("3".to_string())),
            "写入应落 bookVar 层"
        );
        // oracle：会话层与裸键均无「序」——修复前读链（会话→裸）在此
        // 必然返回空；修复后只有链尾 bookVar 兜底能产出值
        assert_eq!(
            variable_store::get_variable("序").ok().flatten(),
            None,
            "裸键「序」不存在（排除裸层来源）"
        );
        assert_eq!(
            variable_store::get_variable(&format!("lgflow:{book_url}\u{1}序"))
                .ok()
                .flatten(),
            None,
            "会话键「序」不存在（排除会话层来源）"
        );

        // 规则 B（同流程新 analyzer、同绑定表达式）：java.get 读回
        let read_back = crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>正文</body></html>".to_string(),
            book_url.to_string(),
            "",
            None,
        )
        .with_js_binding("book", &binding)
        .get_string("@js:java.get('序')+'|'+java.get('元')")
        .expect("规则 B 读取应可执行");
        assert_eq!(
            read_back, "3|meta-v",
            "修复后：java.get 经 bookVar 兜底读回 book.putVariable 写入（闭环）"
        );
        // 规则级 `@get` 读取器路径（AnalyzeRule::get 全局兜底，同一函数）
        let rule_read = crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>正文</body></html>".to_string(),
            book_url.to_string(),
            "",
            None,
        )
        .get("序");
        assert_eq!(rule_read, "3", "规则 @get 读取器应同样读回 bookVar 值");

        // 收尾：清 bookVar 键 + 复位 scope（不动持久键）
        for key in [
            variable_store::book_var_key(book_url, "序"),
            variable_store::book_var_key(book_url, "元"),
        ] {
            let _ = variable_store::remove_variable(&key);
        }
        variable_store::clear_flow_scope().expect("复位 flow scope");
    }

    /// P2-15 跨书隔离：两本书（两个 bookUrl）写同名 key，书 A 的
    /// bookVar 在书 B 流程内不可见（兜底键 = 当前 flow scope，天然按
    /// 本书 bookUrl 命名空间隔离）；切回 A 仍读 A 的值（bookVar 键属
    /// 持久裸层，换书切 scope 不清空、也不互串）。
    #[test]
    #[cfg(feature = "quickjs")]
    fn test_p215_bookvar_cross_book_isolation() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        let book_a = "https://p215-xbook.example.com/b/iso-a";
        let book_b = "https://p215-xbook.example.com/b/iso-b";
        let meta = |url: &str| BookMeta {
            name: "隔离测试书".into(),
            author: String::new(),
            book_url: url.into(),
            toc_url: String::new(),
            last_chapter: String::new(),
            variable: None,
        };
        let binding_a = book_binding_expr(Some(&meta(book_a)), "", 5, true, 8);
        let binding_b = book_binding_expr(Some(&meta(book_b)), "", 5, true, 8);

        // 书 A 流程：写 A 的 seq
        begin_book_flow(book_a);
        crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>A</body></html>".to_string(),
            book_a.to_string(),
            "",
            None,
        )
        .with_js_binding("book", &binding_a)
        .get_string("@js:book.putVariable('seq','a-seq');'w'")
        .expect("书 A 写入应可执行");
        assert_eq!(
            crate::js_adapter::construct_analyzer_with_js_lib(
                "<html><body>A</body></html>".to_string(),
                book_a.to_string(),
                "",
                None,
            )
            .with_js_binding("book", &binding_a)
            .get_string("@js:java.get('seq')")
            .expect("书 A 读回应可执行"),
            "a-seq"
        );

        // 换书 B：A 的 bookVar 不可见；B 写自己的 seq 后只读 B 的值
        begin_book_flow(book_b);
        assert_eq!(
            crate::js_adapter::construct_analyzer_with_js_lib(
                "<html><body>B</body></html>".to_string(),
                book_b.to_string(),
                "",
                None,
            )
            .with_js_binding("book", &binding_b)
            .get_string("@js:java.get('seq')")
            .expect("书 B 读回应可执行"),
            "",
            "书 B 流程内不得读回书 A 的 bookVar（跨书隔离）"
        );
        crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>B</body></html>".to_string(),
            book_b.to_string(),
            "",
            None,
        )
        .with_js_binding("book", &binding_b)
        .get_string("@js:book.putVariable('seq','b-seq');'w'")
        .expect("书 B 写入应可执行");
        assert_eq!(
            crate::js_adapter::construct_analyzer_with_js_lib(
                "<html><body>B</body></html>".to_string(),
                book_b.to_string(),
                "",
                None,
            )
            .with_js_binding("book", &binding_b)
            .get_string("@js:java.get('seq')")
            .expect("书 B 读回应可执行"),
            "b-seq",
            "书 B 流程内只读 B 自己的 bookVar"
        );

        // 切回 A：仍读 A 的值（持久层不互清）
        begin_book_flow(book_a);
        assert_eq!(
            crate::js_adapter::construct_analyzer_with_js_lib(
                "<html><body>A</body></html>".to_string(),
                book_a.to_string(),
                "",
                None,
            )
            .with_js_binding("book", &binding_a)
            .get_string("@js:java.get('seq')")
            .expect("书 A 读回应可执行"),
            "a-seq",
            "切回书 A 后仍读 A 的 bookVar（不互清、不串读）"
        );

        for key in [
            variable_store::book_var_key(book_a, "seq"),
            variable_store::book_var_key(book_b, "seq"),
        ] {
            let _ = variable_store::remove_variable(&key);
        }
        variable_store::clear_flow_scope().expect("复位 flow scope");
    }

    /// P2-15 优先级不回归：analyzer 本地变量（`AnalyzeRule::put`/
    /// `@put` 层）压过 bookVar 兜底；本地清空后兜底可达。JS 侧
    /// `java.get` 的 `__lgVars` 本地快照同语义（P3-a：本地空值视为
    /// 未命中 fall through）。
    #[test]
    #[cfg(feature = "quickjs")]
    fn test_p215_bookvar_priority_no_regression() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        let book_url = "https://p215-prio.example.com/b/prio";
        begin_book_flow(book_url);
        // bookVar 层预置（等价该书前期 book.putVariable 写入）
        variable_store::set_variable(&variable_store::book_var_key(book_url, "k"), "book-v")
            .expect("预置 bookVar 键");

        // 本地变量压过 bookVar 兜底（既有优先级不变）
        let analyzer = crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>x</body></html>".to_string(),
            book_url.to_string(),
            "",
            None,
        );
        analyzer.put("k", "local-v");
        assert_eq!(
            analyzer.get("k"),
            "local-v",
            "本地非空变量必须压过 bookVar 兜底"
        );
        // JS 侧同语义：__lgVars 本地快照命中（k=local-v 非空）
        assert_eq!(
            analyzer
                .get_string("@js:java.get('k')")
                .expect("JS 读取应可执行"),
            "local-v",
            "JS java.get 本地快照应压过 store"
        );

        // 本地清空后：兜底链落 bookVar（@get 与 java.get 同值）
        analyzer.clear_variables();
        assert_eq!(
            analyzer.get("k"),
            "book-v",
            "本地清空后 @get 兜底应读回 bookVar 值"
        );
        assert_eq!(
            analyzer
                .get_string("@js:java.get('k')")
                .expect("JS 读取应可执行"),
            "book-v",
            "本地清空后 java.get 应经 store 兜底读回 bookVar 值"
        );

        let _ = variable_store::remove_variable(&variable_store::book_var_key(book_url, "k"));
        variable_store::clear_flow_scope().expect("复位 flow scope");
    }

    /// P2-15 同阶段跨规则：同阶段规则 B 的 `book` 绑定字面量是**构造
    /// 时点快照**（规则 A 在构造后的 `book.putVariable` 写入不在字面量
    /// 内），`book.getVariable` 经 `__lgBookVarGet` 桥回读 store 兜底
    /// → 可见规则 A 的写入（对齐上游同书 `Book` 活对象语义）；未写键
    /// 返回空串。
    ///
    /// **边界锁定**：字面量 `book.variable` 原样 JSON 不被反向改写
    /// （仍为构造时点值）——store 新值只对 `getVariable`/`java.get`/
    /// `@get` 读路径可见，直接读原始 `book.variable` 看不到（无静默
    /// 跨值改写）。
    #[test]
    #[cfg(feature = "quickjs")]
    fn test_p215_same_stage_cross_rule_get_variable_fallback() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        let book_url = "https://p215-xrule.example.com/b/xrule";
        let meta = BookMeta {
            name: "跨规则测试书".into(),
            author: String::new(),
            book_url: book_url.into(),
            toc_url: String::new(),
            last_chapter: String::new(),
            variable: None,
        };
        begin_book_flow(book_url);
        // 绑定在**任何写入之前**构造（字面量 variable 为 null 快照）
        let binding = book_binding_expr(Some(&meta), "", 5, true, 8);

        // 规则 A：写入（IIFE 本地 m 与 store 双写；store 键为持久层）
        crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>x</body></html>".to_string(),
            book_url.to_string(),
            "",
            None,
        )
        .with_js_binding("book", &binding)
        .get_string("@js:book.putVariable('k','v-a');'w'")
        .expect("规则 A 写入应可执行");

        // 规则 B：同阶段新实例（同绑定表达式，字面量仍为构造时点快照，
        // 不含 k）→ getVariable 经 store 兜底读回规则 A 的写入
        let b_out = crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>x</body></html>".to_string(),
            book_url.to_string(),
            "",
            None,
        )
        .with_js_binding("book", &binding)
        .get_string("@js:book.getVariable('k')+'|'+book.getVariable('missing')")
        .expect("规则 B 读取应可执行");
        assert_eq!(
            b_out, "v-a|",
            "同阶段跨规则：规则 B 经 __lgBookVarGet 兜底读回规则 A 写入；未写键空串"
        );

        // 边界锁定：原始字面量不被反向改写（构造时点 variable 为 null）
        let literal = crate::js_adapter::construct_analyzer_with_js_lib(
            "<html><body>x</body></html>".to_string(),
            book_url.to_string(),
            "",
            None,
        )
        .with_js_binding("book", &binding)
        .get_string("@js:String(book.variable)")
        .expect("字面量探测应可执行");
        assert!(
            !literal.contains("v-a"),
            "字面量 book.variable 不得被 store 写入反向改写（实际 {literal}）"
        );

        let _ = variable_store::remove_variable(&variable_store::book_var_key(book_url, "k"));
        variable_store::clear_flow_scope().expect("复位 flow scope");
    }

    /// P2-9 ② 详情阶段（ruleBookInfo.init）`book.getVariable` 补前/补后对比
    /// （对齐 聚合书库 等书源：init `<js>` 里 `book.getVariable("custom")`
    /// 读用户设置的换源变量，`JSON.stringify` 产出新 content 供字段规则解析）：
    /// - 补前（meta 未命中 → 回退既有 `{"name":…}` 字面量，等价原 HEAD 详情
    ///   阶段无 `book` 绑定的执行路径）：`book.getVariable` 非函数 → init 抛错
    ///   被 `if let Ok` 静默跳过 → 字段规则在原始响应体上求值 → 书名为空
    /// - 补后（同 bookUrl 的 meta 已入缓存 → IIFE 绑定）：init 取到变量值
    ///   → 产出 JSON → 字段规则正常解析
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_detail_phase_book_binding_before_after() {
        // parse_book_info_from_body → book 绑定 IIFE 构造经 book_write_overlays
        // 读全局变量表（bookVar_/bookType_/bookReverseToc_ overlay）→ 持 crate
        // 级 test_support 锁串行防串表
        let _lock = crate::test_support::lock_global_store();
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://jhsu-binding-test.example.com",
            "bookSourceName": "详情绑定测试源",
            "ruleBookInfo": {
                "init": "<js>JSON.stringify({v: book.getVariable('custom'), n: book.name, a: book.author, l: book.lastChapter, t: 'https://jhsu-binding-test.example.com/toc/1'})</js>",
                "name": "$.n",
                "author": "$.a",
                "tocUrl": "$.t"
            }
        }))
        .expect("source json");
        let body = "<html><body>raw detail body</body></html>".to_string();

        // —— 补后：同 bookUrl 的 meta 已入缓存（等价进程内已走过
        // webbook_info/webbook_chapters 的状态），init 的 getVariable 取到变量
        let book_url_after = "https://jhsu-binding-test.example.com/b/after";
        record_book_meta_from_info(
            &test_deps(),
            book_url_after,
            &WebBookInfo {
                name: "聚合书库测试书".into(),
                author: "测试作者".into(),
                cover_url: None,
                intro: None,
                categories: Vec::new(),
                last_chapter: Some("最新章节".into()),
                book_url: book_url_after.to_string(),
                toc_url: "https://jhsu-binding-test.example.com/toc/1".into(),
                word_count: None,
                kind: None,
                variable: Some(r#"{"custom":"3"}"#.into()),
                book_type: 0,
                download_urls: None,
            },
        );
        let info = test_fetcher()
            .parse_book_info_from_body(&source, body, book_url_after, book_url_after, true, "", "")
            .unwrap();

        assert_eq!(info.name, "聚合书库测试书", "补后：书名应来自 init 产出");
        assert_eq!(info.author, "测试作者");
        assert_eq!(info.toc_url, "https://jhsu-binding-test.example.com/toc/1");

        // —— 补前：未播种 bookUrl → 字面量绑定回退（等价 HEAD 执行路径）
        // → init 方法调用抛错被跳过 → 原始响应体上 $.n 为空
        let book_url_before = "https://jhsu-binding-test.example.com/b/before";
        let info2 = test_fetcher()
            .parse_book_info_from_body(
                &source,
                "<html><body>raw detail body</body></html>".to_string(),
                book_url_before,
                book_url_before,
                true,
                "",
                "",
            )
            .unwrap();

        assert!(
            info2.name.is_empty(),
            "补前：init 失败应回退原始响应体（书名为空），实际: {:?}",
            info2.name
        );
    }

    /// P2-9 源级验证（补后，离线）：真实 📚聚合书库 书源
    /// （q9.db book_sources 逐字 JSON，fixture `jhsu_book4cc_source.json`）
    ///
    /// - **详情阶段命中**（项②）：`ruleBookInfo.init` 的
    ///   `book.getVariable("custom")` 驱动换源（custom=2 → origin[1]）
    ///   - 补后：meta 命中 → IIFE 绑定 → init 取到变量 → 字段正常解析
    ///   - 补前：未播种 bookUrl → 字面量回退（执行路径等价 HEAD 详情阶段
    ///     无 `book` 绑定，见 detail_book_binding 注释）→ init 方法调用
    ///     抛错被静默跳过 → 字段规则在原始响应体上求值 → 书名为空
    /// - **目录阶段命中**（项②新字段面）：`ruleToc.chapterList` 逐字规则
    ///   `book.bookUrl + $.file_name` + `` String(`${$.len}字`) ``（P1-2
    ///   修复 `RuleAnalyzer::inner_rule` 失败分支字符边界 panic 后改为逐字
    ///   执行，撤销原 ASCII-safe 合成规则绕行；`${$.len}` 内组在 toc 根
    ///   解析为空 → 原规则透传 → JS 模板串按 Array.from 回参 `$` 求值 →
    ///   info = "5200字"/"4300字"，经 updateTime 规则 + wordCountRegex
    ///   落 `WebChapter.word_count`）
    ///   - 补后：meta 命中 → bookUrl 可用 → 章节链接完整 + 字数
    ///   - 补前：字面量 `{"name":…}` 无 bookUrl → `undefined/…` 断链
    ///
    /// 注意：本用例的「补后」meta 为**单测专用播种**（`record_book_meta_from_info`
    /// 手工写入，模拟进程内已走过 webbook_info 的状态）；生产路径（DB
    /// `books.variable` 为书籍变量唯一来源、不依赖播种）由
    /// `test_book_variable_from_db_no_manual_seeding` 覆盖。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_p29_real_jhsu_source_before_after() {
        // 真实书源 JS（java./book. 绑定读写全局变量表，book 绑定 IIFE 构造
        // 读 overlay）→ 持 crate 级 test_support 锁串行防串表
        let _lock = crate::test_support::lock_global_store();
        let source: BookSource =
            serde_json::from_str(include_str!("../tests/fixtures/jhsu_book4cc_source.json"))
                .expect("聚合书库书源 JSON（q9.db 逐字）");
        // 离线 fixture 详情页响应体：单行 `book={…}`（init 正则
        // `book=(\{.*\})` 不跨行）+ `.book-img img`（java.getString）
        // + `load_js('…')`（dir 规则）
        let body = "<html><head><title>聚合书库</title></head><body><div class=\"book-img\"><img src=\"https://img.book4.cc/cover/jhsu101.png\"></div><script>book={\"同书名作者其他阅读源\":[{\"book_name\":\"测试书\",\"author\":\"探针作者\",\"isok\":true,\"last_chapter_name\":\"第99章\",\"time_update\":\"2026-09-01 10:00\",\"intro\":\"简介一\",\"type_name\":\"男频\",\"book_yun_path\":\"/yun/1\"},{\"book_name\":\"测试书\",\"author\":\"探针作者\",\"isok\":false,\"last_chapter_name\":\"第98章\",\"time_update\":\"2026-09-02 11:00\",\"intro\":\"简介二\",\"type_name\":\"男频\",\"book_yun_path\":\"/yun/2\"}]};load_js('/js/load.js');</script></body></html>";

        // —— 补后：播种 meta（等价进程内已走过 webbook_info 且用户已设置
        // 书籍变量 {"custom":"2"} 的状态）→ IIFE 绑定 → init 换源 origin[1]
        let url_after = "https://book4.cc/AU文学/1/101";
        record_book_meta_from_info(
            &test_deps(),
            url_after,
            &WebBookInfo {
                name: "聚合书库测试书".into(),
                author: "探针作者".into(),
                cover_url: None,
                intro: None,
                categories: Vec::new(),
                last_chapter: None,
                book_url: url_after.into(),
                toc_url: String::new(),
                word_count: None,
                kind: None,
                variable: Some(r#"{"custom":"2"}"#.into()),
                book_type: 0,
                download_urls: None,
            },
        );
        let info = test_fetcher()
            .parse_book_info_from_body(
                &source,
                body.to_string(),
                url_after,
                url_after,
                true,
                "",
                "",
            )
            .unwrap();

        assert_eq!(
            info.name, "测试书",
            "补后：init getVariable(\"custom\")=2 → origin[1].book_name"
        );
        assert_eq!(info.author, "探针作者");
        assert_eq!(
            info.last_chapter.as_deref(),
            Some("第98章•2026-09-02 11:00"),
            "补后：lastChapter 规则 $.last 取 origin[1]（custom=2 换源）"
        );
        assert_eq!(
            info.toc_url, "https://book4.cc/js/load.js/yun/2",
            "补后：tocUrl 规则 $.dir = load_js 前缀 + origin[1].book_yun_path"
        );
        assert_eq!(
            info.kind.as_deref(),
            Some("男频,2026-09-02 11:00"),
            "补后：kind 规则 $.kind = type_name,time_update"
        );
        assert_eq!(
            info.cover_url.as_deref(),
            Some("https://img.book4.cc/cover/jhsu101.png"),
            "补后：coverUrl 规则 $.cover = java.getString(\".book-img img@src\")"
        );
        let intro = info.intro.clone().unwrap_or_default();
        assert!(
            intro.contains("源列表（多个源可设置书籍变量更改接口）"),
            "补后：intro 应含 init 生成的源列表，实际: {intro}"
        );
        assert!(
            intro.contains("本书《聚合书库测试书》简介"),
            "补后：intro 模板应含 book.name（IIFE 字段面），实际: {intro}"
        );

        // —— 补前：未播种 bookUrl → 字面量回退（等价 HEAD 执行路径）
        // → init 的 book.getVariable 方法调用抛错被跳过 → 书名为空
        let url_before = "https://book4.cc/AU文学/1/102";
        let info2 = test_fetcher()
            .parse_book_info_from_body(
                &source,
                body.to_string(),
                url_before,
                url_before,
                true,
                "",
                "",
            )
            .unwrap();

        assert!(
            info2.name.is_empty(),
            "补前：init 失败应回退原始响应体（$.book_name 为空），实际: {:?}",
            info2.name
        );

        // —— 目录阶段（P1-2 修复后逐字执行）：ruleToc.chapterList
        // `book.bookUrl + $.file_name` + `` String(`${$.len}字`) ``
        // 逐字规则含 `{$` 字节对（`${$.len}` 内组）：此前内组在 toc 根
        // 解析为空走失败分支，`pos += inner.len()` 落进多字节 `字` 中间
        // → 下一轮 `consume_to` 字符边界 panic（既有 bug）；P1-2 按字符
        // 边界安全前进修复后，内组未解析 → 原规则透传 JS → 模板串由
        // quickjs 求值（`$` 为 Array.from 回参）→ info = "5200字"
        let toc_url = "https://book4.cc/AU文学/1/101/toc/";
        let toc_body =
            "{\"chapter_list\":[{\"name\":\"第一章\",\"file_name\":\"/f/1.html\",\"len\":5200},{\"name\":\"第二章\",\"file_name\":\"/f/2.html\",\"len\":4300}]}";
        let fetcher = test_fetcher();
        let meta = lookup_book_meta_by_book_url(url_after).expect("补后：meta 应已播种");
        let ch = block_on(fetcher.parse_chapters_from_toc_body(
            &source,
            toc_url,
            toc_body.to_string(),
            "测试书",
            Some(&meta),
            None,
            std::time::Instant::now(),
            toc_url, // [B-11] 无重定向：最终 URL = 请求 URL
        ))
        .expect("补后：目录解析应成功（逐字规则，不 panic）");
        assert_eq!(ch.len(), 2);
        assert_eq!(ch[0].title, "第一章");
        assert_eq!(
            ch[0].url, "https://book4.cc/AU文学/1/101/f/1.html",
            "补后：book.bookUrl 可用 → 章节链接完整"
        );
        assert_eq!(
            ch[0].word_count.as_deref(),
            Some("5200字"),
            "补后：updateTime 规则 info = JS 模板串 `${{$.len}}字` 求值结果"
        );
        assert_eq!(
            ch[1].word_count.as_deref(),
            Some("4300字"),
            "补后：第二章字数同理"
        );
        // 补前：无 meta → 字面量 {"name":…} → book.bookUrl undefined
        // → `undefined/f/1.html` 断链（HEAD 行为）
        let ch2 = block_on(fetcher.parse_chapters_from_toc_body(
            &source,
            toc_url,
            toc_body.to_string(),
            "测试书",
            None,
            None,
            std::time::Instant::now(),
            toc_url, // [B-11] 无重定向：最终 URL = 请求 URL
        ))
        .expect("补前：目录解析本身仍成功（规则无异常，仅字段缺失）");
        assert!(
            ch2[0].url.contains("undefined"),
            "补前：字面量无 bookUrl → 链接断为 undefined/…，实际: {}",
            ch2[0].url
        );
    }

    #[test]
    fn test_fetch_data_uri_shushan_format() {
        use base64::Engine;
        let detail = r#"{"source":"书山聚合","url":"https://v1.vossc.com/detail?book_id=123"}"#;
        let b64 = base64::engine::general_purpose::STANDARD.encode(detail);
        let url = format!(r#"data:detailsUrl;base64,{},{{"type":"susan"}}"#, b64);
        let result = fetch_data_uri_content(&url);
        match result {
            Some(Ok(body)) => {
                eprintln!("body 前 120: {}", &body[..body.len().min(120)]);
                // 验证是否合法 hex（仅 0-9a-f 且长度为偶数）
                let hex_ok = body.len() % 2 == 0 && body.bytes().all(|b| b.is_ascii_hexdigit());
                eprintln!("合法 hex: {}", hex_ok);
            }
            other => eprintln!(
                "fetch_data_uri_content = {:?}",
                other.map(|r| r.map(|b| b.len()))
            ),
        }
    }

    // ─── [T3/T4/T5 换源变量链] 单测（2026-09-03）──────────────────────────

    /// T4：章节 variable JSON → AnalyzeUrl 变量表（值字符串化、坏输入容忍）
    #[test]
    fn test_chapter_url_variables() {
        let vars = chapter_url_variables(Some(r#"{"token":"abc","n":3}"#));
        assert_eq!(vars.get("token").map(String::as_str), Some("abc"));
        assert_eq!(vars.get("n").map(String::as_str), Some("3"));
        assert!(chapter_url_variables(Some("not-json")).is_empty());
        assert!(chapter_url_variables(Some("  ")).is_empty());
        assert!(chapter_url_variables(None).is_empty());
    }

    /// T4：变量合并——overlay（章节级）同名键覆盖 base（书级），均空 → None
    #[test]
    fn test_merge_variables_json_overlay_wins() {
        let base = r#"{"a":"1","b":"old"}"#;
        let overlay = r#"{"b":"new","c":true}"#;
        let merged = merge_variables_json(Some(base), Some(overlay)).unwrap();
        let v: serde_json::Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(v["a"], serde_json::json!("1"));
        assert_eq!(v["b"], serde_json::json!("new"));
        assert_eq!(v["c"], serde_json::json!(true));
        assert_eq!(merge_variables_json(None, None), None);
        assert_eq!(merge_variables_json(Some("not-json"), None), None);
        assert_eq!(
            merge_variables_json(Some(base), None).as_deref(),
            Some(base)
        );
    }

    /// T3：bookInfo 规则求值期间的 @put 级联导出为 WebBookInfo.variable
    #[test]
    fn test_parse_book_info_exports_put_variables() {
        use legado_core::models::rule::BookInfoRule;
        let source = BookSource {
            book_source_url: "https://example.com".to_string(),
            rule_book_info: Some(BookInfoRule {
                name: Some("class.name".to_string()),
                intro: Some("class.intro".to_string()),
                // intro 主规则求值后同元素上的 @put：token ← class.token 文本
                ..BookInfoRule::default()
            }),
            ..BookSource::default()
        };
        let body = "<html><body><div class='name'>解析书名</div><div class='intro'>简介</div><div class='token'>abc123</div></body></html>";
        // @put 挂在 intro 规则上：intro 主规则取文本，put 子规则 class.token
        // 对同一分析器内容求值（整 body），写入变量表
        let source = BookSource {
            rule_book_info: Some(BookInfoRule {
                name: Some("class.name".to_string()),
                intro: Some("class.intro@put:{token:class.token}".to_string()),
                ..BookInfoRule::default()
            }),
            ..source
        };
        let info = test_fetcher()
            .parse_book_info_from_body(
                &source,
                body.to_string(),
                "https://example.com/book/1",
                "https://example.com/book/1",
                false,
                "旧名",
                "旧作者",
            )
            .unwrap();

        let variable = info.variable.expect("@put 变量应被导出");
        let v: serde_json::Value = serde_json::from_str(&variable).unwrap();
        assert_eq!(v["token"], serde_json::json!("abc123"));
    }

    // ─── B1-B3 规则路径增强测试 ───────────────────────────────

    /// 构造带 bookInfo 规则的书源（canReName 可选）
    fn make_info_source(can_re_name: Option<&str>) -> BookSource {
        use legado_core::models::rule::BookInfoRule;
        BookSource {
            book_source_url: "https://example.com".to_string(),
            rule_book_info: Some(BookInfoRule {
                name: Some(".name".to_string()),
                author: Some(".author".to_string()),
                kind: Some(".kind".to_string()),
                word_count: Some(".wc".to_string()),
                cover_url: Some(".cover".to_string()),
                can_re_name: can_re_name.map(|s| s.to_string()),
                ..BookInfoRule::default()
            }),
            ..BookSource::default()
        }
    }

    const INFO_HTML: &str = "<html><body>\
<div class='name'>解析书名</div>\
<div class='author'>解析作者</div>\
<div class='kind'>科幻,悬疑</div>\
<div class='wc'>200万字</div>\
<div class='cover'>/covers/1.jpg</div>\
</body></html>";

    #[test]
    fn test_matches_book_url_pattern() {
        assert!(matches_book_url_pattern(
            r"https://example\.com/book/\d+",
            "https://example.com/book/123"
        ));
        assert!(!matches_book_url_pattern(
            r"https://example\.com/book/\d+",
            "https://example.com/search?q=x"
        ));
        // 非法正则静默返回 false
        assert!(!matches_book_url_pattern("[invalid", "https://example.com"));
    }

    /// [C7 审查 P1-2] lookaround pattern 必须仍能命中（不得静默失效）
    ///
    /// Rust `regex` crate 不支持 lookahead，`compile_regex_safe` 必然失败；
    /// 修复前直接返回 false，等价于该源永不匹配。Kotlin 原版用 JVM
    /// `Pattern`（支持 lookaround），语义是**能命中**——这里锚定同一语义。
    #[test]
    fn test_matches_book_url_pattern_lookahead_still_matches() {
        assert!(matches_book_url_pattern(
            r"https://example\.com/book/(?=123)\d+",
            "https://example.com/book/123"
        ));
        assert!(!matches_book_url_pattern(
            r"https://example\.com/book/(?=123)\d+",
            "https://example.com/book/456"
        ));
        // lookbehind（regex crate 同样不支持）：全匹配语义下 lookbehind 必须
        // 用在已被前置部分消费的位置，这里锚定「以 3 结尾」
        assert!(matches_book_url_pattern(
            r"https://example\.com/book/\d+(?<=3)",
            "https://example.com/book/123"
        ));
        assert!(!matches_book_url_pattern(
            r"https://example\.com/book/\d+(?<=3)",
            "https://example.com/book/124"
        ));
    }

    /// [C7 审查 P1-2] 仓内真实源「📂书斋阁」回归：lookahead 排除搜索页
    ///
    /// pattern 取自 `docs/evidence/batch34b/backup_b34b.json` 的真实书源；
    /// 修复前该源下沉 FFI 后永不匹配（「未找到匹配书源」）。
    #[test]
    fn test_matches_book_url_pattern_shuzhaige_lookahead_regression() {
        // 真实 pattern 原文（JSON 转义已还原）
        let pattern = r"https://www\.shuzhaige\.com/(?!e/search/).+/";
        // 书籍详情页：应命中
        assert!(
            matches_book_url_pattern(pattern, "https://www.shuzhaige.com/book/12345/"),
            "书斋阁书籍页必须命中（修复前 lookahead 编译失败 → 永不匹配）"
        );
        // 搜索页：lookahead 排除，不应命中
        assert!(
            !matches_book_url_pattern(pattern, "https://www.shuzhaige.com/e/search/?q=x"),
            "书斋阁搜索页应被 lookahead 排除"
        );
        // 同站其它路径（非搜索）：命中（pattern 结尾要求 `/`，真实站点 URL
        // 以目录斜杠收尾）
        assert!(matches_book_url_pattern(
            pattern,
            "https://www.shuzhaige.com/gudianwenxue/1.html/"
        ));
    }

    /// [C7 审查 P1-2] 锚定包装不占长度额度：1019..=1024 字节的合法 pattern
    /// 不得因「加锚后超限」被误拒
    #[test]
    fn test_matches_book_url_pattern_length_near_limit() {
        // 构造恰好 1024 字节的合法 pattern：`https://example\.com/` + 填充 + 结尾
        let head = r"https://example\.com/";
        let tail = r"/book/\d+";
        let filler_len = 1024 - head.len() - tail.len();
        let pattern = format!("{head}{}{tail}", "a".repeat(filler_len));
        assert_eq!(pattern.len(), 1024, "夹具应恰好 1024 字节");
        let url = format!("https://example.com/{}/book/7", "a".repeat(filler_len));
        assert!(
            matches_book_url_pattern(&pattern, &url),
            "1024 字节 pattern 加锚后仍须命中（长度上限按原始 pattern 判定）"
        );
        // 超过上限 1 字节：仍拒绝
        let too_long = format!("{pattern}a");
        assert_eq!(too_long.len(), 1025);
        assert!(!matches_book_url_pattern(&too_long, &url));
    }

    #[test]
    fn test_dedupe_by_book_url_keeps_first() {
        let results = vec![
            WebSearchResult::new("书A", "作者A", "url1", "src"),
            WebSearchResult::new("书A重复", "作者A", "url1", "src"),
            WebSearchResult::new("书B", "作者B", "url2", "src"),
        ];
        let deduped = dedupe_by_book_url(results);
        assert_eq!(deduped.len(), 2);
        assert_eq!(deduped[0].name, "书A"); // 保留首次出现
        assert_eq!(deduped[1].book_url, "url2");
    }

    #[test]
    fn test_dedupe_first_by_url() {
        let chapters = vec![
            WebChapter::new(0, "章1", "u1"),
            WebChapter::new(1, "章1重复", "u1"),
            WebChapter::new(2, "章2", "u2"),
        ];
        let deduped = dedupe_first_by_url(chapters);
        assert_eq!(deduped.len(), 2);
        assert_eq!(deduped[0].title, "章1");
    }

    #[test]
    fn test_dedupe_last_by_url_keeps_last_preserves_order() {
        let chapters = vec![
            WebChapter::new(0, "章1", "u1"),
            WebChapter::new(1, "章2", "u2"),
            WebChapter::new(2, "章1重复", "u1"),
        ];
        let deduped = dedupe_last_by_url(chapters);
        assert_eq!(deduped.len(), 2);
        // 保留最后一次出现，且保持原相对顺序 → [章2, 章1重复]
        assert_eq!(deduped[0].title, "章2");
        assert_eq!(deduped[1].title, "章1重复");
    }

    #[test]
    fn test_info_to_search_result() {
        let mut info = WebBookInfo::new("三体", "刘慈欣", "url1", "toc1");
        info.kind = Some("科幻".to_string());
        info.word_count = Some("200k".to_string());
        let r = info_to_search_result(info, "https://src");
        assert_eq!(r.name, "三体");
        assert_eq!(r.kind.as_deref(), Some("科幻"));
        assert_eq!(r.word_count.as_deref(), Some("200k"));
        assert_eq!(r.source_url, "https://src");
    }

    /// [P2-1 批13 审查] 空规则守卫：`eval_rule_string("")` 必须返回空串，
    /// 不得回退当前内容（对齐上游 `AnalyzeRule.getString` 空规则早退）；
    /// 整条规则非空的 `##` 纯替换（基础规则为空）语义保持不变。
    #[test]
    fn test_eval_rule_string_empty_rule_returns_empty_and_hash_replace_still_applies() {
        let html = "<html><body><div class=\"book\">正文广告</div></body></html>";
        let analyzer = construct_analyzer_with_js_lib(
            html.to_string(),
            "https://example.com/search".to_string(),
            "https://example.com",
            None,
        );

        assert_eq!(
            eval_rule_string(&analyzer, "").expect("空规则应成功"),
            "",
            "空规则必须返回空串（不得回退元素/页面 HTML）"
        );
        assert_eq!(
            eval_rule_string(&analyzer, "##广告##").expect("纯替换规则应成功"),
            "<html><body><div class=\"book\">正文</div></body></html>",
            "整条规则非空的 ## 纯替换仍应作用于当前内容"
        );
    }

    /// [P2-1 批13 审查] 搜索字段空规则：author/bookUrl/coverUrl 空规则不得
    /// 回退元素外层 HTML；bookUrl 空 → 回退响应最终 URL（baseUrl）；
    /// name 空 → 该元素跳过（对齐上游 `BookList.getSearchItem`）。
    #[test]
    fn test_search_empty_field_rules_do_not_leak_element_html() {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut buf = Vec::new();
                let mut byte = [0u8; 1];
                while !buf.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => buf.push(byte[0]),
                        _ => break,
                    }
                    if buf.len() > 16 * 1024 {
                        break;
                    }
                }
                let body = r#"<html><body><div class="book"><a class="name" href="/b/1">斗破苍穹</a></div></body></html>"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.flush();
            }
        });

        let base = format!("http://127.0.0.1:{port}");
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let fetcher = RealBookSourceFetcher::new(client);
        let make_source = |name_rule: &str| BookSource {
            book_source_url: base.clone(),
            book_source_name: "P2-1 空规则源".to_string(),
            search_url: Some(format!("{base}/search?q={{{{key}}}}")),
            rule_search: Some(SearchRule {
                book_list: Some("class.book".to_string()),
                name: Some(name_rule.to_string()),
                author: Some(String::new()),
                book_url: Some(String::new()),
                cover_url: Some(String::new()),
                intro: Some(String::new()),
                ..SearchRule::default()
            }),
            ..BookSource::default()
        };

        // author/bookUrl/coverUrl 空规则：不得产出 HTML，bookUrl 回退 baseUrl
        let results =
            block_on(fetcher.search(&make_source("class.name@text"), "kw", 1)).expect("搜索应成功");
        assert_eq!(results.len(), 1, "应解析出 1 条结果");
        let item = &results[0];
        assert_eq!(item.name, "斗破苍穹");
        assert_eq!(item.author, "", "author 空规则应产出空串而非元素 HTML");
        assert!(
            !item.author.contains("<div"),
            "author 不得回退元素外层 HTML: {:?}",
            item.author
        );
        assert_eq!(
            item.book_url,
            format!("{base}/search?q=kw"),
            "bookUrl 空规则应回退响应最终 URL（baseUrl）"
        );
        assert!(item.cover_url.is_none(), "coverUrl 空规则应解析为空");
        assert!(item.intro.is_none(), "intro 空规则应解析为空");

        // name 空规则：元素被跳过（上游 name 为空 → 不产出搜索项）
        let results = block_on(fetcher.search(&make_source(""), "kw", 1)).expect("搜索应成功");
        assert!(
            results.is_empty(),
            "name 空规则应跳过该元素（不得以元素 HTML 作为书名）: {results:?}"
        );
    }

    #[test]
    fn test_parse_book_info_can_rename_gating() {
        // 规则 canReName 为空 + 已有书名非空 → 不覆盖（保留已有）
        let source = make_info_source(None);
        let info = test_fetcher()
            .parse_book_info_from_body(
                &source,
                INFO_HTML.to_string(),
                "https://example.com/book/1",
                "https://example.com/book/1",
                true,
                "已有书名",
                "已有作者",
            )
            .unwrap();

        assert_eq!(info.name, "已有书名");
        assert_eq!(info.author, "已有作者");

        // 规则 canReName 非空 + can_re_name=true + 已有非空 → 覆盖
        let source2 = make_info_source(Some("true"));
        let info2 = test_fetcher()
            .parse_book_info_from_body(
                &source2,
                INFO_HTML.to_string(),
                "https://example.com/book/1",
                "https://example.com/book/1",
                true,
                "已有书名",
                "已有作者",
            )
            .unwrap();

        assert_eq!(info2.name, "解析书名");
        assert_eq!(info2.author, "解析作者");

        // 已有书名为空 → 无论 canReName 均填充
        let info3 = test_fetcher()
            .parse_book_info_from_body(
                &source,
                INFO_HTML.to_string(),
                "https://example.com/book/1",
                "https://example.com/book/1",
                true,
                "",
                "",
            )
            .unwrap();

        assert_eq!(info3.name, "解析书名");
    }

    #[test]
    fn test_parse_book_info_fields_and_absolutize() {
        let source = make_info_source(None);
        let info = test_fetcher()
            .parse_book_info_from_body(
                &source,
                INFO_HTML.to_string(),
                "https://example.com/book/1",
                "https://example.com/book/1",
                true,
                "",
                "",
            )
            .unwrap();

        // kind 原始字符串 + 拆分 categories
        assert_eq!(info.kind.as_deref(), Some("科幻,悬疑"));
        assert_eq!(
            info.categories,
            vec!["科幻".to_string(), "悬疑".to_string()]
        );
        // wordCount
        assert_eq!(info.word_count.as_deref(), Some("200万字"));
        // coverUrl 绝对化
        assert_eq!(
            info.cover_url.as_deref(),
            Some("https://example.com/covers/1.jpg")
        );
        // tocUrl 规则为空时回退 book_url
        assert_eq!(info.toc_url, "https://example.com/book/1");
    }

    #[test]
    fn test_parse_book_info_og_property_suffix() {
        use legado_core::models::rule::BookInfoRule;
        let source = BookSource {
            book_source_url: "http://www.shushun.cc".into(),
            rule_book_info: Some(BookInfoRule {
                name: Some("[property$=book_name]@content".into()),
                author: Some("[property$=author]@content".into()),
                ..BookInfoRule::default()
            }),
            ..BookSource::default()
        };
        let html = r#"<html><head>
<meta property="og:novel:book_name" content="一念永恒">
<meta property="og:novel:author" content="耳根">
</head></html>"#;
        let info = test_fetcher()
            .parse_book_info_from_body(
                &source,
                html.to_string(),
                "http://www.shushun.cc/read_81/",
                "http://www.shushun.cc/read_81/",
                true,
                "",
                "",
            )
            .unwrap();

        assert_eq!(info.name, "一念永恒");
        assert_eq!(info.author, "耳根");
        assert_eq!(info.book_url, "http://www.shushun.cc/read_81/");
    }

    // ─── 缺口① nextContentUrl 分页测试（审计 2026-08-06） ─────────────

    const PAGE1_HTML: &str = "<html><body>\
<div class='content'><p>第一页正文</p></div>\
<a class='next' href='/chap/1_2.html'>下一页</a>\
</body></html>";

    const PAGE2_HTML: &str = "<html><body>\
<div class='content'><p>第二页正文</p></div>\
<a class='next' href='/chap/1_3.html'>下一页</a>\
</body></html>";

    /// 第三页 next 指回第一页（构造循环，验证去重终止）
    const PAGE3_HTML: &str = "<html><body>\
<div class='content'><p>第三页正文</p></div>\
<a class='next' href='/chap/1.html'>下一页</a>\
</body></html>";

    /// 首页返回两个下一页 URL（验证多页分支且不递归）
    const PAGE_MULTI_HTML: &str = "<html><body>\
<div class='content'><p>多页首屏正文</p></div>\
<a class='next' href='/chap/2_a.html'>下一页</a>\
<a class='alt' href='/chap/2_b.html'>下一页</a>\
</body></html>";

    #[test]
    fn test_parse_content_page_single_next_url() {
        let (content, next_urls) = parse_content_page(
            PAGE1_HTML.to_string(),
            ".content@html",
            ".next@href",
            "https://example.com/chap/1.html",
            "https://example.com",
            false,
        );
        assert!(content.contains("第一页正文"));
        // 相对 URL 基于本页 URL 绝对化
        assert_eq!(
            next_urls,
            vec!["https://example.com/chap/1_2.html".to_string()]
        );
    }

    #[test]
    fn test_parse_content_page_empty_next_rule() {
        let (_, next_urls) = parse_content_page(
            PAGE1_HTML.to_string(),
            ".content@html",
            "",
            "https://example.com/chap/1.html",
            "https://example.com",
            false,
        );
        assert!(next_urls.is_empty());
    }

    #[test]
    fn test_parse_content_page_media_skips_formatting() {
        // 音视频源：正文原样返回，不走 HTML 净化
        let raw = "https://media.example.com/audio/1.mp3";
        let (content, _) = parse_content_page(
            raw.to_string(),
            "",
            "",
            "https://example.com/chap/1.html",
            "https://example.com",
            true,
        );
        assert_eq!(content, raw);
    }

    /// 视频 MPD 清单：以 `<` 开头须原文透传（normalize_content 识别为 Mpd，不剥标签）
    #[test]
    fn test_parse_content_page_media_mpd_passthrough() {
        let mpd =
            r#"<?xml version="1.0"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011"><Period/></MPD>"#;
        let (content, _) = parse_content_page(
            mpd.to_string(),
            "",
            "",
            "https://example.com/chap/1.html",
            "https://example.com",
            true,
        );
        assert_eq!(content, mpd);
        assert!(
            matches!(
                legado_core::video_state::VideoPlayerState::normalize_content(&content),
                Some(legado_core::video_state::VideoContent::Mpd(_))
            ),
            "钩子：UI 可用 normalize_content 识别 MPD"
        );
    }

    /// 视频空正文：normalize_content 接通后返回空串
    #[test]
    fn test_parse_content_page_media_empty() {
        let (content, _) = parse_content_page(
            "   ".to_string(),
            "",
            "",
            "https://example.com/chap/1.html",
            "https://example.com",
            true,
        );
        assert!(content.is_empty());
    }

    /// 回归（Task #24）：真实 95590 章节页 + 真实书源 ruleContent `.entry-content@html`。
    /// 该书源在实机报「正文为空」，此测试固定真实页面证明解析管线本身能抽到非空正文，
    /// 从而将「正文为空」根因锁定为数据/换源匹配错书（章节 URL 指向异书），而非解析代码 bug。
    #[test]
    fn test_parse_content_page_real_95590_entry_content() {
        // P2-1：夹具自 legado-ffi/tests/ 迁入本 crate tests/fixtures/（原名保留）
        let html = include_str!("../tests/fixtures/fixtures_95590_ch9.html");
        let (content, _next) = parse_content_page(
            html.to_string(),
            ".entry-content@html",
            "a[rel='next']@href",
            "https://www.95590.org/2014/05/55.html",
            "https://www.95590.org",
            false,
        );
        // 解析管线（CSS `.entry-content@html` + format_keep_img + unescape）应产出非空正文
        assert!(
            !content.trim().is_empty(),
            "真实页面经解析管线不应为空：说明解析代码正常"
        );
        // 校验确实抽到了正文段落文本
        assert!(
            content.contains("陈庆蓉") || content.contains("侯卫东"),
            "应抽取到章节正文段落文本"
        );
    }

    /// 脚本化响应的抓取闭包（离线模拟多页，不走真实网络）
    fn scripted_fetch(
        pages: std::collections::HashMap<String, String>,
    ) -> impl FnMut(
        String,
    ) -> std::pin::Pin<
        Box<dyn std::future::Future<Output = LegadoResult<String>> + Send>,
    > {
        move |url: String| {
            let body = pages.get(&url).cloned();
            Box::pin(
                async move { body.ok_or_else(|| LegadoError::Network(format!("404 for {url}"))) },
            )
        }
    }

    fn pagination_pages() -> std::collections::HashMap<String, String> {
        let mut pages = std::collections::HashMap::new();
        pages.insert(
            "https://example.com/chap/1_2.html".to_string(),
            PAGE2_HTML.to_string(),
        );
        pages.insert(
            "https://example.com/chap/1_3.html".to_string(),
            PAGE3_HTML.to_string(),
        );
        pages
    }

    #[test]
    fn test_next_content_url_pagination_concatenates_pages() {
        // 首页解析出下一页 → 串行拓三页（第三页 next 指回首页，去重终止）
        let (first_content, next_urls) = parse_content_page(
            PAGE1_HTML.to_string(),
            ".content@html",
            ".next@href",
            "https://example.com/chap/1.html",
            "https://example.com",
            false,
        );
        let result = block_on(fetch_paginated_content(
            first_content,
            next_urls,
            "https://example.com/chap/1.html",
            "https://example.com",
            ".content@html",
            ".next@href",
            false,
            None,
            None, // setup_script
            None,
            None,
            None,
            None,
            None, // book_meta：测试无 book 元信息（降级空 name 字面量）
            scripted_fetch(pagination_pages()),
        ));
        // 多页拼接（顺序 + \n 连接）
        let parts: Vec<&str> = result.split('\n').collect();
        assert_eq!(parts.len(), 3);
        assert!(parts[0].contains("第一页正文"));
        assert!(parts[1].contains("第二页正文"));
        assert!(parts[2].contains("第三页正文"));
        // 循环终止：首页正文仅出现一次（next 指回自身被去重拦截）
        assert_eq!(result.matches("第一页正文").count(), 1);
    }

    #[test]
    fn test_pagination_empty_next_rule_stops_at_first_page() {
        let (first_content, next_urls) = parse_content_page(
            PAGE1_HTML.to_string(),
            ".content@html",
            "", // 无 nextContentUrl 规则 → 单页行为不变
            "https://example.com/chap/1.html",
            "https://example.com",
            false,
        );
        let result = block_on(fetch_paginated_content(
            first_content,
            next_urls,
            "https://example.com/chap/1.html",
            "https://example.com",
            ".content@html",
            "",
            false,
            None,
            None, // setup_script
            None,
            None,
            None,
            None,
            None, // book_meta：测试无 book 元信息（降级空 name 字面量）
            scripted_fetch(pagination_pages()),
        ));
        assert!(result.contains("第一页正文"));
        assert!(!result.contains("第二页正文"));
    }

    /// [视角 B 猎捕 2026-09-24 | 缺陷 B-7 | 正文跨章污染] nextContentUrl 分页链
    /// 缺「命中下一章 URL 即截断」判定（API_CONTRACT.md:427 记为已知降级）：
    /// 章节末页的「下一页」链接指向**下一章**时，本函数会把下一章正文按页
    /// 拼接进本章（`\n` 连接），并继续沿链抓取，最多 99 页。
    ///
    /// 影响：真实书源（分页型站点末页 next 即下一章）在阅读器里会把下一章正文
    /// 混入本章，且下一章正文长度错误（后章内容重复出现）。
    /// 本用例给出可量化的红态证据，供主代理裁决是否升级修复。
    ///
    /// 期望：命中下一章 URL（同源目录里紧邻的章节地址）即截断，结果不含下一章正文。
    /// 实际：结果含「下一章正文」。
    #[test]
    fn red_pagination_follows_into_next_chapter() {
        const CUR_HTML: &str = "<html><body><div class='content'><p>本章第一页</p></div>\
<a class='next' href='/chap/8_2.html'>下一页</a></body></html>";
        const CUR_LAST_HTML: &str = "<html><body><div class='content'><p>本章第二页</p></div>\
<a class='next' href='/chap/9.html'>下一章</a></body></html>";
        const NEXT_CHAPTER_HTML: &str =
            "<html><body><div class='content'><p>下一章正文不应出现在本章</p></div>\
<a class='next' href='/chap/10.html'>下一章</a></body></html>";

        let mut pages = std::collections::HashMap::new();
        pages.insert(
            "https://example.com/chap/8_2.html".to_string(),
            CUR_LAST_HTML.to_string(),
        );
        pages.insert(
            "https://example.com/chap/9.html".to_string(),
            NEXT_CHAPTER_HTML.to_string(),
        );

        let (first_content, next_urls) = parse_content_page(
            CUR_HTML.to_string(),
            ".content@html",
            ".next@href",
            "https://example.com/chap/8.html", // 本章 URL（下一章为 /chap/9.html）
            "https://example.com",
            false,
        );
        let result = block_on(fetch_paginated_content(
            first_content,
            next_urls,
            "https://example.com/chap/8.html",
            "https://example.com",
            ".content@html",
            ".next@href",
            false,
            None,
            None,
            None,
            None,
            None,
            None,
            None,
            scripted_fetch(pages),
        ));

        assert!(result.contains("本章第一页"), "前置：本章首页正文应在");
        assert!(result.contains("本章第二页"), "前置：本章第二页正文应在");
        assert!(
            !result.contains("下一章正文"),
            "期望：分页链命中下一章 URL（/chap/9.html）应截断；实际正文混入下一章内容：{result}"
        );
    }

    #[test]
    fn test_pagination_multi_next_urls_fetch_each_without_recursion() {
        // 首页解析出两个下一页 URL → 各抓一页且不递归（对标原版并发分支 getNextPageUrl=false）
        let mut pages = std::collections::HashMap::new();
        pages.insert(
            "https://example.com/chap/2_a.html".to_string(),
            "<html><body><div class='content'><p>分卷A正文</p></div><a class='next' href='/chap/2_c.html'>下一页</a></body></html>"
                .to_string(),
        );
        pages.insert(
            "https://example.com/chap/2_b.html".to_string(),
            "<html><body><div class='content'><p>分卷B正文</p></div></body></html>".to_string(),
        );
        // 若递归则需抓 2_c.html，此处故意不提供（验证不递归）

        let (first_content, next_urls) = parse_content_page(
            PAGE_MULTI_HTML.to_string(),
            ".content@html",
            ".next@href&&.alt@href",
            "https://example.com/chap/2.html",
            "https://example.com",
            false,
        );
        assert_eq!(next_urls.len(), 2);

        let result = block_on(fetch_paginated_content(
            first_content,
            next_urls,
            "https://example.com/chap/2.html",
            "https://example.com",
            ".content@html",
            ".next@href&&.alt@href",
            false,
            None,
            None, // setup_script
            None,
            None,
            None,
            None,
            None, // book_meta：测试无 book 元信息（降级空 name 字面量）
            scripted_fetch(pages),
        ));
        let parts: Vec<&str> = result.split('\n').collect();
        assert_eq!(parts.len(), 3);
        assert!(parts[0].contains("多页首屏正文"));
        assert!(parts[1].contains("分卷A正文"));
        assert!(parts[2].contains("分卷B正文"));
    }

    #[test]
    fn test_pagination_max_pages_guard() {
        // 每页 next 都指向新的唯一 URL，验证页数上限保护终止（不死循环）
        let mut pages = std::collections::HashMap::new();
        for i in 1..=(MAX_CONTENT_PAGES + 5) {
            pages.insert(
                format!("https://example.com/p/{i}.html"),
                format!(
                    "<html><body><div class='content'><p>P{i}</p></div><a class='next' href='/p/{}.html'>next</a></body></html>",
                    i + 1
                ),
            );
        }
        let (first_content, next_urls) = parse_content_page(
            "<html><body><div class='content'><p>P0</p></div><a class='next' href='/p/1.html'>next</a></body></html>"
                .to_string(),
            ".content@html",
            ".next@href",
            "https://example.com/p/0.html",
            "https://example.com",
            false,
        );
        let result = block_on(fetch_paginated_content(
            first_content,
            next_urls,
            "https://example.com/p/0.html",
            "https://example.com",
            ".content@html",
            ".next@href",
            false,
            None,
            None, // setup_script
            None,
            None,
            None,
            None,
            None, // book_meta：测试无 book 元信息（降级空 name 字面量）
            scripted_fetch(pages),
        ));
        let parts: Vec<&str> = result.split('\n').collect();
        assert_eq!(
            parts.len(),
            MAX_CONTENT_PAGES,
            "页数上限保护应截断于 {MAX_CONTENT_PAGES} 页"
        );
    }

    /// P2-1（bc292ccf1f 审查）：分页正文（第 2..N 页）里的 JS 文件 API 必须
    /// 落在**本源**沙箱目录（与首页一致），不得落 `_shared`。
    ///
    /// 改前无完整 BookSource 的分页路径以空 tag 构造执行器 →
    /// `sandbox_scope_dir()` 返回 `_shared`：同源首页与后续页落盘目录不一致，
    /// 且所有书源的分页 JS 共用 `_shared`（跨源文件互见、可互相预置/删除）。
    #[test]
    #[cfg(feature = "quickjs")]
    fn test_pagination_content_js_file_api_lands_in_source_sandbox() {
        use std::time::{SystemTime, UNIX_EPOCH};

        use legado_js::host_api::current_source::with_current_source_tag;
        use legado_js::host_api::file_utils::default_sandbox_root;
        use legado_js::host_api::fs_policy::FsPolicy;

        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let port = spawn_html_server("p21-payload".to_string());
        let file_name = format!("p21-{}-{nanos}.bin", std::process::id());
        let download_url = format!("http://127.0.0.1:{port}/{file_name}");
        let source_url = format!(
            "https://p21.example.com/source-{}-{nanos}",
            std::process::id()
        );
        let other_source_url = format!(
            "https://p21-other.example.com/source-{}-{nanos}",
            std::process::id()
        );

        // 首页正文已由上层解析；这里只驱动分页第 2 页（source=None 分支），
        // 其 JS 规则执行 java.downloadFile。nextContentUrl 规则非空是分页
        // 循环的入口条件；第 2 页无 `.next` → 只跑一页。
        let content_rule = format!("<js>java.downloadFile('{download_url}')</js>");
        let page2_html = "<html><body>第二页</body></html>".to_string();
        let result = block_on(fetch_paginated_content(
            "第一页正文".to_string(),
            vec!["https://example.com/chap/1_2.html".to_string()],
            "https://example.com/chap/1.html",
            &source_url,
            &content_rule,
            ".next@href",
            false,
            None,
            None,
            None,
            None,
            None,
            None,
            None, // book_meta
            move |_url: String| {
                let page2_html = page2_html.clone();
                async move { Ok::<String, LegadoError>(page2_html) }
            },
        ));
        assert!(result.contains("第一页正文"), "首页正文应保留: {result}");

        // downloadFile 命名对齐上游（JsExtensions.kt:518-540）：
        // md5Encode16(完整 URL) + 类型后缀，不再是 URL 尾段
        let expected_name = format!(
            "{}.bin",
            legado_js::host_api::encoding::md5_encode_16(&download_url)
        );
        let expected_dir = with_current_source_tag(&source_url, default_sandbox_root);
        let expected_path = expected_dir.join(&expected_name);
        assert!(
            expected_path.is_file(),
            "分页 JS downloadFile 应落在本源沙箱目录 {}（实际返回: {result}）",
            expected_path.display()
        );
        assert_eq!(
            std::fs::read_to_string(&expected_path).unwrap(),
            "p21-payload",
            "下载内容应为回环服务器响应"
        );

        // 空 tag 的旧行为会落 `_shared`：不得出现
        let shared_path = std::env::temp_dir()
            .join("legado_js_cache")
            .join("_shared")
            .join(&expected_name);
        assert!(
            !shared_path.exists(),
            "分页正文文件 API 不得落 _shared: {}",
            shared_path.display()
        );

        // 跨源不可读：其他书源的受限策略不得解析本源沙箱路径
        let cross = with_current_source_tag(&other_source_url, || {
            FsPolicy::restricted().resolve_read_path(&expected_path.to_string_lossy())
        });
        assert!(
            cross.is_err(),
            "其他书源不得解析本源沙箱路径: {}",
            expected_path.display()
        );

        // 收尾
        let _ = std::fs::remove_file(&expected_path);
        let _ = std::fs::remove_dir(&expected_dir);
    }

    // ─── R1 subContent 单测（Task #134，对标 BookContent.kt L128-165） ─────

    #[test]
    fn test_fetch_sub_content_text_rule_appends_directly() {
        // 规则提取结果非 URL → 直接作为副内容返回，不发起二次请求
        let body = "<html><body><div class='content'>正文</div>\
                    <div class='sub'>作者有话说</div></body></html>";
        let result = block_on(fetch_sub_content(
            body.to_string(),
            ".sub@html",
            "https://example.com/chap/1.html",
            "https://example.com",
            None,
            |_url: String| async { panic!("文本副内容不应触发二次请求") },
        ));
        assert_eq!(
            result.as_deref(),
            Some("<div class=\"sub\">作者有话说</div>")
        );
    }

    #[test]
    fn test_fetch_sub_content_url_rule_triggers_second_request() {
        // 规则提取结果以 http 开头 → 发起二次请求，以响应体作为副内容
        // （对标 Kotlin AnalyzeUrl(mUrl = it).getStrResponseAwait().body）
        let body = "<html><body><div class='content'>正文</div>\
                    <a class='sublink' href='https://example.com/sub.html'>副</a></body></html>";
        let result = block_on(fetch_sub_content(
            body.to_string(),
            ".sublink@href",
            "https://example.com/chap/1.html",
            "https://example.com",
            None,
            |url: String| async move {
                assert_eq!(url, "https://example.com/sub.html");
                Ok("远程副内容正文".to_string())
            },
        ));
        assert_eq!(result.as_deref(), Some("远程副内容正文"));
    }

    #[test]
    fn test_fetch_sub_content_second_request_failure_ignored() {
        // 二次请求失败 → 返回 None（对标 Kotlin runCatching：不影响主正文）
        let body = "<html><body><a class='sublink' href='https://example.com/sub.html'>副</a></body></html>";
        let result = block_on(fetch_sub_content(
            body.to_string(),
            ".sublink@href",
            "https://example.com/chap/1.html",
            "https://example.com",
            None,
            |_url: String| async { Err(LegadoError::Network("500".into())) },
        ));
        assert!(result.is_none());
    }

    #[test]
    fn test_fetch_sub_content_empty_extract_returns_none() {
        // 规则提取结果为空 → 返回 None（无副内容可追加）
        let body = "<html><body><div class='content'>正文</div></body></html>";
        let result = block_on(fetch_sub_content(
            body.to_string(),
            ".nonexist@html",
            "https://example.com/chap/1.html",
            "https://example.com",
            None,
            |_url: String| async { panic!("空副内容不应触发二次请求") },
        ));
        assert!(result.is_none());
    }

    #[test]
    fn test_merge_sub_content_skips_media_to_protect_play_url() {
        // 视频/音频：副内容不得拼进正文（对齐 putDanmaku / putLyric）
        let mut video_body = "https://cdn.example/v.mp4".to_string();
        merge_sub_content_into_body(&mut video_body, "{\"danmaku\":[]}", true);
        assert_eq!(video_body, "https://cdn.example/v.mp4");

        let mut text_body = "第一章正文".to_string();
        merge_sub_content_into_body(&mut text_body, "作者有话说", false);
        assert_eq!(text_body, "第一章正文\n作者有话说");
    }

    // ─── [V-B1 §2.49] 媒体副内容捕获接线端到端（本地回环服务器） ─────────

    /// 启动一次性回环 HTTP 服务器，所有请求固定返回 `html`（GET，无请求体）
    fn spawn_html_server(html: String) -> u16 {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    html.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.write_all(html.as_bytes());
                let _ = stream.flush();
            }
        });
        port
    }

    /// 测试用捕获 sink：记录 (bookUrl, sourceUrl, chapterUrl, key, value) 调用
    type CapturedSubContent = Arc<Mutex<Vec<(String, String, String, String, String)>>>;

    #[test]
    fn test_get_content_video_does_not_merge_sub_content_but_captures() {
        let html = "<html><body><div class='content'>https://cdn.example/v.mp4</div>\
                    <div class='sub'>{\"danmaku\":[]}</div></body></html>";
        let port = spawn_html_server(html.to_string());
        let source_url = format!("http://127.0.0.1:{port}");
        let book_url = format!("{source_url}/book");
        let chapter_url = format!("{source_url}/chap/1.html");

        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let captured: CapturedSubContent = Arc::new(Mutex::new(Vec::new()));
        let sink_captured = Arc::clone(&captured);
        let deps = FetcherDeps::new(client).with_media_sub_content_sink(Arc::new(
            move |book, source, chapter, key, value| {
                sink_captured.lock().unwrap().push((
                    book.unwrap_or_default().to_string(),
                    source.to_string(),
                    chapter.to_string(),
                    key.to_string(),
                    value.to_string(),
                ));
            },
        ));
        let fetcher = RealBookSourceFetcher::with_deps(deps.clone());
        // 播种 (书源, 章节) → 书 映射（等价详情/目录阶段已走过的进程内 meta 缓存）
        record_chapter_list_cache(
            &deps,
            &book_url,
            &source_url,
            "",
            "视频测试书",
            "测试作者",
            &[WebChapter {
                index: 0,
                title: "第1集".to_string(),
                url: chapter_url.clone(),
                is_vip: false,
                is_volume: false,
                is_pay: false,
                tag: None,
                variable: None,
                word_count: None,
            }],
        );

        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": source_url,
            "bookSourceName": "V-B1 视频捕获测试源",
            "bookSourceType": 4,
            "ruleContent": {
                "content": ".content@html",
                "subContent": ".sub@html"
            }
        }))
        .expect("视频源 json");
        let chapter = WebChapter {
            index: 0,
            title: "第1集".to_string(),
            url: chapter_url.clone(),
            is_vip: false,
            is_volume: false,
            is_pay: false,
            tag: None,
            variable: None,
            word_count: None,
        };

        let content = block_on(fetcher.get_content(&source, &chapter)).expect("正文抓取应成功");
        assert!(
            !content.contains("danmaku"),
            "媒体分支副内容不得拼进播放链接正文: {content:?}"
        );
        assert!(
            content.contains("cdn.example/v.mp4"),
            "正文应保留播放链接: {content:?}"
        );

        let got = captured.lock().unwrap();
        assert_eq!(got.len(), 1, "sink 应恰好收到一次捕获: {got:?}");
        assert_eq!(got[0].0, book_url, "bookUrl 应取目录/详情阶段 meta 记录值");
        assert_eq!(got[0].1, source_url, "sourceUrl 应原样传给宿主供兜底反查");
        assert_eq!(got[0].2, chapter_url);
        assert_eq!(got[0].3, "danmaku", "视频源键名应为 danmaku");
        assert!(
            got[0].4.contains("danmaku"),
            "捕获值应为副内容原文: {:?}",
            got[0].4
        );
    }

    #[test]
    fn test_get_content_text_still_merges_sub_content_without_capture() {
        // 非媒体书源行为不变：副内容仍拼进正文，且不触发捕获 sink
        let html = "<html><body><div class='content'>第一章正文</div>\
                    <div class='sub'>作者有话说</div></body></html>";
        let port = spawn_html_server(html.to_string());
        let source_url = format!("http://127.0.0.1:{port}");
        let chapter_url = format!("{source_url}/chap/1.html");

        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let captured: CapturedSubContent = Arc::new(Mutex::new(Vec::new()));
        let sink_captured = Arc::clone(&captured);
        let deps = FetcherDeps::new(client).with_media_sub_content_sink(Arc::new(
            move |book, source, chapter, key, value| {
                sink_captured.lock().unwrap().push((
                    book.unwrap_or_default().to_string(),
                    source.to_string(),
                    chapter.to_string(),
                    key.to_string(),
                    value.to_string(),
                ));
            },
        ));
        let fetcher = RealBookSourceFetcher::with_deps(deps);

        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": source_url,
            "bookSourceName": "V-B1 文本测试源",
            "bookSourceType": 0,
            "ruleContent": {
                "content": ".content@html",
                "subContent": ".sub@html"
            }
        }))
        .expect("文本源 json");
        let chapter = WebChapter {
            index: 0,
            title: "第1章".to_string(),
            url: chapter_url,
            is_vip: false,
            is_volume: false,
            is_pay: false,
            tag: None,
            variable: None,
            word_count: None,
        };

        let content = block_on(fetcher.get_content(&source, &chapter)).expect("正文抓取应成功");
        assert!(
            content.contains("作者有话说"),
            "文本源副内容应仍拼进正文: {content:?}"
        );
        assert!(
            captured.lock().unwrap().is_empty(),
            "文本源不得触发媒体副内容捕获"
        );
    }

    // ─── R2 replaceRegex 单测（Task #134，对标 BookContent.kt L166-175） ────

    #[test]
    fn test_split_rule_replace_parts_syntax() {
        // 对标 AnalyzeRule.makeUpRule L819-829 的 ## 四段拆分
        let (base, rep) = split_rule_replace_parts(".content@html");
        assert_eq!(base, ".content@html");
        assert!(rep.is_none());

        let (base, rep) = split_rule_replace_parts("##广告##");
        assert_eq!(base, "");
        assert_eq!(rep, Some(("广告", "", false)));

        let (_, rep) = split_rule_replace_parts(".c@html##pat##rep");
        assert_eq!(rep, Some(("pat", "rep", false)));

        // 第四段存在（即使为空）→ replaceFirst=true
        let (_, rep) = split_rule_replace_parts("##pat##rep##");
        assert_eq!(rep, Some(("pat", "rep", true)));
    }

    #[test]
    fn test_apply_regex_replace_full_text() {
        // 全文替换分支（对标 result.replace(regex, replacement)）
        assert_eq!(
            apply_regex_replace("广告1正文广告2", "广告\\d", "", false),
            "正文"
        );
    }

    #[test]
    fn test_apply_regex_replace_capture_group() {
        // replacement 支持 $1 捕获组引用
        assert_eq!(
            apply_regex_replace("第1章 第2章", "第(\\d+)章", "Chapter $1", false),
            "Chapter 1 Chapter 2"
        );
    }

    #[test]
    fn test_apply_regex_replace_replace_first() {
        // replaceFirst 分支：仅取首个匹配段做替换
        // （对标 matcher.group(0).replaceFirst(regex, replacement)）
        assert_eq!(apply_regex_replace("aa bb aa", "aa", "X", true), "X");
        // 无匹配 → 返回空串
        assert_eq!(apply_regex_replace("bb cc", "aa", "X", true), "");
    }

    #[test]
    fn test_apply_regex_replace_no_match_empty_cross() {
        // P1-2 交叉断言：与解析器 `apply_hash_replace` 的
        // `$.v##zzz##REP###`（v="abc" → ""）语义一致——replaceFirst 无匹配
        // 返回空串（对标 Kotlin group(0).replaceFirst 的 else 分支）。
        assert_eq!(apply_regex_replace("abc", "zzz", "REP", true), "");
        // 有匹配时仅取首匹配段做替换、其余丢弃（与解析器同语义）
        assert_eq!(apply_regex_replace("abc", "b", "X", true), "X");
    }

    #[test]
    fn test_apply_regex_replace_invalid_regex_fallback() {
        // 正则非法降级字面量替换（对标 Kotlin runCatching 回退）
        assert_eq!(
            apply_regex_replace("a[unclosed b", "[unclosed", "X", false),
            "aX b"
        );
        // replaceFirst + 正则非法 → 直接返回 replacement（对标原版）
        assert_eq!(apply_regex_replace("abc", "[bad", "X", true), "X");
    }

    #[test]
    fn test_apply_content_replace_regex_trims_lines_then_replaces() {
        // 对标 BookContent.kt：先逐行 trim 再执行替换规则
        let result = apply_content_replace_regex(
            "  第一行  \n  第二行广告  ".to_string(),
            "##广告##",
            "https://example.com/c.html",
            "https://example.com",
            None,
        )
        .unwrap();

        assert_eq!(result, "第一行\n第二行");
    }

    #[test]
    fn test_apply_content_replace_regex_with_base_rule() {
        // 基础规则非空：先按规则提取再替换（纯替换规则场景基础规则为空见上例）
        let result = apply_content_replace_regex(
            "广告前<div class='c'>正文广告</div>广告后".to_string(),
            ".c@text##广告##",
            "https://example.com/c.html",
            "https://example.com",
            None,
        )
        .unwrap();

        assert_eq!(result, "正文");
    }

    // ─── jsLib 注入正文链路（2026-08-10 | Reasonix） ─────────────────────
    // 漫画/视频源 ruleContent 常以 `<js>eval(String(Reload('...')))</js>` 引用
    // jsLib 定义的函数；正文解析必须注入 jsLib，否则 JS 抛错 → 正文为空。

    #[test]
    #[cfg(feature = "quickjs")]
    fn test_parse_content_page_with_js_lib_resolves_lib_function() {
        // 原版语义：jsLib 的 Reload(url) 网络加载远端 JS 代码串并返回，
        // 模板 `<js>eval(String(Reload('...')))</js>` 执行该代码取回 URL 字面量
        let js_lib = "function Reload(u) { return 'String(\"https://img.example.com/p1.jpg\")'; }";
        let rule = "<js>eval(String(Reload('https://cdn.example.com/loader.js')))</js>";
        let (content, _) = parse_content_page_with_js_lib(
            "<html><body>忽略</body></html>".to_string(),
            rule,
            "",
            "https://manga.example.com/chapter/1.html",
            "https://manga.example.com",
            false,
            Some(js_lib),
            None,
        );
        assert!(
            content.contains("https://img.example.com/p1.jpg"),
            "jsLib 注入后应解析出图片地址，实际: {content}"
        );
    }

    #[test]
    fn test_parse_content_page_without_js_lib_degrades() {
        // 无 jsLib（旧行为）时库函数未定义 → 模板求值失败 → 无库调用结果。
        // 注意：source_tag 须与注入测试不同（引擎按 tag 复用，jsLib 副作用残留）
        let rule = "<js>eval(String(Reload('https://img.example.com/p1.jpg')))</js>";
        let (content, _) = parse_content_page_with_js_lib(
            "<html><body>忽略</body></html>".to_string(),
            rule,
            "",
            "https://manga.example.com/chapter/1.html",
            "no_js_lib_tag.example.com",
            false,
            None,
            None,
        );
        assert!(
            !content.contains("img.example.com"),
            "无 jsLib 时不应解析出库函数结果，实际: {content}"
        );
    }

    /// 离线：伪七猫 play HTML + @js 规则应抽出 m3u8
    #[test]
    #[cfg(feature = "quickjs")]
    fn qmao_js_rule_extracts_m3u8_from_saved_html() {
        let html_path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/tests/fixtures/qmao_play_full.html"
        );
        let html = std::fs::read_to_string(html_path).expect("qmao_play_full.html");
        // 与 legado-ffi/src/api/web_book.rs 测试同源副本，改动须双同步（见 tests/fixtures/README.md）
        let json = include_str!("../tests/fixtures/qmao_min_source.json");
        let source: BookSource = serde_json::from_str(json).unwrap();
        let rule = source
            .rule_content
            .as_ref()
            .and_then(|r| r.content.as_deref())
            .unwrap();

        let analyzer = crate::js_adapter::construct_analyzer_with_js_lib(
            html,
            "https://www.qmao.net/vodplay/27017-1-1.html".into(),
            "https://www.qmao.net",
            None,
        );
        let out = match analyzer.get_string(rule) {
            Ok(s) => s,
            Err(e) => panic!("get_string err: {e}"),
        };
        eprintln!("offline js out={out}");
        assert!(
            out.contains(".m3u8") || out.contains(".mp4"),
            "js rule should extract media url, got: {out}"
        );
    }

    #[test]
    fn test_sniff_source_regex_url_from_html() {
        let html = r#"<html><body>
            <script src="/player.js"></script>
            <video src="https://cdn.example.com/a.m3u8?token=1"></video>
            </body></html>"#;
        let hit = sniff_source_regex_url(html, r".*\.m3u8.*").expect("should sniff");
        assert!(hit.contains(".m3u8"), "hit={hit}");
    }

    #[test]
    fn test_apply_content_web_hooks_source_regex() {
        let html = r#"<a href="https://cdn.example.com/v.mp4">play</a>"#;
        let rule = ContentRule {
            source_regex: Some(r".*\.mp4.*".into()),
            ..ContentRule::default()
        };
        let out = apply_content_web_hooks(
            html.into(),
            Some(&rule),
            "https://example.com/c",
            "https://example.com",
            None,
        );
        assert_eq!(out, "https://cdn.example.com/v.mp4");
    }

    // N5: 字数正则（对标原版 AppPattern.wordCountRegex）
    #[test]
    fn word_count_regex_extraction() {
        let re = super::word_count_regex();
        // 纯前缀 / 字数前缀（含全半角冒号顿号）/ 空白前缀
        assert_eq!(
            re.captures("2510字")
                .and_then(|c| c.get(1))
                .map(|m| m.as_str()),
            Some("2510字")
        );
        assert_eq!(
            re.captures("字数：2510字")
                .and_then(|c| c.get(1))
                .map(|m| m.as_str()),
            Some("2510字")
        );
        assert_eq!(
            re.captures("字数: 3.2万字")
                .and_then(|c| c.get(1))
                .map(|m| m.as_str()),
            Some("3.2万字")
        );
        assert_eq!(
            re.captures(" 1200字")
                .and_then(|c| c.get(1))
                .map(|m| m.as_str()),
            Some("1200字")
        );
        // 无字数文本不匹配
        assert!(re.captures("2026-01-01").is_none());
        assert!(re.captures("").is_none());
    }

    // ─── 写侧 CookieJar 门控（批 1：标记头机制） ─────────────────────

    /// 测试用记录型 Cookie 持久化后端（写侧落库断言）
    ///
    /// `save` 与生产 `DbCookiePersistence` 同语义：载荷是本次变更键
    /// （P1-1），按键并集合并、同名 incoming 胜。
    #[derive(Default)]
    struct RecordingPersistence {
        data: Mutex<HashMap<String, String>>,
    }

    impl legado_net::CookiePersistence for RecordingPersistence {
        fn load_all(&self) -> Vec<(String, String)> {
            self.data
                .lock()
                .unwrap()
                .iter()
                .map(|(k, v)| (k.clone(), v.clone()))
                .collect()
        }

        fn save(&self, tag: &str, cookie: &str) {
            let mut data = self.data.lock().unwrap();
            let merged = match data.get(tag) {
                Some(existing) => {
                    legado_net::cookie_store::CookieStore::merge_cookies_str(existing, cookie)
                        .unwrap_or_else(|| cookie.to_string())
                }
                None => cookie.to_string(),
            };
            data.insert(tag.to_string(), merged);
        }
    }

    /// 回环服务器：记录每个请求的头全文，响应 200 + `Set-Cookie` + 最小 HTML。
    ///
    /// 返回 `(端口, 收到的请求头列表)`；头在写响应前记录，断言无竞态。
    fn spawn_set_cookie_html_server() -> (u16, Arc<Mutex<Vec<String>>>) {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_srv = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                if let Ok(mut guard) = seen_srv.lock() {
                    guard.push(String::from_utf8_lossy(&head).to_string());
                }
                let body = r#"<html><body><div id="content">正文内容</div></body></html>"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nSet-Cookie: gate_e2e=on\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.flush();
            }
        });
        (port, seen)
    }

    /// 主链路标记注入单测（`parse_source_headers` 是 fetch_page/fetch_simple/
    /// 目录分页全链路的书源头来源）：
    /// 开（缺键 JSON 导入 → Some(true)）→ 补标记；关/None → 不补；
    /// 规则 header 已有同名键 → 只补不覆盖。
    #[test]
    fn test_parse_source_headers_injects_cookie_jar_marker_by_gate() {
        let fetcher = test_fetcher();

        // 开：缺键 JSON 导入 → Some(true)（与 core serde 测试联动）
        let source: BookSource = serde_json::from_str(
            r#"{"bookSourceUrl":"https://gated-on.test","bookSourceName":"开"}"#,
        )
        .unwrap();
        assert_eq!(source.enabled_cookie_jar, Some(true));
        let headers = fetcher
            .parse_source_headers(&source)
            .expect("开启源应产出 headers（含标记头）");
        assert_eq!(
            headers
                .get(legado_net::COOKIE_JAR_HEADER)
                .map(String::as_str),
            Some("1"),
            "开启源必须补写侧标记头"
        );

        // 关：Some(false) → 不补（无其他 header 时返回 None）
        let source = BookSource {
            book_source_url: "https://gated-off.test".into(),
            book_source_name: "关".into(),
            enabled_cookie_jar: Some(false),
            ..BookSource::default()
        };
        assert!(fetcher.parse_source_headers(&source).is_none());

        // None（DB 旧行 NULL / 显式 null）→ 按关，不补
        let source = BookSource {
            book_source_url: "https://gated-none.test".into(),
            book_source_name: "None".into(),
            enabled_cookie_jar: None,
            ..BookSource::default()
        };
        assert!(fetcher.parse_source_headers(&source).is_none());

        // 规则 header 已有同名键 → 只补不覆盖（值保持原样；存在即门控开启，
        // 与上游「存在即启用」判定一致）
        let source = BookSource {
            book_source_url: "https://gated-rule.test".into(),
            book_source_name: "规则同名".into(),
            enabled_cookie_jar: Some(true),
            header: Some(r#"{"CookieJar":"rule-val"}"#.into()),
            ..BookSource::default()
        };
        let headers = fetcher.parse_source_headers(&source).unwrap();
        assert_eq!(
            headers
                .get(legado_net::COOKIE_JAR_HEADER)
                .map(String::as_str),
            Some("rule-val"),
            "规则 header 优先：标记头只补不覆盖"
        );
    }

    /// 构造带登录头注入的 fetcher（登录头只对 `source_url` 命中）
    fn fetcher_with_login_header(source_url: &str, header_json: &str) -> RealBookSourceFetcher {
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let tag = source_url.to_string();
        let json = header_json.to_string();
        let deps = FetcherDeps::new(client).with_login_header(Arc::new(move |url: &str| {
            if url == tag {
                Some(json.clone())
            } else {
                None
            }
        }));
        RealBookSourceFetcher::with_deps(deps)
    }

    /// 构造最简正文书源（`#content@text`）
    fn login_header_probe_source(source_url: &str) -> BookSource {
        serde_json::from_value(serde_json::json!({
            "bookSourceUrl": source_url,
            "bookSourceName": "登录头同站门控",
            "ruleContent": { "content": "#content@text" }
        }))
        .expect("书源 json")
    }

    fn login_header_probe_chapter(url: String) -> WebChapter {
        WebChapter {
            index: 0,
            title: "第1章".to_string(),
            url,
            is_vip: false,
            is_volume: false,
            is_pay: false,
            tag: None,
            variable: None,
            word_count: None,
        }
    }

    /// 原版 #1099（`AnalyzeUrl.isLoginHeaderSite`）：登录头只发同站请求。
    /// 正文 URL 落在第三方 CDN/异域时不得携带登录头——改前无条件合并
    /// （`parse_source_headers` 只要 `login_header_for` 有值就 extend）→ 本用例红。
    #[test]
    fn test_login_header_not_sent_to_cross_site_content() {
        let (port, seen) = spawn_set_cookie_html_server();
        let fetch_url = format!("http://127.0.0.1:{port}/chap/1.html");
        let fetcher = fetcher_with_login_header(
            "https://source.example.com",
            r#"{"X-Login-Token":"secret"}"#,
        );
        let source = login_header_probe_source("https://source.example.com");
        let chapter = login_header_probe_chapter(fetch_url);

        let content = block_on(fetcher.get_content(&source, &chapter)).expect("正文抓取应成功");
        assert!(content.contains("正文内容"), "正文解析应成功: {content:?}");
        let seen = seen.lock().unwrap();
        let head = seen.first().expect("回环服务器应收到请求");
        assert!(
            !head.to_ascii_lowercase().contains("x-login-token"),
            "跨域正文请求不得携带登录头: {head}"
        );
    }

    /// 同站正文请求仍须携带登录头（IP 字面量按自身为 eTLD+1）
    #[test]
    fn test_login_header_sent_to_same_site_content() {
        let (port, seen) = spawn_set_cookie_html_server();
        let fetch_url = format!("http://127.0.0.1:{port}/chap/1.html");
        let source_url = format!("http://127.0.0.1:{port}");
        let fetcher = fetcher_with_login_header(&source_url, r#"{"X-Login-Token":"secret"}"#);
        let source = login_header_probe_source(&source_url);
        let chapter = login_header_probe_chapter(fetch_url);

        block_on(fetcher.get_content(&source, &chapter)).expect("正文抓取应成功");
        let seen = seen.lock().unwrap();
        let head = seen.first().expect("回环服务器应收到请求");
        assert!(
            head.to_ascii_lowercase().contains("x-login-token: secret"),
            "同站正文请求必须携带登录头: {head}"
        );
    }

    /// 无法判定书源域名（书源 key 非 URL）→ 保持旧行为：仍附加登录头
    #[test]
    fn test_login_header_fallback_when_source_url_unparseable() {
        let (port, seen) = spawn_set_cookie_html_server();
        let fetch_url = format!("http://127.0.0.1:{port}/chap/1.html");
        let fetcher =
            fetcher_with_login_header("not-a-url-source-key", r#"{"X-Login-Token":"secret"}"#);
        let source = login_header_probe_source("not-a-url-source-key");
        let chapter = login_header_probe_chapter(fetch_url);

        block_on(fetcher.get_content(&source, &chapter)).expect("正文抓取应成功");
        let seen = seen.lock().unwrap();
        let head = seen.first().expect("回环服务器应收到请求");
        assert!(
            head.to_ascii_lowercase().contains("x-login-token: secret"),
            "无法判定域名时必须保持旧行为（附加登录头）: {head}"
        );
    }

    /// 同站判定规则表（eTLD+1，与 Cookie 域键同一实现）
    #[test]
    fn test_is_login_header_site_etld1_rules() {
        // 同 eTLD+1 的子域/协议/端口差异 → 同站
        assert!(is_login_header_site(
            "https://www.example.com/",
            "https://m.example.com/x",
            None
        ));
        assert!(is_login_header_site(
            "https://www.example.com/",
            "http://example.com/x",
            None
        ));
        // 多段公共后缀（com.cn）
        assert!(is_login_header_site(
            "https://www.a.com.cn/",
            "https://b.a.com.cn/x",
            None
        ));
        assert!(!is_login_header_site(
            "https://www.a.com.cn/",
            "https://b.example.com/x",
            None
        ));
        // 跨域 CDN → 不同站
        assert!(!is_login_header_site(
            "https://www.example.com/",
            "https://cdn.example.net/x",
            None
        ));
        // 私有后缀（github.io）按注册域判定：不同用户子域非同站
        assert!(!is_login_header_site(
            "https://a.github.io/",
            "https://b.github.io/x",
            None
        ));
        // IP 字面量以自身为键（端口/路径无关）
        assert!(is_login_header_site(
            "http://127.0.0.1:8080/",
            "http://127.0.0.1:9090/x",
            None
        ));
        assert!(!is_login_header_site(
            "http://127.0.0.1:8080/",
            "http://127.0.0.2:8080/x",
            None
        ));
        // localhost 单段主机按自身为键
        assert!(is_login_header_site(
            "http://localhost:8080/",
            "http://localhost/x",
            None
        ));
        // 书源 key 带 `#tag` 后缀不影响主机解析
        assert!(is_login_header_site(
            "https://www.example.com#tag",
            "https://m.example.com/x",
            None
        ));
        // 主机大小写不敏感
        assert!(is_login_header_site(
            "https://WWW.EXAMPLE.COM/",
            "https://m.Example.Com/x",
            None
        ));
    }

    /// 相对链接按 baseUrl 解析后判定；无法判定域名 → 旧行为（附加）
    #[test]
    fn test_is_login_header_site_relative_and_fallback() {
        // 相对路径绝对化后与书源同站
        assert!(is_login_header_site(
            "https://www.example.com/",
            "/chap/1.html",
            Some("https://www.example.com/toc/")
        ));
        assert!(is_login_header_site(
            "https://www.example.com/",
            "chap/1.html",
            Some("https://www.example.com/toc/")
        ));
        // 相对路径按跨域 base 绝对化后不同站
        assert!(!is_login_header_site(
            "https://www.example.com/",
            "/chap/1.html",
            Some("https://cdn.example.net/toc/")
        ));
        // 无 base → 无法判定 → 旧行为（附加）
        assert!(is_login_header_site(
            "https://www.example.com/",
            "/chap/1.html",
            None
        ));
        // 书源 URL 无法解析 → 旧行为
        assert!(is_login_header_site(
            "not-a-url",
            "https://cdn.example.net/x",
            None
        ));
        assert!(is_login_header_site("", "https://cdn.example.net/x", None));
        // 目标无法解析（data: URI）→ 旧行为
        assert!(is_login_header_site(
            "https://www.example.com/",
            "data:text/plain,hi",
            None
        ));
    }

    /// `parse_source_headers`（兼容入口）保持旧行为：无条件合并登录头
    #[test]
    fn test_parse_source_headers_keeps_legacy_merged_login_header() {
        let fetcher = fetcher_with_login_header(
            "https://legacy.example.com",
            r#"{"Authorization":"Bearer legacy"}"#,
        );
        let source = BookSource {
            book_source_url: "https://legacy.example.com".into(),
            book_source_name: "兼容入口".into(),
            ..BookSource::default()
        };
        let headers = fetcher.parse_source_headers(&source).expect("应有 header");
        assert_eq!(
            headers.get("Authorization").map(String::as_str),
            Some("Bearer legacy"),
            "兼容入口必须保持旧行为（无条件合并登录头）"
        );
    }

    /// 审查 P1-1（book 路径）：`fetch_page` 合并源 header 后必须剔除 `proxy`
    /// 键——它是代理配置而非 HTTP 头（上游 `AnalyzeUrl.kt:142-146` 同样从
    /// headerMap 删除），不得随请求外泄；其他源 header 照常透传。
    ///
    /// [批2a 更新] `proxy` 键现已接入主链（经 reqwest 代理发送），故夹具改用
    /// 本地回环代理服务器承接请求：既验证代理消费，也验证 `proxy` 伪头不随
    /// 请求外发、静态源 header 照常透传。
    #[test]
    fn test_fetch_page_strips_proxy_header_from_source_headers() {
        let (proxy_port, seen) =
            spawn_loopback_server(r#"<html><body><div id="content">正文内容</div></body></html>"#);
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let fetcher = RealBookSourceFetcher::new(client);
        let source_headers = HashMap::from([
            (
                "proxy".to_string(),
                format!("http://127.0.0.1:{proxy_port}"),
            ),
            ("X-Rss-Test".to_string(), "v".to_string()),
        ]);
        let analyze_url = AnalyzeUrl::new(
            "http://proxy-target.invalid/page",
            None,
            None,
            "http://proxy-target.invalid/",
            None,
        );

        let body = block_on(fetcher.fetch_url(&analyze_url, Some(&source_headers)))
            .expect("经本地代理取页应成功");

        assert!(body.contains("正文内容"));
        let seen = seen.lock().unwrap();
        let head = seen.first().expect("回环代理服务器应收到 1 次请求");
        let lower = head.to_ascii_lowercase();
        assert!(lower.contains("x-rss-test: v"), "源 header 应透传: {head}");
        assert!(
            !head
                .lines()
                .any(|line| line.to_ascii_lowercase().starts_with("proxy:")),
            "`proxy` 配置键不得作为 HTTP 头发送: {head}"
        );
    }

    /// 多主机回环夹具：绑 `0.0.0.0`，`127.0.0.1`（同站）与 `127.0.0.2`
    /// （跨域，eTLD+1 不同）同端口均可访问；记录每次请求头。
    ///
    /// 批29b 审查 P2-3/P2-6/P2-7 专用（并发/串行 nextTocUrl 分页门控）。
    fn spawn_toc_paging_server() -> (u16, Arc<Mutex<Vec<String>>>) {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("0.0.0.0:0").expect("bind 多主机回环服务器");
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_srv = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let head = String::from_utf8_lossy(&head).to_string();
                let target = head
                    .lines()
                    .next()
                    .unwrap_or("")
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("/")
                    .to_string();
                let path = target.split('?').next().unwrap_or("/");
                if let Ok(mut guard) = seen_srv.lock() {
                    guard.push(head);
                }
                let body = match path {
                    // 并发分支：2 个跨域分页 URL（>1 → mapAsync）
                    "/toc/first" => format!(
                        r#"{{"rows":[{{"name":"第一章","url":"/c/1"}}],"nextPages":["http://127.0.0.2:{port}/toc/p2","http://127.0.0.2:{port}/toc/p3"]}}"#
                    ),
                    "/toc/p2" => r#"{"rows":[{"name":"第二章","url":"/c/2"}]}"#.to_string(),
                    "/toc/p3" => r#"{"rows":[{"name":"第三章","url":"/c/3"}]}"#.to_string(),
                    // 串行分支：1 个跨域分页 URL
                    "/toc/serial" => format!(
                        r#"{{"rows":[{{"name":"第一章","url":"/c/1"}}],"nextPage":"http://127.0.0.2:{port}/toc/serial2"}}"#
                    ),
                    "/toc/serial2" => r#"{"rows":[{"name":"第二章","url":"/c/2"}]}"#.to_string(),
                    _ => r#"{"rows":[]}"#.to_string(),
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.flush();
            }
        });
        (port, seen)
    }

    /// 从记录中取「请求 target 以 `path` 开头」的那条请求头
    fn head_for_path<'a>(seen: &'a [String], path: &str) -> &'a str {
        seen.iter()
            .find(|head| {
                head.lines()
                    .next()
                    .unwrap_or("")
                    .split_whitespace()
                    .nth(1)
                    .is_some_and(|target| target.starts_with(path))
            })
            .unwrap_or_else(|| panic!("回环服务器应收到 {path} 请求: {seen:?}"))
    }

    fn has_login_token(head: &str) -> bool {
        head.to_ascii_lowercase().contains("x-login-token: secret")
    }

    fn has_proxy_header(head: &str) -> bool {
        head.lines()
            .any(|line| line.to_ascii_lowercase().starts_with("proxy:"))
    }

    /// 批29b 审查 P2-3（负例①）/P2-6：并发 nextTocUrl 分页跨域页不得携带
    /// 登录头，且源 header 的 `proxy` 伪头不得外泄（本分支直发 client，改前
    /// 既无门控也无剔除 → 本用例红）；同站首页仍带登录头（正向对照）。
    #[test]
    fn test_concurrent_next_toc_cross_site_omits_login_header_and_proxy() {
        let (port, seen) = spawn_toc_paging_server();
        let same_site = format!("http://127.0.0.1:{port}");
        let fetcher = fetcher_with_login_header(&same_site, r#"{"X-Login-Token":"secret"}"#);
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": same_site,
            "bookSourceName": "并发分页门控",
            // [批2a] proxy 已接主链：空值不派生代理（避免把回环分页路由到不可达
            // 代理）；仍验证 `proxy` 伪头被剔除不出网。非空代理路由由
            // `test_url_option_proxy_routes_via_reqwest_proxy` /
            // `test_source_header_proxy_routes_and_static_header_sent` 覆盖。
            "header": r#"{"proxy":"","X-Static":"v"}"#,
            "ruleToc": {
                "chapterList": "$.rows",
                "chapterName": "$.name",
                "chapterUrl": "$.url",
                "nextTocUrl": "$.nextPages[*]"
            }
        }))
        .expect("书源 json");

        let chapters = block_on(fetcher.get_chapters_with_vars(
            &source,
            &format!("{same_site}/toc/first"),
            &HashMap::new(),
        ))
        .expect("目录抓取应成功");
        assert_eq!(chapters.len(), 3, "首抓 1 章 + 两个并发分页各 1 章");

        let seen = seen.lock().unwrap();
        let first = head_for_path(&seen, "/toc/first");
        assert!(has_login_token(first), "同站首页应携带登录头: {first}");
        assert!(!has_proxy_header(first), "首页不得发送 proxy 伪头: {first}");

        for path in ["/toc/p2", "/toc/p3"] {
            let page = head_for_path(&seen, path);
            assert!(
                !has_login_token(page),
                "并发 nextToc 跨域页不得携带登录头（{path}）: {page}"
            );
            assert!(
                !has_proxy_header(page),
                "并发分页不得发送 proxy 伪头（{path}）: {page}"
            );
            assert!(
                page.to_ascii_lowercase().contains("x-static: v"),
                "静态源 header 应照常透传（{path}）: {page}"
            );
        }
    }

    /// 批29b 审查 P2-7：串行 nextTocUrl 分页改为「入口解析 header 集一次、
    /// 逐页 for_request 门控」后行为不变——同站首页带登录头，跨域下一页不带。
    #[test]
    fn test_serial_next_toc_gates_login_header_per_page() {
        let (port, seen) = spawn_toc_paging_server();
        let same_site = format!("http://127.0.0.1:{port}");
        let fetcher = fetcher_with_login_header(&same_site, r#"{"X-Login-Token":"secret"}"#);
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": same_site,
            "bookSourceName": "串行分页门控",
            // [批2a] proxy 已接主链：空值不派生代理；仍验证 `proxy` 伪头被剔除
            "header": r#"{"proxy":"","X-Static":"v"}"#,
            "ruleToc": {
                "chapterList": "$.rows",
                "chapterName": "$.name",
                "chapterUrl": "$.url",
                "nextTocUrl": "$.nextPage"
            }
        }))
        .expect("书源 json");

        let chapters = block_on(fetcher.get_chapters_with_vars(
            &source,
            &format!("{same_site}/toc/serial"),
            &HashMap::new(),
        ))
        .expect("目录抓取应成功");
        assert_eq!(chapters.len(), 2, "首抓 1 章 + 串行下一页 1 章");

        let seen = seen.lock().unwrap();
        let first = head_for_path(&seen, "/toc/serial");
        assert!(has_login_token(first), "同站首页应携带登录头: {first}");
        let next = head_for_path(&seen, "/toc/serial2");
        assert!(
            !has_login_token(next),
            "串行 nextToc 跨域页不得携带登录头: {next}"
        );
        assert!(
            !has_proxy_header(next),
            "串行分页不得发送 proxy 伪头: {next}"
        );
        assert!(
            next.to_ascii_lowercase().contains("x-static: v"),
            "静态源 header 应照常透传: {next}"
        );
    }

    /// 显式开关版标记 helper（批 2 收尾，封面规则链复用）三态：
    /// Some(true) → 补；Some(false)/None → 不补；同名键 → 只补不覆盖。
    #[test]
    fn test_apply_cookie_jar_marker_by_flag_three_states() {
        // 开 → 补（空 headers 也产出标记）
        let mut headers = HashMap::new();
        apply_cookie_jar_marker_by_flag(&mut headers, Some(true));
        assert_eq!(
            headers
                .get(legado_net::COOKIE_JAR_HEADER)
                .map(String::as_str),
            Some("1"),
            "Some(true) 必须补标记"
        );

        // 关 / None → 不补
        for disabled in [Some(false), None] {
            let mut headers = HashMap::new();
            apply_cookie_jar_marker_by_flag(&mut headers, disabled);
            assert!(
                headers.is_empty(),
                "非 Some(true) 不得补标记（None 按关）: {disabled:?}"
            );
        }

        // 同名键（大小写不敏感）→ 只补不覆盖
        let mut headers = HashMap::new();
        headers.insert("cookiejar".to_string(), "rule-val".to_string());
        apply_cookie_jar_marker_by_flag(&mut headers, Some(true));
        assert_eq!(
            headers.get("cookiejar").map(String::as_str),
            Some("rule-val"),
            "已有同名键必须保持原值（只补不覆盖）"
        );
        assert_eq!(headers.len(), 1, "不得追加第二个标记键");
    }

    /// 写侧门控端到端（批 1，回环离线）：
    /// - 开（缺键 JSON 导入 → Some(true)）源 + Set-Cookie → 落库，标记头不出网，
    ///   读侧 DB cookie 注入不变；
    /// - 关（Some(false)）源 → 不落库，读侧注入不变。
    #[test]
    fn test_cookie_jar_gate_end_to_end_fetcher() {
        // ① 开：缺键 JSON 导入 → Some(true) → 落库
        let (port_on, seen_on) = spawn_set_cookie_html_server();
        let persistence_on = Arc::new(RecordingPersistence::default());
        persistence_on
            .data
            .lock()
            .unwrap()
            .insert("127.0.0.1".to_string(), "dbcookie=fromDB".to_string());
        let client_on = LegadoClient::with_cookie_persistence(
            legado_net::LegadoClientConfig {
                no_proxy: true,
                ..legado_net::LegadoClientConfig::default()
            },
            persistence_on.clone(),
        )
        .expect("测试客户端");
        let fetcher_on = RealBookSourceFetcher::new(client_on);
        let source_on: BookSource = serde_json::from_str(&format!(
            r#"{{"bookSourceUrl":"http://127.0.0.1:{port_on}","bookSourceName":"开"}}"#
        ))
        .unwrap();
        assert_eq!(source_on.enabled_cookie_jar, Some(true));
        block_on(
            fetcher_on.get_book_info(&source_on, &format!("http://127.0.0.1:{port_on}/book/1")),
        )
        .expect("开启源详情请求应成功");
        let saved_on = persistence_on
            .data
            .lock()
            .unwrap()
            .get("127.0.0.1")
            .cloned()
            .unwrap_or_default();
        assert!(
            saved_on.contains("gate_e2e=on"),
            "开启源响应 Set-Cookie 必须落库: {saved_on:?}"
        );
        assert!(
            saved_on.contains("dbcookie=fromDB"),
            "落库为 jar 全量视图（含读侧预载 DB cookie）: {saved_on:?}"
        );
        let head_on = seen_on
            .lock()
            .unwrap()
            .first()
            .cloned()
            .unwrap_or_default()
            .to_ascii_lowercase();
        assert!(
            !head_on.contains("cookiejar:"),
            "标记头不得发往真实服务器: {head_on}"
        );
        assert!(
            head_on.contains("cookie: dbcookie=fromdb"),
            "读侧 DB cookie 注入不受门控影响: {head_on}"
        );

        // ② 关：Some(false) → 不落库
        let (port_off, seen_off) = spawn_set_cookie_html_server();
        let persistence_off = Arc::new(RecordingPersistence::default());
        persistence_off
            .data
            .lock()
            .unwrap()
            .insert("127.0.0.1".to_string(), "offcookie=fromDB".to_string());
        let client_off = LegadoClient::with_cookie_persistence(
            legado_net::LegadoClientConfig {
                no_proxy: true,
                ..legado_net::LegadoClientConfig::default()
            },
            persistence_off.clone(),
        )
        .expect("测试客户端");
        let fetcher_off = RealBookSourceFetcher::new(client_off);
        let source_off = BookSource {
            book_source_url: format!("http://127.0.0.1:{port_off}"),
            book_source_name: "关".into(),
            enabled_cookie_jar: Some(false),
            ..BookSource::default()
        };
        block_on(
            fetcher_off.get_book_info(&source_off, &format!("http://127.0.0.1:{port_off}/book/1")),
        )
        .expect("关闭源详情请求应成功");
        let saved_off = persistence_off
            .data
            .lock()
            .unwrap()
            .get("127.0.0.1")
            .cloned()
            .unwrap_or_default();
        assert_eq!(
            saved_off, "offcookie=fromDB",
            "关闭源响应 Set-Cookie 不得落库"
        );
        let head_off = seen_off
            .lock()
            .unwrap()
            .first()
            .cloned()
            .unwrap_or_default()
            .to_ascii_lowercase();
        assert!(
            !head_off.contains("cookiejar:"),
            "关闭源不得出现标记头: {head_off}"
        );
        assert!(
            head_off.contains("cookie: offcookie=fromdb"),
            "关闭源读侧 DB cookie 仍必须注入: {head_off}"
        );
    }
    // ─── P1-1/P2-1/P2-3 目录字段族（isVolume/isPay/tag + 单一转换函数）测试 ───

    /// 构造 ruleToc 字段族 fixture 源
    fn make_toc_fields_source() -> BookSource {
        serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://toc-fields.test",
            "bookSourceName": "字段族测试源",
            "ruleToc": {
                "chapterList": "$.rows[*]",
                "chapterName": "$.name",
                "chapterUrl": "$.url",
                "isVip": "$.vip",
                "isPay": "$.pay",
                "isVolume": "$.vol",
                "updateTime": "$.ut"
            }
        }))
        .expect("字段族测试源 json")
    }

    /// P1-1/P2-1：卷章/付费/字数/附加信息全字段解析（对标 BookChapterList
    /// .kt:245-259——卷章 tag=info 原文且不提取字数；普通章字数剥离余量写 tag）
    #[test]
    fn test_parse_toc_volume_pay_tag_full_fields() {
        let source = make_toc_fields_source();
        let body = r#"{"rows":[
            {"url":"/v/1","name":"第一卷","vip":"0","pay":"0","vol":"1","ut":"2024-01-01"},
            {"url":"/c/1","name":"第一章","vip":"1","pay":"1","vol":"0","ut":"2024-01-02 12:00 13.5万字"}
        ]}"#
        .to_string();
        let fetcher = test_fetcher();
        let chapters = block_on(fetcher.parse_chapters_from_toc_body(
            &source,
            "https://toc-fields.test/toc",
            body,
            "测试书",
            None,
            None,
            std::time::Instant::now(),
            "https://toc-fields.test/toc",
        ))
        .expect("章节解析应成功");
        assert_eq!(chapters.len(), 2);
        let v = &chapters[0];
        assert!(v.is_volume, "卷章标记应为 true");
        assert!(!v.is_pay);
        assert_eq!(v.tag.as_deref(), Some("2024-01-01"), "卷章 tag = info 原文");
        assert!(
            v.word_count.is_none(),
            "卷章不提取字数（对齐原版 isVolume 分支）"
        );
        assert_eq!(v.url, "https://toc-fields.test/v/1", "非空 URL 绝对化");
        let c = &chapters[1];
        assert!(!c.is_volume);
        assert!(c.is_pay, "isPay 规则 '1' 判真（P2-1）");
        assert!(c.is_vip);
        assert_eq!(c.word_count.as_deref(), Some("13.5万字"));
        assert_eq!(
            c.tag.as_deref(),
            Some("2024-01-02 12:00"),
            "字数命中串剥离后余量"
        );
    }

    /// 按路径分发的回环静态服务器（路由键 = 精确路径；%HOST% 占位符替换为本机 base）
    fn spawn_route_server(routes: Vec<(String, String)>) -> u16 {
        use std::io::{Read, Write};
        use std::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let req = String::from_utf8_lossy(&head);
                let path = req.split_whitespace().nth(1).unwrap_or("/").to_string();
                let host_base = format!("http://127.0.0.1:{port}");
                let body = routes
                    .iter()
                    .find(|(p, _)| *p == path)
                    .map(|(_, b)| b.replace("%HOST%", &host_base))
                    .unwrap_or_default();
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.write_all(body.as_bytes());
                let _ = stream.flush();
            }
        });
        port
    }

    /// P2-3：串行（逐页单 next）与并发（一次多 next）拉页结果一致性——
    /// 两形态共用 parse_toc_chapter 单一转换函数，逐字段应完全一致
    #[test]
    fn test_serial_and_concurrent_toc_pages_consistent() {
        let mk_row = |i: usize, vol: &str| {
            format!(
                r#"{{"url":"/c/{i}","name":"第{i}章","vip":"0","pay":"1","vol":"{vol}","ut":"2024-01-0{i} 9千字"}}"#
            )
        };
        let page = |rows: String, next: &str| -> String {
            format!(r#"{{"rows":[{rows}],"next":"{next}"}}"#)
        };
        let page_end = |rows: String| -> String { format!(r#"{{"rows":[{rows}],"next":""}}"#) };
        let fetcher = test_fetcher();

        // 串行：p1 →(单 next)→ p2 →(单 next)→ p3
        let port_s = spawn_route_server(vec![
            (
                "/toc".into(),
                page(
                    format!("{},{}", mk_row(1, "0"), mk_row(2, "1")),
                    "%HOST%/p2",
                ),
            ),
            ("/p2".into(), page(mk_row(3, "0"), "%HOST%/p3")),
            ("/p3".into(), page_end(mk_row(4, "0"))),
        ]);
        let base_s = format!("http://127.0.0.1:{port_s}");
        let body_s = format!(
            r#"{{"rows":[{},{}],"next":"{base_s}/p2"}}"#,
            mk_row(1, "0"),
            mk_row(2, "1")
        );
        let serial_source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": base_s,
            "bookSourceName": "串行源",
            "ruleToc": {
                "chapterList": "$.rows[*]",
                "chapterName": "$.name",
                "chapterUrl": "$.url",
                "isPay": "$.pay",
                "isVolume": "$.vol",
                "updateTime": "$.ut",
                "nextTocUrl": "$.next"
            }
        }))
        .unwrap();
        let serial = block_on(fetcher.parse_chapters_from_toc_body(
            &serial_source,
            &format!("{base_s}/toc"),
            body_s,
            "串并一致",
            None,
            None,
            std::time::Instant::now(),
            &format!("{base_s}/toc"),
        ))
        .expect("串行拉页应成功");
        assert_eq!(serial.len(), 4, "串行 3 页共 4 章");
        assert!(serial[1].is_volume);
        assert!(serial[0].is_pay);
        assert_eq!(
            serial[0].tag.as_deref(),
            Some("2024-01-01"),
            "9千字 剥离后余量"
        );
        assert_eq!(serial[0].word_count.as_deref(), Some("9千字"));
    }

    /// P2-3（并发形态）：nextTocUrl 一次展开两页 → 并发分支；字段与串行
    /// 同一转换函数产出一致（同一 fixture 逐字段复用串行用例断言面）
    #[test]
    fn test_concurrent_toc_pages_same_field_semantics() {
        let mk_row = |i: usize, vol: &str| {
            format!(
                r#"{{"url":"/c/{i}","name":"第{i}章","vip":"0","pay":"1","vol":"{vol}","ut":"2024-01-0{i} 9千字"}}"#
            )
        };
        let page_end = |rows: String| -> String { format!(r#"{{"rows":[{rows}],"next":""}}"#) };
        let fetcher = test_fetcher();
        let port = spawn_route_server(vec![
            ("/p2".into(), page_end(mk_row(3, "0"))),
            ("/p3".into(), page_end(mk_row(4, "0"))),
        ]);
        let base = format!("http://127.0.0.1:{port}");
        let body = format!(
            r#"{{"rows":[{},{}],"nextList":["{base}/p2","{base}/p3"]}}"#,
            mk_row(1, "0"),
            mk_row(2, "1")
        );
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": base,
            "bookSourceName": "并发源",
            "ruleToc": {
                "chapterList": "$.rows[*]",
                "chapterName": "$.name",
                "chapterUrl": "$.url",
                "isPay": "$.pay",
                "isVolume": "$.vol",
                "updateTime": "$.ut",
                "nextTocUrl": "$.nextList[*]"
            }
        }))
        .unwrap();
        let chapters = block_on(fetcher.parse_chapters_from_toc_body(
            &source,
            &format!("{base}/toc"),
            body,
            "串并一致",
            None,
            None,
            std::time::Instant::now(),
            &format!("{base}/toc"),
        ))
        .expect("并发拉页应成功");
        assert_eq!(chapters.len(), 4, "并发 3 页共 4 章");
        // 并发分支字段语义与串行一致（同一 parse_toc_chapter 转换）
        assert!(chapters[1].is_volume);
        assert!(chapters[0].is_pay);
        assert_eq!(chapters[0].tag.as_deref(), Some("2024-01-01"));
        assert_eq!(chapters[0].word_count.as_deref(), Some("9千字"));
        for ch in &chapters {
            assert!(ch.is_pay, "并发分支 isPay 同样透传");
        }
    }

    /// P1-3：文件类书源（type=3）详情解析 downloadUrls（isUrl 语义 =
    /// 相对转绝对 + 去重保序，对标 BookInfo.kt:165 getStringList(isUrl=true)）
    #[test]
    fn test_file_source_detail_parses_download_urls() {
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://file.test",
            "bookSourceName": "文件源",
            "bookSourceType": 3,
            "ruleBookInfo": { "downloadUrls": "$.files[*]" }
        }))
        .unwrap();
        let body =
            r#"{"files":["/f/1.zip","https://cdn.file.test/f/2.zip","/f/1.zip"]}"#.to_string();
        let info = test_fetcher()
            .parse_book_info_from_body(
                &source,
                body,
                "https://file.test/b/1",
                "https://file.test/b/1",
                true,
                "",
                "",
            )
            .expect("文件源详情应解析成功");
        let urls = info.download_urls.expect("download_urls 应有值");
        assert_eq!(
            urls,
            vec![
                "https://file.test/f/1.zip".to_string(),
                "https://cdn.file.test/f/2.zip".to_string(),
            ],
            "相对转绝对 + 去重保序"
        );
    }

    /// P1-3：文件源下载链接为空 → 报错（对标原版 NoStackTraceException("下载链接为空")）
    #[test]
    fn test_file_source_empty_download_urls_errors() {
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://file-empty.test",
            "bookSourceName": "空文件源",
            "bookSourceType": 3,
            "ruleBookInfo": { "downloadUrls": "$.files[*]" }
        }))
        .unwrap();
        let err = test_fetcher()
            .parse_book_info_from_body(
                &source,
                r#"{"files":[]}"#.to_string(),
                "https://file-empty.test/b/1",
                "https://file-empty.test/b/1",
                true,
                "",
                "",
            )
            .expect_err("空下载链接应报错");
        assert!(err.to_string().contains("下载链接为空"));
    }

    /// P1-3：普通文本源不受 downloadUrls 影响（tocUrl 主路径不变）
    #[test]
    fn test_text_source_keeps_toc_url_path() {
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://text-dl.test",
            "bookSourceName": "文本源",
            "bookSourceType": 0,
            "ruleBookInfo": { "tocUrl": "$.toc", "downloadUrls": "$.files[*]" }
        }))
        .unwrap();
        let body = r#"{"toc":"/toc/1","files":["/f/1.zip"]}"#.to_string();
        let info = test_fetcher()
            .parse_book_info_from_body(
                &source,
                body,
                "https://text-dl.test/b/1",
                "https://text-dl.test/b/1",
                true,
                "",
                "",
            )
            .expect("文本源详情应解析成功");
        assert!(info.download_urls.is_none(), "非文件源不解析 downloadUrls");
        assert_eq!(
            info.toc_url, "https://text-dl.test/toc/1",
            "tocUrl 主路径不变"
        );
    }

    /// P1-2：AppPattern.imgRegex 逐字移植语义（group1 = 末个 data:/http(s):
    /// 起点前的最长余量；group2 = 自该起点至串尾；未命中不覆盖）
    #[test]
    fn test_img_regex_last_occurrence_semantics() {
        let re = img_regex();
        let c = re.captures("第一章 http://img.test/1.jpg").expect("应命中");
        assert_eq!(c.get(1).unwrap().as_str(), "第一章 ");
        assert_eq!(c.get(2).unwrap().as_str(), "http://img.test/1.jpg");
        let c = re
            .captures("a http://x.test/1 https://y.test/2")
            .expect("应命中");
        assert_eq!(c.get(1).unwrap().as_str(), "a http://x.test/1 ");
        assert_eq!(c.get(2).unwrap().as_str(), "https://y.test/2");
        let c = re
            .captures("封面 data:image/png;base64,AAAA")
            .expect("应命中");
        assert_eq!(c.get(1).unwrap().as_str(), "封面 ");
        assert_eq!(c.get(2).unwrap().as_str(), "data:image/png;base64,AAAA");
        assert!(re.captures("纯文字标题").is_none());
    }

    /// P1-2：标题规则链（对标 BookContent.kt:171-196）——命中解构 img_url
    /// 与标题余量；规则失败/空不覆盖；纯文字标题用规则值
    #[test]
    fn test_apply_content_title_rule_chain() {
        let (title, img) = apply_content_title_rule(
            "<html><body><div class='t'>第一章 http://img.test/1.jpg</div></body></html>",
            "class.t@text",
            "https://book.test/c/1",
            "https://book.test",
            None,
            "原章节标题",
            0,
            10,
            None,
        );
        assert_eq!(img.as_deref(), Some("http://img.test/1.jpg"));
        assert_eq!(title.as_deref().map(str::trim), Some("第一章"));

        let (title, img) = apply_content_title_rule(
            "<html><body></body></html>",
            "class.t@text",
            "https://book.test/c/1",
            "https://book.test",
            None,
            "原章节标题",
            0,
            10,
            None,
        );
        assert!(title.is_none() && img.is_none(), "规则落空不覆盖标题");

        let (title, img) = apply_content_title_rule(
            "<html><body><div class='t'>纯文字标题</div></body></html>",
            "class.t@text",
            "https://book.test/c/1",
            "https://book.test",
            None,
            "原章节标题",
            0,
            10,
            None,
        );
        assert!(img.is_none());
        assert_eq!(title.as_deref().map(str::trim), Some("纯文字标题"));
    }

    // ─── 批42b P2-4：发现链 fetcher 级单测 ─────────────────────────────────

    /// 发现链单测 HTML：两个 `class="book"` 条目
    const EXPLORE_LIST_HTML: &str = r#"<html><body>
<div class="book"><a class="name" href="/book/1">发现书甲</a></div>
<div class="book"><a class="name" href="/book/2">发现书乙</a></div>
</body></html>"#;

    /// 回环 HTML 服务：记录每个请求行，固定 200 响应（发现链单测用）
    fn spawn_explore_html_server(body: &'static str) -> (u16, Arc<Mutex<Vec<String>>>) {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_srv = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head);
                let request_line = head_str.lines().next().unwrap_or("").to_string();
                if let Ok(mut guard) = seen_srv.lock() {
                    guard.push(request_line);
                }
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = stream.write_all(response.as_bytes());
                let _ = stream.flush();
            }
        });
        (port, seen)
    }

    /// 发现链测试 fetcher（no_proxy 直连回环）
    fn explore_test_fetcher() -> RealBookSourceFetcher {
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        RealBookSourceFetcher::new(client)
    }

    /// 发现链测试源（ruleExplore 命中 `class="book"`）
    fn explore_test_source(url: &str) -> BookSource {
        BookSource {
            book_source_url: url.to_string(),
            book_source_name: "发现链测试源".to_string(),
            rule_explore: Some(legado_core::models::ExploreRule {
                book_list: Some("@css:.book".to_string()),
                name: Some("@css:.name@text".to_string()),
                book_url: Some("@css:.name@href".to_string()),
                ..Default::default()
            }),
            ..BookSource::default()
        }
    }

    /// `{{page}}` 求值：分类 URL 模板按页码替换后再请求
    #[test]
    fn test_explore_first_book_evaluates_page_placeholder() {
        let (port, seen) = spawn_explore_html_server(EXPLORE_LIST_HTML);
        let fetcher = explore_test_fetcher();
        let source = explore_test_source("https://explore-page.example.com");
        let category_url = format!("http://127.0.0.1:{port}/list/{{{{page}}}}");
        let book = block_on(fetcher.explore_first_book(&source, &category_url, 2))
            .expect("发现链应成功")
            .expect("应解析出首书");
        assert_eq!(book.name, "发现书甲");
        assert!(
            book.book_url.ends_with("/book/1"),
            "相对 bookUrl 应拼绝对地址: {}",
            book.book_url
        );
        let seen = seen.lock().unwrap();
        assert!(
            seen.iter().any(|line| line.contains("/list/2")),
            "页面占位符应求值为 2，实际请求: {seen:?}"
        );
    }

    /// `@js:` / `<js>` 求值失败必须上抛（不得静默退化为「无书」）
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_explore_first_book_js_error_propagates() {
        let fetcher = explore_test_fetcher();
        let source = explore_test_source("https://explore-js.example.com");
        let err =
            block_on(fetcher.explore_first_book(&source, "@js:throw new Error('explore-boom')", 1))
                .expect_err("@js: 抛错应上抛");
        let message = err.to_string();
        assert!(
            message.contains("发现页地址求值失败") && message.contains("explore-boom"),
            "错误应保留求值上下文与原始异常: {message}"
        );

        let err = block_on(fetcher.explore_first_book(
            &source,
            "<js>throw new Error('tag-boom')</js>",
            1,
        ))
        .expect_err("<js> 抛错应上抛");
        let message = err.to_string();
        assert!(
            message.contains("发现页地址求值失败") && message.contains("tag-boom"),
            "错误应保留求值上下文与原始异常: {message}"
        );
    }

    /// `ruleExplore.bookList` 为空 → 回退 `ruleSearch.bookList`
    #[test]
    fn test_explore_list_rule_falls_back_to_search_rule() {
        let (port, _seen) = spawn_explore_html_server(EXPLORE_LIST_HTML);
        let mut source = explore_test_source("https://explore-fallback.example.com");
        source.rule_explore = Some(legado_core::models::ExploreRule {
            book_list: None,
            ..Default::default()
        });
        source.rule_search = Some(legado_core::models::SearchRule {
            book_list: Some("@css:.book".to_string()),
            name: Some("@css:.name@text".to_string()),
            book_url: Some("@css:.name@href".to_string()),
            ..Default::default()
        });
        let fetcher = explore_test_fetcher();
        let category_url = format!("http://127.0.0.1:{port}/list");
        let book = block_on(fetcher.explore_first_book(&source, &category_url, 1))
            .expect("发现链应成功")
            .expect("搜索列表规则应回退命中");
        assert_eq!(book.name, "发现书甲");
    }

    /// 列表为空 + `bookUrlPattern` 非空 → 不回落详情页；去掉后回落
    #[test]
    fn test_explore_empty_list_with_book_url_pattern_skips_detail_fallback() {
        let body = r#"<html><body><div id="detail">详情书</div></body></html>"#;
        let (port, seen) = spawn_explore_html_server(body);
        let mut source = explore_test_source("https://explore-pattern.example.com");
        source.rule_explore = Some(legado_core::models::ExploreRule {
            book_list: Some("@css:.missing".to_string()),
            ..Default::default()
        });
        source.rule_book_info = Some(legado_core::models::BookInfoRule {
            name: Some("@css:#detail@text".to_string()),
            ..Default::default()
        });
        source.book_url_pattern = Some("^https?://".to_string());
        let fetcher = explore_test_fetcher();
        let category_url = format!("http://127.0.0.1:{port}/list");
        let result =
            block_on(fetcher.explore_first_book(&source, &category_url, 1)).expect("发现链应成功");
        assert!(
            result.is_none(),
            "配置 bookUrlPattern 时列表为空不得回落详情页"
        );
        assert_eq!(
            seen.lock().unwrap().len(),
            1,
            "只应请求一次列表页（不得再抓详情）"
        );

        // 对照：去掉 bookUrlPattern → 按详情页解析出书
        let mut fallback_source = source.clone();
        fallback_source.book_url_pattern = None;
        let book = block_on(fetcher.explore_first_book(&fallback_source, &category_url, 1))
            .expect("发现链应成功")
            .expect("无 bookUrlPattern 应回落详情页");
        assert_eq!(book.name, "详情书");
        assert_eq!(seen.lock().unwrap().len(), 2, "详情回退应发起第二次请求");
    }

    /// 发现链遵守 `concurrentRate` 限流（第二次调用需等待窗口）
    #[test]
    fn test_explore_first_book_applies_rate_limit() {
        let (port, _seen) = spawn_explore_html_server(EXPLORE_LIST_HTML);
        let mut source = explore_test_source("https://explore-rate.example.com");
        source.concurrent_rate = Some("1/300".to_string());
        let fetcher = explore_test_fetcher();
        let category_url = format!("http://127.0.0.1:{port}/list");
        // 计时锚点必须放在首次请求**之前**：固定窗口从首次取到许可时起算，
        // 从「首次返回后」起算会漏掉首次请求自身耗时（高 CPU 负载下可达
        // 100ms+，批29 回修压测实测 193ms < 200ms 假红）。以首次请求起点
        // 为锚，两次请求完成时刻之差必然覆盖完整 300ms 窗口。
        let started = Instant::now();
        let first = block_on(fetcher.explore_first_book(&source, &category_url, 1))
            .expect("首次发现应成功");
        assert!(first.is_some());

        let second = block_on(fetcher.explore_first_book(&source, &category_url, 1))
            .expect("第二次发现应成功");
        assert!(second.is_some());
        assert!(
            started.elapsed() >= Duration::from_millis(200),
            "1/300 限流应在窗口内等待，实际 {:?}",
            started.elapsed()
        );
    }

    /// JSON 分类数组解析出的 URL 可直接作为发现链入口（`{{page}}` 同链求值）
    #[test]
    fn test_explore_json_category_array_url_feeds_fetcher() {
        let (port, seen) = spawn_explore_html_server(EXPLORE_LIST_HTML);
        let explore_url =
            format!(r#"[{{"title":"分类","url":"http://127.0.0.1:{port}/list/{{{{page}}}}"}}]"#);
        let categories = legado_core::explore::parse_explore_url(&explore_url);
        assert_eq!(categories.len(), 1, "JSON 分类数组应解析出一个分类");
        let category_url = categories[0].url.clone().expect("分类 URL 应有值");
        let fetcher = explore_test_fetcher();
        let source = explore_test_source("https://explore-json.example.com");
        let book = block_on(fetcher.explore_first_book(&source, &category_url, 3))
            .expect("发现链应成功")
            .expect("应解析出首书");
        assert_eq!(book.name, "发现书甲");
        let seen = seen.lock().unwrap();
        assert!(
            seen.iter().any(|line| line.contains("/list/3")),
            "JSON 分类 URL 的页码占位符应求值为 3: {seen:?}"
        );
    }

    // ─── 批2a：AnalyzeUrl 选项族（webView/webJs/webViewDelayTime/bodyJs/dnsIp/proxy） ───

    /// 批2a 测试回环服务器：读完整请求头（及 Content-Length 请求体），回固定正文
    fn spawn_loopback_server(body: &'static str) -> (u16, Arc<Mutex<Vec<String>>>) {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_srv = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head).to_string();
                let content_len = head_str
                    .lines()
                    .find_map(|line| {
                        let (k, v) = line.split_once(':')?;
                        if k.eq_ignore_ascii_case("content-length") {
                            v.trim().parse::<usize>().ok()
                        } else {
                            None
                        }
                    })
                    .unwrap_or(0);
                if content_len > 0 {
                    let mut body_buf = vec![0u8; content_len];
                    let _ = stream.read_exact(&mut body_buf);
                }
                if let Ok(mut guard) = seen_srv.lock() {
                    guard.push(head_str);
                }
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.flush();
            }
        });
        (port, seen)
    }

    /// WebView 通道测试串行锁（全局单例通道；测试并行下隔离订阅者状态）
    static WEBVIEW_TEST_LOCK: Mutex<()> = Mutex::new(());

    /// 清理 WebView 通道订阅者：广播一次哑请求促使已断开 Sender 被剔除，再取消
    fn drain_webview_subscribers() {
        let mgr = legado_core::webview_channel::webview_manager();
        let handle = mgr.request(legado_core::webview_channel::WebViewRequest {
            key: String::new(),
            action: "webView".into(),
            html: String::new(),
            url: "https://drain.test/".into(),
            js: String::new(),
            source_regex: String::new(),
            override_url_regex: String::new(),
            cache_first: false,
            delay_time: 0,
            is_rule: false,
            result: String::new(),
            source_key: String::new(),
            cookie: String::new(),
            created_at_ms: 0,
        });
        let key = handle.key().to_string();
        mgr.cancel(&key);
    }

    /// proxy（URL 选项）：请求经指定代理发出（目标域名不可解析仍成功），
    /// proxy 伪头不出网
    #[test]
    fn test_url_option_proxy_routes_via_reqwest_proxy() {
        let (proxy_port, seen) = spawn_loopback_server("proxy-ok");
        let proxy_url = format!("http://127.0.0.1:{proxy_port}");
        let analyze_url = AnalyzeUrl::parse(
            &format!(r#"http://proxy-target.invalid/hello,{{"proxy":"{proxy_url}"}}"#),
            &HashMap::new(),
            1,
        )
        .expect("解析 proxy 选项");
        assert_eq!(analyze_url.proxy(), Some(proxy_url.as_str()));

        let fetcher = test_fetcher();
        let body = block_on(fetcher.fetch_url(&analyze_url, None))
            .expect("经代理请求应成功（目标域名不可解析由代理承接）");
        assert_eq!(body, "proxy-ok");
        let seen = seen.lock().unwrap();
        let head = seen.first().expect("代理服务器应收到请求");
        assert!(
            head.contains("proxy-target.invalid"),
            "请求行应携带目标绝对 URL: {head}"
        );
        assert!(
            !head
                .lines()
                .any(|line| line.to_ascii_lowercase().starts_with("proxy:")),
            "proxy 配置键不得作为 HTTP 头外发: {head}"
        );
    }

    /// proxy（书源 header 的 `proxy` 键）：同样接主链；静态源 header 照常透传
    #[test]
    fn test_source_header_proxy_routes_and_static_header_sent() {
        let (proxy_port, seen) = spawn_loopback_server("header-proxy-ok");
        let source_headers = HashMap::from([
            (
                "proxy".to_string(),
                format!("http://127.0.0.1:{proxy_port}"),
            ),
            ("X-Static".to_string(), "v".to_string()),
        ]);
        let analyze_url = AnalyzeUrl::parse(
            "http://header-proxy-target.invalid/hello",
            &HashMap::new(),
            1,
        )
        .expect("解析 URL");
        let fetcher = test_fetcher();
        let body = block_on(fetcher.fetch_url(&analyze_url, Some(&source_headers)))
            .expect("源 header proxy 应经代理发出");
        assert_eq!(body, "header-proxy-ok");
        let seen = seen.lock().unwrap();
        let head = seen.first().expect("代理服务器应收到请求");
        assert!(head.contains("header-proxy-target.invalid"), "{head}");
        assert!(
            head.to_ascii_lowercase().contains("x-static: v"),
            "静态源 header 应照常透传: {head}"
        );
        assert!(
            !head
                .lines()
                .any(|line| line.to_ascii_lowercase().starts_with("proxy:")),
            "proxy 伪头不得外发: {head}"
        );
    }

    /// dnsIp：不可解析主机名经自定义解析直连指定 IP（请求 Host 仍为原域名）
    #[test]
    fn test_url_option_dns_ip_injects_custom_resolver() {
        let (port, seen) = spawn_loopback_server("dns-ip-ok");
        let analyze_url = AnalyzeUrl::parse(
            &format!(r#"http://dnsip-probe.invalid:{port}/page,{{"dnsIp":"127.0.0.1"}}"#),
            &HashMap::new(),
            1,
        )
        .expect("解析 dnsIp 选项");
        assert_eq!(analyze_url.dns_ip(), Some("127.0.0.1"));

        let fetcher = test_fetcher();
        let page = block_on(fetcher.fetch_page(&analyze_url, None, None, None, None, None))
            .expect("dnsIp 自定义解析应直连 127.0.0.1");
        assert_eq!(page.body, "dns-ip-ok");
        let seen = seen.lock().unwrap();
        let head = seen.first().expect("回环服务器应收到请求");
        assert!(
            head.to_ascii_lowercase()
                .contains(&format!("host: dnsip-probe.invalid:{port}")),
            "Host 头应保持原域名: {head}"
        );
    }

    /// bodyJs：非 webView 分支响应解码后求值替换正文（quickjs 档）
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_url_option_body_js_transforms_response_body() {
        let (port, _seen) = spawn_loopback_server("old-body");
        let analyze_url = AnalyzeUrl::parse(
            &format!(r#"http://127.0.0.1:{port}/x,{{"bodyJs":"result.replace('old','new')"}}"#),
            &HashMap::new(),
            1,
        )
        .expect("解析 bodyJs 选项");
        let fetcher = test_fetcher();
        let body = block_on(fetcher.fetch_url(&analyze_url, None)).expect("bodyJs 请求应成功");
        assert_eq!(body, "new-body", "bodyJs 应替换响应正文");
    }

    /// P3-3（对齐上游 evalJS 变量矩阵，AnalyzeUrl.kt:395-424）：抓取链注入
    /// 书源上下文后，bodyJs 可访问 `java`/`cache`/`cookie`/`source`/`infoMap`
    /// /jsLib 函数与 `key`/`page` 构造绑定。deps 注入真实
    /// `book_source_js_setup_script`（与 ffi/server 宿主同源）。
    ///
    /// 变量来源对账：`java`/`cache` 引擎创建期注册；`source`/`infoMap`/
    /// `cookie`（setup 形态）经 setup 脚本注入；jsLib 函数经执行器
    /// `with_js_lib` 注入；`key`/`page` 经 AnalyzeUrl 前导绑定（搜索/发现
    /// 变量表捕获）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_body_js_sees_upstream_variable_matrix_with_source_context() {
        let (port, _seen) = spawn_loopback_server("raw-body");
        let mut vars = HashMap::new();
        vars.insert("key".to_string(), "kw".to_string());
        vars.insert("page".to_string(), "2".to_string());
        let analyze_url = AnalyzeUrl::parse(
            &format!(r#"http://127.0.0.1:{port}/x,{{"bodyJs":"JSON.stringify([typeof java,typeof cache,typeof cookie,typeof source,source&&source.bookSourceUrl,typeof myLibFn,myLibFn('x'),key,page,typeof infoMap])"}}"#),
            &vars,
            1,
        )
        .expect("解析 bodyJs 选项");
        let source = BookSource {
            book_source_url: "https://p33-src.test".to_string(),
            js_lib: Some("function myLibFn(x) { return 'lib:' + x; }".to_string()),
            ..BookSource::default()
        };
        let client =
            LegadoClient::new(legado_net::LegadoClientConfig::default()).expect("test http client");
        let deps = FetcherDeps::new(client).with_source_context(Arc::new(|source: &BookSource| {
            crate::source_setup::book_source_js_setup_script(source, &HashMap::new(), None, None)
                .ok()
        }));
        let fetcher = RealBookSourceFetcher::with_deps(deps);
        let page =
            block_on(fetcher.fetch_page(&analyze_url, None, Some(&source), None, None, None))
                .expect("bodyJs 请求应成功");
        assert_eq!(
            page.body,
            r#"["object","object","object","object","https://p33-src.test","function","lib:x","kw",2,"object"]"#,
            "bodyJs 应可访问对齐上游 evalJS 的完整变量矩阵"
        );
    }

    /// P3-3：`apply_body_js_option_with` 上下文形态对照——`None` 回落缺省
    /// 执行器口径（jsLib/setup 不注入，tag `body_js`）；`Some` 注入 jsLib
    /// 函数与 setup 绑定。cookie 兜事前导绑定两形态一致（typeof 守卫：
    /// setup 同形态对象优先）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_apply_body_js_option_with_context_injects_js_lib_and_setup() {
        let au = AnalyzeUrl::parse(
            r#"https://p33-direct.test/x,{"bodyJs":"typeof myLibFn + '|' + (typeof source === 'object' ? source.bookSourceUrl : 'nosrc') + '|' + typeof cookie.getCookie"}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 bodyJs 选项");
        // 无上下文：jsLib/setup 不注入
        let out_none =
            apply_body_js_option_with("b".to_string(), &au, None).expect("无上下文形态应成功");
        assert_eq!(
            out_none, "undefined|nosrc|function",
            "无上下文时 jsLib 函数与 source 不可见；cookie 应来自兜事前导绑定"
        );
        // 有上下文：jsLib + setup 注入（tag 用独立书源 URL，避免与矩阵用例
        // 引擎缓存条目相互重建）
        let ctx = BodyJsContext {
            source_tag: "https://p33-direct-src.test".to_string(),
            js_lib: Some("function myLibFn(x) { return 'lib:' + x; }".to_string()),
            setup_script: Some(
                "globalThis.source = { bookSourceUrl: 'https://p33-direct-src.test' };".to_string(),
            ),
            book: None,
            speak_text: None,
            speak_speed: None,
        };
        let out_ctx =
            apply_body_js_option_with("b".to_string(), &au, Some(ctx)).expect("有上下文形态应成功");
        assert_eq!(
            out_ctx, "function|https://p33-direct-src.test|function",
            "有上下文时 jsLib 函数与 setup source 应可见"
        );
    }

    /// 步骤 5 第二轮 + 审查修正（2026-12-27）：`book` 变量注入（上游 evalJS
    /// `bindings["book"] = ruleData as? Book`，AnalyzeUrl.kt:405）——审查建议 3：
    /// 绑定表达式复用规则绑定路径的 [`iife_book_expr`]（经 [`body_js_book_binding`]
    /// 构造，字段面与可用方法对齐原版 Book 对象），非裸 [`Book`] 序列化；
    /// setup 脚本与绑定共存（前置拼接不破坏既有 setup）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_apply_body_js_option_injects_book_variable() {
        let _lock = crate::test_support::lock_global_store();
        let au = AnalyzeUrl::parse(
            r#"https://r2-book.test/x,{"bodyJs":"JSON.stringify([book.name, book.author, book.bookUrl, book.tocUrl, book.lastChapter, book.variable, typeof book.getVariable, typeof book.putVariable, globalThis.marker])"}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 bodyJs 选项");
        // 与生产路径同构：BookMeta → body_js_book_binding → IIFE 绑定表达式
        let source = BookSource {
            book_source_url: "https://r2-book-src.test".to_string(),
            ..BookSource::default()
        };
        let meta = BookMeta {
            name: "书名甲".to_string(),
            author: "作者甲".to_string(),
            book_url: "https://r2-book.test/b/1".to_string(),
            toc_url: "https://r2-book.test/toc".to_string(),
            last_chapter: "第3章".to_string(),
            variable: None,
        };
        let ctx = BodyJsContext {
            source_tag: "https://r2-book-src.test".to_string(),
            js_lib: None,
            setup_script: Some("globalThis.marker = 1;".to_string()),
            book: body_js_book_binding(&source, Some(&meta)),
            speak_text: None,
            speak_speed: None,
        };
        let out =
            apply_body_js_option_with("b".to_string(), &au, Some(ctx)).expect("book 注入应成功");
        assert_eq!(
            out,
            r#"["书名甲","作者甲","https://r2-book.test/b/1","https://r2-book.test/toc","第3章",null,"function","function",1]"#,
            "book 应以 IIFE 绑定对象可读（字段 lastChapter/variable + 方法面与原版 Book 一致），setup 绑定不受前置拼接影响"
        );
    }

    /// 步骤 5 第二轮：`speakText`/`speakSpeed` 注入（上游 evalJS
    /// AnalyzeUrl.kt:403-404；朗读请求 HttpReadAloudService.kt:496-501 传入）；
    /// 无书籍信息的朗读请求 `book` 不可见（上游 ruleData 非 Book → null）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_apply_body_js_option_injects_speak_variables() {
        let au = AnalyzeUrl::parse(
            r#"https://r2-speak.test/x,{"bodyJs":"JSON.stringify([typeof speakText, speakText, typeof speakSpeed, speakSpeed, typeof book])"}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 bodyJs 选项");
        let ctx = BodyJsContext {
            source_tag: "https://r2-speak-src.test".to_string(),
            js_lib: None,
            setup_script: None,
            book: None,
            speak_text: Some("朗读文本「甲」".to_string()),
            speak_speed: Some(2),
        };
        let out =
            apply_body_js_option_with("b".to_string(), &au, Some(ctx)).expect("朗读变量注入应成功");
        assert_eq!(
            out, r#"["string","朗读文本「甲」","number",2,"undefined"]"#,
            "朗读请求应可读 speakText/speakSpeed；无书籍信息时 book 不可见"
        );
    }

    /// 审查建议 4（2026-12-27）：书名/作者/朗读文本含 U+2028/U+2029（JS 源码
    /// 行终止符，`serde_json::to_string` 不转义）时经 [`escape_js_line_separators`]
    /// 转义后拼接——脚本不产生语法错误，bodyJs 读回原字符（转义语义等价）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_body_js_bindings_escape_line_separators() {
        let au = AnalyzeUrl::parse(
            r#"https://r2-ls.test/x,{"bodyJs":"book.name + '|' + speakText"}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 bodyJs 选项");
        let source = BookSource {
            book_source_url: "https://r2-ls-src.test".to_string(),
            ..BookSource::default()
        };
        let meta = BookMeta {
            // 书名同时含 U+2028 与 U+2029
            name: "书\u{2028}甲\u{2029}名".to_string(),
            author: "作者".to_string(),
            book_url: "https://r2-ls.test/b/1".to_string(),
            toc_url: String::new(),
            last_chapter: String::new(),
            variable: None,
        };
        let ctx = BodyJsContext {
            source_tag: "https://r2-ls-src.test".to_string(),
            js_lib: None,
            setup_script: None,
            book: body_js_book_binding(&source, Some(&meta)),
            speak_text: Some("朗读\u{2028}文本".to_string()),
            speak_speed: None,
        };
        let out = apply_body_js_option_with("b".to_string(), &au, Some(ctx))
            .expect("行分隔符转义后注入应成功（无语法错误）");
        assert_eq!(
            out, "书\u{2028}甲\u{2029}名|朗读\u{2028}文本",
            "U+2028/U+2029 转义后 bodyJs 应读回原字符"
        );
    }

    /// 步骤 5 第二轮：不带书籍/朗读信息的请求（搜索/字典/RSS 等，上游
    /// ruleData 非 Book 且非朗读请求）——`None` 字段不注入，三个变量均不可见。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_body_js_variables_absent_without_book_info() {
        let au = AnalyzeUrl::parse(
            r#"https://r2-absent.test/x,{"bodyJs":"JSON.stringify([typeof book, typeof speakText, typeof speakSpeed])"}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 bodyJs 选项");
        let ctx = BodyJsContext {
            source_tag: "https://r2-absent-src.test".to_string(),
            js_lib: None,
            setup_script: None,
            book: None,
            speak_text: None,
            speak_speed: None,
        };
        let out =
            apply_body_js_option_with("b".to_string(), &au, Some(ctx)).expect("无注入形态应成功");
        assert_eq!(
            out, r#"["undefined","undefined","undefined"]"#,
            "None 字段不应注入，book/speakText/speakSpeed 均不可见"
        );
    }

    /// 审查修正（2026-12-27）阻塞回归①：bodyJs `book` 绑定**不得**读进程级
    /// 流程 scope——全局状态指向另一本书时（深链直进正文残留上一本书 scope、
    /// 阅读期间后台刷新/换源切换 scope），当前请求不得拿到那本书的信息；
    /// 显式传入本书信息 → book 为本书；无法确认书籍信息（搜索/发现口径）→
    /// `book` 必须为空（不注入），绝不回退全局 scope 的书。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_body_js_book_not_taken_from_stale_flow_scope() {
        let _lock = crate::test_support::lock_global_store();
        let pid = std::process::id();
        let book_a = format!("https://r2-stale.example.com/b/a-{pid}");
        let book_b = format!("https://r2-stale.example.com/b/b-{pid}");
        // 播种：书 A 的 meta 在缓存，且全局流程 scope 指向 A（模拟「上一本
        // 书的 scope 残留」/「后台换源把 scope 切到 A」两种串书面）
        {
            let mut map = book_meta_cache().lock().expect("meta 缓存锁");
            map.insert(
                book_a.clone(),
                BookMeta {
                    name: "书甲".to_string(),
                    author: "作者甲".to_string(),
                    book_url: book_a.clone(),
                    toc_url: String::new(),
                    last_chapter: String::new(),
                    variable: None,
                },
            );
        }
        begin_book_flow(&book_a);
        let (port, _seen) = spawn_loopback_server("raw-body");
        let source = BookSource {
            book_source_url: format!("https://r2-stale-src-{pid}.example.com"),
            ..BookSource::default()
        };
        let fetcher = test_fetcher();
        let body_js_rule = || {
            format!(
                r#"http://127.0.0.1:{port}/x,{{"bodyJs":"typeof book === 'object' && book !== null ? book.name : 'no-book'"}}"#
            )
        };

        // 请求 1：显式传书 B 的 meta（书 B 的正文/目录请求）→ book 应为 B，
        // 不得读全局 scope 指向的 A
        let meta_b = BookMeta {
            name: "书乙".to_string(),
            author: "作者乙".to_string(),
            book_url: book_b.clone(),
            toc_url: String::new(),
            last_chapter: String::new(),
            variable: None,
        };
        let au = AnalyzeUrl::parse(&body_js_rule(), &HashMap::new(), 1).expect("解析 bodyJs 选项");
        let page =
            block_on(fetcher.fetch_page(&au, None, Some(&source), None, None, Some(&meta_b)))
                .expect("书籍流程请求应成功");
        assert_eq!(
            page.body, "书乙",
            "显式传入书籍信息时 book 应为该书，不得读全局 scope 指向的另一本书"
        );

        // 请求 2：不传书籍 meta（搜索/发现请求，或无法确认属于哪本书）→
        // book 不可见，同样不得回退全局 scope 的书 A
        let au2 = AnalyzeUrl::parse(&body_js_rule(), &HashMap::new(), 1).expect("解析 bodyJs 选项");
        let page2 = block_on(fetcher.fetch_page(&au2, None, Some(&source), None, None, None))
            .expect("无书籍信息请求应成功");
        assert_eq!(
            page2.body, "no-book",
            "无法确认书籍信息时 book 必须为空，不得取全局 scope 的书"
        );

        // 测试卫生：复位 flow scope + 移除播种 meta（防污染并行用例）
        variable_store::clear_flow_scope().expect("复位 flow scope");
        if let Ok(mut map) = book_meta_cache().lock() {
            map.remove(&book_a);
            map.remove(&book_b);
        }
    }

    /// 审查修正（2026-12-27）阻塞回归②：正文请求按（书源 URL, 章节 URL）
    /// 复合键查到正确的书（与 JS 编排器正文路径 `webbook_content` 同源的
    /// [`lookup_book_meta_for_chapter`]），查到的结果传给 bodyJs——全局流程
    /// scope 指向另一本书时，正文 book 绑定仍以章节反查结果为准。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_body_js_book_resolved_for_chapter_by_composite_key() {
        let _lock = crate::test_support::lock_global_store();
        let pid = std::process::id();
        let source_url = format!("https://r2-chap.example.com/src/{pid}");
        let book_url = format!("https://r2-chap.example.com/b/{pid}");
        let chapter_url = format!("https://r2-chap.example.com/c/{pid}/1");
        let other_book_url = format!("https://r2-chap.example.com/b/other-{pid}");
        // 模拟详情/目录阶段记录：本书 meta + (书源, 章节) → 本书映射
        record_chapter_list_cache(
            &test_deps(),
            &book_url,
            &source_url,
            &format!("https://r2-chap.example.com/toc/{pid}"),
            "章节书",
            "章节作者",
            &[WebChapter {
                url: chapter_url.clone(),
                title: "第一章".to_string(),
                index: 0,
                is_vip: false,
                is_volume: false,
                is_pay: false,
                tag: None,
                variable: None,
                word_count: None,
            }],
        );
        // 污染源：另一本书的 meta 也在缓存，且全局 scope 指向它——正文
        // 反查必须按章节复合键命中「章节书」，而非读 scope 的书
        {
            let mut map = book_meta_cache().lock().expect("meta 缓存锁");
            map.insert(
                other_book_url.clone(),
                BookMeta {
                    name: "别的书".to_string(),
                    author: "别的作者".to_string(),
                    book_url: other_book_url.clone(),
                    toc_url: String::new(),
                    last_chapter: String::new(),
                    variable: None,
                },
            );
        }
        begin_book_flow(&other_book_url);

        // 正文路径同款反查（get_content_with_meta / webbook_content 同源）
        let meta = lookup_book_meta_for_chapter(&source_url, &chapter_url)
            .expect("章节 URL 应能反查到 meta");
        assert_eq!(
            meta.name, "章节书",
            "章节复合键反查应命中本书，而非全局 scope 指向的书"
        );

        // 正文请求（fetch_simple 携带查得的 meta，上游 BookContent.kt:86
        // 分页/正文 AnalyzeUrl 同传 ruleData=book）→ bodyJs book 为「章节书」
        let (port, _seen) = spawn_loopback_server("raw-body");
        let source = BookSource {
            book_source_url: source_url.clone(),
            ..BookSource::default()
        };
        let fetcher = test_fetcher();
        let url = format!(
            r#"http://127.0.0.1:{port}/content,{{"bodyJs":"typeof book === 'object' && book !== null ? book.name + '|' + book.lastChapter : 'no-book'"}}"#
        );
        let body = block_on(fetcher.fetch_simple(&url, None, Some(&source), Some(&meta)))
            .expect("正文请求应成功");
        assert_eq!(
            body, "章节书|第一章",
            "正文 book 绑定应为章节反查到的书（lastChapter 取目录阶段登记值）"
        );

        // 测试卫生：复位 flow scope + 移除播种缓存（防污染并行用例）
        variable_store::clear_flow_scope().expect("复位 flow scope");
        if let Ok(mut map) = book_meta_cache().lock() {
            map.remove(&book_url);
            map.remove(&other_book_url);
        }
        if let Ok(mut map) = chapter_book_cache().lock() {
            map.remove(&(source_url, chapter_url));
        }
    }

    /// 审查修正（2026-12-27，换源已知目录页路径 book 变量对齐）：「已知目录
    /// 页」直抓路径在调用方传 `book_key` 且 meta 缓存命中时，目录请求与
    /// 目录分页请求的 bodyJs 提供 `book` 变量（上游
    /// ChangeBookSourceViewModel.loadBookToc → getChapterListAwait(source,
    /// book)，BookChapterList.kt:196/74/104 分页 AnalyzeUrl 同传
    /// ruleData=book）；book_key 为 None / 缓存未命中 → 不注入（「绝不注入
    /// 别的书的信息」守卫口径不变）。
    ///
    /// 探针形态：每页 URL 带 `,{"bodyJs":…}` 选项，脚本把响应体改写为
    /// JSON 目录——章节标题携带 `book.name|book.bookUrl`（book 不可见时
    /// 退化 `no-book|none`，即负例断言面）；页 1 脚本同时产出 nextPage
    /// 指向页 2（页 2 自带 bodyJs 选项），覆盖串行分页路径
    /// （fetch_toc_page_optional 透传 book_meta）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_known_toc_path_provides_book_for_toc_and_pagination_requests() {
        let _lock = crate::test_support::lock_global_store();
        let pid = std::process::id();
        let book_key = format!("https://r2-known-toc.example.com/b/{pid}");
        let missing_key = format!("https://r2-known-toc.example.com/b/missing-{pid}");
        // 播种本书 meta（与生产同键族：换源 seed_switch_book_meta /
        // webbook_info 记录点 record_book_meta_from_info）
        {
            let mut map = book_meta_cache().lock().expect("meta 缓存锁");
            map.insert(
                book_key.clone(),
                BookMeta {
                    name: "换源书名".to_string(),
                    author: "换源作者".to_string(),
                    book_url: book_key.clone(),
                    toc_url: String::new(),
                    last_chapter: String::new(),
                    variable: None,
                },
            );
        }
        let expected_title = format!("换源书名|{book_key}");
        // 每页探针脚本片段（只用单引号——页 2 URL 需嵌入 JSON 选项，
        // 由 serde_json 转义产出合法 JSON 字符串）
        let probe_title =
            "(typeof book==='object'&&book!==null?book.name+'|'+book.bookUrl:'no-book|none')";
        // 组装一对「目录页 + 串行分页页」URL：base 定服务器、path 定页体
        // 缓存键（负例换路径，防命中正例已缓存的分页页）
        let build_toc_urls = |base: &str, path1: &str, path2: &str| -> String {
            let p2 = format!("JSON.stringify({{rows:[{{title:{probe_title},url:'/c2'}}]}})");
            let page2_url = format!(
                "{base}{path2},{{\"bodyJs\":{}}}",
                serde_json::to_string(&p2).expect("页 2 脚本 JSON 转义")
            );
            // nextPage 字面量用 JS 双引号（页 2 URL 含双引号 → 脚本源码
            // 内转义），整段脚本再经 serde_json 转义为 bodyJs 选项值
            let page2_in_js = page2_url.replace('"', "\\\"");
            let p1 = format!(
                "var u=\"{page2_in_js}\";JSON.stringify({{rows:[{{title:{probe_title},url:'/c1'}}],nextPage:u}})"
            );
            let opt1 = serde_json::to_string(&serde_json::json!({"bodyJs": p1}))
                .expect("页 1 脚本 JSON 转义");
            format!("{base}{path1},{opt1}")
        };
        // 正例/负例各用一台服务器：页体缓存按键含端口，隔离防串
        let (port_pos, _seen_pos) = spawn_loopback_server("raw-body");
        let (port_neg, _seen_neg) = spawn_loopback_server("raw-body");
        let source = BookSource {
            book_source_url: format!("https://r2-known-toc-src-{pid}.example.com"),
            rule_toc: Some(legado_core::models::rule::TocRule {
                chapter_list: Some("$.rows[*]".into()),
                chapter_name: Some(".title".into()),
                chapter_url: Some(".url".into()),
                next_toc_url: Some("$.nextPage".into()),
                ..Default::default()
            }),
            ..BookSource::default()
        };
        let fetcher = test_fetcher();
        let vars = HashMap::new();

        // ── 正例：book_key = 本书 → 目录页与串行分页页均读到 book ──
        let base_pos = format!("http://127.0.0.1:{port_pos}");
        let toc_pos = build_toc_urls(&base_pos, "/toc1", "/toc2");
        let chapters = block_on(fetcher.get_chapters_with_vars_and_name_hint(
            &source,
            &toc_pos,
            &vars,
            None,
            Some(&book_key),
        ))
        .expect("已知目录页路径（带 book_key）不应失败");
        assert_eq!(chapters.len(), 2, "目录页 1 章 + 分页页 1 章: {chapters:?}");
        assert_eq!(
            chapters[0].title, expected_title,
            "目录请求 bodyJs 应能读到 book（name|bookUrl）"
        );
        assert_eq!(
            chapters[1].title, expected_title,
            "目录分页请求 bodyJs 应同样能读到 book（串行路径透传 book_meta）"
        );

        // ── 负例①：book_key = None → 目录/分页请求均不注入 book ──
        let base_neg = format!("http://127.0.0.1:{port_neg}");
        let toc_neg = build_toc_urls(&base_neg, "/toc1", "/toc2");
        let chapters_neg = block_on(
            fetcher.get_chapters_with_vars_and_name_hint(&source, &toc_neg, &vars, None, None),
        )
        .expect("无 book_key 路径不应失败");
        assert_eq!(
            chapters_neg.len(),
            2,
            "book 不注入时章节仍保留: {chapters_neg:?}"
        );
        assert_eq!(
            chapters_neg[0].title, "no-book|none",
            "book_key=None 时目录请求 bodyJs 不应可见 book"
        );
        assert_eq!(
            chapters_neg[1].title, "no-book|none",
            "book_key=None 时分页请求 bodyJs 也不应可见 book"
        );

        // ── 负例②：book_key 提供但缓存未命中 → 同样不注入（宁缺勿错书）──
        let toc_miss = build_toc_urls(&base_neg, "/toc1m", "/toc2m");
        let chapters_miss = block_on(fetcher.get_chapters_with_vars_and_name_hint(
            &source,
            &toc_miss,
            &vars,
            None,
            Some(&missing_key),
        ))
        .expect("缓存未命中路径不应失败");
        assert_eq!(
            chapters_miss.len(),
            2,
            "缓存未命中时章节仍保留: {chapters_miss:?}"
        );
        assert_eq!(
            chapters_miss[0].title, "no-book|none",
            "book_key 缓存未命中时目录请求 bodyJs 不应注入 book"
        );
        assert_eq!(
            chapters_miss[1].title, "no-book|none",
            "book_key 缓存未命中时分页请求 bodyJs 也不应注入 book"
        );

        // 测试卫生：移除播种 meta（防污染并行用例）
        if let Ok(mut map) = book_meta_cache().lock() {
            map.remove(&book_key);
            map.remove(&missing_key);
        }
    }

    /// 审查修正（2026-12-27）：函数级——同时指定 `type` 与 `bodyJs` 时
    /// bodyJs 不执行（上游 `AnalyzeUrl.kt:523-526` type 分支提前返回），
    /// 正文保持原样；对照组证明守卫不误伤「仅 bodyJs」正常路径。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_apply_body_js_option_skipped_when_type_option_set() {
        let with_type = AnalyzeUrl::parse(
            r#"http://127.0.0.1:1/x,{"type":"hex","bodyJs":"result.replace('old','new')"}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 type+bodyJs 选项");
        let body = apply_body_js_option("old-body".to_string(), &with_type)
            .expect("type 守卫分支不应报错");
        assert_eq!(
            body, "old-body",
            "指定 type 时 bodyJs 不应执行，正文应保持原样"
        );

        let only_body_js = AnalyzeUrl::parse(
            r#"http://127.0.0.1:1/x,{"bodyJs":"result.replace('old','new')"}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 bodyJs 选项");
        let body = apply_body_js_option("old-body".to_string(), &only_body_js)
            .expect("仅 bodyJs 分支不应报错");
        assert_eq!(body, "new-body", "仅 bodyJs（无 type）仍应执行替换");
    }

    /// 审查修正（2026-12-27）：详情路径（fetch_page）——同时指定 `type` 与
    /// `bodyJs` 时 bodyJs 不执行。详情路径的 type 分支本就提前返回（G12：
    /// 原始字节 hex 编码），本测试钉住「bodyJs 不作用于该路径」的既有行为
    /// （函数内守卫收敛后双保险；若 bodyJs 被误执行，hex 将是替换后文本的编码）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_fetch_page_body_js_skipped_when_type_option_set() {
        let (port, _seen) = spawn_loopback_server("old-body");
        let analyze_url = AnalyzeUrl::parse(
            &format!(
                r#"http://127.0.0.1:{port}/x,{{"type":"hex","bodyJs":"result.replace('old','new')"}}"#
            ),
            &HashMap::new(),
            1,
        )
        .expect("解析 type+bodyJs 选项");
        let fetcher = test_fetcher();
        let body = block_on(fetcher.fetch_url(&analyze_url, None)).expect("详情请求应成功");
        // "old-body" 的 hex（小写）；bodyJs 若误执行则会是 "new-body" 的 hex
        assert_eq!(
            body, "6f6c642d626f6479",
            "指定 type 时详情应返回原始字节 hex，bodyJs 不应执行"
        );
    }

    /// 审查修正（2026-12-27）：正文路径（fetch_simple_cached）——该路径无
    /// type 提前返回分支，修复前 type 与 bodyJs 并存时无条件执行 bodyJs
    /// （偏离上游）；修复后 bodyJs 不执行，正文保持解码后原文。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_fetch_simple_body_js_skipped_when_type_option_set() {
        let (port, _seen) = spawn_loopback_server("old-body");
        let url = format!(
            r#"http://127.0.0.1:{port}/content,{{"type":"hex","bodyJs":"result.replace('old','new')"}}"#
        );
        let fetcher = test_fetcher();
        let body = block_on(fetcher.fetch_simple(&url, None, None, None)).expect("正文请求应成功");
        assert_eq!(
            body, "old-body",
            "指定 type 时 bodyJs 不应执行，正文应保持原样"
        );
    }

    /// 审查修正（2026-12-27）：目录分页路径（fetch_toc_page_optional）——
    /// 同正文路径无 type 提前返回分支；修复后 type 与 bodyJs 并存时
    /// bodyJs 不执行，目录页正文保持解码后原文。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_fetch_toc_page_body_js_skipped_when_type_option_set() {
        let (port, _seen) = spawn_loopback_server("old-body");
        let url = format!(
            r#"http://127.0.0.1:{port}/toc,{{"type":"hex","bodyJs":"result.replace('old','new')"}}"#
        );
        let fetcher = test_fetcher();
        let body = block_on(fetcher.fetch_toc_page_optional(&url, None, None, None))
            .expect("目录分页请求应成功")
            .expect("2xx 应返回 Some(body)");
        assert_eq!(
            body, "old-body",
            "指定 type 时 bodyJs 不应执行，目录正文应保持原样"
        );
    }

    /// 审查修正（2026-12-27）：目录并发分页路径——修复前分页 URL 同时指定
    /// `type` 与 `bodyJs` 时无条件执行 bodyJs；修复后不执行，分页页按原文
    /// 解析章节。若 bodyJs 被误执行，p2 页章节名会从 `old-chapter` 被替换为
    /// `new-chapter`（JSON 仍合法、解析不报错，仅章节名变化，故以章节名判别）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_concurrent_toc_page_body_js_skipped_when_type_option_set() {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        // 回环服务器：首页给 1 章 + 两个并发分页 URL（p2 带 type+bodyJs 选项、
        // p3 无选项对照）；p2 章节名含 "old"（bodyJs 误执行会替换为 "new"）
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head).to_string();
                let target = head_str
                    .lines()
                    .next()
                    .unwrap_or("")
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("/")
                    .to_string();
                let path = target.split('?').next().unwrap_or("/");
                let body = if path == "/toc/first" {
                    format!(
                        r#"{{"rows":[{{"name":"第一章","url":"/c/1"}}],"nextPages":["http://127.0.0.1:{port}/toc/p2,{{\"type\":\"hex\",\"bodyJs\":\"result.replace('old','new')\"}}","http://127.0.0.1:{port}/toc/p3"]}}"#
                    )
                } else if path == "/toc/p2" {
                    r#"{"rows":[{"name":"old-chapter","url":"/c/2"}]}"#.to_string()
                } else {
                    r#"{"rows":[{"name":"第三章","url":"/c/3"}]}"#.to_string()
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.flush();
            }
        });

        let same_site = format!("http://127.0.0.1:{port}");
        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": same_site,
            "bookSourceName": "并发分页 bodyJs type 守卫",
            "ruleToc": {
                "chapterList": "$.rows",
                "chapterName": "$.name",
                "chapterUrl": "$.url",
                "nextTocUrl": "$.nextPages[*]"
            }
        }))
        .expect("书源 json");

        let chapters = block_on(test_fetcher().get_chapters_with_vars(
            &source,
            &format!("{same_site}/toc/first"),
            &HashMap::new(),
        ))
        .expect("目录抓取应成功");
        assert_eq!(chapters.len(), 3, "首抓 1 章 + 两个并发分页各 1 章");
        let titles: Vec<&str> = chapters.iter().map(|c| c.title.as_str()).collect();
        assert!(
            titles.contains(&"old-chapter"),
            "p2 分页页章节名应保持原样（bodyJs 不应执行）: {titles:?}"
        );
        assert!(
            !titles.contains(&"new-chapter"),
            "bodyJs 不得替换章节名: {titles:?}"
        );
    }

    /// webView 分流：走既有 WebView 通道（headers 透传 / webJs / delayTime /
    /// source_key 留空 / bodyJs 不执行 / final_url 回传），GET 不发普通 HTTP
    #[test]
    fn test_url_option_webview_routes_channel_with_headers_and_meta() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());

        let (port, seen) = spawn_loopback_server("old-body");
        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let headers = legado_core::webview_channel::webview_manager().request_headers(&evt.key);
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "<html>from-webview-old-body</html>",
                "https://final.webview.test/redirected",
                true,
            );
            (evt, headers, hit)
        });

        let analyze_url = AnalyzeUrl::parse(
            &format!(
                r#"http://127.0.0.1:{port}/page,{{"webView":true,"webJs":"document.title","webViewDelayTime":1500,"bodyJs":"result.replace('old','new')"}}"#
            ),
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let source_headers = HashMap::from([
            ("X-Custom".to_string(), "v1".to_string()),
            ("proxy".to_string(), "http://u:p@127.0.0.1:1".to_string()),
        ]);
        let fetcher = test_fetcher();
        let page = block_on(fetcher.fetch_page(
            &analyze_url,
            Some(&source_headers),
            None,
            None,
            None,
            None,
        ))
        .expect("webView 通道请求应成功");

        // 结果不再 decode_web_response（原样 Unicode），bodyJs 不作用于 webView 分支
        assert_eq!(page.body, "<html>from-webview-old-body</html>");
        assert_eq!(page.final_url, "https://final.webview.test/redirected");
        assert!(
            seen.lock().unwrap().is_empty(),
            "webView GET 分支不得发普通 HTTP 请求（不静默回退）"
        );

        let (evt, headers_json, hit) = receiver.join().unwrap();
        assert!(hit, "submit 应命中进行中请求");
        assert_eq!(evt.action, "webView");
        assert_eq!(evt.url, format!("http://127.0.0.1:{port}/page"));
        assert_eq!(evt.html, "");
        assert_eq!(evt.js, "document.title");
        assert_eq!(evt.delay_time, 1500);
        assert!(!evt.is_rule, "URL 选项路径 is_rule 恒 false");
        assert!(
            evt.source_key.is_empty(),
            "source_key 必须留空（防 Android 按非空规则额外注入 JS 接口）"
        );
        let headers: serde_json::Value =
            serde_json::from_str(&headers_json).expect("headers 应为 JSON 对象串");
        assert_eq!(headers["X-Custom"], "v1");
        assert!(
            headers["User-Agent"]
                .as_str()
                .is_some_and(|s| !s.is_empty()),
            "缺 UA 时补默认 UA: {headers}"
        );
        assert!(headers.get("proxy").is_none(), "proxy 伪头不得进 headers");
        assert!(
            headers.get("Cookie").is_none(),
            "属域 JS cookie 走 cookie 字段，不并入 headers"
        );

        drain_webview_subscribers();
    }

    /// webView + POST：先发 POST 取响应体作 html/base，再走 WebView 通道
    #[test]
    fn test_url_option_webview_post_preflights_http_then_loads_html() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let (port, seen) = spawn_loopback_server("posted-html");
        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "post-result",
                "",
                false,
            );
            (evt, hit)
        });

        let analyze_url = AnalyzeUrl::parse(
            &format!(
                r#"http://127.0.0.1:{port}/post,{{"webView":true,"method":"POST","body":"a=1"}}"#
            ),
            &HashMap::new(),
            1,
        )
        .expect("解析 webView POST 选项");
        let fetcher = test_fetcher();
        let page = block_on(fetcher.fetch_page(&analyze_url, None, None, None, None, None))
            .expect("webView POST 请求应成功");
        assert_eq!(page.body, "post-result");
        // 未回传 final_url → 回退 POST 预检的最终 URL（请求 URL）
        assert_eq!(page.final_url, format!("http://127.0.0.1:{port}/post"));

        let (evt, hit) = receiver.join().unwrap();
        assert!(hit);
        assert_eq!(evt.html, "posted-html", "POST 响应体应作为 WebView html");
        assert_eq!(evt.url, format!("http://127.0.0.1:{port}/post"));
        let seen = seen.lock().unwrap();
        let head = seen.first().expect("应发起一次 POST 预检");
        assert!(
            head.lines().next().unwrap_or("").starts_with("POST "),
            "预检应为 POST: {head}"
        );

        drain_webview_subscribers();
    }

    /// webView 失败路径①：无订阅者 → 明确报错，不静默回退普通 HTTP
    #[test]
    fn test_url_option_webview_without_subscriber_errors_without_http_fallback() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());

        let (port, seen) = spawn_loopback_server("http-should-not-be-hit");
        let analyze_url = AnalyzeUrl::parse(
            &format!(r#"http://127.0.0.1:{port}/page,{{"webView":true}}"#),
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let fetcher = test_fetcher();
        let err = block_on(fetcher.fetch_page(&analyze_url, None, None, None, None, None))
            .expect_err("无订阅者必须报错");
        let msg = err.to_string();
        assert!(
            msg.contains("webView=true") && msg.contains("无 WebView 通道订阅者"),
            "错误文案应说明 webView 选项要求与失败原因: {msg}"
        );
        assert!(
            seen.lock().unwrap().is_empty(),
            "不得静默回退普通 HTTP（回环服务器零请求）"
        );
    }

    /// webView 失败路径②：桌面端回传 `[ERROR] ...` → 明确报错（含原因）
    #[test]
    fn test_url_option_webview_error_result_propagates() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "[ERROR] WebView 能力在当前平台不可用（仅 Android/iOS/macOS）",
                "",
                false,
            )
        });

        let analyze_url = AnalyzeUrl::parse(
            "https://desktop-unavailable.invalid/page,{\"webView\":true}",
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let fetcher = test_fetcher();
        let err = block_on(fetcher.fetch_page(&analyze_url, None, None, None, None, None))
            .expect_err("WebView 返回 [ERROR] 必须上抛");
        let msg = err.to_string();
        assert!(
            msg.contains("webView=true") && msg.contains("[ERROR] WebView 能力在当前平台不可用"),
            "错误应保留 webView 选项上下文与平台失败原因: {msg}"
        );
        assert!(receiver.join().unwrap());

        drain_webview_subscribers();
    }

    /// 批2C R10 修复回归：内部 `CookieJar` 标记头不得经 WebView 事件头外泄
    /// （fetch_page 路径；搜索路径同受 `serialize_webview_headers` 剔除保护）
    #[test]
    fn test_url_option_webview_headers_strip_cookie_jar_marker() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let (port, _seen) = spawn_loopback_server("unused-body");
        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let headers = legado_core::webview_channel::webview_manager().request_headers(&evt.key);
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "<html>ok</html>",
                "",
                false,
            );
            (headers, hit)
        });

        let analyze_url = AnalyzeUrl::parse(
            &format!(r#"http://127.0.0.1:{port}/page,{{"webView":true}}"#),
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        // 模拟 `apply_cookie_jar_marker`（enabledCookieJar=true）补入的写侧
        // 标记头：HTTP 发送侧由 legado-net 剥离，WebView 通道侧必须同样剔除
        let source_headers =
            HashMap::from([(legado_net::COOKIE_JAR_HEADER.to_string(), "1".to_string())]);
        let fetcher = test_fetcher();
        let page = block_on(fetcher.fetch_page(
            &analyze_url,
            Some(&source_headers),
            None,
            None,
            None,
            None,
        ))
        .expect("WebView 通道请求应成功");
        assert_eq!(page.body, "<html>ok</html>");

        let (headers_json, hit) = receiver.join().unwrap();
        assert!(hit);
        let headers: serde_json::Value =
            serde_json::from_str(&headers_json).expect("headers 应为 JSON 对象串");
        let obj = headers.as_object().expect("headers 应为 JSON 对象");
        assert!(
            !obj.keys()
                .any(|k| k.eq_ignore_ascii_case(legado_net::COOKIE_JAR_HEADER)),
            "CookieJar 标记头不得进 WebView 事件头: {headers_json}"
        );

        drain_webview_subscribers();
    }

    /// 批2C T8b：`webview_fetch` 等待超时参数化生效——订阅者不回传结果时，
    /// 应在给定预算（~1s）内返回明确超时错误，而非旧硬编码 60s
    #[test]
    fn test_webview_fetch_wait_timeout_param_returns_timeout() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());

        let rx = legado_core::webview_channel::webview_manager().subscribe();
        // 接收线程：收到事件但不回传（持 rx 保持订阅存活）
        let receiver = std::thread::spawn(move || {
            let _ = rx.recv_timeout(Duration::from_secs(10));
        });

        let analyze_url = AnalyzeUrl::parse(
            "https://wait-budget.test/page,{\"webView\":true}",
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let client = test_deps().client;
        let start = Instant::now();
        let err = block_on(webview_fetch(
            &analyze_url,
            &HashMap::new(),
            None,
            &client,
            None,
            Duration::from_secs(1),
        ))
        .expect_err("订阅者不回传必须超时");
        let elapsed = start.elapsed();
        assert!(
            matches!(err, LegadoError::Timeout(_)),
            "应为明确超时错误: {err:?}"
        );
        assert!(
            elapsed >= Duration::from_millis(900),
            "应等待至超时预算用尽: {elapsed:?}"
        );
        assert!(
            elapsed < Duration::from_secs(10),
            "超时须随预算立即返回，而非旧 60s 硬编码: {elapsed:?}"
        );
        receiver.join().unwrap();

        drain_webview_subscribers();
    }

    /// 批2C T8c：取消守卫——`webview_fetch` future 被 drop（搜索取消 / 单源
    /// 超时 abort）后，通道内请求与阻塞等待线程应立即释放，而非滞留至等待
    /// 超时（60s 预算下滞留不可接受；轮询窗口 2s 即可暴露守卫失效）
    #[test]
    fn test_webview_fetch_drop_guard_releases_channel_request() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());

        // rx 留在测试作用域保持订阅存活（事件无人读取，无碍）
        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let analyze_url = AnalyzeUrl::parse(
            "https://drop-guard.test/page,{\"webView\":true}",
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let client = test_deps().client;
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .expect("test runtime");
        runtime.block_on(async move {
            let task = tokio::spawn(async move {
                webview_fetch(
                    &analyze_url,
                    &HashMap::new(),
                    None,
                    &client,
                    None,
                    Duration::from_secs(60),
                )
                .await
            });
            let mut appeared = false;
            for _ in 0..40 {
                tokio::time::sleep(Duration::from_millis(50)).await;
                if !legado_core::webview_channel::webview_manager()
                    .pending()
                    .is_empty()
                {
                    appeared = true;
                    break;
                }
            }
            assert!(appeared, "WebView 请求应进入通道");
            // 模拟搜索取消：abort → future drop → 取消守卫应立即取消通道内请求
            task.abort();
            let _ = task.await;
            let mut released = false;
            for _ in 0..40 {
                tokio::time::sleep(Duration::from_millis(50)).await;
                if legado_core::webview_channel::webview_manager()
                    .pending()
                    .is_empty()
                {
                    released = true;
                    break;
                }
            }
            assert!(
                released,
                "future drop 后取消守卫应立即释放通道内请求（不得滞留至 60s 超时）"
            );
        });
        drop(rx);

        drain_webview_subscribers();
    }

    // ─── P2-1：正文规则脚本穿透（单遍加载） ───

    /// P2-1（对齐上游 `BackstageWebView(javaScript = webJs ?: jsStr,
    /// sourceRegex = sourceRegex)`，AnalyzeUrl.kt:495-513 + WebBook.kt:456）：
    /// URL 选项 `webJs` 优先于正文规则 webJs（jsStr）。
    #[test]
    fn test_fetch_page_webview_url_option_js_wins_over_rule_js() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key, "r-url-js", "", false,
            );
            (evt, hit)
        });

        let analyze_url = AnalyzeUrl::parse(
            r#"https://p21.test/page1,{"webView":true,"webJs":"url-js"}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let fetcher = test_fetcher();
        let page =
            block_on(fetcher.fetch_page(&analyze_url, None, None, Some("rule-js"), None, None))
                .expect("webView 请求应成功");
        assert_eq!(page.body, "r-url-js");

        let (evt, hit) = receiver.join().unwrap();
        assert!(hit);
        assert_eq!(evt.action, "webView");
        assert_eq!(
            evt.js, "url-js",
            "URL 选项 webJs 应优先于正文规则 webJs（上游 webJs ?: jsStr）"
        );
        assert_eq!(evt.source_regex, "");

        drain_webview_subscribers();
    }

    /// P2-1：URL 选项无 `webJs` 时回落正文规则 webJs（jsStr）。
    #[test]
    fn test_fetch_page_webview_rule_js_used_when_url_option_absent() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "r-rule-js",
                "",
                false,
            );
            (evt, hit)
        });

        let analyze_url = AnalyzeUrl::parse(
            r#"https://p21.test/page2,{"webView":true}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let fetcher = test_fetcher();
        let page =
            block_on(fetcher.fetch_page(&analyze_url, None, None, Some("rule-js"), None, None))
                .expect("webView 请求应成功");
        assert_eq!(page.body, "r-rule-js");

        let (evt, hit) = receiver.join().unwrap();
        assert!(hit);
        assert_eq!(evt.action, "webView");
        assert_eq!(evt.js, "rule-js", "URL 选项缺 webJs 应回落正文规则 webJs");

        drain_webview_subscribers();
    }

    /// P2-1：正文规则 `sourceRegex` 非空 → 嗅探模式（`action=webViewGetSource`，
    /// 对齐上游 `SnifferWebClient`：命中 sourceRegex 的资源 URL 即响应体，
    /// javaScript 仅执行副作用、结果丢弃）；webJs 仍穿透（javaScript）。
    #[test]
    fn test_fetch_page_webview_source_regex_switches_to_sniffer_mode() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "https://api.target.test/data.json",
                "",
                false,
            );
            (evt, hit)
        });

        let analyze_url = AnalyzeUrl::parse(
            r#"https://p21.test/page3,{"webView":true}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let fetcher = test_fetcher();
        let page = block_on(fetcher.fetch_page(
            &analyze_url,
            None,
            None,
            Some("rule-js"),
            Some(r"https://api\.target\.test/.*"),
            None,
        ))
        .expect("webView 嗅探请求应成功");
        assert_eq!(page.body, "https://api.target.test/data.json");

        let (evt, hit) = receiver.join().unwrap();
        assert!(hit);
        assert_eq!(
            evt.action, "webViewGetSource",
            "sourceRegex 非空应切嗅探模式（对齐上游 SnifferWebClient）"
        );
        assert_eq!(evt.source_regex, r"https://api\.target\.test/.*");
        assert_eq!(
            evt.js, "rule-js",
            "嗅探模式 javaScript 仍穿透（副作用执行、结果丢弃——对齐上游 BackstageWebView）"
        );

        drain_webview_subscribers();
    }

    /// P2-1：URL 选项与正文规则皆无脚本 → JS 收集模式（`action=webView`、
    /// js 空——Android 桥缺省收集 `document.documentElement.outerHTML`，
    /// 对齐上游 `HtmlWebViewClient.getJs()`）。
    #[test]
    fn test_fetch_page_webview_no_scripts_uses_collect_mode() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "<html>collected</html>",
                "",
                false,
            );
            (evt, hit)
        });

        let analyze_url = AnalyzeUrl::parse(
            r#"https://p21.test/page4,{"webView":true}"#,
            &HashMap::new(),
            1,
        )
        .expect("解析 webView 选项");
        let fetcher = test_fetcher();
        let page = block_on(fetcher.fetch_page(&analyze_url, None, None, None, None, None))
            .expect("webView 请求应成功");
        assert_eq!(page.body, "<html>collected</html>");

        let (evt, hit) = receiver.join().unwrap();
        assert!(hit);
        assert_eq!(evt.action, "webView");
        assert_eq!(evt.js, "");
        assert_eq!(evt.source_regex, "");

        drain_webview_subscribers();
    }

    /// P2-1 回归（双重加载 → 单遍加载）：`webView=true` 时正文规则 webJs 在
    /// 抓取链的**一次** WebView 加载内穿透完成；`apply_content_web_hooks`
    /// （DOM 通道二次加载）应被跳过——改前页面被加载两次（地址设置一次 +
    /// 正文规则处理二次加载，WebBook.kt:448 上游为单遍 `getStrResponseAwait`）。
    /// 判别：接收端回传首次结果后短窗等待——若出现第二次 WebView 请求
    /// （旧钩子触发）则本用例失败；第二次请求同时回传结果使主线程解阻
    /// （回归时不致悬挂 60s 等待超时）。
    #[test]
    fn test_get_content_webview_single_load_no_second_hook() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "<html><body><div id=\"content\">来自 WebView 的正文</div></body></html>",
                "",
                false,
            );
            // 短窗等待可能的第二次事件（旧双重加载钩子会发起第二个请求）
            let second = rx.recv_timeout(Duration::from_millis(1500)).ok();
            let second_hit = second.as_ref().map(|evt2| {
                legado_core::webview_channel::submit_webview_result_with_meta(
                    &evt2.key,
                    "second-load-result",
                    "",
                    false,
                )
            });
            (evt, hit, second, second_hit)
        });

        let source: BookSource = serde_json::from_value(serde_json::json!({
            "bookSourceUrl": "https://p21-single.test",
            "bookSourceName": "P2-1 单遍加载测试源",
            "ruleContent": {
                "content": "#content@text",
                "webJs": "rule-js"
            }
        }))
        .expect("书源 json");
        let chapter = WebChapter {
            index: 0,
            title: "第1章".to_string(),
            url: "https://p21-single.test/chapter/1,{\"webView\":true}".to_string(),
            is_vip: false,
            is_volume: false,
            is_pay: false,
            tag: None,
            variable: None,
            word_count: None,
        };
        let fetcher = test_fetcher();
        let content = block_on(fetcher.get_content(&source, &chapter)).expect("正文抓取应成功");
        assert!(
            content.contains("来自 WebView 的正文"),
            "正文应来自单遍 WebView 加载结果: {content:?}"
        );

        let (evt, hit, second, _second_hit) = receiver.join().unwrap();
        assert!(hit);
        assert_eq!(evt.action, "webView");
        assert_eq!(
            evt.js, "rule-js",
            "规则 webJs 应穿透进单遍加载（URL 选项无 webJs）"
        );
        assert!(
            second.is_none(),
            "P2-1：只允许一次加载——不得出现第二次 WebView 请求（webView=true 时旧 apply_content_web_hooks 双重加载钩子应被跳过）"
        );

        drain_webview_subscribers();
    }

    // ─── 批量获取正文（对齐原版 WebBook.getContentBatchAwait /
    // BookContent.analyzeContentBatch / JsSourceBook.getContentBatchAwait） ───

    /// 批量测试章节夹具（WebChapter 无 Default，显式构造）
    fn batch_web_chapter(index: i32, url: &str, title: &str) -> WebChapter {
        WebChapter {
            index,
            title: title.to_string(),
            url: url.to_string(),
            is_vip: false,
            is_volume: false,
            is_pay: false,
            tag: None,
            variable: None,
            word_count: None,
        }
    }

    /// 记录 sink 日志：(index, content) 按保存顺序收集
    fn batch_recording_log() -> Arc<Mutex<Vec<(i32, String)>>> {
        Arc::new(Mutex::new(Vec::new()))
    }

    fn batch_sink(
        log: Arc<Mutex<Vec<(i32, String)>>>,
    ) -> legado_js::host_api::batch_content::BatchSaveSink {
        Arc::new(
            move |ch: &legado_js::host_api::batch_content::BatchChapter, content: &str| {
                log.lock().unwrap().push((ch.index, content.to_string()));
                Ok(true)
            },
        )
    }

    /// 支持批量的常规源夹具：contentBatch 规则 + maxBatchSize=3
    fn batch_regular_source(content_batch: &str) -> BookSource {
        BookSource {
            book_source_url: "https://batch-regular.example.com".to_string(),
            book_source_name: "批量常规源".to_string(),
            rule_content: Some(ContentRule {
                content_batch: Some(content_batch.to_string()),
                max_batch_size: Some(3),
                ..Default::default()
            }),
            ..Default::default()
        }
    }

    // ── contentBatch 规则拆分（纯逻辑，两种构建档都跑） ──

    #[test]
    fn test_split_content_batch_js_bare_script_single_segment() {
        // 裸 JS（不以 <js>/@js: 开头）→ 单段原样
        let script = "var a = chapters;\njava.cacheContent(chapters[0], 'x');";
        assert_eq!(
            split_content_batch_js(script).unwrap(),
            vec![script.to_string()]
        );
    }

    #[test]
    fn test_split_content_batch_js_bare_may_contain_js_markers() {
        // 裸 JS 内部可含 "<js>" 字符串字面量，不解析（对齐上游注释
        // "Bare JS may itself contain a string such as '<js>'"）
        let script = "var s = '<js>不是代码块</js>'; result = s;";
        assert_eq!(
            split_content_batch_js(script).unwrap(),
            vec![script.to_string()]
        );
    }

    #[test]
    fn test_split_content_batch_js_single_wrapped_block() {
        assert_eq!(
            split_content_batch_js("<js>var a = 1;</js>").unwrap(),
            vec!["var a = 1;".to_string()]
        );
    }

    #[test]
    fn test_split_content_batch_js_multiple_blocks() {
        let script = "<js>var a = 1;</js>\n<js>var b = 2;</js>";
        assert_eq!(
            split_content_batch_js(script).unwrap(),
            vec!["var a = 1;".to_string(), "var b = 2;".to_string()]
        );
    }

    #[test]
    fn test_split_content_batch_js_at_js_to_end() {
        // "@js:" 吞到串尾
        assert_eq!(
            split_content_batch_js("@js:var a = chapters.length;").unwrap(),
            vec!["var a = chapters.length;".to_string()]
        );
    }

    #[test]
    fn test_split_content_batch_js_mixed_blocks_and_at_js() {
        let script = "<js>var a = 1;</js>@js:var b = 2;";
        assert_eq!(
            split_content_batch_js(script).unwrap(),
            vec!["var a = 1;".to_string(), "var b = 2;".to_string()]
        );
    }

    #[test]
    fn test_split_content_batch_js_case_insensitive_markers() {
        // 标记大小写不敏感（JS_PATTERN CASE_INSENSITIVE），内码保持原样
        assert_eq!(
            split_content_batch_js("<JS>Var A = 1;</JS>").unwrap(),
            vec!["Var A = 1;".to_string()]
        );
        assert_eq!(
            split_content_batch_js("@JS:var b = 2;").unwrap(),
            vec!["var b = 2;".to_string()]
        );
    }

    #[test]
    fn test_split_content_batch_js_inter_text_rejected() {
        // 段间非 JS 文本（上游 Default 模式段 → 抛同款异常）
        let err =
            split_content_batch_js("<js>var a = 1;</js>普通文本<js>var b = 2;</js>").unwrap_err();
        assert!(
            err.to_string().contains("批量正文规则只能包含 JavaScript"),
            "{}",
            err
        );
    }

    #[test]
    fn test_split_content_batch_js_tail_text_rejected() {
        let err = split_content_batch_js("<js>var a = 1;</js>尾部文本").unwrap_err();
        assert!(
            err.to_string().contains("批量正文规则只能包含 JavaScript"),
            "{}",
            err
        );
    }

    #[test]
    fn test_split_content_batch_js_unclosed_block_rejected() {
        // "<js>" 无闭合：JS_PATTERN 该位置不匹配 → 整串成为非 JS 文本 → 报错
        let err = split_content_batch_js("<js>var a = 1;").unwrap_err();
        assert!(
            err.to_string().contains("批量正文规则只能包含 JavaScript"),
            "{}",
            err
        );
    }

    #[test]
    fn test_split_content_batch_js_empty_rejected() {
        let err = split_content_batch_js("   ").unwrap_err();
        assert!(
            err.to_string().contains("书源未配置批量正文规则"),
            "{}",
            err
        );
    }

    // ── webbook_content_batch 入口（不支持批量的源：两种构建档都跑） ──

    #[test]
    fn test_webbook_content_batch_unsupported_source_errors() {
        let chapters = vec![batch_web_chapter(0, "https://a.example/c0", "第一章")];

        // 完全无批量配置
        let source = BookSource {
            book_source_url: "https://batch-none.example.com".to_string(),
            ..Default::default()
        };
        let err = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(),
            &chapters,
            batch_sink(batch_recording_log()),
        ))
        .unwrap_err();
        assert!(err.to_string().contains("书源未启用批量正文"), "{}", err);

        // maxBatchSize = 1 → 不支持（对齐 supportContentBatch >1 判定）
        let mut source2 = batch_regular_source("var a = 1;");
        source2.rule_content.as_mut().unwrap().max_batch_size = Some(1);
        let err = block_on(webbook_content_batch(
            test_deps(),
            &source2,
            &Book::default(),
            &chapters,
            batch_sink(batch_recording_log()),
        ))
        .unwrap_err();
        assert!(err.to_string().contains("书源未启用批量正文"), "{}", err);

        // contentBatch 空白 → 常规源不支持
        let mut source3 = batch_regular_source("var a = 1;");
        source3.rule_content.as_mut().unwrap().content_batch = Some("  ".to_string());
        let err = block_on(webbook_content_batch(
            test_deps(),
            &source3,
            &Book::default(),
            &chapters,
            batch_sink(batch_recording_log()),
        ))
        .unwrap_err();
        assert!(err.to_string().contains("书源未启用批量正文"), "{}", err);
    }

    #[test]
    fn test_webbook_content_batch_empty_chapters_short_circuits() {
        // 空批次短路：不支持批量的源也直接返回空（不报错）
        let source = BookSource::default();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(),
            &[],
            batch_sink(batch_recording_log()),
        ))
        .unwrap();
        assert!(missing.is_empty());
    }

    // ── webbook_content_batch 执行（需要 quickjs 档） ──

    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_regular_source_saves_all() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        // 常规源裸 JS 规则：chapters 绑定为 JS 数组（BookChapter camelCase），
        // baseUrl = book.tocUrl；逐章经 java.cacheContent 保存
        let source = batch_regular_source(
            r#"var list = chapters;
for (var i = 0; i < list.length; i++) {
  java.cacheContent(list[i], '批量:' + list[i].title + '|' + baseUrl);
}"#,
        );
        let book = Book {
            name: "测试书".to_string(),
            toc_url: "https://book.example.com/toc".to_string(),
            ..Book::default()
        };
        let chapters = vec![
            batch_web_chapter(0, "https://book.example.com/c0", "第一章"),
            batch_web_chapter(1, "https://book.example.com/c1", "第二章"),
            batch_web_chapter(2, "https://book.example.com/c2", "第三章"),
        ];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &book,
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert!(missing.is_empty(), "全部章节应已保存: {missing:?}");
        let saved = log.lock().unwrap();
        assert_eq!(saved.len(), 3, "应保存 3 章: {saved:?}");
        assert_eq!(
            saved[0],
            (0, "批量:第一章|https://book.example.com/toc".to_string())
        );
        assert_eq!(
            saved[1],
            (1, "批量:第二章|https://book.example.com/toc".to_string())
        );
        assert_eq!(
            saved[2],
            (2, "批量:第三章|https://book.example.com/toc".to_string())
        );
    }

    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_missing_chapters_keep_order() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        // 只保存偶数 index 章 → 缺失列表保持原批次顺序（调用方据此回退单章）
        let source = batch_regular_source(
            r#"var list = chapters;
for (var i = 0; i < list.length; i++) {
  if (list[i].index % 2 === 0) java.cacheContent(list[i], '批量' + list[i].index);
}"#,
        );
        let chapters = vec![
            batch_web_chapter(0, "https://book.example.com/c0", "第一章"),
            batch_web_chapter(1, "https://book.example.com/c1", "第二章"),
            batch_web_chapter(2, "https://book.example.com/c2", "第三章"),
        ];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(),
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert_eq!(missing.len(), 1, "应缺 1 章: {missing:?}");
        assert_eq!(missing[0].index, 1, "缺失章应保持原批次顺序");
        assert_eq!(missing[0].title, "第二章");
        assert_eq!(missing[0].url, "https://book.example.com/c1");
    }

    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_wrapped_js_segments_share_scope() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        // <js> 包裹段：多段在同一引擎顺序求值（前段定义、后段使用）
        let source = batch_regular_source(
            "<js>var marker = '段标记';</js>\n<js>java.cacheContent(chapters[0], marker);</js>",
        );
        let chapters = vec![batch_web_chapter(
            0,
            "https://book.example.com/c0",
            "第一章",
        )];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(),
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert!(missing.is_empty(), "{missing:?}");
        let saved = log.lock().unwrap();
        assert_eq!(*saved, vec![(0, "段标记".to_string())]);
    }

    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_js_source() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        // JS 源：getContentBatch 函数（chapters/book 为 JSON 字符串，与
        // getContent 同参数形态），经 java.cacheContent 保存
        let mut source = BookSource {
            book_source_url: "https://batch-js.example.com".to_string(),
            book_source_name: "批量JS源".to_string(),
            main_js: Some(
                r#"function getContentBatch(chapters, book) {
  var list = JSON.parse(chapters);
  var b = JSON.parse(book);
  for (var i = 0; i < list.length; i++) {
    java.cacheContent(list[i], 'JS批量:' + list[i].title + ':' + b.name);
  }
}"#
                .to_string(),
            ),
            ..Default::default()
        };
        source.rule_content = Some(ContentRule {
            max_batch_size: Some(4),
            ..Default::default()
        });
        let book = Book {
            name: "JS批量书".to_string(),
            ..Book::default()
        };
        let chapters = vec![
            batch_web_chapter(0, "https://js.example/c0", "第一章"),
            batch_web_chapter(1, "https://js.example/c1", "第二章"),
        ];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &book,
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert!(missing.is_empty(), "{missing:?}");
        let saved = log.lock().unwrap();
        assert_eq!(saved[0], (0, "JS批量:第一章:JS批量书".to_string()));
        assert_eq!(saved[1], (1, "JS批量:第二章:JS批量书".to_string()));
    }

    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_replace_regex_wraps_sink() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        // replaceRegex 包裹 sink：先逐行 trim 拼接 → 替换 → 再落保存
        // （对齐上游 applyContentReplace 时序；##模式## 纯替换规则形态）
        let mut source = batch_regular_source(
            r#"var list = chapters;
for (var i = 0; i < list.length; i++) {
  java.cacheContent(list[i], '批量:' + list[i].index);
}"#,
        );
        source.rule_content.as_mut().unwrap().replace_regex = Some("##批量##X".to_string());
        let chapters = vec![
            batch_web_chapter(0, "https://book.example.com/c0", "第一章"),
            batch_web_chapter(1, "https://book.example.com/c1", "第二章"),
        ];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(),
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert!(missing.is_empty(), "{missing:?}");
        let saved = log.lock().unwrap();
        assert_eq!(saved[0], (0, "X:0".to_string()), "replaceRegex 应生效");
        assert_eq!(saved[1], (1, "X:1".to_string()));
    }

    /// [替换规则一致性 | DEF-532-01 收尾核查] 非幂等 replaceRegex（「正文」→
    /// 「正文文」，再应用一次会得「正文文文0」，与单次结果可区分）：批量
    /// 保存路径与单章抓取路径都在**保存前**各应用一次替换，且结果必须
    /// 一致——单章路径（`get_content_with_meta` 第 5 步，对齐原版
    /// `BookContent.analyzeContent` L169-177 全文替换 → L207-213
    /// `BookHelp.saveContent` 时序）与批量路径（`webbook_content_batch`
    /// sink 包裹，对齐原版 `BatchContentContext.applyContentReplace` →
    /// `saveContent` 时序）共用同一 [`apply_content_replace_regex`]；
    /// 读取路径不重应用书源 replaceRegex（读取净化仅涉用户替换规则），
    /// 故「保存值一致」即「读取结果一致」。本例两侧接收同一原文，直接
    /// 对比最终值。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_batch_and_single_chapter_replace_regex_single_application_parity() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        // 回环服务器：任意路径返回同一 body（单章规则 `class.content@text`
        // 提取「正文0」）
        let (port, _seen) =
            spawn_loopback_server("<html><body><div class=\"content\">正文0</div></body></html>");

        // 非幂等替换规则：正文 → 正文文（##模式## 纯替换形态，全局替换）
        let mut source = batch_regular_source(
            r#"var list = chapters;
for (var i = 0; i < list.length; i++) {
  java.cacheContent(list[i], '正文0');
}"#,
        );
        source.rule_content.as_mut().unwrap().content = Some("class.content@text".to_string());
        source.rule_content.as_mut().unwrap().replace_regex = Some("##正文##正文文".to_string());

        // 单章路径：get_content（与下载链 reader.rs `get_content_with_meta`
        // 调用同源）——提取「正文0」→ 替换一次
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client");
        let fetcher = RealBookSourceFetcher::new(client);
        let chapter_url = format!("http://127.0.0.1:{port}/ch/0");
        let single =
            block_on(fetcher.get_content(&source, &batch_web_chapter(0, &chapter_url, "第一章")))
                .expect("单章抓取应成功");
        assert_eq!(
            single, "正文文0",
            "单章路径替换应恰好应用一次（两次会是 正文文文0）: {single}"
        );

        // 批量路径：脚本传同一原文，sink 包裹在保存前替换一次
        let chapters = vec![
            batch_web_chapter(0, &chapter_url, "第一章"),
            batch_web_chapter(1, &chapter_url, "第二章"),
        ];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(),
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert!(missing.is_empty(), "{missing:?}");
        let saved = log.lock().unwrap();
        assert_eq!(saved.len(), 2, "两章都应经批量保存: {saved:?}");
        for (index, content) in saved.iter() {
            assert_eq!(
                content, &single,
                "批量保存章 {index} 的替换结果应与单章抓取一致（各恰好应用一次）: {content}"
            );
            assert_eq!(content, "正文文0");
        }
    }

    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_base_url_falls_back_to_source_url() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        // book.tocUrl 空白 → baseUrl 回落书源地址（对齐上游
        // setBaseUrl(tocUrl.ifBlank { bookSourceUrl })）
        let source = batch_regular_source("java.cacheContent(chapters[0], baseUrl);");
        let chapters = vec![batch_web_chapter(
            0,
            "https://batch-regular.example.com/c0",
            "第一章",
        )];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(), // toc_url 空
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert!(missing.is_empty(), "{missing:?}");
        let saved = log.lock().unwrap();
        assert_eq!(
            *saved,
            vec![(0, "https://batch-regular.example.com".to_string())]
        );
    }

    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_js_error_propagates_keeps_progress() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        // 保存第 1 章后抛异常 → Err 上抛（调用方整批回退单章、保留已保存
        // 进度——对齐上游 runBatch catch 语义）
        let source = batch_regular_source(
            "java.cacheContent(chapters[0], '第一章');\nthrow new Error('批量失败');",
        );
        let chapters = vec![
            batch_web_chapter(0, "https://book.example.com/c0", "第一章"),
            batch_web_chapter(1, "https://book.example.com/c1", "第二章"),
        ];
        let log = batch_recording_log();
        let err = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(),
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap_err();
        assert!(err.to_string().contains("批量正文规则执行失败"), "{}", err);
        // 异常前已保存的进度保留在 sink（未保存章由调用方回退单章抓取）
        let saved = log.lock().unwrap();
        assert_eq!(*saved, vec![(0, "第一章".to_string())]);
    }

    /// [审查 B4] 批量求值预算公式：每章 30s、上限 600s（**单次求值**口径，
    /// 非整批总时长）；两类书源（规则源独立批量引擎 / JS 源批量专用引擎）
    /// 同用本预算
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_batch_eval_timeout_formula() {
        assert_eq!(batch_eval_timeout(1).as_secs(), 30);
        assert_eq!(batch_eval_timeout(2).as_secs(), 60);
        assert_eq!(batch_eval_timeout(19).as_secs(), 570);
        assert_eq!(batch_eval_timeout(20).as_secs(), 600);
        assert_eq!(batch_eval_timeout(50).as_secs(), 600);
        assert_eq!(batch_eval_timeout(1000).as_secs(), 600);
    }

    /// [审查 B3] 替换规则基地址 = **章节地址的绝对形式**（对齐上游
    /// `BatchContentContext.applyContentReplace` 的
    /// `setBaseUrl(chapter.getAbsoluteURL())`），与单章路径（以章节地址为基）
    /// 一致：依赖基地址的替换规则（`<js>` 读 baseUrl）批量与单章得到相同
    /// 结果。相对章节地址按书籍级基地址绝对化（对齐 getAbsoluteURL 口径）；
    /// 旧实现误用书籍级地址（目录/书源 URL）作基地址
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_replace_regex_base_is_chapter_url() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        let mut source = batch_regular_source(
            r#"var list = chapters;
for (var i = 0; i < list.length; i++) {
  java.cacheContent(list[i], 'X');
}"#,
        );
        // 依赖基地址的替换规则：<js> 读 baseUrl（parser 注入 analyzer 基地址）
        let rule = "<js>'B=' + baseUrl</js>";
        source.rule_content.as_mut().unwrap().replace_regex = Some(rule.to_string());
        // 书籍级地址（目录地址）——与章节地址不同，用于区分新旧实现
        let book = Book {
            toc_url: "https://book.example.com/toc".to_string(),
            ..Default::default()
        };
        // ch0 绝对地址（目录解析后的常态形态）：批量应与单章路径一致
        // （单章以 chapter.url 为基）；ch1 相对地址：按书籍级基地址绝对化
        let chapters = vec![
            batch_web_chapter(0, "https://book.example.com/c0", "第一章"),
            batch_web_chapter(1, "/c1", "第二章"),
        ];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &book,
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert!(missing.is_empty(), "{missing:?}");

        // 期望值 = 以单章路径调用形态（章节地址为基地址）直接调用
        // apply_content_replace_regex 的结果
        let expected0 = apply_content_replace_regex(
            "X".to_string(),
            rule,
            "https://book.example.com/c0",
            &source.book_source_url,
            None,
        )
        .unwrap();
        let expected1 = apply_content_replace_regex(
            "X".to_string(),
            rule,
            "https://book.example.com/c1",
            &source.book_source_url,
            None,
        )
        .unwrap();
        assert_eq!(expected0, "B=https://book.example.com/c0");
        assert_eq!(expected1, "B=https://book.example.com/c1");

        let saved = log.lock().unwrap();
        assert_eq!(
            saved[0],
            (0, expected0),
            "批量替换结果应与单章路径一致（章节地址为基地址）"
        );
        assert_eq!(
            saved[1],
            (1, expected1),
            "相对章节地址应按书籍级基地址绝对化（对齐 getAbsoluteURL）"
        );
        assert_ne!(
            saved[0].1, "B=https://book.example.com/toc",
            "旧实现误用书籍级地址（目录地址）作替换规则基地址"
        );
    }

    /// [审查 B4] JS 源批量走放宽预算专用引擎：脚本忙等 6 秒——远超共享
    /// 引擎默认预算（5s，旧实现复用共享引擎必然超时、整段回退逐章下载），
    /// 低于放宽预算（2 章 × 30s = 60s）→ 批量正常完成。专用引擎独立缓存键，
    /// 不影响共享条目（隔离性见 legado-js `source_engine` 的同主题测试）
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_webbook_content_batch_js_source_relaxed_timeout_allows_long_script() {
        let _lock = GLOBAL_STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        let mut source = BookSource {
            book_source_url: "https://batch-js-timeout.example.com".to_string(),
            book_source_name: "批量JS源-放宽预算".to_string(),
            main_js: Some(
                r#"function getContentBatch(chapters, book) {
  var list = JSON.parse(chapters);
  // 忙等 6 秒：高于共享引擎默认预算（5s）——旧实现（共享引擎）必超时；
  // 放宽预算（每章 30s × 2 章 = 60s，单次求值口径）应通过
  var t0 = Date.now();
  while (Date.now() - t0 < 6000) {}
  for (var i = 0; i < list.length; i++) {
    java.cacheContent(list[i], 'JS批量' + list[i].index);
  }
}"#
                .to_string(),
            ),
            ..Default::default()
        };
        source.rule_content = Some(ContentRule {
            max_batch_size: Some(2),
            ..Default::default()
        });
        let chapters = vec![
            batch_web_chapter(0, "https://batch-js-timeout.example.com/c0", "第一章"),
            batch_web_chapter(1, "https://batch-js-timeout.example.com/c1", "第二章"),
        ];
        let log = batch_recording_log();
        let missing = block_on(webbook_content_batch(
            test_deps(),
            &source,
            &Book::default(),
            &chapters,
            batch_sink(Arc::clone(&log)),
        ))
        .unwrap();
        assert!(missing.is_empty(), "{missing:?}");
        let saved = log.lock().unwrap();
        assert_eq!(
            *saved,
            vec![(0, "JS批量0".to_string()), (1, "JS批量1".to_string())],
            "6 秒脚本应在放宽预算（每章 30s）内完成，而非共享引擎默认预算下超时"
        );
    }
}
