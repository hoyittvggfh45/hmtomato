package com.wanyuan.tongguan

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import org.jsoup.Jsoup
import org.jsoup.nodes.Element

class QuickJSBridge {
    // eval 并发上限 3：原来是无界的 newCachedThreadPool，市场自动
    // 更新、手点安装 probe、打开插件站三路能同时跑多个 eval，每个
    // QuickJS runtime 堆上限 32MB 再加 jsoup 解析，内存峰值没顶，
    // 鸿蒙容器内存更紧时会被系统杀掉（外观就是闪退）。改成固定
    // 3 线程池把同时执行的 eval 收住，多出来的排队；status 等轻
    // 调用不走这个池，不受影响。
    private val executor = Executors.newFixedThreadPool(3)
    private val mainHandler = Handler(Looper.getMainLooper())

    companion object {
        // 库缺失时不许炸启动：QuickJSBridge 在引擎装配时就实例化，
        // 这里抛 UnsatisfiedLinkError 会直接闪退。改为惰性加载：
        // 库在才能调 nativeEval，缺失时 eval 回 quickjs_unavailable、
        // status 如实报不可用，绝不在启动时抛。
        @Volatile
        private var nativeLoaded: Boolean? = null

        // 库能加载 ≠ 方法能调（2026-12-29）：包名迁移后 .so 里的
        // JNI 符号还停在旧包名，loadLibrary 照旧成功、status 照旧
        // 报可用，一调 nativeEval 就 UnsatisfiedLinkError —— 海阔
        // 规则 JS 全灭还查不出来。第一次真调失败就把这个旗子立起来，
        // 之后 status 如实报不可用，别再拿「能加载」冒充「能用」。
        @Volatile
        private var nativeBroken = false

        private fun ensureNativeLoaded(): Boolean {
            nativeLoaded?.let { return it }
            val loaded = try {
                System.loadLibrary("huoyi_quickjs")
                true
            } catch (error: Throwable) {
                false
            }
            nativeLoaded = loaded
            return loaded
        }

        private val httpClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(15, TimeUnit.SECONDS)
                .build()
        }

        private const val USER_AGENT =
            "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36"

        /// Cloudflare 挑战页标记：fetch 把「确认被盾挡住」的正文加这个前缀
        /// 回给 JS，垫片据此抛中文错误。不再静默回空串冒充「暂无内容」。
        private const val CF_BLOCKED_MARKER = "\u0001CF"

        /// 按响应头/meta 声明的字符集解码：不少老站（尤其国产影视站）
        /// 还是 GBK/GB2312，硬按 UTF-8 解出来全是乱码，正则一个都
        /// 匹配不到 —— 外观同样是「解析成功但零条」。这里先看响应头，
        /// 再看页面 meta，认不出才回落 UTF-8。
        private fun decodeBody(rawBytes: ByteArray, contentType: String?): String {
            // gzip 魔数兜底：个别站无视协商仍回 gzip 且 OkHttp 未透明
            // 解压时，手动解开再按字符集解码，不回乱码冒充空页。
            val bytes = if (rawBytes.size > 2 &&
                rawBytes[0] == 0x1f.toByte() && rawBytes[1] == 0x8b.toByte()
            ) {
                try {
                    java.util.zip.GZIPInputStream(
                        java.io.ByteArrayInputStream(rawBytes),
                    ).use { it.readBytes() }
                } catch (_: Throwable) {
                    rawBytes
                }
            } else {
                rawBytes
            }
            var charset = Charsets.UTF_8
            var name = charsetOf(contentType)
            if (name == null) {
                val head = String(
                    bytes.take(2048).toByteArray(),
                    Charsets.ISO_8859_1,
                ).lowercase()
                val meta = Regex("charset\\s*=\\s*[\"']?([a-z0-9_\\-]+)")
                    .find(head)?.groupValues?.get(1)
                name = meta
            }
            if (name != null) {
                val candidate = try {
                    charsetForName(name)
                } catch (_: Throwable) {
                    null
                }
                if (candidate != null) charset = candidate
            }
            return String(bytes, charset)
        }

        private fun charsetOf(contentType: String?): String? {
            if (contentType.isNullOrBlank()) return null
            return Regex("charset\\s*=\\s*[\"']?([a-z0-9_\\-]+)", RegexOption.IGNORE_CASE)
                .find(contentType)?.groupValues?.get(1)
        }

        private fun charsetForName(name: String): java.nio.charset.Charset? {
            val clean = name.trim().lowercase()
            if (clean.isEmpty() || clean == "utf-8" || clean == "utf8") return Charsets.UTF_8
            if (clean == "gbk" || clean == "gb2312" || clean == "gb18030" || clean == "gb_2312-80") {
                return try {
                    java.nio.charset.Charset.forName("GBK")
                } catch (_: Throwable) {
                    null
                }
            }
            return try {
                java.nio.charset.Charset.forName(clean)
            } catch (_: Throwable) {
                null
            }
        }

        /** Cloudflare 托管挑战的响应特征（2026-12-06 用户实报 Jable
         *  「有分类、视频列表暂无内容」的根因）：拿到这种页子再去跑
         *  find_rule 必然是零条，外观就是空列表。 */
        private fun looksLikeCfChallenge(body: String, status: Int): Boolean {
            if (body.isEmpty()) return false
            val head = body.take(4000)
            return head.contains("Just a moment", ignoreCase = true) ||
                head.contains("cf-chl", ignoreCase = true) ||
                head.contains("__cf_chl", ignoreCase = true) ||
                head.contains("challenge-platform", ignoreCase = true) ||
                head.contains("Attention Required", ignoreCase = true) ||
                ((status == 403 || status == 429 || status == 503) &&
                    head.contains("cloudflare", ignoreCase = true))
        }

        /** 原生取页：正文 + 状态码，连不上回 null。 */
        private fun fetchDirect(url: String): Pair<String, Int>? {
            return try {
                val request = Request.Builder().url(url)
                    .header("User-Agent", USER_AGENT)
                    .build()
                httpClient.newCall(request).execute().use { response ->
                    // 与 requestJson 同口径设体积上限：原来用
                    // body.string() 整页无上限读入，插件 init 里
                    // fetch 一个大页面就能把内存顶爆（鸿蒙容器
                    // 内存更紧，被系统杀掉外观就是闪退）。改读
                    // bytes、上限 8MB、按 UTF-8 解码；超限按失败
                    // 回 null（JS 侧 fetch failed），不截半页
                    // 假装成功。
                    val bytes = response.body?.bytes() ?: return null
                    if (bytes.size > 8 * 1024 * 1024) return null
                    decodeBody(bytes, response.header("Content-Type")) to response.code
                }
            } catch (error: Throwable) {
                null
            }
        }

        @JvmStatic
        fun fetch(url: String): String? {
            val result = fetchOnce(url)
            // 第三方取页中转兜底（2026-12-07 用户实报「鉴黄师还是播不了，
            // 官方 APP 却能播」）：r.jina.ai 这类中转对匿名请求已回
            // 401/空体，规则里把地址写死在中转上的老规则整条失效——
            // 首页、详情全空，一播就「加载失败」。中转结果不成样子时
            // 直连真实目标再取一次，规则一个字节都不用改。
            val upstream = unwrapUpstreamProxy(url)
            if (upstream != null && looksLikeUpstreamBroken(result)) {
                val retry = fetchOnce(upstream)
                if (!retry.isNullOrEmpty() && retry.length >= 800 &&
                    !looksLikeCfChallenge(retry, 200)
                ) {
                    return retry
                }
                return if (!retry.isNullOrEmpty()) retry else result
            }
            return result
        }

        private fun fetchOnce(url: String): String? {
            val host = hostOf(url)
            val knownDisguise = host.isNotEmpty() && disguiseHosts.contains(host)
            var direct: Pair<String, Int>? = null
            var directBlocked = false
            if (!knownDisguise) {
                direct = fetchDirect(url)
                directBlocked = direct != null && looksLikeCfChallenge(direct.first, direct.second)
                if (direct != null && direct.second in 200..299 && !directBlocked) {
                    return direct.first
                }
            }
            // 非成功态或吃到挑战页：换 Python 那条（curl_cffi 伪装浏览器
            // TLS 指纹）再要一次。伪装后还是挑战页就回带标记的原文，让 JS
            // 侧如实报「被盾挡住」，不再静静返回空串冒充「暂无内容」。
            val viaPython = PyBridge.cfFetchSync(url, "{}", "GET", "")
            if (!viaPython.isNullOrEmpty()) {
                val parsed = try {
                    JSONObject(viaPython)
                } catch (error: Throwable) {
                    null
                }
                if (parsed != null && parsed.optBoolean("ok", false)) {
                    val body = parsed.optString("body", "")
                    val status = parsed.optInt("status", 0)
                    val blocked = parsed.optBoolean("blocked", false)
                    if (body.isNotEmpty() && status in 200..299 && !blocked) {
                        if (host.isNotEmpty()) disguiseHosts.add(host)
                        return body
                    }
                    if (blocked) return CF_BLOCKED_MARKER + body
                }
            }
            if (directBlocked) return CF_BLOCKED_MARKER + (direct?.first ?: "")
            return if (direct != null && direct.second in 200..299) direct.first else null
        }

        /// 一次直连取页：正文 + 状态码，连不上回 null。
        /// [requestJson] 的直连段，与 [fetchDirect] 同口径（8MB 上限、
        /// 按响应声明的字符集解码），区别是带规则给的请求头、可 POST。
        private fun requestDirect(
            url: String,
            method: String,
            headers: Map<String, String>,
            bodyText: String,
        ): Pair<String, Int>? {
            return try {
                val builder = Request.Builder().url(url)
                    .header("User-Agent", USER_AGENT)
                    .header("Accept", "*/*")
                for ((key, value) in headers) {
                    // 剥压缩/连接类头：规则自带 Accept-Encoding: gzip, br
                    // 时 OkHttp 关透明解压，body.bytes() 回压缩字节解成
                    // 乱码，JS 解析恒空（2026-12-09 猫源 Jable 分类残缺
                    // 根因）。剥掉后 OkHttp 自己协商 gzip 并透明解压。
                    val lk = key.lowercase()
                    if (lk == "accept-encoding" || lk == "connection" ||
                        lk == "host" || lk == "content-length"
                    ) {
                        continue
                    }
                    builder.header(key, value)
                }
                val request = if (method == "GET" || method == "HEAD") {
                    builder.method(method, null).build()
                } else {
                    // 2027-01 用户实报「海阔规则站暂无内容」的第二个根因：
                    // 老实现无条件把请求体裁剪成 form-urlencoded，OkHttp 的
                    // BridgeInterceptor 又会拿 Content-Type 覆盖规则自带的
                    // 那个头 —— POST JSON 的规则（如 caoliu 系
                    // `fetch(API,{method:'POST',headers:{'Content-Type':
                    // 'application/json'},body:JSON.stringify(...)})`）到服务端
                    // 就成了 form 体，服务端直接回错误 JSON，客户端解出零条。
                    // 现在：规则给了 Content-Type 就照它发文，没给才按表单。
                    val declared = headers.entries
                        .firstOrNull { it.key.equals("Content-Type", ignoreCase = true) }
                        ?.value?.trim().orEmpty()
                    val mediaType = (if (declared.isEmpty()) "application/x-www-form-urlencoded" else declared)
                        .toMediaTypeOrNull()
                    builder.method(method, bodyText.toRequestBody(mediaType)).build()
                }
                httpClient.newCall(request).execute().use { response ->
                    val bytes = response.body?.bytes() ?: return null
                    if (bytes.size > 8 * 1024 * 1024) return null
                    decodeBody(bytes, response.header("Content-Type")) to response.code
                }
            } catch (error: Throwable) {
                null
            }
        }

        /// 已确认只能靠伪装指纹才通的站点（host）。命中后直接走 Python
        /// 通道，不再先白跑一次注定被盾的直连——被盾的站每个请求都多
        /// 一次往返，首页几十条就是几十次，慢到用户以为卡死。
        private val disguiseHosts =
            java.util.Collections.synchronizedSet(HashSet<String>())

        private fun hostOf(url: String): String =
            try {
                java.net.URI(url).host?.lowercase().orEmpty()
            } catch (error: Throwable) {
                ""
            }

        /// 常见第三方取页中转前缀：返回被中转的真实地址，不是中转回 null。
        /// 与运行页 `_unwrapUpstreamProxy` 同口径（r.jina.ai 与 ?url= 型）。
        private fun unwrapUpstreamProxy(url: String): String? {
            for (prefix in listOf("https://r.jina.ai/", "http://r.jina.ai/")) {
                if (!url.startsWith(prefix)) continue
                val rest = url.substring(prefix.length)
                return when {
                    rest.startsWith("http://") || rest.startsWith("https://") -> rest
                    rest.isEmpty() -> null
                    else -> "https://$rest"
                }
            }
            return try {
                val parsed = java.net.URI(url)
                val query = parsed.rawQuery?.split('&')?.associate {
                    val idx = it.indexOf('=')
                    if (idx <= 0) "" to "" else it.substring(0, idx) to
                        java.net.URLDecoder.decode(it.substring(idx + 1), "UTF-8")
                } ?: emptyMap()
                val inner = query["url"] ?: query["quest"] ?: query["target"]
                if (inner != null &&
                    (inner.startsWith("http://") || inner.startsWith("https://"))
                ) {
                    inner
                } else {
                    null
                }
            } catch (error: Throwable) {
                null
            }
        }

        /** 中转结果是不是「坏了」：空体、太短（正常网页不会只有几百字节），
         *  或中转自身回的错误文案。坏了才改直连，中转正常时一个字节不动。 */
        private fun looksLikeUpstreamBroken(body: String?): Boolean {
            if (body.isNullOrEmpty()) return true
            if (body.length < 800) return true
            val head = body.take(600)
            return head.contains("AuthenticationRequiredError") ||
                head.contains("bad IP reputation") ||
                head.contains("Unable to fetch") ||
                head.contains("Unauthorized")
        }

        @JvmStatic
        fun requestJson(arg: String): String {
            return try {
                val json = JSONObject(arg)
                val url = json.optString("url")
                if (url.isEmpty()) return ""
                val method = json.optString("method", "GET").ifEmpty { "GET" }.uppercase()
                val headersObject = json.optJSONObject("headers")
                val headerMap = LinkedHashMap<String, String>()
                if (headersObject != null) {
                    for (key in headersObject.keys()) {
                        headerMap[key] = headersObject.optString(key)
                    }
                }
                val bodyText = json.optString("body", "")
                val host = hostOf(url)
                val knownDisguise = host.isNotEmpty() && disguiseHosts.contains(host)

                var direct: Pair<String, Int>? = null
                var blocked = false
                if (!knownDisguise) {
                    direct = requestDirect(url, method, headerMap, bodyText)
                    blocked = direct != null && looksLikeCfChallenge(direct.first, direct.second)
                    if (direct != null && direct.second in 200..299 && !blocked &&
                        direct.first.isNotBlank()
                    ) {
                        return direct.first
                    }
                }

                // 2027-02 用户实报「鉴黄师/皇帝影院详情能出、一播就加载失败」
                // 的根因：规则里的带头发请求（fetch(url,{headers})、get、
                // post）原来只有 OkHttp 直连一条路 —— 站点在 Cloudflare
                // 后面时一律被挡回挑战页，规则拿这页去正则必然解析失败，
                // 而播放入口只会 toast://解析失败，用户看到的就是一句
                // 「加载失败」。fetch(url) 无头那条早就有 curl_cffi 伪装
                // 指纹兜底，这里把同一条晋升链补到带头发请求上。
                val viaPython = cfFetch(url, method, headerMap, bodyText)
                if (viaPython != null) {
                    val body = viaPython.optString("body", "")
                    val status = viaPython.optInt("status", 0)
                    val stillBlocked = viaPython.optBoolean("blocked", false)
                    if (body.isNotEmpty() && status in 200..299 && !stillBlocked) {
                        if (host.isNotEmpty()) disguiseHosts.add(host)
                        return body
                    }
                    if (stillBlocked) {
                        return CF_BLOCKED_MARKER + body
                    }
                }
                if (knownDisguise && host.isNotEmpty()) disguiseHosts.remove(host)
                // 中转兜底（同 fetch）：带规则头的请求写死在中转上时，
                // 中转失效就直连真实目标再取一次。
                val upstream = unwrapUpstreamProxy(url)
                if (upstream != null && looksLikeUpstreamBroken(direct?.first ?: "")) {
                    val retry = requestDirect(upstream, method, headerMap, bodyText)
                    if (retry != null && retry.second in 200..299 &&
                        retry.first.length >= 800
                    ) {
                        return retry.first
                    }
                    val retryPy = cfFetch(upstream, method, headerMap, bodyText)
                    if (retryPy != null) {
                        val retryBody = retryPy.optString("body", "")
                        if (retryBody.length >= 800 &&
                            retryPy.optInt("status", 0) in 200..299
                        ) {
                            return retryBody
                        }
                    }
                }
                direct?.first ?: ""
            } catch (error: Throwable) {
                ""
            }
        }

        /// Python 伪装指纹通道（curl_cffi）：带规则请求头重取一次。
        /// 通道不可用、没装、或者请求本身失败时回 null。
        private fun cfFetch(
            url: String,
            method: String,
            headers: Map<String, String>,
            bodyText: String,
        ): JSONObject? {
            return try {
                val headersJson = JSONObject()
                for ((key, value) in headers) headersJson.put(key, value)
                val raw = PyBridge.cfFetchSync(url, headersJson.toString(), method, bodyText)
                if (raw.isNullOrEmpty()) null else JSONObject(raw)
            } catch (error: Throwable) {
                null
            }
        }

        /// 链尾的「取什么」词表：海阔/CatVod 规则里 `&&` 链最后一段
        /// 是属性名或 Text/Html/OuterHtml 时按取值用，否则整条都是
        /// 选择器链。
        private val ATTR_TAILS = setOf(
            "text", "html", "outerhtml", "outer", "innerhtml", "inner",
            "href", "src", "data-src", "data-original", "data-original-src",
            "data-echo", "data-lazy", "data-lazysrc", "data-url", "data-href",
            "data-id", "data-vid", "data-name", "data-title", "data-pic",
            "title", "alt", "onclick", "onlick", "style", "id", "class",
            "key", "value", "poster", "content", "datetime", "url", "pic",
            "name", "actor", "area", "year", "lang", "type", "dir", "num",
            "sort", "remarks", "score", "vod_id", "author", "date", "width",
            "height", "srcset", "data-srcset"
        )

        /// 常见 HTML 标签：链尾裸词命中这里就当选择器（`div.list&&li`），
        /// 不命中就当属性名（`div.list&&data-src`）。
        private val KNOWN_TAGS = setOf(
            "html", "head", "body", "div", "span", "a", "img", "ul", "ol",
            "li", "dl", "dt", "dd", "p", "h1", "h2", "h3", "h4", "h5", "h6",
            "table", "tr", "td", "th", "tbody", "thead", "tfoot", "em",
            "strong", "b", "i", "u", "s", "small", "big", "section",
            "article", "header", "footer", "nav", "main", "aside", "video",
            "audio", "source", "iframe", "script", "style", "form", "input",
            "button", "select", "option", "textarea", "label", "br", "hr",
            "figure", "figcaption", "picture", "time", "font", "center",
            "pre", "code", "svg", "canvas", "amp-img", "ins", "sup", "sub"
        )

        /// 这一段是不是「取值词」（属性名 / Text 之类），而不是选择器。
        private fun isAttrTail(part: String): Boolean {
            val p = part.trim()
            if (p.isEmpty()) return false
            // 带任何 CSS 记号的一律是选择器（.class / #id / [attr] /
            // :eq(0) / > 子选择 / 通配 / 逗号组 / 后接伪类）。
            for (ch in p) {
                if (!(ch.isLetterOrDigit() || ch == '-' || ch == '_' || ch == ':')) {
                    return false
                }
            }
            // `xxx:` 这种尾巴当伪类看，不当属性。
            if (p.endsWith(":")) return false
            val lower = p.lowercase()
            if (lower in ATTR_TAILS) return true
            if (lower.contains(':')) return false
            return lower !in KNOWN_TAGS
        }

        /// 拆 `a&&b&&c[&&attr]`：返回（选择器链分段, 取值词）。
        ///
        /// 2027-01 用户实报「海阔规则站全灭、暂无内容」的根因就在这：
        /// 老实现把最后一段**无条件**当属性，于是
        /// `body&&div.vod-list&&li&&a` 变成 css=`body&&div.vod-list&&li`
        /// 的非法选择器 —— Jsoup 直接抛错、被 catch 吞成 "" / []，
        /// 客户端拿到的是「解析成功但零条」。现在按链尾词性判断，
        /// 中间各段一律是逐级下钻的选择器。
        private fun splitChain(rule: String): Pair<List<String>, String> {
            val parts = rule.split("&&")
                .map { it.trim() }
                .filter { it.isNotEmpty() }
            if (parts.isEmpty()) return emptyList<String>() to "Text"
            if (parts.size == 1) return listOf(parts[0]) to "Text"
            val last = parts.last()
            return if (isAttrTail(last)) {
                parts.dropLast(1) to last
            } else {
                parts to "Text"
            }
        }

        /// 段尾 `=n` 取第 n 个（海阔规则里 `ul&&li=0&&a` 这种写法）。
        private val INDEX_TAIL = Regex("^(.*?)=(\\d+)$")

        /// 逐级下钻：每一段选择器都在上一段命中的元素下面再选。
        private fun selectChain(doc: Element, selectors: List<String>): List<Element> {
            var current: List<Element> = listOf(doc)
            for (selector in selectors) {
                var base = selector
                var index = -1
                val matched = INDEX_TAIL.matchEntire(selector)
                if (matched != null) {
                    base = matched.groupValues[1]
                    index = matched.groupValues[2].toIntOrNull() ?: -1
                }
                val next = ArrayList<Element>()
                for (element in current) {
                    val hits: List<Element> = try {
                        if (base.isEmpty()) listOf(element) else element.select(base)
                    } catch (_: Throwable) {
                        // 单段写坏不影响其它元素，整链空了自然回空。
                        emptyList()
                    }
                    if (index >= 0) {
                        if (index < hits.size) next.add(hits[index])
                    } else {
                        next.addAll(hits)
                    }
                }
                if (next.isEmpty()) return emptyList()
                current = next
            }
            return current
        }

        private fun firstMatch(html: String, rule: String): Pair<Element, String>? {
            val (selectors, attr) = splitChain(rule)
            val doc = Jsoup.parse(html)
            val first = selectChain(doc, selectors).firstOrNull() ?: return null
            return first to attr
        }

        private fun extract(element: Element, attr: String): String {
            return when (attr.lowercase()) {
                "", "text" -> element.text()
                "html", "outerhtml", "outer" -> element.outerHtml()
                "innerhtml", "inner" -> element.html()
                else -> element.attr(attr)
            }
        }

        private fun parseHtmlArgs(arg: String): Triple<String, String, String> {
            val json = JSONObject(arg)
            val html = json.optString("html")
            val selector = json.optString("selector")
            val attr = json.optString("attr")
            return Triple(html, selector, attr)
        }

        @JvmStatic
        fun pdfaJson(arg: String): String {
            return try {
                val (html, selector, _) = parseHtmlArgs(arg)
                val (selectors, _) = splitChain(selector)
                val doc = Jsoup.parse(html)
                val elements = selectChain(doc, selectors)
                val array = JSONArray()
                for (element in elements) array.put(element.outerHtml())
                array.toString()
            } catch (error: Throwable) {
                "[]"
            }
        }

        @JvmStatic
        fun pdfhJson(arg: String): String {
            return try {
                val (html, selector, _) = parseHtmlArgs(arg)
                val (element, attr) = firstMatch(html, selector) ?: return ""
                extract(element, attr)
            } catch (error: Throwable) {
                ""
            }
        }

        @JvmStatic
        fun pdJson(arg: String): String {
            return try {
                val (html, selector, attrArg) = parseHtmlArgs(arg)
                if (attrArg.isNotEmpty()) {
                    // 属性单独给了：整条 selector 都是选择器链。
                    val (selectors, _) = splitChain(selector)
                    val doc = Jsoup.parse(html)
                    val first = selectChain(doc, selectors).firstOrNull() ?: return ""
                    extract(first, attrArg)
                } else {
                    val (element, attr) = firstMatch(html, selector) ?: return ""
                    extract(element, attr)
                }
            } catch (error: Throwable) {
                ""
            }
        }
    }

    fun register(messenger: io.flutter.plugin.common.BinaryMessenger): MethodChannel {
        val channel = MethodChannel(messenger, "juhe/quickjs")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "eval" -> {
                    val script = call.argument<String>("script")
                    if (script == null) {
                        result.error("invalid_argument", "缺少 JS 脚本", null)
                    } else {
                        val timeout = call.argument<Int>("timeoutMs") ?: 10000
                        executor.execute {
                            try {
                                if (!ensureNativeLoaded()) {
                                    mainHandler.post {
                                        result.error("quickjs_unavailable", "JS 引擎不可用", null)
                                    }
                                } else {
                                    val value = nativeEval(script, timeout)
                                    mainHandler.post { result.success(value) }
                                }
                            } catch (error: Throwable) {
                                if (error is UnsatisfiedLinkError) nativeBroken = true
                                val message = error.message ?: error.toString()
                                mainHandler.post { result.error("quickjs_error", message, null) }
                            }
                        }
                    }
                }
                "status" -> result.success(
                    if (ensureNativeLoaded() && !nativeBroken) {
                        "{\"available\":true,\"engine\":\"QuickJS 2024-01-13\"}"
                    } else {
                        "{\"available\":false,\"engine\":\"\"}"
                    }
                )
                else -> result.notImplemented()
            }
        }
        return channel
    }

    fun shutdown() {
        executor.shutdownNow()
    }

    private external fun nativeEval(script: String, timeoutMs: Int): String
}
