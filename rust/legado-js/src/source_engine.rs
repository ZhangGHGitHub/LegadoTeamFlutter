//! JS 源执行器
//!
//! 参考 Kotlin 端 `JsSourceEngine.kt`：
//! - 纯 JS 单文件源执行器
//! - 每次调用新建作用域（并发隔离）：绑定 → 挂共享原型 → eval 主脚本 → eval 调用表达式
//! - args 以绑定进 scope，既是函数参数也是环境绑定
//!
//! 未启用 quickjs feature 时仅提供占位结构。

use std::collections::HashMap;

use legado_core::{LegadoError, LegadoResult};

#[cfg(feature = "quickjs")]
use crate::engine::QuickJsEngine;
use crate::engine::{CompiledScript, JsEngine, JsValue, StubJsEngine};
#[cfg(feature = "quickjs")]
use crate::sandbox::SandboxConfig;
use crate::scope::SharedScopeManager;
#[cfg(feature = "quickjs")]
use std::sync::{Arc, Mutex};

/// JS 源执行器配置
#[derive(Debug, Clone)]
pub struct JsSourceConfig {
    /// JS 源的 URL（书源标识）
    pub source_url: String,
    /// 主 JS 脚本内容
    pub main_js: String,
    /// 可选的 jsLib（共享库代码）
    pub js_lib: Option<String>,
    /// 可选的 CryptoJS 注入开关
    pub inject_crypto: bool,
}

impl JsSourceConfig {
    pub fn new(source_url: String, main_js: String) -> Self {
        Self {
            source_url,
            main_js,
            js_lib: None,
            inject_crypto: false,
        }
    }

    pub fn with_js_lib(mut self, js_lib: String) -> Self {
        self.js_lib = Some(js_lib);
        self
    }

    pub fn with_crypto(mut self, inject: bool) -> Self {
        self.inject_crypto = inject;
        self
    }
}

/// 函数调用结果
#[derive(Debug, Clone)]
pub struct CallResult {
    /// 函数是否存在
    pub exists: bool,
    /// 函数返回值（null/undefined → None）
    pub value: Option<String>,
}

impl CallResult {
    pub fn not_found() -> Self {
        Self {
            exists: false,
            value: None,
        }
    }

    pub fn success(value: Option<String>) -> Self {
        Self {
            exists: true,
            value,
        }
    }
}

/// JS 源执行引擎
///
/// 管理一个 JS 源的完整执行生命周期：
/// 1. 编译并缓存主脚本
/// 2. 构建作用域（注入绑定 + 共享原型）
/// 3. 执行函数调用
/// 4. 归一化返回值
///
/// 支持两种引擎持有方式：
/// - 直接持有 `Box<dyn JsEngine>`（stub / with_engine）
/// - 持有进程级引擎缓存（[`crate::engine_cache`]）返回的
///   `Arc<Mutex<QuickJsEngine>>`（`new_quickjs` 池化模式）
pub struct JsSourceEngine {
    /// 源配置
    config: JsSourceConfig,
    /// JS 引擎实例（非池化模式）
    engine: Option<Box<dyn JsEngine>>,
    /// 池化模式下缓存的引擎引用（避免每次调用都查缓存）
    #[cfg(feature = "quickjs")]
    pooled_engine: Option<Arc<Mutex<QuickJsEngine>>>,
    /// 书源标识（用于 Cookie/变量隔离，后续由 HostEnv 承载）
    source_tag: Option<String>,
    /// 共享作用域管理器（外部注入，多源共享）
    scope_manager: Option<SharedScopeManager>,
    /// 脚本编译缓存（函数名 → 编译结果）
    script_cache: HashMap<String, CompiledScript>,
    /// mainJs 是否已经 eval 过（求值缓存标记）
    main_js_loaded: bool,
}

impl JsSourceEngine {
    /// 使用占位引擎创建（未启用 quickjs 时）
    pub fn new_stub(config: JsSourceConfig) -> Self {
        let source_tag = Some(config.source_url.clone());
        Self {
            engine: Some(Box::new(StubJsEngine::new())),
            #[cfg(feature = "quickjs")]
            pooled_engine: None,
            config,
            source_tag,
            scope_manager: None,
            script_cache: HashMap::new(),
            main_js_loaded: false,
        }
    }

    /// 使用 QuickJS 真实引擎创建（启用 quickjs feature 时）
    #[cfg(feature = "quickjs")]
    pub fn new_quickjs(config: JsSourceConfig) -> Result<Self, LegadoError> {
        let cache_key = format!("mainjs:{}:{}", config.source_url, config.main_js);
        // P2-19 后续 #10：构造期绑定本源 tag（与 `call_function` 同款 save/restore
        // 包裹，不改签名）：`init_engine` 构造期 eval jsLib/setup/mainJs 时，顶层
        // 副作用（如 mainJs 顶层 `java.ajax`）须携带本源 JS 宿主 cookie；不绑定
        // 则落入「未归属上下文」，连本源自己的 cookie 也不携带（回归面）。
        // 缓存键含 source_url：命中时 get_or_create 为 no-op，包裹恒正确。
        // 元组顺序为 (engine, main_js_ok, js_lib_ok)（engine_cache.rs:132/160/182）
        let (pooled_engine, main_js_ok, js_lib_ok) =
            crate::host_api::current_source::with_current_source_tag(&config.source_url, || {
                let resolved_js_lib = Self::resolve_configured_js_lib(&config, &cache_key)?;
                crate::engine_cache::get_or_create(
                    &cache_key,
                    resolved_js_lib.as_deref(),
                    None,
                    Some(&config.main_js),
                )
            })?;
        Self::from_pooled_parts(config, &cache_key, pooled_engine, main_js_ok, js_lib_ok)
    }

    /// [审查 B4] 创建批量正文专用的放宽求值预算 QuickJS 引擎（启用 quickjs
    /// feature 时）
    ///
    /// 与 [`Self::new_quickjs`] 的差异：批量脚本一次求值处理整批章节，求值
    /// 预算须随批内章节数放大（调用方按「每章 30s、上限 600s」计算后经
    /// `timeout` 传入，见 `legado-fetcher` 的 `batch_eval_timeout`）；共享
    /// 引擎预算固定为 `SandboxConfig::default`（5s），大章数批量（每批至多
    /// 50 章）直接复用必然超时、整段回退逐章下载。
    ///
    /// 隔离（不影响同时运行的其他任务）：
    /// - 独立缓存键（`mainjs-batch:{sourceUrl}:{mainJs}:{预算秒}`），不触碰
    ///   共享条目（`mainjs:...`）——单章 getContent/搜索等读写链路继续用
    ///   默认预算的共享引擎；
    /// - 预算秒参与缓存键：不同章数的批量各自有稳定条目，避免预算变化
    ///   交替重建同一条目（重建会重放 mainJs 顶层副作用）；
    /// - 预算为**单次求值**口径（QuickJsEngine 每次 eval 前重置），非整批
    ///   总时长；多 `<js>` 段规则每段各享同一预算。
    #[cfg(feature = "quickjs")]
    pub fn new_quickjs_batch(
        config: JsSourceConfig,
        timeout: std::time::Duration,
    ) -> Result<Self, LegadoError> {
        let cache_key = format!(
            "mainjs-batch:{}:{}:{}",
            config.source_url,
            config.main_js,
            timeout.as_secs()
        );
        // 同 new_quickjs：构造期绑定本源 tag（init_engine 构造期顶层副作用
        // 须携带本源 cookie）
        let (pooled_engine, main_js_ok, js_lib_ok) =
            crate::host_api::current_source::with_current_source_tag(&config.source_url, || {
                let resolved_js_lib = Self::resolve_configured_js_lib(&config, &cache_key)?;
                crate::engine_cache::get_or_create_with_timeout(
                    &cache_key,
                    resolved_js_lib.as_deref(),
                    None,
                    Some(&config.main_js),
                    Some(timeout),
                )
            })?;
        Self::from_pooled_parts(config, &cache_key, pooled_engine, main_js_ok, js_lib_ok)
    }

    /// `new_quickjs` / `new_quickjs_batch` 共用的池化构造收尾
    /// （jsLib 失败上抛 + mainJs loaded 标记 + 组装）
    #[cfg(feature = "quickjs")]
    fn from_pooled_parts(
        config: JsSourceConfig,
        cache_key: &str,
        pooled_engine: Arc<Mutex<QuickJsEngine>>,
        main_js_ok: Option<bool>,
        js_lib_ok: Option<bool>,
    ) -> Result<Self, LegadoError> {
        // W2（审查建议项 2，2026-10-06）：构造期 jsLib 求值失败 → 带原因上抛，
        // 与 e73cf37d8f 主链（executor.rs `js_lib_ok == Some(false)` 分支）同口径。
        // 上游 JS 源链同样硬失败：`JsSourceEngine.buildScope` 每次调用经
        // `source.getShareScope()`（BaseSourceExtensions.kt:13-15）→
        // `SharedJsScope.getScope` → `evaluateJsLib`（SharedJsScope.kt:231-258，
        // 无 catch 直接抛）；本构造是 Rust 侧 jsLib 唯一求值点，静默则缺库函数
        // 只会推迟到 mainJs/调用表达式引用点爆 `xxx is not defined`（点位后移、
        // 文案失真——正是 P0-B 修复要消除的形态）。原因取台账最后错误摘要
        //（engine_cache::init_engine 已按本缓存键 record_jslib_load_failure）；
        // jsLib 内容变化会触发缓存条目重建，失败不粘滞（engine_cache.rs:148-161）。
        //
        // 附带纠正：此前解构把第 2/3 位当成了 (js_lib_ok, main_js_status)，
        // 实际顺序是 (main_js_ok, js_lib_ok)——导致 main_js_loaded 由 jsLib
        // 状态驱动（mainJs 构造期失败时反而跳过首次带 bindings 重评，与下方
        // 注释声明的语义相反）。现按真实语义消费（jsLib 失败已在上方上抛，
        // 此处 main_js_loaded 只由 mainJs 状态决定）。
        if js_lib_ok == Some(false) {
            let reason = crate::host_api::capability_ledger::last_jslib_error(cache_key)
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| "原因未记录（见 capability_ledger）".to_string());
            return Err(LegadoError::JsEngine(format!("jsLib 求值失败: {reason}")));
        }
        // 构建时 mainJs eval 失败（如顶层引用注入变量）→ 不标记 loaded，
        // 首次 invoke 走既有带 bindings 重评路径（与旧实现错误语义一致）。
        let main_js_loaded = !matches!(main_js_ok, Some(false));
        let source_tag = Some(config.source_url.clone());
        Ok(Self {
            engine: None,
            pooled_engine: Some(pooled_engine),
            config,
            source_tag,
            scope_manager: None,
            script_cache: HashMap::new(),
            main_js_loaded,
        })
    }

    /// 按配置形态解析书源 jsLib（[`Self::new_quickjs`] / [`Self::new_quickjs_batch`]
    /// 共用；须在 `with_current_source_tag` 护栏内调用）
    #[cfg(feature = "quickjs")]
    fn resolve_configured_js_lib(
        config: &JsSourceConfig,
        cache_key: &str,
    ) -> Result<Option<String>, LegadoError> {
        // P2-5（引擎链审查 2026-11-13）：URL 映射形态 jsLib
        // （`{"crypto":"https://…/crypto-js.min.js"}`）不是合法 JS，
        // 若原样交给 `engine_cache::init_engine` 会被 eval 判为语法
        // 错误 → `js_lib_ok=false` → 本构造函数误报「jsLib 求值失败」。
        // 上游语义（SharedJsScope.parseJsLibMap / evaluateJsLib）是逐条
        // 拉取 URL 后 eval；与 `QuickJsExecutor`（executor.rs run_fresh
        // 分支）同源复用 `jslib_loader`：共享客户端拉取 + 进程缓存 +
        // 逐条失败降级台账。非映射形态保持原样（原始 JS eval 级联）。
        //
        // 降级约定与既有加载器一致：单条失败仅跳过该条并记台账
        // （`record_jslib_load_failure`）——部分失败保留降级（成功条目
        // 仍可用）。**全条失败**见下方 P2-3：不得静默构造无 jsLib 的
        // 引擎，改为带台账原因上抛（对齐上游 evaluateJsLib 失败即抛）。
        match config.js_lib.as_deref() {
            Some(lib) if crate::host_api::jslib_loader::parse_js_lib_url_map(lib).is_some() => {
                let resolution = crate::host_api::jslib_loader::resolve_js_lib_url_map_with_status(
                    lib,
                    cache_key,
                    &crate::host_api::jslib_loader::default_js_lib_fetcher,
                );
                // P2-3（批29 审查，方案 A）：URL 映射**全条**失败时
                // `script == None`。旧实现把 None 交给 engine_cache →
                // 构造成功但不带 jsLib（`js_lib_ok == None`），W2/B1 声明的
                // 「jsLib 失败必须带原因上抛」不生效；失败原因只进进程内
                // 台账（`jslib_load_failures()` 无 FFI 出口），用户仍看到
                // `xxx is not defined`（点位后移、文案失真）。上游
                // `SharedJsScope.evaluateJsLib` 下载失败直接抛
                //（`下载jsLib-…失败`）——全条失败即整源失败，此处对齐；
                // 原因取加载器台账（逐条失败已由 loader 登记）。
                //
                // 批29 回修：`script == None` 不等于「全条失败」——
                // `jsLib: "{}"` 或映射条目全为空值同样得到 None，但没有
                // 任何拉取失败，语义等价于「未配置 jsLib」，此类源此前
                // 可正常构造。仅当 `degraded`（[`JsLibUrlMapResolution`]
                // 契约：至少一条 URL 条目拉取失败）为真且最终无可执行
                // 脚本时才硬失败。
                if resolution.degraded && resolution.script.is_none() {
                    let reason = crate::host_api::capability_ledger::last_jslib_error(cache_key)
                        .filter(|s| !s.trim().is_empty())
                        .unwrap_or_else(|| {
                            "URL 映射 jsLib 无可执行脚本（空映射或条目全为空）".to_string()
                        });
                    return Err(LegadoError::JsEngine(format!("jsLib 加载失败: {reason}")));
                }
                Ok(resolution.script)
            }
            other => Ok(other.map(str::to_string)),
        }
    }

    /// 使用指定沙箱配置的 QuickJS 引擎创建
    #[cfg(feature = "quickjs")]
    pub fn new_quickjs_with_sandbox(
        config: JsSourceConfig,
        sandbox_config: SandboxConfig,
    ) -> Result<Self, legado_core::LegadoError> {
        let engine = QuickJsEngine::new(sandbox_config)?;
        let source_tag = Some(config.source_url.clone());
        Ok(Self {
            engine: Some(Box::new(engine)),
            pooled_engine: None,
            config,
            source_tag,
            scope_manager: None,
            script_cache: HashMap::new(),
            main_js_loaded: false,
        })
    }

    /// 使用指定 JS 引擎创建
    pub fn with_engine(config: JsSourceConfig, engine: Box<dyn JsEngine>) -> Self {
        let source_tag = Some(config.source_url.clone());
        Self {
            engine: Some(engine),
            #[cfg(feature = "quickjs")]
            pooled_engine: None,
            config,
            source_tag,
            scope_manager: None,
            script_cache: HashMap::new(),
            main_js_loaded: false,
        }
    }

    /// 设置共享作用域管理器
    pub fn set_scope_manager(&mut self, manager: SharedScopeManager) {
        self.scope_manager = Some(manager);
    }

    /// 获取源 URL
    pub fn source_url(&self) -> &str {
        &self.config.source_url
    }

    /// 获取书源标识（用于 Cookie/变量隔离）
    pub fn source_tag(&self) -> Option<&str> {
        self.source_tag.as_deref()
    }

    /// 调用 JS 函数并返回结果
    ///
    /// 参考 `JsSourceEngine.callFunction()`
    ///
    /// 流程：
    /// 1. 构建作用域（绑定参数 + 主脚本 eval）
    /// 2. 构造调用表达式 `funcName(arg1, arg2, ...)`
    /// 3. eval 调用表达式
    /// 4. 归一化返回值
    pub fn call_function(
        &mut self,
        name: &str,
        args: &[(&str, JsValue)],
    ) -> LegadoResult<Option<String>> {
        // 绑定当前书源上下文（供 getVerificationCode 等宿主钩子识别书源，
        // 对齐 Kotlin JsExtensions.getSource()），结束后恢复原值
        let tag = self.config.source_url.clone();
        crate::host_api::current_source::with_current_source_tag(&tag, || {
            self.call_function_inner(name, args)
        })
    }

    fn call_function_inner(
        &mut self,
        name: &str,
        args: &[(&str, JsValue)],
    ) -> LegadoResult<Option<String>> {
        if self.config.main_js.is_empty() {
            return Err(LegadoError::JsEngine("mainJs 为空，非 JS 源".to_string()));
        }

        // 构建绑定列表：包含标准绑定 + 用户参数
        let mut bindings: Vec<(&str, JsValue)> =
            vec![("baseUrl", JsValue::String(self.config.source_url.clone()))];
        bindings.extend_from_slice(args);

        // 构造调用表达式
        let call_expr = self.build_call_expression(name, args);

        // 根据引擎持有方式分发执行
        #[cfg(feature = "quickjs")]
        {
            // 克隆 Arc 以释放对 self 的借用
            let pooled_opt = self.pooled_engine.clone();
            if let Some(pooled) = pooled_opt {
                // 池化模式：通过 Arc<Mutex<QuickJsEngine>> 执行。
                // 锁中毒（P3-1）：某次 eval 在持有引擎时 panic，QuickJS Runtime
                // 可能停在未收尾状态（栈/中断标记/GC 句柄不完整）。旧实现用
                // `into_inner` 取回后继续复用，会把半损坏运行时扩散到后续调用。
                // 处置选择：**使共享缓存条目失效 + 本次调用明确失败**。
                // - 不就地重建：`script_cache` 持有旧 Runtime 的编译产物
                //   （rquickjs 句柄与 Runtime 绑定），mainJs 状态也需重放，
                //   就地换引擎需要跨 Runtime 复用句柄，风险高于收益；
                // - panic 已中断本次求值，返回错误是语义诚实的结果；
                // - 条目失效后，下一次 `new_quickjs`/`get_or_create` 会重建
                //   全新引擎，调用链（每次操作新建编排器）可自愈。
                let engine_guard = match pooled.lock() {
                    Ok(guard) => guard,
                    Err(poisoned) => {
                        // 先释放 PoisonError 内的 guard（解锁），再清缓存条目
                        drop(poisoned);
                        let cache_key =
                            format!("mainjs:{}:{}", self.config.source_url, self.config.main_js);
                        crate::engine_cache::invalidate(&cache_key);
                        return Err(LegadoError::JsEngine(
                            "JS 引擎锁中毒：该缓存引擎已失效，下次调用将重建（请重试）".to_string(),
                        ));
                    }
                };

                // 首次调用时 eval 主脚本，后续跳过（mainJs 求值缓存）
                if !self.main_js_loaded {
                    let _ = engine_guard.eval_with_bindings(&self.config.main_js, &bindings)?;
                    self.main_js_loaded = true;
                }

                // 编译并执行调用表达式（内联缓存逻辑避免借用冲突）
                let compiled = if let Some(cached) = self.script_cache.get(&call_expr) {
                    cached.clone()
                } else {
                    let c = engine_guard.compile(&call_expr)?;
                    self.script_cache.insert(call_expr.clone(), c.clone());
                    c
                };
                let result = engine_guard.execute_compiled_with_bindings(&compiled, &bindings)?;

                return Ok(Self::normalize_result(&result));
            }
        }

        // 非池化模式：通过 Box<dyn JsEngine> 执行
        // 首次调用时 eval 主脚本，后续跳过（mainJs 求值缓存）
        if !self.main_js_loaded {
            let engine = self
                .engine
                .as_ref()
                .ok_or_else(|| LegadoError::JsEngine("引擎未初始化".to_string()))?;
            let _ = engine.eval_with_bindings(&self.config.main_js, &bindings)?;
            self.main_js_loaded = true;
        }

        // 编译并执行调用表达式
        let compiled = self.get_or_compile(&call_expr)?;
        let result = {
            let engine = self
                .engine
                .as_ref()
                .ok_or_else(|| LegadoError::JsEngine("引擎未初始化".to_string()))?;
            engine.execute_compiled_with_bindings(&compiled, &bindings)?
        };

        // 归一化结果
        Ok(Self::normalize_result(&result))
    }

    /// 调用可选函数：函数缺失时返回 CallResult::not_found() 而非报错
    ///
    /// 参考 `JsSourceEngine.callFunctionIfExists()`。存在性用 `typeof` 探测：
    /// QuickJS 执行链把异常统一映射为 rquickjs 通用 Display 文案，旧实现按
    /// 「缺少函数」错误串判定恒不命中，会把可选函数缺失误报为引擎错误。
    pub fn call_function_if_exists(
        &mut self,
        name: &str,
        args: &[(&str, JsValue)],
    ) -> LegadoResult<CallResult> {
        let probe = format!("(function () {{ return typeof {name}; }})");
        let exists = matches!(
            self.call_function(&probe, &[]),
            Ok(Some(kind)) if kind == "function"
        );
        if !exists {
            return Ok(CallResult::not_found());
        }
        match self.call_function(name, args) {
            Ok(value) => Ok(CallResult::success(value)),
            Err(e) => Err(e),
        }
    }

    /// 构造 JS 函数调用表达式
    fn build_call_expression(&self, name: &str, args: &[(&str, JsValue)]) -> String {
        let arg_names: Vec<&str> = args.iter().map(|(k, _)| *k).collect();
        format!("{}({})", name, arg_names.join(", "))
    }

    /// 获取或编译脚本（带缓存，非池化模式）
    fn get_or_compile(&mut self, code: &str) -> LegadoResult<CompiledScript> {
        if let Some(cached) = self.script_cache.get(code) {
            return Ok(cached.clone());
        }
        let engine = self
            .engine
            .as_ref()
            .ok_or_else(|| LegadoError::JsEngine("引擎未初始化".to_string()))?;
        let compiled = engine.compile(code)?;
        self.script_cache.insert(code.to_string(), compiled.clone());
        Ok(compiled)
    }

    /// 归一化 JS 返回值
    ///
    /// 参考 `JsSourceEngine.normalizeJsResult()`：
    /// - "null" / "undefined" → None
    /// - 其他字符串 → Some(String)
    pub fn normalize_result(result: &str) -> Option<String> {
        let trimmed = result.trim();
        if trimmed.is_empty() || trimmed == "null" || trimmed == "undefined" {
            None
        } else {
            Some(trimmed.to_string())
        }
    }

    /// 查询 mainJs 是否已经被 eval 过（求值缓存状态）
    pub fn is_main_js_loaded(&self) -> bool {
        self.main_js_loaded
    }

    /// 重置 mainJs 求值缓存状态（强制下次调用重新 eval mainJs）
    pub fn reset_main_js_state(&mut self) {
        self.main_js_loaded = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::engine::{CompiledScript, JsEngine, JsValue};
    use legado_core::LegadoResult;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    /// 测试用引擎：记录 eval 调用次数
    struct CountingEngine {
        eval_count: Arc<AtomicUsize>,
    }

    impl CountingEngine {
        fn new() -> (Self, Arc<AtomicUsize>) {
            let counter = Arc::new(AtomicUsize::new(0));
            (
                Self {
                    eval_count: counter.clone(),
                },
                counter,
            )
        }
    }

    impl JsEngine for CountingEngine {
        fn eval(&self, _code: &str) -> LegadoResult<String> {
            self.eval_count.fetch_add(1, Ordering::SeqCst);
            Ok("ok".to_string())
        }

        fn eval_with_bindings(
            &self,
            _code: &str,
            _bindings: &[(&str, JsValue)],
        ) -> LegadoResult<String> {
            self.eval_count.fetch_add(1, Ordering::SeqCst);
            Ok("ok".to_string())
        }

        fn compile(&self, code: &str) -> LegadoResult<CompiledScript> {
            Ok(CompiledScript::new(code.to_string()))
        }

        fn execute_compiled(&self, _script: &CompiledScript) -> LegadoResult<String> {
            Ok("result".to_string())
        }

        fn execute_compiled_with_bindings(
            &self,
            _script: &CompiledScript,
            _bindings: &[(&str, JsValue)],
        ) -> LegadoResult<String> {
            Ok("result".to_string())
        }
    }

    fn make_test_engine() -> (JsSourceEngine, Arc<AtomicUsize>) {
        let config = JsSourceConfig::new(
            "http://test.com".to_string(),
            "function hello(name) { return 'hi ' + name; }".to_string(),
        );
        let (engine, counter) = CountingEngine::new();
        let source_engine = JsSourceEngine::with_engine(config, Box::new(engine));
        (source_engine, counter)
    }

    #[test]
    fn test_main_js_eval_only_once() {
        let (mut se, counter) = make_test_engine();

        // 第一次调用：eval mainJs + execute call_expr
        let _ = se.call_function("hello", &[("name", JsValue::String("world".to_string()))]);
        assert!(se.is_main_js_loaded());
        let count_after_first = counter.load(Ordering::SeqCst);
        assert_eq!(count_after_first, 1); // mainJs eval 只发生一次

        // 第二次调用：不再 eval mainJs
        let _ = se.call_function("hello", &[("name", JsValue::String("again".to_string()))]);
        let count_after_second = counter.load(Ordering::SeqCst);
        assert_eq!(count_after_second, 1); // 未增加，证明 mainJs 未重新 eval
    }

    #[test]
    fn test_main_js_not_loaded_initially() {
        let (se, _) = make_test_engine();
        assert!(!se.is_main_js_loaded());
    }

    #[test]
    fn test_reset_main_js_state() {
        let (mut se, counter) = make_test_engine();

        let _ = se.call_function("hello", &[("name", JsValue::String("a".to_string()))]);
        assert!(se.is_main_js_loaded());

        // 重置后再次调用应重新 eval mainJs
        se.reset_main_js_state();
        assert!(!se.is_main_js_loaded());

        let _ = se.call_function("hello", &[("name", JsValue::String("b".to_string()))]);
        assert!(se.is_main_js_loaded());
        assert_eq!(counter.load(Ordering::SeqCst), 2); // eval 发生了两次
    }

    #[test]
    fn test_call_function_empty_main_js_error() {
        let config = JsSourceConfig::new("http://test.com".to_string(), "".to_string());
        let mut se = JsSourceEngine::new_stub(config);
        let result = se.call_function("foo", &[]);
        assert!(result.is_err());
    }

    #[test]
    fn test_normalize_result() {
        assert_eq!(JsSourceEngine::normalize_result("null"), None);
        assert_eq!(JsSourceEngine::normalize_result("undefined"), None);
        assert_eq!(JsSourceEngine::normalize_result("  "), None);
        assert_eq!(
            JsSourceEngine::normalize_result("hello"),
            Some("hello".to_string())
        );
        assert_eq!(
            JsSourceEngine::normalize_result(" 42 "),
            Some("42".to_string())
        );
    }

    /// P2-19 后续 #10（2026-09-23 上游同步改写）：`new_quickjs` 构造期 mainJs
    /// 顶层 `java.ajax` 必须携带**请求 URL 属域**的 cookie（上游语义：cookie
    /// 属于域名而非书源，读侧按请求 URL 属域取；P2-19「未归属不携带」收紧已
    /// 随用户裁决取消——书源 tag 绑定不再承载 cookie scope，保留供引擎分桶）。
    ///
    /// 机制：`new_quickjs` → `engine_cache::get_or_create("mainjs:{url}:{mainJs}")`
    /// → `init_engine` 在构造期 eval mainJs（顶层 `java.ajax` 即发起真实请求）。
    /// 请求目标为回环 cookie 记录服务器（P2-17 同款 std TcpListener 模式）；
    /// 回环域名键（127.0.0.1，IP 自键）与 network.rs 回环用例共享，须持
    /// `cookie_store::COOKIE_STORE_TEST_LOCK` 串行；缓存键含随机端口，用例间不串扰。
    ///
    /// 同时持 [`crate::engine_cache::TEST_LOCK`]：本用例经 `get_or_create` 写入
    /// 进程级缓存，不持锁会打破 `engine_cache::tests` 的清空→断言原子窗口。
    /// 锁序固定为「缓存锁 → cookie 锁」（仓内无反向获取点，无死锁风险）。
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_p219_new_quickjs_construction_carries_request_domain_cookie() {
        use crate::host_api::cookie_store;
        use std::io::{Read, Write};
        use std::sync::Mutex;

        let _cache_guard = crate::engine_cache::lock_test();
        // 回环域名键（127.0.0.1）为进程级共享键，与 network.rs 回环用例串行
        let _lock = cookie_store::lock_cookie_store_test();

        // 回环 cookie 记录服务器：记录收到的 Cookie 请求头（忽略请求 body）
        let seen: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
        let addr = listener.local_addr().expect("local_addr");
        let seen_srv = seen.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming().take(2) {
                let Ok(mut sock) = stream else { continue };
                let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    if sock.read_exact(&mut byte).is_err() {
                        break;
                    }
                    head.push(byte[0]);
                    if head.len() > 65_536 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head);
                let cookie = head_str.lines().find_map(|line| {
                    let (name, value) = line.split_once(':')?;
                    name.trim()
                        .eq_ignore_ascii_case("cookie")
                        .then(|| value.trim().to_string())
                });
                *seen_srv.lock().unwrap() = cookie;
                let body = r#"{"ok":1}"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = sock.write_all(resp.as_bytes());
            }
        });

        // 书源上下文仍传入（引擎分桶 / 缓存键），cookie 取用不再按 tag
        const TAG: &str = "https://p219-mainjs.example.com/";
        // 上游同步：cookie 键 = 请求 URL 归一域名键（回环 IP 自键 127.0.0.1）
        let echo_url = format!("http://{addr}/echo");
        cookie_store::clear_cookies(&echo_url);
        cookie_store::set_cookie(&echo_url, "p219_mainjs_token", "mainjs-val-4a7b");

        // mainJs 顶层 `java.ajax`（入参为 JSON 字符串——java.ajax 桥接签名
        // 为 (options: String)，形态与 network.rs p219 用例一致）
        let main_js = format!(
            r#"java.ajax('{{"url":"{echo_url}"}}');
function search(q) {{ return q; }}"#
        );
        let config = JsSourceConfig::new(TAG.to_string(), main_js);
        let _engine = JsSourceEngine::new_quickjs(config).expect("new_quickjs 构造");

        let got = seen.lock().unwrap().clone();
        assert!(
            got.as_deref()
                .unwrap_or_default()
                .contains("p219_mainjs_token=mainjs-val-4a7b"),
            "构造期 mainJs 顶层 ajax 必须携带请求 URL 属域（127.0.0.1）cookie，实际 Cookie 头: {got:?}"
        );
        cookie_store::clear_cookies(&echo_url);
        drop(_lock);
    }

    /// P3-1：池化引擎锁中毒（某次 eval 持锁 panic）后不得 `into_inner`
    /// 复用半损坏 Runtime；必须使缓存条目失效并让本次调用明确失败，
    /// 下一次构造经 `get_or_create` 重建全新引擎。
    #[cfg(feature = "quickjs")]
    #[test]
    fn poisoned_pooled_engine_is_invalidated_and_rebuilt() {
        let _guard = crate::engine_cache::TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        crate::engine_cache::clear_for_tests();

        let config = JsSourceConfig::new(
            "p31-poison-source".to_string(),
            "function probe(){ return 'ok'; }".to_string(),
        );
        let mut engine = JsSourceEngine::new_quickjs(config.clone()).expect("首次构造");
        let poisoned = engine.pooled_engine.clone().expect("池化引擎");

        // 在持锁状态下 panic → 互斥量中毒
        let poison_target = poisoned.clone();
        let panicked = std::panic::catch_unwind(move || {
            let _guard = poison_target.lock().unwrap();
            panic!("P3-1 测试：模拟持锁 panic");
        });
        assert!(panicked.is_err(), "必须先制造锁中毒");
        assert!(poisoned.is_poisoned(), "引擎互斥量应处于中毒状态");

        let err = engine
            .call_function("probe", &[])
            .expect_err("中毒引擎不得复用，本次调用必须明确失败");
        assert!(
            err.to_string().contains("锁中毒"),
            "错误须明确指向锁中毒: {err}"
        );

        // 条目已失效：下一次构造必须得到全新引擎（而非中毒句柄）
        let rebuilt = JsSourceEngine::new_quickjs(config).expect("中毒后重构建");
        let fresh = rebuilt.pooled_engine.clone().expect("池化引擎");
        assert!(
            !Arc::ptr_eq(&poisoned, &fresh),
            "中毒条目必须失效并重建全新引擎"
        );
        assert_eq!(
            rebuilt
                .pooled_engine
                .as_ref()
                .unwrap()
                .lock()
                .unwrap()
                .eval("probe()")
                .unwrap(),
            "ok"
        );
    }

    /// W2 附带纠正（2026-10-06）：`engine_cache::get_or_create` 元组为
    /// `(engine, main_js_ok, js_lib_ok)`，旧解构错位导致 `main_js_loaded`
    /// 实际由 jsLib 状态驱动——构造期 mainJs 失败（如顶层引用仅调用期注入
    /// 的绑定）时反而跳过首次带 bindings 重评。现按真实语义消费：
    /// mainJs 构造期失败 → 不标记 loaded → 首次 call_function 重评后可用。
    #[cfg(feature = "quickjs")]
    #[test]
    fn construction_main_js_failure_retries_with_bindings_on_first_call() {
        let _guard = crate::engine_cache::TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        crate::engine_cache::clear_for_tests();
        // 顶层引用 baseUrl：构造期无 bindings 必失败；调用期 bindings 注入
        // baseUrl=source_url，重评可恢复（旧行为会跳过重评 → search 未定义）
        let config = JsSourceConfig::new(
            "w2-mainjs-retry".to_string(),
            "var __top = baseUrl;\nfunction search(){ return __top; }".to_string(),
        );
        let mut engine = JsSourceEngine::new_quickjs(config).expect("jsLib 为空，不受 W2 上抛影响");
        assert!(
            !engine.is_main_js_loaded(),
            "构造期 mainJs 求值失败必须不标记 loaded（带 bindings 重评路径）"
        );
        let out = engine
            .call_function("search", &[])
            .expect("首次调用应带 bindings 重评 mainJs");
        assert_eq!(out.as_deref(), Some("w2-mainjs-retry"));
    }

    /// [审查 B4] 批量专用引擎：传入预算按引擎生效（小预算中断长脚本），
    /// 且用独立缓存键——批量条目建立后，共享引擎（同配置）仍按默认预算
    /// 可用，不受批量小预算影响（隔离：不影响同时运行的其他任务）
    #[cfg(feature = "quickjs")]
    #[test]
    fn batch_engine_enforces_own_timeout_and_keeps_shared_entry_isolated() {
        let _guard = crate::engine_cache::TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        crate::engine_cache::clear_for_tests();

        // 忙等 ~400ms 脚本：超小预算（100ms）→ 中断；低于共享默认预算（5s）→ 通过
        let config = JsSourceConfig::new(
            "b4-batch-timeout-source".to_string(),
            "function getContentBatch() {\n\
             var t0 = Date.now();\n\
             while (Date.now() - t0 < 400) {}\n\
             return 'done';\n\
             }"
            .to_string(),
        );

        // 1. 共享引擎（默认预算 5s）：400ms 脚本通过
        let mut shared = JsSourceEngine::new_quickjs(config.clone()).expect("共享引擎构造");
        let out = shared
            .call_function("getContentBatch", &[])
            .expect("400ms 脚本应低于共享引擎默认预算（5s）通过");
        assert_eq!(out.as_deref(), Some("done"));

        // 2. 批量专用引擎（小预算 100ms）：超时中断——预算按引擎生效，
        // 而非共享默认预算。中断证据用「Err + 耗时」双判定而非错误文案：
        // call_function 走 execute_compiled_with_bindings，其错误面是
        // rquickjs 通用文案（「Exception generated by QuickJS」，既有引擎
        // 行为，见 js_source_book.rs call_optional_function 注释），不携带
        // interrupted_message 可读文案（中断标志的可读文案目前仅 eval 路径
        // 使用）。脚本自身需忙等 400ms 才可能正常返回，提前结束且返回 Err
        // 即证明被 100ms 预算中断。
        let mut small = JsSourceEngine::new_quickjs_batch(
            config.clone(),
            std::time::Duration::from_millis(100),
        )
        .expect("批量引擎构造（小预算）");
        let started = std::time::Instant::now();
        let err = small
            .call_function("getContentBatch", &[])
            .expect_err("400ms 脚本应在 100ms 预算下被中断");
        let elapsed = started.elapsed();
        assert!(
            elapsed < std::time::Duration::from_millis(350),
            "应被 100ms 预算提前中断（脚本自身时长 400ms），实际耗时: {elapsed:?}"
        );
        assert!(
            matches!(err, LegadoError::JsEngine(_)),
            "中断应上抛为 JsEngine 错误: {err:?}"
        );

        // 3. 共享引擎仍可用（独立缓存键：批量小预算条目不覆盖/重建共享
        // 条目；若实现复用共享键，共享条目会已被 100ms 预算重建，此步
        // 将被中断）
        let out = shared
            .call_function("getContentBatch", &[])
            .expect("共享引擎不应受批量专用小预算影响");
        assert_eq!(out.as_deref(), Some("done"));
    }
}
