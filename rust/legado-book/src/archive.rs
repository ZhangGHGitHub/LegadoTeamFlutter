//! 压缩包导入模块
//!
//! 支持 ZIP/RAR/7z 格式压缩包中书籍文件的识别与提取。
//! 对应 Kotlin 原版 `ArchiveUtils` + `LocalBook.importArchiveFile` 逻辑。
//!
//! 处理流程：
//! 1. 打开压缩包（ZIP 使用 `zip` crate；RAR 使用纯 Rust `rars` crate，全平台
//!    统一支持 RAR 1.3–7/加密/固实，见批6a；7z 使用 `sevenz-rust2`；7z 打开前
//!    先做 32 字节签名头预检，见 §2.34 批24b）
//! 2. 遍历压缩包条目，筛选书籍文件（.txt/.epub/.mobi/.pdf/.umd/.azw3/.azw）
//! 3. 提取书籍文件到指定输出目录。**同包同名 basename 口径按格式区分**
//!    （§2.34 批32b 登记）：7z 按文件序去重命名（`novel.txt` / `novel_2.txt`，
//!    list 与 import 同一命名）；zip/rar 保持原实现语义——同包同名 basename
//!    后者覆盖前者（list 也按条目原样返回重复名，不做去重）。
//! 4. 返回提取后的文件路径列表
//!
//! 落位（`.part` → 最终输出）由 [`land_pending_files`] 统一处理：成功才覆盖
//! 既有输出（Windows 先备份后删除），任一失败清理**全部**剩余 `.part` 并
//! 回滚已落位项（批32b P2-1）。

use std::collections::{HashMap, HashSet, VecDeque};
use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

use legado_core::{LegadoError, LegadoResult};

/// 支持的书籍文件扩展名列表
const BOOK_EXTENSIONS: &[&str] = &[".txt", ".epub", ".mobi", ".pdf", ".umd", ".azw3", ".azw"];

/// 判断文件名是否为支持的书籍格式
fn is_book_file(name: &str) -> bool {
    let lower = name.to_lowercase();
    BOOK_EXTENSIONS.iter().any(|ext| lower.ends_with(ext))
}

/// 从文件名中提取基础名称（去除路径前缀）
fn file_base_name(name: &str) -> &str {
    // 压缩包内路径可能使用 / 或 \ 分隔
    name.rsplit(['/', '\\']).next().unwrap_or(name)
}

/// 导入 ZIP 压缩包中的书籍文件
///
/// # 参数
/// - `zip_path`: ZIP 文件路径
/// - `output_dir`: 提取目标目录
///
/// # 返回
/// 提取的书籍文件路径列表
///
/// [批32] 与 7z 同口径限额（fail-closed）：输入 ≤512 MiB、条目数 ≤10000、
/// 单条目 ≤256 MiB、解压总量 ≤512 MiB；声明值与**实际读取字节**双重计数
/// （不信任声明）；任一条目名不安全（路径穿越/绝对路径/盘符/空字节）整包
/// 拒绝；先写 `.part`，整包成功后才落位，失败清理全部临时文件。
pub fn import_zip_file(zip_path: &str, output_dir: &str) -> LegadoResult<Vec<String>> {
    import_zip_file_with_limits(zip_path, output_dir, &ArchiveLimits::default())
}

/// 删除待落位的临时 `.part` 文件（zip/rar 解压期失败回滚）
fn remove_part_files(pending: &[(PathBuf, PathBuf)]) {
    for (temp, _) in pending {
        let _ = fs::remove_file(temp);
    }
}

/// Windows 覆盖既有输出时的备份路径（与输出同目录，避免跨卷 rename）
#[cfg(windows)]
fn backup_path_for(out_path: &Path, seq: usize) -> PathBuf {
    let name = out_path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    out_path.with_file_name(format!(".legado_bak_{seq}.{name}.bak"))
}

/// 落位失败回滚：删除 `pending` 传入切片的全部临时 `.part`，并把已落位项
/// 恢复为导入前状态（Windows 有备份则 rename 回既有文件，否则删除本次新文件）
///
/// [批32b P2-1] 目录/符号链接等非常规目标在所有平台落位前已拒绝、不会进入
/// `landed`，因此这里只处理常规文件；恢复失败仅告警，不改变返回的首个错误。
fn rollback_landed(landed: Vec<(PathBuf, Option<PathBuf>)>, pending: &[(PathBuf, PathBuf)]) {
    for (temp, _) in pending {
        let _ = fs::remove_file(temp);
    }
    for (out_path, backup) in landed.into_iter().rev() {
        let _ = fs::remove_file(&out_path);
        if let Some(backup) = backup {
            if let Err(e) = fs::rename(&backup, &out_path) {
                eprintln!("压缩包导入: 恢复既有输出失败 [{}]: {e}", out_path.display());
            }
        }
    }
}

/// 把临时 `.part` 逐个落位为最终输出（zip/rar/7z 共用）
///
/// 语义（[批32b P2-1] 统一三格式）：
/// - **成功**：返回按 `pending` 顺序的最终输出路径；Windows 覆盖既有目标时
///   先 rename 到备份名，全部落位成功后才删除备份。
/// - **失败**：清理 `pending` 中**全部剩余**临时文件（旧实现消费式迭代只删
///   当前 temp，剩余 `.part` 残留），并回滚已落位项——Windows 恢复备份，其他
///   平台删除本次新写入的文件（POSIX rename 原子替换，失败时既有目标本就
///   未被触碰）。既有输出文件不会因落位失败而丢失。
/// - 既有目标不是常规文件（目录/符号链接等）一律拒绝，不移动/删除用户数据
///   （全平台落位前显式判定，不依赖目标文件系统的 rename 失败语义）。
fn land_pending_files(pending: Vec<(PathBuf, PathBuf)>, label: &str) -> LegadoResult<Vec<String>> {
    let mut landed: Vec<(PathBuf, Option<PathBuf>)> = Vec::with_capacity(pending.len());
    for (index, (temp, out_path)) in pending.iter().enumerate() {
        // 既有目标必须是常规文件才允许覆盖：目录/符号链接等非常规目标一律在
        // 落位前拒绝并回滚，不移动/删除用户数据。
        //
        // 预检必须在**所有平台**执行（Linux CI 红 → 绿修复）：POSIX 上 rename(2)
        // 对目录目标虽会以 EISDIR 失败，但对符号链接会静默替换链接本身，且错误
        // 文案与 Windows 不一致；只有显式 symlink_metadata 才能得到确定、跨平台
        // 一致的「非常规目标」语义。`NotFound` 表示新增输出。
        match fs::symlink_metadata(out_path) {
            Ok(meta) if meta.is_file() => {}
            Ok(_) => {
                rollback_landed(landed, &pending[index..]);
                return Err(LegadoError::BookParse(format!(
                    "覆盖既有{label}输出文件失败 [{}]: 目标不是常规文件",
                    out_path.display()
                )));
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => {
                rollback_landed(landed, &pending[index..]);
                return Err(LegadoError::BookParse(format!(
                    "覆盖既有{label}输出文件失败 [{}]: {e}",
                    out_path.display()
                )));
            }
        }

        // Windows rename 不覆盖既有目标：先改名到备份，失败可恢复
        #[cfg(windows)]
        let backup = if out_path.exists() {
            let backup_path = backup_path_for(out_path, index);
            if let Err(e) = fs::rename(out_path, &backup_path) {
                rollback_landed(landed, &pending[index..]);
                return Err(LegadoError::BookParse(format!(
                    "覆盖既有{label}输出文件失败 [{}]: {e}",
                    out_path.display()
                )));
            }
            Some(backup_path)
        } else {
            None
        };
        #[cfg(not(windows))]
        let backup: Option<PathBuf> = None;

        if let Err(e) = fs::rename(temp, out_path) {
            // 本项旧输出已被移走时先原地恢复，避免回滚栈把「无新文件」当新增删除
            if let Some(backup) = backup {
                let _ = fs::rename(&backup, out_path);
            }
            rollback_landed(landed, &pending[index..]);
            return Err(LegadoError::BookParse(format!(
                "写入{label}输出文件失败 [{}]: {e}",
                out_path.display()
            )));
        }
        landed.push((out_path.clone(), backup));
    }

    // 全部落位成功后才删除备份（删除失败只留下隐藏备份文件，不影响结果）
    for (_, backup) in landed {
        if let Some(backup) = backup {
            if let Err(e) = fs::remove_file(&backup) {
                eprintln!(
                    "压缩包导入: 删除既有输出备份失败 [{}]: {e}",
                    backup.display()
                );
            }
        }
    }

    Ok(pending
        .into_iter()
        .map(|(_, out_path)| out_path.to_string_lossy().to_string())
        .collect())
}

/// ZIP 包声明面预检：条目数 / 条目名路径安全 / 单条目声明大小 / 声明总量
///
/// 声明值只用于**快速失败**，实际解压字节仍由调用方逐条目计数（不信任声明，
/// 对齐 7z 的 declared + actual 双计数口径）。
fn check_zip_declared_limits(
    archive: &mut zip::ZipArchive<File>,
    limits: &ArchiveLimits,
) -> LegadoResult<()> {
    if archive.len() > limits.max_entries {
        return Err(LegadoError::BookParse(format!(
            "ZIP 条目数超限（{}，上限 {}）",
            archive.len(),
            limits.max_entries
        )));
    }
    let mut total_declared: u64 = 0;
    for i in 0..archive.len() {
        let entry = archive
            .by_index(i)
            .map_err(|e| LegadoError::BookParse(format!("读取ZIP条目失败: {e}")))?;
        // [批43 | zip 9] `name()` 返回 `ZipResult<Cow<'_, str>>`（含 CP437 回退）。
        // 本函数是列表与导入共用的结构预检，条目名不可解码按 fail-closed 处理：
        // 放行会让「逐条名校验」失去完整性保证，也让声明大小统计漏掉该条目。
        let name = entry
            .name()
            .map_err(|e| LegadoError::BookParse(format!("ZIP 条目名解码失败（条目 #{i}）: {e}")))?;
        validate_archive_entry_name(&name, "ZIP")?;
        if entry.is_dir() {
            continue;
        }
        if entry.size() > limits.max_entry_size {
            return Err(LegadoError::BookParse(format!(
                "ZIP 单条目过大 [{0}]（{1} 字节，上限 {2} 字节）",
                name,
                entry.size(),
                limits.max_entry_size
            )));
        }
        total_declared = total_declared.saturating_add(entry.size());
        if total_declared > limits.max_total_size {
            return Err(LegadoError::BookParse(format!(
                "ZIP 解压总量超限（声明合计超过 {} 字节）",
                limits.max_total_size
            )));
        }
    }
    Ok(())
}

fn import_zip_file_with_limits(
    zip_path: &str,
    output_dir: &str,
    limits: &ArchiveLimits,
) -> LegadoResult<Vec<String>> {
    precheck_archive_input_size(zip_path, limits, "ZIP")?;
    let file = File::open(zip_path)
        .map_err(|e| LegadoError::BookParse(format!("无法打开ZIP文件: {e}")))?;

    let mut archive = zip::ZipArchive::new(file)
        .map_err(|e| LegadoError::BookParse(format!("ZIP文件解析失败: {e}")))?;
    check_zip_declared_limits(&mut archive, limits)?;

    // 确保输出目录存在
    fs::create_dir_all(output_dir)?;

    let entry_count = archive.len();
    let mut pending: Vec<(PathBuf, PathBuf)> = Vec::new();
    let mut total_read: u64 = 0;
    let mut chunk = [0u8; 64 * 1024];

    for i in 0..entry_count {
        let mut entry = match archive.by_index(i) {
            Ok(entry) => entry,
            Err(e) => {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!("读取ZIP条目失败: {e}")));
            }
        };

        // 跳过目录
        if entry.is_dir() {
            continue;
        }

        // [批43 | zip 9] 解压路径：条目名不可解码按 fail-closed 中止整包，
        // 并沿用本循环的错误清理语义（删除本批已写出的 .part 文件）。
        let entry_name = match entry.name() {
            Ok(name) => name.into_owned(),
            Err(e) => {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "ZIP 条目名解码失败（条目 #{i}）: {e}"
                )));
            }
        };
        let base_name = file_base_name(&entry_name);

        // 跳过隐藏文件
        if base_name.starts_with('.') {
            continue;
        }

        // 仅提取书籍文件
        if !is_book_file(base_name) {
            continue;
        }

        // 构造输出路径（使用基础文件名避免路径穿越；条目名已整包校验）
        let out_path = match safe_output_path(output_dir, base_name) {
            Ok(path) => path,
            Err(e) => {
                remove_part_files(&pending);
                return Err(e);
            }
        };
        // 临时名带条目序号：解压期间互不覆盖，整包成功后再统一 rename
        let temp_path = out_path.with_file_name(format!(".legado_zip_{i}.{base_name}.part"));
        let _ = fs::remove_file(&temp_path);
        let mut out_file = match File::create(&temp_path) {
            Ok(file) => file,
            Err(e) => {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "创建ZIP输出文件失败 [{base_name}]: {e}"
                )));
            }
        };
        pending.push((temp_path, out_path));

        let mut entry_read: u64 = 0;
        loop {
            let n = match entry.read(&mut chunk) {
                Ok(n) => n,
                Err(e) => {
                    remove_part_files(&pending);
                    return Err(LegadoError::BookParse(format!(
                        "解压文件失败 [{base_name}]: {e}（文件可能损坏或 CRC 校验失败）"
                    )));
                }
            };
            if n == 0 {
                break;
            }
            entry_read = entry_read.saturating_add(n as u64);
            total_read = total_read.saturating_add(n as u64);
            if entry_read > limits.max_entry_size {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "ZIP 单条目超限 [{base_name}]（超过 {} 字节）",
                    limits.max_entry_size
                )));
            }
            if total_read > limits.max_total_size {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "ZIP 解压总量超限（超过 {} 字节）",
                    limits.max_total_size
                )));
            }
            if let Err(e) = out_file.write_all(&chunk[..n]) {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "写入ZIP输出文件失败 [{base_name}]: {e}"
                )));
            }
        }
        if let Err(e) = out_file.flush() {
            remove_part_files(&pending);
            return Err(LegadoError::BookParse(format!(
                "写入ZIP输出文件失败 [{base_name}]: {e}"
            )));
        }
        // 声明大小与实际读取不一致 = 读取不完整（截断/声明伪造），fail-closed
        if entry_read != entry.size() {
            remove_part_files(&pending);
            return Err(LegadoError::BookParse(format!(
                "ZIP 条目读取不完整 [{base_name}]（声明 {} 字节，实际读取 {entry_read} 字节）",
                entry.size()
            )));
        }
    }

    // 整包读取成功后再落位（失败清理全部 `.part` 并回滚，既有输出不被丢弃；
    // 批32b P2-1 起由 `land_pending_files` 统一处理）
    land_pending_files(pending, "ZIP")
}

/// 导入 RAR 压缩包中的书籍文件
///
/// # 参数
/// - `rar_path`: RAR 文件路径
/// - `output_dir`: 提取目标目录
/// - `password`: 可选密码（用于加密 RAR 文件）
///
/// # 返回
/// 提取的书籍文件路径列表
///
/// [批32] 与 7z/zip 同口径限额（fail-closed）：输入 ≤512 MiB、条目数
/// ≤10000、单条目 ≤256 MiB、解压总量 ≤512 MiB；声明大小与实际读取字节
/// 双重计数；条目名路径安全整包校验；先写 `.part`，成功后才落位，
/// 失败清理临时文件。
///
/// [批6a | 2026-12-26] 全平台（含 Android/iOS）统一走纯 Rust `rars` 解压
/// （RAR 1.3–7，支持固实与加密），解除原 `unrar` 平台条件桩；分卷 RAR 与
/// RAR5 重定向条目（符号链接等）明确拒绝/跳过。
pub fn import_rar_file(
    rar_path: &str,
    output_dir: &str,
    password: Option<&str>,
) -> LegadoResult<Vec<String>> {
    import_rar_file_with_limits(rar_path, output_dir, password, &ArchiveLimits::default())
}

fn import_rar_file_with_limits(
    rar_path: &str,
    output_dir: &str,
    password: Option<&str>,
    limits: &ArchiveLimits,
) -> LegadoResult<Vec<String>> {
    let archive = open_rar_archive(rar_path, password, limits)?;
    let planned = plan_rar_book_entries(&archive, limits)?;

    // 确保输出目录存在
    fs::create_dir_all(output_dir)?;

    let mut pending: Vec<(PathBuf, PathBuf)> = Vec::new();
    let mut total_read: u64 = 0;
    let mut chunk = [0u8; 64 * 1024];

    for (seq, entry) in planned.iter().enumerate() {
        let out_path = match safe_output_path(output_dir, &entry.base_name) {
            Ok(path) => path,
            Err(e) => {
                remove_part_files(&pending);
                return Err(e);
            }
        };
        let temp_path =
            out_path.with_file_name(format!(".legado_rar_{}.{}.part", seq + 1, entry.base_name));
        let _ = fs::remove_file(&temp_path);
        let mut out_file = match File::create(&temp_path) {
            Ok(file) => file,
            Err(e) => {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "创建RAR输出文件失败 [{}]: {e}",
                    entry.base_name
                )));
            }
        };
        pending.push((temp_path, out_path));

        // 流式解码到 `.part`：避免把 256 MiB 上限的单个条目整体读入内存
        // （移动端 OOM 风险）；rars 在解码期按选项再拦截单条目/总量/字典。
        let mut reader = match archive.open_member(entry.index, rar_read_options(password, limits))
        {
            Ok(reader) => reader,
            Err(e) => {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "解压RAR文件失败 [{}]: {}",
                    entry.base_name,
                    format_rar_error(&e)
                )));
            }
        };

        let mut entry_read: u64 = 0;
        loop {
            let n = match reader.read(&mut chunk) {
                Ok(n) => n,
                Err(e) => {
                    remove_part_files(&pending);
                    return Err(LegadoError::BookParse(format!(
                        "解压RAR文件失败 [{}]: {}",
                        entry.base_name,
                        format_rar_io_error(&e)
                    )));
                }
            };
            if n == 0 {
                break;
            }
            entry_read = entry_read.saturating_add(n as u64);
            total_read = total_read.saturating_add(n as u64);
            if entry_read > limits.max_entry_size {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "RAR 单条目超限 [{}]（超过 {} 字节）",
                    entry.base_name, limits.max_entry_size
                )));
            }
            if total_read > limits.max_total_size {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "RAR 解压总量超限（超过 {} 字节）",
                    limits.max_total_size
                )));
            }
            if let Err(e) = out_file.write_all(&chunk[..n]) {
                remove_part_files(&pending);
                return Err(LegadoError::BookParse(format!(
                    "写入RAR输出文件失败 [{}]: {e}",
                    entry.base_name
                )));
            }
        }
        // 结束流读取器（后台解码线程随之收尾），再刷盘与复核声明大小
        drop(reader);
        if let Err(e) = out_file.flush() {
            remove_part_files(&pending);
            return Err(LegadoError::BookParse(format!(
                "写入RAR输出文件失败 [{}]: {e}",
                entry.base_name
            )));
        }
        if entry_read != entry.declared_size {
            remove_part_files(&pending);
            return Err(LegadoError::BookParse(format!(
                "RAR 条目读取不完整 [{}]（声明 {} 字节，实际读取 {entry_read} 字节）",
                entry.base_name, entry.declared_size
            )));
        }
    }

    // 整包读取成功后再落位（失败清理全部 `.part` 并回滚，既有输出不被丢弃；
    // 批32b P2-1 起由 `land_pending_files` 统一处理）
    land_pending_files(pending, "RAR")
}

/// 列出 ZIP 压缩包中的书籍文件名（不解压）
///
/// [批32] 与导入同口径预检：输入大小、条目数、条目名路径安全、声明大小/总量。
///
/// # 参数
/// - `zip_path`: ZIP 文件路径
///
/// # 返回
/// 书籍文件名列表
pub fn list_zip_book_files(zip_path: &str) -> LegadoResult<Vec<String>> {
    list_zip_book_files_with_limits(zip_path, &ArchiveLimits::default())
}

fn list_zip_book_files_with_limits(
    zip_path: &str,
    limits: &ArchiveLimits,
) -> LegadoResult<Vec<String>> {
    precheck_archive_input_size(zip_path, limits, "ZIP")?;
    let file = File::open(zip_path)
        .map_err(|e| LegadoError::BookParse(format!("无法打开ZIP文件: {e}")))?;

    let mut archive = zip::ZipArchive::new(file)
        .map_err(|e| LegadoError::BookParse(format!("ZIP文件解析失败: {e}")))?;
    check_zip_declared_limits(&mut archive, limits)?;

    let mut book_files = Vec::new();
    for i in 0..archive.len() {
        let entry = archive
            .by_index(i)
            .map_err(|e| LegadoError::BookParse(format!("读取ZIP条目失败: {e}")))?;

        if entry.is_dir() {
            continue;
        }

        // [批43 | zip 9] 列表路径：条目名不可解码时跳过 + 告警，不让一个坏条目
        // 拖垮整包浏览（`check_zip_declared_limits` 已先行 fail-closed，此处为
        // 纵深防御；错误分支实际不可达时也保持行为语义明确）。
        let name = match entry.name() {
            Ok(name) => name.into_owned(),
            Err(e) => {
                eprintln!("ZIP 列表: 跳过条目名无法解码的条目 #{i}: {e}");
                continue;
            }
        };
        let base_name = file_base_name(&name);
        if !base_name.starts_with('.') && is_book_file(base_name) {
            book_files.push(base_name.to_string());
        }
    }

    Ok(book_files)
}

/// 列出 RAR 压缩包中的书籍文件名（不解压）
///
/// [批32] 与导入同口径预检：输入大小、条目数、条目名路径安全、声明大小/总量。
///
/// # 参数
/// - `rar_path`: RAR 文件路径
/// - `password`: 可选密码
///
/// # 返回
/// 书籍文件名列表
pub fn list_rar_book_files(rar_path: &str, password: Option<&str>) -> LegadoResult<Vec<String>> {
    list_rar_book_files_with_limits(rar_path, password, &ArchiveLimits::default())
}

fn list_rar_book_files_with_limits(
    rar_path: &str,
    password: Option<&str>,
    limits: &ArchiveLimits,
) -> LegadoResult<Vec<String>> {
    let archive = open_rar_archive(rar_path, password, limits)?;
    let planned = plan_rar_book_entries(&archive, limits)?;
    Ok(planned.into_iter().map(|entry| entry.base_name).collect())
}

// ============================================================
// RAR 公共实现（批6a：纯 Rust `rars`，全平台统一）
// ============================================================

/// RAR 头部明文累计上限（64 MiB，纵深防御；对齐 7z 头部上限口径）
const RAR_MAX_HEADER_BYTES: u64 = 64 * 1024 * 1024;

/// 构造 RAR 读取选项（与 zip/7z 同口径限额 + 可选密码）
///
/// - `max_header_count` 给解析期设上限（条目数上限的 2 倍 + 16，覆盖主头/
///   结束头/服务头），解析完成后再按 `ArchiveLimits::max_entries` 精确校验成员数；
/// - `max_member_output_bytes` / `max_total_output_bytes` 交给 rars 在解码期
///   逐条目/累计拦截（声明值 + 实际输出双重约束）；
/// - `max_rar50_dictionary_bytes` 对齐 7z 字典上限（默认 128 MiB），防止
///   RAR5/7 声明超大字典触发移动端 OOM；
/// - `max_reader_workspace_bytes` 以总量上限封顶解码工作区。
fn rar_read_options<'a>(
    password: Option<&'a str>,
    limits: &ArchiveLimits,
) -> rars::ArchiveReadOptions<'a> {
    rars::ArchiveReadOptions::with_optional_password(password.map(str::as_bytes))
        .with_max_header_count(
            (limits.max_entries as u64)
                .saturating_mul(2)
                .saturating_add(16),
        )
        .with_max_header_bytes(RAR_MAX_HEADER_BYTES)
        .with_max_member_output_bytes(limits.max_entry_size)
        .with_max_total_output_bytes(limits.max_total_size)
        .with_max_rar50_dictionary_bytes(limits.max_dict_size)
        .with_max_reader_workspace_bytes(limits.max_total_size)
}

/// `rars` 错误 → 中文说明（保留底层上下文）
fn format_rar_error(err: &rars::Error) -> String {
    use rars::ErrorKind;
    match err.kind() {
        ErrorKind::PasswordRequired => "RAR 文件已加密（需要密码）".to_string(),
        ErrorKind::BadPassword => "RAR 密码错误或加密数据损坏".to_string(),
        ErrorKind::UnsupportedFormat => format!("不是有效的 RAR 文件（{err}）"),
        ErrorKind::UnsupportedFeature => format!("不支持的 RAR 特性（{err}）"),
        ErrorKind::ResourceLimit => format!("RAR 解压资源超限（{err}）"),
        ErrorKind::ChecksumMismatch => {
            format!("RAR 文件校验失败（CRC 错误，文件可能损坏）: {err}")
        }
        _ => err.to_string(),
    }
}

/// `MemberReader` 的 `io::Error` 可能包裹 `rars::Error`（CRC/密码/限额），
/// 优先还原中文说明
fn format_rar_io_error(err: &std::io::Error) -> String {
    if let Some(inner) = err.get_ref() {
        if let Some(rar_err) = inner.downcast_ref::<rars::Error>() {
            return format_rar_error(rar_err);
        }
    }
    err.to_string()
}

/// 打开 RAR 并做跨条目公共预检（输入大小 + 非分卷）
fn open_rar_archive(
    rar_path: &str,
    password: Option<&str>,
    limits: &ArchiveLimits,
) -> LegadoResult<rars::Archive> {
    precheck_archive_input_size(rar_path, limits, "RAR")?;
    let archive = rars::ArchiveReader::read_path_with_options(
        Path::new(rar_path),
        rar_read_options(password, limits),
    )
    .map_err(|e| LegadoError::BookParse(format!("无法打开RAR文件: {}", format_rar_error(&e))))?;
    if archive.is_volume() {
        return Err(LegadoError::BookParse(
            "不支持分卷 RAR（请使用单文件 RAR 后重试）".to_string(),
        ));
    }
    Ok(archive)
}

/// 取成员显示名（RAR4 传统文件名按检测到的编码解码，失败回退有损 UTF-8）
fn rar_member_name(
    member: &rars::ArchiveMember,
    encoding: Option<rars::filename::LegacyNameEncoding>,
) -> String {
    match member.decoded_name(encoding) {
        Ok(name) => String::from_utf8_lossy(&name).into_owned(),
        Err(_) => member.meta.name_lossy(),
    }
}

/// 单个待提取 RAR 书籍条目
struct RarBookEntry {
    /// 归档顺序下标（`Archive::open_member` 同口径）
    index: usize,
    /// 输出 basename（去目录前缀）
    base_name: String,
    /// 头部声明解压大小（读取后复核）
    declared_size: u64,
}

/// RAR 全包预检与书籍条目规划（列表/导入共用）
///
/// 与 zip/7z 同口径：条目数上限、条目名路径安全整包校验（含目录/非书籍条目）、
/// 声明单条目与总量上限；分卷 RAR 明确拒绝；RAR5 重定向（符号链接/硬链接等）
/// 不落盘、不导出。
fn plan_rar_book_entries(
    archive: &rars::Archive,
    limits: &ArchiveLimits,
) -> LegadoResult<Vec<RarBookEntry>> {
    let encoding = archive.detect_legacy_name_encoding();
    let mut entries_seen: usize = 0;
    let mut total_declared: u64 = 0;
    let mut entries = Vec::new();
    for (index, member) in archive.members().enumerate() {
        entries_seen += 1;
        if entries_seen > limits.max_entries {
            return Err(LegadoError::BookParse(format!(
                "RAR 条目数超限（超过 {}）",
                limits.max_entries
            )));
        }

        // 条目名路径安全（含目录条目）：任一不安全 → 整包拒绝
        let name = rar_member_name(&member, encoding);
        validate_archive_entry_name(&name, "RAR")?;

        // 分卷成员需要跨卷读取，单文件导入不支持
        if member.meta.is_split_before || member.meta.is_split_after {
            return Err(LegadoError::BookParse(
                "不支持分卷 RAR（请使用单文件 RAR 后重试）".to_string(),
            ));
        }

        // 跳过目录
        if member.meta.is_directory {
            continue;
        }

        // 声明大小预检（实际读取另行计数；非书籍条目也计入总量）
        let declared_size = member.meta.unpacked_size;
        if declared_size > limits.max_entry_size {
            return Err(LegadoError::BookParse(format!(
                "RAR 单条目过大 [{name}]（{declared_size} 字节，上限 {} 字节）",
                limits.max_entry_size
            )));
        }
        total_declared = total_declared.saturating_add(declared_size);
        if total_declared > limits.max_total_size {
            return Err(LegadoError::BookParse(format!(
                "RAR 解压总量超限（声明合计超过 {} 字节）",
                limits.max_total_size
            )));
        }

        // RAR5 重定向（符号链接/硬链接/目录联接等）不落盘、不导出
        if member.meta.is_redirection {
            continue;
        }

        let base_name = file_base_name(&name).to_string();
        if base_name.starts_with('.') || !is_book_file(&base_name) {
            continue;
        }
        entries.push(RarBookEntry {
            index,
            base_name,
            declared_size,
        });
    }
    Ok(entries)
}

// ============================================================
// 7z 导入（批24，§2.34）
// ============================================================

/// 7z 导入限额（fail-closed：任一项超限整包失败）
///
/// 默认值即生产限额；测试可构造更小的 `ArchiveLimits` 验证边界。
#[derive(Debug, Clone, Copy)]
pub struct ArchiveLimits {
    /// 输入 7z 文件大小上限（512 MiB）
    pub max_input_size: u64,
    /// 单条目解压字节上限（256 MiB，按实际读取字节计，不信任声明值）
    pub max_entry_size: u64,
    /// 全部条目解压总量上限（512 MiB，含非书籍条目的 drain 字节）
    pub max_total_size: u64,
    /// 条目数上限（10000）
    pub max_entries: usize,
    /// LZMA/LZMA2 字典大小上限（128 MiB）
    pub max_dict_size: u64,
}

impl Default for ArchiveLimits {
    fn default() -> Self {
        Self {
            max_input_size: 512 * 1024 * 1024,
            max_entry_size: 256 * 1024 * 1024,
            max_total_size: 512 * 1024 * 1024,
            max_entries: 10_000,
            max_dict_size: 128 * 1024 * 1024,
        }
    }
}

/// 判断路径是否为 7z 分卷首卷（`.001`）——分卷不在支持范围
fn is_multi_volume_7z_path(path: &str) -> bool {
    path.to_ascii_lowercase().ends_with(".001")
}

/// 7z 签名头固定长度（规范定义 32 字节）
const SEVEN_Z_SIGNATURE_HEADER_SIZE: usize = 32;
/// 7z 文件签名（"7z\xBC\xAF\x27\x1C"）
const SEVEN_Z_SIGNATURE: [u8; 6] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C];
/// 头部明文大小硬上限（64 MiB，纵深防御）
///
/// 上游 `init_archive` 已先拒绝 `next_header_size > reader_len`（声明值不得超过
/// 实际文件长度），因此该门槛**不是修复某个已知 OOM**，而是纵深防御：把明文
/// 头部缓冲区进一步限制在 64 MiB 内（书籍包头部实际只有几十 KiB）。
///
/// 未缓解向量（与 §2.34 批24c、`docs/RESIDUAL_RISKS_2026-08-13.md` 7Z-1 一致）：
/// 编码头（EncodedHeader）解码输出经 `take(unpack_size).read_to_end` 按实际解码
/// 字节增长，恶意流可声明超大 unpack size 解出海量明文；编码头内部的 LZMA 字典
/// 也在 `ArchiveReader::open` 期间按属性分配，而 `check_7z_archive` 的字典检查
/// 发生在其后。**仅头部明文缓冲区受限，解码内存未缓解**。
const SEVEN_Z_MAX_HEADER_SIZE: u64 = 64 * 1024 * 1024;

/// 自读 7z 32 字节签名头，做签名与头部大小预检（在 `ArchiveReader::open` 之前）
///
/// 签名头布局（7z 规范）：
/// - 0..6   签名 `37 7A BC AF 27 1C`
/// - 6..8   版本（major/minor）
/// - 8..12  StartHeaderCRC
/// - 12..20 NextHeaderOffset（LE u64）
/// - 20..28 NextHeaderSize（LE u64）
/// - 28..32 NextHeaderCRC
///
/// 只拒绝「签名错误 / 头部不足 / NextHeaderSize 超过 64 MiB」三类，
/// 其余结构问题仍交给上游给出精确错误。注意：该门槛限制的是头部声明长度，
/// 不能阻止编码头内部声明超大 LZMA 字典（上游解码期分配），该残余风险已登记。
fn precheck_7z_signature_header(path: &str) -> LegadoResult<()> {
    let mut file =
        File::open(path).map_err(|e| LegadoError::BookParse(format!("无法打开7z文件: {e}")))?;
    let mut head = [0u8; SEVEN_Z_SIGNATURE_HEADER_SIZE];
    let mut read = 0usize;
    while read < head.len() {
        match file.read(&mut head[read..]) {
            Ok(0) => break,
            Ok(n) => read += n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(e) => {
                return Err(LegadoError::BookParse(format!("7z 头部读取失败: {e}")));
            }
        }
    }

    let signature_end = read.min(SEVEN_Z_SIGNATURE.len());
    if read < SEVEN_Z_SIGNATURE.len() || head[..SEVEN_Z_SIGNATURE.len()] != SEVEN_Z_SIGNATURE {
        return Err(LegadoError::BookParse(format!(
            "不是有效的 7z 文件（签名错误: {:02X?}）",
            &head[..signature_end]
        )));
    }
    if read < SEVEN_Z_SIGNATURE_HEADER_SIZE {
        return Err(LegadoError::BookParse(format!(
            "7z 文件头部不完整（{read} 字节，至少需要 {SEVEN_Z_SIGNATURE_HEADER_SIZE} 字节）"
        )));
    }

    let mut size_bytes = [0u8; 8];
    size_bytes.copy_from_slice(&head[20..28]);
    let next_header_size = u64::from_le_bytes(size_bytes);
    if next_header_size > SEVEN_Z_MAX_HEADER_SIZE {
        return Err(LegadoError::BookParse(format!(
            "7z 头部过大（声明 {next_header_size} 字节，上限 {SEVEN_Z_MAX_HEADER_SIZE} 字节）"
        )));
    }
    Ok(())
}

/// 输入大小与分卷前置检查
fn precheck_7z_input(path: &str, limits: &ArchiveLimits) -> LegadoResult<()> {
    if is_multi_volume_7z_path(path) {
        return Err(LegadoError::BookParse(
            "不支持分卷 7z（请使用单文件 7z 后重试）".to_string(),
        ));
    }
    precheck_archive_input_size(path, limits, "7z")?;
    precheck_7z_signature_header(path)?;
    Ok(())
}

/// 输入包大小预检（zip/rar/7z 同口径，fail-closed）
///
/// 只看文件元数据，不解析包结构；超限直接拒绝，避免把超大包读入内存。
fn precheck_archive_input_size(
    path: &str,
    limits: &ArchiveLimits,
    label: &str,
) -> LegadoResult<()> {
    let meta = fs::metadata(path)
        .map_err(|e| LegadoError::BookParse(format!("无法打开{label}文件: {e}")))?;
    if meta.len() > limits.max_input_size {
        return Err(LegadoError::BookParse(format!(
            "{label} 文件过大（{} 字节，上限 {} 字节）",
            meta.len(),
            limits.max_input_size
        )));
    }
    Ok(())
}

/// 校验单个条目名（路径安全 fail-closed，zip/rar/7z 共用）
///
/// 规则：`\` 归一化为 `/` 后，逐组件拒绝 `..`；拒绝绝对路径（含 `//` 前缀）、
/// Windows 盘符（`X:`）、空字节。任一条目不安全 → 整包拒绝。
fn validate_archive_entry_name(raw: &str, label: &str) -> LegadoResult<()> {
    if raw.is_empty() {
        return Err(LegadoError::BookParse(format!("{label} 条目名为空")));
    }
    if raw.contains('\0') {
        return Err(LegadoError::BookParse(format!(
            "非法 {label} 条目名（含空字节）: {}",
            raw.escape_debug()
        )));
    }
    let normalized = raw.replace('\\', "/");
    if normalized.starts_with('/') {
        return Err(LegadoError::BookParse(format!(
            "非法 {label} 条目名（绝对路径）: {raw}"
        )));
    }
    let bytes = normalized.as_bytes();
    if bytes.len() >= 2 && bytes[1] == b':' && bytes[0].is_ascii_alphabetic() {
        return Err(LegadoError::BookParse(format!(
            "非法 {label} 条目名（盘符路径）: {raw}"
        )));
    }
    if normalized.split('/').any(|component| component == "..") {
        return Err(LegadoError::BookParse(format!(
            "非法 {label} 条目名（路径穿越）: {raw}"
        )));
    }
    // Windows 上冒号是备用数据流（ADS）分隔符：`ab:cd.txt` 会被解释为写入
    // `ab` 的 `cd.txt` 流，既不产生同名文件，也可能被安全软件拦截。
    // 非 Windows 平台冒号是合法文件名字符，故仅在 Windows 拒绝。
    #[cfg(windows)]
    if normalized.contains(':') {
        return Err(LegadoError::BookParse(format!(
            "非法 {label} 条目名（Windows 不支持冒号，会写入备用数据流）: {raw}"
        )));
    }
    Ok(())
}

/// 校验单个 7z 条目名（7z 路径安全 fail-closed，复用通用实现）
fn validate_7z_entry_name(raw: &str) -> LegadoResult<()> {
    validate_archive_entry_name(raw, "7z")
}

/// 校验压缩方法：AES 视为加密包，未支持的算法提前失败
fn check_7z_method(
    method_id: &[u8],
    properties: &[u8],
    limits: &ArchiveLimits,
) -> LegadoResult<()> {
    use sevenz_rust2::EncoderMethod as M;

    if method_id == M::ID_AES256_SHA256 {
        return Err(LegadoError::BookParse(
            "暂不支持加密 7z（请先解密后再导入）".to_string(),
        ));
    }
    if method_id == M::ID_LZMA {
        if properties.len() < 5 {
            return Err(LegadoError::BookParse(
                "7z LZMA 编码属性损坏（长度不足）".to_string(),
            ));
        }
        let dict =
            u32::from_le_bytes([properties[1], properties[2], properties[3], properties[4]]) as u64;
        if dict > limits.max_dict_size {
            return Err(LegadoError::BookParse(format!(
                "7z LZMA 字典超限（{dict} 字节，上限 {} 字节）",
                limits.max_dict_size
            )));
        }
        return Ok(());
    }
    if method_id == M::ID_LZMA2 {
        let Some(&p) = properties.first() else {
            return Err(LegadoError::BookParse(
                "7z LZMA2 编码属性损坏（长度不足）".to_string(),
            ));
        };
        // 7z 规范：p > 40 无定义（视为 4 GiB+，超限）；p == 40 为 4 GiB。
        let dict = if p > 40 {
            u64::MAX
        } else if p == 40 {
            0xFFFF_FFFF
        } else {
            (2 | (p & 1) as u64) << (p as u32 / 2 + 11)
        };
        if dict > limits.max_dict_size {
            return Err(LegadoError::BookParse(format!(
                "7z LZMA2 字典超限（{dict} 字节，上限 {} 字节）",
                limits.max_dict_size
            )));
        }
        return Ok(());
    }

    // 允许清单：COPY / Delta / BCJ 系列（无额外内存风险）。
    const ALLOWED: &[&[u8]] = &[
        M::ID_COPY,
        M::ID_DELTA,
        M::ID_BCJ_X86,
        M::ID_BCJ_ARM,
        M::ID_BCJ_ARM64,
        M::ID_BCJ_ARM_THUMB,
        M::ID_BCJ_PPC,
        M::ID_BCJ_IA64,
        M::ID_BCJ_SPARC,
        M::ID_BCJ_RISCV,
        M::ID_BCJ2,
    ];
    if ALLOWED.contains(&method_id) {
        return Ok(());
    }

    // 已知但不支持的方法给出明确名称；其余按方法 ID 报错
    let known: &[(&[u8], &str)] = &[
        (M::ID_PPMD, "PPMd"),
        (M::ID_BZIP2, "BZip2"),
        (M::ID_DEFLATE, "Deflate"),
        (M::ID_DEFLATE64, "Deflate64"),
        (M::ID_LZ4, "LZ4"),
        (M::ID_ZSTD, "Zstd"),
        (M::ID_BROTLI, "Brotli"),
        (M::ID_LZS, "LZS"),
        (M::ID_LIZARD, "Lizard"),
    ];
    if let Some((_, name)) = known.iter().find(|(id, _)| *id == method_id) {
        return Err(LegadoError::BookParse(format!(
            "不支持的 7z 压缩算法：{name}"
        )));
    }
    Err(LegadoError::BookParse(format!(
        "不支持的 7z 压缩算法（方法 ID {method_id:02X?}）"
    )))
}

/// 校验整包：条目数 / 声明大小 / 编码器（AES/字典）
fn check_7z_archive(archive: &sevenz_rust2::Archive, limits: &ArchiveLimits) -> LegadoResult<()> {
    if archive.files.len() > limits.max_entries {
        return Err(LegadoError::BookParse(format!(
            "7z 条目数超限（{}，上限 {}）",
            archive.files.len(),
            limits.max_entries
        )));
    }
    let mut total_declared: u64 = 0;
    for entry in &archive.files {
        validate_7z_entry_name(&entry.name)?;
        if entry.is_directory {
            continue;
        }
        if entry.size > limits.max_entry_size {
            return Err(LegadoError::BookParse(format!(
                "7z 单条目过大 [{0}]（{1} 字节，上限 {2} 字节）",
                entry.name, entry.size, limits.max_entry_size
            )));
        }
        total_declared = total_declared.saturating_add(entry.size);
        if total_declared > limits.max_total_size {
            return Err(LegadoError::BookParse(format!(
                "7z 解压总量超限（声明合计超过 {} 字节）",
                limits.max_total_size
            )));
        }
    }
    for block in &archive.blocks {
        for coder in &block.coders {
            check_7z_method(coder.encoder_method_id(), coder.properties(), limits)?;
        }
    }
    Ok(())
}

/// 7z 错误 → 中文文案
fn format_7z_error(err: &sevenz_rust2::Error) -> String {
    use sevenz_rust2::Error as E;
    match err {
        E::BadSignature(sig) => {
            format!("不是有效的 7z 文件（签名错误: {sig:02X?}）")
        }
        E::UnsupportedVersion { major, minor } => {
            format!("不支持的 7z 版本: {major}.{minor}")
        }
        E::ChecksumVerificationFailed | E::NextHeaderCrcMismatch => {
            "7z 文件校验失败（CRC 错误，文件可能损坏）".to_string()
        }
        E::Io(e, ctx) => {
            if ctx.is_empty() {
                format!("7z 读取失败: {e}")
            } else {
                format!("7z 读取失败: {e}（{ctx}）")
            }
        }
        E::FileOpen(e, path) => format!("无法打开7z文件: {e}（{path}）"),
        E::Other(s) => format!("7z 解析失败: {s}"),
        E::BadTerminatedStreamsInfo(v) => {
            format!("7z 文件结构损坏（streams info: {v}）")
        }
        E::BadTerminatedUnpackInfo => "7z 文件结构损坏（unpack info）".to_string(),
        E::BadTerminatedPackInfo(v) => {
            format!("7z 文件结构损坏（pack info: {v}）")
        }
        E::BadTerminatedSubStreamsInfo => "7z 文件结构损坏（sub streams info）".to_string(),
        E::BadTerminatedHeader(v) => format!("7z 文件结构损坏（header: {v}）"),
        E::ExternalUnsupported => "7z 使用了不支持的外部压缩方法".to_string(),
        E::UnsupportedCompressionMethod(m) => format!("不支持的 7z 压缩算法: {m}"),
        E::MaxMemLimited { max_kb, actaul_kb } => {
            format!("7z 解码内存超限（上限 {max_kb} KB，需要 {actaul_kb} KB）")
        }
        E::PasswordRequired => "暂不支持加密 7z（请先解密后再导入）".to_string(),
        E::Unsupported(s) => format!("当前不支持的 7z 特性: {s}"),
        E::MaybeBadPassword(e) => {
            format!("加密 7z 不支持（密码缺失或错误: {e}）")
        }
        E::FileNotFound => "7z 条目不存在".to_string(),
    }
}

/// 7z 错误 → 中文 `LegadoError::BookParse`
fn map_7z_error(err: sevenz_rust2::Error) -> LegadoError {
    LegadoError::BookParse(format_7z_error(&err))
}

/// 解压流读取错误 → 中文错误（`Crc32VerifyingReader` 等以 io::Error 包装 7z 错误）
fn map_7z_stream_error(err: std::io::Error, context: &str) -> LegadoError {
    if let Some(inner) = err.get_ref() {
        if let Some(sevenz_err) = inner.downcast_ref::<sevenz_rust2::Error>() {
            return LegadoError::BookParse(format!("{context}: {}", format_7z_error(sevenz_err)));
        }
    }
    LegadoError::BookParse(format!("{context}: {err}"))
}

/// 打开 7z（统一映射打开期错误）
fn open_7z_reader(path: &str) -> LegadoResult<sevenz_rust2::ArchiveReader<File>> {
    sevenz_rust2::ArchiveReader::open(path, sevenz_rust2::Password::empty()).map_err(map_7z_error)
}

/// 输出名去重是否折叠大小写
///
/// Windows（NTFS）、macOS（APFS 默认）与 iOS 的默认文件系统均大小写不敏感：
/// `A.txt` 与 `a.txt` 指向同一目录项，若不折叠会相互覆盖且列表返回重复路径。
/// Linux/Android 默认大小写敏感，保持原名。
const FOLD_OUTPUT_NAME_CASE: bool = cfg!(any(windows, target_os = "macos", target_os = "ios"));

/// 拆分文件名与扩展名（保留点号），用于 `name_2.ext` 命名
fn split_name_ext(base: &str) -> (&str, &str) {
    match base.rfind('.') {
        Some(idx) if idx > 0 => (&base[..idx], &base[idx..]),
        _ => (base, ""),
    }
}

/// 生成包内唯一的输出 basename
///
/// 首次出现原样返回；重名依次追加 `_2`/`_3`…（保留扩展名），避免同一包内
/// 多个同名条目在最终 rename 阶段互相覆盖（批24b P3-2，防数据丢失）。
///
/// `fold_case` 为真时按大小写不敏感比较（Windows/macOS/iOS），否则按原名精确
/// 比较；`next_seq` 缓存每个基名的下一个候选序号，避免重复线性扫描（批24c P3-5）。
fn dedupe_output_name(
    base: &str,
    used: &mut HashSet<String>,
    next_seq: &mut HashMap<String, usize>,
    fold_case: bool,
) -> String {
    let fold = |name: &str| {
        if fold_case {
            name.to_lowercase()
        } else {
            name.to_string()
        }
    };

    let base_key = fold(base);
    if used.insert(base_key.clone()) {
        next_seq.insert(base_key, 2);
        return base.to_string();
    }

    let (stem, ext) = split_name_ext(base);
    let seq = next_seq.entry(base_key).or_insert(2);
    loop {
        let candidate = format!("{stem}_{seq}{ext}");
        *seq += 1;
        if used.insert(fold(&candidate)) {
            return candidate;
        }
    }
}

/// 按 `archive.files` 文件序预计算书籍条目的输出名
///
/// 返回 `(与 files 索引对齐的输出名, basename → 文件序输出名队列)`。
/// `for_each_entries` 的访问顺序与文件序不同（有数据的条目先访问，零字节/无流
/// 条目最后统一访问）；若在解压回调里现场去重，同一 basename 的 `_2`/`_3` 归属
/// 会与列表不一致。解压时按 basename 队列取预计算结果，保证 list/import 输出名
/// 集合一致（重复项之间名称对应可互换，列表本就不区分同 basename 条目）。
fn plan_book_output_names(
    files: &[sevenz_rust2::ArchiveEntry],
    fold_case: bool,
) -> (Vec<Option<String>>, HashMap<String, VecDeque<String>>) {
    let mut used = HashSet::new();
    let mut next_seq = HashMap::new();
    let mut by_index = Vec::with_capacity(files.len());
    let mut by_base: HashMap<String, VecDeque<String>> = HashMap::new();
    for entry in files {
        let base = file_base_name(&entry.name);
        let is_book = !entry.is_directory && !base.starts_with('.') && is_book_file(base);
        if !is_book {
            by_index.push(None);
            continue;
        }
        let out_name = dedupe_output_name(base, &mut used, &mut next_seq, fold_case);
        by_base
            .entry(base.to_string())
            .or_default()
            .push_back(out_name.clone());
        by_index.push(Some(out_name));
    }
    (by_index, by_base)
}

/// 归一化 7z 块的文件区间（批24d，修复「目录与文件交错」布局漏条目）
///
/// `sevenz-rust2 0.24.1` 的 `BlockDecoder::for_each_entries` 与
/// `ArchiveReader::read_file` 的 solid 分支都以
/// `block_first_file_index[b] .. + num_unpack_sub_streams` 连续索引遍历
/// `archive.files`，隐含假定「同一块内的有流条目在文件表中连续」。7z 规范允许
/// 目录/无流条目（`kEmptyStream` 位图）与文件条目交错，py7zr 等打包器会这样写；
/// 此时连续区间会提前结束，后续有流条目被静默跳过（列表走 `archive.files`
/// 仍完整，于是出现「列表可见、导入缺失」）。
///
/// 这里按块重排 `files`：先按块序放各块的有流条目（块内保持原序），再放全部
/// 无流条目；同步重写 `stream_map`，使每个块的连续区间恰好覆盖其全部子流。
/// 重排只改条目下标，不改名称/大小/CRC，且不触碰 `blocks`（`num_unpack_sub_streams`
/// 语义不变）；`ArchiveReader::from_archive` 会按新顺序重建名称索引，
/// `read_file` 的 solid 分支也因此恢复正常。
///
/// 返回被从块区间中剥离的无流条目数（>0 表示检测到交错布局，供日志诊断）。
fn normalize_7z_block_file_ranges(archive: &mut sevenz_rust2::Archive) -> usize {
    if archive.files.is_empty() || archive.blocks.is_empty() {
        return 0;
    }
    let mut stream_files_by_block: Vec<Vec<usize>> = vec![Vec::new(); archive.blocks.len()];
    let mut no_stream_files: Vec<usize> = Vec::new();
    // 交错布局下上游会把「无流条目」也挂到某个块上；这里统一剥离到无流集合。
    let mut interleaved = 0usize;
    for (index, entry) in archive.files.iter().enumerate() {
        let block = archive
            .stream_map
            .file_block_index
            .get(index)
            .copied()
            .flatten()
            .filter(|b| *b < archive.blocks.len());
        match block {
            Some(block) if entry.has_stream => stream_files_by_block[block].push(index),
            Some(_) => {
                interleaved += 1;
                no_stream_files.push(index);
            }
            // 无流条目（含上游未分配块的有流异常条目：主迭代只会拿到空流，
            // 随后由声明长度校验判定为「读取不完整」）
            None => no_stream_files.push(index),
        }
    }

    let mut files = Vec::with_capacity(archive.files.len());
    let mut file_block_index = vec![None; archive.files.len()];
    let mut block_first_file_index = vec![0usize; archive.blocks.len()];
    for (block, indices) in stream_files_by_block.iter().enumerate() {
        block_first_file_index[block] = files.len();
        for &index in indices {
            file_block_index[files.len()] = Some(block);
            files.push(archive.files[index].clone());
        }
    }
    for &index in &no_stream_files {
        files.push(archive.files[index].clone());
    }

    archive.files = files;
    archive.stream_map.file_block_index = file_block_index;
    archive.stream_map.block_first_file_index = block_first_file_index;
    interleaved
}

/// 读取单个 7z 条目（严格校验长度）
///
/// 用于「主迭代未覆盖」的回退路径：`ArchiveReader::read_file` 按名称读取，
/// solid 包会从块首重复解压（只对缺失条目发生）。返回数据长度必须与头部声明
/// 的 `size` 一致，否则视为读取不完整（fail-closed，不静默产出半截文件）。
fn read_7z_entry_strict(
    reader: &mut sevenz_rust2::ArchiveReader<File>,
    entry_name: &str,
    out_name: &str,
    declared_size: u64,
) -> LegadoResult<Vec<u8>> {
    let data = reader.read_file(entry_name).map_err(|e| {
        LegadoError::BookParse(format!(
            "7z 条目读取不完整 [{out_name}]: {}",
            format_7z_error(&e)
        ))
    })?;
    let actual = data.len() as u64;
    if actual != declared_size {
        return Err(LegadoError::BookParse(format!(
            "7z 条目读取不完整 [{out_name}]（声明 {declared_size} 字节，实际读取 {actual} 字节）"
        )));
    }
    Ok(data)
}

/// 列出 7z 压缩包中的书籍文件名（不解压）
pub fn list_7z_book_files(seven_zip_path: &str) -> LegadoResult<Vec<String>> {
    list_7z_book_files_with_limits(seven_zip_path, &ArchiveLimits::default())
}

fn list_7z_book_files_with_limits(
    seven_zip_path: &str,
    limits: &ArchiveLimits,
) -> LegadoResult<Vec<String>> {
    precheck_7z_input(seven_zip_path, limits)?;
    let reader = open_7z_reader(seven_zip_path)?;
    check_7z_archive(reader.archive(), limits)?;

    // 与解压落盘使用同一套文件序去重规划，保证列表中的文件名可被选中导入
    let (planned, _) = plan_book_output_names(&reader.archive().files, FOLD_OUTPUT_NAME_CASE);
    Ok(planned.into_iter().flatten().collect())
}

/// 导入 7z 压缩包中的书籍文件
///
/// 解压后仅取书籍后缀条目，输出 basename 到 `output_dir`。
pub fn import_7z_file(seven_zip_path: &str, output_dir: &str) -> LegadoResult<Vec<String>> {
    import_7z_file_with_limits(seven_zip_path, output_dir, &ArchiveLimits::default())
}

/// 书籍条目的导入规划（按原始 `archive.files` 文件序，与列表口径一致）
struct PlannedBookEntry {
    /// 原始文件序下标：用于最终返回顺序与列表保持一致
    index: usize,
    /// 包内条目名：回退 `read_file` 时按名读取
    entry_name: String,
    /// 输出去重名（`novel.txt` / `novel_2.txt`）
    out_name: String,
    /// 头部声明大小：回退读取后的长度校验
    declared_size: u64,
}

/// 删除全部临时 `.part`（失败回滚）
fn remove_7z_part_files(pending: &[(usize, PathBuf, PathBuf)]) {
    for (_, temp, _) in pending {
        let _ = fs::remove_file(temp);
    }
}

fn import_7z_file_with_limits(
    seven_zip_path: &str,
    output_dir: &str,
    limits: &ArchiveLimits,
) -> LegadoResult<Vec<String>> {
    precheck_7z_input(seven_zip_path, limits)?;
    let mut reader = open_7z_reader(seven_zip_path)?;
    // 单线程：避免多线程 LZMA2 解码放大内存占用（限额已按单线程字典估算）
    reader.set_thread_count(1);
    check_7z_archive(reader.archive(), limits)?;

    // 批24d：按 `archive.files`（原始文件序）预计算输出名——这是列表口径，
    // 无论块布局如何都完整；导入全程复用这套名称。
    let original_files = reader.archive().files.clone();
    let (planned_by_index, mut planned_names) =
        plan_book_output_names(&original_files, FOLD_OUTPUT_NAME_CASE);
    let mut planned_entries: Vec<PlannedBookEntry> = Vec::new();
    let mut index_by_output_name: HashMap<String, usize> = HashMap::new();
    for (index, out_name) in planned_by_index.iter().enumerate() {
        let Some(out_name) = out_name else { continue };
        index_by_output_name.insert(out_name.clone(), index);
        planned_entries.push(PlannedBookEntry {
            index,
            entry_name: original_files[index].name.clone(),
            out_name: out_name.clone(),
            declared_size: original_files[index].size,
        });
    }

    fs::create_dir_all(output_dir)?;

    // 修复上游「块内有流条目连续」的假定：目录/文件交错布局下
    // `for_each_entries`（以及 `read_file` 的 solid 分支）会漏掉后续文件。
    // 归一化只重排内存中的文件表，不改名称/内容/CRC；输出名规划已按原始
    // 文件序完成，因此列表与导入的命名/顺序保持一致。
    let mut normalized_archive = reader.archive().clone();
    let interleaved = normalize_7z_block_file_ranges(&mut normalized_archive);
    drop(reader);
    if interleaved > 0 {
        eprintln!(
            "7z 导入: 检测到目录/文件交错布局（{interleaved} 个无流条目），已归一化块文件区间"
        );
    }
    let source = File::open(seven_zip_path)
        .map_err(|e| LegadoError::BookParse(format!("无法打开7z文件: {e}（{seven_zip_path}）")))?;
    let mut reader = sevenz_rust2::ArchiveReader::from_archive(
        normalized_archive,
        source,
        sevenz_rust2::Password::empty(),
    );
    reader.set_thread_count(1);

    // 先写 `.part`，整包成功后再统一 rename：任一条目失败不触碰既有输出文件
    let mut pending: Vec<(usize, PathBuf, PathBuf)> = Vec::new();
    let mut total_read: u64 = 0;
    let mut failure: Option<LegadoError> = None;
    let mut written: HashSet<String> = HashSet::new();
    let mut sequence: usize = 0;

    let result = reader.for_each_entries(|entry, stream| {
        let base = file_base_name(&entry.name);
        let is_book = !entry.is_directory && !base.starts_with('.') && is_book_file(base);

        // solid 7z 必须读尽每个条目（含非书籍条目）以触发 CRC；非书籍条目直接丢弃
        let mut chunk = [0u8; 64 * 1024];
        if !is_book {
            loop {
                let n = match stream.read(&mut chunk) {
                    Ok(n) => n,
                    Err(e) => {
                        failure = Some(map_7z_stream_error(
                            e,
                            &format!("读取7z条目失败 [{}]", entry.name),
                        ));
                        return Err(sevenz_rust2::Error::from(std::io::Error::other(
                            "legado:7z-read",
                        )));
                    }
                };
                if n == 0 {
                    break;
                }
                total_read = total_read.saturating_add(n as u64);
                if total_read > limits.max_total_size {
                    failure = Some(LegadoError::BookParse(format!(
                        "7z 解压总量超限（超过 {} 字节）",
                        limits.max_total_size
                    )));
                    return Err(sevenz_rust2::Error::from(std::io::Error::other(
                        "legado:7z-total-limit",
                    )));
                }
            }
            return Ok(true);
        }

        // 同名 basename 按序号去重（`novel.txt` / `novel_2.txt`），避免相互覆盖；
        // 具体名称取自文件序规划队列（见 `plan_book_output_names`）
        let Some(out_name) = planned_names.get_mut(base).and_then(VecDeque::pop_front) else {
            failure = Some(LegadoError::BookParse(format!(
                "7z 输出名规划缺失 [{base}]"
            )));
            return Err(sevenz_rust2::Error::from(std::io::Error::other(
                "legado:7z-plan",
            )));
        };
        let Some(out_index) = index_by_output_name.get(&out_name).copied() else {
            failure = Some(LegadoError::BookParse(format!(
                "7z 输出名规划缺失 [{out_name}]"
            )));
            return Err(sevenz_rust2::Error::from(std::io::Error::other(
                "legado:7z-plan",
            )));
        };
        let out_path = match safe_output_path(output_dir, &out_name) {
            Ok(path) => path,
            Err(e) => {
                failure = Some(e);
                return Err(sevenz_rust2::Error::from(std::io::Error::other(
                    "legado:7z-path",
                )));
            }
        };
        // 临时名带序号：解压期间互不覆盖，整包成功后再统一 rename
        let temp_path = out_path.with_file_name(format!(".legado_{sequence}.{out_name}.part"));
        sequence += 1;
        let _ = fs::remove_file(&temp_path);
        let mut out_file = match File::create(&temp_path) {
            Ok(file) => file,
            Err(e) => {
                failure = Some(LegadoError::BookParse(format!(
                    "创建7z输出文件失败 [{base}]: {e}"
                )));
                return Err(sevenz_rust2::Error::from(e));
            }
        };
        pending.push((out_index, temp_path, out_path));
        written.insert(out_name.clone());

        let mut entry_read: u64 = 0;
        loop {
            let n = match stream.read(&mut chunk) {
                Ok(n) => n,
                Err(e) => {
                    failure = Some(map_7z_stream_error(e, &format!("解压7z文件失败 [{base}]")));
                    return Err(sevenz_rust2::Error::from(std::io::Error::other(
                        "legado:7z-read",
                    )));
                }
            };
            if n == 0 {
                break;
            }
            entry_read = entry_read.saturating_add(n as u64);
            total_read = total_read.saturating_add(n as u64);
            if entry_read > limits.max_entry_size {
                failure = Some(LegadoError::BookParse(format!(
                    "7z 单条目超限 [{base}]（超过 {} 字节）",
                    limits.max_entry_size
                )));
                return Err(sevenz_rust2::Error::from(std::io::Error::other(
                    "legado:7z-entry-limit",
                )));
            }
            if total_read > limits.max_total_size {
                failure = Some(LegadoError::BookParse(format!(
                    "7z 解压总量超限（超过 {} 字节）",
                    limits.max_total_size
                )));
                return Err(sevenz_rust2::Error::from(std::io::Error::other(
                    "legado:7z-total-limit",
                )));
            }
            if let Err(e) = out_file.write_all(&chunk[..n]) {
                failure = Some(LegadoError::BookParse(format!(
                    "写入7z输出文件失败 [{base}]: {e}"
                )));
                return Err(sevenz_rust2::Error::from(e));
            }
        }
        if let Err(e) = out_file.flush() {
            failure = Some(LegadoError::BookParse(format!(
                "写入7z输出文件失败 [{base}]: {e}"
            )));
            return Err(sevenz_rust2::Error::from(e));
        }
        // 声明大小与实际读取不一致 = 读取不完整（例如块区间异常只拿到空流）；
        // fail-closed，绝不静默产出空文件/半截文件。
        if entry_read != entry.size {
            failure = Some(LegadoError::BookParse(format!(
                "7z 条目读取不完整 [{base}]（声明 {} 字节，实际读取 {entry_read} 字节）",
                entry.size
            )));
            return Err(sevenz_rust2::Error::from(std::io::Error::other(
                "legado:7z-incomplete",
            )));
        }
        Ok(true)
    });

    if let Some(err) = failure {
        remove_7z_part_files(&pending);
        return Err(err);
    }
    if let Err(e) = result {
        remove_7z_part_files(&pending);
        return Err(map_7z_error(e));
    }

    // 兜底回退：清单中应导出但主迭代未覆盖的条目。归一化后理论上不再出现，
    // 但上游若再次改变块区间语义，这里按名单独读取，绝不静默漏文件。
    let missing: Vec<&PlannedBookEntry> = planned_entries
        .iter()
        .filter(|plan| !written.contains(&plan.out_name))
        .collect();
    if !missing.is_empty() {
        eprintln!(
            "7z 导入: 主迭代未覆盖 {} 个书籍条目，回退 read_file 逐条读取",
            missing.len()
        );
    }
    for plan in missing {
        let data = match read_7z_entry_strict(
            &mut reader,
            &plan.entry_name,
            &plan.out_name,
            plan.declared_size,
        ) {
            Ok(data) => data,
            Err(err) => {
                remove_7z_part_files(&pending);
                return Err(err);
            }
        };
        total_read = total_read.saturating_add(data.len() as u64);
        if total_read > limits.max_total_size {
            remove_7z_part_files(&pending);
            return Err(LegadoError::BookParse(format!(
                "7z 解压总量超限（超过 {} 字节）",
                limits.max_total_size
            )));
        }
        let out_path = match safe_output_path(output_dir, &plan.out_name) {
            Ok(path) => path,
            Err(e) => {
                remove_7z_part_files(&pending);
                return Err(e);
            }
        };
        let temp_path =
            out_path.with_file_name(format!(".legado_{sequence}.{}.part", plan.out_name));
        sequence += 1;
        let _ = fs::remove_file(&temp_path);
        let write_result = (|| -> LegadoResult<()> {
            let mut out_file = File::create(&temp_path).map_err(|e| {
                LegadoError::BookParse(format!("创建7z输出文件失败 [{}]: {e}", plan.out_name))
            })?;
            out_file.write_all(&data).map_err(|e| {
                LegadoError::BookParse(format!("写入7z输出文件失败 [{}]: {e}", plan.out_name))
            })?;
            out_file.flush().map_err(|e| {
                LegadoError::BookParse(format!("写入7z输出文件失败 [{}]: {e}", plan.out_name))
            })?;
            Ok(())
        })();
        if let Err(err) = write_result {
            remove_7z_part_files(&pending);
            return Err(err);
        }
        pending.push((plan.index, temp_path, out_path));
    }

    // 返回顺序按原始文件序（与列表一致）；整包读取成功后再落位。
    // 落位失败清理全部 `.part` 并回滚，既有输出不被丢弃（批32b P2-1）。
    pending.sort_by_key(|(index, _, _)| *index);
    let pending: Vec<(PathBuf, PathBuf)> = pending
        .into_iter()
        .map(|(_, temp, out_path)| (temp, out_path))
        .collect();
    land_pending_files(pending, "7z")
}

/// 判断文件是否为压缩包格式
pub fn is_archive_file(path: &str) -> bool {
    let lower = path.to_lowercase();
    lower.ends_with(".zip") || lower.ends_with(".rar") || lower.ends_with(".7z")
}

/// 构造安全的输出路径，防止路径穿越攻击
fn safe_output_path(output_dir: &str, file_name: &str) -> LegadoResult<PathBuf> {
    // 检查原始文件名是否包含路径穿越特征
    if file_name.contains("..") {
        return Err(LegadoError::BookParse(format!(
            "非法文件名（路径穿越）: {file_name}"
        )));
    }

    // 移除任何路径分隔符，仅保留文件名
    let sanitized = file_name.rsplit(['/', '\\']).next().unwrap_or(file_name);

    let out_dir = Path::new(output_dir);
    let out_path = out_dir.join(sanitized);

    // 验证最终路径在输出目录内
    if !out_path.starts_with(out_dir) {
        return Err(LegadoError::BookParse(format!(
            "输出路径越界: {}",
            out_path.display()
        )));
    }

    Ok(out_path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write as IoWrite;

    #[test]
    fn test_is_book_file() {
        assert!(is_book_file("novel.txt"));
        assert!(is_book_file("book.epub"));
        assert!(is_book_file("story.mobi"));
        assert!(is_book_file("doc.pdf"));
        assert!(is_book_file("book.umd"));
        assert!(is_book_file("kindle.azw3"));
        assert!(is_book_file("kindle.azw"));
        assert!(is_book_file("NOVEL.TXT"));
        assert!(is_book_file("Book.EPUB"));
        assert!(!is_book_file("readme.md"));
        assert!(!is_book_file("image.png"));
        assert!(!is_book_file("archive.zip"));
        assert!(!is_book_file("data.json"));
    }

    #[test]
    fn test_file_base_name() {
        assert_eq!(file_base_name("path/to/book.txt"), "book.txt");
        assert_eq!(file_base_name("path\\to\\book.txt"), "book.txt");
        assert_eq!(file_base_name("book.txt"), "book.txt");
        assert_eq!(file_base_name("dir/subdir/novel.epub"), "novel.epub");
    }

    #[test]
    fn test_is_archive_file() {
        assert!(is_archive_file("books.zip"));
        assert!(is_archive_file("books.rar"));
        assert!(is_archive_file("books.7z"));
        assert!(is_archive_file("BOOKS.ZIP"));
        assert!(!is_archive_file("book.txt"));
        assert!(!is_archive_file("book.epub"));
    }

    #[test]
    fn test_safe_output_path_normal() {
        let result = safe_output_path("/tmp/output", "book.txt").unwrap();
        assert_eq!(result, PathBuf::from("/tmp/output/book.txt"));
    }

    #[test]
    fn test_safe_output_path_strips_directory() {
        let result = safe_output_path("/tmp/output", "subdir/book.txt").unwrap();
        assert_eq!(result, PathBuf::from("/tmp/output/book.txt"));
    }

    #[test]
    fn test_safe_output_path_rejects_traversal() {
        let result = safe_output_path("/tmp/output", "../etc/passwd");
        assert!(result.is_err());
    }

    #[test]
    fn test_import_zip_file_basic() {
        // 创建一个临时 ZIP 文件用于测试
        let dir = std::env::temp_dir().join("legado_test_zip_import");
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let zip_path = dir.join("test.zip");
        let output_dir = dir.join("output");

        // 创建包含书籍文件的 ZIP
        {
            let file = File::create(&zip_path).unwrap();
            let mut zip_writer = zip::ZipWriter::new(file);
            let options = zip::write::SimpleFileOptions::default();

            zip_writer.start_file("novel.txt", options).unwrap();
            zip_writer.write_all(b"Hello World").unwrap();

            zip_writer.start_file("subdir/book.epub", options).unwrap();
            zip_writer.write_all(b"EPUB content").unwrap();

            zip_writer.start_file("readme.md", options).unwrap();
            zip_writer.write_all(b"Not a book").unwrap();

            zip_writer.finish().unwrap();
        }

        // 执行导入
        let result =
            import_zip_file(zip_path.to_str().unwrap(), output_dir.to_str().unwrap()).unwrap();

        // 应只提取 .txt 和 .epub 文件
        assert_eq!(result.len(), 2);
        assert!(result.iter().any(|p| p.ends_with("novel.txt")));
        assert!(result.iter().any(|p| p.ends_with("book.epub")));

        // 验证文件内容
        let txt_content = fs::read_to_string(output_dir.join("novel.txt")).unwrap();
        assert_eq!(txt_content, "Hello World");

        // 清理
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_zip_file_not_found() {
        let result = import_zip_file("/nonexistent/path.zip", "/tmp/out");
        assert!(result.is_err());
    }

    #[test]
    fn test_list_zip_book_files() {
        let dir = std::env::temp_dir().join("legado_test_zip_list");
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let zip_path = dir.join("test.zip");

        {
            let file = File::create(&zip_path).unwrap();
            let mut zip_writer = zip::ZipWriter::new(file);
            let options = zip::write::SimpleFileOptions::default();

            zip_writer.start_file("a.txt", options).unwrap();
            zip_writer.write_all(b"content").unwrap();
            zip_writer.start_file("b.epub", options).unwrap();
            zip_writer.write_all(b"content").unwrap();
            zip_writer.start_file("c.jpg", options).unwrap();
            zip_writer.write_all(b"content").unwrap();

            zip_writer.finish().unwrap();
        }

        let files = list_zip_book_files(zip_path.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 2);
        assert!(files.contains(&"a.txt".to_string()));
        assert!(files.contains(&"b.epub".to_string()));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_zip_empty_archive() {
        let dir = std::env::temp_dir().join("legado_test_zip_empty");
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let zip_path = dir.join("empty.zip");
        let output_dir = dir.join("output");

        {
            let file = File::create(&zip_path).unwrap();
            let zip_writer = zip::ZipWriter::new(file);
            zip_writer.finish().unwrap();
        }

        let result =
            import_zip_file(zip_path.to_str().unwrap(), output_dir.to_str().unwrap()).unwrap();
        assert!(result.is_empty());

        let _ = fs::remove_dir_all(&dir);
    }

    // ============================================================
    // zip 导入限额 / 路径安全 / CRC / .part 清理（批32）
    // ============================================================

    /// 创建测试 ZIP（条目名可含 `..`/绝对路径，用于路径安全负向用例）
    fn create_test_zip(path: &Path, entries: &[(&str, &[u8])]) {
        let file = File::create(path).unwrap();
        let mut writer = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default();
        for (name, data) in entries {
            writer.start_file(*name, options).unwrap();
            writer.write_all(data).unwrap();
        }
        writer.finish().unwrap();
    }

    #[test]
    fn test_import_zip_entry_count_limit() {
        let dir = unique_7z_dir("zip_count");
        let archive = dir.join("books.zip");
        create_test_zip(
            &archive,
            &[("a.txt", b"a"), ("b.txt", b"b"), ("c.txt", b"c")],
        );
        let limits = ArchiveLimits {
            max_entries: 2,
            ..ArchiveLimits::default()
        };
        let err = list_zip_book_files_with_limits(archive.to_str().unwrap(), &limits).unwrap_err();
        assert!(err.to_string().contains("条目数超限"), "{err}");
        let output = dir.join("out");
        let err = import_zip_file_with_limits(
            archive.to_str().unwrap(),
            output.to_str().unwrap(),
            &limits,
        )
        .unwrap_err();
        assert!(err.to_string().contains("条目数超限"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_zip_entry_size_limit_and_part_cleanup() {
        let dir = unique_7z_dir("zip_entrysize");
        let archive = dir.join("books.zip");
        create_test_zip(&archive, &[("novel.txt", b"12345")]);
        let limits = ArchiveLimits {
            max_entry_size: 4,
            ..ArchiveLimits::default()
        };
        let output = dir.join("out");
        fs::create_dir_all(&output).unwrap();
        fs::write(output.join("novel.txt"), b"keep existing").unwrap();
        let err = import_zip_file_with_limits(
            archive.to_str().unwrap(),
            output.to_str().unwrap(),
            &limits,
        )
        .unwrap_err();
        assert!(err.to_string().contains("单条目过大"), "{err}");
        // 失败回滚：既有输出文件不被触碰、无 .part、无半成品
        assert_eq!(
            fs::read(output.join("novel.txt")).unwrap(),
            b"keep existing"
        );
        assert_eq!(fs::read_dir(&output).unwrap().count(), 1);
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_zip_total_size_limit_and_part_cleanup() {
        let dir = unique_7z_dir("zip_totalsize");
        let archive = dir.join("books.zip");
        create_test_zip(&archive, &[("a.txt", b"123456"), ("b.txt", b"123456")]);
        let limits = ArchiveLimits {
            max_total_size: 10,
            ..ArchiveLimits::default()
        };
        let output = dir.join("out");
        fs::create_dir_all(&output).unwrap();
        fs::write(output.join("a.txt"), b"keep existing").unwrap();
        let err = import_zip_file_with_limits(
            archive.to_str().unwrap(),
            output.to_str().unwrap(),
            &limits,
        )
        .unwrap_err();
        assert!(err.to_string().contains("解压总量超限"), "{err}");
        assert_eq!(fs::read(output.join("a.txt")).unwrap(), b"keep existing");
        assert_eq!(fs::read_dir(&output).unwrap().count(), 1);
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_zip_input_size_limit() {
        let dir = unique_7z_dir("zip_inputsize");
        let archive = dir.join("books.zip");
        create_test_zip(&archive, &[("novel.txt", b"content")]);
        let limits = ArchiveLimits {
            max_input_size: 8,
            ..ArchiveLimits::default()
        };
        let err = import_zip_file_with_limits(
            archive.to_str().unwrap(),
            dir.join("out").to_str().unwrap(),
            &limits,
        )
        .unwrap_err();
        assert!(err.to_string().contains("ZIP 文件过大"), "{err}");
        let err = list_zip_book_files_with_limits(archive.to_str().unwrap(), &limits).unwrap_err();
        assert!(err.to_string().contains("ZIP 文件过大"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_zip_rejects_traversal_and_absolute_paths() {
        let dir = unique_7z_dir("zip_traversal");

        // 路径穿越：任一不安全条目 → 整包拒绝（含非书籍条目）
        let traversal = dir.join("traversal.zip");
        create_test_zip(&traversal, &[("../evil.txt", b"x")]);
        let err = import_zip_file(
            traversal.to_str().unwrap(),
            dir.join("out1").to_str().unwrap(),
        )
        .unwrap_err();
        assert!(err.to_string().contains("路径穿越"), "{err}");

        // 绝对路径
        let absolute = dir.join("absolute.zip");
        create_test_zip(&absolute, &[("/etc/passwd.txt", b"x")]);
        let err = list_zip_book_files(absolute.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("绝对路径"), "{err}");

        // 非书籍条目名不安全同样整包拒绝（与 7z check 全条目口径一致）
        let mixed = dir.join("mixed.zip");
        create_test_zip(&mixed, &[("novel.txt", b"ok"), ("../evil.png", b"x")]);
        let err = import_zip_file(mixed.to_str().unwrap(), dir.join("out2").to_str().unwrap())
            .unwrap_err();
        assert!(err.to_string().contains("路径穿越"), "{err}");
        assert!(!dir.join("out2").join("novel.txt").exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_zip_crc_corruption_cleans_part_files() {
        let dir = unique_7z_dir("zip_crc");
        let archive = dir.join("books.zip");
        let payload = b"unique-crc-marker-0123456789";
        {
            let file = File::create(&archive).unwrap();
            let mut writer = zip::ZipWriter::new(file);
            let options = zip::write::SimpleFileOptions::default()
                .compression_method(zip::CompressionMethod::Stored);
            writer.start_file("novel.txt", options).unwrap();
            writer.write_all(payload).unwrap();
            writer.finish().unwrap();
        }
        // 破坏条目数据（central directory 与声明大小不变）→ 读取期 CRC 校验失败
        let mut bytes = fs::read(&archive).unwrap();
        let pos = bytes
            .windows(payload.len())
            .position(|window| window == payload)
            .expect("定位测试载荷");
        bytes[pos] ^= 0xFF;
        fs::write(&archive, &bytes).unwrap();

        let output = dir.join("out");
        fs::create_dir_all(&output).unwrap();
        fs::write(output.join("novel.txt"), b"keep existing").unwrap();
        let err = import_zip_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        let msg = err.to_string();
        // [批32b P3-2] 精确到 zip crate 的校验错误文案：CRC 失败由 `zip`
        // 2.4 包装为 `io::Error(InvalidData, "Invalid checksum")`（该版本无
        // `InvalidChecksum` 变体），不做「CRC 或损坏」的宽松匹配；变体级
        // 断言见 `test_zip_crc_corruption_is_invalid_checksum_io_error`。
        assert!(
            msg.contains("Invalid checksum"),
            "CRC 损坏应报 zip 的 Invalid checksum，实际：{msg}"
        );
        // 失败回滚：既有输出文件不被触碰、无 .part、无半成品
        assert_eq!(
            fs::read(output.join("novel.txt")).unwrap(),
            b"keep existing"
        );
        assert_eq!(fs::read_dir(&output).unwrap().count(), 1);
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    /// CRC 失败在 `zip` 层的确切形态（[批32b P3-2] 精确断言）
    ///
    /// `zip 2.4.2` 无 `ZipError::InvalidChecksum` 变体：CRC 不匹配由
    /// `crc32::Crc32Reader` 在条目 EOF 返回
    /// `io::Error::new(InvalidData, "Invalid checksum")`。本用例锁定该底层
    /// 语义，防止上游升级改变错误形态后导入侧文案断言失真。
    #[test]
    fn test_zip_crc_corruption_is_invalid_checksum_io_error() {
        let dir = unique_7z_dir("zip_crc_kind");
        let archive = dir.join("books.zip");
        let payload = b"unique-crc-kind-0123456789";
        {
            let file = File::create(&archive).unwrap();
            let mut writer = zip::ZipWriter::new(file);
            let options = zip::write::SimpleFileOptions::default()
                .compression_method(zip::CompressionMethod::Stored);
            writer.start_file("novel.txt", options).unwrap();
            writer.write_all(payload).unwrap();
            writer.finish().unwrap();
        }
        let mut bytes = fs::read(&archive).unwrap();
        let pos = bytes
            .windows(payload.len())
            .position(|window| window == payload)
            .expect("定位测试载荷");
        bytes[pos] ^= 0xFF;
        fs::write(&archive, &bytes).unwrap();

        let file = File::open(&archive).unwrap();
        let mut archive = zip::ZipArchive::new(file).unwrap();
        let mut entry = archive.by_index(0).unwrap();
        let mut buf = Vec::new();
        let err = entry.read_to_end(&mut buf).unwrap_err();
        assert_eq!(
            err.kind(),
            std::io::ErrorKind::InvalidData,
            "CRC 失败应为 InvalidData，实际：{err:?}"
        );
        assert_eq!(err.to_string(), "Invalid checksum");
        let _ = fs::remove_dir_all(&dir);
    }

    /// 把 ZIP 中**所有条目**的压缩方法字段改写为 `method`（local header 与
    /// central directory 各一处，偏移分别固定为 8/10 字节）。
    ///
    /// 仅用于构造「声明 method 98（PPMd）」的恶意条目：`ZipWriter` 不提供
    /// PPMd 编码器，而读取侧只看头部 method 字段，因此改写合法包的 method
    /// 即可精确复现攻击面，无需伪造整个归档结构。
    fn rewrite_zip_compression_method(bytes: &mut [u8], method: u16) {
        let signatures: [(&[u8; 4], usize); 2] = [(b"PK\x03\x04", 8), (b"PK\x01\x02", 10)];
        for (signature, offset) in signatures {
            let mut cursor = 0;
            while cursor + 4 <= bytes.len() {
                let Some(pos) = bytes[cursor..]
                    .windows(4)
                    .position(|window| window == signature)
                else {
                    break;
                };
                let field = cursor + pos + offset;
                bytes[field..field + 2].copy_from_slice(&method.to_le_bytes());
                cursor = field + 2;
            }
        }
    }

    /// [P1-1 | zip 9] PPMd（method 98）条目 fail-closed：**不进入解码分支**
    ///
    /// zip 9 的 `default` features 新增 `ppmd`（2.4.2 没有）。PPMd 解码器按
    /// 条目数据流里的 2 字节参数决定模型内存（`1 MiB * (((params >> 4) & 0xFF)
    /// + 1)`，上限 256 MiB），且 `LazyDecompressor` 把分配推迟到**首次 read**：
    /// 一个声明解压后仅 1 字节的恶意条目能通过我方全部声明限额，首次读取时
    /// 仍瞬时提交最多 256 MiB，移动端可被反复触发 OOM/LMK。本仓与 7z 的既有
    /// 决策一致（剔除 ppmd 等重型默认 feature），manifest 改为
    /// `default-features = false` + 2.4.2 等价能力集。
    ///
    /// 测试红→绿口径：ppmd 启用时本用例会在解码阶段报 PPMd 参数/初始化错误；
    /// 剔除后 `zip` 在解压器实例化阶段直接返回
    /// `compression method not supported: 98`（`io::ErrorKind::Unsupported`），
    /// 不读取任何条目数据。声明面预检（列表）不触发解压器，仍能正常列出条目。
    #[test]
    fn test_zip_ppmd_method_is_rejected_without_decoder() {
        let dir = unique_7z_dir("zip_ppmd");
        let archive_path = dir.join("books.zip");
        create_test_zip(&archive_path, &[("novel.txt", b"legado-ppmd-safe")]);
        let mut bytes = fs::read(&archive_path).unwrap();
        rewrite_zip_compression_method(&mut bytes, 98);
        fs::write(&archive_path, &bytes).unwrap();

        // 列表只走中央目录声明面：恶意条目可被列出（证明它确实能通过声明限额）
        let listed = list_zip_book_files(archive_path.to_str().unwrap()).unwrap();
        assert_eq!(listed, vec!["novel.txt".to_string()]);

        // 底层语义：首次 read 即 Unsupported，且不产生任何解码输出
        let file = File::open(&archive_path).unwrap();
        let mut archive = zip::ZipArchive::new(file).unwrap();
        let mut entry = archive.by_index(0).unwrap();
        let mut buf = Vec::new();
        let err = entry.read_to_end(&mut buf).unwrap_err();
        assert_eq!(
            err.kind(),
            std::io::ErrorKind::Unsupported,
            "PPMd 条目应在解压器实例化阶段 fail-closed，实际：{err:?}"
        );
        assert!(
            err.to_string()
                .contains("compression method not supported: 98"),
            "错误必须明确指向不支持的压缩方法，实际：{err}"
        );
        assert!(buf.is_empty(), "拒绝路径不得产出任何解码字节");

        // 导入路径同样整包失败，且失败回滚不留下半成品
        let output = dir.join("out");
        let err =
            import_zip_file(archive_path.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        let msg = err.to_string();
        assert!(
            msg.contains("compression method not supported: 98"),
            "导入错误应透出明确的压缩方法不支持文案，实际：{msg}"
        );
        assert!(!output.join("novel.txt").exists(), "不得留下半成品");

        let _ = fs::remove_dir_all(&dir);
    }

    /// [P3-8 | zip 9] CP437 条目名解码回归：`name()` 的 `Result<Cow>` 解包路径
    ///
    /// 未设置 UTF-8 标志位（bit 11）的条目名按 CP437 解码：raw
    /// `b"caf\x82.txt"`（0x82 = é）应得到 `café.txt`。列表与导入都必须
    /// `into_owned()` 解包，不能把 `Ok("...")` 的 Debug 形态泄漏到输出名。
    /// 构造方式：先写 ASCII 占位名 `cafX.txt`（不置 UTF-8 标志），再把两处
    /// 名字中的 `X` 改写为 0x82——长度不变，local/central 偏移都不受影响。
    #[test]
    fn test_zip_cp437_entry_name_is_decoded_for_list_and_import() {
        let dir = unique_7z_dir("zip_cp437");
        let archive_path = dir.join("books.zip");
        create_test_zip(&archive_path, &[("cafX.txt", b"cp437-name")]);
        let mut bytes = fs::read(&archive_path).unwrap();
        let placeholder = b"cafX.txt";
        let mut patched = 0;
        let mut cursor = 0;
        while cursor + placeholder.len() <= bytes.len() {
            let Some(pos) = bytes[cursor..]
                .windows(placeholder.len())
                .position(|window| window == placeholder)
            else {
                break;
            };
            let at = cursor + pos;
            bytes[at + 3] = 0x82;
            patched += 1;
            cursor = at + placeholder.len();
        }
        assert!(
            patched >= 2,
            "local header 与 central directory 两处名字都应改写，实际 {patched}"
        );
        fs::write(&archive_path, &bytes).unwrap();

        let listed = list_zip_book_files(archive_path.to_str().unwrap()).unwrap();
        assert_eq!(
            listed,
            vec!["café.txt".to_string()],
            "列表应输出 CP437 解码后的名字（而不是 Ok(\"...\") 或乱码）"
        );

        let output = dir.join("out");
        let imported =
            import_zip_file(archive_path.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(imported.len(), 1, "{imported:?}");
        assert!(
            imported[0].ends_with("café.txt"),
            "导入路径应落到解码后的文件名，实际：{imported:?}"
        );
        assert_eq!(
            fs::read(output.join("café.txt")).unwrap(),
            b"cp437-name",
            "条目内容应按解码后的名字完整写出"
        );
        assert!(
            !output.join("cafX.txt").exists(),
            "不得残留 ASCII 占位名对应的文件"
        );

        let _ = fs::remove_dir_all(&dir);
    }

    /// [批32b P2-1 红→绿] 落位失败清理**全部**剩余 `.part` 且不丢弃既有输出
    ///
    /// 首个目标为目录 → 落位必然失败；旧实现消费式 `for (temp, out) in pending`
    /// 只删当前 temp 就 return，第二个条目（b.txt）的 `.part` 残留（红）。现在
    /// 清理全部剩余 temp，且既有 b.txt 内容不变（绿）。
    #[test]
    fn test_import_zip_landing_failure_cleans_all_parts_and_keeps_existing() {
        let dir = unique_7z_dir("zip_landing");
        let archive = dir.join("books.zip");
        create_test_zip(&archive, &[("a.txt", b"NEW-A"), ("b.txt", b"NEW-B")]);
        let output = dir.join("out");
        // a.txt 为目录（非常规文件） → 落位拒绝；b.txt 为既有文件 → 不得触碰
        fs::create_dir_all(output.join("a.txt")).unwrap();
        fs::write(output.join("a.txt").join("marker"), b"keep").unwrap();
        fs::write(output.join("b.txt"), b"OLD-B").unwrap();

        let err = import_zip_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("覆盖既有ZIP输出文件失败"), "{err}");
        assert_eq!(
            fs::read(output.join("a.txt").join("marker")).unwrap(),
            b"keep",
            "既有目录不得被移动/删除"
        );
        assert_eq!(
            fs::read(output.join("b.txt")).unwrap(),
            b"OLD-B",
            "既有输出文件不得被触碰"
        );
        assert_eq!(fs::read_dir(&output).unwrap().count(), 2);
        assert_no_part_files(&output);
        assert_no_backup_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    /// [批32b P2-1] 7z 落位失败同样清理全部 `.part`（共用 `land_pending_files`）
    #[test]
    fn test_import_7z_landing_failure_cleans_all_parts_and_keeps_existing() {
        let dir = unique_7z_dir("7z_landing");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("a.txt", b"NEW-A"), ("b.txt", b"NEW-B")],
            lzma2_methods(),
        );
        let output = dir.join("out");
        fs::create_dir_all(output.join("a.txt")).unwrap();
        fs::write(output.join("a.txt").join("marker"), b"keep").unwrap();
        fs::write(output.join("b.txt"), b"OLD-B").unwrap();

        let err = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("覆盖既有7z输出文件失败"), "{err}");
        assert_eq!(
            fs::read(output.join("a.txt").join("marker")).unwrap(),
            b"keep"
        );
        assert_eq!(fs::read(output.join("b.txt")).unwrap(), b"OLD-B");
        assert_eq!(fs::read_dir(&output).unwrap().count(), 2);
        assert_no_part_files(&output);
        assert_no_backup_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    /// [批32b P2-1 Windows 回滚] 先成功覆盖既有文件、后项落位失败 → 恢复备份
    ///
    /// Windows rename 不覆盖既有目标：旧实现「先删旧文件再 rename」，一旦后项
    /// 失败，前项的既有输出已永久丢失。现在覆盖前改名到备份，失败回滚 rename
    /// 回原文件；断言 a.txt 内容恢复为 OLD-A 且无 `.bak` 残留。
    #[cfg(windows)]
    #[test]
    fn test_import_zip_landing_failure_restores_backed_up_output() {
        let dir = unique_7z_dir("zip_landing_restore");
        let archive = dir.join("books.zip");
        create_test_zip(&archive, &[("a.txt", b"NEW-A"), ("b.txt", b"NEW-B")]);
        let output = dir.join("out");
        fs::create_dir_all(output.join("b.txt")).unwrap();
        fs::write(output.join("b.txt").join("marker"), b"keep").unwrap();
        fs::write(output.join("a.txt"), b"OLD-A").unwrap();

        let err = import_zip_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("覆盖既有ZIP输出文件失败"), "{err}");
        assert_eq!(
            fs::read(output.join("a.txt")).unwrap(),
            b"OLD-A",
            "前项已落位的既有输出必须从备份恢复"
        );
        assert_eq!(
            fs::read(output.join("b.txt").join("marker")).unwrap(),
            b"keep"
        );
        assert_no_part_files(&output);
        assert_no_backup_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    /// [批32b P2-1 Windows 回滚] 7z 同型：前项覆盖成功、后项失败 → 恢复备份
    #[cfg(windows)]
    #[test]
    fn test_import_7z_landing_failure_restores_backed_up_output() {
        let dir = unique_7z_dir("7z_landing_restore");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("a.txt", b"NEW-A"), ("b.txt", b"NEW-B")],
            lzma2_methods(),
        );
        let output = dir.join("out");
        fs::create_dir_all(output.join("b.txt")).unwrap();
        fs::write(output.join("b.txt").join("marker"), b"keep").unwrap();
        fs::write(output.join("a.txt"), b"OLD-A").unwrap();

        let err = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("覆盖既有7z输出文件失败"), "{err}");
        assert_eq!(fs::read(output.join("a.txt")).unwrap(), b"OLD-A");
        assert_eq!(
            fs::read(output.join("b.txt").join("marker")).unwrap(),
            b"keep"
        );
        assert_no_part_files(&output);
        assert_no_backup_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    /// [批32b P3-2] 「实际读取字节」限额分支：伪造中央目录声明大小
    ///
    /// 将 central directory 的 uncompressed size 改为 16（真实输出 4096），
    /// 声明预检放行（16 ≤ 1024）。
    ///
    /// [批43 | zip 9.5.1] 首个命中点变化：zip 9 读取器把「实际字节 > 声明
    /// uncompressed size」直接视为解码错误（`File is larger than its declared
    /// uncompressed size`），在读取阶段即 fail-closed；因此「按实际读取字节
    /// 计数触发 `ZIP 单条目超限`」不再是本夹具的首个错误（该分支保留为纵深
    /// 防御）。断言按「两种命中点都算通过」编写，并继续验证无 `.part` 残留。
    #[test]
    fn test_import_zip_rejects_forged_declared_size() {
        let dir = unique_7z_dir("zip_actual_limit");
        let archive = dir.join("books.zip");
        let payload = vec![b'A'; 4096];
        create_test_zip(&archive, &[("novel.txt", payload.as_slice())]);

        let mut bytes = fs::read(&archive).unwrap();
        let cd = bytes
            .windows(4)
            .position(|window| window == b"PK\x01\x02")
            .expect("定位中央目录");
        // central directory 布局：签名 4 + version made by 2 + version needed 2 +
        // flags 2 + method 2 + mtime 2 + mdate 2 + crc 4 → offset 20 起为
        // compressed size，24 起为 uncompressed size（均 LE u32）
        bytes[cd + 24..cd + 28].copy_from_slice(&16u32.to_le_bytes());
        fs::write(&archive, &bytes).unwrap();

        let limits = ArchiveLimits {
            max_entry_size: 1024,
            ..ArchiveLimits::default()
        };
        let output = dir.join("out");
        let err = import_zip_file_with_limits(
            archive.to_str().unwrap(),
            output.to_str().unwrap(),
            &limits,
        )
        .unwrap_err();
        let msg = err.to_string();
        assert!(
            msg.contains("ZIP 单条目超限") || msg.contains("declared uncompressed size"),
            "伪造声明大小应在实际字节复核或 zip 读取器处被拒绝，实际：{err}"
        );
        assert_no_part_files(&output);
        assert_eq!(fs::read_dir(&output).unwrap().count(), 0);
        let _ = fs::remove_dir_all(&dir);
    }

    /// 共用条目名校验：zip/rar/7z 同一实现、错误文案带格式标签
    #[test]
    fn test_validate_archive_entry_name_shared_labels() {
        for label in ["ZIP", "RAR", "7z"] {
            assert!(validate_archive_entry_name("dir/book.txt", label).is_ok());
            let err = validate_archive_entry_name("../evil.txt", label).unwrap_err();
            assert!(
                err.to_string().contains(label) && err.to_string().contains("路径穿越"),
                "{label}: {err}"
            );
            let err = validate_archive_entry_name("/abs/book.txt", label).unwrap_err();
            assert!(err.to_string().contains("绝对路径"), "{label}: {err}");
            let err = validate_archive_entry_name("C:\\\\book.txt", label).unwrap_err();
            assert!(err.to_string().contains("盘符路径"), "{label}: {err}");
        }
    }

    /// RAR 输入限额在解析前生效（批6a 起全平台统一实现，不再有平台桩）
    #[test]
    fn test_rar_input_size_limit_precheck() {
        let dir = unique_7z_dir("rar_inputsize");
        let path = dir.join("books.rar");
        fs::write(&path, vec![0u8; 64]).unwrap();
        let limits = ArchiveLimits {
            max_input_size: 8,
            ..ArchiveLimits::default()
        };
        let err = import_rar_file_with_limits(
            path.to_str().unwrap(),
            dir.join("out").to_str().unwrap(),
            None,
            &limits,
        )
        .unwrap_err();
        assert!(err.to_string().contains("RAR 文件过大"), "{err}");
        let err =
            list_rar_book_files_with_limits(path.to_str().unwrap(), None, &limits).unwrap_err();
        assert!(err.to_string().contains("RAR 文件过大"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    // ============================================================
    // RAR 导入/列表测试（批6a：纯 Rust `rars`，夹具见 tests/fixtures/）
    // ============================================================

    /// 把 `tests/fixtures/` 下的 RAR 夹具复制到测试临时目录
    fn copy_rar_fixture(dir: &Path, name: &str) -> PathBuf {
        let src = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("tests")
            .join("fixtures")
            .join(name);
        let dst = dir.join(name);
        fs::copy(&src, &dst).unwrap_or_else(|e| panic!("复制夹具失败 [{}]: {e}", src.display()));
        dst
    }

    #[test]
    fn test_rar5_store_list_and_import() {
        let dir = unique_7z_dir("rar5_store");
        let archive = copy_rar_fixture(&dir, "rar5_store.rar");
        let archive_str = archive.to_str().unwrap();

        let files = list_rar_book_files(archive_str, None).unwrap();
        assert_eq!(files, vec!["novel.txt", "book.epub"]);

        let output = dir.join("out");
        let extracted = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap();
        assert_eq!(extracted.len(), 2);
        assert_eq!(
            fs::read_to_string(output.join("novel.txt")).unwrap(),
            "RAR5 store 测试内容\n"
        );
        assert_eq!(
            fs::read(output.join("book.epub")).unwrap(),
            b"EPUB-RAR5-DATA"
        );
        assert!(!output.join("readme.md").exists());
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_rar5_compressed_and_solid_import() {
        let dir = unique_7z_dir("rar5_compressed");
        let archive = copy_rar_fixture(&dir, "rar5_compressed.rar");
        let archive_str = archive.to_str().unwrap();
        assert_eq!(
            list_rar_book_files(archive_str, None).unwrap(),
            vec!["第一章.txt", "第二部.epub"]
        );
        let output = dir.join("out");
        let extracted = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap();
        assert_eq!(extracted.len(), 2);
        assert_eq!(
            fs::read_to_string(output.join("第一章.txt")).unwrap(),
            "第一章 开始\n".repeat(120)
        );
        assert_eq!(
            fs::read_to_string(output.join("第二部.epub")).unwrap(),
            "compressed epub payload ".repeat(30)
        );
        assert!(!output.join("notes.md").exists());
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);

        // 固实 RAR5：非书籍条目（notes.md/cover.png）夹在书籍条目之间，
        // 逐条流式读取必须正确解码固实历史并只落盘书籍文件
        let dir = unique_7z_dir("rar5_solid");
        let archive = copy_rar_fixture(&dir, "rar5_solid.rar");
        let archive_str = archive.to_str().unwrap();
        assert_eq!(
            list_rar_book_files(archive_str, None).unwrap(),
            vec!["solid_novel.txt", "solid_epub.epub"]
        );
        let output = dir.join("out");
        let extracted = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap();
        assert_eq!(extracted.len(), 2);
        let shared = "solid common prefix 固实压缩共享历史 ".repeat(40);
        assert_eq!(
            fs::read_to_string(output.join("solid_novel.txt")).unwrap(),
            format!("{shared} novel body")
        );
        assert_eq!(
            fs::read_to_string(output.join("solid_epub.epub")).unwrap(),
            format!("{shared} epub body")
        );
        assert!(!output.join("notes.md").exists());
        assert!(!output.join("cover.png").exists());
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_rar4_store_and_compressed_import() {
        let dir = unique_7z_dir("rar4_store");
        let archive = copy_rar_fixture(&dir, "rar4_store.rar");
        let archive_str = archive.to_str().unwrap();
        assert_eq!(
            list_rar_book_files(archive_str, None).unwrap(),
            vec!["rar_normal.txt"]
        );
        let output = dir.join("out");
        let extracted = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap();
        assert_eq!(extracted.len(), 1);
        assert_eq!(
            fs::read_to_string(output.join("rar_normal.txt")).unwrap(),
            "RAR 回归中文正文 rar regression\n"
        );
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);

        // RAR4 压缩（V29 LZSS/PPMd）+ 传统 Unicode 中文文件名
        let dir = unique_7z_dir("rar4_compressed");
        let archive = copy_rar_fixture(&dir, "rar4_compressed.rar");
        let archive_str = archive.to_str().unwrap();
        assert_eq!(
            list_rar_book_files(archive_str, None).unwrap(),
            vec!["rar4_novel.txt", "中文书名.txt"]
        );
        let output = dir.join("out");
        let extracted = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap();
        assert_eq!(extracted.len(), 2);
        let expected = "RAR4 压缩正文内容\n".repeat(80);
        assert_eq!(
            fs::read_to_string(output.join("rar4_novel.txt")).unwrap(),
            expected
        );
        assert_eq!(
            fs::read_to_string(output.join("中文书名.txt")).unwrap(),
            expected
        );
        assert!(!output.join("readme.md").exists());
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);

        // RAR4 固实
        let dir = unique_7z_dir("rar4_solid");
        let archive = copy_rar_fixture(&dir, "rar4_solid.rar");
        let archive_str = archive.to_str().unwrap();
        assert_eq!(
            list_rar_book_files(archive_str, None).unwrap(),
            vec!["rar4_solid_novel.txt"]
        );
        let output = dir.join("out");
        let extracted = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap();
        assert_eq!(extracted.len(), 1);
        let shared = "RAR4 solid shared history 固实 ".repeat(40);
        assert_eq!(
            fs::read_to_string(output.join("rar4_solid_novel.txt")).unwrap(),
            format!("{shared} novel")
        );
        assert!(!output.join("preface.md").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_rar_encrypted_requires_correct_password() {
        let dir = unique_7z_dir("rar_encrypted");
        let archive = copy_rar_fixture(&dir, "rar5_encrypted.rar");
        let archive_str = archive.to_str().unwrap();

        // 明文头：无密码仍可列出条目名，但解压必须失败且清理 `.part`
        assert_eq!(
            list_rar_book_files(archive_str, None).unwrap(),
            vec!["secret.txt", "secret2.epub"]
        );
        let output = dir.join("out_nopw");
        let err = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap_err();
        let msg = err.to_string();
        assert!(
            msg.contains("密码") || msg.contains("加密"),
            "无密码解压加密 RAR 应报密码错误: {err}"
        );
        assert_no_part_files(&output);

        let output = dir.join("out_badpw");
        let err =
            import_rar_file(archive_str, output.to_str().unwrap(), Some("wrong")).unwrap_err();
        assert!(
            err.to_string().contains("密码") || err.to_string().contains("加密"),
            "错误密码应报密码错误: {err}"
        );
        assert_no_part_files(&output);

        let output = dir.join("out_ok");
        let extracted =
            import_rar_file(archive_str, output.to_str().unwrap(), Some("legado-pass")).unwrap();
        assert_eq!(extracted.len(), 2);
        assert_eq!(
            fs::read_to_string(output.join("secret.txt")).unwrap(),
            "加密 RAR5 内容\n"
        );
        assert_eq!(
            fs::read_to_string(output.join("secret2.epub")).unwrap(),
            "secret epub payload"
        );
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);

        // 头部加密：无密码无法列出条目，有密码可正常列出/解压
        let dir = unique_7z_dir("rar_header_encrypted");
        let archive = copy_rar_fixture(&dir, "rar5_header_encrypted.rar");
        let archive_str = archive.to_str().unwrap();
        let err = list_rar_book_files(archive_str, None).unwrap_err();
        assert!(
            err.to_string().contains("密码") || err.to_string().contains("加密"),
            "加密头无密码应失败: {err}"
        );
        assert_eq!(
            list_rar_book_files(archive_str, Some("legado-pass")).unwrap(),
            vec!["hidden.txt"]
        );
        let output = dir.join("out");
        let extracted =
            import_rar_file(archive_str, output.to_str().unwrap(), Some("legado-pass")).unwrap();
        assert_eq!(extracted.len(), 1);
        assert_eq!(
            fs::read_to_string(output.join("hidden.txt")).unwrap(),
            "隐藏文件名内容\n"
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_rar_rejects_traversal_and_absolute_names() {
        let dir = unique_7z_dir("rar_traversal");
        let archive = copy_rar_fixture(&dir, "rar5_traversal.rar");
        let archive_str = archive.to_str().unwrap();
        let err = list_rar_book_files(archive_str, None).unwrap_err();
        assert!(
            err.to_string().contains("路径穿越"),
            "列表应拒绝路径穿越条目: {err}"
        );
        let output = dir.join("out");
        let err = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap_err();
        assert!(
            err.to_string().contains("路径穿越"),
            "导入应整包拒绝路径穿越条目: {err}"
        );
        assert!(!output.join("good.txt").exists());
        assert!(!dir.join("evil.txt").exists());
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);

        let dir = unique_7z_dir("rar_absolute");
        let archive = copy_rar_fixture(&dir, "rar5_absolute.rar");
        let archive_str = archive.to_str().unwrap();
        let err = list_rar_book_files(archive_str, None).unwrap_err();
        assert!(
            err.to_string().contains("绝对路径"),
            "列表应拒绝绝对路径条目: {err}"
        );
        let output = dir.join("out");
        let err = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap_err();
        assert!(err.to_string().contains("绝对路径"), "{err}");
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_rar_multi_volume_rejected() {
        let dir = unique_7z_dir("rar_volume");
        let archive = copy_rar_fixture(&dir, "rar5_volume_part1.rar");
        let archive_str = archive.to_str().unwrap();
        let err = list_rar_book_files(archive_str, None).unwrap_err();
        assert!(
            err.to_string().contains("不支持分卷 RAR"),
            "分卷 RAR 应明确拒绝: {err}"
        );
        let output = dir.join("out");
        let err = import_rar_file(archive_str, output.to_str().unwrap(), None).unwrap_err();
        assert!(err.to_string().contains("不支持分卷 RAR"), "{err}");
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_rar_corrupt_and_invalid_input() {
        let dir = unique_7z_dir("rar_corrupt");
        // 截断归档：打开期失败
        let full = fs::read(
            Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("tests")
                .join("fixtures")
                .join("rar5_store.rar"),
        )
        .unwrap();
        let truncated = dir.join("truncated.rar");
        fs::write(&truncated, &full[..full.len() / 2]).unwrap();
        let err = list_rar_book_files(truncated.to_str().unwrap(), None).unwrap_err();
        assert!(
            err.to_string().contains("无法打开RAR文件"),
            "截断 RAR 应打开失败: {err}"
        );
        let output = dir.join("out_truncated");
        let err = import_rar_file(truncated.to_str().unwrap(), output.to_str().unwrap(), None)
            .unwrap_err();
        assert!(err.to_string().contains("无法打开RAR文件"), "{err}");
        assert_no_part_files(&output);

        // 非 RAR 内容：签名错误
        let not_rar = dir.join("not.rar");
        fs::write(&not_rar, b"definitely not a rar archive").unwrap();
        let err = list_rar_book_files(not_rar.to_str().unwrap(), None).unwrap_err();
        assert!(err.to_string().contains("无法打开RAR文件"), "{err}");

        // 数据区 CRC 损坏：读取期失败并清理 `.part`（仅当夹具含 stored 条目）
        let mut corrupted = full.clone();
        let payload_pos = corrupted
            .windows(b"RAR5 store".len())
            .position(|w| w == b"RAR5 store")
            .expect("定位夹具 payload");
        corrupted[payload_pos] ^= 0xFF;
        let corrupt_path = dir.join("corrupt.rar");
        fs::write(&corrupt_path, &corrupted).unwrap();
        let output = dir.join("out_corrupt");
        let err = import_rar_file(
            corrupt_path.to_str().unwrap(),
            output.to_str().unwrap(),
            None,
        )
        .unwrap_err();
        let msg = err.to_string();
        assert!(
            msg.contains("校验失败") || msg.contains("CRC"),
            "损坏 RAR 应报校验失败: {err}"
        );
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_rar_limits_entry_total_and_count() {
        let dir = unique_7z_dir("rar_limits");
        let archive = copy_rar_fixture(&dir, "rar5_store.rar");
        let archive_str = archive.to_str().unwrap();

        // 单条目上限（声明值预检）
        let limits = ArchiveLimits {
            max_entry_size: 8,
            ..ArchiveLimits::default()
        };
        let output = dir.join("out_entry");
        let err = import_rar_file_with_limits(archive_str, output.to_str().unwrap(), None, &limits)
            .unwrap_err();
        assert!(err.to_string().contains("RAR 单条目过大"), "{err}");
        let err = list_rar_book_files_with_limits(archive_str, None, &limits).unwrap_err();
        assert!(err.to_string().contains("RAR 单条目过大"), "{err}");
        assert_no_part_files(&output);

        // 声明总量上限（3 个条目合计）
        let limits = ArchiveLimits {
            max_total_size: 16,
            ..ArchiveLimits::default()
        };
        let err = import_rar_file_with_limits(archive_str, output.to_str().unwrap(), None, &limits)
            .unwrap_err();
        assert!(
            err.to_string().contains("RAR 解压总量超限"),
            "总量超限应拒绝: {err}"
        );
        let err = list_rar_book_files_with_limits(archive_str, None, &limits).unwrap_err();
        assert!(err.to_string().contains("RAR 解压总量超限"), "{err}");

        // 条目数上限
        let limits = ArchiveLimits {
            max_entries: 1,
            ..ArchiveLimits::default()
        };
        let err = import_rar_file_with_limits(archive_str, output.to_str().unwrap(), None, &limits)
            .unwrap_err();
        assert!(err.to_string().contains("RAR 条目数超限"), "{err}");
        let err = list_rar_book_files_with_limits(archive_str, None, &limits).unwrap_err();
        assert!(err.to_string().contains("RAR 条目数超限"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    // ============================================================
    // 7z 导入测试（批24）
    // ============================================================

    use sevenz_rust2::{
        ArchiveEntry as SevenZEntry, ArchiveWriter, EncoderConfiguration, EncoderMethod,
        SourceReader,
    };
    use std::io::Cursor;

    /// 唯一临时目录（并发测试不撞名）
    fn unique_7z_dir(tag: &str) -> PathBuf {
        use std::sync::atomic::{AtomicU64, Ordering};
        static COUNTER: AtomicU64 = AtomicU64::new(0);
        let seq = COUNTER.fetch_add(1, Ordering::Relaxed);
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let dir = std::env::temp_dir().join(format!(
            "legado_7z_{tag}_{}_{}_{}",
            std::process::id(),
            nanos,
            seq
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn lzma2_methods() -> Vec<EncoderConfiguration> {
        vec![EncoderConfiguration::new(EncoderMethod::LZMA2)]
    }

    /// 断言目录内无 `.part` 残留（失败回滚检查）
    fn assert_no_part_files(dir: &Path) {
        let parts: Vec<String> = fs::read_dir(dir)
            .map(|entries| {
                entries
                    .filter_map(|entry| entry.ok())
                    .map(|entry| entry.file_name().to_string_lossy().to_string())
                    .filter(|name| name.ends_with(".part"))
                    .collect()
            })
            .unwrap_or_default();
        assert!(parts.is_empty(), "失败回滚后残留 .part: {parts:?}");
    }

    /// 断言目录内无 `.bak` 残留（Windows 覆盖备份的失败回滚检查，批32b P2-1）
    fn assert_no_backup_files(dir: &Path) {
        let backups: Vec<String> = fs::read_dir(dir)
            .map(|entries| {
                entries
                    .filter_map(|entry| entry.ok())
                    .map(|entry| entry.file_name().to_string_lossy().to_string())
                    .filter(|name| name.ends_with(".bak"))
                    .collect()
            })
            .unwrap_or_default();
        assert!(backups.is_empty(), "落位回滚后残留备份: {backups:?}");
    }

    /// 非 solid 7z 夹具
    fn create_test_7z(
        path: &Path,
        entries: &[(&str, &[u8])],
        methods: Vec<EncoderConfiguration>,
    ) -> PathBuf {
        let mut writer = ArchiveWriter::create(path).unwrap();
        writer.set_content_methods(methods);
        for (name, content) in entries {
            writer
                .push_archive_entry(SevenZEntry::new_file(name), Some(*content))
                .unwrap();
        }
        writer.finish().unwrap();
        path.to_path_buf()
    }

    /// 含「无流零字节」条目的 7z 夹具
    ///
    /// `for_each_entries` 先访问各压缩块内的条目，最后统一访问无流零字节条目；
    /// `None` 内容即生成无流条目，用于回归 list/import 去重命名一致性。
    fn create_test_7z_with_no_stream_entries(
        path: &Path,
        entries: &[(&str, Option<&[u8]>)],
        methods: Vec<EncoderConfiguration>,
    ) -> PathBuf {
        let mut writer = ArchiveWriter::create(path).unwrap();
        writer.set_content_methods(methods);
        for (name, content) in entries {
            match content {
                Some(bytes) => {
                    writer
                        .push_archive_entry(SevenZEntry::new_file(name), Some(*bytes))
                        .unwrap();
                }
                None => {
                    writer
                        .push_archive_entry::<Cursor<&[u8]>>(SevenZEntry::new_file(name), None)
                        .unwrap();
                }
            }
        }
        writer.finish().unwrap();
        path.to_path_buf()
    }

    /// solid 7z 夹具（所有条目共用一个压缩块，回归「非书籍条目必须 drain」）
    fn create_solid_test_7z(
        path: &Path,
        entries: &[(&str, &[u8])],
        methods: Vec<EncoderConfiguration>,
    ) -> PathBuf {
        let mut writer = ArchiveWriter::create(path).unwrap();
        writer.set_content_methods(methods);
        let archive_entries: Vec<SevenZEntry> = entries
            .iter()
            .map(|(name, _)| SevenZEntry::new_file(name))
            .collect();
        let readers: Vec<SourceReader<Cursor<Vec<u8>>>> = entries
            .iter()
            .map(|(_, content)| SourceReader::new(Cursor::new(content.to_vec())))
            .collect();
        writer
            .push_archive_entries(archive_entries, readers)
            .unwrap();
        writer.finish().unwrap();
        path.to_path_buf()
    }

    #[test]
    fn test_import_7z_lzma2_basic() {
        let dir = unique_7z_dir("lzma2");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[
                ("novel.txt", "Hello 7z World".as_bytes()),
                ("sub/book.epub", b"EPUB content"),
                ("readme.md", b"not a book"),
            ],
            lzma2_methods(),
        );
        let output = dir.join("out");

        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 2);
        assert!(output.join("novel.txt").exists());
        assert!(output.join("book.epub").exists());
        assert_eq!(
            fs::read_to_string(output.join("novel.txt")).unwrap(),
            "Hello 7z World"
        );
        assert!(!output.join("readme.md").exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_lzma_basic() {
        let dir = unique_7z_dir("lzma");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("novel.txt", "LZMA 内容".as_bytes())],
            vec![EncoderConfiguration::new(EncoderMethod::LZMA)],
        );
        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(
            fs::read_to_string(output.join("novel.txt")).unwrap(),
            "LZMA 内容"
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_copy_basic() {
        let dir = unique_7z_dir("copy");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("novel.txt", b"COPY content")],
            vec![EncoderConfiguration::new(EncoderMethod::COPY)],
        );
        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(
            fs::read_to_string(output.join("novel.txt")).unwrap(),
            "COPY content"
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_bcj_filter() {
        let dir = unique_7z_dir("bcj");
        let payload: Vec<u8> = (0..2048u32)
            .map(|i| if i % 5 == 0 { 0xE8 } else { (i % 251) as u8 })
            .collect();
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("novel.txt", payload.as_slice())],
            vec![
                EncoderConfiguration::new(EncoderMethod::BCJ_X86_FILTER),
                EncoderConfiguration::new(EncoderMethod::LZMA2),
            ],
        );
        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(fs::read(output.join("novel.txt")).unwrap(), payload);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_solid_mixed_entries() {
        let dir = unique_7z_dir("solid");
        let archive = create_solid_test_7z(
            &dir.join("books.7z"),
            &[
                ("notes.md", b"non-book payload that must be drained"),
                ("novel.txt", "solid 正文".as_bytes()),
                ("cover.png", b"\x89PNG\r\n\x1a\n"),
            ],
            lzma2_methods(),
        );
        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(
            fs::read_to_string(output.join("novel.txt")).unwrap(),
            "solid 正文"
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_chinese_space_uppercase() {
        let dir = unique_7z_dir("names");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[
                ("中文 书名.TXT", "中文内容".as_bytes()),
                ("目录/Book.EPUB", b"EPUB"),
            ],
            lzma2_methods(),
        );
        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 2);
        assert_eq!(
            fs::read_to_string(output.join("中文 书名.TXT")).unwrap(),
            "中文内容"
        );
        assert!(output.join("Book.EPUB").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_empty_archive() {
        let dir = unique_7z_dir("empty");
        let archive = create_test_7z(&dir.join("empty.7z"), &[], lzma2_methods());
        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert!(files.is_empty());
        assert!(output.exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_list_7z_book_files() {
        let dir = unique_7z_dir("list");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[
                ("a.txt", b"a"),
                ("sub/b.epub", b"b"),
                ("c.jpg", b"c"),
                ("中文.txt", b"d"),
            ],
            lzma2_methods(),
        );
        let files = list_7z_book_files(archive.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 3);
        assert!(files.contains(&"a.txt".to_string()));
        assert!(files.contains(&"b.epub".to_string()));
        assert!(files.contains(&"中文.txt".to_string()));
        assert!(!files.contains(&"c.jpg".to_string()));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_rejects_traversal() {
        let dir = unique_7z_dir("traversal");
        let archive = create_test_7z(
            &dir.join("evil.7z"),
            &[("../evil.txt", b"evil")],
            lzma2_methods(),
        );
        let output = dir.join("out");
        let err = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("路径穿越"), "{err}");
        assert!(!dir.join("evil.txt").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_rejects_absolute_and_drive_paths() {
        let dir = unique_7z_dir("absolute");
        let absolute = create_test_7z(
            &dir.join("abs.7z"),
            &[("/tmp/evil.txt", b"evil")],
            lzma2_methods(),
        );
        let err = import_7z_file(
            absolute.to_str().unwrap(),
            dir.join("out1").to_str().unwrap(),
        )
        .unwrap_err();
        assert!(err.to_string().contains("绝对路径"), "{err}");

        let drive = create_test_7z(
            &dir.join("drive.7z"),
            &[("C:\\evil.txt", b"evil")],
            lzma2_methods(),
        );
        let err = import_7z_file(drive.to_str().unwrap(), dir.join("out2").to_str().unwrap())
            .unwrap_err();
        assert!(err.to_string().contains("盘符路径"), "{err}");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_entry_count_limit() {
        let dir = unique_7z_dir("count");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("a.txt", b"a"), ("b.txt", b"b"), ("c.txt", b"c")],
            lzma2_methods(),
        );
        let limits = ArchiveLimits {
            max_entries: 2,
            ..ArchiveLimits::default()
        };
        let err = list_7z_book_files_with_limits(archive.to_str().unwrap(), &limits).unwrap_err();
        assert!(err.to_string().contains("条目数超限"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_entry_size_limit() {
        let dir = unique_7z_dir("entrysize");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("novel.txt", b"12345")],
            lzma2_methods(),
        );
        let limits = ArchiveLimits {
            max_entry_size: 4,
            ..ArchiveLimits::default()
        };
        let output = dir.join("out");
        fs::create_dir_all(&output).unwrap();
        fs::write(output.join("novel.txt"), b"keep existing").unwrap();
        let err = import_7z_file_with_limits(
            archive.to_str().unwrap(),
            output.to_str().unwrap(),
            &limits,
        )
        .unwrap_err();
        assert!(err.to_string().contains("单条目过大"), "{err}");
        // 失败回滚：既有输出文件不被触碰、无 .part、无半成品
        assert_eq!(
            fs::read(output.join("novel.txt")).unwrap(),
            b"keep existing"
        );
        assert_eq!(fs::read_dir(&output).unwrap().count(), 1);
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_total_size_limit() {
        let dir = unique_7z_dir("totalsize");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("a.txt", b"123456"), ("b.txt", b"123456")],
            lzma2_methods(),
        );
        let limits = ArchiveLimits {
            max_total_size: 10,
            ..ArchiveLimits::default()
        };
        let output = dir.join("out");
        fs::create_dir_all(&output).unwrap();
        fs::write(output.join("a.txt"), b"keep existing").unwrap();
        let err = import_7z_file_with_limits(
            archive.to_str().unwrap(),
            output.to_str().unwrap(),
            &limits,
        )
        .unwrap_err();
        assert!(err.to_string().contains("解压总量超限"), "{err}");
        // 失败回滚：既有输出文件不被触碰、无 .part、无半成品
        assert_eq!(fs::read(output.join("a.txt")).unwrap(), b"keep existing");
        assert_eq!(fs::read_dir(&output).unwrap().count(), 1);
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_dictionary_limit() {
        let dir = unique_7z_dir("dict");
        let mut options = sevenz_rust2::encoder_options::Lzma2Options::from_level(5);
        options.set_dictionary_size(1 << 20);
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("novel.txt", b"dictionary limit")],
            vec![options.into()],
        );
        let limits = ArchiveLimits {
            max_dict_size: 64 * 1024,
            ..ArchiveLimits::default()
        };
        let err = list_7z_book_files_with_limits(archive.to_str().unwrap(), &limits).unwrap_err();
        assert!(err.to_string().contains("字典超限"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    /// 内容加密 7z 夹具（header 明文，AES256-SHA256 + LZMA2，密码 "secret"）
    ///
    /// 由 sevenz-rust2 0.24 生成后内联，避免测试依赖 `aes256` feature
    /// （生产依赖保持 `default-features=false`，不引入重复 crypto 版本）。
    const ENCRYPTED_CONTENT_7Z: &[u8] = &[
        0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04, 0x63, 0x75, 0x68, 0xBB, 0x10, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x69, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x9A, 0x72,
        0x1D, 0xC0, 0x2E, 0x5C, 0x51, 0x2F, 0xD3, 0x5A, 0xCA, 0xDF, 0x39, 0xED, 0x87, 0x9F, 0x21,
        0xEE, 0x6E, 0xBB, 0x01, 0x04, 0x06, 0x00, 0x01, 0x09, 0x10, 0x0A, 0x01, 0xBE, 0x4F, 0x59,
        0x9F, 0x00, 0x07, 0x0B, 0x01, 0x00, 0x02, 0x24, 0x06, 0xF1, 0x07, 0x01, 0x22, 0xC8, 0xFF,
        0x4D, 0x57, 0x85, 0xA7, 0xDC, 0x5C, 0x73, 0x56, 0x92, 0x47, 0xB7, 0xFE, 0x2F, 0x70, 0x9A,
        0xD7, 0x6D, 0x6B, 0xC6, 0x0F, 0x91, 0x7E, 0xD8, 0x83, 0x96, 0x06, 0xFC, 0x7A, 0xF3, 0x65,
        0xDC, 0x38, 0x21, 0x21, 0x01, 0x16, 0x01, 0x00, 0x0C, 0x0A, 0x06, 0x00, 0x08, 0x0A, 0x01,
        0xE5, 0xE8, 0xA2, 0x5C, 0x00, 0x00, 0x05, 0x01, 0x11, 0x15, 0x00, 0x6E, 0x00, 0x6F, 0x00,
        0x76, 0x00, 0x65, 0x00, 0x6C, 0x00, 0x2E, 0x00, 0x74, 0x00, 0x78, 0x00, 0x74, 0x00, 0x00,
        0x00, 0x00, 0x00,
    ];

    #[test]
    fn test_import_7z_encrypted_content_rejected() {
        let dir = unique_7z_dir("encrypted");
        let path = dir.join("secret.7z");
        fs::write(&path, ENCRYPTED_CONTENT_7Z).unwrap();

        let err = list_7z_book_files(path.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("加密 7z"), "{err}");
        let err =
            import_7z_file(path.to_str().unwrap(), dir.join("out").to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("加密 7z"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_crc_corruption() {
        let dir = unique_7z_dir("crc");
        let path = dir.join("corrupt.7z");
        let content = vec![0x5Au8; 4096];
        create_test_7z(
            &path,
            &[("novel.txt", content.as_slice())],
            vec![EncoderConfiguration::new(EncoderMethod::COPY)],
        );
        let mut bytes = fs::read(&path).unwrap();
        // 签名头 32 字节之后即 packed stream；翻一个字节触发 CRC 校验失败
        assert!(bytes.len() > 64);
        bytes[40] ^= 0xFF;
        let corrupt = dir.join("corrupt2.7z");
        fs::write(&corrupt, &bytes).unwrap();

        let output = dir.join("out");
        fs::create_dir_all(&output).unwrap();
        fs::write(output.join("novel.txt"), b"keep existing").unwrap();
        let err = import_7z_file(corrupt.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        let msg = err.to_string();
        assert!(msg.contains("CRC") || msg.contains("校验"), "{msg}");
        // 失败回滚：既有输出文件不被触碰、无 .part、无半成品
        assert_eq!(
            fs::read(output.join("novel.txt")).unwrap(),
            b"keep existing"
        );
        assert_eq!(fs::read_dir(&output).unwrap().count(), 1);
        assert_no_part_files(&output);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_truncated_and_not_7z() {
        let dir = unique_7z_dir("truncated");
        let path = dir.join("books.7z");
        create_test_7z(&path, &[("novel.txt", b"truncate me")], lzma2_methods());
        let bytes = fs::read(&path).unwrap();
        let truncated = dir.join("truncated.7z");
        fs::write(&truncated, &bytes[..bytes.len() - 10]).unwrap();
        assert!(import_7z_file(
            truncated.to_str().unwrap(),
            dir.join("out1").to_str().unwrap()
        )
        .is_err());

        let not_7z = dir.join("fake.7z");
        fs::write(&not_7z, b"this is not a 7z archive").unwrap();
        let err = list_7z_book_files(not_7z.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("7z"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_overwrites_existing_output() {
        let dir = unique_7z_dir("overwrite");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("novel.txt", b"new content")],
            lzma2_methods(),
        );
        let output = dir.join("out");
        fs::create_dir_all(&output).unwrap();
        fs::write(output.join("novel.txt"), b"old content").unwrap();

        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(
            fs::read_to_string(output.join("novel.txt")).unwrap(),
            "new content"
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_multi_volume_rejected() {
        let dir = unique_7z_dir("volume");
        let path = dir.join("books.7z.001");
        fs::write(&path, b"7z\xBC\xAF\x27\x1C").unwrap();
        let err = list_7z_book_files(path.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("分卷"), "{err}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_check_7z_method_unsupported_and_dict() {
        let limits = ArchiveLimits::default();
        let err = check_7z_method(EncoderMethod::ID_PPMD, &[], &limits).unwrap_err();
        assert!(err.to_string().contains("PPMd"), "{err}");
        let err = check_7z_method(EncoderMethod::ID_BZIP2, &[], &limits).unwrap_err();
        assert!(err.to_string().contains("BZip2"), "{err}");
        let err = check_7z_method(EncoderMethod::ID_AES256_SHA256, &[], &limits).unwrap_err();
        assert!(err.to_string().contains("加密"), "{err}");
        // LZMA props[1..5] = 256 MiB → 超过 128 MiB 默认上限
        let mut props = vec![0u8; 5];
        props[1..5].copy_from_slice(&(256u32 * 1024 * 1024).to_le_bytes());
        let err = check_7z_method(EncoderMethod::ID_LZMA, &props, &limits).unwrap_err();
        assert!(err.to_string().contains("字典超限"), "{err}");
        // LZMA2 p=31 → 192 MiB，超限；p=41 按无定义视为超限
        assert!(check_7z_method(EncoderMethod::ID_LZMA2, &[31], &limits).is_err());
        assert!(check_7z_method(EncoderMethod::ID_LZMA2, &[41], &limits).is_err());
        assert!(check_7z_method(EncoderMethod::ID_LZMA2, &[30], &limits).is_ok());
        assert!(check_7z_method(EncoderMethod::ID_COPY, &[], &limits).is_ok());
    }

    // ============================================================
    // 批24b：签名头预检（头解码 OOM 低成本缓解）
    // ============================================================

    /// 构造仅含 32 字节签名头的伪 7z（NextHeaderSize 可控）
    fn forged_7z_header(next_header_size: u64) -> Vec<u8> {
        let mut bytes = vec![0u8; SEVEN_Z_SIGNATURE_HEADER_SIZE];
        bytes[..SEVEN_Z_SIGNATURE.len()].copy_from_slice(&SEVEN_Z_SIGNATURE);
        bytes[6] = 0; // version major
        bytes[7] = 4; // version minor
        bytes[20..28].copy_from_slice(&next_header_size.to_le_bytes());
        bytes
    }

    #[test]
    fn test_precheck_7z_header_size_boundary() {
        let dir = unique_7z_dir("header-boundary");
        let at_limit = dir.join("at_limit.7z");
        fs::write(&at_limit, forged_7z_header(SEVEN_Z_MAX_HEADER_SIZE)).unwrap();
        assert!(precheck_7z_signature_header(at_limit.to_str().unwrap()).is_ok());

        let over_limit = dir.join("over_limit.7z");
        fs::write(&over_limit, forged_7z_header(SEVEN_Z_MAX_HEADER_SIZE + 1)).unwrap();
        let err = precheck_7z_signature_header(over_limit.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("头部过大"), "{err}");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_precheck_7z_header_rejects_bad_signature_and_short_file() {
        let dir = unique_7z_dir("header-bad");

        let bad_signature = dir.join("bad.7z");
        fs::write(&bad_signature, b"this is not a 7z archive").unwrap();
        let err = precheck_7z_signature_header(bad_signature.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("签名错误"), "{err}");

        let short = dir.join("short.7z");
        fs::write(&short, SEVEN_Z_SIGNATURE).unwrap();
        let err = precheck_7z_signature_header(short.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("头部不完整"), "{err}");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_rejects_oversized_header_before_open() {
        let dir = unique_7z_dir("header-oom");
        let path = dir.join("evil.7z");
        fs::write(&path, forged_7z_header(SEVEN_Z_MAX_HEADER_SIZE + 1)).unwrap();
        let output = dir.join("out");

        let err = list_7z_book_files(path.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("头部过大"), "{err}");

        let err = import_7z_file(path.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("头部过大"), "{err}");
        // 预检在创建输出目录之前完成，不产生任何落盘
        assert!(!output.exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_same_basename_deduped() {
        let dir = unique_7z_dir("dedupe");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("a/novel.txt", b"first"), ("b/novel.txt", b"second")],
            lzma2_methods(),
        );

        let names = list_7z_book_files(archive.to_str().unwrap()).unwrap();
        assert_eq!(names, vec!["novel.txt", "novel_2.txt"]);

        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        assert_eq!(files.len(), 2);
        assert_eq!(
            fs::read_to_string(output.join("novel.txt")).unwrap(),
            "first"
        );
        assert_eq!(
            fs::read_to_string(output.join("novel_2.txt")).unwrap(),
            "second"
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_dedupe_output_name_fold_case_policy() {
        // 折叠大小写（Windows/macOS/iOS）：A.txt 与 a.txt 视为同名
        let mut used = HashSet::new();
        let mut next_seq = HashMap::new();
        assert_eq!(
            dedupe_output_name("A.txt", &mut used, &mut next_seq, true),
            "A.txt"
        );
        assert_eq!(
            dedupe_output_name("a.txt", &mut used, &mut next_seq, true),
            "a_2.txt"
        );

        // 精确比较（Linux/Android）：大小写不同互不影响，原样保留
        let mut used = HashSet::new();
        let mut next_seq = HashMap::new();
        assert_eq!(
            dedupe_output_name("A.txt", &mut used, &mut next_seq, false),
            "A.txt"
        );
        assert_eq!(
            dedupe_output_name("a.txt", &mut used, &mut next_seq, false),
            "a.txt"
        );
    }

    #[test]
    fn test_dedupe_output_name_sequence_skips_real_names() {
        let mut used = HashSet::new();
        let mut next_seq = HashMap::new();
        assert_eq!(
            dedupe_output_name("n.txt", &mut used, &mut next_seq, false),
            "n.txt"
        );
        assert_eq!(
            dedupe_output_name("n.txt", &mut used, &mut next_seq, false),
            "n_2.txt"
        );
        assert_eq!(
            dedupe_output_name("n.txt", &mut used, &mut next_seq, false),
            "n_3.txt"
        );
        // 真实条目占用 `n_4.txt` 时跳过该序号（命名规则不变）
        assert_eq!(
            dedupe_output_name("n_4.txt", &mut used, &mut next_seq, false),
            "n_4.txt"
        );
        assert_eq!(
            dedupe_output_name("n.txt", &mut used, &mut next_seq, false),
            "n_5.txt"
        );
    }

    #[test]
    fn test_list_and_import_case_variant_names() {
        let dir = unique_7z_dir("case-name");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("A.txt", b"upper"), ("a.txt", b"lower")],
            lzma2_methods(),
        );

        let names = list_7z_book_files(archive.to_str().unwrap()).unwrap();
        if FOLD_OUTPUT_NAME_CASE {
            // Windows/macOS/iOS：大小写折叠，第二个条目落 `_2`
            assert_eq!(names, vec!["A.txt", "a_2.txt"]);
        } else {
            assert_eq!(names, vec!["A.txt", "a.txt"]);
        }

        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        let imported: Vec<String> = files
            .iter()
            .map(|path| file_base_name(path).to_string())
            .collect();
        assert_eq!(imported, names, "import 输出名须与 list 一致");
        assert_eq!(fs::read_dir(&output).unwrap().count(), 2);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_empty_and_nonempty_same_name() {
        let dir = unique_7z_dir("empty-same-name");
        // 文件序：无流零字节 a.txt、有流 a.txt、真实 a_2.txt。
        // `for_each_entries` 先访问有流条目、最后访问无流零字节条目；若在回调里
        // 现场去重，最后一个条目会得到列表外的 `a_3.txt`（而非 `a_2_2.txt`）。
        let archive = create_test_7z_with_no_stream_entries(
            &dir.join("books.7z"),
            &[
                ("a.txt", None),
                ("a.txt", Some(b"content")),
                ("a_2.txt", Some(b"real")),
            ],
            lzma2_methods(),
        );

        let names = list_7z_book_files(archive.to_str().unwrap()).unwrap();
        assert_eq!(names, vec!["a.txt", "a_2.txt", "a_2_2.txt"]);

        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        let mut imported: Vec<String> = files
            .iter()
            .map(|path| file_base_name(path).to_string())
            .collect();
        imported.sort();
        assert_eq!(imported, vec!["a.txt", "a_2.txt", "a_2_2.txt"]);
        // 名称集合与列表一致（非空条目优先进驻主名，零字节条目落 `_2`）
        assert_eq!(fs::read_to_string(output.join("a.txt")).unwrap(), "content");
        assert_eq!(fs::read(output.join("a_2.txt")).unwrap(), b"");
        assert_eq!(
            fs::read_to_string(output.join("a_2_2.txt")).unwrap(),
            "real"
        );

        let _ = fs::remove_dir_all(&dir);
    }

    /// py7zr 生成的「目录与文件交错」夹具：`dir1`、`dir1/one.txt`、`dir2`、`dir2/two.txt`
    ///
    /// 7z 规范允许无流目录条目与有流文件条目交错排列（`kEmptyStream` 位图）。
    /// `sevenz-rust2 0.24.1` 的块区间按「块首文件索引 + 子流数」连续遍历，
    /// 旧实现会漏掉 `dir2/two.txt`（列表完整、导入缺失）。夹具由 py7zr 1.1.4 生成。
    const INTERLEAVED_NESTED_7Z_BASE64: &str = concat!(
        "N3q8ryccAASBoqBcqwAAAAAAAAAWAAAAAAAAAOQ3rQ/gACMAIF0AJ5OEr4LUjIaLCl/WOwLtvs3uEjp6u3b66lm+NnUhAAAA",
        "4AC8AHtdAACBMweuD9CHwjyfORCcbOpWGo7hzkIb99wHwiIbZ+NyiGjVlylcomcmkNRgh1Y7rAFWFTjWM6Fiu8cMwFeeYZl7",
        "9fpy95TsFIdpUTvBPfSHqZeGCemuluxB+v2cNNKFAYFmXwqO95DVqxs/VMBcC0sBIAP09oF3+AAAAAAXBigBCYCDAAcLAQAB",
        "ISEBGAyAvQAA",
    );

    /// py7zr 生成的「目录/文件交错 + 非书籍条目」夹具：
    /// `中文目录/book.epub`、`中文目录/readme.md`、`中文目录/嵌套/novel.txt`
    const INTERLEAVED_BOOKS_7Z_BASE64: &str = concat!(
        "N3q8ryccAARG6dglygMAAAAAAAAXAAAAAAAAADKcOT3gBjYDEV0AKBK8YCiX1Whvo3cZ9/2H6hEdoXBb0z90IePRETf0Lobb",
        "znYA9y8J1kqkgEYP93OSIiGAYwbqE9aHGIBpxeTenuvPiSUT/fRfu46O0yhdfdV+15PQ2fFESQXKuD7OCal8guTaN9rr/sdY",
        "qCrnW+P6HFswBOfRvqdKXV9bNLJo2BvYNe+KMLcU8fz8npFEYuy2+GBV87HN1YRvDsrA1CzESi+CJ92mIYE9y9pfOTzilbzR",
        "pInPqdef1Nsdbu5/vXRVrFqtkISXeVyc7m9wm5MzwOp2dJ5ktqtNMjkVyYa+FqiUQ3AHHmZc3hStXDMp+DVrLwnVxaTjEN3H",
        "zoQg4NxGZxRqS9dAJmM8NQgPEN+TxrRhK/yKDMauxFOlj1p7tCCDvdEwhPc2UukN+aodyUWaPOcE7Vsg/9huATTq4WZL8rOZ",
        "HFoNjxPe6bOQexBgntSkK/W5gAJVHCwp+Tzg5arIwadrW06VrXWdkCsYDF89d+cXVEgAF+bwiv60KI02kao6MAMyeSUJ6JsQ",
        "TWQaXdGAgFCkJ1srIAoJubGZuuKO5YxgHZKKc2F9EJQupJT7zqkUs/RNjIVOszlIGkufpc4fKjcRZcdmJIm2oOfRgfN2OnyK",
        "nfihPdMQY/Oum9bjwqI3Q12VzqdusttixDHpmsvdpKUGNQwoJloJzWcZhZtOFhSYcISwlSmGq+maZ6AyJ8iyC99EOEWIVtoo",
        "zkYsYL5k2At/TbABILIJzxL+mYnEOEtHsLqFQ5oV9mzLbzcYzx0pPGA/yQPc84g++xuA9+EAV5eRhVvRVlE8EP0CWLkffBg7",
        "9UUKK2ZUk1I/ZD0mLHn60y4nBcWmZ3laRVsnI7mFufxo0nyO++rbPpezCKYB+fi9lgYyKIndevweBZ4ocZT/UH5pKOCb5CXV",
        "HEi9ijslbgij9I0YrCkkL6wT7bAYLpmwfpOo7WQNf9MvlDy4aFk8K8dHH+hDQySdTEeztYUkz1QsVi8UD/VzF34yl7MLNsU0",
        "qZ2BJae72yEHSZXs8bj8QBu5wNhJkoVDFD4+QZ8CrPgA4AECAKldAACBMweuD9VOYKN5xmCXBb7pRUlQiFo4ZZybMSEUG0kk",
        "rZ0qZ+63M7KGLY7TmXfxP6YNdhUpEtnZ7MT6g7aWW0Fj+aXPbrQ6lqAMh6B+uXJYeFeNbbrEHI0dN2Ja8ml4nTPMpPpgIq32",
        "9/qj3L1OKdE/UnPMdjnDVJOmOk7fCzR6MjuoKBYg64rogTnN6Qvda12QGJg7Baf6rkWXm1+estua1SL0LemAAAAAFwaDGQEJ",
        "gLEABwsBAAEhIQEYDIEDAAA=",
    );

    /// 写入 base64 内联夹具
    fn write_base64_fixture(dir: &Path, name: &str, base64_text: &str) -> PathBuf {
        use base64::{engine::general_purpose::STANDARD, Engine as _};
        let bytes = STANDARD.decode(base64_text).expect("夹具 base64 解码失败");
        let path = dir.join(name);
        fs::write(&path, bytes).unwrap();
        path
    }

    /// 打开 7z 并归一化块文件区间（导入路径的内部步骤）
    fn open_normalized_7z(path: &Path) -> sevenz_rust2::ArchiveReader<File> {
        let mut archive = sevenz_rust2::Archive::open(path).unwrap();
        normalize_7z_block_file_ranges(&mut archive);
        sevenz_rust2::ArchiveReader::from_archive(
            archive,
            File::open(path).unwrap(),
            sevenz_rust2::Password::empty(),
        )
    }

    #[test]
    fn test_import_7z_interleaved_nested_entries() {
        let dir = unique_7z_dir("interleaved-nested");
        let archive = write_base64_fixture(&dir, "nested.7z", INTERLEAVED_NESTED_7Z_BASE64);

        // 列表走 archive.files，本就完整
        let names = list_7z_book_files(archive.to_str().unwrap()).unwrap();
        assert_eq!(names, vec!["one.txt", "two.txt"]);

        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        let imported: Vec<String> = files
            .iter()
            .map(|path| file_base_name(path).to_string())
            .collect();
        assert_eq!(imported, names, "import 输出名/顺序须与 list 一致");
        assert_eq!(
            fs::read(output.join("one.txt")).unwrap(),
            "ONE 一号正文\r\n".as_bytes()
        );
        assert_eq!(
            fs::read(output.join("two.txt")).unwrap(),
            "TWO 二号正文\r\n".as_bytes()
        );
        assert_eq!(fs::read_dir(&output).unwrap().count(), 2);
        assert_no_part_files(&output);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_import_7z_interleaved_dirs_and_books() {
        let dir = unique_7z_dir("interleaved-books");
        let archive = write_base64_fixture(&dir, "books.7z", INTERLEAVED_BOOKS_7Z_BASE64);

        let names = list_7z_book_files(archive.to_str().unwrap()).unwrap();
        assert_eq!(names, vec!["book.epub", "novel.txt"]);

        let output = dir.join("out");
        let files = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap();
        let imported: Vec<String> = files
            .iter()
            .map(|path| file_base_name(path).to_string())
            .collect();
        assert_eq!(imported, names, "import 输出名/顺序须与 list 一致");
        // 非书籍条目不入列表、不落盘
        assert!(!output.join("readme.md").exists());
        // epub 为合法 ZIP 容器（PK\x03\x04），txt 为完整中文正文（137 字节）
        assert!(fs::read(output.join("book.epub"))
            .unwrap()
            .starts_with(b"PK\x03\x04"));
        let novel = fs::read(output.join("novel.txt")).unwrap();
        assert_eq!(novel.len(), 137);
        assert!(
            String::from_utf8_lossy(&novel).contains("第二章 结束"),
            "novel.txt 内容不完整"
        );
        assert_no_part_files(&output);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_normalize_7z_block_file_ranges_interleaved() {
        let dir = unique_7z_dir("normalize");
        let path = write_base64_fixture(&dir, "nested.7z", INTERLEAVED_NESTED_7Z_BASE64);

        let mut archive = sevenz_rust2::Archive::open(&path).unwrap();
        // 上游布局：文件表为 [dir1, one.txt, dir2, two.txt]，块首=1、子流数=2，
        // 连续区间 [1, 3) 覆盖不到 two.txt。
        let interleaved = normalize_7z_block_file_ranges(&mut archive);
        assert!(interleaved > 0, "应识别出目录/文件交错布局");
        assert_eq!(archive.stream_map.block_first_file_index, vec![0]);
        assert_eq!(
            archive
                .stream_map
                .file_block_index
                .iter()
                .filter(|block| block.is_some())
                .count(),
            2
        );

        // 归一化后迭代覆盖全部有流条目，read_file 的 solid 分支也可按名命中
        let mut reader = sevenz_rust2::ArchiveReader::from_archive(
            archive,
            File::open(&path).unwrap(),
            sevenz_rust2::Password::empty(),
        );
        let mut seen = Vec::new();
        reader
            .for_each_entries(|entry, stream| {
                let mut buf = Vec::new();
                stream
                    .read_to_end(&mut buf)
                    .map_err(sevenz_rust2::Error::from)?;
                seen.push(entry.name.clone());
                Ok(true)
            })
            .unwrap();
        assert!(seen.contains(&"dir1/one.txt".to_string()));
        assert!(seen.contains(&"dir2/two.txt".to_string()));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_read_7z_entry_strict_fallback_and_incomplete_errors() {
        let dir = unique_7z_dir("fallback");
        let archive = write_base64_fixture(&dir, "nested.7z", INTERLEAVED_NESTED_7Z_BASE64);
        let mut reader = open_normalized_7z(&archive);

        // 「缺失项回退读取」：归一化后按名 read_file 能取到主迭代未覆盖的条目
        let data = read_7z_entry_strict(&mut reader, "dir2/two.txt", "two.txt", 18).unwrap();
        assert_eq!(data, "TWO 二号正文\r\n".as_bytes());

        // 条目不存在 → read_file FileNotFound，报「条目读取不完整」
        let err =
            read_7z_entry_strict(&mut reader, "dir2/missing.txt", "missing.txt", 18).unwrap_err();
        assert!(err.to_string().contains("7z 条目读取不完整"), "{err}");

        // 声明大小与实际不一致（空读/半截读）→ 报「条目读取不完整」
        let err = read_7z_entry_strict(&mut reader, "dir2/two.txt", "two.txt", 999).unwrap_err();
        assert!(err.to_string().contains("7z 条目读取不完整"), "{err}");

        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(windows)]
    #[test]
    fn test_import_7z_rejects_windows_ads_name() {
        let dir = unique_7z_dir("ads");
        let archive = create_test_7z(
            &dir.join("books.7z"),
            &[("ab:cd.txt", b"ads payload")],
            lzma2_methods(),
        );

        let err = list_7z_book_files(archive.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("备用数据流"), "{err}");

        let output = dir.join("out");
        let err = import_7z_file(archive.to_str().unwrap(), output.to_str().unwrap()).unwrap_err();
        assert!(err.to_string().contains("备用数据流"), "{err}");
        // 条目名校验在创建输出目录之前完成，整包拒绝且不落盘
        assert!(!output.exists());

        let _ = fs::remove_dir_all(&dir);
    }
}
