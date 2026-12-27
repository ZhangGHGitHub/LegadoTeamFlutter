//! AnalyzeUrl: URL 模板引擎
//!
//! 参考 Kotlin `AnalyzeUrl.kt`，实现完整的 URL 模板解析引擎。
//! 支持：
//! - `{key}` — 简单变量替换
//! - `<key>` — 另一种变量格式（分页列表等）
//! - `${key}` — JS 表达式变量（在此实现中作为变量查找）
//! - `{{expression}}` — 内嵌表达式替换（支持 JS 执行）
//! - `@js:...` / `<js>...</js>` — 内嵌 JS 执行并替换
//! - 分页参数：`{{page}}` / `{page}` / 原版 `<(.*?)>` 页码列表；兼容旧式 `{1}` / `{1,2,3}`
//! - 编码管道：`|urlencode`、`|base64`、`|md5`
//! - POST body 模板：JSON/Form body 中的变量替换
//! - 请求配置提取：`@Header:{key:value}`、`@Body:{json}` 格式
//! - URL 参数解析（method, headers, body, charset, webView, js 等）
//! - 基础 URL 拼接与绝对路径解析
//! - data: URI 解析（base64 编码内容提取）
//! - WebView 请求模式标记（由上层 Flutter 侧处理实际加载）
//! - bookName/title 等内置变量支持
//! - getByteArrayAwait 流式读取（data URI 直接解码）

use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::marker::PhantomData;
use std::rc::Rc;

use base64::Engine;
use md5::{Digest, Md5};
use regex::Regex;

use legado_core::{LegadoError, LegadoResult};

use crate::analyze_rule::JsExecutor;

thread_local! {
    /// 当前 AnalyzeUrl 的请求 URL（对齐上游 `AnalyzeUrl.evalJS` 的
    /// `bindings["java"] = this` 口径：URL 规则 JS 窗口内 `java` 即 AnalyzeUrl
    /// 实例，`java.url` = 其 `url` 字段）。状态机：
    /// - `parse_with_js` 入口置 `Some("")`——上游 `var url = ""`（L104），
    ///   `@js:`/`{{}}` 评估窗口内字段尚未赋值 → `java.url` 为空串；
    /// - URL 选项 `{"js": ...}` 评估前置 `Some(绝对 URL)`——上游在
    ///   `url = getAbsoluteURL(...)`（L235）**之后**才评估选项 js（L274-278）；
    /// - `parse_with_js` 退出恢复进入前的值（通常 `None`）——非 URL 规则窗口
    ///   （source evalJS，上游 java=source）`java.url` 应回退 sourceUrl，不残留
    ///   上一请求；嵌套窗口恢复外层值（由 [`UrlWindowGuard`] 统一收尾）。
    static CURRENT_URL: RefCell<Option<String>> = const { RefCell::new(None) };

    /// URL 规则 JS 窗口内书源经 `java.headerMap.put(k, v)` 写入的请求头
    /// （上游即 AnalyzeUrl 实例的 `headerMap` 字段——写入直接生效于本次
    /// 请求）。宿主桥写入 → `parse_with_js` 在选项 js 评估后统一取走并入
    /// `self.headers`，请求组头（fetch_page）即可见。
    ///
    /// **作用域**：仅在 [`UrlWindowGuard`] 打开的 URL 窗口内累积；窗口外写入
    /// 被 [`push_pending_request_header`] 丢弃（对齐上游「无 AnalyzeUrl 上下文
    /// 即无 headerMap 可写」）。窗口入口/所有退出路径（含 `Err` 与 panic）由
    /// guard 清空，杜绝失败源的头残留进下一源请求（P0-1）。
    static PENDING_REQUEST_HEADERS: RefCell<Vec<(String, String)>> =
        const { RefCell::new(Vec::new()) };

    /// URL 规则窗口嵌套深度：`parse_with_js` 进入 +1、退出（成功/失败/panic）
    /// −1。仅 > 0 时接受 `push_pending_request_header` 写入——jsLib 顶层、
    /// source evalJS、init 等非 URL 窗口的误写在此被拒绝。
    static URL_WINDOW_DEPTH: Cell<usize> = const { Cell::new(0) };
}

/// 读取当前请求 URL（`java.url` 后端；`None` = 非 URL 规则窗口）
pub fn current_url() -> Option<String> {
    CURRENT_URL.with(|c| c.borrow().clone())
}

/// 设置当前请求 URL（仅供 parser 内部状态机与测试使用）
pub fn set_current_url(url: Option<String>) {
    CURRENT_URL.with(|c| *c.borrow_mut() = url);
}

/// 当前线程是否处于 URL 规则窗口内（`parse_with_js` 窗口深度 > 0）
///
/// 宿主桥 [`push_pending_request_header`] 用它做写入门控；`java.headerMapPut`
/// 也用它作为返回值，使脚本能感知「窗口外写入被丢弃、并未生效」。
pub fn is_url_window_open() -> bool {
    URL_WINDOW_DEPTH.with(Cell::get) > 0
}

/// 书源在 URL 规则 JS 窗口写入请求头（`java.headerMap.put` 后端）
///
/// 窗口门控：仅 [`UrlWindowGuard`] 打开的 URL 窗口内接受写入；jsLib 顶层、
/// source evalJS、`init` 等窗口外调用直接丢弃并告警（只打印键名，不打印值，
/// 避免凭据落日志）。这样即使书源在非 URL 上下文误调 `java.headerMap.put`，
/// 也不会污染下一次任意请求。
///
/// 注：引擎初始化（jsLib/setup 首次求值）也发生在 `parse_with_js` 打开的
/// 窗口内（懒建引擎），故 jsLib 顶层写入会被接受并计入首次请求——详见
/// `QuickJsExecutor::execute_js` 与 `engine_cache::init_engine`；缓存命中后
/// 不再重放 jsLib，写入不会二次生效。
pub fn push_pending_request_header(key: String, value: String) {
    if !is_url_window_open() {
        eprintln!(
            "[legado-parser] 忽略 URL 窗口外的请求头写入（{key}）：仅 @js:/{{{{}}}}/URL 选项 js 窗口内 java.headerMap 有效"
        );
        return;
    }
    PENDING_REQUEST_HEADERS.with(|c| c.borrow_mut().push((key, value)));
}

/// 取走窗口内写入的请求头（`parse_with_js` 收尾并入 AnalyzeUrl.headers）
pub fn take_pending_request_headers() -> Vec<(String, String)> {
    PENDING_REQUEST_HEADERS.with(|c| std::mem::take(&mut *c.borrow_mut()))
}

fn clear_pending_request_headers() {
    PENDING_REQUEST_HEADERS.with(|c| c.borrow_mut().clear());
}

/// URL 规则窗口 RAII 护栏：界定 `java.headerMap` / `java.url` 的作用域。
///
/// # 为什么必须 RAII（P0-1 根因）
///
/// 旧实现只在 `parse_with_js` 的**成功路径** `take` pending 并手动
/// `set_current_url(None)`；两条 `Err` 路径（URL 模板 JS 失败、`Self::parse`
/// 失败）提前 `return Err` 漏清，panic 路径更无处可清。于是书源 A 在
/// `@js:` 中写入 `Authorization` 后脚本报错，头会残留在线程局部队列，被同一
/// tokio blocking 线程随后处理的**任意书源 B** 成功收尾时并入请求——跨源
/// 认证头/签名头外发。散点复位不可靠（新增退出路径必然再漏），故改为
/// 「构造即开启、`Drop` 必收尾」的单一护栏。
///
/// # 语义
///
/// - [`Self::begin`]：根窗口入口先丢弃窗口外陈值（防御历史残留）；嵌套
///   窗口则快照外层 pending，保证内层不吞/不污染外层（LIFO 恢复）；
/// - [`Self::finish`]：成功路径显式取走本窗口请求头并复位；
/// - [`Drop`]：未 `finish` 的退出（`Err`/panic）清空本窗口 pending 并复位
///   `CURRENT_URL`（恢复进入前的值，嵌套时即外层值）。
///
/// 当前仓内不存在「URL 窗口 JS 内再次触发 `parse_with_js`」的生产调用路径
/// （`legado-js` 宿主 API 只做网络/存储，不回调 parser），嵌套支持为防御性
/// 设计；见模块测试 `test_nested_url_window_headers_are_isolated`。
///
/// # 线程亲和（P3-1）
///
/// 收尾（[`Drop`]）改写的 `CURRENT_URL` / `PENDING_REQUEST_HEADERS` /
/// `URL_WINDOW_DEPTH` 都是**调用线程**的 thread-local。若 guard 被跨线程
/// 移动后在另一线程 Drop，会清空/篡改那一线程的窗口状态（污染他源请求）。
/// 因此用 `PhantomData<Rc<()>>` 让 `UrlWindowGuard` 在编译期 `!Send`
/// （同时 `!Sync`；guard 本就不应共享）。`begin` 保持 `pub`——仓内
/// `legado-ffi` 集成测试用它模拟窗口，改成 `pub(crate)` 会破坏既有测试。
#[doc(hidden)]
pub struct UrlWindowGuard {
    /// 进入窗口前的 `CURRENT_URL`（嵌套时为外层窗口值）
    saved_url: Option<String>,
    /// 嵌套窗口：外层已收集的请求头快照；根窗口为 `None`
    saved_outer_pending: Option<Vec<(String, String)>>,
    /// 成功路径调用过 [`Self::finish`] 后置真，`Drop` 不再重复复位
    finished: bool,
    /// `Rc` 为 `!Send`，借 `PhantomData` 传递线程亲和标记（不占空间）
    _not_send: PhantomData<Rc<()>>,
}

impl UrlWindowGuard {
    /// 开启一个 URL 规则窗口（`parse_with_js` 内部使用；宿主桥测试可借此
    /// 模拟窗口状态，生产代码不应直接调用）
    #[doc(hidden)]
    pub fn begin() -> Self {
        let depth = URL_WINDOW_DEPTH.with(Cell::get);
        let saved_outer_pending = if depth == 0 {
            // 根窗口入口：窗口外写入已被 push 门控拒绝，理论上必为空；
            // 这里仍显式丢弃陈值（防旧版本/异常路径遗留，入口一次性清空，
            // 绝不把上一次失败调用的头带进本次请求）。
            let stale = take_pending_request_headers();
            if !stale.is_empty() {
                eprintln!(
                    "[legado-parser] URL 窗口入口丢弃 {} 条残留请求头（防跨源泄漏）",
                    stale.len()
                );
            }
            None
        } else {
            // 嵌套窗口：快照外层 pending 并清空本层，退出时恢复——内层
            // 请求头只并入内层请求，外层继续累积自己的头。
            Some(take_pending_request_headers())
        };
        let saved_url = current_url();
        URL_WINDOW_DEPTH.with(|d| d.set(depth + 1));
        Self {
            saved_url,
            saved_outer_pending,
            finished: false,
            _not_send: PhantomData,
        }
    }

    /// 成功收尾：取走本窗口请求头，复位状态机并恢复外层快照
    fn finish(mut self) -> Vec<(String, String)> {
        self.finished = true;
        let headers = take_pending_request_headers();
        self.restore();
        headers
    }

    /// 收尾公共部分：清本层残留 → 恢复外层快照 → 恢复 `CURRENT_URL` → 深度 −1
    fn restore(&self) {
        clear_pending_request_headers();
        if let Some(outer) = &self.saved_outer_pending {
            PENDING_REQUEST_HEADERS.with(|c| *c.borrow_mut() = outer.clone());
        }
        set_current_url(self.saved_url.clone());
        URL_WINDOW_DEPTH.with(|d| d.set(d.get().saturating_sub(1)));
    }
}

impl Drop for UrlWindowGuard {
    fn drop(&mut self) {
        if !self.finished {
            self.restore();
        }
    }
}

/// HTTP 请求方法
#[derive(Debug, Clone, PartialEq)]
pub enum RequestMethod {
    Get,
    Post,
    Head,
}

/// URL 配置选项（从 URL 尾部 JSON 中解析）
#[derive(Debug, Clone, Default)]
pub struct UrlOption {
    pub method: Option<RequestMethod>,
    pub headers: HashMap<String, String>,
    pub body: Option<String>,
    pub charset: Option<String>,
    pub content_type: Option<String>,
    pub response_type: Option<String>,
    pub retry: u32,
    pub timeout: Option<u64>,
    pub proxy: Option<String>,
    pub follow_redirects: Option<bool>,
    /// 是否使用 WebView 加载（由 Flutter 侧处理）
    pub use_web_view: bool,
    /// WebView 中执行的 JS 脚本
    pub web_js: Option<String>,
    /// WebView 等待页面加载完毕的延迟时间（毫秒）
    pub web_view_delay_time: u64,
    /// 解析完 URL 参数时执行的 JS（执行结果赋值给 url）
    pub js: Option<String>,
    /// 得到访问结果后执行的 JS（对结果进行二次处理，返回为 body）
    pub body_js: Option<String>,
    /// 自定义域名 IP
    pub dns_ip: Option<String>,
    /// 服务器 ID
    pub server_id: Option<i64>,
}

/// data: URI 解析结果
#[derive(Debug, Clone, PartialEq)]
pub struct DataUriContent {
    /// MIME 类型（如 text/html, image/png）
    pub mime_type: String,
    /// 字符集（如 utf-8），默认 utf-8
    pub charset: String,
    /// 是否为 base64 编码
    pub is_base64: bool,
    /// 解码后的原始内容字节
    pub data: Vec<u8>,
}

/// 模板上下文：提供 bookName/title 等内置变量
#[derive(Debug, Clone, Default)]
pub struct TemplateContext {
    /// 书名
    pub book_name: Option<String>,
    /// 章节标题
    pub title: Option<String>,
    /// 作者
    pub author: Option<String>,
    /// 额外变量
    pub extra: HashMap<String, String>,
}

/// URL 分析器
pub struct AnalyzeUrl {
    /// 原始 URL 规则
    rule_url: String,
    /// 处理后的最终 URL
    url: String,
    /// 基础 URL
    base_url: String,
    /// URL 不含查询参数的部分
    url_no_query: String,
    /// HTTP 方法
    method: RequestMethod,
    /// 请求头
    headers: HashMap<String, String>,
    /// 请求体
    body: Option<String>,
    /// 字符集
    charset: Option<String>,
    /// 内容类型
    content_type: Option<String>,
    /// 重试次数
    retry: u32,
    /// 超时（毫秒）
    timeout: Option<u64>,
    /// 代理
    proxy: Option<String>,
    /// 是否跟随重定向
    follow_redirects: Option<bool>,
    /// 查询参数
    query_params: HashMap<String, String>,
    /// 编码后的表单数据（POST form body）
    encoded_form: Option<String>,
    /// 编码后的查询字符串
    encoded_query: Option<String>,
    /// 是否使用 WebView 加载
    use_web_view: bool,
    /// WebView 中执行的 JS 脚本
    web_js: Option<String>,
    /// WebView 等待延迟时间（毫秒）
    web_view_delay_time: u64,
    /// 解析完 URL 后执行的 JS（结果赋值给 url）
    url_js: Option<String>,
    /// 得到访问结果后执行的 JS（对 body 二次处理）
    body_js: Option<String>,
    /// 自定义域名 IP
    dns_ip: Option<String>,
    /// 服务器 ID
    server_id: Option<i64>,
    /// 响应类型（如 hex 表示返回十六进制编码）
    response_type: Option<String>,
    /// 搜索关键字（上游 `AnalyzeUrl` 构造参数 `key`——`evalJS` 绑定 `key`；
    /// 搜索路径有值（WebBook.kt:68-75），详情/目录/正文路径为 null）
    key: Option<String>,
    /// 页码（上游 `AnalyzeUrl` 构造参数 `page`——`evalJS` 绑定 `page`；
    /// 原始字符串，可解析为整数时按数字渲染；搜索（key+page）/发现（page）
    /// 路径有值，其余为 null）
    page: Option<String>,
}

impl AnalyzeUrl {
    /// 创建 URL 分析器（兼容旧 API）
    ///
    /// # 参数
    /// - `m_url`: URL 模板规则
    /// - `key`: 搜索关键字（可选）
    /// - `page`: 页码（可选，从1开始）
    /// - `base_url`: 基础 URL
    /// - `header_map`: 初始请求头
    pub fn new(
        m_url: &str,
        key: Option<&str>,
        page: Option<u32>,
        base_url: &str,
        header_map: Option<HashMap<String, String>>,
    ) -> Self {
        let mut instance = Self {
            rule_url: m_url.to_string(),
            url: String::new(),
            base_url: base_url.to_string(),
            url_no_query: String::new(),
            method: RequestMethod::Get,
            headers: header_map.unwrap_or_default(),
            body: None,
            charset: None,
            content_type: None,
            retry: 0,
            timeout: None,
            proxy: None,
            follow_redirects: None,
            query_params: HashMap::new(),
            encoded_form: None,
            encoded_query: None,
            use_web_view: false,
            web_js: None,
            web_view_delay_time: 0,
            url_js: None,
            body_js: None,
            dns_ip: None,
            server_id: None,
            response_type: None,
            // P3-3（对齐上游 evalJS 绑定）：构造参数 key/page 留存为脚本绑定值
            // （page 为 u32 → 字符串，eval_body_js 按整数渲染为数字）
            key: key.map(|k| k.to_string()),
            page: page.map(|p| p.to_string()),
        };

        instance.init_url(key, page);
        instance
    }

    /// 解析 URL 模板，替换变量（新 API）
    ///
    /// # 参数
    /// - `template`: URL 模板字符串
    /// - `variables`: 变量映射表
    /// - `page`: 页码（从1开始）
    pub fn parse(
        template: &str,
        variables: &HashMap<String, String>,
        page: i32,
    ) -> LegadoResult<Self> {
        // 对齐原版 AnalyzeUrl(baseUrl=书源 URL)：相对 searchUrl
        // （如 `/search?q={{key}}`、`statics/search.aspx?...`）必须拼到书源域名。
        // 变量 `baseUrl` 由 build_search_url 注入；缺省时保持空（绝对 URL 不受影响）。
        // 此前 base_url 恒空 → 相对路径原样发出 → 图片源约半数搜索空结果。— Reasonix
        let base_url = variables.get("baseUrl").cloned().unwrap_or_default();

        // P3-3（对齐上游 evalJS 的 key/page 绑定，AnalyzeUrl.kt:401-402）：
        // key/page 是上游构造参数——搜索（WebBook.kt:68-75 传 key+page）、
        // 发现（WebBook.kt:142-149 传 page）有值；详情/目录/正文不传（null）。
        // 我方搜索/发现路径经 js_adapter（build_search_url_with_setup /
        // build_explore_url_with_setup）向变量表注入对应键，故从**原始变量表**
        // 捕获——必须先于下方 page 合并，避免详情/目录/正文路径（parse 的
        // page 参数=1 仅用于页码列表替换）被误绑定 page=1。
        let key_binding = variables
            .get("key")
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string());
        let page_binding = variables
            .get("page")
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string());

        // 确保 {{page}} 在 replace_inner_expressions 阶段可解析（对齐原版 bindings["page"]）
        let owned_vars;
        let variables = if page > 0 && !variables.contains_key("page") {
            let mut merged = variables.clone();
            merged.insert("page".to_string(), page.to_string());
            owned_vars = merged;
            &owned_vars
        } else {
            variables
        };

        let mut instance = Self {
            rule_url: template.to_string(),
            url: String::new(),
            base_url,
            url_no_query: String::new(),
            method: RequestMethod::Get,
            headers: HashMap::new(),
            body: None,
            charset: None,
            content_type: None,
            retry: 0,
            timeout: None,
            proxy: None,
            follow_redirects: None,
            query_params: HashMap::new(),
            encoded_form: None,
            encoded_query: None,
            use_web_view: false,
            web_js: None,
            web_view_delay_time: 0,
            url_js: None,
            body_js: None,
            dns_ip: None,
            server_id: None,
            response_type: None,
            key: key_binding,
            page: page_binding,
        };

        // 1. 提取 @Header 和 @Body 配置
        let (rule, extracted_headers, extracted_body) = Self::extract_config(&instance.rule_url);
        instance.rule_url = rule;
        instance.headers.extend(extracted_headers);
        if extracted_body.is_some() {
            instance.body = extracted_body;
        }

        // 2. 替换 {{expression}} 内嵌表达式
        instance.rule_url = Self::replace_inner_expressions(&instance.rule_url, variables);

        // 3. 替换 ${key} 变量
        instance.rule_url = Self::replace_dollar_vars(&instance.rule_url, variables);

        // 4. 替换 {key} 变量（含管道）
        instance.rule_url = Self::replace_brace_vars(&instance.rule_url, variables);

        // 5. 替换 <key> 变量（data: URI 载荷可含 HTML 标签，须豁免）
        if !Self::is_data_uri_rule(&instance.rule_url) {
            instance.rule_url = Self::replace_angle_vars(&instance.rule_url, variables);
        }

        // 6. 替换分页参数（data: URI 同理豁免 `<...>` 页码列表语义）
        if page > 0 && !Self::is_data_uri_rule(&instance.rule_url) {
            instance.replace_page(page as u32);
        }

        // 7. 替换 body 中的变量
        if let Some(ref body) = instance.body {
            let body = Self::replace_body_vars(body, variables);
            instance.body = Some(body);
        }

        // 8. 解析 URL 和选项
        instance.analyze_url();

        Ok(instance)
    }

    /// 初始化 URL：替换参数 → 解析 URL → 解析选项
    ///
    /// 对齐原版 `AnalyzeUrl.initUrl`：先处理 `{{key}}`/`{{page}}`，再处理 `<...>` 页码列表。
    /// 发现页（explore）走本路径，必须正确展开 `/list1/{{page}}.html`。
    fn init_url(&mut self, key: Option<&str>, page: Option<u32>) {
        // 0. 提取 @Header 和 @Body 配置
        let (rule, extracted_headers, extracted_body) = Self::extract_config(&self.rule_url);
        self.rule_url = rule;
        self.headers.extend(extracted_headers);
        if extracted_body.is_some() {
            self.body = extracted_body;
        }

        // 1. 替换关键字（`{{key}}` 须先于可能的 `{key}` 扩展）
        if let Some(k) = key {
            self.rule_url = self.rule_url.replace("{{key}}", k);
            self.rule_url = self.rule_url.replace("searchKey", k);
            self.rule_url = self.rule_url.replace("{key}", k);
        }

        // 2. 替换页码（含 {{page}} / 页码列表 / {page}）
        if let Some(p) = page {
            if !Self::is_data_uri_rule(&self.rule_url) {
                self.replace_page(p);
            }
        }

        // 3. 解析 URL 和选项
        self.analyze_url();
    }

    // ========== 变量替换 ==========

    /// 替换 `{key}` 和 `{key|pipe}` 变量
    fn replace_brace_vars(template: &str, variables: &HashMap<String, String>) -> String {
        let re = Regex::new(r"\{([a-zA-Z_][a-zA-Z0-9_]*)(\|[^}]+)?\}").unwrap();
        re.replace_all(template, |caps: &regex::Captures| {
            let key = &caps[1];
            let pipes_str = caps.get(2).map_or("", |m| m.as_str());
            let value = variables.get(key).cloned().unwrap_or_default();

            if pipes_str.is_empty() {
                value
            } else {
                let pipes: Vec<&str> = pipes_str
                    .trim_start_matches('|')
                    .split('|')
                    .map(|s| s.trim())
                    .collect();
                Self::apply_pipes(&value, &pipes)
            }
        })
        .to_string()
    }

    /// 替换 `<key>` 角度括号变量
    fn replace_angle_vars(template: &str, variables: &HashMap<String, String>) -> String {
        // 注意：只替换单个单词形式的 <key>，不匹配分页列表 <page,N1,N2,...>
        let re = Regex::new(r"<([a-zA-Z_][a-zA-Z0-9_]*)>").unwrap();
        re.replace_all(template, |caps: &regex::Captures| {
            let key = &caps[1];
            variables.get(key).cloned().unwrap_or_default()
        })
        .to_string()
    }

    /// 替换 `${key}` 美元符号变量
    fn replace_dollar_vars(template: &str, variables: &HashMap<String, String>) -> String {
        let re = Regex::new(r"\$\{([a-zA-Z_][a-zA-Z0-9_.]*)\}").unwrap();
        re.replace_all(template, |caps: &regex::Captures| {
            let key = &caps[1];
            variables.get(key).cloned().unwrap_or_default()
        })
        .to_string()
    }

    /// 替换 `{{expression}}` 内嵌表达式
    ///
    /// 对于简单变量名直接替换，对于复杂表达式保留原样（需要 JS 引擎）。
    fn replace_inner_expressions(template: &str, variables: &HashMap<String, String>) -> String {
        if !template.contains("{{") || !template.contains("}}") {
            return template.to_string();
        }

        let re = Regex::new(r"(?s)\{\{(.+?)\}\}").unwrap();
        re.replace_all(template, |caps: &regex::Captures| {
            let expr = caps[1].trim();
            // 简单变量名直接替换
            if expr
                .chars()
                .all(|c| c.is_alphanumeric() || c == '_' || c == '.')
            {
                variables.get(expr).cloned().unwrap_or_default()
            } else {
                // 复杂表达式：尝试作为变量名查找
                variables
                    .get(expr)
                    .cloned()
                    .unwrap_or_else(|| caps[0].to_string())
            }
        })
        .to_string()
    }

    /// 替换 body 中的变量
    fn replace_body_vars(body: &str, variables: &HashMap<String, String>) -> String {
        let mut result = body.to_string();
        // 替换 {key} 变量
        result = Self::replace_brace_vars(&result, variables);
        // 替换 ${key} 变量
        result = Self::replace_dollar_vars(&result, variables);
        // 替换 {{expression}}
        result = Self::replace_inner_expressions(&result, variables);
        result
    }

    // ========== 分页参数 ==========

    /// 替换页码参数，对齐原版 `AnalyzeUrl.replaceKeyPageJs` 中的 page 段：
    /// 1. 先展开 `{{page}}`（禁止用 `{page}` 子串误伤，否则 `{{page}}`→`{1}`）
    /// 2. 再按原版 `pagePattern = <(.*?)>` 做页码列表选取
    /// 3. 兼容未迁移旧源的 `{1}` / `{1,2,3}` 花括号页码列表
    /// 4. 最后替换独立 `{page}`
    fn replace_page(&mut self, page: u32) {
        let page_str = page.to_string();
        let mut rule = self.rule_url.clone();

        // 1. {{page}} 必须先于 {page}，否则 "{{page}}".replace("{page}","1") → "{1}"
        rule = rule.replace("{{page}}", &page_str);

        // 2. 原版角度括号页码列表 <a,b,c> / <1> / <,2.html>
        rule = Self::replace_page_list_angle(&rule, page);

        // 3. 旧式花括号页码列表 {1} / {1,2,3} / {index.html,p2.html}
        //    （不含 {page} 字母键；{page,a,b} 亦按列表处理）
        rule = Self::replace_page_list_brace(&rule, page);

        // 4. 独立 {page}（此时 {{page}} 已消除，可安全替换）
        rule = rule.replace("{page}", &page_str);

        self.rule_url = rule;
    }

    /// 按页码从逗号列表取值（对齐原版：`page < size` 用 `pages[page-1]`，否则用 last）
    fn pick_page_list_value(pages: &[&str], page: u32) -> String {
        if pages.is_empty() {
            return String::new();
        }
        let page_idx = page as usize;
        let value = if page_idx > 0 && page_idx < pages.len() {
            pages[page_idx - 1]
        } else {
            pages[pages.len() - 1]
        };
        value.trim().to_string()
    }

    /// 替换原版 `<(.*?)>` 角度括号分页列表
    fn replace_page_list_angle(rule: &str, page: u32) -> String {
        let re = Regex::new(r"<([^<>]*)>").unwrap();
        re.replace_all(rule, |caps: &regex::Captures| {
            let pages: Vec<&str> = caps[1].split(',').collect();
            Self::pick_page_list_value(&pages, page)
        })
        .to_string()
    }

    /// 替换花括号页码列表：
    /// - `{page,a,b,c}`：`page,` 为标记前缀，按页码从 a,b,c 取值（历史扩展）
    /// - `{1}` / `{1,2,3}`：旧源未迁移形态（导入后原版会变成 `<1>` / `<1,2,3>`）
    fn replace_page_list_brace(rule: &str, page: u32) -> String {
        // `{page,a,b,c}` 标记前缀列表
        let re_marked = Regex::new(r"\{page,([^}]*)\}").unwrap();
        let result = re_marked
            .replace_all(rule, |caps: &regex::Captures| {
                let pages: Vec<&str> = caps[1].split(',').collect();
                Self::pick_page_list_value(&pages, page)
            })
            .to_string();

        // 旧式 `{1}` / `{1,2,3}`（以数字开头的列表）
        let re_numeric = Regex::new(r"\{(\d+(?:\s*,\s*[^}]*)?)\}").unwrap();
        re_numeric
            .replace_all(&result, |caps: &regex::Captures| {
                let pages: Vec<&str> = caps[1].split(',').collect();
                Self::pick_page_list_value(&pages, page)
            })
            .to_string()
    }

    // ========== 管道编码 ==========

    /// 处理管道编码
    ///
    /// 支持的管道：
    /// - `urlencode` — URL 编码
    /// - `base64` — Base64 编码
    /// - `md5` — MD5 哈希（32位十六进制）
    pub fn apply_pipes(value: &str, pipes: &[&str]) -> String {
        let mut result = value.to_string();
        for pipe in pipes {
            match pipe.trim() {
                "urlencode" => {
                    result = urlencoding::encode(&result).to_string();
                }
                "base64" => {
                    result = base64::engine::general_purpose::STANDARD.encode(result.as_bytes());
                }
                "md5" => {
                    let mut hasher = Md5::new();
                    hasher.update(result.as_bytes());
                    let hash = hasher.finalize();
                    result = format!("{:x}", hash);
                }
                _ => {
                    // 未知管道，保持不变
                }
            }
        }
        result
    }

    // ========== 配置提取 ==========

    /// 从 URL 中提取 `@Header:{key:value}` 和 `@Body:{json}` 配置
    ///
    /// 返回 (清理后的URL, 提取的headers, 提取的body)
    pub fn extract_config(url: &str) -> (String, HashMap<String, String>, Option<String>) {
        let mut result_url = url.to_string();
        let mut headers = HashMap::new();
        let mut body = None;

        // 提取 @Header:{key:value}
        let header_re = Regex::new(r"@Header:\{([^:}]+):([^}]*)\}").unwrap();
        for caps in header_re.captures_iter(url) {
            let key = caps[1].trim().to_string();
            let value = caps[2].trim().to_string();
            headers.insert(key, value);
        }
        result_url = header_re.replace_all(&result_url, "").to_string();

        // 提取 @Body:{json}
        let body_re = Regex::new(r"@Body:\{(.+)\}").unwrap();
        if let Some(caps) = body_re.captures(&result_url) {
            let json_body = caps[1].to_string();
            body = Some(json_body);
            result_url = body_re.replace_all(&result_url, "").to_string();
        }

        // 清理多余的空格
        result_url = result_url.trim().to_string();

        (result_url, headers, body)
    }

    // ========== URL 解析 ==========

    /// 解析 URL 和选项
    fn analyze_url(&mut self) {
        let rule_url = self.rule_url.trim().to_string();

        // 尝试从 URL 尾部分离 JSON 选项
        let (url_part, option_part) = Self::split_url_option(&rule_url);

        // 拼接绝对 URL
        self.url = Self::get_absolute_url(&self.base_url, &url_part);
        // 书源 `#tag` 唯一后缀：JS `getKey()+path` 易把 path/query 拼进 fragment
        self.url = Self::normalize_book_source_tag_url(&self.url);
        self.url_no_query = self.url.clone();

        // 解析 JSON 选项
        if let Some(opt_str) = option_part {
            if let Ok(option) = Self::parse_url_option(&opt_str) {
                self.apply_option(option);
            }
        }

        // 提取 proxy from headers
        if let Some(proxy) = self.headers.remove("proxy") {
            self.proxy = Some(proxy);
        }

        // 处理查询参数
        match self.method {
            RequestMethod::Post => {
                // POST: 处理 body
                if let Some(ref body) = self.body.clone() {
                    let is_json = body.trim().starts_with('{') || body.trim().starts_with('[');
                    let is_xml = body.trim().starts_with("<?xml") || body.trim().starts_with('<');
                    let has_content_type = self.headers.contains_key("Content-Type")
                        || self.headers.contains_key("content-type");
                    if !is_json && !is_xml && !has_content_type {
                        // Form body: 按 charset 编码参数（对齐原版 encodeParams + postForm）
                        self.encoded_form =
                            Some(Self::encode_form_params(body, self.charset.as_deref()));
                        // 原版 postForm 使用 application/x-www-form-urlencoded
                        self.headers
                            .entry("Content-Type".to_string())
                            .or_insert_with(|| "application/x-www-form-urlencoded".to_string());
                    }
                }
            }
            _ => {
                if let Some(pos) = self.url.find('?') {
                    let query = self.url[pos + 1..].to_string();
                    // 对齐原版 analyzeQuery：charset=gbk 时按 GBK 百分号编码关键词
                    let encoded = Self::encode_query_params(&query, self.charset.as_deref());
                    self.encoded_query = Some(encoded.clone());
                    self.parse_query_params(&query);
                    self.url_no_query = self.url[..pos].to_string();
                    self.url = format!("{}?{}", self.url_no_query, encoded);
                }
            }
        }
    }

    /// 解析查询参数到 HashMap
    fn parse_query_params(&mut self, query: &str) {
        for pair in query.split('&') {
            if let Some(eq_pos) = pair.find('=') {
                let key = &pair[..eq_pos];
                let value = &pair[eq_pos + 1..];
                self.query_params.insert(key.to_string(), value.to_string());
            } else if !pair.is_empty() {
                self.query_params.insert(pair.to_string(), String::new());
            }
        }
    }

    /// 编码表单参数（对齐原版 `URLEncoder.encode(value, charset)`）
    ///
    /// `charset` 为 `gbk`/`GBK`/`gb2312` 等时按该编码百分号编码；缺省/UTF-8 保持原行为。
    /// 空格编码为 `+`（application/x-www-form-urlencoded）。— Reasonix 2026-08-12
    fn encode_form_params(body: &str, charset: Option<&str>) -> String {
        let mut result = String::new();
        for pair in body.split('&') {
            if !result.is_empty() {
                result.push('&');
            }
            if let Some(eq_pos) = pair.find('=') {
                let key = &pair[..eq_pos];
                let value = &pair[eq_pos + 1..];
                result.push_str(&Self::percent_encode_form_component(key, charset));
                result.push('=');
                result.push_str(&Self::percent_encode_form_component(value, charset));
            } else {
                result.push_str(&Self::percent_encode_form_component(pair, charset));
            }
        }
        result
    }

    /// 编码查询参数
    ///
    /// 对齐原版 `analyzeQuery`：
    /// - 已含 `%XX` → 原样
    /// - 指定非 UTF-8 charset → 整段按该编码百分号编码，保留 `&`/`=` 等分隔符
    /// - 否则按 UTF-8 对每个 key/value 分别编码
    fn encode_query_params(query: &str, charset: Option<&str>) -> String {
        // 检查是否已经编码过（包含 %XX 形式）
        if query.contains('%') && Regex::new(r"%[0-9A-Fa-f]{2}").unwrap().is_match(query) {
            return query.to_string();
        }
        if Self::is_non_utf8_charset(charset) {
            return Self::percent_encode_query_whole(query, charset.unwrap());
        }
        // 对每个 key=value 对的 key 和 value 分别编码（UTF-8）
        let mut result = String::new();
        for pair in query.split('&') {
            if !result.is_empty() {
                result.push('&');
            }
            if let Some(eq_pos) = pair.find('=') {
                let key = &pair[..eq_pos];
                let value = &pair[eq_pos + 1..];
                result.push_str(&urlencoding::encode(key));
                result.push('=');
                result.push_str(&urlencoding::encode(value));
            } else {
                result.push_str(&urlencoding::encode(pair));
            }
        }
        result
    }

    fn is_non_utf8_charset(charset: Option<&str>) -> bool {
        match charset.map(|s| s.trim()) {
            None | Some("") => false,
            Some(cs) if cs.eq_ignore_ascii_case("utf-8") || cs.eq_ignore_ascii_case("utf8") => {
                false
            }
            Some(_) => true,
        }
    }

    /// 解析 charset 标签；未知标签回退 UTF-8
    fn encoding_for_label(charset: &str) -> &'static encoding_rs::Encoding {
        encoding_rs::Encoding::for_label(charset.trim().as_bytes()).unwrap_or(encoding_rs::UTF_8)
    }

    /// 判断表单分量是否已经符合原版 encodedForm 规则。
    fn is_encoded_form_component(value: &str) -> bool {
        let bytes = value.as_bytes();
        let mut i = 0;
        while i < bytes.len() {
            match bytes[i] {
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'*' | b'-' | b'.' | b'_' => i += 1,
                b'%' if i + 2 < bytes.len()
                    && bytes[i + 1].is_ascii_hexdigit()
                    && bytes[i + 2].is_ascii_hexdigit() =>
                {
                    i += 3
                }
                _ => return false,
            }
        }
        true
    }

    /// 表单分量编码（对齐 Java `URLEncoder`：字母数字 `.-*_` 原样，空格→`+`，其余 `%XX`）
    fn percent_encode_form_component(value: &str, charset: Option<&str>) -> String {
        // 原版无显式 charset 时逐分量保留已有合法 %HH 编码；苦瓜书盘等
        // 书源 body 自带 %2C/%E6...，重复编码会变成 %252C/%25E6... -> 空结果。
        if charset.is_none() && Self::is_encoded_form_component(value) {
            return value.to_string();
        }
        let enc = match charset {
            Some(cs) if Self::is_non_utf8_charset(Some(cs)) => Self::encoding_for_label(cs),
            _ => encoding_rs::UTF_8,
        };
        if enc == encoding_rs::UTF_8 {
            // 对齐 Java URLEncoder：A-Za-z0-9.*-_ 原样、空格→+；urlencoding::encode
            // 会把 * 编为 %2A，和原版不一致（混合表单分量如 a*b,c 会改变签名）。
            return Self::percent_encode_bytes_form(value.as_bytes());
        }
        let (bytes, _, _) = enc.encode(value);
        Self::percent_encode_bytes_form(&bytes)
    }

    /// 查询整段编码（对齐原版 queryEncoder：保留 `&` `=` 等分隔符）
    fn percent_encode_query_whole(query: &str, charset: &str) -> String {
        let enc = Self::encoding_for_label(charset);
        let (bytes, _, _) = enc.encode(query);
        let mut out = String::with_capacity(bytes.len() * 3);
        for &b in bytes.iter() {
            // RFC3986 unreserved + 原版额外放行的查询分隔符
            match b {
                b'A'..=b'Z'
                | b'a'..=b'z'
                | b'0'..=b'9'
                | b'-'
                | b'.'
                | b'_'
                | b'~'
                | b'!'
                | b'$'
                | b'%'
                | b'&'
                | b'\''
                | b'('
                | b')'
                | b'*'
                | b'+'
                | b','
                | b'/'
                | b':'
                | b';'
                | b'='
                | b'?'
                | b'@'
                | b'['
                | b']'
                | b'^'
                | b'`'
                | b'{'
                | b'|'
                | b'}' => out.push(b as char),
                b' ' => out.push('+'),
                _ => out.push_str(&format!("%{b:02X}")),
            }
        }
        out
    }

    fn percent_encode_bytes_form(bytes: &[u8]) -> String {
        let mut out = String::with_capacity(bytes.len() * 3);
        for &b in bytes {
            match b {
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'*' => {
                    out.push(b as char);
                }
                b' ' => out.push('+'),
                _ => out.push_str(&format!("%{b:02X}")),
            }
        }
        out
    }

    /// data: URI 规则豁免分页/角度变量替换（载荷段可含 HTML 标签）
    fn is_data_uri_rule(rule: &str) -> bool {
        rule.trim().starts_with("data:")
    }

    /// 从 URL 中分离 URL 和 JSON 选项
    fn split_url_option(rule: &str) -> (String, Option<String>) {
        let rule = rule.trim();

        if rule.starts_with("data:") {
            // data: URI 选项分离：**仅 base64 形态**（meta 含 `;base64`）才尝试
            // 分离 `,{...}` 请求选项——base64 数据段不含逗号，选项必在其后
            //（书山 bookUrl = `data:detailsUrl;base64,<b64>,{"type":"susan"}`）。
            // 非 base64 形态（如 `data:application/json,{...}`）data 内容本身
            // 可能是 JSON 对象，整体视为数据、不分离，避免误切。
            let meta_end = rule.find(',').unwrap_or(rule.len());
            let meta = &rule[5..meta_end];
            let is_b64 = meta.split(';').any(|s| s.trim() == "base64");
            if is_b64 {
                // base64 数据段之后紧跟 `,{...}` 才是选项（bookUrl/detailsUrl/
                // chapterUrl 形态）。**不能用 rfind(',')**：选项 JSON 内部（如书山
                // chapterUrl 的 `{"type":"susan","js":"..."}`）含逗号，
                // rfind 会切到选项内部导致 base64 段混入选项 → decode 失败。
                // 改为找 base64 段后的第一个 `,{`（base64 字符集无逗号）。
                let data_start = meta_end + 1;
                let b64_part = &rule[data_start..];
                let b64_len = b64_part
                    .find(|c: char| {
                        !(c.is_ascii_alphanumeric() || c == '+' || c == '/' || c == '=')
                    })
                    .unwrap_or(b64_part.len());
                // base64 段尾是 `,{...}` 选项分隔逗号：跳过逗号再校验 JSON 形态
                let after = b64_part[b64_len..].trim_start_matches(',').trim();
                if after.starts_with('{') && after.ends_with('}') {
                    let url_part_end = data_start + b64_len;
                    return (rule[..url_part_end].to_string(), Some(after.to_string()));
                }
            }
            return (rule.to_string(), None);
        }

        if let Some(comma_pos) = rule.find(',') {
            let after_comma = rule[comma_pos + 1..].trim();
            if after_comma.starts_with('{') && after_comma.ends_with('}') {
                return (rule[..comma_pos].to_string(), Some(after_comma.to_string()));
            }
        }

        (rule.to_string(), None)
    }

    /// GSON 宽松 JSON 兼容：把**字符串字面量**的单引号替换为双引号
    ///（`'{"a":1}'` → `"{\"a\":1}"`）。状态机：遇到单引号时进入
    /// 单引号字符串，直到下一个未转义单引号结束；期间把边界单引号写为
    /// 双引号、内容原样。对齐原版 UrlOption 的 GSON lenient 解析。
    fn lenient_json_strings(s: &str) -> String {
        let mut out = String::with_capacity(s.len());
        let chars: Vec<char> = s.chars().collect();
        let mut i = 0;
        let mut in_single = false;
        while i < chars.len() {
            let c = chars[i];
            if c == '\'' {
                if !in_single {
                    in_single = true;
                    out.push('"');
                } else {
                    in_single = false;
                    out.push('"');
                }
            } else if c == '\\' && in_single && i + 1 < chars.len() {
                out.push(c);
                out.push(chars[i + 1]);
                i += 1;
            } else if c == '"' && in_single {
                // 单引号字符串内的双引号：转义为 \"（对齐 GSON lenient）
                out.push('\\');
                out.push('"');
            } else {
                out.push(c);
            }
            i += 1;
        }
        out
    }

    /// 解析 URL 选项 JSON（对齐原版 GSONStrict → GSON 宽松回退）
    ///
    /// 原版 AnalyzeUrl.kt:240-246：GSONStrict 解析失败后用 GSON 宽松解析
    ///（GSON 接受单引号字符串——爱下电子等源选项 body 为
    /// `'{"searchTerms":...}'` 单引号包裹）。serde_json 严格模式会失败
    /// → 选项全丢（method 变 GET、body 空）→ 搜索/详情请求错误。
    fn parse_url_option(json_str: &str) -> Result<UrlOption, serde_json::Error> {
        let value = match serde_json::from_str::<serde_json::Value>(json_str) {
            Ok(v) => v,
            Err(_) => {
                // 宽松回退：单引号字符串值 → 双引号（GSON lenient 语义）
                let lenient = Self::lenient_json_strings(json_str);
                serde_json::from_str::<serde_json::Value>(&lenient)?
            }
        };

        let mut option = UrlOption::default();

        if let Some(obj) = value.as_object() {
            if let Some(m) = obj.get("method").and_then(|v| v.as_str()) {
                option.method = match m.to_uppercase().as_str() {
                    "POST" => Some(RequestMethod::Post),
                    "HEAD" => Some(RequestMethod::Head),
                    _ => Some(RequestMethod::Get),
                };
            }

            if let Some(h) = obj.get("headers").and_then(|v| v.as_object()) {
                for (k, v) in h {
                    if let Some(s) = v.as_str() {
                        option.headers.insert(k.clone(), s.to_string());
                    }
                }
            }

            if let Some(b) = obj.get("body").and_then(|v| v.as_str()) {
                option.body = Some(b.to_string());
            } else if let Some(b) = obj.get("body") {
                // body 可能是 JSON 对象
                option.body = Some(b.to_string());
            }

            if let Some(c) = obj.get("charset").and_then(|v| v.as_str()) {
                option.charset = Some(c.to_string());
            }

            if let Some(t) = obj.get("type").and_then(|v| v.as_str()) {
                // 对齐原版 AnalyzeUrl.type：URL 选项 ,{"type":"hex"} 表示
                // 响应体为原始字节的 hex 编码，而非 content_type（Content-Type 头）。
                option.response_type = Some(t.to_string());
            }

            if let Some(r) = obj.get("retry").and_then(|v| v.as_u64()) {
                option.retry = r as u32;
            }

            if let Some(t) = obj.get("timeout").and_then(|v| v.as_u64()) {
                option.timeout = Some(t);
            }

            if let Some(p) = obj.get("proxy").and_then(|v| v.as_str()) {
                option.proxy = Some(p.to_string());
            }

            if let Some(f) = obj.get("followRedirects").and_then(|v| v.as_bool()) {
                option.follow_redirects = Some(f);
            }

            // WebView 相关选项
            if let Some(wv) = obj.get("webView") {
                // 对齐上游 `AnalyzeUrl.useWebView()`（AnalyzeUrl.kt:926-931）：
                // 只有不写、空字符串、`false`、`"false"` 表示关闭，其余（含
                // `"0"`、数字）一律开启——P3-4 审查修正：此前 `"0"` 被当作
                // 关闭，上游 GSON 把 `Any?` 的 `"0"` 反序列化为字符串后落
                // `else` 分支 → true。
                option.use_web_view = match wv {
                    serde_json::Value::Bool(b) => *b,
                    serde_json::Value::String(s) => !s.is_empty() && s != "false",
                    serde_json::Value::Null => false,
                    _ => true,
                };
            }

            if let Some(wj) = obj.get("webJs").and_then(|v| v.as_str()) {
                if !wj.is_empty() {
                    option.web_js = Some(wj.to_string());
                }
            }

            if let Some(dt) = obj.get("webViewDelayTime").and_then(|v| v.as_u64()) {
                option.web_view_delay_time = dt;
            }

            // 解析完 URL 后执行的 JS
            if let Some(js) = obj.get("js").and_then(|v| v.as_str()) {
                if !js.is_empty() {
                    option.js = Some(js.to_string());
                }
            }

            // 对响应 body 二次处理的 JS
            if let Some(bjs) = obj.get("bodyJs").and_then(|v| v.as_str()) {
                if !bjs.is_empty() {
                    option.body_js = Some(bjs.to_string());
                }
            }

            // 自定义域名 IP
            if let Some(dns) = obj.get("dnsIp").and_then(|v| v.as_str()) {
                if !dns.is_empty() {
                    option.dns_ip = Some(dns.trim().to_string());
                }
            }

            // 服务器 ID
            if let Some(sid) = obj.get("serverID").and_then(|v| v.as_i64()) {
                option.server_id = Some(sid);
            }
        }

        Ok(option)
    }

    /// 应用 URL 选项
    fn apply_option(&mut self, option: UrlOption) {
        if let Some(m) = option.method {
            self.method = m;
        }
        self.headers.extend(option.headers);
        if option.body.is_some() {
            self.body = option.body;
        }
        self.charset = option.charset;
        if option.response_type.is_some() {
            self.response_type = option.response_type;
        }
        self.retry = option.retry;
        self.timeout = option.timeout;
        if option.proxy.is_some() {
            self.proxy = option.proxy;
        }
        self.follow_redirects = option.follow_redirects;
        // WebView 相关
        self.use_web_view = option.use_web_view;
        if option.web_js.is_some() {
            self.web_js = option.web_js;
        }
        self.web_view_delay_time = option.web_view_delay_time;
        // JS 相关
        if option.js.is_some() {
            self.url_js = option.js;
        }
        if option.body_js.is_some() {
            self.body_js = option.body_js;
        }
        // 其他
        if option.dns_ip.is_some() {
            self.dns_ip = option.dns_ip;
        }
        if option.server_id.is_some() {
            self.server_id = option.server_id;
        }
    }

    /// 将相对 URL 转为绝对 URL
    ///
    /// 参考 Kotlin `NetworkUtils.getAbsoluteURL`
    pub fn get_absolute_url(base: &str, relative: &str) -> String {
        let relative = relative.trim();

        if relative.starts_with("http://") || relative.starts_with("https://") {
            return relative.to_string();
        }

        if relative.starts_with("data:") {
            return relative.to_string();
        }

        // 对齐原版 NetworkUtils.getAbsoluteURL(baseURL.substringBefore(","))：
        // 1) 去掉 JSON 选项尾巴；2) 去掉 #fragment（书源 URL 常用 #🎃/#pb1101
        // 作唯一后缀，Java URL 解析会忽略 fragment，Rust 若原样拼接会得到
        // `https://host#tag/path` 假 URL → 整批相对 searchUrl 失败）。— Reasonix
        let base = Self::normalize_base_url_for_join(base.trim());
        if base.is_empty() {
            return relative.to_string();
        }

        // 协议相对路径
        if relative.starts_with("//") {
            if let Some(pos) = base.find("://") {
                return format!("{}:{}", &base[..pos], relative);
            }
            return format!("https:{}", relative);
        }

        // 绝对路径
        if relative.starts_with('/') {
            if let Some(pos) = base.find("://") {
                if let Some(slash_pos) = base[pos + 3..].find('/') {
                    let domain = &base[..pos + 3 + slash_pos];
                    return format!("{}{}", domain, relative);
                } else {
                    return format!("{}{}", base, relative);
                }
            }
            return format!("{}/{}", base.trim_end_matches('/'), relative);
        }

        // 相对路径（无前导 /）：对齐 NetworkUtils.getAbsoluteURL
        // 注意：base 若仅为 `https://host.com`（无 path），`rfind('/')` 会命中
        // `://` 里的斜杠，拼出 `https://statics/...` 这种假域名（拷贝漫画
        // searchUrl=`statics/search.aspx?...` 实测）。须跳过 scheme 段。— Reasonix
        if let Some(scheme_end) = base.find("://") {
            let after_scheme = &base[scheme_end + 3..];
            if !after_scheme.contains('/') {
                return format!("{}/{}", base.trim_end_matches('/'), relative);
            }
        }
        if base.ends_with('/') {
            format!("{}{}", base, relative)
        } else if let Some(pos) = base.rfind('/') {
            format!("{}/{}", &base[..pos], relative)
        } else {
            format!("{}/{}", base, relative)
        }
    }

    /// 拼接用 base：去掉 `,JSON` 选项与 `#fragment`
    fn normalize_base_url_for_join(base: &str) -> &str {
        let without_opt = base.split(',').next().unwrap_or(base).trim();
        without_opt.split('#').next().unwrap_or(without_opt).trim()
    }

    /// 纠正书源 `#tag` 后缀被 JS 字符串拼接污染的绝对 URL
    ///
    /// 书源 `bookSourceUrl` 常用 `#🎃`/`#pb1101` 作唯一后缀。规则里
    /// `source.getKey() + "/search" + "?q="` 会得到
    /// `http://host#🎃/search?q=`——Java URL/Jsoup 发请求时丢弃整个
    /// fragment，查询串丢失。此处把 fragment 内误拼的 `/path` 或 `?query`
    /// 提回权威 URL；纯 tag 则去掉 fragment（对齐 Jsoup 忽略 fragment）。
    pub fn normalize_book_source_tag_url(url: &str) -> String {
        let Some(hash) = url.find('#') else {
            return url.to_string();
        };
        let base = &url[..hash];
        let frag = &url[hash + 1..];
        if frag.is_empty() {
            return base.to_string();
        }
        if frag.starts_with('/') || frag.starts_with('?') {
            return format!("{base}{frag}");
        }
        if let Some(pos) = frag.find(['/', '?']) {
            return format!("{base}{}", &frag[pos..]);
        }
        base.to_string()
    }

    // ========== JS 内嵌执行 ==========

    /// 处理 `@js:...` 和 `<js>...</js>` 内嵌 JS 执行
    ///
    /// 参考 Kotlin `analyzeJs()` 方法：
    /// - 匹配 `<js>...</js>` 或 `@js:...` 模式
    /// - 用 JS 引擎执行表达式，将结果替换回 URL
    /// - 支持 `@result` 引用上一步结果
    pub fn analyze_js(rule: &str, js_executor: &dyn JsExecutor) -> String {
        Self::analyze_js_with_error(rule, js_executor, &Default::default()).0
    }

    /// [`Self::analyze_js`] 的错误感知版本：JS 执行失败时返回
    /// `(保留原始文本, Some(错误信息))`，供 `parse_with_js` 上抛
    /// 真实错误（懒人听书未配置登录会话时 lrtsResolveSession 抛
    /// 「请先登录…」；此前静默保留 `@js:` 文本会被当 URL 请求 →
    /// HTTP 404 误导）。
    /// 将变量集构建为 JS 前导声明（对齐原版 evalJS 的 bindings 注入：
    /// key/page/baseUrl 等以作用域变量形式对 @js:/<js> 块可见 —
    /// 淘小说 searchUrl @js: 块引用 key 变量，此前未注入 → key is not
    /// defined → URL 构建失败 → 搜索 0 结果（2026-08-17））
    fn js_variable_prologue(variables: &std::collections::HashMap<String, String>) -> String {
        let mut prologue = String::new();
        for (name, value) in variables {
            // 仅注入合法 JS 标识符（infoMap['x'] 等复合键跳过）
            let mut chars = name.chars();
            let valid = chars
                .next()
                .is_some_and(|c| c == '_' || c == '$' || c.is_ascii_alphabetic())
                && chars.all(|c| c == '_' || c == '$' || c.is_ascii_alphanumeric());
            if !valid {
                continue;
            }
            if let Ok(lit) = serde_json::to_string(value) {
                // [能力对账批次 2 | #850] 属性注入替代顶层 var：不注册 QuickJS
                // 全局 var 条目，书源块顶层 `let key` 不再触发同脚本
                // `invalid redefinition of global identifier`（属性存在对裸
                // 标识符读路径等价）
                prologue.push_str(&format!("globalThis.{name} = {lit};\n"));
            }
        }
        prologue
    }

    /// URL 模板 `<js>`/`@js:` 前导：包装全局 `eval`，使 URI 字面量在
    /// QuickJS 下可回退为原字符串。
    ///
    /// 书源常见模式 `eval(String(Reload('...')))`：远端/库函数可能直接返回
    /// `https://...` 裸 URL。Rhino 解析为 label+comment（常得 `undefined`）；
    /// QuickJS 则抛 `unexpected token`，导致 searchUrl 整段失败。
    /// 仅在 eval 抛错且入参为 URI 形态时回退原串，合法 JS 仍走原生 eval。
    fn js_eval_uri_fallback_prologue() -> &'static str {
        r#"(function(){
  var __legadoNativeEval = globalThis.eval;
  if (typeof __legadoNativeEval !== 'function') return;
  if (globalThis.__legadoEvalUriFallback) return;
  globalThis.__legadoEvalUriFallback = true;
  globalThis.eval = function(code) {
    try {
      return __legadoNativeEval(code);
    } catch (err) {
      if (typeof code === 'string') {
        var t = code.replace(/^\s+|\s+$/g, '');
        if (/^(https?:|ftp:|data:|legado:|file:|\/\/)/i.test(t) || t.charAt(0) === '/') {
          return code;
        }
      }
      throw err;
    }
  };
})();
"#
    }

    pub fn analyze_js_with_error(
        rule: &str,
        js_executor: &dyn JsExecutor,
        variables: &std::collections::HashMap<String, String>,
    ) -> (String, Option<String>) {
        // 匹配 <js>...</js> 或 @js:... 模式
        let js_re = Regex::new(r"(?i)<js>([\s\S]*?)</js>|@js:([\s\S]*)").unwrap();
        let var_prologue = Self::js_variable_prologue(variables);
        let eval_prologue = Self::js_eval_uri_fallback_prologue();

        let mut result = rule.to_string();
        let mut first_err: Option<String> = None;
        let mut start = 0;
        let rule_chars = rule;

        for caps in js_re.captures_iter(rule_chars) {
            let full_match = caps.get(0).unwrap();
            let match_start = full_match.start();
            let match_end = full_match.end();

            // 处理 JS 块之前的文本
            if match_start > start {
                let prefix = rule[start..match_start].trim();
                if !prefix.is_empty() {
                    result = prefix.replace("@result", &result);
                }
            }

            // 提取 JS 代码（group(1) 是 <js>...</js>，group(2) 是 @js:...）
            let js_code = caps
                .get(1)
                .or_else(|| caps.get(2))
                .map(|m| m.as_str())
                .unwrap_or("");

            // 变量前导 + 当前 result 绑定 + URI-eval 兼容包装。原版
            // AnalyzeUrl.evalJS(jsStr, result) 会把前一段 URL/规则文本绑定为
            // JS 变量 result；趣书等 `URL,{json}\n@js` 规则通过
            // String(result) 从前缀构造重定向后的分页 URL。
            // [能力对账批次 2 | #702/#850] result 绑定改 globalThis 属性注入
            // （不注册全局 var 条目）；书源块经 Function-eval 作用域隔离
            // （对齐 analyze_rule.rs 书山去重修复 2026-08-14 既有模式）：
            // 块内顶层 let/const 不再跨 eval 残留（引擎池复用翻页不再
            // redeclaration），完成值经 Function 返回原样保留；块内顶层
            // `return` 合法。行为差异（对齐仓库「独立作用域」语义）：块内
            // 顶层 var 不再跨 eval 持久。
            let result_lit = serde_json::to_string(&result).unwrap_or_else(|_| "\"\"".to_string());
            let block_lit = serde_json::to_string(js_code).unwrap_or_else(|_| "\"\"".to_string());
            let code_with_vars = format!(
                "{var_prologue}globalThis.result = {result_lit};\n{eval_prologue}\
new Function('__legadoCode', 'return eval(__legadoCode);')({block_lit})"
            );

            // 执行 JS 并获取结果
            match js_executor.execute_js(&code_with_vars) {
                Ok(js_result) => {
                    result = js_result;
                }
                Err(e) => {
                    // JS 执行失败：保留原始结果，但记录首个错误供上抛
                    if first_err.is_none() {
                        first_err = Some(e);
                    }
                }
            }

            start = match_end;
        }

        // 处理最后一个 JS 块之后的文本
        if rule.len() > start {
            let suffix = rule[start..].trim();
            if !suffix.is_empty() {
                result = suffix.replace("@result", &result);
            }
        }

        (result, first_err)
    }

    /// 使用 JS 执行器解析 URL 模板（增强版 parse）
    ///
    /// 在标准 parse 流程前，先执行 `@js:`/`<js>` 内嵌 JS，
    /// 并在 `{{expression}}` 中使用 JS 引擎执行复杂表达式。
    pub fn parse_with_js(
        template: &str,
        variables: &HashMap<String, String>,
        page: i32,
        js_executor: &dyn JsExecutor,
    ) -> LegadoResult<Self> {
        Self::parse_with_js_inner(template, variables, page, js_executor, Self::parse)
    }

    /// [`Self::parse_with_js`] 的可注入 parse 实现（`parse` 闭包仅供测试注入
    /// 失败路径；生产恒传 [`Self::parse`]）。
    fn parse_with_js_inner(
        template: &str,
        variables: &HashMap<String, String>,
        page: i32,
        js_executor: &dyn JsExecutor,
        parse: impl FnOnce(&str, &HashMap<String, String>, i32) -> LegadoResult<Self>,
    ) -> LegadoResult<Self> {
        // 0. URL 规则窗口护栏（RAII，P0-1）：构造即开启、Drop 必收尾。
        //    - 入口先丢弃窗口外陈值（失败源残留的 header 绝不进入本次请求）；
        //    - 所有退出路径（JS 失败 / parse 失败 / panic）统一由 Drop 复位
        //      CURRENT_URL 与清空 pending。禁止再散点 set_current_url(None)
        //      ——旧实现正是漏了 JS 失败与 parse 失败两条 Err 路径。
        let window = UrlWindowGuard::begin();

        // @js:/{{}} 评估窗口内 java.url = ""（上游 AnalyzeUrl.url 字段
        // 此时仍未赋值，见 CURRENT_URL 文档）
        crate::analyze_url::set_current_url(Some(String::new()));

        // 1. 先执行 @js:/<js> 内嵌 JS（失败上抛真实错误：懒人听书
        //    未配置登录会话时 lrtsResolveSession 抛「请先登录…」；
        //    静默保留 @js: 文本会被当 URL 请求 → HTTP 404 误导）
        let (processed, js_err) = Self::analyze_js_with_error(template, js_executor, variables);
        if let Some(err) = js_err {
            // Err 退出：window 的 Drop 清空本窗口 pending 并复位 java.url
            return Err(LegadoError::Internal(format!(
                "URL 模板 JS 执行失败: {err}"
            )));
        }

        // 2. 处理 {{expression}} 内嵌表达式（用 JS 执行复杂表达式）
        let processed = Self::replace_inner_expressions_with_js(&processed, variables, js_executor);

        // 3. 调用标准 parse 流程（Err 退出同样由 window 的 Drop 收尾）
        let mut parsed = parse(&processed, variables, page)?;

        // 4. URL 选项 `{"js": ...}` 评估路径（对齐上游 AnalyzeUrl.analyzeUrl()
        //    L274-278：url 已绝对化后评估，`bindings["result"] = url`，返回值
        //    改写 url；评估窗口内 java.url = 已解析 URL——上游 java 即
        //    AnalyzeUrl 实例）。窗口内书源经 java.headerMap.put 写入的请求头
        //    一并落入 self.headers（上游同款：写入实例 headerMap 即时生效）。
        let url_json = serde_json::to_string(parsed.url()).unwrap_or_else(|_| "\"\"".into());
        crate::analyze_url::set_current_url(Some(parsed.url().to_string()));
        if parsed.url_js().is_some() {
            match js_executor.execute_js_with_result(parsed.url_js().unwrap_or_default(), &url_json)
            {
                Ok(out) => {
                    // 上游 `?.toString()?.let { url = it }`：非空结果改写 URL
                    //（空串改写会使请求必败，此处保守跳过——登记为有意收窄）
                    let out = out.trim();
                    if !out.is_empty() {
                        parsed.set_url(out);
                    }
                }
                Err(e) => {
                    // 选项 js 失败：保留已解析 URL 降级继续（与 jsLib 降级同口径），
                    // 不中断整源解析
                    eprintln!("[legado-parser] URL 选项 js 执行失败（降级继续）: {e}");
                }
            }
        }
        // 成功收尾：显式取走本窗口请求头并入本次请求，随后 guard 复位
        // URL 状态机（source evalJS 窗口 java.url 回退 sourceUrl）并恢复
        // 嵌套外层快照。
        for (k, v) in window.finish() {
            parsed.headers_mut().insert(k, v);
        }

        Ok(parsed)
    }

    /// 使用模板上下文解析 URL（支持 bookName/title 等内置变量）
    ///
    /// 将 TemplateContext 中的内置变量合并到 variables 中，
    /// 然后调用标准 parse 流程。
    pub fn parse_with_context(
        template: &str,
        variables: &HashMap<String, String>,
        context: &TemplateContext,
        page: i32,
    ) -> LegadoResult<Self> {
        // 合并内置变量到 variables
        let mut merged = variables.clone();
        if let Some(ref name) = context.book_name {
            merged.insert("bookName".to_string(), name.clone());
        }
        if let Some(ref title) = context.title {
            merged.insert("title".to_string(), title.clone());
        }
        if let Some(ref author) = context.author {
            merged.insert("author".to_string(), author.clone());
        }
        // 合并额外变量
        for (k, v) in &context.extra {
            merged.insert(k.clone(), v.clone());
        }

        Self::parse(template, &merged, page)
    }

    /// 使用 JS 执行器替换 `{{expression}}` 内嵌表达式
    ///
    /// 对于简单变量名直接查找替换，对于复杂表达式用 JS 引擎执行。
    fn replace_inner_expressions_with_js(
        template: &str,
        variables: &HashMap<String, String>,
        js_executor: &dyn JsExecutor,
    ) -> String {
        if !template.contains("{{") || !template.contains("}}") {
            return template.to_string();
        }

        let re = Regex::new(r"(?s)\{\{(.+?)\}\}").unwrap();
        re.replace_all(template, |caps: &regex::Captures| {
            let expr = caps[1].trim();
            // 简单变量名：先查 variables，未命中再求值 JS 全局（jsLib 定义的
            // 全局变量如得间小说 `host`：{{host}} 需从 JS 作用域取，仅查 map
            // 得空串 → URL 残缺 → 搜索失败）— 2026-08-17
            if expr
                .chars()
                .all(|c| c.is_alphanumeric() || c == '_' || c == '.')
            {
                if let Some(v) = variables.get(expr) {
                    v.clone()
                } else {
                    // 求值 JS 全局变量（jsLib 已执行定义；不存在 → undefined → 空串）
                    js_executor.execute_js(expr).unwrap_or_default()
                }
            } else {
                // 复杂表达式：用 JS 引擎执行
                // 先构建变量注入前缀（纯整数以数字注入，对齐原版 page 数值语义，
                // 保证 `page > 1` 等比较与算术表达式正确求值）
                let mut js_code = String::new();
                for (k, v) in variables {
                    // [能力对账批次 2 | #702/#850] 对齐 js_variable_prologue：
                    // globalThis 属性注入（不注册全局 var 条目，避免与块内
                    // 顶层 let 冲突）；非标识符键（如复合键）改下标注入，
                    // 替代此前必然产生非法 JS 的 `var <非标识符>`
                    let is_ident = k
                        .chars()
                        .next()
                        .is_some_and(|c| c == '_' || c == '$' || c.is_ascii_alphabetic())
                        && k.chars()
                            .all(|c| c == '_' || c == '$' || c.is_ascii_alphanumeric());
                    if !is_ident {
                        let k_lit = serde_json::to_string(k).unwrap_or_else(|_| "\"\"".to_string());
                        let v_lit = serde_json::to_string(v).unwrap_or_else(|_| "\"\"".to_string());
                        js_code.push_str(&format!("globalThis[{k_lit}] = {v_lit};\n"));
                        continue;
                    }
                    if v.parse::<i64>().is_ok() {
                        js_code.push_str(&format!("globalThis.{k} = {v};\n"));
                    } else {
                        // 转义单引号
                        let escaped = v.replace('\\', "\\\\").replace('\'', "\\'");
                        js_code.push_str(&format!("globalThis.{k} = '{escaped}';\n"));
                    }
                }
                js_code.push_str(expr);

                // 对齐原版 AnalyzeUrl.kt replaceKeyPageJs：evalJS 失败/null → 空串，
                // 避免未渲染模板原样进入请求 URL
                js_executor.execute_js(&js_code).unwrap_or_default()
            }
        })
        .to_string()
    }

    // ========== data: URI 解析 ==========

    /// 解析 data: URI
    ///
    /// 支持格式：`data:[<mediatype>][;base64],<data>`
    /// 参考 Kotlin `getByteArrayIfDataUri()` 和 `AppPattern.dataUriRegex`
    ///
    /// # 示例
    /// - `data:text/html;base64,PGh0bWw+` → mime=text/html, base64 解码
    /// - `data:text/plain;charset=utf-8,hello` → mime=text/plain, 纯文本
    /// - `data:image/png;base64,iVBOR...` → mime=image/png, base64 解码
    pub fn parse_data_uri(uri: &str) -> Option<DataUriContent> {
        if !uri.starts_with("data:") {
            return None;
        }

        // 去掉 "data:" 前缀
        let rest = &uri[5..];

        // 查找数据分隔符 ','
        let comma_pos = rest.find(',')?;
        let meta = &rest[..comma_pos];
        let data_part = &rest[comma_pos + 1..];

        // 解析 meta 部分：[<mediatype>][;charset=xxx][;base64]
        let mut mime_type = "text/plain".to_string();
        let mut charset = "utf-8".to_string();
        let mut is_base64 = false;

        for segment in meta.split(';') {
            let segment = segment.trim();
            if segment == "base64" {
                is_base64 = true;
            } else if let Some(cs) = segment.strip_prefix("charset=") {
                charset = cs.to_string();
            } else if !segment.is_empty() && segment.contains('/') {
                mime_type = segment.to_string();
            }
        }

        // 解码数据
        let data = if is_base64 {
            base64::engine::general_purpose::STANDARD
                .decode(data_part.as_bytes())
                .ok()?
        } else {
            // URL 编码的纯文本
            urlencoding::decode(data_part)
                .map(|s| s.into_owned().into_bytes())
                .unwrap_or_else(|_| data_part.as_bytes().to_vec())
        };

        Some(DataUriContent {
            mime_type,
            charset,
            is_base64,
            data,
        })
    }

    /// 获取 URL 的字节内容（等价于 Kotlin `getByteArrayAwait`）
    ///
    /// 如果 URL 是 data: URI，直接解码返回内容；
    /// 否则返回 None，表示需要网络层处理。
    pub fn get_byte_array_if_data_uri(&self) -> Option<Vec<u8>> {
        if !self.url_no_query.starts_with("data:") {
            return None;
        }
        Self::parse_data_uri(&self.url_no_query).map(|c| c.data)
    }

    /// 判断当前 URL 是否为 data: URI
    pub fn is_data_uri(&self) -> bool {
        self.url_no_query.starts_with("data:")
    }

    // ========== 公共访问器 ==========

    pub fn url(&self) -> &str {
        &self.url
    }

    /// 改写解析后的请求 URL（URL 选项 `{"js": ...}` 返回值改写路径专用，
    /// 对齐上游 `option.getJs()?.let { evalJS(jsStr, url)?.let { url = it } }`）
    ///
    /// 注：上游同时回写 baseUrl（getBaseUrl(url)）；我方 parse 流程未做该
    /// 回写（base_url 仅构造期使用），此处保持一致不改写——登记为有意分叉。
    pub fn set_url(&mut self, url: &str) {
        self.url = url.to_string();
        self.url_no_query = self.url.clone();
    }

    pub fn url_no_query(&self) -> &str {
        &self.url_no_query
    }

    pub fn rule_url(&self) -> &str {
        &self.rule_url
    }

    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    pub fn method(&self) -> &RequestMethod {
        &self.method
    }

    pub fn headers(&self) -> &HashMap<String, String> {
        &self.headers
    }

    pub fn headers_mut(&mut self) -> &mut HashMap<String, String> {
        &mut self.headers
    }

    pub fn body(&self) -> Option<&str> {
        self.body.as_deref()
    }

    /// POST 请求体：优先已 charset 编码的 form，否则原始 body
    ///
    /// 对齐原版 `postForm(encodedForm)` / 非 form 时用原始 body。— Reasonix
    pub fn request_body(&self) -> &str {
        self.encoded_form
            .as_deref()
            .or(self.body.as_deref())
            .unwrap_or("")
    }

    /// 是否需要按 UrlOption.charset 手动解码响应体（非 UTF-8）
    pub fn needs_charset_decode(&self) -> bool {
        Self::is_non_utf8_charset(self.charset.as_deref())
    }

    /// 按 UrlOption.charset 解码响应字节（对齐原版搜索 GBK 站正确书名）
    ///
    /// [HTTP P2-19 尾项评估] 第四级统计探测**不**加在本函数：web 响应解码的
    /// 唯一入口是 `legado_fetcher::web_book::decode_web_response`（显式 charset
    /// → Content-Type → HTML meta → chardetng 探测 → lossy UTF-8），抓取链与
    /// 搜索链均走该入口。本函数保留为「声明 charset 解码原语」及其
    /// `None` → lossy UTF-8 最终兜底，避免在共享原语上叠加统计探测造成
    /// 双份实现与隐式语义扩散。
    ///
    /// [步骤 5 第二轮 | 2026-12-27] 解码入口先剥离前导 UTF-8 BOM（EF BB BF，
    /// 对齐上游 `Utf8BomUtils.removeUTF8BOM`）：此前 BOM 只在第四级自动探测
    /// （`for_bom`）处理，声明编码路径（前三级）的 BOM 字符会残留在解码
    /// 文本中；脚本请求路径（`legado-js` `network::decode_web_response`）
    /// 同批对齐。
    pub fn decode_response_bytes(bytes: &[u8], charset: Option<&str>) -> String {
        let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
        match charset {
            Some(cs) if Self::is_non_utf8_charset(Some(cs)) => {
                let enc = Self::encoding_for_label(cs);
                let (cow, _, _) = enc.decode(bytes);
                cow.into_owned()
            }
            _ => String::from_utf8_lossy(bytes).into_owned(),
        }
    }

    pub fn charset(&self) -> Option<&str> {
        self.charset.as_deref()
    }

    pub fn content_type(&self) -> Option<&str> {
        self.content_type.as_deref()
    }

    pub fn retry(&self) -> u32 {
        self.retry
    }

    pub fn timeout(&self) -> Option<u64> {
        self.timeout
    }

    pub fn proxy(&self) -> Option<&str> {
        self.proxy.as_deref()
    }

    pub fn follow_redirects(&self) -> Option<bool> {
        self.follow_redirects
    }

    pub fn query_params(&self) -> &HashMap<String, String> {
        &self.query_params
    }

    pub fn encoded_form(&self) -> Option<&str> {
        self.encoded_form.as_deref()
    }

    pub fn encoded_query(&self) -> Option<&str> {
        self.encoded_query.as_deref()
    }

    /// 是否使用 WebView 加载
    pub fn use_web_view(&self) -> bool {
        self.use_web_view
    }

    /// WebView 中执行的 JS 脚本
    pub fn web_js(&self) -> Option<&str> {
        self.web_js.as_deref()
    }

    /// WebView 等待延迟时间（毫秒）
    pub fn web_view_delay_time(&self) -> u64 {
        self.web_view_delay_time
    }

    /// 解析完 URL 后执行的 JS
    pub fn url_js(&self) -> Option<&str> {
        self.url_js.as_deref()
    }

    /// 对响应 body 二次处理的 JS
    pub fn body_js(&self) -> Option<&str> {
        self.body_js.as_deref()
    }

    /// 自定义域名 IP
    pub fn dns_ip(&self) -> Option<&str> {
        self.dns_ip.as_deref()
    }

    /// bodyJs `cookie` 全局对象绑定脚本（P3-3）
    ///
    /// 对齐上游 `evalJS` 的 `bindings["cookie"] = CookieStore`
    /// （AnalyzeUrl.kt:399）：方法形态与书源 setup 脚本（legado-fetcher
    /// `source_setup.rs` 的 `globalThis.cookie`）一致，全部委托引擎内置
    /// `java.*` cookie 原语（getCookie/setCookie/clearCookies/removeCookie/
    /// replaceCookie/cookieToMap/mapToCookie，引擎创建期注册）。仅在
    /// `globalThis.cookie` 缺失时定义——调用方注入书源 setup 脚本时以
    /// setup 的 cookie 为准（同形态，无语义差异）。
    const BODY_JS_COOKIE_JS: &str = r#"{
  getCookie: function(url, key) {
    if (key === undefined || key === null || key === '') {
      return java.getCookie(String(url));
    }
    return java.getCookie(String(url), String(key));
  },
  getKey: function(url, key) {
    if (key === undefined || key === null || key === '') {
      return java.getCookie(String(url));
    }
    return java.getCookie(String(url), String(key));
  },
  setCookie: function(url, value) { return java.setCookie(String(url), String(value)); },
  clearCookies: function(url) { return java.clearCookies(String(url)); },
  removeCookie: function(url) { return java.removeCookie(String(url)); },
  replaceCookie: function(url, value) { java.replaceCookie(String(url), String(value == null ? '' : value)); },
  cookieToMap: function(str) {
    try { return JSON.parse(java.cookieToMap(String(str == null ? '' : str))); } catch (e) { return {}; }
  },
  mapToCookie: function(map) {
    var json = (map === null || map === undefined) ? '' : (typeof map === 'string' ? map : JSON.stringify(map));
    if (!json) return null;
    var r = java.mapToCookie(json);
    return r === undefined ? null : r;
  }
}"#;

    /// 执行 URL 选项 `bodyJs`（对齐上游 `AnalyzeUrl.executeStrRequest` 的
    /// `evalJS(bodyJs, it.body)`：`result` 绑定响应正文，求值结果替换正文）。
    ///
    /// 语义边界：
    /// - **仅非 webView 分支调用**（上游 `AnalyzeUrl.kt:523-526` 位于 else
    ///   分支，`webView=true` 时 bodyJs 不执行）；`type != null` 分支上游在
    ///   `getStrResponseAwait` 提前返回，同样不执行；
    /// - 未配置 / 空白 bodyJs → 原样返回 `body`；
    /// - JS 执行失败上抛 `LegadoError::JsEngine`（对齐上游异常语义）。
    ///
    /// 变量绑定（P3-3 对齐上游 `evalJS`，AnalyzeUrl.kt:395-424）：
    /// - `result`：响应正文 JSON 字面量（字符串，执行器前导注入）；
    /// - `baseUrl`：已解析 URL；
    /// - `key` / `page`：上游构造参数（搜索/发现路径有值，其余 null；
    ///   `page` 可解析为整数时按数字渲染，对齐上游 `Int?` 与 extraParams
    ///   `toIntOrNull() ?: value` 口径）；
    /// - `cookie`：上游 `CookieStore`（见 [`Self::BODY_JS_COOKIE_JS`]）；
    /// - `java`（网络 ajax / 缓存 / cookie 原语等）与 `cache` 全局：引擎
    ///   创建期注册（legado-js `register_all_apis`），天然可用，无需绑定；
    /// - `source` / `infoMap`：书源上下文，由调用方经
    ///   `QuickJsExecutor::with_setup_script` 注入 setup 脚本提供。
    pub fn eval_body_js(&self, body: &str, js_executor: &dyn JsExecutor) -> LegadoResult<String> {
        let Some(js) = self
            .body_js
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        else {
            return Ok(body.to_string());
        };
        let body_json = serde_json::to_string(body).unwrap_or_else(|_| "\"\"".to_string());
        let base_json = serde_json::to_string(self.url()).unwrap_or_else(|_| "\"\"".to_string());
        let key_json = match self.key.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            Some(k) => serde_json::to_string(k).unwrap_or_else(|_| "null".to_string()),
            None => "null".to_string(),
        };
        let page_json = match self
            .page
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            Some(p) => match p.parse::<i64>() {
                Ok(n) => n.to_string(),
                Err(_) => serde_json::to_string(p).unwrap_or_else(|_| "null".to_string()),
            },
            None => "null".to_string(),
        };
        let cookie_js = Self::BODY_JS_COOKIE_JS;
        let code = format!(
            "globalThis.baseUrl = {base_json};\nglobalThis.key = {key_json};\nglobalThis.page = {page_json};\nif (typeof globalThis.cookie === 'undefined' || globalThis.cookie === null) {{ globalThis.cookie = {cookie_js}; }}\n{js}"
        );
        js_executor
            .execute_js_with_result(&code, &body_json)
            .map_err(|e| LegadoError::JsEngine(format!("bodyJs 执行失败: {e}")))
    }

    /// 服务器 ID
    pub fn server_id(&self) -> Option<i64> {
        self.server_id
    }

    /// 响应类型
    pub fn response_type(&self) -> Option<&str> {
        self.response_type.as_deref()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 书山真实章节 data URI 解析回归（2026-08-17）
    #[test]
    fn test_parse_data_uri_shushan_chapter_real() {
        let raw = std::fs::read_to_string("C:/Users/Public/real_bookurl.txt").unwrap_or_default();
        let url = raw.trim();
        if url.is_empty() {
            eprintln!("real_bookurl.txt 缺失，跳过");
            return;
        }
        let parsed = AnalyzeUrl::parse(url, &std::collections::HashMap::new(), 1).unwrap();
        assert!(parsed.is_data_uri(), "应识别为 data URI");
        let bytes = parsed.get_byte_array_if_data_uri().unwrap_or_else(|| {
            panic!(
                "get_byte_array 失败, url_no_query={}",
                parsed.url_no_query().chars().take(120).collect::<String>()
            )
        });
        let s = String::from_utf8_lossy(&bytes);
        assert!(
            s.contains("source"),
            "解码内容应为 JSON: {}",
            s.chars().take(80).collect::<String>()
        );
    }

    /// 爱下电子式单引号 body 选项宽松解析（对齐原版 GSON lenient）
    #[test]
    fn test_lenient_json_single_quote_body() {
        let raw = "{\"body\": '{\"searchTerms\":\"{{key}}\"}', \"method\": \"POST\"}";
        let option = super::AnalyzeUrl::parse_url_option(raw).unwrap();
        assert_eq!(option.method, Some(super::RequestMethod::Post));
        assert!(option.body.as_deref().unwrap_or("").contains("searchTerms"));
    }

    // --- 1. 简单变量替换 ---
    #[test]
    fn test_simple_brace_var_replacement() {
        let mut vars = HashMap::new();
        vars.insert("keyword".to_string(), "rust编程".to_string());
        vars.insert("type".to_string(), "book".to_string());

        let url =
            AnalyzeUrl::parse("https://example.com/search?q={keyword}&t={type}", &vars, 1).unwrap();
        assert_eq!(
            url.url(),
            "https://example.com/search?q=rust%E7%BC%96%E7%A8%8B&t=book"
        );
    }

    // --- 2. 分页参数 ---
    #[test]
    fn test_page_replacement_simple() {
        let url = AnalyzeUrl::new(
            "https://example.com/list?page={page}",
            None,
            Some(3),
            "",
            None,
        );
        assert_eq!(url.url(), "https://example.com/list?page=3");
    }

    // --- 队列④ P2-C：`legado-js-error://` 错误 URL 前缀的保真位置（死码 guard 修复依据） ---
    /// `AnalyzeUrl::url()` 是经 `get_absolute_url` 拼到书源域名下的绝对 URL：
    /// `legado-js-error://` 这类非 http(s)/data/`//`/`/` 开头的自定义 scheme
    /// 被当相对路径拼到域名下（前缀丢失）；`rule_url()` 保留原始规则文本
    ///（前缀保留）。据此，`legado-ffi` 搜索路径用 `rule_url()` 而非 `url()`
    /// 判断/解码该错误 URL——用 `url()` 判断的 `starts_with` guard 恒不命中。
    #[test]
    fn test_js_error_url_prefix_survives_in_rule_url() {
        let u = AnalyzeUrl::new(
            "legado-js-error://search?e=x",
            None,
            Some(1),
            "https://h.com",
            None,
        );
        // url()：相对路径分支拼到书源域名下，前缀丢失
        assert!(
            !u.url().starts_with("legado-js-error://"),
            "url() 为拼接后绝对 URL（域名下相对路径），不保留前缀: {}",
            u.url()
        );
        assert!(u.url().starts_with("https://h.com/"), "got: {}", u.url());
        // rule_url()：保留原始规则文本，前缀保留
        assert!(
            u.rule_url().starts_with("legado-js-error://"),
            "rule_url() 应保留错误 URL 前缀: {}",
            u.rule_url()
        );
        assert_eq!(u.rule_url(), "legado-js-error://search?e=x");
    }

    /// 回归：思路客类 `/list1/{{page}}.html` 不得被 `{page}` 子串替换成 `/list1/{1}.html`
    #[test]
    fn test_double_brace_page_not_mangled_to_literal_brace() {
        let url = AnalyzeUrl::new(
            "http://www.silukezw.com/list1/{{page}}.html",
            None,
            Some(1),
            "http://www.silukezw.com",
            None,
        );
        assert_eq!(url.url(), "http://www.silukezw.com/list1/1.html");
        assert!(
            !url.url().contains("{1}"),
            "不得残留字面量 {{page}}→{{1}} 误替换产物: {}",
            url.url()
        );

        let url2 = AnalyzeUrl::new(
            "/list1/{{page}}.html",
            None,
            Some(2),
            "http://www.silukezw.com",
            None,
        );
        assert_eq!(url2.url(), "http://www.silukezw.com/list1/2.html");
    }

    /// 旧式 `{1}` 页码列表（导入迁移前形态，对齐转为 `<1>` 后的选取语义）
    #[test]
    fn test_legacy_brace_numeric_page_list() {
        let url = AnalyzeUrl::new(
            "http://www.silukezw.com/list1/{1}.html",
            None,
            Some(1),
            "",
            None,
        );
        assert_eq!(url.url(), "http://www.silukezw.com/list1/1.html");

        let url2 = AnalyzeUrl::new(
            "https://example.com/list/{1,2,3}.html",
            None,
            Some(2),
            "",
            None,
        );
        assert_eq!(url2.url(), "https://example.com/list/2.html");
    }

    #[test]
    fn test_page_list_angle_bracket() {
        // 对齐原版 pagePattern `<(.*?)>`：`<index.html,p2.html,p3.html>` page=2 → p2.html
        let url = AnalyzeUrl::new(
            "https://example.com/list/<index.html,p2.html,p3.html>",
            None,
            Some(2),
            "",
            None,
        );
        assert_eq!(url.url(), "https://example.com/list/p2.html");
    }

    #[test]
    fn test_page_list_angle_first_empty() {
        // 常见写法：第一页无后缀 `<,_{{page}}>` → page=1 取空段
        let url = AnalyzeUrl::new(
            "https://example.com/index<,_{{page}}>.html",
            None,
            Some(1),
            "",
            None,
        );
        assert_eq!(url.url(), "https://example.com/index.html");

        let url2 = AnalyzeUrl::new(
            "https://example.com/index<,_{{page}}>.html",
            None,
            Some(2),
            "",
            None,
        );
        assert_eq!(url2.url(), "https://example.com/index_2.html");
    }

    #[test]
    fn test_page_list_brace() {
        let url = AnalyzeUrl::new(
            "https://example.com/list/{page,index.html,p2.html,p3.html}",
            None,
            Some(1),
            "",
            None,
        );
        assert_eq!(url.url(), "https://example.com/list/index.html");
    }

    #[test]
    fn test_page_overflow_uses_last() {
        let url = AnalyzeUrl::new("https://example.com/<p1,p2,p3>", None, Some(10), "", None);
        assert_eq!(url.url(), "https://example.com/p3");
    }

    // --- 3. URL 编码管道 ---
    #[test]
    fn test_urlencode_pipe() {
        let mut vars = HashMap::new();
        vars.insert("q".to_string(), "hello world".to_string());

        let url =
            AnalyzeUrl::parse("https://example.com/search?q={q|urlencode}", &vars, 1).unwrap();
        assert_eq!(url.url(), "https://example.com/search?q=hello%20world");
    }

    #[test]
    fn test_base64_pipe() {
        let mut vars = HashMap::new();
        vars.insert("data".to_string(), "hello".to_string());

        let url = AnalyzeUrl::parse("https://example.com/api?d={data|base64}", &vars, 1).unwrap();
        assert_eq!(url.url(), "https://example.com/api?d=aGVsbG8%3D");
    }

    #[test]
    fn test_md5_pipe() {
        let mut vars = HashMap::new();
        vars.insert("pwd".to_string(), "123456".to_string());

        let url = AnalyzeUrl::parse("https://example.com/api?h={pwd|md5}", &vars, 1).unwrap();
        assert_eq!(
            url.url(),
            "https://example.com/api?h=e10adc3949ba59abbe56e057f20f883e"
        );
    }

    #[test]
    fn test_chained_pipes() {
        let mut vars = HashMap::new();
        vars.insert("val".to_string(), "test value".to_string());

        let url = AnalyzeUrl::parse("https://example.com/api?v={val|base64|urlencode}", &vars, 1)
            .unwrap();
        // base64("test value") = "dGVzdCB2YWx1ZQ=="
        // urlencode("dGVzdCB2YWx1ZQ==") = "dGVzdCB2YWx1ZQ%3D%3D"
        assert_eq!(url.url(), "https://example.com/api?v=dGVzdCB2YWx1ZQ%3D%3D");
    }

    // --- 4. POST body 模板 ---
    #[test]
    fn test_post_body_with_json_option() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"method":"POST","body":"key=value&foo=bar"}"#,
            None,
            None,
            "",
            None,
        );
        assert_eq!(url.url(), "https://example.com/api");
        assert_eq!(url.method(), &RequestMethod::Post);
        assert_eq!(url.body(), Some("key=value&foo=bar"));
    }

    #[test]
    fn test_post_body_template_with_vars() {
        let mut vars = HashMap::new();
        vars.insert("user".to_string(), "admin".to_string());
        vars.insert("pass".to_string(), "secret".to_string());

        let url = AnalyzeUrl::parse(
            r#"https://example.com/login,{"method":"POST","body":"{\"username\":\"{user}\",\"password\":\"{pass}\"}"}"#,
            &vars,
            1,
        )
        .unwrap();
        assert_eq!(url.method(), &RequestMethod::Post);
        let body = url.body().unwrap();
        assert!(body.contains("admin"));
        assert!(body.contains("secret"));
    }

    // --- 5. Header 提取 ---
    #[test]
    fn test_header_extraction() {
        let url = AnalyzeUrl::new(
            "https://example.com/api @Header:{Authorization:Bearer token123} @Header:{Accept:application/json}",
            None,
            None,
            "",
            None,
        );
        assert_eq!(
            url.headers().get("Authorization"),
            Some(&"Bearer token123".to_string())
        );
        assert_eq!(
            url.headers().get("Accept"),
            Some(&"application/json".to_string())
        );
    }

    // --- 6. 复杂嵌套模板 ---
    #[test]
    fn test_complex_template() {
        let mut vars = HashMap::new();
        vars.insert("host".to_string(), "api.example.com".to_string());
        vars.insert("token".to_string(), "abc123".to_string());
        vars.insert("q".to_string(), "rust lang".to_string());

        let url = AnalyzeUrl::parse("https://${host}/search?q={q|urlencode}&t={token}", &vars, 1)
            .unwrap();
        assert_eq!(
            url.url(),
            "https://api.example.com/search?q=rust%20lang&t=abc123"
        );
    }

    // --- 7. Inner expression {{}} ---
    #[test]
    fn test_inner_expression() {
        let mut vars = HashMap::new();
        vars.insert("bookName".to_string(), "Rust编程".to_string());

        let url = AnalyzeUrl::parse("https://example.com/search?q={{bookName}}", &vars, 1).unwrap();
        assert_eq!(
            url.url(),
            "https://example.com/search?q=Rust%E7%BC%96%E7%A8%8B"
        );
    }

    /// charset=gbk 查询编码（对齐原版 AnalyzeUrl.encodeParams + URLEncoder GBK）
    /// — Reasonix 2026-08-12
    #[test]
    fn test_charset_gbk_query_encoding() {
        let mut vars = HashMap::new();
        vars.insert("key".to_string(), "斗破苍穹".to_string());
        // 单花括号路径（parse 内 replace_brace_vars）；搜索主链路 {{key}} 经 parse_with_js
        let url = AnalyzeUrl::parse(
            r#"https://www.example.com/modules/article/search.php?searchkey={key},{"charset":"gbk"}"#,
            &vars,
            1,
        )
        .unwrap();
        // GBK("斗破苍穹") = B6B7 C6C6 B2D4 F1B7
        assert!(
            url.url().contains("searchkey=%B6%B7%C6%C6%B2%D4%F1%B7"),
            "expected GBK-encoded searchkey, got {}",
            url.url()
        );
        assert!(
            !url.url().contains("%E6%96%97"),
            "must not use UTF-8 percent encoding when charset=gbk: {}",
            url.url()
        );
    }

    /// charset=gbk POST form 编码 — Reasonix 2026-08-12
    #[test]
    fn test_charset_gbk_post_form_encoding() {
        let mut vars = HashMap::new();
        vars.insert("key".to_string(), "斗破苍穹".to_string());
        let url = AnalyzeUrl::parse(
            r#"https://m.example.com/s.php,{"charset":"gbk","method":"POST","body":"search_key={key}"}"#,
            &vars,
            1,
        )
        .unwrap();
        assert_eq!(url.method(), &RequestMethod::Post);
        let body = url.request_body();
        assert_eq!(body, "search_key=%B6%B7%C6%C6%B2%D4%F1%B7");
        assert_eq!(
            url.headers().get("Content-Type").map(|s| s.as_str()),
            Some("application/x-www-form-urlencoded")
        );
    }

    /// 已编码表单分量保持原样（对齐原版 NetworkUtils.encodedForm）。
    #[test]
    fn test_preencoded_post_form_preserved() {
        let url = AnalyzeUrl::parse(
            r#"https://kgbook.com/e/search/index.php,{"method":"POST","body":"keyboard=一念&show=title%2Cbooksay%2Cbookwriter&submit=%E6%90%9C%E7%B4%A2"}"#,
            &HashMap::new(),
            1,
        ).unwrap();
        assert_eq!(url.request_body(), "keyboard=%E4%B8%80%E5%BF%B5&show=title%2Cbooksay%2Cbookwriter&submit=%E6%90%9C%E7%B4%A2");
    }

    /// UTF-8 表单编码保留 Java URLEncoder 的 *，且逗号正常百分号编码。
    #[test]
    fn test_utf8_form_matches_java_urlencoder_safe_set() {
        let url = AnalyzeUrl::parse(
            r#"https://example.com/post,{"method":"POST","body":"value=a*b,c~ d"}"#,
            &HashMap::new(),
            1,
        )
        .unwrap();
        assert_eq!(url.request_body(), "value=a*b%2Cc%7E+d");

        let safe = AnalyzeUrl::parse(
            r#"https://example.com/post,{"method":"POST","body":"value=a-b_c.d"}"#,
            &HashMap::new(),
            1,
        )
        .unwrap();
        assert_eq!(safe.request_body(), "value=a-b_c.d");
    }

    // --- 8. 绝对 URL 拼接 ---
    #[test]
    fn test_absolute_url() {
        assert_eq!(
            AnalyzeUrl::get_absolute_url("https://example.com/path/", "page.html"),
            "https://example.com/path/page.html"
        );
        assert_eq!(
            AnalyzeUrl::get_absolute_url("https://example.com/path/", "/absolute.html"),
            "https://example.com/absolute.html"
        );
        assert_eq!(
            AnalyzeUrl::get_absolute_url("https://example.com", "//cdn.example.com/file"),
            "https://cdn.example.com/file"
        );
        assert_eq!(
            AnalyzeUrl::get_absolute_url("", "https://other.com/page"),
            "https://other.com/page"
        );
        // 书源 URL 带 # 唯一后缀时，相对 path 不得拼进 fragment — Reasonix
        assert_eq!(
            AnalyzeUrl::get_absolute_url(
                "http://www.95dushu.info#wy18-1001",
                "/modules/article/search.php?ie=gbk&searchkey=x"
            ),
            "http://www.95dushu.info/modules/article/search.php?ie=gbk&searchkey=x"
        );
        assert_eq!(
            AnalyzeUrl::get_absolute_url(
                "https://www.bookxuan.com#🎃",
                "modules/article/search.php"
            ),
            "https://www.bookxuan.com/modules/article/search.php"
        );
        assert_eq!(
            AnalyzeUrl::get_absolute_url("http://www.dongtanxs.com##", "/search?q=1"),
            "http://www.dongtanxs.com/search?q=1"
        );
        // JS 把 path/query 拼进 #tag fragment 后须提回权威 URL
        assert_eq!(
            AnalyzeUrl::normalize_book_source_tag_url("http://www.yxgxs.org#🎃?searchkey=一念"),
            "http://www.yxgxs.org?searchkey=一念"
        );
        assert_eq!(
            AnalyzeUrl::normalize_book_source_tag_url("http://www.yxgxs.org#🎃/search.php?q=1"),
            "http://www.yxgxs.org/search.php?q=1"
        );
        assert_eq!(
            AnalyzeUrl::normalize_book_source_tag_url("http://www.yxgxs.org#🎃"),
            "http://www.yxgxs.org"
        );
    }

    // --- 9. URL 与 JSON 选项分离 ---
    #[test]
    fn test_split_url_option() {
        let (url, opt) = AnalyzeUrl::split_url_option(r#"https://example.com,{"method":"POST"}"#);
        assert_eq!(url, "https://example.com");
        assert!(opt.is_some());
        assert_eq!(opt.unwrap(), r#"{"method":"POST"}"#);

        let (url2, opt2) = AnalyzeUrl::split_url_option("https://example.com/path");
        assert_eq!(url2, "https://example.com/path");
        assert!(opt2.is_none());
    }

    // --- 10. 关键字替换 ---
    #[test]
    fn test_keyword_replacement() {
        let url = AnalyzeUrl::new(
            "https://example.com/search?q=searchKey",
            Some("rust"),
            None,
            "",
            None,
        );
        assert!(url.url().contains("q=rust"));
    }

    // --- 11. @Body 提取 ---
    #[test]
    fn test_body_extraction() {
        let (url, headers, body) =
            AnalyzeUrl::extract_config(r#"https://example.com/api @Body:{"key":"value"}"#);
        assert_eq!(url, "https://example.com/api");
        assert!(headers.is_empty());
        assert_eq!(body.unwrap(), r#""key":"value""#);
    }

    // --- 12. 查询参数解析 ---
    #[test]
    fn test_query_params() {
        let url = AnalyzeUrl::new(
            "https://example.com/search?q=test&page=1&sort=desc",
            None,
            None,
            "",
            None,
        );
        assert_eq!(url.url_no_query(), "https://example.com/search");
        assert_eq!(url.query_params().get("q"), Some(&"test".to_string()));
        assert_eq!(url.query_params().get("page"), Some(&"1".to_string()));
        assert_eq!(url.query_params().get("sort"), Some(&"desc".to_string()));
    }

    // --- 13. apply_pipes 静态方法 ---
    #[test]
    fn test_apply_pipes_empty() {
        assert_eq!(AnalyzeUrl::apply_pipes("hello", &[]), "hello");
    }

    #[test]
    fn test_apply_pipes_urlencode() {
        assert_eq!(
            AnalyzeUrl::apply_pipes("hello world", &["urlencode"]),
            "hello%20world"
        );
    }

    #[test]
    fn test_apply_pipes_base64() {
        assert_eq!(AnalyzeUrl::apply_pipes("hello", &["base64"]), "aGVsbG8=");
    }

    #[test]
    fn test_apply_pipes_md5() {
        assert_eq!(
            AnalyzeUrl::apply_pipes("123456", &["md5"]),
            "e10adc3949ba59abbe56e057f20f883e"
        );
    }

    // --- 14. 相对路径拼接 ---
    #[test]
    fn test_relative_url_with_base() {
        let url = AnalyzeUrl::new(
            "/api/search?q=test",
            None,
            None,
            "https://example.com/path/",
            None,
        );
        assert_eq!(url.url(), "https://example.com/api/search?q=test");
        // 无 path 的 host + 无前导 / 的相对路径（拷贝漫画 statics/...）
        assert_eq!(
            AnalyzeUrl::get_absolute_url("https://www.copymanga.site", "statics/search.aspx?key=x"),
            "https://www.copymanga.site/statics/search.aspx?key=x"
        );
    }

    /// parse() 必须读取 variables.baseUrl，否则相对 searchUrl 原样发出
    #[test]
    fn test_parse_relative_url_uses_base_url_variable() {
        let mut vars = HashMap::new();
        vars.insert("key".to_string(), "一人之下".to_string());
        vars.insert("page".to_string(), "1".to_string());
        vars.insert("baseUrl".to_string(), "https://www.manwa.me".to_string());
        let url = AnalyzeUrl::parse("/api/search?keyword={key}&page={page}", &vars, 1).unwrap();
        assert!(
            url.url().starts_with("https://www.manwa.me/api/search?"),
            "url={}",
            url.url()
        );
        assert!(
            url.url().contains("一人之下") || url.url().contains("%E4%B8%80"),
            "url={}",
            url.url()
        );
    }

    // --- 15. Angle bracket variable ---
    #[test]
    fn test_angle_bracket_var() {
        let mut vars = HashMap::new();
        vars.insert("category".to_string(), "fiction".to_string());

        let url = AnalyzeUrl::parse("https://example.com/books/<category>/list", &vars, 1).unwrap();
        assert_eq!(url.url(), "https://example.com/books/fiction/list");
    }

    // --- 16. data: URI 解析 ---
    #[test]
    fn test_parse_data_uri_base64() {
        // "hello" 的 base64 编码是 "aGVsbG8="
        let uri = "data:text/plain;base64,aGVsbG8=";
        let result = AnalyzeUrl::parse_data_uri(uri).unwrap();
        assert_eq!(result.mime_type, "text/plain");
        assert_eq!(result.charset, "utf-8");
        assert!(result.is_base64);
        assert_eq!(result.data, b"hello");
    }

    #[test]
    fn test_parse_data_uri_html_base64() {
        // "<html>" 的 base64 编码是 "PGh0bWw+"
        let uri = "data:text/html;base64,PGh0bWw+";
        let result = AnalyzeUrl::parse_data_uri(uri).unwrap();
        assert_eq!(result.mime_type, "text/html");
        assert!(result.is_base64);
        assert_eq!(result.data, b"<html>");
    }

    #[test]
    fn test_parse_data_uri_plain_text() {
        let uri = "data:text/plain;charset=utf-8,hello%20world";
        let result = AnalyzeUrl::parse_data_uri(uri).unwrap();
        assert_eq!(result.mime_type, "text/plain");
        assert_eq!(result.charset, "utf-8");
        assert!(!result.is_base64);
        assert_eq!(result.data, b"hello world");
    }

    #[test]
    fn test_parse_data_uri_not_data() {
        assert!(AnalyzeUrl::parse_data_uri("https://example.com").is_none());
    }

    #[test]
    fn test_parse_data_uri_image_png() {
        // 1x1 像素 PNG 的 base64
        let uri = "data:image/png;base64,iVBORw0KGgo=";
        let result = AnalyzeUrl::parse_data_uri(uri).unwrap();
        assert_eq!(result.mime_type, "image/png");
        assert!(result.is_base64);
    }

    // --- 17. is_data_uri 和 get_byte_array_if_data_uri ---
    #[test]
    fn test_is_data_uri() {
        let url = AnalyzeUrl::new("data:text/plain;base64,aGVsbG8=", None, None, "", None);
        assert!(url.is_data_uri());
        let bytes = url.get_byte_array_if_data_uri().unwrap();
        assert_eq!(bytes, b"hello");
    }

    #[test]
    fn test_not_data_uri() {
        let url = AnalyzeUrl::new("https://example.com/page", None, None, "", None);
        assert!(!url.is_data_uri());
        assert!(url.get_byte_array_if_data_uri().is_none());
    }

    // --- P2-15：`data:;base64,`（空 mime）复现矩阵（parser 侧） ---
    //
    // 原版对照：`AppPattern.dataUriRegex = ^data:.*?;base64,(.*)`（大小写敏感，
    // `.*?` 可匹配空 mime）+ `AnalyzeUrl.getByteArrayIfDataUri` 前置
    // `urlNoQuery.startsWith("data:")`（AnalyzeUrl.kt:666-677）。
    // 设备报错文案来自 reqwest，说明漏判不在本层；本组用例钉死 parser 侧
    // 各形态的判定/解码语义，防止修复时误改。

    /// 矩阵 1：空 mime（`data:;base64,`，猫眼看书形态）必须识别为 data URI
    /// 且可本地解码（原版 `.*?` 匹配空 mime，同理命中）。
    #[test]
    fn test_p2_15_empty_mime_base64_recognized_and_decoded() {
        let b64 = "eyJuYW1lIjoib2sifQ=="; // {"name":"ok"}
        let url = AnalyzeUrl::parse(&format!("data:;base64,{b64}"), &HashMap::new(), 1).unwrap();
        assert!(url.is_data_uri(), "空 mime 也须识别为 data URI");
        assert_eq!(
            url.url(),
            format!("data:;base64,{b64}"),
            "data URI 不得拼到书源域名"
        );
        let bytes = url
            .get_byte_array_if_data_uri()
            .expect("空 mime base64 应可本地解码");
        assert_eq!(bytes, br#"{"name":"ok"}"#);
    }

    /// 矩阵 1b：空 mime + `,{"type":...}` 选项（猫眼分类 URL 精确形态）：
    /// 选项须能分离、data 段不受选项逗号污染。
    #[test]
    fn test_p2_15_empty_mime_with_type_option_split() {
        let b64 = "L25vdmVsP3NvcnQ9MSZwYWdlPTE="; // /novel?sort=1&page=1
        let template = format!("data:;base64,{b64},{{\"type\":\"maoyankanshu\"}}");
        let url = AnalyzeUrl::parse(&template, &HashMap::new(), 1).unwrap();
        assert!(url.is_data_uri());
        assert_eq!(url.response_type(), Some("maoyankanshu"));
        let bytes = url
            .get_byte_array_if_data_uri()
            .expect("带选项的空 mime base64 应可解码");
        assert_eq!(String::from_utf8_lossy(&bytes), "/novel?sort=1&page=1");
    }

    /// 矩阵 2：有 mime（`data:application/json;base64,`）现状应 OK，不回归。
    #[test]
    fn test_p2_15_mime_base64_still_ok() {
        let b64 = "eyJuYW1lIjoib2sifQ==";
        let url = AnalyzeUrl::parse(
            &format!("data:application/json;base64,{b64}"),
            &HashMap::new(),
            1,
        )
        .unwrap();
        assert!(url.is_data_uri());
        let bytes = url.get_byte_array_if_data_uri().unwrap();
        assert_eq!(bytes, br#"{"name":"ok"}"#);
        let parsed =
            AnalyzeUrl::parse_data_uri(&format!("data:application/json;base64,{b64}")).unwrap();
        assert_eq!(parsed.mime_type, "application/json");
        assert!(parsed.is_base64);
    }

    /// 矩阵 3：非 base64（`data:text/plain,hello`）——**已登记的超集差异**：
    /// 原版 dataUriRegex 要求 `;base64,`，不匹配 → `getByteArrayIfDataUri`
    /// 返回 null → 走网络路径（OkHttp 对 data: 协议同样报错）；
    /// 我方 `parse_data_uri` 按 URL 编码纯文本本地解码（dict/cover 规则依赖，
    /// 见 `test_data_uri_html_payload_not_mangled_by_page_replace`）。
    /// 此处钉死我方现状：识别 + 本地解码（更宽松，非 15 号漏判点，不改）。
    #[test]
    fn test_p2_15_non_base64_documented_superset_behavior() {
        let url = AnalyzeUrl::parse("data:text/plain,hello", &HashMap::new(), 1).unwrap();
        assert!(
            url.is_data_uri(),
            "前缀命中即判 data URI（与原版 guard 同口径）"
        );
        let bytes = url.get_byte_array_if_data_uri().unwrap();
        assert_eq!(
            bytes, b"hello",
            "非 base64 形态我方按 URL 编码纯文本解码（超集）"
        );
    }

    /// 矩阵 4：大小写敏感度核对（两版均小写敏感；此处记录差异面）。
    #[test]
    fn test_p2_15_case_sensitivity_matches_upstream() {
        // `DATA:;BASE64,`：原版 startsWith("data:") 即不命中 → 网络路径；
        // 我方 starts_with 同样不命中 → 非 data URI（按相对路径处理）。
        let upper = AnalyzeUrl::parse("DATA:;BASE64,aGVsbG8=", &HashMap::new(), 1).unwrap();
        assert!(!upper.is_data_uri(), "大写 scheme 两版一致不判 data URI");

        // `data:;BASE64,`：前缀命中但 base64 标记大小写不匹配——
        // 原版正则 `.*?;base64,` 不命中 → 网络路径；我方落非 base64 分支
        // （URL 编码文本解码）。已登记超集差异：不把 `MQ==` 解成 base64。
        let parsed = AnalyzeUrl::parse_data_uri("data:;BASE64,MQ==").unwrap();
        assert!(!parsed.is_base64, "base64 标记大小写敏感（对齐原版正则）");
        assert_eq!(parsed.data, b"MQ==", "不得按 base64 解码为 M");
    }

    /// 矩阵 5：前导/尾随空白——原版 `getAbsoluteURL` 内 `relativePath.trim()`，
    /// 我方 `analyze_url()` 对 rule_url trim；两版均应正常识别解码。
    #[test]
    fn test_p2_15_surrounding_whitespace_trimmed() {
        let b64 = "aGVsbG8="; // hello
        let url =
            AnalyzeUrl::parse(&format!("  \tdata:;base64,{b64}  "), &HashMap::new(), 1).unwrap();
        assert!(url.is_data_uri(), "前导/尾随空白应被裁剪后识别");
        let bytes = url.get_byte_array_if_data_uri().unwrap();
        assert_eq!(bytes, b"hello");
    }

    // --- 18. WebView 选项解析 ---
    #[test]
    fn test_webview_option_true() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/page,{"webView":true,"webJs":"document.body.innerHTML","webViewDelayTime":1000}"#,
            None,
            None,
            "",
            None,
        );
        assert!(url.use_web_view());
        assert_eq!(url.web_js(), Some("document.body.innerHTML"));
        assert_eq!(url.web_view_delay_time(), 1000);
    }

    #[test]
    fn test_webview_option_string() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/page,{"webView":"true"}"#,
            None,
            None,
            "",
            None,
        );
        assert!(url.use_web_view());
    }

    #[test]
    fn test_webview_option_false() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/page,{"webView":false}"#,
            None,
            None,
            "",
            None,
        );
        assert!(!url.use_web_view());
    }

    #[test]
    fn test_webview_option_string_false() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/page,{"webView":"false"}"#,
            None,
            None,
            "",
            None,
        );
        assert!(!url.use_web_view());
    }

    /// P3-4（对齐上游 `useWebView()`，AnalyzeUrl.kt:926-931）：只有不写、
    /// 空字符串、`false`、`"false"` 表示关闭，其余（含 `"0"`、数字、其他
    /// 字符串）一律开启。审查修正前 `"0"` 被误当关闭——本用例钉死矩阵。
    #[test]
    fn test_webview_option_value_matrix() {
        // 开启族："1"/"0"（P3-4 修正点）、数字、其他字符串
        for raw in [
            r#"{"webView":"1"}"#,
            r#"{"webView":"0"}"#,
            r#"{"webView":1}"#,
            r#"{"webView":0}"#,
            r#"{"webView":"yes"}"#,
        ] {
            let url = AnalyzeUrl::new(
                &format!("https://example.com/page,{raw}"),
                None,
                None,
                "",
                None,
            );
            assert!(url.use_web_view(), "应开启: {raw}");
        }
        // 关闭族：空字符串 / false / "false" / null（上游 when 的 null 分支）
        for raw in [
            r#"{"webView":""}"#,
            r#"{"webView":false}"#,
            r#"{"webView":"false"}"#,
            r#"{"webView":null}"#,
        ] {
            let url = AnalyzeUrl::new(
                &format!("https://example.com/page,{raw}"),
                None,
                None,
                "",
                None,
            );
            assert!(!url.use_web_view(), "应关闭: {raw}");
        }
        // 不写：关闭
        let url = AnalyzeUrl::new("https://example.com/page", None, None, "", None);
        assert!(!url.use_web_view(), "不写应关闭");
    }

    /// P3-4 边界补充：`"0"` 开启时 webJs/延时等其余选项照常解析
    /// （与 `true` 路径共用同一字段提取，无 `"0"` 专属副作用）。
    #[test]
    fn test_webview_option_zero_with_other_fields() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/page,{"webView":"0","webJs":"document.body.innerHTML","webViewDelayTime":300}"#,
            None,
            None,
            "",
            None,
        );
        assert!(url.use_web_view());
        assert_eq!(url.web_js(), Some("document.body.innerHTML"));
        assert_eq!(url.web_view_delay_time(), 300);
    }

    // --- 19. UrlOption 新增字段解析 ---
    #[test]
    fn test_url_option_js_field() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"js":"url + '/v2'"}"#,
            None,
            None,
            "",
            None,
        );
        assert_eq!(url.url_js(), Some("url + '/v2'"));
    }

    #[test]
    fn test_url_option_body_js_field() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"bodyJs":"result.replace('old','new')"}"#,
            None,
            None,
            "",
            None,
        );
        assert_eq!(url.body_js(), Some("result.replace('old','new')"));
    }

    /// 批2a：`eval_body_js` 以响应正文作 `result` 绑定求值，结果替换正文
    struct BodyJsRecordingExecutor {
        seen: std::sync::Mutex<Vec<(String, String)>>,
        fail: bool,
    }

    impl crate::analyze_rule::JsExecutor for BodyJsRecordingExecutor {
        fn execute_js(&self, js_code: &str) -> Result<String, String> {
            Ok(js_code.to_string())
        }

        fn execute_js_with_result(
            &self,
            js_code: &str,
            result_json: &str,
        ) -> Result<String, String> {
            self.seen
                .lock()
                .unwrap()
                .push((js_code.to_string(), result_json.to_string()));
            if self.fail {
                return Err("boom".into());
            }
            Ok(format!("[{result_json}]"))
        }
    }

    #[test]
    fn test_eval_body_js_binds_result_and_returns_transformed_body() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"bodyJs":"result.replace('old','new')"}"#,
            None,
            None,
            "",
            None,
        );
        let ex = BodyJsRecordingExecutor {
            seen: std::sync::Mutex::new(Vec::new()),
            fail: false,
        };
        let out = url.eval_body_js("old-body", &ex).expect("bodyJs 应成功");
        assert_eq!(out, "[\"old-body\"]");
        let seen = ex.seen.lock().unwrap();
        assert_eq!(seen.len(), 1);
        assert!(seen[0].0.contains("result.replace('old','new')"));
        assert!(
            seen[0]
                .0
                .contains("globalThis.baseUrl = \"https://example.com/api\""),
            "baseUrl 绑定应注入: {}",
            seen[0].0
        );
        assert_eq!(
            seen[0].1, "\"old-body\"",
            "result 绑定为响应正文 JSON 字符串"
        );
    }

    /// P3-3：`key`/`page` 构造参数绑定——搜索/发现有值，详情/目录/正文为
    /// null（上游 AnalyzeUrl.kt:401-402 + WebBook.kt:68/142/222/322/448）。
    /// `page` 可解析为整数时渲染为数字字面量（对齐上游 `Int?`）。
    #[test]
    fn test_eval_body_js_binds_key_and_page_from_constructor_args() {
        // 搜索形态：构造参数 key + page 有值（AnalyzeUrl::new）
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"bodyJs":"key + '/' + page"}"#,
            Some("rust"),
            Some(3),
            "",
            None,
        );
        let ex = BodyJsRecordingExecutor {
            seen: std::sync::Mutex::new(Vec::new()),
            fail: false,
        };
        url.eval_body_js("body", &ex).expect("bodyJs 应成功");
        let seen = ex.seen.lock().unwrap();
        assert!(
            seen[0].0.contains("globalThis.key = \"rust\""),
            "key 绑定应注入: {}",
            seen[0].0
        );
        assert!(
            seen[0].0.contains("globalThis.page = 3"),
            "page 应渲染为数字字面量: {}",
            seen[0].0
        );
    }

    #[test]
    fn test_eval_body_js_key_page_null_without_args() {
        // 详情/目录/正文形态：构造参数不传 key/page → null（parse 的 page=1
        // 参数仅用于页码列表替换，不得误绑定 page）
        let url = AnalyzeUrl::parse(
            r#"https://example.com/api,{"bodyJs":"page"}"#,
            &HashMap::new(),
            1,
        )
        .unwrap();
        let ex = BodyJsRecordingExecutor {
            seen: std::sync::Mutex::new(Vec::new()),
            fail: false,
        };
        url.eval_body_js("body", &ex).expect("bodyJs 应成功");
        let seen = ex.seen.lock().unwrap();
        assert!(
            seen[0].0.contains("globalThis.key = null"),
            "未传 key 应为 null: {}",
            seen[0].0
        );
        assert!(
            seen[0].0.contains("globalThis.page = null"),
            "parse 的 page=1 参数不应误绑 page（应为 null）: {}",
            seen[0].0
        );
    }

    #[test]
    fn test_eval_body_js_key_page_from_variables() {
        // 搜索/发现 JS 路径：js_adapter 向变量表注入 key/page → 从原始变量表
        // 捕获（先于 page 合并）。非整数字符串按 JSON 字符串渲染（对齐上游
        // extraParams `toIntOrNull() ?: value` 口径）。
        let mut vars = HashMap::new();
        vars.insert("key".to_string(), "kw".to_string());
        vars.insert("page".to_string(), "2".to_string());
        let url =
            AnalyzeUrl::parse(r#"https://example.com/api,{"bodyJs":"key"}"#, &vars, 1).unwrap();
        let ex = BodyJsRecordingExecutor {
            seen: std::sync::Mutex::new(Vec::new()),
            fail: false,
        };
        url.eval_body_js("body", &ex).expect("bodyJs 应成功");
        let seen = ex.seen.lock().unwrap();
        assert!(
            seen[0].0.contains("globalThis.key = \"kw\""),
            "变量表 key 应捕获: {}",
            seen[0].0
        );
        assert!(
            seen[0].0.contains("globalThis.page = 2"),
            "变量表整数 page 应渲染为数字: {}",
            seen[0].0
        );

        // 非整数 page → JSON 字符串字面量
        let mut vars2 = HashMap::new();
        vars2.insert("page".to_string(), "abc".to_string());
        let url2 =
            AnalyzeUrl::parse(r#"https://example.com/api,{"bodyJs":"page"}"#, &vars2, 1).unwrap();
        let ex2 = BodyJsRecordingExecutor {
            seen: std::sync::Mutex::new(Vec::new()),
            fail: false,
        };
        url2.eval_body_js("body", &ex2).expect("bodyJs 应成功");
        let seen2 = ex2.seen.lock().unwrap();
        assert!(
            seen2[0].0.contains("globalThis.page = \"abc\""),
            "非整数 page 应渲染为字符串: {}",
            seen2[0].0
        );
    }

    /// P3-3：`cookie` 全局对象前导绑定——形态与书源 setup 脚本的 cookie
    /// 一致（委托引擎内置 java.* 原语）；typeof 守卫：setup 已注入同形态
    /// 对象时不覆盖。
    #[test]
    fn test_eval_body_js_cookie_binding_preamble() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"bodyJs":"cookie.getCookie('https://x.test')"}"#,
            None,
            None,
            "",
            None,
        );
        let ex = BodyJsRecordingExecutor {
            seen: std::sync::Mutex::new(Vec::new()),
            fail: false,
        };
        url.eval_body_js("body", &ex).expect("bodyJs 应成功");
        let seen = ex.seen.lock().unwrap();
        assert!(
            seen[0]
                .0
                .contains("typeof globalThis.cookie === 'undefined'"),
            "cookie 绑定应带 typeof 守卫（不覆盖 setup 注入）: {}",
            seen[0].0
        );
        assert!(
            seen[0].0.contains("getCookie: function(url, key)"),
            "cookie 对象应含 getCookie: {}",
            seen[0].0
        );
        assert!(
            seen[0].0.contains("java.getCookie"),
            "cookie 方法应委托引擎内置 java.* 原语: {}",
            seen[0].0
        );
    }

    #[test]
    fn test_eval_body_js_absent_passthrough_and_error_propagates() {
        let plain = AnalyzeUrl::new("https://example.com/api", None, None, "", None);
        let ex = BodyJsRecordingExecutor {
            seen: std::sync::Mutex::new(Vec::new()),
            fail: true,
        };
        assert_eq!(
            plain.eval_body_js("keep", &ex).unwrap(),
            "keep",
            "未配置 bodyJs 原样返回"
        );
        assert!(ex.seen.lock().unwrap().is_empty());

        let with_js = AnalyzeUrl::new(
            r#"https://example.com/api,{"bodyJs":"throw new Error('x')"}"#,
            None,
            None,
            "",
            None,
        );
        let err = with_js
            .eval_body_js("body", &ex)
            .expect_err("JS 失败应上抛 JsEngine");
        assert!(matches!(err, LegadoError::JsEngine(_)));
        assert!(err.to_string().contains("bodyJs 执行失败"));
    }

    #[test]
    fn test_url_option_dns_ip_field() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"dnsIp":"1.2.3.4"}"#,
            None,
            None,
            "",
            None,
        );
        assert_eq!(url.dns_ip(), Some("1.2.3.4"));
    }

    #[test]
    fn test_url_option_server_id_field() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"serverID":42}"#,
            None,
            None,
            "",
            None,
        );
        assert_eq!(url.server_id(), Some(42));
    }

    #[test]
    fn test_data_uri_with_option_is_data_uri() {
        // 书山 bookUrl 形态：data:detailsUrl;base64,<base64JSON>,{"type":"susan"}
        let url = r#"data:detailsUrl;base64,eyJ1cmwiOiJodHRwczovL3YxLnZvc3NjLmNvbS9kZXRhaWwifQ==,{"type":"susan"}"#;
        let parsed = AnalyzeUrl::parse(url, &HashMap::new(), 1).unwrap();
        eprintln!(
            "url_no_query=<{}> url=<{}>",
            parsed.url_no_query(),
            parsed.url()
        );
        assert!(parsed.is_data_uri(), "is_data_uri 应为 true");
        let bytes = parsed.get_byte_array_if_data_uri().unwrap();
        assert_eq!(
            String::from_utf8(bytes).unwrap(),
            r#"{"url":"https://v1.vossc.com/detail"}"#
        );
    }

    #[test]
    fn test_url_option_type_maps_response_type() {
        // G12：URL 选项 ,{"type":"hex"} → response_type（而非 content_type）
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"type":"hex"}"#,
            None,
            None,
            "",
            None,
        );
        assert_eq!(url.response_type(), Some("hex"));
        assert_eq!(url.content_type(), None);
    }

    // --- 20. JS 内嵌执行 (analyze_js) ---

    /// 测试用 Mock JS 执行器
    struct MockJsExecutor;

    impl crate::analyze_rule::JsExecutor for MockJsExecutor {
        fn execute_js(&self, js_code: &str) -> Result<String, String> {
            // 简单模拟：如果包含 "1+1" 返回 "2"
            if js_code.contains("1+1") {
                Ok("2".to_string())
            } else if js_code.contains("'hello'+' world'") {
                Ok("hello world".to_string())
            } else if js_code.contains("url") {
                Ok("https://result.example.com".to_string())
            } else {
                Ok(js_code.to_string())
            }
        }
    }

    #[test]
    fn test_analyze_js_at_js_syntax() {
        let executor = MockJsExecutor;
        // @js: 语法：整个 URL 是 JS 表达式
        let result = AnalyzeUrl::analyze_js("@js:1+1", &executor);
        assert_eq!(result, "2");
    }

    #[test]
    fn test_analyze_js_tag_syntax() {
        let executor = MockJsExecutor;
        // <js>...</js> 语法
        let result = AnalyzeUrl::analyze_js("<js>1+1</js>", &executor);
        assert_eq!(result, "2");
    }

    #[test]
    fn test_analyze_js_with_result_ref() {
        let executor = MockJsExecutor;
        // <js>...</js> 之间的文本中的 @result 会被替换为上一步 JS 执行结果
        // 第一个 <js>1+1</js> 执行得到 "2"
        // 中间文本 "https://@result.com" 中的 @result 被替换为 "2"
        let result = AnalyzeUrl::analyze_js("<js>1+1</js>https://@result.com", &executor);
        assert_eq!(result, "https://2.com");
    }

    #[test]
    fn test_analyze_js_no_js() {
        let executor = MockJsExecutor;
        // 没有 JS 标记，原样返回
        let result = AnalyzeUrl::analyze_js("https://example.com/page", &executor);
        assert_eq!(result, "https://example.com/page");
    }

    /// Recording Mock：断言注入了 URI-eval 兼容前导，并模拟回退/报错语义
    ///（不引入 quickjs；生产 prologue 字符串由 analyze_js_with_error 拼入脚本）。
    struct UriEvalCompatRecordingExecutor {
        last_code: std::sync::Mutex<String>,
    }

    impl UriEvalCompatRecordingExecutor {
        fn new() -> Self {
            Self {
                last_code: std::sync::Mutex::new(String::new()),
            }
        }

        fn last_code(&self) -> String {
            self.last_code.lock().unwrap().clone()
        }
    }

    impl crate::analyze_rule::JsExecutor for UriEvalCompatRecordingExecutor {
        fn execute_js(&self, js_code: &str) -> Result<String, String> {
            *self.last_code.lock().unwrap() = js_code.to_string();
            // 生产路径必须注入兼容包装，否则本 mock 直接失败
            if !js_code.contains("__legadoEvalUriFallback")
                || !js_code.contains("__legadoNativeEval")
            {
                return Err("缺少 URI-eval 兼容前导".to_string());
            }
            // 裸 URI：eval(String(Reload('https://...'))) → 兼容包装回退原串
            if let Some(start) = js_code.find("Reload('") {
                let rest = &js_code[start + "Reload('".len()..];
                if let Some(end) = rest.find("')") {
                    let url = &rest[..end];
                    if url.starts_with("http://") || url.starts_with("https://") {
                        return Ok(url.to_string());
                    }
                }
            }
            // 非 URI 非法 eval：包装不得吞错，须向上返回
            if js_code.contains("eval('@@@not-a-uri')") {
                return Err("unexpected token in expression".to_string());
            }
            Err("mock 未识别的脚本".to_string())
        }
    }

    /// parser 层：`eval(String(Reload('https://...')))` 裸 URI 回退（非仅 ffi 间接覆盖）
    #[test]
    fn test_analyze_js_eval_reload_bare_uri_fallback() {
        let executor = UriEvalCompatRecordingExecutor::new();
        let template = "<js>eval(String(Reload('https://api.example.com/search?q=test')))</js>";
        let (out, err) = AnalyzeUrl::analyze_js_with_error(template, &executor, &HashMap::new());
        assert!(err.is_none(), "裸 URI 回退不应报错: {err:?}");
        let code = executor.last_code();
        assert!(
            code.contains("__legadoEvalUriFallback") && code.contains("__legadoNativeEval"),
            "应注入 URI-eval 兼容前导: {code}"
        );
        assert!(
            code.contains("Reload('https://api.example.com/search?q=test')"),
            "应保留原 Reload 调用: {code}"
        );
        assert_eq!(out, "https://api.example.com/search?q=test");
    }

    /// 边界：非 URI 的非法 eval 仍返回错误，兼容包装不得吞掉
    #[test]
    fn test_analyze_js_eval_non_uri_error_not_swallowed() {
        let executor = UriEvalCompatRecordingExecutor::new();
        let template = "<js>eval('@@@not-a-uri')</js>";
        let (_out, err) = AnalyzeUrl::analyze_js_with_error(template, &executor, &HashMap::new());
        let err = err.expect("非 URI 非法 eval 应保留错误");
        assert!(
            err.contains("unexpected token"),
            "应透传引擎/模拟错误而非静默成功: {err}"
        );
        let code = executor.last_code();
        assert!(
            code.contains("__legadoEvalUriFallback"),
            "即使失败路径也应已注入兼容前导: {code}"
        );
        // parse_with_js 须上抛，禁止当成功 URL
        let parsed = AnalyzeUrl::parse_with_js(template, &HashMap::new(), 1, &executor);
        assert!(
            parsed.is_err(),
            "非 URI 非法 eval 经 parse_with_js 应失败: {}",
            parsed.err().map(|e| e.to_string()).unwrap_or_default()
        );
    }

    /// 内嵌 @js/<js> 必须注入前一段 result（对齐 Kotlin evalJS(js, result)）。
    #[test]
    fn test_inline_js_receives_previous_result_binding() {
        let executor = EchoJsExecutor;
        let template =
            "https://example.com/e/search/index.php,{\"method\":\"POST\"}\n@js:String(result)";
        let (out, err) = AnalyzeUrl::analyze_js_with_error(template, &executor, &HashMap::new());
        assert!(err.is_none(), "JS 不应失败: {err:?}");
        assert!(out.contains("globalThis.result = \"https://example.com/e/search/index.php,{\\\"method\\\":\\\"POST\\\"}"), "应注入完整 URL option 前缀: {out}");
        assert!(
            !out.contains("globalThis.result = \"@js:"),
            "result 不应绑定 JS 块自身: {out}"
        );
    }

    // --- 21. parse_with_js ---
    #[test]
    fn test_parse_with_js() {
        let executor = MockJsExecutor;
        let vars = HashMap::new();
        let url = AnalyzeUrl::parse_with_js("@js:1+1", &vars, 1, &executor).unwrap();
        // JS 执行结果 "2" 作为 URL
        assert_eq!(url.url(), "2");
    }

    /// 原样返回收到的 JS 代码，用于断言变量注入形态
    struct EchoJsExecutor;

    impl crate::analyze_rule::JsExecutor for EchoJsExecutor {
        fn execute_js(&self, js_code: &str) -> Result<String, String> {
            Ok(js_code.to_string())
        }
    }

    /// 总是失败，用于断言求值失败空串回退
    struct FailJsExecutor;

    impl crate::analyze_rule::JsExecutor for FailJsExecutor {
        fn execute_js(&self, _js_code: &str) -> Result<String, String> {
            Err("模拟执行失败".to_string())
        }
    }

    // --- 21.1 {{expression}} 变量注入：纯整数以数字注入（对齐原版 page 数值语义） ---
    #[test]
    fn test_inner_expression_numeric_injection() {
        let mut vars = HashMap::new();
        vars.insert("key".to_string(), "重生".to_string());
        vars.insert("page".to_string(), "2".to_string());
        let out = AnalyzeUrl::replace_inner_expressions_with_js(
            "{{key}}|{{page}}|{{page > 1 ? '/' + page : ''}}",
            &vars,
            &EchoJsExecutor,
        );
        // 简单变量名直接查找（不经过 JS）
        assert!(out.starts_with("重生|2|"), "简单变量应直接替换: {out}");
        let code = &out["重生|2|".len()..];
        assert!(
            code.contains("globalThis.page = 2;"),
            "page 应以数字注入: {code}"
        );
        assert!(
            code.contains("globalThis.key = '重生';"),
            "key 应以字符串注入: {code}"
        );
    }

    // --- 21.2 {{expression}} 求值失败 → 空串（对齐原版 evalJS null → ""） ---
    #[test]
    fn test_inner_expression_fail_to_empty() {
        let vars = HashMap::new();
        let out = AnalyzeUrl::replace_inner_expressions_with_js(
            "pre{{someFn()}}post",
            &vars,
            &FailJsExecutor,
        );
        assert_eq!(out, "prepost");
    }

    // --- 22. parse_with_context (bookName/title 内置变量) ---
    #[test]
    fn test_parse_with_context_book_name() {
        let vars = HashMap::new();
        let ctx = TemplateContext {
            book_name: Some("Rust编程指南".to_string()),
            title: None,
            author: None,
            extra: HashMap::new(),
        };

        let url = AnalyzeUrl::parse_with_context(
            "https://example.com/search?q={bookName}",
            &vars,
            &ctx,
            1,
        )
        .unwrap();
        assert!(url
            .url()
            .contains("Rust%E7%BC%96%E7%A8%8B%E6%8C%87%E5%8D%97"));
    }

    #[test]
    fn test_parse_with_context_title() {
        let vars = HashMap::new();
        let ctx = TemplateContext {
            book_name: None,
            title: Some("第一章".to_string()),
            author: None,
            extra: HashMap::new(),
        };

        let url =
            AnalyzeUrl::parse_with_context("https://example.com/chapter?t={title}", &vars, &ctx, 1)
                .unwrap();
        assert!(url.url().contains("%E7%AC%AC%E4%B8%80%E7%AB%A0"));
    }

    #[test]
    fn test_parse_with_context_author() {
        let vars = HashMap::new();
        let ctx = TemplateContext {
            book_name: None,
            title: None,
            author: Some("张三".to_string()),
            extra: HashMap::new(),
        };

        let url =
            AnalyzeUrl::parse_with_context("https://example.com/author?a={author}", &vars, &ctx, 1)
                .unwrap();
        assert!(url.url().contains("%E5%BC%A0%E4%B8%89"));
    }

    #[test]
    fn test_parse_with_context_extra_vars() {
        let vars = HashMap::new();
        let mut extra = HashMap::new();
        extra.insert("customKey".to_string(), "customValue".to_string());
        let ctx = TemplateContext {
            book_name: None,
            title: None,
            author: None,
            extra,
        };

        let url =
            AnalyzeUrl::parse_with_context("https://example.com/api?k={customKey}", &vars, &ctx, 1)
                .unwrap();
        assert!(url.url().contains("k=customValue"));
    }

    #[test]
    fn test_parse_with_context_merges_variables() {
        let mut vars = HashMap::new();
        vars.insert("page_size".to_string(), "20".to_string());
        let ctx = TemplateContext {
            book_name: Some("测试书".to_string()),
            title: None,
            author: None,
            extra: HashMap::new(),
        };

        let url = AnalyzeUrl::parse_with_context(
            "https://example.com/search?q={bookName}&size={page_size}",
            &vars,
            &ctx,
            1,
        )
        .unwrap();
        assert!(url.url().contains("size=20"));
        assert!(url.url().contains("q="));
    }

    // --- 23. 综合场景：WebView + POST ---
    #[test]
    fn test_webview_post_combined() {
        let url = AnalyzeUrl::new(
            r#"https://example.com/api,{"method":"POST","body":"key=val","webView":true,"webJs":"document.querySelector('#content').innerHTML","webViewDelayTime":500}"#,
            None,
            None,
            "",
            None,
        );
        assert_eq!(url.method(), &RequestMethod::Post);
        assert!(url.use_web_view());
        assert_eq!(
            url.web_js(),
            Some("document.querySelector('#content').innerHTML")
        );
        assert_eq!(url.web_view_delay_time(), 500);
        assert_eq!(url.body(), Some("key=val"));
    }

    // --- 24. data: URI 在 parse 流程中的处理 ---
    #[test]
    fn test_data_uri_in_parse() {
        let vars = HashMap::new();
        let url = AnalyzeUrl::parse("data:text/html;base64,PGh0bWw+", &vars, 1).unwrap();
        assert!(url.is_data_uri());
        let bytes = url.get_byte_array_if_data_uri().unwrap();
        assert_eq!(bytes, b"<html>");
    }

    /// data: URI 含 HTML 标签时，page=1 不得误走 `<...>` 页码列表替换
    #[test]
    fn test_data_uri_html_payload_not_mangled_by_page_replace() {
        let vars = HashMap::new();
        let template =
            "data:text/html;charset=utf-8,<html><body><p id='def'>n. 测试释义</p></body></html>";
        let url = AnalyzeUrl::parse(template, &vars, 1).unwrap();
        let bytes = url.get_byte_array_if_data_uri().unwrap();
        let body = String::from_utf8_lossy(&bytes);
        assert_eq!(
            body,
            "<html><body><p id='def'>n. 测试释义</p></body></html>"
        );
    }
    // --- 25. URL 选项 js 评估路径（3b-4，对齐上游 AnalyzeUrl L274-278）---

    /// 捕获型 Mock：记录 execute_js_with_result 的 (code, result_json) 与
    /// 调用时刻的 current_url 线程局部状态
    struct UrlOptionRecordingExecutor {
        calls: std::sync::Mutex<Vec<(String, String, Option<String>)>>,
        rewrite_to: Option<String>,
    }

    impl UrlOptionRecordingExecutor {
        fn new(rewrite_to: Option<String>) -> Self {
            Self {
                calls: std::sync::Mutex::new(Vec::new()),
                rewrite_to,
            }
        }
    }

    impl crate::analyze_rule::JsExecutor for UrlOptionRecordingExecutor {
        fn execute_js(&self, js_code: &str) -> Result<String, String> {
            // @js:/{{}} 规则窗口：此刻 java.url 应为空串（上游 url 字段未赋值）
            self.calls.lock().unwrap().push((
                js_code.to_string(),
                String::new(),
                super::current_url(),
            ));
            if js_code.contains("buildUrl") {
                return Ok("https://jsout.test/search".to_string());
            }
            Ok(js_code.to_string())
        }

        fn execute_js_with_result(
            &self,
            js_code: &str,
            result_json: &str,
        ) -> Result<String, String> {
            // 选项 js 窗口：此刻 java.url 应为已解析绝对 URL（上游 L235 赋值后）
            self.calls.lock().unwrap().push((
                js_code.to_string(),
                result_json.to_string(),
                super::current_url(),
            ));
            Ok(self.rewrite_to.clone().unwrap_or_default())
        }
    }

    #[test]
    fn test_url_option_js_rewrites_url_and_result_binding() {
        let ex = UrlOptionRecordingExecutor::new(Some("https://rewritten.test/a?x=1".into()));
        let parsed = AnalyzeUrl::parse_with_js(
            "https://origin.test/p,{\"js\":\"source.getKey()\"}",
            &HashMap::new(),
            1,
            &ex,
        )
        .unwrap();
        // 返回值改写 URL（上游 evalJS(jsStr, url)?.let { url = it }）
        assert_eq!(parsed.url(), "https://rewritten.test/a?x=1");
        let calls = ex.calls.lock().unwrap();
        let with_result: Vec<_> = calls.iter().filter(|(_, rj, _)| !rj.is_empty()).collect();
        assert_eq!(with_result.len(), 1, "仅选项 js 走 execute_js_with_result");
        let (code, result_json, cur) = &with_result[0];
        assert_eq!(code, "source.getKey()");
        assert_eq!(
            result_json, "\"https://origin.test/p\"",
            "result 绑定为已解析 URL"
        );
        assert_eq!(
            cur.as_deref(),
            Some("https://origin.test/p"),
            "选项 js 窗口内 java.url = 已解析 URL（上游 java=AnalyzeUrl 实例）"
        );
    }

    /// [天脉漫画修正 | 2026-09-26] URL 选项 js 的 void 类调用（java.toast/
    /// longToast，上游 Kotlin 返回 Unit→null）不得改写 URL：桥侧 toast 曾
    /// 原样返回提示文案 → `{"js":"java.toast('…');"}` 把 URL 改写成文案 →
    /// Url::parse 失败 → reqwest 裸 builder error（实机天脉漫画/大美书网）。
    /// 空返回跳过改写（上游 `evalJS(...)?.toString()?.let` 语义）。
    #[test]
    fn test_url_option_js_void_like_toast_keeps_url() {
        let ex = UrlOptionRecordingExecutor::new(None);
        let parsed = AnalyzeUrl::parse_with_js(
            "https://origin.test/api/front/index/search,{\"js\":\"java.toast('正在搜索漫画，请稍等…');\",\"method\":\"POST\",\"body\":\"key=重生高考前99天\"}",
            &HashMap::new(),
            1,
            &ex,
        )
        .unwrap();
        assert_eq!(
            parsed.url(),
            "https://origin.test/api/front/index/search",
            "void 类返回（空串）不得改写 URL"
        );
        let calls = ex.calls.lock().unwrap();
        let with_result: Vec<_> = calls.iter().filter(|(_, rj, _)| !rj.is_empty()).collect();
        assert_eq!(with_result.len(), 1, "选项 js 恰执行一次");
    }

    #[test]
    fn test_url_rule_window_current_url_empty_then_reset() {
        let ex = UrlOptionRecordingExecutor::new(None);
        let parsed = AnalyzeUrl::parse_with_js("@js:buildUrl()", &HashMap::new(), 1, &ex).unwrap();
        let calls = ex.calls.lock().unwrap();
        assert!(!calls.is_empty(), "@js 规则窗口至少一次调用");
        let (code0, _, cur0) = &calls[0];
        assert!(code0.contains("buildUrl"), "首个调用为 @js 规则窗口");
        assert_eq!(
            cur0.as_deref(),
            Some(""),
            "@js/{{}} 窗口内 java.url 为空串（上游 url 字段未赋值）"
        );
        // parse_with_js 返回后状态机复位：非 URL 窗口不残留上一请求
        assert_eq!(super::current_url(), None);
        assert_eq!(
            parsed.url(),
            "https://jsout.test/search",
            "无选项 js 时保留规则窗口解析出的 URL"
        );
    }

    #[test]
    fn test_url_option_js_pending_headers_landed() {
        struct HeaderPushExecutor;
        impl crate::analyze_rule::JsExecutor for HeaderPushExecutor {
            fn execute_js(&self, js_code: &str) -> Result<String, String> {
                Ok(js_code.to_string())
            }
            fn execute_js_with_result(
                &self,
                _js_code: &str,
                _result_json: &str,
            ) -> Result<String, String> {
                // 模拟 java.headerMap.put('Cookie', 'is_human=x')（#286 语料）
                super::push_pending_request_header("Cookie".to_string(), "is_human=x".to_string());
                super::push_pending_request_header("X-Test".to_string(), "1".to_string());
                Ok(String::new())
            }
        }
        let parsed = AnalyzeUrl::parse_with_js(
            "https://origin.test/s?key={{key}},{\"js\":\"x\"}",
            &HashMap::new(),
            1,
            &HeaderPushExecutor,
        )
        .unwrap();
        assert_eq!(
            parsed.headers().get("Cookie").map(String::as_str),
            Some("is_human=x"),
            "窗口内写入的请求头必须落入 AnalyzeUrl.headers（请求组头生效）"
        );
        assert_eq!(
            parsed.headers().get("X-Test").map(String::as_str),
            Some("1")
        );
        // 收尾已取空：不得残留至下一解析
        assert!(super::take_pending_request_headers().is_empty());
    }

    #[test]
    fn test_set_url_updates_url_no_query() {
        let mut url = AnalyzeUrl::parse("https://a.test/p", &HashMap::new(), 1).unwrap();
        url.set_url("https://b.test/q?x=1");
        assert_eq!(url.url(), "https://b.test/q?x=1");
        assert_eq!(url.url_no_query(), "https://b.test/q?x=1");
    }

    // ─── P0-1 回归：URL 窗口请求头不得跨源/跨调用泄漏 ───────────────────────

    /// 透传执行器：无 @js 模板不会被调用；被调用时原样返回
    struct NoopUrlExecutor;

    impl crate::analyze_rule::JsExecutor for NoopUrlExecutor {
        fn execute_js(&self, js_code: &str) -> Result<String, String> {
            Ok(js_code.to_string())
        }
    }

    /// 书源 A：写入认证头后 JS 立即失败（真实形态：`@js:` 调 jsLib 抛错）
    struct WriteHeaderThenFailExecutor;

    impl crate::analyze_rule::JsExecutor for WriteHeaderThenFailExecutor {
        fn execute_js(&self, _js_code: &str) -> Result<String, String> {
            super::push_pending_request_header(
                "Authorization".to_string(),
                "Bearer source-a-secret".to_string(),
            );
            Err("source A js boom".to_string())
        }
    }

    /// 双源回环：A 写头后 JS 失败 → 同线程 B 成功解析，B 请求头不得含 A 的键。
    ///
    /// 缺陷形态（修复前）：A 的 `Authorization` 残留在线程局部队列，B 的
    /// `parse_with_js` 成功收尾 `take` 后 `headers.insert` → 认证头发往 B 域。
    #[test]
    fn test_failed_url_js_headers_do_not_leak_into_next_source() {
        // 显式复位（防同线程历史残留干扰断言）
        let _ = super::take_pending_request_headers();
        super::set_current_url(None);

        let err = AnalyzeUrl::parse_with_js(
            "@js:sourceA()",
            &HashMap::new(),
            1,
            &WriteHeaderThenFailExecutor,
        )
        .err()
        .expect("A 源 @js: 失败必须上抛");
        assert!(
            err.to_string().contains("URL 模板 JS 执行失败"),
            "失败原因应为 URL 模板 JS 错误: {err}"
        );

        // 同线程紧接着解析书源 B（成功路径）
        let parsed_b =
            AnalyzeUrl::parse_with_js("https://b.test/s", &HashMap::new(), 1, &NoopUrlExecutor)
                .expect("B 源解析应成功");
        assert!(
            parsed_b.headers().get("Authorization").is_none(),
            "A 源失败后残留的 Authorization 不得注入 B 源请求，实际头: {:?}",
            parsed_b.headers()
        );
        assert!(
            parsed_b.headers().is_empty(),
            "B 源不应继承任何窗口外请求头: {:?}",
            parsed_b.headers()
        );
        assert!(
            super::take_pending_request_headers().is_empty(),
            "成功收尾后收集器必须为空"
        );
        assert_eq!(
            super::current_url(),
            None,
            "失败退出后 java.url 状态机必须复位"
        );
    }

    /// 窗口外写入（jsLib 顶层/source evalJS/init）→ 下一次成功解析必须为空。
    #[test]
    fn test_header_write_outside_url_window_is_dropped() {
        let _ = super::take_pending_request_headers();
        super::set_current_url(None);

        // 非 URL 窗口写入：旧实现无条件 push，会污染下一次任意请求
        super::push_pending_request_header("X-Leak".to_string(), "1".to_string());
        assert!(
            super::take_pending_request_headers().is_empty(),
            "窗口外写入必须被 push 门控直接丢弃"
        );

        let parsed =
            AnalyzeUrl::parse_with_js("https://b.test/s", &HashMap::new(), 1, &NoopUrlExecutor)
                .expect("B 源解析应成功");
        assert!(
            parsed.headers().get("X-Leak").is_none(),
            "窗口外写入不得落入下一请求: {:?}",
            parsed.headers()
        );
        assert!(parsed.headers().is_empty());
    }

    /// 入口丢弃陈值：即使收集器在窗口外被塞值（旧版失败残留形态），
    /// `parse_with_js` 入口也必须清空，绝不并入本次请求。
    #[test]
    fn test_stale_headers_are_discarded_on_window_entry() {
        super::set_current_url(None);
        // 直接向线程局部收集器塞陈值（模拟历史缺陷遗留，绕过窗口门控）
        super::PENDING_REQUEST_HEADERS.with(|c| {
            c.borrow_mut()
                .push(("X-Stale".to_string(), "old-source-value".to_string()));
        });

        let parsed =
            AnalyzeUrl::parse_with_js("https://b.test/s", &HashMap::new(), 1, &NoopUrlExecutor)
                .expect("B 源解析应成功");
        assert!(
            parsed.headers().get("X-Stale").is_none(),
            "入口必须丢弃陈值，实际头: {:?}",
            parsed.headers()
        );
        assert!(parsed.headers().is_empty());
    }

    /// parse 阶段失败退出：窗口内已写入的头不得残留给下一次解析。
    ///
    /// 注：当前 `Self::parse` 主体无 `Err` 构造（签名保留 Result 的防御路径），
    /// 故用 `parse_with_js_inner` 注入必失败 parse 闭包覆盖该退出分支；生产
    /// 路径的 guard 收尾与之一致。
    #[test]
    fn test_parse_failure_path_leaves_no_residue() {
        let _ = super::take_pending_request_headers();
        super::set_current_url(None);

        struct WriteHeaderExecutor;
        impl crate::analyze_rule::JsExecutor for WriteHeaderExecutor {
            fn execute_js(&self, js_code: &str) -> Result<String, String> {
                super::push_pending_request_header("X-Parse-Fail".to_string(), "1".to_string());
                Ok(js_code.to_string())
            }
        }

        let err = AnalyzeUrl::parse_with_js_inner(
            "@js:noop()",
            &HashMap::new(),
            1,
            &WriteHeaderExecutor,
            |_: &str, _: &HashMap<String, String>, _: i32| {
                Err(LegadoError::Internal("parse boom".into()))
            },
        )
        .err()
        .expect("注入的 parse 失败必须上抛");
        assert!(matches!(err, LegadoError::Internal(_)));
        assert_eq!(
            super::current_url(),
            None,
            "parse 失败退出后 java.url 状态机必须复位"
        );
        assert!(
            super::take_pending_request_headers().is_empty(),
            "parse 失败退出后窗口 pending 必须清空"
        );

        let parsed =
            AnalyzeUrl::parse_with_js("https://b.test/s", &HashMap::new(), 1, &NoopUrlExecutor)
                .expect("B 源解析应成功");
        assert!(
            parsed.headers().get("X-Parse-Fail").is_none(),
            "parse 失败残留不得进入下一次解析: {:?}",
            parsed.headers()
        );
    }

    /// panic 退出：guard 的 Drop 必须复位状态（线程池复用不残留）。
    #[test]
    fn test_panic_exit_resets_url_window_state() {
        let _ = super::take_pending_request_headers();
        super::set_current_url(None);

        struct PanicExecutor;
        impl crate::analyze_rule::JsExecutor for PanicExecutor {
            fn execute_js(&self, _js_code: &str) -> Result<String, String> {
                super::push_pending_request_header("X-Panic".to_string(), "1".to_string());
                panic!("executor panic");
            }
        }

        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            AnalyzeUrl::parse_with_js("@js:boom()", &HashMap::new(), 1, &PanicExecutor)
        }));
        assert!(result.is_err(), "执行器 panic 应展开");
        assert_eq!(
            super::current_url(),
            None,
            "panic 展开后 java.url 状态机必须复位"
        );
        assert!(
            super::take_pending_request_headers().is_empty(),
            "panic 展开后窗口 pending 必须清空"
        );

        let parsed =
            AnalyzeUrl::parse_with_js("https://b.test/s", &HashMap::new(), 1, &NoopUrlExecutor)
                .expect("panic 后的同线程解析应成功");
        assert!(parsed.headers().is_empty(), "panic 残留不得跨调用");
    }

    /// 嵌套窗口隔离：内层请求头只进内层请求，外层继续保留自己的头。
    ///
    /// 当前仓内无生产嵌套调用路径（legado-js 宿主 API 不回调 parser），此
    /// 用例覆盖防御性会话快照设计。修复前：内层成功收尾会 `take` 走外层头，
    /// 外层丢失、内层多收外层头。
    #[test]
    fn test_nested_url_window_headers_are_isolated() {
        let _ = super::take_pending_request_headers();
        super::set_current_url(None);

        struct InnerExecutor;
        impl crate::analyze_rule::JsExecutor for InnerExecutor {
            fn execute_js(&self, _js_code: &str) -> Result<String, String> {
                super::push_pending_request_header("X-Inner".to_string(), "1".to_string());
                Ok("https://inner.test/r".to_string())
            }
        }

        struct OuterExecutor;
        impl crate::analyze_rule::JsExecutor for OuterExecutor {
            fn execute_js(&self, _js_code: &str) -> Result<String, String> {
                super::push_pending_request_header("X-Outer".to_string(), "1".to_string());
                // 嵌套：URL 模板 JS 内再次触发解析（内层窗口）
                let inner =
                    AnalyzeUrl::parse_with_js("@js:inner()", &HashMap::new(), 1, &InnerExecutor)
                        .expect("内层解析应成功");
                assert_eq!(
                    inner.headers().get("X-Inner").map(String::as_str),
                    Some("1"),
                    "内层头应落入内层请求"
                );
                assert!(
                    inner.headers().get("X-Outer").is_none(),
                    "外层头不得被内层吞走: {:?}",
                    inner.headers()
                );
                Ok("https://outer.test/r".to_string())
            }
        }

        let outer = AnalyzeUrl::parse_with_js("@js:outer()", &HashMap::new(), 1, &OuterExecutor)
            .expect("外层解析应成功");
        assert_eq!(outer.url(), "https://outer.test/r");
        assert_eq!(
            outer.headers().get("X-Outer").map(String::as_str),
            Some("1"),
            "外层头应保留到外层请求: {:?}",
            outer.headers()
        );
        assert!(
            outer.headers().get("X-Inner").is_none(),
            "内层头不得注入外层请求: {:?}",
            outer.headers()
        );
        assert_eq!(super::current_url(), None, "嵌套退出后状态机复位");
        assert!(super::take_pending_request_headers().is_empty());
    }

    /// 嵌套窗口（内层 Err）：内层写入的头随内层 guard 丢弃，外层头完整保留。
    ///
    /// 修复前（无嵌套快照、Err 路径不清 pending）：内层失败后 `X-Inner`
    /// 残留，外层成功收尾 `take` 时被一并并入外层请求——外层请求多带
    /// 内层失败分支的头。
    #[test]
    fn test_nested_url_window_inner_error_keeps_outer_headers() {
        let _ = super::take_pending_request_headers();
        super::set_current_url(None);

        struct InnerFailExecutor;
        impl crate::analyze_rule::JsExecutor for InnerFailExecutor {
            fn execute_js(&self, _js_code: &str) -> Result<String, String> {
                super::push_pending_request_header("X-Inner".to_string(), "1".to_string());
                Err("inner boom".to_string())
            }
        }

        struct OuterExecutor;
        impl crate::analyze_rule::JsExecutor for OuterExecutor {
            fn execute_js(&self, _js_code: &str) -> Result<String, String> {
                super::push_pending_request_header("X-Outer".to_string(), "1".to_string());
                // 嵌套：内层 URL 模板 JS 失败（Err 退出）
                let inner_err = AnalyzeUrl::parse_with_js(
                    "@js:inner()",
                    &HashMap::new(),
                    1,
                    &InnerFailExecutor,
                )
                .err()
                .expect("内层 @js: 失败必须上抛");
                assert!(
                    inner_err.to_string().contains("URL 模板 JS 执行失败"),
                    "内层失败原因应保留: {inner_err}"
                );
                Ok("https://outer.test/r".to_string())
            }
        }

        let outer = AnalyzeUrl::parse_with_js("@js:outer()", &HashMap::new(), 1, &OuterExecutor)
            .expect("内层失败不得影响外层解析");
        assert_eq!(outer.url(), "https://outer.test/r");
        assert_eq!(
            outer.headers().get("X-Outer").map(String::as_str),
            Some("1"),
            "内层 Err 后外层头必须保留: {:?}",
            outer.headers()
        );
        assert!(
            outer.headers().get("X-Inner").is_none(),
            "内层失败分支的头不得注入外层请求: {:?}",
            outer.headers()
        );
        assert_eq!(super::current_url(), None, "嵌套 Err 退出后状态机复位");
        assert!(super::take_pending_request_headers().is_empty());
    }

    /// 嵌套窗口（内层 panic）：Drop 展开同样隔离内层头，外层头完整保留。
    ///
    /// 修复前：panic 路径无收尾，`X-Inner` 残留后被外层成功收尾取走。
    #[test]
    fn test_nested_url_window_inner_panic_keeps_outer_headers() {
        let _ = super::take_pending_request_headers();
        super::set_current_url(None);

        struct InnerPanicExecutor;
        impl crate::analyze_rule::JsExecutor for InnerPanicExecutor {
            fn execute_js(&self, _js_code: &str) -> Result<String, String> {
                super::push_pending_request_header("X-Inner".to_string(), "1".to_string());
                panic!("inner executor panic");
            }
        }

        struct OuterExecutor;
        impl crate::analyze_rule::JsExecutor for OuterExecutor {
            fn execute_js(&self, _js_code: &str) -> Result<String, String> {
                super::push_pending_request_header("X-Outer".to_string(), "1".to_string());
                // 嵌套：内层 panic 由外层捕获（模拟调用方兜底），不得破坏外层窗口
                let caught = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    AnalyzeUrl::parse_with_js(
                        "@js:inner()",
                        &HashMap::new(),
                        1,
                        &InnerPanicExecutor,
                    )
                }));
                assert!(caught.is_err(), "内层执行器 panic 应展开");
                Ok("https://outer.test/r".to_string())
            }
        }

        let outer = AnalyzeUrl::parse_with_js("@js:outer()", &HashMap::new(), 1, &OuterExecutor)
            .expect("内层 panic 不得影响外层解析");
        assert_eq!(outer.url(), "https://outer.test/r");
        assert_eq!(
            outer.headers().get("X-Outer").map(String::as_str),
            Some("1"),
            "内层 panic 后外层头必须保留: {:?}",
            outer.headers()
        );
        assert!(
            outer.headers().get("X-Inner").is_none(),
            "内层 panic 分支的头不得注入外层请求: {:?}",
            outer.headers()
        );
        assert_eq!(super::current_url(), None, "嵌套 panic 退出后状态机复位");
        assert!(super::take_pending_request_headers().is_empty());
    }

    /// 行为级 Err 回归（公开路径）：多个 `<js>` 块中，首块已成功写入的
    /// 请求头在后续块失败时也必须随窗口收尾清空。
    ///
    /// 与 `test_parse_failure_path_leaves_no_residue` 不同，本用例只经
    /// `parse_with_js` + 注入执行器（旧实现即可编译/运行）：旧实现首个
    /// `<js>` 块无条件 push `X-Early`，第二个块 Err 提前返回且不清 pending，
    /// 下一源成功收尾 `take` 后 `X-Early` 进入其请求 → 本用例变红。
    #[test]
    fn test_url_js_error_after_accepted_header_leaves_no_residue() {
        let _ = super::take_pending_request_headers();
        super::set_current_url(None);

        struct FirstBlockWritesThenSecondFails {
            calls: std::sync::atomic::AtomicUsize,
        }
        impl crate::analyze_rule::JsExecutor for FirstBlockWritesThenSecondFails {
            fn execute_js(&self, _js_code: &str) -> Result<String, String> {
                let n = self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                if n == 0 {
                    super::push_pending_request_header("X-Early".to_string(), "1".to_string());
                    Ok("https://first.test/".to_string())
                } else {
                    Err("second block boom".to_string())
                }
            }
        }

        let executor = FirstBlockWritesThenSecondFails {
            calls: std::sync::atomic::AtomicUsize::new(0),
        };
        let err = AnalyzeUrl::parse_with_js(
            "<js>first()</js>https://mid.test/<js>second()</js>",
            &HashMap::new(),
            1,
            &executor,
        )
        .err()
        .expect("第二个 JS 块失败必须上抛");
        assert!(
            err.to_string().contains("URL 模板 JS 执行失败"),
            "失败原因应为 URL 模板 JS 错误: {err}"
        );
        assert_eq!(
            executor.calls.load(std::sync::atomic::Ordering::SeqCst),
            2,
            "两个 <js> 块都应执行"
        );
        assert!(
            super::take_pending_request_headers().is_empty(),
            "Err 退出后首块已接受的头必须清空"
        );
        assert_eq!(super::current_url(), None, "Err 退出后状态机必须复位");

        // 同线程紧接着解析下一源（成功路径）：不得继承失败分支的头
        let parsed =
            AnalyzeUrl::parse_with_js("https://b.test/s", &HashMap::new(), 1, &NoopUrlExecutor)
                .expect("B 源解析应成功");
        assert!(
            parsed.headers().get("X-Early").is_none(),
            "失败分支首块的头不得泄漏到下一源: {:?}",
            parsed.headers()
        );
        assert!(parsed.headers().is_empty());
    }
}
