//! 批量正文上下文与 `java.cacheContent` 宿主桥
//!
//! 移植自上游 `BatchContentContext.kt`（章节解析/保存/缺失收集）与
//! `JsExtensions.cacheContent`（`@JavascriptInterface` 宿主方法）。
//!
//! # 语义基线（上游）
//! - 章节身份以 `index` 为准（目录允许重复 url，url 仅作辅助索引）；
//! - `resolveChapter` 接受两种形态：章节对象（按 index 匹配）或 URL
//!   字符串（**仅唯一命中**才接受，重复 url 必须传章节对象）；纯数字
//!   刻意不接受——书源循环处理中无法区分「传数组下标」与「传
//!   `chapter.index`」，误配会静默写错章；
//! - url 候选索引同时收录原始 url 与绝对化 url（`getAbsoluteURL(baseUrl, url)`），
//!   解析时两者并集去重后唯一才命中；
//! - `saveContent`：已关闭 → false；解析失败 → 抛异常；空内容 → false；
//!   保存成功 → 记入 `savedIndexes`；
//! - `missingChapters`：返回未保存章节（调用方据此回退单章下载）。
//!
//! # 与上游的差异（登记）
//! - 上游 `saveContent` 的 `replaceRegex` 应用与空检查在上下文内完成；
//!   本移植由 fetcher 层在注入的保存回调外包裹（时序一致：先 replace
//!   后判空），上下文只负责解析身份与记录已保存集合；
//! - 上游并发保存令牌（`saveTokens`，防请求发起后目录被并发修改）在本
//!   移植的下载链路中无对应机制（章节归属单 worker），未移植；
//! - `java.cacheContent` 的章节参数在 QuickJS 侧为普通 JS 对象（无
//!   Rhino `BookChapter` 类型），按「含数值 `index` 属性的对象」识别。

use std::cell::RefCell;
use std::collections::HashMap;
use std::collections::HashSet;
use std::fmt;
use std::sync::Arc;
use std::sync::Mutex;

use legado_core::{LegadoError, LegadoResult};
use legado_parser::AnalyzeUrl;

/// 批量上下文中的单章标识（JS/宿主侧可见的最小字段集）
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BatchChapter {
    /// 章节序号（批量内唯一，章节身份主键）
    pub index: i32,
    /// 章节地址（可能为相对 url）
    pub url: String,
    /// 章节标题
    pub title: String,
}

/// 书源脚本回传的章节标识（对齐上游 `resolveChapter` 的接受形态）
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ChapterIdentifier {
    /// 章节对象（取对象 `index` 属性，按 index 匹配本批次章节）
    Index(i32),
    /// URL 字符串（仅唯一命中才接受）
    Url(String),
    /// 其他形态（纯数字/布尔/null/数组/无有效 index 的对象等）——
    /// 上游刻意不接受（见模块文档），保存时按未匹配报错
    Other(String),
}

impl fmt::Display for ChapterIdentifier {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Index(i) => write!(f, "BookChapter(index={i})"),
            Self::Url(u) => f.write_str(u),
            Self::Other(r) => f.write_str(r),
        }
    }
}

/// 单章内容保存回调（宿主注入）：接收章节标识与**原始**内容，返回是否
/// 成功保存。fetcher 层在其外包裹书源 `replaceRegex`（先 replace 后判空，
/// 对齐上游 `BatchContentContext.saveContent` 时序）；空内容/保存失败
/// 返回 `Ok(false)`，不记入已保存集合。
pub type BatchSaveSink = Arc<dyn Fn(&BatchChapter, &str) -> LegadoResult<bool> + Send + Sync>;

struct BatchState {
    /// 已关闭（批量执行结束后调用方 `close`；之后保存一律 false）
    closed: bool,
    /// 已成功保存的章节 index 集合
    saved_indexes: HashSet<i32>,
}

/// 批量正文上下文：本批次章节表 + url 候选索引 + 保存回调
///
/// 生命周期由 fetcher 层批量入口管理：构建 → 线程局部绑定（JS eval
/// 期间供 `java.cacheContent` 读取）→ eval 结束 → `missing_chapters()`
/// → `close()`。
pub struct BatchContentContext {
    chapters: Vec<BatchChapter>,
    /// url（原始/绝对化，trim 后非空）→ 候选章节位置（同 url 可多章）
    chapters_by_url: HashMap<String, Vec<usize>>,
    base_url: String,
    save_sink: BatchSaveSink,
    state: Mutex<BatchState>,
}

impl BatchContentContext {
    /// 构建批量上下文
    ///
    /// `base_url` 用于章节 url 绝对化候选索引（对齐上游
    /// `chaptersByUrl` 构建：原始 url + `getAbsoluteURL(baseUrl, url)`）。
    pub fn new(chapters: Vec<BatchChapter>, base_url: String, save_sink: BatchSaveSink) -> Self {
        let mut chapters_by_url: HashMap<String, Vec<usize>> = HashMap::new();
        for (pos, chapter) in chapters.iter().enumerate() {
            let trimmed = chapter.url.trim();
            if trimmed.is_empty() {
                continue;
            }
            for key in Self::url_candidates(&base_url, trimmed) {
                chapters_by_url.entry(key).or_default().push(pos);
            }
        }
        Self {
            chapters,
            chapters_by_url,
            base_url,
            save_sink,
            state: Mutex::new(BatchState {
                closed: false,
                saved_indexes: HashSet::new(),
            }),
        }
    }

    /// url 候选键：原始（trim 后）+ 绝对化（trim 后），去重
    fn url_candidates(base_url: &str, trimmed_url: &str) -> Vec<String> {
        let absolute = AnalyzeUrl::get_absolute_url(base_url, trimmed_url);
        let mut keys = vec![trimmed_url.to_string()];
        if !absolute.is_empty() && absolute != trimmed_url {
            keys.push(absolute);
        }
        keys
    }

    /// 本批次章节表（只读）
    pub fn chapters(&self) -> &[BatchChapter] {
        &self.chapters
    }

    /// 本批次章节数
    pub fn chapter_count(&self) -> usize {
        self.chapters.len()
    }

    /// 按标识解析本批次章节（对齐上游 `resolveChapter`）
    ///
    /// - `Index`：按 index 匹配（章节身份主键）；
    /// - `Url`：候选并集去重后**唯一**才命中（重复 url 拒绝，须传章节对象）；
    /// - `Other`：恒不命中（上游对非字符串/非章节对象返回 null）。
    pub fn resolve_chapter(&self, identifier: &ChapterIdentifier) -> Option<&BatchChapter> {
        match identifier {
            ChapterIdentifier::Index(index) => self.chapters.iter().find(|c| c.index == *index),
            ChapterIdentifier::Url(url) => self.resolve_by_url(url),
            ChapterIdentifier::Other(_) => None,
        }
    }

    /// 按 URL 解析（对齐上游 `resolveByUrl`：trim 非空 + 原始/绝对化候选
    /// 并集 + 按章节去重后唯一才命中）
    fn resolve_by_url(&self, url: &str) -> Option<&BatchChapter> {
        let trimmed = url.trim();
        if trimmed.is_empty() {
            return None;
        }
        let mut positions: Vec<usize> = Vec::new();
        for key in Self::url_candidates(&self.base_url, trimmed) {
            if let Some(candidates) = self.chapters_by_url.get(&key) {
                for pos in candidates {
                    if !positions.contains(pos) {
                        positions.push(*pos);
                    }
                }
            }
        }
        match positions.len() {
            1 => self.chapters.get(positions[0]),
            _ => None,
        }
    }

    /// 保存单章内容（对齐上游 `saveContent`）
    ///
    /// - 已关闭 → `Ok(false)`；
    /// - 标识解析失败 → `Err`（上游抛 `IllegalArgumentException`，文案一致）；
    /// - 回调返回 false（空内容/保存失败）→ `Ok(false)`，不记入已保存；
    /// - 回调成功 → 记入 `saved_indexes`，`Ok(true)`。
    pub fn save_content(
        &self,
        identifier: &ChapterIdentifier,
        content: &str,
    ) -> LegadoResult<bool> {
        let chapter = {
            let state = self.lock_state();
            if state.closed {
                return Ok(false);
            }
            match self.resolve_chapter(identifier) {
                Some(chapter) => chapter.clone(),
                None => {
                    return Err(LegadoError::Parser(format!(
                        "java.cacheContent 未唯一匹配到本批次章节,重复 URL 请传章节对象: {identifier}"
                    )));
                }
            }
        };
        let saved = (self.save_sink)(&chapter, content)?;
        if saved {
            self.lock_state().saved_indexes.insert(chapter.index);
        }
        Ok(saved)
    }

    /// 未保存章节（对齐上游 `missingChapters`，保持本批次原始顺序）
    pub fn missing_chapters(&self) -> Vec<BatchChapter> {
        let state = self.lock_state();
        self.chapters
            .iter()
            .filter(|c| !state.saved_indexes.contains(&c.index))
            .cloned()
            .collect()
    }

    /// 已保存章节数（日志/测试用）
    pub fn saved_count(&self) -> usize {
        self.lock_state().saved_indexes.len()
    }

    /// 关闭上下文（对齐上游 `finally { batchContext.close() }`）：
    /// 之后的保存一律返回 false，缺失集合不再变化。
    pub fn close(&self) {
        self.lock_state().closed = true;
    }

    fn lock_state(&self) -> std::sync::MutexGuard<'_, BatchState> {
        self.state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

// ─── 线程局部绑定（JS eval 期间供 java.cacheContent 读取） ───────────────

thread_local! {
    /// 当前执行线程的批量正文上下文（批量规则 eval 期间绑定）
    static CURRENT_BATCH_CONTEXT: RefCell<Option<Arc<BatchContentContext>>> =
        const { RefCell::new(None) };
}

/// 批量上下文作用域护栏：进入时绑定新上下文并保存原值，退出（含 panic
/// 展开）时由 `Drop` 恢复原值。模式同 [`crate::host_api::current_source`]
/// 的 `SourceTagGuard`（P2-7 教训：闭包 panic 时恢复不可跳过）。
pub struct BatchContextGuard {
    prev: Option<Arc<BatchContentContext>>,
}

impl BatchContextGuard {
    fn new(context: Arc<BatchContentContext>) -> Self {
        let prev = CURRENT_BATCH_CONTEXT.with(|cell| cell.borrow().clone());
        CURRENT_BATCH_CONTEXT.with(|cell| *cell.borrow_mut() = Some(context));
        Self { prev }
    }
}

impl Drop for BatchContextGuard {
    fn drop(&mut self) {
        let prev = self.prev.take();
        // 线程销毁阶段 TLS 可能已不可用；`try_with` 避免 Drop 内二次 panic
        let _ = CURRENT_BATCH_CONTEXT.try_with(|cell| {
            *cell.borrow_mut() = prev;
        });
    }
}

/// 进入批量上下文作用域（eval 前调用；guard 退出时恢复原值）
pub fn enter_batch_context(context: Arc<BatchContentContext>) -> BatchContextGuard {
    BatchContextGuard::new(context)
}

/// 读取当前线程的批量上下文（`java.cacheContent` 宿主函数调用）
pub fn current_batch_context() -> Option<Arc<BatchContentContext>> {
    CURRENT_BATCH_CONTEXT.with(|cell| cell.borrow().clone())
}

// ─── QuickJS 宿主桥：java.cacheContent ──────────────────────────────────

/// `java.cacheContent` 的章节标识参数（对齐上游 `chapter: Any?`）
///
/// 接受形态（对齐上游 `resolveChapter`）：
/// - JS 字符串 → URL 匹配（仅唯一命中）；
/// - 含数值 `index` 属性的对象 → 章节对象匹配；
/// - 其他（纯数字/布尔/null/数组/无有效 index 对象等）→ 不可解析标识，
///   保存时按上游文案报错（错误消息中的标识取 JS ToString 表示）。
#[cfg(feature = "quickjs")]
pub struct CacheChapterArg(ChapterIdentifier);

#[cfg(feature = "quickjs")]
impl<'js> rquickjs::FromJs<'js> for CacheChapterArg {
    fn from_js(ctx: &rquickjs::Ctx<'js>, value: rquickjs::Value<'js>) -> rquickjs::Result<Self> {
        if value.is_string() {
            let url = rquickjs::Coerced::<String>::from_js(ctx, value)?.0;
            return Ok(Self(ChapterIdentifier::Url(url)));
        }
        if value.is_object() && !value.is_array() {
            if let Some(obj) = value.clone().into_object() {
                if let Ok(index_val) = obj.get::<_, rquickjs::Value>("index") {
                    if index_val.is_number() {
                        if let Ok(index) = f64::from_js(ctx, index_val) {
                            if index.is_finite()
                                && index.fract() == 0.0
                                && index >= i32::MIN as f64
                                && index <= i32::MAX as f64
                            {
                                return Ok(Self(ChapterIdentifier::Index(index as i32)));
                            }
                        }
                    }
                }
            }
        }
        // 其他形态：取 JS ToString 表示供错误消息（上游 "$identifier" 插值语义）
        let repr = rquickjs::Coerced::<String>::from_js(ctx, value)?.0;
        Ok(Self(ChapterIdentifier::Other(repr)))
    }
}

/// 注册 `java.cacheContent`（在 `register_all_apis` 中、`java` 对象移动
/// 到全局之前调用）
///
/// 仅挂 `java` 命名空间（上游调用形态 `java.cacheContent(...)`，Rhino
/// `JsExtensions` 方法不挂裸全局）。仅在批量正文上下文绑定期间可用，
/// 批量外调用抛错（对齐上游 `JsExtensions.getBatchContext()` 空判断）。
#[cfg(feature = "quickjs")]
pub fn register_cache_content_api<'js>(
    ctx: &rquickjs::Ctx<'js>,
    java: &rquickjs::Object<'js>,
) -> Result<(), LegadoError> {
    let func = rquickjs::Function::new(ctx.clone(), cache_content_host)
        .map_err(|e| LegadoError::JsEngine(e.to_string()))?;
    java.set("cacheContent", func)
        .map_err(|e| LegadoError::JsEngine(e.to_string()))?;
    Ok(())
}

#[cfg(feature = "quickjs")]
fn cache_content_host<'js>(
    ctx: rquickjs::Ctx<'js>,
    chapter: CacheChapterArg,
    content: super::coerce::RhinoStr,
) -> rquickjs::Result<bool> {
    let Some(context) = current_batch_context() else {
        return Err(rquickjs::Exception::throw_message(
            &ctx,
            "java.cacheContent 只能在批量正文规则中调用",
        ));
    };
    match context.save_content(&chapter.0, &content) {
        Ok(saved) => Ok(saved),
        Err(e) => Err(rquickjs::Exception::throw_message(&ctx, &e.to_string())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chapter(index: i32, url: &str, title: &str) -> BatchChapter {
        BatchChapter {
            index,
            url: url.to_string(),
            title: title.to_string(),
        }
    }

    /// 记录型保存回调：空内容返回 false（对齐 cache_api 空判），其余 true
    fn recording_sink(saved: Arc<Mutex<Vec<(i32, String)>>>) -> BatchSaveSink {
        Arc::new(move |c: &BatchChapter, content: &str| {
            if content.trim().is_empty() {
                return Ok(false);
            }
            saved.lock().unwrap().push((c.index, content.to_string()));
            Ok(true)
        })
    }

    fn context_with(
        chapters: Vec<BatchChapter>,
        base_url: &str,
        saved: Arc<Mutex<Vec<(i32, String)>>>,
    ) -> Arc<BatchContentContext> {
        Arc::new(BatchContentContext::new(
            chapters,
            base_url.to_string(),
            recording_sink(saved),
        ))
    }

    #[test]
    fn test_resolve_by_index() {
        let ctx = context_with(
            vec![chapter(0, "/c/0", "第一章"), chapter(1, "/c/1", "第二章")],
            "https://example.com",
            Arc::new(Mutex::new(vec![])),
        );
        assert!(ctx.resolve_chapter(&ChapterIdentifier::Index(1)).is_some());
        assert_eq!(
            ctx.resolve_chapter(&ChapterIdentifier::Index(1))
                .unwrap()
                .title,
            "第二章"
        );
        assert!(ctx.resolve_chapter(&ChapterIdentifier::Index(9)).is_none());
    }

    #[test]
    fn test_resolve_by_url_unique_raw_and_absolute() {
        let ctx = context_with(
            vec![
                chapter(0, "/c/0", "第一章"),
                chapter(1, "https://other.example.com/x", "第二章"),
            ],
            "https://example.com",
            Arc::new(Mutex::new(vec![])),
        );
        // 原始相对 url 命中
        assert_eq!(
            ctx.resolve_chapter(&ChapterIdentifier::Url("/c/0".into()))
                .unwrap()
                .index,
            0
        );
        // 绝对化 url（目录 baseUrl 拼接后）命中
        assert_eq!(
            ctx.resolve_chapter(&ChapterIdentifier::Url("https://example.com/c/0".into()))
                .unwrap()
                .index,
            0
        );
        // 已是绝对地址的 url 原样命中
        assert_eq!(
            ctx.resolve_chapter(&ChapterIdentifier::Url(
                "https://other.example.com/x".into()
            ))
            .unwrap()
            .index,
            1
        );
        // 未知 url / 空 url 不命中
        assert!(ctx
            .resolve_chapter(&ChapterIdentifier::Url("/nope".into()))
            .is_none());
        assert!(ctx
            .resolve_chapter(&ChapterIdentifier::Url("  ".into()))
            .is_none());
    }

    #[test]
    fn test_resolve_by_url_duplicate_rejected() {
        // 目录允许重复 url：同 url 两章 → url 解析拒绝（须传章节对象）
        let ctx = context_with(
            vec![chapter(0, "/c/dup", "上"), chapter(1, "/c/dup", "下")],
            "https://example.com",
            Arc::new(Mutex::new(vec![])),
        );
        assert!(ctx
            .resolve_chapter(&ChapterIdentifier::Url("/c/dup".into()))
            .is_none());
        // 章节对象仍可解析
        assert_eq!(
            ctx.resolve_chapter(&ChapterIdentifier::Index(1))
                .unwrap()
                .title,
            "下"
        );
    }

    #[test]
    fn test_other_identifier_never_resolves() {
        let ctx = context_with(
            vec![chapter(0, "/c/0", "第一章")],
            "https://example.com",
            Arc::new(Mutex::new(vec![])),
        );
        // 纯数字等「其他」形态刻意不接受（上游 resolveChapter else → null）
        assert!(ctx
            .resolve_chapter(&ChapterIdentifier::Other("0".into()))
            .is_none());
    }

    #[test]
    fn test_save_content_success_and_missing() {
        let saved = Arc::new(Mutex::new(vec![]));
        let ctx = context_with(
            vec![
                chapter(0, "/c/0", "第一章"),
                chapter(1, "/c/1", "第二章"),
                chapter(2, "/c/2", "第三章"),
            ],
            "https://example.com",
            Arc::clone(&saved),
        );
        assert!(ctx
            .save_content(&ChapterIdentifier::Index(1), "正文B")
            .unwrap());
        assert_eq!(ctx.saved_count(), 1);
        // 未保存章节按原始顺序返回
        let missing = ctx.missing_chapters();
        assert_eq!(missing.len(), 2);
        assert_eq!(missing[0].index, 0);
        assert_eq!(missing[1].index, 2);
        // 回调收到的是章节标识 + 原始内容
        let recorded = saved.lock().unwrap();
        assert_eq!(recorded[0], (1, "正文B".to_string()));
    }

    #[test]
    fn test_save_content_blank_not_saved() {
        let ctx = context_with(
            vec![chapter(0, "/c/0", "第一章")],
            "https://example.com",
            Arc::new(Mutex::new(vec![])),
        );
        // 空内容 → 回调返回 false → 不计入已保存（进缺失集合回退单章）
        assert!(!ctx
            .save_content(&ChapterIdentifier::Index(0), "  \n ")
            .unwrap());
        assert_eq!(ctx.saved_count(), 0);
        assert_eq!(ctx.missing_chapters().len(), 1);
    }

    #[test]
    fn test_save_content_resolve_failure_message() {
        let ctx = context_with(
            vec![chapter(0, "/c/dup", "上"), chapter(1, "/c/dup", "下")],
            "https://example.com",
            Arc::new(Mutex::new(vec![])),
        );
        let err = ctx
            .save_content(&ChapterIdentifier::Url("/c/dup".into()), "正文")
            .unwrap_err();
        let msg = err.to_string();
        assert!(msg.contains("java.cacheContent 未唯一匹配到本批次章节"));
        assert!(msg.contains("/c/dup"));
    }

    #[test]
    fn test_save_content_closed_returns_false() {
        let ctx = context_with(
            vec![chapter(0, "/c/0", "第一章")],
            "https://example.com",
            Arc::new(Mutex::new(vec![])),
        );
        ctx.close();
        assert!(!ctx
            .save_content(&ChapterIdentifier::Index(0), "正文")
            .unwrap());
        assert_eq!(ctx.missing_chapters().len(), 1);
    }

    #[test]
    fn test_sink_error_propagates() {
        let ctx = Arc::new(BatchContentContext::new(
            vec![chapter(0, "/c/0", "第一章")],
            "https://example.com".to_string(),
            Arc::new(|_: &BatchChapter, _: &str| Err(LegadoError::Database("写库失败".to_string())))
                as BatchSaveSink,
        ));
        let err = ctx
            .save_content(&ChapterIdentifier::Index(0), "正文")
            .unwrap_err();
        assert!(err.to_string().contains("写库失败"));
    }

    #[test]
    fn test_guard_binds_and_restores() {
        assert!(current_batch_context().is_none());
        let outer = context_with(
            vec![chapter(0, "/a", "A")],
            "",
            Arc::new(Mutex::new(vec![])),
        );
        let inner = context_with(
            vec![chapter(1, "/b", "B")],
            "",
            Arc::new(Mutex::new(vec![])),
        );
        {
            let _guard = enter_batch_context(Arc::clone(&outer));
            assert!(current_batch_context().is_some());
            {
                let _inner_guard = enter_batch_context(Arc::clone(&inner));
                assert_eq!(current_batch_context().unwrap().chapters()[0].index, 1);
            }
            // 内层退出恢复外层
            assert_eq!(current_batch_context().unwrap().chapters()[0].index, 0);
        }
        assert!(current_batch_context().is_none());
    }

    #[test]
    fn test_guard_restores_after_panic() {
        let ctx = context_with(
            vec![chapter(0, "/a", "A")],
            "",
            Arc::new(Mutex::new(vec![])),
        );
        // BatchContentContext 含 Arc<dyn Fn>（内部可变）非 UnwindSafe；
        // 本用例只验证 guard Drop 恢复线程局部，panic 载荷无需 unwind 安全
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let _guard = enter_batch_context(ctx);
            panic!("boom-batch");
        }));
        assert!(result.is_err());
        assert!(current_batch_context().is_none());
    }

    #[test]
    fn test_thread_isolation() {
        let ctx = context_with(
            vec![chapter(0, "/a", "A")],
            "",
            Arc::new(Mutex::new(vec![])),
        );
        let _guard = enter_batch_context(ctx);
        let child = std::thread::spawn(current_batch_context);
        // 子线程不应看到主线程的绑定
        assert!(child.join().unwrap().is_none());
    }

    // ─── QuickJS 桥（java.cacheContent） ────────────────────────────────

    #[cfg(feature = "quickjs")]
    mod quickjs_bridge {
        use super::*;
        use crate::engine::{JsEngine, QuickJsEngine};
        use crate::sandbox::SandboxConfig;

        fn make_engine() -> QuickJsEngine {
            QuickJsEngine::new(SandboxConfig::permissive()).expect("创建引擎失败")
        }

        /// 批量外调用：抛「只能在批量正文规则中调用」
        #[test]
        fn test_outside_batch_throws() {
            let engine = make_engine();
            let err = engine
                .eval("java.cacheContent(0, 'x')")
                .expect_err("批量外调用应抛错");
            assert!(err.to_string().contains("只能在批量正文规则中调用"));
        }

        /// 批量内：字符串 url 唯一命中保存；重复 url 传对象保存
        #[test]
        fn test_inside_batch_saves() {
            let engine = make_engine();
            let saved = Arc::new(Mutex::new(vec![]));
            let ctx = context_with(
                vec![
                    chapter(0, "/c/0", "第一章"),
                    chapter(1, "/c/dup", "上"),
                    chapter(2, "/c/dup", "下"),
                ],
                "https://example.com",
                Arc::clone(&saved),
            );
            let _guard = enter_batch_context(Arc::clone(&ctx));
            let result = engine
                .eval(
                    r#"
                    var a = java.cacheContent('/c/0', '正文A');
                    var b = java.cacheContent({ index: 2 }, '正文C');
                    JSON.stringify([a, b])
                "#,
                )
                .expect("批量内保存应成功");
            drop(_guard);
            // 字符串原始值经 result_to_string 原样返回（不带 JSON 引号）
            assert_eq!(result, "[true,true]");
            assert_eq!(ctx.saved_count(), 2);
            let recorded = saved.lock().unwrap();
            assert_eq!(recorded[0].0, 0);
            assert_eq!(recorded[1].0, 2);
        }

        /// 批量内：重复 url 传字符串 → 抛「未唯一匹配」；纯数字 → 抛错
        #[test]
        fn test_inside_batch_duplicate_url_and_number_throw() {
            let engine = make_engine();
            let ctx = context_with(
                vec![chapter(0, "/c/dup", "上"), chapter(1, "/c/dup", "下")],
                "https://example.com",
                Arc::new(Mutex::new(vec![])),
            );
            let _guard = enter_batch_context(Arc::clone(&ctx));
            let err = engine
                .eval("java.cacheContent('/c/dup', '正文')")
                .expect_err("重复 URL 传字符串应抛错");
            assert!(err
                .to_string()
                .contains("java.cacheContent 未唯一匹配到本批次章节"));
            let err2 = engine
                .eval("java.cacheContent(1, '正文')")
                .expect_err("纯数字标识应抛错");
            assert!(err2
                .to_string()
                .contains("java.cacheContent 未唯一匹配到本批次章节"));
            assert_eq!(ctx.saved_count(), 0);
        }

        /// 批量内：空内容 → 返回 false 不抛错
        #[test]
        fn test_inside_batch_blank_returns_false() {
            let engine = make_engine();
            let ctx = context_with(
                vec![chapter(0, "/c/0", "第一章")],
                "https://example.com",
                Arc::new(Mutex::new(vec![])),
            );
            let _guard = enter_batch_context(Arc::clone(&ctx));
            let result = engine
                .eval("java.cacheContent({ index: 0 }, '   ')")
                .unwrap();
            assert_eq!(result, "false");
            assert_eq!(ctx.saved_count(), 0);
        }

        /// guard 退出后批量绑定解除（后续调用回到「批量外」错误）
        #[test]
        fn test_guard_drop_clears_binding() {
            let engine = make_engine();
            let ctx = context_with(
                vec![chapter(0, "/c/0", "第一章")],
                "https://example.com",
                Arc::new(Mutex::new(vec![])),
            );
            {
                let _guard = enter_batch_context(ctx);
                engine.eval("java.cacheContent('/c/0', '正文')").unwrap();
            }
            let err = engine
                .eval("java.cacheContent('/c/0', '正文')")
                .expect_err("guard 退出后应抛批量外错误");
            assert!(err.to_string().contains("只能在批量正文规则中调用"));
        }
    }
}
