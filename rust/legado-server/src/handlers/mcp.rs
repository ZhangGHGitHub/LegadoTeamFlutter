//! MCP (Model Context Protocol) Server
//!
//! 暴露书架/搜索/阅读能力给 AI 助手。
//! 基于 JSON-RPC 2.0 协议。

use axum::{extract::State, Json};
use serde::{Deserialize, Serialize};
use std::sync::Arc;

use crate::state::AppState;
use legado_db::repository::Repository;

/// JSON-RPC 请求
#[derive(Debug, Deserialize)]
pub struct JsonRpcRequest {
    pub jsonrpc: String,
    pub method: String,
    pub params: Option<serde_json::Value>,
    pub id: Option<serde_json::Value>,
}

/// JSON-RPC 响应
#[derive(Debug, Serialize)]
pub struct JsonRpcResponse {
    pub jsonrpc: String,
    pub result: Option<serde_json::Value>,
    pub error: Option<JsonRpcError>,
    pub id: Option<serde_json::Value>,
}

/// JSON-RPC 错误对象
#[derive(Debug, Serialize)]
pub struct JsonRpcError {
    pub code: i32,
    pub message: String,
}

/// MCP 工具定义
#[derive(Debug, Clone, Serialize)]
pub struct McpTool {
    pub name: String,
    pub description: String,
    pub input_schema: serde_json::Value,
}

/// 列出所有可用 MCP 工具（共 20 个：12 个原有 + 8 个对应上游 #452-#456 的 5 类新工具）
pub fn list_tools() -> Vec<McpTool> {
    vec![
        McpTool {
            name: "search_books".to_string(),
            description: "Search for books by name or author across all enabled sources"
                .to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "query": { "type": "string", "description": "Search query (book name or author)" },
                    "source_urls": { "type": "array", "items": { "type": "string" }, "description": "Optional: specific source URLs to search" }
                },
                "required": ["query"]
            }),
        },
        McpTool {
            name: "get_chapters".to_string(),
            description: "Get chapter list for a book from a specific source".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "book_url": { "type": "string" },
                    "source_url": { "type": "string" }
                },
                "required": ["book_url"]
            }),
        },
        McpTool {
            name: "read_chapter".to_string(),
            description: "Read the content of a specific chapter".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "chapter_url": { "type": "string" },
                    "book_url": {
                        "type": "string",
                        "description": "章节所属书籍的 bookUrl；提供时按 (book_url, chapter_url) 复合键精确定位缓存，避免多本书共用同 chapter_url 时串本；缺省时回退为仅按 chapter_url 单键查找"
                    },
                    "source_url": { "type": "string" }
                },
                "required": ["chapter_url"]
            }),
        },
        McpTool {
            name: "get_bookshelf".to_string(),
            description: "Get all books on the bookshelf".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {}
            }),
        },
        McpTool {
            name: "add_to_bookshelf".to_string(),
            description: "Add a book to the bookshelf".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "book_url": { "type": "string" },
                    "book_name": { "type": "string" },
                    "author": { "type": "string" },
                    "source_url": { "type": "string" }
                },
                "required": ["book_url", "book_name", "source_url"]
            }),
        },
        McpTool {
            name: "list_sources".to_string(),
            description: "List all book sources".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "enabled_only": { "type": "boolean", "description": "If true, only return enabled sources" }
                }
            }),
        },
        McpTool {
            name: "get_source".to_string(),
            description: "Get details of a single book source by URL".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "source_url": { "type": "string", "description": "The book source URL" }
                },
                "required": ["source_url"]
            }),
        },
        McpTool {
            name: "update_source".to_string(),
            description: "Update a book source configuration".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "source_url": { "type": "string", "description": "The book source URL to update" },
                    "name": { "type": "string", "description": "New source name" },
                    "enabled": { "type": "boolean", "description": "Enable or disable the source" },
                    "group": { "type": "string", "description": "Source group" }
                },
                "required": ["source_url"]
            }),
        },
        McpTool {
            name: "get_reading_progress".to_string(),
            description: "Get reading progress for a book".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "book_url": { "type": "string", "description": "The book URL" }
                },
                "required": ["book_url"]
            }),
        },
        McpTool {
            name: "get_bookmarks".to_string(),
            description: "Get bookmarks, optionally filtered by book name (and author)".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "book_name": { "type": "string", "description": "Optional: filter by book name" },
                    "book_author": { "type": "string", "description": "Optional: filter by book author (used together with book_name to avoid same-name book mixing, ledger §5.14-2)" }
                }
            }),
        },
        McpTool {
            name: "add_bookmark".to_string(),
            description: "Add a bookmark".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "book_name": { "type": "string" },
                    "book_author": { "type": "string" },
                    "chapter_index": { "type": "integer" },
                    "chapter_pos": { "type": "integer" },
                    "chapter_name": { "type": "string" },
                    "book_text": { "type": "string", "description": "The highlighted text" },
                    "content": { "type": "string", "description": "Bookmark note" }
                },
                "required": ["book_name", "chapter_index", "book_text"]
            }),
        },
        McpTool {
            name: "get_replace_rules".to_string(),
            description: "Get all replace rules".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "enabled_only": { "type": "boolean", "description": "If true, only return enabled rules" }
                }
            }),
        },
        // ─── 上游 #452-#456 新增 5 类工具 ─────────────────────
        McpTool {
            name: "eval_js".to_string(),
            description: "在书源 JavaScript 环境执行脚本并返回求值结果（对齐 Kotlin eval_js 工具）。".to_string()
                + "可按 source_url 绑定已保存书源的运行时身份；不传时使用空白书源。",
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "js": { "type": "string", "description": "要执行的 JavaScript 脚本" },
                    "source_url": { "type": "string", "description": "可选的书源 bookSourceUrl" },
                    "timeout_sec": { "type": "integer", "description": "超时秒数，默认 60，范围 5..600" }
                },
                "required": ["js"]
            }),
        },
        McpTool {
            name: "get_cookies".to_string(),
            description: "非破坏性读取指定 URL 所属二级域名的持久层 Cookie（对齐 Kotlin get_cookies 工具）".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "url": { "type": "string", "description": "URL 或域名" }
                },
                "required": ["url"]
            }),
        },
        McpTool {
            name: "clear_cookies".to_string(),
            description: "清除指定 URL 所属二级域名的持久层 Cookie（对齐 Kotlin clear_cookies 工具）".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "url": { "type": "string", "description": "URL 或域名" }
                },
                "required": ["url"]
            }),
        },
        McpTool {
            name: "debug_source".to_string(),
            description: "注册书源调试会话并返回会话 ID（对齐 Kotlin debug_source 工具）。".to_string()
                + "Rust 侧暂无自动调试管线，逐步日志由外部注入，可用 get_debug_progress 查询进度。",
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "url": { "type": "string", "description": "书源 bookSourceUrl" },
                    "key": { "type": "string", "description": "调试关键词或入口 URL" }
                },
                "required": ["url", "key"]
            }),
        },
        McpTool {
            name: "get_debug_progress".to_string(),
            description: "查询书源调试会话的进度与逐步日志（对齐 Kotlin 调试进度通知，简化为查询模式）".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "session_id": { "type": "string", "description": "debug_source 返回的会话 ID" }
                },
                "required": ["session_id"]
            }),
        },
        McpTool {
            name: "check_sources".to_string(),
            description: "批量校验书源有效性并返回结果汇总（对齐 Kotlin check_source 工具）。单批最多 50 个；单次调用总时间上限 5 分钟，超过上限的书源标记「未校验」并说明原因，已完成结果正常返回，可分批重试。".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "urls": { "type": "array", "items": { "type": "string" }, "description": "要校验的 bookSourceUrl 列表，单批最多 50 个" },
                    "keyword": { "type": "string", "description": "可选搜索关键词，默认“我的”" }
                },
                "required": ["urls"]
            }),
        },
        McpTool {
            name: "list_help_docs".to_string(),
            description: "列出应用内帮助文档（对齐 Kotlin 帮助文档 resources，简化为工具形式）".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {}
            }),
        },
        McpTool {
            name: "read_help_doc".to_string(),
            description: "按名称读取应用内帮助文档内容（Markdown）".to_string(),
            input_schema: serde_json::json!({
                "type": "object",
                "properties": {
                    "name": { "type": "string", "description": "文档名称，见 list_help_docs" }
                },
                "required": ["name"]
            }),
        },
    ]
}

/// GET /mcp/tools — 列出可用工具
pub async fn get_tools() -> Json<Vec<McpTool>> {
    Json(list_tools())
}

/// POST /mcp/call — 调用工具（JSON-RPC 2.0）
pub async fn call_tool(
    State(state): State<Arc<AppState>>,
    Json(req): Json<JsonRpcRequest>,
) -> Json<JsonRpcResponse> {
    let result = match req.method.as_str() {
        "tools/list" => Ok(serde_json::to_value(list_tools()).unwrap()),
        "tools/call" => {
            if let Some(params) = &req.params {
                let tool_name = params.get("name").and_then(|v| v.as_str()).unwrap_or("");
                let arguments = params
                    .get("arguments")
                    .cloned()
                    .unwrap_or(serde_json::Value::Null);

                match tool_name {
                    "search_books" => call_search_books(&state, &arguments).await,
                    "get_chapters" => call_get_chapters(&state, &arguments).await,
                    "read_chapter" => call_read_chapter(&state, &arguments).await,
                    "get_bookshelf" => call_get_bookshelf(&state).await,
                    "add_to_bookshelf" => call_add_to_bookshelf(&state, &arguments).await,
                    "list_sources" => call_list_sources(&state, &arguments).await,
                    "get_source" => call_get_source(&state, &arguments).await,
                    "update_source" => call_update_source(&state, &arguments).await,
                    "get_reading_progress" => call_get_reading_progress(&state, &arguments).await,
                    "get_bookmarks" => call_get_bookmarks(&state, &arguments).await,
                    "add_bookmark" => call_add_bookmark(&state, &arguments).await,
                    "get_replace_rules" => call_get_replace_rules(&state, &arguments).await,
                    // 上游 #452-#456 新增 5 类工具
                    "eval_js" => call_eval_js(&state, &arguments).await,
                    "get_cookies" => call_get_cookies(&state, &arguments).await,
                    "clear_cookies" => call_clear_cookies(state.clone(), &arguments).await,
                    "debug_source" => call_debug_source(&state, &arguments).await,
                    "get_debug_progress" => call_get_debug_progress(&state, &arguments).await,
                    "check_sources" => call_check_sources(&state, &arguments).await,
                    "list_help_docs" => call_list_help_docs().await,
                    "read_help_doc" => call_read_help_doc(&arguments).await,
                    _ => Err(JsonRpcError {
                        code: -32601,
                        message: format!("Unknown tool: {}", tool_name),
                    }),
                }
            } else {
                Err(JsonRpcError {
                    code: -32602,
                    message: "Missing params".to_string(),
                })
            }
        }
        _ => Err(JsonRpcError {
            code: -32601,
            message: format!("Unknown method: {}", req.method),
        }),
    };

    match result {
        Ok(value) => Json(JsonRpcResponse {
            jsonrpc: "2.0".to_string(),
            result: Some(value),
            error: None,
            id: req.id,
        }),
        Err(err) => Json(JsonRpcResponse {
            jsonrpc: "2.0".to_string(),
            result: None,
            error: Some(err),
            id: req.id,
        }),
    }
}

// ─── 辅助函数 ─────────────────────────────────────────────

/// 将结果序列化为 MCP content 格式
fn mcp_text(text: String) -> serde_json::Value {
    serde_json::json!({
        "content": [{"type": "text", "text": text}]
    })
}

/// 将错误转换为 JsonRpcError
fn db_err(e: legado_core::LegadoError) -> JsonRpcError {
    JsonRpcError {
        code: -32000,
        message: format!("Database error: {e}"),
    }
}

// ─── 工具实现 ─────────────────────────────────────────────

/// 搜索书籍：在书架中按名称/作者模糊搜索
async fn call_search_books(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let query = args.get("query").and_then(|v| v.as_str()).unwrap_or("");
    if query.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "query parameter is required".to_string(),
        });
    }

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookRepository::new(conn);

    let all_books = repo.find_all().map_err(db_err)?;
    // 匹配语义委托共享服务（P2-2，与 REST /api/search 同一实现）；
    // MCP 响应字段（origin/latest_chapter）保持本入口原有组装不变。
    let matched = legado_core::shelf_search::match_shelf_books(&all_books, query);

    let results: Vec<serde_json::Value> = matched
        .iter()
        .map(|b| {
            serde_json::json!({
                "book_url": b.book_url,
                "name": b.name,
                "author": b.author,
                "origin": b.origin,
                "latest_chapter": b.latest_chapter_title,
            })
        })
        .collect();

    let text = if results.is_empty() {
        format!("No books found matching: {}", query)
    } else {
        serde_json::to_string_pretty(&results).unwrap_or_default()
    };

    Ok(mcp_text(text))
}

/// 获取章节列表：查询 chapters 表
async fn call_get_chapters(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let book_url = args.get("book_url").and_then(|v| v.as_str()).unwrap_or("");
    if book_url.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "book_url parameter is required".to_string(),
        });
    }

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookChapterRepository::new(conn);

    let chapters = repo.find_by_book_url(book_url).map_err(db_err)?;

    let results: Vec<serde_json::Value> = chapters
        .iter()
        .map(|ch| {
            serde_json::json!({
                "index": ch.index,
                "title": ch.title,
                "url": ch.url,
                "is_volume": ch.is_volume,
            })
        })
        .collect();

    let text = if results.is_empty() {
        format!("No chapters found for book: {}", book_url)
    } else {
        serde_json::to_string_pretty(&results).unwrap_or_default()
    };

    Ok(mcp_text(text))
}

/// 阅读章节内容：从缓存中读取
async fn call_read_chapter(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let chapter_url = args
        .get("chapter_url")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    if chapter_url.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "chapter_url parameter is required".to_string(),
        });
    }

    // book_url 为可选参数（Task #19）：提供时按复合键精确查找，避免串本
    let book_url = args.get("book_url").and_then(|v| v.as_str()).unwrap_or("");

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::CacheBookRepository::new(conn);

    // 提供 book_url 时用 (book_url, chapter_url) 复合键；缺省时回退旧行为（仅按
    // chapter_url 单键）以兼容旧调用——此时若多本书共用同 chapter_url 会读到任意一本，
    // 调用方应尽量传入 book_url。
    let cached = if book_url.is_empty() {
        repo.get_by_chapter_url(chapter_url).map_err(db_err)?
    } else {
        repo.get_by_book_and_chapter_url(book_url, chapter_url)
            .map_err(db_err)?
    };

    match cached {
        Some(cached) => {
            let text = format!("【{}】\n\n{}", cached.chapter_title, cached.content);
            Ok(mcp_text(text))
        }
        None => Ok(mcp_text(format!(
            "Chapter content not cached: {}",
            chapter_url
        ))),
    }
}

/// 获取书架：查询 books 表所有书籍
async fn call_get_bookshelf(state: &AppState) -> Result<serde_json::Value, JsonRpcError> {
    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookRepository::new(conn);

    let books = repo.find_all().map_err(db_err)?;

    let results: Vec<serde_json::Value> = books
        .iter()
        .map(|b| {
            serde_json::json!({
                "book_url": b.book_url,
                "name": b.name,
                "author": b.author,
                "origin": b.origin,
                "total_chapters": b.total_chapter_num,
                "latest_chapter": b.latest_chapter_title,
                "dur_chapter_index": b.dur_chapter_index,
                "dur_chapter_title": b.dur_chapter_title,
            })
        })
        .collect();

    let text = if results.is_empty() {
        "Bookshelf is empty".to_string()
    } else {
        serde_json::to_string_pretty(&results).unwrap_or_default()
    };

    Ok(mcp_text(text))
}

/// 添加到书架：INSERT 到 books 表
async fn call_add_to_bookshelf(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let book_url = args.get("book_url").and_then(|v| v.as_str()).unwrap_or("");
    let book_name = args.get("book_name").and_then(|v| v.as_str()).unwrap_or("");
    let author = args.get("author").and_then(|v| v.as_str()).unwrap_or("");
    let source_url = args
        .get("source_url")
        .and_then(|v| v.as_str())
        .unwrap_or("");

    if book_url.is_empty() || book_name.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "book_url and book_name are required".to_string(),
        });
    }

    let book = legado_core::models::Book {
        book_url: book_url.to_string(),
        name: book_name.to_string(),
        author: author.to_string(),
        origin: source_url.to_string(),
        ..legado_core::models::Book::default()
    };

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookRepository::new(conn);
    repo.insert(&book).map_err(db_err)?;

    Ok(mcp_text(format!(
        "Book '{}' added to bookshelf successfully",
        book_name
    )))
}

/// 列出所有书源
async fn call_list_sources(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let enabled_only = args
        .get("enabled_only")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookSourceRepository::new(conn);

    let sources = if enabled_only {
        repo.find_enabled().map_err(db_err)?
    } else {
        repo.find_all().map_err(db_err)?
    };

    let results: Vec<serde_json::Value> = sources
        .iter()
        .map(|s| {
            serde_json::json!({
                "url": s.book_source_url,
                "name": s.book_source_name,
                "group": s.book_source_group,
                "type": s.book_source_type,
                "enabled": s.enabled,
            })
        })
        .collect();

    let text = if results.is_empty() {
        "No book sources found".to_string()
    } else {
        serde_json::to_string_pretty(&results).unwrap_or_default()
    };

    Ok(mcp_text(text))
}

/// 获取单个书源详情
async fn call_get_source(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let source_url = args
        .get("source_url")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    if source_url.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "source_url parameter is required".to_string(),
        });
    }

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookSourceRepository::new(conn);

    match repo.find_by_url(source_url).map_err(db_err)? {
        Some(source) => {
            let json = serde_json::to_string_pretty(&source).unwrap_or_default();
            Ok(mcp_text(json))
        }
        None => Ok(mcp_text(format!("Source not found: {}", source_url))),
    }
}

/// 更新书源配置
async fn call_update_source(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let source_url = args
        .get("source_url")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    if source_url.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "source_url parameter is required".to_string(),
        });
    }

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookSourceRepository::new(conn);

    let mut source = repo
        .find_by_url(source_url)
        .map_err(db_err)?
        .ok_or_else(|| JsonRpcError {
            code: -32000,
            message: format!("Source not found: {}", source_url),
        })?;

    if let Some(name) = args.get("name").and_then(|v| v.as_str()) {
        source.book_source_name = name.to_string();
    }
    if let Some(enabled) = args.get("enabled").and_then(|v| v.as_bool()) {
        source.enabled = enabled;
    }
    if let Some(group) = args.get("group").and_then(|v| v.as_str()) {
        source.book_source_group = Some(group.to_string());
    }

    // 批30b P2-1：REPLACE upsert 级联删状态行；改走 update_with_check_state
    // （规则内容变化重建状态，仅改名称/启用/分组保留）
    repo.update_with_check_state(&source).map_err(db_err)?;

    Ok(mcp_text(format!(
        "Source '{}' updated successfully",
        source.book_source_name
    )))
}

/// 获取阅读进度
async fn call_get_reading_progress(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let book_url = args.get("book_url").and_then(|v| v.as_str()).unwrap_or("");
    if book_url.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "book_url parameter is required".to_string(),
        });
    }

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookRepository::new(conn);

    match repo.find_by_url(book_url).map_err(db_err)? {
        Some(book) => {
            let progress = serde_json::json!({
                "book_url": book.book_url,
                "name": book.name,
                "author": book.author,
                "dur_chapter_index": book.dur_chapter_index,
                "dur_chapter_title": book.dur_chapter_title,
                "dur_chapter_pos": book.dur_chapter_pos,
                "total_chapters": book.total_chapter_num,
                "latest_chapter_title": book.latest_chapter_title,
            });
            Ok(mcp_text(
                serde_json::to_string_pretty(&progress).unwrap_or_default(),
            ))
        }
        None => Ok(mcp_text(format!("Book not found: {}", book_url))),
    }
}

/// 获取书签列表
async fn call_get_bookmarks(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let book_name = args.get("book_name").and_then(|v| v.as_str());
    let book_author = args.get("book_author").and_then(|v| v.as_str());

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookmarkRepository::new(conn);

    // 台账 §5.14-2（评审 S2）：显式传 book_author 时按书名+作者双键查询，
    // 规避同名异书书签混入；未传 author 时保持旧行为（仅按书名），
    // 对既有调用方加法式兼容。
    let bookmarks = match book_name {
        Some(name) if !name.is_empty() => match book_author {
            Some(author) => repo.get_by_book_and_author(name, author).map_err(db_err)?,
            None => repo.get_by_book(name).map_err(db_err)?,
        },
        _ => repo.find_all().map_err(db_err)?,
    };

    let results: Vec<serde_json::Value> = bookmarks
        .iter()
        .map(|bm| {
            serde_json::json!({
                "id": bm.id,
                "book_name": bm.book_name,
                "book_author": bm.book_author,
                "chapter_index": bm.chapter_index,
                "chapter_name": bm.chapter_name,
                "book_text": bm.book_text,
                "content": bm.content,
                "time": bm.time,
            })
        })
        .collect();

    let text = if results.is_empty() {
        "No bookmarks found".to_string()
    } else {
        serde_json::to_string_pretty(&results).unwrap_or_default()
    };

    Ok(mcp_text(text))
}

/// 添加书签
async fn call_add_bookmark(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let book_name = args.get("book_name").and_then(|v| v.as_str()).unwrap_or("");
    if book_name.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "book_name parameter is required".to_string(),
        });
    }

    let book_text = args.get("book_text").and_then(|v| v.as_str()).unwrap_or("");
    if book_text.is_empty() {
        return Err(JsonRpcError {
            code: -32602,
            message: "book_text parameter is required".to_string(),
        });
    }

    let bookmark = legado_core::models::Bookmark {
        book_name: book_name.to_string(),
        book_author: args
            .get("book_author")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
        chapter_index: args
            .get("chapter_index")
            .and_then(|v| v.as_i64())
            .unwrap_or(0) as i32,
        chapter_pos: args
            .get("chapter_pos")
            .and_then(|v| v.as_i64())
            .unwrap_or(0) as i32,
        chapter_name: args
            .get("chapter_name")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
        book_text: book_text.to_string(),
        content: args
            .get("content")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
        time: std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0),
        ..legado_core::models::Bookmark::default()
    };

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::BookmarkRepository::new(conn);

    let id = repo.insert(&bookmark).map_err(db_err)?;

    Ok(mcp_text(format!(
        "Bookmark added successfully (id: {})",
        id
    )))
}

/// 获取替换规则
async fn call_get_replace_rules(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let enabled_only = args
        .get("enabled_only")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);

    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::ReplaceRuleRepository::new(conn);

    let rules = if enabled_only {
        repo.get_enabled_rules().map_err(db_err)?
    } else {
        repo.find_all().map_err(db_err)?
    };

    let results: Vec<serde_json::Value> = rules
        .iter()
        .map(|r| {
            serde_json::json!({
                "id": r.id,
                "name": r.name,
                "group": r.group,
                "pattern": r.pattern,
                "replacement": r.replacement,
                "is_enabled": r.is_enabled,
                "is_regex": r.is_regex,
                "scope": r.scope,
            })
        })
        .collect();

    let text = if results.is_empty() {
        "No replace rules found".to_string()
    } else {
        serde_json::to_string_pretty(&results).unwrap_or_default()
    };

    Ok(mcp_text(text))
}

// ─── 上游 #452-#456 新增 5 类工具实现 ─────────────────────

/// 文本截断上限（对齐 Kotlin McpFormat.truncate 默认值）
const MCP_TEXT_LIMIT: usize = 100_000;

/// 按字符数截断文本（对齐 Kotlin McpFormat.truncate）
fn truncate_text(text: &str, max_chars: usize) -> String {
    let count = text.chars().count();
    if count <= max_chars {
        text.to_string()
    } else {
        let mut out: String = text.chars().take(max_chars).collect();
        out.push_str("…[内容过长已截断]");
        out
    }
}

/// 从 URL 或域名提取 Cookie 域名键（对齐 Kotlin NetworkUtils.getSubDomain）
///
/// 单一真源：[`legado_net::cookie_store::domain_key_from_host`]（ETLD+1，IP 字面量
/// 以自身为键），与 HTTP Cookie 持久化存储侧键一致（2026-09-22 P1 回归修复：
/// 旧实现取 host 末两段，多段 TLD/IP 下 get/clear 与存储键分叉）。
/// 保留原「host 为空 → 回退原始 URL」分支。
fn get_sub_domain(url: &str) -> String {
    let without_scheme = url
        .split("://")
        .last()
        .unwrap_or(url)
        .split(['/', '?', '#'])
        .next()
        .unwrap_or("")
        .trim();
    let host = without_scheme.split('@').next_back().unwrap_or("");
    let host = if host.starts_with('[') {
        // IPv6 字面量（如 `[::1]:8080`）：去首 `[` 后截到 `]`（再丢弃端口）
        host.strip_prefix('[')
            .unwrap_or(host)
            .split(']')
            .next()
            .unwrap_or("")
    } else {
        host.split(':').next().unwrap_or("")
    }
    .trim();
    if host.is_empty() {
        return url.trim().to_string();
    }
    legado_net::cookie_store::domain_key_from_host(host)
}

/// 将任意错误转换为业务级 JsonRpcError（code -32000）
fn rpc_err(message: impl Into<String>) -> JsonRpcError {
    JsonRpcError {
        code: -32000,
        message: message.into(),
    }
}

/// 执行书源脚本（#452，对齐 Kotlin eval_js）
///
/// 在书源 JavaScript 环境执行脚本并返回求值结果：
/// - 可按 source_url 绑定已保存书源的运行时身份（baseUrl/sourceUrl 绑定）
/// - 不传 source_url 时使用空白书源
/// - JS 执行经 spawn_blocking 包裹，避免阻塞 async runtime；
///   脚本级超时由沙箱 max_execution_time 强制中断
/// - 未启用 quickjs feature 时返回功能不可用提示（简化版）
async fn call_eval_js(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let js = args.get("js").and_then(|v| v.as_str()).unwrap_or("");
    if js.trim().is_empty() {
        return Err(rpc_err("参数 js 不能为空"));
    }
    if js.len() > 1024 * 1024 {
        return Err(rpc_err("脚本不能超过 1 MiB"));
    }
    let timeout_sec = args
        .get("timeout_sec")
        .and_then(|v| v.as_i64())
        .unwrap_or(60)
        .clamp(5, 600);

    // 解析书源身份：传 url 时要求书源存在，否则使用空白书源
    let source_url = args
        .get("source_url")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    if let Some(ref url) = source_url {
        let db = state.db.lock().await;
        let conn = db.connection();
        let repo = legado_db::BookSourceRepository::new(conn);
        if repo.find_by_url(url).map_err(db_err)?.is_none() {
            return Err(rpc_err("未找到书源，请检查书源地址"));
        }
    }
    let base_url = source_url.clone().unwrap_or_default();

    let js = js.to_string();
    let started = std::time::Instant::now();
    // spawn_blocking 包裹同步 JS 求值，避免阻塞/嵌套 runtime
    let outcome =
        tokio::task::spawn_blocking(move || eval_js_blocking(&js, &base_url, timeout_sec))
            .await
            .map_err(|e| rpc_err(format!("JS 求值任务异常: {e}")))?;
    let elapsed_ms = started.elapsed().as_millis();

    match outcome {
        Ok(value) => {
            let display = value.unwrap_or_else(|| "null".to_string());
            Ok(mcp_text(truncate_text(
                &format!("-- 结果 --\n{display}\n\n耗时 {elapsed_ms}ms"),
                MCP_TEXT_LIMIT,
            )))
        }
        Err(message) => Ok(serde_json::json!({
            "content": [{"type": "text", "text": truncate_text(&format!("-- 错误 --\n{message}"), MCP_TEXT_LIMIT)}],
            "isError": true
        })),
    }
}

/// JS 求值的阻塞线程实现（在 spawn_blocking 中执行）
#[cfg(not(feature = "quickjs"))]
fn eval_js_blocking(
    _js: &str,
    _base_url: &str,
    _timeout_sec: i64,
) -> Result<Option<String>, String> {
    Err("当前构建未启用 quickjs feature，无法执行 JS 脚本（简化版：请使用 cargo build --features quickjs）".to_string())
}

#[cfg(feature = "quickjs")]
fn eval_js_blocking(js: &str, base_url: &str, timeout_sec: i64) -> Result<Option<String>, String> {
    use legado_js::engine::JsEngine;
    use legado_js::sandbox::SandboxConfig;
    use legado_js::QuickJsEngine;

    // 沙箱配置：以 timeout_sec 作为脚本最大执行时间（超时后中断脚本）
    let sandbox = SandboxConfig {
        max_execution_time: std::time::Duration::from_secs(timeout_sec as u64),
        ..Default::default()
    };
    let engine = QuickJsEngine::new(sandbox).map_err(|e| format!("JS 引擎初始化失败: {e}"))?;
    // 绑定书源运行时身份（对齐 Kotlin 书源 evalJS 的环境变量）
    let bindings: Vec<(&str, legado_js::JsValue)> = vec![
        ("baseUrl", legado_js::JsValue::String(base_url.to_string())),
        (
            "sourceUrl",
            legado_js::JsValue::String(base_url.to_string()),
        ),
    ];
    let raw = engine
        .eval_with_bindings(js, &bindings)
        .map_err(|e| format!("{e}"))?;
    Ok(legado_js::JsSourceEngine::normalize_result(&raw))
}

/// 读取书源 Cookie（#453，对齐 Kotlin get_cookies）
///
/// 非破坏性读取指定 URL 所属二级域名的持久层 Cookie（cookies 表，
/// 已由 CookieRepository 接线持久化）。
/// 差距说明：Kotlin 端合并持久层与会话层；Rust server 无会话层 Cookie，
/// 仅返回持久层结果。
async fn call_get_cookies(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let url = args
        .get("url")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| rpc_err("参数 url 不能为空"))?;

    let domain = get_sub_domain(&url);
    let db = state.db.lock().await;
    let conn = db.connection();
    let repo = legado_db::CookieRepository::new(conn);
    let cookie = repo
        .get_by_tag(&domain)
        .map_err(db_err)?
        .unwrap_or_default();

    let text = if cookie.trim().is_empty() {
        "（该域名没有 Cookie）".to_string()
    } else {
        truncate_text(&cookie, MCP_TEXT_LIMIT)
    };
    Ok(mcp_text(text))
}

/// 进程内 Cookie 行删除串行锁（C 守卫，与 FFI 侧 `COOKIE_PERSIST_RW_LOCK`
/// 对应）
///
/// [正确性 2026-09-24] 删除侧（`clear_cookies` 工具）纳入与写方同一
/// 保护域：取 D（按域写通道，`legado_net::cookie_store::domain_write_lock`）
/// 与 C（本锁：进程内 cookie 行读-改-写串行化）、P（DB 池），全局锁序
/// D→C→P（链状无环）。当前进程 cookie 行尚无生产写方（server 的 cookie
/// 层是 DB 持久层；JS 宿主 store 的属域 cookie 经共享 fetcher 请求路径
/// 只读合并，不落库、无 DB 行写入方），
/// 本锁是删除侧按保护域纪律应持有的位置：未来引入 server 侧写方（如 JS
/// cookie 持久化下沉）时，其 RMW 必须也落在本锁内，否则删行可被夹在
/// RMW 中间、旧视图写回复活已删行（FFI 侧红态回归
/// `test_clear_cookie_concurrent_rmw_no_resurrection`；本工具红态回归
/// `test_clear_cookies_concurrent_rmw_no_resurrection`）。
///
/// 跨进程 caveat：进程内锁不覆盖另一进程（server ↔ app FFI 进程）的写方，
/// 跨进程竞态回落到数据库行级语句原子性。
static COOKIE_DELETE_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// 清除书源 Cookie（#453，对齐 Kotlin clear_cookies）
///
/// 清除指定 URL 所属二级域名的持久层 Cookie。
/// 差距说明：Kotlin 端同时清除持久、会话与 WebView Cookie；
/// Rust server 无会话/WebView 层，仅清除持久层。
///
/// [正确性 2026-09-24] 删除侧纳入 D+C 保护域（与 FFI `clear_cookie` 修复
/// 同一纪律）：阻塞段（取 D 锁 + C 守卫 + DB 删行）移入
/// [`tokio::task::spawn_blocking`]，避免阻塞 async runtime（同
/// [`call_eval_js`] 先例）；`state` 改传 `Arc`（move 进阻塞闭包）。
async fn call_clear_cookies(
    state: Arc<AppState>,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let url = args
        .get("url")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| rpc_err("参数 url 不能为空"))?;

    let domain = get_sub_domain(&url);
    // D（按域写通道，最外层）→ C（行级 RMW 串行）→ P（DB 池）
    let outcome: Result<(), JsonRpcError> = tokio::task::spawn_blocking(move || {
        let _d = legado_net::cookie_store::domain_write_lock(&domain);
        let _c = COOKIE_DELETE_LOCK.lock().unwrap_or_else(|p| p.into_inner());
        let db = state.db.blocking_lock();
        let repo = legado_db::CookieRepository::new(db.connection());
        repo.delete_by_tag(&domain).map_err(db_err)
    })
    .await
    .map_err(|e| rpc_err(format!("Cookie 清除任务异常: {e}")))?;
    outcome?;

    Ok(mcp_text("Cookie 已清除".to_string()))
}

/// 注册书源调试会话（#455，对齐 Kotlin debug_source，简化版）
///
/// 差距说明：Kotlin 端在工具调用内直接运行完整调试管线并以
/// logging/progress 通知推送逐步日志；Rust 侧尚无自动调试管线，
/// 本工具仅创建调试会话（复用 legado-core Debugger 基础设施），
/// 步骤日志可由 /api/debug/step 外部注入，进度用 get_debug_progress 查询。
async fn call_debug_source(
    state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let url = args
        .get("url")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| rpc_err("参数 url 不能为空"))?;
    let key = args
        .get("key")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| rpc_err("参数 key 不能为空"))?;

    // 校验书源存在（对齐 Kotlin：未找到书源直接报错）
    let source_name = {
        let db = state.db.lock().await;
        let conn = db.connection();
        let repo = legado_db::BookSourceRepository::new(conn);
        match repo.find_by_url(&url).map_err(db_err)? {
            Some(source) => source.book_source_name.clone(),
            None => return Err(rpc_err("未找到书源，请检查书源地址")),
        }
    };

    let debugger = crate::handlers::debug::get_debugger();
    let session_id = debugger.create_session(&url, &source_name, &key);

    Ok(mcp_text(format!(
        "调试会话已创建：{session_id}\n书源：{source_name}（{url}）\n关键词：{key}\n\
         说明：Rust 侧暂无自动调试管线，步骤日志由外部注入，可用 get_debug_progress 查询进度"
    )))
}

/// 查询调试会话进度（#455，对齐 Kotlin 调试进度通知，简化为查询模式）
///
/// 返回会话状态、步骤数与格式化逐步日志。
/// 差距说明：Kotlin 端通过 MCP logging/progress 通知主动推送；
/// Rust 简化为客户端轮询查询。
async fn call_get_debug_progress(
    _state: &AppState,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    let session_id = args
        .get("session_id")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| rpc_err("参数 session_id 不能为空"))?;

    let debugger = crate::handlers::debug::get_debugger();
    match debugger.get_session(&session_id) {
        Some(session) => {
            let log = debugger.get_log(&session_id);
            let text = format!(
                "session_id: {}\nstatus: {}\nsteps: {}\n\n{}",
                session.id,
                session.status,
                session.steps.len(),
                truncate_text(&log, MCP_TEXT_LIMIT)
            );
            Ok(mcp_text(text))
        }
        None => Err(rpc_err(format!("未找到调试会话: {session_id}"))),
    }
}

/// 单次 `check_sources` 调用的总时间上限（审查建议 2）
///
/// 逐源串行校验、单源缺省超时 180s、单批最多 50 个——无总上限时最坏情况
/// 可达数小时，调用方早已超时。超过总上限后：在检书源被中断并标记
/// 「未校验」，尚未派发的书源同样标记，已完成结果正常返回。
const CHECK_SOURCES_TOTAL_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(5 * 60);

/// 批量校验书源（#456，对齐 Kotlin check_source）
///
/// 按 bookSourceUrl 批量触发书源校验，返回校验结果汇总；单批最多 50 个，
/// 单次调用总时间上限 5 分钟（[`CHECK_SOURCES_TOTAL_TIMEOUT`]，超限的
/// 书源标记「未校验」并说明原因）。
///
/// 批2 T2-7：校验实现已从简化链（`legado_net::source_checker`）切换到与
/// 主流程（legacy 检验会话 / FFI / 自研 REST `/api/sources/check`）相同的
/// 完整规则链（`legado_fetcher::source_check::run_source_check`），校验配置
/// 同源（`load_check_config`：caches `config:check*` 键）。自动化脚本得到的
/// 结论与 App 内校验一致（审核 SUG-13）。
/// 差距说明：Kotlin 端校验完成后写回分组/错误备注/响应时间并推送进度通知；
/// Rust 侧仅返回汇总结果，不写回 DB、不推送通知。并发模型保持切换前的
/// 逐源串行（避免并发对书源站点的压力；结果按输入顺序汇总）。
async fn call_check_sources(
    state: &Arc<AppState>,
    args: &serde_json::Value,
) -> Result<serde_json::Value, JsonRpcError> {
    // 解析并去重 urls（对齐 Kotlin 参数处理）
    let mut urls: Vec<String> = Vec::new();
    if let Some(arr) = args.get("urls").and_then(|v| v.as_array()) {
        for item in arr {
            if let Some(s) = item.as_str() {
                let s = s.trim();
                if !s.is_empty() && !urls.iter().any(|u| u == s) {
                    urls.push(s.to_string());
                }
            }
        }
    }
    if urls.is_empty() {
        return Err(rpc_err("参数 urls 不能为空"));
    }
    if urls.len() > 50 {
        return Err(rpc_err("单批最多校验 50 个书源"));
    }
    let keyword = args
        .get("keyword")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

    // 读取书源（任一 URL 未找到即报错，对齐 Kotlin）
    let sources = {
        let db = state.db.lock().await;
        let conn = db.connection();
        let repo = legado_db::BookSourceRepository::new(conn);
        let mut found = Vec::with_capacity(urls.len());
        for url in &urls {
            match repo.find_by_url(url).map_err(db_err)? {
                Some(source) => found.push(source),
                None => return Err(rpc_err(format!("未找到书源: {url}"))),
            }
        }
        found
    };

    // 批2 T2-7：完整规则链（与 legacy 检验会话 / 自研 REST 同一实现与配置来源）
    let mut config = crate::legacy::source_check_api::load_check_config(state).await;
    crate::handlers::source_check::apply_keyword(&mut config, keyword.as_deref());
    let check_config = crate::handlers::source_check::to_source_check_config(&config);
    let deps = crate::handlers::web_book::server_deps(state)
        .map_err(|e| rpc_err(format!("抓取依赖初始化失败: {e}")))?;

    // 逐个校验（串行，避免并发对书源站点的压力；结果按输入顺序汇总），
    // 总时间上限 [`CHECK_SOURCES_TOTAL_TIMEOUT`]（见 [`run_serial_source_checks`]）
    let total_budget = CHECK_SOURCES_TOTAL_TIMEOUT;
    let (lines, passed, unchecked, budget_exhausted) =
        run_serial_source_checks(&deps, &sources, &check_config, total_budget).await;

    let mut summary = format!(
        "校验完成：共 {} 个，通过 {}，失败 {}{}\n\n{}",
        sources.len(),
        passed,
        sources.len() - passed - unchecked,
        if unchecked > 0 {
            format!("，未校验 {unchecked}")
        } else {
            String::new()
        },
        lines.join("\n")
    );
    if budget_exhausted {
        summary.push_str(&format!(
            "\n\n提示：本次调用已超过总时间上限 {} 秒，未校验的书源可分批重试。",
            total_budget.as_secs()
        ));
    }
    Ok(mcp_text(truncate_text(&summary, MCP_TEXT_LIMIT)))
}

/// 串行批量校验执行（[`call_check_sources`] 的核心循环，抽出便于测试）。
///
/// 每源以剩余总预算包裹 `run_source_check`：预算耗尽时在检书源被中断
/// （在途工作随 timeout 丢弃取消）、其余书源不再派发，均标记「未校验」
/// 并说明原因；已完成结果正常返回。生产路径传
/// [`CHECK_SOURCES_TOTAL_TIMEOUT`]；测试可注入小预算验证「未校验」路径。
///
/// 返回（结果行、通过数、未校验数、是否超出总时限）。
async fn run_serial_source_checks(
    deps: &legado_fetcher::deps::FetcherDeps,
    sources: &[legado_core::models::BookSource],
    check_config: &legado_fetcher::source_check::SourceCheckConfig,
    total_budget: std::time::Duration,
) -> (Vec<String>, usize, usize, bool) {
    let budget_seconds = total_budget.as_secs();
    let started_total = std::time::Instant::now();
    let mut lines = Vec::with_capacity(sources.len());
    let mut passed = 0usize;
    let mut unchecked = 0usize;
    let mut budget_exhausted = false;
    for (idx, source) in sources.iter().enumerate() {
        let remaining = total_budget.saturating_sub(started_total.elapsed());
        if budget_exhausted || remaining.is_zero() {
            budget_exhausted = true;
            unchecked += 1;
            lines.push(format!(
                "[{}/{}] — {} {} 未校验（超过单次调用总时间上限 {budget_seconds} 秒）",
                idx + 1,
                sources.len(),
                source.book_source_name,
                source.book_source_url
            ));
            continue;
        }
        let started = std::time::Instant::now();
        // 书源自身超时已在 run_source_check 内处理；此处仅受剩余总预算约束
        let outcome = match tokio::time::timeout(remaining, async {
            legado_fetcher::source_check::run_source_check(deps, source, check_config, None).await
        })
        .await
        {
            Ok(outcome) => outcome,
            Err(_) => {
                // 总预算在本源校验途中耗尽：本源标记未校验（校验被中断），
                // 后续书源同样不再派发
                unchecked += 1;
                lines.push(format!(
                    "[{}/{}] — {} {} 未校验（超过单次调用总时间上限 {budget_seconds} 秒，校验被中断）",
                    idx + 1,
                    sources.len(),
                    source.book_source_name,
                    source.book_source_url
                ));
                budget_exhausted = true;
                continue;
            }
        };
        let elapsed_ms = started.elapsed().as_millis() as i64;
        let ok = outcome.all_ok();
        if ok {
            passed += 1;
        }
        let mark = if ok { "✓" } else { "✗" };
        let mut line = format!(
            "[{}/{}] {} {} {} 耗时 {}ms",
            idx + 1,
            sources.len(),
            mark,
            source.book_source_name,
            source.book_source_url,
            elapsed_ms
        );
        if !ok {
            let errors = crate::handlers::source_check::collect_outcome_errors(&outcome);
            if !errors.is_empty() {
                line.push_str(&format!(" | {}", errors.join("; ")));
            }
        }
        lines.push(line);
    }
    (lines, passed, unchecked, budget_exhausted)
}

/// 内置帮助文档（#454）
///
/// 内容来源确认：Kotlin 端通过 MCP resources 暴露 `assets/web/help/md/*.md`；
/// Rust 侧以 include_str! 编译期内嵌同一目录的文档，无需运行时资产访问。
const HELP_DOCS: &[(&str, &str)] = &[
    (
        "ExtensionContentType",
        include_str!("../../../assets/web/help/md/ExtensionContentType.md"),
    ),
    (
        "SourceMBookHelp",
        include_str!("../../../assets/web/help/md/SourceMBookHelp.md"),
    ),
    (
        "SourceMRssHelp",
        include_str!("../../../assets/web/help/md/SourceMRssHelp.md"),
    ),
    (
        "appHelp",
        include_str!("../../../assets/web/help/md/appHelp.md"),
    ),
    (
        "autoTaskHelp",
        include_str!("../../../assets/web/help/md/autoTaskHelp.md"),
    ),
    (
        "debugHelp",
        include_str!("../../../assets/web/help/md/debugHelp.md"),
    ),
    (
        "dictRuleHelp",
        include_str!("../../../assets/web/help/md/dictRuleHelp.md"),
    ),
    (
        "httpTTSHelp",
        include_str!("../../../assets/web/help/md/httpTTSHelp.md"),
    ),
    (
        "jsHelp",
        include_str!("../../../assets/web/help/md/jsHelp.md"),
    ),
    (
        "readMenuHelp",
        include_str!("../../../assets/web/help/md/readMenuHelp.md"),
    ),
    (
        "regexHelp",
        include_str!("../../../assets/web/help/md/regexHelp.md"),
    ),
    (
        "replaceRuleHelp",
        include_str!("../../../assets/web/help/md/replaceRuleHelp.md"),
    ),
    (
        "rssRuleHelp",
        include_str!("../../../assets/web/help/md/rssRuleHelp.md"),
    ),
    (
        "ruleHelp",
        include_str!("../../../assets/web/help/md/ruleHelp.md"),
    ),
    (
        "txtTocRuleHelp",
        include_str!("../../../assets/web/help/md/txtTocRuleHelp.md"),
    ),
    (
        "webDavBookHelp",
        include_str!("../../../assets/web/help/md/webDavBookHelp.md"),
    ),
    (
        "webDavHelp",
        include_str!("../../../assets/web/help/md/webDavHelp.md"),
    ),
    (
        "xpathHelp",
        include_str!("../../../assets/web/help/md/xpathHelp.md"),
    ),
];

/// 列出应用内帮助文档（#454，对齐 Kotlin 帮助文档 resources，简化为工具）
async fn call_list_help_docs() -> Result<serde_json::Value, JsonRpcError> {
    let names: Vec<&str> = HELP_DOCS.iter().map(|(name, _)| *name).collect();
    Ok(mcp_text(format!(
        "共 {} 篇帮助文档（用 read_help_doc 按名称读取）：\n{}",
        names.len(),
        names.join("\n")
    )))
}

/// 读取单篇帮助文档（#454，对齐 Kotlin legado://help/{name} resource）
async fn call_read_help_doc(args: &serde_json::Value) -> Result<serde_json::Value, JsonRpcError> {
    let name = args
        .get("name")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().trim_end_matches(".md").to_string())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| rpc_err("参数 name 不能为空"))?;

    match HELP_DOCS.iter().find(|(doc_name, _)| *doc_name == name) {
        Some((_, content)) => Ok(mcp_text(truncate_text(content, MCP_TEXT_LIMIT))),
        None => Err(rpc_err(format!(
            "未找到帮助文档: {name}（用 list_help_docs 查看可用文档）"
        ))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicBool;
    use tokio::sync::Mutex;

    fn make_test_state() -> Arc<AppState> {
        let db = legado_db::init_in_memory_database().unwrap();
        Arc::new(AppState {
            db: Mutex::new(db),
            search_cancelled: Arc::new(AtomicBool::new(false)),
            download_manager: Mutex::new(legado_core::download_manager::DownloadManager::new(3)),
            injected_paths: Default::default(),
            legacy_review: Default::default(),
            source_check: Default::default(),
        })
    }

    #[test]
    fn test_list_tools_count() {
        let tools = list_tools();
        assert_eq!(tools.len(), 20);
    }

    #[test]
    fn test_list_tools_names() {
        let tools = list_tools();
        let names: Vec<&str> = tools.iter().map(|t| t.name.as_str()).collect();
        assert!(names.contains(&"search_books"));
        assert!(names.contains(&"get_chapters"));
        assert!(names.contains(&"read_chapter"));
        assert!(names.contains(&"get_bookshelf"));
        assert!(names.contains(&"add_to_bookshelf"));
        assert!(names.contains(&"list_sources"));
        assert!(names.contains(&"get_source"));
        assert!(names.contains(&"update_source"));
        assert!(names.contains(&"get_reading_progress"));
        assert!(names.contains(&"get_bookmarks"));
        assert!(names.contains(&"add_bookmark"));
        assert!(names.contains(&"get_replace_rules"));
        // 上游 #452-#456 新增 5 类工具
        assert!(names.contains(&"eval_js"));
        assert!(names.contains(&"get_cookies"));
        assert!(names.contains(&"clear_cookies"));
        assert!(names.contains(&"debug_source"));
        assert!(names.contains(&"get_debug_progress"));
        assert!(names.contains(&"check_sources"));
        assert!(names.contains(&"list_help_docs"));
        assert!(names.contains(&"read_help_doc"));
    }

    #[test]
    fn test_tool_input_schema_has_required() {
        let tools = list_tools();
        let search_tool = tools.iter().find(|t| t.name == "search_books").unwrap();
        let required = search_tool.input_schema.get("required").unwrap();
        assert!(required
            .as_array()
            .unwrap()
            .contains(&serde_json::json!("query")));
    }

    #[tokio::test]
    async fn test_get_tools_handler() {
        let resp = get_tools().await;
        assert_eq!(resp.0.len(), 20);
    }

    #[tokio::test]
    async fn test_call_tool_tools_list() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/list".to_string(),
            params: None,
            id: Some(serde_json::json!(1)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert_eq!(resp.0.jsonrpc, "2.0");
        assert!(resp.0.result.is_some());
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        assert_eq!(result.as_array().unwrap().len(), 20);
    }

    // ─── 上游 #452-#456 新工具执行逻辑测试 ───────────────────

    /// 构造一个 tools/call 请求的辅助函数
    fn make_call_req(name: &str, arguments: serde_json::Value) -> JsonRpcRequest {
        JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({ "name": name, "arguments": arguments })),
            id: Some(serde_json::json!(100)),
        }
    }

    /// 取 MCP 响应文本
    fn result_text(resp: &JsonRpcResponse) -> String {
        resp.result.as_ref().unwrap()["content"][0]["text"]
            .as_str()
            .unwrap()
            .to_string()
    }

    #[tokio::test]
    async fn test_eval_js_empty_param() {
        let state = make_test_state();
        let resp = call_tool(
            State(state),
            Json(make_call_req("eval_js", serde_json::json!({"js": "  "}))),
        )
        .await;
        assert!(resp.0.error.is_some());
        assert!(resp.0.error.unwrap().message.contains("js"));
    }

    #[tokio::test]
    async fn test_eval_js_source_not_found() {
        let state = make_test_state();
        let resp = call_tool(
            State(state),
            Json(make_call_req(
                "eval_js",
                serde_json::json!({"js": "1+1", "source_url": "https://missing.com"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_some());
        assert!(resp.0.error.unwrap().message.contains("未找到书源"));
    }

    #[tokio::test]
    async fn test_eval_js_without_quickjs_returns_is_error() {
        // 未启用 quickjs feature 时返回 isError（简化版降级路径）；
        // 启用 quickjs 时返回真实求值结果，两条路径均为成功响应。
        let state = make_test_state();
        let resp = call_tool(
            State(state),
            Json(make_call_req("eval_js", serde_json::json!({"js": "1+1"}))),
        )
        .await;
        assert!(resp.0.error.is_none());
        let text = result_text(&resp.0);
        assert!(text.contains("-- 结果 --") || text.contains("-- 错误 --"));
    }

    #[tokio::test]
    async fn test_cookies_get_set_clear_roundtrip() {
        let state = make_test_state();
        // 预置持久层 Cookie（tag 为二级域名，与工具实现一致）
        {
            let db = state.db.lock().await;
            let repo = legado_db::CookieRepository::new(db.connection());
            repo.upsert("example.com", "session=abc123").unwrap();
        }

        // 读取（子域名 URL 应命中二级域名）
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "get_cookies",
                serde_json::json!({"url": "https://www.example.com/book"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_none());
        assert!(result_text(&resp.0).contains("session=abc123"));

        // 清除
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "clear_cookies",
                serde_json::json!({"url": "https://www.example.com"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_none());
        assert!(result_text(&resp.0).contains("Cookie 已清除"));

        // 再次读取应为空
        let resp = call_tool(
            State(state),
            Json(make_call_req(
                "get_cookies",
                serde_json::json!({"url": "https://example.com"}),
            )),
        )
        .await;
        assert!(result_text(&resp.0).contains("没有 Cookie"));
    }

    /// P1 回归钉死：多段 TLD / IP host 的 get/clear Cookie 键 = 存储键
    ///（旧实现塌缩为 `com.cn`/`1.10`，清除空转、get 误报「没有 Cookie」）
    #[tokio::test]
    async fn test_cookies_keys_match_storage_for_multi_tld_and_ip() {
        let state = make_test_state();
        // 以存储侧键（ETLD+1 / IP 自身）预置持久层
        {
            let db = state.db.lock().await;
            let repo = legado_db::CookieRepository::new(db.connection());
            repo.upsert("a.com.cn", "site=alice").unwrap();
            repo.upsert("192.168.1.10", "lan=local").unwrap();
        }

        // 多段 TLD：子域 URL 命中 `a.com.cn` 行
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "get_cookies",
                serde_json::json!({"url": "https://www.a.com.cn/book"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_none());
        assert!(result_text(&resp.0).contains("site=alice"));

        // IP：IP URL 命中 `192.168.1.10` 行
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "get_cookies",
                serde_json::json!({"url": "http://192.168.1.10:8080/x"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_none());
        assert!(result_text(&resp.0).contains("lan=local"));

        // 清除多段 TLD 站点：真删到 `a.com.cn` 行，且不误伤 IP 行
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "clear_cookies",
                serde_json::json!({"url": "https://www.a.com.cn/"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_none());
        let db = state.db.lock().await;
        let repo = legado_db::CookieRepository::new(db.connection());
        assert!(repo.get_by_tag("a.com.cn").unwrap().is_none());
        assert!(repo.get_by_tag("192.168.1.10").unwrap().is_some());
    }

    #[tokio::test]
    async fn test_cookies_missing_url_param() {
        let state = make_test_state();
        for tool in ["get_cookies", "clear_cookies"] {
            let resp = call_tool(
                State(state.clone()),
                Json(make_call_req(tool, serde_json::json!({}))),
            )
            .await;
            assert!(resp.0.error.is_some());
        }
    }

    /// [正确性 2026-09-24] 并发「删行被夹在写方 RMW 中间」→ 旧视图写回复活已删行
    ///
    /// 写方线程模拟写方 RMW：取 D(dk) → 旧视图（预置的 "s=1"）→ 等放行信号
    ///（超时 2s）→ 旧视图落库 → 放 D。删除侧调 MCP 工具 `clear_cookies`。
    ///
    /// 红态（删除侧 = 裸 delete_by_tag，未纳入保护域）：删除在写方持 D 期间
    /// 完成，随后写方落库旧视图 → 行复活（断言失败）。
    /// 绿态（删除侧 = spawn_blocking 内取 D + C 守卫删行）：删除被 D 阻塞，
    /// 写方落库放 D 后删除才执行 → 行被最终删除（断言通过）。
    #[tokio::test]
    async fn test_clear_cookies_concurrent_rmw_no_resurrection() {
        let state = make_test_state();
        const DK: &str = "rmwserver.test";
        const URL: &str = "https://www.rmwserver.test/x";

        // 预置持久行（写方旧视图来源）
        {
            let db = state.db.lock().await;
            let repo = legado_db::CookieRepository::new(db.connection());
            repo.upsert(DK, "s=1").unwrap();
        }

        let (captured_tx, captured_rx) = std::sync::mpsc::channel();
        let (go_tx, go_rx) = std::sync::mpsc::channel();
        let state_writer = state.clone();
        let writer = std::thread::spawn(move || {
            // 写方保护域（D）：与生产 jar 写回路径同一把锁
            let _d = legado_net::cookie_store::domain_write_lock(DK);
            let _ = captured_tx.send(());
            // 绿态：删除侧阻塞在 D 上 → 此处必然超时；红态：删除已完成
            let _ = go_rx.recv_timeout(std::time::Duration::from_secs(2));
            // 旧视图落库（独立线程无 tokio runtime 上下文 →
            // 自建当前线程 runtime 取 db 锁）
            let rt = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            rt.block_on(async move {
                let db = state_writer.db.lock().await;
                let repo = legado_db::CookieRepository::new(db.connection());
                repo.upsert(DK, "s=1").unwrap();
            });
            // 放 D（guard drop）
        });
        captured_rx.recv().expect("写方应完成视图捕获（持 D）");

        // 删除侧：MCP 工具调用（红态：裸删除立即完成；绿态：spawn_blocking 内 D + C）
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "clear_cookies",
                serde_json::json!({"url": URL}),
            )),
        )
        .await;
        assert!(
            resp.0.error.is_none(),
            "clear_cookies 应成功: {:?}",
            resp.0.error
        );

        // 放行写方落库（绿态下写方已超时落库；红态下落库发生在删除完成之后 → 复活）
        let _ = go_tx.send(());
        writer.join().expect("写方线程不应 panic");

        let db = state.db.lock().await;
        let repo = legado_db::CookieRepository::new(db.connection());
        assert!(
            repo.get_by_tag(DK).unwrap().is_none(),
            "删行不得被写方旧视图复活（删行被夹在 RMW 中间后写回）"
        );
    }

    #[tokio::test]
    async fn test_debug_source_and_progress() {
        let state = make_test_state();
        // 预置一个书源
        {
            let db = state.db.lock().await;
            let repo = legado_db::BookSourceRepository::new(db.connection());
            repo.insert(&legado_core::models::BookSource {
                book_source_url: "https://src-debug.com".to_string(),
                book_source_name: "调试源".to_string(),
                ..legado_core::models::BookSource::default()
            })
            .unwrap();
        }

        // 创建调试会话
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "debug_source",
                serde_json::json!({"url": "https://src-debug.com", "key": "斗破苍穹"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_none());
        let text = result_text(&resp.0);
        assert!(text.contains("调试会话已创建"));
        let session_id = text
            .lines()
            .next()
            .unwrap()
            .trim_start_matches("调试会话已创建：")
            .to_string();

        // 查询进度（会话存在）
        let resp = call_tool(
            State(state),
            Json(make_call_req(
                "get_debug_progress",
                serde_json::json!({"session_id": session_id}),
            )),
        )
        .await;
        assert!(resp.0.error.is_none());
        let text = result_text(&resp.0);
        assert!(text.contains("status: running"));
        assert!(text.contains("调试源"));
    }

    #[tokio::test]
    async fn test_debug_source_not_found() {
        let state = make_test_state();
        let resp = call_tool(
            State(state),
            Json(make_call_req(
                "debug_source",
                serde_json::json!({"url": "https://missing.com", "key": "k"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_some());
        assert!(resp.0.error.unwrap().message.contains("未找到书源"));
    }

    #[tokio::test]
    async fn test_get_debug_progress_session_not_found() {
        let state = make_test_state();
        let resp = call_tool(
            State(state),
            Json(make_call_req(
                "get_debug_progress",
                serde_json::json!({"session_id": "no_such_session"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_some());
        assert!(resp.0.error.unwrap().message.contains("未找到调试会话"));
    }

    #[tokio::test]
    async fn test_check_sources_param_validation() {
        let state = make_test_state();

        // 空列表报错
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "check_sources",
                serde_json::json!({"urls": []}),
            )),
        )
        .await;
        assert!(resp.0.error.is_some());

        // 超过 50 个报错
        let urls: Vec<String> = (0..51).map(|i| format!("https://s{i}.com")).collect();
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "check_sources",
                serde_json::json!({"urls": urls}),
            )),
        )
        .await;
        assert!(resp.0.error.is_some());
        assert!(resp.0.error.unwrap().message.contains("50"));

        // 未找到书源报错
        let resp = call_tool(
            State(state),
            Json(make_call_req(
                "check_sources",
                serde_json::json!({"urls": ["https://missing.com"]}),
            )),
        )
        .await;
        assert!(resp.0.error.is_some());
        assert!(resp.0.error.unwrap().message.contains("未找到书源"));
    }

    /// 批2 T2-7：`check_sources` 已切换到完整规则链——规则命中的 mock 源判
    /// ✓，`bookList` 规则不命中的源判 ✗ 并携带「搜索失效」（旧简化链会对
    /// 后者假阳通过）。校验配置经 caches `config:check*` 键隔离到搜索步骤。
    #[tokio::test]
    async fn test_check_sources_runs_full_rule_chain() {
        use axum::response::Html;
        use axum::routing::get;
        use legado_core::models::rule::SearchRule;
        use legado_db::repository::cache_repository::CacheRepository;
        use legado_db::repository::Repository;

        // mock 源站：任意路径返回同一搜索页（含规则命中的书籍条目）
        let app = axum::Router::new().fallback(get(|| async {
            Html(
                r#"<html><body><div class="book"><a class="name" href="/book/1">测试书</a><span class="author">作者甲</span></div></body></html>"#
                    .to_string(),
            )
        }));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        let base = format!("http://{addr}");

        let state = make_test_state();
        {
            let db = state.db.lock().await;
            let cache = CacheRepository::new(db.connection());
            for (key, value) in [
                ("config:checkSearch", "true"),
                ("config:checkDiscovery", "false"),
                ("config:checkInfo", "false"),
                ("config:checkCategory", "false"),
                ("config:checkContent", "false"),
                ("config:checkDomain", "false"),
                ("config:checkSourceTimeout", "10000"),
            ] {
                cache.put(key, value, 0).unwrap();
            }
            let repo = legado_db::BookSourceRepository::new(db.connection());
            let mut good = legado_core::models::BookSource {
                book_source_url: format!("{base}/good"),
                book_source_name: "T2-7 好源".to_string(),
                search_url: Some(format!("{base}/search?q={{key}}")),
                ..Default::default()
            };
            good.rule_search = Some(SearchRule {
                book_list: Some("@css:.book".to_string()),
                name: Some("@css:.name@text".to_string()),
                author: Some("@css:.author@text".to_string()),
                book_url: Some("@css:.name@href".to_string()),
                ..Default::default()
            });
            let mut bad = legado_core::models::BookSource {
                book_source_url: format!("{base}/bad"),
                book_source_name: "T2-7 坏源".to_string(),
                search_url: Some(format!("{base}/search?q={{key}}")),
                ..Default::default()
            };
            bad.rule_search = Some(SearchRule {
                book_list: Some("@css:.missing".to_string()),
                ..Default::default()
            });
            repo.insert(&good).unwrap();
            repo.insert(&bad).unwrap();
        }

        let resp = call_tool(
            State(state),
            Json(make_call_req(
                "check_sources",
                serde_json::json!({
                    "urls": [format!("{base}/good"), format!("{base}/bad")],
                }),
            )),
        )
        .await;
        assert!(resp.0.error.is_none(), "实际: {:?}", resp.0.error);
        let text = serde_json::to_string(&resp.0.result.unwrap()).unwrap();
        assert!(text.contains("通过 1，失败 1"), "实际: {text}");
        assert!(text.contains("✓ T2-7 好源"), "实际: {text}");
        assert!(text.contains("✗ T2-7 坏源"), "实际: {text}");
        assert!(text.contains("搜索失效"), "实际: {text}");
    }

    /// 审查建议 2：总时间上限生效——已完成书源有结果，在检书源被中断、
    /// 未派发书源均标记「未校验」并说明原因
    #[tokio::test]
    async fn test_check_sources_total_timeout_marks_unchecked() {
        use axum::response::Html;
        use axum::routing::get;
        use legado_core::models::rule::SearchRule;
        use legado_db::repository::cache_repository::CacheRepository;

        // mock 源站：/slow 延迟 30s 才响应（远超注入预算），其余路径立即返回
        let app = axum::Router::new()
            .route(
                "/slow",
                get(|| async {
                    tokio::time::sleep(std::time::Duration::from_secs(30)).await;
                    Html("<html><body></body></html>".to_string())
                }),
            )
            .fallback(get(|| async {
                Html(
                    r#"<html><body><div class="book"><a class="name" href="/book/1">测试书</a><span class="author">作者甲</span></div></body></html>"#
                        .to_string(),
                )
            }));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        let base = format!("http://{addr}");

        let state = make_test_state();
        {
            let db = state.db.lock().await;
            let cache = CacheRepository::new(db.connection());
            for (key, value) in [
                ("config:checkSearch", "true"),
                ("config:checkDiscovery", "false"),
                ("config:checkInfo", "false"),
                ("config:checkCategory", "false"),
                ("config:checkContent", "false"),
                ("config:checkDomain", "false"),
                // 单源超时远大于注入预算 → 中断必然来自外层总预算
                ("config:checkSourceTimeout", "60000"),
            ] {
                cache.put(key, value, 0).unwrap();
            }
        }

        let rule = || SearchRule {
            book_list: Some("@css:.book".to_string()),
            name: Some("@css:.name@text".to_string()),
            author: Some("@css:.author@text".to_string()),
            book_url: Some("@css:.name@href".to_string()),
            ..Default::default()
        };
        let sources = vec![
            legado_core::models::BookSource {
                book_source_url: format!("{base}/fast1"),
                book_source_name: "快源甲".to_string(),
                search_url: Some(format!("{base}/search?q={{key}}")),
                rule_search: Some(rule()),
                ..Default::default()
            },
            legado_core::models::BookSource {
                book_source_url: format!("{base}/slow"),
                book_source_name: "慢源".to_string(),
                search_url: Some(format!("{base}/slow?q={{key}}")),
                rule_search: Some(rule()),
                ..Default::default()
            },
            legado_core::models::BookSource {
                book_source_url: format!("{base}/fast2"),
                book_source_name: "快源乙".to_string(),
                search_url: Some(format!("{base}/search?q={{key}}")),
                rule_search: Some(rule()),
                ..Default::default()
            },
        ];

        let deps = crate::handlers::web_book::server_deps(&state).unwrap();
        let mut config = crate::legacy::source_check_api::load_check_config(&state).await;
        crate::handlers::source_check::apply_keyword(&mut config, None);
        let check_config = crate::handlers::source_check::to_source_check_config(&config);

        // 注入 2s 预算：快源甲应在预算内完成；慢源在预算耗尽时被中断；
        // 快源乙不再派发
        let (lines, passed, unchecked, exhausted) = run_serial_source_checks(
            &deps,
            &sources,
            &check_config,
            std::time::Duration::from_secs(2),
        )
        .await;

        assert!(exhausted, "总时限应标记为已超出");
        assert_eq!(passed, 1, "实际: {lines:?}");
        assert_eq!(unchecked, 2, "实际: {lines:?}");
        assert!(lines[0].contains("✓ 快源甲"), "实际: {lines:?}");
        assert!(
            lines[1].contains("未校验") && lines[1].contains("校验被中断"),
            "实际: {lines:?}"
        );
        assert!(
            lines[1].contains(&format!("{base}/slow")),
            "被中断书源应写明地址，实际: {lines:?}"
        );
        assert!(
            lines[2].contains("未校验") && !lines[2].contains("中断"),
            "实际: {lines:?}"
        );
        assert!(lines[2].contains("快源乙"), "实际: {lines:?}");
    }

    #[tokio::test]
    async fn test_list_help_docs() {
        let state = make_test_state();
        let resp = call_tool(
            State(state),
            Json(make_call_req("list_help_docs", serde_json::json!({}))),
        )
        .await;
        assert!(resp.0.error.is_none());
        let text = result_text(&resp.0);
        assert!(text.contains("共 18 篇"));
        assert!(text.contains("jsHelp"));
        assert!(text.contains("ruleHelp"));
    }

    #[tokio::test]
    async fn test_read_help_doc_found_and_missing() {
        let state = make_test_state();

        // 存在（支持带 .md 后缀与不带）
        let resp = call_tool(
            State(state.clone()),
            Json(make_call_req(
                "read_help_doc",
                serde_json::json!({"name": "debugHelp.md"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_none());
        assert!(!result_text(&resp.0).trim().is_empty());

        // 不存在
        let resp = call_tool(
            State(state),
            Json(make_call_req(
                "read_help_doc",
                serde_json::json!({"name": "noSuchDoc"}),
            )),
        )
        .await;
        assert!(resp.0.error.is_some());
        assert!(resp.0.error.unwrap().message.contains("未找到帮助文档"));
    }

    #[tokio::test]
    async fn test_call_tool_get_bookshelf_empty() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "get_bookshelf",
                "arguments": {}
            })),
            id: Some(serde_json::json!(5)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("empty"));
    }

    #[tokio::test]
    async fn test_call_tool_add_and_get_bookshelf() {
        let state = make_test_state();

        // Add a book
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "add_to_bookshelf",
                "arguments": { "book_url": "https://example.com/b1", "book_name": "斗破苍穹", "author": "天蚕土豆", "source_url": "https://src.com" }
            })),
            id: Some(serde_json::json!(1)),
        };
        let resp = call_tool(State(state.clone()), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("斗破苍穹"));

        // Get bookshelf
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "get_bookshelf",
                "arguments": {}
            })),
            id: Some(serde_json::json!(2)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("斗破苍穹"));
        assert!(text.contains("天蚕土豆"));
    }

    #[tokio::test]
    async fn test_call_tool_search_books() {
        let state = make_test_state();

        // Add a book first
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "add_to_bookshelf",
                "arguments": { "book_url": "https://example.com/b1", "book_name": "斗破苍穹", "author": "天蚕土豆", "source_url": "https://src.com" }
            })),
            id: Some(serde_json::json!(1)),
        };
        let _ = call_tool(State(state.clone()), Json(req)).await;

        // Search
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "search_books",
                "arguments": { "query": "斗破苍穹" }
            })),
            id: Some(serde_json::json!(2)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("斗破苍穹"));
    }

    #[tokio::test]
    async fn test_call_tool_search_books_no_results() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "search_books",
                "arguments": { "query": "不存在的书" }
            })),
            id: Some(serde_json::json!(2)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("No books found"));
    }

    #[tokio::test]
    async fn test_call_tool_get_chapters_empty() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "get_chapters",
                "arguments": { "book_url": "https://example.com/book1" }
            })),
            id: Some(serde_json::json!(3)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("No chapters found"));
    }

    #[tokio::test]
    async fn test_call_tool_read_chapter_not_cached() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "read_chapter",
                "arguments": { "chapter_url": "https://example.com/ch1" }
            })),
            id: Some(serde_json::json!(4)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("not cached"));
    }

    #[tokio::test]
    async fn test_call_tool_list_sources_empty() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "list_sources",
                "arguments": {}
            })),
            id: Some(serde_json::json!(10)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("No book sources"));
    }

    #[tokio::test]
    async fn test_call_tool_get_source_not_found() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "get_source",
                "arguments": { "source_url": "https://nonexistent.com" }
            })),
            id: Some(serde_json::json!(11)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("not found"));
    }

    #[tokio::test]
    async fn test_call_tool_update_source_not_found() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "update_source",
                "arguments": { "source_url": "https://nonexistent.com", "name": "new" }
            })),
            id: Some(serde_json::json!(12)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_some());
        let err = resp.0.error.unwrap();
        assert_eq!(err.code, -32000);
    }

    #[tokio::test]
    async fn test_call_tool_get_reading_progress_not_found() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "get_reading_progress",
                "arguments": { "book_url": "https://nonexistent.com" }
            })),
            id: Some(serde_json::json!(13)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("not found"));
    }

    #[tokio::test]
    async fn test_call_tool_get_bookmarks_empty() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "get_bookmarks",
                "arguments": {}
            })),
            id: Some(serde_json::json!(14)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("No bookmarks"));
    }

    #[tokio::test]
    async fn test_call_tool_add_bookmark() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "add_bookmark",
                "arguments": {
                    "book_name": "Test Book",
                    "chapter_index": 0,
                    "book_text": "some highlighted text",
                    "content": "my note"
                }
            })),
            id: Some(serde_json::json!(15)),
        };
        let resp = call_tool(State(state.clone()), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("Bookmark added"));

        // Verify it exists
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "get_bookmarks",
                "arguments": { "book_name": "Test Book" }
            })),
            id: Some(serde_json::json!(16)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("some highlighted text"));
    }

    #[tokio::test]
    async fn test_call_tool_get_replace_rules_empty() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "get_replace_rules",
                "arguments": {}
            })),
            id: Some(serde_json::json!(17)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.error.is_none());
        let result = resp.0.result.unwrap();
        let text = result["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("No replace rules"));
    }

    #[tokio::test]
    async fn test_call_tool_unknown_method() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "nonexistent/method".to_string(),
            params: None,
            id: Some(serde_json::json!(7)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.result.is_none());
        let err = resp.0.error.unwrap();
        assert_eq!(err.code, -32601);
        assert!(err.message.contains("Unknown method"));
    }

    #[tokio::test]
    async fn test_call_tool_unknown_tool() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: Some(serde_json::json!({
                "name": "nonexistent_tool",
                "arguments": {}
            })),
            id: Some(serde_json::json!(8)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.result.is_none());
        let err = resp.0.error.unwrap();
        assert_eq!(err.code, -32601);
        assert!(err.message.contains("Unknown tool"));
    }

    #[tokio::test]
    async fn test_call_tool_missing_params() {
        let state = make_test_state();
        let req = JsonRpcRequest {
            jsonrpc: "2.0".to_string(),
            method: "tools/call".to_string(),
            params: None,
            id: Some(serde_json::json!(9)),
        };
        let resp = call_tool(State(state), Json(req)).await;
        assert!(resp.0.result.is_none());
        let err = resp.0.error.unwrap();
        assert_eq!(err.code, -32602);
        assert!(err.message.contains("Missing params"));
    }

    #[test]
    fn test_json_rpc_request_deserialize() {
        let json_str = r#"{"jsonrpc":"2.0","method":"tools/list","id":1}"#;
        let req: JsonRpcRequest = serde_json::from_str(json_str).unwrap();
        assert_eq!(req.jsonrpc, "2.0");
        assert_eq!(req.method, "tools/list");
        assert!(req.params.is_none());
        assert_eq!(req.id, Some(serde_json::json!(1)));
    }

    #[test]
    fn test_json_rpc_response_serialize() {
        let resp = JsonRpcResponse {
            jsonrpc: "2.0".to_string(),
            result: Some(serde_json::json!({"ok": true})),
            error: None,
            id: Some(serde_json::json!(42)),
        };
        let val = serde_json::to_value(&resp).unwrap();
        assert_eq!(val["jsonrpc"], "2.0");
        assert_eq!(val["result"]["ok"], true);
        assert!(val["error"].is_null());
        assert_eq!(val["id"], 42);
    }
}
