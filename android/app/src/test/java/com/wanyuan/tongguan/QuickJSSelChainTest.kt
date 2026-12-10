package com.wanyuan.tongguan

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/// 2027-01「海阔规则站暂无内容」根因回归：老实现把 `a&&b&&c` 的最后
/// 一段无条件当属性名，`body&&div.list&&li&&a` 就变成非法 CSS，
/// Jsoup 抛错被吞、客户端拿到「解析成功但 0 条」。这里把新链式
/// 下钻的几种真实写法钉住。
class QuickJSSelChainTest {

    private val html = """
        <html><body>
          <div class="list">
            <li><a href="/v/1" data-src="/p/1.jpg">第一集</a></li>
            <li><a href="/v/2" data-src="/p/2.jpg">第二集</a></li>
          </div>
          <ul class="tags"><li class="on"><a href="/t/1">动作</a></li></ul>
        </body></html>
    """.trimIndent()

    private fun pdfh(selector: String): String =
        QuickJSBridge.pdfhJson(
            JSONObject().put("html", html).put("selector", selector).toString(),
        )

    private fun pdfa(selector: String): String =
        QuickJSBridge.pdfaJson(
            JSONObject().put("html", html).put("selector", selector).toString(),
        )

    private fun pd(selector: String, attr: String): String =
        QuickJSBridge.pdJson(
            JSONObject().put("html", html).put("selector", selector).put("attr", attr).toString(),
        )

    @Test
    fun `纯选择器链不再被当成属性`() {
        // 链尾 `a` 是标签，不是属性：老实现会去 select("body&&div.list&&li")
        assertEquals("第一集", pdfh("body&&div.list&&li&&a"))
    }

    @Test
    fun `链尾属性名照旧按取值`() {
        assertEquals("/v/2", pd("body&&div.list&&li:eq(1)&&a", "href"))
        assertEquals("/p/1.jpg", pdfh("body&&div.list&&li&&a&&data-src"))
    }

    @Test
    fun `链尾裸属性词也认`() {
        assertEquals("/v/1", pdfh("body&&div.list&&li&&a&&href"))
    }

    @Test
    fun `列表按链下钻取出全部卡`() {
        val array = org.json.JSONArray(pdfa("body&&div.list&&li"))
        assertEquals(2, array.length())
        assertTrue(array.getString(0).contains("/v/1"))
        // 只在该容器内取，不会把外面 ul.tags 里的 li 也算进来
        assertEquals(2, org.json.JSONArray(pdfa("body&&div.list&&a")).length())
    }

    @Test
    fun `段尾等号取第 n 个`() {
        assertEquals("第二集", pdfh("body&&div.list&&li=1&&a"))
    }

    @Test
    fun `标签词不当属性-取文本`() {
        assertEquals("动作", pdfh("body&&ul.tags&&li&&a"))
    }
}
