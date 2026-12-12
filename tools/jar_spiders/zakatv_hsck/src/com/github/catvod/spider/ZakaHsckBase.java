package com.github.catvod.spider;

import android.content.Context;
import com.github.catvod.crawler.Spider;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.json.JSONArray;
import org.json.JSONObject;

/**
 * 黄色仓库动态域名版（2026-12-12 重写，与已修 py 版 hsckzy 同口径）。
 * 站点多域名轮换：init 请求入口 https://Hscangku.com 不跟随跳转、
 * 读 301 Location 拿当前真域名作基址；取数双路皆空自动重解析重试；
 * 基址缓存 30 分钟过期重解析。分类照现站 13 类（剔广告 25）。
 * 数据走 MacCMS provide 接口 JSON 优先、XML 兜底。
 */
abstract class ZakaHsckBase extends Spider {

    static final String ENTRY = "https://Hscangku.com";
    static final String UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36";
    static final String[][] FALLBACK_CATS = {
        {"1", "日韩AV"}, {"2", "国产系列"}, {"3", "欧美"}, {"4", "成人动漫"},
        {"7", "日本有码"}, {"8", "无码中文字幕"}, {"9", "有码中文字幕"},
        {"10", "日本无码"}, {"15", "国产视频"}, {"21", "欧美高清"},
        {"22", "动漫剧情"}, {"26", "骑兵破解"}, {"27", "PA"}
    };
    static final String[] DROP_WORDS = {"游戏", "棋牌", "博彩", "彩票", "赌", "广告"};

    private static String baseCache = "";
    private static long baseAt = 0L;

    /** 子类是否走 ZakaGate 门禁（69ck 原有、Hsck 原无，保持原样）。 */
    boolean useGate() { return false; }

    /** 子类品牌头（69ck 详情简介带品牌，Hsck 不带）。 */
    String brandHead() { return ""; }

    @Override
    public void init(Context context, String extend) throws Exception {
        if (useGate()) ZakaGate.attach(context, extend);
        base(false);
    }

    @Override
    public void destroy() {}

    // ---------- 动态域名解析 ----------

    static synchronized String base(boolean force) {
        long now = System.currentTimeMillis();
        if (!force && baseCache.length() > 0 && now - baseAt < 1800_000L) return baseCache;
        for (int i = 0; i < 3; i++) {
            try {
                String loc = ZakaHttp.loc(ENTRY,
                        ZakaHttp.hdr("User-Agent", UA), "", 15000);
                String origin = originOf(loc);
                if (origin.length() > 0) {
                    baseCache = origin;
                    baseAt = System.currentTimeMillis();
                    return baseCache;
                }
            } catch (Throwable ignored) {}
            try { Thread.sleep(500); } catch (Throwable ignored) {}
        }
        return baseCache;
    }

    static String originOf(String url) {
        if (url == null) return "";
        String u = url.trim();
        if (u.startsWith("//")) u = "https:" + u;
        if (u.startsWith("/")) u = ENTRY + u;
        int p = u.indexOf("://");
        if (p < 0) return "";
        String scheme = u.substring(0, p).toLowerCase();
        if (!scheme.equals("http") && !scheme.equals("https")) return "";
        String rest = u.substring(p + 3);
        int slash = rest.indexOf('/');
        String host = slash >= 0 ? rest.substring(0, slash) : rest;
        if (host.length() == 0 || host.indexOf('.') < 0) return "";
        return scheme + "://" + host;
    }

    // ---------- 取数（JSON 优先、XML 兜底、失败重解析） ----------

    static class Page {
        List<JSONObject> records = new ArrayList<JSONObject>();
        List<String[]> cats = new ArrayList<String[]>();
        int page = 1, pagecount = 0, total = 0;
        boolean empty() { return records.isEmpty() && cats.isEmpty(); }
    }

    Page fetch(String query, boolean detail) {
        String b = base(false);
        Page p = b.length() > 0 ? fetchOnce(b, query, detail) : null;
        if (p == null) {
            b = base(true);
            p = b.length() > 0 ? fetchOnce(b, query, detail) : null;
        }
        return p != null ? p : new Page();
    }

    private Page fetchOnce(String b, String query, boolean detail) {
        try {
            String text = ZakaHttp.get(b + "/api.php/provide/vod/at/json?" + query,
                    ZakaHttp.hdr("User-Agent", UA,
                            "Accept", "application/json,text/xml,text/html,*/*",
                            "Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8"),
                    b + "/", 20000);
            Page p = parseJson(text);
            if (p != null && (!p.empty() || detail)) return p;
        } catch (Throwable ignored) {}
        try {
            String text = ZakaHttp.get(b + "/api.php/provide/vod/at/xml?" + query,
                    ZakaHttp.hdr("User-Agent", UA,
                            "Accept", "application/json,text/xml,text/html,*/*",
                            "Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8"),
                    b + "/", 20000);
            Page p = parseXml(text);
            if (p != null && !p.empty()) return p;
        } catch (Throwable ignored) {}
        return null;
    }

    static Page parseJson(String text) {
        if (text == null || text.trim().length() == 0) return null;
        try {
            JSONObject data = new JSONObject(text.trim());
            if (!data.has("list")) return null;
            Page p = new Page();
            JSONArray list = data.optJSONArray("list");
            if (list != null) {
                for (int i = 0; i < list.length(); i++) {
                    JSONObject item = list.optJSONObject(i);
                    if (item != null) p.records.add(normJson(item));
                }
            }
            JSONArray cls = data.optJSONArray("class");
            if (cls != null) {
                for (int i = 0; i < cls.length(); i++) {
                    JSONObject item = cls.optJSONObject(i);
                    if (item == null) continue;
                    String tid = s(item, "type_id"), name = s(item, "type_name");
                    if (tid.length() > 0 && name.length() > 0) p.cats.add(new String[]{tid, name});
                }
            }
            p.page = Math.max(1, data.optInt("page", 1));
            p.pagecount = data.optInt("pagecount", 0);
            p.total = data.optInt("total", 0);
            return p;
        } catch (Throwable e) {
            return null;
        }
    }

    private static JSONObject normJson(JSONObject item) throws Exception {
        JSONObject r = new JSONObject();
        r.put("vod_id", s(item, "vod_id"));
        r.put("vod_name", s(item, "vod_name"));
        r.put("vod_pic", s(item, "vod_pic"));
        r.put("vod_remarks", s(item, "vod_remarks"));
        r.put("type_name", s(item, "type_name"));
        r.put("vod_actor", s(item, "vod_actor"));
        r.put("vod_director", s(item, "vod_director"));
        r.put("vod_year", s(item, "vod_year"));
        r.put("vod_area", s(item, "vod_area"));
        String content = s(item, "vod_content");
        if (content.length() == 0) content = s(item, "vod_blurb");
        r.put("vod_content", content);
        r.put("vod_class", s(item, "vod_class"));
        r.put("vod_play_from", s(item, "vod_play_from"));
        r.put("vod_play_url", s(item, "vod_play_url"));
        return r;
    }

    static Page parseXml(String text) {
        if (text == null || text.indexOf("<rss") < 0) return null;
        Page p = new Page();
        Matcher cm = Pattern.compile("<ty id=\"(\\d+)\"[^>]*>([^<]*)</ty>").matcher(text);
        while (cm.find()) {
            String name = cm.group(2).trim();
            if (name.length() > 0) p.cats.add(new String[]{cm.group(1), name});
        }
        Matcher lm = Pattern.compile("<list page=\"(\\d+)\" pagecount=\"(\\d+)\"[^>]*recordcount=\"(\\d+)\"").matcher(text);
        if (lm.find()) {
            p.page = Math.max(1, atoi(lm.group(1), 1));
            p.pagecount = atoi(lm.group(2), 0);
            p.total = atoi(lm.group(3), 0);
        }
        Matcher vm = Pattern.compile("<video>(.*?)</video>", Pattern.DOTALL).matcher(text);
        while (vm.find()) {
            String node = vm.group(1);
            try {
                JSONObject r = new JSONObject();
                r.put("vod_id", tag(node, "id"));
                r.put("vod_name", tag(node, "name"));
                r.put("vod_pic", tag(node, "pic"));
                String note = tag(node, "note");
                if (note.length() == 0) note = tag(node, "state");
                r.put("vod_remarks", note);
                r.put("type_name", tag(node, "type"));
                r.put("vod_actor", tag(node, "actor"));
                r.put("vod_director", tag(node, "director"));
                r.put("vod_year", tag(node, "year"));
                r.put("vod_area", tag(node, "area"));
                r.put("vod_content", tag(node, "des"));
                r.put("vod_class", tag(node, "type"));
                StringBuilder from = new StringBuilder(), url = new StringBuilder();
                Matcher dm = Pattern.compile("<dd flag=\"([^\"]*)\"[^>]*>(.*?)</dd>", Pattern.DOTALL).matcher(node);
                while (dm.find()) {
                    if (from.length() > 0) { from.append("$$$"); url.append("$$$"); }
                    from.append(dm.group(1).trim());
                    url.append(cdata(dm.group(2)).trim());
                }
                r.put("vod_play_from", from.toString());
                r.put("vod_play_url", url.toString());
                p.records.add(r);
            } catch (Throwable ignored) {}
        }
        return p;
    }

    private static String tag(String node, String name) {
        Matcher m = Pattern.compile("<" + name + ">(.*?)</" + name + ">", Pattern.DOTALL).matcher(node);
        return m.find() ? cdata(m.group(1)).trim() : "";
    }

    private static String cdata(String v) {
        String s = v == null ? "" : v.trim();
        if (s.startsWith("<![CDATA[") && s.endsWith("]]>")) {
            s = s.substring(9, s.length() - 3);
        }
        return s.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">")
                .replace("&quot;", "\"").replace("&#39;", "'");
    }

    // ---------- 分类 / 卡片 ----------

    static boolean keepCat(String tid, String name) {
        if ("25".equals(tid)) return false;
        for (String w : DROP_WORDS) if (name.contains(w)) return false;
        return true;
    }

    static List<String[]> classes(List<String[]> live) {
        List<String[]> out = new ArrayList<String[]>();
        HashSet<String> seen = new HashSet<String>();
        for (String[] c : live) {
            if (seen.contains(c[0]) || !keepCat(c[0], c[1])) continue;
            seen.add(c[0]);
            out.add(c);
        }
        if (!out.isEmpty()) return out;
        for (String[] c : FALLBACK_CATS) {
            if (seen.contains(c[0]) || !keepCat(c[0], c[1])) continue;
            seen.add(c[0]);
            out.add(c);
        }
        return out;
    }

    /** 列表接口无封面时按 ids 批量详情补图（与 py 版 enrich 同口径）。 */
    void enrich(List<JSONObject> records) {
        StringBuilder ids = new StringBuilder();
        for (JSONObject r : records) {
            if (s(r, "vod_id").length() > 0 && s(r, "vod_pic").length() == 0) {
                if (ids.length() > 0) ids.append(',');
                ids.append(s(r, "vod_id"));
            }
        }
        if (ids.length() == 0) return;
        Page data = fetch("ac=detail&ids=" + ids.toString(), true);
        HashMap<String, JSONObject> byId = new HashMap<String, JSONObject>();
        for (JSONObject item : data.records) byId.put(s(item, "vod_id"), item);
        for (JSONObject r : records) {
            JSONObject extra = byId.get(s(r, "vod_id"));
            if (extra == null) continue;
            try {
                if (s(r, "vod_pic").length() == 0 && s(extra, "vod_pic").length() > 0) {
                    r.put("vod_pic", s(extra, "vod_pic"));
                }
                if (s(r, "vod_remarks").length() == 0 && s(extra, "vod_remarks").length() > 0) {
                    r.put("vod_remarks", s(extra, "vod_remarks"));
                }
            } catch (Throwable ignored) {}
        }
    }

    static JSONArray cards(List<JSONObject> records) throws Exception {
        JSONArray out = new JSONArray();
        for (JSONObject r : records) {
            String vid = s(r, "vod_id"), name = s(r, "vod_name");
            if (vid.length() == 0 || name.length() == 0) continue;
            JSONObject card = new JSONObject();
            card.put("vod_id", vid);
            card.put("vod_name", name);
            card.put("vod_pic", s(r, "vod_pic"));
            card.put("vod_remarks", s(r, "vod_remarks"));
            out.put(card);
        }
        return out;
    }

    // ---------- Spider 接口 ----------

    @Override
    public String homeContent(boolean filter) throws Exception {
        if (useGate()) {
            String guard = ZakaGate.guard(this, "home");
            if (guard != null) return guard;
        }
        Page data = fetch("ac=list&pg=1", false);
        JSONObject out = new JSONObject();
        JSONArray cls = new JSONArray();
        for (String[] c : classes(data.cats)) {
            JSONObject row = new JSONObject();
            row.put("type_id", c[0]);
            row.put("type_name", c[1]);
            cls.put(row);
        }
        out.put("class", cls);
        enrich(data.records);
        out.put("list", cards(data.records));
        return out.toString();
    }

    @Override
    public String homeVideoContent() throws Exception {
        Page data = fetch("ac=list&pg=1", false);
        enrich(data.records);
        JSONObject out = new JSONObject();
        out.put("list", cards(data.records));
        out.put("page", data.page);
        out.put("pagecount", data.pagecount);
        out.put("total", data.total);
        return out.toString();
    }

    @Override
    public String categoryContent(String tid, String pg, boolean filter,
            HashMap<String, String> extend) throws Exception {
        if (useGate()) {
            String guard = ZakaGate.guard(this, "cat");
            if (guard != null) return guard;
        }
        int page = Math.max(1, atoi(pg, 1));
        StringBuilder q = new StringBuilder("ac=list&pg=").append(page);
        if (tid != null && tid.trim().length() > 0) {
            q.append("&t=").append(ZakaHttp.enc(tid.trim()));
        }
        Page data = fetch(q.toString(), false);
        enrich(data.records);
        JSONObject out = new JSONObject();
        out.put("list", cards(data.records));
        out.put("page", page);
        out.put("pagecount", data.pagecount);
        out.put("total", data.total);
        return out.toString();
    }

    @Override
    public String detailContent(List<String> ids) throws Exception {
        String vid = (ids == null || ids.isEmpty()) ? "" : String.valueOf(ids.get(0)).trim();
        if (useGate()) {
            String gate = ZakaGate.detail(this, vid);
            if (gate != null) return gate;
        }
        JSONObject out = new JSONObject();
        JSONArray arr = new JSONArray();
        out.put("list", arr);
        if (vid.length() == 0) return out.toString();
        Page data = fetch("ac=detail&ids=" + ZakaHttp.enc(vid), true);
        if (data.records.isEmpty()) return out.toString();
        JSONObject r = data.records.get(0);
        if (s(r, "vod_name").length() == 0) return out.toString();
        JSONObject vod = new JSONObject();
        vod.put("vod_id", vid);
        vod.put("vod_name", s(r, "vod_name"));
        vod.put("vod_pic", s(r, "vod_pic"));
        vod.put("vod_actor", s(r, "vod_actor"));
        vod.put("vod_director", s(r, "vod_director"));
        vod.put("vod_remarks", s(r, "vod_remarks"));
        vod.put("vod_year", s(r, "vod_year"));
        vod.put("vod_area", s(r, "vod_area"));
        String content = s(r, "vod_content");
        String head = brandHead();
        if (head.length() > 0) content = head + content;
        vod.put("vod_content", content);
        vod.put("type_name", s(r, "type_name"));
        vod.put("vod_tag", s(r, "vod_class"));
        vod.put("vod_play_from", s(r, "vod_play_from"));
        vod.put("vod_play_url", s(r, "vod_play_url"));
        arr.put(vod);
        return out.toString();
    }

    @Override
    public String searchContent(String key, boolean quick) throws Exception {
        return searchContent(key, quick, "1");
    }

    @Override
    public String searchContent(String key, boolean quick, String pg) throws Exception {
        if (useGate()) {
            String guard = ZakaGate.guard(this, "search");
            if (guard != null) return guard;
        }
        int page = Math.max(1, atoi(pg, 1));
        Page data = fetch("ac=list&wd=" + ZakaHttp.enc(key == null ? "" : key) + "&pg=" + page, false);
        enrich(data.records);
        JSONObject out = new JSONObject();
        out.put("list", cards(data.records));
        out.put("page", page);
        out.put("pagecount", data.pagecount);
        out.put("total", data.total);
        return out.toString();
    }

    @Override
    public String playerContent(String flag, String id, List<String> vipFlags) throws Exception {
        if (useGate()) {
            String guard = ZakaGate.guard(this, "play");
            if (guard != null) return guard;
        }
        String raw = id == null ? "" : id.trim();
        int dollar = raw.lastIndexOf('$');
        if (dollar >= 0) raw = raw.substring(dollar + 1).trim();
        String stream = raw.startsWith("http") ? raw : "";
        String b = base(false);
        JSONObject header = new JSONObject();
        header.put("User-Agent", UA);
        header.put("Referer", (b.length() > 0 ? b : ENTRY) + "/");
        JSONObject out = new JSONObject();
        out.put("parse", 0);
        out.put("playUrl", stream);
        out.put("url", stream);
        out.put("header", header.toString());
        return out.toString();
    }

    @Override
    public boolean isVideoFormat(String url) {
        if (url == null) return false;
        String u = url.toLowerCase();
        return u.contains(".m3u8") || u.contains(".mp4") || u.contains(".m4s")
                || u.contains(".ts") || u.contains(".flv");
    }

    @Override
    public boolean manualVideoCheck() { return false; }

    static String s(JSONObject o, String key) {
        if (o == null) return "";
        String v = o.optString(key, "");
        return v == null ? "" : v.trim();
    }

    static int atoi(String v, int def) {
        try { return Integer.parseInt(v == null ? "" : v.trim()); }
        catch (Throwable e) { return def; }
    }
}
