package io.legado.flutter

import android.annotation.SuppressLint
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.webkit.JavascriptInterface
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.CookieManager
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * WebView 桥接 — 反爬验证 + BackstageWebView 语义（cacheMode / java·source 注入）
 *
 * 支持方法：
 * - loadUrl / evaluateJs / close：既有验证码通道（纯字符串语义不变）
 * - backstageEval：对齐 Kotlin BackstageWebView（cacheFirst→LOAD_CACHE_ELSE_NETWORK；
 *   isRule 或 sourceKey 非空时注入 java/source/cache JavascriptInterface +
 *   getInjectionString；B1 加法式返回 cookie 回流信封，见 [buildEnvelope]；
 *   B2 webView 主路径 eval 结果空/命中挑战签名时按阶梯重试，见
 *   [RETRY_LADDER_MS] / [CHALLENGE_SIGNATURES]；批2a 加法式：headers
 *   （逐请求请求头 JSON 对象串）→ loadUrl(url, headerMap) + UA 设
 *   userAgentString，信封追加 final_url / is_redirect 键）
 *
 * — WebViewBridge + Bridge｜2026-08-13｜项 B/B1 cookie 回流 + sourceKey
 * ｜2026-09-26 项 B/B2 eval 重试阶梯
 * ｜2026-12-27 backstageEval 加载完成双信号检测（系统回调 + 轮询兜底）
 * + 全局超时 60s→15s，使 Dart 回退能在搜索预算内接手
 * （docs/DEBUG_20261227_SEARCH_FAILS.md §4.6 主因/次因修复）
 */
class WebViewBridge {

    private var webView: WebView? = null
    // [销毁竞态防护 | 2026-09-26] 已销毁标志：置位后一切后续回调立即让路
    private var destroyed = false
    private val handler = Handler(Looper.getMainLooper())

    companion object {
        private const val TAG = "WebViewBridge"

        /** 验证码通道（loadUrl/evaluateJs）全局超时：保持 60s（用户交互路径，不随本次修复调整） */
        private const val TIMEOUT_MS = 60_000L

        /**
         * [2026-12-27 修复] backstageEval 全局超时：60s → 15s。
         *
         * 取值依据（各等待时间的预算关系）——Rust 侧等待本通道回传的预算：
         * - 搜索路径 25s（SEARCH_WEBVIEW_WAIT_TIMEOUT，rust/legado-ffi/src/api/
         *   search.rs；单源外层预算 30s）；
         * - 详情/目录/正文 60s（DEFAULT_WEBVIEW_TIMEOUT，rust/legado-core/src/
         *   webview_channel.rs；web_book.rs 各调用点沿用）；
         * - 规则级 Mode.WebJs 10s（RULE_WEBVIEW_TIMEOUT）。
         *
         * 旧值 60s ≥ 搜索预算 25s：原生失败后 Dart 侧 webview_flutter 回退
         * 永远来不及在搜索等待窗口内启动，回退结果恒成孤儿重载（次因，见
         * docs/DEBUG_20261227_SEARCH_FAILS.md §4.6）。新值 15s 下搜索路径
         * 25s − 15s = 10s 留给回退（回退 = WebView 创建 + 页面重载 + 延时等待 +
         * eval，实测约 3–5s，留有一倍余量）；详情路径 60s − 15s = 45s 更宽裕。
         * 正常路径不受影响：加载完成检测兜底（轮询，见 [LOAD_POLL_DEADLINE_MS]）
         * 引入后正常页面原生约 2–5s 即完成，远低于 15s；本值只约束异常缓慢/
         * 停滞的加载。规则级 10s 预算小于本值，失败时回退仍赶不上（与现状一致，
         * 修复需改 Rust 侧预算，本次不做）。
         */
        private const val BACKSTAGE_TIMEOUT_MS = 15_000L

        /**
         * [2026-12-27 修复] 加载完成轮询兜底：间隔 300ms、上限 14s。
         *
         * 主因（2026-12-27 设备验证实测修正）：原判「detached WebView 的
         * onPageFinished 回调未在应用侧生效、eval 链从未排程」（见
         * docs/DEBUG_20261227_SEARCH_FAILS.md §4.6）系误诊——回调实际有递送
         * （一次性守卫标志确被回调置位），真根因是实例字段 destroyed 无重置
         * 点、首次调用后恒为 true，onPageFinished 与轮询的 destroyed 检查
         * 永久拦截完成信号（修复：backstageEval 内 destroyInternal() 后重置
         * destroyed=false）。本轮询兜底仍保留为双保险（防回调真不递送的环境）。
         * loadUrl 后以本间隔轮询
         * WebView 自报的 progress/url 作完成信号兜底：系统回调与轮询任一先到
         * 即进入等待+eval 阶段，onPageFinished 内一次性守卫（pageFinishedFlag）
         * 保证后续步骤只执行一次。上限 14s（比全局超时早 1s）：到上限仍未完成
         * → 按 LOAD_STALLED 失败并销毁，尽早让位 Dart 回退（搜索预算 25s 内
         * 仍余约 11s 给回退）；全局超时 [BACKSTAGE_TIMEOUT_MS] 仍兜底
         * 「完成检测之后的 eval 阶段停滞」。
         */
        private const val LOAD_POLL_INTERVAL_MS = 300L
        private const val LOAD_POLL_DEADLINE_MS = 14_000L

        /** B2 eval 重试阶梯（可配置常量）：[200,400,600,800,1000]ms 循环 */
        private val RETRY_LADDER_MS = longArrayOf(200L, 400L, 600L, 800L, 1000L)

        /** B2 最大重试次数（30 次，累计阶梯 ≤18s，总预算受 [BACKSTAGE_TIMEOUT_MS] 约束） */
        private const val MAX_EVAL_RETRIES = 30

        /** B2 挑战签名（可配置常量）：WAF 挑战页标志，命中即按阶梯重试 */
        private val CHALLENGE_SIGNATURES = listOf("acw_sc__v2", "setCookie", "正在验证")

        /** 对齐 WebJsExtensions 随机接口名，避免与页面全局冲突 */
        private fun randomIfaceName(): String {
            val u = UUID.randomUUID().toString().replace("-", "")
            val letter = ('a' + (u[0].code % 26))
            return letter + u.substring(1, 12)
        }
    }

    /** 包装 MethodChannel.Result，防止重复回复 */
    private class SafeResult(private val result: MethodChannel.Result) {
        private val completed = AtomicBoolean(false)

        val isCompleted: Boolean get() = completed.get()

        fun success(value: Any?) {
            if (completed.compareAndSet(false, true)) {
                result.success(value)
            }
        }

        fun error(code: String, message: String?, details: Any?) {
            if (completed.compareAndSet(false, true)) {
                result.error(code, message, details)
            }
        }

        fun notImplemented() {
            if (completed.compareAndSet(false, true)) {
                result.notImplemented()
            }
        }
    }

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result, context: Context) {
        val safeResult = SafeResult(result)
        when (call.method) {
            "loadUrl" -> {
                val url = call.argument<String>("url")
                    ?: return safeResult.error("ARG_ERROR", "url is required", null)
                val js = call.argument<String>("javaScript")
                loadUrlWithJs(url, js, safeResult, context)
            }
            "evaluateJs" -> {
                val js = call.argument<String>("javaScript")
                    ?: return safeResult.error("ARG_ERROR", "javaScript is required", null)
                evaluateJs(js, safeResult)
            }
            "backstageEval" -> {
                // [并发竞态修复 | 2026-09-26] 每次调用独立实例：共享实例的
                // destroyInternal 会销毁上一个（在途）调用正在使用的 WebView，
                // 被销毁 WebView 的 chromium 回调再触发即在原生层 NPE 崩溃
                // 整个应用（真机实测：916 源并发搜索）。backstageEval 的
                // WebView 生命周期由本次调用闭环（完成自毁 + 超时兜底），
                // 独立实例无共享状态损失。
                WebViewBridge().backstageEval(call, safeResult, context)
            }
            "close" -> {
                destroy()
                safeResult.success(null)
            }
            else -> safeResult.notImplemented()
        }
    }

    /**
     * 对齐 BackstageWebView.getStrResponse：
     * action=webView | webViewGetSource | webViewGetOverrideUrl
     *
     * B1 加法式返回值：有 cookie 回流时返回信封
     * `{"result": ..., "cookies": {"<url>": "k=v; ..."}}`（CookieManager
     * 按 finalUrl 读取）；无 cookie 时返回纯结果串（与旧版语义一致，
     * 旧版 Kotlin 返回的纯串 Dart 侧按「非信封」兜底解析）。
     *
     * [2026-12-27 修复] 加载完成检测为双信号：系统 onPageFinished 回调（首选）
     * + 轮询兜底（progress/url，见 [LOAD_POLL_DEADLINE_MS]），任一先到即进入
     * 等待+eval，一次性守卫防重复执行；全局超时 [BACKSTAGE_TIMEOUT_MS]=15s
     * （旧 60s 使 Dart 回退赶不上搜索预算，取值理由见 companion 注释与
     * docs/DEBUG_20261227_SEARCH_FAILS.md §4.6）。
     */
    @SuppressLint("SetJavaScriptEnabled")
    private fun backstageEval(call: MethodCall, result: SafeResult, context: Context) {
        val action = call.argument<String>("action") ?: "webView"
        val url = call.argument<String>("url").orEmpty()
        val html = call.argument<String>("html").orEmpty()
        val js = call.argument<String>("javaScript").orEmpty()
        val sourceRegex = call.argument<String>("sourceRegex").orEmpty()
        val overrideUrlRegex = call.argument<String>("overrideUrlRegex").orEmpty()
        val cacheFirst = call.argument<Boolean>("cacheFirst") == true
        val isRule = call.argument<Boolean>("isRule") == true
        val resultJson = call.argument<String>("result").orEmpty()
        val delayTime = (call.argument<Number>("delayTime")?.toLong() ?: 0L).coerceAtLeast(0L)
        val sourceKey = call.argument<String>("sourceKey").orEmpty()
        // B4（设计文档 §3 项 B）：Rust 按请求 URL 域从 JS cookie store
        // 预取的属域 cookie（"k1=v1; k2=v2"，无则空串）
        val cookie = call.argument<String>("cookie").orEmpty()
        // 批2a（加法式）：逐请求请求头 JSON 对象串（空串 = 无；Rust 侧已
        // 剔除 proxy 伪头、未并入属域 JS cookie——cookie 经上方 cookie
        // 字段由 CookieManager 预写，不依赖 Cookie 头）
        val headerMap = parseHeaderMap(call.argument<String>("headers").orEmpty())
        // 对齐参考版 BackstageWebView.createWebView：headerMap[UA] 非空时
        // 作为 WebView UA（AppConst.UA_NAME = "User-Agent"，大小写不敏感）
        val userAgent = headerMap.entries
            .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
            ?.value
            .orEmpty()

        // B1（设计文档 §2.2 G4）：sourceKey 非空按 isRule 同等口径生效
        // （对齐上游 tag 语义）——注入 java/source/cache 接口、
        // window.result 与 eval 前缀，页内 JS 可经 java 桥读取源 key
        val ruleLike = isRule || sourceKey.isNotEmpty()

        if (url.isEmpty() && html.isEmpty()) {
            result.success("")
            return
        }

        handler.post {
            try {
                destroyInternal()
                // [2026-12-27 修复·真根因] 重置生命周期标志：destroyInternal()
                // 为销毁上一个 WebView 会置 destroyed=true，而 destroyed 是
                // 实例字段、此前无任何重置点——首次调用起恒为 true，使
                // onPageFinished 与轮询兜底的 destroyed 检查永久拦截完成信号
                // （设备实测：超时日志 loadSignalled=true 即回调已到达并置位
                // 守卫，却因该检查静默早退，eval 链从未排程）。新操作开始
                // 即重新放行回调；重置置于 destroyInternal() 之后、新 WebView
                // 创建之前，销毁语义不受影响（旧 WebView 仍按延迟 2s 销毁）
                destroyed = false
                // [2026-12-27 崩溃诊断] 实例身份日志：onPageFinished 内
                // handler.postDelayed 曾实测 NPE（handler 为非空 val 字段
                // 却报 null receiver），记录本实例 hash 供回调侧比对
                Log.d(
                    TAG,
                    "backstageEval 实例 bridgeHash=${System.identityHashCode(this)} " +
                        "handlerHash=${System.identityHashCode(handler)} action=$action"
                )
                // B2：eval 重试阶梯的总预算锚点（与全局超时同一起算口径，
                // 保证等待 + 重试总耗时不超 BACKSTAGE_TIMEOUT_MS=15s）
                val opStartMs = System.currentTimeMillis()
                val nameJava = randomIfaceName()
                val nameSource = randomIfaceName()
                val nameCache = randomIfaceName()
                val cacheIface = WebCacheJsInterface()
                val sourceIface = SourceJsInterface(sourceKey)
                val javaIface = JavaJsInterface(sourceIface, cacheIface)

                if (resultJson.isNotEmpty()) {
                    cacheIface.putMemory("webview_result", resultJson)
                }

                val capturedOverride = AtomicBoolean(false)
                var overrideHit: String? = null
                // B1：当前页 cookie 快照（onPageFinished 捕获 + 最终 eval
                // 前重读），随结果信封回传，Rust 侧按 ETLD+1 归一落库
                var capturedCookies = ""
                // 批2a：重定向/页面跳转标记（对齐参考版 HtmlWebViewClient
                // .isRedirect：shouldOverrideUrlLoading 的 request.isRedirect
                // 或导航 URL ≠ 当前 URL 即置位），随结果信封回传
                val redirected = AtomicBoolean(false)
                // [2026-12-27 修复] 加载完成一次性守卫 + WebViewClient 实例引用：
                // 系统回调与轮询兜底共用同一道闸，先到的信号消费守卫进入
                // 等待+eval，后到的 no-op，保证后续步骤只执行一次
                //（原匿名对象内 private var pageFinished 轮询侧不可见，外提）
                val pageFinishedFlag = AtomicBoolean(false)
                var bridgeClient: WebViewClient? = null

                // [2026-12-27 修复] 加载完成轮询兜底（双保险——不单独依赖
                // 系统 onPageFinished 回调递送：真根因为 destroyed 恒 true
                // 拦截信号，已在上方重置修复；本兜底再防回调真不递送的
                // 环境，见 companion [LOAD_POLL_INTERVAL_MS] 注释）。loadUrl 后每
                // LOAD_POLL_INTERVAL_MS 读取 WebView 自报 progress/url：
                // progress>=100 且 url 已提交即视为加载完成（html 模式 url 可为
                // 空只看进度；about:blank 除外）。完成后复用 onPageFinished 体
                // （cookie 捕获 + window.result 注入 + 按 action 排程等待+eval），
                // 两条触发路径行为一致。上限 LOAD_POLL_DEADLINE_MS：到上限仍未
                // 完成 → 按 LOAD_STALLED 失败并销毁，尽早让位 Dart 回退；全局
                // 超时仍兜底「完成检测之后的 eval 阶段停滞」。
                fun pollLoadCompletion() {
                    if (result.isCompleted || destroyed) return
                    val wvNow = webView ?: return // WebView 已销毁：停止轮询
                    val elapsed = System.currentTimeMillis() - opStartMs
                    val progress = wvNow.progress
                    val currentUrl = wvNow.url?.toString().orEmpty()
                    val urlReady = html.isNotEmpty() ||
                        (currentUrl.isNotEmpty() && currentUrl != "about:blank")
                    if (progress >= 100 && urlReady) {
                        val client = bridgeClient
                        if (client != null) {
                            if (!pageFinishedFlag.get()) {
                                // 信号未被消费才记日志，避免系统回调已先处理时的误记
                                Log.d(
                                    TAG,
                                    "backstage 轮询检测到加载完成 elapsed=${elapsed}ms " +
                                        "progress=$progress url=$currentUrl"
                                )
                            }
                            client.onPageFinished(wvNow, currentUrl)
                            return
                        }
                        // 防御：client 未就绪（理论不可达），继续轮询
                    }
                    if (elapsed >= LOAD_POLL_DEADLINE_MS) {
                        // 轮询上限：页面仍未报告加载完成 → 按失败处理，让位回退
                        //（完成检查在前：恰好在上限时刻完成的页面不会被误判）
                        Log.w(
                            TAG,
                            "backstage 轮询达上限 elapsed=${elapsed}ms 仍未检测到加载完成 " +
                                "progress=$progress url=${wvNow.url} title=${wvNow.title}"
                        )
                        result.error(
                            "LOAD_STALLED",
                            "WebView load completion not detected within " +
                                "${LOAD_POLL_DEADLINE_MS}ms (progress=$progress)",
                            null
                        )
                        destroyInternal()
                        return
                    }
                    handler.postDelayed({ pollLoadCompletion() }, LOAD_POLL_INTERVAL_MS)
                }

                webView = WebView(context).apply {
                    settings.javaScriptEnabled = true
                    settings.domStorageEnabled = true
                    settings.blockNetworkImage = true
                    settings.mixedContentMode = WebSettings.MIXED_CONTENT_ALWAYS_ALLOW
                    settings.cacheMode =
                        if (cacheFirst) WebSettings.LOAD_CACHE_ELSE_NETWORK
                        else WebSettings.LOAD_DEFAULT
                    // 批2a：对齐参考版 BackstageWebView.createWebView——
                    // headerMap[UA] 非空时作为 WebView UA（否则保持系统默认）
                    if (userAgent.isNotEmpty()) {
                        settings.userAgentString = userAgent
                    }

                    // 对齐 BackstageWebView：ruleLike（isRule 或 sourceKey 非空）
                    // + html 时注入 java/source/cache（B1 同等口径）
                    if (ruleLike && html.isNotEmpty()) {
                        addJavascriptInterface(cacheIface, nameCache)
                        addJavascriptInterface(sourceIface, nameSource)
                        addJavascriptInterface(javaIface, nameJava)
                    }

                    webViewClient = object : WebViewClient() {
                        override fun shouldOverrideUrlLoading(
                            view: WebView,
                            request: WebResourceRequest
                        ): Boolean {
                            // 批2a：重定向标记（对齐参考版 HtmlWebViewClient
                            // .shouldOverrideUrlLoading：API 24+ 用
                            // request.isRedirect，旧版按 URL ≠ 当前页判定）
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                                if (request.isRedirect) redirected.set(true)
                            } else if (request.url?.toString() != view.url) {
                                redirected.set(true)
                            }
                            if (action == "webViewGetOverrideUrl" &&
                                overrideUrlRegex.isNotEmpty()
                            ) {
                                val u = request.url?.toString().orEmpty()
                                if (u.isNotEmpty() &&
                                    Regex(overrideUrlRegex).containsMatchIn(u)
                                ) {
                                    if (capturedOverride.compareAndSet(false, true)) {
                                        overrideHit = u
                                        // B1：拦截命中 URL 的 cookie 随结果回传
                                        val c =
                                            CookieManager.getInstance().getCookie(u).orEmpty()
                                        result.success(buildEnvelope(u, c, u))
                                        destroyInternal()
                                    }
                                    return true
                                }
                            }
                            return false
                        }

                        override fun onPageFinished(view: WebView?, finishedUrl: String?) {
                            super.onPageFinished(view, finishedUrl)
                            // [2026-12-27 修复] 一次性守卫改用共享 pageFinishedFlag：
                            // 系统回调与轮询兜底（pollLoadCompletion 直接复用本方法）
                            // 先到的消费守卫，后到的 no-op
                            if (!pageFinishedFlag.compareAndSet(false, true)) return
                            if (result.isCompleted) return
                            if (destroyed) return
                            // [2026-12-27 修复] 可观测性（DEBUG_20261227 §4.9 清单项 1）：
                            // 记录信号到达与 view 空性——区分「回调未递送」与
                            // 「递送但 view==null」两个子变体
                            Log.d(
                                TAG,
                                "backstage 加载完成信号处理 elapsed=" +
                                    "${System.currentTimeMillis() - opStartMs}ms " +
                                    "url=${finishedUrl.orEmpty()} viewNull=${view == null} " +
                                    // [2026-12-27 崩溃诊断] 与 backstageEval 实例
                                    // 日志比对：确认回调 closure 指向本次调用实例
                                    "bridgeHash=${System.identityHashCode(this@WebViewBridge)} " +
                                    "handlerHash=${System.identityHashCode(this@WebViewBridge.handler)}"
                            )
                            if (view == null) {
                                Log.w(
                                    TAG,
                                    "backstage 加载完成信号到达但 view 为 null" +
                                        "（后续排程按既有 view?. 语义跳过，由全局超时/回退兜底）"
                                )
                            }

                            // B1：首次 onPageFinished 捕获当前页 cookie（WAF 挑战
                            // 页通常由验证 JS 写入 cookie，最终 eval 前再重读）
                            val fUrl = finishedUrl ?: view?.url?.toString().orEmpty()
                            if (fUrl.isNotEmpty()) {
                                capturedCookies =
                                    CookieManager.getInstance().getCookie(fUrl).orEmpty()
                            }

                            // 对齐：window.result = cache.getFromMemory('webview_result')
                            if (ruleLike && resultJson.isNotEmpty()) {
                                view?.evaluateJavascript(
                                    "window.result = $nameCache.getFromMemory('webview_result');",
                                    null
                                )
                            }

                            when (action) {
                                "webViewGetOverrideUrl" -> {
                                    // 触发型 JS 后等待跳转；超时见下方排程
                                    // [2026-12-27 崩溃根因修复] 本匿名对象定义在
                                    // WebView().apply{} 作用域内，裸 handler 会被
                                    // 解析为 WebView.getHandler() 合成属性（detached
                                    // WebView 返回 null → NPE，设备实测），必须显式
                                    // 限定为桥实例字段（下同）
                                    if (js.isNotEmpty()) {
                                        // [UI 四项对齐｜第四项 | 2026-12-27 用户裁决]
                                        // 页面加载后执行脚本前的基础等待：参考版
                                        // BackstageWebView.kt:209/343 为 1000ms，
                                        // 原版 upstream 最新代码为 100ms（commit
                                        // d15ddaa45b 提速改动），两者不一致，需由
                                        // 用户决定；我方原即 100ms，暂保持原样，
                                        // 待用户裁决后再对齐。验证码通道
                                        // （loadUrl/evaluateJs）自有 500ms 等待，
                                        // 与本项无关，保持原样。
                                        this@WebViewBridge.handler.postDelayed({
                                            view?.evaluateJavascript(js, null)
                                        }, 100L + delayTime)
                                    }
                                }
                                "webViewGetSource" -> {
                                    val wait = if (delayTime > 0) delayTime else 900L
                                    if (js.isNotEmpty()) {
                                        view?.evaluateJavascript(js, null)
                                    }
                                    this@WebViewBridge.handler.postDelayed({
                                        if (result.isCompleted) return@postDelayed
                                        sniffSource(view, finishedUrl, sourceRegex, result)
                                    }, wait)
                                }
                                else -> {
                                    // webView：延时后执行 JS（缺省 outerHTML）
                                    // [UI 四项对齐｜第四项 | 2026-12-27 用户裁决]
                                    // 带脚本分支的基础等待保持我方原样 100ms：
                                    // 参考版为 1000ms、原版最新代码为 100ms，
                                    // 两者不一致待用户决定（详见
                                    // webViewGetOverrideUrl 分支注释）。js 为空
                                    // 的 900ms 兜底是另一语义（对应原版
                                    // javaScript==null 时 delayTime=900 的缺省），
                                    // 非「脚本执行前基础等待」，保持不动。
                                    val wait = if (js.isEmpty()) {
                                        if (delayTime > 0) delayTime else 900L
                                    } else {
                                        100L + delayTime
                                    }
                                    // B2 eval 重试阶梯（局部递归函数：捕获局部
                                    // capturedCookies / result / opStartMs）
                                    //
                                    // eval 结果空 / 命中挑战签名（CHALLENGE_SIGNATURES，
                                    // WAF 挑战页标志）→ 按 [200,400,600,800,1000]ms
                                    // 阶梯重试至多 MAX_EVAL_RETRIES 次；总预算受
                                    // BACKSTAGE_TIMEOUT_MS 约束（自 opStartMs 起算，
                                    // 剩余不足直接采纳最后结果——全局超时兜底会先触发）。
                                    // cookie 快照在最终采纳时重读（重试窗口内验证
                                    // 流程可能新写 cookie，以最新快照为准，B1 口径）
                                    fun evalWithRetry(wv: WebView, script: String, attempt: Int) {
                                        wv.evaluateJavascript(script) { value ->
                                            if (result.isCompleted) return@evaluateJavascript
                                            val text = unescapeJsResult(value)
                                            // [2026-12-27 修复] 可观测性（§4.9 清单项 3）：
                                            // 脚本已执行并取到结果——只记长度，不记内容
                                            Log.d(
                                                TAG,
                                                "backstage JS 执行返回结果 attempt=$attempt " +
                                                    "elapsed=${System.currentTimeMillis() - opStartMs}ms " +
                                                    "len=${text.length}"
                                            )
                                            val remaining =
                                                BACKSTAGE_TIMEOUT_MS -
                                                (System.currentTimeMillis() - opStartMs)
                                            if (attempt < MAX_EVAL_RETRIES &&
                                                needsRetryResult(text) &&
                                                remaining > 0
                                            ) {
                                                val delay = RETRY_LADDER_MS[
                                                    attempt % RETRY_LADDER_MS.size
                                                ].coerceAtMost(remaining)
                                                // [2026-12-27 修复] 可观测性：结果为空或
                                                // 命中挑战签名，按阶梯重试
                                                Log.d(
                                                    TAG,
                                                    "backstage JS 结果需重试 attempt=$attempt " +
                                                        "delay=${delay}ms（空或命中挑战签名）"
                                                )
                                                this@WebViewBridge.handler.postDelayed({
                                                    if (!result.isCompleted) {
                                                        evalWithRetry(wv, script, attempt + 1)
                                                    }
                                                }, delay)
                                                return@evaluateJavascript
                                            }
                                            val cUrl = wv.url?.toString().orEmpty()
                                            capturedCookies =
                                                CookieManager.getInstance()
                                                    .getCookie(cUrl).orEmpty()
                                            // 批2a：webView 主路径携带元信息
                                            // （final_url = 最终页 URL，
                                            // is_redirect = 重定向标记）
                                            result.success(
                                                buildEnvelope(
                                                    text,
                                                    capturedCookies,
                                                    cUrl,
                                                    cUrl,
                                                    redirected.get(),
                                                )
                                            )
                                            destroyInternal()
                                        }
                                    }
                                    // [2026-12-27 崩溃根因修复] 裸 handler 被解析为
                                    // WebView.getHandler()（apply 作用域劫持，见
                                    // webViewGetOverrideUrl 分支注释），detached
                                    // WebView 下为 null → NPE。显式限定桥实例字段；
                                    // try-catch 保留为兜底：异常时记堆栈+实例身份，
                                    // 主动失败让位 Dart 回退，避免进程崩溃
                                    try {
                                        this@WebViewBridge.handler.postDelayed({
                                            // [崩溃防护 | 2026-09-26] 簇B 修复使
                                            // java.webView(null,…) 真正可达，桥内
                                            // 并发竞态的 NPE（WebViewBridge.kt:217
                                            // 真机实测）会杀死整个应用——降级为日志，
                                            // 该源按超时/空结果失败
                                            try {
                                                if (!result.isCompleted) {
                                                    val userJs =
                                                        if (js.isNotEmpty()) js
                                                        else "document.documentElement.outerHTML"
                                                    val injection =
                                                        if (ruleLike && html.isNotEmpty()) {
                                                            "try{var cache=$nameCache,source=$nameSource,java=$nameJava;}catch(e){}\n"
                                                        } else ""
                                                    view?.let { wv ->
                                                        // [2026-12-27 修复] 可观测性
                                                        // （§4.9 清单项 2）：等待结束、
                                                        // 即将执行 JS——已用时间与脚本长度
                                                        Log.d(
                                                            TAG,
                                                            "backstage 等待结束排程 JS 执行 " +
                                                                "elapsed=${System.currentTimeMillis() - opStartMs}ms " +
                                                                "scriptLen=${(injection + userJs).length}"
                                                        )
                                                        evalWithRetry(wv, injection + userJs, 0)
                                                    }
                                                }
                                            } catch (t: Throwable) {
                                                Log.e(TAG, "webViewEval", t)
                                                destroyInternal()
                                            }
                                        }, wait)
                                    } catch (t: Throwable) {
                                        Log.e(
                                            TAG,
                                            "backstage 完成信号排程失败 bridgeHash=" +
                                                System.identityHashCode(this@WebViewBridge),
                                            t
                                        )
                                        result.error(
                                            "SCHED_ERR",
                                            "schedule eval after onPageFinished failed: " +
                                                t.message,
                                            null
                                        )
                                        destroyInternal()
                                    }
                                }
                            }
                        }

                        override fun onReceivedError(
                            view: WebView?,
                            request: WebResourceRequest?,
                            error: WebResourceError?
                        ) {
                            super.onReceivedError(view, request, error)
                            if (request?.isForMainFrame == true && !result.isCompleted) {
                                // 对齐 Flutter 路径：资源错误按终态放行，仍尝试取结果
                                onPageFinished(view, view?.url)
                            }
                        }
                    }.also {
                        // [2026-12-27 修复] 捕获客户端实例：轮询兜底复用其
                        // onPageFinished 体（单一代码路径，内含一次性守卫）
                        bridgeClient = it
                    }
                }

                handler.postDelayed({
                    if (!result.isCompleted) {
                        // [2026-12-27 修复] 全局超时判定日志（§4.9 清单项 4）：
                        // 卡点状态快照——完成信号是否已收到、停在哪一环
                        val wvSnap = webView
                        Log.w(
                            TAG,
                            "backstage 全局超时判定 elapsed=" +
                                "${System.currentTimeMillis() - opStartMs}ms " +
                                "loadSignalled=${pageFinishedFlag.get()} action=$action " +
                                "progress=${wvSnap?.progress} url=${wvSnap?.url}"
                        )
                        if (action == "webViewGetOverrideUrl") {
                            result.success(
                                if (overrideHit != null) {
                                    buildEnvelope(
                                        overrideHit,
                                        capturedCookies,
                                        overrideHit,
                                    )
                                } else "[ERROR] webViewGetOverrideUrl 等待跳转超时"
                            )
                        } else {
                            result.error(
                                "TIMEOUT",
                                "WebView backstage timed out after ${BACKSTAGE_TIMEOUT_MS}ms",
                                null
                            )
                        }
                        destroyInternal()
                    }
                }, BACKSTAGE_TIMEOUT_MS)

                // B4（设计文档 §3 项 B）：load 前把 Rust 预取的属域 cookie
                // 逐对写入 WebView cookie jar（对齐上游 CookieManager
                // 预写口径，首请求即携带 JS 侧会话态）；cookie 与 url
                // 同生同灭——html-only 无 url 时 cookie 恒空，天然跳过
                if (cookie.isNotEmpty() && url.isNotEmpty()) {
                    val cm = CookieManager.getInstance()
                    for (pair in cookie.split(';')) {
                        val p = pair.trim()
                        if (p.isNotEmpty()) cm.setCookie(url, p)
                    }
                }

                val wv = webView!!
                if (html.isNotEmpty()) {
                    // [2026-12-27 修复] 可观测性：开始加载页面（不记内容只记长度）
                    Log.d(
                        TAG,
                        "backstage 开始加载页面(html) len=${html.length} " +
                            "baseUrl=${url.ifEmpty { "<无>" }} action=$action " +
                            "delayTime=$delayTime jsLen=${js.length}"
                    )
                    val base = if (url.isNotEmpty()) url else null
                    wv.loadDataWithBaseURL(base, html, "text/html", "utf-8", base)
                } else {
                    // URL 入口：初始 URL 命中 override 则直接返回
                    if (action == "webViewGetOverrideUrl" &&
                        overrideUrlRegex.isNotEmpty() &&
                        Regex(overrideUrlRegex).containsMatchIn(url)
                    ) {
                        result.success(url)
                        destroyInternal()
                        return@post
                    }
                    // 批2a：对齐参考版 BackstageWebView.loadUrl——headerMap
                    // 非空时经 loadUrl(url, additionalHttpHeaders) 透传逐请求
                    // 请求头（Cookie 头由系统忽略，cookie 走 CookieManager
                    // 预写，见上方 B4 段）
                    // [2026-12-27 修复] 可观测性：开始加载页面
                    Log.d(
                        TAG,
                        "backstage 开始加载页面(url) url=$url action=$action " +
                            "delayTime=$delayTime jsLen=${js.length} " +
                            "extraHeaders=${headerMap.isNotEmpty()}"
                    )
                    if (headerMap.isNotEmpty()) {
                        wv.loadUrl(url, headerMap)
                    } else {
                        wv.loadUrl(url)
                    }
                }

                // [2026-12-27 修复] load 后启动轮询兜底（一个间隔后首查；
                // override 初始命中早退路径已 return@post，不会到达此处）
                handler.postDelayed({ pollLoadCompletion() }, LOAD_POLL_INTERVAL_MS)
            } catch (e: Exception) {
                result.error("WEBVIEW_ERROR", e.message, e.stackTraceToString())
            }
        }
    }

    private fun sniffSource(
        view: WebView?,
        finishedUrl: String?,
        sourceRegex: String,
        result: SafeResult
    ) {
        if (sourceRegex.isEmpty()) {
            result.success("")
            destroyInternal()
            return
        }
        val regex = Regex(sourceRegex)
        if (!finishedUrl.isNullOrEmpty() && regex.containsMatchIn(finishedUrl)) {
            // B1：命中页 URL 的 cookie 随结果回传
            result.success(
                buildEnvelope(
                    finishedUrl,
                    CookieManager.getInstance().getCookie(finishedUrl).orEmpty(),
                    finishedUrl,
                )
            )
            destroyInternal()
            return
        }
        val collectJs = """
            (function(){
              var urls = [];
              try {
                performance.getEntriesByType('resource').forEach(function(r){ urls.push(r.name); });
              } catch (e) {}
              try {
                document.querySelectorAll('a[href],link[href],img[src],script[src],source[src],iframe[src],video[src],audio[src],embed[src],object[data]')
                  .forEach(function(el){
                    var u = el.src || el.href || el.data;
                    if (u) urls.push(u);
                  });
              } catch (e) {}
              return JSON.stringify(urls);
            })()
        """.trimIndent()
        view?.evaluateJavascript(collectJs) { value ->
            if (result.isCompleted) return@evaluateJavascript
            val listJson = unescapeJsResult(value)
            try {
                val arr = JSONArray(listJson)
                for (i in 0 until arr.length()) {
                    val candidate = arr.optString(i)
                    if (candidate.isNotEmpty() && regex.containsMatchIn(candidate)) {
                        // B1：命中资源 URL 的 cookie 随结果回传
                        result.success(
                            buildEnvelope(
                                candidate,
                                CookieManager.getInstance().getCookie(candidate).orEmpty(),
                                candidate,
                            )
                        )
                        destroyInternal()
                        return@evaluateJavascript
                    }
                }
            } catch (_: Exception) {
            }
            result.success("")
            destroyInternal()
        } ?: run {
            result.success("")
            destroyInternal()
        }
    }

    /** B2 重试判定：结果空（页面未就绪/外框空）或命中挑战签名（WAF 挑战页标志） */
    private fun needsRetryResult(text: String): Boolean {
        if (text.isEmpty()) return true
        return CHALLENGE_SIGNATURES.any { sig -> text.contains(sig) }
    }

    /**
     * B1 cookie 回流信封（加法式）：无 cookie 且无元信息时返回纯结果串
     * （与旧版语义逐字节一致，旧版 Kotlin 兼容）；有 cookie 时返回
     * `{"result": ..., "cookies": {"<cookieUrl>": "k=v; ..."}}`。
     *
     * 批2a（加法式）：[finalUrl] / [isRedirect] 非缺省时信封追加
     * `final_url` / `is_redirect` 键（契约 §2.3）；旧 Dart 忽略未知键、
     * 旧 Kotlin 缺键由 Dart 按空串 + false 兜底。Dart 侧
     * [PlatformBridgeService] 解析信封，非信封值按纯结果兜底。
     */
    private fun buildEnvelope(
        resultText: String,
        cookies: String,
        cookieUrl: String,
        finalUrl: String = "",
        isRedirect: Boolean = false,
    ): String {
        val hasCookies = cookies.isNotEmpty() && cookieUrl.isNotEmpty()
        val hasMeta = finalUrl.isNotEmpty() || isRedirect
        if (!hasCookies && !hasMeta) return resultText
        return JSONObject().apply {
            put("result", resultText)
            if (hasCookies) {
                put("cookies", JSONObject().apply { put(cookieUrl, cookies) })
            }
            if (finalUrl.isNotEmpty()) put("final_url", finalUrl)
            if (isRedirect) put("is_redirect", true)
        }.toString()
    }

    /**
     * 批2a：解析逐请求请求头 JSON 对象串为有序 Map（空串 / 非法 JSON /
     * 非对象 → 空 Map；值一律 optString 归一）。
     */
    private fun parseHeaderMap(json: String): LinkedHashMap<String, String> {
        val map = LinkedHashMap<String, String>()
        if (json.isEmpty()) return map
        try {
            val obj = JSONObject(json)
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                map[k] = obj.optString(k)
            }
        } catch (_: Exception) {
            // 非法 JSON：按无附加头处理（不阻断执行）
        }
        return map
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun loadUrlWithJs(
        url: String,
        js: String?,
        result: SafeResult,
        context: Context
    ) {
        handler.post {
            try {
                destroyInternal()

                webView = WebView(context).apply {
                    settings.javaScriptEnabled = true
                    settings.domStorageEnabled = true
                    settings.userAgentString = settings.userAgentString
                    settings.mixedContentMode = WebSettings.MIXED_CONTENT_ALWAYS_ALLOW

                    webViewClient = object : WebViewClient() {
                        private var pageFinished = false

                        override fun onPageFinished(view: WebView?, finishedUrl: String?) {
                            super.onPageFinished(view, finishedUrl)
                            if (pageFinished) return
                            pageFinished = true

                            if (js != null) {
                                // [2026-12-27 修复] 与 backstageEval 通道同源的
                                // 作用域劫持：本匿名对象定义在 WebView().apply{}
                                // 内，裸 handler 被解析为 WebView.getHandler()
                                // 合成属性（javap 字节码实证
                                // invokevirtual WebView.getHandler），detached
                                // WebView 下为 null → NPE。显式限定桥实例字段；
                                // 仅修引用，等待时间（500ms）与超时（TIMEOUT_MS）
                                // 等原有行为不变
                                this@WebViewBridge.handler.postDelayed({
                                    evaluateJsInternal(js, result)
                                }, 500)
                            } else {
                                result.success(finishedUrl)
                            }
                        }

                        override fun onReceivedError(
                            view: WebView?,
                            request: WebResourceRequest?,
                            error: WebResourceError?
                        ) {
                            super.onReceivedError(view, request, error)
                            if (request?.isForMainFrame == true) {
                                result.error(
                                    "LOAD_ERROR",
                                    "Failed to load: ${error?.description}",
                                    null
                                )
                            }
                        }
                    }
                }

                handler.postDelayed({
                    if (!result.isCompleted) {
                        result.error("TIMEOUT", "WebView load timed out after ${TIMEOUT_MS}ms", null)
                        destroyInternal()
                    }
                }, TIMEOUT_MS)

                webView?.loadUrl(url)
            } catch (e: Exception) {
                result.error("WEBVIEW_ERROR", e.message, e.stackTraceToString())
            }
        }
    }

    private fun evaluateJs(js: String, result: SafeResult) {
        handler.post {
            if (webView == null) {
                result.error("NO_WEBVIEW", "WebView not initialized. Call loadUrl first.", null)
                return@post
            }
            evaluateJsInternal(js, result)
        }
    }

    @Suppress("DEPRECATION")
    private fun evaluateJsInternal(js: String, result: SafeResult) {
        webView?.evaluateJavascript(js) { value ->
            if (!result.isCompleted) {
                result.success(value)
            }
        }
    }

    fun destroy() {
        handler.post { destroyInternal() }
    }

    private fun destroyInternal() {
        if (destroyed) return
        destroyed = true
        val wv = webView
        webView = null
        wv?.let {
            // 真销毁延迟 2s：让在途 chromium 回调（onPageFinished 等）先
            // 落地——同步 destroy() 会把在途内部 Handler 置空，回调里的
            // evaluateJavascript 再触发即 NPE（真机崩溃根因）
            handler.postDelayed({
                try {
                    it.stopLoading()
                    it.loadUrl("about:blank")
                    it.clearHistory()
                    it.removeJavascriptInterface("java")
                    it.destroy()
                } catch (_: Exception) {
                }
            }, 2000L)
        }
    }

    /** evaluateJavascript 回调值为 JSON 编码字符串 */
    private fun unescapeJsResult(raw: String?): String {
        if (raw.isNullOrEmpty() || raw == "null") return ""
        return try {
            org.json.JSONTokener(raw).nextValue()?.let {
                when (it) {
                    is String -> it
                    else -> it.toString()
                }
            } ?: raw
        } catch (_: Exception) {
            var s = raw
            if (s.length >= 2 && s.startsWith("\"") && s.endsWith("\"")) {
                s = s.substring(1, s.length - 1)
                    .replace("\\\"", "\"")
                    .replace("\\n", "\n")
                    .replace("\\\\", "\\")
            }
            s
        }
    }

    // ─── JavascriptInterface：对齐 WebCacheManager / BaseSource / 精简 java ───

    class WebCacheJsInterface {
        private val memory = ConcurrentHashMap<String, String>()

        @JavascriptInterface
        fun put(key: String, value: String) {
            memory[key] = value
        }

        @JavascriptInterface
        fun putMemory(key: String, value: String) {
            memory[key] = value
        }

        @JavascriptInterface
        fun getFromMemory(key: String): String? = memory[key]

        @JavascriptInterface
        fun deleteMemory(key: String) {
            memory.remove(key)
        }

        @JavascriptInterface
        fun get(key: String): String? = memory[key]

        @JavascriptInterface
        fun delete(key: String) {
            memory.remove(key)
        }
    }

    class SourceJsInterface(private val sourceKey: String) {
        private val vars = ConcurrentHashMap<String, String>()
        private var variable: String = ""
        private var loginHeader: String = ""
        private var loginInfo: String = ""

        @JavascriptInterface
        fun getKey(): String = sourceKey

        @JavascriptInterface
        fun get(key: String): String = vars[key] ?: ""

        @JavascriptInterface
        fun put(key: String, value: String): String {
            vars[key] = value
            return value
        }

        @JavascriptInterface
        fun getVariable(): String = variable

        @JavascriptInterface
        fun putVariable(value: String?) {
            variable = value ?: ""
        }

        @JavascriptInterface
        fun getLoginHeader(): String? = loginHeader.ifEmpty { null }

        @JavascriptInterface
        fun getLoginInfo(): String? = loginInfo.ifEmpty { null }

        @JavascriptInterface
        fun putLoginInfo(info: String): Boolean {
            loginInfo = info
            return true
        }

        @JavascriptInterface
        fun removeLoginInfo() {
            loginInfo = ""
        }

        @JavascriptInterface
        fun login() {
            // 页内登录钩子：完整登录链在无头 QuickJS；此处为可调用空实现
        }
    }

    /**
     * 精简 `java` 桥：页内常用同步 API + 变量读写。
     * 网络类 API（ajax 等）返回空串，复杂逻辑仍走无头宿主。
     */
    class JavaJsInterface(
        private val source: SourceJsInterface,
        private val cache: WebCacheJsInterface
    ) {
        @JavascriptInterface
        fun get(key: String): String = source.get(key)

        @JavascriptInterface
        fun put(key: String, value: String): String = source.put(key, value)

        @JavascriptInterface
        fun getString(rule: String?): String = ""

        @JavascriptInterface
        fun ajax(url: String?): String = ""

        @JavascriptInterface
        fun getSource(): SourceJsInterface = source

        @JavascriptInterface
        fun toast(msg: String?) {
            // no-op：后台 WebView 无 UI
        }

        @JavascriptInterface
        fun log(msg: String?) {
            android.util.Log.d("LegadoWebJs", msg ?: "")
        }

        @JavascriptInterface
        fun getWebView(): String = ""

        /** 对齐 WebJsExtensions.request：异步结果写入 cache，由页内 Promise 轮询 */
        @JavascriptInterface
        fun request(funName: String, jsParam: Array<String?>, id: String) {
            cache.putMemory(id, "")
            android.util.Log.d(
                "LegadoWebJs",
                "java.request($funName) 页内异步未全量实现，返回空（id=$id）"
            )
        }
    }
}
