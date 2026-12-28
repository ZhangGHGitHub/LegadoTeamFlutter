//! Book Repository - books 表 CRUD

use rusqlite::{params, Connection, OptionalExtension};

use legado_core::models::Book;
use legado_core::{LegadoError, LegadoResult};

use super::Repository;

/// 书籍数据访问层
pub struct BookRepository<'a> {
    conn: &'a Connection,
}

impl<'a> BookRepository<'a> {
    pub fn new(conn: &'a Connection) -> Self {
        Self { conn }
    }

    /// 根据 bookUrl 查询单本书籍
    pub fn find_by_url(&self, book_url: &str) -> LegadoResult<Option<Book>> {
        let mut stmt = self
            .conn
            .prepare(
                "SELECT bookUrl, tocUrl, origin, originName, name, author, kind, customTag,
                        coverUrl, customCoverUrl, intro, customIntro, charset, type,
                        \"group\", latestChapterTitle, latestChapterTime, lastCheckTime,
                        lastCheckCount, totalChapterNum, durChapterTitle, durChapterIndex,
                        durVolumeIndex, chapterInVolumeIndex, durChapterPos, durChapterTime,
                        wordCount, canUpdate, \"order\", originOrder, variable, readConfig, syncTime,
                        infoHtml, tocHtml, downloadUrls, coverOrigin, originBookUrl,
                        disableReadRecord, isPrivate
                 FROM books WHERE bookUrl = ?1",
            )
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;

        let mut rows = stmt
            .query_map(params![book_url], row_to_book)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?;

        match rows.next() {
            Some(Ok(book)) => Ok(Some(book)),
            Some(Err(e)) => Err(LegadoError::Database(format!("行解析失败: {e}"))),
            None => Ok(None),
        }
    }

    /// 按 originBookUrl 反查书籍（[P2-12] 换源后变量/取址反查）
    ///
    /// 换源（R1）事务将当前书源详情页 URL 写入 `originBookUrl`，而稳定主键
    /// `bookUrl` 保持旧源 URL 不变；因此换源后按「书籍页取址点」（originBookUrl
    /// 优先、空回退 bookUrl，见 `Book::book_page_fetch_url`）直查 `find_by_url`
    /// 会漏掉已换源书籍。本方法按 originBookUrl 反查补上这一路：详情/目录
    /// 请求读回 DB `books.variable`（用户持久化变量）参与 `{{key}}` 模板展开
    /// 时，先 find_by_url（未换源书）、再 find_by_origin_book_url（换源书）。
    pub fn find_by_origin_book_url(&self, origin_book_url: &str) -> LegadoResult<Option<Book>> {
        let mut stmt = self
            .conn
            .prepare(
                "SELECT bookUrl, tocUrl, origin, originName, name, author, kind, customTag,
                        coverUrl, customCoverUrl, intro, customIntro, charset, type,
                        \"group\", latestChapterTitle, latestChapterTime, lastCheckTime,
                        lastCheckCount, totalChapterNum, durChapterTitle, durChapterIndex,
                        durVolumeIndex, chapterInVolumeIndex, durChapterPos, durChapterTime,
                        wordCount, canUpdate, \"order\", originOrder, variable, readConfig, syncTime,
                        infoHtml, tocHtml, downloadUrls, coverOrigin, originBookUrl,
                        disableReadRecord, isPrivate
                 FROM books WHERE originBookUrl = ?1",
            )
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;

        let mut rows = stmt
            .query_map(params![origin_book_url], row_to_book)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?;

        match rows.next() {
            Some(Ok(book)) => Ok(Some(book)),
            Some(Err(e)) => Err(LegadoError::Database(format!("行解析失败: {e}"))),
            None => Ok(None),
        }
    }

    /// 按名称和作者查询
    pub fn find_by_name_author(&self, name: &str, author: &str) -> LegadoResult<Option<Book>> {
        let mut stmt = self
            .conn
            .prepare(
                "SELECT bookUrl, tocUrl, origin, originName, name, author, kind, customTag,
                        coverUrl, customCoverUrl, intro, customIntro, charset, type,
                        \"group\", latestChapterTitle, latestChapterTime, lastCheckTime,
                        lastCheckCount, totalChapterNum, durChapterTitle, durChapterIndex,
                        durVolumeIndex, chapterInVolumeIndex, durChapterPos, durChapterTime,
                        wordCount, canUpdate, \"order\", originOrder, variable, readConfig, syncTime,
                        infoHtml, tocHtml, downloadUrls, coverOrigin, originBookUrl,
                        disableReadRecord, isPrivate
                 FROM books WHERE name = ?1 AND author = ?2",
            )
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;

        let mut rows = stmt
            .query_map(params![name, author], row_to_book)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?;

        match rows.next() {
            Some(Ok(book)) => Ok(Some(book)),
            Some(Err(e)) => Err(LegadoError::Database(format!("行解析失败: {e}"))),
            None => Ok(None),
        }
    }

    /// 仅查询已入书架的书籍（过滤 notShelf 临时书）
    ///
    /// Task#125 P0：搜索/发现打开在线书阅读时会落库临时记录（打 NOT_SHELF 位），
    /// 书架列表须排除这些临时书，对齐上游 `BookDao.getBooksOnBookshelf()`（type & NOT_SHELF = 0）。
    pub fn find_all_in_shelf(&self) -> LegadoResult<Vec<Book>> {
        let mut stmt = self
            .conn
            .prepare(
                "SELECT bookUrl, tocUrl, origin, originName, name, author, kind, customTag,
                        coverUrl, customCoverUrl, intro, customIntro, charset, type,
                        \"group\", latestChapterTitle, latestChapterTime, lastCheckTime,
                        lastCheckCount, totalChapterNum, durChapterTitle, durChapterIndex,
                        durVolumeIndex, chapterInVolumeIndex, durChapterPos, durChapterTime,
                        wordCount, canUpdate, \"order\", originOrder, variable, readConfig, syncTime,
                        infoHtml, tocHtml, downloadUrls, coverOrigin, originBookUrl,
                        disableReadRecord, isPrivate
                 FROM books WHERE (type & 1024) = 0 ORDER BY \"order\" ASC",
            )
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;

        let books = stmt
            .query_map([], row_to_book)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(books)
    }

    /// 删除指定 bookUrl 的书籍
    ///
    /// [T2 项 4] 删除书架行之前先把该书的章节进度/标题/封面写入
    /// `readRecord` 快照（对齐原版 `Book.delete()` → `saveReadRecordSnapshot()`），
    /// 再删除书籍行（chapters 经外键级联清理）。快照写入与删除同事务。
    pub fn delete_by_url(&self, book_url: &str) -> LegadoResult<()> {
        crate::connection::in_transaction(self.conn, "删除书籍", |conn| {
            if let Some(book) = BookRepository::new(conn).find_by_url(book_url)? {
                super::read_record_repository::save_read_record_snapshot(conn, &book)?;
            }
            conn.execute("DELETE FROM books WHERE bookUrl = ?1", params![book_url])
                .map_err(|e| LegadoError::Database(format!("删除失败: {e}")))?;
            Ok(())
        })
    }

    /// 书籍级阅读记录开关（批35，对齐原版 `BookDao.setReadRecordDisabled`）
    ///
    /// **单列 UPDATE**：只改 `disableReadRecord`，不做整书回写——阅读器/详情页
    /// 并发保存进度时，调用方持有的 Book 快照可能是旧的，全行写会覆盖进度或
    /// 其他列（参考版 `BookRepository.setReadRecordDisabled` 同款事务内单列写）。
    /// 返回更新后的整书（行不存在返回 `None`，由 FFI 层报「书籍不存在」）。
    pub fn set_read_record_disabled(
        &self,
        book_url: &str,
        disabled: bool,
    ) -> LegadoResult<Option<Book>> {
        let affected = self
            .conn
            .execute(
                "UPDATE books SET disableReadRecord = ?1 WHERE bookUrl = ?2",
                params![disabled, book_url],
            )
            .map_err(|e| LegadoError::Database(format!("更新阅读记录开关失败: {e}")))?;
        if affected == 0 {
            return Ok(None);
        }
        self.find_by_url(book_url)
    }

    /// 批量设置书籍私密标记（批9a，契约 §2.53 `setBooksPrivate`）
    ///
    /// 单事务分批 `UPDATE books SET isPrivate = ? WHERE bookUrl IN (...)`，返回
    /// 实际更新行数：输入重复 URL 去重、不存在的 URL 不计数；空列表直接返回 0。
    /// SQLite 单语句变量上限默认 999（旧版）/32766（3.32+），本方法按
    /// `IN` 参数 **900** 分块（对齐 `auto_task_repository` 先例），避免大书单
    /// 触发 `too many SQL variables`。SQL 全参数化，禁止拼接 URL。
    pub fn set_private(&self, book_urls: &[String], is_private: bool) -> LegadoResult<usize> {
        if book_urls.is_empty() {
            return Ok(0);
        }

        // 去重（保持首次出现顺序）：跨分块重复 URL 不得重复计数/重复更新
        let mut seen = std::collections::HashSet::with_capacity(book_urls.len());
        let mut unique: Vec<&String> = Vec::with_capacity(book_urls.len());
        for url in book_urls {
            if seen.insert(url.as_str()) {
                unique.push(url);
            }
        }

        const MAX_IN_PARAMS: usize = 900;
        let tx = self
            .conn
            .unchecked_transaction()
            .map_err(|e| LegadoError::Database(format!("开启私密标记事务失败: {e}")))?;
        let mut affecting = 0usize;
        for chunk in unique.chunks(MAX_IN_PARAMS) {
            let placeholders = (2..=chunk.len() + 1)
                .map(|i| format!("?{i}"))
                .collect::<Vec<_>>()
                .join(",");
            let sql = format!("UPDATE books SET isPrivate = ?1 WHERE bookUrl IN ({placeholders})");

            let mut values = Vec::with_capacity(chunk.len() + 1);
            values.push(rusqlite::types::Value::Integer(if is_private {
                1
            } else {
                0
            }));
            values.extend(
                chunk
                    .iter()
                    .map(|url| rusqlite::types::Value::Text((*url).clone())),
            );

            affecting += tx
                .execute(&sql, rusqlite::params_from_iter(values))
                .map_err(|e| LegadoError::Database(format!("更新书籍私密标记失败: {e}")))?;
        }
        tx.commit()
            .map_err(|e| LegadoError::Database(format!("提交私密标记事务失败: {e}")))?;
        Ok(affecting)
    }

    /// 全部私密书籍 URL（批9a，契约 §2.53 `getPrivateBookUrls`）
    ///
    /// 按 `bookUrl` 升序稳定输出。
    pub fn private_book_urls(&self) -> LegadoResult<Vec<String>> {
        let mut stmt = self
            .conn
            .prepare("SELECT bookUrl FROM books WHERE isPrivate = 1 ORDER BY bookUrl ASC")
            .map_err(|e| LegadoError::Database(format!("准备私密书籍查询失败: {e}")))?;
        let rows = stmt
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|e| LegadoError::Database(format!("查询私密书籍失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(rows)
    }

    /// 书籍编码（批37b P1-1，单列写）
    ///
    /// 只改 `books.charset`，**不整书回写**：Dart 侧持有的 Book 是陈旧快照，
    /// 全行写会清空 `readConfig` 中 Dart 未建模的键（`useGlobalAudioSkip` /
    /// `tocExpanded` / `manualReplaceRuleIds` 等），也会覆盖阅读进度。
    /// 返回更新后的整书（行不存在返回 `None`，由 FFI 层报「书籍不存在」）。
    pub fn set_charset(&self, book_url: &str, charset: &str) -> LegadoResult<Option<Book>> {
        let affected = self
            .conn
            .execute(
                "UPDATE books SET charset = ?1 WHERE bookUrl = ?2",
                params![charset, book_url],
            )
            .map_err(|e| LegadoError::Database(format!("更新书籍编码失败: {e}")))?;
        if affected == 0 {
            return Ok(None);
        }
        self.find_by_url(book_url)
    }

    /// 单列更新书籍分组掩码（批3 标签归组回写用，契约 §2.58）
    ///
    /// 只改 `books."group"`，**不整书回写**（口径同 [`Self::set_charset`]：
    /// 全行写会失效书架查询并覆盖 Dart 未建模的 readConfig 键）。
    /// 返回是否命中行（bookUrl 不存在返回 `false`）。
    pub fn update_group(&self, book_url: &str, group: i64) -> LegadoResult<bool> {
        let affected = self
            .conn
            .execute(
                "UPDATE books SET \"group\" = ?1 WHERE bookUrl = ?2",
                params![group, book_url],
            )
            .map_err(|e| LegadoError::Database(format!("更新书籍分组失败: {e}")))?;
        Ok(affected > 0)
    }

    /// 该书是否关闭了阅读记录（批35，阅读记录写路径的前置判断）
    ///
    /// 书籍不存在时返回 `false`（保持旧行为：临时书/未落库书照常写入）。
    pub fn is_read_record_disabled(&self, book_url: &str) -> LegadoResult<bool> {
        let value: Option<i64> = self
            .conn
            .query_row(
                "SELECT disableReadRecord FROM books WHERE bookUrl = ?1",
                params![book_url],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| LegadoError::Database(format!("查询阅读记录开关失败: {e}")))?;
        Ok(value.unwrap_or(0) != 0)
    }

    /// 获取书籍总数
    pub fn count(&self) -> LegadoResult<i64> {
        let count: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM books", [], |row| row.get(0))
            .map_err(|e| LegadoError::Database(format!("计数查询失败: {e}")))?;
        Ok(count)
    }

    /// 按 book 的 origin 聚合**书架**书籍数（批31，书源管理「显示书籍数量」）
    ///
    /// 对齐原版 `BookDao.flowBookshelfSourceOrigins` 的过滤口径：
    /// `type & notShelf = 0 AND type & local = 0`——排除搜索/发现打开在线书
    /// 阅读时落库的临时书（notShelf 位 1024），以及本地/WebDAV 书
    /// （Kotlin local 位 256；本仓库 Rust 域另有 local 位 4096，双位一并
    /// 排除，避免两套位域存量数据混入）。
    ///
    /// 返回 `(origin, count)` 列表，按 count 降序、origin 升序稳定输出；
    /// 单次 `GROUP BY` 批量查询（书源列表页一次性取回，非逐源查询）。
    pub fn count_bookshelf_books_by_origin(&self) -> LegadoResult<Vec<(String, i64)>> {
        let mut stmt = self
            .conn
            .prepare(
                "SELECT origin, COUNT(*) AS c
                 FROM books
                 WHERE (type & 1024) = 0
                   AND (type & 256) = 0
                   AND (type & 4096) = 0
                 GROUP BY origin
                 ORDER BY c DESC, origin ASC",
            )
            .map_err(|e| LegadoError::Database(format!("准备计数查询失败: {e}")))?;
        let rows = stmt
            .query_map([], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?))
            })
            .map_err(|e| LegadoError::Database(format!("计数查询失败: {e}")))?;
        let mut out = Vec::new();
        for row in rows {
            let row = row.map_err(|e| LegadoError::Database(format!("计数行解析失败: {e}")))?;
            out.push(row);
        }
        Ok(out)
    }

    /// 更新书籍的 readConfig JSON 字段中的指定键值
    ///
    /// 参考 Kotlin `BookDao.updateReadConfigJson()`
    pub fn update_read_config_field(
        &self,
        book_url: &str,
        key: &str,
        value: &serde_json::Value,
    ) -> LegadoResult<()> {
        // 1. 读取当前 readConfig JSON
        let current_str: Option<String> = self
            .conn
            .query_row(
                "SELECT readConfig FROM books WHERE bookUrl = ?1",
                params![book_url],
                |row| row.get(0),
            )
            .map_err(|e| LegadoError::Database(format!("查询 readConfig 失败: {e}")))?;

        // 2. 解析现有 JSON 或创建新对象
        let mut config: serde_json::Value = current_str
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_else(|| serde_json::Value::Object(serde_json::Map::new()));

        // 3. 合并新字段
        if let Some(obj) = config.as_object_mut() {
            obj.insert(key.to_string(), value.clone());
        } else {
            return Err(LegadoError::Database(
                "readConfig 不是 JSON 对象".to_string(),
            ));
        }

        // 4. 序列化合并结果
        let updated_json = serde_json::to_string(&config)
            .map_err(|e| LegadoError::Database(format!("序列化 readConfig 失败: {e}")))?;

        // 5. 类型校验（[批32b P2-3] fail-closed）：合并后的 JSON 必须仍能被
        //    `ReadConfig` 反序列化。类型不符（如把 `reverseToc` 写成字符串
        //    `"true"`）会让读取侧 `row_to_book` 的整份反序列化失败并静默退化
        //    为 `None`，后续整书写回再把 NULL 落库 → 配置永久丢失。这里拒绝
        //    写入，DB 原键集与值保持不变（读取侧仍可解析）。
        if let Err(e) = serde_json::from_str::<legado_core::models::ReadConfig>(&updated_json) {
            return Err(LegadoError::Database(format!(
                "readConfig 键 {key} 的值类型不符，拒绝写入: {e}"
            )));
        }

        // 6. 写回
        self.conn
            .execute(
                "UPDATE books SET readConfig = ?1 WHERE bookUrl = ?2",
                params![updated_json, book_url],
            )
            .map_err(|e| LegadoError::Database(format!("更新 readConfig 失败: {e}")))?;

        Ok(())
    }

    /// 更新书籍的听书播放模式
    ///
    /// 参考 Kotlin `BookDao.updateAudioPlayMode()`
    pub fn update_audio_play_mode(&self, book_url: &str, play_mode: i32) -> LegadoResult<()> {
        self.update_read_config_field(
            book_url,
            "playMode",
            &serde_json::Value::Number(play_mode.into()),
        )
    }

    /// 更新书籍的听书播放速度（局部列更新）
    ///
    /// 对齐上游 Kotlin `BookDao.updateAudioPlaySpeed()` 及 `withAudioPlayPreference()`：
    /// 仅改写 readConfig JSON 中的 `playSpeed` 键；若 readConfig 为空或非法 JSON，
    /// 则新建对象并预写入 `useGlobalAudioSkip = true`（与上游回退分支一致）。
    pub fn update_audio_play_speed(&self, book_url: &str, play_speed: f32) -> LegadoResult<()> {
        // 1. 读取当前 readConfig JSON
        let current = self.read_config_json(book_url)?;

        // 2. 解析现有 JSON；为空/非法时对齐上游新建分支（预置 useGlobalAudioSkip=true）
        let mut config: serde_json::Value = current
            .and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok())
            .filter(|v| v.is_object())
            .unwrap_or_else(|| serde_json::json!({ "useGlobalAudioSkip": true }));

        // 3. 仅更新 playSpeed 键
        if let Some(obj) = config.as_object_mut() {
            obj.insert(
                "playSpeed".to_string(),
                serde_json::Value::Number(
                    serde_json::Number::from_f64(f64::from(play_speed))
                        .unwrap_or_else(|| serde_json::Number::from(1)),
                ),
            );
        }

        // 4. 写回
        let updated_json = serde_json::to_string(&config)
            .map_err(|e| LegadoError::Database(format!("序列化 readConfig 失败: {e}")))?;
        self.conn
            .execute(
                "UPDATE books SET readConfig = ?1 WHERE bookUrl = ?2",
                params![updated_json, book_url],
            )
            .map_err(|e| LegadoError::Database(format!("更新 playSpeed 失败: {e}")))?;
        Ok(())
    }

    /// 单列更新书籍的 tocUrl（局部列更新）
    ///
    /// P2-1：refresh_toc 自愈回写用本方法而非全行 `update`。全行 update 会把
    /// 两次网络抓取**之前**读取的 37 列快照整体写回：期间并发写入的进度列
    /// （如 durChapterIndex）被旧值覆盖（丢更新窗口）；且「本来正确但一次
    /// 瞬时解析为空」的 tocUrl 会被永久改写。单列 UPDATE 只触碰 tocUrl
    /// （先例：update_read_config_field / update_audio_play_speed /
    /// update_orders）。
    pub fn update_toc_url(&self, book_url: &str, toc_url: &str) -> LegadoResult<()> {
        self.conn
            .execute(
                "UPDATE books SET tocUrl = ?1 WHERE bookUrl = ?2",
                params![toc_url, book_url],
            )
            .map_err(|e| LegadoError::Database(format!("更新 tocUrl 失败: {e}")))?;
        Ok(())
    }

    /// [目录派生字段同步] 单条 UPDATE 同步目录派生字段（P2-1 update_toc_url
    /// 同款局部写器）：目录刷新/换源提交成功后，books 行同步
    /// totalChapterNum / latestChapterTitle（latestChapterTime 可选，仅章数
    /// 增长时写入——对齐上游 updateBookTocInfo 条件分支）。
    ///
    /// 单条 UPDATE 只触碰上述列：不写进度列（B-3 安全），也不回退抓取前
    /// 快照里的其他列（P2-1 丢更新窗口语义）。调用方须在目标事务内使用
    /// （与章节删除/插入同事务，目录行数与派生字段原子一致）。
    pub fn update_toc_derived_fields(
        &self,
        book_url: &str,
        total_chapter_num: i32,
        latest_chapter_title: Option<&str>,
        latest_chapter_time: Option<i64>,
    ) -> LegadoResult<()> {
        let res = match latest_chapter_time {
            Some(latest_time) => self.conn.execute(
                "UPDATE books SET totalChapterNum = ?1, latestChapterTitle = ?2,
                    latestChapterTime = ?3 WHERE bookUrl = ?4",
                params![
                    total_chapter_num,
                    latest_chapter_title,
                    latest_time,
                    book_url
                ],
            ),
            None => self.conn.execute(
                "UPDATE books SET totalChapterNum = ?1, latestChapterTitle = ?2
                    WHERE bookUrl = ?3",
                params![total_chapter_num, latest_chapter_title, book_url],
            ),
        };
        res.map_err(|e| LegadoError::Database(format!("更新目录派生字段失败: {e}")))?;
        Ok(())
    }

    /// [B-3] 进度字段级更新（单条 SQL，不触碰其他列）
    ///
    /// 阅读进度（durChapterIndex/durChapterPos/durChapterTitle/durChapterTime）
    /// 的唯一常规写入口（新书创建经 insert_replace 全列写入除外）：
    /// [`Repository::update`](./trait.Repository.html) 的 UPDATE SET 已结构性
    /// 排除进度列，任何全行快照回写都不得回退进度；进度只经本方法落库
    /// （`update_reading_progress`）。备份恢复的显式覆盖入口见
    /// [`Self::overwrite_progress_for_restore`]。
    pub fn update_progress(
        &self,
        book_url: &str,
        chapter_index: i32,
        chapter_pos: i32,
        chapter_title: Option<&str>,
        chapter_time: i64,
    ) -> LegadoResult<()> {
        self.conn
            .execute(
                "UPDATE books SET durChapterIndex = ?1, durChapterPos = ?2,
                    durChapterTitle = ?3, durChapterTime = ?4 WHERE bookUrl = ?5",
                params![
                    chapter_index,
                    chapter_pos,
                    chapter_title,
                    chapter_time,
                    book_url
                ],
            )
            .map_err(|e| LegadoError::Database(format!("更新阅读进度失败: {e}")))?;
        Ok(())
    }

    /// [批7b 备份恢复] 恢复路径专用：显式覆盖 4 个阅读进度列
    ///
    /// 对齐原版 `Restore.kt:286-288`：备份中的书已存在时执行
    /// `bookDao.update(book)`（Room `@Update` 全列覆盖），备份里的
    /// durChapterIndex/durChapterPos/durChapterTitle/durChapterTime 必须
    /// 原样落库。重构版 [`Repository::update`] 按 [B-3] 结构性排除这 4 列，
    /// 故恢复链在 `insert`（已存在行 → `update`）之后经本方法补写。
    ///
    /// **仅限备份恢复路径调用**：换源/目录刷新/普通全行快照回写仍走
    /// [`Repository::update`]，不得改用本方法——否则 [B-3] 防陈旧快照
    /// 回滚进度的既有语义失效。
    ///
    /// 复用 [`Self::update_progress`] 的单条 SQL（单实现原则），本方法只
    /// 承担「恢复路径可显式覆盖」的语义标记与调用边界。
    pub fn overwrite_progress_for_restore(
        &self,
        book_url: &str,
        chapter_index: i32,
        chapter_pos: i32,
        chapter_title: Option<&str>,
        chapter_time: i64,
    ) -> LegadoResult<()> {
        self.update_progress(
            book_url,
            chapter_index,
            chapter_pos,
            chapter_title,
            chapter_time,
        )
    }

    /// 更新书籍但保留库内原有 readConfig（对齐上游 `BookDao.updatePreservingReadConfig`）
    ///
    /// 上游事务语义：先取库内 readConfig JSON → 执行全行 update → 再写回原 JSON，
    /// 使调用方传入的 readConfig 不会覆盖库内已有配置（如进度相关的听书设置）。
    pub fn update_preserving_read_config(&self, book: &Book) -> LegadoResult<()> {
        // 1. 读取库内当前 readConfig（保持 NULL 状态）
        let saved = self.read_config_json(&book.book_url)?;

        // 2. 全行原地更新（Task#125 P0：改用 update 原地 UPDATE，避免 insert 的
        //    INSERT OR REPLACE 删行触发 chapters ON DELETE CASCADE 清空目录）
        self.update(book)?;

        // 3. 写回原 readConfig，避免被传入值覆盖
        self.conn
            .execute(
                "UPDATE books SET readConfig = ?1 WHERE bookUrl = ?2",
                params![saved, book.book_url],
            )
            .map_err(|e| LegadoError::Database(format!("写回 readConfig 失败: {e}")))?;
        Ok(())
    }

    /// 读取指定书籍的 readConfig 原始 JSON（不存在时返回 None）
    ///
    /// 对应 Kotlin `BookDao.getReadConfigJson()`
    fn read_config_json(&self, book_url: &str) -> LegadoResult<Option<String>> {
        // optional() 已包一层 Option（行不存在），列本身又可为 NULL，故用双层后 flatten
        let json: Option<Option<String>> = self
            .conn
            .query_row(
                "SELECT readConfig FROM books WHERE bookUrl = ?1",
                params![book_url],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| LegadoError::Database(format!("查询 readConfig 失败: {e}")))?;
        Ok(json.flatten())
    }

    /// 直接执行 INSERT OR REPLACE（供 insert/update 的插入分支复用）
    ///
    /// 仅用于「目标 bookUrl 行确定不存在」的场景：此时 REPLACE 至多替换
    /// (name, author) 唯一索引冲突的另一本书，不会删到自身行。
    fn insert_replace(&self, item: &Book) -> LegadoResult<()> {
        let read_config_json = item
            .read_config
            .as_ref()
            .map(|rc| serde_json::to_string(rc).unwrap_or_default());

        self.conn
            .execute(
                "INSERT OR REPLACE INTO books
             (bookUrl, tocUrl, origin, originName, name, author, kind, customTag,
              coverUrl, customCoverUrl, intro, customIntro, charset, type,
              \"group\", latestChapterTitle, latestChapterTime, lastCheckTime,
              lastCheckCount, totalChapterNum, durChapterTitle, durChapterIndex,
              durVolumeIndex, chapterInVolumeIndex, durChapterPos, durChapterTime,
              wordCount, canUpdate, disableReadRecord, \"order\", originOrder, variable,
              readConfig, syncTime, infoHtml, tocHtml, downloadUrls, coverOrigin,
              originBookUrl, isPrivate)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,
                     ?18,?19,?20,?21,?22,?23,?24,?25,?26,?27,?28,?29,?30,?31,?32,?33,
                     ?34,?35,?36,?37,?38,?39,?40)",
                params![
                    item.book_url,
                    item.toc_url,
                    item.origin,
                    item.origin_name,
                    item.name,
                    item.author,
                    item.kind,
                    item.custom_tag,
                    item.cover_url,
                    item.custom_cover_url,
                    item.intro,
                    item.custom_intro,
                    item.charset,
                    item.book_type,
                    item.group,
                    item.latest_chapter_title,
                    item.latest_chapter_time,
                    item.last_check_time,
                    item.last_check_count,
                    item.total_chapter_num,
                    item.dur_chapter_title,
                    item.dur_chapter_index,
                    item.dur_volume_index,
                    item.chapter_in_volume_index,
                    item.dur_chapter_pos,
                    item.dur_chapter_time,
                    item.word_count,
                    item.can_update,
                    // [批35] 书籍级阅读记录开关（bool → SQLite INTEGER）
                    item.disable_read_record,
                    item.order,
                    item.origin_order,
                    item.variable,
                    read_config_json,
                    item.sync_time,
                    item.info_html,
                    item.toc_html,
                    item.download_urls,
                    item.cover_origin,
                    // [P2-8] 当前书源详情页地址（空=未换源，回退 book_url）
                    item.origin_book_url,
                    // [批9a] 私密标记（单本；分组私密另存 book_groups.isPrivate）
                    item.is_private,
                ],
            )
            .map_err(|e| LegadoError::Database(format!("插入失败: {e}")))?;
        Ok(())
    }

    /// 判定 SQLite 约束错误是否为 (name, author) 唯一索引冲突。
    ///
    /// SQLite 约束拒绝消息形态（各版本稳定）：
    /// "UNIQUE constraint failed: <表>.<列>, <表>.<列>"（列按索引定义顺序、
    /// ", " 分隔）。index_books_name_author 冲突实际报告
    /// "UNIQUE constraint failed: books.name, books.author"——端到端测试
    /// test_insert_new_book_rejected_on_name_author_conflict 钉住该格式：
    /// 若实际消息与下述判定不符，该测试会先失败（insert_new_book 退化为
    /// 返回 Err）。
    ///
    /// [2.0.521 增量审查意见 4] 判定要求两列同时命中、且 `books.name` 后
    /// 紧跟列分隔符：只找 "books.name" 子串会把将来新增的 name 前缀列
    /// （如 books.name_verified 自身的唯一约束、或与 author 的复合约束）
    /// 误判为同名冲突。主键 bookUrl 冲突只报 books.bookUrl，不命中，
    /// 照常走 Err 原样上抛、不与同名冲突混淆。
    fn is_name_author_unique_conflict(err_text: &str) -> bool {
        err_text.contains("UNIQUE constraint failed")
            && err_text.contains("books.name,")
            && err_text.contains("books.author")
    }

    /// 新建书籍专用插入：普通 INSERT，绝不替换/删除任何既有行。
    ///
    /// [2.0.521 验收 3.7 | 独立审查意见 2] `add_book` 的新建路径不得再依赖
    /// `insert()`/`update()` 的 INSERT OR REPLACE 兜底：先检查后写入不在同一
    /// 事务，并发窗口内 REPLACE 可能命中二级唯一索引 index_books_name_author
    /// (name, author)，删掉另一 bookUrl 的书行并经外键级联清空其全部章节。
    /// 本方法让唯一索引成为最终仲裁——冲突时数据库直接拒绝插入，既有数据
    /// 分毫不动。`insert()`/`update()` 的通用行为保持不变。
    ///
    /// 返回：`Ok(true)` 插入成功；`Ok(false)` 被 (name, author) 唯一约束
    /// 拒绝（调用方应返回同名同作者冲突提示）；`Err` 其他数据库错误
    /// （如主键 bookUrl 并发碰撞），原样上抛、不与同名冲突混淆。
    pub fn insert_new_book(&self, item: &Book) -> LegadoResult<bool> {
        let read_config_json = item
            .read_config
            .as_ref()
            .map(|rc| serde_json::to_string(rc).unwrap_or_default());

        match self.conn.execute(
            "INSERT INTO books
             (bookUrl, tocUrl, origin, originName, name, author, kind, customTag,
              coverUrl, customCoverUrl, intro, customIntro, charset, type,
              \"group\", latestChapterTitle, latestChapterTime, lastCheckTime,
              lastCheckCount, totalChapterNum, durChapterTitle, durChapterIndex,
              durVolumeIndex, chapterInVolumeIndex, durChapterPos, durChapterTime,
              wordCount, canUpdate, disableReadRecord, \"order\", originOrder, variable,
              readConfig, syncTime, infoHtml, tocHtml, downloadUrls, coverOrigin,
              originBookUrl, isPrivate)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,
                     ?18,?19,?20,?21,?22,?23,?24,?25,?26,?27,?28,?29,?30,?31,?32,?33,
                     ?34,?35,?36,?37,?38,?39,?40)",
            params![
                item.book_url,
                item.toc_url,
                item.origin,
                item.origin_name,
                item.name,
                item.author,
                item.kind,
                item.custom_tag,
                item.cover_url,
                item.custom_cover_url,
                item.intro,
                item.custom_intro,
                item.charset,
                item.book_type,
                item.group,
                item.latest_chapter_title,
                item.latest_chapter_time,
                item.last_check_time,
                item.last_check_count,
                item.total_chapter_num,
                item.dur_chapter_title,
                item.dur_chapter_index,
                item.dur_volume_index,
                item.chapter_in_volume_index,
                item.dur_chapter_pos,
                item.dur_chapter_time,
                item.word_count,
                item.can_update,
                // [批35] 书籍级阅读记录开关（bool → SQLite INTEGER）
                item.disable_read_record,
                item.order,
                item.origin_order,
                item.variable,
                read_config_json,
                item.sync_time,
                item.info_html,
                item.toc_html,
                item.download_urls,
                item.cover_origin,
                // [P2-8] 当前书源详情页地址（空=未换源，回退 book_url）
                item.origin_book_url,
                // [批9a] 私密标记（单本；分组私密另存 book_groups.isPrivate）
                item.is_private,
            ],
        ) {
            Ok(_) => Ok(true),
            Err(e) => {
                // 同名同作者冲突（两列同时命中）返回 Ok(false) 由调用方
                // 给冲突提示；其他约束错误（主键 bookUrl 等）走 Err 原样上抛
                let text = e.to_string();
                if Self::is_name_author_unique_conflict(&text) {
                    return Ok(false);
                }
                Err(LegadoError::Database(format!("插入失败: {e}")))
            }
        }
    }

    /// 同名同作者冲突时：迁移 chapters/相关表的 bookUrl，再替换 books 行（保目录）
    ///
    /// [B9] `book_memos` 也要迁移：该表主键是 `bookUrl`、且**无级联外键**
    /// （原版 `BookMemo.kt:5` 明确无 ForeignKey），旧实现漏迁 → 换 URL 后
    /// 备忘直接变成孤儿行（新 URL 下读不到，旧 URL 已不在书架，备份的
    /// `list_for_bookshelf()` 也取不到）。
    ///
    /// 合并规则：新旧 URL **都有**备忘时按 `updatedAt` 取较新者（对齐
    /// `BookMemoRepository::upsert_if_newer` 语义），不静默丢用户的较新内容。
    fn remap_book_url_preserving_chapters(&self, old_url: &str, item: &Book) -> LegadoResult<()> {
        let new_url = &item.book_url;
        if old_url == new_url {
            // 防御：同 URL 不应进入冲突路径，直接 REPLACE 字段
            return self.insert_replace(item);
        }
        // 临时关闭 FK，避免迁移瞬间外键失败；删除旧行时也不会 CASCADE 清 chapters
        self.conn
            .execute_batch("PRAGMA foreign_keys = OFF;")
            .map_err(|e| LegadoError::Database(format!("关闭外键失败: {e}")))?;
        let result = (|| -> LegadoResult<()> {
            self.conn
                .execute(
                    "UPDATE chapters SET bookUrl = ?1 WHERE bookUrl = ?2",
                    params![new_url, old_url],
                )
                .map_err(|e| LegadoError::Database(format!("迁移 chapters 失败: {e}")))?;
            let _ = self.conn.execute(
                "UPDATE highlights SET bookUrl = ?1 WHERE bookUrl = ?2",
                params![new_url, old_url],
            );
            let _ = self.conn.execute(
                "UPDATE cached_chapters SET book_url = ?1 WHERE book_url = ?2",
                params![new_url, old_url],
            );
            let _ = self.conn.execute(
                "UPDATE download_tasks SET book_url = ?1 WHERE book_url = ?2",
                params![new_url, old_url],
            );
            // [B9] 备忘迁移（主键 bookUrl，无级联外键）
            self.remap_book_memo(old_url, new_url)?;
            self.conn
                .execute("DELETE FROM books WHERE bookUrl = ?1", params![old_url])
                .map_err(|e| LegadoError::Database(format!("删除冲突书籍失败: {e}")))?;
            self.insert_replace(item)?;
            Ok(())
        })();
        self.conn
            .execute_batch("PRAGMA foreign_keys = ON;")
            .map_err(|e| LegadoError::Database(format!("恢复外键失败: {e}")))?;
        result
    }

    /// 把 `book_memos` 的旧 URL 行搬到新 URL（B9）
    ///
    /// - 只有旧行 → 直接改主键；
    /// - 新旧都有 → 按 `updatedAt` 保留较新内容，删旧行；
    /// - 只有新行 → 无需处理。
    fn remap_book_memo(&self, old_url: &str, new_url: &str) -> LegadoResult<()> {
        let old_row: Option<(String, i64)> = self
            .conn
            .query_row(
                "SELECT content, updatedAt FROM book_memos WHERE bookUrl = ?1",
                params![old_url],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .ok();
        let Some((old_content, old_updated_at)) = old_row else {
            return Ok(());
        };
        let new_row: Option<(String, i64)> = self
            .conn
            .query_row(
                "SELECT content, updatedAt FROM book_memos WHERE bookUrl = ?1",
                params![new_url],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .ok();
        match new_row {
            Some((_, new_updated_at)) if new_updated_at >= old_updated_at => {
                // 新行更新（或同龄）：丢弃旧行
                self.conn
                    .execute(
                        "DELETE FROM book_memos WHERE bookUrl = ?1",
                        params![old_url],
                    )
                    .map_err(|e| LegadoError::Database(format!("清理旧备忘失败: {e}")))?;
            }
            _ => {
                // 旧行更新：内容搬到新 URL，再删旧行
                self.conn
                    .execute(
                        "INSERT OR REPLACE INTO book_memos (bookUrl, content, updatedAt)
                         VALUES (?1, ?2, ?3)",
                        params![new_url, old_content, old_updated_at],
                    )
                    .map_err(|e| LegadoError::Database(format!("迁移备忘失败: {e}")))?;
                self.conn
                    .execute(
                        "DELETE FROM book_memos WHERE bookUrl = ?1",
                        params![old_url],
                    )
                    .map_err(|e| LegadoError::Database(format!("清理旧备忘失败: {e}")))?;
            }
        }
        Ok(())
    }

    /// 批量更新书籍排序（对齐原版拖拽排序后 updateBook 持久化 order 字段）
    pub fn update_orders(&self, orders: &[(String, i32)]) -> LegadoResult<()> {
        if orders.is_empty() {
            return Ok(());
        }
        let tx = self
            .conn
            .unchecked_transaction()
            .map_err(|e| LegadoError::Database(format!("开启排序事务失败: {e}")))?;
        {
            let mut stmt = tx
                .prepare(r#"UPDATE books SET "order" = ?1 WHERE bookUrl = ?2"#)
                .map_err(|e| LegadoError::Database(format!("准备排序语句失败: {e}")))?;
            for (book_url, order) in orders {
                stmt.execute(params![order, book_url])
                    .map_err(|e| LegadoError::Database(format!("更新排序失败: {e}")))?;
            }
        }
        tx.commit()
            .map_err(|e| LegadoError::Database(format!("提交排序事务失败: {e}")))?;
        Ok(())
    }
}

impl<'a> Repository<Book> for BookRepository<'a> {
    fn find_all(&self) -> LegadoResult<Vec<Book>> {
        let mut stmt = self
            .conn
            .prepare(
                "SELECT bookUrl, tocUrl, origin, originName, name, author, kind, customTag,
                        coverUrl, customCoverUrl, intro, customIntro, charset, type,
                        \"group\", latestChapterTitle, latestChapterTime, lastCheckTime,
                        lastCheckCount, totalChapterNum, durChapterTitle, durChapterIndex,
                        durVolumeIndex, chapterInVolumeIndex, durChapterPos, durChapterTime,
                        wordCount, canUpdate, \"order\", originOrder, variable, readConfig, syncTime,
                        infoHtml, tocHtml, downloadUrls, coverOrigin, originBookUrl,
                        disableReadRecord, isPrivate
                 FROM books ORDER BY \"order\" ASC",
            )
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;

        let books = stmt
            .query_map([], row_to_book)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(books)
    }

    fn insert(&self, item: &Book) -> LegadoResult<()> {
        // 台账 §5.14-3：根治 INSERT OR REPLACE 重复插入同 bookUrl 时先删旧行
        // 再插新行，触发 chapters ON DELETE CASCADE 级联删除（目录丢失）的隐患。
        // upsert 改为：先按主键判存在——存在则原地全列 UPDATE（不删行、不级联）；
        // 不存在则直接 INSERT OR REPLACE 入库。
        //
        // 注意 books 除主键 bookUrl 外还有二级唯一索引 index_books_name_author
        // (name, author)：主键不存在但 (name,author) 与他书冲突时，必须沿用
        // OR REPLACE 语义替换冲突行（对齐改造前行为）；不能用 OR IGNORE，
        // 否则 INSERT 被静默忽略而行从未创建。此时被替换的是另一 bookUrl 的
        // 旧行，与「同 bookUrl 重复插入不丢自身目录」的修复目标不冲突。
        let exists: bool = self
            .conn
            .query_row(
                "SELECT 1 FROM books WHERE bookUrl = ?1",
                params![item.book_url],
                |_| Ok(true),
            )
            .optional()
            .map_err(|e| LegadoError::Database(format!("查询书籍失败: {e}")))?
            .unwrap_or(false);

        if exists {
            // 行已存在：原地全列 UPDATE，新值覆盖语义与原 INSERT OR REPLACE
            // 一致；UPDATE 不删旧行，不会误触发 chapters 级联删除。
            return self.update(item);
        }
        // D5：二级索引 (name,author) 冲突预检——避免 INSERT OR REPLACE
        // 删掉另一 bookUrl 行并 CASCADE 清空其 chapters。
        if let Some(conflict) = self.find_by_name_author(&item.name, &item.author)? {
            if conflict.book_url != item.book_url {
                self.remap_book_url_preserving_chapters(&conflict.book_url, item)?;
                return Ok(());
            }
        }
        self.insert_replace(item)
    }

    fn update(&self, item: &Book) -> LegadoResult<()> {
        // Task#125 P0：update 改为原地 UPDATE，避免 INSERT OR REPLACE
        // 删除 books 行触发 chapters 的 ON DELETE CASCADE，导致翻章后目录被清空
        //
        // [B-3] 进度列「不回滚」语义：UPDATE SET 结构性排除 4 个阅读进度列
        // （durChapterTitle/durChapterIndex/durChapterPos/durChapterTime）。
        // 全行快照回写（目录页菜单 update_book 持陈旧 Book 对象、换源事务
        // 用抓取前快照）不得把进度打回旧值——进度只经
        // [`Self::update_progress`] 单列更新与新书创建（insert_replace）写入。
        // 对齐上游单列更新先例（P2-1 update_toc_url）。
        // 注意：durVolumeIndex/chapterInVolumeIndex 是目录定位列非进度，保留。
        let read_config_json = item
            .read_config
            .as_ref()
            .map(|rc| serde_json::to_string(rc).unwrap_or_default());

        let affected = self
            .conn
            .execute(
                "UPDATE books SET
                    tocUrl=?1, origin=?2, originName=?3, name=?4, author=?5, kind=?6,
                    customTag=?7, coverUrl=?8, customCoverUrl=?9, intro=?10, customIntro=?11,
                    charset=?12, type=?13, \"group\"=?14, latestChapterTitle=?15,
                    latestChapterTime=?16, lastCheckTime=?17, lastCheckCount=?18,
                    totalChapterNum=?19, durVolumeIndex=?20, chapterInVolumeIndex=?21,
                    wordCount=?22, canUpdate=?23, disableReadRecord=?24, \"order\"=?25,
                    originOrder=?26, variable=?27, readConfig=?28, syncTime=?29,
                    infoHtml=?30, tocHtml=?31, downloadUrls=?32, coverOrigin=?33,
                    originBookUrl=?34, isPrivate=?35
                 WHERE bookUrl=?36",
                params![
                    item.toc_url,
                    item.origin,
                    item.origin_name,
                    item.name,
                    item.author,
                    item.kind,
                    item.custom_tag,
                    item.cover_url,
                    item.custom_cover_url,
                    item.intro,
                    item.custom_intro,
                    item.charset,
                    item.book_type,
                    item.group,
                    item.latest_chapter_title,
                    item.latest_chapter_time,
                    item.last_check_time,
                    item.last_check_count,
                    item.total_chapter_num,
                    item.dur_volume_index,
                    item.chapter_in_volume_index,
                    item.word_count,
                    item.can_update,
                    // [批35] 书籍级阅读记录开关（单列写入口见 set_read_record_disabled）
                    item.disable_read_record,
                    item.order,
                    item.origin_order,
                    item.variable,
                    read_config_json,
                    item.sync_time,
                    item.info_html,
                    item.toc_html,
                    item.download_urls,
                    item.cover_origin,
                    // [P2-8] 当前书源详情页地址（换源事务写入）
                    item.origin_book_url,
                    // [批9a] 私密标记（单列写入口见 set_private/私有批量写）
                    item.is_private,
                    item.book_url,
                ],
            )
            .map_err(|e| LegadoError::Database(format!("更新失败: {e}")))?;

        // 行不存在时退化为插入，保留 upsert 语义（不会误触发级联删除，因为无旧行）。
        // 直接走 insert_replace 而非 self.insert()，与 insert 的 exists 分支互不
        // 回环，彻底切断 insert↔update 互递归（二级唯一索引 index_books_name_author
        // 冲突曾使 OR IGNORE 静默忽略 + UPDATE 零命中同时成立，导致无限递归）。
        if affected == 0 {
            self.insert_replace(item)?;
        }
        Ok(())
    }

    fn delete(&self, id: &str) -> LegadoResult<()> {
        self.delete_by_url(id)
    }
}

/// [步骤 5 第二轮 | 2026-12-27] 删书 + 同事务清理 `book_memos`（FFI 与
/// legado-server 共用的唯一删除编排，禁止各写一份）。
///
/// `book_memos` 表主键为 `bookUrl` 且**无级联外键**（`chapters` 经 FK
/// `ON DELETE CASCADE` 自动清理，见 schema.rs），只删 books 行会残留备注
/// 孤儿行；对齐原版 `BookDao.delete`（`BookDao.kt:368-370,378-382`：
/// `@Transaction` 内逐本 `deleteMemo` + `deleteRows`）。
///
/// 事务边界经 [`crate::connection::in_transaction`]：无外层事务时自开
/// `BEGIN IMMEDIATE`（单本删除路径）；已有外层事务时复用之（批量删除
/// 阶段 3 的整批事务），任一步失败整体回滚。
///
/// **明确不清理**（两基准均保留，契约 §2.2 登记）：highlights（划线高亮）、
/// bookmarks（书签，按书名+作者跨源关联）、book_marks（划线笔记）、
/// readRecord（阅读记录）、book_character_profiles（角色卡）、
/// chapter_reviews（段评）、download_tasks、cached_chapters（在线书缓存；
/// 本地书阅读不产生该表记录，无需清理）。
pub fn delete_book_with_memos(conn: &Connection, book_url: &str) -> LegadoResult<()> {
    crate::connection::in_transaction(conn, "删除书籍", |conn| {
        BookRepository::new(conn).delete_by_url(book_url)?;
        super::book_memo_repository::BookMemoRepository::new(conn).delete(book_url)?;
        Ok(())
    })
}

fn row_to_book(row: &rusqlite::Row<'_>) -> rusqlite::Result<Book> {
    let read_config_str: Option<String> = row.get(31)?;
    let read_config = read_config_str.and_then(|s| serde_json::from_str(&s).ok());

    Ok(Book {
        book_url: row.get(0)?,
        toc_url: row.get(1)?,
        origin: row.get(2)?,
        origin_name: row.get(3)?,
        name: row.get(4)?,
        author: row.get(5)?,
        kind: row.get(6)?,
        custom_tag: row.get(7)?,
        cover_url: row.get(8)?,
        custom_cover_url: row.get(9)?,
        intro: row.get(10)?,
        custom_intro: row.get(11)?,
        charset: row.get(12)?,
        book_type: row.get(13)?,
        group: row.get(14)?,
        latest_chapter_title: row.get(15)?,
        latest_chapter_time: row.get(16)?,
        last_check_time: row.get(17)?,
        last_check_count: row.get(18)?,
        total_chapter_num: row.get(19)?,
        dur_chapter_title: row.get(20)?,
        dur_chapter_index: row.get(21)?,
        dur_volume_index: row.get(22)?,
        chapter_in_volume_index: row.get(23)?,
        dur_chapter_pos: row.get(24)?,
        dur_chapter_time: row.get(25)?,
        word_count: row.get(26)?,
        can_update: row.get(27)?,
        order: row.get(28)?,
        origin_order: row.get(29)?,
        variable: row.get(30)?,
        read_config,
        sync_time: row.get(32)?,
        info_html: row.get(33)?,
        toc_html: row.get(34)?,
        download_urls: row.get(35)?,
        cover_origin: row.get(36)?,
        // [P2-8] 当前书源下该书的详情页地址（换源事务写入；空=回退 book_url）
        origin_book_url: row.get(37)?,
        // [批35] 书籍级阅读记录开关（SELECT 末尾追加，列顺序与旧版兼容）
        disable_read_record: row.get(38)?,
        // [批9a] 私密标记（SELECT 末尾追加）
        is_private: row.get(39)?,
    })
}

#[cfg(test)]
mod tests {
    use super::super::Repository;
    use super::*;

    fn make_book(url: &str, name: &str, author: &str) -> Book {
        Book {
            book_url: url.to_string(),
            name: name.to_string(),
            author: author.to_string(),
            ..Book::default()
        }
    }

    #[test]
    fn test_update_orders_batch() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        repo.insert(&make_book("https://a.com/1", "A", "作者"))
            .unwrap();
        repo.insert(&make_book("https://a.com/2", "B", "作者"))
            .unwrap();
        repo.update_orders(&[("https://a.com/1".into(), 2), ("https://a.com/2".into(), 1)])
            .unwrap();
        let b1 = repo.find_by_url("https://a.com/1").unwrap().unwrap();
        let b2 = repo.find_by_url("https://a.com/2").unwrap().unwrap();
        assert_eq!(b1.order, 2);
        assert_eq!(b2.order, 1);
    }

    #[test]
    fn test_insert_and_find_by_url() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let book = make_book("https://example.com/1", "测试", "作者");
        repo.insert(&book).unwrap();
        let found = repo.find_by_url("https://example.com/1").unwrap();
        assert!(found.is_some());
        let found = found.unwrap();
        assert_eq!(found.name, "测试");
        assert_eq!(found.author, "作者");
    }

    #[test]
    fn test_find_by_url_not_found() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let found = repo.find_by_url("nonexistent").unwrap();
        assert!(found.is_none());
    }

    #[test]
    fn test_find_by_name_author() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let book = make_book("url1", "书名", "作者名");
        repo.insert(&book).unwrap();
        let found = repo.find_by_name_author("书名", "作者名").unwrap();
        assert!(found.is_some());
        assert_eq!(found.unwrap().book_url, "url1");
    }

    #[test]
    fn test_count() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        assert_eq!(repo.count().unwrap(), 0);
        repo.insert(&make_book("u1", "n1", "a1")).unwrap();
        repo.insert(&make_book("u2", "n2", "a2")).unwrap();
        assert_eq!(repo.count().unwrap(), 2);
    }

    #[test]
    fn test_delete_by_url() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        repo.insert(&make_book("u1", "n1", "a1")).unwrap();
        repo.delete_by_url("u1").unwrap();
        assert_eq!(repo.count().unwrap(), 0);
    }

    /// [步骤 5 第二轮 B.1/B.2 | 2026-12-27] `delete_book_with_memos`：
    /// 删书记录同事务删 `book_memos`（对齐参考版 `BookDao.delete` 级联清单），
    /// 高亮/书签/阅读记录保留（这些表无外键级联，两基线均不删）
    #[test]
    fn test_delete_book_with_memos_cleans_memo_preserves_others() {
        use crate::repository::book_memo_repository::BookMemoRepository;

        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        repo.insert(&make_book("u1", "n1", "a1")).unwrap();
        repo.insert(&make_book("u2", "n2", "a2")).unwrap();

        // 铺数据：两书备忘 + u1 的高亮/书签/阅读记录
        conn.execute(
            "INSERT INTO book_memos (bookUrl, content, updatedAt) VALUES ('u1', 'memo1', 1)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO book_memos (bookUrl, content, updatedAt) VALUES ('u2', 'memo2', 2)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO highlights (time, bookUrl, bookName, bookAuthor, chapterIndex,
              chapterPos, chapterPosEnd, chapterName, bookText, style, note)
             VALUES (1, 'u1', 'n1', 'a1', 0, 0, 5, '第1章', '文本', 'style', '')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO bookmarks (bookName, bookAuthor, chapterIndex, chapterPos,
              chapterName, bookText, content, time)
             VALUES ('n1', 'a1', 0, 0, '第1章', '文本', '书签内容', 1)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO readRecord (deviceId, bookName, author, readTime)
             VALUES ('dev', 'n1', 'a1', 100)",
            [],
        )
        .unwrap();

        // 删 u1
        delete_book_with_memos(conn, "u1").unwrap();

        assert!(repo.find_by_url("u1").unwrap().is_none());
        assert!(
            BookMemoRepository::new(conn).get("u1").unwrap().is_none(),
            "u1 备忘应同事务删除"
        );
        assert!(
            BookMemoRepository::new(conn).get("u2").unwrap().is_some(),
            "u2 备忘不受影响"
        );
        let count = |sql: &str| -> i64 { conn.query_row(sql, [], |r| r.get(0)).unwrap() };
        assert_eq!(count("SELECT COUNT(*) FROM highlights"), 1, "高亮应保留");
        assert_eq!(count("SELECT COUNT(*) FROM bookmarks"), 1, "书签应保留");
        assert_eq!(
            count("SELECT COUNT(*) FROM readRecord"),
            1,
            "阅读记录应保留"
        );
    }

    /// [步骤 5 第二轮 B.1] 备忘删除失败 → 整体回滚，书籍行保留
    /// （同事务同成功同失败）
    #[test]
    fn test_delete_book_with_memos_rolls_back_together() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        repo.insert(&make_book("u1", "n1", "a1")).unwrap();
        conn.execute(
            "INSERT INTO book_memos (bookUrl, content, updatedAt) VALUES ('u1', 'memo', 1)",
            [],
        )
        .unwrap();
        // 备忘删除被触发器 ABORT → 事务失败
        conn.execute_batch(
            "CREATE TRIGGER block_memo_delete BEFORE DELETE ON book_memos
             BEGIN SELECT RAISE(ABORT, 'blocked'); END;",
        )
        .unwrap();
        assert!(delete_book_with_memos(conn, "u1").is_err());
        assert!(
            repo.find_by_url("u1").unwrap().is_some(),
            "回滚后书籍行应保留（不允许「书记录已删但备忘残留」中间态）"
        );
    }

    #[test]
    fn test_find_all() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        repo.insert(&make_book("u1", "n1", "a1")).unwrap();
        repo.insert(&make_book("u2", "n2", "a2")).unwrap();
        let all = repo.find_all().unwrap();
        assert_eq!(all.len(), 2);
    }

    #[test]
    fn test_update_upsert() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("u1", "original", "a1");
        repo.insert(&book).unwrap();
        book.name = "updated".to_string();
        repo.update(&book).unwrap();
        let found = repo.find_by_url("u1").unwrap().unwrap();
        assert_eq!(found.name, "updated");
        assert_eq!(repo.count().unwrap(), 1);
    }

    #[test]
    fn test_book_with_read_config() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("u1", "n1", "a1");
        book.read_config = Some(legado_core::models::ReadConfig {
            reverse_toc: true,
            ..legado_core::models::ReadConfig::default()
        });
        repo.insert(&book).unwrap();
        let found = repo.find_by_url("u1").unwrap().unwrap();
        assert!(found.read_config.is_some());
        assert!(found.read_config.unwrap().reverse_toc);
    }

    /// [漫画设置作用域 2026-10-01] updateBook 全行走 `update` 回写：
    /// 书级 readConfig 字段（mangaScrollMode / webtoonSidePaddingDp）round-trip
    /// 不丢失，其他 readConfig 字段保留，进度列按既有「不回滚」语义不被快照覆盖
    #[test]
    fn test_update_roundtrip_preserves_manga_scope_and_progress() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("u1", "n1", "a1");
        book.read_config = Some(legado_core::models::ReadConfig {
            reverse_toc: true,
            daily_chapters: 7,
            manga_scroll_mode: Some(2),
            webtoon_side_padding_dp: Some(20),
            ..legado_core::models::ReadConfig::default()
        });
        repo.insert(&book).unwrap();

        // 进度经单列入口写入（唯一常规写入口）
        repo.update_progress("u1", 3, 15, Some("第三章"), 1_700_000_000_000)
            .unwrap();

        // 整书快照回写（模拟 Flutter updateBook）：更新书级字段 + 书名，
        // 并故意携带陈旧进度值
        let mut snapshot = repo.find_by_url("u1").unwrap().unwrap();
        snapshot.name = "改名".to_string();
        snapshot.read_config.as_mut().unwrap().manga_scroll_mode = Some(3);
        snapshot.dur_chapter_index = 0;
        snapshot.dur_chapter_pos = 0;
        snapshot.dur_chapter_title = Some("第一章".to_string());
        snapshot.dur_chapter_time = 0;
        repo.update(&snapshot).unwrap();

        let found = repo.find_by_url("u1").unwrap().unwrap();
        assert_eq!(found.name, "改名");
        let rc = found.read_config.unwrap();
        // 书级字段回写不丢失（旧实现类型化 ReadConfig 会静默丢弃未知键）
        assert_eq!(rc.manga_scroll_mode, Some(3));
        assert_eq!(rc.webtoon_side_padding_dp, Some(20));
        // 其他 readConfig 字段保留
        assert!(rc.reverse_toc);
        assert_eq!(rc.daily_chapters, 7);
        // 进度列不回滚（update 结构性排除）
        assert_eq!(found.dur_chapter_index, 3);
        assert_eq!(found.dur_chapter_pos, 15);
        assert_eq!(found.dur_chapter_title.as_deref(), Some("第三章"));
        assert_eq!(
            found.dur_chapter_time, 1_700_000_000_000,
            "update 不得用陈旧时间戳回滚进度"
        );
    }

    /// [批32b P2-3] 单键写类型校验：合并结果必须能被 `ReadConfig` 反序列化
    ///
    /// 红→绿：校验缺失时把 `reverseToc` 写成字符串 `"true"` 会落库，随后
    /// `find_by_url` 的整份反序列化失败 → `read_config = None`；校验后拒绝
    /// 写入，DB 原键集不变且读取侧仍可解析。
    #[test]
    fn test_update_read_config_field_rejects_type_mismatch() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("u1", "n1", "a1");
        book.read_config = Some(legado_core::models::ReadConfig {
            reverse_toc: false,
            use_global_audio_skip: true,
            ..legado_core::models::ReadConfig::default()
        });
        repo.insert(&book).unwrap();

        // 类型不符：bool 键写入字符串 → 拒绝，原配置不变
        let err = repo
            .update_read_config_field("u1", "reverseToc", &serde_json::json!("true"))
            .unwrap_err();
        assert!(err.to_string().contains("值类型不符"), "{err}");
        // 类型不符：i32 键写入字符串、Option<i32> 键写入 bool 同样拒绝
        assert!(repo
            .update_read_config_field("u1", "playMode", &serde_json::json!("loud"))
            .is_err());
        assert!(repo
            .update_read_config_field("u1", "pageAnim", &serde_json::json!(true))
            .is_err());

        let raw: String = db
            .connection()
            .query_row(
                "SELECT readConfig FROM books WHERE bookUrl = 'u1'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        let cfg: serde_json::Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(cfg["reverseToc"], serde_json::json!(false));
        assert_eq!(cfg["useGlobalAudioSkip"], serde_json::json!(true));
        assert_eq!(
            cfg["playMode"],
            serde_json::json!(0),
            "失败写入不得覆盖原值"
        );

        // 未被毒化：类型化读取仍成功
        let found = repo.find_by_url("u1").unwrap().unwrap();
        let rc = found.read_config.expect("校验失败后 readConfig 应仍可解析");
        assert!(!rc.reverse_toc);
        assert!(rc.use_global_audio_skip);

        // 合法值照常写入
        repo.update_read_config_field("u1", "reverseToc", &serde_json::json!(true))
            .unwrap();
        assert!(
            repo.find_by_url("u1")
                .unwrap()
                .unwrap()
                .read_config
                .unwrap()
                .reverse_toc
        );
    }

    /// [批7b 备份恢复] `overwrite_progress_for_restore` 显式覆盖 4 个进度列
    /// （供 backup_restore 对齐原版 Restore.kt 全列语义）；普通 update 的
    /// [B-3]「不回滚」语义保持不变
    #[test]
    fn test_overwrite_progress_for_restore() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        repo.insert(&make_book("u1", "n1", "a1")).unwrap();
        repo.update_progress("u1", 3, 15, Some("第三章"), 1_700_000_000_000)
            .unwrap();

        // 恢复路径：备份内进度 0/0/None/0 显式覆盖库内 3/15
        repo.overwrite_progress_for_restore("u1", 0, 0, None, 0)
            .unwrap();
        let found = repo.find_by_url("u1").unwrap().unwrap();
        assert_eq!(found.dur_chapter_index, 0);
        assert_eq!(found.dur_chapter_pos, 0);
        assert_eq!(found.dur_chapter_title, None);
        assert_eq!(found.dur_chapter_time, 0);

        // 常规 update 仍结构性排除进度列（[B-3] 防回滚语义不回归）
        let mut snapshot = found;
        snapshot.name = "改名".to_string();
        snapshot.dur_chapter_index = 9;
        snapshot.dur_chapter_pos = 99;
        snapshot.dur_chapter_title = Some("第九章".to_string());
        snapshot.dur_chapter_time = 9_999_999_999_999;
        repo.update(&snapshot).unwrap();
        let after = repo.find_by_url("u1").unwrap().unwrap();
        assert_eq!(after.name, "改名");
        assert_eq!(after.dur_chapter_index, 0, "update 不得写进度列");
        assert_eq!(after.dur_chapter_pos, 0);
        assert_eq!(after.dur_chapter_title, None);
        assert_eq!(after.dur_chapter_time, 0, "update 不得写进度时间列");
    }

    /// [漫画设置作用域 2026-10-01] 旧数据库 readConfig JSON（无书级键）兼容：
    /// 解析为 None；经 update 回写后不凭空新增书级键，原有字段原样保留
    #[test]
    fn test_update_legacy_read_config_json_without_manga_scope() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let book = make_book("u1", "n1", "a1");
        repo.insert(&book).unwrap();

        // 模拟旧版本落库的 readConfig JSON（仅既有字段）
        db.connection()
            .execute(
                "UPDATE books SET readConfig = ?1 WHERE bookUrl = ?2",
                params![r#"{"reverseToc":true,"dailyChapters":7}"#, "u1"],
            )
            .unwrap();

        let found = repo.find_by_url("u1").unwrap().unwrap();
        let rc = found.read_config.as_ref().unwrap();
        assert!(rc.reverse_toc);
        assert_eq!(rc.daily_chapters, 7);
        assert!(rc.manga_scroll_mode.is_none());
        assert!(rc.webtoon_side_padding_dp.is_none());

        // 旧书快照回写：readConfig 保持旧形态（未覆盖时跳过序列化）
        repo.update(&found).unwrap();
        let raw: String = db
            .connection()
            .query_row(
                "SELECT readConfig FROM books WHERE bookUrl = ?1",
                params!["u1"],
                |row| row.get(0),
            )
            .unwrap();
        assert!(raw.contains("reverseToc"), "raw={raw}");
        assert!(raw.contains("dailyChapters"), "raw={raw}");
        assert!(!raw.contains("mangaScrollMode"), "raw={raw}");
        assert!(!raw.contains("webtoonSidePaddingDp"), "raw={raw}");
    }

    /// [批9a] 批量私密标记：多本命中、不存在的 URL 不计数、空数组返回 0、
    /// 重复 URL 按 SQL IN 去重；私密 URL 列表稳定升序
    #[test]
    fn test_set_private_and_private_book_urls() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        for (url, name) in [("u2", "书2"), ("u1", "书1"), ("u3", "书3")] {
            repo.insert(&make_book(url, name, "作者")).unwrap();
        }

        // 空数组：0，不报错
        assert_eq!(repo.set_private(&[], true).unwrap(), 0);

        // 多本 + 不存在 + 重复 URL：实际更新 2 行（IN 去重）
        let updated = repo
            .set_private(
                &[
                    "u1".to_string(),
                    "u3".to_string(),
                    "u1".to_string(),
                    "missing".to_string(),
                ],
                true,
            )
            .unwrap();
        assert_eq!(updated, 2);
        assert_eq!(
            repo.private_book_urls().unwrap(),
            vec!["u1".to_string(), "u3".to_string()],
            "私密 URL 应按 bookUrl 升序"
        );
        assert!(repo.find_by_url("u1").unwrap().unwrap().is_private);
        assert!(!repo.find_by_url("u2").unwrap().unwrap().is_private);
        assert!(repo.find_by_url("u3").unwrap().unwrap().is_private);

        // 取消标记：命中 1 行，列表随之收缩
        assert_eq!(repo.set_private(&["u3".to_string()], false).unwrap(), 1);
        assert_eq!(repo.private_book_urls().unwrap(), vec!["u1".to_string()]);
        assert!(!repo.find_by_url("u3").unwrap().unwrap().is_private);
    }

    /// [批9a 审查 P3] 大书单按 900 参数分块：950 本全部命中且合计行数正确，
    /// 跨分块重复 URL 不重复计数
    #[test]
    fn test_set_private_chunks_large_batch() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let urls: Vec<String> = (0..950)
            .map(|i| format!("https://chunk.example/book/{i}"))
            .collect();
        for (i, url) in urls.iter().enumerate() {
            repo.insert(&make_book(url, &format!("批量书{i}"), "批9a分块"))
                .unwrap();
        }

        // 末尾追加重复 URL：跨分块重复不应重复计数
        let mut input = urls.clone();
        input.push(urls[0].clone());
        assert_eq!(repo.set_private(&input, true).unwrap(), 950);
        assert_eq!(repo.private_book_urls().unwrap().len(), 950);

        assert_eq!(repo.set_private(&urls, false).unwrap(), 950);
        assert!(repo.private_book_urls().unwrap().is_empty());
    }

    /// [批9a] isPrivate 随整书 insert/update 全列往返，不因旧快照回写丢失
    #[test]
    fn test_book_private_flag_roundtrip_via_update() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("u1", "私密书", "作者");
        book.is_private = true;
        repo.insert(&book).unwrap();
        assert!(repo.find_by_url("u1").unwrap().unwrap().is_private);

        // 快照回写保留私密位
        let mut snapshot = repo.find_by_url("u1").unwrap().unwrap();
        snapshot.name = "改名".to_string();
        repo.update(&snapshot).unwrap();
        assert!(repo.find_by_url("u1").unwrap().unwrap().is_private);

        // 显式取消后回写为 false
        snapshot.is_private = false;
        repo.update(&snapshot).unwrap();
        assert!(!repo.find_by_url("u1").unwrap().unwrap().is_private);
    }

    #[test]
    fn test_update_read_config_field() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("u1", "n1", "a1");
        book.read_config = Some(legado_core::models::ReadConfig {
            reverse_toc: true,
            play_mode: 0,
            ..legado_core::models::ReadConfig::default()
        });
        repo.insert(&book).unwrap();

        // 更新 playMode 字段
        repo.update_read_config_field("u1", "playMode", &serde_json::json!(2))
            .unwrap();

        let found = repo.find_by_url("u1").unwrap().unwrap();
        let rc = found.read_config.unwrap();
        assert_eq!(rc.play_mode, 2);
        // reverse_toc 不受影响
        assert!(rc.reverse_toc);
    }

    #[test]
    fn test_update_audio_play_mode() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let book = make_book("u1", "n1", "a1");
        repo.insert(&book).unwrap();

        repo.update_audio_play_mode("u1", 3).unwrap();

        let found = repo.find_by_url("u1").unwrap().unwrap();
        let rc = found.read_config.unwrap();
        assert_eq!(rc.play_mode, 3);
    }

    /// update_audio_play_speed：仅更新 playSpeed，其他 readConfig 字段不受影响
    #[test]
    fn test_update_audio_play_speed_preserves_other_fields() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("u1", "n1", "a1");
        book.read_config = Some(legado_core::models::ReadConfig {
            reverse_toc: true,
            play_mode: 2,
            ..legado_core::models::ReadConfig::default()
        });
        repo.insert(&book).unwrap();

        repo.update_audio_play_speed("u1", 1.75).unwrap();

        let rc = repo
            .find_by_url("u1")
            .unwrap()
            .unwrap()
            .read_config
            .unwrap();
        assert!((rc.play_speed - 1.75).abs() < f32::EPSILON);
        assert!(rc.reverse_toc);
        assert_eq!(rc.play_mode, 2);
    }

    /// update_audio_play_speed：readConfig 为空时新建对象并预置 useGlobalAudioSkip=true（对齐上游）
    #[test]
    fn test_update_audio_play_speed_creates_config_with_global_skip() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let book = make_book("u1", "n1", "a1");
        assert!(book.read_config.is_none());
        repo.insert(&book).unwrap();

        repo.update_audio_play_speed("u1", 2.0).unwrap();

        let rc = repo
            .find_by_url("u1")
            .unwrap()
            .unwrap()
            .read_config
            .unwrap();
        assert!((rc.play_speed - 2.0).abs() < f32::EPSILON);
        assert!(rc.use_global_audio_skip);
    }

    /// update_preserving_read_config：库内 readConfig 不被传入值覆盖
    #[test]
    fn test_update_preserving_read_config_keeps_db_config() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("u1", "n1", "a1");
        book.read_config = Some(legado_core::models::ReadConfig {
            reverse_toc: true,
            play_speed: 1.5,
            ..legado_core::models::ReadConfig::default()
        });
        repo.insert(&book).unwrap();

        // 传入带不同 readConfig 的更新；其他字段应生效，readConfig 保持库内原值
        let mut updated = book.clone();
        updated.name = "改名".to_string();
        updated.read_config = Some(legado_core::models::ReadConfig {
            reverse_toc: false,
            play_speed: 3.0,
            ..legado_core::models::ReadConfig::default()
        });
        repo.update_preserving_read_config(&updated).unwrap();

        let found = repo.find_by_url("u1").unwrap().unwrap();
        assert_eq!(found.name, "改名");
        let rc = found.read_config.unwrap();
        assert!(rc.reverse_toc);
        assert!((rc.play_speed - 1.5).abs() < f32::EPSILON);
    }

    /// update_preserving_read_config：库内 readConfig 为 NULL 时保持 NULL
    #[test]
    fn test_update_preserving_read_config_keeps_null() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let book = make_book("u1", "n1", "a1");
        repo.insert(&book).unwrap();

        let mut updated = book.clone();
        updated.name = "改名".to_string();
        updated.read_config = Some(legado_core::models::ReadConfig {
            reverse_toc: true,
            ..legado_core::models::ReadConfig::default()
        });
        repo.update_preserving_read_config(&updated).unwrap();

        let found = repo.find_by_url("u1").unwrap().unwrap();
        assert_eq!(found.name, "改名");
        assert!(found.read_config.is_none());
    }

    /// 台账 §5.14-3：重复插入同一 bookUrl 不得触发 chapters 外键级联删除
    /// （原 INSERT OR REPLACE 会删旧行连带清空目录；修复后章节全量保留，
    /// 且新字段值照常覆盖，保留 upsert 语义）
    #[test]
    fn test_reinsert_same_book_url_keeps_chapters() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        let book = make_book("u1", "书名", "作者");
        repo.insert(&book).unwrap();

        // 落库两章关联数据
        let ch_repo = crate::BookChapterRepository::new(conn);
        let chapters: Vec<legado_core::models::BookChapter> = (0..2)
            .map(|i| legado_core::models::BookChapter {
                url: format!("u1/ch{i}"),
                title: format!("第{i}章"),
                book_url: "u1".to_string(),
                base_url: "u1".to_string(),
                index: i,
                ..legado_core::models::BookChapter::default()
            })
            .collect();
        ch_repo.insert_batch(&chapters).unwrap();
        assert_eq!(ch_repo.find_by_book_url("u1").unwrap().len(), 2);

        // 重复插入同一 bookUrl（字段变更）
        let mut rebook = book.clone();
        rebook.name = "新书名".to_string();
        repo.insert(&rebook).unwrap();

        // 书籍仅一本，新字段值覆盖生效（upsert 语义保留）
        assert_eq!(repo.count().unwrap(), 1);
        assert_eq!(repo.find_by_url("u1").unwrap().unwrap().name, "新书名");

        // 关键：章节关联数据未丢失
        assert_eq!(
            ch_repo.find_by_book_url("u1").unwrap().len(),
            2,
            "重复插入不得触发 chapters 外键级联删除"
        );
    }

    /// D5 / §5.14-10：同名同作者不同 bookUrl 插入时预检迁移，目录不丢
    #[test]
    fn test_insert_name_author_conflict_keeps_chapters() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        let book = make_book("https://old.example/book", "同名书", "同作者");
        repo.insert(&book).unwrap();

        let ch_repo = crate::BookChapterRepository::new(conn);
        let chapters: Vec<legado_core::models::BookChapter> = (0..2)
            .map(|i| legado_core::models::BookChapter {
                url: format!("old/ch{i}"),
                title: format!("第{i}章"),
                book_url: "https://old.example/book".to_string(),
                base_url: "https://old.example/book".to_string(),
                index: i,
                ..legado_core::models::BookChapter::default()
            })
            .collect();
        ch_repo.insert_batch(&chapters).unwrap();
        assert_eq!(
            ch_repo
                .find_by_book_url("https://old.example/book")
                .unwrap()
                .len(),
            2
        );

        let replacement = make_book("https://new.example/book", "同名书", "同作者");
        repo.insert(&replacement).unwrap();

        assert_eq!(repo.count().unwrap(), 1);
        assert!(repo
            .find_by_url("https://old.example/book")
            .unwrap()
            .is_none());
        assert!(repo
            .find_by_url("https://new.example/book")
            .unwrap()
            .is_some());
        assert_eq!(
            ch_repo
                .find_by_book_url("https://new.example/book")
                .unwrap()
                .len(),
            2,
            "name+author 冲突预检必须保留 chapters"
        );
    }

    /// [2.0.521 验收 3.7 | 独立审查意见 2] DB 层兜底：已存在同名同作者的书时，
    /// `insert_new_book` 的普通 INSERT 必须被唯一索引 index_books_name_author
    /// 拒绝（返回 Ok(false)），原书及其章节完好、新地址未入库——先检查后写入
    /// 不在同一事务，并发窗口内也绝不发生 REPLACE 删行 + 章节级联清空。
    ///
    /// [2.0.521 增量审查意见 4] 本测试同时钉住 SQLite 实际消息格式与判定
    /// 的一致性：is_name_author_unique_conflict 要求 "books.name," 与
    /// "books.author" 同时命中，若实际报告格式变化，Ok(false) 断言会先失败。
    #[test]
    fn test_insert_new_book_rejected_on_name_author_conflict() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        repo.insert(&make_book("https://old.example/book", "同名书", "同作者"))
            .unwrap();

        let ch_repo = crate::BookChapterRepository::new(conn);
        let chapters: Vec<legado_core::models::BookChapter> = (0..3)
            .map(|i| legado_core::models::BookChapter {
                url: format!("old/ch{i}"),
                title: format!("第{i}章"),
                book_url: "https://old.example/book".to_string(),
                base_url: "https://old.example/book".to_string(),
                index: i,
                ..legado_core::models::BookChapter::default()
            })
            .collect();
        ch_repo.insert_batch(&chapters).unwrap();

        // 同名同作者、不同地址：普通 INSERT 必须被数据库拒绝（Ok(false)），
        // 不得经 INSERT OR REPLACE 路径删除旧行
        let dup = make_book("https://new.example/book", "同名书", "同作者");
        let inserted = repo.insert_new_book(&dup).unwrap();
        assert!(
            !inserted,
            "同名同作者的直接插入应被唯一索引拒绝（Ok(false)）"
        );

        // 原书与其 3 章完好，新地址未入库
        assert!(repo
            .find_by_url("https://old.example/book")
            .unwrap()
            .is_some());
        assert!(repo
            .find_by_url("https://new.example/book")
            .unwrap()
            .is_none());
        assert_eq!(repo.count().unwrap(), 1);
        assert_eq!(
            ch_repo
                .find_by_book_url("https://old.example/book")
                .unwrap()
                .len(),
            3,
            "被拒绝的插入不得触碰原书章节"
        );
    }

    /// [2.0.521 验收 3.7 | 独立审查意见 2] 无冲突时 `insert_new_book`
    /// 正常入库（add_book 新建路径的 happy path）
    #[test]
    fn test_insert_new_book_ok_without_conflict() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        repo.insert(&make_book("https://a.example/1", "书名A", "作者"))
            .unwrap();
        let inserted = repo
            .insert_new_book(&make_book("https://b.example/2", "书名B", "作者"))
            .unwrap();
        assert!(inserted, "无冲突的新建应成功入库");
        assert_eq!(repo.count().unwrap(), 2);
        assert!(repo.find_by_url("https://b.example/2").unwrap().is_some());
    }

    /// [2.0.521 增量审查意见 4] 冲突判定 helper 单测：命中本索引实际报告
    /// 格式；主键冲突、name 前缀列自身约束、name 前缀列与 author 复合约束、
    /// 非约束错误等近似消息一律不得误判为同名同作者冲突
    #[test]
    fn test_is_name_author_unique_conflict_matching() {
        // 本索引（index_books_name_author ON books(name, author)）实际报告
        // 格式：列按索引定义顺序、", " 分隔
        assert!(BookRepository::is_name_author_unique_conflict(
            "UNIQUE constraint failed: books.name, books.author"
        ));
        // rusqlite 可能带包装串展示原始消息：判定基于子串，包装不影响命中
        assert!(BookRepository::is_name_author_unique_conflict(
            r#"Error { code: 2067, message: "UNIQUE constraint failed: books.name, books.author" }"#
        ));
        // 主键冲突：只报 bookUrl
        assert!(!BookRepository::is_name_author_unique_conflict(
            "UNIQUE constraint failed: books.bookUrl"
        ));
        // 将来 name 前缀列自身的唯一约束：books.name 只是其子串，不得误判
        assert!(!BookRepository::is_name_author_unique_conflict(
            "UNIQUE constraint failed: books.name_verified"
        ));
        // name 前缀列与 author 的复合唯一约束：books.name 后无列分隔符，
        // 不得误判
        assert!(!BookRepository::is_name_author_unique_conflict(
            "UNIQUE constraint failed: books.name_verified, books.author"
        ));
        // 非约束类错误
        assert!(!BookRepository::is_name_author_unique_conflict(
            "no such column: books.namex"
        ));
    }

    /// [B9] 同名同作者换 URL 时 `book_memos` 必须跟着迁移（无级联外键，
    /// 漏迁会变孤儿行：新 URL 读不到、旧 URL 已不在书架）。
    #[test]
    fn test_insert_name_author_conflict_migrates_book_memo() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        let memo_repo = crate::BookMemoRepository::new(conn);

        let old_url = "https://old.example/memo";
        let new_url = "https://new.example/memo";
        repo.insert(&make_book(old_url, "备忘书", "作者")).unwrap();
        memo_repo
            .upsert(&crate::BookMemo {
                book_url: old_url.to_string(),
                content: "旧源备忘内容".to_string(),
                updated_at: 1000,
            })
            .unwrap();

        repo.insert(&make_book(new_url, "备忘书", "作者")).unwrap();

        assert!(
            memo_repo.get(old_url).unwrap().is_none(),
            "旧 URL 的备忘行应被清理，不留孤儿"
        );
        let migrated = memo_repo.get(new_url).unwrap().expect("备忘应迁到新 URL");
        assert_eq!(migrated.content, "旧源备忘内容");
        assert_eq!(migrated.updated_at, 1000);
    }

    /// [B9] 新旧 URL 都有备忘时按 updatedAt 取较新者（不静默丢新内容）
    #[test]
    fn test_insert_name_author_conflict_merges_memo_by_updated_at() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        let memo_repo = crate::BookMemoRepository::new(conn);

        let old_url = "https://old2.example/memo";
        let new_url = "https://new2.example/memo";
        repo.insert(&make_book(old_url, "备忘书2", "作者")).unwrap();
        // 旧行较新 → 应胜出
        memo_repo
            .upsert(&crate::BookMemo {
                book_url: old_url.to_string(),
                content: "旧但较新".to_string(),
                updated_at: 5000,
            })
            .unwrap();
        memo_repo
            .upsert(&crate::BookMemo {
                book_url: new_url.to_string(),
                content: "新但较旧".to_string(),
                updated_at: 1000,
            })
            .unwrap();

        repo.insert(&make_book(new_url, "备忘书2", "作者")).unwrap();

        let merged = memo_repo.get(new_url).unwrap().expect("应有合并后的备忘");
        assert_eq!(merged.content, "旧但较新", "按 updatedAt 取较新者");
        assert!(memo_repo.get(old_url).unwrap().is_none());
    }

    /// [B9] 新 URL 的备忘更新时保留新内容（旧行丢弃，不回退）
    #[test]
    fn test_insert_name_author_conflict_keeps_newer_target_memo() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = BookRepository::new(conn);
        let memo_repo = crate::BookMemoRepository::new(conn);

        let old_url = "https://old3.example/memo";
        let new_url = "https://new3.example/memo";
        repo.insert(&make_book(old_url, "备忘书3", "作者")).unwrap();
        memo_repo
            .upsert(&crate::BookMemo {
                book_url: old_url.to_string(),
                content: "旧且较旧".to_string(),
                updated_at: 100,
            })
            .unwrap();
        memo_repo
            .upsert(&crate::BookMemo {
                book_url: new_url.to_string(),
                content: "新且较新".to_string(),
                updated_at: 9000,
            })
            .unwrap();

        repo.insert(&make_book(new_url, "备忘书3", "作者")).unwrap();

        let kept = memo_repo.get(new_url).unwrap().expect("应有备忘");
        assert_eq!(kept.content, "新且较新", "目标行更新时不得被旧行覆盖");
        assert!(memo_repo.get(old_url).unwrap().is_none());
    }

    /// P2-1：自愈回写用单列 update_toc_url —— 只改 tocUrl，其它列
    /// （并发写入的进度列 durChapterIndex 等）保持并发写入后的值。
    /// 对照旧路径（全行 update 写回抓取前快照）：并发写入的 7 会被快照
    /// 里的 0 覆盖（丢更新），本方法不会。
    #[test]
    fn test_update_toc_url_only_touches_toc_url() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());
        let mut book = make_book("https://p21.example/b/1", "P2-1 测试书", "作者");
        book.toc_url = "https://p21.example/toc/old".to_string();
        book.variable = Some(r#"{"custom":"user-val"}"#.to_string());
        repo.insert(&book).unwrap();

        // 模拟「读取快照 → 两次网络抓取」期间发生的并发进度写入
        // （如阅读进度线程写 durChapterIndex；全行 update 会把它覆盖回 0）
        db.connection()
            .execute(
                "UPDATE books SET durChapterIndex = ?1 WHERE bookUrl = ?2",
                params![7, "https://p21.example/b/1"],
            )
            .unwrap();

        // 自愈回写：单列更新 tocUrl
        repo.update_toc_url("https://p21.example/b/1", "https://p21.example/toc/new")
            .unwrap();

        let found = repo
            .find_by_url("https://p21.example/b/1")
            .unwrap()
            .unwrap();
        assert_eq!(found.toc_url, "https://p21.example/toc/new");
        // 并发写入的进度列未被全行快照覆盖
        assert_eq!(
            found.dur_chapter_index, 7,
            "单列更新不得覆盖并发写入的进度列"
        );
        // 其它列保持
        assert_eq!(found.name, "P2-1 测试书");
        assert_eq!(found.variable.as_deref(), Some(r#"{"custom":"user-val"}"#));
    }

    /// [批31] 按 origin 聚合书架书籍数：
    /// - 多源分别计数；
    /// - 零本书的源不出现在结果中（调用方按缺键回落 0）；
    /// - notShelf 临时书不计；
    /// - Kotlin local 位（256）与 Rust local 位（4096）不计。
    #[test]
    fn test_count_bookshelf_books_by_origin_filters_and_groups() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = BookRepository::new(db.connection());

        let mut a1 = make_book("https://a.example/1", "A1", "作者");
        a1.origin = "https://src-a.example".into();
        a1.book_type = 8; // text
        let mut a2 = make_book("https://a.example/2", "A2", "作者");
        a2.origin = "https://src-a.example".into();
        a2.book_type = 8;
        let mut b1 = make_book("https://b.example/1", "B1", "作者");
        b1.origin = "https://src-b.example".into();
        b1.book_type = 8;
        // 搜索页临时书（notShelf 位 1024）——不计
        let mut temp = make_book("https://a.example/temp", "临时", "作者");
        temp.origin = "https://src-a.example".into();
        temp.book_type = 8 | 1024;
        // 原版本地书（text|local=264）——不计
        let mut local_kotlin = make_book("/books/local.txt", "本地", "作者");
        local_kotlin.origin = "loc_book".into();
        local_kotlin.book_type = 8 | 256;
        // 本仓库 Rust 域本地书（text|local=4104）——不计
        let mut local_rust = make_book("/books/local2.txt", "本地2", "作者");
        local_rust.origin = "loc_book".into();
        local_rust.book_type = 8 | 4096;
        // 书架书但 origin 无对应书源（如已删源）——计数照常返回，调用方按 URL 查不到即忽略
        let mut orphan = make_book("https://c.example/1", "C1", "作者");
        orphan.origin = "https://gone-source.example".into();
        orphan.book_type = 8;

        for b in [&a1, &a2, &b1, &temp, &local_kotlin, &local_rust, &orphan] {
            repo.insert(b).unwrap();
        }

        let counts = repo.count_bookshelf_books_by_origin().unwrap();
        assert_eq!(
            counts,
            vec![
                ("https://src-a.example".to_string(), 2),
                ("https://gone-source.example".to_string(), 1),
                ("https://src-b.example".to_string(), 1),
            ],
            "多源分组 + 过滤 notShelf/local 后按 count 降序、origin 升序"
        );

        // 零本：新增一个无书的源不会出现在聚合结果中
        assert!(
            !counts.iter().any(|(o, _)| o == "https://src-zero.example"),
            "零本书的源不应出现在聚合结果"
        );
    }
}
