# 2.0.534 设备验证报告 —— RSS 网页脚本源变量、WebSocket 消息上限统一、分组面板数量即时刷新

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.534**（versionCode **535**），**debug 变体**
- 被测提交：仓库最新 `9114b5921d`（版本递增提交；代码改动在 `2f83487dd1`「feat: RSS 请求的网页脚本可用 RSS 源变量；统一 WebSocket 消息上限；分组面板书籍数量即时刷新」）
- 改动依据（CHANGELOG [2.0.534] 实读）：
  - Changed [Rust] RSS 请求地址设置里配置「对返回内容进行加工」脚本时，脚本可访问 RSS 源名称、地址和函数库（与原版一致）；无脚本的 RSS 源不受影响。
  - Changed [Rust] 服务端所有 WebSocket 接口统一消息大小上限：单条消息 ≤256 KB、单个数据帧 ≤64 KB（此前只有搜索接口有上限，其余默认 64 MB）；上限只限制客户端发给服务端的消息。
  - Fixed [UI] 分组管理面板分配/移出书籍后卡片书籍数量立即更新（2.0.533 观察项 OBS-533-01 的修复）。
- Rust .so 处置：按任务书**不重新编译 Rust**（构建日志 grep `cargo|rustc` 命中 0 次交叉印证）。三 ABI `liblegado_ffi.so.meta` 的 `rustFingerprint` 三架构一致 **`c89f667a347fdafc1e7158600c25b2b02fc7b026a356af03d618f226be7cb72b`**，与任务书声明一致；.so 时间戳 2026-12-27 17:21（本轮构建前预重建产物）；rust/ 下 git 追踪文件全部干净（HEAD=9114b5921d，代码=2f83487dd1）。备注：按 `rust-fingerprint.sh` 算法在本机重算得 `77496874…`，差异原因是 rust/ 目录存在 25 个 gitignore 的历史遗留文件（`.tmp_*`/`_p03*`，2026-08 产生，非仓库内容、不参与构建）；指纹算法统计全部常规文件故本机重算含这些文件。三架构 .meta 指纹一致且与任务书一致，判定校验通过。
- 证据目录：`docs/evidence/batch_2.0.534_acceptance/`
- 状态：**完成**（A/B/C/D 全 PASS，缺陷 0，清理完成，终态冷启动正常）

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust .so 不重编、指纹校验通过），确认设备版本 2.0.534/535 |
| A | A1 带 bodyJs 脚本的 RSS 源刷新订阅，标题被脚本改为「源名称+分隔符+源地址」；A2 同地址不带脚本源标题为原始内容；A3 文章正文地址脚本同样读到源变量 |
| B | B1 /bookSourceDebug 发超 256 KB 消息连接关闭且无调试内容；B2 重连正常消息接口正常响应；B3 /searchBook 仍正常 |
| C | C1 分组面板分配书籍保存后卡片数量不关面板立即加一；C2 移出后立即减一 |
| D | 基本书源搜索/正文回归；全程结束后强停再开无「上次运行发生崩溃」提示 |
| 清理 | 删除导入书源/RSS 源、书籍、RSS 数据残留、测试分组、预下载缓存、搜索历史、临时令牌；停止 Web 服务与两测试站；移除端口转发与临时文件；恢复改动过的设置；**不清除应用数据、不卸载应用**；本批**无 commit、无 push** |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

## 一、构建与安装 —— **PASS**

- .so 指纹校验：三 ABI .meta `rustFingerprint` 一致 `c89f667a…`（见头部备注），未重编 Rust。
- 构建：`flutter build apk --debug` EXIT=0（Gradle assembleDebug 30.0s，APK 335,334,924 字节）。构建日志 `00_build_log.txt`。
- 安装：`adb install -r` Success；`dumpsys package` → **versionCode=535 / versionName=2.0.534**。
- 首开冒烟：launcher activity 为 `io.legado.flutter.MainActivity`，前台可见；crash buffer 无被测应用崩溃记录。证据 `01_install_and_smoke.txt`。

## 二、A 组 · RSS 请求的网页脚本可以使用 RSS 源相关的变量 —— **全 PASS，缺陷 0**

素材（仓库外 `qa_helper/qa_rss_server.py`，端口 18934，`adb reverse` 映射）：RSS 2.0 feed 三篇文章；文章一 `<link>` 尾部带 bodyJs 地址选项；两个 RSS 源 JSON 端点（带脚本 / 不带脚本，sourceUrl 相同）。地址选项写法与脚本变量依据 `rust/legado-fetcher/src/rss/request.rs` 注释与测试（`fetch_list_body_js_sees_rss_source_variables`、`rss_body_js_context_*`）与 `content.rs` 的 `content_url_body_js_sees_rss_source_variables`：尾部 `,{"bodyJs":"…"}`，脚本可用 `source.sourceName`/`source.sourceUrl`/源方法、`result`、`infoMap`（null）、jsLib。

- **A1 PASS**：导入「QA-RSS-脚本源」（sortUrl=`QA脚本分类::<feed>,{"bodyJs":"result.replace('文章一', source.sourceName + ' | ' + source.sourceUrl)"}`），刷新订阅后第一篇文章标题显示为「QA-RSS-脚本源 | http://127.0.0.1:18934/rss/feed.xml」——脚本读到了源名称与源地址并修改了返回内容；文章二/三保持原始标题。证据 `02_A1_script_source_list.png`、`05_A_group_results.txt`。
- **A2 PASS**：rssSources 主键为 sourceUrl，同地址两源无法共存（导入确认页标记「存在」），故按任务顺序验证完 A1/A3 后删除脚本源、再导入同地址无脚本的「QA-RSS-原始源」：标题为原始「文章一/二/三」，订阅正常。证据 `04_A2_plain_source_list.png`。
- **A3 PASS**：文章一 `<link>` 尾部配置 bodyJs（`result.replace('正文一', '正文加工:' + source.sourceName + '@' + source.sourceUrl)`）。首开未抓正文——排查为设计行为：详情页仅在 description 为空且配置 ruleContent 时才抓正文（`rss_article_detail_screen.dart:291-295`，对齐原版）；素材 feed 的文章 description 置空后，正文显示「正文加工:QA-RSS-脚本源@http://127.0.0.1:18934/rss/feed.xml 这是文章一的正文段落…」——正文地址脚本同样读到源变量。证据 `03_A3_article_body_script.png`。

## 三、B 组 · WebSocket 接口的消息大小上限 —— **全 PASS，缺陷 0**

依据 `rust/legado-server/src/ws/mod.rs`（统一收敛点 `apply_ws_size_limits`：消息 256 KB / 帧 64 KB，只约束入站）与 `ws/original.rs`（原版通道端口=主服务+1，路径与子协议令牌鉴权）。令牌来源 `legacy/source_api.rs`：caches `config:jsSourceApiToken`（基线未配置，required 缺省 true → 未配置一律 403）；测试期间经 UI 临时配置令牌 `qa534token`，验证后已恢复未配置。客户端为仓库外裸 socket 实现（`qa_ws_client.py`，支持分帧），直连设备 1123，无需端口转发。

- **B1 PASS**：B1a 单帧 300 KB → 握手 101 后连接被远端强制关闭，收到数据消息 0 条；B1b 分帧 60 KB×6 共 360 KB（每帧低于帧上限、总长超消息上限）→ 连接关闭，数据消息 0 条。均「连接被关闭，没收到调试内容」。
- **B2 PASS**：重连 /bookSourceDebug 发正常首包 `{tag,key}` → 66 条调试日志（搜索→详情全链路），close 1000「调试结束」；超限关闭未影响后续连接。
- **B3 PASS**：/searchBook 首包 `{key:"QA"}` → 1 条搜索结果 JSON（QA测试书一/QA作者甲），close 1000「Search finish」。
- 证据 `06_B_group_results.txt`。备注：B1 关闭形态为 TCP 直接断开而非规范 close 帧，与 tungstenite 读取侧超限实现口径一致（mod.rs 注释），不计缺陷。

## 四、C 组 · 分组面板中的书籍数量 —— **全 PASS，缺陷 0**（OBS-533-01 修复验证）

- **C1 PASS**：分组管理面板新建「QA数量分组」（卡片「0 本书」）→ 点卡片分配 QA测试书一保存：**不关闭面板**，卡片立即显示「1 本书」。证据 `07/08` 截图。
- **C2 PASS**：再点卡片取消勾选保存：**不关闭面板**，卡片立即显示「0 本书」；DB 复核 books.group=0。证据 `09` 截图、`10_C_group_results.txt`。
- 收尾：测试分组已删除，book_groups 恢复基线 5 伴生分组。
- 操作备注（非缺陷）：删除确认按钮首次点击在弹窗动画期间被吞，第二次正常——与 2.0.533 B 组体验一致。

## 五、D 组 · 回归 —— **全 PASS，缺陷 0**

- **D1 搜索 PASS**：基本源搜索「QA」返回 2 本书（QA测试书一/二），进度 1/1。
- **D2 正文 PASS**：阅读器第1章正文「QA正文标记-章节1-段落1。这是用于验收的测试正文，内容可控、可判定。」段落渲染正常。
- **D3 强停再开 PASS**：force-stop 后冷启动直接进入书架，无「上次运行发生崩溃」提示；crash buffer 无记录。清理完成后再做一次终态冷启动同样正常。证据 `11_D_group_results.txt`、`12_cleanup_record.txt`。

## 六、缺陷汇总

**缺陷 0。**

观察/备注（不计缺陷）：
- OBS-534-01：RSS 文章详情页仅在 description 为空且源配置 ruleContent 时才抓取正文（对齐原版 ReadRssViewModel.loadContent 设计）；素材首版 feed 带 description 导致首开不抓正文，调整素材后验证通过。
- OBS-534-02：rssSources 主键为 sourceUrl，同一地址无法导入两个源；A2 的「同地址」按任务顺序（验证完带脚本源后删除、再导入无脚本源）实现。
- OBS-534-03：阅读开启「预下载」时打开书籍会自动写入 cached_chapters（本轮清理时一并删除）；清理 RSS 源不级联删除 rssArticles/rssReadRecords 残留（SQL 清除）。
- 本机 rust/ 目录存在 25 个 gitignore 历史遗留文件导致指纹脚本本机重算值与 .meta 不同（详见头部备注）；.meta 三架构一致且与任务书声明一致。

## 七、清理记录

详见 `12_cleanup_record.txt`。要点：书籍/书源/RSS 源/测试分组/搜索历史全部删除；RSS 数据残留与预下载缓存 SQL 清除；临时令牌恢复未配置（caches 回到基线 3 行）；Web 服务终态 stopped（1122/1123 无监听）；两测试站已停止且仓库内测试网站文件零改动；端口转发与临时文件已移除；终态冷启动正常。未清除应用数据、未卸载应用；无 commit、无 push。

## 八、结论汇总

| 组 | 项 | 结论 |
|---|---|---|
| 一 | 构建/安装/版本 535/2.0.534 | PASS |
| A | A1 脚本源标题被改写（源名称+地址） | PASS |
| A | A2 无脚本源标题原始、订阅正常 | PASS |
| A | A3 正文地址脚本读到源变量 | PASS |
| B | B1 超 256 KB 消息连接关闭、无调试内容（单帧/分帧两形态） | PASS |
| B | B2 重连正常消息正常响应 | PASS |
| B | B3 /searchBook 仍正常 | PASS |
| C | C1 分配后数量立即加一（不关面板） | PASS |
| C | C2 移出后数量立即减一（不关面板） | PASS |
| D | 基本源搜索/正文回归 | PASS |
| D | 强停再开无崩溃提示（含终态） | PASS |
| 清理 | 全部恢复基线 | 完成 |

**总判定：2.0.534（versionCode 535）设备验证通过，缺陷 0。**