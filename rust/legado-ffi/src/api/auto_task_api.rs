//! 自动任务 FFI API
//!
//! 包装 `legado_core::auto_task` 的自动任务逻辑，通过 JSON 序列化传参，
//! 遵循项目「复杂类型 FFI 用 JSON」决策。
//!
//! 对应 Kotlin 原版 `AutoTask` / `AutoTaskRunner` / `AutoTaskSchedulePolicy`。

use std::collections::HashSet;
use std::path::Path;

use legado_core::auto_task::{
    build_book_update_task as core_build_book_update_task, cache_chapters_with_retry,
    can_refresh_book_toc as core_can_refresh_book_toc, count_new_chapters,
    find_book_update_task as core_find_book_update_task, new_content_chapters,
    normalize_script as core_normalize_script, update_cron_batch as core_update_cron_batch,
    AutoTaskExporter, AutoTaskRule, AutoTaskRunner, AutoTaskSchedulePolicy, ChapterSnapshot,
    TaskAction, TaskActionExecutor, TaskProtocol, CACHE_RETRY_DELAY_MS,
};
use legado_core::models::{AutoTaskRule as AutoTaskRuleModel, Book, BookChapter, BookSource};
use legado_core::LegadoResult;

use crate::db_state::with_database;
use legado_db::repository::Repository;
use legado_db::{AutoTaskRepository, BookChapterRepository, BookRepository, BookSourceRepository};

/// 构建书籍更新定时任务（对应 Kotlin `AutoTask.buildBookUpdateTask`）
///
/// 返回构建好的 `AutoTaskRule`。
pub fn build_book_update_task(
    book_url: &str,
    book_name: &str,
    book_author: &str,
    name: &str,
) -> AutoTaskRule {
    core_build_book_update_task(book_url, book_name, book_author, name)
}

/// 批量更新 cron 表达式（对应 Kotlin `AutoTask.updateCron`）
///
/// - `rules_json`: 现有规则数组（AutoTaskRule JSON 数组）
/// - `ids_json`: 待更新的任务 ID 数组（JSON 字符串数组）
/// - `cron`: 新的 cron 表达式
///
/// 返回更新后的完整规则数组。
pub fn update_cron_batch(
    rules_json: &str,
    ids_json: &str,
    cron: &str,
) -> LegadoResult<Vec<AutoTaskRule>> {
    let mut rules: Vec<AutoTaskRule> = serde_json::from_str(rules_json)?;
    let ids: Vec<String> = serde_json::from_str(ids_json)?;
    core_update_cron_batch(&mut rules, &ids, cron);
    Ok(rules)
}

/// 准备导入任务，合并本地运行时状态（对应 Kotlin `prepareImportedAutoTasks`）
///
/// - `local_tasks_json`: 本地任务数组（AutoTaskRule JSON 数组）
/// - `imported_json`: 导入数据（JSON 数组或单个对象）
///
/// 返回合并后的任务 JSON 数组。
pub fn prepare_imported_tasks(
    local_tasks_json: &str,
    imported_json: &str,
) -> LegadoResult<Vec<serde_json::Value>> {
    let local_tasks: Vec<AutoTaskRule> = serde_json::from_str(local_tasks_json)?;
    let imported =
        AutoTaskExporter::import_json(imported_json).map_err(legado_core::LegadoError::Parser)?;
    Ok(AutoTaskExporter::prepare_imported_tasks(
        &local_tasks,
        imported,
    ))
}

/// 执行任务协议（对应 Kotlin `AutoTaskRunner.execute`）
///
/// - `protocol_json`: TaskProtocol JSON
/// - `task_id`: 可选任务 ID
///
/// 返回任务执行结果 `TaskResult`。
///
/// [R53-A] 四类内置动作由 [`FfiTaskExecutor`] 接入既有 FFI 链路真实执行
/// （刷新目录 / 缓存新增章节 / 更新书源 / 备份）；`Custom` 仍走 QuickJS 求值。
pub fn execute_task(
    protocol_json: &str,
    task_id: Option<&str>,
) -> LegadoResult<legado_core::auto_task::TaskResult> {
    let protocol =
        TaskProtocol::from_json(protocol_json).map_err(legado_core::LegadoError::Parser)?;
    // [体检 §二.5 | P3-6] Custom JS 真实执行:对齐原版 AutoTaskRunner
    // （AutoTask.buildSource(task) → source.evalJS(script))——经 QuickJS 引擎
    // 求值并返回真实结果/错误,不再"验证脚本非空即视为成功"。
    if matches!(protocol.action, TaskAction::Custom(_)) {
        let js = match &protocol.action {
            TaskAction::Custom(js) => js.clone(),
            _ => unreachable!(),
        };
        let started = std::time::Instant::now();
        let (success, message) = match crate::js_executor::execute_auto_task_js(&js) {
            Ok(v) => (true, v),
            Err(e) => (false, e),
        };
        let duration_ms = started.elapsed().as_millis() as u64;
        let details = Some(format!(
            "[{}] Elapsed: {}ms
- {}",
            if success { "OK" } else { "FAIL" },
            duration_ms,
            message
        ));
        return Ok(legado_core::auto_task::TaskResult {
            task_id: task_id.map(|s| s.to_string()).unwrap_or_default(),
            success,
            message,
            duration_ms,
            details,
        });
    }
    let executor = FfiTaskExecutor;
    Ok(match task_id {
        Some(id) => AutoTaskRunner::execute_with_id_and_executor(&protocol, id, &executor),
        None => AutoTaskRunner::execute_with_executor(&protocol, &executor),
    })
}

/// 内置动作的 FFI 宿主执行器（R53-A）
///
/// 核心层无数据库/网络/备份依赖；此处把四类内置动作接到既有 FFI 执行链：
/// - `RefreshToc` → `reader::refresh_toc`（书源目录抓取 + 目录落库）
/// - `CacheChapters` → `reader::refresh_toc` 检测新增章 + `cache_chapters_with_retry`
///   逐章 `reader::get_chapter_content_full`（抓取并写缓存）
/// - `UpdateSources` → `source_check_api::check_source_with_write_back`（书源校验
///   并写回失效分组/错误注释/响应时间；无 `sourceUrl` 时校验全部书源）
/// - `Backup` → `backup_api::backup_create_with_password`（写 JSON 备份文件）
struct FfiTaskExecutor;

impl TaskActionExecutor for FfiTaskExecutor {
    fn refresh_toc(&self, protocol: &TaskProtocol) -> Result<String, String> {
        execute_refresh_toc(protocol)
    }

    fn cache_chapters(&self, protocol: &TaskProtocol) -> Result<String, String> {
        execute_cache_chapters(protocol)
    }

    fn update_sources(&self, protocol: &TaskProtocol) -> Result<String, String> {
        execute_update_sources(protocol)
    }

    fn backup(&self, protocol: &TaskProtocol) -> Result<String, String> {
        execute_backup(protocol)
    }
}

fn required_param<'a>(protocol: &'a TaskProtocol, key: &str) -> &'a str {
    protocol
        .params
        .get(key)
        .map(|value| value.trim())
        .unwrap_or("")
}

fn optional_param<'a>(protocol: &'a TaskProtocol, key: &str) -> Option<&'a str> {
    protocol
        .params
        .get(key)
        .map(|value| value.trim())
        .filter(|value| !value.is_empty())
}

fn parse_bool_param(raw: &str) -> bool {
    matches!(
        raw.trim().to_ascii_lowercase().as_str(),
        "true" | "1" | "yes"
    )
}

fn book_display_name(book: &Book, book_url: &str) -> String {
    let name = book.name.trim();
    if name.is_empty() {
        book_url.to_string()
    } else {
        name.to_string()
    }
}

fn source_display_name(source: &BookSource) -> &str {
    let name = source.book_source_name.trim();
    if name.is_empty() {
        source.book_source_url.trim()
    } else {
        name
    }
}

fn chapter_snapshots(chapters: &[BookChapter]) -> Vec<ChapterSnapshot> {
    chapters
        .iter()
        .map(|chapter| ChapterSnapshot {
            url: chapter.url.clone(),
            title: chapter.title.clone(),
            is_volume: chapter.is_volume,
        })
        .collect()
}

/// RefreshToc：刷新书籍目录（`bookUrl` 必填，可选 `respectCanUpdate`）
fn execute_refresh_toc(protocol: &TaskProtocol) -> Result<String, String> {
    let book_url = required_param(protocol, "bookUrl");
    if book_url.is_empty() {
        return Err("刷新目录缺少 bookUrl 参数".to_string());
    }
    if crate::api::reader::is_local_book(book_url) {
        return Err(format!(
            "刷新目录失败：本地书籍不支持在线刷新目录: {book_url}"
        ));
    }
    let (book, before) = with_database(|db| {
        let conn = db.connection();
        let book = BookRepository::new(conn).find_by_url(book_url)?;
        let chapters = BookChapterRepository::new(conn).find_by_book_url(book_url)?;
        Ok::<_, legado_core::LegadoError>((book, chapters))
    })
    .map_err(|e| format!("刷新目录失败：读取书籍信息失败：{e}"))?;
    let book = book.ok_or_else(|| format!("刷新目录失败：书籍不存在: {book_url}"))?;
    if let Some(raw) = optional_param(protocol, "respectCanUpdate") {
        if parse_bool_param(raw) && !book.can_update {
            return Ok(format!(
                "刷新目录跳过：{} 已关闭目录更新",
                book_display_name(&book, book_url)
            ));
        }
    }
    let source_url = book.origin.trim();
    if source_url.is_empty() {
        return Err(format!("刷新目录失败：书籍未配置书源: {book_url}"));
    }
    let before_snapshots = chapter_snapshots(&before);
    let response = crate::api::reader::refresh_toc(book_url, source_url)
        .map_err(|e| format!("刷新目录失败：{e}"))?;
    let after_snapshots = chapter_snapshots(&response.chapters);
    let new_count = count_new_chapters(&before_snapshots, &after_snapshots);
    Ok(format!(
        "刷新目录完成：{}: 共 {} 章（新增 {} 章）",
        book_display_name(&book, book_url),
        response.total,
        new_count
    ))
}

/// CacheChapters：刷新目录检测新增章节并逐章缓存（`bookUrl` 必填）
///
/// 语义对齐 Kotlin `AutoTaskProtocol.handleRefreshToc` 的 cache 子配置：
/// 先刷新目录（检查最新章节），再按刷新前后目录差集取「新增非卷章节」，
/// 逐章最多重试 3 次调用 `get_chapter_content_full`（抓取并写入缓存）。
/// 无新增章节时成功返回（0 缓存）；任一新增章最终失败则整任务失败。
fn execute_cache_chapters(protocol: &TaskProtocol) -> Result<String, String> {
    let book_url = required_param(protocol, "bookUrl");
    if book_url.is_empty() {
        return Err("缓存新增章节缺少 bookUrl 参数".to_string());
    }
    if crate::api::reader::is_local_book(book_url) {
        return Err(format!(
            "缓存新增章节失败：本地书籍无需缓存正文: {book_url}"
        ));
    }
    let (book, before) = with_database(|db| {
        let conn = db.connection();
        let book = BookRepository::new(conn).find_by_url(book_url)?;
        let chapters = BookChapterRepository::new(conn).find_by_book_url(book_url)?;
        Ok::<_, legado_core::LegadoError>((book, chapters))
    })
    .map_err(|e| format!("缓存新增章节失败：读取书籍信息失败：{e}"))?;
    let book = book.ok_or_else(|| format!("缓存新增章节失败：书籍不存在: {book_url}"))?;
    let source_url = book.origin.trim();
    if source_url.is_empty() {
        return Err(format!("缓存新增章节失败：书籍未配置书源: {book_url}"));
    }
    let display = book_display_name(&book, book_url);
    let before_snapshots = chapter_snapshots(&before);
    let response = crate::api::reader::refresh_toc(book_url, source_url)
        .map_err(|e| format!("缓存新增章节失败：刷新目录失败：{e}"))?;
    let after = response.chapters;
    let after_snapshots = chapter_snapshots(&after);
    let fresh = new_content_chapters(&before_snapshots, &after_snapshots);
    if fresh.is_empty() {
        return Ok(format!(
            "缓存新增章节完成：{display}: 无新增章节（共 {} 章）",
            after.len()
        ));
    }
    let fresh_urls: HashSet<&str> = fresh.iter().map(|chapter| chapter.url.as_str()).collect();
    let targets: Vec<&BookChapter> = after
        .iter()
        .filter(|chapter| !chapter.is_volume && fresh_urls.contains(chapter.url.as_str()))
        .collect();
    if targets.is_empty() {
        return Ok(format!("缓存新增章节完成：{display}: 无新增章节"));
    }
    let cached = cache_chapters_with_retry(
        &targets,
        CACHE_RETRY_DELAY_MS,
        |chapter| {
            crate::api::reader::get_chapter_content_full(book_url, chapter.index)
                .map(|_| ())
                .map_err(|e| e.to_string())
        },
        |chapter, error| {
            log::warn!(
                "自动任务缓存新增章节失败 {book_url} - {}: {error}",
                chapter.title
            );
        },
    )
    .map_err(|e| format!("缓存新增章节失败：{display}: {e}"))?;
    Ok(format!("缓存新增章节完成：{display}: 新增缓存 {cached} 章"))
}

/// UpdateSources：书源校验更新（可选 `sourceUrl`；缺省校验全部书源）
fn execute_update_sources(protocol: &TaskProtocol) -> Result<String, String> {
    if let Some(source_url) = optional_param(protocol, "sourceUrl") {
        let source =
            with_database(|db| BookSourceRepository::new(db.connection()).find_by_url(source_url))
                .map_err(|e| format!("更新书源失败：读取书源失败：{e}"))?
                .ok_or_else(|| format!("更新书源失败：书源不存在: {source_url}"))?;
        let (result, failure) = crate::api::source_check_api::check_source_with_write_back(&source)
            .map_err(|e| format!("更新书源失败：{}: {e}", source_display_name(&source)))?;
        return match failure {
            None => Ok(format!(
                "更新书源完成：{} 校验通过（{}ms）",
                source_display_name(&source),
                result.total_time_ms
            )),
            Some(reason) => Err(format!(
                "更新书源失败：{}: {reason}",
                source_display_name(&source)
            )),
        };
    }
    let sources = crate::api::source::list_sources()
        .map_err(|e| format!("更新书源失败：读取书源列表失败：{e}"))?;
    update_sources_all(&sources)
}

/// 校验全部书源并汇总成功/失败（供无 `sourceUrl` 的 UpdateSources 使用）
fn update_sources_all(sources: &[BookSource]) -> Result<String, String> {
    if sources.is_empty() {
        return Err("更新书源失败：没有可更新的书源".to_string());
    }
    let total = sources.len();
    let mut passed = 0usize;
    let mut failures: Vec<String> = Vec::new();
    for source in sources {
        match crate::api::source_check_api::check_source_with_write_back(source) {
            Ok((_result, None)) => passed += 1,
            Ok((_result, Some(reason))) => {
                failures.push(format!("{}: {reason}", source_display_name(source)));
            }
            Err(error) => {
                failures.push(format!("{}: {error}", source_display_name(source)));
            }
        }
    }
    if failures.is_empty() {
        return Ok(format!("更新书源完成：共校验 {total} 个书源，全部通过"));
    }
    let failure_count = failures.len();
    let shown: Vec<&str> = failures.iter().take(3).map(String::as_str).collect();
    let more = if failure_count > shown.len() {
        " 等"
    } else {
        ""
    };
    Err(format!(
        "更新书源失败：共校验 {total} 个书源，{passed} 个通过，{failure_count} 个失败（{}{more}）",
        shown.join("；")
    ))
}

/// Backup：写备份文件（可选 `path`；缺省 `<Documents>/backup/legado_backup_<ms>.json`）
///
/// 默认目录口径与 Dart `AutoBackupScheduler` 未配置备份路径时一致：数据库
/// 所在目录（移动端为应用 Documents）下的 `backup/`。成功说明始终包含实际
/// 写入的完整路径，不静默写到用户不知情的位置。
fn execute_backup(protocol: &TaskProtocol) -> Result<String, String> {
    let path = match optional_param(protocol, "path") {
        Some(requested) => {
            let requested_path = Path::new(requested);
            if requested_path.is_dir() {
                requested_path
                    .join(default_backup_file_name())
                    .to_string_lossy()
                    .into_owned()
            } else {
                requested.to_string()
            }
        }
        None => default_backup_path()?,
    };
    let written = crate::api::backup_api::backup_create_with_password(&path, None)
        .map_err(|e| format!("备份失败：{e}"))?;
    Ok(format!("备份完成：{written}"))
}

fn default_backup_file_name() -> String {
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis();
    format!("legado_backup_{now_ms}.json")
}

fn default_backup_path() -> Result<String, String> {
    let root = crate::db_state::documents_root().ok_or_else(|| {
        "备份失败：无法确定默认备份目录（数据库路径未记录），请通过 path 参数指定备份文件路径"
            .to_string()
    })?;
    Ok(root
        .join("backup")
        .join(default_backup_file_name())
        .to_string_lossy()
        .into_owned())
}

/// 规范化脚本（去除 @js: 前缀或 <js></js> 包裹）
pub fn normalize_script(script: &str) -> String {
    core_normalize_script(script)
}

/// 判断书籍是否允许刷新目录（对应 Kotlin `canRefreshBookToc`）
pub fn can_refresh_book_toc(can_update: bool, respect_can_update: bool) -> bool {
    core_can_refresh_book_toc(can_update, respect_can_update)
}

/// 查找书籍更新任务（对应 Kotlin `AutoTask.findBookUpdateTask`）
///
/// 优先按 ID 精确匹配，其次按书名 + 作者匹配。未找到返回 None。
pub fn find_book_update_task(
    tasks_json: &str,
    book_url: &str,
    book_name: &str,
    book_author: &str,
) -> LegadoResult<Option<AutoTaskRule>> {
    let tasks: Vec<AutoTaskRule> = serde_json::from_str(tasks_json)?;
    Ok(core_find_book_update_task(&tasks, book_url, book_name, book_author).cloned())
}

/// 解析 cron 表达式，计算下次执行时间（Unix 毫秒）
///
/// 无法解析时返回 -1。
pub fn next_due_at(cron: &str, from_ms: i64) -> i64 {
    AutoTaskSchedulePolicy::next_due_at(cron, from_ms).unwrap_or(-1)
}

// ─── 数据库 CRUD（通过 with_database 访问 auto_task_rules 表）───────────

/// 列出所有自动任务规则（按 customOrder 排序）
pub fn list_rules_db() -> LegadoResult<Vec<AutoTaskRuleModel>> {
    with_database(|db| {
        let repo = AutoTaskRepository::new(db.connection());
        repo.find_all()
    })
}

/// 创建自动任务规则（INSERT OR REPLACE，返回任务 ID）
pub fn create_rule_db(rule: &AutoTaskRuleModel) -> LegadoResult<String> {
    with_database(|db| {
        let repo = AutoTaskRepository::new(db.connection());
        repo.insert(rule)?;
        Ok(rule.id.clone())
    })
}

/// 更新自动任务规则（按 ID 更新）
pub fn update_rule_db(rule: &AutoTaskRuleModel) -> LegadoResult<()> {
    with_database(|db| {
        let repo = AutoTaskRepository::new(db.connection());
        repo.update(rule)
    })
}

/// 删除自动任务规则（按 ID 删除）
pub fn delete_rule_db(id: &str) -> LegadoResult<()> {
    with_database(|db| {
        let repo = AutoTaskRepository::new(db.connection());
        repo.delete(id)
    })
}

/// 根据 ID 查询自动任务规则
pub fn find_rule_by_id_db(id: &str) -> LegadoResult<Option<AutoTaskRuleModel>> {
    with_database(|db| {
        let repo = AutoTaskRepository::new(db.connection());
        repo.find_by_id(id)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    use std::collections::HashMap;
    use std::io::{Read, Write};
    use std::net::TcpListener;

    use legado_core::models::rule::{BookInfoRule, ContentRule, SearchRule, TocRule};
    use legado_core::LegadoError;
    use legado_db::CacheBookRepository;

    /// 轻量回环 HTTP 路由服务（按请求路径返回 `(Content-Type, body)`）
    fn spawn_task_routes(routes: Vec<(&'static str, &'static str, &'static str)>) -> u16 {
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
                let head = String::from_utf8_lossy(&head);
                let path = head
                    .split_whitespace()
                    .nth(1)
                    .unwrap_or("/")
                    .split('?')
                    .next()
                    .unwrap_or("/");
                let (status, content_type, body) = routes
                    .iter()
                    .find(|(route, _, _)| *route == path)
                    .map(|(_, content_type, body)| (200u16, *content_type, *body))
                    .unwrap_or((404, "text/plain", "not found"));
                let header = format!(
                    "HTTP/1.1 {status} {}\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    if status == 200 { "OK" } else { "Not Found" },
                    body.len()
                );
                let _ = stream.write_all(header.as_bytes());
                let _ = stream.write_all(body.as_bytes());
                let _ = stream.flush();
            }
        });
        port
    }

    fn json_toc_rule() -> TocRule {
        TocRule {
            chapter_list: Some("$.rows".to_string()),
            chapter_name: Some("$.name".to_string()),
            chapter_url: Some("$.url".to_string()),
            ..TocRule::default()
        }
    }

    fn html_content_rule() -> ContentRule {
        ContentRule {
            content: Some("class.content@text".to_string()),
            ..ContentRule::default()
        }
    }

    fn insert_auto_task_book(book_url: &str, source_url: &str, name: &str, toc_url: &str) {
        with_database(|db| {
            BookRepository::new(db.connection()).insert(&Book {
                book_url: book_url.to_string(),
                origin: source_url.to_string(),
                origin_name: "自动任务测试源".to_string(),
                name: name.to_string(),
                toc_url: toc_url.to_string(),
                ..Book::default()
            })
        })
        .expect("写入书籍 fixture 失败");
    }

    fn insert_auto_task_chapter(book_url: &str, index: i32, title: &str, url: &str) {
        with_database(|db| {
            BookChapterRepository::new(db.connection()).insert(&BookChapter {
                book_url: book_url.to_string(),
                index,
                title: title.to_string(),
                url: url.to_string(),
                base_url: url.to_string(),
                ..BookChapter::default()
            })
        })
        .expect("写入章节 fixture 失败");
    }

    fn insert_auto_task_source(
        source_url: &str,
        name: &str,
        rule_toc: Option<TocRule>,
        rule_content: Option<ContentRule>,
    ) {
        with_database(|db| {
            BookSourceRepository::new(db.connection()).insert(&BookSource {
                book_source_url: source_url.to_string(),
                book_source_name: name.to_string(),
                rule_toc,
                rule_content,
                ..BookSource::default()
            })
        })
        .expect("写入书源 fixture 失败");
    }

    /// 清理 fixture：章节/缓存/书籍/书源同一事务删除
    fn cleanup_book_fixture(book_url: &str, source_url: &str) {
        let _ = with_database(|db| -> LegadoResult<()> {
            let conn = db.connection();
            let tx = conn
                .unchecked_transaction()
                .map_err(|e| LegadoError::Database(format!("开启清理事务失败: {e}")))?;
            BookChapterRepository::new(conn).delete_by_book_url(book_url)?;
            CacheBookRepository::new(conn).delete_by_book(book_url)?;
            BookRepository::new(conn).delete_by_url(book_url)?;
            BookSourceRepository::new(conn).delete(source_url)?;
            tx.commit()
                .map_err(|e| LegadoError::Database(format!("提交清理事务失败: {e}")))?;
            Ok(())
        });
    }

    /// 构造校验可通过的规则书源（指向回环 mock 站点的搜索/详情/目录/正文链）
    fn passing_update_source(source_url: &str, port: u16, name: &str) -> BookSource {
        BookSource {
            book_source_url: source_url.to_string(),
            book_source_name: name.to_string(),
            search_url: Some(format!("http://127.0.0.1:{port}/search?q={{{{key}}}}")),
            rule_search: Some(SearchRule {
                book_list: Some("class.result".to_string()),
                name: Some("class.name@text".to_string()),
                author: Some("class.author@text".to_string()),
                book_url: Some("class.book@href".to_string()),
                ..SearchRule::default()
            }),
            rule_book_info: Some(BookInfoRule {
                name: Some("class.name@text".to_string()),
                toc_url: Some("class.toc@href".to_string()),
                ..BookInfoRule::default()
            }),
            rule_toc: Some(TocRule {
                chapter_list: Some("class.chapter".to_string()),
                chapter_name: Some("tag.a@text".to_string()),
                chapter_url: Some("tag.a@href".to_string()),
                ..TocRule::default()
            }),
            rule_content: Some(html_content_rule()),
            ..BookSource::default()
        }
    }

    fn spawn_update_source_server() -> u16 {
        spawn_task_routes(vec![
            (
                "/search",
                "text/html; charset=utf-8",
                r#"<html><body><div class="result"><span class="name">测试书</span><span class="author">测试作者</span><a class="book" href="/book/1">详情</a></div></body></html>"#,
            ),
            (
                "/book/1",
                "text/html; charset=utf-8",
                r#"<html><body><span class="name">测试书</span><a class="toc" href="/toc">目录</a></body></html>"#,
            ),
            (
                "/toc",
                "text/html; charset=utf-8",
                r#"<html><body><div class="chapter"><a href="/c/1">第一章</a></div></body></html>"#,
            ),
            (
                "/c/1",
                "text/html; charset=utf-8",
                r#"<html><body><div class="content">正文内容</div></body></html>"#,
            ),
        ])
    }

    /// 默认备份路径测试：临时覆盖全局 DB 路径（Drop 时恢复）
    struct DbPathGuard(Option<String>);

    impl DbPathGuard {
        fn set(path: &str) -> Self {
            let previous = crate::db_state::current_db_path();
            crate::db_state::record_db_path(path);
            Self(previous)
        }
    }

    impl Drop for DbPathGuard {
        fn drop(&mut self) {
            crate::db_state::record_db_path(self.0.as_deref().unwrap_or(""));
        }
    }

    #[test]
    fn test_build_book_update_task() {
        let task = build_book_update_task("http://book/1", "测试", "作者", "更新测试");
        assert!(task.id.starts_with("book_update:"));
        assert_eq!(task.name, "更新测试");
    }

    #[test]
    fn test_update_cron_batch() {
        let task = build_book_update_task("http://book/1", "测试", "作者", "更新");
        let rules_json = serde_json::to_string(&vec![task.clone()]).unwrap();
        let ids_json = serde_json::to_string(&vec![task.id.clone()]).unwrap();
        let updated = update_cron_batch(&rules_json, &ids_json, "0 */6 * * *").unwrap();
        assert_eq!(updated.len(), 1);
        assert_eq!(updated[0].cron, Some("0 */6 * * *".to_string()));
    }

    #[test]
    fn test_prepare_imported_tasks() {
        let local = vec![build_book_update_task(
            "http://book/1",
            "测试",
            "作者",
            "更新",
        )];
        let local_json = serde_json::to_string(&local).unwrap();
        let imported = r#"[{"id":"new1","name":"新任务","script":"x"}]"#;
        let merged = prepare_imported_tasks(&local_json, imported).unwrap();
        assert_eq!(merged.len(), 1);
        assert_eq!(merged[0]["id"], "new1");
    }

    /// P1-3 回归：Dart 传入的 locals 是 camelCase（AutoTaskRule 模型序列化），
    /// 必须保留 customOrder / lastRunAt 等运行时状态，不能被清零后 REPLACE 覆盖。
    #[test]
    fn test_prepare_imported_tasks_camel_case_locals_preserve_runtime_state() {
        // 与 Dart `AutoTaskRule.toJson()` 同形（camelCase）
        let local_json = r#"[{
            "id": "task-1",
            "name": "本地任务",
            "enable": true,
            "cron": "*/30 * * * *",
            "script": "print(1)",
            "customOrder": 5,
            "lastRunAt": 1712345678901,
            "lastResult": "成功",
            "lastError": null,
            "lastLog": "日志"
        }]"#;
        let imported_json = r#"[{"id":"task-1","name":"导入任务","enable":false,"cron":"0 8 * * *","script":"print(2)"}]"#;
        let merged = prepare_imported_tasks(local_json, imported_json).unwrap();
        assert_eq!(merged.len(), 1);
        let item = &merged[0];
        assert_eq!(item["customOrder"], 5, "本地 customOrder 必须保留: {item}");
        assert_eq!(
            item["lastRunAt"], 1712345678901_i64,
            "本地 lastRunAt 必须保留: {item}"
        );
        assert_eq!(item["lastResult"], "成功");
        assert_eq!(item["lastLog"], "日志");
        // 导入内容（配置字段）以导入数据为准
        assert_eq!(item["name"], "导入任务");
        assert_eq!(item["enable"], false);
    }

    /// P1-3 回归：snake_case 历史 locals 仍可读取（alias 兼容）
    #[test]
    fn test_prepare_imported_tasks_snake_case_locals_compatible() {
        let local_json = r#"[{
            "id": "legacy-1",
            "name": "旧本地任务",
            "custom_order": 9,
            "last_run_at": 111,
            "last_result": "旧"
        }]"#;
        let imported_json = r#"[{"id":"legacy-1","name":"导入","script":"x"}]"#;
        let merged = prepare_imported_tasks(local_json, imported_json).unwrap();
        assert_eq!(merged[0]["customOrder"], 9);
        assert_eq!(merged[0]["lastRunAt"], 111);
    }

    /// [R53-A] RefreshToc 真实执行：走 `reader::refresh_toc` 拉取目录并落库
    #[test]
    fn test_execute_task() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        let port = spawn_task_routes(vec![(
            "/toc",
            "application/json",
            r#"{"rows":[{"name":"第一章","url":"/c/1"},{"name":"第二章","url":"/c/2"}]}"#,
        )]);
        let source_url = format!("http://127.0.0.1:{port}/refresh-src");
        let book_url = format!("http://127.0.0.1:{port}/refresh-book/1");
        let toc_url = format!("http://127.0.0.1:{port}/toc");
        insert_auto_task_source(&source_url, "刷新目录测试源", Some(json_toc_rule()), None);
        insert_auto_task_book(&book_url, &source_url, "刷新目录测试书", &toc_url);

        let protocol = TaskProtocol::refresh_toc(&book_url);
        let result = execute_task(&protocol.to_json(), Some("t1")).unwrap();
        assert!(result.success, "refreshToc 应真实成功: {}", result.message);
        assert_eq!(result.task_id, "t1");
        assert!(
            result.message.contains("刷新目录完成"),
            "{}",
            result.message
        );
        assert!(result.message.contains("共 2 章"), "{}", result.message);
        assert!(result.message.contains("新增 2 章"), "{}", result.message);
        let details = result.details.as_deref().expect("details 必须存在");
        assert!(details.starts_with("[OK]"), "{details}");
        assert!(details.contains(&result.message), "{details}");

        let chapters = with_database(|db| {
            BookChapterRepository::new(db.connection()).find_by_book_url(&book_url)
        })
        .unwrap();
        assert_eq!(chapters.len(), 2, "目录应真实落库");
        cleanup_book_fixture(&book_url, &source_url);
    }

    #[test]
    fn test_execute_task_refresh_toc_missing_url() {
        let protocol = TaskProtocol {
            action: TaskAction::RefreshToc,
            params: HashMap::new(),
        };
        let result = execute_task(&protocol.to_json(), Some("t-missing")).unwrap();
        assert!(!result.success);
        assert_eq!(result.task_id, "t-missing");
        assert!(
            result.message.contains("缺少 bookUrl"),
            "{}",
            result.message
        );
        let details = result.details.as_deref().expect("details 必须存在");
        assert!(details.starts_with("[FAIL]"), "{details}");
        assert!(!result.message.contains("尚未实现"), "{}", result.message);
    }

    #[test]
    fn test_execute_task_refresh_toc_nonexistent_book() {
        let _db_guard = crate::db_state::ensure_test_db();
        let protocol = TaskProtocol::refresh_toc("https://no-such-book.example.com/book/1");
        let result = execute_task(&protocol.to_json(), None).unwrap();
        assert!(!result.success);
        assert!(result.message.contains("书籍不存在"), "{}", result.message);
        let details = result.details.as_deref().expect("details 必须存在");
        assert!(details.starts_with("[FAIL]"), "{details}");
    }

    /// [R53-A] CacheChapters 真实执行：刷新目录→差集取新增章→抓取并写缓存
    #[test]
    fn test_execute_task_cache_chapters_real_success() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        let port = spawn_task_routes(vec![
            (
                "/toc",
                "application/json",
                r#"{"rows":[{"name":"第一章","url":"/c/1"},{"name":"第二章","url":"/c/2"}]}"#,
            ),
            (
                "/c/1",
                "text/html; charset=utf-8",
                r#"<html><body><div class="content">第一章正文</div></body></html>"#,
            ),
            (
                "/c/2",
                "text/html; charset=utf-8",
                r#"<html><body><div class="content">第二章正文</div></body></html>"#,
            ),
        ]);
        let source_url = format!("http://127.0.0.1:{port}/cache-src");
        let book_url = format!("http://127.0.0.1:{port}/cache-book/1");
        let toc_url = format!("http://127.0.0.1:{port}/toc");
        insert_auto_task_source(
            &source_url,
            "缓存章节测试源",
            Some(json_toc_rule()),
            Some(html_content_rule()),
        );
        insert_auto_task_book(&book_url, &source_url, "缓存章节测试书", &toc_url);
        // 刷新前目录只有第一章 → 刷新后新增第二章
        let old_chapter_url = format!("http://127.0.0.1:{port}/c/1");
        insert_auto_task_chapter(&book_url, 0, "第一章", &old_chapter_url);

        let protocol = TaskProtocol::cache_chapters(&book_url);
        let result = execute_task(&protocol.to_json(), Some("t-cache")).unwrap();
        assert!(
            result.success,
            "cacheChapters 应真实成功: {}",
            result.message
        );
        assert_eq!(result.task_id, "t-cache");
        assert!(
            result.message.contains("缓存新增章节完成"),
            "{}",
            result.message
        );
        assert!(
            result.message.contains("新增缓存 1 章"),
            "只应缓存新增章节: {}",
            result.message
        );
        let details = result.details.as_deref().expect("details 必须存在");
        assert!(details.starts_with("[OK]"), "{details}");

        let cached_new = crate::api::cache_api::get_chapter_cache(&book_url, 1).unwrap();
        assert!(
            cached_new.contains("第二章正文"),
            "新增章节应写入缓存: {cached_new}"
        );
        let cached_old = crate::api::cache_api::get_chapter_cache(&book_url, 0).unwrap();
        assert!(
            cached_old.is_empty(),
            "旧章节不应被当作新增章节缓存: {cached_old}"
        );

        // 第二次运行：目录无新增章节 → 成功且不重复缓存
        let again = execute_task(&protocol.to_json(), Some("t-cache-2")).unwrap();
        assert!(again.success, "{}", again.message);
        assert!(again.message.contains("无新增章节"), "{}", again.message);
        assert!(
            again.details.as_deref().unwrap().starts_with("[OK]"),
            "{:?}",
            again.details
        );
        cleanup_book_fixture(&book_url, &source_url);
    }

    #[test]
    fn test_execute_task_cache_chapters_missing_url() {
        let protocol = TaskProtocol {
            action: TaskAction::CacheChapters,
            params: HashMap::new(),
        };
        let result = execute_task(&protocol.to_json(), None).unwrap();
        assert!(!result.success);
        assert!(
            result.message.contains("缺少 bookUrl"),
            "{}",
            result.message
        );
        assert!(result.details.as_deref().unwrap().starts_with("[FAIL]"));
    }

    #[test]
    fn test_execute_task_cache_chapters_nonexistent_book() {
        let _db_guard = crate::db_state::ensure_test_db();
        let protocol =
            TaskProtocol::cache_chapters("https://no-such-cache-book.example.com/book/1");
        let result = execute_task(&protocol.to_json(), None).unwrap();
        assert!(!result.success);
        assert!(result.message.contains("书籍不存在"), "{}", result.message);
        assert!(result.details.as_deref().unwrap().starts_with("[FAIL]"));
    }

    /// [R53-A] UpdateSources（指定 sourceUrl）：走书源校验链并写回
    #[test]
    fn test_execute_task_update_sources_single_source_success() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        let port = spawn_update_source_server();
        let source_url = format!("http://127.0.0.1:{port}/update-src");
        let mut source = passing_update_source(&source_url, port, "更新书源测试源");
        source.book_source_group = Some("玄幻,搜索失效".to_string());
        source.book_source_comment = Some("// Error: 旧错误".to_string());
        with_database(|db| BookSourceRepository::new(db.connection()).insert(&source)).unwrap();

        let mut params = HashMap::new();
        params.insert("sourceUrl".to_string(), source_url.clone());
        let protocol = TaskProtocol {
            action: TaskAction::UpdateSources,
            params,
        };
        let result = execute_task(&protocol.to_json(), Some("t-update")).unwrap();
        assert!(
            result.success,
            "updateSources 应校验通过: {}",
            result.message
        );
        assert_eq!(result.task_id, "t-update");
        assert!(
            result.message.contains("更新书源完成"),
            "{}",
            result.message
        );
        let details = result.details.as_deref().expect("details 必须存在");
        assert!(details.starts_with("[OK]"), "{details}");

        // 写回：清除旧失效分组与历史错误注释
        let stored =
            with_database(|db| BookSourceRepository::new(db.connection()).find_by_url(&source_url))
                .unwrap()
                .expect("书源应存在");
        assert_eq!(
            stored.book_source_group.as_deref(),
            Some("玄幻"),
            "校验成功应清除旧失效分组"
        );
        assert!(
            !stored
                .book_source_comment
                .as_deref()
                .unwrap_or("")
                .contains("// Error:"),
            "校验成功应清除错误注释: {:?}",
            stored.book_source_comment
        );
        with_database(|db| BookSourceRepository::new(db.connection()).delete(&source_url)).unwrap();
    }

    #[test]
    fn test_execute_task_update_sources_missing_source() {
        let _db_guard = crate::db_state::ensure_test_db();
        let mut params = HashMap::new();
        params.insert(
            "sourceUrl".to_string(),
            "https://no-such-source.example.com".to_string(),
        );
        let protocol = TaskProtocol {
            action: TaskAction::UpdateSources,
            params,
        };
        let result = execute_task(&protocol.to_json(), Some("t-upd-missing")).unwrap();
        assert!(!result.success);
        assert!(result.message.contains("书源不存在"), "{}", result.message);
        assert!(result.details.as_deref().unwrap().starts_with("[FAIL]"));
    }

    /// 校验失败的书源：任务失败且写回失效注释（透明报告失败原因）
    #[test]
    fn test_execute_task_update_sources_invalid_source_fails() {
        let _lock = crate::test_support::lock_global_store();
        let _db_guard = crate::db_state::ensure_test_db();
        let source_url = "https://invalid-source-auto-task.example.com";
        let source = BookSource {
            book_source_url: source_url.to_string(),
            book_source_name: "无效源".to_string(),
            ..BookSource::default()
        };
        with_database(|db| BookSourceRepository::new(db.connection()).insert(&source)).unwrap();
        let mut params = HashMap::new();
        params.insert("sourceUrl".to_string(), source_url.to_string());
        let protocol = TaskProtocol {
            action: TaskAction::UpdateSources,
            params,
        };
        let result = execute_task(&protocol.to_json(), Some("t-upd-invalid")).unwrap();
        assert!(!result.success);
        assert!(
            result.message.contains("更新书源失败"),
            "{}",
            result.message
        );
        assert!(
            result.message.contains("搜索链接规则为空"),
            "应透传校验失败原因: {}",
            result.message
        );
        assert!(result.details.as_deref().unwrap().starts_with("[FAIL]"));

        let stored =
            with_database(|db| BookSourceRepository::new(db.connection()).find_by_url(source_url))
                .unwrap()
                .expect("书源应存在");
        assert!(
            stored
                .book_source_comment
                .as_deref()
                .unwrap_or("")
                .contains("// Error: 搜索链接规则为空"),
            "校验失败应写回错误注释: {:?}",
            stored.book_source_comment
        );
        with_database(|db| BookSourceRepository::new(db.connection()).delete(source_url)).unwrap();
    }

    /// UpdateSources 无 sourceUrl：校验全部书源并汇总成功/失败计数
    #[test]
    fn test_update_sources_all_aggregates_results() {
        let _lock = crate::test_support::lock_global_store();
        let port = spawn_update_source_server();
        let good_url = format!("http://127.0.0.1:{port}/all-good");
        let good = passing_update_source(&good_url, port, "通过源");
        let bad = BookSource {
            book_source_url: "https://all-bad.example.com".to_string(),
            book_source_name: "失败源".to_string(),
            ..BookSource::default()
        };

        let all_pass = update_sources_all(std::slice::from_ref(&good)).unwrap();
        assert!(all_pass.contains("共校验 1 个书源，全部通过"), "{all_pass}");

        let mixed = update_sources_all(&[good, bad]).unwrap_err();
        assert!(mixed.contains("共校验 2 个书源"), "{mixed}");
        assert!(mixed.contains("1 个通过"), "{mixed}");
        assert!(mixed.contains("1 个失败"), "{mixed}");
        assert!(mixed.contains("搜索链接规则为空"), "{mixed}");

        let empty = update_sources_all(&[]).unwrap_err();
        assert!(empty.contains("没有可更新的书源"), "{empty}");
    }

    /// [R53-A] Backup（显式 path）：真实写出 JSON 备份文件
    #[test]
    fn test_execute_task_backup_explicit_path_success() {
        let _db_guard = crate::db_state::ensure_test_db();
        let dir =
            std::env::temp_dir().join(format!("legado_autotask_backup_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("custom_backup.json");
        let mut protocol = TaskProtocol::backup();
        protocol
            .params
            .insert("path".to_string(), path.to_string_lossy().into_owned());
        let result = execute_task(&protocol.to_json(), Some("t-backup")).unwrap();
        assert!(result.success, "backup 应真实成功: {}", result.message);
        assert_eq!(result.task_id, "t-backup");
        assert!(result.message.contains("备份完成"), "{}", result.message);
        assert!(
            result.message.contains("custom_backup.json"),
            "成功说明应包含写入路径: {}",
            result.message
        );
        assert!(path.is_file(), "备份文件应真实存在: {path:?}");
        let json: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert!(json.get("books").is_some(), "备份应包含 books 段");
        let details = result.details.as_deref().expect("details 必须存在");
        assert!(details.starts_with("[OK]"), "{details}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// [R53-A] Backup 无 path：写入 `<DB 目录>/backup/legado_backup_<ms>.json`
    #[test]
    fn test_execute_task_backup_default_path() {
        let _db_guard = crate::db_state::ensure_test_db();
        let base = std::env::temp_dir().join(format!(
            "legado_autotask_default_backup_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&base).unwrap();
        let db_path = base.join("legado.db");
        let _db_path_guard = DbPathGuard::set(&db_path.to_string_lossy());

        let protocol = TaskProtocol::backup();
        let result = execute_task(&protocol.to_json(), None).unwrap();
        assert!(result.success, "默认路径备份应成功: {}", result.message);
        let backup_dir = base.join("backup");
        assert!(backup_dir.is_dir(), "默认备份目录应为 <Documents>/backup");
        let entries: Vec<_> = std::fs::read_dir(&backup_dir)
            .unwrap()
            .filter_map(|entry| entry.ok())
            .collect();
        assert_eq!(entries.len(), 1, "应写入一个默认备份文件");
        let file_name = entries[0].file_name().to_string_lossy().into_owned();
        assert!(
            file_name.starts_with("legado_backup_") && file_name.ends_with(".json"),
            "默认文件名形态不符: {file_name}"
        );
        assert!(
            result.message.contains(&file_name),
            "成功说明应告知实际写入路径: {}",
            result.message
        );
        assert!(result.details.as_deref().unwrap().starts_with("[OK]"));
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn test_execute_task_notify_reports_failure() {
        let protocol = TaskProtocol::notify("完成提醒");
        let result = execute_task(&protocol.to_json(), Some("t-notify")).unwrap();
        assert!(!result.success);
        assert!(!result.message.contains("尚未实现"), "{}", result.message);
        assert!(result.message.contains("完成提醒"), "{}", result.message);
        assert!(result.details.as_deref().unwrap().starts_with("[FAIL]"));
    }

    #[test]
    fn test_normalize_script() {
        assert_eq!(normalize_script("@js: var x=1;"), "var x=1;");
    }

    #[test]
    fn test_can_refresh_book_toc() {
        assert!(can_refresh_book_toc(true, true));
        assert!(!can_refresh_book_toc(false, true));
        assert!(can_refresh_book_toc(false, false));
    }

    #[test]
    fn test_find_book_update_task() {
        let task = build_book_update_task("http://book/1", "测试", "作者", "更新");
        let tasks_json = serde_json::to_string(&vec![task]).unwrap();
        let found = find_book_update_task(&tasks_json, "http://book/1", "测试", "作者").unwrap();
        assert!(found.is_some());
    }

    #[test]
    fn test_next_due_at() {
        let base: i64 = 1_000_000_000_000;
        assert_eq!(next_due_at("*/30 * * * *", base), base + 30 * 60_000);
        assert_eq!(next_due_at("invalid", base), -1);
    }

    #[test]
    fn test_auto_task_crud_db() {
        let _db_guard = crate::db_state::ensure_test_db();

        let rule = AutoTaskRuleModel {
            id: "test_crud_task_001".to_string(),
            name: "测试CRUD任务".to_string(),
            enable: true,
            cron: Some("0 */6 * * *".to_string()),
            script: "print('hello')".to_string(),
            ..AutoTaskRuleModel::default()
        };

        // Create
        create_rule_db(&rule).unwrap();

        // List
        let rules = list_rules_db().unwrap();
        assert!(rules.iter().any(|r| r.id == "test_crud_task_001"));

        // Find by ID
        let found = find_rule_by_id_db("test_crud_task_001").unwrap();
        assert!(found.is_some());
        assert_eq!(found.unwrap().name, "测试CRUD任务");

        // Update
        let updated_rule = AutoTaskRuleModel {
            name: "已更新任务".to_string(),
            ..rule.clone()
        };
        update_rule_db(&updated_rule).unwrap();
        let after_update = find_rule_by_id_db("test_crud_task_001").unwrap().unwrap();
        assert_eq!(after_update.name, "已更新任务");

        // Delete
        delete_rule_db("test_crud_task_001").unwrap();

        // Verify deleted
        assert!(find_rule_by_id_db("test_crud_task_001").unwrap().is_none());
    }
}
