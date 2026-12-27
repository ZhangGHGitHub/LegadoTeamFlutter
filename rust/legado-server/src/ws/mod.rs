//! WebSocket 实时通道模块
//!
//! 两类通道并存、互不影响：
//!
//! 1. **自研通道**（主服务同端口，`/api/ws/*`）：搜索进度推送与
//!    书源/RSS 源调试日志流（[`search_ws`]、[`book_source_debug`]、
//!    [`rss_source_debug`]、[`debug_ws`]），既有消费者按原路径继续可用。
//! 2. **原版通道**（独立监听 `主服务端口 + 1`，原版路径）：[`original`]
//!    实现 upstream `WebSocketServer` 的 `/bookSourceDebug`、
//!    `/rssSourceDebug`、`/searchBook`（批2 T2-8 挂载，[`book_search_ws`]）
//!    协议（子协议令牌鉴权、10s 认证窗口、30s 心跳、原版关闭码），供原版
//!    vue 调试页与图书搜索页直连；生命周期由
//!    [`crate::server::serve_web_with_injected_paths`] 与主服务同启停。
//!
//! # 消息大小上限（全接口统一收敛点）
//!
//! 所有 WS 升级入口必须经 [`apply_ws_size_limits`] 应用统一上限
//! （[`WS_MAX_MESSAGE_SIZE`] / [`WS_MAX_FRAME_SIZE`]），不得各自另设
//! 数值。上限只约束**客户端 → 服务端**方向：各接口入站消息均为短控制/
//! 调试文本（搜索关键词、书源/RSS 源 URL、`{tag, key}` JSON 等），正常
//! 使用不超过几 KB；服务端 → 客户端的调试日志推送（如 [`original`]
//! 正文阶段推整章内容）不受影响——tungstenite 的 `max_message_size` /
//! `max_frame_size` 仅在读取侧生效（入站帧超限直接返回
//! `Capacity(MessageTooLong)` 错误、由连接处理循环按断连收尾），写出侧
//! 单帧发送不做限制。

pub mod book_search_ws;
pub mod book_source_debug;
pub mod debug_ws;
pub mod original;
pub mod rss_source_debug;
pub mod search_ws;

use axum::extract::ws::WebSocketUpgrade;

/// 单条消息大小上限（全部 WS 接口统一，2026-12-27 批收紧）
///
/// 各接口首包/请求消息均为短文本（搜索关键词、源 URL、`{tag, key}`
/// JSON），256 KB 已极宽裕；库默认 64 MB 过宽，收紧防滥用。超限连接由
/// tungstenite 以 `Capacity(MessageTooLong)` 错误终止读取，服务端进程
/// 与其它连接不受影响（见 [`apply_ws_size_limits`]）。
pub(crate) const WS_MAX_MESSAGE_SIZE: usize = 256 * 1024;

/// 单帧大小上限（全部 WS 接口统一，2026-12-27 批收紧）
///
/// 64 KB/帧，严于消息上限；客户端多帧拼装的消息仍允许至
/// [`WS_MAX_MESSAGE_SIZE`]。仅约束入站帧（读取侧），出站大日志不受影响。
pub(crate) const WS_MAX_FRAME_SIZE: usize = 64 * 1024;

/// 对 `WebSocketUpgrade` 应用统一的消息/帧大小上限
///
/// 全部 WS 升级入口（原版通道 [`original::upgrade_debug`]、`/searchBook`
/// [`book_search_ws::search_book_ws`]、自研 `/api/ws/*` 各 handler）必须
/// 经本函数设置上限后再 `on_upgrade`。超限行为：入站帧/消息超过上限时
/// tungstenite 读取返回错误，各连接处理循环按断连收尾（关闭该连接），
/// 服务端继续正常服务新连接。
pub(crate) fn apply_ws_size_limits(ws: WebSocketUpgrade) -> WebSocketUpgrade {
    ws.max_message_size(WS_MAX_MESSAGE_SIZE)
        .max_frame_size(WS_MAX_FRAME_SIZE)
}
