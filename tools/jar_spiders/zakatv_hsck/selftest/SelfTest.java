import com.github.catvod.spider.Zaka69ckAmns;
import com.github.catvod.spider.ZakaHsckAmns;
import com.github.catvod.crawler.Spider;
import java.util.Arrays;
import org.json.JSONArray;
import org.json.JSONObject;

/** 真网自测：两站各跑 home/category/detail/search/player。 */
public class SelfTest {
    public static void main(String[] args) throws Exception {
        run(new ZakaHsckAmns(), "ZakaHsckAmns 黄色仓库②");
        run(new Zaka69ckAmns(), "Zaka69ckAmns 黄色仓库");
    }

    static void run(Spider sp, String label) throws Exception {
        System.out.println("== " + label + " name=" + sp.getName());
        sp.init(null, "");
        JSONObject home = new JSONObject(sp.homeContent(false));
        JSONArray cls = home.optJSONArray("class");
        JSONArray list = home.optJSONArray("list");
        System.out.println("home class=" + (cls == null ? 0 : cls.length())
                + " list=" + (list == null ? 0 : list.length()));
        if (cls != null) {
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < cls.length(); i++) {
                JSONObject c = cls.optJSONObject(i);
                sb.append(c.optString("type_id")).append(':').append(c.optString("type_name")).append(' ');
            }
            System.out.println("cats: " + sb);
        }
        JSONObject cat = new JSONObject(sp.categoryContent("7", "1", false, null));
        JSONArray cl = cat.optJSONArray("list");
        System.out.println("cat7 list=" + (cl == null ? 0 : cl.length())
                + " total=" + cat.optInt("total") + " pagecount=" + cat.optInt("pagecount"));
        String vid = "";
        if (cl != null && cl.length() > 0) {
            JSONObject first = cl.optJSONObject(0);
            vid = first.optString("vod_id");
            System.out.println("cat7 first: " + vid + " " + first.optString("vod_name")
                    + " pic=" + (first.optString("vod_pic").length() > 0));
        }
        if (vid.length() > 0) {
            JSONObject det = new JSONObject(sp.detailContent(Arrays.asList(vid)));
            JSONArray dl = det.optJSONArray("list");
            JSONObject vod = (dl != null && dl.length() > 0) ? dl.optJSONObject(0) : null;
            System.out.println("detail: " + (vod == null ? "EMPTY"
                    : vod.optString("vod_name") + " from=" + vod.optString("vod_play_from")
                    + " url=" + abbrev(vod.optString("vod_play_url"))));
            if (vod != null) {
                String playUrl = vod.optString("vod_play_url");
                String ep = playUrl.split("#")[0];
                JSONObject play = new JSONObject(sp.playerContent(
                        vod.optString("vod_play_from"), ep, null));
                System.out.println("player parse=" + play.optInt("parse")
                        + " url=" + abbrev(play.optString("url"))
                        + " header=" + abbrev(play.optString("header")));
            }
        }
        JSONObject search = new JSONObject(sp.searchContent("MIDA", false, "1"));
        JSONArray sl = search.optJSONArray("list");
        System.out.println("search MIDA list=" + (sl == null ? 0 : sl.length())
                + " total=" + search.optInt("total"));
        sp.destroy();
    }

    static String abbrev(String s) {
        if (s == null) return "";
        return s.length() > 110 ? s.substring(0, 110) + "..." : s;
    }
}
