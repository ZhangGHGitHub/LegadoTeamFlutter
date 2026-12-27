//! 阅读器预下载批量正文获取（API_CONTRACT §2.9 `preDownloadContentBatch`，
//! 对齐原版 `ReadBook.preDownloadBatch`，ReadBook.kt:1909-1937）
//!
//! 阅读器翻章成功后，Dart 侧计算窗口内经会话级门控（去重表 / 在途集 /
//! 失败计数 ≥3 门）的候选章索引传入本模块；本模块对齐原版批量语义：
//! - 书源不支持批量（或书籍/书源缺失）→ `supported=false`，Dart 侧回退
//!   单章预取泵（行为与接入批量前一致）；
//! - 支持 → 卷章 / 缓存内容非空章 / 不在 DB 的章入 `done`（对齐原版
//!   pending 过滤：这些章标记后排除、不计失败），其余章按
//!   `content_batch_size()` 分批，复用 [`legado_fetcher::web_book::
//!   webbook_content_batch`] 批量抓取（与缓存下载 §2.43.3 同一执行体，
//!   零重复实现），书源经 `java.cacheContent` 保存的章节直写章节缓存；
//!   可批量章不足 2 / 单批不足 2 章不执行批量（对齐原版
//!   `pending.size < 2 return` 与 `batch.size < 2 return@forEach`），
//!   相应章入 `missing` 由单章泵回退；
//! - 脚本未保存章 / 批量执行失败或 panic → `missing`，Dart 侧逐章回退
//!   单章预取泵（对齐原版 runBatch「批量下载失败,未完成章节退回单章
//!   下载」与 preDownload 单章循环兜底）；
//! - 取消：bookUrl 注册表取消令牌——同书新触发先置旧任务取消再注册新
//!   任务（对齐原版 preDownload 入口 `preDownloadTask?.cancel()`），换书 /
//!   退出阅读器经 [`cancel_reader_pre_download_content_batch`] 取消（对齐
//!   原版 `cancelPreDownloadTask()` / `releaseAndCancel`）；每批执行前与
//!   保存回调逐章检查取消（对齐缓存下载审查 B1 及时性口径），取消后终态
//!   `cancelled=true`，Dart 侧丢弃整个结果（对齐原版被取消协程不做兜底）。
//!
//! 执行模型：FFI 入口经 `run_webbook_blocking`（spawn_blocking 阻塞池
//! 线程），链路内部含 `runtime::block_on` 不可在 tokio worker 内嵌套
//! 执行——与缓存下载 worker（cache_download_api.rs 模块注释）同模型。

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard};

use legado_core::models::{Book, BookChapter, BookSource};
use legado_core::web_book::WebChapter;
use legado_core::{LegadoError, LegadoResult};
use legado_db::repository::book_chapter_repository::BookChapterRepository;
use legado_db::{BookRepository, BookSourceRepository, CacheBookRepository};
use legado_js::host_api::batch_content::{BatchChapter, BatchSaveSink};
use serde::Serialize;

use crate::db_state::with_database;

/// 预下载批量任务取消令牌注册表：bookUrl → 在途任务令牌
///
/// 对齐原版 `ReadBook.preDownloadTask` 单任务语义：同书至多一个在途批量
/// 任务，新触发替换旧任务（旧令牌置取消）。条目仅在任务执行期间存在：
/// 公开入口以 Drop 守卫在任何退出路径（含 panic 展开）自动注销，且仅
/// 注销自己的条目（令牌比对）。
static TASKS: LazyLock<Mutex<HashMap<String, Arc<AtomicBool>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

fn lock_tasks() -> MutexGuard<'static, HashMap<String, Arc<AtomicBool>>> {
    TASKS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// 批量预下载结果（序列化为 camelCase JSON；Dart `RustApi` 解析为具名
/// record，缺字段按 `supported=false` / 空列表 / `cancelled=false` 兜底）
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreDownloadBatchOutcome {
    /// 书源是否支持批量正文（false → Dart 侧回退单章路径；done/missing 均空）
    pub supported: bool,
    /// 无需进一步处理的章：批量已保存 / 卷章 / 缓存内容已有 / 不在 DB
    pub done: Vec<i32>,
    /// 需单章回退的章：可批量但脚本未保存（含批量执行失败/panic、批内
    /// 不足 2 章未执行、可批量章不足 2 章）
    pub missing: Vec<i32>,
    /// 任务是否被取消（true → Dart 侧丢弃整个结果，不写 done/missing）
    pub cancelled: bool,
}

/// 取消指定书籍的阅读器预下载批量任务（换书 / 退出阅读器调用；
/// 返回是否存在在途任务）。对齐原版 `ReadBook.cancelPreDownloadTask()`。
pub fn cancel_reader_pre_download_content_batch(book_url: &str) -> bool {
    let tasks = lock_tasks();
    if let Some(token) = tasks.get(book_url) {
        token.store(true, Ordering::SeqCst);
        return true;
    }
    false
}

/// 执行批量预下载（FFI `reader_pre_download_content_batch` 经阻塞池线程调用）
pub fn reader_pre_download_content_batch(
    book_url: &str,
    chapter_indexes: &[i32],
) -> LegadoResult<PreDownloadBatchOutcome> {
    // 对齐原版 `preDownloadTask?.cancel()` 时序：新触发先取消同书旧任务
    // 再注册新任务（旧任务 Dart await 侧收到 cancelled=true 后丢弃结果）
    let cancel = {
        let mut tasks = lock_tasks();
        if let Some(old) = tasks.get(book_url) {
            old.store(true, Ordering::SeqCst);
        }
        let token = Arc::new(AtomicBool::new(false));
        tasks.insert(book_url.to_string(), Arc::clone(&token));
        token
    };
    // Drop 守卫：任何退出路径（正常返回 / 提前返回 / panic 展开）自动注销，
    // 登记表不残留失效条目（审查意见 3：替代「run 结束后显式注销」写法）
    let _registration = TaskRegistrationGuard {
        book_url: book_url.to_string(),
        token: Arc::clone(&cancel),
    };
    run(book_url, chapter_indexes, &cancel)
}

/// 任务登记守卫：Drop 时注销本任务的登记条目——保证 panic 展开等任何
/// 退出路径都不残留失效条目
struct TaskRegistrationGuard {
    book_url: String,
    token: Arc<AtomicBool>,
}

impl Drop for TaskRegistrationGuard {
    fn drop(&mut self) {
        deregister_task(&self.book_url, &self.token);
    }
}

/// 注销：仅注销自己的条目（已被更新触发替换时不误删新任务条目，
/// 对齐原版单任务槽语义——旧任务收尾不动新任务的 job 引用）
fn deregister_task(book_url: &str, token: &Arc<AtomicBool>) {
    let mut tasks = lock_tasks();
    if tasks.get(book_url).is_some_and(|t| Arc::ptr_eq(t, token)) {
        tasks.remove(book_url);
    }
}

/// 批量预下载主体（bookUrl 注册表令牌已由调用方登记）
fn run(
    book_url: &str,
    chapter_indexes: &[i32],
    cancel: &Arc<AtomicBool>,
) -> LegadoResult<PreDownloadBatchOutcome> {
    let cancelled = cancel.load(Ordering::SeqCst);
    let outcome = |supported: bool, done: Vec<i32>, missing: Vec<i32>, cancelled: bool| {
        let mut done = done;
        let mut missing = missing;
        done.sort_unstable();
        done.dedup();
        missing.sort_unstable();
        missing.dedup();
        PreDownloadBatchOutcome {
            supported,
            done,
            missing,
            cancelled,
        }
    };
    // 1. 书源批量支持判定（书籍 → origin 书源 → `support_content_batch()`
    //    + `content_batch_size()`；书籍/书源缺失或不支持 → supported=false，
    //    Dart 侧回退单章路径——与缓存下载 `batch_info_for` 查询口径一致，
    //    查询失败按不支持处理，单章路径自行报错）
    let Some((source, book, batch_size)) = batch_support_for(book_url) else {
        return Ok(outcome(false, Vec::new(), Vec::new(), cancelled));
    };
    // 2. 章节行查询（索引去重排序保证确定性；不在 DB 的章 → done：对齐
    //    原版 pending 过滤 `getChapter` 空排除、不计失败；查询失败 → missing
    //    交单章路径报错）
    let mut wanted: Vec<i32> = chapter_indexes.to_vec();
    wanted.sort_unstable();
    wanted.dedup();
    let mut chapters: Vec<BookChapter> = Vec::with_capacity(wanted.len());
    let mut done: Vec<i32> = Vec::new();
    let mut missing: Vec<i32> = Vec::new();
    for idx in wanted {
        match with_database(|db| {
            BookChapterRepository::new(db.connection()).find_by_book_url_and_index(book_url, idx)
        }) {
            Ok(Some(ch)) => chapters.push(ch),
            Ok(None) => done.push(idx),
            Err(e) => {
                log::warn!("预下载批量：章节查询失败，该章回退单章抓取: {e}");
                missing.push(idx);
            }
        }
    }
    // 3. 缓存内容非空章与卷章不参与批量（对齐原版 pending 过滤
    //    `!hasContent` / `!isVolume`：入 done 标记后排除，不重复网络请求）
    let cached_urls: HashSet<String> = with_database(|db| {
        let repo = CacheBookRepository::new(db.connection());
        Ok(repo
            .get_by_book(book_url)?
            .into_iter()
            .filter(|c| !c.content.trim().is_empty())
            .map(|c| c.chapter_url)
            .collect())
    })
    .unwrap_or_default();
    let mut eligible: Vec<BookChapter> = Vec::new();
    for ch in chapters {
        if ch.is_volume || cached_urls.contains(&ch.url) {
            done.push(ch.index);
        } else {
            eligible.push(ch);
        }
    }
    let eligible_indexes: Vec<i32> = eligible.iter().map(|c| c.index).collect();
    // 4. 已取消 → 不再发起批量脚本（预算随批内章数放大可达分钟级）；
    //    未处理章入 missing（Dart 侧 cancelled=true 会丢弃整个结果）
    if cancel.load(Ordering::SeqCst) {
        return Ok(outcome(true, done, eligible_indexes, true));
    }
    // 5. 可批量章不足 2 不执行批量（对齐原版 `pending.size < 2 return`）：
    //    全部入 missing 由单章泵回退（等价原版单章循环行为）
    if eligible.len() < 2 {
        return Ok(outcome(true, done, eligible_indexes, false));
    }
    let deps = match crate::api::web_book::ffi_deps() {
        Ok(d) => d,
        Err(e) => {
            log::warn!("预下载批量正文依赖注入失败，章节回退单章抓取: {e}");
            return Ok(outcome(true, done, eligible_indexes, false));
        }
    };
    // 保存回调：写章节缓存（空内容返回 false 不计已保存——cache_api 空判）。
    // 回调内检查取消：取消后返回错误，批量脚本经 `java.cacheContent` 异常
    // 尽快中止（对齐缓存下载审查 B1）
    let sink_book_url = book_url.to_string();
    let cancel_owned = Arc::clone(cancel);
    let sink: BatchSaveSink = Arc::new(move |chapter: &BatchChapter, content: &str| {
        if cancel_owned.load(Ordering::SeqCst) {
            return Err(LegadoError::Internal(
                "预下载任务已取消，批量正文保存中止".to_string(),
            ));
        }
        crate::api::cache_api::save_chapter_content(
            &sink_book_url,
            chapter.index,
            &chapter.title,
            content,
            &chapter.url,
        )
    });
    // 6. 按 `content_batch_size()` 分批执行（对齐原版
    //    `pending.chunked(batchSize)`）；每批执行前检查取消，批内不足 2 章
    //    不执行（对齐原版 `batch.size < 2 return@forEach`）
    let batch_size = (batch_size as usize).max(2);
    for chunk in eligible.chunks(batch_size) {
        if cancel.load(Ordering::SeqCst) {
            break;
        }
        if chunk.len() < 2 {
            missing.extend(chunk.iter().map(|c| c.index));
            continue;
        }
        let web_chapters: Vec<WebChapter> = chunk
            .iter()
            .map(|ch| WebChapter {
                index: ch.index,
                title: ch.title.clone(),
                url: ch.url.clone(),
                is_vip: ch.is_vip,
                is_volume: ch.is_volume,
                is_pay: ch.is_pay,
                tag: ch.tag.clone(),
                // 变量注入同单章路径（book ⊕ chapter，章节同名键优先）
                variable: crate::api::web_book::merge_variables_json(
                    book.variable.as_deref(),
                    ch.variable.as_deref(),
                ),
                word_count: ch.word_count.clone(),
            })
            .collect();
        // panic 隔离：任一异常整批降级单章回退（对齐原版 runBatch catch
        // 语义「批量下载失败,未完成章节退回单章下载」，已保存进度保留）
        let deps_chunk = deps.clone();
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            crate::runtime::block_on(legado_fetcher::web_book::webbook_content_batch(
                deps_chunk,
                &source,
                &book,
                &web_chapters,
                Arc::clone(&sink),
            ))
        }));
        match result {
            Ok(Ok(not_saved)) => {
                // 脚本未保存章 → missing（单章回退）；其余 → done（已保存）
                let not_saved_set: HashSet<i32> = not_saved.iter().map(|c| c.index).collect();
                for ch in chunk {
                    if not_saved_set.contains(&ch.index) {
                        missing.push(ch.index);
                    } else {
                        done.push(ch.index);
                    }
                }
            }
            Ok(Err(e)) => {
                log::warn!("预下载批量正文抓取失败，本批章节退回单章下载: {e}");
                missing.extend(chunk.iter().map(|c| c.index));
            }
            Err(_) => {
                log::error!("预下载批量正文抓取 panic（已隔离；本批章节回退单章抓取）");
                missing.extend(chunk.iter().map(|c| c.index));
            }
        }
    }
    // 取消中断后未处理批次的章补入 missing（终态完整性；Dart 侧
    // cancelled=true 会丢弃整个结果，此处仅为返回结构自洽）
    if cancel.load(Ordering::SeqCst) {
        let settled: HashSet<i32> = done.iter().chain(missing.iter()).copied().collect();
        missing.extend(
            eligible_indexes
                .into_iter()
                .filter(|i| !settled.contains(i)),
        );
        return Ok(outcome(true, done, missing, true));
    }
    Ok(outcome(true, done, missing, false))
}

/// 书籍 → origin 书源 → 批量支持判定（对齐缓存下载 `batch_info_for` 的
/// 查询口径；预下载为翻章触发的低频调用，不做任务级缓存）
fn batch_support_for(book_url: &str) -> Option<(BookSource, Book, i32)> {
    let book = with_database(|db| BookRepository::new(db.connection()).find_by_url(book_url))
        .ok()
        .flatten()?;
    if book.origin.trim().is_empty() {
        return None;
    }
    let source =
        with_database(|db| BookSourceRepository::new(db.connection()).find_by_url(&book.origin))
            .ok()
            .flatten()?;
    if !source.support_content_batch() {
        return None;
    }
    let batch_size = source.content_batch_size();
    if batch_size < 2 {
        return None;
    }
    Some((source, book, batch_size))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 逐章保存全部章节的批量脚本（纯 `java.cacheContent`，不发网络请求；
    /// 与缓存下载 §2.43.3 测试脚本同形态）
    const BATCH_ALL_SCRIPT: &str = "var list = chapters;\n\
for (var i = 0; i < list.length; i++) {\n\
  java.cacheContent(list[i], '批量' + list[i].index);\n\
}";

    /// 逐章保存偶数 index 的批量脚本（奇数章留给单章回退）
    const BATCH_EVEN_SCRIPT: &str = "var list = chapters;\n\
for (var i = 0; i < list.length; i++) {\n\
  if (list[i].index % 2 === 0) java.cacheContent(list[i], '批量' + list[i].index);\n\
}";

    /// 夹具清理守卫：Drop 删章节/缓存/书/书源（断言 panic 展开也清理，
    /// 避免夹具残留污染共享测试库）
    struct FixtureGuard(String, String);

    impl Drop for FixtureGuard {
        fn drop(&mut self) {
            cleanup_fixture(&self.0, &self.1);
        }
    }

    fn cleanup_fixture(book_url: &str, source_url: &str) {
        with_database(|db| {
            let conn = db.connection();
            BookChapterRepository::new(conn).delete_by_book_url(book_url)?;
            CacheBookRepository::new(conn).delete_by_book(book_url)?;
            BookRepository::new(conn).delete_by_url(book_url)
        })
        .ok();
        let _ = crate::api::source::delete_source(source_url);
        crate::api::cache_api::clear_cache().ok();
    }

    /// 夹具章节 URL（与 [`setup_fixture`] 写库形态一致，缓存播种/断言用）
    fn chapter_url(name: &str, index: i32) -> String {
        format!(
            "https://r2-predl-{name}-{}.example.com/ch/{index}",
            std::process::id()
        )
    }

    /// 写入书源 + 书籍 + 章节目录（章节 URL 不出网：批量脚本纯
    /// `java.cacheContent`，不触发正文抓取）
    ///
    /// `batch`: Some((contentBatch 脚本, maxBatchSize)) → 支持批量书源；
    /// None → 不支持批量书源。`volumes`: 标记为卷章的章节索引。
    /// 返回 (book_url, source_url, 清理守卫)。
    fn setup_fixture(
        name: &str,
        chapter_count: i32,
        batch: Option<(&str, i32)>,
        volumes: &[i32],
    ) -> (String, String, FixtureGuard) {
        let pid = std::process::id();
        let source_url = format!("https://r2-predl-{name}-{pid}.example.com/src");
        let mut rule_content = serde_json::json!({"content": "class.content@text"});
        if let Some((script, size)) = batch {
            rule_content["contentBatch"] = serde_json::json!(script);
            rule_content["maxBatchSize"] = serde_json::json!(size);
        }
        let source_json = serde_json::json!({
            "bookSourceUrl": source_url,
            "bookSourceName": format!("预下载批量夹具-{name}"),
            "ruleContent": rule_content,
        });
        crate::api::source::add_source(&source_json.to_string()).expect("书源写入");
        let book_url = format!("https://r2-predl-{name}-{pid}.example.com/book");
        crate::api::bookshelf::add_book(
            &serde_json::json!({
                "bookUrl": book_url,
                "name": format!("预下载测试书-{name}"),
                "author": "测试",
                "origin": source_url,
            })
            .to_string(),
        )
        .expect("书籍写入");
        let chapters: Vec<BookChapter> = (0..chapter_count)
            .map(|index| {
                let url = chapter_url(name, index);
                BookChapter {
                    url: url.clone(),
                    title: format!("第{index}章"),
                    base_url: url,
                    book_url: book_url.clone(),
                    index,
                    is_volume: volumes.contains(&index),
                    ..BookChapter::default()
                }
            })
            .collect();
        with_database(|db| BookChapterRepository::new(db.connection()).insert_batch(&chapters))
            .expect("章节写入");
        let guard = FixtureGuard(book_url.clone(), source_url.clone());
        (book_url, source_url, guard)
    }

    /// 书籍不存在 → supported=false（Dart 侧回退单章路径，行为与接入前一致）
    #[test]
    fn test_pre_download_unknown_book_not_supported() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        let outcome = reader_pre_download_content_batch(
            &format!(
                "https://r2-predl-nope-{}.example.com/book",
                std::process::id()
            ),
            &[0, 1],
        )
        .expect("不存在书籍应返回不支持而非报错");
        assert!(!outcome.supported);
        assert!(outcome.done.is_empty() && outcome.missing.is_empty());
        assert!(!outcome.cancelled);
    }

    /// 非批量书源（未配置 contentBatch/maxBatchSize）→ supported=false
    #[test]
    fn test_pre_download_non_batch_source_not_supported() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        crate::api::cache_api::clear_cache().unwrap();
        let (book_url, _source_url, _guard) = setup_fixture("nonbatch", 3, None, &[]);
        let outcome = reader_pre_download_content_batch(&book_url, &[0, 1, 2])
            .expect("非批量书源应返回 supported=false");
        assert!(
            !outcome.supported,
            "未配置批量规则的书源应判不支持（单章路径行为不变）"
        );
        assert!(outcome.done.is_empty() && outcome.missing.is_empty());
    }

    /// 卷章 / 缓存内容已有章 / 不在 DB 的章 → done（对齐原版 pending 过滤
    /// `!hasContent`/`!isVolume`/getChapter 空排除），可批量章为 0 → 不执行
    /// 批量、零网络
    #[test]
    fn test_pre_download_volume_cached_absent_goes_done() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        crate::api::cache_api::clear_cache().unwrap();
        let (book_url, _source_url, _guard) =
            setup_fixture("done-routing", 2, Some((BATCH_ALL_SCRIPT, 2)), &[0]);
        // 章 1 预置缓存内容（hasContent → 不参与批量）
        crate::api::cache_api::save_chapter_content(
            &book_url,
            1,
            "第1章",
            "已缓存内容",
            &chapter_url("done-routing", 1),
        )
        .expect("缓存播种应成功");
        // 请求 [0,1,2]：0=卷章、1=已缓存、2=不在 DB
        let outcome =
            reader_pre_download_content_batch(&book_url, &[0, 1, 2]).expect("批量书源调用应成功");
        assert!(outcome.supported);
        assert_eq!(
            outcome.done,
            vec![0, 1, 2],
            "卷章/已缓存/不在 DB 的章应入 done（不再重抓）"
        );
        assert!(outcome.missing.is_empty());
        assert!(!outcome.cancelled);
    }

    /// 可批量章不足 2 → 不执行批量，入 missing 由单章泵回退（对齐原版
    /// `pending.size < 2 return`）
    #[test]
    fn test_pre_download_single_eligible_goes_missing() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        crate::api::cache_api::clear_cache().unwrap();
        let (book_url, _source_url, _guard) =
            setup_fixture("single-eligible", 2, Some((BATCH_EVEN_SCRIPT, 2)), &[0]);
        // 请求 [0,1]：0=卷章（done）、1=唯一可批量章（<2 → missing）
        let outcome =
            reader_pre_download_content_batch(&book_url, &[0, 1]).expect("批量书源调用应成功");
        assert!(outcome.supported);
        assert_eq!(outcome.done, vec![0]);
        assert_eq!(
            outcome.missing,
            vec![1],
            "可批量章不足 2 应入 missing 交单章泵（等价原版单章循环）"
        );
    }

    /// 端到端：范围批量获取 + 缓存写入（quickjs）——5 章、批量 2 → 段
    /// [0,1],[2,3],[4]：前两段脚本保存 → done 且缓存内容逐章 index 对应；
    /// 末段不足 2 章不执行 → missing（对齐原版 `batch.size < 2 return@forEach`）
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_pre_download_batch_fetch_saves_cache() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        crate::api::cache_api::clear_cache().unwrap();
        let (book_url, _source_url, _guard) =
            setup_fixture("batch-e2e", 5, Some((BATCH_ALL_SCRIPT, 2)), &[]);
        let outcome = reader_pre_download_content_batch(&book_url, &[0, 1, 2, 3, 4])
            .expect("批量书源调用应成功");
        assert!(outcome.supported);
        assert_eq!(
            outcome.done,
            vec![0, 1, 2, 3],
            "前两段应批量保存入 done: {outcome:?}"
        );
        assert_eq!(outcome.missing, vec![4], "末段不足 2 章不执行批量");
        assert!(!outcome.cancelled);
        for index in 0..4 {
            let cached = crate::api::cache_api::get_chapter_cache(&book_url, index).unwrap();
            assert_eq!(
                cached,
                format!("批量{index}"),
                "章节 {index} 缓存内容应为批量脚本产物（index 映射正确）"
            );
        }
    }

    /// 脚本只保存部分章 → 未保存章入 missing（对齐原版「批量下载失败,
    /// 未完成章节退回单章下载」；已保存进度保留）（quickjs）
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_pre_download_script_partial_save_goes_missing() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        crate::api::cache_api::clear_cache().unwrap();
        let (book_url, _source_url, _guard) =
            setup_fixture("partial-save", 4, Some((BATCH_EVEN_SCRIPT, 4)), &[]);
        let outcome = reader_pre_download_content_batch(&book_url, &[0, 1, 2, 3])
            .expect("批量书源调用应成功");
        assert!(outcome.supported);
        assert_eq!(outcome.done, vec![0, 2], "脚本保存的偶数章入 done");
        assert_eq!(
            outcome.missing,
            vec![1, 3],
            "脚本未保存章入 missing 单章回退"
        );
    }

    /// 取消注册表：无在途任务 → false；命中在途任务 → 置取消令牌并 true
    #[test]
    fn test_cancel_registry_without_task_returns_false() {
        let url = format!(
            "https://r2-predl-cancel-{}.example.com/book",
            std::process::id()
        );
        assert!(
            !cancel_reader_pre_download_content_batch(&url),
            "无在途任务的 bookUrl 取消应返回 false"
        );
        // 手动登记在途令牌 → 取消命中并置位
        let token = Arc::new(AtomicBool::new(false));
        {
            let mut tasks = lock_tasks();
            tasks.insert(url.clone(), Arc::clone(&token));
        }
        assert!(cancel_reader_pre_download_content_batch(&url));
        assert!(token.load(Ordering::SeqCst), "取消应置位在途任务令牌");
        // 清理登记
        lock_tasks().remove(&url);
    }

    /// 新触发先置同书旧任务取消令牌、再登记替换自己的条目，任务结束注销
    /// 自己的条目（对齐原版 preDownload 入口 `preDownloadTask?.cancel()`：
    /// 旧任务被取消后 Dart 侧 await 收 cancelled 丢弃；注销按令牌比对，
    /// 已被更新触发替换时不误删新任务条目）
    #[test]
    fn test_new_trigger_cancels_previous_task_entry() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        let url = format!(
            "https://r2-predl-replace-{}.example.com/book",
            std::process::id()
        );
        let old_token = Arc::new(AtomicBool::new(false));
        {
            let mut tasks = lock_tasks();
            tasks.insert(url.clone(), Arc::clone(&old_token));
        }
        // 不存在书籍 → supported=false 快速返回（不触批量执行）
        let outcome = reader_pre_download_content_batch(&url, &[0])
            .expect("不存在书籍应返回 supported=false");
        assert!(!outcome.supported);
        assert!(
            old_token.load(Ordering::SeqCst),
            "新触发应先置旧任务取消令牌"
        );
        // 条目已被新任务登记替换，且新任务结束时注销了自己的条目 → 无残留
        assert!(
            lock_tasks().get(&url).is_none(),
            "任务结束应注销自己的条目（注册表不残留）"
        );

        // 「仅注销自己的条目」：注册表持有更新任务令牌时，旧令牌注销不误删
        let newer = Arc::new(AtomicBool::new(false));
        lock_tasks().insert(url.clone(), Arc::clone(&newer));
        deregister_task(&url, &old_token);
        let still_there = {
            let tasks = lock_tasks();
            tasks.get(&url).is_some_and(|t| Arc::ptr_eq(t, &newer))
        };
        assert!(still_there, "非当前任务的令牌注销不应误删条目（误删防护）");
        deregister_task(&url, &newer);
        assert!(lock_tasks().get(&url).is_none());
    }

    /// 预取消 → cancelled=true 终态：不发起批量脚本，未处理章入 missing
    /// （Dart 侧 cancelled=true 丢弃整个结果，对齐原版被取消协程不做兜底）
    #[test]
    fn test_run_cancelled_before_batch_returns_cancelled() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        crate::api::cache_api::clear_cache().unwrap();
        let (book_url, _source_url, _guard) =
            setup_fixture("pre-cancelled", 2, Some((BATCH_ALL_SCRIPT, 2)), &[]);
        let token = Arc::new(AtomicBool::new(true)); // 预置取消
        let outcome = run(&book_url, &[0, 1], &token).expect("已取消调用应返回终态");
        assert!(outcome.supported);
        assert!(outcome.cancelled);
        assert!(outcome.done.is_empty());
        assert_eq!(
            outcome.missing,
            vec![0, 1],
            "取消后未处理章入 missing（返回结构自洽）"
        );
    }

    /// Drop 守卫语义（审查意见 3）：任务执行中发生未捕获 panic（展开）时，
    /// 守卫随展开自动注销，登记表不残留失效条目。登记/守卫构造与公开入口
    /// `reader_pre_download_content_batch` 完全一致（run 主体全程 Result、
    /// 无可注入 panic 点，以等价构造模拟展开路径）
    #[test]
    fn test_registration_guard_deregisters_on_panic() {
        let url = format!(
            "https://r2-predl-guard-{}.example.com/book",
            std::process::id()
        );
        // 与公开入口相同的登记形态：取消令牌 + 注册表条目
        let cancel = Arc::new(AtomicBool::new(false));
        lock_tasks().insert(url.clone(), Arc::clone(&cancel));
        // 静音受控 panic 输出（随即恢复 hook，避免干扰并行用例日志；
        // 用例失败判定不受 hook 影响）
        let prev_hook = std::panic::take_hook();
        std::panic::set_hook(Box::new(|_| {}));
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            // 守卫构造与公开入口一致
            let _registration = TaskRegistrationGuard {
                book_url: url.clone(),
                token: Arc::clone(&cancel),
            };
            // 模拟任务执行中发生未捕获 panic
            panic!("有意 panic：验证守卫随展开自动注销");
        }));
        std::panic::set_hook(prev_hook);
        assert!(result.is_err(), "模拟 panic 应被 catch_unwind 捕获");
        assert!(
            lock_tasks().get(&url).is_none(),
            "panic 展开后登记表应无残留条目（Drop 守卫已注销）"
        );
    }
}
