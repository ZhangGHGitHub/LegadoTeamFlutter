//! 书架管理 API
//!
//! 提供书籍的增删改查操作，通过 BookRepository 访问数据库。

use std::path::{Component, Path, PathBuf};
use std::sync::{Mutex, OnceLock};

use legado_core::models::{book_type, Book};
use legado_core::{LegadoError, LegadoResult};
use legado_db::import::RoomImporter;
use legado_db::repository::Repository;
use legado_db::{BookChapterRepository, BookRepository};

use crate::db_state::{documents_root, resolve_local_book_path, with_database};

/// 获取书架上所有书籍
pub fn list_books() -> LegadoResult<Vec<Book>> {
    with_database(|db| {
        let repo = BookRepository::new(db.connection());
        // Task#125 P0：仅返回已入书架的书，过滤 notShelf 临时书（搜索/发现打开的在线书）
        repo.find_all_in_shelf()
    })
}

/// [B-2 | P2-8 写侧防守 | 2026-09-18 审查 P1-1 | 批43b] 整书快照写的
/// **受保护列**合并（陈旧 Dart Book 不得反写真源）：
///
/// 1) **书源字段** `origin` / `originName` / `originBookUrl`：语义唯一——
///    只由换源事务（source_switch.rs）与 preUpdateJs 钩子（reader.rs）写入，
///    书架侧**不存在合法的清空/改源场景**（改源走 `switch_book_source` API）。
///    Dart 侧持有的 Book 是陈旧内存快照（目录页/详情页 `_book` 对象不随换源
///    更新），全行回写会把换源结果（origin/originBookUrl=新源）打回旧源，
///    形成「origin=旧源 + 目录=新源章节」的不一致态，按旧源取正文必然失败。
///    合并规则：库内既有值非空 → 既有值优先（入参忽略）；既有值为空 → 用
///    入参补齐（含 [P2-8 P1-1] 的 originBookUrl 入参为空补齐场景）。
///
/// 2) **本地 TXT 的 `tocUrl`**（[批43b P1-1]）：库内值（含**空串**）一律
///    优先，整书更新**永不写入**该列——只由 `set_book_toc_rule`（单列写）与
///    备份/导入写入。批43 起「恢复默认」是合法清空（`setBookTocRule(null)`
///    把库内值写成空串）；旧规则「库内为空则用入参补齐」会让陈旧快照里的
///    旧规则在清空后复活，用户看到的「恢复默认」在下一次整书回写即失效。
///    非本地 TXT 书（在线书目录页地址）保持原有的「既有非空优先、空则补齐」
///    语义，避免影响换源场景的 tocUrl 自愈。
///
/// 3) **目录派生字段** `totalChapterNum` / `latestChapterTitle` /
///    `latestChapterTime`（[批43b P1-2]）：唯一写入口是目录真源——懒解析
///    （`reader::get_chapters`）、在线刷新（`refresh_toc`）与规则变更后的
///    重置（`set_book_toc_rule`）。`setBookTocRule` 返回的 Book 在重解析前
///    派生字段已被重置为 0/NULL；Dart 若把该快照（或书架/目录页更旧的
///    快照）整书写回，会把刚解析出的 N 打回 0，且目录缓存命中路径不再修复。
///    故整书更新一律取库内值（新建路径仍按入参落库）。
///
/// 4) **分组掩码 `group`**（[2026-12-27 分组受保护列收敛]，仅
///    `protect_group=true` 即 `update_book` 路径启用）：用户手动分组
///    （书架管理页「移动到分组」/详情页换组/分组管理页，均经
///    `set_book_group` 单列写）不得被陈旧 Dart 快照的整书回写打回旧值——
///    规则组位可由标签分组规则在下次保存补回，手动组位不会。写入时
///    `group` 以库内既有值为准，调用方随后并入规则掩码（只加不摘）。
///    `add_book`（upsert/新建）**不启用**本保护：新加入书架的书分组按
///    传入对象保存（再并入规则掩码），行为与收敛前一致。
///
/// `variable` / `customTag` 等**不参与**合并——用户可合法清空/修改，保持
/// 全行写入语义（入参为准）。
///
/// [批18c 设备复验 | 2026-10-27] origin 的例外：远程书库导入先把文件导入为
/// 本地书（`loc_book`），再用 `update_book` 改写为 `webDav::<url>`。这是
/// 「存储位置」变化而非换源，若沿用「既有非空即优先」会被打回 `loc_book`，
/// 导致远程书 origin 丢失。故入参为 WebDAV origin 且库内为本地/WebDAV
/// origin 时，允许入参覆盖；在线书源（http(s)）仍按 B-2 防回退。
fn merge_protected_columns(
    repo: &BookRepository<'_>,
    book: &mut Book,
    protect_group: bool,
) -> LegadoResult<()> {
    use legado_core::models::book_type;

    let Ok(Some(existing)) = repo.find_by_url(&book.book_url) else {
        return Ok(());
    };
    let incoming_is_webdav = book_type::is_web_dav_origin(book.origin.trim());
    let existing_is_storage = existing.origin.trim() == book_type::LOCAL_TAG
        || book_type::is_web_dav_origin(existing.origin.trim());
    let allow_webdav_rewrite = incoming_is_webdav && existing_is_storage;
    // 先判定再搬移字段（String 字段 move 后不能再借用 existing）
    let existing_is_local_txt = is_local_txt_book(&existing);
    if !existing.origin.trim().is_empty() && !allow_webdav_rewrite {
        book.origin = existing.origin;
    }
    if !existing.origin_name.trim().is_empty() {
        book.origin_name = existing.origin_name;
    }
    if existing_is_local_txt {
        // [批43b P1-1] 本地 TXT：库内值优先（含空串），整书更新不写该列
        book.toc_url = existing.toc_url;
    } else if !existing.toc_url.trim().is_empty() {
        book.toc_url = existing.toc_url;
    }
    if !existing.origin_book_url.trim().is_empty() {
        book.origin_book_url = existing.origin_book_url;
    }
    // [批43b P1-2] 目录派生字段只认库内真源
    book.total_chapter_num = existing.total_chapter_num;
    book.latest_chapter_title = existing.latest_chapter_title;
    book.latest_chapter_time = existing.latest_chapter_time;
    // [2026-12-27 分组受保护列收敛] 仅 update_book 路径：group 以库内既有值
    // 为准（手动分组不得被陈旧快照回退），调用方随后并入规则掩码（只加不摘）；
    // add_book 不启用（新加入书架的书分组按传入对象保存）。
    if protect_group {
        book.group = existing.group;
    }
    Ok(())
}

/// [批35b P2-2] 整书快照写的「用户可见开关」缺键合并：
///
/// `repo.update` 是全行 UPDATE（`disableReadRecord` 列参与 SET），整书
/// 载荷缺该键时 `#[serde(default)]` 会补成 `false`，把库内已置真的开关
/// 打回假。规则与 [`merge_protected_columns`] 不同——这里**只认缺键**：
/// - 载荷显式携带 `disableReadRecord`（含 `false`）→ 以入参为准（用户
///   主动开启/关闭，或备份恢复的完整快照）；
/// - 载荷缺键或为 `null` → 保留库内既有值（新建路径按 `false` 落库）。
///
/// 扩展点：后续其它「用户可见开关」若加入整书快照载荷且存在陈旧的
/// Dart 快照回写风险，同样加入本函数的保留名单。
fn merge_missing_user_switches(
    repo: &BookRepository<'_>,
    book: &mut Book,
    disable_read_record_present: bool,
) -> LegadoResult<()> {
    if disable_read_record_present {
        return Ok(());
    }
    let Ok(Some(existing)) = repo.find_by_url(&book.book_url) else {
        return Ok(()); // 新建（或查询失败时保持入参默认值）
    };
    book.disable_read_record = existing.disable_read_record;
    Ok(())
}

/// 解析整书 JSON，并返回 `disableReadRecord` 键是否「显式携带」
///
/// `null` 视同缺键（便于 `Option` 语义的调用方），随后移除该键，避免
/// `bool` 反序列化因 `null` 失败。
fn parse_book_json_for_update(book_json: &str) -> LegadoResult<(Book, bool)> {
    let mut value: serde_json::Value = serde_json::from_str(book_json)
        .map_err(|e| legado_core::LegadoError::Ffi(format!("Book JSON 解析失败: {e}")))?;
    let present = !matches!(
        value.get("disableReadRecord"),
        None | Some(serde_json::Value::Null)
    );
    if let Some(obj) = value.as_object_mut().filter(|_| !present) {
        // `null` 视同缺键：移除后按 bool 默认 false 反序列化，
        // 缺键语义由调用方的 merge_missing_user_switches 兜底
        obj.remove("disableReadRecord");
    }
    let book: Book = serde_json::from_value(value)
        .map_err(|e| legado_core::LegadoError::Ffi(format!("Book JSON 解析失败: {e}")))?;
    Ok((book, present))
}

/// 同名同作者冲突错误文案（add_book 预检与 DB 唯一索引兜底两条路径共用，
/// 保证用户看到的提示一致）
fn bookshelf_conflict_error(book: &Book) -> LegadoError {
    let author_desc = if book.author.trim().is_empty() {
        "（无作者）"
    } else {
        book.author.as_str()
    };
    LegadoError::Internal(format!(
        "书架上已存在同名同作者的书《{}》（作者：{}），本次添加未生效，原有书籍及其章节未受影响。",
        book.name, author_desc
    ))
}

/// 添加书籍到书架（upsert：地址已存在时按更新已有书籍处理，否则新建）。
///
/// [2.0.521 实机验收 3.7] 地址不存在、但书架上已有同名同作者的另一本书时
/// **返回错误**（含明确冲突提示），不替换既有书、不触碰其任何数据。
///
/// [2.0.521 独立审查意见 2] 新建路径不再依赖 `update()` 的 INSERT OR REPLACE
/// 兜底：预检（find_by_name_author）与 DB 唯一索引兜底（insert_new_book 普通
/// INSERT）双保险——先检查后写入不在同一事务，并发窗口漏过预检时由
/// index_books_name_author 唯一索引拒绝插入，冲突提示一致，既有数据分毫不动。
pub fn add_book(book_json: &str) -> LegadoResult<Book> {
    let (mut book, disable_read_record_present) = parse_book_json_for_update(book_json)?;
    with_database(|db| {
        let repo = BookRepository::new(db.connection());
        // Task#125 P0：用原地 UPDATE 语义的 upsert，避免对已存在的临时书
        // 触发 INSERT OR REPLACE 级联删除其章节目录（转正/重复加入书架时安全）
        merge_protected_columns(&repo, &mut book, false)?; // [B-2 / P2-8 / 批43b] 受保护列防回退
                                                           // [2026-12-27] group 保护不适用于 add_book：新加入书架的书分组按传入对象保存
                                                           // [批35b P2-2] 缺键时保留库内书级阅读记录开关（重复加入书架不回退）
        merge_missing_user_switches(&repo, &mut book, disable_read_record_present)?;
        // [步骤 5 第二轮 | 2026-12-27] 标签分组规则自动归组（契约 §2.2/§2.58）：
        // 写入前按规则计算本书组掩码并入（只加不摘；非法规则单条跳过）；
        // 计算或建组失败中止本次添加（写前上抛，对齐参考版 Book.save()）。
        // upsert 与新建两分支共用本次计算结果。
        let mask = legado_db::compute_book_group_mask(
            db.connection(),
            book.custom_tag.as_deref().unwrap_or(""),
            book.kind.as_deref().unwrap_or(""),
        )?;
        book.group |= mask;
        if repo.find_by_url(&book.book_url)?.is_some() {
            // 地址已存在：原地 UPDATE（update() 的 exists 分支，行为与修复前一致）
            repo.update(&book)?;
            return Ok(book);
        }
        // 地址不存在 → 新建路径。
        // [2.0.521 实机验收 3.7 修复] 此前经 update() 的 insert_replace 兜底
        // （INSERT OR REPLACE），会命中二级唯一索引 index_books_name_author
        // (name, author)，删除书架上另一本同名同作者的既有行，并经 chapters
        // 外键 ON DELETE CASCADE 清空其全部章节——静默丢数据。批量导入走的
        // insert() 已有 D5 冲突预检保护，单本添加此前绕过了它。
        // [独立审查意见 2] 先检查后写入不在同一事务，并发窗口可能漏过预检，
        // 故双保险：① 预检 find_by_name_author（与 insert() 的 D5 同口径，
        // name+author 精确匹配）命中即报冲突；② insert_new_book 普通 INSERT
        // （绝不替换既有行），唯一索引作最终仲裁，被拒时返回同一冲突文案。
        // 同名书并存/迁移策略后续专项决定，本修复只保证不丢数据且用户可感知。
        if let Some(conflict) = repo.find_by_name_author(&book.name, &book.author)? {
            if conflict.book_url != book.book_url {
                return Err(bookshelf_conflict_error(&book));
            }
        }
        if !repo.insert_new_book(&book)? {
            return Err(bookshelf_conflict_error(&book));
        }
        Ok(book)
    })
}

/// 更新书籍信息（JSON 序列化传入）
pub fn update_book(book_json: &str) -> LegadoResult<()> {
    let (mut book, disable_read_record_present) = parse_book_json_for_update(book_json)?;
    with_database(|db| {
        let repo = BookRepository::new(db.connection());
        merge_protected_columns(&repo, &mut book, true)?; // [B-2] 陈旧快照不得撤销换源/规则/派生字段
                                                          // [2026-12-27 分组受保护列收敛] protect_group=true：group 以库内值为准，
                                                          // 下方仅并入规则掩码（手动分组不被陈旧快照回退）
                                                          // [批35b P2-2] 缺键时保留库内开关：整书全行写不得把 true 覆盖为 false
        merge_missing_user_switches(&repo, &mut book, disable_read_record_present)?;
        // [步骤 5 第二轮 | 2026-12-27] 标签分组规则自动归组（契约 §2.2/§2.58）：
        // 写入前按规则计算本书组掩码并入（只加不摘；非法规则单条跳过）；
        // 计算或建组失败中止本次保存（写前上抛，对齐参考版 Book.save()），
        // 书行不写入。随既有整行写一次落库（单写，无写放大）。
        // [2026-12-27 分组受保护列收敛] 此处 book.group 已是库内既有值
        // （merge_protected_columns protect_group=true），并入规则掩码后
        // 落库 = 库内值 | 规则掩码。
        let mask = legado_db::compute_book_group_mask(
            db.connection(),
            book.custom_tag.as_deref().unwrap_or(""),
            book.kind.as_deref().unwrap_or(""),
        )?;
        book.group |= mask;
        repo.update(&book)
    })
}

/// 单列更新书籍分组掩码（契约 §2.2 `setBookGroup` 的专用写入口）
///
/// [2026-12-27 分组受保护列收敛] `update_book` 整书回写不再写 `group` 列
/// （用户手动分组不得被陈旧 Dart 快照回退），分组变更一律走本接口：
/// 仅 `UPDATE books SET "group" = ?`（复用 [`BookRepository::update_group`]，
/// 口径同批3 标签归组回写），不整书回写（进度/readConfig 未建模键等原样保留）。
///
/// 替换语义：直接写入传入掩码（对齐参考版 `upGroup` 与书架管理页
/// 「移动到分组」），**不并**标签分组规则位——规则位由下一次
/// `update_book`/`refresh_toc` 保存时补回（§2.58）。
///
/// 书籍不存在报错（fail-closed，UI 可提示而不是假装成功；收敛前 Dart 侧
/// 「书不在库则静默返回」的行为取消）。
pub fn set_book_group(book_url: &str, group: i64) -> LegadoResult<()> {
    with_database(|db| {
        let repo = BookRepository::new(db.connection());
        if repo.find_by_url(book_url)?.is_none() {
            return Err(legado_core::LegadoError::Internal(format!(
                "书籍不存在: {book_url}"
            )));
        }
        repo.update_group(book_url, group)?;
        Ok(())
    })
}

/// 单键更新书籍 `readConfig` JSON 中的指定键（契约 §2.2 `updateReadConfigField`）
///
/// [批32] 背景：`update_book` 是整书快照写，Dart `ReadConfig` 未建模的键
/// （`useGlobalAudioSkip` / `tocExpanded` / `manualReplaceRuleIds` 等）在
/// 「Dart → Rust 类型化模型 → 全行回写」往返中被丢弃——目录页每切一次
/// 「反转」就会把这些键清空。本方法在 DB 侧只合并目标键，其余键（含未建模
/// 键）原样保留，且不触碰其他列与进度列。
///
/// `value_json` 是**值本身**的 JSON 编码串（bool/string/number/对象/数组），
/// 直接经 `serde_json::Value` 合并进现有 readConfig 对象；`key` 为空白、
/// JSON 非法、书籍不存在一律报错（fail-closed，不静默成功）。
pub fn update_read_config_field(book_url: &str, key: &str, value_json: &str) -> LegadoResult<()> {
    let key = key.trim();
    if key.is_empty() {
        return Err(legado_core::LegadoError::Ffi(
            "readConfig 键名不能为空".to_string(),
        ));
    }
    let value: serde_json::Value = serde_json::from_str(value_json)
        .map_err(|e| legado_core::LegadoError::Ffi(format!("readConfig 值 JSON 解析失败: {e}")))?;
    with_database(|db| {
        let repo = BookRepository::new(db.connection());
        if repo.find_by_url(book_url)?.is_none() {
            return Err(legado_core::LegadoError::Internal(format!(
                "书籍不存在: {book_url}"
            )));
        }
        repo.update_read_config_field(book_url, key, &value)
    })
}

/// 按 bookUrl 删除书籍
///
/// [步骤 5 第二轮 | 2026-12-27] 同事务连带清理 `book_memos`（契约 §2.2；
/// 该表无级联外键，对齐原版 `BookDao.delete`）。highlights/bookmarks/
/// book_marks/阅读记录/角色卡/段评按两基准保留，不清理（见
/// [`legado_db::delete_book_with_memos`] 文档）。本入口不删除任何源文件
/// （单本删除无「删除源文件」语义，删源文件走 [`delete_books`]）。
pub fn delete_book(book_url: &str) -> LegadoResult<()> {
    with_database(|db| legado_db::delete_book_with_memos(db.connection(), book_url))
}

/// 可删除的本地书籍/媒体文件扩展名白名单（批35，路径安全 fail-safe）
///
/// 删除原文件是破坏性操作，而 `books.bookUrl` 来自 DB（可能被损坏的导入/
/// 手改数据污染）。只允许删除**明确属于书籍或本地媒体**的扩展名；其他路径
/// 一律跳过并提示，绝不把任意路径交给 `remove_file`。
const DELETABLE_LOCAL_FILE_EXTS: &[&str] = &[
    // 电子书
    "txt", "text", "epub", "mobi", "azw", "azw3", "pdf", "umd", "cbz",
    "zip", // 本地音频/视频书
    "mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "mp4", "mkv", "webm", "avi", "mov", "3gp",
    "flv", "ts",
];

/// 是否为本地/WebDAV 存储书（批35，删除原文件的准入判断）
///
/// 对齐 Dart `BookType.isLocalBook` 的双分支：`type == 0` 按 origin
/// （`loc_book` / `webDav::` / 存量 `dav:`）判定；否则看 local 位
/// （Rust 域 0x1000 与原版 Kotlin 0x100 双标准）。
fn is_local_storage_book(book: &Book) -> bool {
    let origin = book.origin.trim();
    if book.book_type == 0 {
        return origin == book_type::LOCAL_TAG || book_type::is_web_dav_origin(origin);
    }
    book_type::is_local_type(book.book_type)
        || origin == book_type::LOCAL_TAG
        || book_type::is_web_dav_origin(origin)
}

/// 删除本地源文件的信任边界根（[批35b P2-1]）
///
/// `bookUrl` 来自 DB（可能被损坏的导入/手改数据污染），绝对路径与相对
/// 标识都不能无条件交给 `remove_file`。合法来源只有两处：
/// - 应用 `Documents` 根（= DB 文件父目录）：本地书导入副本 `Documents/books/`
///   与压缩包导入 `<Documents>/archive_import/` 都在其下；
/// - 应用 `Cache`/`tmp` 根：WebDAV 远程书导入的临时落盘（Dart
///   `Directory.systemTemp/legado_remote_books/<hash>/<file>`）；Rust 侧
///   `std::env::temp_dir()` 与 Dart 的 `Directory.systemTemp` 同源。
///
/// [步骤 5 第二轮 | 2026-12-27] 宿主经 FFI `set_import_copy_dir` 注入
/// 「导入副本」目录（契约 §2.2 `setImportCopyDir`）后，该目录也计入信任根
/// （「用阅读打开」VIEW Intent 持久副本 `<filesDir>/external_import/`，
/// 见 [`set_import_copy_dir`]）；未注入时根集合与历史完全一致。
///
/// DB 未初始化（无法确定 Documents 根）时只保留 Cache 根；两者都取不到时
/// 返回空表，调用方一律拒绝删除（fail-closed）。
fn trusted_file_roots() -> Vec<PathBuf> {
    let mut roots: Vec<PathBuf> = Vec::new();
    if let Some(docs) = documents_root() {
        roots.push(docs);
    }
    roots.push(std::env::temp_dir());
    if let Some(dir) = import_copy_dir() {
        roots.push(dir);
    }
    roots.sort();
    roots.dedup();
    roots
}

/// 根路径规范化：根可能尚不存在（相对比较）或不含连接，`canonicalize`
/// 失败时退回原样（仅用于前缀比较，不参与删除）
fn canonical_root(root: &Path) -> PathBuf {
    std::fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf())
}

/// [步骤 5 第二轮 | 2026-12-27] 宿主注入的「导入副本」目录
/// （契约 §2.2 `setImportCopyDir`，FFI `set_import_copy_dir`，与
/// `set_image_cache_dir` 同型的 void 进程注入，§1.6.1）
static IMPORT_COPY_DIR: OnceLock<Mutex<Option<PathBuf>>> = OnceLock::new();

/// 注入导入副本目录（void 进程注入，无返回值可上抛）
///
/// 「用阅读打开」（VIEW Intent）的书籍后缀持久副本落 Android
/// `<filesDir>/external_import/`（`MainActivity.kt::handleCopyContentUri`；
/// Dart `getApplicationSupportDirectory()` 与原生 `filesDir` 同源，
/// `rust_api.dart::_initImportCopyDir` 启动注入）。注入后 [`trusted_file_roots`]
/// 计入该目录，删除源文件时其中的副本可删；**未注入时行为与历史完全一致**
/// （该目录在信任根外，删除被拒绝并提示）。与缓存目录注入不同，本注入
/// **无缺省回落**——回落会把整个 filesDir 之外的任意目录误纳入信任根。
pub fn set_import_copy_dir(path: &str) {
    if let Ok(mut guard) = IMPORT_COPY_DIR.get_or_init(|| Mutex::new(None)).lock() {
        *guard = Some(PathBuf::from(path));
    }
}

/// 读取宿主已注入的导入副本目录（未注入返回 `None`）
fn import_copy_dir() -> Option<PathBuf> {
    IMPORT_COPY_DIR
        .get_or_init(|| Mutex::new(None))
        .lock()
        .ok()
        .and_then(|guard| guard.clone())
}

/// 注入槽测试锁（`cfg(test)`）：进程级全局状态，涉及注入/清空的测试
/// 须共享同一把锁串行（对齐 image_cache_api `INJECTED_DIR_TEST_LOCK` 先例）
#[cfg(test)]
pub(crate) static IMPORT_COPY_DIR_TEST_LOCK: Mutex<()> = Mutex::new(());

/// 清空注入槽（`cfg(test)`：跨模块测试收尾复位进程级状态）
#[cfg(test)]
pub(crate) fn clear_import_copy_dir_for_test() {
    if let Ok(mut guard) = IMPORT_COPY_DIR.get_or_init(|| Mutex::new(None)).lock() {
        *guard = None;
    }
}

/// 校验一个待删除的本地文件路径，返回可交给 `remove_file` 的规范路径
///
/// 校验顺序（任一失败即拒绝，调用方把原因拼进中文提示）：
/// 1. 空值 / 含 `://`（Web URL）→ 拒绝；
/// 2. **相对可迁移标识**：拒绝 `..` 组件（`books/../outside.txt` 可借
///    路径归一逃出 Documents，仅靠 canonical 后的根检查拦不住）→ 以
///    Documents 根拼接后进入第 3 步；
/// 3. `symlink_metadata`：不存在 → 提示；**符号链接 → 拒绝**（canonical
///    会跟随链接，删的是链接目标）；
/// 4. `canonicalize` 后必须在 [`trusted_file_roots`] 任一规范根内
///    （拦住「祖先目录是符号链接」「绝对路径指向任意目录」两类越界）；
/// 5. 必须是普通文件（目录/FIFO/设备文件一律拒绝）；
/// 6. 扩展名必须在 [`DELETABLE_LOCAL_FILE_EXTS`] 白名单。
fn validate_local_file_path(raw: &str, roots: &[PathBuf]) -> Result<PathBuf, String> {
    if raw.is_empty() || raw.contains("://") {
        return Err("原文件地址不是本地路径，已跳过文件删除".to_string());
    }
    let raw_path = Path::new(raw);
    let resolved = if raw_path.is_absolute() {
        raw_path.to_path_buf()
    } else {
        if raw_path
            .components()
            .any(|c| matches!(c, Component::ParentDir))
        {
            return Err("原文件地址包含上级目录（..），已跳过文件删除".to_string());
        }
        PathBuf::from(resolve_local_book_path(raw))
    };
    match std::fs::symlink_metadata(&resolved) {
        Ok(meta) if meta.file_type().is_symlink() => {
            return Err("原文件是符号链接，已跳过文件删除".to_string());
        }
        Ok(_) => {}
        Err(e) => return Err(format!("原文件不存在或不可访问（{e}），已跳过文件删除")),
    }
    let canonical = std::fs::canonicalize(&resolved)
        .map_err(|e| format!("原文件不存在或不可访问（{e}），已跳过文件删除"))?;
    if !roots
        .iter()
        .any(|root| canonical.starts_with(canonical_root(root)))
    {
        return Err("原文件不在应用 Documents/Cache 目录内，已跳过文件删除".to_string());
    }
    if !canonical.is_file() {
        return Err("原文件不是普通文件，已跳过文件删除".to_string());
    }
    let ext = canonical
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase())
        .unwrap_or_default();
    if !DELETABLE_LOCAL_FILE_EXTS.contains(&ext.as_str()) {
        return Err(format!(
            "文件类型 .{} 不在可删除白名单，已跳过文件删除",
            if ext.is_empty() {
                "(无)"
            } else {
                ext.as_str()
            }
        ));
    }
    Ok(canonical)
}

/// 删除本地/WebDAV 书的原文件（批35，[批35b P2-1] 信任边界收敛）
///
/// - 非本地书：直接返回 `Ok(None)`（非本地书不删任何文件）；
/// - 本地书：经 [`validate_local_file_path`] 做「相对标识 `..` 拒绝、
///   Documents/Cache/注入导入副本根内、非符号链接、普通文件、扩展名白名单」
///   全套校验；删除成功后返回被删文件的规范路径（调用方据此做
///   [步骤 5 第二轮] 编码转换原解压文件清理），未删文件返回 `Ok(None)`；
/// - 失败语义：返回中文提示字符串，**调用方继续删除书籍记录**（对齐任务
///   「失败不阻断删除记录并提示」，也贴近参考版 `runCatching` 不中断删除）。
fn delete_local_book_file(book: &Book, roots: &[PathBuf]) -> Result<Option<PathBuf>, String> {
    if !is_local_storage_book(book) {
        return Ok(None);
    }
    let raw = book.book_url.trim();
    let canonical = validate_local_file_path(raw, roots)
        .map_err(|reason| format!("《{}》{reason}", book.name))?;
    std::fs::remove_file(&canonical)
        .map_err(|e| format!("《{}》原文件删除失败：{e}", book.name))?;
    Ok(Some(canonical))
}

/// [步骤 5 第二轮 | 2026-12-27] 编码转换导入的原解压文件清理（契约 §2.2
/// `deleteBooks` 注记）
///
/// 压缩包导入选编码转换时，转换产物落 `<Documents>/archive_import/converted/<名>`
/// （与解压产物**同名**，`legado-book/src/encoding.rs` 输出到 `converted/`
/// 子目录、保持原名），bookUrl 指向转换产物；原解压文件
/// `<Documents>/archive_import/<名>` 无任何记录指向 → 永久孤儿。本函数在
/// 本书源文件删除成功后被调用：路径形如 `<根>/archive_import/converted/<名>`
/// 时计算同名原文件并一并删除——**先查库确认没有任何书籍记录指向该原文件**
/// （防止用户同时把原解压文件当另一本书导入时误删）。
///
/// 失败语义（调用方收入 `warnings`，不阻断记录删除）：
/// - 原文件不存在：静默跳过（无孤儿可清，不算失败）；
/// - 占用查询失败 / 安全校验拒绝 / 删除 IO 失败：返回中文提示。
fn cleanup_converted_import_original(
    book: &Book,
    canonical: &Path,
    roots: &[PathBuf],
) -> Option<String> {
    // 路径形态判定：<...>/archive_import/converted/<名>（不符即非转换导入，跳过）
    let file_name = canonical.file_name()?;
    let converted_dir = canonical.parent()?;
    if converted_dir.file_name().and_then(|n| n.to_str()) != Some("converted") {
        return None;
    }
    let archive_dir = converted_dir.parent()?;
    if archive_dir.file_name().and_then(|n| n.to_str()) != Some("archive_import") {
        return None;
    }
    let original = archive_dir.join(file_name);
    // 原文件不存在：无孤儿可清，静默跳过
    if std::fs::symlink_metadata(&original).is_err() {
        return None;
    }
    // 占用检查：库中任何书籍记录指向该原文件 → 保留（不删）
    match original_is_referenced(&original) {
        Ok(true) => return None,
        Ok(false) => {}
        Err(e) => {
            return Some(format!(
                "《{}》编码转换原解压文件占用查询失败（{e}），已跳过同名原文件删除",
                book.name
            ))
        }
    }
    // 与主文件同一套安全校验（信任根/普通文件/非符号链接/扩展名白名单）
    let canonical_original = match validate_local_file_path(&original.to_string_lossy(), roots) {
        Ok(path) => path,
        Err(reason) => return Some(format!("《{}》编码转换原解压文件{reason}", book.name)),
    };
    if let Err(e) = std::fs::remove_file(&canonical_original) {
        return Some(format!("《{}》编码转换原解压文件删除失败：{e}", book.name));
    }
    None
}

/// 占用检查：库中是否有任何书籍记录的 bookUrl 指向该原文件
///
/// 相对可迁移标识经 [`resolve_local_book_path`] 同语义解析后再规范化比较
/// （导入路径可能存的是相对标识而非绝对路径）。
fn original_is_referenced(original: &Path) -> LegadoResult<bool> {
    let canonical = std::fs::canonicalize(original)?;
    with_database(|db| {
        let books = BookRepository::new(db.connection()).find_all()?;
        Ok(books.into_iter().any(|b| {
            let raw = b.book_url.trim();
            if raw.is_empty() || raw.contains("://") {
                return false;
            }
            let resolved = if Path::new(raw).is_absolute() {
                PathBuf::from(raw)
            } else {
                PathBuf::from(resolve_local_book_path(raw))
            };
            std::fs::canonicalize(&resolved)
                .map(|c| c == canonical)
                .unwrap_or(false)
        }))
    })
}

/// 批量删除的计数结果（[批35b P3-5]，供 UI 使用实际删除数而非选中数）
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DeleteBooksOutcome {
    /// 实际删除的书籍记录数（删除前在库中存在）
    pub deleted: usize,
    /// 请求删除但库中已不存在的数量（并发删除/重复请求）
    pub missing: usize,
    /// 文件删除失败提示（中文逐条；成功为空）
    pub warnings: Vec<String>,
}

/// 批量删除书架书籍，可选同时删除本地/WebDAV 原文件（批35，[批35b P3-2]）
///
/// 对齐参考版 `DeleteBooksUseCase.execute(bookUrls, deleteOriginal)`：
/// 分三阶段，文件 IO 不持有 DB 连接（[批35b P3-2] 审查：此前在
/// `with_database` 闭包内逐本查库 + 删文件，慢磁盘 IO 长期占用池连接）：
/// 1. **短连接查库**：逐本 `find_by_url` 收集待删记录，闭包立即归还连接；
/// 2. **文件删除**：仅本地/WebDAV 书，失败只收集中文提示、**不阻断**记录删除；
///    [步骤 5 第二轮] 编码转换导入的转换产物删除成功后，连带清理
///    `archive_import/` 下同名原解压文件（先查库确认无其它书籍记录指向）；
/// 3. **单事务删记录**：`in_transaction` 内逐本 [`legado_db::delete_book_with_memos`]
///    （删书行 + book_memos，章节经外键级联清理），任一条失败整体回滚，
///    不出现「删一半」的部分成功态。
///
/// 返回 [`DeleteBooksOutcome`]：实际删除数、已不在库中的数量与文件删除提示。
pub fn delete_books(
    book_urls: &[String],
    delete_original: bool,
) -> LegadoResult<DeleteBooksOutcome> {
    let urls: Vec<String> = book_urls
        .iter()
        .map(|u| u.trim().to_string())
        .filter(|u| !u.is_empty())
        .collect();
    let mut outcome = DeleteBooksOutcome::default();
    if urls.is_empty() {
        return Ok(outcome);
    }
    let roots = trusted_file_roots();

    // 阶段1：短连接查库（不在此闭包内做任何文件 IO）
    let targets = with_database(|db| {
        let repo = BookRepository::new(db.connection());
        let mut targets = Vec::with_capacity(urls.len());
        for url in &urls {
            targets.push((url.clone(), repo.find_by_url(url)?));
        }
        Ok(targets)
    })?;

    // 阶段2：文件 IO（DB 连接已归还连接池）
    let mut existing_urls = Vec::with_capacity(targets.len());
    for (url, book) in targets {
        let Some(book) = book else {
            // 书籍不存在（可能已被并发删除）不阻断其余删除
            outcome.missing += 1;
            continue;
        };
        if delete_original {
            match delete_local_book_file(&book, &roots) {
                Err(message) => outcome.warnings.push(message),
                // [步骤 5 第二轮 | 2026-12-27] 编码转换导入：转换产物删除
                // 成功后连带清理 archive_import/ 下同名原解压文件（占用检查
                // + 同一套安全校验；失败只收集中文提示，不阻断记录删除）
                Ok(Some(canonical)) => {
                    if let Some(message) =
                        cleanup_converted_import_original(&book, &canonical, &roots)
                    {
                        outcome.warnings.push(message);
                    }
                }
                Ok(None) => {}
            }
        }
        existing_urls.push(url);
    }

    // 阶段3：单事务删记录（失败整体回滚，避免部分删除）
    let deleted = with_database(|db| {
        legado_db::connection::in_transaction(db.connection(), "批量删除书籍", |conn| {
            for url in &existing_urls {
                // [步骤 5 第二轮 | 2026-12-27] 删书行 + book_memos 同事务
                // （无级联外键；in_transaction 复用本外层事务，任一条失败
                // 整体回滚；对齐原版 BookDao.delete）
                legado_db::delete_book_with_memos(conn, url)?;
            }
            Ok(existing_urls.len())
        })
    })?;
    outcome.deleted = deleted;
    Ok(outcome)
}

/// 书籍级阅读记录开关（批35）
///
/// 对齐参考版 `BookInfoViewModel.toggleReadRecordDisabled`：单列 UPDATE
/// （不整书回写，防陈旧快照覆盖进度），成功返回更新后的整书；书籍不存在
/// 报错（fail-closed，UI 可提示而不是假装成功）。
pub fn set_read_record_disabled(book_url: &str, disabled: bool) -> LegadoResult<Book> {
    with_database(|db| {
        let repo = BookRepository::new(db.connection());
        repo.set_read_record_disabled(book_url, disabled)?
            .ok_or_else(|| LegadoError::Internal(format!("书籍不存在: {book_url}")))
    })
}

/// 书籍编码设置（批37b P1-1，单列写 + 本地 TXT 目录失效）
///
/// 对齐参考版 `ReadBook.setCharset`：写 `Book.charset` 后，本地 TXT 还须
/// 清空章节表，让目录按新编码重新解析——目录的 `start/end` 是**解码后
/// 文本**的字节偏移，跨编码不可复用，否则正文切片会错位。
///
/// - 编码名先经 `encoding_rs` 校验并归一化（如 `GB2312` → `GBK`），不支持
///   的编码直接报错（fail-closed，UI 不得提示成功）；
/// - 单列 UPDATE 只改 `books.charset`，不整书回写（防陈旧快照清空
///   `readConfig` 未建模键/覆盖进度）；
/// - 非 TXT 本地书（EPUB/PDF/MOBI/UMD/CBZ）只写编码列，不动目录。
pub fn set_book_charset(book_url: &str, charset: &str) -> LegadoResult<Book> {
    let normalized = legado_book::txt::normalize_charset(charset)?;
    with_database(|db| {
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        let book = repo
            .find_by_url(book_url)?
            .ok_or_else(|| LegadoError::Internal(format!("书籍不存在: {book_url}")))?;
        let reset_local_txt_toc = is_local_storage_book(&book) && is_txt_path(book_url);

        let tx = conn
            .unchecked_transaction()
            .map_err(|e| LegadoError::Database(format!("开启编码更新事务失败: {e}")))?;
        repo.set_charset(book_url, &normalized)?
            .ok_or_else(|| LegadoError::Internal(format!("书籍不存在: {book_url}")))?;
        if reset_local_txt_toc {
            // delete_by_book_url 在事务外为 no-op（B-7），此处已显式开启事务
            BookChapterRepository::new(conn).delete_by_book_url(book_url)?;
            repo.update_toc_derived_fields(book_url, 0, None, None)?;
        }
        tx.commit()
            .map_err(|e| LegadoError::Database(format!("提交编码更新事务失败: {e}")))?;

        repo.find_by_url(book_url)?
            .ok_or_else(|| LegadoError::Internal(format!("书籍不存在: {book_url}")))
    })
}

/// 路径是否 TXT（编码覆盖 / TXT 目录规则仅对 TXT 生效）
pub(crate) fn is_txt_path(book_url: &str) -> bool {
    let lower = book_url.to_lowercase();
    lower.ends_with(".txt") || lower.ends_with(".text")
}

/// 是否为「本地/WebDAV 存储的 TXT 书」（[批43b P3-4] 单一口径）
///
/// `set_book_toc_rule` 的准入、`get_chapters` 对 `books.tocUrl` 的消费、
/// 以及整书快照的 `tocUrl` 防回写都走本函数，避免「存储判定 / 扩展名判定」
/// 各写一套导致 UI 可点但 Rust 拒绝（或反之）。Dart 侧
/// `utils/txt_toc_rule.dart::isLocalTxtBook` 与此同构。
pub(crate) fn is_local_txt_book(book: &Book) -> bool {
    is_local_storage_book(book) && is_txt_path(&book.book_url)
}

/// 原版 `TxtTocRule` 入参（`setBookTocRule` 的 `ruleJson`）
///
/// 只取解析所需两列：`name`/`example` 仅用于规则库展示，`replacement`
/// 原样写入 `books.tocUrl`（与原版格式一致，供备份往返），Rust 解析阶段
/// 不执行 JS 替换（见 `legado_book::txt` 模块注释）。
#[derive(Debug, serde::Deserialize)]
struct TxtTocRuleInput {
    #[serde(default)]
    rule: String,
    #[serde(default)]
    replacement: String,
}

/// 构造写入 `books.tocUrl` 的规则串（原版 `rule + spaceChars + replacement`）
///
/// - `None`/空白 → 空串（恢复默认规则，下一次解析走内置默认）；
/// - `rule_json` 以 `{` 开头按 JSON 对象解析（`rule` 必填、`replacement` 可选）；
/// - 其它情况整串视为正则（兼容 UI 直接传规则串/手工调试）；
/// - 正则先按 `(?m)` 语义试编译（`fancy-regex`，对齐原版 lookbehind 支持），
///   非法/超长/嵌套过深 → fail-closed 报错，不落库「看似成功」的坏规则。
fn build_toc_rule_storage(rule_json: Option<&str>) -> LegadoResult<String> {
    let Some(raw) = rule_json.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(String::new());
    };
    let (rule, replacement) = if raw.starts_with('{') {
        let input: TxtTocRuleInput = serde_json::from_str(raw)
            .map_err(|e| LegadoError::BookParse(format!("目录规则 JSON 非法: {e}")))?;
        (input.rule, input.replacement)
    } else {
        (raw.to_string(), String::new())
    };
    let rule = rule.trim();
    if rule.is_empty() {
        return Err(LegadoError::BookParse("目录规则不能为空".to_string()));
    }
    let pattern = format!("(?m){rule}");
    if legado_core::regex_safe::compile_fancy_regex_safe(&pattern).is_none() {
        return Err(LegadoError::BookParse(
            "目录规则正则无效（非法、超长或嵌套过深）".to_string(),
        ));
    }
    Ok(format!(
        "{rule}{}{replacement}",
        legado_book::txt::TOC_RULE_SEPARATOR
    ))
}

/// 本地 TXT 目录规则设置（批43，单列写 + 清本地目录缓存）
///
/// 对齐参考版 `MenuTocRegex` / 原版 `TocActivity.onTocRegexDialogResult`：
/// 选中规则后写 `book.tocUrl` 并清空本地章节，下一次打开目录按新规则重解析。
///
/// - `rule_json` 语义见 [`build_toc_rule_storage`]；`None`/空白 = 恢复默认；
/// - **单列 UPDATE** 只写 `books.tocUrl`（不整书回写，`readConfig` 未建模键
///   与阅读进度原样保留）；
/// - 仅本地 TXT 可调用，其它格式 fail-closed（UI 对非 TXT 隐藏入口）；
/// - 同事务清空 `chapters` 表该书行并重置目录派生字段，保证下次重新解析。
pub fn set_book_toc_rule(book_url: &str, rule_json: Option<&str>) -> LegadoResult<Book> {
    let stored = build_toc_rule_storage(rule_json)?;
    with_database(|db| {
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        let book = repo
            .find_by_url(book_url)?
            .ok_or_else(|| LegadoError::Internal(format!("书籍不存在: {book_url}")))?;
        // [批43b P3-4] 与整书防回写 / 解析消费共用同一判定
        if !is_local_txt_book(&book) {
            return Err(LegadoError::BookParse(
                "TXT 目录规则仅适用于本地 TXT 书籍".to_string(),
            ));
        }

        let tx = conn
            .unchecked_transaction()
            .map_err(|e| LegadoError::Database(format!("开启目录规则更新事务失败: {e}")))?;
        repo.update_toc_url(book_url, &stored)?;
        // delete_by_book_url 在事务外为 no-op（B-7），此处已显式开启事务
        BookChapterRepository::new(conn).delete_by_book_url(book_url)?;
        repo.update_toc_derived_fields(book_url, 0, None, None)?;
        tx.commit()
            .map_err(|e| LegadoError::Database(format!("提交目录规则更新事务失败: {e}")))?;

        repo.find_by_url(book_url)?
            .ok_or_else(|| LegadoError::Internal(format!("书籍不存在: {book_url}")))
    })
}

/// 按 bookUrl 获取单本书籍详情
pub fn get_book(book_url: &str) -> LegadoResult<Option<Book>> {
    with_database(|db| {
        let repo = BookRepository::new(db.connection());
        repo.find_by_url(book_url)
    })
}

/// 批量导入书籍（JSON 数组）
///
/// `json_array` 中每个元素为一本书的 JSON 对象，返回成功导入的数量。
pub fn import_books(json_array: &str) -> LegadoResult<i32> {
    with_database(|db| {
        let count = RoomImporter::import_books(db.connection(), json_array)?;
        Ok(count as i32)
    })
}

/// 更新阅读进度
///
/// [B-8] 换源/刷新目录的写事务持锁期间，进度写入会等满 busy_timeout(5s)
/// 后以 `database is locked` 失败，Dart 侧 `_saveProgress` 用 `catch (_) {}`
/// 吞掉 → 进度静默丢失。Rust 侧加短重试：锁类错误（消息含 locked/busy）
/// 最多 3 次尝试、200/400ms 退避；非锁错误（书籍不存在等）立即返回。
/// FFI 同步函数运行在工作线程，`std::thread::sleep` 不阻塞 Dart 主 isolate。
///
/// [B-9] chapter_index 越界时按既有目录范围收敛（目录为空只保证非负）；
/// 章节查不到时不保留旧标题（写 NULL）。
pub fn update_reading_progress(
    book_url: &str,
    chapter_index: i32,
    chapter_pos: i32,
) -> LegadoResult<()> {
    const MAX_ATTEMPTS: u32 = 3;
    let mut attempt: u32 = 0;
    loop {
        attempt += 1;
        match write_reading_progress_once(book_url, chapter_index, chapter_pos) {
            Ok(()) => return Ok(()),
            Err(e) => {
                let msg = e.to_string().to_lowercase();
                let lock_error = msg.contains("locked") || msg.contains("busy");
                if !lock_error || attempt >= MAX_ATTEMPTS {
                    return Err(e);
                }
                // [B-8] 退避 200ms / 400ms：等换源事务的写锁释放
                std::thread::sleep(std::time::Duration::from_millis(200 * attempt as u64));
            }
        }
    }
}

/// 进度写入单次执行（一次 DB 访问 + 单条字段级 UPDATE）
fn write_reading_progress_once(
    book_url: &str,
    chapter_index: i32,
    chapter_pos: i32,
) -> LegadoResult<()> {
    with_database(|db| {
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        // 书籍必须存在：进度不写入不存在的书（对齐原实现「书籍不存在」错误）
        if repo.find_by_url(book_url)?.is_none() {
            return Err(legado_core::LegadoError::Database("书籍不存在".into()));
        }
        // [B-9] 越界保护：按既有目录收敛（目录为空时不收敛，仅保证非负）
        let chapter_repo = legado_db::BookChapterRepository::new(conn);
        let count = chapter_repo.count_by_book_url(book_url)?;
        let (clamped_index, chapter_title) = if count > 0 {
            let upper = (count - 1).min(i32::MAX as i64) as i32;
            let idx = chapter_index.clamp(0, upper);
            let title = chapter_repo
                .find_by_book_url_and_index(book_url, idx)?
                .map(|ch| ch.title);
            (idx, title)
        } else {
            (chapter_index.max(0), None)
        };
        let chapter_time = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        // [B-3] 进度只走字段级 update_progress，不整行写（其他列不受影响）
        repo.update_progress(
            book_url,
            clamped_index,
            chapter_pos,
            chapter_title.as_deref(),
            chapter_time,
        )
    })
}

/// 批量持久化书架排序（JSON 数组：`[{"bookUrl":"...", "order":1}, ...]`）
///
/// 对齐原版 `BookAdapter.swap` 结束后 `updateBook(*getItems())` 的 order 写回语义。
pub fn reorder_books(orders_json: &str) -> LegadoResult<()> {
    #[derive(serde::Deserialize)]
    struct BookOrderItem {
        #[serde(rename = "bookUrl")]
        book_url: String,
        order: i32,
    }
    let items: Vec<BookOrderItem> = serde_json::from_str(orders_json)
        .map_err(|e| legado_core::LegadoError::Ffi(format!("排序 JSON 解析失败: {e}")))?;
    let orders: Vec<(String, i32)> = items.into_iter().map(|i| (i.book_url, i.order)).collect();
    with_database(|db| {
        let repo = BookRepository::new(db.connection());
        repo.update_orders(&orders)
    })
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use crate::db_state::with_database;
    use legado_core::models::{book_type, Book, BookChapter, ReadConfig};
    use legado_core::LegadoError;
    use legado_db::repository::Repository;
    use legado_db::BookRepository;

    /// [漫画设置作用域 2026-10-01] `update_book`（Dart `updateBook` 的 FFI 入口）
    /// 全行回写必须保留 readConfig 书级字段 `mangaScrollMode` /
    /// `webtoonSidePaddingDp`（此前 Rust 类型化 ReadConfig 不含该键，会被
    /// serde 静默丢弃），且进度列按既有语义不被陈旧快照回滚。
    #[test]
    fn test_update_book_preserves_manga_scope_read_config() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://manga-scope-ffi.example.com/book/1";

        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            repo.insert(&Book {
                book_url: book_url.to_string(),
                name: "书名".to_string(),
                author: "作者".to_string(),
                read_config: Some(ReadConfig {
                    reverse_toc: true,
                    daily_chapters: 7,
                    manga_scroll_mode: Some(2),
                    webtoon_side_padding_dp: Some(20),
                    ..ReadConfig::default()
                }),
                ..Book::default()
            })?;
            repo.update_progress(book_url, 5, 9, Some("第五章"), 1_700_000_000_000)?;
            Ok(())
        })
        .expect("初始数据写入失败");

        // Dart 侧 updateBook 载荷形态：书级字段更新 + 故意携带陈旧进度快照
        let book_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "改名",
            "author": "作者",
            "type": 0,
            "durChapterIndex": 0,
            "durChapterPos": 0,
            "readConfig": {
                "reverseToc": true,
                "dailyChapters": 7,
                "mangaScrollMode": 3,
                "webtoonSidePaddingDp": 45
            }
        })
        .to_string();
        super::update_book(&book_json).expect("update_book 应成功");

        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let saved = repo.find_by_url(book_url)?.expect("书籍记录应仍存在");
            assert_eq!(saved.name, "改名");
            let rc = saved.read_config.expect("readConfig 应保留");
            assert_eq!(rc.manga_scroll_mode, Some(3), "书级翻页模式不得被静默丢弃");
            assert_eq!(
                rc.webtoon_side_padding_dp,
                Some(45),
                "书级侧边留白不得被静默丢弃"
            );
            assert!(rc.reverse_toc);
            assert_eq!(rc.daily_chapters, 7);
            // 进度列不回滚（唯一常规写入口仍是 update_progress）
            assert_eq!(saved.dur_chapter_index, 5);
            assert_eq!(saved.dur_chapter_pos, 9);
            assert_eq!(saved.dur_chapter_title.as_deref(), Some("第五章"));
            Ok(())
        })
        .expect("DB 终态断言失败");

        // 收尾清理（共享测试库不留固定行）
        with_database(|db| {
            let _ = BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }

    /// [批18c 设备复验] 远程书库导入：本地书 `loc_book` → `webDav::` origin
    /// 必须生效（旧实现被 B-2 防回退合并打回 `loc_book`，设备上导入后
    /// `books.origin` 仍是 `loc_book`，远程页无法显示「已在书架」）。
    #[test]
    fn test_update_book_allows_local_to_webdav_origin() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch18c-remote-import.example.com/tmp/txt-sample.txt";
        let webdav_origin = "webDav::http://192.168.100.52:18081/dav/books/txt-sample.txt,{\"serverID\":1793070940707}";

        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&Book {
                book_url: book_url.to_string(),
                name: "txt-sample".to_string(),
                origin: "loc_book".to_string(),
                origin_name: "txt-sample.txt".to_string(),
                ..Book::default()
            })
        })
        .expect("本地书入库失败");

        let book_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "txt-sample",
            "origin": webdav_origin,
            "originName": "txt-sample.txt",
            "type": 0
        })
        .to_string();
        super::update_book(&book_json).expect("update_book 应成功");

        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍记录应仍存在");
            assert_eq!(
                saved.origin, webdav_origin,
                "远程书库导入必须能把 loc_book 改写为 webDav:: origin"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");

        with_database(|db| {
            let _ = BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }

    /// B-2 回归：在线书源（http）的 origin 仍按「库内既有值优先」，
    /// 陈旧快照不得撤销换源结果（批18c 放宽仅限本地/WebDAV 存储 origin）。
    #[test]
    fn test_update_book_keeps_online_origin_against_stale_snapshot() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch18c-stale-snapshot.example.com/book/1";
        let new_origin = "https://batch18c-new-source.example.com";
        let old_origin = "https://batch18c-old-source.example.com";

        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&Book {
                book_url: book_url.to_string(),
                name: "书名".to_string(),
                origin: new_origin.to_string(),
                ..Book::default()
            })
        })
        .expect("换源后状态入库失败");

        let stale_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "书名",
            "origin": old_origin,
            "type": 0
        })
        .to_string();
        super::update_book(&stale_json).expect("update_book 应成功");

        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍记录应仍存在");
            assert_eq!(
                saved.origin, new_origin,
                "在线书源换源结果不得被陈旧快照撤销"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");

        with_database(|db| {
            let _ = BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }

    /// [批18d P3] 存储 origin 的合并分支：库内为 `webDav::`、入参也是
    /// `webDav::` 时允许入参覆盖（后写胜）。注意该分支的已知语义：Dart 若持有
    /// 陈旧快照（旧 URL），可能把更新的远程 URL 回退为旧值——这是「存储位置
    /// 变化」场景下为支持 loc_book → webDav 改写而接受的取舍；换源（http）
    /// 仍由 B-2 防回退保护。
    #[test]
    fn test_merge_origin_webdav_to_webdav_later_write_wins() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch18d-webdav-rewrite.example.com/tmp/a.txt";
        let existing_origin = "webDav::http://dav.example.com/books/old.txt";
        let incoming_origin = "webDav::http://dav.example.com/books/new.txt";

        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&Book {
                book_url: book_url.to_string(),
                name: "远程书".to_string(),
                origin: existing_origin.to_string(),
                ..Book::default()
            })
        })
        .expect("既有 webDav 书入库失败");

        let book_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "远程书",
            "origin": incoming_origin,
            "type": 0
        })
        .to_string();
        super::update_book(&book_json).expect("update_book 应成功");

        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍记录应仍存在");
            assert_eq!(
                saved.origin, incoming_origin,
                "webDav→webDav 属存储位置变更，允许入参覆盖（后写胜）"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");

        with_database(|db| {
            let _ = BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }

    /// [批18d P3] 入参为本地 origin、库内为 `webDav::` 时不得回退：
    /// 远程书导入后的陈旧快照（loc_book）不能覆盖已写入的 webDav origin。
    #[test]
    fn test_merge_origin_webdav_kept_against_local_incoming() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch18d-webdav-keep.example.com/tmp/b.txt";
        let existing_origin = "webDav::http://dav.example.com/books/b.txt";

        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&Book {
                book_url: book_url.to_string(),
                name: "远程书".to_string(),
                origin: existing_origin.to_string(),
                ..Book::default()
            })
        })
        .expect("既有 webDav 书入库失败");

        let book_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "远程书",
            "origin": legado_core::models::book_type::LOCAL_TAG,
            "type": 0
        })
        .to_string();
        super::update_book(&book_json).expect("update_book 应成功");

        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍记录应仍存在");
            assert_eq!(
                saved.origin, existing_origin,
                "入参为本地 origin 时不得覆盖库内 webDav origin"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");

        with_database(|db| {
            let _ = BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }

    /// [批18d P3] 库内 origin 为空时用入参补齐（空值不视为有效既有值）。
    #[test]
    fn test_merge_origin_empty_existing_uses_incoming() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch18d-empty-origin.example.com/book/1";
        let incoming_origin = "https://batch18d-source.example.com";

        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&Book {
                book_url: book_url.to_string(),
                name: "空 origin 书".to_string(),
                origin: String::new(),
                ..Book::default()
            })
        })
        .expect("空 origin 书入库失败");

        let book_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "空 origin 书",
            "origin": incoming_origin,
            "type": 0
        })
        .to_string();
        super::update_book(&book_json).expect("update_book 应成功");

        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍记录应仍存在");
            assert_eq!(
                saved.origin, incoming_origin,
                "库内 origin 为空时应采用入参补齐"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");

        with_database(|db| {
            let _ = BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }

    // ─── 批32：readConfig 单键写（契约 §2.2 updateReadConfigField）──────────

    /// 造一本 readConfig 直接写**原始 JSON** 的书（绕过类型化模型，
    /// 可写入 Dart/Rust 均未建模的键）
    fn seed_read_config_raw(book_url: &str, raw_json: Option<&str>) {
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&Book {
                book_url: book_url.to_string(),
                name: "单键写测试书".to_string(),
                origin: "https://batch32.example.com".to_string(),
                ..Book::default()
            })?;
            if let Some(raw) = raw_json {
                db.connection()
                    .execute(
                        "UPDATE books SET readConfig = ?1 WHERE bookUrl = ?2",
                        rusqlite::params![raw, book_url],
                    )
                    .map_err(|e| {
                        legado_core::LegadoError::Database(format!("写原始 readConfig 失败: {e}"))
                    })?;
            }
            Ok(())
        })
        .expect("原始 readConfig 入库失败");
    }

    /// 读回 readConfig 原始 JSON（用于断言未建模键保留）
    fn raw_read_config(book_url: &str) -> serde_json::Value {
        with_database(|db| {
            let raw: Option<String> = db
                .connection()
                .query_row(
                    "SELECT readConfig FROM books WHERE bookUrl = ?1",
                    rusqlite::params![book_url],
                    |row| row.get(0),
                )
                .map_err(|e| {
                    legado_core::LegadoError::Database(format!("查询 readConfig 失败: {e}"))
                })?;
            Ok(
                serde_json::from_str(&raw.unwrap_or_else(|| "{}".to_string()))
                    .expect("readConfig 应为合法 JSON"),
            )
        })
        .expect("读取 readConfig 失败")
    }

    fn cleanup_book(book_url: &str) {
        with_database(|db| {
            let _ = BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }

    /// 单键写只改目标键：Dart `ReadConfig` 未建模的键（`useGlobalAudioSkip` /
    /// `tocExpanded` / `manualReplaceRuleIds`）与其他键原样保留，进度列不受影响。
    ///
    /// 红→绿对照：旧路径 `update_book`（整书快照写）用 Dart 侧 `ReadConfig`
    /// JSON（不含未建模键）回写时，`useGlobalAudioSkip` 被 Rust 类型化默认值
    /// 覆盖为 false、`tocExpanded`/`manualReplaceRuleIds` 被直接丢弃；本用例
    /// 的断言在旧路径下失败（红），单键写后通过（绿）。
    #[test]
    fn test_update_read_config_field_preserves_unmodeled_keys() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch32-single-key.example.com/book/1";
        seed_read_config_raw(
            book_url,
            Some(
                r#"{"reverseToc":false,"reverseTocDisplay":false,"useGlobalAudioSkip":true,"tocExpanded":{"0":true},"manualReplaceRuleIds":[3,5]}"#,
            ),
        );
        with_database(|db| {
            BookRepository::new(db.connection()).update_progress(
                book_url,
                7,
                11,
                Some("第七章"),
                1_700_000_000_000,
            )?;
            Ok(())
        })
        .expect("进度写入失败");

        super::update_read_config_field(book_url, "reverseToc", "true").expect("单键写应成功");

        let cfg = raw_read_config(book_url);
        assert_eq!(cfg["reverseToc"], serde_json::json!(true), "目标键应被更新");
        assert_eq!(
            cfg["reverseTocDisplay"],
            serde_json::json!(false),
            "非目标键不得被改写"
        );
        assert_eq!(
            cfg["useGlobalAudioSkip"],
            serde_json::json!(true),
            "Dart 未建模的 useGlobalAudioSkip 必须原样保留"
        );
        assert_eq!(
            cfg["tocExpanded"],
            serde_json::json!({"0": true}),
            "未建模的对象键必须原样保留"
        );
        assert_eq!(
            cfg["manualReplaceRuleIds"],
            serde_json::json!([3, 5]),
            "未建模的数组键必须原样保留"
        );

        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍记录应仍存在");
            let rc = saved.read_config.expect("readConfig 应保留");
            assert!(rc.reverse_toc, "单键写结果应对类型化模型可见");
            assert!(rc.use_global_audio_skip, "未建模键读出不应回退默认值");
            assert_eq!(saved.dur_chapter_index, 7, "进度列不得被触碰");
            assert_eq!(saved.dur_chapter_pos, 11, "进度列不得被触碰");
            Ok(())
        })
        .expect("类型化读回断言失败");

        cleanup_book(book_url);
    }

    /// JSON 值类型往返：bool / string / number / 对象 / 数组 均按 `valueJson` 原样落库
    #[test]
    fn test_update_read_config_field_json_value_types() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch32-value-types.example.com/book/1";
        seed_read_config_raw(book_url, Some(r#"{"reverseToc":true}"#));

        super::update_read_config_field(book_url, "flagKey", "false").expect("bool 写入失败");
        super::update_read_config_field(book_url, "stringKey", "\"你好, legado\"")
            .expect("string 写入失败");
        super::update_read_config_field(book_url, "numberKey", "3.5").expect("number 写入失败");
        super::update_read_config_field(book_url, "objectKey", r#"{"a":1,"b":["x"]}"#)
            .expect("对象写入失败");
        super::update_read_config_field(book_url, "arrayKey", r#"[1,"x",false]"#)
            .expect("数组写入失败");

        let cfg = raw_read_config(book_url);
        assert_eq!(cfg["flagKey"], serde_json::json!(false));
        assert_eq!(cfg["stringKey"], serde_json::json!("你好, legado"));
        assert_eq!(cfg["numberKey"], serde_json::json!(3.5));
        assert_eq!(cfg["objectKey"], serde_json::json!({"a": 1, "b": ["x"]}));
        assert_eq!(cfg["arrayKey"], serde_json::json!([1, "x", false]));
        assert_eq!(
            cfg["reverseToc"],
            serde_json::json!(true),
            "可选键写入不影响其他键"
        );

        cleanup_book(book_url);
    }

    /// 类型不符的值拒绝写入，DB 原键集不变且读取侧仍可解析（[批32b P2-3]）
    ///
    /// 红→绿：不校验时把 `reverseToc` 写成字符串 `"true"` 会落库，随后
    /// `find_by_url` 的整份 `ReadConfig` 反序列化失败 → `read_config = None`
    /// （`row_to_book` 静默 `None`），后续 updateBook 会把 NULL 写回、配置
    /// 永久丢失。校验后返回错误且 DB 保持原样。
    #[test]
    fn test_update_read_config_field_rejects_type_mismatch_and_keeps_config() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch32-type-mismatch.example.com/book/1";
        seed_read_config_raw(
            book_url,
            Some(r#"{"reverseToc":false,"useGlobalAudioSkip":true,"tocExpanded":{"0":true}}"#),
        );

        for (key, bad_value) in [
            ("reverseToc", "\"true\""),
            ("reverseTocDisplay", "1"),
            ("splitLongChapter", "\"yes\""),
            ("useReplaceRule", "[]"),
            ("playMode", "\"loud\""),
            ("pageAnim", "true"),
        ] {
            let err = super::update_read_config_field(book_url, key, bad_value).unwrap_err();
            assert!(
                err.to_string().contains("值类型不符"),
                "键 {key} 写入 {bad_value} 应报类型不符，实际：{err}"
            );
        }

        // DB 原键集与值保持不变（未留下任何半成品键）
        let cfg = raw_read_config(book_url);
        assert_eq!(cfg["reverseToc"], serde_json::json!(false));
        assert_eq!(cfg["useGlobalAudioSkip"], serde_json::json!(true));
        assert_eq!(cfg["tocExpanded"], serde_json::json!({"0": true}));

        // 读取侧仍可解析（未毒化）：类型化模型可见且未被默认值覆盖
        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍记录应仍存在");
            let rc = saved.read_config.expect("readConfig 必须仍可解析");
            assert!(!rc.reverse_toc);
            assert!(rc.use_global_audio_skip);
            Ok(())
        })
        .expect("类型化读回断言失败");

        // 合法 bool 值照常写入
        super::update_read_config_field(book_url, "reverseToc", "true").expect("合法 bool 应写入");
        assert_eq!(
            raw_read_config(book_url)["reverseToc"],
            serde_json::json!(true)
        );

        cleanup_book(book_url);
    }

    /// 对照（红）：旧路径 `update_book` 整书快照写会丢弃 Dart 未建模键
    ///
    /// 与 `test_update_read_config_field_preserves_unmodeled_keys` 同一 DB 初态
    /// 下，用 **Dart `ReadConfig.toJson()` 形状**的 JSON（不含
    /// `useGlobalAudioSkip` / `tocExpanded` / `manualReplaceRuleIds`）整书回写：
    /// 未建模键被丢弃、`useGlobalAudioSkip` 被 Rust 类型化默认值 false 覆盖
    /// ——这就是批32 修复的真实缺陷路径，证明单键写用例的红→绿对照成立。
    #[test]
    fn test_update_book_whole_write_drops_unmodeled_read_config_keys() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch32-whole-write-control.example.com/book/1";
        seed_read_config_raw(
            book_url,
            Some(
                r#"{"reverseToc":false,"useGlobalAudioSkip":true,"tocExpanded":{"0":true},"manualReplaceRuleIds":[3,5]}"#,
            ),
        );

        // Dart ReadConfig.toJson() 形状：只含 Dart 建模字段（批32 前目录页
        // 每次切换都经 updateBook 发送该形状）
        let book_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "单键写测试书",
            "author": "",
            "origin": "https://batch32.example.com",
            "type": 0,
            "readConfig": {
                "reverseToc": true,
                "reverseTocDisplay": false,
                "useReplaceRule": true,
                "splitLongChapter": true,
                "delTag": 0,
                "reSegment": false,
                "readSimulating": false,
                "dailyChapters": 3,
                "openCredits": 0,
                "closeCredits": 0,
                "playMode": 0,
                "playSpeed": 1.0
            }
        })
        .to_string();
        super::update_book(&book_json).expect("update_book 应成功");

        let cfg = raw_read_config(book_url);
        assert_eq!(
            cfg["reverseToc"],
            serde_json::json!(true),
            "Dart 建模字段按快照写入（对照组前提）"
        );
        assert!(
            cfg.get("tocExpanded").is_none(),
            "整书快照写应丢弃未建模键 tocExpanded（红）"
        );
        assert!(
            cfg.get("manualReplaceRuleIds").is_none(),
            "整书快照写应丢弃未建模键 manualReplaceRuleIds（红）"
        );
        assert_eq!(
            cfg["useGlobalAudioSkip"],
            serde_json::json!(false),
            "未建模的 useGlobalAudioSkip 被类型化默认值覆盖（红）"
        );

        cleanup_book(book_url);
    }

    /// `readConfig` 为空（NULL）时新建对象并只写入目标键
    #[test]
    fn test_update_read_config_field_creates_config_when_empty() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch32-empty-config.example.com/book/1";
        seed_read_config_raw(book_url, None);

        super::update_read_config_field(book_url, "reverseTocDisplay", "true")
            .expect("空 readConfig 单键写应成功");

        let cfg = raw_read_config(book_url);
        assert_eq!(cfg, serde_json::json!({"reverseTocDisplay": true}));

        cleanup_book(book_url);
    }

    /// fail-closed：书籍不存在 / 键名为空白 / 值 JSON 非法 均报错
    #[test]
    fn test_update_read_config_field_rejects_missing_book_blank_key_and_bad_json() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch32-errors.example.com/book/1";
        seed_read_config_raw(book_url, Some(r#"{"reverseToc":false}"#));

        let err = super::update_read_config_field(
            "https://batch32-errors.example.com/book/missing",
            "reverseToc",
            "true",
        )
        .expect_err("书不存在必须报错");
        assert!(
            err.to_string().contains("书籍不存在"),
            "错误信息应指出书籍不存在，实际：{err}"
        );

        let err =
            super::update_read_config_field(book_url, "   ", "true").expect_err("空白键名必须报错");
        assert!(
            err.to_string().contains("键名不能为空"),
            "错误信息应指出键名为空，实际：{err}"
        );

        let err = super::update_read_config_field(book_url, "reverseToc", "not-json")
            .expect_err("非法 JSON 值必须报错");
        assert!(
            err.to_string().contains("JSON 解析失败"),
            "错误信息应指出 JSON 非法，实际：{err}"
        );

        // 失败调用不得留下半写状态
        let cfg = raw_read_config(book_url);
        assert_eq!(cfg, serde_json::json!({"reverseToc": false}));

        cleanup_book(book_url);
    }

    // ─── 批35：批量删除原文件 / 书籍级阅读记录开关 ──────────────────────

    /// 生成临时文件并返回其绝对路径（文件名带进程 id + 纳秒 + 原子序号）
    ///
    /// 原子序号是必需的：Windows `SystemTime::now()` 分辨率有限，同一测试内
    /// 连续两次调用可能拿到相同纳秒值，导致两次「造文件」命中同一路径/同一
    /// bookUrl（批35b 部分失败用例实测）。
    fn temp_book_file(ext: &str) -> std::path::PathBuf {
        use std::sync::atomic::{AtomicU64, Ordering};
        static SEQ: AtomicU64 = AtomicU64::new(0);
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let seq = SEQ.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "legado-batch35-{}-{unique}-{seq}.{ext}",
            std::process::id()
        ));
        std::fs::write(&path, b"batch35 fixture").expect("写临时书籍文件失败");
        path
    }

    /// 造一本测试书
    ///
    /// 书名带 bookUrl 后缀：`BookRepository::insert` 对「同名同作者」走
    /// URL 重映射（迁移章节后替换旧行），同名种子会让同用例的第二本书
    /// 顶掉第一本（批35b 部分失败用例实测 deleted 少 1）。
    fn seed_book(book_url: &str, origin: &str, book_type: i32) {
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&Book {
                book_url: book_url.to_string(),
                name: format!("批35测试书-{book_url}"),
                author: "作者".to_string(),
                origin: origin.to_string(),
                origin_name: "批35测试书.txt".to_string(),
                book_type,
                ..Book::default()
            })
        })
        .expect("批35测试书入库失败");
    }

    /// 本地书 + deleteOriginal=true：磁盘文件与书架记录一起删除
    #[test]
    fn test_delete_books_removes_local_file_and_record() {
        let _db_guard = crate::db_state::ensure_test_db();
        let path = temp_book_file("epub");
        let book_url = path.to_string_lossy().into_owned();
        seed_book(&book_url, book_type::LOCAL_TAG, book_type::LOCAL);

        let outcome =
            super::delete_books(std::slice::from_ref(&book_url), true).expect("批量删除应成功");
        assert!(
            outcome.warnings.is_empty(),
            "本地书文件正常删除不应有提示：{:?}",
            outcome.warnings
        );
        assert_eq!(outcome.deleted, 1, "应报告实际删除 1 本");
        assert_eq!(outcome.missing, 0);
        assert!(!path.exists(), "本地书原文件应被删除");
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(repo.find_by_url(&book_url)?.is_none(), "书籍记录应被删除");
            Ok(())
        })
        .expect("DB 终态断言失败");
    }

    /// 非本地书：即使 deleteOriginal=true 也不删磁盘文件（只删记录）
    #[test]
    fn test_delete_books_keeps_non_local_file() {
        let _db_guard = crate::db_state::ensure_test_db();
        let path = temp_book_file("epub");
        let book_url = path.to_string_lossy().into_owned();
        seed_book(&book_url, "https://batch35.example.com", book_type::TEXT);

        let outcome =
            super::delete_books(std::slice::from_ref(&book_url), true).expect("批量删除应成功");
        assert!(outcome.warnings.is_empty());
        assert_eq!(outcome.deleted, 1);
        assert!(path.exists(), "非本地书不得删除磁盘文件");
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(repo.find_by_url(&book_url)?.is_none());
            Ok(())
        })
        .expect("DB 终态断言失败");
        let _ = std::fs::remove_file(&path);
    }

    /// WebDAV 书：bookUrl 为本地缓存文件路径 → 删除缓存文件 + 记录
    ///
    /// WebDAV 书 origin 为 `webDav::`（bookType 无 local 位），仍属本地/远程
    /// 存储书；原文件即 `bookUrl` 指向的本机缓存（导入时落盘）。
    #[test]
    fn test_delete_books_removes_webdav_cached_file() {
        let _db_guard = crate::db_state::ensure_test_db();
        let path = temp_book_file("txt");
        let book_url = path.to_string_lossy().into_owned();
        seed_book(
            &book_url,
            "webDav::https://dav.example.com/books/x.txt",
            book_type::TEXT,
        );

        let outcome =
            super::delete_books(std::slice::from_ref(&book_url), true).expect("批量删除应成功");
        assert!(
            outcome.warnings.is_empty(),
            "WebDAV 缓存文件正常删除不应有提示：{:?}",
            outcome.warnings
        );
        assert_eq!(outcome.deleted, 1);
        assert!(!path.exists(), "WebDAV 书的本机缓存文件应被删除");
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(repo.find_by_url(&book_url)?.is_none(), "书籍记录应被删除");
            Ok(())
        })
        .expect("DB 终态断言失败");
    }

    /// 路径安全：bookUrl 带 URL scheme → 不删任何文件、返回提示，记录照删
    #[test]
    fn test_delete_books_rejects_url_scheme_but_deletes_record() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch35-scheme.example.com/books/x.epub";
        seed_book(book_url, book_type::LOCAL_TAG, book_type::LOCAL);

        let outcome = super::delete_books(&[book_url.to_string()], true).expect("批量删除应成功");
        assert_eq!(
            outcome.warnings.len(),
            1,
            "应返回一条文件删除提示：{:?}",
            outcome.warnings
        );
        assert!(
            outcome.warnings[0].contains("不是本地路径"),
            "提示应说明 URL 非本地路径被跳过，实际：{}",
            outcome.warnings[0]
        );
        assert_eq!(outcome.deleted, 1, "文件被拒绝不得影响记录删除计数");
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(
                repo.find_by_url(book_url)?.is_none(),
                "文件删除被拒绝不得阻断记录删除"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");
    }

    /// 路径安全：扩展名不在白名单 → 不删文件、返回提示，但记录照删
    #[test]
    fn test_delete_books_rejects_unlisted_extension_but_deletes_record() {
        let _db_guard = crate::db_state::ensure_test_db();
        let path = temp_book_file("db");
        let book_url = path.to_string_lossy().into_owned();
        seed_book(&book_url, book_type::LOCAL_TAG, book_type::LOCAL);

        let outcome =
            super::delete_books(std::slice::from_ref(&book_url), true).expect("批量删除应成功");
        assert_eq!(
            outcome.warnings.len(),
            1,
            "应返回一条文件删除提示：{:?}",
            outcome.warnings
        );
        assert!(
            outcome.warnings[0].contains("白名单"),
            "提示应说明白名单拒绝，实际：{}",
            outcome.warnings[0]
        );
        assert!(path.exists(), "白名单外文件不得被删除");
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(
                repo.find_by_url(&book_url)?.is_none(),
                "文件删除失败不得阻断记录删除"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");
        let _ = std::fs::remove_file(&path);
    }

    /// 文件已不存在：返回提示（含书名），记录照删
    #[test]
    fn test_delete_books_missing_file_yields_warning() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = std::env::temp_dir()
            .join(format!(
                "legado-batch35-missing-{}.epub",
                std::process::id()
            ))
            .to_string_lossy()
            .into_owned();
        let _ = std::fs::remove_file(&book_url);
        seed_book(&book_url, book_type::LOCAL_TAG, book_type::LOCAL);

        let outcome =
            super::delete_books(std::slice::from_ref(&book_url), true).expect("批量删除应成功");
        assert_eq!(outcome.warnings.len(), 1);
        assert!(
            outcome.warnings[0].contains("原文件不存在"),
            "提示应说明文件不存在，实际：{}",
            outcome.warnings[0]
        );
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(repo.find_by_url(&book_url)?.is_none());
            Ok(())
        })
        .expect("DB 终态断言失败");
    }

    // ─── 批35b P2-1：删除源文件的信任边界 ────────────────────────────

    /// 生成唯一临时路径（不创建文件/目录；带进程 id + 纳秒 + 原子序号）
    fn temp_unique_path(ext: &str) -> std::path::PathBuf {
        use std::sync::atomic::{AtomicU64, Ordering};
        static SEQ: AtomicU64 = AtomicU64::new(0);
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let seq = SEQ.fetch_add(1, Ordering::Relaxed);
        std::env::temp_dir().join(format!(
            "legado-batch35b-{}-{unique}-{seq}.{ext}",
            std::process::id()
        ))
    }

    /// 尽力创建文件符号链接；平台不允许（Windows 无开发者模式/权限）时返回 false
    fn try_symlink_file(target: &Path, link: &Path) -> bool {
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(target, link).is_ok()
        }
        #[cfg(windows)]
        {
            std::os::windows::fs::symlink_file(target, link).is_ok()
        }
        #[cfg(not(any(unix, windows)))]
        {
            let _ = (target, link);
            false
        }
    }

    fn local_book(book_url: &str) -> Book {
        Book {
            book_url: book_url.to_string(),
            name: "批35b边界书".to_string(),
            origin: book_type::LOCAL_TAG.to_string(),
            book_type: book_type::LOCAL,
            ..Book::default()
        }
    }

    /// [批35b P2-1] 相对标识含 `..`：无论 canonical 后是否落在 Documents 内
    /// 一律拒绝，文件保留、记录照删。
    ///
    /// 红→绿：旧实现直接 `canonicalize`，`books/../<file>` 归一后落在
    /// Documents 根内，会被当作合法本地书删除（文件消失）。
    #[test]
    fn test_delete_books_rejects_parent_dir_escape_keeps_file() {
        let _db_guard = crate::db_state::ensure_test_db();
        let path = temp_book_file("txt");
        let file_name = path.file_name().unwrap().to_string_lossy().into_owned();
        // 构造「看似在 Documents/books 下、实际用 .. 逃逸」的相对标识
        let book_url = format!("books/../{file_name}");
        seed_book(&book_url, book_type::LOCAL_TAG, book_type::LOCAL);

        let outcome =
            super::delete_books(std::slice::from_ref(&book_url), true).expect("批量删除应成功");
        assert_eq!(outcome.warnings.len(), 1, "{:?}", outcome.warnings);
        assert!(
            outcome.warnings[0].contains("上级目录"),
            "提示应说明 .. 越界被拒绝，实际：{}",
            outcome.warnings[0]
        );
        assert!(path.exists(), "含 .. 的相对标识不得删除任何文件");
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(
                repo.find_by_url(&book_url)?.is_none(),
                "文件被拒绝不得阻断记录删除"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");
        let _ = std::fs::remove_file(&path);
    }

    /// [批35b P2-1] 绝对路径在信任根之外：拒绝删除、文件保留。
    ///
    /// 用显式根模拟「应用 Documents 子目录」，目标文件在根外（系统 temp
    /// 根内），验证 canonical 后的根包含检查生效。
    #[test]
    fn test_delete_books_rejects_absolute_path_outside_roots() {
        let _db_guard = crate::db_state::ensure_test_db();
        let path = temp_book_file("epub");
        let docs_root = temp_unique_path("rootdir");
        std::fs::create_dir_all(&docs_root).expect("创建模拟 Documents 根失败");
        let roots = vec![docs_root.clone()];

        let book = local_book(&path.to_string_lossy());
        let err = super::delete_local_book_file(&book, &roots).expect_err("根外绝对路径必须被拒绝");
        assert!(
            err.contains("不在应用 Documents/Cache 目录内"),
            "提示应说明根外拒绝，实际：{err}"
        );
        assert!(path.exists(), "根外绝对路径不得删除文件");

        let _ = std::fs::remove_file(&path);
        let _ = std::fs::remove_dir_all(&docs_root);
    }

    /// [批35b P2-1] 符号链接：删除前拒绝（canonical 会跟随链接删目标）。
    ///
    /// Windows 无 symlink 权限时跳过（不影响其他平台的红→绿证据）。
    #[test]
    fn test_delete_books_rejects_symlink() {
        let _db_guard = crate::db_state::ensure_test_db();
        let target = temp_book_file("txt");
        let link = temp_unique_path("txt");
        if !try_symlink_file(&target, &link) {
            eprintln!("跳过符号链接用例：当前环境不允许创建符号链接");
            let _ = std::fs::remove_file(&target);
            return;
        }
        seed_book(
            &link.to_string_lossy(),
            book_type::LOCAL_TAG,
            book_type::LOCAL,
        );

        let outcome = super::delete_books(&[link.to_string_lossy().into_owned()], true)
            .expect("批量删除应成功");
        assert_eq!(outcome.warnings.len(), 1, "{:?}", outcome.warnings);
        assert!(
            outcome.warnings[0].contains("符号链接"),
            "提示应说明符号链接被拒绝，实际：{}",
            outcome.warnings[0]
        );
        assert!(link.exists(), "符号链接本身不得被删除");
        assert!(target.exists(), "符号链接目标文件不得被删除");

        let _ = std::fs::remove_file(&link);
        let _ = std::fs::remove_file(&target);
    }

    /// [批35b P3-7] 目录：扩展名伪装成白名单也不删（非普通文件拒绝）
    #[test]
    fn test_delete_books_rejects_directory() {
        let _db_guard = crate::db_state::ensure_test_db();
        let dir = temp_unique_path("epub");
        std::fs::create_dir_all(&dir).expect("创建目录夹具失败");
        let book_url = dir.to_string_lossy().into_owned();
        seed_book(&book_url, book_type::LOCAL_TAG, book_type::LOCAL);

        let outcome = super::delete_books(&[book_url], true).expect("批量删除应成功");
        assert_eq!(outcome.warnings.len(), 1, "{:?}", outcome.warnings);
        assert!(
            outcome.warnings[0].contains("不是普通文件"),
            "提示应说明非普通文件被拒绝，实际：{}",
            outcome.warnings[0]
        );
        assert!(dir.is_dir(), "目录不得被删除");
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// [批35b P3-7] 设备文件：即便在信任根内也按「非普通文件」拒绝
    ///
    /// 仅 Unix 有稳定的字符设备路径（`/dev/null`）；Windows 设备名语义
    /// 不同，由目录用例覆盖文件类型检查。
    #[cfg(unix)]
    #[test]
    fn test_validate_local_file_path_rejects_device_file() {
        let roots = vec![std::path::PathBuf::from("/")];
        let err =
            super::validate_local_file_path("/dev/null", &roots).expect_err("设备文件必须被拒绝");
        assert!(
            err.contains("不是普通文件"),
            "提示应说明非普通文件，实际：{err}"
        );
    }

    /// [批35b P3-2/P3-7] 批量部分失败：好文件删除、坏文件保留并提示、
    /// 已不在库的 URL 计入 missing，记录全部删除且计数准确。
    #[test]
    fn test_delete_books_partial_failure_reports_counts() {
        let _db_guard = crate::db_state::ensure_test_db();
        let good = temp_book_file("epub");
        let bad = temp_book_file("db"); // 白名单外
        let missing_url = "https://batch35b-not-on-shelf.example.com/book/1";
        let good_url = good.to_string_lossy().into_owned();
        let bad_url = bad.to_string_lossy().into_owned();
        seed_book(&good_url, book_type::LOCAL_TAG, book_type::LOCAL);
        seed_book(&bad_url, book_type::LOCAL_TAG, book_type::LOCAL);
        with_database(|db| {
            let _ = BookRepository::new(db.connection()).delete_by_url(missing_url);
            Ok(())
        })
        .ok();

        let outcome = super::delete_books(
            &[good_url.clone(), bad_url.clone(), missing_url.into()],
            true,
        )
        .expect("批量删除应成功");
        assert_eq!(outcome.deleted, 2, "两条在库记录应删除");
        assert_eq!(outcome.missing, 1, "不在库的 URL 应计入 missing");
        assert_eq!(outcome.warnings.len(), 1, "{:?}", outcome.warnings);
        assert!(!good.exists(), "合法文件应删除");
        assert!(bad.exists(), "白名单外文件应保留");
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(repo.find_by_url(&good_url)?.is_none());
            assert!(repo.find_by_url(&bad_url)?.is_none());
            Ok(())
        })
        .expect("DB 终态断言失败");
        let _ = std::fs::remove_file(&bad);
    }

    /// [批35b P2-2] 整书全行写缺 `disableReadRecord` 键：保留库内 true。
    ///
    /// 红→绿：旧实现 serde 默认补 `false`，整书 UPDATE 把开关打回假。
    /// add_book（重复加入书架）与 update_book 两条写路径都必须保留。
    #[test]
    fn test_update_and_add_book_preserve_disable_read_record_when_key_missing() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch35b-read-record-merge.example.com/book/1";
        seed_book(book_url, "https://batch35b.example.com", book_type::TEXT);
        super::set_read_record_disabled(book_url, true).expect("开关置真失败");

        // update_book：缺键载荷（Dart/Web 客户端未携带该键）
        let upd_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "改名",
            "author": "作者",
            "type": 8
        })
        .to_string();
        super::update_book(&upd_json).expect("update_book 应成功");
        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍应仍存在");
            assert_eq!(saved.name, "改名", "其他字段应正常更新");
            assert!(
                saved.disable_read_record,
                "缺键整书写不得把库内 true 覆盖为 false"
            );
            Ok(())
        })
        .expect("DB 终态断言失败");

        // add_book：重复加入书架（同样缺键）也不得回退开关
        let add_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "改名2",
            "origin": "https://batch35b.example.com",
            "type": 8
        })
        .to_string();
        super::add_book(&add_json).expect("add_book 应成功");
        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍应仍存在");
            assert!(saved.disable_read_record, "重复加入书架不得回退开关");
            Ok(())
        })
        .expect("DB 终态断言失败");

        // 显式携带 false：用户主动开启阅读记录，按入参落库
        let explicit_json = serde_json::json!({
            "bookUrl": book_url,
            "name": "改名2",
            "type": 8,
            "disableReadRecord": false
        })
        .to_string();
        super::update_book(&explicit_json).expect("显式 false 应成功");
        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍应仍存在");
            assert!(!saved.disable_read_record, "显式携带的 false 应按入参落库");
            Ok(())
        })
        .expect("DB 终态断言失败");

        cleanup_book(book_url);
    }

    /// [2.0.521 实机验收 3.7 回归] 添加同名同作者、地址不同的书：必须明确
    /// 失败，既有书与其全部章节原样保留，不得静默替换。
    ///
    /// 红→绿对照：旧实现 add_book 直接 `repo.update`，bookUrl 不存在时退化
    /// 为 insert_replace（INSERT OR REPLACE），命中唯一索引
    /// index_books_name_author 后删除另一本同名同作者的旧行，并经 chapters
    /// 外键 ON DELETE CASCADE 清空其章节——实机复现：3 章本地书被「添加
    /// 网址」的同名同作者书替换，3 章全部丢失且无提示。
    #[test]
    fn test_add_book_same_name_author_conflict_rejected_preserves_existing() {
        let _db_guard = crate::db_state::ensure_test_db();
        let old_url = "https://acceptance-37-conflict.example.com/local-old-book.txt";
        let new_url = "http://acceptance-37-conflict.example.com/dup-book";
        let name = "qa_dup_book_a";

        // 种子：书架上的旧书（同名、空作者，对齐验收场景）+ 3 章
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(old_url);
            let _ = repo.delete_by_url(new_url);
            repo.insert(&Book {
                book_url: old_url.to_string(),
                name: name.to_string(),
                author: String::new(),
                origin: "/data/user/0/io.legado.app/app_flutter/archive_import/qa_dup_book_a.txt"
                    .to_string(),
                origin_name: "qa_dup_book_a.txt".to_string(),
                ..Book::default()
            })?;
            let chapters: Vec<BookChapter> = (0..3)
                .map(|i| BookChapter {
                    url: format!("{old_url}/{i}"),
                    title: format!("第{}章", i + 1),
                    base_url: old_url.to_string(),
                    book_url: old_url.to_string(),
                    index: i,
                    ..BookChapter::default()
                })
                .collect();
            legado_db::BookChapterRepository::new(db.connection()).insert_batch(&chapters)
        })
        .expect("旧书与章节种子写入失败");

        // 「添加网址」流程的载荷形态：同名同作者、地址不同
        let add_json = serde_json::json!({
            "bookUrl": new_url,
            "name": name,
            "author": "",
            "originName": "网页书籍",
            "type": 0
        })
        .to_string();
        let err = super::add_book(&add_json).expect_err("同名同作者添加应当失败，不得替换既有书");
        assert!(
            err.to_string().contains("书架上已存在同名同作者的书"),
            "错误信息应明确说明冲突原因: {err}"
        );

        // 旧书行与 3 章原样保留；冲突的新地址不得入库
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let saved = repo.find_by_url(old_url)?.expect("旧书行不得被替换或删除");
            assert_eq!(saved.name, name);
            assert!(saved.author.is_empty());
            assert!(repo.find_by_url(new_url)?.is_none(), "冲突的新书不得入库");
            let chapters =
                legado_db::BookChapterRepository::new(db.connection()).find_by_book_url(old_url)?;
            assert_eq!(chapters.len(), 3, "旧书的 3 章不得被级联删除");
            Ok(())
        })
        .expect("DB 终态断言失败");

        cleanup_book(old_url);
        cleanup_book(new_url);
    }

    /// 单列写：只改 disableReadRecord，不覆盖阅读进度；书籍不存在报错
    #[test]
    fn test_set_read_record_disabled_single_column() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch35-read-record-disabled.example.com/book/1";
        seed_book(book_url, "https://batch35.example.com", book_type::TEXT);
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            repo.update_progress(book_url, 7, 11, Some("第七章"), 1_700_000_000_000)
        })
        .expect("进度写入失败");

        let updated = super::set_read_record_disabled(book_url, true).expect("开关写入应成功");
        assert!(updated.disable_read_record, "返回值应携带新开关态");
        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍应仍存在");
            assert!(saved.disable_read_record);
            assert_eq!(saved.dur_chapter_index, 7, "进度列不得被单列写覆盖");
            assert_eq!(saved.dur_chapter_pos, 11);
            Ok(())
        })
        .expect("DB 终态断言失败");

        let updated = super::set_read_record_disabled(book_url, false).expect("关闭应成功");
        assert!(!updated.disable_read_record);

        let err = super::set_read_record_disabled(
            "https://batch35-read-record-disabled.example.com/book/missing",
            true,
        )
        .expect_err("书籍不存在必须报错");
        assert!(
            err.to_string().contains("书籍不存在"),
            "错误信息应指出书籍不存在，实际：{err}"
        );

        cleanup_book(book_url);
    }

    /// [批37b P1-1] 设置编码单列写：只改 charset，不清 readConfig 未建模键、
    /// 不覆盖阅读进度；编码名归一化；不支持编码 fail-closed。
    #[test]
    fn test_set_book_charset_single_column_preserves_read_config() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch37b-charset.example.com/book/1";
        seed_read_config_raw(
            book_url,
            Some(
                r#"{"reverseToc":false,"useGlobalAudioSkip":true,"tocExpanded":{"0":true},"manualReplaceRuleIds":[3,5]}"#,
            ),
        );
        with_database(|db| {
            BookRepository::new(db.connection()).update_progress(
                book_url,
                3,
                27,
                Some("第三章"),
                1_700_000_000_000,
            )?;
            Ok(())
        })
        .expect("进度写入失败");

        // 旧路径 update_book（整书快照写）会用 Dart ReadConfig 回写并丢未建模键；
        // 单列写必须原样保留
        let updated = super::set_book_charset(book_url, "gb2312").expect("编码写入应成功");
        assert_eq!(
            updated.charset.as_deref(),
            Some("GBK"),
            "GB2312 应归一化为 encoding_rs 标准名 GBK"
        );

        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(book_url)?
                .expect("书籍记录应存在");
            assert_eq!(saved.charset.as_deref(), Some("GBK"));
            assert_eq!(saved.dur_chapter_index, 3, "进度不得被编码写回退");
            assert_eq!(saved.dur_chapter_pos, 27, "进度不得被编码写回退");
            Ok(())
        })
        .expect("DB 终态断言失败");

        let cfg = raw_read_config(book_url);
        assert_eq!(cfg["useGlobalAudioSkip"], serde_json::json!(true));
        assert_eq!(cfg["tocExpanded"], serde_json::json!({"0": true}));
        assert_eq!(cfg["manualReplaceRuleIds"], serde_json::json!([3, 5]));

        // 不支持的编码：fail-closed
        let err =
            super::set_book_charset(book_url, "no-such-charset").expect_err("不支持的编码必须报错");
        assert!(err.to_string().contains("不支持的编码"), "{err}");

        // 书籍不存在：报错而不是假装成功
        let err =
            super::set_book_charset("https://batch37b-charset.example.com/book/missing", "UTF-8")
                .expect_err("书籍不存在必须报错");
        assert!(err.to_string().contains("书籍不存在"), "{err}");

        cleanup_book(book_url);
    }

    // ─── [步骤 5 第二轮 | 2026-12-27] A/B/C：规则自动生效 + 删除清理 +
    //     导入副本目录（契约 §2.2/§2.9/§2.58）────────────────────────────

    /// 造标签分组规则（唯一 pattern/groupName 隔离共享库），返回规则 id
    fn insert_tag_rule(pattern: &str, group_name: &str) -> i64 {
        with_database(|db| {
            legado_db::TagGroupRuleRepository::new(db.connection()).insert(
                &legado_core::models::TagGroupRule {
                    id: 0,
                    pattern: pattern.to_string(),
                    groupName: group_name.to_string(),
                    order: 0,
                },
            )
        })
        .expect("规则写入失败")
    }

    /// 读书籍当前组掩码
    fn book_group_of(book_url: &str) -> i64 {
        with_database(|db| {
            db.connection()
                .query_row(
                    "SELECT \"group\" FROM books WHERE bookUrl = ?1",
                    rusqlite::params![book_url],
                    |r| r.get(0),
                )
                .map_err(|e| legado_core::LegadoError::Database(e.to_string()))
        })
        .expect("书籍应存在")
    }

    /// 按组名读组 id
    fn group_id_by_name(name: &str) -> i64 {
        with_database(|db| {
            db.connection()
                .query_row(
                    "SELECT groupId FROM book_groups WHERE groupName = ?1",
                    rusqlite::params![name],
                    |r| r.get(0),
                )
                .map_err(|e| legado_core::LegadoError::Database(e.to_string()))
        })
        .expect("组应按名存在")
    }

    /// 规则用例收尾清理：规则 + 组 + 书籍（共享测试库不留固定行）
    fn cleanup_rule_fixture(book_urls: &[&str], rule_ids: &[i64], group_names: &[&str]) {
        with_database(|db| {
            for id in rule_ids {
                let _ = legado_db::TagGroupRuleRepository::new(db.connection()).delete(*id);
            }
            for g in group_names {
                let _ = db.connection().execute(
                    "DELETE FROM book_groups WHERE groupName = ?1",
                    rusqlite::params![g],
                );
            }
            for url in book_urls {
                let _ = BookRepository::new(db.connection()).delete_by_url(url);
            }
            Ok(())
        })
        .ok();
    }

    /// [A.2] add_book/update_book 写入前按规则计算分组并入 `group`
    ///（只加不摘：手动组位保留；非法规则单条跳过不阻断保存）
    #[test]
    fn test_add_and_update_book_apply_tag_group_rules() {
        let _db_guard = crate::db_state::ensure_test_db();
        const BOOK: &str = "https://r2-bookrule.example.com/book/1";
        const TOKEN: &str = "步骤5书架归组token";
        const GROUP: &str = "步骤5书架归组组";
        const MANUAL_BIT: i64 = 1024; // 手动组位（2^10），与规则新建组位独立

        let rule_id = insert_tag_rule(TOKEN, GROUP);

        // add_book：手动位 + 规则位合并（只加不摘）
        let add_json = serde_json::json!({
            "bookUrl": BOOK,
            "name": "步骤5归组书",
            "author": "作者",
            "type": 0,
            "customTag": TOKEN,
            "kind": "校园",
            "group": MANUAL_BIT,
        })
        .to_string();
        super::add_book(&add_json).expect("添加书籍应成功");
        let gid = group_id_by_name(GROUP);
        assert_eq!(
            book_group_of(BOOK),
            MANUAL_BIT | gid,
            "手动组位应保留、规则组位应并入"
        );

        // update_book：仍命中规则 → 组位保持
        let update_json = serde_json::json!({
            "bookUrl": BOOK,
            "name": "步骤5归组书-改名",
            "author": "作者",
            "type": 0,
            "customTag": TOKEN,
            "kind": "校园",
            "group": MANUAL_BIT | gid,
        })
        .to_string();
        super::update_book(&update_json).expect("更新书籍应成功");
        assert_eq!(book_group_of(BOOK), MANUAL_BIT | gid);

        // 非法规则不阻断保存：植入坏规则后再 update → 成功、组位不变
        let bad_id = insert_tag_rule("(", "步骤5坏组");
        let update_json2 = serde_json::json!({
            "bookUrl": BOOK,
            "name": "步骤5归组书-改名2",
            "author": "作者",
            "type": 0,
            "customTag": TOKEN,
            "kind": "校园",
            "group": MANUAL_BIT | gid,
        })
        .to_string();
        super::update_book(&update_json2).expect("非法规则不应阻断保存");
        assert_eq!(book_group_of(BOOK), MANUAL_BIT | gid);

        cleanup_rule_fixture(&[BOOK], &[rule_id, bad_id], &[GROUP, "步骤5坏组"]);
    }

    /// [A.2] 建组失败（触发器 ABORT）→ 本次添加失败上抛，书籍不写入
    #[test]
    fn test_add_book_group_creation_failure_fails_save() {
        let _db_guard = crate::db_state::ensure_test_db();
        const BOOK: &str = "https://r2-bookrule-fail.example.com/book/1";
        const TOKEN: &str = "步骤5建组失败token";
        const GROUP: &str = "步骤5建组失败组";

        let rule_id = insert_tag_rule(TOKEN, GROUP);
        with_database(|db| {
            db.connection()
                .execute_batch(
                    "CREATE TRIGGER block_group_insert_r2 BEFORE INSERT ON book_groups
                 BEGIN SELECT RAISE(ABORT, 'blocked'); END;",
                )
                .map_err(|e| LegadoError::Database(e.to_string()))
        })
        .expect("创建触发器失败");

        let add_json = serde_json::json!({
            "bookUrl": BOOK,
            "name": "步骤5建组失败书",
            "author": "作者",
            "type": 0,
            "customTag": TOKEN,
        })
        .to_string();
        let err = super::add_book(&add_json).expect_err("建组失败应使添加失败");
        assert!(err.to_string().contains("blocked"), "{err}");

        // 触发器先行撤除（断言失败也不污染共享库后续用例）
        with_database(|db| {
            db.connection()
                .execute_batch("DROP TRIGGER IF EXISTS block_group_insert_r2;")
                .map_err(|e| LegadoError::Database(e.to_string()))
        })
        .ok();

        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            assert!(repo.find_by_url(BOOK)?.is_none(), "添加失败不得留下书籍行");
            Ok(())
        })
        .expect("DB 终态断言失败");

        cleanup_rule_fixture(&[BOOK], &[rule_id], &[GROUP]);
    }

    /// [2026-12-27 分组受保护列收敛] update_book 用陈旧书籍对象回写时，
    /// 库内手动设置的分组不被打回旧值；标签分组规则计算的组掩码仍被并入
    /// （只加不摘，§2.58 逻辑不变）
    #[test]
    fn test_update_book_preserves_manual_group_against_stale_snapshot() {
        let _db_guard = crate::db_state::ensure_test_db();
        const BOOK: &str = "https://r2-group-protect.example.com/book/1";
        const TOKEN: &str = "分组保护测试token";
        const GROUP: &str = "分组保护测试组";
        const MANUAL_BIT: i64 = 2048; // 手动组位（2^11），与规则新建组位独立
        const STALE_BIT: i64 = 4096; // 陈旧快照携带的旧组值（模拟换组前的旧对象）

        let rule_id = insert_tag_rule(TOKEN, GROUP);

        // 库内初态：用户已手动设置分组（MANUAL_BIT），标签命中规则
        with_database(|db| {
            let repo = BookRepository::new(db.connection());
            let _ = repo.delete_by_url(BOOK);
            repo.insert(&Book {
                book_url: BOOK.to_string(),
                name: "分组保护书".to_string(),
                author: "作者".to_string(),
                custom_tag: Some(TOKEN.to_string()),
                kind: Some("校园".to_string()),
                group: MANUAL_BIT,
                ..Book::default()
            })
        })
        .expect("初始数据入库失败");

        // 陈旧快照整书回写：group=STALE_BIT（旧值）+ 改名
        let stale_json = serde_json::json!({
            "bookUrl": BOOK,
            "name": "分组保护书-改名",
            "author": "作者",
            "type": 0,
            "customTag": TOKEN,
            "kind": "校园",
            "group": STALE_BIT,
        })
        .to_string();
        super::update_book(&stale_json).expect("update_book 应成功");

        let gid = group_id_by_name(GROUP);
        assert_eq!(
            book_group_of(BOOK),
            MANUAL_BIT | gid,
            "手动组位不得被陈旧快照回退，规则组位应仍被并入"
        );

        cleanup_rule_fixture(&[BOOK], &[rule_id], &[GROUP]);
    }

    /// [2026-12-27 分组受保护列收敛] addBook 行为不变：新加入书架的书
    /// 分组按传入对象保存；upsert 路径（bookUrl 已存在）同口径（入参为准）
    #[test]
    fn test_add_book_saves_incoming_group() {
        let _db_guard = crate::db_state::ensure_test_db();
        const BOOK: &str = "https://r2-add-group.example.com/book/1";
        const FIRST_BIT: i64 = 8192;
        const SECOND_BIT: i64 = 16384;

        cleanup_book(BOOK);
        let add_json = serde_json::json!({
            "bookUrl": BOOK,
            "name": "添加分组书",
            "author": "作者",
            "type": 0,
            "group": FIRST_BIT,
        })
        .to_string();
        super::add_book(&add_json).expect("添加书籍应成功");
        assert_eq!(
            book_group_of(BOOK),
            FIRST_BIT,
            "新加入书架的书分组应按传入对象保存"
        );

        // upsert 路径：与收敛前行为一致，传入对象为准（add_book 不启用 group 保护）
        let upsert_json = serde_json::json!({
            "bookUrl": BOOK,
            "name": "添加分组书",
            "author": "作者",
            "type": 0,
            "group": SECOND_BIT,
        })
        .to_string();
        super::add_book(&upsert_json).expect("重复加入书架应成功");
        assert_eq!(
            book_group_of(BOOK),
            SECOND_BIT,
            "add_book 的 upsert 路径不启用 group 保护（行为不变）"
        );

        cleanup_book(BOOK);
    }

    /// [2026-12-27] set_book_group 单列写（契约 §2.2 setBookGroup 专用入口）：
    /// 只改 group 列、其余列不受整书回写影响；书籍不存在报错（fail-closed）
    #[test]
    fn test_set_book_group_single_column_write() {
        let _db_guard = crate::db_state::ensure_test_db();
        const BOOK: &str = "https://r2-set-group.example.com/book/1";
        const TARGET_BIT: i64 = 32768;

        seed_book(BOOK, "https://r2-set-group.example.com", book_type::TEXT);
        super::set_book_group(BOOK, TARGET_BIT).expect("单列写应成功");
        assert_eq!(book_group_of(BOOK), TARGET_BIT);

        // 其余列不受影响（单列写，不整书回写）
        with_database(|db| {
            let saved = BookRepository::new(db.connection())
                .find_by_url(BOOK)?
                .expect("书籍记录应仍存在");
            assert_eq!(saved.name, format!("批35测试书-{BOOK}"));
            Ok(())
        })
        .expect("DB 终态断言失败");

        // 书籍不存在：报错而不是假装成功
        let err = super::set_book_group("https://r2-set-group.example.com/missing", TARGET_BIT)
            .expect_err("书籍不存在必须报错");
        assert!(err.to_string().contains("书籍不存在"), "{err}");

        cleanup_book(BOOK);
    }

    /// [B.1] delete_book / delete_books 同事务连带删除 book_memos
    ///（高亮/书签/阅读记录等保留语义见 legado-db `delete_book_with_memos` 单测）
    #[test]
    fn test_delete_book_and_delete_books_remove_memos() {
        let _db_guard = crate::db_state::ensure_test_db();
        let url1 = "https://r2-memo.example.com/book/1";
        let url2 = "https://r2-memo.example.com/book/2";

        // 单删入口
        seed_book(url1, "https://r2-memo.example.com", book_type::TEXT);
        with_database(|db| {
            legado_db::BookMemoRepository::new(db.connection()).upsert(&legado_db::BookMemo {
                book_url: url1.to_string(),
                content: "备忘1".to_string(),
                updated_at: 1,
            })
        })
        .expect("备忘写入失败");
        super::delete_book(url1).expect("单本删除应成功");
        with_database(|db| {
            assert!(
                legado_db::BookMemoRepository::new(db.connection())
                    .get(url1)
                    .expect("备忘查询失败")
                    .is_none(),
                "单删应连带删除备忘"
            );
            Ok(())
        })
        .expect("DB 断言失败");

        // 批量入口（deleteOriginal=false 不涉文件）
        seed_book(url2, "https://r2-memo.example.com", book_type::TEXT);
        with_database(|db| {
            legado_db::BookMemoRepository::new(db.connection()).upsert(&legado_db::BookMemo {
                book_url: url2.to_string(),
                content: "备忘2".to_string(),
                updated_at: 2,
            })
        })
        .expect("备忘写入失败");
        let outcome = super::delete_books(&[url2.to_string()], false).expect("批量删除应成功");
        assert_eq!(outcome.deleted, 1);
        assert!(outcome.warnings.is_empty());
        with_database(|db| {
            assert!(
                legado_db::BookMemoRepository::new(db.connection())
                    .get(url2)
                    .expect("备忘查询失败")
                    .is_none(),
                "批量删除应连带删除备忘"
            );
            Ok(())
        })
        .expect("DB 断言失败");
    }

    /// [C.1] 导入副本目录注入接线：注入后计入信任根，清空后恢复历史集合
    #[test]
    fn test_import_copy_dir_trusted_root_wiring() {
        let _lock = super::IMPORT_COPY_DIR_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let _db_guard = crate::db_state::ensure_test_db();
        let dir = temp_unique_path("importdir");
        std::fs::create_dir_all(&dir).expect("创建注入目录夹具失败");

        // 未注入（先清空槽保证历史行为）：根集合不含该目录
        super::clear_import_copy_dir_for_test();
        assert!(
            !super::trusted_file_roots().iter().any(|r| r == &dir),
            "未注入时根集合不得含注入目录"
        );

        // 注入：根集合含该目录
        super::set_import_copy_dir(&dir.to_string_lossy());
        assert!(
            super::trusted_file_roots().iter().any(|r| r == &dir),
            "注入后根集合应含注入目录"
        );

        // 复位：恢复历史集合（跨用例不留进程级状态）
        super::clear_import_copy_dir_for_test();
        assert!(
            !super::trusted_file_roots().iter().any(|r| r == &dir),
            "清空后根集合不得含注入目录"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// [C.1] 注入目录内的删除语义：根内常规文件可删；符号链接/非白名单
    /// 扩展名仍拒绝；根外文件仍拒绝（其余校验不因新根放松）
    #[test]
    fn test_delete_local_file_under_injected_dir_respects_same_checks() {
        let _db_guard = crate::db_state::ensure_test_db();
        let dir = temp_unique_path("importroot");
        std::fs::create_dir_all(&dir).expect("创建注入根夹具失败");
        let roots = vec![dir.clone()];

        // 根内常规文件：可删（返回规范路径）
        let file = dir.join("copy.txt");
        std::fs::write(&file, b"import copy fixture").expect("写夹具失败");
        let book = local_book(&file.to_string_lossy());
        let canonical = super::delete_local_book_file(&book, &roots)
            .expect("注入根内常规文件应通过")
            .expect("删除成功应返回规范路径");
        assert!(!file.exists(), "文件应被删除");
        assert_eq!(
            canonical,
            std::fs::canonicalize(&dir)
                .unwrap_or(dir.clone())
                .join("copy.txt"),
            "应返回规范路径"
        );

        // 根外文件：拒绝
        std::fs::write(&file, b"again").expect("写夹具失败");
        let other = temp_unique_path("otherroot");
        std::fs::create_dir_all(&other).expect("创建对照根失败");
        let err = super::delete_local_book_file(&book, std::slice::from_ref(&other))
            .expect_err("根外文件必须被拒绝");
        assert!(err.contains("不在应用 Documents/Cache 目录内"), "{err}");

        // 非白名单扩展名：注入根内仍拒绝
        let bad = dir.join("data.db");
        std::fs::write(&bad, b"x").expect("写夹具失败");
        let bad_book = local_book(&bad.to_string_lossy());
        let err =
            super::delete_local_book_file(&bad_book, &roots).expect_err("非白名单扩展名必须被拒绝");
        assert!(err.contains("白名单"), "{err}");

        // 符号链接：注入根内仍拒绝（平台不允许时跳过）
        let target = temp_book_file("txt");
        let link = dir.join("link.txt");
        if try_symlink_file(&target, &link) {
            let link_book = local_book(&link.to_string_lossy());
            let err =
                super::delete_local_book_file(&link_book, &roots).expect_err("符号链接必须被拒绝");
            assert!(err.contains("符号链接"), "{err}");
            assert!(link.exists(), "符号链接本身不得被删除");
            let _ = std::fs::remove_file(&link);
        } else {
            eprintln!("跳过符号链接用例：当前环境不允许创建符号链接");
        }

        let _ = std::fs::remove_file(&file);
        let _ = std::fs::remove_file(&bad);
        let _ = std::fs::remove_file(&target);
        let _ = std::fs::remove_dir_all(&dir);
        let _ = std::fs::remove_dir_all(&other);
    }

    /// [C.3] 编码转换导入联动清理：删除 `archive_import/converted/<名>` 后，
    /// 同名原解压文件无其它书籍指向时一并删除；被指向时保留；原文件缺失
    /// 静默跳过；失败只入 warnings 不阻断记录删除
    #[test]
    fn test_delete_books_converted_import_original_cleanup() {
        let _db_guard = crate::db_state::ensure_test_db();

        // 用例1：原文件未被占用 → 转换产物与原文件一起删除
        let base1 = temp_unique_path("convbase1");
        std::fs::create_dir_all(base1.join("archive_import/converted")).expect("创建目录夹具失败");
        let converted1 = base1.join("archive_import/converted/conv.txt");
        let original1 = base1.join("archive_import/conv.txt");
        std::fs::write(&converted1, b"converted").expect("写夹具失败");
        std::fs::write(&original1, b"original").expect("写夹具失败");
        let url1 = converted1.to_string_lossy().into_owned();
        seed_book(&url1, book_type::LOCAL_TAG, book_type::LOCAL);
        let outcome =
            super::delete_books(std::slice::from_ref(&url1), true).expect("批量删除应成功");
        assert_eq!(outcome.deleted, 1);
        assert!(
            outcome.warnings.is_empty(),
            "未占用原文件应静默连带删除：{:?}",
            outcome.warnings
        );
        assert!(!converted1.exists(), "转换产物应被删除");
        assert!(!original1.exists(), "未占用的同名原解压文件应连带删除");
        let _ = std::fs::remove_dir_all(&base1);

        // 用例2：原文件被另一本书指向 → 保留原文件（不误删）
        let base2 = temp_unique_path("convbase2");
        std::fs::create_dir_all(base2.join("archive_import/converted")).expect("创建目录夹具失败");
        let converted2 = base2.join("archive_import/converted/conv.txt");
        let original2 = base2.join("archive_import/conv.txt");
        std::fs::write(&converted2, b"converted").expect("写夹具失败");
        std::fs::write(&original2, b"original").expect("写夹具失败");
        let url_conv2 = converted2.to_string_lossy().into_owned();
        let url_orig2 = original2.to_string_lossy().into_owned();
        seed_book(&url_conv2, book_type::LOCAL_TAG, book_type::LOCAL);
        seed_book(&url_orig2, book_type::LOCAL_TAG, book_type::LOCAL);
        let outcome =
            super::delete_books(std::slice::from_ref(&url_conv2), true).expect("批量删除应成功");
        assert_eq!(outcome.deleted, 1);
        assert!(
            outcome.warnings.is_empty(),
            "被指向的原文件应保留且不算失败：{:?}",
            outcome.warnings
        );
        assert!(!converted2.exists(), "转换产物应被删除");
        assert!(original2.exists(), "被其它书籍指向的原文件不得删除");
        cleanup_book(&url_orig2);
        let _ = std::fs::remove_file(&original2);
        let _ = std::fs::remove_dir_all(&base2);

        // 用例3：原文件不存在 → 静默跳过（无孤儿可清）
        let base3 = temp_unique_path("convbase3");
        std::fs::create_dir_all(base3.join("archive_import/converted")).expect("创建目录夹具失败");
        let converted3 = base3.join("archive_import/converted/conv.txt");
        std::fs::write(&converted3, b"converted").expect("写夹具失败");
        let url3 = converted3.to_string_lossy().into_owned();
        seed_book(&url3, book_type::LOCAL_TAG, book_type::LOCAL);
        let outcome =
            super::delete_books(std::slice::from_ref(&url3), true).expect("批量删除应成功");
        assert_eq!(outcome.deleted, 1);
        assert!(
            outcome.warnings.is_empty(),
            "原文件缺失应静默跳过：{:?}",
            outcome.warnings
        );
        assert!(!converted3.exists(), "转换产物应被删除");
        let _ = std::fs::remove_dir_all(&base3);
    }
}
