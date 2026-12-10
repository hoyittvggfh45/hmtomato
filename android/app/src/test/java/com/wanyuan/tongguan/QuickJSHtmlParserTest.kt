package com.wanyuan.tongguan

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/// _pdfh 系（HtmlParser 语义，06-解析器规范 §9）回归：段内空格子级、
/// 每段自动补 `:eq(0)`（列表求值的最后一段除外）、`:eq(-k)` 倒数、
/// `--` 排除、取值词 Text/Html/属性、`_pd` 的显式 base 补全、
/// `_pdfl` 的「标题$链接」。与 QuickJSSelChainTest（pdfh 系）分开，
/// 两套语法不要互相套。
class QuickJSHtmlParserTest {

    private val html = """
        <html><body>
          <div class="list">
            <li><a href="/v/1" data-src="/p/1.jpg">第一集</a></li>
            <li><a href="/v/2" data-src="/p/2.jpg">第二集</a></li>
          </div>
          <div class="list"><li><a href="/v/3">第三集</a></li></div>
          <div class="box"><p>keep</p><span class="ad">AD</span></div>
          <ul class="tags"><li class="on"><a href="/t/1">动作</a></li></ul>
        </body></html>
    """.trimIndent()

    private fun pdfh(selector: String): String =
        QuickJSBridge.underscorePdfhJson(
            JSONObject().put("html", html).put("selector", selector).toString(),
        )

    private fun pd(selector: String, base: String): String =
        QuickJSBridge.underscorePdJson(
            JSONObject().put("html", html).put("selector", selector)
                .put("base", base).toString(),
        )

    private fun pdfa(selector: String): JSONArray =
        JSONArray(
            QuickJSBridge.underscorePdfaJson(
                JSONObject().put("html", html).put("selector", selector).toString(),
            ),
        )

    private fun pdfl(selector: String, titleRule: String, urlRule: String, base: String): JSONArray =
        JSONArray(
            QuickJSBridge.underscorePdflJson(
                JSONObject().put("html", html).put("selector", selector)
                    .put("titleRule", titleRule).put("urlRule", urlRule)
                    .put("base", base).toString(),
            ),
        )

    @Test
    fun `非末段自动补 eq0 只取第一个容器`() {
        assertEquals("第一集", pdfh("div.list&&li&&a"))
    }

    @Test
    fun `段内空格是子级`() {
        assertEquals("第一集", pdfh("div.list li a"))
    }

    @Test
    fun `eq 正索引与倒数索引`() {
        assertEquals("第二集", pdfh("div.list&&li:eq(1)&&a"))
        assertEquals("第二集", pdfh("div.list&&li:eq(-1)&&a"))
    }

    @Test
    fun `取值词 Text 与裸属性名`() {
        assertEquals("第一集", pdfh("div.list&&li&&a&&Text"))
        assertEquals("/v/1", pdfh("div.list&&li&&a&&href"))
        assertEquals("/p/1.jpg", pdfh("div.list&&li&&a&&data-src"))
    }

    @Test
    fun `排除选择器在克隆上摘除`() {
        assertEquals("keep", pdfh("div.box--span.ad&&Text"))
    }

    @Test
    fun `pd 无 base 不补全 有 base 才补全`() {
        assertEquals("/v/1", pdfh("div.list&&li&&a&&href"))
        assertEquals(
            "https://example.com/v/1",
            pd("div.list&&li&&a&&href", "https://example.com/dir/page.html"),
        )
    }

    @Test
    fun `pd 特殊协议不补全`() {
        val magnetHtml = "<html><body><a href=\"magnet:?xt=urn:btih:abc\">下</a></body></html>"
        val out = QuickJSBridge.underscorePdJson(
            JSONObject().put("html", magnetHtml).put("selector", "a&&href")
                .put("base", "https://example.com/").toString(),
        )
        assertEquals("magnet:?xt=urn:btih:abc", out)
    }

    @Test
    fun `列表末段不补 eq0 取全部卡`() {
        val array = pdfa("div.list&&li")
        assertEquals(2, array.length())
        assertTrue(array.getString(0).contains("/v/1"))
        assertTrue(array.getString(1).contains("/v/2"))
    }

    @Test
    fun `列表段内空格只看段末词 不补中间段的 eq0`() {
        // 06 §9：不含 && 时只看最后一个词；"div.list li" 列表求值时
        // 末词 li 原样、div.list 也不补 :eq(0)，两容器 3 条全取。
        // 与 `div.list&&li`（&& 分段、div.list 补 :eq(0)、只取
        // 首容器 2 条）是两回事，不要混同。
        assertEquals(3, pdfa("div.list li").length())
    }

    @Test
    fun `列表中段 eq 只取对应卡`() {
        assertEquals(1, pdfa("div.list&&li:eq(1)").length())
        assertTrue(pdfa("div.list&&li:eq(1)").getString(0).contains("/v/2"))
    }

    @Test
    fun `命中 0 个回空数组`() {
        assertEquals(0, pdfa("div.nope&&li").length())
        assertEquals("", pdfh("div.nope&&li&&a"))
    }

    @Test
    fun `pdfl 每项输出标题美元链接`() {
        val array = pdfl(
            "div.list&&li", "a&&Text", "a&&href", "https://example.com/",
        )
        assertEquals(2, array.length())
        assertEquals("第一集\$https://example.com/v/1", array.getString(0))
        assertEquals("第二集\$https://example.com/v/2", array.getString(1))
    }
}
