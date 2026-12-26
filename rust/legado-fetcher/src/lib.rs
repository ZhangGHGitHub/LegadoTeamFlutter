//! legado-fetcher：书源驱动抓取共享 crate（P5 子批 2a）
//!
//! 从 `legado-ffi/src/api/web_book.rs` 下沉的 `RealBookSourceFetcher`
//! （搜索→详情→目录→正文完整链路）+ 宿主注入面 [`deps::FetcherDeps`]。
//! server 与 ffi 两侧共用同一实现：
//!
//! - 本 crate **不得反向引用任何 ffi/宿主模块**；宿主状态（共享 HTTP 客户端、
//!   登录头缓存、DB 书籍变量、explore snapshot 驱动的 setup 脚本）一律经
//!   [`deps::FetcherDeps`] 闭包注入；setup 脚本的纯生成面已平移本 crate
//!   [`source_setup`]（宿主数据经参数注入）；
//! - 入口函数为 async（[`web_book::webbook_search`] 等 4 个），宿主负责
//!   runtime 驱动（ffi 侧 `runtime::block_on` 包装）。
//!
//! `quickjs` feature 透传 `legado-js/quickjs`：无 feature 时 JS 相关构造
//! 全部退化为无执行器（与既有非 quickjs 构建行为一致）。

pub mod analyze_request;
pub mod book_type;
pub mod deps;
pub mod js_adapter;
pub mod rate_limit;
// [批2a | 2026-12-26] AnalyzeUrl 选项 dnsIp 的自定义解析请求实现
// （legado-net 无 per-request resolver 派生入口，见模块文档）。
pub mod request_options;
// [批15a | 2026-10-26] RSS 抓取引擎（默认解析等价 + 骨架）：
// 列表请求编排对齐原版 `Rss.getArticlesAwait`，解析对齐 `RssParserDefault`。
pub mod rss;
// [批44 | 2026-11-16] 书源校验完整规则链（server `/startBookSourceCheck` 与
// ffi `checkSource` / `checkSourcesStream` 单一实现）：对齐 Android 原版
// `CheckSourceService.doCheckSource` / `checkBook`。
pub mod source_check;
pub mod source_setup;
pub mod web_book;

/// 测试支撑：全局变量 store / flow scope 的进程级状态锁 + 多线程 runtime 驱动
/// （仅测试编译；本 crate 测试二进制内的串行防串表，语义同 legado-ffi
/// `test_support`，因测试进程独立而自持一把锁）。
#[cfg(test)]
pub(crate) mod test_support;
