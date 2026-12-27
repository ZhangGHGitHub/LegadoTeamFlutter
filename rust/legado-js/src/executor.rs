//! QuickJS 执行器适配器（P5 下沉：原 `legado-ffi/src/js_executor.rs` 的
//! `quickjs_impl` 模块整体随迁）
//!
//! 在 legado-js 内把 QuickJS 引擎（[`crate::QuickJsEngine`] + 引擎缓存
//! [`crate::engine_cache`]）适配为 legado-parser 期望的
//! [`legado_parser::JsExecutor`]，供规则解析链路（ffi 侧经
//! `legado_ffi::js_executor::QuickJsExecutor` re-export 使用）与 loginCheckJs
//! 内核（本 crate `login_check`）共用同一实现，消除双副本手工同步。
//!
//! 设计要点：
//! - 持有所属 `source_tag` 与书源 jsLib；`execute_js` 时**每次创建独立
//!   新引擎**执行（对齐原版 Rhino 每次 evalJS 新作用域，规避书源规则顶层
//!   const/let 声明在引擎复用下的 redeclaration）；进程级引擎缓存仅服务
//!   非词法脚本，顶层声明触发重声明错误时登记并回退一次性新引擎。
//! - 实现 `Send + Sync`，满足 `Arc<dyn JsExecutor>`。

use legado_parser::JsExecutor;

/// QuickJS 执行器适配器
///
/// 持有所属 `source_tag` 与书源 jsLib；`execute_js` 时**每次创建
/// 独立新引擎**执行（对齐原版 Rhino 每次 evalJS 新作用域，规避
/// 书源规则顶层 const/let 声明在引擎复用下的 redeclaration）。
/// 实现 `Send + Sync`，满足 `Arc<dyn JsExecutor>`。
pub struct QuickJsExecutor {
    source_tag: String,
    /// 书源 jsLib（共享库代码，执行前先加载，对齐原版每次 eval 前注入）
    js_lib: Option<String>,
    /// 书源上下文 setup 脚本（source/cookie/__mountBookSourceApi 等，
    /// 供 URL 模板 {{js}} 里 jsLib 函数 `this.source`/`this.cookie`
    /// 访问）— 发现页修复（书山聚合书籍 URL session 缺失）
    setup_script: Option<String>,
}

impl QuickJsExecutor {
    /// 以指定 `source_tag` 创建执行器
    pub fn new(source_tag: &str) -> Self {
        Self {
            source_tag: source_tag.to_string(),
            js_lib: None,
            setup_script: None,
        }
    }

    /// 携带书源 jsLib 创建执行器
    ///
    /// [UI-fix 2026-08-10 | Reasonix] yckceo 书源（漫画/聚合源）模板
    /// 引用 jsLib 定义（Reload/getHosts 等），不注入则 URL 构建失败
    pub fn with_js_lib(mut self, js_lib: Option<String>) -> Self {
        self.js_lib = js_lib;
        self
    }

    /// 携带书源上下文 setup 脚本（source/cookie 绑定 + BookSource 方法）
    pub fn with_setup_script(mut self, setup_script: Option<String>) -> Self {
        self.setup_script = setup_script;
        self
    }
}

/// 创建带书源 jsLib / 前置绑定 / setup / 桥的独立 QuickJS 引擎
///
/// 供 [`QuickJsExecutor`] 的 fresh 路径与正文图片动作（契约 §2.21）共用：
/// - `prelude_script` 在 jsLib **之前**求值（参考版 `BaseSource.evalJS` 以
///   绑定 scope 加载 jsLib，jsLib 顶层引用 `source`/`cookie` 时需要）；
/// - jsLib 加载复用既有级联：URL 映射加载器 → 原样 eval → Rhino 宽容
///   `jslib_normalize` 归一化重试；失败登记能力台账并带原因上抛；
/// - `setup_script` 在 jsLib 之后求值（失败降级继续，与既有执行器一致）；
/// - 最后重注入 Response / Jsoup 桥。
///
/// 调用方负责在求值后自行设置单次预算（`set_execution_timeout`）。
pub(crate) fn create_engine_with_js_lib(
    source_tag: &str,
    js_lib: Option<&str>,
    prelude_script: Option<&str>,
    setup_script: Option<&str>,
    timeout: Option<std::time::Duration>,
) -> Result<crate::QuickJsEngine, String> {
    create_engine_with_js_lib_with_status(source_tag, js_lib, prelude_script, setup_script, timeout)
        .map(|(engine, _degraded)| engine)
}

/// 批量正文规则求值的独立引擎（供 `legado-fetcher` 批量入口使用）
///
/// 与 [`QuickJsExecutor`] 执行路径的差异：批量脚本一次 eval 处理整批
/// 章节，求值预算须随批内章节数放大（调用方计算后经 `timeout` 传入；
/// 上游 Rhino 无超时，我方沙箱必须有预算），且**不进进程级引擎缓存**
/// （预算一次性，不影响缓存引擎与共享引擎的默认预算）。jsLib/setup
/// 级联与 [`create_engine_with_js_lib`] 一致。
///
/// 预算口径（[审查 B4] 表述修正）：`timeout` 按**单次脚本求值**计算——
/// QuickJsEngine 每次 eval 前重置预算，规则含多段 `<js>` 时每段各享同一
/// 预算，并非整批共享一份总时长。
pub fn create_batch_eval_engine(
    source_tag: &str,
    js_lib: Option<&str>,
    setup_script: Option<&str>,
    timeout: std::time::Duration,
) -> Result<crate::QuickJsEngine, String> {
    create_engine_with_js_lib(source_tag, js_lib, None, setup_script, Some(timeout))
}

/// 同 [`create_engine_with_js_lib`]，额外回报 jsLib 是否降级加载
///
/// 返回 `(引擎, degraded)`；`degraded=true` 表示 URL 映射形态的 jsLib
/// 至少有一条拉取失败（失败条目已记台账并跳过，脚本可能缺少依赖）。
/// 图片动作引擎缓存据此**不缓存**该引擎，下次点击重试失败条目，避免把
/// 「暂时网络失败」放大成「LRU 淘汰前永久失败」（批21-A 回修）。
pub(crate) fn create_engine_with_js_lib_with_status(
    source_tag: &str,
    js_lib: Option<&str>,
    prelude_script: Option<&str>,
    setup_script: Option<&str>,
    timeout: Option<std::time::Duration>,
) -> Result<(crate::QuickJsEngine, bool), String> {
    let mut config = crate::sandbox::SandboxConfig::default()
        .with_allow_script_run(true)
        .with_memory_limit(64 * 1024 * 1024);
    if let Some(t) = timeout {
        config = config.with_timeout(t);
    }
    let engine = crate::QuickJsEngine::new(config).map_err(|e| format!("JS 引擎创建失败: {e}"))?;
    let mut js_lib_degraded = false;
    crate::host_api::current_source::with_current_source_tag(source_tag, || {
        if let Some(prelude) = prelude_script {
            crate::JsEngine::eval(&engine, prelude)
                .map_err(|e| format!("书源动作前置绑定求值失败: {e}"))?;
        }
        if let Some(lib) = js_lib {
            // cap 3（URL 映射 jsLib）：先探测 URL 映射形态（全字符串值
            // 的 JSON 对象）→ 经加载器解析（共享客户端拉取 + 进程缓存 +
            // 逐条降级台账登记），eval 拼接脚本；非 URL 映射形态照旧
            // 走原始 eval 级联
            let ledger_tag = format!("executor:{source_tag}");
            let is_url_map = crate::host_api::jslib_loader::parse_js_lib_url_map(lib).is_some();
            if is_url_map {
                let resolution = crate::host_api::jslib_loader::resolve_js_lib_url_map_with_status(
                    lib,
                    &ledger_tag,
                    &crate::host_api::jslib_loader::default_js_lib_fetcher,
                );
                js_lib_degraded = resolution.degraded;
                // 逐条拉取失败已在加载器内记台账（降级跳过该条，
                // 仅依赖该 jsLib 的规则受影响）；全失败时脚本为 None，
                // 直接跳过 eval（原始 JSON 非合法 JS，不回退原始级联）
                if let Some(script) = &resolution.script {
                    if let Err(e) = crate::JsEngine::eval(&engine, script) {
                        crate::host_api::capability_ledger::record_jslib_load_failure(
                            &ledger_tag,
                            &e.to_string(),
                        );
                        return Err(format!("jsLib 求值失败: {e}"));
                    }
                }
            } else if let Err(e) = crate::JsEngine::eval(&engine, lib) {
                // 仅对语法错误尝试 Rhino 宽容语法归一化后重试一次（与 engine_cache
                // 缓存路径一致；对齐原版 corejs-Rhino 宽松解析——B 站 jsLib 的
                // let 参数影子重声明、data..item_null 双点笔误等）。
                let recovered = if engine.check_syntax(lib).is_err() {
                    let (normalized, changed) = crate::jslib_normalize::normalize(lib);
                    if changed && crate::JsEngine::eval(&engine, &normalized).is_ok() {
                        eprintln!(
                            "[legado-js] 书源 {source_tag} jsLib 经 Rhino 宽容语法归一化后加载成功（原错误: {e}）"
                        );
                        true
                    } else {
                        false
                    }
                } else {
                    false
                };
                if !recovered {
                    eprintln!("[legado-js] 书源 {source_tag} jsLib 加载失败（带原因上抛）: {e}");
                    crate::host_api::capability_ledger::record_jslib_load_failure(
                        &ledger_tag,
                        &e.to_string(),
                    );
                    return Err(format!("jsLib 求值失败: {e}"));
                }
            }
        }
        if let Some(setup) = setup_script {
            if let Err(e) = crate::JsEngine::eval(&engine, setup) {
                eprintln!("[legado-js] 书源 {source_tag} setup 加载失败（降级继续）: {e}");
            }
        }
        // 批6b/G-06：cookie.clear() 守卫补全——setup/prelude/jsLib 求值全部
        // 完成后执行；cookie 对象已有 clear 或缺失时均 no-op（语义与守卫
        // 详见 quickjs_impl::COOKIE_CLEAR_AUGMENT_JS 文档）。
        if let Err(e) = crate::JsEngine::eval(
            &engine,
            crate::host_api::quickjs_impl::COOKIE_CLEAR_AUGMENT_JS,
        ) {
            eprintln!("[legado-js] 书源 {source_tag} cookie.clear 补全失败（降级继续）: {e}");
        }
        if let Err(e) =
            crate::JsEngine::eval(&engine, crate::host_api::quickjs_impl::RESPONSE_BRIDGE_JS)
        {
            eprintln!("[legado-js] 书源 {source_tag} Response 桥重新注入失败（降级继续）: {e}");
        }
        if let Err(e) =
            crate::JsEngine::eval(&engine, crate::host_api::quickjs_impl::JSOUP_BRIDGE_JS)
        {
            eprintln!("[legado-js] 书源 {source_tag} Jsoup 桥重新注入失败（降级继续）: {e}");
        }
        Ok(())
    })?;
    Ok((engine, js_lib_degraded))
}

impl JsExecutor for QuickJsExecutor {
    fn execute_js(&self, js_code: &str) -> Result<String, String> {
        use std::collections::hash_map::DefaultHasher;
        use std::hash::{Hash, Hasher};
        use std::sync::{Mutex, OnceLock};
        static LEXICAL: OnceLock<Mutex<std::collections::HashSet<u64>>> = OnceLock::new();
        let hash = {
            let mut h = DefaultHasher::new();
            js_code.hash(&mut h);
            h.finish()
        };
        let lexical = LEXICAL.get_or_init(|| Mutex::new(std::collections::HashSet::new()));
        let is_lexical = lexical.lock().map(|s| s.contains(&hash)).unwrap_or(false);
        let run_fresh = || -> Result<String, String> {
            let engine = create_engine_with_js_lib(
                &self.source_tag,
                self.js_lib.as_deref(),
                None,
                self.setup_script.as_deref(),
                None,
            )?;
            crate::host_api::current_source::with_current_source_tag(&self.source_tag, || {
                crate::JsEngine::eval(&engine, js_code).map_err(|e| e.to_string())
            })
        };
        // URL 映射形态 jsLib（值为 URL 的 JSON 对象）一律走 fresh 路径：
        // 缓存路径 `engine_cache::init_engine` 对 jsLib 原样 eval，而映射 JSON
        // 不是合法 JS，会误报「jsLib 求值失败」——B1 硬上抛后该误报会被放大成
        // 整源失败。上游语义是逐条拉取 URL 映射（SharedJsScope.parseJsLibMap），
        // 故映射形态必须交给 fresh 路径的加载器（jslib_loader：拉取 + 进程缓存
        // + 逐条降级台账）。非映射形态仍走缓存路径。
        let js_lib_is_url_map = self
            .js_lib
            .as_deref()
            .map(|lib| crate::host_api::jslib_loader::parse_js_lib_url_map(lib).is_some())
            .unwrap_or(false);
        if is_lexical || js_lib_is_url_map {
            return run_fresh();
        }
        let key = format!("executor:{}", self.source_tag);
        // P3-4：缓存路径的 `get_or_create` 必须与后续 eval 同在书源 tag
        // 护栏内——`init_engine` 构造期会 eval jsLib/setup，其顶层
        // `java.ajax` 需要正确 tag 才能取本源 `global_headers` 并通过 cookie
        // 写侧门控（改前护栏只包住下游 eval，构造期副作用落入「未归属
        // 上下文」）。jsLib 失败上抛的台账查询并入同一闭包，语义不变。
        let result =
            crate::host_api::current_source::with_current_source_tag(&self.source_tag, || {
                let (cached, _, js_lib_ok) = crate::engine_cache::get_or_create(
                    &key,
                    self.js_lib.as_deref(),
                    self.setup_script.as_deref(),
                    None,
                )
                .map_err(|e| e.to_string())?;
                // 缓存引擎构造期 jsLib 求值失败 → 带原因上抛（与 fresh 路径同一语义；
                // 原版 SharedJsScope.evaluateJsLib 失败直接抛）。原因取台账最后错误摘要
                // （engine_cache::init_engine 已登记 `record_jslib_load_failure`）。
                if js_lib_ok == Some(false) {
                    let reason = crate::host_api::capability_ledger::last_jslib_error(&key)
                        .filter(|s| !s.trim().is_empty())
                        .unwrap_or_else(|| "原因未记录（见 capability_ledger）".to_string());
                    return Err(format!("jsLib 求值失败: {reason}"));
                }
                // 先绑定锁结果再匹配：避免尾部临时 `PoisonError<Guard>`
                // 晚于局部变量 `cached` 析构的借用冲突。
                let lock_result = cached.lock();
                match lock_result {
                    Ok(engine) => {
                        crate::JsEngine::eval(&*engine, js_code).map_err(|e| e.to_string())
                    }
                    // P3-1 同源问题：中毒引擎不得用 `into_inner` 复用；使条目
                    // 失效后本次明确失败，下一次调用经 `get_or_create` 重建。
                    Err(_) => {
                        crate::engine_cache::invalidate(&key);
                        Err("JS 引擎锁中毒：该缓存引擎已失效，下次调用将重建（请重试）".to_string())
                    }
                }
            });
        match result {
            Err(e) if e.contains("redeclaration") || e.contains("already declared") => {
                if let Ok(mut set) = lexical.lock() {
                    set.insert(hash);
                }
                run_fresh()
            }
            other => other,
        }
    }

    /// 带 `result` 绑定的执行（上游 AnalyzeUrl.evalJS `bindings["result"]`
    /// 口径）：URL 选项 `{"js": ...}` / bodyJs 在 `result` 中拿到当前 URL。
    /// 非严格 eval 下裸 `result` 标识符经 globalThis 解析，前缀注入等价。
    fn execute_js_with_result(&self, js_code: &str, result_json: &str) -> Result<String, String> {
        let wrapped = format!("globalThis.result = {result_json};\n{js_code}");
        self.execute_js(&wrapped)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 同一 executor 可连续执行多条脚本（每次仍为新引擎）。
    ///
    /// 持进程级缓存串行锁：`execute_js` 经 `engine_cache::get_or_create`
    /// （key `executor:<tag>`）写入**进程级** `STORE`，不持锁会打破
    /// `engine_cache::tests` 中 `clear_for_tests()` → `len_for_tests()` 的
    /// 原子窗口（CI 偶发假红根因）。
    #[test]
    fn test_quickjs_executor_reuse() {
        let _guard = crate::engine_cache::lock_test();
        let executor = QuickJsExecutor::new("reuse_tag");
        let r1 = executor.execute_js("10 * 10").unwrap();
        let r2 = executor.execute_js("100 + 1").unwrap();
        assert_eq!(r1, "100");
        assert_eq!(r2, "101");
    }

    #[test]
    fn test_js_lib_persists_across_independent_executes() {
        let _guard = crate::engine_cache::lock_test();
        crate::engine_cache::clear_for_tests();
        let lib = Some("function persisted(){ return 'ok'; }".to_string());
        let first = QuickJsExecutor::new("persist_tag").with_js_lib(lib.clone());
        let second = QuickJsExecutor::new("persist_tag").with_js_lib(lib);
        assert_eq!(first.execute_js("persisted()").unwrap(), "ok");
        assert_eq!(second.execute_js("persisted()").unwrap(), "ok");
    }

    /// [P5 迁移] 顶层 const 重声明 → 回退每次新建引擎（词法脚本路径）。
    #[test]
    fn test_redeclaration_falls_back_to_fresh_engine() {
        let _guard = crate::engine_cache::lock_test();
        crate::engine_cache::clear_for_tests();
        let executor = QuickJsExecutor::new("redeclaration_tag");
        let script = "const regression_value = 41; regression_value + 1";
        assert_eq!(executor.execute_js(script).unwrap(), "42");
        assert_eq!(executor.execute_js(script).unwrap(), "42");
    }

    /// jsLib 求值失败 → 带原因上抛（对齐原版 SharedJsScope.evaluateJsLib
    /// 失败直接抛，SharedJsScope.kt:251/:258），不得静默降级后由主脚本引用点
    /// 报误导性 `xxx is not defined`（iOS 实机 1/2 号 source 失真的根因链）。
    /// 契约与红绿证据由集成测试 `tests/jslib_failure_visible.rs` 锁定
    /// （覆盖缓存路径 / fresh 路径 / 不使用库函数场景）。
    #[test]
    fn test_valid_jslib_still_loads_and_runs() {
        let _guard = crate::engine_cache::lock_test();
        crate::engine_cache::clear_for_tests();
        let executor = QuickJsExecutor::new("jslib_ok_tag")
            .with_js_lib(Some("function marker(){ return 'ok'; }".to_string()));
        assert_eq!(executor.execute_js("marker()").unwrap(), "ok");
    }

    #[test]
    fn test_completion_value_is_preserved_on_fast_path() {
        let _guard = crate::engine_cache::lock_test();
        crate::engine_cache::clear_for_tests();
        let executor = QuickJsExecutor::new("completion_tag");
        assert_eq!(executor.execute_js("1 + 2").unwrap(), "3");
        assert_eq!(executor.execute_js("var x = 7; result = x").unwrap(), "7");
    }

    #[test]
    fn test_cache_per_source_isolation_and_capacity() {
        let _guard = crate::engine_cache::lock_test();
        crate::engine_cache::clear_for_tests();
        for i in 0..8 {
            let tag = format!("lru_tag_{i}");
            let lib = format!("function marker(){{ return {i}; }}");
            let executor = QuickJsExecutor::new(&tag).with_js_lib(Some(lib));
            assert_eq!(executor.execute_js("marker()").unwrap(), i.to_string());
        }
        let newest = QuickJsExecutor::new("lru_tag_7")
            .with_js_lib(Some("function marker(){ return 7; }".into()));
        assert_eq!(newest.execute_js("marker()").unwrap(), "7");
        let oldest = QuickJsExecutor::new("lru_tag_0")
            .with_js_lib(Some("function marker(){ return 0; }".into()));
        assert_eq!(oldest.execute_js("marker()").unwrap(), "0");
        // 缓存容量不变式：并行套件中其他测试（search/analyzer 的 @js: 执行）会
        // 不持 TEST_LOCK 合法写入同一进程级缓存，故只能断言上限而非精确计数；
        // 驱逐语义（LRU 最旧淘汰）由 legado-js engine_cache 单测锁定。
        assert!(crate::engine_cache::len_for_tests() <= crate::engine_cache::MAX_ENTRIES);
    }

    /// 批6b/G-06：setup 脚本构造的 cookie 对象（无 clear）经引擎
    /// `COOKIE_CLEAR_AUGMENT_JS` 守卫补全后 `cookie.clear` 可用
    /// （source_setup.rs 在 legado-fetcher、非本 crate 文件面——补全脚本
    /// 是书源主链路 cookie.clear 的引擎侧落点）。
    #[test]
    fn test_setup_cookie_gets_clear_augment() {
        let _guard = crate::engine_cache::lock_test();
        crate::engine_cache::clear_for_tests();
        let setup = "globalThis.cookie = { getCookie: function() { return ''; } };".to_string();
        let executor = QuickJsExecutor::new("augment_tag").with_setup_script(Some(setup));
        // 只探测类型不真调用（真调用会清全罐进程级 cookie 存储）
        assert_eq!(
            executor.execute_js("typeof cookie.clear").unwrap(),
            "function"
        );
        assert_eq!(
            executor.execute_js("typeof cookie.getCookie").unwrap(),
            "function"
        );
    }
}
