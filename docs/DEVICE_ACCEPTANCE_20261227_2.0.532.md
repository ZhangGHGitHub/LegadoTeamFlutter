# 2.0.532 设备验证报告 —— 目录分卷折叠、批量获取正文、服务端书源校验统一、WebSocket 搜索接口

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.532**（versionCode **533**），**debug 变体**
- 被测提交：仓库最新 `9c0ac19b76`（版本递增提交；代码改动在 `19d7c67bc9`「feat: 目录分卷折叠、批量获取正文、服务端书源校验统一与 WebSocket 搜索接口」，25 files +6196/-303）
- 改动依据（CHANGELOG [2.0.532] 实读）：
  - Added 目录分卷折叠：点卷标题折叠/展开、顶栏「卷管理」菜单；折叠状态只在本次打开目录期间保留；搜索不应用折叠；倒序时折叠隐藏的是该卷自己的章节（有意不照搬参考版、不强制展开正在阅读章所在卷）。
  - Added 批量获取正文：contentBatch+maxBatchSize → 缓存下载批量、java.cacheContent 逐章保存；缺失/出错保留已保存进度其余逐章；批量期间可取消；只接入缓存下载不含阅读预加载。与原版差异：处理下载任务中连续章节、无保存令牌机制、批量脚本有时间上限。
  - Added WebSocket 搜索接口 /searchBook（原版协议、令牌校验一致、逐条推送、256KB 消息上限）。
  - Changed 服务端书源校验改用主流程完整链（接口地址/返回格式不变；「验证码」「重定向」恒为空）。
- Rust .so 处置：按任务书**不重新编译 Rust**，三 ABI 指纹一致 `4b0fa69f…`，校验通过（REUSE，沿用已按当前源码重建的产物）。
- 证据目录：`docs/evidence/batch_2.0.532_acceptance/`
- 状态：**终稿**（A/B/C/D/E 组与清理全部完成；缺陷 1 项 DEF-532-01）

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust .so 指纹校验通过不重编），确认设备版本 2.0.532/533 |
| A | A1 卷标题行箭头/点按折叠展开/其他卷不受影响；A2 卷管理菜单两项；A3 折叠状态不保留；A4 倒序下折叠中间卷；A5 目录搜索不应用折叠；A6 参考版对比（无带卷书则说明） |
| B | B1 批量源缓存下载后查库标记；B2 跳过章逐章下载存在无标记；B3 对照服务器日志请求次数；B4 批量期间取消可重新开始；B5 不支持批量的源行为如常 |
| C | C1 应用启动 Web 服务+WS 连接；C2 关键词逐条结果+Search finish 关闭；C3 空关键词提示+关闭；C4 超 256KB 消息关闭后重连正常；C5 访问令牌开/关行为与恢复 |
| D | D1 可用书源校验三项通过、验证码/重定向为空；D2 失效书源校验不通过带原因；D3 应用内校验结论一致 |
| E | 基本书源搜索/详情/正文回归；全程结束强停再开无崩溃提示 |
| 清理 | 删除导入书源、书籍、缓存、端口转发、临时文件；停止 Web 服务；改动过的设置恢复原状；**不清除应用数据、不卸载应用**；本批**无 commit、无 push** |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

## 一、构建与安装 —— **PASS**

- .so 指纹校验：三 ABI（aarch64/armv7/x86_64）一致 **4b0fa69f…**，REUSE，未重编 Rust（符合任务书；构建日志 grep `cargo|rustc` 命中 0 次交叉印证）。
- 构建：MuMu「Test测试」实例 1 预处停止态 → `flutter build apk --debug` EXIT=0（Gradle assembleDebug 35.9s，APK 335,417,120 字节）→ `gradlew --stop`（1 Daemon）。构建日志 `00_build_log.txt`。
- 安装：`adb install -r` Success（streamed 335,417,120 bytes）；`dumpsys package` → **versionCode=533 / versionName=2.0.532**（minSdk 24 / targetSdk 36）。
- 首开冒烟：launcher activity 为 `io.legado.flutter.MainActivity`；进程存活（pid 2306）；书架页显示「书架还空着」（与 531 批结束基线一致）；crash buffer 无被测应用崩溃记录（两条噪音：MuMu 系统桌面 MAM 组件 FATAL、uiautomator 工具自身退出段 SIGSEGV，均非被测应用）。
- 证据：`00_build_log.txt`、`01_install_and_smoke.txt`。

## 二、A 组 · 目录分卷折叠

素材：仓库外 `qa_volume_book.txt`（3 卷 × 2 章，卷行「第一卷 起始/第二卷 转折/第三卷 结局」，章行「第1章 …」式样）；`adb push` 至 /sdcard/Download/ 后经 VIEW intent（`-t text/plain`）触发「导入本地书籍」对话框 → 点「导入」成功。TXT 默认规则已识别卷行（详情页「在读 · 第一卷 起始」「共 9 章」= 3 卷行 + 6 章行），未需额外配置 TXT 目录规则。

### A1 卷标题行箭头与点按折叠/展开 —— **PASS**

- 初始目录页：3 个卷行 content-desc 均带「\n收起」动作（可点击控件=箭头，当前态动作为收起），6 章行全显（截图 `02_A1_toc_initial.png`）。
- 点「第一卷 起始」→ 该行动作名变「展开」（箭头方向改变），第1/2章隐藏；第二、三卷及 4 章不受影响（截图 `03_A1_volume1_collapsed.png`）。
- 再点同一行 → 章节重现、动作名回「收起」。

### A2 顶栏「卷管理」菜单 —— **PASS**

- 顶栏「卷管理」按钮 → 菜单恰两项「展开所有卷」「折叠所有卷」。
- 「折叠所有卷」→ 3 卷全折叠、6 章全隐藏；「展开所有卷」→ 9 行全部恢复。两项都有效。

### A3 折叠状态不保留 —— **PASS**（预期行为）

- 折叠第一卷 → BACK 退出目录页 → 再进目录页 → 9 行全部恢复展开。折叠状态仅本次打开期间保留，与 CHANGELOG 一致。

### A4 倒序显示下折叠中间卷 —— **PASS**

- 倒序开关：目录页「更多」菜单内「倒序目录」项（checkable，初始关）。
- 打开后目录整体倒序（第6章在前…第一卷行在后）；倒序态折叠中间卷「第二卷 转折」→ 仅第3/4章（该卷自己的章节）隐藏，其余两卷章节与卷行仍显示、顺序仍倒序。与 CHANGELOG「倒序时我方折叠隐藏的是该卷自己的章节」一致。
- 做完关闭开关并重进目录页确认恢复正序，开关恢复原状（关）。

### A5 目录搜索不应用折叠 —— **PASS**

- 折叠第一卷后点目录页「搜索」输入「第1章」→ 结果列出「第1章 卷一第一章」：被折叠卷内章节可搜到，搜索不应用折叠。

### A6 与参考版对比 —— **未验证**（素材限制，如实说明）

- 参考版 io.legato.kazusa 已安装，书架仅《斗破苍穹》（999 章）《斗罗大陆》（711 章）两本。
- 只读查看（未修改其数据）：两本书目录均为平铺章节列表，抽查（斗破首屏+滚动段、斗罗首屏）无任何卷标题行 → 参考版没有带卷的书，无法对比卷标题行外观。按任务书「如果参考版没有带卷的书，报告说明」记未验证。
- 截图 `04_A6_ref_toc_doupo_no_volumes.png`、`05_A6_ref_toc_douluo_no_volumes.png`；查看完毕 force-stop 参考版。

A 组小结：A1-A5 PASS，A6 未验证（素材限制），缺陷 0，观察项 2（见证据 `06_A_group_results.txt` O-A1/O-A2）。

## 三、B 组 · 批量获取正文

素材：仓库外临时站 `qa_batch_server.py`（端口 18933，adb reverse）——书甲 5 章 / 书乙 3 章 / 慢书 6 章；书源网络导入（DB 实读 ruleContent 无误）：QA批量-快源（任务书参考脚本、maxBatchSize=2）、QA批量-慢源（java.sleep(3000)/章、maxBatchSize=5）、QA诊断-最简批量（定位实验）、QA网络-基本UTF8（B5）。下载入口实读：目录页 FAB 展开菜单「一键缓存」（cacheFromCurrent → cacheDownloadStart 闭区间）；取消入口实探：书架顶栏「更多」（可内滚）→「离线缓存」→ OfflineCacheScreen 行按钮「停止下载」。

### B1 批量下载后查缓存标记 —— **FAIL（缺陷 DEF-532-01）**

- 快源搜索 QA → 书甲加书架 → 目录页一键缓存 → 任务完成 → `cached_chapters`（book_url=bookB/1.html）实查：**5 章全部 PLAIN（length=83，单章规则提取值），无任何一章带「[批量获取]」**；期望除跳过章外带标记。
- 清缓存复跑一次：结果相同（可复现）。
- 定位实验（书乙 + 纯 cacheContent 固定串诊断脚本，排除脚本复杂度）：**DIAG 标记同样不出现**——批量保存链路零写入。
- 环境排除：APK 内 `lib/x86_64/liblegado_ffi.so` 含批量代码字符串字面量（「批量正文抓取失败」等 4 条命中）→ 包内 .so 为当前源码，非旧包。
- 详见证据 `08_B_group_results.txt`（含排查线索与复现步骤）。

### B2 被跳过章存在、无标记 —— **PASS（字面）**，对照意义失效

- 书甲 5 章缓存均存在、均无标记（含 index==2 章），字面符合判据；但因 B1 中其余章亦无标记，「跳过章逐章下载」与「全部章逐章下载」不可区分。随 DEF-532-01 说明。

### B3 服务器日志章节请求次数 —— **事实记录：每章恰好一次，无重复**

- 书甲轮（14:49:13）c1..c5 各一次；书乙轮 c1..c3 各一次；无同一章 ≥2 次。
- 限制：批量脚本 java.ajax 与单章回退规则引擎的请求在服务器侧不可区分（均一章一请求），「请求都来自脚本」无法证明；只证明无重复请求。证据 `07_B3_site_log_round1.txt`、`08b_site_log_round2_diag.txt`。

### B4 批量执行期间取消 —— **PASS（三项判定）** + 缺陷关联观察

- 慢源（sleep 3s/章 + maxBatchSize=5）+ 服务器 2s/章延迟（构造取消窗口，仓库外素材修改，报告说明）：开始缓存 → 行「下载中 1/6」+「停止下载」→ 点停止 → 行恢复「开始缓存」+ 计数冻结 2/6、服务器 14:56:11 后无新请求；目录页章行无「下载中」停留（1/2 章已缓存态、3-6 章 NONE 态）；重新开始 → 20s 后 6/6 完成、缓存表 6 行。
- 观察：取消后慢书 idx0 缓存 = 规则 HTML + 「\n[批量获取]」（length=109）——**慢脚本下批量保存曾生效一次**；对照快脚本/毫秒脚本全 PLAIN → 批量保存生效与脚本耗时/时序相关，指向竞态缺陷（DEF-532-01 证据补强）。证据 `09_B4_cancel_record.txt`。

### B5 不支持批量的书源缓存下载 —— **PASS**

- QA网络-基本UTF8（无 contentBatch/maxBatchSize）书一：一键缓存 → 2 章完成，content=「QA正文标记-章节N-段落M」规则提取值，无批量痕迹，行为与以前相同。

B 组小结：B2/B4/B5 PASS（B4 带缺陷关联观察），B3 事实记录（来源不可证明），**B1 FAIL = 缺陷 DEF-532-01（P1 候选：批量正文保存链路在快脚本场景不生效，行为等于批量未启用）**。

## 四、C 组 · WebSocket 搜索接口

协议出处（实读，非臆造）：`rust/legado-server/src/ws/book_search_ws.rs` 模块文档 + `ws/original.rs`——路径 `/searchBook`、WS 端口=主端口+1（1122→1123）、鉴权=Sec-WebSocket-Protocol 子协议（`legado` + 可选 `legado.token.<base64url_nopad>`）、首条消息 `{"key":"..."}`、增量推送按 bookUrl 去重、结束 close 1000 "Search finish"、消息上限 256KB/帧上限 64KB。令牌链：UI「Web 书源访问令牌」→ caches `config:jsSourceApiToken`；`config:jsSourceApiTokenRequired` 缺 UI 入口、缺省 true。客户端：宿主机 pwsh 7.7.1 .NET ClientWebSocket（任务书指定）+ 原始 socket Python 客户端字节级交叉验证（close 帧证据以后者为准）。

### C1 应用内启动 Web 服务并建立 WS 连接 —— **PASS**

- Web 服务开关首次观察即开（`config:webService=true`，本验收未改动，清理节说明）；curl `http://127.0.0.1:1122/` → HTTP 200；adb forward 1122/1123 建立。
- `ws://127.0.0.1:1123/searchBook` 握手 `HTTP/1.1 101 Switching Protocols`，协商子协议 `legado`。

### C2 发「QA」逐条收结果、结束 "Search finish" —— **PASS**

- token 模式 3 条增量结果消息（4 源去重后 5 本：书甲/书乙/测试书一/测试书二/慢书）；close 帧字节级验证 payload 15 字节 `03e85365617263682066696e697368` = code 1000 + "Search finish"；.NET 客户端同关键词亦收 3 条；18933 站日志 15:01:36 有 4 源搜索请求对照。

### C3 空关键词 → 「输入不能为空」+ 关闭 —— **PASS**

- `{"key":""}` → MSG「输入不能为空」+ close 1000 "Search finish"（同一 15 字节 payload），逐字输出见证据 `10_C_group_results.txt`。

### C4 >256KB 消息 → 关闭；重连正常搜索仍正常 —— **PASS**（关闭形态如实记录）

- 单帧 ~293KB（key=300000×'A'）：101 握手后服务端直接 TCP FIN 断开、**不发 WS close 帧**、0 消息（两轮复跑一致）。「超大消息→关闭」成立；关闭形态为 abrupt FIN 非优雅 close（观察项 OBS-C-3）。
- 重连验证：big 断开后新连接 token 模式 → 101 + 3 条结果 + close 1000 "Search finish"，正常搜索仍正常。

### C5 访问令牌开/关行为与恢复 —— **PASS**

- UI 配置令牌 `qatoken532` 后：不带令牌握手 → `HTTP/1.1 403` body「Web 书源访问令牌未配置或不正确」；带正确令牌 → 101 可搜（C2 已证）。HTTP 侧 `/api/sources/check` 等写面共用同一令牌配置（source_write_token_guard）。
- 恢复原状：清空令牌（DB 复核 `config:jsSource%` 计数 0）后 notoken 复验仍 403 同文案——与验收开始状态一致。

观察项（非缺陷）：OBS-C-1 令牌未配置时（required 缺省 true）WS 一律 403，默认状态 WS 搜索不可用须先配置令牌——与原版语义一致；OBS-C-2 .NET ClientWebSocket 在本 pwsh 环境两处客户端怪癖（Task.Wait() 空值、Close 帧解析空），close 证据以 raw 客户端为准；OBS-C-3 C4 关闭形态裸 FIN。

C 组小结：C1-C5 全 **PASS**，缺陷 0，观察项 3。证据 `10_C_group_results.txt`（含全部逐字输出、403 body、close 字节、协议出处）。

## 五、D 组 · 服务端书源校验

接口出处（实读 `rust/legado-server/src/handlers/source_check.rs` 模块文档）：`POST /api/sources/check`，请求 `{"source": <BookSource>, "keyword": <可选>}`（keyword 非空白 trim 后覆盖默认「我的」）；响应 CheckResult `search_ok/toc_ok/content_ok` + `*_error` + `captcha/redirect` 恒 null + `total_time_ms`；批2 T2-7 起校验实现统一到主流程完整规则链（与 legacy 检验会话/MCP 三入口统一）。令牌面：路径登记于 PROTECTED_SOURCE_WRITE_ROUTES，守卫在 body 提取前校验 `x-legado-token`。素材：QA网络-基本UTF8（可用）+ QA失效源-532（D 组期间网络导入，searchUrl 域名不存在）。

### D1 可用书源校验三项通过、验证码/重定向为空 —— **PASS**

- POST（x-legado-token，keyword=QA）→ HTTP 200：`search_ok/toc_ok/content_ok` 均 **true**，`captcha=null`、`redirect=null`，`total_time_ms=39`（逐字输出见证据 `11_D_group_results.txt`）。

### D2 失效书源校验不通过带原因 —— **PASS**

- 同接口（失效源）→ HTTP 200：`search_ok=false` + `search_error` 含完整原因「Network error: Connection failed: … dns error <- 系统 DNS 解析失败: qa-dead-domain-532.invalid: …」；`toc_error="skipped: search failed"`、`content_error="skipped: toc failed"`（完整链失效分组语义）。

### D3 应用内同一测试书源校验结论一致 —— **PASS（双向对照）**

- 应用内入口（实探）：书架「更多」（内滚）→「书源管理」→ 长按行进批量模式 →「更多选项」→「校验所选」→ 关键词 QA →「开始校验」。
- 失效源：应用内「网站失效：Network error: Connection failed: … DNS 解析失败 … 30ms」——与 HTTP D2 `search_error` **逐字一致**（仅多前缀与耗时）；可用源：应用内「校验成功 14ms / 失效 0 个」——与 HTTP D1 三项 true 一致。批2 T2-7「三入口统一完整链」设备端得证。

观察项：OBS-D-1 令牌未配置时 HTTP 写面拒绝形态为「200 + 原版失败信封 `{"isSuccess":false,"errorMsg":"Web 书源访问令牌未配置或不正确"}` + Connection: close」（守卫不读 body），与 WS 握手拒绝的真 403 形态不同但语义一致、均对齐原版，非缺陷。

D 组小结：D1/D2/D3 全 **PASS**，缺陷 0，观察项 1。证据 `11_D_group_results.txt`。令牌验证后已清除恢复原状。

## 六、E 组 · 回归与强停再开

### E1-E3 基本书源搜索/详情/正文回归 —— **PASS**

- 搜索「QA」（搜索历史入口）：「结果 5 · 进度 5/5」，5 本去重结果齐全；附带观察：失效源搜索失败以页内提示条+「复制全部失败详情」呈现，不阻断其余源（非缺陷）。
- 详情：「QA测试书一 / QA作者甲 / 来源：QA网络-基本UTF8 / 共 2 章 / 简介正常」。
- 正文：阅读页第1章「QA正文标记-章节1-段落1/2…」渲染完整、UTF8 无乱码。

### E4 强停再开无崩溃提示 —— **PASS**

- `am force-stop` → `am start` → UI 全节点扫描无「崩溃」「上次」字样，正常回书架（5 本完整）；进程存活（pid 9083）；`logcat -b crash` 无被测应用记录。

E 组小结：全部 **PASS**，缺陷 0。证据 `12_E_group_results.txt`。

## 七、缺陷汇总

### DEF-532-01（P1 候选）：批量获取正文保存链路不生效 —— B1 FAIL

- **现象**：配置 contentBatch+maxBatchSize>1 的书源，缓存下载任务完成后，批量脚本经 java.cacheContent 保存的内容**从未进入 cached_chapters**；所有章节回退单章规则下载（行为与「不支持批量的书源」完全一致）。任务本身正常完成、无报错 UI。
- **复现步骤**：
  1. 导入含 contentBatch（`<js>` 包裹）+ maxBatchSize=2 的书源（本批用 18933 站 QA批量-快源 / QA诊断-最简批量）；
  2. 搜索加书架（章节数 ≥2），进目录页 FAB →「一键缓存」；
  3. 任务完成后查 cached_chapters：content 全为单章规则提取值（length=83），批量脚本写入的内容（「\n[批量获取]」或诊断脚本 DIAG_BATCH_OK_idxN）均不存在。清缓存复跑结果相同（可复现）。
- **期望**：批量段内未被脚本跳过的章，缓存正文为脚本保存值（带标记）；被跳过/未保存章回退单章下载。
- **实际**：全部章回退单章下载；批量保存零写入。
- **排查线索**（只读，未改代码；全文见证据 `08_B_group_results.txt`）：APK 内 .so 含批量代码字符串（排除旧包）；DB ruleContent 存储正确；代码链静态走查各环节看似连通；logcat 无批量相关 warn/error（RustLogBridge 可见性存黑盒）；**慢脚本（sleep 3s/章）下批量保存曾生效一次**（B4 观察，取消后慢书 idx0 带「[批量获取]」）——生效与脚本耗时/时序相关，指向保存链路竞态；需开发侧插桩确认。
- **影响**：2.0.532 新增「批量获取正文」核心功能在设备 debug 构建上行为等于未启用；B1/B2 验收判据不成立。

其余组缺陷 0。观察项汇总：O-A1/O-A2（A 组，见 `06_A_group_results.txt`）、OBS-C-1/2/3（C 组）、OBS-D-1（D 组）、B3 来源不可证明限制（B 组）。

## 八、清理记录（按任务书逐项）

| 项 | 处置 | 复核证据 |
|---|---|---|
| 导入书源（5 个：快源/基本UTF8/诊断/慢源/失效源） | UI 书源管理批量删除 | `book_sources` COUNT=0，UI「暂无书源」 |
| 导入书籍（5 本）及目录/缓存 | 强停后 DB 清理 | `books`=0、`chapters`=0、`cached_chapters`=0 |
| 搜索历史/阅读记录 | DB 清理 | `search_keywords`=0、`readRecord`=0、`readRecordDaily`=0 |
| 下载任务残留 | DB 清理 | `caches` 中 cacheDownloadTask*:1-9/Index/NextId 全删 |
| 端口转发/反向 | `adb forward --remove` 1122/1123、`reverse --remove` 18931/18933 | forward/reverse --list 均空 |
| 临时测试站（18931 主站实例、18933 临时站） | 后台任务 TaskStop ×2 | 两任务均 killed |
| 临时文件 | 宿主机 qa_helper 内本批文件（脚本/日志/dump/素材 qa_volume_book.txt）删除；设备 /sdcard qa_dump.xml、qa_now.png、Download/qa_volume_book.txt 删除 | 历史批次文件未动（非本批范围） |
| Web 服务 | **已停止**：config:webService 置 false、设备 1122/1123 无监听（/proc/net/tcp 复核）、curl 000。说明：首次观察开关即 true（531 批遗留、非本批打开），按任务书清理要求结束时停止 | 「我的」页 Web 服务 tile + 端口复核 |
| 改动过的设置 | 倒序目录开关=关（A4 已恢复）；Web 书源访问令牌=清空（C5/D 组用后恢复，`config:jsSource%` 计数 0） | DB 复核 |
| 应用数据/卸载 | **未清除、未卸载**（按任务书） | — |
| 基线复核 | `books`=0、`book_sources`=0、`search_keywords`=0、`book_groups`=5 行（未动）、`highlight_tag_rules` id=2（未动）、`caches`=3 行（threadCount=16 基线行；recordHttpLog=false 应用启动自动回填默认值；webService=false 按任务书停止）| 清理后 DB 实读 |
| 终态冷启动冒烟 | force-stop → am start → 进程存活（pid 9546）、无崩溃提示、书架「书架还空着」（与 531 批结束基线一致） | UI dump 全节点扫描 |

本批**无 commit、无 push**；未修改应用源码与测试网站既有文件（18933 临时站为仓库外新建素材，B4 服务器侧延迟为其自身参数调整）。

## 九、结论汇总

| 项 | 结论 | 摘要 |
|---|---|---|
| 一 构建安装 | PASS | .so 指纹一致 REUSE；2.0.532/533 安装；首开冒烟正常 |
| A1 卷标题折叠/展开 | PASS | 箭头+动作名切换、章节隐藏恢复、他卷不受影响 |
| A2 卷管理菜单 | PASS | 恰两项，展开/折叠所有卷均有效 |
| A3 折叠状态不保留 | PASS | 退出重进全展开（预期行为） |
| A4 倒序下折叠中间卷 | PASS | 仅隐藏该卷自身章节，开关已恢复 |
| A5 目录搜索不应用折叠 | PASS | 折叠卷内章节可搜到 |
| A6 参考版对比 | **未验证** | 参考版两本书均无卷标题行（素材限制，如实记录） |
| B1 批量下载缓存标记 | **FAIL** | 缺陷 DEF-532-01（P1 候选）：批量保存零写入 |
| B2 跳过章无标记 | PASS（字面） | 对照意义随 DEF-532-01 失效 |
| B3 服务器日志请求次数 | 事实记录 | 每章恰一次无重复；「来源为脚本」不可证明 |
| B4 批量期间取消 | PASS | 三项判定过；附 DEF-532-01 竞态补强观察 |
| B5 不支持批量的源 | PASS | 行为如常 |
| C1 Web 服务+WS 连接 | PASS | 1122 HTTP 200；WS 1123 握手 101 |
| C2 「QA」逐条结果+Search finish | PASS | 3 条增量、close 1000 字节级验证 |
| C3 空关键词提示+关闭 | PASS | 「输入不能为空」+ close 1000 |
| C4 >256KB 消息关闭+重连 | PASS | 超限 TCP FIN 关闭（形态记录）；重连搜索正常 |
| C5 令牌开/关与恢复 | PASS | 无令牌 403、有令牌可搜、清空恢复原状 |
| D1 可用源校验 | PASS | 三项 true、captcha/redirect null |
| D2 失效源校验 | PASS | false+DNS 失败原因全文 |
| D3 两边结论一致 | PASS | 应用内与 HTTP 双向对照逐字一致 |
| E 回归+强停再开 | PASS | 搜索/详情/正文正常；重启无崩溃提示 |
| 清理 | 完成 | 见第八节逐项 |

**总体结论**：2.0.532（versionCode 533，debug）设备验收——目录分卷折叠（A）、WebSocket 搜索接口（C）、服务端书源校验统一（D）、基本功能回归（E）全部达到验收标准；**批量获取正文（B）存在阻塞性缺陷 DEF-532-01**：核心保存链路在快脚本场景不生效（行为等于未启用），建议开发侧插桩定位竞态后修复复验；A6 因参考版无带卷书籍记未验证。